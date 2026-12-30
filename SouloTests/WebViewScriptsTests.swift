import XCTest
import JavaScriptCore
import WebKit
import AVFoundation
import QuartzCore
import UIKit
@testable import Soulo

final class WebViewScriptsTests: XCTestCase {
    @MainActor
    func testUserScriptCatalogUsesTheInstallBannerWithoutRewritingOriginalLinks() async throws {
        let fixtures = [
            ("https://greasyfork.org/en/scripts/1-example",
             #"<a class="install-link" href="https://update.greasyfork.org/scripts/1/example.user.js">Install</a>"#,
             ["https://update.greasyfork.org/scripts/1/example.user.js"]),
            ("https://openuserjs.org/scripts/Example/Test",
             #"<a href="/install/Example/Test.user.js">Install</a><a href="/install/Example/Test.min.user.js">Minified</a>"#,
             ["https://openuserjs.org/install/Example/Test.user.js", "https://openuserjs.org/install/Example/Test.min.user.js"]),
            ("https://www.userscript.zone/search?q=example",
             """
             <article class="script"><h3 class="name">First script</h3>
               <div class="script_actions"><span class="action install"><a href="/go/first">Install</a></span></div>
             </article>
             <article class="script"><h3 class="name">Second script</h3>
               <div class="script_actions"><span class="action install"><a href="/go/second">Install</a></span></div>
             </article>
             """,
             ["https://www.userscript.zone/go/first", "https://www.userscript.zone/go/second"]),
            ("https://github.com/example/test/blob/main/example.user.js",
             #"<a data-testid="raw-button" href="/example/test/raw/refs/heads/main/example.user.js">Raw</a>"#,
             ["https://github.com/example/test/raw/refs/heads/main/example.user.js"])
        ]
        let banner = WebViewScripts.extensionInstallBridge(
            title: "Install with Soulo", message: "Manage permissions after installation.",
            installButton: "Install", installingButton: "Installing…", logoDataURL: "", content: .userScriptCatalog
        )
        for (page, markup, sources) in fixtures {
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
            let pageURL = try XCTUnwrap(URL(string: page))
            web.loadHTMLString("<main id='catalog'>\(markup)</main>", baseURL: pageURL)
            for _ in 0..<80 {
                if (try? await web.evaluateJavaScript("!!document.querySelector('#catalog')")) as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            _ = try await web.evaluateJavaScript("const attach=Element.prototype.attachShadow;Element.prototype.attachShadow=function(){return attach.call(this,{mode:'open'})};true;")
            _ = try await web.evaluateJavaScript(banner)
            let result = try await web.evaluateJavaScript("""
            (() => {
                const host = document.querySelector('#__soulo-extension-install-host');
                const bar = host.shadowRoot.querySelector('[role="banner"]');
                const button = bar.querySelector('a');
                const picker = bar.querySelector('select');
                const initial = button.getAttribute('href') || '';
                if (!picker.hidden) {
                    picker.value = picker.options[picker.options.length - 1].value;
                    picker.dispatchEvent(new Event('change'));
                }
                return {
                    links: Array.from(document.querySelectorAll('#catalog a'), a => a.href),
                    fixed: getComputedStyle(host).position === 'fixed',
                    title: bar.textContent.includes('Install with Soulo'),
                    label: button.textContent,
                    picker: !picker.hidden,
                    initial,
                    href: button.href
                };
            })()
            """) as? [String: Any]
            let hasMultiple = pageURL.host == "www.userscript.zone"
            let download = hasMultiple ? try XCTUnwrap(sources.last) : try XCTUnwrap(sources.first)
            XCTAssertEqual(result?["links"] as? [String], sources, page)
            XCTAssertEqual(result?["fixed"] as? Bool, true, page)
            XCTAssertEqual(result?["title"] as? Bool, true, page)
            XCTAssertEqual(result?["label"] as? String, "Install", page)
            XCTAssertEqual(result?["picker"] as? Bool, hasMultiple, page)
            XCTAssertEqual(result?["initial"] as? String, hasMultiple ? "" : result?["href"] as? String, page)
            let install = try XCTUnwrap((result?["href"] as? String).flatMap { URLComponents(string: $0) })
            XCTAssertEqual(install.host, "install-userscript")
            XCTAssertEqual(install.queryItems?.first?.value, download)
            XCTAssertTrue(BrowserExtensionInstallCandidate.isInstallLink(try XCTUnwrap(URL(string: download)), from: pageURL))
        }
        XCTAssertFalse(BrowserExtensionInstallCandidate.isInstallLink(
            try XCTUnwrap(URL(string: "https://elsewhere.example/go/test")),
            from: try XCTUnwrap(URL(string: "https://www.userscript.zone/search"))))
    }

    @MainActor
    func testStoreInstallBarCanCollapseMoveAndReflectOnlyItsOwnInstallState() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let url = try XCTUnwrap(URL(string: "https://microsoftedge.microsoft.com/addons/detail/example/iikmkjmpaadaobahmlepeloendndfphd"))
        web.loadHTMLString("<meta name='viewport' content='width=device-width,initial-scale=1'><button id='under' style='position:absolute;left:0;top:0;width:100%;height:80px'>Store content</button>", baseURL: url)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('under')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        // Open the otherwise closed shadow only in this fixture so assertions
        // inspect the real production bar, not a second test implementation.
        _ = try await web.evaluateJavaScript("const attach=Element.prototype.attachShadow;Element.prototype.attachShadow=function(){return attach.call(this,{mode:'open'})};Element.prototype.setPointerCapture=function(){};true;")
        _ = try await web.evaluateJavaScript(WebViewScripts.extensionInstallBridge(title: "Soulo", message: "Install", installButton: "Install", installingButton: "Installing…", logoDataURL: "", installedButton: "Installed"))
        let result = try await web.evaluateJavaScript("""
        (()=>{
          const host=document.getElementById('__soulo-extension-install-host'),root=host.shadowRoot;
          const [install,toggle]=root.querySelectorAll('button');
          window.__souloSetExtensionInstallStatus('https://wrong.example/',true);
          const rejectsStale=!install.disabled;
          window.__souloSetExtensionInstallStatus(location.href,true);
          const installed=install.disabled&&install.textContent==='Installed';
          toggle.click();
          const collapsed=host.getBoundingClientRect().width===44&&document.elementFromPoint(300,30).id==='under';
          toggle.click();
          toggle.dispatchEvent(new PointerEvent('pointerdown',{pointerId:1,clientX:360,clientY:30}));
          toggle.dispatchEvent(new PointerEvent('pointermove',{pointerId:1,clientX:360,clientY:350}));
          toggle.dispatchEvent(new PointerEvent('pointerup',{pointerId:1}));
          const moved=host.getBoundingClientRect().top>200&&document.elementFromPoint(300,30).id==='under';
          window.__souloSetExtensionInstallStatus(location.href,false);
          return {rejectsStale,installed,collapsed,moved,removed:!install.disabled&&install.textContent==='Install'};
        })()
        """) as? [String: Bool]
        for key in ["rejectsStale", "installed", "collapsed", "moved", "removed"] { XCTAssertEqual(result?[key], true, key) }
    }

    private final class PageReadyCapture: NSObject, WKScriptMessageHandler {
        var count = 0
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if (message.body as? [String:Any])?["visible"] as? Bool == true { count += 1 }
        }
    }

    @MainActor
    func testCachedDocumentReportsReadyAgainOnPageShow() async throws {
        let capture = PageReadyCapture(), configuration = WKWebViewConfiguration()
        configuration.userContentController.add(capture,contentWorld:.defaultClient,name:"souloPageReady")
        configuration.userContentController.addUserScript(WKUserScript(source:WebViewScripts.pageContentReady,
            injectionTime:.atDocumentStart,forMainFrameOnly:true,in:.defaultClient))
        let web = WKWebView(frame:CGRect(x:0,y:0,width:390,height:650),configuration:configuration)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene:scene), host = UIViewController()
        window.rootViewController=host;window.makeKeyAndVisible();host.view.addSubview(web)
        defer { window.isHidden=true;previous?.makeKeyAndVisible() }
        web.loadHTMLString("<main style='height:300px'>Restored search results</main>",baseURL:URL(string:"https://example.test/results"))
        // A cold WebKit process may still be showing about:blank. Do not
        // dispatch the history event into a different document.
        for _ in 0..<400 where capture.count == 0 { try await Task.sleep(for:.milliseconds(20)) }
        guard capture.count > 0 else { return XCTFail("Initial document never reported ready") }
        XCTAssertEqual(capture.count,1)
        _ = try await web.evaluateCompatibleJavaScript("window.dispatchEvent(new PageTransitionEvent('pagehide',{persisted:true}));window.dispatchEvent(new PageTransitionEvent('pageshow',{persisted:true}));",in:nil,contentWorld:.defaultClient)
        for _ in 0..<100 where capture.count < 2 { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertEqual(capture.count,2,"Cached runtimes must send readiness again instead of waiting for a new load event")
    }

    private final class MediaFrameCapture: NSObject, WKScriptMessageHandler {
        var frames: [WKFrameInfo] = []
        let firstFrame = XCTestExpectation(description: "The player frame registered with WebKit")
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !message.frameInfo.isMainFrame else { return }
            frames.append(message.frameInfo)
            if frames.count == 1 { firstFrame.fulfill() }
        }
    }

    private final class VideoAwakeCapture: NSObject, WKScriptMessageHandler {
        var states: [Bool] = []
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if let body = message.body as? [String: Any], let active = body["active"] as? Bool {
                states.append(active)
            }
        }
    }

    @MainActor
    func testVideoScreenAwakeTracksVisiblePlaybackAndPause() async throws {
        let capture = VideoAwakeCapture()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(capture, contentWorld: .defaultClient, name: "souloVideoAwake")
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.videoScreenAwake,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient
        ))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: configuration)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.addSubview(web)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        web.loadHTMLString("<video style='display:block;width:320px;height:180px'></video>", baseURL: URL(string: "https://example.com"))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!document.querySelector('video')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await web.evaluateCompatibleJavaScript("""
            const video=document.querySelector('video');
            Object.defineProperty(video,'paused',{value:false,configurable:true});
            Object.defineProperty(video,'readyState',{value:4,configurable:true});
            video.dispatchEvent(new Event('playing')); true
        """, in: nil, contentWorld: .defaultClient)
        for _ in 0..<50 where capture.states.last != true { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(capture.states.last, true)
        _ = try await web.evaluateCompatibleJavaScript("""
            Object.defineProperty(document.querySelector('video'),'paused',{value:true,configurable:true});
            document.querySelector('video').dispatchEvent(new Event('pause')); true
        """, in: nil, contentWorld: .defaultClient)
        for _ in 0..<50 where capture.states.last != false { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(capture.states.last, false)
    }

    @MainActor
    func testHLSPlaybackAssetUsesPlaylistMIMEType() throws {
        let resource = WebMediaResource(
            kind: .video,
            url: try XCTUnwrap(URL(string: "https://media.example.com/master.m3u8")),
            title: "Fixture",
            posterURL: nil,
            delivery: .hls
        )
        let options = WebResourceMediaService.assetOptions(for: resource)
        if #available(iOS 17.0, *) {
            XCTAssertEqual(options[AVURLAssetOverrideMIMETypeKey] as? String, "application/vnd.apple.mpegurl")
        } else {
            XCTAssertEqual(options.count, 1)
        }
    }

    @MainActor
    func testDirectVideoPlaybackUsesServerMIMETypeAndPageUserAgent() async throws {
        let resource = WebMediaResource(
            kind: .video,
            url: try XCTUnwrap(URL(string: "https://media.example.com/movie.webm")),
            title: "Fixture",
            posterURL: nil
        )
        if #available(iOS 17.0, *) {
            XCTAssertNil(WebResourceMediaService.assetOptions(for: resource)[AVURLAssetOverrideMIMETypeKey])
        }

        let webView = WKWebView()
        webView.customUserAgent = "Soulo desktop fixture"
        let request = await WebResourceDownloadService.shared.resourceRequest(
            resource.url,
            pageURL: URL(string: "https://media.example.com/watch"),
            webView: webView
        )
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Soulo desktop fixture")
        let asset = await WebResourceMediaService.asset(for: resource, webView: webView)
        XCTAssertEqual(asset.url, resource.url)
    }

    @MainActor
    func testHLSRedownloadUsesRemoteManifestWhenLocalCopyExists() async throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.com/\(UUID().uuidString)/master.m3u8"))
        let resource = WebMediaResource(
            kind: .video, url: url, title: "Fixture", posterURL: nil, delivery: .hls
        )
        let manager = DownloadManagerService.shared
        let (item, localURL) = manager.beginDownload(
            suggestedFilename: "hls-copy.mp4", sourceURL: url, transport: .hls
        )
        try Data("fixture".utf8).write(to: localURL)
        manager.markFinished(id: item.id)
        defer {
            manager.delete(item)
            try? FileManager.default.removeItem(at: localURL)
        }

        let playbackAsset = await WebResourceMediaService.asset(for: resource, webView: nil)
        let downloadAsset = await WebResourceMediaService.asset(
            for: resource, webView: nil, preferDownloadedCopy: false
        )
        XCTAssertEqual(playbackAsset.url, localURL)
        XCTAssertEqual(downloadAsset.url, url)
    }

    @MainActor
    func testMediaTrackingObservesFetchAndRelativeXHRURLsOutsideYouTube() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.fetch = function() { return Promise.resolve(new Response('ok')); };",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaResourceTracking,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString("<html><body>Video fixture</body></html>", baseURL: URL(string: "https://example.com/"))
        for _ in 0..<40 {
            let ready = (try? await webView.evaluateJavaScript(
                "typeof window.__souloObservedResourceURLs !== 'undefined'"
            )) as? Bool ?? false
            if ready { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try await webView.evaluateJavaScript(#"""
            fetch('https://cdn.example.com/movie.mp4');
            const request = new XMLHttpRequest();
            request.open('GET', '/media/clip.webm');
            """#)
        let observedValue = try await webView.evaluateJavaScript("window.__souloObservedResourceURLs")
        let observed = try XCTUnwrap(observedValue as? [String])
        XCTAssertTrue(observed.contains("https://cdn.example.com/movie.mp4"))
        XCTAssertTrue(observed.contains("https://example.com/media/clip.webm"))
        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)
        XCTAssertTrue(snapshot.videos.contains { $0.url.absoluteString == "https://cdn.example.com/movie.mp4" })
        XCTAssertTrue(snapshot.videos.contains { $0.url.absoluteString == "https://example.com/media/clip.webm" })
    }

    @MainActor
    func testResourceInspectorFindsMediaInsidePlayerFrame() async throws {
        let capture = MediaFrameCapture()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(
            capture, contentWorld: .defaultClient, name: "souloMediaFrame"
        )
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaFrameRegistration,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: .defaultClient
        ))
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaResourceTracking,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString(
            """
            <html><head><title>Outer page</title></head><body>
            <iframe srcdoc="&lt;video src='https://cdn.example.com/inside-frame.m3u8'&gt;&lt;/video&gt;"></iframe>
            </body></html>
            """,
            baseURL: URL(string: "https://example.com/watch")
        )
        await fulfillment(of: [capture.firstFrame], timeout: 10)
        XCTAssertFalse(capture.frames.isEmpty)
        let snapshot = try await WebResourceInspectionService.inspect(
            webView: webView, frames: capture.frames
        )
        XCTAssertTrue(snapshot.videos.contains {
            $0.url.absoluteString == "https://cdn.example.com/inside-frame.m3u8"
                && $0.delivery == .hls
        })
    }

    @MainActor
    func testBlobPlayerResolvesItsSourceTagBeforeUnrelatedVideoOrNetworkEntries() async throws {
        let capture = MediaFrameCapture(), configuration = WKWebViewConfiguration()
        configuration.userContentController.add(capture, contentWorld: .defaultClient, name: "souloMediaFrame")
        configuration.userContentController.addUserScript(WKUserScript(source: WebViewScripts.mediaFrameRegistration,
            injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.loadHTMLString("""
        <iframe srcdoc="&lt;video data-soulo-media-id='main'&gt;&lt;source src='https://cdn.example.com/show/playlist.m3u8' type='application/vnd.apple.mpegurl'&gt;&lt;/video&gt;&lt;video src='https://ads.example.com/ad.mp4'&gt;&lt;/video&gt;&lt;script&gt;Object.defineProperty(document.querySelector('video'),'currentSrc',{get(){return 'blob:https://example.com/stream';}});window.__souloObservedMediaResponses=[{url:'https://ads.example.com/ad.mp4',mime:'video/mp4'}];&lt;/script&gt;"></iframe>
        """, baseURL: URL(string: "https://example.com/watch"))
        await fulfillment(of: [capture.firstFrame], timeout: 10)
        let frame = try XCTUnwrap(capture.frames.first)
        let resource = await WebResourceInspectionService.currentVideoResource(webView: web, frame: frame, token: "main")
        XCTAssertEqual(resource?.url.absoluteString, "https://cdn.example.com/show/playlist.m3u8")
        XCTAssertEqual(resource?.delivery, .hls)
        _ = try await web.evaluateCompatibleJavaScript("document.querySelector('video source').remove();window.hls={media:document.querySelector('video'),currentLevel:0,url:'https://cdn.example.com/show/playlist.m3u8',levels:[{details:{url:'https://cdn.example.com/show/480/video.m3u8'}}]};true;", in: frame, contentWorld: .page)
        let selected = await WebResourceInspectionService.currentVideoResource(webView: web, frame: frame, token: "main")
        XCTAssertEqual(selected?.url.absoluteString, "https://cdn.example.com/show/480/video.m3u8")
        let play = await WebResourceInspectionService.playbackTarget(webView: web, frame: frame, token: "main")
        let download = await WebResourceInspectionService.videoActionTarget(webView: web, frame: frame, token: "main", download: true)
        XCTAssertEqual(play?.url, selected?.url)
        XCTAssertEqual(download?.url, selected?.url)
    }

    @MainActor
    func testPlayerDownloadResolvesBlobBackedFrameConfiguration() async throws {
        let capture = MediaFrameCapture()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(
            capture, contentWorld: .defaultClient, name: "souloMediaFrame"
        )
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaFrameRegistration,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: .defaultClient
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString(
            """
            <html><body><iframe srcdoc="&lt;video data-soulo-media-id='player-1' src='blob:https://example.com/player/123'&gt;&lt;/video&gt;&lt;script&gt;window.player_aaaa={encrypt:2,url:btoa(encodeURIComponent('https://cdn.example.com/movie/index.m3u8'))};&lt;/script&gt;"></iframe></body></html>
            """,
            baseURL: URL(string: "https://example.com/watch")
        )
        await fulfillment(of: [capture.firstFrame], timeout: 10)
        let frame = try XCTUnwrap(capture.frames.first)
        let resource = await WebResourceInspectionService.currentVideoResource(webView: webView, frame: frame, token: "player-1")
        XCTAssertEqual(resource?.url.absoluteString, "https://cdn.example.com/movie/index.m3u8")
        XCTAssertEqual(resource?.delivery, .hls)
    }

    @MainActor
    func testPlayerDownloadTargetsTappedVideoWhenFrameHasSeveral() async throws {
        let capture = MediaFrameCapture()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(
            capture, contentWorld: .defaultClient, name: "souloMediaFrame"
        )
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaFrameRegistration,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: .defaultClient
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString(
            """
            <html><body><iframe srcdoc="&lt;video data-soulo-media-id='first' src='https://cdn.example.com/first.mp4'&gt;&lt;/video&gt;&lt;video data-soulo-media-id='second' src='https://cdn.example.com/second.mp4'&gt;&lt;/video&gt;"></iframe></body></html>
            """,
            baseURL: URL(string: "https://example.com/watch")
        )
        await fulfillment(of: [capture.firstFrame], timeout: 10)
        let frame = try XCTUnwrap(capture.frames.first)
        let selected = await WebResourceInspectionService.currentVideoResource(
            webView: webView, frame: frame, token: "second"
        )
        XCTAssertEqual(selected?.url.absoluteString, "https://cdn.example.com/second.mp4")
        let missing = await WebResourceInspectionService.currentVideoResource(
            webView: webView, frame: frame, token: "unknown"
        )
        XCTAssertNil(missing)
    }

    @MainActor
    func testPlayerDownloadRecognizesHLSFromResponseTypeWithoutFileExtension() async throws {
        let capture = MediaFrameCapture()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(
            capture, contentWorld: .defaultClient, name: "souloMediaFrame"
        )
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaFrameRegistration,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: .defaultClient
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString(
            """
            <html><body><iframe srcdoc="&lt;video data-soulo-media-id='player' src='blob:https://example.com/watch'&gt;&lt;/video&gt;&lt;script&gt;window.__souloObservedMediaResponses=[{url:'https://cdn.example.com/media?id=7',mime:'application/vnd.apple.mpegurl'}];&lt;/script&gt;"></iframe></body></html>
            """,
            baseURL: URL(string: "https://example.com/watch")
        )
        await fulfillment(of: [capture.firstFrame], timeout: 10)
        let frame = try XCTUnwrap(capture.frames.first)
        let resource = await WebResourceInspectionService.currentVideoResource(
            webView: webView, frame: frame, token: "player"
        )
        XCTAssertEqual(resource?.url.absoluteString, "https://cdn.example.com/media?id=7")
        XCTAssertEqual(resource?.delivery, .hls)
        XCTAssertEqual(
            WebResourceInspectionService.delivery(
                for: try XCTUnwrap(URL(string: "https://cdn.example.com/media?format=m3u8"))
            ), .hls
        )
    }

    @MainActor
    func testPlayerDownloadUsesResponseTypeForExtensionlessVideoSource() async throws {
        let capture = MediaFrameCapture()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(
            capture, contentWorld: .defaultClient, name: "souloMediaFrame"
        )
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaFrameRegistration,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: .defaultClient
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString(
            """
            <html><body><iframe srcdoc="&lt;video data-soulo-media-id='player' src='https://cdn.example.com/media?id=7'&gt;&lt;/video&gt;&lt;script&gt;window.__souloObservedMediaResponses=[{url:'https://cdn.example.com/media?id=7',mime:'application/vnd.apple.mpegurl'}];&lt;/script&gt;"></iframe></body></html>
            """,
            baseURL: URL(string: "https://example.com/watch")
        )
        await fulfillment(of: [capture.firstFrame], timeout: 10)
        let frame = try XCTUnwrap(capture.frames.first)
        let resource = await WebResourceInspectionService.currentVideoResource(
            webView: webView, frame: frame, token: "player"
        )
        XCTAssertEqual(resource?.url.absoluteString, "https://cdn.example.com/media?id=7")
        XCTAssertEqual(resource?.delivery, .hls)
    }

    @MainActor
    func testResourceInspectorDecodesEmbeddedPlayerConfiguration() async throws {
        let webView = WKWebView(frame: .zero)
        webView.loadHTMLString(
            """
            <html><head><title>Player configuration</title></head><body><script>
            window.player_aaaa = {
                encrypt: 2,
                url: btoa(encodeURIComponent('https://cdn.example.com/movie/master.m3u8'))
            };
            </script></body></html>
            """,
            baseURL: URL(string: "https://example.com/watch")
        )
        for _ in 0..<40 {
            if !webView.isLoading { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)
        XCTAssertEqual(snapshot.videos.first?.url.absoluteString,
                       "https://cdn.example.com/movie/master.m3u8")
        XCTAssertEqual(snapshot.videos.first?.delivery, .hls)
    }

    @MainActor
    func testResourceInspectorUsesResponseMIMEForExtensionlessStream() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.fetch = () => Promise.resolve(new Response('#EXTM3U', { headers: { 'Content-Type': 'application/vnd.apple.mpegurl' } }));",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaResourceTracking,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString("<html><body>Stream</body></html>",
                               baseURL: URL(string: "https://example.com/watch"))
        for _ in 0..<40 {
            if (try? await webView.evaluateJavaScript(
                "Array.isArray(window.__souloObservedMediaResponses)"
            )) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try await webView.evaluateJavaScript("fetch('https://cdn.example.com/play?id=42'); true")
        for _ in 0..<40 {
            if (try? await webView.evaluateJavaScript(
                "window.__souloObservedMediaResponses.length > 0"
            )) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)
        XCTAssertTrue(snapshot.videos.contains {
            $0.url.absoluteString == "https://cdn.example.com/play?id=42"
                && $0.delivery == .hls
        })
    }

    @MainActor
    func testEmbeddedVideoDownloadUsesItsFrameAsReferrer() async throws {
        let page = WebResourceSnapshot(dictionary: [
            "pageURL": "https://example.com/watch",
            "videos": []
        ])
        let frame = WebResourceSnapshot(dictionary: [
            "pageURL": "https://player.example.net/embed/42",
            "videos": [["url": "https://cdn.example.net/video.mp4", "delivery": "direct"]]
        ])
        let media = try XCTUnwrap(page.mergingMedia(from: frame).videos.first)
        XCTAssertEqual(media.sourcePageURL?.absoluteString,
                       "https://player.example.net/embed/42")

        let request = await WebResourceDownloadService.shared.resourceRequest(
            media.url, pageURL: media.sourcePageURL, webView: nil
        )
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"),
                       "https://player.example.net/")
    }

    @MainActor
    func testBriefWebsiteFullscreenRecordsWithInlineHistoryOff() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: ["/history.html": Data("<title>Brief fullscreen</title><video></video>".utf8)])
        let page = try await server.start().appendingPathComponent("history.html")
        defer { server.stop() }

        let defaults = UserDefaults.standard
        let inlineKey = WebVideoHistoryPresentation.recordsInlineKey
        let previousInline = defaults.object(forKey: inlineKey)
        let previousPrivacy = defaults.object(forKey: "is_incognito")
        defaults.set(false, forKey: inlineKey)
        defaults.set(false, forKey: "is_incognito")
        let history = WebVideoHistory.shared
        defer {
            defaults.set(previousInline, forKey: inlineKey)
            defaults.set(previousPrivacy, forKey: "is_incognito")
            for entry in history.records.values.filter({ $0.originalPage == page }) { history.delete(entry.id) }
        }

        let session = WebMediaSession()
        let configuration = WKWebViewConfiguration()
        session.install(on: configuration.userContentController)
        let web = WKWebView(frame: .zero, configuration: configuration)
        session.webView = web
        session.recordsWebVideoHistory = true
        web.load(URLRequest(url: page))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!document.querySelector('video')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        // Use a controlled clock to exit fullscreen within the routine five-second checkpoint interval.
        _ = try await web.callAsyncJavaScript("""
            const video = document.querySelector('video');
            let time = 10, fullscreen = false;
            Object.defineProperties(video, {
                currentSrc: {get: () => new URL('clip.mp4', location.href).href},
                currentTime: {get: () => time}, duration: {value: 120},
                paused: {value: false}, videoWidth: {value: 320}, readyState: {value: 2}
            });
            Object.defineProperty(document, 'fullscreenElement', {get: () => fullscreen ? video : null});
            video.dispatchEvent(new Event('timeupdate'));
            fullscreen = true; time = 0.1;
            document.dispatchEvent(new Event('fullscreenchange'));
            time = 0.75;
            video.dispatchEvent(new Event('timeupdate'));
            fullscreen = false;
            document.dispatchEvent(new Event('fullscreenchange'));
            time = 20;
            video.dispatchEvent(new Event('seeked'));
            """, arguments: [:], in: nil, contentWorld: WebMediaSession.world)

        for _ in 0..<100 where !history.records.values.contains(where: { $0.originalPage == page }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let records = history.records.values.filter { $0.originalPage == page }
        XCTAssertEqual(records.map(\.elapsed), [0.75])
    }

    @MainActor
    func testLiveWebVideoHistoryRecordsAndResumesPublicStreams() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_VIDEO_HISTORY_QA"] == "1", "Opt-in public video streams")
        let samples = [
            ("W3C", "https://media.w3.org/2010/05/sintel/trailer.mp4",
             "https://media.w3.org/2010/05/sintel/", WebMediaResource.Delivery.direct),
            ("CCTV", "https://dh5wx.cntv.kfcbest.com/asp/h5e/hls/main/0303000a/3/default/0ecab3b5755e4d8f8499ce2cf793eed4/main.m3u8",
             "https://tv.cctv.com/2025/02/23/VIDEf455H2PPYdxvc3Iy8tPC250223.shtml", .hls),
            ("Apple", "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_adv_example_hevc/v1/prog_index.m3u8",
             "https://developer.apple.com/streaming/examples/", .hls)
        ]
        let session = MediaSession.shared
        let store = WebVideoHistory.shared
        let initialIDs = Set(store.records.keys)
        let presentation = UUID()
        let savedPrivacy = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        session.setHistoryFullscreenPresentation(presentation, visible: true)
        defer {
            session.stop()
            session.setHistoryFullscreenPresentation(presentation, visible: false)
            for id in Set(store.records.keys).subtracting(initialIDs) { store.delete(id) }
            UserDefaults.standard.set(savedPrivacy, forKey: "is_incognito")
        }

        for (name, address, origin, delivery) in samples {
            let url = try XCTUnwrap(URL(string: address))
            let page = try XCTUnwrap(URL(string: origin))
            var identity = try XCTUnwrap(URLComponents(url: page, resolvingAgainstBaseURL: false))
            identity.queryItems = [.init(name: "soulo_history_qa", value: UUID().uuidString)]
            let historyPage = try XCTUnwrap(identity.url)
            let webView = WKWebView()
            let resource = WebMediaResource(kind: .video, url: url, title: name, posterURL: nil,
                delivery: delivery, sourcePageURL: page)
            let asset = await WebResourceMediaService.asset(for: resource, webView: webView)
            let source = DownloadPlaybackSource(asset: asset, pageURL: page, webView: webView)
            source.webMediaContext = WebMediaPlaybackContext(resource: resource, pageURL: historyPage,
                sourceWebView: webView, episodeList: nil)
            session.open(url: url, title: name, pageURL: page, asset: asset, webView: webView,
                downloadSource: source, startAt: 4)
            let item = try XCTUnwrap(session.player.currentItem)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(output)
            var recorded: WebVideoHistoryEntry?
            var frameDecoded = false
            for _ in 0..<180 {
                if item.status == .failed { break }
                let time = output.itemTime(forHostTime: CACurrentMediaTime())
                if output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil { frameDecoded = true }
                recorded = store.records.values.first { $0.originalPage == historyPage }
                if frameDecoded, let recorded, recorded.elapsed >= 4 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard frameDecoded, let saved = recorded, saved.resumePosition >= 4 else {
                XCTFail("\(name) failed to record after decoding at 4 s: \(String(describing: item.error)), \(String(describing: recorded))")
                session.stop()
                continue
            }
            session.stop()
            let restored = try XCTUnwrap(store.records[saved.id])
            let replayAsset = await WebResourceMediaService.asset(for: restored.resource, webView: webView)
            let replay = DownloadPlaybackSource(asset: replayAsset, pageURL: page, webView: webView)
            replay.webMediaContext = WebMediaPlaybackContext(resource: restored.resource, pageURL: page,
                sourceWebView: webView, episodeList: nil, historyEntry: restored)
            session.open(url: restored.mediaURL, title: name, pageURL: page, asset: replayAsset,
                webView: webView, downloadSource: replay, startAt: restored.resumePosition)
            for _ in 0..<150 {
                if session.player.currentItem?.status == .failed || session.elapsed > restored.resumePosition + 0.25 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertGreaterThan(session.elapsed, restored.resumePosition + 0.25, "\(name) must resume from its recorded position")
            XCTAssertEqual(store.records.values.filter { $0.originalPage == historyPage }.map(\.id), [saved.id])
            print("LIVE_WEB_VIDEO_HISTORY \(name) decoded=\(frameDecoded) saved=\(restored.resumePosition) replay=\(session.elapsed)")
            session.stop()
        }
    }

    @MainActor
    func testLiveHLSInspectionAndVideoFrames() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_MEDIA_QA"] == "1" else {
            throw XCTSkip("Run with SOULO_LIVE_MEDIA_QA=1 for the Apple public HLS stream")
        }
        let url = try XCTUnwrap(URL(string:
            "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_adv_example_hevc/master.m3u8"
        ))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        webView.loadHTMLString(
            "<html><body><video controls src='\(url.absoluteString)'></video></body></html>",
            baseURL: URL(string: "https://developer.apple.com/")
        )
        for _ in 0..<100 {
            if (try? await webView.evaluateJavaScript("document.querySelector('video')?.src.endsWith('master.m3u8') === true")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)
        let resource = try XCTUnwrap(snapshot.videos.first(where: { $0.url == url }))
        XCTAssertEqual(resource.delivery, .hls)

        let asset = await WebResourceMediaService.asset(for: resource, webView: webView)
        let session = MediaSession.shared
        session.open(url: resource.url, title: resource.title, pageURL: webView.url,
                     asset: asset, webView: webView)
        defer { session.stop() }
        let item = try XCTUnwrap(session.player.currentItem)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        for _ in 0..<200 {
            if item.status == .failed { break }
            let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: itemTime),
               let frame = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                XCTAssertGreaterThan(CVPixelBufferGetWidth(frame), 0)
                XCTAssertGreaterThan(CVPixelBufferGetHeight(frame), 0)
                XCTAssertTrue(session.hasVideo)
                XCTAssertTrue(session.videoIsLandscape)
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("HLS did not deliver a video frame: \(String(describing: item.error))")
    }

    @MainActor
    func testLocalHLSDownloadProducesPlayableOfflineVideo() async throws {
        let environment = ProcessInfo.processInfo.environment
        let url: URL
        if let address = environment["SOULO_QA_HLS_URL"] {
            url = try XCTUnwrap(URL(string: address))
        } else {
            guard let port = environment["SOULO_QA_LOCAL_HLS_PORT"] else {
                throw XCTSkip("Set SOULO_QA_LOCAL_HLS_PORT or SOULO_QA_HLS_URL to run the HLS test")
            }
            let host = environment["SOULO_QA_LOCAL_HLS_HOST"] ?? "127.0.0.1"
            let path = environment["SOULO_QA_LOCAL_HLS_PATH"] ?? "master.m3u8"
            url = try XCTUnwrap(URL(string: "http://\(host):\(port)/\(path)"))
        }
        let page = environment["SOULO_QA_HLS_PAGE"].flatMap(URL.init(string:)) ?? url.deletingLastPathComponent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        webView.loadHTMLString("<html><body></body></html>", baseURL: page)
        for _ in 0..<100 {
            if webView.url != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let resource = WebMediaResource(kind: .video, url: url, title: "HLS QA",
                                        posterURL: nil, delivery: .hls)
        let file = try await WebResourceDownloadService.shared.download(
            resource, preferredFilename: "HLS QA.mp4", pageURL: webView.url, webView: webView
        )
        defer {
            if file.pathExtension == OfflineHLSReference.fileExtension {
                try? OfflineHLSReference.removePackage(for: file)
            }
            try? FileManager.default.removeItem(at: file)
            if let item = DownloadManagerService.shared.downloads.first(where: { $0.localURL == file }) {
                DownloadManagerService.shared.delete(item)
            }
        }
        print("HLS_QA_SAVED format=\(file.pathExtension) bytes=\(FileStorageSize.bytes(at: file) ?? 0)")
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let asset: AVURLAsset
        if file.pathExtension == OfflineHLSReference.fileExtension {
            asset = try OfflineHLSReference.playableAsset(for: file)
        } else if file.pathExtension == "hls" {
            asset = AVURLAsset(url: try await OfflineVideoConversionService.exportMP4(from: file, into: scratch))
        } else {
            asset = AVURLAsset(url: file)
        }
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.play()
        defer { player.pause() }
        var hasFrame = false
        for _ in 0..<100 {
            if item.status == .failed { break }
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil {
                hasFrame = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(hasFrame, "The downloaded HLS must render video while offline")
        if environment["SOULO_QA_HLS_URL"] == nil, file.pathExtension == OfflineHLSReference.fileExtension {
            let exported = try await PortableHLSBundle.export(
                referenceURL: file, into: file.deletingLastPathComponent()
            )
            defer { try? FileManager.default.removeItem(at: exported) }
            let playlist = try String(contentsOf: exported.appendingPathComponent("index.m3u8"), encoding: .utf8)
            XCTAssertEqual(playlist.components(separatedBy: "#EXTINF:").count - 1, 4)
            XCTAssertTrue(playlist.contains("#EXT-X-ENDLIST"))
        }
    }

    @MainActor
    func testTransportStreamOfflinePackageExportsPortableHLS() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloTSRemuxTest-\(UUID().uuidString)")
        let rendition = root.appendingPathComponent("sample.movpkg/private/rendition")
        try FileManager.default.createDirectory(at: rendition, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<4 {
            let source = try XCTUnwrap(Bundle(for: Self.self).url(
                forResource: "segment\(index)", withExtension: "ts",
                subdirectory: "ReadingFixtures/HLSFragments"
            ))
            let target = rendition.appendingPathComponent("(\(index * 2))_(0)_(2.00001).frag")
            try FileManager.default.copyItem(at: source, to: target)
        }
        let packagePlaylist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:2
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:2.000000,
        segment0.ts
        #EXTINF:2.000000,
        segment1.ts
        #EXTINF:2.000000,
        segment2.ts
        #EXTINF:2.000000,
        segment3.ts
        #EXT-X-ENDLIST
        """
        try packagePlaylist.write(to: rendition.appendingPathComponent("media.m3u8"),
                                  atomically: true, encoding: .utf8)
        let operation = FileOperationProgress()
        let folder = try await PortableHLSBundle.export(
            packageURL: root.appendingPathComponent("sample.movpkg"),
            name: "movie", into: root, operation: operation
        )
        XCTAssertEqual(operation.progress.fractionCompleted, 1)
        XCTAssertEqual(operation.progress.totalUnitCount, 5)
        let canceled = FileOperationProgress(); canceled.progress.cancel()
        do {
            _ = try await PortableHLSBundle.export(
                packageURL: root.appendingPathComponent("sample.movpkg"),
                name: "canceled", into: root, operation: canceled
            )
            XCTFail("A canceled export must not write a partial output")
        } catch ReadingToolError.canceled { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("canceled.hls").path))
        XCTAssertEqual(folder.pathExtension, "hls")
        let playlist = try String(contentsOf: folder.appendingPathComponent("index.m3u8"), encoding: .utf8)
        XCTAssertEqual(playlist.components(separatedBy: "#EXTINF:").count - 1, 4)
        XCTAssertTrue(playlist.contains("#EXT-X-ENDLIST"))
        XCTAssertTrue(playlist.contains("000003.ts"))
        for index in 0..<4 {
            let source = rendition.appendingPathComponent("(\(index * 2))_(0)_(2.00001).frag")
            let exported = folder.appendingPathComponent(String(format: "%06d.ts", index))
            XCTAssertEqual(try Data(contentsOf: exported), try Data(contentsOf: source))
        }

        try Data(repeating: 0, count: 564).write(
            to: rendition.appendingPathComponent("(8)_(0)_(2.00001).frag")
        )
        do {
            _ = try await PortableHLSBundle.export(
                packageURL: root.appendingPathComponent("sample.movpkg"),
                name: "invalid", into: root
            )
            XCTFail("Invalid package fragments must never become a portable HLS bundle")
        } catch StreamingMediaDownloadError.unsupportedManifest { }
    }

    @MainActor
    func testAES128OfflinePackageExportsPortableHLS() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("SouloEncryptedHLSTest-\(UUID().uuidString)")
        let rendition = root.appendingPathComponent("sample.movpkg/private/0-128000-sample")
        try manager.createDirectory(at: rendition, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        for index in 0..<4 {
            let source = try XCTUnwrap(Bundle(for: Self.self).url(
                forResource: "segment\(index)", withExtension: "frag",
                subdirectory: "ReadingFixtures/HLSEncryptedFragments"
            ))
            try manager.copyItem(at: source, to: rendition.appendingPathComponent("(\(index * 2))_(0)_(2.00001).frag"))
        }
        let packagePlaylist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:2
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x00000000000000000000000000000000
        #EXTINF:2.000000,
        segment0.ts
        #EXTINF:2.000000,
        segment1.ts
        #EXTINF:2.000000,
        segment2.ts
        #EXTINF:2.000000,
        segment3.ts
        #EXT-X-ENDLIST
        """
        try packagePlaylist.write(to: rendition.appendingPathComponent("media.m3u8"),
                                  atomically: true, encoding: .utf8)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PortableHLSFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let folder = try await PortableHLSBundle.export(
            packageURL: root.appendingPathComponent("sample.movpkg"), name: "Encrypted film", into: root,
            sourceURL: try XCTUnwrap(URL(string: "https://hls-fixture.test/aes/master.m3u8")),
            session: session
        )
        let key = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "key", withExtension: "bin",
            subdirectory: "ReadingFixtures/HLSEncryptedFragments"
        ))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("key.bin")), try Data(contentsOf: key))
        let playlist = try String(contentsOf: folder.appendingPathComponent("index.m3u8"), encoding: .utf8)
        XCTAssertTrue(playlist.contains("#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\",IV=0x00000000000000000000000000000000"))
        XCTAssertEqual(playlist.components(separatedBy: "#EXTINF:").count - 1, 4)
        XCTAssertTrue(playlist.contains("#EXT-X-ENDLIST"))
        for index in 0..<4 {
            let source = rendition.appendingPathComponent("(\(index * 2))_(0)_(2.00001).frag")
            let exported = folder.appendingPathComponent(String(format: "%06d.ts", index))
            XCTAssertEqual(try Data(contentsOf: exported), try Data(contentsOf: source))
        }
    }

    @MainActor
    func testLiveVideoSiteInspectionMatrix() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_MEDIA_QA"] == "1" else {
            throw XCTSkip("Run with SOULO_LIVE_MEDIA_QA=1 for live video sites")
        }
        let youTubeURL = ProcessInfo.processInfo.environment["SOULO_QA_YOUTUBE_URL"]
            ?? "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        let bilibiliURL = ProcessInfo.processInfo.environment["SOULO_QA_BILIBILI_URL"]
            ?? "https://www.bilibili.com/video/BV1cf4y1h7Q6/"
        let sites: [(String, String)] = [
            ("Bilibili", bilibiliURL),
            ("YouTube", youTubeURL),
            ("Douyin", "https://www.douyin.com/video/7631522953741602074"),
            ("Youku", "https://v.youku.com/v_show/id_XNjU1ODU5NTQ5Ng%3D%3D.html"),
            ("MangoTV", "https://www.mgtv.com/b/292435/3285788.html"),
            ("Tencent", "https://v.qq.com/x/page/r0033a9ff42.html"),
            ("iQIYI", "https://www.iqiyi.com/v_19rrbfgak0.html"),
            ("PBMovie", "https://www.pbpbw.com/player/235754-1-1.html")
        ]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }

        for (name, address) in sites {
            if let only = ProcessInfo.processInfo.environment["SOULO_QA_SITE"], only != name {
                continue
            }
            let config = WKWebViewConfiguration()
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            config.userContentController.addUserScript(WKUserScript(
                source: WebViewScripts.mediaResourceTracking,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
            if name == "PBMovie" {
                config.userContentController.addUserScript(WKUserScript(
                    source: ManualAdBlockRuntime.configuredScript(
                        enabled: true, allowlistedHosts: [], rules: []
                    ), injectionTime: .atDocumentStart, forMainFrameOnly: true,
                    in: ManualAdBlockRuntime.world
                ))
                config.userContentController.addUserScript(WKUserScript(
                    source: AdBlockService.adHidingScript(cosmetic: true),
                    injectionTime: .atDocumentEnd, forMainFrameOnly: true
                ))
            }
            config.userContentController.addScriptMessageHandler(
                StreamingMediaDownloadService.shared,
                contentWorld: .page,
                name: StreamingMediaDownloadService.messageHandlerName
            )
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: config)
            if name == "YouTube" { web.customUserAgent = AppConstants.mobileWebViewUserAgent }
            host.view.addSubview(web)
            web.load(URLRequest(url: try XCTUnwrap(URL(string: address))))
            for _ in 0..<120 {
                if (try? await web.evaluateJavaScript("document.readyState === 'complete'")) as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            try await Task.sleep(for: .seconds(3))
            let page = web.url?.absoluteString ?? "nil"
            let domVideoCount = (try? await web.evaluateJavaScript("document.querySelectorAll('video').length")) as? Int ?? -1
            if name == "YouTube" {
                let playerState = (try? await web.evaluateJavaScript(#"""
                    JSON.stringify({
                        status: window.ytInitialPlayerResponse?.playabilityStatus?.status || 'unknown',
                        hasStreamingData: !!window.__souloResolveCurrentYouTubePlayerResponse?.()?.streamingData,
                        readyState: document.querySelector('video')?.readyState ?? -1
                    })
                    """#)) as? String ?? "unavailable"
                print("SITE_QA_PLAYER \(name) \(playerState)")
            }
            if name == "PBMovie" {
                let adState = (try? await web.evaluateJavaScript(#"""
                    JSON.stringify(Array.from(document.querySelectorAll('[data-soulo-image-banner], [data-soulo-tiled-banner]'))
                        .map(el => ({tag:el.tagName, hidden:getComputedStyle(el).pointerEvents === 'none'})))
                """#)) as? String ?? "unavailable"
                print("SITE_QA_AD \(name) \(adState)")
            }
            do {
                let snapshot = try await WebResourceInspectionService.inspect(webView: web)
                print("SITE_QA \(name) page=\(page) domVideos=\(domVideoCount) resources=\(snapshot.videos.count) delivery=\(snapshot.videos.map(\.delivery.rawValue))")
                var attemptedDownload = false
                var completedDownload = false
                for (index, candidate) in snapshot.videos.enumerated()
                    where index < 10 && (candidate.delivery == .hls || candidate.delivery == .direct) {
                    let mime = URLComponents(url: candidate.url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "mime" })?.value ?? ""
                    print("SITE_QA_RESOURCE \(name) index=\(index) host=\(candidate.url.host ?? "") path=\(candidate.url.path) mime=\(mime)")
                    var request = await WebResourceDownloadService.shared.resourceRequest(
                        candidate.url, pageURL: web.url, webView: web
                    )
                    request.timeoutInterval = 12
                    if candidate.delivery == .direct { request.httpMethod = "HEAD" }
                    do {
                        let (data, response) = try await URLSession.shared.data(for: request)
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        print("SITE_QA_FETCH \(name) index=\(index) status=\(status) bytes=\(data.count)")
                        if candidate.delivery == .hls, let manifest = String(data: data, encoding: .utf8) {
                            let tags = manifest.components(separatedBy: .newlines)
                                .filter { $0.hasPrefix("#EXT-X-") }
                                .prefix(12).map { String($0.split(separator: ":", maxSplits: 1)[0]) }
                            print("SITE_QA_HLS \(name) tags=\(Array(tags))")
                            if let segment = manifest.components(separatedBy: .newlines)
                                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                                .first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
                               let segmentURL = URL(string: segment, relativeTo: candidate.url)?.absoluteURL {
                                var segmentRequest = await WebResourceDownloadService.shared.resourceRequest(
                                    segmentURL, pageURL: web.url, webView: web
                                )
                                segmentRequest.httpMethod = "HEAD"
                                segmentRequest.timeoutInterval = 12
                                do {
                                    let (_, segmentResponse) = try await URLSession.shared.data(for: segmentRequest)
                                    let segmentStatus = (segmentResponse as? HTTPURLResponse)?.statusCode ?? 0
                                    print("SITE_QA_HLS_SEGMENT \(name) status=\(segmentStatus) host=\(segmentURL.host ?? "")")
                                } catch {
                                    print("SITE_QA_HLS_SEGMENT \(name) host=\(segmentURL.host ?? "") error=\(error.localizedDescription)")
                                }
                            }
                        }
                        if !attemptedDownload, status == 200, candidate.delivery == .direct,
                           ProcessInfo.processInfo.environment["SOULO_QA_DOWNLOAD_SITE"] == name {
                            attemptedDownload = true
                            do {
                                let file = try await WebResourceDownloadService.shared.download(
                                    candidate, preferredFilename: "soulo-site-qa.mp4",
                                    pageURL: web.url, webView: web
                                )
                                defer {
                                    try? FileManager.default.removeItem(at: file)
                                    if let item = DownloadManagerService.shared.downloads.first(where: { $0.localURL == file }) {
                                        DownloadManagerService.shared.delete(item)
                                    }
                                }
                                let bytes = (try? Data(contentsOf: file).count) ?? 0
                                print("SITE_QA_DOWNLOAD_FILE \(name) bytes=\(bytes)")
                                let asset = AVURLAsset(url: file)
                                let tracks = try await asset.loadTracks(withMediaType: .video)
                                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                                print("SITE_QA_DOWNLOAD \(name) bytes=\(bytes) videoTracks=\(tracks.count) audioTracks=\(audioTracks.count)")
                                XCTAssertGreaterThan(bytes, 0)
                                XCTAssertFalse(tracks.isEmpty)
                                XCTAssertFalse(audioTracks.isEmpty)
                                if name == "Bilibili" {
                                    let duration = try await asset.load(.duration).seconds
                                    XCTAssertTrue(duration.isFinite && duration > 0)
                                    let generator = AVAssetImageGenerator(asset: asset)
                                    for fraction in [0.05, 0.5, 0.95] {
                                        let time = CMTime(seconds: duration * fraction, preferredTimescale: 600)
                                        let (frame, _) = try await generator.image(at: time)
                                        XCTAssertGreaterThan(frame.width, 0)
                                    }
                                    print("SITE_QA_DECODE \(name) duration=\(duration) sampledFrames=3")
                                }
                                completedDownload = true
                            } catch {
                                print("SITE_QA_DOWNLOAD \(name) error=\(error.localizedDescription)")
                                XCTFail("\(name) direct download failed: \(error)")
                            }
                        }
                    } catch {
                        print("SITE_QA_FETCH \(name) index=\(index) error=\(error.localizedDescription)")
                    }
                }
                if name == "YouTube",
                   ProcessInfo.processInfo.environment["SOULO_QA_DOWNLOAD_SITE"] == name,
                   let candidate = snapshot.videos.first(where: { $0.delivery == .youtubeSABR }) {
                    do {
                        let file = try await WebResourceDownloadService.shared.download(
                            candidate, preferredFilename: "soulo-site-qa.mp4",
                            pageURL: web.url, webView: web
                        )
                        defer {
                            try? FileManager.default.removeItem(at: file)
                            if let item = DownloadManagerService.shared.downloads.first(where: { $0.localURL == file }) {
                                DownloadManagerService.shared.delete(item)
                            }
                        }
                        let bytes = (try? Data(contentsOf: file).count) ?? 0
                        let asset = AVURLAsset(url: file)
                        let videoTracks = try await asset.loadTracks(withMediaType: .video)
                        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                        print("SITE_QA_DOWNLOAD \(name) bytes=\(bytes) videoTracks=\(videoTracks.count) audioTracks=\(audioTracks.count)")
                        XCTAssertGreaterThan(bytes, 0)
                        XCTAssertFalse(videoTracks.isEmpty)
                        XCTAssertFalse(audioTracks.isEmpty)
                        let duration = try await asset.load(.duration).seconds
                        XCTAssertTrue(duration.isFinite && duration > 0)
                        let generator = AVAssetImageGenerator(asset: asset)
                        for fraction in [0.05, 0.5, 0.95] {
                            let time = CMTime(seconds: duration * fraction, preferredTimescale: 600)
                            let (frame, _) = try await generator.image(at: time)
                            XCTAssertGreaterThan(frame.width, 0)
                        }
                        print("SITE_QA_DECODE \(name) duration=\(duration) sampledFrames=3")
                        completedDownload = true
                    } catch {
                        print("SITE_QA_DOWNLOAD \(name) error=\(error.localizedDescription)")
                        XCTFail("\(name) SABR download failed: \(error)")
                    }
                }
                if ProcessInfo.processInfo.environment["SOULO_QA_DOWNLOAD_SITE"] == name {
                    XCTAssertTrue(completedDownload, "\(name) did not complete a video download")
                }
                if ProcessInfo.processInfo.environment["SOULO_QA_PLAY_SITE"] == name,
                   let candidate = snapshot.videos.first(where: { $0.delivery == .hls }) {
                    let asset = await WebResourceMediaService.asset(for: candidate, webView: web)
                    let item = AVPlayerItem(asset: asset)
                    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
                    item.add(output)
                    let player = AVPlayer(playerItem: item)
                    player.play()
                    var frameSize = ""
                    for _ in 0..<200 {
                        if item.status == .failed { break }
                        let time = output.itemTime(forHostTime: CACurrentMediaTime())
                        if let frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                            frameSize = "\(CVPixelBufferGetWidth(frame))x\(CVPixelBufferGetHeight(frame))"
                            break
                        }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    player.pause()
                    print("SITE_QA_PLAY \(name) frame=\(frameSize) status=\(item.status.rawValue) error=\(String(describing: item.error))")
                    if frameSize.isEmpty {
                        let plainAsset = AVURLAsset(url: candidate.url, options: [
                            AVURLAssetHTTPUserAgentKey: AppConstants.mobileWebViewUserAgent
                        ])
                        let plainItem = AVPlayerItem(asset: plainAsset)
                        let plainOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
                        plainItem.add(plainOutput)
                        let plainPlayer = AVPlayer(playerItem: plainItem)
                        plainPlayer.play()
                        var plainFrame = ""
                        for _ in 0..<100 {
                            if plainItem.status == .failed { break }
                            let time = plainOutput.itemTime(forHostTime: CACurrentMediaTime())
                            if let buffer = plainOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                                plainFrame = "\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))"
                                break
                            }
                            try await Task.sleep(for: .milliseconds(100))
                        }
                        plainPlayer.pause()
                        print("SITE_QA_PLAY_PLAIN \(name) frame=\(plainFrame) status=\(plainItem.status.rawValue) error=\(String(describing: plainItem.error))")
                    }
                }
                if snapshot.videos.isEmpty {
                    let detail = (try? await web.evaluateJavaScript(#"JSON.stringify({title:document.title,text:(document.body?.innerText||'').slice(0,180),videos:Array.from(document.querySelectorAll('video')).slice(0,2).map(v=>({src:v.currentSrc||v.src,html:v.outerHTML.slice(0,400)})),frames:Array.from(document.querySelectorAll('iframe')).slice(0,3).map(f=>f.src)})"#)) as? String ?? ""
                    print("SITE_QA_DETAIL \(name) \(detail)")
                }
            } catch {
                print("SITE_QA \(name) page=\(page) domVideos=\(domVideoCount) error=\(error)")
            }
            web.stopLoading()
            web.removeFromSuperview()
        }
    }

    @MainActor
    func testVideoDownloadUsesPlaybackHeadingAndSelectedEpisode() async throws {
        let html = """
        <title>Generic site branding</title>
        <section data-player-mode="page">
          <header class="movie-player-page-header"><h1>Actual series</h1></header>
          <button class="movie-episode-quick-tab" title="Episode 1">1</button>
          <button class="movie-episode-quick-tab movie-button-primary" title="Episode 2">2</button>
        </section>
        """
        let clip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let server = try DownloadPlaybackHTTPFixture(files: ["/watch.html": Data(html.utf8), "/cdn-name.mp4": try Data(contentsOf: clip)])
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let page = root.appendingPathComponent("watch.html")
        let web = WKWebView()
        web.load(URLRequest(url: page))
        for _ in 0..<80 {
            if await WebVideoTitle.resolve(in: web, page: page) != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let resource = WebMediaResource(kind: .video, url: root.appendingPathComponent("cdn-name.mp4"),
            title: "Generic site branding", posterURL: nil, sourcePageURL: page)
        let result = try await WebResourceDownloadService.shared.download(resource,
            preferredFilename: resource.suggestedFilename, pageURL: page, webView: web)
        defer {
            if let item = DownloadManagerService.shared.downloads.first(where: { $0.localURL == result }) {
                DownloadManagerService.shared.delete(item)
            }
            try? FileManager.default.removeItem(at: result)
        }
        XCTAssertEqual(result.lastPathComponent, "Actual series - Episode 2.mp4")
    }

    @MainActor
    func testLocalDirectVideoDownloadProducesFile() async throws {
        guard let address = ProcessInfo.processInfo.environment["SOULO_QA_DIRECT_URL"],
              let url = URL(string: address) else {
            throw XCTSkip("Provide SOULO_QA_DIRECT_URL for a local MP4 fixture")
        }
        let resource = WebMediaResource(
            kind: .video, url: url, title: "Soulo direct QA", posterURL: nil
        )
        let downloaded = try await WebResourceDownloadService.shared.download(
            resource, preferredFilename: "soulo-direct-qa.mp4", pageURL: url, webView: nil
        )
        defer {
            try? FileManager.default.removeItem(at: downloaded)
            if let item = DownloadManagerService.shared.downloads.first(where: { $0.localURL == downloaded }) {
                DownloadManagerService.shared.delete(item)
            }
        }
        XCTAssertGreaterThan(try Data(contentsOf: downloaded).count, 1_000)
        let tracks = try await AVURLAsset(url: downloaded).loadTracks(withMediaType: .video)
        XCTAssertFalse(tracks.isEmpty)
    }

    @MainActor
    func testEditingScriptCannotWidenAnEmptyScopeOrLoseExistingPreferences() throws {
        let service = BrowserExtensionService.shared
        let id = UUID()
        let first = try service.saveUserScript(id: id, fallbackName: id.uuidString,
            source: "console.log('original');", explicitPatterns: ["https://example.com/*"], injectionTime: .documentEnd)
        defer { service.deleteUserScript(first.id) }
        service.setUserScriptEnabled(first.id, enabled: false)
        try service.setStoredValues(["theme": #"{"value":"dark"}"#], scriptID: first.id)

        XCTAssertThrowsError(try service.saveUserScript(id: first.id, fallbackName: first.name,
            source: "console.log('edited');", explicitPatterns: ["  ", "\n"], injectionTime: .documentStart))
        XCTAssertEqual(service.userScript(id: first.id)?.source, first.source)
        XCTAssertEqual(service.userScript(id: first.id)?.matchPatterns, ["https://example.com/*"])

        let updated = try service.saveUserScript(id: first.id, fallbackName: first.name,
            source: "console.log('edited');", explicitPatterns: ["https://example.com/*"], injectionTime: .documentStart)
        XCTAssertFalse(updated.isEnabled)
        XCTAssertEqual(updated.storedValues?["theme"], #"{"value":"dark"}"#)
        XCTAssertEqual(updated.injectionTime, .documentStart)
    }

    @MainActor
    func testEditorEnforcesTheSameScriptSizeLimitAsImport() {
        let service = BrowserExtensionService.shared
        let before = service.userScripts
        // Multibyte input verifies the byte limit, not merely character count.
        let source = String(repeating: "字", count: BrowserExtensionService.maximumUserScriptSize / 3 + 1)
        XCTAssertThrowsError(try service.saveUserScript(id: UUID(), fallbackName: "Large script",
            source: source, explicitPatterns: ["https://example.com/*"], injectionTime: .documentEnd)) { error in
            guard case BrowserExtensionError.scriptTooLarge = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(service.userScripts, before)
    }

    @MainActor
    func testNativeWebExtensionHostImplementsEveryWebKitInterface() throws {
        guard #available(iOS 18.4, *) else {
            throw XCTSkip("Native WebExtensions require iOS 18.4 or newer")
        }
        let coverage = NativeWebExtensionRuntime.shared.hostInterfaceCoverage()
        XCTAssertTrue(
            coverage.isComplete,
            "Missing controller: \(coverage.missingControllerSelectors); "
                + "window: \(coverage.missingWindowSelectors); "
                + "tab: \(coverage.missingTabSelectors)"
        )
    }

    @MainActor
    func testWebKitKeepsExtensionUsableWhenOneWebAccessibleResourceEntryIsInvalid() async throws {
        guard #available(iOS 18.4, *) else {
            throw XCTSkip("Native WebExtensions require iOS 18.4 or newer")
        }

        let fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloInvalidWARFixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Soulo Recoverable Manifest Fixture",
          "version": "1.0.0",
          "web_accessible_resources": [{
            "resources": ["fixture.png"],
            "use_dynamic_url": true
          }]
        }
        """
        try Data(manifest.utf8).write(
            to: fixtureDirectory.appendingPathComponent("manifest.json"),
            options: .atomic
        )
        try Data([0x89, 0x50, 0x4E, 0x47]).write(
            to: fixtureDirectory.appendingPathComponent("fixture.png"),
            options: .atomic
        )

        let extensionObject = try await WKWebExtension(resourceBaseURL: fixtureDirectory)
        XCTAssertEqual(extensionObject.displayName, "Soulo Recoverable Manifest Fixture")
        XCTAssertTrue(extensionObject.errors.contains { error in
            let error = error as NSError
            return error.domain == WKWebExtension.errorDomain && error.code == 6
        })

        let service = BrowserExtensionService.shared
        let record = try await service.installWebExtension(from: fixtureDirectory)
        defer { service.deleteWebExtension(record.id) }
        XCTAssertGreaterThan(record.compatibilityWarningCount ?? 0, 0)
    }

    @MainActor
    func testInstalledWebExtensionExposesItsActionPopup() async throws {
        guard #available(iOS 18.4, *) else {
            throw XCTSkip("Native WebExtensions require iOS 18.4 or newer")
        }

        let fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloActionPopupFixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Soulo Action Popup Fixture",
          "version": "1.0.0",
          "action": {
            "default_title": "Open Fixture",
            "default_popup": "popup.html"
          }
        }
        """
        try Data(manifest.utf8).write(
            to: fixtureDirectory.appendingPathComponent("manifest.json"),
            options: .atomic
        )
        try Data("<html><body>Popup</body></html>".utf8).write(
            to: fixtureDirectory.appendingPathComponent("popup.html"),
            options: .atomic
        )

        let service = BrowserExtensionService.shared
        let record = try await service.installWebExtension(from: fixtureDirectory)
        defer { service.deleteWebExtension(record.id) }

        let action = try XCTUnwrap(service.webExtensionAction(for: record.id))
        XCTAssertEqual(action.label, "Open Fixture")
        XCTAssertTrue(action.presentsPopup)
        XCTAssertTrue(action.isEnabled)
    }

    @MainActor
    func testWebExtensionCompatibilityLayerLoadsBeforeNotificationBackgroundWorker() async throws {
        guard #available(iOS 18.4, *) else {
            throw XCTSkip("Native WebExtensions require iOS 18.4 or newer")
        }

        let fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloCompatibilityFixture-\(UUID().uuidString)", isDirectory: true)
        let installDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloCompatibilityInstall-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installDirectory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: fixtureDirectory)
            try? FileManager.default.removeItem(at: installDirectory)
        }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Soulo Notification Compatibility Fixture",
          "version": "1.0.0",
          "permissions": ["notifications", "offscreen"],
          "background": { "service_worker": "background/worker.js" },
          "action": { "default_popup": "popup.html" }
        }
        """
        try Data(manifest.utf8).write(
            to: fixtureDirectory.appendingPathComponent("manifest.json"),
            options: .atomic
        )
        try FileManager.default.createDirectory(
            at: fixtureDirectory.appendingPathComponent("background", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("""
        globalThis.__originalWorkerLoaded = true;
        chrome.notifications.onClicked.addListener(function() {});
        chrome.commands.onCommand.addListener(function() {});
        """.utf8).write(
            to: fixtureDirectory.appendingPathComponent("background/worker.js"),
            options: .atomic
        )
        try Data("<html><head></head><body>Popup</body></html>".utf8).write(
            to: fixtureDirectory.appendingPathComponent("popup.html"),
            options: .atomic
        )

        let preparedURL = try await WebExtensionPackagePreparer.prepare(
            sourceURL: fixtureDirectory,
            in: installDirectory
        )
        let preparedManifestData = try Data(
            contentsOf: preparedURL.appendingPathComponent("manifest.json")
        )
        let preparedManifest = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: preparedManifestData) as? [String: Any]
        )
        let background = try XCTUnwrap(preparedManifest["background"] as? [String: Any])
        XCTAssertEqual(background["service_worker"] as? String, "background/__soulo_webextension_background_v4.js")
        XCTAssertTrue((preparedManifest["permissions"] as? [String])?.contains("nativeMessaging") == true)

        let wrapper = try String(
            contentsOf: preparedURL.appendingPathComponent("background/__soulo_webextension_background_v4.js"),
            encoding: .utf8
        )
        XCTAssertTrue(wrapper.contains("__soulo_webextension_compatibility.js"))
        XCTAssertTrue(wrapper.contains("./worker.js"))

        let preparedWorker = try String(
            contentsOf: preparedURL.appendingPathComponent("background/worker.js"),
            encoding: .utf8
        )
        XCTAssertEqual(preparedWorker, try String(contentsOf: fixtureDirectory.appendingPathComponent("background/worker.js"), encoding: .utf8))

        let compatibility = try String(
            contentsOf: preparedURL.appendingPathComponent("__soulo_webextension_compatibility.js"),
            encoding: .utf8
        )
        XCTAssertTrue(compatibility.contains("chrome.notifications"))
        XCTAssertTrue(compatibility.contains("chrome.offscreen"))
        let javascript = try XCTUnwrap(JSContext())
        javascript.evaluateScript("var chrome={runtime:{}};var console={error:function(){}};")
        javascript.evaluateScript(compatibility)
        javascript.evaluateScript(preparedWorker)
        XCTAssertNil(javascript.exception)
        XCTAssertEqual(javascript.evaluateScript("globalThis.__originalWorkerLoaded")?.toBool(), true)

        let popup = try String(
            contentsOf: preparedURL.appendingPathComponent("popup.html"),
            encoding: .utf8
        )
        XCTAssertTrue(popup.contains("/__soulo_webextension_compatibility.js"))

        let extensionObject = try await WKWebExtension(resourceBaseURL: preparedURL)
        XCTAssertEqual(extensionObject.displayName, "Soulo Notification Compatibility Fixture")
        XCTAssertNil(NativeWebExtensionIssuePolicy.firstFatalIssue(in: extensionObject.errors))
    }

    func testWebExtensionCompatibilityCompletesPartialNotificationAPI() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var chrome = {
          runtime: {
            sendNativeMessage: function(identifier, message, callback) {
              if (callback) callback({ success: true, id: 'fixture' });
            },
            sendMessage: function() {}
          },
          notifications: {}
        };
        """)

        context.evaluateScript(WebExtensionPackagePreparer.compatibilitySourceForTesting)
        XCTAssertNil(context.exception)
        XCTAssertEqual(
            context.evaluateScript("typeof chrome.notifications.onClicked.addListener")?.toString(),
            "function"
        )
        XCTAssertEqual(
            context.evaluateScript("typeof chrome.notifications.create")?.toString(),
            "function"
        )
        XCTAssertEqual(
            context.evaluateScript("typeof chrome.offscreen.hasDocument")?.toString(),
            "function"
        )

        let browserOnlyContext = try XCTUnwrap(JSContext())
        browserOnlyContext.evaluateScript("""
        var browser = {
          runtime: {
            sendNativeMessage: function() { return Promise.resolve({ success: true }); },
            sendMessage: function() { return Promise.resolve(); }
          },
          notifications: {}
        };
        """)
        browserOnlyContext.evaluateScript(WebExtensionPackagePreparer.compatibilitySourceForTesting)
        XCTAssertNil(browserOnlyContext.exception)
        XCTAssertEqual(
            browserOnlyContext.evaluateScript("typeof browser.notifications.onClicked.addListener")?.toString(),
            "function"
        )
    }

    func testWebExtensionCompatibilityProvidesTomatoClockTimerContract() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var localValues = {};
        var chrome = {
          runtime: {
            getManifest: function() { return { commands: {
              'start-tomato': {}, 'start-short-break': {}, 'start-long-break': {}
            } }; },
            sendMessage: function() {}
          },
          storage: { local: {
            get: function(key, callback) {
              var result = {}; result[key] = localValues[key]; callback(result);
            },
            set: function(values, callback) {
              Object.assign(localValues, values); if (callback) callback();
            },
            remove: function(key, callback) {
              delete localValues[key]; if (callback) callback();
            }
          } }
        };
        """)
        context.evaluateScript(WebExtensionPackagePreparer.compatibilitySourceForTesting)
        context.evaluateScript("""
        chrome.runtime.sendMessage({ action: 'setTimer', data: { type: 'tomato' } }, function() {});
        """)
        // Give JavaScriptCore's resolved promise jobs an evaluation boundary.
        context.evaluateScript("0")
        context.evaluateScript("0")

        XCTAssertEqual(
            context.evaluateScript("localValues.timer && localValues.timer.status")?.toString(),
            "running"
        )
        XCTAssertEqual(
            context.evaluateScript("localValues.timer && localValues.timer.type")?.toString(),
            "tomato"
        )
        XCTAssertGreaterThan(
            context.evaluateScript("localValues.timer && localValues.timer.scheduledTime")?.toDouble() ?? 0,
            Date().timeIntervalSince1970 * 1_000
        )
    }

    func testWebExtensionManifestIssuePolicyKeepsOnlyKnownRecoverableIssues() {
        let domain = "WKWebExtensionErrorDomain"
        let recoverable = NSError(domain: domain, code: 6)
        let missingResource = NSError(domain: domain, code: 2)
        let fatal = NSError(domain: domain, code: 4)

        XCTAssertNil(NativeWebExtensionIssuePolicy.firstFatalIssue(in: [recoverable, missingResource]))
        XCTAssertEqual(
            NativeWebExtensionIssuePolicy.recoverableIssueCount(in: [recoverable, missingResource]),
            2
        )
        XCTAssertEqual(
            (NativeWebExtensionIssuePolicy.firstFatalIssue(in: [recoverable, fatal]) as NSError?)?.code,
            4
        )
    }

    @MainActor
    func testManifestV3WebExtensionCanBeInstalledLocally() async throws {
        guard #available(iOS 18.4, *) else {
            throw XCTSkip("Native WebExtensions require iOS 18.4 or newer")
        }

        let fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloWebExtensionFixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: fixtureDirectory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Soulo Test Extension",
          "description": "A local fixture for validating native WebExtension loading.",
          "version": "1.0.0",
          "content_scripts": [{
            "matches": ["https://example.com/*"],
            "js": ["content.js"]
          }]
        }
        """
        try Data(manifest.utf8).write(
            to: fixtureDirectory.appendingPathComponent("manifest.json"),
            options: .atomic
        )
        try Data("globalThis.__souloWebExtensionFixture = true;".utf8).write(
            to: fixtureDirectory.appendingPathComponent("content.js"),
            options: .atomic
        )

        let service = BrowserExtensionService.shared
        let record = try await service.installWebExtension(from: fixtureDirectory)
        defer { service.deleteWebExtension(record.id) }

        XCTAssertEqual(record.name, "Soulo Test Extension")
        XCTAssertEqual(record.version, "1.0.0")
        XCTAssertTrue(record.isEnabled)
        XCTAssertTrue(service.webExtensions.contains { $0.id == record.id })
        XCTAssertNil(service.webExtensionAction(for: record.id))
    }

    func testAdHidingScriptPublishesTrackerHosts() {
        let script = AdBlockService.adHidingScript(cosmetic: true)

        XCTAssertTrue(script.contains("souloAdBlocker"))
        XCTAssertTrue(script.contains("trackerHosts"))
        XCTAssertTrue(script.contains("location.hostname"))
        XCTAssertTrue(script.contains("__souloAdBlockInstalled"))
        XCTAssertTrue(script.contains("__souloAdBlockObserver"))
        XCTAssertTrue(script.contains("__souloAdBlockRemoveAds"))
    }

    func testAdHidingScriptCoversChineseVideoSiteFloatingAds() {
        let script = AdBlockService.adHidingScript(cosmetic: true)

        XCTAssertTrue(script.contains(".cpcad"))
        XCTAssertTrue(script.contains("gudingwei"))
        XCTAssertFalse(script.contains("isLikelyFloatingAd"))
        XCTAssertFalse(script.contains("div, section, aside, iframe, a, img"))
        XCTAssertTrue(script.contains("isAuthenticationElement"))
        XCTAssertFalse(script.contains("text.includes('ad')"))
        XCTAssertFalse(script.contains("iframe[src*=\"ad\"]"))
        XCTAssertFalse(script.contains("img[src*=\"ad\"]"))
        XCTAssertFalse(script.contains("a[href*=\"ad\"]"))
        XCTAssertFalse(script.contains("[class*=\"interstitial\"]"))
    }

    func testPrivacyProtectionScriptIncludesGPCResourceObservationAndCookieHandling() {
        let script = WebViewScripts.privacyProtection(
            gpcEnabled: true,
            cookieBannerHandling: true,
            disabledHosts: ["example.com"]
        )

        XCTAssertTrue(script.contains("globalPrivacyControl"))
        XCTAssertTrue(script.contains("souloPrivacy"))
        XCTAssertTrue(script.contains("resourceObserved"))
        XCTAssertTrue(script.contains("isSensitiveChallengePage"))
        XCTAssertTrue(script.contains("observations"))
        XCTAssertTrue(script.contains("resourceType"))
        XCTAssertTrue(script.contains("__souloPrivacyProtectionInstalled"))
        XCTAssertTrue(script.contains("__souloPrivacyObserver"))
        XCTAssertTrue(script.contains("resourceURLForElement"))
        XCTAssertTrue(script.contains("observations.length < 120"))
        XCTAssertFalse(script.contains("a[href]"))
        XCTAssertTrue(script.contains("cookieBanner"))
        XCTAssertTrue(script.contains("isProtectedPageElement"))
        XCTAssertTrue(script.contains("hasCookieConsentLanguage"))
        XCTAssertTrue(script.contains("isOverlayLike"))
        XCTAssertFalse(script.contains("rect.bottom > window.innerHeight * 0.65"))
        XCTAssertFalse(script.contains("dialog, footer"))
        XCTAssertTrue(script.contains("example.com"))
        XCTAssertTrue(script.contains("MutationObserver"))
    }

    func testPrivacyProtectionScriptCanDisableGPCAndCookieHandling() {
        let script = WebViewScripts.privacyProtection(gpcEnabled: false, cookieBannerHandling: false)

        XCTAssertTrue(script.contains("var souloGPCEnabled = false"))
        XCTAssertTrue(script.contains("var souloCookieBannerHandling = false"))
    }

    func testDownloadBridgeCapturesGeneratedFilesAndReportsProgress() {
        let script = WebViewScripts.downloadBridge

        XCTAssertTrue(script.contains("souloDownload"))
        XCTAssertTrue(script.contains("blob:"))
        XCTAssertTrue(script.contains("data:"))
        XCTAssertTrue(script.contains("type: 'started'"))
        XCTAssertTrue(script.contains("type: 'chunk'"))
        XCTAssertTrue(script.contains("type: 'finished'"))
        XCTAssertTrue(script.contains("type: 'failed'"))
        XCTAssertTrue(script.contains("__souloCancelDownloads"))
        XCTAssertTrue(script.contains("__souloCancelDownload"))
        XCTAssertTrue(script.contains("blob.slice"))
        XCTAssertTrue(script.contains("FileReader"))
        XCTAssertFalse(script.contains("readAsDataURL"))
    }

    func testAccessibilityEnhancementsAreConservativeAndIdempotent() {
        let script = WebViewScripts.accessibilityEnhancements

        XCTAssertTrue(script.contains("__souloAccessibilityInstalled"))
        XCTAssertTrue(script.contains("__souloAccessibilityScan"))
        XCTAssertTrue(script.contains("MutationObserver"))
        XCTAssertTrue(script.contains("data-soulo-accessible-result"))
        XCTAssertTrue(script.contains("aria-label"))
        XCTAssertTrue(script.contains("aria-level"))
        XCTAssertTrue(script.contains("role', 'button"))
        XCTAssertFalse(script.contains("style.display = '"))
        XCTAssertFalse(script.contains("style.setProperty"))
        XCTAssertFalse(script.contains("removeChild"))
    }

    func testAccessibilityPlatformNavigationStopsAtBoundaries() {
        XCTAssertEqual(
            PlatformAccessibilityNavigation.adjacentIndex(
                currentIndex: 1,
                count: 3,
                direction: .previous
            ),
            0
        )
        XCTAssertEqual(
            PlatformAccessibilityNavigation.adjacentIndex(
                currentIndex: 1,
                count: 3,
                direction: .next
            ),
            2
        )
        XCTAssertNil(
            PlatformAccessibilityNavigation.adjacentIndex(
                currentIndex: 0,
                count: 3,
                direction: .previous
            )
        )
        XCTAssertNil(
            PlatformAccessibilityNavigation.adjacentIndex(
                currentIndex: 2,
                count: 3,
                direction: .next
            )
        )
    }

    func testAccessibilityWebPagingClampsAndReportsPosition() {
        XCTAssertEqual(
            WebAccessibilityPaging.targetOffset(
                current: 100,
                minimum: 0,
                maximum: 1_000,
                viewportHeight: 500,
                direction: .forward
            ),
            510
        )
        XCTAssertEqual(
            WebAccessibilityPaging.targetOffset(
                current: 900,
                minimum: 0,
                maximum: 1_000,
                viewportHeight: 500,
                direction: .forward
            ),
            1_000
        )
        XCTAssertNil(
            WebAccessibilityPaging.targetOffset(
                current: 1_000,
                minimum: 0,
                maximum: 1_000,
                viewportHeight: 500,
                direction: .forward
            )
        )

        let position = WebAccessibilityPaging.pagePosition(
            offset: 820,
            minimum: 0,
            maximum: 1_640,
            viewportHeight: 500
        )
        XCTAssertEqual(position.current, 3)
        XCTAssertEqual(position.total, 5)
    }

    func testInjectedBrowserScriptsAreParsableJavaScript() {
        assertJavaScriptParses(WebMediaSession.source)
        assertJavaScriptParses(WebViewScripts.clipboardProtection)
        assertJavaScriptParses(WebViewScripts.pageContentReady)
        assertJavaScriptParses(WebViewScripts.bingAppPromptSuppression)
        assertJavaScriptParses(WebViewScripts.textSelection)
        assertJavaScriptParses(WebViewScripts.mediaFrameRegistration)
        assertJavaScriptParses(WebViewScripts.videoScreenAwake)
        assertJavaScriptParses(AdBlockService.adHidingScript(cosmetic: true))
        assertJavaScriptParses(WebViewScripts.blankPageProbe)
        assertJavaScriptParses(BrowserNavigationGesture.script)
        assertJavaScriptParses(WebViewScripts.privacyProtection(gpcEnabled: true, cookieBannerHandling: true))
        assertJavaScriptParses(WebViewScripts.downloadBridge)
        assertJavaScriptParses(WebViewScripts.contextMenuResourceTracking)
        assertJavaScriptParses(WebViewScripts.mediaResourceTracking)
        assertJavaScriptParses(WebResourceInspectionService.extractionScript)
        assertJavaScriptParses(
            WebViewScripts.extensionInstallBridge(
                title: "Install with Soulo",
                message: "Soulo can install this extension directly.",
                installButton: "Install",
                installingButton: "Installing…",
                logoDataURL: "data:image/png;base64,AA=="
            )
        )
        assertJavaScriptParses(WebViewScripts.accessibilityEnhancements)
        assertJavaScriptParses(WebViewScripts.webAppearanceBootstrap)
        assertJavaScriptParses(
            WebViewScripts.applyWebAppearance(
                forceDark: true,
                reduceMotion: true,
                underlineLinks: true
            )
        )
        assertJavaScriptParses(WebPageViewportShellRuntime.script)
        assertJavaScriptParses(WebViewScripts.compensatePageZoomWidth(scale: 1.2))
    }

    func testResourceSnapshotParsesSupportedWebResourcesAndRejectsUnsafeSchemes() {
        let snapshot = WebResourceSnapshot(dictionary: [
            "pageTitle": "Resource Test",
            "pageURL": "https://example.com/page",
            "images": [
                ["url": "https://example.com/photo.jpg", "width": 640, "height": 480, "title": "Photo"],
                ["url": "data:image/png;base64,abc", "width": 1, "height": 1, "title": "Inline"]
            ],
            "videos": [["url": "https://cdn.example.com/movie.mp4", "title": "Movie"]],
            "audio": [["url": "https://cdn.example.com/audio.mp3", "title": "Audio"]],
            "links": [
                ["url": "https://EXAMPLE.com/story/#intro", "title": "Story"],
                ["url": "https://example.com/story", "title": "Duplicate"],
                ["url": "https://example.com/story?chapter=2", "title": "Distinct query"]
            ],
            "texts": ["  Useful   text  ", "Useful text"],
            "colors": [["value": "#aabbcc", "count": 4]],
            "documents": [["url": "https://example.com/file.pdf", "title": "PDF"]]
        ])

        XCTAssertEqual(snapshot.images.count, 1)
        XCTAssertEqual(snapshot.images.first?.width, 640)
        XCTAssertEqual(snapshot.videos.count, 1)
        XCTAssertEqual(snapshot.videos.first?.suggestedFilename, "movie.mp4")
        XCTAssertEqual(snapshot.audio.count, 1)
        XCTAssertEqual(snapshot.links.count, 2)
        XCTAssertEqual(snapshot.links.first?.title, "Story")
        XCTAssertEqual(snapshot.textFragments.map(\.text), ["Useful text"])
        XCTAssertEqual(snapshot.colors.first?.value, "#AABBCC")
        XCTAssertEqual(snapshot.documents.count, 1)
        XCTAssertFalse(snapshot.isEmpty)
    }

    func testResourceInspectorDefaultsAndExtractionKeepOnlyLoadedImages() {
        XCTAssertEqual(WebResourceInspectorDefaults.minimumImageWidth, 20)
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("image.complete"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("image.naturalWidth <= 0"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("performance.getEntriesByType('resource')"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("window.__souloObservedResourceURLs"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("window.ytInitialPlayerResponse"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("collectYouTubeStreamingData"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("window.__playinfo__"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("script#RENDER_DATA"))
        XCTAssertFalse(WebResourceInspectionService.extractionScript.contains("sourceSet.split"))
    }

    func testYouTubePlaybackURLsUseOfficialEmbedPlayer() throws {
        let watchURL = try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=oi2QgPH61JM&ra=m"))
        let shortURL = try XCTUnwrap(URL(string: "https://youtu.be/dQw4w9WgXcQ"))
        let shortsURL = try XCTUnwrap(URL(string: "https://www.youtube.com/shorts/jNQXAC9IVRw"))
        let mediaURL = try XCTUnwrap(URL(string: "https://rr1---sn.example.com/videoplayback?id=fixture"))

        XCTAssertTrue(WebResourceMediaService.isYouTubePageURL(watchURL))
        XCTAssertTrue(WebResourceMediaService.isYouTubePageURL(shortURL))
        XCTAssertTrue(WebResourceMediaService.isYouTubePageURL(shortsURL))
        XCTAssertFalse(WebResourceMediaService.isYouTubePageURL(mediaURL))
        XCTAssertEqual(
            WebResourceMediaService.youtubeEmbedURL(for: watchURL)?.host,
            "www.youtube.com"
        )
        XCTAssertEqual(
            WebResourceMediaService.youtubeEmbedURL(for: watchURL)?.path,
            "/embed/oi2QgPH61JM"
        )
        XCTAssertEqual(
            WebResourceMediaService.youtubeEmbedURL(for: shortURL)?.path,
            "/embed/dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            WebResourceMediaService.youtubeEmbedURL(for: shortsURL)?.path,
            "/embed/jNQXAC9IVRw"
        )
        XCTAssertNil(WebResourceMediaService.youtubeEmbedURL(for: mediaURL))

        let resource = WebMediaResource(
            kind: .video,
            url: mediaURL,
            title: "Fixture",
            posterURL: nil,
            delivery: .youtubeSABR
        )
        XCTAssertEqual(
            WebResourceMediaService.downloadIdentityURL(for: resource, pageURL: watchURL).absoluteString,
            "https://www.youtube.com/watch?v=oi2QgPH61JM"
        )
    }

    @MainActor
    func testResourceInspectorExtractsStructuredPlayerMedia() async throws {
        let webView = WKWebView(frame: .zero)
        webView.loadHTMLString(
            """
            <html><body><script>
            window.ytInitialPlayerResponse = {
              videoDetails: {
                title: 'Fixture video',
                thumbnail: { thumbnails: [{ url: 'https://media.example.com/poster.jpg' }] }
              },
              streamingData: {
                formats: [
                  { mimeType: 'video/mp4', url: 'https://media.example.com/videoplayback?mime=video%2Fmp4' },
                  {
                    mimeType: 'video/mp4',
                    signatureCipher: 'url=https%3A%2F%2Fmedia.example.com%2Fciphered-videoplayback%3Fmime%3Dvideo%252Fmp4&sp=sig&sig=signed'
                  }
                ],
                adaptiveFormats: [
                  { mimeType: 'audio/mp4', url: 'https://media.example.com/videoplayback?mime=audio%2Fmp4' },
                  {
                    mimeType: 'video/mp4',
                    signatureCipher: 'url=https%3A%2F%2Fmedia.example.com%2Fencrypted-videoplayback%3Fmime%3Dvideo%252Fmp4&sp=sig&s=requires-player-decipher'
                  }
                ]
              }
            };
            window.__souloObservedResourceURLs = [
              'https://runtime.example.com/videoplayback?mime=video%2Fmp4&range=0-999'
            ];
            window.__playinfo__ = {
              play_addr: {
                url_list: [
                  'https://cdn-a.example.com/video/tos/example?mime_type=video_mp4',
                  'https://cdn-b.example.com/video/tos/example?mime_type=video_mp4'
                ],
                analytics: { url: 'https://data.example.com/log/web?url=https%3A%2F%2Fcdn.example.com%2Fmovie.mp4' },
                profile: { link: 'https://account.example.com/profile' }
              }
            };
            </script></body></html>
            """,
            baseURL: try XCTUnwrap(URL(string: "https://example.com/watch"))
        )
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            if !webView.isLoading { break }
        }

        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)

        XCTAssertEqual(snapshot.videos.map(\.url.absoluteString), [
            "https://runtime.example.com/videoplayback?mime=video%2Fmp4&range=0-999",
            "https://media.example.com/videoplayback?mime=video%2Fmp4",
            "https://media.example.com/ciphered-videoplayback?mime=video%2Fmp4&sig=signed",
            "https://cdn-a.example.com/video/tos/example?mime_type=video_mp4"
        ])
        XCTAssertEqual(snapshot.audio.map(\.url.absoluteString), [
            "https://media.example.com/videoplayback?mime=audio%2Fmp4"
        ])
    }

    @MainActor
    func testResourceInspectorCreatesYouTubeSABRVideoWithoutLegacyFormatURLs() async throws {
        let webView = WKWebView(frame: .zero)
        webView.loadHTMLString(
            """
            <html><head><title>Modern fixture - YouTube</title></head><body>
            <video poster="https://i.ytimg.com/vi/fixture/hq720.jpg"></video>
            <script>
            window.ytInitialPlayerResponse = {
              videoDetails: {
                videoId: 'fixture',
                title: 'Modern fixture',
                thumbnail: { thumbnails: [{ url: 'https://i.ytimg.com/vi/fixture/hq720.jpg' }] }
              },
              streamingData: {
                serverAbrStreamingUrl: 'https://rr.example.googlevideo.com/videoplayback?sabr=1',
                adaptiveFormats: [
                  { itag: 136, mimeType: 'video/mp4; codecs="avc1.4d401f"', height: 720 },
                  { itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 129000 }
                ]
              }
            };
            </script></body></html>
            """,
            baseURL: try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=fixture"))
        )
        var fixtureReady = false
        for _ in 0..<600 {
            if (try? await webView.evaluateJavaScript("window.ytInitialPlayerResponse?.videoDetails?.videoId==='fixture'")) as? Bool == true {
                fixtureReady = true; break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(fixtureReady, "Inspect the inline player fixture after its script has executed")
        guard fixtureReady else { throw URLError(.timedOut) }

        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)

        XCTAssertEqual(snapshot.videos.count, 1)
        XCTAssertEqual(snapshot.videos.first?.url.absoluteString, "https://m.youtube.com/watch?v=fixture")
        XCTAssertEqual(snapshot.videos.first?.delivery, .youtubeSABR)
        XCTAssertEqual(snapshot.videos.first?.title, "Modern fixture")
        XCTAssertEqual(snapshot.videos.first?.suggestedFilename, "Modern fixture.mp4")
        XCTAssertTrue(snapshot.audio.isEmpty)
    }

    @MainActor
    func testResourceInspectorDoesNotOfferYouTubeDownloadForAnUnavailablePlayer() async throws {
        let webView = WKWebView(frame: .zero)
        let url = try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=unavailable"))
        webView.loadHTMLString("""
            <title>Unavailable video</title><video></video>
            <script>window.ytInitialPlayerResponse = {playabilityStatus: {status: 'ERROR'}};</script>
            """, baseURL: url)
        for _ in 0..<100 {
            if (try? await webView.evaluateJavaScript("window.ytInitialPlayerResponse?.playabilityStatus?.status==='ERROR'")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)
        XCTAssertTrue(snapshot.videos.isEmpty)
    }

    @MainActor
    func testResourceInspectorCreatesYouTubeSABRVideoFromObservedPlayback() async throws {
        let webView = WKWebView(frame: .zero)
        webView.loadHTMLString(
            """
            <html><head><title>Observed fixture - YouTube</title></head><body>
            <video poster="https://i.ytimg.com/vi/observed/hq720.jpg"></video>
            <script>
            window.__souloObservedResourceURLs = [
              'https://rr.example.googlevideo.com/videoplayback?sabr=1&foo=bar'
            ];
            </script></body></html>
            """,
            baseURL: try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=observed"))
        )
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            if !webView.isLoading { break }
        }

        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)

        XCTAssertEqual(snapshot.videos.count, 1)
        XCTAssertEqual(snapshot.videos.first?.url.absoluteString, "https://m.youtube.com/watch?v=observed")
        XCTAssertEqual(snapshot.videos.first?.delivery, .youtubeSABR)
        XCTAssertTrue(snapshot.audio.isEmpty)
    }

    @MainActor
    func testResourceInspectorIgnoresPreviousYouTubeVideoAfterSPANavigation() async throws {
        let webView = WKWebView(frame: .zero)
        webView.loadHTMLString(
            """
            <html><head><title>Current fixture - YouTube</title></head><body>
            <video poster="https://i.ytimg.com/vi/current/hq720.jpg"></video>
            <script>
            const previousResponse = {
              videoDetails: { videoId: 'previous', title: 'Previous fixture' },
              streamingData: {
                serverAbrStreamingUrl: 'https://old.example.googlevideo.com/videoplayback?sabr=1',
                formats: [
                  { mimeType: 'video/mp4', url: 'https://old.example.googlevideo.com/videoplayback?itag=18' }
                ],
                adaptiveFormats: [
                  { mimeType: 'video/mp4; codecs="avc1.4d401f"', height: 720 }
                ]
              }
            };
            const currentResponse = {
              videoDetails: { videoId: 'current', title: 'Current fixture' },
              streamingData: {
                serverAbrStreamingUrl: 'https://current.example.googlevideo.com/videoplayback?sabr=1',
                adaptiveFormats: [
                  { mimeType: 'video/mp4; codecs="avc1.4d401f"', height: 720 },
                  { mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 129000 }
                ]
              }
            };
            window.__souloYouTubePlayerResponses = { current: currentResponse };
            window.__souloYouTubePlayerResponse = previousResponse;
            window.ytInitialPlayerResponse = previousResponse;
            window.__souloObservedResourceURLs = [
              'https://old.example.googlevideo.com/videoplayback?itag=18'
            ];
            </script></body></html>
            """,
            baseURL: try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=current"))
        )
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            if !webView.isLoading { break }
        }

        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)

        XCTAssertEqual(snapshot.videos.count, 1)
        XCTAssertEqual(snapshot.videos.first?.url.absoluteString, "https://m.youtube.com/watch?v=current")
        XCTAssertEqual(snapshot.videos.first?.title, "Current fixture")
        XCTAssertEqual(snapshot.videos.first?.delivery, .youtubeSABR)
        XCTAssertTrue(snapshot.audio.isEmpty)
    }

    @MainActor
    private func waitForYouTubeSPAFixture(_ webView: WKWebView) async throws {
        // A new web process can still be displaying the initial blank document.
        // pushState requires the fixture's origin to have committed.
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if !webView.isLoading, webView.url?.host == "m.youtube.com",
               try await webView.evaluateJavaScript("document.readyState === 'complete' && location.search === '?v=previous'") as? Bool == true {
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw URLError(.timedOut)
    }

    @MainActor
    func testMediaTrackingCachesPlayerResponseFromYouTubeNextSPANavigation() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaResourceTracking,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString(
            """
            <html><body><script>
            const nextPlayerResponse = {
              videoDetails: { videoId: 'current', title: 'Current SPA fixture' },
              streamingData: {
                serverAbrStreamingUrl: 'https://current.example.googlevideo.com/videoplayback?sabr=1',
                adaptiveFormats: [
                  { itag: 136, mimeType: 'video/mp4; codecs="avc1.4d401f"', height: 720 },
                  { itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 129000 }
                ]
              }
            };
            window.fetch = async function() {
              return new Response(JSON.stringify({
                navigationData: { nested: { playerResponse: nextPlayerResponse } }
              }), { headers: { 'Content-Type': 'application/json' } });
            };
            </script></body></html>
            """,
            baseURL: try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=previous"))
        )
        try await waitForYouTubeSPAFixture(webView)

        _ = try await webView.evaluateJavaScript("""
            history.pushState({}, '', '/watch?v=current');
            void fetch('/youtubei/v1/next');
            true;
        """)
        let deadline = ContinuousClock.now + .seconds(5)
        var cachedVideoID: String?
        repeat {
            cachedVideoID = try await webView.evaluateJavaScript(
                "window.__souloYouTubePlayerResponses?.current?.videoDetails?.videoId || ''"
            ) as? String
            if cachedVideoID == "current" { break }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        let currentTitle = try await webView.evaluateJavaScript(
            "window.__souloYouTubePlayerResponse?.videoDetails?.title || ''"
        ) as? String

        XCTAssertEqual(cachedVideoID, "current")
        XCTAssertEqual(currentTitle, "Current SPA fixture")
    }

    @MainActor
    func testMediaTrackingReadsLiveYouTubePlayerAfterSPANavigation() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaResourceTracking,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString(
            """
            <html><head><title>Live player fixture - YouTube</title></head><body>
            <div id="movie_player"></div>
            <video></video>
            <script>
            const previousResponse = {
              videoDetails: { videoId: 'previous', title: 'Previous live fixture' },
              streamingData: {
                serverAbrStreamingUrl: 'https://old.example.googlevideo.com/videoplayback?sabr=1',
                adaptiveFormats: [
                  { itag: 136, mimeType: 'video/mp4; codecs="avc1.4d401f"', height: 720 },
                  { itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 129000 }
                ]
              }
            };
            const currentResponse = {
              videoDetails: { videoId: 'current', title: 'Current live fixture' },
              streamingData: {
                serverAbrStreamingUrl: 'https://current.example.googlevideo.com/videoplayback?sabr=1',
                adaptiveFormats: [
                  { itag: 136, mimeType: 'video/mp4; codecs="avc1.4d401f"', height: 720 },
                  { itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 129000 }
                ]
              }
            };
            window.activePlayerResponse = previousResponse;
            document.getElementById('movie_player').getPlayerResponse = function() {
              return window.activePlayerResponse;
            };
            window.ytInitialPlayerResponse = previousResponse;
            </script></body></html>
            """,
            baseURL: try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=previous"))
        )
        try await waitForYouTubeSPAFixture(webView)

        _ = try await webView.evaluateJavaScript("""
            window.__souloPreparedYouTubePlayerResponse = window.activePlayerResponse;
            window.__souloLatestPageSABR = {
              url: 'https://old.example.googlevideo.com/videoplayback?sabr=1',
              videoID: 'previous'
            };
            history.pushState({}, '', '/watch?v=current');
            window.activePlayerResponse = currentResponse;
            window.dispatchEvent(new Event('yt-navigate-finish'));
            window.__souloResolveCurrentYouTubePlayerResponse();
            true;
        """)

        let resolvedVideoID = try await webView.evaluateJavaScript(
            "window.__souloYouTubePlayerResponses?.current?.videoDetails?.videoId || ''"
        ) as? String
        let preparedWasInvalidated = try await webView.evaluateJavaScript(
            "window.__souloPreparedYouTubePlayerResponse === null"
        ) as? Bool
        let staleSABRWasInvalidated = try await webView.evaluateJavaScript(
            "window.__souloLatestPageSABR === null"
        ) as? Bool
        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)

        XCTAssertEqual(resolvedVideoID, "current")
        XCTAssertEqual(preparedWasInvalidated, true)
        XCTAssertEqual(staleSABRWasInvalidated, true)
        XCTAssertEqual(snapshot.videos.first?.title, "Current live fixture")
        XCTAssertEqual(snapshot.videos.first?.delivery, .youtubeSABR)
    }

    @MainActor
    func testResourceInspectorDoesNotDuplicateYouTubeSABRVideoWhenFormatURLExists() async throws {
        let webView = WKWebView(frame: .zero)
        webView.loadHTMLString(
            """
            <html><head><title>Hybrid fixture - YouTube</title></head><body>
            <video></video>
            <script>
            window.ytInitialPlayerResponse = {
              videoDetails: { videoId: 'hybrid', title: 'Hybrid fixture' },
              streamingData: {
                serverAbrStreamingUrl: 'https://rr.example.googlevideo.com/videoplayback?sabr=1',
                formats: [
                  { mimeType: 'video/mp4', url: 'https://rr.example.googlevideo.com/videoplayback?itag=18' }
                ]
              }
            };
            </script></body></html>
            """,
            baseURL: try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=hybrid"))
        )
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            if !webView.isLoading { break }
        }

        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)

        XCTAssertEqual(snapshot.videos.count, 1)
        XCTAssertEqual(
            snapshot.videos.first?.url.absoluteString,
            "https://rr.example.googlevideo.com/videoplayback?itag=18"
        )
        XCTAssertEqual(snapshot.videos.first?.delivery, .youtubeSABR)
    }

    @MainActor
    func testResourceInspectorKeepsAdaptiveOnlyYouTubeVideoOnSABRTransport() async throws {
        let webView = WKWebView(frame: .zero)
        defer { webView.stopLoading() }
        webView.loadHTMLString(
            """
            <html><head><title>Adaptive fixture - YouTube</title></head><body>
            <video></video>
            <script>
            window.ytInitialPlayerResponse = {
              videoDetails: { videoId: 'adaptive', title: 'Adaptive fixture' },
              streamingData: {
                serverAbrStreamingUrl: 'https://rr.example.googlevideo.com/videoplayback?sabr=1',
                adaptiveFormats: [
                  {
                    mimeType: 'video/mp4; codecs="avc1.4d401f"',
                    height: 720,
                    url: 'https://rr.example.googlevideo.com/videoplayback?itag=136'
                  },
                  {
                    mimeType: 'audio/mp4; codecs="mp4a.40.2"',
                    bitrate: 129000,
                    url: 'https://rr.example.googlevideo.com/videoplayback?itag=140'
                  }
                ]
              }
            };
            </script></body></html>
            """,
            baseURL: try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=adaptive"))
        )
        var fixtureReady = false
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if (try? await webView.evaluateJavaScript("window.ytInitialPlayerResponse?.videoDetails?.videoId === 'adaptive'")) as? Bool == true {
                fixtureReady = true
                break
            }
        }
        XCTAssertTrue(fixtureReady, "Wait for this document's player response, not an initial isLoading value")
        guard fixtureReady else { return }
        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)

        XCTAssertEqual(snapshot.videos.count, 1)
        XCTAssertEqual(
            snapshot.videos.first?.url.absoluteString,
            "https://rr.example.googlevideo.com/videoplayback?itag=136"
        )
        XCTAssertEqual(snapshot.videos.first?.delivery, .youtubeSABR)
    }

    func testSABRNativeFetchBridgeRestrictsAllowedHTTPSURLs() throws {
        XCTAssertTrue(StreamingMediaDownloadService.isAllowedNativeFetchURL(
            try XCTUnwrap(URL(string: "https://jnn-pa.googleapis.com/$rpc/google.internal.waa.v1.Waa/Create"))
        ))
        XCTAssertFalse(StreamingMediaDownloadService.isAllowedNativeFetchURL(
            try XCTUnwrap(URL(string: "http://jnn-pa.googleapis.com/$rpc/google.internal.waa.v1.Waa/Create"))
        ))
        XCTAssertFalse(StreamingMediaDownloadService.isAllowedNativeFetchURL(
            try XCTUnwrap(URL(string: "https://jnn-pa.googleapis.com.example.com/steal"))
        ))
        XCTAssertFalse(StreamingMediaDownloadService.isAllowedNativeFetchURL(
            try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=fixture"))
        ))
        XCTAssertTrue(StreamingMediaDownloadService.isAllowedNativeFetchURL(
            try XCTUnwrap(URL(string: "https://rr1---sn.example.googlevideo.com/videoplayback?sabr=1&rn=0"))
        ))
        XCTAssertFalse(StreamingMediaDownloadService.isAllowedNativeFetchURL(
            try XCTUnwrap(URL(string: "https://rr1---sn.example.googlevideo.com/videoplayback?itag=18"))
        ))
        XCTAssertFalse(StreamingMediaDownloadService.isAllowedNativeFetchURL(
            try XCTUnwrap(URL(string: "https://googlevideo.com.example.com/videoplayback?sabr=1"))
        ))
    }

    func testSABRMediaFetchStaysInWebKitPlayerSession() {
        let bridge = StreamingMediaDownloadService.nativeFetchBridgeScript

        XCTAssertTrue(bridge.contains("if (isGoogleVideoSABR)"))
        XCTAssertTrue(bridge.contains("pageInit.credentials = 'include'"))
        XCTAssertTrue(bridge.contains("return originalFetch(input, pageInit)"))
    }

    func testSABREngineUsesPageResolvedEndpointAndDedicatedNativeFetch() {
        let source = """
        function gn(e){return performance.getEntriesByType("resource").map(r=>r.name).reverse().find(r=>/[?&]sabr=1(?:&|$)/.test(r))||e.streamingData?.serverAbrStreamingUrl||""}
        const first={fetch:window.fetch.bind(window)};
        const second={fetch:window.fetch.bind(window)};
        """

        let prepared = StreamingMediaDownloadService.preparedSABREngineSource(source)

        XCTAssertTrue(prepared.contains(
            "n&&n.videoID===e.videoDetails?.videoId?n.url:e.streamingData?.serverAbrStreamingUrl"
        ))
        XCTAssertTrue(prepared.contains("window.__souloLatestPageSABR"))
        XCTAssertTrue(prepared.contains("n.videoID===e.videoDetails?.videoId"))
        XCTAssertFalse(prepared.contains("performance.getEntriesByType(\"resource\")"))
        XCTAssertEqual(
            prepared.components(separatedBy: "fetch:window.__souloNativeFetch.bind(window)").count - 1,
            2
        )
        XCTAssertFalse(prepared.contains("fetch:window.fetch.bind(window)"))
    }

    func testSABREngineUsesCachedAndMobilePlayerResponseSources() {
        let source = """
        function xn(){let e=[window.ytInitialPlayerResponse,window.ytplayer?.bootstrapPlayerResponse,window.ytplayer?.config?.args?.raw_player_response];for(let n of e)if(n){if(typeof n=="string")try{return JSON.parse(n)}catch{continue}return n}throw new Error("YouTube player response unavailable")}
        async function download(e){let t=xn(),r=t.videoDetails?.videoId;return r}
        """

        let prepared = StreamingMediaDownloadService.preparedSABREngineSource(source)

        XCTAssertTrue(prepared.contains("window.__souloYouTubePlayerResponse"))
        XCTAssertTrue(prepared.contains("window.__souloPreparedYouTubePlayerResponse"))
        XCTAssertTrue(prepared.contains("window.__souloYouTubePlayerResponses?.[e]"))
        XCTAssertTrue(prepared.contains("if(e&&n!==e)continue"))
        XCTAssertTrue(prepared.contains("!Array.isArray(r.adaptiveFormats)"))
        XCTAssertTrue(prepared.contains(
            "let t=e?.playerResponseJSON?JSON.parse(e.playerResponseJSON):xn(),r="
        ))
        XCTAssertTrue(prepared.contains("window.getInitialData?.()?.playerResponse"))
        XCTAssertTrue(prepared.contains("window.ytcfg?.get?.(\"PLAYER_RESPONSE\")"))
    }

    func testMediaTrackingKeepsYouTubeResolvedSABREndpoint() {
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("__souloLatestPageSABR"))
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("videoID:"))
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("pageHost.endsWith('.youtube.com')"))
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("__souloYouTubePlayerResponse"))
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("__souloYouTubePlayerResponses"))
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("(?:player|next)"))
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("cacheYouTubePlayerResponsesDeep"))
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("getPlayerResponse"))
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("yt-navigate-finish"))
        XCTAssertTrue(WebViewScripts.mediaResourceTracking.contains("syncYouTubeVideoState"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("__souloYouTubePlayerResponse"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("__souloResolveCurrentYouTubePlayerResponse"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("candidateVideoID !== currentVideoID"))
        XCTAssertTrue(WebResourceInspectionService.extractionScript.contains("isGoogleVideoURL"))
    }

    func testStreamingJavaScriptErrorKeepsOriginalExceptionMessage() {
        let source = NSError(
            domain: "WKErrorDomain",
            code: 4,
            userInfo: ["WKJavaScriptExceptionMessage": "YouTube player response unavailable"]
        )

        let surfaced = StreamingMediaDownloadService.surfacedStreamingError(source)

        XCTAssertEqual(surfaced.localizedDescription, "YouTube player response unavailable")
    }

    func testYouTubePlaybackRetryRecoversFromSABRConfigAndTransportFailures() {
        func javaScriptError(_ message: String) -> NSError {
            NSError(domain: "WKErrorDomain", code: 4, userInfo: ["WKJavaScriptExceptionMessage": message])
        }

        XCTAssertTrue(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(
            javaScriptError("Error: SABR Error: sabr.malformed_config - 2")
        ))
        XCTAssertTrue(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(javaScriptError("TypeError: Load failed")))
        XCTAssertTrue(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(
            javaScriptError("Error: No suitable formats found for download")
        ))
        XCTAssertTrue(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(
            javaScriptError("Error: Cannot proceed with stream: attestation required")
        ))
        for message in ["Error: Stream stalled 3 times, aborting", "Error: Received empty response from server.",
                        "Error: Server returned 503 Service Unavailable", "Error: No media parts or protocol updates received from server."] {
            XCTAssertTrue(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(javaScriptError(message)), message)
        }
        for message in ["Error: Server returned 403 Forbidden", "Error: Stream was aborted.", "Error: Server returned 404 Not Found"] {
            XCTAssertFalse(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(javaScriptError(message)), message)
        }
        XCTAssertTrue(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(StreamingMediaDownloadError.missingTrack))
        XCTAssertFalse(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertFalse(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(javaScriptError("YouTube player response unavailable")))
        XCTAssertFalse(StreamingMediaDownloadService.canRetryUsingYouTubePlayback(CancellationError()))
    }

    func testYouTubePlaybackCompletionAllowsSampleAlignmentButRejectsMissingMedia() {
        XCTAssertTrue(YouTubePlaybackDownload.hasCompleteCoverage(duration: 100, covered: 99.85))
        XCTAssertTrue(YouTubePlaybackDownload.hasCompleteCoverage(duration: 19.064, covered: 18.933))
        XCTAssertFalse(YouTubePlaybackDownload.hasCompleteCoverage(duration: 19.064, covered: 17.867))
        XCTAssertFalse(YouTubePlaybackDownload.hasCompleteCoverage(duration: 100, covered: 99.60))
        XCTAssertFalse(YouTubePlaybackDownload.hasCompleteCoverage(duration: 2, covered: 1.85))
        XCTAssertFalse(YouTubePlaybackDownload.hasCompleteCoverage(duration: 100, covered: .infinity))
    }

    @MainActor
    func testYouTubePlaybackCaptureResetsBeforeWritingAReplacementStartupSource() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(#"""
            const window = globalThis;
            const messages = [];
            let unblockFirstWrite;
            let coverage = 0;
            const webkit = {messageHandlers: {souloYouTubePlaybackDownload: {postMessage(message) {
                messages.push(message);
                if (messages.length === 1) return new Promise(resolve => { unblockFirstWrite = resolve; });
                return Promise.resolve(true);
            }}}};
            const btoa = value => value;
            class FixtureBuffer {
                appendBuffer() {}
                addEventListener() {}
                get buffered() { return {length:1, start() { return 0; }, end() { return coverage; }}; }
            }
            class ManagedMediaSource {
                static isTypeSupported() { return true; }
                addSourceBuffer() { return new FixtureBuffer(); }
            }
            class HTMLMediaElement {
                canPlayType() { return 'probably'; }
                play() { return Promise.resolve(); }
            }
            const video = {duration:100, currentTime:0.5, mediaKeys:null};
            const document = {addEventListener() {}, querySelector(selector) {
                return selector === '#movie_player video.html5-main-video' ? video : null;
            }};
            const URL = { createObjectURL() { return 'blob:fixture'; } };
            window.ManagedMediaSource = ManagedMediaSource;
            window.webkit = webkit;
            function appendSource(value) {
                const source = new ManagedMediaSource();
                video.srcObject = source;
                source.addSourceBuffer('video/mp4').appendBuffer(new Uint8Array([value]));
                source.addSourceBuffer('audio/mp4').appendBuffer(new Uint8Array([value + 1]));
            }
            """#)
        context.evaluateScript(YouTubePlaybackDownload.captureScript(duration: 100))
        context.evaluateScript("appendSource(65); appendSource(67);")
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("messages.map(message => message.type).join(',')").toString(), "chunk")
        context.evaluateScript("unblockFirstWrite(true);")
        let sequence = "messages.map(m => m.type === 'chunk' ? `${m.track}:${m.index}:${m.base64}` : m.type).join(',')"
        XCTAssertEqual(context.evaluateScript(sequence).toString(), "video:0:A,audio:0:B,restart,video:0:C,audio:0:D")
        context.evaluateScript("video.currentTime = 2; coverage = 10; window.__souloPlaybackDownloadPump(false);")
        XCTAssertEqual(context.evaluateScript("video.currentTime").toDouble(), 2)
        context.evaluateScript("coverage = 18; window.__souloPlaybackDownloadPump(false);")
        XCTAssertEqual(context.evaluateScript("video.currentTime").toDouble(), 15)
        context.evaluateScript("appendSource(69);")
        XCTAssertEqual(context.evaluateScript("messages.at(-1).reason").toString(), "source_changed")
        XCTAssertEqual(context.evaluateScript("messages.filter(m => m.type === 'chunk').length").toInt32(), 4)
    }

    @MainActor
    func testYouTubeBufferCanReaffirmMP4TypeWithoutAborting() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(#"""
            const window = globalThis, events = [];
            window.webkit = {messageHandlers:{souloYouTubePlaybackDownload:{postMessage(m){
                events.push(m); return Promise.resolve(true);
            }}}};
            const btoa = value => value;
            class ManagedMediaSource {
                static isTypeSupported() { return true; }
                addSourceBuffer() { return { appendBuffer() {}, changeType() {}, addEventListener() {} }; }
            }
            class HTMLMediaElement { canPlayType() { return 'probably'; } play() { return Promise.resolve(); } }
            window.ManagedMediaSource = ManagedMediaSource;
            const URL = {createObjectURL() {}};
            const video = {srcObject:new ManagedMediaSource(), currentTime:19, duration:100};
            const document = {addEventListener() {}, querySelector(s) {return s.endsWith('video.html5-main-video') ? video : null;}};
            """#)
        context.evaluateScript(YouTubePlaybackDownload.captureScript(duration: 100, supportsAV1: false))
        XCTAssertFalse(context.evaluateScript(#"ManagedMediaSource.isTypeSupported('video/mp4; codecs="av01.0.05M.08"')"#).toBool())
        XCTAssertTrue(context.evaluateScript(#"ManagedMediaSource.isTypeSupported('video/mp4; codecs="avc1.4d401f"')"#).toBool())
        XCTAssertTrue(context.evaluateScript(#"ManagedMediaSource.isTypeSupported('audio/mp4; codecs="mp4a.40.2"')"#).toBool())
        context.evaluateScript(#"""
            const buffer = video.srcObject.addSourceBuffer('video/mp4; codecs="avc1.4d401f"');
            buffer.appendBuffer(new Uint8Array([65]));
            buffer.changeType('video/mp4;codecs="avc1.4d401f"');
            buffer.appendBuffer(new Uint8Array([66]));
            """#)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("events.map(m => m.type).join(',')").toString(), "chunk,chunk")
        context.evaluateScript("buffer.changeType('video/webm')")
        XCTAssertEqual(context.evaluateScript("events.at(-1).reason").toString(), "format_changed")
    }

    func testPageVideoFrameDataURLDecoding() throws {
        let sourceImage = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 3)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 3))
        }
        let data = try XCTUnwrap(sourceImage.pngData())
        let dataURL = "data:image/png;base64,\(data.base64EncodedString())"

        let decoded = try XCTUnwrap(WebResourceMediaService.image(fromDataURL: dataURL))

        XCTAssertEqual(decoded.cgImage?.width, sourceImage.cgImage?.width)
        XCTAssertEqual(decoded.cgImage?.height, sourceImage.cgImage?.height)
        XCTAssertNil(WebResourceMediaService.image(fromDataURL: "https://example.com/frame.png"))
    }

    func testContextResourceRecognizesDownloadableKinds() throws {
        let image = try XCTUnwrap(WebContextResource(dictionary: [
            "kind": "image",
            "url": "https://example.com/photo.jpg",
            "filename": "photo.jpg"
        ]))

        XCTAssertEqual(image.kind, .image)
        XCTAssertEqual(image.suggestedFilename, "photo.jpg")
        let defaults = UserDefaults.standard
        let key = VideoPlaybackPreferences.showsWebDownloadControlsKey
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        for visible in [true, false, true] {
            defaults.set(visible, forKey: key)
            XCTAssertEqual(WebContextResource.Kind.video.allowsDirectDownload, visible)
            XCTAssertTrue(image.kind.allowsDirectDownload)
            XCTAssertTrue(WebContextResource.Kind.audio.allowsDirectDownload)
            XCTAssertTrue(WebContextResource.Kind.file.allowsDirectDownload)
        }
        XCTAssertTrue(WebViewScripts.contextMenuResourceTracking.contains("csv|epub"))
        XCTAssertFalse(WebViewScripts.contextMenuResourceTracking.contains("epub|mp4"))
        XCTAssertNil(WebContextResource(dictionary: [
            "kind": "image",
            "url": "javascript:alert(1)"
        ]))
    }

    func testMediaResourceFilenameInfersExtensionFromMIMEQuery() throws {
        let video = WebMediaResource(
            kind: .video,
            url: try XCTUnwrap(URL(string: "https://media.example.com/videoplayback?mime=video%2Fmp4&token=abc")),
            title: "Example",
            posterURL: nil
        )
        let audio = WebMediaResource(
            kind: .audio,
            url: try XCTUnwrap(URL(string: "https://media.example.com/audio?type=audio%2Fmpeg")),
            title: "Example",
            posterURL: nil
        )
        let alternateQueryName = WebMediaResource(
            kind: .video,
            url: try XCTUnwrap(URL(string: "https://media.example.com/play?mime_type=video%2Fmp4")),
            title: "Example",
            posterURL: nil
        )
        let extensionlessVideo = WebMediaResource(
            kind: .video,
            url: try XCTUnwrap(URL(string: "https://m.douyin.com/aweme/v1/playwm/?video_id=example")),
            title: "Example",
            posterURL: nil
        )
        let underscoredMIMEVideo = WebMediaResource(
            kind: .video,
            url: try XCTUnwrap(URL(string: "https://media.example.com/video/tos/file?mime_type=video_mp4")),
            title: "Example",
            posterURL: nil
        )

        XCTAssertEqual(video.suggestedFilename, "videoplayback.mp4")
        XCTAssertEqual(audio.suggestedFilename, "audio.mp3")
        XCTAssertEqual(alternateQueryName.suggestedFilename, "play.mp4")
        XCTAssertEqual(extensionlessVideo.suggestedFilename, "playwm.mp4")
        XCTAssertEqual(underscoredMIMEVideo.suggestedFilename, "file.mp4")
    }

    func testMediaDeliveryMetadataParsesStreamingProtocolsAndCompanionAudio() throws {
        let snapshot = WebResourceSnapshot(dictionary: [
            "videos": [
                [
                    "url": "https://cdn.example.com/master.m3u8",
                    "delivery": "hls"
                ],
                [
                    "url": "https://cdn.example.com/video.m4s",
                    "delivery": "separateTracks",
                    "audioURL": "https://cdn.example.com/audio.m4s"
                ],
                [
                    "url": "https://rr.example.com/videoplayback?itag=134",
                    "delivery": "youtubeSABR"
                ]
            ]
        ])

        XCTAssertEqual(snapshot.videos.map(\.delivery), [.hls, .separateTracks, .youtubeSABR])
        XCTAssertEqual(
            snapshot.videos[1].companionAudioURL?.absoluteString,
            "https://cdn.example.com/audio.m4s"
        )
    }

    @MainActor
    func testResourceInspectorRecognizesGenericSeparatedDASHTracks() async throws {
        let webView = WKWebView()
        webView.loadHTMLString(
            """
            <html><head><title>Separated media</title></head><body><script>
            window.__playinfo__ = { data: { dash: {
              video: [
                { height: 720, width: 1280, codecid: 7, bandwidth: 800000,
                  baseUrl: 'https://cdn.example.com/video-720.m4s' },
                { height: 1080, width: 1920, codecid: 12, bandwidth: 1200000,
                  baseUrl: 'https://cdn.example.com/video-hevc.m4s' }
              ],
              audio: [
                { id: 30280, bandwidth: 192000,
                  baseUrl: 'https://cdn.example.com/audio.m4s' }
              ]
            } } };
            </script></body></html>
            """,
            baseURL: try XCTUnwrap(URL(string: "https://example.com/watch"))
        )
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            if !webView.isLoading { break }
        }

        let snapshot = try await WebResourceInspectionService.inspect(webView: webView)
        let video = try XCTUnwrap(snapshot.videos.first)
        XCTAssertEqual(video.delivery, .separateTracks)
        XCTAssertEqual(video.url.absoluteString, "https://cdn.example.com/video-720.m4s")
        XCTAssertEqual(video.companionAudioURL?.absoluteString, "https://cdn.example.com/audio.m4s")
    }

    func testWebAppearanceReadabilityPreferencesCanBeAppliedAndRemoved() {
        let enabled = WebViewScripts.applyWebAppearance(
            forceDark: false,
            reduceMotion: true,
            underlineLinks: true
        )
        let disabled = WebViewScripts.applyWebAppearance(
            forceDark: false,
            reduceMotion: false,
            underlineLinks: false
        )

        XCTAssertTrue(WebViewScripts.webAppearanceBootstrap.contains("soulo-reduce-motion-style"))
        XCTAssertTrue(WebViewScripts.webAppearanceBootstrap.contains("soulo-underline-links-style"))
        XCTAssertTrue(WebViewScripts.webAppearanceBootstrap.contains("style.remove()"))
        XCTAssertTrue(enabled.contains("reduceMotion: true"))
        XCTAssertTrue(enabled.contains("underlineLinks: true"))
        XCTAssertTrue(disabled.contains("reduceMotion: false"))
        XCTAssertTrue(disabled.contains("underlineLinks: false"))
    }

    func testPageZoomCompensationKeepsTheRenderedDocumentAtViewportWidth() {
        let enlarged = WebViewScripts.compensatePageZoomWidth(scale: 1.2)
        let reset = WebViewScripts.compensatePageZoomWidth(scale: 1)

        XCTAssertTrue(enlarged.contains("var scale = 1.20000"))
        XCTAssertTrue(enlarged.contains("100 / scale"))
        XCTAssertTrue(enlarged.contains("root.style.setProperty('width'"))
        XCTAssertTrue(enlarged.contains("'important'"))
        XCTAssertTrue(reset.contains("Math.abs(scale - 1)"))
        XCTAssertTrue(reset.contains("delete window[stateKey]"))
    }

    func testUserScriptURLMatchingSupportsManifestGlobsAndAllURLs() {
        XCTAssertTrue(
            UserScriptURLMatcher.matches(
                url: URL(string: "https://news.example.com/article/42")!,
                patterns: ["*://*.example.com/*"]
            )
        )
        XCTAssertTrue(
            UserScriptURLMatcher.matches(
                url: URL(string: "http://localhost/page")!,
                patterns: ["<all_urls>"]
            )
        )
        XCTAssertTrue(
            UserScriptURLMatcher.matches(
                url: URL(string: "https://example.com/article")!,
                patterns: ["*://*.example.com/*"]
            )
        )
        XCTAssertFalse(
            UserScriptURLMatcher.matches(
                url: URL(string: "https://example.org/")!,
                patterns: ["*://*.example.com/*"]
            )
        )
        XCTAssertTrue(UserScriptURLMatcher.isValid(pattern: "/^https:\\/\\/example\\.com\\//"))
        XCTAssertFalse(UserScriptURLMatcher.isValid(pattern: "ftp://example.com/*"))
        XCTAssertTrue(
            UserScriptURLMatcher.matches(
                url: URL(string: "https://example.com:8443/path")!,
                patterns: ["*://example.com/*"]
            )
        )
        XCTAssertTrue(
            UserScriptURLMatcher.matches(
                url: URL(string: "https://example.com/path")!,
                patterns: ["http*://example.com/*"]
            )
        )
    }

    func testUserScriptLegacyHostnameGlobsStayInsideTheHostBoundary() throws {
        let cases: [(String, String, Bool)] = [
            ("*://encrypted.google.*/search*", "https://encrypted.google.co.uk/search?q=test", true),
            ("https://search.*.cf/search*", "https://search.site.cf/search?q=test", true),
            ("https://search.*.cf/search*", "https://search.site.cf/path/search", false),
            ("https://search.*.cf/search*", "https://search.site.cf@unrelated.example/search", false),
            ("*://*.google*/search*", "https://www.google.co.uk/search?q=test", true),
            ("*://*duckduckgo.com/*", "https://start.duckduckgo.com/?q=test", true),
            ("https://lemonlive*/*", "https://lemonlive2.example/video", true),
            ("https://*.cf:*/*", "https://search.site.cf:8443/page", true),
            ("https://*.cf:*/*", "https://search.site.cf@unrelated.example/page", false),
            ("http*://www.pixiv.net*", "https://www.pixiv.net/artworks/42", true),
            ("http*://www.pixiv.net*", "https://www.pixiv.net.unrelated.example/artworks/42", false),
            ("http*://www.pixiv.net*", "https://www.pixiv.net@unrelated.example/artworks/42", false)
        ]
        for (rule, address, expected) in cases {
            XCTAssertTrue(UserScriptURLMatcher.isValid(pattern: rule), rule)
            XCTAssertEqual(UserScriptURLMatcher.matches(url: try XCTUnwrap(URL(string: address)), patterns: [rule]), expected, address)
        }
    }

    func testUserScriptCompatibilityBridgeAndDocumentEndSchedulingAreValidJavaScript() {
        let script = UserScriptRecord(
            name: "Load Timing",
            source: "window.onload = function() { window.__loaded = true; };",
            injectionTime: .documentEnd
        )
        let bridgeToken = "private-token"
        let bootstrap = UserScriptRuntime.compatibilityBootstrap(
            bridgeToken: bridgeToken,
            script: script
        )
        let wrapped = UserScriptRuntime.wrappedSource(for: script, bridgeToken: bridgeToken)

        XCTAssertTrue(wrapped.contains("DOMContentLoaded"))
        XCTAssertTrue(wrapped.contains("document.readyState === 'loading'"))
        XCTAssertTrue(wrapped.contains("__souloIncludes"))
        XCTAssertTrue(bootstrap.contains("GM_xmlhttpRequest"))
        XCTAssertTrue(bootstrap.contains("souloUserScriptXHR"))
        XCTAssertTrue(bootstrap.contains("GM_getValue"))
        XCTAssertTrue(bootstrap.contains("GM_addStyle"))
        XCTAssertTrue(bootstrap.contains("GM_info"))
        XCTAssertTrue(bootstrap.contains("unsafeWindow"))
        XCTAssertTrue(bootstrap.contains(bridgeToken))
        XCTAssertFalse(bootstrap.contains("window.GM_xmlhttpRequest"))
        assertJavaScriptParses(wrapped)
        assertJavaScriptParses(bootstrap)
    }

    @MainActor
    func testFulibaDocumentStartWaitsForHeadOnceBeforeDOMContentLoaded() async throws {
        let fuliba = UserScriptRecord(
            name: "Renamed assistant",
            source: """
            const style = document.createElement('style');
            style.id = 'fixture-style';
            document['head']['appendChild'](style);
            document.addEventListener('DOMContentLoaded', () => { window.assistantReady = true; });
            """,
            grants: ["none"],
            version: "1.0.4",
            downloadURL: "https://raw.githubusercontent.com/lingyuncrystal/fuliba-assistant-mobile/main/fuliba-assistant.user.js",
            injectionTime: .documentStart
        )
        let ordinary = UserScriptRecord(name: "Early hook", source: "window.earlyHook = true;",
                                        grants: ["none"], injectionTime: .documentStart)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        for script in [fuliba, ordinary] {
            config.userContentController.addUserScript(WKUserScript(source: UserScriptRuntime.wrappedSource(for: script),
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        config.userContentController.addUserScript(WKUserScript(source: "window.hookedAtStart = !!window.earlyHook;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: config)
        try await loadUserScriptTestPage(web)

        let styles = try await evaluate("document.head.querySelectorAll('#fixture-style').length", in: web)
        let ready = try await evaluate("!!window.assistantReady", in: web)
        let immediate = try await evaluate("window.hookedAtStart", in: web)
        XCTAssertEqual(styles as? Int, 1)
        XCTAssertEqual(ready as? Bool, true)
        XCTAssertEqual(immediate as? Bool, true)
    }

    @MainActor
    func testDocumentEndRequirementCanExportToThePageWindow() async throws {
        let dependency = "https://fixture.example/bundle.js"
        let script = UserScriptRecord(name: "UMD Export",
            source: "window.libraryExportVisible = typeof souloFixtureLibrary === 'object';",
            requiredURLs: [dependency],
            requiredSources: [dependency: "(function(){this.souloFixtureLibrary = {};}).call(this);"],
            injectionTime: .documentEnd)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: UserScriptRuntime.wrappedSource(for: script),
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: configuration)
        try await loadUserScriptTestPage(web)
        let visible = try await evaluate("libraryExportVisible", in: web)
        XCTAssertEqual(visible as? Bool, true)
    }

    func testUserScriptExplicitGrantsLimitRuntimeAPIsAndRestoreStoredValues() {
        let script = UserScriptRecord(
            name: "Storage",
            source: "",
            grants: ["GM_getValue", "GM_setValue"],
            storedValues: ["theme": #"{"value":"dark"}"#]
        )
        let bootstrap = UserScriptRuntime.compatibilityBootstrap(bridgeToken: "token", script: script)

        XCTAssertTrue(bootstrap.contains("GM_getValue"))
        XCTAssertTrue(bootstrap.contains("GM_setValue"))
        let context = JSContext()!
        context.evaluateScript("var window=globalThis;")
        context.evaluateScript(bootstrap)
        XCTAssertEqual(context.evaluateScript("GM_getValue('theme')")?.toString(), "dark")
        XCTAssertFalse(bootstrap.contains("var GM_addStyle"))
        XCTAssertFalse(bootstrap.contains("var GM_xmlhttpRequest"))
        assertJavaScriptParses(bootstrap)
    }

    @MainActor
    func testUserScriptMetadataParsesIdentityDescriptionAndRequirements() {
        let metadata = BrowserExtensionService.parseMetadata(from: """
        // ==UserScript==
        // @name Metadata Probe
        // @description Improves the page
        // @author Soulo
        // @homepageURL https://example.com/home
        // @updateURL https://example.com/update.user.js
        // @downloadURL https://example.com/download.user.js
        // @match https://example.com/*
        // @match https://example.com/*
        // @require https://cdn.example.com/helper.js
        // @resource theme https://cdn.example.com/theme.css
        // ==/UserScript==
        """)

        XCTAssertEqual(metadata.description, "Improves the page")
        XCTAssertEqual(metadata.author, "Soulo")
        XCTAssertEqual(metadata.homepageURL, "https://example.com/home")
        XCTAssertEqual(metadata.updateURL, "https://example.com/update.user.js")
        XCTAssertEqual(metadata.downloadURL, "https://example.com/download.user.js")
        XCTAssertEqual(metadata.patterns, ["https://example.com/*"])
        XCTAssertEqual(metadata.requiredURLs, ["https://cdn.example.com/helper.js"])
        XCTAssertEqual(metadata.resources, ["theme": "https://cdn.example.com/theme.css"])
    }

    @MainActor
    func testFullPageCapturePreparationLoadsLazyResourcesAndRestoresScrollPosition() {
        let script = WebPageCaptureService.resourcePreparationScript

        XCTAssertTrue(script.contains("document.images"))
        XCTAssertTrue(script.contains("document.fonts"))
        XCTAssertTrue(script.contains("window.scrollTo(originalX, originalY)"))
        assertAsyncJavaScriptParses(script)
    }

    @MainActor
    func testUserScriptRuntimeActuallyExecutesInsideWKWebView() async throws {
        let webView = WKWebView(frame: .zero)
        try await loadUserScriptTestPage(webView)
        _ = try await evaluate("globalThis.__souloUserScriptProbe = 0", in: webView)
        let script = UserScriptRecord(
            name: "Runtime Probe",
            source: "globalThis.__souloUserScriptProbe += 1;",
            matchPatterns: ["*"]
        )

        let result: Result<Any?, Error> = await withCheckedContinuation { continuation in
            UserScriptRuntime.execute(script, on: webView) { result in
                continuation.resume(returning: result)
            }
        }
        if case let .failure(error) = result { throw error }

        let value = try await evaluate("globalThis.__souloUserScriptProbe", in: webView)
        XCTAssertEqual((value as? NSNumber)?.intValue, 1)
    }

    @MainActor
    func testUserScriptWebRequestRulesInWKWebView() async throws {
        let files = ["/page", "/outside", "/fetch-block", "/xhr-block", "/source", "/target", "/keep", "/path-block", "/other-block"]
        let server = try DownloadPlaybackHTTPFixture(files: Dictionary(uniqueKeysWithValues: files.map { ($0, Data($0.utf8)) }))
        defer { server.stop() }
        let origin = try await server.start()
        let script = UserScriptRecord(
            name: "Request rule probe",
            source: #"""
            window.hits = [];
            window.registerRules = GM_webRequest;
            const rules = [
                {selector: '*-block', action: 'cancel'},
                {selector: {include: '/keep$/', exclude: ['*keep']}, action: {cancel: true}},
                {selector: {match: '*://127.0.0.1/*'},
                 action: {redirect: {from: '/source$', to: '/target'}}}
            ];
            GM_webRequest(rules, (action, status, details) => {
                hits.push([action, status, new URL(details.url).pathname,
                    details.redirect_url ? new URL(details.redirect_url).pathname : '']);
            });
            """#,
            matchPatterns: ["http://127.0.0.1/*"],
            excludePatterns: ["http://127.0.0.1/outside"],
            grants: ["GM_webRequest"],
            injectionTime: .documentStart
        )
        let webView = WKWebView(frame: .zero)
        let otherScript = UserScriptRecord(
            name: "Independent request rule",
            source: "GM_webRequest([{selector: '*other-block', action: 'cancel'}]);",
            matchPatterns: ["http://127.0.0.1/page"], grants: ["GM_webRequest"], injectionTime: .documentStart
        )
        for record in [script, otherScript] {
            webView.configuration.userContentController.addUserScript(WKUserScript(
                source: UserScriptRuntime.wrappedSource(for: record, bridgeToken: "request-test"),
                injectionTime: .atDocumentStart, forMainFrameOnly: true
            ))
        }
        webView.load(URLRequest(url: origin.appendingPathComponent("page")))
        for _ in 0..<100 {
            if (try? await evaluate("location.pathname === '/page' && document.readyState === 'complete'", in: webView)) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let raw = try await webView.callAsyncJavaScript(#"""
            const load = async input => (await fetch(input)).text();
            const xhr = (path, method = 'GET', body) => new Promise(resolve => {
                const request = new XMLHttpRequest();
                const events = [];
                request.onreadystatechange = () => events.push(request.readyState);
                request.onload = () => resolve([request.responseText, events]);
                request.onerror = () => resolve(['error', request.status, events]);
                request.open(method, path);
                request.setRequestHeader('X-Rule', 'kept');
                request.timeout = 2000;
                request.responseType = 'text';
                request.send(body);
            });
            const result = [];
            // An invalid re-registration must leave the preceding rules intact.
            try { registerRules([{selector: '/[/', action: 'cancel'}]); }
            catch (error) { result.push(error.name); }
            const controller = new AbortController();
            controller.abort();
            try { await fetch('/fetch-block', {signal: controller.signal}); } catch (error) { result.push(error.name); }
            try { await load('/fetch-block'); } catch (error) { result.push(error.name); }
            result.push(await xhr('/xhr-block', 'POST', 'canceled body'));
            result.push(await load(new Request('/source', {headers: {'X-Rule': 'fetch'}})));
            result.push(await xhr('/source', 'POST', 'payload'));
            result.push(await load('/keep'));
            history.pushState({}, '', '/outside');
            result.push(await load('/path-block'));
            history.replaceState({}, '', '/page');
            const pending = new XMLHttpRequest();
            pending.open('GET', '/path-block');
            registerRules([], null);
            result.push(await new Promise(resolve => {
                pending.onload = () => resolve(pending.responseText);
                pending.send();
            }));
            try { await load('/other-block'); } catch (error) { result.push(error.name); }
            registerRules([
                {selector: '*source', action: {redirect: 'http://localhost/target'}},
                {selector: '*keep', action: {redirect: '/outside'}}
            ], (action, status, details) => hits.push([action, status, Boolean(details.description)]));
            result.push(await load('/source'), await load('/keep'));
            return JSON.stringify({result, hits, pageAPI: typeof window.GM_webRequest});
            """#, arguments: [:], contentWorld: .page)
        let result = try XCTUnwrap(raw as? String)
        XCTAssertEqual(result, #"{"result":["SyntaxError","AbortError","TypeError",["error",0,[1,4]],"/target",["/target",[1,2,3,4]],"/keep","/path-block","/path-block","TypeError","/source","/keep"],"hits":[["cancel","ok","/fetch-block",""],["cancel","ok","/xhr-block",""],["redirect","ok","/source","/target"],["redirect","ok","/source","/target"],["redirect","error",true],["redirect","error",true]],"pageAPI":"undefined"}"#)

        let requests = server.receivedRequests
        XCTAssertFalse(requests.contains { ["/fetch-block", "/xhr-block", "/outside", "/other-block"].contains($0.path) })
        XCTAssertEqual(requests.filter { $0.path == "/source" }.count, 1)
        let redirectedFetch = try XCTUnwrap(requests.first { $0.path == "/target" && $0.method == "GET" })
        XCTAssertEqual(redirectedFetch.headers["x-rule"], "fetch")
        let redirectedXHR = try XCTUnwrap(requests.first { $0.path == "/target" && $0.method == "POST" })
        XCTAssertEqual(redirectedXHR.headers["x-rule"], "kept")
        XCTAssertEqual(redirectedXHR.body, Data("payload".utf8))

        webView.load(URLRequest(url: origin.appendingPathComponent("outside")))
        for _ in 0..<100 {
            if (try? await evaluate("location.pathname === '/outside' && document.readyState === 'complete'", in: webView)) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let outside = try await webView.callAsyncJavaScript("""
            return typeof registerRules === 'undefined' && await (await fetch('/fetch-block')).text() === '/fetch-block';
            """, arguments: [:], contentWorld: .page)
        XCTAssertEqual(outside as? Bool, true)
    }

    func testUserScriptWebRequestRequiresExplicitGrant() {
        for grants: [String] in [[], ["none"], ["GM_xmlhttpRequest"], ["none", "GM_webRequest"]] {
            let script = UserScriptRecord(name: "No request grant", source: "", grants: grants)
            XCTAssertFalse(script.allowsWebRequest)
            XCTAssertFalse(UserScriptRuntime.wrappedSource(for: script).contains("__souloBindWebRequest"))
        }
        let script = UserScriptRecord(name: "Request grant", source: "", matchPatterns: ["*"], grants: ["GM_webRequest"])
        XCTAssertTrue(script.allowsWebRequest)
        XCTAssertTrue(script.unsupportedGrants.isEmpty)
        let wrapped = UserScriptRuntime.wrappedSource(for: script)
        XCTAssertTrue(wrapped.contains("__souloBindWebRequest"))
        XCTAssertFalse(wrapped.contains("var GM_xmlhttpRequest"))
        assertJavaScriptParses(wrapped)
    }

    @MainActor
    func testUserScriptNotificationOptionsAndCompletionInWKWebView() async throws {
        let webView = WKWebView(frame: .zero)
        try await loadUserScriptTestPage(webView)
        _ = try await evaluate("""
        window.notificationRoots=[];window.openedNotificationURLs=[];
        const attach=Element.prototype.attachShadow;
        Element.prototype.attachShadow=function(options){const root=attach.call(this,options);notificationRoots.push(root);return root;};
        window.open=url=>openedNotificationURLs.push(url);
        true;
        """, in: webView)
        let script = UserScriptRecord(name: "Notifications", source: """
        window.notificationResult=(async()=>{
          var done=0, clicks=0;
          var first=GM.notification({text:'First',tag:'progress',ondone:()=>done++});
          var second=GM.notification({text:'Second',tag:'progress',title:'Updated',url:'/ignored',
            image:'data:image/gif;base64,R0lGODlhAQABAAAAACw=',
            onclick:event=>{event.preventDefault();clicks++;throw Error('fixture');},ondone:()=>done++});
          var replacement=notificationRoots[1], button=replacement.querySelector('button');
          var replaced=!notificationRoots[0].host.isConnected && replacement.host.isConnected;
          var image=button.querySelector('img').src.startsWith('data:image/gif');
          var heading=button.querySelector('strong').textContent;
          button.click();button.click();
          GM_notification('Legacy text','Legacy title','',()=>clicks++);
          var legacy=notificationRoots[2].querySelector('button');
          var legacyTitle=legacy.querySelector('strong').textContent;
          legacy.click();
          var navigated=GM.notification({text:'Open',url:'/target'});
          notificationRoots[3].querySelector('button').click();
          var removed=GM.notification({text:'Removed',timeout:30,ondone:()=>done++});
          notificationRoots[4].host.remove();
          var removedOutcome=await removed;
          var hidden=GM.notification({text:'Hidden',ondone:()=>done++});
          dispatchEvent(new PageTransitionEvent('pagehide',{persisted:true}));
          var outcomes=await Promise.all([first,second,navigated,removedOutcome,hidden]);
          return {replaced,image,heading,legacyTitle,outcomes,done,clicks,opened:openedNotificationURLs};
        })();
        """, matchPatterns: ["*"], grants: ["GM_notification", "GM.notification"])
        let result: Result<Any?, Error> = await withCheckedContinuation { continuation in
            UserScriptRuntime.execute(script, on: webView) { continuation.resume(returning: $0) }
        }
        if case let .failure(error) = result { throw error }
        let raw = try await webView.callAsyncJavaScript("""
        return await Promise.race([window.notificationResult,new Promise((_,reject)=>setTimeout(()=>reject(Error('Notification did not finish')),1500))]);
        """, arguments: [:], in: nil, contentWorld: .page)
        let facts = try XCTUnwrap(raw as? [String: Any])
        XCTAssertEqual(facts["replaced"] as? Bool, true)
        XCTAssertEqual(facts["image"] as? Bool, true)
        XCTAssertEqual(facts["heading"] as? String, "Updated")
        XCTAssertEqual(facts["legacyTitle"] as? String, "Legacy title")
        XCTAssertEqual(facts["outcomes"] as? [Bool], [false, true, true, false, false])
        XCTAssertEqual(facts["done"] as? Int, 4)
        XCTAssertEqual(facts["clicks"] as? Int, 2)
        XCTAssertEqual(facts["opened"] as? [String], ["https://example.com/target"])
    }

    @MainActor
    func testExpandedUserScriptDOMStorageAndURLAPIsExecuteInsideWKWebView() async throws {
        let webView = WKWebView(frame: .zero)
        try await loadUserScriptTestPage(webView)
        let script = UserScriptRecord(
            name: "Expanded API Probe",
            source: """
            var __changes = [];
            var __listener = GM_addValueChangeListener('theme', function(key, oldValue, newValue, remote) {
                __changes.push([key, oldValue, newValue, remote]);
            });
            GM_setValues({ theme: 'dark', count: 2 });
            var __values = GM_getValues({ theme: 'light', missing: 7 });
            GM_deleteValues(['count']);
            GM_removeValueChangeListener(__listener);
            var __element = GM_addElement('button', { id: 'soulo-expanded-probe', textContent: 'Ready' });
            var __events = [], __properties = [];
            var __hasURLChange = window.onurlchange === null;
            if (__hasURLChange) window.addEventListener('urlchange', function(event) { __events.push([event.url, event.detail.url]); });
            window.onurlchange = function(event) { __properties.push([event.url, this === window]); };
            history.pushState(null, '', '#first');
            history.replaceState(null, '', '#second');
            history.replaceState(null, '', '#second');
            globalThis.__expandedResult = {
                values: __values,
                keys: GM_listValues(),
                changes: __changes,
                elementText: __element.textContent,
                supported: __hasURLChange,
                urlEvents: __events,
                urlHandlers: __properties
            };
            """,
            matchPatterns: ["*"],
            grants: [
                "GM_getValues", "GM_setValues", "GM_deleteValues", "GM_listValues",
                "GM_addValueChangeListener", "GM_removeValueChangeListener",
                "GM_addElement", "window.onurlchange"
            ]
        )

        let result: Result<Any?, Error> = await withCheckedContinuation { continuation in
            UserScriptRuntime.execute(script, on: webView) { continuation.resume(returning: $0) }
        }
        if case let .failure(error) = result { throw error }

        let rawProbe = try await evaluate("globalThis.__expandedResult", in: webView)
        let probe = try XCTUnwrap(rawProbe as? [String: Any])
        let values = try XCTUnwrap(probe["values"] as? [String: Any])
        XCTAssertEqual(values["theme"] as? String, "dark")
        XCTAssertEqual((values["missing"] as? NSNumber)?.intValue, 7)
        XCTAssertEqual(probe["elementText"] as? String, "Ready")
        XCTAssertEqual((probe["changes"] as? [Any])?.count, 1)
        XCTAssertEqual(probe["keys"] as? [String], ["theme"])
        XCTAssertEqual(probe["supported"] as? Bool, true)
        let events = try XCTUnwrap(probe["urlEvents"] as? [[String]])
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.allSatisfy { $0.count == 2 && $0[0] == $0[1] })
        XCTAssertEqual(events.compactMap { $0.first.flatMap { URL(string: $0)?.fragment } }, ["first", "second"])
        let handlers = try XCTUnwrap(probe["urlHandlers"] as? [[Any]])
        XCTAssertEqual(handlers.compactMap { $0.first as? String }, events.compactMap(\.first))
        XCTAssertEqual(handlers.compactMap { $0.last as? Bool }, [true, true])
    }

    @MainActor
    func testUserScriptMenuOnlyForwardsTheSupportedNativeAction() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let bridge = OfflineGreasyForkBridge()
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "souloUserScriptAPI")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        try await loadUserScriptTestPage(webView)
        let script = UserScriptRecord(name: "Menu", source: """
        const fallback = () => { window.fallbackCalled = true; };
        GM_registerMenuCommand("Close", fallback, {souloAction: "closeNormalTabs"});
        GM_registerMenuCommand("Unknown", fallback, {souloAction: "unknown"});
        GM_registerMenuCommand("Normal", fallback, "x");
        """, matchPatterns: ["*"], grants: ["GM_registerMenuCommand"])
        _ = try await evaluate(UserScriptRuntime.wrappedSource(for: script), in: webView)
        for _ in 0..<50 where bridge.commands.count < 3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(bridge.commands.count, 3)
        XCTAssertEqual(bridge.menuActions, ["Close": "closeNormalTabs"])
        XCTAssertTrue(bridge.errors.isEmpty)
        let called = try await evaluate("!!window.fallbackCalled", in: webView)
        XCTAssertEqual(called as? Bool, false)
    }

    @MainActor
    func testExpandedUserScriptAPIsArePermissionScopedAndParseAsJavaScript() {
        let grants = [
            "GM_registerMenuCommand", "GM_unregisterMenuCommand", "GM_notification",
            "GM_openInTab", "GM_closeTab", "GM_focusTab", "GM_download",
            "GM_getTab", "GM_saveTab", "GM_getTabs", "GM_cookie",
            "GM_getResourceText", "GM_getResourceURL"
        ]
        let script = UserScriptRecord(
            name: "Native API Probe",
            source: "",
            grants: grants,
            connectDomains: ["example.com"],
            resources: ["fixture": "https://example.com/fixture.txt"]
        )
        let bootstrap = UserScriptRuntime.compatibilityBootstrap(
            bridgeToken: "native-api-token",
            script: script
        )
        XCTAssertTrue(script.unsupportedGrants.isEmpty)

        for symbol in [
            "GM_registerMenuCommand", "GM_notification", "GM_openInTab", "GM_closeTab",
            "GM_focusTab", "GM_download", "GM_getTab", "GM_cookie",
            "GM_getResourceText", "GM_getResourceURL"
        ] {
            XCTAssertTrue(bootstrap.contains(symbol), "Missing \(symbol)")
        }
        XCTAssertTrue(bootstrap.contains("fixture.txt"))
        assertJavaScriptParses(bootstrap)
    }

    @MainActor
    func testUserScriptBulkStorageIsValidatedAtomically() throws {
        let marker = UUID().uuidString
        let source = """
        // ==UserScript==
        // @name Bulk Storage \(marker)
        // @namespace com.soulo.tests.bulk.\(marker)
        // @match https://example.com/*
        // @grant GM_setValues
        // ==/UserScript==
        """
        let service = BrowserExtensionService.shared
        let record = try service.saveUserScript(
            id: nil,
            fallbackName: marker,
            source: source,
            explicitPatterns: nil,
            injectionTime: nil
        )
        defer { service.deleteUserScript(record.id) }

        try service.setStoredValues(
            ["theme": #"{"value":"dark"}"#, "count": #"{"value":2}"#],
            scriptID: record.id
        )
        XCTAssertEqual(service.userScript(id: record.id)?.storedValues?.count, 2)

        XCTAssertThrowsError(
            try service.setStoredValues(
                ["valid": #"{"value":true}"#, "invalid": "not-json"],
                scriptID: record.id
            )
        )
        XCTAssertNil(service.userScript(id: record.id)?.storedValues?["valid"])
        XCTAssertEqual(service.userScript(id: record.id)?.storedValues?.count, 2)
    }

    @MainActor
    func testRetiredReadingProgressLeavesMarketInstalledCopy() throws {
        let namespace = "com.dkluge.soulo.examples.reading-progress"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = UserScriptRecord(name: "Reading Progress", source: "// bundled", namespace: namespace, isBuiltIn: true)
        let installed = UserScriptRecord(name: "Reading Progress", source: "// market", namespace: namespace)
        let scripts = try JSONSerialization.jsonObject(with: JSONEncoder().encode([bundled, installed]))
        try JSONSerialization.data(withJSONObject: ["userScripts": scripts, "webExtensions": []])
            .write(to: root.appendingPathComponent("extensions.json"))

        let service = BrowserExtensionService(extensionRoot: root)
        XCTAssertNil(BuiltInUserScripts.definition(namespace: namespace))
        XCTAssertNil(service.userScript(id: bundled.id))
        XCTAssertEqual(service.userScript(id: installed.id), installed)
        XCTAssertNotNil(BuiltInUserScripts.definition(namespace: BuiltInUserScripts.readerNamespace))
    }

    @MainActor
    func testBuiltInScriptRefreshPreservesUserState() throws {
        let definition = try XCTUnwrap(BuiltInUserScripts.definition(namespace: BuiltInUserScripts.readerNamespace))
        var existing = definition.makeRecord()
        existing.isEnabled = true
        existing.storedValues = ["theme": #"{"value":"dark"}"#]
        let refreshed = definition.makeRecord(preserving: existing)

        XCTAssertEqual(refreshed.id, existing.id)
        XCTAssertTrue(refreshed.isEnabled)
        XCTAssertEqual(refreshed.storedValues, existing.storedValues)
        XCTAssertEqual(refreshed.source, definition.source)
        XCTAssertEqual(refreshed.version, definition.metadata.version)
    }

    @MainActor
    func testBundledScriptsCanBeEditedAndDeletedWithoutReseeding() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = BrowserExtensionService(extensionRoot: root)
        let reader = try XCTUnwrap(service.userScripts.first { $0.namespace == BuiltInUserScripts.readerNamespace })
        let edited = try service.saveUserScript(id: reader.id, fallbackName: reader.name,
            source: reader.source + "\n// Local edit", explicitPatterns: nil, injectionTime: nil)
        XCTAssertEqual(edited.id, reader.id)
        let reopened = BrowserExtensionService(extensionRoot: root)
        XCTAssertEqual(reopened.userScript(id: reader.id)?.source, edited.source)
        reopened.deleteUserScript(reader.id)
        XCTAssertFalse(BrowserExtensionService(extensionRoot: root).userScripts.contains {
            $0.namespace == BuiltInUserScripts.readerNamespace
        })
    }

    @MainActor
    func testDisabledExtensionsUsePackagedIconsAndPreserveTheirOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let records = ["First", "Second"].map { name in
            WebExtensionRecord(id: UUID(), name: name, version: "1", storedResourceName: "package",
                requestedPermissionCount: 0, requestedSiteCount: 0, compatibilityWarningCount: nil,
                isEnabled: false, installedAt: Date())
        }
        for record in records {
            let folder = root.appendingPathComponent("WebExtensions/\(record.id.uuidString)/package")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let png = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).pngData { context in
                UIColor.systemBlue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
            }
            try png.write(to: folder.appendingPathComponent("icon.png"))
            try Data(#"{"icons":{"48":"icon.png"}}"#.utf8).write(to: folder.appendingPathComponent("manifest.json"))
        }
        let encoded = try JSONEncoder().encode(records)
        let store = ["userScripts": [], "webExtensions": try JSONSerialization.jsonObject(with: encoded)] as [String: Any]
        try JSONSerialization.data(withJSONObject: store).write(to: root.appendingPathComponent("extensions.json"))
        let service = BrowserExtensionService(extensionRoot: root)
        XCTAssertNotNil(service.installedWebExtensionIcon(records[0]))
        try service.moveWebExtensions(from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(BrowserExtensionService(extensionRoot: root).webExtensions.map(\.id), [records[1].id, records[0].id])
    }

    @MainActor
    func testUserScriptRunInFiltersInstalledAndRestoredScripts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = BrowserExtensionService(extensionRoot: root)
        let url = try XCTUnwrap(URL(string: "https://example.com/"))
        func save(_ name: String, _ directives: String) throws -> UserScriptRecord {
            try service.saveUserScript(id: nil, fallbackName: name, source: """
            // ==UserScript==
            // @namespace com.soulo.run-in.\(name)
            // @match https://example.com/*
            \(directives)
            // ==/UserScript==
            globalThis.runInExample = true;
            """, explicitPatterns: nil, injectionTime: nil)
        }
        let normal = try save("normal", "// @run-in normal-tabs\n// @run-in incognito-tabs")
        let privateOnly = try save("private", "// @run-in incognito-tabs")
        let containerOnly = try save("container", "// @run-in container-id-2")
        let unrestricted = try save("unrestricted", "")
        let installed = Set(service.scripts(for: url, at: .documentEnd).map(\.id))
        XCTAssertTrue(installed.isSuperset(of: [normal.id, unrestricted.id]))
        XCTAssertTrue(installed.isDisjoint(with: [privateOnly.id, containerOnly.id]))
        XCTAssertTrue(UserScriptRuntime.wrappedSource(for: privateOnly).isEmpty)
        XCTAssertEqual(normal.runInContexts, ["normal-tabs", "incognito-tabs"])

        let file = root.appendingPathComponent("extensions.json")
        var store = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var records = try XCTUnwrap(store["userScripts"] as? [[String: Any]])
        for index in records.indices { records[index]["runInContexts"] = nil }
        store["userScripts"] = records
        try JSONSerialization.data(withJSONObject: store).write(to: file, options: .atomic)
        let restored = BrowserExtensionService(extensionRoot: root)
        XCTAssertEqual(restored.userScript(id: privateOnly.id)?.runInContexts, ["incognito-tabs"])
        XCTAssertEqual(Set(restored.scripts(for: url, at: .documentEnd).map(\.id)), installed)
    }

    @MainActor
    func testUserScriptInstallParsesMetadataAndEnableSwitchControlsSelection() throws {
        let marker = UUID().uuidString
        let source = """
        // ==UserScript==
        // @name Selection Probe \(marker)
        // @namespace com.soulo.tests.\(marker)
        // @version 1.2.3
        // @match https://example.com/*
        // @exclude https://example.com/private/*
        // @grant GM_xmlhttpRequest
        // @connect api.example.com
        // @run-at document-start
        // ==/UserScript==
        globalThis.__souloSelectionProbe = true;
        """
        let service = BrowserExtensionService.shared
        let record = try service.saveUserScript(
            id: nil,
            fallbackName: "Fallback",
            source: source,
            explicitPatterns: nil,
            injectionTime: nil
        )
        defer { service.deleteUserScript(record.id) }

        XCTAssertEqual(record.name, "Selection Probe \(marker)")
        XCTAssertEqual(record.namespace, "com.soulo.tests.\(marker)")
        XCTAssertEqual(record.version, "1.2.3")
        XCTAssertEqual(record.excludePatterns, ["https://example.com/private/*"])
        XCTAssertEqual(record.grants, ["GM_xmlhttpRequest"])
        XCTAssertEqual(record.connectDomains, ["api.example.com"])
        XCTAssertEqual(record.injectionTime, .documentStart)
        XCTAssertTrue(service.scripts(
            for: URL(string: "https://example.com/article")!,
            at: .documentStart
        ).contains { $0.id == record.id })
        XCTAssertFalse(service.scripts(
            for: URL(string: "https://example.com/private/account")!,
            at: .documentStart
        ).contains { $0.id == record.id })

        service.setUserScriptEnabled(record.id, enabled: false)
        XCTAssertFalse(service.scripts(
            for: URL(string: "https://example.com/article")!,
            at: .documentStart
        ).contains { $0.id == record.id })
    }

    @MainActor
    func testUserScriptReinstallUpdatesNamespacedRecordWithoutCreatingADuplicate() throws {
        let marker = UUID().uuidString
        let service = BrowserExtensionService.shared
        let firstSource = """
        // ==UserScript==
        // @name Update Probe \(marker)
        // @namespace com.soulo.update.\(marker)
        // @version 1.0
        // @match https://example.com/*
        // ==/UserScript==
        globalThis.__version = 1;
        """
        let first = try service.saveUserScript(
            id: nil,
            fallbackName: "Probe",
            source: firstSource,
            explicitPatterns: nil,
            injectionTime: nil
        )
        defer { service.deleteUserScript(first.id) }

        let updated = try service.saveUserScript(
            id: nil,
            fallbackName: "Probe",
            source: firstSource.replacingOccurrences(of: "@version 1.0", with: "@version 2.0"),
            explicitPatterns: nil,
            injectionTime: nil
        )

        XCTAssertEqual(updated.id, first.id)
        XCTAssertEqual(updated.version, "2.0")
        XCTAssertEqual(service.userScripts.filter { $0.id == first.id }.count, 1)
    }

    @MainActor
    func testUserScriptRejectsInvalidWebsiteRule() {
        XCTAssertThrowsError(
            try BrowserExtensionService.shared.saveUserScript(
                id: nil,
                fallbackName: "Invalid",
                source: "globalThis.invalid = true;",
                explicitPatterns: ["ftp://example.com/*"],
                injectionTime: .documentEnd
            )
        )
    }

    func testUserScriptConnectPolicyHonorsDeclaredDomains() {
        let script = UserScriptRecord(
            name: "Network",
            source: "",
            connectDomains: ["api.example.com/", "self"]
        )
        XCTAssertTrue(UserScriptConnectPolicy.isValid(declaration: "api.example.com/"))
        XCTAssertFalse(UserScriptConnectPolicy.isValid(declaration: "api.example.com/extra"))
        XCTAssertTrue(UserScriptConnectPolicy.allows(
            url: URL(string: "https://v2.api.example.com/data")!,
            script: script,
            pageURL: URL(string: "https://www.example.org")!
        ))
        XCTAssertTrue(UserScriptConnectPolicy.allows(
            url: URL(string: "https://www.example.org/data")!,
            script: script,
            pageURL: URL(string: "https://www.example.org")!
        ))
        XCTAssertFalse(UserScriptConnectPolicy.allows(
            url: URL(string: "https://tracker.invalid/data")!,
            script: script,
            pageURL: URL(string: "https://www.example.org")!
        ))
        XCTAssertFalse(UserScriptHTTPBridge.isAllowedTarget(
            URL(string: "http://127.0.0.1/private")!,
            script: script,
            pageURL: URL(string: "https://www.example.org")!
        ))
        XCTAssertFalse(UserScriptHTTPBridge.isAllowedTarget(
            URL(string: "https://api.example.com.evil.invalid/data")!,
            script: script,
            pageURL: URL(string: "https://www.example.org")!
        ))
    }

    func testUserScriptConnectUsesTheExactIDNAHost() throws {
        let declaration = "api.baichuan‑ai.com"
        XCTAssertTrue(UserScriptConnectPolicy.isValid(declaration: declaration))
        XCTAssertFalse(UserScriptConnectPolicy.isValid(declaration: "example.com@unrelated.test"))
        XCTAssertFalse(UserScriptConnectPolicy.isValid(declaration: "api%2eexample.com"))
        let script = UserScriptRecord(name: "Test", source: "true", connectDomains: [declaration])
        let unicode = try XCTUnwrap(URL(string: "https://api.xn--baichuanai-xt6e.com/path"))
        let lookalike = try XCTUnwrap(URL(string: "https://api.baichuan-ai.com/path"))
        XCTAssertTrue(UserScriptConnectPolicy.allows(url: unicode, script: script, pageURL: nil))
        XCTAssertFalse(UserScriptConnectPolicy.allows(url: lookalike, script: script, pageURL: nil))
    }

    func testUserScriptWithoutConnectIsRestrictedToCurrentHost() {
        let script = UserScriptRecord(name: "Same Site", source: "")
        let pageURL = URL(string: "https://www.example.org/article")!

        XCTAssertTrue(UserScriptConnectPolicy.allows(
            url: URL(string: "https://www.example.org/api")!,
            script: script,
            pageURL: pageURL
        ))
        XCTAssertFalse(UserScriptConnectPolicy.allows(
            url: URL(string: "https://api.example.org/data")!,
            script: script,
            pageURL: pageURL
        ))
    }

    @MainActor
    func testXiaohongshuSearchURLPreservesArbitrarySearchText() throws {
        let platform = try XCTUnwrap(PlatformDataStore.defaultPlatforms().first { $0.name == "platform_xiaohongshu" })
        XCTAssertEqual(platform.interactionType, .urlSearch)
        for query in ["O'Reilly", "猫 & 狗 + #tag?x=1", "');window.injected=true;//", "line\nnext\u{2028}行"] {
            let url = try XCTUnwrap(platform.searchURL(for: query))
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.host, "www.xiaohongshu.com")
            XCTAssertEqual(components.queryItems?.first(where: { $0.name == "keyword" })?.value, query)
            XCTAssertEqual(components.queryItems?.count, 3)
            XCTAssertNil(components.fragment)
        }
    }

    private func assertJavaScriptParses(_ script: String, file: StaticString = #filePath, line: UInt = #line) {
        let context = JSContext()!
        context.evaluateScript("new Function(\(javaScriptStringLiteral(script)))")
        XCTAssertNil(context.exception, file: file, line: line)
    }

    private func assertAsyncJavaScriptParses(_ script: String, file: StaticString = #filePath, line: UInt = #line) {
        let context = JSContext()!
        let wrapped = "return (async () => {\n\(script)\n})();"
        context.evaluateScript("new Function(\(javaScriptStringLiteral(wrapped)))")
        XCTAssertNil(context.exception, file: file, line: line)
    }

    private func javaScriptStringLiteral(_ value: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [value], options: [])
        let arrayLiteral = String(data: data, encoding: .utf8)!
        return "(\(arrayLiteral))[0]"
    }

    @MainActor
    private func loadUserScriptTestPage(_ webView: WKWebView) async throws {
        let marker = "fixture-" + UUID().uuidString
        webView.loadHTMLString("<html><body id='\(marker)'>UserScript fixture</body></html>", baseURL: URL(string: "https://example.com/"))
        for _ in 0..<100 {
            if (try? await webView.evaluateJavaScript("document.readyState==='complete' && location.protocol==='https:' && document.body && document.body.id==='\(marker)'")) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("UserScript fixture did not load")
        throw URLError(.timedOut)
    }

    @MainActor
    private func evaluate(_ script: String, in webView: WKWebView) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { value, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: value)
                }
            }
        }
    }

}

private final class PortableHLSFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "hls-fixture.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let data: Data?
        switch url.path {
        case "/aes/master.m3u8":
            data = Data("""
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-STREAM-INF:BANDWIDTH=128000,CODECS="avc1.42E01E,mp4a.40.2",RESOLUTION=320x180
            playlist.m3u8
            """.utf8)
        case "/aes/playlist.m3u8":
            data = Data("""
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-TARGETDURATION:2
            #EXT-X-MEDIA-SEQUENCE:0
            #EXT-X-KEY:METHOD=AES-128,URI="enc.key",IV=0x00000000000000000000000000000000
            #EXTINF:2.0,
            segment0.ts
            #EXT-X-ENDLIST
            """.utf8)
        case "/aes/enc.key":
            data = Bundle(for: WebViewScriptsTests.self).url(
                forResource: "key", withExtension: "bin",
                subdirectory: "ReadingFixtures/HLSEncryptedFragments"
            ).flatMap { try? Data(contentsOf: $0) }
        default:
            data = nil
        }
        guard let data,
              let response = HTTPURLResponse(url: url, statusCode: 200,
                                             httpVersion: "HTTP/1.1", headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension WebViewScriptsTests {
    @MainActor
    func testGreasyForkCompatibilitySnapshot() async throws {
        guard let path = ProcessInfo.processInfo.environment["SOULO_GREASY_FORK_AUDIT"] else {
            throw XCTSkip("Requires an explicitly downloaded Greasy Fork snapshot")
        }
        struct Entry: Decodable {
            var id: Int
            var rank: Int
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        XCTAssertEqual(entries.count, 20)
        let dependencies = try JSONDecoder().decode([String: String?].self, from: Data(contentsOf: folder.appendingPathComponent("dependencies.json")))
        let targets: [Int:String] = [
            14178:"https://www.baidu.com/s?wd=soulo", 469522:"https://mooc1.chaoxing.com/mycourse/stu",
            28497:"https://example.com/", 381682:"https://www.youtube.com/watch?v=test",
            30545:"https://v.qq.com/x/cover/sample.html", 372673:"https://example.com/",
            14146:"https://example.com/", 23840:"https://greasyfork.org/en/scripts",
            412245:"https://github.com/example/example", 374794:"https://discord.com/login",
            419081:"https://www.zhihu.com/question/1", 406540:"https://discord.com/channels/@me",
            419215:"https://example.com/", 459997:"https://www.bing.com/search?q=soulo",
            431691:"https://example.com/", 438684:"https://example.com/",
            34613:"https://www.youtube.com/watch?v=test", 24192:"https://www.baidu.com/s?wd=soulo",
            34153:"https://www.pixiv.net/", 459541:"https://www.youtube.com/watch?v=test"
        ]
        let offlineRule = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "GreasyFork-offline-" + UUID().uuidString,
            encodedContentRuleList: #"[{"trigger":{"url-filter":"^https?://","resource-type":["image","style-sheet","script","font","raw","media","popup","ping","svg-document"]},"action":{"type":"block"}}]"#
        )
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("GreasyForkAudit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: storage) }
        let service = BrowserExtensionService(extensionRoot: storage)
        for entry in entries {
            var report: [String: Any] = ["rank": entry.rank, "id": entry.id]
            do {
                let file = folder.appendingPathComponent("\(entry.id).user.js")
                let preview = try service.previewUserScript(from: file)
                report["metadata"] = true
                let requiredSources = try Dictionary(uniqueKeysWithValues: preview.metadata.requiredURLs.map { url in
                    guard let fileName = dependencies[url] ?? nil else { throw CocoaError(.fileNoSuchFile) }
                    return (url, try String(contentsOf: folder.appendingPathComponent(fileName), encoding: .utf8))
                })
                let installed = try service.saveUserScript(id: nil, fallbackName: preview.name, source: preview.source,
                    explicitPatterns: nil, injectionTime: nil, requiredSources: requiredSources)
                let target = try XCTUnwrap(URL(string: try XCTUnwrap(targets[entry.id])))
                report["install"] = true
                report["missingGrants"] = installed.unsupportedGrants
                report["matches"] = !service.scripts(for: target, at: installed.injectionTime).filter { $0.id == installed.id }.isEmpty
                let runtime = UserScriptRuntime.wrappedSource(for: installed)
                let scriptStart = try XCTUnwrap(runtime.range(of: installed.source))
                let instrumented = String(runtime[..<scriptStart.lowerBound])
                    + "window.auditEntered = true;\n" + installed.source
                    + "\n;window.auditCompleted = true;\n" + String(runtime[scriptStart.upperBound...])
                let config = WKWebViewConfiguration()
                config.websiteDataStore = .nonPersistent()
                config.userContentController.add(try XCTUnwrap(offlineRule))
                let bridge = OfflineGreasyForkBridge()
                config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "souloUserScriptAPI")
                config.userContentController.addUserScript(WKUserScript(source: instrumented, injectionTime: .atDocumentStart, forMainFrameOnly: true))
                let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
                web.navigationDelegate = bridge
                let html = """
                <!doctype html><meta name="viewport" content="width=device-width">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data: blob:; script-src 'unsafe-inline' blob:; form-action 'none'; base-uri 'none'">
                <main id="greasy-fork-audit"><h1>Compatibility fixture</h1><p>Sample content for an offline runtime check.</p>
                <video controls></video><div id="app-mount"><div class="audit-toolbar"></div></div></main>
                """
                web.loadHTMLString(html, baseURL: target)
                for _ in 0..<45 {
                    if (try? await web.evaluateJavaScript("document.readyState === 'complete' && !!document.getElementById('greasy-fork-audit')")) as? Bool == true { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                try await Task.sleep(for: .milliseconds(200))
                let flags = try await web.evaluateJavaScript("[!!window.auditEntered, !!window.auditCompleted]") as? [Bool] ?? []
                report["entered"] = flags.first == true
                report["completed"] = flags.last == true
                report["menuCommands"] = bridge.commands.count
                report["errors"] = bridge.errors.map { String($0.prefix(180)) }
                web.stopLoading()
            } catch {
                report["error"] = error.localizedDescription
            }
            let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            print("GREASY_FORK_AUDIT", String(decoding: data, as: UTF8.self))
        }
    }
}

@MainActor
private final class OfflineGreasyForkBridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    private var didStart = false
    private(set) var commands: [String: String] = [:]
    private(set) var menuActions: [String: String] = [:]
    private(set) var errors: [String] = []

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !didStart else { return .cancel }
        didStart = true
        return .allow
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        let body = message.body as? [String: Any] ?? [:]
        switch body["action"] as? String {
        case "getStorageSnapshot": replyHandler([:], nil)
        case "registerMenuCommand":
            if let id = body["id"] as? String, let title = body["title"] as? String {
                commands[id] = title
                menuActions[title] = body["souloAction"] as? String
            }
            replyHandler(true, nil)
        case "unregisterMenuCommand":
            if let id = body["id"] as? String { commands[id] = nil }
            replyHandler(true, nil)
        case "reportError":
            if let error = body["message"] as? String { errors.append(error) }
            replyHandler(true, nil)
        case "setValues", "setValue", "deleteValue", "deleteValues":
            replyHandler(true, nil)
        default:
            replyHandler(nil, "Unavailable in offline compatibility fixture")
        }
    }
}
