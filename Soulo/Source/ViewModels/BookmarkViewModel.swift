import SwiftUI
import CoreData

@MainActor
class BookmarkViewModel: ObservableObject {
    @Published var bookmarks: [BookmarkRecord] = []
    private var tracksList = false

    func loadBookmarks(context: NSManagedObjectContext) {
        tracksList = true
        bookmarks = BookmarkService.fetchAll(context: context)
    }

    func addBookmark(title: String, url: String, platformName: String?, context: NSManagedObjectContext) {
        BookmarkService.add(title: title, url: url, platformName: platformName, context: context)
        loadBookmarks(context: context)
    }

    func deleteBookmark(_ item: BookmarkRecord, context: NSManagedObjectContext) {
        BookmarkService.delete(item, context: context)
        loadBookmarks(context: context)
    }

    func isBookmarked(url: String, context: NSManagedObjectContext) -> Bool {
        BookmarkService.isBookmarked(url: url, context: context)
    }

    func toggleBookmark(title: String, url: String, platformName: String?, context: NSManagedObjectContext) throws -> BookmarkRecord? {
        let result = try BookmarkService.toggleBookmark(title: title, url: url, platformName: platformName, context: context)
        // The browser only needs the current URL. The library observes Core
        // Data directly and doesn't need a second copy of the entire list.
        if tracksList { loadBookmarks(context: context) }
        return result
    }
}
