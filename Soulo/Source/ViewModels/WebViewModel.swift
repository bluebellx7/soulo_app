import AVFoundation
import UIKit
import WebKit
import Combine
import ImageIO
import SwiftUI

struct UserScriptMenuCommand: Identifiable, Equatable {
    let id: String
    let scriptID: UUID
    let scriptName: String
    let title: String
}

struct FollowLinkTranslation: Equatable {
    let sourceIdentifier: String
    let targetIdentifier: String
    let startAfterPageRevision: Int
    let includeImages: Bool
}

struct WebImageTranslationRequest: Equatable {
    let id = UUID()
    let url: URL
    let target: Locale.Language
    let sourceHint: Locale.Language?
}

struct WebRegionTranslationRequest: Equatable, Identifiable {
    let id = UUID()
    let url: URL
    let target: Locale.Language
    let sourceHint: Locale.Language?
}

struct WebVideoPlaybackRequest: Identifiable {
    let id = UUID()
    let resource: WebMediaResource
    let time: Double
    var orientation: WebVideoFullscreenOrientation?
    var initialFullscreenLandscape: Bool?
    var preparedAsset: AVURLAsset?
    var playing = true
    var rate: Float?
    var showsEpisodes = false
    var fullscreen = true
}

struct WebDomainNavigationConfirmation: Identifiable {
    let id = UUID()
    let sourceURL: URL
    let destinationURL: URL
    var originalRequest: URLRequest? = nil
    /// Opening an address in a new tab must remain available for every prompt.
    /// Keep ordinary GET context, but do not replay a form or consume its stream.
    var requestForNewTab: URLRequest {
        if let originalRequest,
           (originalRequest.httpMethod ?? "GET").uppercased() == "GET",
           originalRequest.httpBody == nil, originalRequest.httpBodyStream == nil {
            return originalRequest
        }
        return URLRequest(url: destinationURL)
    }
}

struct BrowserIdentity: Codable, Equatable {
    enum Mode: String, Codable { case automatic, mobile, desktop, custom }

    let mode: Mode
    var userAgent: String? = nil
    static let automatic = Self(mode: .automatic)
}

@MainActor
final class WebViewModel: ObservableObject {

    // MARK: - Published State
    @Published var pageEdgePalette: WebPageEdgePalette?
    @Published private(set) var pageStartColor: WebPageEdgeColor?
    @Published var pageEndBackdropColor: UIColor?
    @Published var pageCoversSafeArea = false
    var pageEdgesHaveScrolled = false

    // The address bar can show a provisional request before WebKit commits a page.
    // Platform visibility follows the document underneath the toolbar.
    @Published private(set) var committedPageURL: URL?
    @Published var currentURL: URL?
    @Published private(set) var browserIdentity = BrowserIdentity.automatic
    @Published var pageTitle: String = ""
    var lastURLString: String = ""
    @Published var isLoading: Bool = false
    @Published private(set) var hasVisibleContent = false
    @Published private(set) var hasPresentedContent = false
    var currentDocumentHasUserInteraction = false
    @Published var estimatedProgress: Double = 0.0
    @Published var canGoBack: Bool = false
    /// A standalone extension application can return to its source browser tab
    /// without destroying either document or an ongoing merge/download.
    var returnToSourceTab: (() -> Bool)? {
        didSet { updateCanGoBack(webView?.canGoBack ?? false) }
    }
    @Published var canGoForward: Bool = false
    @Published var errorMessage: String?
    @Published private(set) var failedNavigationURL: URL?
    private(set) var requestedNavigationURL: URL?
    var errorPageURL: URL? { failedNavigationURL ?? requestedNavigationURL ?? currentURL }
    @Published var isScrollingUp: Bool = false
    @Published var topBarsCollapsed = false
    @Published var hasBottomVideoControls = false
    @Published var requiresPlayerViewportInset = false
    @Published private(set) var videoHoldSpeed: Double?
    private var videoHoldSpeedToken: String?
    private var videoHoldSpeedDismissal: Task<Void, Never>?
    @Published var configuredVideo: WebMediaResource?
    @Published var configuredVideoUsesInlineControl = false
    @Published var searchPlatformDraft: SearchPlatformDraft?
    @Published var episodeList: WebEpisodeList? {
        didSet { mediaSession.historyEpisodes = episodeList }
    }
    @Published var showEpisodes = false
    @Published var episodeDockVisible = false
    @Published private(set) var domainNavigationConfirmation: WebDomainNavigationConfirmation?
    private var domainNavigationDecision: ((Bool) -> Void)?

    @Published var snapshot: UIImage? {
        didSet { snapshotPosition = nil }
    }
    @Published var showSnapshotWhileRestoring: Bool = false
    @Published private(set) var historyPreview: WebHistoryPreview?
    @Published private(set) var pageZoom: CGFloat = 1
    @Published private(set) var pageLanguageIdentifier: String?
    @Published private(set) var isPageTranslationApplied = false
    private var pageTranslationWorkID: UUID?
    @Published private(set) var pageTranslationProgress: Double?
    var isTranslatingPage: Bool { pageTranslationProgress != nil }
    @Published private(set) var pageRevision = 0
    @Published private(set) var imageTranslationRequest: WebImageTranslationRequest?
    @Published private(set) var regionTranslationRequest: WebRegionTranslationRequest?
    @Published private(set) var imageTranslationError: String?
    @Published private(set) var followLinkTranslation: FollowLinkTranslation?
    @Published private(set) var googleFollowLinkTarget: String?
    @Published private(set) var runtimeRevision = UUID()
    private enum ExtensionRuntimeRefresh {
        case automatic
        case deferred
    }
    private var pendingExtensionRuntimeRefresh: ExtensionRuntimeRefresh?
    private var extensionManagementRefreshTask: Task<Void, Never>?
    @Published private(set) var userScriptMenuCommands: [UserScriptMenuCommand] = []
    private var registeredScriptCommands: [UserScriptMenuCommand] = []
    private var scriptMenuRefresh: Task<Void, Never>?
    var isPresentingJavaScriptDialog = false
    @Published var manualAdSelection: ManualAdSelection?
    @Published var manualAdBusy = false
    @Published var manualAdError = false
    @Published var manualAdSavedRuleID: UUID?
    @Published var videoOrientationError: String?
    @Published var imagePreview: WebImagePreviewRequest?
    @Published var showContextImages = false
    @Published var showMediaDownloads = false
    @Published var webVideoPlayback: WebVideoPlaybackRequest?
    @Published var showVideoSettings = false
    @Published var swipeActionRequest: BrowserSwipeRequest?
    let mediaSession = WebMediaSession()
    var isWebViewRuntimeInstalled: Bool = false
    var hasInstalledWebViewScripts = false
    var isScriptOpenedWindow = false
    // The content controller retains this bootstrap coordinator until the
    // first SwiftUI mount adopts it, including any pending navigation choice.
    weak var pendingScriptWindowCoordinator: WebViewRepresentable.Coordinator?
    var lastAdHidingSignature = ""
    var installedPrivacyProtectionSource = ""
    var adHidingNeedsBootstrap = false
    var nativeCosmeticDocumentReady = false
    var lastManualAdSignature = ""
    var installedManualAdScriptSignature = ""
    private var hasAppliedCustomPageZoom = false
    private var pageZoomRequestID = UUID()
    private let zoomStore: WebsiteZoomStore
    private var zoomPreferenceObserver: AnyCancellable?
    private var pageZoomHost: String?
    private var privatePageZooms: [String: CGFloat] = [:]
    let userScriptBridgeToken = UUID().uuidString
    let userScriptTabID = UUID().uuidString
    var installedUserScriptStorageRevisions: [UUID: Int] = [:]
    var isStreamingDownloadHandlerInstalled: Bool = false
    @Published private(set) var defaultDesktopMode = false
    private(set) var defaultDesktopViewport = false
    var isDesktopModeEnabled: Bool {
        switch browserIdentity.mode {
        case .desktop: true
        case .mobile: false
        case .automatic, .custom: defaultDesktopMode
        }
    }
    var effectiveUserAgent: String {
        browserIdentity.userAgent ?? (isDesktopModeEnabled ? AppConstants.desktopWebViewUserAgent : AppConstants.mobileWebViewUserAgent)
    }
    private var requestsDesktopViewport: Bool {
        switch browserIdentity.mode {
        case .desktop: true
        case .mobile: false
        case .automatic, .custom: defaultDesktopViewport
        }
    }
    private(set) var mediaFrameInfos: [WKFrameInfo] = []
    private var snapshotPersistenceID: String?
    var isBrowserTab: Bool { snapshotPersistenceID != nil }
    private(set) var isPrivateBrowserTab: Bool?
    private(set) var privateWebsiteDataStore: WKWebsiteDataStore?
    private var snapshotGeneration = UUID()
    @Published private(set) var snapshotRevision = 0
    private var isLoadingSnapshot = false
    private var snapshotReadRequest: TabSnapshotReadRequest?
    private var isCapturingSnapshot = false
    private var snapshotNeedsRefresh = false
    private var snapshotWaitsForScreenUpdates = false
    private var overviewSnapshotViewport: CGSize?
    private var snapshotPosition: (document: UUID, scroll: SnapshotScrollPosition)?
    private var scheduledSnapshotTask: Task<Void, Never>?
    private var snapshotCompletions: [() -> Void] = []
    private(set) var snapshotDocumentGeneration = UUID()
    private var allowsSnapshotPersistence: Bool { isPrivateBrowserTab == false }
    private var memorySnapshotData: Data?
    private var pageLanguageDetectionID = UUID()

    let opensTargetedLinksInCurrentPage: Bool

    init(zoomStore: WebsiteZoomStore? = nil, opensTargetedLinksInCurrentPage: Bool = false) {
        self.opensTargetedLinksInCurrentPage = opensTargetedLinksInCurrentPage
        let zoomStore = zoomStore ?? .shared
        self.zoomStore = zoomStore
        zoomPreferenceObserver = zoomStore.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.restorePageZoom(for: self?.currentURL, force: true) }
        }
    }

    // Download state
    @Published var isDownloading: Bool = false
    @Published var downloadFileName: String = ""
    @Published var activeDownloadCount: Int = 0
    private var nativeDownloadCount = 0
    private var nativeDownloadName = ""
    private var mediaDownloads: [URL: String] = [:]

    deinit {
        extensionManagementRefreshTask?.cancel()
        let tabID = userScriptTabID
        Task { @MainActor in UserScriptTabStore.shared.remove(tabID: tabID) }
        webView = nil
    }

    // MARK: - WebView Reference

    private var pendingRequest: URLRequest?
    private var retainedInteractionState: Data?
    private var retainedInteractionURL: URL?
    private let historyTransition = WebHistoryTransition()

    var webView: WKWebView? {
        didSet {
            guard oldValue !== webView else { return }
            (oldValue as? AccessibleWebView)?.onPageDownloadsFinished = nil
            if let source = webView as? AccessibleWebView {
                source.onPageDownloadsFinished = { [weak self, weak source] in
                    guard let self, let source, self.webView === source, source.window != nil else { return }
                    self.refreshExtensionRuntimeIfNeeded()
                }
            }
            if oldValue != nil {
                installedUserScriptStorageRevisions.removeAll()
                clearUserScriptMenuCommands()
            }
            historyTransition.reset()
            finishHistoryPreview()
            // SwiftUI, WebKit presentations or downloads can retain a retired
            // runtime after the model drops it. stopLoading() does not stop
            // media, and a one-off pause lets page scripts start it again.
            // Some older WebKit builds invoke these optional blocks without
            // checking for nil. Supply callbacks on every supported OS rather
            // than assuming the behavior changed at a major-version boundary.
            oldValue?.isUserInteractionEnabled = false
            oldValue?.setAllMediaPlaybackSuspended(true, completionHandler: {})
            oldValue?.closeAllMediaPresentations(completionHandler: {})
            if webView == nil {
                isStreamingDownloadHandlerInstalled = false
            }
            guard let webView else { mediaSession.detach(); return }
            if isPrivateBrowserTab == true, !webView.configuration.websiteDataStore.isPersistent {
                privateWebsiteDataStore = webView.configuration.websiteDataStore
            }
            let cancelledBeforeAttachment = mediaSession.navigationWasCancelled
            mediaSession.webView = webView
            restorePageZoom(for: currentURL, force: true)
            applyWebPreferences(to: webView)
            if let state = retainedInteractionState, !cancelledBeforeAttachment {
                retainedInteractionState = nil
                retainedInteractionURL = nil
                webView.interactionState = state
                // Invalid or obsolete WebKit data is ignored by the public
                // API. Fall back to the saved URL when it restored no entry.
                if let item = webView.backForwardList.currentItem, item.url == currentURL {
                    pendingRequest = nil
                    // The restored view may be attaching during a SwiftUI update.
                    Task { @MainActor [weak self, weak webView] in
                        guard let self, let webView, self.webView === webView else { return }
                        self.updateCanGoBack(webView.canGoBack)
                        self.updateCanGoForward(webView.canGoForward)
                    }
                    return
                }
            }
            if let request = pendingRequest {
                pendingRequest = nil
                webView.load(request)
            } else if let url = currentURL, !cancelledBeforeAttachment {
                isLoading = true
                estimatedProgress = 0.0
                let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
                webView.load(request)
            }
        }
    }

    // MARK: - Navigation

    func loadURL(
        _ url: URL,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
        keepSnapshotUntilLoaded: Bool = false,
        mediaHandoff: WebMediaPlaybackHandoff? = nil
    ) {
        loadRequest(URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: 30),
                    keepSnapshotUntilLoaded: keepSnapshotUntilLoaded, mediaHandoff: mediaHandoff)
    }

    func presentWebVideo(_ request: WebVideoPlaybackRequest) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { webVideoPlayback = request }
    }

    func loadVideoDetail(_ url: URL, mediaHandoff: WebMediaPlaybackHandoff?) {
        loadURL(url, mediaHandoff: mediaHandoff)
    }

    func loadRequest(_ request: URLRequest, keepSnapshotUntilLoaded: Bool = false, mediaHandoff: WebMediaPlaybackHandoff? = nil) {
        guard let url = request.url else { return }
        retainedInteractionState = nil
        retainedInteractionURL = nil
        recordNavigationRequest(url)
        mediaSession.beginNavigation(to: url, startsNewRequest: true)
        cancelScheduledSnapshot()
        historyTransition.cancel()
        finishHistoryPreview()
        resolveDomainNavigationConfirmation(allowed: false)
        BrowserStartupTrace.mark("load_requested", detail: webView == nil ? "pending" : "attached")
        errorMessage = nil
        if !keepSnapshotUntilLoaded { mediaSession.reset() }
        if let mediaHandoff, mediaHandoff.matches(url) { mediaSession.preparePlaybackHandoff(mediaHandoff) }
        currentURL = url
        lastURLString = url.absoluteString
        isLoading = true
        hasVisibleContent = false
        estimatedProgress = 0.0
        showSnapshotWhileRestoring = keepSnapshotUntilLoaded && snapshot != nil

        guard let webView = webView else {
            pendingRequest = request
            return
        }

        webView.load(request)
    }

    @discardableResult
    func requestDomainNavigationConfirmation(from source: URL, to destination: URL,
                                             originalRequest: URLRequest? = nil,
                                             decision: @escaping (Bool) -> Void) -> UUID? {
        guard domainNavigationConfirmation == nil else { return nil }
        let request = WebDomainNavigationConfirmation(sourceURL: source, destinationURL: destination, originalRequest: originalRequest)
        domainNavigationDecision = decision
        // Keep the source in browser chrome while WebKit holds a provisional destination.
        currentURL = source
        domainNavigationConfirmation = request
        return request.id
    }

    func resolveDomainNavigationConfirmation(id: UUID? = nil, allowed: Bool) {
        guard let request = domainNavigationConfirmation, id == nil || id == request.id else { return }
        let decision = domainNavigationDecision
        domainNavigationDecision = nil
        domainNavigationConfirmation = nil
        decision?(allowed)
    }

    func setDesktopModeEnabled(_ enabled: Bool, expandsViewport: Bool = true) {
        if defaultDesktopMode != enabled { defaultDesktopMode = enabled }
        defaultDesktopViewport = enabled && expandsViewport
        if let webView {
            applyWebPreferences(to: webView)
        }
    }

    @discardableResult
    func setBrowserIdentity(_ identity: BrowserIdentity) -> Bool {
        let userAgent: String?
        if identity.mode == .custom {
            guard let value = identity.userAgent, Self.isValidUserAgent(value) else { return false }
            userAgent = value.trimmingCharacters(in: .whitespaces)
        } else {
            userAgent = nil
        }
        let selection = BrowserIdentity(mode: identity.mode, userAgent: userAgent)
        if browserIdentity != selection { browserIdentity = selection }
        if let webView { applyWebPreferences(to: webView) }
        return true
    }

    static func isValidUserAgent(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespaces).isEmpty && value.utf8.count <= 1024
            && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    func applyWebPreferences(to webView: WKWebView) {
        let userAgent = effectiveUserAgent
        if webView.customUserAgent != userAgent {
            webView.customUserAgent = userAgent
        }
        let contentMode: WKWebpagePreferences.ContentMode = isDesktopModeEnabled ? .desktop : .mobile
        if webView.configuration.defaultWebpagePreferences.preferredContentMode != contentMode {
            webView.configuration.defaultWebpagePreferences.preferredContentMode = contentMode
        }
        applyDesktopViewport(to: webView)
        applyPageZoom(to: webView)
    }

    func applyDesktopViewport(to webView: WKWebView) {
        guard let url = webView.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let viewportWidth = requestsDesktopViewport && webView.bounds.width < 1024 ? 1024 : 0
        webView.evaluateCompatibleJavaScript("globalThis.__souloDesktopViewport?.setWidth(\(viewportWidth));",
            in: nil, in: .defaultClient, completionHandler: nil)
    }

    func decreasePageZoom() {
        setPageZoom(pageZoom - WebsiteZoomStore.step)
    }

    func increasePageZoom() {
        setPageZoom(pageZoom + WebsiteZoomStore.step)
    }

    func resetPageZoom() {
        setPageZoom(1)
    }

    func setPageZoom(_ value: CGFloat) {
        guard let result = WebsiteZoomStore.normalized(Double(value)) else { return }
        let normalized = CGFloat(result)
        if let host = WebsiteZoomStore.host(for: currentURL) {
            pageZoomHost = host
            if usesPrivatePageZoom { privatePageZooms[host] = normalized }
            else { zoomStore.set(result, for: currentURL) }
        }
        pageZoom = normalized
        if let webView {
            applyPageZoom(to: webView)
        }
        HapticsManager.light()
    }

    private var usesPrivatePageZoom: Bool {
        webView.map { !$0.configuration.websiteDataStore.isPersistent }
            ?? isPrivateBrowserTab ?? UserDefaults.standard.bool(forKey: "is_incognito")
    }

    private func restorePageZoom(for url: URL?, force: Bool = false) {
        let host = WebsiteZoomStore.host(for: url)
        guard force || host != pageZoomHost else { return }
        pageZoomHost = host
        let value = (usesPrivatePageZoom ? host.flatMap { privatePageZooms[$0] } : nil) ?? CGFloat(zoomStore.zoom(for: url))
        guard pageZoom != value else { return }
        pageZoom = value
        if let webView, WebsiteZoomStore.host(for: webView.url) == host { applyPageZoom(to: webView) }
    }

    /// Preserve the web view's physical viewport width while scaling its
    /// contents. Native pageZoom alone can let the document root grow past the
    /// right edge on mobile pages, so compensate the root width inversely.
    func applyPageZoom(to webView: WKWebView) {
        let requestID = UUID(); pageZoomRequestID = requestID
        let zoom = pageZoom
        if pageZoom != 1 { hasAppliedCustomPageZoom = true }
        // Keep the compatibility reset after a user has zoomed, including
        // restored history documents. Ordinary 100% pages need no DOM writes.
        guard hasAppliedCustomPageZoom else {
            if webView.pageZoom != 1 { webView.pageZoom = 1 }
            return
        }
        webView.evaluateCompatibleJavaScript(
            WebViewScripts.compensatePageZoomWidth(scale: zoom, nativeZoom: webView.pageZoom),
            completionHandler: { [weak self, weak webView] result, _ in
                guard let self, let webView, self.webView === webView,
                      self.pageZoomRequestID == requestID else { return }
                let nativeZoom: CGFloat = result as? Bool == true ? 1 : zoom
                if webView.pageZoom != nativeZoom { webView.pageZoom = nativeZoom }
                webView.evaluateCompatibleJavaScript("window.__souloVideoOrientation?.setContentZoom(\(Double(zoom)));",
                    in: nil, in: WebVideoOrientationRuntime.world, completionHandler: nil)
            })
    }

    func loadCachedURL(_ url: URL, interactionState: Data? = nil) {
        let state = interactionState ?? (retainedInteractionURL == url ? retainedInteractionState : nil)
        loadURL(url, cachePolicy: .returnCacheDataElseLoad, keepSnapshotUntilLoaded: true)
        retainedInteractionState = state
        retainedInteractionURL = state == nil ? nil : url
        if committedPageURL != url { committedPageURL = url }
    }

    /// WebKit's public state is an opaque Data object, including the current
    /// back/forward position. Reading it never creates a suspended web view.
    func browserInteractionState(forPersistence: Bool = false) -> Data? {
        if forPersistence && ((isPrivateBrowserTab ?? UserDefaults.standard.bool(forKey: "is_incognito"))
            || UserDefaults.standard.bool(forKey: BrowsingHistoryExitPolicy.preferenceKey)) { return nil }
        guard currentURL?.scheme?.lowercased() != "webkit-extension" else { return nil }
        guard let webView else { return retainedInteractionURL == currentURL ? retainedInteractionState : nil }
        guard webView.backForwardList.currentItem?.url == currentURL else { return nil }
        let entries = webView.backForwardList.backList + webView.backForwardList.forwardList
        guard !entries.contains(where: { $0.url.scheme?.lowercased() == "webkit-extension" }) else { return nil }
        return webView.interactionState as? Data
    }

    var backHistoryItems: [WKBackForwardListItem] {
        guard let webView else { return [] }
        return historyTransition.backItems(in: webView)
    }

    func goBack() {
        guard canGoBack else { return }
        if webView?.canGoBack != true, let action = returnToSourceTab {
            if !action() { returnToSourceTab = nil }
            return
        }
        resolveDomainNavigationConfirmation(allowed: false)
        guard let webView else { return }
        prepareBackwardNavigation(in: webView)
        historyTransition.goBack(in: webView)
    }

    func goBack(to item: WKBackForwardListItem) {
        guard let webView, webView.backForwardList.backList.contains(where: { $0 === item }) else { return }
        resolveDomainNavigationConfirmation(allowed: false)
        prepareBackwardNavigation(in: webView)
        historyTransition.cancel()
        webView.go(to: item)
    }

    private func prepareBackwardNavigation(in webView: WKWebView) {
        errorMessage = nil
        updateCurrentURL(webView.url)
        finishHistoryPreview()
        mediaSession.allowUserNavigation()
        mediaSession.finishNavigation()
    }

    func willNavigateHistory(in webView: WKWebView, isMainFrame: Bool, frameURL: URL?) {
        if isMainFrame, let preview = historyPreview, let frameURL, preview.url != frameURL {
            historyPreview = historyTransition.preview(to: frameURL, in: webView)
        }
        historyTransition.willNavigateHistory(in: webView, isMainFrame: isMainFrame, frameURL: frameURL)
    }

    func finishHistoryPreview() {
        if historyPreview != nil { historyPreview = nil }
    }

    func historyDocumentDidCommit(to url: URL?) {
        guard let url, let preview = historyPreview, preview.url != url else { return }
        historyPreview = WebHistoryPreview(url: url, image: nil)
    }

    func historyFrameDidShow(in webView: WKWebView, url: URL?, isHistoryTraversal: Bool) {
        historyTransition.frameDidShow(in: webView, url: url, isHistoryTraversal: isHistoryTraversal)
    }

    func cancelBackwardTraversal() {
        historyTransition.cancelBackwardTraversal()
    }

    func recordDocumentInteraction(in webView: WKWebView) {
        currentDocumentHasUserInteraction = true
        historyTransition.recordInteraction(in: webView)
    }

    func recordAutomaticRedirect(in webView: WKWebView) {
        historyTransition.recordAutomaticRedirect(in: webView)
    }

    func historyTargetSkippingAutomaticRedirects(to url: URL, from source: URL?, in webView: WKWebView) -> WKBackForwardListItem? {
        historyTransition.targetSkippingAutomaticRedirects(to: url, from: source, in: webView)
    }

    func goForward() {
        guard canGoForward else { return }
        resolveDomainNavigationConfirmation(allowed: false)
        guard let webView else { return }
        errorMessage = nil
        updateCurrentURL(webView.url)
        finishHistoryPreview()
        mediaSession.finishNavigation()
        mediaSession.allowUserNavigation()
        historyTransition.goForward(in: webView)
    }

    func reload() {
        if errorMessage != nil { retryCurrentPage(); return }
        historyTransition.cancel()
        finishHistoryPreview()
        resolveDomainNavigationConfirmation(allowed: false)
        if isLoading {
            pendingRequest = nil
            webView?.stopLoading()
            mediaSession.cancelNavigation()
            webView?.scrollView.refreshControl?.endRefreshing()
            // Explicit cancellation must dismiss the restoration snapshot even
            // when WebKit has no loading-state transition left to deliver.
            updateLoading(false)
        } else {
            mediaSession.allowUserNavigation()
            if refreshWithPendingExtensionChanges() { return }
            // Stopping the first provisional response leaves WebKit without
            // a document to reload. Retry the address still shown by the tab.
            if webView?.url == nil {
                retryCurrentPage()
            } else {
                webView?.reload()
            }
        }
    }

    func retryCurrentPage() {
        if refreshWithPendingExtensionChanges() { return }
        guard let destination = errorMessage != nil ? errorPageURL : currentURL else { return }
        loadURL(destination, cachePolicy: .reloadRevalidatingCacheData)
    }

    /// Releases the expensive WebKit runtime while preserving the tab URL and snapshot.
    /// The view is recreated lazily the next time the tab becomes active.
    func releaseWebViewRuntime() {
        cancelImageTranslation()
        if let pageTranslationWorkID { endPageTranslationWork(pageTranslationWorkID) }
        extensionManagementRefreshTask?.cancel()
        extensionManagementRefreshTask = nil
        pendingExtensionRuntimeRefresh = nil
        retainedInteractionState = browserInteractionState()
        retainedInteractionURL = retainedInteractionState == nil ? nil : currentURL
        pendingScriptWindowCoordinator = nil
        hasPresentedContent = false
        clearVideoHoldSpeed()
        cancelScheduledSnapshot()
        historyTransition.cancel()
        resolveDomainNavigationConfirmation(allowed: false)
        hasBottomVideoControls = false
        requiresPlayerViewportInset = false
        cancelMarkingAdvertisement()
        webView?.stopLoading()
        WebViewRepresentable.forgetContentRules(on: webView)
        webView = nil
        if pageEndBackdropColor != nil { pageEndBackdropColor = nil }
        mediaFrameInfos.removeAll()
        pendingRequest = nil
        isWebViewRuntimeInstalled = false
        hasInstalledWebViewScripts = false
        hasAppliedCustomPageZoom = false
        lastAdHidingSignature = ""
        installedPrivacyProtectionSource = ""
        adHidingNeedsBootstrap = false
        nativeCosmeticDocumentReady = false
        lastManualAdSignature = ""
        installedManualAdScriptSignature = ""
        hasVisibleContent = false
        isLoading = false
        estimatedProgress = currentURL == nil ? 0 : 1
        showSnapshotWhileRestoring = false
    }

    /// Recreates WebKit so document-start UserScripts and their permissions are
    /// rebuilt before the next navigation, while preserving the current page.
    func rebuildWebViewRuntime() {
        extensionManagementRefreshTask?.cancel()
        extensionManagementRefreshTask = nil
        pendingExtensionRuntimeRefresh = nil
        retainedInteractionState = browserInteractionState()
        retainedInteractionURL = retainedInteractionState == nil ? nil : currentURL
        hasPresentedContent = false
        cancelScheduledSnapshot()
        historyTransition.cancel()
        resolveDomainNavigationConfirmation(allowed: false)
        cancelMarkingAdvertisement()
        webView?.stopLoading()
        WebViewRepresentable.forgetContentRules(on: webView)
        webView = nil
        if pageEndBackdropColor != nil { pageEndBackdropColor = nil }
        mediaFrameInfos.removeAll()
        pendingRequest = nil
        isWebViewRuntimeInstalled = false
        hasInstalledWebViewScripts = false
        hasAppliedCustomPageZoom = false
        lastAdHidingSignature = ""
        installedPrivacyProtectionSource = ""
        adHidingNeedsBootstrap = false
        nativeCosmeticDocumentReady = false
        lastManualAdSignature = ""
        installedManualAdScriptSignature = ""
        hasVisibleContent = false
        runtimeRevision = UUID()
        if currentURL != nil {
            isLoading = true
            estimatedProgress = 0
            showSnapshotWhileRestoring = snapshot != nil
        }
    }

    func invalidateExtensionRuntime(deferred: Bool = false) {
        guard webView != nil, currentURL != nil, pendingExtensionRuntimeRefresh != .deferred else { return }
        pendingExtensionRuntimeRefresh = deferred ? .deferred : .automatic
    }

    func finishMainFrameDownload(responseURL: URL?, originalURL: URL?, previousPageURL: URL?) {
        guard let requested = requestedNavigationURL,
              requested == responseURL || requested == originalURL else { return }
        let previous = [previousPageURL, committedPageURL].compactMap { $0 }.first {
            $0 != responseURL && $0 != originalURL
        }
        pendingRequest = nil
        requestedNavigationURL = previous
        committedPageURL = previous
        currentURL = previous
        lastURLString = previous?.absoluteString ?? ""
        if let previous {
            restorePageZoom(for: previous)
            markDocumentCommitted()
        }
        updateLoading(false)
    }

    @discardableResult
    func refreshExtensionRuntimeIfNeeded(includeDeferred: Bool = false) -> Bool {
        guard let pendingExtensionRuntimeRefresh,
              includeDeferred || pendingExtensionRuntimeRefresh == .automatic,
              !hasActivePageDownload else { return false }
        rebuildWebViewRuntime()
        return true
    }

    func refreshWithPendingExtensionChanges() -> Bool {
        if pendingExtensionRuntimeRefresh == .deferred, webView?.window != nil,
           !BrowserExtensionService.shared.loadingWebExtensions.isEmpty {
            applyExtensionChangesAfterManagement()
            return true
        }
        return refreshExtensionRuntimeIfNeeded(includeDeferred: true)
    }

    func applyExtensionChangesAfterManagement(isCurrent: @escaping @MainActor () -> Bool = { true }) {
        guard pendingExtensionRuntimeRefresh == .deferred, let webView, webView.window != nil else { return }
        extensionManagementRefreshTask?.cancel()
        let pageURL = currentURL
        extensionManagementRefreshTask = Task { @MainActor [weak self, weak webView] in
            let service = BrowserExtensionService.shared
            let ready = service.$loadingWebExtensions.combineLatest(service.$loadingUserScripts)
                .first { $0.0.isEmpty && $0.1.isEmpty }
            for await _ in ready.values {
                guard !Task.isCancelled, let self, let webView, self.webView === webView,
                      webView.window != nil, self.currentURL == pageURL, isCurrent() else { return }
                if self.hasActivePageDownload {
                    self.pendingExtensionRuntimeRefresh = .automatic
                } else {
                    self.refreshExtensionRuntimeIfNeeded(includeDeferred: true)
                }
            }
        }
    }

    var hasActivePageDownload: Bool {
        (webView as? AccessibleWebView)?.activePageDownloadIDs.isEmpty == false
    }

    func registerUserScriptMenuCommand(
        id: String,
        scriptID: UUID,
        scriptName: String,
        title: String
    ) {
        let command = UserScriptMenuCommand(
            id: id,
            scriptID: scriptID,
            scriptName: scriptName,
            title: title
        )
        if let index = registeredScriptCommands.firstIndex(where: {
            $0.id == id && $0.scriptID == scriptID
        }) {
            registeredScriptCommands[index] = command
        } else {
            registeredScriptCommands.append(command)
        }
        scheduleScriptMenuRefresh()
    }

    func unregisterUserScriptMenuCommand(id: String, scriptID: UUID) {
        registeredScriptCommands.removeAll { $0.id == id && $0.scriptID == scriptID }
        scheduleScriptMenuRefresh()
    }

    func clearUserScriptMenuCommands() {
        scriptMenuRefresh?.cancel()
        scriptMenuRefresh = nil
        registeredScriptCommands.removeAll()
        userScriptMenuCommands.removeAll()
    }

    private func scheduleScriptMenuRefresh() {
        guard scriptMenuRefresh == nil else { return }
        scriptMenuRefresh = Task { @MainActor [weak self] in
            // Scripts such as NiceFont replace a whole command list after each selection.
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            guard let self else { return }
            self.scriptMenuRefresh = nil
            if self.userScriptMenuCommands != self.registeredScriptCommands {
                self.userScriptMenuCommands = self.registeredScriptCommands
            }
        }
    }

    func executeUserScriptMenuCommand(_ command: UserScriptMenuCommand) {
        guard let webView else { return }
        let exact = registeredScriptCommands.first { $0.id == command.id && $0.scriptID == command.scriptID }
        let refreshed = registeredScriptCommands.filter { $0.scriptID == command.scriptID && $0.title == command.title }
        guard let active = exact ?? (refreshed.count == 1 ? refreshed.first : nil) else { return }
        webView.evaluateJavaScript(
            "window.__souloDispatchUserScriptMenuCommand?.('\(active.id.escapedForJS)')",
            completionHandler: nil
        )
    }

    func loadSearchURL(keyword: String, platform: SearchPlatform) {
        guard let url = platform.searchURL(for: keyword) else {
            errorMessage = "Could not construct search URL for \(platform.name)."
            return
        }
        loadURL(url)
    }

    // MARK: - State Sync (called from Coordinator / KVO)

    func updateProgress(_ progress: Double) {
        if estimatedProgress != progress { estimatedProgress = progress }
        if progress >= 0.999, isLoading {
            updateLoading(false)
        }
    }

    func updateLoading(_ loading: Bool) {
        if isLoading != loading { isLoading = loading }
        if !loading {
            if estimatedProgress != 1 { estimatedProgress = 1 }
            if showSnapshotWhileRestoring { showSnapshotWhileRestoring = false }
        }
    }

    func updateCanGoBack(_ value: Bool) {
        let available = value || returnToSourceTab != nil
        if canGoBack != available { canGoBack = available }
    }
    func updateCanGoForward(_ value: Bool) { if canGoForward != value { canGoForward = value } }

    func updateDownloadState(activeCount: Int, fileName: String? = nil) {
        nativeDownloadCount = max(0, activeCount)
        if let fileName { nativeDownloadName = fileName }
        if nativeDownloadCount == 0 { nativeDownloadName = "" }
        refreshDownloadState()
    }

    @discardableResult
    func beginMediaDownload(url: URL, name: String) -> Bool {
        guard mediaDownloads[url] == nil else { return false }
        mediaDownloads[url] = name.isEmpty ? url.lastPathComponent : name
        refreshDownloadState()
        return true
    }

    func finishMediaDownload(url: URL) {
        guard mediaDownloads.removeValue(forKey: url) != nil else { return }
        refreshDownloadState()
    }

    private func refreshDownloadState() {
        activeDownloadCount = nativeDownloadCount + mediaDownloads.count
        isDownloading = activeDownloadCount > 0
        downloadFileName = mediaDownloads.values.first ?? nativeDownloadName
    }

    func setPageStartColor(_ color: WebPageEdgeColor) {
        if pageStartColor == nil { pageStartColor = color }
    }

    func beginPageNavigation(afterWebContentTermination: Bool = false) {
        pageZoomRequestID = UUID()
        if afterWebContentTermination {
            webView?.isUserInteractionEnabled = false
            hasPresentedContent = false
        }
        pageEdgePalette = nil
        pageStartColor = nil
        pageEdgesHaveScrolled = false
        clearVideoHoldSpeed()
        cancelScheduledSnapshot()
        snapshotDocumentGeneration = UUID()
        if hasBottomVideoControls { hasBottomVideoControls = false }
        if episodeList != nil { episodeList = nil }
        if episodeDockVisible { episodeDockVisible = false }
        if hasVisibleContent { hasVisibleContent = false }
        mediaFrameInfos.removeAll()
    }

    func registerMediaFrame(_ frame: WKFrameInfo) {
        guard !frame.isMainFrame else { return }
        if mediaFrameInfos.count >= 16 { mediaFrameInfos.removeFirst() }
        mediaFrameInfos.append(frame)
    }

    func updateVideoHoldSpeed(_ rate: Double, token: String) {
        guard rate.isFinite, (0.25...16).contains(rate), !token.isEmpty, token.count <= 80 else { return }
        videoHoldSpeedToken = token
        if videoHoldSpeed != rate { videoHoldSpeed = rate }
        scheduleVideoHoldSpeedDismissal(after: .seconds(2), token: token)
    }

    func endVideoHoldSpeed(token: String, restoredRate: Double) {
        guard videoHoldSpeedToken == token else { return }
        if restoredRate.isFinite, (0.25...16).contains(restoredRate) { videoHoldSpeed = restoredRate }
        scheduleVideoHoldSpeedDismissal(after: .milliseconds(1500), token: token)
    }

    func clearVideoHoldSpeed() {
        videoHoldSpeedDismissal?.cancel()
        videoHoldSpeedDismissal = nil
        videoHoldSpeedToken = nil
        if videoHoldSpeed != nil { videoHoldSpeed = nil }
    }

    private func scheduleVideoHoldSpeedDismissal(after delay: Duration, token: String) {
        videoHoldSpeedDismissal?.cancel()
        videoHoldSpeedDismissal = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.videoHoldSpeedToken == token else { return }
            self.clearVideoHoldSpeed()
        }
    }

    func markDocumentCommitted() {
        // WebKit owns progressive rendering from this point. A parser-blocking
        // script must not keep the app's opaque loading canvas over the page.
        if !hasPresentedContent { hasPresentedContent = true }
    }

    func markPageContentVisible() {
        finishHistoryPreview()
        if showSnapshotWhileRestoring { showSnapshotWhileRestoring = false }
        guard !hasVisibleContent else { return }
        webView?.isUserInteractionEnabled = true
        markDocumentCommitted()
        BrowserStartupTrace.mark("content_visible")
        hasVisibleContent = true
        // A visible page can keep loading ads/images indefinitely. Save its
        // first painted content without waiting for WebKit's load event.
        scheduleSnapshotCapture()
    }

    func updateTitle(_ title: String?) {
        let value = title ?? ""
        if pageTitle != value { pageTitle = value }
    }

    func updateCurrentURL(_ url: URL?, fromObservation: Bool = false) {
        guard domainNavigationConfirmation == nil, let url else { return }
        if errorMessage != nil, let failedNavigationURL, url != failedNavigationURL { return }
        if fromObservation, isLoading, let requestedNavigationURL, url != requestedNavigationURL { return }
        restorePageZoom(for: url)
        if currentURL != url { currentURL = url }
        if (!fromObservation || !isLoading), committedPageURL != url { committedPageURL = url }
        lastURLString = url.absoluteString
        if !isLoading, errorMessage == nil {
            requestedNavigationURL = url
            if failedNavigationURL != nil { failedNavigationURL = nil }
        }
    }

    func recordNavigationRequest(_ url: URL) {
        restorePageZoom(for: url)
        requestedNavigationURL = url
        if failedNavigationURL != nil { failedNavigationURL = nil }
        if errorMessage != nil { errorMessage = nil }
        if currentURL != url { currentURL = url }
        lastURLString = url.absoluteString
    }

    func resetPageTranslationState() {
        cancelImageTranslation()
        cancelRegionTranslation()
        if let pageTranslationWorkID { endPageTranslationWork(pageTranslationWorkID) }
        clearImageTranslationError()
        pageLanguageDetectionID = UUID()
        pageLanguageIdentifier = nil
        isPageTranslationApplied = false
    }

    func updatePageTranslationApplied(_ applied: Bool) {
        isPageTranslationApplied = applied
    }

    func pageDidFinishLoading() {
        pageRevision += 1
    }

    func beginPageTranslationWork(_ id: UUID) {
        guard pageTranslationWorkID != id else { return }
        pageTranslationWorkID = id
        pageTranslationProgress = 0
    }

    func updatePageTranslationProgress(_ id: UUID, completed: Int, total: Int) {
        guard pageTranslationWorkID == id, total > 0 else { return }
        let progress = Double(min(max(0, completed), total)) / Double(total)
        if pageTranslationProgress != progress { pageTranslationProgress = progress }
    }

    func endPageTranslationWork(_ id: UUID) {
        guard pageTranslationWorkID == id else { return }
        pageTranslationWorkID = nil
        pageTranslationProgress = nil
    }

    func startImageTranslation(target: Locale.Language, sourceHint: Locale.Language? = nil) {
        guard let url = webView?.url else { return }
        cancelRegionTranslation()
        imageTranslationError = nil
        let request = WebImageTranslationRequest(url: url, target: target, sourceHint: sourceHint)
        imageTranslationRequest = request
        beginPageTranslationWork(request.id)
    }

    func cancelImageTranslation() {
        guard let request = imageTranslationRequest else { return }
        endPageTranslationWork(request.id)
        imageTranslationRequest = nil
    }

    func stopImageTranslation() {
        if followLinkTranslation?.includeImages == true { followLinkTranslation = nil }
        cancelImageTranslation()
    }

    var canStartRegionTranslation: Bool {
        guard let url = webView?.url, WebContextLinkPreview.supports(url),
              errorMessage == nil, !isTranslatingPage,
              currentURL == nil || currentURL == url else { return false }
        // Once the current document has painted, pending subresources no
        // longer prevent a selection. A provisional navigation still does.
        return !isLoading || (hasVisibleContent && committedPageURL == url)
    }

    func startRegionTranslation(target: Locale.Language) {
        guard canStartRegionTranslation, let url = webView?.url else { return }
        cancelRegionTranslation()
        clearImageTranslationError()
        regionTranslationRequest = WebRegionTranslationRequest(
            url: url, target: target,
            sourceHint: followLinkTranslation.map { Locale.Language(identifier: $0.sourceIdentifier) }
        )
    }

    func cancelRegionTranslation() {
        guard let request = regionTranslationRequest else { return }
        endPageTranslationWork(request.id)
        regionTranslationRequest = nil
    }

    func reportRegionTranslationFailure(_ error: Error, for request: WebRegionTranslationRequest) {
        guard regionTranslationRequest == request else { return }
        cancelRegionTranslation()
        imageTranslationError = error.localizedDescription
    }

    func reportImageTranslationFailure(_ error: Error, for request: WebImageTranslationRequest) {
        guard imageTranslationRequest == request else { return }
        cancelImageTranslation()
        if request.sourceHint == nil { imageTranslationError = error.localizedDescription }
    }

    func clearImageTranslationError() {
        if imageTranslationError != nil { imageTranslationError = nil }
    }

    func enableAppleFollowLinkTranslation(source: Locale.Language, target: Locale.Language, includeImages: Bool = false) {
        followLinkTranslation = FollowLinkTranslation(
            sourceIdentifier: source.minimalIdentifier,
            targetIdentifier: target.minimalIdentifier,
            startAfterPageRevision: pageRevision,
            includeImages: includeImages
        )
        googleFollowLinkTarget = nil
        isPageTranslationApplied = true
    }

    func enableGoogleFollowLinkTranslation(target: String) {
        cancelImageTranslation()
        cancelRegionTranslation()
        googleFollowLinkTarget = target
        followLinkTranslation = nil
    }

    func disableFollowLinkTranslation() {
        cancelImageTranslation()
        cancelRegionTranslation()
        followLinkTranslation = nil
        googleFollowLinkTarget = nil
    }

    /// Detects the primary language from a bounded DOM text sample. Keeping the
    /// sample small avoids a full-page layout/read on large, dynamic websites.
    func refreshPageTranslationState() async {
        guard let webView,
              let pageURL = webView.url,
              ["http", "https"].contains(pageURL.scheme?.lowercased() ?? "") else {
            resetPageTranslationState()
            return
        }

        let detectionID = UUID()
        pageLanguageDetectionID = detectionID
        let expectedURL = pageURL.absoluteString
        let script = #"""
        (function() {
            var root = document.documentElement;
            var walker = document.createTreeWalker(document.body || root, NodeFilter.SHOW_TEXT);
            var parts = [];
            var length = 0;
            var scanned = 0;
            var node;
            while ((node = walker.nextNode()) && scanned < 1200 && length < 16000) {
                scanned += 1;
                var parent = node.parentElement;
                if (!parent || parent.closest('script,style,noscript,textarea,code,pre,svg,canvas,[aria-hidden="true"]')) continue;
                var text = (node.nodeValue || '').replace(/\s+/g, ' ').trim();
                if (text.length < 2) continue;
                var remaining = 16000 - length;
                parts.push(text.slice(0, remaining));
                length += Math.min(text.length, remaining);
            }
            return {
                url: location.href,
                declaredLanguage: (root && root.lang) || '',
                sample: parts.join('\n'),
                translated: Boolean(window.__souloPageTranslation && window.__souloPageTranslation.isTranslated)
            };
        })();
        """#

        do {
            let value = try await webView.evaluateCompatibleJavaScript(script)
            guard pageLanguageDetectionID == detectionID,
                  webView.url?.absoluteString == expectedURL,
                  let result = value as? [String: Any],
                  (result["url"] as? String) == expectedURL else { return }

            pageLanguageIdentifier = WebTranslationSourceDetector.pageLanguage(
                in: result["sample"] as? String ?? "", declaredLanguage: result["declaredLanguage"] as? String
            )?.minimalIdentifier
            isPageTranslationApplied = result["translated"] as? Bool ?? false
        } catch {
            guard pageLanguageDetectionID == detectionID else { return }
            pageLanguageIdentifier = nil
            isPageTranslationApplied = false
        }
    }

    func setError(_ message: String, failingURL: URL? = nil) {
        finishHistoryPreview()
        failedNavigationURL = failingURL ?? requestedNavigationURL ?? currentURL
        if let failedNavigationURL {
            currentURL = failedNavigationURL
            lastURLString = failedNavigationURL.absoluteString
        }
        errorMessage = message
        isLoading = false
        showSnapshotWhileRestoring = false
        takeSnapshot()
    }

    // MARK: - Snapshot

    func configureSnapshotPersistence(id: UUID, isPrivate: Bool = UserDefaults.standard.bool(forKey: "is_incognito")) {
        snapshotPersistenceID = id.uuidString
        isPrivateBrowserTab = isPrivate
        mediaSession.recordsWebVideoHistory = !isPrivate
    }

    /// Decode only the visible cards. Private tabs use compressed memory data;
    /// normal tabs keep durable previews independently of WebKit and its cache.
    func loadSnapshotIfNeeded(forRestoration: Bool = false, maximumPixelSize: Int = 2048) async {
        guard !Task.isCancelled, snapshot == nil, !isLoadingSnapshot, let id = snapshotPersistenceID else { return }
        isLoadingSnapshot = true
        let request = TabSnapshotReadRequest()
        snapshotReadRequest = request
        defer {
            if snapshotReadRequest === request { snapshotReadRequest = nil; isLoadingSnapshot = false }
        }
        let generation = snapshotGeneration
        let url = currentURL
        while true {
            let revision = snapshotRevision
            let memoryData = memorySnapshotData
            let canReadDisk = allowsSnapshotPersistence
            let image: UIImage? = await withCheckedContinuation { continuation in
                Self.snapshotWriteQueue.async {
                    guard !request.isCancelled else { continuation.resume(returning: nil); return }
                    let image = memoryData.flatMap { Self.decodedSnapshot(data: $0, maximumPixelSize: maximumPixelSize) }
                        ?? (canReadDisk ? Self.loadSnapshot(id: id, maximumPixelSize: maximumPixelSize) : nil)
                    continuation.resume(returning: request.isCancelled ? nil : image)
                }
            }
            guard snapshotGeneration == generation, !request.isCancelled else { return }
            // A capture can finish while this read is still pending. Its
            // durable write is queued before the revision changes; re-read
            // instead of publishing an earlier cache miss or stale preview.
            if snapshotRevision != revision { continue }
            isLoadingSnapshot = false
            // A different preview can join this read while its initiating SwiftUI
            // task disappears during a layout switch. The generation owns eviction;
            // cancellation of one view must not discard the shared image read.
            guard snapshot == nil, snapshotPersistenceID == id else { return }
            snapshot = image
            if forRestoration, currentURL == url, isLoading, !hasVisibleContent, mediaSession.isActive {
                showSnapshotWhileRestoring = image != nil
            }
            return
        }
    }

    func releaseSnapshotMemory() {
        guard snapshot != nil || isLoadingSnapshot || isCapturingSnapshot else { return }
        snapshotReadRequest?.cancel(); snapshotReadRequest = nil
        snapshotGeneration = UUID()
        snapshotRevision &+= 1
        isLoadingSnapshot = false
        snapshot = nil
        showSnapshotWhileRestoring = false
        // An in-flight capture may still finish saving the compressed preview.
        // Evicting the decoded bitmap must not cancel the only copy of a tab.
    }

    func captureSnapshot(afterScreenUpdates: Bool = false) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            takeSnapshot(afterScreenUpdates: afterScreenUpdates) { continuation.resume() }
        }
    }

    func waitForSnapshotCapture() async {
        guard isCapturingSnapshot else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            snapshotCompletions.append { continuation.resume() }
        }
    }

    /// A cover saved before a scroll or navigation can still identify the tab,
    /// but must not replace the live page at the start or end of a transition.
    func snapshotForOverviewTransition(in webView: WKWebView) -> UIImage? {
        guard let position = snapshotPosition, position.document == snapshotDocumentGeneration,
              position.scroll.matches(webView.scrollView) else { return nil }
        return snapshot
    }

    private struct SnapshotScrollPosition {
        let offset: CGPoint
        let scale: CGFloat

        @MainActor
        init(_ scrollView: UIScrollView) {
            offset = scrollView.contentOffset
            scale = scrollView.zoomScale
        }

        @MainActor
        func matches(_ scrollView: UIScrollView) -> Bool {
            abs(offset.x - scrollView.contentOffset.x) < 4 &&
                abs(offset.y - scrollView.contentOffset.y) < 4 &&
                abs(scale - scrollView.zoomScale) < 0.01
        }
    }

    func webViewViewportDidChange(_ webView: WKWebView) {
        guard self.webView === webView, UIDevice.current.userInterfaceIdiom == .pad else { return }
        scheduleSnapshotCapture()
    }

    /// Only visible cards decode cached images. Existing foreground content can
    /// refresh after rotation without activating or reloading suspended tabs.
    func prepareOverviewSnapshot(viewport: CGSize, maximumPixelSize: Int = 2048) async {
        await loadSnapshotIfNeeded(maximumPixelSize: maximumPixelSize)
        guard UIDevice.current.userInterfaceIdiom == .pad, !Task.isCancelled else { return }
        overviewSnapshotViewport = viewport
        guard errorMessage != nil || webView?.window != nil else { return }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        guard !Task.isCancelled else { return }
        let actual = webView?.window != nil ? webView?.bounds.size : viewport
        guard let actual, actual.width > 1, actual.height > 1 else { return }
        let scale = webView?.window?.screen.scale ?? UIScreen.main.scale
        if TabSnapshotQuality.needsRefresh(snapshot, viewport: actual, displayScale: scale, isPad: true,
                                          maximumPixelSize: maximumPixelSize) {
            await captureSnapshot(afterScreenUpdates: true)
        }
    }

    func scheduleSnapshotCapture() {
        cancelScheduledSnapshot()
        let document = snapshotDocumentGeneration
        let url = currentURL
        scheduledSnapshotTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self, self.snapshotDocumentGeneration == document, self.currentURL == url else { return }
            self.scheduledSnapshotTask = nil
            self.takeSnapshot()
        }
    }

    private func cancelScheduledSnapshot() {
        scheduledSnapshotTask?.cancel()
        scheduledSnapshotTask = nil
    }

    func takeSnapshot(afterScreenUpdates: Bool = false, completion: (() -> Void)? = nil) {
        cancelScheduledSnapshot()
        if let completion { snapshotCompletions.append(completion) }
        guard !isCapturingSnapshot else {
            snapshotNeedsRefresh = true
            snapshotWaitsForScreenUpdates = snapshotWaitsForScreenUpdates || afterScreenUpdates
            return
        }
        if let errorMessage, !errorMessage.isEmpty, currentURL != nil {
            let size = webView.flatMap { $0.bounds.width > 1 && $0.bounds.height > 1 ? $0.bounds.size : nil }
                ?? overviewSnapshotViewport ?? CGSize(width: 390, height: 700)
            let renderer = ImageRenderer(content: BrowserLoadErrorView(
                message: errorMessage, url: errorPageURL, onRetry: {}, onGoHome: nil, onOpenCompatibility: nil)
                .content
                .frame(width: size.width, height: size.height)
                .background(Color(uiColor: .systemBackground))
                .environment(\.colorScheme, webView?.traitCollection.userInterfaceStyle == .dark ? .dark : .light))
            renderer.scale = UIDevice.current.userInterfaceIdiom == .pad
                ? (webView?.window?.screen.scale ?? UIScreen.main.scale) : 1
            guard let image = renderer.uiImage else { finishSnapshotCapture(); return }
            isCapturingSnapshot = true
            saveCapturedSnapshot(image, from: webView, generation: snapshotGeneration, error: errorMessage, warm: false, viewport: size)
            return
        }
        guard let webView, webView.window != nil, webView.bounds.width > 1, webView.bounds.height > 1,
              currentURL != nil, webView.url == currentURL, !showSnapshotWhileRestoring,
              hasVisibleContent || (!hasInstalledWebViewScripts && !webView.isLoading) else {
            finishSnapshotCapture()
            return
        }
        isCapturingSnapshot = true
        let config = WKSnapshotConfiguration()
        let generation = snapshotGeneration
        let documentGeneration = snapshotDocumentGeneration
        let pageURL = currentURL
        let persistenceID = snapshotPersistenceID
        let warm = WebAppearanceService.hasWarmOverlay(on: webView)
        let viewport = webView.bounds.size
        let scrollPosition = SnapshotScrollPosition(webView.scrollView)
        config.rect = webView.bounds
        config.snapshotWidth = NSNumber(value: Double(TabSnapshotQuality.captureWidth(viewport: viewport,
            isPad: UIDevice.current.userInterfaceIdiom == .pad)))
        config.afterScreenUpdates = afterScreenUpdates
        // Request pixels synchronously, before switching detaches this WebView.
        webView.takeSnapshot(with: config) { [weak self, weak webView] image, _ in
            Task { @MainActor in
                guard let self else { return }
                guard let webView, self.webView === webView,
                      self.snapshotDocumentGeneration == documentGeneration,
                      self.currentURL == pageURL, self.snapshotPersistenceID == persistenceID,
                      self.errorMessage == nil else {
                    self.finishSnapshotCapture(); return
                }
                guard TabSnapshotQuality.matches(viewport, webView.bounds.size) else {
                    self.snapshotNeedsRefresh = true; self.snapshotWaitsForScreenUpdates = true
                    self.finishSnapshotCapture(); return
                }
                self.saveCapturedSnapshot(image, from: webView, generation: generation, error: nil, warm: warm,
                                          viewport: viewport, scrollPosition: scrollPosition)
            }
        }
    }

    private func saveCapturedSnapshot(_ image: UIImage?, from webView: WKWebView?, generation: UUID,
                                      error: String?, warm: Bool, viewport: CGSize,
                                      scrollPosition: SnapshotScrollPosition? = nil, allowsViewFallback: Bool = true) {
        let document = snapshotDocumentGeneration
        let url = currentURL
        let id = snapshotPersistenceID
        let canPersist = allowsSnapshotPersistence && (webView?.configuration.websiteDataStore.isPersistent ?? true)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        Task { @MainActor [weak self, weak webView] in
            let data = await withCheckedContinuation { continuation in
                Self.snapshotWriteQueue.async {
                    continuation.resume(returning: image.flatMap { Self.previewData($0, warm: warm, isPad: isPad) })
                }
            }
            guard let self else { return }
            guard self.webView === webView, self.snapshotDocumentGeneration == document,
                  self.currentURL == url, self.snapshotPersistenceID == id, self.errorMessage == error else {
                self.finishSnapshotCapture(); return
            }
            if let webView, !TabSnapshotQuality.matches(viewport, webView.bounds.size) {
                self.snapshotNeedsRefresh = true; self.snapshotWaitsForScreenUpdates = true
                self.finishSnapshotCapture(); return
            }
            guard let data else {
                // WebKit can return an empty surface as a successful capture.
                // Keep the last good preview and try the attached view once.
                if allowsViewFallback, error == nil, let webView, webView.url == url,
                   let fallback = WebPageCaptureService.drawVisibleRect(webView.bounds, from: webView) {
                    self.saveCapturedSnapshot(fallback, from: webView, generation: generation,
                                              error: nil, warm: warm, viewport: viewport,
                                              scrollPosition: SnapshotScrollPosition(webView.scrollView), allowsViewFallback: false)
                    return
                }
                self.finishSnapshotCapture()
                return
            }
            if !canPersist { self.memorySnapshotData = data }
            if self.snapshotGeneration == generation {
                self.snapshot = UIImage(data: data)
                if let scrollPosition { self.snapshotPosition = (document, scrollPosition) }
            }
            if canPersist, let id { self.persistSnapshot(data, id: id) }
            if self.snapshotGeneration != generation { self.snapshotRevision &+= 1 }
            self.finishSnapshotCapture()
        }
    }

    private func finishSnapshotCapture() {
        isCapturingSnapshot = false
        if snapshotNeedsRefresh {
            snapshotNeedsRefresh = false
            let afterUpdates = snapshotWaitsForScreenUpdates
            snapshotWaitsForScreenUpdates = false
            takeSnapshot(afterScreenUpdates: afterUpdates)
            return
        }
        let completions = snapshotCompletions
        snapshotCompletions.removeAll()
        completions.forEach { $0() }
    }

    func deletePersistedSnapshot() {
        privateWebsiteDataStore = nil
        snapshotReadRequest?.cancel(); snapshotReadRequest = nil
        snapshotGeneration = UUID()
        memorySnapshotData = nil
        snapshot = nil
        guard let id = snapshotPersistenceID else { return }
        snapshotPersistenceID = nil
        mediaSession.recordsWebVideoHistory = false
        Self.snapshotWriteQueue.async {
            try? FileManager.default.removeItem(at: Self.snapshotURL(id: id))
            try? FileManager.default.removeItem(at: Self.legacySnapshotURL(id: id))
        }
    }

    /// A cache clear invalidates queued reads and captures, while leaving the
    /// tab eligible to save a new preview after its next explicit capture.
    func clearSnapshotCache() {
        snapshotReadRequest?.cancel(); snapshotReadRequest = nil
        cancelScheduledSnapshot()
        snapshotGeneration = UUID()
        snapshotDocumentGeneration = UUID()
        snapshotRevision &+= 1
        snapshotNeedsRefresh = false
        isLoadingSnapshot = false
        memorySnapshotData = nil
        snapshot = nil
        showSnapshotWhileRestoring = false
        historyTransition.reset()
        finishHistoryPreview()
    }

    static func deleteAllPersistedSnapshotsAndWait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            snapshotWriteQueue.async {
                try? FileManager.default.removeItem(at: snapshotDirectory)
                try? FileManager.default.removeItem(at: legacySnapshotDirectory)
                continuation.resume()
            }
        }
    }

    static func deleteAllPersistedSnapshots() {
        snapshotWriteQueue.async {
            try? FileManager.default.removeItem(at: snapshotDirectory)
            try? FileManager.default.removeItem(at: legacySnapshotDirectory)
        }
    }

    private func persistSnapshot(_ data: Data, id: String) {
        Self.snapshotWriteQueue.async {
            var directory = Self.snapshotDirectory
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
            try? data.write(to: Self.snapshotURL(id: id), options: .atomic)
        }
    }

    nonisolated private static func previewData(_ image: UIImage, warm: Bool, isPad: Bool) -> Data? {
        guard WebPageCaptureService.containsPagePixels(image) else { return nil }
        return autoreleasepool {
            let width = image.size.width * image.scale
            let height = image.size.height * image.scale
            let size = TabSnapshotQuality.pixelSize(CGSize(width: width, height: height), isPad: isPad)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let preview = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(origin: .zero, size: size))
                if warm {
                    UIColor(red: 1, green: 154.0 / 255, blue: 61.0 / 255, alpha: 0.055).setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                }
            }
            return preview.jpegData(compressionQuality: isPad ? 0.9 : 0.82)
        }
    }

    private static let snapshotWriteQueue = DispatchQueue(label: "com.dkluge.Soulo.tab-snapshots", qos: .utility)

    nonisolated private static func decodedSnapshot(data: Data, maximumPixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decodedSnapshot(source: source, maximumPixelSize: maximumPixelSize)
    }

    nonisolated private static func decodedSnapshot(source: CGImageSource, maximumPixelSize: Int) -> UIImage? {
        // Decode on the snapshot queue, not on the render thread during a drag.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(2048, max(128, maximumPixelSize))]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: thumbnail)
        return WebPageCaptureService.containsPagePixels(image) ? image : nil
    }

    nonisolated private static func loadSnapshot(id: String, maximumPixelSize: Int) -> UIImage? {
        let url = snapshotURL(id: id)
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = decodedSnapshot(source: source, maximumPixelSize: maximumPixelSize) { return image }
        let legacy = legacySnapshotURL(id: id)
        guard let source = CGImageSourceCreateWithURL(legacy as CFURL, nil),
              let image = decodedSnapshot(source: source, maximumPixelSize: maximumPixelSize) else { return nil }
        try? FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: legacy, to: url)
        return image
    }

    nonisolated static var snapshotDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("SouloTabSnapshots", isDirectory: true)
    }

    nonisolated private static var legacySnapshotDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("SouloTabSnapshots", isDirectory: true)
    }

    nonisolated private static func legacySnapshotURL(id: String) -> URL {
        legacySnapshotDirectory.appendingPathComponent("\(id).jpg")
    }

    nonisolated private static func snapshotURL(id: String) -> URL {
        snapshotDirectory.appendingPathComponent("\(id).jpg")
    }
}


/// Bound decoded memory while providing Retina pixels for 720-point iPad cards.
private final class TabSnapshotReadRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

enum TabSnapshotQuality {
    static func captureWidth(viewport: CGSize, isPad: Bool) -> CGFloat {
        isPad ? min(720, max(1, viewport.width)) : 430
    }
    static func pixelSize(_ size: CGSize, isPad: Bool) -> CGSize {
        let limit = isPad ? CGSize(width: 1440, height: 2048) : CGSize(width: 640, height: 1600)
        let ratio = min(1, limit.width / max(1, size.width), limit.height / max(1, size.height))
        return CGSize(width: floor(size.width * ratio), height: floor(size.height * ratio))
    }
    static func matches(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) < 1 && abs(lhs.height - rhs.height) < 1
    }
    static func needsRefresh(_ image: UIImage?, viewport: CGSize, displayScale: CGFloat, isPad: Bool, maximumPixelSize: Int? = nil) -> Bool {
        guard let image, viewport.width > 1, viewport.height > 1 else { return true }
        let width = image.size.width * image.scale, height = image.size.height * image.scale
        guard width > 1, height > 1 else { return true }
        let expectedWidth = captureWidth(viewport: viewport, isPad: isPad) * displayScale
        var expected = pixelSize(CGSize(width: expectedWidth, height: expectedWidth * viewport.height / viewport.width), isPad: isPad)
        if let maximumPixelSize {
            let ratio = min(1, CGFloat(maximumPixelSize) / max(expected.width, expected.height))
            expected = CGSize(width: expected.width * ratio, height: expected.height * ratio)
        }
        return abs(width / height - viewport.width / viewport.height) > 0.02 || width < expected.width * 0.95
    }
}
