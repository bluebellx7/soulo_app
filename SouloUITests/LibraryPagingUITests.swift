import XCTest
import UIKit

@MainActor
final class LibraryPagingUITests: XCTestCase {
    private let sections = ["bookmarks", "history", "downloads", "files"]

    func testHomeQuickLinkShowsSavedStateInMore() async throws {
        let title = "Saved " + UUID().uuidString.prefix(6)
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/saved": Data("<title>\(title)</title><h1>\(title)</h1>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let app = launch(extra: [
            "-is_incognito", "NO", "-privacy_https_upgrade_enabled", "NO",
            "-show_bookmarks_on_home", "YES", "-home_toolbar_layout", "{}",
            "-browser_toolbar_actions", "(home,bookmark,tabs,more)",
            "-browser_more_menu_actions", "(bookmark,library,copyLink)"
        ])
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("saved").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        XCTAssertTrue(app.webViews.staticTexts[title].waitForExistence(timeout: 15))
        app.buttons["browser.action.bookmark"].tap()
        app.buttons["bookmark.toast.home"].tap()
        app.buttons["Home Screen"].firstMatch.tap()
        let link = app.buttons[title]
        XCTAssertTrue(link.waitForExistence(timeout: 6))
        link.tap()
        XCTAssertTrue(app.webViews.staticTexts[title].waitForExistence(timeout: 15))
        app.buttons["browser.more"].firstMatch.tap()
        let saved = app.buttons["browser.moreMenu.bookmark"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        let selected = saved.isSelected
        let label = saved.label
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "home-quick-link-status"
        shot.lifetime = .keepAlways
        add(shot)
        saved.tap()
        XCTAssertTrue(saved.waitForNonExistence(timeout: 5))
        XCTAssertTrue(selected)
        XCTAssertEqual(label, "Bookmarked")
    }

    func testMoreMenuReopensAfterBookmarkToast() async throws {
        let title = "Menu QA " + UUID().uuidString.prefix(6)
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/bookmark": Data("<title>\(title)</title><h1>\(title)</h1>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let app = launch(appearance: "dark", extra: [
            "-show_bookmarks_on_home", "YES",
            "-is_incognito", "NO", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_actions", "(home,back,tabs,more)",
            "-browser_more_menu_actions", "(bookmark,library,copyLink)"
        ])
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("bookmark").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        XCTAssertTrue(app.webViews.staticTexts[title].waitForExistence(timeout: 15))
        let more = app.buttons["browser.more"].firstMatch
        let bookmark = app.descendants(matching: .any).matching(identifier: "browser.moreMenu.bookmark").firstMatch
        for choice in ["home", "dismiss", "manage", "timeout"] {
            more.tap()
            XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
            bookmark.tap()
            let notice = app.staticTexts["bookmark.toast.saved"]
            XCTAssertTrue(notice.waitForExistence(timeout: 5))
            XCTAssertFalse(app.alerts.firstMatch.exists)
            XCTAssertTrue(more.isHittable)
            if choice == "timeout" {
                let close = app.buttons["bookmark.toast.dismiss"]
                let initial = try XCTUnwrap(close.value as? String)
                XCTAssertFalse(initial.isEmpty)
                XCTAssertFalse(notice.waitForNonExistence(timeout: 1.2))
                XCTAssertNotEqual(try XCTUnwrap(close.value as? String), initial)
                XCTAssertTrue(notice.waitForNonExistence(timeout: 3))
            } else {
                app.buttons["bookmark.toast." + choice].tap()
            }
            if choice == "home" {
                let confirmation = app.descendants(matching: .any)["bookmark.toast.addedToHome"].firstMatch
                XCTAssertTrue(confirmation.waitForExistence(timeout: 2))
                XCTAssertEqual(confirmation.label, "Added to Home")
                XCTAssertTrue(confirmation.waitForNonExistence(timeout: 3))
            } else if choice == "manage" {
                let done = app.buttons["quick-links.done"]
                XCTAssertTrue(done.waitForExistence(timeout: 5))
                done.tap()
            }
            XCTAssertTrue(bookmark.waitForNonExistence(timeout: 3), "Previous menu still visible after \(choice)")
            more.tap()
            XCTAssertTrue(bookmark.waitForExistence(timeout: 5), "More should reopen on the first tap after \(choice)")
            XCTAssertTrue(bookmark.isSelected)
            bookmark.tap() // Remove the fixture bookmark for the next pass.
            XCTAssertTrue(bookmark.waitForNonExistence(timeout: 5))
            XCTAssertFalse(app.alerts.firstMatch.exists)
        }
    }

    func testEditingSavedBookmarkOpensTheNewAddress() async throws {
        continueAfterFailure = false
        let title = "Bookmark QA " + UUID().uuidString.prefix(6)
        let destinationPath = "updated-" + String(repeating: "long-bookmark-address-", count: 6)
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/old": Data("<title>\(title)</title><h1>\(title)</h1>".utf8),
            "/" + destinationPath: Data("<h1>Updated destination</h1>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let source = root.appendingPathComponent("old")
        let destination = root.appendingPathComponent(destinationPath)
        let app = launch(extra: ["-is_incognito", "NO", "-privacy_https_upgrade_enabled", "NO",
                                 "-show_bookmarks_on_home", "NO", "-browser_toolbar_actions", "(home,bookmark,tabs,more)"])
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: source.absoluteString)]
        app.open(try XCTUnwrap(route.url))
        XCTAssertTrue(app.webViews.staticTexts[title].waitForExistence(timeout: 15), app.debugDescription)
        let saveBookmark = app.buttons["browser.action.bookmark"]
        XCTAssertTrue(saveBookmark.waitForExistence(timeout: 5))
        saveBookmark.tap()
        let status = app.descendants(matching: .any)["bookmark.toast.status"].firstMatch
        XCTAssertTrue(status.exists || status.waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["bookmark.toast.home"].exists)
        XCTAssertFalse(app.buttons["bookmark.toast.manage"].exists)
        try open("bookmarks", app: app)

        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "favorites.bookmark.", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        let identifier = row.identifier
        row.press(forDuration: 0.8)
        let edit = app.buttons["Edit"].firstMatch
        let share = app.buttons["Share"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertTrue(share.exists)
        XCTAssertLessThan(edit.frame.midY, share.frame.midY)
        edit.tap()
        let address = app.descendants(matching: .any)["favorites.editor.address"].firstMatch
        let titleField = app.textFields["favorites.editor.title"]
        XCTAssertTrue(address.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(address.frame.height, titleField.frame.height * 2)
        XCTAssertEqual(address.value as? String, source.absoluteString)
        address.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.15)).tap()
        address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: source.absoluteString.count))
        XCTAssertFalse(app.buttons["favorites.editor.save"].isEnabled)
        address.typeText(destination.absoluteString)
        XCTAssertEqual(address.value as? String, destination.absoluteString)
        app.buttons["favorites.editor.save"].tap()
        let edited = app.buttons.matching(NSPredicate(format: "identifier == %@", identifier)).firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 5))
        edited.tap()
        XCTAssertTrue(app.webViews.staticTexts["Updated destination"].waitForExistence(timeout: 15), app.debugDescription)
    }

    func testVideoDownloadModeIsAvailableFromLibrary() throws {
        let app = launch()
        defer { app.terminate() }
        try open("downloads", app: app)
        app.buttons["downloads.settings"].tap()
        XCTAssertTrue(app.navigationBars["Download Settings"].waitForExistence(timeout: 5), app.debugDescription)
        let urlSession = app.buttons["URLSession"].firstMatch
        let standard = app.buttons["Standard"].firstMatch
        XCTAssertTrue(urlSession.exists && standard.exists, app.debugDescription)
        urlSession.tap()
        app.buttons["Done"].firstMatch.tap()
        app.buttons["downloads.settings"].tap()
        XCTAssertTrue(urlSession.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(urlSession.isSelected, app.debugDescription)
        standard.tap()
    }

    func testDownloadedVideoCanBeSavedToPhotosFromFiles() async throws {
        try await exerciseDownloadedVideo(extractingAudio: false)
    }

    func testDownloadedVideoCanExtractAudioInBothLists() async throws {
        try await exerciseDownloadedVideo(extractingAudio: true)
    }

    private func exerciseDownloadedVideo(extractingAudio: Bool) async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4"))
        let filename = "photos-video-\(UUID().uuidString.prefix(8)).mp4"
        let path = "/" + filename
        let page = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <p><a href="\(path)" download>Download video</a></p>
        """
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/index.html": Data(page.utf8), path: try Data(contentsOf: video)],
            responseHeaders: [path: ["Content-Disposition": "attachment; filename=\(filename)"]]
        )
        let root = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }

        let app = launch(fileGrid: nil, extra: ["-privacy_https_upgrade_enabled", "NO", "-is_incognito", "NO",
                                                "-browser.swipe.haptics", "NO", "-browser.swipe.sound", "NO",
                                                "-restore_last_page_on_launch", "NO"])
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("index.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let download = app.webViews.links["Download video"]
        XCTAssertTrue(download.waitForExistence(timeout: 15), app.debugDescription)
        download.tap()
        try open("downloads", app: app)
        let completed = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "downloads.open.", filename)).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 15), app.debugDescription)
        let stem = (filename as NSString).deletingPathExtension
        if extractingAudio {
            completed.press(forDuration: 0.8)
            let action = app.buttons["downloads.extract-audio"].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            action.tap()
            let audio = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "downloads.open.", stem + ".mp3")).firstMatch
            XCTAssertTrue(audio.waitForExistence(timeout: 15))
            XCTAssertTrue(completed.exists)
        }
        app.buttons["library.section.files"].tap()
        assertSelected("files", app: app)
        let grid = app.scrollViews["files.grid"]
        if grid.exists { app.buttons["files.viewMode"].tap() }
        XCTAssertTrue(app.collectionViews["files.list"].waitForExistence(timeout: 5), app.debugDescription)

        // Other tests can leave enough files to put this row outside the lazy list.
        let search = app.textFields["library.search"].firstMatch
        if search.waitForExistence(timeout: 3) {
            search.tap()
            search.typeText(stem + "\n")
        }
        let file = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "files.item." + filename)).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 15), app.debugDescription)
        file.press(forDuration: 0.8)
        if extractingAudio {
            let action = app.buttons["files.extract-audio"].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            action.tap()
            let audio = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                "files.item." + stem, ".mp3"))
            let both = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in audio.count == 2 }, object: nil)
            await fulfillment(of: [both], timeout: 15)
            XCTAssertTrue(file.exists)
            app.buttons["files.viewMode"].tap()
            XCTAssertTrue(grid.waitForExistence(timeout: 5))
            XCTAssertTrue(file.waitForExistence(timeout: 5), app.debugDescription)
            file.press(forDuration: 0.8)
            XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
            return
        }
        let save = app.buttons["Save to Photos"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5), app.debugDescription)
        save.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@",
            ["Allow", "OK", "允许", "好", "Allow Adding Photos Only", "仅允许添加照片"])).firstMatch
        let saved = app.descendants(matching: .any)["files.photo-saved"].firstMatch
        if !saved.waitForExistence(timeout: 1) {
            if allow.waitForExistence(timeout: 1) { allow.tap() }
            XCTAssertTrue(saved.waitForExistence(timeout: 12), app.debugDescription)
        }
        XCTAssertTrue(file.exists, "Saving to Photos must preserve the downloaded file")

        app.buttons["files.viewMode"].tap()
        XCTAssertTrue(grid.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(file.waitForExistence(timeout: 5), app.debugDescription)
        file.press(forDuration: 0.8)
        XCTAssertTrue(save.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testExternalPDFAndImageRenderAndStayInFiles() async throws {
        guard let path = ProcessInfo.processInfo.environment["SOULO_EXTERNAL_DOCUMENT_FIXTURES"] else {
            throw XCTSkip("Requires External-QA.pdf and External-QA.png outside the library")
        }
        let fixtures = URL(fileURLWithPath: path, isDirectory: true)
        let app = launch(); defer { app.terminate() }

        for name in ["External-QA.pdf", "External-QA.png"] {
            app.open(fixtures.appendingPathComponent(name))
            let close = app.buttons["external.document.close"]
            XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
            var screenshot = app.screenshot()
            for _ in 0..<20 {
                if previewFixtureIsVisible(in: screenshot) { break }
                try await Task.sleep(for: .milliseconds(300))
                screenshot = app.screenshot()
            }
            let shot = XCTAttachment(screenshot: screenshot)
            shot.name = "External document \(name)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertTrue(previewFixtureIsVisible(in: screenshot), "The external preview must render \(name)")
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(180))
                XCTAssertTrue(previewFixtureIsVisible(in: app.screenshot()), "The external preview must stay visible for \(name)")
            }
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        }

        try open("files", app: app)
        for name in ["External-QA.pdf", "External-QA.png"] {
            let file = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "files.item." + name)).firstMatch
            XCTAssertTrue(file.waitForExistence(timeout: 5), app.debugDescription)
        }
    }

    func testArchiveOpensPDFAndImagePreviews() async throws {
        let app = launch(); defer { app.terminate() }
        try open("files", app: app)
        let archive = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "files.item.Archive-Preview-QA.zip")).firstMatch
        guard archive.waitForExistence(timeout: 5) else { throw XCTSkip("Requires Archive-Preview-QA.zip in Downloads") }
        archive.tap()

        for name in ["Example.pdf", "Example.png"] {
            let entry = app.buttons["archive.entry.Documents/" + name]
            XCTAssertTrue(entry.waitForExistence(timeout: 6), app.debugDescription)
            entry.tap()
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
            let done = app.buttons["archive.preview.done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            var screenshot = app.screenshot()
            for _ in 0..<18 {
                if previewFixtureIsVisible(in: screenshot) { break }
                try await Task.sleep(for: .milliseconds(300))
                screenshot = app.screenshot()
            }
            let shot = XCTAttachment(screenshot: screenshot)
            shot.name = "Archive preview " + name
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertTrue(previewFixtureIsVisible(in: screenshot), "The preview must render the colored page in \(name)")
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        }

        XCTAssertTrue(app.navigationBars["Archive-Preview-QA.zip"].exists)
    }

    private func previewFixtureIsVisible(in screenshot: XCUIScreenshot) -> Bool {
        guard let image = screenshot.image.cgImage else { return false }
        // The preview fixtures have a colored background, unlike an empty Quick Look canvas.
        return [0.29, 0.40, 0.51, 0.62, 0.73].contains { fraction in
            let point = CGRect(x: image.width / 4, y: Int(Double(image.height) * fraction), width: 1, height: 1)
            guard let sample = image.cropping(to: point) else { return false }
            var pixel = [UInt8](repeating: 0, count: 4)
            return pixel.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                let red = Int(buffer[0]), green = Int(buffer[1]), blue = Int(buffer[2])
                return max(red, green, blue) - min(red, green, blue) > 40
            }
        }
    }

    func testLocalHTMLRendersWithAdjacentAssets() throws {
        let app = launch(); defer { app.terminate() }
        try open("files", app: app)
        let folder = app.buttons["files.item.HTML-Preview-QA"].firstMatch
        guard folder.waitForExistence(timeout: 5) else { throw XCTSkip("Requires the HTML preview fixture in Downloads") }
        folder.tap()
        let file = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "files.item.preview.html")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 5), app.debugDescription)
        file.tap()

        let page = app.webViews.containing(.staticText, identifier: "Local HTML preview").firstMatch
        let heading = page.staticTexts["Local HTML preview"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(page.staticTexts["Stylesheet did not load"].exists)
        page.buttons["Run local script"].tap()
        XCTAssertTrue(page.staticTexts["Local script ran"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testImportsPhotoAndVideoFromTheSystemPicker() throws {
        guard ProcessInfo.processInfo.environment["SOULO_ALBUM_IMPORT_FIXTURE"] == "1" else {
            throw XCTSkip("Requires a JPEG and a video seeded as the two newest assets")
        }
        continueAfterFailure = false
        let app = launch(); defer { app.terminate() }
        try open("files", app: app)
        app.buttons["files.import"].firstMatch.tap()
        let importPhotos = app.buttons["Import Photos"].firstMatch
        XCTAssertTrue(importPhotos.waitForExistence(timeout: 5), app.debugDescription)
        importPhotos.tap()

        let assets = app.images.matching(identifier: "PXGGridLayout-Info")
        let latest = assets.element(boundBy: 0), next = assets.element(boundBy: 1)
        XCTAssertTrue(next.waitForExistence(timeout: 10), app.debugDescription)
        let labels = [latest.label, next.label]
        XCTAssertTrue(labels.contains { $0.hasPrefix("Photo,") || $0.hasPrefix("照片,") }, app.debugDescription)
        XCTAssertTrue(labels.contains { $0.hasPrefix("Video,") || $0.hasPrefix("视频,") }, app.debugDescription)
        latest.tap()
        next.tap()
        let addSelection = app.buttons.matching(NSPredicate(format: "label IN %@", ["Add", "添加"])).firstMatch
        XCTAssertTrue(addSelection.waitForExistence(timeout: 5), app.debugDescription)
        addSelection.tap()

        let photo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label MATCHES[c] %@",
            "files.item.", ".*\\.jpe?g,.*")).firstMatch
        let video = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label MATCHES[c] %@",
            "files.item.", ".*\\.(mp4|mov),.*")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(video.waitForExistence(timeout: 15), app.debugDescription)
    }

    func testTransfersImportedAlbumFilesOverWiFi() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let photoPath = environment["SOULO_ALBUM_PHOTO_PATH"],
              let videoPath = environment["SOULO_ALBUM_VIDEO_PATH"] else {
            throw XCTSkip("Requires the imported album fixtures and a Wi-Fi interface")
        }
        continueAfterFailure = false
        let app = launch(extra: ["-wifi.requiresPairing", "NO"]); defer { app.terminate() }
        try open("files", app: app)
        app.buttons["files.wifi"].tap()
        let start = app.buttons["Start transfer"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5), app.debugDescription)
        start.tap()
        let address = app.buttons["Copy address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), app.debugDescription)
        let base = try XCTUnwrap(URL(string: try XCTUnwrap(address.value as? String)))

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var pairing = URLRequest(url: base.appendingPathComponent("pair"), timeoutInterval: 5)
        pairing.httpMethod = "POST"
        let (_, authorization) = try await session.data(for: pairing)
        XCTAssertEqual((authorization as? HTTPURLResponse)?.statusCode, 200)
        for (name, path) in [("album-fixture-photo.jpeg", photoPath), ("album-fixture-video.mp4", videoPath)] {
            var components = try XCTUnwrap(URLComponents(url: base.appendingPathComponent("file"), resolvingAgainstBaseURL: false))
            components.queryItems = [URLQueryItem(name: "name", value: name)]
            let request = URLRequest(url: try XCTUnwrap(components.url), timeoutInterval: 10)
            let (received, response) = try await session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(received, try Data(contentsOf: URL(fileURLWithPath: path)))
        }
    }

    func testWiFiSharesOnlyPhotosChosenInTheSystemPickerWithoutPairingByDefault() async throws {
        guard let path = ProcessInfo.processInfo.environment["SOULO_WIFI_LIBRARY_FIXTURE"] else {
            throw XCTSkip("Requires a simulator with a seeded photo as the newest asset")
        }
        let fixture = URL(fileURLWithPath: path)
        let app = launch(); defer { app.terminate() }
        try open("files", app: app)
        app.buttons["files.wifi"].tap()
        let pairing = app.switches["wifi.requires-pairing"].firstMatch
        let shareAlbum = app.buttons["wifi.share-album"].firstMatch
        XCTAssertTrue(pairing.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(pairing.value as? String, "0")

        let duration = app.descendants(matching: .any)["wifi.session-duration"].firstMatch
        let initialDuration = try XCTUnwrap(duration.value as? String)
        duration.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.5)).tap()
        XCTAssertNotEqual(duration.value as? String, initialDuration)
        duration.coordinate(withNormalizedOffset: CGVector(dx: 0.13, dy: 0.5)).tap()
        XCTAssertEqual(duration.value as? String, initialDuration)

        if !shareAlbum.isHittable { app.swipeUp() }
        shareAlbum.tap()
        let newestAsset = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(newestAsset.waitForExistence(timeout: 10), app.debugDescription)
        newestAsset.tap()
        let addPhoto = app.buttons.matching(NSPredicate(format: "identifier == %@", "Add")).firstMatch
        XCTAssertTrue(addPhoto.waitForExistence(timeout: 5), app.debugDescription)
        addPhoto.tap()
        XCTAssertTrue(app.staticTexts["1 selected"].waitForExistence(timeout: 8), app.debugDescription)

        let start = app.buttons["Start transfer"].firstMatch
        if !start.isHittable { app.swipeUp() }
        start.tap()
        let address = app.buttons["Copy address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Copy pairing code"].exists)
        let base = try XCTUnwrap(URL(string: try XCTUnwrap(address.value as? String)))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var connect = URLRequest(url: base.appendingPathComponent("pair"), timeoutInterval: 5)
        connect.httpMethod = "POST"
        let (_, activation) = try await session.data(for: connect)
        XCTAssertEqual((activation as? HTTPURLResponse)?.statusCode, 200)
        let (_, beforeExtension) = try await session.data(from: base.appendingPathComponent("session"))
        let timeBefore = try XCTUnwrap((beforeExtension as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Soulo-Session-Seconds").flatMap(Int.init))
        let extend = app.buttons["wifi.extend-session"].firstMatch
        XCTAssertTrue(extend.waitForExistence(timeout: 5), app.debugDescription)
        extend.tap()
        let (_, afterExtension) = try await session.data(from: base.appendingPathComponent("session"))
        let timeAfter = try XCTUnwrap((afterExtension as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Soulo-Session-Seconds").flatMap(Int.init))
        XCTAssertGreaterThan(timeAfter - timeBefore, 850)
        let (listing, response) = try await session.data(from: base.appendingPathComponent("photos"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let page = try XCTUnwrap(JSONSerialization.jsonObject(with: listing) as? [String: Any])
        let items = try XCTUnwrap(page["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 1, "The transfer exposes only the photo chosen in the picker")
        let item = try XCTUnwrap(items.first)
        let id = try XCTUnwrap(item["id"] as? String)
        for (endpoint, large) in [("photo-preview", false), ("photo-preview", true), ("photo", false)] {
            var components = try XCTUnwrap(URLComponents(url: base.appendingPathComponent(endpoint), resolvingAgainstBaseURL: false))
            components.queryItems = [URLQueryItem(name: "id", value: id)]
            if large { components.queryItems?.append(URLQueryItem(name: "size", value: "large")) }
            let request = try URLRequest(url: XCTUnwrap(components.url), timeoutInterval: 10)
            let (data, response) = try await session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertNotNil(UIImage(data: data))
            if endpoint == "photo" { XCTAssertEqual(data, try Data(contentsOf: fixture)) }
        }
    }

    func testQuickLinkAppearancePreview() throws {
        let app = launch(extra: ["-restore_last_page_on_launch", "NO", "-app_language", "zh-Hans"])
        defer { app.terminate() }
        try open("bookmarks", app: app)
        app.buttons["favorites.manage"].tap()
        app.buttons["favorites.quick-links"].firstMatch.tap()
        let names = app.switches["quick-links.names"].firstMatch
        XCTAssertTrue(names.waitForExistence(timeout: 5))
        let original = names.value as? String
        let slider = app.descendants(matching: .any)["quick-links.size"].firstMatch
        XCTAssertTrue(slider.exists)
        let toggle = names.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
        toggle.tap()
        XCTAssertNotEqual(names.value as? String, original)
        toggle.tap()
        XCTAssertEqual(names.value as? String, original)
        let current = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' pt'")).firstMatch
        let size = try XCTUnwrap(Double(current.label.split(separator: " ").first.map(String.init) ?? ""))
        let target = size == 40 ? 20 : 40
        slider.coordinate(withNormalizedOffset: CGVector(dx: target == 20 ? 0.01 : 0.99, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["\(target) pt"].waitForExistence(timeout: 3))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "quick-appearance"
        shot.lifetime = .keepAlways
        add(shot)
        let items = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'quick-links.item.'"))
        let order = items.allElementsBoundByIndex.map(\.identifier)
        let wrap = app.switches["quick-links.wrap"].firstMatch
        if wrap.value as? String == "1" {
            wrap.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        XCTAssertEqual(wrap.value as? String, "0")
        let reset = app.buttons["quick-links.reset"].firstMatch
        XCTAssertTrue(reset.isHittable)
        reset.tap()
        XCTAssertTrue(app.staticTexts["24 pt"].waitForExistence(timeout: 3))
        XCTAssertEqual(names.value as? String, "1")
        XCTAssertEqual(wrap.value as? String, "1")
        XCTAssertEqual(items.allElementsBoundByIndex.map(\.identifier), order)
        let restored = XCTAttachment(screenshot: app.screenshot())
        restored.name = "quick-links-restored"
        restored.lifetime = .keepAlways
        add(restored)
        slider.coordinate(withNormalizedOffset: CGVector(dx: (size - 20) / 20, dy: 0.5)).tap()
    }

    func testManualQuickLinkStaysOutsideBookmarks() throws {
        let app = launch(appearance: "dark", extra: ["-restore_last_page_on_launch", "NO", "-is_incognito", "NO",
                                                    "-show_bookmarks_on_home", "YES"])
        defer { app.terminate() }
        let suffix = String(UUID().uuidString.prefix(6)).lowercased()
        let name = "Link " + suffix
        let address = "site-" + suffix + ".example"
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        func openManager() throws {
            try open("bookmarks", app: app)
            app.buttons["favorites.manage"].tap()
            app.buttons["favorites.quick-links"].firstMatch.tap()
        }
        try openManager()
        let plus = app.descendants(matching: .any)["quick-links.add"].firstMatch
        let done = app.buttons["quick-links.done"]
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                                       "quick-links.item.", name)).firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
        plus.tap()
        app.segmentedControls.buttons["Custom"].firstMatch.tap()
        let title = app.textFields["quick-links.manual.title"]
        let url = app.textFields["quick-links.manual.url"]
        let save = app.buttons["quick-links.manual.save"]
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        XCTAssertFalse(save.isEnabled)
        title.tap()
        title.typeText(name)
        url.tap()
        url.typeText(address)
        XCTAssertTrue(save.isEnabled)
        capture("Manual quick link")
        save.tap()
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        done.tap()
        let filter = app.textFields["favorites.search"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        filter.typeText(suffix + "\n")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                "favorites.bookmark.", suffix)).firstMatch
        XCTAssertFalse(row.exists)
        app.terminate()
        app.launch()
        let link = app.webViews.links[name].firstMatch
        if link.waitForExistence(timeout: 3) {
            link.press(forDuration: 0.5)
            let manage = app.webViews.buttons["Manage Quick Links"].firstMatch
            XCTAssertTrue(manage.waitForExistence(timeout: 2))
            capture("Pinned quick link menu")
            XCTAssertTrue(app.webViews.buttons["Remove from Quick Links"].firstMatch.isHittable)
            manage.tap()
            let webDone = app.webViews.buttons["Done"].firstMatch
            XCTAssertTrue(webDone.waitForExistence(timeout: 4))
            webDone.tap()
            XCTAssertTrue(link.waitForExistence(timeout: 4))
        } else {
            XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 4))
        }
        try openManager()
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        let field = app.descendants(matching: .any)["favorites.editor.address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertTrue((field.value as? String)?.contains(address) == true)
        app.buttons["Cancel"].firstMatch.tap()
        item.press(forDuration: 0.8)
        app.buttons["Remove from Quick Links"].firstMatch.tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5))
        done.tap()
    }

    func testQuickLinksFromBookmarksSearchDragRemoveAndKeepOriginal() throws {
        let app = launch(appearance: "dark")
        defer { app.terminate() }
        try open("bookmarks", app: app)
        let manage = app.buttons["favorites.manage"]
        let suffix = String(UUID().uuidString.prefix(6))
        let first = "First" + suffix, second = "Second" + suffix
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        func addBookmark(_ title: String, choice: String) {
            manage.tap()
            app.buttons["favorites.add"].firstMatch.tap()
            let field = app.textFields["favorites.editor.title"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(title)
            let url = app.descendants(matching: .any)["favorites.editor.address"].firstMatch
            url.tap()
            url.typeText("example.org/" + title)
            app.buttons["favorites.editor.save"].tap()
            XCTAssertTrue(app.buttons["bookmark.toast." + choice].waitForExistence(timeout: 5), app.debugDescription)
            capture("bookmark-saved-" + choice)
            app.buttons["bookmark.toast." + choice].tap()
        }
        func item(_ title: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                "quick-links.item.", title)).firstMatch
        }
        func bookmark(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "favorites.bookmark.", title)).firstMatch
        }
        let done = app.buttons["quick-links.done"]
        let plus = app.descendants(matching: .any)["quick-links.add"].firstMatch
        addBookmark(first, choice: "dismiss")
        addBookmark(second, choice: "manage")
        XCTAssertTrue(plus.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(item(first).exists)
        XCTAssertFalse(item(second).exists)
        plus.tap()
        let search = app.textFields["quick-links.picker.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(suffix)
        for title in [first, second] {
            let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "quick-links.pick.", title)).firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(result.isEnabled)
            result.tap()
            XCTAssertTrue(result.isSelected)
            XCTAssertFalse(result.isEnabled)
            XCTAssertEqual(search.value as? String, suffix)
        }
        capture("choose-quick-links")
        let finish = app.buttons["quick-links.picker.done"]
        XCTAssertTrue(finish.isHittable)
        XCTAssertLessThan(finish.frame.midX, app.frame.midX)
        finish.tap()
        XCTAssertTrue(item(second).waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(item(first).exists)
        item(first).press(forDuration: 0.65, thenDragTo: item(second), withVelocity: .slow, thenHoldForDuration: 0.3)
        done.tap()
        manage.tap()
        capture("bookmarks-menu")
        app.buttons["favorites.quick-links"].firstMatch.tap()
        XCTAssertTrue(item(second).waitForExistence(timeout: 5))
        func precedes(_ a: XCUIElement, _ b: XCUIElement) -> Bool {
            a.frame.midY < b.frame.midY || (a.frame.midY == b.frame.midY && a.frame.midX < b.frame.midX)
        }
        capture("quick-links-reordered")
        XCTAssertTrue(precedes(item(second), item(first)))
        XCTAssertTrue(precedes(item(first), plus))
        for title in [first, second] {
            item(title).press(forDuration: 1)
            let remove = app.buttons["Remove from Quick Links"].firstMatch
            XCTAssertTrue(remove.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Delete"].exists)
            remove.tap()
            XCTAssertTrue(item(title).waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(plus.exists)
        done.tap()
        // Existing folders can put the fixture rows behind the selection bar.
        let filter = app.textFields["favorites.search"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        filter.typeText(suffix + "\n")
        XCTAssertTrue(bookmark(first).waitForExistence(timeout: 5))
        XCTAssertTrue(bookmark(second).exists)
        manage.tap()
        app.buttons["favorites.select"].firstMatch.tap()
        bookmark(first).tap()
        bookmark(second).tap()
        XCTAssertTrue(bookmark(first).isSelected && bookmark(second).isSelected)
        app.buttons["favorites.deleteSelected"].tap()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(bookmark(first).waitForNonExistence(timeout: 5))
        XCTAssertFalse(bookmark(second).exists)
    }

    func testAddSortAndDeleteBookmarkFolders() throws {
        let app = launch()
        defer { app.terminate() }
        try open("bookmarks", app: app)
        let manage = app.buttons["favorites.manage"]
        let suffix = UUID().uuidString.prefix(6)
        func folder(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        }
        func createFolder(_ name: String) {
            manage.tap()
            app.buttons["New Folder"].firstMatch.tap()
            let prompt = app.alerts.firstMatch
            let field = prompt.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(name)
            prompt.buttons["Done"].tap()
            if !prompt.waitForNonExistence(timeout: 2) { prompt.buttons["Done"].tap() }
            XCTAssertTrue(folder(name).waitForExistence(timeout: 5))
        }
        func add(_ title: String) {
            manage.tap()
            app.buttons["favorites.add"].firstMatch.tap()
            let name = app.textFields["favorites.editor.title"]
            XCTAssertTrue(name.waitForExistence(timeout: 4))
            name.tap()
            name.typeText(title)
            let field = app.descendants(matching: .any)["favorites.editor.address"].firstMatch
            field.tap()
            field.typeText("example.org/" + title)
            app.buttons["favorites.editor.save"].firstMatch.tap()
            XCTAssertTrue(name.waitForNonExistence(timeout: 5))
            app.buttons["bookmark.toast.dismiss"].tap()
        }
        func sort(_ name: String) {
            manage.tap()
            app.buttons["favorites.sort"].firstMatch.tap()
            app.buttons[name].firstMatch.tap()
        }
        let main = "Main-" + suffix, left = "Left-" + suffix, right = "Right-" + suffix
        createFolder(main)
        folder(main).tap()
        createFolder(left)
        createFolder(right)
        add("Alpha")
        add("Zulu")
        let alpha = folder("Alpha"), zulu = folder("Zulu")
        XCTAssertTrue(alpha.waitForExistence(timeout: 4))
        sort("Name A–Z")
        XCTAssertLessThan(alpha.frame.midY, zulu.frame.midY)
        sort("Newest first")
        XCTAssertLessThan(zulu.frame.midY, alpha.frame.midY)
        sort("Manual order")
        let done = app.buttons["favorites.order.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 4))
        // The inset list keeps its reorder handles a fixed distance from the
        // trailing edge, independent of the width of the button label.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0))
            .withOffset(CGVector(dx: -48, dy: zulu.frame.midY - app.frame.minY))
        start.press(forDuration: 0.55, thenDragTo: start.withOffset(CGVector(dx: 0, dy: alpha.frame.maxY - zulu.frame.midY - 5)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertLessThan(alpha.frame.midY, zulu.frame.midY, app.debugDescription)
        done.tap()
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        XCTAssertLessThan(alpha.frame.midY, zulu.frame.midY)
        manage.tap()
        app.buttons["favorites.select"].firstMatch.tap()
        folder(left).tap()
        folder(right).tap()
        alpha.tap()
        let remove = app.buttons["favorites.deleteSelected"]
        XCTAssertTrue(remove.isEnabled)
        remove.tap()
        let confirm = app.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        if app.buttons["Cancel"].firstMatch.exists {
            app.buttons["Cancel"].firstMatch.tap()
            XCTAssertTrue(folder(left).exists && folder(right).exists)
            remove.tap()
        }
        confirm.tap()
        XCTAssertTrue(folder(left).waitForNonExistence(timeout: 4))
        XCTAssertFalse(folder(right).exists)
        XCTAssertFalse(alpha.exists)
        XCTAssertTrue(zulu.exists)
        app.buttons["favorites.parent"].tap()
        folder(main).swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        app.alerts["Delete Folder?"].buttons["Delete with Contents"].firstMatch.tap()
    }

    func testBookmarksMenuOmitsOfflineReading() throws {
        let app = launch(); defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://bookmarks")))
        let manage = app.buttons["favorites.manage"]
        XCTAssertTrue(manage.waitForExistence(timeout: 10)); manage.tap()
        XCTAssertTrue(app.buttons["New Folder"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Reading list"].exists)
    }

    func testDeleteBookmarksAfterKeepingFolderContents() async throws {
        try await withBookmarkFolder { app, folder, titles, _, _ in
            folder.swipeLeft()
            app.buttons["Delete"].firstMatch.tap()
            let keep = app.alerts["Delete Folder?"].buttons["Keep Contents"]
            XCTAssertTrue(keep.waitForExistence(timeout: 4))
            keep.tap()
            XCTAssertTrue(folder.waitForNonExistence(timeout: 5))
            for (index, title) in titles.enumerated() {
                let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                    "favorites.bookmark.", title)).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 5))
                if index == 0 {
                    let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
                    start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -144, dy: 0)),
                                withVelocity: .slow, thenHoldForDuration: 0.1)
                } else { row.press(forDuration: 0.8) }
                let remove = app.buttons["Delete"].firstMatch
                XCTAssertTrue(remove.waitForExistence(timeout: 4))
                remove.tap()
                XCTAssertTrue(row.waitForNonExistence(timeout: 5))
                XCTAssertTrue(app.buttons["favorites.manage"].waitForExistence(timeout: 4))
            }
        }
    }

    func testOpenAllInBookmarkFolderPreservesCurrentPageAndLoadsBothTabs() async throws {
        try await withBookmarkFolder { app, folder, titles, tabs, original in
            folder.press(forDuration: 0.8)
            app.buttons["Open All"].firstMatch.tap()
            let heading = app.webViews.staticTexts.matching(NSPredicate(format: "label IN %@", titles)).firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(tabs.label, "\(original + 2) Tabs")
            let other = try XCTUnwrap(titles.first { $0 != heading.label })
            tabs.tap()
            app.buttons["tabs.options"].tap()
            app.buttons["tabs.open-search"].tap()
            let filter = app.textFields["tabs.search"]
            XCTAssertTrue(filter.waitForExistence(timeout: 5))
            filter.tap()
            filter.typeText(other)
            // A deferred tab has no snapshot until its first visit.
            let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                                       "tabs.card.", other)).firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
            card.tap()
            XCTAssertTrue(app.webViews.staticTexts[other].waitForExistence(timeout: 10))
        }
    }

    private func withBookmarkFolder(_ check: (XCUIApplication, XCUIElement, [String], XCUIElement, Int) throws -> Void) async throws {
        let suffix = UUID().uuidString.prefix(6)
        let name = "Group-\(suffix)"
        let titles = ["First-\(suffix)", "Second-\(suffix)"]
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/one": Data("<title>\(titles[0])</title><h1>\(titles[0])</h1><a href='/two'>Next</a>".utf8),
            "/two": Data("<title>\(titles[1])</title><h1>\(titles[1])</h1><a href='/source'>Source</a>".utf8),
            "/source": Data("<title>Source</title><h1>Keep this page</h1>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let app = launch(extra: ["-is_incognito", "NO", "-privacy_https_upgrade_enabled", "NO",
                                 "-soulo_primary_browser_window_id", UUID().uuidString,
                                 "-show_bookmarks_on_home", "YES", "-tab_overview_grouped", "NO", "-browser_toolbar_actions", "(home,bookmark,library,tabs)"])
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("one").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        for (index, title) in titles.enumerated() {
            XCTAssertTrue(app.webViews.staticTexts[title].waitForExistence(timeout: 15))
            app.buttons["browser.action.bookmark"].tap()
            app.buttons["bookmark.toast.dismiss"].tap()
            app.webViews.links[index == 0 ? "Next" : "Source"].firstMatch.tap()
        }
        XCTAssertTrue(app.webViews.staticTexts["Keep this page"].waitForExistence(timeout: 10))
        let tabs = app.buttons["browser.tabs"]
        let original = try XCTUnwrap(Int(tabs.label.split(separator: " ").first.map(String.init) ?? ""))
        app.buttons["Library"].firstMatch.tap()
        app.buttons["favorites.manage"].tap()
        app.buttons["New Folder"].firstMatch.tap()
        app.alerts.textFields.firstMatch.typeText(name)
        app.alerts.buttons["Done"].tap()
        let folder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        for title in titles {
            let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "favorites.bookmark.", title)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
            let start = item.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -144, dy: 0)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
            app.buttons["Move to Folder"].firstMatch.tap()
            let destination = app.buttons[name].firstMatch
            XCTAssertTrue(destination.waitForExistence(timeout: 5))
            destination.tap()
            XCTAssertTrue(item.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        try check(app, folder, titles, tabs, original)
    }

    func testBookmarkFolderDeletionOffersKeepDeleteAndCancel() throws {
        let app = launch(); defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://bookmarks")))
        let manage = app.buttons["favorites.manage"]
        XCTAssertTrue(manage.waitForExistence(timeout: 10))
        let suffix = UUID().uuidString.prefix(8)
        let parentName = "Parent-\(suffix)", childName = "Child-\(suffix)", leafName = "Leaf-\(suffix)"

        func folder(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        }
        func createFolder(_ name: String) {
            manage.tap()
            app.buttons["New Folder"].firstMatch.tap()
            let prompt = app.alerts.firstMatch
            let field = prompt.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(name)
            let save = prompt.buttons["Done"]
            save.tap()
            if !prompt.waitForNonExistence(timeout: 2) { save.tap() }
            XCTAssertTrue(folder(name).waitForExistence(timeout: 5), app.debugDescription)
        }
        func showDeleteAlert(for name: String) -> XCUIElement {
            folder(name).swipeLeft()
            app.buttons["Delete"].firstMatch.tap()
            let alert = app.alerts["Delete Folder?"]
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            return alert
        }

        createFolder(parentName)
        folder(parentName).tap()
        createFolder(childName)
        folder(childName).tap()
        createFolder(leafName)
        folder(leafName).swipeLeft()
        let rename = app.buttons["Rename"].firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 4))
        let visibleRow = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: app.frame.width * 0.23, dy: folder(leafName).frame.midY - app.frame.minY))
        visibleRow.press(forDuration: 0.05, thenDragTo: visibleRow.withOffset(CGVector(dx: 210, dy: 0)))
        XCTAssertTrue(rename.waitForNonExistence(timeout: 4))
        XCTAssertTrue(folder(leafName).exists)
        folder(leafName).swipeRight()
        XCTAssertTrue(folder(childName).waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["favorites.parent"].exists)
        page(left: false, app: app)
        XCTAssertTrue(folder(parentName).waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["favorites.parent"].exists)
        assertSelected("bookmarks", app: app)

        showDeleteAlert(for: parentName).buttons["Cancel"].tap()
        XCTAssertTrue(folder(parentName).exists)
        showDeleteAlert(for: parentName).buttons["Keep Contents"].tap()
        XCTAssertTrue(folder(parentName).waitForNonExistence(timeout: 5))
        XCTAssertTrue(folder(childName).waitForExistence(timeout: 5))

        showDeleteAlert(for: childName).buttons["Delete with Contents"].tap()
        XCTAssertTrue(folder(childName).waitForNonExistence(timeout: 5))
        let search = app.textFields["favorites.search"]
        search.tap()
        search.typeText(leafName)
        XCTAssertFalse(folder(leafName).exists)
    }

    func testLongPressLibraryTabOpensTheOrderEditor() throws {
        let app = launch(); defer { app.terminate() }
        try open("bookmarks", app: app)
        let filesTab = app.buttons["library.section.files"]
        filesTab.press(forDuration: 0.8)
        let row = app.descendants(matching: .any)["library.sort.files"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        assertSelected("bookmarks", app: app)

        filesTab.press(forDuration: 0.8)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let bookmarks = app.descendants(matching: .any)["library.sort.bookmarks"].firstMatch
        let handle = app.descendants(matching: .any)["library.sort.handle.files"].firstMatch
        XCTAssertTrue(handle.exists, app.debugDescription)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let source = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let target = origin.withOffset(CGVector(dx: handle.frame.midX, dy: bookmarks.frame.midY - 8))
        source.press(forDuration: 0.12, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertLessThan(row.frame.midY, bookmarks.frame.midY, app.debugDescription)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        assertSelected("bookmarks", app: app)
        let bookmarksTab = app.buttons["library.section.bookmarks"]
        XCTAssertLessThan(filesTab.frame.midX, bookmarksTab.frame.midX)
        app.terminate(); app.launch()
        try open("bookmarks", app: app)
        XCTAssertLessThan(filesTab.frame.midX, bookmarksTab.frame.midX)
        filesTab.tap()
        assertSelected("files", app: app)
    }

    func testFolderSwipeActionsTakePriorityOverPagingAndCanDelete() throws {
        let app = launch(); defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://bookmarks")))
        XCTAssertTrue(app.buttons["favorites.manage"].waitForExistence(timeout: 10))
        let name = "Swipe QA " + UUID().uuidString.prefix(6)
        app.buttons["favorites.manage"].tap(); app.buttons["New Folder"].firstMatch.tap()
        let input = app.alerts.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.typeText(name)
        app.alerts.buttons["Done"].tap()
        let folder = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        let start = folder.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        let end = folder.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["Delete"].firstMatch.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.buttons["Rename"].firstMatch.exists)
        XCTAssertTrue(app.buttons["library.section.bookmarks"].isSelected, "A row swipe must not switch library pages")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "library-folder-native-swipe"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["Delete"].firstMatch.tap(); app.alerts.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(folder.waitForNonExistence(timeout: 5))
    }

    func testFileSwipeRestoresBeforePagingAndCanDelete() throws {
        let app = launch(); defer { app.terminate() }
        try open("files", app: app)
        let file = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@ OR label CONTAINS %@",
            "files.item.Swipe-QA.txt", "Swipe-QA.txt")).firstMatch
        guard file.waitForExistence(timeout: 5) else { throw XCTSkip("Requires an opt-in Swipe-QA.txt fixture in Downloads") }
        func swipe(from: CGFloat, to: CGFloat) {
            file.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5)).press(forDuration: 0.05,
                thenDragTo: file.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5)),
                withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        swipe(from: 0.85, to: 0.4)
        let action = app.buttons["Delete"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 3), "A file's trailing swipe must reveal its action")
        assertSelected("files", app: app)
        swipe(from: 0.25, to: 0.95)
        XCTAssertTrue(action.waitForNonExistence(timeout: 3), "The first leading swipe must restore the row")
        assertSelected("files", app: app)
        swipe(from: 0.25, to: 0.95)
        assertSelected("downloads", app: app)
        app.buttons["library.section.files"].tap()
        assertSelected("files", app: app)
        swipe(from: 0.85, to: 0.4)
        XCTAssertTrue(action.waitForExistence(timeout: 3))
        action.tap()
        let confirmation = app.buttons["Delete"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.tap()
        XCTAssertTrue(file.waitForNonExistence(timeout: 5), "The file's swipe action must complete deletion")
    }

    func testAirPlayFromSouloKeepsTheDefaultPlayerPreference() throws {
        let app = launch()
        func openVideo() throws {
            try open("files", app: app)
            let folder = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item.Player-QA")).firstMatch
            guard folder.waitForExistence(timeout: 5) else { throw XCTSkip("Requires opt-in playback fixtures") }
            folder.tap()
            app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item.01.mp4")).firstMatch.tap()
            XCTAssertTrue(app.buttons["media.mkv.fullscreen"].waitForExistence(timeout: 10))
        }
        try openVideo()
        app.buttons["media.file.airplay"].tap()
        XCTAssertTrue(app.otherElements["media.preview"].waitForExistence(timeout: 10), "AirPlay-compatible media must hand off to the system player")
        // Give the OS route picker time to present after the native asset and
        // its view have attached; the simulator may not offer any receivers.
        Thread.sleep(forTimeInterval: 3)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "AirPlay device selection after switching from Soulo"; shot.lifetime = .keepAlways; add(shot)
        let picker = app.descendants(matching: .any)["media.airplay.routePicker"].firstMatch
        if picker.exists {
            picker.tap()
            Thread.sleep(forTimeInterval: 1)
            let routes = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            routes.name = "System AirPlay route picker"; routes.lifetime = .keepAlways; add(routes)
        }
        app.terminate(); app.launch()
        try openVideo()
        XCTAssertFalse(app.buttons["media.file.player"].exists)
        XCTAssertTrue(app.buttons["media.file.airplay"].exists, "A new session must use automatic selection after casting")
    }

    func testMusicPlayerEdgeSwipeKeepsPlayingAndReturnsToTheFolder() throws {
        let app = launch()
        defer { app.terminate() }
        try open("files", app: app)
        let folder = app.buttons["files.item.Music-QA"]
        guard folder.waitForExistence(timeout: 5) else { throw XCTSkip("Requires opt-in Music-QA fixtures") }
        folder.tap()
        let file = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item.01.mp3")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        file.tap()
        let timeline = app.sliders["media.music.timeline"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 10))
        timeline.adjust(toNormalizedSliderPosition: 0.55)
        let close = app.buttons["media.music.close"]
        XCTAssertTrue(close.isHittable)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.45))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.46))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(file.waitForExistence(timeout: 5), "Return exactly one level to the current folder")
        let pause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "media.mini-player", "Pause"))
        XCTAssertTrue(pause.firstMatch.waitForExistence(timeout: 5))
    }

    func testMusicPlayerUpdatesTrackArtworkAndKeepsPlayingWhenClosed() throws {
        let app = launch(); defer { app.terminate() }
        try open("files", app: app)
        let folder = app.buttons["files.item.Music-QA"]
        guard folder.waitForExistence(timeout: 5) else { throw XCTSkip("Requires opt-in Music-QA fixtures") }
        folder.tap()
        let firstFile = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item.01.mp3")).firstMatch
        firstFile.tap()

        let title = app.staticTexts["media.music.title"]
        let timeline = app.sliders["media.music.timeline"]
        func checkTrack(_ name: String, screenshot: String) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                title.exists && title.label == name && timeline.exists && timeline.isEnabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed, app.debugDescription)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = screenshot; shot.lifetime = .keepAlways; add(shot)
        }
        checkTrack("After the Rain", screenshot: "Music - First Embedded Cover")
        app.buttons["media.music.next"].tap()
        checkTrack("Sunlit Window", screenshot: "Music - Second Embedded Cover")
        app.buttons["media.music.queue"].tap()
        app.buttons["media.music.queue.2"].tap()
        checkTrack("03 Quiet Evening", screenshot: "Music - Illustration Cover")
        app.buttons["media.music.close"].tap()
        XCTAssertTrue(firstFile.waitForExistence(timeout: 5), app.debugDescription)
        let pause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "media.mini-player", "Pause"))
        XCTAssertTrue(pause.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }

    private func launch(appearance: String = "light", fileGrid: Bool? = false, extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", appearance,
            "-wallpaper_source", "gradient", "-wallpaper_gradient_id", "dawn",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
            "-icloud_sync_enabled", "NO", "-icloud_bookmarks_sync_enabled", "NO", "-review.requestedOnce", "YES"]
        if let fileGrid { app.launchArguments += ["-files.gridView", fileGrid ? "YES" : "NO"] }
        app.launchArguments += extra
        app.launch()
        return app
    }

    private func open(_ section: String, app: XCUIApplication) throws {
        app.open(try XCTUnwrap(URL(string: "soulo://" + section)))
        assertSelected(section, app: app)
    }

    private func assertSelected(_ section: String, app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons["library.section." + section]
        XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in button.isSelected }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed, app.debugDescription, file: file, line: line)
        if section != "files" {
            let page = app.collectionViews.matching(NSPredicate(format: "identifier != %@", "library.pages")).firstMatch
            let viewport = app.descendants(matching: .any)["library.pages"].firstMatch
            let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                page.exists && abs(page.frame.midX - viewport.frame.midX) < 1.5
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [aligned], timeout: 5), .completed, "Selected content must be on screen: " + app.debugDescription, file: file, line: line)
        }
        for other in sections where other != section {
            XCTAssertFalse(app.buttons["library.section." + other].isSelected, file: file, line: line)
        }
    }

    private func page(left: Bool, app: XCUIApplication) {
        let viewport = app.descendants(matching: .any)["library.pages"].firstMatch
        XCTAssertTrue(viewport.waitForExistence(timeout: 5), app.debugDescription)
        // Start outside the inset row's swipe actions. A rightward page drag
        // begins well inside the viewport, away from the navigation edge.
        let start = viewport.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.97 : 0.25, dy: 0.7))
        let end = viewport.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.15 : 0.95, dy: 0.7))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.05)
    }

    func testSwipingAndTappingKeepPageSelectionAndToolbarInSync() throws {
        let app = launch(); defer { app.terminate() }
        try open("bookmarks", app: app)
        let tabs = sections.map { app.buttons["library.section." + $0] }
        let tabFrames = tabs.map(\.frame)
        let viewport = app.descendants(matching: .any)["library.pages"].firstMatch
        func searchRow(_ section: String) -> XCUIElement {
            let search = ["bookmarks": "favorites.search", "history": "history.search"][section] ?? "library.search"
            return app.collectionViews.cells.containing(.textField, identifier: search).firstMatch
        }
        let firstRow = searchRow("bookmarks")
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5))
        let rowWidth = firstRow.frame.width
        for tab in tabs { XCTAssertGreaterThanOrEqual(tab.frame.height, 44) }
        func assertLayout(_ section: String) {
            let row = searchRow(section)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertEqual(row.frame.width, rowWidth, accuracy: 1, section)
            XCTAssertEqual(row.frame.midX, viewport.frame.midX, accuracy: 1, section)
            for (tab, baseline) in zip(tabs, tabFrames) {
                let frame = tab.frame
                XCTAssertEqual(frame.minX, baseline.minX, accuracy: 0.5, section)
                XCTAssertEqual(frame.minY, baseline.minY, accuracy: 0.5, section)
                XCTAssertEqual(frame.width, baseline.width, accuracy: 0.5, section)
                XCTAssertEqual(frame.height, baseline.height, accuracy: 0.5, section)
            }
        }
        assertLayout("bookmarks")
        XCTAssertTrue(app.buttons["favorites.manage"].exists)
        XCTAssertFalse(app.buttons["files.import"].exists)
        for section in sections.dropFirst() {
            page(left: true, app: app)
            assertSelected(section, app: app)
            assertLayout(section)
        }
        XCTAssertTrue(app.buttons["files.import"].exists)
        XCTAssertFalse(app.buttons["favorites.manage"].exists)
        for section in sections.dropLast().reversed() {
            page(left: false, app: app)
            assertSelected(section, app: app)
        }
        app.buttons["library.section.files"].tap()
        assertSelected("files", app: app)
        XCTAssertTrue(app.buttons["files.viewMode"].exists)
        app.buttons["library.section.history"].tap()
        assertSelected("history", app: app)
        XCTAssertFalse(app.buttons["files.viewMode"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Library after swipes and tab taps"; shot.lifetime = .keepAlways; add(shot)
    }

    func testWebHistorySwipeBookmarkAndShare() async throws {
        let token = UUID().uuidString.prefix(8)
        let title = "History \(token)", earlier = "Earlier \(token)"
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/earlier": Data("<title>\(earlier)</title><a href='/article'>Read article</a>".utf8),
            "/article": Data("<title>\(title)</title><h1>\(title)</h1>".utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let app = launch(extra: [
            "-is_incognito", "NO", "-privacy_https_upgrade_enabled", "NO", "-show_bookmarks_on_home", "NO",
            "-browser.swipe.haptics", "NO", "-browser.swipe.sound", "NO",
            "-soulo_primary_browser_window_id", UUID().uuidString
        ])
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("earlier").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let link = app.webViews.links["Read article"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.tap()
        XCTAssertTrue(app.webViews.staticTexts[title].waitForExistence(timeout: 12))
        try open("history", app: app)
        func row(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        }
        let old = row(earlier)
        XCTAssertTrue(old.waitForExistence(timeout: 5))
        old.swipeLeft()
        if app.buttons["Delete"].firstMatch.waitForExistence(timeout: 1) {
            app.buttons["Delete"].firstMatch.tap()
        }
        XCTAssertTrue(old.waitForNonExistence(timeout: 4))
        let entry = row(title)
        func choose(_ action: String) {
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.press(forDuration: 0.65)
            let menu = app.descendants(matching: .any)["app.longPressMenu"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
            menu.buttons[action].firstMatch.tap()
        }
        choose("Save bookmark")
        let notice = app.descendants(matching: .any)["history.notice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 3))
        XCTAssertEqual(notice.label, "Bookmark Added")
        choose("Save bookmark")
        XCTAssertTrue(notice.waitForExistence(timeout: 3))
        XCTAssertEqual(notice.label, "Bookmarked")
        app.buttons["library.section.bookmarks"].tap()
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorites.bookmark.' AND label BEGINSWITH %@", title))
        XCTAssertTrue(saved.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(saved.count, 1)
        saved.firstMatch.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(saved.firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["library.section.history"].tap()
        choose("Share")
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 10))
    }

    func testPlaybackHistoryIsInsideTheLibraryHistoryPage() throws {
        let app = launch(); defer { app.terminate() }
        try open("history", app: app)
        let picker = app.segmentedControls["library.history.kind"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        let historyTab = app.buttons["library.section.history"]
        XCTAssertGreaterThan(historyTab.frame.midY, app.frame.height * 0.8)
        XCTAssertEqual(historyTab.frame.midY, app.buttons["library.section.files"].frame.midY, accuracy: 1)
        let webpageSearch = app.textFields["history.search"]
        XCTAssertTrue(webpageSearch.waitForExistence(timeout: 5))
        let searchOffset = webpageSearch.frame.minY - picker.frame.maxY
        picker.buttons.element(boundBy: 1).tap()
        let playbackSearch = app.textFields["media.history.search"]
        XCTAssertTrue(playbackSearch.waitForExistence(timeout: 5))
        XCTAssertEqual(playbackSearch.frame.minY - picker.frame.maxY, searchOffset, accuracy: 1)
        let playbackRow = app.collectionViews.cells.containing(.textField, identifier: "media.history.search").firstMatch
        XCTAssertEqual(playbackRow.frame.minX, picker.frame.minX, accuracy: 1)
        XCTAssertEqual(playbackRow.frame.maxX, picker.frame.maxX, accuracy: 1)
        XCTAssertEqual(picker.frame.midX, app.frame.midX, accuracy: 1)
        assertSelected("history", app: app)
        picker.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.textFields["history.search"].waitForExistence(timeout: 5))
    }

    func testLastFileScrollsAboveTheFloatingLibraryBar() throws {
        guard let fixture = ProcessInfo.processInfo.environment["SOULO_LIBRARY_LAST_FILE"] else {
            throw XCTSkip("Requires a seeded library that extends below the bottom navigation")
        }
        for appearance in ["light", "dark"] {
            let app = launch(appearance: appearance)
            defer { app.terminate() }
            try open("files", app: app)
            let list = app.collectionViews["files.list"]
            XCTAssertTrue(list.waitForExistence(timeout: 5))
            let tab = app.buttons["library.section.files"]
            XCTAssertGreaterThan(list.frame.maxY, tab.frame.maxY)

            let initial = XCTAttachment(screenshot: app.screenshot())
            initial.name = "Floating library bar over the list in \(appearance) mode"
            initial.lifetime = .keepAlways
            add(initial)

            let file = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item." + fixture)).firstMatch
            for _ in 0..<7 {
                if file.isHittable, file.frame.maxY <= tab.frame.minY { break }
                list.swipeUp()
            }
            XCTAssertTrue(file.isHittable)
            XCTAssertLessThanOrEqual(file.frame.maxY, tab.frame.minY)
        }
    }

    func testLeftEdgeExitsEverySectionAndShortEdgeDragCancels() throws {
        let app = launch()
        for section in sections {
            try open(section, app: app)
            let y = app.frame.height * 0.55
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 2, dy: y))
            if section == "history" {
                let cancel = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 28, dy: y))
                start.press(forDuration: 0.05, thenDragTo: cancel, withVelocity: .slow, thenHoldForDuration: 0.3)
                assertSelected(section, app: app)
            }
            let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width * 0.85, dy: y))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.05)
            XCTAssertTrue(app.buttons["library.section." + section].waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.buttons["home.menu"].waitForExistence(timeout: 5), app.debugDescription)
        }
    }

    func testRightwardSwipeStartingOnADownloadRowReturnsToPreviousTab() throws {
        let app = launch()
        try open("downloads", app: app)
        let row = app.collectionViews.cells.firstMatch
        guard row.waitForExistence(timeout: 5) else { throw XCTSkip("Requires a downloaded item") }
        let viewport = app.descendants(matching: .any)["library.pages"].firstMatch
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: viewport.frame.maxX - 16, dy: row.frame.midY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.05)
        assertSelected("history", app: app)
    }

    func testExpandedFileActionsCloseBeforePagingBack() throws {
        let app = launch()
        try open("files", app: app)
        let file = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item.Panda-QA.mp4")).firstMatch
        guard file.waitForExistence(timeout: 5) else { throw XCTSkip("Requires the opt-in video fixture in Downloads") }
        let y = file.frame.midY
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: app.frame.width * 0.8, dy: y)).press(forDuration: 0.05,
            thenDragTo: origin.withOffset(CGVector(dx: app.frame.width * 0.5, dy: y)),
            withVelocity: .slow, thenHoldForDuration: 0.1)
        let action = app.buttons["Delete"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5), "A short trailing swipe must reveal the native row action")
        let start = origin.withOffset(CGVector(dx: app.frame.width * 0.25, dy: y))
        let end = origin.withOffset(CGVector(dx: app.frame.width * 0.95, dy: y))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(action.waitForNonExistence(timeout: 5), "The first leading swipe must restore the row")
        assertSelected("files", app: app)
        XCTAssertTrue(file.exists, "Canceling a swipe action must preserve the file")
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        assertSelected("downloads", app: app)
    }

    func testHEVCFileListPlaybackShowsVisibleVideo() throws {
        let app = launch()
        try open("files", app: app)
        let realPath = ProcessInfo.processInfo.environment["SOULO_DEVICE_VIDEO_QA"]
        let components = (realPath ?? "Panda-QA.mp4").split(separator: "/").map(String.init)
        for component in components.dropLast() {
            let folder = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item." + component)).firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 8), "Missing real video folder: " + component)
            folder.tap()
        }
        let file = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item." + components.last!)).firstMatch
        if realPath == nil, !file.waitForExistence(timeout: 5) { throw XCTSkip("Requires the opt-in real HEVC video fixture in Downloads") }
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        file.tap()
        XCTAssertTrue(app.buttons["media.mkv.fullscreen"].waitForExistence(timeout: 10), "The Files entry must perform codec selection before playback")
        if realPath != nil {
            app.sliders["media.mkv.timeline"].adjust(toNormalizedSliderPosition: 0.055)
            // The real episode opens with black studio frames. Seek into the
            // same bright scene used by the simulator sample before checking pixels.
            Thread.sleep(forTimeInterval: 1)
        }
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "HEVC opened through the actual Files list"; attachment.lifetime = .keepAlways; add(attachment)
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colored = try pixels.withUnsafeMutableBytes { memory -> Double in
            let context = try XCTUnwrap(CGContext(data: memory.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let data = memory.bindMemory(to: UInt8.self)
            var colorful = 0, sampled = 0
            for y in stride(from: height * 35 / 100, to: height * 55 / 100, by: 3) {
                for x in stride(from: width / 4, to: width * 3 / 4, by: 3) {
                    let index = (y * width + x) * 4
                    let rgb = [Int(data[index]), Int(data[index+1]), Int(data[index+2])]
                    if rgb.max()! - rgb.min()! > 24 && rgb.max()! > 60 { colorful += 1 }
                    sampled += 1
                }
            }
            return Double(colorful) / Double(max(1, sampled))
        }
        XCTAssertGreaterThan(colored, 0.05, "Decoded-frame counters alone must not pass a visibly black video surface")
        XCTAssertTrue(app.progressIndicators["media.mkv.buffering"].waitForNonExistence(timeout: 5))
        app.buttons["media.mkv.fullscreen"].tap()
        let close = app.buttons["media.mkv.fullscreen.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 3), "Fullscreen opens with visible controls")
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 4), .completed)
        let fullscreenShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        fullscreenShot.name = "Fullscreen video controls"; fullscreenShot.lifetime = .keepAlways; add(fullscreenShot)
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "Playing video should automatically hide its controls")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(close.waitForExistence(timeout: 2), "Tapping the video reveals its controls")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 2), "Tapping the video again hides its controls")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(close.waitForExistence(timeout: 2))
        app.buttons["media.file.speed"].tap()
        Thread.sleep(forTimeInterval: 4)
        let rate = app.descendants(matching: .any)["media.file.rate.1.25"].firstMatch
        XCTAssertTrue(rate.exists, "An open speed menu must survive the controls' auto-hide timer")
        rate.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 2))
        close.tap()
        XCTAssertTrue(app.buttons["media.mkv.fullscreen"].waitForExistence(timeout: 5))
        app.buttons["media.file.speed"].tap()
        app.descendants(matching: .any)["media.file.rate.1.0"].firstMatch.tap()
    }

    func testVideoBrightnessAndVolumeSwipeFeedback() throws {
        let app = launch()
        try open("files", app: app)
        let file = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item.Panda-QA.mp4")).firstMatch
        guard file.waitForExistence(timeout: 5) else { throw XCTSkip("Requires the opt-in video fixture in Downloads") }
        file.tap()
        XCTAssertTrue(app.buttons["media.mkv.fullscreen"].waitForExistence(timeout: 10))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for x in [0.25, 0.75] {
            let start = origin.withOffset(CGVector(dx: app.frame.width * x, dy: app.frame.height * 0.53))
            let end = origin.withOffset(CGVector(dx: app.frame.width * x, dy: app.frame.height * 0.38))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.05)
            let feedback = app.descendants(matching: .any).matching(identifier: "media.mkv.gesture.feedback").firstMatch
            XCTAssertTrue(feedback.waitForExistence(timeout: 1), "Vertical swipes must give adjustment feedback")
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = x < 0.5 ? "Brightness swipe" : "Volume swipe"; shot.lifetime = .keepAlways; add(shot)
            XCTAssertTrue(feedback.waitForNonExistence(timeout: 3))
        }
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.buttons["library.section.files"].waitForExistence(timeout: 5))
    }

    func testFilePlayerSwitchesEngineSpeedAndEpisode() throws {
        let app = launch()
        try open("files", app: app)
        for view in ["Files layout before toggle", "Files layout after toggle"] {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = view; shot.lifetime = .keepAlways; add(shot)
            app.buttons["files.viewMode"].tap()
        }
        let folder = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item.Player-QA")).firstMatch
        guard folder.waitForExistence(timeout: 5) else { throw XCTSkip("Requires opt-in playback fixtures") }
        folder.tap()
        app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item.01.mp4")).firstMatch.tap()
        XCTAssertTrue(app.buttons["media.mkv.fullscreen"].waitForExistence(timeout: 10), "File video defaults to Soulo")
        app.buttons["media.file.episodes"].tap()
        let episodeClose = app.buttons["media.file.episodes.close"]
        XCTAssertTrue(episodeClose.waitForExistence(timeout: 3))
        let preview = app.otherElements["media.mkv.preview"].firstMatch
        XCTAssertLessThan(episodeClose.frame.minY, preview.frame.minY + 70, "Portrait episode lists must start at the top of the player")
        let portraitDrawer = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        portraitDrawer.name = "Portrait episode drawer aligned to the top"; portraitDrawer.lifetime = .keepAlways; add(portraitDrawer)
        app.buttons["media.file.episodes.settings"].tap()
        XCTAssertTrue(app.switches["video-settings.episode-dock"].waitForExistence(timeout: 5))
        app.buttons["Done"].firstMatch.tap()
        episodeClose.tap()
        app.buttons["media.file.speed"].tap()
        app.descendants(matching: .any)["media.file.rate.1.5"].firstMatch.tap()
        XCTAssertEqual(app.buttons["media.file.speed"].value as? String, "1.5×")
        app.sliders["media.mkv.timeline"].adjust(toNormalizedSliderPosition: 0.25)
        if !app.buttons["media.mkv.play"].exists { preview.tap() }
        app.buttons["media.mkv.play"].tap()
        func seconds(_ text: String) -> Double {
            text.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
        }
        let position = seconds(app.staticTexts["media.mkv.timeline.elapsed"].label)
        XCTAssertGreaterThan(position, 10, "The fixture must seek before testing fullscreen")
        XCTAssertFalse(app.buttons["media.file.player"].exists)
        app.buttons["media.mkv.fullscreen"].tap()
        let fullscreen = app.buttons["media.mkv.fullscreen.close"]
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 5))
        fullscreen.tap()
        XCTAssertTrue(app.buttons["media.mkv.fullscreen"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["media.file.speed"].value as? String, "1.5×")
        let resumed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let value = app.staticTexts["media.mkv.timeline.elapsed"].label
            return abs(seconds(value) - position) <= 2
        }, object: nil)
        let resumedResult = XCTWaiter.wait(for: [resumed], timeout: 6)
        let resumedPosition = app.staticTexts["media.mkv.timeline.elapsed"].label
        XCTAssertEqual(resumedResult, .completed, "Returning from fullscreen must preserve \(position)s; got \(resumedPosition)")
        XCTAssertEqual(app.buttons["media.mkv.play"].label, "Play", "Returning from fullscreen must preserve pause")
        XCTAssertTrue(app.progressIndicators["media.mkv.buffering"].waitForNonExistence(timeout: 3), "A fullscreen transition must not leave a loading spinner")
        app.buttons["media.mkv.fullscreen"].tap()
        XCTAssertTrue(app.buttons["media.mkv.fullscreen.close"].waitForExistence(timeout: 4))
        app.buttons["media.file.episodes"].tap()
        XCTAssertTrue(app.otherElements["media.file.episodes.drawer"].waitForExistence(timeout: 3))
        let drawerShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        drawerShot.name = "Fullscreen episode drawer"; drawerShot.lifetime = .keepAlways; add(drawerShot)
        app.buttons["02.mp4"].firstMatch.tap()
        XCTAssertTrue(app.otherElements["media.file.episodes.drawer"].waitForNonExistence(timeout: 8))
        let fullscreenClose = app.buttons["media.mkv.fullscreen.close"]
        if !fullscreenClose.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap() }
        XCTAssertTrue(fullscreenClose.waitForExistence(timeout: 5), "Selecting an episode preserves the fullscreen player")
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        fullscreenClose.tap()
        XCTAssertTrue(app.buttons["media.mkv.fullscreen"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["02.mp4"].waitForExistence(timeout: 5), "The selected episode updates the player title")
        app.buttons["media.file.speed"].tap()
        app.descendants(matching: .any)["media.file.rate.1.0"].firstMatch.tap()
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "File player with episodes and speed"; shot.lifetime = .keepAlways; add(shot)
        app.navigationBars.buttons.firstMatch.tap()
        let mini = app.otherElements["media.mini-player"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5), "Soulo must keep the same mini player when navigating back")
        let miniShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        miniShot.name = "Soulo mini player over its original file directory"; miniShot.lifetime = .keepAlways; add(miniShot)
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "media.mini-player", "Expand player")).firstMatch.tap()
        XCTAssertTrue(app.buttons["media.mkv.fullscreen"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["media.file.player"].exists)
        XCTAssertTrue(app.buttons["media.file.airplay"].exists, "Compatible restored playback must still offer AirPlay")
    }

    func testFileMoveAndFolderRename() throws {
        let app = launch()
        try open("files", app: app)
        func item(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "files.item." + name)).firstMatch
        }
        guard item("Move-QA").waitForExistence(timeout: 5) else { throw XCTSkip("Requires opt-in move fixtures") }
        item("Move-QA").tap()
        item("Source").press(forDuration: 0.6)
        app.buttons["Rename"].firstMatch.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap(); field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "Renamed")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(item("Renamed").waitForExistence(timeout: 5))
        item("Renamed").tap()
        item("Note.txt").press(forDuration: 0.6)
        app.buttons["files.move"].tap()
        let destination = app.buttons["Move-QA/Target"]
        XCTAssertTrue(destination.waitForExistence(timeout: 5), app.debugDescription)
        destination.tap()
        XCTAssertTrue(item("Note.txt").waitForNonExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        item("Target").tap()
        XCTAssertTrue(item("Note.txt").waitForExistence(timeout: 5))
    }

    func testBookmarkFolderStaysOpenAcrossPagesAndRowsKeepSwipeActions() throws {
        let app = launch()
        try open("bookmarks", app: app)
        let name = "Paging QA " + UUID().uuidString.prefix(6)
        app.buttons["favorites.manage"].tap()
        app.buttons["New Folder"].firstMatch.tap()
        let input = app.alerts.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5), app.debugDescription)
        input.typeText(name)
        app.alerts.buttons["Done"].tap()
        let folder = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5), app.debugDescription)
        folder.tap()
        XCTAssertTrue(app.buttons["favorites.parent"].waitForExistence(timeout: 5), app.debugDescription)
        page(left: true, app: app)
        assertSelected("history", app: app)
        page(left: false, app: app)
        assertSelected("bookmarks", app: app)
        XCTAssertTrue(app.buttons["favorites.parent"].exists, "Swapping pages must preserve the open bookmark folder")
        app.buttons["favorites.parent"].tap()
        folder.swipeLeft()
        assertSelected("bookmarks", app: app)
        app.buttons["Delete"].firstMatch.tap()
        app.alerts.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(folder.waitForNonExistence(timeout: 5), app.debugDescription)
    }
}
