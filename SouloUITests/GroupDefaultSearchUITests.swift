import XCTest

@available(iOS 16.4, *)
@MainActor
final class GroupDefaultSearchUITests: XCTestCase {
    private func argumentData(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value)
        return "<" + data.map { String(format: "%02x", $0) }.joined() + ">"
    }

    func testHomeQuickSearchUsesSelectedPlatformAndMatchesSearchWidth() async throws {
        try await checkHomeQuickSearch(landscape: false)
    }

    func testMetasoIsOnInChinaPlatformManagementByDefault() throws {
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = [
            "-app_language", "zh-Hans", "-icloud_sync_enabled", "NO", "-wallpaper_source", "solid",
            "-restore_last_page_on_launch", "NO", "-last_selected_region", "china", "-last_selected_group_id", "",
            "-platform_config", try argumentData([]), "-platform_management_layout", "list"
        ]
        app.launch()
        defer { app.terminate() }
        app.open(URL(string: "soulo://")!)
        let actions = app.buttons["search.actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 8))
        actions.tap()
        let manage = app.buttons["平台管理"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 4))
        manage.tap()
        let row = app.cells.containing(.staticText, identifier: "秘塔 AI 搜索").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(row.buttons["显示平台"].firstMatch.value as? String, "已开启")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "metaso-china"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testCenteredHomeQuickSearchKeepsPanelOpenWhenSwitchingGroups() async throws {
        try await checkHomeQuickSearchGroupSwitch(placement: "center")
    }

    func testBottomHomeQuickSearchKeepsPanelOpenWhenSwitchingGroups() async throws {
        try await checkHomeQuickSearchGroupSwitch(placement: "bottom")
    }

    func testHomeMenuSymbolAndTitleFollowPopoverAppearance() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        defer { app.terminate() }
        var previousMenuSize: CGSize?
        for appearance in ["light", "dark"] {
            let feedback = appearance == "light" ? "NO" : "YES"
            app.launchArguments = ["-app_language", "en-US", "-appearance", appearance, "-wallpaper_source", "gradient",
                "-icloud_sync_enabled", "NO", "-is_incognito", "NO", "-restore_last_page_on_launch", "NO",
                "-review.requestedOnce", "YES", "-browser.swipe.sound", feedback, "-browser.swipe.haptics", feedback,
                "-clipboard_prompt_enabled", "NO",
                "-home_toolbar_layout", "<dict><key>visibility</key><dict><key>search</key><false/><key>menu</key><false/></dict></dict>"]
            app.launch()
            app.open(try XCTUnwrap(URL(string: "soulo://")))
            let background = app.descendants(matching: .any)["home.menu.recovery"].firstMatch
            XCTAssertTrue(background.waitForExistence(timeout: 10))
            background.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).press(forDuration: 0.65)
            let search = app.buttons["home.menu.search"].firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            XCTAssertTrue(search.isHittable)
            let menu = app.descendants(matching: .any)["app.longPressMenu"].firstMatch
            XCTAssertTrue(menu.exists)
            if let previousMenuSize {
                XCTAssertEqual(menu.frame.width, previousMenuSize.width, accuracy: 1)
                XCTAssertEqual(menu.frame.height, previousMenuSize.height, accuracy: 1)
            }
            previousMenuSize = menu.frame.size
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "home-menu-" + appearance
            shot.lifetime = .keepAlways
            add(shot)

            // Sample the leading symbol and the title separately. A pre-tinted
            // black symbol can be invisible even when the title has high contrast.
            let image = try XCTUnwrap(search.screenshot().image.cgImage)
            let scale = CGFloat(image.width) / search.frame.width
            func ink(_ x: Range<CGFloat>) throws -> Int {
                let area = CGRect(x: x.lowerBound * scale, y: 0, width: (x.upperBound - x.lowerBound) * scale,
                                  height: CGFloat(image.height)).integral
                let crop = try XCTUnwrap(image.cropping(to: area))
                var values = [UInt8](repeating: 0, count: crop.width * crop.height)
                try values.withUnsafeMutableBytes { buffer in
                    let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                        bitsPerComponent: 8, bytesPerRow: crop.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
                    context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
                }
                values.sort()
                let tail = values.count / 100
                return Int(values[appearance == "dark" ? values.count - 1 - tail : tail])
            }
            let icon = try ink(0..<26)
            let title = try ink(48..<90)
            XCTAssertLessThan(abs(icon - title), 40, "The search icon must follow its title in \(appearance) mode")
            if appearance == "dark" { XCTAssertGreaterThan(icon, 180) }
            else { XCTAssertLessThan(icon, 90) }
            app.terminate()
        }
    }

    func testHomeBackgroundMenuFitsOnBothSidesAndStartsQuickSearch() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-wallpaper_source", "gradient", "-icloud_sync_enabled", "NO",
            "-is_incognito", "NO", "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES",
            "-browser.swipe.sound", "NO", "-browser.swipe.haptics", "NO", "-home_quick_search", "YES",
            "-clipboard_prompt_enabled", "NO",
            "-show_recent_searches_on_home", "NO", "-show_bookmarks_on_home", "YES", "-wrap_home_quick_links", "YES",
            "-home_toolbar_layout", "<dict><key>visibility</key><dict><key>search</key><false/><key>tabs</key><false/><key>menu</key><false/></dict></dict>"]
        app.launch()
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://")))
        let background = app.descendants(matching: .any)["home.menu.recovery"].firstMatch
        let field = app.textFields["search.query"].firstMatch
        let heading = app.buttons["home.heading.title"].firstMatch
        let search = app.buttons["home.menu.search"].firstMatch
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(background.waitForExistence(timeout: 10))
        XCTAssertTrue(heading.exists)
        for y: CGFloat in [0.15, 0.84] {
            let press = background.coordinate(withNormalizedOffset: CGVector(dx: 0.19, dy: y))
            let pressY = press.screenPoint.y
            press.press(forDuration: 0.65)
            XCTAssertTrue(search.waitForExistence(timeout: 4))
            let menu = app.descendants(matching: .any)["app.longPressMenu"].firstMatch
            XCTAssertTrue(menu.exists)
            if y < 0.5 {
                XCTAssertGreaterThanOrEqual(menu.frame.minY, pressY + 20)
            } else {
                XCTAssertLessThanOrEqual(menu.frame.maxY, pressY - 20)
            }
            XCTAssertTrue(search.isHittable)
            XCTAssertTrue(settings.isHittable)
            XCTAssertGreaterThan(settings.frame.minY - search.frame.minY, 4 * 40)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = y < 0.5 ? "menu-top" : "menu-bottom"
            shot.lifetime = .keepAlways
            add(shot)
            if y < 0.5 {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.83)).tap()
                XCTAssertTrue(search.waitForNonExistence(timeout: 3))
            }
        }
        search.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(heading.exists)
        XCTAssertFalse(app.descendants(matching: .any)["home.bookmarks"].firstMatch.exists)
        XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY)
        field.typeText("soulo")
        XCTAssertEqual(field.value as? String, "soulo")
        XCTAssertTrue(app.otherElements["home.quick-search.platforms"].waitForExistence(timeout: 4))
        // Reverse the menu's downward reveal, then re-open by swiping up.
        func swipeUp() {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.035, dy: 0.39))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.035, dy: 0.18))
            start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
        swipeUp()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        swipeUp()
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(heading.exists)
        XCTAssertEqual(field.value as? String, "soulo")
    }

    func testSwipeSearchRevealsKeyboardInBothDirectionsAndKeepsDraft() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-wallpaper_source", "gradient", "-icloud_sync_enabled", "NO",
            "-is_incognito", "NO", "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES",
            "-show_recent_searches_on_home", "NO", "-show_bookmarks_on_home", "NO",
            "-home_toolbar_layout", "<dict><key>visibility</key><dict><key>search</key><false/><key>title</key><false/><key>subtitle</key><false/><key>menu</key><true/></dict></dict>"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["home.menu"].waitForExistence(timeout: 10))
        let field = app.textFields["search.query"].firstMatch
        let keyboard = app.keyboards.firstMatch
        XCTAssertFalse(field.exists)
        func swipe(_ from: CGFloat, _ to: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: from))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: to))
            start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
        for sign: CGFloat in [1, -1] {
            swipe(0.46, 0.46 + sign * 0.21)
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
            XCTAssertLessThan(field.frame.maxY, keyboard.frame.minY)
            let capsule = app.otherElements["home.search.field"].firstMatch
            let key = app.buttons["search.quick.www"].firstMatch
            let docked = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                capsule.exists && key.exists && abs(key.frame.minY - capsule.frame.maxY - 8) <= 3
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [docked], timeout: 4), .completed)
            if sign > 0 { field.typeText("Swipe draft") }
            XCTAssertEqual(field.value as? String, "Swipe draft")
            swipe(0.4, 0.4 - sign * 0.21)
            XCTAssertTrue(field.waitForNonExistence(timeout: 4))
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 4))
        }
    }

    private func historyArguments(root: URL, platformID: String, platformCount: Int = 1, placement: String = "center") throws -> [String] {
        let platform: [String: Any] = [
            "id": platformID, "name": "History fixture", "iconName": "icon_google",
            "searchURLTemplate": root.appendingPathComponent("search").absoluteString + "?q=%@",
            "homeURL": root.absoluteString, "region": "international", "isBuiltIn": false,
            "isVisible": true, "sortOrder": 0, "usageCount": 0, "isCustom": true
        ]
        var platforms = [platform]
        for index in 1..<platformCount {
            var entry = platform
            entry["id"] = UUID().uuidString
            entry["name"] = "Platform \(index)"
            entry["sortOrder"] = index
            platforms.append(entry)
        }
        return ["-app_language", "en-US", "-wallpaper_source", "solid", "-icloud_sync_enabled", "NO",
            "-is_incognito", "NO", "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES",
            "-last_selected_region", "international", "-last_selected_group_id", "",
            "-show_recent_searches_on_home", "NO", "-privacy_https_upgrade_enabled", "NO",
            "-home_toolbar_layout", "{placement=bottom;searchPlacement=\(placement);}",
            "-platform_config_version", "47", "-platform_config", try argumentData(platforms)]
    }

    func testRecentSearchDeletionAndClearConfirmation() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_ISOLATED_HISTORY_TEST"] == "1"
                          && SouloUITestApplication.bundleIdentifier != "com.dkluge.Soulo",
                          "Clearing search history requires a separate disposable app installation")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let server = try DownloadPlaybackHTTPFixture(files: ["/search": Data("<h1>History test</h1>".utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = try historyArguments(root: root, platformID: UUID().uuidString) + ["-home_quick_search", "NO"]
        let query = app.textFields["search.query"].firstMatch
        let clear = app.buttons["home.search.clear-history"].firstMatch
        let delete = app.buttons.matching(identifier: "home.search.delete").firstMatch
        let keyboard = app.keyboards.firstMatch
        app.launch()
        defer { app.terminate() }
        for term in ["amber river", "green lake"] {
            XCTAssertTrue(query.waitForExistence(timeout: 10))
            query.tap()
            query.typeText(term + "\n")
            XCTAssertTrue(app.webViews.staticTexts["History test"].firstMatch.waitForExistence(timeout: 12))
            app.open(try XCTUnwrap(URL(string: "soulo://")))
        }
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.tap()
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        XCTAssertTrue(delete.isHittable)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "recent-search-controls"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertEqual(delete.value as? String, "green lake")
        delete.tap()
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(delete.value as? String, "amber river")
        app.buttons.matching(identifier: "home.search.fill").firstMatch.tap()
        XCTAssertEqual(query.value as? String, "amber river")
        XCTAssertFalse(clear.exists)
        app.buttons["search.clear"].tap()
        clear.tap()
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(clear.waitForExistence(timeout: 4))
        XCTAssertTrue(keyboard.exists)
        clear.tap()
        app.alerts.buttons["Clear All"].tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 4))
        XCTAssertTrue(keyboard.exists)
        XCTAssertFalse(delete.exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertFalse(clear.exists)
        XCTAssertFalse(delete.exists)
    }

    func testHiddenRecentSearchesAppearInBothHomeSearchModes() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let html = "<meta name='viewport' content='width=device-width,initial-scale=1'><h1>Search history fixture</h1>"
        let server = try DownloadPlaybackHTTPFixture(files: ["/search": Data(html.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let platformID = UUID().uuidString
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        let common = try historyArguments(root: root, platformID: platformID)
        let home = try XCTUnwrap(URL(string: "soulo://"))
        let term = "marigold atlas"
        let query = app.textFields["search.query"].firstMatch
        let result = app.webViews.staticTexts["Search history fixture"]
        let history = app.buttons.matching(identifier: "home.search.history-item")
            .matching(NSPredicate(format: "label CONTAINS %@", term)).firstMatch
        let platforms = app.otherElements["home.quick-search.platforms"]

        app.launchArguments = common + ["-home_quick_search", "NO"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        query.typeText(term + "\n")
        XCTAssertTrue(result.waitForExistence(timeout: 12))
        app.open(home)
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        XCTAssertFalse(history.exists)
        XCTAssertFalse(app.buttons["home.recent.collapse"].exists)
        XCTAssertFalse(app.otherElements["home.recent.terms"].exists)
        query.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        query.typeText("marigold")
        XCTAssertTrue(history.isHittable)
        history.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 10))

        app.terminate()
        app.launchArguments = common + ["-home_quick_search", "YES"]
        app.launch()
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["home.recent.collapse"].exists)
        XCTAssertFalse(app.otherElements["home.recent.terms"].exists)
        query.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertFalse(platforms.exists)
        let recent = XCTAttachment(screenshot: app.screenshot())
        recent.name = "home-recent-search-arrows"
        recent.lifetime = .keepAlways
        add(recent)
        query.typeText("marigold")
        XCTAssertTrue(platforms.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(history.isHittable, app.debugDescription)
        history.tap()
        XCTAssertEqual(query.value as? String, term)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertTrue(platforms.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "home-platforms-with-matching-history"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        platforms.buttons["browser.platform." + platformID].tap()
        XCTAssertTrue(result.waitForExistence(timeout: 10))
    }

    func testQuickSearchReopensAfterClosingPanelAndReturningFromAResult() async throws {
        continueAfterFailure = false
        let server = try DownloadPlaybackHTTPFixture(files: ["/search": Data("<h1>Quick search result</h1>".utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        let id = UUID().uuidString
        app.launchArguments = try historyArguments(root: root, platformID: id, platformCount: 12)
            + ["-home_quick_search", "YES", "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO"]
        app.launch()
        defer { app.terminate() }
        let query = app.textFields["search.query"].firstMatch
        let panel = app.otherElements["home.quick-search.platforms"]
        let keyboard = app.keyboards.firstMatch
        let field = app.otherElements["home.search.field"]
        XCTAssertTrue(query.waitForExistence(timeout: 12))
        let restingY = field.frame.midY
        query.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        query.typeText("garden")
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let dockedY = field.frame.midY
        panel.buttons["browser.platforms.close"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(query.value as? String, "garden")
        query.typeText(" flowers")
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(field.frame.midY, dockedY, accuracy: 2)
        panel.buttons["browser.platform." + id].tap()
        XCTAssertTrue(app.webViews.staticTexts["Quick search result"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        app.buttons["Home Screen"].firstMatch.tap()
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        XCTAssertFalse(panel.exists)
        XCTAssertEqual(field.frame.midY, restingY, accuracy: 2)
        query.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        if app.buttons["search.clear"].exists { app.buttons["search.clear"].tap() }
        query.typeText("orchids")
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(query.value as? String, "orchids")
        XCTAssertLessThan(panel.frame.maxY, field.frame.minY)
        XCTAssertEqual(field.frame.midY, dockedY, accuracy: 2)
    }

    #if targetEnvironment(simulator)
    func testQuickSearchFollowsIPadKeyboardWithoutCoveringTheQuery() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        let root = try XCTUnwrap(URL(string: "http://127.0.0.1/"))
        app.launchArguments = try historyArguments(root: root, platformID: UUID().uuidString, platformCount: 28)
            + ["-home_quick_search", "YES"]
        app.launch()
        defer { app.terminate() }
        let query = app.textFields["search.query"].firstMatch
        let keyboard = app.keyboards.firstMatch
        let panel = app.otherElements["home.quick-search.platforms"]
        let field = app.otherElements["home.search.field"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let threshold = app.frame.width * 0.6
        // XCTest starts an inward pinch on the iPad Delete key. Enter the
        // query in floating mode, then redock with the live query intact.
        func switchKeyboard(floating: Bool) {
            let switched = NSPredicate { _, _ in
                keyboard.exists && (keyboard.frame.width < threshold) == floating
            }
            // Some simulator versions ignore the first two-finger gesture.
            for _ in 0..<2 where !switched.evaluate(with: nil) {
                keyboard.pinch(withScale: floating ? 0.3 : 3, velocity: floating ? -1.2 : 2)
                let ready = XCTNSPredicateExpectation(predicate: switched, object: nil)
                if XCTWaiter.wait(for: [ready], timeout: 3) == .completed { break }
            }
            XCTAssertTrue(switched.evaluate(with: nil), "iPadOS did not switch keyboard mode")
        }
        switchKeyboard(floating: true)
        query.typeText("garden")
        func checkLayout(floating: Bool) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                keyboard.exists && (keyboard.frame.width < threshold) == floating &&
                    panel.exists && field.isHittable && !field.frame.intersects(keyboard.frame) &&
                    !panel.frame.intersects(keyboard.frame) && panel.frame.maxY <= field.frame.minY
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
            XCTAssertEqual(query.value as? String, "garden")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = floating ? "quick-panel-ipad-floating" : "quick-panel-ipad-docked"
            shot.lifetime = .keepAlways
            add(shot)
        }
        checkLayout(floating: true)
        switchKeyboard(floating: false)
        checkLayout(floating: false)
        query.typeText("s")
        XCTAssertEqual(query.value as? String, "gardens")
    }
    #endif

    func testQuickSearchScrollReclaimsSpaceAndRestoresMatchesWithoutLosingFocus() async throws {
        try await checkQuickSearchScrolling(placement: "center")
    }

    func testBottomQuickSearchKeepsFieldAboveKeyboardWhileScrolling() async throws {
        try await checkQuickSearchScrolling(placement: "bottom")
    }

    private func checkQuickSearchScrolling(placement: String) async throws {
        continueAfterFailure = false
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let server = try DownloadPlaybackHTTPFixture(files: ["/search": Data("<h1>Platform result</h1>".utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        let common = try historyArguments(root: root, platformID: UUID().uuidString, platformCount: 42, placement: placement)
        let query = app.textFields["search.query"].firstMatch
        let keyboard = app.keyboards.firstMatch
        let panel = app.otherElements["home.quick-search.platforms"]
        let grid = panel.scrollViews.firstMatch
        let matches = app.otherElements["home.quick-search.suggestions"]
        let field = app.otherElements["home.search.field"]
        let expand = app.buttons["home.quick-search.expand"]
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "quick-panel-" + placement + "-" + name
            shot.lifetime = .keepAlways
            add(shot)
        }

        // Seed matching terms locally. The checks also run without a live autocomplete provider.
        defer { app.terminate() }
        app.launchArguments = common + ["-home_quick_search", "NO"]
        for term in ["marigold atlas", "marigold tea"] {
            app.launch()
            XCTAssertTrue(query.waitForExistence(timeout: 12))
            query.tap()
            query.typeText(term + "\n")
            XCTAssertTrue(app.webViews.staticTexts["Platform result"].waitForExistence(timeout: 12))
            app.terminate()
        }
        app.launchArguments = common + ["-home_quick_search", "YES"]
        app.launch()
        XCTAssertTrue(query.waitForExistence(timeout: 12))
        let restingY = field.frame.midY
        query.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        query.typeText("marigold")
        XCTAssertTrue(matches.waitForExistence(timeout: 5))
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        let initial = grid.frame
        let fieldY = field.frame.midY
        capture("open")
        XCTAssertLessThanOrEqual(panel.frame.maxY, matches.frame.minY + 1)
        XCTAssertLessThan(matches.frame.maxY, field.frame.minY)
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 2)
        // The first shortcut is the top of the accessory. XCUI's keyboard
        // frame may omit both this row and the system prediction strip.
        let shortcut = app.buttons["search.quick.https"].firstMatch
        XCTAssertTrue(shortcut.isHittable)
        XCTAssertEqual(shortcut.frame.minY - field.frame.maxY, 8, accuracy: 4)
        XCTAssertEqual(shortcut.frame.height, 44, accuracy: 1)
        let shortcutY = shortcut.frame.midY
        XCTAssertGreaterThanOrEqual(initial.height, 2 * panel.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'browser.platform.'")).firstMatch.frame.height)
        grid.swipeUp()
        XCTAssertTrue(expand.waitForExistence(timeout: 4))
        XCTAssertTrue(matches.waitForNonExistence(timeout: 3))
        capture("collapsed")
        XCTAssertGreaterThan(grid.frame.height, initial.height + 12)
        XCTAssertEqual(field.frame.midY, fieldY, accuracy: 2)
        XCTAssertEqual(shortcut.frame.midY, shortcutY, accuracy: 1)
        XCTAssertTrue(keyboard.exists)
        grid.swipeDown()
        XCTAssertTrue(matches.waitForExistence(timeout: 4))
        XCTAssertEqual(grid.frame.height, initial.height, accuracy: 2)
        grid.swipeUp()
        XCTAssertTrue(expand.waitForExistence(timeout: 4))
        expand.tap()
        XCTAssertTrue(matches.waitForExistence(timeout: 4))
        grid.swipeUp()
        XCTAssertTrue(expand.waitForExistence(timeout: 4))
        query.typeText(" a")
        XCTAssertTrue(matches.waitForExistence(timeout: 4))
        XCTAssertEqual(query.value as? String, "marigold a")
        XCTAssertTrue(keyboard.exists)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 2, dy: field.frame.midY - app.frame.minY)).tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertEqual(field.frame.midY, restingY, accuracy: 2)
    }

    private func checkHomeQuickSearchGroupSwitch(placement: String) async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let page = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <h1 id='result'></h1><script>
        document.getElementById('result').textContent = 'Group platform: ' + new URLSearchParams(location.search).get('q');
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/group": Data(page.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let chinaID = UUID()
        let internationalID = UUID()
        let groupID = UUID()
        func platform(id: UUID, name: String, path: String, region: String) -> [String: Any] {
            ["id": id.uuidString, "name": name, "iconName": "icon_google",
             "searchURLTemplate": root.appendingPathComponent(path).absoluteString + "?q=%@",
             "homeURL": root.absoluteString, "region": region, "isBuiltIn": false,
             "isVisible": true, "sortOrder": 0, "usageCount": 0, "isCustom": true]
        }
        let platforms = [platform(id: chinaID, name: "China fixture", path: "china", region: "china"),
                         platform(id: internationalID, name: "International fixture", path: "group", region: "international")]
        let groups = [["id": groupID.uuidString, "name": "Custom fixture", "platformIDs": [internationalID.uuidString]] as [String: Any]]
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-wallpaper_source", "solid", "-icloud_sync_enabled", "NO",
            "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES", "-home_quick_search", "YES",
            "-is_incognito", placement == "center" ? "YES" : "NO",
            "-home_toolbar_layout", "{placement=bottom;searchPlacement=\(placement);}",
            "-privacy_https_upgrade_enabled", "NO", "-platform_config_version", "47",
            "-platform_config", try argumentData(platforms), "-custom_groups", try argumentData(groups)]
        app.launch()
        defer { app.terminate() }
        let query = app.textFields["search.query"].firstMatch
        let keyboard = app.keyboards.firstMatch
        let field = app.otherElements["home.search.field"]
        let panel = app.otherElements["home.quick-search.platforms"]
        let picker = panel.buttons["browser.platformGroupPicker"]
        let chinaPlatform = panel.buttons["browser.platform." + chinaID.uuidString]
        let internationalPlatform = panel.buttons["browser.platform." + internationalID.uuidString]

        func selectGroup(_ id: String, title: String, platform: XCUIElement) {
            XCTAssertTrue(picker.waitForExistence(timeout: 5))
            picker.tap()
            let option = app.buttons["browser.platformGroup." + id]
            XCTAssertTrue(option.waitForExistence(timeout: 5), "The group menu must stay open while editing")
            option.tap()
            XCTAssertTrue(platform.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(picker.label, title)
            XCTAssertTrue(keyboard.exists)
            XCTAssertEqual(query.value as? String, "123")
        }

        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        query.typeText("123")
        XCTAssertTrue(picker.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(panel.frame.maxY, field.frame.minY)
        selectGroup("region:china", title: "China", platform: chinaPlatform)
        selectGroup("region:international", title: "International", platform: internationalPlatform)
        XCTAssertFalse(chinaPlatform.exists)
        selectGroup("group:" + groupID.uuidString, title: "Custom fixture", platform: internationalPlatform)
        query.typeText("x")
        XCTAssertEqual(query.value as? String, "123x")
        XCTAssertTrue(panel.exists)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 2, dy: field.frame.midY - app.frame.minY)).tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertEqual(query.value as? String, "123x")

        app.terminate()
        app.launch()
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        query.typeText("123")
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertEqual(picker.label, "Custom fixture")
        query.typeText("\n")
        XCTAssertTrue(app.webViews.staticTexts["Group platform: 123"].waitForExistence(timeout: 15))
    }

    func testLandscapeIPadQuickSearchUsesMoreVerticalSpaceAboveKeyboard() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires an iPad")
        try await checkHomeQuickSearch(landscape: true)
    }

    func testBottomHomeSearchShowsLiveSuggestionsAboveTheField() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_LIVE_SEARCH_SUGGESTIONS"] == "1",
            "Requires a reachable live suggestion service")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-wallpaper_source", "solid", "-icloud_sync_enabled", "NO",
            "-restore_last_page_on_launch", "NO", "-home_quick_search", "NO", "-last_selected_region", "china",
            "-home_toolbar_layout", "{placement=bottom;searchPlacement=bottom;}", "-review.requestedOnce", "YES"]
        app.launch()
        defer { app.terminate() }
        let query = app.textFields["search.query"]
        let field = app.otherElements["home.search.field"]
        let panel = app.otherElements["home.search.suggestions"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        query.typeText("swift")
        XCTAssertTrue(panel.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(panel.buttons.firstMatch.isHittable, app.debugDescription)
        XCTAssertEqual(panel.frame.minX, field.frame.minX, accuracy: 2)
        XCTAssertEqual(panel.frame.width, field.frame.width, accuracy: 2)
        XCTAssertLessThan(panel.frame.maxY, field.frame.minY)
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY)
        XCTAssertFalse(app.otherElements["home.quick-search.platforms"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "bottom-search-suggestions"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func checkHomeQuickSearch(landscape: Bool) async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let page = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <h1 id='result'></h1><script>
        document.getElementById('result').textContent = 'Second platform: ' + new URLSearchParams(location.search).get('q');
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/second": Data(page.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let first = UUID()
        let target = UUID()
        let filler = (1...(landscape ? 34 : 22)).map { (UUID(), "Platform \($0)", "first") }
        let entries = [(first, "First platform", "first")] + filler + [(target, "Second platform", "second")]
        let platforms: [[String: Any]] = entries.enumerated().map { index, item in
                ["id": item.0.uuidString, "name": item.1, "iconName": "icon_google",
                 "searchURLTemplate": root.appendingPathComponent(item.2).absoluteString + "?q=%@",
                 "homeURL": root.absoluteString, "region": "international", "isBuiltIn": false,
                 "isVisible": true, "sortOrder": index, "usageCount": 0, "isCustom": true]
        }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-platform_management_layout", "list",
            "-wallpaper_source", "solid", "-icloud_sync_enabled", "NO", "-restore_last_page_on_launch", "NO",
            "-review.requestedOnce", "YES", "-home_toolbar_actions", "(platforms)",
            "-home_toolbar_layout", "{placement=bottom;searchPlacement=center;}",
            "-privacy_https_upgrade_enabled", "NO", "-platform_config", try argumentData(platforms),
            "-platform_config_version", "47", "-last_selected_region", "international", "-last_selected_group_id", ""]
        app.launch()
        defer { app.terminate() }
        let platformSettings = app.buttons["home.toolbar.0"]
        XCTAssertTrue(platformSettings.waitForExistence(timeout: 10), app.debugDescription)
        platformSettings.tap()
        let preference = app.switches["platform.home-quick-search"]
        XCTAssertTrue(preference.waitForExistence(timeout: 5), app.debugDescription)
        if preference.value as? String == "1" {
            preference.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        XCTAssertFalse(app.buttons["platform.guide.done"].exists)
        preference.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let guide = app.staticTexts["platform.guide.quickSearch"]
        XCTAssertTrue(guide.waitForExistence(timeout: 5), app.debugDescription)
        let guideScreenshot = XCTAttachment(screenshot: app.screenshot())
        guideScreenshot.name = "platform-quick-search-guide"
        guideScreenshot.lifetime = .keepAlways
        add(guideScreenshot)
        app.buttons["platform.guide.done"].tap()
        XCTAssertEqual(preference.value as? String, "1")
        app.terminate()
        app.launch()

        let field = app.otherElements["home.search.field"]
        let query = app.textFields["search.query"].firstMatch
        let panel = app.otherElements["home.quick-search.platforms"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        XCTAssertFalse(panel.exists)
        query.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let fieldBeforeTyping = field.frame
        query.typeText("swift tests")
        XCTAssertTrue(panel.waitForExistence(timeout: 5), app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "home-quick-search-platforms"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let panelFrame = panel.frame, fieldFrame = field.frame
            return abs(panelFrame.minX - fieldFrame.minX) < 2 && abs(panelFrame.maxX - fieldFrame.maxX) < 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [aligned], timeout: 3), .completed)
        XCTAssertLessThan(panel.frame.maxY, field.frame.minY)
        XCTAssertEqual(field.frame.midY, fieldBeforeTyping.midY, accuracy: 2)
        XCTAssertLessThanOrEqual(panel.frame.maxY, app.keyboards.firstMatch.frame.minY + 2)
        let grid = panel.scrollViews.firstMatch
        let firstPlatform = panel.buttons["browser.platform." + first.uuidString]
        XCTAssertTrue(firstPlatform.isHittable)
        XCTAssertGreaterThan(grid.frame.height, firstPlatform.frame.height)
        let rowHeight = firstPlatform.frame.height + 6
        if landscape {
            XCTAssertGreaterThan(grid.frame.height, 2 * rowHeight)
        }
        XCTAssertLessThanOrEqual(grid.frame.height, (landscape ? 4 : 3) * rowHeight + 2)
        let targetPlatform = panel.buttons["browser.platform." + target.uuidString]
        XCTAssertFalse(targetPlatform.isHittable)
        for _ in 0..<4 where !targetPlatform.isHittable { grid.swipeUp() }
        XCTAssertTrue(app.keyboards.firstMatch.exists, "Scrolling through platforms must keep the search field active")
        XCTAssertTrue(targetPlatform.isHittable, app.debugDescription)
        targetPlatform.tap()
        XCTAssertTrue(app.webViews.staticTexts["Second platform: swift tests"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    }

    func testPlatformMenusShareAutoHideAndRespectNeverHideDomains() async throws {
        continueAfterFailure = false
        let search = """
        <meta name='viewport' content='width=device-width,initial-scale=1'>
        <h1 id='status'>Search fixture</h1><a href='/go'>Open result</a>
        <button id='script' onclick="document.body.dataset.synthetic='done'">Script button</button>
        <div style='height:2400px;background:linear-gradient(white,#ddd)'>Scrollable content</div>
        <script>setTimeout(()=>{
          document.querySelector('#script').click();
          history.replaceState(null,'',location.pathname+'?automatic=1');
          document.querySelector('#status').textContent='Automatic transition complete';
        },700);</script>
        """
        let detail = "<meta name='viewport' content='width=device-width,initial-scale=1'><h1>Result fixture</h1><button onclick='history.back()'>Return to results</button>"
        // Keep the configured platform host distinct from the result host.
        // The bar stays visible on a platform's own domain even after a tap.
        let server = try DownloadPlaybackHTTPFixture(files: ["/search": Data(search.utf8), "/detail": Data(detail.utf8)],
                                                     redirects: ["/go": (host: "localhost", path: "/detail")])
        let root = try await server.start(); defer { server.stop() }
        let platform: [String: Any] = ["id": UUID().uuidString, "name": "Fixture", "iconName": "icon_google", "searchURLTemplate": root.appendingPathComponent("search").absoluteString + "?q=%@", "homeURL": root.absoluteString, "region": "international", "isBuiltIn": false, "isVisible": true, "sortOrder": 0, "usageCount": 0, "isCustom": true]
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-wallpaper_source", "solid", "-icloud_sync_enabled", "NO", "-privacy_https_upgrade_enabled", "NO", "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO", "-platform_config", try argumentData([platform]), "-platform_config_version", "43", "-last_selected_region", "international", "-last_selected_group_id", ""]
        app.launchArguments += ["-show_platform_bar", "YES", "-platform_bar_never_hide_hosts", "(127.0.0.1)",
            "-browser_link_opening_mode", "website", "-ad_block_confirm_cross_domain", "NO", "-is_incognito", "NO",
            "-restore_last_page_on_launch", "NO", "-browser_toolbar_actions", "(home,back,tabs,more)"]
        app.launch(); defer { app.terminate() }
        app.open(URL(string: "soulo://")!)
        let query = app.textFields["search.query"].firstMatch
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        app.buttons["search.actions"].tap()
        let homeToggle = app.switches["home.auto-hide-platforms"]
        XCTAssertTrue(homeToggle.waitForExistence(timeout: 5), app.debugDescription)
        let menu = app.descendants(matching: .any)["search.actions.panel"].firstMatch
        XCTAssertTrue(menu.frame.maxY <= query.frame.minY || menu.frame.minY >= query.frame.maxY)
        let menuShot = XCTAttachment(screenshot: app.screenshot())
        menuShot.name = "home-search-actions"
        menuShot.lifetime = .keepAlways
        add(menuShot)
        if homeToggle.value as? String == "1" { homeToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        XCTAssertEqual(homeToggle.value as? String, "0")
        homeToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let hint = app.alerts["Auto-hide Platform Bar"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(hint.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Never Hide On")).firstMatch.exists)
        hint.buttons["Done"].tap()
        query.tap(); query.typeText("first query\n")
        let automatic = app.webViews.staticTexts["Automatic transition complete"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 15), app.debugDescription)
        let picker = app.buttons["search.group-picker"]
        XCTAssertTrue(picker.exists, "Automatic URL changes and script clicks must keep the platform bar visible")
        app.webViews.firstMatch.swipeUp()
        // Scrolling collapses all top chrome temporarily, independently of the host list.
        app.webViews.firstMatch.swipeDown()
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "Scrolling back must restore the exempt platform bar")
        automatic.tap()
        XCTAssertTrue(picker.exists, "The exempt search site keeps its bar even after a tap")
        app.webViews.links["Open result"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Result fixture"].waitForExistence(timeout: 10))
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
        app.webViews.buttons["Return to results"].tap()
        XCTAssertTrue(automatic.waitForExistence(timeout: 10))
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "Returning to the actual tapped search document must restore the bar")
        picker.tap()
        let browserToggle = app.switches["search.auto-hide-platforms"]
        XCTAssertTrue(browserToggle.waitForExistence(timeout: 5)); XCTAssertEqual(browserToggle.value as? String, "1")
        browserToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        // Dismiss the popover without touching webpage content.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.6)).tap()
        app.webViews.links["Open result"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Result fixture"].waitForExistence(timeout: 10))
        XCTAssertTrue(picker.exists, "When disabled, the off-list site keeps the platform bar")
        app.buttons["browser.action.home"].firstMatch.tap()
        XCTAssertTrue(query.waitForExistence(timeout: 5)); app.buttons["search.actions"].tap()
        XCTAssertTrue(homeToggle.waitForExistence(timeout: 5)); XCTAssertEqual(homeToggle.value as? String, "0", "Home and browser menus share one preference")
    }

    func testAllPlatformsDisabledHomeNewTabAndBookmarkWorkAfterRestart() async throws {
        continueAfterFailure = false
        let title = "FallbackBookmark-" + UUID().uuidString.prefix(6)
        let searchHTML = "<html><head><title>Fallback search</title><meta name='viewport' content='width=device-width,initial-scale=1'></head><body><h1>Fallback search loaded</h1></body></html>"
        let bookmarkHTML = "<html><head><title>\(title)</title><meta name='viewport' content='width=device-width,initial-scale=1'></head><body><h1>Bookmark target loaded</h1></body></html>"
        let server = try DownloadPlaybackHTTPFixture(files: ["/search": Data(searchHTML.utf8), "/bookmark": Data(bookmarkHTML.utf8)])
        let root = try await server.start(); defer { server.stop() }
        let platform: [String: Any] = ["id": UUID().uuidString, "name":"Hidden", "iconName":"icon_google", "searchURLTemplate":"https://example.com/?q=%@", "homeURL":"https://example.com", "region":"international", "isBuiltIn":true,"isVisible":false,"sortOrder":0,"usageCount":0,"isCustom":false]
        let engine: [String: Any] = ["id":UUID().uuidString,"name":"Fixture","template":root.appendingPathComponent("search").absoluteString+"?q=%@","homeURL":root.absoluteString,"icon":"icon_google"]
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language","en-US","-privacy_https_upgrade_enabled","NO","-browser_toolbar_hidden","NO","-keep_fullscreen_browsing","NO",
            "-platform_config",try argumentData([platform]),"-platform_config_version","43","-group_default_search_engines",try argumentData(["region:china":engine]),
            "-last_selected_region","china","-last_selected_group_id","","-browser_toolbar_actions","(home,bookmark,tabs,more)"]
        app.launch(); app.open(URL(string:"soulo://")!)
        let field = app.textFields["search.query"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout:10),app.debugDescription)
        field.tap(); field.typeText("native fallback one\n")
        XCTAssertTrue(app.webViews.staticTexts["Fallback search loaded"].waitForExistence(timeout:20),app.debugDescription)
        XCTAssertFalse(app.buttons["search.group-picker"].exists, "Fallback search must not show the platform row")
        let hiddenRow = XCTAttachment(screenshot: app.screenshot())
        hiddenRow.name = "search-without-platform-row"; hiddenRow.lifetime = .keepAlways; add(hiddenRow)
        app.buttons["browser.tabs"].tap()
        app.buttons["tabs.options"].tap()
        let newTab = app.buttons["tabs.new-tab"]
        XCTAssertTrue(newTab.waitForExistence(timeout:5),app.debugDescription); newTab.tap()
        let newField = app.textFields["search.query"].firstMatch
        XCTAssertTrue(newField.waitForExistence(timeout:5),app.debugDescription)
        newField.tap();newField.typeText("native fallback two\n")
        XCTAssertTrue(app.webViews.staticTexts["Fallback search loaded"].waitForExistence(timeout:20),app.debugDescription)
        XCTAssertFalse(app.buttons["search.group-picker"].exists)
        var route=URLComponents();route.scheme="soulo";route.host="open"
        route.queryItems=[URLQueryItem(name:"url",value:root.appendingPathComponent("bookmark").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        XCTAssertTrue(app.webViews.staticTexts["Bookmark target loaded"].waitForExistence(timeout:20),app.debugDescription)
        app.buttons["Bookmarks"].firstMatch.tap()
        app.buttons["bookmark.toast.dismiss"].tap()
        let added = app.buttons["bookmark.fill"]
        XCTAssertTrue(added.waitForExistence(timeout: 5), app.debugDescription)
        app.terminate();app.launch();app.open(URL(string:"soulo://bookmarks")!)
        let saved = app.buttons.matching(NSPredicate(format:"label CONTAINS %@",String(title))).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout:10),app.debugDescription);saved.tap()
        XCTAssertTrue(app.webViews.staticTexts["Bookmark target loaded"].waitForExistence(timeout:20),app.debugDescription)
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="bookmark-open-with-all-platforms-disabled";shot.lifetime = .keepAlways;add(shot)
        app.buttons["Bookmarks"].firstMatch.tap()

        // Restoring an enabled platform must restore the switcher for searches.
        var enabledPlatform = platform
        enabledPlatform["name"] = "Fixture platform"
        enabledPlatform["region"] = "china"
        enabledPlatform["isVisible"] = true
        enabledPlatform["searchURLTemplate"] = root.appendingPathComponent("search").absoluteString + "?q=%@"
        enabledPlatform["homeURL"] = root.absoluteString
        let configIndex = try XCTUnwrap(app.launchArguments.firstIndex(of: "-platform_config"))
        app.terminate()
        app.launchArguments[configIndex + 1] = try argumentData([enabledPlatform])
        app.launch(); app.open(URL(string: "soulo://")!)
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap(); field.typeText("enabled platform search\n")
        XCTAssertTrue(app.webViews.staticTexts["Fallback search loaded"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.buttons["search.group-picker"].exists, "An enabled platform keeps the switcher available")
        let visibleRow = XCTAttachment(screenshot: app.screenshot())
        visibleRow.name = "search-with-enabled-platform-row"; visibleRow.lifetime = .keepAlways; add(visibleRow)
        app.terminate()
    }
    func testCrossRegionDropWorksInGridAndListAndSurvivesRestart() throws {
        continueAfterFailure = false
        for layout in ["grid","list"] {
            let sourceID=UUID(),keepID=UUID(),targetID=UUID()
            func platform(_ id:UUID,_ name:String,_ region:String,_ order:Int)->[String:Any] {
                ["id":id.uuidString,"name":name,"iconName":"icon_google","searchURLTemplate":"https://example.com/?q=%@&engine=\(name)","homeURL":"https://example.com/","region":region,"isBuiltIn":false,"isVisible":true,"sortOrder":order,"usageCount":0,"isCustom":true]
            }
            let data=try argumentData([platform(sourceID,"Drag source","china",0),platform(keepID,"Keep China","china",1),platform(targetID,"Drop target","international",0)])
            let app=XCUIApplication(bundleIdentifier:SouloUITestApplication.bundleIdentifier)
            app.launchArguments=["-app_language","en-US","-platform_management_layout",layout,"-icloud_sync_enabled","NO","-platform_config",data,"-platform_config_version","47","-custom_groups",try argumentData([])]
            func open() {
                app.launch();app.open(URL(string:"soulo://")!)
                XCTAssertTrue(app.buttons["home.menu"].waitForExistence(timeout:10));app.buttons["home.menu"].tap()
                app.buttons["Settings"].firstMatch.tap()
                let platforms=app.buttons["Platforms"].firstMatch
                XCTAssertTrue(platforms.waitForExistence(timeout:5));platforms.tap()
                XCTAssertTrue(app.buttons["platform.layout"].waitForExistence(timeout:5))
            }
            open()
            let prefix=layout == "grid" ? "platform.grid." : "platform.row."
            func item(_ id:UUID)->XCUIElement {
                if layout == "list" { return app.cells.containing(.any,identifier:prefix+id.uuidString).firstMatch }
                return app.descendants(matching:.any).matching(identifier:prefix+id.uuidString).firstMatch
            }
            let source=item(sourceID),target=item(targetID)
            XCTAssertTrue(source.waitForExistence(timeout:5));XCTAssertTrue(target.waitForExistence(timeout:5))
            if layout == "grid" {
                XCTAssertTrue(source.isHittable);XCTAssertTrue(target.isHittable,app.debugDescription)
            } else {
                // List rows are accessibility containers with a separate
                // visibility button. Their center remains a real drag surface.
                XCTAssertGreaterThan(source.frame.height,20,app.debugDescription)
                XCTAssertGreaterThan(target.frame.height,20,app.debugDescription)
                XCTAssertTrue(source.frame.intersects(app.frame))
                XCTAssertTrue(target.frame.intersects(app.frame))
            }
            source.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).press(forDuration:0.9,
                thenDragTo:target.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)),withVelocity:.slow,thenHoldForDuration:0.4)
            let region=app.descendants(matching:.any).matching(identifier:"platform.group.international").firstMatch
            let moved=XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in source.exists && region.exists && source.frame.minY > region.frame.minY },object:nil)
            XCTAssertEqual(XCTWaiter.wait(for:[moved],timeout:5),.completed,app.debugDescription)
            XCTAssertFalse(app.textFields["platform.name"].exists,"Dragging must not open the editor")
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name="cross-region-platform-drop-"+layout;shot.lifetime = .keepAlways;add(shot)
            app.terminate()
            // The saved configuration must be read without test fixture overrides.
            app.launchArguments=["-app_language","en-US","-platform_management_layout",layout,"-icloud_sync_enabled","NO"]
            open()
            XCTAssertTrue(item(sourceID).waitForExistence(timeout:5));XCTAssertTrue(region.exists)
            XCTAssertGreaterThan(item(sourceID).frame.minY,region.frame.minY,"The destination persists after relaunch")
            if layout == "list" {
                let row = item(sourceID), visibility = row.buttons["Show platform"]
                XCTAssertTrue(visibility.exists, app.debugDescription)
                visibility.tap()
                XCTAssertEqual(visibility.value as? String, "Disabled")
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
                let editor = app.textFields.matching(NSPredicate(format: "value == %@", "Drag source")).firstMatch
                XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
                app.navigationBars.buttons["Cancel"].firstMatch.tap()
                XCTAssertTrue(row.waitForExistence(timeout: 5))
                row.swipeLeft()
                let delete = app.buttons["Delete"].firstMatch
                XCTAssertTrue(delete.waitForExistence(timeout: 5)); delete.tap()
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: row)], timeout: 5), .completed)
            }
            app.terminate()
        }
    }

    private func replace(_ field: XCUIElement, with value: String) {
        let old = field.value as? String ?? ""
        field.tap(); field.press(forDuration: 0.7)
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        let selectAll = app.buttons["Select All"]
        if selectAll.waitForExistence(timeout: 2) {
            selectAll.tap(); field.typeText(value)
        } else {
            // Tap below the final line to place the caret at the end.
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value)
        }
        XCTAssertEqual(field.value as? String, value)
    }
    func testGroupDefaultEditorAndBatchImportDefaults() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language","en-US","-platform_management_layout","list"]
        app.launch();app.open(URL(string:"soulo://")!)
        XCTAssertTrue(app.buttons["home.menu"].waitForExistence(timeout:10))
        app.buttons["home.menu"].tap();app.buttons["Settings"].firstMatch.tap()
        let platformLink = app.buttons["Platforms"].firstMatch
        XCTAssertTrue(platformLink.waitForExistence(timeout: 5), app.debugDescription); platformLink.tap()
        let entry=app.buttons["platform.default-search.china"]
        XCTAssertTrue(entry.waitForExistence(timeout:5),app.debugDescription);entry.tap()
        let name=app.textFields["group-search.engineName"]
        let url=app.textFields["group-search.template"].exists ? app.textFields["group-search.template"] : app.textViews["group-search.template"]
        let originalName = "Baidu", originalURL = "https://www.baidu.com/s?wd=%@"
        replace(name,with:"UI Search");replace(url,with:"https://example.com")
        app.buttons["group-search.save"].tap()
        XCTAssertTrue(app.staticTexts["Enter a name and a valid HTTP or HTTPS search URL containing %@."].waitForExistence(timeout:5),app.debugDescription)
        replace(url,with:"https://example.com/?q=%@")
        app.buttons["group-search.save"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout:5));XCTAssertTrue(entry.label.localizedCaseInsensitiveContains("UI Search"))
        entry.tap();replace(name,with:originalName);replace(url,with:originalURL);app.buttons["group-search.save"].tap()
        app.buttons["platform.managementMenu"].tap();app.buttons["Batch Import"].firstMatch.tap()
        let groupName=app.textFields["batch-import.groupName"]
        XCTAssertTrue(groupName.waitForExistence(timeout:5),app.debugDescription)
        XCTAssertTrue((groupName.value as? String ?? "").hasPrefix("Imported Group"))
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="batch-import-default-new-group";shot.lifetime = .keepAlways;add(shot)
        app.buttons["Cancel"].firstMatch.tap()
    }

}

@available(iOS 16.4, *)
extension GroupDefaultSearchUITests {
    @MainActor func testPlatformGridLongPressReordersAndPersists() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-platform_management_layout", "grid", "-icloud_sync_enabled", "NO"]
        func openManagement() {
            app.launch(); app.open(URL(string: "soulo://")!)
            XCTAssertTrue(app.buttons["home.menu"].waitForExistence(timeout: 10)); app.buttons["home.menu"].tap()
            app.buttons["Settings"].firstMatch.tap()
            let platforms = app.buttons["Platforms"].firstMatch
            XCTAssertTrue(platforms.waitForExistence(timeout: 5)); platforms.tap()
            XCTAssertTrue(app.buttons["platform.layout"].waitForExistence(timeout: 5))
        }
        openManagement()
        let cards = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "platform.grid."))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let visible = cards.allElementsBoundByIndex.filter { $0.isHittable }.sorted {
            abs($0.frame.minY - $1.frame.minY) > 10 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX
        }
        XCTAssertGreaterThanOrEqual(visible.count, 3)
        let firstID = visible[0].identifier, targetID = visible[2].identifier
        func card(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        card(firstID).press(forDuration: 0.8, thenDragTo: card(targetID), withVelocity: .slow, thenHoldForDuration: 0.5)
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in card(firstID).frame.midX > card(targetID).frame.midX }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reordered], timeout: 3), .completed, app.debugDescription)
        XCTAssertFalse(app.textFields["platform.name"].exists, "Dragging must not open the editor")
        app.terminate(); openManagement()
        XCTAssertGreaterThan(card(firstID).frame.midX, card(targetID).frame.midX, "Grid order must persist after restart")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "platform-grid-drag-order"; shot.lifetime = .keepAlways; add(shot)
        card(firstID).press(forDuration: 0.8, thenDragTo: visible[1], withVelocity: .slow, thenHoldForDuration: 0.3)
        app.terminate()
    }
}
