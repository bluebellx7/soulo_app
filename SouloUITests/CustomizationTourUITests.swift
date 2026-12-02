import XCTest

/// Captures the Customization and App Icon screens for design review.
@MainActor
final class CustomizationTourUITests: XCTestCase {
    func testCaptureCustomizationScreens() {
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "zh-Hans", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            "-home_toolbar_actions", "(settings)", "-restore_last_page_on_launch", "NO", "-icloud_sync_enabled", "NO",
            "-wallpaper_source", "gradient", "-review.requestedOnce", "YES"]
        app.launch()
        defer { app.terminate() }
        func shot(_ name: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
        let settings = app.buttons["home.toolbar.0"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15)); settings.tap()

        let entry = app.buttons["settings.customization"]
        for _ in 0..<4 where !entry.isHittable { app.swipeUp() }
        entry.tap()
        XCTAssertTrue(app.buttons["customization.module.home"].waitForExistence(timeout: 8))
        shot("01-overview")

        let iconEntry = app.buttons["customization.app-icon"]
        for _ in 0..<4 where !iconEntry.isHittable { app.swipeUp() }
        if iconEntry.waitForExistence(timeout: 5) {
            iconEntry.tap()
            Thread.sleep(forTimeInterval: 1)
            shot("00-app-icon")
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        for module in ["home", "newTab", "widget", "platform", "script", "webExtension"] {
            let button = app.buttons["customization.module." + module]
            button.tap()
            Thread.sleep(forTimeInterval: 2.0)
            shot("10-" + module)
            app.scrollViews.firstMatch.swipeUp(); Thread.sleep(forTimeInterval: 0.4); shot("11-" + module + "-bottom")
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists { back.tap() }
            if !app.buttons["customization.module.home"].waitForExistence(timeout: 4) {
                shot("99-stuck-after-" + module)
                return
            }
        }
    }
}
