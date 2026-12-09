import XCTest

final class BackgroundDownloadUITests: XCTestCase {
    @MainActor
    func testWebsiteVideoFinishesWhileVisitingSettingsAndLibrary() async throws {
        continueAfterFailure = false
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let filename = "settings-download-\(UUID().uuidString.prefix(8)).mp4"
        let path = "/" + filename
        let html = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <p><a href='\(path)' download>Download video</a></p>
        <p><a href='/second.html' target='_blank'>Open another tab</a></p>
        """
        let secondPage = "<meta name='viewport' content='width=device-width,initial-scale=1'><body style='min-height:240vh'><h1>Another browser tab</h1></body>"
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/page.html": Data(html.utf8), "/second.html": Data(secondPage.utf8), path: try Data(contentsOf: video)],
            responseHeaders: [path: ["Content-Disposition": "attachment; filename=\(filename)"]],
            slowChunkSize: 128
        )
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
            "-browser_link_opening_mode", "website", "-is_incognito", "NO",
            "-restore_last_page_on_launch", "NO"]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents()
        route.scheme = "soulo"
        route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("page.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let link = app.webViews.links["Download video"]
        XCTAssertTrue(link.waitForExistence(timeout: 20), app.debugDescription)
        let status = app.buttons["browser.downloadStatus"]
        let address = app.buttons["browser.edit-address"]
        let reload = app.buttons["browser.reload"]
        let addressTrailing = app.buttons["browser.addressTrailing.darkMode"]
        XCTAssertTrue(address.isHittable)
        XCTAssertTrue(reload.isHittable)
        XCTAssertFalse(status.exists)
        let idleReloadPosition = reload.frame.minX

        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertGreaterThan(status.frame.midX, reload.frame.midX)
        XCTAssertLessThan(status.frame.maxX, addressTrailing.frame.maxX)
        XCTAssertEqual(status.frame.midY, address.frame.minY, accuracy: 1)
        XCTAssertLessThan(status.frame.height, addressTrailing.frame.height)
        XCTAssertTrue(status.isHittable)
        XCTAssertTrue(addressTrailing.isHittable)
        XCTAssertTrue(app.buttons["browser.tabs"].isHittable)
        XCTAssertEqual(reload.frame.minX, idleReloadPosition, accuracy: 1)
        let progressIsVisible = NSPredicate { _, _ in (status.value as? String)?.contains("%") == true }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: progressIsVisible, object: nil)], timeout: 8)
        XCTAssertTrue((status.value as? String)?.hasPrefix("1 · ") == true)
        let statusTitle = status.label
        let tabCount = app.buttons["browser.tabs"].label
        app.webViews.links["Open another tab"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Another browser tab"].waitForExistence(timeout: 10))
        XCTAssertNotEqual(app.buttons["browser.tabs"].label, tabCount)
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, statusTitle, "The download summary must survive a tab switch")
        XCTAssertTrue((status.value as? String)?.hasPrefix("1 · ") == true)
        let progressScreenshot = XCTAttachment(screenshot: app.screenshot())
        progressScreenshot.name = "Download progress after switching tabs"
        progressScreenshot.lifetime = .keepAlways
        add(progressScreenshot)

        let page = app.webViews.firstMatch
        page.swipeUp()
        let compactToolbar = app.buttons["browser.toolbar.compact"]
        XCTAssertTrue(compactToolbar.waitForExistence(timeout: 5))
        XCTAssertTrue(status.isHittable)
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: progressIsVisible, object: nil)], timeout: 5)
        XCTAssertTrue(status.frame.intersects(compactToolbar.frame))
        XCTAssertGreaterThan(status.frame.midX, compactToolbar.frame.midX)
        XCTAssertEqual(status.frame.midY, compactToolbar.frame.minY + (compactToolbar.frame.height - 32) / 2, accuracy: 1)
        XCTAssertLessThan(status.frame.height, compactToolbar.frame.height)
        let compactScreenshot = XCTAttachment(screenshot: app.screenshot())
        compactScreenshot.name = "Download progress on the collapsed toolbar"
        compactScreenshot.lifetime = .keepAlways
        add(compactScreenshot)
        compactToolbar.tap()
        app.buttons["browser.more"].tap()
        let settings = app.buttons["browser.moreMenu.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["settings.wallpaper"].waitForExistence(timeout: 8), app.debugDescription)
        let receivedInSettings = server.downloadedBytes
        let transferAdvanced = NSPredicate { _, _ in server.downloadedBytes > receivedInSettings }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: transferAdvanced, object: nil)], timeout: 5)
        XCTAssertEqual(app.state, .runningForeground)
        app.navigationBars.buttons["Done"].firstMatch.tap()
        status.tap()
        XCTAssertTrue(app.staticTexts[filename].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["library.section.files"].tap()
        server.releaseDownloads()
        app.buttons["library.section.downloads"].tap()
        let completed = app.buttons.matching(NSPredicate(format:
            "identifier BEGINSWITH %@ AND label CONTAINS %@", "downloads.open.", filename)).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 20), app.debugDescription)
    }

    @MainActor
    func testDownloadBadgeDisappearsWhenDownloadFinishesOnThePage() async throws {
        continueAfterFailure = false
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let filename = "badge-\(UUID().uuidString.prefix(8)).mp4"
        let path = "/" + filename
        let page = "<meta name='viewport' content='width=device-width,initial-scale=1'><a href='\(path)' download>Download file</a>"
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/page.html": Data(page.utf8), path: try Data(contentsOf: video)],
            responseHeaders: [path: ["Content-Disposition": "attachment; filename=\(filename)"]],
            slowChunkSize: 128
        )
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
            "-browser_link_opening_mode", "website", "-is_incognito", "NO",
            "-restore_last_page_on_launch", "NO"]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents()
        route.scheme = "soulo"
        route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("page.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))

        let link = app.webViews.links["Download file"]
        XCTAssertTrue(link.waitForExistence(timeout: 15), app.debugDescription)
        let badge = app.buttons["browser.downloadStatus"]
        XCTAssertFalse(badge.exists)
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(badge.waitForExistence(timeout: 10), app.debugDescription)
        server.releaseDownloads()
        XCTAssertTrue(app.buttons["downloads.completion-toast"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(badge.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["browser.reload"].isHittable)
    }

    @MainActor
    func testWebsiteAttachmentContinuesAfterHome() async throws {
        continueAfterFailure = false
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let filename = "background-\(UUID().uuidString).mp4"
        let html = "<html><head><meta name='viewport' content='width=device-width,initial-scale=1'></head><body><a href='/clip.mp4' download>Download attachment</a></body></html>"
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/page.html": Data(html.utf8), "/clip.mp4": try Data(contentsOf: video)],
            responseHeaders: ["/clip.mp4": ["Content-Disposition": "attachment; filename=\(filename)"]]
        )
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO"]
        app.launch()
        var route = URLComponents()
        route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("page.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let link = app.webViews.links["Download attachment"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 20), app.debugDescription)
        link.tap()
        let status = app.buttons["browser.downloadStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        let keepOpenNotice = "Keep Soulo open while downloading"
        XCTAssertFalse(status.label.contains(keepOpenNotice))
        status.tap()
        XCTAssertTrue(app.staticTexts[filename].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts[keepOpenNotice].exists)
        // Keep Soulo backgrounded well beyond the ordinary suspension delay.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        let before = server.downloadedBytes
        try await Task.sleep(for: .seconds(12))
        XCTAssertGreaterThan(server.downloadedBytes, before)
        XCTAssertEqual(app.state, .runningBackground)
        server.releaseDownloads()
        try await Task.sleep(for: .seconds(8))
        app.activate()
        let completed = app.buttons.matching(NSPredicate(format:
            "identifier BEGINSWITH %@ AND label CONTAINS %@", "downloads.open.", filename)).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 15), app.debugDescription)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "website-download-finished-after-background"; attachment.lifetime = .keepAlways
        add(attachment)
    }
}
