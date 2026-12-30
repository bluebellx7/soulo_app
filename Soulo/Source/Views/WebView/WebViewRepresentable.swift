import AVFoundation
import SwiftUI
import UIKit
import WebKit

enum WebExtensionInstallBrandAssets {
    static let logoDataURL: String = {
        guard let image = UIImage(named: "SouloLogo"),
              let data = image.pngData() else { return "" }
        return "data:image/png;base64,\(data.base64EncodedString())"
    }()
}

@MainActor
private enum BrowserDownloadResumeClaims {
    private static var ids = Set<UUID>()
    static func claim(_ id: UUID) -> Bool { ids.insert(id).inserted }
    static func release(_ id: UUID) { ids.remove(id) }
}

enum WebNavigationErrorClassifier {
    static func isMediaHandoff(_ error: Error) -> Bool {
        let value = error as NSError
        // WebKit API::Error::Plugin::PlugInWillHandleLoad: its native media
        // document takes over the response; this is not a transport failure.
        return [WKError.errorDomain, "WebKitErrorDomain", "WKErrorDomain"].contains(value.domain)
            && value.code == 204
    }

    static func isExpectedInterruption(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return true
        }

        let webKitDomains: Set<String> = [WKError.errorDomain, "WebKitErrorDomain", "WKErrorDomain"]
        // WebKit's long-standing policy-change interruption code is 102. Some
        // SDK overlays do not expose a named Swift enum case for it.
        return (webKitDomains.contains(nsError.domain) && nsError.code == 102) || isMediaHandoff(error)
    }
}

enum BaiduSearchVideoNavigation {
    static let playbackIntent = #"""
    card => {
      const media=card?.querySelector('video');
      return {time:Number.isFinite(media?.currentTime)?media.currentTime:0,
        duration:Number.isFinite(media?.duration)?media.duration:0,volume:1,muted:false,playing:true};
    }
    """#
    static func destination(from source: URL, to target: URL) -> URL? {
        guard ["http", "https"].contains(source.scheme?.lowercased() ?? ""),
              ["baidu.com", "www.baidu.com", "m.baidu.com"].contains(source.host?.lowercased() ?? ""),
              source.path == "/s", target.scheme?.lowercased() == "https",
              target.host?.lowercased() == "m.baidu.com", target.path == "/video/page",
              target.absoluteString.utf8.count <= 8192,
              let components = URLComponents(url: target, resolvingAgainstBaseURL: false),
              let id = components.queryItems?.first(where: { $0.name == "nid" })?.value,
              (1...30).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return target
    }

    // Resolve only the search card's title and picture. Its control bar, Soulo
    // overlays and native video controls retain their own click behavior.
    static let resolver = #"""
    (sourceURL, path) => {
      try {
        const source = new URL(sourceURL);
        if (!['http:', 'https:'].includes(source.protocol)
            || !['baidu.com','www.baidu.com','m.baidu.com'].includes(source.hostname)
            || source.pathname !== '/s') return null;
        if (path.some(node => node instanceof HTMLVideoElement && node.controls)) return null;
        const controls = 'a,button,input,select,textarea,[role=button],[role=slider],[contenteditable=true],[data-soulo-video-rotate],[data-soulo-hold-speed],#soulo-episode-dock,.cos-rich-video-player-controls-icon-container,.cos-rich-video-player-controls-btn-group,.cos-rich-video-player-progress,.cos-rich-video-player-progress-mount';
        if (path.some(node => node instanceof Element && node.matches(controls))) return null;
        const player = path.find(node => node instanceof Element && node.matches('.cos-rich-video-player,[data-module="top_title"]'));
        const card = player?.closest('.c-result[tpl="vid_recommend"],.c-result[srcid="vid_recommend"]');
        const link = player?.closest('article[rl-link-data-url]');
        if (!card || !link || !card.contains(link)) return null;
        const target = new URL(link.getAttribute('rl-link-data-url'), source);
        if (target.href.length > 8192 || target.protocol !== 'https:' || target.hostname !== 'm.baidu.com'
            || target.pathname !== '/video/page' || !/^\d{1,30}$/.test(target.searchParams.get('nid') || '')) return null;
        return target.href;
      } catch (_) { return null; }
    }
    """#
}

enum BrowserNavigationGesture {
    static let world = WKContentWorld.world(name: "SouloNavigationGesture")
    static let handler = "souloNavigationGesture"

    static let script = """
    (() => {
      if (window.__souloNavigationGestureInstalled) return;
      window.__souloNavigationGestureInstalled = true;
      function interacted(event) {
        if (!event.isTrusted) return;
        if (event.type === 'keydown' && !['Enter', ' '].includes(event.key)) return;
        const path = event.composedPath?.() || [event.target];
        const anchor = path.find(node => node instanceof Element && node.matches('a[href],area[href]'));
        const form = path.find(node => node instanceof HTMLFormElement)
          || path.find(node => node instanceof HTMLElement && node.form instanceof HTMLFormElement)?.form;
        const destinations = [];
        function record(value) {
          if (typeof value !== 'string' || !value.trim() || value.length > 8192) return false;
          try {
            const url = new URL(value, document.baseURI);
            if (!/^https?:$/.test(url.protocol)) return false;
            if (!destinations.includes(url.href)) destinations.push(url.href);
            return true;
          } catch (_) { return false; }
        }
        // Read generic link metadata without rewriting hrefs or invoking site
        // handlers. Site click behavior remains entirely inside WebKit.
        for (const node of path.slice(0, 24)) {
          if (!(node instanceof Element) || node === document.body || node === document.documentElement) continue;
          for (const name of ['href', 'data-href', 'data-url', 'data-sf-href', 'data-landurl', 'rl-link-href', 'rl-link-data-url', 'mu']) {
            record(node.getAttribute(name));
          }
          const log = node.getAttribute('data-log');
          if (log && log.length < 16384) {
            try { const data = JSON.parse(log); if (!record(data.mu)) record(data.url); } catch (_) {}
          }
        }
        const action = path.find(node => node instanceof Element && node.hasAttribute('formaction'));
        if (form) record(action?.getAttribute('formaction') || form.action);
        const target = (anchor?.getAttribute('target') || document.querySelector('base[target]')?.getAttribute('target') || '').toLowerCase();
        const ordinaryLink = !!anchor && !(anchor.getAttribute('rel') || '').toLowerCase().split(/\\s+/).includes('opener') && !anchor.hasAttribute('download');
        const newTab = ordinaryLink && target === '_blank';
        const linkURL = ordinaryLink && ['', '_self', '_top', '_parent', '_blank'].includes(target)
          && destinations.includes(anchor.href) ? anchor.href : null;
        const activation = event.type === 'click' || (event.type === 'keydown' && !event.repeat);
        window.webkit.messageHandlers.souloNavigationGesture.postMessage({destinations: destinations.slice(0, 16), form: !!form, newTab, linkURL, activation, event:event.type});
      }
      window.addEventListener(typeof PointerEvent === 'function' ? 'pointerdown' : 'touchstart',
        interacted, {capture:true,passive:true});
      window.addEventListener('click', interacted, {capture:true,passive:true});
      window.addEventListener('keydown', interacted, {capture:true,passive:true});
    })();
    """
}

enum BrowserDirectMediaPolicy {
    static func isVideoDocument(_ response: URLResponse) -> Bool {
        guard ["http", "https"].contains(response.url?.scheme?.lowercased() ?? ""),
              response.mimeType?.lowercased().hasPrefix("video/") == true else { return false }
        return (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? true
    }
    static func audioResource(for response: URLResponse) -> WebMediaResource? {
        guard let url = response.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let mime = response.mimeType?.lowercased(), mime.hasPrefix("audio/"), !mime.contains("mpegurl"),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { return nil }
        return WebMediaResource(kind: .audio, url: url, title: url.lastPathComponent, posterURL: nil)
    }

    static func hlsAdResource(for response: URLResponse) -> WebMediaResource? {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let url = response.url, HLSAdTimeline.canInspect(url),
              let mime = response.mimeType?.lowercased(),
              ["application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl"].contains(mime)
        else { return nil }
        return WebMediaResource(kind: .video, url: url, title: url.lastPathComponent, posterURL: nil, delivery: .hls)
    }
}

enum WebMediaCapturePermissionPolicy {
    /// Web media capture is allowed to reach WebKit's site permission prompt
    /// only from secure origins. Soulo never grants camera or microphone
    /// access on a site's behalf.
    static func decision(forScheme scheme: String?) -> WKPermissionDecision {
        scheme?.lowercased() == "https" ? .prompt : .deny
    }
}

enum WebMotionPermissionPolicy {
    static func decision(forScheme scheme: String?) -> WKPermissionDecision {
        scheme?.lowercased() == "https" ? .prompt : .deny
    }
}

enum BrowserDownloadPolicy {
    private static let downloadableMIMEPrefixes = [
        "application/pdf",
        "application/zip",
        "application/x-zip-compressed",
        "application/x-chrome-extension",
        "application/x-xpinstall",
        "application/x-bittorrent",
        "application/octet-stream",
        "application/msword",
        "application/vnd.openxmlformats-officedocument",
        "application/x-tar",
        "application/gzip",
        "text/csv",
    ]

    static func shouldDownloadNavigationAction(
        requestedByPage: Bool,
        nativeRequest: Bool
    ) -> Bool {
        requestedByPage && !nativeRequest
    }

    static func shouldDownload(
        requestedByPage: Bool = false,
        canShowMIMEType: Bool = true,
        mimeType: String? = nil,
        contentDisposition: String? = nil,
        responseURL: URL? = nil
    ) -> Bool {
        if requestedByPage {
            return true
        }

        if contentDisposition?.lowercased().contains("attachment") == true {
            return true
        }

        let normalizedMIMEType = mimeType?.lowercased() ?? ""
        // A web page remains a navigation even if WebKit temporarily reports
        // that it cannot display the response while a process is starting.
        if normalizedMIMEType.hasPrefix("text/html")
            || normalizedMIMEType.hasPrefix("application/xhtml+xml") {
            return false
        }
        // Install package URLs are downloaded only after seeing a non-page
        // response. A site may use one of these paths for an HTML landing page.
        if responseURL.map(BrowserExtensionInstallCandidate.recognizedDownloadURL) == true {
            return true
        }
        if !canShowMIMEType { return true }
        return downloadableMIMEPrefixes.contains { normalizedMIMEType.hasPrefix($0) }
    }
}

enum AccessibilityPlatformPagingDirection {
    case previous
    case next
}

enum WebAccessibilityPaging {
    enum VerticalDirection {
        case backward
        case forward
    }

    static func targetOffset(
        current: CGFloat,
        minimum: CGFloat,
        maximum: CGFloat,
        viewportHeight: CGFloat,
        direction: VerticalDirection
    ) -> CGFloat? {
        guard maximum > minimum, viewportHeight > 1 else { return nil }
        let distance = max(viewportHeight * 0.82, 1)
        let proposed = current + (direction == .forward ? distance : -distance)
        let target = min(max(proposed, minimum), maximum)
        guard abs(target - current) > 1 else { return nil }
        return target
    }

    static func pagePosition(
        offset: CGFloat,
        minimum: CGFloat,
        maximum: CGFloat,
        viewportHeight: CGFloat
    ) -> (current: Int, total: Int) {
        let distance = max(viewportHeight * 0.82, 1)
        let scrollableDistance = max(maximum - minimum, 0)
        let total = max(Int(ceil(scrollableDistance / distance)) + 1, 1)
        let progress = min(max(offset - minimum, 0), scrollableDistance)
        let current = min(max(Int(round(progress / distance)) + 1, 1), total)
        return (current, total)
    }
}

@MainActor
final class UserScriptTabStore {
    static let shared = UserScriptTabStore()

    private var values: [UUID: [String: String]] = [:]

    func save(_ encodedValue: String, scriptID: UUID, tabID: String) throws {
        guard encodedValue.utf8.count <= BrowserExtensionService.maximumStoredValueSize,
              let data = encodedValue.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data)) != nil else {
            throw BrowserExtensionError.invalidStorageValue
        }
        let otherSize = (values[scriptID] ?? [:]).filter { $0.key != tabID }.values.reduce(0) { $0 + $1.utf8.count }
        guard otherSize + encodedValue.utf8.count <= BrowserExtensionService.maximumStoredValuesSize else {
            throw BrowserExtensionError.invalidStorageValue
        }
        values[scriptID, default: [:]][tabID] = encodedValue
    }

    func remove(scriptID: UUID) { values[scriptID] = nil }

    func remove(tabID: String) {
        for id in Array(values.keys) {
            values[id]?[tabID] = nil
            if values[id]?.isEmpty == true { values[id] = nil }
        }
    }

    func value(scriptID: UUID, tabID: String) -> Any {
        decode(values[scriptID]?[tabID]) ?? [:]
    }

    func allValues(scriptID: UUID) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: (values[scriptID] ?? [:]).compactMap { key, value in
            decode(value).map { (key, $0) }
        })
    }

    private func decode(_ encodedValue: String?) -> Any? {
        guard let encodedValue,
              let data = encodedValue.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}

/// WKWebView already exposes semantic HTML to VoiceOver. This subclass adds
/// deterministic page scrolling and horizontal platform paging when a site or
/// custom browser gesture does not respond to VoiceOver's three-finger swipe.
final class AccessibleWebView: WKWebView {
    // A native safe area pins fixed/sticky content in WebKit's scrolling
    // layer without painting a solid header extension over the webpage.
    fileprivate var chromeTopSafeArea: CGFloat?
    fileprivate var usesExplicitViewportInsets = false
    fileprivate var expandedViewportInsets: UIEdgeInsets = .zero {
        didSet {
            if oldValue != expandedViewportInsets { applyViewportRange() }
        }
    }

    private func applyViewportRange() {
        // A range leaving no drawable area raises a WebKit exception. A
        // transition can briefly provide a zero or thumbnail-sized frame.
        guard #available(iOS 26.0, *), bounds.width > 1, bounds.height > 1,
              frame.width > 1, frame.height > 1 else { return }
        var maximum = expandedViewportInsets
        if maximum.top + maximum.bottom >= min(bounds.height, frame.height) { maximum = .zero }
        guard maximumViewportInset != maximum else { return }
        setMinimumViewportInset(.zero, maximumViewportInset: maximum)
    }

    override var safeAreaInsets: UIEdgeInsets {
        guard let top = chromeTopSafeArea else { return super.safeAreaInsets }
        return UIEdgeInsets(top: top, left: 0, bottom: 0, right: 0)
    }

    var activePageDownloadIDs = Set<UUID>() {
        didSet {
            if activePageDownloadIDs.isEmpty, !oldValue.isEmpty { onPageDownloadsFinished?() }
        }
    }
    var onPageDownloadsFinished: (() -> Void)?
    private var nativeNavigationRequests: [URL: TimeInterval] = [:]
    private var initialRevealMask: CALayer?
    private var isRevealingInitialContent = false
    var onViewportSizeChange: ((CGSize) -> Void)?
    private var lastViewportSize: CGSize = .zero

    func revealRestoredDocument() {
        // Normal history traversals and transitions still in progress stay
        // entirely under WebKit's control.
        guard isLoading, allowsBackForwardNavigationGestures,
              window != nil, isUserInteractionEnabled, fullscreenState == .notInFullscreen,
              scrollView.superview === self, !scrollView.isHidden else { return }
        // WebKit can keep the swipe image above a live document while a subframe
        // is loading. Only cross an adjacent passive bitmap covering this exact
        // viewport. Leave the animation, other overlays and cleanup to WebKit.
        let views = subviews
        guard let index = views.firstIndex(of: scrollView), index + 1 < views.count else { return }
        let cover = views[index + 1]
        guard !cover.isUserInteractionEnabled, !cover.isHidden, cover.layer.contents != nil,
              cover.frame == scrollView.frame, cover.layer.zPosition == scrollView.layer.zPosition else { return }
        insertSubview(scrollView, aboveSubview: cover)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if window != nil, bounds.width > 1, bounds.height > 1,
           !TabSnapshotQuality.matches(lastViewportSize, bounds.size) {
            lastViewportSize = bounds.size
            applyViewportRange()
            onViewportSizeChange?(bounds.size)
        }
        guard let initialRevealMask else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        initialRevealMask.frame = bounds
        CATransaction.commit()
    }

    func prepareInitialContentReveal() {
        guard initialRevealMask == nil else { return }
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.frame = bounds
        mask.opacity = 0
        initialRevealMask = mask
        layer.mask = mask
    }

    func revealInitialContent() {
        guard let mask = initialRevealMask, !isRevealingInitialContent else { return }
        // WebKit has already painted. Reveal those pixels without another fade.
        if layer.mask === mask { layer.mask = nil }
        initialRevealMask = nil
        isRevealingInitialContent = false
    }

    private func recordNativeNavigation(to url: URL?) {
        let now = ProcessInfo.processInfo.systemUptime
        nativeNavigationRequests = nativeNavigationRequests.filter { now - $0.value < 5 }
        if let url { nativeNavigationRequests[url] = now }
    }

    override func load(_ request: URLRequest) -> WKNavigation? {
        recordNativeNavigation(to: request.url)
        return super.load(request)
    }

    override func loadHTMLString(_ string: String, baseURL: URL?) -> WKNavigation? {
        recordNativeNavigation(to: baseURL ?? URL(string: "about:blank"))
        return super.loadHTMLString(string, baseURL: baseURL)
    }

    override func loadFileURL(_ URL: URL, allowingReadAccessTo readAccessURL: URL) -> WKNavigation? {
        recordNativeNavigation(to: URL)
        return super.loadFileURL(URL, allowingReadAccessTo: readAccessURL)
    }

    func consumeNativeNavigation(to url: URL) -> Bool {
        guard let time = nativeNavigationRequests.removeValue(forKey: url) else { return false }
        return ProcessInfo.processInfo.systemUptime - time < 5
    }

    var selectionPageActions: (() -> [WebContextMenuAction])?

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        SelectionWebSearch.replace(in: builder) { [weak self] in
            if let self { SelectionWebSearch.search(in: self) }
        }
        guard builder.system === UIMenuSystem.context,
              let actions = selectionPageActions?(), !actions.isEmpty else { return }
        // Keep the system's Copy, Look Up and Translate in the same menu.
        // Some WebKit contexts have no standardEdit group at all.
        let tools = Self.selectionTools(actions)
        if let editing = builder.menu(for: .standardEdit) {
            let rows = editing.replacingChildren(editing.children + tools)
            rows.preferredElementSize = .large
            builder.replace(menu: .standardEdit, with: rows)
        } else {
            builder.insertChild(UIMenu(title: "", options: .displayInline, children: tools), atStartOfMenu: .root)
        }
    }

    static func selectionTools(_ actions: [WebContextMenuAction]) -> [UIAction] {
        // Screen Text stays next to Copy, even on a narrow phone.
        actions.reversed().map { action in
            UIAction(title: action.title, image: UIImage(systemName: action.symbol),
                     identifier: .init("soulo.pageSelection." + action.symbol)) { _ in action.perform() }
        }
    }

    var onAccessibilityPlatformPage: ((AccessibilityPlatformPagingDirection) -> Bool)?

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard UIAccessibility.isVoiceOverRunning else {
            return super.accessibilityScroll(direction)
        }

        switch direction {
        case .left:
            let pagingDirection: AccessibilityPlatformPagingDirection =
                effectiveUserInterfaceLayoutDirection == .rightToLeft ? .previous : .next
            return onAccessibilityPlatformPage?(pagingDirection) ?? false
        case .right:
            let pagingDirection: AccessibilityPlatformPagingDirection =
                effectiveUserInterfaceLayoutDirection == .rightToLeft ? .next : .previous
            return onAccessibilityPlatformPage?(pagingDirection) ?? false
        case .next:
            return onAccessibilityPlatformPage?(.next) ?? false
        case .previous:
            return onAccessibilityPlatformPage?(.previous) ?? false
        case .up:
            return scrollVertically(.forward)
        case .down:
            return scrollVertically(.backward)
        @unknown default:
            return super.accessibilityScroll(direction)
        }
    }

    private func scrollVertically(_ direction: WebAccessibilityPaging.VerticalDirection) -> Bool {
        let scrollView = scrollView
        let minimum = -scrollView.adjustedContentInset.top
        let maximum = max(
            minimum,
            scrollView.contentSize.height
                - scrollView.bounds.height
                + scrollView.adjustedContentInset.bottom
        )

        guard let target = WebAccessibilityPaging.targetOffset(
            current: scrollView.contentOffset.y,
            minimum: minimum,
            maximum: maximum,
            viewportHeight: scrollView.bounds.height,
            direction: direction
        ) else {
            let key = direction == .forward
                ? "accessibility_page_bottom"
                : "accessibility_page_top"
            AppAccessibility.announce(LanguageManager.shared.localizedString(key))
            return true
        }

        scrollView.setContentOffset(
            CGPoint(x: scrollView.contentOffset.x, y: target),
            animated: true
        )
        let position = WebAccessibilityPaging.pagePosition(
            offset: target,
            minimum: minimum,
            maximum: maximum,
            viewportHeight: scrollView.bounds.height
        )
        AppAccessibility.announce(
            AppAccessibility.formatted(
                "accessibility_page_position",
                position.current,
                position.total
            ),
            after: 0.3
        )
        return true
    }
}

// MARK: - WebViewRepresentable

struct AdBlockScriptConfiguration: Hashable, Sendable {
    let allowlistedHosts: [String]
    let rulesSignature: String
    let nativeCosmeticFiltering: Bool
    let includesCurrentDocumentFallback: Bool
}

struct PreparedAdBlockScript: Sendable {
    let configuration: AdBlockScriptConfiguration
    let source: String
    let fallbackSource: String?
}

/// Keep initial rule decoding outside UIKit's synchronous view construction.
/// The first request still waits for its document-start protection script.
struct AdBlockPreparedWebView: View {
    @ObservedObject var viewModel: WebViewModel
    var needsWebView = true
    var onAccessibilityPlatformPage: ((AccessibilityPlatformPagingDirection) -> Bool)?
    var obscuredTopInset: CGFloat = 0
    var reservedTopInset: CGFloat? = nil
    var topLayoutInset: CGFloat = 0
    var obscuredBottomInset: CGFloat = 0
    var laysOutAboveBottomToolbar = false
    var tracksPageEnd = false
    var fixedControlBottomInset: CGFloat = 0
    var usesNativePageViewport = false
    var onFullscreenHandleSwipe: ((CGFloat, CGFloat, CGSize) -> Void)?
    var onPullAction: ((BrowserPullAction) -> Void)?
    var onVideoToolsUsed: ((URL, String?) -> Void)?
    @AppStorage("ad_block_enabled") private var adBlockEnabled = true
    @AppStorage("soulo_ad_block_subscription_rules_version") private var rulesRevision = 0.0
    @ObservedObject private var adBlockSettings = AdBlockSettingsService.shared
    @ObservedObject private var builtInRules = BuiltInAdRuleStore.shared
    @State private var preparedScript: PreparedAdBlockScript?

    var body: some View {
        if needsWebView {
            runtime
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }

    private var runtime: some View {
        let _ = rulesRevision
        let _ = builtInRules.revision
        // A viewport-sized document (including a 100vh player) needs an actual
        // smaller viewport. A content inset would turn the bars into scroll range.
        let fits = reservedTopInset != nil && viewModel.pageFitsViewport
        let top = fits ? obscuredTopInset : 0
        // Let WebKit position fixed controls on a fitted page, keeping the
        // artwork behind the glass without extending the scroll range.
        let bottom = fits && !usesNativePageViewport ? obscuredBottomInset : 0
        let configuration = WebViewRepresentable.adScriptConfiguration(allowlist: adBlockSettings.allowlistedHosts,
            host: viewModel.currentURL?.host,
            includesCurrentDocumentFallback: !viewModel.hasInstalledWebViewScripts && viewModel.webView?.url != nil)
        let needsPreparation = adBlockEnabled && !viewModel.hasInstalledWebViewScripts
            && preparedScript?.configuration != configuration
        return Group {
            if needsPreparation {
                Color.clear.accessibilityHidden(true)
            } else {
                WebViewRepresentable(viewModel: viewModel, onAccessibilityPlatformPage: onAccessibilityPlatformPage,
                    obscuredTopInset: fits ? 0 : obscuredTopInset, reservedTopInset: fits ? nil : reservedTopInset,
                    topLayoutInset: topLayoutInset, obscuredBottomInset: obscuredBottomInset - bottom,
                    viewportPadding: reservedTopInset == nil ? nil : top + bottom,
                    laysOutAboveBottomToolbar: laysOutAboveBottomToolbar || bottom > 0,
                    tracksPageEnd: tracksPageEnd, fixedControlBottomInset: fixedControlBottomInset,
                    usesNativePageViewport: usesNativePageViewport,
                    preparedAdScript: preparedScript,
                    onFullscreenHandleSwipe: onFullscreenHandleSwipe, onPullAction: onPullAction,
                    onVideoToolsUsed: onVideoToolsUsed)
                    .padding(.top, top)
                    .padding(.bottom, bottom)
            }
        }
        .task(id: adBlockEnabled ? configuration : nil) {
            guard adBlockEnabled, !viewModel.hasInstalledWebViewScripts,
                  preparedScript?.configuration != configuration else { return }
            let fallback = configuration.includesCurrentDocumentFallback && configuration.nativeCosmeticFiltering
                ? await WebViewRepresentable.prepareAdHidingScript(allowlist: configuration.allowlistedHosts) : nil
            guard !Task.isCancelled else { return }
            let source = await WebViewRepresentable.prepareAdHidingScript(allowlist: configuration.allowlistedHosts,
                nativeCosmeticFiltering: configuration.nativeCosmeticFiltering, priority: .userInitiated)
            guard !Task.isCancelled else { return }
            preparedScript = PreparedAdBlockScript(configuration: configuration, source: source, fallbackSource: fallback)
        }
    }
}

struct WebViewRepresentable: UIViewRepresentable {
    @AppStorage(AppConstants.StorageKeys.extendPageBackground) private var extendPageBackground = BrowserInitialPreferences.extendPageBackground
    @AppStorage(AppConstants.StorageKeys.freezePageBackgroundOnScroll) private var freezePageBackgroundOnScroll = false
    @AppStorage(BrowserSwipePreferences.enabledKey) private var twoFingerSwipeEnabled = BrowserSwipePreferences.enabledByDefault
    @AppStorage(BrowserPullAction.preferenceKey) private var pullAction = BrowserPullAction.reload
    @AppStorage(BrowserSwipePreferences.noHistoryKey) private var noHistorySwipeAction = BrowserSwipeAction.closeTab.rawValue

    @ObservedObject var viewModel: WebViewModel
    var onAccessibilityPlatformPage: ((AccessibilityPlatformPagingDirection) -> Bool)?
    var obscuredTopInset: CGFloat = 0
    var reservedTopInset: CGFloat? = nil
    var topLayoutInset: CGFloat = 0
    var obscuredBottomInset: CGFloat = 0
    var viewportPadding: CGFloat?
    var laysOutAboveBottomToolbar = false
    var tracksPageEnd = false
    var fixedControlBottomInset: CGFloat = 0
    var usesNativePageViewport = false
    var preparedAdScript: PreparedAdBlockScript?
    var onFullscreenHandleSwipe: ((CGFloat, CGFloat, CGSize) -> Void)?
    var onPullAction: ((BrowserPullAction) -> Void)?
    var onVideoToolsUsed: ((URL, String?) -> Void)?
    @AppStorage("ad_block_enabled") private var adBlockEnabled: Bool = true
    @AppStorage("is_incognito") private var isIncognito: Bool = false
    @AppStorage(VideoPlaybackPreferences.showsToolsKey) private var showsVideoTools = true
    @AppStorage(VideoPlaybackPreferences.preloadKey) private var preloadsVideo = false
    @AppStorage(VideoPlaybackPreferences.showsWebDownloadControlsKey) private var showsVideoDownloadControls = true
    @AppStorage(VideoPlaybackPreferences.holdSpeedKey) private var videoHoldSpeed = 2.0
    @AppStorage(VideoPlaybackPreferences.showsEpisodeDockKey) private var showsEpisodeDock = true
    @AppStorage("privacy_gpc_enabled") private var gpcEnabled = PrivacyFeatureDefaults.gpcEnabled
    @AppStorage("privacy_cookie_banner_enabled")
    private var cookieBannerEnabled = PrivacyFeatureDefaults.cookieBannerHandling
    @ObservedObject private var adBlockSettings = AdBlockSettingsService.shared
    @ObservedObject private var manualAdRules = ManualAdBlockService.shared
    @ObservedObject private var privacyService = PrivacyProtectionService.shared
    @ObservedObject private var webAppearance = WebAppearanceService.shared
    @ObservedObject private var siteOptimizationSettings = SiteOptimizationSettings.shared

    // MARK: - Make View

    // Pre-compiled ad block rules (call preWarm() at app launch)
    private static var cachedAdBlockRules: [WKContentRuleList]?
    private static var cachedAdBlockAllowlistSignature: String?
    private static var compilingAdBlockAllowlistSignature: String?
    private static var installedContentRuleSignatures: [ObjectIdentifier: String] = [:]
    private static let browserContentRules = NSMapTable<WKUserContentController, NSArray>.weakToStrongObjects()
    @MainActor private static var preparingAdScripts: [AdBlockScriptConfiguration: Task<String, Never>] = [:]

    @MainActor fileprivate static func prepareAdHidingScript(allowlist: [String], nativeCosmeticFiltering: Bool = false,
                                                            priority: TaskPriority = .utility) async -> String {
        let allowlist = AdBlockSettingsService.normalizedAllowlistedHosts(allowlist)
        let configuration = AdBlockScriptConfiguration(allowlistedHosts: allowlist,
            rulesSignature: allowlistSignature(for: allowlist), nativeCosmeticFiltering: nativeCosmeticFiltering,
            includesCurrentDocumentFallback: false)
        if let existing = preparingAdScripts[configuration] { return await existing.value }
        let task = Task.detached(priority: priority) {
            AdBlockService.adHidingScript(allowlistedHosts: allowlist, nativeCosmeticFiltering: nativeCosmeticFiltering)
        }
        preparingAdScripts[configuration] = task
        let source = await task.value
        preparingAdScripts.removeValue(forKey: configuration)
        return source
    }

    /// Call once at app launch to pre-compile ad blocking rules
    static func preWarm() {
        Task.detached(priority: .utility) {
            _ = TrackerRadarService.shared
        }

        let defaults = UserDefaults.standard
        guard AdBlockSettingsService.filteringEnabled(in: defaults) else {
            return
        }

        Task(priority: .utility) {
            // Match the exact rule set installed by updateUIView. Omitting
            // the user allowlist makes the first page compile it again.
            let allowlist = AdBlockSettingsService.normalizedAllowlistedHosts(AdBlockSettingsService.shared.allowlistedHosts)
            let signature = allowlistSignature(for: allowlist)
            guard compilingAdBlockAllowlistSignature != signature,
                  cachedAdBlockAllowlistSignature != signature || cachedAdBlockRules == nil else { return }
            compilingAdBlockAllowlistSignature = signature
            cachedAdBlockAllowlistSignature = signature
            cachedAdBlockRules = nil
            _ = await prepareAdHidingScript(allowlist: allowlist)
            _ = await prepareAdHidingScript(allowlist: allowlist, nativeCosmeticFiltering: true)
            let rules = await AdBlockService.compileRuleLists(allowlistedHosts: allowlist)
            // A newer allowlist may have started compiling while this task waited.
            if cachedAdBlockAllowlistSignature == signature,
               signature == allowlistSignature(for: AdBlockSettingsService.shared.allowlistedHosts) {
                cachedAdBlockRules = rules
            }
            if compilingAdBlockAllowlistSignature == signature {
                compilingAdBlockAllowlistSignature = nil
            }
        }
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.onPullAction = onPullAction
        context.coordinator.onVideoToolsUsed = onVideoToolsUsed
        if let existingWebView = viewModel.webView {
            let installInCurrentDocument = !viewModel.hasInstalledWebViewScripts && existingWebView.url != nil
            installRuntimeIfNeeded(on: existingWebView, coordinator: context.coordinator)
            if installInCurrentDocument {
                // A supplied WebView may already contain a document that never
                // received our document-start scripts. Bootstrap it once; normal
                // tab remounts and new navigations keep the lightweight path.
                existingWebView.evaluateCompatibleJavaScript(
                    ManualAdBlockRuntime.configuredScript(enabled: adBlockEnabled,
                        allowlistedHosts: adBlockSettings.allowlistedHosts, rules: manualAdRules.rules),
                    in: nil, in: ManualAdBlockRuntime.world, completionHandler: nil
                )
                if adBlockEnabled {
                    existingWebView.evaluateJavaScript(adHidingSource(
                        allowlistedHosts: AdBlockSettingsService.normalizedAllowlistedHosts(adBlockSettings.allowlistedHosts)
                    ), completionHandler: nil)
                }
            }
            configureWebView(existingWebView, coordinator: context.coordinator)
            context.coordinator.resyncVideoAwake(on: existingWebView)
            if BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled, #available(iOS 18.4, *) {
                NativeWebExtensionRuntime.shared.register(existingWebView)
            }
            return existingWebView
        }

        let webView = makeRuntimeWebView(isIncognito: viewModel.isPrivateBrowserTab ?? isIncognito,
                                         coordinator: context.coordinator)
        configureWebView(webView, coordinator: context.coordinator)
        // The model binds the native extension tab before the first load.
        viewModel.webView = webView

        BrowserStartupTrace.mark("view_attached")

        return webView
    }

    #if DEBUG
    /// Exercise the same configuration, blockers and bridges in live compatibility audits.
    func makeCompatibilityAuditWebView() -> (WKWebView, Coordinator) {
        let coordinator = makeCoordinator()
        let web = makeRuntimeWebView(isIncognito: true, coordinator: coordinator)
        viewModel.webView = web
        configureWebView(web, coordinator: coordinator)
        return (web, coordinator)
    }
    #endif

    private func makeRuntimeWebView(isIncognito: Bool, coordinator: Coordinator) -> WKWebView {
        var ruleSignature: String?
        let webView = BrowserWebViewPool.shared.makeWebView(isIncognito: isIncognito, for: viewModel.currentURL,
                                                            privateDataStore: viewModel.privateWebsiteDataStore) { controller in
            BrowserStartupTrace.mark("runtime_start")
            ruleSignature = installRuntimeIfNeeded(in: controller, coordinator: coordinator)
            BrowserStartupTrace.mark("runtime_end")
        }
        if let ruleSignature { Self.installedContentRuleSignatures[ObjectIdentifier(webView)] = ruleSignature }
        return webView
    }

    private func installRuntimeIfNeeded(on webView: WKWebView, coordinator: Coordinator) {
        // A replacement can mount before SwiftUI dismantles the previous wrapper.
        if webView.navigationDelegate !== coordinator { Self.detachBrowserScrollHandling(from: webView) }
        if let signature = installRuntimeIfNeeded(in: webView.configuration.userContentController, coordinator: coordinator) {
            Self.installedContentRuleSignatures[ObjectIdentifier(webView)] = signature
        }
    }

    private func installRuntimeIfNeeded(in contentController: WKUserContentController, coordinator: Coordinator) -> String? {
        // Streaming transfers continue inside the retained page even when SwiftUI
        // temporarily dismantles this wrapper. Keep their page-world bridge alive
        // for the lifetime of that WKWebView instead of tying it to the wrapper.
        if !Self.streamingControllers.contains(contentController) {
            contentController.addScriptMessageHandler(
                StreamingMediaDownloadService.shared, contentWorld: .page,
                name: StreamingMediaDownloadService.messageHandlerName)
            Self.streamingControllers.add(contentController)
        }
        viewModel.isStreamingDownloadHandlerInstalled = true

        // A rapid A → B → A switch can mount the replacement first. Rebind just
        // our named bridges, including the isolated worlds, to the new owner.
        Self.bindRuntimeHandlers(on: contentController, to: coordinator, incognito: isIncognito)
        viewModel.isWebViewRuntimeInstalled = true
        // Warm tab remounts only reconnect delegates. Keep scripts, their bridge
        // identity and compiled filters attached to the retained page.
        guard !viewModel.hasInstalledWebViewScripts else { return nil }
        viewModel.hasInstalledWebViewScripts = true
        contentController.addUserScript(WKUserScript(source: WebPageEdgeRuntime.script(enabled: extendPageBackground), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebPageEdgeRuntime.world))
        if #available(iOS 26.0, *) {
            contentController.addUserScript(WKUserScript(source: WebPageViewportShellRuntime.script,
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebPageEdgeRuntime.world))
        } else if UIDevice.current.userInterfaceIdiom == .pad {
            contentController.addUserScript(WKUserScript(source: WebPageFixedControlsRuntime.script,
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebPageEdgeRuntime.world))
        }
        if #available(iOS 18.4, *), !isIncognito,
           let script = NativeWebExtensionRuntime.shared.externalMessagingCompatibilityScript {
            contentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
        contentController.addUserScript(WKUserScript(source: """
            if (location.origin === 'https://soulo.dkluge.com' && location.pathname === '/custom-market.html') {
                window.souloCanAddSearchPlatform = true;
            }
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        viewModel.mediaSession.install(on: contentController)
        contentController.addUserScript(WKUserScript(source: WebViewScripts.clipboardProtection,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        contentController.addUserScript(WKUserScript(source: WebViewScripts.pageContentReady,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        contentController.addUserScript(WKUserScript(source: WebViewScripts.nestedPageScroll,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        if #available(iOS 26.0, *) {
            contentController.addUserScript(WKUserScript(source: WebPageFixedControlsRuntime.topScript,
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebPageEdgeRuntime.world))
        }
        contentController.addUserScript(WKUserScript(source: WebViewScripts.desktopViewport,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        contentController.addUserScript(WKUserScript(source: WebViewScripts.bingAppPromptSuppression,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))

        contentController.addUserScript(WKUserScript(source: WebViewScripts.textSelection,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        contentController.addUserScript(WKUserScript(source: BrowserNavigationGesture.script,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: BrowserNavigationGesture.world))
        contentController.addUserScript(WKUserScript(
            source: WebEpisodeRuntime.configuredScript(enabled: true), injectionTime: .atDocumentStart,
            forMainFrameOnly: true, in: WebEpisodeRuntime.world
        ))
        contentController.addUserScript(WKUserScript(
            source: WebVideoOrientationRuntime.script(), injectionTime: .atDocumentEnd,
            forMainFrameOnly: false, in: WebVideoOrientationRuntime.world
        ))
        contentController.addUserScript(WKUserScript(
            source: ManualAdBlockRuntime.configuredScript(enabled: adBlockEnabled,
                allowlistedHosts: adBlockSettings.allowlistedHosts, rules: manualAdRules.rules),
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: ManualAdBlockRuntime.world
        ))
        viewModel.installedManualAdScriptSignature = Self.manualAdConfigurationSignature(
            enabled: adBlockEnabled, allowlist: adBlockSettings.allowlistedHosts, revision: manualAdRules.revision
        )
        if !isIncognito {
            let service = BrowserExtensionService.shared
            contentController.addUserScript(installBannerScript(.userScriptCatalog))
            for script in service.userScripts where script.isEnabled && script.allowsNormalTabs {
                let injectionTime: WKUserScriptInjectionTime = script.injectionTime == .documentStart
                    ? .atDocumentStart
                    : .atDocumentEnd
                contentController.addUserScript(
                    WKUserScript(
                        source: UserScriptRuntime.wrappedSource(
                            for: script,
                            bridgeToken: coordinator.userScriptBridgeToken
                        ),
                        injectionTime: injectionTime,
                        forMainFrameOnly: true
                    )
                )
            }
            viewModel.installedUserScriptStorageRevisions = service.storageRevisions
        }
        if BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled {
            contentController.addUserScript(installBannerScript(.extensionStore))
        }

        contentController.addUserScript(
            WKUserScript(
                source: WebViewScripts.downloadBridge,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )

        contentController.addUserScript(
            WKUserScript(
                source: WebViewScripts.contextMenuResourceTracking,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false, in: .defaultClient
            )
        )

        contentController.addUserScript(
            WKUserScript(
                source: WebViewScripts.mediaResourceTracking,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        contentController.addUserScript(WKUserScript(
            source: WebViewScripts.mediaFrameRegistration,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false, in: .defaultClient
        ))
        contentController.addUserScript(WKUserScript(
            source: WebViewScripts.videoScreenAwake,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false, in: .defaultClient
        ))

        contentController.addUserScript(
            WKUserScript(
                source: WebViewScripts.accessibilityEnhancements,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )

        let privacySource = WebViewScripts.privacyProtection(
            gpcEnabled: gpcEnabled,
            cookieBannerHandling: cookieBannerEnabled,
            disabledHosts: WebCompatibilityService.protectionBypassHosts(
                adding: privacyService.protectionDisabledHosts
            )
        )
        contentController.addUserScript(
            WKUserScript(
                source: privacySource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        viewModel.installedPrivacyProtectionSource = privacySource

        // The coordinator supplies native menus for links and unlinked images.

        // Ad blocking: inject CSS/JS to hide ad elements.
        let protectionBypassHosts = AdBlockSettingsService.normalizedAllowlistedHosts(adBlockSettings.allowlistedHosts)
        let hostIsAllowlisted = adBlockSettings.isAllowlisted(viewModel.currentURL?.host)
        viewModel.adHidingNeedsBootstrap = hostIsAllowlisted || WebCompatibilityService.isVerificationPageURL(viewModel.currentURL)
        let ruleSignature = Self.allowlistSignature(for: protectionBypassHosts)
        let nativeRules = Self.cachedAdBlockAllowlistSignature == ruleSignature ? Self.cachedAdBlockRules : nil
        let nativeFiltering = adBlockEnabled && !hostIsAllowlisted && nativeRules != nil
        // The script checks each document's host and challenge URL itself.
        // Install it once for subsequent navigations, including tabs that start
        // on an allowlisted site, instead of sending the large payload at commit.
        if adBlockEnabled {
            let adScript = WKUserScript(
                source: adHidingSource(
                    cosmetic: true,
                    allowlistedHosts: protectionBypassHosts,
                    nativeCosmeticFiltering: nativeFiltering
                ),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            contentController.addUserScript(adScript)
        }
        viewModel.lastAdHidingSignature = Self.adHidingConfigurationSignature(
            enabled: adBlockEnabled, cosmetic: true, allowlist: protectionBypassHosts, nativeCosmeticFiltering: nativeFiltering
        )

        // Apply pre-compiled content rules before the first navigation whenever possible.
        if nativeFiltering, let nativeRules {
            Self.setBrowserContentRules(nativeRules, in: contentController)
            return ruleSignature
        }
        return nil
    }

    private func installBannerScript(_ content: WebViewScripts.InstallBannerContent) -> WKUserScript {
        let language = LanguageManager.shared
        return WKUserScript(source: WebViewScripts.extensionInstallBridge(
            title: language.localizedString("extension_page_banner_title"),
            message: language.localizedString("extension_page_banner_desc"),
            installButton: language.localizedString("install"),
            installingButton: language.localizedString("extension_installing_short"),
            logoDataURL: WebExtensionInstallBrandAssets.logoDataURL,
            installedButton: language.localizedString("userscripts_installed"),
            collapseLabel: language.localizedString("show_less"),
            expandLabel: language.localizedString("show_more"),
            content: content,
            selectLabel: ToolText.text("select")
        ), injectionTime: .atDocumentEnd, forMainFrameOnly: true,
        in: content == .userScriptCatalog ? .defaultClient : .page)
    }

    private func configureWebView(_ webView: WKWebView, coordinator: Coordinator) {
        BrowserImagePolicy.register(webView.configuration.userContentController)
        // WebKit may recognize a single tap while its content process is
        // starting or recovering, before it has the touch transaction.
        if !viewModel.hasPresentedContent { webView.isUserInteractionEnabled = false }
        coordinator.synchronizeSiteOptimizations(on: webView)
        coordinator.updateManualAdTap(on: webView)
        coordinator.installPageContextMenu(on: webView)
        coordinator.installTwoFingerSwipe(on: webView, enabled: twoFingerSwipeEnabled)
        coordinator.installNoHistorySwipe(on: webView, enabled: noHistorySwipeAction != BrowserSwipeAction.none.rawValue)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        if viewModel.pageEndBackdropColor != nil { coordinator.pageEndBackdrop.publishCurrentColor() }
        // The native navigation policy applies the live user preference to pop-ups.
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        webView.allowsBackForwardNavigationGestures = true
        webView.isFindInteractionEnabled = true
        webView.scrollView.delaysContentTouches = false
        updateBrowserInsets(on: webView, coordinator: coordinator)
        synchronizePageBackground(on: webView, coordinator: coordinator, isMounting: true)
        webView.isAccessibilityElement = false
        webView.accessibilityElementsHidden = false
        webView.scrollView.isAccessibilityElement = false
        webView.scrollView.accessibilityElementsHidden = false
        if let accessibleWebView = webView as? AccessibleWebView {
            accessibleWebView.onAccessibilityPlatformPage = onAccessibilityPlatformPage
            accessibleWebView.onViewportSizeChange = { [weak model = viewModel, weak webView, weak coordinator] _ in
                guard let webView else { return }
                model?.webViewViewportDidChange(webView)
                model?.applyDesktopViewport(to: webView)
                if let coordinator {
                    coordinator.updatePageStartBackdrop(on: webView)
                    coordinator.updatePageTopControls(on: webView, clearance: coordinator.topControlClearance)
                }
                coordinator?.synchronizePageEndInset(on: webView.scrollView)
                coordinator?.synchronizePageEdges(on: webView, force: true)
                coordinator?.reapplyToolbarInsets(on: webView)
            }
        }

        // Apply per-tab UA/content-mode preferences before each navigation or restore.
        viewModel.applyWebPreferences(to: webView)
        // Offscreen navigation can replace the document without a coordinator
        // receiving didCommit/didFinish. Recheck once on mount; the page script
        // still skips DOM work when its own configuration is unchanged.
        webAppearance.apply(to: webView, force: true)
        coordinator.applyPrivacyProtectionIfNeeded(on: webView, forceCurrentDocument: true)

        if webView.url != nil, !viewModel.hasVisibleContent {
            if !webView.isLoading, webView.url == viewModel.currentURL, viewModel.errorMessage == nil {
                // A completed PDF or an offscreen load may have no first-paint
                // bridge message. Never leave the initial reveal mask in place.
                Task { @MainActor [weak webView, weak model = viewModel] in
                    guard let webView, let model, model.webView === webView,
                          !webView.isLoading, webView.url == model.currentURL,
                          model.errorMessage == nil else { return }
                    model.markPageContentVisible()
                }
            } else {
                webView.evaluateCompatibleJavaScript("window.__souloPageHasVisibleContent === true", in: nil, in: .defaultClient) { [weak webView, weak model = viewModel] result in
                    guard let webView, let model, model.webView === webView,
                          case .success(let value) = result, value as? Bool == true else { return }
                    model.markPageContentVisible()
                }
            }
        }

        // KVO observations
        coordinator.observe(webView: webView, viewModel: viewModel)

        configurePullAction(on: webView.scrollView, coordinator: coordinator)
        webView.scrollView.delegate = coordinator
    }

    private func configurePullAction(on scroll: UIScrollView, coordinator: Coordinator) {
        let existing = scroll.refreshControl as? BrowserRefreshControl
        guard pullAction != .none else {
            existing?.endRefreshing()
            existing?.removeTarget(nil, action: #selector(Coordinator.handleRefresh(_:)), for: .valueChanged)
            if existing != nil { scroll.refreshControl = nil }
            return
        }
        let control = existing ?? BrowserRefreshControl()
        control.action = pullAction
        control.removeTarget(nil, action: #selector(Coordinator.handleRefresh(_:)), for: .valueChanged)
        control.addTarget(coordinator, action: #selector(Coordinator.handleRefresh(_:)), for: .valueChanged)
        if existing == nil { scroll.refreshControl = control }
        control.updateTopClearance(obscuredTopInset, in: scroll)
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onPullAction = onPullAction
        context.coordinator.onVideoToolsUsed = onVideoToolsUsed
        if ((uiView.scrollView.refreshControl as? BrowserRefreshControl)?.action ?? .none) != pullAction {
            configurePullAction(on: uiView.scrollView, coordinator: context.coordinator)
        }
        context.coordinator.updateFullscreenHandleSwipe(on: uiView, action: onFullscreenHandleSwipe)
        context.coordinator.synchronizeEpisodeDock(enabled: showsEpisodeDock, toolsEnabled: showsVideoTools, on: uiView)
        context.coordinator.synchronizeVideoTools(enabled: showsVideoTools, on: uiView,
            holdSpeed: videoHoldSpeed,
            downloadControlsVisible: showsVideoDownloadControls, preloadsVideo: preloadsVideo)
        context.coordinator.synchronizeSiteOptimizations(on: uiView)
        synchronizePageBackground(on: uiView, coordinator: context.coordinator)
        updateBrowserInsets(on: uiView, coordinator: context.coordinator)
        context.coordinator.synchronizePageEdges(on: uiView, freezeOnScroll: freezePageBackgroundOnScroll)
        context.coordinator.updateManualAdTap(on: uiView)
        context.coordinator.installTwoFingerSwipe(on: uiView, enabled: twoFingerSwipeEnabled)
        context.coordinator.installNoHistorySwipe(on: uiView, enabled: noHistorySwipeAction != BrowserSwipeAction.none.rawValue)
        context.coordinator.synchronizeManualAdRules(on: uiView)
        context.coordinator.applyPrivacyProtectionIfNeeded(on: uiView)
        // URL loading is driven imperatively via viewModel.loadURL(_:)
        if BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled, #available(iOS 18.4, *) {
            NativeWebExtensionRuntime.shared.activate(uiView)
        }
        if let accessibleWebView = uiView as? AccessibleWebView {
            accessibleWebView.onAccessibilityPlatformPage = onAccessibilityPlatformPage
        }
        webAppearance.apply(to: uiView)
        let adBlockAllowlist = AdBlockSettingsService.normalizedAllowlistedHosts(adBlockSettings.allowlistedHosts)
        Self.synchronizeAdProtection(on: uiView, model: viewModel, enabled: adBlockEnabled, allowlist: adBlockAllowlist)
    }

    private func synchronizePageBackground(on webView: WKWebView, coordinator: Coordinator, isMounting: Bool = false) {
        // Keep WebKit attached and rendering while the initial translucent
        // loading layer reveals the app behind its still-empty canvas.
        let isOpaque = viewModel.hasPresentedContent
        if let accessible = webView as? AccessibleWebView {
            if isOpaque { accessible.revealInitialContent() }
            else { accessible.prepareInitialContentReveal() }
        }
        let backdrop = isOpaque ? bottomToolbarBackdrop : .clear
        let color: UIColor = backdrop ?? .systemBackground
        if webView.isOpaque != isOpaque { webView.isOpaque = isOpaque }
        if webView.backgroundColor != color { webView.backgroundColor = color }
        if webView.scrollView.backgroundColor != color { webView.scrollView.backgroundColor = color }
        if isMounting || coordinator.lastUnderPageBackgroundOverride != backdrop {
            webView.underPageBackgroundColor = backdrop
            coordinator.lastUnderPageBackgroundOverride = backdrop
        }
    }

    private var bottomToolbarBackdrop: UIColor? {
        // Fixed-height pages may stop drawing at WebKit's unobscured edge.
        // Color the area behind them while leaving the native control insets in place.
        // https://bugs.webkit.org/show_bug.cgi?id=294685
        guard #available(iOS 26.0, *), obscuredBottomInset > 0, extendPageBackground,
              !viewModel.hasBottomVideoControls,
              let edge = viewModel.pageEdgePalette?.forDisplay(gradients: false).bottom.first else { return nil }
        return UIColor(red: edge.red, green: edge.green, blue: edge.blue, alpha: 1)
    }

    static func synchronizeAdProtection(on webView: WKWebView, model: WebViewModel, enabled: Bool, allowlist: [String]) {
        if enabled {
            // A newly allowed site may reload before replacement rules finish
            // compiling. Remove the previous blocking list for that document
            // immediately; asynchronous installation still validates the list.
            if AdBlockSettingsService.isHostAllowlisted(model.currentURL?.host ?? webView.url?.host, allowlistedHosts: allowlist) {
                setBrowserContentRules([], in: webView.configuration.userContentController)
                installedContentRuleSignatures.removeValue(forKey: ObjectIdentifier(webView))
            }
            ensureCurrentContentRules(on: webView, allowlist: allowlist, model: model)
        } else {
            setBrowserContentRules([], in: webView.configuration.userContentController)
            installedContentRuleSignatures.removeValue(forKey: ObjectIdentifier(webView))
        }
        (webView.navigationDelegate as? Coordinator)?.applyAdHidingIfNeeded(
            on: webView, enabled: enabled, cosmetic: true, allowlistedHosts: allowlist, host: webView.url?.host
        )
    }

    private func updateBrowserInsets(on webView: WKWebView, coordinator: Coordinator) {
        let scrollView = webView.scrollView
        coordinator.viewportPadding = viewportPadding
        let refreshControl = scrollView.refreshControl as? BrowserRefreshControl
        refreshControl?.updateTopClearance(obscuredTopInset, in: scrollView)
        let layoutChange = topLayoutInset - (coordinator.topLayoutInset ?? topLayoutInset)
        coordinator.topLayoutInset = topLayoutInset
        let scrollTopInset = reservedTopInset ?? obscuredTopInset
        let accessible = webView as? AccessibleWebView
        let oldClearance = accessible?.chromeTopSafeArea
        let appliedTopInset = coordinator.appliedScrollTopInset ?? (scrollView.contentInset.top + (oldClearance ?? 0))
        coordinator.appliedScrollTopInset = scrollTopInset
        coordinator.snapshotCoveredTop = obscuredTopInset
        let previousTopInset = scrollView.adjustedContentInset.top
        let previousOffset = scrollView.contentOffset
        let nativeClearance: CGFloat?
        if #available(iOS 26.0, *), !usesNativePageViewport, reservedTopInset != nil, obscuredBottomInset == 0,
           accessible?.usesExplicitViewportInsets == false, !viewModel.pageCoversSafeArea {
            nativeClearance = obscuredTopInset
        } else {
            nativeClearance = nil
        }
        let changesTopInset = appliedTopInset != scrollTopInset || oldClearance != nativeClearance
        let webTopObscuredInset = usesNativePageViewport || reservedTopInset == nil ? obscuredTopInset : 0
        coordinator.updatePageStartBackdrop(on: webView, spacing: reservedTopInset ?? 0)
        let changesTopObscuration: Bool
        if #available(iOS 26.0, *) {
            changesTopObscuration = webView.obscuredContentInsets.top != webTopObscuredInset
        } else {
            changesTopObscuration = false
        }
        let changesTopViewport = changesTopInset || changesTopObscuration || abs(layoutChange) > 0.5
        if changesTopViewport { coordinator.isUpdatingTopViewport = true }
        defer {
            if changesTopViewport { coordinator.finishUpdatingTopViewport(on: scrollView) }
            let fallback = !usesNativePageViewport && reservedTopInset != nil && nativeClearance == nil
            coordinator.updatePageTopControls(on: webView, clearance: fallback ? obscuredTopInset : 0)
        }

        let behavior: UIScrollView.ContentInsetAdjustmentBehavior = nativeClearance == nil ? .never : .always
        if oldClearance != nativeClearance {
            accessible?.chromeTopSafeArea = nativeClearance
            accessible?.setNeedsLayout()
        }
        if scrollView.contentInsetAdjustmentBehavior != behavior {
            scrollView.contentInsetAdjustmentBehavior = behavior
        }
        if #available(iOS 26.0, *) {
            let insets = UIEdgeInsets(top: webTopObscuredInset, left: 0, bottom: obscuredBottomInset, right: 0)
            accessible?.expandedViewportInsets = usesNativePageViewport
                ? UIEdgeInsets(top: max(scrollTopInset, webTopObscuredInset), left: 0, bottom: obscuredBottomInset, right: 0)
                : .zero
            if webView.obscuredContentInsets != insets {
                // Once explicitly set, even .zero takes precedence over automatic
                // safe-area positioning for the lifetime of this web view.
                accessible?.usesExplicitViewportInsets = true
                webView.obscuredContentInsets = insets
            }
            if changesTopInset {
                // The leading scroll range changes with the configured chrome
                // height. Hiding or revealing the bars keeps that range intact.
                let refreshInset = refreshControl?.isRefreshing == true
                    ? max(0, scrollView.contentInset.top - appliedTopInset + (oldClearance ?? 0))
                    : 0
                scrollView.contentInset.top = scrollTopInset - (nativeClearance ?? 0) + refreshInset
            }
            if changesTopObscuration || oldClearance != nativeClearance {
                coordinator.reapplyToolbarInsets(on: webView)
            }
            // The browser draws its own gradient above the status bar and top controls.
            let hidesTopEdgeEffect = obscuredTopInset > 0
            if webView.scrollView.topEdgeEffect.isHidden != hidesTopEdgeEffect {
                webView.scrollView.topEdgeEffect.isHidden = hidesTopEdgeEffect
            }
            // The system edge effect is unnecessary when the WebView ends above the toolbar.
            // https://developer.apple.com/documentation/uikit/uiscrollview/bottomedgeeffect
            let hidesEdgeEffect = obscuredBottomInset > 0 || laysOutAboveBottomToolbar || fixedControlBottomInset > 0
            if webView.scrollView.bottomEdgeEffect.isHidden != hidesEdgeEffect {
                webView.scrollView.bottomEdgeEffect.isHidden = hidesEdgeEffect
            }
        }
        if changesTopViewport {
            let distance = previousOffset.y + previousTopInset
            let inset = scrollTopInset
            let preservesVisiblePosition = distance > 2
                && (abs(layoutChange) > 0.5 || (previousTopInset > 0 && inset > 0))
            if preservesVisiblePosition || (!scrollView.isTracking && !scrollView.isDecelerating) {
                // A change above the web view moves the whole viewport. An
                // obscured inset moves only fixed elements inside the page.
                let target = preservesVisiblePosition
                    ? max(-inset, previousOffset.y + layoutChange)
                    : max(0, distance) - inset
                if abs(scrollView.contentOffset.y - target) > 0.5 {
                    scrollView.setContentOffset(CGPoint(x: previousOffset.x, y: target), animated: false)
                }
            }
        }
        coordinator.tracksPageEnd = tracksPageEnd
        coordinator.updateToolbarInsets(obscured: obscuredBottomInset, fixed: fixedControlBottomInset,
                                        nativePage: usesNativePageViewport, on: webView)
        coordinator.synchronizePageEndInset(on: webView.scrollView)
    }

    private static func ensureCurrentContentRules(on webView: WKWebView, allowlist: [String], model: WebViewModel) {
        let signature = allowlistSignature(for: allowlist)
        let webViewID = ObjectIdentifier(webView)
        guard installedContentRuleSignatures[webViewID] != signature else { return }
        if signature == cachedAdBlockAllowlistSignature, let cachedAdBlockRules {
            applyContentRules(cachedAdBlockRules, on: webView, allowlist: allowlist)
            return
        }
        guard compilingAdBlockAllowlistSignature != signature else { return }
        cachedAdBlockAllowlistSignature = signature
        cachedAdBlockRules = nil
        compilingAdBlockAllowlistSignature = signature
        Task { [weak webView, weak model] in
            let ruleList = await AdBlockService.compileRuleLists(allowlistedHosts: allowlist)
            _ = await prepareAdHidingScript(allowlist: allowlist)
            _ = await prepareAdHidingScript(allowlist: allowlist, nativeCosmeticFiltering: true)
            if compilingAdBlockAllowlistSignature == signature {
                compilingAdBlockAllowlistSignature = nil
            }
            guard cachedAdBlockAllowlistSignature == signature,
                  signature == allowlistSignature(for: AdBlockSettingsService.shared.allowlistedHosts) else { return }
            cachedAdBlockRules = ruleList
            // Do not restore rules into a closed or suspended tab. A remounted
            // instance of the same live WebView can use the current rules.
            guard let webView, let model, model.isWebViewRuntimeInstalled,
                  model.webView === webView else { return }
            applyContentRules(ruleList, on: webView, allowlist: allowlist)
        }
    }

    static func cachedContentRules(for allowlist: [String]) -> [WKContentRuleList]? {
        guard cachedAdBlockAllowlistSignature == allowlistSignature(for: allowlist) else { return nil }
        return cachedAdBlockRules
    }

    private static func setBrowserContentRules(_ rules: [WKContentRuleList], in controller: WKUserContentController) {
        // Extensions install declarativeNetRequest rules on the same controller.
        // https://developer.apple.com/documentation/safariservices/blocking-content-with-your-safari-web-extension
        if let previous = browserContentRules.object(forKey: controller) as? [WKContentRuleList] {
            previous.forEach { controller.remove($0) }
            browserContentRules.removeObject(forKey: controller)
        }
        if !rules.isEmpty {
            rules.forEach { controller.add($0) }
            browserContentRules.setObject(rules as NSArray, forKey: controller)
        }
    }

    /// Recheck current preferences when asynchronous compilation completes.
    static func applyContentRules(_ rules: WKContentRuleList?, on webView: WKWebView, allowlist: [String]) {
        applyContentRules(rules.map { [$0] }, on: webView, allowlist: allowlist)
    }

    static func applyContentRules(_ rules: [WKContentRuleList]?, on webView: WKWebView, allowlist: [String]) {
        let enabled = (AdBlockSettingsService.filteringEnabled())
            && !AdBlockSettingsService.isHostAllowlisted(webView.url?.host, allowlistedHosts: allowlist)
        // Preserve working rules on update failure, but always honor disabling.
        if enabled && rules == nil { return }
        let id = ObjectIdentifier(webView)
        setBrowserContentRules(enabled ? rules ?? [] : [], in: webView.configuration.userContentController)
        installedContentRuleSignatures.removeValue(forKey: id)
        if let coordinator = webView.navigationDelegate as? Coordinator {
            coordinator.nativeCosmeticRulesChanged(on: webView)
        }
        if enabled, rules != nil {
            installedContentRuleSignatures[id] = allowlistSignature(for: allowlist)
        }
        (webView.navigationDelegate as? Coordinator)?.applyCurrentAdHidingIfNeeded(on: webView)
    }

    private static func allowlistSignature(for allowlist: [String]) -> String {
        let hosts = AdBlockSettingsService.normalizedAllowlistedHosts(allowlist).joined(separator: ",")
        // An explicit legacy payload can change independently of its revision.
        // Never label an older compiled list as covering the new selectors.
        let legacy = UserDefaults.standard.data(forKey: "soulo_ad_block_subscription_rules")
            .map { String($0.hashValue) } ?? "disk"
        return "\(hosts)|rules:\(AdBlockSubscriptionService.rulesSignature())|legacy:\(legacy)|builtIn:\(BuiltInAdRuleStore.signature())"
    }

    static func adScriptConfiguration(allowlist: [String], host: String? = nil,
                                      includesCurrentDocumentFallback: Bool = false) -> AdBlockScriptConfiguration {
        let allowlist = AdBlockSettingsService.normalizedAllowlistedHosts(allowlist)
        let signature = allowlistSignature(for: allowlist)
        return AdBlockScriptConfiguration(allowlistedHosts: allowlist, rulesSignature: signature,
            nativeCosmeticFiltering: cachedAdBlockAllowlistSignature == signature && cachedAdBlockRules != nil
                && !AdBlockSettingsService.isHostAllowlisted(host, allowlistedHosts: allowlist),
            includesCurrentDocumentFallback: includesCurrentDocumentFallback)
    }

    private func adHidingSource(cosmetic: Bool = true, allowlistedHosts: [String], nativeCosmeticFiltering: Bool = false) -> String {
        if cosmetic, let preparedAdScript,
           preparedAdScript.configuration.allowlistedHosts == AdBlockSettingsService.normalizedAllowlistedHosts(allowlistedHosts),
           preparedAdScript.configuration.rulesSignature == Self.allowlistSignature(for: allowlistedHosts) {
            if preparedAdScript.configuration.nativeCosmeticFiltering == nativeCosmeticFiltering { return preparedAdScript.source }
            if !nativeCosmeticFiltering, let fallback = preparedAdScript.fallbackSource { return fallback }
        }
        return AdBlockService.adHidingScript(cosmetic: cosmetic, allowlistedHosts: allowlistedHosts,
            nativeCosmeticFiltering: nativeCosmeticFiltering)
    }

    private static func adHidingConfigurationSignature(enabled: Bool, cosmetic: Bool, allowlist: [String], nativeCosmeticFiltering: Bool = false) -> String {
        "\(enabled)|\(cosmetic)|\(allowlistSignature(for: allowlist))|native:\(nativeCosmeticFiltering)"
    }

    private static func manualAdConfigurationSignature(enabled: Bool, allowlist: [String], revision: UUID) -> String {
        "\(enabled)|\(revision)|\(AdBlockSettingsService.normalizedAllowlistedHosts(allowlist).joined(separator: ","))"
    }

    static func reloadWithCurrentAdRules(_ model: WebViewModel) {
        guard let webView = model.webView else { return }
        let allowlist = AdBlockSettingsService.normalizedAllowlistedHosts(AdBlockSettingsService.shared.allowlistedHosts)
        let signature = allowlistSignature(for: allowlist)
        Task { @MainActor [weak webView, weak model] in
            let rules = await AdBlockService.compileRuleLists(allowlistedHosts: allowlist)
            _ = await prepareAdHidingScript(allowlist: allowlist)
            _ = await prepareAdHidingScript(allowlist: allowlist, nativeCosmeticFiltering: true)
            guard let webView, let model, model.webView === webView,
                  signature == allowlistSignature(for: AdBlockSettingsService.normalizedAllowlistedHosts(AdBlockSettingsService.shared.allowlistedHosts)) else { return }
            cachedAdBlockAllowlistSignature = signature
            cachedAdBlockRules = rules
            applyContentRules(rules, on: webView, allowlist: allowlist)
            let controller = webView.configuration.userContentController
            let others = controller.userScripts.filter { !$0.source.hasPrefix(AdBlockService.hidingScriptPrefix) }
            controller.removeAllUserScripts()
            others.forEach(controller.addUserScript)
            let enabled = AdBlockSettingsService.filteringEnabled()
            if enabled {
                controller.addUserScript(WKUserScript(source: AdBlockService.adHidingScript(allowlistedHosts: allowlist),
                    injectionTime: .atDocumentStart, forMainFrameOnly: false))
            }
            model.lastAdHidingSignature = adHidingConfigurationSignature(enabled: enabled, cosmetic: true, allowlist: allowlist)
            webView.reloadFromOrigin()
        }
    }

    func makeCoordinator() -> Coordinator {
        if let bootstrap = viewModel.pendingScriptWindowCoordinator {
            viewModel.pendingScriptWindowCoordinator = nil
            BrowserStartupTrace.mark("script_window_coordinator_adopted")
            return bootstrap
        }
        return Coordinator(viewModel: viewModel)
    }

    static func forgetContentRules(on webView: WKWebView?) {
        if let webView { installedContentRuleSignatures.removeValue(forKey: ObjectIdentifier(webView)) }
    }

    // MARK: - Cleanup

    static func detachBrowserScrollHandling(from webView: WKWebView) {
        let scroll = webView.scrollView
        // Clear WebKit's delegate forwarder while the coordinator is still alive.
        // Ending a refresh can synchronously trigger an adjusted-inset callback.
        if scroll.delegate is Coordinator || scroll.refreshControl is BrowserRefreshControl { scroll.delegate = nil }
        guard let control = scroll.refreshControl as? BrowserRefreshControl else { return }
        control.removeTarget(nil, action: #selector(Coordinator.handleRefresh(_:)), for: .valueChanged)
        control.endRefreshing()
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        // A SwiftUI tab switch dismantles this wrapper even though TabManager keeps the
        // WKWebView alive. Keep the native extension tab registered until the browser tab
        // is actually closed or suspended so extensions can still enumerate all tabs.
        coordinator.detachPageStartBackdrop()
        coordinator.invalidateObservations()
        coordinator.cancelDomainConfirmation()
        coordinator.cancelJavaScriptDialog()
        coordinator.removeManualAdTap()
        coordinator.removePageContextMenu()
        coordinator.removeTwoFingerSwipe()
        coordinator.removeNoHistorySwipe()
        coordinator.updateFullscreenHandleSwipe(on: uiView, action: nil)
        coordinator.onPullAction = nil
        coordinator.onVideoToolsUsed = nil
        coordinator.cancelBackwardTraversal()
        coordinator.cancelUserScriptRequests()
        coordinator.dismissNativeVideoSwitch()
        guard uiView.navigationDelegate === coordinator else { return }
        WebVideoPreloader.discard(on: uiView)
        detachBrowserScrollHandling(from: uiView)
        coordinator.updateToolbarInsets(obscured: 0, fixed: 0, nativePage: false, on: uiView)
        bindRuntimeHandlers(on: uiView.configuration.userContentController, to: nil)
        coordinator.cancelManualAdPicker()
        coordinator.markRuntimeDismantled()
    }

    // Controllers can outlive their tab model. The streaming handler's lifetime
    // follows WebKit's controller, independently of the SwiftUI coordinator.
    private static let streamingControllers = NSHashTable<WKUserContentController>.weakObjects()

    private static func bindRuntimeHandlers(on controller: WKUserContentController, to owner: Coordinator?,
                                            incognito: Bool = false) {
        // One declaration per (world, name) for both install and teardown. A missing
        // removal throws an Objective-C exception on the next retained-tab mount.
        func bind(_ name: String, in world: WKContentWorld = .page, reply: Bool = false, enabled: Bool = true) {
            controller.removeScriptMessageHandler(forName: name, contentWorld: world)
            guard let owner, enabled else { return }
            if reply {
                controller.addScriptMessageHandler(owner, contentWorld: world, name: name)
            } else {
                controller.add(owner, contentWorld: world, name: name)
            }
        }
        bind("souloAdBlocker")
        bind("souloPrivacy")
        bind("souloContextResource", in: .defaultClient)
        bind("souloPageReady", in: .defaultClient)
        bind("souloNestedPageScroll", in: .defaultClient)
        bind(WebPageEdgeRuntime.handler, in: WebPageEdgeRuntime.world)
        if #available(iOS 26.0, *) {
            bind(WebPageViewportShellRuntime.handler, in: WebPageEdgeRuntime.world)
        }
        bind("souloMediaFrame", in: .defaultClient)
        bind("souloVideoAwake", in: .defaultClient)
        bind(BrowserNavigationGesture.handler, in: BrowserNavigationGesture.world)
        bind(WebVideoOrientationRuntime.handler, in: WebVideoOrientationRuntime.world)
        bind(WebEpisodeRuntime.handler, in: WebEpisodeRuntime.world)
        bind(ManualAdBlockRuntime.handler, in: ManualAdBlockRuntime.world)
        bind("souloUserScriptXHR", reply: true, enabled: !incognito)
        bind("souloUserScriptAPI", reply: true, enabled: !incognito)
        bind("souloExtensionInstaller", enabled: BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled)
        bind("souloDownload", reply: true)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate, WKDownloadDelegate, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
        fileprivate var lastUnderPageBackgroundOverride: UIColor?
        fileprivate var onPullAction: ((BrowserPullAction) -> Void)?
        fileprivate var onVideoToolsUsed: ((URL, String?) -> Void)?
        private var userScriptRequests: [String: Task<Void, Never>] = [:]
        private let userScriptDownloads = UserScriptDownloadRequests()

        func cancelUserScriptRequests() {
            let requests = Array(userScriptRequests.values)
            userScriptRequests.removeAll()
            requests.forEach { $0.cancel() }
        }
        private var pageContextPress: UILongPressGestureRecognizer?
        private var pagePressTargetsVideoSpeed = false
        private weak var pageContextPopover: UIViewController?
        private var selectionCheck: Task<Void, Never>?
        private var selectionMenu: UIEditMenuInteraction?
        private var selectionFrame: WKFrameInfo?
        private var nativeMenuActive = false
        private var nativeMenuRevision: UInt = 0
        private var showingResourceMenu = false
        private var twoFingerSwipe: TwoFingerSwipeGestureRecognizer?
        private var noHistorySwipe: UIScreenEdgePanGestureRecognizer?
        private var fullscreenHandlePan: UIPanGestureRecognizer?
        private var onFullscreenHandleSwipe: ((CGFloat, CGFloat, CGSize) -> Void)?
        private var activeSwipeID: UUID?
        private struct PageContextHit {
            let linkURL: URL?
            let image: WebContextResource?
            let resource: WebContextResource?
            let video: ContextVideo?
            let frame: WKFrameInfo
            let isEditable: Bool
            let textHit: Bool
            var hasResource: Bool { linkURL != nil || image != nil || resource != nil || video != nil }
        }
        private struct ContextVideo {
            let token: String
            let frame: WKFrameInfo?
            var rate: Double = 1
        }
        private var contextResource: PageContextHit?

        private struct PageDownloadTransfer {
            let itemID: UUID
            let fileURL: URL
            let fileName: String
            let fileHandle: FileHandle
            var nextChunkIndex: Int
            var isPaused = false
            var pendingChunkReply: ((Any?, String?) -> Void)?
        }

        private weak var manualAdTapRecognizer: UITapGestureRecognizer?
        private let videoFullscreenOrientation = WebVideoFullscreenOrientation()
        private var nativeVideoFullscreenToken: String?
        private var pendingFullscreenPlaybackFrame: WKFrameInfo?
        private var directVideoDocumentURL: URL?
        private weak var pendingVideoWindow: PendingWebVideo?
        private var unifiedVideoRequestID: UUID?
        private var unifiedVideoPlayerTask: Task<Void, Never>?
        private weak var browserPresentationWindow: UIWindow?
        private let screenAwakeOwner = UUID()
        private var playingVideoFrames: [String: TimeInterval] = [:]
        private var videoAwakeTimer: Timer?
        private var dismissJavaScriptDialog: (() -> Void)?
        deinit {
            let pendingModels = Array(pendingChildWindows.values)
            let model = viewModel, confirmationID = domainConfirmationID
            let dismissDialog = dismissJavaScriptDialog
            Task { @MainActor in
                dismissDialog?()
                if let confirmationID { model.resolveDomainNavigationConfirmation(id: confirmationID, allowed: false) }
                for child in pendingModels {
                    child.pendingScriptWindowCoordinator = nil
                    child.webView?.stopLoading()
                }
            }
            if let storageObserver { NotificationCenter.default.removeObserver(storageObserver) }
            videoAwakeTimer?.invalidate()
            let owner = screenAwakeOwner
            Task { @MainActor in VideoScreenAwakeService.shared.setActive(false, owner: owner) }
        }
        private var navigationGesture: (webView: ObjectIdentifier, frameURL: URL, mainFrame: Bool, time: TimeInterval,
                                        destinations: [URL], linkURL: URL?, isForm: Bool, activation: Bool)?
        private var newTabGesture: (webView: ObjectIdentifier, frameURL: URL, target: URL, time: TimeInterval)?
        private var provisionalNavigation: WKNavigation?
        private var latestNavigation: WKNavigation?
        private var navigationFinished = false
        private var cloudflareChallengeResponse = false
        private let siteOptimizations = SiteOptimizationController()
        private struct PrivacyConfiguration: Equatable {
            let gpcEnabled: Bool
            let cookieBannerHandling: Bool
            let disabledHosts: [String]
        }
        private var lastPrivacyConfiguration: PrivacyConfiguration?
        private var navigationOriginURL: URL?
        private final class PendingHistoryNavigation {
            let source: URL
            let destination: WKBackForwardListItem
            let expiry = ContinuousClock.now.advanced(by: .seconds(2))
            var attemptedRecovery = false

            init(source: URL, destination: WKBackForwardListItem) {
                self.source = source
                self.destination = destination
            }
        }
        private var pendingHistoryNavigation: PendingHistoryNavigation?
        private weak var pendingWindowOpener: Coordinator?
        private weak var pendingWindowParentView: WKWebView?
        private weak var domainConfirmationWindowOwner: Coordinator?
        private var pendingWindowPublication: (() -> Void)?
        private var pendingChildWindows: [ObjectIdentifier: WebViewModel] = [:]
        private var configuredVideoProbe: Task<Void, Never>?
        private var configuredVideoFrame: WKFrameInfo?
        private var configuredVideoControlFrame: WKFrameInfo?
        private var configuredVideoControlInstalled = false
        private var configuredVideoControlID: String?
        private var configuredVideoToken = "__soulo_configured"
        private var inlineVideoTokens = Set<String>()
        private var consumedAutomaticMini = false
        private var hasShownInlineVideo = false
        private var userInitiatedNavigationChain = false
        private var domainConfirmationID: UUID?
        private var domainConfirmationDecision: ((Bool) -> Void)?
        private var declinedDomainDestinations: [String: TimeInterval] = [:]
        private var admittedWindowNavigationURL: URL?
        private var lastContentOffset: CGFloat = 0
        private var lastReportedScrollingUp: Bool?
        private var isUserZooming = false
        private var accumulatedScrollDelta: CGFloat = 0
        private var lastDragY: CGFloat?
        private var topBarsScrollDelta: CGFloat = 0
        private var lastReportedTopBarsCollapsed = false
        fileprivate var topLayoutInset: CGFloat?
        fileprivate var appliedScrollTopInset: CGFloat?
        fileprivate var isUpdatingTopViewport = false

        private let viewModel: WebViewModel
        var userScriptBridgeToken: String { viewModel.userScriptBridgeToken }
        private var observations: [NSKeyValueObservation] = []
        private let pageEdgeSampler = WebPageEdgeSampler()
        private let pageStartBackdrop = WebPageStartBackdrop()
        private var pageStartSpacing: CGFloat = 0
        private var pageStartWidth: CGFloat = 0
        fileprivate private(set) var topControlClearance: CGFloat = 0
        private var topControlWidth: CGFloat = 0
        private var lastControlOffset: CGFloat?
        private var lastVisiblePageStart: CGFloat?

        fileprivate func updatePageStartBackdrop(on web: WKWebView, spacing: CGFloat? = nil) {
            let width = web.bounds.width
            if pageStartSpacing != (spacing ?? pageStartSpacing) || pageStartWidth != width {
                pageStartSpacing = spacing ?? pageStartSpacing
                pageStartWidth = width
                configureNestedPageStart(on: web)
            }
            let color = viewModel.pageStartColor.map { UIColor(red: $0.red, green: $0.green, blue: $0.blue, alpha: 1) }
                ?? pageStartFallback(in: web)
            pageStartBackdrop.update(in: web.scrollView, spacing: pageStartSpacing, color: color)
        }

        fileprivate func detachPageStartBackdrop() { pageStartBackdrop.remove() }

        private func configureNestedPageStart(on web: WKWebView) {
            // An inner scrolling element still drives the glass, even when the
            // outer document has no leading range of its own.
            let range = viewportPadding != nil && pageStartSpacing == 0 ? WebPageTopGlass.transitionDistance : pageStartSpacing
            web.evaluateCompatibleJavaScript(
                "globalThis.__souloNestedPageScroll?.setLeadingRange(\(range), \(pageStartWidth));",
                in: nil, in: .defaultClient, completionHandler: nil
            )
        }

        fileprivate func updatePageTopControls(on web: WKWebView, clearance: CGFloat, force: Bool = false) {
            guard #available(iOS 26.0, *), clearance > 0 || topControlClearance > 0 else { return }
            let width = web.bounds.width
            guard force || clearance != topControlClearance || width != topControlWidth else { return }
            topControlClearance = clearance
            topControlWidth = width
            lastControlOffset = nil
            positionPageTopControls(on: web)
        }

        // The scroll range stays reserved when the bars collapse, but their
        // actual overlap changes. Fitted pages already sit below the bars.
        var snapshotTopInset: CGFloat { appliedScrollTopInset ?? 0 }
        fileprivate(set) var snapshotCoveredTop: CGFloat = 0

        private func visiblePageStart(in web: WKWebView) -> CGFloat {
            min(pageStartSpacing, max(0, -web.scrollView.contentOffset.y))
        }

        // The header can be fully collapsed while part of the leading space is
        // still visible. Keep the two measurements together until both settle.
        private func positionPageTopControls(on web: WKWebView) {
            let offset = max(0, topControlClearance + min(0, web.scrollView.contentOffset.y))
            let leading = visiblePageStart(in: web)
            guard offset != lastControlOffset || leading != lastVisiblePageStart else { return }
            lastControlOffset = offset
            lastVisiblePageStart = leading
            web.evaluateCompatibleJavaScript(
                "globalThis.__souloTopControls?.setClearance(\(offset), \(topControlWidth), \(topControlClearance), \(leading));",
                in: nil, in: WebPageEdgeRuntime.world, completionHandler: nil
            )
        }

        private func followNestedPageStart(_ offset: CGFloat, on web: WKWebView) {
            let scroll = web.scrollView
            // With explicit insets WebKit has already positioned the inner
            // scroller. Advancing the outer one would count the top bar twice.
            if offset.isFinite, nativePageViewport || (viewportPadding != nil && viewModel.pageFitsViewport) {
                viewModel.topGlass.update(distance: offset)
                return
            }
            guard pageStartSpacing > 0, offset.isFinite,
                  offset >= 0, offset <= pageStartSpacing,
                  scroll.contentOffset.y <= 1, scroll.contentOffset.y >= -pageStartSpacing - 1,
                  scroll.refreshControl?.isRefreshing != true else { return }
            let target = offset - pageStartSpacing
            guard abs(target - scroll.contentOffset.y) > 0.25 else { return }
            isUpdatingTopViewport = true
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
            finishUpdatingTopViewport(on: scroll)
            viewModel.topGlass.update(distance: offset)
            if topControlClearance > 0 || fixedControlBottomInset > 0 { positionPageTopControls(on: web) }
        }

        private func pageStartFallback(in web: WKWebView) -> UIColor {
            let reportedColor = lastUnderPageBackgroundOverride == nil ? web.underPageBackgroundColor : nil
            let color = web.themeColor ?? reportedColor?.withAlphaComponent(1) ?? .systemBackground
            return color.resolvedColor(with: web.traitCollection)
        }

        fileprivate lazy var pageEndBackdrop = WebPageEndBackdrop { [weak self] color in
            guard let self, self.viewModel.webView?.navigationDelegate === self,
                  self.viewModel.pageEndBackdropColor != color else { return }
            self.viewModel.pageEndBackdropColor = color
        }
        private var lastPageEdgesEnabled: Bool?
        func synchronizePageEdges(on web: WKWebView, force: Bool = false, freezeOnScroll: Bool? = nil) {
            let settingEnabled = BrowserInitialPreferences.extendsPageBackground()
            if !settingEnabled, viewModel.pageEdgePalette != nil {
                // updateUIView can run while the preference is being toggled.
                Task { @MainActor [weak self, weak web] in
                    guard let self, let web, self.viewModel.webView === web, web.navigationDelegate === self,
                          !BrowserInitialPreferences.extendsPageBackground(), self.viewModel.pageEdgePalette != nil else { return }
                    self.viewModel.pageEdgePalette = nil
                }
            }
            let enabled = settingEnabled && !WebPageEdgeSampler.shouldFreeze(viewModel, enabled: freezeOnScroll)
            let configurationChanged = force || lastPageEdgesEnabled != enabled
            if configurationChanged {
                lastPageEdgesEnabled = enabled
                web.evaluateCompatibleJavaScript("globalThis.__souloPageEdges?.setEnabled(\(enabled ? "true" : "false"));", in: nil, in: WebPageEdgeRuntime.world, completionHandler: nil)
            }
            if !enabled {
                pageEdgeSampler.reset()
            } else if configurationChanged || viewModel.pageEdgePalette == nil {
                pageEdgeSampler.schedule(on: web, model: viewModel)
            }
        }

        private var downloadIDs: [ObjectIdentifier: UUID] = [:]
        private var downloadSourcePages: [ObjectIdentifier: URL] = [:]
        private var activeDownloads: [ObjectIdentifier: WKDownload] = [:]
        private var activeDownloadNames: [ObjectIdentifier: String] = [:]
        private var backgroundDownloadNames: [UUID: String] = [:]
        private var downloadProgressObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
        private var pageDownloadTransfers: [String: PageDownloadTransfer] = [:]
        private var downloadCancelObserver: NSObjectProtocol?
        private var storageObserver: NSObjectProtocol?
        private var individualDownloadCancelObserver: NSObjectProtocol?
        private var downloadPauseObserver: NSObjectProtocol?
        private var downloadResumeObserver: NSObjectProtocol?
        private var lastAdHidingSignature: String {
            get { viewModel.lastAdHidingSignature }
            set { viewModel.lastAdHidingSignature = newValue }
        }
        private var lastManualAdSignature: String {
            get { viewModel.lastManualAdSignature }
            set { viewModel.lastManualAdSignature = newValue }
        }
        private var httpsUpgradeFallbacks: [String: URL] = [:]
        private var oneShotHTTPFallbacks = Set<String>()
        private var privacyHeaderBypassURLs = Set<String>()
        private var lastWebContentRecovery: ContinuousClock.Instant?
        private var navigationGeneration = UUID()
        private var restoredFromPageCache = false
        private var lastVideoControlScale: (generation: UUID, scale: Double, zoom: Double)?
        private var lastVideoScaleInput: (generation: UUID, scale: CGFloat, zoom: CGFloat)?
        fileprivate func cancelBackwardTraversal() {
            viewModel.cancelBackwardTraversal()
        }

        func synchronizeSiteOptimizations(on webView: WKWebView) {
            siteOptimizations.synchronize(on: webView, navigationEnabled: viewModel.manualAdSelection == nil) { [weak self, weak webView] request in
                guard let self, let webView, self.viewModel.webView === webView,
                      self.viewModel.manualAdSelection == nil, self.viewModel.mediaSession.isActive else { return false }
                self.userInitiatedNavigationChain = true
                self.viewModel.loadRequest(request)
                return true
            }
        }

        init(viewModel: WebViewModel) {
            self.viewModel = viewModel
            lastReportedTopBarsCollapsed = viewModel.topBarsCollapsed
            super.init()
            storageObserver = NotificationCenter.default.addObserver(forName: .userScriptStorageChanged,
                object: BrowserExtensionService.shared, queue: .main) { [weak self] notification in
                let snapshot = notification.userInfo as? [String: Any]
                Task { @MainActor in
                    // The writing tab already receives the committed snapshot in its
                    // bridge reply. Only other tabs need a separate JavaScript update.
                    guard let self, let snapshot,
                          (snapshot["origin"] as? String) != self.userScriptBridgeToken,
                          let rawID = snapshot["scriptID"] as? String, let id = UUID(uuidString: rawID),
                          let webView = self.viewModel.webView, (webView.navigationDelegate as? Coordinator) === self,
                          webView.configuration.websiteDataStore.isPersistent,
                          !UserDefaults.standard.bool(forKey: "is_incognito"),
                          let script = BrowserExtensionService.shared.userScript(id: id), script.isEnabled,
                          let url = webView.url, UserScriptURLMatcher.matches(url: url, patterns: script.matchPatterns),
                          !UserScriptURLMatcher.matches(url: url, patterns: script.excludePatterns ?? []),
                          let source = UserScriptRuntime.storageUpdateScript(snapshot, bridgeToken: self.userScriptBridgeToken) else { return }
                    webView.evaluateJavaScript(source, completionHandler: nil)
                }
            }
            downloadCancelObserver = NotificationCenter.default.addObserver(
                forName: .cancelActiveDownloads,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.cancelActiveDownloads()
            }
            individualDownloadCancelObserver = NotificationCenter.default.addObserver(
                forName: .cancelBrowserDownload,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let id = notification.userInfo?["id"] as? UUID else { return }
                self?.cancelDownload(id: id)
            }
            downloadPauseObserver = NotificationCenter.default.addObserver(
                forName: .pauseBrowserDownload,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let id = notification.userInfo?["id"] as? UUID else { return }
                self?.pauseDownload(id: id)
            }
            downloadResumeObserver = NotificationCenter.default.addObserver(
                forName: .resumeBrowserDownload,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let id = notification.userInfo?["id"] as? UUID else { return }
                self?.resumeDownload(id: id)
            }
        }

        /// Persisted values have already reached live pages through the storage
        /// bridge. Refresh synchronous startup values only before a navigation.
        private func synchronizeUserScriptStorage(on webView: WKWebView) {
            guard webView === viewModel.webView,
                  webView.configuration.websiteDataStore.isPersistent,
                  !UserDefaults.standard.bool(forKey: "is_incognito") else { return }
            let service = BrowserExtensionService.shared
            let revisions = service.storageRevisions
            let previous = viewModel.installedUserScriptStorageRevisions
            guard previous != revisions else { return }
            viewModel.installedUserScriptStorageRevisions = revisions
            let changedScripts = revisions.compactMap { id, revision -> UserScriptRecord? in
                guard previous[id] != revision, let script = service.userScript(id: id),
                      script.isEnabled, script.allowsNormalTabs, script.hasResolvedRequirements else { return nil }
                return script
            }
            guard !changedScripts.isEmpty else { return }
            let changedByPrefix = Dictionary(uniqueKeysWithValues: changedScripts.map { (UserScriptRuntime.sourcePrefix(for: $0.id), $0) })
            let controller = webView.configuration.userContentController
            var replaced = false
            let scripts = controller.userScripts.map { existing in
                let source = existing.source
                guard source.hasPrefix(UserScriptRuntime.sourcePrefix),
                      let script = changedByPrefix.first(where: { source.hasPrefix($0.key) })?.value else { return existing }
                replaced = true
                return WKUserScript(source: UserScriptRuntime.wrappedSource(for: script, bridgeToken: userScriptBridgeToken),
                    injectionTime: existing.injectionTime, forMainFrameOnly: existing.isForMainFrameOnly, in: .page)
            }
            guard replaced else { return }
            controller.removeAllUserScripts()
            scripts.forEach(controller.addUserScript)
        }

        func updateManualAdTap(on webView: WKWebView) {
            if manualAdTapRecognizer?.view !== webView {
                removeManualAdTap()
                let tap = UITapGestureRecognizer(target: self, action: #selector(markAdvertisementTapped(_:)))
                tap.name = "SouloManualAdSelection"
                tap.delegate = self
                tap.cancelsTouchesInView = true
                tap.delaysTouchesBegan = true
                webView.addGestureRecognizer(tap)
                manualAdTapRecognizer = tap
            }
            manualAdTapRecognizer?.isEnabled = viewModel.manualAdSelection != nil
        }

        func removeManualAdTap() {
            if let tap = manualAdTapRecognizer { tap.view?.removeGestureRecognizer(tap) }
            manualAdTapRecognizer = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gestureRecognizer === fullscreenHandlePan { return true }
            if gestureRecognizer === pageContextPress {
                selectionCheck?.cancel()
                contextResource = nil
                pagePressTargetsVideoSpeed = false
                return viewModel.manualAdSelection == nil && viewModel.webView?.fullscreenState == .notInFullscreen
            }
            if let request = viewModel.swipeActionRequest, request.phase == .ready,
               touch.timestamp > request.completedAt + 0.04 {
                withAnimation(.easeOut(duration: 0.14)) { viewModel.swipeActionRequest = nil }
            }
            if gestureRecognizer === noHistorySwipe {
                return canOfferNoHistorySwipe && (viewModel.swipeActionRequest == nil || viewModel.swipeActionRequest?.id == activeSwipeID)
            }
            if gestureRecognizer === twoFingerSwipe {
                return !UIAccessibility.isVoiceOverRunning && viewModel.manualAdSelection == nil
                    && (viewModel.swipeActionRequest == nil || viewModel.swipeActionRequest?.id == activeSwipeID)
                    && viewModel.webView?.fullscreenState == .notInFullscreen
            }
            return viewModel.manualAdSelection != nil && !viewModel.manualAdBusy
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === pageContextPress {
                guard !pagePressTargetsVideoSpeed, contextResource?.isEditable != true else { return false }
                if contextResource?.hasResource != true, let web = gestureRecognizer.view as? WKWebView {
                    // Give WebKit the touch sequence, including the finger lift that
                    // commits the selection. Never put a popover over its handles.
                    checkSelectionMenu(in: web, hit: contextResource, point: gestureRecognizer.location(in: web))
                    return false
                }
                return true
            }
            if gestureRecognizer === noHistorySwipe, let swipe = noHistorySwipe {
                let velocity = swipe.velocity(in: swipe.view)
                return canOfferNoHistorySwipe && velocity.x >= 0 && abs(velocity.y) <= max(20, velocity.x * 0.7)
            }
            if gestureRecognizer === twoFingerSwipe, let direction = twoFingerSwipe?.direction,
               BrowserSwipePreferences.action(for: direction) == .none { return false }
            if gestureRecognizer === twoFingerSwipe, let pinch = viewModel.webView?.scrollView.pinchGestureRecognizer {
                return pinch.state != .began && pinch.state != .changed
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === pageContextPress || otherGestureRecognizer === pageContextPress {
                return true
            }
            if gestureRecognizer === fullscreenHandlePan || otherGestureRecognizer === fullscreenHandlePan {
                return true
            }
            if gestureRecognizer === twoFingerSwipe || otherGestureRecognizer === twoFingerSwipe ||
                gestureRecognizer === noHistorySwipe || otherGestureRecognizer === noHistorySwipe {
                let ours = gestureRecognizer === twoFingerSwipe || gestureRecognizer === noHistorySwipe
                let other = ours ? otherGestureRecognizer : gestureRecognizer
                return other === viewModel.webView?.scrollView.panGestureRecognizer
            }
            return false
        }

        func updateFullscreenHandleSwipe(on webView: WKWebView, action: ((CGFloat, CGFloat, CGSize) -> Void)?) {
            onFullscreenHandleSwipe = action
            if action != nil, fullscreenHandlePan?.view === webView { return }
            if let pan = fullscreenHandlePan { pan.view?.removeGestureRecognizer(pan) }
            fullscreenHandlePan = nil
            guard action != nil else { return }

            // Older SwiftUI versions can miss drags handled by WebKit's scroll view.
            let pan = UIPanGestureRecognizer(target: self, action: #selector(fullscreenHandleSwiped(_:)))
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pan.delegate = self
            webView.addGestureRecognizer(pan)
            fullscreenHandlePan = pan
        }

        @objc private func fullscreenHandleSwiped(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, let view = pan.view else { return }
            let translation = pan.translation(in: view)
            let startY = pan.location(in: view).y - translation.y - view.bounds.minY
            onFullscreenHandleSwipe?(startY, view.bounds.height, CGSize(width: translation.x, height: translation.y))
        }

        func installTwoFingerSwipe(on webView: WKWebView, enabled: Bool) {
            if twoFingerSwipe?.view !== webView {
                removeTwoFingerSwipe()
                let gesture = TwoFingerSwipeGestureRecognizer(target: self, action: #selector(twoFingerSwiped(_:)))
                gesture.delegate = self
                gesture.cancelsTouchesInView = true
                gesture.delaysTouchesBegan = false
                gesture.delaysTouchesEnded = false
                webView.addGestureRecognizer(gesture)
                twoFingerSwipe = gesture
            }
            twoFingerSwipe?.isEnabled = enabled
        }

        func removeTwoFingerSwipe() {
            if let gesture = twoFingerSwipe { gesture.view?.removeGestureRecognizer(gesture) }
            twoFingerSwipe = nil
        }

        private var canOfferNoHistorySwipe: Bool {
            guard let webView = viewModel.webView else { return false }
            return !webView.canGoBack && !UIAccessibility.isVoiceOverRunning && viewModel.manualAdSelection == nil
                && webView.fullscreenState == .notInFullscreen
                && viewModel.currentURL != nil
        }


        func installNoHistorySwipe(on webView: WKWebView, enabled: Bool) {
            if noHistorySwipe?.view !== webView {
                removeNoHistorySwipe()
                let gesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(noHistorySwiped(_:)))
                gesture.edges = .left
                gesture.maximumNumberOfTouches = 1
                gesture.delegate = self
                gesture.delaysTouchesBegan = false
                gesture.delaysTouchesEnded = false
                webView.addGestureRecognizer(gesture)
                noHistorySwipe = gesture
            }
            noHistorySwipe?.isEnabled = enabled && !webView.canGoBack
        }

        func removeNoHistorySwipe() {
            if let gesture = noHistorySwipe { gesture.view?.removeGestureRecognizer(gesture) }
            noHistorySwipe = nil
        }

        @objc private func noHistorySwiped(_ gesture: UIScreenEdgePanGestureRecognizer) {
            let action = BrowserSwipeAction(rawValue: UserDefaults.standard.string(forKey: BrowserSwipePreferences.noHistoryKey) ?? "") ?? .closeTab
            if gesture.state == .began { beginSwipe(direction: .right, action: action) }
            let translation = gesture.translation(in: gesture.view)
            updateSwipe(distance: max(0, translation.x),
                        location: gesture.state == .began || gesture.state == .changed ? gesture.location(in: gesture.view) : nil,
                        in: gesture.view)
            if gesture.state == .ended {
                finishSwipe(valid: canOfferNoHistorySwipe && translation.x > abs(translation.y) * 1.5)
            } else if gesture.state == .cancelled || gesture.state == .failed { finishSwipe(valid: false) }
        }

        @objc private func twoFingerSwiped(_ gesture: TwoFingerSwipeGestureRecognizer) {
            if gesture.state == .began, let direction = gesture.direction {
                beginSwipe(direction: direction, action: BrowserSwipePreferences.action(for: direction))
            }
            updateSwipe(distance: gesture.horizontalDistance, location: gesture.lastLocation, in: gesture.view)
            if gesture.state == .ended { finishSwipe(valid: !UIAccessibility.isVoiceOverRunning && viewModel.manualAdSelection == nil) }
            else if gesture.state == .cancelled || gesture.state == .failed { finishSwipe(valid: false) }
        }

        private func beginSwipe(direction: BrowserSwipeDirection, action: BrowserSwipeAction) {
            guard action != .none else { return }
            let mode = BrowserSwipeExecution(rawValue: UserDefaults.standard.string(forKey: BrowserSwipePreferences.executionKey) ?? "") ?? .release
            let request = BrowserSwipeRequest(direction: direction, action: action, url: viewModel.currentURL,
                                              execution: mode, phase: .dragging)
            activeSwipeID = request.id
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .easeOut(duration: 0.12)) {
                viewModel.swipeActionRequest = request
            }
            if let pan = viewModel.webView?.scrollView.panGestureRecognizer, pan.isEnabled {
                pan.isEnabled = false; pan.isEnabled = true
            }
        }

        private func updateSwipe(distance: CGFloat, location: CGPoint?, in view: UIView?) {
            guard let request = viewModel.swipeActionRequest, request.id == activeSwipeID, request.phase == .dragging else { return }
            let progress = distance / BrowserSwipeRequest.requiredDistance(width: view?.bounds.width ?? 390)
            if request.motion.progress < 1 && progress >= 1 { BrowserSwipeFeedback.selection() }
            // The small hint observes its own motion; the large web container
            // and WKWebView do not redraw for every touch sample.
            request.motion = .init(progress: min(1, max(0, progress)), distance: distance,
                                   verticalFraction: location.map { min(0.9, max(0.1, $0.y / max(1, view?.bounds.height ?? 1))) }
                                    ?? request.motion.verticalFraction,
                                   windowY: location.flatMap { point in view.map { $0.convert(point, to: nil).y } } ?? request.motion.windowY)
        }

        private func finishSwipe(valid: Bool) {
            defer { activeSwipeID = nil }
            guard let request = viewModel.swipeActionRequest, request.id == activeSwipeID else { return }
            guard valid, request.motion.progress >= 1, request.url == viewModel.currentURL else {
                withAnimation(.easeOut(duration: 0.14)) { viewModel.swipeActionRequest = nil }
                return
            }
            request.completedAt = CACurrentMediaTime()
            request.phase = .ready
        }

        func installPageContextMenu(on webView: WKWebView) {
            guard pageContextPress?.view !== webView else { return }
            removePageContextMenu()
            webView.allowsLinkPreview = false
            (webView as? AccessibleWebView)?.selectionPageActions = { [weak self, weak webView] in
                guard let self, let webView, self.viewModel.webView === webView,
                      self.contextResource?.isEditable != true, self.viewModel.manualAdSelection == nil else { return [] }
                return self.pageContextActions(webView: webView)
            }
            let press = UILongPressGestureRecognizer(target: self, action: #selector(pageContextPressed(_:)))
            press.minimumPressDuration = 0.4
            press.allowableMovement = 10
            press.delaysTouchesBegan = false
            press.delaysTouchesEnded = false
            press.delegate = self
            webView.addGestureRecognizer(press)
            pageContextPress = press
        }

        func removePageContextMenu() {
            selectionCheck?.cancel()
            selectionCheck = nil
            if let selectionMenu { selectionMenu.view?.removeInteraction(selectionMenu) }
            selectionMenu = nil
            selectionFrame = nil
            nativeMenuActive = false
            if let web = pageContextPress?.view as? AccessibleWebView, web.navigationDelegate === self {
                web.selectionPageActions = nil
            }
            if let press = pageContextPress { press.view?.removeGestureRecognizer(press) }
            pageContextPress = nil
            pagePressTargetsVideoSpeed = false
            pageContextPopover?.dismiss(animated: false)
            contextResource = nil
        }

        @objc private func markAdvertisementTapped(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let webView = gesture.view as? WKWebView else { return }
            let point = gesture.location(in: webView)
            Task { @MainActor [weak self] in await self?.viewModel.pickAdvertisement(at: point) }
        }

        func markRuntimeDismantled() {
            viewModel.isWebViewRuntimeInstalled = false
        }

        func resyncVideoAwake(on webView: WKWebView) {
            Task { @MainActor [weak self, weak webView] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let webView, self.viewModel.webView === webView else { return }
                let script = "window.__souloVideoScreenAwake?.sync()"
                _ = try? await webView.evaluateCompatibleJavaScript(script, in: nil, contentWorld: .defaultClient)
                for frame in self.viewModel.mediaFrameInfos {
                    _ = try? await webView.evaluateCompatibleJavaScript(script, in: frame, contentWorld: .defaultClient)
                }
                self.refreshVideoAwake()
            }
        }

        private func refreshVideoAwake() {
            let cutoff = ProcessInfo.processInfo.systemUptime - 25
            playingVideoFrames = playingVideoFrames.filter { $0.value >= cutoff }
            let active = !playingVideoFrames.isEmpty && viewModel.webView?.window != nil
            VideoScreenAwakeService.shared.setActive(active, owner: screenAwakeOwner)
            if !playingVideoFrames.isEmpty && videoAwakeTimer == nil {
                videoAwakeTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                    self?.refreshVideoAwake()
                }
            } else if playingVideoFrames.isEmpty {
                videoAwakeTimer?.invalidate()
                videoAwakeTimer = nil
            }
        }

        private func clearVideoAwake() {
            playingVideoFrames.removeAll()
            refreshVideoAwake()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }

            if message.name == WebPageEdgeRuntime.handler {
                guard message.frameInfo.isMainFrame, message.world == WebPageEdgeRuntime.world,
                      let web = message.webView, web === viewModel.webView, provisionalNavigation == nil else { return }
                if let pinned = body["pinnedFooter"] as? Bool {
                    guard let url = body["url"] as? String, web.url?.absoluteString == url else { return }
                    let footer = pinned && (fixedControlBottomInset > 0 || (nativePageViewport && obscuredBottomInset > 0))
                        ? WebPagePinnedFooter(rgb: body["rgb"] as? [Double] ?? [],
                                              height: (body["height"] as? NSNumber)?.doubleValue ?? 0) : nil
                    if viewModel.pinnedFooter != footer { viewModel.pinnedFooter = footer }
                    if let footer, footer.color == nil {
                        pageEdgeSampler.schedule(on: web, model: viewModel)
                    }
                } else if let covers = body["viewportCover"] as? Bool {
                    if viewModel.pageCoversSafeArea != covers { viewModel.pageCoversSafeArea = covers }
                } else {
                    pageEdgeSampler.schedule(on: web, model: viewModel)
                }
                return
            }
            if message.name == WebPageViewportShellRuntime.handler {
                guard message.frameInfo.isMainFrame, message.world == WebPageEdgeRuntime.world,
                      let web = message.webView, web === viewModel.webView, provisionalNavigation == nil,
                      let url = body["url"] as? String, web.url?.absoluteString == url,
                      obscuredBottomInset > 0, viewModel.hasBottomVideoControls,
                      !viewModel.requiresPlayerViewportInset else { return }
                viewModel.requiresPlayerViewportInset = true
                return
            }
            if message.name == "souloPageReady" {
                guard message.webView === viewModel.webView, message.frameInfo.isMainFrame,
                      message.world == .defaultClient, body["visible"] as? Bool == true,
                      provisionalNavigation == nil else { return }
                if let source = message.frameInfo.requestURL, let current = message.webView?.url,
                   !WebEpisodeList.matches(source, current) { return }
                if let preview = viewModel.historyPreview, let source = message.frameInfo.requestURL,
                   !WebEpisodeList.matches(source, preview.url) { return }
                if body["restored"] as? Bool == true, let web = message.webView {
                    // A trusted main-frame pageshow with persisted=true confirms
                    // the original document is live, even if an iframe is busy.
                    restoredFromPageCache = true
                    viewModel.updateLoading(false)
                    (web as? AccessibleWebView)?.revealRestoredDocument()
                }
                viewModel.markPageContentVisible()
                if let web = message.webView {
                    updatePageEndBackdrop(on: web.scrollView)
                    pageEdgeSampler.schedule(on: web, model: viewModel)
                }
                return
            }

            if message.name == "souloNestedPageScroll" {
                guard let web = message.webView, web === viewModel.webView, message.frameInfo.isMainFrame,
                      message.world == .defaultClient, provisionalNavigation == nil,
                      !UIAccessibility.isVoiceOverRunning, !isUserZooming else { return }
                if let offset = body["leadingOffset"] as? Double { followNestedPageStart(offset, on: web) }
                if let compact = body["compact"] as? Bool { setScrollingUpIfNeeded(compact) }
                if let collapsed = body["topBarsCollapsed"] as? Bool { setTopBarsCollapsedIfNeeded(collapsed) }
                return
            }

            if message.name == "souloMediaFrame" {
                guard message.webView === viewModel.webView,
                      message.world == .defaultClient else { return }
                if message.frameInfo.isMainFrame {
                    if body["history"] as? Bool == true, let webView = message.webView {
                        viewModel.mainFrameDidPop(in: webView)
                        viewModel.finishHistoryPreview()
                        viewModel.mediaSession.finishNavigation()
                    }
                    return
                }
                if body["shown"] as? Bool != true || body["restored"] as? Bool == true {
                    viewModel.registerMediaFrame(message.frameInfo)
                }
                if body["shown"] as? Bool == true, let webView = message.webView {
                    let url = (body["url"] as? String).flatMap(URL.init(string:))
                    viewModel.historyFrameDidShow(in: webView, url: url, isHistoryTraversal: body["history"] as? Bool == true)
                }
                return
            }

            if message.name == "souloVideoAwake" {
                guard message.webView === viewModel.webView, message.world == .defaultClient,
                      let id = body["id"] as? String, !id.isEmpty, id.count < 80,
                      let active = body["active"] as? Bool else { return }
                if active { playingVideoFrames[id] = ProcessInfo.processInfo.systemUptime }
                else { playingVideoFrames.removeValue(forKey: id) }
                refreshVideoAwake()
                return
            }

            if message.name == "souloContextResource" {
                guard message.webView === viewModel.webView, message.world == .defaultClient else { return }
                if body["clear"] as? Bool == true {
                    contextResource = nil
                    return
                }
                let link = (body["linkURL"] as? String).flatMap(URL.init(string:))
                let token = body["videoToken"] as? String
                let video = token.flatMap { token in
                    token.isEmpty || token.count > 80 ? nil : ContextVideo(
                        token: token,
                        frame: message.frameInfo, rate: body["videoRate"] as? Double ?? 1
                    )
                }
                contextResource = PageContextHit(
                    linkURL: link, image: (body["image"] as? [String: Any]).flatMap(WebContextResource.init(dictionary:)),
                    resource: (body["resource"] as? [String: Any]).flatMap(WebContextResource.init(dictionary:)),
                    video: video, frame: message.frameInfo, isEditable: body["editable"] as? Bool == true,
                    textHit: body["textHit"] as? Bool == true
                )
                return
            }

            if message.name == BrowserNavigationGesture.handler {
                guard message.world.name == BrowserNavigationGesture.world.name,
                      let webView = message.webView, let parent = viewModel.webView,
                      webView === parent || webView.isDescendant(of: parent),
                      let url = message.frameInfo.requestURL else { return }
                viewModel.recordDocumentInteraction(in: parent)
                viewModel.mediaSession.allowUserNavigation()
                // The edge touch also reaches the page as pointerdown before WebKit takes over.
                viewModel.cancelBackwardTraversal(preservingEdgeTouch: body["activation"] as? Bool != true)
                let destinations = (body["destinations"] as? [String] ?? []).prefix(16).compactMap { raw -> URL? in
                    guard raw.count <= 8192, let target = URL(string: raw),
                          ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { return nil }
                    return target
                }
                let linkURL = (body["linkURL"] as? String).flatMap { raw in
                    destinations.first { $0.absoluteString == raw }
                }
                navigationGesture = (ObjectIdentifier(webView), url, message.frameInfo.isMainFrame, ProcessInfo.processInfo.systemUptime,
                    destinations, linkURL, body["form"] as? Bool ?? false, body["activation"] as? Bool ?? false)
                if body["newTab"] as? Bool == true, let target = destinations.first {
                    newTabGesture = (ObjectIdentifier(webView), url, target, ProcessInfo.processInfo.systemUptime)
                } else { newTabGesture = nil }
                BrowserStartupTrace.mark("navigation_gesture", detail: "event=\(body["event"] ?? "") source=\(url.host ?? "")\(url.path) main=\(webView === parent) landing=\(body["videoLanding"] as? String != nil) observed=\(body["videoObserved"] ?? "none") handoff=\(body["videoPlayback"] ?? "none")")
                if body["event"] as? String == "click", url.host == "m.baidu.com", url.path == "/video/page" {
                    traceMedia(in: webView, stage: "control_click")
                }
                return
            }

            if message.name == WebEpisodeRuntime.handler {
                guard message.webView === viewModel.webView, message.frameInfo.isMainFrame,
                      message.world.name == WebEpisodeRuntime.world.name,
                      let currentURL = viewModel.webView?.url,
                      let reported = body["pageURL"] as? String, let reportedURL = URL(string: reported),
                      WebEpisodeList.matches(reportedURL, currentURL) else { return }
                if let action = body["action"] as? String {
                    if action == "refresh", let webView = message.webView { refreshSiteEpisodeData(on: webView) }
                    if action == "dockVisibility", let visible = body["visible"] as? Bool,
                       viewModel.episodeDockVisible != visible {
                        viewModel.episodeDockVisible = visible
                    }
                    if action == "open", let webView = message.webView { presentEpisodePicker(on: webView) }
                    if action == "position", let edge = body["edge"] as? String, ["left", "right"].contains(edge),
                       let fraction = body["fraction"] as? Double, fraction.isFinite, (0...1).contains(fraction) {
                        UserDefaults.standard.set(edge, forKey: "web_episode_dock_edge")
                        UserDefaults.standard.set(fraction, forKey: "web_episode_dock_fraction")
                    }
                    return
                }
                viewModel.episodeList = WebEpisodeList.parse(body, pageURL: currentURL)
                if let webView = message.webView {
                    refreshConfiguredVideo(on: webView)
                    synchronizeVideoEpisodeAvailability(on: webView)
                    refreshSiteEpisodeData(on: webView)
                }
                return
            }

            if message.name == WebVideoOrientationRuntime.handler {
                guard message.webView === viewModel.webView,
                      message.world.name == WebVideoOrientationRuntime.world.name,
                      let action = body["action"] as? String,
                      let token = body["token"] as? String, token.count <= 80 else { return }
                let visibleSourceChanged = action == "inlineSourceChanged" && inlineVideoTokens.contains(token)
                if visibleSourceChanged || action == "inlineVideoUnavailable", VideoPlaybackPreferences.preloadsVideo() {
                    WebVideoPreloader.shared.interrupted(in: message.webView, token: token, id: nil, invalidate: true)
                }
                if (action == "toolsOpened" || action == "inlineVideoAvailable" || visibleSourceChanged
                    || (action == "sourceReady" && inlineVideoTokens.contains(token))),
                    !token.isEmpty, let webView = message.webView,
                    VideoPlaybackPreferences.preloadsVideo(), viewModel.mediaSession.isActive,
                    unifiedVideoPlayerTask == nil, viewModel.webVideoPlayback == nil {
                    WebVideoPreloader.shared.inline(in: webView, frame: message.frameInfo, token: token,
                        explicit: action == "toolsOpened")
                }
                switch action {
                case "preloadResume":
                    WebVideoPreloader.shared.resume(in: message.webView, id: body["id"] as? String)
                case "preloadInterrupted", "preloadInvalidated":
                    WebVideoPreloader.shared.interrupted(in: message.webView, token: token, id: body["id"] as? String,
                                                        invalidate: action == "preloadInvalidated")
                case "toolsOpened":
                    guard !token.isEmpty, let webView = message.webView else { return }
                    recordVideoToolsUse(on: webView)
                case "holdSpeedCandidate":
                    pagePressTargetsVideoSpeed = true
                    selectionCheck?.cancel()
                case "holdSpeed", "holdSpeedEnd":
                    guard let reported = body["pageURL"] as? String,
                          var source = URLComponents(string: reported),
                          let frameURL = message.frameInfo.requestURL,
                          var frame = URLComponents(url: frameURL, resolvingAgainstBaseURL: false) else { return }
                    source.fragment = nil; frame.fragment = nil
                    guard source.url == frame.url else { return }
                    if action == "holdSpeed", let rate = body["rate"] as? Double {
                        let wasHolding = viewModel.videoHoldSpeed != nil
                        viewModel.updateVideoHoldSpeed(rate, token: token)
                        if !wasHolding, viewModel.videoHoldSpeed != nil, let webView = message.webView {
                            recordVideoToolsUse(on: webView)
                        }
                    } else if action == "holdSpeedEnd", let rate = body["rate"] as? Double {
                        viewModel.endVideoHoldSpeed(token: token, restoredRate: rate)
                    }
                case "bottomControls":
                    guard message.frameInfo.isMainFrame, let needed = body["needed"] as? Bool else { return }
                    if viewModel.hasBottomVideoControls != needed {
                        viewModel.hasBottomVideoControls = needed
                        if let web = message.webView { reapplyToolbarInsets(on: web) }
                    }
                case "ready":
                    guard let webView = message.webView else { return }
                    viewModel.registerMediaFrame(message.frameInfo)
                    webView.evaluateCompatibleJavaScript("window.__souloVideoOrientation?.refreshInlineAvailability?.();", in: message.frameInfo,
                        in: WebVideoOrientationRuntime.world, completionHandler: nil)
                    refreshConfiguredVideo(on: webView)
                    synchronizeVideoTools(enabled: VideoPlaybackPreferences.showsTools(), on: webView, in: message.frameInfo)
                    let source = "window.__souloVideoOrientation?.setEpisodesAvailable(\(viewModel.episodeList != nil));"
                    webView.evaluateCompatibleJavaScript(source, in: message.frameInfo, in: WebVideoOrientationRuntime.world, completionHandler: nil)
                    synchronizeVideoControlScale(on: webView, in: message.frameInfo)
                case "viewport":
                    guard message.frameInfo.isMainFrame, let webView = message.webView,
                          let scale = body["scale"] as? Double, scale.isFinite, scale > 0,
                          let zoom = body["zoom"] as? Double, zoom.isFinite,
                          abs(zoom - Double(viewModel.pageZoom)) < 0.0001,
                          let reported = body["url"] as? String,
                          var source = URLComponents(string: reported),
                          let current = webView.url,
                          var destination = URLComponents(url: current, resolvingAgainstBaseURL: false) else { return }
                    source.fragment = nil; destination.fragment = nil
                    guard source.url == destination.url else { return }
                    applyVideoControlScale(scale, zoom: zoom, on: webView)
                case "episodes":
                    if let webView = message.webView { presentEpisodePicker(on: webView) }
                case "settings":
                    viewModel.showVideoSettings = true
                case "toolbarVideos":
                    guard provisionalNavigation == nil, let items = body["items"] as? [[String: Any]], message.webView != nil else { return }
                    viewModel.updateToolbarVideos(frameID: token, frame: message.frameInfo, items: items)
                case "sourceReady":
                    guard !token.isEmpty, let webView = message.webView else { return }
                    viewModel.registerMediaFrame(message.frameInfo)
                    if #available(iOS 26.0, *), !message.frameInfo.isMainFrame,
                       provisionalNavigation == nil, let url = message.frameInfo.requestURL {
                        webView.callAsyncJavaScript("globalThis.__souloViewportShell?.noteMediaFrame(url);",
                            arguments: ["url": url.absoluteString], in: nil, in: WebPageEdgeRuntime.world,
                            completionHandler: nil)
                    }
                    refreshConfiguredVideo(on: webView)
                case "inlineVideoAvailable":
                    guard !token.isEmpty else { return }
                    inlineVideoTokens.insert(token)
                    hasShownInlineVideo = true
                    configuredVideoProbe?.cancel()
                    clearConfiguredVideo(on: message.webView)
                case "fallbackPlacement":
                    guard token == configuredVideoToken, viewModel.configuredVideo != nil,
                          body["placementID"] as? String == configuredVideoControlID,
                          inlineVideoTokens.isEmpty, !hasShownInlineVideo else { return }
                    viewModel.configuredVideoUsesInlineControl = body["anchored"] as? Bool == true
                case "fallbackPlayer":
                    guard token == configuredVideoToken, let webView = message.webView,
                          body["placementID"] as? String == configuredVideoControlID,
                          inlineVideoTokens.isEmpty, !hasShownInlineVideo else { return }
                    playConfiguredVideo(on: webView)
                case "inlineVideoUnavailable":
                    inlineVideoTokens.remove(token)
                    if let webView = message.webView { refreshConfiguredVideo(on: webView) }
                case "miniFailed":
                    viewModel.videoOrientationError = ToolText.text("media_pip_unavailable")
                case "miniPlayer":
                    guard !token.isEmpty, let webView = message.webView else { return }
                    presentUnifiedVideoPlayer(on: webView, frame: message.frameInfo, token: token,
                                              initialLandscape: body["landscape"] as? Bool, autoplay: true, miniPlayer: true)
                case "fullscreenPlayer":
                    guard let webView = message.webView else { return }
                    presentUnifiedVideoPlayer(on: webView, frame: message.frameInfo, token: token,
                                              initialLandscape: body["landscape"] as? Bool,
                                              autoplay: body["play"] as? Bool)
                case "nativeFullscreen":
                    guard !token.isEmpty else { return }
                    let newSession = nativeVideoFullscreenToken != token
                    if newSession { pendingFullscreenPlaybackFrame = nil }
                    nativeVideoFullscreenToken = token
                    #if SOULO_ACCEPTANCE
                    NSLog("[SouloVideoTakeover] native enabled:%d", VideoPlaybackPreferences.takesOverWebPlayers())
                    #endif
                    // Sites keep their AVKit/MSE playback unless the user has
                    // explicitly enabled automatic takeover in Video Settings.
                    guard VideoPlaybackPreferences.takesOverWebPlayers(), let webView = message.webView,
                          webView.url?.scheme != "webkit-extension",
                          message.frameInfo.requestURL?.scheme != "webkit-extension",
                          message.frameInfo.securityOrigin.protocol != "webkit-extension" else { return }
                    if let directVideoDocumentURL, directVideoDocumentURL == webView.url { return }
                    if newSession, body["playing"] as? Bool == false {
                        pendingFullscreenPlaybackFrame = message.frameInfo
                    }
                    let landscape = body["landscape"] as? Bool
                    if let scene = webView.window?.windowScene {
                        videoFullscreenOrientation.prepare(token: token, scene: scene,
                            prefersLandscape: landscape ?? scene.interfaceOrientation.isLandscape, nativeWebKit: true, sourceView: webView)
                    }
                    presentUnifiedVideoPlayer(on: webView, frame: message.frameInfo, token: token,
                                              initialLandscape: landscape, automatic: true)
                case "nativePlayback":
                    // AVKit can open before the first playlist is available.
                    // Retry once on actual playback, only in the original frame.
                    guard nativeVideoFullscreenToken == token, body["playing"] as? Bool == true,
                          let frame = pendingFullscreenPlaybackFrame, let webView = message.webView else { return }
                    pendingFullscreenPlaybackFrame = nil
                    presentUnifiedVideoPlayer(on: webView, frame: frame, token: token,
                                              initialLandscape: body["landscape"] as? Bool, automatic: true)
                case "nativeFullscreenEnd":
                    guard nativeVideoFullscreenToken == token else { return }
                    nativeVideoFullscreenToken = nil
                    pendingFullscreenPlaybackFrame = nil
                    videoFullscreenOrientation.nativeFullscreenEnded()
                case "speed":
                    if let webView = message.webView {
                        presentVideoRateMenu(for: token, frame: message.frameInfo, currentRate: body["rate"] as? Double ?? 1, on: webView)
                    }
                case "download":
                    guard let webView = message.webView else { return }
                    downloadVideo(on: webView, frame: message.frameInfo, token: token)
                case "prepare":
                    if let scene = message.webView?.window?.windowScene {
                        videoFullscreenOrientation.prepare(
                            token: token,
                            scene: scene,
                            prefersLandscape: body["landscape"] as? Bool ?? true,
                            nativeWebKit: body["native"] as? Bool ?? false,
                            sourceView: message.webView
                        )
                    }
                case "begin":
                    videoFullscreenOrientation.begin(token: token) { [weak self] error in
                        self?.viewModel.videoOrientationError = error.localizedDescription
                    }
                case "end", "failed":
                    if !videoFullscreenOrientation.handingOff || action == "failed" { videoFullscreenOrientation.end(token: token) }
                    if action == "failed" { viewModel.videoOrientationError = ToolText.text("media_fullscreen_unavailable") }
                default: break
                }
                return
            }

            if message.name == ManualAdBlockRuntime.handler {
                guard message.frameInfo.isMainFrame, message.webView === viewModel.webView,
                      message.world.name == ManualAdBlockRuntime.world.name else { return }
                viewModel.receiveManualAdSelection(body)
                return
            }

            if message.name == "souloExtensionInstaller" {
                guard message.frameInfo.isMainFrame, message.world == .page,
                      message.webView === viewModel.webView else { return }
                handleExtensionInstallRequest(body, webView: message.webView)
                return
            }

            if message.name == "souloAdBlocker" {
                guard message.webView === viewModel.webView, message.world == .page,
                      message.webView?.configuration.websiteDataStore.isPersistent == true else { return }
                let host = (body["host"] as? String) ?? viewModel.currentURL?.host
                let trackerHosts = body["trackerHosts"] as? [String] ?? []
                guard !trackerHosts.isEmpty else { return }
                Task { @MainActor in
                    PrivacyProtectionService.shared.recordTrackerHosts(trackerHosts, for: host)
                }
                return
            }

            guard message.name == "souloPrivacy", message.webView === viewModel.webView,
                  message.world == .page,
                  message.webView?.configuration.websiteDataStore.isPersistent == true else { return }
            let type = body["type"] as? String ?? ""
            let host = (body["host"] as? String) ?? viewModel.currentURL?.host
            Task { @MainActor in
                switch type {
                case "trackerScan", "resourceObserved":
                    let observations = self.resourceObservations(from: body["observations"])
                    PrivacyProtectionService.shared.recordResourceObservations(observations, for: viewModel.currentURL)
                    PrivacyProtectionService.shared.recordTrackerHosts(body["trackerHosts"] as? [String] ?? [], for: host)
                case "cookieBanner":
                    PrivacyProtectionService.shared.recordCookieBannerActions(SafeNumericValue.eventCount(body["actionCount"]) ?? 0, for: host)
                default:
                    break
                }
            }
        }

        private func handleExtensionInstallRequest(_ body: [String: Any], webView: WKWebView?) {
            guard let webView, let url = webView.url,
                  body["pageURL"] as? String == url.absoluteString,
                  WebExtensionStoreLinkResolver.canInstall(from: url) else {
                return
            }
            let value = url.absoluteString
            if body["action"] as? String == "status" {
                let identity = WebExtensionPackageIdentity.value(manifest: [:], source: url)
                let installed = identity.map { key in
                    BrowserExtensionService.shared.webExtensions.contains { $0.packageIdentity == key }
                } ?? false
                Task { @MainActor [weak webView] in
                    guard let webView, webView.url == url else { return }
                    _ = try? await webView.callAsyncJavaScript(
                        "window.__souloSetExtensionInstallStatus?.(pageURL, installed);",
                        arguments: ["pageURL": value, "installed": installed], in: nil, contentWorld: .page)
                }
                return
            }
            NotificationCenter.default.post(
                name: .webExtensionStoreInstallRequested,
                object: viewModel,
                userInfo: ["url": value]
            )
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage,
            replyHandler: @escaping (Any?, String?) -> Void
        ) {
            if ["souloUserScriptXHR", "souloUserScriptAPI"].contains(message.name),
               message.frameInfo.isMainFrame,
               message.webView?.configuration.websiteDataStore.isPersistent == true,
               !UserDefaults.standard.bool(forKey: "is_incognito"),
               let body = message.body as? [String: Any],
               let script = authorizedUserScript(for: body, pageURL: message.webView?.url) {
                if message.name == "souloUserScriptAPI" {
                    let action = body["action"] as? String
                    var downloadKey: String?
                    if action == "download" || action == "abortDownload" {
                        guard script.hasGrant("GM_download", "GM.download"),
                              let requestID = body["__souloDownloadID"] as? String,
                              !requestID.isEmpty, requestID.count <= 180 else {
                            replyHandler(nil, "Invalid or unauthorized UserScript download")
                            return
                        }
                        let key = script.id.uuidString + ":" + requestID
                        if action == "abortDownload" {
                            if let itemID = userScriptDownloads.cancel(key) {
                                DownloadManagerService.shared.markCanceled(id: itemID)
                                BackgroundDownloadService.shared.abandon(id: itemID)
                            }
                            replyHandler(true, nil)
                            return
                        }
                        guard userScriptDownloads.begin(key) else {
                            replyHandler(nil, "Duplicate or excessive UserScript download")
                            return
                        }
                        downloadKey = key
                    }
                    Task { @MainActor in
                        defer { if let downloadKey { self.userScriptDownloads.finish(downloadKey) } }
                        await self.handleUserScriptAPI(
                            body,
                            script: script,
                            webView: message.webView,
                            replyHandler: replyHandler
                        )
                    }
                    return
                }
                guard script.allowsXMLHTTPRequests else {
                    replyHandler(nil, "Unauthorized UserScript request")
                    return
                }
                guard let requestID = body["__souloRequestID"] as? String, !requestID.isEmpty, requestID.count <= 180 else {
                    replyHandler(nil, "Invalid UserScript request identifier")
                    return
                }
                let key = script.id.uuidString + ":" + requestID
                if body["action"] as? String == "abort" {
                    userScriptRequests[key]?.cancel()
                    replyHandler(true, nil)
                    return
                }
                guard userScriptRequests[key] == nil,
                      userScriptRequests.count < UserScriptHTTPBridge.maximumConcurrentRequests else {
                    replyHandler(nil, "Duplicate or excessive UserScript request")
                    return
                }
                let token = userScriptBridgeToken
                let webView = message.webView
                let pageURL = webView?.url
                let reportProgress: @MainActor @Sendable (UserScriptHTTPBridge.Progress) -> Void = { [weak self, weak webView] progress in
                    guard let self, let webView, self.userScriptBridgeToken == token,
                          self.userScriptRequests[key] != nil,
                          (webView.navigationDelegate as? Coordinator) === self,
                          BrowserExtensionService.shared.userScript(id: script.id)?.isEnabled == true,
                          let source = UserScriptRuntime.networkProgressScript(progress,
                            scriptID: script.id, requestID: requestID, bridgeToken: token) else { return }
                    webView.evaluateJavaScript(source, completionHandler: { _, _ in })
                }
                userScriptRequests[key] = Task { @MainActor [weak self] in
                    defer { self?.userScriptRequests[key] = nil }
                    do {
                        replyHandler(
                            try await UserScriptHTTPBridge.response(
                                for: body,
                                script: script,
                                pageURL: pageURL,
                                onProgress: { progress in await reportProgress(progress) }
                            ),
                            nil
                        )
                    } catch {
                        let code = (error as NSError).code
                        if (error as NSError).domain == NSURLErrorDomain && code == NSURLErrorTimedOut {
                            replyHandler(["__souloErrorType": "timeout", "message": error.localizedDescription], nil)
                        } else if error is CancellationError || (error as NSError).domain == NSURLErrorDomain && code == NSURLErrorCancelled {
                            replyHandler(["__souloErrorType": "abort", "message": error.localizedDescription], nil)
                        } else { replyHandler(nil, error.localizedDescription) }
                    }
                }
                return
            }
            if ["souloUserScriptXHR", "souloUserScriptAPI"].contains(message.name) {
                replyHandler(nil, "Unauthorized UserScript request")
                return
            }
            guard message.name == "souloDownload",
                  let body = message.body as? [String: Any] else {
                replyHandler(nil, "Invalid download message")
                return
            }
            let originatingPage = message.frameInfo.isMainFrame
                ? WebVideoHistoryEntry.webURL(message.frameInfo.requestURL) ?? message.webView.flatMap { downloadSourcePage(in: $0) }
                : message.webView.flatMap { downloadSourcePage(in: $0) }
            Task { @MainActor [weak self] in
                self?.handlePageDownloadMessage(body, originatingPage: originatingPage, replyHandler: replyHandler)
            }
        }

        @MainActor
        private func authorizedUserScript(
            for body: [String: Any],
            pageURL: URL?
        ) -> UserScriptRecord? {
            guard body["__souloToken"] as? String == userScriptBridgeToken,
                  let rawScriptID = body["__souloScriptID"] as? String,
                  let scriptID = UUID(uuidString: rawScriptID),
                  let script = BrowserExtensionService.shared.userScript(id: scriptID),
                  script.isEnabled,
                  script.allowsNormalTabs,
                  let pageURL,
                  UserScriptURLMatcher.matches(url: pageURL, patterns: script.matchPatterns),
                  !UserScriptURLMatcher.matches(url: pageURL, patterns: script.excludePatterns ?? []) else {
                return nil
            }
            return script
        }

        @MainActor
        private func handleUserScriptAPI(
            _ body: [String: Any],
            script: UserScriptRecord,
            webView: WKWebView?,
            replyHandler: @escaping (Any?, String?) -> Void
        ) async {
            do {
                let service = BrowserExtensionService.shared
                let mutationID = body["__souloMutationID"] as? String ?? ""
                switch body["action"] as? String {
                case "getStorageSnapshot" where script.hasGrant(
                    "GM_getValue", "GM.getValue", "GM_getValues", "GM.getValues",
                    "GM_listValues", "GM.listValues", "GM_addValueChangeListener", "GM.addValueChangeListener"
                ):
                    replyHandler(service.storageSnapshot(scriptID: script.id), nil)
                    return
                case "reportError":
                    guard let message = body["message"] as? String else { throw BrowserExtensionError.invalidStorageValue }
                    service.reportUserScriptError(message, scriptID: script.id)
                case "setValue" where script.hasGrant("GM_setValue", "GM.setValue"):
                    guard let key = body["key"] as? String,
                          let value = body["value"] as? String else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    try service.setStoredValues([key: value], scriptID: script.id, origin: userScriptBridgeToken, mutationID: mutationID)
                case "deleteValue" where script.hasGrant("GM_deleteValue", "GM.deleteValue"):
                    guard let key = body["key"] as? String else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    try service.deleteStoredValuesPersisting(forKeys: [key], scriptID: script.id, origin: userScriptBridgeToken, mutationID: mutationID)
                case "setValues" where script.hasGrant("GM_setValues", "GM.setValues"):
                    guard let values = body["values"] as? [String: String] else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    try service.setStoredValues(values, scriptID: script.id, origin: userScriptBridgeToken, mutationID: mutationID)
                case "deleteValues" where script.hasGrant("GM_deleteValues", "GM.deleteValues"):
                    guard let keys = body["keys"] as? [String] else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    try service.deleteStoredValuesPersisting(forKeys: keys, scriptID: script.id, origin: userScriptBridgeToken, mutationID: mutationID)
                case "setClipboard" where script.hasGrant("GM_setClipboard", "GM.setClipboard"):
                    guard let value = body["value"] as? String else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    UIPasteboard.general.string = value
                case "registerMenuCommand" where script.hasGrant(
                    "GM_registerMenuCommand", "GM.registerMenuCommand"
                ):
                    guard let id = (body["id"] as? String)?.prefix(180),
                          let title = (body["title"] as? String)?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .prefix(120),
                          !id.isEmpty, !title.isEmpty else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    viewModel.registerUserScriptMenuCommand(
                        id: String(id),
                        scriptID: script.id,
                        scriptName: script.name,
                        title: String(title),
                        action: (body["souloAction"] as? String).flatMap(UserScriptMenuCommand.Action.init(rawValue:))
                    )
                case "unregisterMenuCommand" where script.hasGrant(
                    "GM_unregisterMenuCommand", "GM.unregisterMenuCommand"
                ):
                    guard let id = body["id"] as? String else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    viewModel.unregisterUserScriptMenuCommand(id: id, scriptID: script.id)
                case "openInTab" where script.hasGrant("GM_openInTab", "GM.openInTab"):
                    guard let url = resolvedUserScriptURL(body["url"], relativeTo: webView?.url),
                          ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                        throw WebResourceDownloadError.invalidResponse
                    }
                    NotificationCenter.default.post(
                        name: .openInNewTab,
                        object: nil,
                        userInfo: [
                            "url": url,
                            "switchTo": body["active"] as? Bool ?? true,
                            "userScriptTabID": body["id"] as? String ?? ""
                        ]
                    )
                case "closeTab" where script.hasGrant("GM_openInTab", "GM.openInTab"):
                    guard let id = body["id"] as? String, !id.isEmpty else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    NotificationCenter.default.post(
                        name: .closeUserScriptTab,
                        object: nil,
                        userInfo: ["userScriptTabID": id]
                    )
                case "closeCurrentTab" where script.hasGrant("GM_closeTab", "GM.closeTab"):
                    NotificationCenter.default.post(
                        name: .closeUserScriptCurrentTab,
                        object: viewModel
                    )
                case "focusCurrentTab" where script.hasGrant("GM_focusTab", "GM.focusTab"):
                    NotificationCenter.default.post(
                        name: .focusUserScriptCurrentTab,
                        object: viewModel
                    )
                case "download" where script.hasGrant("GM_download", "GM.download"):
                    guard let url = resolvedUserScriptURL(body["url"], relativeTo: webView?.url),
                          UserScriptHTTPBridge.isAllowedTarget(
                            url,
                            script: script,
                            pageURL: webView?.url
                          ) else {
                        throw WebResourceDownloadError.invalidResponse
                    }
                    let rawPreferredName = (body["name"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let preferredName = rawPreferredName.isEmpty ? nil : rawPreferredName
                    let fileURL = try await WebResourceDownloadService.shared.download(
                        url,
                        preferredFilename: preferredName,
                        pageURL: webView?.url,
                        webView: webView,
                        fallbackBaseName: script.name,
                        userScriptPolicy: UserScriptDownloadPolicy(script: script, pageURL: webView?.url),
                        onStart: { [weak self] itemID in
                            let key = script.id.uuidString + ":" + (body["__souloDownloadID"] as? String ?? "")
                            guard self?.userScriptDownloads.attach(itemID, to: key) == true else {
                                DownloadManagerService.shared.markCanceled(id: itemID)
                                BackgroundDownloadService.shared.abandon(id: itemID)
                                return
                            }
                        }
                    )
                    replyHandler(["success": true, "name": fileURL.lastPathComponent], nil)
                    return
                case "getResource" where script.hasGrant(
                    "GM_getResourceText", "GM.getResourceText",
                    "GM_getResourceURL", "GM.getResourceUrl", "GM.getResourceURL"
                ):
                    guard let name = body["name"] as? String else {
                        throw WebResourceDownloadError.invalidResponse
                    }
                    let response = try await UserScriptHTTPBridge.resourceResponse(
                        named: name, script: script, pageURL: webView?.url
                    )
                    replyHandler(response, nil)
                    return
                case "saveTab" where script.hasGrant("GM_saveTab", "GM.saveTab"):
                    guard let value = body["value"] as? String else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    try UserScriptTabStore.shared.save(
                        value,
                        scriptID: script.id,
                        tabID: userScriptTabIdentifier
                    )
                case "getTab" where script.hasGrant("GM_getTab", "GM.getTab"):
                    replyHandler(
                        UserScriptTabStore.shared.value(
                            scriptID: script.id,
                            tabID: userScriptTabIdentifier
                        ),
                        nil
                    )
                    return
                case "getTabs" where script.hasGrant("GM_getTabs", "GM.getTabs"):
                    replyHandler(UserScriptTabStore.shared.allValues(scriptID: script.id), nil)
                    return
                case "cookieList" where script.hasGrant("GM_cookie", "GM.cookie"):
                    guard let webView else { throw WebResourceDownloadError.invalidResponse }
                    let cookies = await allCookies(in: webView)
                    let details = body["details"] as? [String: Any] ?? [:]
                    replyHandler(
                        cookies
                            .filter { matchesCookie($0, details: details, pageURL: webView.url) }
                            .map(cookieDictionary),
                        nil
                    )
                    return
                case "cookieSet" where script.hasGrant("GM_cookie", "GM.cookie"):
                    guard let webView,
                          let details = body["details"] as? [String: Any],
                          let cookie = makeCookie(from: details, pageURL: webView.url) else {
                        throw BrowserExtensionError.invalidStorageValue
                    }
                    await setCookie(cookie, in: webView)
                case "cookieDelete" where script.hasGrant("GM_cookie", "GM.cookie"):
                    guard let webView else { throw WebResourceDownloadError.invalidResponse }
                    let details = body["details"] as? [String: Any] ?? [:]
                    for candidate in await allCookies(in: webView)
                    where matchesCookie(candidate, details: details, pageURL: webView.url) {
                        await deleteCookie(candidate, in: webView)
                    }
                default:
                    replyHandler(nil, "Unsupported or unauthorized UserScript API")
                    return
                }
                if ["setValue", "setValues", "deleteValue", "deleteValues"].contains(body["action"] as? String ?? "") {
                    replyHandler(service.storageSnapshot(scriptID: script.id, origin: userScriptBridgeToken, mutationID: mutationID), nil)
                } else { replyHandler(true, nil) }
            } catch {
                replyHandler(nil, error.localizedDescription)
            }
        }

        @MainActor
        private var userScriptTabIdentifier: String {
            viewModel.userScriptTabID
        }

        private func resolvedUserScriptURL(_ value: Any?, relativeTo baseURL: URL?) -> URL? {
            guard let rawValue = value as? String,
                  let url = URL(string: rawValue, relativeTo: baseURL)?.absoluteURL else { return nil }
            return url
        }

        private func allCookies(in webView: WKWebView) async -> [HTTPCookie] {
            await withCheckedContinuation { continuation in
                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies {
                    continuation.resume(returning: $0)
                }
            }
        }

        private func setCookie(_ cookie: HTTPCookie, in webView: WKWebView) async {
            await withCheckedContinuation { continuation in
                webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) {
                    continuation.resume()
                }
            }
        }

        private func deleteCookie(_ cookie: HTTPCookie, in webView: WKWebView) async {
            await withCheckedContinuation { continuation in
                webView.configuration.websiteDataStore.httpCookieStore.delete(cookie) {
                    continuation.resume()
                }
            }
        }

        private func matchesCookie(
            _ cookie: HTTPCookie,
            details: [String: Any],
            pageURL: URL?
        ) -> Bool {
            guard let host = pageURL?.host?.lowercased() else { return false }
            let domain = cookie.domain.lowercased().trimmingCharacters(
                in: CharacterSet(charactersIn: ".")
            )
            guard host == domain || host.hasSuffix(".\(domain)") else { return false }
            if let name = details["name"] as? String, cookie.name != name { return false }
            if let path = details["path"] as? String, cookie.path != path { return false }
            if let requestedDomain = (details["domain"] as? String)?.lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: ".")),
               domain != requestedDomain { return false }
            return true
        }

        private func makeCookie(from details: [String: Any], pageURL: URL?) -> HTTPCookie? {
            guard let pageURL,
                  let host = pageURL.host?.lowercased(),
                  let rawName = details["name"] as? String,
                  !rawName.isEmpty,
                  let value = details["value"] as? String else { return nil }
            let requestedDomain = ((details["domain"] as? String) ?? host)
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard host == requestedDomain || host.hasSuffix(".\(requestedDomain)") else { return nil }
            let rawPath = details["path"] as? String ?? ""
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: rawName,
                .value: value,
                .domain: requestedDomain,
                .path: rawPath.isEmpty ? "/" : rawPath
            ]
            if details["secure"] as? Bool == true { properties[.secure] = "TRUE" }
            if let expiration = details["expirationDate"] as? Double {
                properties[.expires] = Date(timeIntervalSince1970: expiration)
            }
            return HTTPCookie(properties: properties)
        }

        private func cookieDictionary(_ cookie: HTTPCookie) -> [String: Any] {
            var result: [String: Any] = [
                "name": cookie.name,
                "value": cookie.value,
                "domain": cookie.domain,
                "path": cookie.path,
                "secure": cookie.isSecure,
                "session": cookie.isSessionOnly,
                "httpOnly": cookie.isHTTPOnly
            ]
            if let expiration = cookie.expiresDate {
                result["expirationDate"] = expiration.timeIntervalSince1970
            }
            return result
        }

        @MainActor
        private func handlePageDownloadMessage(
            _ body: [String: Any],
            originatingPage: URL?,
            replyHandler: @escaping (Any?, String?) -> Void
        ) {
            let type = body["type"] as? String ?? ""
            guard let transferID = body["downloadID"] as? String,
                  !transferID.isEmpty else {
                replyHandler(nil, "Missing download identifier")
                return
            }
            let suggestedFilename = (body["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let filename = suggestedFilename.flatMap { $0.isEmpty ? nil : $0 } ?? "Download"
            let manager = DownloadManagerService.shared

            switch type {
            case "started":
                if let existing = pageDownloadTransfers.removeValue(forKey: transferID) {
                    try? existing.fileHandle.close()
                    manager.markCanceled(id: existing.itemID)
                }
                let sourceURL = (body["sourceURL"] as? String).flatMap(URL.init(string:))
                let (item, fileURL) = manager.beginDownload(
                    suggestedFilename: filename,
                    sourceURL: sourceURL,
                    originatingPageURL: originatingPage,
                    startedInPrivateBrowsing: viewModel.webView.map { !$0.configuration.websiteDataStore.isPersistent }
                )
                guard FileManager.default.createFile(atPath: fileURL.path, contents: nil) else {
                    let error = CocoaError(.fileWriteUnknown)
                    manager.markFailed(id: item.id, error: error)
                    finishPageDownloadWithError()
                    replyHandler(nil, error.localizedDescription)
                    return
                }
                do {
                    let fileHandle = try FileHandle(forWritingTo: fileURL)
                    pageDownloadTransfers[transferID] = PageDownloadTransfer(
                        itemID: item.id,
                        fileURL: fileURL,
                        fileName: item.fileName,
                        fileHandle: fileHandle,
                        nextChunkIndex: 0,
                        isPaused: false,
                        pendingChunkReply: nil
                    )
                    refreshDownloadPresentation(preferredFilename: item.fileName)
                    replyHandler(["accepted": true], nil)
                } catch {
                    try? FileManager.default.removeItem(at: fileURL)
                    manager.markFailed(id: item.id, error: error)
                    finishPageDownloadWithError()
                    replyHandler(nil, error.localizedDescription)
                }

            case "chunk":
                guard var transfer = pageDownloadTransfers[transferID],
                      let encodedChunk = body["base64"] as? String,
                      let chunk = Data(base64Encoded: encodedChunk),
                      let chunkIndex = numericMessageValue(body["index"]),
                      chunkIndex == transfer.nextChunkIndex else {
                    replyHandler(nil, "Invalid or out-of-order download chunk")
                    return
                }
                do {
                    try transfer.fileHandle.write(contentsOf: chunk)
                    transfer.nextChunkIndex += 1
                    if transfer.isPaused {
                        transfer.pendingChunkReply = replyHandler
                    }
                    pageDownloadTransfers[transferID] = transfer
                    if !transfer.isPaused {
                        replyHandler(["received": chunkIndex], nil)
                    }
                } catch {
                    pageDownloadTransfers.removeValue(forKey: transferID)
                    try? transfer.fileHandle.close()
                    try? FileManager.default.removeItem(at: transfer.fileURL)
                    manager.markFailed(id: transfer.itemID, error: error)
                    refreshDownloadPresentation()
                    finishPageDownloadWithError()
                    replyHandler(nil, error.localizedDescription)
                }

            case "finished":
                guard let transfer = pageDownloadTransfers.removeValue(forKey: transferID) else {
                    replyHandler(nil, "Download was canceled")
                    return
                }
                do {
                    try transfer.fileHandle.close()
                    manager.markFinished(id: transfer.itemID)
                    refreshDownloadPresentation()
                    replyHandler(["finished": true], nil)
                    let sourceURL = manager.downloads
                        .first(where: { $0.id == transfer.itemID })
                        .flatMap { URL(string: $0.sourceURLString) }
                    presentDownloadedFile(transfer.fileURL, sourceURL: sourceURL)
                } catch {
                    try? FileManager.default.removeItem(at: transfer.fileURL)
                    manager.markFailed(id: transfer.itemID, error: error)
                    refreshDownloadPresentation()
                    finishPageDownloadWithError()
                    replyHandler(nil, error.localizedDescription)
                }

            case "failed":
                let message = body["message"] as? String ?? ""
                if let transfer = pageDownloadTransfers.removeValue(forKey: transferID) {
                    try? transfer.fileHandle.close()
                    try? FileManager.default.removeItem(at: transfer.fileURL)
                    if message.localizedCaseInsensitiveContains("canceled") {
                        manager.markCanceled(id: transfer.itemID)
                    } else {
                        let error = NSError(
                            domain: "Soulo.PageDownload",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: message]
                        )
                        manager.markFailed(id: transfer.itemID, error: error)
                        finishPageDownloadWithError()
                    }
                }
                refreshDownloadPresentation()
                replyHandler(["failed": true], nil)

            default:
                replyHandler(nil, "Unknown download message")
            }
        }

        private func numericMessageValue(_ value: Any?) -> Int? {
            if let value = value as? Int { return value }
            if let value = value as? NSNumber { return value.intValue }
            if let value = value as? String { return Int(value) }
            return nil
        }

        @MainActor
        private func refreshDownloadPresentation(preferredFilename: String? = nil) {
            let activeCount = activeDownloads.count + pageDownloadTransfers.count + backgroundDownloadNames.count
            let fallbackFilename = pageDownloadTransfers.values.first?.fileName
                ?? activeDownloadNames.values.first
                ?? backgroundDownloadNames.values.first
            viewModel.updateDownloadState(
                activeCount: activeCount,
                fileName: preferredFilename ?? fallbackFilename
            )
        }

        private func finishPageDownloadWithError() {
            Task { @MainActor in
                NotificationCenter.default.post(
                    name: .browserDownloadFailed,
                    object: viewModel
                )
            }
        }

        private func resourceObservations(from value: Any?) -> [ResourceObservation] {
            guard let rawObservations = value as? [[String: Any]] else { return [] }
            return rawObservations.compactMap { raw in
                guard let urlString = raw["url"] as? String,
                      !urlString.isEmpty else {
                    return nil
                }
                return ResourceObservation(
                    urlString: urlString,
                    resourceType: raw["resourceType"] as? String ?? "raw",
                    pageURLString: raw["pageUrl"] as? String ?? viewModel.currentURL?.absoluteString ?? "",
                    potentiallyBlocked: raw["potentiallyBlocked"] as? Bool ?? false
                )
            }
        }

        // MARK: KVO

        fileprivate var tracksPageEnd = false
        private var pageEndBackdropEnabled = false
        fileprivate var viewportPadding: CGFloat?
        private var viewportCheckPending = false
        private var obscuredBottomInset: CGFloat = 0
        private var fixedControlBottomInset: CGFloat = 0
        private var nativePageViewport = false

        fileprivate func updateToolbarInsets(obscured: CGFloat, fixed: CGFloat, nativePage: Bool, on web: WKWebView) {
            guard obscuredBottomInset != obscured || fixedControlBottomInset != fixed || nativePageViewport != nativePage else { return }
            nativePageViewport = nativePage
            obscuredBottomInset = obscured
            fixedControlBottomInset = fixed
            pageEdgeSampler.overlayBottomInset = fixed
            applyToolbarInsets(on: web)
        }

        private func applyToolbarInsets(on web: WKWebView) {
            let script: String
            if #available(iOS 26.0, *) {
                let inset = max(obscuredBottomInset, fixedControlBottomInset)
                let centered = fixedControlBottomInset > 0 && UIDevice.current.userInterfaceIdiom == .pad
                // Overlay pages regain the full height as the top inset scrolls
                // away. The visual viewport provides the current smaller bound.
                let top = (web as? AccessibleWebView)?.chromeTopSafeArea ?? web.obscuredContentInsets.top
                let overlay = fixedControlBottomInset > 0
                let viewportHeight = overlay || nativePageViewport ? web.bounds.height : max(0, web.bounds.height - top)
                // A new document can receive its viewport before the first
                // scroll callback. Supply the actual leading space atomically.
                let leading = visiblePageStart(in: web)
                let nativeTop = nativePageViewport ? "\(top)" : "null"
                script = "globalThis.__souloViewportShell?.setViewport(\(inset), \(web.bounds.width), \(viewportHeight), \(centered), \(overlay), \(leading), \(nativeTop));"
            } else if UIDevice.current.userInterfaceIdiom == .pad {
                script = "globalThis.__souloFixedControls?.setInset(\(fixedControlBottomInset), \(web.bounds.width));"
            } else { return }
            web.evaluateCompatibleJavaScript(script, in: nil, in: WebPageEdgeRuntime.world, completionHandler: nil)
        }

        fileprivate func reapplyToolbarInsets(on web: WKWebView) {
            if max(obscuredBottomInset, fixedControlBottomInset) > 0 { applyToolbarInsets(on: web) }
        }

        private func needsFittedViewport(_ scroll: UIScrollView) -> Bool {
            // A saved WKWebView.pageZoom above 100% can reduce the scroll
            // view's minimum below 1 without a pinch. Keep actual pinch zoom
            // independent and never enlarge the normal scale past 1 here.
            let minimum = scroll.minimumZoomScale
            let nativeZoom = max(1, viewModel.webView?.pageZoom ?? 1)
            let fitScale = max(minimum, min(1, minimum * nativeZoom))
            guard let padding = viewportPadding, viewModel.hasVisibleContent, provisionalNavigation == nil,
                  scroll.bounds.height > 1, scroll.contentSize.height > 1,
                  !scroll.isZooming, !scroll.isZoomBouncing, scroll.zoomScale <= fitScale + 0.01
            else { return viewModel.pageFitsViewport }

            // Compare against the same height before and after resizing. A page
            // already sized to WebKit's safe area needs no second adjustment.
            let fullHeight = scroll.bounds.height + padding
            guard scroll.contentSize.height <= fullHeight + 1 else { return false }
            if viewModel.pageFitsViewport { return true }
            // Loading shells can briefly be 100vh before an article appears.
            // Resizing them makes WebKit restore scrollY=0 over the top inset.
            guard !viewModel.isLoading || viewModel.hasBottomVideoControls else { return false }
            return scroll.contentSize.height + pageStartSpacing + obscuredBottomInset > fullHeight + 1
        }

        private func checkViewportFit(on web: WKWebView) {
            guard !viewportCheckPending, needsFittedViewport(web.scrollView) != viewModel.pageFitsViewport else { return }
            viewportCheckPending = true
            // Size notifications also arrive during updateUIView. Recheck the
            // final dimensions before publishing a change to the SwiftUI frame.
            Task { @MainActor [weak self, weak web] in
                guard let self else { return }
                self.viewportCheckPending = false
                guard let web, web.navigationDelegate === self, self.viewModel.webView === web else { return }
                let fits = self.needsFittedViewport(web.scrollView)
                guard self.viewModel.pageFitsViewport != fits else { return }
                self.viewModel.setPageFitsViewport(fits)
                self.pageEdgeSampler.reset()
                self.pageEdgeSampler.schedule(on: web, model: self.viewModel)
            }
        }

        fileprivate func synchronizePageEndInset(on scrollView: UIScrollView) {
            guard let web = viewModel.webView, web.scrollView === scrollView else { return }
            checkViewportFit(on: web)
            let topInset: CGFloat
            if #available(iOS 26.0, *) {
                topInset = (web as? AccessibleWebView)?.chromeTopSafeArea ?? web.obscuredContentInsets.top
            } else { topInset = 0 }
            // Overlay controls don't reduce the document viewport. Counting them
            // here would add a second, empty scroll range to short pages.
            let height = scrollView.bounds.height - topInset - obscuredBottomInset
            // 100vh can span the full frame, including the toolbar. A short
            // article that really overflows still needs access to its last line.
            let fillsFrame = nativePageViewport && abs(scrollView.contentSize.height - scrollView.bounds.height) <= 1
            let canScroll = !fillsFrame && height > 0 && scrollView.contentSize.height > height + 1
            let systemBottomInset = scrollView.adjustedContentInset.bottom - scrollView.contentInset.bottom
            // Match the scroll limit to the toolbar overlap. Extra travel
            // shrinks WebKit's visual viewport and lifts fixed elements.
            // A resized frame or the keyboard already provides its own space.
            let reachesPageEnd = tracksPageEnd && canScroll && systemBottomInset < 1
            let bottom = reachesPageEnd ? max(obscuredBottomInset, fixedControlBottomInset) : 0
            pageEndBackdropEnabled = reachesPageEnd && viewModel.pinnedFooter == nil
            if scrollView.contentInset.bottom != bottom {
                scrollView.contentInset.bottom = bottom
            }
            // When a fitted player shrinks to clear the bars, WebKit can
            // preserve the bottom of a zoomed blank viewport instead of its
            // origin. Correct only that synthetic range, never an article,
            // keyboard transition, or a user gesture.
            if viewModel.pageFitsViewport, viewModel.hasBottomVideoControls, web.pageZoom > 1,
               viewportPadding != nil, systemBottomInset < 1, !scrollView.isTracking,
               !scrollView.isDragging, !scrollView.isDecelerating, !scrollView.isZooming,
               abs(scrollView.zoomScale - 1) < 0.01 {
                let overflow = scrollView.contentSize.height - scrollView.bounds.height
                let expected = scrollView.bounds.height * (web.pageZoom - 1)
                if overflow > 1, abs(overflow - expected) <= 1, abs(scrollView.contentOffset.y - overflow) <= 1 {
                    scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: 0), animated: false)
                }
            }
            if pageEndBackdropEnabled { updatePageEndBackdrop(on: scrollView) }
            else { pageEndBackdrop.hide() }
        }

        private func updatePageEndBackdrop(on scrollView: UIScrollView) {
            guard pageEndBackdropEnabled,
                  let web = viewModel.webView, web.scrollView === scrollView else { return }
            pageEndBackdrop.update(in: web, canCapture: provisionalNavigation == nil)
        }

        func observe(webView: WKWebView, viewModel: WebViewModel) {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            observations = [
                webView.scrollView.observe(\.contentSize, options: [.old, .new]) { [weak self, weak webView] scrollView, change in
                    guard change.oldValue != change.newValue else { return }
                    Task { @MainActor in
                        guard let self, let webView, webView.navigationDelegate === self,
                              self.viewModel.webView === webView else { return }
                        self.synchronizePageEndInset(on: scrollView)
                    }
                },
                webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] wv, _ in
                    Task { @MainActor in
                        guard wv.navigationDelegate === self,
                              self?.viewModel.webView === wv else { return }
                        self?.viewModel.updateProgress(wv.estimatedProgress)
                    }
                },
                webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] wv, _ in
                    Task { @MainActor in
                        guard wv.navigationDelegate === self,
                              self?.viewModel.webView === wv else { return }
                        if !wv.isLoading || self?.restoredFromPageCache != true {
                            self?.viewModel.updateLoading(wv.isLoading)
                        }
                        if !wv.isLoading { self?.siteOptimizations.finishNavigation() }
                    }
                },
                webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] wv, _ in
                    Task { @MainActor in
                        guard wv.navigationDelegate === self,
                              self?.viewModel.webView === wv else { return }
                        self?.viewModel.updateCanGoBack(wv.canGoBack)
                    }
                },
                webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] wv, _ in
                    Task { @MainActor in
                        guard wv.navigationDelegate === self,
                              self?.viewModel.webView === wv else { return }
                        self?.viewModel.updateCanGoForward(wv.canGoForward)
                    }
                },
                webView.observe(\.title, options: [.initial, .new]) { [weak self] wv, _ in
                    Task { @MainActor in
                        guard wv.navigationDelegate === self,
                              self?.viewModel.webView === wv else { return }
                        self?.viewModel.updateTitle(wv.title)
                    }
                },
                webView.observe(\.pageZoom, options: [.new]) { [weak self] wv, _ in
                    Task { @MainActor in
                        guard let self, wv.navigationDelegate === self,
                              self.viewModel.webView === wv else { return }
                        self.synchronizeVideoControlScale(on: wv)
                    }
                },
                webView.observe(\.url, options: [.initial, .new]) { [weak self] wv, _ in
                    Task { @MainActor in
                        guard let self, wv.navigationDelegate === self,
                              self.viewModel.webView === wv else { return }
                        if self.provisionalNavigation != nil,
                           let requested = self.viewModel.requestedNavigationURL,
                           let observed = wv.url, observed != requested { return }
                        guard self.viewModel.domainNavigationConfirmation == nil else { return }
                        let previousURL = self.viewModel.currentURL
                        self.viewModel.updateCurrentURL(wv.url, fromObservation: true)
                        if previousURL != wv.url, !wv.isLoading {
                            WebVideoPreloader.discard(on: wv)
                            if VideoPlaybackPreferences.preloadsVideo(), !self.inlineVideoTokens.isEmpty {
                                self.refreshInlineTools(in: wv)
                            }
                            wv.evaluateCompatibleJavaScript("window.__souloEpisodes?.refresh();", in: nil,
                                in: WebEpisodeRuntime.world, completionHandler: nil)
                            if (self.viewModel.followLinkTranslation != nil ||
                                UserDefaults.standard.data(forKey: WebTranslationRules.storageKey) != nil),
                               let previousURL, let nextURL = wv.url,
                               previousURL.absoluteString.split(separator: "#", maxSplits: 1).first
                                != nextURL.absoluteString.split(separator: "#", maxSplits: 1).first {
                                self.viewModel.resetPageTranslationState()
                                self.viewModel.pageDidFinishLoading(allowAutomaticTranslation: self.allowsAutomaticTranslation)
                            }
                            await self.viewModel.refreshPageTranslationState()
                        }
                    }
                }
            ]
        }

        func invalidateObservations() {
            cancelPendingChildWindows()
            configuredVideoProbe?.cancel()
            siteOptimizations.detach()
            videoFullscreenOrientation.end()
            clearVideoAwake()
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            pageEdgeSampler.reset()
            pageEndBackdrop.reset()
            if let downloadCancelObserver {
                NotificationCenter.default.removeObserver(downloadCancelObserver)
                self.downloadCancelObserver = nil
            }
            if let individualDownloadCancelObserver {
                NotificationCenter.default.removeObserver(individualDownloadCancelObserver)
                self.individualDownloadCancelObserver = nil
            }
            if let downloadPauseObserver {
                NotificationCenter.default.removeObserver(downloadPauseObserver)
                self.downloadPauseObserver = nil
            }
            if let downloadResumeObserver {
                NotificationCenter.default.removeObserver(downloadResumeObserver)
                self.downloadResumeObserver = nil
            }
            downloadProgressObservations.values.forEach { $0.invalidate() }
            downloadProgressObservations.removeAll()
        }

        func applyAdHidingIfNeeded(
            on webView: WKWebView,
            enabled: Bool,
            cosmetic: Bool,
            allowlistedHosts: [String],
            host: String?
        ) {
            let allowlist = AdBlockSettingsService.normalizedAllowlistedHosts(allowlistedHosts)
            let nativeFiltering = WebViewRepresentable.installedContentRuleSignatures[ObjectIdentifier(webView)]
                == WebViewRepresentable.allowlistSignature(for: allowlist)
            let signature = WebViewRepresentable.adHidingConfigurationSignature(
                enabled: enabled, cosmetic: cosmetic, allowlist: allowlist, nativeCosmeticFiltering: nativeFiltering
            )
            let bypassesPage = WebCompatibilityService.isVerificationPageURL(webView.url)
                || AdBlockSettingsService.isHostAllowlisted(host, allowlistedHosts: allowlist)
            if bypassesPage { viewModel.adHidingNeedsBootstrap = true }
            guard signature != lastAdHidingSignature else {
                // A challenge document can change its URL through History API
                // without running document-start scripts again. Bootstrap only
                // when that retained document becomes eligible for filtering.
                if enabled && cosmetic && !bypassesPage && viewModel.adHidingNeedsBootstrap,
                   webView.url != nil && !webView.isLoading {
                    viewModel.adHidingNeedsBootstrap = false
                    webView.evaluateJavaScript(AdBlockService.adHidingScript(allowlistedHosts: allowlist,
                        nativeCosmeticFiltering: nativeFiltering && viewModel.nativeCosmeticDocumentReady), completionHandler: nil)
                }
                return
            }
            lastAdHidingSignature = signature
            viewModel.adHidingNeedsBootstrap = bypassesPage
            let controller = webView.configuration.userContentController
            let others = controller.userScripts.filter { !$0.source.hasPrefix(AdBlockService.hidingScriptPrefix) }
            controller.removeAllUserScripts()
            others.forEach(controller.addUserScript)
            let source: String
            if enabled && cosmetic {
                source = AdBlockService.adHidingScript(allowlistedHosts: allowlist, nativeCosmeticFiltering: nativeFiltering)
                controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            } else {
                source = """
                document.documentElement?.setAttribute('data-soulo-native-ads-disabled', '');
                if (window.__souloAdBlockConfig) {
                    window.__souloAdBlockConfig.cosmeticEnabled = false;
                    window.__souloAdBlockConfig.tiledBanners = false;
                    window.__souloAdBlockRemoveAds?.();
                }
                """
            }
            // Document-start injection handles each normal navigation. Only a
            // live settings change needs an extra evaluation in this document.
            if webView.url != nil {
                let liveSource = enabled && cosmetic && nativeFiltering && !viewModel.nativeCosmeticDocumentReady
                    ? AdBlockService.adHidingScript(allowlistedHosts: allowlist) : source
                webView.evaluateJavaScript(liveSource, completionHandler: nil)
                for frame in viewModel.mediaFrameInfos {
                    // Frames may have begun loading before compilation. Keep a
                    // fallback in existing frames; future frames use user scripts.
                    let frameSource = enabled && cosmetic ? AdBlockService.adHidingScript(allowlistedHosts: allowlist) : source
                    webView.evaluateCompatibleJavaScript(frameSource, in: frame, in: .page, completionHandler: nil)
                }
            }
        }

        func applyPrivacyProtectionIfNeeded(on webView: WKWebView, forceCurrentDocument: Bool = false) {
            let defaults = UserDefaults.standard
            let configuration = PrivacyConfiguration(
                gpcEnabled: defaults.object(forKey: "privacy_gpc_enabled") as? Bool
                    ?? PrivacyFeatureDefaults.gpcEnabled,
                cookieBannerHandling: defaults.object(forKey: "privacy_cookie_banner_enabled") as? Bool
                    ?? PrivacyFeatureDefaults.cookieBannerHandling,
                disabledHosts: WebCompatibilityService.protectionBypassHosts(
                    adding: defaults.stringArray(forKey: "soulo_privacy_disabled_hosts") ?? []
                )
            )
            let source: String
            if lastPrivacyConfiguration == configuration, !viewModel.installedPrivacyProtectionSource.isEmpty {
                source = viewModel.installedPrivacyProtectionSource
            } else {
                source = WebViewScripts.privacyProtection(gpcEnabled: configuration.gpcEnabled,
                    cookieBannerHandling: configuration.cookieBannerHandling, disabledHosts: configuration.disabledHosts)
                lastPrivacyConfiguration = configuration
            }
            let changed = source != viewModel.installedPrivacyProtectionSource
            if changed {
                viewModel.installedPrivacyProtectionSource = source
                let controller = webView.configuration.userContentController
                let others = controller.userScripts.filter { !$0.source.hasPrefix(WebViewScripts.privacyProtectionScriptPrefix) }
                controller.removeAllUserScripts()
                others.forEach(controller.addUserScript)
                controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            }
            guard (changed || forceCurrentDocument), webView.url != nil else { return }
            webView.evaluateJavaScript(source, completionHandler: nil)
            for frame in viewModel.mediaFrameInfos {
                webView.evaluateCompatibleJavaScript(source, in: frame, in: .page, completionHandler: nil)
            }
        }

        // MARK: WKNavigationDelegate

        func cancelManualAdPicker() { viewModel.cancelMarkingAdvertisement() }

        func synchronizeManualAdRules(on webView: WKWebView) {
            let enabled = AdBlockSettingsService.filteringEnabled()
            let service = ManualAdBlockService.shared
            let allowlist = AdBlockSettingsService.shared.allowlistedHosts
            let configurationSignature = WebViewRepresentable.manualAdConfigurationSignature(
                enabled: enabled, allowlist: allowlist, revision: service.revision
            )
            let signature = "\(configurationSignature)|\(webView.url?.absoluteString ?? "")"
            guard signature != lastManualAdSignature else { return }
            lastManualAdSignature = signature
            if let selection = viewModel.manualAdSelection,
               selection.url != webView.url || !ManualAdBlockService.canUse(on: webView.url, enabled: enabled, allowlistedHosts: allowlist) {
                Task { @MainActor [weak self] in
                    guard let self, self.viewModel.manualAdSelection?.token == selection.token else { return }
                    self.viewModel.cancelMarkingAdvertisement()
                }
            }
            if configurationSignature != viewModel.installedManualAdScriptSignature {
                viewModel.installedManualAdScriptSignature = configurationSignature
                let source = ManualAdBlockRuntime.configuredScript(enabled: enabled, allowlistedHosts: allowlist, rules: service.rules)
                let controller = webView.configuration.userContentController
                // Rebuild future-document scripts only when preferences/rules
                // change. URL changes are already handled by this runtime.
                let others = controller.userScripts.filter { !$0.source.hasPrefix(ManualAdBlockRuntime.prefix) }
                controller.removeAllUserScripts()
                others.forEach(controller.addUserScript)
                controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                    forMainFrameOnly: true, in: ManualAdBlockRuntime.world))
            }
            if webView.url != nil {
                let update = ManualAdBlockRuntime.configurationUpdateScript(enabled: enabled, allowlistedHosts: allowlist, rules: service.rules)
                webView.evaluateCompatibleJavaScript(update, in: nil, in: ManualAdBlockRuntime.world, completionHandler: nil)
            }
        }

        private var allowsAutomaticTranslation = false
        private var cacheableMainRequest = false

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard webView === viewModel.webView else { return }
            if restoredFromPageCache {
                restoredFromPageCache = false
                viewModel.updateLoading(webView.isLoading)
            }
            cancelJavaScriptDialog()
            contextResource = nil
            pagePressTargetsVideoSpeed = false
            selectionCheck?.cancel()
            selectionMenu?.dismissMenu()
            selectionFrame = nil
            nativeMenuActive = false
            pageContextPopover?.dismiss(animated: false)
            pendingHistoryNavigation = nil
            cancelPendingChildWindows()
            configuredVideoProbe?.cancel(); configuredVideoProbe = nil; configuredVideoFrame = nil; configuredVideoToken = "__soulo_configured"
            WebVideoPreloader.discard(on: webView)
            consumedAutomaticMini = false
            viewModel.clearToolbarVideos()
            inlineVideoTokens.removeAll(); hasShownInlineVideo = false; viewModel.configuredVideo = nil
            viewModel.configuredVideoUsesInlineControl = false
            viewModel.configuredVideoPreloaded = false
            configuredVideoControlInstalled = false; configuredVideoControlFrame = nil; configuredVideoControlID = nil
            BrowserStartupTrace.mark("navigation_start")
            cloudflareChallengeResponse = false
            provisionalNavigation = navigation
            latestNavigation = navigation
            navigationFinished = false
            let allowlist = AdBlockSettingsService.normalizedAllowlistedHosts(AdBlockSettingsService.shared.allowlistedHosts)
            viewModel.nativeCosmeticDocumentReady = WebViewRepresentable.installedContentRuleSignatures[ObjectIdentifier(webView)]
                == WebViewRepresentable.allowlistSignature(for: allowlist)
            if webView === viewModel.webView {
                cancelUserScriptRequests()
                cancelDomainConfirmation()
                clearVideoAwake()
                viewModel.beginPageNavigation()
                videoFullscreenOrientation.end()
                viewModel.cancelMarkingAdvertisement()
            }
            pendingVideoWindow?.cancel()
            navigationGeneration = UUID()
            directVideoDocumentURL = nil
            pageEdgeSampler.reset()
            pageEndBackdrop.cancelPendingSample()
            resetScrollChromeState()
            viewModel.errorMessage = nil
            viewModel.clearUserScriptMenuCommands()
            viewModel.resetPageTranslationState()
            lastManualAdSignature = ""
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            guard isCurrentNavigation(navigation, in: webView) else { return }
            // A provisional navigation can still be cancelled, leaving the source visible.
            viewModel.mediaSession.endAutomaticMiniPlayback()
            webView.isUserInteractionEnabled = true
            declinedDomainDestinations.removeAll()
            browserPresentationWindow = webView.window
            if let url = webView.url {
                viewModel.recordNavigationRequest(url)
                viewModel.updateCurrentURL(url)
            }
            if cloudflareChallengeResponse {
                webView.evaluateJavaScript("""
                document.documentElement?.setAttribute('data-soulo-cloudflare-challenge', '');
                document.documentElement?.setAttribute('data-soulo-native-ads-disabled', '');
                window.__souloAdBlockRemoveAds?.();
                """, completionHandler: nil)
            }
            // Link navigation gets a compositor-only entrance. Leave interactive history,
            // restores, redirects and the underlying scroll geometry to WebKit.
            if userInitiatedNavigationChain, !UIAccessibility.isReduceMotionEnabled,
               webView.window != nil, !viewModel.showSnapshotWhileRestoring,
               !webView.scrollView.isDragging, !webView.scrollView.isDecelerating {
                let entrance = CABasicAnimation(keyPath: "transform.translation.y")
                entrance.isAdditive = true
                entrance.fromValue = 8
                entrance.toValue = 0
                entrance.duration = 0.18
                entrance.timingFunction = CAMediaTimingFunction(name: .easeOut)
                webView.layer.add(entrance, forKey: "soulo.link.entrance")
            }
            viewModel.historyDocumentDidCommit(to: webView.url)
            viewModel.mediaSession.finishNavigation()
            latestNavigation = navigation
            BrowserStartupTrace.mark("navigation_commit")
            viewModel.markDocumentCommitted()
            if viewModel.requiresPlayerViewportInset { viewModel.requiresPlayerViewportInset = false }
            viewModel.applyDesktopViewport(to: webView)
            pageEndBackdrop.reset()
            // Each document bootstraps from the user script's initial value.
            // Apply the current preference again after every navigation.
            synchronizePageEdges(on: webView, force: true)
            if pageStartSpacing > 0 {
                configureNestedPageStart(on: webView)
                updatePageTopControls(on: webView, clearance: topControlClearance, force: true)
            }
            reapplyToolbarInsets(on: webView)
            traceMedia(in: webView, stage: "commit")
            viewModel.errorMessage = nil
            provisionalNavigation = nil
            viewModel.currentDocumentHasUserInteraction = false
            userInitiatedNavigationChain = false
            // Preserve the opener origin through an initial about:blank window
            // so a later third-party destination can still request confirmation.
            if let committed = webView.url, ["http", "https"].contains(committed.scheme?.lowercased() ?? "") {
                navigationOriginURL = committed
            }
            // A new document receives its own user scripts. The bootstrap flag
            // is needed only when a bypassed document is reused by an SPA.
            viewModel.adHidingNeedsBootstrap = WebCompatibilityService.isVerificationPageURL(webView.url)
                || AdBlockSettingsService.isHostAllowlisted(webView.url?.host)
                || (!viewModel.nativeCosmeticDocumentReady
                    && WebViewRepresentable.installedContentRuleSignatures[ObjectIdentifier(webView)] != nil)
            if viewModel.manualAdSelection != nil { viewModel.cancelMarkingAdvertisement() }
            synchronizeManualAdRules(on: webView)
            let generation = navigationGeneration
            Task { @MainActor [weak self] in
                guard let self, self.navigationGeneration == generation,
                      self.viewModel.webView === webView else { return }
                self.viewModel.updateCurrentURL(webView.url)
                self.viewModel.applyPageZoom(to: webView)
            }
            applyCurrentAdHidingIfNeeded(on: webView)
            Task { @MainActor in
                WebAppearanceService.shared.apply(to: webView, force: true)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard isCurrentNavigation(navigation, in: webView) else { return }
            viewModel.mediaSession.finishNavigation()
            latestNavigation = navigation
            navigationFinished = true
            viewModel.applyDesktopViewport(to: webView)
            synchronizePageEndInset(on: webView.scrollView)
            synchronizePageEdges(on: webView, force: true)
            reapplyToolbarInsets(on: webView)
            viewModel.restoreReadingOffset(in: webView)
            refreshConfiguredVideo(on: webView)
            synchronizeEpisodeDock(enabled: VideoPlaybackPreferences.showsEpisodeDock(),
                toolsEnabled: VideoPlaybackPreferences.showsTools(), on: webView, force: true)
            viewModel.errorMessage = nil
            BrowserStartupTrace.mark("navigation_finish")
            if #available(iOS 18.4, *), webView.configuration.websiteDataStore.isPersistent {
                NativeWebExtensionRuntime.shared.pageVisited(in: webView)
            }
            webView.scrollView.refreshControl?.endRefreshing()
            webView.evaluateCompatibleJavaScript("window.__souloEpisodes?.refresh();", in: nil,
                in: WebEpisodeRuntime.world, completionHandler: nil)
            refreshSiteEpisodeData(on: webView)
            let episodeGeneration = navigationGeneration
            if viewModel.pageZoom != 1 {
                // The page can replace its loading shell after CSS reflow
                // zoom is already active. Fit the newly mounted shell too.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self, weak webView] in
                    guard let self, let webView, self.navigationGeneration == episodeGeneration,
                          self.viewModel.webView === webView, self.viewModel.pageZoom != 1 else { return }
                    self.viewModel.applyPageZoom(to: webView)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak webView] in
                guard let self, let webView, self.navigationGeneration == episodeGeneration else { return }
                self.refreshSiteEpisodeData(on: webView)
                if self.viewModel.webView === webView, self.viewModel.pageZoom != 1 {
                    self.viewModel.applyPageZoom(to: webView)
                }
            }
            Task { @MainActor [weak self] in
                guard let self, self.navigationGeneration == episodeGeneration,
                      self.viewModel.webView === webView else { return }
                // Native documents (for example PDFs) need not run the HTML
                // first-paint bridge, but must still reveal when loading ends.
                self.viewModel.markPageContentVisible()
                if let web = self.viewModel.webView { self.pageEdgeSampler.schedule(on: web, model: self.viewModel) }
                self.viewModel.updateLoading(false)
                self.viewModel.updateCurrentURL(webView.url)
                self.viewModel.updateTitle(webView.title)
                self.viewModel.pageDidFinishLoading(allowAutomaticTranslation: self.allowsAutomaticTranslation)
                self.viewModel.applyPageZoom(to: webView)
                self.applyCurrentAdHidingIfNeeded(on: webView)
                self.applyPrivacyProtectionIfNeeded(on: webView, forceCurrentDocument: true)
                WebAppearanceService.shared.apply(to: webView, force: true)
                self.viewModel.scheduleSnapshotCapture()
                self.focusAccessibilityOnLoadedPage(webView)
                await self.viewModel.refreshPageTranslationState()
            }
        }

        private func traceMedia(in webView: WKWebView, stage: String) {
            #if DEBUG
            guard ProcessInfo.processInfo.environment["SOULO_BROWSER_TRACE"] == "1" else { return }
            for delay in [0.5, 2.0, 5.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                    guard let self, let webView else { return }
                    let page = "\(webView.url?.host ?? "")\(webView.url?.path ?? "")"
                    let main = webView === self.viewModel.webView
                    webView.callAsyncJavaScript("const off=document.querySelector('[class*=voiceControlContainer] [class*=voiceOffSvg]');return {timeOrigin:performance.timeOrigin,iconMuted:!!off&&getComputedStyle(off).display!=='none',media:[...document.querySelectorAll('video,audio')].map(m=>({time:m.currentTime,paused:m.paused,muted:m.muted,ready:m.readyState}))};",
                        arguments: [:], in: nil, in: WebMediaSession.world) { result in
                        BrowserStartupTrace.mark("media_\(stage)", detail: "delay=\(delay) page=\(page) main=\(main) state=\(result)")
                    }
                }
            }
            #endif
        }

        private func presentVideoRateMenu(for token: String, frame: WKFrameInfo?, currentRate: Double, on webView: WKWebView) {
            guard webView === viewModel.webView, let host = topViewController(for: webView) else { return }
            let title = ToolText.text("web_media_speed") + " · " + String(format: "%g×", currentRate.isFinite ? currentRate : 1)
            let menu = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
            for rate in [0.5, 1.0, 1.5, 2.0, 4.0, 8.0, 16.0] {
                menu.addAction(UIAlertAction(title: String(format: "%g×", rate), style: .default) { [weak self, weak webView] _ in
                    guard let webView else { return }
                    Task { @MainActor in
                        let applied = try? await webView.callAsyncJavaScript(
                            "return window.__souloVideoOrientation?.setRate(token, rate);",
                            arguments: ["token": token, "rate": rate], in: frame, contentWorld: WebVideoOrientationRuntime.world)
                        if applied as? Bool != true { self?.viewModel.videoOrientationError = ToolText.text("media_rate_unavailable") }
                    }
                })
            }
            menu.addAction(UIAlertAction(title: ToolText.text("cancel"), style: .cancel))
            menu.popoverPresentationController?.sourceView = webView
            menu.popoverPresentationController?.sourceRect = CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
            host.present(menu, animated: true)
        }

        private func presentEpisodePicker(on webView: WKWebView) {
            guard webView === viewModel.webView, let url = webView.url else { return }
            if viewModel.episodeList != nil {
                viewModel.showEpisodes = true
                return
            }
            let generation = navigationGeneration
            webView.evaluateCompatibleJavaScript("window.__souloEpisodes?.refresh();", in: nil,
                in: WebEpisodeRuntime.world) { [weak self, weak webView] result in
                guard let self, let webView, webView === self.viewModel.webView,
                      self.navigationGeneration == generation, webView.url == url else { return }
                if case .success(let value) = result, let body = value as? [String: Any] {
                    self.viewModel.episodeList = WebEpisodeList.parse(body, pageURL: url)
                }
                // A real tap always opens a panel, including its unavailable
                // state if the site has removed its playlist in the meantime.
                self.viewModel.showEpisodes = true
            }
        }

        private func synchronizeVideoEpisodeAvailability(on webView: WKWebView) {
            let source = "window.__souloVideoOrientation?.setEpisodesAvailable(\(viewModel.episodeList != nil));"
            let frames: [WKFrameInfo?] = [nil] + viewModel.mediaFrameInfos.map { Optional($0) }
            for frame in frames {
                webView.evaluateCompatibleJavaScript(source, in: frame, in: WebVideoOrientationRuntime.world, completionHandler: nil)
            }
        }

        private var lastVideoPreload: Bool?
        private var lastVideoToolsEnabled: Bool?
        private var lastVideoHoldSpeed: Double?
        private var lastVideoDownloadControlsVisible: Bool?
        func dismissNativeVideoSwitch() {
            pendingVideoWindow?.finish()
            pendingVideoWindow = nil
            unifiedVideoRequestID = nil
            unifiedVideoPlayerTask?.cancel(); unifiedVideoPlayerTask = nil
            nativeVideoFullscreenToken = nil
            pendingFullscreenPlaybackFrame = nil
        }

        private var resolvingVideoDownloads = Set<String>()

        private func downloadVideo(on webView: WKWebView, frame: WKFrameInfo?, token: String) {
            guard VideoPlaybackPreferences.showsWebDownloadControls(), !token.isEmpty,
                  resolvingVideoDownloads.insert(token).inserted else { return }
            let originatingPage = downloadSourcePage(in: webView)
            let generation = navigationGeneration
            let document = webView.url
            Task { @MainActor [self, webView] in
                let resource = await WebResourceInspectionService.videoActionTarget(
                    webView: webView, frame: frame, token: token, download: true
                )
                resolvingVideoDownloads.remove(token)
                guard navigationGeneration == generation, viewModel.webView === webView, webView.url == document else { return }
                guard let resource else {
                    NotificationCenter.default.post(name: .browserDownloadFailed, object: viewModel,
                        userInfo: ["message": AppLocalization.string("resource_download_invalid_response")])
                    return
                }
                let url = resource.url
                let downloadTitle = resource.titleIsVerified ? resource.title : viewModel.pageTitle
                guard viewModel.beginMediaDownload(url: url, name: downloadTitle) else { return }
                do {
                    let file = try await WebResourceDownloadService.shared.download(resource,
                        pageURL: resource.sourcePageURL ?? frame?.requestURL ?? originatingPage, webView: webView,
                        originatingPageURL: originatingPage)
                    self.viewModel.finishMediaDownload(url: url)
                    self.presentDownloadedFile(file, sourceURL: url)
                } catch {
                    self.viewModel.finishMediaDownload(url: url)
                    NotificationCenter.default.post(name: .browserDownloadFailed, object: self.viewModel)
                }
            }
        }

        private func clearConfiguredVideo(on webView: WKWebView?) {
            if let id = configuredVideoControlID, VideoPlaybackPreferences.preloadsVideo() {
                WebVideoPreloader.shared.interrupted(in: webView, token: id, id: nil, invalidate: true)
            }
            viewModel.configuredVideo = nil
            viewModel.configuredVideoUsesInlineControl = false
            viewModel.configuredVideoPreloaded = false
            guard configuredVideoControlInstalled else { return }
            configuredVideoControlInstalled = false
            configuredVideoControlID = nil
            let frame = configuredVideoControlFrame
            configuredVideoControlFrame = nil
            guard let webView else { return }
            Task { @MainActor in
                _ = try? await webView.callAsyncJavaScript("return window.__souloVideoOrientation?.setFallbackTarget(null);",
                    in: frame, contentWorld: WebVideoOrientationRuntime.world)
            }
        }

        private func refreshConfiguredVideo(on webView: WKWebView) {
            guard inlineVideoTokens.isEmpty, !hasShownInlineVideo else {
                configuredVideoProbe?.cancel()
                clearConfiguredVideo(on: webView)
                return
            }
            configuredVideoProbe?.cancel()
            let generation = navigationGeneration
            configuredVideoProbe = Task { @MainActor [weak self, weak webView] in
                for delay in [0, 600, 1000] {
                    if delay > 0 { do { try await Task.sleep(for: .milliseconds(delay)) } catch { return } }
                    guard let self, let webView, !Task.isCancelled,
                          self.navigationGeneration == generation, self.viewModel.webView === webView,
                          self.inlineVideoTokens.isEmpty, !self.hasShownInlineVideo else { return }
                    var candidates: [(resource: WebMediaResource, token: String, frame: WKFrameInfo?)] = []
                    var seen = Set<String>()
                    var hasInlinePlayer = false
                    let frames: [WKFrameInfo?] = [nil] + self.viewModel.mediaFrameInfos.prefix(8).map { Optional($0) }
                    for frame in frames {
                        guard !Task.isCancelled else { return }
                        let inspection = await WebResourceInspectionService.inspectVideoFallback(webView: webView, frame: frame)
                        if inspection.hasInlineVideo {
                            hasInlinePlayer = true
                            self.hasShownInlineVideo = true
                            self.clearConfiguredVideo(on: webView)
                            break
                        }
                        if let candidate = inspection.target {
                            let key = (candidate.resource.sourcePageURL?.absoluteString ?? "") + "|" + candidate.token
                            if seen.insert(key).inserted {
                                candidates.append((resource: candidate.resource, token: candidate.token, frame: frame))
                            }
                        }
                    }
                    guard !Task.isCancelled, self.navigationGeneration == generation, self.inlineVideoTokens.isEmpty, !self.hasShownInlineVideo else { return }
                    let configured = candidates.first { $0.token == "__soulo_configured" }
                    let selected = hasInlinePlayer ? nil : (configured ?? (candidates.count == 1 ? candidates.first : nil))
                    guard let selected else { self.clearConfiguredVideo(on: webView); continue }
                    if self.configuredVideoControlInstalled && self.configuredVideoControlFrame !== selected.frame {
                        _ = try? await webView.callAsyncJavaScript("return window.__souloVideoOrientation?.setFallbackTarget(null);",
                            in: self.configuredVideoControlFrame, contentWorld: WebVideoOrientationRuntime.world)
                    }
                    guard !Task.isCancelled, self.navigationGeneration == generation,
                          self.inlineVideoTokens.isEmpty, !self.hasShownInlineVideo else { return }
                    let placementID = self.configuredVideoControlInstalled
                        && self.configuredVideoControlFrame === selected.frame
                        && self.configuredVideoToken == selected.token
                        && self.viewModel.configuredVideo == selected.resource
                        ? (self.configuredVideoControlID ?? UUID().uuidString) : UUID().uuidString
                    if let old = self.configuredVideoControlID, old != placementID, VideoPlaybackPreferences.preloadsVideo() {
                        WebVideoPreloader.shared.interrupted(in: webView, token: old, id: nil, invalidate: true)
                        self.viewModel.configuredVideoPreloaded = false
                    }
                    self.configuredVideoControlFrame = selected.frame
                    self.configuredVideoControlInstalled = true
                    self.configuredVideoControlID = placementID
                    let anchored = (try? await webView.callAsyncJavaScript(
                        "return window.__souloVideoOrientation?.setFallbackTarget(token,label,placementID) === true;",
                        arguments: ["token": selected.token, "label": ToolText.text("play"), "placementID": placementID],
                        in: selected.frame, contentWorld: WebVideoOrientationRuntime.world)) as? Bool ?? false
                    guard !Task.isCancelled, self.navigationGeneration == generation,
                          self.inlineVideoTokens.isEmpty, !self.hasShownInlineVideo else { return }
                    self.configuredVideoFrame = selected.frame
                    self.configuredVideoToken = selected.token
                    if self.viewModel.configuredVideo != selected.resource { self.viewModel.configuredVideo = selected.resource }
                    self.viewModel.configuredVideoUsesInlineControl = anchored
                    if VideoPlaybackPreferences.preloadsVideo(), self.viewModel.mediaSession.isActive,
                       self.unifiedVideoPlayerTask == nil, self.viewModel.webVideoPlayback == nil {
                        WebVideoPreloader.shared.configured(selected.resource, in: webView, placement: placementID) { [weak self, weak webView] ready in
                            guard let self, self.configuredVideoControlID == placementID else { return }
                            self.viewModel.configuredVideoPreloaded = ready
                            webView?.callAsyncJavaScript("window.__souloVideoOrientation?.setFallbackPreloaded(placementID,on);",
                                arguments: ["placementID": placementID, "on": ready], in: self.configuredVideoControlFrame,
                                in: WebVideoOrientationRuntime.world, completionHandler: nil)
                        }
                    }
                }
            }
        }

        enum ToolbarVideoAction { case mini, fullscreen, download, speed, episodes }

        private func automaticMiniWindow(for webView: WKWebView) -> UIWindow? {
            let session = MediaSession.shared
            guard webView === viewModel.webView, viewModel.mediaSession.isActive,
                  let window = webView.window, window.windowScene?.activationState == .foregroundActive,
                  window.rootViewController?.presentedViewController == nil,
                  BrowserToolbarConfigurationService.shared.automaticMini, provisionalNavigation == nil,
                  session.url == nil, session.pendingWebVideo == nil, viewModel.webVideoPlayback == nil,
                  !session.pictureInPicture.active, session.retainedPiPController == nil,
                  nativeVideoFullscreenToken == nil, !viewModel.showEpisodes,
                  viewModel.domainNavigationConfirmation == nil else { return nil }
            return window
        }

        func openAutomaticMiniIfNeeded(on webView: WKWebView) async {
            guard !consumedAutomaticMini, provisionalNavigation == nil,
                  BrowserToolbarConfigurationService.shared.automaticMini else { return }
            let page = navigationGeneration
            // Allow the player and any nested frames to settle. A manual play
            // or close always wins, even when this view is mounted again.
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            guard page == navigationGeneration, !Task.isCancelled, !consumedAutomaticMini,
                  unifiedVideoPlayerTask == nil, let window = automaticMiniWindow(for: webView) else { return }
            consumedAutomaticMini = true
            let candidates = viewModel.toolbarVideos.filter(\.autoMini)
            // Don't guess between several independent players on feed pages.
            guard candidates.first?.playing == true || candidates.count == 1
                    || (viewModel.toolbarVideos.isEmpty && viewModel.configuredVideo != nil) else { return }
            // Map CSS viewport coordinates to this window once. The movie stays
            // independent of page scrolling after the initial placement.
            var top = WebMediaPlaybackContext.pageTop(in: webView) ?? window.safeAreaInsets.top
            if let fraction = candidates.first?.topInViewportWidths, fraction.isFinite {
                let viewport = webView.convert(webView.bounds, to: window)
                top = max(top, viewport.minY + webView.scrollView.adjustedContentInset.top + fraction * viewport.width)
            }
            performVideoAction(.mini, videoID: candidates.first?.id, on: webView, automaticMiniTop: top)
        }

        func performVideoAction(_ action: ToolbarVideoAction, videoID: String?, on webView: WKWebView, automaticMiniTop: CGFloat? = nil) {
            guard viewModel.webView === webView, viewModel.mediaSession.isActive else { return }
            if action == .episodes { presentEpisodePicker(on: webView); return }
            let video = viewModel.toolbarVideos.first { $0.id == videoID }
            guard video != nil || (videoID == nil && viewModel.configuredVideo != nil) else {
                viewModel.videoOrientationError = ToolText.text("media_fullscreen_unavailable")
                return
            }
            let token = video?.token ?? configuredVideoToken
            let frame = video?.frame ?? configuredVideoFrame
            if automaticMiniTop == nil { recordVideoToolsUse(on: webView) }
            switch action {
            case .mini, .fullscreen:
                presentUnifiedVideoPlayer(on: webView, frame: frame, token: token,
                    autoplay: true, miniPlayer: action == .mini, fromContextMenu: video != nil, initialMiniTop: automaticMiniTop)
            case .download: downloadVideo(on: webView, frame: frame, token: token)
            case .speed: presentVideoRateMenu(for: token, frame: frame, currentRate: video?.rate ?? 1, on: webView)
            case .episodes: break
            }
        }

        func playConfiguredVideo(on webView: WKWebView) {
            guard viewModel.configuredVideo != nil else { return }
            recordVideoToolsUse(on: webView)
            presentUnifiedVideoPlayer(on: webView, frame: configuredVideoFrame, token: configuredVideoToken,
                autoplay: true)
        }

        private func recordVideoToolsUse(on webView: WKWebView) {
            guard webView === viewModel.webView, webView.configuration.websiteDataStore.isPersistent,
                  let url = webView.url else { return }
            onVideoToolsUsed?(url, webView.title ?? viewModel.pageTitle)
        }

        private func presentUnifiedVideoPlayer(on webView: WKWebView, frame: WKFrameInfo?, token: String, initialLandscape: Bool? = nil,
                                               autoplay: Bool? = nil, automatic: Bool = false, miniPlayer: Bool = false,
                                               fromContextMenu: Bool = false, initialMiniTop: CGFloat? = nil) {
            // Automatic handoff is opt-in. Explicit Soulo tool actions remain
            // available without altering the site's own fullscreen APIs.
            guard !automatic || VideoPlaybackPreferences.takesOverWebPlayers() else { return }
            #if SOULO_ACCEPTANCE
            NSLog("[SouloVideoTakeover] request auto:%d", automatic)
            #endif
            if automatic, webView.url?.scheme == "webkit-extension"
                || frame?.requestURL?.scheme == "webkit-extension"
                || frame?.securityOrigin.protocol == "webkit-extension" { return }
            // WebKit already owns the playable media document and its AVKit
            // session. Observing it is not a request to replace that player.
            if automatic, let directVideoDocumentURL, directVideoDocumentURL == webView.url { return }
            guard unifiedVideoPlayerTask == nil else { return }
            consumedAutomaticMini = true
            if VideoPlaybackPreferences.preloadsVideo() { WebVideoPreloader.shared.cancel(on: webView, keepReady: true) }
            let generation = navigationGeneration
            let miniReservation = miniPlayer ? MediaSession.shared.reservePreparation() : nil
            let requestPage = frame?.isMainFrame == false ? frame?.requestURL : webView.url
            let youtube = requestPage.flatMap { YouTubePlayerSource.supportsPlayback(from: $0) ? $0 : nil }
            let requestID = UUID()
            unifiedVideoRequestID = requestID
            let pending: PendingWebVideo?
            if !automatic, initialMiniTop == nil, !miniPlayer || youtube != nil {
                pending = PendingWebVideo(mini: miniPlayer, landscape: initialLandscape,
                    initialMiniTop: miniPlayer ? WebMediaPlaybackContext.pageTop(in: webView) : nil) { [weak self] timedOut in
                    guard let self, self.unifiedVideoRequestID == requestID else { return }
                    self.unifiedVideoRequestID = nil
                    self.unifiedVideoPlayerTask?.cancel()
                    self.unifiedVideoPlayerTask = nil
                    // Cancellation can arrive while the source window is settling after handoff.
                    if !miniPlayer, self.videoFullscreenOrientation.handingOff {
                        self.videoFullscreenOrientation.end(token: token)
                    }
                    if timedOut { self.viewModel.videoOrientationError = ToolText.text("media_start_timeout") }
                }
                pendingVideoWindow = pending
                if youtube != nil { pending?.show() }
            } else { pending = nil }
            unifiedVideoPlayerTask = Task { @MainActor [weak self, weak webView] in
                // Keep inline playback running during the probe. Fast and cached
                // sources should never flash the cancellable loading screen.
                var loadingHint: Task<Void, Never>?
                if let pending, youtube == nil {
                    loadingHint = Task { @MainActor [weak self] in
                        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                        guard self?.unifiedVideoRequestID == requestID,
                              self?.navigationGeneration == generation else { return }
                        pending.show()
                    }
                }
                defer {
                    loadingHint?.cancel()
                    pending?.finish()
                    if self?.unifiedVideoRequestID == requestID {
                        self?.pendingVideoWindow = nil
                        self?.unifiedVideoRequestID = nil
                        self?.unifiedVideoPlayerTask = nil
                    }
                }
                // Unlike an explicit tap, an opt-in page arrival must not interrupt
                // another tab or surface an error if the page player cannot transfer.
                let autoMini = initialMiniTop != nil
                guard let self, let webView, !Task.isCancelled,
                      !autoMini || self.automaticMiniWindow(for: webView) != nil else { return }
                func playInPage(fallback: Bool) async -> Bool {
                    let handled = try? await webView.callAsyncJavaScript(
                        "return window.__souloVideoOrientation?.playInPage(token, mini, fallback);",
                        arguments: ["token": token, "mini": miniPlayer, "fallback": fallback],
                        in: frame, contentWorld: WebVideoOrientationRuntime.world)
                    return handled as? Bool == true
                }
                // Toolbar taps already took this path synchronously in the frame.
                if fromContextMenu, !autoMini, youtube == nil {
                    if await playInPage(fallback: false) { return }
                    guard self.navigationGeneration == generation, !Task.isCancelled else { return }
                }
                let document = webView.url
                let resource = await WebResourceInspectionService.playbackTarget(webView: webView, frame: frame, token: token)
                guard self.viewModel.webView === webView, webView.url == document else { return }
                #if SOULO_ACCEPTANCE
                NSLog("[SouloVideoTakeover] resolved:%d token:%d", resource != nil, self.nativeVideoFullscreenToken == token)
                #endif
                guard self.navigationGeneration == generation, !Task.isCancelled else { return }
                if automatic, !VideoPlaybackPreferences.takesOverWebPlayers() || self.nativeVideoFullscreenToken != token { return }
                guard let resource else {
                    // A blob may be playable only by its original frame. Automatic
                    // handoffs already have a fullscreen WebKit session.
                    guard !automatic, !autoMini, !(await playInPage(fallback: true)),
                          self.navigationGeneration == generation, !Task.isCancelled else { return }
                    self.viewModel.videoOrientationError = ToolText.text("media_unavailable")
                    return
                }
                @MainActor func presentPageStream(_ page: URL) async {
                    guard !automatic, !Task.isCancelled, self.navigationGeneration == generation,
                          self.viewModel.webView === webView, webView.window != nil else { return }
                    let session = MediaSession.shared
                    let reservation = miniReservation ?? session.reservePreparation()
                    guard !autoMini || self.automaticMiniWindow(for: webView) != nil,
                          session.ownsPreparation(reservation), !session.pictureInPicture.active,
                          session.retainedPiPController == nil else { return }
                    let originalURL = webView.url
                    let state = try? await webView.callAsyncJavaScript(
                        "return window.__souloVideoOrientation?.exitForPlayer(token);",
                        arguments: ["token": token], in: frame, contentWorld: WebVideoOrientationRuntime.world) as? [String: Any]
                    guard let state, !Task.isCancelled, self.navigationGeneration == generation,
                          session.ownsPreparation(reservation), webView.url == originalURL else { return }
                    let time = state["time"] as? Double ?? 0
                    let playing = state["playing"] as? Int == 1
                    let target = WebMediaResource(kind: .video, url: page, title: resource.title, posterURL: nil,
                        delivery: .youtubeSABR, sourcePageURL: page)
                    let context = WebMediaPlaybackContext(resource: target, pageURL: page,
                        sourceWebView: webView, episodeList: nil, initialMiniTop: initialMiniTop)
                    context.startsInMiniPlayer = true
                    if autoMini { context.automaticMiniSource = self.viewModel.mediaSession }
                    let source = YouTubePlayerSource(url: page, original: webView) { [weak self, weak webView] in
                        guard let self, let webView, self.navigationGeneration == generation,
                              webView.url == originalURL else { return }
                        webView.callAsyncJavaScript("window.__souloVideoOrientation?.resumeAfterPlayerFailure(token,playing);",
                            arguments: ["token": token, "playing": playing], in: frame,
                            in: WebVideoOrientationRuntime.world, completionHandler: nil)
                        if !autoMini { self.viewModel.videoOrientationError = ToolText.text("media_unavailable") }
                    }
                    source.onFinish = { [weak self, weak webView] position in
                        // Search results recycle the same video element across different cards.
                        guard let self, let webView, self.navigationGeneration == generation, webView.url == originalURL,
                              youtube == page,
                              position.isFinite, position > 0 else { return }
                        webView.callAsyncJavaScript("""
                            const video = [...document.querySelectorAll('video')].find(v => v.getAttribute('data-soulo-media-id') === token);
                            if (video?.paused && Number.isFinite(video.duration) && position <= video.duration) video.currentTime = position;
                            """, arguments: ["token": token, "position": position], in: frame,
                            in: WebVideoOrientationRuntime.world, completionHandler: nil)
                    }
                    session.adoptPagePlayer(source, context: context, time: time.isFinite ? max(0, time) : 0,
                        initialRate: (state["rate"] as? NSNumber)?.floatValue ?? 1,
                        landscape: state["landscape"] as? Bool ?? initialLandscape ?? true, fullscreen: !miniPlayer)
                }
                if let youtube, resource.delivery == .youtubeSABR {
                    let page = YouTubePlayerSource.isPreviewPage(youtube) ? resource.url : youtube
                    guard YouTubePlayerSource.accepts(page) else {
                        if !automatic && !autoMini { self.viewModel.videoOrientationError = ToolText.text("media_unavailable") }
                        return
                    }
                    await presentPageStream(page)
                    return
                }
                // Prepare the replacement while the webpage can still play.
                // The same asset is handed to the player after capturing its position.
                async let preparation = WebResourceMediaService.asset(for: resource, webView: webView, cacheForPlayback: true)
                if automatic {
                    // AVKit announces begin before its presentation transition
                    // finishes. An exit during that transition is ignored.
                    try? await Task.sleep(for: .milliseconds(650))
                    guard !Task.isCancelled, self.navigationGeneration == generation else { return }
                }
                let asset = await preparation
                guard !Task.isCancelled, self.navigationGeneration == generation else { return }
                if let youtube, !automatic, !(await Self.canOpenReplacement(asset)) {
                    await presentPageStream(youtube)
                    return
                }
                guard !Task.isCancelled, self.navigationGeneration == generation else { return }
                if automatic {
                    // The URL can require credentials held by the page player. Keep it in
                    // fullscreen until the replacement has opened the media independently.
                    guard self.nativeVideoFullscreenToken == token,
                          await Self.canOpenReplacement(asset),
                          !Task.isCancelled, self.navigationGeneration == generation,
                          VideoPlaybackPreferences.takesOverWebPlayers(),
                          self.nativeVideoFullscreenToken == token else { return }
                }
                if let miniReservation {
                    await self.startMiniPlayer(resource: resource, asset: asset, webView: webView, frame: frame,
                        token: token, reservation: miniReservation, initialMiniTop: initialMiniTop)
                    return
                }
                if let loadingHint {
                    loadingHint.cancel()
                    pending?.finish()
                }
                // Capture the browser before WebKit moves or releases its player window.
                if let scene = webView.window?.windowScene {
                    self.videoFullscreenOrientation.prepare(token: token, scene: scene,
                        prefersLandscape: VideoOrientation.fullscreenLandscape(video: initialLandscape, scene: scene), sourceView: webView)
                }
                self.videoFullscreenOrientation.handOff()
                let state = try? await webView.callAsyncJavaScript("return window.__souloVideoOrientation?.exitForPlayer(token);",
                    arguments: ["token": token], in: frame, contentWorld: WebVideoOrientationRuntime.world) as? [String: Any]
                let landscape = (state?["landscape"] as? Bool) ?? initialLandscape
                let wasPlaying = (state?["playing"] as? Double) != 0
                #if SOULO_ACCEPTANCE
                NSLog("[SouloVideoTakeover] exit state:%@", String(describing: state))
                #endif
                var settled = 0
                for attempt in 0..<160 {
                    guard !Task.isCancelled, self.navigationGeneration == generation else { return }
                    if self.nativeVideoFullscreenToken == token, attempt % 4 == 0 {
                        let stillFullscreen = try? await webView.callAsyncJavaScript(
                            "return window.__souloVideoOrientation?.nativeFullscreenState(token);",
                            arguments: ["token": token], in: frame, contentWorld: WebVideoOrientationRuntime.world) as? Bool
                        if stillFullscreen == false {
                            self.nativeVideoFullscreenToken = nil
                            self.pendingFullscreenPlaybackFrame = nil
                        } else if attempt == 12 {
                            // Some WebKit versions only service the page-world
                            // presentation API while their AVKit window is key.
                            _ = try? await webView.callAsyncJavaScript("""
                                const video = Array.from(document.querySelectorAll('video')).find(v => v.getAttribute('data-soulo-media-id') === token);
                                if (video?.webkitDisplayingFullscreen || video?.webkitPresentationMode === 'fullscreen') {
                                    if (typeof video.webkitExitFullscreen === 'function') video.webkitExitFullscreen();
                                    else video.webkitSetPresentationMode?.('inline');
                                }
                                """, arguments: ["token": token], in: frame, contentWorld: .page)
                        }
                    }
                    // AVKit can leave its retired media window key after the
                    // DOM has confirmed exit. Restore the owning browser window
                    // before presenting the user-requested replacement there.
                    if self.nativeVideoFullscreenToken != token,
                       let window = self.browserPresentationWindow, webView.window === window,
                       window.windowScene?.activationState == .foregroundActive, !window.isKeyWindow {
                        window.makeKeyAndVisible()
                    }
                    let host = self.topViewController(for: webView)
                    if self.nativeVideoFullscreenToken != token, host?.transitionCoordinator == nil,
                       host?.isBeingDismissed == false,
                       self.browserPresentationWindow?.isKeyWindow != false,
                       host?.viewIfLoaded.map({ webView.isDescendant(of: $0) }) == true {
                        settled += 1
                    } else { settled = 0 }
                    if settled >= 2 { break }
                    do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                }
                #if SOULO_ACCEPTANCE
                NSLog("[SouloVideoTakeover] settled:%d token:%d key:%d descendant:%d", settled,
                    self.nativeVideoFullscreenToken == token, self.browserPresentationWindow?.isKeyWindow == true,
                    self.topViewController(for: webView)?.viewIfLoaded.map { webView.isDescendant(of: $0) } == true)
                #endif
                if automatic, !VideoPlaybackPreferences.takesOverWebPlayers() { return }
                guard settled >= 2 else {
                    _ = try? await webView.callAsyncJavaScript("window.__souloVideoOrientation?.resumeAfterPlayerFailure(token,playing);",
                        arguments: ["token": token, "playing": wasPlaying], in: frame, contentWorld: WebVideoOrientationRuntime.world)
                    self.videoFullscreenOrientation.end()
                    if !automatic { self.viewModel.videoOrientationError = ToolText.text("media_unavailable") }
                    return
                }
                self.videoFullscreenOrientation.rebaseSource(on: webView)
                guard !Task.isCancelled, self.navigationGeneration == generation else { return }
                let time = max(0, state?["time"] as? Double ?? 0)
                let rate = (state?["rate"] as? Double).flatMap { time > 0 ? Float($0) : nil }
                var playback = WebVideoPlaybackRequest(resource: resource, time: time,
                    orientation: self.videoFullscreenOrientation, initialFullscreenLandscape: landscape, preparedAsset: asset,
                    playing: autoplay ?? wasPlaying, rate: rate)
                if youtube == nil, token != "__soulo_configured" {
                    let page = webView.url
                    playback.refreshSource = { [weak self, weak webView] in
                        guard let self, let webView, self.viewModel.webView === webView,
                              webView.url == page, self.navigationGeneration == generation else { return nil }
                        let updated = await WebResourceInspectionService.playbackTarget(webView: webView, frame: frame, token: token)
                        guard !Task.isCancelled, self.viewModel.webView === webView, webView.url == page,
                              self.navigationGeneration == generation else { return nil }
                        return updated
                    }
                }
                if VideoPlaybackPreferences.preloadsVideo(), youtube == nil, let frame, token != "__soulo_configured" {
                    WebVideoPreloader.shared.willPresent(in: webView, frame: frame, token: token)
                }
                self.viewModel.presentWebVideo(playback)
            }
        }

        private func startMiniPlayer(resource: WebMediaResource, asset: AVURLAsset, webView: WKWebView,
                                     frame: WKFrameInfo?, token: String, reservation: UUID, initialMiniTop: CGFloat?) async {
            let generation = navigationGeneration
            let session = MediaSession.shared
            let autoMini = initialMiniTop != nil
            func isCurrent() -> Bool {
                !Task.isCancelled && navigationGeneration == generation && session.ownsPreparation(reservation)
                    && viewModel.webView === webView && webView.window != nil
                    && (!autoMini || automaticMiniWindow(for: webView) != nil)
            }
            guard isCurrent() else { return }
            let pageURL = resource.sourcePageURL ?? viewModel.currentURL
            let context = WebMediaPlaybackContext(resource: resource, pageURL: pageURL,
                sourceWebView: webView, episodeList: viewModel.episodeList, initialMiniTop: initialMiniTop)
            context.startsInMiniPlayer = true
            if autoMini { context.automaticMiniSource = viewModel.mediaSession }
            let source = DownloadPlaybackSource(asset: asset, pageURL: pageURL, webView: webView)
            source.webMediaContext = context
            let original = asset.url.isFileURL ? asset.url : resource.url

            // Match explicit fullscreen playback. AVFoundation's isPlayable probe can time
            // out for large MP4s and cannot decide whether the compatibility decoder works.
            let prepared: (source: SouloMediaPlaybackSource, context: VideoPlaybackRequestContext)?
            do {
                prepared = source.usesWebAdFiltering ? nil
                    : try await SouloMediaPlaybackSource.prepareTransfer(native: source, originalURL: original)
            } catch {
                if !autoMini && isCurrent() { viewModel.videoOrientationError = ToolText.text("media_unavailable") }
                return
            }
            guard isCurrent() else { return }
            guard !session.pictureInPicture.active, session.retainedPiPController == nil else {
                viewModel.videoOrientationError = ToolText.text("media_pip_unavailable")
                return
            }
            let state = try? await webView.callAsyncJavaScript("return window.__souloVideoOrientation?.exitForPlayer(token);",
                arguments: ["token": token], in: frame, contentWorld: WebVideoOrientationRuntime.world) as? [String: Any]
            guard isCurrent() else { return }
            guard let state else {
                if !autoMini { viewModel.videoOrientationError = ToolText.text("media_unavailable") }
                return
            }
            let time = max(0, state["time"] as? Double ?? 0)
            let rate = (state["rate"] as? Double).map { Float($0) }
            let wasPlaying = (state["playing"] as? Double ?? 0) != 0
            context.initialVideoLandscape = state["landscape"] as? Bool
            context.miniStartupFailure = { [weak self, weak webView, weak context, weak session] in
                guard let self, let webView, let context, let session, self.navigationGeneration == generation,
                      self.viewModel.webView === webView, session.webMediaContext === context,
                      session.showsMiniPlayer, webView.window != nil else { return }
                session.stop()
                if !autoMini { self.viewModel.videoOrientationError = ToolText.text("media_unavailable") }
                if wasPlaying {
                    _ = try? await webView.callAsyncJavaScript("window.__souloVideoOrientation?.resumeAfterPlayerFailure(token,true);",
                        arguments: ["token": token], in: frame, contentWorld: WebVideoOrientationRuntime.world)
                }
            }
            if let prepared {
                MatroskaPlayback().open(prepared.source.url, resourceLease: prepared.source,
                    persistPosition: source.persistsPosition, startAt: time, autoplay: true,
                    requestContext: prepared.context, title: resource.title, originalURL: original, initialRate: rate)
            } else {
                session.open(url: resource.url, title: resource.title, pageURL: pageURL,
                    asset: asset, webView: webView, reservation: reservation, downloadSource: source,
                    startAt: time, autoplay: true, initialRate: rate)
            }
        }

        private static func canOpenReplacement(_ asset: AVURLAsset) async -> Bool {
            await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    await withTaskCancellationHandler {
                        (try? await asset.load(.isPlayable)) == true
                    } onCancel: {
                        asset.cancelLoading()
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(8))
                    return false
                }
                let canOpen = await group.next() ?? false
                group.cancelAll()
                return canOpen
            }
        }

        private var lastEpisodeDockConfiguration: (Bool, Bool)?
        func synchronizeEpisodeDock(enabled: Bool, toolsEnabled: Bool, on webView: WKWebView, force: Bool = false) {
            guard webView === viewModel.webView else { return }
            if !force, let last = lastEpisodeDockConfiguration, last.0 == enabled, last.1 == toolsEnabled { return }
            lastEpisodeDockConfiguration = (enabled, toolsEnabled)
            webView.evaluateCompatibleJavaScript("window.__souloEpisodes?.configure({enabled:true,dockEnabled:\(enabled),watchChanges:\(enabled || toolsEnabled)});",
                in: nil, in: WebEpisodeRuntime.world, completionHandler: nil)
        }

        private func refreshInlineTools(in webView: WKWebView) {
            for frame in [nil] + viewModel.mediaFrameInfos.map(Optional.init) {
                webView.evaluateCompatibleJavaScript("window.__souloVideoOrientation?.refreshInlineAvailability?.();",
                    in: frame, in: WebVideoOrientationRuntime.world, completionHandler: nil)
            }
        }

        func synchronizeVideoTools(enabled: Bool, on webView: WKWebView, in target: WKFrameInfo? = nil,
                                   holdSpeed: Double? = nil,
                                   downloadControlsVisible: Bool? = nil, preloadsVideo: Bool? = nil) {
            guard webView === viewModel.webView else { return }
            let speed = VideoPlaybackPreferences.holdSpeeds.contains(holdSpeed ?? 0) ? holdSpeed! : VideoPlaybackPreferences.holdSpeed()
            let downloadControls = downloadControlsVisible ?? VideoPlaybackPreferences.showsWebDownloadControls()
            if let preloadsVideo {
                if preloadsVideo, lastVideoPreload == false, enabled { refreshInlineTools(in: webView) }
                lastVideoPreload = preloadsVideo
            }
            if target == nil, lastVideoToolsEnabled == enabled, lastVideoHoldSpeed == speed,
               lastVideoDownloadControlsVisible == downloadControls { return }
            if target == nil {
                lastVideoToolsEnabled = enabled; lastVideoHoldSpeed = speed
                lastVideoDownloadControlsVisible = downloadControls
            }
            let frames: [WKFrameInfo?] = target.map { [Optional($0)] } ?? ([nil] + viewModel.mediaFrameInfos.map(Optional.init))
            for frame in frames {
                webView.evaluateCompatibleJavaScript("window.__souloVideoHoldSpeed?.setRate(\(speed));window.__souloVideoOrientation?.setToolsEnabled(\(enabled));window.__souloVideoOrientation?.setDownloadControlsVisible(\(downloadControls));",
                    in: frame, in: WebVideoOrientationRuntime.world, completionHandler: nil)
            }
        }

        private func synchronizeVideoControlScale(on webView: WKWebView, in target: WKFrameInfo? = nil) {
            guard viewModel.webView === webView else { return }
            let zoom = viewModel.pageZoom, scale = webView.scrollView.zoomScale
            guard zoom.isFinite, scale.isFinite, zoom > 0, scale > 0 else { return }
            if let target, !target.isMainFrame,
               let last = lastVideoControlScale, last.generation == navigationGeneration,
               abs(last.zoom - Double(zoom)) < 0.0001 {
                applyVideoControlScale(last.scale, zoom: last.zoom, on: webView, in: target)
                return
            }
            if target == nil, let last = lastVideoScaleInput, last.generation == navigationGeneration,
               last.scale == scale, last.zoom == zoom { return }
            lastVideoScaleInput = (navigationGeneration, scale, zoom)
            // The owning document reports its real CSS viewport and current
            // content zoom. Its URL and zoom are checked before forwarding to
            // embedded players, so an outgoing document cannot resize them.
            webView.evaluateCompatibleJavaScript("window.__souloVideoOrientation?.setContentZoom(\(Double(zoom)));",
                in: nil, in: WebVideoOrientationRuntime.world, completionHandler: nil)
        }

        private func applyVideoControlScale(_ scale: Double, zoom: Double, on webView: WKWebView, in target: WKFrameInfo? = nil) {
            guard viewModel.webView === webView else { return }
            // Height-only viewport changes and WebKit layout callbacks must not
            // fan out identical scripts to every media frame. A ready/restored
            // frame still receives its explicit initialization below.
            if target == nil {
                if let last = lastVideoControlScale, last.generation == navigationGeneration,
                   abs(last.scale - scale) < 0.0001, abs(last.zoom - zoom) < 0.0001 { return }
                lastVideoControlScale = (navigationGeneration, scale, zoom)
            }
            let source = "window.__souloVideoOrientation?.setPageScale(\(scale),\(zoom));"
            let frames: [WKFrameInfo?] = target.map { [Optional($0)] }
                ?? ([nil] + viewModel.mediaFrameInfos.map { Optional($0) })
            for frame in frames {
                webView.evaluateCompatibleJavaScript(source, in: frame, in: WebVideoOrientationRuntime.world, completionHandler: nil)
            }
            webView.evaluateCompatibleJavaScript("window.__souloEpisodes?.setContentZoom(\(zoom));", in: nil,
                in: WebEpisodeRuntime.world, completionHandler: nil)
        }

        private func refreshSiteEpisodeData(on webView: WKWebView) {
            guard webView === viewModel.webView, let url = webView.url else { return }
            let generation = navigationGeneration
            webView.evaluateJavaScript(WebEpisodeSiteData.script) { [weak self, weak webView] result, _ in
                guard let self, let webView, self.viewModel.webView === webView,
                      self.navigationGeneration == generation, webView.url == url,
                      let body = result as? [String: Any] else { return }
                let list = WebEpisodeList.parse(body, pageURL: url)
                guard let data = try? JSONEncoder().encode(list?.sources ?? []),
                      let sources = try? JSONSerialization.jsonObject(with: data) else { return }
                // The isolated runtime merges page data with DOM links and
                // reports one result, including when cached page data disappears.
                webView.callAsyncJavaScript("window.__souloEpisodes?.setPageSources(sources);",
                    arguments: ["sources": sources], in: nil, in: WebEpisodeRuntime.world, completionHandler: nil)
            }
        }

        @MainActor
        private func focusAccessibilityOnLoadedPage(_ webView: WKWebView) {
            guard UIAccessibility.isVoiceOverRunning else { return }
            let fallback = webView.url?.host ?? LanguageManager.shared.localizedString("accessibility_search_results")
            let pageName = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let announcement = AppAccessibility.formatted(
                "accessibility_page_loaded",
                pageName?.isEmpty == false ? pageName! : fallback
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak webView] in
                guard let webView, UIAccessibility.isVoiceOverRunning else { return }
                UIAccessibility.post(notification: .screenChanged, argument: webView)
                AppAccessibility.announce(announcement, after: 0.35)
            }
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            guard isCurrentNavigation(navigation, in: webView) else { return }
            viewModel.cancelHistoryPositionRestore()
            viewModel.finishHistoryPreview()
            viewModel.mediaSession.finishNavigation(restoreInterruptedMedia: !WebNavigationErrorClassifier.isMediaHandoff(error))
            latestNavigation = navigation
            navigationFinished = true
            if provisionalNavigation === navigation { provisionalNavigation = nil }
            handleNavigationError(error)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            guard isCurrentNavigation(navigation, in: webView) else { return }
            latestNavigation = navigation
            navigationFinished = true
            if provisionalNavigation === navigation { provisionalNavigation = nil }
            if retryHTTPFallbackIfNeeded(on: webView, error: error) {
                return
            }
            viewModel.cancelHistoryPositionRestore()
            viewModel.finishHistoryPreview()
            viewModel.mediaSession.finishNavigation(restoreInterruptedMedia: !WebNavigationErrorClassifier.isMediaHandoff(error))
            handleNavigationError(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard webView === viewModel.webView else { return }
            WebVideoPreloader.discard(on: webView)
            restoredFromPageCache = false
            viewModel.cancelHistoryPositionRestore()
            viewModel.beginPageNavigation(afterWebContentTermination: true)
            viewModel.finishHistoryRestoration()
            BrowserStartupTrace.mark("web_content_terminated")
            pendingHistoryNavigation = nil
            let url = webView.url ?? viewModel.requestedNavigationURL ?? viewModel.currentURL
            provisionalNavigation = nil
            latestNavigation = nil
            navigationFinished = true
            pendingVideoWindow?.cancel()
            navigationGeneration = UUID()
            cancelPendingChildWindows()
            cancelUserScriptRequests()
            cancelDomainConfirmation()
            clearVideoAwake()
            videoFullscreenOrientation.end()
            configuredVideoProbe?.cancel()
            configuredVideoProbe = nil
            clearConfiguredVideo(on: nil)
            pageEdgeSampler.reset()
            viewModel.cancelMarkingAdvertisement()
            pageEndBackdrop.reset()
            viewModel.cancelBackwardTraversal()
            viewModel.finishHistoryPreview()
            viewModel.clearUserScriptMenuCommands()
            viewModel.mediaSession.finishNavigation()
            webView.scrollView.refreshControl?.endRefreshing()

            guard let url else {
                viewModel.updateLoading(false)
                return
            }
            let now = ContinuousClock.now
            let canRecover = isRecoverableWebPageURL(url, in: webView)
            // Several inactive tabs can lose one content process together.
            // Recover the visible tab and bound retries across redirects.
            if canRecover, webView.window != nil, !viewModel.mediaSession.navigationWasCancelled,
               lastWebContentRecovery.map({ $0.duration(to: now) >= .seconds(30) }) ?? true {
                lastWebContentRecovery = now
                viewModel.recordNavigationRequest(url)
                viewModel.updateLoading(true)
                let generation = navigationGeneration
                // Let WebKit finish tearing down the old process before asking for a new one.
                DispatchQueue.main.async { [weak self, weak webView] in
                    guard let self, let webView, self.viewModel.webView === webView,
                          self.navigationGeneration == generation, self.viewModel.errorMessage == nil,
                          self.viewModel.currentURL == url, !self.viewModel.hasPresentedContent,
                          !self.viewModel.mediaSession.navigationWasCancelled else { return }
                    self.viewModel.updateLoading(true)
                    if webView.url != url || webView.reload() == nil {
                        self.viewModel.loadURL(url, keepSnapshotUntilLoaded: true)
                    }
                    // A reload can return a navigation but never launch a replacement
                    // process. didStartProvisionalNavigation changes the generation, so
                    // this deadline never applies to a slow server or its subresources.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak webView] in
                        guard let self, let webView, self.viewModel.webView === webView,
                              self.navigationGeneration == generation, self.viewModel.isLoading,
                              self.viewModel.currentURL == url, !self.viewModel.hasPresentedContent else { return }
                        self.viewModel.setError(LanguageManager.shared.localizedString("load_error"), failingURL: url)
                    }
                }
            } else {
                viewModel.setError(LanguageManager.shared.localizedString("load_error"), failingURL: url)
            }
        }

        private func isCurrentNavigation(_ navigation: WKNavigation?, in webView: WKWebView) -> Bool {
            guard webView === viewModel.webView, !navigationFinished else { return false }
            // A retained WebView may be reattached during a load, before this
            // coordinator observes didStart. Adopt that first callback, while
            // rejecting superseded and already completed navigation objects.
            return latestNavigation == nil || latestNavigation === navigation
        }

        private func handleNavigationError(_ error: Error) {
            guard !WebNavigationErrorClassifier.isExpectedInterruption(error) else { return }
            viewModel.cancelBackwardTraversal()
            viewModel.webView?.scrollView.refreshControl?.endRefreshing()
            let nsError = error as NSError
            let message: String
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet:
                message = LanguageManager.shared.localizedString("error_no_internet")
            case NSURLErrorTimedOut:
                message = LanguageManager.shared.localizedString("error_timeout")
            case NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted:
                message = LanguageManager.shared.localizedString("error_ssl")
            default:
                message = error.localizedDescription
            }
            let networkFailure = nsError.domain == NSURLErrorDomain && [
                NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed,
                NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff
            ].contains(nsError.code)
            viewModel.setError(message, failingURL: failingURL(from: nsError), allowsOfflineCopy: networkFailure)
        }

        private func isRecoverableWebPageURL(_ url: URL, in webView: WKWebView) -> Bool {
            let scheme = url.scheme?.lowercased()
            if scheme == "http" || scheme == "https" { return true }
            if #available(iOS 18.4, *), scheme == "webkit-extension" {
                return webView.configuration.webExtensionController?.extensionContext(for: url) != nil
            }
            return false
        }

        // MARK: HTTP Auth Challenge
        func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            completionHandler(.performDefaultHandling, nil)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            preferences.preferredContentMode = viewModel.isDesktopModeEnabled ? .desktop : .mobile
            let decide: (WKNavigationActionPolicy) -> Void = { [weak self] policy in
                if policy == .allow, navigationAction.targetFrame?.isMainFrame == true {
                    // Never turn form submissions, history restores or a redirect from
                    // the Google proxy back to the original into translation requests.
                    self?.cacheableMainRequest = navigationAction.request.httpMethod == "GET"
                        && navigationAction.navigationType != .formSubmitted && navigationAction.navigationType != .formResubmitted
                        && navigationAction.request.value(forHTTPHeaderField: "Authorization") == nil
                    if self?.cacheableMainRequest == false { self?.viewModel.tabPage.rejectRequest() }
                    self?.allowsAutomaticTranslation = navigationAction.request.httpMethod == "GET"
                        && navigationAction.navigationType != .backForward
                        && navigationAction.navigationType != .formSubmitted
                        && navigationAction.navigationType != .formResubmitted
                        && (!isGoogleTranslationPageURL(webView.url) || navigationAction.navigationType == .linkActivated
                            || self?.viewModel.requestedNavigationURL == navigationAction.request.url)
                    if navigationAction.navigationType != .backForward {
                        self?.viewModel.rememberPositionBeforeNavigation(in: webView)
                    }
                    self?.synchronizeUserScriptStorage(on: webView)
                    BrowserImagePolicy.allowNavigation(in: webView) { result in
                        if result == .cancel, let self, webView === self.viewModel.webView {
                            self.viewModel.setError(LanguageManager.shared.localizedString("load_error"),
                                                    failingURL: navigationAction.request.url)
                        }
                        decisionHandler(result, preferences)
                    }
                    return
                }
                decisionHandler(policy, preferences)
            }
            guard let url = navigationAction.request.url else {
                decide(.cancel)
                return
            }

            if url.scheme?.lowercased() == "soulo", url.host?.lowercased() == SearchPlatformDraft.command {
                decide(.cancel)
                let requestedByTap = navigationAction.navigationType == .linkActivated
                    || (navigationAction.navigationType == .other && hasRecentInteraction(navigationAction, in: webView))
                let draft = SearchPlatformDraft(link: url)
                BrowserStartupTrace.mark("search_platform_link", detail:
                    "type=\(navigationAction.navigationType.rawValue) main=\(navigationAction.sourceFrame.isMainFrame) tap=\(requestedByTap) valid=\(draft != nil)")
                guard navigationAction.sourceFrame.isMainFrame, requestedByTap, let draft else { return }
                navigationGesture = nil
                viewModel.searchPlatformDraft = draft
                return
            }

            if url.scheme?.lowercased() == "soulo", url.host?.lowercased() == "install-userscript" {
                decide(.cancel)
                guard navigationAction.sourceFrame.isMainFrame, navigationAction.navigationType == .linkActivated,
                      webView.configuration.websiteDataStore.isPersistent,
                      let page = navigationAction.sourceFrame.requestURL,
                      let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
                      let source = URL(string: value),
                      BrowserExtensionInstallCandidate.isInstallLink(source, from: page) else { return }
                NotificationCenter.default.post(name: .browserUserScriptInstallRequested, object: viewModel,
                                                userInfo: ["url": source])
                return
            }

            if url.scheme?.lowercased() == "soulo", url.host?.lowercased() == "install-extension" {
                decide(.cancel)
                guard navigationAction.navigationType == .linkActivated
                        || (navigationAction.navigationType == .other && hasRecentInteraction(navigationAction, in: webView)),
                      case let .installExtension(source) = SouloURLRoute.parse(url) else { return }
                // Present the existing explicit installer; keep this document and
                // never start a package download from a website navigation alone.
                NotificationCenter.default.post(name: .webExtensionStoreInstallRequested, object: viewModel,
                                                userInfo: ["url": source.absoluteString])
                return
            }

            if (url.scheme?.lowercased() == "soulo" && url.host?.lowercased() == "custom-market")
                || SouloURLRoute.parseUniversalCustomMarketLink(url) != nil {
                decide(.cancel)
                guard navigationAction.navigationType == .linkActivated
                        || (navigationAction.navigationType == .other && hasRecentInteraction(navigationAction, in: webView)),
                      let route = SouloURLRoute.parse(url) else { return }
                switch route {
                case .customMarket(let workID):
                    NotificationCenter.default.post(name: .customMarketWorkRequested, object: viewModel,
                                                    userInfo: ["workID": workID])
                case .customMarketWebLogin(let ticket):
                    NotificationCenter.default.post(name: .customMarketWorkRequested, object: viewModel,
                                                    userInfo: ["loginTicket": ticket])
                default: break
                }
                return
            }

            if handlePeerDownloadNavigation(navigationAction, in: webView) {
                decide(.cancel)
                return
            }

            // A declared/native opener already chose this destination. Other
            // script-created windows still use cross-domain confirmation.
            let admittedWindowRequest = admittedWindowNavigationURL == url
            if admittedWindowRequest { admittedWindowNavigationURL = nil }
            let nativeRequest = (webView as? AccessibleWebView)?.consumeNativeNavigation(to: url) == true
                || (admittedWindowRequest && userInitiatedNavigationChain)
            if !nativeRequest, navigationAction.navigationType == .other,
               navigationAction.targetFrame?.isMainFrame == true, navigationAction.sourceFrame.isMainFrame,
               navigationAction.request.httpMethod == "GET",
               WebNavigationPolicyService.shared.isAutomaticAppRoundTrip(url, from: navigationAction.sourceFrame.requestURL),
               !(navigationGesture?.activation == true && hasRecentInteraction(navigationAction, in: webView)) {
                if !viewModel.currentDocumentHasUserInteraction {
                    viewModel.recordAutomaticAppLaunch(in: webView)
                }
                decide(.cancel)
                return
            }
            if !nativeRequest, navigationAction.navigationType == .other,
               let source = navigationAction.sourceFrame.requestURL ?? webView.url,
               AdBlockService.isMTYYBottomAdRedirect(url, from: source),
               AdBlockSettingsService.filteringEnabled(),
               !AdBlockSettingsService.isHostAllowlisted(source.host) {
                decide(.cancel)
                return
            }
            // Preserve WebKit's history item, page cache and interactive transition.
            if navigationAction.navigationType == .backForward {
                let isMainFrame = navigationAction.targetFrame?.isMainFrame != false
                let source = navigationAction.sourceFrame.requestURL ?? webView.url
                if isMainFrame, webView === viewModel.webView,
                   let target = viewModel.historyTargetSkippingAutomaticRedirects(to: url, from: source, in: webView) {
                    let generation = navigationGeneration
                    decide(.cancel)
                    Task { @MainActor [weak self, weak webView] in
                        // Cancelling a history hop can move the cursor back to its source
                        // before this task runs. Both entries are unique in the same list.
                        guard let self, let webView, self.viewModel.webView === webView,
                              webView.navigationDelegate === self, self.navigationGeneration == generation,
                              let current = webView.backForwardList.currentItem,
                              current.url == source || current.url == url,
                              self.viewModel.historyTargetSkippingAutomaticRedirects(to: url, from: source, in: webView) === target
                        else { return }
                        webView.go(to: target)
                    }
                    return
                }
                if isMainFrame { BrowserStartupTrace.mark("navigation_history") }
                viewModel.willNavigateHistory(in: webView, isMainFrame: isMainFrame, frameURL: url)
                viewModel.finishHistoryPreview()
                viewModel.mediaSession.allowUserNavigation()
                viewModel.mediaSession.finishNavigation()
                if isMainFrame {
                    // A pull started on the outgoing page must not reload the restored item.
                    if let refresh = webView.scrollView.refreshControl as? BrowserRefreshControl {
                        refresh.cancelPull()
                        if refresh.isRefreshing { refresh.endRefreshing() }
                    }
                    rememberPendingHistory(in: webView, from: navigationAction.sourceFrame.requestURL, to: url)
                    viewModel.recordNavigationRequest(url)
                }
                decide(.allow)
                return
            }
            if navigationAction.targetFrame?.isMainFrame == true {
                if let pending = pendingHistoryNavigation, pending.expiry > .now,
                   !nativeRequest, navigationAction.navigationType == .other,
                   navigationAction.sourceFrame.isMainFrame,
                   navigationAction.sourceFrame.requestURL == pending.source,
                   !isExplicitNavigation(navigationAction, in: webView) {
                    decide(.cancel)
                    recoverPendingHistory(pending, in: webView)
                    return
                }
                pendingHistoryNavigation = nil
                viewModel.finishHistoryRestoration()
            }
            if navigationAction.targetFrame?.isMainFrame == true {
                if navigationAction.navigationType == .reload {
                    viewModel.mediaSession.allowUserNavigation()
                } else if viewModel.mediaSession.navigationWasCancelled {
                    decide(.cancel)
                    return
                }
            }
            if nativeRequest, navigationAction.targetFrame?.isMainFrame == true { navigationOriginURL = url }
            guard nativeRequest || viewModel.manualAdSelection == nil else {
                decide(.cancel)
                return
            }

            if navigationAction.targetFrame?.isMainFrame == true {
                viewModel.cancelBackwardTraversal()
            }

            if navigationAction.targetFrame?.isMainFrame == true {
                if isExplicitNavigation(navigationAction, in: webView, nativeRequest: nativeRequest) {
                    userInitiatedNavigationChain = true
                } else if provisionalNavigation == nil {
                    userInitiatedNavigationChain = false
                }
            }

            let continueNavigation = { [self] in
                if ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                   !publishPendingWindowIfNeeded() { decide(.cancel); return }
                // An address typed in Soulo must reach the response policy first.
                // WebKit may flag an action as a download before its HTML MIME type
                // is known; honor that flag only for navigation initiated by a page.
                if BrowserDownloadPolicy.shouldDownloadNavigationAction(
                    requestedByPage: navigationAction.shouldPerformDownload,
                    nativeRequest: nativeRequest
                ) {
                    decide(.download)
                    return
                }

                switch WebNavigationPolicyService.shared.decision(for: url) {
                case .allow:
                    if handleBilibiliWebNavigation(navigationAction, in: webView, nativeRequest: nativeRequest,
                                                  cancel: { decide(.cancel) }) { return }
                    if routeLinkToTab(navigationAction, in: webView) { decide(.cancel); return }
                    let method = navigationAction.request.httpMethod?.uppercased() ?? "GET"
                    let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
                    if isMainFrame, method == "GET", navigationAction.sourceFrame.isMainFrame,
                       navigationAction.navigationType == .other,
                       !nativeRequest, !viewModel.currentDocumentHasUserInteraction,
                       !isExplicitNavigation(navigationAction, in: webView),
                       let source = navigationAction.sourceFrame.requestURL, source == webView.url {
                        var from = URLComponents(url: source, resolvingAgainstBaseURL: false)
                        var to = URLComponents(url: url, resolvingAgainstBaseURL: false)
                        from?.fragment = nil; to?.fragment = nil
                        if from?.url != to?.url { viewModel.recordAutomaticRedirect(in: webView) }
                    }
                    let shouldSkipPrivacyTransform = oneShotHTTPFallbacks.remove(url.absoluteString) != nil
                    let mayRewriteRequest = nativeRequest || navigationAction.navigationType == .linkActivated

                    if isMainFrame, method == "GET",
                       navigationAction.navigationType == .linkActivated,
                       let target = viewModel.googleFollowLinkTarget,
                       isGoogleTranslationPageURL(webView.url),
                       !isGoogleTranslationPageURL(url),
                       let translatedURL = googleTranslationURL(pageURL: url, target: target) {
                        decide(.cancel)
                        webView.load(URLRequest(url: translatedURL))
                        return
                    }

                    // Rewriting a history action cancels WebKit's interactive
                    // restoration and replaces it with a fresh load mid-swipe.
                    if mayRewriteRequest, method == "GET", navigationAction.navigationType != .backForward, !shouldSkipPrivacyTransform {
                        switch PrivacyNavigationService.shared.decision(for: url, isMainFrame: isMainFrame) {
                        case .allow:
                            break
                        case .redirect(let transformedURL):
                            if isHTTPSUpgrade(from: url, to: transformedURL) {
                                httpsUpgradeFallbacks[transformedURL.absoluteString] = url
                            }
                            let strippedCount = PrivacyNavigationService.shared.strippedTrackingParameterCount(from: url, to: transformedURL)
                            Task { @MainActor in
                                if self.isHTTPSUpgrade(from: url, to: transformedURL) {
                                    PrivacyProtectionService.shared.recordHTTPSUpgrade(for: transformedURL.host ?? url.host)
                                }
                                PrivacyProtectionService.shared.recordTrackingParametersStripped(strippedCount, for: transformedURL.host ?? url.host)
                            }
                            var transformedRequest = navigationAction.request
                            transformedRequest.url = transformedURL
                            if let privacyHeaderRequest = privacyHeaderRequestIfNeeded(for: transformedRequest) {
                                transformedRequest = privacyHeaderRequest
                                privacyHeaderBypassURLs.insert(privacyHeaderRequest.url?.absoluteString ?? transformedURL.absoluteString)
                            }
                            #if compiler(>=6.4)
                            if #available(iOS 27.0, *), isMainFrame {
                                // Preserve the admitted navigation instead of
                                // canceling it and starting an unrelated load.
                                preferences.alternateRequest = transformedRequest
                                privacyHeaderBypassURLs.remove(transformedRequest.url?.absoluteString ?? transformedURL.absoluteString)
                                viewModel.recordNavigationRequest(transformedURL)
                                viewModel.mediaSession.beginNavigation(to: transformedURL, navigationType: navigationAction.navigationType)
                                decide(.allow)
                                return
                            }
                            #endif
                            decide(.cancel)
                            webView.load(transformedRequest)
                            return
                        }
                    }

                    // Loading a rewritten request on WKWebView always navigates its
                    // main frame. Leave iframe requests and new-window contexts to
                    // WebKit instead of replacing the page that contains them.
                    if mayRewriteRequest, isMainFrame, method == "GET", navigationAction.navigationType != .backForward,
                       let privacyHeaderRequest = privacyHeaderRequestIfNeeded(for: navigationAction.request) {
                        privacyHeaderBypassURLs.insert(privacyHeaderRequest.url?.absoluteString ?? url.absoluteString)
                        #if compiler(>=6.4)
                        if #available(iOS 27.0, *) {
                            preferences.alternateRequest = privacyHeaderRequest
                            privacyHeaderBypassURLs.remove(privacyHeaderRequest.url?.absoluteString ?? url.absoluteString)
                            viewModel.recordNavigationRequest(url)
                            viewModel.mediaSession.beginNavigation(to: url, navigationType: navigationAction.navigationType)
                            decide(.allow)
                            return
                        }
                        #endif
                        decide(.cancel)
                        webView.load(privacyHeaderRequest)
                        return
                    }

                    if isMainFrame {
                        if webView === viewModel.webView { viewModel.recordNavigationRequest(url) }
                        viewModel.mediaSession.beginNavigation(to: url, navigationType: navigationAction.navigationType)
                    }
                    decide(.allow)
                case .cancel:
                    if navigationAction.targetFrame?.isMainFrame == true { viewModel.mediaSession.finishNavigation() }
                    decide(.cancel)
                case .external(let externalURL):
                    if navigationAction.targetFrame?.isMainFrame == true { viewModel.mediaSession.finishNavigation() }
                    decide(.cancel)
                    routeExternalURL(externalURL, browserURL: WebNavigationPolicyService.shared.browserFallbackURL(for: url))
                }
            }
            if !userInitiatedNavigationChain, navigationAction.targetFrame?.isMainFrame == true,
               navigationAction.navigationType != .backForward, navigationAction.navigationType != .reload {
                let origin = admittedWindowRequest || provisionalNavigation != nil || webView.url?.host == nil
                    ? navigationOriginURL : webView.url
                let activation = navigationGesture?.activation == true && hasRecentInteraction(navigationAction, in: webView)
                    ? navigationGesture?.time : nil
                if requestDomainConfirmation(to: url, from: origin, in: webView,
                    request: navigationAction.request, activatedAt: activation, completion: { allowed in
                    if allowed {
                        self.userInitiatedNavigationChain = true
                        continueNavigation()
                    } else { decide(.cancel) }
                }) { return }
            }
            continueNavigation()
        }

        private func hasRecentInteraction(_ action: WKNavigationAction, in webView: WKWebView) -> Bool {
            navigationGesture.map {
                $0.webView == ObjectIdentifier(webView) && $0.frameURL == action.sourceFrame.requestURL
                    && ProcessInfo.processInfo.systemUptime - $0.time <= 3
            } ?? false
        }

        private func handlePeerDownloadNavigation(_ action: WKNavigationAction, in webView: WKWebView) -> Bool {
            guard let url = action.request.url,
                  ["magnet", "ed2k", "thunder"].contains(url.scheme?.lowercased() ?? "") else { return false }
            if action.navigationType == .linkActivated
                || (action.navigationType == .other && hasRecentInteraction(action, in: webView)) {
                navigationGesture = nil
                NotificationCenter.default.post(name: .createSouloDownload, object: url)
            }
            return true
        }

        private func rememberPendingHistory(in webView: WKWebView, from source: URL?, to url: URL) {
            if let pending = pendingHistoryNavigation, pending.expiry > .now,
               pending.source == source, pending.destination.url == url { return }
            pendingHistoryNavigation = nil
            guard let source, source != url, webView === viewModel.webView else { return }
            let list = webView.backForwardList
            let entries = list.backList + (list.currentItem.map { [$0] } ?? []) + list.forwardList
            let destinations = entries.filter { $0.url == url }
            guard destinations.count == 1, let destination = destinations.first else { return }
            pendingHistoryNavigation = PendingHistoryNavigation(source: source, destination: destination)
        }

        private func recoverPendingHistory(_ pending: PendingHistoryNavigation, in webView: WKWebView) {
            guard !pending.attemptedRecovery else { return }
            pending.attemptedRecovery = true
            // WebKit can abandon the first traversal as soon as the outgoing
            // document requests a competing load, even when we cancel it.
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView, self.viewModel.webView === webView,
                      self.pendingHistoryNavigation === pending, pending.expiry > .now else { return }
                webView.go(to: pending.destination)
            }
        }

        private func isExplicitNavigation(_ action: WKNavigationAction, in webView: WKWebView,
                                          nativeRequest: Bool = false) -> Bool {
            guard action.request.url != nil else { return false }
            if nativeRequest { return true }
            // Native form submission is declarative intent, even when WebKit
            // appends GET fields that were not present in the action URL.
            if [.formSubmitted, .formResubmitted].contains(action.navigationType),
               hasRecentInteraction(action, in: webView), navigationGesture?.isForm == true { return true }
            return isDeclaredNavigation(action, in: webView)
        }

        private func isDeclaredNavigation(_ action: WKNavigationAction, in webView: WKWebView) -> Bool {
            guard let destination = action.request.url, let gesture = navigationGesture,
                  gesture.webView == ObjectIdentifier(webView),
                  gesture.frameURL == action.sourceFrame.requestURL
                    || (gesture.mainFrame && action.sourceFrame.isMainFrame),
                  ProcessInfo.processInfo.systemUptime - gesture.time <= 10 else { return false }
            return gesture.destinations.contains {
                BrowserDomainNavigationPolicy.isExplicitNavigation(nativeRequest:false,
                    destination:destination,recentGestureDestination:$0)
            }
        }

        @discardableResult
        private func requestDomainConfirmation(to url: URL, from source: URL?, in webView: WKWebView,
                                               request: URLRequest? = nil,
                                               activatedAt: TimeInterval? = nil,
                                               windowOwner: Coordinator? = nil,
                                               completion: @escaping (Bool) -> Void) -> Bool {
            guard BrowserDomainNavigationPolicy.requiresConfirmation(from: source, to: url) else { return false }
            BrowserStartupTrace.mark("domain_confirmation_required", detail: "from=\(source?.host ?? "") to=\(url.host ?? "") window=\(viewModel.isScriptOpenedWindow)")
            let generation = navigationGeneration
            if let opener = pendingWindowOpener, let parentView = pendingWindowParentView {
                return opener.requestDomainConfirmation(to: url, from: source, in: parentView,
                    request: request, windowOwner: self) { [weak self, weak webView] allowed in
                    guard let self else { completion(false); return }
                    let valid = allowed && self.navigationGeneration == generation && self.viewModel.webView === webView
                    completion(valid)
                    if !valid { self.cancelPendingWindow() }
                }
            }
            let destinationHost = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if windowOwner == nil, let destinationHost, let declinedAt = declinedDomainDestinations[destinationHost],
               (activatedAt ?? 0) <= declinedAt {
                completion(false)
                return true
            }
            let decision: (Bool) -> Void = { [weak self, weak webView] allowed in
                completion(allowed && self?.navigationGeneration == generation && self?.viewModel.webView === webView)
            }
            if viewModel.mediaSession.isActive, let id = domainConfirmationID,
               let pending = viewModel.domainNavigationConfirmation,
               pending.id == id, pending.sourceURL == source, pending.destinationURL == url,
               pending.originalRequest == request {
                // WebKit supersedes the original policy action when a script
                // repeats navigation. Keep one prompt for the newest identical
                // request; different destinations and request bodies stay denied.
                let previous = domainConfirmationDecision
                domainConfirmationWindowOwner = windowOwner
                domainConfirmationDecision = decision
                previous?(false)
                return true
            }
            guard let source, viewModel.mediaSession.isActive,
                  domainConfirmationID == nil, viewModel.domainNavigationConfirmation == nil,
                  let host = topViewController(for: webView), host.presentedViewController == nil else {
                completion(false)
                return true
            }
            domainConfirmationWindowOwner = windowOwner
            domainConfirmationDecision = decision
            domainConfirmationID = viewModel.requestDomainNavigationConfirmation(from: source, to: url, originalRequest: request) { [weak self] allowed in
                guard let self else { decision(false); return }
                // A new gesture can prompt again. Delayed script retries remain rejected on this document.
                if !allowed, self.domainConfirmationID != nil, self.domainConfirmationWindowOwner == nil, let destinationHost {
                    self.declinedDomainDestinations[destinationHost] = ProcessInfo.processInfo.systemUptime
                }
                let pending = self.domainConfirmationDecision
                self.domainConfirmationDecision = nil
                self.domainConfirmationID = nil
                self.domainConfirmationWindowOwner = nil
                pending?(allowed)
            }
            return true
        }

        func cancelDomainConfirmation() {
            guard let id = domainConfirmationID else { return }
            domainConfirmationID = nil
            viewModel.resolveDomainNavigationConfirmation(id: id, allowed: false)
        }

        private func privacyHeaderRequestIfNeeded(for request: URLRequest) -> URLRequest? {
            guard let url = request.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  !WebCompatibilityService.shouldBypassWebProtection(for: url, fallbackHost: url.host),
                  !PrivacyProtectionService.isProtectionDisabled(url.host) else {
                return nil
            }

            if privacyHeaderBypassURLs.remove(url.absoluteString) != nil {
                return nil
            }

            let defaults = UserDefaults.standard
            let gpcEnabled = defaults.object(forKey: "privacy_gpc_enabled") as? Bool
                ?? PrivacyFeatureDefaults.gpcEnabled
            return GPCRequestFactory(userDefaults: defaults).requestForGPC(basedOn: request, gpcEnabled: gpcEnabled)
        }

        private func isHTTPSUpgrade(from originalURL: URL, to transformedURL: URL) -> Bool {
            originalURL.scheme?.lowercased() == "http"
                && transformedURL.scheme?.lowercased() == "https"
                && originalURL.host?.lowercased() == transformedURL.host?.lowercased()
        }

        private func retryHTTPFallbackIfNeeded(on webView: WKWebView, error: Error) -> Bool {
            let nsError = error as NSError
            let retriableCodes: Set<Int> = [
                NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost,
                NSURLErrorNetworkConnectionLost,
                NSURLErrorTimedOut,
                NSURLErrorSecureConnectionFailed,
                NSURLErrorServerCertificateHasBadDate,
                NSURLErrorServerCertificateUntrusted
            ]
            guard retriableCodes.contains(nsError.code),
                  let failedURL = failingURL(from: nsError),
                  let originalHTTPURL = httpsUpgradeFallbacks.removeValue(forKey: failedURL.absoluteString) else {
                return false
            }

            oneShotHTTPFallbacks.insert(originalHTTPURL.absoluteString)
            PrivacyNavigationService.shared.recordHTTPSUpgradeFailure(for: originalHTTPURL.host)
            webView.load(URLRequest(url: originalHTTPURL))
            return true
        }

        private func failingURL(from error: NSError) -> URL? {
            if let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL {
                return url
            }
            if let urlString = error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String {
                return URL(string: urlString)
            }
            return nil
        }

        private func routeExternalURL(_ url: URL, browserURL: URL? = nil) {
            guard viewModel.mediaSession.isActive else { return }
            NotificationCenter.default.post(
                name: .webViewExternalURLRequest,
                object: viewModel,
                userInfo: ["url": url, "browserURL": browserURL as Any]
            )
        }

        private func handleBilibiliWebNavigation(_ action: WKNavigationAction, in webView: WKWebView,
                                                 nativeRequest: Bool, cancel: () -> Void) -> Bool {
            let isMainFrame = action.targetFrame?.isMainFrame == true
            guard !nativeRequest, isMainFrame || action.targetFrame == nil,
                  action.navigationType != .reload, action.navigationType != .backForward,
                  (action.request.httpMethod ?? "GET").uppercased() == "GET",
                  !action.shouldPerformDownload, let url = action.request.url else { return false }

            let policy = WebNavigationPolicyService.shared
            let source = (provisionalNavigation == nil ? nil : navigationOriginURL)
                ?? action.sourceFrame.requestURL ?? webView.url
            let prefersBrowser = policy.prefersBrowserForBilibiliHomepage(url, from: source)
            let installedApp = policy.universalAppScheme(for: url)
                .flatMap { URL(string: $0 + "://") }.map { UIApplication.shared.canOpenURL($0) } == true
            guard prefersBrowser || installedApp else { return false }

            cancel()
            if installedApp, !prefersBrowser,
               action.navigationType == .linkActivated || userInitiatedNavigationChain || hasRecentInteraction(action, in: webView) {
                if isMainFrame { viewModel.mediaSession.finishNavigation() }
                routeExternalURL(url, browserURL: url)
            } else if isMainFrame {
                // Programmatic loads stay in WebKit without inheriting the
                // original result click's Universal Link handoff.
                webView.load(action.request)
            } else if !routeLinkToTab(action, in: webView) {
                NotificationCenter.default.post(name: .openInNewTab, object: viewModel,
                    userInfo: ["url": url, "request": action.request, "mainFrameNavigation": action.sourceFrame.isMainFrame])
            }
            return true
        }

        fileprivate func nativeCosmeticRulesChanged(on webView: WKWebView) {
            viewModel.nativeCosmeticDocumentReady = false
            if webView.url != nil { viewModel.adHidingNeedsBootstrap = true }
        }

        fileprivate func applyCurrentAdHidingIfNeeded(on webView: WKWebView) {
            let defaults = UserDefaults.standard
            applyAdHidingIfNeeded(
                on: webView,
                enabled: AdBlockSettingsService.filteringEnabled(in: defaults),
                cosmetic: true,
                allowlistedHosts: AdBlockSettingsService.shared.allowlistedHosts,
                host: webView.url?.host
            )
        }

        // MARK: Link destinations

        private func routeLinkToTab(_ action: WKNavigationAction, in webView: WKWebView) -> Bool {
            let request = action.request
            guard action.navigationType == .linkActivated, let url = request.url,
                  (request.httpMethod ?? "GET").uppercased() == "GET",
                  request.httpBody == nil, request.httpBodyStream == nil else { return false }
            let opensWindow = action.targetFrame == nil
            let userScript = action.sourceFrame.isMainFrame && BrowserExtensionInstallCandidate.isUserScriptURL(url)
            if userScript && !opensWindow { return false }
            let mode = viewModel.isBrowserTab ? BrowserLinkOpeningMode.selected() : .website
            let tappedWebLink = mode != .website && action.sourceFrame.isMainFrame && !action.shouldPerformDownload
                && ["http", "https"].contains(webView.url?.scheme?.lowercased() ?? "")
                && navigationGesture?.linkURL == url && hasRecentInteraction(action, in: webView)
            let appHandlesLink = tappedWebLink && WebNavigationPolicyService.shared.universalAppScheme(for: url)
                .flatMap { URL(string: $0 + "://") }.map { UIApplication.shared.canOpenURL($0) } == true
            let useCurrentTab = opensWindow && action.sourceFrame.isMainFrame && (userScript || viewModel.opensTargetedLinksInCurrentPage
                || (tappedWebLink && !appHandlesLink && mode == .currentTab))
            if useCurrentTab {
                newTabGesture = nil
                let sourceURL = webView.url
                Task { @MainActor [weak self, weak webView] in
                    guard let self, let webView, self.viewModel.webView === webView,
                          webView.url == sourceURL else { return }
                    self.viewModel.loadRequest(request)
                }
                return true
            }
            if tappedWebLink, !appHandlesLink, mode == .newTab, action.targetFrame?.isMainFrame == true,
               !BrowserDomainNavigationPolicy.isExplicitNavigation(nativeRequest: false, destination: url,
                                                                   recentGestureDestination: webView.url) {
                let sourceURL = webView.url
                Task { @MainActor [weak self, weak webView] in
                    guard let self, let webView, self.viewModel.webView === webView,
                          webView.url == sourceURL else { return }
                    NotificationCenter.default.post(name: .openInNewTab, object: self.viewModel,
                        userInfo: ["url": url, "request": request, "mainFrameNavigation": true])
                }
                return true
            }
            guard opensWindow, let gesture = newTabGesture,
                  gesture.webView == ObjectIdentifier(webView), gesture.frameURL == action.sourceFrame.requestURL,
                  ProcessInfo.processInfo.systemUptime - gesture.time <= 3,
                  url == gesture.target else { return false }
            newTabGesture = nil
            NotificationCenter.default.post(name: .openInNewTab, object: viewModel,
                userInfo: ["url": url, "request": request,
                           "mainFrameNavigation": action.sourceFrame.isMainFrame])
            return true
        }

        // MARK: Download detection — handle non-displayable responses

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            let response = navigationResponse.response
            if webView === viewModel.webView, navigationResponse.isForMainFrame {
                BrowserStartupTrace.mark("navigation_response")
                // A fresh main-frame response means this traversal needed a load.
                viewModel.finishHistoryRestoration()
                cloudflareChallengeResponse = WebCompatibilityService.isCloudflareChallengeResponse(response)
                viewModel.tabPage.received(response, isGET: cacheableMainRequest && !cloudflareChallengeResponse)
                directVideoDocumentURL = BrowserDirectMediaPolicy.isVideoDocument(response) ? response.url : nil
            }
            let contentDisposition = (response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Disposition")
            if (response.mimeType == "text/plain" && TorrentMetadataFetcher.recognizesTorrentResponse(response))
                || BrowserDownloadPolicy.shouldDownload(
                canShowMIMEType: navigationResponse.canShowMIMEType,
                mimeType: response.mimeType,
                contentDisposition: contentDisposition,
                responseURL: response.url
            ) {
                decisionHandler(.download)
            } else if webView === viewModel.webView, navigationResponse.isForMainFrame,
                      let audio = BrowserDirectMediaPolicy.audioResource(for: response) {
                // A standalone audio document has no page video toolbar. Use
                // the shared player to keep the download action available.
                decisionHandler(.cancel)
                viewModel.mediaSession.finishNavigation()
                viewModel.updateLoading(false)
                viewModel.markDocumentCommitted()
                if let previous = webView.url { viewModel.updateCurrentURL(previous) }
                DispatchQueue.main.async { [weak self] in
                    self?.viewModel.webVideoPlayback = WebVideoPlaybackRequest(resource: audio, time: 0,
                        fullscreen: false)
                }
            } else if webView === viewModel.webView, navigationResponse.isForMainFrame, userInitiatedNavigationChain,
                      viewModel.mediaSession.isActive, VideoPlaybackPreferences.skipsHLSAds(),
                      let resource = BrowserDirectMediaPolicy.hlsAdResource(for: response) {
                decideDirectHLSAdPlayback(resource, on: webView, decisionHandler: decisionHandler)
            } else {
                decisionHandler(.allow)
            }
        }

        private func decideDirectHLSAdPlayback(_ resource: WebMediaResource, on webView: WKWebView,
                                               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let generation = navigationGeneration
            var decided = false
            let prepare = Task { @MainActor [weak self, weak webView] in
                let asset = await HLSPlaybackBridge.directAssetWithAdRanges(for: resource, webView: webView)
                guard !decided else { return }
                decided = true
                guard let self, let webView, let asset, self.viewModel.webView === webView,
                      self.navigationGeneration == generation, self.viewModel.mediaSession.isActive,
                      VideoPlaybackPreferences.skipsHLSAds(), self.viewModel.webVideoPlayback == nil else {
                    decisionHandler(.allow)
                    return
                }
                decisionHandler(.cancel)
                self.viewModel.mediaSession.finishNavigation()
                self.viewModel.updateLoading(false)
                self.viewModel.markDocumentCommitted()
                if let previous = webView.url { self.viewModel.updateCurrentURL(previous) }
                BrowserStartupTrace.mark("hls_ad_direct_player")
                self.viewModel.presentWebVideo(WebVideoPlaybackRequest(resource: resource, time: 0, preparedAsset: asset))
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                guard !decided else { return }
                decided = true
                prepare.cancel()
                decisionHandler(.allow)
            }
        }

        // MARK: Navigation becomes download

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            captureDownloadSource(download, in: webView, sourceFrame: navigationAction.sourceFrame,
                                  destination: navigationAction.request.url)
            if webView === viewModel.webView, navigationAction.targetFrame?.isMainFrame == true {
                viewModel.finishHistoryPreview()
                viewModel.mediaSession.finishNavigation(restoreInterruptedMedia: true)
                viewModel.finishMainFrameDownload(responseURL: navigationAction.request.url,
                                                  originalURL: download.originalRequest?.url,
                                                  previousPageURL: webView.backForwardList.currentItem?.url)
            }
            webView.scrollView.refreshControl?.endRefreshing()
            download.delegate = self
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            let sourceFrame: WKFrameInfo?
            if #available(iOS 18.2, *) { sourceFrame = download.originatingFrame }
            else { sourceFrame = nil }
            captureDownloadSource(download, in: webView, sourceFrame: sourceFrame, destination: navigationResponse.response.url)
            if webView === viewModel.webView, navigationResponse.isForMainFrame {
                viewModel.finishHistoryPreview()
                viewModel.mediaSession.finishNavigation(restoreInterruptedMedia: true)
                viewModel.finishMainFrameDownload(responseURL: navigationResponse.response.url,
                                                  originalURL: download.originalRequest?.url,
                                                  previousPageURL: webView.backForwardList.currentItem?.url)
            }
            webView.scrollView.refreshControl?.endRefreshing()
            download.delegate = self
        }

        private func downloadSourcePage(in webView: WKWebView) -> URL? {
            let committed = webView === viewModel.webView ? viewModel.committedPageURL : nil
            return WebVideoHistoryEntry.webURL(committed)
                ?? WebVideoHistoryEntry.webURL(webView.backForwardList.currentItem?.url)
        }

        private func captureDownloadSource(_ download: WKDownload, in webView: WKWebView,
                                           sourceFrame: WKFrameInfo?, destination: URL?) {
            let framePage = sourceFrame?.isMainFrame == true ? WebVideoHistoryEntry.webURL(sourceFrame?.requestURL) : nil
            guard let page = framePage ?? downloadSourcePage(in: webView),
                  page != destination, page != download.originalRequest?.url else { return }
            downloadSourcePages[ObjectIdentifier(download)] = page
        }

        // MARK: WKUIDelegate — route target="_blank" links

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            let nativeRequest = navigationAction.request.url.flatMap {
                (webView as? AccessibleWebView)?.consumeNativeNavigation(to: $0)
            } == true
            guard nativeRequest || viewModel.manualAdSelection == nil else { return nil }
            if handlePeerDownloadNavigation(navigationAction, in: webView) { return nil }
            let explicit = isExplicitNavigation(navigationAction, in: webView, nativeRequest: nativeRequest)
            // Leave ad filtering to matching rules. Script-opened windows use
            // the normal navigation policies, including cross-domain confirmation.
            if navigationAction.targetFrame == nil || !(navigationAction.targetFrame?.isMainFrame ?? false) {
                if let url = navigationAction.request.url {
                    switch WebNavigationPolicyService.shared.decision(for: url) {
                    case .allow:
                        if handleBilibiliWebNavigation(navigationAction, in: webView, nativeRequest: nativeRequest,
                                                       cancel: {}) { return nil }
                        if routeLinkToTab(navigationAction, in: webView) { return nil }
                        // Keep WebKit's original window, opener and request body,
                        // but present it as a complete browser tab.
                        return makeBrowserWindow(
                            in: webView, configuration: configuration,
                            request: navigationAction.request, userInitiated: explicit,
                            sourceIsMainFrame: navigationAction.sourceFrame.isMainFrame
                        )
                    case .cancel:
                        break
                    case .external(let externalURL):
                        // Keep this fallback on the same confirmation route as
                        // requests intercepted by the navigation delegate.
                        routeExternalURL(externalURL, browserURL: WebNavigationPolicyService.shared.browserFallbackURL(for: url))
                    }
                }
            }
            return nil
        }

        private func makeBrowserWindow(
            in parentWebView: WKWebView,
            configuration: WKWebViewConfiguration,
            request: URLRequest,
            userInitiated: Bool,
            sourceIsMainFrame: Bool
        ) -> WKWebView {
            let model = WebViewModel()
            model.setDesktopModeEnabled(viewModel.defaultDesktopMode, expandsViewport: viewModel.defaultDesktopViewport)
            model.isScriptOpenedWindow = true
            // The WebKit-supplied configuration retains the opener/process/data
            // store. Give each tab its own bridges; sharing the parent's content
            // controller would detach its handlers when either tab remounts.
            configuration.userContentController = WKUserContentController()
            let window = AccessibleWebView(frame: parentWebView.bounds, configuration: configuration)
            // Attach before publishing the URL so this does not replay the
            // original navigation as a GET or lose a POST/streamed request body.
            model.webView = window
            model.currentURL = request.url
            let representation = WebViewRepresentable(viewModel: model)
            let coordinator = representation.makeCoordinator()
            coordinator.navigationOriginURL = parentWebView.url
            coordinator.userInitiatedNavigationChain = userInitiated
            coordinator.admittedWindowNavigationURL = request.url
            representation.installRuntimeIfNeeded(on: window, coordinator: coordinator)
            representation.configureWebView(window, coordinator: coordinator)
            model.pendingScriptWindowCoordinator = coordinator
            let publish = { [weak self, weak model] in
                guard let self, let model else { return }
                NotificationCenter.default.post(name: .openInNewTab, object: self.viewModel,
                    userInfo: ["url": request.url ?? URL(string: "about:blank")!, "windowModel": model,
                               "mainFrameNavigation": sourceIsMainFrame])
            }
            if !userInitiated, let destination = request.url,
               BrowserDomainNavigationPolicy.requiresConfirmation(from: parentWebView.url, to: destination) {
                pendingChildWindows[ObjectIdentifier(window)] = model
                coordinator.pendingWindowOpener = self
                coordinator.pendingWindowParentView = parentWebView
                coordinator.pendingWindowPublication = publish
            } else { publish() }
            return window
        }

        private func publishPendingWindowIfNeeded() -> Bool {
            guard let publication = pendingWindowPublication else { return true }
            guard let opener = pendingWindowOpener, let parent = pendingWindowParentView,
                  opener.viewModel.webView === parent else { cancelPendingWindow(); return false }
            pendingWindowPublication = nil
            if let web = viewModel.webView { opener.pendingChildWindows.removeValue(forKey: ObjectIdentifier(web)) }
            pendingWindowOpener = nil; pendingWindowParentView = nil
            publication()
            return true
        }

        private func cancelPendingWindow() {
            let opener = pendingWindowOpener
            pendingWindowPublication = nil
            pendingWindowOpener = nil; pendingWindowParentView = nil
            if let web = viewModel.webView { opener?.pendingChildWindows.removeValue(forKey: ObjectIdentifier(web)) }
            viewModel.pendingScriptWindowCoordinator = nil
            viewModel.webView?.stopLoading()
        }

        private func cancelPendingChildWindows() {
            let models = Array(pendingChildWindows.values)
            pendingChildWindows.removeAll()
            for model in models {
                (model.pendingScriptWindowCoordinator as? Coordinator)?.cancelPendingWindow()
                model.pendingScriptWindowCoordinator = nil
            }
        }

        func webViewDidClose(_ webView: WKWebView) {
            if pendingWindowPublication != nil {
                if pendingWindowOpener?.domainConfirmationWindowOwner === self { pendingWindowOpener?.cancelDomainConfirmation() }
                cancelPendingWindow()
                return
            }
            guard webView === viewModel.webView, viewModel.isScriptOpenedWindow else { return }
            NotificationCenter.default.post(name: .closeScriptOpenedTab, object: viewModel)
        }

        // MARK: WKUIDelegate — device permissions

        func webView(
            _ webView: WKWebView,
            requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            // WebKit presents the requesting site's permission dialog. Never
            // grant sensors implicitly, including requests from embedded frames.
            decisionHandler(WebMotionPermissionPolicy.decision(forScheme: origin.protocol))
        }

        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            decisionHandler(
                WebMediaCapturePermissionPolicy.decision(forScheme: origin.protocol)
            )
        }

        // MARK: WKUIDelegate — JS alert / confirm / prompt

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            presentJavaScriptDialog(alert, from: webView, cancelValue: (), reply: { _ in completionHandler() }) { resolve in
                alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in resolve(()) })
            }
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            presentJavaScriptDialog(alert, from: webView, cancelValue: false, reply: completionHandler) { resolve in
                alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in resolve(true) })
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in resolve(false) })
            }
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            presentJavaScriptDialog(alert, from: webView, cancelValue: nil, reply: completionHandler) { resolve in
                alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in resolve(alert?.textFields?.first?.text) })
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in resolve(nil) })
            }
        }

        func cancelJavaScriptDialog() {
            dismissJavaScriptDialog?()
        }

        private func presentJavaScriptDialog<Value>(_ alert: UIAlertController, from webView: WKWebView,
                                                    cancelValue: Value, reply: @escaping (Value) -> Void,
                                                    configure: (_ resolve: @escaping (Value) -> Void) -> Void) {
            guard !viewModel.isPresentingJavaScriptDialog, let window = webView.window, !window.isHidden,
                  let presenter = topViewController(for: webView), presenter.viewIfLoaded?.window === window,
                  !presenter.isBeingDismissed, !presenter.isBeingPresented, !(presenter is UIAlertController) else {
                reply(cancelValue)
                return
            }
            var pending: ((Value) -> Void)? = reply
            let resolve: (Value) -> Void = { [weak self, weak viewModel] value in
                guard let reply = pending else { return }
                pending = nil
                self?.dismissJavaScriptDialog = nil
                viewModel?.isPresentingJavaScriptDialog = false
                reply(value)
            }
            dismissJavaScriptDialog = { [weak alert] in
                alert?.dismiss(animated: false)
                resolve(cancelValue)
            }
            configure(resolve)
            viewModel.isPresentingJavaScriptDialog = true
            presenter.present(alert, animated: true)
            if alert.presentingViewController == nil { cancelJavaScriptDialog() }
        }

        private func topViewController(for sourceView: UIView? = nil) -> UIViewController? {
            let sourceScene = sourceView?.window?.windowScene
            let activeScene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
            guard let scene = sourceScene ?? activeScene,
                  let root = scene.keyWindow?.rootViewController else { return nil }
            return visibleViewController(from: root)
        }

        private func visibleViewController(from root: UIViewController) -> UIViewController {
            if let presented = root.presentedViewController {
                return visibleViewController(from: presented)
            }
            if let navigation = root as? UINavigationController,
               let visible = navigation.visibleViewController {
                return visibleViewController(from: visible)
            }
            if let tabs = root as? UITabBarController,
               let selected = tabs.selectedViewController {
                return visibleViewController(from: selected)
            }
            return root
        }

        // MARK: Pull-to-Refresh

        @objc func handleRefresh(_ control: BrowserRefreshControl) {
            guard control.isRefreshing, let webView = viewModel.webView,
                  webView.navigationDelegate === self, webView.scrollView.refreshControl === control else { return }
            guard let action = control.takeAction() else { return }
            guard webView.url != nil || viewModel.currentURL != nil else {
                control.endRefreshing()
                return
            }
            if !action.isRefresh {
                control.endRefreshing()
                onPullAction?(action)
                return
            }
            guard viewModel.reloadPage(fromOrigin: action == .forceReload) else {
                control.endRefreshing()
                return
            }

            // Completion normally ends the control in didFinish/didFail. Keep a
            // defensive timeout so a stalled WebKit process never leaves it spinning.
            control.scheduleTimeout { [weak self, weak webView] control in
                guard let self, let webView else { return false }
                return self.viewModel.webView === webView && webView.navigationDelegate === self
                    && webView.scrollView.refreshControl === control
            }
        }

        // MARK: UIScrollViewDelegate

        func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
            guard !isUpdatingTopViewport else { return }
            synchronizePageEndInset(on: scrollView)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            viewModel.finishTabSwitch()
            viewModel.cancelHistoryPositionRestore()
            (scrollView.refreshControl as? BrowserRefreshControl)?.beginPull(in: scrollView)
            if pageStartSpacing > 0, viewModel.pageStartColor == nil, viewModel.hasPresentedContent,
               let web = viewModel.webView {
                var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
                if pageStartFallback(in: web).getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
                    viewModel.setPageStartColor(WebPageEdgeColor(red: red, green: green, blue: blue))
                }
            }
            accumulatedScrollDelta = 0
            lastDragY = scrollView.panGestureRecognizer.location(in: scrollView.window).y
            topBarsScrollDelta = 0
            lastContentOffset = scrollView.contentOffset.y
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            lastDragY = nil
            (scrollView.refreshControl as? BrowserRefreshControl)?.endPull(
                in: scrollView, translation: scrollView.panGestureRecognizer.translation(in: scrollView)
            )
            if !decelerate {
                updatePageEndBackdrop(on: scrollView)
                viewModel.scheduleSnapshotCapture()
                if let web = viewModel.webView { pageEdgeSampler.schedule(on: web, model: viewModel) }
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            updatePageEndBackdrop(on: scrollView)
            viewModel.scheduleSnapshotCapture()
            if let web = viewModel.webView { pageEdgeSampler.schedule(on: web, model: viewModel) }
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            updatePageEndBackdrop(on: scrollView)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isUpdatingTopViewport else { return }
            updatePageEndBackdrop(on: scrollView)
            let currentOffset = scrollView.contentOffset.y
            let minOffset = -scrollView.adjustedContentInset.top
            let maxOffset = max(
                minOffset,
                scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
            )
            let currentPageOffset = min(max(currentOffset, minOffset), maxOffset)
            // WebKit can temporarily report zero offset while applying the
            // initial safe area. Ignore that movement and single-page bounce.
            let interacting = scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
            let tracksScroll = !viewModel.isLoading || interacting || viewModel.pageEdgesHaveScrolled
            // While a fitted player is resizing, WebKit may still report the
            // previous document height. Only real gestures can scroll it.
            let scrollsUnderTop = viewModel.pageFitsViewport
                ? viewportPadding != nil && interacting && maxOffset > minOffset + 1
                : pageStartSpacing > 0
            if tracksScroll, viewModel.hasVisibleContent, scrollsUnderTop {
                viewModel.topGlass.update(distance: currentPageOffset - minOffset, afterLayout: !interacting)
            }
            let previousOffset = lastContentOffset
            lastContentOffset = currentOffset
            if topControlClearance > 0 || (fixedControlBottomInset > 0 && pageStartSpacing > 0),
               currentOffset < 0 || previousOffset < 0,
               let web = viewModel.webView, web.scrollView === scrollView {
                positionPageTopControls(on: web)
            }
            if tracksScroll, !viewModel.pageEdgesHaveScrolled, currentPageOffset - minOffset > 2 {
                viewModel.pageEdgesHaveScrolled = true
                if let web = viewModel.webView { synchronizePageEdges(on: web) }
            }
            (scrollView.refreshControl as? BrowserRefreshControl)?.updatePull(distance: minOffset - currentOffset)

            guard !UIAccessibility.isVoiceOverRunning else {
                setScrollingUpIfNeeded(false)
                setTopBarsCollapsedIfNeeded(false)
                accumulatedScrollDelta = 0
                topBarsScrollDelta = 0
                return
            }

            guard !isUserZooming,
                  !scrollView.isZooming,
                  !scrollView.isZoomBouncing else { return }

            guard interacting else { return }

            let scrollableRange = maxOffset - minOffset
            let previousPageOffset = min(max(previousOffset, minOffset), maxOffset)
            var delta = currentPageOffset - previousPageOffset
            // WebKit can move the document when the top inset changes. While
            // dragging, count only motion shared by the finger and the page.
            // Deceleration still follows the page, excluding rubber-band travel.
            let pan = scrollView.panGestureRecognizer
            if let previousY = lastDragY, pan.numberOfTouches == 1 {
                let y = pan.location(in: scrollView.window).y
                lastDragY = y
                let travel = previousY - y
                delta = travel > 0 ? min(travel, max(0, delta)) : max(travel, min(0, delta))
            }
            updateTopBarsScroll(by: delta, atPageTop: currentPageOffset <= minOffset + 1)

            guard scrollableRange > max(180, scrollView.bounds.height * 0.35) else {
                setScrollingUpIfNeeded(false)
                accumulatedScrollDelta = 0
                return
            }

            if currentOffset <= minOffset + 72 {
                setScrollingUpIfNeeded(false)
                accumulatedScrollDelta = 0
                return
            }

            guard abs(delta) >= 1 else { return }

            if (accumulatedScrollDelta > 0 && delta < 0) || (accumulatedScrollDelta < 0 && delta > 0) {
                accumulatedScrollDelta = 0
            }
            accumulatedScrollDelta += delta

            if accumulatedScrollDelta >= 56, currentOffset > minOffset + 120 {
                setScrollingUpIfNeeded(true)
                accumulatedScrollDelta = 0
            } else if accumulatedScrollDelta <= -40 {
                setScrollingUpIfNeeded(false)
                accumulatedScrollDelta = 0
            }
        }

        private func updateTopBarsScroll(by delta: CGFloat, atPageTop: Bool) {
            guard delta != 0 else { return }
            let collapsed = delta > 0
            guard collapsed != lastReportedTopBarsCollapsed else {
                topBarsScrollDelta = 0
                return
            }
            topBarsScrollDelta += abs(delta)
            if topBarsScrollDelta >= WebViewScripts.topBarsScrollThreshold || (!collapsed && atPageTop) {
                setTopBarsCollapsedIfNeeded(collapsed)
            }
        }

        fileprivate func finishUpdatingTopViewport(on scrollView: UIScrollView) {
            lastContentOffset = scrollView.contentOffset.y
            isUpdatingTopViewport = false
        }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            (scrollView.refreshControl as? BrowserRefreshControl)?.cancelPull()
            isUserZooming = true
            lastContentOffset = scrollView.contentOffset.y
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            lastContentOffset = scrollView.contentOffset.y
            if let webView = viewModel.webView, webView.scrollView === scrollView {
                synchronizeVideoControlScale(on: webView)
            }
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            isUserZooming = false
            lastContentOffset = scrollView.contentOffset.y
            accumulatedScrollDelta = 0
            topBarsScrollDelta = 0
            updatePageEndBackdrop(on: scrollView)
        }

        private func setTopBarsCollapsedIfNeeded(_ collapsed: Bool) {
            guard lastReportedTopBarsCollapsed != collapsed else { return }
            lastReportedTopBarsCollapsed = collapsed
            topBarsScrollDelta = 0
            Task { @MainActor [weak self] in
                guard let self, self.lastReportedTopBarsCollapsed == collapsed,
                      self.viewModel.topBarsCollapsed != collapsed else { return }
                self.viewModel.topBarsCollapsed = collapsed
            }
        }

        private func setScrollingUpIfNeeded(_ scrollingUp: Bool) {
            guard lastReportedScrollingUp != scrollingUp else { return }
            lastReportedScrollingUp = scrollingUp
            Task { @MainActor [weak self] in
                guard let self, self.lastReportedScrollingUp == scrollingUp,
                      self.viewModel.isScrollingUp != scrollingUp else { return }
                self.viewModel.isScrollingUp = scrollingUp
            }
        }

        private func resetScrollChromeState() {
            lastContentOffset = 0
            lastDragY = nil
            accumulatedScrollDelta = 0
            topBarsScrollDelta = 0
            setTopBarsCollapsedIfNeeded(false)
            lastReportedScrollingUp = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.viewModel.isScrollingUp = false
            }
        }

        // MARK: Web Preview and Context Menu

        @available(iOS 16.4, *)
        func webView(_ webView: WKWebView, willPresentEditMenuWithAnimator animator: UIEditMenuInteractionAnimating) {
            guard viewModel.webView === webView else { return }
            nativeMenuActive = true
            // touchend may already have cleared the hit. Let the pending check
            // recover a lost text menu, but never open a blank panel afterwards.
            nativeMenuRevision &+= 1
            // UIKit replaces an existing edit menu itself. Calling dismissMenu
            // here can dismiss the incoming WebKit menu as well.
            guard let panel = pageContextPopover, !showingResourceMenu else { return }
            pageContextPopover = nil
            panel.dismiss(animated: false)
        }

        @available(iOS 16.4, *)
        func webView(_ webView: WKWebView, willDismissEditMenuWithAnimator animator: UIEditMenuInteractionAnimating) {
            nativeMenuActive = false
        }

        // Only show a standalone page panel once we know this is a blank-area
        // hold. A single check also covers WebKit leaving handles without a menu.
        private func checkSelectionMenu(in web: WKWebView, hit: PageContextHit?, point: CGPoint) {
            guard !nativeMenuActive else { return }
            let revision = nativeMenuRevision
            let frame = hit?.frame
            let generation = navigationGeneration
            let offset = web.scrollView.contentOffset
            selectionCheck?.cancel()
            selectionCheck = Task { @MainActor [weak self, weak web] in
                let wait = hit?.textHit == true || hit == nil ? 800 : 180
                do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
                guard let self, let web, web.window != nil, web.navigationDelegate === self,
                      !nativeMenuActive, pageContextPopover == nil, navigationGeneration == generation,
                      web.scrollView.contentOffset == offset, !web.scrollView.isDragging else { return }
                let selected = try? await web.evaluateCompatibleJavaScript(
                    "!!document.getSelection()?.rangeCount && !document.getSelection().isCollapsed",
                    in: frame, contentWorld: .defaultClient)
                guard !Task.isCancelled, !nativeMenuActive, web.window != nil,
                      web.scrollView.contentOffset == offset, !web.scrollView.isDragging,
                      web.navigationDelegate === self, navigationGeneration == generation, pageContextPopover == nil else { return }
                guard selected as? Bool == true else {
                    guard revision == nativeMenuRevision else { return }
                    presentPageContext(in: web, hit: hit, point: point)
                    return
                }
                guard #available(iOS 16.4, *) else { return }
                let interaction = selectionMenu ?? UIEditMenuInteraction(delegate: self)
                if interaction.view !== web { web.addInteraction(interaction) }
                selectionMenu = interaction
                selectionFrame = frame
                interaction.presentEditMenu(with: .init(identifier: nil, sourcePoint: point))
            }
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard interaction === selectionMenu, let web = interaction.view as? WKWebView,
                  web.navigationDelegate === self else { return nil }
            let frame = selectionFrame
            let generation = navigationGeneration
            func selectedText(_ action: @escaping (String) -> Void) {
                web.evaluateCompatibleJavaScript("document.getSelection()?.toString()", in: frame,
                    in: .defaultClient) { [weak self, weak web] result in
                    guard let self, let web, web.navigationDelegate === self, generation == self.navigationGeneration,
                          case .success(let value) = result, let text = value as? String, !text.isEmpty else { return }
                    action(text)
                }
            }
            let copy = UIAction(title: AppLocalization.string("copy_summary"), image: UIImage(systemName: "doc.on.doc")) { _ in
                selectedText { UIPasteboard.general.string = $0 }
            }
            let search = UIAction(title: ToolText.text("search_web"), image: UIImage(systemName: "magnifyingglass")) { _ in
                selectedText { SelectionWebSearch.open($0) }
            }
            let tools = AccessibleWebView.selectionTools(pageContextActions(webView: web))
            // The responder chain may have already supplied the merged menu.
            func contains(_ elements: [UIMenuElement], matching test: (UIMenuElement) -> Bool) -> Bool {
                elements.contains { element in
                    if test(element) { return true }
                    if let group = element as? UIMenu { return contains(group.children, matching: test) }
                    return false
                }
            }
            var items = suggestedActions
            if !contains(items, matching: { ($0 as? UIAction)?.identifier.rawValue.hasPrefix("soulo.pageSelection.") == true }) {
                items.insert(contentsOf: tools, at: 0)
            }
            if !contains(items, matching: { ($0 as? UICommand)?.action == #selector(UIResponderStandardEditActions.copy(_:)) }) {
                items.insert(copy, at: 0)
            }
            if !contains(items, matching: { $0.title == search.title }) { items.append(search) }
            return UIMenu(children: items)
        }

        @objc private func pageContextPressed(_ press: UILongPressGestureRecognizer) {
            guard press.state == .began, let webView = press.view as? WKWebView else { return }
            let hit = contextResource
            contextResource = nil
            presentPageContext(in: webView, hit: hit, point: press.location(in: webView))
        }

        private func presentPageContext(in webView: WKWebView, hit: PageContextHit?, point: CGPoint) {
            guard webView === viewModel.webView, let window = webView.window,
                  viewModel.manualAdSelection == nil, pageContextPopover == nil,
                  let presenter = topViewController(for: webView), presenter.viewIfLoaded?.window === window,
                  !presenter.isBeingDismissed, !presenter.isBeingPresented, !(presenter is UIAlertController)
            else { return }

            guard hit?.isEditable != true else { return }
            let generation = navigationGeneration
            let panel = WebContextMenuPanel(sections: contextMenuSections(hit: hit, webView: webView)) { [weak self, weak webView] action in
                guard let self, let popover = self.pageContextPopover, !popover.isBeingDismissed else { return }
                popover.dismiss(animated: true) { [weak self, weak webView] in
                    guard let self, let webView, self.viewModel.webView === webView,
                          self.navigationGeneration == generation else { return }
                    action.perform()
                }
            }
            let screenPoint = webView.convert(point, to: window)
            let popover: UIViewController
            if let preview = contextMenuPreview(hit: hit, webView: webView) {
                let overlay = WebContextMenuPreviewOverlay(panel: panel, preview: preview, anchor: screenPoint) { [weak self] in
                    self?.pageContextPopover?.dismiss(animated: true)
                }
                popover = UIHostingController(rootView: overlay)
                popover.view.accessibilityViewIsModal = true
                popover.modalPresentationStyle = .overFullScreen
                popover.modalTransitionStyle = .crossDissolve
            } else {
                let usableBounds = window.bounds.inset(by: window.safeAreaInsets)
                let room = max(screenPoint.y - usableBounds.minY, usableBounds.maxY - screenPoint.y)
                let menu = WebContextMenuPopover(rootView: panel)
                menu.modalPresentationStyle = .popover
                menu.preferredContentSize = CGSize(width: max(1, min(panel.preferredWidth, usableBounds.width - 24)),
                                                   height: min(panel.preferredHeight, max(160, room - 24)))
                guard let presentation = menu.popoverPresentationController else { return }
                presentation.delegate = menu
                presentation.sourceView = webView
                presentation.sourceRect = CGRect(x: point.x, y: point.y, width: 1, height: 1)
                presentation.permittedArrowDirections = []
                popover = menu
            }
            popover.view.backgroundColor = .clear
            pageContextPopover = popover
            showingResourceMenu = hit?.hasResource == true
            presenter.present(popover, animated: true)
            if showingResourceMenu {
                // Selection can start underneath a linked image while the preview mounts.
                webView.evaluateCompatibleJavaScript("document.getSelection()?.removeAllRanges()",
                    in: hit?.frame, in: .defaultClient, completionHandler: nil)
            }
        }

        private func contextMenuSections(hit: PageContextHit?, webView: WKWebView) -> [WebContextMenuSection] {
            let frame = hit?.frame
            var sections: [WebContextMenuSection] = []
            if let video = hit?.video {
                sections.append(.init(title: AppLocalization.string("resource_videos"), layout: .labeledIcons,
                                      actions: videoContextActions(video, webView: webView)))
            }
            if let image = hit?.image {
                sections.append(.init(title: AppLocalization.string("resource_images"), layout: .labeledIcons,
                                      actions: contextMenuActions(linkURL: nil, resource: image, webView: webView, frame: frame)))
            }
            if let linkURL = hit?.linkURL {
                sections.append(.init(title: AppLocalization.string("resource_links"),
                                      actions: contextMenuActions(linkURL: linkURL, resource: hit?.resource, webView: webView, frame: frame)))
            } else if let resource = hit?.resource {
                let actions = contextMenuActions(linkURL: nil, resource: resource, webView: webView, frame: frame)
                if !actions.isEmpty { sections.append(.init(title: ToolText.text("files"), actions: actions)) }
            }
            sections.append(.init(actions: pageContextActions(webView: webView)))
            return sections
        }

        private func contextMenuPreview(hit: PageContextHit?, webView: WKWebView) -> WebContextMenuPreview? {
            guard WebContextPreviewPreference.isEnabled, let hit else { return nil }
            if let image = hit.image {
                guard !BrowserImagePolicy.isEnabled else { return nil }
                let request = WebImagePreviewRequest(url: image.url, webView: webView, frame: hit.frame)
                return WebContextMenuPreview(
                    controller: WebContextImagePreview(request: request, aspectRatio: image.imageAspectRatio, source: webView),
                    allowsCardResize: true
                )
            }
            if let url = hit.linkURL, WebContextLinkPreview.supports(url), hit.resource?.kind != .file {
                return WebContextMenuPreview(controller: WebContextLinkPreview(url: url, source: webView))
            }
            return nil
        }

        private func videoContextActions(_ video: ContextVideo, webView: WKWebView) -> [WebContextMenuAction] {
            var actions: [WebContextMenuAction] = [
                .init(title: ToolText.text("play"), symbol: "play") { [weak self, weak webView] in
                    guard let self, let webView else { return }
                    self.presentUnifiedVideoPlayer(on: webView, frame: video.frame, token: video.token,
                                                   autoplay: true, fromContextMenu: true)
                },
                .init(title: ToolText.text("video_play_in_window"), symbol: VideoPlayerSymbols.mini,
                      caption: ToolText.text("video_mini_label"), identifier: "browser.context.video.mini") { [weak self, weak webView] in
                    guard let self, let webView else { return }
                    self.presentUnifiedVideoPlayer(on: webView, frame: video.frame, token: video.token,
                                                   autoplay: true, miniPlayer: true, fromContextMenu: true)
                },
                .init(title: ToolText.text("episodes"), symbol: "list.number") { [weak self, weak webView] in
                    if let webView { self?.presentEpisodePicker(on: webView) }
                }
            ]
            if WebContextResource.Kind.video.allowsDirectDownload {
                actions.append(.init(title: AppLocalization.string("download"), symbol: "arrow.down.circle",
                                     compactCaption: AppLocalization.string("save")) { [weak self, weak webView] in
                    if let webView { self?.downloadVideo(on: webView, frame: video.frame, token: video.token) }
                })
            }
            actions.append(contentsOf: [
                .init(title: ToolText.text("video_speed"), symbol: "speedometer") { [weak self, weak webView] in
                    guard let webView else { return }
                    self?.presentVideoRateMenu(for: video.token, frame: video.frame, currentRate: video.rate, on: webView)
                },
                .init(title: AppLocalization.string("settings"), symbol: "gearshape") { [weak self] in
                    self?.viewModel.showVideoSettings = true
                }
            ])
            return actions
        }

        private func pageContextActions(webView: WKWebView) -> [WebContextMenuAction] {
            var actions: [WebContextMenuAction] = []
            if viewModel.canMarkAdvertisement {
                actions.append(.init(title: ToolText.text("manual_ad_mark"), symbol: "viewfinder") { [weak self] in
                    self?.viewModel.beginMarkingAdvertisement()
                })
            }
            actions.append(.init(title: AppLocalization.string("find_in_page"), symbol: "doc.text.magnifyingglass") { [weak self] in
                guard let self else { return }
                NotificationCenter.default.post(name: .webContextFind, object: self.viewModel)
            })
            actions.append(.init(title: AppLocalization.string("context_screen_text"), symbol: "text.viewfinder") { [weak self, weak webView] in
                guard let self, let webView else { return }
                self.recognizeContextText(in: webView) {
                    let captured = try await WebPageCaptureService.capture(.viewport, from: webView)
                    return captured.image
                }
            })
            return actions
        }

        private func contextMenuActions(
            linkURL: URL?,
            resource: WebContextResource?,
            webView: WKWebView,
            frame: WKFrameInfo?
        ) -> [WebContextMenuAction] {
            var actions: [WebContextMenuAction] = []
            if let linkURL {
                actions.append(.init(title: LanguageManager.shared.localizedString("tab_open_new"), symbol: "plus.square.on.square") { [weak self] in
                    guard let self else { return }
                    NotificationCenter.default.post(name: .openInNewTab, object: self.viewModel, userInfo: ["url": linkURL])
                })
                if WebContextLinkPreview.supports(linkURL) {
                    actions.append(.init(title: AppLocalization.string("context_open_background"),
                                         symbol: "square.on.square") { [weak self, weak webView] in
                        guard let self, let webView, self.viewModel.webView === webView else { return }
                        NotificationCenter.default.post(name: .openInNewTab, object: self.viewModel,
                                                        userInfo: ["url": linkURL, "switchTo": false, "showBackgroundConfirmation": true])
                    })
                }
                actions.append(.init(title: LanguageManager.shared.localizedString("copy_link"), symbol: "doc.on.doc") {
                    UIPasteboard.general.url = linkURL
                    HapticsManager.success()
                    NotificationCenter.default.post(name: .linkCopied, object: nil)
                })
            }
            if let resource {
                let canDownload = ["http", "https"].contains(resource.url.scheme ?? "")
                if resource.kind == .image {
                    actions.append(.init(title: ToolText.text("image_view_full"), symbol: "arrow.up.left.and.arrow.down.right",
                                         caption: ToolText.text("image_view_full")) { [weak self, weak webView] in
                        guard let webView else { return }
                        self?.viewModel.imagePreview = WebImagePreviewRequest(url: resource.url, webView: webView, frame: frame)
                    })
                    actions.append(.init(title: AppLocalization.string("resource_inspector_title"), symbol: "photo.on.rectangle.angled",
                                         caption: AppLocalization.string("resource_images")) { [weak self] in
                        self?.viewModel.showContextImages = true
                    })
                }
                if canDownload && resource.kind.allowsDirectDownload {
                    actions.append(.init(title: LanguageManager.shared.localizedString("download"), symbol: "arrow.down.circle") { [weak self, weak webView] in
                        guard let webView, resource.kind.allowsDirectDownload else { return }
                        self?.downloadContextResource(resource.url, preferredFilename: resource.suggestedFilename,
                                                      webView: webView, pageURL: frame?.requestURL)
                    })
                }
                if resource.kind == .image {
                    actions.append(.init(title: AppLocalization.string("context_image_text"), symbol: "text.viewfinder") { [weak self, weak webView] in
                        guard let webView else { return }
                        self?.extractText(from: resource, webView: webView, frame: frame)
                    })
                    actions.append(.init(title: AppLocalization.string("save_to_photos"), symbol: "photo.badge.arrow.down",
                                         caption: AppLocalization.string("save")) { [weak self, weak webView] in
                        guard let webView else { return }
                        self?.saveContextImage(resource, webView: webView, frame: frame)
                    })
                }
                if resource.url != linkURL {
                    actions.append(.init(title: LanguageManager.shared.localizedString("resource_copy_url"), symbol: "doc.on.doc",
                                         caption: ToolText.text("copy")) {
                        UIPasteboard.general.url = resource.url
                        HapticsManager.success()
                        NotificationCenter.default.post(name: .linkCopied, object: nil)
                    })
                }
            }
            return actions
        }

        private func extractText(from resource: WebContextResource, webView: WKWebView, frame: WKFrameInfo? = nil) {
            recognizeContextText(in: webView, sourceURL: resource.url) {
                try await WebResourceDownloadService.shared.loadImage(
                    resource.url, pageURL: frame?.requestURL ?? webView.url, webView: webView, frame: frame
                )
            }
        }

        private func recognizeContextText(in webView: WKWebView, sourceURL: URL? = nil,
                                          image: @escaping @MainActor () async throws -> UIImage) {
            let isScreenCapture = sourceURL == nil
            guard webView === viewModel.webView, let sourceURL = sourceURL ?? webView.url else { return }
            let generation = navigationGeneration
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                do {
                    let result = try await ImageTextRecognitionService.recognize(
                        try await image(), sourceURL: sourceURL, isScreenCapture: isScreenCapture,
                        screenFrame: isScreenCapture ? webView.window.map { webView.convert(webView.bounds, to: $0) } : nil
                    )
                    guard self.navigationGeneration == generation, self.viewModel.webView === webView else { return }
                    NotificationCenter.default.post(name: .imageTextRecognitionCompleted,
                        object: self.viewModel, userInfo: ["result": result])
                } catch {
                    guard self.navigationGeneration == generation, self.viewModel.webView === webView else { return }
                    NotificationCenter.default.post(name: .imageTextRecognitionFailed,
                        object: self.viewModel, userInfo: ["error": error])
                }
            }
        }

        private func saveContextImage(_ resource: WebContextResource, webView: WKWebView, frame: WKFrameInfo?) {
            let pageURL = frame?.requestURL ?? downloadSourcePage(in: webView)
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                var message: [String: String] = [:]
                do {
                    let service = WebResourceDownloadService.shared
                    if ["http", "https"].contains(resource.url.scheme ?? "") {
                        try await service.saveImageToPhotos(resource.url, preferredFilename: resource.suggestedFilename,
                                                            pageURL: pageURL, webView: webView)
                    } else {
                        let image = try await service.loadImage(resource.url, pageURL: pageURL, webView: webView, frame: frame)
                        try await WebPageCaptureService.saveToPhotoLibrary(image)
                    }
                    HapticsManager.success()
                } catch is CancellationError {
                    return
                } catch {
                    message["error"] = error.localizedDescription
                    HapticsManager.error()
                }
                NotificationCenter.default.post(name: .webContextImageSaveCompleted, object: self.viewModel, userInfo: message)
            }
        }

        private func downloadContextResource(
            _ url: URL,
            preferredFilename: String? = nil,
            webView: WKWebView,
            pageURL: URL? = nil
        ) {
            let originatingPage = downloadSourcePage(in: webView)
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                do {
                    let fileURL = try await WebResourceDownloadService.shared.download(
                        url,
                        preferredFilename: preferredFilename,
                        pageURL: pageURL ?? originatingPage,
                        webView: webView,
                        originatingPageURL: originatingPage
                    )
                    self.presentDownloadedFile(fileURL, sourceURL: url)
                } catch {
                    NotificationCenter.default.post(
                        name: .browserDownloadFailed,
                        object: self.viewModel
                    )
                }
            }
        }

        // MARK: WKDownloadDelegate

        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String,
            completionHandler: @escaping (URL?) -> Void
        ) {
            let identifier = ObjectIdentifier(download)
            let originatingPage = downloadSourcePages.removeValue(forKey: identifier)
            let startedInPrivate = (download.webView ?? viewModel.webView).map { !$0.configuration.websiteDataStore.isPersistent }
            if let existingID = downloadIDs[identifier],
               let existing = DownloadManagerService.shared.downloads.first(where: { $0.id == existingID }) {
                activeDownloads[identifier] = download
                activeDownloadNames[identifier] = existing.fileName
                completionHandler(existing.localURL)
                return
            }
            // Small script and torrent downloads keep WebKit's existing response,
            // cookies and redirect context when a site uses a one-use link.
            let responseFilename = suggestedFilename.lowercased()
            if !TorrentMetadataFetcher.recognizesTorrentResponse(response),
               !BrowserExtensionInstallCandidate.isUserScriptURL(response.url),
               !BrowserExtensionInstallCandidate.isUserScriptURL(download.originalRequest?.url),
               !responseFilename.hasSuffix(".user.js"), !responseFilename.hasSuffix("-user.js"),
               WebResourceDownloadService.canDownloadInBackground(download.originalRequest),
               let originalRequest = download.originalRequest {
                let (item, _) = DownloadManagerService.shared.beginDownload(
                    suggestedFilename: WebDownloadFilename.native(
                        suggested: suggestedFilename,
                        pageTitle: viewModel.pageTitle,
                        response: response
                    ),
                    sourceURL: originalRequest.url,
                    transport: .background,
                    backgroundUsesPersistentCookies: viewModel.webView?.configuration.websiteDataStore.isPersistent,
                    originatingPageURL: originatingPage,
                    startedInPrivateBrowsing: startedInPrivate
                )
                // Declining WebKit's destination stops its transfer. The
                // independent session keeps running when this tab is closed.
                backgroundDownloadNames[item.id] = item.fileName
                completionHandler(nil)
                refreshDownloadPresentation(preferredFilename: item.fileName)
                let pageURL = originatingPage
                Task { @MainActor [weak self, weak webView = viewModel.webView] in
                    defer {
                        self?.backgroundDownloadNames.removeValue(forKey: item.id)
                        self?.refreshDownloadPresentation()
                    }
                    let request = await WebResourceDownloadService.shared.backgroundRequest(
                        from: originalRequest, pageURL: pageURL, webView: webView
                    )
                    await WebResourceDownloadService.shared.registerDirectVideoPlayback(
                        for: item, request: request, responseMIMEType: response.mimeType, pageURL: pageURL, webView: webView
                    )
                    guard DownloadManagerService.shared.downloads.first(where: { $0.id == item.id })?.status == .inProgress else {
                        return
                    }
                    do {
                        let fileURL = try await BackgroundDownloadService.shared.start(request: request, item: item)
                        self?.presentDownloadedFile(fileURL, sourceURL: response.url ?? originalRequest.url)
                    } catch {
                        // The service has already published the failed state.
                    }
                }
                return
            }
            let (item, fileURL) = DownloadManagerService.shared.beginDownload(
                suggestedFilename: WebDownloadFilename.native(
                    suggested: suggestedFilename,
                    pageTitle: viewModel.pageTitle,
                    response: response
                ),
                sourceURL: response.url ?? download.originalRequest?.url ?? viewModel.currentURL,
                originatingPageURL: originatingPage,
                startedInPrivateBrowsing: startedInPrivate,
                requiresOriginalRequest: !WebResourceDownloadService.canDownloadInBackground(download.originalRequest)
            )
            downloadIDs[identifier] = item.id
            activeDownloads[identifier] = download
            activeDownloadNames[identifier] = item.fileName
            downloadProgressObservations[identifier] = download.progress.observe(
                \.fractionCompleted,
                options: [.initial, .new]
            ) { progress, _ in
                Task { @MainActor in
                    DownloadManagerService.shared.updateProgress(
                        id: item.id,
                        completed: progress.completedUnitCount,
                        total: progress.totalUnitCount
                    )
                }
            }

            Task { @MainActor in
                refreshDownloadPresentation(preferredFilename: item.fileName)
            }

            completionHandler(fileURL)
        }

        func downloadDidFinish(_ download: WKDownload) {
            let identifier = ObjectIdentifier(download)
            activeDownloads.removeValue(forKey: identifier)
            downloadProgressObservations.removeValue(forKey: identifier)?.invalidate()
            activeDownloadNames.removeValue(forKey: identifier)
            let downloadID = downloadIDs.removeValue(forKey: identifier)
            let downloadedItem = downloadID.flatMap { id in
                DownloadManagerService.shared.downloads.first(where: { $0.id == id })
            }
            let fileURL = downloadedItem?.localURL
            let sourceURL = downloadedItem.flatMap { URL(string: $0.sourceURLString) }
            if let downloadID {
                DownloadManagerService.shared.markFinished(id: downloadID)
                BrowserDownloadResumeClaims.release(downloadID)
            }
            Task { @MainActor in
                refreshDownloadPresentation()
                guard let fileURL else { return }
                presentDownloadedFile(fileURL, sourceURL: sourceURL)
            }
        }

        private func presentDownloadedFile(_ fileURL: URL, sourceURL: URL? = nil) {
            Task { @MainActor [weak self] in
                let candidate = await Task.detached(priority: .utility) {
                    BrowserExtensionInstallCandidate.detect(fileURL: fileURL, sourceURL: sourceURL)
                }.value
                if let candidate, let self {
                    NotificationCenter.default.post(
                        name: .browserExtensionInstallCandidate,
                        object: self.viewModel,
                        userInfo: ["candidate": candidate]
                    )
                    return
                }
                guard self?.viewModel.webView?.window != nil, UIApplication.shared.applicationState == .active,
                      await TorrentMetadataFetcher.validTorrentData(at: fileURL) != nil,
                      self?.viewModel.webView?.window != nil,
                      UIApplication.shared.applicationState == .active else { return }
                NotificationCenter.default.post(name: .createSouloDownload, object: fileURL)
            }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            let identifier = ObjectIdentifier(download)
            downloadSourcePages.removeValue(forKey: identifier)
            activeDownloads.removeValue(forKey: identifier)
            downloadProgressObservations.removeValue(forKey: identifier)?.invalidate()
            activeDownloadNames.removeValue(forKey: identifier)
            let downloadID = downloadIDs.removeValue(forKey: identifier)
            Task { @MainActor in
                refreshDownloadPresentation()
                guard let downloadID else { return }
                if let resumeData, !resumeData.isEmpty {
                    DownloadManagerService.shared.markPaused(id: downloadID, resumeData: resumeData)
                } else {
                    DownloadManagerService.shared.markFailed(id: downloadID, error: error)
                }
                BrowserDownloadResumeClaims.release(downloadID)
                finishPageDownloadWithError()
            }
        }

        private func pauseDownload(id: UUID) {
            if let transferEntry = pageDownloadTransfers.first(where: { $0.value.itemID == id }) {
                var transfer = transferEntry.value
                guard !transfer.isPaused else { return }
                transfer.isPaused = true
                pageDownloadTransfers[transferEntry.key] = transfer
                DownloadManagerService.shared.markPaused(id: id)
                refreshDownloadPresentation()
                return
            }
            guard let pair = downloadIDs.first(where: { $0.value == id }),
                  let download = activeDownloads[pair.key] else { return }
            activeDownloads.removeValue(forKey: pair.key)
            activeDownloadNames.removeValue(forKey: pair.key)
            downloadIDs.removeValue(forKey: pair.key)
            downloadProgressObservations.removeValue(forKey: pair.key)?.invalidate()
            download.cancel { resumeData in
                Task { @MainActor in
                    if let resumeData, !resumeData.isEmpty {
                        DownloadManagerService.shared.markPaused(id: id, resumeData: resumeData)
                    } else {
                        DownloadManagerService.shared.markCanceled(id: id)
                    }
                    BrowserDownloadResumeClaims.release(id)
                    self.refreshDownloadPresentation()
                }
            }
        }

        private func resumeDownload(id: UUID) {
            if let transferEntry = pageDownloadTransfers.first(where: { $0.value.itemID == id }) {
                var transfer = transferEntry.value
                guard transfer.isPaused else { return }
                transfer.isPaused = false
                let pendingReply = transfer.pendingChunkReply
                transfer.pendingChunkReply = nil
                pageDownloadTransfers[transferEntry.key] = transfer
                DownloadManagerService.shared.markResumed(id: id)
                pendingReply?(["resumed": true], nil)
                refreshDownloadPresentation()
                return
            }
            guard let webView = viewModel.webView,
                  let resumeData = DownloadManagerService.shared.resumeData(id: id),
                  BrowserDownloadResumeClaims.claim(id) else { return }
            webView.resumeDownload(fromResumeData: resumeData) { [weak self] download in
                guard let self else { return }
                DownloadManagerService.shared.removeResumeData(id: id)
                DownloadManagerService.shared.markResumed(id: id)
                let identifier = ObjectIdentifier(download)
                self.downloadIDs[identifier] = id
                self.activeDownloads[identifier] = download
                self.activeDownloadNames[identifier] = DownloadManagerService.shared.downloads
                    .first(where: { $0.id == id })?.fileName ?? ""
                download.delegate = self
                self.downloadProgressObservations[identifier] = download.progress.observe(
                    \.fractionCompleted,
                    options: [.initial, .new]
                ) { progress, _ in
                    Task { @MainActor in
                        DownloadManagerService.shared.updateProgress(
                            id: id,
                            completed: progress.completedUnitCount,
                            total: progress.totalUnitCount
                        )
                    }
                }
                self.refreshDownloadPresentation()
            }
        }

        private func cancelActiveDownloads() {
            let downloadsToCancel = activeDownloads
            activeDownloads.removeAll()
            activeDownloadNames.removeAll()
            for (identifier, download) in downloadsToCancel {
                downloadProgressObservations.removeValue(forKey: identifier)?.invalidate()
                if let downloadID = downloadIDs.removeValue(forKey: identifier) {
                    DownloadManagerService.shared.markCanceled(id: downloadID)
                }
                download.cancel { _ in }
            }
            let pageTransfersToCancel = pageDownloadTransfers
            pageDownloadTransfers.removeAll()
            for transfer in pageTransfersToCancel.values {
                transfer.pendingChunkReply?(nil, "Download canceled")
                try? transfer.fileHandle.close()
                DownloadManagerService.shared.markCanceled(id: transfer.itemID)
            }
            viewModel.webView?.evaluateJavaScript("window.__souloCancelDownloads && window.__souloCancelDownloads();")
            Task { @MainActor in
                refreshDownloadPresentation()
            }
        }

        private func cancelDownload(id: UUID) {
            if let entry = downloadIDs.first(where: { $0.value == id }),
               let download = activeDownloads.removeValue(forKey: entry.key) {
                activeDownloadNames.removeValue(forKey: entry.key)
                downloadProgressObservations.removeValue(forKey: entry.key)?.invalidate()
                downloadIDs.removeValue(forKey: entry.key)
                download.cancel { _ in }
            }

            if let transferEntry = pageDownloadTransfers.first(where: { $0.value.itemID == id }) {
                pageDownloadTransfers.removeValue(forKey: transferEntry.key)
                transferEntry.value.pendingChunkReply?(nil, "Download canceled")
                try? transferEntry.value.fileHandle.close()
                viewModel.webView?.evaluateJavaScript(
                    "window.__souloCancelDownload && window.__souloCancelDownload(\(Self.javascriptString(transferEntry.key)));"
                )
            }
            refreshDownloadPresentation()
        }

        private static func javascriptString(_ value: String) -> String {
            guard let data = try? JSONEncoder().encode(value),
                  let encoded = String(data: data, encoding: .utf8) else {
                return "\"\""
            }
            return encoded
        }
    }
}

// MARK: - Notification Name

// (webViewImageLongPressed / webViewLinkLongPressed removed — using native WKUIDelegate context menus)
