import SwiftUI
import WebKit
import XCTest
@testable import Soulo

@MainActor
final class HistoryRestorationTests: XCTestCase {
    func testNativeHistoryDoesNotRewriteAnExistingEntryAfterPrivacyPreferencesChange() async throws {
        let defaults = UserDefaults.standard
        let keys = ["privacy_gpc_enabled", "privacy_gpc_header_enabled_sites", "privacy_strip_tracking_parameters", "privacy_https_upgrade_enabled", "ad_block_enabled", "soulo_privacy_disabled_hosts"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        defaults.set(false, forKey: "privacy_gpc_enabled")
        defaults.set(false, forKey: "privacy_strip_tracking_parameters")
        defaults.set(false, forKey: "privacy_https_upgrade_enabled")
        defaults.set(false, forKey: "ad_block_enabled")
        defaults.set([], forKey: "soulo_privacy_disabled_hosts")
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/first": Data("<html><body><h1 id='first'>First</h1><input id='draft'><script>window.marker=42</script></body></html>".utf8),
            "/second": Data("<html><body><h1 id='second'>Second</h1></body></html>".utf8)
        ])
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        model.loadURL(URL(string: root.appendingPathComponent("first").absoluteString + "?utm_source=history")!)
        try await wait(model, "!!document.getElementById('first')")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("draft.value='Unsaved draft'; location.href='/second'")
        try await wait(model, "!!document.getElementById('second')")
        defaults.set(true, forKey: "privacy_gpc_enabled")
        defaults.set(["127.0.0.1"], forKey: "privacy_gpc_header_enabled_sites")
        defaults.set(true, forKey: "privacy_strip_tracking_parameters")
        web.goBack() // Same native traversal used by WebKit's edge gesture.
        try await wait(model, "!!document.getElementById('first')")
        XCTAssertEqual(web.url?.query, "utm_source=history")
        let draft = try await web.evaluateJavaScript("draft.value") as? String
        XCTAssertEqual(draft, "Unsaved draft")
        XCTAssertTrue(web.canGoForward, "Replacing history with load() discards forward history")
        web.goForward()
        try await wait(model, "!!document.getElementById('second')")
    }
    func testBackRecoversReadingPositionAfterVideoLinkAndLateLayout() async throws {
        try await verifyLateLayout(zoom: 1)
    }

    func testBackRecoversZoomedReadingPositionAfterVideoLinkAndLateLayout() async throws {
        try await verifyLateLayout(zoom: 1.05)
    }

    func testClearingPreviewsKeepsHistoryReadingPosition() async throws {
        try await verifyLateLayout(zoom: 1, clearPreviews: true)
    }

    private func verifyLateLayout(zoom: Double, clearPreviews: Bool = false) async throws {
        let page = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <body style="margin:0;height:4200px"><a href="/video" id="video" style="position:absolute;top:1050px">Video</a>
        <script>
        addEventListener('pageshow', () => {
          if (!sessionStorage.visited) return;
          // Exercise a nonzero, temporary scroll limit in both orientations.
          document.body.style.height=(innerHeight + 180)+'px';
          document.getElementById('video').style.display='none';
          scrollTo(0, 0);
          setTimeout(() => {
            document.body.style.height='4200px';
            document.getElementById('video').style.display='block';
            window.layoutReady = true;
          }, 420);
        });
        </script></body>
        """
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/article": Data(page.utf8),
            "/video": Data("<video></video><script>sessionStorage.visited='1'</script>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let model = try makeWebLayoutModel(for: root, zoom: zoom)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        model.loadURL(root.appendingPathComponent("article"))
        try await wait(model, "!!document.getElementById('video') && document.readyState === 'complete'")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("scrollTo(0,900);true")
        try await wait(model, "scrollY > 895")
        for _ in 0..<40 where web.scrollView.contentOffset.y < 895 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(web.pageZoom, CGFloat(zoom), accuracy: 0.001)
        let entry = try XCTUnwrap(web.backForwardList.currentItem)
        _ = try await web.evaluateJavaScript("document.getElementById('video').click();true")
        try await wait(model, "location.pathname === '/video' && sessionStorage.visited === '1'")
        if clearPreviews { model.clearSnapshotCache() }
        web.goBack()
        try await wait(model, "window.layoutReady && Math.abs(scrollY - 900) < 4")
        XCTAssertTrue(web.backForwardList.currentItem === entry)
        XCTAssertTrue(web.canGoForward)
        // User input during a later restoration must cancel all pending retries.
        let history = WebHistoryTransition()
        history.rememberPosition(in: web)
        history.willNavigateHistory(in: web, isMainFrame: true, frameURL: web.url)
        web.scrollView.setContentOffset(.zero, animated: false)
        history.restorePositionIfNeeded(in: web)
        history.recordInteraction(in: web)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertLessThanOrEqual(web.scrollView.contentOffset.y, 2)
    }

    private func wait(_ model: WebViewModel, _ script: String) async throws {
        for _ in 0..<160 {
            if (try? await model.webView?.evaluateJavaScript(script)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Page did not reach expected state: \(script)")
        throw URLError(.timedOut)
    }
}
