import Foundation
import Combine
import AVFoundation
import WebKit
import Darwin

/// Playback credentials and live HLS assets stay in memory, never in download history.
@MainActor
final class DownloadPlaybackSource {
    let asset: AVURLAsset
    /// Native download owner, kept separate from the AVPlayer resource.
    let downloadAsset: AVURLAsset?
    let pageURL: URL?
    let persistsPosition: Bool
    weak var webView: WKWebView?
    private var packageToRemove: URL?
    /// Keeps a playback-scoped local resource alive after its sheet is closed.
    var resourceLease: AnyObject?
    var webMediaContext: WebMediaPlaybackContext?
    var prepareCachedPlayback: (() async -> AVURLAsset?)?

    func preparedForPlayback() async -> DownloadPlaybackSource {
        guard let asset = await prepareCachedPlayback?() else { return self }
        let source = DownloadPlaybackSource(asset: asset, pageURL: pageURL, webView: webView,
            persistPosition: persistsPosition, downloadAsset: downloadAsset)
        source.resourceLease = resourceLease
        return source
    }

    func removePackageWhenReleased(_ url: URL) { packageToRemove = url }

    deinit {
        if let packageToRemove {
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.removeItem(at: packageToRemove)
            }
        }
    }

    init(asset: AVURLAsset, pageURL: URL?, webView: WKWebView?, persistPosition: Bool? = nil, downloadAsset: AVURLAsset? = nil) {
        self.asset = asset
        self.downloadAsset = downloadAsset
        self.pageURL = pageURL
        self.webView = webView
        persistsPosition = persistPosition ?? webView?.configuration.websiteDataStore.isPersistent ?? true
    }
}

enum DownloadFilenameSanitizer {
    static let maximumUTF8ByteCount = 180

    static func sanitize(
        _ filename: String,
        fallbackBaseName: String = "Download",
        preferredExtension: String? = nil
    ) -> String {
        let decoded = decodePercentEncoding(filename)
            .precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nsFilename = decoded as NSString
        let originalExtension = safeExtension(nsFilename.pathExtension)
        let fileExtension = originalExtension ?? safeExtension(preferredExtension ?? "")

        var baseName = safeBaseName(nsFilename.deletingPathExtension)
        if baseName.isEmpty {
            baseName = safeBaseName(fallbackBaseName)
        }
        if baseName.isEmpty {
            baseName = "Download"
        }

        let suffix = fileExtension.map { ".\($0)" } ?? ""
        let byteBudget = max(1, maximumUTF8ByteCount - suffix.utf8.count)
        baseName = prefix(baseName, fittingUTF8ByteCount: byteBudget)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(
                CharacterSet(charactersIn: ".-_")
            ))
        if baseName.isEmpty {
            baseName = "Download"
        }
        return baseName + suffix
    }

    private static func decodePercentEncoding(_ value: String) -> String {
        var result = value
        for _ in 0..<2 {
            guard let decoded = result.removingPercentEncoding, decoded != result else { break }
            result = decoded
        }
        return result
    }

    private static func safeBaseName(_ value: String) -> String {
        let allowedPunctuation = Set<Character>(["-", "_", "(", ")", "[", "]"])
        var result = ""
        for character in value {
            let scalars = character.unicodeScalars
            if scalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
                result.append(character)
            } else if allowedPunctuation.contains(character) {
                result.append(character)
            } else if scalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
                result.append(" ")
            } else {
                result.append("-")
            }
        }

        result = result.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        result = result.replacingOccurrences(of: "-+", with: "-", options: .regularExpression)
        return result.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(
            CharacterSet(charactersIn: ".-_")
        ))
    }

    private static func safeExtension(_ value: String) -> String? {
        let extensionValue = value.lowercased()
        guard (1...12).contains(extensionValue.count),
              extensionValue.unicodeScalars.allSatisfy({ scalar in
                  (97...122).contains(scalar.value)
                      || (48...57).contains(scalar.value)
              }) else {
            return nil
        }
        return extensionValue
    }

    private static func prefix(_ value: String, fittingUTF8ByteCount limit: Int) -> String {
        var result = ""
        var byteCount = 0
        for character in value {
            let characterByteCount = String(character).utf8.count
            guard byteCount + characterByteCount <= limit else { break }
            result.append(character)
            byteCount += characterByteCount
        }
        return result
    }
}

@MainActor
final class DownloadManagerService: ObservableObject {
    static let shared = DownloadManagerService()

    @Published private(set) var downloads: [BrowserDownloadItem] = []
    @Published private(set) var hasUnreadableHistory = false
    @Published private(set) var foregroundRequiredDownloadIDs: Set<UUID> = []
    @Published private(set) var finalizingHLSDownloadIDs: Set<UUID> = []
    let didBeginDownload = PassthroughSubject<BrowserDownloadItem, Never>()
    let didFinishDownload = PassthroughSubject<BrowserDownloadItem, Never>()

    // Persisted background records can stay in progress while a transport is
    // suspended. Yield speculative work to actual starts, resumes and bytes.
    let transferBecameActive = PassthroughSubject<Void, Never>()
    private var lastTransfer: ContinuousClock.Instant?
    func hasRecentTransfer(at now: ContinuousClock.Instant = .now) -> Bool {
        guard let lastTransfer, lastTransfer.duration(to: now) < .seconds(15) else { return false }
        return downloads.contains { $0.status == .inProgress }
    }

    private func recordTransfer(starting: Bool = false) {
        let now = ContinuousClock.now
        let notify = starting || (lastTransfer.map { $0.duration(to: now) >= .seconds(15) } ?? true)
        lastTransfer = now
        if notify { transferBecameActive.send() }
    }

    // The browser chrome receives a coalesced sample independently of the full
    // download list. Transport callbacks still record their actual progress.
    lazy var browserActivityUpdates = $downloads
        .combineLatest($finalizingHLSDownloadIDs, $foregroundRequiredDownloadIDs)
        .throttle(for: .milliseconds(160), scheduler: RunLoop.main, latest: true)
        .eraseToAnyPublisher()

    private let userDefaults: UserDefaults
    private let storageKey: String
    private let storageDirectory: URL
    private let recentPlaybackStore: RecentLocalPlaybackStore
    private let removeLocalFile: (URL) throws -> Void
    private let progressPersistence = DeferredPersistence()
    private var playbackSources: [UUID: DownloadPlaybackSource] = [:]

    func registerPlaybackSource(id: UUID, asset: AVURLAsset, pageURL: URL? = nil, webView: WKWebView? = nil, persistPosition: Bool? = nil, downloadAsset: AVURLAsset? = nil, resourceLease: AnyObject? = nil) {
        guard downloads.contains(where: { $0.id == id && [.inProgress, .paused].contains($0.status) }) else { return }
        objectWillChange.send()
        let source = DownloadPlaybackSource(asset: asset, pageURL: pageURL, webView: webView,
                                            persistPosition: persistPosition, downloadAsset: downloadAsset)
        source.resourceLease = resourceLease
        playbackSources[id] = source
    }

    func playbackSource(for id: UUID) -> DownloadPlaybackSource? {
        guard downloads.contains(where: { $0.id == id && $0.status == .inProgress }) else { return nil }
        return playbackSources[id]
    }

    func setCachedPlaybackPreparation(for id: UUID, prepare: @escaping () async -> AVURLAsset?) {
        playbackSources[id]?.prepareCachedPlayback = prepare
    }

    func setForegroundRequired(_ required: Bool, for id: UUID) {
        guard foregroundRequiredDownloadIDs.contains(id) != required else { return }
        if required {
            guard downloads.contains(where: { $0.id == id && [.inProgress, .paused].contains($0.status) }) else { return }
            foregroundRequiredDownloadIDs.insert(id)
        } else {
            foregroundRequiredDownloadIDs.remove(id)
        }
    }

    init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = "soulo_browser_downloads",
        storageDirectory: URL? = nil,
        recentPlaybackStore: RecentLocalPlaybackStore? = nil,
        fileRemover: ((URL) throws -> Void)? = nil
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        self.storageDirectory = storageDirectory ?? Self.downloadsDirectory
        self.recentPlaybackStore = recentPlaybackStore ?? .shared
        self.removeLocalFile = fileRemover ?? { try FileManager.default.removeItem(at: $0) }
        try? FileManager.default.createDirectory(at: self.storageDirectory, withIntermediateDirectories: true)
        load()
    }

    /// Call immediately before beginDownload, after any asynchronous preparation.
    /// A new ID isolates late callbacks from the previous transfer. A failed
    /// destination may already belong to another file, so never unlink it here.
    func replaceFailedRecord(_ id: UUID?, for sourceURL: URL) throws {
        guard let id else { return }
        guard let index = downloads.firstIndex(where: {
            $0.id == id && $0.status == .failed && $0.sourceURLString == sourceURL.absoluteString
        }) else { throw CancellationError() }
        guard activeDownload(for: sourceURL) == nil else { throw StreamingMediaDownloadError.alreadyInProgress }
        downloads.remove(at: index)
    }

    func beginDownload(
        suggestedFilename: String,
        sourceURL: URL?,
        transport: BrowserDownloadItem.Transport = .webKit,
        userScriptPolicy: UserScriptDownloadPolicy? = nil,
        hlsUsesPersistentCookies: Bool? = nil,
        backgroundUsesPersistentCookies: Bool? = nil,
        originatingPageURL: URL? = nil,
        startedInPrivateBrowsing: Bool? = nil,
        requiresOriginalRequest: Bool = false
    ) -> (BrowserDownloadItem, URL) {
        let fileName = uniqueFilename(for: DownloadFilenameSanitizer.sanitize(suggestedFilename))
        let destination = storageDirectory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destination)
        let isPrivate = startedInPrivateBrowsing ?? UserDefaults.standard.bool(forKey: "is_incognito")
        let page = isPrivate ? nil : WebVideoHistoryEntry.webURL(originatingPageURL)

        var item = BrowserDownloadItem(
            id: UUID(),
            fileName: fileName,
            sourceURLString: sourceURL?.absoluteString ?? "",
            localPath: destination.path,
            startedAt: Date(),
            completedAt: nil,
            status: .inProgress,
            errorMessage: "",
            progress: 0,
            receivedBytes: 0,
            expectedBytes: 0,
            transport: transport,
            userScriptPolicy: userScriptPolicy,
            hlsUsesPersistentCookies: hlsUsesPersistentCookies,
            backgroundUsesPersistentCookies: backgroundUsesPersistentCookies,
            startedInPrivateBrowsing: isPrivate,
            originatingPageHost: isPrivate ? nil : WebsiteZoomStore.host(for: originatingPageURL),
            originatingPageURL: page
        )
        if requiresOriginalRequest { item.requiresOriginalRequest = true }
        downloads.insert(item, at: 0)
        recordTransfer(starting: true)
        didBeginDownload.send(item)
        save()
        return (item, destination)
    }

    func renameTorrent(id: UUID, name: String) {
        guard let index = downloads.firstIndex(where: { $0.id == id && $0.transport == .torrent }) else { return }
        downloads[index].fileName = DownloadFilenameSanitizer.sanitize(name)
        save()
    }

    func markFinished(id: UUID, savedURL: URL? = nil, savedBytes: Int64? = nil, deferMP4: Bool = false) {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].status == .inProgress else { return }
        playbackSources.removeValue(forKey: id)
        if let savedURL {
            downloads[index].localPath = savedURL.path
            downloads[index].fileName = savedURL.lastPathComponent
        }
        if let savedBytes {
            downloads[index].receivedBytes = savedBytes
            downloads[index].expectedBytes = savedBytes
        }
        downloads[index].status = .finished
        downloads[index].completedAt = Date()
        downloads[index].errorMessage = ""
        downloads[index].progress = 1
        downloads[index].pendingForegroundMP4 = deferMP4 ? true : nil
        save()
        if finalizingHLSDownloadIDs.contains(id) { finalizingHLSDownloadIDs.remove(id) }
        didFinishDownload.send(downloads[index])
    }

    func setHLSFinalizing(_ finalizing: Bool, for id: UUID) {
        if finalizing { finalizingHLSDownloadIDs.insert(id) }
        else { finalizingHLSDownloadIDs.remove(id) }
    }

    /// Adopt a validated conversion as a separate file and record. Original
    /// downloads, their references and their resume positions remain untouched.
    func addConvertedVideo(from temporaryURL: URL, original: BrowserDownloadItem, keepExportedName: Bool = false, audioOnly: Bool = false) throws -> BrowserDownloadItem {
        let proposedName = (audioOnly || keepExportedName) ? temporaryURL.lastPathComponent
            : original.localURL.deletingPathExtension().lastPathComponent + ".mp4"
        let (target, size) = try placeConvertedVideo(temporaryURL, named: proposedName, audioOnly: audioOnly)
        let item = BrowserDownloadItem(id: UUID(), fileName: target.lastPathComponent, sourceURLString: original.sourceURLString,
            localPath: target.path, startedAt: Date(), completedAt: Date(), status: .finished, errorMessage: "",
            progress: 1, receivedBytes: size, expectedBytes: size, transport: .streaming)
        downloads.insert(item, at: 0)
        save()
        didFinishDownload.send(item)
        return item
    }

    func clearPendingMP4(for original: BrowserDownloadItem) {
        guard let index = downloads.firstIndex(where: {
            $0.id == original.id && $0.localPath == original.localPath && $0.pendingForegroundMP4 == true
        }) else { return }
        downloads[index].pendingForegroundMP4 = nil
        save()
    }

    func adoptDeferredMP4(from temporaryURL: URL, original: BrowserDownloadItem) throws -> URL? {
        guard let index = downloads.firstIndex(where: {
            $0.id == original.id && $0.localPath == original.localPath && $0.pendingForegroundMP4 == true
        }), FileManager.default.fileExists(atPath: original.localPath) else { throw ReadingToolError.canceled }
        let source = original.localURL
        guard MediaSession.shared.url.map({ !LibraryFileActions.contains($0, in: [source]) }) ?? true else { return nil }
        let (target, size) = try placeConvertedVideo(temporaryURL, named: source.deletingPathExtension().lastPathComponent + ".mp4")
        downloads[index].fileName = target.lastPathComponent
        downloads[index].localPath = target.path
        downloads[index].receivedBytes = size
        downloads[index].expectedBytes = size
        downloads[index].pendingForegroundMP4 = nil
        save()
        recentPlaybackStore.relocate(from: source, to: target)

        // Retire the old entry only after the validated file and record exist.
        // Moving into export staging keeps the rename atomic on this volume.
        let old = temporaryURL.deletingLastPathComponent().appendingPathComponent(source.lastPathComponent)
        // Managed packages can be shared by other saved references. Their
        // assets are reclaimed by the existing storage maintenance sweep.
        try? FileManager.default.moveItem(at: source, to: old)
        return target
    }

    private func placeConvertedVideo(_ temporaryURL: URL, named name: String, audioOnly: Bool = false) throws -> (URL, Int64) {
        let info = try temporaryURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard temporaryURL.isFileURL, temporaryURL.pathExtension.lowercased() == (audioOnly ? "mp3" : "mp4"),
              info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size > 0 else {
            throw ReadingToolError.invalid
        }
        let target = storageDirectory.appendingPathComponent(uniqueFilename(for: DownloadFilenameSanitizer.sanitize(name)))
        try FileManager.default.moveItem(at: temporaryURL, to: target)
        return (target, Int64(size))
    }

    func updateProgress(id: UUID, completed: Int64, total: Int64) {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].status == .inProgress else { return }
        var item = downloads[index]
        let received = max(0, completed), expected = max(0, total)
        let maximum = [.hls, .streaming].contains(item.transport) ? 0.99 : 1.0
        let progress = expected > 0 ? min(max(Double(received) / Double(expected), 0), maximum) : 0
        guard item.receivedBytes != received || item.expectedBytes != expected || item.progress != progress else { return }
        if received > item.receivedBytes { recordTransfer() }
        item.receivedBytes = received
        item.expectedBytes = expected
        item.progress = progress
        downloads[index] = item
        progressPersistence.schedule { [weak self] in self?.save() }
    }

    /// AVAssetDownloadTask reports loaded playback time, not a byte total.
    /// Keep that fraction separate from measured network/cache bytes.
    func updateHLSProgress(id: UUID, fraction: Double, receivedBytes: Int64?) {
        guard fraction.isFinite, let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].transport == .hls, downloads[index].status == .inProgress else { return }
        var item = downloads[index]
        item.progress = min(max(fraction, 0), 0.99)
        item.receivedBytes = receivedBytes.map { max(0, $0) } ?? (item.expectedBytes == 1_000_000 ? 0 : item.receivedBytes)
        item.expectedBytes = 0 // The system has not supplied a whole-file size.
        guard downloads[index] != item else { return }
        if item.receivedBytes > downloads[index].receivedBytes || item.progress > downloads[index].progress { recordTransfer() }
        downloads[index] = item
        progressPersistence.schedule { [weak self] in self?.save() }
    }

    func markPaused(id: UUID, resumeData: Data?) {
        guard let resumeData, !resumeData.isEmpty,
              downloads.contains(where: { $0.id == id && $0.status == .inProgress }) else { return }
        saveResumeData(resumeData, id: id)
        markPaused(id: id)
    }

    func markPaused(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].status == .inProgress else { return }
        downloads[index].status = .paused
        downloads[index].completedAt = nil
        save()
    }

    func markResumed(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              [.inProgress, .paused, .failed].contains(downloads[index].status) else { return }
        downloads[index].status = .inProgress
        recordTransfer(starting: true)
        downloads[index].errorMessage = ""
        downloads[index].completedAt = nil
        save()
    }

    func resumeData(id: UUID) -> Data? {
        try? Data(contentsOf: resumeDataURL(id: id))
    }

    func removeResumeData(id: UUID) {
        // A download that never paused has no resume file. Unlink keeps this
        // cleanup idempotent, including when storage cleanup has removed it.
        resumeDataURL(id: id).withUnsafeFileSystemRepresentation { path in
            if let path { _ = unlink(path) }
        }
    }

    func markFailed(id: UUID, error: Error, includingPaused: Bool = false) {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].status == .inProgress ||
              (includingPaused && downloads[index].status == .paused) else { return }
        playbackSources.removeValue(forKey: id)
        downloads[index].status = .failed
        downloads[index].completedAt = Date()
        downloads[index].errorMessage = error.localizedDescription
        if ![.torrent, .ed2k].contains(downloads[index].transport) {
            try? FileManager.default.removeItem(at: downloads[index].localURL)
            removeResumeData(id: id)
        }
        save()
    }

    func markCanceled(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              [.inProgress, .paused].contains(downloads[index].status) else { return }
        playbackSources.removeValue(forKey: id)
        downloads[index].status = .canceled
        downloads[index].completedAt = Date()
        downloads[index].errorMessage = ""
        try? FileManager.default.removeItem(at: downloads[index].localURL)
        removeResumeData(id: id)
        save()
    }

    func cancelAllDownloads() {
        var changed = false
        for index in downloads.indices
        where downloads[index].status == .inProgress
            && [.webKit, .streaming].contains(downloads[index].transport) {
            downloads[index].status = resumeData(id: downloads[index].id) == nil ? .canceled : .paused
            downloads[index].completedAt = Date()
            downloads[index].errorMessage = ""
            try? FileManager.default.removeItem(at: downloads[index].localURL)
            changed = true
        }
        if changed {
            save()
        }
    }

    private func saveResumeData(_ data: Data?, id: UUID) {
        guard let data, !data.isEmpty else { return }
        try? FileManager.default.createDirectory(at: Self.resumeDataDirectory, withIntermediateDirectories: true)
        try? data.write(to: resumeDataURL(id: id), options: .atomic)
    }

    private func resumeDataURL(id: UUID) -> URL {
        Self.resumeDataDirectory.appendingPathComponent(id.uuidString).appendingPathExtension("resume")
    }

    func delete(_ item: BrowserDownloadItem) {
        // A row captured before completion may be stale. Only cancel and clean
        // partial data when the current record still represents an active task.
        guard let current = downloads.first(where: { $0.id == item.id }) else { return }
        if current.transport == .torrent {
            TorrentDownloadService.shared.remove(id: current.id, deleteFiles: current.status != .finished)
        } else if current.transport == .ed2k {
            ED2KDownloadService.shared.remove(current.id, deleteFiles: current.status != .finished)
        } else if [.inProgress, .paused].contains(current.status) {
            let existedBeforeCancellation = FileManager.default.fileExists(atPath: current.localPath)
            switch current.transport {
            case .torrent, .ed2k: break
            case .background:
                BackgroundDownloadService.shared.abandon(id: current.id)
            case .separated:
                SeparatedMediaDownloadService.shared.cancel(id: current.id)
            case .streaming, .hls:
                StreamingMediaDownloadService.shared.cancel(itemID: current.id)
            case .webKit:
                NotificationCenter.default.post(
                    name: .cancelBrowserDownload,
                    object: nil,
                    userInfo: ["id": current.id]
                )
            }
            try? removeLocalFile(current.localURL)
            // A synchronous cancellation can already have removed the file.
            // An error or transport ownership that leaves it present cannot
            // discard the continuation or the remembered position.
            if existedBeforeCancellation && !FileManager.default.fileExists(atPath: current.localPath) {
                didDeleteLocalFile(at: current.localURL)
            }
        }
        // Completed files belong to Files; removing download history keeps them.
        removeResumeData(id: item.id)
        playbackSources.removeValue(forKey: item.id)
        downloads.removeAll { $0.id == item.id }
        save()
    }

    /// Clear playback for a file confirmed absent from Downloads, including
    /// after a native transport finishes removing its payload.
    /// Removing a history row while retaining its file is not a deletion event.
    @discardableResult
    func didDeleteLocalFile(at url: URL) -> Bool {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        let root = storageDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard url.isFileURL, canonical.path.hasPrefix(root.path + "/"),
              !FileManager.default.fileExists(atPath: url.path) else { return false }
        var deletedURLs = Set([url, canonical])
        let playback = MediaSession.shared
        if let playing = playback.url, playing.isFileURL {
            let file = playing.standardizedFileURL.resolvingSymlinksInPath()
            if LibraryFileActions.contains(file, in: [canonical]),
               !FileManager.default.fileExists(atPath: file.path) {
                playback.stop()
                deletedURLs.formUnion([playing, file])
            }
        }
        if let recent = recentPlaybackStore.latestURL, LibraryFileActions.contains(recent, in: [canonical]) {
            deletedURLs.insert(recent)
            if recent.path != canonical.path {
                deletedURLs.insert(url.appendingPathComponent(String(recent.path.dropFirst(canonical.path.count + 1))))
            }
        }
        recentPlaybackStore.clearIfContained(in: [url])
        for deleted in deletedURLs { userDefaults.removeObject(forKey: MediaSession.positionKey(deleted)) }
        return true
    }

    func reconcileMissingLocalPlayback() {
        let candidates = [recentPlaybackStore.latestURL, MediaSession.shared.url].compactMap { $0 }
        for file in Set(candidates) where file.isFileURL { didDeleteLocalFile(at: file) }
    }

    func clearFinished() {
        let removableStatuses: Set<BrowserDownloadStatus> = [.finished, .failed, .canceled]
        let finished = downloads.filter { removableStatuses.contains($0.status) }
        finished.forEach {
            removeResumeData(id: $0.id)
            if $0.transport == .torrent { TorrentDownloadService.shared.remove(id: $0.id, deleteFiles: false) }
            if $0.transport == .ed2k { ED2KDownloadService.shared.remove($0.id, deleteFiles: false) }
        }
        downloads.removeAll { removableStatuses.contains($0.status) }
        save()
    }

    func removeMissingFiles() {
        guard !hasUnreadableHistory else { return }
        downloads.removeAll { item in
            guard item.status == .finished else { return false }
            // A present HLS package may still export to MP4 when AVPlayer cannot open it offline.
            if item.localURL.pathExtension.lowercased() == OfflineHLSReference.fileExtension,
               (try? OfflineHLSReference.packageURL(for: item.localURL)) == nil {
                try? FileManager.default.removeItem(at: item.localURL)
                return true
            }
            return !FileManager.default.fileExists(atPath: item.localPath)
        }
        save()
    }

    func updateFileReference(from oldURL: URL, to newURL: URL) {
        for index in downloads.indices {
            let previousURL = downloads[index].localURL
            guard let target = LibraryFileActions.relocated(previousURL, from: oldURL, to: newURL) else { continue }
            downloads[index].localPath = target.path
            if downloads[index].transport != .torrent || target.lastPathComponent != previousURL.lastPathComponent {
                downloads[index].fileName = target.lastPathComponent
            }
        }
        save()
    }

    func finishedDownload(for sourceURL: URL) -> BrowserDownloadItem? {
        downloads.first {
            $0.sourceURLString == sourceURL.absoluteString
                && $0.status == .finished
                && FileManager.default.fileExists(atPath: $0.localPath)
                && ($0.localURL.pathExtension.lowercased() != OfflineHLSReference.fileExtension
                    || (try? OfflineHLSReference.playableAsset(for: $0.localURL)) != nil)
                && ($0.localURL.pathExtension.lowercased() != "movpkg"
                    || (try? OfflineHLSReference.playablePackage(at: $0.localURL)) != nil)
        }
    }

    func activeDownload(for sourceURL: URL) -> BrowserDownloadItem? {
        downloads.first {
            $0.sourceURLString == sourceURL.absoluteString
                && [.inProgress, .paused].contains($0.status)
        }
    }

    func removeFailedDownloads(for sourceURL: URL) {
        let matches = downloads.filter {
            $0.sourceURLString == sourceURL.absoluteString && $0.status == .failed
        }
        guard !matches.isEmpty else { return }
        matches.forEach {
            try? FileManager.default.removeItem(at: $0.localURL)
            removeResumeData(id: $0.id)
        }
        let ids = Set(matches.map(\.id))
        downloads.removeAll { ids.contains($0.id) }
        save()
    }

    private func uniqueFilename(for filename: String) -> String {
        let nsName = filename as NSString
        let base = nsName.deletingPathExtension.isEmpty ? "Download" : nsName.deletingPathExtension
        let ext = nsName.pathExtension
        let reservedNames = Set(
            downloads
                .filter { [.inProgress, .paused].contains($0.status) }
                .map(\.fileName)
        )

        var candidate = filename
        var counter = 1
        while reservedNames.contains(candidate)
            || FileManager.default.fileExists(atPath: storageDirectory.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            counter += 1
        }
        return candidate
    }

    private func load() {
        if let data = userDefaults.data(forKey: storageKey) {
            guard let decoded = try? JSONDecoder().decode([BrowserDownloadItem].self, from: data) else {
                // Do not let the normal missing-file reconciliation replace a
                // damaged or newer-format archive with an empty history.
                hasUnreadableHistory = true
                return
            }
            downloads = decoded
            for index in downloads.indices where downloads[index].transport == .hls && downloads[index].expectedBytes == 1_000_000 {
                // Older builds persisted scaled time units as a fictitious 1 MB.
                downloads[index].receivedBytes = 0
                downloads[index].expectedBytes = 0
            }
        }
        // iOS can relocate the data container during an update. Resolve only
        // files owned by this download directory before checking for missing
        // files; a stale absolute path must not discard a saved download.
        for index in downloads.indices {
            let item = downloads[index]
            // A magnet task's display name can change after metadata arrives;
            // its download folder keeps the original reserved name.
            let storedName = item.transport == .torrent ? item.localURL.lastPathComponent : item.fileName
            guard !FileManager.default.fileExists(atPath: item.localPath),
                  let relocated = relocatedDownloadURL(item.localURL, storedName: storedName),
                  FileManager.default.fileExists(atPath: relocated.path) else { continue }
            downloads[index].localPath = relocated.path
        }
        var restoredInterruptedDownload = false
        // WebKit downloads are owned by the web view process and cannot continue after
        // relaunch. Background URLSession tasks are reattached and reconciled separately.
        for index in downloads.indices where shouldCancelInterruptedDownload(downloads[index]) {
            downloads[index].status = .canceled
            downloads[index].completedAt = Date()
            downloads[index].errorMessage = ""
            try? FileManager.default.removeItem(at: downloads[index].localURL)
            restoredInterruptedDownload = true
        }
        if restoredInterruptedDownload {
            save()
        }
        removeMissingFiles()
    }

    private func relocatedDownloadURL(_ original: URL, storedName: String) -> URL? {
        let components = original.standardizedFileURL.pathComponents
        guard components.last == storedName,
              let anchor = components.indices.first(where: {
                  components[$0] == "Documents" && $0 + 1 < components.count && components[$0 + 1] == "Downloads"
              }), anchor + 2 < components.count else { return nil }
        let relative = components.dropFirst(anchor + 2)
        let target = relative.reduce(storageDirectory) { $0.appendingPathComponent($1) }
        let root = storageDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        guard target.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root + "/") else { return nil }
        return target
    }

    private func shouldCancelInterruptedDownload(_ item: BrowserDownloadItem) -> Bool {
        if item.status == .inProgress {
            return [.webKit, .streaming].contains(item.transport)
        }
        guard item.status == .paused else { return false }
        switch item.transport {
        case .streaming:
            return true
        case .webKit:
            return resumeData(id: item.id) == nil
        case .background, .hls, .separated, .torrent, .ed2k:
            return false
        }
    }

    func reconcileBackgroundDownloads(activeIDs: Set<UUID>, now: Date = Date()) {
        var changed = false
        for index in downloads.indices
        where downloads[index].status == .inProgress
            && downloads[index].transport == .background
            && !activeIDs.contains(downloads[index].id)
            && now.timeIntervalSince(downloads[index].startedAt) > 5 {
            downloads[index].status = .failed
            downloads[index].completedAt = now
            downloads[index].errorMessage = AppLocalization.string("downloads_background_interrupted")
            changed = true
        }
        if changed { save() }
    }

    func reconcileHLSDownloads(activeIDs: Set<UUID>, now: Date = Date()) {
        var changed = false
        for index in downloads.indices
        where downloads[index].status == .inProgress
            && downloads[index].transport == .hls
            && !activeIDs.contains(downloads[index].id)
            && now.timeIntervalSince(downloads[index].startedAt) > 5 {
            downloads[index].status = .failed
            downloads[index].completedAt = now
            downloads[index].errorMessage = AppLocalization.string("downloads_background_interrupted")
            changed = true
        }
        if changed { save() }
    }

    private func save() {
        progressPersistence.cancel()
        if let data = try? JSONEncoder().encode(downloads) {
            userDefaults.set(data, forKey: storageKey)
            hasUnreadableHistory = false
        }
    }

    static var downloadsDirectory: URL {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static var resumeDataDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DownloadResumeData", isDirectory: true)
    }
}
