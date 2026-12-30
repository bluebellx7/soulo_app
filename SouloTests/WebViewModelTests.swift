import XCTest
import UIKit
import CoreData
import CoreImage
import PDFKit
import WebKit
@testable import Soulo

@MainActor
final class WebViewModelTests: XCTestCase {
    func testCustomSearchURLsValidateWithoutLosingTemplateOrPort() {
        XCTAssertEqual(SearchPlatformURLInput.searchTemplate(" \nhttps://example.com:8443/search?q=%@&lang=zh \n"),
                       "https://example.com:8443/search?q=%@&lang=zh")
        XCTAssertEqual(SearchPlatformURLInput.derivedHomeURL(from: "https://example.com:8443/search?q=%@#results"),
                       "https://example.com:8443")
        for value in ["javascript:%@", "file:///search/%@", "https:///", "https://exa mple.com/?q=%@", "https://example.com/search"] {
            XCTAssertNil(SearchPlatformURLInput.searchTemplate(value), value)
        }
        XCTAssertNotNil(SearchPlatformURLInput.searchTemplate("http://localhost:8080/?q=%@"))
        XCTAssertNotNil(SearchPlatformURLInput.searchTemplate("https://例子.中国/?q=%@"))
        XCTAssertNotNil("dentist".asSearchURL(template: "https://例子.中国/?q=%@"))
    }

    func testTranslationHandlesRepeatedResponseIDsBeforeEditingThePage() async throws {
        let (window, webView) = try await makeCaptureWebView(
            html: "<p id='source'>Hello world</p>", size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let snapshot = try await WebPageTranslationBridge.extract(from: webView)
        let id = try XCTUnwrap(snapshot.fragments.first?.id)
        do {
            try await WebPageTranslationBridge.apply([(id, "你好"), (id, "另一段")], snapshot: snapshot, to: webView)
            XCTFail("Conflicting responses must leave the source untouched")
        } catch WebPageTranslationError.unavailable {}
        let original = try await webView.evaluateJavaScript("document.getElementById('source').textContent")
        XCTAssertEqual(original as? String, "Hello world")
        let applied = try await WebPageTranslationBridge.apply([(id, "你好"), (id, "你好")], snapshot: snapshot, to: webView)
        XCTAssertTrue(applied)
    }

    func testTranslationSkipsEditableRegionsAndPreservesLivePageChanges() async throws {
        let (window, webView) = try await makeCaptureWebView(
            html: """
            <html><body><p id="stable">Hello world</p><p id="live">Old headline</p>
            <div contenteditable><span>Editable draft</span></div>
            <div contenteditable="plaintext-only">Plain draft</div></body></html>
            """, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let snapshot = try await WebPageTranslationBridge.extract(from: webView)
        XCTAssertEqual(Set(snapshot.fragments.map(\.text)), ["Hello world", "Old headline"])
        _ = try await webView.evaluateJavaScript("document.getElementById('live').firstChild.nodeValue = 'Fresh headline'")
        try await WebPageTranslationBridge.apply(snapshot.fragments.map { ($0.id, "译文") }, snapshot: snapshot, to: webView)
        let headline = try await webView.evaluateJavaScript("document.getElementById('live').textContent")
        XCTAssertEqual(headline as? String, "Fresh headline")
        try await WebPageTranslationBridge.restore(on: webView)
        let restored = try await webView.evaluateJavaScript("document.getElementById('stable').textContent")
        XCTAssertEqual(restored as? String, "Hello world")
        let preserved = try await webView.evaluateJavaScript("document.getElementById('live').textContent")
        XCTAssertEqual(preserved as? String, "Fresh headline")
    }

    func testTranslationRestoreAndRetranslateKeepChangesMadeAfterTranslation() async throws {
        let (window, webView) = try await makeCaptureWebView(
            html: "<html><body><p id='text'>Original headline</p></body></html>",
            size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        for action in ["restore", "extract"] {
            let snapshot = try await WebPageTranslationBridge.extract(from: webView)
            try await WebPageTranslationBridge.apply(snapshot.fragments.map { ($0.id, "译文") }, snapshot: snapshot, to: webView)
            _ = try await webView.evaluateJavaScript("document.getElementById('text').firstChild.nodeValue = 'Updated by website'")
            if action == "restore" {
                try await WebPageTranslationBridge.restore(on: webView)
            } else {
                let fresh = try await WebPageTranslationBridge.extract(from: webView)
                XCTAssertEqual(fresh.fragments.map(\.text), ["Updated by website"])
            }
            let text = try await webView.evaluateJavaScript("document.getElementById('text').textContent")
            XCTAssertEqual(text as? String, "Updated by website")
        }
    }

    func testTranslationRejectsSnapshotWhenAllItsTextHasChanged() async throws {
        let (window, webView) = try await makeCaptureWebView(
            html: "<html><body><p id='text'>Original headline</p></body></html>",
            size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let snapshot = try await WebPageTranslationBridge.extract(from: webView)
        _ = try await webView.evaluateJavaScript("document.getElementById('text').firstChild.nodeValue = 'Fresh headline'")
        do {
            try await WebPageTranslationBridge.apply(snapshot.fragments.map { ($0.id, "译文") }, snapshot: snapshot, to: webView)
            XCTFail("A stale snapshot must not report successful translation")
        } catch WebPageTranslationError.stalePage {
            // Expected: preserve the newer page content.
        }
        let text = try await webView.evaluateJavaScript("document.getElementById('text').textContent")
        XCTAssertEqual(text as? String, "Fresh headline")
    }

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: LiveActivityService.enabledKey)
        UserDefaults.standard.set(false, forKey: AppConstants.StorageKeys.isIncognito)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: LiveActivityService.enabledKey)
        UserDefaults.standard.set(false, forKey: AppConstants.StorageKeys.isIncognito)
        super.tearDown()
    }

    func testLanguageSettingsExposeEveryRuntimeSupportedLanguage() {
        let settingsLanguages = Set(AppConstants.supportedLanguages.map(\.code))
        XCTAssertEqual(settingsLanguages.count, 50)
        for language in settingsLanguages {
            XCTAssertNotNil(
                Bundle.main.path(forResource: language, ofType: "lproj"),
                "Missing runtime localization for \(language)"
            )
        }
    }

    func testWebPagePDFLabelsExistInEveryRuntimeLanguage() throws {
        for language in AppConstants.supportedLanguages.map(\.code) {
            let path = try XCTUnwrap(
                Bundle.main.path(forResource: language, ofType: "lproj"),
                "Missing localization bundle for \(language)"
            )
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in ["web_capture_pdf", "web_capture_pdf_limited"] {
                XCTAssertNotEqual(
                    bundle.localizedString(forKey: key, value: nil, table: nil),
                    key,
                    "Missing \(key) for \(language)"
                )
            }
        }
    }

    func testFavoriteWallpaperLabelsExistInEveryRuntimeLanguage() throws {
        for language in AppConstants.supportedLanguages.map(\.code) {
            let path = try XCTUnwrap(
                Bundle.main.path(forResource: language, ofType: "lproj"),
                "Missing localization bundle for \(language)"
            )
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in ["wallpaper_only_favorites", "wallpaper_only_favorites_desc"] {
                XCTAssertNotEqual(
                    bundle.localizedString(forKey: key, value: nil, table: nil),
                    key,
                    "Missing \(key) for \(language)"
                )
            }
        }
    }

    func testWebPageShareItemKeepsStandardURLSharing() throws {
        guard #available(iOS 17.4, *) else { return }
        let url = try XCTUnwrap(URL(string: "https://example.com/article"))
        let item = WebPageShareActivityItem(url: url, title: "Example")
        let controller = UIActivityViewController(
            activityItems: [item],
            applicationActivities: nil
        )

        XCTAssertEqual(
            item.activityViewControllerPlaceholderItem(controller) as? URL,
            url
        )
        XCTAssertEqual(
            item.activityViewController(controller, itemForActivityType: .copyToPasteboard) as? URL,
            url
        )
        XCTAssertEqual(item.url, url)
        XCTAssertEqual(item.title, "Example")
    }

    func testFavoriteWallpaperRefreshAvoidsCurrentImageWhenPossible() throws {
        let current = RemoteWallpaper(
            id: "current",
            url: "https://example.com/current.jpg",
            previewURL: "https://example.com/current-preview.jpg",
            source: "pexels"
        )
        let alternative = RemoteWallpaper(
            id: "alternative",
            url: "https://example.com/alternative.jpg",
            previewURL: "https://example.com/alternative-preview.jpg",
            source: "pexels"
        )

        XCTAssertEqual(
            WallpaperManager.favoriteWallpaperForRefresh(
                in: [current, alternative],
                currentImageID: current.id
            )?.id,
            alternative.id
        )
        XCTAssertNil(
            WallpaperManager.favoriteWallpaperForRefresh(
                in: [],
                currentImageID: current.id
            )
        )
    }

    func testLegacyAndRegionalLanguageCodesResolveToSupportedLocales() {
        XCTAssertEqual(AppConstants.canonicalLanguageCode("en"), "en-US")
        XCTAssertEqual(AppConstants.canonicalLanguageCode("fr"), "fr-FR")
        XCTAssertEqual(AppConstants.canonicalLanguageCode("de"), "de-DE")
        XCTAssertEqual(AppConstants.canonicalLanguageCode("es"), "es-ES")
        XCTAssertEqual(AppConstants.canonicalLanguageCode("ar"), "ar-SA")
        XCTAssertEqual(AppConstants.canonicalLanguageCode("zh-HK"), "zh-Hant")
        XCTAssertEqual(AppConstants.canonicalLanguageCode("zh-CN"), "zh-Hans")
        XCTAssertEqual(AppConstants.canonicalLanguageCode("pt-BR"), "pt-BR")
        XCTAssertEqual(AppConstants.canonicalLanguageCode("en_NZ"), "en-US")
    }

    func testProtocolErrorLocalizationFallsBackToEnglishInsteadOfInternalKey() {
        let defaults = UserDefaults.standard
        let previousLanguage = defaults.string(forKey: "app_language")
        defaults.set("de", forKey: "app_language")
        defer {
            if let previousLanguage {
                defaults.set(previousLanguage, forKey: "app_language")
            } else {
                defaults.removeObject(forKey: "app_language")
            }
        }

        XCTAssertNotEqual(AppLocalization.string("web_capture_failed"), "web_capture_failed")
    }

    func testLoadURLImmediatelyMarksPageAsLoadingBeforeWebViewExists() {
        let model = WebViewModel()
        let url = URL(string: "https://example.com")!

        model.loadURL(url)

        XCTAssertEqual(model.currentURL, url)
        XCTAssertTrue(model.isLoading)
        XCTAssertEqual(model.estimatedProgress, 0.0)
        XCTAssertNil(model.errorMessage)
    }

    func testCompletedEstimatedProgressClearsLoadingState() {
        let model = WebViewModel()
        model.loadURL(URL(string: "https://example.com")!)

        model.updateProgress(1.0)

        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.estimatedProgress, 1.0)
    }

    func testRebuildingWebRuntimePreservesURLAndForcesFreshNavigation() {
        let model = WebViewModel()
        let url = URL(string: "https://example.com/article")!
        model.loadURL(url)
        model.updateProgress(1)
        let previousRevision = model.runtimeRevision

        model.rebuildWebViewRuntime()

        XCTAssertEqual(model.currentURL, url)
        XCTAssertNotEqual(model.runtimeRevision, previousRevision)
        XCTAssertTrue(model.isLoading)
        XCTAssertEqual(model.estimatedProgress, 0)
        XCTAssertFalse(model.isWebViewRuntimeInstalled)
    }

    func testReleasingWebViewResetsStreamingHandlerInstallationState() {
        let model = WebViewModel()
        model.webView = WKWebView(frame: .zero)
        model.isStreamingDownloadHandlerInstalled = true

        model.releaseWebViewRuntime()

        XCTAssertFalse(model.isStreamingDownloadHandlerInstalled)
    }

    func testRetryCurrentPageStartsFreshNavigationAndClearsError() {
        let model = WebViewModel()
        let url = URL(string: "https://example.com/article")!
        model.loadURL(url)
        model.setError("Offline")

        model.retryCurrentPage()

        XCTAssertEqual(model.currentURL, url)
        XCTAssertTrue(model.isLoading)
        XCTAssertEqual(model.estimatedProgress, 0)
        XCTAssertNil(model.errorMessage)
    }

    func testFailedNavigationPinsTheRequestedAddressInsteadOfThePreviousDocument() {
        let previous = URL(string: "https://www.diyihuisuo.com/")!
        let requested = URL(string: "https://pbpbs.com/")!
        let model = WebViewModel()
        model.loadURL(previous); model.updateLoading(false)
        model.loadURL(requested)
        model.updateCurrentURL(previous, fromObservation: true)
        XCTAssertEqual(model.currentURL, requested)
        model.setError("Unavailable", failingURL: requested)
        model.updateCurrentURL(previous, fromObservation: true)
        XCTAssertEqual(model.errorPageURL, requested)
        XCTAssertEqual(model.currentURL, requested)
        XCTAssertEqual(model.lastURLString, requested.absoluteString)
        model.reload()
        XCTAssertEqual(model.requestedNavigationURL, requested)
        XCTAssertEqual(model.currentURL, requested)
        XCTAssertNil(model.failedNavigationURL)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isLoading)
    }

    func testNavigationErrorWithoutURLUsesTheLatestRequestAndKeepsRedirectFailures() {
        let model = WebViewModel()
        let previous = URL(string: "https://previous.example/")!
        let requested = URL(string: "https://requested.example/")!
        let redirected = URL(string: "https://redirected.example/checkpoint")!
        model.loadURL(requested)
        model.updateCurrentURL(previous)
        model.setError("Unavailable")
        XCTAssertEqual(model.errorPageURL, requested)
        model.retryCurrentPage()
        model.recordNavigationRequest(redirected)
        model.setError("TLS error", failingURL: redirected)
        XCTAssertEqual(model.errorPageURL, redirected)
        model.loadURL(previous)
        XCTAssertNil(model.failedNavigationURL)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.currentURL, previous)
    }

    func testModerateShakePeaksTriggerRepeatedActionsAfterCooldown() {
        var classifier = ShakeMotionClassifier()

        XCTAssertFalse(classifier.register(magnitude: 0.64, at: 1.00))
        XCTAssertTrue(classifier.register(magnitude: 0.68, at: 1.12))

        // Motion from the same physical shake is ignored during the short cooldown.
        XCTAssertFalse(classifier.register(magnitude: 0.72, at: 1.30))

        // A later, second shake is detected normally instead of being lost.
        XCTAssertFalse(classifier.register(magnitude: 0.63, at: 2.00))
        XCTAssertTrue(classifier.register(magnitude: 0.66, at: 2.11))
    }

    func testShakeDetectorPreservesEditorsDuringRefreshAndShakeDelivery() async {
        let root = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let detector = DeviceShakeDetector.ShakeViewController()
        root.addChild(detector)
        root.view.addSubview(detector.view)
        detector.didMove(toParent: root)
        detector.isEnabled = true
        let field = UITextField(frame: CGRect(x: 20, y: 100, width: 300, height: 44))
        let notes = UITextView(frame: CGRect(x: 20, y: 160, width: 300, height: 90))
        root.view.addSubview(field)
        root.view.addSubview(notes)
        for editor in [field as UIView, notes] {
            XCTAssertTrue(editor.becomeFirstResponder())
            detector.viewDidAppear(false)
            for _ in 0..<3 { detector.startMotionUpdatesIfNeeded() }
            XCTAssertTrue(editor.isFirstResponder, "Motion refresh must retain the current editor")
            detector.motionEnded(.motionShake, with: nil)
            await Task.yield()
            XCTAssertTrue(editor.isFirstResponder, "Shake delivery must not reclaim keyboard focus")
        }
        detector.isEnabled = false
        XCTAssertFalse(detector.canBecomeFirstResponder)
    }

    func testShakeIntensityProvidesFourIncreasingThresholds() {
        let intensities = BrowserShakeIntensity.allCases

        XCTAssertEqual(intensities.count, 4)
        XCTAssertEqual(intensities.map(\.peakThreshold), intensities.map(\.peakThreshold).sorted())

        var light = ShakeMotionClassifier(intensity: .light)
        XCTAssertFalse(light.register(magnitude: 0.46, at: 1.00))
        XCTAssertTrue(light.register(magnitude: 0.47, at: 1.12))

        var strong = ShakeMotionClassifier(intensity: .strong)
        XCTAssertFalse(strong.register(magnitude: 0.70, at: 1.00))
        XCTAssertFalse(strong.register(magnitude: 0.75, at: 1.12))
        XCTAssertFalse(strong.register(magnitude: 0.85, at: 2.00))
        XCTAssertTrue(strong.register(magnitude: 0.88, at: 2.12))
    }

    func testPhoneAddressEditorUsesCompactDetent() {
        XCTAssertLessThanOrEqual(BrowserAddressEditorLayout.compactHeight, 220)
        XCTAssertGreaterThanOrEqual(BrowserAddressEditorLayout.compactHeight, 200)
    }

    func testShakeClassifierIgnoresEverydayMovementAndWidelySpacedPeaks() {
        var classifier = ShakeMotionClassifier()

        XCTAssertFalse(classifier.register(magnitude: 0.35, at: 1.00))
        XCTAssertFalse(classifier.register(magnitude: 0.65, at: 1.10))
        XCTAssertFalse(classifier.register(magnitude: 0.66, at: 1.70))
    }

    func testBrowserNavigationResolverAcceptsWebURLsAndBareHosts() {
        XCTAssertEqual(
            BrowserNavigationResolver.resolve("https://example.com/path"),
            URL(string: "https://example.com/path")
        )
        XCTAssertEqual(
            BrowserNavigationResolver.resolve("example.com/docs"),
            URL(string: "https://example.com/docs")
        )
        XCTAssertEqual(
            BrowserNavigationResolver.resolve("appfavi.com"),
            URL(string: "https://appfavi.com")
        )
    }

    func testBrowserInputClassificationOpensFileURLsBeforeDecidingWhetherToDownload() {
        XCTAssertEqual(
            BrowserNavigationResolver.classify("appfavi.com"),
            .webpage(URL(string: "https://appfavi.com")!)
        )
        XCTAssertEqual(
            BrowserNavigationResolver.classify("https://example.com/?file=archive.zip"),
            .webpage(URL(string: "https://example.com/?file=archive.zip")!)
        )
        XCTAssertEqual(
            BrowserNavigationResolver.classify("example.com/archive.zip?token=123"),
            .webpage(URL(string: "https://example.com/archive.zip?token=123")!)
        )
        XCTAssertEqual(
            BrowserNavigationResolver.classify("https://example.com/movie.mp4"),
            .webpage(URL(string: "https://example.com/movie.mp4")!)
        )
        XCTAssertEqual(BrowserNavigationResolver.classify("在必应搜索电影"), .search("在必应搜索电影"))
        XCTAssertEqual(BrowserNavigationResolver.classify("user@example.com"), .search("user@example.com"))
        XCTAssertEqual(BrowserNavigationResolver.classify("1.2"), .search("1.2"))
        XCTAssertNil(BrowserNavigationResolver.classify("  "))
    }

    func testExplicitWebLinksKeepSingleLabelHostsAndEncodedAddress() throws {
        for address in [
            "http://intranet:8080/docs%2Fguide?q=a%2Bb&percent=100%25#section",
            "https://router/admin?value=a+b#settings"
        ] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertEqual(SouloURLRoute.parse(url), .open(url))
            XCTAssertEqual(BrowserNavigationResolver.classify(address), .webpage(url))
            XCTAssertEqual(BrowserNavigationResolver.resolve(address), url)
            XCTAssertTrue(address.isValidURL)
        }
        XCTAssertEqual(BrowserNavigationResolver.classify("intranet"), .search("intranet"))
        XCTAssertEqual(BrowserNavigationResolver.classify("router"), .search("router"))
        XCTAssertNil(BrowserNavigationResolver.webURL(for: "https:///"))
        XCTAssertNil(BrowserNavigationResolver.webURL(for: "javascript://router/alert(1)"))
    }

    func testURLHelpersUseSameValidationAsBrowserInput() {
        XCTAssertTrue(" appfavi.com ".isValidURL)
        XCTAssertEqual(" appfavi.com ".asURL, URL(string: "https://appfavi.com"))
        XCTAssertFalse("user@example.com".isValidURL)
        XCTAssertFalse("javascript://example.com".isValidURL)
        XCTAssertTrue("http://localhost:8080".isValidURL)
        XCTAssertEqual("example.com:8080".asURL, URL(string: "https://example.com:8080"))
    }

    func testBrowserNavigationResolverSearchesUnsafeSchemesInsteadOfExecutingThem() {
        let result = BrowserNavigationResolver.resolve("javascript://example.com/alert(1)")

        XCTAssertEqual(result?.scheme, "https")
        XCTAssertEqual(result?.host, "www.google.com")
        XCTAssertTrue(result?.query?.contains("javascript") == true)
    }

    func testWebMediaCapturePermissionPromptsOnlyForSecureOrigins() {
        XCTAssertEqual(
            WebMediaCapturePermissionPolicy.decision(forScheme: "https"),
            .prompt
        )
        XCTAssertEqual(
            WebMediaCapturePermissionPolicy.decision(forScheme: "HTTPS"),
            .prompt
        )
        XCTAssertEqual(
            WebMediaCapturePermissionPolicy.decision(forScheme: "http"),
            .deny
        )
        XCTAssertEqual(
            WebMediaCapturePermissionPolicy.decision(forScheme: nil),
            .deny
        )
    }

    func testWebMotionPermissionRequiresUserChoiceForSecureOrigins() {
        XCTAssertEqual(WebMotionPermissionPolicy.decision(forScheme: "https"), .prompt)
        XCTAssertEqual(WebMotionPermissionPolicy.decision(forScheme: "HTTPS"), .prompt)
        for scheme in [nil, "http", "file", "about"] as [String?] {
            XCTAssertEqual(WebMotionPermissionPolicy.decision(forScheme: scheme), .deny)
        }
    }

    func testLibrarySectionsCombineBooksIntoFiles() {
        XCTAssertEqual(
            LibrarySection.allCases.map(\.rawValue),
            ["bookmarks", "history", "downloads", "files"]
        )
        XCTAssertEqual(
            LibrarySection.allCases.map(\.titleKey),
            ["bookmarks", "search_history", "downloads", "files"]
        )
    }

    func testSiteAdBlockCardEnablesGlobalFilteringWhenItWasOff() {
        XCTAssertEqual(
            SiteAdBlockTogglePolicy.nextState(
                isGloballyEnabled: false,
                isAllowlisted: true
            ),
            SiteAdBlockToggleState(
                isGloballyEnabled: true,
                isAllowlisted: false
            )
        )
    }

    func testSiteAdBlockCardTogglesCurrentSiteWhenGlobalFilteringIsOn() {
        XCTAssertEqual(
            SiteAdBlockTogglePolicy.nextState(
                isGloballyEnabled: true,
                isAllowlisted: false
            ),
            SiteAdBlockToggleState(
                isGloballyEnabled: true,
                isAllowlisted: true
            )
        )
        XCTAssertEqual(
            SiteAdBlockTogglePolicy.nextState(
                isGloballyEnabled: true,
                isAllowlisted: true
            ),
            SiteAdBlockToggleState(
                isGloballyEnabled: true,
                isAllowlisted: false
            )
        )
    }

    func testBrowsingHistoryUpsertsCanonicalURLAndRefreshesTitle() throws {
        let context = try makeHistoryContext()
        let url = URL(string: "https://Example.com/article?reloadNavStart=1&aweme_id=42#first")!
        let later = Date(timeIntervalSince1970: 10_000)

        SearchHistoryService.recordWebVisit(
            url: url,
            title: "Old title",
            visitedAt: later.addingTimeInterval(-30),
            context: context
        )
        SearchHistoryService.recordWebVisit(
            url: URL(string: "https://example.com/article?reloadNavStart=2&aweme_id=42#second")!,
            title: "New title",
            visitedAt: later,
            context: context
        )

        let entries = try context.fetch(SearchHistoryRecord.request())
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.keyword, "New title")
        XCTAssertEqual(entries.first?.visitedURLString, "https://example.com/article?aweme_id=42")
        XCTAssertEqual(entries.first?.timestamp, later)
    }

    func testBrowsingHistoryKeepsOnlyLastThreeDaysWithoutDeletingSearchTerms() throws {
        let context = try makeHistoryContext()
        let now = Date(timeIntervalSince1970: 1_000_000)
        let search = SearchHistoryRecord(
            keyword: "永久保留的搜索词",
            timestamp: now.addingTimeInterval(-10 * 24 * 60 * 60)
        )
        let expiredVisit = SearchHistoryRecord(
            keyword: "Old page",
            timestamp: now.addingTimeInterval(-SearchHistoryService.browsingHistoryLifetime - 1),
            visitedURLString: "https://old.example.com"
        )
        let recentVisit = SearchHistoryRecord(
            keyword: "Recent page",
            timestamp: now.addingTimeInterval(-SearchHistoryService.browsingHistoryLifetime + 1),
            visitedURLString: "https://recent.example.com"
        )
        context.insert(search)
        context.insert(expiredVisit)
        context.insert(recentVisit)
        try context.save()
        let expiredURL = expiredVisit.visitedURLString
        let recentURL = recentVisit.visitedURLString

        SearchHistoryService.purgeExpiredBrowsingHistory(
            referenceDate: now,
            context: context
        )

        let entries = try context.fetch(SearchHistoryRecord.request())
        XCTAssertTrue(entries.contains { $0.keyword == search.keyword })
        XCTAssertFalse(entries.contains { $0.visitedURLString == expiredURL })
        XCTAssertTrue(entries.contains { $0.visitedURLString == recentURL })
    }

    func testClearingBrowserCacheAlsoRemovesVisitsAndPreservesSearchTerms() async throws {
        let context = try makeHistoryContext()
        context.insert(SearchHistoryRecord(keyword: "search term"))
        context.insert(
            SearchHistoryRecord(
                keyword: "Visited page",
                visitedURLString: "https://example.com/page"
            )
        )
        try context.save()

        await BrowserCacheService.clear(tabManager: nil, historyContext: context)

        let entries = try context.fetch(SearchHistoryRecord.request())
        XCTAssertEqual(entries.map(\.keyword), ["search term"])
        XCTAssertNil(entries.first?.visitedURLString)
    }

    func testMediaDownloadFeedbackDeduplicatesAndCoexistsWithNativeDownloads() throws {
        let model = WebViewModel()
        let first = try XCTUnwrap(URL(string: "https://example.com/first.mp4"))
        let second = try XCTUnwrap(URL(string: "https://example.com/second.mp4"))
        model.updateDownloadState(activeCount: 1, fileName: "Document.pdf")
        XCTAssertTrue(model.beginMediaDownload(url: first, name: "Video"))
        XCTAssertFalse(model.beginMediaDownload(url: first, name: "Duplicate"))
        XCTAssertTrue(model.isDownloading)
        XCTAssertEqual(model.activeDownloadCount, 2)
        model.updateDownloadState(activeCount: 0)
        XCTAssertTrue(model.isDownloading, "Rebinding the native delegate must not clear media transfers")
        model.finishMediaDownload(url: first)
        XCTAssertFalse(model.isDownloading)
        XCTAssertEqual(model.activeDownloadCount, 0)
        XCTAssertTrue(model.beginMediaDownload(url: second, name: "Next video"))
        model.finishMediaDownload(url: second)
        XCTAssertFalse(model.isDownloading)
        XCTAssertEqual(model.downloadFileName, "")
    }

    func testDownloadStateStaysActiveUntilEveryDownloadFinishes() {
        let model = WebViewModel()

        model.updateDownloadState(activeCount: 2, fileName: "First.pdf")
        XCTAssertTrue(model.isDownloading)
        XCTAssertEqual(model.activeDownloadCount, 2)

        model.updateDownloadState(activeCount: 1, fileName: "Second.pdf")
        XCTAssertTrue(model.isDownloading)
        XCTAssertEqual(model.downloadFileName, "Second.pdf")

        model.updateDownloadState(activeCount: 0)
        XCTAssertFalse(model.isDownloading)
        XCTAssertEqual(model.downloadFileName, "")
    }

    private func makeHistoryContext() throws -> NSManagedObjectContext {

        let container = try LibraryStore(inMemory: true)
        return container.makeContext()
    }

    func testBrowserChromeUsesStableBottomToolbarOverlayHeight() {
        XCTAssertEqual(
            BrowserChromeLayout.bottomToolbarHeight(
                isActiveTab: true,
                isFullscreen: false
            ),
            60
        )
    }

    func testToolbarSizeLeavesExtremesAndGrowsAtEveryStep() {
        XCTAssertEqual(BrowserChromeLayout.toolbarButtonDiameter(scale: 1), 37.4, accuracy: 0.01)
        XCTAssertEqual(BrowserChromeLayout.toolbarPillHeight(scale: 1), 44, accuracy: 0.01)
        XCTAssertEqual(BrowserChromeLayout.toolbarSurfaceScale(scale: 0.85), 0.85)
        XCTAssertEqual(BrowserChromeLayout.toolbarSurfaceScale(scale: 1.30), 1.30)
        var lastDiameter: CGFloat = 0
        for percent in stride(from: 85, through: 130, by: 5) {
            let diameter = BrowserChromeLayout.toolbarButtonDiameter(scale: CGFloat(percent) / 100)
            XCTAssertGreaterThan(diameter, lastDiameter)
            let width = BrowserChromeLayout.toolbarButtonWidth(scale: CGFloat(percent) / 100)
            XCTAssertGreaterThanOrEqual(width, AppControlMetrics.minimumHitSize)
            let gap = width + BrowserChromeLayout.toolbarItemSpacing - diameter
            if percent >= 100 { XCTAssertEqual(gap, 10.6, accuracy: 0.01) }
            XCTAssertLessThanOrEqual(4 * (width + BrowserChromeLayout.toolbarItemSpacing) + 120
                                     + 2 * (BrowserChromeLayout.toolbarSidePadding + BrowserChromeLayout.toolbarOuterPadding), 375)
            lastDiameter = diameter
        }
    }

    func testFixedTabDockFitsWithRestoreButtonOnNarrowScreens() {
        XCTAssertEqual(BrowserChromeLayout.tabDockDiameter, 44)
        XCTAssertLessThanOrEqual(6 * BrowserChromeLayout.tabDockDiameter + 5 * BrowserChromeLayout.buttonGap, 320)
    }

    func testCompactAddressKeepsFixedGlassAndTouchAreaAcrossToolbarSizes() {
        for percent in stride(from: 85, through: 130, by: 5) {
            let scale = CGFloat(percent) / 100
            XCTAssertEqual(BrowserChromeLayout.toolbarPillHeight(scale: scale, compact: true), 24)
            XCTAssertEqual(BrowserChromeLayout.toolbarHitHeight(scale: scale, compact: true), 44)
            XCTAssertEqual(BrowserChromeLayout.addressActionHeight(scale: scale),
                           32 * BrowserChromeLayout.toolbarSurfaceScale(scale: scale), accuracy: 0.01)
        }
    }

    func testBrowserToolbarContentOnlyScalesBelowDefaultSize() {
        let sizes = BrowserToolbarConfigurationService.sizeRange
        let defaultSize = BrowserToolbarConfigurationService.defaultSize

        XCTAssertEqual(BrowserChromeLayout.toolbarContentScale(scale: sizes.lowerBound), sizes.lowerBound)
        XCTAssertEqual(BrowserChromeLayout.toolbarContentScale(scale: defaultSize), 1.1)
        XCTAssertEqual(BrowserChromeLayout.toolbarContentScale(scale: sizes.upperBound), 1.1)
        XCTAssertLessThan(
            BrowserChromeLayout.toolbarHitHeight(scale: defaultSize),
            BrowserChromeLayout.toolbarHitHeight(scale: sizes.upperBound)
        )
    }

    func testFullscreenAndInactiveTabsDoNotShowBottomToolbarOverlay() {
        XCTAssertEqual(
            BrowserChromeLayout.bottomToolbarHeight(
                isActiveTab: true,
                isFullscreen: true
            ),
            0
        )
        XCTAssertEqual(
            BrowserChromeLayout.bottomToolbarHeight(
                isActiveTab: false,
                isFullscreen: false
            ),
            0
        )
    }

    func testFullscreenTransitionPreservesManuallyHiddenToolbarPresentation() {
        XCTAssertFalse(
            BrowserChromeLayout.showsBottomToolbar(
                isActiveTab: true,
                isFullscreen: true,
                isManuallyHidden: true
            )
        )
        XCTAssertFalse(
            BrowserChromeLayout.showsFloatingMore(
                isActiveTab: true,
                isFullscreen: true,
                isManuallyHidden: true
            )
        )

        XCTAssertFalse(
            BrowserChromeLayout.showsBottomToolbar(
                isActiveTab: true,
                isFullscreen: false,
                isManuallyHidden: true
            )
        )
        XCTAssertTrue(
            BrowserChromeLayout.showsFloatingMore(
                isActiveTab: true,
                isFullscreen: false,
                isManuallyHidden: true
            )
        )
    }

    func testFullscreenExitGestureRequiresAnIntentionalUpwardDrag() {
        XCTAssertTrue(
            FullscreenExitGesture.shouldExit(translation: CGSize(width: 4, height: -34))
        )
        XCTAssertFalse(
            FullscreenExitGesture.shouldExit(translation: CGSize(width: 32, height: -30))
        )
        XCTAssertFalse(
            FullscreenExitGesture.shouldExit(translation: CGSize(width: 2, height: 40))
        )
        XCTAssertFalse(
            FullscreenExitGesture.shouldExit(translation: CGSize(width: 2, height: -20))
        )
    }

    func testFullscreenHandleRevealGestureRequiresAnIntentionalUpwardSwipeFromTheBottom() {
        XCTAssertTrue(
            FullscreenHandleRevealGesture.shouldReveal(
                translation: CGSize(width: 3, height: -60)
            )
        )
        XCTAssertFalse(
            FullscreenHandleRevealGesture.shouldReveal(
                translation: CGSize(width: 42, height: -55)
            )
        )
        XCTAssertFalse(
            FullscreenHandleRevealGesture.shouldReveal(
                translation: CGSize(width: 2, height: 30)
            )
        )
        XCTAssertFalse(
            FullscreenHandleRevealGesture.shouldReveal(
                translation: CGSize(width: 2, height: -30)
            )
        )

        XCTAssertTrue(
            FullscreenHandleRevealGesture.beginsNearEdge(
                startY: 790,
                viewportHeight: 840,
                edge: .bottom, safeAreaInset: 34
            )
        )
        XCTAssertFalse(
            FullscreenHandleRevealGesture.beginsNearEdge(
                startY: 790,
                viewportHeight: 840,
                edge: .bottom, safeAreaInset: 0
            )
        )
        XCTAssertFalse(
            FullscreenHandleRevealGesture.beginsNearEdge(
                startY: 760,
                viewportHeight: 840,
                edge: .bottom, safeAreaInset: 34
            )
        )
    }

    func testFullscreenHandleAcceptsOnlyInwardSwipesAtTheSelectedTopEdge() {
        let downward = CGSize(width: 3, height: 64)
        XCTAssertTrue(FullscreenHandleRevealGesture.shouldReveal(translation: downward, edge: .top))
        XCTAssertTrue(FullscreenExitGesture.shouldExit(translation: downward, edge: .top))
        XCTAssertFalse(FullscreenHandleRevealGesture.shouldReveal(translation: CGSize(width: 3, height: -64), edge: .top))
        XCTAssertFalse(FullscreenHandleRevealGesture.shouldReveal(translation: CGSize(width: 48, height: 64), edge: .top))
        XCTAssertTrue(FullscreenHandleRevealGesture.beginsNearEdge(
            startY: 56, viewportHeight: 840, edge: .top, safeAreaInset: 59
        ))
        XCTAssertFalse(FullscreenHandleRevealGesture.beginsNearEdge(
            startY: 400, viewportHeight: 840, edge: .top, safeAreaInset: 59
        ))
        XCTAssertFalse(FullscreenHandleRevealGesture.beginsNearEdge(
            startY: 820, viewportHeight: 840, edge: .top, safeAreaInset: 59
        ))
    }

    func testFullscreenHandleKeepsAComfortableTouchTarget() {
        XCTAssertEqual(FullscreenHandleLayout.indicatorSize, CGSize(width: 36, height: 4))
        XCTAssertGreaterThanOrEqual(FullscreenHandleLayout.minimumHitSize.width, 44)
        XCTAssertGreaterThanOrEqual(FullscreenHandleLayout.minimumHitSize.height, 44)
        XCTAssertGreaterThan(
            FullscreenHandleLayout.minimumHitSize.width,
            FullscreenHandleLayout.indicatorSize.width
        )
        XCTAssertGreaterThan(
            FullscreenHandleLayout.minimumHitSize.height,
            FullscreenHandleLayout.indicatorSize.height
        )
    }

    func testPageBottomClearanceCoversVisibleToolbarAndSystemGestureArea() {
        XCTAssertEqual(
            BrowserChromeLayout.pageBottomClearance(
                reportedSafeArea: 34,
                windowSafeArea: 0,
                visibleToolbarHeight: 56
            ),
            64
        )
        XCTAssertEqual(
            BrowserChromeLayout.pageBottomClearance(
                reportedSafeArea: 0,
                windowSafeArea: 34,
                visibleToolbarHeight: 0
            ),
            34
        )
        XCTAssertEqual(
            BrowserChromeLayout.pageBottomClearance(
                reportedSafeArea: -4,
                windowSafeArea: -2,
                visibleToolbarHeight: 0
            ),
            0
        )
        XCTAssertEqual(
            BrowserChromeLayout.pageBottomClearance(
                reportedSafeArea: 70,
                windowSafeArea: 0,
                visibleToolbarHeight: 56
            ),
            70
        )
    }

    func testPageViewportInsetSupportsVideoAndLegacyToolbarClearance() {
        XCTAssertEqual(
            BrowserChromeLayout.pageViewportBottomInset(
                isActiveTab: true,
                isVideoPage: true,
                showsBottomToolbar: false,
                bottomClearance: 64
            ),
            64
        )

        XCTAssertEqual(
            BrowserChromeLayout.pageViewportBottomInset(
                isActiveTab: true,
                isVideoPage: false,
                showsBottomToolbar: true,
                bottomClearance: 64
            ),
            64
        )

        for state in [
            (isActiveTab: false, isVideoPage: true, showsBottomToolbar: true),
            (isActiveTab: true, isVideoPage: false, showsBottomToolbar: false),
        ] {
            XCTAssertEqual(
                BrowserChromeLayout.pageViewportBottomInset(
                    isActiveTab: state.isActiveTab,
                    isVideoPage: state.isVideoPage,
                    showsBottomToolbar: state.showsBottomToolbar,
                    bottomClearance: 64
                ),
                0
            )
        }

        XCTAssertEqual(
            BrowserChromeLayout.pageViewportBottomInset(
                isActiveTab: true,
                isVideoPage: true,
                showsBottomToolbar: true,
                bottomClearance: 34
            ),
            34
        )
    }

    func testGenericFixedBannerLiftsAboveToolbarWhenItsStripIsExcludedFromHitTesting() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(source: WebPageViewportShellRuntime.script,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebPageEdgeRuntime.world))
        let (window, web) = try await makeCaptureWebView(html: """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body{margin:0}
        main{height:2000px;background:#2167df}
        .pinned{position:fixed;left:10px;right:10px;bottom:8px;height:54px;background:#fff}
        .action{float:right;line-height:54px}
        </style>
        <main>Search results</main>
        <div id="overlays"><div class="pinned" id="banner"><span>Open in app</span><span class="action">Open</span></div></div>
        """, size: CGSize(width: 390, height: 500),
        baseURL: URL(string: "https://search.test/results"), configuration: configuration)
        defer { window.isHidden = true }

        let width = web.bounds.width, height = web.bounds.height
        let inset: CGFloat = 74
        let initialValue = try await web.evaluateJavaScript("document.getElementById('banner').getBoundingClientRect().bottom")
        let initial = try XCTUnwrap(initialValue as? Double)
        XCTAssertGreaterThan(initial, height - inset)

        _ = try await web.callAsyncJavaScript("""
        const hitTest = document.elementsFromPoint.bind(document);
        document.elementsFromPoint = (x, y) => y >= height - inset - 3 ? [] : hitTest(x, y);
        globalThis.__souloViewportShell.setViewport(inset, width, height);
        """, arguments: ["inset": inset, "width": width, "height": height], in: nil, contentWorld: WebPageEdgeRuntime.world)
        try await Task.sleep(for: .milliseconds(300))
        let lifted = try await web.evaluateJavaScript("document.getElementById('banner').getBoundingClientRect().bottom")
        XCTAssertLessThanOrEqual(try XCTUnwrap(lifted as? Double), height - inset)
        let actionIsReachable = try await web.evaluateJavaScript("""
        (() => {
          const action = document.querySelector('.action');
          const rect = action.getBoundingClientRect();
          return document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2) === action;
        })()
        """)
        XCTAssertEqual(actionIsReachable as? Bool, true)
        let bodyHeight = try await web.evaluateJavaScript("document.querySelector('main').getBoundingClientRect().height")
        XCTAssertEqual(bodyHeight as? Double, 2000, "Fixed controls should not resize the scrollable page")

        _ = try await web.evaluateCompatibleJavaScript("globalThis.__souloViewportShell.setViewport(0, 0, 0)",
            in: nil, contentWorld: WebPageEdgeRuntime.world)
        let restored = try await web.evaluateJavaScript("document.getElementById('banner').getBoundingClientRect().bottom")
        XCTAssertEqual(try XCTUnwrap(restored as? Double), initial, accuracy: 1)
    }

    func testAbsoluteButtonInFixedOverlayClearsToolbarBeforeFirstScroll() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(source: WebPageViewportShellRuntime.script,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebPageEdgeRuntime.world))
        let (window, web) = try await makeCaptureWebView(html: """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <style>body{margin:0;height:3000px}
        aside{position:fixed;inset:0;height:100vh;pointer-events:none}
        button{position:absolute;bottom:0;left:0;width:100%;height:44px;pointer-events:auto}</style>
        <aside><button>Bottom page control</button></aside>
        """, size: CGSize(width: 390, height: 500),
        baseURL: URL(string: "https://reader.test/overlay"), configuration: configuration)
        defer { window.isHidden = true }
        let height = web.bounds.height
        _ = try await web.callAsyncJavaScript("""
        const hitTest = document.elementsFromPoint.bind(document);
        document.elementsFromPoint = (x, y) => y >= height - 62 ? [] : hitTest(x, y);
        globalThis.__souloViewportShell.setViewport(84, width, height, false, true);
        globalThis.__souloViewportShell.setLeading(62);
        """, arguments: ["width": web.bounds.width, "height": height], in: nil, contentWorld: WebPageEdgeRuntime.world)
        for leading in [62, 0] {
            if leading == 0 {
                _ = try await web.evaluateCompatibleJavaScript("globalThis.__souloViewportShell.setLeading(0)",
                    in: nil, contentWorld: WebPageEdgeRuntime.world)
            }
            try await Task.sleep(for: .milliseconds(320))
            let value = try await web.evaluateJavaScript("document.querySelector('button').getBoundingClientRect().bottom")
            XCTAssertEqual(try XCTUnwrap(value as? Double), Double(height) - Double(leading) - 84 - 4, accuracy: 1)
        }
    }

    func testFixedPageControlsLiftWhileArtworkRendersBehindToolbar() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Native obscured content insets require iOS 26") }
        let configuration = WKWebViewConfiguration()
        let messages = ViewportShellMessages()
        configuration.userContentController.add(messages, contentWorld: WebPageEdgeRuntime.world, name: WebPageViewportShellRuntime.handler)
        configuration.userContentController.addUserScript(WKUserScript(source: WebPageViewportShellRuntime.script,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebPageEdgeRuntime.world))
        let (window, webView) = try await makeCaptureWebView(html: """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body{margin:0;background:#000;--reader-bottom:env(safe-area-inset-bottom,0px)}
        #artwork{height:1600px;background:#2167df}
        #page-controls{position:fixed;left:10px;right:10px;bottom:calc(var(--reader-bottom) + 14px);height:52px;transform:translateX(3px)}
        #seek-bar{position:fixed;left:0;right:0;bottom:0;height:12px}
        </style><body><main id="artwork"></main>
        <nav id="page-controls"><button id="chapter-menu">Chapter 332</button><a href="#top">Next chapter</a></nav>
        <div id="seek-bar" role="slider" aria-label="Video progress" tabindex="0"></div>
        </body>
        """, size: CGSize(width: 390, height: 500),
        baseURL: URL(string: "https://reader.test/chapter/332"), configuration: configuration)
        defer { window.isHidden = true }

        let width = webView.bounds.width, height = webView.bounds.height
        let bottomInset: CGFloat = 74
        func bottomPositions() async throws -> [Double] {
            let value = try await webView.evaluateJavaScript(
                "['page-controls','chapter-menu','seek-bar'].map(id => document.getElementById(id).getBoundingClientRect().bottom)"
            )
            return try XCTUnwrap(value as? [Double])
        }
        func setToolbarInset(_ inset: CGFloat) async throws {
            _ = try await webView.callAsyncJavaScript("globalThis.__souloViewportShell.setViewport(inset, width, height);",
                arguments: ["inset": inset, "width": width, "height": height], in: nil, contentWorld: WebPageEdgeRuntime.world)
            try await Task.sleep(for: .milliseconds(200))
        }

        let initial = try await bottomPositions()
        XCTAssertGreaterThan(initial[0], height - bottomInset)
        try await setToolbarInset(bottomInset)
        let lifted = try await bottomPositions()
        XCTAssertLessThanOrEqual(lifted[0], height - bottomInset + 1)
        XCTAssertLessThanOrEqual(lifted[2], height - bottomInset + 1)
        XCTAssertEqual(initial[0] - lifted[0], initial[1] - lifted[1], accuracy: 1)
        let transform = try await webView.evaluateJavaScript("document.getElementById('page-controls').style.transform")
        XCTAssertEqual(transform as? String, "", "The reader's transform remains defined by the page stylesheet")
        XCTAssertEqual(messages.count, 0, "The normal toolbar inset should not switch to a shorter WebView")

        _ = try await webView.evaluateCompatibleJavaScript("""
        globalThis.toolbarHitTests = 0;
        const originalHitTest = document.elementsFromPoint.bind(document);
        document.elementsFromPoint = (...args) => { toolbarHitTests++; return originalHitTest(...args); };
        for (let i = 0; i < 120; i++) {
          document.dispatchEvent(new Event('scroll'));
          document.dispatchEvent(new Event('timeupdate'));
        }
        """, in: nil, contentWorld: WebPageEdgeRuntime.world)
        try await Task.sleep(for: .milliseconds(200))
        let duringScroll = try await webView.evaluateCompatibleJavaScript(
            "toolbarHitTests", in: nil, contentWorld: WebPageEdgeRuntime.world)
        XCTAssertEqual(duringScroll as? Int, 0)
        _ = try await webView.evaluateCompatibleJavaScript("""
        for (let i = 0; i < 20; i++) document.dispatchEvent(new Event('scrollend'));
        """, in: nil, contentWorld: WebPageEdgeRuntime.world)
        try await Task.sleep(for: .milliseconds(200))
        let afterScroll = try await webView.evaluateCompatibleJavaScript(
            "toolbarHitTests", in: nil, contentWorld: WebPageEdgeRuntime.world)
        XCTAssertEqual(afterScroll as? Int, 28, "Coalesce all end events into one bounded probe")

        webView.obscuredContentInsets = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        try await setToolbarInset(bottomInset)
        let nativeLifted = try await bottomPositions()
        XCTAssertLessThanOrEqual(nativeLifted[0], height - bottomInset + 1)
        let capture = WKSnapshotConfiguration()
        capture.rect = CGRect(x: 20, y: height - 28, width: 160, height: 12)
        capture.afterScreenUpdates = true
        let artwork = try await WebPageCaptureService.captureViewport(webView, configuration: capture, timeout: .seconds(3))
        let colors = try XCTUnwrap(WebPageEdgePalette.edgeColors(artwork, base: .black))
        XCTAssertGreaterThan(WebPageEdgePalette.dominant(colors).blue, 0.7,
                             "The web page must still render artwork underneath the toolbar")

        webView.obscuredContentInsets = .zero
        try await setToolbarInset(0)
        let restored = try await bottomPositions()
        XCTAssertEqual(restored[0], initial[0], accuracy: 1)
        XCTAssertEqual(restored[1], initial[1], accuracy: 1)
        XCTAssertEqual(restored[2], initial[2], accuracy: 1)

        _ = try await webView.evaluateJavaScript("""
        document.getElementById('page-controls').style.top = '\(height - 60)px';
        document.body.insertAdjacentHTML('beforeend',
          '<div style="position:fixed;inset:0;pointer-events:none"><iframe title="Widget" srcdoc="Widget" style="position:absolute;top:\(height - 26)px;left:0;width:100%;height:24px;border:0;pointer-events:auto"></iframe></div>');
        """)
        try await setToolbarInset(bottomInset)
        let pinned = try await bottomPositions()
        XCTAssertLessThanOrEqual(pinned[0], height - bottomInset + 1)
        XCTAssertEqual(messages.count, 0, "A pinned reader toolbar and a small embedded widget must preserve the full viewport")

        _ = try await webView.callAsyncJavaScript("""
        const frame = document.createElement('iframe');
        frame.id = 'viewport-frame';
        frame.allowFullscreen = true;
        frame.style = 'position:fixed;inset:0;width:100vw;height:100vh;border:0;z-index:1000';
        frame.srcdoc = '<p>Embedded prompt</p>';
        const loaded = new Promise(resolve => frame.onload = resolve);
        document.body.append(frame);
        await loaded;
        """, arguments: [:], in: nil, contentWorld: .page)
        try await setToolbarInset(bottomInset)
        XCTAssertEqual(messages.count, 0, "A viewport-sized frame containing a prompt must not shrink the reader")

        _ = try await webView.callAsyncJavaScript("""
        const frame = document.getElementById('viewport-frame');
        const loaded = new Promise(resolve => frame.onload = resolve);
        frame.srcdoc = '<video controls style="width:100vw;height:100vh"></video>';
        await loaded;
        """, arguments: [:], in: nil, contentWorld: .page)
        try await setToolbarInset(bottomInset)
        let frameBottom = try await webView.evaluateJavaScript(
            "document.getElementById('viewport-frame').getBoundingClientRect().bottom"
        )
        XCTAssertLessThanOrEqual(try XCTUnwrap(frameBottom as? Double), height - bottomInset + 1)
        XCTAssertEqual(messages.count, 0, "The embedded video should clear the toolbar without shrinking the parent page")
    }

    private final class ViewportShellMessages: NSObject, WKScriptMessageHandler {
        var count = 0

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            count += 1
        }
    }

    func testToolbarVisibilityUsesADedicatedNonNavigationSymbol() {
        XCTAssertEqual(
            BrowserChromeSymbol.toolbarVisibility,
            "rectangle.bottomthird.inset.filled"
        )
        XCTAssertNotNil(UIImage(systemName: BrowserChromeSymbol.toolbarVisibility))
        XCTAssertFalse(BrowserChromeSymbol.toolbarVisibility.contains("chevron"))
        XCTAssertFalse(BrowserChromeSymbol.toolbarVisibility.contains("arrow"))
    }

    func testBrowserAddressDisplayCombinesKeywordPrefixAndHost() {
        XCTAssertEqual(
            BrowserAddressDisplay.text(
                keyword: "星星颜色不同",
                host: "so.douyin.com",
                maximumKeywordLength: 4
            ),
            "星星颜色/so.douyin.com"
        )
        XCTAssertEqual(
            BrowserAddressDisplay.text(
                keyword: "  VITAS   live  ",
                host: "so.douyin.com",
                maximumKeywordLength: 6
            ),
            "VITAS/so.douyin.com"
        )
    }

    func testBrowserAddressDisplayKeepsDirectURLsAndEmptySearchesHostOnly() {
        XCTAssertEqual(
            BrowserAddressDisplay.fullText(
                keyword: "https://example.com/article",
                host: "example.com"
            ),
            "example.com"
        )
        XCTAssertEqual(
            BrowserAddressDisplay.fullText(keyword: "   ", host: "example.com"),
            "example.com"
        )
    }

    func testCloudSettingsPayloadRoundTripsWhitelistedValuesAndMissingKeys() throws {
        let sourceSuite = "CloudSettingsPayload.source.\(UUID().uuidString)"
        let targetSuite = "CloudSettingsPayload.target.\(UUID().uuidString)"
        let source = try XCTUnwrap(UserDefaults(suiteName: sourceSuite))
        let target = try XCTUnwrap(UserDefaults(suiteName: targetSuite))
        defer {
            source.removePersistentDomain(forName: sourceSuite)
            target.removePersistentDomain(forName: targetSuite)
        }

        source.set("dark", forKey: "appearance")
        source.set(["example.com"], forKey: "allowlist")
        target.set("stale", forKey: "missing_setting")

        let data = try CloudSettingsPayloadCodec.encode(
            defaults: source,
            keys: ["appearance", "allowlist", "missing_setting"]
        )
        try CloudSettingsPayloadCodec.apply(
            data,
            defaults: target,
            allowedKeys: ["appearance", "allowlist", "missing_setting"]
        )

        XCTAssertEqual(target.string(forKey: "appearance"), "dark")
        XCTAssertEqual(target.stringArray(forKey: "allowlist"), ["example.com"])
        XCTAssertEqual(target.string(forKey: "missing_setting"), "stale", "Legacy missing keys must not erase another device’s data")
    }

    func testCloudSyncInitializationDoesNotStartSynchronously() {
        let suiteName = "CloudSyncService.startup.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.set(true, forKey: AppConstants.StorageKeys.iCloudSyncEnabled)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = CloudSyncService(defaults: defaults)

        XCTAssertFalse(service.isStarted)
    }

    func testPageZoomUsesFivePercentStepsAndSafeBounds() {
        let model = WebViewModel()

        model.setPageZoom(0.01)
        XCTAssertEqual(model.pageZoom, 0.30)

        model.increasePageZoom()
        XCTAssertEqual(model.pageZoom, 0.35)

        model.setPageZoom(4)
        XCTAssertEqual(model.pageZoom, 2)

        model.resetPageZoom()
        XCTAssertEqual(model.pageZoom, 1)
    }

    func testPrivateSearchDoesNotStoreHistoryOrUsageButKeepsExistingRecentsVisible() throws {
        let context = try makeHistoryContext()
        context.insert(SearchHistoryRecord(keyword: "existing search"))
        try context.save()

        let model = SearchViewModel()
        model.isIncognito = true
        model.searchText = "private query"
        let usageBefore = model.selectedPlatform?.usageCount

        model.performSearch(context: context)
        model.loadRecentSearches(context: context)

        let items = try context.fetch(SearchHistoryRecord.request())
        XCTAssertEqual(items.map(\.keyword), ["existing search"])
        XCTAssertEqual(model.selectedPlatform?.usageCount, usageBefore)
        XCTAssertEqual(model.recentSearches, ["existing search"])
    }

    func testToolbarConfigurationNormalizesFourSlotsAndAddressAction() throws {
        let suite = "BrowserToolbarConfiguration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = BrowserToolbarConfigurationService(defaults: defaults)
        XCTAssertEqual(service.size, 1)
        service.save(actions: [.share, .screenshot], addressAction: .more, size: 1.8)
        XCTAssertEqual(BrowserToolbarConfigurationService(defaults: defaults).size, 1.3)

        XCTAssertEqual(service.actions, [.share, .screenshot, .tabs, .more])
        XCTAssertEqual(service.addressAction, .darkMode)
        XCTAssertEqual(defaults.string(forKey: BrowserToolbarConfigurationService.addressActionKey), "darkMode")
        XCTAssertEqual(
            BrowserToolbarAction.allCases.first,
            Optional(BrowserToolbarAction.none)
        )

        service.save(actions: [.none, .share, .none, .more], addressAction: .none)
        XCTAssertEqual(service.actions, [.none, .share, .none, .more])
        XCTAssertEqual(service.addressAction, .none)

        service.save(actions: [.translate, .share, .tabs, .more], addressAction: .translate)
        XCTAssertEqual(service.actions, [.translate, .share, .tabs, .more])
        XCTAssertEqual(service.addressAction, .translate)

        service.save(actions: [.home, .back, .tabs, .more], addressAction: .hideToolbar)
        XCTAssertEqual(service.addressAction, .hideToolbar)

        service.reset()
        XCTAssertEqual(service.size, 1)
        XCTAssertEqual(service.actions, BrowserToolbarConfigurationService.defaultActions)
        XCTAssertEqual(service.addressAction, .darkMode)
        XCTAssertEqual(
            defaults.string(forKey: BrowserToolbarConfigurationService.addressActionKey),
            "darkMode"
        )
    }

    func testScrollingCaptureUsesViewportFloorAndMaximumHeight() {
        XCTAssertEqual(
            WebPageCaptureService.fullPageCaptureHeight(contentHeight: 300, viewportHeight: 800),
            800
        )
        XCTAssertEqual(
            WebPageCaptureService.fullPageCaptureHeight(contentHeight: 25_000, viewportHeight: 800),
            WebPageCaptureService.maximumFullPageHeight
        )
        let longPageScale = WebPageCaptureService.fullPageCaptureScale(
            width: WebPageCaptureService.fullPageCaptureWidth(
                contentWidth: 390,
                viewportWidth: 390
            ),
            height: WebPageCaptureService.maximumFullPageHeight,
            displayScale: 3
        )
        XCTAssertGreaterThan(longPageScale, 1)
        XCTAssertLessThanOrEqual(longPageScale, 3)
        XCTAssertLessThanOrEqual(
            WebPageCaptureService.fullPageCaptureWidth(
                contentWidth: 390,
                viewportWidth: 390
            )
                * WebPageCaptureService.maximumFullPageHeight
                * longPageScale
                * longPageScale,
            WebPageCaptureService.maximumFullPagePixelCount + 1
        )
        XCTAssertEqual(
            WebPageCaptureService.fullPageCaptureWidth(contentWidth: 980, viewportWidth: 390),
            980
        )
        XCTAssertEqual(
            WebPageCaptureService.fullPageCaptureWidth(contentWidth: 8_000, viewportWidth: 390),
            WebPageCaptureService.maximumFullPageWidth
        )
    }

    func testWebCaptureKeepsSnapshotWidthInViewCoordinates() {
        let bounds = CGRect(x: 18, y: 24, width: 390, height: 720)
        let configuration = WebPageCaptureService.snapshotConfiguration(for: bounds)

        XCTAssertEqual(configuration.rect, CGRect(x: 0, y: 0, width: 390, height: 720))
        XCTAssertEqual(configuration.snapshotWidth?.doubleValue, 390)
        XCTAssertTrue(configuration.afterScreenUpdates)
    }

    func testWebCaptureTilesCoverTheEntireHorizontalDocument() {
        let spans = WebPageCaptureService.tileSpans(
            totalLength: 980,
            viewportLength: 390,
            maximumContentOffset: 590
        )

        XCTAssertEqual(
            spans,
            [
                .init(destinationOrigin: 0, contentOffset: 0, sourceOrigin: 0, length: 390),
                .init(destinationOrigin: 390, contentOffset: 390, sourceOrigin: 0, length: 390),
                .init(destinationOrigin: 780, contentOffset: 590, sourceOrigin: 190, length: 200)
            ]
        )
        XCTAssertEqual(spans.reduce(0) { $0 + $1.length }, 980)
    }

    func testViewportCaptureIncludesAllFourVisibleEdges() async throws {
        let html = #"""
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        html,body{margin:0;width:100%;min-height:1200px;background:#fff;overflow-x:hidden}
        .m{position:fixed;width:36px;height:36px;z-index:9999}
        #tl{left:0;top:0;background:#ff0000} #tr{right:0;top:0;background:#0000ff}
        #bl{left:0;bottom:0;background:#00ff00} #br{right:0;bottom:0;background:#ff00ff}
        </style></head><body>
        <div id="tl" class="m"></div><div id="tr" class="m"></div>
        <div id="bl" class="m"></div><div id="br" class="m"></div>
        </body></html>
        """#
        let (window, webView) = try await makeCaptureWebView(
            html: html,
            size: CGSize(width: 390, height: 500)
        )
        defer { window.isHidden = true }

        let result = try await WebPageCaptureService.capture(.viewport, from: webView)

        XCTAssertEqual(result.image.size.width, 390, accuracy: 0.5)
        XCTAssertEqual(result.image.size.height, 500, accuracy: 0.5)
        assertPixel(result.image, at: CGPoint(x: 12, y: 12), resembles: (255, 0, 0))
        assertPixel(result.image, at: CGPoint(x: 378, y: 12), resembles: (0, 0, 255))
        assertPixel(result.image, at: CGPoint(x: 12, y: 488), resembles: (0, 255, 0))
        assertPixel(result.image, at: CGPoint(x: 378, y: 488), resembles: (255, 0, 255))
    }

    func testFullPageCaptureIncludesHorizontalAndVerticalEdges() async throws {
        let html = #"""
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=1, shrink-to-fit=no">
        <style>
        html,body{margin:0;padding:0;width:780px;min-width:780px;height:1200px;background:#fff}
        .edge{position:absolute;z-index:1}
        #left{left:0;top:0;width:36px;height:1200px;background:#ff0000}
        #right{left:744px;top:0;width:36px;height:1200px;background:#0000ff}
        #bottom{left:0;top:1164px;width:780px;height:36px;background:#00ff00;z-index:2}
        </style></head><body>
        <div id="left" class="edge"></div><div id="right" class="edge"></div>
        <div id="bottom" class="edge"></div>
        </body></html>
        """#
        let (window, webView) = try await makeCaptureWebView(
            html: html,
            size: CGSize(width: 390, height: 500)
        )
        defer { window.isHidden = true }

        var progress: [(completed: Int, total: Int)] = []
        let result = try await WebPageCaptureService.capture(.fullPage, from: webView) { progress.append(($0, $1)) }
        let total = try XCTUnwrap(progress.last?.total)
        XCTAssertGreaterThan(total, 1)
        XCTAssertEqual(progress.map(\.completed), Array(0...total))
        XCTAssertTrue(progress.allSatisfy { $0.total == total })

        XCTAssertEqual(result.image.size.width, 780, accuracy: 1)
        XCTAssertEqual(result.image.size.height, 1200, accuracy: 1)
        assertPixel(result.image, at: CGPoint(x: 12, y: 100), resembles: (255, 0, 0))
        assertPixel(result.image, at: CGPoint(x: 768, y: 100), resembles: (0, 0, 255))
        assertPixel(result.image, at: CGPoint(x: 390, y: 1188), resembles: (0, 255, 0))
    }

    func testFullPageCaptureCompletesWhenPageStopsAnimationFrameCallbacks() async throws {
        executionTimeAllowance = 15
        let (window, webView) = try await makeCaptureWebView(
            html: """
            <html><head><meta name="viewport" content="width=device-width, initial-scale=1">
            <style>html,body{margin:0;background:#ff0000;height:900px}</style></head>
            <body>Capture fixture</body></html>
            """, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        _ = try await webView.evaluateJavaScript("window.requestAnimationFrame = function() { return 0; }; true;")

        let result = try await WebPageCaptureService.capture(.fullPage, from: webView)

        XCTAssertEqual(result.image.size.height, 900, accuracy: 1)
        assertPixel(result.image, at: CGPoint(x: 100, y: 850), resembles: (255, 0, 0))
    }

    func testWebCaptureUsesThePageBackgroundForItsHorizontalFrame() throws {
        let color = try XCTUnwrap(
            WebPageCaptureService.colorFromComputedCSS("rgba(245, 246, 248, 0.9)")
        )
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        XCTAssertEqual(red, 245 / 255, accuracy: 0.001)
        XCTAssertEqual(green, 246 / 255, accuracy: 0.001)
        XCTAssertEqual(blue, 248 / 255, accuracy: 0.001)
        XCTAssertEqual(alpha, 0.9, accuracy: 0.001)
        XCTAssertTrue(WebPageCaptureService.pageBackgroundColorScript.contains("document.body"))
        XCTAssertTrue(WebPageCaptureService.pageBackgroundColorScript.contains("document.documentElement"))
    }

    func testWebPagePDFLayoutUsesConsistentPagesAndCapsPathologicalDocuments() {
        let layout = WebPagePDFService.pageLayout(
            contentSize: CGSize(width: 390, height: 1_400),
            viewportSize: CGSize(width: 390, height: 500)
        )

        XCTAssertEqual(layout.rects.count, 3)
        XCTAssertFalse(layout.wasLimited)
        XCTAssertTrue(layout.rects.allSatisfy { rect in
            abs(rect.height / rect.width - WebPagePDFService.pageAspectRatio) < 0.001
        })
        XCTAssertEqual(layout.rects[1].minY, layout.rects[0].maxY, accuracy: 0.001)

        let limited = WebPagePDFService.pageLayout(
            contentSize: CGSize(width: 390, height: 1_000_000),
            viewportSize: CGSize(width: 390, height: 500)
        )
        XCTAssertEqual(limited.rects.count, WebPagePDFService.maximumPageCount)
        XCTAssertTrue(limited.wasLimited)
    }

    func testWebPagePDFExportKeepsTextSelectableAcrossPages() async throws {
        let html = #"""
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        html,body{margin:0;width:100%;height:1400px;background:white;color:black}
        h1{margin:24px;font-size:32px} p{margin:760px 24px 0;font-size:20px}
        </style></head><body>
        <h1>Selectable Vector Heading</h1>
        <p>Selectable text on a later PDF page.</p>
        </body></html>
        """#
        let (window, webView) = try await makeCaptureWebView(
            html: html,
            size: CGSize(width: 390, height: 500)
        )
        defer { window.isHidden = true }

        var progress: [(completed: Int, total: Int)] = []
        let result = try await WebPagePDFService.export(from: webView, title: "Vector PDF Test") { progress.append(($0, $1)) }
        XCTAssertEqual(progress.map(\.completed), Array(0...result.pageCount))
        XCTAssertTrue(progress.allSatisfy { $0.total == result.pageCount })
        let document = try XCTUnwrap(PDFDocument(data: result.data))
        let selectableText = (0..<document.pageCount)
            .compactMap { document.page(at: $0)?.string }
            .joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)

        XCTAssertEqual(document.pageCount, result.pageCount)
        XCTAssertGreaterThan(document.pageCount, 1)
        XCTAssertTrue(
            selectableText.contains("Selectable Vector Heading"),
            "Extracted PDF text: \(selectableText)"
        )
        XCTAssertTrue(
            selectableText.contains("Selectable text on a later PDF page"),
            "Extracted PDF text: \(selectableText)"
        )
        XCTAssertEqual(result.fileName, "Vector PDF Test.pdf")
    }

    private func makeCaptureWebView(
        html: String,
        size: CGSize,
        baseURL: URL? = URL(string: "https://capture.test"),
        configuration: WKWebViewConfiguration? = nil
    ) async throws -> (UIWindow, WKWebView) {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.windowLevel = .alert + 1
        let viewController = UIViewController()
        let webView = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration ?? WKWebViewConfiguration())
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        viewController.loadViewIfNeeded()
        viewController.view.frame = window.bounds
        viewController.view.addSubview(webView)
        window.rootViewController = viewController
        window.makeKeyAndVisible()
        viewController.view.layoutIfNeeded()
        let ready = expectation(description: "Capture fixture navigation finished")
        let navigation = CaptureFixtureNavigation(ready: ready)
        webView.navigationDelegate = navigation
        webView.loadHTMLString(html, baseURL: baseURL)
        await fulfillment(of: [ready], timeout: 20)
        webView.navigationDelegate = nil
        if let error = navigation.error { window.isHidden = true; throw error }
        guard navigation.finished else { window.isHidden = true; webView.stopLoading(); throw ReadingToolError.invalid }
        try await Task.sleep(nanoseconds: 150_000_000)
        return (window, webView)
    }

    private final class CaptureFixtureNavigation: NSObject, WKNavigationDelegate {
        let ready: XCTestExpectation
        var finished = false
        var error: Error?
        init(ready: XCTestExpectation) { self.ready = ready }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { complete() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { complete(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { complete(error) }
        private func complete(_ error: Error? = nil) {
            guard !finished else { return }
            self.error = error; finished = true; ready.fulfill()
        }
    }

    private func assertPixel(
        _ image: UIImage,
        at point: CGPoint,
        resembles expected: (UInt8, UInt8, UInt8),
        tolerance: Int = 24,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let ciImage = CIImage(image: image) else {
            XCTFail("Unable to create CIImage", file: file, line: line)
            return
        }
        let scale = image.scale
        let pixelX = ciImage.extent.minX + point.x * scale
        let pixelY = ciImage.extent.maxY - point.y * scale - 1
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.cacheIntermediates: false]).render(
            ciImage,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: pixelX, y: pixelY, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        XCTAssertLessThanOrEqual(abs(Int(pixel[0]) - Int(expected.0)), tolerance, file: file, line: line)
        XCTAssertLessThanOrEqual(
            abs(Int(pixel[1]) - Int(expected.1)),
            tolerance,
            "Pixel was \(pixel)",
            file: file,
            line: line
        )
        XCTAssertLessThanOrEqual(
            abs(Int(pixel[2]) - Int(expected.2)),
            tolerance,
            "Pixel was \(pixel)",
            file: file,
            line: line
        )
    }

    func testGoogleTranslationURLMapsSimplifiedChineseAndPreservesPageURL() throws {
        let pageURL = try XCTUnwrap(URL(string: "https://example.com/article?q=hello%20world"))
        let url = try XCTUnwrap(googleTranslationURL(pageURL: pageURL, target: "zh-Hans"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let values = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })

        XCTAssertEqual(values["sl"], "auto")
        XCTAssertEqual(values["tl"], "zh-CN")
        XCTAssertEqual(values["u"], pageURL.absoluteString)
    }

    func testGoogleTranslationCatalogCoversEveryAppLanguage() {
        let targets = WebTranslationLanguageCatalog.googleTargets()

        XCTAssertGreaterThan(targets.count, 180)
        XCTAssertNotNil(targets.first { $0.id == "zh-CN" })
        XCTAssertNotNil(targets.first { $0.id == "zh-TW" })
        for language in AppConstants.supportedLanguages {
            XCTAssertNotNil(
                WebTranslationLanguageCatalog.bestMatch(for: language.code, in: targets),
                "Missing Google translation target for \(language.code)"
            )
        }
    }

    func testGoogleTranslationURLMapsTraditionalChineseAndRejectsLocalFiles() throws {
        let pageURL = try XCTUnwrap(URL(string: "https://example.com/article"))
        let url = try XCTUnwrap(googleTranslationURL(pageURL: pageURL, target: "zh-Hant"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let values = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })

        XCTAssertEqual(values["tl"], "zh-TW")
        XCTAssertNil(
            googleTranslationURL(
                pageURL: URL(fileURLWithPath: "/tmp/private.html"),
                target: "en"
            )
        )
    }

    func testGoogleTranslationURLChangesTargetWithoutNestingTranslatedPage() throws {
        let firstTranslation = try XCTUnwrap(
            googleTranslationURL(
                pageURL: URL(string: "https://example.com/article?q=swift"),
                target: "zh-CN"
            )
        )
        let changedTranslation = try XCTUnwrap(
            googleTranslationURL(pageURL: firstTranslation, target: "ja")
        )
        let components = try XCTUnwrap(
            URLComponents(url: changedTranslation, resolvingAgainstBaseURL: false)
        )
        let values = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap {
            item in item.value.map { (item.name, $0) }
        })

        XCTAssertEqual(values["tl"], "ja")
        XCTAssertEqual(values["u"], "https://example.com/article?q=swift")
    }

    func testGoogleTranslationURLRecoversOriginalURLFromProxyHost() throws {
        let proxyURL = try XCTUnwrap(
            URL(string: "https://docs--example-com.translate.goog/guide?item=1&_x_tr_sl=auto&_x_tr_tl=zh-CN")
        )
        let sourceURL = try XCTUnwrap(googleTranslationSourcePageURL(from: proxyURL))

        XCTAssertEqual(sourceURL.absoluteString, "https://docs-example.com/guide?item=1")
    }

    func testAddressTranslationLanguageMatchingHandlesLocalesAndChineseScripts() {
        XCTAssertFalse(
            WebPageLanguageMatcher.shouldOfferTranslation(
                pageIdentifier: "en",
                appIdentifier: "en-GB"
            )
        )
        XCTAssertTrue(
            WebPageLanguageMatcher.shouldOfferTranslation(
                pageIdentifier: "fr",
                appIdentifier: "en-US"
            )
        )
        XCTAssertFalse(
            WebPageLanguageMatcher.shouldOfferTranslation(
                pageIdentifier: "zh-CN",
                appIdentifier: "zh-Hans"
            )
        )
        XCTAssertTrue(
            WebPageLanguageMatcher.shouldOfferTranslation(
                pageIdentifier: "zh-TW",
                appIdentifier: "zh-Hans"
            )
        )
        XCTAssertFalse(
            WebPageLanguageMatcher.shouldOfferTranslation(
                pageIdentifier: nil,
                appIdentifier: "en-US"
            )
        )
    }

    func testGoogleTranslationPageRecognition() throws {
        XCTAssertTrue(
            isGoogleTranslationPageURL(
                URL(string: "https://translate.google.com/translate?sl=auto&tl=fr&u=https://example.com")
            )
        )
        XCTAssertTrue(
            isGoogleTranslationPageURL(
                URL(string: "https://docs--example-com.translate.goog/guide?_x_tr_tl=fr")
            )
        )
        XCTAssertFalse(isGoogleTranslationPageURL(URL(string: "https://example.com/article")))
    }

    func testGooglePageTranslationStopsImageWorkAndAllowsAppleLasso() async throws {
        let target = Locale.Language(identifier: "zh-Hans")
        let languages = WebTranslationLanguageCatalog.appleTargets(from: [target])
        XCTAssertEqual(WebTranslationLanguageCatalog.matchingAppleTarget(for: "zh-CN", in: languages)?.appleLanguage, target)
        XCTAssertNil(WebTranslationLanguageCatalog.matchingAppleTarget(for: "zh-TW", in: languages))
        XCTAssertNil(WebTranslationLanguageCatalog.matchingAppleTarget(for: "zu", in: languages))

        let url = try XCTUnwrap(URL(string: "https://example-com.translate.goog/chapter?_x_tr_tl=zh-CN"))
        let (window, web) = try await makeCaptureWebView(html: "<p>已经翻译的正文</p>",
            size: CGSize(width: 390, height: 500), baseURL: url)
        defer { window.isHidden = true }
        let model = WebViewModel()
        model.webView = web
        model.startImageTranslation(target: target)
        XCTAssertNotNil(model.imageTranslationRequest)
        model.enableGoogleFollowLinkTranslation(target: "zh-CN")
        model.pageDidFinishLoading()
        XCTAssertNil(model.imageTranslationRequest)
        model.startRegionTranslation(target: target)
        XCTAssertEqual(model.regionTranslationRequest?.target, target)
        XCTAssertEqual(model.googleFollowLinkTarget, "zh-CN")
    }

    func testTranslationSiteKeepsEnglishAfterManualAppleTranslationAndRevisitInChineseApp() throws {
        let id = "TranslationRevisit." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        defaults.set("zh-Hans", forKey: AppConstants.StorageKeys.selectedLanguage)
        defaults.set("zh", forKey: WebTranslationPreferences.appleTargetKey)
        let model = WebViewModel()
        model.configureSnapshotPersistence(id: UUID(), isPrivate: false)
        let url = try XCTUnwrap(URL(string: "https://news.example.org/a"))
        model.updateCurrentURL(url)
        model.recordAppleTranslation(source: Locale.Language(identifier: "zh-Hans"),
                                     target: Locale.Language(identifier: "en"), includeImages: false)
        let page = try XCTUnwrap(model.translationPage)
        let choice = try XCTUnwrap(WebTranslationRules.panelChoice(page: page, current: model.currentTranslationChoice,
                                                                 defaults: defaults))
        XCTAssertEqual(choice, .init(provider: .apple, target: "en"))
        WebTranslationRules.update(page.site, from: nil, to: choice, defaults: defaults)

        model.resetPageTranslationState()
        XCTAssertNil(model.currentTranslationChoice)
        let next = try XCTUnwrap(URL(string: "https://news.example.org/b"))
        model.updateCurrentURL(next)
        XCTAssertEqual(WebTranslationRules.panelChoice(page: model.translationPage, current: nil, defaults: defaults), choice)
        XCTAssertEqual(WebTranslationRules.automaticRule(for: next, source: "zh-CN", isPrivate: false,
                                                         defaults: defaults), choice)
        XCTAssertEqual(defaults.string(forKey: WebTranslationPreferences.appleTargetKey), "zh")
        XCTAssertEqual(defaults.string(forKey: AppConstants.StorageKeys.selectedLanguage), "zh-Hans")
    }

    func testTranslationSiteTargetPickerUpdatesExistingRuleWithoutChangingLanguageRule() throws {
        let id = "TranslationPicker." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let url = try XCTUnwrap(URL(string: "https://news.example.org/article"))
        let page = try XCTUnwrap(WebTranslationRules.Page(url: url, source: "fr", isPrivate: false))
        let language = try XCTUnwrap(page.language)
        let original = WebTranslationRules.Rule(provider: .apple, target: "zh", includeImages: true)
        let global = WebTranslationRules.Rule(provider: .apple, target: "zh")
        WebTranslationRules.update(language, from: nil, to: global, defaults: defaults)
        WebTranslationRules.update(page.site, from: nil, to: original, defaults: defaults)
        WebTranslationRules.selectTarget("en", provider: .apple, on: page, replacing: "zh", defaults: defaults)
        let english = original.changingTarget(to: "en")
        XCTAssertEqual(WebTranslationRules.read(defaults), [page.site: english, language: global])
        XCTAssertEqual(english.includeImages, true)
        XCTAssertEqual(WebTranslationRules.automaticRule(for: url, source: "fr", isPrivate: false,
                                                         defaults: defaults), english)
        // A stale picker, another provider, or a private tab must not overwrite the site.
        WebTranslationRules.selectTarget("ja", provider: .apple, on: page, replacing: "zh", defaults: defaults)
        WebTranslationRules.selectTarget("ja", provider: .google, on: page, replacing: "en", defaults: defaults)
        WebTranslationRules.selectTarget("ja", provider: .apple, on: nil, replacing: "en", defaults: defaults)
        XCTAssertEqual(WebTranslationRules.read(defaults)[page.site], english)
        WebTranslationRules.update(page.site, from: english, to: nil, defaults: defaults)
        WebTranslationRules.selectTarget("en", provider: .apple, on: page, replacing: "zh", defaults: defaults)
        XCTAssertEqual(WebTranslationRules.read(defaults), [language: global])
    }

    func testTranslationPreferencesRetainImageAndGoogleTargetsWhenPanelReopens() async throws {
        let (window, webView) = try await makeCaptureWebView(html: "<p>这是测试网页。</p>", size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let model = WebViewModel()
        model.webView = webView
        let url = try XCTUnwrap(webView.url)
        model.updateCurrentURL(url)
        model.startImageTranslation(target: Locale.Language(identifier: "en"))
        XCTAssertEqual(model.currentTranslationChoice, .init(provider: .apple, target: "en", includeImages: true))
        model.resetPageTranslationState()
        XCTAssertNil(model.currentTranslationChoice)
        let translated = try XCTUnwrap(googleTranslationURL(pageURL: url, target: "en"))
        model.updateCurrentURL(translated)
        XCTAssertEqual(model.currentTranslationChoice, .init(provider: .google, target: "en"))
        model.updateCurrentURL(url)
        XCTAssertNil(model.currentTranslationChoice)
    }

    func testTranslationRulesMatchExactHostBeforeSourceLanguageAndIgnoreRegion() throws {
        let id = "TranslationRules." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let url = try XCTUnwrap(URL(string: "https://News.Example.org/a?q=unrelated#top"))
        let page = try XCTUnwrap(WebTranslationRules.Page(url: url, source: "en-GB", isPrivate: false))
        XCTAssertEqual(page.site, "site.news.example.org")
        XCTAssertEqual(page.language, "language.en")
        XCTAssertEqual(WebTranslationRules.languageKey("pt-PT"), WebTranslationRules.languageKey("pt-BR"))
        XCTAssertEqual(WebTranslationRules.languageKey("zh-Hant"), WebTranslationRules.languageKey("zh-TW"))
        XCTAssertNotEqual(WebTranslationRules.languageKey("zh-CN"), WebTranslationRules.languageKey("zh-TW"))
        XCTAssertNil(WebTranslationRules.languageKey("und"))
        let language = WebTranslationRules.Rule(provider: .apple, target: "ja")
        let site = WebTranslationRules.Rule(provider: .apple, target: "zh")
        let languageKey = try XCTUnwrap(page.language)
        WebTranslationRules.update(languageKey, from: nil, to: language, defaults: defaults)
        WebTranslationRules.update(page.site, from: nil, to: site, defaults: defaults)
        let stored = try XCTUnwrap(defaults.data(forKey: WebTranslationRules.storageKey))
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("unrelated"))
        func rule(_ url: URL, _ source: String) -> WebTranslationRules.Rule? {
            WebTranslationRules.automaticRule(for: url, source: source, isPrivate: false, defaults: defaults)
        }
        XCTAssertEqual(rule(url, "en-US"), site)
        XCTAssertEqual(rule(url, "fr"), site)
        XCTAssertNil(rule(url, "zh-Hans"))
        let other = try XCTUnwrap(URL(string: "https://www.news.example.org/a"))
        XCTAssertEqual(rule(other, "en-US"), language)
        XCTAssertNil(rule(other, "fr"))
        WebTranslationRules.update(page.site, from: site, to: nil, defaults: defaults)
        XCTAssertEqual(rule(url, "en-GB"), language)
        WebTranslationRules.update(page.site, from: site, to: language, defaults: defaults)
        XCTAssertNil(rule(url, "fr"), "A stale picker must not recreate a deleted rule.")
    }

    func testTranslationRulesKeepPrivatePagesAndSensitiveLinksOutOfGoogle() throws {
        let id = "TranslationRules." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let google = WebTranslationRules.Rule(provider: .google, target: "zh-CN")
        WebTranslationRules.update("language.fr", from: nil, to: google, defaults: defaults)
        let url = try XCTUnwrap(URL(string: "https://news.example.org/story?page=2"))
        func match(_ url: URL) -> WebTranslationRules.Rule? {
            WebTranslationRules.automaticRule(for: url, source: "fr", isPrivate: false, defaults: defaults)
        }
        XCTAssertNil(match(url))
        defaults.set(true, forKey: WebTranslationRules.googlePermissionKey)
        XCTAssertEqual(match(url), google)
        XCTAssertNil(WebTranslationRules.automaticRule(for: url, source: "fr", isPrivate: true, defaults: defaults))
        XCTAssertNil(WebTranslationRules.Page(url: url, source: "fr", isPrivate: true))
        XCTAssertNil(WebTranslationRules.automaticRule(for: url, source: nil, isPrivate: false, defaults: defaults))
        for value in ["https://127.0.0.1/", "https://printer.local/", "https://name:pass@example.org/",
                      "https://example.org/?access_token=a", "https://example.org/#secret",
                      "https://example.org:8443/", "file:///tmp/a"] {
            XCTAssertNil(match(try XCTUnwrap(URL(string: value))), value)
        }
        let translated = try XCTUnwrap(googleTranslationURL(pageURL: url, target: google.target))
        XCTAssertNil(match(translated))
        XCTAssertEqual(WebTranslationRules.Page(url: translated, source: "fr", isPrivate: false)?.site,
                       "site.news.example.org")
    }

    func testTranslationIsOnePageUnlessTabFollowingIsChosen() {
        let model = WebViewModel()
        let source = Locale.Language(identifier: "fr"), target = Locale.Language(identifier: "en")
        model.recordAppleTranslation(source: source, target: target, includeImages: false)
        XCTAssertTrue(model.isPageTranslationApplied)
        XCTAssertNil(model.followLinkTranslation)
        model.setTranslationFollowing(true, target: "en")
        XCTAssertEqual(model.followLinkTranslation?.sourceIdentifier, "fr")
        model.setTranslationFollowing(false, target: "en")
        XCTAssertNil(model.followLinkTranslation)
        model.recordGoogleTranslation(target: "en")
        XCTAssertNil(model.googleFollowLinkTarget)
        model.restoreOriginalTranslation()
        XCTAssertFalse(model.isPageTranslationApplied)
        XCTAssertFalse(model.translatesFollowingLinks)
    }

    func testAutomaticTranslationChecksEachDocumentOnceAndSkipsRestore() async throws {
        let (window, webView) = try await makeCaptureWebView(
            html: "<html lang='fr'><body>Bonjour</body></html>", size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let original = try XCTUnwrap(webView.url)
        let model = WebViewModel()
        model.webView = webView
        model.updateCurrentURL(original)
        let defaults = UserDefaults.standard
        let oldRules = defaults.object(forKey: WebTranslationRules.storageKey)
        let oldConsent = defaults.object(forKey: WebTranslationRules.googlePermissionKey)
        defer {
            defaults.set(oldRules, forKey: WebTranslationRules.storageKey)
            defaults.set(oldConsent, forKey: WebTranslationRules.googlePermissionKey)
        }
        let rule = WebTranslationRules.Rule(provider: .google, target: "zh-CN")
        defaults.set(try JSONEncoder().encode(["site.capture.test": rule]), forKey: WebTranslationRules.storageKey)
        defaults.set(true, forKey: WebTranslationRules.googlePermissionKey)
        let blocker = CancelTranslationNavigation()
        webView.navigationDelegate = blocker
        defer { webView.navigationDelegate = nil }
        model.pageDidFinishLoading(allowAutomaticTranslation: false)
        await model.refreshPageTranslationState()
        XCTAssertEqual(model.currentURL, original)
        model.pageDidFinishLoading(allowAutomaticTranslation: true)
        await model.refreshPageTranslationState()
        XCTAssertEqual(model.currentURL, googleTranslationURL(pageURL: original, target: "zh-CN"))
        model.restoreOriginalTranslation()
        model.resetPageTranslationState()
        model.updateCurrentURL(original)
        model.pageDidFinishLoading(allowAutomaticTranslation: true)
        await model.refreshPageTranslationState()
        await model.refreshPageTranslationState()
        XCTAssertEqual(model.currentURL, original)
        model.resetPageTranslationState()
        model.pageDidFinishLoading(allowAutomaticTranslation: true)
        await model.refreshPageTranslationState()
        XCTAssertTrue(isGoogleTranslationPageURL(model.currentURL))
    }

    private final class CancelTranslationNavigation: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(.cancel)
        }
    }

    @MainActor
    func testFollowLinkTranslationKeepsChoiceAcrossNavigationUntilRestored() {
        let model = WebViewModel()
        model.enableAppleFollowLinkTranslation(
            source: Locale.Language(identifier: "en"),
            target: Locale.Language(identifier: "zh-Hans")
        )
        let startedAt = model.pageRevision
        XCTAssertEqual(model.followLinkTranslation?.startAfterPageRevision, startedAt)
        model.resetPageTranslationState()
        model.pageDidFinishLoading()
        XCTAssertEqual(model.pageRevision, startedAt + 1)
        XCTAssertEqual(model.followLinkTranslation?.targetIdentifier, "zh")
        model.enableGoogleFollowLinkTranslation(target: "ja")
        XCTAssertNil(model.followLinkTranslation)
        XCTAssertEqual(model.googleFollowLinkTarget, "ja")
        model.disableFollowLinkTranslation()
        XCTAssertNil(model.googleFollowLinkTarget)
    }

    func testTranslationLanguageIdentifierUsesMinimalUnambiguousIdentifier() {
        XCTAssertEqual(
            WebTranslationLanguageCatalog.identifier(for: Locale.Language(identifier: "zh-Hans")),
            "zh"
        )
        XCTAssertEqual(
            WebTranslationLanguageCatalog.identifier(for: Locale.Language(identifier: "pt-BR")),
            "pt"
        )
        XCTAssertEqual(
            WebTranslationLanguageCatalog.identifier(for: Locale.Language(identifier: "pt-PT")),
            "pt-PT"
        )
    }

    func testTranslationShortcutResolvesSavedTargetLikeTranslationPanel() {
        let targets = [
            WebTranslationTarget(id: "en", title: "English", flag: "", appleLanguage: Locale.Language(identifier: "en")),
            WebTranslationTarget(id: "zh", title: "Simplified Chinese", flag: "", appleLanguage: Locale.Language(identifier: "zh-Hans")),
            WebTranslationTarget(id: "zh-TW", title: "Traditional Chinese", flag: "", appleLanguage: Locale.Language(identifier: "zh-Hant"))
        ]
        XCTAssertEqual(WebTranslationLanguageCatalog.resolvedTargetID("zh-Hant", in: targets), "zh-TW")
        XCTAssertEqual(WebTranslationLanguageCatalog.resolvedTargetID("zh-CN", in: targets), "zh")
        XCTAssertNil(WebTranslationLanguageCatalog.resolvedTargetID("en", in: []))
    }

    func testTranslationSourceDetectorUsesDominantPageLanguageAndFiltersConfidentOutlier() throws {
        let fragments = [
            PageTranslationFragment(
                id: "article-1",
                text: "Artificial intelligence enables computers to learn patterns, reason, and solve complex problems."
            ),
            PageTranslationFragment(
                id: "article-2",
                text: "Modern systems combine language understanding with visual perception and planning."
            ),
            PageTranslationFragment(id: "short-label", text: "Home"),
            PageTranslationFragment(
                id: "outlier",
                text: "这是一段明显属于另一种语言的较长网页内容，不应放进同一个批量翻译请求。"
            )
        ]

        let source = try XCTUnwrap(WebTranslationSourceDetector.dominantLanguage(in: fragments))
        XCTAssertEqual(source.languageCode?.identifier, "en")

        let matching = WebTranslationSourceDetector.matchingFragments(fragments, source: source)
        XCTAssertTrue(matching.contains { $0.id == "article-1" })
        XCTAssertTrue(matching.contains { $0.id == "article-2" })
        XCTAssertTrue(matching.contains { $0.id == "short-label" })
        XCTAssertFalse(matching.contains { $0.id == "outlier" })
    }

    func testImageTranslationDoesNotSelectLanguagePackFromChinesePageBadges() async throws {
        let html = #"""
        <!doctype html><html lang="zh-CN"><body>
        <main><h2>百度搜索结果</h2><p>查看相关网页、图片和最新资讯。</p></main>
        </body></html>
        """#
        let (window, webView) = try await makeCaptureWebView(html: html, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let snapshot = try await WebPageTranslationBridge.extract(from: webView)
        let target = Locale.Language(identifier: "zh-Hans")
        let badges = ["BAIDU", "AI 搜索", "san", "VIP", "news.baidu.com"].map { translationRegion($0) }

        XCTAssertEqual(snapshot.declaredLanguage, "zh-CN")
        XCTAssertNotNil(snapshot.pageLanguage)
        XCTAssertNil(WebTranslationSourceDetector.translationSource(snapshot.pageLanguage, target: target))
        XCTAssertNil(WebTranslationSourceDetector.imageLanguage(in: badges))
    }

    func testImageTranslationAcceptsForeignDialogueOnPageAlreadyInTargetLanguage() throws {
        let target = Locale.Language(identifier: "zh-Hans")
        let dialogue = [
            ("en", "We need to make sure it fits before we leave the room."),
            ("tr", "Bugün hava çok güzel olduğu için arkadaşlarımla birlikte parka gitmek istiyorum."),
            ("zh-Hant", "這部漫畫講述了一群朋友踏上旅程，尋找失落文明的故事。")
        ]

        for (expected, text) in dialogue {
            let detected = WebTranslationSourceDetector.imageLanguage(in: [translationRegion(text)])
            let source = try XCTUnwrap(WebTranslationSourceDetector.translationSource(detected, target: target))
            XCTAssertTrue(WebPageLanguageMatcher.representsSameLanguage(source.minimalIdentifier, expected))
        }

        let chinese = translationRegion("这部漫画讲述了一群朋友踏上旅程，寻找失落文明的故事。")
        let detected = try XCTUnwrap(WebTranslationSourceDetector.imageLanguage(in: [chinese]))
        XCTAssertNil(WebTranslationSourceDetector.translationSource(detected, target: target))

        let splitDialogue = ["THE BLAZING KING", "OF SUPREME BLADE WAS", "JUST FORCED BACK!"].map { translationRegion($0) }
        XCTAssertEqual(WebTranslationSourceDetector.imageLanguage(in: splitDialogue)?.languageCode?.identifier, "en")
    }

    func testImageTranslationWaitsForDialogueAfterSixBlankImages() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Image recognition requires iOS 18") }
        func source(_ label: String) -> String {
            let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='100' height='56'><!--\(label)--></svg>"
            return "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        }
        let dialogueSource = source("dialogue")
        let blankImages = String(repeating: "<img src=\"\(source("blank"))\" width=\"100\" height=\"56\">", count: 6)
        let (window, web) = try await makeCaptureWebView(html: """
        <!doctype html><html lang="zh-Hans"><meta name="viewport" content="width=device-width,initial-scale=1">
        <body><main class="chapter-images">\(blankImages)</main></body></html>
        """, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let model = WebViewModel()
        model.webView = web
        model.startImageTranslation(target: Locale.Language(identifier: "zh-Hans"))
        let request = try XCTUnwrap(model.imageTranslationRequest)
        let snapshot = try await WebPageTranslationBridge.extract(from: web, allowEmpty: true)
        XCTAssertTrue(snapshot.fragments.isEmpty)
        let sampling = Task {
            try await ImageTranslationRuntime(viewModel: model).sampleSource(request, snapshot: snapshot, fallback: nil, in: web) { image in
                guard image.url.absoluteString == dialogueSource else { return [] }
                return ["THE BLAZING KING", "OF SUPREME BLADE WAS", "JUST FORCED BACK!"].map { translationRegion($0) }
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(25))
            sampling.cancel()
        }
        defer { timeout.cancel(); sampling.cancel(); model.cancelImageTranslation() }
        for _ in 0..<200 {
            if !model.isTranslatingPage { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(model.isTranslatingPage, "While waiting, the toolbar should show no active progress")
        XCTAssertEqual(model.imageTranslationRequest, request)
        let scanned = try await web.evaluateJavaScript("Object.keys(window.__souloPageTranslation.images).length")
        XCTAssertEqual(scanned as? Int, 6)

        _ = try await web.callAsyncJavaScript("""
        const image = new Image(350, 90);
        image.loading = 'lazy';
        image.src = source;
        document.querySelector('main').append(image);
        """, arguments: ["source": dialogueSource], in: nil, contentWorld: .page)
        let (source, regions) = try await sampling.value
        XCTAssertEqual(source.languageCode?.identifier, "en")
        XCTAssertTrue(regions.contains { $0.text.uppercased().contains("BLAZING KING") })
        await WebImageTranslationBridge.stopScanning(in: web, token: snapshot.token)
    }

    private func translationRegion(_ text: String) -> WebComicTextRegion {
        WebComicTextRegion(id: text, imageID: "test", text: text, rect: .zero,
                           lineHeight: 12, background: .light, fillColor: nil)
    }

    func testWebViewModelDetectsPageLanguageAndAppliedTranslation() async throws {
        let html = #"""
        <!doctype html><html lang="fr"><body>
        <main>La traduction de cette page permet aux utilisateurs de lire clairement le contenu
        dans leur langue préférée. Cette phrase fournit suffisamment de texte français fiable.</main>
        </body></html>
        """#
        let (window, webView) = try await makeCaptureWebView(
            html: html,
            size: CGSize(width: 390, height: 500)
        )
        defer { window.isHidden = true }
        _ = try await webView.evaluateJavaScript(
            "window.__souloPageTranslation = { isTranslated: true, entries: {} }"
        )

        let viewModel = WebViewModel()
        viewModel.webView = webView
        await viewModel.refreshPageTranslationState()

        XCTAssertEqual(
            Locale.Language(identifier: viewModel.pageLanguageIdentifier ?? "")
                .languageCode?.identifier,
            "fr"
        )
        XCTAssertTrue(viewModel.isPageTranslationApplied)
    }

    func testPageTranslationBridgePreservesDOMAndRestoresOriginalText() async throws {
        let html = #"""
        <!doctype html><html><body>
        <main id="article">  Hello <strong>world</strong><code>do-not-translate</code></main>
        </body></html>
        """#
        let (window, webView) = try await makeCaptureWebView(
            html: html,
            size: CGSize(width: 390, height: 500)
        )
        defer { window.isHidden = true }
        let originalValue = try await webView.evaluateJavaScript(
            "document.getElementById('article').innerHTML"
        )
        let originalHTML = try XCTUnwrap(originalValue as? String)

        let snapshot = try await WebPageTranslationBridge.extract(from: webView)
        let extractedValue = try await webView.evaluateJavaScript(
            "document.getElementById('article').innerHTML"
        )
        let extractedHTML = try XCTUnwrap(extractedValue as? String)

        XCTAssertEqual(extractedHTML, originalHTML)
        XCTAssertEqual(Set(snapshot.fragments.map(\.text)), Set(["Hello", "world"]))

        let translations = snapshot.fragments.map { fragment in
            (id: fragment.id, text: fragment.text == "Hello" ? "你好" : "世界")
        }
        try await WebPageTranslationBridge.apply(translations, snapshot: snapshot, to: webView)
        let translatedValue = try await webView.evaluateJavaScript(
            "document.getElementById('article').textContent"
        )
        let translatedText = try XCTUnwrap(translatedValue as? String)
        XCTAssertTrue(translatedText.contains("你好"))
        XCTAssertTrue(translatedText.contains("世界"))
        XCTAssertTrue(translatedText.contains("do-not-translate"))

        try await WebPageTranslationBridge.restore(on: webView)
        let restoredValue = try await webView.evaluateJavaScript(
            "document.getElementById('article').innerHTML"
        )
        let restoredHTML = try XCTUnwrap(restoredValue as? String)
        XCTAssertEqual(restoredHTML, originalHTML)
    }

    func testImageTranslationIsOptInAndFollowsImageLayout() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Image translation requires iOS 18") }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 2_200), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 2_200))
            UIColor.black.setFill()
            context.fill(CGRect(x: 100, y: 1_300, width: 400, height: 190))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 43, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            ("WAIT FOR ME" as NSString).draw(at: CGPoint(x: 155, y: 1_360), withAttributes: attributes)
        }
        let encoded = try XCTUnwrap(image.pngData()).base64EncodedString()
        let html = """
        <!doctype html><html lang="en"><head><meta name="viewport" content="width=device-width,initial-scale=1"></head>
        <body><p>Plain webpage text</p>
        <img id="comic" src="data:image/png;base64,\(encoded)" width="300" height="1100">
        </body></html>
        """
        let (window, webView) = try await makeCaptureWebView(html: html, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let plain = try await WebPageTranslationBridge.extract(from: webView)
        XCTAssertTrue(plain.imageRegions.isEmpty)
        XCTAssertEqual(plain.fragments.map(\.text), ["Plain webpage text"])

        let candidates = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: plain)
        let imageCandidate = try XCTUnwrap(candidates.first)
        let regions = try await WebImageTranslationBridge.recognize(imageCandidate, in: webView, pageURL: plain.pageURL,
                                                                  language: Locale.Language(identifier: "en"))
        let snapshot = plain.withImageRegions(regions)
        let region = try XCTUnwrap(snapshot.imageRegions.first { $0.text.uppercased().contains("WAIT FOR ME") })
        XCTAssertGreaterThan(region.rect.minY, 0.60)
        XCTAssertLessThan(region.rect.minY, 0.68)
        XCTAssertEqual(region.background, .dark)
        XCTAssertEqual(region.fillColor, 0)
        try await WebPageTranslationBridge.apply([(region.id, "等等我")], snapshot: snapshot, to: webView)

        let layout = try await webView.callAsyncJavaScript("""
            const image = document.getElementById('comic');
            const host = document.querySelector('[data-soulo-image-translations]');
            const label = host.shadowRoot.querySelector('span').parentElement;
            image.width = 240;
            image.height = 880;
            window.scrollTo(0, 460);
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
            const imageRect = image.getBoundingClientRect();
            const labelRect = label.getBoundingClientRect();
            return {
                text: label.textContent,
                x: (labelRect.left - imageRect.left) / imageRect.width,
                y: (labelRect.top - imageRect.top) / imageRect.height,
                original: image.src.startsWith('data:image/png')
            };
            """, arguments: [:], in: nil, contentWorld: .page)
        let values = try XCTUnwrap(layout as? [String: Any])
        XCTAssertEqual(values["text"] as? String, "等等我")
        XCTAssertEqual(values["original"] as? Bool, true)
        XCTAssertEqual(try XCTUnwrap(values["x"] as? Double), Double(region.rect.minX), accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(values["y"] as? Double), Double(region.rect.minY), accuracy: 0.01)

        let screenshot = XCTAttachment(image: try await webView.takeSnapshot(configuration: nil))
        screenshot.name = "Translated image after scrolling"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let cropped = try await webView.callAsyncJavaScript("""
            const image = document.getElementById('comic');
            image.height = 420;
            image.style.objectFit = 'cover';
            image.style.objectPosition = '50% 100%';
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
            const label = document.querySelector('[data-soulo-image-translations]').shadowRoot.querySelector('span').parentElement;
            return label.getBoundingClientRect().top - image.getBoundingClientRect().top;
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(try XCTUnwrap(cropped as? Double), Double(region.rect.minY) * 880 - 460, accuracy: 1)

        try await WebPageTranslationBridge.restore(on: webView)
        let restored = try await webView.evaluateJavaScript("!document.querySelector('[data-soulo-image-translations]')")
        XCTAssertEqual(restored as? Bool, true)
    }

    func testImageTranslationFitsShortDialogueInsideSmallBubble() async throws {
        let source = "data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20width='250'%20height='120'/%3E"
        let (window, webView) = try await makeCaptureWebView(html: """
        <!doctype html><body><img src="\(source)" width="250" height="120"></body>
        """, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let page = try await WebPageTranslationBridge.extract(from: webView, allowEmpty: true)
        let candidates = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: page)
        let image = try XCTUnwrap(candidates.first)
        let bubble = WebComicTextRegion(id: "bubble", imageID: image.id, text: "RIGHT NOW?",
                                        rect: CGRect(x: 0.35, y: 0.2, width: 0.25, height: 0.04),
                                        lineHeight: 0.03, background: .light, fillColor: 0xFFFFFF)
        let artwork = WebComicTextRegion(id: "artwork", imageID: image.id, text: "ON THE ARTWORK",
                                          rect: CGRect(x: 0.2, y: 0.55, width: 0.4, height: 0.1),
                                          lineHeight: 0.06, background: .artwork, fillColor: nil)
        try await WebPageTranslationBridge.apply(
            [(bubble.id, "现在？"), (artwork.id, "画面上的字")],
            snapshot: page.withImageRegions([bubble, artwork]), to: webView
        )

        let result = try await webView.evaluateJavaScript("""
            (() => {
                const [bubble, artwork] = [...document.querySelector('[data-soulo-image-translations]').shadowRoot.querySelectorAll('span')]
                    .map(content => [content, content.parentElement]);
                const text = bubble[0].getBoundingClientRect();
                const patch = bubble[1].getBoundingClientRect();
                return {
                    fill: bubble[1].style.backgroundColor,
                    top: parseFloat(bubble[1].style.top),
                    fits: text.top >= patch.top - 0.5 && text.bottom <= patch.bottom + 0.5,
                    caption: artwork[1].style.backgroundColor
                };
            })()
            """)
        let styles = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(styles["fill"] as? String, "rgb(255, 255, 255)")
        XCTAssertEqual(try XCTUnwrap(styles["top"] as? Double), 24, accuracy: 0.5)
        XCTAssertEqual(styles["fits"] as? Bool, true)
        XCTAssertEqual(styles["caption"] as? String, "rgba(20, 20, 20, 0.9)")
    }

    func testRegionTranslationMaskKeepsOnlyPixelsInsideLasso() throws {
        let viewport = CGSize(width: 100, height: 100)
        XCTAssertNil(WebTranslationSelection(points: [.zero, CGPoint(x: 25, y: 25), CGPoint(x: 70, y: 70)], viewport: viewport))
        let selection = try XCTUnwrap(WebTranslationSelection(
            points: [.zero, CGPoint(x: 100, y: 0), CGPoint(x: 0, y: 100)], viewport: viewport
        ))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let black = UIGraphicsImageRenderer(size: viewport, format: format).image { renderer in
            UIColor.black.setFill()
            renderer.fill(CGRect(origin: .zero, size: viewport))
        }
        let image = try XCTUnwrap(selection.maskedImage(black))
        let inside = try XCTUnwrap(image.cropping(to: CGRect(x: 10, y: 10, width: 2, height: 2)))
        let outside = try XCTUnwrap(image.cropping(to: CGRect(x: 90, y: 90, width: 2, height: 2)))
        XCTAssertTrue(WebPageCaptureService.containsPagePixels(UIImage(cgImage: inside)))
        XCTAssertFalse(WebPageCaptureService.containsPagePixels(UIImage(cgImage: outside)))
    }

    func testRegionTranslationEditsOnlySelectedWordsAndRestoresTheOriginalNode() async throws {
        let original = "Left Translate these words Right"
        let (window, webView) = try await makeCaptureWebView(html: """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <html lang="en"><body style="margin:0;padding:320px 8px 0">
        <p id="text" style="margin:0;font:18px sans-serif;white-space:nowrap">\(original)</p></body></html>
        """, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }

        func snapshot(selecting phrase: String) async throws -> PageTranslationSnapshot {
            let value = try await webView.callAsyncJavaScript("""
                const node = document.querySelector('#text').firstChild;
                const start = node.nodeValue.indexOf(phrase);
                const range = document.createRange();
                range.setStart(node, start);
                range.setEnd(node, start + phrase.length);
                const rect = range.getBoundingClientRect();
                return [rect.left, rect.top, rect.width, rect.height];
                """, arguments: ["phrase": phrase], in: nil, contentWorld: .page)
            let rect = try XCTUnwrap(value as? [Double])
            let bounds = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]).insetBy(dx: -2, dy: -2)
            let selection = try XCTUnwrap(WebTranslationSelection(points: [
                CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                CGPoint(x: bounds.maxX, y: bounds.maxY), CGPoint(x: bounds.minX, y: bounds.maxY)
            ], viewport: webView.bounds.size), "\(phrase) at \(bounds) in \(webView.bounds.size)")
            return try await WebRegionTranslationBridge.text(in: selection, id: UUID().uuidString, from: webView,
                                                              pageURL: try XCTUnwrap(webView.url))
        }

        let phrase = try await snapshot(selecting: "Translate these words")
        XCTAssertEqual(phrase.fragments.map(\.text), ["Translate these words"])
        let fragment = try XCTUnwrap(phrase.fragments.first)
        try await WebPageTranslationBridge.apply([(fragment.id, "翻译这些文字")], snapshot: phrase, to: webView)
        let afterFirst = try await webView.evaluateJavaScript("document.querySelector('#text').textContent")
        XCTAssertEqual(afterFirst as? String, "Left 翻译这些文字 Right")

        let right = try await snapshot(selecting: "Right")
        XCTAssertEqual(right.fragments.map(\.text), ["Right"])
        let rightFragment = try XCTUnwrap(right.fragments.first)
        try await WebPageTranslationBridge.apply([(rightFragment.id, "右边")], snapshot: right, to: webView)
        let afterSecond = try await webView.evaluateJavaScript("document.querySelector('#text').textContent")
        XCTAssertEqual(afterSecond as? String, "Left 翻译这些文字 右边")

        try await WebPageTranslationBridge.restore(on: webView)
        let restored = try await webView.evaluateJavaScript("document.querySelector('#text').textContent")
        XCTAssertEqual(restored as? String, original)
    }

    func testRegionTranslationScrollsWithPageAndRestoresWithExistingTranslation() async throws {
        let (window, webView) = try await makeCaptureWebView(html: """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <body style="margin:0;min-height:1400px"><p style="margin:0;height:160px">An example heading</p>
        <canvas id="comic" style="width:390px;height:240px;background:#161616"></canvas></body>
        """, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let original = try await WebPageTranslationBridge.extract(from: webView)
        let heading = try XCTUnwrap(original.fragments.first { $0.text == "An example heading" })
        try await WebPageTranslationBridge.apply([(heading.id, "示例标题")], snapshot: original, to: webView)

        let selection = try XCTUnwrap(WebTranslationSelection(points: [CGPoint(x: 40, y: 200), CGPoint(x: 160, y: 200),
            CGPoint(x: 160, y: 260), CGPoint(x: 40, y: 260)], viewport: webView.bounds.size))
        let direct = try await WebRegionTranslationBridge.text(in: selection, id: UUID().uuidString,
                                                               from: webView, pageURL: try XCTUnwrap(webView.url))
        XCTAssertTrue(direct.fragments.isEmpty, "Canvas text still needs the image recognition path")
        let capture = try await WebRegionTranslationBridge.capture(selection, from: webView)
        XCTAssertEqual(capture.size.width / capture.size.height, 2, accuracy: 0.04)
        XCTAssertTrue(WebPageCaptureService.containsPagePixels(capture))
        let id = UUID().uuidString
        let anchor = try await WebRegionTranslationBridge.anchor(selection, id: id, in: webView, pageURL: try XCTUnwrap(webView.url))
        XCTAssertEqual(anchor.token, original.token)
        let region = WebComicTextRegion(id: "dialogue", imageID: id, text: "Right now?",
            rect: CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.6), lineHeight: 0.2, background: .light, fillColor: nil)
        try await WebPageTranslationBridge.apply([(region.id, "现在？")], snapshot: anchor.withImageRegions([region]), to: webView)

        let labelTop = "document.querySelector('[data-soulo-image-translations]').shadowRoot.querySelector('span').getBoundingClientRect().top"
        let start = try await webView.evaluateJavaScript(labelTop)
        _ = try await webView.evaluateJavaScript("window.scrollTo(0, 110)")
        try await Task.sleep(for: .milliseconds(120))
        let scrolled = try await webView.evaluateJavaScript(labelTop)
        XCTAssertEqual(try XCTUnwrap(start as? Double) - XCTUnwrap(scrolled as? Double), 110, accuracy: 1)
        let headingText = try await webView.evaluateJavaScript("document.querySelector('p').textContent")
        XCTAssertEqual(headingText as? String, "示例标题")
        try await WebPageTranslationBridge.restore(on: webView)
        let overlayExists = try await webView.evaluateJavaScript("!!document.querySelector('[data-soulo-image-translations]')")
        XCTAssertEqual(overlayExists as? Bool, false)
        let restoredText = try await webView.evaluateJavaScript("document.querySelector('p').textContent")
        XCTAssertEqual(restoredText as? String, "An example heading")
    }

    func testTranslationActivityTracksWorkWithoutEndingTheImageWatcher() async throws {
        let (window, webView) = try await makeCaptureWebView(html: "<p>Example page</p>", size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let model = WebViewModel()
        model.webView = webView
        model.updateCurrentURL(webView.url)
        model.updateLoading(true)
        XCTAssertFalse(model.canStartRegionTranslation)
        model.markPageContentVisible()
        XCTAssertTrue(model.canStartRegionTranslation, "A painted page can still have resources loading")
        model.startImageTranslation(target: Locale.Language(identifier: "zh-Hans"))
        let request = try XCTUnwrap(model.imageTranslationRequest)
        XCTAssertTrue(model.isTranslatingPage)
        XCTAssertFalse(model.canStartRegionTranslation)
        XCTAssertEqual(model.pageTranslationProgress, 0)
        model.updatePageTranslationProgress(request.id, completed: 2, total: 4)
        XCTAssertEqual(model.pageTranslationProgress, 0.5)

        model.endPageTranslationWork(request.id)
        XCTAssertFalse(model.isTranslatingPage)
        XCTAssertNil(model.pageTranslationProgress)
        XCTAssertEqual(model.imageTranslationRequest, request)
        model.beginPageTranslationWork(request.id)
        XCTAssertTrue(model.isTranslatingPage)
        model.cancelImageTranslation()
        XCTAssertFalse(model.isTranslatingPage)

        let first = UUID(), next = UUID()
        model.beginPageTranslationWork(first)
        model.beginPageTranslationWork(next)
        model.updatePageTranslationProgress(first, completed: 3, total: 3)
        model.endPageTranslationWork(first)
        XCTAssertTrue(model.isTranslatingPage)
        XCTAssertEqual(model.pageTranslationProgress, 0)
        model.updatePageTranslationProgress(next, completed: 3, total: 3)
        XCTAssertEqual(model.pageTranslationProgress, 1)
        model.resetPageTranslationState()
        XCTAssertFalse(model.isTranslatingPage)
    }

    func testImageTranslationJoinsDialogueBeforeSendingItToTranslation() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Image translation requires iOS 18") }
        XCTAssertEqual(WebComicTextRecognition.dialogueText(["WAIT FOR ME", "AT THE GATE."]),
                       "WAIT FOR ME AT THE GATE.")
        XCTAssertEqual(WebComicTextRecognition.dialogueText(["一緒に", "帰ろう。"]), "一緒に帰ろう。")
        XCTAssertEqual(WebComicTextRecognition.dialogueText(["Self-", "defense training."]),
                       "Self-defense training.")
        let english = Locale.Language(identifier: "en")
        XCTAssertEqual(WebComicTranslationInput.text("YOUR COLLAR IS A LITTLE CROOKED. I'LL FIX IT.", source: english),
                       "Your collar is a little crooked. I'll fix it.")
        XCTAssertNil(WebComicTranslationInput.text("EXAMPLE.COM |", source: english))
    }

    func testImageTranslationWakesForLazyImagesAndPrioritizesTheViewport() async throws {
        func source(_ label: String) -> String {
            let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='250' height='120'><!--\(label)--></svg>"
            return "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        }
        let (window, webView) = try await makeCaptureWebView(html: """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><body style="height:3500px">
        <div class="chapter-images">
          <img src="\(source("distant"))" width="250" height="120" style="position:absolute;top:2400px">
          <img src="\(source("nearby"))" width="250" height="120" style="position:absolute;top:740px">
          <img src="\(source("visible"))" width="250" height="120" style="position:absolute;top:100px">
        </div>
        </body>
        """, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let page = try await WebPageTranslationBridge.extract(from: webView, allowEmpty: true)
        let visible = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: page)
        XCTAssertEqual(visible.first?.url.absoluteString, source("visible"))
        let nearby = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: page)
        XCTAssertEqual(nearby.first?.url.absoluteString, source("nearby"))
        let idle = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: page)
        XCTAssertTrue(idle.isEmpty, "A distant comic image should wait until the reader approaches it")

        _ = try await webView.callAsyncJavaScript("""
            setTimeout(() => {
                const next = new Image(250, 120);
                next.loading = 'lazy';
                next.src = source;
                next.style.cssText = 'position:absolute;top:330px';
                document.querySelector('.chapter-images').append(next);
            }, 150);
            """, arguments: ["source": source("lazy")], in: nil, contentWorld: .page)
        let start = ContinuousClock.now
        try await WebImageTranslationBridge.waitForChanges(in: webView, snapshot: page, timeoutMilliseconds: 5_000)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3), "The DOM change should wake the idle scanner")
        let discovered = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: page)
        XCTAssertEqual(discovered.first?.url.absoluteString, source("lazy"))

        _ = try await webView.evaluateJavaScript("window.scrollTo(0, 2200)")
        try await WebImageTranslationBridge.waitForChanges(in: webView, snapshot: page, timeoutMilliseconds: 5_000)
        let scrolled = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: page)
        XCTAssertEqual(scrolled.first?.url.absoluteString, source("distant"))
        try await WebPageTranslationBridge.restore(on: webView)
    }

    func testTallComicStreamsDialogueBeforeItsLastTileAndKeepsOverlapTogether() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Image translation requires iOS 18") }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 3400), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 3400))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 45, weight: .bold),
                .foregroundColor: UIColor.black
            ]
            for (text, y) in [("FIRST PANEL", 150), ("WAIT FOR ME", 1080), ("AT THE GATE", 1144), ("LATER PANEL", 2680)] {
                (text as NSString).draw(at: CGPoint(x: 130, y: y), withAttributes: attributes)
            }
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try XCTUnwrap(image.pngData()).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let (batches, continuation) = AsyncStream.makeStream(of: WebComicRecognitionBatch.self)
        let result = try await WebComicTextRecognition.recognize(file: file, imageID: "comic", language: "en") {
            continuation.yield($0)
        }
        continuation.finish()
        var delivered: [WebComicRecognitionBatch] = []
        for await batch in batches { delivered.append(batch) }

        XCTAssertEqual(delivered.map(\.completedTiles), [1, 2, 3])
        XCTAssertEqual(delivered.first?.regions.map(\.text), ["FIRST PANEL"])
        XCTAssertEqual(delivered.last?.regions.map(\.text), ["LATER PANEL"])
        XCTAssertEqual(result.map(\.text), ["FIRST PANEL", "WAIT FOR ME AT THE GATE", "LATER PANEL"])
        XCTAssertEqual(Set(result.map(\.id)).count, result.count)
    }

    func testImageTranslationKeepsCompletedOverlaysAndFindsLaterImages() async throws {
        let url = "data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20width='250'%20height='120'/%3E"
        let (window, webView) = try await makeCaptureWebView(html: """
        <!doctype html><body><img src="\(url)" width="250" height="120"><div id="later"></div></body>
        """, size: CGSize(width: 390, height: 500))
        defer { window.isHidden = true }
        let page = try await WebPageTranslationBridge.extract(from: webView, allowEmpty: true)
        let firstScan = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: page)
        let first = try XCTUnwrap(firstScan.first)
        XCTAssertEqual(firstScan.count, 1)

        func applyImage(_ image: WebImageTranslationBridge.Candidate, text: String) async throws {
            let region = WebComicTextRegion(id: image.id + "-text", imageID: image.id, text: "A dialogue bubble.",
                                            rect: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.3),
                                            lineHeight: 0.12, background: .light, fillColor: 0xFFFFFF)
            try await WebPageTranslationBridge.apply([(region.id, text)], snapshot: page.withImageRegions([region]), to: webView)
        }

        try await applyImage(first, text: "第一张")
        _ = try await webView.callAsyncJavaScript("""
            const host = document.querySelector('[data-soulo-image-translations]');
            window.firstTranslationLabel = host.shadowRoot.querySelector('span');
            const image = new Image(250, 120);
            image.loading = 'lazy';
            image.src = url;
            document.getElementById('later').append(image);
            await image.decode();
            """, arguments: ["url": url], in: nil, contentWorld: .page)

        let nextScan = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: page)
        let second = try XCTUnwrap(nextScan.first)
        XCTAssertEqual(nextScan.count, 1)
        XCTAssertNotEqual(second.id, first.id)
        try await applyImage(second, text: "第二张")
        let labels = try await webView.evaluateJavaScript("""
            (() => {
                const labels = [...document.querySelector('[data-soulo-image-translations]').shadowRoot.querySelectorAll('span')];
                return [labels[0] === window.firstTranslationLabel, ...labels.map(label => label.textContent)];
            })()
            """)
        let values = try XCTUnwrap(labels as? [Any])
        XCTAssertEqual(values.first as? Bool, true)
        XCTAssertEqual(values.dropFirst().compactMap { $0 as? String }, ["第一张", "第二张"])
        let remaining = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: page)
        XCTAssertTrue(remaining.isEmpty)

        try await WebPageTranslationBridge.restore(on: webView)
        do {
            try await applyImage(second, text: "过期译文")
            XCTFail("A completed translation must not overwrite a restored page.")
        } catch WebPageTranslationError.stalePage {}
    }

    @MainActor
    func testUserScriptMenuCommandsRegisterUpdateAndClearPerScript() async throws {
        let viewModel = WebViewModel()
        let scriptID = UUID()

        viewModel.registerUserScriptMenuCommand(
            id: "reader-toggle",
            scriptID: scriptID,
            scriptName: "Reader",
            title: "Enable Reader"
        )
        viewModel.registerUserScriptMenuCommand(
            id: "reader-toggle",
            scriptID: scriptID,
            scriptName: "Reader",
            title: "Disable Reader"
        )

        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(viewModel.userScriptMenuCommands.count, 1)
        XCTAssertEqual(viewModel.userScriptMenuCommands.first?.title, "Disable Reader")
        viewModel.unregisterUserScriptMenuCommand(id: "reader-toggle", scriptID: scriptID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(viewModel.userScriptMenuCommands.isEmpty)

        viewModel.registerUserScriptMenuCommand(
            id: "again",
            scriptID: scriptID,
            scriptName: "Reader",
            title: "Again"
        )
        viewModel.clearUserScriptMenuCommands()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(viewModel.userScriptMenuCommands.isEmpty)
    }
}
