import XCTest
import AVKit
import os

final class DownloadPlaybackUITests: XCTestCase {
    private let liveAdSample = "https://v.fengbao14.com/video/baxian/051adb922c24/index.m3u8"

    @MainActor
    func testFailedWebDownloadOpensItsSourcePage() async throws {
        continueAfterFailure = false
        let name = "Failed-QA-\(UUID().uuidString.prefix(8)).mp4"
        let filePath = "/" + name
        let firstRequest = OSAllocatedUnfairLock(initialState: true)
        let recovered = OSAllocatedUnfairLock(initialState: false)
        let page = """
        <meta name="viewport" content="width=device-width">
        <h1>Download source page</h1>
        <a href="\(filePath)" download onclick="setTimeout(() => {
            history.replaceState(null, '', '/intervening.html');
            document.querySelector('h1').textContent = 'Page changed during download';
        }, 100)">Start failing download</a>
        <a href="/detail.html">Open series details</a>
        """
        let episodes = (1...3).map { "<li><a href='/ep\($0).html'>EP\($0)</a></li>" }.joined()
        let otherPage = "<meta name='viewport' content='width=device-width'><h1>Series details</h1><ul class='episode-list'>\(episodes)</ul>"
        let server = try DownloadPlaybackHTTPFixture(files: ["/watch.html": Data(page.utf8), "/detail.html": Data(otherPage.utf8),
                                                               "/intervening.html": Data("<h1>Wrong download source</h1>".utf8),
                                                               filePath: Data(repeating: 0, count: 2048)],
            heldPaths: [filePath],
            responseHeaders: [filePath: ["Content-Disposition": "attachment; filename=\"\(name)\"", "Content-Type": "video/mp4"]],
            errorResponse: { request in
                guard request.path == filePath, !recovered.withLock({ $0 }) else { return nil }
                return firstRequest.withLock { first in
                    defer { first = false }
                    return first ? nil : 404
                }
            })
        let origin = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-restore_last_page_on_launch", "NO", "-is_incognito", "NO",
                               "-privacy_https_upgrade_enabled", "NO", "-review.requestedOnce", "YES", "-icloud_sync_enabled", "NO",
                               "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
                               "-browser_link_opening_mode", "website",
                               "-browser_toolbar_actions", "(home,back,address,more)", "-browser_more_menu_actions", "(library)",
                               "-video.showsWebTools", "YES", "-video.showsWebDownloadControls", "YES"]
        let appearance = ProcessInfo.processInfo.environment["SOULO_DOWNLOAD_MENU_APPEARANCE"] ?? "light"
        app.launchArguments += ["-browser.swipe.haptics", "NO", "-browser.swipe.sound", "NO", "-appearance", appearance]
        app.launch()
        defer { app.terminate() }

        func openPage(_ path: String) throws {
            var route = URLComponents(string: "soulo://open")
            route?.queryItems = [URLQueryItem(name: "url", value: origin.appendingPathComponent(path).absoluteString)]
            app.open(try XCTUnwrap(route?.url))
        }

        try openPage("watch.html")
        let link = app.webViews.links["Start failing download"]
        XCTAssertTrue(link.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(link.isHittable, app.debugDescription)
        link.tap()
        XCTAssertTrue(app.webViews.staticTexts["Page changed during download"].waitForExistence(timeout: 8))
        server.releaseDownloads()
        let deadline = ContinuousClock.now + .seconds(15)
        while server.receivedRequests.filter({ $0.path == filePath }).count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let downloadRequests = server.receivedRequests.filter { $0.path == filePath }
        XCTAssertGreaterThanOrEqual(downloadRequests.count, 2, "The fixture must receive both the WebKit request and the failing background transfer")

        let downloadSection = app.buttons["library.section.downloads"]
        let originalHeading = app.webViews.staticTexts["Download source page"]
        let detailsLink = app.webViews.links["Open series details"]
        let detailHeading = app.webViews.staticTexts["Series details"]
        let episodesDownloads = app.buttons["browser.episodes-downloads"]
        let copyAction = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloads.copy-link.")).firstMatch
        let failurePrefix = "downloads.failure."
        let failedRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", failurePrefix, name)).firstMatch
        func expectSourcePageAfterClosingDownloads(viaMenu: Bool = false) async {
            XCTAssertTrue(failedRow.waitForExistence(timeout: 10), app.debugDescription)
            let source = app.buttons["downloads.open-original." + failedRow.identifier.dropFirst(failurePrefix.count)]
            XCTAssertTrue(source.isHittable, app.debugDescription)
            if viaMenu {
                let sourceTitle = source.label
                failedRow.press(forDuration: 0.7)
                let action = app.buttons["downloads.menu.open-original"].firstMatch
                XCTAssertTrue(action.waitForExistence(timeout: 4), app.debugDescription)
                XCTAssertEqual(action.label, sourceTitle)
                XCTAssertTrue(["Open original page", "打开原网页"].contains(action.label), action.label)
                XCTAssertFalse(app.buttons["web_video_history_open_original"].exists)
                XCTAssertTrue(copyAction.exists)
                let menu = XCTAttachment(screenshot: app.screenshot())
                menu.name = "failed-download-menu-" + appearance
                menu.lifetime = .keepAlways
                add(menu)
                action.tap()
            } else {
                source.tap()
            }
            let visibleBrowser = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !failedRow.exists && !downloadSection.exists && !episodesDownloads.exists
                    && originalHeading.exists && link.isHittable
            }, object: nil)
            await fulfillment(of: [visibleBrowser], timeout: 12)
        }

        app.open(try XCTUnwrap(URL(string: "soulo://downloads")))
        await expectSourcePageAfterClosingDownloads(viaMenu: true)

        detailsLink.tap()
        XCTAssertTrue(detailHeading.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["browser.more"].firstMatch.tap()
        let library = app.buttons["browser.moreMenu.library"].firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 5), app.debugDescription)
        library.tap()
        XCTAssertTrue(downloadSection.waitForExistence(timeout: 5), app.debugDescription)
        downloadSection.tap()
        await expectSourcePageAfterClosingDownloads()

        detailsLink.tap()
        let episodeDock = app.buttons["Episodes"].firstMatch
        XCTAssertTrue(episodeDock.waitForExistence(timeout: 15), app.debugDescription)
        episodeDock.tap()
        XCTAssertTrue(episodesDownloads.waitForExistence(timeout: 5), app.debugDescription)
        episodesDownloads.tap()
        await expectSourcePageAfterClosingDownloads()

        recovered.withLock { $0 = true }
        app.open(try XCTUnwrap(URL(string: "soulo://downloads")))
        XCTAssertTrue(failedRow.waitForExistence(timeout: 8))
        let retry = app.buttons["downloads.retry." + failedRow.identifier.dropFirst(failurePrefix.count)]
        failedRow.press(forDuration: 0.7)
        XCTAssertTrue(retry.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(["Retry Download", "重试下载"].contains(retry.label), retry.label)
        retry.tap()
        let completed = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "downloads.open.", name))
        XCTAssertTrue(completed.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(completed.count, 1)
        XCTAssertFalse(failedRow.exists)
        completed.firstMatch.press(forDuration: 0.65)
        XCTAssertTrue(copyAction.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloads.retry.")).firstMatch.exists)
        let finishedMenu = XCTAttachment(screenshot: app.screenshot())
        finishedMenu.name = "finished-download-menu-" + appearance
        finishedMenu.lifetime = .keepAlways
        add(finishedMenu)
    }

    @MainActor
    func testDownloadActivityContinuesOnHomeScreenAndReopensDownloads() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_DOWNLOAD_ACTIVITY_VISUAL_QA"] == "1",
                          "Requires an iPhone simulator with Dynamic Island")
        continueAfterFailure = false
        let sample = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let name = "Activity-QA-\(UUID().uuidString).mp4"
        let path = "/" + name
        let server = try DownloadPlaybackHTTPFixture(files: [path: Data(contentsOf: sample)], slowChunkSize: 512)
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

        // Cover Sheet uses the same Live Activity configuration as the lock screen.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.002))
        let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.72))
        top.press(forDuration: 0.05, thenDragTo: middle)
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "允许"])).firstMatch
        if allow.waitForExistence(timeout: 2) { allow.tap() }
        let card = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        card.name = "Download Live Activity on the Lock Screen"
        card.lifetime = .keepAlways
        add(card)

        XCTAssertFalse(server.completedResponsePaths.contains(path))
        server.releaseDownloads()
        let deadline = ContinuousClock.now + .seconds(15)
        while !server.completedResponsePaths.contains(path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(server.completedResponsePaths.contains(path))
        XCTAssertTrue([.runningBackground, .runningBackgroundSuspended].contains(app.state))

        XCUIDevice.shared.press(.home)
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
        let video = try await longVideoFixtureData()
        let name = "PiP-entry-\(UUID()).mp4"
        let server = try DownloadPlaybackHTTPFixture(files: ["/" + name: video])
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
                // The overlay may auto-hide between reading the label and tapping it.
                if !play.exists || play.label == "Pause" {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.38)).doubleTap()
                }
                try await wait("Video paused before the PiP handoff: \(engine)") { play.exists && play.label == "Play" }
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
                    let options = app.buttons["media.fullscreen.options"]
                    let fullscreen = options.exists
                    if fullscreen {
                        XCTAssertFalse(app.buttons["media.fullscreen.original-page"].exists)
                    }
                    if !fullscreen && play.label == "Play" { play.tap() }
                    let menuOpenedAt = Date()
                    (fullscreen ? options : app.buttons["media.options"]).tap()
                    let button = app.buttons["media.picture-in-picture"]
                    try await wait("Video menu PiP must be enabled: \(engine)") { button.exists && button.isEnabled }
                    XCTAssertLessThan(Date().timeIntervalSince(menuOpenedAt), 5, "Playback updates must not continually rebuild the open menu")
                    button.tap()
                    // Fullscreen PiP already dismisses the player. A second
                    // navigation back would dismiss the library as well.
                    if !fullscreen { app.navigationBars.buttons.firstMatch.tap() }
                    let files = app.buttons["library.section.files"]
                    XCTAssertTrue(files.waitForExistence(timeout: 10))
                    files.tap()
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
        try await verifyMP4MiniPlayer(timelineOnly: false)
    }

    @MainActor
    func testMP4MiniPlayerTimelineSeeksWithoutMovingWindow() async throws {
        try await verifyMP4MiniPlayer(timelineOnly: true)
    }

    @MainActor
    private func verifyMP4MiniPlayer(timelineOnly: Bool) async throws {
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
            app.open(try XCTUnwrap(URL(string: "soulo://\(section)")))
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
            try await pauseWithVideoGesture()
            let beforeBackground = seconds()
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
            let preview = app.buttons["Expand player"].firstMatch
            let dockArrow = app.buttons["Hide at screen edge"].firstMatch
            let resize = app.buttons.matching(NSPredicate(format: "label IN %@", ["Enlarge video window", "Shrink video window"])).firstMatch
            let miniClose = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "media.mini-player", "Close")).firstMatch
            let miniTimeline = app.sliders["media.mini.timeline"]
            let floatingFullscreen = app.buttons["media.mini.fullscreen"]
            let compactHeight = preview.frame.height
            XCTAssertFalse(miniTimeline.exists)
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "media.mini-player", name)).firstMatch.exists)
            XCTAssertTrue(resize.isHittable)
            XCTAssertTrue(dockArrow.isHittable)
            XCTAssertEqual(app.frame.maxX - miniClose.frame.maxX, 4, accuracy: 2)
            XCTAssertEqual(resize.frame.minX - preview.frame.maxX, 4, accuracy: 2)
            let compactShot = XCTAttachment(screenshot: app.screenshot())
            compactShot.name = "Compact mini-player · " + engine
            compactShot.lifetime = .keepAlways; add(compactShot)
            let originalArrow = dockArrow.frame
            dockArrow.tap()
            try await waitFor("Tapping the arrow hides the compact player: " + engine) {
                guard !resize.exists, preview.exists else { return false }
                let frame = preview.frame
                return abs(frame.maxX - app.frame.maxX) < 1 && abs(frame.width - originalArrow.width) < 1
            }
            let edgeTab = preview.frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: edgeTab.midX - app.frame.minX, dy: edgeTab.midY - app.frame.minY)).tap()
            try await waitFor("Tapping the edge tab restores the compact player: " + engine) {
                resize.exists && dockArrow.exists && abs(dockArrow.frame.minX - originalArrow.minX) < 1
            }
            let pictureFrame = app.otherElements.matching(NSPredicate(format: "identifier IN %@",
                ["media.mini.video", "media.mini-player"])).firstMatch
            func enlarge() async throws {
                resize.tap()
                try await waitFor("The enlarged window places the timeline inside the video: " + engine) {
                    guard resize.label == "Shrink video window", floatingFullscreen.exists,
                          miniTimeline.exists, miniTimeline.isEnabled else { return false }
                    return floatingFullscreen.frame.maxY < miniTimeline.frame.minY
                        && abs(resize.frame.midY - floatingFullscreen.frame.midY) < 1
                        && resize.frame.maxX <= floatingFullscreen.frame.minX + 1
                        && !dockArrow.exists && pictureFrame.exists
                        && abs(pictureFrame.frame.width - app.frame.width) < 1
                }
            }
            try await enlarge()
            XCTAssertFalse(slider.exists)
            let enlargedShot = XCTAttachment(screenshot: app.screenshot())
            enlargedShot.name = "Enlarged mini-player · " + engine
            enlargedShot.lifetime = .keepAlways; add(enlargedShot)
            if !timelineOnly, duration >= 32 {
                func miniControl(_ label: String) -> XCUIElement {
                    app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "media.mini.play", label)).firstMatch
                }
                miniControl("Play").tap()
                XCTAssertTrue(miniControl("Pause").waitForExistence(timeout: 5))
                XCUIDevice.shared.press(.home)
                XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
                try await Task.sleep(for: .seconds(7))
                app.activate()
                if !miniControl("Pause").exists {
                    pictureFrame.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.48)).tap()
                }
                XCTAssertTrue(miniControl("Pause").waitForExistence(timeout: 5))
                miniControl("Pause").tap()
            }
            resize.tap()
            try await waitFor("Video window shrinks to its original preview: " + engine) {
                resize.label == "Enlarge video window" && preview.exists && preview.frame.height <= compactHeight + 1
                    && !miniTimeline.exists
            }
            preview.tap()
            XCTAssertTrue(slider.waitForExistence(timeout: 10), "Tapping the MP4 thumbnail must reopen the player: \(engine); \(app.debugDescription)")
            try await pauseWithVideoGesture()
            if !timelineOnly, duration >= 32 {
                XCTAssertGreaterThan(seconds() - beforeBackground, 5.5, "Mini-player playback must advance while the app is in the background: " + engine)
            }
            if !timelineOnly {
                slider.coordinate(withNormalizedOffset: CGVector(dx: startPoint, dy: 0.5)).tap()
                try await waitFor("Seek to the beginning: " + engine) { seconds() <= max(1, duration * 0.02) }
                // Exercise actual touch tracking, including a drag that starts away from the thumb.
                slider.coordinate(withNormalizedOffset: CGVector(dx: startPoint, dy: 0.5)).press(forDuration: 0.05,
                    thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
                try await waitFor("Drag the thumb: " + engine) { seconds() >= duration * 0.5 }
                slider.coordinate(withNormalizedOffset: CGVector(dx: startPoint, dy: 0.5)).tap()
                try await waitFor("Seek back to the beginning: " + engine) { seconds() <= max(1, duration * 0.02) }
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
            }
            XCTAssertTrue(close.waitForExistence(timeout: 5)); close.tap()
            app.buttons["library.section.downloads"].tap()
            XCTAssertTrue(mini.waitForExistence(timeout: 5))
            let originalY = preview.frame.midY
            let dragDistance: CGFloat = 72
            let compactCenter = (dockArrow.frame.minX + app.frame.maxX) / 2
            let dragHandle = dockArrow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let dragEnd = dragHandle.withOffset(CGVector(dx: app.frame.midX - compactCenter - 32, dy: -dragDistance))
            dragHandle.press(forDuration: 0.15, thenDragTo: dragEnd)
            try await waitFor("Dragging the arrow moves the mini-player to the opposite edge: " + engine) {
                preview.exists && dockArrow.exists && abs(dockArrow.frame.minX - app.frame.minX) < 1
                    && abs(preview.frame.midY - (originalY - dragDistance)) < 1
            }
            try await enlarge()
            if timelineOnly {
                let video = pictureFrame
                XCTAssertEqual(app.buttons["media.mini.play"].label, "Play")
                let handle = video.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let above = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
                    .withOffset(CGVector(dx: 0, dy: 80))
                handle.press(forDuration: 0.1, thenDragTo: above)
                try await waitFor("Enlarged player can reach the screen top: " + engine) {
                    video.exists && abs(video.frame.minY - app.frame.minY) < 3
                }
                XCTAssertGreaterThanOrEqual(floatingFullscreen.frame.minY, app.frame.minY + 4)
                XCTAssertEqual(floatingFullscreen.frame.midY, resize.frame.midY, accuracy: 1)
                XCTAssertEqual(app.buttons["media.mini.play"].label, "Play", "Moving the video must not toggle playback")
                XCTAssertEqual(video.frame.minX, app.frame.minX, accuracy: 1)
                XCTAssertEqual(video.frame.maxX, app.frame.maxX, accuracy: 1)
                XCTAssertEqual(app.buttons["media.mini.close"].frame.midY, resize.frame.midY, accuracy: 1)
                let topShot = XCTAttachment(screenshot: app.screenshot())
                topShot.name = "Top mini-player " + engine
                topShot.lifetime = .keepAlways; add(topShot)
                // Verify the actual control action with the video under the status bar.
                let box = resize.frame
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: box.midX - app.frame.minX, dy: box.midY - app.frame.minY)).tap()
                XCTAssertTrue(preview.waitForExistence(timeout: 5))
                try await enlarge()
                let picture = video.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.56))
                picture.press(forDuration: 0.1, thenDragTo: picture.withOffset(CGVector(dx: 0, dy: 64)))
                try await waitFor("Dragging the picture can move it back down: " + engine) {
                    abs(video.frame.minY - app.frame.minY - 64) < 4
                }
            }
            let beforeMiniSeek = resize.frame
            let targetFraction = engine == "system" ? 0.67 : 0.43
            miniTimeline.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.73)).press(forDuration: 0.05,
                thenDragTo: miniTimeline.coordinate(withNormalizedOffset: CGVector(dx: targetFraction, dy: 0.73)))
            let afterMiniSeek = resize.frame
            XCTAssertEqual(afterMiniSeek.midX, beforeMiniSeek.midX, accuracy: 1, "Scrubbing must not move the floating window horizontally")
            XCTAssertEqual(afterMiniSeek.midY, beforeMiniSeek.midY, accuracy: 1, "Scrubbing must not move the floating window vertically")
            floatingFullscreen.tap()
            XCTAssertTrue(slider.waitForExistence(timeout: 10), "The Downloads section must also consume expansion: \(engine)")
            try await waitFor("Playback keeps the position picked in the mini-player: " + engine) {
                abs(seconds() / duration - targetFraction) < 0.12
            }
            if timelineOnly {
                let supported = await SouloUITestApplication.supportsVideoCaptions
                app.buttons["media.fullscreen.options"].tap()
                let captions = app.buttons["media.fullscreen.captions"]
                if !supported {
                    XCTAssertTrue(app.buttons["media.fullscreen.settings"].waitForExistence(timeout: 5))
                    XCTAssertFalse(captions.exists)
                    app.terminate()
                    continue
                }
                XCTAssertTrue(captions.waitForExistence(timeout: 5))
                let menuShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                menuShot.name = "Caption menu " + engine
                menuShot.lifetime = .keepAlways; add(menuShot)
                captions.tap()
                let cancel = app.buttons["media.captions.close"]
                XCTAssertTrue(cancel.waitForExistence(timeout: 5))
                try await waitFor("Offer locally supported caption languages") {
                    app.buttons["media.captions.generate"].exists
                }
                let settingsShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                settingsShot.name = "Caption settings " + engine
                settingsShot.lifetime = .keepAlways; add(settingsShot)
                cancel.tap()
                XCTAssertTrue(slider.waitForExistence(timeout: 5))
            }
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
        let converted = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "downloads.open.", convertedName + ",")).firstMatch
        XCTAssertTrue(converted.waitForExistence(timeout: 20), app.debugDescription)
        let share = app.otherElements["ActivityListView"].firstMatch
        XCTAssertFalse(share.exists, "A completed export should not interrupt the user with a share sheet")
        let shareButton = app.buttons[converted.identifier.replacingOccurrences(of: "downloads.open.", with: "downloads.share.")]
        XCTAssertTrue(shareButton.waitForExistence(timeout: 5), app.debugDescription)
        shareButton.tap()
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
    func testLongHLSExportShowsInlineProgressAndSurvivesLeavingApp() async throws {
        continueAfterFailure = false
        guard let name = ProcessInfo.processInfo.environment["SOULO_QA_HLS_FILES_SAMPLE"] else {
            throw XCTSkip("Prepare a completed, long HLS download")
        }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light"]
        app.launch()
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://downloads")))
        func file(_ fileExtension: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
                                            "downloads.open.", name, "." + fileExtension)).firstMatch
        }
        let source = file("hls")
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        let menu = app.buttons[source.identifier.replacingOccurrences(of: "downloads.open.", with: "downloads.export.")]
        menu.tap()
        let export = app.buttons["Export MP4"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        export.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "video.export.cancel")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(cancel.frame.midY, source.frame.midY)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "HLS export progress under source file"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        app.activate()
        XCTAssertTrue(file("mp4").waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(source.exists)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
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
    func testPlaybackHistoryOpensAndReplaysFromFullscreen() async throws {
        continueAfterFailure = false
        let title = "Public trailer " + UUID().uuidString.prefix(8)
        let html = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <title>\(title)</title>
        <video id='clip' src='https://media.w3.org/2010/05/sintel/trailer.mp4' controls playsinline style='width:100%'></video>
        <button onclick='document.getElementById("clip").play()'>Play trailer</button>
        """
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_VIDEO_HISTORY_QA"] == "1", "Opt-in public video stream")
        let server = try DownloadPlaybackHTTPFixture(files: ["/history.html": Data(html.utf8)])
        let root = try await server.start(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-video.showsWebTools", "YES",
            "-soulo_primary_browser_window_id", UUID().uuidString, "-is_incognito", "NO", "-icloud_sync_enabled", "NO",
            "-review.requestedOnce", "YES", "-restore_last_page_on_launch", "NO", "-ad_block_enabled", "NO",
            "-video.history.recordsInline", "NO"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        route.queryItems = [.init(name: "url", value: root.appendingPathComponent("history.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))

        let start = app.webViews.buttons["Play trailer"]
        let tools = app.webViews.buttons["Video tools"].firstMatch
        let fullscreen = app.webViews.buttons["Fullscreen"].firstMatch
        let history = app.buttons["media.file.history"]
        let canvas = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35))
        let close = app.buttons["media.mkv.fullscreen.close"]
        func openWebPlayer() async {
            XCTAssertTrue(start.waitForExistence(timeout: 15)); start.tap()
            XCTAssertTrue(tools.waitForExistence(timeout: 15)); tools.tap()
            if !fullscreen.waitForExistence(timeout: 3) { tools.tap() }
            XCTAssertTrue(fullscreen.waitForExistence(timeout: 5)); fullscreen.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 15))
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.width > app.frame.height
            }, object: nil)], timeout: 10)
        }
        func openHistory() {
            if !history.exists { canvas.tap() }
            // Pause before querying the drawer. The iOS 27 simulator can wait
            // for a playing video to go idle while its controls auto-hide.
            let transport = app.buttons["media.mkv.play"]
            if transport.exists, transport.label == "Pause" { canvas.doubleTap() }
            if !history.exists { canvas.tap() }
            XCTAssertTrue(history.isHittable, app.debugDescription)
            history.tap()
        }
        await openWebPlayer()
        let elapsed = app.staticTexts["media.mkv.timeline.elapsed"]
        if !elapsed.exists { canvas.tap() }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            elapsed.exists && elapsed.label != "0:00" && !elapsed.label.isEmpty
        }, object: nil)], timeout: 8)
        openHistory()
        let filter = app.textFields["media.history.search"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        let trailer = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
            "media.history.item", String(title))).firstMatch
        XCTAssertTrue(trailer.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["media.history.close"].isHittable)
        let drawer = app.descendants(matching: .any)["media.history.drawer"].firstMatch
        XCTAssertTrue(drawer.exists)
        XCTAssertEqual(drawer.frame.minX, app.frame.minX, accuracy: 2)
        if app.frame.width > app.frame.height {
            XCTAssertLessThan(drawer.frame.maxX, app.frame.midX + 2)
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Playback history from the video player"; shot.lifetime = .keepAlways; add(shot)
        let rowFrame = trailer.frame
        let openPage = app.buttons.matching(identifier: "media.history.open-original").allElementsBoundByIndex
            .first { abs($0.frame.midY - rowFrame.midY) < 5 }
        let sourceRequests = server.receivedRequests.filter { $0.path == "/history.html" }.count
        try XCTUnwrap(openPage, app.debugDescription).tap()
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            start.isHittable && server.receivedRequests.filter { $0.path == "/history.html" }.count > sourceRequests
        }, object: nil)], timeout: 15)

        await openWebPlayer()
        openHistory()
        XCTAssertTrue(trailer.waitForExistence(timeout: 5))
        trailer.tap()
        XCTAssertTrue(filter.waitForNonExistence(timeout: 5))
        XCTAssertTrue(close.waitForExistence(timeout: 15), app.debugDescription)
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)], timeout: 10)
    }

    @MainActor
    func testClearPlaybackHistoryWithAnActiveSearch() async throws {
        continueAfterFailure = false
        let clip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let titles = ["History Sample Alpha", "History Sample Bravo"]
        var files = ["/clip.mp4": try Data(contentsOf: clip)]
        for (index, title) in titles.enumerated() {
            files["/watch-\(index).html"] = Data("""
                <title>\(title)</title>
                <video id="clip" src="/clip.mp4" controls playsinline loop></video>
                <button onclick="document.getElementById('clip').play()">Play sample</button>
                """.utf8)
        }
        let server = try DownloadPlaybackHTTPFixture(files: files)
        let root = try await server.start()
        defer { server.stop() }

        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "zh-Hans", "-privacy_https_upgrade_enabled", "NO", "-is_incognito", "NO",
            "-icloud_sync_enabled", "NO", "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES",
            "-ad_block_enabled", "NO", "-video.history.recordsInline", "YES"]
        app.launch()
        defer { app.terminate() }
        let history = try XCTUnwrap(URL(string: "soulo://playback-history"))
        let home = try XCTUnwrap(URL(string: "soulo://home"))
        let clear = app.buttons["media.history.clear-all"]
        app.open(history)
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        XCTAssertEqual(app.switches["media.history.record-inline"].label, "记录网页内非全屏播放")
        XCTAssertFalse(clear.isEnabled, "This test requires a simulator with empty playback history.")

        for index in titles.indices {
            app.open(home)
            var route = URLComponents()
            route.scheme = "soulo"
            route.host = "open"
            route.queryItems = [.init(name: "url", value: root.appendingPathComponent("watch-\(index).html").absoluteString)]
            app.open(try XCTUnwrap(route.url))
            let play = app.webViews.buttons["Play sample"]
            XCTAssertTrue(play.waitForExistence(timeout: 15))
            play.tap()
            try await Task.sleep(for: .seconds(2))
        }
        app.open(home)
        app.open(history)
        let rows = app.buttons.matching(identifier: "media.history.item")
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 10))
        let playlist = app.buttons["media.playlist.open"]
        playlist.tap()
        XCTAssertTrue(app.buttons["media.playlist.item.1"].waitForExistence(timeout: 5))
        app.buttons["media.playlist.cancel"].tap()
        let search = app.textFields["media.history.search"]
        search.tap()
        search.typeText("Alpha")
        XCTAssertTrue(rows.element(boundBy: 1).waitForNonExistence(timeout: 5))

        playlist.tap()
        let match = app.buttons["media.playlist.item.0"]
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        XCTAssertTrue(match.label.contains("Alpha"))
        XCTAssertFalse(app.buttons["media.playlist.item.1"].exists)
        app.buttons["media.playlist.cancel"].tap()

        clear.tap()
        let confirmation = app.alerts["清除全部播放历史"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        let confirmationScreenshot = XCTAttachment(screenshot: app.screenshot())
        confirmationScreenshot.name = "clear-all-playback-history-confirmation"
        confirmationScreenshot.lifetime = .keepAlways
        add(confirmationScreenshot)
        confirmation.buttons["取消"].tap()
        XCTAssertTrue(rows.firstMatch.exists)

        clear.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["清除全部"].tap()
        XCTAssertTrue(app.staticTexts["暂无播放记录"].waitForExistence(timeout: 5))
        XCTAssertFalse(clear.isEnabled)
        XCTAssertFalse(rows.firstMatch.exists)
        let emptyScreenshot = XCTAttachment(screenshot: app.screenshot())
        emptyScreenshot.name = "playback-history-empty-illustration"
        emptyScreenshot.lifetime = .keepAlways
        add(emptyScreenshot)
    }

    @MainActor
    func testPlaybackHistoryOpensFromDirectLinkAndBottomToolbars() async throws {
        continueAfterFailure = false
        let site = try DownloadPlaybackHTTPFixture(files: ["/index.html": Data("<button>Toolbar fixture</button>".utf8)])
        let page = try await site.start().appendingPathComponent("index.html")
        defer { site.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        let launchArguments = ["-app_language", "en-US", "-icloud_sync_enabled", "NO", "-is_incognito", "NO",
            "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES", "-privacy_https_upgrade_enabled", "NO",
            "-home_toolbar_actions", "(playbackHistory)", "-browser_toolbar_actions", "(home,back,playbackHistory,more)",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO"]
        app.launchArguments = launchArguments + ["-browser_more_menu_actions", "(library)"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }

        let home = try XCTUnwrap(URL(string: "soulo://home"))
        let playback = app.textFields["media.history.search"]
        let webpage = app.textFields["history.search"]
        app.open(try XCTUnwrap(URL(string: "soulo://playback-history")))
        XCTAssertTrue(playback.waitForExistence(timeout: 8), app.debugDescription)
        let controls = XCTAttachment(screenshot: app.screenshot())
        controls.name = "Playback history search and recording"; controls.lifetime = .keepAlways; add(controls)

        app.open(try XCTUnwrap(URL(string: "soulo://history")))
        XCTAssertTrue(webpage.waitForExistence(timeout: 8))
        XCTAssertFalse(playback.isHittable)

        app.open(home)
        let homeAction = app.buttons["home.toolbar.0"]
        XCTAssertTrue(homeAction.waitForExistence(timeout: 8), app.debugDescription)
        homeAction.tap()
        XCTAssertTrue(playback.waitForExistence(timeout: 8))
        app.open(home)

        var link = try XCTUnwrap(URLComponents(string: "soulo://open"))
        link.queryItems = [.init(name: "url", value: page.absoluteString)]
        app.open(try XCTUnwrap(link.url))
        let content = app.webViews.buttons["Toolbar fixture"].firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 10))
        let browserAction = app.buttons["browser.action.playbackHistory"].firstMatch
        XCTAssertTrue(browserAction.waitForExistence(timeout: 8), app.debugDescription)
        browserAction.tap()
        XCTAssertTrue(playback.waitForExistence(timeout: 8))

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(content.waitForExistence(timeout: 8))
        let more = app.buttons["browser.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let moreAction = app.buttons["browser.moreMenu.playbackHistory"].firstMatch
        XCTAssertTrue(app.buttons["browser.moreMenu.library"].waitForExistence(timeout: 5))
        XCTAssertFalse(moreAction.exists)

        app.terminate()
        app.launchArguments = launchArguments + ["-browser_more_menu_actions", "(library,playbackHistory)"]
        app.launch()
        app.open(try XCTUnwrap(link.url))
        XCTAssertTrue(content.waitForExistence(timeout: 10))
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        XCTAssertTrue(moreAction.waitForExistence(timeout: 5))
        moreAction.tap()
        XCTAssertTrue(playback.waitForExistence(timeout: 8))
    }

    @MainActor
    func testCustomLandingPlaybackHistoryActions() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_CUSTOM_HISTORY_QA"] == "1",
                          "Requires home and new-tab fixtures with Playback History buttons")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "zh-Hans", "-icloud_sync_enabled", "NO", "-restore_last_page_on_launch", "NO",
                               "-review.requestedOnce", "YES", "-is_incognito", "NO"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }

        let playback = app.textFields["media.history.search"]
        let homeAction = app.webViews.buttons["首页播放历史测试"].firstMatch
        XCTAssertTrue(homeAction.waitForExistence(timeout: 8), app.debugDescription)
        homeAction.tap()
        XCTAssertTrue(playback.waitForExistence(timeout: 8), app.debugDescription)

        app.open(try XCTUnwrap(URL(string: "soulo://widget/newTab")))
        let newTabAction = app.webViews.buttons["新标签页播放历史测试"].firstMatch
        XCTAssertTrue(newTabAction.waitForExistence(timeout: 10), app.debugDescription)
        newTabAction.tap()
        XCTAssertTrue(playback.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testPlaybackHistoryRefreshesExpiredURLWithoutOpeningWebPage() async throws {
        continueAfterFailure = false
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let title = "Signed history " + UUID().uuidString.prefix(8)
        let html = """
        <meta name='viewport' content='width=device-width,initial-scale=1'><title>\(title)</title>
        <video id='clip' src='/clip.mp4?token=old' controls playsinline loop style='width:100%'></video>
        <button onclick='clip.play()'>Play signed video</button>
        <p id='progress'>Waiting</p>
        <script>
        clip.addEventListener('error', () => {
            if (clip.src.includes('token=old')) clip.src = '/clip.mp4?token=fresh';
        });
        clip.addEventListener('timeupdate', () => {
            if (clip.currentTime > 1.5) progress.textContent = 'Video played';
        });
        </script>
        """
        let expired = OSAllocatedUnfairLock(initialState: false)
        let site = try DownloadPlaybackHTTPFixture(files: ["/watch.html": Data(html.utf8), "/clip.mp4": Data(contentsOf: file)],
            errorResponse: { request in
                request.target == "/clip.mp4?token=old" && expired.withLock { $0 } ? 403 : nil
            })
        let page = try await site.start().appendingPathComponent("watch.html")
        site.releaseDownloads()
        defer { site.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-is_incognito", "NO",
            "-icloud_sync_enabled", "NO", "-restore_last_page_on_launch", "NO", "-ad_block_enabled", "NO",
            "-video.history.recordsInline", "YES"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        var route = try XCTUnwrap(URLComponents(string: "soulo://open"))
        route.queryItems = [.init(name: "url", value: page.absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let start = app.webViews.buttons["Play signed video"]
        XCTAssertTrue(start.waitForExistence(timeout: 12)); start.tap()
        XCTAssertTrue(app.webViews.staticTexts["Video played"].waitForExistence(timeout: 8))
        app.open(try XCTUnwrap(URL(string: "soulo://playback-history")))

        let records = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
            "media.history.item", String(title)))
        let row = records.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.press(forDuration: 1)
        let copyM3U = app.buttons["media.history.copy-m3u"].firstMatch
        XCTAssertTrue(copyM3U.waitForExistence(timeout: 4))
        XCTAssertEqual(copyM3U.label, "Copy M3U")
        copyM3U.tap()
        XCTAssertTrue(copyM3U.waitForNonExistence(timeout: 4))
        let pageRequests = site.receivedRequests.filter { $0.path == "/watch.html" }.count
        expired.withLock { $0 = true }
        row.tap()
        let timeline = app.sliders["media.mkv.timeline"].firstMatch
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            site.receivedRequests.filter { $0.path == "/watch.html" }.count > pageRequests
                && site.receivedRequests.contains { $0.target == "/clip.mp4?token=fresh" && $0.headers["range"] != nil }
                && timeline.isEnabled
        }, object: nil)], timeout: 30)
        XCTAssertFalse(start.isHittable)
        XCTAssertFalse(app.buttons["media.history.error.open-original"].isHittable)
        let close = app.buttons["media.mkv.fullscreen.close"]
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 5)); close.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertEqual(records.count, 1)
    }

    @MainActor
    func testExpiredPlaybackHistoryLinkOffersItsOriginalPage() async throws {
        continueAfterFailure = false
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let expired = OSAllocatedUnfairLock(initialState: false)
        let delayRetry = OSAllocatedUnfairLock(initialState: false)
        let media = try DownloadPlaybackHTTPFixture(files: ["/short.mp4": Data(contentsOf: video)],
            slowChunkSize: 64 * 1024, errorResponse: { _ in expired.withLock { $0 } ? 403 : nil },
            holdRequest: { _ in delayRetry.withLock { $0 } })
        let mediaRoot = try await media.start()
        defer { media.stop() }
        let title = "Expired trailer " + UUID().uuidString.prefix(8)
        let html = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <title>\(title)</title>
        <video id='clip' src='\(mediaRoot.appendingPathComponent("short.mp4").absoluteString)' controls playsinline loop style='width:100%'></video>
        <button onclick='document.getElementById("clip").play()'>Play expired-link fixture</button>
        """
        let site = try DownloadPlaybackHTTPFixture(files: ["/watch.html": Data(html.utf8),
            "/other.html": Data("<title>Different page</title><button>Unrelated page</button>".utf8)])
        let siteRoot = try await site.start()
        let page = siteRoot.appendingPathComponent("watch.html")
        defer { site.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "zh-Hans", "-privacy_https_upgrade_enabled", "NO", "-is_incognito", "NO",
            "-icloud_sync_enabled", "NO", "-restore_last_page_on_launch", "NO", "-ad_block_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
            "-browser_toolbar_actions", "(home,back,address,more)", "-browser_more_menu_actions", "(library)"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let picker = app.segmentedControls["library.history.kind"]
        let recordInline = app.switches["media.history.record-inline"]
        let inlineSwitchControl = recordInline.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
        let homeURL = try XCTUnwrap(URL(string: "soulo://home"))
        app.open(try XCTUnwrap(URL(string: "soulo://history")))
        XCTAssertTrue(picker.waitForExistence(timeout: 10)); picker.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(recordInline.waitForExistence(timeout: 5))
        if recordInline.value as? String == "1" { inlineSwitchControl.tap() }
        XCTAssertEqual(recordInline.value as? String, "0")
        app.open(homeURL)

        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        let start = app.webViews.buttons["Play expired-link fixture"]
        func playInlineThenLeave() async throws {
            route.queryItems = [.init(name: "url", value: page.absoluteString)]
            app.open(try XCTUnwrap(route.url))
            XCTAssertTrue(start.waitForExistence(timeout: 15)); start.tap()
            try await Task.sleep(for: .seconds(2))
            route.queryItems = [.init(name: "url", value: siteRoot.appendingPathComponent("other.html").absoluteString)]
            app.open(try XCTUnwrap(route.url))
            XCTAssertTrue(app.webViews.buttons["Unrelated page"].waitForExistence(timeout: 10))
        }
        func openPlaybackHistory() {
            let more = app.buttons["browser.more"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 5)); more.tap()
            let library = app.buttons["browser.moreMenu.library"].firstMatch
            XCTAssertTrue(library.waitForExistence(timeout: 5)); library.tap()
            let history = app.buttons["library.section.history"]
            XCTAssertTrue(history.waitForExistence(timeout: 5)); history.tap()
            XCTAssertTrue(picker.waitForExistence(timeout: 5)); picker.buttons.element(boundBy: 1).tap()
        }
        func sourcePageRequestCount() -> Int {
            site.receivedRequests.filter { $0.path == "/watch.html" && $0.method == "GET" }.count
        }
        let record = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
            "media.history.item", String(title))).firstMatch
        try await playInlineThenLeave()
        openPlaybackHistory()
        XCTAssertTrue(recordInline.waitForExistence(timeout: 5))
        XCTAssertFalse(record.exists)
        inlineSwitchControl.tap()
        XCTAssertEqual(recordInline.value as? String, "1")
        app.open(homeURL)
        try await playInlineThenLeave()
        openPlaybackHistory()
        XCTAssertTrue(record.waitForExistence(timeout: 8))
        let originalInRow = app.buttons.matching(identifier: "media.history.open-original").allElementsBoundByIndex
            .first { abs($0.frame.midY - record.frame.midY) < 5 }
        XCTAssertEqual(record.frame.minX - picker.frame.minX,
                       picker.frame.maxX - (try XCTUnwrap(originalInRow).frame.maxX), accuracy: 1)
        let historyShot = XCTAttachment(screenshot: app.screenshot())
        historyShot.name = "Library playback history margins"; historyShot.lifetime = .keepAlways; add(historyShot)
        let previousRequests = sourcePageRequestCount()
        try XCTUnwrap(originalInRow).tap()
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !picker.exists && start.isHittable && sourcePageRequestCount() > previousRequests
        }, object: nil)], timeout: 15)

        openPlaybackHistory()
        XCTAssertTrue(record.waitForExistence(timeout: 8))
        let requestsBeforeReplay = sourcePageRequestCount()
        expired.withLock { $0 = true }
        record.tap()

        let original = app.buttons["media.history.error.open-original"].firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 35), app.debugDescription)
        XCTAssertGreaterThan(sourcePageRequestCount(), requestsBeforeReplay)
        let retry = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ".status.retry")).firstMatch
        XCTAssertTrue(retry.isHittable)
        XCTAssertEqual(original.frame.midY, retry.frame.midY, accuracy: 2)
        XCTAssertEqual(original.frame.union(retry.frame).midX, app.frame.midX, accuracy: 5)
        XCTAssertFalse(app.buttons["media.mkv.play"].isHittable)
        let recoveryShot = XCTAttachment(screenshot: app.screenshot())
        recoveryShot.name = "Playback failure recovery notice"; recoveryShot.lifetime = .keepAlways; add(recoveryShot)

        let requestsBeforeRetry = media.receivedRequests.count
        let pageRequestsBeforeRetry = sourcePageRequestCount()
        retry.tap()
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            media.receivedRequests.count > requestsBeforeRetry && original.isHittable
        }, object: nil)], timeout: 15)
        XCTAssertEqual(sourcePageRequestCount(), pageRequestsBeforeRetry)

        let requestsBeforeRecovery = sourcePageRequestCount()
        original.tap()
        XCTAssertTrue(original.waitForNonExistence(timeout: 10))
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !picker.exists && start.isHittable && sourcePageRequestCount() > requestsBeforeRecovery
        }, object: nil)], timeout: 15)

        openPlaybackHistory()
        XCTAssertTrue(record.waitForExistence(timeout: 8)); record.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 35))
        let pageRequestsBeforeSuccessfulRetry = sourcePageRequestCount()
        delayRetry.withLock { $0 = true }
        expired.withLock { $0 = false }
        retry.tap()
        let retrying = app.descendants(matching: .any)["media.history.retrying"].firstMatch
        XCTAssertTrue(retrying.waitForExistence(timeout: 4))
        XCTAssertFalse(retry.isHittable)
        let retryShot = XCTAttachment(screenshot: app.screenshot())
        retryShot.name = "Playback history retry loading"; retryShot.lifetime = .keepAlways; add(retryShot)
        media.releaseDownloads()
        let timeline = app.sliders["media.mkv.timeline"].firstMatch
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !retrying.exists && timeline.isEnabled && !original.isHittable
        }, object: nil)], timeout: 20)
        XCTAssertEqual(sourcePageRequestCount(), pageRequestsBeforeSuccessfulRetry)
    }

    @MainActor
    func testWebVideoPreparationCoversThePage() async throws {
        try await verifyWebVideoPreparation(preloadSize: false)
    }

    @MainActor
    func testKnownLandscapeWebVideoRotatesWhileLoading() async throws {
        try await verifyWebVideoPreparation(preloadSize: true)
    }

    @MainActor
    private func verifyWebVideoPreparation(preloadSize: Bool) async throws {
        continueAfterFailure = false
        let video = try await longVideoFixtureData()
        let html = """
        <meta name='viewport' content='width=device-width,initial-scale=1'><title>Browser loading fixture</title>
        <body style='background:#fff;color:#000'>
        <h1>Browser loading fixture</h1>
        <video id='clip' src='/clip.mp4' controls playsinline preload='none' style='width:100%;height:200px'
            onloadedmetadata="aspect.textContent = 'Video size ready'"></video>
        <button onclick="clip.preload = 'metadata'; clip.load()">Load video size</button>
        <p id='aspect'>Waiting for video size</p>
        </body>
        """
        let holdVideo = OSAllocatedUnfairLock(initialState: !preloadSize)
        let server = try DownloadPlaybackHTTPFixture(files: ["/page.html": Data(html.utf8), "/clip.mp4": video],
            holdRequest: { request in
                request.path == "/clip.mp4" && holdVideo.withLock { $0 }
                    && !["bytes=0-4095", "bytes=0-0"].contains(request.headers["range"] ?? "")
            })
        let page = try await server.start().appendingPathComponent("page.html")
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-video.showsWebTools", "YES",
            "-icloud_sync_enabled", "NO", "-is_incognito", "NO", "-restore_last_page_on_launch", "NO", "-ad_block_enabled", "NO"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        var route = try XCTUnwrap(URLComponents(string: "soulo://open"))
        route.queryItems = [.init(name: "url", value: page.absoluteString)]
        app.open(try XCTUnwrap(route.url))
        if preloadSize {
            let preload = app.webViews.buttons["Load video size"]
            XCTAssertTrue(preload.waitForExistence(timeout: 10)); preload.tap()
            XCTAssertTrue(app.webViews.staticTexts["Video size ready"].waitForExistence(timeout: 12))
            holdVideo.withLock { $0 = true }
        }
        let tools = app.webViews.buttons["Video tools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 15), app.debugDescription); tools.tap()
        let fullscreen = app.webViews.buttons["Fullscreen"].firstMatch
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 6)); fullscreen.tap()
        if preloadSize {
            let timeline = app.sliders["media.mkv.timeline"].firstMatch
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.width > app.frame.height && (!timeline.exists || !timeline.isEnabled)
            }, object: nil)], timeout: 8)
        } else {
            let preparing = app.descendants(matching: .any)["media.web.preparing"].firstMatch
            XCTAssertTrue(preparing.waitForExistence(timeout: 8), app.debugDescription)
        }

        let screenshot = app.screenshot()
        let buffer = try XCTUnwrap(screenshot.image.cgImage)
        let cropped = try XCTUnwrap(buffer.cropping(to: CGRect(x: buffer.width / 4, y: buffer.height * 3 / 4, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        let drew = pixel.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(drew)
        XCTAssertLessThan(pixel.prefix(3).max() ?? 255, 32, "The loading canvas must hide the white website")
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Web video loading screen"; attachment.lifetime = .keepAlways; add(attachment)

        server.releaseDownloads()
        let close = app.buttons["media.mkv.fullscreen.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)], timeout: 6)
        let transport = app.buttons["media.mkv.play"]
        if !transport.exists || transport.label == "Pause" {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)).doubleTap()
        }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            transport.exists && transport.label == "Play"
        }, object: nil)], timeout: 6)
        close.tap()
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width < app.frame.height && tools.isHittable
        }, object: nil)], timeout: 8)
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
