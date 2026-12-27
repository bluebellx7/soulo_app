import XCTest
import AVFoundation
import WebKit
import UIKit
import SwiftUI
@testable import Soulo

@MainActor final class WebMediaPlaybackBridgeTests: XCTestCase {
    func testPendingVideoCancellationAndTimeoutDisplay() {
        var cancellations = [Bool]()
        let request = PendingWebVideo(mini: true, landscape: true) { cancellations.append($0) }
        request.show()
        XCTAssertTrue(MediaSession.shared.pendingWebVideo === request)
        let now = request.interval.start
        XCTAssertEqual(request.interval.times(at: now).remaining, 12)
        XCTAssertEqual(request.interval.times(at: now.advanced(by: .seconds(3))).elapsed, 3)
        XCTAssertEqual(request.interval.times(at: now.advanced(by: .seconds(20))).remaining, 0)
        let next = PendingWebVideo(mini: false, landscape: nil) { cancellations.append($0) }
        next.show()
        request.finish()
        XCTAssertTrue(MediaSession.shared.pendingWebVideo === next)
        next.cancel(timedOut: true)
        next.cancel()
        XCTAssertNil(MediaSession.shared.pendingWebVideo)
        XCTAssertEqual(cancellations, [false,true])
    }

    func testYouTubePlaybackRequiresCurrentMuxedStreamOrKeepsPage() async throws {
        let url = try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=testvideo01"))
        let web = try await page("""
        <video id="v" data-soulo-media-id="main"></video>
        <script>
        Object.defineProperty(v,'currentSrc',{value:'https://test.googlevideo.com/videoplayback?range=0-200'});
        window.ytInitialPlayerResponse={videoDetails:{videoId:'previous'},streamingData:{
            hlsManifestUrl:'https://test.googlevideo.com/old.m3u8'
        }};
        </script>
        """, baseURL: url)
        func target() async -> WebMediaResource? {
            await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "main")
        }
        let stale = await target()
        XCTAssertEqual(stale?.delivery, .youtubeSABR)
        XCTAssertEqual(stale?.url, url)
        _ = try await web.evaluateJavaScript("""
        ytInitialPlayerResponse.videoDetails.videoId='testvideo01';
        const data=ytInitialPlayerResponse.streamingData;
        delete data.hlsManifestUrl;
        data.adaptiveFormats=[{url:'https://test.googlevideo.com/only-video'}];
        data.formats=[{url:'https://test.googlevideo.com/combined',mimeType:'video/mp4; codecs="avc1,mp4a"'}];
        void 0
        """)
        let direct = await target()
        XCTAssertEqual(direct?.url.lastPathComponent, "combined")
        XCTAssertEqual(direct?.delivery, .direct)
        _ = try await web.evaluateJavaScript("data.hlsManifestUrl='https://test.googlevideo.com/live.m3u8'")
        let live = await target()
        XCTAssertEqual(live?.delivery, .hls)
        _ = try await web.evaluateJavaScript("delete data.hlsManifestUrl; data.formats=[];void 0")
        let bound = await target()
        XCTAssertEqual(bound?.delivery, .youtubeSABR)
        XCTAssertFalse(YouTubePlayerSource.accepts(try XCTUnwrap(URL(string:"https://youtube.com.example/watch?v=testvideo01"))))
        XCTAssertTrue(YouTubePlayerSource.accepts(try XCTUnwrap(URL(string:"https://www.youtube-nocookie.com/embed/testvideo01"))))
    }

    func testSearchPreviewResolvesOnlyTheSelectedYouTubeResult() async throws {
        let search = try XCTUnwrap(URL(string: "https://m.youtube.com/results?search_query=movies&ra=m"))
        XCTAssertTrue(YouTubePlayerSource.isPreviewPage(search))
        XCTAssertFalse(YouTubePlayerSource.accepts(search))
        XCTAssertFalse(YouTubePlayerSource.supportsPlayback(from: URL(string: "https://m.youtube.com.example/results")!))
        let web = try await page("""
        <ytm-video-with-context-renderer><a href="/watch?v=previous001">Old</a></ytm-video-with-context-renderer>
        <ytm-video-with-context-renderer id="card">
          <div id="video-preview-portal"></div>
          <ytm-media-item><a class="media-item-thumbnail-container" style="position:fixed;left:0;top:0;width:320px;height:180px"
             href="/watch?v=testvideo01&pp=list">Movie</a></ytm-media-item>
        </ytm-video-with-context-renderer>
        <div id="movie_player" class="html5-video-player">
          <video id="v" data-soulo-media-id="tapped" style="position:fixed;inset:0;width:320px;height:180px"></video>
        </div>
        <script>window.ytInitialPlayerResponse={videoDetails:{videoId:'previous001'}};</script>
        """, baseURL: search)
        func target() async -> WebMediaResource? {
            await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "tapped")
        }
        let preview = await target()
        XCTAssertEqual(preview?.url.absoluteString, "https://m.youtube.com/watch?v=testvideo01")
        XCTAssertEqual(preview?.delivery, .youtubeSABR)
        XCTAssertEqual(preview?.title, "Movie")
        _ = try await web.evaluateJavaScript("v.style.display='none';card.firstElementChild.append(document.createElement('ytm-video-preview'));void 0")
        let loading = await target()
        XCTAssertEqual(loading?.url, preview?.url)
        _ = try await web.evaluateJavaScript("document.body.append(card.firstElementChild.cloneNode(true));void 0")
        let ambiguous = await target()
        XCTAssertNil(ambiguous)
        _ = try await web.evaluateJavaScript("card.append(movie_player);card.querySelector('a').href='/watch?v=testvideo02';void 0")
        let next = await target()
        XCTAssertEqual(next?.url.absoluteString, "https://m.youtube.com/watch?v=testvideo02")
        _ = try await web.evaluateJavaScript("card.querySelector('a').href='https://example.com/watch?v=testvideo01';void 0")
        let foreign = await target()
        XCTAssertNil(foreign)
        _ = try await web.evaluateJavaScript("movie_player.getVideoData=()=>({video_id:'testvideo03'});void 0")
        let active = await target()
        XCTAssertEqual(active?.url.absoluteString, "https://m.youtube.com/watch?v=testvideo03")
        _ = try await web.evaluateJavaScript("movie_player.classList.add('ad-showing')")
        let ad = await target()
        XCTAssertNil(ad)
    }

    func testPageStreamKeepsSameVideoAcrossMiniAndFullscreen() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac",
            withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let html = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <div id="movie_player" class="html5-video-player"><video class="html5-main-video" muted playsinline src="/movie.mp4"></video></div>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/watch": Data(html.utf8), "/movie.mp4": try Data(contentsOf: url)])
        defer { server.stop() }
        let page = try await server.start().appendingPathComponent("watch")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let original = WKWebView(frame: window.bounds)
        let session = MediaSession.shared
        session.stop()
        let controller = UIHostingController(rootView: MediaMiniPlayer())
        window.rootViewController = controller
        controller.view.insertSubview(original, at: 0)
        window.makeKeyAndVisible()
        defer { session.stop(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let resource = WebMediaResource(kind: .video, url: page, title: "Fixture", posterURL: nil, delivery: .youtubeSABR)
        let context = WebMediaPlaybackContext(resource: resource, pageURL: page, sourceWebView: original, episodeList: nil)
        context.startsInMiniPlayer = true
        let source = YouTubePlayerSource(url: page, original: original) { XCTFail("Renderer failed") }
        func wait(_ check: () -> Bool) async throws {
            for _ in 0..<120 {
                if check() { return }
                try await Task.sleep(for: .milliseconds(60))
            }
            throw ReadingToolError.invalid
        }
        session.adoptPagePlayer(source, context: context, time: 1, initialRate: 1, landscape: true, fullscreen: false)
        try await wait { source.ready && session.playing && session.duration > 7 && session.elapsed >= 1 }
        XCTAssertTrue(session.showsMiniPlayer)
        session.pause()
        try await wait { !session.playing }
        // Malformed page clocks must not replace the last usable timeline.
        let pausedAt = session.elapsed, length = session.duration
        for (time, duration) in [(Double(Int.max), length), (0, Double.greatestFiniteMagnitude)] {
            session.updatePagePlayer(source, state: ["event": "timeupdate", "time": time,
                                                     "duration": duration, "paused": true])
            XCTAssertEqual(session.elapsed, pausedAt)
            XCTAssertEqual(session.duration, length)
        }
        session.seek(3)
        try await wait { abs(session.elapsed-3)<0.3 }
        XCTAssertTrue(session.setRate(1.5))
        _ = try await source.webView.evaluateJavaScript("window.movie=document.querySelector('video');void 0")
        source.presentFullscreen()
        try await wait { source.fullscreen && !session.showsMiniPlayer && source.webView.window != nil }
        try await Task.sleep(for: .milliseconds(800))
        let same = try await source.webView.evaluateJavaScript("movie===document.querySelector('video') && !movie.muted && !movie.controls && movie.playbackRate===1.5")
        XCTAssertEqual(same as? Bool, true)
        // A page may restore mute after metadata, including on the first playing event.
        _ = try await source.webView.evaluateJavaScript("""
        movie.addEventListener('playing',()=>{movie.muted=true;try{movie.volume=0}catch(_){}},{once:true});void 0
        """)
        let frame = try await source.captureFrame(mirrored: false)
        let size = try await source.webView.evaluateJavaScript("[movie.videoWidth,movie.videoHeight]")
        XCTAssertEqual(size as? [Int], [Int(frame.size.width),Int(frame.size.height)])
        XCTAssertGreaterThan(frame.size.width, 0)
        let mirrored = try await source.captureFrame(mirrored: true)
        XCTAssertEqual(mirrored.size, frame.size)
        session.play()
        try await wait { session.playing && session.elapsed > 3.2 }
        let audible = try await source.webView.evaluateJavaScript("!movie.muted && movie.volume>0")
        XCTAssertEqual(audible as? Bool, true)
        source.dismiss(.exitFullscreen)
        try await wait { session.showsMiniPlayer && !source.fullscreen && source.webView.window != nil }
        XCTAssertTrue(session.pagePlayer === source)
        let before = session.elapsed
        try await wait { session.playing && session.elapsed > before + 0.15 }
        var position: Double?
        source.onFinish = { position = $0 }
        session.stop()
        XCTAssertGreaterThan(position ?? 0, before)
        XCTAssertNil(session.pagePlayer)
        XCTAssertNil(source.webView.superview)
    }

    func testEmbeddedPlayerSuppressesOnlyTheVideoItFullyCovers() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: WebVideoOrientationRuntime.script(),
            injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: WebVideoOrientationRuntime.world))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: configuration)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        web.loadHTMLString("""
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:0}#original,#replacement{position:absolute;top:60px;left:20px;width:350px;height:220px}#replacement{z-index:10;border:0;background:#121212}</style>
        <video id="original"></video>
        <iframe id="replacement" srcdoc="<body style='margin:0'><video style='width:350px;height:220px'></video>"></iframe>
        """, baseURL: URL(string: "https://tool-visibility.test"))
        let inspect = """
        (() => {
          const frame=document.getElementById('replacement');
          const shown=doc=>[...doc.querySelectorAll('[data-soulo-video-rotate]')].filter(
            group=>doc.defaultView.getComputedStyle(group).display!=='none').length;
          return [shown(document),shown(frame.contentDocument)];
        })()
        """
        func waitForTools(_ expected: [Int]) async throws -> [Int]? {
            var counts: [Int]?
            for _ in 0..<70 {
                counts = try? await web.evaluateJavaScript(inspect) as? [Int]
                if counts == expected { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            return counts
        }
        let covered = try await waitForTools([0, 1])
        XCTAssertEqual(covered, [0, 1])
        _ = try await web.evaluateJavaScript("document.getElementById('replacement').style.width='165px';null")
        let partlyCovered = try await waitForTools([1, 1])
        XCTAssertEqual(partlyCovered, [1, 1])
    }

    func testEpisodeInspectionFindsTheCurrentOpaqueHLSControllerSource() async throws {
        let web = WKWebView()
        let stream = "https://media.example/hls/getM3u8?time=123&url=selected.m3u8"
        web.loadHTMLString("""
        <meta name="referrer" content="no-referrer"><video id="v"></video>
        <script>v.src=URL.createObjectURL(new Blob([]));window.Artplayer={instances:[{hls:{media:v,url:'\(stream)'}}]};
        window.__souloObservedHLSManifests={'\(stream)':'#EXTM3U\\n#EXT-X-ENDLIST'};window.qaReady=true;</script>
        """, baseURL: URL(string: "https://player.example/frame"))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("window.qaReady")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let snapshot = try await WebResourceInspectionService.inspect(webView: web)
        XCTAssertEqual(snapshot.configuredVideos.map(\.url.absoluteString), [stream])
        XCTAssertEqual(snapshot.configuredVideos.first?.delivery, .hls)
        let context = await VideoPlaybackRequestContext.load(url: URL(string: stream)!, pageURL: snapshot.pageURL, webView: web)
        XCTAssertTrue(context.omitsReferrer); XCTAssertNotNil(context.manifests[URL(string: stream)!])
    }

    func testMediaReferrerPolicyFollowsTheSelectedFrameAndRedirectContext() async throws {
        let web = WKWebView()
        let stream = URL(string: "https://video.example/stream.m3u8?token=fresh")!
        let page = URL(string: "https://player.example/frame")!
        WebMediaManifestCache.rememberPolicy("no-referrer", urls: [stream], webView: web)
        let context = await VideoPlaybackRequestContext.load(url: stream, pageURL: page, webView: web)
        XCTAssertTrue(context.omitsReferrer)
        XCTAssertNil(context.resourceRequest(for: stream, referrer: page).value(forHTTPHeaderField: "Referer"))
        XCTAssertNil(context.resourceRequest(for: URL(string: "https://redirect.example/part.ts")!, referrer: stream).value(forHTTPHeaderField: "Referer"))
        let destination = WKWebView()
        WebMediaManifestCache.copy(from: web, to: destination)
        let copied = await VideoPlaybackRequestContext.load(url: stream, pageURL: page, webView: destination)
        XCTAssertTrue(copied.omitsReferrer)
        let ordinary = await VideoPlaybackRequestContext.load(url: URL(string: "https://video.example/other.m3u8")!, pageURL: page, webView: web)
        XCTAssertEqual(ordinary.resourceRequest(for: ordinary.url, referrer: page).value(forHTTPHeaderField: "Referer"), "https://player.example/")
    }

    func testAuxiliaryPlayUsesVideoBoxStyleFollowsScrollAndYieldsToNormalTools() async throws {
        let web = try await page("""
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <style>body{margin:0;height:2200px}#player{margin:120px 20px 0;width:300px;height:180px;background:#222}</style>
        <span id='v' hidden></span><div id='player'></div>
        """)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController(); window.rootViewController?.view.addSubview(web); window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        _ = try await web.evaluateCompatibleJavaScript(WebVideoOrientationRuntime.script(), in: nil, contentWorld: WebVideoOrientationRuntime.world)
        let placed = try await web.evaluateCompatibleJavaScript("window.__souloVideoOrientation.setFallbackTarget('__soulo_configured','Play')", in: nil, contentWorld: WebVideoOrientationRuntime.world)
        XCTAssertEqual(placed as? Bool, true)
        try await Task.sleep(for: .milliseconds(250))
        let measured = try await web.evaluateJavaScript("""
        (()=>{const box=document.getElementById('player').getBoundingClientRect(),control=document.querySelector('[data-soulo-video-fallback]'),r=control.getBoundingClientRect(),s=getComputedStyle(control);
        return {top:r.top,right:r.right,boxTop:box.top,boxRight:box.right,width:r.width,height:r.height,radius:s.borderRadius,background:s.backgroundColor};})()
        """) as? [String: Any]
        let geometry = try XCTUnwrap(measured)
        XCTAssertEqual(try XCTUnwrap(geometry["width"] as? Double), 40, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(geometry["height"] as? Double), 40, accuracy: 1)
        XCTAssertGreaterThan(try XCTUnwrap(geometry["top"] as? Double), try XCTUnwrap(geometry["boxTop"] as? Double))
        XCTAssertLessThan(try XCTUnwrap(geometry["right"] as? Double), try XCTUnwrap(geometry["boxRight"] as? Double))
        _ = try await web.evaluateJavaScript("scrollTo(0,80);null")
        try await Task.sleep(for: .milliseconds(200))
        let moved = try await web.evaluateJavaScript("document.querySelector('[data-soulo-video-fallback]').getBoundingClientRect().top") as? Double
        XCTAssertEqual(try XCTUnwrap(moved), try XCTUnwrap(geometry["top"] as? Double) - 80, accuracy: 2)
        _ = try await web.evaluateJavaScript("scrollTo(0,600);null")
        try await Task.sleep(for: .milliseconds(200))
        let hiddenDisplay = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('[data-soulo-video-fallback]')).display") as? String
        XCTAssertEqual(hiddenDisplay, "none")
        _ = try await web.evaluateJavaScript("scrollTo(0,0);document.getElementById('player').innerHTML='<video style=\"width:300px;height:180px\"></video>';null")
        try await Task.sleep(for: .milliseconds(450))
        let fallbackCount = try await web.evaluateJavaScript("document.querySelectorAll('[data-soulo-video-fallback]').length") as? Int
        XCTAssertEqual(fallbackCount, 0)
        let style = try await web.evaluateJavaScript("(()=>{const s=getComputedStyle(document.querySelector('[data-soulo-video-rotate]'));return {radius:s.borderRadius,background:s.backgroundColor}})()") as? [String: String]
        XCTAssertEqual(style?["radius"], geometry["radius"] as? String)
        XCTAssertEqual(style?["background"], geometry["background"] as? String)
        let refused = try await web.evaluateCompatibleJavaScript("window.__souloVideoOrientation.setFallbackTarget('__soulo_configured','Play')", in: nil, contentWorld: WebVideoOrientationRuntime.world)
        XCTAssertEqual(refused as? Bool, false, "Normal tools and auxiliary Play must remain mutually exclusive")
    }

    func testHoldSpeedToastRejectsInvalidRatesAndStaleReleaseAndResetsForNavigation() async throws {
        let model = WebViewModel()
        model.updateVideoHoldSpeed(.nan, token: "invalid")
        model.updateVideoHoldSpeed(100, token: "invalid")
        XCTAssertNil(model.videoHoldSpeed)
        model.updateVideoHoldSpeed(2, token: "first")
        model.updateVideoHoldSpeed(1.75, token: "second")
        model.endVideoHoldSpeed(token: "first", restoredRate: 1)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(model.videoHoldSpeed, 1.75, "A delayed release cannot dismiss a newer hold")
        model.endVideoHoldSpeed(token: "second", restoredRate: 1.25)
        XCTAssertEqual(model.videoHoldSpeed, 1.25, "The release receipt shows the actual restored rate")
        try await Task.sleep(for: .milliseconds(1600))
        XCTAssertNil(model.videoHoldSpeed)
        model.updateVideoHoldSpeed(2, token: "third")
        model.beginPageNavigation()
        XCTAssertNil(model.videoHoldSpeed)
        model.updateVideoHoldSpeed(2, token: "fourth")
        model.releaseWebViewRuntime()
        XCTAssertNil(model.videoHoldSpeed)
    }
    func testBottomVideoClearanceFollowsPlayerLayoutAndResetsAfterDismissal() async throws {
        let web = try await page("""
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <div id="player"><video id="v" controls style="width:300px;height:160px"></video></div>
        """)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let model = WebViewModel()
        model.webView = web
        let coordinator = WebViewRepresentable.Coordinator(viewModel: model)
        let controller = web.configuration.userContentController
        controller.add(coordinator, contentWorld: WebVideoOrientationRuntime.world, name: WebVideoOrientationRuntime.handler)
        defer {
            controller.removeScriptMessageHandler(forName: WebVideoOrientationRuntime.handler, contentWorld: WebVideoOrientationRuntime.world)
            model.releaseWebViewRuntime()
        }
        _ = try await web.evaluateCompatibleJavaScript(WebVideoOrientationRuntime.script(), in: nil, contentWorld: WebVideoOrientationRuntime.world)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(model.hasBottomVideoControls, "An ordinary inline video must not resize the page")

        func update(_ script: String, expected: Bool) async throws {
            _ = try await web.evaluateJavaScript(script + "; null")
            for _ in 0..<60 {
                if model.hasBottomVideoControls == expected { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertEqual(model.hasBottomVideoControls, expected)
        }
        try await update("document.getElementById('player').style.cssText='position:fixed;inset:0'; document.getElementById('v').style.cssText='width:100%;height:100%'", expected: true)
        // Native avoidance shortens the viewport; detection must remain stable.
        web.frame.size.height = 536
        _ = try await web.evaluateJavaScript("dispatchEvent(new Event('resize')); null")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(model.hasBottomVideoControls)
        try await update("document.getElementById('player').style.opacity='0'", expected: false)
        try await update("document.getElementById('player').style.opacity='1'", expected: true)
        try await update("document.getElementById('player').remove()", expected: false)

        // Players inside open shadow roots use the same geometry detection.
        try await update("const host=document.createElement('div'); host.id='shadow-player'; host.attachShadow({mode:'open'}).innerHTML='<video controls style=\"position:fixed;inset:0;width:100%;height:100%\"></video>'; document.body.append(host)", expected: true)
        try await update("document.getElementById('shadow-player').remove()", expected: false)
        model.hasBottomVideoControls = true
        model.beginPageNavigation()
        XCTAssertFalse(model.hasBottomVideoControls, "Detection must not leak into the next page")
    }

    func testVideoRotationControlsFollowDynamicVideosAndRejectSyntheticClicks() async throws {
        let web = try await page("<video id='v' style='width:300px;height:160px'></video>")
        let messages = RotationMessages()
        web.configuration.userContentController.add(messages, contentWorld: WebVideoOrientationRuntime.world,
            name: WebVideoOrientationRuntime.handler)
        defer { web.configuration.userContentController.removeScriptMessageHandler(forName: WebVideoOrientationRuntime.handler,
            contentWorld: WebVideoOrientationRuntime.world) }
        _ = try await web.evaluateCompatibleJavaScript(WebVideoOrientationRuntime.script(), in: nil, contentWorld: WebVideoOrientationRuntime.world)
        let isolated = try await web.evaluateJavaScript("typeof window.__souloVideoOrientation")
        XCTAssertEqual(isolated as? String, "undefined")
        _ = try await web.evaluateJavaScript("document.getElementById('v').dispatchEvent(new Event('webkitbeginfullscreen')); document.querySelectorAll('[data-soulo-video-rotate] button').forEach(button => button.click()); document.body.insertAdjacentHTML('beforeend','<video id=second style=\"width:300px;height:160px\"></video>'); null")
        try await Task.sleep(for: .milliseconds(250))
        let count = try await web.evaluateJavaScript("document.querySelectorAll('[data-soulo-video-rotate]').length")
        XCTAssertEqual(count as? Int, 2)
        XCTAssertEqual(messages.count, 0, "A page cannot synthesize a trusted rotation request")
        XCTAssertEqual(messages.actions.filter { $0 == "sourceReady" }.count, 2, "Resource discovery is distinct from a privileged rotation request")
        _ = try await web.evaluateJavaScript("document.getElementById('v').remove(); null")
        try await Task.sleep(for: .milliseconds(250))
        let remaining = try await web.evaluateJavaScript("document.querySelectorAll('[data-soulo-video-rotate]').length")
        XCTAssertEqual(remaining as? Int, 1)
    }

    func testNativeFullscreenRecoversBeforeAnInlineControlIsVisible() async throws {
        let web = try await page("<video id='v' style='display:none'></video>")
        let messages = RotationMessages()
        web.configuration.userContentController.add(messages, contentWorld: WebVideoOrientationRuntime.world, name: WebVideoOrientationRuntime.handler)
        defer { web.configuration.userContentController.removeScriptMessageHandler(forName: WebVideoOrientationRuntime.handler,
            contentWorld: WebVideoOrientationRuntime.world) }
        _ = try await web.evaluateCompatibleJavaScript("Object.defineProperty(document.getElementById('v'),'webkitDisplayingFullscreen',{get:()=>true});" + WebVideoOrientationRuntime.script(),
                                            in: nil, contentWorld: WebVideoOrientationRuntime.world)
        for _ in 0..<40 where messages.count == 0 { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(messages.count, 1, "An already-fullscreen media document must recover its native toolbar")
        XCTAssertEqual(messages.actions.filter { $0 == "nativeFullscreen" }.count, 1)
        let rawToken = try await web.evaluateJavaScript("document.getElementById('v').getAttribute('data-soulo-media-id')")
        let token = try XCTUnwrap(rawToken as? String)
        XCTAssertFalse(token.isEmpty)
        let applied = try await web.callAsyncJavaScript("return await window.__souloVideoOrientation.setRate(token, 2);",
            arguments: ["token": token], in: nil, contentWorld: WebVideoOrientationRuntime.world)
        XCTAssertEqual(applied as? Bool, true, "Native video tools must work without a visible inline toolbar")
    }

    func testLiveVideoToolsPrepareBeforeFirstTap() async throws {
        guard let raw = ProcessInfo.processInfo.environment["SOULO_LIVE_PRELOAD_URL"],
              let url = URL(string: raw), WebVideoOpening.allows(url) else { throw XCTSkip("Opt-in website check") }
        let defaults = UserDefaults.standard
        let keys = [VideoPlaybackPreferences.showsToolsKey, VideoPlaybackPreferences.preloadKey, "is_incognito"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        for key in keys { defaults.set(key != "is_incognito", forKey: key) }
        let model = WebViewModel()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model).frame(width: 390, height: 800))
        window.makeKeyAndVisible()
        defer {
            WebVideoPreloader.discard(on: model.webView)
            model.releaseWebViewRuntime()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        model.loadURL(url)
        let world = WebVideoOrientationRuntime.world
        var shown: ContinuousClock.Instant?
        let script = """
            (() => {
                const v = document.querySelector('video[data-soulo-media-id]');
                const icon = document.querySelector('[data-video-fullscreen] svg');
                if (!icon || !v) return null;
                const token = v.getAttribute('data-soulo-media-id');
                return {token, green:getComputedStyle(icon).color==='rgb(48, 209, 88)'};
            })()
            """
        var observedFrame: WKFrameInfo?
        var reentered = false
        for _ in 0..<320 {
            try await Task.sleep(for: .milliseconds(120))
            guard let web = model.webView else { continue }
            var selectedToken: String?
            // The video tools live in the same content world as their owning frame.
            let frames: [WKFrameInfo?] = shown == nil ? [nil] + model.mediaFrameInfos.reversed().prefix(8).map(Optional.init)
                                                      : [observedFrame]
            for frame in frames {
                guard let state = try? await web.evaluateCompatibleJavaScript(script, in: frame, contentWorld: world)
                        as? [String: Any], let token = state["token"] as? String else { continue }
                shown = shown ?? .now
                observedFrame = frame
                if state["green"] as? Bool == true { selectedToken = token }
                break
            }
            if model.configuredVideo != nil && shown == nil { shown = .now }
            guard let firstSeen = shown, selectedToken != nil || model.configuredVideoPreloaded else { continue }
            let tap = ContinuousClock.now
            WebVideoPreloader.shared.cancel(on: web, keepReady: true)
            var selected = model.configuredVideo
            if let token = selectedToken {
                selected = await WebResourceInspectionService.playbackTarget(webView: web, frame: observedFrame, token: token)
            }
            let resource = try XCTUnwrap(selected)
            let asset = await WebResourceMediaService.asset(for: resource, webView: web, cacheForPlayback: true)
            if resource.delivery == .hls {
                XCTAssertTrue(HLSPlaybackBridge.usesLocalBridge(asset))
            } else {
                XCTAssertNotNil(ProgressiveVideoPlaybackBridge.transfer(for: asset))
            }
            var resume = 0.0
            if let token = selectedToken, let state = try await web.callAsyncJavaScript(
                "return window.__souloVideoOrientation?.exitForPlayer(token);", arguments: ["token": token],
                in: observedFrame, contentWorld: world) as? [String: Any] {
                resume = state["time"] as? Double ?? 0
            }
            if let token = selectedToken, let frame = observedFrame {
                WebVideoPreloader.shared.willPresent(in: web, frame: frame, token: token)
            }
            let prepared = ContinuousClock.now
            let playable = try await asset.load(.isPlayable)
            XCTAssertTrue(playable)
            let duration = try await asset.load(.duration)
            XCTAssertTrue(duration.seconds > 0)
            let playableAt = ContinuousClock.now
            // Use the playback layer itself, keeping the local range server's
            // asset lease alive through first-frame presentation.
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            let layer = AVPlayerLayer(player: player)
            layer.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
            window.rootViewController?.view.layer.addSublayer(layer)
            defer {
                player.pause()
                layer.removeFromSuperlayer()
                player.replaceCurrentItem(with: nil)
                withExtendedLifetime(asset) {}
            }
            if resume.isFinite && resume > 0 {
                let target = CMTime(seconds: resume, preferredTimescale: 600)
                let moved = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                XCTAssertTrue(moved)
            }
            player.playImmediately(atRate: 1)
            for _ in 0..<500 {
                if layer.isReadyForDisplay || item.status == .failed { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(layer.isReadyForDisplay, "AVPlayer did not present the first frame")
            print("PRELOAD_QA repeat=\(reentered) resume=\(resume) green=\(firstSeen.duration(to: tap)) handoff=\(tap.duration(to: prepared)) playable=\(tap.duration(to: playableAt)) frame=\(tap.duration(to: .now))")
            if !reentered, observedFrame != nil, selectedToken != nil, resource.delivery == .hls {
                player.pause()
                player.replaceCurrentItem(with: nil)
                WebVideoPreloader.shared.didDismiss(in: web)
                shown = .now
                reentered = true
                continue
            }
            return
        }
        XCTAssertNotNil(shown, "No player tools")
        XCTFail("Preload did not finish while the page remained idle")
    }

    func testFullscreenIconOnlyTurnsGreenForMatchingPreloadedVideo() async throws {
        let web = try await page("<video id='v' style='width:300px;height:160px'></video>")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let world = WebVideoOrientationRuntime.world
        _ = try await web.evaluateCompatibleJavaScript(WebVideoOrientationRuntime.script(), in: nil, contentWorld: world)
        for _ in 0..<80 {
            if try await web.evaluateCompatibleJavaScript("document.querySelector('[data-soulo-video-rotate]')?.style.display==='flex'",
                                                          in: nil, contentWorld: world) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let result = try await web.evaluateCompatibleJavaScript("""
          (() => {
            const video=document.getElementById('v'), src='https://media.test/ep1.image?sig=1';
            video.preload='none';
            Object.defineProperty(video,'currentSrc',{value:'',configurable:true});
            const token=video.getAttribute('data-soulo-media-id'), api=window.__souloVideoOrientation;
            const icon=document.querySelector('[data-video-fullscreen] svg');
            const normal=getComputedStyle(icon).color;
            const pending=api.preloadTarget(token,false);
            video.src=src;
            const early=api.preloadTarget(token,false);
            const wrong=api.setPreloaded(token,src+'?old','1',true);
            const marked=api.setPreloaded(token,src,'2',true);
            const stale=api.setPreloaded(token,src,'1',false);
            const green=getComputedStyle(icon).color;
            const toggle=document.querySelector('[data-video-toggle-play]');
            const compact=getComputedStyle(toggle).color;
            const mini=getComputedStyle(document.querySelector('[data-video-mini] svg')).color;
            video.dispatchEvent(new Event('loadstart'));
            const kept=api.canContinuePreload('2');
            api.setPreloaded(token,src,'3',true,[0,1,9]);
            const boundary=getComputedStyle(icon).color===normal;
            api.extendPreload('2',9);
            const ignored=getComputedStyle(icon).color===normal;
            api.extendPreload('3',9);
            const extended=getComputedStyle(icon).color===green;
            video.src='https://media.test/ep2.image?sig=2';
            video.dispatchEvent(new Event('emptied'));
            const old=api.setPreloaded(token,src,'3',true);
            const cleared=getComputedStyle(icon).color===normal;
            const next=api.preloadTarget(token,false);
            return [!pending,early?.src===src,video.paused,!wrong,marked,!stale,green==='rgb(48, 209, 88)',
                    mini===normal,kept,cleared,!old,next?.src===video.src,compact===green,getComputedStyle(toggle).color===normal,
                    boundary,ignored,extended];
          })()
          """, in: nil, contentWorld: world) as? [Bool]
        XCTAssertEqual(result, Array(repeating: true, count: 17))
    }

    func testVideoToolsStayCompactAcrossPageViewports() async throws {
        for viewport in ["<meta name='viewport' content='width=device-width,initial-scale=1'>", "",
                         "<meta name='viewport' content='width=1280'>",
                         "<meta name='viewport' content='width=device-width,initial-scale=2'>"] {
            let web = try await page("""
            \(viewport)<style>body{margin:0}button{width:9px!important;height:9px!important}svg{width:4px!important;height:4px!important}</style>
            <video id='v' style='width:100%;height:300px'></video>
            <ul class='episode-list'><li><a href='/watch/1'>EP1</a></li><li><a href='/watch/2'>EP2</a></li></ul>
            """)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene:scene)
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(web)
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
            _ = try await web.evaluateCompatibleJavaScript(WebEpisodeRuntime.script,in:nil,contentWorld:WebEpisodeRuntime.world)
            _ = try await web.evaluateCompatibleJavaScript(WebVideoOrientationRuntime.script(),in:nil,contentWorld:WebVideoOrientationRuntime.world)
            try await Task.sleep(for:.milliseconds(300))
            let dimensions = try await web.evaluateCompatibleJavaScript("""
            (()=>{const button=document.querySelector('[data-video-toggle]'),r=button.getBoundingClientRect(),s=visualViewport.scale;
              const icon=button.querySelector('svg').getBoundingClientRect();
              const radius=parseFloat(getComputedStyle(button.closest('[data-soulo-video-rotate]')).borderTopLeftRadius);
              return {width:r.width*s,height:r.height*s,icon:icon.width*s,radius}})()
            """,in:nil,contentWorld:WebVideoOrientationRuntime.world) as? [String:Double]
            XCTAssertEqual(try XCTUnwrap(dimensions?["width"]),40,accuracy:0.8,viewport)
            XCTAssertEqual(try XCTUnwrap(dimensions?["height"]),40,accuracy:0.8,viewport)
            XCTAssertEqual(try XCTUnwrap(dimensions?["icon"]),20,accuracy:0.8,viewport)
            XCTAssertEqual(try XCTUnwrap(dimensions?["radius"]),20,accuracy:0.8,viewport)
            _ = try await web.evaluateJavaScript("document.getElementById('v').hidden=true;null")
            try await Task.sleep(for:.milliseconds(400))
            let dockWidth = try await web.evaluateCompatibleJavaScript("document.getElementById('soulo-episode-dock').getBoundingClientRect().width*visualViewport.scale",
                in:nil,contentWorld:WebEpisodeRuntime.world) as? Double
            XCTAssertEqual(try XCTUnwrap(dockWidth),48,accuracy:0.8,viewport)
            web.frame.size = CGSize(width:760,height:390)
            try await Task.sleep(for:.milliseconds(350))
            let resizedDockWidth = try await web.evaluateCompatibleJavaScript("document.getElementById('soulo-episode-dock').getBoundingClientRect().width*visualViewport.scale",
                in:nil,contentWorld:WebEpisodeRuntime.world) as? Double
            XCTAssertEqual(try XCTUnwrap(resizedDockWidth),48,accuracy:0.8,"Wide viewport: "+viewport)
        }
    }

    func testEmbeddedVideoToolbarReceivesParentScaleAndZoomUpdates() async throws {
        let model = WebViewModel()
        let coordinator = WebViewRepresentable.Coordinator(viewModel:model)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = config.userContentController
        controller.add(coordinator,contentWorld:WebVideoOrientationRuntime.world,name:WebVideoOrientationRuntime.handler)
        controller.addUserScript(WKUserScript(source:WebVideoOrientationRuntime.script(),injectionTime:.atDocumentEnd,
            forMainFrameOnly:false,in:WebVideoOrientationRuntime.world))
        let web = WKWebView(frame:CGRect(x:0,y:0,width:390,height:600),configuration:config)
        model.webView = web
        web.scrollView.delegate = coordinator
        web.navigationDelegate = coordinator
        coordinator.observe(webView:web,viewModel:model)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.makeKeyAndVisible()
        defer {
            controller.removeScriptMessageHandler(forName:WebVideoOrientationRuntime.handler,contentWorld:WebVideoOrientationRuntime.world)
            model.releaseWebViewRuntime();window.isHidden=true;window.rootViewController=nil;previous?.makeKeyAndVisible()
        }
        web.loadHTMLString("""
        <body style='margin:0'><iframe style='width:min(100%,350px);height:420px;border:0'
          srcdoc="<body style='margin:0'><video style='width:100%;height:250px'></video>"></iframe></body>
        """, baseURL: URL(string: "https://embedded-zoom-fixture.test/"))
        for _ in 0..<120 where model.mediaFrameInfos.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        let frame = try XCTUnwrap(model.mediaFrameInfos.first)
        let childGeometry = """
        (() => {
          const scale = window.__souloOverlayControls.metrics().scale;
          const toggle = document.querySelector('[data-video-toggle]');
          return {scale, width:(toggle?.getBoundingClientRect().width ?? 0)*scale};
        })()
        """
        for (factor, zoom) in [(1.0, 1.0), (1.5, 1.0), (1.0, 1.5), (1.0, 0.5)] {
            model.setPageZoom(zoom)
            if factor != 1 { web.scrollView.setZoomScale(web.scrollView.zoomScale * factor, animated: false) }
            coordinator.scrollViewDidZoom(web.scrollView)
            var parentScale = 0.0, childScale = 0.0, width = 0.0
            // The scale message and the child frame's animation frame can land on different ticks.
            for _ in 0..<60 {
                let parentValue = try await web.evaluateJavaScript("visualViewport.scale")
                parentScale = try XCTUnwrap(parentValue as? Double) * zoom
                let values = try await web.evaluateCompatibleJavaScript(childGeometry, in: frame,
                    contentWorld: WebVideoOrientationRuntime.world) as? [String: Double]
                childScale = try XCTUnwrap(values?["scale"])
                width = try XCTUnwrap(values?["width"])
                if abs(childScale - parentScale) <= 0.01, abs(width - 40) <= 0.8 { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            let step = "Pinch factor \(factor), page zoom \(zoom)"
            XCTAssertEqual(childScale, parentScale, accuracy: 0.01, step)
            XCTAssertEqual(width, 40, accuracy: 0.8, step)
        }
    }

    func testVideoToolsCanHideWithoutReloadingThePageOrPausingItsVideo() async throws {
        let web = try await page("<video id='v' style='width:300px;height:160px'></video><p>Stable document</p>")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web); window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let model = WebViewModel(); model.webView = web
        let coordinator = WebViewRepresentable.Coordinator(viewModel: model)
        _ = try await web.evaluateCompatibleJavaScript(WebVideoOrientationRuntime.script(), in: nil, contentWorld: WebVideoOrientationRuntime.world)
        _ = try await web.evaluateJavaScript("window.pageIdentity='unchanged';window.pauses=0;document.getElementById('v').addEventListener('pause',()=>window.pauses++);null")
        try await Task.sleep(for: .milliseconds(200))
        coordinator.synchronizeVideoTools(enabled: false, on: web)
        try await Task.sleep(for: .milliseconds(100))
        let hidden = try await web.evaluateJavaScript("(() => { const button=document.querySelector('[data-soulo-video-rotate]'); return !button || getComputedStyle(button).display === 'none'; })()")
        XCTAssertEqual(hidden as? Bool, true)
        coordinator.synchronizeVideoTools(enabled: true, on: web)
        try await Task.sleep(for: .milliseconds(100))
        let visible = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('[data-soulo-video-rotate]')).display !== 'none' && window.pageIdentity === 'unchanged' && window.pauses === 0")
        XCTAssertEqual(visible as? Bool, true)
    }

    func testAppPageZoomPreservesCompactVideoToolsAndEpisodeDock() async throws {
        let web = try await page("""
        <meta name='viewport' content='width=device-width,initial-scale=1'><video id='v' style='width:100%;height:300px'></video>
        <ul class='episode-list'><li><a href='/watch/1'>EP1</a></li><li><a href='/watch/2'>EP2</a></li></ul>
        """)
        let model = WebViewModel()
        model.webView = web
        let coordinator = WebViewRepresentable.Coordinator(viewModel:model)
        web.navigationDelegate = coordinator
        web.scrollView.delegate = coordinator
        coordinator.observe(webView:web,viewModel:model)
        let controller = web.configuration.userContentController
        controller.add(coordinator,contentWorld:WebVideoOrientationRuntime.world,name:WebVideoOrientationRuntime.handler)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.makeKeyAndVisible()
        defer {
            controller.removeScriptMessageHandler(forName:WebVideoOrientationRuntime.handler,contentWorld:WebVideoOrientationRuntime.world)
            model.releaseWebViewRuntime()
            window.isHidden=true;window.rootViewController=nil;previous?.makeKeyAndVisible()
        }
        _ = try await web.evaluateCompatibleJavaScript(WebEpisodeRuntime.script,in:nil,contentWorld:WebEpisodeRuntime.world)
        _ = try await web.evaluateCompatibleJavaScript(WebVideoOrientationRuntime.script(),in:nil,contentWorld:WebVideoOrientationRuntime.world)
        for zoom in [1.0,1.5,2.0,0.5] {
            _ = try await web.evaluateJavaScript("document.getElementById('v').hidden=false;null")
            model.setPageZoom(zoom)
            try await Task.sleep(for:.milliseconds(400))
            let videoWidth = try await web.evaluateCompatibleJavaScript("document.querySelector('[data-video-toggle]').getBoundingClientRect().width*visualViewport.scale",
                in:nil,contentWorld:WebVideoOrientationRuntime.world) as? Double
            XCTAssertEqual(try XCTUnwrap(videoWidth)*zoom,40,accuracy:0.8,"Video, page zoom \(zoom)")
            _ = try await web.evaluateJavaScript("document.getElementById('v').hidden=true;null")
            try await Task.sleep(for:.milliseconds(400))
            let dockWidth = try await web.evaluateCompatibleJavaScript("document.getElementById('soulo-episode-dock').getBoundingClientRect().width*visualViewport.scale",
                in:nil,contentWorld:WebEpisodeRuntime.world) as? Double
            XCTAssertEqual(try XCTUnwrap(dockWidth)*zoom,48,accuracy:0.8,"Episodes, page zoom \(zoom)")
        }
    }

    private final class RotationMessages: NSObject, WKScriptMessageHandler {
        var actions: [String] = []
        var count: Int { actions.filter { !["ready", "viewport", "sourceReady"].contains($0) }.count }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if let action = (message.body as? [String: Any])?["action"] as? String { actions.append(action) }
        }
    }

    func testToolbarHidesWhenPlayerAncestorsBecomeTransparent() async throws {
        let web = try await page("<div id='player'><video id='v' style='width:300px;height:180px'></video></div>")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        _ = try await web.evaluateCompatibleJavaScript(WebVideoOrientationRuntime.script(), in: nil, contentWorld: WebVideoOrientationRuntime.world)
        for (opacity, expected) in [("1", "flex"), ("0", "none"), ("1", "flex")] {
            _ = try await web.evaluateJavaScript("document.getElementById('player').style.opacity='\(opacity)';null")
            try await Task.sleep(for: .milliseconds(300))
            let display = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('[data-soulo-video-rotate]')).display")
            XCTAssertEqual(display as? String, expected)
        }
    }

    private func page(_ html: String = "<video id='v' src='data:video/mp4;base64,'></video>", baseURL: URL? = URL(string: "https://media.test/")) async throws -> WKWebView {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        web.loadHTMLString("<html><body>\(html)</body></html>", baseURL: baseURL)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("document.readyState === 'complete' && !!document.getElementById('v')")) as? Bool == true { return web }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw ReadingToolError.invalid
    }
    private func nativeRate(_ web: WKWebView) async throws -> Double {
        let value = try await web.evaluateJavaScript("Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype,'playbackRate').get.call(document.getElementById('v'))")
        return try XCTUnwrap(value as? Double)
    }

    func testIsolatedSetterBypassesPageWrapperThatPretendsToSetRate() async throws {
        let web = try await page()
        _ = try await web.evaluateJavaScript("Object.defineProperty(document.getElementById('v'), 'playbackRate', {get(){return 8},set(value){}});true")
        let rates = try await WebMediaPlaybackBridge.setRate(2, on: web)
        XCTAssertEqual(rates, [2])
        let actual = try await nativeRate(web)
        XCTAssertEqual(actual, 2)
        let state = await WebMediaPlaybackBridge.inspect(web)
        XCTAssertEqual(state.rate, 2)
    }

    func testStartupResetIsRepairedAndReplacementInheritsSelectedRate() async throws {
        let web = try await page()
        _ = try await web.evaluateJavaScript("setTimeout(() => document.getElementById('v').playbackRate=1, 80)")
        _ = try await WebMediaPlaybackBridge.setRate(2, on: web)
        let repaired = try await nativeRate(web)
        XCTAssertEqual(repaired, 2)
        _ = try await web.evaluateJavaScript("const next=document.createElement('video');next.id='v';next.src='data:video/mp4;base64,';document.getElementById('v').replaceWith(next)")
        try await Task.sleep(for: .milliseconds(250))
        let replacement = try await nativeRate(web)
        XCTAssertEqual(replacement, 2)
        _ = try await web.evaluateJavaScript("const v=document.getElementById('v');v.playbackRate=1;v.dispatchEvent(new Event('loadedmetadata'));v.dispatchEvent(new Event('play'))")
        try await Task.sleep(for: .milliseconds(100))
        let restarted = try await nativeRate(web)
        XCTAssertEqual(restarted, 2)
    }

    func testPersistentSiteResetIsBoundedAndDoesNotReportSuccess() async throws {
        let web = try await page()
        _ = try await web.evaluateJavaScript("window.changes=0;const v=document.getElementById('v');v.addEventListener('ratechange',()=>{window.changes++;if(v.playbackRate!==1)v.playbackRate=1;v.dispatchEvent(new Event('play'))})")
        do { _ = try await WebMediaPlaybackBridge.setRate(2, on: web); XCTFail("Must not claim a rejected rate succeeded") }
        catch ReadingToolError.unsupported { }
        try await Task.sleep(for: .milliseconds(300))
        let changeValue = try await web.evaluateJavaScript("window.changes")
        let changes = try XCTUnwrap(changeValue as? Int)
        XCTAssertLessThan(changes, 20)
        try await Task.sleep(for: .milliseconds(200))
        let laterValue = try await web.evaluateJavaScript("window.changes")
        let later = try XCTUnwrap(laterValue as? Int)
        XCTAssertEqual(changes, later)
    }

    func testOneTimesReleasesRestorationAndNativeControlsWorkAfterStartup() async throws {
        let web = try await page()
        _ = try await WebMediaPlaybackBridge.setRate(2, on: web)
        try await Task.sleep(for: .milliseconds(2100))
        _ = try await web.evaluateJavaScript("document.getElementById('v').playbackRate=1.5")
        try await Task.sleep(for: .milliseconds(100))
        let nativeChoice = try await nativeRate(web)
        XCTAssertEqual(nativeChoice, 1.5)
        _ = try await WebMediaPlaybackBridge.setRate(1, on: web)
        _ = try await web.evaluateJavaScript("const v=document.getElementById('v');v.playbackRate=1.5;v.dispatchEvent(new Event('play'))")
        try await Task.sleep(for: .milliseconds(100))
        let released = try await nativeRate(web)
        XCTAssertEqual(released, 1.5)
    }

    func testVisiblePlayerDeterminesDisplayedRateInsteadOfHiddenPreload() async throws {
        let web = try await page("<video id='hidden' src='data:video/mp4;base64,' style='display:none'></video><video id='v' src='data:video/mp4;base64,' style='width:300px;height:200px'></video>")
        _ = try await web.evaluateJavaScript("document.getElementById('v').playbackRate=2")
        let state = await WebMediaPlaybackBridge.inspect(web)
        XCTAssertEqual(state.count, 2)
        XCTAssertEqual(state.rate, 2)
    }

    func testNavigationDoesNotCarryRateIntoAnotherDocument() async throws {
        let web = try await page()
        _ = try await WebMediaPlaybackBridge.setRate(2, on: web)
        web.loadHTMLString("<html><body><video id='next' src='data:video/mp4;base64,'></video></body></html>", baseURL: URL(string: "https://other.test/"))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('next')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let state = await WebMediaPlaybackBridge.inspect(web)
        XCTAssertEqual(state.rate, 1)
        XCTAssertEqual(state.count, 1)
    }

    func testRealVideoTimelineAdvancesFasterAtTwoTimes() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac",
            withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: fixture, to: root.appendingPathComponent("video.mp4"))
        let html = root.appendingPathComponent("index.html")
        try "<html><body><video id='v' muted playsinline src='video.mp4'></video></body></html>".write(to: html, atomically: true, encoding: .utf8)
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: config)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController(); host.view.addSubview(web)
        window.rootViewController = host; window.makeKeyAndVisible()
        defer {
            web.pauseAllMediaPlayback(completionHandler: nil)
            web.stopLoading()
            web.removeFromSuperview()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        web.loadFileURL(html, allowingReadAccessTo: root)
        for _ in 0..<200 {
            if (try? await web.evaluateJavaScript("document.getElementById('v')?.readyState >= 2")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        _ = try await web.callAsyncJavaScript("await document.getElementById('v').play(); return true", arguments: [:], in: nil, contentWorld: .defaultClient)
        // play() resolves before WebKit's media clock necessarily starts. Wait
        // for observable playback, especially after the full suite has created
        // many WebKit processes; a stopped clock must still fail explicitly.
        var started = false
        for _ in 0..<100 {
            if (try await web.evaluateJavaScript("document.getElementById('v').currentTime > 0.05")) as? Bool == true {
                started = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(started, "The real video must start before measuring playback speed")
        guard started else { return }
        var deltas: [Double] = []
        for rate in [1.0, 2.0] {
            _ = try await WebMediaPlaybackBridge.setRate(rate, on: web)
            // Let WebKit finish switching the media pipeline before measuring steady-state speed.
            try await Task.sleep(for: .seconds(1))
            let before = try await web.evaluateJavaScript("JSON.stringify({time:v.currentTime,rate:v.playbackRate,ready:v.readyState,paused:v.paused,ended:v.ended})")
            print("WEB_MEDIA_BEFORE \(rate): \(String(describing: before))")
            let start = try await web.evaluateJavaScript("document.getElementById('v').currentTime") as! Double
            try await Task.sleep(for: .milliseconds(1000))
            let end = try await web.evaluateJavaScript("document.getElementById('v').currentTime") as! Double
            deltas.append(end - start)
            let after = try await web.evaluateJavaScript("JSON.stringify({time:v.currentTime,rate:v.playbackRate,ready:v.readyState,paused:v.paused,ended:v.ended})")
            print("WEB_MEDIA_AFTER \(rate): \(String(describing: after))")
        }
        XCTAssertGreaterThan(deltas[0], 0.3)
        XCTAssertGreaterThan(deltas[1], deltas[0] * 1.5)
        print("WEB_MEDIA_TIMELINE 1x=\(deltas[0]), 2x=\(deltas[1]) over 1 second")
    }

    func testFullscreenPausesBrowserFramesAndDoesNotLeakSuspension() async throws {
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4",
                                                          subdirectory: "ReadingFixtures"))
        let video = "<video id='v' muted playsinline loop src='/video.mp4'></video>"
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/preview.html": Data((video + "<iframe id='sub' src='/frame.html'></iframe>").utf8),
            "/frame.html": Data(video.utf8), "/video.mp4": try Data(contentsOf: movie)])
        let url = try await server.start().appendingPathComponent("preview.html")
        defer { server.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene), root = UIViewController()
        window.rootViewController = root; window.makeKeyAndVisible()
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let tab = WebMediaSession()
        tab.install(on: config.userContentController)
        let web = WKWebView(frame: root.view.bounds, configuration: config)
        root.view.addSubview(web)
        tab.webView = web
        let owner = UUID(), replacement = UUID()
        defer {
            if let player = SharedVideoFullscreenHost.current(in: window) { player.dismiss(owner: player.owner) }
            tab.detach(); web.pauseAllMediaPlayback(completionHandler: {}); web.removeFromSuperview()
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
        }
        func wait(_ condition: String) async throws {
            for _ in 0..<100 {
                if (try? await web.evaluateJavaScript(condition)) as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTFail("Did not reach browser playback state: " + condition)
            throw URLError(.timedOut)
        }
        web.load(URLRequest(url: url))
        try await wait("window.sub?.contentWindow?.v?.readyState >= 1 && v.readyState >= 1")
        _ = try await web.evaluateJavaScript("window.players=[v,sub.contentWindow.v];players.forEach(m=>m.play().catch(()=>{}));true")
        try await wait("players.every(m=>m.currentTime > 0.1 && !m.paused)")
        // Simulate the DOM fullscreen event in the isolated media world.
        // The main document must continue decoding while the iframe stops.
        _ = try await web.callAsyncJavaScript("""
            Object.defineProperty(document, 'fullscreenElement', {configurable:true, value:document.querySelector('video')});
            document.dispatchEvent(new Event('fullscreenchange'));
            """, arguments: [:], in: nil, contentWorld: WebMediaSession.world)
        try await wait("!v.paused && players[1].paused")
        _ = try await web.evaluateJavaScript("players[1].play().catch(()=>{});true")
        try await Task.sleep(for: .milliseconds(200))
        try await wait("!v.paused && players[1].paused")
        _ = try await web.callAsyncJavaScript("""
            delete document.fullscreenElement;
            document.dispatchEvent(new Event('fullscreenchange'));
            """, arguments: [:], in: nil, contentWorld: WebMediaSession.world)
        _ = try await web.evaluateJavaScript("players[1].play().catch(()=>{});true")
        try await wait("players.every(m=>!m.paused)")
        let host = try XCTUnwrap(SharedVideoFullscreenHost.present(owner: owner, in: window, content: AnyView(Color.black),
            identifier: "media.fullscreen.player", landscape: false, onClose: { _ in }))
        try await wait("players.every(m=>m.paused)")
        let next = try XCTUnwrap(SharedVideoFullscreenHost.present(owner: replacement, in: window, content: AnyView(Color.black),
            identifier: "media.mkv.fullscreen.player", landscape: false, onClose: { _ in }))
        XCTAssertTrue(host === next)
        host.release(owner: owner)
        _ = try await web.evaluateJavaScript("window.prior=players.map(m=>m.currentTime);players.forEach(m=>m.play().catch(()=>{}));true")
        try await Task.sleep(for: .milliseconds(500))
        let held = try await web.evaluateJavaScript("players.every((m,i)=>Math.abs(m.currentTime-prior[i])<0.08)")
        XCTAssertEqual(held as? Bool, true)
        tab.setActive(false)
        next.dismiss(owner: replacement)
        for _ in 0..<100 where next.screen != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(next.screen)
        let inactive = await withCheckedContinuation { reply in
            web.requestMediaPlaybackState { reply.resume(returning: $0) }
        }
        XCTAssertEqual(inactive, .suspended)
        tab.setActive(true)
        try await Task.sleep(for: .milliseconds(300))
        let paused = try await web.evaluateJavaScript("players.every(m=>m.paused)")
        XCTAssertEqual(paused as? Bool, true)
        _ = try await web.evaluateJavaScript("v.play().catch(()=>{});true")
        try await wait("!v.paused && v.currentTime>prior[0]+0.1 && players[1].paused")
    }

    func testStalledMediaCheckpointDoesNotHoldSuspendedTabOrReplaceLastPosition() async throws {
        let session = WebMediaSession()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        session.install(on: config.userContentController)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: config)
        session.webView = web
        web.loadHTMLString("<body>checkpoint</body>", baseURL: nil)
        for _ in 0..<120 where web.isLoading { try await Task.sleep(for: .milliseconds(25)) }
        _ = try await web.callAsyncJavaScript("""
            window.__souloMediaCheckpoint = () => new Promise(done => {
                window.releaseCapture = () => done([{src:'test.mp4', time:99}]);
                setTimeout(window.releaseCapture, 3000);
            });
            window.webkit.messageHandlers.souloMediaSession.postMessage({
                url:'fixture', items:[{src:'test.mp4', time:12}]
            });
            return true;
            """, arguments: [:], in: nil, contentWorld: WebMediaSession.world)
        for _ in 0..<60 where session.checkpoints["fixture"] == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(session.checkpoints["fixture"]?.first?["time"] as? Int, 12)
        let start = ContinuousClock.now
        await session.capture()
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        _ = try await web.callAsyncJavaScript("window.releaseCapture(); return true;",
            arguments: [:], in: nil, contentWorld: WebMediaSession.world)
        XCTAssertEqual(session.checkpoints["fixture"]?.first?["time"] as? Int, 12)
    }

    func testVideoPausesInBackgroundAndRestoresCheckpointAfterRuntimeEviction() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: fixture, to: root.appendingPathComponent("video.mp4"))
        let html = root.appendingPathComponent("index.html")
        try "<html><body><video id='v' muted playsinline src='video.mp4'></video></body></html>".write(to: html, atomically: true, encoding: .utf8)
        let session = WebMediaSession()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController(); window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func make() async throws -> WKWebView {
            let config = WKWebViewConfiguration(); config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            session.install(on: config.userContentController)
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: config)
            session.webView = web; host.view.addSubview(web)
            web.loadFileURL(html, allowingReadAccessTo: root)
            for _ in 0..<200 {
                if (try? await web.evaluateJavaScript("document.getElementById('v')?.readyState >= 1")) as? Bool == true { return web }
                try await Task.sleep(for: .milliseconds(25))
            }
            let state = try? await web.evaluateJavaScript("JSON.stringify({url:location.href,ready:document.readyState,video:!!document.getElementById('v'),media:document.getElementById('v')?.readyState,error:document.getElementById('v')?.error?.message,source:document.getElementById('v')?.currentSrc})")
            XCTFail("Media fixture failed to load: \(String(describing: state)); checkpoints \(session.checkpoints)")
            throw ReadingToolError.invalid
        }
        func number(_ script: String, in web: WKWebView) async throws -> Double {
            let result = try await web.evaluateJavaScript(script)
            return try XCTUnwrap(result as? Double)
        }
        let web = try await make()
        _ = try await web.callAsyncJavaScript("v.currentTime=4;v.playbackRate=1.5;await v.play();return true", arguments: [:], in: nil, contentWorld: .defaultClient)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(session.protectsPageFromClosure)
        await session.capture()
        session.setActive(false)
        try await Task.sleep(for: .milliseconds(200))
        let paused = try await number("v.currentTime", in: web)
        try await Task.sleep(for: .milliseconds(600))
        let stillPaused = try await number("v.currentTime", in: web)
        XCTAssertEqual(paused, stillPaused, accuracy: 0.15)
        session.setActive(true)
        try await Task.sleep(for: .milliseconds(700))
        let resumed = try await number("v.currentTime", in: web)
        XCTAssertGreaterThan(resumed, paused + 0.3)
        await session.capture()
        session.setActive(false)
        await session.capture()
        web.pauseAllMediaPlayback(completionHandler: nil); web.removeFromSuperview(); web.stopLoading(); session.detach()
        session.setActive(true)
        let restored = try await make()
        defer { restored.pauseAllMediaPlayback(completionHandler: nil); restored.removeFromSuperview() }
        try await Task.sleep(for: .milliseconds(400))
        let time = try await number("v.currentTime", in: restored)
        let rate = try await number("v.playbackRate", in: restored)
        XCTAssertGreaterThanOrEqual(time, resumed - 0.15, "Eviction must restore the same video position")
        XCTAssertEqual(rate, 1.5)
        let before = time
        try await Task.sleep(for: .milliseconds(600))
        let after = try await number("v.currentTime", in: restored)
        XCTAssertGreaterThan(after, before + 0.3, "Previously playing media resumes after restoring")
        _ = try await restored.evaluateJavaScript("v.pause()")
        await session.capture(); session.setActive(false); await session.capture()
        restored.removeFromSuperview(); restored.stopLoading(); session.detach(); session.setActive(true)
        let pausedRestore = try await make()
        defer { pausedRestore.pauseAllMediaPlayback(completionHandler: nil); pausedRestore.removeFromSuperview() }
        try await Task.sleep(for: .milliseconds(400))
        let staysPaused = try await pausedRestore.evaluateJavaScript("v.paused")
        XCTAssertEqual(staysPaused as? Bool, true, "A user-paused video must not autoplay when restored")

        // A checkpoint belongs to runtime restoration, not future explicit loads.
        session.reset()
        pausedRestore.loadFileURL(html, allowingReadAccessTo: root)
        for _ in 0..<200 {
            if (try? await pausedRestore.evaluateJavaScript("v.readyState >= 1 && v.currentTime < 0.1")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let freshTime = try await number("v.currentTime", in: pausedRestore)
        let freshRate = try await number("v.playbackRate", in: pausedRestore)
        XCTAssertLessThan(freshTime, 0.1, "A fresh load must not replay an embedded old checkpoint")
        XCTAssertEqual(freshRate, 1)

    }

}

#if DEBUG
extension WebMediaPlaybackBridgeTests {
    func testLiveMovieDirectoryCompatibilityAudit() async throws {
        guard let raw = ProcessInfo.processInfo.environment["SOULO_SITE_AUDIT_JSON"],
              let data = raw.data(using: .utf8), let sites = try JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
            throw XCTSkip("Opt-in public movie directory compatibility audit")
        }
        let defaults = UserDefaults.standard, oldPrivate = defaults.object(forKey: "is_incognito")
        defaults.set(true, forKey: "is_incognito")
        let session = MediaSession.shared
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene), host = UIViewController()
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { session.stop(); defaults.set(oldPrivate, forKey: "is_incognito"); window.isHidden = true; previous?.makeKeyAndVisible() }
        var rows: [[String: Any]] = []
        for site in sites {
            guard let address = site["url"], let url = URL(string: address) else { continue }
            let model = WebViewModel()
            let desktop = ProcessInfo.processInfo.environment["SOULO_SITE_AUDIT_DESKTOP"] != "0"
            model.setDesktopModeEnabled(desktop)
            let representation = WebViewRepresentable(viewModel: model)
            let (web, coordinator) = representation.makeCompatibilityAuditWebView()
            defer { withExtendedLifetime(coordinator) {} }
            host.view.addSubview(web); web.frame = host.view.bounds
            model.loadURL(url)
            var row: [String: Any] = ["id": site["id"] ?? "", "name": site["name"] ?? "", "category": site["category"] ?? "", "entry": address]
            var snapshot = WebResourceSnapshot.empty
            var selectedResource: WebMediaResource?
            var visited = Set<String>()
            let isVideoCategory = ["streaming", "series", "anime", "documentary"].contains(site["category"] ?? "")
            for depth in 0..<(isVideoCategory ? 3 : 1) {
                for tick in 0..<24 {
                    try await Task.sleep(for: .milliseconds(250))
                    let minimumTicks = Int(ProcessInfo.processInfo.environment["SOULO_SITE_AUDIT_MIN_WAIT_TICKS"] ?? "7") ?? 7
                    if tick >= minimumTicks, !web.isLoading { break }
                }
                if let value = try? await WebResourceInspectionService.inspect(webView: web, frames: model.mediaFrameInfos) { snapshot = value }
                let resources = snapshot.videos + snapshot.configuredVideos
                selectedResource = resources.first { ["http", "https"].contains($0.url.scheme ?? "") }
                row["profile"] = "iPad " + (desktop ? "desktop" : "mobile") + ", private website data, normal app blockers and bridges"
                row["loadError"] = model.errorMessage ?? ""
                var controlsAvailable = false
                for frame: WKFrameInfo? in [nil] + model.mediaFrameInfos.map({ Optional($0) }) {
                    let count = (try? await web.evaluateCompatibleJavaScript("document.querySelectorAll('[data-soulo-video-rotate]').length", in: frame, contentWorld: .page)) as? Int ?? 0
                    if count > 0 { controlsAvailable = true; break }
                }
                row["videoControlsAvailable"] = controlsAvailable
                row["title"] = snapshot.pageTitle
                row["page"] = web.url?.absoluteString ?? address
                row["videoResources"] = resources.count
                row["fallbackPlayAvailable"] = model.configuredVideo != nil
                row["viewport"] = ["webWidth":web.bounds.width,"webHeight":web.bounds.height,"hostWidth":host.view.bounds.width,"hostHeight":host.view.bounds.height,"windowWidth":window.bounds.width,"windowHeight":window.bounds.height]
                if ProcessInfo.processInfo.environment["SOULO_SITE_AUDIT_DIAGNOSTICS"] == "1" {
                    var diagnostics: [[String: Any]] = []
                    let script = """
                    (()=>({url:location.href,state:document.readyState,videoCount:document.querySelectorAll('video').length,
                    videos:Array.from(document.querySelectorAll('video'),v=>({src:v.currentSrc,token:v.getAttribute('data-soulo-media-id'),rect:{w:v.getBoundingClientRect().width,h:v.getBoundingClientRect().height}})),
                    configs:Object.fromEntries(['player_aaaa','player_bbbb','player_data','player_config','__PLAYER_CONFIG__','videoInfo'].map(k=>[k,JSON.stringify(window[k])||''])),
                    observed:Array.from(window.__souloObservedResourceURLs||[]).filter(x=>/\\.(m3u8|mp4)/i.test(x)),
                    responses:window.__souloObservedMediaResponses||[],
                    timing:performance.getEntriesByType('resource').map(x=>x.name).filter(x=>/\\.(m3u8|mp4)/i.test(x)),
                    frames:Array.from(document.querySelectorAll('iframe'),f=>f.src)}))()
                    """
                    for frame: WKFrameInfo? in [nil] + model.mediaFrameInfos.prefix(8).map({ Optional($0) }) {
                        if let value = try? await web.evaluateCompatibleJavaScript(script, in: frame, contentWorld: .page) as? [String: Any] {
                            var item = value
                            if let target = await WebResourceInspectionService.fallbackVideoTarget(webView: web, frame: frame) {
                                item["resolvedFallbackToken"] = target.token
                            }
                            diagnostics.append(item)
                        }
                    }
                    row["mediaDiagnostics"] = diagnostics
                    row["resourceSources"] = snapshot.videos.map { ["url":$0.url.absoluteString,"page":$0.sourcePageURL?.absoluteString ?? ""] }
                    row["configuredResources"] = snapshot.configuredVideos.count
                }
                row["sampleSources"] = model.episodeList?.sources.prefix(3).map { source in
                    ["title": source.title, "firstEpisode": source.episodes.first?.url.absoluteString ?? ""]
                } ?? []
                row["episodeSources"] = model.episodeList?.sources.count ?? 0
                row["episodes"] = model.episodeList?.sources.reduce(0, { $0 + $1.episodes.count }) ?? 0
                let text = ((try? await web.evaluateJavaScript("document.body?.innerText.slice(0,2000) || ''")) as? String) ?? ""
                if text.localizedCaseInsensitiveContains("verify you are human") || text.contains("Just a moment") || text.localizedCaseInsensitiveContains("access denied") {
                    row["restriction"] = "verification-or-access-denied"; break
                }
                if selectedResource != nil || !isVideoCategory { break }
                if let episode = model.episodeList?.currentSource?.episodes.first(where: { ["http", "https"].contains($0.url.scheme ?? "") && $0.url != web.url && !visited.contains($0.url.absoluteString) }) {
                    visited.insert(episode.url.absoluteString)
                    let ext = episode.url.pathExtension.lowercased()
                    if ["mp4", "m3u8", "mov", "m4v", "webm", "mkv", "mpd"].contains(ext) {
                        selectedResource = WebMediaResource(kind: .video, url: episode.url, title: episode.title, posterURL: nil,
                            delivery: ext == "m3u8" ? .hls : (ext == "mpd" ? .dash : .direct), sourcePageURL: web.url)
                        row["mediaSelectedFromEpisodes"] = true
                        break
                    }
                    model.loadURL(episode.url); continue
                }
                if depth == 0, let target = site["representative"], let next = URL(string: target), !target.contains("/cdn-cgi/") {
                    visited.insert(target); model.loadURL(next); continue
                }
                let candidates = (try? await web.evaluateJavaScript("Array.from(document.querySelectorAll('a[href]'),a=>a.href).filter(x=>/^https?:/.test(x))")) as? [String] ?? []
                let ranked = candidates.filter { URL(string: $0)?.host == web.url?.host && !visited.contains($0) && !$0.contains("/cdn-cgi/") }
                let next = ranked.first { $0.range(of: "/(vod/)?(play|vodplay|watch|player)[/-]", options: .regularExpression) != nil }
                    ?? ranked.first { $0.range(of: "/(movie|voddetail|detail|video|bangumi|view|vod|v|content|mov|anime|ju|tv|yingpian)[/-]", options: .regularExpression) != nil }
                guard let next, let target = URL(string: next) else { break }
                visited.insert(next); model.loadURL(target)
            }
            if let resource = selectedResource, isVideoCategory {
                let page = web.url
                for frame in model.mediaFrameInfos {
                    _ = try? await web.evaluateCompatibleJavaScript("document.querySelectorAll('video,audio').forEach(v=>v.pause());null", in: frame, contentWorld: .page)
                }
                let asset = await WebResourceMediaService.asset(for: resource, webView: web, preferDownloadedCopy: false)
                let attachment = UUID(), surface = session.pictureInPicture.attach(id: attachment, primary: true)
                if let surface { host.view.addSubview(surface); surface.frame = host.view.bounds }
                session.playerSurfaces += 1
                session.open(url: resource.url, pageURL: page, asset: asset, webView: web, persistPosition: false)
                let playbackTicks = Int(ProcessInfo.processInfo.environment["SOULO_SITE_AUDIT_PLAY_TICKS"] ?? "24") ?? 24
                var native = false
                for _ in 0..<playbackTicks {
                    try await Task.sleep(for: .milliseconds(250))
                    if session.hasVideo && session.pictureInPicture.surface?.playerLayer.isReadyForDisplay == true { native = true; break }
                    if session.error != nil { break }
                }
                row["nativeFirstFrame"] = native
                row["nativeError"] = session.error ?? session.startupWarning ?? ""
                session.stop(); session.pictureInPicture.detach(id: attachment); session.playerSurfaces -= 1
                surface?.removeFromSuperview()
                let playback = MatroskaPlayback()
                playback.attach(host.view)
                let context = await VideoPlaybackRequestContext.load(url: resource.url, pageURL: resource.sourcePageURL ?? page, webView: web)
                playback.open(resource.url, persistPosition: false, requestContext: context)
                var soulo = false
                for _ in 0..<playbackTicks {
                    try await Task.sleep(for: .milliseconds(250))
                    if (playback.player?.decodedFrameCount ?? 0) > 0 { soulo = true; break }
                    if playback.error != nil { break }
                }
                row["souloFirstFrame"] = soulo; row["souloError"] = playback.error ?? playback.startupWarning ?? ""
                playback.stop(); session.stop()
                var safe = URLComponents(url: resource.url, resolvingAgainstBaseURL: false); safe?.query = nil; safe?.fragment = nil
                row["media"] = safe?.string ?? resource.url.host ?? ""
                row["delivery"] = resource.delivery.rawValue
            } else {
                row["status"] = isVideoCategory ? "no-direct-media-on-inspected-pages" : "directory-download-or-utility-entry"
            }
            rows.append(row)
            let json = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
            print("SOULO_SITE_AUDIT_ROWS:" + String(decoding: json, as: UTF8.self))
            let note = XCTAttachment(string: String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
            note.name = "movie-audit-" + (site["id"] ?? "site"); note.lifetime = .keepAlways; add(note)
            model.releaseWebViewRuntime(); web.stopLoading(); web.removeFromSuperview()
        }
        XCTAssertEqual(rows.count, sites.count)
    }
}
#endif

extension WebMediaPlaybackBridgeTests {
    func testConfiguredVideoCanStartBeforeDOMVideoWithoutAcceptingArbitraryURLs() async throws {
        let source = "https://media.example/movie.m3u8?quality=hd"
        let encoded = Data(source.utf8).base64EncodedString()
        let web = try await page("<div id='v'></div><script>var player_aaaa={encrypt:2,url:'\(encoded)'};</script>")
        let resolved = await WebResourceInspectionService.currentVideoResource(webView: web, frame: nil, token: "__soulo_configured")
        let resource = try XCTUnwrap(resolved)
        XCTAssertEqual(resource.url.absoluteString, source)
        XCTAssertEqual(resource.delivery, .hls)
        let arbitraryToken = await WebResourceInspectionService.currentVideoResource(webView: web, frame: nil, token: "missing-video")
        XCTAssertNil(arbitraryToken)
        _ = try await web.evaluateJavaScript("player_aaaa={url:'https://account.example/login'};null")
        let notMedia = await WebResourceInspectionService.currentVideoResource(webView: web, frame: nil, token: "__soulo_configured")
        XCTAssertNil(notMedia)
    }
    func testEmptyMediaSourceNeverBecomesTheHTMLDocument() async throws {
        let web = try await page("<video id='v' src=''><source src=''></video><audio src=''><source src=''></audio>")
        let snapshot = try await WebResourceInspectionService.inspect(webView: web)
        XCTAssertTrue(snapshot.videos.isEmpty)
        XCTAssertTrue(snapshot.audio.isEmpty)
    }
}

extension WebMediaPlaybackBridgeTests {
    func testShadowRootVideoInspectionAndTakeoverKeepTheSelectedSource() async throws {
        let web = try await page("<div id='v'></div><video preload='none' src='https://ads.example/other.mp4'></video>")
        _ = try await web.evaluateJavaScript("document.getElementById('v').attachShadow({mode:'open'}).innerHTML=\"<video preload='none' data-soulo-media-id='shadow-main'><source src='https://media.example/main.m3u8'></video>\";null")
        let resource = await WebResourceInspectionService.currentVideoResource(webView: web, frame: nil, token: "shadow-main")
        XCTAssertEqual(resource?.url.absoluteString, "https://media.example/main.m3u8")
        let snapshot = try await WebResourceInspectionService.inspect(webView: web)
        XCTAssertTrue(snapshot.videos.contains { $0.url.absoluteString == "https://media.example/main.m3u8" })
    }
}


extension WebMediaPlaybackBridgeTests {
    func testFallbackRejectsRenderedPlayersAndOffscreenVideosBeforeControlsReportAvailability() async throws {
        let web = try await page("<video id='v' data-soulo-media-id='inline-main' preload='none' style='width:300px;height:160px' src='https://media.example/main.mp4'></video><script>var player_aaaa={url:'https://media.example/configured.m3u8'};</script>")
        let initial = await WebResourceInspectionService.inspectVideoFallback(webView: web, frame: nil)
        XCTAssertTrue(initial.hasInlineVideo)
        XCTAssertNil(initial.target, "A normal inline player must not also create a page-corner play button")
        _ = try await web.evaluateJavaScript("v.style.marginTop='2000px';null")
        let offscreen = await WebResourceInspectionService.inspectVideoFallback(webView: web, frame: nil)
        XCTAssertTrue(offscreen.hasInlineVideo)
        XCTAssertNil(offscreen.target, "Scrolling a player offscreen must not promote its URL into a floating entry")
        _ = try await web.evaluateJavaScript("v.style.display='none';null")
        let hidden = await WebResourceInspectionService.inspectVideoFallback(webView: web, frame: nil)
        XCTAssertFalse(hidden.hasInlineVideo)
        XCTAssertEqual(hidden.target?.token, "__soulo_configured", "A loading or hidden configured player retains its deliberate fallback")
    }

    func testHiddenVideoFallbackRetainsElementIdentityAndRejectsAmbiguousOrProtectedMedia() async throws {
        let web = try await page("<video id='v' style='display:none' data-soulo-media-id='hidden-main' preload='none' src='https://media.example/main.m3u8'></video>")
        let target = await WebResourceInspectionService.fallbackVideoTarget(webView: web, frame: nil)
        XCTAssertEqual(target?.resource.url.absoluteString, "https://media.example/main.m3u8")
        XCTAssertEqual(target?.token, "hidden-main", "Handoff must preserve the actual element's position and state")
        _ = try await web.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend',\"<video data-soulo-media-id='other' src='https://ads.example/other.mp4'></video>\");null")
        let ambiguous = await WebResourceInspectionService.fallbackVideoTarget(webView: web, frame: nil)
        XCTAssertNil(ambiguous)
        _ = try await web.evaluateJavaScript("document.querySelector('[data-soulo-media-id=other]').remove();Object.defineProperty(document.getElementById('v'),'mediaKeys',{value:{}});null")
        let protected = await WebResourceInspectionService.fallbackVideoTarget(webView: web, frame: nil)
        XCTAssertNil(protected)
    }
}


extension WebMediaPlaybackBridgeTests {
    func testBlobVideoCanResolveObservedManifestAfterResourceTimingWasCleared() async throws {
        let web = try await page("<video id='v' data-soulo-media-id='blob-main' preload='none' src='blob:https://www.example.com/current'></video>")
        _ = try await web.evaluateJavaScript("performance.clearResourceTimings();window.__souloObservedResourceURLs=['https://media.example/main.m3u8?auth_key=keep-signature'];window.__souloObservedMediaResponses=[];null")
        let selected = await WebResourceInspectionService.currentVideoResource(webView: web, frame: nil, token: "blob-main")
        XCTAssertEqual(selected?.url.absoluteString, "https://media.example/main.m3u8?auth_key=keep-signature")
        let visibleFallback = await WebResourceInspectionService.fallbackVideoTarget(webView: web, frame: nil)
        XCTAssertNil(visibleFallback)
        _ = try await web.evaluateJavaScript("document.getElementById('v').style.display='none';null")
        let fallback = await WebResourceInspectionService.fallbackVideoTarget(webView: web, frame: nil)
        XCTAssertEqual(fallback?.token, "blob-main")
        XCTAssertEqual(fallback?.resource.url, selected?.url)
    }
    func testOwnedExtensionMediaSourceResolvesBlobWithoutGuessingNetworkURLs() async throws {
        let web = try await page("<video id='v' data-soulo-media-id='owned-source' src='blob:https://www.example.com/current'></video>")
        _ = try await web.evaluateJavaScript("""
            window.__souloNativeMediaSource = video => video.id === 'v'
                ? {url:'https://media.example/current',mime:'application/vnd.apple.mpegurl',referrer:'https://www.example.com/watch/1'} : null;
            window.__souloObservedResourceURLs=['https://ad.example/unrelated.mp4']; null;
            """)
        let selected = await WebResourceInspectionService.currentVideoResource(webView: web, frame: nil, token: "owned-source")
        XCTAssertEqual(selected?.url.absoluteString, "https://media.example/current")
        XCTAssertEqual(selected?.delivery, .hls)
        XCTAssertEqual(selected?.sourcePageURL?.absoluteString, "https://www.example.com/watch/1")
    }

}

extension WebMediaPlaybackBridgeTests {
    func testFormInputProtectsTabFromRemoteClose() async throws {
        let session = WebMediaSession()
        let config = WKWebViewConfiguration()
        session.install(on: config.userContentController)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 420), configuration: config)
        session.webView = view
        defer { session.detach(); view.stopLoading() }
        view.loadHTMLString("<textarea id='draft'></textarea>", baseURL: URL(string: "https://forms.example/"))
        for _ in 0..<100 {
            if (try? await view.evaluateJavaScript("!!document.querySelector('textarea')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        _ = try await view.evaluateJavaScript("draft.dispatchEvent(new Event('input', {bubbles: true}))")
        XCTAssertFalse(session.protectsPageFromClosure)
        let edited = try await view.evaluateJavaScript("draft.focus();document.execCommand('insertText', false, 'draft')")
        XCTAssertEqual(edited as? Bool, true)
        for _ in 0..<40 where !session.protectsPageFromClosure { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(session.protectsPageFromClosure)
        session.reset()
        XCTAssertFalse(session.protectsPageFromClosure)
    }
}

extension WebMediaPlaybackBridgeTests {
    func testReopeningFullscreenUsesRenewedSignatureOfTheSelectedStream() async throws {
        let web = try await page("""
            <video id="v" data-soulo-media-id="movie" preload="none" src="blob:https://media.test/one"></video>
            <script>
            window.original = 'https://cdn.test/main.m3u8?episode=7&token=one';
            window.renewed = original.replace('one','two');
            window.player_aaaa = {url:original};
            window.__souloObservedMediaResponses = [{url:original,mime:'application/vnd.apple.mpegurl'}];
            </script>
            """)
        func target() async -> String? {
            await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "movie")?.url.absoluteString
        }
        let first = await target()
        XCTAssertEqual(first, "https://cdn.test/main.m3u8?episode=7&token=one")
        _ = try await web.evaluateJavaScript("""
            __souloObservedMediaResponses.push(...[renewed,renewed.replace('7','8'),renewed.replace('cdn','ads'),
                renewed.replace('main','ad')].map(url=>({url,mime:'application/vnd.apple.mpegurl'})));
            true
            """)
        let reopened = await target()
        XCTAssertEqual(reopened, "https://cdn.test/main.m3u8?episode=7&token=two")
        _ = try await web.evaluateJavaScript("""
            window.hls={media:v,url:renewed,currentLevel:0,levels:[{details:{url:original}}]};
            __souloObservedMediaResponses.length=0; true
            """)
        let controller = await target()
        XCTAssertEqual(controller, "https://cdn.test/main.m3u8?episode=7&token=two")
        _ = try await web.evaluateJavaScript("""
            hls.url=original; hls.levels[0].details.url=renewed;
            __souloObservedMediaResponses.push({url:original},{url:renewed}); true
            """)
        let redirected = await target()
        XCTAssertEqual(redirected, controller)
        _ = try await web.evaluateJavaScript("""
            Object.defineProperty(v,'currentSrc',{value:'https://cdn.test/switched.mp4'});
            window.__souloNativeMediaSource=()=>({url:original});true
            """)
        let switched = await target()
        XCTAssertEqual(switched, "https://cdn.test/switched.mp4")
    }

    func testReopeningFullscreenRevalidatesAnUnchangedPlaylistWithRenewedSegments() async throws {
        let old = "#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXTINF:5,\nold.ts\n#EXT-X-ENDLIST\n"
        let fresh = old.replacingOccurrences(of: "old.ts", with: "new.ts")
        let segmentURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "segment0", withExtension: "ts",
            subdirectory: "ReadingFixtures/HLSFragments"))
        let bytes = try Data(contentsOf: segmentURL)
        let fixture = try DownloadPlaybackHTTPFixture(files: ["/list.m3u8": Data(fresh.utf8), "/new.ts": bytes],
            errorResponse: { $0.path == "/old.ts" || $0.path == "/expired.m3u8" ? 403 : nil })
        defer { fixture.stop() }
        let base = try await fixture.start()
        let url = try XCTUnwrap(URL(string: "/list.m3u8?token=abc", relativeTo: base)?.absoluteURL)
        let web = WKWebView()
        let resource = WebMediaResource(kind: .video, url: url, title: "Movie", posterURL: nil, delivery: .hls, sourcePageURL: base)
        WebMediaManifestCache.remember([url.absoluteString:old], webView: web)
        let first = await HLSPlaybackBridge.assetIfNeeded(resource: resource, webView: web, cacheForPlayback: true)
        XCTAssertNotNil(first)
        XCTAssertTrue(fixture.receivedRequests.isEmpty)
        WebMediaManifestCache.remember([url.absoluteString:old], webView: web)
        let second = await HLSPlaybackBridge.assetIfNeeded(resource: resource, webView: web, cacheForPlayback: true)
        XCTAssertNotNil(second)
        XCTAssertEqual(fixture.receivedRequests.map(\.target), ["/list.m3u8?token=abc"])
        func readSegment(_ asset: AVURLAsset?) async throws -> Data {
            let playlist = try XCTUnwrap(asset).url
            let (data, _) = try await URLSession.shared.data(from: playlist)
            let name = try XCTUnwrap(String(decoding: data, as: UTF8.self).split(separator: "\n").first { !$0.hasPrefix("#") })
            return try await URLSession.shared.data(from: playlist.deletingLastPathComponent().appendingPathComponent(String(name))).0
        }
        let refreshedBytes = try await readSegment(second)
        XCTAssertEqual(refreshedBytes, bytes)
        XCTAssertFalse(fixture.receivedRequests.contains { $0.path == "/old.ts" })

        // A single-use playlist may now return 403 even while the page's
        // authorized segments are still playable.
        let expired = base.appendingPathComponent("expired.m3u8")
        let oneUse = WebMediaResource(kind: .video, url: expired, title: "Movie", posterURL: nil, delivery: .hls, sourcePageURL: base)
        WebMediaManifestCache.remember([expired.absoluteString:fresh], webView: web)
        _ = await HLSPlaybackBridge.assetIfNeeded(resource: oneUse, webView: web, cacheForPlayback: true)
        let fallback = await HLSPlaybackBridge.assetIfNeeded(resource: oneUse, webView: web, cacheForPlayback: true)
        let fallbackBytes = try await readSegment(fallback)
        XCTAssertEqual(fallbackBytes, bytes)
        XCTAssertEqual(fixture.receivedRequests.filter { $0.path == "/expired.m3u8" }.count, 1)
    }

    func testRenewedStreamIgnoresFailedRequestsAndTracksRepeatedSuccess() async throws {
        let web = try await page("<video id='v' data-soulo-media-id='movie' src='blob:https://media.test/current'></video>")
        _ = try await web.evaluateJavaScript("""
            window.fetch = (url, options) => Promise.resolve(new Response('video', {
                status:options.status,headers:{'Content-Type':'video/mp4'}
            }));
            window.player_aaaa = {url:'https://cdn.test/v.mp4?token=1'};
            """)
        _ = try await web.evaluateJavaScript(WebViewScripts.mediaResourceTracking)
        _ = try await web.callAsyncJavaScript("""
            for (const [key,status] of [[1,200],[2,200],[1,206],[3,403]]) {
                await fetch('https://cdn.test/v.mp4?token='+key,{status});
            }
            return true;
            """, arguments: [:], in: nil, contentWorld: .page)
        let responses = try await web.evaluateJavaScript("__souloObservedMediaResponses.map(r=>r.url)") as? [String]
        XCTAssertEqual(responses, ["https://cdn.test/v.mp4?token=2", "https://cdn.test/v.mp4?token=1"])
        let target = await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "movie")
        XCTAssertEqual(target?.url.absoluteString, "https://cdn.test/v.mp4?token=1")
    }
}

extension WebMediaPlaybackBridgeTests {
    func testVideoToolsUseTheInspectedManifestAfterRequestHistoryIsGone() async throws {
        let web = try await page("""
            <video id="v" data-soulo-media-id="movie" preload="none" src="blob:https://media.test/current"></video>
            <script>
            window.__souloObservedHLSManifests = {'https://media.test/play?id=4':'#EXTM3U\\n#EXT-X-ENDLIST'};
            performance.clearResourceTimings();
            </script>
            """)
        let snapshot = try await WebResourceInspectionService.inspect(webView: web)
        XCTAssertEqual(snapshot.videos.count, 1)
        for download in [false, true] {
            let target = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: download)
            XCTAssertEqual(target?.url, snapshot.videos.first?.url)
            XCTAssertEqual(target?.delivery, .hls)
        }
    }

    func testVideoToolsWaitForBoundSourceAndIgnoreOtherPlayers() async throws {
        let web = try await page("""
            <video id="v" data-soulo-media-id="movie" preload="none"></video>
            <video data-soulo-media-id="ad" preload="none" src="https://ads.test/ad.mp4"></video>
            <script>
            window.__souloObservedMediaResponses = [{url:'https://ads.test/ad.mp4',mime:'video/mp4'}];
            </script>
            """)
        for download in [false, true] {
            _ = try await web.evaluateJavaScript("""
                window.hls = null;
                setTimeout(() => window.hls = {media:v,url:'https://media.test/movie.m3u8'}, 110);
                null
                """)
            let selected = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: download)
            XCTAssertEqual(selected?.url.absoluteString, "https://media.test/movie.m3u8")
        }
        _ = try await web.evaluateJavaScript("window.hls = null; v.dataset.playUrl='/movie2.mp4';null")
        let next = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: true)
        XCTAssertEqual(next?.url.absoluteString, "https://media.test/movie2.mp4")
        _ = try await web.evaluateJavaScript("v.remove();null")
        let removed = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: true)
        XCTAssertNil(removed)
    }
}

extension WebMediaPlaybackBridgeTests {
    func testBlobPlayerMatchesRequestedSegmentAtPlayheadAcrossRenditions() async throws {
        let web = try await page(#"""
            <video id="v" data-soulo-media-id="movie" src="blob:https://media.test/current"></video>
            <script>
            window.position = 7;
            window.end = 11;
            Object.defineProperties(v, {
                duration: {value: 8166}, currentTime: {get: () => position},
                buffered: {get: () => ({length:1, start:()=>0, end:()=>window.end})}
            });
            const lists = window.__souloObservedHLSManifests = {};
            for (const quality of ['a', 'b']) {
                const url = 'https://media.test/' + quality + '/index.txt?t=abc';
                let text = '#EXTM3U\n#EXT-X-TARGETDURATION:6\n';
                for (let i=0; i<1361; i++) text += '#EXTINF:6,\n' + i + '.bin?session=test\n';
                lists[url] = text + '#EXT-X-ENDLIST';
            }
            window.__souloObservedMediaResponses = Object.keys(lists).map(url=>({url,mime:'application/vnd.apple.mpegurl'}));
            window.__souloObservedResourceURLs = [
                'https://media.test/a/1.bin?session=expired', 'https://media.test/b/1.bin?session=test',
                'https://media.test/b/2.bin?session=test', 'https://media.test/a/2.bin?session=test',
                'https://media.test/a/3.bin?session=test', 'https://media.test/a/6.bin?session=test'
            ];
            </script>
            """#)
        for download in [false, true] {
            let target = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: download)
            XCTAssertEqual(target?.url.path, "/b/index.txt")
        }
        _ = try await web.evaluateJavaScript("window.position = 12; window.end = 17; null")
        let tied = await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "movie")
        XCTAssertNil(tied, "An unrelated prefetch beyond the buffered range must not break a tie")
        _ = try await web.evaluateJavaScript("window.end = 21; null")
        let changed = await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "movie")
        XCTAssertEqual(changed?.url.path, "/a/index.txt")
        _ = try await web.evaluateJavaScript("document.body.appendChild(document.createElement('video')); null")
        let shared = await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "movie")
        XCTAssertNil(shared)
    }

    func testUnboundVideoToolsDisambiguateVODAndNeverPickTheLastRequest() async throws {
        let web = try await page("""
            <video id="v" data-soulo-media-id="movie" src="blob:https://media.test/current"></video>
            <script>
            Object.defineProperty(v, 'duration', {value:125.5});
            window.__souloObservedHLSManifests = {
                'https://media.test/episode': '#EXTM3U\\n#EXTINF:125.5,\\nmovie.ts\\n#EXT-X-ENDLIST',
                'https://media.test/ad': '#EXTM3U\\n#EXTINF:15,\\nad.ts\\n#EXT-X-ENDLIST'
            };
            </script>
            """)
        let selected = await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "movie")
        XCTAssertEqual(selected?.url.absoluteString, "https://media.test/episode")
        _ = try await web.evaluateJavaScript("""
            const entries = window.__souloObservedHLSManifests;
            entries['https://media.test/other'] = entries['https://media.test/episode']; null
            """)
        let ambiguous = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: true)
        XCTAssertNil(ambiguous)
        _ = try await web.evaluateJavaScript("""
            delete entries['https://media.test/other'];
            delete entries['https://media.test/episode']; null
            """)
        let ad = await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "movie")
        XCTAssertNil(ad)
    }
}

extension WebMediaPlaybackBridgeTests {
    func testVideoToolsKeepAnEarlyDownloadTapWhileMetadataIsLoading() async throws {
        let web = try await page("""
            <video id="v" data-soulo-media-id="movie" preload="none"></video>
            <video hidden src="https://media.test/short.mp4" preload="none"></video>
            <script>
            Object.defineProperty(v, 'networkState', {value: HTMLMediaElement.NETWORK_LOADING});
            </script>
            """)
        _ = try await web.evaluateJavaScript("""
            setTimeout(() => window.hls = {media:v, url:'https://media.test/movie/index.txt'}, 960);
            null
            """)
        let target = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: true)
        XCTAssertEqual(target?.url.absoluteString, "https://media.test/movie/index.txt")
        XCTAssertEqual(target?.delivery, .hls)
    }

    func testTextPlaylistHandoffWithSiblingPrerollAndRotatingSignatures() async throws {
        let web = try await page("""
            <video id="v" data-soulo-media-id="movie" src="blob:https://media.test/playing"></video>
            <video id="ad" hidden preload="none" src="https://media.test/pre.mp4"></video>
            <script>
            Object.defineProperty(v, 'duration', {value:4458});
            window.fetch = (url, options) => Promise.resolve(new Response(options.body, {
                status:options.status || 200, headers:{'Content-Type':'text/plain; charset=utf-8'}
            }));
            </script>
            """)
        _ = try await web.evaluateJavaScript(WebViewScripts.mediaResourceTracking)
        let base = "https://cdn.test/movie/index.txt?episode=7"
        let old = base + "&t=old-signature&e=1798100000"
        let fresh = base + "&t=new-signature&e=1798101000"
        let manifest = "#EXTM3U\n#EXT-X-TARGETDURATION:4458\n#EXTINF:4458,\nmovie.ts\n#EXT-X-ENDLIST"
        _ = try await web.callAsyncJavaScript("""
            for (const url of [old, fresh]) await (await fetch(url, {body:manifest})).text();
            await (await fetch(fresh+'bad', {body:manifest,status:403})).text();
            await (await fetch('https://cdn.test/extra/index.txt', {body:'ordinary text'})).text();
            performance.clearResourceTimings();
            return true;
            """, arguments: ["old": old, "fresh": fresh, "manifest": manifest], in: nil, contentWorld: .page)
        let snapshot = try await WebResourceInspectionService.inspect(webView: web)
        XCTAssertEqual(Set(snapshot.videos.filter { $0.delivery == .hls }.map { $0.url.absoluteString }), [old, fresh])
        for download in [false, true] {
            let target = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: download)
            XCTAssertEqual(target?.url.absoluteString, fresh)
            XCTAssertEqual(target?.delivery, .hls)
        }
        _ = try await web.callAsyncJavaScript("""
            await (await fetch(other, {body:manifest})).text();
            return true;
            """, arguments: ["other": fresh.replacingOccurrences(of: "episode=7", with: "episode=8"), "manifest": manifest],
            in: nil, contentWorld: .page)
        let ambiguous = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: true)
        XCTAssertNil(ambiguous)
    }

    func testTextPlaylistXHRAndNativeSourceRespectMediaEvidence() async throws {
        let web = try await page("""
            <video id="v" data-soulo-media-id="movie" src="blob:https://media.test/playing"></video>
            <script>
            window.XMLHttpRequest = class extends EventTarget {
                open(method,url) { this.responseURL = url; this.status = 200; }
                getResponseHeader() { return 'application/octet-stream'; }
            };
            </script>
            """)
        _ = try await web.evaluateJavaScript(WebViewScripts.mediaResourceTracking)
        let url = "https://cdn.test/movie/index.txt?t=token&e=1798100000"
        _ = try await web.callAsyncJavaScript("""
            const req = new XMLHttpRequest();
            req.open('GET',url);
            req.responseType='arraybuffer';
            req.response=new TextEncoder().encode('#EXTM3U\\n#EXT-X-TARGETDURATION:6\\n#EXTINF:6,\\npart.ts\\n#EXT-X-ENDLIST').buffer;
            req.dispatchEvent(new Event('load'));
            Object.defineProperty(v, 'currentSrc', {value:url});
            return true;
            """, arguments: ["url": url], in: nil, contentWorld: .page)
        let resource = await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "movie")
        XCTAssertEqual(resource?.url.absoluteString, url)
        XCTAssertEqual(resource?.delivery, .hls)
        let source = try XCTUnwrap(URL(string: url))
        XCTAssertNotNil(WebMediaManifestCache.snapshot(webView: web)[source])
        XCTAssertEqual(WebResourceInspectionService.delivery(for: source), .direct, "The suffix alone is insufficient")
    }
}

extension WebMediaPlaybackBridgeTests {
    func testOneUseTextPlaylistSupportsNativePlaybackAndOfflineDownload() async throws {
        var files: [String: Data] = [:]
        var manifest = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:3\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        for index in 0..<4 {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "segment\(index)", withExtension: "ts",
                subdirectory: "ReadingFixtures/HLSFragments"))
            files["/segment\(index).ts"] = try Data(contentsOf: url)
            manifest += "#EXTINF:2.022,\nsegment\(index).ts\n"
        }
        manifest += "#EXT-X-ENDLIST\n"
        let server = try DownloadPlaybackHTTPFixture(files: files, rejectsRange: { _ in true },
            errorResponse: { $0.path == "/index.txt" ? 403 : nil })
        defer { server.stop() }
        let root = try await server.start()
        let web = try await page("""
            <video id="v" data-soulo-media-id="movie" src="blob:https://media.test/current"></video>
            <script>
            Object.defineProperty(v, 'duration', {value:8.088});
            window.fetch = () => Promise.resolve(new Response(window.bodyText, {headers:{'Content-Type':'text/plain'}}));
            </script>
            """, baseURL: root)
        _ = try await web.evaluateJavaScript(WebViewScripts.mediaResourceTracking)
        _ = try await web.callAsyncJavaScript("""
            window.bodyText = manifest;
            await (await fetch('/index.txt?t=token&e=1798100000')).text();
            return true;
            """, arguments: ["manifest": manifest], in: nil, contentWorld: .page)
        let playback = await WebResourceInspectionService.playbackTarget(webView: web, frame: nil, token: "movie")
        let selected = try XCTUnwrap(playback)
        XCTAssertEqual(selected.delivery, .hls)
        let asset = await WebResourceMediaService.asset(for: selected, webView: web, cacheForPlayback: true)
        XCTAssertTrue(HLSPlaybackBridge.usesLocalBridge(asset))
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let download = await WebResourceInspectionService.videoActionTarget(webView: web, frame: nil, token: "movie", download: true)
        let resource = try XCTUnwrap(download)
        XCTAssertEqual(resource.url, selected.url)
        let segments = await HLSPlaybackBridge.prefersSegmentDownload(resource: resource, webView: web)
        guard segments else { return XCTFail("The system downloader cannot reopen this one-use text URL") }
        let file = try await WebResourceDownloadService.shared.download(resource, preferredFilename: "Text playlist QA.mp4",
            pageURL: root, webView: web)
        defer {
            if let item = DownloadManagerService.shared.downloads.first(where: { $0.localURL == file }) {
                DownloadManagerService.shared.delete(item)
            }
        }
        XCTAssertFalse(server.receivedRequests.contains { $0.path == "/index.txt" })
        server.stop()
        let offline = await WebResourceMediaService.asset(for: resource, webView: nil)
        let (offlinePlayable, duration) = try await offline.load(.isPlayable, .duration)
        XCTAssertTrue(offlinePlayable)
        XCTAssertEqual(duration.seconds, 8, accuracy: 0.5)
        let frame = try await AVAssetImageGenerator(asset: offline).image(at: CMTime(seconds: 6, preferredTimescale: 600))
        XCTAssertGreaterThan(frame.image.width, 0)
    }
}
