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
        XCTAssertTrue(app.buttons["Extract Text from Image"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Download"].firstMatch.exists)
        let imageAttachment = XCTAttachment(screenshot: app.screenshot())
        imageAttachment.name = "long-press-image-preview"
        imageAttachment.lifetime = .keepAlways
        add(imageAttachment)

        let origin = app.coordinate(withNormalizedOffset: .zero)
        let x = openImage.frame.midX - app.frame.minX
        let y = min(app.frame.maxY - 45, openImage.frame.midY + 85) - app.frame.minY
        origin.withOffset(CGVector(dx: x, dy: y)).press(
            forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: y - 150))
        )
        let expanded = XCTAttachment(screenshot: app.screenshot())
        expanded.name = "native-image-preview-menu-after-swipe"
        expanded.lifetime = .keepAlways
        add(expanded)
        XCTAssertTrue(copy.isHittable, app.debugDescription)
        let previewX = openImage.frame.midX - app.frame.minX
        let previewY = min(app.frame.height * 0.27, openImage.frame.minY - app.frame.minY - 60)
        origin.withOffset(CGVector(dx: previewX, dy: previewY)).tap()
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
        <a href='/destination'><img src='/linked.png' alt='Linked poster' width='160' height='100'></a>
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

        let imageLink = app.webViews.images["Linked poster"].firstMatch
        XCTAssertTrue(imageLink.waitForExistence(timeout: 15), app.debugDescription)
        let posterRequested = NSPredicate { _, _ in server.receivedRequests.contains { $0.path == "/linked.png" } }
        await fulfillment(of: [expectation(for: posterRequested, evaluatedWith: nil)], timeout: 10)
        XCTAssertTrue(imageLink.isHittable, app.debugDescription)
        imageLink.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["Open in New Tab"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let viewImage = app.buttons["View Image"].firstMatch
        XCTAssertTrue(viewImage.exists && app.buttons["Save to Photos"].firstMatch.exists, app.debugDescription)
        viewImage.tap()
        XCTAssertTrue(app.buttons["browser.imagePreview.close"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testLongPressLinkShowsDestinationWithSystemMenu() async throws {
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
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO", "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO"]
        app.launch()
        var route = URLComponents()
        route.scheme = "soulo"
        route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("source").absoluteString)]
        app.open(try XCTUnwrap(route.url))

        let link = app.webViews.links["Preview this page"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15), app.debugDescription)
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.5)).press(forDuration: 0.8)

        let open = app.buttons["Open"].firstMatch
        let openNew = app.buttons["Open in New Tab"].firstMatch
        let openBackground = app.buttons["Open in Background Tab"].firstMatch
        let downloadLink = app.buttons["Download Link"].firstMatch
        let copyLink = app.buttons["Copy Link"].firstMatch
        let share = app.buttons["Share"].firstMatch
        let copyResource = app.buttons["Copy resource URL"].firstMatch
        XCTAssertTrue(openNew.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(openBackground.exists && downloadLink.exists && copyLink.exists && share.exists && copyResource.exists,
                      app.debugDescription)
        XCTAssertFalse(app.buttons["Preview"].exists)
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

        let origin = app.coordinate(withNormalizedOffset: .zero)
        let swipeY = min(app.frame.maxY - 45, open.frame.midY + 105)
        let swipeX = open.frame.midX - app.frame.minX
        let menuStart = origin.withOffset(CGVector(dx: swipeX, dy: swipeY - app.frame.minY))
        let menuEnd = origin.withOffset(CGVector(dx: swipeX, dy: swipeY - app.frame.minY - 170))
        menuStart.press(forDuration: 0.05, thenDragTo: menuEnd)
        let expanded = XCTAttachment(screenshot: app.screenshot())
        expanded.name = "native-link-preview-menu-after-swipe"
        expanded.lifetime = .keepAlways
        add(expanded)
        XCTAssertTrue(copyResource.isHittable, app.debugDescription)

        // UIKit may expose the card as a snapshot rather than as a web view.
        // The fixture places the link near the top, so the card is above the menu.
        let previewPoint = origin.withOffset(
            CGVector(dx: app.frame.width / 2, dy: min(app.frame.height * 0.25, open.frame.minY - app.frame.minY - 72))
        )
        previewPoint.tap()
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
