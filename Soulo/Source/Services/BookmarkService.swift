import Foundation
import CoreData
import CoreSpotlight
import CryptoKit

/// SwiftUI can ask for a previous row's ID and label after the Core Data
/// deletion has been saved. Keep only values in the list's diffing snapshot.
struct BookmarkListEntry: Identifiable, Equatable {
    let id: UUID
    let objectID: NSManagedObjectID
    let title: String
    let urlString: String
    let platformName: String?
    let isFavorite: Bool
    let dateAdded: Date

    init?(_ item: BookmarkRecord) {
        guard !item.isDeleted, item.managedObjectContext != nil else { return nil }
        id = item.id
        objectID = item.objectID
        title = item.title
        urlString = item.urlString
        platformName = item.platformName
        isFavorite = item.isFavorite
        dateAdded = item.dateAdded
    }

    func record(in context: NSManagedObjectContext) -> BookmarkRecord? {
        guard let item = try? context.existingObject(with: objectID) as? BookmarkRecord,
              !item.isDeleted, item.managedObjectContext === context, item.id == id else { return nil }
        return item
    }
}

enum BookmarkSort: String, CaseIterable {
    case manual, nameAscending, nameDescending, newest, oldest

    func descriptors(folders: Bool) -> [NSSortDescriptor] {
        let id = NSSortDescriptor(key: "id", ascending: true)
        switch self {
        case .manual:
            return [NSSortDescriptor(key: "sortOrder", ascending: true),
                    NSSortDescriptor(key: "dateAdded", ascending: folders), id]
        case .nameAscending, .nameDescending:
            return [NSSortDescriptor(key: "title", ascending: self == .nameAscending,
                                     selector: #selector(NSString.localizedStandardCompare(_:))), id]
        case .newest, .oldest:
            return [NSSortDescriptor(key: "dateAdded", ascending: self == .oldest), id]
        }
    }
}

struct BookmarkService {
    private static let starterBookmarksKey = "bookmarks.didCheckStarterLibrary"
    private static let starterLimit = 6

    // A first-run suggestion is an ordinary editable bookmark. Give matching suggestions
    // the same identity on different devices so that enabling sync later does not duplicate them.
    private static func starterID(_ key: String) -> UUID {
        let digest = SHA256.hash(data: Data(("soulo.bookmark.starter." + key).utf8))
        var bytes = UUID().uuid
        withUnsafeMutableBytes(of: &bytes) { $0.copyBytes(from: Array(digest.prefix($0.count))) }
        bytes.6 = (bytes.6 & 0x0f) | 0x80
        bytes.8 = (bytes.8 & 0x3f) | 0x80
        return UUID(uuid: bytes)
    }

    @MainActor
    static func starterSites(for region: PlatformRegion) -> [(title: String, address: String)] {
        let catalog = PlatformDataStore.defaultPlatforms()
        var choices = catalog.filter { $0.region == region && $0.isVisible }.sorted { $0.sortOrder < $1.sortOrder }
        if region == .china {
            let order = ["platform_baidu", "platform_bilibili", "platform_weibo", "platform_douyin", "platform_metaso"]
            choices = order.compactMap { key in choices.first { $0.name == key } }
        } else if choices.isEmpty {
            choices = catalog.filter { $0.region == .international && $0.isVisible }.sorted { $0.sortOrder < $1.sortOrder }
        }
        var seen = Set<String>()
        var sites: [(title: String, address: String)] = []
        for platform in choices {
            guard let key = quickLinkKey(platform.homeURL), seen.insert(key).inserted else { continue }
            let title = AppLocalization.string(platform.name)
            sites.append((title, platform.homeURL))
            if sites.count == starterLimit { break }
        }
        if region == .china && sites.count < starterLimit {
            let directory = CustomMarketConfiguration.productionWebsite.deletingLastPathComponent().appendingPathComponent("directory.html")
            sites.append((AppLocalization.string("more_navigation"), directory.absoluteString))
        }
        return sites
    }

    @MainActor
    static func seedStarterBookmarksIfNeeded(in context: NSManagedObjectContext, defaults: UserDefaults = .standard) throws {
        guard !defaults.bool(forKey: starterBookmarksKey), !context.hasChanges else { return }
        // Never insert into a library awaiting its first cloud download, or repopulate
        // one that had content when this feature arrived and was later emptied.
        if !defaults.bool(forKey: BookmarkCloudSyncService.enabledKey),
           try context.count(for: BookmarkRecord.request()) == 0,
           try context.count(for: BookmarkFolderRecord.request()) == 0 {
            let sites = starterSites(for: SearchViewModel.initialRegion(in: defaults))
            var inserted: [BookmarkRecord] = []
            for (index, site) in sites.enumerated() {
                guard let key = quickLinkKey(site.address) else { continue }
                let bookmark = BookmarkRecord(title: site.title, urlString: site.address, insertInto: context)
                bookmark.id = starterID(key)
                bookmark.isFavorite = true
                bookmark.quickLinkOrder = Int64(index + 1)
                bookmark.sortOrder = bookmark.quickLinkOrder
                inserted.append(bookmark)
            }
            do { try context.save() }
            catch {
                for row in inserted { context.delete(row) }
                throw error
            }
        }
        defaults.set(true, forKey: starterBookmarksKey)
    }

    static var sortDescriptors: [NSSortDescriptor] { BookmarkSort.manual.descriptors(folders: false) }

    // Both kinds of link share the home order, but only saved bookmarks belong
    // in the library, bookmark lookups, imports, exports and extension APIs.
    static func savedRequest(predicate: NSPredicate? = nil, sortBy: [NSSortDescriptor] = []) -> NSFetchRequest<BookmarkRecord> {
        let saved = NSPredicate(format: "isQuickLinkOnly == NO")
        return BookmarkRecord.request(predicate: predicate.map {
            NSCompoundPredicate(andPredicateWithSubpredicates: [saved, $0])
        } ?? saved, sortBy: sortBy)
    }

    static func displayRequest(batchSize: Int = 64) -> NSFetchRequest<BookmarkRecord> {
        let request = savedRequest(sortBy: sortDescriptors)
        request.fetchBatchSize = batchSize
        return request
    }

    /// Group favorites in the store so an eight-item row doesn't fault every
    /// bookmark just to discover that none (or only one) are favorites.
    static func quickLinkRequest(pinnedOnly: Bool = false) -> NSFetchRequest<BookmarkRecord> {
        let request = BookmarkRecord.request()
        request.fetchBatchSize = 12
        if pinnedOnly { request.predicate = NSPredicate(format: "isFavorite == YES") }
        request.sortDescriptors = [NSSortDescriptor(key: "isFavorite", ascending: false),
                                   NSSortDescriptor(key: "quickLinkOrder", ascending: true)] + sortDescriptors
        return request
    }

    // WebKit may insert a root slash when opening a saved host. Only that
    // slash is interchangeable. Keep non-root paths, queries and fragments.
    private static func webAddress(_ address: String) -> (key: String, alternate: String?)? {
        guard var parts = URLComponents(string: address), let host = parts.host, !host.isEmpty,
              ["http", "https"].contains(parts.scheme?.lowercased() ?? "") else { return nil }
        let path = parts.percentEncodedPath
        guard path.isEmpty || path == "/" else { return (address, nil) }
        parts.percentEncodedPath = path.isEmpty ? "/" : ""
        guard let alternate = parts.string else { return (address, nil) }
        return (path.isEmpty ? alternate : address, alternate)
    }

    // Chromium sync includes built-in pages. Preserve their exact address as
    // bookmark data only. This must not expand navigation or quick-link schemes.
    static func isDesktopBrowserPage(_ address: String) -> Bool {
        guard let separator = address.firstIndex(of: ":"),
              ["chrome", "edge"].contains(address[..<separator].lowercased()),
              !address.contains(where: { $0.isWhitespace || $0 == "\\" }),
              !address.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let parts = URLComponents(string: address),
              parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.percentEncodedHost, !host.isEmpty,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return false }
        return true
    }

    static func quickLinkKey(_ address: String) -> String? { webAddress(address)?.key }
    static func isQuickLinkURL(_ address: String) -> Bool { quickLinkKey(address) != nil }

    private static func nextQuickLinkOrder(in context: NSManagedObjectContext) throws -> Int64 {
        let request = quickLinkRequest(pinnedOnly: true)
        request.sortDescriptors = [NSSortDescriptor(key: "quickLinkOrder", ascending: false)]
        request.fetchLimit = 1
        let last = try context.fetch(request).first?.quickLinkOrder ?? 0
        return last < Int64.max ? last + 1 : last
    }

    private static func pinnedCopies(of url: String, in context: NSManagedObjectContext) throws -> [BookmarkRecord] {
        let variants = [url, webAddress(url)?.alternate].compactMap { $0 }
        return try context.fetch(BookmarkRecord.request(predicate:
            NSPredicate(format: "isFavorite == YES AND urlString IN %@", variants)))
    }

    enum LinkError: LocalizedError {
        case alreadyPinned
        var errorDescription: String? { FeatureText.text("Added to Home") }
    }

    @discardableResult
    static func createQuickLink(title: String, address: String, context: NSManagedObjectContext) throws -> BookmarkRecord {
        guard let url = editedURLString(address, original: ""), isQuickLinkURL(url) else { throw URLError(.badURL) }
        guard try pinnedCopies(of: url, in: context).isEmpty else { throw LinkError.alreadyPinned }
        return try create(title: title, address: url, folderID: nil, favorite: true, quickLinkOnly: true, context: context)
    }

    /// The home row represents one URL even when an import put copies in several folders.
    static func setQuickLink(_ entry: BookmarkListEntry, enabled: Bool, context: NSManagedObjectContext) throws {
        guard let item = entry.record(in: context), item.urlString == entry.urlString else {
            throw CocoaError(.managedObjectReferentialIntegrity)
        }
        let matching = try pinnedCopies(of: entry.urlString, in: context)
        if enabled {
            guard isQuickLinkURL(entry.urlString) else { throw URLError(.badURL) }
            guard matching.isEmpty else { return }
        } else if matching.isEmpty { return }
        let affected = enabled ? [item] : matching
        let previous = affected.map { ($0, $0.isFavorite, $0.quickLinkOrder) }
        let order = enabled ? try nextQuickLinkOrder(in: context) : 0
        for record in affected {
            if !enabled && record.isQuickLinkOnly {
                context.delete(record)
                continue
            }
            record.isFavorite = enabled
            record.quickLinkOrder = order
        }
        do { try context.save() }
        catch {
            for (record, pinned, order) in previous {
                if record.isDeleted { context.insert(record) }
                record.isFavorite = pinned
                record.quickLinkOrder = order
            }
            throw error
        }
    }

    static func reorderQuickLinks(_ ids: [UUID], context: NSManagedObjectContext) throws {
        let pinned = try context.fetch(quickLinkRequest(pinnedOnly: true))
        // A second pinned copy left in its old slot can become the first
        // match on the next fetch and undo a drag. Move each group together.
        var groups: [String: [UUID]] = [:]
        var visible: [UUID: String] = [:]
        for item in pinned {
            guard let key = quickLinkKey(item.urlString) else { continue }
            if groups[key] == nil { visible[item.id] = key }
            groups[key, default: []].append(item.id)
        }
        guard ids.count > 1, ids.allSatisfy({ visible[$0] != nil }) else { return }
        let expanded = ids.compactMap { visible[$0] }.flatMap { groups[$0] ?? [] }
        try reorder(expanded, in: pinned, id: \.id, order: \.quickLinkOrder, context: context)
    }

    static func displayPage(in bookmarks: some Sequence<BookmarkRecord>, limit: Int,
                            matching includes: (BookmarkRecord) -> Bool) -> (entries: [BookmarkListEntry], hasMore: Bool) {
        // A lazy filtered Collection can re-run the predicate to measure and
        // then copy its prefix. Consume each candidate once, with one lookahead.
        var entries: [BookmarkListEntry] = []
        for item in bookmarks where includes(item) {
            guard let entry = BookmarkListEntry(item) else { continue }
            if entries.count >= limit { return (entries, true) }
            entries.append(entry)
        }
        return (entries, false)
    }

    /// A filtered grid reorders only its own slots in the full bookmark order.
    /// Persist once on drop, rather than saving repeatedly while the finger moves.
    static func reorder(_ ids: [UUID], context: NSManagedObjectContext) throws {
        let all = try context.fetch(savedRequest(sortBy: sortDescriptors))
        try reorder(ids, in: all, id: \.id, order: \.sortOrder, context: context)
    }

    static func reorderFolders(_ ids: [UUID], context: NSManagedObjectContext) throws {
        let request = BookmarkFolderRecord.request(sortBy: BookmarkSort.manual.descriptors(folders: true))
        try reorder(ids, in: context.fetch(request), id: \.id, order: \.sortOrder, context: context)
    }

    private static func reorder<T: NSManagedObject>(_ ids: [UUID], in all: [T], id: KeyPath<T, UUID>,
                                                     order: ReferenceWritableKeyPath<T, Int64>,
                                                     context: NSManagedObjectContext) throws {
        let unique = Set(ids)
        guard unique.count > 1, unique.count == ids.count else { return }
        let subset = all.filter { unique.contains($0[keyPath: id]) }
        let records = Dictionary(subset.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { a, _ in a })
        guard subset.count == ids.count, records.count == ids.count, subset.map({ $0[keyPath: id] }) != ids else { return }
        let oldOrder = all.map { $0[keyPath: order] }
        var replacement = ids.makeIterator()
        for (index, original) in all.enumerated() {
            var item = original
            if unique.contains(original[keyPath: id]), let next = replacement.next(), let chosen = records[next] {
                item = chosen
            }
            let position = Int64(index + 1)
            if item[keyPath: order] != position { item[keyPath: order] = position }
        }
        do { if context.hasChanges { try context.save() } }
        catch {
            for (item, position) in zip(all, oldOrder) { item[keyPath: order] = position }
            throw error
        }
    }

    /// Starred bookmarks from any folder win; otherwise use the newest saved
    /// pages. Do not show duplicate URLs or non-web links on the landing page.
    static func quickLinks(from bookmarks: some Collection<BookmarkRecord>, limit: Int = 8,
                           favoritesFirst: Bool = false) -> [BookmarkRecord] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var result: [BookmarkRecord] = []
        func append(_ item: BookmarkRecord) {
            guard let key = quickLinkKey(item.urlString), seen.insert(key).inserted else { return }
            result.append(item)
        }
        for item in bookmarks {
            guard item.isFavorite else {
                if favoritesFirst { break }
                continue
            }
            append(item)
            if result.count == limit { return result }
        }
        if !result.isEmpty { return result }
        for item in bookmarks {
            append(item)
            if result.count == limit { break }
        }
        return result
    }

    // MARK: - Add

    static func add(title: String, url: String, platformName: String?, context: NSManagedObjectContext) {
        guard BookmarkRecord.isAvailable(in: context) else { return }
        let item = BookmarkRecord(title: title, urlString: url, platformName: platformName)
        context.insert(item)
        try? context.save()
    }

    @discardableResult
    static func create(title: String, address: String, folderID: UUID?, favorite: Bool,
                       context: NSManagedObjectContext) throws -> BookmarkRecord {
        try create(title: title, address: address, folderID: folderID, favorite: favorite, quickLinkOnly: false, context: context)
    }

    private static func create(title: String, address: String, folderID: UUID?, favorite: Bool,
                               quickLinkOnly: Bool, context: NSManagedObjectContext) throws -> BookmarkRecord {
        guard let url = editedURLString(address, original: "") else { throw URLError(.badURL) }
        if let folderID {
            let request = BookmarkFolderRecord.request(predicate: NSPredicate(format: "id == %@", folderID as NSUUID))
            guard try context.count(for: request) > 0 else { throw CocoaError(.managedObjectReferentialIntegrity) }
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = BookmarkRecord(title: title.isEmpty ? (URL(string: url)?.host ?? url) : title, urlString: url)
        item.folderID = folderID
        item.isQuickLinkOnly = quickLinkOnly
        if favorite {
            guard isQuickLinkURL(url) else { throw URLError(.badURL) }
            item.quickLinkOrder = try nextQuickLinkOrder(in: context)
            item.isFavorite = true
        }
        context.insert(item)
        do { try context.save() }
        catch { context.delete(item); throw error }
        return item
    }

    static func editedURLString(_ input: String, original: String) -> String? {
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if address == original, !address.isEmpty { return original }
        guard !address.contains(where: \.isNewline) else { return nil }
        // Accept the same bare website addresses as the address bar, as well
        // as explicit FTP links that the bookmark importer already supports.
        guard let url = BrowserNavigationResolver.webURL(for: address) ?? URL(string: address),
              ["http", "https", "ftp"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url.absoluteString
    }

    @MainActor
    static func update(_ item: BookmarkRecord, title: String?, urlString: String?, context: NSManagedObjectContext) throws {
        guard item.managedObjectContext === context, !item.isDeleted else {
            throw CocoaError(.managedObjectReferentialIntegrity)
        }
        let previousTitle = item.title
        let previousURL = item.urlString
        let updatedTitle = title ?? previousTitle
        let updatedURL = urlString ?? previousURL
        guard previousTitle != updatedTitle || previousURL != updatedURL else { return }
        if item.isFavorite, updatedURL != previousURL {
            guard isQuickLinkURL(updatedURL) else { throw URLError(.badURL) }
            let duplicates = try pinnedCopies(of: updatedURL, in: context)
            if duplicates.contains(where: { $0 != item && (item.isQuickLinkOnly || $0.isQuickLinkOnly) }) {
                throw LinkError.alreadyPinned
            }
        }
        let previousIcon = item.faviconData
        item.title = updatedTitle
        if previousURL != updatedURL {
            item.urlString = updatedURL
            item.faviconData = nil
        }
        do {
            try context.save()
        } catch {
            item.title = previousTitle
            item.urlString = previousURL
            item.faviconData = previousIcon
            throw error
        }
    }

    // MARK: - Delete

    static func delete(_ item: BookmarkRecord, context: NSManagedObjectContext) {
        guard item.managedObjectContext === context, !item.isDeleted else { return }
        context.delete(item)
        try? context.save()
    }

    // MARK: - Fetch All

    static func fetchAll(context: NSManagedObjectContext) -> [BookmarkRecord] {
        guard BookmarkRecord.isAvailable(in: context) else { return [] }
        let descriptor = savedRequest(
            sortBy: [NSSortDescriptor(key: "dateAdded", ascending: false)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: - Clear All

    static func clearAll(in context: NSManagedObjectContext, index: CSSearchableIndex = .default()) throws {
        let descriptor = savedRequest()
        let all = try context.fetch(descriptor)
        for item in all {
            context.delete(item)
        }
        for folder in try context.fetch(BookmarkFolderRecord.request()) {
            context.delete(folder)
        }
        try context.save()
        SpotlightIndexingService.deindexAll(domain: "soulo.bookmarks", index: index)
    }

    // MARK: - Is Bookmarked

    static func isBookmarked(url: String, context: NSManagedObjectContext) -> Bool {
        (try? savedBookmark(url: url, context: context)) != nil
    }

    private static func savedBookmark(url: String, context: NSManagedObjectContext) throws -> BookmarkRecord? {
        guard BookmarkRecord.isAvailable(in: context) else { throw CocoaError(.persistentStoreOperation) }
        for address in [url, webAddress(url)?.alternate].compactMap({ $0 }) {
            let request = savedRequest(predicate: NSPredicate(format: "urlString == %@", address))
            request.fetchLimit = 1
            if let match = try context.fetch(request).first { return match }
        }
        return nil
    }

    // MARK: - Toggle Bookmark

    static func toggleBookmark(title: String, url: String, platformName: String?,
                               context: NSManagedObjectContext) throws -> BookmarkRecord? {
        if let item = try savedBookmark(url: url, context: context) {
            context.delete(item)
            do { try context.save() }
            catch { context.insert(item); throw error }
            return nil
        }
        // Track initial values even when a child context forwards the insertion to its parent.
        let newItem = BookmarkRecord(title: title, urlString: url, platformName: platformName, insertInto: context)
        do { try context.save() }
        catch { context.delete(newItem); throw error }
        return newItem
    }
}
