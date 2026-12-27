import XCTest
import UIKit
import WebKit
import SwiftUI
@testable import Soulo

@MainActor
final class WebPageEdgeBackgroundTests: XCTestCase {
    func testTopGlassFollowsScrollDistanceAndClearsOnNavigation() {
        let model = WebViewModel()
        model.topGlass.update(distance: -20)
        XCTAssertEqual(model.topGlass.progress, 0)
        model.topGlass.update(distance: 28)
        XCTAssertEqual(model.topGlass.progress, 0.5, accuracy: 0.001)
        model.topGlass.update(distance: 200)
        XCTAssertEqual(model.topGlass.progress, 1)
        model.topGlass.update(distance: 0)
        XCTAssertEqual(model.topGlass.progress, 0)
        model.topGlass.update(distance: 72)
        model.beginPageNavigation()
        XCTAssertEqual(model.topGlass.progress, 0)
    }

    private func waitForGlass(_ glass: WebPageTopGlass, progress: CGFloat) async throws {
        for _ in 0..<100 {
            if abs(glass.progress - progress) < 0.02 { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(glass.progress, progress, accuracy: 0.02)
    }

    func testLayoutOffsetsCoalesceAndCannotOverrideNavigationOrGestures() async throws {
        let model = WebViewModel(), glass = model.topGlass
        glass.update(distance: 56, afterLayout: true)
        glass.update(distance: 28, afterLayout: true)
        XCTAssertEqual(glass.progress, 0)
        try await waitForGlass(glass, progress: 0.5)
        glass.update(distance: 56, afterLayout: true)
        model.beginPageNavigation()
        await Task.yield()
        XCTAssertEqual(glass.progress, 0)
        glass.update(distance: 28, afterLayout: true)
        glass.update(distance: 56)
        await Task.yield()
        XCTAssertEqual(glass.progress, 1)
    }

    func testViewportPageHasNoExtraScrollRangeAndCanGrowIntoAnArticle() async throws {
        try await checkViewportPage(bottom: 84)
        try await checkViewportPage(bottom: 0)
    }

    private func checkViewportPage(bottom: CGFloat) async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Extended top chrome") }
        let defaults = UserDefaults.standard, key = AppConstants.StorageKeys.extendPageBackground
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        defaults.set(true, forKey: key)
        let page = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=\(bottom > 0 ? "cover" : "auto")">
        <style>
        body { margin:0; background:white } main { height:100vh; background:black; color:white }
        button { position:fixed; top:0; right:0 }
        </style>
        <main>Player<button>Player control</button></main>
        <img hidden src="/pending.png">
        """
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/player": Data(page.utf8), "/pending.png": Data([0])], heldPaths: ["/pending.png"]
        )
        let root = try await server.start()
        defer { server.stop() }
        let model = try makeWebLayoutModel(for: root)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: AdBlockPreparedWebView(
            viewModel: model, obscuredTopInset: 144, reservedTopInset: 144, obscuredBottomInset: bottom,
            tracksPageEnd: true
        ).ignoresSafeArea())
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            model.releaseWebViewRuntime()
            previous?.makeKeyAndVisible()
        }
        model.loadURL(root.appendingPathComponent("player"))
        for _ in 0..<160 {
            if model.hasVisibleContent, model.pageEdgePalette != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(model.isLoading)
        XCTAssertFalse(model.pageFitsViewport, "A loading screen alone should not resize the document")
        XCTAssertEqual(model.topGlass.progress, 0)
        server.releaseDownloads()
        let web = try XCTUnwrap(model.webView)
        let scroll = web.scrollView
        func checkPlayer() async throws {
            // WebKit lays out 100vh asynchronously after SwiftUI changes the frame.
            for _ in 0..<120 {
                if model.pageFitsViewport, !model.isLoading, model.pageEdgePalette != nil,
                   abs(scroll.bounds.height - (window.bounds.height - 144 - bottom)) <= 1,
                   scroll.contentSize.height > 0, scroll.contentSize.height <= scroll.bounds.height + 1,
                   scroll.adjustedContentInset.bottom == 0 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let inset = scroll.adjustedContentInset
            XCTAssertTrue(model.pageFitsViewport)
            XCTAssertEqual(web.convert(web.bounds, to: window).minY, 144, accuracy: 1)
            XCTAssertEqual(scroll.bounds.height, window.bounds.height - 144 - bottom, accuracy: 1)
            XCTAssertLessThanOrEqual(scroll.contentSize.height + inset.top + inset.bottom, scroll.bounds.height + 1)
            XCTAssertEqual(scroll.contentOffset.y, 0, accuracy: 1)
            XCTAssertEqual(model.topGlass.progress, 0)
            XCTAssertLessThan(try XCTUnwrap(model.pageEdgePalette?.top[1]).luminance, 0.1)
        }
        try await checkPlayer()
        _ = try await web.evaluateJavaScript("document.querySelector('main').style.height='2800px'; true")
        for _ in 0..<80 {
            if !model.pageFitsViewport, scroll.adjustedContentInset.top > 140 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(model.pageFitsViewport)
        XCTAssertEqual(scroll.adjustedContentInset.top, 144, accuracy: 1)
        XCTAssertEqual(scroll.contentOffset.y, -144, accuracy: 1)
        XCTAssertEqual(model.topGlass.progress, 0)
        scroll.setContentOffset(CGPoint(x: 0, y: -116), animated: false)
        try await waitForGlass(model.topGlass, progress: 0.5)
        scroll.setContentOffset(CGPoint(x: 0, y: 80), animated: false)
        try await waitForGlass(model.topGlass, progress: 1)
        _ = try await web.evaluateJavaScript("document.querySelector('main').style.height='100vh'; document.body.style.overflow='hidden'; true")
        try await checkPlayer()
    }

    func testDirectPlayableMediaNavigationDoesNotShowPluginHandledLoadAsAnError() async throws {
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let server = try DownloadPlaybackHTTPFixture(files: ["/direct.mp4": Data(contentsOf: movie)])
        let base = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let model = WebViewModel(), address = base.appendingPathComponent("direct.mp4")
        model.loadURL(address)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model)); window.makeKeyAndVisible()
        defer { model.releaseWebViewRuntime(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        var ready = 0
        for _ in 0..<200 {
            ready = (try? await model.webView?.evaluateJavaScript("document.querySelector('video')?.readyState??0")) as? Int ?? 0
            if ready > 0 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThan(ready, 0, model.errorMessage ?? "Native video document did not load")
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(server.receivedRequests.contains { $0.path == "/direct.mp4" })
    }

    func testBackgroundUsesSolidColorsByDefaultAndRestoresGradientsOnDemand() throws {
        let key = AppConstants.StorageKeys.pageBackgroundGradient, defaults = UserDefaults.standard
        let previous = defaults.object(forKey: key)
        defer { defaults.set(previous, forKey: key) }
        defaults.removeObject(forKey: key)
        let red = WebPageEdgeColor(red: 1, green: 0, blue: 0)
        let green = WebPageEdgeColor(red: 0, green: 1, blue: 0)
        let blue = WebPageEdgeColor(red: 0, green: 0, blue: 1)
        let model = WebViewModel()
        model.pageEdgePalette = WebPageEdgePalette(top: [red, green, blue], bottom: [red, blue, red])
        func pixels() throws -> [UInt8] {
            let renderer = ImageRenderer(content: WebPageEdgeBackground(model: model).frame(width: 96, height: 96)); renderer.scale = 1
            let image = try XCTUnwrap(renderer.uiImage?.cgImage)
            var data = [UInt8](repeating: 0, count: 96 * 96 * 4)
            try data.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 96, height: 96, bitsPerComponent: 8,
                    bytesPerRow: 96 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 96, height: 96))
            }
            return data
        }
        let solid = try pixels()
        for row in [12, 84] {
            for channel in 0..<3 {
                XCTAssertEqual(solid[(row * 96 + 8) * 4 + channel], solid[(row * 96 + 88) * 4 + channel], "Each edge must be a single solid color by default")
            }
        }
        XCTAssertEqual(model.pageEdgePalette?.forDisplay(gradients: false).bottom, [red], "The repeated background wins over the center outlier")
        defaults.set(true, forKey: key)
        let gradient = try pixels()
        XCTAssertNotEqual(gradient, solid)
        XCTAssertEqual(model.pageEdgePalette?.top, [red, green, blue], "Display style must preserve the sampled colors and frozen-page state")
    }
    func testPageEdgeObserverCoalescesLayoutReadsAndStillDetectsHeaderChanges() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 350, height: 600))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }
        web.loadHTMLString("<body><header></header><div></div></body>", baseURL: nil)
        for _ in 0..<120 {
            if !web.isLoading, web.url != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        // Control only the timer so the real MutationObserver runs in WebKit
        // without racing a 250 ms timeout on slower devices.
        let result = try await web.callAsyncJavaScript("""
            let flush=null, reads=0;
            const setTimeout=fn=>{flush=fn;return 1;};
            const tile=document.querySelector('div'), header=document.querySelector('header');
            tile.getBoundingClientRect=()=>{reads++;return {width:10,top:100,bottom:110};};
            header.getBoundingClientRect=()=>({width:innerWidth,top:0,bottom:40});
            const change=()=>{for(let i=0;i<1000;i++)tile.style.left=i+'px';};
            \(WebPageEdgeRuntime.script(enabled: true))
            change();
            await Promise.resolve();
            const pending=reads;
            flush();flush=null;
            change();
            await Promise.resolve();
            const idle=reads-pending;
            if(flush)return [];
            header.style.background='red';
            await Promise.resolve();
            return [pending,idle,flush ? 1 : 0];
            """, arguments: [:], in: nil, contentWorld: WebPageEdgeRuntime.world)
        XCTAssertEqual(result as? [Int], [0, 1, 1])
    }

    func testFreezeAfterScrollStopsObservationAndRetainsFirstColorsUntilNewPage() async throws {
        let defaults = UserDefaults.standard
        let keys = [AppConstants.StorageKeys.extendPageBackground, AppConstants.StorageKeys.freezePageBackgroundOnScroll]
        let old = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, old) { defaults.set(value, forKey: key) } }
        keys.forEach { defaults.set(true, forKey: $0) }
        let server = try DownloadPlaybackHTTPFixture(files: ["/freeze": Data("<meta name='viewport' content='width=device-width,initial-scale=1'><body id='ready' style='margin:0;background:red;height:2400px'>First colors</body>".utf8)])
        let address = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let model = WebViewModel(), coordinator = WebViewRepresentable.Coordinator(viewModel: model)
        let messages = EdgeMessages(coordinator), configuration = WKWebViewConfiguration()
        configuration.userContentController.add(messages, contentWorld: WebPageEdgeRuntime.world, name: WebPageEdgeRuntime.handler)
        configuration.userContentController.addUserScript(WKUserScript(source: WebPageEdgeRuntime.script(enabled: true), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebPageEdgeRuntime.world))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 350, height: 600), configuration: configuration)
        model.webView = web; web.navigationDelegate = coordinator
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController(); window.rootViewController?.view.addSubview(web); window.makeKeyAndVisible()
        defer {
            configuration.userContentController.removeScriptMessageHandler(forName: WebPageEdgeRuntime.handler, contentWorld: WebPageEdgeRuntime.world)
            coordinator.invalidateObservations(); model.releaseWebViewRuntime()
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
        }
        web.load(URLRequest(url: address.appendingPathComponent("freeze")))
        for _ in 0..<120 {
            if model.pageEdgePalette != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let first = try XCTUnwrap(model.pageEdgePalette)
        XCTAssertGreaterThan(first.top[0].red, 0.9)
        web.scrollView.setContentOffset(CGPoint(x: 0, y: 120), animated: false)
        coordinator.scrollViewDidScroll(web.scrollView)
        try await Task.sleep(for: .milliseconds(350))
        let baseline = messages.count
        _ = try await web.evaluateJavaScript("for(let i=0;i<100;i++)document.body.style.background=i%2?'blue':'green';true")
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(messages.count, baseline, "Frozen pages must stop the mutation observer, not keep posting color work")
        XCTAssertEqual(model.pageEdgePalette, first)
        defaults.set(false, forKey: keys[1]); coordinator.synchronizePageEdges(on: web)
        for _ in 0..<100 {
            if (model.pageEdgePalette?.top[0].blue ?? 0) > 0.9 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThan(model.pageEdgePalette?.top[0].blue ?? 0, 0.9)
        model.beginPageNavigation()
        XCTAssertNil(model.pageEdgePalette); XCTAssertFalse(model.pageEdgesHaveScrolled)
    }

    private final class EdgeMessages: NSObject, WKScriptMessageHandler {
        let coordinator: WebViewRepresentable.Coordinator
        var count = 0
        init(_ coordinator: WebViewRepresentable.Coordinator) { self.coordinator = coordinator }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            count += 1
            coordinator.userContentController(controller, didReceive: message)
        }
    }

    func testNavigationUsesCurrentBackgroundExtensionSwitchInsteadOfInitialScriptValue() async throws {
        let defaults = UserDefaults.standard, key = AppConstants.StorageKeys.extendPageBackground
        let old = defaults.object(forKey: key)
        defer { defaults.set(old, forKey: key) }
        let html = "<meta name='viewport' content='width=device-width,initial-scale=1'><body id='ready' style='background:red'>Page edges</body>"
        let server = try DownloadPlaybackHTTPFixture(files: ["/first": Data(html.utf8), "/next": Data(html.utf8)])
        let address = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene); window.rootViewController = UIViewController(); window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }

        for initialEnabled in [false, true] {
            defaults.set(initialEnabled, forKey: key)
            let model = WebViewModel(), coordinator = WebViewRepresentable.Coordinator(viewModel: model)
            let messages = EdgeMessages(coordinator), configuration = WKWebViewConfiguration()
            let controller = configuration.userContentController
            controller.add(messages, contentWorld: WebPageEdgeRuntime.world, name: WebPageEdgeRuntime.handler)
            controller.addUserScript(WKUserScript(source: WebPageEdgeRuntime.script(enabled: initialEnabled),
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebPageEdgeRuntime.world))
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 350, height: 600), configuration: configuration)
            web.scrollView.contentInsetAdjustmentBehavior = .never
            model.webView = web; web.navigationDelegate = coordinator
            window.rootViewController?.view.addSubview(web)
            defer {
                controller.removeScriptMessageHandler(forName: WebPageEdgeRuntime.handler, contentWorld: WebPageEdgeRuntime.world)
                coordinator.invalidateObservations(); model.releaseWebViewRuntime(); web.removeFromSuperview()
            }
            func load(_ path: String) async throws {
                web.load(URLRequest(url: address.appendingPathComponent(path)))
                var ready = false
                for _ in 0..<100 {
                    let documentReady = (try? await web.evaluateJavaScript("!!document.getElementById('ready')")) as? Bool == true
                    ready = web.url?.lastPathComponent == path && !web.isLoading && documentReady
                    if ready { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTAssertTrue(ready, "The actual navigation must finish")
                try await Task.sleep(for: .milliseconds(450))
            }
            try await load("first")
            coordinator.synchronizePageEdges(on: web)
            defaults.set(!initialEnabled, forKey: key)
            coordinator.synchronizePageEdges(on: web)
            try await load("next")
            let baseline = messages.count
            _ = try await web.evaluateJavaScript("document.body.style.background='blue';true")
            try await Task.sleep(for: .milliseconds(600))
            if initialEnabled {
                XCTAssertEqual(messages.count, baseline, "After switching off, a new document must not observe page colors")
            } else {
                XCTAssertGreaterThan(messages.count, baseline, "After switching on, a new document must still observe dynamic page colors")
            }
        }
    }

    func testDominantColorRejectsTextAndCompositesTransparentPixels() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 192, height: 18)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 192, height: 18))
            UIColor.white.setFill()
            for x in stride(from: 4, to: 190, by: 19) { context.fill(CGRect(x: x, y: 0, width: 2, height: 18)) }
        }
        let colors = try XCTUnwrap(WebPageEdgePalette.edgeColors(image, base: .white))
        for color in colors { XCTAssertGreaterThan(color.red, 0.9); XCTAssertLessThan(color.green, 0.1); XCTAssertLessThan(color.blue, 0.1) }
        let format = UIGraphicsImageRendererFormat(); format.opaque = false
        let transparent = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 9), format: format).image { _ in }
        let composite = try XCTUnwrap(WebPageEdgePalette.edgeColors(transparent, base: .blue))
        XCTAssertGreaterThan(try XCTUnwrap(composite.first).blue, 0.9)
    }

    func testNativeSnapshotsRecognizeDifferentTopBottomGradientsAndDynamicChanges() async throws {
        let html = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <style>html,body{margin:0;background:white}header,footer{position:fixed;left:0;right:0;height:65px}header{top:0;background:linear-gradient(90deg,#ff0000,#ffcc00)}footer{bottom:0;background:linear-gradient(90deg,#00aa44,#0022ff)}</style>
        <header></header><main id='ready'>Rendered edge fixture</main><footer></footer>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/colors": Data(html.utf8)])
        let address = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene); window.rootViewController = UIViewController(); window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 350, height: 600))
        web.scrollView.contentInsetAdjustmentBehavior = .never
        window.rootViewController?.view.addSubview(web)
        web.load(URLRequest(url: address.appendingPathComponent("colors")))
        defer { web.stopLoading() }
        var ready = false
        for _ in 0..<100 {
            ready = (try? await web.evaluateJavaScript("!!document.getElementById('ready')")) as? Bool == true
            if ready { break }; try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(ready)
        let sampler = WebPageEdgeSampler()
        let captured = await sampler.capture(web)
        let palette = try XCTUnwrap(captured)
        XCTAssertGreaterThan(palette.top[0].red, 0.9)
        XCTAssertLessThan(palette.top[0].blue, 0.1)
        XCTAssertGreaterThan(palette.top[2].green, 0.5)
        XCTAssertGreaterThan(palette.bottom[0].green, 0.4)
        XCTAssertGreaterThan(palette.bottom[2].blue, 0.7)
        web.scrollView.contentInset.bottom = 64
        let paletteWithExtraScrollRange = await sampler.capture(web)
        XCTAssertEqual(paletteWithExtraScrollRange, palette, "Added scroll range must not move rendered edge sampling")
        _ = try await web.evaluateJavaScript("document.querySelector('header').style.background='#111111';document.querySelector('footer').style.background='#eeeeee';true")
        let changedCapture = await sampler.capture(web)
        let changed = try XCTUnwrap(changedCapture)
        XCTAssertEqual(changed.topScheme, .dark)
        XCTAssertEqual(changed.bottomScheme, .light)
        XCTAssertLessThan(changed.top[1].red, 0.1)
        XCTAssertGreaterThan(changed.bottom[1].red, 0.9)
        let attachment = XCTAttachment(image: try await web.takeSnapshot(configuration: nil)); attachment.name = "page-edge-rendered-dark-top-light-bottom"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testDisabledSamplingDoesNotChangePaletteAndNavigationClearsIt() async throws {
        let key = AppConstants.StorageKeys.extendPageBackground
        let defaults = UserDefaults.standard, old = defaults.object(forKey: key)
        defer { defaults.set(old, forKey: key) }
        defaults.set(false, forKey: key)
        let model = WebViewModel(), web = WKWebView()
        let sampler = WebPageEdgeSampler()
        sampler.schedule(on: web, model: model)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(model.pageEdgePalette)
        let color = WebPageEdgeColor(red: 1, green: 0, blue: 0)
        model.pageEdgePalette = WebPageEdgePalette(top: [color], bottom: [color])
        model.beginPageNavigation()
        XCTAssertNil(model.pageEdgePalette)
    }

    func testScrollingPastPageStartKeepsHeaderStable() async throws {
        try await checkHeaderPosition(position: "fixed")
    }

    func testStickyNavigationClearsTheStatusBar() async throws {
        try await checkHeaderPosition(position: "sticky")
    }

    func testStickyNavigationWithExplicitViewportInsets() async throws {
        try await checkHeaderPosition(position: "sticky", bottomInset: 56)
    }

    private func checkHeaderPosition(position: String, bottomInset: CGFloat = 0) async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Extended top chrome") }
        func page(_ fit: String, lead: Int = 0) -> Data {
            Data("""
            <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=\(fit)">
            <style>
            body { margin:0; height:3000px }
            header { position:\(position); top:0; left:0; width:100%; height:48px;
                     background:#00c8d6; transform:translateX(3px); transition:top 0.4s }
            </style>
            <div style="height:\(lead)px"></div>
            <header><button>Web header</button></header>
            <script>
              const header = document.querySelector('header');
              window.changes = 0;
              new MutationObserver(records => changes += records.length).observe(header, {attributes:true});
            </script>
            """.utf8)
        }
        // A sticky bar following a short masthead must remain in flow until it reaches the glass.
        let lead = position == "sticky" ? 24 : 0
        let server = try DownloadPlaybackHTTPFixture(files: ["/auto": page("auto"), "/cover": page("cover", lead: lead)])
        let root = try await server.start()
        defer { server.stop() }
        let model = try makeWebLayoutModel(for: root)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(
            viewModel: model, obscuredTopInset: 60, reservedTopInset: 100, obscuredBottomInset: bottomInset,
            fixedControlBottomInset: 60
        ).ignoresSafeArea())
        window.makeKeyAndVisible()
        defer {
            model.releaseWebViewRuntime()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for fit in ["auto", "cover"] {
            model.loadURL(root.appendingPathComponent(fit))
            for _ in 0..<150 {
                if model.hasVisibleContent, !model.isLoading, model.webView?.url?.lastPathComponent == fit { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            let web = try XCTUnwrap(model.webView)
            let scroll = web.scrollView
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(model.pageCoversSafeArea, fit == "cover")
            XCTAssertEqual(scroll.adjustedContentInset.top, 100, accuracy: 1)
            _ = try await web.evaluateCompatibleJavaScript("""
                globalThis.headerProbes = 0;
                const original = document.elementsFromPoint.bind(document);
                document.elementsFromPoint = (x, y) => {
                    if (y < 100) headerProbes++;
                    return original(x, y);
                };
                true
                """, in: nil, contentWorld: WebPageEdgeRuntime.world)
            for y in [-100, -80, -60, -55, -42, -31, -22, -10, 0, 40, 100, 0, -30, -60, -100] {
                scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                try await Task.sleep(for: .milliseconds(60))
                if y == -100 || y == 100 {
                    let snapshot = await WebPageEdgeSampler().capture(web)
                    let palette = try XCTUnwrap(snapshot)
                    let pinned = y == 100 || fit == "auto" || lead == 0
                    XCTAssertEqual(palette.hasPinnedHeader, pinned, "\(position), \(fit), offset \(y)")
                    if pinned {
                        XCTAssertLessThan(palette.top[1].red, 0.1, "\(position), \(fit), offset \(y)")
                    }
                }
                // Read the DOM after the snapshot flushes pending scroll updates.
                // In native mode scrollY includes the safe area. In cover mode
                // the header moves relative to the viewport instead.
                let top = try await web.evaluateJavaScript("scrollY + header.getBoundingClientRect().top") as? Double
                XCTAssertEqual(scroll.contentOffset.y, CGFloat(y), accuracy: 1)
                let naturalTop = Double((fit == "cover" ? lead : 0) - y)
                XCTAssertEqual(try XCTUnwrap(top) - scroll.contentOffset.y, max(60, naturalTop),
                               accuracy: 1, "\(fit), offset \(y)")
            }
            let probes = try await web.evaluateCompatibleJavaScript("headerProbes", in: nil,
                                                                    contentWorld: WebPageEdgeRuntime.world) as? Int
            let changes = try await web.evaluateJavaScript("changes") as? Int
            XCTAssertEqual(changes, 0, "Never retrigger the site's style transitions while scrolling")
            XCTAssertLessThanOrEqual(try XCTUnwrap(probes), fit == "auto" && bottomInset == 0 ? 0 : 12)
        }
    }

    func testPageStartColorIsFixedUntilNavigation() {
        let model = WebViewModel()
        let red = WebPageEdgeColor(red: 1, green: 0, blue: 0)
        let green = WebPageEdgeColor(red: 0, green: 1, blue: 0)
        model.setPageStartColor(red)
        model.pageEdgesHaveScrolled = true
        model.pageEdgePalette = WebPageEdgePalette(top: [green], bottom: [green])
        model.setPageStartColor(green)
        XCTAssertEqual(model.pageStartColor, red)
        model.beginPageNavigation()
        XCTAssertNil(model.pageStartColor)
        model.setPageStartColor(green)
        XCTAssertEqual(model.pageStartColor, green)
    }

    func testPageStartBackdropScrollsWithTheDocument() throws {
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        scroll.contentSize = CGSize(width: 320, height: 1400)
        scroll.contentInset.top = 100
        let backdrop = WebPageStartBackdrop()
        backdrop.update(in: scroll, spacing: 100, color: .systemTeal)
        let pad = try XCTUnwrap(scroll.subviews.first { $0.backgroundColor == .systemTeal })

        XCTAssertEqual(pad.frame.minY, -100)
        XCTAssertEqual(pad.frame.maxY, 0)
        scroll.setContentOffset(CGPoint(x: 0, y: -100), animated: false)
        XCTAssertEqual(pad.frame.intersection(scroll.bounds).height, 100, accuracy: 0.5)
        scroll.setContentOffset(CGPoint(x: 0, y: 40), animated: false)
        XCTAssertFalse(pad.frame.intersects(scroll.bounds))
        XCTAssertFalse(pad.isUserInteractionEnabled)

        backdrop.remove()
        XCTAssertNil(pad.superview)
    }

    func testPinnedHeaderIsOpaqueWithoutAFadeBelowTheBrowserBars() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Extended top chrome") }
        let glass = WebPageTopGlass()
        glass.update(distance: 100)
        let color = WebPageEdgeColor(red: 0, green: 0.5, blue: 1)
        let pinned = WebPageEdgePalette(top: [color, color, color], bottom: [color], hasPinnedHeader: true)
        for gradient in [false, true] {
            let view = WebPageTopBackground(glass: glass, palette: pinned.forDisplay(gradients: gradient), height: 144)
                .frame(width: 320)
            let image = try XCTUnwrap(ImageRenderer(content: view).uiImage)
            XCTAssertEqual(image.size.height, 144, "No fade below a fixed header")
            let edge = try XCTUnwrap(WebPageEdgePalette.edgeColors(image, base: .white)?[1])
            XCTAssertEqual(edge.red, 0, accuracy: 0.01)
            XCTAssertEqual(edge.blue, 1, accuracy: 0.01)
        }
        let plain = WebPageEdgePalette(top: [color], bottom: [color])
        for height: CGFloat in [60, 144] {
            for distance: CGFloat in [0, 28, 100] {
                glass.update(distance: distance)
                let view = WebPageTopBackground(glass: glass, palette: plain, height: height).frame(width: 320)
                let image = try XCTUnwrap(ImageRenderer(content: view).uiImage)
                XCTAssertEqual(image.size.height, height + (distance > 0 ? WebPageTopBackground.fadeHeight : 0),
                               "Only translucent glass fades into the page")
            }
        }
    }

    func testPinnedHeaderDoesNotExposeWhiteSpaceOnShortScroll() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Extended top chrome") }
        let defaults = UserDefaults.standard
        let key = AppConstants.StorageKeys.extendPageBackground
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        defaults.set(true, forKey: key)
        let page = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <style>
        body { margin:0; background:white }
        nav { height:48px }
        header { position:fixed; inset:0 0 auto; height:48px; background:linear-gradient(90deg,#19304e,#318978) }
        main { height:2200px; background:white }
        </style>
        <nav><header><button>Menu</button></header></nav><main>Video poster</main>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/poster": Data(page.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let model = try makeWebLayoutModel(for: root)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(
            viewModel: model, obscuredTopInset: 144, reservedTopInset: 144
        ).ignoresSafeArea())
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            model.releaseWebViewRuntime()
            previous?.makeKeyAndVisible()
        }
        model.loadURL(root.appendingPathComponent("poster"))
        for _ in 0..<160 {
            if model.pageStartColor != nil, !model.isLoading { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let web = try XCTUnwrap(model.webView)
        let start = try XCTUnwrap(model.pageStartColor)
        XCTAssertLessThan(start.red, 0.4)
        let sampler = WebPageEdgeSampler()
        for distance in [16, 80, 250] {
            web.scrollView.setContentOffset(CGPoint(x: 0, y: CGFloat(distance) - 144), animated: false)
            try await Task.sleep(for: .milliseconds(200))
            let snapshot = await sampler.capture(web)
            let palette = try XCTUnwrap(snapshot)
            XCTAssertTrue(palette.hasPinnedHeader)
            XCTAssertEqual(palette.top[1].red, start.red, accuracy: 0.05, "Do not sample the white poster behind the header")
        }
        _ = try await web.evaluateJavaScript("document.querySelector('header').style.inset='auto 0 0'; true")
        try await Task.sleep(for: .milliseconds(200))
        let footer = await sampler.capture(web)
        XCTAssertEqual(footer?.hasPinnedHeader, false, "A fixed footer must not disable top glass")
        XCTAssertGreaterThan(try XCTUnwrap(footer?.top[1]).red, 0.9)
    }

    func testChromeContrastDoesNotOverrideExplicitWebAppearance() {
        let defaults = UserDefaults.standard
        let keys = [AppConstants.StorageKeys.extendPageBackground, "appearance", AppConstants.StorageKeys.webFollowsAppColorScheme, AppConstants.StorageKeys.webForceDarkPages]
        let old = keys.map { defaults.object(forKey: $0) }
        defer { for (key,value) in zip(keys,old) { defaults.set(value, forKey: key) }; WebAppearanceService.shared.refreshFromDefaults() }
        defaults.set(true, forKey: keys[0]); defaults.set("light", forKey: keys[1]); defaults.set(true, forKey: keys[2]); defaults.set(false, forKey: keys[3])
        WebAppearanceService.shared.refreshFromDefaults()
        let web = WKWebView(); web.overrideUserInterfaceStyle = .dark
        WebAppearanceService.shared.apply(to: web)
        XCTAssertEqual(web.overrideUserInterfaceStyle, .light)
    }
}
