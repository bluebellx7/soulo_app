import Combine
import Foundation
import WebKit

struct WebVideoHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var title: String
    let originalPage: URL
    let episodePage: URL?
    let episodeTitle: String?
    let mediaURL: URL
    let referrer: URL?
    let audioURL: URL?
    let delivery: String
    var elapsed: Double
    var duration: Double
    var lastPlayed: Date
    var titleIsVerified: Bool? = nil

    var resource: WebMediaResource {
        .init(kind: .video, url: mediaURL, title: title, posterURL: nil,
              delivery: .init(rawValue: delivery) ?? .direct, companionAudioURL: audioURL, sourcePageURL: referrer ?? sourcePage,
              titleIsVerified: titleIsVerified == true)
    }

    var resumePosition: Double {
        elapsed < duration - 2 ? elapsed : 0
    }

    var sourcePage: URL { episodePage ?? originalPage }

    /// A stored media URL can contain short-lived CDN parameters. Keep them on
    /// the request and remove only known signing parameters when matching videos.
    static func mediaIdentity(_ url: URL) -> URL {
        let signingParameters: Set<String> = ["expires", "expiry", "expire", "exp", "token", "signature", "sig",
            "auth_key", "authkey", "wssecret", "wstime", "deadline", "upsig", "upt", "policy", "key-pair-id"]
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        let query = parts?.queryItems?.filter { item in
            let name = item.name.lowercased()
            return !signingParameters.contains(name) && !name.hasPrefix("x-amz-") && !name.hasPrefix("x-goog-")
        }
        parts?.queryItems = query?.isEmpty == false ? query : nil
        return parts?.url ?? url
    }

    static func webURL(_ url: URL?) -> URL? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil,
              url.absoluteString.utf8.count <= 16_384 else { return nil }
        return url
    }
}

/// Store individual protected records, so saving progress does not rewrite the
/// whole history. Only the optional portable projection is shared with iCloud.
@MainActor final class WebVideoHistory: ObservableObject {
    private static let sharedDirectory = FileManager.default.urls(for: .applicationSupportDirectory,
        in: .userDomainMask)[0].appendingPathComponent("WebVideoHistory", isDirectory: true)
    private static var instance: WebVideoHistory?
    private static var loading: Task<[UUID: WebVideoHistoryEntry], Never>?
    static var shared: WebVideoHistory {
        if let instance { return instance }
        let store = WebVideoHistory(directory: sharedDirectory)
        store.cloudSync = .shared
        instance = store
        return store
    }

    /// UI and sync share the same background scan. A player that started in
    /// the meantime owns the live store, including any newly saved progress.
    static func loadShared() async -> WebVideoHistory {
        if let instance { return instance }
        let folder = sharedDirectory
        let task = loading ?? Task.detached(priority: .utility) { readRecords(in: folder) }
        loading = task
        let rows = await task.value
        loading = nil
        if let instance { return instance }
        let store = WebVideoHistory(directory: folder, initial: rows)
        store.cloudSync = .shared
        instance = store
        return store
    }

    @Published private(set) var records: [UUID: WebVideoHistoryEntry] = [:]
    func latestForReplay(isPrivate: Bool) -> WebVideoHistoryEntry? {
        guard !isPrivate else { return nil }
        return records.values.max { $0.lastPlayed < $1.lastPlayed }
    }

    private(set) var clearGeneration: UInt64 = 0
    private let directory: URL
    weak var cloudSync: CloudDataSync?
    private var directoryPrepared = false
    private var requestedRefresh: (id: UUID, expires: ContinuousClock.Instant)?

    init(directory: URL, initial: [UUID: WebVideoHistoryEntry]? = nil) {
        self.directory = directory
        records = initial ?? Self.readRecords(in: directory)
    }

    nonisolated private static func readRecords(in directory: URL) -> [UUID: WebVideoHistoryEntry] {
        var records: [UUID: WebVideoHistoryEntry] = [:]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return [:] }
        let decoder = JSONDecoder()
        for file in files where file.pathExtension == "json" {
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 100_000,
                  let data = try? Data(contentsOf: file), let record = try? decoder.decode(WebVideoHistoryEntry.self, from: data),
                  record.id.uuidString == file.deletingPathExtension().lastPathComponent,
                  WebVideoHistoryEntry.webURL(record.originalPage) != nil,
                  WebVideoHistoryEntry.webURL(record.mediaURL) != nil else { continue }
            records[record.id] = record
        }
        return records
    }

    @discardableResult
    func record(resource: WebMediaResource, page: URL?, episode: WebEpisode?,
                elapsed: Double, duration: Double, id: UUID? = nil, now: Date = .now, title: String? = nil) -> UUID? {
        guard resource.kind == .video, let mediaURL = WebVideoHistoryEntry.webURL(resource.url),
              let page = WebVideoHistoryEntry.webURL(page ?? resource.sourcePageURL),
              elapsed.isFinite, duration.isFinite, elapsed > 0, duration > 0 else { return nil }
        if let id, records[id] == nil { return nil } // A deleted item stays deleted during that playback.
        let episodePage = episode?.action == nil && episode?.directMediaResource == nil
            ? WebVideoHistoryEntry.webURL(episode?.url) : nil
        let episodeTitle = episode.map { String($0.title.prefix(160)) }
        let candidateID = id ?? records.values.first { previous in
            guard WebEpisodeList.matches(previous.originalPage, page)
                || episodePage.map({ WebEpisodeList.matches(previous.sourcePage, $0) }) == true else { return false }
            if let first = previous.episodeTitle, let second = episodeTitle {
                return first.localizedCaseInsensitiveCompare(second) == .orderedSame
            }
            return WebVideoHistoryEntry.mediaIdentity(previous.mediaURL) == WebVideoHistoryEntry.mediaIdentity(mediaURL)
        }?.id ?? UUID()
        let previous = records[candidateID]
        let currentTitleIsVerified = title != nil || resource.titleIsVerified
        let chosenTitle = previous?.titleIsVerified == true && !currentTitleIsVerified ? previous?.title : title ?? resource.title
        let name = String((chosenTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
        let record = WebVideoHistoryEntry(id: candidateID,
            title: name.isEmpty ? (previous?.title ?? mediaURL.lastPathComponent) : name,
            originalPage: previous?.originalPage ?? page, episodePage: episodePage ?? previous?.episodePage,
            episodeTitle: episodeTitle ?? previous?.episodeTitle, mediaURL: mediaURL,
            referrer: WebVideoHistoryEntry.webURL(resource.sourcePageURL), audioURL: WebVideoHistoryEntry.webURL(resource.companionAudioURL),
            delivery: resource.delivery.rawValue, elapsed: min(elapsed, duration), duration: duration, lastPlayed: now,
            titleIsVerified: currentTitleIsVerified || previous?.titleIsVerified == true)
        return save(record) ? candidateID : nil
    }

    func updateTitle(_ title: String, for id: UUID) {
        guard var entry = records[id], !title.isEmpty, entry.title != title || entry.titleIsVerified != true else { return }
        entry.title = title
        entry.titleIsVerified = true
        _ = save(entry)
    }

    func replaceSource(for id: UUID, with resource: WebMediaResource) -> Bool {
        guard let previous = records[id], resource.kind == .video,
              let url = WebVideoHistoryEntry.webURL(resource.url) else { return false }
        return save(.init(id: id, title: previous.title, originalPage: previous.originalPage,
            episodePage: previous.episodePage, episodeTitle: previous.episodeTitle, mediaURL: url,
            referrer: WebVideoHistoryEntry.webURL(resource.sourcePageURL), audioURL: WebVideoHistoryEntry.webURL(resource.companionAudioURL),
            delivery: resource.delivery.rawValue, elapsed: previous.elapsed, duration: previous.duration, lastPlayed: previous.lastPlayed,
            titleIsVerified: previous.titleIsVerified))
    }

    func requestRefresh(for entry: WebVideoHistoryEntry) {
        guard !UserDefaults.standard.bool(forKey: "is_incognito") else { return }
        requestedRefresh = (entry.id, .now.advanced(by: .seconds(180)))
    }

    func canRefreshFromOriginal(_ page: URL) -> Bool {
        refreshEntry(for: page) != nil
    }

    private func refreshEntry(for page: URL?) -> WebVideoHistoryEntry? {
        guard let request = requestedRefresh, request.expires > .now, let entry = records[request.id], let page,
              WebEpisodeList.matches(entry.sourcePage, page) || WebEpisodeList.matches(entry.originalPage, page) else { return nil }
        return entry
    }

    func refreshFromOriginal(resource: WebMediaResource, page: URL?, episode: WebEpisode?, duration: Double) -> WebVideoHistoryEntry? {
        guard let entry = refreshEntry(for: page), let page,
              duration.isFinite, duration > 0 else { return nil }
        if let title = entry.episodeTitle, let episode, episode.title.localizedCaseInsensitiveCompare(title) != .orderedSame { return nil }
        let sameMedia = WebVideoHistoryEntry.mediaIdentity(entry.mediaURL) == WebVideoHistoryEntry.mediaIdentity(resource.url)
        let sameEpisode = entry.episodeTitle.map { title in
            episode?.title.localizedCaseInsensitiveCompare(title) == .orderedSame
                || entry.episodePage.map { WebEpisodeList.matches($0, page) } == true
        } ?? false
        let sameSingleVideo = entry.episodeTitle == nil && !resource.title.isEmpty && abs(entry.duration - duration) <= 3
            && resource.title.localizedCaseInsensitiveCompare(entry.title) == .orderedSame
            && !records.values.contains { $0.id != entry.id && WebEpisodeList.matches($0.originalPage, entry.originalPage) }
        guard sameMedia || sameEpisode || sameSingleVideo, replaceSource(for: entry.id, with: resource) else { return nil }
        requestedRefresh = nil
        return entry
    }

    func delete(_ id: UUID) {
        guard records[id] != nil, (try? removeRecordFile(id)) != nil else { return }
        if let item = records.removeValue(forKey: id), let cloudSync, cloudSync.enabled.contains(.playback) {
            cloudSync.deleted([item.cloudKey], in: .playback)
        }
    }

    func clearAll() throws {
        clearGeneration &+= 1
        requestedRefresh = nil
        var remaining = records
        var firstError: Error?
        for id in records.keys {
            do {
                try removeRecordFile(id)
                remaining.removeValue(forKey: id)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let cloudSync, cloudSync.enabled.contains(.playback) {
            cloudSync.deleted(records.values.filter { remaining[$0.id] == nil }.map(\.cloudKey), in: .playback)
        }
        records = remaining
        if let firstError { throw firstError }
    }

    private enum Edit: Sendable {
        case write(WebVideoHistoryEntry, Data)
        case remove(UUID)
    }

    nonisolated private static func prepareEdits(_ changes: [String: CloudDataJournal.Record],
                                                   records: [UUID: WebVideoHistoryEntry]) async throws -> [Edit] {
        let existing = Dictionary(grouping: records.values, by: \.cloudKey)
        var reserved = Set(records.keys)
        var edits = [Edit]()
        let encoder = JSONEncoder()
        for (key, row) in changes {
            try Task.checkCancellation()
            let matches = existing[key] ?? []
            if case .playback(let other) = row.value {
                guard other.cloudKey == key, other.portableCopy == other else { throw CloudDataError.invalid }
                let local = matches.max { $0.lastPlayed < $1.lastPlayed }
                if let local, local.lastPlayed > other.lastPlayed { continue }
                let id = local?.id ?? (reserved.contains(other.id) ? UUID() : other.id)
                reserved.insert(id)
                let keepSource = local?.portableCopy?.mediaURL == other.mediaURL
                let incoming = WebVideoHistoryEntry(id: id, title: other.title,
                    originalPage: local?.originalPage ?? other.originalPage, episodePage: other.episodePage,
                    episodeTitle: other.episodeTitle, mediaURL: keepSource ? local?.mediaURL ?? other.mediaURL : other.mediaURL,
                    referrer: keepSource ? local?.referrer : nil, audioURL: keepSource ? local?.audioURL : other.audioURL,
                    delivery: other.delivery, elapsed: other.elapsed, duration: other.duration,
                    lastPlayed: other.lastPlayed, titleIsVerified: other.titleIsVerified)
                if incoming == local { continue }
                edits.append(.write(incoming, try encoder.encode(incoming)))
            } else if row.value == nil {
                for item in matches where item.lastPlayed <= row.date {
                    edits.append(.remove(item.id))
                }
            }
        }
        return edits
    }

    func applyCloudRecords(_ changes: [String: CloudDataJournal.Record], isCurrent: () -> Bool) async throws {
        guard !changes.isEmpty else { return }
        let edits = try await Self.prepareEdits(changes, records: records)
        var offset = 0
        while offset < edits.count {
            try Task.checkCancellation()
            guard isCurrent() else { return }
            let deadline = ContinuousClock.now + .milliseconds(4)
            // Publish once per slice. A seek or deletion between slices invalidates
            // the plan. Only successfully written files become visible.
            do {
                var batch = records
                defer { records = batch }
                repeat {
                    switch edits[offset] {
                    case let .write(entry, bytes):
                        try write(bytes, id: entry.id)
                        batch[entry.id] = entry
                    case .remove(let id):
                        try removeRecordFile(id)
                        batch.removeValue(forKey: id)
                    }
                    offset += 1
                } while offset < edits.count && ContinuousClock.now < deadline
            }
            if offset < edits.count { await Task.yield() }
        }
    }

    private func removeRecordFile(_ id: UUID) throws {
        do {
            try FileManager.default.removeItem(at: file(for: id))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // The record is already absent from disk.
        }
    }

    private func file(for id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    private func write(_ data: Data, id: UUID) throws {
        if !directoryPrepared {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            directoryPrepared = true
        }
        do {
            try data.write(to: file(for: id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { directoryPrepared = false; throw error }
    }

    private func save(_ record: WebVideoHistoryEntry) -> Bool {
        do {
            try write(JSONEncoder().encode(record), id: record.id)
            records[record.id] = record
            cloudSync?.mark(.playback)
            return true
        } catch { directoryPrepared = false; return false }
    }
}

enum WebVideoHistoryPresentation {
    case fullscreen, inline, inactive

    static let recordsInlineKey = "video.history.recordsInline"

    var recordsProgress: Bool {
        switch self {
        case .fullscreen: true
        case .inline: UserDefaults.standard.bool(forKey: Self.recordsInlineKey)
        case .inactive: false
        }
    }
}

/// One reporter per active source. It is created before any clock callbacks,
/// and never reads mutable episode metadata from the next playback request.
@MainActor final class WebVideoHistoryProgress {
    let resource: WebMediaResource
    let page: URL?
    let episode: WebEpisode?
    private let history: WebVideoHistory
    private let clearGeneration: UInt64
    private var id: UUID?
    private var lastWritten: Double?
    private var refreshPosition: Double?
    private var lastSaveAttempt: ContinuousClock.Instant?
    private weak var webView: WKWebView?
    private var resolvedTitle: String?
    private var titleAttempts = 0
    private var resolvingTitle = false

    init(resource: WebMediaResource, page: URL?, episode: WebEpisode? = nil, id: UUID? = nil, webView: WKWebView? = nil,
         history: WebVideoHistory? = nil) {
        let history = history ?? .shared
        self.resource = resource; self.page = page; self.episode = episode; self.id = id
        self.webView = webView
        self.history = history
        self.clearGeneration = history.clearGeneration
    }

    func update(elapsed: Double, duration: Double, playing: Bool, presentation: WebVideoHistoryPresentation,
                force: Bool = false) {
        guard clearGeneration == history.clearGeneration, presentation != .inactive,
              !UserDefaults.standard.bool(forKey: "is_incognito"), elapsed.isFinite, elapsed >= 0.4,
              duration.isFinite, duration > 0, playing || lastWritten != nil else { return }
        if id == nil, let entry = history.refreshFromOriginal(resource: resource, page: page, episode: episode, duration: duration) {
            id = entry.id; lastWritten = entry.elapsed; refreshPosition = entry.resumePosition
        }
        // Opening the original page can renew an existing URL even when
        // inline playback is excluded from history progress.
        guard presentation.recordsProgress,
              lastWritten.map({ abs($0 - elapsed) >= (force ? 0.25 : 5) }) ?? true else { return }
        resolveTitleIfNeeded()
        if let refreshPosition, elapsed < refreshPosition { return }
        refreshPosition = nil
        guard force || lastSaveAttempt.map({ $0.duration(to: .now) >= .seconds(2) }) ?? true else { return }
        lastSaveAttempt = .now
        if let saved = history.record(resource: resource, page: page, episode: episode,
                                      elapsed: elapsed, duration: duration, id: id, title: resolvedTitle) {
            id = saved; lastWritten = elapsed
        }
    }

    private func resolveTitleIfNeeded() {
        guard !resource.titleIsVerified, resolvedTitle == nil, !resolvingTitle, titleAttempts < 2,
              let webView, let page, webView.url == page else { return }
        titleAttempts += 1
        resolvingTitle = true
        Task { @MainActor [weak self, weak webView] in
            let title = await WebVideoTitle.resolve(in: webView, page: page)
            guard let self else { return }
            self.resolvingTitle = false
            guard let title, !UserDefaults.standard.bool(forKey: "is_incognito") else { return }
            self.resolvedTitle = title
            if let id = self.id, self.clearGeneration == self.history.clearGeneration {
                self.history.updateTitle(title, for: id)
            }
        }
    }
}
