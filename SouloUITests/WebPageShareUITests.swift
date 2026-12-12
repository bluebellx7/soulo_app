import XCTest

@MainActor final class WebPageShareUITests: XCTestCase {
    private func start(language: String = "zh-Hans", landscape: Bool = false) async throws -> (XCUIApplication, DownloadPlaybackHTTPFixture) {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        let html = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Viewport Share Fixture</title>
        <style>body{margin:0;font:20px system-ui;background:#eaf0f6;color:#162b42}header{padding:28px;background:#18384e;color:white}article{padding:24px}p{line-height:1.8}</style>
        <header><h1>看见的这一页</h1><p>Viewport Share Fixture</p></header>
        <article><h2>只分享眼前的内容</h2><p>周末沿着河岸散步，走过旧书店，也经过刚开门的咖啡馆。</p><p>页面下方的内容不会被拼成长图；分享图片底部会保留 Soulo 标识。</p>
        \((1...12).map { "<h3>沿途记录 \($0)</h3><p>慢下来，看见城市里熟悉又新鲜的细节。</p>" }.joined())</article>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/page.html": Data(html.utf8)])
        let root = try await server.start()
        server.releaseDownloads()
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", language, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-appearance", "light", "-privacy_https_upgrade_enabled", "NO", "-icloud_sync_enabled", "NO",
            "-ad_block_enabled", "YES", "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
            "-is_incognito", "YES", "-soulo_primary_browser_window_id", UUID().uuidString]
        app.launch()
        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("page.html").absoluteString + "?q=chosen%2Bvalue#part")]
        app.open(try XCTUnwrap(route.url))
        guard app.webViews.staticTexts["Viewport Share Fixture"].firstMatch.waitForExistence(timeout: 25) else {
            XCTFail(app.debugDescription); return (app, server)
        }
        if landscape {
            XCUIDevice.shared.orientation = .landscapeLeft
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.width > app.frame.height
            }, object: nil)], timeout: 8)
        }
        return (app, server)
    }

    private func preview(_ app: XCUIApplication) -> Bool {
        let more = app.buttons["browser.more"].firstMatch
        guard more.waitForExistence(timeout: 10) else { XCTFail(app.debugDescription); return false }
        more.tap()
        let share = app.descendants(matching: .any)["browser.moreMenu.share"].firstMatch
        guard share.waitForExistence(timeout: 5) else { XCTFail(app.debugDescription); return false }
        share.tap()
        guard app.images["pageShare.preview"].waitForExistence(timeout: 12) else { XCTFail(app.debugDescription); return false }
        return true
    }

    private func record(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        let tree = XCTAttachment(string: app.debugDescription); tree.name = name + " accessibility"; tree.lifetime = .keepAlways; add(tree)
    }

    func testPreviewShowsBrandedViewportAndCopyFeedback() async throws {
        let (app, server) = try await start(); defer { app.terminate(); server.stop() }
        app.webViews.firstMatch.swipeUp()
        // Scrolling down collapses browser chrome; a short upward scroll reveals it.
        let web = app.webViews.firstMatch
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        guard preview(app) else { return }
        for id in ["pageShare.shareImage", "pageShare.copyLink", "pageShare.shareLink"] {
            XCTAssertTrue(app.buttons[id].isEnabled)
            XCTAssertTrue(app.buttons[id].isHittable, app.debugDescription)
        }
        XCTAssertEqual(app.buttons["pageShare.shareImage"].frame.midY, app.buttons["pageShare.copyLink"].frame.midY, accuracy: 1)
        XCTAssertEqual(app.buttons["pageShare.copyLink"].frame.midY, app.buttons["pageShare.shareLink"].frame.midY, accuracy: 1)
        XCTAssertLessThan(app.buttons["pageShare.close"].frame.midX, app.frame.midX)
        XCTAssertEqual(app.images["pageShare.preview"].value as? String, "Soulo：多重搜索浏览器")
        record(app, "中文分享预览与 Soulo Logo")
        app.buttons["pageShare.copyLink"].tap()
        XCTAssertTrue(app.buttons["pageShare.copyLink"].label.contains("已复制"))
        app.buttons["pageShare.close"].tap()
        XCTAssertTrue(app.buttons["browser.more"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(preview(app), "The preview can be opened again after copying")
    }

    func testImageActionOpensSystemImageSharing() async throws {
        let (app, server) = try await start(language: "en-US"); defer { app.terminate(); server.stop() }
        guard preview(app) else { return }
        app.buttons["pageShare.shareImage"].tap()
        let saveImage = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Save Image", "存储图像", "保存图像", "儲存影像"])).firstMatch
        XCTAssertTrue(saveImage.waitForExistence(timeout: 10), app.debugDescription)
        record(app, "Image sharing uses the branded viewport")
    }

    func testLinkActionOpensSystemURLSharing() async throws {
        let (app, server) = try await start(language: "en-US"); defer { app.terminate(); server.stop() }
        guard preview(app) else { return }
        XCTAssertEqual(app.buttons["pageShare.shareImage"].frame.midY, app.buttons["pageShare.shareLink"].frame.midY, accuracy: 1)
        app.buttons["pageShare.shareLink"].tap()
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Copy", "拷贝", "複製"])).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
        let saveImage = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Save Image")).firstMatch
        XCTAssertFalse(saveImage.exists)
        record(app, "URL sharing keeps ordinary link actions")
    }

    func testLivePagesShareANonblankViewport() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_SHARE_QA"] == "1", "Requires public sites")
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "zh-Hans", "-appearance", "light", "-is_incognito", "YES",
            "-icloud_sync_enabled", "NO", "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
            "-soulo_primary_browser_window_id", UUID().uuidString]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }

        for (address, headings) in [
            ("https://soulo.dkluge.com/custom-market.html?module=home", ["Soulo 自定义市场", "Soulo Custom Market"]),
            ("https://www.iana.org/help/example-domains", ["Example Domains"])
        ] {
            var route = URLComponents()
            route.scheme = "soulo"
            route.host = "open"
            route.queryItems = [URLQueryItem(name: "url", value: address)]
            app.open(try XCTUnwrap(route.url))
            let heading = app.webViews.staticTexts.matching(NSPredicate(format: "label IN %@", headings)).firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 20), address)
            guard preview(app) else { return }
            XCTAssertTrue(app.buttons["pageShare.shareImage"].isEnabled, address)
            record(app, "Share preview for \(address)")
            app.buttons["pageShare.close"].tap()
        }
    }

    func testCurrentScreenCaptureKeepsItsActionsInTheBottomBar() async throws {
        let (app, server) = try await start(language: "en-US")
        defer { app.terminate(); server.stop() }
        checkCurrentScreenCapture(app, checkFixturePixels: true)
    }

    func testSaveOfflineWebpageOpensFromFilesWithItsStylesheet() async throws {
        continueAfterFailure = false
        let html = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <title>Offline Archive QA</title>
        <link rel='stylesheet' href='/offline-test.css'>
        <h1>Offline archive content</h1>
        <p id='without-styles'>Stylesheet did not load</p>
        """
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/offline.html": Data(html.utf8), "/offline-test.css": Data("#without-styles{display:none}".utf8)],
            responseHeaders: ["/offline-test.css": ["Content-Type": "text/css"]]
        )
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-privacy_https_upgrade_enabled", "NO",
                               "-icloud_sync_enabled", "NO", "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO"]
        app.launch()
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("offline.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        XCTAssertTrue(app.webViews.staticTexts["Offline archive content"].firstMatch.waitForExistence(timeout: 25))
        XCTAssertFalse(app.staticTexts["Stylesheet did not load"].exists)

        app.buttons["browser.more"].firstMatch.tap()
        app.buttons["browser.moreMenu.pageTools"].tap()
        app.buttons["Save Webpage"].firstMatch.tap()
        let save = app.buttons["Save Offline Webpage"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8), app.debugDescription)
        save.tap()
        let notice = app.descendants(matching: .any)["status.notice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(notice.label.contains("Library → Files"), notice.label)
        XCTAssertTrue(notice.label.contains(".webarchive"))
        let requestCount = server.receivedRequests.count

        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let file = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
            "files.item.Offline Archive QA", ".webarchive")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 12), app.debugDescription)
        file.tap()
        let offline = app.webViews.containing(.staticText, identifier: "Offline archive content").firstMatch
        XCTAssertTrue(offline.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(offline.staticTexts["Stylesheet did not load"].exists)
        XCTAssertEqual(server.receivedRequests.count, requestCount)
        record(app, "Offline webpage in Files")
    }

    func testLiveSoujuCanCaptureCurrentScreen() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_CAPTURE_QA"] == "1", "Requires the public site")
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-is_incognito", "YES",
            "-icloud_sync_enabled", "NO", "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
            "-soulo_primary_browser_window_id", UUID().uuidString]
        if let filtering = ProcessInfo.processInfo.environment["SOULO_LIVE_CAPTURE_FILTERS"] {
            app.launchArguments += ["-ad_block_enabled", filtering]
        }
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }
        var route = URLComponents()
        route.scheme = "soulo"
        route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: "https://souju.ai/")]
        app.open(try XCTUnwrap(route.url))
        let content = app.webViews.staticTexts.firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 25), app.debugDescription)
        checkCurrentScreenCapture(app)
    }

    private func checkCurrentScreenCapture(_ app: XCUIApplication, checkFixturePixels: Bool = false) {
        continueAfterFailure = false
        app.buttons["browser.more"].firstMatch.tap()
        app.buttons["browser.moreMenu.pageTools"].tap()
        app.buttons["Save Webpage"].firstMatch.tap()
        let viewport = app.buttons["Capture Current Screen"].firstMatch
        XCTAssertTrue(viewport.waitForExistence(timeout: 5), app.debugDescription)
        viewport.tap()
        let navigation = app.navigationBars["Capture Current Screen"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 10), app.debugDescription)
        let save = app.buttons["Save to Photos"].firstMatch
        let share = app.buttons["Share"].firstMatch
        XCTAssertTrue(save.isHittable && share.isHittable)
        let footerY = save.frame.midY
        XCTAssertEqual(footerY, share.frame.midY, accuracy: 1)
        let done = navigation.buttons["Done"]
        XCTAssertTrue(done.isHittable)
        XCTAssertLessThan(done.frame.midX, navigation.frame.midX)

        let instructions = "Touch and hold recognized text in the image to select or copy it with Live Text."
        let preview = app.scrollViews.containing(.staticText, identifier: instructions).firstMatch
        XCTAssertTrue(preview.exists, app.debugDescription)
        if checkFixturePixels {
            // The sheet and its buttons can be visible even if its image is entirely white.
            // Check the page's blue header inside the actual preview, below the Live Text hint.
            let image = preview.screenshot().image
            guard let source = image.cgImage else { return XCTFail("Missing preview bitmap") }
            let side = 48
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            let headerPixels = bytes.withUnsafeMutableBytes { pixels -> Int in
                guard let context = CGContext(data: pixels.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
                context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
                return stride(from: 0, to: pixels.count, by: 4).filter {
                    abs(Int(pixels[$0]) - 24) < 12 && abs(Int(pixels[$0 + 1]) - 56) < 12
                        && abs(Int(pixels[$0 + 2]) - 78) < 12
                }.count
            }
            XCTAssertGreaterThan(headerPixels, side * side / 20, "The captured webpage header should be visible")
        }
        XCTAssertGreaterThan(footerY, preview.staticTexts[instructions].frame.maxY)
        preview.swipeUp()
        XCTAssertEqual(save.frame.midY, footerY, accuracy: 1)
        XCTAssertEqual(share.frame.midY, footerY, accuracy: 1)

        if ProcessInfo.processInfo.environment["SOULO_QA_SAVE_CAPTURE_TO_PHOTOS"] == "1" {
            save.tap()
            let notice = app.descendants(matching: .any)["status.notice"].firstMatch
            XCTAssertTrue(notice.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(notice.label, "The page capture was saved to Photos.")
        }
        record(app, "Capture preview with pinned actions")
    }

    func testPreviewActionsFitInIPadLandscape() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad landscape layout") }
        let (app, server) = try await start(language: "en-US", landscape: true)
        defer { app.terminate(); server.stop(); XCUIDevice.shared.orientation = .portrait }
        guard preview(app) else { return }
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "Verify an actual landscape layout")
        for id in ["pageShare.shareImage", "pageShare.copyLink", "pageShare.shareLink"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.isHittable, app.debugDescription)
            XCTAssertGreaterThanOrEqual(button.frame.height, 40)
        }
        XCTAssertTrue(app.buttons["pageShare.close"].isHittable)
        record(app, "Landscape viewport share preview")
    }
}
