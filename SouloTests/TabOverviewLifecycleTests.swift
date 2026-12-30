import XCTest
import SwiftUI
import WebKit
import Vision
@testable import Soulo

@MainActor final class TabOverviewLifecycleTests: XCTestCase {
    func testTabCropTracksOnlyTheExposedBrowserInset() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 800)
        for (inset, offset, expected): (CGFloat, CGFloat, CGFloat) in
            [(80, -80, 80), (80, -25, 25), (80, 30, 0), (80, -125, 80), (0, -50, 0)] {
            let rect = TabSnapshotQuality.contentRect(bounds: bounds, topInset: inset, offsetY: offset)
            XCTAssertEqual(rect.minY, expected)
            XCTAssertEqual(rect.maxY, bounds.maxY)
            XCTAssertEqual(rect.width, bounds.width)
        }
    }

    func testTabCropUsesTheVisibleHeaderWithoutDoubleCountingScrollInsets() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        for (reserved, offset, covered, expected): (CGFloat, CGFloat, CGFloat, CGFloat) in [
            (138, -138, 138, 138), // top of the document
            (138, -24, 138, 138),  // pinned header, partially scrolled
            (138, 106, 138, 138),  // pinned header over the scrolled document
            (138, 106, 47, 47),    // only the status bar is still visible
            (138, -90, 47, 90),    // remaining space exceeds the visible bars
            (138, 106, 0, 0),      // fullscreen
            (0, 0, 0, 0),          // web view already laid out below the header
            (0, 0, 900, 0)         // transient invalid geometry
        ] {
            let rect = TabSnapshotQuality.contentRect(bounds: bounds, topInset: reserved,
                                                      offsetY: offset, coveredTop: covered)
            XCTAssertEqual(rect, CGRect(x: 0, y: expected, width: 390, height: 844 - expected))
        }
    }

    func testLoadingFrameDoesNotReplaceTabPreview() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 390, height: 800))
        func cover(at point: CGPoint) -> UIImage {
            renderer.image { ctx in
                UIColor.systemIndigo.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 390, height: 800))
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: point, size: CGSize(width: 30, height: 30)))
            }
        }
        let loading = cover(at: CGPoint(x: 180, y: 385))
        XCTAssertTrue(WebPageCaptureService.containsPagePixels(loading))
        XCTAssertFalse(WebPageCaptureService.containsTabContent(loading))
        XCTAssertTrue(WebPageCaptureService.containsTabContent(cover(at: CGPoint(x: 30, y: 50))))
    }

    func testRapidGroupedScrollingKeepsLargeSnapshotDecodingBoundedAndResponsive() async throws {
        let app = UIApplication.shared
        for _ in 0..<40 where app.connectedScenes.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        let scene = try XCTUnwrap(app.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let defaults = UserDefaults.standard
        let oldMode = defaults.object(forKey: "tab_overview_grouped"), oldPrivate = defaults.object(forKey: "is_incognito")
        defaults.set(true, forKey: "tab_overview_grouped"); defaults.set(false, forKey: "is_incognito")
        let key = "many-tabs-scroll-\(UUID())"
        defaults.set(Data(#"{"tabs":[],"activeIndex":0}"#.utf8), forKey: key)
        let manager = TabManager(storageKey: key)
        let data = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1920, height: 2560)).image { context in
            UIColor.systemIndigo.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1920, height: 2560))
            UIColor.white.setFill()
            for y in stride(from: 100, to: 2400, by: 90) { context.fill(CGRect(x: 100, y: y, width: 1600, height: 24)) }
        }.jpegData(compressionQuality: 0.9))
        let directory = WebViewModel.snapshotDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        manager.tabs = try (0..<60).map { index in
            let tab = BrowserTab()
            tab.webViewModel.loadCachedURL(URL(string: "https://group\(index / 10).example.test/\(index)")!)
            tab.webViewModel.updateTitle("Large preview \(index)")
            try data.write(to: directory.appendingPathComponent(tab.id.uuidString + ".jpg"))
            return tab
        }
        let firstGroup = try XCTUnwrap(TabOverviewDomainGroup.make(from: manager.tabsForOverview).first)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: TabSwitcherOverlay(tabManager: manager,
            onSelectTab: { _ in }, onGoHome: {}, onDismiss: {}))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            manager.tabs.forEach { $0.webViewModel.deletePersistedSnapshot() }
            manager.saveToDisk(); defaults.removeObject(forKey: key)
            defaults.set(oldMode, forKey: "tab_overview_grouped"); defaults.set(oldPrivate, forKey: "is_incognito")
        }
        func scrollViews(_ view: UIView) -> [UIScrollView] {
            (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        let root = try XCTUnwrap(window.rootViewController?.view)
        root.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(250))
        let scroll = try XCTUnwrap(scrollViews(root).first { $0.contentSize.height > $0.bounds.height })
        var largestDelay = 0.0, previousTick = CACurrentMediaTime()
        for index in 0..<36 {
            let range = max(0, scroll.contentSize.height - scroll.bounds.height)
            scroll.setContentOffset(CGPoint(x: 0, y: CGFloat(index % 6) / 5 * range), animated: false)
            try await Task.sleep(for: .milliseconds(30))
            let now = CACurrentMediaTime(); largestDelay = max(largestDelay, now - previousTick); previousTick = now
        }
        scroll.setContentOffset(.zero, animated: false)
        // Wait for pending offscreen reads to cancel and visible previews to decode.
        for _ in 0..<40 where firstGroup.tabs.allSatisfy({ $0.webViewModel.snapshot == nil }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let decoded = manager.tabs.compactMap { $0.webViewModel.snapshot }
        XCTAssertTrue(firstGroup.tabs.contains { $0.webViewModel.snapshot != nil },
                      "The visible cards must recover their previews after a rapid scroll")
        XCTAssertLessThan(decoded.count, 30, "Offscreen previews must be evicted during repeated scrolling")
        XCTAssertTrue(decoded.allSatisfy { max($0.size.width * $0.scale, $0.size.height * $0.scale) <= 512 })
        XCTAssertLessThan(largestDelay, 1, "The main actor must keep processing scrolls and taps")
        XCTAssertTrue(manager.tabs.allSatisfy { $0.webViewModel.webView == nil })
        for tab in manager.tabs {
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(tab.id.uuidString + ".jpg")).count, data.count,
                           "Downsampling must not overwrite the original preview")
        }
        print("TAB OVERVIEW SCROLL: tabs=60, decoded=\(decoded.count), max_main_tick=\(largestDelay)s")
    }

    func testDomainGroupsPreserveTabOrderAndDoNotMergeUnrelatedHosts() throws {
        let urls: [String?] = ["https://www.example.com/a", "https://other.test", "http://example.com:8080/b",
            "https://alpha.github.io", "https://beta.github.io", "https://m.example.com", nil,
            "file:///tmp/notes.html", "http://127.0.0.1", "http://127.0.0.2", "https://example.com./c"]
        let tabs = urls.map { value in
            let tab = BrowserTab()
            if let value { tab.webViewModel.loadCachedURL(URL(string: value)!) }
            return tab
        }
        let groups = TabOverviewDomainGroup.make(from: tabs)
        XCTAssertEqual(groups.map(\.id), ["host:example.com", "host:other.test", "host:alpha.github.io", "host:beta.github.io",
            "host:m.example.com", "new-tabs", "local-files", "host:127.0.0.1", "host:127.0.0.2"])
        XCTAssertEqual(groups.first?.tabs.map(\.id), [tabs[0].id, tabs[2].id, tabs[10].id])
        XCTAssertEqual(groups.flatMap(\.tabs).count, tabs.count)
        XCTAssertTrue(tabs.allSatisfy { $0.webViewModel.webView == nil }, "Grouping must only read metadata")
    }

    func testClosingTheNewestCardDoesNotMoveItsRemainingDomainGroup() {
        let tabs = ["https://first.example/new", "https://second.example/new", "https://first.example/old", "https://second.example/old"].map { address in
            let tab = BrowserTab(); tab.webViewModel.loadCachedURL(URL(string: address)!); return tab
        }
        let initialOrder = TabOverviewDomainGroup.make(from: tabs).map(\.id)
        let groups = TabOverviewDomainGroup.make(from: Array(tabs.dropFirst()), preservingGroupOrder: initialOrder)
        XCTAssertEqual(groups.map(\.id), initialOrder)
        XCTAssertEqual(groups.first?.tabs.map(\.id), [tabs[2].id])
        let removed = TabOverviewDomainGroup.make(from: [tabs[1], tabs[3]], preservingGroupOrder: initialOrder)
        XCTAssertEqual(removed.map(\.id), ["host:second.example"])
    }

    func testOpenAndSuspendedExtensionPagesShareOneGroup() throws {
        let options = BrowserTab()
        options.webViewModel.loadCachedURL(try XCTUnwrap(URL(string: "webkit-extension://first/options.html")))
        let web = BrowserTab()
        web.webViewModel.loadCachedURL(try XCTUnwrap(URL(string: "https://first.example/extensions")))
        var suspended = BrowserTab()
        suspended.suspendedURL = try XCTUnwrap(URL(string: "webkit-extension://second/downloads.html"))
        let groups = TabOverviewDomainGroup.make(from: [options, web, suspended])
        XCTAssertEqual(groups.map(\.id), ["web-extensions", "host:first.example"])
        XCTAssertEqual(groups[0].tabs.map(\.id), [options.id, suspended.id])
        XCTAssertEqual(groups[0].tabIDsStillInGroup([web, suspended]), [suspended.id])
    }

    func testGroupedOverviewRendersBoundedPreviewsAcrossScreenSizesAndLanguages() async throws {
        let defaults = UserDefaults.standard
        let savedMode = defaults.object(forKey: "tab_overview_grouped")
        let savedPrivate = defaults.object(forKey: "is_incognito")
        let language = LanguageManager.shared.currentLanguage
        let key = "grouped-overview-\(UUID())"
        defaults.set(true, forKey: "tab_overview_grouped")
        defaults.set(false, forKey: "is_incognito")
        let manager = TabManager(storageKey: key)
        let sites: [(String, String, UIColor)] = [
            ("baidu.com", "城市漫游指南", .init(red: 0.28, green: 0.40, blue: 0.69, alpha: 1)),
            ("zhihu.com", "设计里的那些细节", .init(red: 0.16, green: 0.43, blue: 0.62, alpha: 1)),
            ("github.com", "SwiftUI collections", .init(red: 0.33, green: 0.32, blue: 0.45, alpha: 1)),
            ("wikipedia.org", "Architecture notes", .init(red: 0.48, green: 0.39, blue: 0.27, alpha: 1)),
            ("apple.com", "A closer look", .init(red: 0.31, green: 0.47, blue: 0.39, alpha: 1)),
            ("bilibili.com", "周末的观影清单", .init(red: 0.59, green: 0.34, blue: 0.43, alpha: 1)),
            ("douban.com", "Reading together", .init(red: 0.28, green: 0.46, blue: 0.38, alpha: 1)),
            ("developer.apple.com", "Platform documentation", .init(red: 0.35, green: 0.37, blue: 0.60, alpha: 1))]
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("SouloTabSnapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        manager.tabs = sites.flatMap { host, title, color in
            (0..<8).map { index in
                let tab = BrowserTab()
                tab.webViewModel.loadCachedURL(URL(string: "https://\(host)/article/\(index)")!)
                tab.webViewModel.updateTitle(index == 0 ? title : "\(title) · \(index + 1)")
                let image = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 600)).image { context in
                    UIColor(white: 0.97, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 320, height: 600))
                    color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 320, height: 220))
                    (title as NSString).draw(in: CGRect(x: 22, y: 36, width: 276, height: 100), withAttributes: [
                        .font: UIFont.systemFont(ofSize: 30, weight: .bold), .foregroundColor: UIColor.white])
                    (host as NSString).draw(at: CGPoint(x: 22, y: 166), withAttributes: [
                        .font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.white.withAlphaComponent(0.75)])
                    for line in 0..<7 {
                        UIColor(white: 0.82 + CGFloat(line % 2) * 0.05, alpha: 1).setFill()
                        context.fill(CGRect(x: 22, y: 250 + line * 27, width: line % 3 == 2 ? 190 : 276, height: 9))
                    }
                }
                try? image.jpegData(compressionQuality: 0.8)?.write(to: directory.appendingPathComponent("\(tab.id.uuidString).jpg"))
                return tab
            }
        }
        manager.activeTabIndex = manager.tabs.count - 1
        let firstPreview = try XCTUnwrap(manager.tabsForOverview.first?.webViewModel)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            manager.tabs.forEach { $0.webViewModel.deletePersistedSnapshot() }
            manager.saveToDisk(); defaults.removeObject(forKey: key)
            defaults.set(savedMode, forKey: "tab_overview_grouped")
            defaults.set(savedPrivate, forKey: "is_incognito")
            LanguageManager.shared.currentLanguage = language
        }
        for (code, size) in [("zh-Hans", CGSize(width: 402, height: 874)), ("en-US", CGSize(width: 320, height: 568)),
                             ("ar-SA", CGSize(width: 402, height: 874)), ("en-US", CGSize(width: 874, height: 402))] {
            manager.tabs.forEach { $0.webViewModel.releaseSnapshotMemory() }
            LanguageManager.shared.currentLanguage = code
            window.rootViewController = UIHostingController(rootView: TabSwitcherOverlay(
                tabManager: manager, onSelectTab: { _ in }, onGoHome: {}, onDismiss: {})
                .background(Color(red: 0.12, green: 0.13, blue: 0.16).ignoresSafeArea())
                .environment(\.colorScheme, .dark)
                .environment(\.layoutDirection, code == "ar-SA" ? .rightToLeft : .leftToRight)
                .environment(\.dynamicTypeSize, .large)
                .frame(width: size.width, height: size.height))
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(500))
            let view = try XCTUnwrap(window.rootViewController?.view)
            view.bounds = CGRect(origin: .zero, size: size); view.layoutIfNeeded()
            for _ in 0..<80 {
                if firstPreview.snapshot != nil { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            let image = UIGraphicsImageRenderer(size: size).image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            // Full-image OCR can miss the header among repeated thumbnail
            // text. This assertion concerns the top header.
            let headerRegion = CGRect(x: 0, y: 0.7, width: 1, height: 0.3)
            request.regionOfInterest = headerRegion
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
            // The same domain is also printed inside every preview. Vision's
            // reading order can put a thumbnail before the actual section header.
            let header = request.results?.filter {
                $0.topCandidates(1).first?.string.lowercased().contains("developer.") == true
            }.max { $0.boundingBox.midY < $1.boundingBox.midY }
            XCTAssertNotNil(header, "The newest domain group must be visible on opening: \(code)")
            if let header {
                let imageMidY = headerRegion.minY + header.boundingBox.midY * headerRegion.height
                XCTAssertGreaterThan(imageMidY, 0.70, "The newest domain starts at the top: \(code), \(size)")
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "grouped-tabs-\(code)-\(Int(size.width))"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertTrue(manager.tabs.allSatisfy { $0.webViewModel.webView == nil }, "Previews cannot activate WebKit")
            XCTAssertNotNil(firstPreview.snapshot, "A new preview view must recover the first screenshot after the previous view is removed: \(code)")
            XCTAssertLessThan(manager.tabs.filter { $0.webViewModel.snapshot != nil }.count, manager.tabs.count / 2,
                "Offscreen groups and cards must not decode every screenshot")
        }
    }

    func testLazyTabStripKeepsCompactHeightWithManyTabs() async throws {
        let key = "tab-strip-\(UUID())"
        let manager = TabManager(storageKey: key)
        for _ in 1..<100 { manager.createTab(switchTo: false) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        var measuredHeight: CGFloat = 0
        window.rootViewController = UIHostingController(rootView: VStack(spacing: 0) {
            BrowserTabBar(tabManager: manager, onNewTab: {})
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { measuredHeight = proxy.size.height }
                })
            Color.red
        })
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            manager.saveToDisk(); UserDefaults.standard.removeObject(forKey: key)
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertGreaterThan(measuredHeight, 30)
        XCTAssertLessThan(measuredHeight, 50, "Lazy tab layout must leave the page its vertical space")
    }

    func testRepeatedPreviewPreservesFileButChangesAndMissingFilesAreSaved() async throws {
        let id = UUID()
        let fixture = try await snapshotFixture(id: id, privateMode: false)
        let (model, web, _, _) = fixture
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        model.configureSnapshotPersistence(id: id, isPrivate: false)
        let testWeb = try XCTUnwrap(web as? TabSnapshotFixtureWebView)
        let file = WebViewModel.snapshotDirectory.appendingPathComponent(id.uuidString + ".jpg")
        func capture(_ color: UIColor) async throws -> (Data, UInt64) {
            testWeb.blankSnapshot = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 500)).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 300, height: 500))
                color.setFill()
                context.fill(CGRect(x: 30, y: 40, width: 240, height: 300))
            }
            await model.captureSnapshot(afterScreenUpdates: true)
            // The production read queues behind the asynchronous save.
            model.releaseSnapshotMemory()
            await model.loadSnapshotIfNeeded()
            XCTAssertNotNil(model.snapshot)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            return (try Data(contentsOf: file), try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber).uint64Value)
        }
        let first = try await capture(.red)
        let same = try await capture(.red)
        XCTAssertEqual(same.0, first.0)
        XCTAssertEqual(same.1, first.1)
        let changed = try await capture(.blue)
        XCTAssertNotEqual(changed.0, first.0)
        try FileManager.default.removeItem(at: file)
        let recovered = try await capture(.blue)
        XCTAssertEqual(recovered.0, changed.0)
    }

    func testRetiringCardCannotEvictItsReplacementOrAnActiveHandoff() {
        let model = WebViewModel()
        let first = UUID(), replacement = UUID()
        let image = UIImage()
        model.snapshot = image
        model.showOverviewCard(first)
        model.showOverviewCard(replacement)
        model.hideOverviewCard(first, isActive: false)
        XCTAssertTrue(model.snapshot === image)
        model.hideOverviewCard(replacement, isActive: false)
        XCTAssertNil(model.snapshot)

        model.showOverviewCard(first)
        model.snapshot = image
        model.showSnapshotWhileRestoring = true
        model.hideOverviewCard(first, isActive: false)
        XCTAssertTrue(model.snapshot === image)
        model.releaseSnapshotMemory()
        XCTAssertNil(model.snapshot, "Explicit eviction must still override a handoff")
    }

    func testQuickReopenReusesPublicPreviewButNeverDefersPrivacyOrMemoryEviction() async throws {
        let id = UUID()
        let model = WebViewModel()
        model.configureSnapshotPersistence(id: id, isPrivate: false)
        defer { model.deletePersistedSnapshot() }
        let preview = UIImage()
        model.snapshot = preview
        let first = UUID(), second = UUID()
        model.showOverviewCard(first)
        model.hideOverviewCard(first, isActive: false, keepForQuickReopen: true)
        XCTAssertTrue(model.snapshot === preview)
        model.showOverviewCard(second)
        let dismissed = WebViewModel()
        dismissed.configureSnapshotPersistence(id: UUID(), isPrivate: false)
        defer { dismissed.deletePersistedSnapshot() }
        dismissed.snapshot = preview
        dismissed.showOverviewCard(first)
        dismissed.hideOverviewCard(first, isActive: false, keepForQuickReopen: true)
        try await Task.sleep(for: .milliseconds(2150))
        XCTAssertNil(dismissed.snapshot)
        XCTAssertTrue(model.snapshot === preview, "The previous card must not evict the new one")
        model.hideOverviewCard(second, isActive: false, keepForQuickReopen: true)
        model.releaseSnapshotMemory()
        XCTAssertNil(model.snapshot)

        let privateModel = WebViewModel()
        privateModel.configureSnapshotPersistence(id: UUID(), isPrivate: true)
        defer { privateModel.deletePersistedSnapshot() }
        privateModel.snapshot = preview
        privateModel.showOverviewCard(first)
        privateModel.hideOverviewCard(first, isActive: false, keepForQuickReopen: true)
        XCTAssertNil(privateModel.snapshot)
    }

    func testSnapshotLoadsOnDemandAndCanBeEvictedWithoutLosingDiskPreview() async throws {
        let wasPrivate = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        defer { UserDefaults.standard.set(wasPrivate, forKey: "is_incognito") }
        let id = UUID()
        // Save through the production queue after the privacy transition. A
        // direct fixture write can race the app's asynchronous snapshot purge.
        let fixture = try await snapshotFixture(id: id, privateMode: false)
        defer { closeSnapshotFixture(fixture); fixture.0.deletePersistedSnapshot() }
        await fixture.0.captureSnapshot()
        XCTAssertNotNil(fixture.0.snapshot)
        fixture.0.releaseSnapshotMemory()
        fixture.0.releaseWebViewRuntime()
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("SouloTabSnapshots", isDirectory: true)
        let file = directory.appendingPathComponent("\(id.uuidString).jpg")
        let model = WebViewModel()
        model.configureSnapshotPersistence(id: id)
        XCTAssertNil(model.snapshot, "Restoring tab metadata must not read every preview")
        await model.loadSnapshotIfNeeded(maximumPixelSize: 512)
        let compact = try XCTUnwrap(model.snapshot)
        XCTAssertLessThanOrEqual(max(compact.size.width, compact.size.height), 512)
        await model.loadSnapshotIfNeeded()
        let focused = try XCTUnwrap(model.snapshot)
        XCTAssertGreaterThan(focused.size.width, compact.size.width)
        await model.loadSnapshotIfNeeded(maximumPixelSize: 512)
        XCTAssertTrue(model.snapshot === focused)
        model.releaseSnapshotMemory()
        XCTAssertNil(model.snapshot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        await model.loadSnapshotIfNeeded()
        XCTAssertNotNil(model.snapshot, "A visible card must recover its preview after eviction")
        model.releaseSnapshotMemory()
        model.loadCachedURL(try XCTUnwrap(URL(string: "https://example.com/restored")))
        await model.loadSnapshotIfNeeded(forRestoration: true)
        XCTAssertTrue(model.showSnapshotWhileRestoring, "The active restored page keeps its preview until content appears")
    }

    func testBlankWebKitCaptureDoesNotReplaceTheCoverAndAnOldBlankCacheIsIgnored() async throws {
        let savedMode = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        defer { UserDefaults.standard.set(savedMode, forKey: "is_incognito") }

        let id = UUID()
        let fixture = try await snapshotFixture(id: id, privateMode: false)
        let (model, web, _, _) = fixture
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        await model.captureSnapshot(afterScreenUpdates: true)
        let previous = try XCTUnwrap(model.snapshot)

        let snapshotWeb = try XCTUnwrap(web as? TabSnapshotFixtureWebView)
        let blank = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 500)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 500))
        }
        snapshotWeb.blankSnapshot = blank
        let completed = expectation(description: "Blank callback was handled")
        model.takeSnapshot { completed.fulfill() }
        web.removeFromSuperview()
        await fulfillment(of: [completed], timeout: 5)
        XCTAssertTrue(model.snapshot === previous)

        model.releaseSnapshotMemory()
        await model.loadSnapshotIfNeeded()
        XCTAssertTrue(try WebPageCaptureService.containsPagePixels(XCTUnwrap(model.snapshot)))

        let blankID = UUID()
        let oldModel = WebViewModel()
        oldModel.configureSnapshotPersistence(id: blankID)
        defer { oldModel.deletePersistedSnapshot() }
        let oldFile = WebViewModel.snapshotDirectory.appendingPathComponent("\(blankID.uuidString).jpg")
        try XCTUnwrap(blank.jpegData(compressionQuality: 0.8)).write(to: oldFile, options: .atomic)
        await oldModel.loadSnapshotIfNeeded()
        XCTAssertNil(oldModel.snapshot)
    }

    func testVisitedTabPreviewSurvivesRuntimeEvictionAndRestart() async throws {
        let savedMode = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        defer { UserDefaults.standard.set(savedMode, forKey: "is_incognito") }
        let id = UUID()
        let fixture = try await snapshotFixture(id: id, privateMode: false)
        let (model, web, window, previous) = fixture
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        await model.captureSnapshot()
        XCTAssertNotNil(model.snapshot)
        model.releaseSnapshotMemory()
        model.releaseWebViewRuntime()
        web.removeFromSuperview()
        let restored = WebViewModel()
        restored.configureSnapshotPersistence(id: id)
        await restored.loadSnapshotIfNeeded()
        XCTAssertNotNil(restored.snapshot, "A suspended or restarted tab must recover its screenshot without loading the website")
        let expected = TabSnapshotQuality.pixelSize(CGSize(width: web.bounds.width * window.screen.scale,
            height: web.bounds.height * window.screen.scale), isPad: UIDevice.current.userInterfaceIdiom == .pad)
        XCTAssertEqual(try XCTUnwrap(restored.snapshot?.size.width), expected.width, accuracy: 2)
        let cg = try XCTUnwrap(restored.snapshot?.cgImage)
        var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: cg.width, height: cg.height,
            bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let center = (cg.height / 2 * cg.width + cg.width / 2) * 4
        XCTAssertGreaterThan(Int(pixels[center + 2]), Int(pixels[center]) + 20,
            "The persisted screenshot must contain the purple page, not an empty WebKit frame")
        XCTAssertLessThan(Int(pixels[center + 1]), Int(pixels[center]) - 20)
        let attachment = XCTAttachment(image: try XCTUnwrap(restored.snapshot))
        attachment.name = "persisted-tab-preview"; attachment.lifetime = .keepAlways; add(attachment)
        withExtendedLifetime((window, previous)) {}
    }

    func testPrivatePreviewSurvivesMemoryEvictionWithoutWritingToDisk() async throws {
        let savedMode = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(true, forKey: "is_incognito")
        defer { UserDefaults.standard.set(savedMode, forKey: "is_incognito") }
        let id = UUID()
        let fixture = try await snapshotFixture(id: id, privateMode: true)
        let (model, _, _, _) = fixture
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        await model.captureSnapshot()
        model.releaseSnapshotMemory()
        model.releaseWebViewRuntime()
        await model.loadSnapshotIfNeeded()
        XCTAssertNotNil(model.snapshot, "Private cards retain a compressed in-memory preview")
        for directory in [FileManager.SearchPathDirectory.cachesDirectory, .applicationSupportDirectory] {
            let base = try XCTUnwrap(FileManager.default.urls(for: directory, in: .userDomainMask).first)
            XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent("SouloTabSnapshots/\(id.uuidString).jpg").path))
        }
        let fresh = WebViewModel(); fresh.configureSnapshotPersistence(id: id)
        await fresh.loadSnapshotIfNeeded()
        XCTAssertNil(fresh.snapshot, "A separate private runtime must not recover disk data")
    }

    private typealias SnapshotFixture = (WebViewModel, WKWebView, UIWindow, UIWindow?)

    func testFirstPaintSavesCoverWhileAResourceKeepsThePageLoading() async throws {
        // A heading alone can stay unpainted in stock WebKit while the image is pending.
        let article = String(repeating: "<p>This visible paragraph precedes a slow image.</p>", count: 8)
        try await checkFirstPaintCover(article: article)
    }

    func testSparsePageSavesCoverWhenWebKitFinallyPaints() async throws {
        try await checkFirstPaintCover(article: "")
    }

    private func checkFirstPaintCover(article: String) async throws {
        let savedMode = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        defer { UserDefaults.standard.set(savedMode, forKey: "is_incognito") }
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/page.html": Data("""
            <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
            <title>Visible before load</title><body style="background:#663399;color:white;min-height:100vh">
            <h1>Content is already visible</h1>\(article)<img src="/pending.jpg" width="10" height="10"></body>
            """.utf8), "/pending.jpg": Data([0])], heldPaths: ["/pending.jpg"])
        let url = try await server.start().appendingPathComponent("page.html")
        defer { server.stop() }
        let id = UUID()
        let model = WebViewModel(); model.configureSnapshotPersistence(id: id); model.loadURL(url)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WebViewRepresentable(viewModel: model))
        window.makeKeyAndVisible()
        defer {
            model.releaseWebViewRuntime(); model.deletePersistedSnapshot()
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
        }
        var released = false
        if article.isEmpty {
            for _ in 0..<300 where !model.hasVisibleContent {
                try await Task.sleep(for: .milliseconds(25))
            }
            try await Task.sleep(for: .seconds(1))
            let web = try XCTUnwrap(model.webView)
            XCTAssertTrue(web.isLoading)
            // Only allow the short fixture to finish if it still has no painted pixels.
            // A visible heading, like the article above, must get a cover before load.
            if WebPageCaptureService.drawVisibleRect(web.bounds, from: web) == nil {
                XCTAssertNil(model.snapshot, "Never persist a blank surface")
                server.releaseDownloads()
                released = true
            }
        }
        for _ in 0..<600 {
            if model.snapshot != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(model.hasVisibleContent)
        if !released {
            XCTAssertTrue(model.webView?.isLoading == true, "The held image must prevent didFinish")
        }
        let preview = try XCTUnwrap(model.snapshot, "A painted page needs a cover")
        let colors = try XCTUnwrap(WebPageEdgePalette.edgeColors(preview, base: .white))
        let background = WebPageEdgePalette.dominant(colors)
        XCTAssertGreaterThan(background.blue, background.green + 0.2, "The cover must contain the purple page")
        model.releaseWebViewRuntime(); model.releaseSnapshotMemory()
        let restored = WebViewModel(); restored.configureSnapshotPersistence(id: id)
        await restored.loadSnapshotIfNeeded()
        XCTAssertNotNil(restored.snapshot, "First-paint covers must survive restart without opening the page")
        XCTAssertNil(restored.webView)
    }

    func testPendingFirstPaintCaptureIsCancelledWhenDocumentChanges() async throws {
        let fixture = try await snapshotFixture(id: UUID(), privateMode: true)
        let model = fixture.0
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        model.hasInstalledWebViewScripts = true
        model.markPageContentVisible()
        model.beginPageNavigation()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(model.snapshot, "The previous document's delayed capture must not run in a new navigation")
        model.markPageContentVisible()
        for _ in 0..<600 {
            if model.snapshot != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotNil(model.snapshot)
    }

    func testReturningToWarmTabKeepsPreviewThroughBlankFrames() async throws {
        let fixture = try await snapshotFixture(id: UUID(), privateMode: true)
        let model = fixture.0
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        let web = try XCTUnwrap(fixture.1 as? TabSnapshotFixtureWebView)
        let parent = try XCTUnwrap(web.superview)
        model.markPageContentVisible()
        await model.captureSnapshot()
        let cover = try XCTUnwrap(model.snapshot)
        let blank = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 80)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 80))
        }
        model.prepareTabSwitch()
        XCTAssertNil(model.tabSwitchID, "A visible web view must never be covered")
        web.removeFromSuperview()
        model.prepareTabSwitch()
        let first = try XCTUnwrap(model.tabSwitchID)
        web.probeFrames = [blank, blank, cover]
        parent.addSubview(web)
        await model.waitForTabPaint(first)
        XCTAssertTrue(web.probeFrames.isEmpty, "Wait for content, not just the first reply")
        XCTAssertNil(model.tabSwitchID)
        XCTAssertTrue(model.snapshot === cover, "Small paint probes are never saved as tab covers")

        web.removeFromSuperview()
        model.prepareTabSwitch()
        let second = try XCTUnwrap(model.tabSwitchID)
        await model.waitForTabPaint(first)
        XCTAssertEqual(model.tabSwitchID, second, "A stale task cannot remove a new cover")
        model.recordDocumentInteraction(in: web)
        XCTAssertNil(model.tabSwitchID)
        model.prepareTabSwitch()
        XCTAssertNotNil(model.tabSwitchID)
        model.beginPageNavigation()
        XCTAssertNil(model.tabSwitchID)
    }

    func testSwitcherCoalescesCapturesAndReusesOnlyMatchingViewport() async throws {
        let fixture = try await snapshotFixture(id: UUID(), privateMode: true)
        let model = fixture.0
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        let web = try XCTUnwrap(fixture.1 as? TabSnapshotFixtureWebView)
        web.holdNextSnapshot = true
        model.refreshOverviewSnapshot(afterScreenUpdates: true)
        let reply = try XCTUnwrap(web.heldSnapshot)
        model.refreshOverviewSnapshot(afterScreenUpdates: false)
        let image = UIGraphicsImageRenderer(size: web.bounds.size).image { context in
            UIColor.white.setFill()
            context.fill(web.bounds)
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: web.bounds.width, height: 120))
        }
        reply(image, nil)
        await model.waitForSnapshotCapture()
        XCTAssertNotNil(model.snapshot)
        model.markPageContentVisible()
        XCTAssertEqual(model.matchingOverviewRect(in: web), web.bounds)
        XCTAssertEqual(web.snapshotCount, 1)
        model.refreshOverviewSnapshot(afterScreenUpdates: true)
        XCTAssertEqual(web.snapshotCount, 1)
        web.frame.size.height -= 80
        XCTAssertNil(model.matchingOverviewRect(in: web))
        model.refreshOverviewSnapshot(afterScreenUpdates: true)
        XCTAssertEqual(web.snapshotCount, 2)
        await model.waitForSnapshotCapture()
    }

    func testMissingWebKitSnapshotReplyReleasesWaitersAndIgnoresLateImage() async throws {
        let fixture = try await snapshotFixture(id: UUID(), privateMode: true)
        let model = fixture.0
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        let web = try XCTUnwrap(fixture.1 as? TabSnapshotFixtureWebView)
        let finished = expectation(description: "Both preview requests finish")
        finished.expectedFulfillmentCount = 2
        web.holdNextSnapshot = true
        model.takeSnapshot { finished.fulfill() }
        let late = try XCTUnwrap(web.heldSnapshot)
        // A second request must be serviced even if WebKit never replies to the first.
        model.takeSnapshot { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 6)
        let latest = try XCTUnwrap(model.snapshot)
        late(latest, nil)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(model.snapshot === latest, "A late callback must not replace the current preview")
    }

    func testClearingPreviewsCoversOtherWindowsAndHiddenGroupsWithoutChangingThePage() async throws {
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: "is_incognito")
        let keys = ["preview-source-\(UUID())", "preview-other-\(UUID())"]
        defaults.set(false, forKey: "is_incognito")
        for key in keys { defaults.set(Data(#"{"tabs":[],"activeIndex":0}"#.utf8), forKey: key) }
        defer {
            defaults.set(old, forKey: "is_incognito")
            keys.forEach { defaults.removeObject(forKey: $0) }
        }
        let manager = TabManager(storageKey: keys[0])
        let other = TabManager(storageKey: keys[1])
        let regular = try XCTUnwrap(manager.activeWebViewModel)
        let secondWindow = try XCTUnwrap(other.activeWebViewModel)
        regular.snapshot = UIImage()
        secondWindow.snapshot = UIImage()
        defaults.set(true, forKey: "is_incognito")
        XCTAssertTrue(manager.synchronizePrivacyMode())
        let hidden = try XCTUnwrap(manager.activeWebViewModel)
        hidden.snapshot = UIImage()
        let document = hidden.snapshotDocumentGeneration
        _ = try await StorageUsageService.clear(.tabSnapshots, tabManager: manager)
        XCTAssertNil(regular.snapshot)
        XCTAssertNil(secondWindow.snapshot)
        XCTAssertNil(hidden.snapshot)
        XCTAssertEqual(hidden.snapshotDocumentGeneration, document, "A preview purge is not a navigation")
    }

    func testClearingPreviewsRejectsLateWebKitReplyButAllowsNewCapture() async throws {
        let fixture = try await snapshotFixture(id: UUID(), privateMode: true)
        let model = fixture.0
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        let web = try XCTUnwrap(fixture.1 as? TabSnapshotFixtureWebView)
        await model.captureSnapshot()
        let saved = try XCTUnwrap(model.snapshot)
        web.holdNextSnapshot = true
        model.takeSnapshot()
        let late = try XCTUnwrap(web.heldSnapshot)
        let document = model.snapshotDocumentGeneration
        model.clearSnapshotCache()
        late(saved, nil)
        await model.waitForSnapshotCapture()
        await model.loadSnapshotIfNeeded()
        XCTAssertNil(model.snapshot)
        XCTAssertEqual(model.snapshotDocumentGeneration, document)
        await model.captureSnapshot()
        XCTAssertNotNil(model.snapshot)
    }

    func testEvictionDuringCaptureStillSavesCoverWithoutRetainingDecodedImage() async throws {
        let savedMode = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        defer { UserDefaults.standard.set(savedMode, forKey: "is_incognito") }
        let fixture = try await snapshotFixture(id: UUID(), privateMode: false)
        let model = fixture.0
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        let captured = expectation(description: "Captured after eviction")
        model.takeSnapshot { captured.fulfill() }
        model.releaseSnapshotMemory()
        await fulfillment(of: [captured], timeout: 5)
        XCTAssertNil(model.snapshot, "A completed capture must respect decoded-image eviction")
        await model.loadSnapshotIfNeeded()
        XCTAssertNotNil(model.snapshot, "Evicting during a capture must not lose the only cover")
    }

    func testFailedPageCoverPersistsAndPrivateErrorsStayInMemory() async throws {
        let savedMode = UserDefaults.standard.object(forKey: "is_incognito")
        defer { UserDefaults.standard.set(savedMode, forKey: "is_incognito") }
        for privateMode in [false, true] {
            UserDefaults.standard.set(privateMode, forKey: "is_incognito")
            let id = UUID()
            let model = WebViewModel(); model.configureSnapshotPersistence(id: id)
            defer { model.deletePersistedSnapshot() }
            model.loadCachedURL(try XCTUnwrap(URL(string: "https://unreachable.example/article?query=full-address")))
            model.setError(LanguageManager.shared.localizedString("error_ssl"))
            await model.captureSnapshot()
            let image = try XCTUnwrap(model.snapshot, "Native failure pages need a cover even without a WebView")
            try assertCoverContainsAddress(image, host: "unreachable.example")
            let attachment = XCTAttachment(image: image)
            attachment.name = privateMode ? "private-error-cover" : "saved-error-cover"
            attachment.lifetime = .keepAlways; add(attachment)
            model.releaseSnapshotMemory()
            await model.loadSnapshotIfNeeded()
            XCTAssertNotNil(model.snapshot)
            let restored = WebViewModel(); restored.configureSnapshotPersistence(id: id)
            await restored.loadSnapshotIfNeeded()
            XCTAssertEqual(restored.snapshot != nil, !privateMode)
            XCTAssertNil(restored.webView)
        }
    }

    func testFailureReplacesAnInFlightWebPageCapture() async throws {
        let fixture = try await snapshotFixture(id: UUID(), privateMode: true)
        let model = fixture.0
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        model.takeSnapshot()
        model.setError(LanguageManager.shared.localizedString("error_ssl"))
        await model.captureSnapshot()
        let image = try XCTUnwrap(model.snapshot, "A rejected stale capture must not swallow the pending error cover")
        try assertCoverContainsAddress(image, host: "preview.example")
        XCTAssertNotNil(model.errorMessage)
    }

    private func assertCoverContainsAddress(_ image: UIImage, host: String) throws {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
        let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
        XCTAssertTrue(text.lowercased().contains(host), "A cover must contain the rendered address, not an empty bitmap: \(text)")
    }

    private func snapshotFixture(id: UUID, privateMode: Bool) async throws -> SnapshotFixture {
        let model = WebViewModel(); model.configureSnapshotPersistence(id: id)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = privateMode ? .nonPersistent() : .default()
        config.setURLSchemeHandler(SnapshotFixtureSchemeHandler(), forURLScheme: "soulo-snapshot")
        let web = TabSnapshotFixtureWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene); window.rootViewController = UIViewController()
        var delivered = false
        defer {
            if !delivered {
                model.releaseWebViewRuntime(); web.removeFromSuperview()
                window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            }
        }
        window.rootViewController?.view.addSubview(web); window.makeKeyAndVisible()
        model.webView = web
        web.load(URLRequest(url: URL(string: "soulo-snapshot://preview.example/article")!))
        var loaded = false
        for _ in 0..<1200 {
            if !web.isLoading, web.url?.host == "preview.example",
               (try? await web.evaluateJavaScript("document.querySelector('h1')?.textContent==='Saved tab'")) as? Bool == true {
                loaded = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(loaded, "The snapshot fixture must finish loading before capture")
        guard loaded else { throw URLError(.timedOut) }
        model.updateCurrentURL(web.url)
        try await Task.sleep(for: .milliseconds(150))
        delivered = true
        return (model, web, window, previous)
    }

    private func closeSnapshotFixture(_ fixture: SnapshotFixture) {
        fixture.0.releaseWebViewRuntime(); fixture.1.removeFromSuperview()
        fixture.2.isHidden = true; fixture.2.rootViewController = nil; fixture.3?.makeKeyAndVisible()
    }

    @MainActor private final class State: ObservableObject {
        @Published var isOverview = false
        let web = WKWebView()
        var created = 0
        var dismantled = 0
    }
    private struct Page: UIViewRepresentable {
        let state: State
        func makeCoordinator() -> State { state }
        func makeUIView(context: Context) -> WKWebView {
            state.created += 1
            return state.web
        }
        func updateUIView(_ view: WKWebView, context: Context) {}
        static func dismantleUIView(_ view: WKWebView, coordinator: State) {
            coordinator.dismantled += 1
        }
    }
    private struct Screen: View {
        @ObservedObject var state: State
        var body: some View { Page(state: state).tabOverviewBackground(isActive: state.isOverview) }
    }

    private struct SafeAreaScreen: View {
        let fullscreen: Bool
        var body: some View {
            ZStack {
                Color.blue.ignoresSafeArea()
                VStack { Color.red }
                    .ignoresSafeArea(.container, edges: fullscreen ? .all : .bottom)
                    .tabOverviewBackground(isActive: false)
            }
        }
    }

    func testInactiveOverviewDoesNotCropContentOutsideSafeArea() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        for fullscreen in [false, true] {
            window.rootViewController = UIHostingController(rootView: SafeAreaScreen(fullscreen: fullscreen))
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(250))
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let cgImage = try XCTUnwrap(image.cgImage)
            let attachment = XCTAttachment(image: image)
            attachment.name = fullscreen ? "safearea-fullscreen" : "safearea-bottom"
            attachment.lifetime = .keepAlways; add(attachment)
            var pixels = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
            let context = try XCTUnwrap(CGContext(data: &pixels, width: cgImage.width, height: cgImage.height,
                bitsPerComponent: 8, bytesPerRow: cgImage.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            let rows = fullscreen ? [10, cgImage.height - 10] : [cgImage.height - 10]
            for row in rows {
                let offset = (row * cgImage.width + cgImage.width / 2) * 4
                XCTAssertGreaterThan(pixels[offset], 200, "Safe-area content must remain visible")
                XCTAssertLessThan(pixels[offset + 2], 100, "Root clipping must not expose the blue backdrop")
            }
        }
    }

    func testOverviewAnimationKeepsWebViewMountedAndPageStateIntact() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let state = State()
        window.rootViewController = UIHostingController(rootView: Screen(state: state))
        window.makeKeyAndVisible()
        state.web.loadHTMLString("<html><body><p id='text'>Selected words</p><textarea id='input'>Unsubmitted draft</textarea></body></html>", baseURL: nil)
        for _ in 0..<100 {
            if (try? await state.web.evaluateJavaScript("!!document.getElementById('input')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        _ = try await state.web.evaluateJavaScript("const range=document.createRange();range.selectNodeContents(document.getElementById('text'));getSelection().removeAllRanges();getSelection().addRange(range);window.pageMarker=42")
        let parent = try XCTUnwrap(state.web.superview)
        let originalBounds = state.web.bounds
        let originalSafeArea = state.web.safeAreaInsets
        let originalWindowFrame = state.web.convert(state.web.bounds, to: window)
        for _ in 0..<3 {
            for showing in [true, false] {
                withAnimation(.easeInOut(duration: 0.05)) { state.isOverview = showing }
                try await Task.sleep(for: .milliseconds(180))
                XCTAssertEqual(state.created, 1, "Opening overview must not recreate the WebView wrapper")
                XCTAssertEqual(state.dismantled, 0, "Overview must not tear down a live page/selection responder")
                XCTAssertTrue(state.web.superview === parent)
                XCTAssertTrue(state.web.window === window)
                XCTAssertEqual(state.web.bounds, originalBounds, "Overview animation must not resize the page or shift its toolbars")
                XCTAssertEqual(state.web.safeAreaInsets, originalSafeArea, "Safe-area geometry stays stable throughout presentation")
                XCTAssertEqual(state.web.convert(state.web.bounds, to: window), originalWindowFrame,
                               "Opening tab management must not shrink the live page")
            }
        }
        let selection = try await state.web.evaluateJavaScript("getSelection().toString()") as? String
        let draft = try await state.web.evaluateJavaScript("document.getElementById('input').value") as? String
        let marker = try await state.web.evaluateJavaScript("window.pageMarker") as? Int
        XCTAssertEqual(selection, "Selected words")
        XCTAssertEqual(draft, "Unsubmitted draft")
        XCTAssertEqual(marker, 42)
    }
}

/// Preview persistence tests need a painted document, not a network session.
private final class SnapshotFixtureSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else { return }
        let data = Data("<body style='background:#663399;color:white'><h1>Saved tab</h1><p>Preview stays available</p></body>".utf8)
        urlSchemeTask.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: data.count,
            textEncodingName: "utf-8"))
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }
    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}


private final class TabSnapshotFixtureWebView: WKWebView {
    var blankSnapshot: UIImage?
    var probeFrames: [UIImage] = []
    private(set) var snapshotCount = 0
    var holdNextSnapshot = false
    var heldSnapshot: (@MainActor (UIImage?, (any Error)?) -> Void)?

    override func takeSnapshot(with snapshotConfiguration: WKSnapshotConfiguration?,
                               completionHandler: @escaping @MainActor (UIImage?, (any Error)?) -> Void) {
        snapshotCount += 1
        if snapshotConfiguration?.snapshotWidth?.intValue == 40, !probeFrames.isEmpty {
            completionHandler(probeFrames.removeFirst(), nil)
        } else if holdNextSnapshot {
            holdNextSnapshot = false
            heldSnapshot = completionHandler
        } else if let blankSnapshot {
            DispatchQueue.main.async { completionHandler(blankSnapshot, nil) }
        } else {
            super.takeSnapshot(with: snapshotConfiguration, completionHandler: completionHandler)
        }
    }
}

extension TabOverviewLifecycleTests {
    func testIPadSnapshotKeepsRetinaDetailAndRefreshesViewportWithoutReload() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad preview budget") }
        let fixture = try await snapshotFixture(id: UUID(), privateMode: true)
        let (model, web, _, _) = fixture
        defer { closeSnapshotFixture(fixture); model.deletePersistedSnapshot() }
        _ = try await web.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend',`<input id='draft' value='Unsubmitted draft'>`);window.pageMarker=42;null")
        web.frame.size = CGSize(width: 1024, height: 1366)
        try await Task.sleep(for: .milliseconds(200))
        await model.captureSnapshot(afterScreenUpdates: true)
        let tall = try XCTUnwrap(model.snapshot)
        XCTAssertGreaterThanOrEqual(tall.cgImage?.width ?? 0, 1400, "iPad covers must have Retina detail at large card sizes")
        XCTAssertLessThanOrEqual(tall.cgImage?.height ?? 10_000, 2048)
        XCTAssertLessThan(tall.size.width, tall.size.height)
        let portrait = XCTAttachment(image: tall); portrait.name = "iPad high-resolution portrait preview"; portrait.lifetime = .keepAlways; add(portrait)
        web.frame.size = CGSize(width: 1366, height: 1024)
        await model.prepareOverviewSnapshot(viewport: web.bounds.size)
        let wide = try XCTUnwrap(model.snapshot)
        XCTAssertGreaterThan(wide.size.width, wide.size.height)
        XCTAssertGreaterThanOrEqual(wide.cgImage?.width ?? 0, 1400)
        let draft = try await web.evaluateJavaScript("document.getElementById('draft').value") as? String
        let marker = try await web.evaluateJavaScript("window.pageMarker") as? Int
        XCTAssertEqual(draft, "Unsubmitted draft"); XCTAssertEqual(marker, 42)
        let landscape = XCTAttachment(image: wide); landscape.name = "iPad high-resolution landscape preview"; landscape.lifetime = .keepAlways; add(landscape)
    }
    func testSnapshotQualityAndIPadGeometryIgnoreStalePortraitCache() {
        let tall = CGSize(width: 1024, height: 1366), wide = CGSize(width: 1366, height: 1024)
        XCTAssertEqual(TabPreviewLayout.aspect(isPad: true, snapshot: tall, viewport: wide), 1366.0 / 1024, accuracy: 0.001)
        XCTAssertEqual(TabPreviewLayout.aspect(isPad: true, snapshot: wide, viewport: tall), 1024.0 / 1366, accuracy: 0.001)
        XCTAssertEqual(TabPreviewLayout.aspect(isPad: false, snapshot: tall, viewport: wide), 0.56)
        let bounded = TabSnapshotQuality.pixelSize(CGSize(width: 3000, height: 4000), isPad: true)
        XCTAssertLessThanOrEqual(bounded.width, 1440); XCTAssertLessThanOrEqual(bounded.height, 2048)
        XCTAssertLessThanOrEqual(bounded.width * bounded.height, 1440 * 2048)
        XCTAssertEqual(TabSnapshotQuality.pixelSize(CGSize(width: 3000, height: 4000), isPad: false).width, 1320)
        for size in [CGSize(width: 1179, height: 2400), CGSize(width: 2360, height: 990)] {
            XCTAssertEqual(TabSnapshotQuality.pixelSize(size, isPad: false), size)
        }
    }
}

extension TabOverviewLifecycleTests {
    func testOverviewFillsCardsIncludingTallPhoneScreenshots() {
        let card = CGSize(width: 384, height: 688)
        XCTAssertTrue(TabPreviewLayout.fillsCard(snapshot: CGSize(width: 1206, height: 2622), card: card))
        XCTAssertTrue(TabPreviewLayout.fillsCard(snapshot: CGSize(width: 300, height: 500), card: card))
        XCTAssertFalse(TabPreviewLayout.fillsCard(snapshot: CGSize(width: 500, height: 300), card: card))
        XCTAssertFalse(TabPreviewLayout.fillsCard(snapshot: .zero, card: card))
    }

    func testGridZoomMatchesFittedCardWhenPageAndGridHaveDifferentOrientations() {
        XCTAssertEqual(TabPreviewLayout.fittedRect(snapshot: CGSize(width: 300, height: 600),
                                                   card: CGSize(width: 156, height: 120)),
                       CGRect(x: 48, y: 0, width: 60, height: 120))
        XCTAssertEqual(TabPreviewLayout.fittedRect(snapshot: CGSize(width: 600, height: 300),
                                                   card: CGSize(width: 100, height: 132)),
                       CGRect(x: 0, y: 41, width: 100, height: 50))
        XCTAssertEqual(TabPreviewLayout.fittedRect(snapshot: .zero, card: .zero), .zero)
    }

    func testTrimmedTabPreviewDoesNotEnlargePageDuringHandoff() {
        let viewport = CGSize(width: 402, height: 874)
        let snapshot = CGSize(width: 804, height: 1408)
        for inset: CGFloat in [0, 54, 96] {
            let page = TabPreviewLayout.pageRect(snapshot: snapshot, viewport: viewport, topInset: inset)
            XCTAssertEqual(page, CGRect(x: 0, y: inset, width: 402, height: 704))
            let bitmap = TabPreviewLayout.bitmapRect(snapshot: snapshot, container: page.size, isCard: false)
            XCTAssertEqual(bitmap, CGRect(origin: .zero, size: page.size))
        }
        // A full-height cover already includes the top area.
        XCTAssertEqual(TabPreviewLayout.pageRect(snapshot: viewport, viewport: viewport, topInset: 96),
                       CGRect(origin: .zero, size: viewport))
        let tall = TabPreviewLayout.pageRect(snapshot: CGSize(width: 402, height: 900),
                                             viewport: viewport, topInset: 96)
        XCTAssertEqual(tall, CGRect(x: 0, y: 0, width: 402, height: 900))
    }

    func testOverviewZoomCropsOnlyTheCardAndKeepsItsTopEdge() {
        let snapshot = CGSize(width: 402, height: 704)
        let card = CGSize(width: 257, height: 458)
        let bitmap = TabPreviewLayout.bitmapRect(snapshot: snapshot, container: card, isCard: true)
        XCTAssertEqual(bitmap.midX, card.width / 2, accuracy: 0.001)
        XCTAssertEqual(bitmap.minY, 0)
        XCTAssertEqual(bitmap.height, card.height, accuracy: 0.001)
        XCTAssertGreaterThan(bitmap.width, card.width)
        XCTAssertEqual(bitmap.width / bitmap.height, snapshot.width / snapshot.height, accuracy: 0.001)
    }

    func testOverviewSnapshotShowsTheTopAtFullWidth() throws {
        let original = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 300)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 300))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 150))
        }
        let renderer = ImageRenderer(content: TabSnapshotPreview(image: original, isOverviewCard: true)
            .frame(width: 90, height: 120))
        let rendered = try XCTUnwrap(renderer.uiImage)
        var color = [UInt8](repeating: 0, count: 4)
        try color.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(try XCTUnwrap(rendered.cgImage), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        XCTAssertEqual(color, [0, 0, 255, 255])
    }

    func testSnapshotPreviewPreservesBothEdgesAcrossOppositeOrientations() throws {
        for portrait in [false, true] {
            let size = portrait ? CGSize(width: 120, height: 240) : CGSize(width: 240, height: 120)
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            let source = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
                UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: size.width / 8, height: size.height))
                UIColor.blue.setFill(); context.fill(CGRect(x: size.width * 7 / 8, y: 0, width: size.width / 8, height: size.height))
            }
            let output = portrait ? CGSize(width: 240, height: 120) : CGSize(width: 120, height: 240)
            let renderer = ImageRenderer(content: TabSnapshotPreview(image: source, isOverviewCard: true)
                .frame(width: output.width, height: output.height))
            renderer.scale = 1
            let rendered = try XCTUnwrap(renderer.uiImage), cg = try XCTUnwrap(rendered.cgImage)
            var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let context = try XCTUnwrap(CGContext(data: &pixels, width: cg.width, height: cg.height,
                bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            let left = portrait ? 93 : 5, right = portrait ? 147 : 115, y = cg.height / 2
            XCTAssertGreaterThan(pixels[(y * cg.width + left) * 4], 240, "The left edge must remain visible")
            XCTAssertLessThan(pixels[(y * cg.width + left) * 4 + 2], 30)
            XCTAssertGreaterThan(pixels[(y * cg.width + right) * 4 + 2], 240, "The right edge must remain visible")
            XCTAssertLessThan(pixels[(y * cg.width + right) * 4], 30)
            let shot = XCTAttachment(image: rendered)
            shot.name = portrait ? "portrait-page-in-landscape-card" : "landscape-page-in-portrait-card"
            shot.lifetime = .keepAlways; add(shot)
        }
    }
}

@MainActor final class TabPageCacheTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let page = URL(string: "https://news.example.org/issue?page=2")!

    func testRevisionAndAddressIsolationAcrossRelaunchAndPartialClear() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TabPageStore(root: root, budget: 1024)
        let id = UUID(), second = UUID(), different = URL(string: "https://notexample.org/news")!
        let ok = await store.save(Data(repeating: 1, count: 20), id: id, url: page, title: "A")
        XCTAssertTrue(ok)
        let wrong = await store.lookup(id: id, url: different)
        XCTAssertNil(wrong)
        let before = await store.lookup(id: id, url: page)
        let old = try XCTUnwrap(before)
        _ = await store.save(Data(repeating: 1, count: 20), id: id, url: page, title: "A")
        let unchanged = await store.lookup(id: id, url: page)
        XCTAssertEqual(unchanged?.revision, old.revision)
        _ = await store.save(Data(repeating: 2, count: 22), id: id, url: page, title: "B")
        _ = await store.save(Data(repeating: 3, count: 10), id: second, url: different, title: "C")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(old.filename).path))
        let relaunched = TabPageStore(root: root, budget: 1024)
        let next = await relaunched.lookup(id: id, url: page)
        XCTAssertEqual(next?.title, "B")
        let sorted = await relaunched.list(bySize: true)
        XCTAssertEqual(sorted.map(\.bytes), [22, 10])
        relaunched.remove(domain: "example.org")
        let remaining = await relaunched.list()
        XCTAssertEqual(remaining.map(\.id), [second])
        relaunched.remove()
        let empty = await relaunched.list()
        XCTAssertTrue(empty.isEmpty)
    }

    func testRecentVisitSurvivesStorageRescanAndProtectsPageFromEviction() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TabPageStore(root: root, budget: 20)
        let a = UUID(), b = UUID(), c = UUID()
        let data = Data(repeating: 1, count: 10)
        for id in [a, b] { _ = await store.save(data, id: id, url: page, title: "Sample") }
        let reopened = TabPageStore(root: root, budget: 20)
        let visited = await reopened.lookup(id: a, url: page)
        let listing = await reopened.list()
        XCTAssertEqual(listing.first?.id, a)
        XCTAssertEqual(listing.first?.accessed, visited?.accessed)
        _ = await reopened.save(data, id: c, url: page, title: "New")
        let remaining = await reopened.list()
        XCTAssertEqual(Set(remaining.map(\.id)), [a, c])
    }

    func testInspectingAThumbnailDoesNotKeepAnOldPageAlive() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TabPageStore(root: root, budget: 20)
        let a = UUID(), b = UUID(), c = UUID()
        for id in [a, b] {
            _ = await store.save(Data(repeating: 1, count: 10), id: id, url: page, title: "A")
        }
        let before = await store.list()
        let peek = await store.lookup(id: a, url: page, recordVisit: false)
        XCTAssertEqual(peek?.accessed, before.first(where: { $0.id == a })?.accessed)
        _ = await store.save(Data(repeating: 2, count: 10), id: c, url: page, title: "C")
        let remaining = await store.list()
        XCTAssertEqual(Set(remaining.map(\.id)), [b, c])
    }

    func testMissingOfflineCopyFallsBackOnlyWhileWaitingForLiveContent() async throws {
        let defaults = UserDefaults.standard
        let keys = [TabPageSession.preferenceKey, BrowsingHistoryExitPolicy.preferenceKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defaults.set(true, forKey: keys[0])
        defaults.set(false, forKey: keys[1])
        let tab = BrowserTab(isPrivate: false)
        let model = tab.webViewModel
        defer {
            model.tabPage.close()
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        let cover = UIImage()
        model.snapshot = cover
        model.loadCachedURL(page)
        XCTAssertTrue(model.restorationCover === cover)
        await model.tabPage.waitForLookup()
        XCTAssertTrue(model.restorationCover === cover)
        model.loadURL(page.appendingPathComponent("next"))
        XCTAssertNil(model.restorationCover)
    }

    func testCoverAppearsImmediatelyAndHandsOffToReaderEvenWhenLiveLoadFails() async throws {
        let defaults = UserDefaults.standard
        let keys = [TabPageSession.preferenceKey, BrowsingHistoryExitPolicy.preferenceKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defaults.set(true, forKey: keys[0])
        defaults.set(false, forKey: keys[1])
        let tab = BrowserTab(isPrivate: false)
        let model = tab.webViewModel
        defer {
            model.tabPage.close()
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        let stored = await TabPageStore.shared.save(Data([1]), id: tab.id, url: page, title: "Offline")
        XCTAssertTrue(stored)
        let cover = UIImage()
        model.snapshot = cover
        model.loadCachedURL(page)
        XCTAssertTrue(model.tabPage.restoring)
        XCTAssertTrue(model.restorationCover === cover)
        model.setError("Offline", failingURL: page, allowsOfflineCopy: true)
        for _ in 0..<100 where model.offlinePage == nil { try await Task.sleep(for: .milliseconds(10)) }
        let record = try XCTUnwrap(model.offlinePage)
        XCTAssertTrue(model.snapshot === cover, "The overview still owns its bitmap")
        XCTAssertFalse(model.showSnapshotWhileRestoring)
        XCTAssertNil(model.restorationCover)
        model.tabPage.previewFailed(record)
        XCTAssertNil(model.restorationCover)
        XCTAssertEqual(model.errorMessage, "Offline")
    }

    func testCancelledArchiveNavigationRetriesOnlyTheCurrentReaderThenReleasesItsCover() async throws {
        let tab = BrowserTab(isPrivate: false)
        let owner = LocalHTMLPreview.Coordinator()
        owner.session = tab.webViewModel.tabPage
        defer { tab.webViewModel.tabPage.close() }
        let web = owner.makeView(archive: true, size: CGSize(width: 390, height: 780))
        defer { LocalHTMLPreview.dismantleUIView(web, coordinator: owner) }
        owner.loadedURL = root.appendingPathExtension("webarchive")
        let older = try XCTUnwrap(web.loadHTMLString("old", baseURL: nil))
        let current = try XCTUnwrap(web.loadHTMLString("current", baseURL: nil))
        owner.dataNavigation = current
        var failures = 0
        owner.onFailure = { _ in failures += 1 }
        let cancelled = URLError(.cancelled)
        owner.webView(web, didFailProvisionalNavigation: older, withError: cancelled)
        XCTAssertTrue(owner.dataNavigation === current)
        XCTAssertEqual(failures, 0)
        owner.webView(web, didFail: current, withError: cancelled)
        XCTAssertNil(owner.dataNavigation)
        // The fallback file is missing. The live page or its error view
        // must become accessible instead of leaving a transparent cover.
        for _ in 0..<100 where failures == 0 { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(failures, 1)
    }

    func testIPadPreparesOnlyTheAdjacentSuspendedPublicPageWhenCurrentCardHasFocus() {
        let live = BrowserTab(isPrivate: false)
        var second = BrowserTab(isPrivate: false), third = BrowserTab(isPrivate: false)
        second.isAlive = false
        third.isAlive = false
        second.suspendedURL = page
        third.suspendedURL = page
        func target(_ tabs: [BrowserTab], focus: UUID? = nil, pad: Bool = true) -> UUID? {
            TabDeckLayout.readerCandidate(in: tabs, focusedID: focus ?? live.id, activeID: live.id, pad: pad)?.id
        }
        XCTAssertNil(target([live]))
        XCTAssertEqual(target([live, second, third]), second.id)
        XCTAssertNil(target([live, second, third], pad: false))
        XCTAssertEqual(target([live, second, third], focus: third.id), third.id)
        XCTAssertEqual(target([live, second, third], focus: second.id, pad: false), second.id)
        second.isAlive = true
        XCTAssertNil(target([live, second, third]))
        var hidden = BrowserTab(isPrivate: true)
        hidden.isAlive = false
        hidden.suspendedURL = page
        XCTAssertNil(target([live, hidden, third]))
        XCTAssertNil(target([third, live]))
    }

    func testPreparedReaderBelongsOnlyToTheExactTabAndRevision() async throws {
        let defaults = UserDefaults.standard
        let keys = [TabPageSession.preferenceKey, BrowsingHistoryExitPolicy.preferenceKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defaults.set(true, forKey: keys[0])
        defaults.set(false, forKey: keys[1])
        let tab = BrowserTab(isPrivate: false)
        let session = tab.webViewModel.tabPage
        let other = BrowserTab(isPrivate: false)
        defer {
            session.close()
            other.webViewModel.tabPage.close()
            LocalHTMLPreview.discardPrepared()
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        tab.webViewModel.restoreSuspendedPage(page, interactionState: nil)
        let record = TabPageRecord(id: tab.id, revision: UUID(), host: "news.example.org", title: "",
            address: TabPageRecord.key(page), bytes: 20, saved: Date(), accessed: Date())
        let file = TabPageStore.shared.root.appendingPathComponent(record.filename)
        let viewport = CGSize(width: 390, height: 740)
        func claim(_ owner: TabPageSession, _ url: URL) -> WKWebView? {
            LocalHTMLPreview(url: url, session: owner, onFailure: { _ in }).makeCoordinator().preparedView
        }
        LocalHTMLPreview.prepare(record, session: session, viewport: viewport)
        XCTAssertNil(claim(other.webViewModel.tabPage, file))
        XCTAssertNil(claim(session, file.appendingPathExtension("new")))
        let view = try XCTUnwrap(claim(session, file))
        XCTAssertFalse(view.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(view.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertNil(claim(session, file), "A prepared browser must be consumed at most once")
        XCTAssertNil(tab.webViewModel.webView)
        LocalHTMLPreview.prepare(record, session: session, viewport: viewport)
        LocalHTMLPreview.releaseUnselected(tab.id)
        XCTAssertNil(claim(session, file))
        LocalHTMLPreview.prepare(record, session: session, viewport: viewport)
        tab.webViewModel.updateCurrentURL(URL(string: "https://example.org/another"))
        XCTAssertNil(claim(session, file))
        tab.webViewModel.updateCurrentURL(page)
        LocalHTMLPreview.prepare(record, session: session, viewport: viewport)
        _ = await TabPageSession.clear(ids: [tab.id])
        XCTAssertNil(claim(session, file))
    }

    func testCachePressureAndOrphanCleanup() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(TabPageStore.capacity(available: 100), 0)
        XCTAssertEqual(TabPageStore.capacity(available: 100 << 30), 512 << 20)
        let store = TabPageStore(root: root, budget: 200)
        let a = UUID(), b = UUID(), c = UUID()
        let bytes = Data(repeating: 0, count: 90)
        for id in [a,b] { _ = await store.save(bytes, id: id, url: page, title: "One") }
        _ = await store.lookup(id: a, url: page)
        _ = await store.save(bytes, id: c, url: page, title: "Two")
        let current = await store.list()
        XCTAssertEqual(Set(current.map(\.id)), [a,c])
        let overBudget = await store.save(Data(repeating: 1, count: 201), id: c, url: page, title: "Invalid")
        XCTAssertFalse(overBudget)
        try Data([0]).write(to: root.appendingPathComponent("partial.webarchive"))
        store.maintain(live: [c], before: Date.distantFuture)
        let survived = await store.list()
        XCTAssertEqual(survived.map(\.id), [c])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
        store.remove(ids: [c])
        let missing = await store.lookup(id: c, url: page)
        XCTAssertNil(missing)
    }

    func testAutomaticCopiesExcludePrivateTabsSubmissionsAndNoStoreResponses() throws {
        let model = BrowserTab(isPrivate: true).webViewModel
        XCTAssertNil(model.tabPage.id)
        let noStore = try XCTUnwrap(HTTPURLResponse(url: page, statusCode: 200, httpVersion: nil,
            headerFields: ["Cache-Control":"private, NO-store"]))
        let ok = try XCTUnwrap(HTTPURLResponse(url: page, statusCode: 200, httpVersion: nil, headerFields: [:]))
        XCTAssertFalse(TabPageSession.permits(noStore, isGET: true))
        XCTAssertFalse(TabPageSession.permits(ok, isGET: false))
        XCTAssertTrue(TabPageSession.permits(ok, isGET: true))
        for status in [204,206,302,401,403,404,503] {
            let response = try XCTUnwrap(HTTPURLResponse(url: page, statusCode: status, httpVersion: nil, headerFields: nil))
            XCTAssertFalse(TabPageSession.permits(response, isGET: true))
        }
    }

    func testSuspensionUsesLastCommittedAddressEvenIfPageChangesDuringCapture() async throws {
        let key = "suspension-\(UUID())", defaults = UserDefaults.standard
        let old = defaults.object(forKey: "is_incognito")
        defaults.set(false, forKey: "is_incognito")
        defaults.set(Data(#"{"tabs":[],"activeIndex":0}"#.utf8), forKey: key)
        defer { defaults.removeObject(forKey: key); defaults.set(old, forKey: "is_incognito") }
        let manager = TabManager(storageKey: key)
        let tab = manager.createTab(url: page)
        for _ in 0..<TabManager.maxAliveTabs { manager.createTab(url: page) }
        func suspendedTab() throws -> BrowserTab {
            try XCTUnwrap(manager.tabs.first { $0.id == tab.id })
        }
        XCTAssertFalse(try suspendedTab().isAlive)
        let next = page.appendingPathComponent("next")
        tab.webViewModel.updateCurrentURL(next)
        for _ in 0..<100 {
            if try suspendedTab().suspendedURL == next { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(try suspendedTab().suspendedURL, next)
        manager.switchToTab(id: tab.id)
        XCTAssertEqual(manager.activeWebViewModel?.currentURL, next)
    }

    func testPaletteRestoresBeforeWebKitButDoesNotLeakToNextAddress() throws {
        let key = "palette-\(UUID())", defaults = UserDefaults.standard
        let old = defaults.object(forKey: "is_incognito")
        defaults.set(false, forKey: "is_incognito")
        defaults.set(Data(#"{"tabs":[],"activeIndex":0}"#.utf8), forKey: key)
        defer { defaults.removeObject(forKey: key); defaults.set(old, forKey: "is_incognito") }
        let manager = TabManager(storageKey: key)
        let tab = manager.createTab(url: page)
        let colors = WebPageEdgePalette(top: [.init(red: 0, green: 0.1, blue: 0.2)],
            bottom: [.init(red: 1, green: 1, blue: 1)], hasPinnedHeader: true)
        tab.webViewModel.pageEdgePalette = colors
        tab.webViewModel.tabPage.retainedOffset = 345
        manager.saveToDisk()
        let restored = TabManager(storageKey: key)
        let model = try XCTUnwrap(restored.activeWebViewModel)
        XCTAssertNil(model.webView)
        XCTAssertEqual(model.pageEdgePalette, colors)
        XCTAssertEqual(model.tabPage.offset, 345)
        model.beginPageNavigation()
        XCTAssertEqual(model.pageEdgePalette?.topScheme, .dark)
        model.updateCurrentURL(URL(string: "https://example.org/another"))
        XCTAssertNil(model.pageEdgePalette)
        XCTAssertEqual(model.tabPage.offset, 0)
    }

    func testClosingAndMovingOnlyRemovePagesOwnedByClosedTabs() async throws {
        let defaults = UserDefaults.standard, old = UserDefaults.standard.object(forKey: "is_incognito")
        let keys = ["source-\(UUID())","destination-\(UUID())"]
        defaults.set(false, forKey: "is_incognito")
        keys.forEach { defaults.set(Data(#"{"tabs":[],"activeIndex":0}"#.utf8), forKey: $0) }
        defer { keys.forEach { defaults.removeObject(forKey: $0) }; defaults.set(old, forKey: "is_incognito") }
        let source = TabManager(storageKey: keys[0]), destination = TabManager(storageKey: keys[1])
        let a = source.createTab(url: page), b = source.createTab(url: page), c = source.createTab(url: page)
        for id in [a.id,b.id,c.id] {
            let wrote = await TabPageStore.shared.save(Data([1,2,3]), id: id, url: page, title: "")
            XCTAssertTrue(wrote)
        }
        XCTAssertTrue(source.moveTab(a.id, to: destination))
        source.closeTabs(ids: [b.id, c.id])
        for id in [b.id,c.id] {
            let record = await TabPageStore.shared.lookup(id: id, url: page)
            XCTAssertNil(record)
        }
        let retained = await TabPageStore.shared.lookup(id: a.id, url: page)
        XCTAssertNotNil(retained)
        destination.closeTab(id:a.id)
        let deleted = await TabPageStore.shared.lookup(id: a.id, url: page)
        XCTAssertNil(deleted)
    }

    func testDeckRecyclesOnlyCardsOutsideTheMovingStack() {
        XCTAssertTrue(TabDeckLayout.visibleIndices(position: 0, count: 0).isEmpty)
        for step in -5...205 {
            let position = CGFloat(step) / 10
            let visible = TabDeckLayout.visibleIndices(position: position, count: 21)
            XCTAssertLessThanOrEqual(visible.count, 5)
            for index in 0..<21 {
                let geometry = TabDeckLayout(distance: CGFloat(index) - position, width: 390, card: 273, single: false)
                let x = 195 + geometry.offset - 273 * geometry.scale / 2
                if x < 390 && x + geometry.visibleWidth > 1 {
                    XCTAssertTrue(visible.contains(index), "Removed a visible card at \(position)")
                }
            }
        }
    }

    func testSwitcherStackIsContinuousAndOlderCardsCompress() {
        func layout(_ distance: CGFloat) -> TabDeckLayout {
            TabDeckLayout(distance: distance, width: 390, card: 273, single: false)
        }
        for n in [-1,0,1,2] {
            let d = CGFloat(n)
            XCTAssertEqual(layout(d - 0.0001).offset, layout(d + 0.0001).offset, accuracy: 0.1)
            XCTAssertGreaterThan(layout(d).offset, layout(d + 1).offset)
            XCTAssertGreaterThan(layout(d).scale, layout(d + 1).scale)
        }
        XCTAssertGreaterThan(layout(0).visibleWidth, layout(1).visibleWidth)
        XCTAssertGreaterThan(layout(1).visibleWidth, layout(2).visibleWidth)
    }
}
