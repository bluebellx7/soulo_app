import Combine
import UIKit
import WebKit

/// Owns at most one unused browser view. A claimed view belongs exclusively to
/// its tab and is never returned to the pool with history, scripts or handlers.
@MainActor
final class BrowserWebViewPool: NSObject, WKNavigationDelegate {
    static let shared = BrowserWebViewPool(allowsWarmupInMode: supportsSpeculativeWarmup)

    static func supportsSpeculativeWarmup(isIncognito _: Bool) -> Bool {
        // On iOS 18, an already prewarmed, detached WebView sharing the
        // extension controller can stall background startup even after release.
        guard #available(iOS 18.4, *), ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 18 else { return true }
        return !BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled
    }

    private(set) var preparedWebView: AccessibleWebView?
    private(set) var isPreparedWebViewReady = false
    private var isIncognito = false
    private var isActive = false
    private var isSuppressedForMemoryPressure = false
    private var isKeyboardVisible = false
    private var warmupTask: Task<Void, Never>?
    private weak var lastAcquiredWebView: WKWebView?
    private var refillObservation: NSKeyValueObservation?
    private var lastLoadChange: ContinuousClock.Instant?
    private var observers: Set<AnyCancellable> = []
    private let warmupDelay: Duration
    private let refillDelay: Duration
    private let resources: BrowserResourcePolicy
    private let allowsWarmupInMode: (Bool) -> Bool

    init(warmupDelay: Duration = .milliseconds(350), refillDelay: Duration = .seconds(2), resources: BrowserResourcePolicy? = nil,
         allowsWarmupInMode: @escaping (Bool) -> Bool = { _ in true }) {
        let resources = resources ?? .shared
        self.warmupDelay = warmupDelay
        self.refillDelay = refillDelay
        self.resources = resources
        self.allowsWarmupInMode = allowsWarmupInMode
        super.init()
        resources.$allowsSpeculation.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] allowed in
            guard let self else { return }
            if allowed { self.scheduleWarmup(after: self.warmupDelay) }
            else { self.discardPreparedWebView() }
        }.store(in: &observers)
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .sink { [weak self] _ in self?.handleMemoryPressure() }
            .store(in: &observers)
        // Application-level notifications avoid releasing another window's
        // spare when only one of several scenes moves to the background.
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.suspend() }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
            .sink { [weak self] _ in self?.isKeyboardVisible = true }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)
            .sink { [weak self] _ in self?.isKeyboardVisible = false }
            .store(in: &observers)
    }

    func activate(isIncognito: Bool) {
        BrowserStartupTrace.mark("pool_activate", detail: "disabled=\(BrowserStartupTrace.disablesWarmup)")
        guard !BrowserStartupTrace.disablesWarmup else { return }
        if !isActive { isSuppressedForMemoryPressure = false }
        isActive = true
        synchronizeMode(isIncognito)
        scheduleWarmup(after: warmupDelay)
    }

    func suspend() {
        isActive = false
        discardPreparedWebView()
    }

    func handleMemoryPressure() {
        // Do not immediately recreate the allocation we were asked to release.
        // Resume speculative work only on the next foreground activation.
        isSuppressedForMemoryPressure = true
        discardPreparedWebView()
    }

    func makeWebView(isIncognito: Bool, for url: URL?,
                     privateDataStore: WKWebsiteDataStore? = nil,
                     prepareUserContent: (WKUserContentController) -> Void = { _ in }) -> AccessibleWebView {
        BrowserStartupTrace.mark("acquire_start")
        synchronizeMode(isIncognito)
        let webView: AccessibleWebView
        // Extension origins need their owning extension's configuration, even
        // when the ordinary configuration has the same extension controller.
        if privateDataStore == nil, url?.scheme?.lowercased() != "webkit-extension", let preparedWebView {
            BrowserStartupTrace.mark("pool_hit", detail: "ready=\(isPreparedWebViewReady)")
            webView = preparedWebView
            self.preparedWebView = nil
            isPreparedWebViewReady = false
            webView.navigationDelegate = nil
            prepareUserContent(webView.configuration.userContentController)
        } else {
            BrowserStartupTrace.mark("pool_miss")
            let configuration = Self.configuration(isIncognito: isIncognito, for: url, privateDataStore: privateDataStore)
            // WebKit can initialize the content process with the complete
            // controller state when it is ready before the view is created.
            prepareUserContent(configuration.userContentController)
            webView = AccessibleWebView(frame: .zero, configuration: configuration)
        }
        BrowserStartupTrace.mark("acquire_end")
        lastAcquiredWebView = webView
        cancelWarmup()
        scheduleWarmup(after: refillDelay, refillingAfter: webView)
        return webView
    }

    private func synchronizeMode(_ isIncognito: Bool) {
        guard self.isIncognito != isIncognito else { return }
        discardPreparedWebView()
        self.isIncognito = isIncognito
    }

    /// A first submission can arrive while warmup is waiting for the keyboard.
    /// Start WebKit while SwiftUI constructs the browser, without navigating.
    func prepareForSubmittedNavigation(isIncognito: Bool) {
        guard self.isIncognito == isIncognito, lastAcquiredWebView == nil,
              warmupTask != nil else { return }
        cancelWarmup()
        prepareSpare()
    }

    private func scheduleWarmup(after delay: Duration, refillingAfter claimedView: WKWebView? = nil) {
        guard isActive, allowsWarmupInMode(isIncognito), resources.allowsSpeculation, !isSuppressedForMemoryPressure,
              preparedWebView == nil, warmupTask == nil else { return }
        if let claimedView, delay > .zero { trackRefill(after: claimedView) }
        warmupTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
                // Avoid competing with the page that just claimed the spare.
                // Keep self weak across sleeps so local/test pools can deinit.
                while true {
                    if self?.lastAcquiredWebView?.isLoading == true || self?.isKeyboardVisible == true {
                        try await Task.sleep(for: .milliseconds(250))
                    } else if let remaining = self?.remainingRefillDelay, remaining > .zero {
                        try await Task.sleep(for: remaining)
                    } else {
                        break
                    }
                }
                try Task.checkCancellation()
            } catch { return }
            guard let self else { return }
            self.warmupTask = nil
            self.stopTrackingRefill()
            self.prepareSpare()
        }
    }

    // A short gap between redirects or quick page changes is not idle time.
    // Only watch the most recently claimed view while a refill is pending.
    private func trackRefill(after webView: WKWebView) {
        refillObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            Task { @MainActor [weak self, weak view] in
                guard let self, let view, self.lastAcquiredWebView === view,
                      self.refillObservation != nil else { return }
                self.lastLoadChange = .now
            }
        }
    }

    private var remainingRefillDelay: Duration {
        guard let lastLoadChange, lastAcquiredWebView != nil else { return .zero }
        return refillDelay - lastLoadChange.duration(to: .now)
    }

    private func stopTrackingRefill() {
        refillObservation = nil
        lastLoadChange = nil
    }

    private func prepareSpare() {
        guard isActive, allowsWarmupInMode(isIncognito), resources.allowsSpeculation,
              !isSuppressedForMemoryPressure, preparedWebView == nil else { return }
        BrowserStartupTrace.mark("warmup_start")
        let webView = AccessibleWebView(frame: .zero, configuration: Self.configuration(isIncognito: isIncognito, for: nil))
        BrowserStartupTrace.mark("warmup_constructed")
        preparedWebView = webView
        webView.navigationDelegate = self
        // Start WebKit without a navigation: no network request, synthetic
        // back item, page-ready callback, or tab-specific scripts/bridges.
        startWebKit(webView)
    }

    private func startWebKit(_ webView: AccessibleWebView) {
        // Return before WebKit starts. The completion keeps the pool weak,
        // including when a local pool is discarded during process startup.
        webView.evaluateJavaScript("void 0") { [weak self, weak webView] _, error in
            guard let self, let webView, self.preparedWebView === webView else { return }
            if error != nil {
                self.discardPreparedWebView()
            } else {
                self.isPreparedWebViewReady = true
                BrowserStartupTrace.mark("warmup_ready")
            }
        }
    }

    private func cancelWarmup() {
        warmupTask?.cancel()
        warmupTask = nil
        stopTrackingRefill()
    }

    private func discardPreparedWebView() {
        cancelWarmup()
        preparedWebView?.navigationDelegate = nil
        preparedWebView?.stopLoading()
        preparedWebView = nil
        isPreparedWebViewReady = false
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard preparedWebView === webView else { return }
        // Fall back to a fresh instance on demand; don't loop if WebKit is
        // terminating unused content processes under resource pressure.
        discardPreparedWebView()
    }

    private static func configuration(isIncognito: Bool, for url: URL?,
                                      privateDataStore: WKWebsiteDataStore? = nil) -> WKWebViewConfiguration {
        let configuration: WKWebViewConfiguration
        if BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled,
           !isIncognito, #available(iOS 18.4, *),
           let extensionConfiguration = NativeWebExtensionRuntime.shared.webViewConfiguration(for: url) {
            // Extension popups and tabs use the owning context's data store.
            configuration = extensionConfiguration
        } else {
            configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = isIncognito ? (privateDataStore ?? .nonPersistent()) : .default()
            if BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled, #available(iOS 18.4, *) {
                NativeWebExtensionRuntime.shared.apply(to: configuration)
            }
        }
        configuration.applicationNameForUserAgent = nil
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController = WKUserContentController()
        return configuration
    }
}
