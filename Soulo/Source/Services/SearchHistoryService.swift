import Foundation
import CoreData
import CoreSpotlight
import UIKit

struct SearchHistoryService {
    static let browsingHistoryLifetime: TimeInterval = 3 * 24 * 60 * 60
    private static let transientQueryNames: Set<String> = [
        "douyin_web_id",
        "innerheight",
        "innerwidth",
        "is_no_width_reload",
        "reload_from",
        "reloadnavstart",
    ]

    // MARK: - Add Entry

    @discardableResult
    static func addEntry(keyword: String, platformID: UUID?, context: NSManagedObjectContext,
                         searchedAt: Date = Date()) -> SearchHistoryRecord? {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let platform = platformID.map { NSPredicate(format: "platformID == %@", $0 as NSUUID) }
            ?? NSPredicate(format: "platformID == nil")
        let request = SearchHistoryRecord.request(
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "visitedURLString == nil AND keyword ==[c] %@", trimmed), platform
            ]),
            sortBy: [NSSortDescriptor(key: "timestamp", ascending: false)]
        )
        guard let matches = try? context.fetch(request) else { return nil }
        let item: SearchHistoryRecord
        if let latest = matches.first {
            item = latest
            if searchedAt >= latest.timestamp {
                latest.keyword = trimmed
                latest.timestamp = searchedAt
            }
        } else {
            item = SearchHistoryRecord(keyword: trimmed, platformID: platformID, timestamp: searchedAt)
            context.insert(item)
        }
        let duplicates = matches.dropFirst()
        let identifiers = duplicates.map { "search-history-\($0.id.uuidString)" }
        duplicates.forEach { context.delete($0) }
        do {
            try context.save()
            if !identifiers.isEmpty {
                CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers, completionHandler: nil)
            }
            return item
        } catch {
            return nil
        }
    }

    // MARK: - Fetch Recent

    static func fetchRecent(limit: Int = 20, context: NSManagedObjectContext) -> [SearchHistoryRecord] {
        guard limit > 0 else { return [] }
        var descriptor = SearchHistoryRecord.request(
            sortBy: [NSSortDescriptor(key: "timestamp", ascending: false)]
        )
        descriptor.fetchLimit = limit
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Fetch only search terms, stopping once the home page has enough unique
    /// chips. Browsing visits can greatly outnumber searches in the same store.
    static func recentSearchKeywords(limit: Int = 20, context: NSManagedObjectContext) -> [String] {
        guard limit > 0 else { return [] }
        var descriptor = SearchHistoryRecord.request(
            predicate: NSPredicate(format: "visitedURLString == nil"),
            sortBy: [NSSortDescriptor(key: "timestamp", ascending: false)]
        )
        let batchSize = 64
        descriptor.fetchLimit = batchSize
        var seen = Set<String>()
        var results: [String] = []
        while let batch = try? context.fetch(descriptor), !batch.isEmpty {
            for item in batch where seen.insert(item.keyword).inserted {
                results.append(item.keyword)
                if results.count == limit { return results }
            }
            if batch.count < batchSize { break }
            descriptor.fetchOffset = descriptor.fetchOffset + batch.count
        }
        return results
    }

    // MARK: - Browsing History

    /// Records a completed HTTP(S) page visit. Repeated visits update the same
    /// URL entry so reloads and WebKit progress callbacks do not create noise.
    @MainActor static func recordWebVisit(
        url: URL,
        title: String?,
        visitedAt: Date = Date(),
        usedVideoTools: Bool = false,
        context: NSManagedObjectContext
    ) {
        guard !(UserDefaults.standard.bool(forKey: BrowsingHistoryExitPolicy.preferenceKey)
                && UIApplication.shared.applicationState == .background) else { return }
        guard SearchHistoryRecord.isAvailable(in: context),
              let canonicalURL = canonicalHistoryURLString(for: url) else { return }

        // The hot path runs when a page finishes loading. Do not materialize
        // and parse the entire library for every visit. History's maintenance
        // pass still normalizes legacy URLs and merges old duplicates.
        let cutoff = visitedAt.addingTimeInterval(-browsingHistoryLifetime)
        let expired = SearchHistoryRecord.request(predicate: NSPredicate(format: "visitedURLString != nil AND timestamp < %@", cutoff as NSDate))
        if let entries = try? context.fetch(expired) {
            entries.forEach { context.delete($0) }
        }

        let descriptor = SearchHistoryRecord.request(
            predicate: NSPredicate(format: "visitedURLString == %@", canonicalURL),
            sortBy: [NSSortDescriptor(key: "timestamp", ascending: false)]
        )
        let matches = (try? context.fetch(descriptor)) ?? []
        let displayTitle = normalizedPageTitle(title, url: url)

        if let existing = matches.first {
            if visitedAt >= existing.timestamp {
                // A load-progress callback can arrive before WebKit supplies the title.
                if let displayTitle { existing.keyword = displayTitle }
                existing.timestamp = visitedAt
            }
            if !existing.usedVideoTools {
                existing.usedVideoTools = usedVideoTools || matches.dropFirst().contains(where: \.usedVideoTools)
            }
            for duplicate in matches.dropFirst() {
                context.delete(duplicate)
            }
        } else {
            let item = SearchHistoryRecord(keyword: displayTitle ?? url.host ?? url.absoluteString,
                                           timestamp: visitedAt, visitedURLString: canonicalURL, insertInto: context)
            item.usedVideoTools = usedVideoTools
        }
        try? context.save()
    }

    static func purgeExpiredBrowsingHistory(
        referenceDate: Date = Date(),
        context: NSManagedObjectContext
    ) {
        purgeExpiredBrowsingHistory(referenceDate: referenceDate, context: context, save: true)
    }

    static func clearBrowsingHistory(context: NSManagedObjectContext, userInitiated: Bool = true) {
        let descriptor = SearchHistoryRecord.request(predicate: NSPredicate(format: "visitedURLString != nil"))
        guard let all = try? context.fetch(descriptor) else { return }
        let removed = userInitiated ? all.compactMap(CloudHistory.init) : []
        for item in all where item.isWebVisit {
            context.delete(item)
        }
        do { try context.save(); recordRemoval(removed, in: context) } catch { return }
    }

    static func isVisibleInHistory(_ item: SearchHistoryRecord, referenceDate: Date = Date()) -> Bool {
        guard item.isWebVisit else { return true }
        return item.timestamp >= referenceDate.addingTimeInterval(-browsingHistoryLifetime)
    }

    // SwiftUI can diff or dismiss a menu for the old row after Core Data
    // invalidates the deleted object's nonoptional UUID and title.
    struct DisplayEntry: Identifiable {
        let id: UUID
        let identity: EntryIdentity
        let keyword: String
        let timestamp: Date
        let platformID: UUID?
        let visitedURLString: String?
    }

    struct DisplayPage {
        var hasHistory = false
        var hasMore = false
        var entries: [DisplayEntry] = []
    }

    enum Filter {
        case all, searches, pages
    }

    /// The input is newest first. Deduplicate before matching the query so an
    /// older title or spelling cannot bring back a superseded entry.
    static func displayPage(
        in history: some Sequence<SearchHistoryRecord>,
        limit: Int,
        referenceDate: Date,
        filter: Filter = .all,
        matching includes: (SearchHistoryRecord) -> Bool
    ) -> DisplayPage {
        var page = DisplayPage()
        var seen = Set<EntryIdentity>()
        for item in history {
            guard !item.isDeleted, !(item.isFault && item.managedObjectContext == nil),
                  isVisibleInHistory(item, referenceDate: referenceDate) else { continue }
            page.hasHistory = true
            // Pages and search terms have disjoint identities. Only the text
            // query must wait until after deduplication.
            if filter == .searches && item.isWebVisit { continue }
            if filter == .pages && !item.isWebVisit { continue }
            let key = identity(of: item)
            guard seen.insert(key).inserted, includes(item) else { continue }
            if page.entries.count == limit {
                page.hasMore = true
                break
            }
            page.entries.append(DisplayEntry(id: item.id, identity: key, keyword: item.keyword,
                                             timestamp: item.timestamp, platformID: item.platformID,
                                             visitedURLString: item.visitedURLString))
        }
        return page
    }

    enum EntryIdentity: Hashable {
        case page(String)
        case search(String, UUID?)
    }

    static func identity(of entry: SearchHistoryRecord) -> EntryIdentity {
        if let address = entry.visitedURLString {
            return .page(entry.canonicalVisitURL(for: address) ?? address)
        }
        return .search(entry.keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), entry.platformID)
    }

    static func canonicalHistoryURLString(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        components.scheme = scheme
        components.host = components.host?.lowercased()
        components.user = nil
        components.password = nil
        components.fragment = nil
        if let queryItems = components.percentEncodedQueryItems {
            let stableItems = queryItems.filter { item in
                let name = (item.name.removingPercentEncoding ?? item.name).lowercased()
                return !transientQueryNames.contains(name)
                    && !name.hasPrefix("utm_")
                    && name != "fbclid"
                    && name != "gclid"
            }
            if stableItems.isEmpty || stableItems.count != queryItems.count {
                components.percentEncodedQueryItems = stableItems.isEmpty ? nil : stableItems
            }
        }
        return components.url?.absoluteString
    }

    // Only deliberate deletion after a successful save is portable. Retention
    // and duplicate cleanup must never generate cross-device tombstones.
    private static func recordRemoval(_ items: [CloudHistory], in context: NSManagedObjectContext) {
        guard !items.isEmpty else { return }
        NotificationCenter.default.post(name: .souloHistoryRemoved, object: context, userInfo: ["items": items])
    }

    // MARK: - Delete Entry

    static func deleteEntry(_ item: SearchHistoryRecord, context: NSManagedObjectContext, index: CSSearchableIndex = .default()) {
        try? deleteEntries([item], context: context, index: index)
    }

    /// Home shows terms across platforms. Visits (even ones with the same
    /// title) belong to the library and must keep their Spotlight entries.
    static func deleteSearches(matching keyword: String?, context: NSManagedObjectContext,
                               index: CSSearchableIndex = .default()) throws {
        let predicate = keyword.map {
            NSPredicate(format: "visitedURLString == nil AND keyword ==[c] %@", $0)
        } ?? NSPredicate(format: "visitedURLString == nil")
        let request = SearchHistoryRecord.request(predicate: predicate)
        request.returnsObjectsAsFaults = false
        let entries = try context.fetch(request)
        try deleteEntries(entries, context: context, index: index)
    }

    // One visible history row may represent several visits. Save and notify
    // sync once so a partial deletion cannot bring an older title back.
    static func deleteDisplayedEntry(_ selected: EntryIdentity, in history: some Sequence<SearchHistoryRecord>,
                                     context: NSManagedObjectContext, index: CSSearchableIndex = .default()) throws {
        let entries = history.filter { !$0.isDeleted && $0.managedObjectContext === context && identity(of: $0) == selected }
        try deleteEntries(entries, context: context, index: index)
    }

    private static func deleteEntries(_ entries: [SearchHistoryRecord], context: NSManagedObjectContext,
                                      index: CSSearchableIndex) throws {
        guard !entries.isEmpty else { return }
        let identifiers = entries.map { "search-history-\($0.id.uuidString)" }
        let removed = entries.compactMap(CloudHistory.init)
        for entry in entries { context.delete(entry) }
        do {
            try context.save()
            recordRemoval(removed, in: context)
        } catch {
            // Undo only this operation, not unrelated pending library changes.
            for entry in entries where entry.isDeleted { context.insert(entry) }
            throw error
        }
        index.deleteSearchableItems(withIdentifiers: identifiers, completionHandler: nil)
    }

    // MARK: - Clear All

    static func clearAll(context: NSManagedObjectContext, index: CSSearchableIndex = .default()) {
        try? clearAll(in: context, index: index)
    }

    /// Alias for PrivacySettingsView (throws version)
    static func clearAll(in context: NSManagedObjectContext, index: CSSearchableIndex = .default()) throws {
        let descriptor = SearchHistoryRecord.request()
        let all = try context.fetch(descriptor)
        let removed = all.compactMap(CloudHistory.init)
        for item in all {
            context.delete(item)
        }
        try context.save()
        recordRemoval(removed, in: context)
        SpotlightIndexingService.deindexAll(domain: "soulo.history", index: index)
    }

    // MARK: - Suggestions

    static func suggestions(prefix: String, context: NSManagedObjectContext) -> [String] {
        let lowercased = prefix.lowercased()
        let descriptor = SearchHistoryRecord.request(
            predicate: NSPredicate(format: "visitedURLString == nil"),
            sortBy: [NSSortDescriptor(key: "timestamp", ascending: false)]
        )
        guard let all = try? context.fetch(descriptor) else { return [] }

        var seen = Set<String>()
        var results: [String] = []

        for item in all {
            guard !item.isWebVisit else { continue }
            let keyword = item.keyword
            guard keyword.lowercased().contains(lowercased) else { continue }
            guard !seen.contains(keyword) else { continue }
            seen.insert(keyword)
            results.append(keyword)
            if results.count >= 10 { break }
        }

        return results
    }

    private static func purgeExpiredBrowsingHistory(
        referenceDate: Date,
        context: NSManagedObjectContext,
        save: Bool
    ) {
        let cutoff = referenceDate.addingTimeInterval(-browsingHistoryLifetime)
        let descriptor = SearchHistoryRecord.request(
            predicate: NSPredicate(format: "visitedURLString != nil"),
            sortBy: [NSSortDescriptor(key: "timestamp", ascending: false)]
        )
        guard let all = try? context.fetch(descriptor) else { return }
        var changed = false
        var latestByURL: [String: SearchHistoryRecord] = [:]
        for item in all where item.isWebVisit {
            guard item.timestamp >= cutoff,
                  let storedURL = item.visitedURLString,
                  let canonicalURL = item.canonicalVisitURL(for: storedURL)
            else {
                context.delete(item)
                changed = true
                continue
            }

            if let latest = latestByURL[canonicalURL] {
                if item.usedVideoTools, !latest.usedVideoTools { latest.usedVideoTools = true }
                context.delete(item)
                changed = true
                continue
            }
            latestByURL[canonicalURL] = item

            if storedURL != canonicalURL {
                item.visitedURLString = canonicalURL
                changed = true
            }
        }
        if save, changed {
            try? context.save()
        }
    }

    private static func normalizedPageTitle(_ title: String?, url: URL) -> String? {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty, trimmed.caseInsensitiveCompare(url.absoluteString) != .orderedSame {
            return trimmed
        }
        return nil
    }
}

/// UIApplication's notification covers the whole process, unlike individual
/// iPad scenes. Also clear on launch because force-quitting has no callback.
@MainActor final class BrowsingHistoryExitPolicy {
    nonisolated static let preferenceKey = "privacy_clear_browsing_on_exit"
    private let container: NSPersistentContainer
    private let defaults: UserDefaults
    private let notifications: NotificationCenter
    private var observer: NSObjectProtocol?
    private var cleanup: Task<Void, Never>?
    private var backgroundTime: BackgroundTaskLease?

    init(container: NSPersistentContainer, defaults: UserDefaults = .standard,
         notifications: NotificationCenter = .default) {
        self.container = container; self.defaults = defaults; self.notifications = notifications
    }

    deinit {
        if let observer { notifications.removeObserver(observer) }
        cleanup?.cancel()
    }

    func start() {
        guard observer == nil else { return }
        observer = notifications.addObserver(forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, Self.shouldClear(enabled:self.defaults.bool(forKey:Self.preferenceKey),
                        state:UIApplication.shared.applicationState) else { return }
                    self.scheduleCleanup(inBackground:true)
                }
            }
        scheduleCleanup(inBackground:false)
    }

    static func shouldClear(enabled: Bool, state: UIApplication.State) -> Bool {
        enabled && state == .background
    }

    func scheduleCleanup(inBackground: Bool, using application: BackgroundTaskApplication? = nil) {
        guard defaults.bool(forKey: Self.preferenceKey) else { return }
        // A launch cleanup can still be writing when the app leaves the foreground.
        if inBackground, backgroundTime == nil {
            backgroundTime = BackgroundTaskLease.begin("Clear browsing history", using: application) { [weak self] in
                self?.cleanup?.cancel()
            }
            guard backgroundTime != nil else {
                cleanup?.cancel()
                return
            }
        }
        guard cleanup == nil else { return }
        let cutoff = Date()
        cleanup = Task {
            defer {
                backgroundTime?.end()
                backgroundTime = nil
                cleanup = nil
            }
            if defaults === UserDefaults.standard { _ = await TabPageSession.clear() }
            do { _ = try await clearIfEnabled(referenceDate: cutoff) }
            catch is CancellationError { }
            catch { BrowserStartupTrace.mark("history_exit_cleanup_failed") }
        }
    }

    /// Delete bounded batches off the UI queue. Preserve search terms,
    /// bookmarks, unsaved main-context edits and visits made after this pass.
    @discardableResult
    func clearIfEnabled(referenceDate: Date = Date(), index: CSSearchableIndex = .default()) async throws -> Int {
        guard defaults.bool(forKey:Self.preferenceKey) else { return 0 }
        try Task.checkCancellation()
        let worker = container.newBackgroundContext()
        worker.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        worker.undoManager = nil
        // Core Data's private queue does not inherit Swift task cancellation.
        // Do not start another write after expiration while waiting for it.
        let cancellation = Progress(totalUnitCount: -1)
        var deleted = 0
        while defaults.bool(forKey:Self.preferenceKey) {
            try Task.checkCancellation()
            let identifiers: [String] = try await withTaskCancellationHandler {
                try await worker.perform {
                    guard !cancellation.isCancelled else { throw CancellationError() }
                    defer { worker.reset() }
                    let request = SearchHistoryRecord.request(predicate:NSPredicate(format:"visitedURLString != nil AND timestamp <= %@",referenceDate as NSDate))
                    request.fetchLimit = 256; request.fetchBatchSize = 256
                    let rows = try worker.fetch(request)
                    let identifiers = rows.map { "search-history-" + $0.id.uuidString }
                    for row in rows { worker.delete(row) }
                    guard !cancellation.isCancelled else { throw CancellationError() }
                    if worker.hasChanges { try worker.save() }
                    return identifiers
                }
            } onCancel: {
                cancellation.cancel()
            }
            guard !identifiers.isEmpty else { break }
            index.deleteSearchableItems(withIdentifiers:identifiers, completionHandler:nil)
            deleted += identifiers.count
        }
        return deleted
    }
}
