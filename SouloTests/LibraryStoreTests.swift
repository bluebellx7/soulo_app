import CoreData
import SwiftData
import XCTest
@testable import Soulo

@MainActor
final class BookmarkCloudSyncTests: XCTestCase {
    private func peer(_ name: String, root: URL, transport: BookmarkTestTransport) throws -> (LibraryStore, BookmarkCloudSyncService) {
        let suite = "BookmarkTransport-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let library = try LibraryStore(inMemory: true)
        let service = BookmarkCloudSyncService(defaults: defaults, localDirectory: root.appendingPathComponent(name),
            locationProvider: { transport.location() })
        service.attach(container: library.container)
        return (library, service)
    }
    func testFolderOrderDoesNotChangeLegacyFieldAllowList() throws {
        struct Legacy: Decodable { let fields: [String: BookmarkSyncField] }
        let stamp = BookmarkSyncStamp(baseline: false, date: Date(), sequence: 1, writer: "Phone")
        let record = BookmarkSyncRecord(kind: .folder, fields: [
            "title": .init(value: "Folder", stamp: stamp), "sortOrder": .init(value: "2", stamp: stamp)
        ])
        let bytes = try PropertyListEncoder().encode(record)
        XCTAssertEqual(try PropertyListDecoder().decode(Legacy.self, from: bytes).fields.keys.sorted(), ["title"])
        XCTAssertEqual(try PropertyListDecoder().decode(BookmarkSyncRecord.self, from: bytes), record)
    }

    func testBookmarkAndFolderSharingAnIDStopSyncWithoutLosingEither() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "BookmarkCollision-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = try LibraryStore(inMemory: true)
        let context = library.mainContext
        let folder = BookmarkFolderRecord(title: "Folder")
        let item = BookmarkRecord(title: "Page", urlString: "https://example.org")
        item.id = folder.id
        context.insert(folder)
        context.insert(item)
        try context.save()

        let transport = BookmarkTestTransport(root: root.appendingPathComponent("Cloud"))
        let sync = BookmarkCloudSyncService(defaults: defaults, localDirectory: root.appendingPathComponent("Local"),
                                            locationProvider: { transport.location() })
        sync.attach(container: library.container)
        sync.setEnabled(true)
        defer { sync.setEnabled(false) }
        await sync.synchronizeNow()
        XCTAssertTrue(sync.hasSyncIssue)
        XCTAssertEqual(try context.fetch(BookmarkRecord.request()).map(\.title), ["Page"])
        XCTAssertEqual(try context.fetch(BookmarkFolderRecord.request()).map(\.title), ["Folder"])
    }

    func testStandaloneQuickLinkSyncUsesSeparateCollectionAndPreservesBookmark() async throws {
        struct OldJournal: Decodable { let records: [String: BookmarkSyncRecord] }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = root.appendingPathComponent("Cloud")
        let transport = BookmarkTestTransport(root: cloud)
        let (phone, a) = try peer("Phone", root: root, transport: transport)
        let (pad, b) = try peer("Pad", root: root, transport: transport)
        defer { a.setEnabled(false); b.setEnabled(false) }
        let saved = try BookmarkService.create(title: "Saved", address: "saved.example", folderID: nil, favorite: true, context: phone.mainContext)
        let manual = try BookmarkService.createQuickLink(title: "Manual", address: "manual.example", context: phone.mainContext)
        let id = manual.id
        try BookmarkService.reorderQuickLinks([id, saved.id], context: phone.mainContext)
        a.setEnabled(true); b.setEnabled(true)
        await a.synchronizeNow(); await b.synchronizeNow()
        let pinned = BookmarkService.quickLinkRequest(pinnedOnly: true)
        XCTAssertEqual(try pad.mainContext.fetch(pinned).map(\.id), [id, saved.id])
        XCTAssertEqual(try pad.mainContext.fetch(BookmarkService.displayRequest()).map(\.id), [saved.id])
        let link = try XCTUnwrap(pad.mainContext.fetch(pinned).first)
        XCTAssertTrue(link.isQuickLinkOnly)
        try BookmarkService.update(link, title: "Changed", urlString: "https://updated.example/", context: pad.mainContext)
        await b.synchronizeNow(); await a.synchronizeNow()
        XCTAssertEqual(manual.title, "Changed")
        XCTAssertFalse(BookmarkService.isBookmarked(url: "https://updated.example", context: phone.mainContext))
        try BookmarkService.setQuickLink(XCTUnwrap(BookmarkListEntry(link)), enabled: false, context: pad.mainContext)
        await b.synchronizeNow(); await a.synchronizeNow()
        XCTAssertEqual(try phone.mainContext.fetch(BookmarkRecord.request()).map(\.id), [saved.id])
        let accountDirectory = try XCTUnwrap(transport.location()?.0)
        let files = try FileManager.default.contentsOfDirectory(at: accountDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "soulo-bookmarks" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let old = try PropertyListDecoder().decode(OldJournal.self, from: Data(contentsOf: file))
            XCTAssertNil(old.records[id.uuidString])
            XCTAssertNotNil(old.records[saved.id.uuidString])
        }
    }

    func testQuickLinkOrderMergesIndependentlyAndRemovalLeavesBothBookmarks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = BookmarkTestTransport(root: root.appendingPathComponent("Cloud"))
        let (phone, a) = try peer("Phone", root: root, transport: transport)
        let (pad, b) = try peer("Pad", root: root, transport: transport)
        defer { a.setEnabled(false); b.setEnabled(false) }
        let first = try BookmarkService.create(title: "First", address: "a.example", folderID: nil, favorite: true, context: phone.mainContext)
        let second = try BookmarkService.create(title: "Second", address: "b.example", folderID: nil, favorite: true, context: phone.mainContext)
        a.setEnabled(true); b.setEnabled(true)
        await a.synchronizeNow(); await b.synchronizeNow()
        let pinned = BookmarkService.quickLinkRequest(pinnedOnly: true)
        let saved = try XCTUnwrap(pad.mainContext.fetch(pinned).first)
        XCTAssertEqual(saved.id, first.id)
        try BookmarkService.update(saved, title: "Edited on iPad", urlString: nil, context: pad.mainContext)
        try BookmarkService.reorderQuickLinks([second.id, first.id], context: phone.mainContext)
        await a.synchronizeNow(); await b.synchronizeNow(); await a.synchronizeNow()
        XCTAssertEqual(try pad.mainContext.fetch(pinned).map(\.id), [second.id, first.id])
        XCTAssertEqual(first.title, "Edited on iPad")
        XCTAssertEqual(first.sortOrder, 0)
        try BookmarkService.setQuickLink(XCTUnwrap(BookmarkListEntry(saved)), enabled: false, context: pad.mainContext)
        await b.synchronizeNow(); await a.synchronizeNow()
        XCTAssertEqual(try phone.mainContext.fetch(pinned).map(\.id), [second.id])
        XCTAssertEqual(try phone.mainContext.count(for: BookmarkRecord.request()), 2)
        XCTAssertFalse(first.isFavorite)
        XCTAssertEqual(first.quickLinkOrder, 0)

        struct Legacy: Decodable { let fields: [String: BookmarkSyncField] }
        let order = BookmarkSyncField(value: "7", stamp: stamp("phone", 1))
        let record = BookmarkSyncRecord(kind: .bookmark, fields: ["quickLinkOrder": order])
        let bytes = try PropertyListEncoder().encode(record)
        XCTAssertTrue(try PropertyListDecoder().decode(Legacy.self, from: bytes).fields.isEmpty)
        XCTAssertEqual(try PropertyListDecoder().decode(BookmarkSyncRecord.self, from: bytes), record)
    }

    func testManualOrderAndBatchFolderRemovalReachOtherDevice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = BookmarkTestTransport(root: root.appendingPathComponent("Cloud"))
        let (phone, a) = try peer("Phone", root: root, transport: transport)
        let (pad, b) = try peer("Pad", root: root, transport: transport)
        defer { a.setEnabled(false); b.setEnabled(false) }
        let one = BookmarkFolderRecord(title: "One"), two = BookmarkFolderRecord(title: "Two")
        phone.mainContext.insert(one)
        phone.mainContext.insert(two)
        try phone.mainContext.save()
        let first = try BookmarkService.create(title: "A", address: "a.example", folderID: one.id, favorite: false, context: phone.mainContext)
        let second = try BookmarkService.create(title: "B", address: "b.example", folderID: one.id, favorite: false, context: phone.mainContext)
        a.setEnabled(true); b.setEnabled(true)
        await a.synchronizeNow(); await b.synchronizeNow()
        try BookmarkService.reorderFolders([two.id, one.id], context: phone.mainContext)
        try BookmarkService.reorder([first.id, second.id], context: phone.mainContext)
        await a.synchronizeNow(); await b.synchronizeNow()
        let request = BookmarkFolderRecord.request(sortBy: BookmarkSort.manual.descriptors(folders: true))
        XCTAssertEqual(try pad.mainContext.fetch(request).map(\.id), [two.id, one.id])
        XCTAssertEqual(try pad.mainContext.fetch(BookmarkService.displayRequest()).map(\.id), [first.id, second.id])
        try BookmarkLibraryService.removeSelection(bookmarks: [], folders: [one.id, two.id], context: pad.mainContext)
        await b.synchronizeNow(); await a.synchronizeNow()
        XCTAssertEqual(try phone.mainContext.count(for: request), 0)
        XCTAssertEqual(try phone.mainContext.count(for: BookmarkRecord.request()), 0)
    }

    func testActualSaveObserversTwoPeersOfflineEditsAndExplicitDeletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookmarkTransport-\(UUID())")
        let transport = BookmarkTestTransport(root: root.appendingPathComponent("Cloud"))
        let (phone, a) = try peer("Phone", root: root, transport: transport)
        let (pad, b) = try peer("Pad", root: root, transport: transport)
        defer { a.setEnabled(false); b.setEnabled(false) }
        let first = BookmarkRecord(title: "Phone original", urlString: "https://phone.example/")
        let second = BookmarkRecord(title: "Pad original", urlString: "https://pad.example/")
        phone.mainContext.insert(first); try phone.mainContext.save()
        pad.mainContext.insert(second); try pad.mainContext.save()
        a.setEnabled(true); b.setEnabled(true)
        await a.synchronizeNow(); await b.synchronizeNow(); await a.synchronizeNow()
        XCTAssertFalse(a.hasSyncIssue); XCTAssertFalse(b.hasSyncIssue)
        XCTAssertEqual(try phone.mainContext.count(for: BookmarkRecord.request()), 2)
        XCTAssertEqual(try pad.mainContext.count(for: BookmarkRecord.request()), 2)
        let padFirst = try XCTUnwrap(pad.mainContext.fetch(BookmarkRecord.request(predicate: NSPredicate(format: "id == %@", first.id as NSUUID))).first)
        transport.setAvailable(false)
        first.title = "Phone offline rename"; try phone.mainContext.save()
        padFirst.isFavorite = true; try pad.mainContext.save()
        await a.synchronizeNow(); await b.synchronizeNow()
        XCTAssertTrue(a.hasSyncIssue); XCTAssertTrue(b.hasSyncIssue)
        transport.setAvailable(true)
        await a.synchronizeNow(); await b.synchronizeNow(); await a.synchronizeNow()
        XCTAssertEqual(padFirst.title, "Phone offline rename"); XCTAssertTrue(first.isFavorite)
        XCTAssertFalse(a.hasSyncIssue); XCTAssertFalse(b.hasSyncIssue)
        a.setEnabled(false)
        phone.mainContext.delete(first); try phone.mainContext.save()
        await b.synchronizeNow()
        XCTAssertEqual(try pad.mainContext.count(for: BookmarkRecord.request()), 2, "Disabled peers cannot upload a deletion")
        a.setEnabled(true); await a.synchronizeNow(); await b.synchronizeNow()
        XCTAssertEqual(try pad.mainContext.fetch(BookmarkRecord.request()).map(\.id), [second.id])
        XCTAssertEqual(try phone.mainContext.fetch(BookmarkRecord.request()).map(\.id), [second.id])
        let (empty, c) = try peer("Empty-restored-device", root: root, transport: transport)
        defer { c.setEnabled(false) }
        c.setEnabled(true); await c.synchronizeNow(); await a.synchronizeNow()
        XCTAssertEqual(try empty.mainContext.fetch(BookmarkRecord.request()).map(\.id), [second.id])
        XCTAssertEqual(try phone.mainContext.fetch(BookmarkRecord.request()).map(\.id), [second.id])
    }

    func testAccountChangeDoesNotCarryOldAccountTombstonesIntoNewAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookmarkAccount-\(UUID())")
        let transport = BookmarkTestTransport(root: root.appendingPathComponent("Cloud"))
        let (library, service) = try peer("Local", root: root, transport: transport)
        defer { service.setEnabled(false) }
        let first = BookmarkRecord(title: "Account one", urlString: "https://one.example/")
        let id = first.id
        library.mainContext.insert(first); try library.mainContext.save()
        service.setEnabled(true); await service.synchronizeNow()
        library.mainContext.delete(first); try library.mainContext.save(); await service.synchronizeNow()
        transport.switchAccount()
        let (newAccount, other) = try peer("Other", root: root, transport: transport)
        defer { other.setEnabled(false) }
        let restored = BookmarkRecord(title: "Second account keeps this", urlString: "https://second.example/")
        restored.id = id; newAccount.mainContext.insert(restored); try newAccount.mainContext.save()
        other.setEnabled(true); await other.synchronizeNow(); await service.synchronizeNow()
        let current = try XCTUnwrap(library.mainContext.fetch(BookmarkRecord.request()).first)
        XCTAssertEqual(current.id, id); XCTAssertEqual(current.title, "Second account keeps this")
        XCTAssertFalse(service.hasSyncIssue)
    }

    func testNewRecordsAndFaviconOnlySavesKeepTheTransportValid() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookmarkMetadata-\(UUID())")
        let transport = BookmarkTestTransport(root: root.appendingPathComponent("Cloud"))
        let (library, a) = try peer("Phone", root: root, transport: transport)
        let (remote, b) = try peer("Pad", root: root, transport: transport)
        defer { a.setEnabled(false); b.setEnabled(false) }
        a.setEnabled(true); await a.synchronizeNow()
        let item = BookmarkRecord(title: "Inserted after enabling", urlString: "https://metadata.example/")
        library.mainContext.insert(item); try library.mainContext.save()
        await a.synchronizeNow()
        item.faviconData = Data([1, 2, 3]); try library.mainContext.save()
        await a.synchronizeNow()
        b.setEnabled(true); await b.synchronizeNow()
        let copy = try XCTUnwrap(remote.mainContext.fetch(BookmarkRecord.request()).first)
        XCTAssertEqual(copy.id, item.id); XCTAssertEqual(copy.title, item.title)
        XCTAssertFalse(a.hasSyncIssue); XCTAssertFalse(b.hasSyncIssue)
        XCTAssertEqual(item.faviconData, Data([1, 2, 3]))
    }

    func testDeletionBeforeFirstOptInSurvivesInitialAccountLink() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookmarkFirstLink-\(UUID())")
        let transport = BookmarkTestTransport(root: root.appendingPathComponent("Cloud"))
        let (library, a) = try peer("Phone", root: root, transport: transport)
        let (remote, b) = try peer("Pad", root: root, transport: transport)
        defer { a.setEnabled(false); b.setEnabled(false) }
        let local = BookmarkRecord(title: "Explicitly deleted", urlString: "https://deleted.example/")
        let stale = BookmarkRecord(title: "Stale remote copy", urlString: local.urlString)
        stale.id = local.id
        library.mainContext.insert(local); try library.mainContext.save()
        library.mainContext.delete(local); try library.mainContext.save()
        remote.mainContext.insert(stale); try remote.mainContext.save()
        b.setEnabled(true); await b.synchronizeNow()
        a.setEnabled(true); await a.synchronizeNow(); await b.synchronizeNow()
        XCTAssertEqual(try library.mainContext.count(for: BookmarkRecord.request()), 0)
        XCTAssertEqual(try remote.mainContext.count(for: BookmarkRecord.request()), 0)
        XCTAssertFalse(a.hasSyncIssue); XCTAssertFalse(b.hasSyncIssue)
    }

    private func stamp(_ writer: String, _ sequence: UInt64, baseline: Bool = false, date: Double = 1) -> BookmarkSyncStamp {
        .init(baseline: baseline, date: Date(timeIntervalSince1970: date), sequence: sequence, writer: writer)
    }
    private func record(title: String, writer: String = "phone", sequence: UInt64 = 1, kind: BookmarkSyncRecord.Kind = .bookmark) -> BookmarkSyncRecord {
        let date = stamp(writer, sequence)
        var fields = ["title": BookmarkSyncField(value: title, stamp: date), "dateAdded": .init(value: "100", stamp: date)]
        if kind == .bookmark {
            fields["urlString"] = .init(value: "https://example.com/" + UUID().uuidString, stamp: date)
        }
        return .init(kind: kind, fields: fields)
    }

    func testIndependentDevicesMergeUnionAndEmptySnapshotsDoNotDelete() throws {
        let a = UUID().uuidString, b = UUID().uuidString
        var phone = BookmarkSyncJournal(writer: "phone", revision: 1, records: [a: record(title: "Phone")])
        let pad = BookmarkSyncJournal(writer: "pad", revision: 2, records: [b: record(title: "Pad", writer: "pad", sequence: 2)])
        try phone.merge(pad)
        XCTAssertEqual(Set(phone.records.keys), [a, b])
        XCTAssertEqual(phone.revision, 2)
        let before = phone
        try phone.merge(.init(writer: "old-empty-backup"))
        XCTAssertEqual(phone, before)
        let encoded = try PropertyListEncoder().encode(phone)
        XCTAssertEqual(try PropertyListDecoder().decode(BookmarkSyncJournal.self, from: encoded), phone)
    }

    func testConcurrentFieldEditsConvergeAndBaselineCannotOverwriteEdits() throws {
        let id = UUID().uuidString
        var initial = record(title: "Original", sequence: 0)
        for key in initial.fields.keys { initial.fields[key]?.stamp.baseline = true }
        var phoneRecord = initial, padRecord = initial
        phoneRecord.fields["title"] = .init(value: "Renamed on phone", stamp: stamp("phone", 1, date: 100))
        padRecord.fields["isFavorite"] = .init(value: "1", stamp: stamp("pad", 1, date: 200))
        var phone = BookmarkSyncJournal(writer: "phone", revision: 1, records: [id: phoneRecord])
        var pad = BookmarkSyncJournal(writer: "pad", revision: 1, records: [id: padRecord])
        let originalPhone = phone
        try phone.merge(pad); try pad.merge(originalPhone)
        XCTAssertEqual(phone.records, pad.records)
        XCTAssertEqual(phone.records[id]?.fields["title"]?.value, "Renamed on phone")
        XCTAssertEqual(phone.records[id]?.fields["isFavorite"]?.value, "1")
        var baseline = initial
        baseline.fields["title"] = .init(value: "Stale restored name", stamp: stamp("backup", 50, baseline: true, date: 99_999))
        try phone.merge(.init(writer: "backup", revision: 50, records: [id: baseline]))
        XCTAssertEqual(phone.records[id]?.fields["title"]?.value, "Renamed on phone")
    }

    func testOnlyAnExplicitTombstoneDeletesAndCannotBeRevivedByStaleData() throws {
        let library = try LibraryStore(inMemory: true), id = UUID().uuidString
        var live = record(title: "Saved")
        var journal = BookmarkSyncJournal(writer: "phone", revision: 1, records: [id: live])
        try BookmarkCloudSyncService.applyMergedRecords(journal, to: library.mainContext)
        XCTAssertEqual(try library.mainContext.count(for: BookmarkRecord.request()), 1)
        try BookmarkCloudSyncService.applyMergedRecords(.init(writer: "empty"), to: library.mainContext)
        XCTAssertEqual(try library.mainContext.count(for: BookmarkRecord.request()), 1)
        let deletion = BookmarkSyncRecord(kind: .bookmark, fields: [:], deletion: stamp("pad", 2))
        try journal.merge(.init(writer: "pad", revision: 2, records: [id: deletion]))
        live.fields["title"] = .init(value: "Stale item edited much later", stamp: stamp("phone", 30))
        try journal.merge(.init(writer: "phone", revision: 30, records: [id: live]))
        XCTAssertNotNil(journal.records[id]?.deletion)
        try BookmarkCloudSyncService.applyMergedRecords(journal, to: library.mainContext)
        XCTAssertEqual(try library.mainContext.count(for: BookmarkRecord.request()), 0)
    }

    func testDeletingRemoteFolderPreservesUnchangedLocalChildrenAndIcons() throws {
        let library = try LibraryStore(inMemory: true), context = library.mainContext
        let folder = BookmarkFolderRecord(title: "Removed folder")
        let child = BookmarkRecord(title: "Keep local child", urlString: "https://local.example/")
        let nested = BookmarkFolderRecord(title: "Keep nested folder", parentID: folder.id)
        let icon = Data([1, 2, 3, 4]); child.faviconData = icon; child.folderID = folder.id
        context.insert(folder); context.insert(child); context.insert(nested); try context.save()
        let delta = BookmarkSyncJournal(writer: "pad", revision: 2, records: [folder.id.uuidString:
            .init(kind: .folder, fields: [:], deletion: stamp("pad", 2))])
        try BookmarkCloudSyncService.applyMergedRecords(delta, to: context)
        XCTAssertEqual(try context.count(for: BookmarkFolderRecord.request()), 1)
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 1)
        XCTAssertNil(child.folderID); XCTAssertNil(nested.parentID)
        XCTAssertEqual(child.faviconData, icon)
    }

    func testMalformedPeerIsRejectedAtomicallyAndCannotOverflowRevision() throws {
        let id = UUID().uuidString
        var local = BookmarkSyncJournal(writer: "phone", revision: 1, records: [id: record(title: "Keep")])
        let original = local
        var malformed = BookmarkSyncJournal(writer: "pad", revision: 2, records: [UUID().uuidString: record(title: "Valid", writer: "pad", sequence: 2),
            "not-a-uuid": record(title: "Invalid", writer: "pad", sequence: 2)])
        XCTAssertThrowsError(try local.merge(malformed)); XCTAssertEqual(local, original)
        malformed.records.removeValue(forKey: "not-a-uuid"); malformed.revision = UInt64.max
        XCTAssertThrowsError(try local.merge(malformed)); XCTAssertEqual(local, original)
        var conflict = record(title: "Wrong kind", writer: "pad", sequence: 2, kind: .folder)
        conflict.fields["parentID"] = .init(value: nil, stamp: stamp("pad", 2))
        XCTAssertThrowsError(try local.merge(.init(writer: "pad", revision: 2, records: [id: conflict])))
        XCTAssertEqual(local, original)
    }
}

private final class BookmarkTestTransport: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var available = true
    private var account = "first"
    init(root: URL) { self.root = root }
    func location() -> (URL, String)? {
        lock.lock(); defer { lock.unlock() }
        return available ? (root.appendingPathComponent(account), account) : nil
    }
    func setAvailable(_ value: Bool) { lock.lock(); available = value; lock.unlock() }
    func switchAccount() { lock.lock(); account = "second"; lock.unlock() }
}

@MainActor
final class LibraryStoreTests: XCTestCase {
    func testBrowserCallbacksIgnoreMissingLibraryUntilContextIsAttached() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/context"))
        let model = BookmarkViewModel()
        let detached = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        let unrelated = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        unrelated.persistentStoreCoordinator = NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel())
        for context in [detached, unrelated] {
            XCTAssertFalse(model.isBookmarked(url: url.absoluteString, context: context))
            XCTAssertThrowsError(try model.toggleBookmark(title: "Link", url: url.absoluteString, platformName: nil, context: context))
            SearchHistoryService.recordWebVisit(url: url, title: "Detached", context: context)
            XCTAssertFalse(context.hasChanges)
        }
        let store = try LibraryStore(inMemory: true)
        detached.parent = store.mainContext
        XCTAssertNotNil(try model.toggleBookmark(title: "Link", url: url.absoluteString, platformName: nil, context: detached))
        SearchHistoryService.recordWebVisit(url: url, title: "Attached", context: detached)
        try store.mainContext.save()
        XCTAssertTrue(model.isBookmarked(url: url.absoluteString, context: store.mainContext))
        XCTAssertEqual(try store.mainContext.fetch(SearchHistoryRecord.request()).map(\.keyword), ["Attached"])
    }

    func testBrowserToggleDoesNotMaterializeTheEntireBookmarkList() throws {
        let store = try LibraryStore(inMemory: true)
        let model = BookmarkViewModel()
        let url = "https://example.org/quick-link"
        let saved = try XCTUnwrap(model.toggleBookmark(title: "Link", url: url, platformName: nil, context: store.mainContext))
        XCTAssertTrue(model.isBookmarked(url: url, context: store.mainContext))
        XCTAssertTrue(model.bookmarks.isEmpty)
        model.loadBookmarks(context: store.mainContext)
        XCTAssertEqual(model.bookmarks.map(\.id), [saved.id])
        XCTAssertNil(try model.toggleBookmark(title: "Link", url: url, platformName: nil, context: store.mainContext))
        XCTAssertTrue(model.bookmarks.isEmpty)
    }

    func testCorruptLibraryExitsStartupLoadWithoutOverwritingStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.sqlite")
        let corruptStore = Data("Unreadable SQLite test fixture".utf8)
        try corruptStore.write(to: url)

        XCTAssertNil(SouloApp.openLibrary { try LibraryStore(url: url) })
        XCTAssertEqual(try Data(contentsOf: url), corruptStore)
    }

    func testFavoriteOnlyLibraryMigratesManualOrderAndPersistsAFilteredReorder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("favorite.sqlite")
        let ids = (0..<4).map { _ in UUID() }
        try autoreleasepool {
            let previous = NSPersistentContainer(name: "FavoriteOnly", managedObjectModel: LibraryStore.makeModel(includeOrder: false, includeVideoToolHistory: false, includeFolderOrder: false, includeQuickLinkOrder: false))
            previous.persistentStoreDescriptions = [NSPersistentStoreDescription(url: url)]
            var failure: Error?
            previous.loadPersistentStores { _, error in failure = error }; if let failure { throw failure }
            for index in ids.indices {
                let item = NSEntityDescription.insertNewObject(forEntityName: BookmarkRecord.entityName, into: previous.viewContext)
                for (key, value) in ["id": ids[index], "title": "Page \(index)", "urlString": "https://example.com/\(index)",
                                     "dateAdded": Date(timeIntervalSince1970: Double(10-index)), "isFavorite": index.isMultiple(of: 2)] as [String: Any] {
                    item.setValue(value, forKey: key)
                }
            }
            try previous.viewContext.save()
            let store = try XCTUnwrap(previous.persistentStoreCoordinator.persistentStores.first)
            previous.viewContext.reset(); try previous.persistentStoreCoordinator.remove(store)
        }
        try autoreleasepool {
            let migrated = try LibraryStore(url: url)
            let all = try migrated.mainContext.fetch(BookmarkRecord.request(sortBy: BookmarkService.sortDescriptors))
            XCTAssertEqual(all.map(\.id), ids)
            XCTAssertEqual(all.filter(\.isFavorite).map(\.id), [ids[0], ids[2]])
            try BookmarkService.reorder([ids[2], ids[0]], context: migrated.mainContext)
            XCTAssertEqual(try migrated.mainContext.fetch(BookmarkRecord.request(sortBy: BookmarkService.sortDescriptors)).map(\.id), [ids[2], ids[1], ids[0], ids[3]])
            try close(migrated)
        }
        let reopened = try LibraryStore(url: url)
        XCTAssertEqual(try reopened.mainContext.fetch(BookmarkRecord.request(sortBy: BookmarkService.sortDescriptors)).map(\.id), [ids[2], ids[1], ids[0], ids[3]])
        let exported = try BookmarkLibraryService.archive(context: reopened.mainContext)
        let target = try LibraryStore(inMemory: true)
        _ = try BookmarkLibraryService.importArchive(BookmarkHTML.parse(BookmarkHTML.encode(exported)), into: nil, context: target.mainContext)
        XCTAssertEqual(try target.mainContext.fetch(BookmarkRecord.request(sortBy: BookmarkService.sortDescriptors)).map(\.urlString), exported.links.map(\.url))
        try close(reopened)
    }

    func testPreviousLibraryMigratesFavoriteMarksWithoutLosingRecordsOrExternalIcons() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("previous.sqlite"), id = UUID(), folderID = UUID()
        let icon = Data(repeating: 37, count: 2 * 1024 * 1024)
        try autoreleasepool {
            let previous = NSPersistentContainer(name: "Previous", managedObjectModel: LibraryStore.makeModel(includeFavorite: false, includeOrder: false, includeVideoToolHistory: false, includeFolderOrder: false, includeQuickLinkOrder: false))
            previous.persistentStoreDescriptions = [NSPersistentStoreDescription(url: url)]
            var failure: Error?
            previous.loadPersistentStores { _, error in failure = error }; if let failure { throw failure }
            let record = NSEntityDescription.insertNewObject(forEntityName: BookmarkRecord.entityName, into: previous.viewContext)
            for (key, value) in ["id": id, "title": "Original page", "urlString": "https://example.com/", "dateAdded": Date(), "folderID": folderID, "faviconData": icon] as [String: Any] { record.setValue(value, forKey: key) }
            try previous.viewContext.save()
            let store = try XCTUnwrap(previous.persistentStoreCoordinator.persistentStores.first)
            var metadata = previous.persistentStoreCoordinator.metadata(for: store)
            metadata["SouloSwiftDataImported"] = true; previous.persistentStoreCoordinator.setMetadata(metadata, for: store)
            previous.viewContext.reset(); try previous.persistentStoreCoordinator.remove(store)
            try NSPersistentStoreCoordinator.setMetadata(metadata, forPersistentStoreOfType: NSSQLiteStoreType, at: url)
        }
        try autoreleasepool {
            let library = try LibraryStore(url: url)
            let record = try XCTUnwrap(library.mainContext.fetch(BookmarkRecord.request()).first)
            XCTAssertEqual(record.id, id); XCTAssertEqual(record.folderID, folderID)
            XCTAssertEqual(record.faviconData, icon); XCTAssertFalse(record.isFavorite)
            XCTAssertEqual(library.container.persistentStoreCoordinator.metadata(for: try XCTUnwrap(library.container.persistentStoreCoordinator.persistentStores.first))["SouloSwiftDataImported"] as? Bool, true)
            record.title = "Renamed page"; record.isFavorite = true; try library.mainContext.save(); try close(library)
        }
        let reopened = try LibraryStore(url: url)
        let record = try XCTUnwrap(reopened.mainContext.fetch(BookmarkRecord.request()).first)
        XCTAssertEqual(record.title, "Renamed page"); XCTAssertTrue(record.isFavorite)
        XCTAssertEqual(record.faviconData, icon)
        let archive = try BookmarkLibraryService.archive(context: reopened.mainContext)
        XCTAssertTrue(try BookmarkHTML.parse(BookmarkHTML.encode(archive)).links[0].isFavorite)
        try close(reopened)
    }

    func testVideoToolsHistoryMigratesAndKeepsTheNewestPageAndItsMark() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let location = directory.appendingPathComponent("library.sqlite")
        let address = try XCTUnwrap(URL(string: "https://example.com/watch?id=1"))
        let alternate = try XCTUnwrap(URL(string: "https://example.com/watch?id=1&utm_source=fixture#player"))
        let now = Date()
        let id = UUID()
        try autoreleasepool {
            let previous = NSPersistentContainer(name: "PreviousHistory",
                managedObjectModel: LibraryStore.makeModel(includeVideoToolHistory: false, includeFolderOrder: false, includeQuickLinkOrder: false))
            let description = NSPersistentStoreDescription(url: location)
            description.shouldAddStoreAsynchronously = false
            previous.persistentStoreDescriptions = [description]
            var failure: Error?
            previous.loadPersistentStores { _, error in failure = error }
            if let failure { throw failure }
            let context = previous.viewContext
            let row = NSEntityDescription.insertNewObject(forEntityName: SearchHistoryRecord.entityName, into: context)
            row.setValue(id, forKey: "id")
            row.setValue("Existing visit", forKey: "keyword")
            row.setValue(now, forKey: "timestamp")
            row.setValue(address.absoluteString, forKey: "visitedURLString")
            try context.save()
            context.reset()
            try previous.persistentStoreCoordinator.remove(XCTUnwrap(previous.persistentStoreCoordinator.persistentStores.first))
        }
        try autoreleasepool {
            let library = try LibraryStore(url: location)
            let context = library.mainContext
            let row = try XCTUnwrap(context.fetch(SearchHistoryRecord.request()).first)
            XCTAssertEqual(row.id, id)
            XCTAssertFalse(row.usedVideoTools)
            // An older copy can still carry an interaction that the latest visit did not.
            let older = SearchHistoryRecord(keyword: "Old video title", timestamp: now.addingTimeInterval(-10),
                visitedURLString: alternate.absoluteString)
            older.usedVideoTools = true
            context.insert(older)
            try context.save()
            SearchHistoryService.purgeExpiredBrowsingHistory(referenceDate: now, context: context)
            SearchHistoryService.recordWebVisit(url: alternate, title: "New video title",
                visitedAt: now.addingTimeInterval(2), context: context)
            XCTAssertEqual(row.keyword, "New video title")
            XCTAssertEqual(row.timestamp, now.addingTimeInterval(2))
            XCTAssertTrue(row.usedVideoTools)
            try close(library)
        }
        let reopened = try LibraryStore(url: location)
        let history = try reopened.mainContext.fetch(SearchHistoryRecord.request())
        XCTAssertEqual(history.map(\.id), [id])
        XCTAssertEqual(history.first?.visitedURLString, address.absoluteString)
        XCTAssertEqual(history.first?.usedVideoTools, true)
        SearchHistoryService.clearBrowsingHistory(context: reopened.mainContext)
        XCTAssertTrue(try reopened.mainContext.fetch(SearchHistoryRecord.request()).isEmpty)
        try close(reopened)
    }

    func testSearchHistoryUpdatesTheNewestTermAndPreservesPlatformScope() throws {
        let library = try LibraryStore(inMemory: true)
        let context = library.mainContext
        let now = Date()
        let latest = try XCTUnwrap(SearchHistoryService.addEntry(keyword: "Video", platformID: nil,
            context: context, searchedAt: now))
        let platformID = UUID()
        SearchHistoryService.addEntry(keyword: "Video", platformID: platformID, context: context, searchedAt: now)
        let repeated = SearchHistoryService.addEntry(keyword: "  video  ", platformID: nil,
            context: context, searchedAt: now.addingTimeInterval(60))
        let history = SearchHistoryService.fetchRecent(limit: 10, context: context)
        XCTAssertEqual(repeated?.id, latest.id)
        XCTAssertEqual(history.map(\.keyword), ["video", "Video"])
        XCTAssertEqual(history.first?.timestamp, now.addingTimeInterval(60))
        XCTAssertEqual(history.last?.platformID, platformID)
    }

    func testStandaloneQuickLinkSurvivesMigrationWithoutCreatingOrDeletingBookmarks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("links.sqlite")
        let id = UUID()
        try autoreleasepool {
            let old = NSPersistentContainer(name: "QuickLinks", managedObjectModel: LibraryStore.makeModel(includeStandaloneLinks: false))
            old.persistentStoreDescriptions = [NSPersistentStoreDescription(url: url)]
            var failure: Error?
            old.loadPersistentStores { _, error in failure = error }
            if let failure { throw failure }
            let item = NSEntityDescription.insertNewObject(forEntityName: BookmarkRecord.entityName, into: old.viewContext)
            item.setValue(id, forKey: "id")
            item.setValue("Saved", forKey: "title")
            item.setValue("https://saved.example/", forKey: "urlString")
            item.setValue(Date(), forKey: "dateAdded")
            item.setValue(true, forKey: "isFavorite")
            item.setValue(7, forKey: "quickLinkOrder")
            try old.viewContext.save()
            old.viewContext.reset()
            try old.persistentStoreCoordinator.remove(XCTUnwrap(old.persistentStoreCoordinator.persistentStores.first))
        }
        let pinned = BookmarkService.quickLinkRequest(pinnedOnly: true)
        try autoreleasepool {
            let store = try LibraryStore(url: url)
            let context = store.mainContext
            let saved = try XCTUnwrap(context.fetch(BookmarkService.displayRequest()).first)
            XCTAssertEqual(saved.id, id)
            XCTAssertFalse(saved.isQuickLinkOnly)
            XCTAssertEqual(saved.quickLinkOrder, 7)
            for invalid in ["javascript:alert(1)", "ftp://host.example", "https://user:pass@host.example", "https://saved.example"] {
                XCTAssertThrowsError(try BookmarkService.createQuickLink(title: "", address: invalid, context: context))
            }
            let link = try BookmarkService.createQuickLink(title: "   ", address: "standalone.example", context: context)
            XCTAssertEqual(link.title, "standalone.example")
            XCTAssertTrue(link.isQuickLinkOnly)
            XCTAssertFalse(BookmarkService.isBookmarked(url: "https://standalone.example/", context: context))
            XCTAssertEqual(try BookmarkLibraryService.archive(context: context).links.map(\.title), ["Saved"])
            XCTAssertThrowsError(try BookmarkService.update(link, title: "Bad", urlString: saved.urlString, context: context))
            try BookmarkService.reorderQuickLinks([link.id, id], context: context)
            try close(store)
        }
        let store = try LibraryStore(url: url)
        let context = store.mainContext
        let links = try context.fetch(pinned)
        XCTAssertEqual(links.map(\.title), ["standalone.example", "Saved"])
        let manual = try XCTUnwrap(links.first)
        let sameURL = try XCTUnwrap(BookmarkService.toggleBookmark(title: "Real bookmark", url: manual.urlString, platformName: nil, context: context))
        try BookmarkService.setQuickLink(XCTUnwrap(BookmarkListEntry(manual)), enabled: false, context: context)
        XCTAssertEqual(try context.fetch(pinned).map(\.id), [id])
        XCTAssertTrue(BookmarkService.isBookmarked(url: sameURL.urlString, context: context))
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 2)
    }

    func testExistingManualOrderMigratesToIndependentQuickLinksAndSurvivesReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("links.sqlite")
        let ids = (0..<11).map { _ in UUID() }
        try autoreleasepool {
            let old = NSPersistentContainer(name: "ManualOrder", managedObjectModel: LibraryStore.makeModel(includeQuickLinkOrder: false))
            old.persistentStoreDescriptions = [NSPersistentStoreDescription(url: url)]
            var failure: Error?
            old.loadPersistentStores { _, error in failure = error }
            if let failure { throw failure }
            for (index, id) in ids.enumerated() {
                let item = NSEntityDescription.insertNewObject(forEntityName: BookmarkRecord.entityName, into: old.viewContext)
                item.setValue(id, forKey: "id")
                item.setValue("Link \(index)", forKey: "title")
                item.setValue("https://example.org/\(index)", forKey: "urlString")
                item.setValue(Date(), forKey: "dateAdded")
                item.setValue(true, forKey: "isFavorite")
                item.setValue(Int64(index + 1), forKey: "sortOrder")
            }
            try old.viewContext.save()
            old.viewContext.reset()
            try old.persistentStoreCoordinator.remove(XCTUnwrap(old.persistentStoreCoordinator.persistentStores.first))
        }
        let pinned = BookmarkService.quickLinkRequest(pinnedOnly: true)
        try autoreleasepool {
            let library = try LibraryStore(url: url)
            let items = try library.mainContext.fetch(pinned)
            XCTAssertEqual(BookmarkService.quickLinks(from: items, limit: .max).map(\.id), ids)
            try BookmarkService.reorderQuickLinks(Array(ids.reversed()), context: library.mainContext)
            try close(library)
        }
        let library = try LibraryStore(url: url)
        XCTAssertEqual(try library.mainContext.fetch(pinned).map(\.id), Array(ids.reversed()))
        XCTAssertEqual(try library.mainContext.fetch(BookmarkService.displayRequest()).map(\.id), ids)
        try close(library)
    }

    func testBookmarkStatusAndToggleAgreeWhenWebKitAddsTheRootSlash() throws {
        let library = try LibraryStore(inMemory: true)
        let context = library.mainContext
        _ = try BookmarkService.create(title: "Home", address: "example.org", folderID: nil, favorite: true, context: context)
        XCTAssertTrue(BookmarkService.isBookmarked(url: "https://example.org/", context: context))
        for other in ["https://example.org/article", "https://example.org/?id=1", "https://example.org/#news",
                      "http://example.org/", "https://example.org/%2F"] {
            XCTAssertFalse(BookmarkService.isBookmarked(url: other, context: context), other)
        }
        XCTAssertNil(try BookmarkService.toggleBookmark(title: "Home", url: "https://example.org/", platformName: nil, context: context))
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 0)
        BookmarkService.add(title: "Results", url: "https://example.org/?q=a#b", platformName: nil, context: context)
        XCTAssertTrue(BookmarkService.isBookmarked(url: "https://example.org?q=a#b", context: context))
        XCTAssertFalse(BookmarkService.isBookmarked(url: "https://example.org?q=a#c", context: context))
    }

    func testRootSlashQuickLinksShareOneTileWithoutMergingSavedBookmarks() throws {
        let library = try LibraryStore(inMemory: true)
        let context = library.mainContext
        let addresses = ["https://example.org?q=1#part", "https://example.org/?q=1#part",
                         "https://example.org/?q=2#part", "https://example.org/?q=1#other",
                         "https://example.org/path", "https://example.org/path/"]
        let saved = addresses.map { BookmarkRecord(title: $0, urlString: $0) }
        saved.forEach(context.insert)
        try context.save()
        for item in saved {
            try BookmarkService.setQuickLink(XCTUnwrap(BookmarkListEntry(item)), enabled: true, context: context)
        }
        XCTAssertFalse(saved[1].isFavorite)
        // An import or a second device can already have both variants pinned.
        saved[1].isFavorite = true
        try context.save()
        let pinned = BookmarkService.quickLinkRequest(pinnedOnly: true)
        XCTAssertEqual(BookmarkService.quickLinks(from: try context.fetch(pinned)).count, 5)
        try BookmarkService.setQuickLink(XCTUnwrap(BookmarkListEntry(saved[0])), enabled: false, context: context)
        XCTAssertEqual(Set(try context.fetch(pinned).map(\.urlString)), Set(addresses.dropFirst(2)))
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), saved.count)
    }

    func testQuickLinkDragMovesHiddenCopiesWithTheVisibleLink() throws {
        let library = try LibraryStore(inMemory: true)
        let context = library.mainContext
        let items = try ["a", "a", "b", "c"].map { host in
            try BookmarkService.create(title: host, address: "https://\(host).example", folderID: nil,
                                       favorite: true, context: context)
        }
        let desired = [items[2], items[3], items[0]]
        try BookmarkService.reorderQuickLinks(desired.map(\.id), context: context)
        let pinned = try context.fetch(BookmarkService.quickLinkRequest(pinnedOnly: true))
        XCTAssertEqual(BookmarkService.quickLinks(from: pinned).map(\.id), desired.map(\.id))
        XCTAssertEqual(pinned.count, 4)
        XCTAssertTrue(items.allSatisfy { $0.sortOrder == 0 })
    }

    func testLastQuickLinkRemovalHandlesDuplicateAddressesAndStaleActions() throws {
        let library = try LibraryStore(inMemory: true)
        let context = library.mainContext
        let first = try BookmarkService.create(title: "A", address: "example.org", folderID: nil, favorite: true, context: context)
        let copy = try BookmarkService.create(title: "Copy", address: "example.org", folderID: nil, favorite: true, context: context)
        let pinned = BookmarkService.quickLinkRequest(pinnedOnly: true)
        XCTAssertEqual(BookmarkService.quickLinks(from: try context.fetch(pinned), limit: .max).count, 1)
        let entry = try XCTUnwrap(BookmarkListEntry(first))
        try BookmarkService.setQuickLink(entry, enabled: false, context: context)
        XCTAssertTrue(try context.fetch(pinned).isEmpty)
        XCTAssertEqual(try context.count(for: BookmarkRecord.request()), 2)
        try BookmarkService.setQuickLink(entry, enabled: true, context: context)
        try BookmarkService.setQuickLink(XCTUnwrap(BookmarkListEntry(copy)), enabled: true, context: context)
        XCTAssertEqual(try context.fetch(pinned).map(\.id), [first.id])
        try BookmarkService.update(first, title: nil, urlString: "https://example.net", context: context)
        XCTAssertThrowsError(try BookmarkService.setQuickLink(entry, enabled: false, context: context))
        XCTAssertTrue(first.isFavorite)
        BookmarkService.delete(first, context: context)
        XCTAssertThrowsError(try BookmarkService.setQuickLink(entry, enabled: true, context: context))
        XCTAssertFalse(copy.isFavorite)
    }

    func testQuickLinksPreferHeartsAcrossFoldersAndFallBackWithoutDuplicates() throws {
        let library = try LibraryStore(inMemory: true)
        let pages = (0..<10).map { BookmarkRecord(title: "Page \($0)", urlString: "https://example.org/\($0)") }
        pages.forEach(library.mainContext.insert)
        XCTAssertEqual(BookmarkService.quickLinks(from: pages).map(\.title), Array(pages.prefix(8)).map(\.title))
        pages[8].folderID = UUID(); pages[8].isFavorite = true
        XCTAssertEqual(BookmarkService.quickLinks(from: pages).map(\.title), ["Page 8"])
        pages[8].isFavorite = false
        XCTAssertEqual(BookmarkService.quickLinks(from: [pages[0], pages[0]]).count, 1)
        XCTAssertTrue(BookmarkService.quickLinks(from: pages, limit: 0).isEmpty)
    }

    func testQuickLinkFetchPreservesSavedOrderAndFindsFavoritesBeyondFirstBatch() throws {
        let library = try LibraryStore(inMemory: true)
        let context = library.mainContext
        let pages = (0..<80).map { index in
            let page = BookmarkRecord(title: "Item \(index)", urlString: "https://example.org/\(index)")
            page.sortOrder = Int64(index)
            context.insert(page)
            return page
        }
        func links() throws -> [UUID] {
            try BookmarkService.quickLinks(from: context.fetch(BookmarkService.quickLinkRequest()),
                                           favoritesFirst: true).map(\.id)
        }
        try context.save()
        XCTAssertEqual(try links(), pages.prefix(8).map(\.id))
        pages[70].isFavorite = true
        pages[44].isFavorite = true
        pages[44].folderID = UUID()
        try context.save()
        XCTAssertEqual(try links(), [pages[44].id, pages[70].id])
        XCTAssertEqual(try context.fetch(BookmarkService.displayRequest()).map(\.id), pages.map(\.id))
    }

    func testBookmarkPageStopsAfterOneLookaheadAndPrefetchesBeforeTheEnd() throws {
        let library = try LibraryStore(inMemory: true)
        let limit = LibraryListPagination.initialLimit
        let records = (0..<(limit + 15)).map { index in
            let record = BookmarkRecord(title: "Item \(index)", urlString: "https://example.org/\(index)")
            library.mainContext.insert(record)
            return record
        }
        var visited = 0
        let first = BookmarkService.displayPage(in: records, limit: limit) { _ in
            visited += 1
            return true
        }
        XCTAssertEqual(visited, limit + 1)
        XCTAssertEqual(first.entries.map(\.id), records.prefix(limit).map(\.id))
        XCTAssertTrue(first.hasMore)
        let triggers = LibraryListPagination.prefetchIDs(first.entries, hasMore: first.hasMore, id: \.id)
        XCTAssertFalse(triggers.contains(records[0].id))
        XCTAssertTrue(triggers.contains(records[limit - 2].id))
        XCTAssertTrue(triggers.contains(records[limit - 1].id))

        let filtered = BookmarkService.displayPage(in: records, limit: limit) { $0.id == records.last?.id }
        XCTAssertEqual(filtered.entries.map(\.id), records.suffix(1).map(\.id))
        XCTAssertFalse(filtered.hasMore)
        XCTAssertTrue(LibraryListPagination.prefetchIDs(filtered.entries, hasMore: filtered.hasMore, id: \.id).isEmpty)
    }

    func testHistoryRowDeletionOnlyRemovesTheSelectedVisitsOrPlatform() throws {
        let library = try LibraryStore(inMemory: true)
        let context = library.mainContext
        let page = SearchHistoryRecord(keyword: "Same", visitedURLString: "https://example.org/news")
        let older = SearchHistoryRecord(keyword: "Earlier", visitedURLString: "https://example.org/news?utm_source=feed#story")
        let otherPage = SearchHistoryRecord(keyword: "Same", visitedURLString: "https://example.org/news?page=2")
        let term = SearchHistoryRecord(keyword: "Same", platformID: UUID())
        let otherTerm = SearchHistoryRecord(keyword: "Same", platformID: UUID())
        for row in [page, older, otherPage, term, otherTerm] { context.insert(row) }
        try context.save()
        func rows() throws -> [SearchHistoryRecord] { try context.fetch(SearchHistoryRecord.request()) }
        let before = SearchHistoryService.displayPage(in: [page, older], limit: 10, referenceDate: Date()) { _ in true }
        let displayed = try XCTUnwrap(before.entries.first)
        let id = page.id
        try SearchHistoryService.deleteDisplayedEntry(displayed.identity, in: rows(), context: context)
        XCTAssertEqual(displayed.id, id, "The previous list must stay readable during the delete animation")
        XCTAssertEqual(displayed.keyword, "Same")
        XCTAssertEqual(Set(try rows().map(\.id)), [otherPage.id, term.id, otherTerm.id])
        try SearchHistoryService.deleteDisplayedEntry(SearchHistoryService.identity(of: term), in: rows(), context: context)
        XCTAssertEqual(Set(try rows().map(\.id)), [otherPage.id, otherTerm.id])
        XCTAssertFalse(context.hasChanges)
    }

    func testHistoryPagesFindOlderMatchesAndHideSupersededTitles() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let latest = SearchHistoryRecord(keyword: "New title", timestamp: now,
            visitedURLString: "https://example.org/page")
        let duplicate = SearchHistoryRecord(keyword: "Old match", timestamp: now.addingTimeInterval(-1),
            visitedURLString: "https://example.org/page?utm_source=old")
        let expired = SearchHistoryRecord(keyword: "Expired match",
            timestamp: now.addingTimeInterval(-SearchHistoryService.browsingHistoryLifetime - 1),
            visitedURLString: "https://example.org/expired")
        let olderTerm = SearchHistoryRecord(keyword: "Older match", timestamp: expired.timestamp)
        let records = [latest, duplicate, expired, olderTerm]

        let first = SearchHistoryService.displayPage(in: records, limit: 1, referenceDate: now) { _ in true }
        XCTAssertEqual(first.entries.map(\.id), [latest.id])
        XCTAssertTrue(first.hasMore)

        let filtered = SearchHistoryService.displayPage(in: records, limit: 1, referenceDate: now) {
            $0.keyword.contains("match")
        }
        XCTAssertTrue(filtered.hasHistory)
        XCTAssertEqual(filtered.entries.map(\.id), [olderTerm.id])
        XCTAssertFalse(filtered.hasMore)
    }

    func testHistoryIdentityTracksEditsRollbackAndRefaultWithoutChangingTheStore() throws {
        let library = try LibraryStore(inMemory: true)
        let context = library.mainContext
        let record = SearchHistoryRecord(keyword: "Page",
            visitedURLString: "https://EXAMPLE.org/watch?q=C%2B%2B&utm_source=old#fragment")
        context.insert(record)
        try context.save()
        let original = SearchHistoryService.EntryIdentity.page("https://example.org/watch?q=C%2B%2B")
        XCTAssertEqual(SearchHistoryService.identity(of: record), original)
        XCTAssertEqual(SearchHistoryService.identity(of: record), original)
        XCTAssertFalse(context.hasChanges)
        record.visitedURLString = "https://example.org/watch?q=other"
        XCTAssertEqual(SearchHistoryService.identity(of: record), .page("https://example.org/watch?q=other"))
        record.visitedURLString = nil
        XCTAssertEqual(SearchHistoryService.identity(of: record), .search("page", nil))
        context.rollback()
        XCTAssertEqual(SearchHistoryService.identity(of: record), original)
        context.refresh(record, mergeChanges: false)
        XCTAssertEqual(SearchHistoryService.identity(of: record), original)
        XCTAssertFalse(context.hasChanges)
    }

    func testHistoryTypeFilterKeepsEmptyStateAndPaginationSeparate() {
        let now = Date()
        let page = SearchHistoryRecord(keyword: "Shared", timestamp: now, visitedURLString: "https://example.org/")
        let search = SearchHistoryRecord(keyword: "Shared", timestamp: now)
        let older = SearchHistoryRecord(keyword: "Older", timestamp: now)
        let empty = SearchHistoryService.displayPage(in: [page], limit: 1, referenceDate: now, filter: .searches) {
            _ in XCTFail("A visit must not reach the search matcher"); return true
        }
        XCTAssertTrue(empty.hasHistory)
        XCTAssertTrue(empty.entries.isEmpty)
        XCTAssertFalse(empty.hasMore)
        let records = [page, search, older]
        let terms = SearchHistoryService.displayPage(in: records, limit: 1, referenceDate: now, filter: .searches) { _ in true }
        XCTAssertEqual(terms.entries.map(\.id), [search.id])
        XCTAssertTrue(terms.hasMore)
        let pages = SearchHistoryService.displayPage(in: records, limit: 1, referenceDate: now, filter: .pages) { _ in true }
        XCTAssertEqual(pages.entries.map(\.id), [page.id])
        XCTAssertFalse(pages.hasMore)
    }

    func testExistingSwiftDataLibraryMigratesAndDeletedItemsStayDeleted() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Legacy SwiftData libraries require iOS 17") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacyURL = directory.appendingPathComponent("default.store")
        let destination = directory.appendingPathComponent("library.sqlite")
        let bookmarkID = UUID(), folderID = UUID(), historyID = UUID()
        let date = Date(timeIntervalSince1970: 1_680_000_000)
        let favicon = Data(repeating: 17, count: 2 * 1024 * 1024)
        try autoreleasepool {
            let legacy = try ModelContainer(for: SearchHistoryItem.self, BookmarkItem.self, BookmarkFolder.self,
                configurations: ModelConfiguration(url: legacyURL, cloudKitDatabase: .none))
            let folder = BookmarkFolder(title: "Saved folder")
            folder.id = folderID
            folder.dateAdded = date
            let bookmark = BookmarkItem(title: "Saved page", urlString: "https://example.com/?a=1&b=2", platformName: "Example")
            bookmark.id = bookmarkID
            bookmark.folderID = folderID
            bookmark.dateAdded = date
            bookmark.faviconData = favicon
            let history = SearchHistoryItem(keyword: "Saved visit", platformID: UUID(), timestamp: date,
                visitedURLString: "https://example.com/")
            history.id = historyID
            legacy.mainContext.insert(folder)
            legacy.mainContext.insert(bookmark)
            legacy.mainContext.insert(history)
            try legacy.mainContext.save()
        }
        try autoreleasepool {
            let library = try LibraryStore(url: destination, legacyURL: legacyURL)
            let context = library.mainContext
            let bookmark = try XCTUnwrap(context.fetch(BookmarkRecord.request()).first)
            XCTAssertEqual(bookmark.id, bookmarkID)
            XCTAssertEqual(bookmark.folderID, folderID)
            XCTAssertEqual(bookmark.dateAdded, date)
            XCTAssertEqual(bookmark.faviconData, favicon)
            XCTAssertEqual(bookmark.platformName, "Example")
            let folder = try XCTUnwrap(context.fetch(BookmarkFolderRecord.request()).first)
            XCTAssertEqual(folder.id, folderID)
            XCTAssertEqual(folder.title, "Saved folder")
            let history = try XCTUnwrap(context.fetch(SearchHistoryRecord.request()).first)
            XCTAssertEqual(history.id, historyID)
            XCTAssertEqual(history.timestamp, date)
            XCTAssertEqual(history.visitedURLString, "https://example.com/")
            context.delete(bookmark)
            try context.save()
            try close(library)
        }
        try autoreleasepool {
            // Core Data can leave a truncated SQLite file after destruction.
            // Verify its records are gone, then simulate a stale source being
            // restored from backup: the migration marker must prevent revival.
            let retired = try ModelContainer(for: SearchHistoryItem.self, BookmarkItem.self, BookmarkFolder.self,
                configurations: ModelConfiguration(url: legacyURL, cloudKitDatabase: .none))
            XCTAssertEqual(try retired.mainContext.fetchCount(FetchDescriptor<BookmarkItem>()), 0)
            XCTAssertEqual(try retired.mainContext.fetchCount(FetchDescriptor<BookmarkFolder>()), 0)
            XCTAssertEqual(try retired.mainContext.fetchCount(FetchDescriptor<SearchHistoryItem>()), 0)
            let stale = BookmarkItem(title: "Deleted bookmark", urlString: "https://example.com/")
            stale.id = bookmarkID
            retired.mainContext.insert(stale)
            try retired.mainContext.save()
        }
        let reopened = try LibraryStore(url: destination, legacyURL: legacyURL)
        XCTAssertEqual(try reopened.mainContext.count(for: BookmarkRecord.request()), 0)
        XCTAssertEqual(try reopened.mainContext.count(for: BookmarkFolderRecord.request()), 1)
        XCTAssertEqual(try reopened.mainContext.count(for: SearchHistoryRecord.request()), 1)
        try close(reopened)
    }

    func testFailedLegacyImportPreservesSourceAndCanRetry() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Legacy SwiftData libraries require iOS 17") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacyURL = directory.appendingPathComponent("default.store")
        let destination = directory.appendingPathComponent("library.sqlite")
        let invalid = Data("Unreadable legacy library".utf8)
        try invalid.write(to: legacyURL)
        XCTAssertThrowsError(try LibraryStore(url: destination, legacyURL: legacyURL))
        XCTAssertEqual(try Data(contentsOf: legacyURL), invalid)
        try FileManager.default.removeItem(at: legacyURL)
        try autoreleasepool {
            let legacy = try ModelContainer(for: SearchHistoryItem.self, BookmarkItem.self, BookmarkFolder.self,
                configurations: ModelConfiguration(url: legacyURL, cloudKitDatabase: .none))
            legacy.mainContext.insert(BookmarkItem(title: "Recovered", urlString: "https://example.com/"))
            try legacy.mainContext.save()
        }
        let recovered = try LibraryStore(url: destination, legacyURL: legacyURL)
        XCTAssertEqual(try recovered.mainContext.fetch(BookmarkRecord.request()).map(\.title), ["Recovered"])
        try close(recovered)
    }

    private func close(_ library: LibraryStore) throws {
        library.mainContext.reset()
        for store in library.container.persistentStoreCoordinator.persistentStores {
            try library.container.persistentStoreCoordinator.remove(store)
        }
    }

    func testRollbackRestoresBookmarkChanges() throws {
        let library = try LibraryStore(inMemory: true)
        let bookmark = BookmarkRecord(title: "Original", urlString: "https://example.com/")
        library.mainContext.insert(bookmark)
        try library.mainContext.save()
        bookmark.title = "Unsaved"
        bookmark.folderID = UUID()
        library.mainContext.rollback()
        XCTAssertEqual(bookmark.title, "Original")
        XCTAssertNil(bookmark.folderID)
    }
}
