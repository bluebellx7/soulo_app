import XCTest
import Network
import UIKit

/// Actual screen taps catch chrome occlusion that model-only navigation tests miss.
final class BrowserToolbarResponsivenessUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
    private var fixture: ToolbarHTTPFixture!
    private var root: URL!

    func testClipboardHintDoesNotRequestPermissionOnActivation() throws {
        let home = app.buttons["Home Screen"].firstMatch
        if home.exists { home.tap() }
        XCUIDevice.shared.press(.home)
        UIPasteboard.general.string = "https://example.com/clipboard-performance-qa"
        app.activate()
        let notice = app.staticTexts["clipboard.notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(notice.label.contains("clipboard-performance-qa"), "The automatic hint must not expose clipboard text")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertFalse(springboard.alerts.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS[c] %@", "粘贴", "paste")).firstMatch.exists)

        let settings = app.buttons["clipboard.settings"]
        let search = app.buttons["clipboard.search"]
        XCTAssertEqual(settings.label, "Settings")
        XCTAssertTrue(settings.isHittable)
        XCTAssertTrue(search.isHittable)
        XCTAssertFalse(settings.frame.intersects(search.frame))
        tap(app.buttons["clipboard.dismiss"])
        XCTAssertTrue(notice.waitForNonExistence(timeout: 3))
    }

    func testClipboardPromptShortcutOpensPrivacyAndDisablesFurtherPrompts() throws {
        XCUIDevice.shared.press(.home)
        UIPasteboard.general.string = "https://example.com/clipboard-preference-before"
        app.activate()
        tap(app.buttons["clipboard.settings"])
        let toggle = app.switches["privacy.clipboardPrompt"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        tap(app.navigationBars.buttons["Done"].firstMatch)

        app.terminate()
        UIPasteboard.general.string = "https://example.com/clipboard-preference-after"
        app.launch()
        XCTAssertTrue(app.otherElements["home.search.field"].waitForExistence(timeout: 5))
        let clipboardHint = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.staticTexts["clipboard.notice"].exists
        }, object: nil)
        clipboardHint.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [clipboardHint], timeout: 2), .completed)
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        fixture = try ToolbarHTTPFixture()
        root = try fixture.start()
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-is_incognito", "NO", "-privacy_https_upgrade_enabled", "NO",
            "-icloud_sync_enabled", "NO", "-review.requestedOnce", "YES", "-wallpaper_source", "gradient", "-wallpaper_refresh_interval", "0",
            "-browser_toolbar_hidden", "NO", "-keep_fullscreen_browsing", "NO", "-tab_overview_grouped", "NO", "-restore_last_page_on_launch", "NO"]
        if ProcessInfo.processInfo.environment["SOULO_LIVE_SEARCH_QA"] == "1" {
            app.launchEnvironment["SOULO_BROWSER_TRACE"] = "1"
        }
        app.launch()
    }

    override func tearDownWithError() throws { fixture?.stop() }

    private func open(_ path: String) throws {
        try open(url: root.appendingPathComponent(path))
    }

    private func open(url: URL) throws {
        var route = URLComponents()
        route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        app.open(try XCTUnwrap(route.url))
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        // Coordinate taps exercise hit testing instead of accessibility activation.
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private var tabOverviewButton: XCUIElement {
        let browser = app.buttons["browser.tabs"]
        let home = app.descendants(matching: .any)["home.tabs"].firstMatch
        let available = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            browser.isHittable || home.isHittable
        }, object: nil)
        _ = XCTWaiter.wait(for: [available], timeout: 10)
        return browser.isHittable ? browser : home
    }

    private func createBlankTab() {
        tap(tabOverviewButton)
        tap(app.buttons["tabs.options"])
        tap(app.buttons["tabs.new-tab"])
    }

    private func checkMoreAndTabs() {
        let more = app.buttons["More"].firstMatch
        let panel = app.buttons["browser.moreMenu.pageTools"]
        for _ in 0..<3 {
            tap(more)
            XCTAssertTrue(panel.waitForExistence(timeout: 5), app.debugDescription)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        tap(app.buttons["browser.tabs"])
        let done = app.buttons["tabs.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        tap(done)
        XCTAssertTrue(app.buttons["browser.tabs"].waitForExistence(timeout: 5))
    }

    func testPageLinksAndBottomToolbarRespondDuringSlowLoading() throws {
        // Enter through the real search field; reopening an already running
        // app through XCUIApplication.open can stall the simulator launcher.
        let home = app.buttons["Home Screen"].firstMatch
        if home.exists { tap(home) }
        let field = app.textFields["search.query"].firstMatch
        tap(field)
        let clear = app.buttons["search.clear"].firstMatch
        if clear.exists { tap(clear); tap(field) }
        // A hardware keyboard leaves the software Search key offscreen.
        field.typeText(root.appendingPathComponent("slow").absoluteString + "\n")
        let link = app.webViews.links["Next page"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(fixture.hasPendingSlowResource)
        let loading = app.descendants(matching: .any).matching(identifier: "browser.initial-loading").firstMatch
        XCTAssertTrue(loading.waitForNonExistence(timeout: 5), "First content must appear before hanging subresources finish")
        let ready = XCTAttachment(screenshot: app.screenshot())
        ready.name = "visible-page-before-slow-resources-finish"; ready.lifetime = .keepAlways; add(ready)
        checkMoreAndTabs()
        XCTAssertTrue(fixture.hasPendingSlowResource)
        // Return through the real overview to exercise retained WebView remounting.
        tap(app.buttons["browser.tabs"])
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "tabs.card.", fixture.pageTitle + ",")).firstMatch
        tap(card)
        tap(link)
        XCTAssertTrue(app.webViews.staticTexts["Second page"].firstMatch.waitForExistence(timeout: 10))
        tap(app.buttons["Back"].firstMatch)
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        tap(app.buttons["Home Screen"].firstMatch)
        XCTAssertTrue(app.buttons["Home Screen"].firstMatch.waitForNonExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "toolbar-responsive-returned-home"; shot.lifetime = .keepAlways; add(shot)
    }

    func testPendingNavigationKeepsThePreviousPageScrollableAndInteractive() throws {
        try open("interactive-source")
        let web = app.webViews.firstMatch
        tap(web.links["Open slow result"].firstMatch)
        let responsePending = XCTNSPredicateExpectation(predicate: NSPredicate { [weak self] _, _ in
            self?.fixture.hasPendingSlowResource == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [responsePending], timeout: 5), .completed)
        XCTAssertTrue(fixture.hasPendingSlowResource)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "browser.navigation-preview").firstMatch.exists)
        let button = web.buttons["Check response"].firstMatch
        let before = button.frame.minY
        web.swipeUp(velocity: .slow)
        XCTAssertLessThan(button.frame.minY, before - 100, "The previous document must still scroll while a response is pending")
        for _ in 0..<3 where !button.isHittable { web.swipeUp(velocity: .slow) }
        tap(button)
        XCTAssertTrue(web.staticTexts["Still responsive"].firstMatch.waitForExistence(timeout: 3))
        tap(web.links["Open another result"].firstMatch)
        XCTAssertTrue(web.staticTexts["Second page"].firstMatch.waitForExistence(timeout: 10))
    }

    func testDeliberatePullRefreshesOnceAtThePageTop() throws {
        try checkPullToRefresh(path: "pull-refresh")
    }

    func testDeliberatePullRefreshesOnceWithFixedHeader() throws {
        try checkPullToRefresh(path: "pull-refresh-fixed")
    }

    func testToolbarAndMoreReloadThePageOnceWithoutRefetchingFreshScript() throws {
        try open("reload-cache")
        let web = app.webViews.firstMatch
        func checkRevision(_ page: Int, script: Int) {
            XCTAssertTrue(web.staticTexts["Page \(page) script \(script)"].waitForExistence(timeout: 10))
            XCTAssertEqual(fixture.refreshRequests, page)
            XCTAssertEqual(fixture.scriptRequests, script)
        }
        checkRevision(1, script: 1)
        tap(app.buttons["browser.reload"])
        checkRevision(2, script: 1)
        tap(app.buttons["browser.more"].firstMatch)
        let reload = app.buttons["browser.moreMenu.reload"]
        tap(reload)
        if reload.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        }
        checkRevision(3, script: 1)
        pullPage(250)
        checkRevision(4, script: 1)
    }

    func testOnlyExplicitForcePullRevalidatesFreshScript() throws {
        app.terminate()
        app.launchArguments += ["-browser.pagePull.action", "forceReload"]
        app.launch()
        try open("reload-cache")
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Page 1 script 1"].waitForExistence(timeout: 10))
        pullPage(250)
        XCTAssertTrue(web.staticTexts["Page 2 script 2"].waitForExistence(timeout: 10))
        tap(app.buttons["browser.reload"])
        XCTAssertTrue(web.staticTexts["Page 3 script 2"].waitForExistence(timeout: 10))
        XCTAssertEqual(fixture.refreshRequests, 3)
        XCTAssertEqual(fixture.scriptRequests, 2)
    }

    func testMoreAndAddressButtonsShowAndPerformTheSameStopAction() throws {
        try open("slow")
        XCTAssertTrue(app.webViews.links["Next page"].firstMatch.waitForExistence(timeout: 10))
        let address = app.buttons["browser.reload"]
        let more = app.buttons["browser.moreMenu.reload"]
        XCTAssertTrue(fixture.hasPendingSlowResource)
        XCTAssertEqual(address.label, "Stop")
        tap(app.buttons["browser.more"].firstMatch)
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        XCTAssertEqual(more.label, "Stop")
        tap(more)
        XCTAssertEqual(more.label, "Reload")
        tap(more)
        XCTAssertEqual(more.label, "Stop")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertEqual(address.label, "Stop")
        tap(address)
        XCTAssertEqual(address.label, "Reload")
    }

    private func pullPage(_ points: CGFloat) {
        let web = app.webViews.firstMatch
        let start = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: points)),
                    withVelocity: XCUIGestureVelocity(rawValue: 280), thenHoldForDuration: 0.2)
    }

    private func checkPullToRefresh(path: String) throws {
        try open(path)
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Refresh revision 1"].waitForExistence(timeout: 10))
        pullPage(50)
        pullPage(120)
        XCTAssertEqual(fixture.refreshRequests, 1)
        pullPage(195)
        XCTAssertTrue(web.staticTexts["Refresh revision 2"].waitForExistence(timeout: 5))
        XCTAssertEqual(fixture.refreshRequests, 2)
        pullPage(300)
        XCTAssertTrue(web.staticTexts["Refresh revision 3"].waitForExistence(timeout: 5))
        XCTAssertEqual(fixture.refreshRequests, 3)
    }

    func testDisabledPagePullDoesNotRefreshEvenOnLongDrag() throws {
        app.launchArguments += ["-browser.pagePull.action", "none"]
        app.launch()
        try open("pull-refresh")
        let first = app.webViews.firstMatch.staticTexts["Refresh revision 1"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        pullPage(320)
        XCTAssertTrue(first.exists)
        XCTAssertEqual(fixture.refreshRequests, 1)
    }

    func testPagePullSearchOpensTheAddressEditorWithoutReloading() throws {
        try checkPagePullAction("search", opens: app.textFields["addressEditor.query"])
    }

    func testPagePullOpensTabOverview() throws {
        try checkPagePullAction("tabs", opens: app.buttons["tabs.done"])
    }

    func testPagePullOpensNewTab() throws {
        app.launchArguments += ["-browser.pagePull.action", "newTab", "-new_tabs_use_home", "NO"]
        app.launch()
        try open("pull-refresh")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Refresh revision 1"].waitForExistence(timeout: 10))
        let tabs = app.buttons["browser.tabs"]
        let count = try XCTUnwrap(Int(tabs.label.prefix(while: { $0.isNumber })))
        pullPage(120)
        XCTAssertEqual(tabs.label, "\(count) Tabs")
        pullPage(260)
        let newPage = app.descendants(matching: .any).matching(identifier: "new-tab.search.field").firstMatch
        XCTAssertTrue(newPage.waitForExistence(timeout: 5))
        XCTAssertEqual(tabs.label, "\(count + 1) Tabs")
        XCTAssertEqual(fixture.refreshRequests, 1)
    }

    func testPagePullGoesHome() throws {
        try checkPagePullAction("home", opens: app.otherElements["home.search.field"])
    }

    private func checkPagePullAction(_ action: String, opens destination: XCUIElement) throws {
        app.launchArguments += ["-browser.pagePull.action", action]
        app.launch()
        try open("pull-refresh")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Refresh revision 1"].waitForExistence(timeout: 10))
        pullPage(120)
        XCTAssertFalse(destination.exists && destination.isHittable)
        pullPage(260)
        XCTAssertTrue(destination.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(fixture.refreshRequests, 1)
    }

    func testToolbarCompactsWhileFixedPageControlsStayAboveIt() throws {
        try checkToolbarWithFixedPageControl(path: "fixed-bottom-control")
    }

    func testCompactAddressLongPressOpensSiteInformationAndPreservesTap() throws {
        try open("fixed-bottom-control")
        let web = app.webViews.firstMatch
        let compact = app.buttons["browser.toolbar.compact"].firstMatch
        let full = app.buttons["browser.edit-address"].firstMatch
        XCTAssertTrue(web.staticTexts["Scrollable page"].waitForExistence(timeout: 10))
        web.swipeUp(velocity: .slow)
        XCTAssertTrue(compact.waitForExistence(timeout: 5), app.debugDescription)

        compact.press(forDuration: 0.65)
        let zoom = app.buttons["site.zoom-in"]
        XCTAssertTrue(zoom.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(full.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.08)).tap()
        XCTAssertTrue(zoom.waitForNonExistence(timeout: 5))
        tap(compact)
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["addressEditor.query"].exists)
    }

    func testToolbarCompactsWhenThePageScrollsInsideAViewportHeightContainer() throws {
        try checkToolbarWithFixedPageControl(path: "nested-scroll-control")
    }

    func testResizedToolbarKeepsFixedWebControlsReachable() throws {
        let initialArguments = app.launchArguments
        for scale in ["0.85", "1.30"] {
            app.launchArguments = initialArguments + ["-browser_toolbar_size_scale", scale]
            try checkToolbarWithFixedPageControl(path: "fixed-bottom-control")
        }
    }

    func testDefaultToolbarKeepsFixedBannerAboveExpandedAndCompactChrome() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Requires native obscured content insets") }
        guard UIDevice.current.userInterfaceIdiom != .pad else { throw XCTSkip("iPad overlays the toolbar when avoidance is off") }
        app.launchArguments += ["-appearance", "light", "-extend_page_background", "YES"]
        try checkToolbarWithFixedPageControl(path: "fixed-banner")
        let backdropSettles = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.hasDarkToolbarBackdrop()
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [backdropSettles], timeout: 8), .completed,
                       "The dark page should fill the area below the toolbar in light app appearance")
    }

    private func hasDarkToolbarBackdrop() -> Bool {
        guard let screenshot = XCUIScreen.main.screenshot().image.cgImage,
              let sample = screenshot.cropping(to: CGRect(x: screenshot.width / 4,
                                                           y: screenshot.height - 28, width: 1, height: 1)) else { return false }
        var pixel = [UInt8](repeating: 0, count: 4)
        return pixel.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return bytes[0] < 80 && bytes[1] < 80 && bytes[2] < 80
        }
    }

    private func checkToolbarWithFixedPageControl(path: String) throws {
        app.terminate()
        app.launch()
        try open(path)

        let web = app.webViews.firstMatch
        let pageControl = web.buttons["Bottom page control"].firstMatch
        let fullToolbar = app.buttons["browser.tabs"].firstMatch
        let compactToolbar = app.buttons["browser.toolbar.compact"].firstMatch
        XCTAssertTrue(pageControl.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(fullToolbar.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(pageControl.frame.maxY, fullToolbar.frame.minY)

        web.swipeUp(velocity: .slow)
        XCTAssertTrue(compactToolbar.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(fullToolbar.waitForNonExistence(timeout: 3))
        XCTAssertLessThanOrEqual(pageControl.frame.maxY, compactToolbar.frame.minY)
        tap(pageControl)
        XCTAssertTrue(web.buttons["Page control tapped"].firstMatch.waitForExistence(timeout: 3))

        web.swipeDown(velocity: .slow)
        XCTAssertTrue(fullToolbar.waitForExistence(timeout: 5))
        XCTAssertTrue(compactToolbar.waitForNonExistence(timeout: 3))
        XCTAssertLessThanOrEqual(web.buttons["Page control tapped"].firstMatch.frame.maxY, fullToolbar.frame.minY)
    }

    func testLiveBaiduEncyclopediaSwipeBack() throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_SEARCH_QA"] == "1" else {
            throw XCTSkip("Opt in to live mobile search checks")
        }
        try open(url: XCTUnwrap(URL(string: "https://mc.baidu.com/s?word=dentist")))
        let web = app.webViews.firstMatch
        let result = web.staticTexts.matching(NSPredicate(
            format: "label CONTAINS '英语单词' AND label CONTAINS '百度百科'"
        )).firstMatch
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertTrue(web.waitForExistence(timeout: 15))
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        // Match the recording. Tapping a low result can make the site scroll
        // its own list before it navigates, changing the position WebKit saves.
        let tapY = app.frame.height * 0.445
        for _ in 0..<8 {
            let distance = result.frame.midY - tapY
            if abs(distance) < 45 { break }
            let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.71))
            let offset = max(-350, min(130, -distance))
            point.press(forDuration: 0.04, thenDragTo: point.withOffset(CGVector(dx: 0, dy: offset)),
                        withVelocity: .slow, thenHoldForDuration: 0.18)
        }
        capture("search-result")
        guard result.exists, result.isHittable else { XCTFail("Encyclopedia result unavailable"); return }
        let target = result.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: target.midX, dy: target.midY)).tap()
        let encyclopedia = app.buttons.matching(NSPredicate(
            format: "identifier IN %@ AND value CONTAINS %@",
            ["browser.edit-address", "browser.toolbar.compact"], "baike.baidu.com"
        )).firstMatch
        XCTAssertTrue(encyclopedia.waitForExistence(timeout: 12))
        XCTAssertTrue(web.descendants(matching: .any)["dentist_百度百科"].firstMatch.waitForExistence(timeout: 10))
        capture("encyclopedia")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.62))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.62))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        capture("back")
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        let restored = result.frame.midY
        web.swipeUp(velocity: .slow)
        capture("scrolled")
        XCTAssertTrue(!result.exists || result.frame.midY < restored - 80)
        XCTAssertEqual(restored, target.midY, accuracy: 90)
    }

    func testSwipeBackRestoresScrollablePageWithoutReloading() throws {
        try checkScrollAfterBack(path: "swipe-list")
    }

    func testSwipeBackAllowsScrollingWhileSubresourceIsPending() throws {
        try checkScrollAfterBack(path: "swipe-list-pending")
    }

    func testSwipeBackAllowsScrollingDuringSiteReload() throws {
        try checkScrollAfterBack(path: "swipe-list-reload", requests: 2)
    }

    func testSwipeBackImmediatelyScrollsWhileRestoredFrameLoads() throws {
        try checkScrollAfterBack(path: "swipe-list-frame", scrollImmediately: true)
        XCTAssertTrue(fixture.hasPendingSlowResource)
        let compact = app.buttons["browser.toolbar.compact"].firstMatch
        if compact.exists { tap(compact) }
        let button = app.buttons["browser.reload"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 3))
        XCTAssertEqual(button.label, "Reload")
    }

    func testShortEdgeDragDoesNotNavigateOrRefresh() throws {
        try open("swipe-list")
        let web = app.webViews.firstMatch
        tap(web.links["Read article"].firstMatch)
        let second = web.staticTexts["Second page"].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.62))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.13, dy: 0.62))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertFalse(second.waitForNonExistence(timeout: 1))
        XCTAssertEqual(fixture.refreshRequests, 1)
    }

    private func checkScrollAfterBack(path: String, requests: Int = 1, scrollImmediately: Bool = false) throws {
        try open(path)
        let web = app.webViews.firstMatch
        let link = web.links["Read article"].firstMatch
        tap(link)
        XCTAssertTrue(web.staticTexts["Second page"].firstMatch.waitForExistence(timeout: 10))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.62))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.62))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        if !scrollImmediately { XCTAssertTrue(link.waitForExistence(timeout: 5)) }
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.31))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertTrue(web.staticTexts["Page scrolled"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(fixture.refreshRequests, requests)
        if requests > 1 {
            XCTAssertTrue(fixture.hasPendingSlowResource, "The restored page must scroll before its load event")
        }
    }

    func testEdgeBackLeavesVideoPageWithAutomaticAppReturn() throws {
        try open("auto-video-list")
        tap(app.webViews.links["Watch episode"].firstMatch)
        XCTAssertTrue(app.webViews.staticTexts["Episode ready"].firstMatch.waitForExistence(timeout: 10))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.52))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.52))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.webViews.links["Watch episode"].firstMatch.waitForExistence(timeout: 8))
    }

    func testEdgeBackLeavesPlayerAfterTwoTrustedFrameNavigations() throws {
        try open("history-list")
        tap(app.webViews.links["Watch video"].firstMatch)
        tap(app.webViews.links["Load player"].firstMatch)
        tap(app.webViews.links["Start video"].firstMatch)
        XCTAssertTrue(app.webViews.staticTexts["Player ready"].firstMatch.waitForExistence(timeout: 10))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.62))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.62))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.webViews.links["Watch video"].firstMatch.waitForExistence(timeout: 8))
    }

    func testOneBackLeavesPlayerAfterTwoTrustedFrameNavigations() throws {
        try open("history-list")
        tap(app.webViews.links["Watch video"].firstMatch)
        tap(app.webViews.links["Load player"].firstMatch)
        tap(app.webViews.links["Start video"].firstMatch)
        XCTAssertTrue(app.webViews.staticTexts["Player ready"].firstMatch.waitForExistence(timeout: 10))
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "player-with-nested-history"; before.lifetime = .keepAlways; add(before)
        tap(app.buttons["Back"].firstMatch)
        XCTAssertTrue(app.webViews.links["Watch video"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let after = XCTAttachment(screenshot: app.screenshot())
        after.name = "one-back-returned-to-list"; after.lifetime = .keepAlways; add(after)
        tap(app.buttons["More"].firstMatch)
        tap(app.buttons["Forward"].firstMatch)
        XCTAssertTrue(app.webViews.staticTexts["Video player"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testBackDismissesFailureWhenRestoringSameDocumentHistory() throws {
        try open("history-error-state")
        XCTAssertTrue(app.webViews.staticTexts["History page"].firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        tap(app.webViews.buttons["Open panel"].firstMatch)
        XCTAssertTrue(app.webViews.staticTexts["Panel opened"].firstMatch.waitForExistence(timeout: 5))
        tap(app.webViews.links["Unavailable page"].firstMatch)
        let error = app.staticTexts["browser.error.message"]
        XCTAssertTrue(error.waitForExistence(timeout: 20), app.debugDescription)
        tap(app.buttons["Back"].firstMatch)
        XCTAssertTrue(error.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.webViews.staticTexts["Panel closed"].firstMatch.waitForExistence(timeout: 5))
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "back-restores-page-without-stale-error"; image.lifetime = .keepAlways; add(image)
        tap(app.buttons["More"].firstMatch)
        tap(app.buttons["Forward"].firstMatch)
        XCTAssertTrue(app.webViews.staticTexts["Panel opened"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(error.exists)
    }

    func testBottomToolbarRespondsBeforeBlockedDocumentFinishes() throws {
        try open("blocked")
        XCTAssertTrue(app.buttons["browser.tabs"].waitForExistence(timeout: 20))
        let pending = XCTNSPredicateExpectation(predicate: NSPredicate { [weak self] _, _ in
            self?.fixture.hasPendingSlowResource == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [pending], timeout: 10), .completed,
            "The browser toolbar can appear before WebKit has requested the blocked resource")
        XCTAssertFalse(app.webViews.staticTexts["Interactive page"].firstMatch.exists)
        XCTAssertTrue(fixture.hasPendingSlowResource)
        XCTAssertFalse(app.descendants(matching: .any)["browser.load-progress"].firstMatch.exists)
        checkMoreAndTabs()
    }

    func testFirstLoadMatchesDarkThemeAndLaterNavigationKeepsPreviousPage() throws {
        try checkInitialLoading(appearance: "dark")
    }

    func testFirstLoadMatchesLightThemeAndLaterNavigationKeepsPreviousPage() throws {
        try checkInitialLoading(appearance: "light")
    }

    private func checkInitialLoading(appearance: String) throws {
        app.terminate()
        // A restored document deliberately retains its existing content.
        // Use a fresh private tab to exercise the first-document loader.
        app.launchArguments += ["-wallpaper_source", "bing", "-appearance", appearance, "-is_incognito", "YES"]
        app.launch()
        app.open(URL(string: "soulo://")!)
        XCTAssertTrue(app.buttons["home.menu"].waitForExistence(timeout: 5))
        let initialLoading = app.descendants(matching: .any).matching(identifier: "browser.initial-loading").firstMatch
        let navigationPreview = app.descendants(matching: .any).matching(identifier: "browser.navigation-preview").firstMatch
        // Hold the response itself: a committed document can paint its dark
        // background before its blocking script finishes, ending the loader.
        try open("never-commits")
        XCTAssertTrue(initialLoading.waitForExistence(timeout: 20), app.debugDescription)
        let first = XCTAttachment(screenshot: app.screenshot())
        first.name = "first-load-\(appearance)-canvas"; first.lifetime = .keepAlways; add(first)
        // Keep a second frame for visual review of the native loading indicator.
        Thread.sleep(forTimeInterval: 0.4)
        let orbit = XCTAttachment(screenshot: app.screenshot())
        orbit.name = "first-load-\(appearance)-animation-next-frame"; orbit.lifetime = .keepAlways; add(orbit)
        try open("preview-first")
        let heading = app.webViews.staticTexts["Keep this page visible"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(initialLoading.waitForNonExistence(timeout: 5))
        tap(app.webViews.links["Open slow page"].firstMatch)
        let pending = XCTNSPredicateExpectation(predicate: NSPredicate { [weak self] _, _ in
            self?.fixture.hasPendingSlowResource == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [pending], timeout: 10), .completed)
        XCTAssertFalse(navigationPreview.exists, "Loading must keep the live page interactive")
        XCTAssertFalse(initialLoading.exists)
        let next = XCTAttachment(screenshot: app.screenshot())
        next.name = "navigation-without-frozen-cover"; next.lifetime = .keepAlways; add(next)
        tap(app.buttons["Back"].firstMatch)
        XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(navigationPreview.waitForNonExistence(timeout: 5))
    }

    func testToolbarRespondsAfterAddressKeyboardDismissal() throws {
        try open("slow")
        XCTAssertTrue(app.webViews.links["Next page"].firstMatch.waitForExistence(timeout: 20))
        for edge in [0.05, 0.95] {
            let address = app.buttons["browser.edit-address"].firstMatch
            XCTAssertTrue(address.waitForExistence(timeout: 5))
            XCTAssertGreaterThanOrEqual(address.frame.height, 39)
            address.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: edge)).tap()
            let field = app.textFields["addressEditor.query"].firstMatch
            tap(field)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        checkMoreAndTabs()
    }

    func testWebPageTextFieldsKeepFocusAndAcceptTyping() throws {
        try checkWebPageTyping(shakeAction: "none")
    }

    func testWebPageTextFieldsKeepFocusWithShakeActionEnabled() throws {
        try checkWebPageTyping(shakeAction: "darkMode")
    }

    private func checkWebPageTyping(shakeAction: String) throws {
        app.terminate()
        app.launchArguments += ["-browser_shake_action", shakeAction, "-is_incognito", "YES"]
        app.launch()
        try open("forms")
        let field = app.webViews.textFields["Page text input"].firstMatch
        tap(field)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        field.typeText("hello")
        XCTAssertEqual(field.value as? String, "hello", app.debugDescription)
        XCTAssertTrue(app.webViews.staticTexts["Focused: text"].exists, app.debugDescription)

        let notes = app.webViews.textViews["Page notes"].firstMatch
        tap(notes)
        notes.typeText("message")
        XCTAssertEqual(notes.value as? String, "message", app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.exists, app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "webpage-input-keyboard"; shot.lifetime = .keepAlways; add(shot)
    }

    func testAddressKeywordKeepsKeyboardWithShakeActionEnabled() throws {
        app.terminate()
        app.launchArguments += ["-browser_shake_action", "fullscreen", "-is_incognito", "YES"]
        app.launch()
        try open("forms")
        XCTAssertTrue(app.webViews.staticTexts["Web page inputs"].firstMatch.waitForExistence(timeout: 15))
        tap(app.buttons["Edit Address or Search"].firstMatch)
        let field = app.textFields["addressEditor.query"].firstMatch
        tap(app.buttons["addressEditor.clearQuery"])
        tap(field)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        field.typeText("eggs")
        XCTAssertEqual(field.value as? String, "eggs", app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.exists, app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "address-keyword-keyboard-with-shake"; shot.lifetime = .keepAlways; add(shot)
    }

    func testMoreDropdownsStayOpenAndRunActions() throws {
        app.terminate()
        app.launchArguments += ["-builtin_reader_enabled", "YES"]
        app.launch()
        try open("second")
        XCTAssertTrue(app.webViews.staticTexts["Second page"].firstMatch.waitForExistence(timeout: 20))

        let outside = app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2))
        for iteration in 0..<2 {
            for (page, item) in [("openPage", "browser.open-default-browser"),
                                  ("pageTools", "browser.moreMenu.translate"),
                                  ("scriptCommands", "browser.reader-command")] {
                tap(app.buttons["More"].firstMatch)
                tap(app.buttons["browser.moreMenu.\(page)"])
                let action = app.buttons[item].firstMatch
                if page == "scriptCommands", !action.exists { tap(app.buttons["Reader"].firstMatch) }
                XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
                // Let any pending presentation and page updates settle.
                Thread.sleep(forTimeInterval: 1.2)
                XCTAssertTrue(action.isHittable, app.debugDescription)
                if iteration == 0 {
                    let screenshot = XCTAttachment(screenshot: app.screenshot())
                    screenshot.name = "more-dropdown-\(page)"
                    screenshot.lifetime = .keepAlways
                    add(screenshot)
                }
                if page == "pageTools" {
                    XCTAssertFalse(app.buttons["browser.ad-block-management"].exists)
                    XCTAssertFalse(app.buttons["browser.media-speed"].exists)
                    tap(app.buttons["browser.moreMenu.pageTools.back"])
                    tap(app.buttons["browser.moreMenu.pageTools"])
                    XCTAssertTrue(action.isHittable, app.debugDescription)
                }
                outside.tap()
                let panel = app.buttons["browser.moreMenu.pageTools"]
                if !panel.waitForNonExistence(timeout: 2) { outside.tap() }
                XCTAssertTrue(panel.waitForNonExistence(timeout: 5), app.debugDescription)
            }
        }

        tap(app.buttons["More"].firstMatch)
        tap(app.buttons["browser.moreMenu.pageTools"])
        tap(app.buttons["Page Zoom"].firstMatch)
        XCTAssertTrue(app.buttons["Zoom In"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "more-dropdown-zoom-action"; shot.lifetime = .keepAlways; add(shot)
    }

    func testMoreButtonsStayReachableAtEachToolbarSizeAndOpenFromTheirOwnSlots() throws {
        let initialArguments = app.launchArguments
        let configurations = [
            ("0.85", "(more,home,tabs,more)", 2),
            ("1.0", "(home,back,tabs,more)", 1),
            ("1.30", "(home,more,tabs,mediaSpeed)", 1)
        ]
        for (scale, actions, moreCount) in configurations {
            app.terminate()
            app.launchArguments = initialArguments + ["-appearance", "dark", "-browser_toolbar_size_scale", scale,
                                                      "-browser_toolbar_actions", actions]
            app.launch()
            try open("toolbar-glass")
            XCTAssertTrue(app.webViews.staticTexts["Toolbar glass fixture"].firstMatch.waitForExistence(timeout: 10))

            let moreButtons = app.buttons.matching(identifier: "browser.more")
            XCTAssertEqual(moreButtons.count, moreCount)
            let home = app.buttons["browser.action.home"]
            let tabs = app.buttons["browser.tabs"]
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "toolbar-size-\(scale)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            for index in 0..<moreCount {
                let more = moreButtons.element(boundBy: index)
                let moreFrame = more.frame
                XCTAssertGreaterThanOrEqual(moreFrame.width, 44)
                XCTAssertGreaterThanOrEqual(moreFrame.height, 44)
                XCTAssertEqual(moreFrame.midY, home.frame.midY, accuracy: 1)
                XCTAssertFalse(moreFrame.intersects(home.frame))
                XCTAssertFalse(moreFrame.intersects(tabs.frame))
                let opensOnLeft = moreFrame.midX < app.frame.midX
                XCTAssertTrue(more.isHittable)
                more.coordinate(withNormalizedOffset: CGVector(dx: index == 0 ? 0.09 : 0.91, dy: 0.5)).tap()
                let tools = app.buttons["browser.moreMenu.pageTools"]
                XCTAssertTrue(tools.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertEqual(tools.frame.midX < app.frame.midX, opensOnLeft)
                let panels = app.descendants(matching: .any).matching(identifier: "soulo.toolbar-panel")
                XCTAssertEqual(panels.count, 1)
                let panel = panels.firstMatch
                XCTAssertGreaterThanOrEqual(panel.frame.minX, app.frame.minX + 8)
                XCTAssertLessThanOrEqual(panel.frame.maxX, app.frame.maxX - 8)
                XCTAssertLessThanOrEqual(panel.frame.maxY, moreFrame.minY + 1)
                let openScreenshot = XCTAttachment(screenshot: app.screenshot())
                openScreenshot.name = "toolbar-menu-\(scale)-\(index)"
                openScreenshot.lifetime = .keepAlways
                add(openScreenshot)
                tap(tools)
                XCTAssertTrue(app.buttons["browser.moreMenu.translate"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["browser.ad-block-management"].exists)
                XCTAssertFalse(app.buttons["browser.media-speed"].exists)
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
                XCTAssertTrue(app.buttons["browser.moreMenu.translate"].waitForNonExistence(timeout: 5))
            }
            if scale == "1.30" {
                tap(app.buttons["browser.action.mediaSpeed"])
                XCTAssertTrue(app.buttons["1.5×"].waitForExistence(timeout: 5), app.debugDescription)
            }
        }
    }

    func testBrowsingSwitchesShareStateAcrossToolbarAndMoreWithoutReloading() throws {
        app.launchArguments += [
            "-browser_toolbar_actions", "(blockImages,back,tabs,more)",
            "-browser_toolbar_leading_action", "keepScreenAwake",
            "-browser_toolbar_address_action", "videoTools",
            "-browser_more_menu_actions", "(blockImages,keepScreenAwake,videoTools,none,none,none,none,none,none,none,none,none)"
        ]
        app.launch()
        try open("pull-refresh")
        let originalPage = app.webViews.firstMatch.staticTexts["Refresh revision 1"]
        XCTAssertTrue(originalPage.waitForExistence(timeout: 10))
        let actions = ["blockImages", "keepScreenAwake", "videoTools"]
        let buttons = zip(["action", "addressLeading", "addressTrailing"], actions).map {
            app.buttons["browser." + $0 + "." + $1]
        }
        let original = try buttons.map { try XCTUnwrap($0.value as? String) }
        func check(_ button: XCUIElement, _ status: String) {
            let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", status), object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 4), .completed, button.identifier)
        }
        for button in buttons { tap(button) }
        tap(app.buttons["browser.more"].firstMatch)
        for (action, before) in zip(actions, original) {
            XCTAssertTrue(["Enabled", "Disabled"].contains(before))
            let item = app.buttons["browser.moreMenu." + action]
            check(item, before == "Enabled" ? "Disabled" : "Enabled")
            tap(item)
            check(item, before)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Toolbar switches in More"
        shot.lifetime = .keepAlways
        add(shot)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(app.buttons["browser.moreMenu.blockImages"].waitForNonExistence(timeout: 5))
        for (button, before) in zip(buttons, original) { check(button, before) }
        XCTAssertTrue(originalPage.exists)
        XCTAssertEqual(fixture.refreshRequests, 1)
    }

    func testConfiguredMoreShortcutsKeepThePanelForPageActions() throws {
        app.terminate()
        app.launchArguments += ["-browser_more_menu_actions", "(reload, back, copyLink, siteInformation, library, none, none, none, none, none, none, none)"]
        app.launch()
        try open("second")
        XCTAssertTrue(app.webViews.staticTexts["Second page"].firstMatch.waitForExistence(timeout: 15))

        tap(app.buttons["browser.more"].firstMatch)
        let reload = app.buttons["browser.moreMenu.reload"]
        let copy = app.buttons["browser.moreMenu.copyLink"]
        tap(reload)
        XCTAssertTrue(copy.isHittable)
        tap(copy)
        XCTAssertTrue(copy.isHittable)
        XCTAssertEqual(copy.value as? String, "Copied")

        tap(app.buttons["browser.moreMenu.siteInformation"])
        let zoom = app.buttons["site.zoom-in"]
        tap(zoom)
        XCTAssertTrue(zoom.isHittable)
        tap(app.buttons["browser.moreMenu.siteInformation.back"])
        XCTAssertTrue(reload.isHittable)

        tap(app.buttons["browser.moreMenu.library"])
        XCTAssertTrue(app.buttons["library.section.bookmarks"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(reload.isHittable)
    }

    func testSiteInformationOpensFromEachConfiguredToolbarButton() throws {
        app.terminate()
        app.launchArguments += [
            "-appearance", "system", "-browser_toolbar_actions", "(home,siteInformation,tabs,more)",
            "-browser_toolbar_leading_action", "siteInformation", "-browser_toolbar_address_action", "siteInformation"
        ]
        app.launch()
        try open("toolbar-glass")
        XCTAssertTrue(app.webViews.staticTexts["Toolbar glass fixture"].firstMatch.waitForExistence(timeout: 10))
        for id in ["browser.action.siteInformation", "browser.siteInformation", "browser.addressTrailing.siteInformation"] {
            tap(app.buttons[id])
            let zoom = app.buttons["site.zoom-in"]
            XCTAssertTrue(zoom.waitForExistence(timeout: 5), id)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = id; shot.lifetime = .keepAlways; add(shot)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
            XCTAssertTrue(zoom.waitForNonExistence(timeout: 5), id)
        }
    }

    func testBrowserToolbarLongPressMenusPreserveTapActions() throws {
        app.terminate()
        app.launchArguments += ["-browser_toolbar_actions", "(library,back,tabs,more)"]
        app.launch()
        try open("toolbar-history-first")
        let firstLink = app.webViews.links["Next history page"].firstMatch
        tap(firstLink)
        tap(app.webViews.links["Last history page"].firstMatch)
        XCTAssertTrue(app.webViews.staticTexts["History last"].firstMatch.waitForExistence(timeout: 10))

        let back = app.buttons["browser.action.back"]
        back.press(forDuration: 0.65)
        let entries = app.buttons.matching(identifier: "browser.history.entry")
        XCTAssertTrue(app.buttons["browser.history.all"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(entries.element(boundBy: 0).label.contains("History second"))
        XCTAssertTrue(entries.element(boundBy: 1).label.contains("History first"))
        tap(entries.element(boundBy: 1))
        XCTAssertTrue(firstLink.waitForExistence(timeout: 10))

        let address = app.buttons["browser.edit-address"]
        address.press(forDuration: 0.65)
        let zoom = app.buttons["site.zoom-in"]
        XCTAssertTrue(zoom.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.textFields["addressEditor.query"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.08)).tap()
        XCTAssertTrue(zoom.waitForNonExistence(timeout: 5))
        tap(address)
        let query = app.textFields["addressEditor.query"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.08)).tap()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))

        let tabs = app.buttons["browser.tabs"]
        tabs.press(forDuration: 0.65)
        let allTabs = app.buttons["browser.tabs.all"]
        XCTAssertTrue(allTabs.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["tabs.done"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.08)).tap()
        XCTAssertTrue(allTabs.waitForNonExistence(timeout: 5))
        XCTAssertTrue(firstLink.waitForExistence(timeout: 5))

        tabs.press(forDuration: 0.65)
        tap(app.buttons["browser.tabs.new"])
        XCTAssertTrue(app.buttons["browser.tabs"].waitForExistence(timeout: 8))
        tabs.press(forDuration: 0.65)
        let recent = app.buttons["browser.tabs.recent"].firstMatch
        tap(recent)
        XCTAssertTrue(firstLink.waitForExistence(timeout: 8))
        tap(tabs)
        tap(app.buttons["tabs.done"])

        app.buttons["browser.action.library"].press(forDuration: 0.65)
        tap(app.buttons["browser.library.downloads"])
        XCTAssertTrue(app.buttons["library.section.downloads"].waitForExistence(timeout: 8))
    }

    func testToolbarPrivateTabShortcutOpensSearchDirectly() throws {
        try open("toolbar-history-first")
        let tabs = app.buttons["browser.tabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 8))
        tabs.press(forDuration: 0.65)
        tap(app.buttons["browser.tabs.private"])
        XCTAssertTrue(app.textFields["search.query"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["New Private Tab"].exists)
    }

    func testHomeTabButtonLongPressOpensTabShortcuts() throws {
        app.terminate()
        app.launchArguments += ["-home_toolbar_actions", "(tabs)"]
        app.launch()
        try open("toolbar-history-first")
        tap(app.buttons["browser.action.home"])
        let homeTabs = app.buttons["home.toolbar.0"]
        XCTAssertTrue(homeTabs.waitForExistence(timeout: 8), app.debugDescription)
        homeTabs.press(forDuration: 0.65)
        XCTAssertTrue(app.buttons["browser.tabs.scan"].waitForExistence(timeout: 5))
        tap(app.buttons["browser.tabs.all"])
        tap(app.buttons["tabs.done"])
    }

    func testPageToolsCanReturnToMoreOnIQiyi() throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_PAGE_TOOLS_QA"] == "1" else {
            throw XCTSkip("Opt-in live iQiyi page")
        }
        try open(url: XCTUnwrap(URL(string: "https://m.iqiyi.com/")))
        let more = app.buttons["browser.more"].firstMatch
        let tools = app.buttons["browser.moreMenu.pageTools"]
        let back = app.buttons["browser.moreMenu.pageTools.back"]
        for _ in 0..<2 {
            tap(more)
            for _ in 0..<2 {
                tap(tools)
                XCTAssertTrue(app.buttons["Page Zoom"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
                tap(back)
            }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.15)).tap()
            XCTAssertTrue(tools.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(app.state, .runningForeground)
        }
        tap(more)
        tap(tools)
        tap(app.buttons["Page Zoom"].firstMatch)
        XCTAssertTrue(app.buttons["Zoom In"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testFindInPageSearchesNavigatesAndDoesNotLeaveMenuBehind() throws {
        try open("find")
        XCTAssertTrue(app.webViews.staticTexts["needle first"].firstMatch.waitForExistence(timeout: 20))
        func openPageTools() {
            tap(app.buttons["More"].firstMatch)
            let tools = app.buttons["browser.moreMenu.pageTools"]
            XCTAssertTrue(tools.waitForExistence(timeout: 5), app.debugDescription)
            let frame = tools.frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            XCTAssertTrue(app.buttons["browser.moreMenu.pageTools.back"].waitForExistence(timeout: 5), app.debugDescription)
        }
        func openFind() -> XCUIElement {
            openPageTools()
            tap(app.buttons["Find in Page"].firstMatch)
            let field = app.searchFields["find.searchField"]
            XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.buttons["browser.moreMenu.pageTools.back"].waitForNonExistence(timeout: 5), app.debugDescription)
            return field
        }
        let field = openFind()
        field.typeText("needle")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "system-find-native-panel"; shot.lifetime = .keepAlways; add(shot)
        let count = app.staticTexts["find.resultLabel"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        func assertVisibleMatch(_ index: Int, text: String) {
            let page = app.webViews.firstMatch
            let match = page.staticTexts[text].firstMatch
            let appBounds = app.frame
            let result = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard count.label == "\(index) of 3", match.exists else { return false }
                let visibleBounds = page.frame.intersection(appBounds)
                let matchFrame = match.frame
                let matchCenter = CGPoint(x: matchFrame.midX, y: matchFrame.midY)
                // With a floating iPad keyboard UIKit centers a narrow Find
                // bar at the top. A hit beside it can share its y coordinate.
                let bar = field.frame
                if bar.midY < appBounds.midY {
                    let controls = bar.union(self.app.buttons["find.doneButton"].frame)
                        .union(self.app.buttons["find.nextButton"].frame)
                        .union(self.app.buttons["find.previousButton"].frame)
                    guard !controls.contains(matchCenter) else { return false }
                } else if matchCenter.y >= bar.minY { return false }
                let keyboard = self.app.keyboards.firstMatch
                return visibleBounds.contains(matchCenter)
                    && (!keyboard.exists || !keyboard.frame.contains(matchCenter))
            }, object: nil)
            // The system Find navigator can dim the page and make its text
            // non-hittable while WebKit scrolls the selected match into view.
            XCTAssertEqual(XCTWaiter.wait(for: [result], timeout: 5), .completed, app.debugDescription)
        }
        assertVisibleMatch(1, text: "needle first")
        let next = app.buttons["find.nextButton"]
        let previous = app.buttons["find.previousButton"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertVisibleMatch(2, text: "NEEDLE second")
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        previous.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertVisibleMatch(1, text: "needle first")
        tap(app.buttons["find.doneButton"])
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let again = openFind()
        again.typeText("second")
        tap(app.buttons["find.doneButton"])
        XCTAssertTrue(again.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        openPageTools()
        tap(app.buttons["Page Zoom"].firstMatch)
        XCTAssertTrue(app.buttons["Zoom In"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testTabOverviewRecoversScreenshotAfterAppRestart() throws {
        try open("refined")
        XCTAssertTrue(app.webViews.staticTexts["Refined page"].firstMatch.waitForExistence(timeout: 20))
        tap(app.buttons["browser.tabs"])
        let preview = app.buttons.matching(identifier: "tabs.card.preview").matching(
            NSPredicate(format: "label BEGINSWITH %@", "Refined fixture,")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        preview.press(forDuration: 0.8)
        let pin = app.buttons["Pin Tab"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        pin.tap()
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "overview-saved-screenshot"; before.lifetime = .keepAlways; add(before)
        app.terminate(); app.launch()
        tap(tabOverviewButton)
        app.buttons["tabs.options"].tap()
        app.buttons["tabs.open-search"].tap()
        let filter = app.buttons["tabs.pin-filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        let pinned = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Pinned Tabs", "tabs.pin-filter")).firstMatch
        XCTAssertTrue(pinned.waitForExistence(timeout: 5))
        pinned.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        let after = XCTAttachment(screenshot: app.screenshot())
        after.name = "overview-restored-screenshot"; after.lifetime = .keepAlways; add(after)
        tap(preview)
        XCTAssertTrue(app.webViews.staticTexts["Refined page"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
    }

    func testSlowPageCoverSurvivesOverviewAndRestartBeforeLoadFinishes() throws {
        try open("cover-slow")
        XCTAssertTrue(app.webViews.links["Next page"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(fixture.hasPendingSlowResource)
        tap(app.buttons["browser.tabs"])
        let preview = app.buttons.matching(identifier: "tabs.card.preview").matching(
            NSPredicate(format: "label BEGINSWITH %@", fixture.coverTitle + ",")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        app.terminate(); app.launch()
        tap(tabOverviewButton)
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "A page that never finishes loading must retain its cover across restart")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "slow-loading-tab-cover-after-restart"; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    func testLiveDomainGroupsScrollBothWaysKeepDockFixedAndRememberView() throws {
        guard ProcessInfo.processInfo.environment["SOULO_LIVE_TAB_QA"] == "1" else {
            throw XCTSkip("Set SOULO_LIVE_TAB_QA=1 to verify tab groups with real websites")
        }
        let pages = [
            ("https://www.apple.com.cn/", "iPhone"), ("https://www.apple.com.cn/iphone/", "iPhone"),
            ("https://www.apple.com.cn/mac/", "Mac"), ("https://www.apple.com.cn/ipad/", "iPad"),
            ("https://github.com/", "GitHub"), ("https://www.swift.org/", "Swift"),
            ("https://www.baidu.com/", "百度"), ("https://www.wikipedia.org/", "Wikipedia")]
        func loadPage(_ index: Int) throws {
            try open(url: XCTUnwrap(URL(string: pages[index].0)))
            let content = app.webViews.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS[c] %@", pages[index].1)).firstMatch
            XCTAssertTrue(content.waitForExistence(timeout: 45), app.debugDescription)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "live-tab-page-\(index)"; screenshot.lifetime = .keepAlways; add(screenshot)
        }
        try loadPage(0)
        tap(app.buttons["browser.tabs"])
        if app.scrollViews["tabs.groups"].exists { tap(app.buttons["tabs.view-mode"]) }
        tap(app.buttons["tabs.options"])
        if app.buttons["Close Other Tabs"].firstMatch.exists {
            tap(app.buttons["Close Other Tabs"].firstMatch)
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap()
        }
        tap(app.buttons["tabs.done"])
        for index in 1..<pages.count {
            createBlankTab()
            try loadPage(index)
        }
        tap(app.buttons["browser.tabs"])
        let toggle = app.buttons["tabs.view-mode"]
        XCTAssertLessThan(toggle.frame.midX, app.buttons["tabs.browser_home"].frame.midX)
        tap(toggle)
        let groups = app.scrollViews["tabs.groups"]
        XCTAssertTrue(groups.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "Group by Domain")
        let dockFrame = app.buttons["tabs.done"].frame
        for _ in 0..<3 { groups.swipeDown() }
        let row = app.descendants(matching: .any).matching(identifier: "tabs.group-row.host:apple.com.cn").firstMatch
        XCTAssertTrue(row.isHittable, app.debugDescription)
        XCTAssertEqual(app.buttons["tabs.done"].frame.midY, dockFrame.midY, accuracy: 1)
        let lastCard = row.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "iPad")).firstMatch
        XCTAssertTrue(lastCard.isHittable, app.debugDescription)
        XCTAssertEqual(lastCard.identifier, "tabs.card.preview", "The live iPad page must have its own saved cover")
        lastCard.press(forDuration: 1)
        tap(app.buttons["Close Tab"].firstMatch)
        XCTAssertTrue(lastCard.waitForNonExistence(timeout: 5))
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "live-domain-groups-fixed-dock"; before.lifetime = .keepAlways; add(before)

        app.terminate(); app.launch()
        tap(app.buttons.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+,? Tabs")).firstMatch)
        XCTAssertTrue(groups.waitForExistence(timeout: 5), "The chosen overview layout survives reopening the app")
        for _ in 0..<3 { groups.swipeDown() }
        let restored = XCTAttachment(screenshot: app.screenshot())
        restored.name = "live-domain-groups-restored"; restored.lifetime = .keepAlways; add(restored)
        let first = row.buttons.matching(identifier: "tabs.card.preview").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "The Apple group must recover durable page covers")
        tap(first)
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20))
        tap(app.buttons["browser.tabs"])
        tap(toggle)
        XCTAssertTrue(groups.waitForNonExistence(timeout: 5))
        let carousel = XCTAttachment(screenshot: app.screenshot())
        carousel.name = "live-tabs-carousel-smaller-corners"; carousel.lifetime = .keepAlways; add(carousel)
        tap(app.buttons["tabs.done"])
    }

    func testFailedPageRetriesTheSameEncodedAddressAndBecomesInteractive() throws {
        let url = try XCTUnwrap(URL(string: root.absoluteString + "/retryable?query=%E4%B8%AD%E6%96%87%20notes&sort=newest#section%202"))
        try open(url: url)
        let address = app.staticTexts["browser.error.url"]
        guard address.waitForExistence(timeout: 20) else {
            XCTFail("The disconnected response must show a recoverable error: \(app.debugDescription)")
            return
        }
        XCTAssertEqual(address.label, url.absoluteString)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "browser.initial-loading").firstMatch.exists)
        let failed = XCTAttachment(screenshot: app.screenshot())
        failed.name = "local-error-preserves-encoded-address"; failed.lifetime = .keepAlways; add(failed)
        fixture.allowRecovery()
        let retry = app.buttons["browser.error.retry"]
        if !retry.isHittable { app.scrollViews.firstMatch.swipeUp() }
        tap(retry)
        let recovered = app.webViews.staticTexts["Recovered page"].firstMatch
        guard recovered.waitForExistence(timeout: 15) else {
            XCTFail("Retry must load the recovered response: \(app.debugDescription)")
            return
        }
        XCTAssertTrue(address.waitForNonExistence(timeout: 5))
        tap(app.webViews.buttons["Verify recovered page"].firstMatch)
        XCTAssertTrue(app.webViews.staticTexts["Recovered interaction works"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(fixture.recoveryRequests.count, 2)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(fixture.recoveryRequests.last, components.percentEncodedPath + "?" + (components.percentEncodedQuery ?? ""))
        let ready = XCTAttachment(screenshot: app.screenshot())
        ready.name = "local-error-retry-content-interactive"; ready.lifetime = .keepAlways; add(ready)
    }

    func testFailedPageShowsFullAddressCopiesAndRetries() throws {
        let url = try XCTUnwrap(URL(string: "https://dkluge.shop/library/articles/reading-notes?query=%E4%B8%AD%E6%96%87&section=browser#full-address"))
        try open(url: url)
        let address = app.staticTexts["browser.error.url"]
        XCTAssertTrue(address.waitForExistence(timeout: 45), app.debugDescription)
        XCTAssertEqual(address.label, url.absoluteString, "Show the entire address, including its path, query and fragment")
        let copy = app.buttons["browser.error.copy-url"]
        if !copy.isHittable { app.scrollViews.firstMatch.swipeUp() }
        tap(copy)
        XCTAssertEqual(copy.label, "Link Copied")
        let retry = app.buttons["browser.error.retry"]
        if !retry.isHittable { app.scrollViews.firstMatch.swipeUp() }
        tap(retry)
        XCTAssertTrue(address.waitForExistence(timeout: 45), app.debugDescription)
        if !copy.isHittable { app.scrollViews.firstMatch.swipeUp() }
        tap(copy)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "live-load-failure-full-url-copied"; image.lifetime = .keepAlways; add(image)
        XCTAssertTrue(app.buttons["browser.error.compatibility"].exists)
        tap(app.buttons["browser.tabs"])
        let failedCover = app.buttons.matching(identifier: "tabs.card.preview").matching(
            NSPredicate(format: "value == %@", "Active tab")).firstMatch
        XCTAssertTrue(failedCover.waitForExistence(timeout: 10), "A failed real URL needs a rendered error cover")
        tap(failedCover)
        let home = app.buttons["browser.error.home"]
        if !home.isHittable { app.scrollViews.firstMatch.swipeUp() }
        tap(home)
        XCTAssertTrue(app.buttons["home.menu"].waitForExistence(timeout: 10))
    }

    func testWholeGroupCloseRequiresConfirmationAndKeepsOtherGroups() throws {
        app.terminate()
        app.launchArguments += ["-tab_overview_grouped", "YES", "-soulo_primary_browser_window_id", UUID().uuidString]
        app.launch()
        try open("recent/1")
        XCTAssertTrue(app.webViews.staticTexts["Recent page 1"].firstMatch.waitForExistence(timeout: 20))
        tap(app.buttons["browser.tabs"])
        tap(app.buttons["tabs.options"])
        let closeOthers = app.buttons["Close Other Tabs"].firstMatch
        if closeOthers.exists { tap(closeOthers) }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap() }
        tap(app.buttons["tabs.done"])
        for number in 2...3 {
            createBlankTab()
            var url = try XCTUnwrap(URLComponents(url: root, resolvingAgainstBaseURL: false))
            url.host = "localhost"; url.path = "/recent/\(number)"
            try open(url: XCTUnwrap(url.url))
            XCTAssertTrue(app.webViews.staticTexts["Recent page \(number)"].firstMatch.waitForExistence(timeout: 20))
        }
        tap(app.buttons["browser.tabs"])
        let groupOptions = app.buttons["tabs.group.options.host:localhost"].firstMatch
        let closeGroup = app.buttons["tabs.group.close.host:localhost"].firstMatch
        XCTAssertFalse(closeGroup.exists)
        tap(groupOptions)
        tap(closeGroup)
        let dialog = app.sheets.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(dialog.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "localhost")).firstMatch.exists)
        let confirmation = XCTAttachment(screenshot: app.screenshot())
        confirmation.name = "whole-group-close-confirmation"; confirmation.lifetime = .keepAlways; add(confirmation)
        let cancel = dialog.buttons["Cancel"].firstMatch
        if cancel.exists { tap(cancel) }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.7)).tap() }
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
        let target = app.descendants(matching: .any).matching(identifier: "tabs.group.host:localhost").firstMatch
        let other = app.descendants(matching: .any).matching(identifier: "tabs.group.host:127.0.0.1").firstMatch
        XCTAssertTrue(target.exists && other.exists, "Cancel must keep both groups")
        tap(groupOptions)
        tap(closeGroup)
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        tap(dialog.buttons["Close Group"].firstMatch)
        XCTAssertTrue(target.waitForNonExistence(timeout: 5))
        XCTAssertTrue(other.exists, "Closing a group must preserve the other website")
        let remaining = XCTAttachment(screenshot: app.screenshot())
        remaining.name = "whole-group-close-preserves-other-site"; remaining.lifetime = .keepAlways; add(remaining)
        tap(app.buttons["tabs.done"])
        XCTAssertTrue(app.webViews.staticTexts["Recent page 1"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(["1 Tab", "1 Tabs"].contains(app.buttons["browser.tabs"].label))
    }

    func testGroupedOverviewStartsAtTopUsesRecentTabsAndKeepsOrderAfterRestart() throws {
        app.terminate()
        app.launchArguments += ["-tab_overview_grouped", "YES"]
        app.launch()
        let hosts = ["127.0.0.1", "localhost", "127.0.0.1", "localhost", "localhost", "localhost"]
        func load(_ number: Int) throws {
            var url = try XCTUnwrap(URLComponents(url: root, resolvingAgainstBaseURL: false))
            url.host = hosts[number - 1]; url.path = "/recent/\(number)"
            let page = try XCTUnwrap(url.url)
            if number == 1 {
                try open(url: page)
            } else {
                // Open subsequent pages from the running blank tab. Shortcut launches
                // can restart the simulator app in the middle of this scrolling scenario.
                let field = app.textFields["search.query"].firstMatch
                tap(field)
                field.typeText(page.absoluteString + "\n")
            }
            XCTAssertTrue(app.webViews.staticTexts["Recent page \(number)"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        }
        try load(1)
        tap(app.buttons["browser.tabs"])
        tap(app.buttons["tabs.options"])
        let closeOthers = app.buttons["Close Other Tabs"].firstMatch
        if closeOthers.exists { tap(closeOthers) }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap() }
        tap(app.buttons["tabs.done"])
        // Older blank tabs provide real vertical overflow in portrait without
        // depending on rotation support or extra loopback aliases.
        for _ in 0..<6 {
            createBlankTab()
        }
        for number in 2...6 {
            createBlankTab()
            try load(number)
        }
        func checkTop(_ first: Int, _ second: Int) {
            let header = app.descendants(matching: .any).matching(identifier: "tabs.group.host:localhost").firstMatch
            XCTAssertTrue(header.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertLessThan(header.frame.minY, app.frame.height * 0.25, "The most recently used group starts at the top")
            let row = app.descendants(matching: .any).matching(identifier: "tabs.group-row.host:localhost").firstMatch
            let firstCard = row.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Recent page \(first),")).firstMatch
            let secondCard = row.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Recent page \(second),")).firstMatch
            XCTAssertTrue(firstCard.isHittable && secondCard.isHittable, app.debugDescription)
            XCTAssertLessThan(firstCard.frame.minX, secondCard.frame.minX, "Tabs inside a group follow recent use")
            let wrapped = row.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Recent page 2,")).firstMatch
            XCTAssertTrue(wrapped.isHittable, app.debugDescription)
            XCTAssertGreaterThan(wrapped.frame.minY, firstCard.frame.maxY, "The fourth tab wraps onto the next row")
            XCTAssertEqual(wrapped.frame.minX, firstCard.frame.minX, accuracy: 2)
        }
        tap(app.buttons["browser.tabs"])
        checkTop(6, 5)
        let topGroup = app.descendants(matching: .any).matching(identifier: "tabs.group.host:localhost").firstMatch
        let dockY = app.buttons["tabs.done"].frame.midY
        let groups = app.scrollViews["tabs.groups"]
        @discardableResult
        func dragInsideCard(verticalDistance: CGFloat, horizontalDrift: CGFloat,
            velocity: XCUIGestureVelocity = .slow, hold: TimeInterval = 0.2) -> (card: XCUIElement, y: CGFloat)? {
            let viewport = groups.frame.intersection(CGRect(x: app.frame.minX, y: groups.frame.minY + 8,
                width: app.frame.width, height: max(0, dockY - 44 - groups.frame.minY - 8)))
            let cards = groups.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tabs.card.")).allElementsBoundByIndex
            var target: CGRect?
            var targetCard: XCUIElement?
            var largestArea: CGFloat = 0
            for card in cards {
                let visibleFrame = card.frame.intersection(viewport)
                guard !visibleFrame.isNull, visibleFrame.width > 40, visibleFrame.height > 35 else { continue }
                let area = visibleFrame.width * visibleFrame.height
                if area > largestArea { target = visibleFrame; targetCard = card; largestArea = area }
            }
            guard let target, let targetCard else { XCTFail("A visible card is required for the scroll gesture"); return nil }
            let originalY = targetCard.frame.minY
            // Visible element indices change when LazyVStack recycles rows.
            // Keep the same card identity for the post-scroll assertion.
            let stableCard = groups.buttons.matching(NSPredicate(format: "label == %@", targetCard.label)).firstMatch
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: target.midX - app.frame.minX, dy: target.midY - app.frame.minY))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: horizontalDrift, dy: verticalDistance)),
                withVelocity: velocity, thenHoldForDuration: hold)
            return (stableCard, originalY)
        }
        // Begin on card content, including a small diagonal drift, rather than
        // on empty list spacing where the card recognizer never participates.
        for drift in [CGFloat(-14), 12, -6] {
            let topY = topGroup.frame.minY
            dragInsideCard(verticalDistance: -115, horizontalDrift: drift)
            XCTAssertTrue(groups.exists)
            XCTAssertTrue(!topGroup.isHittable || topGroup.frame.minY < topY - 20,
                "Upward drags starting on cards must scroll even with horizontal drift")
            XCTAssertEqual(app.buttons["tabs.done"].frame.midY, dockY, accuracy: 1)
            if let moved = dragInsideCard(verticalDistance: 150, horizontalDrift: -drift) {
                XCTAssertTrue(groups.exists)
                XCTAssertTrue(!moved.card.exists || !moved.card.isHittable || moved.card.frame.minY > moved.y + 20,
                    "Downward card drags must move the list toward its top")
            }
            tap(app.buttons["tabs.done"])
            XCTAssertEqual(app.buttons["browser.tabs"].label, "12 Tabs", "Vertical drags must not delete tabs")
            tap(app.buttons["browser.tabs"])
            checkTop(6, 5)
        }
        // Fast flicks may coast much farther than the finger. Check direction,
        // then reopen to verify the top position separately from deceleration.
        if let moved = dragInsideCard(verticalDistance: -115, horizontalDrift: 10, velocity: .fast, hold: 0) {
            XCTAssertTrue(groups.exists)
            XCTAssertTrue(!moved.card.exists || !moved.card.isHittable || moved.card.frame.minY < moved.y - 20)
        }
        if let moved = dragInsideCard(verticalDistance: 150, horizontalDrift: -10, velocity: .fast, hold: 0) {
            XCTAssertTrue(groups.exists)
            XCTAssertTrue(!moved.card.exists || !moved.card.isHittable || moved.card.frame.minY > moved.y + 20)
        }
        tap(app.buttons["tabs.done"])
        XCTAssertEqual(app.buttons["browser.tabs"].label, "12 Tabs", "Fast flicks must not delete tabs")
        tap(app.buttons["browser.tabs"])
        checkTop(6, 5)
        let fifth = app.descendants(matching: .any).matching(identifier: "tabs.group-row.host:localhost").firstMatch.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Recent page 5,")).firstMatch
        tap(fifth)
        XCTAssertTrue(app.webViews.staticTexts["Recent page 5"].firstMatch.waitForExistence(timeout: 10), "Selecting a reordered card must open the correct tab")
        app.terminate(); app.launch()
        tap(app.buttons.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+,? Tabs")).firstMatch)
        checkTop(5, 6)
        let firstPage = app.descendants(matching: .any).matching(identifier: "tabs.group-row.host:127.0.0.1").firstMatch.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Recent page 1,")).firstMatch
        tap(firstPage)
        XCTAssertTrue(app.webViews.staticTexts["Recent page 1"].firstMatch.waitForExistence(timeout: 10))
        tap(app.buttons["browser.tabs"])
        let currentCard = app.descendants(matching: .any).matching(identifier: "tabs.group-row.host:127.0.0.1").firstMatch.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Recent page 1,")).firstMatch
        currentCard.swipeLeft()
        XCTAssertTrue(currentCard.waitForNonExistence(timeout: 5), "Left swipe closes only this grouped card")
        let remainingGroup = app.descendants(matching: .any).matching(identifier: "tabs.group.host:127.0.0.1").firstMatch
        let otherGroup = app.descendants(matching: .any).matching(identifier: "tabs.group.host:localhost").firstMatch
        XCTAssertTrue(remainingGroup.exists && otherGroup.exists)
        XCTAssertLessThan(remainingGroup.frame.minY, otherGroup.frame.minY, "Closing the newest card must not move the rest of its group")
        tap(app.buttons["tabs.done"])
        XCTAssertEqual(app.buttons["browser.tabs"].label, "11 Tabs", "Left swipe closes exactly one card")
        XCTAssertTrue(app.webViews.staticTexts["Recent page 5"].firstMatch.waitForExistence(timeout: 10), "Closing the current card returns to the most recently used remaining page")
        tap(app.buttons["browser.tabs"])
        checkTop(5, 6)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "recent-domain-groups-restored-at-top"; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    func testManyTabsUseBoundedPreviewsAndScrubberWithoutLoadingUntilSelection() throws {
        try open("refined")
        XCTAssertTrue(app.webViews.staticTexts["Refined page"].firstMatch.waitForExistence(timeout: 20))
        tap(app.buttons["browser.tabs"])
        tap(app.buttons["tabs.options"])
        let closeOthers = app.buttons["Close Other Tabs"].firstMatch
        if closeOthers.exists {
            tap(closeOthers)
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap()
        }
        XCTAssertTrue(app.popovers.firstMatch.waitForNonExistence(timeout: 5))
        tap(app.buttons["tabs.done"])
        for _ in 0..<25 {
            createBlankTab()
        }
        XCTAssertTrue(tabOverviewButton.label.hasPrefix("26 "), app.debugDescription)
        tap(tabOverviewButton)
        if app.scrollViews["tabs.groups"].exists { tap(app.buttons["tabs.view-mode"]) }
        let scrubber = app.sliders["tabs.position"]
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5), app.debugDescription)
        scrubber.adjust(toNormalizedSliderPosition: 1)
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Refined fixture,")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(scrubber.frame.intersects(card.frame), "Position control must remain below the preview card")
        XCTAssertFalse(card.isSelected, "Browsing a preview must not mark the background page as the active tab")
        XCTAssertFalse(app.webViews.staticTexts["Refined page"].firstMatch.exists,
            "Scrubbing previews must not activate or load the background page")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "many-tabs-bounded-previews-and-position"; screenshot.lifetime = .keepAlways; add(screenshot)
        tap(card)
        XCTAssertTrue(app.webViews.staticTexts["Refined page"].firstMatch.waitForExistence(timeout: 10))
    }

    func testHomeSearchCreatesTabAndAddressSearchKeepsIt() throws {
        app.terminate()
        app.launchArguments += ["-is_incognito", "YES", "-show_top_tab_bar", "YES", "-show_top_search_bar", "YES"]
        app.launch()

        let homeField = app.textFields["Private search or enter URL"].firstMatch
        tap(homeField)
        homeField.typeText(root.appendingPathComponent("slow").absoluteString + "\n")
        XCTAssertTrue(app.webViews.links["Next page"].firstMatch.waitForExistence(timeout: 20))
        let tabs = app.buttons["browser.tabs"]
        XCTAssertEqual(tabs.label, "1 Tabs", "The initial empty tab should be reused")

        tap(app.buttons["Home Screen"].firstMatch)
        tap(homeField)
        homeField.typeText(root.appendingPathComponent("second").absoluteString + "\n")
        XCTAssertTrue(app.webViews.staticTexts["Second page"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(tabs.label, "2 Tabs", "Searching from Home should preserve the original tab")
        XCTAssertFalse(app.textFields["search.query"].exists, "The retired preference must not restore the top search box")

        tap(app.buttons["Edit Address or Search"].firstMatch)
        let address = app.textFields["addressEditor.query"].firstMatch
        tap(app.buttons["addressEditor.clearQuery"])
        tap(address)
        address.typeText(root.appendingPathComponent("refined").absoluteString + "\n")
        XCTAssertTrue(app.webViews.staticTexts["Refined page"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(tabs.label, "2 Tabs", "Address searches should stay in the active tab")

        tap(app.buttons[fixture.pageTitle + ", tab 1 of 2"])
        XCTAssertTrue(app.webViews.links["Next page"].firstMatch.waitForExistence(timeout: 10))
    }
}

private final class ToolbarHTTPFixture: @unchecked Sendable {
    let pageTitle = "Toolbar fixture \(UUID().uuidString.prefix(8))"
    let coverTitle = "Slow cover fixture \(UUID().uuidString.prefix(8))"
    private let listener: NWListener
    private let queue = DispatchQueue(label: "soulo.toolbar.ui-fixture")
    private var connections: [NWConnection] = []
    private var slowRequests = 0
    private var completedSlowRequests = 0
    private var refreshCount = 0
    var refreshRequests: Int { queue.sync { refreshCount } }
    private var scriptCount = 0
    var scriptRequests: Int { queue.sync { scriptCount } }
    private var recoveryEnabled = false
    private var receivedRecoveryTargets: [String] = []
    var hasPendingSlowResource: Bool { queue.sync { slowRequests > completedSlowRequests } }
    var recoveryRequests: [String] { queue.sync { receivedRecoveryTargets } }

    func allowRecovery() { queue.sync { recoveryEnabled = true } }

    init() throws { listener = try NWListener(using: .tcp, on: .any) }

    func start() throws -> URL {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.connections.append(connection)
            connection.start(queue: self.queue)
            self.receiveRequestTarget(on: connection) { [weak self] path in
                guard let self else { connection.cancel(); return }
                if path.hasPrefix("/retryable?") {
                    self.receivedRecoveryTargets.append(path)
                    if !self.recoveryEnabled { connection.cancel(); return }
                }
                if path == "/disconnect" { connection.cancel(); return }
                let body: String
                if path == "/slow.js" { body = "window.slowResourceFinished=true;" }
                else if path == "/reload-cache" {
                    self.refreshCount += 1
                    body = """
                    <!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>
                    <body style='min-height:200vh'><h1 id='revision'></h1>
                    <script src='/cached.js'></script>
                    <script>document.getElementById('revision').textContent='Page \(self.refreshCount) script '+window.scriptRevision;</script>
                    """
                }
                else if path == "/cached.js" {
                    self.scriptCount += 1
                    body = "window.scriptRevision=\(self.scriptCount);"
                }
                else if path.hasPrefix("/retryable?") { body = """
                    <meta name='viewport' content='width=device-width,initial-scale=1'><title>Recovered page</title>
                    <body style='font:22px system-ui;padding:24px'><h1>Recovered page</h1>
                    <button style='font:22px system-ui;padding:16px' onclick="document.getElementById('status').textContent='Recovered interaction works'">Verify recovered page</button>
                    <p id='status'>Ready</p></body>
                    """ }
                else if path == "/second" { body = "<html><body><p>Second page</p></body></html>" }
                else if path == "/pull-refresh" || path == "/pull-refresh-fixed" {
                    self.refreshCount += 1
                    let header = path == "/pull-refresh-fixed" ? "position:fixed;top:0" : ""
                    body = """
                    <!doctype html><meta name='viewport' content='width=device-width,initial-scale=1,viewport-fit=cover'>
                    <style>
                      body { margin:0; min-height:250vh; background:linear-gradient(#eef,#779) }
                      header { width:100%; line-height:60px; background:#def; \(header) }
                    </style>
                    <header>Refresh revision \(self.refreshCount)</header>
                    """
                }
                else if path == "/toolbar-glass" {
                    body = """
                    <!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>
                    <style>
                        body { min-height: 100vh; margin: 0; background: linear-gradient(145deg, #922c59 20%, #23375d 52%, #078d99 82%); color: white; }
                        h1 { margin: 0; padding: 24px; font: 20px system-ui; }
                    </style>
                    <h1>Toolbar glass fixture</h1>
                    <video preload='none' src='/unused-video.mp4' hidden></video>
                    """
                }
                else if path == "/toolbar-history-first" {
                    body = "<title>History first</title><h1>History first</h1><a href='/toolbar-history-second'>Next history page</a>"
                }
                else if path == "/toolbar-history-second" {
                    body = "<title>History second</title><h1>History second</h1><a href='/toolbar-history-last'>Last history page</a>"
                }
                else if path == "/toolbar-history-last" { body = "<title>History last</title><h1>History last</h1>" }
                else if ["/fixed-bottom-control", "/nested-scroll-control", "/fixed-banner"].contains(path) { body = """
                    <!doctype html><meta name='viewport' content='width=device-width,initial-scale=1,viewport-fit=cover'>
                    <style>
                      body{margin:0;font:20px system-ui;background:#10181e;color:white}
                      main h1{min-height:4000px;margin:0}
                      \(path == "/nested-scroll-control" ? "html,body{overflow:hidden;height:100%} main{height:100dvh;overflow-y:auto}" : "")
                      aside{position:fixed;top:0;left:0;width:100%;height:100vh;pointer-events:none}
                      \(path == "/fixed-banner" ? "body{background:transparent} main{background:#10181e} aside{top:auto;bottom:0;height:44px} button{background:#10181e;color:white}" : "")
                      button{position:absolute;bottom:0;left:0;width:100%;height:44px;pointer-events:auto}
                    </style>
                    <main><h1>Scrollable page</h1></main>
                    <aside><button type='button' onclick="this.textContent='Page control tapped'">Bottom page control</button></aside>
                    """ }
                else if path == "/interactive-source" { body = """
                    <meta name='viewport' content='width=device-width,initial-scale=1'>
                    <h1>Search results</h1><a href='/never-commits' style='font:24px system-ui'>Open slow result</a>
                    <div style='height:750px'>More results</div>
                    <button style='font:24px system-ui' onclick="document.getElementById('status').textContent='Still responsive'">Check response</button>
                    <p id='status'>Ready</p><a href='/second' style='font:24px system-ui'>Open another result</a>
                    <div style='height:1600px'>More results below</div>
                    """ }
                else if path == "/preview-first" { body = "<html><head><meta name='viewport' content='width=device-width,initial-scale=1'></head><body style='background:#edf5ff;color:#163050;font:24px system-ui;padding:28px'><h1>Keep this page visible</h1><a href='/blocked'>Open slow page</a></body></html>" }
                else if path == "/swipe-article" { body = "<meta name='viewport' content='width=device-width'><title>Article</title><h1>Second page</h1>" }
                else if path.hasPrefix("/swipe-list") {
                    self.refreshCount += 1
                    let reload = path.hasSuffix("-reload")
                    var onReturn = reload && self.refreshCount == 1 ? "addEventListener('pageshow',e=>{if(e.persisted) location.reload()})" : ""
                    if path.hasSuffix("-frame") {
                        onReturn = """
                        addEventListener('pageshow', e => {
                            if (!e.persisted) return;
                            const frame = document.createElement('iframe');
                            frame.src = '/blocked';
                            document.body.appendChild(frame);
                        });
                        """
                    }
                    let script = path.hasSuffix("-pending") || (reload && self.refreshCount > 1) ? "<script async src='/slow.js'></script>" : ""
                    body = """
                    <!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>
                    <title>Article list</title><body style='height:4200px;font:24px system-ui;margin:0'>
                    <p style='position:fixed;top:30%;left:12px' id='status'>Page still</p>
                    <a style='position:absolute;top:50%;left:12px' href='/swipe-article'>Read article</a>
                    <script>
                    \(onReturn)
                    addEventListener('scroll',()=>{if(scrollY>80)document.querySelector('#status').textContent='Page scrolled'});
                    </script>\(script)
                    </body>
                    """
                }
                else if path == "/auto-video-list" {
                    body = "<meta name='viewport' content='width=device-width'><a href='/auto-video?vid=one' style='font:24px system-ui'>Watch episode</a>"
                }
                else if path.hasPrefix("/auto-video?") { body = """
                    <meta name='viewport' content='width=device-width'><body><h1>Loading episode</h1><script>
                    setTimeout(() => {
                        history.pushState({}, '', '?vid=one&cid=series');
                        const app = new URL('/launch', location.href);
                        app.searchParams.set('msite_auto', '1');
                        app.searchParams.set('return_url', location.href);
                        location.assign(app.href);
                        setTimeout(() => document.querySelector('h1').textContent = 'Episode ready', 300);
                    }, 400);
                    </script>
                    """ }
                else if path == "/history-list" { body = "<meta name='viewport' content='width=device-width,initial-scale=1'><h1>Video list</h1><a href='/history-player' style='font:24px system-ui'>Watch video</a>" }
                else if path == "/history-player" { body = "<meta name='viewport' content='width=device-width,initial-scale=1'><h1>Video player</h1><iframe src='/history-frame-one' style='width:90%;height:200px'></iframe>" }
                else if path == "/history-frame-one" { body = "<a href='/history-frame-two' style='font:24px system-ui'>Load player</a>" }
                else if path == "/history-frame-two" { body = """
                    <a href='/history-frame-three' style='font:24px system-ui'>Start video</a>
                    <script>addEventListener('pageshow',()=>{
                      const frame=document.createElement('iframe');frame.src='/history-frame-warmup';document.body.append(frame);
                    });</script>
                    """ }
                else if path == "/history-frame-three" { body = "<h2>Player ready</h2>" }
                else if path == "/history-frame-warmup" { body = "<body></body>" }
                else if path == "/history-error-state" { body = """
                    <meta name='viewport' content='width=device-width,initial-scale=1'><h1>History page</h1>
                    <button onclick="history.pushState({panel:true},'',location.href);statusText.textContent='Panel opened'" style='font:24px system-ui'>Open panel</button>
                    <p id='statusText'>Panel closed</p><a href='/disconnect' style='font:24px system-ui'>Unavailable page</a>
                    <script>addEventListener('popstate',()=>statusText.textContent=history.state?.panel?'Panel opened':'Panel closed')</script>
                    """ }
                else if path == "/forms" { body = """
                    <!doctype html><html><head><title>Input focus fixture</title><meta name="viewport" content="width=device-width,initial-scale=1">
                    <style>body{font:18px system-ui;margin:24px}label{display:block;margin:16px 0}input,textarea{display:block;box-sizing:border-box;width:100%;padding:12px;font:18px system-ui}textarea{height:90px}</style></head>
                    <body><h1>Web page inputs</h1><label>Page text input<input id="text" aria-label="Page text input"></label>
                    <label>Page notes<textarea id="notes" aria-label="Page notes"></textarea></label><p id="focus">No field focused</p>
                    <script>document.addEventListener('focusin',e=>document.getElementById('focus').textContent='Focused: '+e.target.id);
                    document.addEventListener('focusout',()=>document.getElementById('focus').textContent='No field focused');</script></body></html>
                    """ }
                else if path.hasPrefix("/recent/"), let number = Int(path.split(separator: "/").last ?? "") {
                    body = "<html><head><title>Recent page \(number)</title><meta name='viewport' content='width=device-width,initial-scale=1'></head><body style='font:24px system-ui;background:#eee9fa'><h1>Recent page \(number)</h1><p>Saved page preview for recent tab ordering.</p></body></html>"
                }
                else if path == "/refined" { body = """
                    <html><head><title>Refined fixture</title><meta name="viewport" content="width=device-width, initial-scale=1">
                    <style>body{margin:0;background:#eee9fa;font:18px -apple-system;color:#312050}header{background:#6950a1;color:white;padding:48px 28px}h1{font-size:32px}article{margin:24px;padding:24px;border-radius:20px;background:white;line-height:1.6}</style></head>
                    <body><header><h1>Refined page</h1><p>Saved tab preview</p></header><article>This page remains recognizable after WebKit is released and the app restarts.</article></body></html>
                    """ }
                else if path == "/find" {
                    body = """
                    <html><head><meta name="viewport" content="width=device-width, initial-scale=1"><title>Find fixture</title></head>
                    <body style="font:24px system-ui">
                    <p>needle first</p><div style="height:1000px"></div>
                    <p>NEEDLE second</p><div style="height:1000px"></div><p>needle third</p>
                    <p style="display:none">needle hidden</p><script>window.find = undefined;</script>
                    </body></html>
                    """
                }
                else {
                    let script = path == "/blocked" ? "<script src='/slow.js'></script>" : "<script async src='/slow.js'></script>"
                    let title = path == "/cover-slow" ? self.coverTitle : self.pageTitle
                    body = "<html><head><title>\(title)</title>\(script)</head><body style='font:20px system-ui'><p>Interactive page</p><a href='/second'>Next page</a></body></html>"
                }
                let bytes = Data(body.utf8)
                let type = path == "/slow.js" || path == "/cached.js" ? "application/javascript" : "text/html; charset=utf-8"
                let cache = path == "/cached.js" ? "public, max-age=86400" : "no-store"
                var response = Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\nCache-Control: \(cache)\r\nConnection: close\r\n\r\n".utf8)
                response.append(bytes)
                let send = {
                    connection.send(content: response, contentContext: .finalMessage,
                        completion: .contentProcessed { error in if error != nil { connection.cancel() } })
                }
                if path == "/slow.js" || path == "/never-commits" {
                    self.slowRequests += 1
                    self.queue.asyncAfter(deadline: .now() + 180) { [weak self] in
                        self?.completedSlowRequests += 1
                        send()
                    }
                }
                else { send() }
            }
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port else {
            throw NSError(domain: "ToolbarHTTPFixture", code: 1)
        }
        return URL(string: "http://127.0.0.1:\(port.rawValue)")!
    }

    private func receiveRequestTarget(on connection: NWConnection, buffered: Data = Data(),
                                      completion: @escaping @Sendable (String) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536 - buffered.count) { [weak self] data, _, done, error in
            guard let self else { connection.cancel(); return }
            var bytes = buffered
            if let data { bytes.append(data) }
            guard let headerEnd = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                if done || error != nil || bytes.count == 65536 {
                    connection.cancel()
                } else {
                    self.receiveRequestTarget(on: connection, buffered: bytes, completion: completion)
                }
                return
            }
            let header = String(decoding: bytes[..<headerEnd.lowerBound], as: UTF8.self)
            let requestLine = header.components(separatedBy: "\r\n")[0].split(separator: " ")
            guard requestLine.count == 3 else { connection.cancel(); return }
            completion(String(requestLine[1]))
        }
    }

    func stop() {
        queue.sync { connections.forEach { $0.cancel() }; connections.removeAll(); listener.cancel() }
    }
}
