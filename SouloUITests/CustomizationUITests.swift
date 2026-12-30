import XCTest
import UIKit

@MainActor
final class CustomizationUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US",
                               "-home_toolbar_actions", "(settings,newTab)", "-restore_last_page_on_launch", "NO",
                               "-icloud_sync_enabled", "NO", "-wallpaper_source", "gradient",
                               "-last_selected_region", "international", "-last_selected_group_id", ""]
        app.launchEnvironment["SOULO_BROWSER_TRACE"] = "1"
        app.launch()
    }

    override func tearDownWithError() throws { app.terminate() }

    func testDefaultHomePublicationCapturesRenderedPreview() {
        openCustomization()
        openModule("home")
        let example = app.buttons["customization.example"]
        if !example.isSelected { example.tap() }
        XCTAssertTrue(app.webViews.staticTexts["Search anytime, anywhere."].firstMatch.waitForExistence(timeout: 10))
        let publish = app.buttons["customization.publish"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: publish)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed)
        publish.tap()
        XCTAssertTrue(app.descendants(matching: .any)["market.publish.preview-image"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        capture("Default home publishing preview")
    }

    func testHomeSourceCanBeSharedAsAFileFromBothEditors() {
        openCustomization()
        openModule("home")
        let example = app.buttons["customization.example"]
        if !example.isSelected { example.tap() }
        app.buttons["customization.tools.more"].tap()
        app.buttons["customization.source.share"].tap()
        verifyAndCloseSourceShareSheet()

        app.buttons["customization.source.expand"].tap()
        app.buttons["customization.source.fullscreen-share"].tap()
        verifyAndCloseSourceShareSheet()
        XCTAssertTrue(app.textViews["customization.source.fullscreen"].exists)
    }

    private func verifyAndCloseSourceShareSheet() {
        let activity = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(activity.waitForExistence(timeout: 10), app.debugDescription)
        let file = activity.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "soulo-home")).firstMatch
        let showsFile = file.waitForExistence(timeout: 5)
        capture("Source file share sheet")
        XCTAssertTrue(showsFile, app.debugDescription)
        let close = app.descendants(matching: .any)["header.closeButton"].firstMatch
        if close.exists && close.isHittable {
            close.tap()
        } else {
            let start = activity.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(activity.waitForNonExistence(timeout: 8))
    }

    func testHomeExampleDraftApplyAndRestore() throws {
        openCustomization()
        capture("Customization modules")
        openModule("home")
        let example = app.buttons["customization.example"]
        let startedWithExample = example.isSelected
        if !startedWithExample { example.tap() }
        XCTAssertTrue(example.isSelected)
        example.tap()
        XCTAssertFalse(example.isSelected)
        if startedWithExample { XCTAssertFalse(app.buttons["customization.apply"].isEnabled) }
        example.tap()
        XCTAssertTrue(app.webViews.staticTexts["Search anytime, anywhere."].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        capture("Home editor preview")
        app.buttons["Full-screen preview"].firstMatch.tap()
        let closePreview = app.navigationBars["Home Screen"].buttons["Done"].firstMatch
        XCTAssertTrue(closePreview.waitForExistence(timeout: 8))
        let wallpaperButtons = app.webViews.buttons.matching(NSPredicate(format: "label == %@", "Wallpaper"))
        let viewportBottom = app.frame.maxY
        let previewReady = NSPredicate { _, _ in
            wallpaperButtons.allElementsBoundByIndex.contains { $0.frame.midY > viewportBottom - 155 }
        }
        expectation(for: previewReady, evaluatedWith: nil)
        waitForExpectations(timeout: 8)
        let fullWebView = try XCTUnwrap(app.webViews.allElementsBoundByIndex.last)
        let fullWallpaper = try XCTUnwrap(wallpaperButtons.allElementsBoundByIndex.last)
        let originalWidth = fullWallpaper.frame.width
        fullWebView.pinch(withScale: 1.8, velocity: 1)
        XCTAssertEqual(fullWallpaper.frame.width, originalWidth, accuracy: 1)
        capture("Full-screen wallpaper preview")
        let first = app.screenshot()
        app.buttons["customization.preview.wallpaper"].tap()
        let solid = app.buttons["wallpaper.source.solid"]
        XCTAssertTrue(app.navigationBars["Wallpaper"].waitForExistence(timeout: 5), app.debugDescription)
        let sources = app.scrollViews["wallpaper.sources"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 5))
        if !solid.exists || solid.frame.midX >= sources.frame.maxX { sources.swipeLeft() }
        solid.tap()
        XCTAssertTrue(solid.isSelected)
        app.navigationBars["Wallpaper"].buttons["Done"].tap()
        XCTAssertTrue(app.webViews.buttons["Wallpaper"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertNotEqual(first.pngRepresentation, app.screenshot().pngRepresentation)
        capture("Full-screen preview after changing wallpaper")
        closePreview.tap()
        app.buttons["customization.editor.menu"].tap()
        app.buttons["customization.save-draft"].tap()
        app.buttons["customization.editor.menu"].tap()
        let savedDraft = app.buttons["customization.open-draft"]
        XCTAssertTrue(savedDraft.waitForExistence(timeout: 5), app.debugDescription)
        savedDraft.tap()
        XCTAssertTrue(app.webViews.staticTexts["Search anytime, anywhere."].firstMatch.waitForExistence(timeout: 8))
        app.buttons["customization.apply"].tap()
        back()
        back()
        app.navigationBars.buttons["Done"].firstMatch.tap()
        let subtitle = app.buttons["home.heading.subtitle"]
        XCTAssertTrue(subtitle.waitForExistence(timeout: 8), app.debugDescription)
        subtitle.tap()
        XCTAssertTrue(app.textFields["home-toolbar.heading.input"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["home-toolbar.heading.cancel"].tap()
        let search = app.textFields["search.query"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThanOrEqual(search.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(search.frame.maxX, app.frame.maxX)
        app.buttons["search.actions"].tap()
        let scan = app.buttons["search.scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(scan.frame.minY, search.frame.midY)
        capture("Custom home search menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18)).tap()
        XCTAssertTrue(app.buttons["search.scan"].waitForNonExistence(timeout: 5))

        search.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        search.typeText("Soulo")
        let platformGroups = app.buttons["browser.platformGroupPicker"]
        XCTAssertTrue(platformGroups.waitForExistence(timeout: 5), app.debugDescription)
        let platformContent = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ OR label == %@", "browser.platform.", "No platforms yet")).firstMatch
        XCTAssertTrue(platformContent.waitForExistence(timeout: 5), app.debugDescription)
        capture("Custom home platform panel")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.015, dy: 0.16)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(platformGroups.waitForNonExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Soulo")
        app.buttons["search.clear"].tap()
        let wallpaper = app.webViews.buttons["Wallpaper"].firstMatch
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 5), app.debugDescription)
        wallpaper.tap()
        XCTAssertTrue(app.navigationBars["Wallpaper"].waitForExistence(timeout: 5), app.debugDescription)
        app.navigationBars.buttons["Done"].firstMatch.tap()
        capture("Applied home")
        XCTAssertFalse(app.buttons["customization.landing.studio"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.21)).press(forDuration: 0.85)
        let dismissLayout = app.webViews.buttons["Done"].firstMatch
        XCTAssertTrue(dismissLayout.waitForExistence(timeout: 6), app.debugDescription)
        capture("Home layout opened by pressing blank space")
        app.webViews.descendants(matching: .any)["Recent Searches"].firstMatch.tap()
        dismissLayout.tap()

        let term = "Soulo menu " + String(UUID().uuidString.prefix(6))
        var searchRoute = URLComponents(string: "soulo://search")
        searchRoute?.queryItems = [URLQueryItem(name: "q", value: term)]
        app.open(try XCTUnwrap(searchRoute?.url))
        app.open(try XCTUnwrap(URL(string: "soulo://home")))
        let recent = app.webViews.buttons[term].firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 8), app.debugDescription)
        recent.press(forDuration: 0.8)
        let deleteRecent = app.webViews.buttons["Delete"].firstMatch
        XCTAssertTrue(deleteRecent.waitForExistence(timeout: 5), app.debugDescription)
        deleteRecent.tap()
        XCTAssertTrue(recent.waitForNonExistence(timeout: 5))

        app.terminate()
        app.launch()
        XCTAssertTrue(app.webViews.buttons["Settings"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        openCustomization()
        openModule("home")
        XCTAssertTrue(app.webViews.buttons["Settings"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["customization.editor.menu"].tap()
        app.buttons["customization.restore"].tap()
        let restore = app.buttons["Restore Default"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 5), app.debugDescription)
        restore.tap()
        XCTAssertTrue(app.staticTexts["Default restored"].waitForExistence(timeout: 5), app.debugDescription)
        back()
        back()
        app.navigationBars.buttons["Done"].firstMatch.tap()
        XCTAssertFalse(app.webViews.buttons["Settings"].firstMatch.exists)
        let nativeSearch = app.textFields["search.query"]
        XCTAssertTrue(nativeSearch.waitForExistence(timeout: 5))
        nativeSearch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        capture("Native home keyboard")
    }

    func testSearchShortcutPresentsTheRequestedPlatformAndCanSwitchToHistory() throws {
        app.open(try XCTUnwrap(URL(string: "soulo://search?platform=wechat")))
        let field = app.textFields["shortcut.platform.query"]
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.navigationBars["WeChat Search"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        capture("Direct WeChat search")
        app.open(try XCTUnwrap(URL(string: "soulo://playback-history")))
        XCTAssertTrue(app.segmentedControls["library.history.kind"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(field.exists)
    }

    func testShortcutGridPresetAndEditing() {
        openCustomization()
        openModule("widget")
        let menu = app.buttons["customization.example"]
        menu.tap()
        app.buttons["customization.widget.grid"].tap()
        let large = app.buttons["4 × 4"].firstMatch
        XCTAssertTrue(large.waitForExistence(timeout: 5), app.debugDescription)
        large.tap()
        capture("Large shortcut grid")
        app.buttons["customization.widget.settings"].firstMatch.tap()
        let addButton = app.buttons["customization.widget.add"]
        for _ in 0..<5 where !addButton.isHittable { app.swipeUp() }
        XCTAssertTrue(addButton.isHittable, app.debugDescription)
        addButton.tap()
        // A SwiftUI Menu can expose only the localized title in the system menu.
        let target = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "customization.widget.target.search", "Search"
        )).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5), app.debugDescription)
        target.tap()
        app.swipeUp()
        let added = app.textFields.matching(NSPredicate(format: "identifier == %@ AND value == %@",
                                                       "customization.widget.shortcut-title", "Search")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 5), app.debugDescription)
        capture("Editable shortcut rows")
        app.buttons["customization.widget.settings-done"].tap()
        XCTAssertTrue(large.waitForExistence(timeout: 5))
        XCTAssertTrue(large.isSelected)
    }

    func testWidgetPreviewAndApply() {
        openCustomization()
        openModule("widget")
        let examples = app.buttons["customization.example"]
        examples.tap()
        let shortcuts = app.buttons["customization.widget.shortcuts"]
        for preset in ["shortcuts", "quote", "weather", "reading"] {
            XCTAssertTrue(app.buttons["customization.widget." + preset].waitForExistence(timeout: 5))
        }
        for retired in ["transfer", "browsing", "library"] {
            XCTAssertFalse(app.buttons["customization.widget." + retired].exists)
        }
        shortcuts.tap()
        let preview = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Ready to search")).firstMatch
        if !preview.waitForExistence(timeout: 2) {
            examples.tap()
            shortcuts.tap()
        }
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["Medium"].firstMatch.tap()
        capture("Medium custom widget preview")
        app.buttons["customization.apply"].tap()
        back()
        openModule("widget")
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["customization.editor.menu"].tap()
        XCTAssertTrue(app.buttons["customization.restore"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testWidgetSettingsUpdateEditorPreview() {
        openCustomization()
        openModule("widget")
        let settings = app.buttons["customization.widget.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 6))
        settings.tap()
        let title = app.textFields["customization.widget.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 6), app.debugDescription)
        let oldTitle = title.value as? String ?? ""
        title.tap()
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldTitle.count) + "My workbench")
        XCTAssertTrue(app.staticTexts["My workbench"].firstMatch.exists)
        XCTAssertTrue(app.buttons["customization.widget.icon-picker"].exists)
        capture("Widget settings and live preview")
        app.buttons["customization.widget.settings-done"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["My workbench"].firstMatch.exists, app.debugDescription)
    }

    func testTwoNamedCopiesCanBeOpenedAndApplied() {
        openCustomization()
        openModule("home")
        XCTAssertFalse(app.textViews["customization.source"].exists)
        let code = app.buttons["customization.source.expand"]
        let prompt = app.buttons["customization.copy-prompt"]
        XCTAssertTrue(code.isHittable)
        let saved = app.buttons["customization.copies"]
        let save = app.buttons["customization.save-copy"]
        XCTAssertEqual(code.frame.midY, prompt.frame.midY, accuracy: 2)
        XCTAssertLessThan(saved.frame.minX, save.frame.minX)
        XCTAssertLessThan(save.frame.minX, prompt.frame.minX)
        prompt.tap()
        let copyPrompt = app.buttons["customization.prompt.copy"]
        XCTAssertTrue(copyPrompt.waitForExistence(timeout: 5))
        copyPrompt.tap()
        let example = app.buttons["customization.example"]
        if !example.isSelected { example.tap() }
        XCTAssertTrue(example.isSelected)
        XCTAssertTrue(app.webViews.staticTexts["Search anytime, anywhere."].firstMatch.waitForExistence(timeout: 8))
        let publish = app.buttons["customization.publish"]
        publish.tap()
        XCTAssertTrue(app.images["market.publish.preview-image"].waitForExistence(timeout: 6), app.debugDescription)
        capture("Published example includes wallpaper")
        app.buttons["market.publish.close"].tap()
        let suffix = UUID().uuidString.prefix(6)
        let morning = "Morning Copy \(suffix)"
        let evening = "Evening Copy \(suffix)"
        saveCopy(named: morning)

        XCTAssertTrue(example.isSelected)
        example.tap()
        XCTAssertFalse(example.isSelected)
        app.buttons["customization.source.expand"].tap()
        let editor = app.textViews["customization.source.fullscreen"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("<h1>Evening design</h1>")
        app.buttons["customization.source.done"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Evening design"].firstMatch.waitForExistence(timeout: 8))
        saveCopy(named: evening)

        example.tap()
        XCTAssertTrue(example.isSelected)
        app.buttons["customization.copies"].tap()
        // Named copies persist across runs. Verify the new pair and the applied
        // state on their own rows, independent of earlier copies or short toasts.
        let rows = app.cells
        func row(_ name: String) -> XCUIElement {
            rows.containing(.staticText, identifier: name).firstMatch
        }
        let earlier = row(morning)
        let latest = row(evening)
        XCTAssertTrue(earlier.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(earlier.buttons["customization.copy.apply"].exists)
        XCTAssertTrue(latest.buttons["customization.copy.apply"].exists)
        latest.buttons["customization.copy.open"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Evening design"].firstMatch.waitForExistence(timeout: 8))
        app.buttons["customization.copies"].tap()
        latest.buttons["customization.copy.apply"].tap()
        XCTAssertTrue(latest.waitForNonExistence(timeout: 5))
        app.buttons["customization.copies"].tap()
        XCTAssertTrue(latest.descendants(matching: .any)["customization.copy.applied"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(earlier.buttons["customization.copy.apply"].exists)
    }

    private func saveCopy(named title: String) {
        app.buttons["customization.save-copy"].tap()
        let prompt = app.alerts["Save a Copy"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        let name = prompt.textFields.firstMatch
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { name.tap() }
        let current = (name.value as? String) ?? ""
        let count = current == "Name" ? 0 : current.count
        // One edit keeps the alert targeted while the initially filled field is cleared.
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count) + title)
        XCTAssertEqual(name.value as? String, title)
        // Replacing the prefilled value can move the alert as the software
        // keyboard returns. Wait for its final frame before locating Save.
        let keyboard = app.keyboards.firstMatch
        let save = prompt.buttons["Save"]
        if keyboard.waitForExistence(timeout: 3) {
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                save.frame.maxY <= keyboard.frame.minY && save.isHittable && save.isEnabled
            }, object: save)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
        }
        save.tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), prompt.debugDescription)
    }

    func testDefaultNewTabExampleRendersInWebKit() {
        openCustomization()
        openModule("newTab")
        XCTAssertFalse(app.buttons["customization.landing.studio"].exists)
        let example = app.buttons["customization.example"]
        if !example.isSelected { example.tap() }
        let manage = app.webViews.links["Manage Quick Links"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 7), app.debugDescription)
        XCTAssertTrue(app.webViews.staticTexts["New Tab"].firstMatch.exists)
        XCTAssertTrue(app.webViews.buttons["Search"].firstMatch.exists)
        capture("Standard new tab rendered as HTML")
    }

    func testNewTabsCanUseHomeAndResumeTheirExistingTemplate() {
        func openNewTabEditor() {
            openCustomization()
            let sidebar = app.descendants(matching: .any)["customization.workspace.module.newTab"].firstMatch
            if UIDevice.current.userInterfaceIdiom == .pad && sidebar.waitForExistence(timeout: 3) {
                sidebar.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).tap()
            } else {
                openModule("newTab")
            }
        }
        func leaveNewTabEditor() {
            if app.descendants(matching: .any)["customization.workspace.module.newTab"].firstMatch.isHittable {
                app.navigationBars["Customize"].buttons["Done"].tap()
            } else {
                back(); back()
            }
            app.navigationBars.buttons["Done"].firstMatch.tap()
        }

        openNewTabEditor()
        let toggle = app.switches["customization.new-tab.use-home"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let switchHandle = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5))
        if toggle.value as? String == "1" { switchHandle.tap() }
        let example = app.buttons["customization.example"]
        XCTAssertTrue(example.waitForExistence(timeout: 5))
        if !example.isSelected { example.tap() }
        let apply = app.buttons["customization.apply"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: apply)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
        apply.tap()
        XCTAssertTrue(app.staticTexts["Applied"].waitForExistence(timeout: 5))

        switchHandle.tap()
        let notice = app.staticTexts["customization.new-tab.home-notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertFalse(apply.exists)
        capture("New tabs follow Home")
        leaveNewTabEditor()
        let newTab = app.buttons["home.toolbar.1"]
        XCTAssertTrue(newTab.waitForExistence(timeout: 5))
        newTab.tap()
        XCTAssertTrue(newTab.isHittable, "The new tab should show the actual Home toolbar")
        XCTAssertFalse(app.buttons["browser.edit-address"].exists)

        openNewTabEditor()
        XCTAssertEqual(toggle.value as? String, "1")
        switchHandle.tap()
        XCTAssertTrue(apply.waitForExistence(timeout: 5))
        leaveNewTabEditor()
        XCTAssertTrue(app.webViews.staticTexts["New Tab"].firstMatch.waitForExistence(timeout: 10))
    }

    func testIconQuickActionRestoresHomeAndKeepsSource() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone icon menu") }
        openCustomization()
        openModule("home")
        XCTAssertTrue(app.webViews.buttons["Wallpaper"].firstMatch.waitForExistence(timeout: 8))
        app.buttons["customization.apply"].tap()
        XCTAssertTrue(app.staticTexts["Applied"].waitForExistence(timeout: 6), app.debugDescription)
        back()
        back()
        app.navigationBars.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.webViews.buttons["Settings"].firstMatch.waitForExistence(timeout: 6))
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let icon = springboard.icons["Soulo"].firstMatch
        for _ in 0..<4 where !icon.isHittable { springboard.swipeLeft() }
        XCTAssertTrue(icon.waitForExistence(timeout: 5), springboard.debugDescription)
        icon.press(forDuration: 1.1)
        let recovery = springboard.descendants(matching: .any)["Restore Default Home"].firstMatch
        XCTAssertTrue(recovery.waitForExistence(timeout: 5), springboard.debugDescription)
        recovery.tap()
        XCTAssertTrue(app.buttons["home.toolbar.0"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.webViews.buttons["Settings"].firstMatch.exists)
        openCustomization()
        openModule("home")
        XCTAssertTrue(app.webViews.buttons["Wallpaper"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testIPadFullScreenWorkspace() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad workspace") }
        openCustomization()
        let sidebar = app.descendants(matching: .any)["customization.workspace.module.home"].firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 8), app.debugDescription)
        let example = app.buttons["customization.example"]
        XCTAssertTrue(example.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertLessThan(sidebar.frame.midX, example.frame.midX)
        XCTAssertTrue(app.frame.contains(example.frame), app.debugDescription)
        XCTAssertTrue(app.webViews.buttons["Wallpaper"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        capture("iPad full-screen customization workspace")
    }

    func testCustomizationGuideShowsWorkflowsAndUsesTheEditorType() {
        openCustomization()
        let usesWorkspace = UIDevice.current.userInterfaceIdiom == .pad
        let entry = app.buttons[usesWorkspace
            ? "customization.workspace.guide" : "customization.overview.guide"].firstMatch
        for _ in 0..<3 where !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.isHittable, app.debugDescription)
        if !usesWorkspace {
            let icon = app.buttons["customization.app-icon"].firstMatch
            XCTAssertEqual(entry.frame.midY, icon.frame.midY, accuracy: 1)
        }
        entry.tap()

        let modulePicker = app.descendants(matching: .any)["customization.guide.module"].firstMatch
        XCTAssertTrue(modulePicker.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Choose a type"].exists)
        capture("Customization guide creation workflow")

        for (topic, step) in [("install", "Open the install screen"), ("saved", "Open a saved copy"),
                              ("publish", "Listing Details"), ("widget", "Prepare the widget"),
                              ("icon", "Choose a design"), ("create", "Choose a type")] {
            app.buttons["customization.guide.topic." + topic].tap()
            XCTAssertTrue(app.staticTexts[step].waitForExistence(timeout: 5), app.debugDescription)
            if topic == "install" {
                XCTAssertFalse(modulePicker.exists)
                capture("Customization guide installation workflow")
            }
        }

        modulePicker.tap()
        let platform = app.buttons["customization.guide.module.platform"].firstMatch
        XCTAssertTrue(platform.waitForExistence(timeout: 5), app.debugDescription)
        platform.tap()
        XCTAssertTrue(modulePicker.label.contains("Search Platform"))
        XCTAssertTrue(app.staticTexts["Import Platforms"].exists)

        if usesWorkspace {
            app.collectionViews["Sidebar"].staticTexts["New Tab"].tap()
        } else {
            closeCustomizationEntry()
            openModule("newTab")
        }
        app.buttons["customization.guide"].tap()
        XCTAssertTrue(modulePicker.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(modulePicker.label.contains("New Tab"))
        app.navigationBars["How to Use"].buttons["Done"].tap()
        XCTAssertTrue(app.buttons["customization.guide"].isHittable)
    }

    private func checkSearchDock() {
        let field = app.otherElements["home.search.field"]
        let panel = app.otherElements["home.quick-search.platforms"]
        XCTAssertLessThanOrEqual(panel.frame.maxY, field.frame.minY)
        // Use the accessory rather than the system prediction row as the reference.
        let shortcut = app.buttons["search.quick.dismiss"].firstMatch
        XCTAssertTrue(shortcut.isHittable)
        XCTAssertEqual(shortcut.frame.minY - field.frame.maxY, 8, accuracy: 5)
    }

    func testInstalledSouloTemplateControlsAndQuickLink() throws {
        let web = app.webViews.firstMatch
        let addLink = web.buttons.matching(NSPredicate(format: "label IN %@", ["Add to Quick Links", "添加快捷链接"])).firstMatch
        guard addLink.waitForExistence(timeout: 6) else { throw XCTSkip("Requires the Soulo template with the Quick Links picker") }
        let chineseControls = addLink.label == "添加快捷链接"
        let tabs = app.descendants(matching: .any)["home.tabs"].firstMatch
        let menu = app.buttons["home.menu"].firstMatch
        guard !menu.exists, !tabs.exists, !web.links["Template QA"].firstMatch.exists else {
            throw XCTSkip("Requires the home fixture with both corner switches disabled")
        }
        let dismiss = app.buttons["clipboard.dismiss"].firstMatch
        if dismiss.exists { dismiss.tap() }
        let blank = app.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.20))
        blank.press(forDuration: 0.8)
        let done = web.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 4), app.debugDescription)
        for title in ["左上角标签页", "右上角更多"] {
            web.descendants(matching: .any)[title].firstMatch.tap()
        }
        done.tap()
        XCTAssertTrue(tabs.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(menu.exists)
        let nativeSearch = app.textFields["search.query"]
        let inline = web.searchFields.firstMatch
        let search = inline.exists ? inline : nativeSearch
        capture("Soulo enabled corners")
        let bar = app.otherElements["home.search.field"]
        let attached = NSPredicate { _, _ in
            let gap = addLink.frame.minY - (inline.exists ? inline : bar).frame.maxY
            return gap >= 0 && gap <= 24
        }
        expectation(for: attached, evaluatedWith: nil)
        waitForExpectations(timeout: 3)
        search.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(nativeSearch.waitForExistence(timeout: 4))
        nativeSearch.typeText("Soulo")
        XCTAssertTrue(app.buttons["browser.platformGroupPicker"].waitForExistence(timeout: 4), app.debugDescription)
        checkSearchDock()
        capture("Soulo native search")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.008, dy: 0.13)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(addLink.waitForExistence(timeout: 5))
        let templateOnly = web.buttons[chineseControls ? "仅添加到此模板" : "Add to This Template Only"].firstMatch
        addLink.tap()
        XCTAssertTrue(templateOnly.waitForExistence(timeout: 3))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture("Quick link destinations")
        let native = web.buttons.matching(NSPredicate(format: "label IN %@", ["Manage Quick Links", "管理快速链接"])).firstMatch
        native.tap()
        let doneManaging = app.buttons["quick-links.done"].firstMatch
        XCTAssertTrue(doneManaging.waitForExistence(timeout: 4), app.debugDescription)
        doneManaging.tap()
        XCTAssertTrue(doneManaging.waitForNonExistence(timeout: 4))
        XCTAssertFalse(templateOnly.exists)
        addLink.tap()
        templateOnly.tap()
        let title = web.textFields.firstMatch
        let url = web.textFields.element(boundBy: 1)
        func enter(_ value: String, in field: XCUIElement) {
            field.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), app.debugDescription)
            // Use individual keystrokes in WKWebView. The simulator can
            // coalesce and drop the tail of a single synthesized burst.
            for character in value { field.typeText(String(character)) }
            let committed = NSPredicate(format: "value == %@", value)
            expectation(for: committed, evaluatedWith: field)
            waitForExpectations(timeout: 3)
            XCTAssertEqual(field.value as? String, value)
        }
        func add(_ name: String, _ address: String) {
            XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
            // A second tap would mask focus loss when the keyboard changes the viewport.
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), app.debugDescription)
            XCTAssertTrue(title.isHittable && url.isHittable)
            for character in name { app.typeText(String(character)) }
            XCTAssertEqual(title.value as? String, name)
            enter(address, in: url)
            let save = web.buttons[chineseControls ? "保存" : "Save"].firstMatch
            XCTAssertGreaterThan(save.frame.minY, app.frame.minY + 50)
            XCTAssertLessThanOrEqual(url.frame.maxY, app.keyboards.firstMatch.frame.minY)
            if name == "Template QA" { capture("Template add editor") }
            save.tap()
            XCTAssertTrue(web.links[name].firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        }
        add("Template QA", "example.org")
        addLink.tap()
        templateOnly.tap()
        add("Second QA", "example.net")
        let second = web.links["Second QA"].firstMatch
        let first = web.links["Template QA"].firstMatch
        XCTAssertGreaterThan(second.frame.minX, first.frame.minX)
        second.press(forDuration: 0.65, thenDragTo: first)
        let reordered = NSPredicate { _, _ in
            first.exists && second.exists && second.frame.minX < first.frame.minX
        }
        expectation(for: reordered, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        capture("Template icons reordered")
        app.terminate()
        app.launch()
        XCTAssertTrue(web.links["Template QA"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(tabs.exists)
        XCTAssertTrue(menu.exists)
        XCTAssertLessThan(web.links["Second QA"].firstMatch.frame.minX, web.links["Template QA"].firstMatch.frame.minX)
        capture("Template restored")
        addLink.press(forDuration: 0.7)
        let finish = web.buttons[chineseControls ? "完成" : "Done"].firstMatch
        let editableFirst = web.buttons["Template QA"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(editableFirst.isHittable)
        XCTAssertTrue(search.isHittable)
        capture("Template manager")
        editableFirst.tap()
        XCTAssertTrue(web.buttons[chineseControls ? "取消" : "Cancel"].firstMatch.waitForExistence(timeout: 4))
        web.buttons[chineseControls ? "取消" : "Cancel"].firstMatch.tap()
        XCTAssertTrue(finish.waitForExistence(timeout: 4))
        finish.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 4))
        let edit = web.buttons[chineseControls ? "编辑" : "Edit"].firstMatch
        second.press(forDuration: 0.45)
        XCTAssertTrue(edit.waitForExistence(timeout: 2), app.debugDescription)
        capture("Template held menu")
        blank.tap()
        XCTAssertTrue(edit.waitForNonExistence(timeout: 2))
        second.press(forDuration: 1.15)
        XCTAssertTrue(edit.waitForExistence(timeout: 2))
        edit.tap()
        XCTAssertTrue(web.buttons[chineseControls ? "删除" : "Delete"].firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertGreaterThan(web.buttons[chineseControls ? "保存" : "Save"].firstMatch.frame.minY, app.frame.minY + 50)
        XCTAssertEqual(url.value as? String, "https://example.net/")
        capture("Template link editor")
        web.buttons[chineseControls ? "删除" : "Delete"].firstMatch.tap()
        web.buttons[chineseControls ? "确认删除" : "Confirm"].firstMatch.tap()
        XCTAssertTrue(second.waitForNonExistence(timeout: 4))
        blank.press(forDuration: 0.8)
        web.buttons[chineseControls ? "管理快捷链接" : "Manage Quick Links"].firstMatch.tap()
        XCTAssertTrue(web.buttons[chineseControls ? "完成" : "Done"].firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(search.isHittable)
        XCTAssertTrue(editableFirst.isHittable)
        web.buttons[chineseControls ? "完成" : "Done"].firstMatch.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 4))
    }

    func testInstalledOrbitHoldsMenuAfterFingerLifts() throws {
        let web = app.webViews.firstMatch
        guard web.buttons["桌面设置"].firstMatch.waitForExistence(timeout: 8) else {
            throw XCTSkip("Requires the Orbit home fixture")
        }
        let link = web.links["淘宝"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 4), web.debugDescription)
        let anchor = link.frame
        link.press(forDuration: 0.65)
        let edit = web.buttons["编辑图标"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(edit.isHittable)
        XCTAssertFalse(edit.frame.intersects(anchor))
        capture("Orbit shortcut menu")
        edit.tap()
        XCTAssertTrue(web.textFields["名称"].firstMatch.waitForExistence(timeout: 4), web.debugDescription)
    }

    func testInstalledOrbitOpensPlatformMenuAndNativeSettings() throws {
        let web = app.webViews.firstMatch
        let prefs = web.buttons["桌面设置"].firstMatch
        guard prefs.waitForExistence(timeout: 8) else { throw XCTSkip("Requires the Orbit home fixture") }
        let groups = web.buttons["桌面分组"].firstMatch
        XCTAssertTrue(groups.waitForExistence(timeout: 3))
        XCTAssertFalse(web.buttons["收起分组"].firstMatch.exists)
        groups.tap()
        XCTAssertTrue(web.buttons["标签页"].firstMatch.waitForExistence(timeout: 3))
        capture("Orbit sidebar")
        web.buttons["收起分组"].firstMatch.tap()
        XCTAssertTrue(web.buttons["收起分组"].firstMatch.waitForNonExistence(timeout: 3))
        let lens = web.buttons["搜索平台"].firstMatch
        XCTAssertTrue(lens.isHittable)
        lens.tap()
        let manage = web.buttons["Platform Management"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture("Orbit platform menu")
        manage.tap()
        XCTAssertTrue(app.navigationBars["Platform Management"].firstMatch.waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(prefs.waitForExistence(timeout: 8))
        prefs.tap()
        let settings = web.buttons["Soulo 设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        capture("Orbit preferences")
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].firstMatch.waitForExistence(timeout: 6))
    }

    func testInstalledInlineHomeUsesNativeSearch() throws {
        let web = app.webViews.firstMatch
        let field = web.searchFields.firstMatch
        guard field.waitForExistence(timeout: 6) else { throw XCTSkip("Requires an installed inline-search home") }
        capture("Inline resting home")
        field.tap()
        let native = app.textFields["search.query"]
        XCTAssertTrue(native.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        native.typeText("Soulo")
        XCTAssertTrue(app.buttons["browser.platformGroupPicker"].waitForExistence(timeout: 5), app.debugDescription)
        checkSearchDock()
        capture("Inline native focus")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.13)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(field.waitForExistence(timeout: 4))
    }

    func testTidalTemplateLayoutAndPrompt() throws {
        let web = app.webViews.firstMatch
        let heading = web.staticTexts["Tidal Desk"]
        guard heading.waitForExistence(timeout: 6) else { throw XCTSkip("Requires the Tidal Desk fixture applied") }
        XCTAssertFalse(app.buttons["home.menu"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["home.tabs"].exists)
        XCTAssertTrue(web.buttons["Settings"].exists)

        let blank = web.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.56))
        blank.press(forDuration: 0.85)
        let layout = web.staticTexts["Home Layout Settings"]
        XCTAssertTrue(layout.waitForExistence(timeout: 6), app.debugDescription)
        let addShortcut = web.buttons["Add shortcut"]
        XCTAssertTrue(addShortcut.isHittable)
        addShortcut.tap()
        XCTAssertTrue(web.buttons["Files"].firstMatch.isHittable)
        capture("Tidal Desk themed shortcut grid")
        addShortcut.tap()
        web.buttons["Reset Layout"].tap()
        capture("Tidal Desk layout settings")
        XCTAssertTrue(web.buttons["Move Recent searches up"].exists)
        let favorites = web.descendants(matching: .any)["Favorites"].firstMatch
        XCTAssertTrue(favorites.isHittable, app.debugDescription)
        favorites.tap()
        web.buttons["Done"].tap()
        XCTAssertFalse(web.staticTexts["Bookmarks"].exists)

        app.terminate()
        app.launch()
        XCTAssertTrue(heading.waitForExistence(timeout: 6))
        XCTAssertFalse(web.staticTexts["Bookmarks"].exists)
        blank.press(forDuration: 0.85)
        XCTAssertTrue(layout.waitForExistence(timeout: 6))
        favorites.tap()
        web.descendants(matching: .any)["Recent searches"].firstMatch.tap()
        web.buttons["Move Recent searches up"].tap()
        web.buttons["Done"].tap()
        XCTAssertTrue(web.staticTexts["Bookmarks"].exists)
        XCTAssertLessThan(web.staticTexts["Recent Searches"].frame.minY, web.staticTexts["Bookmarks"].frame.minY)

        blank.press(forDuration: 0.85)
        XCTAssertTrue(layout.waitForExistence(timeout: 6))
        web.buttons["Reset Layout"].tap()
        web.buttons["Done"].tap()

        openCustomization()
        openModule("home")
        app.buttons["customization.copy-prompt"].tap()
        let prompt = app.staticTexts["customization.prompt.text"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(prompt.label.contains("bookmarks-heading"))
        XCTAssertFalse(prompt.label.contains("id=\"cfg-modal\""))
        app.buttons["customization.prompt.copy"].tap()
        XCTAssertTrue(app.staticTexts["Prompt copied"].waitForExistence(timeout: 5))
    }

    func testLegacyReadingRoomUsesAnInlineTabSwitcher() throws {
        let web = app.webViews.firstMatch
        guard web.buttons["History"].firstMatch.waitForExistence(timeout: 6) else {
            throw XCTSkip("Requires the legacy Reading Room fixture")
        }
        XCTAssertFalse(app.descendants(matching: .any)["home.tabs"].exists)
        XCTAssertFalse(app.buttons["home.menu"].exists)
        let tabs = web.buttons["Tabs"].firstMatch
        XCTAssertTrue(tabs.exists, app.debugDescription)
        XCTAssertTrue(web.buttons["Settings"].exists)
        capture("Reading Room with inline tab switcher")
        tabs.tap()
        let closeTabs = app.buttons["tabs.done"]
        XCTAssertTrue(closeTabs.waitForExistence(timeout: 5), app.debugDescription)
        closeTabs.tap()
        XCTAssertTrue(closeTabs.waitForNonExistence(timeout: 5))

        let blank = web.coordinate(withNormalizedOffset: CGVector(dx: 0.015, dy: 0.54))
        blank.press(forDuration: 0.85)
        let layout = web.staticTexts["Home Layout Settings"]
        XCTAssertTrue(layout.waitForExistence(timeout: 6), app.debugDescription)
        web.buttons["Reset Layout"].tap()
        XCTAssertTrue(web.staticTexts["Quick shortcuts"].exists)
        XCTAssertFalse(web.staticTexts["Top tab count"].exists)
        XCTAssertFalse(web.staticTexts["Top More button"].exists)
        let addShortcut = web.buttons["Add shortcut"]
        XCTAssertTrue(addShortcut.exists)
        capture("Reading Room shortcut settings")
        let downloads = web.buttons["Downloads"].firstMatch
        web.buttons["History"].firstMatch.tap()
        XCTAssertTrue(downloads.isHittable, app.debugDescription)
        capture("Reading Room shortcut grid")
        downloads.tap()
        XCTAssertTrue(downloads.exists)
        XCTAssertFalse(web.buttons["Remove shortcut"].exists)
        addShortcut.tap()
        let files = web.buttons["Files"].firstMatch
        XCTAssertTrue(files.isHittable, app.debugDescription)
        files.tap()
        files.tap()
        web.buttons["Remove shortcut"].tap()
        XCTAssertFalse(files.exists)
        let moveTabs = web.buttons["Move Tabs earlier"]
        XCTAssertTrue(moveTabs.isHittable, app.debugDescription)
        moveTabs.tap()
        web.buttons["Done"].tap()
        XCTAssertLessThan(tabs.frame.minX, downloads.frame.minX)
        XCTAssertFalse(web.staticTexts["Recent searches"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(web.buttons["Settings"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertLessThan(tabs.frame.minX, downloads.frame.minX)
        blank.press(forDuration: 0.85)
        XCTAssertTrue(layout.waitForExistence(timeout: 6))
        XCTAssertTrue(web.descendants(matching: .any)["Recent searches"].firstMatch.exists)
        XCTAssertTrue(web.descendants(matching: .any)["Theme color"].firstMatch.exists)
        XCTAssertFalse(web.descendants(matching: .any)["Page color"].firstMatch.exists)
        XCTAssertTrue(web.textFields["Title"].exists)
        web.buttons["Reset Layout"].tap()
        web.buttons["Done"].tap()
        XCTAssertTrue(tabs.exists)
        XCTAssertFalse(web.staticTexts["Recent searches"].exists)
    }

    func testNewTabPreviewOpensItsLayoutOnBlankPress() {
        openCustomization()
        openModule("newTab")
        let example = app.buttons["customization.example"]
        if !example.isSelected { example.tap() }
        let web = app.descendants(matching: .any)["customization.preview"].webViews.firstMatch
        XCTAssertTrue(web.searchFields.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let blank = web.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.62))
        blank.press(forDuration: 0.85)
        XCTAssertTrue(web.staticTexts["New Tab Layout Settings"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(web.descendants(matching: .any)["Search field"].firstMatch.exists)
        capture("New Tab layout settings")
        web.buttons["Done"].tap()
        XCTAssertTrue(web.searchFields.firstMatch.exists)
    }

    func testOtherExamplesReachPreviewOrInstallReview() {
        openCustomization()
        openModule("newTab")
        app.buttons["customization.guide"].tap()
        XCTAssertTrue(app.buttons["customization.guide.module"].waitForExistence(timeout: 5))
        app.navigationBars["How to Use"].buttons["Done"].tap()
        app.buttons["customization.source.expand"].tap()
        let editor = app.textViews["customization.source.fullscreen"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue((editor.value as? String)?.contains("soulo-asset://symbol/globe.desk") == true)
        capture("Full-screen HTML source")
        app.buttons["customization.source.done"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Press and hold a bookmark, then mark it with a heart to show it here."].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        capture("HTML new tab sample")
        app.buttons["customization.apply"].tap()
        XCTAssertTrue(app.staticTexts["Applied"].waitForExistence(timeout: 5))
        back()
        back()
        app.navigationBars.buttons["Done"].firstMatch.tap()
        app.buttons["home.toolbar.1"].tap()
        let search = app.webViews.buttons["Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.webViews.staticTexts["New Tab"].firstMatch.exists)
        search.tap()
        let scope = app.webViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "International")).firstMatch
        XCTAssertTrue(scope.waitForExistence(timeout: 5), app.debugDescription)
        scope.tap()
        capture("Applied HTML new tab with search scopes")
        app.terminate()
        app.launch()

        openCustomization()
        openModule("platform")
        XCTAssertTrue(app.staticTexts["Reference"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Wikipedia"].exists)
        app.buttons["customization.apply"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["customization.success"].firstMatch.waitForExistence(timeout: 5))
    }

    func testCustomizationOverviewShowsOnlyItsFourEditors() {
        openCustomization()
        for module in ["home", "newTab", "widget", "platform"] {
            XCTAssertTrue(app.buttons["customization.module." + module].exists)
        }
        XCTAssertFalse(app.buttons["customization.module.script"].exists)
        XCTAssertFalse(app.buttons["customization.module.webExtension"].exists)
        let submissions = app.buttons["customization.my-submissions"]
        let library = app.buttons["customization.my-items"]
        let market = app.buttons["customization.market"]
        XCTAssertFalse(library.exists)
        XCTAssertTrue(submissions.exists && market.exists)
        XCTAssertEqual(submissions.frame.minY, market.frame.minY, accuracy: 2)
        capture("Customization overview")
    }

    func testCustomizationEntriesOpenAndReturn() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Phone customization overview") }
        openCustomization()

        for module in ["home", "newTab", "widget", "platform"] {
            openModule(module)
            let code = app.buttons["customization.source.expand"]
            XCTAssertTrue(code.waitForExistence(timeout: 8), module)
            code.tap()
            let done = app.buttons["customization.source.done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5), module)
            done.tap()
            closeCustomizationEntry()
        }

        let overviewPages = [
            ("customization.app-icon", "App Icon"),
            ("customization.overview.guide", "How to Use"),
            ("customization.my-submissions", "My Submissions")
        ]
        for (identifier, title) in overviewPages {
            let entry = app.buttons[identifier]
            for _ in 0..<3 where !entry.isHittable { app.swipeUp() }
            XCTAssertTrue(entry.isHittable, identifier)
            entry.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), identifier)
            if identifier == "customization.overview.guide" {
                app.buttons["customization.guide.topic.widget"].tap()
                XCTAssertTrue(app.staticTexts["Prepare the widget"].waitForExistence(timeout: 5))
            }
            closeCustomizationEntry()
        }

        let market = app.buttons["customization.market"]
        for _ in 0..<3 where !market.isHittable { app.swipeUp() }
        XCTAssertTrue(market.isHittable)
        market.tap()
        XCTAssertTrue(app.buttons["market.browser.open-tab"].waitForExistence(timeout: 5))
        app.buttons["market.browser.done"].tap()
        XCTAssertTrue(app.navigationBars["Customize"].waitForExistence(timeout: 5))
    }

    func testBuiltInIconChangesTheInstalledAppIcon() {
        dismissIconConfirmationIfPresent()
        // Verify App Icon entry is accessible inside Customize as well
        openCustomization()
        let customIconEntry = app.buttons["customization.app-icon"]
        for _ in 0..<3 where !customIconEntry.isHittable { app.swipeUp() }
        XCTAssertTrue(customIconEntry.waitForExistence(timeout: 5), app.debugDescription)
        customIconEntry.tap()

        let apply = app.buttons["app-icon.apply"]
        let position = app.staticTexts["app-icon.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        let restore = app.buttons["app-icon.restore-default"]
        if restore.exists {
            restore.tap()
            dismissIconConfirmationIfPresent()
            app.activate()
        }
        let next = app.buttons["app-icon.next"]
        next.tap()
        let dark = app.images["app-icon.style.dark"]
        XCTAssertTrue(dark.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(position.label, "2 / 8")
        XCTAssertFalse(dark.isSelected, "Previewing an icon must not change the installed icon")
        apply.tap()
        dismissIconConfirmationIfPresent()
        app.activate()
        let selectedDark = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: dark)
        XCTAssertEqual(XCTWaiter.wait(for: [selectedDark], timeout: 8), .completed, app.debugDescription)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        capture("Dark Gold Glass app icon")

        let galleryY = (dark.frame.midY - app.frame.minY) / app.frame.height
        let galleryStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: galleryY))
        let galleryEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: galleryY))
        galleryStart.press(forDuration: 0.05, thenDragTo: galleryEnd,
            withVelocity: .slow, thenHoldForDuration: 0)
        let nextPage = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "3 / 8"), object: position)
        XCTAssertEqual(XCTWaiter.wait(for: [nextPage], timeout: 5), .completed, app.debugDescription)
        let goldGlass = app.images["app-icon.style.ink"]
        let aurora = app.images["app-icon.style.aurora"]
        XCTAssertTrue(goldGlass.waitForExistence(timeout: 5))
        XCTAssertFalse(goldGlass.isSelected)
        XCTAssertTrue(aurora.exists)
        apply.tap()
        dismissIconConfirmationIfPresent()
        app.activate()
        let selectedGoldGlass = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: goldGlass)
        XCTAssertEqual(XCTWaiter.wait(for: [selectedGoldGlass], timeout: 8), .completed, app.debugDescription)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        capture("Gold Glass app icon")

        for _ in 0..<2 where !restore.isHittable { app.swipeUp() }
        XCTAssertTrue(restore.waitForExistence(timeout: 5), app.debugDescription)
        restore.tap()
        dismissIconConfirmationIfPresent()
        app.activate()
        let soulo = app.images["app-icon.style.soulo"]
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: soulo)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 8), .completed, app.debugDescription)
    }

    func testActiveCustomHomeCoversHomeToolbarSettings() {
        openCustomization()
        openModule("home")
        XCTAssertTrue(app.webViews.buttons["Wallpaper"].firstMatch.waitForExistence(timeout: 8))
        let apply = app.buttons["customization.apply"]
        let previewReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: apply)
        XCTAssertEqual(XCTWaiter.wait(for: [previewReady], timeout: 12), .completed, app.debugDescription)
        apply.tap()
        XCTAssertTrue(app.staticTexts["Applied"].waitForExistence(timeout: 5))
        back()
        back()

        let toolbar = app.buttons["settings.toolbar"]
        for _ in 0..<4 where !toolbar.isHittable { app.swipeUp() }
        XCTAssertTrue(toolbar.waitForExistence(timeout: 5))
        toolbar.tap()
        let edit = app.buttons["home-toolbar.edit-custom-home"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
        let save = app.buttons["home-toolbar.save"]
        if save.exists { XCTAssertFalse(save.isEnabled) }
        capture("Covered native home toolbar")
        edit.tap()
        XCTAssertTrue(app.buttons["customization.example"].waitForExistence(timeout: 5))
        back()

        app.buttons["home-toolbar.restore-system-home"].tap()
        XCTAssertTrue(edit.waitForNonExistence(timeout: 5))
        XCTAssertTrue(save.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(save.isEnabled)
    }

    private func dismissIconConfirmationIfPresent() {
        let predicate = NSPredicate(format: "label IN %@", ["OK", "好", "確定"])
        let inApp = app.alerts.buttons.matching(predicate).firstMatch
        if inApp.waitForExistence(timeout: 3), inApp.isHittable {
            inApp.tap()
            return
        }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let confirmation = system.buttons.matching(predicate).firstMatch
        if confirmation.waitForExistence(timeout: 2), confirmation.isHittable { confirmation.tap() }
        app.activate()
    }

    private func openSettings() {
        let native = app.buttons["home.toolbar.0"]
        let custom = app.webViews.buttons["Settings"].firstMatch
        if native.waitForExistence(timeout: 2) {
            native.tap()
        } else if custom.waitForExistence(timeout: 4) && custom.isHittable {
            custom.tap()
        } else {
            let menu = app.buttons["home.menu"]
            XCTAssertTrue(menu.waitForExistence(timeout: 8), app.debugDescription)
            menu.tap()
            app.buttons["Settings"].firstMatch.tap()
        }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 6), app.debugDescription)
    }

    private func openCustomization() {
        openSettings()
        let entry = app.buttons["settings.customization"]
        if !entry.waitForExistence(timeout: 2) || !entry.isHittable {
            for _ in 0..<4 where !entry.isHittable { app.swipeUp() }
        }
        XCTAssertTrue(entry.waitForExistence(timeout: 5), app.debugDescription)
        entry.tap()
    }

    private func openModule(_ module: String) {
        let button = app.buttons["customization.module." + module]
        XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
        button.tap()
    }

    private func back() { app.navigationBars.buttons.firstMatch.tap() }

    private func closeCustomizationEntry() {
        let done = app.buttons["settings.subpage.done"]
        if #available(iOS 18.0, *) {
            XCTAssertFalse(done.exists)
            back()
        } else {
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            done.tap()
        }
        XCTAssertTrue(app.navigationBars["Customize"].waitForExistence(timeout: 5))
    }

    private func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
