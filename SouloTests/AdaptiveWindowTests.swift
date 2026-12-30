import CoreData
import SwiftUI
import XCTest
import Combine
@testable import Soulo

@MainActor
final class AdaptiveWindowTests: XCTestCase {
    func testHomePinyinCompositionSurvivesSuggestionAndLayoutUpdates() async throws {
        try await withHomeSearch { search, window in
            let field = try XCTUnwrap(self.findField(in: window))
            XCTAssertLessThan(field.bounds.height, 40, "The native field must not stretch the search capsule")
            XCTAssertTrue(field.becomeFirstResponder())
            for syllable in ["n", "ni", "ni'h", "ni'hao"] {
                field.setMarkedText(syllable, selectedRange: NSRange(location: syllable.utf16.count, length: 0))
                field.sendActions(for: .editingChanged)
                search.suggestions = ["你好", "你好世界"]
                window.setNeedsLayout()
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertTrue(self.findField(in: window) === field)
                XCTAssertTrue(field.isFirstResponder)
                let marked = try XCTUnwrap(field.markedTextRange, "A parent update must not commit a pinyin letter")
                XCTAssertEqual(field.text(in: marked), syllable)
            }
            field.insertText("你好")
            field.unmarkText()
            field.sendActions(for: .editingChanged)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(field.text, "你好")
            XCTAssertEqual(search.searchText, "你好")
        }
    }

    func testHomeTypingDoesNotPublishWholeBrowserStatePerKeystroke() async throws {
        try await withHomeSearch { search, window in
            let field = try XCTUnwrap(self.findField(in: window))
            XCTAssertTrue(field.becomeFirstResponder())
            try await Task.sleep(for: .milliseconds(200))
            var publications = 0
            let subscription = search.objectWillChange.sink { publications += 1 }
            defer { subscription.cancel() }
            for letter in "typinglatency" {
                field.insertText(String(letter))
                field.sendActions(for: .editingChanged)
                try await Task.sleep(for: .milliseconds(20))
            }
            print("PERF home typing: browser_publications=\(publications), characters=13")
            XCTAssertEqual(field.text, "typinglatency")
            XCTAssertEqual(search.searchText, "typinglatency")
            XCTAssertEqual(publications, 0, "Typing should update the search controls, not invalidate the whole browser root")
        }
    }

    // An installed HTML home can replace the native field entirely. Use an
    // isolated layout and toolbar without changing the current user's home.
    private func nativeHome() throws -> some View {
        let name = "native-home-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        return HomeView(homeToolbar: HomeToolbarConfigurationService(defaults: defaults),
                        customization: CustomizationLibrary(root: root))
            .defaultAppStorage(defaults)
    }

    private func withHomeSearch(_ action: (SearchViewModel, UIWindow) async throws -> Void) async throws {
        let scene = try await activeScene()
        let previous = scene.keyWindow
        let search = SearchViewModel()
        let key = "input-regression-\(UUID())"
        UserDefaults.standard.set(Data(), forKey: key)
        let tabs = TabManager(storageKey: key)
        let host = UIHostingController(rootView: AnyView(try nativeHome()
            .environmentObject(search).environmentObject(tabs)
            .environmentObject(LanguageManager.shared).environmentObject(ThemeManager.shared)
            .environmentObject(WallpaperManager.shared).environment(\.managedObjectContext, (try makeLayoutContainer()).mainContext)))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            host.rootView = AnyView(EmptyView())
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            search.clearSuggestions()
            UserDefaults.standard.removeObject(forKey: key)
        }
        try await Task.sleep(for: .milliseconds(300))
        try await action(search, window)
    }

    // Keep the fixture's store alive while hosting controllers unmount.
    private static var layoutContainer: LibraryStore?

    private func makeLayoutContainer() throws -> LibraryStore {
        if let container = Self.layoutContainer { return container }
        let container = try LibraryStore(inMemory: true)
        Self.layoutContainer = container
        return container
    }

    func testWallpaperExportFillsWideAndTallLocalCanvasesAtTheirDisplayScale() throws {
        let source = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 320)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 320))
        }
        for size in [CGSize(width: 400, height: 180), CGSize(width: 180, height: 400)] {
            let result = try XCTUnwrap(WallpaperCropRenderer.render(
                source, canvasSize: size, displayScale: 2, zoom: 1, offset: .zero
            ))
            XCTAssertEqual(result.size, size)
            let cgImage = try XCTUnwrap(result.cgImage)
            XCTAssertEqual(cgImage.width, Int(size.width * 2))
            XCTAssertEqual(cgImage.height, Int(size.height * 2))
            // A portrait image must fill even a wide canvas without black side bands.
            for point in [CGPoint(x: 2, y: 2), CGPoint(x: cgImage.width - 3, y: cgImage.height - 3)] {
                let pixel = try rgba(cgImage, at: point)
                XCTAssertGreaterThan(pixel[1], 245)
                XCTAssertLessThan(pixel[0], 10)
            }
        }
        XCTAssertNil(WallpaperCropRenderer.render(source, canvasSize: .zero, displayScale: 2, zoom: 1, offset: .zero))
    }

    func testWallpaperExportMatchesZoomedOutPreviewBackground() throws {
        let source = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let result = try XCTUnwrap(WallpaperCropRenderer.render(
            source, canvasSize: CGSize(width: 200, height: 200), displayScale: 1,
            zoom: 0.5, offset: CGSize(width: 20, height: 0)
        )?.cgImage)
        XCTAssertEqual(try rgba(result, at: CGPoint(x: 5, y: 100)), [0, 0, 0, 255])
        XCTAssertGreaterThan(try rgba(result, at: CGPoint(x: 100, y: 100))[1], 245)
    }

    func testWindowReaderUsesMountedWindowAndUpdatesAfterResize() async throws {
        let scene = try await activeScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        var reportedWindow: UIWindow?
        var reportedBounds = CGRect.zero
        window.rootViewController = UIHostingController(rootView:
            Color.clear.background(ViewWindowReader { current in
                reportedWindow = current
                reportedBounds = current?.bounds ?? .zero
            })
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(reportedWindow === window)
        XCTAssertEqual(reportedBounds, window.bounds)
        window.frame.size = CGSize(width: 720, height: 500)
        window.setNeedsLayout()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(reportedBounds.size, CGSize(width: 720, height: 500))
        let diagnostics = FeedbackDiagnostics.capture(in: window).values
        XCTAssertTrue(try XCTUnwrap(diagnostics["screen"]).contains("window 720 × 500 pt"))
        XCTAssertEqual(FeedbackDiagnostics.capture().values["screen"], "unavailable")
    }

    func testHomeSearchKeepsFieldFocusAndSelectionAcrossSizeClassChanges() async throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Trait override fixtures require iOS 17") }
        let scene = try await activeScene()
        let previous = scene.keyWindow
        let wallpaper = WallpaperManager.shared
        let oldSource = wallpaper.source
        let savedSource = UserDefaults.standard.object(forKey: "wallpaper_source")
        wallpaper.source = .gradient
        let search = SearchViewModel()
        let storageKey = "adaptive-window-\(UUID().uuidString)"
        UserDefaults.standard.set(Data(), forKey: storageKey)
        let tabs = TabManager(storageKey: storageKey)
        let container = try makeLayoutContainer()
        let host = UIHostingController(rootView: AnyView(try nativeHome()
            .environmentObject(search)
            .environmentObject(tabs)
            .environmentObject(LanguageManager.shared)
            .environmentObject(ThemeManager.shared)
            .environmentObject(wallpaper)
            .environment(\.managedObjectContext, (container).mainContext)))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            host.rootView = AnyView(EmptyView())
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            wallpaper.source = oldSource
            if let savedSource { UserDefaults.standard.set(savedSource, forKey: "wallpaper_source") }
            else { UserDefaults.standard.removeObject(forKey: "wallpaper_source") }
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
        try await Task.sleep(for: .milliseconds(200))
        let field = try XCTUnwrap(findField(in: window))
        XCTAssertTrue(field.becomeFirstResponder())
        field.insertText("keep this query")
        field.sendActions(for: .editingChanged)
        let start = try XCTUnwrap(field.position(from: field.beginningOfDocument, offset: 5))
        let end = try XCTUnwrap(field.position(from: field.beginningOfDocument, offset: 9))
        field.selectedTextRange = field.textRange(from: start, to: end)
        for (size, horizontal, vertical) in [
            (CGSize(width: 750, height: 400), UIUserInterfaceSizeClass.compact, UIUserInterfaceSizeClass.compact),
            (CGSize(width: 700, height: 950), .regular, .regular),
            (CGSize(width: 320, height: 600), .compact, .regular)
        ] {
            host.traitOverrides.horizontalSizeClass = horizontal
            host.traitOverrides.verticalSizeClass = vertical
            window.frame.size = size
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertTrue(findField(in: window) === field, "Resizing must not recreate the field")
            XCTAssertTrue(field.isFirstResponder)
            XCTAssertEqual(search.searchText, "keep this query")
            XCTAssertEqual(field.text, "keep this query")
            let range = try XCTUnwrap(field.selectedTextRange)
            XCTAssertEqual(field.offset(from: field.beginningOfDocument, to: range.start), 5)
            XCTAssertEqual(field.offset(from: field.beginningOfDocument, to: range.end), 9)
        }
        // Unmount observations before restoring the previous application window.
        host.rootView = AnyView(EmptyView())
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
    }

    func testFullscreenBrowserRespectsUnequalSideSafeAreas() async throws {
        struct Harness: View {
            let speech = SpeechRecognitionService()
            var body: some View {
                SearchResultsView(speechService: speech)
            }
        }
        let defaults = UserDefaults.standard
        let shakeKey = AppConstants.StorageKeys.shakeAction
        let savedShake = defaults.object(forKey: shakeKey)
        let savedAdBlocking = defaults.object(forKey: "ad_block_enabled")
        defaults.set(BrowserShakeAction.fullscreen.rawValue, forKey: shakeKey)
        defaults.set(false, forKey: "ad_block_enabled") // Layout does not depend on rule preparation.
        let storageKey = "adaptive-browser-\(UUID().uuidString)"
        defaults.set(Data(), forKey: storageKey)
        let tabs = TabManager(storageKey: storageKey)
        let model = try XCTUnwrap(tabs.activeWebViewModel)
        let fixture = Data("<title>Fullscreen layout fixture</title><p>Browser content</p>".utf8)
        let fixtureURL = try XCTUnwrap(URL(string: "data:text/html;base64," + fixture.base64EncodedString()))
        model.loadURL(fixtureURL)
        let search = SearchViewModel()
        search.currentKeyword = "layout fixture"
        search.isSearching = true
        search.isSelectionSearch = true
        search.selectedPlatform = nil // Keep the local fixture in the active tab.
        let container = try makeLayoutContainer()
        let host = UIHostingController(rootView: AnyView(Harness()
            .environmentObject(search)
            .environmentObject(tabs)
            .environmentObject(LanguageManager.shared)
            .environmentObject(ThemeManager.shared)
            .environment(\.managedObjectContext, (container).mainContext)))
        let scene = try await activeScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame.size = CGSize(width: 750, height: 450)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            host.rootView = AnyView(EmptyView())
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            defaults.set(savedShake, forKey: shakeKey)
            if let savedAdBlocking { defaults.set(savedAdBlocking, forKey: "ad_block_enabled") }
            else { defaults.removeObject(forKey: "ad_block_enabled") }
            defaults.removeObject(forKey: storageKey)
        }
        // Empty tabs mount a WebView only when navigation needs one.
        let readyBy = ContinuousClock.now + .seconds(10)
        while model.webView == nil && ContinuousClock.now < readyBy {
            try await Task.sleep(for: .milliseconds(50))
        }
        let page = try XCTUnwrap(model.webView)
        func shakeController(in controller: UIViewController) -> DeviceShakeDetector.ShakeViewController? {
            if let detector = controller as? DeviceShakeDetector.ShakeViewController { return detector }
            return controller.children.lazy.compactMap { shakeController(in: $0) }.first
        }
        let shake = try XCTUnwrap(shakeController(in: host))
        XCTAssertTrue(shake.isEnabled)
        let enterFullscreen = try XCTUnwrap(shake.onShake)
        enterFullscreen()
        for (left, right) in [(CGFloat(80), CGFloat(12)), (CGFloat(12), CGFloat(80))] {
            host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: left, bottom: 0, right: right)
            window.layoutIfNeeded()
            let layoutDeadline = ContinuousClock.now + .seconds(3)
            var frame = page.convert(page.bounds, to: window)
            while (frame.minX < left - 1 || frame.maxX > window.bounds.width - right + 1)
                    && ContinuousClock.now < layoutDeadline {
                try await Task.sleep(for: .milliseconds(50))
                frame = page.convert(page.bounds, to: window)
            }
            XCTAssertGreaterThan(frame.width, 200)
            XCTAssertGreaterThanOrEqual(frame.minX, left - 1)
            XCTAssertLessThanOrEqual(frame.maxX, window.bounds.width - right + 1)
        }
        host.rootView = AnyView(EmptyView())
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
    }

    private func activeScene() async throws -> UIWindowScene {
        // On cold launches XCTest can start before the first scene activates.
        func foreground() -> UIWindowScene? {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while foreground() == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        return try XCTUnwrap(foreground())
    }

    private func findField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        return view.subviews.lazy.compactMap { self.findField(in: $0) }.first
    }

    private func rgba(_ image: CGImage, at point: CGPoint) throws -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -point.x, y: -point.y)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixel
    }
}
