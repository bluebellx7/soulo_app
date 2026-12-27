import CryptoKit
import Foundation
import WebKit
import UIKit

/// This cache owns only the latest automatic copy of a normal tab. A separate
/// archive filename per revision keeps a pending preview from reading a new URL.
struct TabPageRecord: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let revision: UUID
    let host: String
    let title: String
    let address: Data
    let bytes: Int64
    let saved: Date
    var accessed: Date
    var filename: String { "\(id.uuidString)-\(revision.uuidString).webarchive" }

    static func key(_ url: URL) -> Data {
        Data(SHA256.hash(data: Data(url.absoluteString.utf8)))
    }

    static func matches(_ host: String, domain: String) -> Bool {
        let site = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return !site.isEmpty && (host == site || host.hasSuffix("." + site))
    }
}

/// All mutable index state and file operations are confined to one utility
/// queue. Submissions from the main actor are FIFO, including nonblocking closes.
final class TabPageStore: @unchecked Sendable {
    static let folder = "SouloTabPages"
    static let shared = TabPageStore(root: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(folder, isDirectory: true))
    static let maximumPageBytes = 32 * 1_024 * 1_024
    let root: URL
    private let queue = DispatchQueue(label: "Soulo.tab-pages", qos: .utility)
    private let files = FileManager.default
    private var index = [UUID: TabPageRecord]()
    private var indexed = false
    private let fixedBudget: Int64?
    private var used: Int64 = 0

    init(root: URL, budget: Int64? = nil) {
        self.root = root
        fixedBudget = budget
    }

    static func capacity(available: Int64) -> Int64 {
        // Leave breathing room on a nearly full device. No preallocation.
        guard available > 512 << 20 else { return 0 }
        return min(512 << 20, (available - (512 << 20)) / 16)
    }

    private var budget: Int64 {
        if let fixedBudget { return fixedBudget }
        let free = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        return Self.capacity(available: free ?? 0)
    }

    private func sidecar(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".json") }

    private func metadata(_ id: UUID) -> TabPageRecord? {
        let file = sidecar(id)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(TabPageRecord.self, from: data),
              record.id == id, (1...Int64(Self.maximumPageBytes)).contains(record.bytes) else { return nil }
        return record
    }

    private func exists(_ record: TabPageRecord) -> Bool {
        let file = root.appendingPathComponent(record.filename)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return false }
        return values.fileSize == Int(record.bytes)
    }

    private func checkRoot(create: Bool) throws -> Bool {
        if !files.fileExists(atPath: root.path) {
            if !create { return false }
            index.removeAll()
            used = 0
            try files.createDirectory(at: root, withIntermediateDirectories: true,
                                      attributes: [.protectionKey: FileProtectionType.complete])
        }
        let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw ReadingToolError.unsafePath }
        return true
    }

    private func scan() throws {
        guard try checkRoot(create: false) else {
            used = 0; index = [:]; indexed = true
            return
        }
        let entries = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var records = [UUID: TabPageRecord]()
        for file in entries where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let record = metadata(id), exists(record) else { continue }
            // Storage listings and maintenance must preserve visits that
            // have not reached the five-minute metadata write interval.
            records[id] = mostRecent(record)
        }
        // Recover interrupted commits. Don't discard unreadable files when
        // protected data is locked.
        let keep = Set(records.values.flatMap { [$0.filename, sidecar($0.id).lastPathComponent] })
        for file in entries where !keep.contains(file.lastPathComponent) {
            if files.isReadableFile(atPath: file.path) { try? files.removeItem(at: file) }
        }
        index = records
        used = records.values.reduce(0) { $0 + $1.bytes }
        indexed = true
    }

    private func mostRecent(_ stored: TabPageRecord) -> TabPageRecord {
        guard let visited = index[stored.id], visited.revision == stored.revision,
              visited.accessed > stored.accessed else { return stored }
        return visited
    }

    private func forget(_ id: UUID) throws {
        let record = index.removeValue(forKey: id) ?? metadata(id)
        if indexed, let record { used = max(0, used - record.bytes) }
        for file in [sidecar(id), record.map { root.appendingPathComponent($0.filename) }].compactMap({ $0 }) {
            do { try files.removeItem(at: file) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { continue }
            catch { indexed = false; throw error }
        }
    }

    private func trim(to limit: Int64, keeping id: UUID? = nil) throws {
        guard used > limit || index.count > 500 else { return }
        for item in index.values.sorted(by: { $0.accessed < $1.accessed }) where item.id != id {
            try forget(item.id)
            if used <= limit && index.count <= 500 { break }
        }
    }

    @MainActor func save(_ data: Data, id: UUID, url: URL, title: String) async -> Bool {
        guard !Task.isCancelled, !data.isEmpty, data.count <= Self.maximumPageBytes,
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return await withCheckedContinuation { result in
            queue.async { [self] in
                do {
                    _ = try checkRoot(create: true)
                    if !indexed { try scan() }
                    let limit = budget
                    guard Int64(data.count) <= limit else { result.resume(returning: false); return }
                    let record = TabPageRecord(id: id, revision: UUID(), host: host,
                        title: String(title.prefix(160)), address: TabPageRecord.key(url),
                        bytes: Int64(data.count), saved: Date(), accessed: Date())
                    // A reload may produce exactly the same archive. Compare
                    // on the file queue before replacing a multi-MB file.
                    if var previous = index[id], previous.address == record.address,
                       previous.bytes == record.bytes, previous.title == record.title, exists(previous),
                       let old = try? Data(contentsOf: root.appendingPathComponent(previous.filename), options: .mappedIfSafe),
                       old == data {
                        previous.accessed = record.accessed
                        index[id] = previous
                        try trim(to: limit, keeping: id)
                        result.resume(returning: true)
                        return
                    }
                    let file = root.appendingPathComponent(record.filename)
                    try data.write(to: file, options: [.atomic, .completeFileProtection])
                    do {
                        try JSONEncoder().encode(record).write(to: sidecar(id), options: [.atomic, .completeFileProtection])
                    } catch { try? files.removeItem(at: file); throw error }
                    if let old = index.updateValue(record, forKey: id) {
                        used -= old.bytes
                        try? files.removeItem(at: root.appendingPathComponent(old.filename))
                    }
                    used += record.bytes
                    try trim(to: limit, keeping: id)
                    result.resume(returning: true)
                } catch { result.resume(returning: false) }
            }
        }
    }

    /// Opening a single tab never depends on enumerating the other tabs.
    func lookup(id: UUID, url: URL, recordVisit: Bool = true) async -> TabPageRecord? {
        await withCheckedContinuation { reply in
            queue.async { [self] in
                guard (try? checkRoot(create: false)) == true, var record = metadata(id),
                      record.address == TabPageRecord.key(url), exists(record) else {
                    reply.resume(returning: nil); return
                }
                guard recordVisit else { reply.resume(returning: mostRecent(record)); return }
                // Keep a partial index even before the first scan. Always
                // throttle writes against the on-disk date, not the last tap.
                let persisted = record.accessed
                record.accessed = Date()
                if indexed, index[id]?.revision != record.revision { indexed = false }
                index[id] = record
                reply.resume(returning: record)
                if record.accessed.timeIntervalSince(persisted) > 300 {
                    try? JSONEncoder().encode(record).write(to: sidecar(id), options: [.atomic, .completeFileProtection])
                }
            }
        }
    }

    func list(bySize: Bool = false) async -> [TabPageRecord] {
        await withCheckedContinuation { reply in
            queue.async { [self] in
                do { try scan() } catch { reply.resume(returning: []); return }
                reply.resume(returning: index.values.sorted {
                    if bySize && $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                    return $0.accessed > $1.accessed
                })
            }
        }
    }

    func remove(ids: Set<UUID>? = nil, domain: String? = nil, completion: (@Sendable (Bool) -> Void)? = nil) {
        queue.async { [self] in
            do {
                if try checkRoot(create: false) {
                    if let ids {
                        for id in ids { try forget(id) }
                    } else if let domain {
                        try scan()
                        for item in index.values where TabPageRecord.matches(item.host, domain: domain) {
                            try forget(item.id)
                        }
                    } else {
                        try files.removeItem(at: root)
                        index = [:]; used = 0; indexed = true
                    }
                } else { index = [:]; used = 0; indexed = true }
                completion?(true)
            } catch { indexed = false; completion?(false) }
        }
    }

    func maintain(live: Set<UUID>, before cutoff: Date) {
        queue.async { [self] in
            do {
                try scan()
                for item in index.values where !live.contains(item.id) && item.accessed < cutoff {
                    try forget(item.id)
                }
                try trim(to: budget)
            } catch { indexed = false }
        }
    }
}

/// A session belongs to the tab, not the WebKit process. Never inject an
/// archive into a browser's live history, extension runtime or persistent store.
@MainActor
final class TabPageSession {
    static let preferenceKey = "browser_automatic_tab_pages"
    static var enabled: Bool {
        (UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true)
            && !UserDefaults.standard.bool(forKey: BrowsingHistoryExitPolicy.preferenceKey)
    }
    private static let sessions = NSHashTable<TabPageSession>.weakObjects()
    private static var capturing = false
    private static var pausedUntil = Date.distantPast
    private(set) var id: UUID?
    private weak var model: WebViewModel?
    private var capture: Task<Void, Never>?
    private var reading: Task<Void, Never>?
    private var capturedURL: URL?
    private var allowedDocument: UUID?
    private var blockedDocument: UUID?
    private var restoreURL: URL?
    private var interacting = false
    var restoring: Bool { restoreURL != nil }

    private func canRead(_ url: URL) -> Bool {
        id != nil && Self.enabled && Self.supports(url) && model?.isPrivateBrowserTab == false
    }

    func waitForLookup() async {
        await reading?.value
    }
    private var offlineOffset: CGFloat?
    var retainedOffset: CGFloat = 0

    func bind(to model: WebViewModel, id: UUID, isPrivate: Bool) {
        self.model = model
        self.id = isPrivate ? nil : id
        if !isPrivate { Self.sessions.add(self) }
    }

    static func memoryWarning() {
        LocalHTMLPreview.discardPrepared()
        pausedUntil = Date().addingTimeInterval(60)
        for session in sessions.allObjects { session.capture?.cancel() }
    }

    static func clear(ids: Set<UUID>? = nil, domain: String? = nil) async -> StorageCleanupReport {
        for session in sessions.allObjects {
            guard let id = session.id else { continue }
            if let ids, !ids.contains(id) { continue }
            if let domain, !TabPageRecord.matches(session.model?.currentURL?.host?.lowercased() ?? "", domain: domain) { continue }
            session.blockedDocument = session.model?.snapshotDocumentGeneration
            session.invalidate()
        }
        let success = await withCheckedContinuation { reply in
            TabPageStore.shared.remove(ids: ids, domain: domain) { reply.resume(returning: $0) }
        }
        StorageUsageService.tabPagesChanged()
        return success ? .init() : .init(retainedCategories: [.tabPages],
            failures: [ToolText.text("storage_files_still_in_use")])
    }

    private func invalidate() {
        LocalHTMLPreview.discardPrepared(for: self)
        capture?.cancel()
        capture = nil
        capturedURL = nil
        allowedDocument = nil
        finishReading()
    }

    func close() {
        guard let id else { return }
        invalidate()
        self.id = nil
        Self.sessions.remove(self)
        discard(id)
    }

    private func discard(_ id: UUID) {
        TabPageStore.shared.remove(ids: [id])
        StorageUsageService.tabPagesChanged()
    }

    func changedAddress(from old: URL?, to url: URL?) {
        guard let id, old != nil, old != url else { return }
        let sameDocument = allowedDocument != nil && model?.webView?.url == url && model?.isLoading == false
        let permission = allowedDocument
        invalidate()
        allowedDocument = permission
        retainedOffset = 0
        discard(id)
        // pushState/replaceState don't necessarily send didFinish.
        if sameDocument, let model {
            allowedDocument = model.snapshotDocumentGeneration
            schedule()
        }
    }

    func beginNavigation() {
        capture?.cancel()
        capturedURL = nil
        allowedDocument = nil
        interacting = false
    }

    static func permits(_ response: URLResponse, isGET: Bool) -> Bool {
        guard isGET, let response = response as? HTTPURLResponse, let url = response.url,
              supports(url), (200...299).contains(response.statusCode),
              ![204, 205, 206].contains(response.statusCode),
              response.expectedContentLength <= TabPageStore.maximumPageBytes else { return false }
        let directives = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        return !directives.contains("no-store") && response.value(forHTTPHeaderField: "Clear-Site-Data") == nil
    }

    private static func supports(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil && url.user == nil && url.password == nil
    }

    func rejectRequest() {
        guard let id else { return }
        invalidate()
        discard(id)
    }

    func received(_ response: URLResponse, isGET: Bool) {
        guard let id, let model else { return }
        if blockedDocument != model.snapshotDocumentGeneration, Self.permits(response, isGET: isGET) {
            allowedDocument = model.snapshotDocumentGeneration
        } else {
            invalidate()
            discard(id)
        }
    }

    private static var idle: Bool {
        let process = ProcessInfo.processInfo
        return enabled && !process.isLowPowerModeEnabled && process.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
            && UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
            && Date() >= pausedUntil
    }

    private func isCurrent(_ url: URL, _ document: UUID, _ web: WKWebView) -> Bool {
        guard !Task.isCancelled, let model, model.webView === web, model.isPrivateBrowserTab == false,
              model.snapshotDocumentGeneration == document, document == allowedDocument,
              model.currentURL == url, web.url == url, model.errorMessage == nil,
              web.configuration.websiteDataStore.isPersistent else { return false }
        return true
    }

    func schedule() {
        guard let id, let model, let url = model.currentURL, Self.enabled, Self.supports(url),
              let document = allowedDocument, capturedURL != url, let web = model.webView else { return }
        capture?.cancel()
        capture = Task(priority: .utility) { @MainActor [weak self, weak web] in
            // Debounce redirects and fast scrolling. Never enqueue a backlog of
            // simultaneous WebKit serializations across scenes or tabs.
            for attempt in 0..<8 {
                do { try await Task.sleep(for: .milliseconds(1250)) } catch { return }
                guard let self, let web, isCurrent(url, document, web), let model = self.model else { return }
                guard Self.idle, web.window != nil, model.mediaSession.isActive else { return }
                guard !Self.capturing, (!web.isLoading || (attempt >= 4 && model.hasVisibleContent)),
                      !web.scrollView.isTracking, !web.scrollView.isDecelerating,
                      !model.isDownloading, model.webVideoPlayback == nil, model.offlinePage == nil else { continue }
                Self.capturing = true
                defer { Self.capturing = false }
                let probe = """
                (() => {
                    let bytes = 0;
                    for (const resource of performance.getEntriesByType('resource')) {
                        bytes += resource.encodedBodySize || 0;
                        if (bytes > \(TabPageStore.maximumPageBytes)) return 'large';
                    }
                    if (document.querySelector('input[type=password],input[autocomplete^=cc-],input[autocomplete=one-time-code]') ||
                        [...document.querySelectorAll('input,textarea')].some(e => !['hidden','checkbox','radio','button','submit'].includes(e.type) && e.value && e.value !== e.defaultValue)) return 'private';
                    if ([...document.querySelectorAll('video,audio')].some(e => !e.paused && !e.ended)) return 'busy';
                    return 'ready';
                })()
                """
                let status: String? = await withCheckedContinuation { reply in
                    let once = WebKitReply<String> { reply.resume(returning: $0) }
                    web.evaluateJavaScript(probe, in: nil, in: .defaultClient) { result in
                        once.finish((try? result.get()) as? String)
                    }
                }
                guard isCurrent(url, document, web), Self.idle else { return }
                if status == "busy" { continue }
                guard status == "ready" else {
                    if status == "private" { invalidate(); discard(id) }
                    return
                }
                let data: Data? = await withCheckedContinuation { continuation in
                    // A terminated content process must not stall other tabs.
                    let once = WebKitReply<Data>(timeout: .seconds(6)) { continuation.resume(returning: $0) }
                    web.createWebArchiveData { once.finish(try? $0.get()) }
                }
                guard let data, isCurrent(url, document, web), Self.idle else { return }
                if await TabPageStore.shared.save(data, id: id, url: url, title: model.pageTitle),
                   isCurrent(url, document, web) {
                    capturedURL = url
                    StorageUsageService.tabPagesChanged()
                }
                return
            }
        }
    }

    var offset: CGFloat {
        if let offlineOffset { return offlineOffset }
        if let model, model.hasVisibleContent, model.errorMessage == nil, let scroll = model.webView?.scrollView {
            return max(0, scroll.contentOffset.y + scroll.adjustedContentInset.top)
        }
        return retainedOffset
    }

    func suspend() {
        retainedOffset = offset
        invalidate()
    }

    /// A focus change isn't a visit. Look up only this tab and never start
    /// its live WebKit runtime or write to its LRU metadata.
    func prepareReader(viewport: CGSize) async {
        guard Self.idle, !BrowserStartupTrace.disablesWarmup, let id, let model,
              model.isPrivateBrowserTab == false, model.webView == nil,
              let url = model.currentURL, Self.supports(url), !restoring else { return }
        let document = model.snapshotDocumentGeneration
        let record = await TabPageStore.shared.lookup(id: id, url: url, recordVisit: false)
        guard !Task.isCancelled, Self.idle, self.id == id, !restoring,
              model.currentURL == url, model.webView == nil, model.snapshotDocumentGeneration == document,
              blockedDocument != document else { return }
        guard let record else { return }
        LocalHTMLPreview.prepare(record, session: self, viewport: viewport)
    }

    func restore(_ url: URL) {
        guard let id, canRead(url), restoreURL != url else { return }
        finishReading()
        restoreURL = url
        reading = Task { @MainActor [weak self] in
            let record = await TabPageStore.shared.lookup(id: id, url: url)
            guard !Task.isCancelled, let self, let model, model.currentURL == url, restoreURL == url else { return }
            guard let record, Self.enabled, model.isPrivateBrowserTab == false,
                  !model.hasVisibleContent || model.errorMessage != nil else {
                finishReading()
                if model.errorMessage != nil { model.takeSnapshot() }
                return
            }
            model.finishTabSwitch()
            model.showSnapshotWhileRestoring = false
            model.offlinePage = record
        }
    }

    func userScrolled(to value: CGFloat) {
        interacting = true
        offlineOffset = max(0, value)
    }

    func livePageReady() {
        guard !interacting else { return }
        if let offlineOffset, let view = model?.webView, view.url == restoreURL {
            Self.position(view, at: offlineOffset)
        }
        finishReading()
    }

    func resumeOnline() {
        guard let model else { return }
        if model.hasVisibleContent, model.errorMessage == nil, model.webView?.url == restoreURL {
            if let offlineOffset, let view = model.webView { Self.position(view, at: offlineOffset) }
            finishReading()
        } else {
            interacting = false
            model.retryCurrentPage()
        }
    }

    static func position(_ web: WKWebView, at offset: CGFloat) {
        let scroll = web.scrollView
        let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        let y = max(-scroll.adjustedContentInset.top, min(offset - scroll.adjustedContentInset.top, end))
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
    }

    func previewFailed(_ record: TabPageRecord) {
        guard let model, model.offlinePage?.revision == record.revision else { return }
        finishReading()
        // A failed archive must release its overlay. Let the live navigation
        // continue, or expose the normal retry UI if it has already failed.
        if model.isLoading && !model.hasVisibleContent && model.errorMessage == nil {
            model.showSnapshotWhileRestoring = model.snapshot != nil
        }
    }

    func finishReading() {
        if restoring { LocalHTMLPreview.discardPrepared(for: self) }
        reading?.cancel()
        reading = nil
        restoreURL = nil
        interacting = false
        offlineOffset = nil
        if model?.offlinePage != nil { model?.offlinePage = nil }
    }
}
