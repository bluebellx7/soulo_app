import XCTest
import AVKit
import WebKit
@testable import Soulo

@MainActor final class WebPagePiPTests: XCTestCase {
    func testResizeMoveAndReverseDrawStayInsideVisibleViewport() {
        let bounds = CGRect(x: 10, y: 100, width: 330, height: 440)
        let rect = WebPiPRegion.initial(in: bounds)
        XCTAssertTrue(bounds.contains(rect))
        let moved = WebPiPRegion(rect: rect, start: CGPoint(x: rect.midX, y: rect.midY))
            .drag(to: CGPoint(x: -40, y: -100), within: bounds)
        XCTAssertEqual(moved.origin, bounds.origin)
        XCTAssertEqual(moved.size, rect.size)
        for (index, corner) in WebPiPRegion.corners(rect).enumerated() {
            let change = WebPiPRegion(rect: rect, start: corner)
            let small = change.drag(to: WebPiPRegion.corners(rect)[3-index], within: bounds)
            XCTAssertEqual(small.size, CGSize(width: 52, height: 52))
            XCTAssertTrue(bounds.contains(small))
        }
        let drawn = WebPiPRegion(rect: rect, start: CGPoint(x: 310, y: 505))
            .drag(to: CGPoint(x: 32, y: 160), within: bounds)
        XCTAssertEqual(drawn, CGRect(x: 32, y: 160, width: 278, height: 345))
    }

    func testSnapshotUsesOnlySelectedRectAndLimitsRetinaPixels() {
        for rect in [CGRect(x: 48, y: 82, width: 1500, height: 600), CGRect(x: 120, y: 200, width: 100, height: 800)] {
            let configuration = WebPagePiP.configuration(rect: rect, scale: 3, limit: 960)
            XCTAssertEqual(configuration.rect, rect)
            let width = CGFloat(configuration.snapshotWidth!.doubleValue) * 3
            XCTAssertLessThanOrEqual(max(width, width * rect.height / rect.width), 960.01)
        }
    }

    func testPiPResolutionScalesWithWindowAndBoundsMemory() {
        let wide = CGSize(width: 800, height: 320)
        XCTAssertEqual(WebPagePiP.renderLimit(for: wide, edge: 380, reduced: false), 1280)
        XCTAssertEqual(WebPagePiP.renderLimit(for: wide, edge: 920, reduced: false), 1600)
        XCTAssertEqual(WebPagePiP.renderLimit(for: wide, edge: 1400, reduced: false), 1920)
        XCTAssertEqual(WebPagePiP.renderLimit(for: wide, edge: 1400, reduced: true), 960)
        let square = WebPagePiP.renderLimit(for: CGSize(width: 900, height: 900), edge: 1500, reduced: false)
        XCTAssertLessThanOrEqual(square * square, 1_600_000)
    }

    func testMissingPageTilesKeepLastFrameWithoutRejectingDarkGames() async throws {
        let frames = WebPiPFrames()
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90))
        func scene(_ missing: CGFloat) throws -> CGImage {
            try XCTUnwrap(renderer.image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
                UIColor.black.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: missing, height: 90))
            }.cgImage)
        }
        let good = try scene(0), damaged = try scene(50), blank = try scene(160)
        let first = await frames.make(good, checkTiles: true)
        let missing = await frames.make(damaged, rejectBlack: true, checkTiles: true)
        let retry = await frames.make(damaged, rejectBlack: true, checkTiles: true)
        let recovered = await frames.make(good, rejectBlack: true, checkTiles: true)
        let darkGame = await frames.make(damaged, rejectBlack: true)
        let empty = await frames.make(blank, rejectBlack: true)
        XCTAssertNotNil(first)
        XCTAssertNil(missing)
        XCTAssertNil(retry)
        XCTAssertNotNil(recovered)
        XCTAssertNotNil(darkGame)
        XCTAssertNil(empty)
    }

    func testNoAudioTakeoverOrStaleDeactivation() async throws {
        let coordinator = AudioSessionCoordinator { op in
            if op == .deactivate { XCTFail("Deactivated the newer player") }
        }
        let owner = AudioSessionCoordinator.Owner.webPiP(UUID())
        try await coordinator.activate(owner)
        try await coordinator.activate(.playback)
        coordinator.deactivate(owner)
        try await coordinator.activate(owner)
        XCTAssertTrue(coordinator.ownsSession(.playback))
        let mic = AudioSessionCoordinator.Owner.recording(UUID())
        try await coordinator.activate(mic)
        do { try await coordinator.activate(owner); XCTFail("Took microphone ownership") }
        catch is CancellationError {}
        XCTAssertTrue(coordinator.ownsSession(mic))
    }

    private func page(_ work: (WKWebView, WebPagePiP.Surface) async throws -> Void) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let vc = UIViewController()
        window.rootViewController = vc
        window.makeKeyAndVisible()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: CGRect(x: 8, y: 100, width: 320, height: 400), configuration: config)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        vc.view.addSubview(web)
        let surface = WebPagePiP.Surface(frame: CGRect(x: 58, y: 200, width: 180, height: 100))
        vc.view.addSubview(surface)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        web.loadHTMLString("""
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>body{margin:0;background:#0f0}main{position:absolute;left:50px;top:100px;width:180px;height:100px;background:red}</style>
            <main></main>
            """, baseURL: URL(string: "https://fixture.example/"))
        // WebKit may expose the provisional URL while the content process
        // is still starting. Wait for the fixture's actual layout.
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while true {
            if web.url != nil, !web.isLoading,
               try await web.evaluateJavaScript("""
                document.readyState === 'complete' &&
                document.querySelector('main')?.getBoundingClientRect().width === 180
                """) as? Bool == true { break }
            guard ContinuousClock.now < deadline else {
                return XCTFail("WebKit never laid out the PiP fixture")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        // Live capture reads the last composited frame. Layout alone does
        // not mean the first paint has reached the window yet.
        _ = try await web.callAsyncJavaScript("""
            await new Promise((resolve, reject) => {
              const deadline = setTimeout(() => reject(new Error('Fixture did not paint')), 5000);
              requestAnimationFrame(() => requestAnimationFrame(() => {
                clearTimeout(deadline);
                resolve();
              }));
            });
            return true;
            """, arguments: [:], in: nil, contentWorld: .page)
        try await work(web, surface)
    }

    func testLiveCropHasCorrectPixelsAndTracksDOMChanges() async throws {
        try await page { web, surface in
            let rect = web.convert(surface.bounds, from: surface)
            XCTAssertEqual(rect, CGRect(x: 50, y: 100, width: 180, height: 100))
            let frames = WebPiPFrames()
            for expected in [2, 0] {
                if expected == 0 {
                    _ = try await web.evaluateJavaScript("document.querySelector('main').style.background='blue'")
                    try await Task.sleep(for: .milliseconds(120))
                }
                let config = WebPagePiP.configuration(rect: rect, scale: web.traitCollection.displayScale, limit: 960)
                let shot = try await WebPageCaptureService.snapshot(web, configuration: config, timeout: .seconds(2))
                let frame = await frames.make(try XCTUnwrap(shot.cgImage))
                let pixel = try XCTUnwrap(frame?.sample.imageBuffer)
                CVPixelBufferLockBaseAddress(pixel, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
                let ptr = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixel)).assumingMemoryBound(to: UInt8.self)
                for y in [5, CVPixelBufferGetHeight(pixel) - 6] {
                    for x in [5, CVPixelBufferGetWidth(pixel) - 6] {
                        let p = y * CVPixelBufferGetBytesPerRow(pixel) + x * 4
                        XCTAssertGreaterThan(ptr[p + expected], 200)
                        XCTAssertLessThan(ptr[p + 1], 60)
                    }
                }
            }
        }
    }

    func testUnsupportedSystemFloatsAndReloadDisposesStream() async throws {
        try await page { web, surface in
            let session = WebPagePiP(supportsPiP: { false })
            defer { session.stop() }
            session.select(web)
            session.surface = surface
            session.start()
            for _ in 0..<60 where session.frameCount < 3 { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(session.phase, .floating)
            XCTAssertGreaterThanOrEqual(session.frameCount, 3)
            web.loadHTMLString("<title>replaced</title>", baseURL: web.url)
            for _ in 0..<50 where session.phase != .idle { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(session.phase, .idle)
            let stoppedAt = session.frameCount
            try await Task.sleep(for: .milliseconds(220))
            XCTAssertEqual(session.frameCount, stoppedAt)
            session.select(web)
            XCTAssertEqual(session.phase, .selecting)
            session.stop()
            XCTAssertEqual(session.phase, .idle)
        }
    }

    func testBackgroundRenderingPreservesScrolledCropAndChanges() async throws {
        try await page { web, surface in
            _ = try await web.evaluateJavaScript("""
            document.body.style.height='1600px';
            document.querySelector('main').style.top='400px';
            // Neither fixed bar intersects the selection at y=100...200.
            // A PDF viewport shrunk to the crop moves them inside it.
            for (const edge of ['top','bottom']) {
                const bar=document.createElement('div');
                bar.style.cssText='position:fixed;left:0;width:100%;height:80px;background:lime;'+edge+':0';
                document.body.append(bar);
            }
            window.scrollTo(0,300);
            """)
            try await Task.sleep(for: .milliseconds(250))
            let rect = web.convert(surface.bounds, from: surface)
            let frames = WebPiPFrames()
            for channel in [2, 0] {
                if channel == 0 {
                    _ = try await web.evaluateJavaScript("document.querySelector('main').style.background='blue'")
                }
                let image = await WebPagePiP.documentImage(web, rect: rect, limit: 640)
                XCTAssertEqual(image?.width, 540)
                XCTAssertEqual(image?.height, 300)
                if let image {
                    let evidence = XCTAttachment(image: UIImage(cgImage: image))
                    evidence.name = "Scrolled document region \(channel)"
                    add(evidence)
                }
                let frame = await frames.make(try XCTUnwrap(image), rejectBlack: true)
                let pixel = try XCTUnwrap(frame?.sample.imageBuffer)
                CVPixelBufferLockBaseAddress(pixel, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
                let data = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixel)).assumingMemoryBound(to: UInt8.self)
                for y in [4, CVPixelBufferGetHeight(pixel)-5] {
                    for x in [4, CVPixelBufferGetWidth(pixel)-5] {
                        let p = y * CVPixelBufferGetBytesPerRow(pixel) + 4 * x
                        XCTAssertGreaterThan(data[p + channel], 200)
                        XCTAssertLessThan(data[p + 1], 50)
                    }
                }
            }
        }
    }

    func testCanvasIsScopedToSelectionAndRestoresPageScheduling() async throws {
        try await page { web, surface in
            _ = try await web.evaluateJavaScript("""
            document.querySelector('main').innerHTML='<canvas style="width:100%;height:100%"></canvas>';
            window.beforeSchedule=requestAnimationFrame;window.beforeCancel=cancelAnimationFrame;
            true
            """)
            let rect = web.convert(surface.bounds, from: surface)
            let offTarget = await WebPagePiPContent.contents(in: web, rect: rect.offsetBy(dx: 0, dy: 160), frames: []).first
            XCTAssertNil(offTarget)
            let match = await WebPagePiPContent.contents(in: web, rect: rect, frames: []).first
            let canvas = try XCTUnwrap(match)
            XCTAssertTrue(canvas.hasCanvas)
            let installed = await canvas.followAnimations(in: web)
            XCTAssertTrue(installed)
            _ = try await web.evaluateJavaScript("""
            window.didCancel=true;window.didRun=false;
            cancelAnimationFrame(requestAnimationFrame(()=>{window.didCancel=false;}));
            requestAnimationFrame(()=>{window.didRun=true;});true
            """)
            try await Task.sleep(for: .milliseconds(180))
            canvas.updateAnimations(in: web, stop: true)
            let restored = try await web.evaluateJavaScript("""
            window.didCancel && window.didRun && !window.__souloPiPMotion &&
                requestAnimationFrame===window.beforeSchedule && cancelAnimationFrame===window.beforeCancel
            """) as? Bool
            XCTAssertEqual(restored, true)
        }
    }

    func testLiveTrackDoesNotRequireURLOrVisibleCanvas() async throws {
        try await page { web, surface in
            _ = try await web.evaluateJavaScript("""
            const video=document.createElement('video');
            video.style.cssText='display:block;width:100%;height:100%';
            video.muted=true;video.playsInline=true;
            document.querySelector('main').append(video);
            const source=document.createElement('canvas');
            window.live=source.captureStream(10);
            video.srcObject=window.live;
            source.getContext('2d').fillRect(0,0,120,120);
            true
            """)
            let rect = web.convert(surface.bounds, from: surface)
            let contents = await WebPagePiPContent.contents(in: web, rect: rect, frames: [])
            let target = try XCTUnwrap(contents.first)
            XCTAssertEqual(target.videoCount, 1)
            XCTAssertTrue(target.isLive)
            XCTAssertEqual(target.gameRotation, 0)
            XCTAssertFalse(target.hasCanvas)
            for action: WebPagePiPContent.VideoAction in [.attach, .leaving, .background, .foreground, .stop] {
                target.controlVideos(action, in: web)
            }
            let intact = try await web.evaluateJavaScript("""
            video.paused && video.currentSrc==='' && video.srcObject===window.live &&
                window.live.getVideoTracks()[0].readyState==='live'
            """) as? Bool
            XCTAssertEqual(intact, true)
            _ = try await web.evaluateJavaScript("window.live.getTracks().forEach(t=>t.stop());video.srcObject=null;true")
        }
    }

    func testRotatedLiveStageUsesItsParentTransformAndKeepsPageUnchanged() async throws {
        try await page { web, _ in
            _ = try await web.evaluateJavaScript("""
            const stage=document.querySelector('main');
            stage.style.cssText='position:fixed;top:0;left:0;width:352px;height:162px;transform-origin:0 0';
            stage.innerHTML='<video playsinline muted style="display:block;width:100%;height:100%"></video>';
            const v=stage.firstChild, board=document.createElement('canvas');
            v.srcObject=board.captureStream(10);
            board.getContext('2d').fillRect(0,0,100,100);
            true
            """)
            let crop = CGRect(x: 0, y: 0, width: 162, height: 352)
            for (css, expected) in [("translateX(162px) rotate(90deg)", 1),
                                    ("translateY(352px) rotate(-90deg)", -1),
                                    ("none", 0)] {
                _ = try await web.callAsyncJavaScript("document.querySelector('main').style.transform=css;return true",
                                                      arguments: ["css": css], in: nil, contentWorld: .page)
                let match = await WebPagePiPContent.contents(in: web, rect: crop, frames: [])
                XCTAssertEqual(match.first?.gameRotation, expected)
                let page = await WebPagePiPContent.contents(in: web, rect: web.bounds, frames: [])
                XCTAssertEqual(page.first?.gameRotation, 0, "A small player must not rotate the whole page")
                let intact = try await web.evaluateJavaScript("v.srcObject.active && v.paused") as? Bool
                XCTAssertEqual(intact, true)
            }
            _ = try await web.evaluateJavaScript("v.srcObject.getTracks().forEach(t=>t.stop());true")
        }
    }

    func testOnlyFullLiveSelectionSuggestsNativeAndAreaChoicePersists() async throws {
        try XCTSkipUnless(AVPictureInPictureController.isPictureInPictureSupported())
        try await page { web, surface in
            _ = try await web.evaluateJavaScript("""
            const stage=document.querySelector('main');
            stage.style.cssText='position:fixed;left:0;top:0;width:400px;height:320px;transform-origin:0 0;transform:translateX(320px) rotate(90deg)';
            stage.innerHTML='<video autoplay muted playsinline style="display:block;width:100%;height:100%"></video>';
            const player=stage.firstChild, board=document.createElement('canvas');
            player.srcObject=board.captureStream(15);
            const timer=setInterval(()=>board.getContext('2d').fillRect(0,0,240,120),60);
            true
            """)
            let session = WebPagePiP()
            session.select(web)
            session.surface = surface
            defer { session.stop() }
            for _ in 0..<60 {
                if try await web.evaluateJavaScript("player.readyState>=2 && !player.paused") as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let suggestFullPage = await session.inspectSelection(initial: true)
            XCTAssertTrue(suggestFullPage)
            XCTAssertFalse(session.preferVideo, "A partial selection must remain a crop")
            surface.frame = CGRect(origin: web.frame.origin, size: CGSize(width: 320, height: 310))
            await session.inspectSelection()
            XCTAssertFalse(session.preferVideo)
            await session.inspectSelection(selectingAll: true)
            XCTAssertTrue(session.preferVideo, "The selector can cover the bottom of a full-screen game")
            surface.frame = web.frame
            await session.inspectSelection()
            XCTAssertTrue(session.preferVideo)
            // A 32-point browser inset should not turn a close-fitting live
            // selection into a partial crop on a compact tablet.
            _ = try await web.evaluateJavaScript("""
                stage.style.cssText='position:absolute;top:42px;left:10px;width:300px;height:165px';
                document.body.style.height='700px';true
                """)
            web.scrollView.contentInset.top = 32
            web.scrollView.setContentOffset(CGPoint(x: 0, y: -32), animated: false)
            surface.frame = CGRect(x: web.frame.minX + 7, y: web.frame.minY + 72, width: 306, height: 169)
            await session.inspectSelection()
            XCTAssertTrue(session.preferVideo)
            session.chooseVideo(false)
            await session.inspectSelection()
            XCTAssertFalse(session.preferVideo)
            _ = try await web.evaluateJavaScript("clearInterval(timer);player.srcObject.getTracks().forEach(t=>t.stop());true")
        }
    }

    func testGameRotationMovesVideoAndOverlayPixelsTogether() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 160), format: format).image { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 90, height: 160))
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 90, height: 30))
        }
        let cg = try XCTUnwrap(image.cgImage)
        for direction in [1, -1] {
            let frames = WebPiPFrames(rotation: direction)
            let frame = await frames.make(cg)
            let pixel = try XCTUnwrap(frame?.sample.imageBuffer)
            XCTAssertEqual(CVPixelBufferGetWidth(pixel), 160)
            XCTAssertEqual(CVPixelBufferGetHeight(pixel), 90)
            CVPixelBufferLockBaseAddress(pixel, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixel)).assumingMemoryBound(to: UInt8.self)
            for x in [10, 150] {
                let offset = 45 * CVPixelBufferGetBytesPerRow(pixel) + 4 * x
                let red = direction == 1 ? x == 10 : x == 150
                XCTAssertGreaterThan(bytes[offset + (red ? 2 : 0)], 220)
            }
        }
    }

    func testAnimationSelectionIgnoresPausedAndOffscreenElements() async throws {
        try await page { web, surface in
            _ = try await web.evaluateJavaScript("""
            window.textMotion=document.querySelector('main').animate(
                [{transform:'translateX(0)'},{transform:'translateX(8px)'}],{duration:1000,iterations:Infinity});
            true
            """)
            let rect = web.convert(surface.bounds, from: surface)
            let inside = await WebPagePiPContent.contents(in: web, rect: rect, frames: [])
            XCTAssertEqual(inside.count, 1)
            let outside = await WebPagePiPContent.contents(in: web, rect: rect.offsetBy(dx: 0, dy: 145), frames: [])
            XCTAssertTrue(outside.isEmpty)
            _ = try await web.evaluateJavaScript("window.textMotion.pause();true")
            let paused = await WebPagePiPContent.contents(in: web, rect: rect, frames: [])
            XCTAssertTrue(paused.isEmpty)
        }
    }

    func testVideoHandoffOnlyTargetsSelectedEnabledPlayer() async throws {
        try XCTSkipUnless(AVPictureInPictureController.isPictureInPictureSupported())
        try await page { web, surface in
            let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
            let bytes = try Data(contentsOf: file)
            _ = try await web.callAsyncJavaScript("""
            const el=document.createElement('video');
            el.style.cssText='width:100%;height:100%';
            el.playsInline=true; el.muted=true; el.preload='auto'; el.loop=true;
            document.querySelector('main').append(el);
            el.src=src; await el.play(); return true;
            """, arguments: ["src":"data:video/mp4;base64," + bytes.base64EncodedString()], in: nil, contentWorld: .page)
            let rect = web.convert(surface.bounds, from: surface)
            let offTarget = await WebPagePiPContent.contents(in: web, rect: rect.offsetBy(dx: 0, dy: 160), frames: []).first
            XCTAssertNil(offTarget)
            let match = await WebPagePiPContent.contents(in: web, rect: rect, frames: []).first
            XCTAssertEqual(match?.videoCount, 1)
            _ = try await web.evaluateJavaScript("document.querySelector('video').disablePictureInPicture=true")
            let disabled = await WebPagePiPContent.contents(in: web, rect: rect, frames: []).first
            XCTAssertNil(disabled)
            let entered = await match?.requestVideo(in: web)
            XCTAssertEqual(entered, false)
        }
    }

    func testMixedSelectionKeepsEdgeVideoAndCanvasIndependent() async throws {
        try await page { web, _ in
            let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac",
                withExtension: "mp4", subdirectory: "ReadingFixtures"))
            _ = try await web.callAsyncJavaScript("""
            document.body.innerHTML='<canvas width="100" height="120" style="position:absolute;left:200px;top:20px"></canvas>';
            for (const [x,y] of [[0,20],[0,230]]) {
                const el=document.createElement('video');
                el.style.cssText='position:absolute;width:70px;height:60px;left:'+x+'px;top:'+y+'px';
                el.playsInline=true; el.muted=true; el.loop=true;
                document.body.append(el);
                el.src=src;
                await el.play();
            }
            document.querySelector('video').pause();
            return true;
            """, arguments: ["src":"data:video/mp4;base64," + Data(contentsOf: file).base64EncodedString()],
                in: nil, contentWorld: .page)
            // The center is empty, with only the right side of a paused video
            // on one edge and a canvas on the other. A second video is below.
            let contents = await WebPagePiPContent.contents(in: web,
                rect: CGRect(x: 40, y: 15, width: 250, height: 150), frames: [])
            let region = try XCTUnwrap(contents.first)
            XCTAssertEqual(region.videoCount, 1)
            XCTAssertTrue(region.hasCanvas)
            region.controlVideos(.attach, in: web)
            region.controlVideos(.pause, in: web)
            region.controlVideos(.resume, in: web)
            region.controlVideos(.stop, in: web)
            let states = try await web.evaluateJavaScript("Array.from(document.querySelectorAll('video'),v=>v.paused)") as? [Bool]
            XCTAssertEqual(states, [true, false])
        }
    }

    func testStartSystemOnSupportedDevice() async throws {
        try XCTSkipUnless(AVPictureInPictureController.isPictureInPictureSupported())
        try await page { web, surface in
            let session = WebPagePiP()
            defer { session.stop() }
            session.select(web)
            session.surface = surface
            session.start()
            for _ in 0..<140 where session.phase == .starting { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(session.phase, .system, "System PiP did not start after \(session.frameCount) frames")
            let previous = session.frameCount
            try await Task.sleep(for: .milliseconds(550))
            XCTAssertGreaterThan(session.frameCount, previous)
            session.stop()
            XCTAssertEqual(session.phase, .idle)
            try await Task.sleep(for: .milliseconds(500))
        }
    }
}
