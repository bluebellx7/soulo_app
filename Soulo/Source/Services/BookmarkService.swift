import Foundation
import CoreData
import CoreSpotlight

/// SwiftUI can ask for a previous row's ID and label after the Core Data
/// deletion has been saved. Keep only values in the list's diffing snapshot.
struct BookmarkListEntry: Identifiable {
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

struct BookmarkService {
    static var sortDescriptors: [NSSortDescriptor] { [NSSortDescriptor(key: "sortOrder", ascending: true), NSSortDescriptor(key: "dateAdded", ascending: false), NSSortDescriptor(key: "id", ascending: true)] }

    static func displayRequest(batchSize: Int = 64) -> NSFetchRequest<BookmarkRecord> {
        let request = BookmarkRecord.request(sortBy: sortDescriptors)
        request.fetchBatchSize = batchSize
        return request
    }

    /// Group favorites in the store so an eight-item row doesn't fault every
    /// bookmark just to discover that none (or only one) are favorites.
    static func quickLinkRequest() -> NSFetchRequest<BookmarkRecord> {
        let request = displayRequest(batchSize: 12)
        request.sortDescriptors = [NSSortDescriptor(key: "isFavorite", ascending: false)] + sortDescriptors
        return request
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
        let all = try context.fetch(BookmarkRecord.request(sortBy: sortDescriptors))
        let records = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let unique = Set(ids)
        guard unique.count == ids.count, unique.isSubset(of: Set(records.keys)) else { return }
        var replacement = ids.makeIterator()
        let ordered = all.map { unique.contains($0.id) ? records[replacement.next()!]! : $0 }
        for (index, item) in ordered.enumerated() where item.sortOrder != Int64(index + 1) { item.sortOrder = Int64(index + 1) }
        if context.hasChanges { try context.save() }
    }
    /// Starred bookmarks from any folder win; otherwise use the newest saved
    /// pages. Do not show duplicate URLs or non-web links on the landing page.
    static func quickLinks(from bookmarks: some Collection<BookmarkRecord>, limit: Int = 8,
                           favoritesFirst: Bool = false) -> [BookmarkRecord] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var result: [BookmarkRecord] = []
        func append(_ item: BookmarkRecord) {
            guard let url = item.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
                  seen.insert(item.urlString).inserted else { return }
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
        let item = BookmarkRecord(title: title, urlString: url, platformName: platformName)
        context.insert(item)
        try? context.save()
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
        let descriptor = BookmarkRecord.request(
            sortBy: [NSSortDescriptor(key: "dateAdded", ascending: false)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: - Clear All

    static func clearAll(in context: NSManagedObjectContext, index: CSSearchableIndex = .default()) throws {
        let descriptor = BookmarkRecord.request()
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
        var descriptor = BookmarkRecord.request(
            predicate: NSPredicate(format: "urlString == %@", url)
        )
        descriptor.fetchLimit = 1
        let results = (try? context.fetch(descriptor)) ?? []
        return !results.isEmpty
    }

    // MARK: - Toggle Bookmark

    @discardableResult
    static func toggleBookmark(title: String, url: String, platformName: String?, context: NSManagedObjectContext) -> Bool {
        let descriptor = BookmarkRecord.request(
            predicate: NSPredicate(format: "urlString == %@", url)
        )
        let existing = (try? context.fetch(descriptor)) ?? []

        if let item = existing.first {
            context.delete(item)
            try? context.save()
            return false
        } else {
            let newItem = BookmarkRecord(title: title, urlString: url, platformName: platformName)
            context.insert(newItem)
            try? context.save()
            return true
        }
    }
}
