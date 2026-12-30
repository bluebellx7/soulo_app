import AVFoundation
import UIKit
import WebKit
import Combine
import ImageIO
import SwiftUI

struct UserScriptMenuCommand: Identifiable, Equatable {
    enum Action: String { case closeNormalTabs }
    let id: String
    let scriptID: UUID
    let scriptName: String
    let title: String
    var action: Action? = nil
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

/// The token is meaningful only in the WebKit frame that reported it.
struct ToolbarPageVideo: Identifiable {
    let frameID: String
    let frame: WKFrameInfo
    let token: String
    let title: String
    let duration: Int
    let rate: Double
    let playing: Bool
    let visible: Bool
    let autoMini: Bool
    let topInViewportWidths: Double?

    var id: String { frameID + ":" + token }
    var priority: Int { (playing ? 2 : 0) + (visible ? 1 : 0) }
}

struct WebVideoPlaybackRequest: Identifiable {
    let id = UUID()
    let resource: WebMediaResource
    let time: Double
    var orientation: WebVideoFullscreenOrientation?
    var initialFullscreenLandscape: Bool?
    var preparedAsset: AVURLAsset?
    var refreshSource: (@MainActor () async -> WebMediaResource?)?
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
    let tabPage = TabPageSession()
    @Published var offlinePage: TabPageRecord?
    @Published var pageEdgePalette: WebPageEdgePalette?
    private var restoringPageEdges = false
    @Published var pinnedFooter: WebPagePinnedFooter?
    @Published private(set) var pageFitsViewport = false
    let topGlass = WebPageTopGlass()
    @Published private(set) var pageStartColor: WebPageEdgeColor?
    @Published var pageEndBackdropColor: UIColor?
    @Published var pageCoversSafeArea = false
    var pageEdgesHaveScrolled = false

    // The address bar can show a provisional request before WebKit commits a page.
    // Platform visibility follows the document underneath the toolbar.
    @Published private(set) var committedPageURL: URL?
    @Published var currentURL: URL? {
        didSet {
            guard oldValue != currentURL else { return }
            if oldValue != nil {
                restoringPageEdges = false
                if pageEdgePalette != nil { pageEdgePalette = nil }
            }
            tabPage.changedAddress(from: oldValue, to: currentURL)
        }
    }
    @Published private(set) var browserIdentity = BrowserIdentity.automatic
    @Published var pageTitle: String = ""
    var lastURLString: String = ""
    @Published var isLoading: Bool = false
    // WebKit also raises isLoading while restoring a cached history item.
    // Keep cancellation available, but only show a spinner for actual page loads.
    @Published private(set) var isRestoringHistory = false
    var showsAddressLoadingIndicator: Bool { isLoading && !isRestoringHistory }
    @Published private(set) var hasVisibleContent = false
    // Commit hands the canvas to WebKit. The first useful paint ends the
    // indicator for this runtime, including during subsequent navigations.
    private enum InitialPresentation { case waiting, committed, visible }
    @Published private var initialPresentation = InitialPresentation.waiting
    var hasPresentedContent: Bool { initialPresentation != .waiting }
    var showsInitialLoading: Bool {
        isLoading && initialPresentation != .visible && currentURL != nil
            && !showSnapshotWhileRestoring && !isRestoringHistory && errorMessage == nil
    }
    var currentDocumentHasUserInteraction = false
    private var committedWebDocuments = 0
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
    @Published private(set) var toolbarVideos: [ToolbarPageVideo] = []
    @Published var selectedToolbarVideoID: String?
    var toolbarVideo: ToolbarPageVideo? {
        toolbarVideos.first { $0.id == selectedToolbarVideoID } ?? toolbarVideos.first
    }
    var hasToolbarVideo: Bool { !toolbarVideos.isEmpty || configuredVideo != nil }

    func updateToolbarVideos(frameID: String, frame: WKFrameInfo, items: [[String: Any]]) {
        guard !frameID.isEmpty, frameID.count <= 80 else { return }
        var seen = Set<String>()
        let fresh = items.prefix(24).compactMap { row -> ToolbarPageVideo? in
            guard let token = row["token"] as? String, !token.isEmpty, token.count <= 80,
                  seen.insert(token).inserted else { return nil }
            let rate = row["rate"] as? Double ?? 1
            return ToolbarPageVideo(frameID: frameID, frame: frame, token: token,
                title: String(((row["title"] as? String) ?? "").prefix(100)),
                duration: max(0, row["duration"] as? Int ?? 0), rate: rate,
                playing: row["playing"] as? Bool == true, visible: row["visible"] as? Bool == true,
                autoMini: row["autoMini"] as? Bool == true, topInViewportWidths: row["top"] as? Double)
        }
        let others = toolbarVideos.filter { $0.frameID != frameID }
        if fresh.isEmpty && others.count == toolbarVideos.count { return }
        toolbarVideos = Array((fresh + others).sorted { $0.priority > $1.priority }.prefix(48))
        if let id = selectedToolbarVideoID, !toolbarVideos.contains(where: { $0.id == id }) {
            selectedToolbarVideoID = nil
        }
    }

    func clearToolbarVideos() {
        if !toolbarVideos.isEmpty { toolbarVideos.removeAll() }
        if selectedToolbarVideoID != nil { selectedToolbarVideoID = nil }
    }

    @Published var configuredVideo: WebMediaResource?
    @Published var configuredVideoPreloaded = false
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
        didSet { snapshotPosition = nil; snapshotDecodeLimit = nil }
    }
    @Published var showSnapshotWhileRestoring: Bool = false

    // Keep the selected card on screen while WebKit and the archive race
    // to paint. A mounted reader owns its own cover until it is ready.
    var restorationCover: UIImage? {
        guard currentURL != nil, showSnapshotWhileRestoring, offlinePage == nil else { return nil }
        return snapshot
    }

    @Published private(set) var tabSwitchID: UUID?
    @Published private(set) var historyPreview: WebHistoryPreview?
    @Published private(set) var pageZoom: CGFloat = 1
    @Published private(set) var pageLanguageIdentifier: String?
    @Published private(set) var isPageTranslationApplied = false
    private var appliedAppleTarget: String?
    private var googleTarget: String?
    private var pageTranslationWorkID: UUID?
    @Published private(set) var pageTranslationProgress: Double?
    var isTranslatingPage: Bool { pageTranslationProgress != nil }
    @Published private(set) var pageRevision = 0
    @Published private(set) var imageTranslationRequest: WebImageTranslationRequest?
    @Published private(set) var regionTranslationRequest: WebRegionTranslationRequest?
    @Published private(set) var imageTranslationError: String?
    @Published private(set) var followLinkTranslation: FollowLinkTranslation?
    @Published private(set) var googleFollowLinkTarget: String?
    @Published var translatesFollowingLinks = false
    @Published private(set) var requestedPageTranslation: FollowLinkTranslation?
    private var shouldCheckTranslationRules = false
    private var restoringGoogleOriginal: URL?
    private var googleOriginal: (host: String, source: String)?
    @Published private(set) var runtimeRevision = UUID()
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
    // The disk cache is shared by every scene and both tab groups. Purge
    // their in-memory copies and pending work in the same operation.
    private static let snapshotOwners = NSHashTable<WebViewModel>.weakObjects()
    private var snapshotCacheRevision: UInt64 = 0
    private var snapshotPersistenceID: String?
    var isBrowserTab: Bool { snapshotPersistenceID != nil }
    private(set) var isPrivateBrowserTab: Bool?
    private(set) var privateWebsiteDataStore: WKWebsiteDataStore?
    private var snapshotGeneration = UUID()
    @Published private(set) var snapshotRevision = 0
    private var isLoadingSnapshot = false
    private var snapshotDecodeLimit: Int?
    private var requestedSnapshotSize = 0
    private var snapshotReadRequest: TabSnapshotReadRequest?
    private var restoringSnapshotURL: URL?
    private var overviewCards: Set<UUID> = []
    private var delayedPreviewRelease: Task<Void, Never>?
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

    private static func closeRetiredVideo(in webView: WKWebView) {
        // WebKit may defer the close callback until WKWebView dealloc. Avoid
        // a transient Swift block. Older releases can also invoke nil, so use
        // the public no-argument overload that supplies WebKit's own block.
        if #available(iOS 26.0, *) {
            webView.closeAllMediaPresentations(completionHandler: nil)
        } else {
            webView.closeAllMediaPresentations()
        }
    }

    var webView: WKWebView? {
        didSet {
            guard oldValue !== webView else { return }
            clearToolbarVideos()
            committedWebDocuments = 0
            finishTabSwitch()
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
            finishHistoryRestoration()
            historyTransition.observeNativeBack(on: webView as? AccessibleWebView)
            finishHistoryPreview()
            // SwiftUI, WebKit presentations or downloads can retain a retired
            // runtime after the model drops it. stopLoading() does not stop
            // media, and a one-off pause lets page scripts start it again.
            if let oldValue {
                if #available(iOS 18.4, *) {
                    NativeWebExtensionRuntime.existingShared?.unregister(oldValue)
                }
                WebViewRepresentable.detachBrowserScrollHandling(from: oldValue)
                oldValue.isUserInteractionEnabled = false
                oldValue.setAllMediaPlaybackSuspended(true, completionHandler: {})
                Self.closeRetiredVideo(in: oldValue)
                // WebKit can ignore a close while the native player is entering
                // fullscreen. Only retry for a retired view still on screen.
                if oldValue.window != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak oldValue] in
                        guard let oldValue, oldValue.window != nil, !oldValue.isUserInteractionEnabled,
                              self?.webView !== oldValue else { return }
                        Self.closeRetiredVideo(in: oldValue)
                    }
                }
            }
            if webView == nil {
                isStreamingDownloadHandlerInstalled = false
            }
            guard let webView else { mediaSession.detach(); return }
            // Bind the tab after the model owns the view, before restoring
            // WebKit state or starting document-start scripts. A pending
            // window.open must stay private until its navigation is approved.
            if #available(iOS 18.4, *), let runtime = NativeWebExtensionRuntime.existingShared,
               !isScriptOpenedWindow || isPrivateBrowserTab != nil,
               webView.configuration.webExtensionController === runtime.controller {
                runtime.register(webView)
            }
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
                // The coordinator observes both loading and progress, including
                // their initial values. This attachment can run inside makeUIView.
                let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
                webView.load(request)
            }
        }
    }

    // MARK: - Navigation

    // The web view already owns the history. Keep only a bounded set of
    // return points for the active search, never a browser per platform.
    private struct SearchStop {
        let engine: UUID
        let request: URL
        var item: WKBackForwardListItem?
        var offset: CGFloat
    }
    private var searchStops: [SearchStop] = []
    private var stopSearchID: UUID?
    private var pendingReadingOffset: (url: URL, offset: CGFloat)?
    private var readingRestore: Task<Void, Never>?

    var readingOffset: CGFloat {
        guard let scroll = webView?.scrollView else { return 0 }
        return max(0, scroll.contentOffset.y + scroll.adjustedContentInset.top)
    }

    func rememberReadingOffset(_ offset: CGFloat, for url: URL) {
        readingRestore?.cancel()
        pendingReadingOffset = offset.isFinite && offset > 1 ? (url, offset) : nil
    }

    func restoreReadingOffset(in view: WKWebView) {
        guard let target = pendingReadingOffset else { return }
        pendingReadingOffset = nil
        guard view.url == target.url else { return }
        readingRestore = Task { @MainActor [weak view, weak self] in
            for wait in [0, 60, 140, 300, 500] {
                do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
                guard let self, let view, self.webView === view, view.url == target.url else { return }
                let scroll = view.scrollView
                guard !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating else { return }
                let maxY = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                let y = target.offset - scroll.adjustedContentInset.top
                if maxY >= y || wait == 500 {
                    if maxY > -scroll.adjustedContentInset.top {
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: min(y, maxY)), animated: false)
                    }
                    return
                }
            }
        }
    }

    func loadPlatformResult(_ url: URL, engine: UUID, searchID: UUID) {
        if stopSearchID != searchID {
            searchStops.removeAll()
            stopSearchID = searchID
        }
        if !searchStops.isEmpty, let webView, !webView.isLoading,
           let current = webView.backForwardList.currentItem,
           let last = searchStops.last,
           current === last.item || current.url == last.request || current.initialURL == last.request {
            searchStops[searchStops.count - 1].item = current
            searchStops[searchStops.count - 1].offset = readingOffset
        }
        let index = searchStops.firstIndex { $0.engine == engine && $0.request == url }
        let saved = index.map { searchStops.remove(at: $0) }
        if searchStops.count >= 8 { searchStops.removeFirst() }
        searchStops.append(saved ?? SearchStop(engine: engine, request: url, item: nil, offset: 0))
        rememberReadingOffset(0, for: url)
        if let item = saved?.item, let webView,
           webView.backForwardList.backList.contains(where: { $0 === item }) ||
           webView.backForwardList.forwardList.contains(where: { $0 === item }) {
            resolveDomainNavigationConfirmation(allowed: false)
            prepareBackwardNavigation(in: webView)
            historyTransition.cancel()
            if webView.go(to: item) != nil {
                rememberReadingOffset(saved?.offset ?? 0, for: item.url)
                return
            }
        }
        loadURL(url)
        if let saved, saved.item?.url == url { rememberReadingOffset(saved.offset, for: url) }
    }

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

    func loadRequest(_ request: URLRequest, keepSnapshotUntilLoaded: Bool = false,
                     restoreOfflineCopy: Bool = false, mediaHandoff: WebMediaPlaybackHandoff? = nil) {
        guard let url = request.url else { return }
        readingRestore?.cancel()
        pendingReadingOffset = nil
        retainedInteractionState = nil
        retainedInteractionURL = nil
        finishHistoryRestoration()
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
        finishTabSwitch()
        currentURL = url
        // The address change invalidates the old reader. Start the new lookup
        // before publishing a cover or starting the live navigation.
        if restoreOfflineCopy { tabPage.restore(url) }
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
            if usesPrivateBrowsing { privatePageZooms[host] = normalized }
            else { zoomStore.set(result, for: currentURL) }
        }
        applyTabZoom(normalized)
        HapticsManager.light()
    }

    /// A WebExtension can set the current tab's zoom on every navigation.
    /// Keep automatic changes out of saved site preferences and haptics.
    func setExtensionPageZoom(_ value: CGFloat) {
        guard value > 0, let result = WebsiteZoomStore.normalized(Double(value)),
              CGFloat(result) != pageZoom else { return }
        applyTabZoom(CGFloat(result))
    }

    private func applyTabZoom(_ value: CGFloat) {
        pageZoom = value
        if let webView { applyPageZoom(to: webView) }
    }

    private var usesPrivateBrowsing: Bool {
        if isPrivateBrowserTab == true { return true }
        return webView.map { !$0.configuration.websiteDataStore.isPersistent }
            ?? isPrivateBrowserTab ?? UserDefaults.standard.bool(forKey: "is_incognito")
    }

    private func restorePageZoom(for url: URL?, force: Bool = false) {
        let host = WebsiteZoomStore.host(for: url)
        guard force || host != pageZoomHost else { return }
        pageZoomHost = host
        let value = (usesPrivateBrowsing ? host.flatMap { privatePageZooms[$0] } : nil) ?? CGFloat(zoomStore.zoom(for: url))
        guard pageZoom != value else { return }
        pageZoom = value
        if let webView, WebsiteZoomStore.host(for: webView.url) == host { applyPageZoom(to: webView) }
    }

    /// Preserve the web view's physical viewport width while scaling its
    /// contents. Native pageZoom alone can let the document root grow past the
    /// right edge on mobile pages, so compensate the root width inversely.
    func applyPageZoom(to webView: WKWebView) {
        let requestID = UUID(); pageZoomRequestID = requestID
        // WKWebView can lay fixed elements out beyond the visible area at
        // native page zoom. Use a 1:1 viewport only while selecting an ad.
        let zoom: CGFloat = manualAdSelection == nil ? pageZoom : 1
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

    /// Restore the tab strip and history without enqueuing a navigation or
    /// reading site preferences until TabManager actually activates this tab.
    func restoreSuspendedPage(_ url: URL, interactionState: Data?) {
        currentURL = url
        committedPageURL = url
        lastURLString = url.absoluteString
        retainedInteractionState = interactionState
        retainedInteractionURL = interactionState == nil ? nil : url
    }

    func loadCachedURL(_ url: URL, interactionState: Data? = nil) {
        let state = interactionState ?? (retainedInteractionURL == url ? retainedInteractionState : nil)
        restoringPageEdges = currentURL == url && pageEdgePalette != nil
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
        loadRequest(request, keepSnapshotUntilLoaded: true, restoreOfflineCopy: true)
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

    func recordAutomaticAppLaunch(in webView: WKWebView) {
        historyTransition.automaticLaunchPage = webView.backForwardList.currentItem
    }

    func mainFrameDidPop(in webView: WKWebView) {
        historyTransition.restorePositionIfNeeded(in: webView)
        historyTransition.mainFrameDidPop(in: webView)
    }

    func noteEdgeTouch(in webView: WKWebView) {
        historyTransition.noteEdgeTouch(in: webView)
    }

    func rememberPositionBeforeNavigation(in webView: WKWebView) {
        historyTransition.cancelPositionRestore()
        guard hasVisibleContent, self.webView === webView else { return }
        historyTransition.rememberPosition(in: webView)
    }

    func cancelHistoryPositionRestore() {
        historyTransition.cancelPositionRestore()
    }

    func willNavigateHistory(in webView: WKWebView, isMainFrame: Bool, frameURL: URL?) {
        if isMainFrame, !isRestoringHistory { isRestoringHistory = true }
        if isMainFrame, let preview = historyPreview, let frameURL, preview.url != frameURL {
            historyPreview = historyTransition.preview(to: frameURL, in: webView)
        }
        historyTransition.willNavigateHistory(in: webView, isMainFrame: isMainFrame, frameURL: frameURL)
    }

    func finishHistoryRestoration() {
        if isRestoringHistory { isRestoringHistory = false }
    }

    func finishHistoryPreview() {
        if historyPreview != nil { historyPreview = nil }
    }

    func historyDocumentDidCommit(to url: URL?) {
        if let scheme = url?.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            committedWebDocuments = min(2, committedWebDocuments + 1)
        }
        guard let url, let preview = historyPreview, preview.url != url else { return }
        historyPreview = WebHistoryPreview(url: url, image: nil)
    }

    func historyFrameDidShow(in webView: WKWebView, url: URL?, isHistoryTraversal: Bool) {
        historyTransition.frameDidShow(in: webView, url: url, isHistoryTraversal: isHistoryTraversal)
    }

    func cancelBackwardTraversal(preservingEdgeTouch: Bool = false) {
        historyTransition.cancelBackwardTraversal(preservingEdgeTouch: preservingEdgeTouch)
    }

    func recordDocumentInteraction(in webView: WKWebView) {
        finishTabSwitch()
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
            reloadPage()
        }
    }

    /// Pulling always starts a new load, even when the toolbar currently shows Stop.
    /// Return false if no navigation will finish on the current refresh control.
    @discardableResult
    func reloadPage(fromOrigin: Bool = false) -> Bool {
        mediaSession.allowUserNavigation()
        guard !refreshWithPendingExtensionChanges() else { return false }
        if let webView, webView.url != nil {
            if webView.isLoading { webView.stopLoading() }
            let navigation = fromOrigin ? webView.reloadFromOrigin() : webView.reload()
            return navigation != nil
        }
        // Stopping the first provisional response can leave WebKit without a document.
        guard let destination = currentURL else { return false }
        loadURL(destination, cachePolicy: fromOrigin ? .reloadIgnoringLocalCacheData : .reloadRevalidatingCacheData)
        return true
    }

    func retryCurrentPage() {
        if refreshWithPendingExtensionChanges() { return }
        guard let destination = errorMessage != nil ? errorPageURL : currentURL else { return }
        loadURL(destination, cachePolicy: .reloadRevalidatingCacheData)
    }

    /// Releases the expensive WebKit runtime while preserving the tab URL and snapshot.
    /// The view is recreated lazily the next time the tab becomes active.
    func releaseWebViewRuntime() {
        tabPage.suspend()
        cancelImageTranslation()
        if let pageTranslationWorkID { endPageTranslationWork(pageTranslationWorkID) }
        extensionManagementRefreshTask?.cancel()
        extensionManagementRefreshTask = nil
        pendingExtensionRuntimeRefresh = nil
        retainedInteractionState = browserInteractionState()
        retainedInteractionURL = retainedInteractionState == nil ? nil : currentURL
        pendingScriptWindowCoordinator = nil
        initialPresentation = .waiting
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
        if pinnedFooter != nil { pinnedFooter = nil }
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
        initialPresentation = .waiting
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

    func invalidateExtensionRuntime(_ refresh: ExtensionRuntimeRefresh = .automatic) {
        guard webView != nil, currentURL != nil, pendingExtensionRuntimeRefresh != .deferred else { return }
        if refresh == .restoredAtLaunch, pendingExtensionRuntimeRefresh == .automatic { return }
        pendingExtensionRuntimeRefresh = refresh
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
        guard let pendingExtensionRuntimeRefresh, !hasActivePageDownload else { return false }
        if !includeDeferred {
            if pendingExtensionRuntimeRefresh == .deferred { return false }
            // A slow background extension can finish starting after a gesture.
            // Replacing the document then would dismiss menus and lose edits.
            // Redirects and location.replace can advance the session without
            // adding history items. Replacing the view would lose its sessionStorage.
            if pendingExtensionRuntimeRefresh == .restoredAtLaunch,
               currentDocumentHasUserInteraction || committedWebDocuments > 1 { return false }
        }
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
        title: String,
        action: UserScriptMenuCommand.Action? = nil
    ) {
        let command = UserScriptMenuCommand(
            id: id,
            scriptID: scriptID,
            scriptName: scriptName,
            title: action == .closeNormalTabs ? AppLocalization.string("tab_close_all") : title,
            action: action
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

    func isRegisteredScriptCommand(_ command: UserScriptMenuCommand) -> Bool {
        registeredScriptCommands.contains(command)
    }

    func executeUserScriptMenuCommand(_ command: UserScriptMenuCommand) {
        guard command.action == nil, let webView else { return }
        let exact = registeredScriptCommands.first { $0.id == command.id && $0.scriptID == command.scriptID }
        let refreshed = registeredScriptCommands.filter { $0.scriptID == command.scriptID && $0.title == command.title }
        guard let active = exact ?? (refreshed.count == 1 ? refreshed.first : nil), active.action == nil else { return }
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
            finishHistoryRestoration()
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

    func setPageFitsViewport(_ fits: Bool) {
        guard pageFitsViewport != fits else { return }
        pageFitsViewport = fits
        resetPageStart()
    }

    private func resetPageStart() {
        topGlass.update(distance: 0)
        pageStartColor = nil
        pageEdgesHaveScrolled = false
    }

    func beginPageNavigation(afterWebContentTermination: Bool = false) {
        finishTabSwitch()
        pageZoomRequestID = UUID()
        if afterWebContentTermination {
            webView?.isUserInteractionEnabled = false
            initialPresentation = .waiting
        }
        tabPage.beginNavigation()
        if !restoringPageEdges { pageEdgePalette = nil }
        if pinnedFooter != nil { pinnedFooter = nil }
        if pageFitsViewport { pageFitsViewport = false }
        resetPageStart()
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
        if initialPresentation == .waiting { initialPresentation = .committed }
    }

    func markPageContentVisible() {
        if webView?.url == currentURL, errorMessage == nil {
            restoringPageEdges = false
            tabPage.livePageReady()
        }
        if let webView { historyTransition.restorePositionIfNeeded(in: webView) }
        finishHistoryPreview()
        if showSnapshotWhileRestoring { showSnapshotWhileRestoring = false }
        guard !hasVisibleContent else { return }
        webView?.isUserInteractionEnabled = true
        if initialPresentation != .visible { initialPresentation = .visible }
        BrowserStartupTrace.mark("content_visible")
        hasVisibleContent = true
        tabPage.schedule()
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
        shouldCheckTranslationRules = false
        if requestedPageTranslation != nil { requestedPageTranslation = nil }
        pageLanguageIdentifier = nil
        appliedAppleTarget = nil
        isPageTranslationApplied = false
    }

    func updatePageTranslationApplied(_ applied: Bool) {
        isPageTranslationApplied = applied
    }

    func pageDidFinishLoading(allowAutomaticTranslation: Bool = false) {
        pageRevision += 1
        tabPage.schedule()
        shouldCheckTranslationRules = allowAutomaticTranslation && restoringGoogleOriginal != currentURL
        restoringGoogleOriginal = nil
    }

    var translationPage: WebTranslationRules.Page? {
        WebTranslationRules.Page(url: currentURL, source: pageLanguageIdentifier, isPrivate: usesPrivateBrowsing)
    }

    var currentTranslationChoice: WebTranslationRules.Rule? {
        if let url = currentURL, isGoogleTranslationPageURL(url) {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            guard let target = items?.first(where: { $0.name == "_x_tr_tl" || $0.name == "tl" })?.value
                    ?? googleTarget, !target.isEmpty else { return nil }
            return .init(provider: .google, target: target)
        }
        if let request = imageTranslationRequest, request.url == currentURL {
            return .init(provider: .apple, target: WebTranslationLanguageCatalog.identifier(for: request.target),
                         includeImages: true)
        }
        guard isPageTranslationApplied, let appliedAppleTarget else { return nil }
        return .init(provider: .apple, target: appliedAppleTarget)
    }

    func recordAppleTranslation(source: Locale.Language, target: Locale.Language, includeImages: Bool) {
        appliedAppleTarget = WebTranslationLanguageCatalog.identifier(for: target)
        pageLanguageIdentifier = source.minimalIdentifier
        if translatesFollowingLinks {
            enableAppleFollowLinkTranslation(source: source, target: target, includeImages: includeImages)
        } else {
            isPageTranslationApplied = true
        }
    }

    func recordGoogleTranslation(target: String) {
        googleTarget = target
        if let url = currentURL, let host = googleTranslationSourcePageURL(from: url)?.host,
           let source = pageLanguageIdentifier {
            googleOriginal = (host, source)
        }
        if translatesFollowingLinks { enableGoogleFollowLinkTranslation(target: target) }
    }

    func restoreOriginalTranslation() {
        if let currentURL, isGoogleTranslationPageURL(currentURL) {
            restoringGoogleOriginal = googleTranslationSourcePageURL(from: currentURL)
        }
        shouldCheckTranslationRules = false
        requestedPageTranslation = nil
        translatesFollowingLinks = false
        disableFollowLinkTranslation()
        appliedAppleTarget = nil
        googleTarget = nil
        isPageTranslationApplied = false
    }

    func setTranslationFollowing(_ enabled: Bool, target: String) {
        translatesFollowingLinks = enabled
        if !enabled {
            followLinkTranslation = nil
            googleFollowLinkTarget = nil
        } else if isGoogleTranslationPageURL(currentURL) {
            enableGoogleFollowLinkTranslation(target: target)
        } else if isPageTranslationApplied, let source = pageLanguageIdentifier {
            enableAppleFollowLinkTranslation(source: Locale.Language(identifier: source),
                                             target: Locale.Language(identifier: target))
        }
    }

    private func checkTranslationRules(on url: URL) {
        guard shouldCheckTranslationRules else { return }
        shouldCheckTranslationRules = false
        guard !isTranslatingPage, !isPageTranslationApplied, !isGoogleTranslationPageURL(url),
              webView?.isLoading == false, currentURL == url else { return }
        if let followLinkTranslation, pageRevision > followLinkTranslation.startAfterPageRevision {
            requestedPageTranslation = followLinkTranslation
            return
        }
        guard let source = pageLanguageIdentifier,
              let rule = WebTranslationRules.automaticRule(for: url, source: source, isPrivate: usesPrivateBrowsing)
        else { return }
        switch rule.provider {
        case .apple:
            guard #available(iOS 18.0, *), WebTranslationProvider.availableCases.contains(.apple) else { return }
            requestedPageTranslation = FollowLinkTranslation(
                sourceIdentifier: source, targetIdentifier: rule.target,
                startAfterPageRevision: pageRevision - 1, includeImages: rule.includeImages == true)
        case .google:
            guard let translated = googleTranslationURL(pageURL: url, target: rule.target) else { return }
            googleOriginal = (url.host ?? "", source)
            googleTarget = rule.target
            loadURL(translated)
        }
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
            guard pageLanguageDetectionID == detectionID, self.webView === webView,
                  webView.url?.absoluteString == expectedURL,
                  let result = value as? [String: Any],
                  (result["url"] as? String) == expectedURL else { return }

            isPageTranslationApplied = result["translated"] as? Bool ?? false
            if isGoogleTranslationPageURL(pageURL) {
                let original = googleTranslationSourcePageURL(from: pageURL)
                pageLanguageIdentifier = original?.host == googleOriginal?.host ? googleOriginal?.source : nil
            } else if !isPageTranslationApplied || pageLanguageIdentifier == nil {
                googleOriginal = nil
                googleTarget = nil
                pageLanguageIdentifier = WebTranslationSourceDetector.pageLanguage(
                    in: result["sample"] as? String ?? "", declaredLanguage: result["declaredLanguage"] as? String
                )?.minimalIdentifier
            }
            checkTranslationRules(on: pageURL)
        } catch {
            guard pageLanguageDetectionID == detectionID, self.webView === webView else { return }
            shouldCheckTranslationRules = false
            pageLanguageIdentifier = nil
            isPageTranslationApplied = false
        }
    }

    func setError(_ message: String, failingURL: URL? = nil, allowsOfflineCopy: Bool = false) {
        finishHistoryPreview()
        failedNavigationURL = failingURL ?? requestedNavigationURL ?? currentURL
        if let failedNavigationURL {
            currentURL = failedNavigationURL
            lastURLString = failedNavigationURL.absoluteString
        }
        errorMessage = message
        isLoading = false
        showSnapshotWhileRestoring = false
        if allowsOfflineCopy, let url = failedNavigationURL { tabPage.restore(url) }
        else { tabPage.finishReading() }
        if !tabPage.restoring { takeSnapshot() }
    }

    // MARK: - Snapshot

    // A live, detached WKWebView can keep hasVisibleContent and isLoading == false
    // even though the compositing surface has not reappeared in the new window.
    func prepareTabSwitch() {
        guard let webView, let currentURL, webView.url == currentURL, hasVisibleContent,
              !showSnapshotWhileRestoring, errorMessage == nil, webView.window == nil else { return }
        tabSwitchID = UUID()
    }

    func finishTabSwitch() {
        if tabSwitchID != nil { tabSwitchID = nil }
    }

    func waitForTabPaint(_ id: UUID) async {
        guard tabSwitchID == id else { return }
        defer { if tabSwitchID == id { finishTabSwitch() } }
        guard let web = webView, let url = currentURL else { return }
        var lastAttempt = CACurrentMediaTime()
        let deadline = lastAttempt + 0.8
        BrowserStartupTrace.mark("tab_paint_start")
        // A mounted WebView can already have a committed frame. Probe
        // immediately, keeping the cover while its surface is still blank.
        var firstProbe = true
        // A slow WebKit reply already consumes part or all of the retry
        // interval. Measure from the request and never overlap two probes.
        for interval in [0.0, 0.016, 0.048, 0.096, 0.150, 0.200, 0.240] {
            let delay = min(deadline, lastAttempt + interval) - CACurrentMediaTime()
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            lastAttempt = CACurrentMediaTime()
            guard !Task.isCancelled, tabSwitchID == id, web === webView, web.url == url, currentURL == url,
                  hasVisibleContent, errorMessage == nil, lastAttempt < deadline else { return }
            guard web.window != nil, web.bounds.width > 1, web.bounds.height > 1 else { continue }
            let configuration = WKSnapshotConfiguration()
            var rect = Self.overviewContentRect(in: web)
            // Probe a shallow strip first to avoid capturing the whole
            // surface. Always retry with the full viewport for empty headers.
            if firstProbe { rect.size.height = min(rect.height, 128) }
            configuration.rect = rect
            configuration.snapshotWidth = 40
            configuration.afterScreenUpdates = true
            // Give the reattaching surface a little more time to answer
            // before discarding its frame. Keep the same overall deadline.
            let timeout = min(firstProbe ? 0.22 : 0.14, deadline - lastAttempt)
            firstProbe = false
            let painted: Bool = await withCheckedContinuation { continuation in
                let reply = WebKitReply<UIImage>(timeout: .seconds(timeout)) { image in
                    continuation.resume(returning: image.map(WebPageCaptureService.containsTabContent) == true)
                }
                web.takeSnapshot(with: configuration) { image, _ in reply.finish(image) }
            }
            BrowserStartupTrace.mark("tab_frame", detail: "painted=\(painted)")
            if painted || Task.isCancelled || tabSwitchID != id { return }
        }
    }

    func configureSnapshotPersistence(id: UUID, isPrivate: Bool = UserDefaults.standard.bool(forKey: "is_incognito")) {
        tabPage.bind(to: self, id: id, isPrivate: isPrivate)
        Self.snapshotOwners.add(self)
        snapshotPersistenceID = id.uuidString
        isPrivateBrowserTab = isPrivate
        mediaSession.recordsWebVideoHistory = !isPrivate
    }

    /// Normal tabs use disk and private tabs use compressed memory. Keep the
    /// smaller preview in place when the focused card requests more detail.
    func loadSnapshotIfNeeded(forRestoration: Bool = false, maximumPixelSize: Int = TabSnapshotQuality.fullSize) async {
        if forRestoration, !tabPage.restoring && (!isLoading || hasVisibleContent || errorMessage != nil) { return }
        guard !Task.isCancelled, let id = snapshotPersistenceID,
              snapshot == nil || (snapshotDecodeLimit ?? Int.max) < maximumPixelSize else { return }
        let previous = snapshot
        // A restoration may join a pending carousel read. Let that read
        // supply the cover even when the originating card has disappeared.
        if forRestoration { restoringSnapshotURL = currentURL }
        if isLoadingSnapshot {
            requestedSnapshotSize = max(requestedSnapshotSize, maximumPixelSize)
            return
        }
        requestedSnapshotSize = maximumPixelSize
        isLoadingSnapshot = true
        let request = TabSnapshotReadRequest()
        snapshotReadRequest = request
        defer {
            request.finishRead()
            if snapshotReadRequest === request {
                snapshotReadRequest = nil
                isLoadingSnapshot = false
                restoringSnapshotURL = nil
            }
        }
        let generation = snapshotGeneration
        let url = currentURL
        while true {
            let maximumPixelSize = requestedSnapshotSize
            let revision = snapshotRevision
            let memoryData = memorySnapshotData
            let canReadDisk = allowsSnapshotPersistence
            let image: UIImage? = await withCheckedContinuation { continuation in
                Self.snapshotWriteQueue.async(qos: forRestoration ? .userInitiated : .utility) {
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
            if requestedSnapshotSize > maximumPixelSize, let image,
               max(image.size.width, image.size.height) >= CGFloat(maximumPixelSize) {
                // A tap during a compact read upgrades that same request.
                continue
            }
            isLoadingSnapshot = false
            // A different preview can join this read while its initiating SwiftUI
            // task disappears during a layout switch. The generation owns eviction;
            // cancellation of one view must not discard the shared image read.
            guard snapshot === previous, snapshotPersistenceID == id, currentURL == url,
                  let image else { return }
            snapshot = image
            snapshotDecodeLimit = requestedSnapshotSize
            if let url, restoringSnapshotURL == url, isLoading, !hasVisibleContent, mediaSession.isActive,
               offlinePage == nil {
                showSnapshotWhileRestoring = true
            }
            return
        }
    }

    // SwiftUI may mount a replacement card before removing the old one,
    // e.g. during rotation or a change in layout direction. Only the final
    // departing card can cancel their shared read or evict the preview.
    func showOverviewCard(_ id: UUID) {
        delayedPreviewRelease?.cancel()
        delayedPreviewRelease = nil
        overviewCards.insert(id)
    }

    func hideOverviewCard(_ id: UUID, isActive: Bool, keepForQuickReopen: Bool = false) {
        guard overviewCards.remove(id) != nil, overviewCards.isEmpty,
              tabSwitchID == nil, !showSnapshotWhileRestoring else { return }
        if isActive, webView?.window != nil { return }
        if mediaSession.isActive, restoringSnapshotURL != nil || tabPage.restoring { return }
        // The iPhone deck opens on the previous tab. Reuse just this decoded
        // preview for a quick reopen. Never prolong a private preview or a read.
        if keepForQuickReopen, let snapshot, isPrivateBrowserTab == false {
            let generation = snapshotGeneration
            let revision = snapshotRevision
            delayedPreviewRelease = Task { @MainActor [weak self, weak snapshot] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !Task.isCancelled, let self, self.snapshotGeneration == generation,
                      self.snapshotRevision == revision, let snapshot, self.snapshot === snapshot, self.overviewCards.isEmpty,
                      !self.showSnapshotWhileRestoring, self.tabSwitchID == nil,
                      self.restoringSnapshotURL == nil, !self.tabPage.restoring,
                      self.webView?.window == nil else { return }
                self.releaseSnapshotMemory()
            }
            return
        }
        releaseSnapshotMemory()
    }

    func releaseSnapshotMemory() {
        delayedPreviewRelease?.cancel()
        delayedPreviewRelease = nil
        guard snapshot != nil || isLoadingSnapshot || isCapturingSnapshot else { return }
        snapshotReadRequest?.cancel(); snapshotReadRequest = nil
        restoringSnapshotURL = nil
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

    // Opening, selecting and reopening a tab can happen in a single gesture.
    // Reuse a recent cover only for the exact document and visible page area.
    func refreshOverviewSnapshot(afterScreenUpdates: Bool) {
        guard !isCapturingSnapshot else { return }
        if let webView, hasMatchingSnapshot(in: webView, maximumAge: 0.8) { return }
        takeSnapshot(afterScreenUpdates: afterScreenUpdates)
    }

    private func hasMatchingSnapshot(in webView: WKWebView, maximumAge: TimeInterval = .infinity) -> Bool {
        guard let position = snapshotPosition, position.document == snapshotDocumentGeneration else { return false }
        let scroll = webView.scrollView
        return CACurrentMediaTime() - position.scroll.time < maximumAge &&
            abs(position.scroll.offset.x - scroll.contentOffset.x) < 4 &&
            abs(position.scroll.offset.y - scroll.contentOffset.y) < 4 &&
            abs(position.scroll.scale - scroll.zoomScale) < 0.01 &&
            position.scroll.matchesCrop(in: webView)
    }

    private struct SnapshotScrollPosition {
        let offset: CGPoint
        let scale: CGFloat
        let rect: CGRect
        let time: TimeInterval

        @MainActor
        init(_ webView: WKWebView) {
            offset = webView.scrollView.contentOffset
            scale = webView.scrollView.zoomScale
            rect = WebViewModel.overviewContentRect(in: webView)
            time = CACurrentMediaTime()
        }

        @MainActor
        func matchesCrop(in webView: WKWebView) -> Bool {
            let current = WebViewModel.overviewContentRect(in: webView)
            return abs(current.minY - rect.minY) < 1 && TabSnapshotQuality.matches(current.size, rect.size)
        }
    }

    /// Return only the portion of the live page represented by this bitmap.
    func matchingOverviewRect(in webView: WKWebView) -> CGRect? {
        guard self.webView === webView, webView.url == currentURL, hasVisibleContent,
              !showSnapshotWhileRestoring, errorMessage == nil, hasMatchingSnapshot(in: webView) else { return nil }
        return Self.overviewContentRect(in: webView)
    }

    static func overviewContentRect(in webView: WKWebView) -> CGRect {
        let coordinator = webView.navigationDelegate as? WebViewRepresentable.Coordinator
        return TabSnapshotQuality.contentRect(bounds: webView.bounds,
            topInset: coordinator?.snapshotTopInset ?? 0, offsetY: webView.scrollView.contentOffset.y,
            coveredTop: coordinator?.snapshotCoveredTop ?? 0)
    }

    func webViewViewportDidChange(_ webView: WKWebView) {
        guard self.webView === webView, UIDevice.current.userInterfaceIdiom == .pad else { return }
        scheduleSnapshotCapture()
    }

    /// Only visible cards decode cached images. Existing foreground content can
    /// refresh after rotation without activating or reloading suspended tabs.
    func prepareOverviewSnapshot(viewport: CGSize, maximumPixelSize: Int = 2048) async {
        await loadSnapshotIfNeeded(maximumPixelSize: maximumPixelSize)
        // A layout change can join another card's read. Do not show a cache
        // miss until that request has actually finished.
        if snapshot == nil, let pending = snapshotReadRequest {
            await pending.waitForRead()
        }
        guard UIDevice.current.userInterfaceIdiom == .pad, !Task.isCancelled else { return }
        overviewSnapshotViewport = viewport
        guard errorMessage != nil || webView?.window != nil else { return }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        guard !Task.isCancelled else { return }
        let actual = webView?.window != nil && errorMessage == nil
            ? webView.map { Self.overviewContentRect(in: $0).size } : viewport
        guard let actual, actual.width > 1, actual.height > 1 else { return }
        let scale = webView?.window?.screen.scale ?? UIScreen.main.scale
        if TabSnapshotQuality.needsRefresh(snapshot, viewport: actual, displayScale: scale, isPad: true,
                                          maximumPixelSize: maximumPixelSize) {
            await captureSnapshot(afterScreenUpdates: true)
        }
    }

    func scheduleSnapshotCapture(afterScreenUpdates: Bool = false) {
        cancelScheduledSnapshot()
        let document = snapshotDocumentGeneration
        let url = currentURL
        scheduledSnapshotTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self, self.snapshotDocumentGeneration == document, self.currentURL == url else { return }
            self.scheduledSnapshotTask = nil
            let generation = self.snapshotGeneration
            self.takeSnapshot(afterScreenUpdates: afterScreenUpdates) { [weak self] in
                // One bounded retry for a first paint or a refresh control still settling.
                guard !afterScreenUpdates, let self, self.hasVisibleContent,
                      self.snapshotGeneration == generation, self.snapshotDocumentGeneration == document,
                      self.currentURL == url, self.scheduledSnapshotTask == nil,
                      self.webView?.window != nil, self.snapshotPosition?.document != document else { return }
                self.scheduleSnapshotCapture(afterScreenUpdates: true)
            }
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
        if tabPage.restoring && (offlinePage != nil || errorMessage != nil) {
            finishSnapshotCapture()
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
            saveCapturedSnapshot(image, from: webView, generation: snapshotGeneration, error: errorMessage, viewport: size)
            return
        }
        guard let webView, webView.window != nil, webView.bounds.width > 1, webView.bounds.height > 1,
              currentURL != nil, webView.url == currentURL, !showSnapshotWhileRestoring,
              webView.scrollView.refreshControl?.isRefreshing != true,
              !webView.isLoading || !hasMatchingSnapshot(in: webView),
              hasVisibleContent || (!hasInstalledWebViewScripts && !webView.isLoading) else {
            finishSnapshotCapture()
            return
        }
        let scroll = webView.scrollView
        let topInset = (webView.navigationDelegate as? WebViewRepresentable.Coordinator)?.snapshotTopInset ?? 0
        guard scroll.contentOffset.y >= -max(scroll.adjustedContentInset.top, topInset) - 1 else {
            finishSnapshotCapture()
            return
        }
        isCapturingSnapshot = true
        let config = WKSnapshotConfiguration()
        let generation = snapshotGeneration
        let documentGeneration = snapshotDocumentGeneration
        let cacheRevision = snapshotCacheRevision
        let pageURL = currentURL
        let persistenceID = snapshotPersistenceID
        let viewport = webView.bounds.size
        let scrollPosition = SnapshotScrollPosition(webView)
        config.rect = scrollPosition.rect
        config.snapshotWidth = NSNumber(value: Double(TabSnapshotQuality.captureWidth(viewport: config.rect.size,
            isPad: UIDevice.current.userInterfaceIdiom == .pad)))
        config.afterScreenUpdates = afterScreenUpdates
        let reply = WebKitReply<UIImage> { [weak self, weak webView] image in
            Task { @MainActor in
                guard let self else { return }
                guard let webView, self.webView === webView,
                      self.snapshotDocumentGeneration == documentGeneration, self.snapshotCacheRevision == cacheRevision,
                      self.currentURL == pageURL, self.snapshotPersistenceID == persistenceID,
                      self.errorMessage == nil else {
                    self.finishSnapshotCapture(); return
                }
                // The header can appear or collapse while WebKit is painting
                // without changing the outer view size. Drop that stale crop.
                guard TabSnapshotQuality.matches(viewport, webView.bounds.size),
                      webView.window == nil || scrollPosition.matchesCrop(in: webView) else {
                    self.snapshotNeedsRefresh = true; self.snapshotWaitsForScreenUpdates = true
                    self.finishSnapshotCapture(); return
                }
                self.saveCapturedSnapshot(image, from: webView, generation: generation, error: nil,
                                          viewport: viewport, scrollPosition: scrollPosition)
            }
        }
        // Request pixels synchronously, before switching detaches this WebView.
        webView.takeSnapshot(with: config) { image, _ in reply.finish(image) }
    }

    private func saveCapturedSnapshot(_ image: UIImage?, from webView: WKWebView?, generation: UUID,
                                      error: String?, viewport: CGSize,
                                      scrollPosition: SnapshotScrollPosition? = nil, allowsViewFallback: Bool = true) {
        let document = snapshotDocumentGeneration
        let cacheRevision = snapshotCacheRevision
        let url = currentURL
        let id = snapshotPersistenceID
        let canPersist = allowsSnapshotPersistence && (webView?.configuration.websiteDataStore.isPersistent ?? true)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        Task { @MainActor [weak self, weak webView] in
            let result = await withCheckedContinuation { continuation in
                Self.snapshotWriteQueue.async {
                    continuation.resume(returning: image.flatMap { Self.renderPreview($0, isPad: isPad) })
                }
            }
            guard let self else { return }
            guard self.webView === webView, self.snapshotDocumentGeneration == document,
                  self.snapshotCacheRevision == cacheRevision, self.currentURL == url,
                  self.snapshotPersistenceID == id, self.errorMessage == error else {
                self.finishSnapshotCapture(); return
            }
            if let webView, !TabSnapshotQuality.matches(viewport, webView.bounds.size)
                || (webView.window != nil && scrollPosition?.matchesCrop(in: webView) == false) {
                self.snapshotNeedsRefresh = true; self.snapshotWaitsForScreenUpdates = true
                self.finishSnapshotCapture(); return
            }
            guard let (preview, data) = result else {
                // WebKit can return an empty surface as a successful capture.
                // Keep the last good preview and try the attached view once.
                if allowsViewFallback, error == nil, let webView, webView.url == url,
                   webView.scrollView.refreshControl?.isRefreshing != true,
                   let fallback = WebPageCaptureService.drawVisibleRect(Self.overviewContentRect(in: webView), from: webView) {
                    self.saveCapturedSnapshot(fallback, from: webView, generation: generation,
                                              error: nil, viewport: viewport,
                                              scrollPosition: SnapshotScrollPosition(webView), allowsViewFallback: false)
                    return
                }
                self.finishSnapshotCapture()
                return
            }
            if !canPersist { self.memorySnapshotData = data }
            if self.snapshotGeneration == generation {
                // Reuse the bitmap produced off-main instead of decoding the
                // just-encoded JPEG on the card's first display.
                self.snapshot = preview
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
        delayedPreviewRelease?.cancel()
        delayedPreviewRelease = nil
        Self.snapshotOwners.remove(self)
        privateWebsiteDataStore = nil
        snapshotReadRequest?.cancel(); snapshotReadRequest = nil
        restoringSnapshotURL = nil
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
        delayedPreviewRelease?.cancel()
        delayedPreviewRelease = nil
        snapshotReadRequest?.cancel(); snapshotReadRequest = nil
        restoringSnapshotURL = nil
        cancelScheduledSnapshot()
        snapshotGeneration = UUID()
        // Clearing previews must not change the identity of the live page
        // used by offline capture, PDF export and page screenshots.
        snapshotCacheRevision &+= 1
        snapshotRevision &+= 1
        snapshotNeedsRefresh = false
        isLoadingSnapshot = false
        memorySnapshotData = nil
        if snapshot != nil { snapshot = nil }
        if showSnapshotWhileRestoring { showSnapshotWhileRestoring = false }
        historyTransition.clearSnapshots()
        finishHistoryPreview()
    }

    static func deleteAllPersistedSnapshotsAndWait() async {
        deleteAllPersistedSnapshots()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            snapshotWriteQueue.async { continuation.resume() }
        }
    }

    static func deleteAllPersistedSnapshots() {
        for model in snapshotOwners.allObjects { model.clearSnapshotCache() }
        snapshotWriteQueue.async {
            try? FileManager.default.removeItem(at: snapshotDirectory)
            try? FileManager.default.removeItem(at: legacySnapshotDirectory)
        }
    }

    private func persistSnapshot(_ data: Data, id: String) {
        Self.snapshotWriteQueue.async {
            let url = Self.snapshotURL(id: id)
            // Compare on the same queue as deletion and cache clearing. A
            // missing or externally replaced preview must always be repaired.
            if (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == data.count,
               (try? Data(contentsOf: url, options: .mappedIfSafe)) == data { return }
            Self.prepareSnapshotDirectory()
            try? data.write(to: url, options: .atomic)
        }
    }

    nonisolated private static func prepareSnapshotDirectory() {
        var directory = snapshotDirectory
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        guard (try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) != true else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
    }

    nonisolated private static func renderPreview(_ image: UIImage, isPad: Bool) -> (UIImage, Data)? {
        guard WebPageCaptureService.containsTabContent(image) else { return nil }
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
            }
            guard let data = preview.jpegData(compressionQuality: 0.92) else { return nil }
            return (preview, data)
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
            kCGImageSourceThumbnailMaxPixelSize: min(TabSnapshotQuality.fullSize, max(128, maximumPixelSize))]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: thumbnail)
        return WebPageCaptureService.containsPagePixels(image) ? image : nil
    }

    nonisolated private static func loadSnapshot(id: String, maximumPixelSize: Int) -> UIImage? {
        let url = snapshotURL(id: id)
        if FileManager.default.fileExists(atPath: url.path),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = decodedSnapshot(source: source, maximumPixelSize: maximumPixelSize) { return image }
        let legacy = legacySnapshotURL(id: id)
        guard FileManager.default.fileExists(atPath: legacy.path),
              let source = CGImageSourceCreateWithURL(legacy as CFURL, nil),
              let image = decodedSnapshot(source: source, maximumPixelSize: maximumPixelSize) else { return nil }
        prepareSnapshotDirectory()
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
    @MainActor private var readers: [CheckedContinuation<Void, Never>] = []
    @MainActor func waitForRead() async {
        await withCheckedContinuation { readers.append($0) }
    }
    @MainActor func finishRead() {
        for reader in readers { reader.resume() }
        readers.removeAll()
    }
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

enum TabSnapshotQuality {
    static let fullSize = 2868
    static func contentRect(bounds: CGRect, topInset: CGFloat, offsetY: CGFloat, coveredTop: CGFloat = 0) -> CGRect {
        // A pinned header can still be pushed below browser controls even
        // after the leading scroll space is gone. Both start at the same edge.
        let exposed = min(max(0, topInset), max(0, -offsetY))
        let trim = max(exposed, coveredTop)
        guard trim > 0, trim < bounds.height - 1 else { return bounds }
        return bounds.inset(by: UIEdgeInsets(top: trim, left: 0, bottom: 0, right: 0))
    }

    static func captureWidth(viewport: CGSize, isPad: Bool) -> CGFloat {
        min(isPad ? 720 : 956, max(1, viewport.width))
    }
    static func pixelSize(_ size: CGSize, isPad: Bool) -> CGSize {
        let portrait = isPad ? CGSize(width: 1440, height: 2048) : CGSize(width: 1320, height: CGFloat(fullSize))
        let limit = size.width > size.height ? CGSize(width: portrait.height, height: portrait.width) : portrait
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
