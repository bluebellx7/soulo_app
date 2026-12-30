import XCTest
import SwiftUI
import WebKit
import Network
import Combine
@testable import Soulo

extension XCTestCase {
    /// Local HTTP fixtures share a host with UI tests that save site zoom.
    /// Use an explicit scale when comparing CSS pixels to UIKit points.
    @MainActor func makeWebLayoutModel(for url: URL, zoom: Double = 1) throws -> WebViewModel {
        let suite = "WebLayoutZoom-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let zooms = WebsiteZoomStore(defaults: defaults)
        zooms.set(zoom, for: url)
        return WebViewModel(zoomStore: zooms)
    }
}

/// Real HTTP navigation through the production representable and its delegates.
@MainActor final class WebBrowsingRegressionTests: XCTestCase {
    private final class ContentProcessProbe: NSObject, WKNavigationDelegate {
        var terminated = false
        var failure: Error?

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { terminated = true }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { failure = error }
        }
    }

    func testLiveSoujuLoadsInPlainWebKit() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_CAPTURE_QA"] == "1", "Opt-in live WebKit comparison")
        let page = try XCTUnwrap(URL(string: "https://souju.ai/"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: scene.coordinateSpace.bounds, configuration: configuration)
        webView.customUserAgent = AppConstants.mobileWebViewUserAgent
        let probe = ContentProcessProbe()
        webView.navigationDelegate = probe
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        host.view = webView
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            webView.stopLoading()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        webView.load(URLRequest(url: page))
        try await Task.sleep(for: .seconds(10))
        XCTAssertFalse(probe.terminated, "Unmodified WebKit content process terminated")
        XCTAssertNil(probe.failure)
        let hasContent = try await webView.evaluateJavaScript("!!document.body?.innerText.trim()") as? Bool
        XCTAssertEqual(hasContent, true)
    }

    private final class ZoomChromeState: ObservableObject { @Published var hidden = false }
    private struct ZoomPage: View {
        @ObservedObject var chrome: ZoomChromeState
        let model: WebViewModel
        var topClearance: CGFloat? = nil
        var body: some View {
            WebViewContainer(webViewModel: model, bookmarkViewModel: BookmarkViewModel(),
                isFullscreen: .constant(false), extendsPageUnderBottomSafeArea: topClearance != nil,
                toolbarManuallyHiddenBinding: $chrome.hidden, obscuredTopInset: topClearance ?? 0,
                reservedTopInset: topClearance)
                .environmentObject(SearchViewModel())
        }
    }

    private let cssZoomCoordinateFactor = """
    const rootStyle = getComputedStyle(document.documentElement);
    const rootWidth = document.documentElement.getBoundingClientRect().width;
    const scale = parseFloat(rootStyle.width) / rootWidth * (parseFloat(rootStyle.zoom) || 1);
    """

    func testWebContentRecoveryWithoutAStartedNavigationOffersRetry() async throws {
        final class StalledWebView: WKWebView {
            override func load(_ request: URLRequest) -> WKNavigation? { nil }
        }
        let model = WebViewModel()
        let coordinator = WebViewRepresentable.Coordinator(viewModel: model)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        let web = StalledWebView(frame: window.bounds, configuration: WKWebViewConfiguration())
        window.rootViewController?.view.addSubview(web)
        model.webView = web
        web.navigationDelegate = coordinator
        defer { web.navigationDelegate = nil; model.releaseWebViewRuntime(); window.isHidden = true }
        let url = try XCTUnwrap(URL(string: "https://example.invalid/recovery"))
        model.recordNavigationRequest(url)
        model.markDocumentCommitted()
        model.willNavigateHistory(in: web, isMainFrame: true, frameURL: url)
        coordinator.webViewWebContentProcessDidTerminate(web)
        XCTAssertTrue(model.showsAddressLoadingIndicator)
        for _ in 0..<80 where model.errorMessage == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.errorPageURL, url)
        XCTAssertFalse(model.isLoading)
    }

    func testWebContentTerminationDoesNotRestartAStoppedLoad() async throws {
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/stop"))
        model.recordNavigationRequest(url)
        model.updateLoading(true)
        model.reload() // The toolbar's Stop action while loading.
        XCTAssertTrue(model.mediaSession.navigationWasCancelled)
        let navigation = try XCTUnwrap(web.navigationDelegate)
        navigation.webViewWebContentProcessDidTerminate?(web)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.errorPageURL, url)
        XCTAssertTrue(model.mediaSession.navigationWasCancelled)
    }

    func testWebContentTerminationReloadsOnceAndAllowsAnotherPage() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/first": Data("<title>First page</title><p id='ready'>First</p>".utf8),
            "/second": Data("<title>Second page</title><p id='next'>Second</p>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let first = root.appendingPathComponent("first")
        model.loadURL(first)
        try await wait(model, for: "!!document.getElementById('ready') && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        let initial = server.receivedRequests.filter { $0.path == "/first" }.count
        let navigation = try XCTUnwrap(web.navigationDelegate)
        navigation.webViewWebContentProcessDidTerminate?(web)
        for _ in 0..<150 {
            if server.receivedRequests.filter({ $0.path == "/first" }).count > initial, !model.isLoading { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertGreaterThan(server.receivedRequests.filter { $0.path == "/first" }.count, initial)
        XCTAssertNil(model.errorMessage)
        navigation.webViewWebContentProcessDidTerminate?(web)
        XCTAssertEqual(model.errorPageURL, first)
        XCTAssertNotNil(model.errorMessage)
        model.loadURL(root.appendingPathComponent("second"))
        try await wait(model, for: "!!document.getElementById('next') && document.readyState === 'complete'")
        XCTAssertNil(model.errorMessage)
    }

    func testLiveSitesReserveSpaceForFixedBottomElements() async throws {
        guard #available(iOS 26.0, *), let addresses = ProcessInfo.processInfo.environment["SOULO_TOOLBAR_AUDIT_URLS"] else {
            throw XCTSkip("Opt-in live toolbar audit on iOS 26 or later")
        }
        let urls = try addresses.split(separator: "|").map { try XCTUnwrap(URL(string: String($0))) }
        XCTAssertFalse(urls.isEmpty)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let library = try LibraryStore(inMemory: true)
        let suite = "Soulo.ToolbarAudit." + UUID().uuidString
        let zoomDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { zoomDefaults.removePersistentDomain(forName: suite) }
        let model = WebViewModel(zoomStore: WebsiteZoomStore(defaults: zoomDefaults))
        let chrome = ZoomChromeState(), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            ZoomPage(chrome: chrome, model: model)
                .environment(\.managedObjectContext, library.mainContext)
        })
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }

        let probe = """
            (() => {
                const viewport = window.visualViewport;
                if (!viewport || (document.body?.innerText.trim().length ?? 0) < 25
                    || /just a moment|access denied|verification required|安全验证|访问受限/i.test(document.title)) return null;
                let marker = document.getElementById('soulo-toolbar-audit-marker');
                if (!marker) {
                    marker = document.createElement('button');
                    marker.id = 'soulo-toolbar-audit-marker';
                    marker.setAttribute('aria-label','Toolbar audit');
                    marker.style.cssText = 'position:fixed!important;left:10%;width:80%;bottom:0!important;' +
                        'height:18px!important;opacity:.05!important;z-index:2147483647!important';
                    document.body.append(marker);
                    return null;
                }
                return (marker.getBoundingClientRect().bottom - viewport.offsetTop) * viewport.scale;
            })();
        """
        var renderedCount = 0
        for url in urls {
            let host = URLComponents(url: url, resolvingAgainstBaseURL: true)?.host ?? url.absoluteString
            model.loadURL(url)
            let deadline = ContinuousClock.now + .seconds(18)
            var bottom: Double?
            while model.errorMessage == nil && ContinuousClock.now < deadline {
                if model.hasVisibleContent, let web = model.webView,
                   let result = await toolbarAuditProbe(probe, in: web) {
                    bottom = result
                    break
                }
                try await Task.sleep(for: .milliseconds(250))
            }
            guard let bottom, let web = model.webView else {
                print("TOOLBAR_AUDIT|\(host)|unavailable")
                continue
            }
            renderedCount += 1
            let nativeInset = web.obscuredContentInsets.bottom
            let overlayInset = BrowserChromeLayout.bottomToolbarHeight(isActiveTab: true, isFullscreen: false)
                + BrowserChromeLayout.pageContentClearance
            let available = Double(web.bounds.height - max(nativeInset, overlayInset))
            let delta = bottom * Double(web.pageZoom) - available
            XCTAssertLessThanOrEqual(delta, 2, "Fixed elements at \(host) overlap the browser toolbar")
            web.evaluateJavaScript("document.getElementById('soulo-toolbar-audit-marker')?.remove()", completionHandler: nil)
            print("TOOLBAR_AUDIT|\(host)|\(delta <= 2 ? "pass" : "fail")|\(nativeInset)|\(delta)")
        }
        XCTAssertGreaterThan(renderedCount, 0, "The audit must render at least one requested website")
    }

    private func toolbarAuditProbe(_ script: String, in web: WKWebView) async -> Double? {
        await withCheckedContinuation { continuation in
            var pending: CheckedContinuation<Double?, Never>? = continuation
            func finish(_ result: Double?) {
                let reply = pending
                pending = nil
                reply?.resume(returning: result)
            }
            web.evaluateJavaScript(script) { result, _ in finish(result as? Double) }
            // A hung content process must not keep the rest of the matrix waiting.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { finish(nil) }
        }
    }

    func testLivePageEndAcrossBrowsingDisplaySettings() async throws {
        guard #available(iOS 17.0, *), let addresses = ProcessInfo.processInfo.environment["SOULO_PAGE_END_AUDIT_URLS"] else {
            throw XCTSkip("Opt-in live page end audit on iOS 17 or later")
        }
        // xcodebuild collapses consecutive slashes in xctestrun environment
        // values. Pass HTTPS host/path pairs and construct their URLs here.
        let urls = try addresses.split(separator: "|").map { try XCTUnwrap(URL(string: "https://\($0)")) }
        let defaults = UserDefaults.standard
        let backgroundKey = AppConstants.StorageKeys.extendPageBackground
        let saved = defaults.object(forKey: backgroundKey)
        defer { defaults.set(saved, forKey: backgroundKey) }
        let store = WKWebsiteDataStore.default()
        let proxies = store.proxyConfigurations
        store.proxyConfigurations = []
        defer { store.proxyConfigurations = proxies }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let library = try LibraryStore(inMemory: true)
        let suite = "Soulo.PageEndAudit." + UUID().uuidString
        let zoomDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { zoomDefaults.removePersistentDomain(forName: suite) }

        for extend in [false, true] {
            defaults.set(extend, forKey: backgroundKey)
            let model = WebViewModel(zoomStore: WebsiteZoomStore(defaults: zoomDefaults))
            let chrome = ZoomChromeState(), window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                ZoomPage(chrome: chrome, model: model)
                    .environment(\.managedObjectContext, library.mainContext)
            })
            window.makeKeyAndVisible()
            defer { close(model, window, previous) }
            var renderedCount = 0

            for url in urls {
                let host = try XCTUnwrap(url.host)
                let domain = host.hasPrefix("www.") || host.hasPrefix("m.")
                    ? String(host.split(separator: ".", maxSplits: 1)[1]) : host
                let label = "\(host)\(url.path)|background=\(extend)"
                model.loadURL(url)
                let deadline = ContinuousClock.now + .seconds(12)
                var rendered = false
                while model.errorMessage == nil && ContinuousClock.now < deadline {
                    let probe = """
                    document.readyState === 'loading'
                    || /just a moment|access denied|verification required|安全验证|访问受限/i.test(document.title)
                        ? 0 : document.body?.innerText.trim().length ?? 0
                    """
                    if model.hasVisibleContent, let web = model.webView,
                       let loadedHost = web.url?.host, loadedHost == domain || loadedHost.hasSuffix("." + domain),
                       let length = await toolbarAuditProbe(probe, in: web), length >= 25 {
                        rendered = true
                        break
                    }
                    try await Task.sleep(for: .milliseconds(150))
                }
                guard rendered, let web = model.webView else {
                    print("PAGE_END_AUDIT|unavailable|\(label)")
                    continue
                }
                renderedCount += 1
                let scroll = web.scrollView
                // The first interactive document can still be restoring its scroll
                // position. Let WebKit finish that load before probing the end.
                let loadDeadline = ContinuousClock.now + .seconds(3)
                while web.isLoading && ContinuousClock.now < loadDeadline {
                    try await Task.sleep(for: .milliseconds(100))
                }
                try await Task.sleep(for: .milliseconds(200))
                let obstruction: CGFloat
                if #available(iOS 26.0, *) { obstruction = web.obscuredContentInsets.bottom }
                else { obstruction = 0 }
                if model.hasBottomVideoControls {
                    XCTAssertEqual(scroll.contentInset.bottom, 0, label)
                    print("PAGE_END_AUDIT|video|\(label)")
                    continue
                }
                let viewportHeight = scroll.bounds.height - obstruction
                for _ in 0..<3 where web.isLoading && scroll.contentSize.height <= viewportHeight + 1 {
                    try await Task.sleep(for: .milliseconds(250))
                }
                if scroll.contentSize.height <= viewportHeight + 1 {
                    XCTAssertEqual(scroll.contentInset.bottom, 0, label)
                    print("PAGE_END_AUDIT|short|\(label)")
                    continue
                }
                if UIDevice.current.userInterfaceIdiom == .phone {
                    XCTAssertEqual(scroll.contentInset.bottom, obstruction, accuracy: 1, label)
                }
                var settled = false
                for _ in 0..<4 {
                    let size = scroll.contentSize
                    let end = size.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                    scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
                    try await Task.sleep(for: .milliseconds(250))
                    if abs(scroll.contentSize.height - size.height) < 1 {
                        XCTAssertEqual(scroll.contentOffset.y, end, accuracy: 4, label)
                        if model.pinnedFooter != nil {
                            XCTAssertNil(model.pageEndBackdropColor, label)
                            settled = true
                            break
                        }
                        guard let color = model.pageEndBackdropColor else {
                            XCTFail("Missing page end color: \(label)")
                            break
                        }
                        scroll.setContentOffset(CGPoint(x: 0, y: end - 24), animated: false)
                        try await Task.sleep(for: .milliseconds(80))
                        if abs(scroll.contentSize.height - size.height) < 1 {
                            XCTAssertEqual(model.pageEndBackdropColor, color, label)
                        }
                        settled = true
                        break
                    }
                }
                scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
                try await Task.sleep(for: .milliseconds(150))
                let distanceFromEnd = scroll.contentSize.height - scroll.contentOffset.y - scroll.bounds.height
                if distanceFromEnd > 96 {
                    XCTAssertNil(model.pageEndBackdropColor, "\(label)|distanceFromEnd=\(distanceFromEnd)")
                }
                if !extend { XCTAssertNil(model.pageEdgePalette, label) }
                print("PAGE_END_AUDIT|\(settled ? "pass" : "moving-end")|\(label)")
            }
            XCTAssertGreaterThan(renderedCount, 0, "No pages loaded for background=\(extend)")
        }
    }

    func testLiveNestedPlayerResolvesItsActualMediaSource() async throws {
        guard let raw = ProcessInfo.processInfo.environment["SOULO_LIVE_PLAYER_QA_URL"], let page = URL(string: raw) else { throw XCTSkip("Opt-in page handoff audit") }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { close(model, window, previous); MediaSession.shared.stop() }
        model.loadURL(page)
        var resolved: WebMediaResource?
        for attempt in 0..<240 {
            if let web = model.webView {
                for frame in model.mediaFrameInfos {
                    guard let tokens = try? await web.evaluateCompatibleJavaScript("Array.from(document.querySelectorAll('video')).map(v=>v.getAttribute('data-soulo-media-id')).filter(Boolean)", in: frame, contentWorld: .page) as? [String] else { continue }
                    for token in tokens {
                        if let resource = await WebResourceInspectionService.currentVideoResource(webView: web, frame: frame, token: token), resource.delivery == .hls {
                            resolved = resource; break
                        }
                    }
                    if resolved != nil { break }
                }
            }
            if resolved != nil { break }
            if attempt % 60 == 0 { print("LIVE_PLAYER_WAIT|frames=\(model.mediaFrameInfos.count)|url=\(model.webView?.url?.host ?? "")|error=\(model.errorMessage ?? "")") }
            try await Task.sleep(for: .milliseconds(100))
        }
        let resource = try XCTUnwrap(resolved, "The live iframe must expose a media URL, rather than its player HTML")
        print("LIVE_PLAYER_SOURCE|url=\(resource.url.absoluteString)|frame=\(resource.sourcePageURL?.host ?? "")")
        XCTAssertFalse(["html", "htm"].contains(resource.url.pathExtension.lowercased()))
        XCTAssertEqual(resource.url.host, "xgct-video.bzcdn.net")
    }

    func testLiveNovelZoomFeedback() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_NOVEL_ZOOM_QA"] == "1" else {
            throw XCTSkip("Opt-in live website audit")
        }
        let filtersOff = ProcessInfo.processInfo.environment["SOULO_LIVE_NOVEL_FILTERS_OFF"] == "1"
        let savedAd = UserDefaults.standard.object(forKey: "ad_block_enabled")
        let privacy = PrivacyProtectionService.shared
        let wasDisabled = privacy.isProtectionDisabled(for: "vip261112.com")
        if filtersOff {
            UserDefaults.standard.set(false, forKey: "ad_block_enabled")
            privacy.setProtectionEnabled(false, for: "vip261112.com")
        }
        defer {
            if filtersOff {
                UserDefaults.standard.set(savedAd, forKey: "ad_block_enabled")
                privacy.setProtectionEnabled(!wasDisabled, for: "vip261112.com")
            }
        }
        let model = WebViewModel(), chrome = ZoomChromeState(); chrome.hidden = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        let library = try LibraryStore(inMemory: true)
        window.rootViewController = UIHostingController(rootView: ZoomPage(chrome: chrome, model: model)
            .environment(\.managedObjectContext, library.mainContext))
        window.makeKeyAndVisible(); defer { close(model, window, previous) }
        model.loadURL(URL(string: "https://www.vip261112.com/novel/chapter?id=1229574755309457408")!)
        var ready = false
        for _ in 0..<200 {
            if let web = model.webView,
               (try? await web.evaluateJavaScript("!window._cf_chl_opt && document.body?.innerText.length > 500")) as? Bool == true {
                ready = true; break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let web = try XCTUnwrap(model.webView)
        let userAgent = try? await web.evaluateJavaScript("navigator.userAgent")
        print("NOVEL_COMPARISON|Soulo|filtersOff=\(filtersOff)|title=\(web.title ?? "")|UA=\(String(describing: userAgent))")
        guard ready else { throw XCTSkip("Live novel not accessible: \(web.title ?? model.errorMessage ?? "loading")") }
        for zoom in [1.0, 1.5, 0.8] {
            model.setPageZoom(zoom); try await Task.sleep(for: .milliseconds(400))
            _ = try await web.evaluateJavaScript("window.scrollTo(0,500);null")
            let metrics = try await web.evaluateJavaScript("({h:innerHeight,v:visualViewport.height,s:visualViewport.scale,html:document.documentElement.getBoundingClientRect().height,body:document.body.getBoundingClientRect().height})")
            print("LIVE_NOVEL_ZOOM|\(zoom)|\(web.bounds)|\(metrics)")
            let attachment = XCTAttachment(image: try await web.takeSnapshot(configuration: nil))
            attachment.name = "Live novel zoom \(zoom)"; attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    func testLiveNovelWithUnmodifiedWebKit() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_NOVEL_ZOOM_QA"] == "1" else { throw XCTSkip("Opt-in live website audit") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        let controller = UIViewController(), web = WKWebView()
        window.rootViewController = controller; window.makeKeyAndVisible()
        web.frame = controller.view.bounds; web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(web)
        defer { web.stopLoading(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        web.load(URLRequest(url: URL(string: "https://www.vip261112.com/novel/chapter?id=1229574755309457408")!))
        var ready = false
        for _ in 0..<200 {
            if (try? await web.evaluateJavaScript("!window._cf_chl_opt && document.body?.innerText.length > 500")) as? Bool == true {
                ready = true; break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let userAgent = try? await web.evaluateJavaScript("navigator.userAgent")
        print("NOVEL_COMPARISON|UnmodifiedWebKit|title=\(web.title ?? "")|UA=\(String(describing: userAgent))")
        guard ready else { throw XCTSkip("Unmodified WebKit did not reach the novel: \(web.title ?? "loading")") }
        let shot = XCTAttachment(image: try await web.takeSnapshot(configuration: nil))
        shot.name = "Novel in unmodified WebKit"; shot.lifetime = .keepAlways; add(shot)
    }
    func testZoomedFixedReaderFillsTheViewport() async throws {
        let html = """
        <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover">
        <style>#reader{position:fixed;inset:0;background:#f4ecd8}#scroll{position:absolute;inset:0;overflow:auto}p{padding:12px}footer{position:absolute;bottom:0;left:0;right:0;height:8px;background:#08b76a}</style>
        <div id="reader"><div id="scroll">\((0..<100).map { "<p>Chapter line \($0)</p>" }.joined())</div><footer></footer></div>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/reader": Data(html.utf8)])
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("reader"))
        try await wait(model, for: "!!document.getElementById('reader')")
        let web = try XCTUnwrap(model.webView)
        for zoom in [0.9, 0.7, 0.5, 1.2, 2.0, 1.0] {
            model.setPageZoom(zoom)
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(web.pageZoom, 1, "Fixed text readers use reflow zoom instead of scaling a stale viewport")
            let image = try await web.takeSnapshot(configuration: nil)
            let cg = try XCTUnwrap(image.cgImage)
            let sample = try XCTUnwrap(cg.cropping(to: CGRect(x: cg.width / 2, y: cg.height - 3, width: 1, height: 1)))
            var rgba = [UInt8](repeating: 0, count: 4)
            rgba.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertLessThan(rgba[0], 30, "The reader footer must reach the actual bottom pixels at \(zoom)")
            XCTAssertGreaterThan(rgba[1], 150)
            let attachment = XCTAttachment(image: image); attachment.name = "Fixed reader zoom \(zoom)"
            attachment.lifetime = .keepAlways; add(attachment)
        }
        let restored = try await web.evaluateJavaScript("document.documentElement.style.zoom === '' && typeof window.__souloPageZoomWidthState === 'undefined'")
        XCTAssertEqual(restored as? Bool, true)
    }

    func testPersistedZoomFillsAViewportShellAfterAnAsynchronousReload() async throws {
        let html = """
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>body{margin:0}.route{height:100dvh;min-height:100dvh;overflow:hidden;background:#173d23}
        .scroll{height:100%;overflow:auto}p{padding:12px}</style>
        <script>
        addEventListener('load', () => setTimeout(() => {
          document.body.innerHTML = '<main id="route" class="route"><section class="scroll">'
            + '<p>Viewport content</p>'.repeat(100) + '</section></main>';
        }, 180));
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/shell": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let address = root.appendingPathComponent("shell")
        let suite = "Soulo.ViewportShellTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let zooms = WebsiteZoomStore(defaults: defaults)
        zooms.set(0.7, for: address)
        let model = WebViewModel(zoomStore: zooms), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(address)
        let geometry = """
        (() => {
            const route = document.getElementById('route');
            if (!route || !window.__souloPageZoomWidthState?.reflowZoom) return false;
            const rect = route.getBoundingClientRect();
            \(cssZoomCoordinateFactor)
            return Math.abs(rect.bottom * scale - visualViewport.height) <= 2
                && Math.abs(rect.right * scale - visualViewport.width) <= 2;
        })();
        """
        try await wait(model, for: geometry, zoomElement: "#route")
        let web = try XCTUnwrap(model.webView)
        XCTAssertEqual(web.pageZoom, 1)
        for zoom in [0.3, 0.7, 1.25] {
            model.setPageZoom(zoom)
            _ = try await web.evaluateJavaScript("window.__beforeReload = true")
            model.reload()
            try await wait(model, for: "window.__beforeReload === undefined")
            try await wait(model, for: geometry, zoomElement: "#route")
            XCTAssertEqual(model.pageZoom, zoom)
            XCTAssertEqual(web.pageZoom, 1)
        }
    }

    func testPersistedZoomRefitsWhenTheInitialViewportIsReplaced() async throws {
        let html = """
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        html,body{margin:0}.shell{width:100vw;height:100dvh;overflow:hidden}
        header{height:48px}section{height:calc(100% - 48px);overflow:auto}
        p{margin:0;padding:12px}
        </style>
        <main id="placeholder" class="shell"><p>Loading</p></main>
        <script>
        addEventListener('load', () => {
          const mountAfterZoom = () => {
            if (!window.__souloPageZoomWidthState?.reflowZoom) {
              requestAnimationFrame(mountAfterZoom);
              return;
            }
            const placeholder = document.getElementById('placeholder');
            placeholder.outerHTML = '<main id="route" class="shell"><header>Search</header><section>'
              + '<p>Viewport content</p>'.repeat(100) + '</section></main>';
          };
          requestAnimationFrame(mountAfterZoom);
        });
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/shell": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let address = root.appendingPathComponent("shell")
        let suite = "Soulo.ReplacedViewportTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let zooms = WebsiteZoomStore(defaults: defaults)
        zooms.set(0.7, for: address)
        let model = WebViewModel(zoomStore: zooms), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let geometry = """
        (() => {
            const route = document.getElementById('route');
            if (!route) return false;
            const rect = route.getBoundingClientRect();
            \(cssZoomCoordinateFactor)
            return Math.abs(rect.right * scale - visualViewport.width) <= 2
                && Math.abs(rect.bottom * scale - visualViewport.height) <= 2
                && route.querySelector('section').scrollHeight > route.querySelector('section').clientHeight;
        })()
        """
        model.loadURL(address)
        try await wait(model, for: geometry, zoomElement: "#route")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("window.__beforeReload = true")
        model.reload()
        try await wait(model, for: "window.__beforeReload === undefined && " + geometry, zoomElement: "#route")
        XCTAssertEqual(model.pageZoom, 0.7)
        XCTAssertEqual(web.pageZoom, 1)
        model.resetPageZoom()
        try await wait(model, for: "document.getElementById('route')?.style.cssText === '' && !window.__souloPageZoomWidthState")
    }

    func testLiveBPZheRefreshAtSeventyPercent() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_BPZHE_ZOOM_QA"] == "1", "Opt-in browser QA")
        let address = try XCTUnwrap(URL(string: "https://bpzhe5.com/"))
        let suite = "Soulo.LiveBPZheZoom." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WebViewModel(zoomStore: WebsiteZoomStore(defaults: defaults))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        let library = try LibraryStore(inMemory: true)
        window.rootViewController = UIHostingController(rootView: ZoomPage(chrome: ZoomChromeState(), model: model)
            .environment(\.managedObjectContext, library.mainContext))
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }
        let loaded = "!!document.querySelector('.keepalive-route-node')"
        model.loadURL(address)
        var available = false
        for _ in 0..<120 {
            if let web = model.webView, (try? await web.evaluateJavaScript(loaded)) as? Bool == true {
                available = true; break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try XCTSkipUnless(available, "The live site did not mount its route")
        let web = try XCTUnwrap(model.webView)
        model.setPageZoom(0.7)
        _ = try await web.evaluateJavaScript("window.__beforeReload = true")
        model.reload()
        try await wait(model, for: "window.__beforeReload === undefined && " + loaded)
        if ProcessInfo.processInfo.environment["SOULO_LIVE_BPZHE_FIRST_SCREEN_QA"] == "1" {
            try await Task.sleep(for: .seconds(3))
            let firstScreen = try await web.evaluateJavaScript("""
            (() => {
                const size = node => {
                    const r = node.getBoundingClientRect(), css = getComputedStyle(node);
                    return [node.tagName, String(node.className).slice(0, 120), r.x, r.y, r.width, r.height,
                            css.width, css.maxWidth, css.zoom, css.position, css.paddingLeft, css.paddingRight];
                };
                const selectors = ['html', 'body', '.keepalive-route-container', '.keepalive-route-node.active',
                    '.movie-home-page-shell', '[data-home-scroll-root]', 'textarea'];
                let node = document.querySelector('textarea');
                const chain = [];
                while (node && chain.length < 10) { chain.push(size(node)); node = node.parentElement; }
                return JSON.stringify({viewport: [innerWidth, innerHeight, visualViewport.width, visualViewport.height],
                    boxes: selectors.map(s => document.querySelector(s)).filter(Boolean).map(size), chain});
            })()
            """) as? String
            print("BPZhe first screen native \(web.pageZoom), bounds \(web.bounds): \(firstScreen ?? "")")
        }
        try await wait(model, for: """
        (() => {
            const route = document.querySelector('.keepalive-route-node.active');
            const composer = document.querySelector('.movie-composer-root');
            if (!route || !composer) return false;
            const rect = route.getBoundingClientRect();
            \(cssZoomCoordinateFactor)
            return window.__souloPageZoomWidthState?.reflowZoom === true
                && Math.abs(rect.bottom * scale - visualViewport.height) <= 2
                && Math.abs(rect.right * scale - visualViewport.width) <= 2
                && composer.getBoundingClientRect().width * scale >= visualViewport.width * 0.9;
        })()
        """)
        XCTAssertEqual(model.pageZoom, 0.7)
        XCTAssertEqual(web.pageZoom, 1)
        try await wait(model, for: "!!document.querySelector('.home-feed-rail-track') && !!document.querySelector('.movie-page-body')")
        for zoom in [0.7, 0.65, 1.25] {
            model.setPageZoom(zoom)
            if zoom > 1 {
                _ = try await web.evaluateJavaScript("window.__beforeReload = true")
                model.reload()
                try await wait(model, for: "window.__beforeReload === undefined && " + loaded)
            }
            try await wait(model, for: """
            !!document.querySelector('.home-feed-rail-track') &&
                Math.abs(parseFloat(getComputedStyle(document.documentElement).zoom) - \(zoom)) < 0.001
            """, zoomElement: ".keepalive-route-node")
            let scrollToFeed = """
            (() => {
                const body = document.querySelector('.movie-page-body');
                const rail = document.querySelector('.home-feed-rail-track');
                const notice = [...document.querySelectorAll('button')].find(
                    button => button.textContent.trim() === '我知道了' && button.getBoundingClientRect().width > 0);
                if (notice) notice.click();
                body.scrollTo({top: body.scrollTop + rail.getBoundingClientRect().top - body.getBoundingClientRect().top - 24,
                    behavior: 'instant'});
                return body.scrollTop;
            })();
            """
            _ = try await web.evaluateJavaScript(scrollToFeed)
            let measurements = """
            (() => {
                const body = document.querySelector('.movie-page-body');
                \(cssZoomCoordinateFactor)
                const size = body.getBoundingClientRect();
                const rails = [...document.querySelectorAll('.home-feed-rail-track')];
                const visible = rails.filter(rail => {
                    const rect = rail.getBoundingClientRect();
                    return rect.bottom * scale > size.top * scale + 24
                        && rect.top * scale < visualViewport.height - 36;
                });
                const images = visible.flatMap(rail => [...rail.querySelectorAll('img')]);
                return [body.scrollTop, body.scrollHeight, body.clientHeight, size.width * scale, size.bottom * scale,
                    visualViewport.width, visualViewport.height,
                    Math.min(...visible.map(rail => rail.getBoundingClientRect().width * scale), visualViewport.width),
                    visible.length, images.length, images.filter(image => image.complete && image.naturalWidth > 48).length];
            })();
            """
            var measured: [Double] = []
            for attempt in 0..<80 {
                measured = try await web.evaluateJavaScript(measurements) as? [Double] ?? []
                if measured.count == 11, measured[0] > 100, measured[8] > 0, measured[10] > 0 { break }
                if attempt.isMultiple(of: 4), measured.count == 11, measured[8] == 0 {
                    _ = try await web.evaluateJavaScript(scrollToFeed)
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard measured.count == 11 else { return XCTFail("Missing nested scroll geometry") }
            let details = "Zoom \(zoom) nested viewport and loaded posters: \(measured)"
            XCTAssertGreaterThan(measured[0], 100, details)
            XCTAssertGreaterThan(measured[1], measured[2], details)
            XCTAssertGreaterThan(measured[3], measured[5] * 0.9, details)
            XCTAssertGreaterThanOrEqual(measured[4], measured[6] - 2, details)
            XCTAssertGreaterThan(measured[7], measured[5] * 0.9, details)
            XCTAssertGreaterThan(measured[8], 0, details)
            XCTAssertGreaterThan(measured[10], 0, details)
            XCTAssertEqual(web.pageZoom, 1)
            let shot = XCTAttachment(image: try await web.takeSnapshot(configuration: nil))
            shot.name = "BPZhe movie rails at \(Int(zoom * 100)) percent"
            shot.lifetime = .keepAlways
            add(shot)
            let browser = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            })
            browser.name = "BPZhe in browser at \(Int(zoom * 100)) percent"
            browser.lifetime = .keepAlways
            add(browser)
        }
    }

    func testLiveZoomAcrossSearchAndArticlePages() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_BPZHE_ZOOM_QA"] == "1", "Opt-in browser QA")
        let sites = [
            ("Baidu", "https://www.baidu.com/s?wd=Soulo"),
            ("WebKit", "https://webkit.org/blog/"),
            ("IANA", "https://www.iana.org/help/example-domains")
        ]
        let suite = "Soulo.LiveZoomSites." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WebViewModel(zoomStore: WebsiteZoomStore(defaults: defaults))
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        for (name, link) in sites {
            let address = try XCTUnwrap(URL(string: link))
            model.loadURL(address)
            let hostname = try XCTUnwrap(address.host)
            try await wait(model, for: "location.hostname === '\(hostname)' && document.readyState !== 'loading' && document.body?.innerText.length > 100")
            let web = try XCTUnwrap(model.webView)
            for zoom in [0.7, 0.85, 1.15, 1] {
                model.setPageZoom(zoom)
                let expected = zoom == 1 ? "window.__souloPageZoomWidthState === undefined"
                    : "window.__souloPageZoomWidthState !== undefined"
                try await wait(model, for: expected)
                try await Task.sleep(for: .milliseconds(190))
                let renderedWidth = try await web.evaluateJavaScript("""
                (() => {
                    const root = document.documentElement.getBoundingClientRect();
                    return root.width * (parseFloat(getComputedStyle(document.documentElement).zoom) || 1);
                })();
                """)
                let width = try XCTUnwrap(renderedWidth as? Double) * web.pageZoom
                XCTAssertGreaterThanOrEqual(width, web.bounds.width - 2, "\(name) \(zoom)")
                XCTAssertEqual(model.pageZoom, zoom, accuracy: 0.001)
                if zoom == 0.7 {
                    let shot = XCTAttachment(image: try await web.takeSnapshot(configuration: nil))
                    shot.name = name + " at 70 percent"
                    shot.lifetime = .keepAlways
                    add(shot)
                }
            }
        }
    }

    func testDocumentEndsAtToolbarWithoutExtraScrollRangeOrRelayout() async throws {
        let defaults = UserDefaults.standard
        let backgroundKey = AppConstants.StorageKeys.extendPageBackground
        let saved = defaults.object(forKey: backgroundKey)
        defaults.set(false, forKey: backgroundKey)
        defer { defaults.set(saved, forKey: backgroundKey) }
        let html = """
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{margin:0;background:#f6f7fa;font:18px sans-serif}main{height:2200px}
        footer{height:48px;background:#152e40}aside{position:fixed;top:0;right:0}</style>
        <main>Scrollable page</main><footer id="footer">Last line of page</footer><aside>Fixed control</aside>
        """
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/long": Data(html.utf8),
            "/short": Data("<meta name='viewport' content='width=device-width, initial-scale=1'><p id='short'>Short page</p>".utf8),
        ])
        let root = try await server.start(); defer { server.stop() }
        // The fixture compares CSS heights directly with native points. Isolate
        // it from saved zoom choices for other pages on the loopback host.
        let suite = "Soulo.PageEnd." + UUID().uuidString
        let zoomDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { zoomDefaults.removePersistentDomain(forName: suite) }
        let model = WebViewModel(zoomStore: WebsiteZoomStore(defaults: zoomDefaults)), chrome = ZoomChromeState()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        let library = try LibraryStore(inMemory: true)
        // Match SearchResultsView, which extends the browser into the bottom safe area.
        window.rootViewController = UIHostingController(rootView: GeometryReader { geometry in
            ZoomPage(chrome: chrome, model: model)
                .clipped()
                .padding(.bottom, -geometry.safeAreaInsets.bottom)
        }.environment(\.managedObjectContext, library.mainContext))
        window.makeKeyAndVisible(); defer { close(model, window, previous) }

        model.loadURL(root.appendingPathComponent("long"))
        try await wait(model, for: "!!document.getElementById('footer') && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        let scroll = web.scrollView
        let usesOverlay: Bool
        if #available(iOS 26.0, *) { usesOverlay = true }
        else { usesOverlay = UIDevice.current.userInterfaceIdiom == .pad }
        // Older WebKit can finish the document before it applies the final
        // mobile viewport scale to the native scroll view.
        let layoutDeadline = ContinuousClock.now + .seconds(3)
        while ((usesOverlay && scroll.contentInset.bottom == 0) || abs(scroll.contentSize.height - 2248) > 1)
                && ContinuousClock.now < layoutDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        if #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertGreaterThan(web.obscuredContentInsets.bottom, 0)
            XCTAssertEqual(scroll.contentInset.bottom, web.obscuredContentInsets.bottom, accuracy: 1)
        } else if !usesOverlay {
            XCTAssertEqual(scroll.contentInset.bottom, 0)
        }
        XCTAssertEqual(scroll.contentSize.height, 2248, accuracy: 1)
        let footerPosition = try await web.evaluateJavaScript("document.querySelector('footer').offsetTop") as? Double
        XCTAssertEqual(footerPosition, 2200)
        let pageHeight = scroll.contentSize.height
        let maximum = pageHeight - scroll.bounds.height + scroll.adjustedContentInset.bottom
        scroll.setContentOffset(CGPoint(x: 0, y: maximum), animated: false)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(scroll.contentOffset.y, maximum, accuracy: 1)
        XCTAssertEqual(scroll.contentSize.height, pageHeight, accuracy: 1)

        let documentEnd = pageHeight - maximum
        let lastLine = web.convert(CGPoint(x: 20, y: documentEnd - 4), to: window)
        let toolbarPoint = web.convert(CGPoint(x: 5, y: documentEnd + 14), to: window)
        // In landscape the web view starts inside the window's side safe area.
        // Sample the same column as the footer, down at the bottom of the window.
        let safeAreaPoint = CGPoint(x: lastLine.x, y: window.bounds.maxY - 6)
        func pixels(at point: CGPoint, in image: UIImage) throws -> [UInt8] {
            let cg = try XCTUnwrap(image.cgImage)
            let pixel = try XCTUnwrap(cg.cropping(to: CGRect(
                x: floor(point.x * image.scale), y: floor(point.y * image.scale), width: 1, height: 1)))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return rgba
        }
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        var image = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        for _ in 0..<15 {
            if try pixels(at: lastLine, in: image)[0] < 60 && pixels(at: toolbarPoint, in: image)[0] < 60 { break }
            try await Task.sleep(for: .milliseconds(100))
            image = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        }
        for point in [lastLine, toolbarPoint, safeAreaPoint] {
            for (component, expected) in zip(try pixels(at: point, in: image), [21, 46, 64]) {
                XCTAssertEqual(Double(component), Double(expected), accuracy: 12,
                               "The page end and the surface behind the toolbar should share a color")
            }
        }
        XCTAssertNil(model.pageEdgePalette)
        let attachment = XCTAttachment(image: image)
        attachment.name = "Dark page end continues behind the toolbar"; attachment.lifetime = .keepAlways; add(attachment)

        let endColor = try XCTUnwrap(model.pageEndBackdropColor)
        let reverseOffset = maximum - 24
        scroll.setContentOffset(CGPoint(x: 0, y: reverseOffset), animated: false)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(scroll.contentOffset.y, reverseOffset, accuracy: 1)
        XCTAssertEqual(model.pageEndBackdropColor, endColor, "A short scroll away from the end must preserve the toolbar backdrop")
        image = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        for (component, expected) in zip(try pixels(at: safeAreaPoint, in: image), [21, 46, 64]) {
            XCTAssertEqual(Double(component), Double(expected), accuracy: 12)
        }
        _ = try await web.evaluateJavaScript("document.querySelector('main').style.height = '2216px'; null")
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(model.pageEndBackdropColor, endColor, "A small layout change near the end must not flash the toolbar")
        _ = try await web.evaluateJavaScript("document.querySelector('main').style.height = '2200px'; null")

        // WebKit commits the new content size asynchronously and can restore
        // the pre-layout scroll position in that commit. Scroll after it lands.
        let restoreDeadline = ContinuousClock.now + .seconds(2)
        while abs(scroll.contentSize.height - pageHeight) > 1, ContinuousClock.now < restoreDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(scroll.contentSize.height, pageHeight, accuracy: 1)
        scroll.setContentOffset(CGPoint(x: 0, y: maximum - 300), animated: false)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(scroll.contentOffset.y, maximum - 300, accuracy: 1)
        XCTAssertNil(model.pageEndBackdropColor, "Scrolling away from the footer must restore the regular toolbar backdrop")
        scroll.setContentOffset(CGPoint(x: 0, y: maximum), animated: false)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(model.pageEndBackdropColor, endColor)

        var backdropUpdates = 0
        let observation = model.$pageEndBackdropColor.dropFirst().sink { _ in backdropUpdates += 1 }
        defer { observation.cancel() }
        for step in 0..<60 {
            scroll.setContentOffset(CGPoint(x: 0, y: maximum - CGFloat(step % 18)), animated: false)
            await Task.yield()
        }
        XCTAssertEqual(backdropUpdates, 0, "Scroll steps inside the page end must reuse the same backdrop")

        chrome.hidden = true
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(scroll.contentInset.bottom, 0)
        XCTAssertNil(model.pageEndBackdropColor)
        chrome.hidden = false
        model.loadURL(root.appendingPathComponent("short"))
        try await wait(model, for: "!!document.getElementById('short') && document.readyState === 'complete'")
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(scroll.contentInset.bottom, 0, "A short document must not gain a new scroll range")
        XCTAssertNil(model.pageEndBackdropColor)
    }

    func testZoomedPageKeepsItsBottomViewportAndHiddenToolbarClearance() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Requires native viewport insets") }
        let html = """
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html{background:#f8f6f1}body{margin:0;min-height:6000px;background:repeating-linear-gradient(#c9e5cf 0px,#c9e5cf 30px,#9bc9aa 30px,#9bc9aa 60px);font:18px sans-serif}p{margin:0;padding:12px}</style>
        \((0..<100).map { "<p>Chapter line \($0) 页面缩放检查</p>" }.joined())
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/chapter": Data(html.utf8)])
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        let chrome = ZoomChromeState()
        let library = try LibraryStore(inMemory: true)
        window.rootViewController = UIHostingController(rootView: ZoomPage(chrome: chrome, model: model)
            .environment(\.managedObjectContext, library.mainContext))
        window.makeKeyAndVisible(); defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("chapter"))
        try await wait(model, for: "document.querySelectorAll('p').length === 100")
        let web = try XCTUnwrap(model.webView)
        for zoom in [1.0, 1.5, 0.3, 0.8, 2.0, 1.0] {
            model.setPageZoom(zoom)
            try await Task.sleep(for: .milliseconds(220))
            web.scrollView.setContentOffset(CGPoint(x: 0, y: 300), animated: false)
            let rawMetrics = try await web.evaluateJavaScript("({v:visualViewport.height,s:visualViewport.scale})")
            let metrics = try XCTUnwrap(rawMetrics as? [String: Double])
            XCTAssertEqual(try XCTUnwrap(metrics["v"]) * (metrics["s"] ?? 1) * zoom,
                web.bounds.height - web.obscuredContentInsets.bottom, accuracy: 1.5,
                "Percent zoom must fill the available viewport without leaving a scaled chrome gap")
            if zoom == 1.5 {
                let attachment = XCTAttachment(image: try await web.takeSnapshot(configuration: nil))
                attachment.name = "Zoomed chapter native viewport"; attachment.lifetime = .keepAlways; add(attachment)
            }
        }
        chrome.hidden = true
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(web.obscuredContentInsets.bottom, 0, "Hiding chrome must remove its reserved viewport space")
        model.setPageZoom(1.5)
        try await Task.sleep(for: .milliseconds(200))
        for factor in [1.5, 0.8, 1.0] {
            web.scrollView.setZoomScale(max(web.scrollView.minimumZoomScale, factor), animated: false)
            try await Task.sleep(for: .milliseconds(200))
            let rawValue = try await web.evaluateJavaScript("({v:visualViewport.height,s:visualViewport.scale})")
            let value = try XCTUnwrap(rawValue as? [String: Double])
            XCTAssertEqual(try XCTUnwrap(value["v"]) * (value["s"] ?? 1) * Double(web.pageZoom),
                web.bounds.height, accuracy: 1.5, "Pinching with hidden chrome must fill the entire viewport")
            let attachment = XCTAttachment(image: try await web.takeSnapshot(configuration: nil))
            attachment.name = "Hidden toolbar pinch \(factor)"; attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    func testMagnetButtonUsesTrustedActivationAndBlocksUnsolicitedScriptLaunch() async throws {
        let uri = "magnet:?xt=urn:btih:45008e48c8800b7d7643337b2e70a634e4c69f6a"
        let html = "<button id='get-magnet' onclick=\"location.href='\(uri)'\">Download</button>"
        let server = try DownloadPlaybackHTTPFixture(files: ["/search":Data(html.utf8)])
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("search"))
        try await wait(model, for: "!!document.getElementById('get-magnet')")
        let web = try XCTUnwrap(model.webView)
        var requests: [URL] = []
        let observer = NotificationCenter.default.addObserver(forName: .createSouloDownload, object: nil, queue: .main) {
            if let url = $0.object as? URL { requests.append(url) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        _ = try await web.evaluateJavaScript("location.href='\(uri)';null")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(requests.isEmpty)
        let exposed = try await web.evaluateJavaScript("!!globalThis.webkit?.messageHandlers?.souloNavigationGesture") as? Bool
        XCTAssertEqual(exposed, false, "Website code cannot forge the isolated gesture bridge")
        _ = try await web.evaluateCompatibleJavaScript("webkit.messageHandlers.souloNavigationGesture.postMessage({event:'click',destinations:[]});null",
            in: nil, contentWorld: BrowserNavigationGesture.world)
        try await Task.sleep(for: .milliseconds(50))
        _ = try await web.evaluateJavaScript("document.getElementById('get-magnet').click();null")
        for _ in 0..<100 {
            if !requests.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(requests.map(\.absoluteString), [uri])
        XCTAssertEqual(web.url?.path, "/search", "Offering a task must keep the source result page intact")
    }

    func testLiveUserScriptSourcesPresentInstallSheet() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_SCRIPT_SOURCES"] == "1" else {
            throw XCTSkip("Explicit live source audit only")
        }
        let search = URL(string: "https://www.userscript.zone/search?q=wide+github")!
        let (data, _) = try await URLSession.shared.data(from: search)
        let html = String(decoding: data, as: UTF8.self)
        let expression = try NSRegularExpression(pattern: #"<a[^>]+href="(/go/[^"<>]+)"[^>]+data-update-text"#)
        let match = try XCTUnwrap(expression.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)))
        let path = String(html[try XCTUnwrap(Range(match.range(at: 1), in: html))])
        let relay = try XCTUnwrap(URL(string: path, relativeTo: search)?.absoluteURL)
        let sources = [
            URL(string: "https://update.greasyfork.org/scripts/41026/Wide%20Github%20%5Bfork%5D.user.js")!,
            URL(string: "https://openuserjs.org/install/xthexder/Wide_GitHub.user.js")!,
            URL(string: "https://raw.githubusercontent.com/xthexder/wide-github/master/build/wide-github.user.js")!,
            relay
        ]
        let library = try LibraryStore(inMemory: true)
        for source in sources {
            let model = WebViewModel()
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView:
                WebViewContainer(webViewModel: model, bookmarkViewModel: BookmarkViewModel(), isFullscreen: .constant(false))
                    .environmentObject(SearchViewModel())
                    .environment(\.managedObjectContext, library.mainContext))
            let downloadIDs = Set(DownloadManagerService.shared.downloads.map(\.id))
            let installedCount = BrowserExtensionService.shared.userScripts.count
            var detected: BrowserExtensionInstallCandidate?
            let observer = NotificationCenter.default.addObserver(forName: .browserExtensionInstallCandidate,
                object: model, queue: .main) { detected = $0.userInfo?["candidate"] as? BrowserExtensionInstallCandidate }
            defer {
                NotificationCenter.default.removeObserver(observer)
                close(model, window, previous)
                for item in DownloadManagerService.shared.downloads where !downloadIDs.contains(item.id) {
                    DownloadManagerService.shared.delete(item)
                }
            }
            window.makeKeyAndVisible()
            try await wait(model, for: "true")
            model.loadURL(source)
            for _ in 0..<800 {
                if detected != nil, window.rootViewController?.presentedViewController != nil { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            let candidate = try XCTUnwrap(detected, source.host ?? "source")
            XCTAssertEqual(candidate.kind, .userScript)
            XCTAssertNotNil(window.rootViewController?.presentedViewController, "Soulo's review sheet must be visible")
            let preview = try BrowserExtensionService.shared.previewUserScript(from: candidate.fileURL, sourceURL: candidate.sourceURL)
            XCTAssertFalse(preview.name.isEmpty)
            XCTAssertFalse(preview.metadata.patterns.isEmpty)
            XCTAssertEqual(BrowserExtensionService.shared.userScripts.count, installedCount, "Review must not install without confirmation")
            print("LIVE_SCRIPT_INSTALL|\(source.host ?? "")|\(preview.name)|review_sheet_presented")
        }
    }

    func testGroupedAdStylesStillProtectAuthenticationAndRespectExceptions() async throws {
        let defaults = UserDefaults.standard, saved = UserDefaults.standard.object(forKey: "ad_block_enabled")
        defaults.set(true, forKey: "ad_block_enabled")
        defer { defaults.set(saved, forKey: "ad_block_enabled") }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        web.loadHTMLString("<main>Content</main>", baseURL: URL(string: "https://css-group-fixture.example/"))
        try await wait(model, for: "document.readyState === 'complete' && typeof window.__souloAdBlockRemoveAds === 'function'")
        let result = try await web.evaluateJavaScript("""
        (()=>{
          document.body.innerHTML='<div class="qa-ad">Advertisement</div><div id="qa-id">Advertisement</div><div class="qa-ad" id="qa-login"><input type="password"></div><div class="qa-keep">Excepted content</div>';
          const rules=Array.from({length:200},(_,i)=>['.qa-unused-'+i,[],[]]);
          rules.push(['.qa-ad',[],[]],['#qa-id',[],[]],['.qa-keep',[],[]]);
          window.__souloAdBlockConfig={...window.__souloAdBlockConfig,cosmeticEnabled:true,
            subscriptionCosmeticRules:rules,cosmeticExceptions:[{selector:'.qa-keep',ifDomains:[],unlessDomains:[]}]};
          window.__souloAdBlockRemoveAds();
          const style=document.getElementById('soulo-ad-hiding-style');
          return {rules:style.sheet.cssRules.length,bytes:style.textContent.length,
            hidden:getComputedStyle(document.querySelector('.qa-ad')).display==='none' && getComputedStyle(document.getElementById('qa-id')).display==='none',
            login:getComputedStyle(document.getElementById('qa-login')).display!=='none' && document.querySelector('input').getBoundingClientRect().width>0,
            exception:getComputedStyle(document.querySelector('.qa-keep')).display!=='none'};
        })()
        """) as? [String: Any]
        let values = try XCTUnwrap(result)
        XCTAssertEqual(values["hidden"] as? Bool, true)
        XCTAssertEqual(values["login"] as? Bool, true)
        XCTAssertEqual(values["exception"] as? Bool, true)
        XCTAssertLessThanOrEqual(values["rules"] as? Int ?? .max, 4)
        XCTAssertLessThan(values["bytes"] as? Int ?? .max, 16_000)
        print("GROUPED_AD_CSS|\(values)")
    }

    func testNativeViewportPreservesSinglePageAndOnlyMovesOverlappingControls() async throws {
        guard #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("Native phone toolbar")
        }
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <style>body{margin:0}main{height:100vh;background:#2154dc}
        aside{position:fixed;inset:0;height:100vh;pointer-events:none}
        button{position:absolute;bottom:0;left:0;height:44px;width:100%;pointer-events:auto}
        header{position:fixed;top:0;width:100%;height:40px;background:#165452}</style>
        <main>One screen</main><header>Header</header>
        <aside><button onclick="window.clicked=true">Bottom control</button></aside>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/single": Data(html.utf8)])
        let root = try await server.start(); defer { server.stop() }
        let model = try makeWebLayoutModel(for: root), library = try LibraryStore(inMemory: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let chrome = ZoomChromeState()
        window.rootViewController = UIHostingController(rootView: ZoomPage(chrome: chrome, model: model, topClearance: 100)
            .environmentObject(SearchViewModel()).environment(\.managedObjectContext, library.mainContext).ignoresSafeArea())
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("single"))
        try await wait(model, for: "!!document.querySelector('button') && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView), scroll = web.scrollView
        for hidden in [false, true, false] {
            chrome.hidden = hidden
            for _ in 0..<100 {
                if !model.isLoading, (web.obscuredContentInsets.bottom == 0) == hidden,
                   (model.pinnedFooter == nil) == hidden, scroll.contentInset.bottom == 0 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            try await Task.sleep(for: .milliseconds(350))
            let insets = scroll.adjustedContentInset
            XCTAssertEqual(web.obscuredContentInsets.bottom == 0, hidden)
            XCTAssertEqual(web.maximumViewportInset.bottom, web.obscuredContentInsets.bottom)
            XCTAssertEqual(model.pinnedFooter == nil, hidden)
            XCTAssertLessThanOrEqual(scroll.contentSize.height + insets.top + insets.bottom, scroll.bounds.height + 1)
            XCTAssertEqual(scroll.contentOffset.y, -insets.top, accuracy: 1)
            let geometry = try await web.evaluateJavaScript("""
            (() => {
              const b = document.querySelector('button'), r = b.getBoundingClientRect();
              const hit = document.elementFromPoint(r.left + 10, r.top + 10);
              if (hit === b) hit.click();
              return [scrollY + r.bottom, window.clicked && hit === b ? 1 : 0, b.style.cssText ? 1 : 0];
            })()
            """)
            let values = try XCTUnwrap(geometry as? [Double])
            let y = values[0] - scroll.contentOffset.y
            XCTAssertEqual(values[1], 1)
            XCTAssertLessThanOrEqual(y, web.bounds.height - web.obscuredContentInsets.bottom + 1)
            XCTAssertGreaterThanOrEqual(y, web.bounds.height - web.obscuredContentInsets.bottom - 5)
            if hidden { XCTAssertEqual(values[2], 0, "Restore authored styles when the toolbar hides") }
        }
        _ = try await web.evaluateJavaScript("document.querySelector('main').style.height='2500px'; document.querySelector('aside').remove(); true")
        for _ in 0..<100 where model.pageFitsViewport || scroll.contentInset.bottom == 0 || model.pinnedFooter != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(model.pinnedFooter)
        XCTAssertFalse(model.pageFitsViewport)
        XCTAssertGreaterThan(scroll.contentInset.bottom, 0)
        XCTAssertEqual(web.obscuredContentInsets.top, 100)
        for offset in [-100, 200, -100] {
            scroll.setContentOffset(CGPoint(x: 0, y: CGFloat(offset)), animated: false)
            try await Task.sleep(for: .milliseconds(250))
            let top = try await web.evaluateJavaScript("scrollY + document.querySelector('header').getBoundingClientRect().top")
            XCTAssertEqual(try XCTUnwrap(top as? Double) - scroll.contentOffset.y, 100, accuracy: 1)
        }
    }

    func testTranslucentReaderBarUsesRenderedColorAndCanSlideAway() async throws {
        guard #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("Native phone toolbar")
        }
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <style>
        body{margin:0;background:#fbfaf7;height:300vh}
        nav{position:fixed;bottom:0;left:0;right:0;height:64px;
            background:rgba(12,12,15,.75);backdrop-filter:blur(8px);color:white}
        nav.moving{transform:translateY(50%)} nav.hidden{transform:translateY(100%)}
        </style><main>Chapter</main><nav>Previous &nbsp; Contents &nbsp; Settings &nbsp; Next</nav>
        <script>
        const bar=document.querySelector('nav');
        addEventListener('scroll',()=>{ bar.className=scrollY>300?'hidden':scrollY>80?'moving':'' });
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/reader": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let defaults = UserDefaults.standard, key = AppConstants.StorageKeys.extendPageBackground
        let saved = defaults.object(forKey: key)
        defaults.set(true, forKey: key)
        defer { defaults.set(saved, forKey: key) }
        let model = try makeWebLayoutModel(for: root), library = try LibraryStore(inMemory: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ZoomPage(chrome: ZoomChromeState(), model: model, topClearance: 60)
            .environment(\.managedObjectContext, library.mainContext).ignoresSafeArea())
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("reader"))
        try await wait(model, for: "!!document.querySelector('nav') && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        for _ in 0..<80 where model.pinnedFooter == nil || model.pageEdgePalette == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(300))
        let boundary = web.convert(CGPoint(x: 0, y: web.bounds.height - web.obscuredContentInsets.bottom), to: window).y
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Reader toolbar extension"
        attachment.lifetime = .keepAlways
        add(attachment)
        func pixel(_ y: CGFloat) throws -> WebPageEdgeColor {
            let rect = CGRect(x: 5, y: y, width: 8, height: 4).applying(.init(scaleX: image.scale, y: image.scale))
            let crop = try XCTUnwrap(image.cgImage?.cropping(to: rect))
            let colors = try XCTUnwrap(WebPageEdgePalette.edgeColors(UIImage(cgImage: crop), base: .white))
            return WebPageEdgePalette.dominant(colors)
        }
        let visible = try pixel(boundary - 16), extended = try pixel(boundary + 5)
        XCTAssertEqual(visible.red, 0.28, accuracy: 0.045)
        XCTAssertEqual(extended.red, visible.red, accuracy: 0.03)
        XCTAssertEqual(extended.green, visible.green, accuracy: 0.03)
        XCTAssertEqual(extended.blue, visible.blue, accuracy: 0.03)
        for (offset, name) in [(200, "moving"), (500, "hidden"), (0, "")] {
            _ = try await web.evaluateJavaScript("scrollTo(0,\(offset))")
            try await wait(model, for: "document.querySelector('nav').className === '\(name)'")
            try await Task.sleep(for: .milliseconds(420))
            let value = try await web.evaluateJavaScript("document.querySelector('nav').style.cssText")
            XCTAssertEqual(value as? String, "", "Do not counteract the reader's \(name) state")
            XCTAssertEqual(model.pinnedFooter == nil, !name.isEmpty, name)
        }
    }

    func testFixedNavigationWithoutLinkDestinationsClearsToolbarAndExtendsItsColor() async throws {
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <style>body{margin:0;background:#ffdd00;height:240vh}
        header{position:fixed;top:0;left:0;right:0;height:48px;background:white}
        nav{position:fixed;left:0;right:0;bottom:0;height:56px;background:#1e2831;color:white;display:flex}
        footer{position:fixed;bottom:0;width:100%;height:50px;transform:translateY(100%)}
        a{flex:1;text-align:center;line-height:56px}
        aside{position:fixed;bottom:76px;left:30%;width:40%;height:40px;background:red}</style>
        <header>Fixed header</header>
        <main>Scrollable page</main><nav><a>Games</a><a>Cloud</a><a>Friends</a><a>Account</a></nav>
        <aside>Floating prompt</aside>
        <footer>Closed drawer</footer>
        <script>document.querySelector('nav').addEventListener('click',()=>window.tapped=true)</script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/navigation": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        try await checkPinnedNavigation(url: root.appendingPathComponent("navigation"), live: false)
    }

    func testLiveCloudAppNavigationClearsToolbar() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_CLOUDAPP_AUDIT"] == "1", "Opt-in live navigation audit")
        try await checkPinnedNavigation(url: XCTUnwrap(URL(string: "https://cg.163.com/#/cloudapp")), live: true)
    }

    func testLiveJDNavigationClearsToolbar() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_JD_AUDIT"] == "1", "Opt-in live navigation audit")
        try await checkPinnedNavigation(url: XCTUnwrap(URL(string: "https://m.jd.com/")), live: true)
    }

    func testLiveDriveNavigationClearsToolbar() async throws {
        guard let address = ProcessInfo.processInfo.environment["SOULO_DRIVE_AUDIT_URL"],
              let url = URL(string: address), url.host == "www.aliyundrive.com" else {
            throw XCTSkip("Opt-in drive share layout audit")
        }
        // Leave less room for the folder list so it scrolls inside its own panel.
        try await checkPinnedNavigation(url: url, live: true, topInset: 180)
    }

    private func checkPinnedNavigation(url: URL, live: Bool, topInset: CGFloat = 100) async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Overlay browser toolbar") }
        let library = try LibraryStore(inMemory: true)
        let model = live ? WebViewModel() : try makeWebLayoutModel(for: url)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let defaults = UserDefaults.standard, key = AppConstants.StorageKeys.extendPageBackground
        let saved = defaults.object(forKey: key)
        defaults.set(true, forKey: key)
        defer { defaults.set(saved, forKey: key) }
        window.rootViewController = UIHostingController(rootView: WebViewContainer(
            webViewModel: model, bookmarkViewModel: BookmarkViewModel(), isFullscreen: .constant(false),
            extendsPageUnderBottomSafeArea: true, obscuredTopInset: topInset, reservedTopInset: topInset
        ).environmentObject(SearchViewModel()).environment(\.managedObjectContext, library.mainContext).ignoresSafeArea())
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }
        model.loadURL(url)
        let deadline = ContinuousClock.now + .seconds(live ? 25 : 10)
        while model.pinnedFooter == nil, model.errorMessage == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let web = try XCTUnwrap(model.webView)
        try await Task.sleep(for: .milliseconds(live ? 1800 : 350))
        func check(_ stage: String) async throws {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "fixed-navigation-" + stage
            attachment.lifetime = .keepAlways
            add(attachment)
            let metrics = try await web.evaluateJavaScript("""
                (()=>{const nav=document.querySelector('nav.botnav-fixed')||document.querySelector('a.J_ping .nav-img')?.closest('a')?.parentElement||
                    document.querySelector('[class^="footer--"]')||document.querySelector('nav');
                const box=nav?.getBoundingClientRect();if(!box)return null;
                const buttons=[...nav.querySelectorAll('button,a')].filter(n=>n.getBoundingClientRect().width>0);
                const hits=buttons.length>=2 && buttons.every(b=>{
                  const r=b.getBoundingClientRect();return b.contains(document.elementFromPoint(r.left+r.width/2,r.top+r.height/2));
                });
                return [box.bottom,visualViewport.offsetTop,visualViewport.scale,visualViewport.height,scrollY,innerHeight,hits?1:0];})()
                """) as? [Double]
            let values = try XCTUnwrap(metrics, "Navigation must be visible and reachable")
            let scroll = web.scrollView
            let y = (values[0] + values[4]) * values[2] - scroll.contentOffset.y
            if UIDevice.current.userInterfaceIdiom == .phone {
                XCTAssertGreaterThan(web.obscuredContentInsets.bottom, 0)
                XCTAssertEqual(web.maximumViewportInset.bottom, web.obscuredContentInsets.bottom)
                XCTAssertEqual(y, web.bounds.height - web.obscuredContentInsets.bottom, accuracy: 5,
                               "The bar must stay at the visible edge, including after scrolling")
            }
            print("FOOTER_AUDIT \(url.host ?? "") \(stage) \(values) offset=\(scroll.contentOffset.y) web=\(web.bounds.height) y=\(y) content=\(scroll.contentSize.height) bottom=\(scroll.adjustedContentInset.bottom) obscured=\(web.obscuredContentInsets.bottom)")
            XCTAssertEqual(values[6], 1, "Page navigation must receive taps")
            XCTAssertLessThanOrEqual(y, web.bounds.height - BrowserChromeLayout.controlHeight - BrowserChromeLayout.bottomSpacing)
            let color = try XCTUnwrap(model.pinnedFooter?.color, model.errorMessage ?? "Missing footer color")
            if !live {
                XCTAssertEqual(color, WebPageEdgeColor(red: 30.0 / 255, green: 40.0 / 255, blue: 49.0 / 255))
                if UIDevice.current.userInterfaceIdiom == .phone {
                    let untouched = try await web.evaluateJavaScript("[...document.querySelectorAll('nav,aside,footer')].every(n => !n.hasAttribute('style'))")
                    XCTAssertEqual(untouched as? Bool, true, "Keep the native bar, floating prompt and closed drawer untouched")
                    XCTAssertEqual(y, web.bounds.height - web.obscuredContentInsets.bottom, accuracy: 1)
                    let header = try await web.evaluateJavaScript("document.querySelector('header').getBoundingClientRect().top")
                    let headerY = (try XCTUnwrap(header as? Double) + values[4]) * values[2] - scroll.contentOffset.y
                    XCTAssertEqual(headerY, web.obscuredContentInsets.top, accuracy: 1)
                }
                let gap = try await web.evaluateJavaScript("document.querySelector('nav').getBoundingClientRect().top - document.querySelector('aside').getBoundingClientRect().bottom")
                XCTAssertEqual(try XCTUnwrap(gap as? Double), 20, accuracy: 1)
            }
        }
        try await check("start")
        var publishes = 0
        let observation = model.$pinnedFooter.dropFirst().sink { _ in publishes += 1 }
        defer { observation.cancel() }
        // Forcing the outer UIScrollView beyond its legal range on a nested
        // page can produce a blank screenshot despite a positive DOM hit test.
        let travel = try await web.callAsyncJavaScript("""
            let node = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
            while (node && node !== document.body && node !== document.documentElement) {
                if (node.scrollHeight > node.clientHeight &&
                    ['auto', 'scroll'].includes(getComputedStyle(node).overflowY)) {
                    const before = node.scrollTop;
                    node.scrollBy({top:90,behavior:'instant'});
                    await new Promise(resolve => setTimeout(resolve, 300));
                    if (node.scrollTop > before) return node.scrollTop - before;
                }
                node = node.parentElement;
            }
            const before = scrollY;
            window.scrollBy({top:90,behavior:'instant'});
            await new Promise(resolve => setTimeout(resolve, 300));
            return scrollY - before;
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertGreaterThan(try XCTUnwrap(travel as? Double), 0, "Exercise a real scrollable region")
        try await Task.sleep(for: .milliseconds(500))
        try await check("scrolled")
        // A real swipe reaches the outer scroll limit, which can differ
        // from the document edge reached by DOM scrollTo.
        let scroll = web.scrollView
        func scrollToEnd() async throws {
            let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: end), animated: false)
            try await Task.sleep(for: .milliseconds(450))
        }
        if UIDevice.current.userInterfaceIdiom == .phone, !model.pageFitsViewport,
           scroll.contentSize.height > scroll.bounds.height {
            XCTAssertEqual(scroll.contentInset.bottom, web.obscuredContentInsets.bottom, accuracy: 1)
            try await scrollToEnd()
            try await check("bottom")
            XCTAssertNil(model.pageEndBackdropColor)
        }
        if !live {
            XCTAssertEqual(publishes, 0)
            _ = try await web.evaluateJavaScript("window.bar=document.querySelector('nav');bar.querySelector('a').click();bar.remove();true")
            try await wait(model, for: "window.tapped===true")
            for _ in 0..<60 where model.pinnedFooter != nil { try await Task.sleep(for: .milliseconds(30)) }
            XCTAssertNil(model.pinnedFooter)
            if UIDevice.current.userInterfaceIdiom == .phone {
                // Neither hiding nor revealing a bar at the end of the
                // document should change the scroll limit.
                try await scrollToEnd()
                let endOffset = scroll.contentOffset.y
                XCTAssertEqual(scroll.contentInset.bottom, web.obscuredContentInsets.bottom, accuracy: 1)
                _ = try await web.evaluateJavaScript("document.body.append(bar);window.dispatchEvent(new Event('transitionend'));true")
                for _ in 0..<60 where model.pinnedFooter == nil {
                    try await Task.sleep(for: .milliseconds(30))
                }
                try await Task.sleep(for: .milliseconds(300))
                try await check("restored")
                XCTAssertEqual(scroll.contentOffset.y, endOffset, accuracy: 1)
                XCTAssertEqual(scroll.contentInset.bottom, web.obscuredContentInsets.bottom, accuracy: 1)
                XCTAssertNil(model.pageEndBackdropColor)
            }
        }
    }

    func testPinnedReaderControlsKeepArtworkBehindBrowserToolbar() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Native obscured content insets require iOS 26") }
        let url = try XCTUnwrap(URL(string: "https://reader.example/chapter/332"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let model = WebViewModel(), library = try LibraryStore(inMemory: true)
        model.updateCurrentURL(url)
        window.rootViewController = UIHostingController(rootView: VStack(spacing: 0) {
            Color(uiColor: .systemBackground).frame(height: 44)
            WebViewContainer(webViewModel: model, bookmarkViewModel: BookmarkViewModel(), isFullscreen: .constant(false))
                .environmentObject(SearchViewModel()).environment(\.managedObjectContext, library.mainContext)
        })
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        let fullSize = web.bounds.size
        web.loadHTMLString("""
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body{margin:0;background:black}
        #art{height:250vh;background:#b34324}
        #art::after{content:"";position:absolute;top:\(fullSize.height - 42)px;left:0;right:0;height:90px;background:#2167df}
        nav{position:fixed;top:\(fullSize.height - 50)px;bottom:0;left:8px;right:8px;height:46px}
        </style><main id="art"></main>
        <nav><button>Previous chapter</button><button>Next chapter</button></nav>
        """, baseURL: url)
        try await wait(model, for: "!!document.getElementById('art') && document.readyState === 'complete'")
        let clearance = fullSize.height - BrowserChromeLayout.bottomToolbarHeight(isActiveTab: true, isFullscreen: false)
            - BrowserChromeLayout.pageContentClearance
        try await wait(model, for: "document.querySelector('nav').getBoundingClientRect().bottom <= \(clearance + 1)",
                       zoomElement: "nav")
        XCTAssertEqual(web.bounds.size, fullSize)
        XCTAssertFalse(model.requiresPlayerViewportInset)
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertEqual(web.obscuredContentInsets.bottom, fullSize.height - clearance, accuracy: 1)
        }

        let strip = CGRect(x: 20, y: fullSize.height - 24, width: 160, height: 12)
        let colors = await WebPageEdgeSampler.captureStrip(strip, in: web, base: .black)
        // Color the covered strip differently from the sampled edge above it.
        XCTAssertGreaterThan(WebPageEdgePalette.dominant(try XCTUnwrap(colors)).blue, 0.7)
    }

    func testFittedVideoFillsToolbarBackgroundWithoutCoveringControls() async throws {
        try await verifyFittedVideo(zoom: 1)
    }

    func testSavedZoomKeepsFittedVideoControlsTappable() async throws {
        try await verifyFittedVideo(zoom: 1.05)
    }

    private func verifyFittedVideo(zoom: Double) async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Fitted video viewport") }
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <style>body{margin:0}main{position:relative;height:100vh;background:black}
        button{position:absolute;bottom:0;left:0;width:100%;height:32px}</style>
        <main><button>Player control</button></main>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/player": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let model = try makeWebLayoutModel(for: root, zoom: zoom), library = try LibraryStore(inMemory: true)
        window.overrideUserInterfaceStyle = .light
        window.backgroundColor = .white
        window.rootViewController = UIHostingController(rootView:
            ZoomPage(chrome: ZoomChromeState(), model: model, topClearance: 120)
                .environment(\.managedObjectContext, library.mainContext).ignoresSafeArea())
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("player"))
        try await wait(model, for: "!!document.querySelector('button') && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        model.hasBottomVideoControls = true
        for _ in 0..<100 {
            if model.pageFitsViewport, web.obscuredContentInsets.bottom == 0,
               web.convert(web.bounds, to: window).maxY < window.bounds.maxY - 40 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(model.pageZoom, CGFloat(zoom), accuracy: 0.001)
        XCTAssertTrue(model.pageFitsViewport, "Viewport \(web.bounds), content \(web.scrollView.contentSize)")
        XCTAssertEqual(web.scrollView.adjustedContentInset.bottom, 0)
        XCTAssertLessThan(web.convert(web.bounds, to: window).maxY, window.bounds.maxY - 40)
        // WebKit applies the new CSS viewport in its web process after UIKit
        // has resized the native view. Verify hit testing at the final size.
        try await wait(model, for: "document.elementFromPoint(innerWidth/2,innerHeight-8) === document.querySelector('button')",
                       zoomElement: "main")
        let strip = CGRect(x: 0, y: window.bounds.maxY - 10, width: window.bounds.width, height: 8)
        let image = UIGraphicsImageRenderer(bounds: strip).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let colors = try XCTUnwrap(WebPageEdgePalette.edgeColors(image, base: .white))
        XCTAssertLessThan(WebPageEdgePalette.dominant(colors).luminance, 0.1,
                          "The space reserved below a fitted player must not show the light window background")
    }

    func testScrollingFeedVideoDoesNotChangeThePageViewport() async throws {
        guard #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("Native phone viewport")
        }
        // A virtualized timeline positions entire posts absolutely. The post
        // can reach the bottom edge even though its video is an inline player.
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <style>
        body{margin:0;height:4000px}
        header,nav{position:fixed;left:0;right:0;height:48px;z-index:1}
        header{top:0}nav{bottom:0}
        article{position:absolute;top:0;width:100%;transform:translateY(900px)}
        video{width:90%;height:230px;position:absolute;bottom:36px}
        </style>
        <header>Timeline</header><article>Feed item<video playsinline controls></video>
        <button style="position:absolute;bottom:0;right:0;height:30px">Play</button></article>
        <nav><button>Home</button></nav>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/feed": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel(), library = try LibraryStore(inMemory: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ZoomPage(chrome: ZoomChromeState(), model: model, topClearance: 96)
            .environment(\.managedObjectContext, library.mainContext).ignoresSafeArea())
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("feed"))
        // The post starts below the fold in landscape. The tools are created
        // lazily on intersection, after we scroll the video into view.
        try await wait(model, for: "!!document.querySelector('video[data-soulo-media-id]') && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        let height = try await web.evaluateJavaScript("innerHeight")
        let viewport = try XCTUnwrap(height as? CGFloat)
        _ = try await web.evaluateJavaScript("document.querySelector('article').style.height=innerHeight*.70+'px'; true")
        var playerChanges = [Bool]()
        let observation = model.$hasBottomVideoControls.dropFirst().sink { playerChanges.append($0) }
        defer { observation.cancel() }
        for fraction in [0.28, 0.34, 0.25] {
            let offset = 900 - viewport * fraction - 96
            web.scrollView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            try await wait(model, for: "!!document.querySelector('[data-soulo-video-rotate]')")
            try await Task.sleep(for: .milliseconds(450))
            XCTAssertEqual(web.scrollView.contentOffset.y, offset, accuracy: 1)
            XCTAssertEqual(web.obscuredContentInsets.top, 96)
            let offsetStyle = try await web.evaluateJavaScript("document.querySelector('article button').style.translate")
            XCTAssertEqual(offsetStyle as? String, "")
        }
        XCTAssertTrue(playerChanges.isEmpty, "A scrolling post changed the player viewport: \(playerChanges)")
        XCTAssertFalse(model.requiresPlayerViewportInset)
    }

    func testViewportPlayerKeepsProgressAboveToolbarOnAnyHost() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Compare the video viewport with native obscured insets") }
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:0} video{display:block;width:100%;height:100%}</style>
        <main style="position:absolute;top:0;width:100%;height:100vh">
          <video playsinline></video>
          <div id="progress" style="position:absolute;bottom:0;height:12px;width:100%">Progress</div>
        </main>
        """
        let urls = try ["https://player.example/watch", "https://embed.example/watch"].map {
            try XCTUnwrap(URL(string: $0))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let model = WebViewModel(), library = try LibraryStore(inMemory: true)
        model.updateCurrentURL(urls[0])
        window.rootViewController = UIHostingController(rootView: WebViewContainer(
            webViewModel: model, bookmarkViewModel: BookmarkViewModel(), isFullscreen: .constant(false))
            .environmentObject(SearchViewModel()).environment(\.managedObjectContext, library.mainContext))
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        let initialHeight = web.bounds.height
        for url in urls {
            web.loadHTMLString(html, baseURL: url)
            try await wait(model, for: "location.href === '\(url.absoluteString)' && !!document.getElementById('progress')")
            var overlap: CGFloat = .infinity
            var avoidsToolbar = false
            var details = ""
            for _ in 0..<20 {
                let result = try await web.evaluateJavaScript("""
                [document.getElementById('progress').getBoundingClientRect().bottom,
                 visualViewport.width, visualViewport.height, visualViewport.offsetTop, visualViewport.scale,
                 innerHeight, document.hidden ? 1 : 0]
                """)
                let geometry = try XCTUnwrap(result as? [Double])
                guard web.bounds.width > 0 else { throw ReadingToolError.invalid }
                let cssScale = CGFloat(geometry[1]) / web.bounds.width
                let inset = web.obscuredContentInsets.bottom
                let clearBottom = CGFloat(geometry[3]) + (web.bounds.height - inset) * cssScale
                overlap = CGFloat(geometry[0]) - clearBottom
                avoidsToolbar = inset > 0 || initialHeight - web.bounds.height > 30
                if overlap <= 2, avoidsToolbar { break }
                details = "\(url) \(geometry) bounds=\(web.bounds) inset=\(inset) video=\(model.hasBottomVideoControls) fallback=\(model.requiresPlayerViewportInset)"
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(avoidsToolbar, details)
            XCTAssertLessThanOrEqual(overlap, 2, details)
        }
    }

    func testVideoClearancePreservesNativeBackSwipeSnapshot() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Native obscured content insets require iOS 26") }
        let server = try BrowsingHTTPFixture()
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let library = try LibraryStore(inMemory: true)
        window.rootViewController = UIHostingController(rootView:
            WebViewContainer(webViewModel: model, bookmarkViewModel: BookmarkViewModel(),
                             isFullscreen: .constant(false))
                .environmentObject(SearchViewModel()).environment(\.managedObjectContext, library.mainContext))
        window.makeKeyAndVisible()
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("history-without-video"))
        try await wait(model, for: "!!document.getElementById('history-source') && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        try await Task.sleep(for: .milliseconds(400))
        let resultsSize = web.bounds.size
        let resultsBottomInset = web.obscuredContentInsets.bottom
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertGreaterThan(resultsBottomInset, 0, "Use native clearance before navigating to a player")
        } else {
            XCTAssertEqual(resultsBottomInset, 0, "A centered tablet toolbar must leave the sides usable")
        }
        var destination = URLComponents(url: root.appendingPathComponent("destination"), resolvingAgainstBaseURL: false)!
        destination.host = "localhost"
        model.loadURL(try XCTUnwrap(destination.url))
        try await wait(model, for: "!!document.getElementById('destination') && document.readyState === 'complete'")
        model.hasBottomVideoControls = true
        try await Task.sleep(for: .milliseconds(400))
        window.layoutIfNeeded()
        XCTAssertEqual(web.bounds.size, resultsSize,
                       "WebKit rejects the previous page's swipe image when the live view changes size")
        XCTAssertGreaterThan(web.obscuredContentInsets.bottom, 0,
                             "Video controls must still avoid the floating toolbar")
        _ = try await web.evaluateJavaScript("""
        document.body.insertAdjacentHTML('beforeend',
          '<div id="video-controls" style="position:fixed;bottom:0;left:0;right:0;height:32px">Controls</div>'); null
        """)
        try await Task.sleep(for: .milliseconds(150))
        let controlsBottom = try await web.evaluateJavaScript("document.getElementById('video-controls').getBoundingClientRect().bottom")
        XCTAssertLessThanOrEqual(try XCTUnwrap(controlsBottom as? Double),
                                 web.bounds.height - web.obscuredContentInsets.bottom + 1,
                                 "Fixed player controls must remain above the bottom chrome")

        XCTAssertTrue(try invokeSwipeHook("_beginBackSwipeForTesting", on: web))
        func snapshotLayer(in layer: CALayer) -> CALayer? {
            if layer.name == "SwipeSnapshot" { return layer }
            return layer.sublayers?.compactMap { snapshotLayer(in: $0) }.first
        }
        let preview = try XCTUnwrap(snapshotLayer(in: window.layer))
        XCTAssertNotNil(preview.contents, "The revealed side must contain the previous page, not a blank background")
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        })
        attachment.name = "native-back-swipe-preview"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertTrue(try invokeSwipeHook("_completeBackSwipeForTesting", on: web))
        try await wait(model, for: "!!document.getElementById('history-source')")
        XCTAssertEqual(server.requests.filter { $0.path == "/history-without-video" }.count, 1)
        XCTAssertEqual(web.bounds.size, resultsSize)
        XCTAssertEqual(web.obscuredContentInsets.bottom, resultsBottomInset)
    }

    func testRepeatedWebKitStateDoesNotRepublishIdenticalValues() {
        let model=WebViewModel(),url=URL(string:"https://fixture.example/")!
        model.updateLoading(false);model.updateCurrentURL(url);model.updateTitle("Fixture")
        model.markPageContentVisible()
        var events=0
        let observer=model.objectWillChange.sink { events += 1 }
        defer {observer.cancel()}
        for _ in 0..<5 {
            model.updateProgress(1);model.updateLoading(false)
            model.updateCanGoBack(false);model.updateCanGoForward(false)
            model.updateTitle("Fixture");model.updateCurrentURL(url)
            model.markPageContentVisible()
        }
        XCTAssertEqual(events,0,"Unchanged WebKit notifications must not invalidate the entire browser UI")
        model.updateLoading(true);model.updateProgress(0.4)
        model.updateCanGoBack(true);model.updateTitle("Changed")
        let next = URL(string:"https://fixture.example/next")!
        model.updateCurrentURL(next)
        XCTAssertEqual(model.currentURL, next)
        XCTAssertEqual(model.committedPageURL, next)
        XCTAssertEqual(events,6,"Current and committed addresses both publish their changes")
        let revision=model.pageRevision
        model.pageDidFinishLoading();model.pageDidFinishLoading()
        XCTAssertEqual(model.pageRevision,revision+2,"Same-URL reloads still have distinct navigation revisions")
    }

    func testLoadingNormalizationRunsEvenWhenTheInputIsUnchanged() {
        let model=WebViewModel()
        model.estimatedProgress=0.2;model.showSnapshotWhileRestoring=true
        model.updateLoading(false)
        XCTAssertEqual(model.estimatedProgress,1)
        XCTAssertFalse(model.showSnapshotWhileRestoring)
        model.isLoading=true
        model.updateProgress(1)
        XCTAssertFalse(model.isLoading,"A completed progress value must still end loading")
    }

    func testFilteringPreferenceUsesUserDefaultsBooleanSemantics() {
        let name="AdFilteringPreference-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:name)!
        defer {defaults.removePersistentDomain(forName:name)}
        XCTAssertTrue(AdBlockSettingsService.filteringEnabled(in:defaults))
        for value in [false, "NO", "false", 0] as [Any] {
            defaults.set(value,forKey:"ad_block_enabled")
            XCTAssertFalse(AdBlockSettingsService.filteringEnabled(in:defaults))
        }
        for value in [true, "YES", "true", 1] as [Any] {
            defaults.set(value,forKey:"ad_block_enabled")
            XCTAssertTrue(AdBlockSettingsService.filteringEnabled(in:defaults))
        }
    }

    func testRepeatedRequestStillClearsFailureWithoutDuplicateNotifications() {
        let model=WebViewModel(),url=URL(string:"https://fixture.example/")!
        model.setError("Failure",failingURL:url)
        model.recordNavigationRequest(url)
        XCTAssertNil(model.errorMessage);XCTAssertNil(model.failedNavigationURL)
        XCTAssertEqual(model.requestedNavigationURL,url)
        var events=0
        let observer=model.objectWillChange.sink { events += 1 }
        defer {observer.cancel()}
        model.recordNavigationRequest(url);model.recordNavigationRequest(url)
        XCTAssertEqual(events,0)
    }

    func testUnchangedAppearanceDoesNotRereadInstalledScriptSources() {
        let appearance = WebAppearanceService.shared
        let saved = (appearance.forceDarkPages, appearance.reducePageMotion, appearance.underlineLinks)
        defer {
            appearance.forceDarkPages = saved.0
            appearance.reducePageMotion = saved.1
            appearance.underlineLinks = saved.2
        }
        appearance.forceDarkPages = false
        appearance.reducePageMotion = false
        appearance.underlineLinks = false
        let web = WKWebView()
        let controller = web.configuration.userContentController
        let scripts = (0..<3).map { index in
            SourceReadCountingUserScript(source: "// foreign \(index)\n" + String(repeating: " ", count: 65_536),
                                         injectionTime: .atDocumentStart, forMainFrameOnly: true)
        }
        scripts.forEach(controller.addUserScript)
        appearance.apply(to: web)
        let initialReads = scripts.map(\.sourceReads)
        let started = ContinuousClock.now
        for _ in 0..<100 { appearance.apply(to: web) }
        print("APPEARANCE_REPEATED_UPDATES|\(started.duration(to: .now))")
        XCTAssertEqual(scripts.map(\.sourceReads), initialReads,
                       "Unchanged updates must not reread every installed script's source")
        XCTAssertEqual(controller.userScripts.map(ObjectIdentifier.init), scripts.map(ObjectIdentifier.init))
    }

    func testAppearanceRepairsChangedScriptListAndPreservesForeignScripts() async throws {
        let appearance = WebAppearanceService.shared
        let saved = (appearance.forceDarkPages, appearance.reducePageMotion, appearance.underlineLinks)
        defer {
            appearance.forceDarkPages = saved.0
            appearance.reducePageMotion = saved.1
            appearance.underlineLinks = saved.2
        }
        appearance.forceDarkPages = false
        appearance.reducePageMotion = true
        appearance.underlineLinks = false
        let web = WKWebView()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene), host = UIViewController()
        host.view = web
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            web.stopLoading(); window.isHidden = true; window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        web.loadHTMLString("<html><body id='first'>First document</body></html>", baseURL: nil)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('first') && document.readyState === 'complete'")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let controller = web.configuration.userContentController
        let foreign = (0..<2).map { index in
            WKUserScript(source: "window.foreign\(index)=true", injectionTime: .atDocumentStart, forMainFrameOnly: true)
        }
        foreign.forEach(controller.addUserScript)
        appearance.apply(to: web)
        let original = try XCTUnwrap(controller.userScripts.first { $0.source.hasPrefix(WebAppearanceService.scriptPrefix) })
        let expectedSource = original.source
        controller.removeAllUserScripts()
        foreign.forEach(controller.addUserScript)
        controller.addUserScript(WKUserScript(source: WebAppearanceService.scriptPrefix + "window.obsoleteAppearance=true",
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // The array count is unchanged, but another feature replaced its contents.
        appearance.apply(to: web)
        XCTAssertTrue(controller.userScripts[0] === foreign[0])
        XCTAssertTrue(controller.userScripts[1] === foreign[1])
        XCTAssertEqual(controller.userScripts.count, 3)
        XCTAssertEqual(controller.userScripts[2].source, expectedSource)
        web.loadHTMLString("<html><body id='next'>Next document</body></html>", baseURL: nil)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('next') && document.readyState === 'complete' && !!document.getElementById('soulo-reduce-motion-style')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let hasMotionStyle = try await web.evaluateJavaScript("!!document.getElementById('soulo-reduce-motion-style') && window.foreign0 && window.foreign1")
        XCTAssertEqual(hasMotionStyle as? Bool, true, "Repaired scripts must also run in future documents")
        appearance.reducePageMotion = false
        appearance.apply(to: web)
        XCTAssertEqual(controller.userScripts.map(ObjectIdentifier.init), foreign.map(ObjectIdentifier.init))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!document.getElementById('soulo-reduce-motion-style')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let removedStyle = try await web.evaluateJavaScript("!document.getElementById('soulo-reduce-motion-style')")
        XCTAssertEqual(removedStyle as? Bool, true)
    }

    func testCrossSiteCachedMediaDoesNotReloadItsSources() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        let content = web.configuration.userContentController
        let scripts = content.userScripts.map { $0 }
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(source: """
        globalThis.__qaMediaLoadCalls=0;
        const originalMediaLoad=HTMLMediaElement.prototype.load;
        HTMLMediaElement.prototype.load=function(){
            globalThis.__qaMediaLoadCalls++;
            return originalMediaLoad.apply(this,arguments);
        };
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebMediaSession.world))
        scripts.forEach(content.addUserScript)
        model.loadURL(root.appendingPathComponent("history-with-video"))
        try await wait(model, for: "window.historyShows?.length === 1 && document.readyState === 'complete'")
        let before = server.requests.filter { $0.path == "/clip.mp4" }.count
        var crossSite = URLComponents(url: root.appendingPathComponent("destination"), resolvingAgainstBaseURL: false)!
        crossSite.host = "localhost"
        model.loadURL(try XCTUnwrap(crossSite.url))
        try await wait(model, for: "!!document.getElementById('destination') && document.readyState === 'complete'")
        model.goBack()
        try await wait(model, for: "!!document.getElementById('history-source') && historyShows.at(-1) === true")
        try await Task.sleep(for: .milliseconds(350))
        let src = try await web.evaluateJavaScript("document.querySelector('video').getAttribute('src')") as? String
        XCTAssertEqual(src, "/clip.mp4")
        XCTAssertEqual(server.requests.filter { $0.path == "/history-with-video" }.count, 1)
        XCTAssertEqual(server.requests.filter { $0.path == "/clip.mp4" }.count, before,
                       "Returning to a cached document must not restart media loading")
        let reloads = try await web.evaluateCompatibleJavaScript("globalThis.__qaMediaLoadCalls", in: nil, contentWorld: WebMediaSession.world)
        XCTAssertEqual(reloads as? Int, 0, "A retained player must not be torn down and reconstructed")
    }

    private var saved: [String: Any] = [:]
    private let keys = ["privacy_gpc_enabled", "privacy_gpc_header_enabled_sites", "privacy_cookie_banner_enabled", "soulo_privacy_disabled_hosts",
                        "privacy_https_upgrade_enabled", "privacy_strip_tracking_parameters", "is_incognito", "ad_block_enabled",
                        "soulo_ad_block_subscription_rules", "soulo_ad_block_allowlisted_hosts", BrowserDomainNavigationPolicy.preferenceKey,
                        BuiltInAdRuleStore.storageKey, BuiltInAdRuleStore.versionKey, BrowserPullAction.preferenceKey]
    private var savedTemporaryHosts: [String] = []

    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        for key in keys { saved[key] = defaults.object(forKey: key) }
        defaults.set(try? JSONEncoder().encode(ParsedAdBlockRules.empty), forKey: "soulo_ad_block_subscription_rules")
        defaults.set(true, forKey: "privacy_gpc_enabled")
        defaults.set(false, forKey: "privacy_cookie_banner_enabled")
        defaults.set([], forKey: "soulo_privacy_disabled_hosts")
        defaults.set(["127.0.0.1"], forKey: "privacy_gpc_header_enabled_sites")
        defaults.set(false, forKey: "privacy_https_upgrade_enabled")
        defaults.set(false, forKey: "privacy_strip_tracking_parameters")
        defaults.set(true, forKey: "is_incognito")
        defaults.set(true, forKey: "ad_block_enabled")
        defaults.set([], forKey: "soulo_ad_block_allowlisted_hosts")
        defaults.set(false, forKey: BrowserDomainNavigationPolicy.preferenceKey)
        defaults.removeObject(forKey: BrowserPullAction.preferenceKey)
        savedTemporaryHosts = AdBlockSettingsService.shared.temporaryAllowlistedHosts
        AdBlockSettingsService.shared.clearTemporaryExceptions()
        AdBlockSettingsService.shared.reloadFromDefaults()
        defaults.removeObject(forKey: BuiltInAdRuleStore.storageKey)
        defaults.removeObject(forKey: BuiltInAdRuleStore.versionKey)
        // These regression fixtures drive navigation with synthetic JavaScript.
    }

    override func tearDown() {
        for key in keys { UserDefaults.standard.set(saved[key], forKey: key) }
        AdBlockSettingsService.shared.clearTemporaryExceptions()
        AdBlockSettingsService.shared.reloadFromDefaults()
        savedTemporaryHosts.forEach { AdBlockSettingsService.shared.temporarilyDisableFiltering(for: $0) }
        saved.removeAll()
        super.tearDown()
    }

    func testRepeatedAutomaticRequestsKeepOneConfirmationAndContinueLatestRequest() async throws {
        try await verifyRepeatedAutomaticRequests(allowed: true)
    }

    func testRepeatedAutomaticRequestsCanBeCancelledWithoutLeavingTheSourcePage() async throws {
        try await verifyRepeatedAutomaticRequests(allowed: false)
    }

    private func verifyRepeatedAutomaticRequests(allowed: Bool) async throws {
        let defaults = UserDefaults.standard
        let keys = [BrowserDomainNavigationPolicy.preferenceKey, BrowserDomainNavigationPolicy.allowlistKey]
        let old = keys.map { defaults.object(forKey:$0) }
        defer { for (key,value) in zip(keys,old) { defaults.set(value,forKey:key) } }
        defaults.set(true,forKey:BrowserDomainNavigationPolicy.preferenceKey)
        defaults.set([],forKey:BrowserDomainNavigationPolicy.allowlistKey)
        defaults.set(false,forKey:"ad_block_enabled")
        let html = """
        <h1 id="origin">Automatic retry source</h1><script>
        window.startBurst=()=>{
          let attempts=0;
          const target='__SOULO_DESTINATION__';
          const timer=setInterval(()=>{location.href=target;if(++attempts===6)clearInterval(timer)},80);
        };
        </script>
        """
        let server=try DownloadPlaybackHTTPFixture(files:["/origin.html":Data(html.utf8),"/chosen.html":Data("<h1 id='chosen'>Confirmed retry destination</h1>".utf8)])
        let root=try await server.start();defer { server.stop() }
        let model=WebViewModel(),(window,previous)=try host(model)
        defer { close(model,window,previous) }
        // Keep the two HTTP origins distinct without depending on the Mac's
        // PAC/DNS configuration for a second loopback address.
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
        let source = URL(string: "http://soulo-source.invalid/origin.html")!
        model.webView?.loadHTMLString(html.replacingOccurrences(of: "__SOULO_DESTINATION__", with: root.appendingPathComponent("chosen.html").absoluteString), baseURL: source)
        try await wait(model,for:"!!document.getElementById('origin')")
        let web=try XCTUnwrap(model.webView)
        XCTAssertEqual(web.url, source)
        var prompts:[UUID]=[]
        let observation=model.$domainNavigationConfirmation.compactMap { $0?.id }.sink { prompts.append($0) }
        defer { observation.cancel() }
        _ = try await web.evaluateJavaScript("startBurst();true")
        for _ in 0..<100 where model.domainNavigationConfirmation == nil { try await Task.sleep(for:.milliseconds(20)) }
        let confirmation=try XCTUnwrap(model.domainNavigationConfirmation)
        try await Task.sleep(for:.milliseconds(700))
        XCTAssertEqual(prompts,[confirmation.id],"Repeated requests must not dismiss and recreate the same prompt")
        XCTAssertNil(model.errorMessage,"Blocked retries must not turn the source page into a load failure")
        model.resolveDomainNavigationConfirmation(id:confirmation.id,allowed:allowed)
        try await wait(model,for: allowed ? "!!document.getElementById('chosen')" : "!!document.getElementById('origin')")
        if !allowed {
            let destination = root.appendingPathComponent("chosen.html")
            _ = try await web.callAsyncJavaScript("setTimeout(() => { location.href = destination; }, 100); return true;",
                arguments: ["destination": destination.absoluteString], in: nil, contentWorld: .page)
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertFalse(server.receivedRequests.contains { $0.path == "/chosen.html" })
            XCTAssertEqual(web.url, source)
        }
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.domainNavigationConfirmation)
        XCTAssertEqual(prompts,[confirmation.id],"The pending prompt must resolve once")
        if !allowed {
            model.loadURL(root.appendingPathComponent("chosen.html"))
            try await wait(model, for: "!!document.getElementById('chosen')")
        }
    }

    func testConfirmedPostKeepsConsentThroughServerRedirects() async throws {
        let defaults=UserDefaults.standard
        let keys=[BrowserDomainNavigationPolicy.preferenceKey,BrowserDomainNavigationPolicy.allowlistKey]
        let old=keys.map { defaults.object(forKey:$0) }
        defer { for (key,value) in zip(keys,old) { defaults.set(value,forKey:key) } }
        defaults.set(true,forKey:BrowserDomainNavigationPolicy.preferenceKey)
        defaults.set([],forKey:BrowserDomainNavigationPolicy.allowlistKey)
        defaults.set(false,forKey:"ad_block_enabled")
        let html="<form id='f' method='post'><input name='payload' value='once'></form><script>f.action=location.origin.replace('127.0.0.1','localhost')+'/submit';</script>"
        // Keep three reachable hosts: IPv4 loopback, localhost, IPv6 loopback.
        // An unconfigured 127.0.0.2 alias times out on this Mac.
        let server=try DownloadPlaybackHTTPFixture(files:["/origin.html":Data(html.utf8),"/chosen.html":Data("<h1 id='chosen'>Confirmed redirect destination</h1>".utf8)],redirects:["/submit":(host:"[::1]",path:"/chosen.html")])
        let root=try await server.start();defer { server.stop() }
        let model=WebViewModel(),(window,previous)=try host(model)
        defer { close(model,window,previous) }
        model.loadURL(root.appendingPathComponent("origin.html"))
        try await wait(model,for:"!!document.getElementById('f')")
        let web=try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("f.submit()")
        for _ in 0..<100 where model.domainNavigationConfirmation == nil { try await Task.sleep(for:.milliseconds(20)) }
        let confirmation=try XCTUnwrap(model.domainNavigationConfirmation)
        XCTAssertEqual(confirmation.originalRequest?.httpMethod,"POST")
        model.resolveDomainNavigationConfirmation(id:confirmation.id,allowed:true)
        // Consent must survive the actual redirect, including a cold proxy/DNS
        // lookup; four seconds can expire before WebKit receives the response.
        for _ in 0..<1200 {
            if model.domainNavigationConfirmation != nil { break }
            if (try? await web.evaluateJavaScript("!!document.getElementById('chosen')")) as? Bool == true { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        XCTAssertNil(model.domainNavigationConfirmation,"The approved navigation's HTTP redirects must not ask again")
        XCTAssertEqual(web.url?.host,"::1")
        let rendered = try await web.evaluateJavaScript("!!document.getElementById('chosen')") as? Bool
        XCTAssertEqual(rendered, true, "The redirect destination must render, not just update the address")
    }

    func testPlainWebKitFormRedirectRendersWithTheHTTPFixture() async throws {
        let html = "<form id='f' method='post'><input name='payload' value='once'></form><script>f.action=location.origin.replace('127.0.0.1','localhost')+'/submit';</script>"
        let server = try DownloadPlaybackHTTPFixture(files: ["/origin.html": Data(html.utf8),
            "/chosen.html": Data("<h1 id='chosen'>Native redirect destination</h1>".utf8)],
            redirects: ["/submit": (host: "[::1]", path: "/chosen.html")])
        let root = try await server.start(); defer { server.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let controller = UIViewController(), configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if #available(iOS 17.0, *) { configuration.websiteDataStore.proxyConfigurations = [] }
        let web = WKWebView(frame: .zero, configuration: configuration)
        window.rootViewController = controller; window.makeKeyAndVisible()
        web.frame = controller.view.bounds; controller.view.addSubview(web)
        defer { web.stopLoading(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        web.load(URLRequest(url: root.appendingPathComponent("origin.html")))
        for _ in 0..<1200 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('f')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await web.evaluateJavaScript("f.submit()")
        for _ in 0..<1200 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('chosen')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let rendered = try await web.evaluateJavaScript("!!document.getElementById('chosen')") as? Bool
        XCTAssertEqual(rendered, true, "The native WebKit control must render with the same fixture")
    }

    func testPrivacyHandlingPreservesAccountSidebarAndRejectsActualCookieBanner() async throws {
        let model = WebViewModel()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        model.webView = web
        defer { model.releaseWebViewRuntime() }
        web.loadHTMLString("""
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>.overlay {position:fixed;left:0;top:0;width:280px;height:600px;z-index:200}</style>
        <button id="avatar" onclick="document.body.insertAdjacentHTML('beforeend', document.getElementById('drawerTemplate').innerHTML)">Account</button>
        <template id="drawerTemplate">
          <div id="drawer" role="dialog" class="overlay">
            <nav><a href="/profile">Profile</a><a href="/bookmarks">Bookmarks</a></nav>
            <div role="button">Settings and privacy</div>
            <footer><a href="/privacy">Privacy Policy</a><a href="/cookies">Cookie Policy</a></footer>
          </div>
          <aside id="chineseDrawer" class="overlay"><div role="button">设置与隐私</div></aside>
          <div id="consent-settings-menu" class="overlay"><a href="/reject-list" onclick="window.unrelatedClicks++;return false">Rejected requests</a><div>Settings and privacy</div></div>
        </template>
        <script>window.unrelatedClicks=0;window.rejectClicks=0;</script>
        """, baseURL: URL(string: "https://x.com/home"))
        try await wait(model, for: "!!document.getElementById('avatar')")
        _ = try await web.evaluateJavaScript(WebViewScripts.privacyProtection(gpcEnabled: true, cookieBannerHandling: true))
        _ = try await web.evaluateJavaScript("document.getElementById('avatar').click()")
        try await Task.sleep(for: .milliseconds(700))
        let visible = try await web.evaluateJavaScript("['drawer','chineseDrawer','consent-settings-menu'].map(id=>getComputedStyle(document.getElementById(id)).display !== 'none')")
        XCTAssertEqual(visible as? [Bool], [true, true, true], "Policy links and privacy settings must not turn an account menu into a cookie banner")
        let unrelatedClicks = try await web.evaluateJavaScript("window.unrelatedClicks") as? Int
        XCTAssertEqual(unrelatedClicks, 0, "A consent-like ID must not cause unrelated controls to be clicked")
        _ = try await web.evaluateJavaScript("""
          document.body.insertAdjacentHTML('beforeend', '<div id="cookie-banner" class="overlay" style="height:120px"><p>We use cookies to personalize content.</p><button onclick="window.rejectClicks++;this.parentElement.remove()">Reject optional cookies</button></div>');
        """)
        try await wait(model, for: "window.rejectClicks === 1")
        let drawerVisible = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('drawer')).display !== 'none'") as? Bool
        XCTAssertEqual(drawerVisible, true)
        _ = try await web.evaluateJavaScript("""
          document.body.insertAdjacentHTML('beforeend', '<div class="overlay" style="height:120px"><p>We use coo<b>kies</b> to personalize content.</p><button onclick="window.rejectClicks++;this.parentElement.remove()">Reject optional</button></div>');
        """)
        try await wait(model, for: "window.rejectClicks === 2")
    }

    func testGPCScriptRestoresOriginalPropertyWhenDisabledOrSiteBypassed() async throws {
        let model = WebViewModel()
        let web = WKWebView()
        model.webView = web
        defer { model.releaseWebViewRuntime() }
        web.loadHTMLString("<p id='ready'>Privacy fixture</p>", baseURL: URL(string: "https://example.com/article"))
        try await wait(model, for: "!!document.getElementById('ready')")
        for original in ["false", "undefined", "true"] {
            _ = try await web.evaluateJavaScript("delete navigator.globalPrivacyControl;" +
                (original == "undefined" ? "" : "Object.defineProperty(navigator,'globalPrivacyControl',{value:\(original),configurable:true,enumerable:true});") +
                "window.originalGPCDescriptor = Object.getOwnPropertyDescriptor(navigator,'globalPrivacyControl');")
            for bypass in [false, true] {
                _ = try await web.evaluateJavaScript(WebViewScripts.privacyProtection(gpcEnabled: true, cookieBannerHandling: false))
                let enabled = try await web.evaluateJavaScript("navigator.globalPrivacyControl === true")
                XCTAssertEqual(enabled as? Bool, true)
                _ = try await web.evaluateJavaScript(WebViewScripts.privacyProtection(gpcEnabled: bypass, cookieBannerHandling: false,
                    disabledHosts: bypass ? ["example.com"] : []))
                let restored = try await web.evaluateJavaScript("JSON.stringify(Object.getOwnPropertyDescriptor(navigator,'globalPrivacyControl')) === JSON.stringify(window.originalGPCDescriptor)")
                XCTAssertEqual(restored as? Bool, true, "Restore the original descriptor, including a browser-provided true value")
            }
        }
    }

    func testProtectionChangesReachLoadedAndFutureFramesWithoutReloading() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("iframe"))
        try await wait(model, for: "document.getElementById('frame')?.contentWindow.__souloPrivacyConfig?.gpcEnabled === true")
        let web = try XCTUnwrap(model.webView)
        try await wait(model, for: "document.getElementById('frame')?.contentWindow.__souloAdBlockConfig?.cosmeticEnabled === true")
        let scriptCount = web.configuration.userContentController.userScripts.count
        _ = try await web.evaluateJavaScript("window.retainedDocument = true")
        UserDefaults.standard.set(false, forKey: "privacy_gpc_enabled")
        UserDefaults.standard.set(true, forKey: "privacy_cookie_banner_enabled")
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        try await wait(model, for: "window.__souloPrivacyConfig?.gpcEnabled === false && navigator.globalPrivacyControl !== true")
        try await wait(model, for: "document.getElementById('frame').contentWindow.__souloPrivacyConfig?.gpcEnabled === false && document.getElementById('frame').contentWindow.navigator.globalPrivacyControl !== true")
        try await wait(model, for: "document.getElementById('frame').contentWindow.__souloAdBlockConfig?.cosmeticEnabled === false")
        _ = try await web.evaluateJavaScript("let frame=document.createElement('iframe');frame.id='late';frame.src='/child';document.body.appendChild(frame);true")
        try await wait(model, for: "document.getElementById('late').contentWindow.__souloPrivacyConfig?.gpcEnabled === false && document.getElementById('late').contentWindow.__souloPrivacyConfig?.cookieBannerHandling === true")
        UserDefaults.standard.set(true, forKey: "privacy_gpc_enabled")
        UserDefaults.standard.set(true, forKey: "ad_block_enabled")
        try await wait(model, for: "navigator.globalPrivacyControl === true && ['frame','late'].every(id => { const w=document.getElementById(id).contentWindow;return w.navigator.globalPrivacyControl === true && w.__souloAdBlockConfig?.cosmeticEnabled === true; })")
        XCTAssertEqual(web.configuration.userContentController.userScripts.count, scriptCount,
            "Settings changes must replace their own registration without accumulating scripts")
        let retained = try await web.evaluateJavaScript("window.retainedDocument === true")
        XCTAssertEqual(retained as? Bool, true)
        XCTAssertEqual(server.requests.filter { $0.path == "/iframe" }.count, 1)
    }

    func testGPCIsAvailableToFirstPageScriptAndStaticCookieBannerIsHandled() async throws {
        UserDefaults.standard.set(true, forKey: "privacy_cookie_banner_enabled")
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("privacy-early"))
        try await wait(model, for: "typeof window.rejectClicks === 'number' && document.readyState === 'complete'")
        let early = try await model.webView?.evaluateJavaScript("window.earlyGPC === true")
        XCTAssertEqual(early as? Bool, true, "Privacy signal must be set before the site's first script reads it")
        try await wait(model, for: "window.rejectClicks === 1")
    }

    func testPrivatePageMessagesCannotPersistDomainsAfterModeChanges() async throws {
        let domain = "private-\(UUID().uuidString.lowercased()).example"
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer {
            close(model, window, previous)
            PrivacyProtectionService.shared.resetSummary(for: domain)
            AdBlockSettingsService.shared.resetStats(for: domain)
        }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
        web.loadHTMLString("<main id='private-fixture'>Private page</main><aside id='float-bottom-ad'>Advertisement</aside>",
            baseURL: URL(string: "https://\(domain)/article"))
        try await wait(model, for: "!!document.getElementById('private-fixture') && getComputedStyle(document.getElementById('float-bottom-ad')).display === 'none'")
        // A queued message belongs to this temporary store even after the
        // global mode changes; checking the current preference alone is too late.
        UserDefaults.standard.set(false, forKey: "is_incognito")
        _ = try await web.evaluateJavaScript("""
            window.webkit.messageHandlers.souloAdBlocker.postMessage({host:'\(domain)',hiddenCount:7});
            window.webkit.messageHandlers.souloPrivacy.postMessage({host:'\(domain)',type:'cookieBanner',actionCount:3});
            true;
            """)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(PrivacyProtectionService.shared.summariesByHost[domain])
        XCTAssertEqual(AdBlockSettingsService.shared.hiddenElementCount(for: domain), 0)
    }

    func testTextSelectionPreservesEditableAndControlSubtrees() async throws {
        let web = WKWebView()
        web.loadHTMLString("""
        <p id="plain" style="-webkit-user-select:none;user-select:none">Copy this text</p>
        <button style="-webkit-user-select:none;user-select:none"><span id="buttonLabel">Action</span></button>
        <div contenteditable="" style="-webkit-user-select:all;user-select:all"><span id="editor">Editable</span></div>
        <div role="slider" style="-webkit-user-select:none;user-select:none"><span id="sliderLabel">Slider</span></div>
        """, baseURL: nil)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('editor')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        _ = try await web.evaluateCompatibleJavaScript(WebViewScripts.textSelection, in: nil, contentWorld: .defaultClient)
        let styles = try await web.evaluateJavaScript("['plain','buttonLabel','editor','sliderLabel'].map(id=>getComputedStyle(document.getElementById(id)).webkitUserSelect)")
        XCTAssertEqual(styles as? [String], ["text", "none", "all", "none"])
    }

    private func host(_ model: WebViewModel) throws -> (UIWindow, UIWindow?) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        window.makeKeyAndVisible()
        return (window, previous)
    }

    func testOversizedPageStatisticsAreIgnoredWhileNormalMessagesStillWork() async throws {
        UserDefaults.standard.set(false, forKey: "is_incognito")
        let host = "numeric-\(UUID().uuidString.lowercased()).example"
        let html = """
        <h1>Statistics fixture</h1><script>
        for (let i = 0; i < 2; i++) {
          window.webkit.messageHandlers.souloAdBlocker.postMessage({host:'\(host)',hiddenCount:2**62});
          window.webkit.messageHandlers.souloPrivacy.postMessage({host:'\(host)',type:'cookieBanner',actionCount:2**62});
        }
        window.webkit.messageHandlers.souloAdBlocker.postMessage({host:'\(host)',hiddenCount:3});
        window.webkit.messageHandlers.souloPrivacy.postMessage({host:'\(host)',type:'cookieBanner',actionCount:1});
        window.statisticsSent = true;
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/statistics": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try self.host(model)
        defer {
            close(model, window, previous)
            AdBlockSettingsService.shared.resetStats(for: host)
            PrivacyProtectionService.shared.resetSummary(for: host)
        }
        model.loadURL(root.appendingPathComponent("statistics"))
        try await wait(model, for: "window.statisticsSent === true")
        for _ in 0..<50 {
            if PrivacyProtectionService.shared.summary(for: host).cookieBannerActionCount == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(AdBlockSettingsService.shared.hiddenElementCount(for: host), 0)
        XCTAssertEqual(PrivacyProtectionService.shared.summary(for: host).hiddenElementCount, 0)
        XCTAssertEqual(PrivacyProtectionService.shared.summary(for: host).cookieBannerActionCount, 1)
    }

    func testInvalidBlankPageProbeCannotCrashOrReloadTheDocument() async throws {
        let html = """
        <h1 id="ready">Probe fixture</h1><script>
        window.loadInstance = Math.random().toString();
        Object.defineProperty(document.body, 'children', {get: () => ({length: 1e100})});
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/probe": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("probe"))
        try await wait(model, for: "typeof window.loadInstance === 'string' && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        let instance = try await web.evaluateJavaScript("window.loadInstance") as? String
        try await Task.sleep(for: .milliseconds(2200))
        let after = try await web.evaluateJavaScript("window.loadInstance") as? String
        XCTAssertNotNil(instance)
        XCTAssertEqual(after, instance)
        XCTAssertNil(model.errorMessage)
    }

    func testNewWindowWebLinkRoutesNativeTabAndKeepsSource() async throws {
        // This test drives a synthetic click. Exercise the external-app policy
        // independently of ad blocking, which correctly rejects untrusted popups.
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/page": Data("<a id='result' target='_blank' href='/next'>Video result</a>".utf8),
            "/next": Data("<h1 id='destination'>Destination</h1>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("page"))
        try await wait(model, for: "!!document.getElementById('result')")
        let web = try XCTUnwrap(model.webView)
        try await clickNewWindowLink("result", in: web, target: root.appendingPathComponent("next"))
        XCTAssertEqual(web.url?.path, "/page", "A new-window link must keep its source document intact")
        XCTAssertNil(model.errorMessage)
    }

    private func clickNewWindowLink(_ id: String, in web: WKWebView, target: URL) async throws {
        let defaults = UserDefaults.standard
        let key = BrowserLinkOpeningMode.preferenceKey
        let saved = defaults.object(forKey: key)
        defaults.set(BrowserLinkOpeningMode.website.rawValue, forKey: key)
        defer { defaults.set(saved, forKey: key) }
        let opened = expectation(description: "New-window link reaches the native tab router")
        let observer = NotificationCenter.default.addObserver(forName: .openInNewTab, object: nil, queue: .main) { note in
            guard note.userInfo?["url"] as? URL == target else { return }
            XCTAssertEqual((note.userInfo?["request"] as? URLRequest)?.url, target)
            opened.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        // A page-world synthetic click cannot manufacture trusted input. Use
        // the production isolated gesture message, keeping its real delegate.
        _ = try await web.callAsyncJavaScript("window.webkit.messageHandlers.souloNavigationGesture.postMessage({newTab:true,link:true,event:'click',destinations:[target]});",
            arguments: ["target": target.absoluteString], in: nil, contentWorld: BrowserNavigationGesture.world)
        try await Task.sleep(for: .milliseconds(100))
        _ = try await web.callAsyncJavaScript("document.getElementById(id).click();return true;", arguments: ["id": id], in: nil, contentWorld: .page)
        await fulfillment(of: [opened], timeout: 5)
    }

    private func close(_ model: WebViewModel, _ window: UIWindow, _ previous: UIWindow?) {
        window.isHidden = true
        window.rootViewController = nil
        model.releaseWebViewRuntime()
        previous?.makeKeyAndVisible()
    }

    private func wait(_ model: WebViewModel, for script: String, zoomElement: String? = nil) async throws {
        for _ in 0..<160 {
            if let web = model.webView,
               (try? await web.evaluateJavaScript(script)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        if let selector = zoomElement, let web = model.webView {
            let geometry = try? await web.evaluateJavaScript("""
                (() => {
                    const node = document.querySelector('\(selector)');
                    const r = node?.getBoundingClientRect();
                    const style = node && getComputedStyle(node);
                    return {width: innerWidth, height: innerHeight, viewport: [visualViewport.width, visualViewport.height],
                        zoom: getComputedStyle(document.documentElement).zoom, shell: r && [r.left,r.top,r.width,r.height],
                        overflow: style?.overflowY, video: !!node?.querySelector('video')};
                })()
                """)
            XCTFail("Zoom \(model.pageZoom), native \(web.pageZoom): \(String(describing: geometry))")
        }
        XCTFail("Page condition timed out: \(script), URL: \(String(describing: model.currentURL)), error: \(String(describing: model.errorMessage))")
        throw ReadingToolError.invalid
    }

    func testRestoringTallSnapshotKeepsPageAndToolbarInsideViewport() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel(), library = try LibraryStore(inMemory: true)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        model.snapshot = UIGraphicsImageRenderer(size: CGSize(width: 430, height: 1800), format: format).image { context in
            UIColor.systemGray5.setFill(); context.fill(CGRect(x: 0, y: 0, width: 430, height: 1800))
        }
        model.loadCachedURL(root.appendingPathComponent("unfinished-document"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { close(model, window, previous) }
        window.rootViewController = UIHostingController(rootView:
            VStack(spacing: 0) {
                Text("Platforms").frame(height: 48)
                WebViewContainer(webViewModel: model, bookmarkViewModel: BookmarkViewModel(),
                    isFullscreen: .constant(false), toolbarManuallyHiddenBinding: .constant(false))
            }
            .environmentObject(SearchViewModel())
            .environment(\.managedObjectContext, library.mainContext)
        )
        window.makeKeyAndVisible()
        try await wait(model, for: "document.body && document.body.getBoundingClientRect().height > 0")
        try await Task.sleep(for: .milliseconds(250))
        window.layoutIfNeeded()
        let web = try XCTUnwrap(model.webView)
        XCTAssertTrue(model.isLoading)
        XCTAssertTrue(model.showSnapshotWhileRestoring)
        let frame = web.convert(web.bounds, to: window)
        XCTAssertGreaterThanOrEqual(frame.minY, 0)
        XCTAssertLessThanOrEqual(frame.maxY, window.bounds.maxY + 1,
            "A tall snapshot must not move page controls below the screen")
        XCTAssertLessThanOrEqual(frame.height, window.bounds.height)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "restoring-tab-loading-toolbar"; attachment.lifetime = .keepAlways; add(attachment)
        // Stop must work even when a parser-blocking resource never completes.
        model.reload()
        for _ in 0..<40 {
            if !model.isLoading { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.showSnapshotWhileRestoring)
    }

    func testOldWrapperCleanupCannotDisconnectRemountedPage() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        web.loadHTMLString("<html><body><input id='draft' value='kept'></body></html>", baseURL: nil)
        try await wait(model, for: "!!document.getElementById('draft')")
        let old = try XCTUnwrap(web.navigationDelegate as? WebViewRepresentable.Coordinator)
        // Mount the retained view before dismantling the departing wrapper,
        // as an interrupted SwiftUI tab transition can do.
        let replacement = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        let replacementWindow = UIWindow(windowScene: try XCTUnwrap(window.windowScene))
        replacementWindow.rootViewController = replacement
        replacementWindow.makeKeyAndVisible()
        defer { replacementWindow.isHidden = true; replacementWindow.rootViewController = nil }
        for _ in 0..<40 {
            if web.navigationDelegate !== old { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let owner = try XCTUnwrap(web.navigationDelegate as? WebViewRepresentable.Coordinator)
        XCTAssertFalse(owner === old)
        WebViewRepresentable.dismantleUIView(web, coordinator: old)
        XCTAssertTrue(model.isWebViewRuntimeInstalled)
        model.beginPageNavigation()
        _ = try await web.evaluateCompatibleJavaScript(
            "window.webkit.messageHandlers.souloPageReady.postMessage({visible:true});true",
            in: nil, contentWorld: .defaultClient)
        for _ in 0..<40 {
            if model.hasVisibleContent { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(model.hasVisibleContent, "Old cleanup must not remove the new page's bridge")
        let draft = try await web.evaluateJavaScript("document.getElementById('draft').value")
        XCTAssertEqual(draft as? String, "kept")
        withExtendedLifetime(replacement) {}
    }

    func testWarmTintIsNativeAndDoesNotInstallDOMAppearanceScripts() async throws {
        let appearance = WebAppearanceService.shared
        let saved = (appearance.warmColorShift, appearance.forceDarkPages, appearance.reducePageMotion, appearance.underlineLinks)
        defer {
            appearance.warmColorShift = saved.0; appearance.forceDarkPages = saved.1
            appearance.reducePageMotion = saved.2; appearance.underlineLinks = saved.3
        }
        appearance.forceDarkPages = false; appearance.reducePageMotion = false; appearance.underlineLinks = false
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        web.loadHTMLString("<p id='warm-fixture'>Original page</p>", baseURL: URL(string: "https://example.com/article"))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('warm-fixture')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        appearance.warmColorShift = true
        appearance.apply(to: web, force: true)
        XCTAssertTrue(WebAppearanceService.hasWarmOverlay(on: web))
        XCTAssertEqual(web.subviews.filter { $0.accessibilityIdentifier == "browser.web.warmOverlay" }.count, 1)
        appearance.apply(to: web)
        XCTAssertEqual(web.subviews.filter { $0.accessibilityIdentifier == "browser.web.warmOverlay" }.count, 1)
        let untouched = try await web.evaluateJavaScript("!document.getElementById('soulo-warm-color-overlay') && typeof window.__souloApplyWebAppearance === 'undefined'")
        XCTAssertEqual(untouched as? Bool, true)
        XCTAssertTrue(web.configuration.userContentController.userScripts.isEmpty)
        appearance.warmColorShift = false
        appearance.apply(to: web)
        XCTAssertFalse(WebAppearanceService.hasWarmOverlay(on: web))
    }

    func testOrdinaryViewportUpdatesDoNotDispatchSyntheticPageEvents() async throws {
        let model = WebViewModel()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        model.webView = web
        defer { model.releaseWebViewRuntime() }
        web.loadHTMLString("<p id='viewport-fixture'>Viewport</p><script>window.syntheticEvents=0;['resize','orientationchange'].forEach(name=>addEventListener(name,e=>{if(!e.isTrusted)syntheticEvents++}));</script>",
            baseURL: URL(string: "https://example.com/article"))
        try await wait(model, for: "!!document.getElementById('viewport-fixture') && typeof syntheticEvents === 'number'")
        for _ in 0..<5 { model.applyPageZoom(to: web) }
        let unchanged = try await web.evaluateJavaScript("syntheticEvents === 0 && typeof window.__souloPageZoomWidthState === 'undefined'")
        XCTAssertEqual(unchanged as? Bool, true)
    }

    func testAppearanceUpdatesDoNotRescanAnUnchangedDocument() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        web.loadHTMLString("<html><body><p id='fixture' style='color:black;background:white'>Text</p></body></html>", baseURL: nil)
        try await wait(model, for: "!!document.getElementById('fixture') && document.readyState === 'complete'")
        let script = WebViewScripts.applyWebAppearance(forceDark: true,
            reduceMotion: false, underlineLinks: false)
        _ = try await web.evaluateJavaScript(script)
        _ = try await web.evaluateJavaScript("window.styleReads=0;const readStyle=window.getComputedStyle;window.getComputedStyle=(...args)=>{window.styleReads++;return readStyle(...args)};true")
        for _ in 0..<20 { _ = try await web.evaluateJavaScript(script) }
        let reads = try await web.evaluateJavaScript("window.styleReads")
        XCTAssertEqual(reads as? Int, 0, "Repeated progress updates must not scan the DOM again")
        _ = try await web.evaluateJavaScript("const p=document.createElement('p');p.id='added';p.style.cssText='color:black;background:white';document.body.append(p)")
        try await Task.sleep(for: .milliseconds(300))
        let color = try await web.evaluateJavaScript("document.getElementById('added').style.color")
        XCTAssertEqual(color as? String, "rgb(231, 231, 235)", "New content must still receive dark appearance")
        _ = try await web.evaluateJavaScript(WebViewScripts.applyWebAppearance(forceDark: false, reduceMotion: false, underlineLinks: false))
        let original = try await web.evaluateJavaScript("document.getElementById('fixture').style.color")
        XCTAssertEqual(original as? String, "black")
    }

    func testRemountReappliesPreferencesAfterUnobservedNavigation() async throws {
        let appearance = WebAppearanceService.shared
        let saved = appearance.reducePageMotion
        appearance.reducePageMotion = false
        defer { appearance.reducePageMotion = saved }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        web.loadHTMLString("<html><body id='first'>First</body></html>", baseURL: nil)
        try await wait(model, for: "!!document.getElementById('first') && document.readyState === 'complete'")
        appearance.reducePageMotion = true
        appearance.apply(to: web)
        try await wait(model, for: "!!document.getElementById('soulo-reduce-motion-style')")

        window.rootViewController = UIHostingController(rootView: Color.clear)
        for _ in 0..<100 {
            if !model.isWebViewRuntimeInstalled { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.isWebViewRuntimeInstalled)
        // Offscreen navigation may finish without any attached coordinator.
        web.navigationDelegate = nil
        web.loadHTMLString("<html><body id='second'>Second</body></html>", baseURL: nil)
        try await wait(model, for: "!!document.getElementById('second') && document.readyState === 'complete'")
        let staleStyle = try await web.evaluateJavaScript("!!document.getElementById('soulo-reduce-motion-style')")
        XCTAssertEqual(staleStyle as? Bool, true, "New documents must receive current appearance preferences even without a coordinator")

        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        try await wait(model, for: "!!document.getElementById('soulo-reduce-motion-style')")
        XCTAssertTrue(model.webView === web)
    }

    func testDarkReaderRechecksReusedChapterAndRestoresLatestSiteColors() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        web.loadHTMLString("""
            <style>
              #reader { background: #fff; color: #222 }
              [data-theme="night"] #reader { background: #18182a; color: #ddd }
            </style>
            <body><main id="reader"><p>One</p></main></body>
            """, baseURL: nil)
        try await wait(model, for: "!!document.getElementById('reader') && document.readyState === 'complete'")
        _ = try await web.evaluateJavaScript(WebViewScripts.applyWebAppearance(forceDark: true,
            reduceMotion: false, underlineLinks: false))
        _ = try await web.evaluateJavaScript("""
            window.article=document.getElementById('reader');
            article.firstChild.textContent='Two';
            article.style.backgroundColor='#faf4ed';
            true
            """)
        try await wait(model, for: """
            getComputedStyle(article).backgroundColor==='rgb(17, 17, 19)' &&
            getComputedStyle(article.firstChild).color==='rgb(231, 231, 235)'
            """)
        _ = try await web.evaluateJavaScript("""
            window.reads=0;
            const compute=window.getComputedStyle;
            window.getComputedStyle=(...args)=>{ if(args[0]===article) window.reads++; return compute(...args); };
            for(let i=0;i<100;i++) article.style.transform='translateY('+i+'px)';
            true
            """)
        try await Task.sleep(for: .milliseconds(180))
        let reads = try await web.evaluateJavaScript("window.getComputedStyle=compute;window.reads")
        XCTAssertEqual(reads as? Int, 0)
        _ = try await web.evaluateJavaScript("article.style.backgroundColor='';document.body.dataset.theme='night';true")
        try await wait(model, for: """
            getComputedStyle(article).backgroundColor==='rgb(24, 24, 42)' &&
            getComputedStyle(article.firstChild).color==='rgb(221, 221, 221)'
            """)
        _ = try await web.evaluateJavaScript("article.style.cssText='background-color: ivory !important; color: black';true")
        try await wait(model, for: "getComputedStyle(article).backgroundColor==='rgb(17, 17, 19)'")
        _ = try await web.evaluateJavaScript(WebViewScripts.applyWebAppearance(forceDark: false,
            reduceMotion: false, underlineLinks: false))
        let restored = try await web.evaluateJavaScript("""
            article.style.backgroundColor==='ivory' && article.style.color==='black' &&
            article.style.getPropertyPriority('background-color')==='important'
            """)
        XCTAssertEqual(restored as? Bool, true)
    }

    func testRecycledDarkElementsRestoreOriginalStyles() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        web.loadHTMLString("<html><body><p id='recycled' style='color:black;background:white'>Text</p></body></html>", baseURL: nil)
        try await wait(model, for: "!!document.getElementById('recycled') && document.readyState === 'complete'")
        _ = try await web.evaluateJavaScript(WebViewScripts.applyWebAppearance(forceDark: true, reduceMotion: false, underlineLinks: false))
        _ = try await web.evaluateJavaScript("window.recycled=document.getElementById('recycled');window.recycled.remove();true")
        try await Task.sleep(for: .milliseconds(300))
        _ = try await web.evaluateJavaScript("document.body.append(window.recycled);true")
        try await Task.sleep(for: .milliseconds(300))
        _ = try await web.evaluateJavaScript(WebViewScripts.applyWebAppearance(forceDark: false, reduceMotion: false, underlineLinks: false))
        let color = try await web.evaluateJavaScript("document.getElementById('recycled').style.color")
        XCTAssertEqual(color as? String, "black", "Virtualized pages must recover original styles after dark mode is disabled")
    }

    func testUnchangedAppearanceDoesNotCrossJavaScriptBridgeAgain() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        web.loadHTMLString("<html><body><p id='fixture'>Text</p></body></html>", baseURL: nil)
        try await wait(model, for: "!!document.getElementById('fixture') && document.readyState === 'complete'")
        // Drain navigation callbacks before counting ordinary view updates.
        try await Task.sleep(for: .milliseconds(200))
        WebAppearanceService.shared.apply(to: web, force: true)
        _ = try await web.evaluateJavaScript("window.appearanceCalls=0;const apply=window.__souloApplyWebAppearance;window.__souloApplyWebAppearance=c=>{window.appearanceCalls++;apply(c)};true")
        for _ in 0..<30 { WebAppearanceService.shared.apply(to: web) }
        let calls = try await web.evaluateJavaScript("window.appearanceCalls")
        XCTAssertEqual(calls as? Int, 0)
    }

    private func loadAIForm(_ model: WebViewModel, disabled: Bool = false) async throws -> WKWebView {
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        web.loadHTMLString("""
        <html><body><form onsubmit="event.preventDefault()">
        <textarea id="prompt" onkeydown="if(event.key==='Enter') window.enters++"></textarea>
        <button type="submit" data-testid="send-button" aria-label="Send" \(disabled ? "disabled" : "")
          onclick="window.clicks++;this.setAttribute('aria-label','Stop generating')">Send</button>
        </form><script>window.clicks=0;window.enters=0;</script></body></html>
        """, baseURL: URL(string: "https://ai.fixture.test/"))
        try await wait(model, for: "document.readyState === 'complete' && !!document.getElementById('prompt')")
        return web
    }

    func testAIChatSubmitsOnceWithoutClickingStopGeneration() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let web = try await loadAIForm(model)
        _ = try await web.evaluateJavaScript(AIPlatformInteractionService.aiChatScript(query: "test query"))
        try await Task.sleep(for: .milliseconds(1900))
        let clicks = try await web.evaluateJavaScript("window.clicks")
        XCTAssertEqual(clicks as? Int, 1)
    }

    func testAIChatDoesNotForceEnableDisabledSendControl() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let web = try await loadAIForm(model, disabled: true)
        _ = try await web.evaluateJavaScript(AIPlatformInteractionService.aiChatScript(query: "test query"))
        try await Task.sleep(for: .milliseconds(2000))
        let clicks = try await web.evaluateJavaScript("window.clicks")
        let disabled = try await web.evaluateJavaScript("document.querySelector('button').disabled")
        XCTAssertEqual(clicks as? Int, 0)
        XCTAssertEqual(disabled as? Bool, true)
        AIPlatformInteractionService.cancelInteraction(in: web)
    }

    func testLeavingAIInteractionCancelsDelayedInputAndSubmission() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let web = try await loadAIForm(model)
        _ = try await web.evaluateJavaScript(AIPlatformInteractionService.aiChatScript(query: "old query"))
        AIPlatformInteractionService.cancelInteraction(in: web)
        try await Task.sleep(for: .milliseconds(1500))
        let value = try await web.evaluateJavaScript("document.getElementById('prompt').value")
        let clicks = try await web.evaluateJavaScript("window.clicks")
        XCTAssertEqual(value as? String, "")
        XCTAssertEqual(clicks as? Int, 0)
    }

    func testMetasoTextareaUsesCorrectSetterAndOneSubmitMethod() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let web = try await loadAIForm(model)
        let query = "what's new?\n中文"
        _ = try await web.evaluateJavaScript(AIPlatformInteractionService.metasoSearchScript(query: query))
        try await Task.sleep(for: .milliseconds(1600))
        let value = try await web.evaluateJavaScript("document.getElementById('prompt').value")
        let clicks = try await web.evaluateJavaScript("window.clicks")
        let enters = try await web.evaluateJavaScript("window.enters")
        XCTAssertEqual(value as? String, query)
        XCTAssertEqual(clicks as? Int, 1)
        XCTAssertEqual(enters as? Int, 0, "Click and Enter must not submit the same query twice")
    }

    func testVisibleContentDoesNotWaitForHangingSubresource() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("visible-with-pending-resource"))
        try await wait(model, for: "location.pathname === '/visible-with-pending-resource' && document.querySelector('main')?.textContent === 'Visible content'")
        for _ in 0..<100 {
            if model.hasVisibleContent { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        if !model.hasVisibleContent, let web = model.webView {
            let state = try? await web.evaluateCompatibleJavaScript("({sent:window.__souloPageHasVisibleContent===true,ready:document.readyState,visibility:document.visibilityState,height:document.body?.getBoundingClientRect().height,url:location.href})", in: nil, contentWorld: .defaultClient)
            print("VISIBLE_CONTENT_DIAGNOSTIC", state ?? "nil", "frame", web.frame, "key", window.isKeyWindow, "scene", window.windowScene?.activationState.rawValue ?? -1)
        }
        XCTAssertTrue(model.hasVisibleContent)
        XCTAssertFalse(model.showsInitialLoading)
        XCTAssertTrue(model.isLoading, "The request is still pending, but the visible page is usable")
        XCTAssertFalse(model.showSnapshotWhileRestoring)
        let web = try XCTUnwrap(model.webView)
        for _ in 0..<30 {
            if web.layer.mask == nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(web.layer.mask, "The reveal must finish and release its compositing mask while resources are still loading")
        XCTAssertTrue(model.isLoading)
    }

    func testCompletedDocumentRevealsWithoutFirstPaintBridge() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let web = try XCTUnwrap(model.webView)
        web.configuration.userContentController.removeScriptMessageHandler(forName: "souloPageReady", contentWorld: .defaultClient)
        model.loadURL(root.appendingPathComponent("form"))
        try await wait(model, for: "!!document.getElementById('form') && document.readyState === 'complete'")
        for _ in 0..<50 {
            if model.hasPresentedContent && web.layer.mask == nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(model.hasVisibleContent, "Native completion must reveal documents without the HTML first-paint callback")
        XCTAssertTrue(model.hasPresentedContent)
        XCTAssertNil(web.layer.mask, "A completed document must not remain hidden behind its initial reveal mask")
    }

    func testParserBlockedPageDoesNotClaimToHavePaintedContent() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("unfinished-document"))
        try await wait(model, for: "location.pathname === '/unfinished-document' && document.body?.getBoundingClientRect().height > 0")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(model.isLoading)
        XCTAssertFalse(model.hasVisibleContent, "Layout alone must not claim a first paint before WebKit renders")
        XCTAssertTrue(model.hasPresentedContent, "The first response must reveal WebKit without waiting for a blocked parser or the load event")
        XCTAssertTrue(model.showsInitialLoading, "Keep a nonblocking indicator until the first content appears")
        XCTAssertTrue(model.webView?.isUserInteractionEnabled == true)
        XCTAssertNil(model.webView?.layer.mask, "App loading feedback must not obscure the committed document")
    }

    func testEmptyAppShellKeepsFeedbackUntilContentArrivesAndDoesNotRestartForLinks() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("empty-app-shell"))
        try await wait(model, for: "document.readyState === 'interactive' && !!document.querySelector('#app')")
        XCTAssertTrue(model.showsInitialLoading)
        XCTAssertTrue(model.hasPresentedContent)
        XCTAssertFalse(model.hasVisibleContent)
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("document.querySelector('#app').textContent = 'Ready'")
        for _ in 0..<100 where !model.hasVisibleContent {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(model.hasVisibleContent)
        XCTAssertTrue(model.isLoading)
        XCTAssertFalse(model.showsInitialLoading)
        model.loadURL(root.appendingPathComponent("unfinished-document"))
        try await wait(model, for: "location.pathname === '/unfinished-document' && !!document.body")
        XCTAssertFalse(model.showsInitialLoading, "Later navigations must keep the live page")
        model.rebuildWebViewRuntime()
        XCTAssertTrue(model.showsInitialLoading)
        model.setError("offline")
        XCTAssertFalse(model.showsInitialLoading)
    }

    func testReturningToTabSynchronizesLoadFinishedWhileUnmounted() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("delayed-form"))
        try await wait(model, for: "!!document.getElementById('form')")
        let web = try XCTUnwrap(model.webView)
        window.rootViewController = UIHostingController(rootView: Color.clear)
        for _ in 0..<100 {
            if !model.isWebViewRuntimeInstalled { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        for _ in 0..<100 {
            if !web.isLoading { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(web.isLoading)
        XCTAssertTrue(model.isLoading, "The wrapper was absent when the load finished")
        let requests = server.requests.count
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        for _ in 0..<100 {
            if !model.isLoading && model.isWebViewRuntimeInstalled { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.isLoading, "Returning must not leave a stale loading indicator")
        XCTAssertTrue(model.webView === web)
        XCTAssertEqual(server.requests.count, requests)
    }

    func testWarmTabsKeepDocumentsAndScriptsWithoutNetworkReloads() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let defaults = UserDefaults.standard
        let savedTabs = defaults.data(forKey: "soulo_saved_tabs")
        defer { defaults.set(savedTabs, forKey: "soulo_saved_tabs") }
        let manager = TabManager(storageKey: "warm-tabs-\(UUID())")
        let first = try XCTUnwrap(manager.activeWebViewModel)
        let (window, previous) = try host(first)
        defer {
            window.isHidden = true; window.rootViewController = nil
            manager.tabs.forEach { $0.webViewModel.releaseWebViewRuntime() }
            previous?.makeKeyAndVisible()
        }
        var views: [WKWebView] = []
        var scripts: [[ObjectIdentifier]] = []
        for i in 0..<TabManager.maxAliveTabs {
            let model = i == 0 ? first : manager.createTab().webViewModel
            window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
            model.loadURL(root.appendingPathComponent("form"))
            try await wait(model, for: "!!document.querySelector('input')")
            let web = try XCTUnwrap(model.webView)
            _ = try await web.evaluateJavaScript("document.querySelector('input').value='Draft \(i)';window.tabMarker=\(i)")
            views.append(web)
            scripts.append(web.configuration.userContentController.userScripts.map(ObjectIdentifier.init))
        }
        let requests = server.requests.filter { $0.path == "/form" }.count
        XCTAssertEqual(requests, TabManager.maxAliveTabs)
        let started = Date()
        for i in views.indices {
            manager.switchToTab(at: i)
            let model = try XCTUnwrap(manager.activeWebViewModel)
            window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
            try await wait(model, for: "window.tabMarker === \(i) && document.querySelector('input').value === 'Draft \(i)'")
            XCTAssertTrue(model.webView === views[i])
            XCTAssertEqual(views[i].configuration.userContentController.userScripts.map(ObjectIdentifier.init), scripts[i])
        }
        XCTAssertEqual(server.requests.filter { $0.path == "/form" }.count, requests)
        print("WARM_TAB_ROUND_TRIP", views.count, Date().timeIntervalSince(started), "seconds; no document reloads")
    }

    func testOrdinaryNavigationsReuseScriptsAndInjectAdConfigurationOnce() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let rules = AdBlockRuleParser.parse("##.qa-performance-ad")
        UserDefaults.standard.set(try JSONEncoder().encode(rules), forKey: "soulo_ad_block_subscription_rules")
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        for _ in 0..<100 {
            if model.webView != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let web = try XCTUnwrap(model.webView)
        let controller = web.configuration.userContentController
        let compiledResult = await AdBlockService.compileRuleLists()
        let compiled = try XCTUnwrap(compiledResult)
        WebViewRepresentable.applyContentRules(compiled, on: web, allowlist: [])
        controller.addUserScript(WKUserScript(source: "window.qaInitialAdConfiguration = window.__souloAdBlockConfig;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let identities = controller.userScripts.map(ObjectIdentifier.init)
        let localhost = try XCTUnwrap(URL(string: root.absoluteString.replacingOccurrences(of: "127.0.0.1", with: "localhost")))
        for base in [root, localhost, root] {
            model.loadURL(base.appendingPathComponent("runtime-reuse"))
            try await wait(model, for: "document.querySelector('.qa-performance-ad') && getComputedStyle(document.querySelector('.qa-performance-ad')).display === 'none'")
            for _ in 0..<100 {
                if !model.isLoading { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let sameConfiguration = try await web.evaluateJavaScript("window.qaInitialAdConfiguration === window.__souloAdBlockConfig")
            XCTAssertEqual(sameConfiguration as? Bool, true, "Normal loads must not resend the cosmetic rule payload")
            XCTAssertEqual(controller.userScripts.map(ObjectIdentifier.init), identities,
                "Changing URLs must not remove and re-add every user script")
        }
    }

    func testNativeCosmeticHandoffAndDisablingRestoreActualPageElements() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        UserDefaults.standard.set(try JSONEncoder().encode(AdBlockRuleParser.parse("##.qa-performance-ad")), forKey: "soulo_ad_block_subscription_rules")
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("runtime-reuse"))
        try await wait(model, for: "document.querySelector('.qa-performance-ad') && getComputedStyle(document.querySelector('.qa-performance-ad')).display === 'none'")
        let web = try XCTUnwrap(model.webView)
        let rulesResult = await AdBlockService.compileRuleLists()
        WebViewRepresentable.applyContentRules(try XCTUnwrap(rulesResult), on: web, allowlist: [])
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        WebViewRepresentable.synchronizeAdProtection(on: web, model: model, enabled: false, allowlist: [])
        try await wait(model, for: "getComputedStyle(document.querySelector('.qa-performance-ad')).display !== 'none'")
        let restoredLayout = try await web.evaluateJavaScript("(() => {const ad=document.querySelector('.qa-performance-ad');return ad.getBoundingClientRect().height > 0 && getComputedStyle(ad).visibility === 'visible' && ad.style.cssText === '';})()")
        XCTAssertEqual(restoredLayout as? Bool, true)
        UserDefaults.standard.set(true, forKey: "ad_block_enabled")
        WebViewRepresentable.synchronizeAdProtection(on: web, model: model, enabled: true, allowlist: [])
        try await wait(model, for: "getComputedStyle(document.querySelector('.qa-performance-ad')).display === 'none'")
        model.loadURL(root.appendingPathComponent("runtime-reuse-next"))
        try await wait(model, for: "location.pathname === '/runtime-reuse-next' && window.__souloAdBlockConfig?.nativeCosmeticFiltering === true && getComputedStyle(document.querySelector('.qa-performance-ad')).display === 'none'")
        let duplicate = try await web.evaluateJavaScript("window.__souloAdBlockConfig.subscriptionCosmeticRules.some(rule=>rule[0] === '.qa-performance-ad')")
        XCTAssertEqual(duplicate as? Bool, false, "Precompiled static selectors no longer need DOM scanning")
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        WebViewRepresentable.synchronizeAdProtection(on: web, model: model, enabled: false, allowlist: [])
        try await wait(model, for: "getComputedStyle(document.querySelector('.qa-performance-ad')).display !== 'none'")
    }

    func testAdPreferenceChangeUpdatesCurrentAndFutureDocuments() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("runtime-reuse"))
        try await wait(model, for: "!!window.__souloAdBlockConfig")
        let web = try XCTUnwrap(model.webView)
        let coordinator = try XCTUnwrap(web.navigationDelegate as? WebViewRepresentable.Coordinator)
        let customScript = WKUserScript(source: "window.qaUserScriptReadsAds = !!window.__souloAdBlockConfig;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true)
        web.configuration.userContentController.addUserScript(customScript)
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        coordinator.applyAdHidingIfNeeded(on: web, enabled: false, cosmetic: true, allowlistedHosts: [], host: root.host)
        try await wait(model, for: "window.__souloAdBlockConfig.cosmeticEnabled === false")
        XCTAssertTrue(web.configuration.userContentController.userScripts.contains { $0 === customScript })
        model.loadURL(root.appendingPathComponent("runtime-reuse-next"))
        try await wait(model, for: "!!document.querySelector('.qa-performance-ad') && typeof window.__souloAdBlockConfig === 'undefined'")
        UserDefaults.standard.set(true, forKey: "ad_block_enabled")
        coordinator.applyAdHidingIfNeeded(on: web, enabled: true, cosmetic: true, allowlistedHosts: [], host: root.host)
        try await wait(model, for: "window.__souloAdBlockConfig?.cosmeticEnabled === true")
        XCTAssertTrue(web.configuration.userContentController.userScripts.contains { $0 === customScript })
        model.loadURL(root.appendingPathComponent("runtime-reuse"))
        try await wait(model, for: "window.__souloAdBlockConfig?.cosmeticEnabled === true && !!document.querySelector('.qa-performance-ad')")
    }

    func testLeavingChallengeThroughHistoryRestoresAdFiltering() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let rules = AdBlockRuleParser.parse("##.qa-performance-ad")
        UserDefaults.standard.set(try JSONEncoder().encode(rules), forKey: "soulo_ad_block_subscription_rules")
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("mp/wappoc_appmsgcaptcha"))
        try await wait(model, for: "!!document.getElementById('destination')")
        let web = try XCTUnwrap(model.webView)
        for _ in 0..<100 {
            if !web.isLoading { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let bypassed = try await web.evaluateJavaScript("!window.__souloAdBlockInstalled")
        XCTAssertEqual(bypassed as? Bool, true)
        let scripts = web.configuration.userContentController.userScripts.filter { !$0.source.hasPrefix(AdBlockService.hidingScriptPrefix) }.map(ObjectIdentifier.init)
        _ = try await web.evaluateJavaScript("""
        history.pushState({}, '', '/runtime-reuse');
        document.body.insertAdjacentHTML('beforeend', '<aside class=qa-performance-ad>Advertisement</aside>');
        """)
        try await wait(model, for: "getComputedStyle(document.querySelector('.qa-performance-ad')).display === 'none'")
        XCTAssertEqual(web.configuration.userContentController.userScripts.filter { !$0.source.hasPrefix(AdBlockService.hidingScriptPrefix) }.map(ObjectIdentifier.init), scripts)
        XCTAssertEqual(server.requests.filter { $0.path == "/mp/wappoc_appmsgcaptcha" }.count, 1)
        XCTAssertFalse(server.requests.contains { $0.path == "/runtime-reuse" }, "History navigation must not reload the document")
    }

    func testAdFilteringStartsBeforeBlockedParserFinishes() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("unfinished-document"))
        try await wait(model, for: "document.querySelector('randompiece') && getComputedStyle(document.querySelector('randompiece')).clipPath !== 'none'")
        let readyState = try await model.webView?.evaluateJavaScript("document.readyState")
        XCTAssertEqual(readyState as? String, "loading")
        XCTAssertTrue(model.canMarkAdvertisement, "Slow subresources must not disable selection")
        model.beginMarkingAdvertisement()
        for _ in 0..<100 {
            if !model.manualAdBusy { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(model.manualAdSelection)
        model.cancelMarkingAdvertisement()
        let content = try await model.webView?.evaluateJavaScript("getComputedStyle(document.querySelector('main')).display")
        XCTAssertNotEqual(content as? String, "none")
    }

    func testBuiltInToggleReloadsCurrentRulesWhilePageIsStillLoading() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("unfinished-document"))
        try await wait(model, for: "document.querySelector('randompiece') && getComputedStyle(document.querySelector('randompiece')).clipPath !== 'none'")
        let store = BuiltInAdRuleStore()
        var rule = try XCTUnwrap(store.rules.first { $0.kind == .tiledBanner })
        rule.isEnabled = false
        let saved = await store.save(rule)
        XCTAssertTrue(saved)
        WebViewRepresentable.reloadWithCurrentAdRules(model)
        try await wait(model, for: "document.querySelector('randompiece') && !window.__souloAdBlockConfig.tiledBanners && getComputedStyle(document.querySelector('randompiece')).clipPath === 'none'")
        for _ in 0..<100 {
            if server.requests.filter({ $0.path == "/unfinished-document" }).count == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(server.requests.filter { $0.path == "/unfinished-document" }.count, 2)
        rule.isEnabled = true
        let enabled = await store.save(rule)
        XCTAssertTrue(enabled)
        WebViewRepresentable.reloadWithCurrentAdRules(model)
        try await wait(model, for: "document.querySelector('randompiece') && window.__souloAdBlockConfig.tiledBanners && getComputedStyle(document.querySelector('randompiece')).clipPath !== 'none'")
    }

    func testConservativeBuiltInsPreserveOrdinaryResourcesAndStillBlockAds() async throws {
        let defaults = UserDefaults.standard
        let subscriptionKey = "soulo_ad_block_subscription_rules"
        let subscriptions = defaults.data(forKey: subscriptionKey)
        let versionKey = subscriptionKey + "_version"
        let version = defaults.object(forKey: versionKey)
        // Explicitly isolate built-ins now that production subscriptions live on disk.
        defaults.set(try JSONEncoder().encode(ParsedAdBlockRules.empty), forKey: subscriptionKey)
        defaults.set(Date().timeIntervalSince1970, forKey: versionKey)
        defer { defaults.set(subscriptions, forKey: subscriptionKey); defaults.set(version, forKey: versionKey) }
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        for _ in 0..<100 {
            if model.webView != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let compiled = await AdBlockService.compileRuleLists()
        let readyWeb = try XCTUnwrap(model.webView)
        WebViewRepresentable.applyContentRules(try XCTUnwrap(compiled), on: readyWeb, allowlist: [])
        model.loadURL(root.appendingPathComponent("conservative-rules"))
        do {
            try await wait(model, for: "window.fixtureScripts === 4 && window.fixtureFetches === 2 && document.querySelector('#portrait').naturalWidth > 0")
        } catch {
            print("RESOURCE_FIXTURE_REQUESTS", server.requests.map(\.path))
            print("RESOURCE_FIXTURE_STATE", try await readyWeb.evaluateJavaScript("JSON.stringify({scripts:window.fixtureScripts,fetches:window.fixtureFetches,image:document.querySelector('#portrait')?.naturalWidth})") as Any)
            throw error
        }
        let web = try XCTUnwrap(model.webView)
        let contentVisible = try await web.evaluateJavaScript("""
            ['download-panel','ggrid','normal-frame','portrait','player','login'].every(id => getComputedStyle(document.getElementById(id)).display !== 'none')
            """)
        XCTAssertEqual(contentVisible as? Bool, true)
        try await wait(model, for: "getComputedStyle(document.getElementById('float-bottom-ad')).display === 'none'")
        XCTAssertFalse(server.requests.contains { $0.path == "/ads/banner.js" }, "An explicit ads directory must still be blocked")
        XCTAssertTrue(server.requests.contains { $0.path == "/gg/player.js" })
        XCTAssertTrue(server.requests.contains { $0.path == "/adpic/portrait.svg" })
        XCTAssertNil(model.errorMessage)
    }

    func testGPCDoesNotReplaceTopPageWithIframe() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("iframe"))
        try await wait(model, for: "document.getElementById('frame')?.contentDocument?.getElementById('child')?.textContent === 'Embedded content'")
        XCTAssertEqual(model.webView?.url?.path, "/iframe")
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(server.requests.filter { $0.path == "/iframe" }.count, 1)
        XCTAssertEqual(server.requests.first { $0.path == "/iframe" }?.gpc, "1")
    }

    func testPOSTRedirectHistoryAndNewWindowLinks() async throws {
        // This transport fixture uses synthetic clicks; trusted interaction is
        // covered by WebEpisodeAndAdNavigationUITests with ad blocking enabled.
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("form"))
        try await wait(model, for: "!!document.getElementById('form')")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("document.getElementById('form').submit()")
        try await wait(model, for: "!!document.getElementById('receipt')")
        let submissions = server.requests.filter { $0.path == "/submit" }
        XCTAssertEqual(submissions.count, 1, "POST must not be replayed while applying privacy headers")
        XCTAssertEqual(submissions.first?.method, "POST")
        XCTAssertEqual(submissions.first?.body, "query=a%2Bb+%26+c")
        XCTAssertEqual(web.url?.path, "/receipt")
        XCTAssertTrue(web.canGoBack)
        web.goBack()
        try await wait(model, for: "!!document.getElementById('form')")
        XCTAssertTrue(web.canGoForward)
        web.goForward()
        try await wait(model, for: "!!document.getElementById('receipt')")
        try await clickNewWindowLink("next", in: web, target: root.appendingPathComponent("destination"))
        XCTAssertEqual(web.url?.path, "/receipt")
        XCTAssertNil(model.errorMessage)
    }

    // These WebKit test hooks exercise its real swipe snapshot. They are used
    // only by the test bundle, never by the shipping application.
    private func invokeSwipeHook(_ name: String, on web: WKWebView) throws -> Bool {
        let selector = NSSelectorFromString(name)
        guard web.responds(to: selector), let implementation = web.method(for: selector) else {
            throw XCTSkip("WebKit does not expose its swipe test hook on this OS")
        }
        typealias Hook = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(implementation, to: Hook.self)(web, selector)
    }

    func testBackSwipeWithSlowSubresource() async throws {
        try await checkCachedSwipe(delayFirstPaint: false)
    }

    func testBackSwipeKeepsPreviewDuringSlowFirstPaint() async throws {
        try await checkCachedSwipe(delayFirstPaint: true)
    }

    private func checkCachedSwipe(delayFirstPaint: Bool) async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("swipe-iframe"))
        try await wait(model, for: "window.restored === false && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        // Give WebKit a painted page to snapshot before leaving the fixture.
        _ = try await web.evaluateJavaScript("requestAnimationFrame(()=>requestAnimationFrame(()=>window.painted=true));true")
        try await wait(model, for: "document.body.clientHeight >= 3000 && !!window.painted")
        if delayFirstPaint {
            window.overrideUserInterfaceStyle = .dark
            // Simulate a heavy site handler on the web process's first frame.
            // The UI process must keep showing the red preview throughout it.
            _ = try await web.evaluateJavaScript("""
                addEventListener('pageshow', () => requestAnimationFrame(() => {
                    const until = performance.now() + 240;
                    while (performance.now() < until) {}
                }), { once: true });
                true
                """)
        }
        _ = try await web.evaluateJavaScript("document.getElementById('next').click();true")
        try await wait(model, for: "!!document.getElementById('destination') && document.readyState === 'complete'")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(try invokeSwipeHook("_beginBackSwipeForTesting", on: web))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(try invokeSwipeHook("_completeBackSwipeForTesting", on: web))

        // Measure the screen, not just scrollY. The web view can move behind
        // a stationary preview for several seconds while an iframe loads.
        func visibleColor() throws -> WebPageEdgeColor {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let area = web.convert(CGRect(x: 40, y: 260, width: 16, height: 8), to: window)
            let region = area.applying(.init(scaleX: image.scale, y: image.scale))
            let crop = try XCTUnwrap(image.cgImage?.cropping(to: region))
            let colors = try XCTUnwrap(WebPageEdgePalette.edgeColors(UIImage(cgImage: crop), base: .white))
            return WebPageEdgePalette.dominant(colors)
        }
        try await Task.sleep(for: .milliseconds(400))
        let before = try visibleColor()
        XCTAssertGreaterThan(before.red, 0.9)
        XCTAssertLessThan(before.green, 0.15, "Do not expose the blank canvas during restoration")
        if delayFirstPaint {
            try await wait(model, for: "window.restored && document.body.clientHeight >= 3000")
            for _ in 0..<40 where model.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        }
        // The pending iframe contains its own red banner at 640–794 CSS px.
        // Scroll past it even when this device saved a zoom for the fixture host.
        web.scrollView.setContentOffset(CGPoint(x: 0, y: 860 * web.pageZoom), animated: false)
        try await Task.sleep(for: .milliseconds(160))
        let after = try visibleColor()
        XCTAssertLessThan(after.red, 0.15)
        XCTAssertGreaterThan(after.blue, 0.85)
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.showsAddressLoadingIndicator)
        let restored = try await web.evaluateJavaScript("window.restored") as? Bool
        XCTAssertEqual(restored, true)
        XCTAssertEqual(server.requests.filter { $0.path == "/swipe-iframe" }.count, 1)
        XCTAssertTrue(server.requests.contains { $0.path == "/hanging-resource.js" })

        model.loadURL(root.appendingPathComponent("visible-with-pending-resource"))
        try await wait(model, for: "document.body?.textContent.includes('Visible content') === true")
        XCTAssertTrue(model.showsAddressLoadingIndicator, "A fresh document must still report real loading")
    }

    func testHistoryIndicatorDoesNotChangeTheLoadingOrStopState() {
        let model = WebViewModel()
        let web = WKWebView()
        model.updateLoading(true)
        model.willNavigateHistory(in: web, isMainFrame: false, frameURL: nil)
        XCTAssertTrue(model.showsAddressLoadingIndicator)
        model.willNavigateHistory(in: web, isMainFrame: true, frameURL: nil)
        XCTAssertFalse(model.showsAddressLoadingIndicator)
        XCTAssertTrue(model.isLoading)
        model.finishHistoryRestoration()
        XCTAssertTrue(model.showsAddressLoadingIndicator)
        model.willNavigateHistory(in: web, isMainFrame: true, frameURL: nil)
        model.updateLoading(false)
        model.updateLoading(true)
        XCTAssertTrue(model.showsAddressLoadingIndicator)
    }

    func testBackRestoresTheSameDocumentWithoutReloading() async throws {
        try await checkHistoryDocumentReuse(hasVideo: false)
    }

    func testBackRestoresMediaDocumentWithoutReloading() async throws {
        try await checkHistoryDocumentReuse(hasVideo: true)
    }

    private func checkHistoryDocumentReuse(hasVideo: Bool) async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let path = hasVideo ? "/history-with-video" : "/history-without-video"
        model.loadURL(URL(string: path, relativeTo: root)!)
        try await wait(model, for: "window.historyShows?.length === 1 && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        let identity = try await web.evaluateJavaScript("documentIdentity") as? String
        _ = try await web.evaluateJavaScript("document.getElementById('draft').value='unsaved draft';scrollTo(0,600);true")
        try await wait(model, for: "scrollY >= 590")
        // DOM scrollY can lead the UI process by a frame. Commit the native
        // source position before leaving, as a visible result tap would.
        let beforeNativeScroll = web.scrollView.contentOffset.y
        let expectedOffset = 600 * web.pageZoom
        for _ in 0..<80 where abs(web.scrollView.contentOffset.y - expectedOffset) > 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        print("HISTORY_SCROLL_BEFORE_LEAVING video=\(hasVideo) firstNative=\(beforeNativeScroll) settledNative=\(web.scrollView.contentOffset.y)")
        XCTAssertEqual(web.scrollView.contentOffset.y, expectedOffset, accuracy: 2,
            "Native scrolling must reach the fixture position before capturing navigation history")
        for native in [false, true] {
            _ = try await web.evaluateJavaScript("document.getElementById('next').click();true")
            try await wait(model, for: "!!document.getElementById('destination') && document.readyState === 'complete'")
            if native { web.goBack() } else { model.goBack() }
            try await wait(model, for: "!!document.getElementById('history-source') && document.readyState === 'complete'")
            try await Task.sleep(for: .milliseconds(1300))
            let restored = try await web.evaluateJavaScript("documentIdentity") as? String
            let persisted = try await web.evaluateJavaScript("historyShows.at(-1)") as? Bool
            let scroll = try await web.evaluateJavaScript("scrollY") as? Double
            let draft = try await web.evaluateJavaScript("document.getElementById('draft').value") as? String
            XCTAssertEqual(restored, identity, "Back must reuse the document, not only return to its URL")
            XCTAssertEqual(persisted, true)
            XCTAssertEqual(draft, "unsaved draft")
            XCTAssertEqual(try XCTUnwrap(scroll), 600, accuracy: 2)
        }
        XCTAssertEqual(server.requests.filter { $0.path == path }.count, 1, "Back must not request the search page again")
    }

    func testReadyPageRemovesInitialMaskImmediately() throws {
        let web = AccessibleWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let window = UIWindow(frame: web.bounds)
        let controller = UIViewController(); window.rootViewController = controller
        controller.view.addSubview(web); window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        web.prepareInitialContentReveal()
        XCTAssertNotNil(web.layer.mask)
        web.revealInitialContent()
        XCTAssertNil(web.layer.mask, "The readiness signal must reveal the page in the same frame")
    }

    func testNativeHistoryDoesNotCaptureOrCoverTheOutgoingPage() async throws {
        let server = try frameHistoryFixture()
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("list"))
        try await wait(model, for: "!!document.getElementById('list')")
        for _ in 0..<100 where !model.hasVisibleContent { try await Task.sleep(for: .milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        model.loadURL(root.appendingPathComponent("player"))
        try await wait(model, for: "!!document.getElementById('player')")
        for _ in 0..<3 {
            web.goBack()
            try await wait(model, for: "!!document.getElementById('list')")
            web.goForward()
            try await wait(model, for: "!!document.getElementById('player')")
        }
        XCTAssertFalse(web.subviews.contains { $0.accessibilityIdentifier == "browser.navigation-preview" })
        XCTAssertNil(model.errorMessage)
    }

    func testOutgoingScriptCannotReplaceAnAcceptedBackNavigation() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("form"))
        try await wait(model, for: "!!document.getElementById('form')")
        model.loadURL(root.appendingPathComponent("destination"))
        try await wait(model, for: "!!document.getElementById('destination')")
        let web = try XCTUnwrap(model.webView)
        let expectedBackItem = try XCTUnwrap(web.backForwardList.backItem)
        let coordinator = try XCTUnwrap(web.navigationDelegate as? WebViewRepresentable.Coordinator)
        let delayed = DelayedHistoryDecision(coordinator: coordinator)
        web.navigationDelegate = delayed
        defer { web.navigationDelegate = coordinator }
        web.goBack()
        for _ in 0..<100 where !delayed.historyPending { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(delayed.historyPending)
        // Run an outgoing document's redirect while WebKit is waiting for the
        // accepted traversal. This models a slow search-result redirect page.
        _ = try? await web.evaluateJavaScript("location.assign('/receipt')")
        try await wait(model, for: "!!document.getElementById('form')")
        XCTAssertTrue(delayed.sawOutgoingRequest, "The competing navigation must actually execute")
        XCTAssertTrue(delayed.cancelledOutgoingRequest)
        XCTAssertFalse(server.requests.contains { $0.path == "/receipt" }, "The abandoned redirect must never reach the network")
        XCTAssertIdentical(web.backForwardList.currentItem, expectedBackItem)
        XCTAssertEqual(web.backForwardList.forwardItem?.url.path, "/destination")
        XCTAssertNil(model.errorMessage)
    }

    func testHistoryButtonsKeepTheNativeViewDuringRestoration() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        for page in ["form", "destination"] {
            model.loadURL(root.appendingPathComponent(page))
            try await wait(model, for: "!!document.getElementById('\(page)')")
        }
        let web = try XCTUnwrap(model.webView)
        model.goBack()
        XCTAssertTrue(model.webView === web)
        try await wait(model, for: "!!document.getElementById('form')")
        for _ in 0..<100 where !model.canGoForward { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.canGoForward)

        model.goForward()
        try await wait(model, for: "!!document.getElementById('destination')")
        model.goBack()
        try await wait(model, for: "!!document.getElementById('form')")
        model.reload()
        try await wait(model, for: "!!document.getElementById('form')")
        XCTAssertTrue(model.webView === web)
    }

    func testAutomaticAppHandoffDoesNotLoopWhenLeavingVideoPage() async throws {
        try await checkAutomaticAppHandoff(shortLink: false)
    }

    func testEdgeBackAfterAutomaticVideoURLCompletion() async throws {
        try await checkAutomaticAppHandoff(shortLink: true)
    }

    private func checkAutomaticAppHandoff(shortLink: Bool) async throws {
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/list": Data("<main id='list'>Video list</main>".utf8),
            "/player": Data("""
                <main id="player">Video</main>
                <script>
                function tryApp() {
                    const link = new URL("/app", location.href);
                    link.searchParams.set('msite_auto', '1');
                    link.searchParams.set('return_url', location.href);
                    document.body.dataset.attempted = '1';
                    location.href = link.href;
                }
                if (!location.search) window.addEventListener("load",()=>setTimeout(tryApp,50));
                </script>
                """.utf8),
            "/app": Data("<main id='app'>App launcher</main>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("list"))
        try await wait(model, for: "!!document.getElementById('list')")
        let player = root.appendingPathComponent("player")
        model.loadURL(shortLink ? player.appending(queryItems: [URLQueryItem(name: "vid", value: "one")]) : player)
        try await wait(model, for: "!!document.getElementById('player')")
        let web = try XCTUnwrap(model.webView)
        if shortLink {
            // A page-load pushState may be coalesced. Create a real second entry.
            _ = try await web.evaluateJavaScript("history.pushState({}, '', '?vid=one&cid=series'); setTimeout(tryApp, 50); void 0")
        }
        try await wait(model, for: "document.body.dataset.attempted === '1'")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(server.receivedRequests.contains { $0.path == "/app" })
        XCTAssertEqual(web.url?.path, "/player")
        XCTAssertEqual(web.backForwardList.backItem?.url.path, shortLink ? "/player" : "/list")
        if shortLink {
            model.noteEdgeTouch(in: web)
            web.goBack()
        } else {
            model.goBack()
        }
        try await wait(model, for: "!!document.getElementById('list')")
        XCTAssertEqual(web.backForwardList.forwardItem?.url.path, "/player")
    }

    func testLiveMobileVideoBackAfterAutomaticAppHandoff() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_MOBILE_VIDEO_BACK"] == "1" else {
            throw XCTSkip("Set SOULO_LIVE_MOBILE_VIDEO_BACK=1 to exercise mobile playback links")
        }
        let server = try frameHistoryFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let list = root.appendingPathComponent("list")
        model.loadURL(list)
        try await wait(model, for: "!!document.getElementById('list')")
        let web = try XCTUnwrap(model.webView)
        for path in ["?vid=r0033a9ff42", "?cid=mzc00200keg29lv&vid=r0033a9ff42"] {
            model.loadURL(try XCTUnwrap(URL(string: "https://m.v.qq.com/x/m/play" + path)))
            try await wait(model, for: "document.title.includes('腾讯视频') && document.readyState === 'complete'")
            try await Task.sleep(for: .seconds(4))
            XCTAssertEqual(web.url?.host, "m.v.qq.com")
            XCTAssertTrue(web.canGoBack)
            model.noteEdgeTouch(in: web)
            web.goBack()
            try await wait(model, for: "!!document.getElementById('list')")
            XCTAssertEqual(web.url, list)
            XCTAssertTrue(web.canGoForward)
        }
    }

    func testBackButtonSkipsChildFrameHistoryAndKeepsForwardHistory() async throws {
        let server = try frameHistoryFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("list"))
        try await wait(model, for: "!!document.getElementById('list')")
        model.loadURL(root.appendingPathComponent("player"))
        try await addFrameHistory(to: model)
        let web = try XCTUnwrap(model.webView)
        XCTAssertEqual(web.backForwardList.backItem?.url, web.url, "Child loads add entries with the same page URL")
        model.goBack()
        try await wait(model, for: "!!document.getElementById('list')")
        XCTAssertTrue(web.canGoForward, "Returning must retain WebKit's forward list")
        model.goForward()
        try await wait(model, for: "!!document.getElementById('player')")
    }

    func testBackWithOnlyChildFrameHistoryDismissesItsPreview() async throws {
        let server = try frameHistoryFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("player"))
        try await addFrameHistory(to: model)
        model.goBack()
        for _ in 0..<200 where model.historyPreview != nil { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertNil(model.historyPreview,"Exhausting child-frame history must reveal the remaining main page")
        let web = try XCTUnwrap(model.webView)
        XCTAssertEqual(web.url?.path,"/player")
        let state = await withCheckedContinuation { continuation in
            web.requestMediaPlaybackState { continuation.resume(returning:$0) }
        }
        XCTAssertNotEqual(state,.suspended)
    }

    func testBackButtonPreservesSameURLMainFrameStateBehindChildHistory() async throws {
        try await checkSameURLMainFrameState(addingChildHistory: true)
    }

    func testBackButtonPreservesSameURLMainFrameState() async throws {
        try await checkSameURLMainFrameState(addingChildHistory: false)
    }

    func testBackIgnoresLateFailureFromAbandonedNavigation() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("form"))
        try await wait(model, for: "!!document.getElementById('form')")
        let web = try XCTUnwrap(model.webView)
        let coordinator = try XCTUnwrap(web.navigationDelegate as? WebViewRepresentable.Coordinator)
        let abandoned = try XCTUnwrap(web.load(URLRequest(url: root.appendingPathComponent("visible-with-pending-resource"))))
        try await wait(model, for: "document.body?.textContent.includes('Visible content') === true")
        model.goBack()
        try await wait(model, for: "!!document.getElementById('form')")
        for _ in 0..<100 where model.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        coordinator.webView(web, didFail: abandoned, withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut))
        coordinator.webView(web, didFailProvisionalNavigation: abandoned,
            withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(model.errorMessage, "An abandoned request must not replace the restored page with an error")
        XCTAssertEqual(web.url?.path, "/form")
    }

    func testBackFromFailedNavigationClearsErrorForSameDocumentHistory() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("form"))
        try await wait(model, for: "!!document.getElementById('form')")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("history.pushState({panel:true}, '', location.href);window.returnedToDocument=false;addEventListener('popstate',()=>window.returnedToDocument=true)")
        model.loadURL(root.appendingPathComponent("disconnect"))
        for _ in 0..<160 where model.errorMessage == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertNotNil(model.errorMessage, "A genuine current request failure must still be shown")
        model.goBack()
        try await wait(model, for: "window.returnedToDocument === true")
        XCTAssertNil(model.errorMessage, "Same-document Back has no new document load to clear the old error")
        XCTAssertEqual(model.currentURL?.path, "/form", "The address must match the restored document rather than the failed request")
    }

    func testReattachedCoordinatorCanFinishAnExistingNavigation() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/page": Data("<h1 id='ready'>Pending page</h1><iframe src='/hold'></iframe>".utf8),
            "/hold": Data("<p>Frame ready</p>".utf8)
        ], heldPaths: ["/hold"])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("page"))
        try await wait(model, for: "!!document.getElementById('ready')")
        let web = try XCTUnwrap(model.webView)
        XCTAssertTrue(web.isLoading)
        let revision = model.pageRevision
        window.rootViewController = UIHostingController(rootView: Color.clear)
        for _ in 0..<100 where model.isWebViewRuntimeInstalled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.isWebViewRuntimeInstalled)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        for _ in 0..<100 where !model.isWebViewRuntimeInstalled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(model.webView === web)
        server.releaseDownloads()
        for _ in 0..<160 where model.pageRevision == revision { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertGreaterThan(model.pageRevision, revision, "A new coordinator must accept completion of the load it inherited")
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testBackButtonSkipsChildFrameSameDocumentHistory() async throws {
        let server = try frameHistoryFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("list"))
        try await wait(model, for: "!!document.getElementById('list')")
        model.loadURL(root.appendingPathComponent("player"))
        try await wait(model, for: "!!document.getElementById('frame')?.contentDocument?.getElementById('a')")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("""
            const child = document.getElementById('frame').contentWindow;
            child.history.pushState({}, '', '#one'); child.history.pushState({}, '', '#two');
            """)
        model.goBack()
        try await wait(model, for: "!!document.getElementById('list')")
    }

    func testBackContinuesWhenRestoredPlayerStartsANestedFrame() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/list": Data("<main id='list'>Video list</main>".utf8),
            "/player": Data("<iframe id='frame' src='/a'></iframe>".utf8),
            "/a": Data("<p id='a'>Initial player</p>".utf8),
            "/b": Data("""
                <div id='b'></div><script>
                addEventListener('pageshow',()=>{
                  const frame=document.createElement('iframe');frame.src='/warm';document.body.append(frame);
                });
                </script>
                """.utf8),
            "/c": Data("<p id='c'>Ready player</p>".utf8),
            "/warm": Data("<body></body>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("list"))
        try await wait(model, for: "!!document.getElementById('list')")
        model.loadURL(root.appendingPathComponent("player"))
        try await addFrameHistory(to: model)
        model.goBack()
        try await wait(model, for: "!!document.getElementById('list')")
        XCTAssertNil(model.errorMessage)
    }

    func testBackContinuesWhenPendingMainLoadFinishesDuringFrameHistory() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/list": Data("<main id='list'>Video list</main>".utf8),
            "/player": Data("<iframe id='frame' src='/a'></iframe><iframe src='/hold'></iframe>".utf8),
            "/a": Data("<p id='a'>Initial player</p>".utf8),
            "/b": Data("<p id='b'>Player initialization</p>".utf8),
            "/c": Data("<p id='c'>Ready player</p>".utf8),
            "/hold": Data("<body>Late resource</body>".utf8)
        ], heldPaths: ["/hold"])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("list"))
        try await wait(model, for: "!!document.getElementById('list')")
        let web = try XCTUnwrap(model.webView)
        let navigation = try XCTUnwrap(web.load(URLRequest(url: root.appendingPathComponent("player"))))
        try await addFrameHistory(to: model)
        XCTAssertTrue(web.isLoading)
        let coordinator = try XCTUnwrap(web.navigationDelegate as? WebViewRepresentable.Coordinator)
        model.goBack()
        // Deliver the previous main load's completion before the child history
        // callback, as can happen while a video starts before its ads finish.
        coordinator.webView(web, didFinish: navigation)
        server.releaseDownloads()
        try await wait(model, for: "!!document.getElementById('list')")
        XCTAssertNil(model.errorMessage)
    }

    private func checkSameURLMainFrameState(addingChildHistory: Bool) async throws {
        let server = try frameHistoryFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("list"))
        try await wait(model, for: "!!document.getElementById('list')")
        model.loadURL(root.appendingPathComponent("player"))
        try await wait(model, for: "!!document.getElementById('player')")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("""
            history.pushState({panel:true}, '', location.href);
            document.getElementById('mode').textContent='opened';
            addEventListener('popstate',()=>document.getElementById('mode').textContent=history.state?.panel?'opened':'closed');
            """)
        if addingChildHistory { try await addFrameHistory(to: model) }
        model.goBack()
        try await wait(model, for: "document.getElementById('mode')?.textContent === 'closed'")
        XCTAssertEqual(web.url?.path, "/player", "A meaningful main-frame state must not be skipped based on its URL")
        model.goBack()
        try await wait(model, for: "!!document.getElementById('list')")
    }

    private func frameHistoryFixture() throws -> DownloadPlaybackHTTPFixture {
        try DownloadPlaybackHTTPFixture(files: [
            "/list": Data("<main id='list'>Video list</main>".utf8),
            "/player": Data("<main id='player'>Video page</main><p id='mode'>closed</p><iframe id='frame' src='/a'></iframe>".utf8),
            "/a": Data("<p id='a'>Initial player</p>".utf8),
            "/b": Data("<p id='b'>Player redirect</p>".utf8),
            "/c": Data("<p id='c'>Player ready</p>".utf8)
        ])
    }

    private func addFrameHistory(to model: WebViewModel) async throws {
        try await wait(model, for: "!!document.getElementById('frame')?.contentDocument?.getElementById('a')")
        let web = try XCTUnwrap(model.webView)
        for step in ["b", "c"] {
            _ = try await web.evaluateJavaScript("document.getElementById('frame').contentWindow.location.href='/\(step)'")
            try await wait(model, for: "!!document.getElementById('frame')?.contentDocument?.getElementById('\(step)')")
        }
    }

    func testBackSkipsAutomaticIntermediateDocumentThatFailsWhenRevisited() async throws {
        try await checkAutomaticRedirectHistory(usingNativeBack: false)
    }

    func testNativeWebKitBackSkipsAutomaticIntermediateDocument() async throws {
        try await checkAutomaticRedirectHistory(usingNativeBack: true)
    }

    func testBackPreservesLinkActivatedHistoryWithoutGestureBridge() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("form"))
        try await wait(model, for: "!!document.getElementById('form')")
        model.loadURL(root.appendingPathComponent("destination"))
        try await wait(model, for: "!!document.getElementById('destination')")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend','<a id=next href=/receipt>Next</a>');document.getElementById('next').click()")
        try await wait(model, for: "!!document.getElementById('receipt')")
        model.goBack()
        try await wait(model, for: "!!document.getElementById('destination')")
        XCTAssertNil(model.errorMessage, "A missing or delayed gesture bridge must not erase a normal link visit")
    }

    private func checkAutomaticRedirectHistory(usingNativeBack: Bool) async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("form"))
        try await wait(model, for: "!!document.getElementById('form')")
        model.loadURL(root.appendingPathComponent("redirect-hop"))
        try await wait(model, for: "!!document.getElementById('destination')")
        let web = try XCTUnwrap(model.webView)
        // WebKit may omit a script-redirected document from its native list.
        // Whether it keeps the entry or elides it, Back must avoid reloading it.
        XCTAssertEqual(server.requests.filter { $0.path == "/redirect-hop" }.count, 1)
        if usingNativeBack { web.goBack() } else { model.goBack() }
        try await wait(model, for: "!!document.getElementById('form')")
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(server.requests.filter { $0.path == "/redirect-hop" }.count, 1,
            "Back must not reload the intermediate URL, even if it is now unavailable")
        model.goForward()
        try await wait(model, for: "!!document.getElementById('destination')")
        XCTAssertNil(model.errorMessage)
    }

    func testLiveBaiduResultReturnsWithOneBack() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_SEARCH_QA"] == "1" else {
            throw XCTSkip("Set SOULO_LIVE_SEARCH_QA=1 to check live search-result history")
        }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        var search = URLComponents(string: "https://www.baidu.com/s")!
        search.queryItems = [URLQueryItem(name: "wd", value: "鸡蛋")]
        model.loadURL(try XCTUnwrap(search.url))
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        let chooseResult = #"""
        (() => {
          const links = [...document.querySelectorAll('.c-container a[href], #results a[href], #content_left a[href]')];
          const link = links.find(a => a.getClientRects().length && a.innerText.trim().length > 3 &&
            /^https?:/.test(a.href) && !new URL(a.href).pathname.startsWith('/s') &&
            !/\.(pdf|zip|apk)(?:\?|$)/i.test(a.href));
          if (!link) return null;
          window.__qaSearchResult = link;
          return {title:link.innerText.trim(),url:link.href,search:location.href};
        })()
        """#
        var result: [String: Any]?
        for _ in 0..<600 {
            result = (try? await web.evaluateJavaScript(chooseResult)) as? [String: Any]
            if result != nil || model.errorMessage != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let selected = try XCTUnwrap(result, "Search page: \(String(describing: model.errorMessage))")
        print("SOULO_SEARCH_BACK|result|\(selected)")
        let searchDocument = try await web.evaluateJavaScript("window.__souloHistoryDocument = Math.random().toString()") as? String
        let originalSearchURL = web.url
        _ = try await web.evaluateJavaScript("window.location.assign(window.__qaSearchResult.href)")
        for _ in 0..<600 {
            if let confirmation = model.domainNavigationConfirmation {
                model.resolveDomainNavigationConfirmation(id: confirmation.id, allowed: true)
            }
            if web.url != originalSearchURL && !web.isLoading { break }
            if model.errorMessage != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        print("SOULO_SEARCH_BACK|before|\(String(describing: web.url))|\(web.backForwardList.backList.map(\.url))|\(String(describing: model.errorMessage))")
        XCTAssertTrue(web.canGoBack)
        model.goBack()
        for _ in 0..<600 {
            if let confirmation = model.domainNavigationConfirmation {
                model.resolveDomainNavigationConfirmation(id: confirmation.id, allowed: true)
            }
            if !web.isLoading && (web.url == originalSearchURL || model.errorMessage != nil) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(300))
        print("SOULO_SEARCH_BACK|after|\(String(describing: web.url))|\(String(describing: model.errorMessage))")
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(web.url, originalSearchURL)
        let restoredDocument = try await web.evaluateJavaScript("window.__souloHistoryDocument") as? String
        XCTAssertEqual(restoredDocument, searchDocument, "Returning to Baidu must preserve the original document")
        let shot = XCTAttachment(image: try await web.takeSnapshot(configuration: nil))
        shot.name = "live-baidu-after-one-back"; shot.lifetime = .keepAlways; add(shot)
    }

    func testLiveVideoFrameHistoryReturnsWithOneBack() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_HISTORY_QA"] == "1" else {
            throw XCTSkip("Set SOULO_LIVE_HISTORY_QA=1 to check the live pbkan.com player")
        }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let environment = ProcessInfo.processInfo.environment
        func configuredURL(_ key: String) -> URL? {
            let decoded = environment[key + "_BASE64"].flatMap { Data(base64Encoded: $0) }
                .flatMap { String(data: $0, encoding: .utf8) }
            return (decoded ?? environment[key]).flatMap(URL.init(string:))
        }
        let detailURL = try XCTUnwrap(configuredURL("SOULO_LIVE_HISTORY_DETAIL_URL") ?? URL(string: "https://www.pbkan.com/html/242237.html"))
        _ = try XCTUnwrap(detailURL.host, "The test runner must preserve the configured URL authority")
        let configuredPlayerURL = configuredURL("SOULO_LIVE_HISTORY_PLAYER_URL")
        if let configuredPlayerURL { _ = try XCTUnwrap(configuredPlayerURL.host) }
        model.loadURL(detailURL)
        var playURL: URL?
        for _ in 0..<600 {
            if let web = model.webView,
               let value = try? await web.evaluateJavaScript("document.querySelector('a[href*=\"/yun/\"],a[href*=\"/player/\"]')?.href"),
               let value = value as? String, let url = URL(string: value) { playURL = configuredPlayerURL ?? url; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let web = try XCTUnwrap(model.webView)
        model.loadURL(try XCTUnwrap(playURL))
        for _ in 0..<600 {
            if web.url == playURL, !web.isLoading { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .seconds(4))
        func history() -> String {
            let entries = web.backForwardList.backList.map { ["url": $0.url.absoluteString, "initial": $0.initialURL.absoluteString] }
            return "current=\(String(describing: web.url)) back=\(entries)"
        }
        var log = [history()]
        log.append(String(describing: try? await web.evaluateJavaScript("[...document.querySelectorAll('iframe')].map(f=>f.src)")))
        for attempt in 1...3 {
            if attempt > 1 {
                model.goForward()
                for _ in 0..<600 {
                    if web.url == playURL, !web.isLoading { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTAssertEqual(web.url, playURL)
                try await Task.sleep(for: .seconds(2))
            }
            model.goBack()
            for _ in 0..<400 {
                if web.url == detailURL, !web.isLoading { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            log.append("Back \(attempt): " + history())
            XCTAssertEqual(web.url, detailURL, "One app Back action must leave the live player page")
            XCTAssertNil(model.errorMessage, "Returning to the real detail page must not show a stale navigation failure")
        }
        let attachment = XCTAttachment(string: log.joined(separator: "\n"))
        attachment.name = "live-video-history-probe"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testAdRuleChangesKeepOtherScriptsAndFollowSPARoutes() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        let url = root.appendingPathComponent("dynamic")
        model.loadURL(url)
        try await wait(model, for: "!!document.getElementById('user-chosen-panel')")
        let web = try XCTUnwrap(model.webView)
        web.configuration.userContentController.addUserScript(WKUserScript(
            source: "window.__regressionScript = (window.__regressionScript || 0) + 1;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let rule = try XCTUnwrap(ManualAdBlockService.shared.save(url: url, selector: "#user-chosen-panel", wholeSite: false))
        defer { ManualAdBlockService.shared.remove(rule.id) }
        try await wait(model, for: "getComputedStyle(document.getElementById('user-chosen-panel')).display === 'none'")
        _ = try await web.evaluateJavaScript("history.pushState({}, '', '/dynamic-next')")
        try await wait(model, for: "getComputedStyle(document.getElementById('user-chosen-panel')).display !== 'none'")
        web.reload()
        try await wait(model, for: "window.__regressionScript === 1 && !!document.getElementById('user-chosen-panel')")
        XCTAssertEqual(web.url?.path, "/dynamic-next")
        XCTAssertNil(model.errorMessage)
    }

    func testNewWindowPOSTKeepsSubmittedBody() async throws {
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("form-popup"))
        try await wait(model, for: "!!document.getElementById('form')")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("document.getElementById('form').submit()")
        for _ in 0..<100 {
            if server.requests.contains(where: { $0.path == "/receipt" }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let submissions = server.requests.filter { $0.path == "/submit" }
        XCTAssertEqual(submissions.count, 1)
        XCTAssertEqual(submissions.first?.method, "POST")
        XCTAssertEqual(submissions.first?.body, "query=a%2Bb+%26+c", "New-window submissions must keep the original form body")
    }

    func testAuthenticationPopupSharesSessionAndReturnsToOpener() async throws {
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("auth-parent"))
        try await wait(model, for: "!!document.getElementById('open-login')")
        let web = try XCTUnwrap(model.webView)
        // Use window.open rather than target=_blank (which has implicit noopener).
        _ = try await web.evaluateJavaScript("document.cookie='fixture_session=parent; path=/'; document.getElementById('open-login').click()")
        try await wait(model, for: "window.authResult === 'session-shared'")
        XCTAssertEqual(web.url?.path, "/auth-parent", "Popup login must leave the original page intact")
        let cookies = try await web.evaluateJavaScript("document.cookie") as? String
        XCTAssertTrue(cookies?.contains("fixture_login=complete") == true)
        for _ in 0..<100 {
            if !web.subviews.contains(where: { $0.subviews.contains(where: { $0 is WKWebView }) }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(web.subviews.contains(where: { $0.subviews.contains(where: { $0 is WKWebView }) }), "window.close must dismiss the authentication popup")
        XCTAssertNil(model.errorMessage)
    }

    func testRemountKeepsFormHistoryAndDoesNotDuplicateScripts() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("destination"))
        try await wait(model, for: "!!document.getElementById('destination')")
        model.loadURL(root.appendingPathComponent("form"))
        try await wait(model, for: "!!document.getElementById('form')")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("document.querySelector('input').value='Unsaved draft'; window.tabMarker=42")
        let scriptCount = web.configuration.userContentController.userScripts.count
        let scriptIDs = web.configuration.userContentController.userScripts.map(ObjectIdentifier.init)
        let requestCount = server.requests.count
        let refreshControl = try XCTUnwrap(web.scrollView.refreshControl)
        func checkViewportBridge(installed: Bool) async throws {
            guard #available(iOS 26.0, *) else { return }
            let exists = try await web.evaluateCompatibleJavaScript(
                "!!window.webkit?.messageHandlers?.souloViewportShell", in: nil, contentWorld: WebPageEdgeRuntime.world)
            XCTAssertEqual(exists as? Bool, installed)
        }
        for _ in 0..<12 {
            window.rootViewController = UIHostingController(rootView: Color.clear)
            for _ in 0..<100 {
                if !model.isWebViewRuntimeInstalled { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(model.isWebViewRuntimeInstalled)
            try await checkViewportBridge(installed: false)
            // Simulate a retired model losing its bookkeeping while WebKit still
            // owns the streaming bridge. Re-adding it would crash this process.
            model.isStreamingDownloadHandlerInstalled = false
            XCTAssertEqual(web.configuration.userContentController.userScripts.map(ObjectIdentifier.init), scriptIDs)
            window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
            for _ in 0..<100 {
                if model.isWebViewRuntimeInstalled { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(model.isWebViewRuntimeInstalled)
            try await checkViewportBridge(installed: true)
            XCTAssertTrue(model.isStreamingDownloadHandlerInstalled)
            XCTAssertTrue(model.webView === web)
            XCTAssertTrue(web.scrollView.refreshControl === refreshControl,
                "Remounting must not rebuild refresh controls and invalidate scroll layout")
            XCTAssertEqual(refreshControl.allTargets.compactMap { $0 as? WebViewRepresentable.Coordinator }.count, 1,
                "Refresh must have exactly one browser coordinator, alongside UIKit's own target")
            try await wait(model, for: "window.tabMarker === 42 && document.querySelector('input')?.value === 'Unsaved draft'")
            XCTAssertEqual(web.configuration.userContentController.userScripts.count, scriptCount)
            XCTAssertTrue(web.canGoBack)
        }
        XCTAssertEqual(server.requests.count, requestCount, "Returning to an existing tab must not reload its page")
        web.goBack()
        try await wait(model, for: "!!document.getElementById('destination')")
    }

    func testChangingBuiltInAdProtectionPreservesOtherContentRules() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let key = "ad_block_enabled"
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }

        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let ownID = UUID().uuidString
        let otherID = UUID().uuidString
        defer {
            store.removeContentRuleList(forIdentifier: ownID) { _ in }
            store.removeContentRuleList(forIdentifier: otherID) { _ in }
        }
        let own = try await store.compileContentRuleList(forIdentifier: ownID, encodedContentRuleList:
            #"[{"trigger":{"url-filter":"/qa-browser-rule"},"action":{"type":"block"}}]"#)
        let other = try await store.compileContentRuleList(forIdentifier: otherID, encodedContentRuleList:
            #"[{"trigger":{"url-filter":"/qa-extension-rule"},"action":{"type":"block"}}]"#)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(try XCTUnwrap(other))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        let model = WebViewModel()
        model.webView = web
        defer { model.releaseWebViewRuntime() }

        func check(browserRuleBlocks: Bool) async throws {
            let marker = UUID().uuidString
            let address = try XCTUnwrap(URL(string: root.appendingPathComponent("destination").absoluteString + "?test=" + marker))
            web.load(URLRequest(url: address))
            try await wait(model, for: "location.search === '?test=\(marker)' && !!document.getElementById('destination')")
            let received = try await web.callAsyncJavaScript("""
                const allowed = async path => { try { await fetch(path, {cache:'no-store'}); return true; } catch (_) { return false; } };
                return Promise.all(['/qa-browser-rule', '/qa-extension-rule', '/qa-control'].map(allowed));
                """, arguments: [:], in: nil, contentWorld: .page) as? [Bool]
            XCTAssertEqual(received, [!browserRuleBlocks, false, true])
        }

        try await check(browserRuleBlocks: false)
        WebViewRepresentable.applyContentRules(try XCTUnwrap(own), on: web, allowlist: [])
        try await check(browserRuleBlocks: true)
        WebViewRepresentable.synchronizeAdProtection(on: web, model: model, enabled: false, allowlist: [])
        try await check(browserRuleBlocks: false)

        WebViewRepresentable.applyContentRules(try XCTUnwrap(own), on: web, allowlist: [])
        try await check(browserRuleBlocks: true)
        let host = try XCTUnwrap(root.host)
        WebViewRepresentable.synchronizeAdProtection(on: web, model: model, enabled: true, allowlist: [host])
        try await check(browserRuleBlocks: false)
    }

    func testSubscriptionRulesBlockAndAllowRealRequestsAcrossBatches() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let key = "soulo_ad_block_subscription_rules"
        let savedCache = UserDefaults.standard.data(forKey: key)
        defer { UserDefaults.standard.set(savedCache, forKey: key) }
        let rules = AdBlockRuleParser.parse("""
        ||127.0.0.1/subscription/
        /subscription/*
        @@/subscription/allowed|
        /scoped$domain=127.0.0.1|~localhost
        /excluded$domain=127.0.0.1|~127.0.0.1
        /CaseSensitive$match-case
        /image-exempt$~image
        ##.qa-hidden
        ##.qa-excepted
        127.0.0.1#@#.qa-excepted
        localhost#@#.qa-hidden
        127.0.0.1##.qa-site
        @@/document-exempt|$document
        @@/cosmetic-exempt|$elemhide
        @@/generic-exempt|$generichide
        """)
        UserDefaults.standard.set(try JSONEncoder().encode(rules), forKey: key)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Force several batches so exceptions must cancel blocks in every batch.
        let batches = AdBlockService.encodedContentRuleLists(batchSize: 40)
        XCTAssertGreaterThan(batches.count, 2)
        for (index, json) in batches.enumerated() {
            let list = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "subscription-execution-\(UUID())-\(index)", encodedContentRuleList: json)
            configuration.userContentController.add(try XCTUnwrap(list))
        }
        configuration.userContentController.addUserScript(WKUserScript(source: AdBlockService.adHidingScript(),
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        let model = WebViewModel(); model.webView = web
        defer { model.releaseWebViewRuntime() }
        web.load(URLRequest(url: root.appendingPathComponent("destination")))
        try await wait(model, for: "!!document.getElementById('destination')")
        func fetch(_ path: String) async throws -> Bool {
            try await web.callAsyncJavaScript("try { return (await fetch(path, {cache:'no-store'})).ok; } catch (_) { return false; }",
                arguments: ["path": path], in: nil, contentWorld: .page) as? Bool == true
        }
        for (path, expected) in [("/subscription/blocked", false), ("/subscription/allowed", true),
                                 ("/normal?help=subscription", true), ("/scoped", false), ("/excluded", true),
                                 ("/CaseSensitive", false), ("/casesensitive", true), ("/image-exempt", false)] {
            let result = try await fetch(path)
            XCTAssertEqual(result, expected, path)
        }
        _ = try await web.evaluateJavaScript("""
            document.body.insertAdjacentHTML('beforeend', '<aside class="qa-hidden">Hidden ad</aside><aside class="qa-excepted">Allowed content</aside><img src="/image-exempt">');
            """)
        try await Task.sleep(for: .milliseconds(300))
        try await wait(model, for: "getComputedStyle(document.querySelector('.qa-hidden')).display === 'none'")
        let visible = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('.qa-excepted')).display !== 'none'")
        XCTAssertEqual(visible as? Bool, true)
        for _ in 0..<40 {
            if server.requests.contains(where: { $0.path == "/image-exempt" }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(server.requests.contains { $0.path == "/image-exempt" }, "Negated image type must preserve an actual image request")
        XCTAssertFalse(server.requests.contains { $0.path == "/subscription/blocked" })
        XCTAssertTrue(server.requests.contains { $0.path == "/subscription/allowed" })
        // An exception scoped to 127.0.0.1 must not expose the ad on localhost.
        let localhost = try XCTUnwrap(URL(string: root.absoluteString.replacingOccurrences(of: "127.0.0.1", with: "localhost") + "/destination"))
        web.load(URLRequest(url: localhost))
        try await wait(model, for: "location.hostname === 'localhost' && !!document.getElementById('destination')")
        _ = try await web.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend', '<aside class=qa-hidden>Allowed here</aside><aside class=qa-excepted>Hidden here</aside>')")
        try await wait(model, for: "getComputedStyle(document.querySelector('.qa-excepted')).display === 'none'")
        let localVisible = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('.qa-hidden')).display !== 'none'")
        XCTAssertEqual(localVisible as? Bool, true)
        let scopedAllowed = try await fetch("/scoped")
        XCTAssertTrue(scopedAllowed)
        for path in ["document-exempt", "cosmetic-exempt", "generic-exempt"] {
            web.load(URLRequest(url: root.appendingPathComponent(path)))
            try await wait(model, for: "location.pathname === '/\(path)' && !!document.getElementById('destination')")
            _ = try await web.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend', '<aside class=qa-hidden>Generic</aside><aside class=qa-site>Site specific</aside>')")
            try await Task.sleep(for: .milliseconds(250))
            let styles = try await web.evaluateJavaScript("['.qa-hidden','.qa-site'].map(s => getComputedStyle(document.querySelector(s)).display !== 'none')") as? [Bool]
            XCTAssertEqual(styles, [true, path != "generic-exempt"], path)
            let allowed = try await fetch("/subscription/blocked")
            XCTAssertEqual(allowed, path == "document-exempt", path)
        }
    }

    func testLateCompiledRulesRespectDisabledFilterAndChallengePage() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: configuration)
        let model = WebViewModel()
        model.webView = web
        defer { model.releaseWebViewRuntime() }
        web.load(URLRequest(url: root.appendingPathComponent("destination")))
        try await wait(model, for: "!!document.getElementById('destination')")
        let compiled = await AdBlockService.compileRuleLists()
        let rules = try XCTUnwrap(compiled)
        func canFetch() async throws -> Bool {
            let result = try await web.callAsyncJavaScript(
                "try { return (await fetch('/ads/probe', {cache:'no-store'})).ok; } catch (_) { return false; }",
                arguments: [:], in: nil, contentWorld: .page)
            return result as? Bool == true
        }
        WebViewRepresentable.applyContentRules(rules, on: web, allowlist: [])
        let blocked = try await canFetch()
        XCTAssertFalse(blocked, "Control: the native rule must actually block this resource")
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        // Deliver the compiled result after the preference changed.
        WebViewRepresentable.applyContentRules(rules, on: web, allowlist: [])
        let disabled = try await canFetch()
        XCTAssertTrue(disabled, "Late compilation must not re-enable a disabled filter")
        UserDefaults.standard.set(true, forKey: "ad_block_enabled")
        web.load(URLRequest(url: root.appendingPathComponent("login")))
        try await wait(model, for: "location.pathname === '/login' && !!document.getElementById('destination')")
        WebViewRepresentable.applyContentRules(rules, on: web, allowlist: [])
        let challenge = try await canFetch()
        XCTAssertFalse(challenge, "Ordinary login URLs must retain native filtering")
    }

    func testPageRedirectsAndUnmatchedScriptWindowsRemainAvailableWithAdFiltering() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let rules = AdBlockRuleParser.parse("/rule-matched-popup$popup")
        UserDefaults.standard.set(try JSONEncoder().encode(rules), forKey: "soulo_ad_block_subscription_rules")
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        for path in ["automatic-location", "automatic-immediate", "automatic-meta", "automatic-link", "automatic-form"] {
            model.loadURL(root.appendingPathComponent(path))
            try await wait(model, for: "!!document.getElementById('destination')")
        }
        model.loadURL(root.appendingPathComponent("automatic-popup"))
        try await wait(model, for: "!!document.getElementById('automatic')")
        for _ in 0..<100 {
            if server.requests.contains(where: { $0.path == "/login-popup" }) { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(server.requests.contains { $0.path == "/login-popup" },
                      "A script-opened page with no matching filter must still reach navigation policy")
        XCTAssertFalse(server.requests.contains { $0.path == "/rule-matched-popup" },
                       "A script-opened page matching a popup filter must still be blocked")
        model.loadURL(root.appendingPathComponent("submit"))
        try await wait(model, for: "!!document.getElementById('receipt')")
    }

    func testPullToRefreshUsesRestingTopAndOnlyCommitsOnRelease() {
        for inset: CGFloat in [0, 62, 154] {
            let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.contentInset.top = inset
            let control = BrowserRefreshControl()
            var requests = 0
            control.addAction(UIAction { _ in requests += 1 }, for: .valueChanged)
            let downward = CGPoint(x: 0, y: 195)
            func drag(from start: CGFloat = 0, to distance: CGFloat = 90) {
                scroll.contentOffset.y = start - inset
                control.beginPull(in: scroll)
                scroll.contentOffset.y = -inset - distance
                control.updatePull(distance: distance)
            }
            drag(to: 55)
            control.endPull(in: scroll, translation: downward)
            drag()
            control.endPull(in: scroll, translation: CGPoint(x: 0, y: 115))
            drag()
            control.endPull(in: scroll, translation: CGPoint(x: 165, y: 175))
            drag()
            control.updatePull(distance: -25)
            control.endPull(in: scroll, translation: downward)
            drag(from: 90)
            control.endPull(in: scroll, translation: downward)
            drag()
            control.endPull(in: scroll, translation: CGPoint(x: 155, y: 110))
            drag()
            control.cancelPull()
            control.endPull(in: scroll, translation: downward)
            drag()
            scroll.contentOffset.y = -inset - 20
            control.endPull(in: scroll, translation: downward)
            drag()
            XCTAssertEqual(requests, 0)
            control.endPull(in: scroll, translation: downward)
            control.endPull(in: scroll, translation: downward)
            XCTAssertEqual(requests, 1)
            control.endRefreshing()
            drag(to: 130)
            control.beginRefreshing()
            control.sendActions(for: .valueChanged)
            control.endRefreshing()
            control.endPull(in: scroll, translation: downward)
            XCTAssertEqual(requests, 2)
        }
    }

    func testPagePullWaitsForReleaseAndConsumesOnlyOneNativeEvent() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        for action in BrowserPullAction.allCases {
            // UIKit only starts its native refresh lifecycle on a mounted scroll view.
            let scroll = UIScrollView(frame: window.bounds)
            scroll.contentInsetAdjustmentBehavior = .never
            window.addSubview(scroll)
            defer { scroll.removeFromSuperview() }
            let control = BrowserRefreshControl()
            control.action = action
            scroll.refreshControl = control
            var actions: [BrowserPullAction] = []
            control.addAction(UIAction { [weak control] _ in
                if let action = control?.takeAction() { actions.append(action) }
            }, for: .valueChanged)
            scroll.contentOffset = .zero
            control.beginPull(in: scroll)
            scroll.contentOffset.y = -124
            control.beginRefreshing()
            XCTAssertTrue(control.isRefreshing)
            control.sendActions(for: .valueChanged)
            XCTAssertTrue(actions.isEmpty)
            control.endPull(in: scroll, translation: CGPoint(x: 2, y: 240))
            control.sendActions(for: .valueChanged)
            XCTAssertEqual(actions, action == .none ? [] : [action])
            control.endRefreshing()
        }
    }

    func testPagePullPreferenceChangesReachAnOpenTabWithoutReloading() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("destination"))
        try await wait(model, for: "!!document.getElementById('destination') && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        let scroll = web.scrollView
        let initial = try XCTUnwrap(scroll.refreshControl as? BrowserRefreshControl)
        XCTAssertEqual(initial.action, .reload)
        _ = try await web.evaluateJavaScript("document.body.style.height = '5000px'; window.scrollTo(0, 450)")
        try await wait(model, for: "scrollY > 400")
        // WebKit sends the corresponding native scroll offset asynchronously.
        for _ in 0..<100 where scroll.contentOffset.y < 400 { try await Task.sleep(for: .milliseconds(20)) }
        let position = scroll.contentOffset.y
        XCTAssertGreaterThan(position, 400)
        for action in [BrowserPullAction.search, .none, .tabs, .forceReload, .reload] {
            UserDefaults.standard.set(action.rawValue, forKey: BrowserPullAction.preferenceKey)
            func matches() -> Bool {
                if action == .none { return scroll.refreshControl == nil }
                return (scroll.refreshControl as? BrowserRefreshControl)?.action == action
            }
            for _ in 0..<100 where !matches() { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(matches(), "Expected \(action) in the open tab")
            XCTAssertTrue(web === model.webView)
            XCTAssertEqual(scroll.contentOffset.y, position, accuracy: 1)
            if action == .none {
                XCTAssertFalse(initial.allTargets.contains { $0 is WebViewRepresentable.Coordinator })
                XCTAssertFalse(initial.isRefreshing)
            }
        }
        XCTAssertEqual(server.requests.filter { $0.path == "/destination" }.count, 1)
    }

    func testPagePullPreferenceRoundTripKeepsOlderJournalReadersCompatible() throws {
        let key = BrowserPullAction.preferenceKey
        let original = try CloudSettingsSyncEngine.seed([key: "reload"], writerID: "test", date: Date())
        XCTAssertNil(original.records["setting." + key])
        var local = original
        XCTAssertTrue(try CloudSettingsSyncEngine.recordEdits(from: [key: "reload"], to: [key: "none"],
                                                              in: &local, date: Date()))
        let data = try CloudSettingsSyncEngine.encodeJournal(local)
        let legacy = try JSONDecoder().decode(CloudSettingsJournal.self, from: data)
        XCTAssertNil(legacy.records["setting." + key])
        let decoded = try CloudSettingsSyncEngine.decodeJournal(data, expectedWriter: "test")
        let merged = try CloudSettingsSyncEngine.merged([decoded], onto: [:])
        XCTAssertEqual(merged[key] as? String, "none")
        XCTAssertTrue(try CloudSettingsSyncEngine.recordEdits(from: merged, to: [key: "forceReload"],
                                                              in: &local, date: Date()))
        let forced = try CloudSettingsSyncEngine.decodeJournal(CloudSettingsSyncEngine.encodeJournal(local),
                                                               expectedWriter: "test")
        XCTAssertEqual(try CloudSettingsSyncEngine.merged([forced], onto: [:])[key] as? String, "forceReload")
    }

    private final class RetirementWebView: WKWebView {
        var closeRequests = 0

        override func closeAllMediaPresentations() {
            closeRequests += 1
        }

        override func closeAllMediaPresentations(completionHandler: (@MainActor @Sendable () -> Void)?) {
            if #available(iOS 26.0, *) {
                XCTAssertNil(completionHandler, "A callback can outlive the retiring view")
            } else {
                XCTFail("Legacy WebKit needs its own long-lived no-op completion")
            }
            closeRequests += 1
        }
    }

    func testRetiringWebViewClosesVideoWithoutPassingTemporaryCallback() {
        let model = WebViewModel()
        let first = RetirementWebView()
        let second = RetirementWebView()
        model.webView = first
        model.webView = second
        XCTAssertEqual(first.closeRequests, 1)
        XCTAssertEqual(second.closeRequests, 0)
        model.releaseWebViewRuntime()
        XCTAssertEqual(second.closeRequests, 1)
    }

    func testRetiringFullscreenVideoDismissesWebKitPresentation() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac",
            withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/test.html": Data("<video id='v' muted autoplay loop playsinline src='/clip.mp4'></video>".utf8),
            "/clip.mp4": try Data(contentsOf: file)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: window.bounds, configuration: configuration)
        let model = WebViewModel()
        model.webView = web
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.makeKeyAndVisible()
        defer {
            model.releaseWebViewRuntime()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        web.load(URLRequest(url: root.appendingPathComponent("test.html")))
        try await wait(model, for: "document.querySelector('video')?.currentTime > 0.1")
        _ = try await web.evaluateJavaScript("v.webkitEnterFullscreen(); true")
        try await wait(model, for: "v.webkitDisplayingFullscreen")
        // Release while the native transition can still be in flight.
        model.releaseWebViewRuntime()
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("!v.webkitDisplayingFullscreen") as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTFail("Retiring the tab must also close the WebKit video presentation")
    }

    func testSwitchingTabsDuringStalledRefreshDetachesScrollCallbacks() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("visible-with-pending-resource"))
        try await wait(model, for: "!!document.querySelector('main')")
        let web = try XCTUnwrap(model.webView)
        let control = try XCTUnwrap(web.scrollView.refreshControl as? BrowserRefreshControl)
        control.beginRefreshing()
        control.sendActions(for: .valueChanged)
        for _ in 0..<100 where server.requests.filter({ $0.path == "/visible-with-pending-resource" }).count < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertTrue(control.isRefreshing)
        XCTAssertEqual(server.requests.filter { $0.path == "/visible-with-pending-resource" }.count, 2)
        window.rootViewController = UIHostingController(rootView: Color.clear)
        for _ in 0..<100 where model.isWebViewRuntimeInstalled {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.isWebViewRuntimeInstalled)
        XCTAssertFalse(control.isRefreshing)
        XCTAssertFalse(control.allTargets.contains { $0 is WebViewRepresentable.Coordinator })
        // The reported crash occurred at the 15-second timeout with the tab offscreen.
        try await Task.sleep(for: .seconds(16))
        web.scrollView.contentInset.top += 1
        web.scrollView.contentInset.top -= 1
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        for _ in 0..<100 where !model.isWebViewRuntimeInstalled {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(model.isWebViewRuntimeInstalled)
        XCTAssertTrue(web.scrollView.refreshControl === control)
        XCTAssertEqual(control.allTargets.filter { $0 is WebViewRepresentable.Coordinator }.count, 1)
        model.loadURL(root.appendingPathComponent("destination"))
        try await wait(model, for: "!!document.getElementById('destination') && document.readyState === 'complete'")
        control.beginRefreshing()
        control.sendActions(for: .valueChanged)
        for _ in 0..<100 {
            if server.requests.filter({ $0.path == "/destination" }).count == 2, !control.isRefreshing { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(server.requests.filter { $0.path == "/destination" }.count, 2)
        XCTAssertFalse(control.isRefreshing)
    }

    func testRefreshTimeoutOnlyEndsItsOwnActivePull() async throws {
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        try await wait(model, for: "true")
        let control = try XCTUnwrap(model.webView?.scrollView.refreshControl as? BrowserRefreshControl)
        control.beginRefreshing()
        XCTAssertTrue(control.isRefreshing)
        control.scheduleTimeout(after: .seconds(1)) { _ in true }
        control.endRefreshing()
        // UIKit needs to finish removing the inset before another real pull can begin.
        try await Task.sleep(for: .milliseconds(600))
        control.beginRefreshing()
        XCTAssertTrue(control.isRefreshing)
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertTrue(control.isRefreshing, "A previous pull must not stop a new refresh")

        control.scheduleTimeout(after: .milliseconds(30)) { _ in false }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(control.isRefreshing, "A detached owner must not update the control")

        control.scheduleTimeout(after: .milliseconds(30)) { _ in true }
        for _ in 0..<50 where control.isRefreshing {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(control.isRefreshing, "Stalled loads still need a timeout")
    }

    func testPullToRefreshRevalidatesCachedPageAndResources() async throws {
        UserDefaults.standard.set(BrowserPullAction.forceReload.rawValue, forKey: BrowserPullAction.preferenceKey)
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("cache-page"))
        try await wait(model, for: "document.getElementById('revision')?.textContent === '1' && window.fixtureRevision === 1")
        let web = try XCTUnwrap(model.webView)
        // Confirm the subresource is actually cached before exercising the gesture.
        _ = try await web.callAsyncJavaScript("""
            return await new Promise((resolve, reject) => {
                const script = document.createElement('script');
                script.src = '/cache-resource.js';
                script.onload = () => resolve(true);
                script.onerror = () => reject(new Error('Script failed to load'));
                document.head.append(script);
            });
            """,
            arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(server.requests.filter { $0.path == "/cache-resource.js" }.count, 1)
        let historyCount = web.backForwardList.backList.count
        let control = try XCTUnwrap(web.scrollView.refreshControl as? BrowserRefreshControl)
        XCTAssertEqual(control.action, .forceReload)
        control.beginRefreshing()
        control.updateTopClearance(96, in: web.scrollView)
        let indicator = try XCTUnwrap(control.subviews.first { $0.accessibilityIdentifier == "browser.refresh-indicator" })
        let indicatorTop = indicator.convert(indicator.bounds, to: web.scrollView).minY
        XCTAssertGreaterThanOrEqual(indicatorTop - web.scrollView.bounds.minY, 96)
        control.sendActions(for: .valueChanged)
        try await wait(model, for: "document.getElementById('revision')?.textContent === '2' && window.fixtureRevision === 2")
        for _ in 0..<100 {
            if !control.isRefreshing { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(server.requests.filter { $0.path == "/cache-page" }.count, 2)
        XCTAssertEqual(server.requests.filter { $0.path == "/cache-resource.js" }.count, 2)
        XCTAssertFalse(control.isRefreshing)
        XCTAssertEqual(web.backForwardList.backList.count, historyCount)
    }

    func testDesktopModeReloadsCurrentPageWithDesktopPreferences() async throws {
        let html = """
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        #desktop { display: none }
        @media (min-width: 1000px) { #desktop { display: block } }
        </style>
        <p id="destination">Responsive page</p><nav id="desktop">Desktop navigation</nav>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/destination": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let storageKey = "desktop-mode-\(UUID())"
        defer {
            UserDefaults.standard.removeObject(forKey: storageKey)
            UserDefaults.standard.removeObject(forKey: storageKey + ".desktop_mode")
        }
        let manager = TabManager(storageKey: storageKey)
        let model = try XCTUnwrap(manager.activeWebViewModel)
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("destination"))
        // Measure the desktop breakpoint at 100% in this private test tab.
        if model.isPrivateBrowserTab == true, model.pageZoom != 1 { model.resetPageZoom() }
        try await wait(model, for: "!!document.getElementById('destination')")
        let web = try XCTUnwrap(model.webView)
        let initialViewport = try await web.evaluateJavaScript("innerWidth")
        let nativeWidth = try XCTUnwrap(initialViewport as? Double)
        let historyCount = web.backForwardList.backList.count

        manager.setDesktopModeEnabled(true)
        for _ in 0..<100 {
            if server.receivedRequests.filter({ $0.path == "/destination" }).count >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await wait(model, for: """
        navigator.userAgent.includes('Macintosh') && innerWidth >= 1000
        && getComputedStyle(document.getElementById('desktop')).display === 'block'
        """)
        XCTAssertEqual(web.configuration.defaultWebpagePreferences.preferredContentMode, .desktop)
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/destination" }.count, 2)
        XCTAssertTrue(server.receivedRequests.last(where: { $0.path == "/destination" })?.headers["user-agent"]?.contains("Macintosh") == true)

        manager.setDesktopModeEnabled(false)
        for _ in 0..<100 {
            if server.receivedRequests.filter({ $0.path == "/destination" }).count >= 3 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await wait(model, for: "navigator.userAgent.includes('iPhone')")
        XCTAssertEqual(web.configuration.defaultWebpagePreferences.preferredContentMode, .mobile)
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/destination" }.count, 3)
        let mobileViewport = try await web.evaluateJavaScript("innerWidth")
        let restoredWidth = try XCTUnwrap(mobileViewport as? Double)
        XCTAssertEqual(restoredWidth, nativeWidth, accuracy: 1)
        XCTAssertEqual(web.backForwardList.backList.count, historyCount)
    }

    func testRapidNavigationRefreshAndRecoveryAfterNetworkFailure() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }
        model.loadURL(root.appendingPathComponent("form"))
        model.loadURL(root.appendingPathComponent("destination"))
        try await wait(model, for: "!!document.getElementById('destination')")
        let web = try XCTUnwrap(model.webView)
        web.scrollView.refreshControl?.beginRefreshing()
        web.scrollView.refreshControl?.sendActions(for: .valueChanged)
        for _ in 0..<100 {
            if server.requests.filter({ $0.path == "/destination" }).count >= 2,
               web.scrollView.refreshControl?.isRefreshing == false { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThanOrEqual(server.requests.filter { $0.path == "/destination" }.count, 2)
        XCTAssertEqual(web.scrollView.refreshControl?.isRefreshing, false)
        model.loadURL(root.appendingPathComponent("disconnect"))
        for _ in 0..<100 {
            if model.errorMessage != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNotNil(model.errorMessage)
        model.loadURL(root.appendingPathComponent("form"))
        try await wait(model, for: "!!document.getElementById('form')")
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(web.url?.path, "/form")
    }

    func testConnectionRefusedKeepsExactAddressForRetry() async throws {
        let initialServer = try BrowsingHTTPFixture()
        let root = try await initialServer.start()
        initialServer.stop()
        let url = try XCTUnwrap(URL(string: "/collection?keyword=&page=3", relativeTo: root)?.absoluteURL)
        let port = try XCTUnwrap(root.port.flatMap { NWEndpoint.Port(rawValue: UInt16($0)) })
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }

        model.loadURL(url)
        for _ in 0..<160 where model.errorMessage == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.errorPageURL, url)
        XCTAssertFalse(model.isLoading)

        let recoveredServer = try BrowsingHTTPFixture(port: port)
        _ = try await recoveredServer.start()
        defer { recoveredServer.stop() }
        model.retryCurrentPage()
        try await wait(model, for: "!!document.getElementById('destination')")
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.currentURL, url)
        XCTAssertTrue(recoveredServer.requests.contains { $0.path == "/collection?keyword=&page=3" })
    }

    func testHTTPErrorAndInterruptedSubframeDoNotReplaceMainPage() async throws {
        let server = try BrowsingHTTPFixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { close(model, window, previous) }

        model.loadURL(root.appendingPathComponent("forbidden"))
        try await wait(model, for: "!!document.getElementById('http-status')")
        XCTAssertNil(model.errorMessage)

        model.loadURL(root.appendingPathComponent("disconnected-subframe"))
        try await wait(model, for: "document.readyState === 'complete' && !!document.getElementById('parent')")
        XCTAssertTrue(server.requests.contains { $0.path == "/disconnect" })
        XCTAssertNil(model.errorMessage)
    }
}

private final class SourceReadCountingUserScript: WKUserScript {
    private(set) var sourceReads = 0
    override var source: String {
        sourceReads += 1
        return super.source
    }
}

@MainActor
private final class DelayedHistoryDecision: NSObject, WKNavigationDelegate {
    let coordinator: WebViewRepresentable.Coordinator
    var historyPending = false
    var sawOutgoingRequest = false
    var cancelledOutgoingRequest = false
    init(coordinator: WebViewRepresentable.Coordinator) { self.coordinator = coordinator }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        coordinator.webView(webView, decidePolicyFor: action, preferences: preferences) { policy, preferences in
            if action.navigationType == .backForward, policy == .allow {
                self.historyPending = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                    decisionHandler(policy, preferences)
                }
            } else {
                if action.request.url?.path == "/receipt" {
                    self.sawOutgoingRequest = true; self.cancelledOutgoingRequest = policy == .cancel
                }
                decisionHandler(policy, preferences)
            }
        }
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { coordinator.webView(webView, didStartProvisionalNavigation: navigation) }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { coordinator.webView(webView, didCommit: navigation) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { coordinator.webView(webView, didFinish: navigation) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { coordinator.webView(webView, didFailProvisionalNavigation: navigation, withError: error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { coordinator.webView(webView, didFail: navigation, withError: error) }
}

@MainActor
private final class WebLinkNavigationObserver: NSObject, WKNavigationDelegate {
    let coordinator: WebViewRepresentable.Coordinator
    var newWindowPolicies: [WKNavigationActionPolicy] = []

    init(coordinator: WebViewRepresentable.Coordinator) { self.coordinator = coordinator }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        coordinator.webView(webView, decidePolicyFor: action, preferences: preferences) { policy, preferences in
            if action.targetFrame == nil { self.newWindowPolicies.append(policy) }
            decisionHandler(policy, preferences)
        }
    }
}

private final class BrowsingHTTPFixture: @unchecked Sendable {
    struct Request {
        let method: String
        let path: String
        let body: String
        let gpc: String?
    }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "soulo.browsing.fixture")
    private var recorded: [Request] = []
    private var connections: [NWConnection] = []
    private var startupCompleted = false
    var requests: [Request] { queue.sync { recorded } }

    init(port: NWEndpoint.Port = .any) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: port)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.startupCompleted else { return }
                switch state {
                case .ready:
                    self.startupCompleted = true
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(self.listener.port!.rawValue)")!)
                case .failed(let error):
                    self.startupCompleted = true
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.connections.append(connection)
                connection.start(queue: self.queue)
                self.receive(connection, buffered: Data())
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.sync {
            listener.cancel()
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func receive(_ connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { connection.cancel(); return }
            var bytes = buffered
            if let data { bytes.append(data) }
            guard bytes.count < 1024 * 1024 else { connection.cancel(); return }
            if let split = bytes.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: bytes[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let first = lines[0].split(separator: " ")
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let colon = line.firstIndex(of: ":") {
                        headers[String(line[..<colon]).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    }
                }
                let length = Int(headers["content-length"] ?? "0") ?? 0
                if first.count >= 2, bytes.count - split.upperBound >= length {
                    let request = Request(method: String(first[0]), path: String(first[1]),
                        body: String(decoding: bytes[split.upperBound..<split.upperBound + length], as: UTF8.self), gpc: headers["sec-gpc"])
                    self.recorded.append(request)
                    self.respond(connection, to: request)
                    return
                }
            }
            if done || error != nil { connection.cancel() }
            else { self.receive(connection, buffered: bytes) }
        }
    }

    private func respond(_ connection: NWConnection, to request: Request) {
        let body: String
        var status = "200 OK"
        var extra = ""
        var contentType = "text/html; charset=utf-8"
        switch request.path {
        case "/conservative-rules": body = """
            <main id="download-panel"><span id="ggrid" class="gg gg-play not-popup-ad">Download</span>
            <img id="portrait" src="/adpic/portrait.svg"><video id="player" controls></video>
            <form id="login"><input type="password"></form></main>
            <iframe id="normal-frame" src="/child?source=doubleclick"></iframe>
            <aside id="float-bottom-ad">Advertisement</aside>
            <script>window.fixtureScripts=0;window.fixtureFetches=0;
            ['/data?ad=normal','/proxy?url=https://doubleclick.net/content'].forEach(url=>fetch(url).then(r=>{if(r.ok)window.fixtureFetches++}));</script>
            <script src="/gg/player.js"></script><script src="/union/member.js"></script>
            <script src="/gpt.js"></script><script src="/app.js?help=googlesyndication.com"></script>
            <script src="/ads/banner.js"></script>
            """
        case "/gg/player.js", "/union/member.js", "/gpt.js", "/app.js?help=googlesyndication.com", "/ads/banner.js":
            body = "window.fixtureScripts++;"
            contentType = "application/javascript"
        case "/adpic/portrait.svg":
            body = "<svg xmlns='http://www.w3.org/2000/svg' width='16' height='16'><rect width='16' height='16' fill='green'/></svg>"
            contentType = "image/svg+xml"
        case "/hanging-resource.js": return // Keep parsing blocked until fixture teardown.
        case "/visible-with-pending-resource": body = "<main>Visible content</main><script async src='/hanging-resource.js'></script>"
        case "/empty-app-shell": body = "<body style='min-height:100vh'><main id='app'></main><script async src='/hanging-resource.js'></script></body>"
        case "/unfinished-document": body = """
            <main>Visible content</main><script>
            for (let i=0;i<10;i++) {
              const e=document.createElement('randompiece');
              e.style.cssText='position:fixed;bottom:0;width:10%;height:100px;z-index:2147483646;background-image:linear-gradient(red,red);background-position:0 0;left:'+i*10+'%';
              document.body.append(e);
            }
            </script><script src='/hanging-resource.js'></script>
            """
        case "/automatic-immediate": body = "<p id='automatic'>Stay here</p><script>location.href='/destination'</script>"
        case "/automatic-location": body = "<p id='automatic'>Stay here</p><script>setTimeout(() => location.href='/destination', 200)</script>"
        case "/automatic-meta": body = "<p id='automatic'>Stay here</p><meta http-equiv='refresh' content='1;url=/destination'>"
        case "/automatic-popup": body = """
            <p id='automatic'>Stay here</p>
            <script>
            setTimeout(() => {
                window.open('/rule-matched-popup');
                window.open('/login-popup');
            }, 200);
            </script>
            """
        case "/rule-matched-popup": body = "<p>Ad rule fixture</p>"
        case "/automatic-link": body = "<p id='automatic'>Stay here</p><a id='go' href='/destination'>Next</a><script>setTimeout(() => document.getElementById('go').click(), 200)</script>"
        case "/automatic-form": body = "<p id='automatic'>Stay here</p><form id='go' action='/destination'></form><script>setTimeout(() => document.getElementById('go').submit(), 200)</script>"
        case "/automatic-frame": body = "<p id='automatic'>Stay here</p><iframe src='/automatic-child'></iframe>"
        case "/automatic-child": body = "<script>setTimeout(() => top.location.href='/destination', 200)</script>"
        case "/cache-page":
            body = "<p id='revision'>\(recorded.filter { $0.path == request.path }.count)</p><script src='/cache-resource.js'></script>"
            extra = "Cache-Control: public, max-age=86400\r\n"
        case "/cache-resource.js":
            body = "window.fixtureRevision = \(recorded.filter { $0.path == request.path }.count);"
            contentType = "application/javascript"
            extra = "Cache-Control: public, max-age=86400\r\n"
        case "/auth-parent": body = "<button id='open-login' onclick=\"window.open('/login-popup','fixture-auth')\">Sign in</button><script>addEventListener('message', e => { if (e.origin === location.origin) window.authResult = e.data; });</script>"
        case "/login-popup": body = "<script>const shared = document.cookie.includes('fixture_session=parent'); document.cookie='fixture_login=complete; path=/'; window.opener.postMessage(shared ? 'session-shared' : 'missing-session', location.origin); window.close();</script>"
        case "/disconnect": connection.cancel(); return
        case "/forbidden":
            status = "403 Forbidden"
            body = "<p id='http-status'>A response from the server</p>"
        case "/disconnected-subframe":
            body = "<h1 id='parent'>Parent page</h1><iframe src='/disconnect'></iframe>"
        case "/redirect-hop":
            if recorded.filter({ $0.path == request.path }).count > 1 { connection.cancel(); return }
            body = "<p>Continuing</p><script>setTimeout(()=>location.assign('/destination'),200)</script>"
        case "/runtime-reuse", "/runtime-reuse-next": body = "<main>Article content</main><aside class='qa-performance-ad'>Advertisement</aside>"
        case "/dynamic", "/dynamic-next": body = "<main>Article content</main><aside id='user-chosen-panel'>Selected panel</aside>"
        case "/privacy-early": body = """
            <script>window.earlyGPC=navigator.globalPrivacyControl;window.rejectClicks=0;</script>
            <div id="cookie-banner" style="position:fixed;left:0;bottom:0;width:100%;height:120px;z-index:200">
              <p>We use cookies to personalize content.</p>
              <button onclick="window.rejectClicks++;this.parentElement.remove()">Reject optional cookies</button>
            </div>
            """
        case "/iframe": body = "<h1 id='parent'>Parent page</h1><iframe id='frame' src='/child'></iframe>"
        case "/child": body = "<p id='child'>Embedded content</p>"
        case "/delayed-form": body = "<form id='form'><input></form><script src='/delayed.js'></script>"
        case "/delayed.js":
            queue.asyncAfter(deadline: .now() + 1) {
                connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: application/javascript\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
            return
        case "/swipe-iframe": body = """
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <body style="margin:0;background:blue;height:3000px">
            <div style="background:red;height:640px"><a id="next" href="/destination">Open result</a></div>
            <script>
            window.restored = false;
            addEventListener('pageshow', event => {
                if (!event.persisted) return;
                window.restored = true;
                const frame = document.createElement('iframe');
                frame.src = '/unfinished-document';
                document.body.appendChild(frame);
            });
            </script>
            """
        case "/history-with-video", "/history-without-video": body = """
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <h1 id="history-source">Search results</h1><input id="draft">
            <a id="next" style="display:block;margin-top:650px" href="/destination">Open result</a>
            \(request.path == "/history-with-video" ? "<video controls preload='none' src='/clip.mp4'></video>" : "")
            <div style="height:3000px">More results</div>
            <script>window.documentIdentity=Math.random().toString();window.historyShows=[];
            addEventListener('pageshow',e=>window.historyShows.push(e.persisted));</script>
            """
        case "/form": body = "<form id='form' method='post' action='/submit'><input name='query' value='a+b &amp; c'><button>Submit</button></form>"
        case "/form-popup": body = "<form id='form' method='post' action='/submit' target='_blank'><input name='query' value='a+b &amp; c'><button>Submit</button></form>"
        case "/submit": body = "Redirecting"; status = "303 See Other"; extra = "Location: /receipt\r\n"
        case "/receipt": body = "<p id='receipt'>Submitted</p><a id='next' href='/destination' target='_blank'>Next page</a>"
        default: body = "<p id='destination'>Destination</p>"
        }
        let content = contentType != "text/html; charset=utf-8" ? body
            : "<!doctype html><html><head><meta name='viewport' content='width=device-width'><title>Browsing fixture</title></head><body>\(body)</body></html>"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(content.utf8.count)\r\n\(extra)Connection: close\r\n\r\n\(content)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
