import SwiftUI
import WebKit
import XCTest
@testable import Soulo

@MainActor
final class BrowserWebViewPoolTests: XCTestCase {
    func testFirstSubmissionAdvancesOnlyPendingWarmupInMatchingMode() throws {
        let pool = BrowserWebViewPool(warmupDelay: .seconds(60), refillDelay: .seconds(60))
        defer {
            NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
            pool.suspend()
        }
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        pool.activate(isIncognito: true)
        pool.prepareForSubmittedNavigation(isIncognito: false)
        XCTAssertNil(pool.preparedWebView)
        pool.prepareForSubmittedNavigation(isIncognito: true)
        let spare = try XCTUnwrap(pool.preparedWebView)
        XCTAssertNil(spare.url)
        XCTAssertFalse(spare.configuration.websiteDataStore.isPersistent)
        pool.prepareForSubmittedNavigation(isIncognito: true)
        let active = pool.makeWebView(isIncognito: true, for: nil)
        XCTAssertTrue(active === spare)
        pool.prepareForSubmittedNavigation(isIncognito: true)
        XCTAssertNil(pool.preparedWebView)
    }

    func testSubmissionRespectsWarmupSuppression() {
        let pool = BrowserWebViewPool(warmupDelay: .seconds(60), allowsWarmupInMode: { !$0 })
        defer { pool.suspend() }
        pool.activate(isIncognito: true)
        pool.prepareForSubmittedNavigation(isIncognito: true)
        XCTAssertNil(pool.preparedWebView)
        pool.activate(isIncognito: false)
        pool.handleMemoryPressure()
        pool.prepareForSubmittedNavigation(isIncognito: false)
        XCTAssertNil(pool.preparedWebView)
    }

    func testSpeculativeWarmupWaitsForKeyboardDismissal() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .milliseconds(10), refillDelay: .seconds(60))
        defer {
            NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
            pool.suspend()
        }
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        pool.activate(isIncognito: false)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertNil(pool.preparedWebView, "Creating an unused WebView must not compete with keyboard input")
        NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        try await waitUntil { pool.isPreparedWebViewReady }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for WebView lifecycle")
        throw CancellationError()
    }

    func testBlockImagesStopsRequestsBeforeFirstLoadAndRestoresOnReload() async throws {
        let defaults = UserDefaults.standard
        let key = BrowserImagePolicy.preferenceKey
        let saved = defaults.object(forKey: key)
        let oldAds = defaults.object(forKey: "ad_block_enabled")
        defaults.set(true, forKey: key)
        defaults.set(false, forKey: "ad_block_enabled")
        defer {
            defaults.set(saved, forKey: key)
            defaults.set(oldAds, forKey: "ad_block_enabled")
        }

        let html = """
        <!doctype html><html><head>
        <link rel="preload" as="image" href="/img/preload">
        <link rel="stylesheet" href="/style.css">
        </head><body>
        <img src="/img/opaque"><img loading="lazy" src="/img/lazy" width="24" height="24">
        <picture><source srcset="/img/srcset"><img src="/img/fallback"></picture>
        <video poster="/img/poster" preload="none"></video>
        <iframe src="/child"></iframe><iframe src="/img/frame.png"></iframe>
        <svg width="32" height="32"><use href="/img/icons.svg#mark"></use></svg>
        <script>
          const image = new Image(); image.src = '/img/script'; document.body.appendChild(image);
          fetch('/img/test.JPEG?scale=2').catch(() => {});
          fetch('/data?file=cover.png');
        </script>
        </body></html>
        """
        let imagePaths = ["/img/preload", "/img/opaque", "/img/lazy", "/img/srcset", "/img/poster",
                          "/img/child", "/img/background", "/img/script", "/img/test.JPEG", "/img/frame.png", "/img/icons.svg"]
        var files = Dictionary(uniqueKeysWithValues: imagePaths.map { ($0, Data([1])) })
        files["/index"] = Data(html.utf8)
        files["/style.css"] = Data("body { background-image: url('/img/background') }".utf8)
        files["/child"] = Data("<img src='/img/child'>".utf8)
        files["/data"] = Data("ok".utf8)
        files["/img/icons.svg"] = Data(#"<svg xmlns="http://www.w3.org/2000/svg"><circle id="mark" r="3"/></svg>"#.utf8)
        let server = try DownloadPlaybackHTTPFixture(files: files, responseHeaders: [
            "/style.css": ["Content-Type": "text/css"], "/img/icons.svg": ["Content-Type": "image/svg+xml"],
            "/img/frame.png": ["Content-Type": "image/png"]
        ])
        let url = try await server.start().appendingPathComponent("index")
        defer { server.stop() }
        let model = WebViewModel()
        let (view, coordinator) = WebViewRepresentable(viewModel: model).makeCompatibilityAuditWebView()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        view.frame = host.view.bounds
        host.view.addSubview(view)
        defer {
            view.stopLoading()
            model.webView = nil
            window.isHidden = true
            withExtendedLifetime(coordinator) {}
        }
        func requests() -> Set<String> { Set(server.receivedRequests.map(\.path)) }
        view.load(URLRequest(url: url))
        try await waitUntil { !view.isLoading && requests().isSuperset(of: ["/index", "/child", "/style.css", "/data"]) }
        _ = try await view.evaluateJavaScript("const late = new Image(); late.src='/img/late'; document.body.appendChild(late); void 0")
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(requests().filter { $0.hasPrefix("/img/") }, [])

        defaults.set(false, forKey: key)
        view.reload()
        try await waitUntil { !view.isLoading && server.receivedRequests.filter { $0.path == "/index" }.count == 2 }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(Set(imagePaths).subtracting(requests()), [], "All image sources must really load in the control run")

        // A live tab should also pick up a change without reloading a form.
        defaults.set(true, forKey: key)
        try await Task.sleep(for: .milliseconds(100))
        _ = try await view.evaluateJavaScript("document.querySelector('img').src='/img/after-toggle'; void 0")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(requests().contains("/img/after-toggle"))
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/index" }.count, 2)
    }

    func testBlockImagesAlsoFiltersLinkPreviewsAndKeepsIndependentRules() async throws {
        let defaults = UserDefaults.standard
        let key = BrowserImagePolicy.preferenceKey
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        defaults.set(true, forKey: key)
        let html = "<body><img src='/picture'><script src='/vendor.js'></script><p>Preview</p></body>"
        let server = try DownloadPlaybackHTTPFixture(files: ["/preview": Data(html.utf8), "/picture": Data([1]),
                                                              "/vendor.js": Data("void 0".utf8)])
        let url = try await server.start().appendingPathComponent("preview")
        defer { server.stop() }
        let source = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        let preview = WebContextLinkPreview(url: url, source: source)
        let page = try XCTUnwrap(preview.view.subviews.compactMap { $0 as? WKWebView }.first)
        defer { page.stopLoading(); withExtendedLifetime(preview) {} }
        try await waitUntil { page.url == url && !page.isLoading }
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/picture" }.count, 0)
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/vendor.js" }.count, 1)

        let other = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "Test.BlockVendor",
            encodedContentRuleList: #"[{"trigger":{"url-filter":"vendor","resource-type":["script"]},"action":{"type":"block"}}]"#)
        let independent = try XCTUnwrap(other)
        page.configuration.userContentController.add(independent)
        defer { WKContentRuleListStore.default().removeContentRuleList(forIdentifier: independent.identifier) { _ in } }
        defaults.set(false, forKey: key)
        page.reload()
        try await waitUntil { !page.isLoading && server.receivedRequests.contains { $0.path == "/picture" } }
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/vendor.js" }.count, 1)
    }

    func testBlockImagesDefaultsOffAndSyncsWithBrowsingSettings() throws {
        let suite = "BlockImages." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = BrowserImagePolicy.preferenceKey
        XCTAssertFalse(defaults.bool(forKey: key))
        XCTAssertTrue(CloudSyncService.syncedKeys.contains(key))
        defaults.set(true, forKey: key)
        XCTAssertEqual(CloudSettingsSyncEngine.snapshot(defaults)[key] as? Bool, true)
    }

    func testBrowserRestoresInputOnlyAfterWebContentRecoveryCommits() async throws {
        let page = "/recovery.html"
        let fixture = try DownloadPlaybackHTTPFixture(
            files: [page: Data("<title>Recovery page</title><p>Ready</p>".utf8)],
            holdAfterRequestCount: [page: 2]
        )
        let url = try await fixture.start().appendingPathComponent("recovery.html")
        defer { fixture.stop() }
        let model = WebViewModel()
        let (webView, coordinator) = WebViewRepresentable(viewModel: model).makeCompatibilityAuditWebView()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        webView.frame = host.view.bounds
        host.view.addSubview(webView)
        defer {
            model.webView = nil
            window.isHidden = true
        }
        XCTAssertFalse(webView.isUserInteractionEnabled, "An empty browser must not receive taps")
        model.loadURL(url)
        try await waitUntil { webView.isUserInteractionEnabled && model.hasVisibleContent }

        coordinator.webViewWebContentProcessDidTerminate(webView)
        try await waitUntil { fixture.receivedRequests.filter { $0.path == page }.count >= 2 }
        XCTAssertFalse(webView.isUserInteractionEnabled, "The old surface must not receive taps during recovery")
        XCTAssertFalse(model.hasPresentedContent)

        fixture.releaseDownloads()
        try await waitUntil { webView.isUserInteractionEnabled && model.hasVisibleContent }
        XCTAssertNil(model.errorMessage)
        model.webView = nil
        XCTAssertFalse(webView.isUserInteractionEnabled, "A retired runtime must not receive late taps")
    }

    func testWarmupHasNoNavigationScriptsOrHistoryAndIsClaimedOnlyOnce() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .zero, refillDelay: .seconds(60))
        defer { pool.suspend() }
        pool.activate(isIncognito: false)
        try await waitUntil { pool.isPreparedWebViewReady }
        let spare = try XCTUnwrap(pool.preparedWebView)
        XCTAssertNil(spare.url)
        XCTAssertNil(spare.backForwardList.currentItem)
        XCTAssertTrue(spare.configuration.userContentController.userScripts.isEmpty)
        XCTAssertTrue(spare.configuration.websiteDataStore.isPersistent)
        pool.activate(isIncognito: false)
        XCTAssertTrue(pool.preparedWebView === spare)
        let script = WKUserScript(source: "window.pageConfiguredAtStart = true", injectionTime: .atDocumentStart, forMainFrameOnly: true)
        let first = pool.makeWebView(isIncognito: false, for: URL(string: "https://example.com")) { $0.addUserScript(script) }
        let second = pool.makeWebView(isIncognito: false, for: nil) { $0.addUserScript(script) }
        XCTAssertTrue(first === spare)
        XCTAssertFalse(second === spare)
        XCTAssertNil(first.navigationDelegate)
        XCTAssertNil(pool.preparedWebView)
        XCTAssertTrue(first.configuration.allowsInlineMediaPlayback)
        XCTAssertTrue(first.configuration.preferences.isElementFullscreenEnabled)
        for webView in [first, second] {
            XCTAssertEqual(webView.configuration.userContentController.userScripts.map(\.source), [script.source])
            webView.loadHTMLString("<title>Prepared page</title>", baseURL: nil)
            try await waitUntil { webView.title == "Prepared page" && !webView.isLoading }
            let prepared = try await webView.evaluateJavaScript("window.pageConfiguredAtStart") as? Bool
            XCTAssertEqual(prepared, true)
        }
        if #available(iOS 18.4, *) {
            XCTAssertTrue(first.configuration.webExtensionController === NativeWebExtensionRuntime.shared.controller)
        }
    }

    func testRefillWaitsForQuietPeriodAcrossRapidPageChanges() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .zero, refillDelay: .milliseconds(600))
        defer { pool.suspend() }
        pool.activate(isIncognito: true)
        try await waitUntil { pool.isPreparedWebViewReady }
        let active = pool.makeWebView(isIncognito: true, for: nil)
        for index in 1...5 {
            _ = active.loadHTMLString("<title>Page \(index)</title>", baseURL: nil)
            try await waitUntil { active.title == "Page \(index)" && !active.isLoading }
            try await Task.sleep(for: .milliseconds(175))
            XCTAssertNil(pool.preparedWebView, "A brief gap between pages should not start another WebContent process")
        }
        try await waitUntil { pool.isPreparedWebViewReady }
        XCTAssertEqual(active.title, "Page 5")
        XCTAssertFalse(pool.preparedWebView === active)
    }

    func testPrivacyChangeDiscardsSpareAndPrivateTabsKeepSeparateStores() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .zero, refillDelay: .seconds(60))
        defer { pool.suspend() }
        pool.activate(isIncognito: false)
        try await waitUntil { pool.isPreparedWebViewReady }
        weak var normalSpare = pool.preparedWebView
        let normalContentController = try XCTUnwrap(normalSpare?.configuration.userContentController)
        // Acquisition also checks mode, before SwiftUI's onChange can run.
        let privateWeb = pool.makeWebView(isIncognito: true, for: nil)
        XCTAssertFalse(privateWeb.configuration.websiteDataStore.isPersistent)
        XCTAssertNil(pool.preparedWebView)
        try await waitUntil { normalSpare == nil }
        let anotherPrivateWeb = pool.makeWebView(isIncognito: true, for: nil)
        XCTAssertFalse(privateWeb.configuration.websiteDataStore === anotherPrivateWeb.configuration.websiteDataStore)
        if #available(iOS 18.4, *) {
            XCTAssertTrue(privateWeb.configuration.webExtensionController === NativeWebExtensionRuntime.shared.controller)
            XCTAssertFalse(privateWeb.configuration.userContentController === normalContentController)
        }
        pool.suspend()
        pool.activate(isIncognito: true)
        try await waitUntil { pool.isPreparedWebViewReady }
        let privateSpare = try XCTUnwrap(pool.preparedWebView)
        XCTAssertFalse(privateSpare.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(pool.makeWebView(isIncognito: true, for: nil) === privateSpare)
        pool.activate(isIncognito: false)
        let normalWeb = pool.makeWebView(isIncognito: false, for: nil)
        XCTAssertFalse(normalWeb === privateSpare)
        XCTAssertTrue(normalWeb.configuration.websiteDataStore.isPersistent)
    }

    func testExtensionOriginBypassesSpare() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .zero, refillDelay: .seconds(60))
        defer { pool.suspend() }
        pool.activate(isIncognito: false)
        try await waitUntil { pool.isPreparedWebViewReady }
        let spare = try XCTUnwrap(pool.preparedWebView)
        let extensionWeb = pool.makeWebView(isIncognito: false, for: URL(string: "webkit-extension://test/options.html"))
        XCTAssertFalse(extensionWeb === spare)
        XCTAssertTrue(pool.preparedWebView === spare)
        XCTAssertTrue(pool.makeWebView(isIncognito: false, for: URL(string: "https://example.com")) === spare)
    }

    func testInstalledExtensionPageLoadsWithItsOwningConfiguration() async throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Requires native extensions") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"manifest_version":3,"name":"Warmup configuration fixture","version":"1.0"}"#.utf8)
            .write(to: directory.appendingPathComponent("manifest.json"))
        try Data("<title>Extension configuration</title><p>Ready</p>".utf8)
            .write(to: directory.appendingPathComponent("options.html"))
        let webExtension = try await WKWebExtension(resourceBaseURL: directory)
        let context = WKWebExtensionContext(for: webExtension)
        let controller = NativeWebExtensionRuntime.shared.controller
        try controller.load(context)
        defer { try? controller.unload(context) }
        let pool = BrowserWebViewPool(warmupDelay: .zero, refillDelay: .seconds(60))
        defer { pool.suspend() }
        pool.activate(isIncognito: false)
        try await waitUntil { pool.isPreparedWebViewReady }
        let spare = try XCTUnwrap(pool.preparedWebView)
        let url = context.baseURL.appendingPathComponent("options.html")
        let web = pool.makeWebView(isIncognito: false, for: url)
        XCTAssertFalse(web === spare)
        web.load(URLRequest(url: url))
        try await waitUntil { web.title == "Extension configuration" && !web.isLoading }
        XCTAssertEqual(web.url, url)
        XCTAssertTrue(pool.preparedWebView === spare)
    }

    func testMemoryWarningReleasesOnlySpareAndSuppressesRefillUntilForeground() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .zero, refillDelay: .zero)
        defer { pool.suspend() }
        pool.activate(isIncognito: false)
        try await waitUntil { pool.isPreparedWebViewReady }
        let claimed = pool.makeWebView(isIncognito: false, for: nil)
        _ = try await claimed.evaluateJavaScript("window.tabState = 42")
        try await waitUntil { pool.isPreparedWebViewReady }
        weak var spare = pool.preparedWebView
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertNil(pool.preparedWebView)
        try await waitUntil { spare == nil }
        pool.activate(isIncognito: false)
        _ = pool.makeWebView(isIncognito: false, for: nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(pool.preparedWebView)
        let state = try await claimed.evaluateJavaScript("window.tabState") as? Int
        XCTAssertEqual(state, 42)
        pool.suspend()
        pool.activate(isIncognito: false)
        try await waitUntil { pool.isPreparedWebViewReady }
    }

    func testBackgroundCancelsPendingWarmupAndReleasesReadySpare() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .milliseconds(50))
        defer { pool.suspend() }
        pool.activate(isIncognito: false)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(pool.preparedWebView)
        pool.activate(isIncognito: false)
        try await waitUntil { pool.isPreparedWebViewReady }
        weak var spare = pool.preparedWebView
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertNil(pool.preparedWebView)
        try await waitUntil { spare == nil }
    }

    func testModesWithoutSpeculativeWarmupStillCreateBrowserViews() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .zero, refillDelay: .zero, allowsWarmupInMode: { $0 })
        defer { pool.suspend() }
        pool.activate(isIncognito: true)
        try await waitUntil { pool.isPreparedWebViewReady }

        pool.activate(isIncognito: false)
        XCTAssertNil(pool.preparedWebView)
        let claimed = pool.makeWebView(isIncognito: false, for: nil)
        _ = try await claimed.evaluateJavaScript("void 0")
        XCTAssertNil(pool.preparedWebView)
        pool.activate(isIncognito: true)
        try await waitUntil { pool.isPreparedWebViewReady }
    }

    func testTerminatedSpareIsDiscardedWithoutTouchingClaimedView() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .zero, refillDelay: .zero)
        defer { pool.suspend() }
        pool.activate(isIncognito: false)
        try await waitUntil { pool.isPreparedWebViewReady }
        let first = pool.makeWebView(isIncognito: false, for: nil)
        try await waitUntil { pool.isPreparedWebViewReady }
        let spare = try XCTUnwrap(pool.preparedWebView)
        pool.webViewWebContentProcessDidTerminate(first)
        XCTAssertTrue(pool.preparedWebView === spare)
        pool.webViewWebContentProcessDidTerminate(spare)
        XCTAssertNil(pool.preparedWebView)
        let fallback = pool.makeWebView(isIncognito: false, for: nil)
        XCTAssertFalse(fallback === spare)
    }

    func testClaimDuringWarmupDoesNotLetCompletionReclaimTab() async throws {
        let pool = BrowserWebViewPool(warmupDelay: .zero, refillDelay: .seconds(60))
        defer { pool.suspend() }
        pool.activate(isIncognito: true)
        try await waitUntil { pool.preparedWebView != nil }
        let spare = try XCTUnwrap(pool.preparedWebView)
        let claimed = pool.makeWebView(isIncognito: true, for: nil)
        XCTAssertTrue(claimed === spare)
        _ = try await claimed.evaluateJavaScript("42")
        XCTAssertNil(pool.preparedWebView)
        XCTAssertFalse(pool.isPreparedWebViewReady)
        XCTAssertNil(claimed.navigationDelegate)
    }

    func testFirstSearchUsesWarmViewAndInstallsCurrentRuntimeBeforeNavigation() async throws {
        try XCTSkipUnless(BrowserWebViewPool.supportsSpeculativeWarmup(isIncognito: false),
                          "This system uses a fresh WebView for normal tabs")
        try await verifyProductionHandoff(isIncognito: false, restoring: false)
    }

    func testIOS18ProductionPoolCreatesNormalWebViewsWithoutPrewarming() async throws {
        guard #available(iOS 18.4, *), ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 18 else {
            throw XCTSkip("Applies to native Web Extensions on iOS 18")
        }
        let pool = BrowserWebViewPool.shared
        pool.suspend()
        defer { pool.suspend() }
        pool.activate(isIncognito: false)
        XCTAssertFalse(BrowserWebViewPool.supportsSpeculativeWarmup(isIncognito: false))
        XCTAssertFalse(BrowserWebViewPool.supportsSpeculativeWarmup(isIncognito: true))
        let browser = pool.makeWebView(isIncognito: false, for: nil)
        XCTAssertNotNil(browser.configuration.webExtensionController)
        XCTAssertNil(pool.preparedWebView)
    }

    func testRestoredPrivateTabUsesWarmViewWithoutBlankBackItem() async throws {
        try XCTSkipUnless(BrowserWebViewPool.supportsSpeculativeWarmup(isIncognito: true),
                          "This system uses a fresh WebView for private tabs")
        try await verifyProductionHandoff(isIncognito: true, restoring: true)
    }

    private func verifyProductionHandoff(isIncognito: Bool, restoring: Bool) async throws {
        let defaults = UserDefaults.standard
        let keys = ["is_incognito", "ad_block_enabled", "privacy_gpc_enabled"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        defaults.set(isIncognito, forKey: "is_incognito")
        defaults.set(false, forKey: "ad_block_enabled")
        defaults.set(false, forKey: "privacy_gpc_enabled")
        let pool = BrowserWebViewPool.shared
        pool.suspend()
        defer { pool.suspend() }
        pool.activate(isIncognito: isIncognito)
        try await waitUntil { pool.isPreparedWebViewReady }
        let spare = try XCTUnwrap(pool.preparedWebView)
        // Settings may change while the spare is idle; install live preferences.
        defaults.set(true, forKey: "privacy_gpc_enabled")
        // A page-world probe verifies scripts added after engine startup still
        // run before inline page code. Production selection scripts deliberately
        // use an isolated world and must not expose their globals to the page.
        spare.configuration.userContentController.addUserScript(WKUserScript(
            source: "window.warmupDocumentStartProbe = true",
            injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        let html = "<title>Warm page</title><p id='content'>First page</p><script>window.firstDocumentRuntime = window.warmupDocumentStartProbe === true;</script>"
        let url = try XCTUnwrap(URL(string: "data:text/html;base64," + Data(html.utf8).base64EncodedString()))
        let model = WebViewModel()
        if restoring { model.loadCachedURL(url) } else { model.loadURL(url) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            model.releaseWebViewRuntime()
            previous?.makeKeyAndVisible()
        }
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        window.makeKeyAndVisible()
        try await waitUntil { model.webView != nil && model.pageTitle == "Warm page" && !model.isLoading }
        let web = try XCTUnwrap(model.webView)
        XCTAssertTrue(web === spare)
        XCTAssertEqual(model.currentURL, url)
        XCTAssertTrue(model.hasInstalledWebViewScripts)
        XCTAssertTrue(model.isStreamingDownloadHandlerInstalled)
        XCTAssertFalse(web.configuration.userContentController.userScripts.isEmpty)
        let runtime = try await web.evaluateJavaScript("window.firstDocumentRuntime") as? Bool
        XCTAssertEqual(runtime, true, "Document-start runtime must precede the pending first request")
        let selectionRuntime = try await web.evaluateCompatibleJavaScript("window.__souloTextSelection === true", in: nil, contentWorld: .defaultClient) as? Bool
        XCTAssertEqual(selectionRuntime, true)
        let pageHasSelectionGlobal = try await web.evaluateJavaScript("window.__souloTextSelection === true") as? Bool
        XCTAssertEqual(pageHasSelectionGlobal, false, "Keep native script globals isolated from page code")
        let gpc = try await web.evaluateJavaScript("navigator.globalPrivacyControl") as? Bool
        XCTAssertEqual(gpc, true, "Use the privacy preference at handoff, not at warmup")
        XCTAssertTrue(web.backForwardList.backList.isEmpty)
        XCTAssertFalse(model.canGoBack)
        XCTAssertNil(model.errorMessage)
        // Remounting an existing tab must preserve its JS state and instance,
        // even after the pool has replenished its spare.
        _ = try await web.evaluateJavaScript("window.retainedTabState = 42")
        window.rootViewController = nil
        try await waitUntil { pool.isPreparedWebViewReady }
        let nextSpare = try XCTUnwrap(pool.preparedWebView)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.webView === web)
        XCTAssertTrue(pool.preparedWebView === nextSpare)
        let retained = try await web.evaluateJavaScript("window.retainedTabState") as? Int
        XCTAssertEqual(retained, 42)
    }
}
