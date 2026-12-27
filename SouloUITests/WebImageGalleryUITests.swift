import UIKit
import XCTest

@MainActor
final class WebImageGalleryUITests: XCTestCase {
    func testLongPressImagePagesZoomsAndOpensWebResources() async throws {
        continueAfterFailure = false
        func png(_ color: UIColor) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: 480, height: 680)).image { ctx in
                color.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 680))
            }.pngData()!
        }
        let html = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <style>body{margin:12px}h1{height:24px;margin:0;font:16px system-ui}img{display:block;width:280px;height:180px;margin-bottom:12px}</style>
        <h1>Image gallery QA</h1>
        <img src='/one.png' alt='First poster'><img src='/two.png' alt='Second poster'><img src='/three.png' alt='Third poster'>
        """
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/gallery": Data(html.utf8), "/one.png": png(.systemPurple), "/two.png": png(.systemBlue), "/three.png": png(.systemPink)],
            responseHeaders: ["/one.png": ["Content-Type": "image/png"], "/two.png": ["Content-Type": "image/png"], "/three.png": ["Content-Type": "image/png"]]
        )
        let root = try await server.start(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO"]
        app.launch()
        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("gallery").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let page = app.webViews.firstMatch
        let heading = page.staticTexts["Image gallery QA"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 30), app.debugDescription)
        let posterLoaded = NSPredicate { _, _ in server.receivedRequests.contains { $0.path == "/two.png" } }
        await fulfillment(of: [expectation(for: posterLoaded, evaluatedWith: nil)], timeout: 15)
        // The image subtree is sometimes absent from the simulator's WebKit
        // accessibility snapshot. Anchor the gesture to the fixture's heading.
        heading.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 140, dy: 306))
            .press(forDuration: 0.8)
        let openImage = app.buttons["View Image"].firstMatch
        let save = app.buttons["Save to Photos"].firstMatch
        let copy = app.buttons["Copy resource URL"].firstMatch
        XCTAssertTrue(openImage.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(save.exists && copy.exists, app.debugDescription)
        XCTAssertTrue(app.buttons["Image Text"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Download"].firstMatch.exists)
        let imageAttachment = XCTAttachment(screenshot: app.screenshot())
        imageAttachment.name = "long-press-image-preview"
        imageAttachment.lifetime = .keepAlways
        add(imageAttachment)

        XCTAssertTrue(app.images["browser.contextMenu.image"].exists, app.debugDescription)
        openImage.tap()
        let position = app.staticTexts["browser.imagePreview.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(position.label, "2 / 3")
        var surface = app.scrollViews["image.zoomSurface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 10), app.debugDescription)
        surface.swipeLeft()
        let third = NSPredicate(format: "label == %@", "3 / 3")
        await fulfillment(of: [expectation(for: third, evaluatedWith: position)], timeout: 5)
        surface = app.scrollViews["image.zoomSurface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 10))
        let imageCenter = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        imageCenter.doubleTap()
        let zoom = NSPredicate(format: "value != %@", "100%")
        await fulfillment(of: [expectation(for: zoom, evaluatedWith: surface)], timeout: 5)
        imageCenter.doubleTap()
        await fulfillment(of: [expectation(for: NSPredicate(format: "value == %@", "100%"), evaluatedWith: surface)], timeout: 5)
        surface.swipeRight()
        await fulfillment(of: [expectation(for: NSPredicate(format: "label == %@", "2 / 3"), evaluatedWith: position)], timeout: 5)
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "web-image-gallery"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["browser.imagePreview.resources"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Web Resources"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["resources.images.select"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["≥ 20 px"].waitForExistence(timeout: 5))
        let grid = app.scrollViews["resources.images.grid"].firstMatch
        let thumbnail = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "resources.image.")).firstMatch
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 8), app.debugDescription)
        let compactWidth = thumbnail.frame.width
        XCTAssertEqual(thumbnail.frame.height, compactWidth, accuracy: 1)
        grid.pinch(withScale: 1.8, velocity: 2)
        XCTAssertGreaterThan(thumbnail.frame.width, compactWidth + 20, app.debugDescription)
        grid.pinch(withScale: 0.55, velocity: -1)
        XCTAssertEqual(thumbnail.frame.width, compactWidth, accuracy: 2)
        thumbnail.press(forDuration: 0.8)
        let copyImage = app.buttons["Copy Link"].firstMatch
        XCTAssertTrue(copyImage.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.buttons["Save to Photos"].firstMatch.exists)
        copyImage.tap()
        app.buttons["Done"].firstMatch.tap()
    }

    func testLongPressLinkedImageShowsLinkAndImageActions() async throws {
        continueAfterFailure = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 100)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
        }.pngData()!
        let page = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <div style="position:relative;width:160px;height:100px">
          <img src='/linked.png' alt='Linked poster' width='160' height='100' style="pointer-events:none">
          <a href='/destination' style="position:absolute;inset:0">Linked poster overlay</a>
          <video src='/clip.mp4' preload='none' style='display:none'></video>
        </div>
        <video src='/clip.mp4' preload='none' style='display:block;width:240px;height:132px;background:#555'></video>
        """
        let server = try DownloadPlaybackHTTPFixture(
            files: [
                "/linked": Data(page.utf8),
                "/linked.png": image,
                "/destination": Data("<h1>Linked poster destination</h1>".utf8)
            ],
            responseHeaders: ["/linked": ["Content-Type": "text/html"], "/linked.png": ["Content-Type": "image/png"]]
        )
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO"]
        app.launch()
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("linked").absoluteString)]
        app.open(try XCTUnwrap(route.url))

        let imageLink = app.webViews.links["Linked poster overlay"].firstMatch
        XCTAssertTrue(imageLink.waitForExistence(timeout: 15), app.debugDescription)
        let posterRequested = NSPredicate { _, _ in server.receivedRequests.contains { $0.path == "/linked.png" } }
        await fulfillment(of: [expectation(for: posterRequested, evaluatedWith: nil)], timeout: 10)
        XCTAssertTrue(imageLink.isHittable, app.debugDescription)
        imageLink.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.8)
        let openNew = app.buttons["Open in New Tab"].firstMatch
        XCTAssertTrue(openNew.waitForExistence(timeout: 8), app.debugDescription)
        let viewImage = app.buttons["View Image"].firstMatch
        let save = app.buttons["Save to Photos"].firstMatch
        let imageDownload = app.buttons["Download"].firstMatch
        XCTAssertTrue(viewImage.exists && save.exists && imageDownload.exists, app.debugDescription)
        XCTAssertEqual((imageDownload.frame.midX - viewImage.frame.midX) / 2, viewImage.frame.width, accuracy: 1)
        XCTAssertFalse(app.buttons["browser.context.video.mini"].exists)
        XCTAssertFalse(app.buttons["Play"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "/linked.png")).firstMatch.exists)
        XCTAssertEqual(viewImage.frame.midY, app.buttons["Image Text"].firstMatch.frame.midY, accuracy: 1)
        XCTAssertEqual(viewImage.frame.minX, openNew.frame.minX, accuracy: 1)
        let background = app.buttons["Open in Background"].firstMatch
        XCTAssertTrue(background.exists)
        background.tap()
        let confirmation = app.descendants(matching: .any)["browser.backgroundTab.opened"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(imageLink.exists)
        imageLink.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.8)
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@",
            ["Allow", "OK", "允许", "好", "Allow Adding Photos Only", "仅允许添加照片"])).firstMatch
        let saved = app.descendants(matching: .any)["browser.contextImage.saved"].firstMatch
        if !saved.waitForExistence(timeout: 1) {
            if allow.waitForExistence(timeout: 1) { allow.tap() }
            XCTAssertTrue(saved.waitForExistence(timeout: 12), app.debugDescription)
        }
        imageLink.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.8)
        XCTAssertTrue(viewImage.waitForExistence(timeout: 8), app.debugDescription)
        viewImage.tap()
        let dismissImage = app.buttons["browser.imagePreview.close"]
        XCTAssertTrue(dismissImage.waitForExistence(timeout: 10), app.debugDescription)
        dismissImage.tap()
        imageLink.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 65, dy: 164)).press(forDuration: 0.8)
        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        // Video adds Mini after Play, so Download is fourth here and third for images.
        let mini = app.buttons["browser.context.video.mini"].firstMatch
        let episodes = app.buttons["Episodes"].firstMatch
        let download = app.buttons["Download"].firstMatch
        XCTAssertEqual(play.frame.midY, episodes.frame.midY, accuracy: 1)
        XCTAssertEqual(mini.frame.midX - play.frame.midX, play.frame.width, accuracy: 1)
        XCTAssertEqual((episodes.frame.midX - play.frame.midX) / 2, play.frame.width, accuracy: 1)
        XCTAssertEqual((download.frame.midX - play.frame.midX) / 3, play.frame.width, accuracy: 1)
        XCTAssertFalse(app.buttons["Forward 10s"].exists)
    }

    func testLiveChineseListingScreenText() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_SCREEN_TEXT"] == "1", "Opt-in screen text audit")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-is_incognito", "YES", "-icloud_sync_enabled", "NO",
                               "-wallpaper_source", "gradient", "-review.requestedOnce", "YES"]
        app.launch()
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "https://www.bbibb.top/list/?3.html")))
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.links.firstMatch.waitForExistence(timeout: 30))
        let extract = app.buttons["Screen Text"].firstMatch
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.015, dy: 0.57)).press(forDuration: 0.8)
        XCTAssertTrue(extract.waitForExistence(timeout: 8))
        extract.tap()
        let done = app.buttons["browser.screenText.close"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 25))
        XCTAssertTrue(app.buttons["browser.screenText.copy"].exists)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(web.exists)
    }

    func testSelectionKeepsCopyAndScreenTextInOneMenu() async throws {
        continueAfterFailure = false
        let content = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <body style="padding-top:180px;text-align:center">
        <p style="font:24px system-ui">Selection benchmark</p></body>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/text": Data(content.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-is_incognito", "YES", "-privacy_https_upgrade_enabled", "NO",
                               "-icloud_sync_enabled", "NO", "-restore_last_page_on_launch", "NO"]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("text").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let words = app.webViews.staticTexts["Selection benchmark"].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 20))
        // WebKit can publish the accessibility tree before the presentation update.
        try await Task.sleep(for: .seconds(1))
        words.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.5)).press(forDuration: 0.8)
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Copy", "拷贝", "复制"])).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 6), app.debugDescription)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Merged selection menu"
        capture.lifetime = .keepAlways
        add(capture)
        let screenText = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Screen Text")).firstMatch
        XCTAssertTrue(screenText.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(copy.exists)
        screenText.tap()
        XCTAssertTrue(screenText.waitForNonExistence(timeout: 4))
    }

    func testLongPressBlankPageOffersScreenTextExtraction() async throws {
        continueAfterFailure = false
        let content = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <body style="margin:20px;background:white;color:black;height:115vh">
        <h1 style="font: bold 32px system-ui">Visible screen words</h1>
        <p style="margin-top:220px;font:bold 32px system-ui">Another paragraph</p>
        </body>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/screen": Data(content.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        // The search menu only lists installed built-ins. A previous test may have
        // left a custom-only catalog, even one using the Google icon.
        let google: [String: Any] = [
            "id": UUID().uuidString, "name": "platform_google", "iconName": "icon_google",
            "searchURLTemplate": root.absoluteString + "?q=%@", "homeURL": root.absoluteString,
            "region": "international", "isBuiltIn": true, "isVisible": true, "sortOrder": 0,
            "usageCount": 0, "isCustom": false
        ]
        let catalog = try JSONSerialization.data(withJSONObject: [google])
        let argument = "<" + catalog.map { String(format: "%02x", $0) }.joined() + ">"
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-privacy_https_upgrade_enabled", "NO",
                               "-restore_last_page_on_launch", "NO", "-soulo_primary_browser_window_id", UUID().uuidString,
                               "-icloud_sync_enabled", "NO", "-platform_config_version", "47", "-platform_config", argument]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("screen").absoluteString)]
        app.open(try XCTUnwrap(route.url))

        let heading = app.webViews.staticTexts["Visible screen words"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 15), app.debugDescription)
        let textFrame = heading.frame
        let paragraph = app.webViews.staticTexts["Another paragraph"].firstMatch
        XCTAssertTrue(paragraph.waitForExistence(timeout: 5))
        let otherFrame = paragraph.frame
        heading.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 120, dy: 145))
            .press(forDuration: 0.8)
        let extract = app.buttons["Screen Text"].firstMatch
        XCTAssertTrue(extract.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertLessThan(extract.frame.width, 220)
        XCTAssertTrue(app.buttons["Find in Page"].firstMatch.exists)
        extract.tap()
        let copy = app.buttons["browser.screenText.copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 15), app.debugDescription)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: textFrame.minX + 5, dy: textFrame.midY))
        let end = origin.withOffset(CGVector(dx: textFrame.minX + 106, dy: textFrame.midY))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue((copy.value as? String)?.contains("Visible") == true, app.debugDescription)
        XCTAssertFalse((copy.value as? String)?.contains("words") == true)
        let otherStart = origin.withOffset(CGVector(dx: otherFrame.minX + 8, dy: otherFrame.midY))
        let otherEnd = origin.withOffset(CGVector(dx: otherFrame.minX + 102, dy: otherFrame.midY))
        otherStart.press(forDuration: 0.05, thenDragTo: otherEnd)
        let combined = try XCTUnwrap(copy.value as? String)
        XCTAssertTrue(combined.hasPrefix("Visible"))
        XCTAssertTrue(combined.contains("\nAnother"))
        XCTAssertFalse(combined.contains("words"))
        copy.tap()
        XCTAssertEqual(copy.label, "Copied")
        otherStart.tap()
        XCTAssertFalse((copy.value as? String)?.contains("Another") == true)
        origin.withOffset(CGVector(dx: textFrame.minX + 120, dy: textFrame.midY + 140)).tap()
        XCTAssertTrue((copy.value as? String ?? "").isEmpty)
        // Picking the lower paragraph first must still copy in reading order.
        otherStart.tap()
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertEqual(copy.value as? String, combined)
        let search = app.buttons["browser.screenText.search"]
        XCTAssertTrue(search.exists)
        search.tap()
        XCTAssertTrue(app.buttons["Google"].firstMatch.waitForExistence(timeout: 5))
    }

    func testLongPressLinkShowsCompactDestination() async throws {
        try await verifyLinkPreview(enabled: true)
    }

    func testLongPressLinkHonorsPreviewSetting() async throws {
        try await verifyLinkPreview(enabled: false)
    }

    private func verifyLinkPreview(enabled: Bool) async throws {
        continueAfterFailure = false
        let source = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <a href='/destination' style='display:block;margin:40px;padding:16px'>Preview this page<video src='/clip.mp4' preload='none' style='display:none'></video></a>
        """
        let destination = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <h1>Preview destination</h1>
        <div style='height:1400px'></div>
        <p>Scrolled destination</p>
        <script>
          addEventListener('scroll', () => {
            if (scrollY > 25 && !window.reportedPreviewScroll) {
              window.reportedPreviewScroll = true;
              fetch('/preview-scrolled').catch(() => {});
            }
          });
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/source": Data(source.utf8), "/destination": Data(destination.utf8)],
            responseHeaders: [
                "/source": ["Content-Type": "text/html", "Set-Cookie": "browser-session=test; Path=/"],
                "/destination": ["Content-Type": "text/html"]
            ]
        )
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-browser_toolbar_hidden", "NO", "-browser_long_press_previews", enabled ? "YES" : "NO"]
        app.launch()
        var route = URLComponents()
        route.scheme = "soulo"
        route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("source").absoluteString)]
        app.open(try XCTUnwrap(route.url))

        let link = app.webViews.links["Preview this page"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15), app.debugDescription)
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).press(forDuration: 0.8)

        let openNew = app.buttons["Open in New Tab"].firstMatch
        let openBackground = app.buttons["Open in Background"].firstMatch
        let copyLink = app.buttons["Copy Link"].firstMatch
        let resize = app.buttons["browser.contextMenu.preview.resize"]
        let preview = app.webViews["browser.contextLink.web"].firstMatch
        XCTAssertTrue(openNew.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(openBackground.exists && copyLink.exists, app.debugDescription)
        for removedAction in ["Open", "Open in Safari", "Download Link", "Share"] {
            XCTAssertFalse(app.buttons[removedAction].firstMatch.exists, removedAction)
        }
        if !enabled {
            XCTAssertFalse(resize.exists, app.debugDescription)
            XCTAssertFalse(preview.exists, app.debugDescription)
            XCTAssertFalse(server.receivedRequests.contains { $0.path == "/destination" })
            openNew.tap()
            XCTAssertTrue(app.webViews.staticTexts["Preview destination"].firstMatch.waitForExistence(timeout: 15))
            return
        }
        let previewLoaded = NSPredicate { _, _ in
            server.receivedRequests.contains {
                $0.path == "/destination" && $0.headers["cookie"]?.contains("browser-session=test") != true
            }
        }
        await fulfillment(of: [expectation(for: previewLoaded, evaluatedWith: nil)], timeout: 20)
        XCTAssertFalse(server.receivedRequests.contains {
            $0.path == "/destination" && $0.headers["cookie"]?.contains("browser-session=test") == true
        })
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "native-link-preview-and-menu"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        XCTAssertTrue(preview.exists, app.debugDescription)
        XCTAssertTrue(resize.exists)
        let compact = preview.frame
        XCTAssertLessThanOrEqual(compact.height, 100)
        XCTAssertLessThanOrEqual(compact.maxY, resize.frame.minY + 1)
        XCTAssertLessThan(resize.frame.maxY, openNew.frame.minY)
        XCTAssertEqual(compact.minX + 12, openNew.frame.minX, accuracy: 2)
        let drag = openNew.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        drag.press(forDuration: 0.05, thenDragTo: drag.withOffset(CGVector(dx: 0, dy: 225)))
        let enlarged = NSPredicate { _, _ in
            preview.frame.width >= min(520, app.frame.width - 48) && preview.frame.height > compact.height * 2
        }
        await fulfillment(of: [expectation(for: enlarged, evaluatedWith: nil)], timeout: 5)
        XCTAssertLessThan(preview.frame.minX, compact.minX - 20)
        XCTAssertEqual(preview.frame.minX + 12, openNew.frame.minX, accuracy: 2)
        XCTAssertTrue(openNew.isHittable)
        let scrollStart = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.75))
        scrollStart.press(forDuration: 0.05, thenDragTo: preview.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.25)))
        let previewScrolled = NSPredicate { _, _ in
            server.receivedRequests.contains { $0.path == "/preview-scrolled" }
        }
        await fulfillment(of: [expectation(for: previewScrolled, evaluatedWith: nil)], timeout: 6)
        let shrink = resize.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        shrink.press(forDuration: 0.05, thenDragTo: shrink.withOffset(CGVector(dx: 0, dy: -225)))
        let restored = NSPredicate { _, _ in abs(preview.frame.height - compact.height) < 2 }
        await fulfillment(of: [expectation(for: restored, evaluatedWith: nil)], timeout: 5)
        openNew.tap()
        XCTAssertTrue(openNew.waitForNonExistence(timeout: 10))
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["Preview destination"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(server.receivedRequests.contains {
            $0.path == "/destination" && $0.headers["cookie"]?.contains("browser-session=test") == true
        })
        let bottom = page.staticTexts["Scrolled destination"]
        for _ in 0..<5 where !bottom.isHittable { page.swipeUp() }
        XCTAssertTrue(bottom.isHittable, app.debugDescription)
    }
}
