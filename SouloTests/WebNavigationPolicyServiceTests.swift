import XCTest
import WebKit
@testable import Soulo

final class WebNavigationPolicyServiceTests: XCTestCase {
    func testAutomaticAppReturnOnlyMatchesAnExplicitSelfReturn() throws {
        let policy = WebNavigationPolicyService.shared
        let page = try XCTUnwrap(URL(string: "https://video.example/play?vid=one"))
        var link = try XCTUnwrap(URLComponents(string: "https://go.example/open"))
        let auto = URLQueryItem(name: "msite_auto", value: "1")
        let callback = URLQueryItem(name: "return_url", value: page.absoluteString)
        link.queryItems = [auto, callback]
        XCTAssertTrue(policy.isAutomaticAppRoundTrip(try XCTUnwrap(link.url), from: page))
        for target in ["https://other.example/play", "https://video.example/login", "http://video.example/play"] {
            link.queryItems = [auto, URLQueryItem(name: "return_url", value: target)]
            XCTAssertFalse(policy.isAutomaticAppRoundTrip(try XCTUnwrap(link.url), from: page))
        }
        for items in [[callback], [auto], [auto, auto, callback], [auto, callback, callback]] {
            link.queryItems = items
            XCTAssertFalse(policy.isAutomaticAppRoundTrip(try XCTUnwrap(link.url), from: page))
        }
        let full = page.appending(queryItems: [URLQueryItem(name: "cid", value: "series")])
        XCTAssertTrue(policy.completesVideoURL(full, from: page))
        for address in ["?vid=two&cid=series", "?vid=one", "?vid=one&cid=series#chapter", "?vid=one&panel=1"] {
            let changed = try XCTUnwrap(URL(string: address, relativeTo: page)?.absoluteURL)
            XCTAssertFalse(policy.completesVideoURL(changed, from: page))
        }
    }

    func testBilibiliEpisodeDownloadWrapperUsesTheExternalConfirmationAndKeepsItsWebFallback() throws {
        let app=try XCTUnwrap(URL(string:"bilibili://pgc/season/ep/733317?from_spmid=main.h5.0.0.0"))
        let web=try XCTUnwrap(URL(string:"https://m.bilibili.com/bangumi/play/ep733317"))
        var wrapper=URLComponents(string:"https://d.bilibili.com/download_app.html")!
        wrapper.queryItems=[.init(name:"schema",value:app.absoluteString),.init(name:"preUrl",value:web.absoluteString)]
        let url=try XCTUnwrap(wrapper.url),policy=WebNavigationPolicyService.shared
        XCTAssertEqual(policy.decision(for:url),.external(app))
        XCTAssertEqual(policy.browserFallbackURL(for:url),web)
        wrapper.queryItems?.append(.init(name:"schema",value:"anotherapp://injected"))
        XCTAssertEqual(policy.decision(for:try XCTUnwrap(wrapper.url)),.allow,"Ambiguous schemes must not be unwrapped")
        wrapper.queryItems=[.init(name:"schema",value:app.absoluteString),.init(name:"preUrl",value:"https://unrelated.example/video/733317")]
        XCTAssertNil(policy.browserFallbackURL(for:try XCTUnwrap(wrapper.url)))
        wrapper.host="unrelated.example"
        XCTAssertEqual(policy.decision(for:try XCTUnwrap(wrapper.url)),.allow)
    }
    func testBilibiliUniversalAppLinksHaveExactHostAndWebFallback() throws {
        let policy = WebNavigationPolicyService.shared
        for raw in ["https://www.bilibili.com/video/BV1test", "https://m.bilibili.com/video/BV1test", "https://b23.tv/example"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(policy.universalAppScheme(for: url), "bilibili")
            XCTAssertEqual(policy.decision(for: url), .allow, "A user-chosen web fallback must stay navigable")
        }
        for raw in ["https://bilibili.com.evil.test/video/BV1test", "https://hdslb.com/video/a", "https://www.bilibili.com/favicon.ico"] {
            XCTAssertNil(policy.universalAppScheme(for: try XCTUnwrap(URL(string: raw))))
        }
    }

    func testCrossSiteBilibiliHomepagePrefersBrowserWithoutChangingAppHandoffs() throws {
        let policy = WebNavigationPolicyService.shared
        let results = try XCTUnwrap(URL(string: "https://www.google.com/search?q=bilibili"))
        for address in ["https://www.bilibili.com", "https://m.bilibili.com/?from=search", "https://bilibili.com/"] {
            let homepage = try XCTUnwrap(URL(string: address))
            XCTAssertTrue(policy.prefersBrowserForBilibiliHomepage(homepage, from: results))
            XCTAssertFalse(policy.prefersBrowserForBilibiliHomepage(homepage, from: URL(string: "https://search.bilibili.com/all")))
        }
        for address in ["https://www.bilibili.com/video/BV1test", "https://www.bilibili.com.example.org/", "bilibili://home"] {
            let destination = try XCTUnwrap(URL(string: address))
            XCTAssertFalse(policy.prefersBrowserForBilibiliHomepage(destination, from: results))
        }
    }
    func testBaiduSDKAppHandoffResolvesToItsAppScheme() throws {
        let appURL = try XCTUnwrap(URL(string: "baiduboxapp://video/invokeVideoDetail?params=%7B%22name%22%3A%22a%2Bb%22%7D"))
        var wrapper = try XCTUnwrap(URLComponents(string: "https://boxer.baidu.com/scheme"))
        wrapper.queryItems = [URLQueryItem(name: "scheme", value: appURL.absoluteString),
                              URLQueryItem(name: "target", value: "https://apps.apple.com/app/id123")]
        XCTAssertEqual(WebNavigationPolicyService.shared.decision(for: try XCTUnwrap(wrapper.url)), .external(appURL))
        XCTAssertFalse(WebNavigationPolicyService.shared.canOfferExternalDestination(appURL, canOpen: { _ in false }))
        XCTAssertTrue(WebNavigationPolicyService.shared.canOfferExternalDestination(appURL, canOpen: { $0 == appURL }))
    }

    func testBaiduHandoffDoesNotMatchOtherHostsPathsOrEmbeddedWebLinks() throws {
        for address in [
            "https://boxer.baidu.com.evil.test/scheme?scheme=baiduboxapp%3A%2F%2Fvideo",
            "https://boxer.baidu.com/other?scheme=baiduboxapp%3A%2F%2Fvideo",
            "https://boxer.baidu.com/scheme?scheme=https%3A%2F%2Fevil.test",
            "https://boxer.baidu.com/scheme?scheme=javascript%3Aalert(1)",
            "https://boxer.baidu.com/scheme?scheme=baiduboxapp%3A%2F%2Fvideo&scheme=otherapp%3A%2F%2Fopen"
        ] {
            XCTAssertEqual(WebNavigationPolicyService.shared.decision(for: try XCTUnwrap(URL(string: address))), .allow)
        }
    }

    @MainActor
    func testExtensionInstallBannerUsesBundledSouloLogo() throws {
        let dataURL = WebExtensionInstallBrandAssets.logoDataURL
        let prefix = "data:image/png;base64,"

        XCTAssertTrue(dataURL.hasPrefix(prefix))
        let encoded = String(dataURL.dropFirst(prefix.count))
        XCTAssertGreaterThan(try XCTUnwrap(Data(base64Encoded: encoded)).count, 1_000)
    }

    func testOfficialExtensionUpdateRecognizesTheSouloSearchPlatformSource() {
        let official = "https://soulo.dkluge.com/downloads/soulo-search-platform.zip"
        XCTAssertEqual(WebExtensionStoreInstallService.officialUpdateSource(for: official), official)
        XCTAssertNil(WebExtensionStoreInstallService.officialUpdateSource(for: nil))
        XCTAssertNil(WebExtensionStoreInstallService.officialUpdateSource(for: "https://example.com/downloads/soulo-search-platform.zip"))
        XCTAssertNil(WebExtensionStoreInstallService.officialUpdateSource(for: "https://soulo.dkluge.com/downloads/another-extension.zip"))
    }

    func testStoreUpdatesUseOriginalStoreAndLinkBackToTheListing() throws {
        let chromeID = "ddkjiahejlhfcafbddmgiahcphecmpfh"
        let chrome = "https://chromewebstore.google.com/detail/ublock-origin-lite/" + chromeID
        let edge = "https://microsoftedge.microsoft.com/addons/detail/floccus-bookmarks-sync/gjkddcofhiifldbllobcamllmanombji"
        let firefox = "https://addons.mozilla.org/en-US/firefox/addon/floccus/?utm_source=test"
        for source in [chrome, edge, firefox] {
            XCTAssertEqual(WebExtensionStoreInstallService.storeUpdateSource(for: source), source)
        }
        XCTAssertEqual(WebExtensionStoreInstallService.updateDetailsURL(for: chromeID)?.absoluteString,
                       "https://chromewebstore.google.com/detail/" + chromeID)
        XCTAssertEqual(WebExtensionStoreInstallService.updateDetailsURL(for: chrome + "?hl=zh#test")?.absoluteString, chrome)
        XCTAssertEqual(WebExtensionStoreInstallService.updateDetailsURL(for: edge)?.absoluteString, edge)
        XCTAssertEqual(WebExtensionStoreInstallService.updateDetailsURL(for: firefox)?.absoluteString,
                       "https://addons.mozilla.org/firefox/addon/floccus/")
        XCTAssertNil(WebExtensionStoreInstallService.storeUpdateSource(for: "https://example.org/update.xpi"))
    }

    func testEdgeUpdateManifestRequiresMatchingExtensionAndSignedDownloadHash() throws {
        let hash = String(repeating: "ab", count: 32)
        func manifest(_ update: String) -> Data {
            Data("""
                <gupdate xmlns="http://www.google.com/update2/response">
                  <app appid="fixture" status="ok"><updatecheck \(update)/></app>
                </gupdate>
                """.utf8)
        }
        let package = manifest("""
            status="ok" version="2.1.0.0" codebase="http://msedgeextensions.f.tlu.dl.delivery.mp.microsoft.com/fixture.crx" hash_sha256="\(hash)"
            """)
        let update = try XCTUnwrap(EdgeExtensionUpdateManifest.read(package, identifier: "fixture"))
        XCTAssertEqual(update.sha256, hash)
        XCTAssertEqual(update.version, "2.1.0.0")
        XCTAssertThrowsError(try EdgeExtensionUpdateManifest.read(package, identifier: "another"))
        XCTAssertThrowsError(try EdgeExtensionUpdateManifest.read(manifest("status=\"ok\" version=\"2.1\" codebase=\"https://example.org/fixture.crx\""), identifier: "fixture"))
        XCTAssertNil(try EdgeExtensionUpdateManifest.read(manifest("status=\"noupdate\""), identifier: "fixture"))
    }

    func testChromeStoreLinkResolvesToNativeCRXDownload() throws {
        let package = try WebExtensionStoreLinkResolver.resolve(
            "https://chromewebstore.google.com/detail/example/cjpalhdlnbpafiamejdnhcphjbkeiagm"
        )

        XCTAssertEqual(package.store, .chrome)
        XCTAssertEqual(package.fileExtension, "crx")
        XCTAssertEqual(package.downloadURL.host, "clients2.google.com")
        XCTAssertTrue(package.downloadURL.absoluteString.contains("cjpalhdlnbpafiamejdnhcphjbkeiagm"))
        let original = try XCTUnwrap(URLComponents(url: package.downloadURL, resolvingAgainstBaseURL: false)?.queryItems)
        let retry = try XCTUnwrap(package.chromeCompatibilityRetryURL)
        let updated = try XCTUnwrap(URLComponents(url: retry, resolvingAgainstBaseURL: false)?.queryItems)
        let versions = WebExtensionStoreLinkResolver.chromeProductVersions
        let primary = try XCTUnwrap(original.first(where: { $0.name == "prodversion" })?.value)
        let fallback = try XCTUnwrap(updated.first(where: { $0.name == "prodversion" })?.value)
        XCTAssertEqual(primary, versions.first)
        XCTAssertEqual(fallback, versions.dropFirst().first)
        XCTAssertNotEqual(primary, fallback)
        XCTAssertEqual(updated.filter { $0.name != "prodversion" }, original.filter { $0.name != "prodversion" })
    }

    func testEdgeAndFirefoxStoreLinksResolveWithoutUsingStoreGetButton() throws {
        let edge = try WebExtensionStoreLinkResolver.resolve(
            "https://microsoftedge.microsoft.com/addons/detail/example/odfafepnkmbhccpbejgmiehpchacaeak"
        )
        let firefox = try WebExtensionStoreLinkResolver.resolve(
            "https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/"
        )

        XCTAssertEqual(edge.store, .edge)
        XCTAssertEqual(edge.downloadURL.host, "edge.microsoft.com")
        XCTAssertNil(edge.chromeCompatibilityRetryURL)
        XCTAssertEqual(firefox.store, .firefox)
        XCTAssertEqual(firefox.downloadURL.path, "/firefox/downloads/latest/ublock-origin/latest.xpi")
    }

    func testExtensionStoreResolverRejectsCategoryAndInsecureLinks() {
        XCTAssertThrowsError(try WebExtensionStoreLinkResolver.resolve(
            "https://chromewebstore.google.com/category/extensions"
        ))
        XCTAssertThrowsError(try WebExtensionStoreLinkResolver.resolve(
            "http://example.com/extension.zip"
        ))
    }

    func testExtensionRedirectPolicyOnlyAllowsMicrosoftEdgeDownloadCDNOverHTTP() {
        let microsoftCDN = URL(string: "http://msedgeextensions.f.tlu.dl.delivery.mp.microsoft.com/file.crx")!
        let unrelatedHTTP = URL(string: "http://example.com/file.crx")!
        let secureDownload = URL(string: "https://example.com/file.crx")!

        XCTAssertTrue(WebExtensionStoreRedirectPolicy.allows(microsoftCDN, store: .edge))
        XCTAssertFalse(WebExtensionStoreRedirectPolicy.allows(microsoftCDN, store: .chrome))
        XCTAssertFalse(WebExtensionStoreRedirectPolicy.allows(unrelatedHTTP, store: .edge))
        XCTAssertTrue(WebExtensionStoreRedirectPolicy.allows(secureDownload, store: .direct))
    }

    func testExtensionStorePageBridgeInjectsOneTapInstallBar() {
        let script = WebViewScripts.extensionInstallBridge(
            title: "Install with Soulo",
            message: "Install directly.",
            installButton: "Install",
            installingButton: "Installing…",
            logoDataURL: "data:image/png;base64,AA=="
        )

        XCTAssertTrue(script.contains("__soulo-extension-install-host"))
        XCTAssertTrue(script.contains("chromewebstore.google.com"))
        XCTAssertTrue(script.contains("microsoftedge.microsoft.com"))
        XCTAssertTrue(script.contains("addons.mozilla.org"))
        XCTAssertTrue(script.contains("handler.postMessage({ pageURL:"))
        XCTAssertTrue(script.contains("MutationObserver(scheduleSync)"))
        XCTAssertTrue(script.contains("data:image/png;base64,AA=="))
        XCTAssertTrue(script.contains("document.createElement('img')"))
        XCTAssertFalse(script.contains("icon.textContent = 'S'"))
        XCTAssertFalse(script.contains("clients2.google.com/service/update2/crx"))
    }

    func testAllowsNormalWebURL() {
        let url = URL(string: "https://example.com")!
        XCTAssertEqual(WebNavigationPolicyService.shared.decision(for: url), .allow)
    }

    func testAllowsWebKitExtensionPagesInsideTheBrowser() {
        let url = URL(string: "webkit-extension://fixture/captured.html")!
        XCTAssertEqual(WebNavigationPolicyService.shared.decision(for: url), .allow)
    }

    func testTreatsCustomSchemeAsExternal() {
        let url = URL(string: "weixin://scan")!
        XCTAssertEqual(WebNavigationPolicyService.shared.decision(for: url), .external(url))
    }

    func testExternalDestinationUsesAppNameInsteadOfInternalRouteHost() {
        let url = URL(string: "baiduboxapp://v1/easybrowse")!

        XCTAssertEqual(
            WebNavigationPolicyService.shared.externalDestinationName(for: url),
            "百度 App"
        )
    }

    func testTreatsKnownUniversalLinkAsExternal() {
        let url = URL(string: "https://apps.apple.com/app/id123")!
        XCTAssertEqual(WebNavigationPolicyService.shared.decision(for: url), .external(url))
    }

    func testRecognizesOnlyRealAppleAppStoreHostsForDirectOpening() {
        XCTAssertTrue(WebNavigationPolicyService.shared.isAppleAppStoreURL(
            URL(string: "https://apps.apple.com/cn/app/id1032287195")!
        ))
        XCTAssertTrue(WebNavigationPolicyService.shared.isAppleAppStoreURL(
            URL(string: "https://itunes.apple.com/app/id1032287195")!
        ))
        XCTAssertFalse(WebNavigationPolicyService.shared.isAppleAppStoreURL(
            URL(string: "https://apps.apple.com.example.com/app/id1032287195")!
        ))
    }

    func testRecognizesAppleAppStoreCustomScheme() {
        XCTAssertTrue(WebNavigationPolicyService.shared.isAppleAppStoreURL(
            URL(string: "itms-apps://itunes.apple.com/app/id1032287195")!
        ))
        XCTAssertFalse(WebNavigationPolicyService.shared.isAppleAppStoreURL(
            URL(string: "itms-apps://itunes.apple.com.example.com/app/id1032287195")!
        ))
    }

    func testSafariCompatibilityModeOnlyAcceptsHostedWebPages() {
        let service = WebNavigationPolicyService.shared

        XCTAssertTrue(service.canUseSafariCompatibilityMode(for: URL(string: "https://example.com/path")))
        XCTAssertTrue(service.canUseSafariCompatibilityMode(for: URL(string: "http://localhost:8080")))
        XCTAssertFalse(service.canUseSafariCompatibilityMode(for: URL(string: "itms-apps://apps.apple.com/app/id123")))
        XCTAssertFalse(service.canUseSafariCompatibilityMode(for: URL(string: "soulo://search?q=test")))
        XCTAssertFalse(service.canUseSafariCompatibilityMode(for: URL(string: "about:blank")))
        XCTAssertFalse(service.canUseSafariCompatibilityMode(for: nil))
    }

    func testAuthenticationPagesUseOrdinaryWebNavigation() {
        for address in ["https://accounts.example.com/oauth", "https://accounts.google.com/o/oauth2/auth",
                        "https://example.com/script-created-page", "about:blank"] {
            XCTAssertEqual(WebNavigationPolicyService.shared.decision(for: URL(string: address)!), .allow)
        }
    }

    func testExpectedWebKitPolicyInterruptionIsNotPresentedAsPageFailure() {
        let interruption = NSError(
            domain: "WebKitErrorDomain",
            code: 102,
            userInfo: [NSLocalizedDescriptionKey: "Frame load interrupted"]
        )

        XCTAssertTrue(WebNavigationErrorClassifier.isExpectedInterruption(interruption))
        XCTAssertTrue(WebNavigationErrorClassifier.isExpectedInterruption(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        ))
        XCTAssertFalse(WebNavigationErrorClassifier.isExpectedInterruption(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        ))
    }

    func testNativeMediaHandoffDoesNotHideActualTransportOrPluginFailures() {
        XCTAssertTrue(WebNavigationErrorClassifier.isExpectedInterruption(NSError(domain: "WebKitErrorDomain", code: 204)))
        XCTAssertTrue(WebNavigationErrorClassifier.isMediaHandoff(NSError(domain: "WebKitErrorDomain", code: 204)))
        for (domain, code) in [(NSURLErrorDomain, 204), (NSURLErrorDomain, NSURLErrorSecureConnectionFailed),
                               ("HTTP", 403), ("WebKitErrorDomain", 203), ("WebKitErrorDomain", 201)] {
            XCTAssertFalse(WebNavigationErrorClassifier.isExpectedInterruption(NSError(domain: domain, code: code)))
        }
    }

    func testPageRequestedDownloadUsesNativeDownload() {
        XCTAssertTrue(BrowserDownloadPolicy.shouldDownload(requestedByPage: true))
        XCTAssertTrue(BrowserDownloadPolicy.shouldDownloadNavigationAction(
            requestedByPage: true,
            nativeRequest: false
        ))
        XCTAssertFalse(BrowserDownloadPolicy.shouldDownloadNavigationAction(
            requestedByPage: true,
            nativeRequest: true
        ))
    }

    func testAttachmentResponseDownloadsEvenWhenMIMETypeCanBeDisplayed() {
        XCTAssertTrue(BrowserDownloadPolicy.shouldDownload(
            canShowMIMEType: true,
            mimeType: "image/png",
            contentDisposition: "attachment; filename=chart.png"
        ))
    }

    func testResponseWithUnsupportedMIMETypeDownloads() {
        XCTAssertTrue(BrowserDownloadPolicy.shouldDownload(
            canShowMIMEType: false,
            mimeType: "application/x-custom-binary"
        ))
        XCTAssertTrue(BrowserDownloadPolicy.shouldDownload(canShowMIMEType: true, mimeType: "application/x-bittorrent"))
    }

    func testNormalHTMLResponseRemainsNavigable() {
        XCTAssertFalse(BrowserDownloadPolicy.shouldDownload(
            canShowMIMEType: true,
            mimeType: "text/html",
            contentDisposition: "inline"
        ))
        XCTAssertFalse(BrowserDownloadPolicy.shouldDownload(
            canShowMIMEType: false,
            mimeType: "text/html; charset=utf-8"
        ))
        XCTAssertFalse(BrowserDownloadPolicy.shouldDownload(
            canShowMIMEType: false,
            mimeType: "text/html",
            responseURL: URL(string: "https://example.com/extension.xpi")
        ))
        XCTAssertTrue(BrowserDownloadPolicy.shouldDownload(
            canShowMIMEType: true,
            mimeType: "text/javascript",
            responseURL: URL(string: "https://example.com/helper.user.js")
        ))
    }

    func testUserScriptAndNativeWebExtensionInstallURLsAreRecognized() {
        XCTAssertTrue(BrowserExtensionInstallCandidate.recognizedDownloadURL(
            URL(string: "https://example.com/tools/helper.user.js")!
        ))
        XCTAssertEqual(BrowserExtensionInstallCandidate.recognizedDownloadURL(
            URL(string: "https://example.com/extension.xpi")!
        ), BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled)
        XCTAssertEqual(BrowserExtensionInstallCandidate.recognizedDownloadURL(
            URL(string: "https://clients2.google.com/service/update2/crx?response=redirect")!
        ), BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled)
        XCTAssertFalse(BrowserExtensionInstallCandidate.recognizedDownloadURL(
            URL(string: "https://example.com/app.js")!
        ))
    }
}
