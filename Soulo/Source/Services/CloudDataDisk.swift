import Foundation

struct CloudPackageFile: Sendable {
    let name: String
    let version: String?
    let url: URL
    let root: URL
    var configuration: CloudExtensionConfiguration? = nil
}

struct CloudDataPlan: Sendable {
    let result: CloudDataJournal
    let changes: [String: CloudDataJournal.Record]
    var suggestions: [CloudValue]
    let inventoryDeletions: [String: Date]
    let downloading: Bool
    let failedPeer: Bool
    fileprivate let destination: URL
    fileprivate let expected: String?
    fileprivate let upload: Data?
    fileprivate let account: String
}

actor CloudDataDisk {
    typealias Location = @Sendable () -> (root: URL, account: String)?
    typealias UploadStatus = @Sendable (URL) throws -> Bool
    private let provider: Location?
    private let uploadStatus: UploadStatus?
    private let files = FileManager.default
    private struct Envelope: Codable {
        let checksum: String
        let payload: Data
    }

    init(provider: Location? = nil, uploadStatus: UploadStatus? = nil) {
        self.provider = provider
        self.uploadStatus = uploadStatus
    }

    private func accountToken() -> String? {
        guard case let .ready(scope) = CloudAccount.current() else { return nil }
        return scope
    }
    func location() throws -> (root: URL, account: String) {
        if let provider {
            guard let value = provider() else { throw CloudDataError.unavailable }
            return value
        }
        guard let account = accountToken(),
              let root = files.url(forUbiquityContainerIdentifier: BookmarkCloudSyncService.containerIdentifier),
              accountToken() == account else { throw CloudDataError.unavailable }
        // Private iCloud data, separate from user-editable iCloud Drive documents.
        return (root.appendingPathComponent("SouloData/v1", isDirectory: true), account)
    }

    func verify(_ account: String) throws {
        try Task.checkCancellation()
        let current = provider == nil ? accountToken() : provider?()?.account
        guard let current else { throw CloudDataError.unavailable }
        guard current == account else { throw CloudDataError.accountChanged }
    }

    func makeLocal(kind: CloudDataKind, writer: String, entries: [CloudDataJournal.Record],
                   photoFiles: [String: URL], movies: [UUID: WebVideoHistoryEntry] = [:],
                   packages: [CloudPackageFile] = [], photoFamilies: [String: String] = [:]) throws -> CloudDataJournal {
        var journal = CloudDataJournal(kind: kind, writer: writer)
        var total = 0
        for file in packages {
            try Task.checkCancellation()
            guard file.url.lastPathComponent == CloudExtension.archiveName,
                  file.url.resolvingSymlinksInPath().path.hasPrefix(file.root.resolvingSymlinksInPath().path + "/") else {
                throw CloudDataError.invalid
            }
            let bytes = try Self.boundedRead(file.url, limit: CloudExtension.packageLimit)
            total += bytes.count
            guard total <= kind.byteLimit else { throw CocoaError(.fileReadTooLarge) }
            let item = CloudExtension(name: file.name, version: file.version, storePage: nil, script: nil, configuration: file.configuration, archive: bytes)
            journal.accept(.init(date: .distantPast, origin: writer, value: .addon(item)), for: item.id)
        }
        for entry in movies.values {
            guard let item = entry.portableCopy else { continue }
            journal.accept(.init(date: item.lastPlayed, origin: writer, value: .playback(item)), for: item.cloudKey)
        }
        for entry in entries {
            guard let item = entry.value else { throw CloudDataError.invalid }
            journal.accept(entry, for: item.key)
        }
        for (slot, file) in photoFiles {
            try Task.checkCancellation()
            let bytes: Data
            do { bytes = try Self.boundedRead(file, limit: 30 * 1024 * 1024) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { continue }
            var photo = CloudPhoto(appearance: slot, data: bytes)
            photo.family = photoFamilies[slot] ?? CloudIdentity.hash(writer + slot)
            photo.modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let item = CloudValue.photo(photo)
            journal.accept(.init(date: .distantPast, origin: writer, value: item), for: item.key)
        }
        return journal
    }

    private static func boundedRead(_ url: URL, limit: Int) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard info.isSymbolicLink != true, info.isRegularFile == true, let size = info.fileSize,
              size > 0, size <= limit else { throw CloudDataError.invalid }
        let data = try Data(contentsOf: url)
        guard data.count == size else { throw CloudDataError.incomplete }
        return data
    }

    private func read(_ url: URL, kind: CloudDataKind) throws -> (CloudDataJournal, String) {
        let info = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey,
                                                      .ubiquitousItemDownloadingErrorKey, .ubiquitousItemUploadingErrorKey])
        if let error = info.ubiquitousItemDownloadingError {
            guard kind == .playback, let status = info.ubiquitousItemDownloadingStatus else { throw error }
            // A previous failure may remain on the item until a new download is requested.
            if status != .current {
                try files.startDownloadingUbiquitousItem(at: url)
                throw error
            }
        }
        if let error = info.ubiquitousItemUploadingError { throw error }
        if let status = info.ubiquitousItemDownloadingStatus, status != .current {
            try files.startDownloadingUbiquitousItem(at: url)
            throw CloudDataError.incomplete
        }
        guard info.ubiquitousItemHasUnresolvedConflicts != true else { throw CloudDataError.conflict }
        var output: Result<Data, Error>?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { source in
            output = Result { try Self.boundedRead(source, limit: kind.byteLimit) }
        }
        if let error { throw error }
        guard let data = try output?.get() else { throw CloudDataError.incomplete }
        let envelope = try PropertyListDecoder().decode(Envelope.self, from: data)
        guard CloudIdentity.hash(envelope.payload) == envelope.checksum else { throw CloudDataError.invalid }
        return (try PropertyListDecoder().decode(CloudDataJournal.self, from: envelope.payload), CloudIdentity.hash(data))
    }

    func plan(_ local: CloudDataJournal, account: String, metadata: [URL], removals: [String: Date],
              inventoryDeletions: [String: Date] = [:], now: Date = Date()) throws -> CloudDataPlan {
        try Task.checkCancellation()
        let location = try location()
        guard account == location.account else { throw CloudDataError.accountChanged }
        let root = location.root
        let kind = local.kind
        let destination = root.appendingPathComponent(local.writer + kind.suffix)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let entries = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])
        var urls = Set<URL>()
        var placeholders = Set<URL>()
        var downloading = false
        var failedPeer = false
        // Inventories are per writer, unlike histories that need every
        // peer to merge safely. A pending device must not block publication.
        let independent = kind == .extensions || kind == .packages || kind == .tabs
        for entry in entries + metadata {
            guard entry.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else { continue }
            let name = entry.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(kind.suffix + ".icloud") {
                let base = String(name.dropFirst().dropLast(".icloud".count))
                let target = root.appendingPathComponent(base)
                placeholders.insert(target)
                urls.insert(target)
            }
            if name.hasSuffix(kind.suffix) { urls.insert(root.appendingPathComponent(name)) }
        }
        var peers: [CloudDataJournal] = []
        var expected: String?
        var previous: CloudDataJournal?
        var candidates: [(String, CloudValue)] = []
        var deletions = inventoryDeletions
        guard urls.count <= 256 else { throw CloudDataError.invalid }
        var size = 0
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            try verify(account)
            let peer: CloudDataJournal
            let checksum: String
            do {
                if placeholders.contains(url), !files.fileExists(atPath: url.path) {
                    if provider == nil { try files.startDownloadingUbiquitousItem(at: url) }
                    throw CloudDataError.incomplete
                }
                let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard bytes >= 0, bytes <= kind.byteLimit, size <= 128 * 1024 * 1024 - bytes else { throw CocoaError(.fileReadTooLarge) }
                size += bytes
                (peer, checksum) = try read(url, kind: kind)
                guard url.lastPathComponent == peer.writer + kind.suffix, peer.kind == kind else { throw CloudDataError.invalid }
                if independent { try peer.validate(now: now) }
            } catch where kind == .playback && Self.isPendingFile(error) {
                // Metadata can arrive before the file or outlive a removed item.
                // Re-scan on the next pass. Never merge or publish a partial history.
                if provider == nil, !placeholders.contains(url) {
                    do { try files.startDownloadingUbiquitousItem(at: url) }
                    catch where Self.isPendingFile(error) { }
                }
                throw CloudDataError.incomplete
            } catch CloudDataError.incomplete {
                guard independent, url != destination else { throw CloudDataError.incomplete }
                downloading = true
                continue
            } catch {
                guard independent, url != destination else { throw error }
                failedPeer = true
                continue
            }
            if !independent { peers.append(peer) }
            if let removed = peer.inventoryDeletions { deletions.merge(removed, uniquingKeysWith: max) }
            if peer.writer == local.writer {
                expected = checksum
                previous = peer
            } else {
                for (id, row) in peer.records {
                    if let value = row.value, value.isInventory { candidates.append((id, value)) }
                }
            }
        }
        var merged = try CloudDataJournal.reconcile(local: local, peers: peers, removals: removals, now: now)
        var owned = previous?.inventoryDeletions ?? [:]
        owned.merge(inventoryDeletions, uniquingKeysWith: max)
        if !owned.isEmpty {
            merged.inventoryDeletions = owned
            try merged.validateInventoryDeletions(now: now)
        }
        if !deletions.isEmpty {
            merged.records = merged.records.filter { $0.value.value?.isRemoved(by: deletions) != true }
        }
        // Inspect all writers before choosing a candidate. A stale copy on a
        // third device must not resurrect a deletion or hide a fresh reinstall.
        var suggestions: [String: CloudValue] = [:]
        for (id, value) in candidates where !value.isRemoved(by: deletions) {
            if let installed = merged.records[id] {
                guard case let .addon(localItem) = installed.value, case let .addon(remoteItem) = value,
                      let current = localItem.configuration, let next = remoteItem.configuration,
                      current.installation == next.installation, next.changed > current.changed else { continue }
            }
            if case let .photo(other) = suggestions[id], case let .photo(next) = value,
               (other.modified ?? .distantPast) >= (next.modified ?? .distantPast) { continue }
            if case let .addon(other) = suggestions[id], case let .addon(next) = value,
               (other.configuration?.changed ?? .distantPast) >= (next.configuration?.changed ?? .distantPast),
               other.configuration != nil { continue }
            suggestions[id] = value
        }
        try verify(account)
        var upload: Data?
        if merged != previous, previous != nil || !merged.records.isEmpty || !owned.isEmpty {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let bytes = try encoder.encode(merged)
            guard bytes.count <= kind.byteLimit else { throw CocoaError(.fileWriteOutOfSpace) }
            let data = try encoder.encode(Envelope(checksum: CloudIdentity.hash(bytes), payload: bytes))
            guard data.count <= kind.byteLimit else { throw CocoaError(.fileWriteOutOfSpace) }
            upload = data
        }
        let changes = merged.records.filter { local.records[$0.key]?.value != $0.value.value }
        let proposed = suggestions.sorted { $0.key < $1.key }.map { key, value -> CloudValue in
            if case .addon(var addon) = value {
                addon.verifiedID = key
                return .addon(addon)
            }
            return value
        }
        return CloudDataPlan(result: merged, changes: changes, suggestions: proposed,
                             inventoryDeletions: deletions, downloading: downloading, failedPeer: failedPeer,
                             destination: destination, expected: expected, upload: upload, account: account)
    }

    private static func isPendingFile(_ error: Error) -> Bool {
        if let failure = error as? CocoaError {
            return [.fileNoSuchFile, .fileReadNoSuchFile, .ubiquitousFileUnavailable].contains(failure.code)
        }
        return (error as? POSIXError)?.code == .ENOENT
    }

    // A coordinated write only means the file is queued on this device.
    func uploaded(_ plan: CloudDataPlan) throws -> Bool {
        guard plan.upload != nil || plan.expected != nil else { return true }
        try verify(plan.account)
        let file = URL(fileURLWithPath: plan.destination.path)
        if provider != nil { return try uploadStatus?(file) ?? true }
        let info = try file.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey])
        if let error = info.ubiquitousItemUploadingError { throw error }
        return info.ubiquitousItemIsUploaded == true
    }

    // Check the exact version again inside the write coordination. If a delayed
    // download surfaced after planning, the next pass re-reads it before writing.
    func commit(_ plan: CloudDataPlan) throws {
        try verify(plan.account)
        guard let upload = plan.upload else { return }
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: plan.destination, options: .forReplacing, error: &error) { url in
            result = Result {
                try Task.checkCancellation()
                if self.files.fileExists(atPath: url.path) {
                    let info = try url.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingStatusKey])
                    guard info.ubiquitousItemHasUnresolvedConflicts != true,
                          info.ubiquitousItemDownloadingStatus == nil || info.ubiquitousItemDownloadingStatus == .current,
                          let expected = plan.expected,
                          CloudIdentity.hash(try Self.boundedRead(url, limit: plan.result.kind.byteLimit)) == expected
                    else { throw CloudDataError.conflict }
                } else if plan.expected != nil { throw CloudDataError.conflict }
                try self.verify(plan.account)
                try upload.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
        if let error { throw error }
        guard let result else { throw CloudDataError.incomplete }
        try result.get()
    }
}
