import XCTest
import AVKit

final class DownloadPlaybackUITests: XCTestCase {
    private let liveAdSample = "https://v.fengbao14.com/video/baxian/051adb922c24/index.m3u8"

    @MainActor
    func testDownloadActivityContinuesOnHomeScreenAndReopensDownloads() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_DOWNLOAD_ACTIVITY_VISUAL_QA"] == "1",
                          "Requires an iPhone simulator with Dynamic Island")
        continueAfterFailure = false
        let sample = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let name = "Activity-QA-\(UUID().uuidString).mp4"
        let server = try DownloadPlaybackHTTPFixture(files: ["/" + name: Data(contentsOf: sample)])
        let origin = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-restore_last_page_on_launch", "NO",
                               "-review.requestedOnce", "YES", "-icloud_sync_enabled", "NO"]
        app.launch()
        defer { app.terminate() }
        var download = URLComponents(string: "soulo://download")
        download?.queryItems = [URLQueryItem(name: "url", value: origin.appendingPathComponent(name).absoluteString)]
        app.open(try XCTUnwrap(download?.url))
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 10))
        try await Task.sleep(for: .seconds(1))
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(1))

        let island = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        island.name = "Download Live Activity on the Home Screen"
        island.lifetime = .keepAlways
        add(island)
        XCTAssertFalse(server.completedResponsePaths.contains("/" + name))
        server.releaseDownloads()
        let deadline = ContinuousClock.now + .seconds(15)
        while !server.completedResponsePaths.contains("/" + name), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(server.completedResponsePaths.contains("/" + name))
        XCTAssertTrue([.runningBackground, .runningBackgroundSuspended].contains(app.state))

        app.open(try XCTUnwrap(URL(string: "soulo://downloads")))
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Finished"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testLiveDirectHLSLinkSkipsTheFirstAd() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_M3U8_AD_QA"] == "1",
                          "Opt-in playback of the reported online HLS example")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-restore_last_page_on_launch", "NO",
                               "-video.skipsHLSAds", "YES", "-review.requestedOnce", "YES", "-icloud_sync_enabled", "NO"]
        app.launchEnvironment["SOULO_BROWSER_TRACE"] = "1"
        app.launchEnvironment["SOULO_BENCHMARK_URL"] = liveAdSample
        app.launchEnvironment["SOULO_BENCHMARK_DELAY"] = "1.0"
        app.launch()
        defer { app.terminate() }
        verifyFirstHLSAdSkipped(in: app)
    }

    @MainActor
    func testLiveWebVideoToolsSkipTheFirstHLSAd() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_M3U8_AD_QA"] == "1",
                          "Opt-in playback of the reported online HLS example")
        continueAfterFailure = false
        let html = "<meta name='viewport' content='width=device-width'><video src='\(liveAdSample)' controls playsinline preload='metadata' style='width:100%'></video>"
        let fixture = try DownloadPlaybackHTTPFixture(files: ["/video.html": Data(html.utf8)])
        let root = try await fixture.start()
        defer { fixture.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-restore_last_page_on_launch", "NO", "-video.skipsHLSAds", "YES",
                               "-video.showsWebTools", "YES", "-video.takeOverWebPlayers", "NO", "-privacy_https_upgrade_enabled", "NO",
                               "-review.requestedOnce", "YES", "-icloud_sync_enabled", "NO", "-is_incognito", "YES"]
        app.launchEnvironment["SOULO_BROWSER_TRACE"] = "1"
        app.launchEnvironment["SOULO_BENCHMARK_URL"] = root.appendingPathComponent("video.html").absoluteString
        app.launchEnvironment["SOULO_BENCHMARK_DELAY"] = "1.0"
        app.launch()
        defer { app.terminate() }
        let tools = app.webViews.buttons["Video tools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 15), app.debugDescription)
        tools.tap()
        let fullscreen = app.webViews.buttons["Fullscreen"].firstMatch
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 5), app.debugDescription)
        fullscreen.tap()
        verifyFirstHLSAdSkipped(in: app)
    }

    @MainActor
    private func verifyFirstHLSAdSkipped(in app: XCUIApplication) {
        let timeline = app.sliders["media.native.timeline"]
        let elapsed = app.staticTexts["media.native.timeline.elapsed"]
        let revealControls = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.32))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            if !timeline.exists, app.otherElements["media.fullscreen.canvas"].exists { revealControls.tap() }
            return timeline.exists && timeline.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed, app.debugDescription)
        // Play into the 05:00.92–05:26.68 insertion from just before it starts.
        timeline.adjust(toNormalizedSliderPosition: 0.0343)
        let play = app.buttons["media.native.play"]
        if play.exists && play.label == "Play" { play.tap() }
        // The UI shows the seek target immediately. Require the decoder clock to advance beyond it.
        let pastAd = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label MATCHES %@",
            "media.native.timeline.elapsed", "5:(2[89]|[34][0-9])")).firstMatch
        let afterAd = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            if pastAd.exists { return true }
            if !elapsed.exists { revealControls.tap() }
            return false
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [afterAd], timeout: 14), .completed, app.debugDescription)
    }

    @MainActor
    func testMiniAndVideoMenuStartFloatingWindowWithAutomaticPlayer() async throws {
        try XCTSkipUnless(AVPictureInPictureController.isPictureInPictureSupported(), "Picture in Picture requires a supported device")
        continueAfterFailure = false
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let name = "PiP-entry-\(UUID()).mp4"
        let server = try DownloadPlaybackHTTPFixture(files: ["/" + name: Data(contentsOf: video)])
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        defer { app.terminate() }
        func wait(_ message: String, _ condition: () -> Bool) async throws {
            for _ in 0..<40 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.lifetime = .keepAlways; add(attachment)
            XCTFail(message + "; " + app.debugDescription)
            throw URLError(.timedOut)
        }
        var downloaded = false
        for engine in ["system", "soulo"] {
            for entry in ["mini", "menu"] {
                if let filter = ProcessInfo.processInfo.environment["SOULO_PIP_ENTRY_FILTER"], filter != engine + "-" + entry { continue }
                app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-video.defaultPlayer", engine,
                    "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES", "-is_incognito", "NO", "-wallpaper_source", "gradient"]
                app.launchEnvironment["SOULO_BROWSER_TRACE"] = "1"
                app.launch()
                if !downloaded {
                    var route = URLComponents(); route.scheme = "soulo"; route.host = "download"
                    route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent(name).absoluteString)]
                    app.open(try XCTUnwrap(route.url)); downloaded = true
                }
                app.open(URL(string: "soulo://downloads")!)
                let file = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "downloads.open.", name)).firstMatch
                XCTAssertTrue(file.waitForExistence(timeout: 15)); file.tap()
                let prefix = "media.mkv"
                let timeline = app.sliders[prefix + ".timeline"]
                XCTAssertTrue(timeline.waitForExistence(timeout: 15))
                try await wait("Seekable video: \(engine)") { timeline.isEnabled }
                let play = app.buttons[prefix + ".play"]
                if play.label == "Pause" { play.tap() }
                timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
                let mini = app.descendants(matching: .any)["media.mini-player"].firstMatch
                if entry == "mini" {
                    app.navigationBars.buttons.firstMatch.tap()
                    app.buttons["library.section.files"].tap()
                    XCTAssertTrue(mini.waitForExistence(timeout: 5))
                    let button = app.buttons.matching(NSPredicate(format: "label == %@", "Picture in Picture")).firstMatch
                    try await wait("Mini PiP must be enabled: \(engine)") { button.exists && button.isEnabled }
                    button.tap()
                } else {
                    if play.label == "Play" { play.tap() }
                    let menuOpenedAt = Date()
                    app.buttons["media.options"].tap()
                    let button = app.buttons["media.picture-in-picture"]
                    try await wait("Video menu PiP must be enabled: \(engine)") { button.exists && button.isEnabled }
                    XCTAssertLessThan(Date().timeIntervalSince(menuOpenedAt), 5, "Playback updates must not continually rebuild the open menu")
                    button.tap()
                    app.navigationBars.buttons.firstMatch.tap()
                    app.buttons["library.section.files"].tap()
                }
                try await wait("The system window must replace the mini player: \(engine) \(entry)") {
                    !mini.exists && !app.otherElements["media.pip.preparing"].exists && !app.alerts.firstMatch.exists
                }
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = "floating-window-\(engine)-\(entry)"; shot.lifetime = .keepAlways; add(shot)
                app.terminate()
            }
        }
    }

    @MainActor
    func testMP4MiniPlayerReopensAndTimelineAcceptsFingerDragging() async throws {
        continueAfterFailure = false
        let existingFile = ProcessInfo.processInfo.environment["SOULO_MINI_PLAYER_FILE"]
        let video = try await longVideoFixtureData()
        let duration = Double(ProcessInfo.processInfo.environment["SOULO_MINI_PLAYER_DURATION"] ?? "") ?? (existingFile == nil ? 64 : 8)
        let startPoint = min(0.04, 0.65 / duration)
        let name = existingFile ?? ("FloatingPlayer-" + UUID().uuidString + ".mp4")
        let server = try DownloadPlaybackHTTPFixture(files: ["/" + name: video])
        let root = try await server.start(); defer { server.stop() }; server.releaseDownloads()
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        defer { app.terminate() }
        func waitFor(_ message: String, _ condition: () -> Bool) async throws {
            for _ in 0..<50 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = message; shot.lifetime = .keepAlways; add(shot)
            XCTFail(message + "; " + app.debugDescription)
            throw URLError(.timedOut)
        }
        for engine in ["system", "soulo"] {
            let section = existingFile == nil ? "downloads" : "files"
            app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-video.defaultPlayer", engine,
                "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES", "-is_incognito", "NO",
                "-wallpaper_source", "gradient", "-wallpaper_refresh_interval", "0", "-restore_last_page_on_launch", "NO",
                "-home_toolbar_actions", "(\(section))", "-media.rate", "1"]
            app.launchEnvironment["SOULO_BROWSER_TRACE"] = "1"
            app.launchEnvironment["SOULO_VIDEO_VOLUME_TRACE"] = "1"
            app.launch()
            let libraryShortcut = app.buttons["home.toolbar.0"]
            XCTAssertTrue(libraryShortcut.waitForExistence(timeout: 10), app.debugDescription)
            libraryShortcut.tap()
            if engine == "system", existingFile == nil {
                let newDownload = app.buttons["downloads.new"]
                XCTAssertTrue(newDownload.waitForExistence(timeout: 10))
                newDownload.tap()
                let address = app.textFields["downloads.new.address"].exists
                    ? app.textFields["downloads.new.address"] : app.textViews["downloads.new.address"]
                XCTAssertTrue(address.waitForExistence(timeout: 5))
                address.tap()
                address.typeText(root.appendingPathComponent(name).absoluteString)
                app.buttons["downloads.new.create"].tap()
            }
            let download = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", existingFile == nil ? "downloads.open." : "files.item.", name)).firstMatch
            XCTAssertTrue(download.waitForExistence(timeout: 20), app.debugDescription)
            if existingFile == nil {
                try await waitFor("The local playback fixture must finish downloading") { download.label.contains("Finished") }
            }
            download.tap()
            let prefix = "media.mkv"
            let slider = app.sliders[prefix + ".timeline"]
            let close = app.buttons["media.mkv.fullscreen.close"]
            XCTAssertTrue(slider.waitForExistence(timeout: 15), app.debugDescription)
            try await waitFor("Timeline must become seekable: " + engine) { slider.isEnabled }
            let play = app.buttons[prefix + ".play"]
            func pauseWithVideoGesture() async throws {
                if !play.exists || play.label == "Pause" {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.38)).doubleTap()
                }
                try await waitFor("The player must pause: " + engine) { play.exists && play.label == "Play" }
            }
            try await pauseWithVideoGesture()
            XCTAssertTrue(close.waitForExistence(timeout: 5)); close.tap()
            let files = app.buttons["library.section.files"]
            XCTAssertTrue(files.waitForExistence(timeout: 5)); files.tap()
            let mini = app.descendants(matching: .any)["media.mini-player"].firstMatch
            XCTAssertTrue(mini.waitForExistence(timeout: 8), app.debugDescription)
            if AVPictureInPictureController.isPictureInPictureSupported() {
                let pip = app.buttons.matching(NSPredicate(format: "label == %@", "Picture in Picture")).firstMatch
                XCTAssertTrue(pip.waitForExistence(timeout: 5), app.debugDescription)
                try await waitFor("Compatible MP4 must enable the mini-player PiP action: " + engine) { pip.isEnabled }
            }
            app.buttons.matching(NSPredicate(format: "label == %@", "Expand player")).firstMatch.tap()
            XCTAssertTrue(slider.waitForExistence(timeout: 10), "Tapping the MP4 thumbnail must reopen the player: \(engine); \(app.debugDescription)")
            try await pauseWithVideoGesture()
            func seconds() -> Double {
                let diagnostics = app.staticTexts["media.volume.diagnostics"]
                if diagnostics.exists,
                   let token = diagnostics.label.split(separator: " ").first(where: { $0.hasPrefix("clock=") }),
                   let time = Double(token.dropFirst("clock=".count)) {
                    return time
                }
                let elapsed = app.staticTexts[prefix + ".timeline.elapsed"]
                guard elapsed.exists else { return .nan }
                let parts = elapsed.label.split(separator: ":").compactMap { Double($0) }
                return parts.reduce(0) { $0 * 60 + $1 }
            }
            slider.coordinate(withNormalizedOffset: CGVector(dx: startPoint, dy: 0.5)).tap()
            try await waitFor("Seek to the beginning: " + engine) { seconds() <= max(1, duration * 0.02) }
            // Exercise actual touch tracking, rather than only accessibility adjustment.
            slider.coordinate(withNormalizedOffset: CGVector(dx: startPoint, dy: 0.5)).press(forDuration: 0.05,
                thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
            try await waitFor("Drag the thumb: " + engine) { seconds() >= duration * 0.5 }
            slider.coordinate(withNormalizedOffset: CGVector(dx: startPoint, dy: 0.5)).tap()
            try await waitFor("Seek back to the beginning: " + engine) { seconds() <= max(1, duration * 0.02) }
            // A video timeline must also allow grabbing the track away from its small thumb.
            slider.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).press(forDuration: 0.05,
                thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)))
            try await waitFor("Drag from the track: " + engine) { seconds() >= duration * 0.6 }
            slider.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
            try await waitFor("Prepare resumed playback: " + engine) { abs(seconds() - duration * 0.25) <= max(1.5, duration * 0.05) }
            let afterSeek = seconds()
            if play.label == "Play" { play.tap() }
            try await waitFor("Playback clock must advance after the seek: " + engine) { seconds() > afterSeek + 1 }
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "MP4 mini-player reopened and scrubbed · " + engine
            shot.lifetime = .keepAlways; add(shot)
            try await pauseWithVideoGesture()
            XCTAssertTrue(close.waitForExistence(timeout: 5)); close.tap()
            app.buttons["library.section.downloads"].tap()
            XCTAssertTrue(mini.waitForExistence(timeout: 5))
            app.buttons.matching(NSPredicate(format: "label == %@", "Expand player")).firstMatch.tap()
            XCTAssertTrue(slider.waitForExistence(timeout: 10), "The Downloads section must also consume expansion: \(engine)")
            app.terminate()
        }
    }

    @MainActor
    func testExistingDownloadedHLSExportsMP4FromItsMenuAndKeepsOriginal() async throws {
        continueAfterFailure = false
        let name = "MP4ExportLegacyUIQA"
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO"]
        app.launch(); defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://downloads")))
        let search = app.textFields["library.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap()
        search.typeText(name + "\n")
        let original = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@", "downloads.open.", name, ".soulohls")).firstMatch
        guard original.waitForExistence(timeout: 10) else { XCTFail(app.debugDescription); return }
        let originalName = try XCTUnwrap(original.label.split(separator: ",").first)
        let convertedName = originalName.replacingOccurrences(of: ".soulohls", with: ".mp4")
        let export = app.buttons[original.identifier.replacingOccurrences(of: "downloads.open.", with: "downloads.export.")]
        guard export.waitForExistence(timeout: 10) else { XCTFail(app.debugDescription); return }
        export.tap()
        let mp4 = app.buttons["Export MP4"].firstMatch
        XCTAssertTrue(mp4.waitForExistence(timeout: 5), app.debugDescription)
        let menuShot = XCTAttachment(screenshot: app.screenshot()); menuShot.name = "HLS export menu"; menuShot.lifetime = .keepAlways; add(menuShot)
        mp4.tap()
        let share = app.otherElements["ActivityListView"].firstMatch
        guard share.waitForExistence(timeout: 10) else { XCTFail(app.debugDescription); return }
        let caption = app.otherElements["LP.CaptionBar.TopCaption"].firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 10), app.debugDescription)
        let shareShot = XCTAttachment(screenshot: app.screenshot()); shareShot.name = "Converted MP4 share preview"; shareShot.lifetime = .keepAlways; add(shareShot)
        let close = app.descendants(matching: .any)["header.closeButton"].firstMatch
        if close.exists && close.isHittable {
            close.tap()
        } else {
            let start = share.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(share.waitForNonExistence(timeout: 10))
        XCTAssertTrue(original.waitForExistence(timeout: 5), "The original HLS remains in Downloads")
        let converted = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "downloads.open.", convertedName + ",")).firstMatch
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in converted.isHittable }, object: nil)
        await fulfillment(of: [visible], timeout: 10)
        converted.tap()
        XCTAssertTrue(app.otherElements["media.fullscreen.canvas"].waitForExistence(timeout: 10), app.debugDescription)
        let elapsed = app.staticTexts.matching(NSPredicate(format: "identifier ENDSWITH %@", ".timeline.elapsed")).firstMatch
        let playbackAdvanced = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            elapsed.exists && !["0:00", "00:00", "--:--"].contains(elapsed.label)
        }, object: nil)
        await fulfillment(of: [playbackAdvanced], timeout: 10)
        let playerShot = XCTAttachment(screenshot: app.screenshot()); playerShot.name = "Exported MP4 plays offline"; playerShot.lifetime = .keepAlways; add(playerShot)
    }
    @MainActor
    func testFilteredFirstPageLoadsAndRespondsBeforeOpeningThePlayer() async throws {
        continueAfterFailure = false
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let html = """
        <!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>
        <h1>Filtered first page</h1><video src='/clip.mp4' controls preload='auto' playsinline style='width:100%'></video>
        <button style='padding:20px;font:20px system-ui' onclick="document.getElementById('status').textContent='Button responded'">Check filtered response</button>
        <p id='status'>Ready</p>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/page.html": Data(html.utf8), "/clip.mp4": Data(contentsOf: video)])
        let root = try await server.start(); defer { server.stop() }; server.releaseDownloads()
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-ad_block_enabled", "YES",
            "-soulo_primary_browser_window_id", UUID().uuidString, "-is_incognito", "NO", "-icloud_sync_enabled", "NO",
            "-review.requestedOnce", "YES", "-wallpaper_source", "gradient", "-wallpaper_refresh_interval", "0",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO"]
        app.launchEnvironment["SOULO_BROWSER_TRACE"] = "1"
        app.launch(); defer { app.terminate() }
        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("page.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let button = app.webViews.buttons["Check filtered response"].firstMatch
        guard button.waitForExistence(timeout: 20) else {
            XCTFail("Filtered page did not load; requests: \(server.receivedRequests.map { $0.path }); \(app.debugDescription)")
            return
        }
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.webViews.staticTexts["Button responded"].firstMatch.waitForExistence(timeout: 3))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Filtered first page responds"; shot.lifetime = .keepAlways; add(shot)
    }

    @MainActor
    func testExistingPhoneOfflineDownloadPlayerRoundTrip() async throws {
        continueAfterFailure = false
        guard let name = ProcessInfo.processInfo.environment["SOULO_DEVICE_OFFLINE_DOWNLOAD_QA"] else {
            throw XCTSkip("Requires an existing offline download on the connected phone")
        }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-video.defaultPlayer", "soulo", "-video.showsWebTools", "YES"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        app.open(URL(string: "soulo://downloads")!)
        let download = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "downloads.open.", name)).firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 10), app.debugDescription)
        download.tap()
        let fullscreen = app.buttons["media.mkv.fullscreen"]
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.buttons["media.file.player"].exists)
        app.sliders["media.mkv.timeline"].adjust(toNormalizedSliderPosition: 0.075)
        let elapsed = app.staticTexts["media.mkv.timeline.elapsed"]
        let before = elapsed.label
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            elapsed.label != before
        }, object: nil)], timeout: 10)
        XCTAssertFalse(app.progressIndicators["media.mkv.buffering"].exists)
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name; shot.lifetime = .keepAlways; add(shot)
        }
        capture("Phone original offline download in Soulo")
        fullscreen.tap()
        let close = app.buttons["media.mkv.fullscreen.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let play = app.buttons["media.mkv.play"]
        if play.exists { play.tap() }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)], timeout: 5)
        XCTAssertEqual(play.frame.midX, app.frame.midX, accuracy: 3)
        XCTAssertEqual(play.frame.midY, app.frame.midY, accuracy: 3)
        capture("Phone offline Soulo landscape controls")
        XCTAssertFalse(app.buttons["media.file.player"].exists)
        app.buttons["media.mkv.fullscreen.close"].tap()
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["media.file.player"].exists)
        app.open(URL(string: "soulo://")!)
    }

    @MainActor
    func testLeavingWebFullscreenRestoresPortraitBrowserAndHome() async throws {
        continueAfterFailure = false
        guard let direct = ProcessInfo.processInfo.environment["SOULO_DIRECT_MEDIA_URL"] else {
            throw XCTSkip("Set SOULO_DIRECT_MEDIA_URL to check a live native media document")
        }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-video.showsWebTools", "YES"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: direct)]
        app.open(try XCTUnwrap(route.url))
        let tools = app.buttons["media.web.fullscreen.tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 25))
        tools.tap()
        app.descendants(matching: .any)["Play in landscape"].firstMatch.tap()
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)], timeout: 8)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        let close = app.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Done", "关闭", "完成"])).firstMatch
        if close.exists && close.isHittable { close.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.09)).tap() }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width < app.frame.height && app.webViews.firstMatch.exists
                && !app.buttons["media.web.fullscreen.player"].exists
        }, object: nil)], timeout: 8)
        app.open(URL(string: "soulo://")!)
        XCTAssertTrue(app.buttons["home.menu"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertLessThan(app.frame.width, app.frame.height)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Portrait home after leaving native landscape video"
        screenshot.lifetime = .keepAlways; add(screenshot)
    }

    @MainActor
    func testDownloadingVideoLinkOpensPlayerAndDownloadFinishes() async throws {
        continueAfterFailure = false
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let html = "<html><head><meta name='viewport' content='width=device-width,initial-scale=1'></head><body><h2>Concurrent video download</h2><video src='/clip.mp4' controls preload='auto' loop playsinline style='width:100%'></video></body></html>"
        // Keep this small fixture downloading throughout slower UI operations;
        // range reads used by the player remain fast.
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/page.html": Data(html.utf8), "/clip.mp4": try Data(contentsOf: video)], slowChunkSize: 128)
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
            "-video.defaultPlayer", "system", "-video.showsWebTools", "YES"]
        app.launch()
        var route = URLComponents()
        route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("page.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let tools = app.webViews.buttons["Video tools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 20), app.debugDescription)
        tools.tap()
        let download = app.webViews.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 5), app.debugDescription)
        download.tap()
        let status = app.buttons["browser.downloadStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        status.tap()
        let link = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloads.playWhileDownloading.")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(link.label, "Play while downloading")
        let rowShot = XCTAttachment(screenshot: app.screenshot())
        rowShot.name = "download-row-play-while-downloading"; rowShot.lifetime = .keepAlways; add(rowShot)
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let souloClose = app.buttons["media.mkv.fullscreen.close"]
        XCTAssertTrue(souloClose.waitForExistence(timeout: 10), app.debugDescription)
        let position = app.sliders["media.mkv.timeline"]
        let play = app.buttons["media.mkv.play"]
        XCTAssertTrue(position.waitForExistence(timeout: 10), app.debugDescription)
        let before = position.value as? String
        if play.label == "Play" { play.tap() }
        let revealControls = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        var advanced = false
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(250))
            if !position.exists { revealControls.tap() }
            if position.exists, (position.value as? String) != before { advanced = true; break }
        }
        XCTAssertTrue(advanced, "The video must advance while its download continues")
        if !play.exists || play.label == "Pause" {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.38)).doubleTap()
        }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            play.exists && play.label == "Play"
        }, object: nil)], timeout: 5)
        let playerShot = XCTAttachment(screenshot: app.screenshot())
        playerShot.name = "download-in-progress-player"; playerShot.lifetime = .keepAlways; add(playerShot)
        let received = server.downloadedBytes
        let continued = NSPredicate { _, _ in server.downloadedBytes > received }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: continued, object: nil)], timeout: 5)
        if !play.exists { revealControls.tap() }
        XCTAssertFalse(app.buttons["media.file.player"].exists)
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertEqual(play.frame.midX, app.frame.midX, accuracy: 3)
        XCTAssertEqual(play.frame.midY, app.frame.midY, accuracy: 3)
        XCTAssertGreaterThan(position.frame.midY, play.frame.maxY)
        souloClose.tap()
        XCTAssertTrue(app.buttons["downloads.new"].waitForExistence(timeout: 10), app.debugDescription)
        server.releaseDownloads()
        XCTAssertTrue(app.buttons["downloads.completion-toast"].waitForExistence(timeout: 15), app.debugDescription)
    }
    @MainActor
    func testMP4DownloadContinuesAfterTheAppRelaunches() async throws {
        continueAfterFailure = false
        let clip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let path = "/relaunch-\(UUID().uuidString.prefix(8)).mp4"
        let server = try DownloadPlaybackHTTPFixture(files: [path: Data(contentsOf: clip)],
            responseHeaders: [path: ["ETag": "\"relaunch-mp4\""]], holdRequest: { request in
                guard let range = request.headers["range"] else { return false }
                return !range.hasPrefix("bytes=0-")
            })
        let origin = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-icloud_sync_enabled", "NO"]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents()
        route.scheme = "soulo"; route.host = "download"
        route.queryItems = [URLQueryItem(name: "url", value: origin.appendingPathComponent(String(path.dropFirst())).absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let active = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloads.playWhileDownloading.")).firstMatch
        XCTAssertTrue(active.waitForExistence(timeout: 12), app.debugDescription)
        let id = try XCTUnwrap(active.identifier.split(separator: ".").last)
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            server.receivedRequests.contains { $0.headers["range"].map { !$0.hasPrefix("bytes=0-") } == true }
        }, object: nil)], timeout: 8)
        let prefixRequests = server.receivedRequests.filter { $0.headers["range"]?.hasPrefix("bytes=0-") == true }.count
        XCTAssertEqual(prefixRequests, 1)
        app.terminate()
        app.launch()
        app.open(URL(string: "soulo://downloads")!)
        server.releaseDownloads()
        XCTAssertTrue(app.buttons["downloads.open.\(id)"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(server.receivedRequests.filter { $0.headers["range"]?.hasPrefix("bytes=0-") == true }.count, prefixRequests)
    }

    @MainActor
    func testWebsiteMP4AttachmentOffersPlaybackWhileDownloading() async throws {
        try await checkPlaybackWhileDownloading(portrait: false)
    }

    @MainActor
    func testPortraitMP4StaysPortraitWhileDownloading() async throws {
        try await checkPlaybackWhileDownloading(portrait: true)
    }

    @MainActor
    private func checkPlaybackWhileDownloading(portrait: Bool) async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let video = try await longVideoFixtureData(portrait: portrait)
        let filename = "attachment-\(UUID()).mp4"
        let path = "/" + filename
        let html = "<meta name='viewport' content='width=device-width,initial-scale=1'><a href='\(path)'>Download attachment</a>"
        let server = try DownloadPlaybackHTTPFixture(files: ["/page.html": Data(html.utf8), path: video],
            responseHeaders: [path: ["Content-Disposition": "attachment; filename=\"\(filename)\""]], slowChunkSize: 128)
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO", "-icloud_sync_enabled", "NO"]
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("page.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let attachment = app.webViews.links["Download attachment"].firstMatch
        XCTAssertTrue(attachment.waitForExistence(timeout: 15), app.debugDescription)
        attachment.tap()
        let status = app.buttons["browser.downloadStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        status.tap()
        let play = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloads.playWhileDownloading.")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        play.tap()
        let player = app.otherElements["media.mkv.fullscreen.player"].firstMatch
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            server.rangeRequests > 0
        }, object: nil)], timeout: 8)
        func verifyOrientation() async {
            guard UIDevice.current.userInterfaceIdiom == .phone else { return }
            let canvas = app.otherElements["media.fullscreen.canvas"].firstMatch
            let expected = portrait ? "portrait" : "landscape"
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                canvas.exists && canvas.value as? String == expected && (app.frame.height > app.frame.width) == portrait
            }, object: nil)], timeout: 10)
        }
        await verifyOrientation()
        let paused = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
            "media.mkv.play", "Play")).firstMatch
        func pauseWithVisibleControls() {
            if !paused.exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.38)).doubleTap()
            }
            XCTAssertTrue(paused.waitForExistence(timeout: 5), app.debugDescription)
        }
        pauseWithVisibleControls()
        app.buttons["media.mkv.fullscreen.close"].tap()
        let files = app.buttons["library.section.files"]
        XCTAssertTrue(files.waitForExistence(timeout: 6), app.debugDescription)
        files.tap()
        let miniClose = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "media.mini-player", "Close")).firstMatch
        XCTAssertTrue(miniClose.waitForExistence(timeout: 6), app.debugDescription)
        miniClose.tap()
        XCTAssertTrue(miniClose.waitForNonExistence(timeout: 4))
        XCTAssertEqual(app.state, .runningForeground)

        server.releaseDownloads()
        let downloads = app.buttons["library.section.downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 6)); downloads.tap()
        let downloaded = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "downloads.open.", filename)).firstMatch
        XCTAssertTrue(downloaded.waitForExistence(timeout: 15)); downloaded.tap()
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        await verifyOrientation()

        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let file = app.descendants(matching: .any)["files.item.\(filename)"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 15), app.debugDescription); file.tap()
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        await verifyOrientation()

        // Pause after verifying rotation so auto-hide cannot remove the close button during the tap.
        pauseWithVisibleControls()
        app.buttons["media.mkv.fullscreen.close"].tap()
        XCTAssertTrue(player.waitForNonExistence(timeout: 8))
        let resume = app.buttons["files.continue-playing"]
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            resume.isHittable && resume.label.contains(filename) && app.frame.height > app.frame.width
        }, object: nil)], timeout: 10)
        // The blank right side of the label should play without hitting its separate dismiss button.
        resume.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.25)).tap()
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        await verifyOrientation()
    }

    @MainActor
    func testWebFullscreenUsesAutomaticPlayerAndClosesDirectly() async throws {
        continueAfterFailure = false
        let video = try await longVideoFixtureData()
        let html = "<html><head><meta name='viewport' content='width=device-width,initial-scale=1'><title>Rotation test video</title></head><body><video src='/clip.mp4' controls preload='auto' loop playsinline style='width:100%'></video></body></html>"
        let captured = ProcessInfo.processInfo.environment["SOULO_CAPTURED_PLAYER_DIR"].map { URL(fileURLWithPath: $0) }
        var files = ["/page.html": Data(html.utf8), "/clip.mp4": video]
        if let captured {
            files["/page.html"] = Data("<meta name='viewport' content='width=device-width,initial-scale=1'><iframe src='/static/player/artplayer.html?url=https%3A%2F%2Fhn.bfvvs.com%2Fplay%2FDbD98gqd%2Findex.m3u8' style='border:0;width:100%;height:300px' allowfullscreen></iframe>".utf8)
            for (path, file) in [("/static/player/artplayer.html", "artplayer.html"),
                                 ("/static/player/artplayer/artplayer.min.js", "artplayer.min.js"),
                                 ("/static/player/artplayer/hls.min.js", "hls.min.js")] {
                files[path] = try Data(contentsOf: captured.appendingPathComponent(file))
            }
        }
        let server = try DownloadPlaybackHTTPFixture(files: files)
        let root = try await server.start(); defer { server.stop() }
        server.releaseDownloads()
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO",
            "-video.defaultPlayer", "system", "-video.showsWebTools", "YES", "-media.file.systemPlayer", "YES",
            "-media.rate", "1",
            "-soulo_primary_browser_window_id", UUID().uuidString, "-is_incognito", "NO",
            "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES", "-wallpaper_source", "gradient", "-wallpaper_refresh_interval", "0",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO", "-ad_block_enabled", "NO"]
        app.launchEnvironment["SOULO_BROWSER_TRACE"] = "1"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        let pageURL = ProcessInfo.processInfo.environment["SOULO_DIRECT_MEDIA_URL"]
            ?? ProcessInfo.processInfo.environment["SOULO_LIVE_PAGE_URL"] ?? root.appendingPathComponent("page.html").absoluteString
        route.queryItems = [URLQueryItem(name: "url", value: pageURL)]
        app.open(try XCTUnwrap(route.url))
        let direct = ProcessInfo.processInfo.environment["SOULO_DIRECT_MEDIA_URL"]
        if direct == nil {
            let tools = app.webViews.buttons["Video tools"].firstMatch
            guard tools.waitForExistence(timeout: 20) else {
                XCTFail("Video fixture did not become ready; requests: \(server.receivedRequests.map { $0.path }); \(app.debugDescription)")
                return
            }
            tools.tap()
            let fullscreen = app.webViews.buttons["Fullscreen"].firstMatch
            if !fullscreen.waitForExistence(timeout: 3) { tools.tap() }
            guard fullscreen.waitForExistence(timeout: 5) else { XCTFail(app.debugDescription); return }
            fullscreen.tap()
        }
        let closeButton = app.buttons["media.mkv.fullscreen.close"]
        let play = app.buttons["media.mkv.play"]
        let canvas = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.38))
        func pauseWithVisibleControls() async {
            if !play.exists || play.label == "Pause" { canvas.doubleTap() }
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                play.exists && play.label == "Play"
            }, object: nil)], timeout: 5)
        }
        func checkRotationAndForeground() async {
            await pauseWithVisibleControls()
            let rotate = app.buttons["media.fullscreen.rotate"]
            XCTAssertTrue(rotate.waitForExistence(timeout: 3))
            let clock = app.staticTexts["media.fullscreen.clock"]
            XCTAssertTrue(clock.waitForExistence(timeout: 3))
            XCTAssertFalse(clock.label.isEmpty)
            XCTAssertEqual(clock.frame.midY, closeButton.frame.midY, accuracy: 2)
            XCTAssertLessThanOrEqual(clock.frame.maxX, app.buttons["media.fullscreen.options"].firstMatch.frame.minX)
            rotate.tap()
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.height > app.frame.width
            }, object: nil)], timeout: 4)
            XCTAssertTrue(closeButton.isHittable, "Portrait must remain in the same fullscreen session")
            XCTAssertTrue(rotate.isHittable, "Fullscreen must offer rotation in portrait too")
            let portraitShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            portraitShot.name = "Shared fullscreen controls in portrait"
            portraitShot.lifetime = .keepAlways
            add(portraitShot)
            let portraitMenu = app.buttons["media.fullscreen.options"]
            portraitMenu.tap()
            let panel = app.otherElements["media.fullscreen.options.panel"].firstMatch
            XCTAssertTrue(panel.waitForExistence(timeout: 4), app.debugDescription)
            XCTAssertLessThan(panel.frame.height, 400, "A short portrait menu must fit its rows")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.72)).tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
            rotate.tap()
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.width > app.frame.height
            }, object: nil)], timeout: 4)
            let directionLock = app.buttons["media.fullscreen.orientation-lock"]
            XCTAssertTrue(directionLock.waitForExistence(timeout: 4), app.debugDescription)
            directionLock.tap()
            XCTAssertEqual(directionLock.label, "Unlock orientation")
            // Leave while actually playing, rather than masking a missing
            // background pause by pausing the fixture before switching apps.
            let timeline = app.sliders["media.mkv.timeline"]
            XCTAssertTrue(timeline.isEnabled)
            timeline.adjust(toNormalizedSliderPosition: 0.1)
            canvas.doubleTap()
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                play.exists && play.label == "Pause"
            }, object: nil)], timeout: 3)
            XCUIDevice.shared.press(.home)
            let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
            settings.launch()
            XCUIDevice.shared.orientation = .portrait
            app.activate()
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.width > app.frame.height
            }, object: nil)], timeout: 6)
            func positionWithControls() async -> String? {
                let elapsedLabel = "identifier: 'media.mkv.timeline.elapsed', label: '"
                for _ in 0..<3 {
                    // The controls may hide between two XCTest queries. Read
                    // the visible time and control state from one snapshot.
                    let snapshot = app.debugDescription
                    if let label = snapshot.range(of: elapsedLabel),
                       let end = snapshot[label.upperBound...].firstIndex(of: "'") {
                        return String(snapshot[label.upperBound..<end])
                    }
                    if !snapshot.contains("identifier: 'media.mkv.fullscreen.close'") {
                        canvas.tap()
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                return nil
            }
            let firstPosition = await positionWithControls()
            XCTAssertNotNil(firstPosition)
            var advanced = false
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(350))
                if let position = await positionWithControls(), position != firstPosition {
                    advanced = true
                    break
                }
            }
            XCTAssertTrue(advanced, "The original timeline must advance after returning")
            await pauseWithVisibleControls()
            XCTAssertTrue(directionLock.waitForExistence(timeout: 4))
            directionLock.tap()
            let unlocked = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "media.fullscreen.orientation-lock", "Lock orientation")).firstMatch
            XCTAssertTrue(unlocked.waitForExistence(timeout: 4))
            for side in [UIDeviceOrientation.landscapeRight, .landscapeLeft] {
                XCUIDevice.shared.orientation = side
                try? await Task.sleep(for: .milliseconds(450))
                XCTAssertGreaterThan(app.frame.width, app.frame.height)
            }
            XCUIDevice.shared.orientation = .portrait
            try? await Task.sleep(for: .milliseconds(500))
            XCTAssertGreaterThan(app.frame.width, app.frame.height, "Unlocked landscape follows both sides without going to portrait")
            if !closeButton.exists { canvas.tap() }
            XCTAssertTrue(closeButton.waitForExistence(timeout: 3))
            rotate.tap()
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.height > app.frame.width
            }, object: nil)], timeout: 6)
            if !closeButton.exists { canvas.tap() }
            XCTAssertTrue(closeButton.waitForExistence(timeout: 3))
            rotate.tap()
            XCTAssertTrue(clock.waitForExistence(timeout: 3))
        }
        func checkMenuDismissal() async throws {
            await pauseWithVisibleControls()
            for (triggerID, itemID) in [("media.file.speed", "media.file.rate.1.5"),
                                        ("media.fullscreen.options", "media.fullscreen.settings")] {
                let trigger = app.buttons[triggerID].firstMatch, item = app.buttons[itemID].firstMatch
                guard trigger.waitForExistence(timeout: 3) else {
                    throw NSError(domain: "UnifiedPlayer.MenuTrigger", code: 1, userInfo: [NSLocalizedDescriptionKey: app.debugDescription])
                }
                trigger.tap()
                guard item.waitForExistence(timeout: 3) else {
                    throw NSError(domain: "UnifiedPlayer.MenuContent", code: 1, userInfo: [NSLocalizedDescriptionKey: app.debugDescription])
                }
                if triggerID == "media.fullscreen.options", AVPictureInPictureController.isPictureInPictureSupported() {
                    let pip = app.buttons["media.picture-in-picture"]
                    XCTAssertTrue(pip.exists, "Compatible videos must offer the floating-window action")
                    XCTAssertTrue(pip.isEnabled)
                }
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
                XCTAssertTrue(item.waitForNonExistence(timeout: 3), "A blank tap must dismiss \(triggerID)")
                await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    closeButton.isHittable
                }, object: nil)], timeout: 3)
            }
        }
        XCTAssertTrue(app.otherElements["media.mkv.fullscreen.player"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        await pauseWithVisibleControls()
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertFalse(app.buttons["media.web.fullscreen.player"].exists, "Web fullscreen must use the shared component")
        XCTAssertFalse(app.buttons["media.file.player"].exists)
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.sliders["media.mkv.timeline"].isEnabled
        }, object: nil)], timeout: 8)
        XCTAssertTrue(app.progressIndicators["media.mkv.buffering"].waitForNonExistence(timeout: 8))
        await checkRotationAndForeground()
        try await checkMenuDismissal()
        // Pause so the three-second auto-hide cannot race the UI test's
        // separate accessibility snapshots while checking an explicit tap.
        await pauseWithVisibleControls()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        XCTAssertTrue(closeButton.waitForNonExistence(timeout: 2))
        XCTAssertFalse(app.staticTexts["media.fullscreen.clock"].exists, "Time must hide with the controls")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(closeButton.waitForExistence(timeout: 3), "A center tap must reveal the shared controls")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Shared fullscreen controls in Soulo mode"; shot.lifetime = .keepAlways; add(shot)
        closeButton.tap()
        XCTAssertTrue(app.buttons["media.web.close"].waitForNonExistence(timeout: 5), "Closing fullscreen must return directly to the page")
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.height > app.frame.width
        }, object: nil)], timeout: 5)
    }

    @MainActor
    func testSiteNativeFullscreenKeepsWebsitePlayer() async throws {
        try await verifySiteFullscreenKeepsWebsitePlayer(document: false)
    }

    @MainActor
    func testSiteContainerFullscreenKeepsWebsitePlayer() async throws {
        try await verifySiteFullscreenKeepsWebsitePlayer(document: true)
    }

    @MainActor
    private func verifySiteFullscreenKeepsWebsitePlayer(document: Bool) async throws {
        continueAfterFailure = false
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let html = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <style>button{display:block;width:100%;height:44px;margin:10px 0}#actions{padding-top:40px}</style>
        <div id='container'><video id='video' src='/clip.mp4' controls preload='auto' loop playsinline style='width:100%;height:220px'></video><button onclick='document.exitFullscreen?.()'>Exit website fullscreen</button></div>
        <div id='actions'>
        <button id='play-button'>Play video</button>
        <button id='pause-button'>Pause video</button>
        <button id='native-button' disabled>Site fullscreen</button>
        </div>
        <p id='request-status'>Request ready</p>
        <script>
        const v=document.getElementById('video');
        const status=document.getElementById('request-status');
        document.getElementById('play-button').addEventListener('click',()=>{status.textContent='Play requested';v.play()});
        document.getElementById('pause-button').addEventListener('click',()=>{status.textContent='Pause requested';v.pause()});
        document.getElementById('native-button').addEventListener('click',()=>{
          status.textContent='Request sent';
          \(document ? "document.getElementById('container').requestFullscreen()" : "(v.webkitEnterFullscreen||v.webkitEnterFullScreen||v.requestFullscreen).call(v)");
        });
        v.addEventListener('loadeddata',()=>document.getElementById('native-button').disabled=false,{once:true});
        v.addEventListener('webkitendfullscreen',()=>status.textContent='Website returned from fullscreen');
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/site.html": Data(html.utf8), "/clip.mp4": Data(contentsOf: video)])
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-video.defaultPlayer", "soulo", "-video.takeOverWebPlayers", "NO"]
        XCUIDevice.shared.orientation = .portrait; app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("site.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let native = app.webViews.buttons["Site fullscreen"].firstMatch
        XCTAssertTrue(native.waitForExistence(timeout: 10))
        app.webViews.buttons["Play video"].firstMatch.tap()
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in native.isEnabled }, object: nil)], timeout: 8)
        app.webViews.buttons["Pause video"].firstMatch.tap()
        let buttonFrame = native.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: buttonFrame.midX, dy: buttonFrame.midY)).tap()
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(app.otherElements["media.mkv.fullscreen.player"].exists)
        XCTAssertFalse(app.otherElements["media.fullscreen.player"].exists)
        if document {
            let exit = app.webViews.buttons["Exit website fullscreen"].firstMatch
            XCTAssertTrue(exit.waitForExistence(timeout: 5)); exit.tap()
        } else {
            let candidates = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "完成", "Close", "关闭"]))
            var close: XCUIElement?
            for _ in 0..<3 {
                close = candidates.allElementsBoundByIndex.first(where: \.isHittable)
                if close != nil { break }
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
            }
            let frame = try XCTUnwrap(close, app.debugDescription).frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            XCTAssertTrue(app.webViews.staticTexts["Website returned from fullscreen"].firstMatch.waitForExistence(timeout: 8))
        }
        XCTAssertTrue(app.webViews.buttons["Play video"].firstMatch.waitForExistence(timeout: 5))

    }

}
