import XCTest

/// Exercise actual external URL delivery and the user-initiated Settings handoff.
/// Choosing Soulo as the system default is a separate signed-device acceptance check.
final class DefaultBrowserUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
    private var fixture: DownloadPlaybackHTTPFixture?

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO",
            "-icloud_sync_enabled", "NO",
            "-wallpaper_source", "gradient", "-wallpaper_gradient_id", "dawn"]
    }

    override func tearDownWithError() throws {
        fixture?.stop()
        app.terminate()
    }

    @MainActor
    func testDirectWebLinksRenderRequestedAddressOnLaunch() async throws {
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <h1 id="part">External browser link</h1>
        <p id="address"></p><script>document.getElementById('address').textContent =
        location.pathname + location.search + location.hash;</script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/entry.html": Data(html.utf8)])
        fixture = server
        let root = try await server.start()
        // XCUIApplication.open launches the target with the URL each time.
        // Live delivery to an already-running default browser is covered by
        // the signed-device acceptance checklist, not by this launch API.
        for query in ["?q=a%2Bb&percent=100%25#part", "?q=second&value=a+b#part"] {
            let url = try XCTUnwrap(URL(string: root.absoluteString + "/entry.html" + query))
            app.open(url)
            XCTAssertEqual(app.state, .runningForeground)
            XCTAssertTrue(app.webViews.staticTexts["External browser link"].firstMatch.waitForExistence(timeout: 40), app.debugDescription)
            XCTAssertTrue(app.webViews.staticTexts["/entry.html" + query].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        }
    }

    func testRealDocumentationRendersWithWorkingBrowserControls() throws {
        app.open(try XCTUnwrap(URL(string: "https://www.swift.org/documentation/")))
        let content = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Swift")).firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 45), app.debugDescription)
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        let panelAction = app.buttons["browser.moreMenu.pageTools"]
        XCTAssertTrue(panelAction.waitForExistence(timeout: 5), app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "restored-browser-real-documentation"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap()
        XCTAssertTrue(panelAction.waitForNonExistence(timeout: 5), app.debugDescription)
        let tabs = app.buttons["browser.tabs"]
        XCTAssertTrue(tabs.isHittable, app.debugDescription)
    }

    func testBaiduSearchInputKeepsKeyboardWithShakeActionEnabled() throws {
        app.launchArguments += ["-browser_shake_action", "fullscreen", "-is_incognito", "YES"]
        var url = URLComponents(string: "https://www.baidu.com/s")!
        url.queryItems = [URLQueryItem(name: "wd", value: "鸡蛋")]
        app.open(try XCTUnwrap(url.url))
        let field = app.webViews.descendants(matching: .any).matching(NSPredicate(
            format: "elementType IN %@", [XCUIElement.ElementType.textField.rawValue,
                XCUIElement.ElementType.searchField.rawValue, XCUIElement.ElementType.textView.rawValue]
        )).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 45), app.debugDescription)
        XCTAssertTrue(field.isHittable, app.debugDescription)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        field.typeText("test")
        XCTAssertTrue((field.value as? String)?.contains("test") == true, app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.exists, app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "baidu-input-keyboard-with-shake"; shot.lifetime = .keepAlways; add(shot)
    }

    func testBaiduResultReturnsToSearchWithOneToolbarBack() throws {
        app.launchArguments += ["-is_incognito", "YES"]
        var url = URLComponents(string: "https://www.baidu.com/s")!
        url.queryItems = [URLQueryItem(name: "wd", value: "鸡蛋")]
        app.open(try XCTUnwrap(url.url))
        let result = app.webViews.links.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "鸡蛋", "百科")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 40), app.debugDescription)
        result.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let address = app.buttons["Edit Address or Search"].firstMatch
        for _ in 0..<30 {
            let confirm = app.buttons["browser.domain-confirmation.confirm"]
            if confirm.exists { confirm.tap() }
            if (address.value as? String)?.contains("baike.baidu.com") == true { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue((address.value as? String)?.contains("baike.baidu.com") == true, app.debugDescription)
        app.buttons["Back"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(result.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.staticTexts["browser.error.message"].exists, app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "baidu-result-one-back-search-restored"; shot.lifetime = .keepAlways; add(shot)
    }

    func testRecentGroupsUseRealWebpagesAndReopenAtTheTop() throws {
        app.launchArguments += ["-tab_overview_grouped", "YES", "-show_top_tab_bar", "NO"]
        app.open(try XCTUnwrap(URL(string: "https://www.swift.org/")))
        XCTAssertTrue(app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Swift")).firstMatch.waitForExistence(timeout: 45), app.debugDescription)
        app.buttons["browser.tabs"].tap()
        app.buttons["tabs.options"].tap()
        let closeOthers = app.buttons["Close Other Tabs"].firstMatch
        if closeOthers.exists { closeOthers.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap() }
        app.buttons["tabs.options"].tap()
        app.buttons["tabs.new-tab"].tap()
        app.open(try XCTUnwrap(URL(string: "https://www.swift.org/documentation/")))
        XCTAssertTrue(app.webViews.staticTexts["Swift Documentation"].firstMatch.waitForExistence(timeout: 45), app.debugDescription)
        app.buttons["browser.tabs"].tap()
        let docs = app.descendants(matching: .any).matching(identifier: "tabs.group.host:docs.swift.org").firstMatch
        let site = app.descendants(matching: .any).matching(identifier: "tabs.group.host:swift.org").firstMatch
        XCTAssertTrue(docs.waitForExistence(timeout: 10) && site.exists, app.debugDescription)
        XCTAssertLessThan(docs.frame.minY, site.frame.minY)
        XCTAssertLessThan(docs.frame.minY, app.frame.height * 0.25)
        let siteRow = app.descendants(matching: .any).matching(identifier: "tabs.group-row.host:swift.org").firstMatch
        let oldSite = siteRow.buttons.firstMatch
        XCTAssertTrue(oldSite.isHittable, app.debugDescription)
        oldSite.tap()
        XCTAssertTrue(app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Swift")).firstMatch.waitForExistence(timeout: 30))
        app.buttons["browser.tabs"].tap()
        XCTAssertTrue(site.waitForExistence(timeout: 10))
        XCTAssertLessThan(site.frame.minY, docs.frame.minY, "Returning to an older real page makes its group most recent")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "recent-groups-real-swift-webpages"; shot.lifetime = .keepAlways; add(shot)
    }

    func testDefaultBrowserEntryOpensSystemSettings() throws {
        app.launch()
        let menu = app.buttons["home.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10), app.debugDescription)
        menu.tap()
        let settingsButton = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10), app.debugDescription)
        settingsButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), app.debugDescription)

        let browsing = app.buttons["settings.browsingDisplay"]
        XCTAssertTrue(browsing.waitForExistence(timeout: 10), app.debugDescription)
        browsing.tap()
        let entry = app.buttons["settings.defaultBrowser"]
        for _ in 0..<6 {
            if entry.exists && entry.isHittable { break }
            app.collectionViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(entry.exists && entry.isHittable, app.debugDescription)
        XCTAssertEqual(entry.label, "Default Browser")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "default-browser-settings-entry"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        entry.tap()

        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertTrue(settings.navigationBars.firstMatch.waitForExistence(timeout: 30), settings.debugDescription)
        app.activate()
    }

    @MainActor
    func testOpenInDefaultBrowserLeavesSouloAndPreservesItsTab() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/external-browser": Data("<meta name='viewport' content='width=device-width,initial-scale=1'><h1>External browser fixture</h1>".utf8)
        ])
        fixture = server
        let root = try await server.start()
        app.open(root.appendingPathComponent("external-browser"))
        XCTAssertTrue(app.webViews.staticTexts["External browser fixture"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        let tabCount = app.buttons["browser.tabs"].label
        app.buttons["More"].firstMatch.tap()
        app.buttons["browser.moreMenu.openPage"].tap()
        app.buttons["Open in Default Browser"].tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15), "The QA simulator uses Safari as its system browser")
        XCTAssertTrue(safari.webViews.staticTexts["External browser fixture"].firstMatch.waitForExistence(timeout: 20), safari.debugDescription)
        app.activate()
        XCTAssertTrue(app.webViews.staticTexts["External browser fixture"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["browser.tabs"].label, tabCount, "External opening must not create an extra Soulo tab")
    }

    @MainActor
    func testSharingAWebPageFromSafariOpensSouloWithoutAnotherChoice() async throws {
        try await verifySafariShare(terminateSoulo: false)
    }

    @MainActor
    func testSharingAWebPageFromSafariLaunchesTerminatedSoulo() async throws {
        try await verifySafariShare(terminateSoulo: true)
    }

    @MainActor
    private func verifySafariShare(terminateSoulo: Bool) async throws {
        // Keep asynchronous assertion failures from throwing across XCTest's
        // actor boundary. Guards below stop the flow after any missing element.
        continueAfterFailure = true
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Soulo Share Fixture</title><h1 id="part">Shared page reached Soulo</h1>
        <p id="address"></p><script>document.getElementById('address').textContent =
        location.pathname + location.search + location.hash;</script>
        """
        let server = try DownloadPlaybackHTTPFixture(files: ["/shared.html": Data(html.utf8)])
        fixture = server
        let root = try await server.start()
        let query = "?q=a%2Bb&percent=100%25#part"
        let url = try XCTUnwrap(URL(string: root.absoluteString + "/shared.html" + query))
        app.launch()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.terminate()
        defer { safari.terminate() }
        safari.open(url)
        XCTAssertTrue(safari.webViews.staticTexts["Shared page reached Soulo"].firstMatch.waitForExistence(timeout: 30), safari.debugDescription)
        let tipClose = safari.buttons["xmark.circle.fill"]
        if tipClose.exists { tipClose.tap() }
        let share = safari.buttons.matching(NSPredicate(format: "label IN %@ OR identifier IN %@",
            ["Share", "共享", "分享"], ["Share", "ToolbarShareButton"])).firstMatch
        if !share.exists {
            // iOS 26's compact toolbar keeps Share in the More menu.
            let more = safari.buttons.matching(NSPredicate(format: "identifier == %@ OR label IN %@",
                "MoreMenuButton", ["More", "更多", "页面菜单"])).firstMatch
            guard more.waitForExistence(timeout: 10) else { XCTFail(safari.debugDescription); return }
            more.tap()
        }
        guard share.waitForExistence(timeout: 10) else { XCTFail(safari.debugDescription); return }
        share.tap()
        let soulo = safari.cells["Soulo"].firstMatch
        guard soulo.waitForExistence(timeout: 10) else { XCTFail(safari.debugDescription); return }
        if terminateSoulo { app.terminate() }
        soulo.tap()
        guard app.wait(for: .runningForeground, timeout: 15) else { XCTFail(safari.debugDescription); return }
        XCTAssertTrue(app.webViews.staticTexts["Shared page reached Soulo"].firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.webViews.staticTexts["/shared.html" + query].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Private Search"].exists, app.debugDescription)
    }

    func testCloudProgressAndTabSwitchRemainAvailableWhenDriveIsOffline() throws {
        app.launchArguments += ["-icloud.data.extensions", "YES", "-icloud.data.tabs", "YES",
            "-home_toolbar_actions", "(settings)", "-review.requestedOnce", "YES",
            "-restore_last_page_on_launch", "NO", "-is_incognito", "NO"]
        app.launch()
        let settings = app.buttons["home.toolbar.0"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let entry = app.buttons["settings.backups"]
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        for _ in 0..<5 {
            if entry.exists && entry.isHittable { break }
            app.collectionViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(entry.isHittable, app.debugDescription)
        entry.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.icloud-summary"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["settings.backups.explanation"].label.contains("Apple Account"))
        captureCloudScreen("Sync overview")
        let progress = app.buttons["settings.icloud-extension-progress"].firstMatch
        let tabs = app.switches["settings.icloud-tabs"].firstMatch
        XCTAssertTrue(tabs.exists)
        XCTAssertEqual(tabs.value as? String, "1")
        revealSyncControl(progress)
        progress.tap()
        let refresh = app.buttons["icloud.extensions.refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 8), app.debugDescription)
        refresh.tap()
        XCTAssertTrue(app.staticTexts["icloud.extensions.summary"].waitForExistence(timeout: 5), app.debugDescription)
        captureCloudScreen("Extension transfers")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        if !tabs.exists { app.collectionViews.firstMatch.swipeDown() }
        XCTAssertEqual(tabs.value as? String, "1")
    }

    private func revealSyncControl(_ control: XCUIElement) {
        for _ in 0..<5 {
            if control.exists && control.isHittable { return }
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(control.exists && control.isHittable, app.debugDescription)
    }

    private func captureCloudScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testChineseSyncSettingsExplainScopeAndPausedHistory() throws {
        app.launchArguments[1] = "zh-Hans"
        app.launchArguments += ["-icloud.data.extensions", "YES", "-icloud.data.tabs", "YES",
            "-home_toolbar_actions", "(settings)", "-review.requestedOnce", "YES", "-appearance", "light",
            "-privacy_clear_browsing_on_exit", "YES",
            "-restore_last_page_on_launch", "NO", "-is_incognito", "NO"]
        app.launch()
        let settings = app.buttons["home.toolbar.0"]
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let entry = app.buttons["settings.backups"]
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 8))
        revealSyncControl(entry)
        entry.tap()
        let guide = app.staticTexts["settings.backups.explanation"]
        XCTAssertTrue(guide.waitForExistence(timeout: 8))
        XCTAssertTrue(guide.label.contains("同一 Apple 账户"))
        let tabs = app.switches["settings.icloud-tabs"].firstMatch
        XCTAssertTrue(tabs.label.contains("暂缓关闭"), tabs.debugDescription)
        captureCloudScreen("Chinese sync overview")
        let visits = app.switches["settings.icloud-visits"].firstMatch
        for _ in 0..<4 {
            if visits.exists && visits.frame.maxY < app.frame.maxY { break }
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        captureCloudScreen("Chinese sync details")
        XCTAssertTrue(visits.exists && !visits.isEnabled)
        XCTAssertTrue(visits.label.contains("请先关闭"), visits.debugDescription)
    }

    func testSyncedTabCloseAllAsksAndCancellationKeepsOverview() throws {
        app.launchArguments += ["-icloud.data.tabs", "YES", "-is_incognito", "NO", "-review.requestedOnce", "YES",
            "-restore_last_page_on_launch", "NO", "-home_toolbar_actions", "(tabs)"]
        app.launch()
        let tabs = app.buttons["home.toolbar.0"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 12))
        tabs.tap()
        let options = app.buttons["tabs.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let close = app.buttons["tabs.close-all"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        let notice = app.staticTexts["When you close a tab, it also closes on other devices once it’s no longer in use."].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 6), app.debugDescription)
        captureCloudScreen("Synced close alert")
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists { cancel.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.28)).tap() }
        XCTAssertTrue(notice.waitForNonExistence(timeout: 4))
        XCTAssertTrue(options.exists)
        if !close.isHittable { options.tap() }
        close.tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label == 'Close All Tabs' AND identifier != 'tabs.close-all'")).firstMatch.tap()
        XCTAssertTrue(options.waitForNonExistence(timeout: 5))
        XCTAssertTrue(tabs.isHittable)
    }

    func testOtherDeviceTabsOpenFromNormalOverview() throws {
        app.launchArguments += ["-icloud.data.tabs", "YES", "-is_incognito", "NO", "-review.requestedOnce", "YES",
            "-restore_last_page_on_launch", "NO", "-home_toolbar_actions", "(settings)"]
        app.launch()
        let tabs = app.descendants(matching: .any)["home.tabs"].firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 12))
        tabs.tap()
        XCTAssertTrue(app.buttons["tabs.options"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.textFields["tabs.search"].exists)
        XCTAssertFalse(app.buttons["tabs.icloud"].exists)
    }

    func testSettingsBackupCanBeSavedAndRestoredWithConfirmation() throws {
        app.launch()
        let menu = app.buttons["home.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10), app.debugDescription)
        menu.tap()
        let settingsButton = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10), app.debugDescription)
        settingsButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), app.debugDescription)
        let entry = app.buttons["settings.backups"]
        for _ in 0..<9 {
            if entry.exists && entry.isHittable { break }
            app.collectionViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(entry.exists && entry.isHittable, app.debugDescription)
        entry.tap()
        let jump = app.buttons["settings.backups.jump"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5))
        jump.tap()
        let save = app.buttons["settings.backups.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(save.isHittable, app.debugDescription)
        save.tap()
        let restore = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "settings.backups.restore.")).firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 10), app.debugDescription)
        restore.tap()
        let confirmation = app.alerts.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(confirmation.staticTexts["Restoring will turn off iCloud Sync and back up your current settings first."].exists, app.debugDescription)
        confirmation.buttons["Restore"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(save.exists && restore.exists, app.debugDescription)
        XCTAssertFalse(app.alerts.firstMatch.exists, app.debugDescription)
    }
}
