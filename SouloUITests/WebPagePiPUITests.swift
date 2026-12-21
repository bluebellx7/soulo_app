import XCTest
import AVKit

@MainActor final class WebPagePiPUITests: XCTestCase {
    @discardableResult
    private func screenshot(_ name: String) -> CGImage? {
        let screen = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screen)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if name.hasPrefix("Background"), let image = screen.image.cgImage {
            // A system window can survive the app switch with an entirely black
            // surface. Check the scoreboard's navy area in the composited image.
            let width = 144, height = 192
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let count = pixels.withUnsafeMutableBytes { data -> Int in
                guard let context = CGContext(data: data.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return stride(from: 0, to: data.count, by: 4).filter { index in
                    abs(Int(data[index]) - 33) < 8 && abs(Int(data[index+1]) - 41) < 8 && abs(Int(data[index+2]) - 67) < 8
                }.count
            }
            XCTAssertGreaterThan(count, 100, "Missing or blank scoreboard during system Picture in Picture")
        }
        return screen.image.cgImage
    }

    // Sample the system's actual composite. A moving label beside a frozen
    // video, or a working PiP covering a black inline player, must not pass.
    private struct Composite {
        static let width = 360, height = 480
        let bytes: [UInt8]

        init(_ screen: CGImage?) throws {
            let image = try XCTUnwrap(screen)
            let width = Self.width, height = Self.height
            var data = [UInt8](repeating: 0, count: width * height * 4)
            try data.withUnsafeMutableBytes { buffer in
                let ctx = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            bytes = data
        }

        func matches(_ rgb: Int, tolerance: Int = 12) -> [Int] {
            let red = rgb >> 16, green = (rgb >> 8) & 255, blue = rgb & 255
            return (0..<(Self.width * Self.height)).filter { i in
                abs(Int(bytes[i*4])-red)<tolerance && abs(Int(bytes[i*4+1])-green)<tolerance &&
                    abs(Int(bytes[i*4+2])-blue)<tolerance
            }
        }

        func center(_ color: Int) throws -> Int {
            let positions = matches(color).map { $0 % Self.width }.sorted()
            return try XCTUnwrap(positions.dropFirst(positions.count / 2).first, "Missing overlay \(color)")
        }

        func checkPlayer(stream: Bool) {
            // Count a color in the video itself. After closing PiP only the
            // original inline player can supply these pixels.
            let pixels = matches(stream ? 0x1846bb : 0xff0000, tolerance: 24)
            XCTAssertGreaterThan(pixels.count, stream ? 1000 : 65, "Missing video surface")
        }

        func checkProgress(to next: Self, stream: Bool) throws {
            checkVideoProgress(to: next, stream: stream)
            for color in [0x8838ba, 0xbd542e, 0x137889] {
                let x = try center(color), y = try next.center(color)
                XCTAssertGreaterThan(abs(x - y), 1, "Stationary overlay \(color) at \(x)")
            }
            for frame in [self, next] {
                XCTAssertGreaterThan(frame.matches(0x16725a).count, 100, "Missing adjacent page content")
            }
        }

        func checkVideoProgress(to next: Self, stream: Bool) {
            checkPlayer(stream: stream)
            next.checkPlayer(stream: stream)
            // The timer baked into the video is above all three comments.
            let clock = stream ? 0xfff825 : 0xff8000
            let first = Set(matches(clock, tolerance: 48))
            let second = Set(next.matches(clock, tolerance: 48))
            XCTAssertGreaterThan(first.symmetricDifference(second).count, 6, "Video inside the crop froze")
        }
    }

    func testPageToolsSelectResizeStartAndReopen() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let html = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Scoreboard</title>
        <style>
        body{margin:0;background:#eeeef6;color:#20283e;font:17px system-ui}
        header{padding:26px 5%;font-weight:600}main{margin:0 5%;background:#212943;color:white;border-radius:22px;text-align:center;padding:32px 0}
        strong{font-size:48px;font-variant-numeric:tabular-nums}small{display:block;color:#90e2cb;margin:16px}
        p{padding:0 5%}
        </style>
        <header>城市联赛 · 实时比分</header><main>蓝队　　　白队<br><strong>3　:　2</strong><small id="counter">LIVE</small></main>
        <p>第二节　·　主场</p>
        <script>let ticks=0;setInterval(()=>counter.innerText='LIVE    '+(++ticks),230);</script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/score": Data(html.utf8)])
        let root = try await server.start()
        server.releaseDownloads()
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        defer { app.terminate(); server.stop() }
        app.launchArguments = ["-app_language", "zh-Hans", "-appearance", "light",
            "-browser_toolbar_actions", "(webPiP,back,tabs,more)", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO", "-is_incognito", "NO",
            "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES", "-soulo_primary_browser_window_id", UUID().uuidString]
        app.launch()
        var url = URLComponents(string: "soulo://open")!
        url.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("score").absoluteString)]
        app.open(try XCTUnwrap(url.url))
        XCTAssertTrue(app.webViews.staticTexts["城市联赛 · 实时比分"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        let more = app.buttons["browser.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 6))
        more.tap()
        let tools = app.buttons["browser.moreMenu.pageTools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 5))
        tools.tap()
        let enter = app.buttons["browser.moreMenu.webPiP"].firstMatch
        XCTAssertTrue(enter.waitForExistence(timeout: 4), app.debugDescription)
        screenshot("Page tools")
        enter.tap()
        let start = app.buttons["web-pip.start"].firstMatch
        let close = app.buttons["web-pip.close"].firstMatch
        let region = app.descendants(matching: .any)["web-pip.region"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(region.exists, app.debugDescription)
        screenshot("Initial frame")
        let original = region.frame
        let anchor = app.coordinate(withNormalizedOffset: .zero)
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { anchor.withOffset(CGVector(dx: x, dy: y)) }
        point(original.maxX, original.maxY).press(forDuration: 0.15, thenDragTo: point(original.maxX - 48, original.maxY - 42))
        XCTAssertLessThan(region.frame.width, original.width - 12)
        let moved = region.frame
        point(moved.midX, moved.midY).press(forDuration: 0.15, thenDragTo: point(moved.midX, moved.midY - 36))
        XCTAssertLessThan(region.frame.midY, moved.midY - 8)
        app.buttons["web-pip.all"].firstMatch.tap()
        XCTAssertGreaterThan(region.frame.height, original.height)
        close.tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 3))
        let shortcut = app.buttons["browser.action.webPiP"].firstMatch
        XCTAssertTrue(shortcut.waitForExistence(timeout: 4), app.debugDescription)
        shortcut.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        let top = app.webViews.staticTexts["城市联赛 · 实时比分"].firstMatch.frame.maxY + 19
        let bottom = app.webViews.staticTexts["第二节　·　主场"].firstMatch.frame.minY - 6
        let width = app.frame.width
        point(width * 0.04, top).press(forDuration: 0.15, thenDragTo: point(width * 0.96, bottom))
        screenshot("Selected area")
        start.tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(close.waitForExistence(timeout: 3), app.debugDescription)
        try await Task.sleep(for: .milliseconds(600))
        screenshot("Live picture")
        #if targetEnvironment(simulator)
        if AVPictureInPictureController.isPictureInPictureSupported() {
            XCTAssertFalse(app.staticTexts["仅限 App 内"].exists)
            let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
            settings.activate()
            XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 10))
            try await Task.sleep(for: .seconds(2))
            screenshot("Background early")
            try await Task.sleep(for: .seconds(7))
            screenshot("Background later")
            app.activate()
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            try await Task.sleep(for: .seconds(1))
            screenshot("Foreground again")
        }
        #endif
        close.tap()
        try await Task.sleep(for: .milliseconds(500))
        screenshot("After closure")
        XCTAssertTrue(close.waitForNonExistence(timeout: 4), app.debugDescription)
        shortcut.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 3))
        close.tap()
    }

    func testCanvasKeepsAnimatingInSystemPiP() async throws {
        try await checkDynamicContent(video: false)
    }

    func testSelectedVideoUsesWebKitPlayerInBackground() async throws {
        try await checkDynamicContent(video: true)
    }

    func testWebGLAnimationInSystemPiP() async throws {
        try await checkDynamicContent(video: false, webGL: true)
    }

    func testMixedRegion() async throws {
        try await checkDynamicContent(video: true, mixed: true)
    }

    func testCloudStream() async throws {
        try await checkDynamicContent(video: true, mixed: true, stream: true)
    }

    func testFullLiveGame() async throws {
        try await checkDynamicContent(video: true, stream: true)
    }

    // Local WebRTC peers exercise a stream without a media URL, camera,
    // microphone, external signaling, or a visible canvas in the document.
    private static let cloudStream = """
    <video id="source" muted autoplay playsinline></video>
    <script>
    async function connect() {
        const surface=document.createElement('canvas');
        surface.width=640; surface.height=360;
        const ctx=surface.getContext('2d');
        let frames=0;
        function render() {
            ctx.fillStyle='#1846bb';ctx.fillRect(0,0,640,360);
            ctx.fillStyle='#fff825';ctx.fillRect((frames*5)%500,190,140,72);
            ctx.font='62px system-ui';ctx.fillText('RTC '+(++frames),24,76);
            requestAnimationFrame(render);
        }
        render();
        const stream=surface.captureStream(15);
        const a=new RTCPeerConnection({iceServers:[]}),b=new RTCPeerConnection({iceServers:[]});
        window.peers=[a,b,stream];
        b.ontrack=e=>document.getElementById('source').srcObject=e.streams[0];
        a.addTrack(stream.getVideoTracks()[0],stream);
        const queued=[];
        for (const [from,to] of [[a,b],[b,a]]) {
            from.onicecandidate=e=>{
                if (!e.candidate) return;
                const send=()=>to.addIceCandidate(e.candidate);
                if (to.remoteDescription) send(); else queued.push(send);
            };
        }
        await a.setLocalDescription(await a.createOffer());
        await b.setRemoteDescription(a.localDescription);
        await b.setLocalDescription(await b.createAnswer());
        await a.setRemoteDescription(b.localDescription);
        for (const send of queued) await send();
    }
    connect().catch(e=>document.getElementById('ready').textContent=String(e));
    </script>
    """

    private func checkDynamicContent(video: Bool, webGL: Bool = false, mixed: Bool = false, stream: Bool = false) async throws {
        try XCTSkipUnless(AVPictureInPictureController.isPictureInPictureSupported())
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let markup = stream ? Self.cloudStream : video
            ? "<video id=source playsinline autoplay muted loop src=/clip.mp4></video>"
            : "<canvas id=source width=640 height=360></canvas>"
        let board = stream
            ? "<div id=board style='background:#16725a;width:90%;height:120px;display:grid;place-items:center'></div>"
            : "<canvas id=board width=260 height=120></canvas>"
        let contents = mixed ? """
        <div style="display:flex;width:90%;margin:auto;background:#212943">
          <style>
            @keyframes across {from{transform:translateX(360px)}to{transform:translateX(40px)}}
            .comment{position:absolute;left:0;top:28%;padding:7px 12px;font:700 28px system-ui;color:white;white-space:nowrap;background:#8838ba}
            #cssText{animation:across 11s linear infinite}
            #jsText{top:50%;background:#bd542e}
            #transitionText{top:72%;background:#137889;transition:transform 36s linear}
          </style>
          <div style="width:66%;position:relative;overflow:hidden">\(markup)
            <span class="comment" id="cssText">CSS 弹幕</span>
            <span class="comment" id="jsText">JS 弹幕</span>
            <span class="comment" id="transitionText">过渡</span>
          </div>
          <div style="width:34%;color:white;display:grid;place-items:center;font:28px system-ui">
            <span id="clock">LIVE</span>\(board)
            <span id="seconds">Video</span>
          </div>
        </div>
        <script>
        const v=document.getElementById("source");
        v.style.width="100%";
        const score=document.getElementById("board").getContext?.("2d");
        let n=0,c=0,hiddenDraws=0,advances=0,last=0;
        const jsText=document.getElementById('jsText');
        const trans=document.getElementById('transitionText');
        trans.getBoundingClientRect();
        trans.style.transform='translateX(420px)';
        function slide(now) {
          jsText.style.transform='translateX('+(360-(now%9000)*320/9000)+'px)';
          requestAnimationFrame(slide);
        }
        requestAnimationFrame(slide);
        document.addEventListener("visibilitychange",()=>{
          if (document.hidden) {
            hiddenDraws=0;advances=0;last=v.currentTime;
          } else document.getElementById("status").textContent="Mixed frames "+hiddenDraws+" "+advances;
        });
        function draw(){
          if (document.hidden) {
            hiddenDraws++;
            if (!v.paused && v.currentTime>last) advances++;
            last=v.currentTime;
          }
          if (score) {
            score.fillStyle="#16725a";score.fillRect(0,0,260,120);
            score.fillStyle="white";score.font="38px system-ui";score.fillText("Frame "+(++n),12,74);
          } else document.getElementById("board").textContent="Frame "+(++n);
          requestAnimationFrame(draw);
        }
        draw();
        setInterval(()=>{
          clock.textContent="LIVE "+(++c);
          seconds.textContent=(v.paused?"Paused ":"Play ")+v.currentTime.toFixed(2);
        },250);
        </script>
        """ : markup
        let pageTitle = "PiP local game " + UUID().uuidString.prefix(6)
        let html = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body{margin:0;background:#eeeef6;color:#20283e;font:17px system-ui}
        p{margin:0;padding:26px 5%}video,canvas{display:block;width:90%;margin:auto;aspect-ratio:16/9}
        </style>
        <title>\(pageTitle)</title>
        <p id=ready>Loading</p>\(contents)<p id=end>End of player</p><p id=status>Waiting</p>
        <script>
        const item = document.getElementById('source');
        const gl = \(webGL) ? item.getContext('webgl') : null;
        let ticks = 0, hiddenTicks = 0, entered = false, lastTime = 0, updates = 0;
        function frame() {
          if (document.hidden) hiddenTicks++;
          if (!ticks++) document.getElementById('ready').textContent='Dynamic player';
          if (gl) {
            gl.disable(gl.SCISSOR_TEST);
            gl.clearColor(0.13,0.16,0.26,1);
            gl.clear(gl.COLOR_BUFFER_BIT);
            gl.enable(gl.SCISSOR_TEST);
            gl.scissor((ticks*4)%520,130,120,100);
            gl.clearColor(0.56,0.88,0.8,1);
            gl.clear(gl.COLOR_BUFFER_BIT);
            requestAnimationFrame(frame);
          } else if (item.tagName === 'CANVAS') {
            const ctx=item.getContext('2d');
            ctx.fillStyle='#212943';ctx.fillRect(0,0,640,360);
            ctx.fillStyle='#90e2cb';ctx.fillRect((ticks*4)%520,260,120,20);
            ctx.font='64px system-ui';ctx.fillText('Frame '+ticks,110,176);
            requestAnimationFrame(frame);
          }
        }
        if (item.tagName === 'VIDEO') {
          item.addEventListener('enterpictureinpicture',()=>entered=true);
          item.addEventListener('webkitpresentationmodechanged',()=>{ if (item.webkitPresentationMode==='picture-in-picture') entered=true; });
          // WebKit can keep the document visible throughout native PiP.
          // Count actual media progression, independent of visibility events.
          item.addEventListener('timeupdate',()=>{
            if (item.paused) return;
            frame();
            if (entered && item.currentTime > lastTime) {
              document.getElementById('status').textContent='Video updates '+(++updates);
            }
            lastTime=item.currentTime;
          });
        } else if (!\(webGL) || gl) frame();
        document.addEventListener('visibilitychange',()=>{
          if (item.tagName !== 'CANVAS') return;
          if (document.hidden) hiddenTicks=0;
          else document.getElementById('status').textContent='Hidden frames '+hiddenTicks;
        });
        </script>
        """
        var files = ["/dynamic": Data(html.utf8)]
        if video && !stream {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
            files["/clip.mp4"] = try Data(contentsOf: url)
        }
        let server = try DownloadPlaybackHTTPFixture(files: files)
        let root = try await server.start()
        server.releaseDownloads()
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        defer { app.terminate(); server.stop() }
        app.launchArguments = ["-app_language","zh-Hans","-browser_toolbar_actions","(webPiP,home,tabs,more)",
            "-home_toolbar_actions","(tabs)",
            "-privacy_https_upgrade_enabled","NO","-browser_toolbar_hidden","NO","-keep_fullscreen_browsing","NO",
            "-icloud_sync_enabled","NO","-review.requestedOnce","YES","-soulo_primary_browser_window_id",UUID().uuidString]
        app.launch()
        var url = URLComponents(string: "soulo://open")!
        url.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("dynamic").absoluteString)]
        app.open(try XCTUnwrap(url.url))
        let heading = app.webViews.staticTexts["Dynamic player"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 18), app.debugDescription)
        let top = heading.frame.maxY + 21
        let bottom = app.webViews.staticTexts["End of player"].firstMatch.frame.minY - 21
        let shortcut = app.buttons["browser.action.webPiP"].firstMatch
        XCTAssertTrue(shortcut.waitForExistence(timeout: 4))
        shortcut.tap()
        let start = app.buttons["web-pip.start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        let anchor = app.coordinate(withNormalizedOffset: .zero)
        anchor.withOffset(CGVector(dx: app.frame.width * 0.04, dy: top)).press(forDuration: 0.15,
            thenDragTo: anchor.withOffset(CGVector(dx: app.frame.width * 0.96, dy: bottom)))
        let name = stream ? (mixed ? "Cloud" : "Live") : mixed ? "Mixed" : video ? "Video" : webGL ? "WebGL" : "Canvas"
        if video {
            let full = app.buttons["完整视频"].firstMatch
            XCTAssertTrue(full.waitForExistence(timeout: 4))
            if stream && !mixed {
                if !full.isSelected { screenshot("Unexpected live mode") }
                XCTAssertTrue(full.isSelected)
            } else {
                XCTAssertTrue(app.buttons["框选区域"].firstMatch.isSelected)
                if !mixed { full.tap() }
            }
        }
        screenshot(name + " selected")
        start.tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 10), app.debugDescription)
        let close = app.buttons["web-pip.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(1))
        screenshot(name + " started")
        let prefix = mixed ? "Mixed frames" : video ? "Video updates" : "Hidden frames"
        let status = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        var baseline = 0
        if video && !mixed {
            XCTAssertTrue(status.waitForExistence(timeout: 5))
            baseline = Int(status.label.split(separator: " ").last ?? "") ?? 0
        }
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.activate()
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 10))
        try await Task.sleep(for: .seconds(4))
        let one = screenshot(name + " background one")
        try await Task.sleep(for: .seconds(6))
        let two = screenshot(name + " background two")
        app.activate()
        try await Task.sleep(for: .seconds(1))
        let returned = screenshot(name + " returned")
        if mixed {
            try await Task.sleep(for: .seconds(3))
            let resumed = screenshot(name + " resumed")
            try Composite(returned).checkPlayer(stream: stream)
            try Composite(resumed).checkPlayer(stream: stream)
        }
        XCTAssertTrue(status.waitForExistence(timeout: 6), app.debugDescription)
        let label = status.label
        print("PiP \(name) \(label)")
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        if stream {
            try Composite(one).checkVideoProgress(to: Composite(two), stream: true)
            let home = app.buttons["browser.action.home"].firstMatch
            XCTAssertTrue(home.waitForExistence(timeout: 5))
            home.tap()
            let tabs = app.buttons["home.toolbar.0"].firstMatch
            XCTAssertTrue(tabs.waitForExistence(timeout: 5))
            try await Task.sleep(for: .seconds(1))
            let homeFrame = try Composite(screenshot(name + " browser home"))
            XCTAssertTrue(tabs.isHittable)
            XCTAssertFalse(shortcut.exists && shortcut.isHittable)
            try await Task.sleep(for: .seconds(3))
            try homeFrame.checkVideoProgress(to: Composite(screenshot(name + " browser home later")), stream: true)
            XCUIDevice.shared.press(.home)
            try await Task.sleep(for: .seconds(3))
            let desktop = try Composite(screenshot(name + " device home"))
            try await Task.sleep(for: .seconds(4))
            try desktop.checkVideoProgress(to: Composite(screenshot(name + " device home later")), stream: true)
            app.activate()
            XCTAssertTrue(tabs.waitForExistence(timeout: 5))
            tabs.tap()
            let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                "tabs.card.", pageTitle)).firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 6))
            card.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 6))
        }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 4))
        if mixed || stream {
            try await Task.sleep(for: .milliseconds(800))
            try Composite(screenshot(name + " closed")).checkPlayer(stream: stream)
        }
        if mixed {
            try Composite(one).checkProgress(to: Composite(two), stream: stream)
        }
        let updates = try XCTUnwrap(Int(label.split(separator: " ").last ?? ""))
        XCTAssertGreaterThan(updates - baseline, video && !mixed ? 16 : 4, label)
    }
}
