import XCTest
import CoreData
import SwiftData
@testable import Soulo

final class BookmarkImportExportTests: XCTestCase {
    @MainActor
    func testStarterBookmarksRunOnceAndRespectExistingOrSyncingLibraries() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LibraryStore(url: folder.appendingPathComponent("Starter.sqlite"))
        let context = store.mainContext
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(PlatformRegion.china.rawValue, forKey: "last_selected_region")
        try BookmarkService.seedStarterBookmarksIfNeeded(in: context, defaults: prefs)
        let records = try context.fetch(BookmarkService.quickLinkRequest(pinnedOnly: true))
        XCTAssertEqual(records.map { URL(string: $0.urlString)?.host },
                       ["www.baidu.com", "www.bilibili.com", "weibo.com", "www.douyin.com", "metaso.cn", "soulo.dkluge.com"])
        XCTAssertEqual(records.last?.urlString, "https://soulo.dkluge.com/directory.html")
        XCTAssertEqual(try context.count(for: BookmarkService.savedRequest()), 6)
        let ids = records.map(\.id)
        for row in records { context.delete(row) }
        try context.save()
        try BookmarkService.seedStarterBookmarksIfNeeded(in: context, defaults: prefs)
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 0)
        prefs.removePersistentDomain(forName: suite)
        prefs.set(true, forKey: BookmarkCloudSyncService.enabledKey)
        try BookmarkService.seedStarterBookmarksIfNeeded(in: context, defaults: prefs)
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 0)
        prefs.removePersistentDomain(forName: suite)
        prefs.set(PlatformRegion.china.rawValue, forKey: "last_selected_region")
        try BookmarkService.seedStarterBookmarksIfNeeded(in: context, defaults: prefs)
        XCTAssertEqual(try context.fetch(BookmarkService.quickLinkRequest(pinnedOnly: true)).map(\.id), ids)
        prefs.removePersistentDomain(forName: suite)
        try BookmarkService.seedStarterBookmarksIfNeeded(in: context, defaults: prefs)
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 6)
        for region in PlatformRegion.allCases {
            let sites = BookmarkService.starterSites(for: region)
            XCTAssertTrue((1...6).contains(sites.count))
            XCTAssertEqual(Set(sites.compactMap { BookmarkService.quickLinkKey($0.address) }).count, sites.count)
        }
    }

    @MainActor
    func testManualAddSortAndNestedSelectionAreIndependent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LibraryStore(url: folder.appendingPathComponent("Sort.sqlite"))
        let context = store.mainContext
        let first = BookmarkFolderRecord(title: "A")
        let second = BookmarkFolderRecord(title: "B")
        let child = BookmarkFolderRecord(title: "Child", parentID: first.id)
        let grandchild = BookmarkFolderRecord(title: "Deep", parentID: child.id)
        let other = BookmarkFolderRecord(title: "Keep")
        for folder in [first, second, child, grandchild, other] { context.insert(folder) }
        try context.save()
        let keep = try BookmarkService.create(title: "", address: "kept.example/path", folderID: other.id,
                                             favorite: true, context: context)
        XCTAssertTrue(keep.isFavorite)
        XCTAssertEqual(keep.title, "kept.example")
        XCTAssertEqual(keep.folderID, other.id)
        XCTAssertThrowsError(try BookmarkService.create(title: "bad", address: "javascript:void(0)", folderID: nil, favorite: false, context: context))
        XCTAssertThrowsError(try BookmarkService.create(title: "bad", address: "https://example.com", folderID: UUID(), favorite: false, context: context))
        let a = try BookmarkService.create(title: "Page 10", address: "a.example", folderID: first.id, favorite: false, context: context)
        let b = try BookmarkService.create(title: "Page 2", address: "b.example", folderID: first.id, favorite: false, context: context)
        a.dateAdded = Date(timeIntervalSince1970: 1)
        b.dateAdded = Date(timeIntervalSince1970: 2)
        try context.save()
        func sorted(_ order: BookmarkSort) throws -> [UUID] {
            try context.fetch(BookmarkRecord.request(sortBy: order.descriptors(folders: false))).filter { $0.folderID == first.id }.map(\.id)
        }
        try BookmarkService.reorder([a.id, b.id], context: context)
        XCTAssertEqual(try sorted(.nameAscending), [b.id, a.id])
        XCTAssertEqual(try sorted(.nameDescending), [a.id, b.id])
        XCTAssertEqual(try sorted(.newest), [b.id, a.id])
        XCTAssertEqual(try sorted(.oldest), [a.id, b.id])
        XCTAssertEqual(try sorted(.manual), [a.id, b.id])
        try BookmarkService.reorderFolders([second.id, first.id], context: context)
        XCTAssertLessThan(second.sortOrder, first.sortOrder)
        let root = try BookmarkService.create(title: "root", address: "root.example", folderID: nil, favorite: false, context: context)
        let deep = try BookmarkService.create(title: "deep", address: "deep.example", folderID: grandchild.id, favorite: false, context: context)
        try BookmarkLibraryService.removeSelection(bookmarks: [root.id, deep.id], folders: [first.id, child.id, second.id], context: context)
        XCTAssertEqual(try context.fetch(BookmarkFolderRecord.request()), [other])
        XCTAssertEqual(try context.fetch(BookmarkRecord.request()), [keep])
    }

    @MainActor
    func testEditingBookmarkUpdatesItsDestinationInPlace() throws {
        let store = try LibraryStore(inMemory: true)
        let context = store.mainContext
        let item = BookmarkRecord(title: "Original", urlString: "https://old.example", platformName: "Source")
        let folder = UUID()
        item.folderID = folder
        item.isFavorite = true
        item.sortOrder = 17
        item.faviconData = Data([1])
        context.insert(item)
        try context.save()
        let id = item.id, dateAdded = item.dateAdded
        let address = try XCTUnwrap(BookmarkService.editedURLString(" new.example/guide?q=hello%20world#intro ", original: item.urlString))
        try BookmarkService.update(item, title: "Updated", urlString: address, context: context)

        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 1)
        XCTAssertEqual(item.id, id)
        XCTAssertEqual(item.dateAdded, dateAdded)
        XCTAssertEqual(item.title, "Updated")
        XCTAssertEqual(item.urlString, "https://new.example/guide?q=hello%20world#intro")
        XCTAssertEqual(item.folderID, folder)
        XCTAssertEqual(item.sortOrder, 17)
        XCTAssertTrue(item.isFavorite)
        XCTAssertNil(item.faviconData)
        XCTAssertNil(BookmarkService.editedURLString("javascript:alert(1)", original: item.urlString))
        XCTAssertNil(BookmarkService.editedURLString("just words", original: item.urlString))
        XCTAssertNil(BookmarkService.editedURLString("https://new.example/guide\nmore", original: item.urlString))
        XCTAssertEqual(BookmarkService.editedURLString("ftp://old.example/file", original: item.urlString),
                       "ftp://old.example/file")
    }

    private let chrome = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
    <TITLE>Bookmarks</TITLE><H1>Bookmarks</H1>
    <DL><p>
      <DT><H3 ADD_DATE="1700000000" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
      <DL><p>
        <DT><H3 ADD_DATE="1700000001">研究 &amp; 工作</H3>
        <DL><p>
          <DT><A HREF="https://example.com/?a=1&amp;b=2#part" ADD_DATE="1700000002" ICON="data:image/png;base64,ignored">中文 &#128218; &lt;资料&gt;</A>
          <DT><A HREF="javascript:alert(1)">Bookmarklet</A>
        </DL><p>
        <DT><H3>Empty folder</H3><DL><p></DL><p>
      </DL><p>
      <DT><A HREF="https://root.example/">Root</A>
    </DL><p>
    """

    func testChromeHierarchyEntitiesEmptyFoldersAndUnsupportedLinks() throws {
        let archive = try BookmarkHTML.parse(Data(chrome.utf8))
        XCTAssertEqual(archive.folders.map(\.title), ["Bookmarks bar", "研究 & 工作", "Empty folder"])
        XCTAssertNil(archive.folders[0].parentID)
        XCTAssertEqual(archive.folders[1].parentID, archive.folders[0].id)
        XCTAssertEqual(archive.folders[2].parentID, archive.folders[0].id)
        XCTAssertEqual(archive.links.count, 2)
        XCTAssertEqual(archive.links[0].folderID, archive.folders[1].id)
        XCTAssertEqual(archive.links[0].url, "https://example.com/?a=1&b=2#part")
        XCTAssertEqual(archive.links[0].title, "中文 📚 <资料>")
        XCTAssertEqual(archive.links[0].dateAdded.timeIntervalSince1970, 1700000002)
        XCTAssertNil(archive.links[1].folderID)
        XCTAssertEqual(archive.skipped, 1)
    }

    func testEdgeLowercaseSingleQuotedAttributesAndUTF16() throws {
        let edge = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1><dl><p><dt><h3 personal_toolbar_folder='true'>Favorites bar</h3>
        <dl><dt><a href='https://example.org/?q=x>y&amp;b=2' add_date='1680000000'>A &quot;B&quot; &amp;amp;</a></dl>
        <!-- <a href="https://bad.example">ignore</a> -->
        <script>"<a href='https://bad.example'>bad</a>"</script></dl>
        """
        for data in [Data(edge.utf8), try XCTUnwrap(edge.data(using: .utf16))] {
            let archive = try BookmarkHTML.parse(data)
            XCTAssertEqual(archive.links.count, 1)
            let link = try XCTUnwrap(archive.links.first)
            XCTAssertEqual(link.title, "A \"B\" &amp;")
            XCTAssertEqual(link.folderID, archive.folders.first?.id)
            XCTAssertNotNil(URL(string: link.url))
        }
    }

    func testExportRoundTripPreservesFoldersLinksAndEscapes() throws {
        let source = try BookmarkHTML.parse(Data(chrome.utf8))
        let data = BookmarkHTML.encode(source)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix("<!DOCTYPE NETSCAPE-Bookmark-file-1>"))
        let imported = try BookmarkHTML.parse(data)
        XCTAssertEqual(imported.folders.map(\.title), source.folders.map(\.title))
        XCTAssertEqual(imported.links.map(\.url), source.links.map(\.url))
        XCTAssertEqual(imported.links.map(\.title), source.links.map(\.title))
        for (actual, expected) in zip(imported.links, source.links) {
            XCTAssertEqual(actual.dateAdded.timeIntervalSince1970, expected.dateAdded.timeIntervalSince1970, accuracy: 1)
        }
        XCTAssertEqual(imported.links[0].folderID, imported.folders[1].id)
        XCTAssertEqual(imported.skipped, 0)
    }

    func testInvalidAndOversizedInputDoNotPartiallyImport() throws {
        XCTAssertThrowsError(try BookmarkHTML.parse(Data("<html><a href='https://example.com'>Not a bookmark file</a></html>".utf8)))
        XCTAssertThrowsError(try BookmarkHTML.parse(Data(repeating: 65, count: BookmarkHTML.maximumBytes + 1)))
        let deep = String(repeating: "<DL><H3>Nested</H3>", count: 66)
        XCTAssertThrowsError(try BookmarkHTML.parse(Data(deep.utf8)))
        let empty = try BookmarkHTML.parse(Data("<!DOCTYPE NETSCAPE-Bookmark-file-1><DL><p></DL>".utf8))
        XCTAssertTrue(empty.links.isEmpty)
    }

    func testExportDoesNotDropDeepOrDetachedContents() throws {
        var archive = BookmarkArchive()
        var parent: UUID?
        for index in 0..<100 {
            let folder = BookmarkArchive.Folder(parentID: parent, title: "Level \(index)", dateAdded: Date(timeIntervalSince1970: 1))
            archive.folders.append(folder)
            parent = folder.id
        }
        archive.links.append(.init(folderID: parent, title: "Deep", url: "https://deep.example", dateAdded: Date()))
        archive.links.append(.init(folderID: UUID(), title: "Detached", url: "https://detached.example", dateAdded: Date()))
        let html = String(decoding: BookmarkHTML.encode(archive), as: UTF8.self)
        XCTAssertTrue(html.contains("https://deep.example"))
        XCTAssertTrue(html.contains("https://detached.example"))
        XCTAssertEqual(html.components(separatedBy: "<DT><H3").count - 1, 100)
    }

    @MainActor
    func testDeletedBookmarkStillHasStableListIdentityAfterKeepingFolderContents() throws {
        let container = try LibraryStore(inMemory: true)
        let context = container.mainContext
        let folder = BookmarkFolderRecord(title: "Folder")
        context.insert(folder)
        let record = BookmarkRecord(title: "Moved", urlString: "https://example.com")
        record.folderID = folder.id
        context.insert(record)
        try context.save()
        let original = try XCTUnwrap(BookmarkListEntry(record))
        try BookmarkLibraryService.removeFolder(folder, contents: .moveToParent, context: context)
        XCTAssertNil(record.folderID)
        let row = try XCTUnwrap(BookmarkListEntry(record))
        XCTAssertEqual(row.id, original.id)
        XCTAssertTrue(row.record(in: context) === record)
        BookmarkService.delete(record, context: context)
        XCTAssertEqual(row.id, original.id)
        XCTAssertEqual(row.title, "Moved")
        XCTAssertNil(row.record(in: context))
        XCTAssertNil(BookmarkListEntry(record))
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 0)
    }

    @MainActor
    func testImportMergeDeduplicationAndFolderRemovalPreserveContents() throws {
        let container = try LibraryStore(inMemory: true)
        let context = container.mainContext
        let existing = BookmarkRecord(title: "Existing", urlString: "https://existing.example")
        context.insert(existing)
        let source = try BookmarkHTML.parse(Data(chrome.utf8))
        let first = try BookmarkLibraryService.importArchive(source, into: nil, context: context)
        XCTAssertEqual(first.added, 2)
        XCTAssertEqual(first.folders, 3)
        let again = try BookmarkLibraryService.importArchive(try BookmarkHTML.parse(Data(chrome.utf8)), into: nil, context: context)
        XCTAssertEqual(again.added, 0)
        XCTAssertEqual(again.folders, 0)
        XCTAssertEqual(again.duplicates, 2)
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 3)
        let folders = try context.fetch(BookmarkFolderRecord.request())
        let bar = try XCTUnwrap(folders.first { $0.title == "Bookmarks bar" })
        try BookmarkLibraryService.removeFolder(bar, context: context)
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 3)
        XCTAssertTrue(try context.fetch(BookmarkFolderRecord.request()).allSatisfy { $0.parentID == nil })
        XCTAssertEqual(existing.title, "Existing")
        let exported = try BookmarkLibraryService.archive(context: context)
        XCTAssertEqual(try BookmarkHTML.parse(BookmarkHTML.encode(exported)).links.count, 3)
        try BookmarkService.clearAll(in: context)
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 0)
        XCTAssertEqual(try context.count(for: BookmarkFolderRecord.request()), 0)
    }

    @MainActor
    func testFolderDeletionRemovesAllDescendantsAndKeepsOtherBookmarks() throws {
        let container = try LibraryStore(inMemory: true)
        let context = container.mainContext
        let parent = BookmarkFolderRecord(title: "Parent")
        let removed = BookmarkFolderRecord(title: "Delete", parentID: parent.id)
        let child = BookmarkFolderRecord(title: "Child", parentID: removed.id)
        let grandchild = BookmarkFolderRecord(title: "Grandchild", parentID: child.id)
        let sibling = BookmarkFolderRecord(title: "Keep", parentID: parent.id)
        [parent, removed, child, grandchild, sibling].forEach(context.insert)
        for folder in [nil, parent, removed, child, grandchild, sibling] {
            let bookmark = BookmarkRecord(title: folder?.title ?? "Root", urlString: "https://example.com")
            bookmark.folderID = folder?.id
            bookmark.isFavorite = true
            context.insert(bookmark)
        }

        try BookmarkLibraryService.removeFolder(removed, contents: .delete, context: context)

        let archive = try BookmarkLibraryService.archive(context: context)
        XCTAssertEqual(Set(archive.folders.map(\.id)), [parent.id, sibling.id])
        XCTAssertEqual(archive.folders.first { $0.id == sibling.id }?.parentID, parent.id)
        XCTAssertEqual(Set(archive.links.map(\.folderID)), [nil, parent.id, sibling.id])
        XCTAssertEqual(archive.links.count, 3)
        XCTAssertTrue(archive.links.allSatisfy(\.isFavorite))
    }

    @MainActor
    func testImportIntoSelectedFolderAndSameURLInDifferentFolders() throws {
        let container = try LibraryStore(inMemory: true)
        let context = container.mainContext
        let destination = BookmarkFolderRecord(title: "Imported")
        context.insert(destination)
        let source = try BookmarkHTML.parse(Data(chrome.utf8))
        _ = try BookmarkLibraryService.importArchive(source, into: nil, context: context)
        let result = try BookmarkLibraryService.importArchive(source, into: destination.id, context: context)
        XCTAssertEqual(result.added, 2)
        XCTAssertEqual(result.duplicates, 0)
        XCTAssertEqual(try context.fetch(BookmarkRecord.request()).filter { $0.folderID == destination.id }.count, 1)
    }

    @MainActor
    func testExistingOnDiskBookmarksMigrateWithoutLosingData() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Legacy SwiftData libraries require iOS 17") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("bookmarks.store")
        let id = UUID()
        let date = Date(timeIntervalSince1970: 1680000000)
        try autoreleasepool {
            let old = try ModelContainer(for: LegacyBookmarks.BookmarkItem.self,
                configurations: ModelConfiguration(url: url, cloudKitDatabase: .none))
            let item = LegacyBookmarks.BookmarkItem(title: "旧收藏", urlString: "https://existing.example/?a=1&b=2")
            item.id = id; item.dateAdded = date; item.platformName = "Example"
            item.faviconData = Data([1, 2, 3])
            old.mainContext.insert(item)
            try old.mainContext.save()
        }
        let updated = try LibraryStore(url: directory.appendingPathComponent("library.sqlite"), legacyURL: url)
        let items = try updated.mainContext.fetch(BookmarkRecord.request())
        let saved = try XCTUnwrap(items.first)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(saved.id, id)
        XCTAssertEqual(saved.title, "旧收藏")
        XCTAssertEqual(saved.dateAdded, date)
        XCTAssertEqual(saved.platformName, "Example")
        XCTAssertEqual(saved.faviconData, Data([1, 2, 3]))
        XCTAssertNil(saved.folderID)
        updated.mainContext.reset()
        for store in updated.container.persistentStoreCoordinator.persistentStores {
            try updated.container.persistentStoreCoordinator.remove(store)
        }
    }
}

@available(iOS 17.0, *)
private enum LegacyBookmarks {
    @Model final class BookmarkItem {
        var id: UUID
        var title: String
        var urlString: String
        var platformName: String?
        var dateAdded: Date
        @Attribute(.externalStorage) var faviconData: Data?
        init(title: String, urlString: String) {
            id = UUID(); self.title = title; self.urlString = urlString; dateAdded = Date()
        }
    }
}
