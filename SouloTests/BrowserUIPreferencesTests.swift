import XCTest
import SwiftUI
@testable import Soulo

@MainActor
final class BrowserUIPreferencesTests: XCTestCase {
    func testToolbarMenuRequestedDuringPlayerDismissalOpensOnceAndReopens() async throws {
        final class Menu: ObservableObject {
            @Published var open = false
            @Published var request: UInt = 0
            func tap() {
                request &+= 1
                open = true
            }
        }
        struct Harness: View {
            @ObservedObject var menu: Menu
            var body: some View {
                Color.clear.frame(width: 44, height: 44)
                    .compatiblePopover(isPresented: $menu.open, arrowEdge: .bottom,
                                       tracksSourceView: true, fitsContentHeight: true, animatesFromAnchor: true,
                                       presentationRequest: menu.request) {
                        Text("Page tools").padding()
                    }
            }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let menu = Menu()
        let root = UIHostingController(rootView: Harness(menu: menu))
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            root.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        root.view.layoutIfNeeded()
        let player = UIViewController()
        player.modalPresentationStyle = .overFullScreen
        root.present(player, animated: false)
        player.dismiss(animated: true)
        for attempt in 0..<2 {
            let start = CACurrentMediaTime()
            menu.tap()
            for _ in 0..<100 {
                if let panel = root.presentedViewController, panel !== player, !panel.isBeingPresented,
                   panel.viewIfLoaded?.window === window { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let panel = try XCTUnwrap(root.presentedViewController, "First tap while the player closes must open More")
            print("Toolbar panel ready after \(attempt == 0 ? "dismissal" : "normal tap") in \(Int((CACurrentMediaTime() - start) * 1000)) ms")
            XCTAssertFalse(panel === player)
            XCTAssertNil(panel.presentedViewController)
            XCTAssertTrue(panel.viewIfLoaded?.window === window)
            if attempt == 1 {
                // UIKit can close a presentation independently of its SwiftUI
                // binding. Re-tapping while it exits must reach the new host.
                panel.dismiss(animated: true)
                XCTAssertTrue(menu.open)
                menu.tap()
                for _ in 0..<60 {
                    if let next = root.presentedViewController, next !== panel,
                       next.viewIfLoaded?.window === window { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                let reopened = try XCTUnwrap(root.presentedViewController, "Missed the tap during dismissal")
                XCTAssertFalse(reopened === panel)
                XCTAssertTrue(reopened.viewIfLoaded?.window === window)
                XCTAssertNil(reopened.presentedViewController)
            }
            menu.open = false
            for _ in 0..<100 where root.presentedViewController != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNil(root.presentedViewController)
        }
    }

    func testToolbarMetadataHasBoundedDepthForColdRestoration() {
        // The TestFlight crash resolves this type on a deeply nested SwiftUI
        // update stack. Bound its metadata complexity before mounting any UI.
        let toolbar = WebViewToolbar(viewModel: WebViewModel(), isBookmarked: .constant(false))
        let typeName = String(reflecting: type(of: toolbar.body))
        var depth = 0, maximum = 0
        for character in typeName {
            if character == "<" { depth += 1; maximum = max(maximum, depth) }
            else if character == ">" { depth -= 1 }
        }
        print("TOOLBAR_METADATA bytes=\(typeName.utf8.count) genericDepth=\(maximum)")
        XCTAssertLessThan(typeName.utf8.count, 65_536)
        XCTAssertLessThan(maximum, 64)
    }

    func testNewDefaultsDoNotWritePreferences() throws {
        let suite = "Soulo.InitialPreferences.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(BrowserInitialPreferences.wallpaperSource(in: defaults), .pixabay)
        XCTAssertEqual(BrowserInitialPreferences.wallpaperTopic(in: defaults), "Nature")
        XCTAssertEqual(BrowserInitialPreferences.wallpaperVibeTags(in: defaults),
                       ["Nature", "Forest", "Ocean", "Mountains", "Sunset", "Minimal"])
        XCTAssertEqual(BrowserLinkOpeningMode.selected(in: defaults), .currentTab)
        XCTAssertNil(defaults.object(forKey: BrowserLinkOpeningMode.preferenceKey))
        XCTAssertNil(defaults.object(forKey: "wallpaper_source"))
        XCTAssertNil(defaults.object(forKey: "wallpaper_topic"))
        XCTAssertNil(defaults.object(forKey: "wallpaper_vibe_tags"))
        XCTAssertNil(defaults.object(forKey: BrowserInitialPreferences.wallpaperVibeTagsEditedKey))
    }

    func testSavedPreferencesTakePriorityOverNewDefaults() throws {
        let suite = "Soulo.SavedPreferences.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(WallpaperSource.pexels.rawValue, forKey: "wallpaper_source")
        defaults.set("Architecture", forKey: "wallpaper_topic")
        defaults.set(["Architecture", "Forest"], forKey: "wallpaper_vibe_tags")
        XCTAssertEqual(BrowserInitialPreferences.wallpaperSource(in: defaults), .pexels)
        XCTAssertEqual(BrowserInitialPreferences.wallpaperTopic(in: defaults), "Architecture")
        XCTAssertEqual(defaults.string(forKey: "wallpaper_source"), WallpaperSource.pexels.rawValue)
        XCTAssertEqual(defaults.string(forKey: "wallpaper_topic"), "Architecture")
        for mode in BrowserLinkOpeningMode.allCases {
            defaults.set(mode.rawValue, forKey: BrowserLinkOpeningMode.preferenceKey)
            XCTAssertEqual(BrowserLinkOpeningMode.selected(in: defaults), mode)
        }
        XCTAssertEqual(BrowserInitialPreferences.wallpaperVibeTags(in: defaults), ["Architecture", "Forest"])
    }

    func testLegacyNatureOnlyWallpaperTagsGetPresetsUntilTheListIsEdited() throws {
        let suite = "Soulo.WallpaperVibes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(["Nature"], forKey: BrowserInitialPreferences.wallpaperVibeTagsKey)
        XCTAssertEqual(BrowserInitialPreferences.wallpaperVibeTags(in: defaults),
                       BrowserInitialPreferences.defaultWallpaperVibeTags)

        BrowserInitialPreferences.saveWallpaperVibeTags(["Nature"], in: defaults)
        XCTAssertEqual(BrowserInitialPreferences.wallpaperVibeTags(in: defaults), ["Nature"])
        BrowserInitialPreferences.saveWallpaperVibeTags([], in: defaults)
        XCTAssertEqual(BrowserInitialPreferences.wallpaperVibeTags(in: defaults), [])
    }

    func testNewToolbarOptionsRoundTripWithoutChangingExistingLayout() throws {
        let suite = "Soulo.ToolbarUpgrade.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let oldLayout = ["share", "none", "translate", "more"]
        defaults.set(oldLayout, forKey: BrowserToolbarConfigurationService.actionsKey)
        defaults.set("copyLink", forKey: BrowserToolbarConfigurationService.addressActionKey)
        let service = BrowserToolbarConfigurationService(defaults: defaults)
        service.reloadFromDefaults()
        XCTAssertEqual(service.actions.map(\.rawValue), oldLayout)
        XCTAssertEqual(service.addressAction, .copyLink)
        XCTAssertEqual(defaults.stringArray(forKey: BrowserToolbarConfigurationService.actionsKey), oldLayout)
        for action: BrowserToolbarAction in [.newTab, .readerMode, .resources, .files, .books, .downloads, .wifiTransfer,
            .adBlock, .extensionGrid, .findInPage, .pageZoom, .mediaSpeed, .episodes, .summarize,
            .safariCompatibility, .openDefaultBrowser, .history, .restoreTab, .privateBrowsing, .editAddress] {
            service.save(actions: [action, .back, .tabs, .more], addressAction: action)
            let restored = BrowserToolbarConfigurationService(defaults: defaults)
            let expected: BrowserToolbarAction = switch action {
            case .books: .files
            case .summarize: .none
            default: action
            }
            XCTAssertEqual(restored.actions.first, expected)
            XCTAssertEqual(restored.addressAction, expected)
            XCTAssertFalse(action.localizedTitle.isEmpty)
            XCTAssertNotEqual(action.localizedTitle, action.titleKey)
        }
    }

    func testRemovedToolbarActionsRestoreTheirOwnDefaultSlots() throws {
        let suite = "Soulo.ToolbarRemoval.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = ["removed_action", "share", "removed_action", "more"]
        defaults.set(saved, forKey: BrowserToolbarConfigurationService.actionsKey)
        defaults.set("removed_action", forKey: BrowserToolbarConfigurationService.addressActionKey)
        let service = BrowserToolbarConfigurationService(defaults: defaults)
        XCTAssertEqual(service.actions, [.home, .share, .tabs, .more])
        XCTAssertEqual(service.addressAction, .darkMode)
        XCTAssertEqual(defaults.stringArray(forKey: BrowserToolbarConfigurationService.actionsKey), saved)
        service.save(actions: service.actions, addressAction: service.addressAction)
        let reloaded = BrowserToolbarConfigurationService(defaults: defaults)
        XCTAssertEqual(reloaded.actions, service.actions)
        XCTAssertEqual(reloaded.addressAction, .darkMode)
    }

    func testPresentedKeywordSelectsAllOnceAndPreservesLaterEdits() async throws {
        struct Harness: View {
            @State var presented = false
            var body: some View {
                Color.clear.onAppear { presented = true }
                    .sheet(isPresented: $presented) {
                        BrowserAddressEditorSheet(initialText: "电影", initialURL: "https://example.com",
                                                  onOpen: { _ in }, onOpenURL: { _ in }, onVoiceInput: {})
                    }
            }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Harness())
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previousWindow?.makeKeyAndVisible() }
        func field(in view: UIView) -> PresentationSearchField.Field? {
            if let value = view as? PresentationSearchField.Field { return value }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        var candidate: PresentationSearchField.Field?
        for _ in 0..<100 {
            candidate = field(in: window)
            if candidate?.isFirstResponder == true, candidate?.selectedTextRange?.isEmpty == false { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let input = try XCTUnwrap(candidate)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertEqual(input.text(in: try XCTUnwrap(input.selectedTextRange)), "电影")
        input.insertText("小说")
        input.sendActions(for: .editingChanged)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(input.text, "小说", "Typing should replace the selected query")
        let caret = try XCTUnwrap(input.position(from: input.beginningOfDocument, offset: 1))
        input.selectedTextRange = input.textRange(from: caret, to: caret)
        input.selectInitialText()
        XCTAssertEqual(input.offset(from: input.beginningOfDocument,
                                    to: try XCTUnwrap(input.selectedTextRange).start), 1)
        input.resignFirstResponder()
        input.becomeFirstResponder()
        try await Task.sleep(for: .milliseconds(100))
        let selection = try XCTUnwrap(input.selectedTextRange)
        XCTAssertTrue(selection.isEmpty, "Re-focusing must not select everything again")
        input.resignFirstResponder()
        window.rootViewController?.dismiss(animated: false)
        try await Task.sleep(for: .milliseconds(300))
    }
    func testQueryClearRequestRestoresKeyboardFocus() async throws {
        final class Model: ObservableObject {
            @Published var text = "original query"
            @Published var focusRequest = 0
        }
        struct Harness: View {
            @ObservedObject var model: Model
            var body: some View {
                PresentationSearchField(text: $model.text, placeholder: "Search",
                                        focusRequest: model.focusRequest)
            }
        }
        let model = Model()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Harness(model: model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func findField(in view: UIView) -> PresentationSearchField.Field? {
            if let input = view as? PresentationSearchField.Field { return input }
            return view.subviews.lazy.compactMap { findField(in: $0) }.first
        }
        var candidate: PresentationSearchField.Field?
        for _ in 0..<100 {
            candidate = findField(in: window)
            if candidate?.isFirstResponder == true { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let input = try XCTUnwrap(candidate)
        input.resignFirstResponder()
        model.text = ""
        model.focusRequest += 1
        for _ in 0..<100 {
            if input.isFirstResponder && input.text == "" { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(input.isFirstResponder, "Clearing from another field must restore query focus")
        XCTAssertEqual(input.text, "")
        input.insertText("new query")
        input.sendActions(for: .editingChanged)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.text, "new query")
        XCTAssertTrue(try XCTUnwrap(input.selectedTextRange).isEmpty,
                      "A clear request must not reselect later edits")
    }

    func testCapturePreviewFitsLargeImageInsideItsDisplayArea() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 2000)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 2000))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebPageCapturePreview(
            result: WebPageCaptureResult(image: image, mode: .viewport, wasHeightLimited: false)))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await Task.sleep(for: .milliseconds(300))
        window.layoutIfNeeded()
        func findImage(in view: UIView) -> UIImageView? {
            if let view = view as? UIImageView, view.image === image { return view }
            return view.subviews.lazy.compactMap { findImage(in: $0) }.first
        }
        let preview = try XCTUnwrap(findImage(in: window))
        let frame = preview.convert(preview.bounds, to: window)
        XCTAssertGreaterThan(frame.width, 100)
        XCTAssertLessThanOrEqual(frame.width, window.bounds.width - 32)
        XCTAssertGreaterThanOrEqual(frame.minX, 16)
        XCTAssertGreaterThan(frame.minY, window.safeAreaInsets.top + 44)
        XCTAssertLessThan(frame.maxY, window.bounds.height - window.safeAreaInsets.bottom - 44)
    }

    func testAdaptiveActionsStackWithoutClippingAndRespectRightToLeft() async throws {
        final class Frames { var values: [Int: CGRect] = [:] }
        let frames = Frames()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func render(width: CGFloat, large: Bool, rtl: Bool) async throws -> [CGRect] {
            frames.values = [:]
            let row = AdaptiveActionRow {
                ForEach(0..<2) { index in
                    Button(index == 0 ? "Restore default toolbar" : "Save") {}
                        .buttonStyle(CompactActionButtonStyle(prominent: index == 1, fillsHeight: true))
                        .background {
                            GeometryReader { geometry in
                                Color.clear.onAppear { frames.values[index] = geometry.frame(in: .global) }
                            }
                        }
                }
            }
            .frame(width: width)
            .environment(\.dynamicTypeSize, large ? .accessibility1 : .large)
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            window.rootViewController = UIHostingController(rootView: row)
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(200))
            return try [XCTUnwrap(frames.values[0]), XCTUnwrap(frames.values[1])]
        }
        let stacked = try await render(width: 280, large: true, rtl: false)
        XCTAssertLessThanOrEqual(stacked[0].maxY, stacked[1].minY)
        for frame in stacked {
            XCTAssertEqual(frame.width, 280, accuracy: 1)
            XCTAssertGreaterThanOrEqual(frame.height, 44)
        }
        let horizontal = try await render(width: 390, large: false, rtl: false)
        XCTAssertLessThan(horizontal[0].minX, horizontal[1].minX)
        XCTAssertEqual(horizontal[0].height, horizontal[1].height, accuracy: 1)
        let reversed = try await render(width: 390, large: false, rtl: true)
        XCTAssertGreaterThan(reversed[0].minX, reversed[1].minX)
        XCTAssertEqual(reversed[0].height, reversed[1].height, accuracy: 1)
    }

}
