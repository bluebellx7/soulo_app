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
    static var sortDescriptors: [NSSortDescriptor] { BookmarkSort.manual.descriptors(folders: false) }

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
        var replacement = ids.makeIterator()
        for (index, original) in all.enumerated() {
            var item = original
            if unique.contains(original[keyPath: id]), let next = replacement.next(), let chosen = records[next] {
                item = chosen
            }
            let position = Int64(index + 1)
            if item[keyPath: order] != position { item[keyPath: order] = position }
        }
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

    @discardableResult
    static func create(title: String, address: String, folderID: UUID?, favorite: Bool,
                       context: NSManagedObjectContext) throws -> BookmarkRecord {
        guard let url = editedURLString(address, original: "") else { throw URLError(.badURL) }
        if let folderID {
            let request = BookmarkFolderRecord.request(predicate: NSPredicate(format: "id == %@", folderID as NSUUID))
            guard try context.count(for: request) > 0 else { throw CocoaError(.managedObjectReferentialIntegrity) }
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = BookmarkRecord(title: title.isEmpty ? (URL(string: url)?.host ?? url) : title, urlString: url)
        item.folderID = folderID
        item.isFavorite = favorite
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
