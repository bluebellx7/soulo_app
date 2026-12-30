import XCTest
import SwiftUI
import WebKit
@testable import Soulo

final class TabManagerTests: XCTestCase {
    @MainActor
    func testScriptCloseRequiresNativeConfirmationAndPreservesNewTabsAndOtherWindows() throws {
        let defaults = UserDefaults.standard
        let privacy = AppConstants.StorageKeys.isIncognito
        let previous = defaults.object(forKey: privacy)
        let key = "script-close-" + UUID().uuidString
        defaults.set(false, forKey: privacy)
        defer {
            defaults.set(previous, forKey: privacy)
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: key + "-second")
        }
        let manager = TabManager(storageKey: key)
        let other = TabManager(storageKey: key + "-second")
        let otherIDs = other.tabs.map(\.id)
        let source = try XCTUnwrap(manager.activeTab?.webViewModel)
        let scriptID = UUID()
        let command = UserScriptMenuCommand(id: "confirm", scriptID: scriptID, scriptName: "Fixture",
            title: AppLocalization.string("tab_close_all"), action: .closeNormalTabs)
        XCTAssertNil(manager.scriptCloseRequest(for: command, from: source))
        source.registerUserScriptMenuCommand(id: command.id, scriptID: scriptID, scriptName: command.scriptName,
                                             title: "untrusted caption", action: .closeNormalTabs)
        _ = manager.createTab(switchTo: false)
        let request = try XCTUnwrap(manager.scriptCloseRequest(for: command, from: source))
        XCTAssertNil(other.scriptCloseRequest(for: command, from: source))
        source.executeUserScriptMenuCommand(command)
        XCTAssertEqual(manager.tabs.count, 2)
        let later = manager.createTab(switchTo: false)
        defaults.set(true, forKey: privacy)
        manager.confirmScriptClose(request, from: source)
        XCTAssertEqual(manager.tabs.count, 3)
        defaults.set(false, forKey: privacy)
        manager.confirmScriptClose(request, from: source)
        XCTAssertEqual(manager.tabs.map(\.id), [later.id])
        XCTAssertEqual(other.tabs.map(\.id), otherIDs)
    }

    @MainActor
    func testTabPinSurvivesRelaunchAndRestoringAClosedTab() throws {
        let key = "pinned-tabs-" + UUID().uuidString
        let previousPrivacy = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.set(previousPrivacy, forKey: "is_incognito")
        }
        let manager = TabManager(storageKey: key)
        let pinned = try XCTUnwrap(manager.activeTab)
        let unpinned = manager.createTab(switchTo: false)
        manager.togglePin(for: pinned.id)
        manager.saveToDisk()

        let restored = TabManager(storageKey: key)
        XCTAssertEqual(restored.tabs.map(\.id), [pinned.id, unpinned.id])
        XCTAssertEqual(restored.tabs.filter(\.isPinned).map(\.id), [pinned.id])
        restored.closeTab(id: pinned.id)
        let closed = try XCTUnwrap(restored.recentlyClosed.first)
        XCTAssertTrue(closed.isPinned)
        restored.restoreClosedTab(closed)
        let reopened = try XCTUnwrap(restored.activeTab)
        XCTAssertTrue(reopened.isPinned)
        restored.togglePin(for: reopened.id)
        restored.saveToDisk()
        XCTAssertFalse(TabManager(storageKey: key).tabs.contains(where: \.isPinned))
    }

    @MainActor
    func testExtensionChangesRefreshVisiblePageAndDeferOtherWebViews() async throws {
        let storageKey = "extension-refresh-" + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: storageKey) }
        let manager = TabManager(storageKey: storageKey)
        let url = try XCTUnwrap(URL(string: "https://example.test/"))
        let warmTab = try XCTUnwrap(manager.activeTab)
        warmTab.webViewModel.loadCachedURL(url)
        let visibleTab = manager.createTab()
        visibleTab.webViewModel.loadCachedURL(url)
        let coldTab = manager.createTab(switchTo: false)
        coldTab.webViewModel.loadCachedURL(url)
        let warmView = WKWebView()
        warmTab.webViewModel.webView = warmView
        let visibleView = WKWebView()
        visibleTab.webViewModel.webView = visibleView

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(visibleView)
        window.isHidden = false
        defer { window.isHidden = true }
        XCTAssertNotNil(visibleView.window)

        let warmRevision = warmTab.webViewModel.runtimeRevision
        let coldRevision = coldTab.webViewModel.runtimeRevision
        NotificationCenter.default.post(name: .browserExtensionsChanged, object: nil)
        NotificationCenter.default.post(name: .browserExtensionsChanged, object: nil)
        for _ in 0..<30 where visibleTab.webViewModel.webView != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(visibleTab.webViewModel.webView)
        XCTAssertTrue(warmTab.webViewModel.webView === warmView)
        XCTAssertEqual(warmTab.webViewModel.runtimeRevision, warmRevision)
        XCTAssertEqual(coldTab.webViewModel.runtimeRevision, coldRevision)

        manager.switchToTab(id: warmTab.id)
        XCTAssertNil(warmTab.webViewModel.webView)
        XCTAssertNotEqual(warmTab.webViewModel.runtimeRevision, warmRevision)
        XCTAssertEqual(warmTab.webViewModel.currentURL, url)
        XCTAssertEqual(coldTab.webViewModel.runtimeRevision, coldRevision)
    }

    @MainActor
    func testLateExtensionRestoreKeepsInteractedPageUntilExplicitReload() async throws {
        let key = "extension-restore-" + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let manager = TabManager(storageKey: key)
        let model = try XCTUnwrap(manager.activeWebViewModel)
        let url = try XCTUnwrap(URL(string: "https://example.test/"))
        model.loadCachedURL(url)
        let web = WKWebView()
        model.webView = web
        model.updateLoading(false)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }

        let revision = model.runtimeRevision
        NotificationCenter.default.post(name: .browserExtensionsChanged, object: nil,
                                        userInfo: [Notification.extensionRestoredAtLaunchKey: true])
        // A gesture may arrive between the notification and the queued refresh.
        model.recordDocumentInteraction(in: web)
        await Task.yield()
        XCTAssertFalse(model.refreshExtensionRuntimeIfNeeded())
        XCTAssertTrue(model.webView === web)
        XCTAssertEqual(model.runtimeRevision, revision)
        model.reload()
        XCTAssertNil(model.webView)
        XCTAssertNotEqual(model.runtimeRevision, revision)
        XCTAssertEqual(model.currentURL, url)
    }

    @MainActor
    func testLateExtensionRestorePreservesScriptNavigationsUntilExplicitReload() throws {
        let model = WebViewModel()
        let first = try XCTUnwrap(URL(string: "https://example.test/start"))
        let next = try XCTUnwrap(URL(string: "https://example.test/next"))
        let web = WKWebView()
        model.webView = web
        model.loadCachedURL(first)
        model.historyDocumentDidCommit(to: first)
        model.historyDocumentDidCommit(to: next)
        model.invalidateExtensionRuntime(.restoredAtLaunch)
        XCTAssertFalse(model.refreshExtensionRuntimeIfNeeded())
        XCTAssertTrue(model.webView === web)
        XCTAssertTrue(model.refreshWithPendingExtensionChanges())
        XCTAssertNil(model.webView)
        model.webView = WKWebView()
        model.historyDocumentDidCommit(to: next)
        model.invalidateExtensionRuntime(.restoredAtLaunch)
        XCTAssertTrue(model.refreshExtensionRuntimeIfNeeded())
    }

    @MainActor
    func testExtensionRestoreRefreshesUntouchedPagesAndDoesNotOverrideSettings() throws {
        let url = try XCTUnwrap(URL(string: "https://example.test/"))
        for interacted in [false, true] {
            let model = WebViewModel()
            model.loadCachedURL(url)
            let web = WKWebView()
            model.webView = web
            if interacted {
                model.recordDocumentInteraction(in: web)
                model.invalidateExtensionRuntime(.automatic)
            }
            model.invalidateExtensionRuntime(.restoredAtLaunch)
            XCTAssertTrue(model.refreshExtensionRuntimeIfNeeded())
            XCTAssertNil(model.webView)
        }
    }

    @MainActor
    func testExtensionTogglePreservesMountedPagesUntilReloadOrManagementDismissal() async throws {
        let storageKey = "extension-deferred-" + UUID().uuidString
        let store = FileManager.default.temporaryDirectory.appendingPathComponent(storageKey)
        defer {
            UserDefaults.standard.removeObject(forKey: storageKey)
            try? FileManager.default.removeItem(at: store)
        }
        let service = BrowserExtensionService(extensionRoot: store)
        let script = try service.saveUserScript(id: nil, fallbackName: "Deferred fixture",
            source: "document.body.dataset.extensionFixture = 'enabled';",
            explicitPatterns: ["https://example.test/*"], injectionTime: nil)
        let manager = TabManager(storageKey: storageKey)
        let url = try XCTUnwrap(URL(string: "https://example.test/"))
        let first = try XCTUnwrap(manager.activeTab)
        first.webViewModel.loadCachedURL(url)
        let second = manager.createTab()
        let firstView = WKWebView()
        let secondView = WKWebView()
        second.webViewModel.loadCachedURL(url)
        first.webViewModel.webView = firstView
        second.webViewModel.webView = secondView
        first.webViewModel.updateLoading(false)
        second.webViewModel.updateLoading(false)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(firstView)
        controller.view.addSubview(secondView)
        window.isHidden = false
        defer { window.isHidden = true }

        service.setUserScriptEnabled(script.id, enabled: false)
        service.setUserScriptEnabled(script.id, enabled: true)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(second.webViewModel.webView === secondView)
        manager.switchToTab(id: first.id)
        XCTAssertTrue(first.webViewModel.webView === firstView)
        first.webViewModel.updateLoading(false)
        first.webViewModel.reload()
        XCTAssertNil(first.webViewModel.webView)
        XCTAssertEqual(first.webViewModel.currentURL, url)
        XCTAssertTrue(second.webViewModel.webView === secondView)

        manager.switchToTab(id: second.id)
        second.webViewModel.applyExtensionChangesAfterManagement()
        for _ in 0..<100 where second.webViewModel.webView != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(second.webViewModel.webView)
        XCTAssertEqual(second.webViewModel.currentURL, url)
        XCTAssertFalse(second.webViewModel.refreshExtensionRuntimeIfNeeded(includeDeferred: true))
    }

    @MainActor
    func testRestartRestoreIsOptInPreservesDestinationAndSkipsPrivateBrowsing() throws {
        let suite = "RestartRestore." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let key = "restart-tabs-" + UUID().uuidString
        let previousPrivacy = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        defer {
            defaults.removePersistentDomain(forName: suite)
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: "\(key).last_visible_screen")
            if let previousPrivacy { UserDefaults.standard.set(previousPrivacy, forKey: "is_incognito") }
            else { UserDefaults.standard.removeObject(forKey: "is_incognito") }
        }
        let manager = TabManager(storageKey: key)
        let destination = try XCTUnwrap(URL(string: "https://example.com/article/last"))
        manager.tabs[manager.activeTabIndex].keyword = "original query"
        manager.activeWebViewModel?.loadCachedURL(destination)
        manager.saveToDisk()
        let restored = TabManager(storageKey: key)
        let search = SearchViewModel()
        defaults.set(true, forKey: BrowserInitialPreferences.restoreLastPageKey)
        XCTAssertFalse(search.restoreLastPageIfEnabled(tabManager: restored, defaults: defaults), "A saved tab alone doesn't indicate that the browser was visible")
        manager.rememberVisibleScreen(isBrowsing: true)
        defaults.set(false, forKey: BrowserInitialPreferences.restoreLastPageKey)
        XCTAssertFalse(search.restoreLastPageIfEnabled(tabManager: restored, defaults: defaults))
        XCTAssertFalse(search.isSearching)
        XCTAssertEqual(restored.activeWebViewModel?.currentURL, destination)
        defaults.set(true, forKey: BrowserInitialPreferences.restoreLastPageKey)
        XCTAssertTrue(search.restoreLastPageIfEnabled(tabManager: restored, defaults: defaults))
        XCTAssertTrue(search.isSearching)
        XCTAssertEqual(search.currentKeyword, "original query")
        XCTAssertEqual(restored.activeWebViewModel?.currentURL, destination)
        XCTAssertEqual(restored.tabCount, 1)
        XCTAssertNil(restored.activeWebViewModel?.webView, "Restoration must keep WebKit lazy until the page mounts")
        search.clearSearch()
        restored.rememberVisibleScreen(isBrowsing: false)
        let reopened = TabManager(storageKey: key)
        XCTAssertFalse(search.restoreLastPageIfEnabled(tabManager: reopened, defaults: defaults))
        XCTAssertEqual(reopened.activeWebViewModel?.currentURL, destination, "Returning to Home keeps existing tabs")
        reopened.rememberVisibleScreen(isBrowsing: true)
        search.isIncognito = true
        XCTAssertFalse(search.restoreLastPageIfEnabled(tabManager: reopened, defaults: defaults))
        XCTAssertFalse(search.isSearching)
        XCTAssertEqual(CloudSettingsSyncEngine.snapshot(defaults)[BrowserInitialPreferences.restoreLastPageKey] as? Bool, true)
    }

    @MainActor
    func testJavaScriptBridgePreservesUndefinedNullValuesAndErrors() async throws {
        let web = WKWebView()
        web.loadHTMLString("<html><body>JavaScript bridge</body></html>", baseURL: nil)
        for _ in 0..<300 where web.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(web.isLoading)
        defer { web.stopLoading() }

        let undefined = try await web.evaluateCompatibleJavaScript("void 0")
        XCTAssertNil(undefined)
        let isolatedUndefined = try await web.evaluateCompatibleJavaScript("void 0", contentWorld: .defaultClient)
        XCTAssertNil(isolatedUndefined)
        let null = try await web.evaluateCompatibleJavaScript("null")
        XCTAssertTrue(null is NSNull)
        let object = try await web.evaluateCompatibleJavaScript("({value: 7})", contentWorld: .defaultClient)
        XCTAssertEqual((object as? [String: Int])?["value"], 7)
        do {
            _ = try await web.evaluateCompatibleJavaScript("throw new Error('bridge regression')", contentWorld: .defaultClient)
            XCTFail("JavaScript errors must propagate through the optional-result bridge")
        } catch {
            XCTAssertEqual((error as NSError).domain, WKError.errorDomain)
        }
        let callback: Result<Any, Error> = await withCheckedContinuation { continuation in
            web.evaluateCompatibleJavaScript("void 0", in: nil, in: .page) { continuation.resume(returning: $0) }
        }
        switch callback {
        case .success(let value): XCTAssertTrue(value is NSNull)
        case .failure(let error): XCTFail("Undefined is a valid result: \(error)")
        }
    }

    private let storageKey = "soulo_saved_tabs"

    @MainActor
    func testSavedShenmaTabKeepsItsPlatformWhenRestoredAsQuark() throws {
        let key = "quark-tab-migration-\(UUID())"
        let platforms = PlatformDataStore.shared.platforms
        PlatformDataStore.shared.platforms = PlatformDataStore.defaultPlatforms()
        let privacy = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        UserDefaults.standard.set(Data(#"{"tabs":[],"activeIndex":0}"#.utf8), forKey: key)
        defer {
            PlatformDataStore.shared.platforms = platforms
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.set(privacy, forKey: "is_incognito")
        }
        var legacy = try XCTUnwrap(PlatformDataStore.shared.platforms.first { $0.name == "platform_quark" })
        legacy.name = "platform_shenma"
        let url = URL(string: "https://m.sm.cn/s?q=legacy")!
        let manager = TabManager(storageKey: key)
        manager.createTab(url: url, keyword: "legacy", platform: legacy)
        manager.saveToDisk()
        let restored = TabManager(storageKey: key)
        let tab = try XCTUnwrap(restored.tabs.first { $0.keyword == "legacy" })
        XCTAssertEqual(tab.platform?.name, "platform_quark")
        XCTAssertEqual(tab.webViewModel.currentURL, url, "Restoring a tab must preserve its existing page")
    }

    @MainActor
    func testOverviewUsesRecentVisitsWithoutReorderingTheTabStripAndSurvivesRestart() throws {
        let key = "recent-overview-\(UUID())"
        UserDefaults.standard.set(Data(#"{"tabs":[],"activeIndex":0}"#.utf8), forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let manager = TabManager(storageKey: key)
        let first = manager.createTab(url: URL(string: "https://first.example/article"))
        let second = manager.createTab(url: URL(string: "https://second.example/article"))
        let third = manager.createTab(url: URL(string: "https://third.example/article"))
        let stripOrder = manager.tabs.map(\.id)
        manager.switchToTab(id: first.id)
        XCTAssertEqual(Array(manager.tabsForOverview.prefix(3)).map(\.id), [first.id, third.id, second.id])
        XCTAssertEqual(manager.tabs.map(\.id), stripOrder)
        let lastVisit = try XCTUnwrap(manager.activeTab?.lastAccessedAt)
        let background = manager.createTab(url: URL(string: "https://background.example/"), switchTo: false)
        XCTAssertEqual(manager.activeTab?.lastAccessedAt, lastVisit, "A background operation is not a new visit")
        manager.closeTab(id: background.id)
        XCTAssertEqual(manager.activeTab?.lastAccessedAt, lastVisit)
        manager.saveToDisk()
        let restored = TabManager(storageKey: key)
        XCTAssertEqual(restored.tabsForOverview.map(\.id), manager.tabsForOverview.map(\.id))
        XCTAssertEqual(restored.tabs.map(\.id), stripOrder)
        XCTAssertTrue(restored.tabs.allSatisfy { $0.webViewModel.webView == nil }, "Sorting and restoring must not load webpages")
    }

    @MainActor
    func testClosingTheCurrentOverviewTabActivatesItsRecentSuccessorDirectly() throws {
        let key = "recent-tab-close-\(UUID())"
        UserDefaults.standard.set(Data(#"{"tabs":[],"activeIndex":0}"#.utf8), forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let manager = TabManager(storageKey: key)
        let first = manager.createTab(keyword: "first")
        let middle = manager.createTab(keyword: "middle")
        let newest = manager.createTab(keyword: "newest")
        manager.switchToTab(id: first.id)
        let middleVisit = try XCTUnwrap(manager.tabs.first { $0.id == middle.id }?.lastAccessedAt)
        let next = try XCTUnwrap(manager.tabsForOverview.dropFirst().first)
        XCTAssertEqual(next.id, newest.id)
        manager.closeTab(at: try XCTUnwrap(manager.tabs.firstIndex { $0.id == first.id }), nextActiveTabID: next.id)
        XCTAssertEqual(manager.activeTab?.id, newest.id)
        XCTAssertEqual(manager.tabs.first { $0.id == middle.id }?.lastAccessedAt, middleVisit, "Do not activate an intermediate page")
        XCTAssertEqual(manager.recentlyClosed.first?.id, first.id)
        XCTAssertFalse(manager.tabs.contains { $0.id == first.id })
    }

    @MainActor
    func testOldSessionKeepsActiveIdentityAndDeterministicOverviewOrder() throws {
        let key = "legacy-tab-order-\(UUID())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let ids = (0..<4).map { _ in UUID().uuidString }
        let state: [String: Any] = ["tabs": [
            ["id": ids[0], "urlString": "https://old.example/first"],
            ["id": ids[1], "urlString": "webkit-extension://expired/page"],
            ["id": ids[2].lowercased(), "urlString": "https://old.example/current"],
            ["id": ids[3], "urlString": "https://other.example/"]
        ], "activeIndex": 2, "savedAt": 100.0]
        UserDefaults.standard.set(try JSONSerialization.data(withJSONObject: state), forKey: key)
        let manager = TabManager(storageKey: key)
        XCTAssertEqual(manager.activeTab?.id.uuidString, ids[2])
        XCTAssertEqual(manager.tabsForOverview.map { $0.id.uuidString }, [ids[2], ids[0], ids[3]])
        manager.saveToDisk()
        XCTAssertEqual(TabManager(storageKey: key).tabsForOverview.map(\.id), manager.tabsForOverview.map(\.id))
    }

    @MainActor
    func testSystemFindCountsNavigatesAndDismissesWithoutPageScripts() async throws {
        // WebKit process launch and the system find UI complete independently.
        // Never send a search to the initial blank document.
        func waitForFind(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition() && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertTrue(condition(), file: file, line: line)
        }
        let key = "native-find-\(UUID())"
        let manager = TabManager(storageKey: key)
        let model = try XCTUnwrap(manager.activeWebViewModel)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.makeKeyAndVisible()
        model.webView = web
        defer {
            manager.dismissFindInPage(); model.releaseWebViewRuntime()
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            manager.saveToDisk(); UserDefaults.standard.removeObject(forKey: key)
        }
        web.loadHTMLString("""
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <p>needle one</p><p style="margin-top:1000px">needle two</p>
        <p>a+b's [draft]</p><p style="display:none">a+b's [draft]</p>
        <script>window.find=undefined;window.pageMarker=42;</script>
        """, baseURL: URL(string: "https://example.com/find"))
        try await waitForFind { !web.isLoading && web.url?.path == "/find" }
        let marker = try await web.evaluateJavaScript("window.pageMarker")
        XCTAssertEqual(marker as? Int, 42)
        manager.startFindInPage()
        let interaction = try XCTUnwrap(web.findInteraction)
        try await waitForFind { interaction.isFindNavigatorVisible && interaction.activeFindSession != nil }
        let session = try XCTUnwrap(interaction.activeFindSession)
        interaction.searchText = "needle"
        session.performSearch(query: "needle", options: nil)
        try await waitForFind { session.resultCount == 2 }
        session.highlightNextResult(in: .forward)
        try await waitForFind { session.highlightedResultIndex != NSNotFound }
        let first = session.highlightedResultIndex
        session.highlightNextResult(in: .forward)
        try await waitForFind {
            session.highlightedResultIndex != NSNotFound && session.highlightedResultIndex != first
        }
        session.highlightNextResult(in: .backward)
        try await waitForFind { session.highlightedResultIndex == first }
        session.performSearch(query: "a+b's [draft]", options: nil)
        try await waitForFind { session.resultCount == 1 }
        XCTAssertTrue(web.configuration.userContentController.userScripts.isEmpty)
        let unchangedMarker = try await web.evaluateJavaScript("window.pageMarker")
        XCTAssertEqual(unchangedMarker as? Int, 42)
        manager.createTab()
        try await waitForFind { !interaction.isFindNavigatorVisible }
        XCTAssertFalse(web.isFindInteractionEnabled)
        XCTAssertFalse(web.findInteraction?.isFindNavigatorVisible == true)
    }

    @MainActor
    func testDefaultWindowIdentityRestoresLatestWindowAndNewWindowsRemainIndependent() throws {
        let suite = "window-identity-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let older = UUID(), latest = UUID()
        for (id, date) in [(older, 10.0), (latest, 20.0)] {
            let state: [String: Any] = ["tabs": [["id": UUID().uuidString, "urlString": "https://example.com/article"]],
                "activeIndex": 0, "savedAt": date]
            defaults.set(try JSONSerialization.data(withJSONObject: state), forKey: "soulo_saved_tabs.\(id.uuidString)")
        }
        XCTAssertEqual(TabManager.mostRecentSavedWindowID(userDefaults: defaults), latest)
        let restored = BrowserWindowConfiguration.primaryID(userDefaults: defaults)
        XCTAssertEqual(restored, latest)
        XCTAssertEqual(BrowserWindowConfiguration.primaryID(userDefaults: defaults), restored)
        XCTAssertNotEqual(BrowserWindowConfiguration().id, restored)
        defaults.set(true, forKey: "is_incognito")
        XCTAssertEqual(TabManager.mostRecentSavedWindowID(userDefaults: defaults), latest)
        XCTAssertNotNil(defaults.data(forKey: "soulo_saved_tabs.\(older.uuidString)"), "Migrating the default window must preserve other windows")
    }

    @MainActor
    func testRestoreRepairsDuplicateTabIdentityAndKeepsSelectedPage() throws {
        let key = "duplicate-tab-fixture-\(UUID())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let sharedID = UUID()
        let firstURL = try XCTUnwrap(URL(string: "https://example.com/first"))
        let secondURL = try XCTUnwrap(URL(string: "https://example.com/second"))
        let tabs = [firstURL, secondURL].map { ["id": sharedID.uuidString, "urlString": $0.absoluteString] }
        let data = try JSONSerialization.data(withJSONObject: ["tabs": tabs, "activeIndex": 1])
        UserDefaults.standard.set(data, forKey: key)

        let restored = TabManager(storageKey: key)
        XCTAssertEqual(restored.tabs.map(\.webViewModel.currentURL), [firstURL, secondURL])
        XCTAssertEqual(restored.tabs.first?.id, sharedID)
        XCTAssertEqual(Set(restored.tabs.map(\.id)).count, 2)
        XCTAssertEqual(restored.activeWebViewModel?.currentURL, secondURL)
    }

    @MainActor
    func testSavedTabsRestoreTheirTitlesWithoutCreatingWebViews() async throws {
        let key = "tab-titles-\(UUID())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let manager = TabManager(storageKey: key)
        let url = try XCTUnwrap(URL(string: "https://example.com/article"))
        manager.activeWebViewModel?.loadURL(url)
        manager.activeWebViewModel?.updateTitle("Saved article")
        // The coalescing delay starts only once the main run loop delivers
        // the title change. Wait for the actual automatic write under load.
        let deadline = ContinuousClock.now + .seconds(4)
        while UserDefaults.standard.data(forKey: key) == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotNil(UserDefaults.standard.data(forKey: key))
        let restored = TabManager(storageKey: key)
        XCTAssertEqual(restored.activeWebViewModel?.pageTitle, "Saved article")
        XCTAssertEqual(restored.activeWebViewModel?.currentURL, url)
        XCTAssertNil(restored.activeWebViewModel?.webView)
    }

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: storageKey)
        UserDefaults.standard.set(false, forKey: "is_incognito")
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: storageKey)
        UserDefaults.standard.removeObject(forKey: "is_incognito")
        super.tearDown()
    }

    @MainActor
    func testPrivateEntryKeepsNormalRuntimeIsolatedAndDoesNotResetTwice() throws {
        let manager = TabManager()
        let search = SearchViewModel()
        let old = try XCTUnwrap(manager.activeWebViewModel)
        old.webView = WKWebView()
        search.searchText = "previous query"
        search.currentKeyword = "previous query"
        search.suggestions = ["previous suggestion"]
        search.showClipboardPrompt = true

        XCTAssertTrue(search.setPrivateBrowsing(true, tabManager: manager))
        XCTAssertTrue(search.isIncognito)
        XCTAssertNotNil(old.webView)
        XCTAssertNil(manager.activeWebViewModel?.currentURL)
        XCTAssertNil(manager.activeWebViewModel?.webView)
        XCTAssertTrue(search.suggestions.isEmpty)
        XCTAssertFalse(search.showClipboardPrompt)
        let privateTab = try XCTUnwrap(manager.activeTab)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        privateTab.webViewModel.webView = WKWebView(frame: .zero, configuration: configuration)
        XCTAssertFalse(manager.synchronizePrivacyMode(), "A later SwiftUI update must not discard the new request")
        XCTAssertEqual(manager.activeTab?.id, privateTab.id)
        XCTAssertNotNil(privateTab.webViewModel.webView)

        XCTAssertTrue(search.setPrivateBrowsing(false, tabManager: manager))
        XCTAssertNotNil(privateTab.webViewModel.webView)
        XCTAssertNotEqual(manager.activeTab?.id, privateTab.id)
        XCTAssertTrue(manager.activeWebViewModel === old)
        XCTAssertTrue(privateTab.webViewModel.privateWebsiteDataStore === configuration.websiteDataStore)
        manager.releaseInactiveTabsForMemoryPressure()
        XCTAssertNil(privateTab.webViewModel.webView)
        XCTAssertNotNil(old.webView)
    }

    @MainActor
    func testPrivateModeChangeAlsoReconcilesOtherWindow() throws {
        let first = TabManager(storageKey: "privacy-first-\(UUID())")
        let second = TabManager(storageKey: "privacy-second-\(UUID())")
        let old = try XCTUnwrap(second.activeWebViewModel)
        old.webView = WKWebView()
        let search = SearchViewModel()
        search.setPrivateBrowsing(true, tabManager: first)
        XCTAssertTrue(second.synchronizePrivacyMode())
        XCTAssertNotNil(old.webView)
        XCTAssertNil(second.activeWebViewModel?.webView)
        XCTAssertFalse(second.synchronizePrivacyMode())
    }

    @MainActor
    func testHomeSearchPreservesOriginalPageAndBrowserSearchReusesNewTab() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let search = SearchViewModel()
        let original = try XCTUnwrap(manager.activeTab)
        let originalURL = try XCTUnwrap(URL(string: "https://example.com/article"))
        original.webViewModel.loadURL(originalURL)
        manager.tabs[0].keyword = "original query"

        search.searchText = "new query"
        XCTAssertTrue(search.performHomeSearch(tabManager: manager, preferredRegion: .international, customGroup: nil))
        let result = try XCTUnwrap(manager.activeTab)
        XCTAssertEqual(manager.tabCount, 2)
        XCTAssertNotEqual(result.id, original.id)
        XCTAssertEqual(original.webViewModel.currentURL, originalURL)
        XCTAssertEqual(manager.tabs[0].keyword, "original query")
        XCTAssertEqual(result.keyword, "new query")
        XCTAssertTrue(search.isSearching)

        search.searchText = "refined query"
        search.performSearch()
        XCTAssertEqual(manager.activeTab?.id, result.id)
        XCTAssertEqual(manager.tabCount, 2)

        // A search waiting for its first WebKit load is already an occupied tab.
        search.clearSearch()
        search.searchText = "another home query"
        XCTAssertTrue(search.performHomeSearch(tabManager: manager, preferredRegion: .international, customGroup: nil))
        XCTAssertEqual(manager.tabCount, 3)
        XCTAssertNotEqual(manager.activeTab?.id, result.id)
        XCTAssertEqual(manager.tabs[1].keyword, "new query")
    }

    @MainActor
    func testHomeSearchReusesActiveBlankTabWithOtherPagesOpen() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let originalURL = try XCTUnwrap(URL(string: "https://example.com/article"))
        manager.activeWebViewModel?.loadURL(originalURL)
        let blank = manager.createTab()
        let search = SearchViewModel()
        search.searchText = "reuse blank"

        XCTAssertTrue(search.performHomeSearch(tabManager: manager, preferredRegion: .international, customGroup: nil))
        XCTAssertEqual(manager.tabCount, 2)
        XCTAssertEqual(manager.activeTab?.id, blank.id)
        XCTAssertEqual(manager.tabs[0].webViewModel.currentURL, originalURL)
        XCTAssertEqual(manager.activeTab?.keyword, "reuse blank")
    }

    @MainActor
    func testLibrarySelectionsPreserveOccupiedTabsAndPublishEveryRequest() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let original = try XCTUnwrap(manager.activeTab)
        let originalURL = URL(string: "https://example.com/original")!
        original.webViewModel.loadURL(originalURL)
        let search = SearchViewModel()
        let savedURL = "https://example.com/saved"
        var requests: [UUID] = []
        for expectedCount in 2...3 {
            XCTAssertTrue(search.openLibrarySelection(savedURL, tabManager: manager))
            requests.append(try XCTUnwrap(search.externalSearchRequestID))
            XCTAssertEqual(manager.tabCount, expectedCount)
            XCTAssertEqual(search.externalSearchRequestID, search.searchID)
            XCTAssertNotEqual(manager.activeTab?.id, original.id)
            XCTAssertEqual(manager.activeTab?.keyword, savedURL)
            XCTAssertEqual(original.webViewModel.currentURL, originalURL)
        }
        XCTAssertNotEqual(requests[0], requests[1], "Reopening the same record must still load its new tab")
        XCTAssertNotEqual(manager.tabs[1].id, manager.tabs[2].id)
    }

    @MainActor
    func testBookmarkOpensInCurrentTabUnlessNewTabIsRequested() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let current = try XCTUnwrap(manager.activeTab)
        let search = SearchViewModel()
        current.webViewModel.loadURL(URL(string: "https://example.test/original")!)
        let bookmark = URL(string: "https://example.test/bookmark")!

        XCTAssertTrue(search.openBookmark(bookmark.absoluteString, tabManager: manager))
        XCTAssertEqual(manager.activeTab?.id, current.id)
        XCTAssertEqual(current.webViewModel.currentURL, bookmark)
        XCTAssertEqual(manager.tabCount, 1)
        XCTAssertTrue(search.isSearching)

        let separateBookmark = URL(string: "https://example.test/second-bookmark")!
        XCTAssertTrue(search.openBookmark(separateBookmark.absoluteString, tabManager: manager, target: .newTab))
        XCTAssertEqual(manager.tabCount, 2)
        XCTAssertNotEqual(manager.activeTab?.id, current.id)
        XCTAssertEqual(manager.activeWebViewModel?.currentURL, separateBookmark)
        XCTAssertEqual(current.webViewModel.currentURL, bookmark)
    }

    @MainActor
    func testOpeningBookmarkFolderKeepsExistingPageAndDefersOtherLinksInOrder() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let search = SearchViewModel()
        let previous = try XCTUnwrap(manager.activeTab)
        let url = try XCTUnwrap(URL(string: "https://example.test/previous"))
        previous.webViewModel.loadURL(url)
        search.openBookmarkFolder([], tabManager: manager)
        XCTAssertEqual(manager.tabCount, 1)
        let links = (0..<105).map { (title: "Item \($0)", url: URL(string: "https://example.test/\($0)")!) }
        search.openBookmarkFolder(links, tabManager: manager)
        XCTAssertTrue(manager.isPrivateBrowsingSession)
        XCTAssertEqual(previous.webViewModel.currentURL, url)
        XCTAssertEqual(manager.activeTabIndex, 1)
        XCTAssertEqual(manager.tabs.dropFirst().map(\.webViewModel.currentURL), links.map { Optional($0.url) })
        XCTAssertEqual(manager.tabsForOverview.prefix(links.count).map(\.id), manager.tabs.dropFirst().map(\.id))
        XCTAssertTrue(manager.tabs.dropFirst(2).allSatisfy {
            !$0.isAlive && !$0.webViewModel.mediaSession.isActive && $0.webViewModel.webView == nil
                && $0.webViewModel.isPrivateBrowserTab == true && $0.browserControlSearchID == search.searchID
        })
        manager.switchToTab(at: 105)
        XCTAssertTrue(manager.activeTab?.isAlive == true)
        XCTAssertEqual(manager.activeTab?.displayTitle, "Item 104")
        XCTAssertEqual(manager.activeWebViewModel?.currentURL, links.last?.url)
    }

    @MainActor
    func testHomeBookmarkUsesAnEmptyTabAndPreservesOccupiedTabs() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let previous = try XCTUnwrap(manager.activeTab)
        let previousURL = URL(string: "https://example.test/previous")!
        previous.webViewModel.loadURL(previousURL)
        let search = SearchViewModel()
        let bookmark = URL(string: "https://example.test/bookmark")!

        XCTAssertTrue(search.openBookmark(bookmark.absoluteString, tabManager: manager, target: .emptyTab))
        XCTAssertEqual(manager.tabCount, 2)
        XCTAssertNotEqual(manager.activeTab?.id, previous.id)
        XCTAssertEqual(manager.activeWebViewModel?.currentURL, bookmark)
        XCTAssertEqual(previous.webViewModel.currentURL, previousURL)

        let blank = manager.createTab()
        search.clearSearch()
        XCTAssertTrue(search.openBookmark(bookmark.absoluteString, tabManager: manager, target: .emptyTab))
        XCTAssertEqual(manager.tabCount, 3)
        XCTAssertEqual(manager.activeTab?.id, blank.id)
        XCTAssertEqual(manager.activeWebViewModel?.currentURL, bookmark)
        XCTAssertEqual(previous.webViewModel.currentURL, previousURL)
    }

    @MainActor
    func testBookmarkOpensInTheExistingPrivateSession() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let original = try XCTUnwrap(manager.activeTab)
        let search = SearchViewModel()
        let bookmark = URL(string: "https://example.test/private-bookmark")!

        XCTAssertTrue(search.openBookmark(bookmark.absoluteString, tabManager: manager, target: .privateTab))
        XCTAssertTrue(search.isIncognito)
        XCTAssertEqual(manager.tabCount, 2)
        XCTAssertNotEqual(manager.activeTab?.id, original.id)
        XCTAssertEqual(manager.activeWebViewModel?.currentURL, bookmark)
        XCTAssertFalse(search.openBookmark("javascript:void(0)", tabManager: manager, target: .privateTab))
        XCTAssertEqual(manager.tabCount, 2)
    }

    @MainActor
    func testPrivateBookmarkPreservesBothGroupsAndOnlySavesOrdinaryTabs() throws {
        let manager = TabManager()
        let search = SearchViewModel()
        let first = try XCTUnwrap(manager.activeTab)
        first.webViewModel.loadURL(URL(string: "https://example.test/first")!)
        manager.togglePin(for: first.id)
        let second = manager.createTab(url: URL(string: "https://example.test/second"))
        let ordinaryIDs = manager.tabs.map(\.id)
        let privateURL = URL(string: "https://private.test/bookmark")!

        XCTAssertTrue(search.openBookmark(privateURL.absoluteString, tabManager: manager, target: .privateTab))
        let privateTab = try XCTUnwrap(manager.activeTab)
        XCTAssertEqual(privateTab.webViewModel.isPrivateBrowserTab, true)
        XCTAssertEqual(privateTab.webViewModel.currentURL, privateURL)
        XCTAssertTrue(Set(ordinaryIDs).isDisjoint(with: manager.tabs.map(\.id)))
        let extraPrivate = manager.createTab(url: URL(string: "https://private.test/other"))
        manager.closeTab(id: extraPrivate.id)
        XCTAssertTrue(manager.recentlyClosed.isEmpty)
        manager.saveToDisk()
        let saved = try XCTUnwrap(UserDefaults.standard.data(forKey: storageKey))
        let serialized = String(decoding: saved, as: UTF8.self)
        XCTAssertTrue(serialized.contains(first.id.uuidString))
        XCTAssertTrue(serialized.contains(second.id.uuidString))
        XCTAssertFalse(serialized.contains("private.test"))

        let restarted = TabManager()
        XCTAssertTrue(restarted.isPrivateBrowsingSession)
        XCTAssertTrue(restarted.activeTab?.isEmpty == true)
        XCTAssertTrue(search.setPrivateBrowsing(false, tabManager: manager))
        XCTAssertTrue(restarted.synchronizePrivacyMode())
        XCTAssertEqual(restarted.tabs.map(\.id), ordinaryIDs)
        XCTAssertEqual(manager.tabs.map(\.id), ordinaryIDs)
        XCTAssertEqual(manager.activeTab?.id, second.id)
        XCTAssertTrue(manager.tabs.first?.isPinned == true)
        XCTAssertTrue(search.setPrivateBrowsing(true, tabManager: manager))
        XCTAssertEqual(manager.activeTab?.id, privateTab.id)
        XCTAssertEqual(manager.activeTab?.webViewModel.currentURL, privateURL)
    }

    @MainActor
    func testLibraryKeywordReusesAnExplicitBlankTabWithoutReplacingOtherPages() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let originalURL = URL(string: "https://example.com/original")!
        manager.activeWebViewModel?.loadURL(originalURL)
        let blank = manager.createTab()
        let search = SearchViewModel()
        XCTAssertTrue(search.openLibrarySelection("saved search", tabManager: manager))
        XCTAssertEqual(manager.tabCount, 2)
        XCTAssertEqual(manager.activeTab?.id, blank.id)
        XCTAssertEqual(search.currentKeyword, "saved search")
        XCTAssertEqual(search.externalSearchRequestID, search.searchID)
        XCTAssertEqual(manager.tabs[0].webViewModel.currentURL, originalURL)
    }

    @MainActor
    func testEmptyLibrarySelectionLeavesTheActivePageAndRequestUnchanged() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let originalURL = URL(string: "https://example.com/original")!
        manager.activeWebViewModel?.loadURL(originalURL)
        let search = SearchViewModel()
        search.searchText = "unfinished input"
        let searchID = search.searchID
        let tabID = manager.activeTab?.id
        XCTAssertFalse(search.openLibrarySelection(" \n\t ", tabManager: manager))
        XCTAssertEqual(manager.tabCount, 1)
        XCTAssertEqual(manager.activeTab?.id, tabID)
        XCTAssertEqual(manager.activeWebViewModel?.currentURL, originalURL)
        XCTAssertEqual(search.searchText, "unfinished input")
        XCTAssertEqual(search.searchID, searchID)
        XCTAssertNil(search.externalSearchRequestID)
    }

    @MainActor
    func testHomeSearchCreatesNewTabBeyondFormerLimitAndReusesBlankTab() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let originalURL = try XCTUnwrap(URL(string: "https://example.com/article"))
        manager.activeWebViewModel?.loadURL(originalURL)
        for index in 1..<100 { manager.createTab(keyword: "pending query \(index)") }
        let ids = manager.tabs.map(\.id)
        let search = SearchViewModel()
        search.searchText = "new home query"

        XCTAssertTrue(search.performHomeSearch(tabManager: manager, preferredRegion: .international, customGroup: nil))
        XCTAssertEqual(manager.tabCount, 101)
        XCTAssertEqual(Array(manager.tabs.prefix(100)).map(\.id), ids)
        XCTAssertEqual(manager.tabs[0].webViewModel.currentURL, originalURL)
        XCTAssertEqual(manager.activeTab?.keyword, "new home query")
        let blank = manager.createTab()
        search.clearSearch()
        search.searchText = "reuse blank"
        XCTAssertTrue(search.performHomeSearch(tabManager: manager, preferredRegion: .international, customGroup: nil))
        XCTAssertEqual(manager.tabCount, 102)
        XCTAssertEqual(manager.activeTab?.id, blank.id)
    }

    @MainActor
    func testEmptyHomeSearchLeavesExistingPageAlone() throws {
        UserDefaults.standard.set(true, forKey: "is_incognito")
        let manager = TabManager()
        let originalURL = try XCTUnwrap(URL(string: "https://example.com/article"))
        manager.activeWebViewModel?.loadURL(originalURL)
        let activeID = manager.activeTab?.id
        let search = SearchViewModel()
        search.searchText = " \n\t "

        XCTAssertFalse(search.performHomeSearch(tabManager: manager, preferredRegion: .international, customGroup: nil))
        XCTAssertEqual(manager.tabCount, 1)
        XCTAssertEqual(manager.activeTab?.id, activeID)
        XCTAssertEqual(manager.activeWebViewModel?.currentURL, originalURL)
        XCTAssertFalse(search.isSearching)
    }

    @MainActor
    func testCreateTabWithoutURLCreatesBlankTab() {
        let manager = TabManager()
        let originalURL = URL(string: "https://example.com/article")!

        manager.activeWebViewModel?.loadURL(originalURL)
        manager.tabs[0].keyword = "original search"

        let newTab = manager.createTab()

        XCTAssertEqual(manager.tabs.count, 2)
        XCTAssertEqual(manager.activeTabIndex, 1)
        XCTAssertEqual(manager.activeTab?.id, newTab.id)
        XCTAssertNil(newTab.webViewModel.currentURL)
        XCTAssertNil(newTab.keyword)
        XCTAssertNil(newTab.platform)
        XCTAssertTrue(newTab.webViewModel.pageTitle.isEmpty)
    }

    @MainActor
    func testBrowserIdentityIsScopedToOneTabAndRestoredWithThatTab() throws {
        let key = "browser-identity-\(UUID())"
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: "\(key).desktop_mode")
        }
        let manager = TabManager(storageKey: key)
        let original = try XCTUnwrap(manager.activeTab)
        let desktop = BrowserIdentity(mode: .desktop)
        XCTAssertTrue(original.webViewModel.setBrowserIdentity(desktop))
        let other = manager.createTab()
        XCTAssertEqual(other.webViewModel.browserIdentity, .automatic)
        XCTAssertFalse(other.webViewModel.isDesktopModeEnabled)
        let custom = BrowserIdentity(mode: .custom, userAgent: "Soulo Browser Identity Test")
        XCTAssertTrue(manager.createTab().webViewModel.setBrowserIdentity(custom))
        manager.saveToDisk()

        let restored = TabManager(storageKey: key)
        XCTAssertEqual(restored.tabs.map { $0.webViewModel.browserIdentity }, [desktop, .automatic, custom])
        XCTAssertEqual(restored.activeWebViewModel?.effectiveUserAgent, custom.userAgent)
        restored.closeTab(id: original.id)
        restored.restoreLastClosedTab()
        XCTAssertEqual(restored.activeWebViewModel?.browserIdentity, desktop)
        XCTAssertEqual(restored.activeWebViewModel?.effectiveUserAgent, AppConstants.desktopWebViewUserAgent)
    }

    @MainActor
    func testDesktopPreferenceAppliesToLaterTabsAndRestoredSession() throws {
        let key = "desktop-preference-\(UUID())"
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: "\(key).desktop_mode")
        }
        let manager = TabManager(storageKey: key)
        manager.setDesktopModeEnabled(true, reload: false)
        XCTAssertTrue(manager.createTab().webViewModel.isDesktopModeEnabled)

        manager.setDesktopModeForCurrentNavigation(false)
        XCTAssertTrue(manager.isDesktopMode, "A regular site must not undo the user's preference")
        manager.saveToDisk()

        let restored = TabManager(storageKey: key)
        XCTAssertTrue(restored.prefersDesktopMode)
        XCTAssertTrue(try XCTUnwrap(restored.activeWebViewModel).isDesktopModeEnabled)

        restored.setDesktopModeEnabled(false, reload: false)
        XCTAssertFalse(restored.createTab().webViewModel.isDesktopModeEnabled)
    }

    @MainActor
    func testDesktopPreferenceIsSharedAcrossBrowserWindows() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "soulo_desktop_mode")
        defaults.set(false, forKey: "soulo_desktop_mode")
        defer {
            if let previous { defaults.set(previous, forKey: "soulo_desktop_mode") }
            else { defaults.removeObject(forKey: "soulo_desktop_mode") }
        }

        let first = TabManager(storageKey: "soulo_saved_tabs.\(UUID())")
        let second = TabManager(storageKey: "soulo_saved_tabs.\(UUID())")
        first.setDesktopModeEnabled(true, reload: false)
        second.synchronizeDesktopMode()
        XCTAssertTrue(second.prefersDesktopMode)
        XCTAssertTrue(second.createTab().webViewModel.isDesktopModeEnabled)
    }

    @MainActor
    func testCreateTabWithURLLoadsRequestedURL() {
        let manager = TabManager()
        let targetURL = URL(string: "https://example.com/new")!

        let newTab = manager.createTab(url: targetURL, keyword: "new", platform: nil)

        XCTAssertEqual(manager.tabs.count, 2)
        XCTAssertEqual(manager.activeTabIndex, 1)
        XCTAssertEqual(newTab.webViewModel.currentURL, targetURL)
        XCTAssertEqual(newTab.keyword, "new")
    }

    @MainActor
    func testHundredsOfTabsKeepTheirIdentityAndRestoreWithoutLoadingWebKit() throws {
        let key = "many-tabs-\(UUID())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let manager = TabManager(storageKey: key)
        for index in 1..<500 {
            manager.createTab(url: URL(string: "https://example.com/\(index)"), keyword: "Query \(index)")
        }
        XCTAssertEqual(manager.tabCount, 500)
        XCTAssertTrue(manager.recentlyClosed.isEmpty)
        XCTAssertLessThanOrEqual(manager.tabs.filter(\.isAlive).count, TabManager.maxAliveTabs)
        XCTAssertTrue(manager.tabs.allSatisfy { $0.webViewModel.webView == nil })
        manager.switchToTab(at: 247)
        let ids = manager.tabs.map(\.id)
        manager.saveToDisk()
        let restored = TabManager(storageKey: key)
        XCTAssertEqual(restored.tabs.map(\.id), ids)
        XCTAssertEqual(restored.activeTabIndex, 247)
        XCTAssertEqual(restored.activeTab?.keyword, "Query 247")
        XCTAssertEqual(restored.tabs.filter(\.isAlive).count, 1)
        XCTAssertEqual(restored.tabs.filter { $0.webViewModel.isLoading }.map(\.id), [ids[247]])
        XCTAssertTrue(restored.tabs.allSatisfy { $0.webViewModel.webView == nil && $0.webViewModel.snapshot == nil })
        for index in [1, 247, 499] {
            XCTAssertEqual(restored.tabs[index].webViewModel.currentURL?.path, "/\(index)")
        }
        restored.switchToTab(at: 499)
        XCTAssertEqual(restored.activeWebViewModel?.currentURL?.path, "/499")
        XCTAssertTrue(restored.tabs[499].webViewModel.isLoading)
        XCTAssertTrue(restored.tabs[499].isAlive)
        restored.closeTab(at: 10)
        XCTAssertEqual(restored.activeTab?.id, ids[499])
        XCTAssertEqual(restored.tabCount, 499)
        // Leave no pending debounced writes after the storage fixture is removed.
        restored.saveToDisk()
    }

    @MainActor
    func testManyTabsSuspendDistantWebKitSessions() {
        let manager = TabManager()
        for index in 1..<(TabManager.maxAliveTabs + 4) {
            manager.createTab(url: URL(string: "https://example.com/\(index)"))
        }

        XCTAssertEqual(manager.tabs.count, TabManager.maxAliveTabs + 4)
        XCTAssertTrue(manager.tabs.prefix(4).allSatisfy { !$0.isAlive })
        XCTAssertTrue(manager.tabs.dropFirst(4).allSatisfy(\.isAlive))
    }

    @MainActor
    func testInactiveEmptyTabReleasesWebKitAndCanBeReopened() async throws {
        let manager = TabManager()
        let original = try XCTUnwrap(manager.activeTab)
        original.webViewModel.webView = WKWebView()
        manager.createTab()
        for _ in 0..<20 where original.webViewModel.webView != nil { await Task.yield() }
        XCTAssertNil(original.webViewModel.webView)
        XCTAssertEqual(manager.tabCount, 2)
        manager.switchToTab(id: original.id)
        XCTAssertEqual(manager.activeTab?.id, original.id)
        XCTAssertTrue(manager.activeTab?.isAlive == true)
        XCTAssertNil(original.webViewModel.currentURL)
    }

    @MainActor
    func testRecentDistantTabKeepsRuntimeAndMemoryWarningReleasesOnlyBackground() async throws {
        let manager = TabManager()
        let first = manager.activeTab!
        let web = WKWebView()
        first.webViewModel.loadCachedURL(try XCTUnwrap(URL(string: "https://example.com/first")))
        first.webViewModel.webView = web
        manager.createTab()
        manager.switchToTab(at: 0)
        XCTAssertTrue(first.webViewModel.webView === web)
        for _ in 0..<18 { manager.createTab() }
        XCTAssertEqual(manager.tabs.count, 20)
        XCTAssertLessThanOrEqual(manager.tabs.filter(\.isAlive).count, TabManager.maxAliveTabs)
        manager.switchToTab(at: 0)
        let active = manager.activeTab!
        manager.releaseInactiveTabsForMemoryPressure()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(manager.tabs.filter(\.isAlive).map(\.id), [active.id])
        XCTAssertEqual(manager.tabs.count, 20, "Memory pressure must not discard tabs")
        XCTAssertTrue(manager.tabs.dropFirst().allSatisfy { $0.webViewModel.webView == nil })
    }

    @MainActor
    func testRecentTabStaysWarmRegardlessOfPositionAndRapidSwitchDoesNotReload() async throws {
        let manager = TabManager()
        for index in 1...8 { manager.createTab(url: URL(string: "https://example.com/\(index)")) }
        manager.switchToTab(at: 0)
        let web = WKWebView()
        manager.activeWebViewModel?.loadCachedURL(try XCTUnwrap(URL(string: "https://example.com/first")))
        manager.activeWebViewModel?.webView = web
        manager.switchToTab(at: 8)
        manager.switchToTab(at: 0)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(manager.activeWebViewModel?.webView === web)
        XCTAssertTrue(manager.tabs[8].isAlive)
        XCTAssertLessThanOrEqual(manager.tabs.filter(\.isAlive).count, TabManager.maxAliveTabs)
    }

    @MainActor
    func testMediaDownloadSurvivesTabEvictionAndMemoryPressure() async throws {
        let manager = TabManager()
        let model = try XCTUnwrap(manager.activeWebViewModel)
        let web = WKWebView(); model.webView = web
        let url = try XCTUnwrap(URL(string: "https://example.com/video.mp4"))
        XCTAssertTrue(model.beginMediaDownload(url: url, name: "Video"))
        for _ in 0..<TabManager.maxAliveTabs + 1 { manager.createTab() }
        manager.releaseInactiveTabsForMemoryPressure()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(model.webView === web)
        model.finishMediaDownload(url: url)
        manager.releaseInactiveTabsForMemoryPressure()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(model.webView)
    }

    @MainActor
    func testSelectingAPendingEvictionKeepsTheOriginalRuntime() async throws {
        let manager = TabManager()
        let original = try XCTUnwrap(manager.activeTab)
        original.webViewModel.loadCachedURL(try XCTUnwrap(URL(string: "https://example.com/keep")))
        let web = WKWebView()
        original.webViewModel.webView = web
        manager.createTab()

        manager.releaseInactiveTabsForMemoryPressure()
        manager.switchToTab(id: original.id)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(manager.activeTab?.id, original.id)
        XCTAssertTrue(original.webViewModel.webView === web)
    }

    @MainActor
    func testPageDownloadRetainsItsWebViewAcrossTabEvictionAndMemoryPressure() async throws {
        let manager = TabManager()
        let model = try XCTUnwrap(manager.activeWebViewModel)
        let web = AccessibleWebView(frame: .zero, configuration: WKWebViewConfiguration())
        model.webView = web
        let id = UUID()
        web.activePageDownloadIDs.insert(id)
        for _ in 0..<TabManager.maxAliveTabs + 1 { manager.createTab() }
        manager.releaseInactiveTabsForMemoryPressure()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(model.webView === web)
        web.activePageDownloadIDs.remove(id)
        manager.releaseInactiveTabsForMemoryPressure()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(model.webView)
    }

    @MainActor
    func testIndependentWindowStorageKeepsTabSessionsSeparate() {
        let firstKey = "soulo_saved_tabs.window-a.\(UUID().uuidString)"
        let secondKey = "soulo_saved_tabs.window-b.\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removeObject(forKey: firstKey)
            UserDefaults.standard.removeObject(forKey: secondKey)
        }

        let first = TabManager(storageKey: firstKey)
        first.createTab(url: URL(string: "https://example.com/window-a"))
        first.saveToDisk()

        let second = TabManager(storageKey: secondKey)
        XCTAssertEqual(second.tabs.count, 1)
        XCTAssertNil(second.activeWebViewModel?.currentURL)

        let restoredFirst = TabManager(storageKey: firstKey)
        XCTAssertEqual(restoredFirst.tabs.count, 2)
        XCTAssertEqual(restoredFirst.activeWebViewModel?.currentURL?.absoluteString, "https://example.com/window-a")
    }

    @MainActor
    func testWebExtensionPageTabsAreSessionOnly() {
        let key = "soulo_saved_tabs.extension-pages.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let manager = TabManager(storageKey: key)
        manager.createTab(url: URL(string: "https://example.com/article"))
        manager.createTab(
            url: URL(string: "webkit-extension://temporary/options/options.html")
        )

        manager.saveToDisk()
        let restored = TabManager(storageKey: key)

        XCTAssertEqual(restored.tabs.count, 2)
        XCTAssertEqual(
            restored.tabs.compactMap { $0.webViewModel.currentURL?.absoluteString },
            ["https://example.com/article"]
        )
        XCTAssertEqual(restored.activeWebViewModel?.currentURL?.absoluteString, "https://example.com/article")
    }
}

@MainActor
final class PlatformDataStoreTests: XCTestCase {
    private let fixtureKeys = ["platform_config", "platform_config_version", "custom_groups", "region_name_overrides"]
    private var savedValues: [Any?] = []

    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        savedValues = fixtureKeys.map { defaults.object(forKey: $0) }
        defaults.set(try? JSONEncoder().encode(PlatformDataStore.defaultPlatforms()), forKey: "platform_config")
        defaults.removeObject(forKey: "platform_config_version")
        defaults.removeObject(forKey: "custom_groups")
        defaults.removeObject(forKey: "region_name_overrides")
        PlatformDataStore.shared.reloadFromDefaults()
    }

    override func tearDown() {
        for (key, value) in zip(fixtureKeys, savedValues) { UserDefaults.standard.set(value, forKey: key) }
        PlatformDataStore.shared.reloadFromDefaults()
        savedValues = []
        super.tearDown()
    }

    func testSavedShenmaIsReplacedInPlaceWithoutChangingVisibilityOrOrder() throws {
        let defaults = UserDefaults.standard, store = PlatformDataStore.shared
        let data = defaults.data(forKey: "platform_config"), version = defaults.object(forKey: "platform_config_version")
        defer {
            defaults.set(data, forKey: "platform_config"); defaults.set(version, forKey: "platform_config_version"); store.reloadFromDefaults()
        }
        var old = PlatformDataStore.defaultPlatforms()
        let index = try XCTUnwrap(old.firstIndex { $0.name == "platform_quark" })
        let id = old[index].id
        old[index].name = "platform_shenma"; old[index].iconName = "icon_shenma"
        old[index].homeURL = "https://m.sm.cn/"
        old[index].searchURLTemplate = "https://m.sm.cn/s?q=%@&from=smor&safe=1"
        old[index].isVisible = false
        defaults.set(try JSONEncoder().encode(old), forKey: "platform_config")
        defaults.set(45, forKey: "platform_config_version"); store.reloadFromDefaults()
        let replacement = try XCTUnwrap(store.platforms.first { $0.id == id })
        XCTAssertEqual(replacement.name, "platform_quark")
        XCTAssertEqual(replacement.iconName, "icon_quark")
        XCTAssertFalse(replacement.isVisible)
        XCTAssertEqual(replacement.searchURL(for: "天字怎么写")?.host, "quark.sm.cn")
        XCTAssertEqual(store.platforms(for: .china).map(\.id), old.filter { $0.region == .china }.map(\.id))
        store.reloadFromDefaults()
        XCTAssertEqual(store.platforms.filter { $0.name == "platform_quark" }.count, 1)
    }

    func testBaiduFirstMigrationKeepsDisabledFlagsAndOtherPlatformOrder() throws {
        let defaults = UserDefaults.standard, store = PlatformDataStore.shared
        let data = defaults.data(forKey: "platform_config"), version = defaults.object(forKey: "platform_config_version")
        defer {
            defaults.set(data, forKey: "platform_config"); defaults.set(version, forKey: "platform_config_version"); store.reloadFromDefaults()
        }
        var old = PlatformDataStore.defaultPlatforms()
        let baidu = try XCTUnwrap(old.firstIndex { $0.name == "platform_baidu" })
        let quark = try XCTUnwrap(old.firstIndex { $0.name == "platform_quark" })
        old[baidu].sortOrder = 1; old[quark].sortOrder = 0
        old[baidu].isVisible = false
        let otherIDs = old.filter { $0.region == .china && $0.name != "platform_baidu" }.sorted { $0.sortOrder < $1.sortOrder }.map(\.id)
        defaults.set(try JSONEncoder().encode(old), forKey: "platform_config")
        defaults.set(46, forKey: "platform_config_version"); store.reloadFromDefaults()
        let china = store.platforms(for: .china)
        XCTAssertEqual(china.prefix(2).map(\.name), ["platform_baidu", "platform_quark"])
        XCTAssertEqual(china.filter { $0.name != "platform_baidu" }.map(\.id), otherIDs)
        XCTAssertEqual(china.first?.id, old[baidu].id)
        XCTAssertEqual(china.first?.isVisible, false)
        let orderedIDs = china.map(\.id)
        store.reloadFromDefaults()
        XCTAssertEqual(store.platforms(for: .china).map(\.id), orderedIDs)
    }

    func testLoadingRestoredPlatformsUpdatesOnlyTheRetiredBuiltInWeChatSearch() throws {
        let defaults = UserDefaults.standard, store = PlatformDataStore.shared
        let retiredTemplate = "https://weixin.sogou.com/weixinwap?type=2&ie=utf8&s_from=input&query=%@"
        var defaultsSnapshot = store.platforms
        let index = try XCTUnwrap(defaultsSnapshot.firstIndex { $0.name == "platform_wechat" })
        let searchURL = try XCTUnwrap(defaultsSnapshot[index].searchURL(for: "选股通 A&B"))
        XCTAssertEqual(searchURL.host, "m.sogou.com")
        XCTAssertEqual(searchURL.path, "/iweixin")
        XCTAssertEqual(URLComponents(url: searchURL, resolvingAgainstBaseURL: false)?.queryItems,
                       [.init(name: "tab", value: "weixin_vertical"), .init(name: "query", value: "选股通 A&B")])

        defaultsSnapshot[index].isVisible = false
        defaultsSnapshot[index].usageCount = 9
        let custom = SearchPlatform(id: UUID(), name: "微信文章", iconName: "icon_custom", searchURLTemplate: retiredTemplate,
            homeURL: "https://weixin.sogou.com", region: .china, isBuiltIn: false, isVisible: true,
            sortOrder: store.platforms(for: .china).count, usageCount: 0, isCustom: true)
        defaultsSnapshot.append(custom)
        var restored = defaultsSnapshot
        restored[index].searchURLTemplate = retiredTemplate
        defaults.set(try JSONEncoder().encode(restored), forKey: "platform_config")
        store.reloadFromDefaults()
        XCTAssertEqual(store.platforms, defaultsSnapshot)
        let saved = try XCTUnwrap(defaults.data(forKey: "platform_config"))
        XCTAssertEqual(try JSONDecoder().decode([SearchPlatform].self, from: saved), defaultsSnapshot)
    }

    func testQuarkDefaultsFollowBaiduAndUseTheOfficialSearchURL() throws {
        let china = PlatformDataStore.defaultPlatforms().filter { $0.region == .china }.sorted { $0.sortOrder < $1.sortOrder }
        let baidu = try XCTUnwrap(china.firstIndex { $0.name == "platform_baidu" })
        let quark = china[baidu + 1]
        XCTAssertEqual(quark.name, "platform_quark")
        XCTAssertTrue(quark.isVisible)
        XCTAssertFalse(quark.requiresLogin)
        XCTAssertNotNil(UIImage(named: quark.iconName))
        let url = try XCTUnwrap(quark.searchURL(for: "黑夜传说"))
        XCTAssertEqual(url.host, "quark.sm.cn")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value, "黑夜传说")
    }

    func testMetasoIsEnabledInChinaAndUsesDirectSearch() throws {
        let defaults = PlatformDataStore.defaultPlatforms()
        let matches = defaults.filter { $0.name == "platform_metaso" }
        XCTAssertEqual(matches.count, 1)
        let platform = try XCTUnwrap(matches.first)
        XCTAssertEqual(platform.region, .china)
        XCTAssertTrue(platform.isBuiltIn && platform.isVisible)
        XCTAssertFalse(platform.isCustom || platform.requiresLogin)
        XCTAssertEqual(platform.interactionType, .urlSearch)
        XCTAssertNotNil(UIImage(named: platform.iconName))
        XCTAssertEqual(platform.homePageURL?.absoluteString, "https://metaso.cn/")
        let query = "秘塔 AI & C++ #1?🙂"
        let url = try XCTUnwrap(platform.searchURL(for: query))
        XCTAssertEqual(url.host, "metaso.cn")
        XCTAssertEqual(url.path, "/")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "q", value: query)])
        XCTAssertFalse(url.absoluteString.contains("+"))
    }

    func testMetasoUpgradeKeepsOrderAndRespectsLaterChanges() throws {
        let store = PlatformDataStore.shared
        var previous = PlatformDataStore.defaultPlatforms().filter { $0.name != "platform_metaso" }
        previous.swapAt(0, 1)
        previous[0].sortOrder = 0
        previous[1].sortOrder = 1
        previous[1].isVisible = false
        let china = previous.filter { $0.region == .china }
        UserDefaults.standard.set(try JSONEncoder().encode(previous), forKey: "platform_config")
        UserDefaults.standard.set(47, forKey: "platform_config_version")
        store.reloadFromDefaults()
        let upgraded = store.platforms(for: .china)
        XCTAssertEqual(upgraded.dropLast().map(\.id), china.map(\.id))
        XCTAssertEqual(upgraded.dropLast().map(\.isVisible), china.map(\.isVisible))
        let metaso = try XCTUnwrap(upgraded.last)
        XCTAssertEqual(metaso.name, "platform_metaso")
        XCTAssertTrue(metaso.isVisible)
        store.toggleVisibility(for: metaso.id)
        store.reloadFromDefaults()
        XCTAssertEqual(store.platforms.filter { $0.name == "platform_metaso" }.map(\.isVisible), [false])
        store.deletePlatform(id: metaso.id)
        store.reloadFromDefaults()
        XCTAssertEqual(store.platforms(for: .china).map(\.id), china.map(\.id))
    }

    func testMetasoUpgradePreservesEquivalentHiddenCustomEntry() throws {
        let store = PlatformDataStore.shared
        var previous = PlatformDataStore.defaultPlatforms().filter { $0.name != "platform_metaso" }
        let custom = SearchPlatform(id: UUID(), name: "My search", iconName: "icon_custom",
            searchURLTemplate: "https://metaso.cn?q=%@", homeURL: "https://metaso.cn/",
            region: .china, isBuiltIn: false, isVisible: false, sortOrder: 99, usageCount: 3, isCustom: true)
        previous.append(custom)
        UserDefaults.standard.set(try JSONEncoder().encode(previous), forKey: "platform_config")
        UserDefaults.standard.set(47, forKey: "platform_config_version")
        store.reloadFromDefaults()
        let entries = store.platforms(for: .china).filter { $0.homePageURL?.host == "metaso.cn" }
        XCTAssertEqual(entries.map(\.id), [custom.id])
        XCTAssertEqual(entries.first?.isVisible, false)
    }

    func testQuarkUpgradePreservesUserOrderAndManualVisibility() throws {
        let defaults = UserDefaults.standard, store = PlatformDataStore.shared
        let data = defaults.data(forKey: "platform_config"), version = defaults.object(forKey: "platform_config_version")
        defer {
            defaults.set(data, forKey: "platform_config"); defaults.set(version, forKey: "platform_config_version"); store.reloadFromDefaults()
        }
        var old = PlatformDataStore.defaultPlatforms().filter { $0.name != "platform_quark" }
        let chinaIDs = old.filter { $0.region == .china }.reversed().map(\.id)
        for (order, id) in chinaIDs.enumerated() {
            let index = try XCTUnwrap(old.firstIndex { $0.id == id })
            old[index].sortOrder = order
            if old[index].name == "platform_bilibili" { old[index].isVisible = false }
        }
        defaults.set(try JSONEncoder().encode(old), forKey: "platform_config")
        defaults.set(43, forKey: "platform_config_version"); store.reloadFromDefaults()
        let china = store.platforms(for: .china)
        let baidu = try XCTUnwrap(china.firstIndex { $0.name == "platform_baidu" })
        let quark = china[baidu + 1]
        XCTAssertEqual(quark.name, "platform_quark")
        XCTAssertEqual(china.filter { $0.id != quark.id }.map(\.id), chinaIDs)
        for platform in old {
            XCTAssertEqual(store.platforms.first { $0.id == platform.id }?.isVisible, platform.isVisible)
        }
        store.toggleVisibility(for: quark.id); store.reloadFromDefaults()
        XCTAssertEqual(store.platforms.filter { $0.name == "platform_quark" }.count, 1)
        XCTAssertFalse(try XCTUnwrap(store.platforms.first { $0.id == quark.id }).isVisible)
    }

    func testQuarkUpgradeKeepsAnEntirelyDisabledChinaGroupDisabled() throws {
        let defaults = UserDefaults.standard, store = PlatformDataStore.shared
        let data = defaults.data(forKey: "platform_config"), version = defaults.object(forKey: "platform_config_version")
        defer {
            defaults.set(data, forKey: "platform_config"); defaults.set(version, forKey: "platform_config_version"); store.reloadFromDefaults()
        }
        let old = PlatformDataStore.defaultPlatforms().filter { $0.name != "platform_quark" }.map { platform in
            var platform = platform
            if platform.region == .china { platform.isVisible = false }
            return platform
        }
        defaults.set(try JSONEncoder().encode(old), forKey: "platform_config")
        defaults.set(43, forKey: "platform_config_version"); store.reloadFromDefaults()
        XCTAssertNotNil(store.platforms.first { $0.name == "platform_quark" })
        XCTAssertTrue(store.visiblePlatforms(for: .china).isEmpty)
    }

    func testBingIsAvailableInChinaAndInternationalGroups() throws {
        let platforms = PlatformDataStore.shared.allPlatforms()
            .filter { $0.isBuiltIn && $0.name == "platform_bing" }

        XCTAssertEqual(Set(platforms.map(\.region)), Set([.china, .international]))
        XCTAssertTrue(platforms.allSatisfy(\.isVisible))
        XCTAssertEqual(Set(platforms.map(\.id)).count, 2)
        for platform in platforms {
            let url = try XCTUnwrap(platform.searchURL(for: "中国 搜索"))
            XCTAssertEqual(url.host, "www.bing.com")
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value, "中国 搜索")
        }
    }

    func testEveryBuiltInPlatformProducesARealSecureSearchURL() throws {
        let query = "Soulo browser test"
        let encodedQuery = "Soulo%20browser%20test"
        let platforms = PlatformDataStore.shared.allPlatforms().filter(\.isBuiltIn)

        XCTAssertGreaterThanOrEqual(platforms.count, 49)
        XCTAssertFalse(platforms.contains { $0.name == "platform_phind" })
        for platform in platforms {
            let url = try XCTUnwrap(
                platform.searchURL(for: query),
                "Invalid search URL for \(platform.name)"
            )
            XCTAssertEqual(url.scheme, "https", "Insecure search URL for \(platform.name)")
            XCTAssertNotNil(url.host, "Missing search host for \(platform.name)")
            XCTAssertFalse(url.absoluteString.contains("%@"), "Unexpanded query for \(platform.name)")
            switch platform.interactionType {
            case .urlSearch:
                XCTAssertTrue(
                    url.absoluteString.contains(encodedQuery),
                    "Search query was not encoded into \(platform.name)"
                )
            case .aiChat:
                XCTAssertTrue(platform.requiresLogin)
                XCTAssertEqual(url, platform.homePageURL)
            }

            let homeURL = try XCTUnwrap(
                platform.homePageURL,
                "Invalid home URL for \(platform.name)"
            )
            XCTAssertEqual(homeURL.scheme, "https", "Insecure home URL for \(platform.name)")
            XCTAssertNotNil(homeURL.host, "Missing home host for \(platform.name)")
        }
    }

    func testKoreanSearchPlatformsUseRealQueryURLs() throws {
        let koreanPlatforms = PlatformDataStore.shared.platforms(for: .korea)

        XCTAssertEqual(
            Set(koreanPlatforms.map(\.name)),
            Set([
                "platform_naver",
                "platform_daum",
                "platform_google_kr",
                "platform_youtube_kr"
            ])
        )
        XCTAssertTrue(koreanPlatforms.allSatisfy { $0.isBuiltIn && $0.isVisible })
        for platform in koreanPlatforms {
            let url = try XCTUnwrap(platform.searchURL(for: "서울 카페"))
            XCTAssertEqual(url.scheme, "https")
            XCTAssertFalse(url.absoluteString.contains("%@"))
            XCTAssertTrue(url.absoluteString.contains("%EC%84%9C%EC%9A%B8"))
        }
    }

    func testXiaohongshuIsAvailableAsBuiltInChinaPlatform() throws {
        let platform = try XCTUnwrap(
            PlatformDataStore.shared.allPlatforms().first { $0.name == "platform_xiaohongshu" }
        )

        XCTAssertEqual(platform.region, .china)
        XCTAssertEqual(platform.iconName, "icon_xiaohongshu")
        XCTAssertTrue(platform.isBuiltIn)
        XCTAssertTrue(platform.isVisible)
        XCTAssertTrue(platform.requiresLogin)
        XCTAssertTrue(platform.requiresDesktopMode)

        let url = try XCTUnwrap(platform.searchURL(for: "上海 咖啡"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(url.host, "www.xiaohongshu.com")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "keyword" })?.value, "上海 咖啡")
    }

    func testZhihuUsesOfficialContentSearchAndRequiresLogin() throws {
        let platform = try XCTUnwrap(
            PlatformDataStore.shared.allPlatforms().first { $0.name == "platform_zhihu" }
        )

        XCTAssertTrue(platform.isBuiltIn)
        XCTAssertTrue(platform.requiresLogin)

        let url = try XCTUnwrap(platform.searchURL(for: "搜索"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(url.host, "www.zhihu.com")
        XCTAssertEqual(url.path, "/search")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "type" })?.value, "content")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "q" })?.value, "搜索")
    }

    func testZLibraryUsesInternationalBookSearch() throws {
        let platform = try XCTUnwrap(
            PlatformDataStore.shared.allPlatforms().first { $0.name == "platform_zlibrary" }
        )

        XCTAssertTrue(platform.isBuiltIn)
        XCTAssertTrue(platform.isVisible)
        XCTAssertEqual(platform.region, .international)

        let url = try XCTUnwrap(platform.searchURL(for: "Swift 编程"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(url.host, "z-library.sk")
        XCTAssertEqual(url.path, "/s/book")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "keyword" })?.value, "Swift 编程")
    }

    func testOnlyXiaohongshuRequiresDesktopMode() throws {
        let store = PlatformDataStore.shared
        let xiaohongshu = try XCTUnwrap(store.allPlatforms().first { $0.name == "platform_xiaohongshu" })

        XCTAssertTrue(xiaohongshu.requiresDesktopMode)
        XCTAssertEqual(
            store.allPlatforms().filter(\.requiresDesktopMode).map(\.name),
            ["platform_xiaohongshu"]
        )
    }

    func testManualRegionOrderIsAppliedAtomicallyAndRemainsCanonical() throws {
        let store = PlatformDataStore.shared
        let originalPlatforms = store.platforms
        defer {
            store.platforms = originalPlatforms
            store.savePlatforms()
        }

        let before = store.platforms(for: .china)
        XCTAssertGreaterThan(before.count, 2)

        store.movePlatform(
            from: IndexSet(integer: 0),
            to: before.count,
            within: .china
        )

        let after = store.platforms(for: .china)
        XCTAssertEqual(after.map(\.id), Array(before.dropFirst()).map(\.id) + [try XCTUnwrap(before.first).id])
        XCTAssertEqual(after.map(\.sortOrder), Array(after.indices))
    }

    func testHomeSearchRefreshesStaleSelectionAfterManualReordering() throws {
        let store = PlatformDataStore.shared
        let originalPlatforms = store.platforms
        defer {
            store.platforms = originalPlatforms
            store.savePlatforms()
        }

        let before = store.visiblePlatforms(for: .china)
        XCTAssertGreaterThan(before.count, 1)

        let viewModel = SearchViewModel()
        viewModel.selectRegion(.china)
        XCTAssertEqual(viewModel.selectedPlatform?.id, before[0].id)

        store.movePlatform(
            from: IndexSet(integer: 1),
            to: 0,
            within: .china
        )
        let reorderedFirst = try XCTUnwrap(store.visiblePlatforms(for: .china).first)
        XCTAssertNotEqual(viewModel.selectedPlatform?.id, reorderedFirst.id)

        viewModel.prepareForHomeSearch(preferredRegion: .china, customGroup: nil)

        XCTAssertEqual(viewModel.selectedPlatform?.id, reorderedFirst.id)
    }

    func testCustomGroupOrderSurvivesSelectionAndDragReordering() throws {
        let store = PlatformDataStore.shared
        let originalGroups = store.customGroups
        defer {
            store.customGroups = originalGroups
            store.saveGroups()
        }

        let platforms = Array(store.allPlatforms().prefix(3))
        XCTAssertEqual(platforms.count, 3)
        let group = CustomGroup(name: "Ordering Test")
        store.customGroups.append(group)
        store.setPlatforms(platforms.map(\.id), inGroup: group.id)
        store.movePlatform(from: IndexSet(integer: 0), to: 3, withinGroup: group.id)

        XCTAssertEqual(
            store.platformsForGroup(try XCTUnwrap(store.customGroups.first { $0.id == group.id })).map(\.id),
            [platforms[1].id, platforms[2].id, platforms[0].id]
        )
    }
}
