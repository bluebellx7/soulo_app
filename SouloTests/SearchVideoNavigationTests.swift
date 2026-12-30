import XCTest
import SwiftUI
import WebKit
@testable import Soulo

@MainActor
final class SearchVideoNavigationTests: XCTestCase {
    func testExportBrowserScriptsForIsolation() throws {
        guard ProcessInfo.processInfo.environment["SOULO_EXPORT_ISOLATION_SCRIPTS"] == "1" else { throw XCTSkip("Opt-in source export for the isolated baseline app") }
        let scripts: [[String: Any]] = [
            ["name":"selection","source":WebViewScripts.textSelection,"world":"defaultClient","end":false],
            ["name":"resources","source":WebViewScripts.mediaResourceTracking,"world":"page","end":false],
            ["name":"video","source":WebVideoOrientationRuntime.script(),"world":WebVideoOrientationRuntime.world.name!,"end":true],
            ["name":"session","source":WebMediaSession.source,"world":WebMediaSession.world.name!,"end":false],
            ["name":"ads","source":AdBlockService.adHidingScript(allowlistedHosts: []),"world":"page","end":false],
            ["name":"privacy","source":WebViewScripts.privacyProtection(gpcEnabled:true,cookieBannerHandling:true,disabledHosts:[]),"world":"page","end":false],
            ["name":"navigation","source":BrowserNavigationGesture.script,"world":BrowserNavigationGesture.world.name!,"end":false]
        ]
        let path=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("isolation-scripts.json")
        try JSONSerialization.data(withJSONObject:scripts,options:[.sortedKeys]).write(to:path,options:.atomic)
        print("ISOLATION_SCRIPT_EXPORT count=\(scripts.count) file=\(path.lastPathComponent)")
    }

    private let keys = ["ad_block_enabled", "privacy_https_upgrade_enabled", "is_incognito", BrowserDomainNavigationPolicy.preferenceKey]
    private var saved: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        for key in keys { saved[key] = UserDefaults.standard.object(forKey: key) }
        UserDefaults.standard.set(true, forKey: "ad_block_enabled")
        UserDefaults.standard.set(false, forKey: "privacy_https_upgrade_enabled")
        UserDefaults.standard.set(true, forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: BrowserDomainNavigationPolicy.preferenceKey)
    }

    override func tearDown() {
        for key in keys { UserDefaults.standard.set(saved[key], forKey: key) }
        saved.removeAll()
        super.tearDown()
    }

    func testBaiduPreviewNavigationOnlyAcceptsTheDeclaredVideoLandingPage() throws {
        let source = URL(string: "https://www.baidu.com/s?wd=movie")!
        let target = URL(string: "https://m.baidu.com/video/page?nid=15578681846704204263&sign=4568578763597138977")!
        XCTAssertEqual(BaiduSearchVideoNavigation.destination(from: source, to: target), target)
        for page in ["https://example.com/s", "https://baidu.com.evil.test/s", "https://m.baidu.com/video/page", "file:///s"] {
            XCTAssertNil(BaiduSearchVideoNavigation.destination(from: try XCTUnwrap(URL(string: page)), to: target), page)
        }
        for page in ["https://evil.test/video/page?nid=1", "https://m.baidu.com.evil.test/video/page?nid=1", "http://m.baidu.com/video/page?nid=1", "https://m.baidu.com/video/page?nid=abc", "https://m.baidu.com/s?nid=1"] {
            XCTAssertNil(BaiduSearchVideoNavigation.destination(from: source, to: try XCTUnwrap(URL(string: page))), page)
        }
    }

    func testStandaloneMP3OpensSharedPlayerInsteadOfUncontrollableWebDocument() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-mp3",
            withExtension: "mp3", subdirectory: "ReadingFixtures"))
        let server = try DownloadPlaybackHTTPFixture(files: ["/track.mp3": try Data(contentsOf: fixture)],
            responseHeaders: ["/track.mp3": ["Content-Type": "audio/mpeg"]])
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        model.loadURL(root.appendingPathComponent("track.mp3"))
        for _ in 0..<240 {
            if model.webVideoPlayback != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let request = try XCTUnwrap(model.webVideoPlayback,
            "MP3 requests: \(server.receivedRequests.map(\.path)), browser error: \(model.errorMessage ?? "none")")
        XCTAssertEqual(request.resource.kind, .audio)
        XCTAssertEqual(request.resource.url.path, "/track.mp3")
        XCTAssertFalse(request.fullscreen)
        XCTAssertFalse(model.isLoading)
        let html = HTTPURLResponse(url: root, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        let hls = HTTPURLResponse(url: root, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "audio/x-mpegurl"])!
        XCTAssertNil(BrowserDirectMediaPolicy.audioResource(for: html))
        XCTAssertNil(BrowserDirectMediaPolicy.audioResource(for: hls))
    }

    func testReloadAfterStoppingAnUncommittedResponseReloadsTheDisplayedAddress() async throws {
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        for hasPreviousDocument in [false, true] {
            let server = try DownloadPlaybackHTTPFixture(files: [
                "/first.html": Data("<h1>Previous document</h1>".utf8),
                "/held.html": Data("<h1>Held response ready</h1>".utf8)
            ], heldPaths: ["/held.html"])
            let root = try await server.start(); defer { server.stop() }
            let model = WebViewModel(), (window, previous) = try host(model)
            defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
            func eventually(_ condition: () async -> Bool) async throws {
                for _ in 0..<300 {
                    if await condition() { return }
                    try await Task.sleep(for: .milliseconds(40))
                }
                XCTFail("Stopped navigation did not reach the expected state; previous document: \(hasPreviousDocument)")
                throw URLError(.timedOut)
            }
            if hasPreviousDocument {
                model.loadURL(root.appendingPathComponent("first.html"))
                try await eventually {
                    (try? await model.webView?.evaluateJavaScript("document.body.textContent.includes('Previous document')")) as? Bool == true
                }
                _ = try await model.webView?.evaluateJavaScript("window.__stoppedReloadMarker = true")
            }
            let requested = root.appendingPathComponent("held.html")
            model.loadURL(requested)
            try await eventually {
                model.webView != nil && model.isLoading && server.receivedRequests.contains { $0.path == "/held.html" }
            }
            model.reload() // Toolbar Stop, before any response headers arrive.
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertFalse(model.isLoading)
            let displayed = try XCTUnwrap(model.currentURL)
            let countBeforeRetry = server.receivedRequests.filter { $0.path == displayed.path }.count
            print("STOP_RELOAD previous=\(hasPreviousDocument) displayed=\(displayed.path) requested=\(requested.path) web=\(model.webView?.url?.path ?? "nil")")
            server.releaseDownloads()
            model.reload() // Toolbar Reload must retry the displayed address.
            let text = displayed == requested ? "Held response ready" : "Previous document"
            try await eventually {
                guard server.receivedRequests.filter({ $0.path == displayed.path }).count > countBeforeRetry else { return false }
                guard !model.isLoading else { return false }
                return (try? await model.webView?.evaluateJavaScript("document.body.textContent.includes('\(text)') && window.__stoppedReloadMarker !== true")) as? Bool == true
            }
            XCTAssertGreaterThan(server.receivedRequests.filter { $0.path == displayed.path }.count, countBeforeRetry)
            XCTAssertEqual(model.currentURL, displayed)
            XCTAssertNil(model.errorMessage)
        }
    }

    func testStoppingBeforeRuntimeAttachmentDoesNotStartTheRequestUntilRetry() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/prepared.html": Data("<h1 id='ready'>Retry after preparation</h1>".utf8)
        ])
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel(), requested = root.appendingPathComponent("prepared.html")
        model.loadURL(requested)
        XCTAssertNil(model.webView)
        XCTAssertTrue(model.isLoading)
        model.reload() // Stop while the protection script is still being prepared.
        XCTAssertFalse(model.isLoading)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        let host = UIViewController(), web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 650))
        window.rootViewController = host; host.view.addSubview(web); window.makeKeyAndVisible()
        defer {
            window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime()
            previous?.makeKeyAndVisible()
        }
        model.webView = web // Preparation finishes after the user has stopped.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(server.receivedRequests.isEmpty, "Late attachment must not revive a stopped initial navigation")
        XCTAssertNil(web.url)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.currentURL, requested)
        model.reload() // Retry the same displayed address once explicitly requested.
        try await wait(web, for: "document.getElementById('ready')?.textContent==='Retry after preparation'")
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/prepared.html" }.count, 1)
        XCTAssertEqual(web.url, requested)
    }

    func testClickedNoOpenerLinkOpensNewTabAndKeepsParentDocument() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/music": Data("<h1 id='ready'>Music</h1><a id='card' target='_blank' rel='noopener noreferrer' href='/songs'>Songs</a>".utf8),
            "/songs": Data("<h1>Songs</h1>".utf8)
        ])
        let root = try await server.start(); defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        model.loadURL(root.appendingPathComponent("music"))
        for _ in 0..<100 {
            if let web = model.webView, (try? await web.evaluateJavaScript("!!document.getElementById('card')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let web = try XCTUnwrap(model.webView), opened = expectation(description: "Open the selected URL in a browser tab")
        let target = root.appendingPathComponent("songs")
        let observer = NotificationCenter.default.addObserver(forName: .openInNewTab, object: nil, queue: .main) { note in
            guard note.userInfo?["url"] as? URL == target else { return }
            let request = note.userInfo?["request"] as? URLRequest
            XCTAssertEqual(request?.url, target)
            XCTAssertEqual(request?.httpMethod, "GET")
            XCTAssertNil(request?.httpBody)
            opened.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        // This is the same isolated message emitted by a trusted pointer event.
        // Synthetic DOM clicks deliberately cannot manufacture one in the page world.
        _ = try await web.callAsyncJavaScript("window.webkit.messageHandlers.souloNavigationGesture.postMessage({newTab:true,link:true,event:'click',destinations:[target]});",
            arguments: ["target": target.absoluteString], in: nil, contentWorld: BrowserNavigationGesture.world)
        try await Task.sleep(for: .milliseconds(100))
        _ = try await web.evaluateJavaScript("document.getElementById('card').click();null")
        await fulfillment(of: [opened], timeout: 5)
        XCTAssertEqual(web.url?.path, "/music")
        XCTAssertFalse(web.subviews.contains { $0.subviews.contains { $0 is WKWebView } })
    }

    func testBaiduPreviewPictureResolverPreservesPlaybackAndBrowserControls() async throws {
        let web = WKWebView()
        web.loadHTMLString("""
        <div class="c-result" tpl="vid_recommend"><article rl-link-data-url="https://m.baidu.com/video/page?nid=123">
        <div data-module="top_title" id="heading"><h3><span id="title">Video title</span></h3></div>
        <div class="cos-rich-video-player" id="picture"><div id="poster"></div><video id="native"></video>
        <div class="cos-rich-video-player-controls"><div class="cos-rich-video-player-controls-btn-group"><span id="pause">Pause</span></div></div>
        <div class="cos-rich-video-player-progress"><span id="seek">Seek</span></div>
        <button id="mute">Mute</button><span role="slider" id="slider">Volume</span>
        <span data-soulo-video-rotate id="rotate">Rotate</span><a id="source" href="https://m.bilibili.com/">Source</a>
        </div></article></div>
        """, baseURL: nil)
        try await wait(web, for: "!!document.getElementById('poster') && document.readyState==='complete'")
        for id in ["heading", "title", "picture", "poster", "native", "pause", "seek", "mute", "slider", "rotate", "source"] {
            let result = try await web.callAsyncJavaScript("""
            const path=[];for(let node=document.getElementById(id);node;node=node.parentElement)path.push(node);
            return (\(BaiduSearchVideoNavigation.resolver))('https://www.baidu.com/s?wd=movie',path);
            """, arguments: ["id": id], in: nil, contentWorld: .defaultClient)
            if ["heading", "title", "picture", "poster", "native"].contains(id) {
                XCTAssertEqual(result as? String, "https://m.baidu.com/video/page?nid=123", id)
            } else { XCTAssertNil(result as? String, id) }
        }
        _ = try await web.evaluateJavaScript("document.getElementById('native').controls=true; null")
        let native = try await web.callAsyncJavaScript("""
        const path=[];for(let node=document.getElementById('native');node;node=node.parentElement)path.push(node);
        return (\(BaiduSearchVideoNavigation.resolver))('https://www.baidu.com/s',path);
        """, arguments: [:], in: nil, contentWorld: .defaultClient)
        XCTAssertNil(native as? String, "Native player controls must remain usable")
        let intent = try await web.callAsyncJavaScript("""
        document.getElementById('native').muted=true;
        return (\(BaiduSearchVideoNavigation.playbackIntent))(document.querySelector('article'));
        """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [String: Any]
        XCTAssertEqual(intent?["muted"] as? Bool, false, "An automatically muted preview must not mute explicit detail playback")
        XCTAssertEqual(intent?["playing"] as? Bool, true, "An unloaded or paused preview must not suppress explicit playback")
        XCTAssertEqual(intent?["time"] as? Double, 0)
    }

    func testPopupOpenerAndParentHistorySurviveWithAdFilteringOff() async throws {
        UserDefaults.standard.set(false, forKey: "ad_block_enabled")
        let parent = """
        <h1 id="parent">Parent document</h1>
        <div id="overlay" hidden>Popup acknowledged</div>
        <form id="form" method="post" action="/child.html" target="form-popup"><input name="value" value="kept"></form>
        <script>
        window.parentSentinel = Math.random();
        addEventListener('message', event => {
          if (event.data === 'popup-ready') {
            overlay.hidden = false;
            window.popupAcknowledged = true;
            event.source.postMessage('close-popup', '*');
          }
        });
        </script>
        """
        let child = """
        <h1>Child document</h1>
        <script>
        addEventListener('message', event => { if (event.data === 'close-popup') window.close(); });
        if (window.opener) window.opener.postMessage('popup-ready', '*');
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/parent.html": Data(parent.utf8), "/child.html": Data(child.utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer {
            window.isHidden = true; window.rootViewController = nil
            model.releaseWebViewRuntime(); previous?.makeKeyAndVisible()
        }
        let parentURL = root.appendingPathComponent("parent.html")
        model.loadURL(parentURL)
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web, for: "!!window.parentSentinel")
        let sentinel = try await web.evaluateJavaScript("parentSentinel") as? Double
        let historyCount = try await web.evaluateJavaScript("history.length") as? Int
        // A normal cross-origin script popup must have its real WindowProxy.
        // The old current-tab rewrite returned null and replaced this parent.
        for open in [
            "window.child = window.open(location.origin.replace('127.0.0.1','localhost') + '/child.html', '_blank'); window.popupReturned = !!child;",
            "window.child = window.open('about:blank', '_blank'); window.popupReturned = !!child; child.document.write(\(String(reflecting: child))); child.document.close();",
            "window.popupReturned = true; document.getElementById('form').submit();"
        ] {
            _ = try await web.evaluateJavaScript("window.popupAcknowledged=false; overlay.hidden=true; " + open + " null")
            try await wait(web, for: "window.popupReturned && window.popupAcknowledged && !overlay.hidden")
            XCTAssertEqual(web.url, parentURL)
            let currentSentinel = try await web.evaluateJavaScript("parentSentinel") as? Double
            let currentHistoryCount = try await web.evaluateJavaScript("history.length") as? Int
            XCTAssertEqual(currentSentinel, sentinel, "Popup handling must not replace or reload its opener")
            XCTAssertEqual(currentHistoryCount, historyCount, "Popup handling must not insert parent history entries")
        }
    }

    private func host(_ model: WebViewModel) throws -> (UIWindow, UIWindow?) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        window.makeKeyAndVisible()
        return (window, previous)
    }

    private func wait(_ web: WKWebView, for expression: String) async throws {
        for _ in 0..<200 {
            if (try? await web.evaluateJavaScript(expression)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Video condition timed out: \(expression), URL: \(String(describing: web.url))")
        throw URLError(.timedOut)
    }

    private func fixture(crossOrigin: Bool = false, destinationAutoplay: Bool = true, pauseAfterStartup: Bool = false) throws -> DownloadPlaybackHTTPFixture {
        let video = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures")))
        let player = "<video id='v' muted autoplay loop playsinline src='/clip.mp4' style='width:280px;height:160px'></video>"
        let detailPlayer = destinationAutoplay ? player : player.replacingOccurrences(of: "muted autoplay", with: "muted")
        let preview = crossOrigin ? """
            <script>addEventListener('message',e=>{if(typeof e.data.oldPaused==='boolean')window.__oldPaused=e.data.oldPaused;});</script>
            <iframe id='frame'></iframe><script>frame.src=location.origin.replace('127.0.0.1','localhost')+'/child.html';</script>
            """ : player + "<iframe id='frame' src='/empty.html'></iframe>"
        return try DownloadPlaybackHTTPFixture(files: [
            "/preview.html":Data(("<meta name='viewport' content='width=device-width,initial-scale=1'>" + preview + "<a id='next' href='/detail.html'>Video detail</a><a id='anchor' href='#section'>Section</a>").utf8),
            "/child.html":Data((player + "<script>setInterval(()=>parent.postMessage({oldPaused:v.paused},'*'),50);</script>").utf8),
            "/empty.html":Data("<p>Embedded page</p>".utf8),
            "/detail.html":Data(("<h1 id='detail'>Video detail</h1>" + detailPlayer + (pauseAfterStartup ? "<script>v.addEventListener('canplay',()=>setTimeout(()=>v.pause(),0),{once:true});</script>" : "")).utf8),
            "/clip.mp4":video
        ], heldPaths:["/detail.html"])
    }

    func testConsentInspectionDoesNotCreateHiddenAudiblePlayers() async throws {
        let video = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures")))
        let html = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <div style="position:fixed;z-index:999;width:320px;height:220px;top:0;left:0">
        <video id="v" autoplay loop playsinline src="/clip.mp4" style="width:320px;height:180px"></video>
        <span>Video player with runtime mute state</span></div>
        <script>v.muted=true;window.clonedMedia=[];
        const clone=Node.prototype.cloneNode;
        Node.prototype.cloneNode=function(deep){
          const result=clone.call(this,deep);
          const media=[...(result.querySelectorAll?.('video,audio')||[])];
          if(result.matches?.('video,audio'))media.push(result);
          clonedMedia.push(...media);return result;
        };</script>
        """
        let server = try DownloadPlaybackHTTPFixture(files:["/index.html":Data(html.utf8),"/clip.mp4":video])
        let root = try await server.start(); defer { server.stop() }
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame:CGRect(x:0,y:0,width:390,height:650),configuration:configuration)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene:scene), host = UIViewController()
        window.rootViewController=host;window.makeKeyAndVisible();host.view.addSubview(web)
        defer { web.setAllMediaPlaybackSuspended(true,completionHandler:nil);window.isHidden=true;previous?.makeKeyAndVisible() }
        web.load(URLRequest(url:root.appendingPathComponent("index.html")))
        try await wait(web,for:"window.v?.currentTime > 0.1 && !v.paused && v.muted")
        _ = try await web.evaluateJavaScript(WebViewScripts.privacyProtection(gpcEnabled:true,cookieBannerHandling:true,disabledHosts:[]))
        try await Task.sleep(for:.seconds(4))
        _ = try await web.evaluateJavaScript("v.pause()")
        try await Task.sleep(for:.seconds(1))
        let result = try await web.evaluateJavaScript("({original:{paused:v.paused,muted:v.muted,time:v.currentTime},clones:clonedMedia.map(m=>({connected:m.isConnected,paused:m.paused,muted:m.muted,time:m.currentTime,ready:m.readyState}))})") as? [String:Any]
        print("CONSENT_MEDIA_CLONES \(result ?? [:])")
        let clones = result?["clones"] as? [[String:Any]] ?? []
        XCTAssertFalse(clones.contains { $0["paused"] as? Bool == false && $0["muted"] as? Bool == false }, "Consent inspection must not create detached audible media: \(result ?? [:])")
        let nativeState = await withCheckedContinuation { continuation in
            web.requestMediaPlaybackState { continuation.resume(returning:$0) }
        }
        XCTAssertEqual(nativeState,.paused,"Pausing the visible player must leave no hidden playback")
        _ = try await web.evaluateJavaScript("clonedMedia.forEach(m=>{m.pause();m.removeAttribute('src');m.load()})")
    }

    func testNativeAndPageLinkNavigationKeepWebKitMediaLifecycleUntilCommit() async throws {
        for native in [false,true] { try await checkNavigation(native:native,crossOrigin:false) }
    }

    func testCrossOriginPreviewNavigationLeavesDestinationAutoplayAvailable() async throws {
        try await checkNavigation(native:false,crossOrigin:true)
    }

    func testPreviewPlayCallsDuringPendingNavigationDoNotLeakSuspension() async throws {
        try await checkNavigation(native: false, crossOrigin: false, restartPreview: true)
    }

    func testHistoryNavigationPreservesNativePlaybackAndInactiveTabSuspension() async throws {
        let server = try fixture(), root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        model.loadURL(root.appendingPathComponent("preview.html"))
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web, for: "v.currentTime > 0.1 && !v.paused")
        model.mediaSession.beginNavigation(to: root.appendingPathComponent("detail.html"), navigationType: .backForward)
        let active: WKMediaPlaybackState = await withCheckedContinuation { continuation in
            web.requestMediaPlaybackState { continuation.resume(returning: $0) }
        }
        XCTAssertNotEqual(active, .suspended, "Interactive Back must not add a global media hold")
        model.mediaSession.setActive(false)
        model.mediaSession.beginNavigation(to: root.appendingPathComponent("detail.html"), navigationType: .backForward)
        let inactive: WKMediaPlaybackState = await withCheckedContinuation { continuation in
            web.requestMediaPlaybackState { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(inactive, .suspended, "History navigation must preserve an inactive tab's suspension")
    }

    func testAutomaticMiniPausesOnlyItsDocumentAndBalancesOtherSuspensions() async throws {
        let server = try fixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        let page = root.appendingPathComponent("preview.html")
        model.loadURL(page)
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web, for: "document.getElementById('v')?.currentTime > 0.1 && !v.paused")
        let resource = WebMediaResource(kind: .video, url: root.appendingPathComponent("clip.mp4"), title: "Mini", posterURL: nil)
        let context = WebMediaPlaybackContext(resource: resource, pageURL: page, sourceWebView: web, episodeList: nil)
        context.automaticMiniSource = model.mediaSession
        model.mediaSession.beginAutomaticMiniPlayback(context)
        try await wait(web, for: "v.paused")
        let destination = root.appendingPathComponent("detail.html")
        model.mediaSession.beginNavigation(to: destination)
        model.mediaSession.cancelNavigation()
        model.mediaSession.setActive(false)
        model.mediaSession.setActive(true)
        WebMediaSession.setFullscreenPlayback(true, owner: context)
        WebMediaSession.setFullscreenPlayback(false, owner: context)
        _ = try await web.evaluateJavaScript("v.play().catch(()=>{}); null")
        try await Task.sleep(for: .milliseconds(300))
        let paused = try await web.evaluateJavaScript("v.paused") as? Bool
        XCTAssertEqual(paused, true)
        model.mediaSession.setActive(false)
        model.mediaSession.endAutomaticMiniPlayback()
        let inactive: WKMediaPlaybackState = await withCheckedContinuation { continuation in
            web.requestMediaPlaybackState { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(inactive, .suspended)
        model.mediaSession.setActive(true)
        _ = try await web.evaluateJavaScript("v.play().catch(()=>{}); null")
        try await wait(web, for: "!v.paused")
        context.automaticMiniSource = model.mediaSession
        model.mediaSession.beginAutomaticMiniPlayback(context)
        server.releaseDownloads()
        model.loadURL(destination)
        try await wait(web, for: "!!document.getElementById('detail') && !v.paused && v.currentTime > 0")
        XCTAssertNil(context.automaticMiniSource)
    }

    func testNavigationSuspensionBalancesWithTabSwitchesAndCancellation() async throws {
        let server = try fixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        model.loadURL(root.appendingPathComponent("preview.html"))
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web, for: "document.getElementById('v')?.currentTime > 0.1 && !v.paused")
        let destination = root.appendingPathComponent("detail.html")
        model.loadURL(destination)
        try await wait(web, for: "v.readyState>=2 && v.currentSrc.endsWith('/clip.mp4')")
        for _ in 0..<3 {
            model.mediaSession.beginNavigation(to: destination)
            model.mediaSession.setActive(false)
            model.mediaSession.setActive(true)
        }
        model.reload() // While loading this is the toolbar's Stop action.
        _ = try await web.evaluateJavaScript("v.play().catch(()=>{}); null")
        try await wait(web, for: "!v.paused")
        model.loadURL(destination)
        try await wait(web, for: "v.readyState>=2 && v.currentSrc.endsWith('/clip.mp4')")
        model.mediaSession.setActive(false)
        server.releaseDownloads()
        try await wait(web, for: "!!document.getElementById('detail') && v.readyState>=2")
        try await Task.sleep(for: .milliseconds(200))
        let start = try await web.evaluateJavaScript("v.currentTime") as? Double
        try await Task.sleep(for: .milliseconds(300))
        let end = try await web.evaluateJavaScript("v.currentTime") as? Double
        XCTAssertEqual(try XCTUnwrap(start), try XCTUnwrap(end), accuracy: 0.1, "A commit must not resume an inactive tab")
        model.mediaSession.setActive(true)
        let state: WKMediaPlaybackState = await withCheckedContinuation { continuation in
            web.requestMediaPlaybackState { continuation.resume(returning: $0) }
        }
        XCTAssertNotEqual(state, .suspended, "Tab activation must release the one shared suspension")
        // A document first loaded in an inactive tab may require a fresh play
        // request. It must be playable once active, without a leaked suspend.
        _ = try await web.evaluateJavaScript("v.play().catch(()=>{}); null")
        try await wait(web, for: "!v.paused && v.currentTime > 0.2")
    }

    private func checkNavigation(native: Bool, crossOrigin: Bool, restartPreview: Bool = false) async throws {
        let server = try fixture(crossOrigin:crossOrigin)
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window,previous) = try host(model)
        defer { window.isHidden=true; window.rootViewController=nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        model.loadURL(root.appendingPathComponent("preview.html"))
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for:.milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web,for:crossOrigin ? "window.__oldPaused===false" : "document.getElementById('v')?.paused===false")
        if restartPreview {
            _ = try await web.evaluateJavaScript("v.addEventListener('pause',()=>setTimeout(()=>v.play().catch(()=>{}),40)); null")
        }
        if native { model.loadURL(root.appendingPathComponent("detail.html")) }
        else { _ = try await web.evaluateJavaScript("document.getElementById('next').click()") }
        // A provisional response can be stopped. Keep the original source and
        // leave foreground playback/teardown to WebKit, including its BFCache.
        try await wait(web,for:crossOrigin ? "typeof window.__oldPaused==='boolean'" : "document.getElementById('v')?.readyState>=2 && v.currentSrc.endsWith('/clip.mp4')")
        if restartPreview {
            _ = try await web.evaluateJavaScript("v.pause();v.play().catch(()=>{});null")
            try await Task.sleep(for: .milliseconds(400))
        }
        let state: WKMediaPlaybackState = await withCheckedContinuation { continuation in
            web.requestMediaPlaybackState { continuation.resume(returning: $0) }
        }
        XCTAssertNotEqual(state, .suspended, "Foreground navigation must not globally suspend the next document")
        XCTAssertTrue(model.mediaSession.isActive, "Navigation must not suspend the next document")
        server.releaseDownloads()
        try await wait(web,for:"!!document.getElementById('detail') && document.getElementById('v')?.paused===false")
        XCTAssertNil(model.errorMessage)
    }

    func testHashLinksSubframesAndBlockedPopupsDoNotStopTheCurrentVideo() async throws {
        let server = try fixture()
        let root = try await server.start()
        // Some WebKit versions start with a full-file request. Keep this
        // navigation test independent from the fixture's slow-download mode.
        server.releaseDownloads()
        UserDefaults.standard.set(true, forKey: BrowserDomainNavigationPolicy.preferenceKey)
        defer { server.stop() }
        let model = WebViewModel()
        let (window,previous) = try host(model)
        defer { window.isHidden=true; window.rootViewController=nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        model.loadURL(root.appendingPathComponent("preview.html"))
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for:.milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web,for:"document.getElementById('v')?.paused===false && !!document.getElementById('anchor')")
        _ = try await web.evaluateJavaScript("document.getElementById('anchor').click(); null")
        try await wait(web,for:"location.hash==='#section' && v.paused===false")
        _ = try await web.evaluateJavaScript("document.getElementById('frame').src='/empty.html?next=1'; null")
        try await Task.sleep(for:.milliseconds(300))
        let afterFrame = try await web.evaluateJavaScript("v.paused===false") as? Bool
        XCTAssertEqual(afterFrame,true,"Subframe navigation must preserve main-frame playback")
        _ = try await web.evaluateJavaScript("window.open(location.origin.replace('127.0.0.1','localhost') + '/empty.html','_blank'); null")
        for _ in 0..<200 where model.domainNavigationConfirmation == nil { try await Task.sleep(for: .milliseconds(25)) }
        let confirmation = try XCTUnwrap(model.domainNavigationConfirmation)
        XCTAssertEqual(confirmation.destinationURL.host, "localhost")
        model.resolveDomainNavigationConfirmation(id: confirmation.id, allowed: false)
        let playing = try await web.evaluateJavaScript("v.paused===false") as? Bool
        XCTAssertEqual(playing,true,"Rejected popup must preserve main-frame playback")
        XCTAssertEqual(web.url?.host,root.host)
    }

    func testFragmentChangesAndAppHandoffsAreNotDocumentReplacements() {
        let page = URL(string:"https://example.com/video#first")!
        for type in [WKNavigationType.linkActivated,.other,.backForward] {
            XCTAssertFalse(WebMediaSession.replacesDocument(from:page,to:URL(string:"https://example.com/video#second")!,navigationType:type))
        }
        XCTAssertFalse(WebMediaSession.replacesDocument(from:page,to:URL(string:"baiduboxapp://video/detail")!,navigationType:.other))
        XCTAssertTrue(WebMediaSession.replacesDocument(from:page,to:page,navigationType:.reload))
        XCTAssertTrue(WebMediaSession.replacesDocument(from:page,to:URL(string:"https://example.com/next")!,navigationType:.linkActivated))
    }

    func testRemovedPreviewStopsAndMovingTheConnectedPlayerPreservesPlayback() async throws {
        let server = try fixture()
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        model.loadURL(root.appendingPathComponent("preview.html"))
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web, for: "document.getElementById('v')?.paused===false")
        _ = try await web.evaluateJavaScript("const holder=document.createElement('div');document.body.prepend(holder);holder.append(v);null")
        try await Task.sleep(for: .milliseconds(200))
        let moving = try await web.evaluateJavaScript("v.isConnected && !v.paused") as? Bool
        XCTAssertEqual(moving, true)
        _ = try await web.evaluateJavaScript("window.__removedPreview=v;v.remove();null")
        try await wait(web, for: "!__removedPreview.isConnected && __removedPreview.paused")
    }

    func testRetiredWebViewCannotKeepPlayingAfterRuntimeReleaseOrRebuild() async throws {
        for rebuild in [false, true] {
            let server = try fixture()
            let root = try await server.start()
            defer { server.stop() }
            let model = WebViewModel()
            let (window, previous) = try host(model)
            defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
            model.loadURL(root.appendingPathComponent("preview.html"))
            for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
            let old = try XCTUnwrap(model.webView)
            try await wait(old, for: "document.getElementById('v')?.currentTime > 0.1 && !v.paused")
            if rebuild { model.rebuildWebViewRuntime() }
            else { model.releaseWebViewRuntime() }
            try await Task.sleep(for: .milliseconds(200))
            let startValue = try await old.evaluateJavaScript("v.currentTime")
            let start = try XCTUnwrap(startValue as? Double)
            _ = try await old.evaluateJavaScript("v.play().catch(()=>{}); null")
            try await Task.sleep(for: .milliseconds(600))
            let endValue = try await old.evaluateJavaScript("v.currentTime")
            let end = try XCTUnwrap(endValue as? Double)
            XCTAssertEqual(end, start, accuracy: 0.1, "Retired WebView kept playing after \(rebuild ? "rebuild" : "release")")
        }
    }

    func testHandoffPreservesOriginalSourceAndStartsDetailsWithTheChosenSoundState() async throws {
        for muted in [false, true] {
            let server = try fixture(destinationAutoplay: false, pauseAfterStartup: true)
            let root = try await server.start()
            defer { server.stop() }
            let model = WebViewModel()
            let (window, previous) = try host(model)
            defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
            for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
            let web = try XCTUnwrap(model.webView), probe = SearchMediaLifecycleProbe()
            let controller = web.configuration.userContentController
            controller.add(probe, contentWorld: WebMediaSession.world, name: "qaMediaLifecycle")
            controller.addUserScript(WKUserScript(source: SearchMediaLifecycleProbe.source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: WebMediaSession.world))
            defer { controller.removeScriptMessageHandler(forName: "qaMediaLifecycle", contentWorld: WebMediaSession.world) }
            model.loadURL(root.appendingPathComponent("preview.html"))
            try await wait(web, for: "!!document.getElementById('v')")
            _ = try await web.evaluateJavaScript("v.play().catch(()=>{}); null")
            try await wait(web, for: "document.getElementById('v')?.readyState>=2 && !v.paused")
            _ = try await web.callAsyncJavaScript("v.currentTime=4;v.volume=0.65;v.muted=muted;await v.play();return true", arguments: ["muted": muted], in: nil, contentWorld: .defaultClient)
            let values = try await web.evaluateJavaScript("({time:v.currentTime,duration:v.duration,volume:v.volume,muted:v.muted,playing:!v.paused})") as? [String: Any]
            let target = root.appendingPathComponent("detail.html")
            let handoff = try XCTUnwrap(WebMediaPlaybackHandoff(target: target, values: try XCTUnwrap(values)))
            model.loadVideoDetail(target, mediaHandoff: handoff)
            try await wait(web, for: "document.getElementById('v')?.readyState>=2 && v.currentSrc.endsWith('/clip.mp4')")
            server.releaseDownloads()
            try await wait(web, for: "!!document.getElementById('detail') && !v.paused && v.currentTime>=4 && v.muted===\(muted)")
            let volume = try await web.evaluateJavaScript("v.volume") as? Double
            XCTAssertEqual(try XCTUnwrap(volume), handoff.volume, accuracy: 0.01)
            let hidden = probe.events.first { $0["event"] as? String == "pagehide" && ($0["url"] as? String)?.contains("preview.html") == true }
            let media = try XCTUnwrap(hidden?["media"] as? [[String: Any]])
            XCTAssertFalse(media.isEmpty, "The outgoing document must report its lifecycle checkpoint")
            XCTAssertTrue(media.allSatisfy { $0["configuredSource"] as? Bool == true }, "Native navigation must preserve sources for WebKit history restoration")
            web.goBack()
            try await wait(web, for: "location.pathname==='/preview.html' && document.getElementById('v')?.readyState>=2")
            let restoredSource = try await web.evaluateJavaScript("v.currentSrc.endsWith('/clip.mp4')") as? Bool
            XCTAssertEqual(restoredSource, true, "Back navigation must restore the released source")
        }
    }

    func testCancellingVideoDetailPreservesThePreviewSourcePositionAndPlaybackIntent() async throws {
        for playing in [true, false] {
            let server = try fixture()
            let root = try await server.start()
            defer { server.stop() }
            let model = WebViewModel()
            let (window, previous) = try host(model)
            defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
            model.loadURL(root.appendingPathComponent("preview.html"))
            for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
            let web = try XCTUnwrap(model.webView)
            try await wait(web, for: "document.getElementById('v')?.readyState>=2 && !v.paused")
            _ = try await web.callAsyncJavaScript("v.currentTime=2;if(playing){await v.play();}else{v.pause();}return true",
                                                 arguments: ["playing": playing], in: nil, contentWorld: .defaultClient)
            try await wait(web, for: "v.currentTime>=2 && v.paused===\(!playing)")
            let target = root.appendingPathComponent("detail.html")
            let handoff = try XCTUnwrap(WebMediaPlaybackHandoff(target: target,
                values: ["time": 2.0, "duration": 8.0, "volume": 1.0, "muted": true, "playing": playing]))
            model.loadVideoDetail(target, mediaHandoff: handoff)
            // WebKit owns provisional navigation and BFCache. Releasing src here
            // would destroy the preview that Stop must keep available.
            for _ in 0..<300 where !server.receivedRequests.contains(where: { $0.path == "/detail.html" }) {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(server.receivedRequests.contains { $0.path == "/detail.html" })
            XCTAssertTrue(model.isLoading)
            model.reload() // Stop the held response.
            try await wait(web, for: "location.pathname==='/preview.html' && v.readyState>=2 && v.currentSrc.endsWith('/clip.mp4') && v.paused===\(!playing)")
            let startValue = try await web.evaluateJavaScript("v.currentTime")
            let start = try XCTUnwrap(startValue as? Double)
            XCTAssertGreaterThanOrEqual(start, 1.9, "Cancelling must not reset the preview's position")
            try await Task.sleep(for: .milliseconds(350))
            let endValue = try await web.evaluateJavaScript("v.currentTime")
            let end = try XCTUnwrap(endValue as? Double)
            if playing { try await wait(web, for: "v.currentTime > \(start + 0.15) && !v.paused") }
            else { XCTAssertEqual(end, start, accuracy: 0.1) }
            XCTAssertFalse(model.isLoading)
        }
    }

    func testLiveBaiduDocumentMediaHandoffAndSound() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_SEARCH_VIDEO_QA"] == "1" else { throw XCTSkip("Opt-in real media lifecycle check") }
        if ProcessInfo.processInfo.environment["SOULO_MEDIA_NORMAL_QA"] == "1" {
            UserDefaults.standard.set(false, forKey: "is_incognito")
        }
        let model = WebViewModel()
        let (window, previous) = try host(model)
        defer { window.isHidden = true; window.rootViewController = nil; model.releaseWebViewRuntime(); previous?.makeKeyAndVisible() }
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(20)) }
        let web = try XCTUnwrap(model.webView)
        let probe = SearchMediaLifecycleProbe()
        let controller = web.configuration.userContentController
        controller.add(probe, name: "qaMediaLifecycle")
        controller.addUserScript(WKUserScript(source: SearchMediaLifecycleProbe.source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        defer { controller.removeScriptMessageHandler(forName: "qaMediaLifecycle") }
        var search = URLComponents(string: "https://www.baidu.com/s")!
        search.queryItems = [URLQueryItem(name: "wd", value: "20201年喜剧电影解说")]
        model.loadURL(try XCTUnwrap(search.url))
        func eventually(_ expression: String) async throws {
            for _ in 0..<1000 {
                if (try? await web.evaluateJavaScript(expression)) as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTFail("Live condition failed: \(expression)")
            throw URLError(.timedOut)
        }
        try await eventually("!!document.querySelector('.c-result[tpl=vid_recommend] article[rl-link-data-url]')")
        _ = try await web.evaluateJavaScript("document.querySelector('.c-result[tpl=vid_recommend] article[rl-link-data-url]').scrollIntoView({block:'center'}); null")
        try await eventually("[...document.querySelectorAll('video')].some(v=>!v.paused && v.currentTime>0.2)")
        try await Task.sleep(for: .seconds(10))
        let sourceValue = try await web.evaluateJavaScript("window.__qaMediaDocumentID")
        let sourceID = try XCTUnwrap(sourceValue as? String)
        print("LIVE_MEDIA_SOURCE \(try await web.evaluateJavaScript(SearchMediaLifecycleProbe.snapshot))")
        let sourceTimeValue = try await web.evaluateJavaScript("document.querySelector('video').currentTime")
        let sourceTime = try XCTUnwrap(sourceTimeValue as? Double)
        let sourceMuted = try await web.evaluateJavaScript("document.querySelector('video').muted") as? Bool
        XCTAssertEqual(sourceMuted, true, "Reproduce the default muted search preview")
        let eventsBeforeNavigation = probe.events.count
        // Use the production producer with the unchanged, muted preview.
        // Hardware-trusted clicking and native message routing are checked by
        // the separate title/picture UI tests, without rewriting isTrusted.
        let values = try await web.callAsyncJavaScript("""
        const card=document.querySelector('.c-result[tpl=vid_recommend] article[rl-link-data-url]');
        return {target:card.getAttribute('rl-link-data-url'),intent:(\(BaiduSearchVideoNavigation.playbackIntent))(card)};
        """, arguments: [:], in: nil, contentWorld: BrowserNavigationGesture.world) as? [String: Any]
        let target = try XCTUnwrap((values?["target"] as? String).flatMap(URL.init(string:)))
        let intent = try XCTUnwrap(values?["intent"] as? [String: Any])
        let handoff = try XCTUnwrap(WebMediaPlaybackHandoff(target: target, values: intent))
        XCTAssertFalse(handoff.muted)
        model.loadVideoDetail(target, mediaHandoff: handoff)
        try await eventually("location.hostname==='m.baidu.com' && !!document.querySelector('video') && document.querySelector('video').readyState>=2")
        try await Task.sleep(for: .seconds(2))
        print("LIVE_MEDIA_DESTINATION \(try await web.evaluateJavaScript(SearchMediaLifecycleProbe.snapshot))")
        let hasPreview = web.subviews.contains { $0.accessibilityIdentifier == "browser.navigation-preview" }
        print("LIVE_MEDIA_NATIVE active=\(model.mediaSession.isActive) player=\(MediaSession.shared.playing) preview=\(hasPreview)")
        let start = try await web.evaluateJavaScript("document.querySelector('video').currentTime") as? Double
        try await Task.sleep(for: .seconds(2))
        let end = try await web.evaluateJavaScript("document.querySelector('video').currentTime") as? Double
        let audible = try await web.evaluateJavaScript("[...document.querySelectorAll('video')].some(v=>!v.paused && !v.muted && v.volume>0)") as? Bool
        print("LIVE_MEDIA_AFTER_PLAY \(try await web.evaluateJavaScript(SearchMediaLifecycleProbe.snapshot))")
        let oldEvents = probe.events.dropFirst(eventsBeforeNavigation).filter { $0["doc"] as? String == sourceID }
        print("LIVE_MEDIA_OLD_AFTER_COMMIT \(oldEvents)")
        let report = XCTAttachment(string: String(describing: probe.events)); report.name = "document-media-events"; report.lifetime = .keepAlways; add(report)
        let activeOldMedia = oldEvents.flatMap { $0["media"] as? [[String: Any]] ?? [] }.filter {
            $0["paused"] as? Bool == false && ($0["ready"] as? Int ?? 0) >= 2
        }
        XCTAssertTrue(activeOldMedia.isEmpty, "The outgoing document actually played after resource release: \(activeOldMedia)")
        XCTAssertFalse(web.subviews.contains { $0.accessibilityIdentifier == "browser.navigation-preview" }, "Old page still covers the destination player")
        XCTAssertEqual(audible, true)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(start), sourceTime - 0.5, "The same video must retain the preview position")
        XCTAssertGreaterThan(try XCTUnwrap(end), try XCTUnwrap(start) + 0.3)
        let iconMuted = "(()=>{const icon=document.querySelector('[class*=voiceControlContainer] [class*=voiceOffSvg]');return !!icon && getComputedStyle(icon).display!=='none';})()"
        let initialIcon = try await web.evaluateJavaScript(iconMuted) as? Bool
        XCTAssertEqual(initialIcon, false, "The custom sound icon must agree with audible playback")
        for muted in [true, false, true, false] {
            _ = try await web.evaluateJavaScript("document.querySelector('[class*=voiceControlContainer]').click();null")
            try await eventually("document.querySelector('video').muted===\(muted) && (\(iconMuted))===\(muted)")
            let activeSound = try await web.evaluateJavaScript("[...document.querySelectorAll('video,audio')].some(m=>!m.paused&&!m.muted&&m.volume>0)") as? Bool
            XCTAssertEqual(activeSound, !muted, "The website's own sound button must control actual audio")
        }
        // The real UI test uses trusted touches. This programmatic control
        // click waits until the startup retry has expired before testing pause.
        try await Task.sleep(for: .seconds(2))
        _ = try await web.evaluateJavaScript("document.querySelector('[class*=playControlContainer]').click();null")
        try await eventually("document.querySelector('video').paused")
        let pausedTime = try await web.evaluateJavaScript("document.querySelector('video').currentTime") as? Double
        try await Task.sleep(for: .milliseconds(500))
        let stillTime = try await web.evaluateJavaScript("document.querySelector('video').currentTime") as? Double
        XCTAssertEqual(try XCTUnwrap(pausedTime), try XCTUnwrap(stillTime), accuracy: 0.1)
        let nativeState: WKMediaPlaybackState = await withCheckedContinuation { continuation in
            web.requestMediaPlaybackState { continuation.resume(returning: $0) }
        }
        XCTAssertNotEqual(nativeState, .playing, "Pausing the detail must leave no active WebKit playback")
        print("LIVE_MEDIA_CONTROL_CHECKS mute/unmute=4 pauseStopped=true nativeState=\(nativeState.rawValue)")
    }
}

@MainActor private final class SearchMediaLifecycleProbe: NSObject, WKScriptMessageHandler {
    var events: [[String: Any]] = []
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let value = message.body as? [String: Any], events.count < 1000 { events.append(value) }
    }
    static let snapshot = #"""
    JSON.stringify({doc:window.__qaMediaDocumentID,url:location.href,visibility:document.visibilityState,videos:[...document.querySelectorAll('video,audio')].map(v=>({time:v.currentTime,paused:v.paused,muted:v.muted,defaultMuted:v.defaultMuted,volume:v.volume,ready:v.readyState,connected:v.isConnected,rect:v.getBoundingClientRect().toJSON(),error:v.error?.message}))})
    """#
    static let source = #"""
    (()=>{
      const doc=crypto.randomUUID();window.__qaMediaDocumentID=doc;
      const send=event=>{try{webkit.messageHandlers.qaMediaLifecycle.postMessage({doc,event,url:location.href,time:performance.now(),media:[...document.querySelectorAll('video,audio')].map(v=>({time:v.currentTime,paused:v.paused,muted:v.muted,volume:v.volume,ready:v.readyState,hasSource:!!(v.currentSrc||v.getAttribute('src')||v.srcObject),configuredSource:!!(v.getAttribute('src')||v.srcObject||[...v.querySelectorAll('source')].some(n=>n.getAttribute('src')))}))});}catch(_){}};
      for(const name of ['play','playing','pause','ended','volumechange'])document.addEventListener(name,()=>send(name),true);
      for(const name of ['pagehide','pageshow','DOMContentLoaded'])window.addEventListener(name,()=>send(name));
      send('created');
    })();
    """#
}

extension SearchVideoNavigationTests {
    func testWebFullscreenRetryAndReopenFollowTheSameElementOnlyWhileOnItsPage() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac",
            withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let video = try Data(contentsOf: fixture)
        let html = "<html><body><video id='movie' muted playsinline controls preload='metadata' src='/one.mp4'></video></body></html>"
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/watch.html": Data(html.utf8), "/next.html": Data("<h1>Next</h1>".utf8),
            "/one.mp4": video, "/two.mp4": video
        ])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer {
            model.webVideoPlayback?.orientation?.end()
            model.webVideoPlayback = nil
            window.isHidden = true
            window.rootViewController = nil
            model.releaseWebViewRuntime()
            previous?.makeKeyAndVisible()
        }
        model.loadURL(root.appendingPathComponent("watch.html"))
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(30)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web, for: "document.querySelector('#movie')?.currentSrc.endsWith('/one.mp4') === true")
        func requestFullscreen() async throws -> WebVideoPlaybackRequest {
            _ = try await web.callAsyncJavaScript("""
                const video = document.getElementById('movie');
                if (!video.getAttribute('data-soulo-media-id')) video.setAttribute('data-soulo-media-id','movie');
                window.webkit.messageHandlers.souloVideoOrientation.postMessage({
                    action:'fullscreenPlayer', token:video.getAttribute('data-soulo-media-id'), play:true
                });
                return true;
                """, arguments: [:], in: nil, contentWorld: WebVideoOrientationRuntime.world)
            for _ in 0..<160 where model.webVideoPlayback == nil { try await Task.sleep(for: .milliseconds(50)) }
            return try XCTUnwrap(model.webVideoPlayback)
        }
        let first = try await requestFullscreen()
        XCTAssertEqual(first.resource.url.path, "/one.mp4")
        let refresh = try XCTUnwrap(first.refreshSource)
        _ = try await web.evaluateJavaScript("movie.src='/two.mp4'; movie.load(); true")
        try await wait(web, for: "movie.currentSrc.endsWith('/two.mp4')")
        let fresh = await refresh()
        XCTAssertEqual(fresh?.url.path, "/two.mp4")
        first.orientation?.end()
        model.webVideoPlayback = nil
        let second = try await requestFullscreen()
        XCTAssertEqual(second.resource.url.path, "/two.mp4")
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertFalse(first.preparedAsset === second.preparedAsset)
        model.loadURL(root.appendingPathComponent("next.html"))
        try await wait(web, for: "document.querySelector('h1')?.textContent === 'Next'")
        let afterNavigation = await refresh()
        XCTAssertNil(afterNavigation)
    }
}

extension SearchVideoNavigationTests {
    func testAutomaticFullscreenRetriesWhenPlaylistArrivesAfterInitialLookup() async throws {
        let defaults = UserDefaults.standard
        let key = VideoPlaybackPreferences.takesOverWebPlayersKey
        let preference = defaults.object(forKey: key)
        defaults.set(true, forKey: key)
        defer { defaults.set(preference, forKey: key) }
        let html = """
            <video id="movie" playsinline preload="none" src="blob:https://media.test/opaque"></video>
            <video hidden preload="none" src="/preroll.mp4"></video>
            <script>Object.defineProperty(movie, 'duration', {value:4.044});</script>
            """
        var files = ["/watch.html": Data(html.utf8)]
        var manifest = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:3\n"
        for index in 0..<2 {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "segment\(index)", withExtension: "ts",
                subdirectory: "ReadingFixtures/HLSFragments"))
            files["/segment\(index).ts"] = try Data(contentsOf: url)
            manifest += "#EXTINF:2.022,\nsegment\(index).ts\n"
        }
        files["/index.txt"] = Data((manifest + "#EXT-X-ENDLIST\n").utf8)
        let server = try DownloadPlaybackHTTPFixture(files: files, responseHeaders: ["/index.txt": ["Content-Type": "text/plain"]])
        let root = try await server.start()
        defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer {
            model.webVideoPlayback?.orientation?.end()
            model.webVideoPlayback = nil
            window.isHidden = true
            window.rootViewController = nil
            model.releaseWebViewRuntime()
            previous?.makeKeyAndVisible()
        }
        model.loadURL(root.appendingPathComponent("watch.html"))
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(30)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web, for: "!!document.querySelector('#movie')?.getAttribute('data-soulo-media-id')")
        // Exercise the isolated-world bridge without presenting a real AVKit window.
        func signal(_ action: String, playing: Bool) async throws {
            _ = try await web.callAsyncJavaScript("""
                const token = document.getElementById('movie').getAttribute('data-soulo-media-id');
                window.webkit.messageHandlers.souloVideoOrientation.postMessage({action, token, playing, landscape:false});
                return true;
                """, arguments: ["action": action, "playing": playing], in: nil, contentWorld: WebVideoOrientationRuntime.world)
        }
        try await signal("nativeFullscreen", playing: false)
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertNil(model.webVideoPlayback)
        _ = try await web.callAsyncJavaScript("return (await fetch('/index.txt?t=token&e=1798100000')).text();",
            arguments: [:], in: nil, contentWorld: .page)
        try await wait(web, for: "Object.keys(window.__souloObservedHLSManifests || {}).length === 1")
        try await signal("nativePlayback", playing: true)
        for _ in 0..<160 where model.webVideoPlayback == nil { try await Task.sleep(for: .milliseconds(50)) }
        let request = try XCTUnwrap(model.webVideoPlayback)
        XCTAssertEqual(request.resource.url.path, "/index.txt")
        XCTAssertEqual(request.resource.delivery, .hls)
        XCTAssertNotNil(request.preparedAsset)
    }
}

extension SearchVideoNavigationTests {
    func testWebsiteFullscreenTransfersLongTextPlaylistAfterPreroll() async throws {
        let defaults = UserDefaults.standard, key = VideoPlaybackPreferences.takesOverWebPlayersKey
        let original = defaults.object(forKey: key)
        defaults.set(true, forKey: key)
        defer { defaults.set(original, forKey: key) }
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac",
            withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let segment = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "segment0",
            withExtension: "ts", subdirectory: "ReadingFixtures/HLSFragments"))
        // Real WebKit/AVKit presentation with an opaque MSE player's page-visible
        // properties. The last playlist seen is a different, equal-length rendition.
        let longPath = String(repeating: "x", count: 252)
        let html = """
            <video id="v" playsinline muted loop autoplay controls style="width:320px" src="/clip.mp4"></video>
            <script>
            Object.defineProperties(v, {
                currentSrc:{get:()=> 'blob:https://media.test/playing'}, src:{get:()=> 'blob:https://media.test/playing'},
                duration:{get:()=>8166}
            });
            (async () => {
                await (await fetch('/index.txt?t=session&e=1798101000')).text();
                await (await fetch('/segment.ts?part=3&signature=\(longPath)')).arrayBuffer();
                await (await fetch('/other/index.txt')).text();
                window.playlistRead = true;
            })();
            </script>
            """
        var manifest = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        let other = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n" + (0..<1361).map {
            "#EXTINF:6,\nother-\($0).ts\n"
        }.joined() + "#EXT-X-ENDLIST\n"
        for index in 0..<4083 { manifest += "#EXTINF:2,\nsegment.ts?part=\(index)&signature=\(longPath)\n" }
        manifest += "#EXT-X-ENDLIST\n"
        XCTAssertGreaterThan(manifest.utf8.count, 1024 * 1024)
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/watch.html": Data(html.utf8), "/clip.mp4": try Data(contentsOf: file),
            "/index.txt": Data(manifest.utf8), "/other/index.txt": Data(other.utf8),
            "/segment.ts": try Data(contentsOf: segment)
        ], responseHeaders: ["/index.txt": ["Content-Type":"text/plain"]], slowChunkSize: 65536)
        let root = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }
        let model = WebViewModel(), (window, previous) = try host(model)
        defer {
            model.webVideoPlayback?.orientation?.end()
            model.webVideoPlayback = nil
            window.isHidden = true
            window.rootViewController = nil
            model.releaseWebViewRuntime()
            previous?.makeKeyAndVisible()
        }
        model.loadURL(root.appendingPathComponent("watch.html"))
        for _ in 0..<100 where model.webView == nil { try await Task.sleep(for: .milliseconds(30)) }
        let web = try XCTUnwrap(model.webView)
        try await wait(web, for: "window.playlistRead && v.currentTime > 0.1 && !!v.getAttribute('data-soulo-media-id') && Object.keys(window.__souloObservedHLSManifests || {}).length === 2")
        _ = try await web.evaluateJavaScript("Object.defineProperty(v, 'currentTime', {value:7}); v.webkitEnterFullscreen(); true")
        try await wait(web, for: "v.webkitDisplayingFullscreen || v.webkitPresentationMode === 'fullscreen'")
        for _ in 0..<200 where model.webVideoPlayback == nil { try await Task.sleep(for: .milliseconds(50)) }
        let request = try XCTUnwrap(model.webVideoPlayback)
        XCTAssertEqual(request.resource.url.path, "/index.txt")
        XCTAssertEqual(request.resource.delivery, .hls)
        XCTAssertNotNil(request.preparedAsset)
        let exited = try await web.evaluateJavaScript("v.paused && !v.webkitDisplayingFullscreen && v.webkitPresentationMode !== 'fullscreen'")
        XCTAssertEqual(exited as? Bool, true)
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/index.txt" }.count, 1)
    }
}
