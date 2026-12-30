import XCTest

@MainActor
final class TabOverviewLayoutUITests: XCTestCase {
    func testOverviewSwitchesBetweenOrdinaryAndPrivateTabs() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/ordinary": Data("<title>Ordinary group QA</title><h1>Ordinary group QA</h1>".utf8),
            "/private": Data("<title>Private group QA</title><h1>Private group QA</h1>".utf8)
        ])
        let root = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-icloud_sync_enabled", "NO",
            "-soulo_primary_browser_window_id", UUID().uuidString,
            "-wallpaper_source", "gradient", "-review.requestedOnce", "YES", "-browser_toolbar_hidden", "NO",
            "-tab_overview_grouped", "YES", "-privacy_https_upgrade_enabled", "NO", "-ad_block_enabled", "NO",
            "-keep_fullscreen_browsing", "NO", "-privacy_clear_browsing_on_exit", "NO"]
        app.launch()
        defer { app.terminate() }

        func navigate(_ path: String, title: String) {
            let address = app.buttons["browser.edit-address"].firstMatch
            XCTAssertTrue(address.waitForExistence(timeout: 5))
            address.tap()
            let field = app.textFields["addressEditor.query"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            let clear = app.buttons["addressEditor.clearQuery"]
            if clear.exists { clear.tap() }
            field.tap()
            field.typeText(root.appendingPathComponent(path).absoluteString + "\n")
            XCTAssertTrue(app.webViews.staticTexts[title].firstMatch.waitForExistence(timeout: 15))
        }

        let modeButton = app.buttons["tabs.privacy-mode"]
        let done = app.buttons["tabs.done"]
        let overview = app.buttons["browser.tabs"]
        var route = URLComponents()
        route.scheme = "soulo"
        route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("ordinary").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        XCTAssertTrue(app.webViews.staticTexts["Ordinary group QA"].firstMatch.waitForExistence(timeout: 15))
        overview.tap()
        XCTAssertTrue(modeButton.waitForExistence(timeout: 5))
        if modeButton.value as? String == "Private Browsing" {
            modeButton.tap()
            done.tap()
            navigate("ordinary", title: "Ordinary group QA")
            overview.tap()
            XCTAssertTrue(modeButton.waitForExistence(timeout: 5))
        }
        XCTAssertEqual(modeButton.value as? String, "Tabs")
        modeButton.tap()
        XCTAssertEqual(modeButton.value as? String, "Private Browsing")
        done.tap()

        navigate("private", title: "Private group QA")
        overview.tap()
        XCTAssertTrue(modeButton.waitForExistence(timeout: 5))
        modeButton.tap()
        XCTAssertEqual(modeButton.value as? String, "Tabs")
        done.tap()
        XCTAssertTrue(app.webViews.staticTexts["Ordinary group QA"].firstMatch.waitForExistence(timeout: 10))

        overview.tap()
        XCTAssertTrue(modeButton.waitForExistence(timeout: 5))
        modeButton.tap()
        done.tap()
        XCTAssertTrue(app.webViews.staticTexts["Private group QA"].firstMatch.waitForExistence(timeout: 10))
    }

    func testPullingUpFromAddressClosesOnlyTheCurrentTab() async throws {
        try await checkAddressCloseAndRestore(isPrivate: true)
    }

    func testAddressSwipeReopensLastClosedTab() async throws {
        try await checkAddressCloseAndRestore(isPrivate: false)
    }

    private func checkAddressCloseAndRestore(isPrivate: Bool) async throws {
        continueAfterFailure = false
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/first": Data("""
                <meta name='viewport' content='width=device-width, initial-scale=1'>
                <title>First pull tab</title><h1>First pull tab</h1>
                <a target='_blank' href='/second' onclick="this.hostname='localhost'">Open second pull tab</a>
                """.utf8),
            "/second": Data("""
                <meta name='viewport' content='width=device-width, initial-scale=1'>
                <title>Second pull tab</title><h1>Second pull tab</h1>
                """.utf8)
        ])
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", isPrivate ? "en-US" : "zh-Hans", "-is_incognito", isPrivate ? "YES" : "NO", "-icloud_sync_enabled", "NO",
            "-wallpaper_source", "gradient", "-review.requestedOnce", "YES", "-browser_toolbar_hidden", "NO",
            "-keep_fullscreen_browsing", "NO", "-privacy_https_upgrade_enabled", "NO", "-ad_block_enabled", "NO",
            "-ad_block_confirm_cross_domain", "NO", "-browser_link_opening_mode", "website",
            "-browser.addressBarSwipe.up", "closeTab", "-browser.addressBarSwipe.upRight", "restoreTab"]
        app.launch(); defer { app.terminate() }
        app.open(root.appendingPathComponent("first"))
        let link = app.webViews.links["Open second pull tab"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        let first = app.webViews.staticTexts["First pull tab"].firstMatch
        let second = app.webViews.staticTexts["Second pull tab"].firstMatch
        let address = app.buttons["browser.edit-address"].firstMatch
        let editor = app.textFields["addressEditor.query"]
        let more = app.buttons["browser.more"].firstMatch
        let origin = app.coordinate(withNormalizedOffset: .zero)
        XCTAssertTrue(second.waitForExistence(timeout: 10))

        func pull(from control: XCUIElement, distance: CGFloat) {
            XCTAssertTrue(control.waitForExistence(timeout: 4))
            let start = origin.withOffset(CGVector(dx: control.frame.midX - app.frame.minX,
                                                   dy: control.frame.midY - app.frame.minY))
            let end = start.withOffset(CGVector(dx: 0, dy: -distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        }

        pull(from: address, distance: 37)
        XCTAssertEqual(address.value as? String, "localhost")
        XCTAssertTrue(second.exists)
        XCTAssertFalse(editor.exists)
        pull(from: more, distance: 165)
        XCTAssertTrue(second.exists, "Another toolbar button must not start the close gesture")

        pull(from: address, distance: 165)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertTrue(second.waitForNonExistence(timeout: 4))
        XCTAssertFalse(editor.exists)
        XCTAssertEqual(address.value as? String, root.host)

        let start = address.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 90, dy: -158)),
                    withVelocity: .slow, thenHoldForDuration: isPrivate ? 0.35 : 1.5)
        if !isPrivate {
            XCTAssertTrue(second.waitForExistence(timeout: 10))
            XCTAssertEqual(address.value as? String, "localhost")
            return
        }
        XCTAssertTrue(first.exists, "A private tab must not restore normal browsing history")
        pull(from: address, distance: 165)
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        XCTAssertTrue(address.waitForNonExistence(timeout: 5), "Closing the final tab must return to Home")
    }

    func testPullingUpFromAddressOpensOverviewAndPreservesThePage() async throws {
        continueAfterFailure = false
        let page = """
            <meta name='viewport' content='width=device-width, initial-scale=1'>
            <title>Pull overview tab</title><h1 id='state'>Pull overview tab</h1>
            <button onclick="document.getElementById('state').textContent='Live document kept'">Change document</button>
            """
        let server = try DownloadPlaybackHTTPFixture(files: ["/overview": Data(page.utf8)])
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-is_incognito", "YES", "-icloud_sync_enabled", "NO",
            "-wallpaper_source", "gradient", "-review.requestedOnce", "YES", "-browser_toolbar_hidden", "NO",
            "-keep_fullscreen_browsing", "NO", "-privacy_https_upgrade_enabled", "NO", "-ad_block_enabled", "NO",
            "-tab_overview_grouped", "NO", "-browser.addressBarSwipe.up", "tabs"]
        app.launch(); defer { app.terminate() }
        app.open(root.appendingPathComponent("overview"))

        let change = app.webViews.buttons["Change document"]
        XCTAssertTrue(change.waitForExistence(timeout: 12))
        change.tap()
        let marker = app.webViews.staticTexts["Live document kept"]
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        let address = app.buttons["browser.edit-address"].firstMatch
        let done = app.buttons["tabs.done"]

        func pull(distance: CGFloat) {
            XCTAssertTrue(address.waitForExistence(timeout: 5))
            let start = address.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = start.withOffset(CGVector(dx: 0, dy: -distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        }

        pull(distance: 34)
        XCTAssertFalse(done.exists)
        XCTAssertTrue(marker.exists)
        pull(distance: 165)
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let card = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@",
            "tabs.card.preview", "Pull overview tab")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, root.host)
    }

    func testCompactAddressSwipesBetweenTabs() async throws {
        continueAfterFailure = false
        let page = """
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <body style="min-height:1200vh"><header style="position:sticky;top:20px">
            """
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/first": Data((page + "<h1>First compact tab</h1><a target='_blank' href='/second'>Open second tab</a></header>").utf8),
            "/second": Data((page + "<h1>Second compact tab</h1></header>").utf8)
        ])
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-is_incognito", "YES", "-icloud_sync_enabled", "NO",
            "-wallpaper_source", "gradient", "-review.requestedOnce", "YES", "-browser_toolbar_hidden", "NO",
            "-keep_fullscreen_browsing", "NO", "-privacy_https_upgrade_enabled", "NO", "-ad_block_enabled", "NO",
            "-ad_block_confirm_cross_domain", "NO", "-browser_link_opening_mode", "website"]
        app.launch(); defer { app.terminate() }
        app.open(root.appendingPathComponent("first"))
        let link = app.webViews.links["Open second tab"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        let first = app.webViews.staticTexts["First compact tab"].firstMatch
        let second = app.webViews.staticTexts["Second compact tab"].firstMatch
        let compact = app.buttons["browser.toolbar.compact"].firstMatch
        let address = app.buttons["browser.edit-address"].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 10))

        func minimize() {
            if !compact.exists { app.webViews.firstMatch.swipeUp(velocity: .slow) }
            XCTAssertTrue(compact.waitForExistence(timeout: 5))
        }
        func drag(from x: CGFloat, by distance: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: x - app.frame.minX, dy: compact.frame.midY - app.frame.minY))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: distance, dy: 0)),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
        }

        minimize()
        drag(from: compact.frame.midX, by: 32)
        XCTAssertTrue(compact.waitForExistence(timeout: 3))
        XCTAssertTrue(second.exists)
        XCTAssertFalse(address.exists, "A short drag should not expand the toolbar")
        for index in 0..<4 {
            drag(from: index.isMultiple(of: 2) ? compact.frame.midX : compact.frame.minX - 32, by: 115)
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            if index == 0 { minimize() }
            XCTAssertTrue(compact.waitForExistence(timeout: 5), "A previously compact tab must restore its toolbar")
            drag(from: index.isMultiple(of: 2) ? compact.frame.maxX + 32 : compact.frame.midX, by: -115)
            XCTAssertTrue(second.waitForExistence(timeout: 5))
            XCTAssertTrue(compact.waitForExistence(timeout: 5), "Switching back should not require another vertical swipe")
        }
        XCTAssertFalse(app.textFields["addressEditor.query"].exists)
    }

    func testBrowserToolbarSwipeSwitchesAdjacentTabsAndStillAcceptsTaps() async throws {
        continueAfterFailure = false
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/first": Data("<meta name='viewport' content='width=device-width, initial-scale=1'><title>First toolbar tab</title><body style='background:#dceceb'><h1>First toolbar tab</h1><a target='_blank' href='/second' onclick=\"this.hostname='localhost'\">Open second toolbar tab</a></body>".utf8),
            "/second": Data("<meta name='viewport' content='width=device-width, initial-scale=1'><title>Second toolbar tab</title><body style='background:#ece5f7'><h1>Second toolbar tab</h1></body>".utf8)
        ])
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-is_incognito", "YES", "-icloud_sync_enabled", "NO",
            "-wallpaper_source", "gradient", "-review.requestedOnce", "YES", "-browser_toolbar_hidden", "NO",
            "-keep_fullscreen_browsing", "NO", "-privacy_https_upgrade_enabled", "NO", "-ad_block_enabled", "NO",
            "-ad_block_confirm_cross_domain", "NO",
            "-tab_overview_grouped", "NO", "-browser_link_opening_mode", "website"]
        app.launch(); defer { app.terminate() }
        app.open(root.appendingPathComponent("first"))
        let link = app.webViews.links["Open second toolbar tab"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))

        let first = app.webViews.staticTexts["First toolbar tab"].firstMatch
        let second = app.webViews.staticTexts["Second toolbar tab"].firstMatch
        let address = app.buttons["browser.edit-address"].firstMatch
        let tabs = app.buttons["browser.tabs"]
        let addressEditor = app.textFields["addressEditor.query"]
        let overview = app.buttons["tabs.done"]
        let boundary = app.descendants(matching: .any)["browser.toolbar.tab-boundary"].firstMatch
        func boundaryMessage(_ title: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(
                format: "identifier == %@ AND label == %@", "browser.toolbar.tab-boundary", title
            )).firstMatch
        }
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func swipeToolbar(from button: XCUIElement, toward direction: CGFloat, distance: CGFloat? = nil, hold: TimeInterval = 0) {
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            let center = button.frame
            let start = origin.withOffset(CGVector(dx: center.midX - app.frame.minX, dy: center.midY - app.frame.minY))
            let end = start.withOffset(CGVector(dx: direction * (distance ?? min(app.frame.width * 0.30, 150)), dy: 0))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: hold)
        }

        swipeToolbar(from: address, toward: 1)
        XCTAssertTrue(boundaryMessage("Only one tab is open").waitForExistence(timeout: 1))
        XCTAssertTrue(first.exists)
        XCTAssertTrue(boundary.waitForNonExistence(timeout: 4), "The boundary hint should dismiss on its own")
        link.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 10))

        XCTAssertEqual(address.value as? String, "localhost")
        swipeToolbar(from: address, toward: 1, distance: 32)
        XCTAssertTrue(second.exists)
        XCTAssertFalse(addressEditor.exists, "A short drag must neither switch tabs nor open the address editor")
        XCTAssertFalse(boundary.exists)
        swipeToolbar(from: address, toward: -1, hold: 0.25)
        XCTAssertTrue(boundaryMessage("Last tab").waitForExistence(timeout: 1))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Last tab message"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(second.exists)
        XCTAssertFalse(addressEditor.exists, "Dragging beyond the last tab must still cancel the underlying button")

        swipeToolbar(from: address, toward: 1, hold: 0.25)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertEqual(address.value as? String, root.host)
        XCTAssertFalse(boundary.exists, "A tab change should clear the previous boundary message")
        swipeToolbar(from: address, toward: 1, hold: 0.25)
        XCTAssertTrue(boundaryMessage("First tab").waitForExistence(timeout: 1))
        XCTAssertTrue(first.exists)
        XCTAssertFalse(addressEditor.exists, "The first tab should rebound without changing tabs or opening the address editor")

        swipeToolbar(from: tabs, toward: -1, hold: 0.25)
        XCTAssertTrue(second.waitForExistence(timeout: 6))
        XCTAssertFalse(overview.exists)
        XCTAssertFalse(addressEditor.exists)
        address.tap()
        XCTAssertTrue(addressEditor.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.20)).tap()
        XCTAssertTrue(addressEditor.waitForNonExistence(timeout: 5))
        tabs.tap()
        XCTAssertTrue(overview.waitForExistence(timeout: 5))
    }

    func testReturningFromOverviewKeepsTheCurrentPageAndCanSwitchTabs() async throws {
        continueAfterFailure = false
        let page = """
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Current tab QA</title>
            <body style="margin:0;font:20px -apple-system">
            <section style="height:130vh;background:#693eb4;color:white;padding:24px;box-sizing:border-box">
              <h1>Current tab QA</h1>
              <button onclick="document.getElementById('marker').textContent='Unsubmitted page state';window.scrollTo(0,document.getElementById('details').offsetTop)">Show details</button>
            </section>
            <section id="details" style="height:100vh;background:#187784;color:white;padding:24px;box-sizing:border-box">
              <h2 id="marker">Details</h2>
              <a style="color:white" target="_blank" href="/neighbor">Open neighbor</a>
            </section>
            </body>
            """
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/current": Data(page.utf8),
            "/neighbor": Data("<meta name='viewport' content='width=device-width, initial-scale=1'><title>Neighbor tab QA</title><h1>Neighbor tab QA</h1>".utf8)
        ])
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-is_incognito", "YES",
            "-wallpaper_source", "gradient", "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES",
            "-browser_toolbar_hidden", "NO", "-tab_overview_grouped", "NO", "-keep_fullscreen_browsing", "NO",
            "-clipboard_prompt_enabled", "NO",
            "-privacy_https_upgrade_enabled", "NO", "-ad_block_enabled", "NO", "-browser_link_opening_mode", "website"]
        app.launch(); defer { app.terminate() }
        app.open(root.appendingPathComponent("current"))
        let details = app.webViews.buttons["Show details"]
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        let tabs = app.buttons["browser.tabs"]
        let done = app.buttons["tabs.done"]
        let active = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
            "tabs.card.", "Current tab QA")).firstMatch
        let preview = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@",
            "tabs.card.preview", "Current tab QA")).firstMatch
        tabs.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))

        details.tap()
        let marker = app.webViews.staticTexts["Unsubmitted page state"]
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        let markerY = marker.frame.minY
        tabs.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(marker.isHittable)
        XCTAssertEqual(marker.frame.minY, markerY, accuracy: 2)

        let neighborLink = app.webViews.links["Open neighbor"]
        neighborLink.tap()
        let neighbor = app.webViews.staticTexts["Neighbor tab QA"]
        XCTAssertTrue(neighbor.waitForExistence(timeout: 5))
        tabs.tap()
        let mode = app.buttons["tabs.view-mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        mode.tap()
        XCTAssertTrue(active.waitForExistence(timeout: 5))
        active.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        let currentTitle = app.webViews.staticTexts["Current tab QA"]
        XCTAssertTrue(currentTitle.waitForExistence(timeout: 5))
        let restoredTitleY = currentTitle.frame.minY
        tabs.tap()
        XCTAssertTrue(active.waitForExistence(timeout: 5))
        active.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(currentTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(currentTitle.frame.minY, restoredTitleY, accuracy: 2)
    }

    func testManyTabsCanScrollCollapseAndReopenGroups() async throws {
        continueAfterFailure = false
        let files = Dictionary(uniqueKeysWithValues: (0..<36).map { index in
            ("/many-\(index)", Data("<meta name='viewport' content='width=device-width,initial-scale=1'><title>Many tabs \(index)</title><body style='background:linear-gradient(#263974,#f4d1a3);min-height:1600px'><h1>Many tabs \(index)</h1><p>Saved page preview</p><a target='_blank' href='/many-\(index + 1)'>Open next tab</a></body>".utf8))
        })
        let server = try DownloadPlaybackHTTPFixture(files: files)
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-is_incognito", "YES",
            "-wallpaper_source", "gradient", "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES",
            "-browser_toolbar_hidden", "NO", "-tab_overview_grouped", "YES", "-keep_fullscreen_browsing", "NO",
            "-privacy_https_upgrade_enabled", "NO", "-ad_block_enabled", "NO"]
        app.launch(); defer { app.terminate() }
        app.open(root.appendingPathComponent("many-0"))
        for index in 0..<36 {
            XCTAssertTrue(app.webViews.staticTexts["Many tabs \(index)"].firstMatch.waitForExistence(timeout: 8))
            if index < 35 { app.webViews.links["Open next tab"].firstMatch.tap() }
        }
        app.buttons["browser.tabs"].tap()
        let done = app.buttons["tabs.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let groups = app.scrollViews["tabs.groups"]
        XCTAssertTrue(groups.waitForExistence(timeout: 5))
        for _ in 0..<5 { groups.swipeUp(velocity: .fast) }
        for _ in 0..<5 { groups.swipeDown(velocity: .fast) }
        XCTAssertTrue(done.isHittable, "Scrolling dozens of previews must leave the app responsive")
        let header = app.buttons["tabs.group.host:127.0.0.1"]
        let row = app.descendants(matching: .any)["tabs.group-row.host:127.0.0.1"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 3)); XCTAssertTrue(row.exists)
        XCTAssertTrue(app.staticTexts["36"].exists, "All fixture pages must be separate tabs in the same group")
        header.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3))
        capture(app, "many-tabs-group-collapsed")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        let tabs = app.buttons["browser.tabs"]
        // iOS 16 can retain a stale AX hit point after the overlay fades out.
        // Tap the visible control's frame, then verify the actual reopened view.
        XCTAssertTrue(tabs.exists); XCTAssertTrue(app.frame.intersects(tabs.frame))
        tabs.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(header.waitForExistence(timeout: 5)); XCTAssertFalse(row.exists)
        header.tap(); XCTAssertTrue(row.waitForExistence(timeout: 5))
        capture(app, "many-tabs-group-expanded")
        app.buttons["tabs.view-mode"].tap()
        let position = app.sliders["tabs.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5), "The fixture must contain more than 20 separate tabs")
        for value in [0.9, 0.2, 1.0, 0.0] { position.adjust(toNormalizedSliderPosition: value) }
        done.tap()
        XCTAssertTrue(app.webViews.staticTexts["Many tabs 35"].firstMatch.waitForExistence(timeout: 8))
    }

    func testLayoutSwitchUpdatesImmediatelyAndPersistsWhenReopened() async throws {
        continueAfterFailure = false
        let server = try DownloadPlaybackHTTPFixture(files: ["/mode": Data("<title>Tab mode QA</title><h1>Tab mode QA</h1>".utf8)])
        let root = try await server.start(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-is_incognito", "NO", "-icloud_sync_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO", "-privacy_https_upgrade_enabled", "NO"]
        app.launch(); defer { app.terminate() }
        app.open(root.appendingPathComponent("mode"))
        XCTAssertTrue(app.webViews.staticTexts["Tab mode QA"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["browser.tabs"].tap()
        let mode = app.buttons["tabs.view-mode"], groups = app.descendants(matching: .any)["tabs.groups"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        let initial = groups.exists
        func expectGrouped(_ expected: Bool) {
            let predicate = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in groups.exists == expected }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [predicate], timeout: 1.5), .completed, "The visible layout must change on the first tap")
        }
        mode.tap(); expectGrouped(!initial)
        capture(app, "tab-layout-first-tap")
        mode.tap(); expectGrouped(initial)
        mode.tap(); expectGrouped(!initial)
        app.buttons["tabs.done"].tap()
        XCTAssertTrue(mode.waitForNonExistence(timeout: 5))
        app.buttons["browser.tabs"].tap()
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        expectGrouped(!initial)
        mode.tap(); expectGrouped(initial)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func assertDockFits(_ app: XCUIApplication, aboveKeyboard: Bool = false) {
        let bounds = app.frame
        let bottom = aboveKeyboard ? app.keyboards.firstMatch.frame.minY : bounds.maxY
        for id in ["tabs.privacy-mode", "tabs.view-mode", "tabs.browser_home", "tabs.options", "tabs.done", "tabs.tab_restore_last"] {
            let button = app.buttons[id]
            if id == "tabs.tab_restore_last" && !button.exists { continue }
            XCTAssertTrue(button.isHittable, id)
            XCTAssertGreaterThanOrEqual(button.frame.minX, bounds.minX, id)
            XCTAssertLessThanOrEqual(button.frame.maxX, bounds.maxX, id)
            XCTAssertLessThanOrEqual(button.frame.maxY, bottom - 12, "The entire dock must remain visible: " + id)
        }
    }

    func testGroupedTabsUseTheAvailableWidthOnIPad() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires an iPad viewport")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let files = Dictionary(uniqueKeysWithValues: (0..<8).map { index in
            ("/grid-\(index)", Data("<title>Grid tab \(index)</title><h1>Grid tab \(index)</h1><a target='_blank' href='/grid-\(index + 1)'>Next grid tab</a>".utf8))
        })
        let server = try DownloadPlaybackHTTPFixture(files: files)
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-is_incognito", "YES",
            "-wallpaper_source", "gradient", "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES",
            "-browser_toolbar_hidden", "NO", "-tab_overview_grouped", "YES", "-keep_fullscreen_browsing", "NO",
            "-privacy_https_upgrade_enabled", "NO", "-ad_block_enabled", "NO", "-browser_link_opening_mode", "website"]
        app.launch(); defer { app.terminate() }
        app.open(root.appendingPathComponent("grid-0"))
        for index in 0..<8 {
            XCTAssertTrue(app.webViews.staticTexts["Grid tab \(index)"].firstMatch.waitForExistence(timeout: 10))
            if index < 7 { app.webViews.links["Next grid tab"].firstMatch.tap() }
        }
        app.buttons["browser.tabs"].tap()
        let group = app.descendants(matching: .any)["tabs.group-row.host:127.0.0.1"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        let cards = group.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tabs.card."))
        func firstRow() -> [CGRect] {
            let frames = cards.allElementsBoundByIndex.map(\.frame).filter { !$0.isEmpty }
            guard let top = frames.map(\.minY).min() else { return [] }
            return frames.filter { abs($0.minY - top) <= 2 }
        }
        let portrait = firstRow()
        XCTAssertGreaterThanOrEqual(portrait.count, 4)
        XCTAssertGreaterThan(portrait.map(\.maxX).max() ?? 0, app.frame.width * 0.76)
        capture(app, "grouped-tabs-ipad-portrait")

        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.frame.width > app.frame.height }, object: nil)
        await fulfillment(of: [landscape], timeout: 5)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThanOrEqual(firstRow().count, portrait.count)
        XCTAssertGreaterThan(firstRow().map(\.maxX).max() ?? 0, app.frame.width * 0.76)
        assertDockFits(app)
        capture(app, "grouped-tabs-ipad-landscape")
    }

    func testDockFitsInBothLayoutsAfterRotationAndWhileSearching() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let overviewTitle = "Overview layout QA \(UUID().uuidString.prefix(8))"
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/companion": Data("<title>Companion tab</title><a target='_blank' href='/overview'>Open overview fixture</a>".utf8),
            "/overview": Data("<meta name='viewport' content='width=device-width,initial-scale=1'><title>\(overviewTitle)</title><h1>\(overviewTitle)</h1>".utf8)
        ])
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-is_incognito", "NO",
            "-wallpaper_source", "gradient", "-wallpaper_refresh_interval", "0", "-icloud_sync_enabled", "NO",
            "-review.requestedOnce", "YES", "-browser_toolbar_hidden", "NO", "-tab_overview_grouped", "NO",
            "-keep_fullscreen_browsing", "NO", "-privacy_https_upgrade_enabled", "NO",
            "-browser_link_opening_mode", "website"]
        app.launch(); defer { app.terminate() }
        app.open(root.appendingPathComponent("companion"))
        let openOverview = app.webViews.links["Open overview fixture"]
        XCTAssertTrue(openOverview.waitForExistence(timeout: 15))
        openOverview.tap()
        XCTAssertTrue(app.webViews.staticTexts[overviewTitle].firstMatch.waitForExistence(timeout: 15))
        app.buttons["browser.tabs"].tap()
        XCTAssertTrue(app.buttons["tabs.done"].waitForExistence(timeout: 5))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
            "tabs.card.", overviewTitle)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 3))
        XCTAssertTrue(card.isSelected)
        let search = app.textFields["tabs.search"]
        XCTAssertFalse(search.exists)
        let modeButton = app.buttons["tabs.privacy-mode"]
        let viewModeButton = app.buttons["tabs.view-mode"]
        XCTAssertTrue(modeButton.isHittable)
        XCTAssertEqual(modeButton.frame.midY, viewModeButton.frame.midY, accuracy: 1)
        XCTAssertLessThan(modeButton.frame.midX, viewModeButton.frame.midX)
        card.press(forDuration: 0.8)
        let close = app.buttons["Close Tab"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        let undo = app.buttons["tabs.tab_restore_last"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3)); assertDockFits(app)
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
        app.buttons["tabs.done"].tap()
        XCTAssertTrue(app.webViews.staticTexts[overviewTitle].firstMatch.waitForExistence(timeout: 15))
        app.buttons["browser.tabs"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        capture(app, "overview-portrait-carousel"); assertDockFits(app)
        app.buttons["tabs.view-mode"].tap()
        capture(app, "overview-portrait-grouped"); assertDockFits(app)
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.frame.width > app.frame.height }, object: nil)
        await fulfillment(of: [landscape], timeout: 5)
        try await Task.sleep(for: .milliseconds(500))
        capture(app, "overview-landscape-grouped"); assertDockFits(app)
        app.buttons["tabs.view-mode"].tap()
        capture(app, "overview-landscape-carousel"); assertDockFits(app)
        XCUIDevice.shared.orientation = .portrait
        let portrait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.frame.height > app.frame.width }, object: nil)
        await fulfillment(of: [portrait], timeout: 5)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(search.exists)
        app.buttons["tabs.options"].tap()
        app.buttons["tabs.open-search"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        search.typeText("Overview layout")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        capture(app, "overview-with-search-keyboard"); assertDockFits(app, aboveKeyboard: true)
        app.buttons["tabs.cancel-search"].tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(card.exists)
        app.buttons["tabs.done"].tap()
        XCTAssertTrue(app.webViews.staticTexts[overviewTitle].firstMatch.waitForExistence(timeout: 5))
    }
}

extension TabOverviewLayoutUITests {
    func testColdTabRestoresReadablePageWhenServerIsGone() async throws {
        try await checkColdTabRestore(fromOverview: false)
    }

    func testReopeningSuspendedTabFromOverviewWithoutNetwork() async throws {
        try await checkColdTabRestore(fromOverview: true)
    }

    private func checkColdTabRestore(fromOverview: Bool) async throws {
        continueAfterFailure = false
        let page = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Saved tab fixture</title><style>body{margin:0;background:#205678;color:white;font:24px system-ui}p{padding:20px}</style>
        <p>Offline first paragraph</p><a target="_blank" href="/neighbor">Visit companion</a>
        \((1...16).map { "<p>Scrollable paragraph \($0)</p>" }.joined())
        <p>Offline last paragraph</p>
        """
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/offline.html": Data(page.utf8),
            "/neighbor": Data("<title>Online neighbor</title><h1>Companion page</h1>".utf8)
        ],
            responseHeaders: ["/offline.html":["Cache-Control":"no-cache"]])
        let root = try await server.start()
        server.releaseDownloads()
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-is_incognito", "NO", "-icloud_sync_enabled", "NO",
            "-soulo_primary_browser_window_id", UUID().uuidString, "-restore_last_page_on_launch", fromOverview ? "NO" : "YES",
            "-browser_link_opening_mode", "website", "-wallpaper_source", "gradient",
            "-browser_automatic_tab_pages", "YES", "-browser_toolbar_hidden", "NO", "-tab_overview_grouped", "NO",
            "-keep_fullscreen_browsing", "NO", "-ad_block_enabled","NO", "-privacy_https_upgrade_enabled","NO"]
        app.launch()
        defer { app.terminate() }
        app.open(root.appendingPathComponent("offline.html"))
        let first = app.webViews.staticTexts["Offline first paragraph"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        try await Task.sleep(for: .seconds(3))
        capture(app, "online-page")
        if fromOverview {
            app.webViews.links["Visit companion"].firstMatch.tap()
            XCTAssertTrue(app.webViews.staticTexts["Companion page"].firstMatch.waitForExistence(timeout: 10))
        }
        XCUIDevice.shared.press(.home)
        app.terminate()
        server.stop()
        app.launch()
        if fromOverview {
            let tabs = app.descendants(matching: .any)["home.tabs"].firstMatch
            XCTAssertTrue(tabs.waitForExistence(timeout: 10))
            tabs.tap()
            let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                "tabs.card.", "Saved tab fixture")).firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 6))
            capture(app, "saved-card")
            card.tap()
        }
        let reload = app.buttons["tabs.offline.reload"]
        // WebKit may already have restored a usable history item from its
        // HTTP cache. Explicitly reload it against the stopped server as well.
        if !reload.waitForExistence(timeout: 4), app.buttons["browser.reload"].exists {
            app.buttons["browser.reload"].tap()
        }
        guard reload.waitForExistence(timeout: 10) else { capture(app, "failed-restore"); XCTFail(app.debugDescription); return }
        capture(app, "restored-page")
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        let last = app.webViews.staticTexts["Offline last paragraph"].firstMatch
        for _ in 0..<4 where !last.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx:0.5,dy:0.7)).press(forDuration:0.05,
                thenDragTo:app.coordinate(withNormalizedOffset: CGVector(dx:0.5,dy:0.21)))
        }
        XCTAssertTrue(last.isHittable)
        reload.tap()
        XCTAssertTrue(last.waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["browser.tabs"].isHittable)
    }
}

extension TabOverviewLayoutUITests {
    func testDeckSwipesDismissOnlyTouchedCardAndOpenNeighbor() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone multitasking layout")
        XCUIDevice.shared.orientation = .portrait
        continueAfterFailure = false
        let colors = ["194563","c05a32","28695a","494081"]
        let pages = Dictionary(uniqueKeysWithValues: colors.enumerated().map { index, color in
            ("/stack\(index)", Data("""
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Stack page \(index)</title><body style="background:#\(color);color:white;font:20px system-ui;margin:18px">
            <h1>Page \(index)</h1><a style="color:white" href="/stack\(index + 1)" target="_blank">More \(index)</a>
            </body>
            """.utf8))
        })
        let server = try DownloadPlaybackHTTPFixture(files: pages)
        let root = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language","en-US","-is_incognito","YES","-icloud_sync_enabled","NO",
            "-browser_toolbar_hidden","NO","-privacy_https_upgrade_enabled","NO","-ad_block_enabled","NO",
            "-keep_fullscreen_browsing","NO","-tab_overview_grouped","NO","-browser_link_opening_mode","website",
            "-wallpaper_source","gradient"]
        app.launch()
        defer { app.terminate() }
        app.open(root.appendingPathComponent("stack0"))
        for i in 0..<3 {
            let link = app.webViews.links["More \(i)"].firstMatch
            XCTAssertTrue(link.waitForExistence(timeout:12))
            link.tap()
        }
        XCTAssertTrue(app.webViews.staticTexts["Page 3"].firstMatch.waitForExistence(timeout:10))
        let tabs = app.buttons["browser.tabs"]
        let initial = try XCTUnwrap(Int(tabs.label.prefix(while:\.isNumber)))
        tabs.tap()
        let done = app.buttons["tabs.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        func card(_ index: Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                "tabs.card.", "Stack page \(index)")).firstMatch
        }
        XCTAssertTrue(card(2).waitForExistence(timeout:5))
        capture(app,"stack-before-swipe")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx:0.35,dy:0.51))
        start.press(forDuration:0.04, thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.88,dy:0.51)),
                    withVelocity:.slow,thenHoldForDuration:0.4)
        try await Task.sleep(for:.milliseconds(450))
        capture(app,"stack-after-swipe")
        XCTAssertTrue(card(1).frame.contains(CGPoint(x: app.frame.midX,y: app.frame.midY)))
        let mid = CGPoint(x: app.frame.midX, y: app.frame.midY)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.51)).press(
            forDuration: 0.04, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.51)),
            withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(card(2).frame.contains(mid))
        start.press(forDuration: 0.04, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.51)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(card(1).frame.contains(mid))
        app.buttons["tabs.options"].tap()
        app.buttons["tabs.open-search"].tap()
        let field = app.textFields["tabs.search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Stack page 3")
        XCTAssertTrue(card(1).waitForNonExistence(timeout: 4))
        XCTAssertTrue(card(3).exists)
        app.buttons["tabs.cancel-search"].tap()
        XCTAssertTrue(card(1).waitForExistence(timeout: 4))
        XCTAssertTrue(card(1).frame.contains(mid))
        let center = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        center.press(forDuration:0.05, thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.49,dy:0.12)))
        XCTAssertTrue(card(1).waitForNonExistence(timeout:4))
        XCTAssertTrue(done.isHittable)
        capture(app, "stack-after-dismiss")
        center.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout:4))
        XCTAssertEqual(Int(tabs.label.prefix(while:\.isNumber)), initial - 1)
        XCTAssertTrue(app.webViews.staticTexts["Page 0"].firstMatch.waitForExistence(timeout:6))
    }
}
