import XCTest

@MainActor
final class ExtensionImportUITests: XCTestCase {
    private func openInstallPage(extensionSyncEnabled: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-wallpaper_source", "gradient",
            "-keep_screen_awake", "YES", "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES", "-is_incognito", "NO",
            "-restore_last_page_on_launch", "NO", "-home_toolbar_actions", "(settings)"]
        if extensionSyncEnabled { app.launchArguments += ["-icloud.data.extensions", "YES"] }
        app.launchEnvironment["SOULO_BROWSER_TRACE"] = "1"
        app.launch()
        let settings = app.buttons["home.toolbar.0"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap(); search.typeText("Scripts")
        let entry = app.buttons["settings.extensions"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5)); entry.tap()
        let add = app.segmentedControls.buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5)); add.tap()
        return app
    }

    func testExtensionTabsShowContentWithoutCompatibilityOrSyncRows() {
        let app = openInstallPage(extensionSyncEnabled: true)
        defer { app.terminate() }
        func checkTop(_ name: String) {
            let notice = NSPredicate(format: "label CONTAINS[c] %@", "compatibility")
            XCTAssertFalse(app.staticTexts.matching(notice).firstMatch.exists)
            XCTAssertFalse(app.buttons["settings.icloud-extension-progress"].exists)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertTrue(app.buttons["extensions.install-store-link"].waitForExistence(timeout: 5))
        checkTop("Add extensions")
        app.segmentedControls.buttons["Installed"].tap()
        XCTAssertTrue(app.buttons["userscripts.updates"].waitForExistence(timeout: 5))
        checkTop("Installed extensions")
    }

    private func checkPicker(_ app: XCUIApplication, label: String) {
        let entry = app.buttons[label].firstMatch
        for _ in 0..<8 where !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.waitForExistence(timeout: 5)); XCTAssertTrue(entry.isEnabled)
        for pass in 0..<3 {
            XCTAssertTrue(entry.isHittable); entry.tap()
            let picker = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].firstMatch
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
            let presented = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                picker.exists || cancel.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [presented], timeout: 20), .completed,
                "Picker did not open: \(label), pass \(pass)\n\(app.debugDescription)")
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "extension-import-picker-\(label)-\(pass)"; attachment.lifetime = .keepAlways; add(attachment)
            if cancel.isHittable {
                cancel.tap()
            } else {
                picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).press(forDuration: 0.05,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)))
            }
            XCTAssertTrue(picker.waitForNonExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(entry.isHittable)
        }
    }

    func testDiagnosticsBrandAndSharedUpdateSwitch() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "zh-Hans", "-appearance", "light", "-wallpaper_source", "gradient",
            "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES", "-restore_last_page_on_launch", "NO",
            "-home_toolbar_actions", "(settings)", "-web_extensions.automatic_updates", "NO"]
        app.launch()
        defer { app.terminate() }
        let settings = app.buttons["home.toolbar.0"]
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let entry = app.buttons["settings.extensions"]
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 6))
        for _ in 0..<4 where !entry.isHittable { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        XCTAssertTrue(entry.isHittable)
        entry.tap()
        let updates = app.buttons["userscripts.updates"]
        XCTAssertTrue(updates.waitForExistence(timeout: 6))
        let hint = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "自动向 Soulo 发送")).firstMatch
        for _ in 0..<10 where !hint.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(hint.isHittable)
        let diagnostics = XCTAttachment(screenshot: app.screenshot())
        diagnostics.name = "Soulo diagnostics"
        diagnostics.lifetime = .keepAlways
        add(diagnostics)
        updates.tap()
        let automatic = app.switches["extensions.automatic-updates"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 5))
        XCTAssertEqual(automatic.value as? String, "0")
    }

    func testStoreUpdateListUpdatesSilentlyAndOpensOriginalListing() throws {
        guard ProcessInfo.processInfo.environment["SOULO_EXTENSION_UPDATE_UI_QA"] == "1" else {
            throw XCTSkip("Requires the store fixtures in the simulator")
        }
        let app = openInstallPage()
        defer { app.terminate() }
        app.segmentedControls.buttons["Installed"].tap()
        let updateList = app.buttons["userscripts.updates"]
        XCTAssertTrue(updateList.waitForExistence(timeout: 5))
        updateList.tap()
        let autoUpdate = app.switches["extensions.automatic-updates"]
        XCTAssertTrue(autoUpdate.waitForExistence(timeout: 5))
        let initial = try XCTUnwrap(autoUpdate.value as? String)
        let toggled = initial == "1" ? "0" : "1"
        for name in ["Chrome", "Edge", "Firefox", "Soulo"] {
            XCTAssertTrue(app.staticTexts["Store Update QA " + name].waitForExistence(timeout: 5))
        }
        XCTAssertTrue(app.buttons["userscripts.update.check-all"].isEnabled)

        let edgeID = "81110000-0000-4000-8000-000000000002"
        let check = app.buttons["extensions.update.check." + edgeID]
        XCTAssertTrue(check.isHittable)
        check.tap()
        let status = app.staticTexts["extensions.update.status." + edgeID]
        XCTAssertTrue(status.waitForExistence(timeout: 90), app.debugDescription)
        XCTAssertTrue(status.label.hasPrefix("v0.0.1 → v"), status.label)
        XCTAssertFalse(app.navigationBars["Permissions"].exists)
        let toggleThumb = autoUpdate.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
        toggleThumb.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", toggled), object: autoUpdate)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 4), .completed, app.debugDescription)
        toggleThumb.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", initial), object: autoUpdate)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 4), .completed, app.debugDescription)
        app.buttons["extensions.update.manage." + edgeID].tap()
        let listing = app.buttons["extensions.management-store-page"]
        XCTAssertTrue(listing.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(listing.label.contains("microsoftedge.microsoft.com"), listing.label)
        listing.tap()
        XCTAssertTrue(listing.waitForNonExistence(timeout: 8))
        let address = app.buttons["browser.edit-address"]
        let reachedStore = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            address.exists && (address.value as? String)?.contains("microsoftedge.microsoft.com") == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reachedStore], timeout: 15), .completed, app.debugDescription)
    }

    func testInstalledExtensionRowManageAndUpdateControlsAreReachable() throws {
        guard #available(iOS 18.4, *),
              ProcessInfo.processInfo.environment["SOULO_EXTENSION_UPDATE_UI_QA"] == "1" else {
            throw XCTSkip("Requires the Chrome fixture and an enabled Edge fixture with an options page")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "zh-Hans", "-appearance", "dark", "-wallpaper_source", "gradient",
            "-icloud_sync_enabled", "NO", "-is_incognito", "NO", "-restore_last_page_on_launch", "NO",
            "-review.requestedOnce", "YES"]
        app.launch()
        defer { app.terminate() }
        let homeMenu = app.buttons["home.menu"].firstMatch
        XCTAssertTrue(homeMenu.waitForExistence(timeout: 10), app.debugDescription)
        homeMenu.tap()
        let launcher = app.buttons["脚本与扩展"].firstMatch
        XCTAssertTrue(launcher.waitForExistence(timeout: 10), app.debugDescription)
        launcher.tap()
        let edgeID = "81110000-0000-4000-8000-000000000002"
        let row = app.buttons["extensions.action-" + edgeID]
        let manage = app.buttons["extensions.manage-" + edgeID]
        let update = app.buttons["extensions.installed-check-update." + edgeID]
        let options = app.buttons["extensions.installed-options." + edgeID]
        let missingOptions = app.buttons["extensions.installed-options.81110000-0000-4000-8000-000000000001"]
        XCTAssertTrue(manage.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(manage.isHittable && update.isHittable && options.isHittable, app.debugDescription)
        XCTAssertFalse(missingOptions.exists)
        XCTAssertLessThan(manage.frame.maxX, update.frame.minX)
        XCTAssertLessThan(update.frame.maxX, options.frame.minX)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "installed-extension-row-controls"
        image.lifetime = .keepAlways
        add(image)
        row.tap()
        XCTAssertTrue(app.buttons["extensions.management-store-page"].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)

        row.press(forDuration: 0.8)
        let recommend = app.buttons["推荐扩展"].firstMatch
        let report = app.buttons["反馈扩展问题"].firstMatch
        XCTAssertTrue(recommend.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(report.exists)
        XCTAssertLessThan(recommend.frame.midY, report.frame.midY)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.13)).tap()
        XCTAssertTrue(recommend.waitForNonExistence(timeout: 5), app.debugDescription)

        XCTAssertTrue(options.isHittable, app.debugDescription)
        options.tap()
        let popupClose = app.buttons["extensions.popup.close"].firstMatch
        XCTAssertTrue(popupClose.waitForExistence(timeout: 8), app.debugDescription)
        let openInBrowser = app.buttons["extensions.popup.open-in-browser"].firstMatch
        XCTAssertTrue(openInBrowser.isHittable, app.debugDescription)
        XCTAssertLessThan(popupClose.frame.midX, openInBrowser.frame.midX)
        let optionsPage = app.webViews["extensions.popup.options"].firstMatch
        XCTAssertTrue(optionsPage.staticTexts["Extension options QA"].waitForExistence(timeout: 12), app.debugDescription)
        let popupTitle = app.staticTexts["extensions.popup.title"].firstMatch
        XCTAssertEqual(popupTitle.label, "Store Update QA Edge", app.debugDescription)
        XCTAssertEqual(popupTitle.frame.midY, popupClose.frame.midY, accuracy: 4)
        XCTAssertEqual(popupTitle.frame.midX, optionsPage.frame.midX, accuracy: 2)
        XCTAssertEqual(popupClose.frame.midY, openInBrowser.frame.midY, accuracy: 1)
        XCTAssertEqual(optionsPage.frame.minY - popupClose.frame.maxY, 12, accuracy: 1)
        XCTAssertEqual(popupClose.frame.minX - optionsPage.frame.minX, 14, accuracy: 1)
        XCTAssertEqual(optionsPage.frame.maxX - openInBrowser.frame.maxX, 14, accuracy: 1)
        let storageCheck = optionsPage.buttons["Check extension storage"]
        storageCheck.tap()
        XCTAssertTrue(optionsPage.staticTexts["Extension storage works"].waitForExistence(timeout: 5), app.debugDescription)
        let optionsShot = XCTAttachment(screenshot: app.screenshot())
        optionsShot.name = "extension-options-edge-to-edge"
        optionsShot.lifetime = .keepAlways
        add(optionsShot)
        popupClose.tap()
        XCTAssertTrue(popupClose.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.isHittable, app.debugDescription)

        options.tap()
        XCTAssertTrue(openInBrowser.waitForExistence(timeout: 8))
        openInBrowser.tap()
        XCTAssertTrue(popupClose.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["browser.more"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.webViews.staticTexts["Extension options QA"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
    }

    func testStoreInstallsCurrentEdgeTampermonkeyWithoutExtraPermissionSheet() throws {
        guard #available(iOS 18.4, *), ProcessInfo.processInfo.environment["SOULO_LIVE_INSTALL_QA"] == "1" else {
            throw XCTSkip("Opt-in real Microsoft store download")
        }
        let app = openInstallPage(); defer { app.terminate() }
        let store = app.buttons["extensions.install-store-link"]
        XCTAssertTrue(store.waitForExistence(timeout: 5)); store.tap()
        let input = app.textFields["extensions.store-url"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap()
        input.typeText("https://microsoftedge.microsoft.com/addons/detail/tampermonkey/iikmkjmpaadaobahmlepeloendndfphd")
        let install = app.buttons["extensions.store-install"]
        XCTAssertTrue(install.isEnabled); install.tap()
        XCTAssertTrue(app.buttons["extensions.store-cancel"].isEnabled, "Cancel must remain available while preparing")
        let failure = app.alerts["Extension Could Not Be Installed"]
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            failure.exists || !install.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 150), .completed, app.debugDescription)
        XCTAssertFalse(failure.exists, app.debugDescription)
        XCTAssertFalse(app.navigationBars["Permissions"].exists)
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = "edge-tampermonkey-two-step-success"; image.lifetime = .keepAlways; add(image)
        let installed = app.segmentedControls.buttons["Installed"]
        XCTAssertTrue(installed.waitForExistence(timeout: 8)); installed.tap()
        let toggle = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND (label CONTAINS[c] %@ OR label CONTAINS %@)", "extensions.toggle-", "Tampermonkey", "篡改猴")).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), app.debugDescription)
        let action = app.buttons[toggle.identifier.replacingOccurrences(of: "extensions.toggle-", with: "extensions.action-")]
        XCTAssertTrue(action.exists)
        action.press(forDuration: 1)
        let manage = app.buttons["Manage"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 5)); manage.tap()
        let delete = app.buttons["extensions.management-delete"]
        for _ in 0..<8 where !delete.isHittable { app.swipeUp() }
        XCTAssertTrue(delete.waitForExistence(timeout: 5)); delete.tap()
        let confirm = app.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.tap()
        XCTAssertTrue(app.segmentedControls.buttons["Installed"].waitForExistence(timeout: 8))
        XCTAssertFalse(action.exists, "Deleting from management must remove the installed extension")
    }

    func testSouloCatalogOpensInstallerAndCancelsWithoutInstalling() throws {
        guard #available(iOS 18.4, *), SouloUITestApplication.bundleIdentifier.hasSuffix(".Acceptance"),
              let address = ProcessInfo.processInfo.environment["SOULO_CATALOG_TEST_URL"] else { throw XCTSkip("Local catalog acceptance server") }
        let app = openInstallPage(); defer { app.terminate() }
        let entry = app.buttons["extensions.soulo-catalog"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5)); XCTAssertTrue(entry.isHittable)
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: address)]
        app.open(try XCTUnwrap(route.url))
        let installLink = app.webViews.links.matching(NSPredicate(format: "label IN %@", ["在 Soulo 中安装", "Install in Soulo"])).firstMatch
        XCTAssertTrue(installLink.waitForExistence(timeout: 15), app.debugDescription)
        installLink.tap()
        let input = app.textFields["extensions.store-url"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue((input.value as? String ?? "").contains("kkeakohpadmbldjaiggikmnldlfkdfog"))
        XCTAssertTrue(app.buttons["extensions.store-install"].isEnabled)
        app.buttons["extensions.store-cancel"].tap()
        XCTAssertTrue(installLink.waitForExistence(timeout: 5), "Cancel must retain the source catalog document")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = "soulo-catalog-retained-after-cancel"; image.lifetime = .keepAlways; add(image)
    }

    func testNativeExtensionFileAndFolderPickerOpensRepeatedly() throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Native extensions require iOS 18.4") }
        let app = openInstallPage(); defer { app.terminate() }
        checkPicker(app, label: "Choose File or Folder…")
    }

    func testBrowserExtensionGridRunsInstalledActionFromConfiguredSlot() async throws {
        guard #available(iOS 18.4, *),
              ProcessInfo.processInfo.environment["SOULO_TOOLBAR_EXTENSION_GRID_QA"] == "1" else {
            throw XCTSkip("Needs the Toolbar Grid Fixture installed in the simulator")
        }
        continueAfterFailure = false
        let server = try DownloadPlaybackHTTPFixture(files: ["/page.html": Data("<h1>Toolbar browser page</h1>".utf8)])
        let url = try await server.start().appendingPathComponent("page.html")
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-restore_last_page_on_launch", "NO", "-icloud_sync_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO", "-is_incognito", "NO",
            "-privacy_https_upgrade_enabled", "NO", "-browser_toolbar_actions", "(home,back,tabs,extensionGrid)"]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        app.open(try XCTUnwrap(route.url))
        XCTAssertTrue(app.webViews.staticTexts["Toolbar browser page"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["browser.more"].exists)
        let launcher = app.buttons["browser.action.extensionGrid"]
        XCTAssertTrue(launcher.waitForExistence(timeout: 8))
        launcher.tap()
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "browser.extensionGrid.item."))
        let tile = tiles.matching(NSPredicate(format: "label == %@", "Toolbar Grid Fixture")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10), app.debugDescription)
        let manage = app.buttons["browser.extensionGrid.manage"]
        XCTAssertTrue(manage.waitForExistence(timeout: 4), app.debugDescription)
        let firstRowTop = try XCTUnwrap(tiles.allElementsBoundByIndex.map(\.frame.minY).min())
        XCTAssertLessThan(firstRowTop - manage.frame.maxY, 60, "The extension grid should start just below the header.")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Browser toolbar extension grid"; screenshot.lifetime = .keepAlways; add(screenshot)
        tile.tap()
        XCTAssertTrue(app.webViews.staticTexts["Toolbar extension popup opened"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testFloccusSetupScrollsToTheLastActionWithTouch() throws {
        guard #available(iOS 18.4, *),
              let filename = ProcessInfo.processInfo.environment["SOULO_FLOCCUS_CRX"] else {
            throw XCTSkip("Requires the official Floccus CRX in the simulator's Downloads")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en)", "-appearance", "light",
                               "-icloud_sync_enabled", "NO", "-is_incognito", "NO", "-restore_last_page_on_launch", "NO",
                               "-review.requestedOnce", "YES", "-files.gridView", "NO", "-home_toolbar_actions", "(extensions)"]
        app.launch()
        defer { app.terminate() }

        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let search = app.textFields["library.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap(); search.typeText(filename)
        let file = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filename + ",")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10)); file.tap()
        let install = app.buttons["extensions.review-install"]
        XCTAssertTrue(install.waitForExistence(timeout: 10)); install.tap()
        XCTAssertTrue(install.waitForNonExistence(timeout: 30))
        app.terminate(); app.launch()

        let extensions = app.buttons["home.toolbar.0"]
        XCTAssertTrue(extensions.waitForExistence(timeout: 10)); extensions.tap()
        let record = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "floccus")).firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 12)); record.press(forDuration: 1)
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap()
        let options = app.webViews.containing(.link, identifier: "FLOCCUS V5.14.0").firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 12), app.debugDescription)
        let addProfile = app.links.matching(NSPredicate(format: "label IN %@",
            ["ADD PROFILE", "添加配置", "新增設定檔"])).firstMatch
        XCTAssertTrue(addProfile.isHittable, app.debugDescription)
        addProfile.tap()
        let next = options.buttons.matching(NSPredicate(format: "label IN %@", ["CONTINUE", "Continue", "继续", "繼續"])).firstMatch
        for _ in 0..<7 where !next.isHittable || !options.frame.contains(next.frame) {
            options.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.73))
                .press(forDuration: 0.04, thenDragTo: options.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.28)),
                       withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(next.isHittable, app.debugDescription)
        XCTAssertTrue(options.frame.contains(next.frame))
        next.tap()
        XCTAssertTrue(options.textFields.firstMatch.waitForExistence(timeout: 7), app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Floccus setup after swiping to Continue"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testSimpleGestureSettingsOpenFromInstalledExtensionMenu() throws {
        guard #available(iOS 18.4, *),
              let filename = ProcessInfo.processInfo.environment["SOULO_SIMPLE_GESTURE_CRX"] else {
            throw XCTSkip("Requires the Simple Gesture CRX in the simulator's Downloads")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-wallpaper_source", "gradient",
            "-icloud_sync_enabled", "NO", "-is_incognito", "NO", "-restore_last_page_on_launch", "NO",
            "-review.requestedOnce", "YES", "-files.gridView", "NO", "-home_toolbar_actions", "(extensions)"]
        app.launch()
        defer { app.terminate() }

        try importSimpleGesture(filename, app: app)

        app.terminate()
        app.launch()
        let extensions = app.buttons["home.toolbar.0"]
        XCTAssertTrue(extensions.waitForExistence(timeout: 10), app.debugDescription)
        extensions.tap()
        let row = app.staticTexts["Simple Gesture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        let toggle = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "extensions.toggle-", "Simple Gesture")).firstMatch
        XCTAssertTrue(toggle.exists, app.debugDescription)
        let installedExtension = app.switches[toggle.identifier]

        row.press(forDuration: 1)
        let recommendation = app.buttons["Recommend extension"]
        XCTAssertTrue(recommendation.waitForExistence(timeout: 5), app.debugDescription)
        recommendation.tap()
        let source = app.textFields["market.submit.source-link"]
        XCTAssertTrue(source.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.textFields["market.submit.name"].value as? String, "Simple Gesture")
        app.buttons["market.publish.close"].tap()

        row.press(forDuration: 1)
        let feedback = app.buttons["Report extension issue"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 5), app.debugDescription)
        feedback.tap()
        let message = app.textViews["feedback.content"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Simple Gesture")).firstMatch.exists)
        app.navigationBars.buttons["Cancel"].firstMatch.tap()

        row.press(forDuration: 1)
        let options = app.buttons["Settings"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Manage"].exists)
        options.tap()
        XCTAssertTrue(app.segmentedControls.buttons["Installed"].waitForNonExistence(timeout: 8), app.debugDescription)
        let basics = app.webViews.staticTexts.matching(NSPredicate(format: "label IN %@", ["Basics", "Basic", "基本"])).firstMatch
        XCTAssertTrue(basics.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.webViews.staticTexts["version 8.0"].firstMatch.exists, app.debugDescription)

        app.terminate()
        app.launch()
        XCTAssertTrue(extensions.waitForExistence(timeout: 10), app.debugDescription)
        extensions.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        row.press(forDuration: 1)
        let manage = app.buttons["Manage"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 5)); manage.tap()
        let delete = app.buttons["extensions.management-delete"]
        for _ in 0..<8 where !delete.isHittable { app.swipeUp() }
        XCTAssertTrue(delete.isHittable, app.debugDescription); delete.tap()
        let confirm = app.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.tap()
        XCTAssertTrue(installedExtension.waitForNonExistence(timeout: 8), app.debugDescription)
    }

    func testSimpleGestureShortcutRespectsPrivateBrowsingPermission() async throws {
        guard #available(iOS 18.4, *),
              let filename = ProcessInfo.processInfo.environment["SOULO_SIMPLE_GESTURE_CRX"] else {
            throw XCTSkip("Requires the Simple Gesture CRX in the simulator's Downloads")
        }
        continueAfterFailure = false
        let server = try DownloadPlaybackHTTPFixture(files: ["/page.html": Data("<h1>Extension toolbar test</h1>".utf8)])
        let url = try await server.start().appendingPathComponent("page.html")
        defer { server.stop() }
        var route = try XCTUnwrap(URLComponents(string: "soulo://open"))
        route.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        let link = try XCTUnwrap(route.url)

        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        let arguments = ["-app_language", "en-US", "-appearance", "light", "-wallpaper_source", "gradient",
            "-icloud_sync_enabled", "NO", "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES",
            "-files.gridView", "NO", "-privacy_https_upgrade_enabled", "NO", "-browser_toolbar_hidden", "NO",
            "-keep_fullscreen_browsing", "NO", "-browser_toolbar_actions", "(home,back,tabs,more)"]
        defer { app.terminate() }

        func showToolbar(privateBrowsing: Bool) {
            app.terminate()
            app.launchArguments = arguments + ["-is_incognito", privateBrowsing ? "YES" : "NO"]
            app.launch()
            app.open(link)
            XCTAssertTrue(app.webViews.staticTexts["Extension toolbar test"].waitForExistence(timeout: 15), app.debugDescription)
            let more = app.buttons["browser.more"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
            more.tap()
        }

        app.launchArguments = arguments + ["-is_incognito", "NO"]
        app.launch()
        try importSimpleGesture(filename, app: app)

        let shortcut = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "browser.moreMenu.extensionAction.", "Simple Gesture")).firstMatch
        showToolbar(privateBrowsing: true)
        XCTAssertTrue(shortcut.waitForExistence(timeout: 12), app.debugDescription)
        shortcut.tap()
        let installedRow = app.staticTexts["Simple Gesture"].firstMatch
        XCTAssertTrue(installedRow.waitForExistence(timeout: 8), app.debugDescription)
        installedRow.press(forDuration: 1)
        let manage = app.buttons["Manage"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        manage.tap()
        let permission = app.switches["extensions.management-private-browsing"]
        XCTAssertTrue(permission.waitForExistence(timeout: 5))
        XCTAssertEqual(permission.value as? String, "1")
        permission.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(permission.value as? String, "0")

        showToolbar(privateBrowsing: true)
        XCTAssertFalse(shortcut.exists)
        showToolbar(privateBrowsing: false)
        XCTAssertTrue(shortcut.waitForExistence(timeout: 12), app.debugDescription)
    }

    private func importSimpleGesture(_ filename: String, app: XCUIApplication) throws {
        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let fileSearch = app.textFields["library.search"]
        XCTAssertTrue(fileSearch.waitForExistence(timeout: 8), app.debugDescription)
        fileSearch.tap()
        fileSearch.typeText(filename)
        let file = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filename + ",")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10), app.debugDescription)
        file.tap()
        let install = app.buttons["extensions.review-install"]
        XCTAssertTrue(install.waitForExistence(timeout: 10), app.debugDescription)
        install.tap()
        XCTAssertTrue(install.waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(app.alerts["Extension Could Not Be Installed"].exists, app.debugDescription)
    }

    func testFilesWidgetURLColdLaunchAndAppIconRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-icloud_sync_enabled", "NO", "-restore_last_page_on_launch", "NO"]
        app.launch()
        app.terminate()
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let files = app.descendants(matching: .any)["library.section.files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(files.isSelected)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["home.menu"].waitForExistence(timeout: 12), app.debugDescription)
    }

    func testOptInAddAndOpenFilesWidgetOnHomeScreen() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_WIDGET_GALLERY_QA"] == "1",
                          "Requires a disposable simulator with its default Home Screen layout")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func button(_ names: [String]) -> XCUIElement {
            springboard.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
        }
        app.launch()
        XCUIDevice.shared.press(.home)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.46, dy: 0.67)).press(forDuration: 1.2)
        let edit = button(["Edit", "编辑", "編輯"])
        XCTAssertTrue(edit.waitForExistence(timeout: 5), springboard.debugDescription)
        edit.tap()
        let addWidget = springboard.descendants(matching: .any).matching(NSPredicate(
            format: "label IN %@", ["Add Widget", "Add Widgets", "添加小组件", "加入小工具"])).firstMatch
        XCTAssertTrue(addWidget.waitForExistence(timeout: 5), springboard.debugDescription)
        addWidget.tap()
        let search = springboard.searchFields.matching(NSPredicate(format: "label IN %@",
            ["Search Widgets", "搜索小组件", "搜尋小工具"])).firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 7), springboard.debugDescription)
        search.tap()
        search.typeText("Soulo")
        let result = springboard.cells["Soulo"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 7), springboard.debugDescription)
        result.tap()
        let add = springboard.buttons.matching(NSPredicate(
            format: "label CONTAINS[c] %@ OR label CONTAINS %@ OR label CONTAINS %@",
            "Add Widget", "添加小组件", "加入小工具")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), springboard.debugDescription)
        let preview = XCTAttachment(screenshot: springboard.screenshot())
        preview.name = "Soulo wallpaper widget preview"; preview.lifetime = .keepAlways; self.add(preview)
        add.tap()
        let done = button(["Done", "完成"])
        if done.waitForExistence(timeout: 2) { done.tap() }
        app.terminate()
        let home = XCTAttachment(screenshot: springboard.screenshot())
        home.name = "Soulo files widget on Home Screen"; home.lifetime = .keepAlways; self.add(home)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.20)).tap()
        let files = app.descendants(matching: .any)["library.section.files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(files.isSelected)
    }

    func testFilesCRXOpensPermissionReviewBeforeInstalling() throws {
        guard #available(iOS 18.4, *),
              let filename = ProcessInfo.processInfo.environment["SOULO_CRX_FILE_QA"] else {
            throw XCTSkip("Opt-in user-supplied CRX in the app's Downloads folder")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-icloud_sync_enabled", "NO", "-files.gridView", "NO",
            "-is_incognito", "NO", "-restore_last_page_on_launch", "NO"]
        app.launch()
        defer { app.terminate() }
        app.open(URL(string: "soulo://files")!)
        let file = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filename + ",")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 12), app.debugDescription)
        file.tap()
        let install = app.buttons["extensions.review-install"]
        XCTAssertTrue(install.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Permissions"].exists)
        app.navigationBars["Permissions"].buttons["Cancel"].tap()
        XCTAssertTrue(install.waitForNonExistence(timeout: 5))
        XCTAssertTrue(file.isHittable)
        file.tap()
        XCTAssertTrue(install.waitForExistence(timeout: 10), app.debugDescription)
        install.tap()
        let failure = app.alerts["Extension Could Not Be Installed"]
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            failure.exists || !install.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 25), .completed, app.debugDescription)
        XCTAssertFalse(failure.exists, failure.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["files.extension-installed"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Extension install success"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(file.isHittable)
    }

    func testExtensionPopupControlsFromSettingsToolbarAndMore() async throws {
        guard #available(iOS 18.4, *), ProcessInfo.processInfo.environment["SOULO_POPUP_UI_QA"] == "1" else {
            throw XCTSkip("Requires the Soulo Popup QA extension installed in the simulator")
        }
        continueAfterFailure = false
        let server = try DownloadPlaybackHTTPFixture(files: ["/popup-test.html": Data("""
        <!doctype html><meta name="viewport" content="width=device-width">
        <h1>Extension lifecycle test page</h1>
        <button onclick="document.getElementById('state').textContent = 'Keep this page'">Set page state</button>
        <p id="state"></p>
        """.utf8)])
        let page = try await server.start().appendingPathComponent("popup-test.html")
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-icloud_sync_enabled", "NO",
            "-is_incognito", "NO", "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES",
            "-home_toolbar_actions", "(extensions)", "-browser_toolbar_hidden", "NO",
            "-privacy_https_upgrade_enabled", "NO", "-browser_toolbar_actions", "(home,back,extensionGrid,more)"]
        app.launch()
        defer { app.terminate() }

        let start = app.buttons["home.toolbar.0"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        let actionRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "extensions.action-", "Soulo Popup QA")).firstMatch
        XCTAssertTrue(actionRow.waitForExistence(timeout: 10))
        let id = String(actionRow.identifier.dropFirst("extensions.action-".count))

        let close = app.buttons["extensions.popup.close"]
        let expand = app.buttons["extensions.popup.open-in-browser"]
        func checkHeader() {
            XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(expand.exists)
            XCTAssertLessThan(close.frame.midX, expand.frame.midX)
            XCTAssertEqual(close.frame.midY, expand.frame.midY, accuracy: 1)
        }
        let options = app.buttons["extensions.installed-options." + id]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        checkHeader()
        XCTAssertTrue(app.webViews["extensions.popup.options"].staticTexts["Soulo fixture settings"].waitForExistence(timeout: 8))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        app.navigationBars.buttons["Done"].firstMatch.tap()

        app.open(page)
        let setState = app.webViews.buttons["Set page state"].firstMatch
        XCTAssertTrue(setState.waitForExistence(timeout: 15))
        setState.tap()
        let state = app.webViews.staticTexts["Keep this page"].firstMatch
        XCTAssertTrue(state.waitForExistence(timeout: 5))
        let toolbar = app.buttons["browser.action.extensionGrid"]
        for _ in 0..<2 {
            XCTAssertTrue(toolbar.isHittable, app.debugDescription)
            toolbar.tap()
            let launcher = app.buttons["browser.extensionGrid.item." + id]
            XCTAssertTrue(launcher.waitForExistence(timeout: 8), app.debugDescription)
            launcher.tap()
            checkHeader()
            XCTAssertTrue(app.webViews["extensions.popup.action"].staticTexts["Soulo fixture popup"].waitForExistence(timeout: 8))
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
            XCTAssertTrue(state.exists)
        }

        app.buttons["browser.more"].tap()
        let shortcut = app.buttons["browser.moreMenu.extensionAction." + id]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 8))
        shortcut.tap()
        checkHeader()
        XCTAssertTrue(app.webViews["extensions.popup.action"].staticTexts["Soulo fixture popup"].waitForExistence(timeout: 8))
        XCTAssertTrue(expand.isEnabled)
        expand.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.webViews.staticTexts["Soulo fixture popup"].firstMatch.waitForExistence(timeout: 12))
    }

    func testStoreExtensionsOpenFromHomeAfterRelaunch() async throws {
        guard #available(iOS 18.4, *),
              let runMode = ProcessInfo.processInfo.environment["SOULO_EXTENSION_HOME_QA"] else {
            throw XCTSkip("Requires the official Cat Catch and Header Editor Lite CRX files in Downloads")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-wallpaper_source", "gradient",
            "-icloud_sync_enabled", "NO", "-is_incognito", "NO", "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES",
            "-files.gridView", "NO", "-home_toolbar_actions", "(extensions)", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_actions", "(home,back,extensionGrid,more)"]
        app.launch()
        defer { app.terminate() }
        if runMode != "installed" {
            app.open(URL(string: "soulo://files")!)
            for filename in ["catcatch-compatibility-qa.crx", "header-editor-lite-qa.crx"] {
                let file = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filename + ",")).firstMatch
                XCTAssertTrue(file.waitForExistence(timeout: 10), app.debugDescription)
                file.tap()
                let install = app.buttons["extensions.review-install"]
                XCTAssertTrue(install.waitForExistence(timeout: 10), app.debugDescription)
                install.tap()
                XCTAssertTrue(install.waitForNonExistence(timeout: 30), app.debugDescription)
                XCTAssertFalse(app.alerts["Extension Could Not Be Installed"].exists, app.debugDescription)
            }
            app.terminate()
            app.launch()
        }
        let extensions = app.buttons["home.toolbar.0"]
        XCTAssertTrue(extensions.waitForExistence(timeout: 10), app.debugDescription)
        extensions.tap()
        let installed = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND (label CONTAINS[c] %@ OR label CONTAINS %@)",
            "extensions.action-", "Cat Catch", "猫抓")).firstMatch
        XCTAssertTrue(installed.waitForExistence(timeout: 10), app.debugDescription)
        app.navigationBars.buttons["Done"].firstMatch.tap()

        let server = try DownloadPlaybackHTTPFixture(files: ["/page": Data("<h1>Extension popup fixture</h1>".utf8)])
        let base = try await server.start()
        defer { server.stop() }
        app.open(base.appendingPathComponent("page"))
        XCTAssertTrue(app.webViews.staticTexts["Extension popup fixture"].firstMatch.waitForExistence(timeout: 15))
        let toolbar = app.buttons["browser.action.extensionGrid"]
        let close = app.buttons["extensions.popup.close"]
        func extensionButton(_ names: [String]) -> XCUIElement {
            XCTAssertTrue(toolbar.waitForExistence(timeout: 10), app.debugDescription)
            toolbar.tap()
            let namesPredicate = NSCompoundPredicate(orPredicateWithSubpredicates: names.map {
                NSPredicate(format: "label CONTAINS[c] %@", $0)
            })
            return app.buttons.matching(NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "identifier BEGINSWITH %@", "browser.extensionGrid.item."), namesPredicate
            ])).firstMatch
        }
        for _ in 0..<2 {
            let catCatch = extensionButton(["Cat Catch", "Cat-Catch", "猫抓"])
            XCTAssertTrue(catCatch.waitForExistence(timeout: 45), app.debugDescription)
            catCatch.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        }
        let headerEditor = extensionButton(["Header Editor Lite"])
        XCTAssertTrue(headerEditor.waitForExistence(timeout: 45), app.debugDescription)
        headerEditor.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
        let manage = app.webViews.menuItems.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "setting")).firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 8), app.debugDescription)
        manage.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(extensions.waitForNonExistence(timeout: 10), app.debugDescription)
        let rules = app.webViews.staticTexts.matching(NSPredicate(format: "label IN[cd] %@", ["Rules list", "规则列表"])).firstMatch
        XCTAssertTrue(rules.waitForExistence(timeout: 15), app.debugDescription)
    }

    func testOriginalGoFullPageExportsTallCaptureFromBrowserToolbar() async throws {
        guard #available(iOS 18.4, *), let filename = ProcessInfo.processInfo.environment["SOULO_GOFULLPAGE_CRX"] else {
            throw XCTSkip("Requires the official GoFullPage CRX in the test app's files")
        }
        continueAfterFailure = false
        let page = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>GoFullPage capture fixture</title><h1>GoFullPage capture fixture</h1>
        <div style="height:2600px;background:linear-gradient(#182a58,#e8c485)"></div><p>End of the capture fixture</p>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/capture-fixture.html": Data(page.utf8)])
        let base = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }

        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-wallpaper_source", "gradient",
            "-icloud_sync_enabled", "NO", "-is_incognito", "NO", "-restore_last_page_on_launch", "NO",
            "-review.requestedOnce", "YES", "-files.gridView", "NO", "-browser_toolbar_hidden", "NO",
            "-privacy_https_upgrade_enabled", "NO", "-browser_toolbar_actions", "(home,back,extensionGrid,more)"]
        app.launch()
        defer { app.terminate() }

        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let package = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filename + ",")).firstMatch
        XCTAssertTrue(package.waitForExistence(timeout: 10), app.debugDescription)
        package.tap()
        let install = app.buttons["extensions.review-install"]
        XCTAssertTrue(install.waitForExistence(timeout: 10), app.debugDescription)
        let downloads = app.switches["downloads"].firstMatch
        XCTAssertTrue(downloads.waitForExistence(timeout: 5), app.debugDescription)
        if downloads.value as? String != "1" {
            downloads.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let approved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: downloads)
        XCTAssertEqual(XCTWaiter.wait(for: [approved], timeout: 5), .completed, app.debugDescription)
        install.tap()
        XCTAssertTrue(install.waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(app.alerts["Extension Could Not Be Installed"].exists)

        app.open(base.appendingPathComponent("capture-fixture.html"))
        XCTAssertTrue(app.webViews.staticTexts["GoFullPage capture fixture"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        let extensions = app.buttons["browser.action.extensionGrid"].firstMatch
        XCTAssertTrue(extensions.waitForExistence(timeout: 5), app.debugDescription)
        extensions.tap()
        let action = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@",
            "browser.extensionGrid.item.", "GoFullPage")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 10), app.debugDescription)
        action.tap()
        let image = app.webViews.images["Captured screenshot"].firstMatch
        let png = app.webViews.links.matching(NSPredicate(format: "label CONTAINS[c] %@", "Download image")).firstMatch
        let pdf = app.webViews.links["Download PDF"].firstMatch
        let missing = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Unable to load image")).firstMatch
        let result = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in image.exists || missing.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [result], timeout: 30), .completed, app.debugDescription)
        XCTAssertFalse(missing.exists, app.debugDescription)
        XCTAssertTrue(image.exists, app.debugDescription)
        XCTAssertGreaterThan(image.frame.height, 2 * image.frame.width)

        let pngOnly = ProcessInfo.processInfo.environment["SOULO_GOFULLPAGE_PNG_ONLY"] == "1"
        let toolbarTitle = app.webViews.staticTexts["GoFullPage"].firstMatch
        XCTAssertTrue(toolbarTitle.exists)
        for link in pngOnly ? [png] : [png, pdf] {
            XCTAssertTrue(link.exists, app.debugDescription)
            if link.frame.midY > toolbarTitle.frame.maxY {
                // GoFullPage 8.12 exposes the help text below both download
                // icons as the link bounds. Tap the button in the toolbar.
                // https://chromewebstore.google.com/detail/fdpohaocaechififmbbbbbknoalclacl
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: link.frame.maxX - 2, dy: toolbarTitle.frame.midY)).tap()
            } else {
                XCTAssertTrue(link.isHittable, app.debugDescription)
                link.tap()
            }
            let permission = app.alerts.firstMatch
            if permission.waitForExistence(timeout: 2) {
                let confirm = permission.buttons["Confirm"]
                XCTAssertTrue(confirm.exists, permission.debugDescription)
                confirm.tap()
            }
            if link == png && !pngOnly {
                // The download banner covers both export controls briefly.
                let banner = app.descendants(matching: .any)["downloads.completion-toast"].firstMatch
                if banner.waitForExistence(timeout: 3) {
                    XCTAssertTrue(banner.waitForNonExistence(timeout: 10), app.debugDescription)
                }
            }
            if link == pdf {
                let created = app.webViews.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "Created PDF")).firstMatch
                _ = created.waitForExistence(timeout: 30)
            }
        }
        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let name = "screencapture-127-0-0-1-\(try XCTUnwrap(base.port))-capture-fixture-html"
        for suffix in pngOnly ? [".png,"] : [".png,", ".pdf,"] {
            let file = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", name, suffix)).firstMatch
            XCTAssertTrue(file.waitForExistence(timeout: 20), app.debugDescription)
        }
    }

    func testOriginalQuickSnipSelectsAnAreaWithATouchDrag() async throws {
        guard #available(iOS 18.4, *), let filename = ProcessInfo.processInfo.environment["SOULO_QUICK_SNIP_CRX"] else {
            throw XCTSkip("Requires the official Quick Snip package in the test app's files")
        }
        continueAfterFailure = false
        let title = "Quick Snip touch \(UUID().uuidString.prefix(8))"
        let page = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title><h1>\(title)</h1>
        <p id="touch">Waiting for touch</p><div style="height:100svh;background:#335577"></div>
        <script>
        for (const type of ['pointerup', 'pointercancel']) {
            addEventListener(type, event => {
                if (event.pointerType !== 'touch') return;
                const area = document.querySelector('.qs-region-box');
                document.getElementById('touch').textContent = area ? type + ' ' + area.style.width + ' ' + area.style.height : type;
            }, true);
        }
        </script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/capture-touch.html": Data(page.utf8)])
        let base = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }

        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-wallpaper_source", "gradient",
            "-icloud_sync_enabled", "NO", "-is_incognito", "NO", "-restore_last_page_on_launch", "NO",
            "-review.requestedOnce", "YES", "-files.gridView", "NO", "-browser_toolbar_hidden", "NO",
            "-privacy_https_upgrade_enabled", "NO", "-browser_more_menu_actions", "(home,extensions,platforms)"]
        app.launch()
        defer { app.terminate() }

        let files = try XCTUnwrap(URL(string: "soulo://files"))
        app.open(files)
        let package = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filename + ",")).firstMatch
        XCTAssertTrue(package.waitForExistence(timeout: 10), app.debugDescription)
        package.tap()
        let install = app.buttons["extensions.review-install"]
        XCTAssertTrue(install.waitForExistence(timeout: 10), app.debugDescription)
        let downloads = app.switches["downloads"].firstMatch
        if downloads.exists, downloads.value as? String != "1" {
            downloads.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        install.tap()
        XCTAssertTrue(install.waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(app.alerts["Extension Could Not Be Installed"].exists, app.debugDescription)
        let manager = app.navigationBars["Scripts & Extensions"]
        if manager.exists {
            manager.buttons["Done"].tap()
            XCTAssertTrue(manager.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        app.open(base.appendingPathComponent("capture-touch.html"))
        let browser = app.webViews.containing(.staticText, identifier: title).firstMatch
        XCTAssertTrue(browser.waitForExistence(timeout: 15), app.debugDescription)
        let more = app.buttons["browser.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        let action = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@",
            "browser.moreMenu.extensionAction.", "Take a Screenshot")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 10), app.debugDescription)
        action.tap()
        let selection = app.webViews.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS %@",
            "Selected area", "选定区域")).firstMatch
        XCTAssertTrue(selection.waitForExistence(timeout: 10), app.debugDescription)
        selection.tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 8), app.debugDescription)
        let guide = browser.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Drag to select an area")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 8), app.debugDescription)
        let start = browser.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.24))
        let end = browser.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.46))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)

        let lastTouch = browser.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "pointerup ")).firstMatch
        XCTAssertTrue(lastTouch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(guide.waitForNonExistence(timeout: 8), app.debugDescription)
        app.open(files)
        let png = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", title, ".png,")).firstMatch
        XCTAssertTrue(png.waitForExistence(timeout: 15), app.debugDescription)
    }

    func testOriginalFetchVListsPlayingHLSFromTheToolbar() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard #available(iOS 18.4, *),
              let filename = environment["SOULO_FETCHV_CRX"],
              let media = environment["SOULO_FETCHV_HLS_FIXTURE"] else {
            throw XCTSkip("Requires the official FetchV package and the local HLS test assets")
        }
        continueAfterFailure = false
        let directory = URL(fileURLWithPath: media, isDirectory: true)
        let title = "Soulo HLS toolbar fixture"
        let markup = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title><h1>\(title)</h1>
        <video muted autoplay controls playsinline style="width:100%" src="/sample.m3u8"></video>
        <p id="status">Loading the test stream</p>
        <script>document.querySelector('video').addEventListener('playing',()=>document.getElementById('status').textContent='Test stream playing');</script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/stream.html": Data(markup.utf8),
            "/sample.m3u8": Data(contentsOf: directory.appendingPathComponent("sample.m3u8")),
            "/sample-segment-0.ts": Data(contentsOf: directory.appendingPathComponent("sample-segment-0.ts"))
        ], responseHeaders: [
            "/stream.html": ["Content-Type": "text/html"],
            "/sample.m3u8": ["Content-Type": "application/vnd.apple.mpegurl"],
            "/sample-segment-0.ts": ["Content-Type": "video/mp2t"]
        ])
        let base = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }

        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-wallpaper_source", "gradient",
            "-icloud_sync_enabled", "NO", "-is_incognito", "NO", "-restore_last_page_on_launch", "NO",
            "-review.requestedOnce", "YES", "-files.gridView", "NO", "-browser_toolbar_hidden", "NO",
            "-video.takeOverWebPlayers", "NO", "-privacy_https_upgrade_enabled", "NO"]
        app.launch()
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let package = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filename + ",")).firstMatch
        XCTAssertTrue(package.waitForExistence(timeout: 10), app.debugDescription)
        package.tap()
        let install = app.buttons["extensions.review-install"]
        XCTAssertTrue(install.waitForExistence(timeout: 10), app.debugDescription)
        install.tap()
        XCTAssertTrue(install.waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(app.alerts["Extension Could Not Be Installed"].exists, app.debugDescription)

        app.open(base.appendingPathComponent("stream.html"))
        let playing = app.webViews.staticTexts["Test stream playing"].firstMatch
        XCTAssertTrue(playing.waitForExistence(timeout: 15), app.debugDescription)
        let more = app.buttons["browser.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        let action = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@",
            "browser.moreMenu.extensionAction.", "FetchV")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 10), app.debugDescription)
        action.tap()
        let mediaName = app.webViews.staticTexts["sample.m3u8"].firstMatch
        XCTAssertTrue(mediaName.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(server.receivedRequests.contains { $0.path == "/sample-segment-0.ts" })
    }

    func testOriginalWappalyzerDetectsWordPressAndExportsCSV() async throws {
        guard #available(iOS 18.4, *), let filename = ProcessInfo.processInfo.environment["SOULO_WAPPALYZER_CRX"] else {
            throw XCTSkip("Requires the official Wappalyzer CRX in the test app's files")
        }
        continueAfterFailure = false
        let page = """
        <!doctype html><meta name="generator" content="WordPress 6.8.1">
        <title>Soulo technology fixture</title><h1>Soulo technology fixture</h1>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/technology-fixture.html": Data(page.utf8)],
            responseHeaders: ["/technology-fixture.html": ["Content-Type": "text/html"]])
        let base = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }

        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-appearance", "light", "-icloud_sync_enabled", "NO",
            "-is_incognito", "NO", "-restore_last_page_on_launch", "NO", "-review.requestedOnce", "YES",
            "-files.gridView", "NO", "-browser_toolbar_hidden", "NO", "-privacy_https_upgrade_enabled", "NO"]
        app.launch()
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let package = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filename + ",")).firstMatch
        XCTAssertTrue(package.waitForExistence(timeout: 10), app.debugDescription)
        package.tap()
        let install = app.buttons["extensions.review-install"]
        XCTAssertTrue(install.waitForExistence(timeout: 10), app.debugDescription)
        let downloads = app.switches["downloads"].firstMatch
        XCTAssertTrue(downloads.waitForExistence(timeout: 5), app.debugDescription)
        if downloads.value as? String != "1" {
            downloads.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let approved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: downloads)
        XCTAssertEqual(XCTWaiter.wait(for: [approved], timeout: 5), .completed, app.debugDescription)
        install.tap()
        XCTAssertTrue(install.waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(app.alerts["Extension Could Not Be Installed"].exists, app.debugDescription)

        app.open(base.appendingPathComponent("technology-fixture.html"))
        let heading = app.webViews.staticTexts["Soulo technology fixture"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["browser.more"].firstMatch.tap()
        let action = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@",
            "browser.moreMenu.extensionAction.", "Wappalyzer")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 8), app.debugDescription)
        action.tap()
        let framework = app.webViews.links.matching(NSPredicate(format: "label BEGINSWITH %@", "WordPress 6.8.1")).firstMatch
        XCTAssertTrue(framework.waitForExistence(timeout: 18), app.debugDescription)
        let export = app.webViews.staticTexts.matching(NSPredicate(format: "label IN %@", ["Export", "导出"])).firstMatch
        XCTAssertTrue(export.isHittable, app.debugDescription)
        export.tap()
        XCTAssertTrue(app.buttons["downloads.completion-toast"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@",
            "files.item.", ".csv,")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testOptInSetSimulatorNotificationPermissionForSoulo() throws {
        guard let requested = ProcessInfo.processInfo.environment["SOULO_UI_TEST_NOTIFICATION_PERMISSION"],
              ["0", "1"].contains(requested) else { throw XCTSkip("Requires the isolated notification test device") }
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let permission = settings.switches.matching(NSPredicate(format: "label IN %@", ["Allow Notifications", "允许通知"])).firstMatch
        if !permission.exists {
            let cancel = settings.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
            if cancel.isHittable { cancel.tap() }
            let apps = settings.staticTexts.matching(NSPredicate(format: "label IN %@", ["Apps", "App"])).firstMatch
            for _ in 0..<8 where !apps.isHittable { settings.swipeUp() }
            XCTAssertTrue(apps.isHittable, settings.debugDescription)
            apps.tap()
            let soulo = settings.staticTexts["Soulo"].firstMatch
            for _ in 0..<12 where !soulo.isHittable { settings.swipeUp() }
            XCTAssertTrue(soulo.isHittable, settings.debugDescription)
            soulo.tap()
            let notifications = settings.staticTexts.matching(NSPredicate(format: "label IN %@", ["Notifications", "通知"])).firstMatch
            XCTAssertTrue(notifications.waitForExistence(timeout: 5), settings.debugDescription)
            notifications.tap()
        }
        XCTAssertTrue(permission.waitForExistence(timeout: 8), settings.debugDescription)
        if permission.value as? String != requested { permission.tap() }
        XCTAssertEqual(permission.value as? String, requested)
    }

    func testScriptEditorKeepsUpdateVisibleAndInstallsWithoutConfirmation() throws {
        guard ProcessInfo.processInfo.environment["SOULO_SCRIPT_EDITOR_QA"] == "1" else {
            throw XCTSkip("Requires a simulator with the local script update fixture installed")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en-US)", "-appearance", "light",
                               "-icloud_sync_enabled", "NO", "-is_incognito", "NO",
                               "-restore_last_page_on_launch", "NO", "-home_toolbar_actions", "(settings)"]
        app.launchArguments += ["-web_extensions.automatic_updates", "NO"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["home.toolbar.0"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15), app.debugDescription)
        settings.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Scripts")
        let entry = app.buttons["settings.extensions"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5), app.debugDescription)
        entry.tap()

        let row = app.buttons["Update Editor QA"].firstMatch
        for _ in 0..<7 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable, app.debugDescription)
        let scriptID = try XCTUnwrap(row.identifier.split(separator: ".").last.map(String.init))
        let toggle = app.switches["userscripts.installed-toggle." + scriptID]
        let manage = app.buttons["userscripts.manage-" + scriptID]
        let inlineUpdate = app.buttons["userscripts.installed-check-update." + scriptID]
        XCTAssertTrue(toggle.isHittable && manage.isHittable && inlineUpdate.isHittable, app.debugDescription)
        let initialToggle = toggle.value as? String
        toggle.tap()
        XCTAssertNotEqual(toggle.value as? String, initialToggle)
        XCTAssertTrue(row.isHittable)
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, initialToggle)
        inlineUpdate.tap()
        let install = app.buttons["userscripts.update.install"]
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "→ v2.0")).firstMatch.waitForExistence(timeout: 12))
        XCTAssertFalse(install.exists)
        XCTAssertTrue(row.isHittable)
        row.tap()

        let check = app.buttons["userscripts.editor.check-update"]
        XCTAssertTrue(check.waitForExistence(timeout: 5), app.debugDescription)
        let initial = check.frame.minY
        app.swipeUp()
        XCTAssertTrue(check.isHittable)
        XCTAssertEqual(check.frame.minY, initial, accuracy: 4)
        check.tap()
        XCTAssertFalse(install.exists)
        let status = app.staticTexts["userscripts.editor.update-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(status.label, "Up to date")
        XCTAssertTrue(app.staticTexts["v2.0"].exists)
        XCTAssertTrue(check.isHittable)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Pinned script update controls after install"
        image.lifetime = .keepAlways
        add(image)
    }

    func testBrowserGroupsCommandsFromTwoPublishedUserScripts() async throws {
        guard ProcessInfo.processInfo.environment["SOULO_SCRIPT_GROUP_QA"] == "1" else {
            throw XCTSkip("Requires the two published scripts installed in the test simulator")
        }
        continueAfterFailure = false
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/page.html": Data("<!doctype html><h1>Script groups QA page</h1>".utf8)
        ])
        let url = try await server.start().appendingPathComponent("page.html")
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en-US)", "-appearance", "light",
                               "-restore_last_page_on_launch", "NO", "-icloud_sync_enabled", "NO",
                               "-browser_toolbar_hidden", "NO", "-is_incognito", "NO",
                               "-privacy_https_upgrade_enabled", "NO", "-browser_toolbar_actions", "(home,back,extensionGrid,more)"]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        app.open(try XCTUnwrap(route.url))
        XCTAssertTrue(app.webViews.staticTexts["Script groups QA page"].waitForExistence(timeout: 15))

        let launcher = app.buttons["browser.action.extensionGrid"]
        XCTAssertTrue(launcher.waitForExistence(timeout: 8), app.debugDescription)
        launcher.tap()
        let groups = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "browser.scriptGroup."))
        let fonts = groups.matching(NSPredicate(format: "label CONTAINS %@", "NiceFont")).firstMatch
        let limits = groups.matching(NSPredicate(format: "label CONTAINS %@", "网页复制/选择/右键限制解除")).firstMatch
        XCTAssertTrue(fonts.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(limits.waitForExistence(timeout: 10), app.debugDescription)
        let fontCommands = commands(for: fonts, in: app)
        let limitCommands = commands(for: limits, in: app)
        XCTAssertEqual(fontCommands.count, 0)
        XCTAssertEqual(limitCommands.count, 0)
        fonts.tap()
        XCTAssertTrue(fontCommands.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(limitCommands.count, 0)
        func increaseFont() {
            let size = fontCommands.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS %@",
                "Font Size Adjustment", "字体大小调整")).firstMatch
            let increase = fontCommands.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS %@",
                "Increase", "增大字体")).firstMatch
            XCTAssertTrue(increase.waitForExistence(timeout: 5), app.debugDescription)
            let previous = size.label
            increase.tap()
            let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                size.exists && size.label != previous
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 5), .completed, app.debugDescription)
        }
        func editFontStroke(_ value: String?) {
            let stroke = fontCommands.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS %@",
                "Font Stroke", "字体描边")).firstMatch
            XCTAssertTrue(stroke.waitForExistence(timeout: 5), app.debugDescription)
            let previous = stroke.label
            stroke.tap()
            let alert = app.alerts.firstMatch
            let input = alert.textFields.firstMatch
            XCTAssertTrue(input.waitForExistence(timeout: 5), app.debugDescription)
            if let value {
                let initialText = input.value as? String ?? ""
                input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: initialText.count) + value)
                alert.buttons["OK"].tap()
            } else {
                alert.buttons["Cancel"].tap()
            }
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5), app.debugDescription)
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                stroke.exists && stroke.isHittable && (value == nil ? stroke.label == previous : stroke.label != previous)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed, app.debugDescription)
        }
        increaseFont()
        increaseFont()
        editFontStroke("0.3")
        editFontStroke(nil)
        fonts.tap()
        limits.tap()
        XCTAssertTrue(limitCommands.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(fontCommands.count, 0)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Published scripts grouped in the shared browser panel"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        limitCommands.firstMatch.tap()
        XCTAssertTrue(limits.isHittable, app.debugDescription)
        XCTAssertTrue(limitCommands.firstMatch.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.13)).tap()
        XCTAssertTrue(limits.waitForNonExistence(timeout: 6), app.debugDescription)
        let more = app.buttons["browser.more"]
        XCTAssertTrue(more.isHittable, app.debugDescription)
        more.tap()
        let sharedPanel = app.buttons["browser.moreMenu.scriptCommands"]
        XCTAssertTrue(sharedPanel.waitForExistence(timeout: 8), app.debugDescription)
        let manage = app.buttons["browser.moreMenu.manageExtensions"]
        XCTAssertTrue(manage.exists, app.debugDescription)
        XCTAssertLessThan(sharedPanel.frame.minX, manage.frame.minX)
        let extensionShortcut = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
            "browser.moreMenu.extensionAction.")).firstMatch
        if extensionShortcut.exists {
            XCTAssertLessThan(sharedPanel.frame.minX, extensionShortcut.frame.minX)
            XCTAssertEqual(sharedPanel.frame.midY, extensionShortcut.frame.midY, accuracy: 2)
        }
        let shortcuts = XCTAttachment(screenshot: app.screenshot())
        shortcuts.name = "Scripts and extensions shortcuts in More"
        shortcuts.lifetime = .keepAlways
        add(shortcuts)
        sharedPanel.tap()
        XCTAssertTrue(fonts.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(limits.exists)
        XCTAssertTrue(app.buttons["browser.moreMenu.scriptsAndExtensions.back"].exists)
        fonts.tap()
        editFontStroke("0.6")
        increaseFont()
    }

    func testDownloadedUserScriptInstallsOnceWithoutReloadingItsDownloadURL() async throws {
        continueAfterFailure = false
        let suffix = UUID().uuidString.prefix(6)
        let path = "/panel-test-\(suffix).user.js"
        let filename = "panel-test-\(suffix)-user.js"
        let script = """
        // ==UserScript==
        // @name Panel Test \(suffix)
        // @namespace soulo.tests.\(suffix)
        // @match http://127.0.0.1/*
        // @version 1.0.0
        // @connect api.example.com/
        // ==/UserScript==
        document.documentElement.dataset.localInstall = 'ok';
        """
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/page.html": Data("<a target='_blank' href=\"\(path)\">Download test script</a>".utf8),
            path: Data(script.utf8)
        ], responseHeaders: [path: ["Content-Type": "application/javascript",
                                    "Content-Disposition": "attachment; filename=\"\(filename)\""]])
        let url = try await server.start().appendingPathComponent("page.html")
        server.releaseDownloads()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en-US)",
                               "-restore_last_page_on_launch", "NO", "-icloud_sync_enabled", "NO",
                               "-soulo_primary_browser_window_id", UUID().uuidString,
                               "-is_incognito", "NO", "-privacy_https_upgrade_enabled", "NO"]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents(string: "soulo://open")!
        route.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let link = app.webViews.links["Download test script"]
        XCTAssertTrue(link.waitForExistence(timeout: 18), "\(server.receivedRequests.map(\.path))\n\(app.debugDescription)")
        link.tap()
        let detected = app.staticTexts["UserScript Detected"].firstMatch
        XCTAssertTrue(detected.waitForExistence(timeout: 10), app.debugDescription)
        let install = app.buttons["browser.package.install"]
        if !install.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(install.isHittable, app.debugDescription)
        install.tap()
        XCTAssertTrue(detected.waitForNonExistence(timeout: 8),
                      "Requests: \(server.receivedRequests.map(\.path))\n\(app.debugDescription)")
        XCTAssertTrue(link.waitForExistence(timeout: 8), app.debugDescription)
        let repeated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in detected.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [repeated], timeout: 3), .timedOut)
        XCTAssertEqual(server.receivedRequests.filter { $0.path == path }.count, 1)

        app.open(try XCTUnwrap(URL(string: "soulo://downloads")))
        let row = app.buttons.matching(NSPredicate(format:
            "identifier BEGINSWITH %@ AND label CONTAINS %@", "downloads.open.", filename)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        row.press(forDuration: 0.75)
        let installDownload = app.buttons["downloads.install-userscript"].firstMatch
        XCTAssertTrue(installDownload.waitForExistence(timeout: 5), app.debugDescription)
        installDownload.tap()
        XCTAssertTrue(detected.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Cancel"].firstMatch.tap()

        app.open(try XCTUnwrap(URL(string: "soulo://files")))
        let search = app.textFields["library.search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        search.tap()
        search.typeText(filename)
        let file = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "files.item.\(filename)")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 8), app.debugDescription)
        file.press(forDuration: 0.75)
        let installFile = app.buttons["files.install-userscript"].firstMatch
        XCTAssertTrue(installFile.waitForExistence(timeout: 5), app.debugDescription)
        installFile.tap()
        XCTAssertTrue(detected.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(server.receivedRequests.filter { $0.path == path }.count, 1)
    }

    private func commands(for group: XCUIElement, in app: XCUIApplication) -> XCUIElementQuery {
        let id = group.identifier.replacingOccurrences(of: "browser.scriptGroup.", with: "")
        return app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "browser.scriptCommand." + id + "."))
    }

    func testUserScriptFilePickerOpensRepeatedly() {
        let app = openInstallPage(); defer { app.terminate() }
        checkPicker(app, label: "Choose Script…")
    }
}
