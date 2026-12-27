import Foundation
import CoreData

@MainActor
enum BookmarkLibraryService {
    struct ImportResult {
        var added = 0
        var folders = 0
        var duplicates = 0
        var skipped = 0
    }
    enum FolderContents {
        case moveToParent
        case delete
    }

    private struct Location: Hashable {
        let parent: UUID?
        let value: String
    }

    static func importArchive(_ archive: BookmarkArchive, into parentID: UUID?, context: NSManagedObjectContext) throws -> ImportResult {
        try context.save()
        let existingFolders = try context.fetch(BookmarkFolderRecord.request())
        let existingLinks = try context.fetch(BookmarkService.savedRequest())
        var foldersByLocation: [Location: UUID] = [:]
        for folder in existingFolders { foldersByLocation[.init(parent: folder.parentID, value: folder.title)] = folder.id }
        var links = Set(existingLinks.map { Location(parent: $0.folderID, value: $0.urlString) })
        var mappedIDs: [UUID: UUID] = [:]
        var result = ImportResult(skipped: archive.skipped)
        // The archive's link order is the exported manual order. New imports
        // append in that order, including when several links share one date.
        var nextOrder = existingLinks.map(\.sortOrder).max() ?? 0
        do {
            for folder in archive.folders {
                let parent = folder.parentID.flatMap { mappedIDs[$0] } ?? parentID
                let location = Location(parent: parent, value: folder.title)
                if let existing = foldersByLocation[location] { mappedIDs[folder.id] = existing }
                else {
                    let item = BookmarkFolderRecord(title: folder.title, parentID: parent)
                    item.dateAdded = folder.dateAdded
                    context.insert(item)
                    mappedIDs[folder.id] = item.id
                    foldersByLocation[location] = item.id
                    result.folders += 1
                }
            }
            for link in archive.links {
                let folderID = link.folderID.flatMap { mappedIDs[$0] } ?? parentID
                guard links.insert(.init(parent: folderID, value: link.url)).inserted else {
                    result.duplicates += 1
                    continue
                }
                let item = BookmarkRecord(title: link.title, urlString: link.url)
                item.folderID = folderID
                item.dateAdded = link.dateAdded
                item.isFavorite = link.isFavorite
                if nextOrder < Int64.max { nextOrder += 1 }
                item.sortOrder = nextOrder
                context.insert(item)
                result.added += 1
            }
            try context.save()
            return result
        } catch { context.rollback(); throw error }
    }

    static func archive(context: NSManagedObjectContext) throws -> BookmarkArchive {
        let folders = try context.fetch(BookmarkFolderRecord.request(sortBy: [NSSortDescriptor(key: "dateAdded", ascending: true)]))
        let items = try context.fetch(BookmarkService.savedRequest(sortBy: BookmarkService.sortDescriptors))
        return BookmarkArchive(folders: folders.map { .init(id: $0.id, parentID: $0.parentID, title: $0.title, dateAdded: $0.dateAdded) },
            links: items.map { .init(folderID: $0.folderID, title: $0.title, url: $0.urlString, dateAdded: $0.dateAdded, isFavorite: $0.isFavorite) })
    }

    static func removeFolder(_ folder: BookmarkFolderRecord, contents: FolderContents = .moveToParent,
                             context: NSManagedObjectContext) throws {
        guard folder.managedObjectContext === context, !folder.isDeleted else { return }
        if case .delete = contents {
            try removeSelection(bookmarks: [], folders: [folder.id], context: context)
            return
        }
        try context.save()
        do {
            let id = folder.id as NSUUID
            let bookmarks = BookmarkService.savedRequest(predicate: NSPredicate(format: "folderID == %@", id))
            let children = BookmarkFolderRecord.request(predicate: NSPredicate(format: "parentID == %@", id))
            for item in try context.fetch(bookmarks) { item.folderID = folder.parentID }
            for child in try context.fetch(children) { child.parentID = folder.parentID }
            context.delete(folder)
            try context.save()
        } catch { context.rollback(); throw error }
    }

    /// Delete a selection in one save, even if search results include both a
    /// parent and one of its descendants. A missing folder never deletes orphans.
    static func removeSelection(bookmarks: Set<UUID>, folders: Set<UUID>, context: NSManagedObjectContext) throws {
        guard !folders.isEmpty || !bookmarks.isEmpty else { return }
        try context.save()
        do {
            var deleted = Set<UUID>()
            if !folders.isEmpty {
                let all = try context.fetch(BookmarkFolderRecord.request())
                let children = Dictionary(grouping: all, by: \.parentID)
                var pending = all.filter { folders.contains($0.id) }
                while let current = pending.popLast() {
                    guard deleted.insert(current.id).inserted else { continue }
                    pending.append(contentsOf: children[current.id] ?? [])
                    context.delete(current)
                }
            }
            let request = BookmarkService.savedRequest()
            request.fetchBatchSize = 100
            for item in try context.fetch(request) {
                if bookmarks.contains(item.id) || item.folderID.map(deleted.contains) == true { context.delete(item) }
            }
            try context.save()
        } catch { context.rollback(); throw error }
    }
}
