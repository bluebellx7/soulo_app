import XCTest
@testable import Soulo

@MainActor final class TabGroupClosingTests: XCTestCase {
    private var originalPrivateMode: Any?
    private var managers: [(String, TabManager)] = []

    override func setUp() {
        super.setUp()
        originalPrivateMode = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
    }

    override func tearDown() {
        for (key, manager) in managers {
            manager.tabs.forEach { $0.webViewModel.releaseWebViewRuntime() }
            manager.saveToDisk()
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: key + ".desktop_mode")
        }
        managers.removeAll()
        UserDefaults.standard.set(originalPrivateMode, forKey: "is_incognito")
        super.tearDown()
    }

    private func makeManager() -> TabManager {
        let key = "group-close-" + UUID().uuidString
        UserDefaults.standard.set(Data(#"{"tabs":[],"activeIndex":0}"#.utf8), forKey: key)
        let manager = TabManager(storageKey: key)
        manager.tabs.removeAll()
        managers.append((key, manager))
        return manager
    }

    func testBrowserCloseStaysSilentAndCanStillReopen() throws {
        let manager = makeManager()
        let first = manager.createTab(keyword: "first")
        let second = manager.createTab(keyword: "second")
        manager.switchToPreviousVisit(first.id)
        XCTAssertNotNil(manager.tabFeedback)
        manager.closeTab(id: first.id)
        XCTAssertNil(manager.tabFeedback)
        XCTAssertEqual(manager.activeTab?.id, second.id)
        XCTAssertEqual(manager.recentlyClosed.first?.id, first.id)
        manager.restoreLastClosedTab()
        XCTAssertEqual(manager.activeTab?.keyword, "first")
        XCTAssertTrue(manager.recentlyClosed.isEmpty)
    }

    func testUndoPreservesPositionAndPinOnlyOnce() throws {
        let manager = makeManager()
        let first = manager.createTab(keyword: "first")
        let middle = manager.createTab(keyword: "middle")
        manager.togglePin(for: middle.id)
        let last = manager.createTab(keyword: "last")
        manager.closeTab(at: try XCTUnwrap(manager.tabs.firstIndex { $0.id == middle.id }), offersUndo: true)
        let notice = try XCTUnwrap(manager.tabFeedback)
        XCTAssertTrue(manager.undoTabClosure(notice, searchID: UUID()))
        XCTAssertEqual(manager.tabs.compactMap(\.keyword), ["first", "middle", "last"])
        XCTAssertEqual(manager.activeTabIndex, 1)
        XCTAssertTrue(manager.activeTab?.isPinned == true)
        XCTAssertFalse(manager.undoTabClosure(notice, searchID: UUID()))
        XCTAssertEqual(manager.tabs.first?.id, first.id)
        XCTAssertEqual(manager.tabs.last?.id, last.id)
    }

    func testUndoLastReplacesOnlyTheUnmodifiedBlankTab() throws {
        let manager = makeManager()
        manager.createTab(keyword: "last")
        manager.closeTab(at: 0, offersUndo: true)
        let notice = try XCTUnwrap(manager.tabFeedback)
        XCTAssertTrue(manager.undoTabClosure(notice, searchID: UUID()))
        XCTAssertEqual(manager.tabs.count, 1)
        XCTAssertEqual(manager.activeTab?.keyword, "last")
        XCTAssertTrue(manager.recentlyClosed.isEmpty)
    }

    func testPreviousTabUsesVisitsAndPrivateModeInvalidatesUndo() throws {
        let manager = makeManager()
        let first = manager.createTab(keyword: "first")
        let second = manager.createTab(keyword: "second")
        manager.createTab(keyword: "unvisited", switchTo: false)
        XCTAssertEqual(manager.previousTabID, first.id)
        manager.switchToPreviousVisit(first.id)
        XCTAssertEqual(manager.previousTabID, second.id)
        manager.closeTab(at: try XCTUnwrap(manager.tabs.firstIndex { $0.id == second.id }), offersUndo: true)
        let notice = try XCTUnwrap(manager.tabFeedback)
        UserDefaults.standard.set(true, forKey: "is_incognito")
        XCTAssertTrue(manager.synchronizePrivacyMode())
        XCTAssertNil(manager.tabFeedback)
        XCTAssertFalse(manager.undoTabClosure(notice, searchID: UUID()))
        manager.createTab(keyword: "secret")
        manager.closeTab(at: manager.activeTabIndex, offersUndo: true)
        XCTAssertNil(manager.tabFeedback)
        XCTAssertTrue(manager.recentlyClosed.isEmpty)
    }

    private func group(_ host: String, in manager: TabManager) throws -> TabOverviewDomainGroup {
        try XCTUnwrap(TabOverviewDomainGroup.make(from: manager.tabsForOverview).first { $0.id == "host:" + host })
    }

    func testClosesOnlyTheChosenGroupAndPreservesCurrentTabAndOrder() throws {
        let manager = makeManager()
        let first = manager.createTab(url: URL(string: "https://example.com/one"))
        let current = manager.createTab(url: URL(string: "https://other.test/current"))
        let second = manager.createTab(url: URL(string: "https://www.example.com/two"))
        let separateSubdomain = manager.createTab(url: URL(string: "https://news.example.com/three"))
        manager.switchToTab(id: current.id)
        let visit = manager.activeTab?.lastAccessedAt
        manager.desktopModeTabs = [first.id, current.id, second.id]
        let requested = try group("example.com", in: manager)
        manager.closeTabs(ids: requested.tabIDsStillInGroup(manager.tabs))
        XCTAssertEqual(manager.tabs.map(\.id), [current.id, separateSubdomain.id])
        XCTAssertEqual(manager.activeTab?.id, current.id)
        XCTAssertEqual(manager.activeTab?.lastAccessedAt, visit)
        XCTAssertEqual(manager.desktopModeTabs, [current.id])
        XCTAssertEqual(Set(manager.recentlyClosed.map(\.id)), [first.id, second.id])
    }

    func testClosingCurrentGroupActivatesRecentSurvivorWithoutIntermediateVisits() throws {
        let manager = makeManager()
        let first = manager.createTab(url: URL(string: "https://example.com/one"))
        let older = manager.createTab(url: URL(string: "https://older.test/"))
        let recent = manager.createTab(url: URL(string: "https://recent.test/"))
        manager.createTab(url: URL(string: "https://example.com/two"))
        manager.switchToTab(id: first.id)
        let olderVisit = manager.tabs.first { $0.id == older.id }?.lastAccessedAt
        let requested = try group("example.com", in: manager)
        manager.closeTabs(ids: requested.tabIDsStillInGroup(manager.tabs))
        XCTAssertEqual(manager.activeTab?.id, recent.id)
        XCTAssertEqual(manager.tabs.first { $0.id == older.id }?.lastAccessedAt, olderVisit)
        XCTAssertEqual(manager.recentlyClosed.first?.id, first.id)
    }

    func testClosingTheLastGroupCreatesExactlyOneBlankTab() throws {
        let manager = makeManager()
        let first = manager.createTab(url: URL(string: "https://example.com/one"))
        let second = manager.createTab(url: URL(string: "https://example.com/two"))
        manager.showTabOverview = true
        manager.closeTabs(ids: try group("example.com", in: manager).tabIDsStillInGroup(manager.tabs))
        XCTAssertEqual(manager.tabs.count, 1)
        XCTAssertNil(manager.activeTab?.webViewModel.currentURL)
        XCTAssertEqual(manager.activeTabIndex, 0)
        XCTAssertFalse(manager.showTabOverview)
        XCTAssertEqual(manager.lastTabClosedRevision, 1)
        XCTAssertEqual(Set(manager.recentlyClosed.map(\.id)), [first.id, second.id])
    }

    func testEmptyOrStaleIdentifiersDoNotCloseAnythingOrCreateBlankTabs() {
        let manager = makeManager()
        let current = manager.createTab(url: URL(string: "https://example.com/"))
        let visit = manager.activeTab?.lastAccessedAt
        manager.closeTabs(ids: [])
        manager.closeTabs(ids: [UUID()])
        XCTAssertEqual(manager.tabs.map(\.id), [current.id])
        XCTAssertEqual(manager.activeTab?.lastAccessedAt, visit)
        XCTAssertTrue(manager.recentlyClosed.isEmpty)
        XCTAssertEqual(manager.lastTabClosedRevision, 0)
    }

    func testClosingLastSingleTabOrAllTabsRequestsHomeOnce() {
        let manager = makeManager()
        manager.createTab(keyword: "previous search")
        manager.showTabOverview = true
        manager.closeTab(at: 0)
        XCTAssertEqual(manager.tabs.count, 1)
        XCTAssertNil(manager.activeTab?.keyword)
        XCTAssertFalse(manager.showTabOverview)
        XCTAssertEqual(manager.lastTabClosedRevision, 1)
        manager.createTab(keyword: "another search")
        manager.showTabOverview = true
        manager.closeAllTabs()
        XCTAssertEqual(manager.tabs.count, 1)
        XCTAssertFalse(manager.showTabOverview)
        XCTAssertEqual(manager.lastTabClosedRevision, 2)
        manager.resetTabsForPrivacy()
        XCTAssertEqual(manager.lastTabClosedRevision, 2, "An internal privacy reset is not a user closing the last tab")
    }

    func testConfirmationSnapshotDoesNotCloseNewOrMovedTabs() throws {
        let manager = makeManager()
        let moved = manager.createTab(url: URL(string: "https://example.com/one"))
        let original = manager.createTab(url: URL(string: "https://example.com/two"))
        let requested = try group("example.com", in: manager)
        moved.webViewModel.currentURL = URL(string: "https://other.test/moved")
        let added = manager.createTab(url: URL(string: "https://example.com/new"))
        let ids = requested.tabIDsStillInGroup(manager.tabs)
        XCTAssertEqual(ids, [original.id])
        manager.closeTabs(ids: ids)
        XCTAssertEqual(manager.tabs.map(\.id), [moved.id, added.id])
        XCTAssertTrue(requested.tabIDsStillInGroup(manager.tabs).isEmpty)
    }

    func testOrdinaryGroupClosurePersistsSurvivorsAndCanRestoreClosedTabs() throws {
        let manager = makeManager()
        let closed = manager.createTab(url: URL(string: "https://example.com/article"))
        let survivor = manager.createTab(url: URL(string: "https://other.test/current"))
        manager.closeTabs(ids: [closed.id])
        manager.saveToDisk()
        let restored = TabManager(storageKey: try XCTUnwrap(managers.first?.0))
        XCTAssertEqual(restored.tabs.map(\.id), [survivor.id])
        XCTAssertEqual(restored.activeTab?.id, survivor.id)
        let record = try XCTUnwrap(manager.recentlyClosed.first)
        manager.restoreClosedTab(record)
        XCTAssertEqual(manager.activeTab?.webViewModel.currentURL, URL(string: "https://example.com/article"))
        XCTAssertTrue(manager.recentlyClosed.isEmpty)
    }

    func testPrivateGroupClosureDoesNotRecordRecentlyClosedOrPersistPrivateTabs() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = makeManager()
        let key = try XCTUnwrap(managers.first?.0)
        let originalState = UserDefaults.standard.data(forKey: key)
        let closed = manager.createTab(url: URL(string: "https://private.example/sensitive"))
        manager.closeTabs(ids: [closed.id])
        manager.saveToDisk()
        XCTAssertTrue(manager.recentlyClosed.isEmpty)
        XCTAssertEqual(manager.tabs.count, 1)
        XCTAssertEqual(UserDefaults.standard.data(forKey: key), originalState)
    }

    func testGroupClosureKeepsTheExistingRecentlyClosedLimit() throws {
        let manager = makeManager()
        for index in 0..<15 { manager.createTab(url: URL(string: "https://example.com/\(index)")) }
        let survivor = manager.createTab(url: URL(string: "https://other.test/"))
        manager.closeTabs(ids: try group("example.com", in: manager).tabIDsStillInGroup(manager.tabs))
        XCTAssertEqual(manager.tabs.map(\.id), [survivor.id])
        XCTAssertEqual(manager.recentlyClosed.count, TabManager.maxRecentlyClosed)
        XCTAssertTrue(manager.recentlyClosed.allSatisfy { $0.url?.host == "example.com" })
    }
}
