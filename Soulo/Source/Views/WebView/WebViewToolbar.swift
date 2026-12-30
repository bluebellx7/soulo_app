import SwiftUI
import WebKit

private final class DraggableNativeMenuControl: UIButton {
    var onTap: (() -> Void)?
    var onDragChanged: ((CGSize) -> Void)?
    var onDragEnded: ((CGSize) -> Void)?

    private let dragRecognizer = UIPanGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureControl()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureControl()
    }

    private func configureControl() {
        isAccessibilityElement = true
        accessibilityTraits = .button

        var buttonConfiguration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            buttonConfiguration = .glass()
        } else {
            buttonConfiguration = .plain()
            buttonConfiguration.background.backgroundColor = .secondarySystemBackground
            buttonConfiguration.background.cornerRadius = AppControlMetrics.iconDiameter / 2
        }
        buttonConfiguration.image = UIImage(systemName: "ellipsis")
        buttonConfiguration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: AppControlMetrics.iconSize,
            weight: .semibold
        )
        buttonConfiguration.baseForegroundColor = UIColor.label.withAlphaComponent(0.85)
        buttonConfiguration.contentInsets = .zero
        configuration = buttonConfiguration
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)

        dragRecognizer.addTarget(self, action: #selector(handlePan(_:)))
        dragRecognizer.cancelsTouchesInView = true
        addGestureRecognizer(dragRecognizer)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let inset = (AppControlMetrics.minimumHitSize - bounds.width) / 2
        return bounds.insetBy(dx: -max(0, inset), dy: -max(0, inset)).contains(point)
    }

    @objc private func handleTap() {
        onTap?()
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: superview)
        switch recognizer.state {
        case .began, .changed:
            onDragChanged?(CGSize(width: translation.x, height: translation.y))
        case .ended, .cancelled, .failed:
            onDragEnded?(CGSize(width: translation.x, height: translation.y))
        default:
            break
        }
    }
}

struct BrowserQuickMenu<Rows: View>: View {
    var onCustomize: (() -> Void)?
    var customizeID = "browser.toolbar.customize"
    var hasShortcuts = true
    @ViewBuilder let rows: Rows

    var body: some View {
        MenuContentLayout {
            ViewThatFits(in: .vertical) {
                menuRows.fixedSize(horizontal: false, vertical: true)
                ScrollView { menuRows }
            }
        }
    }

    private var menuRows: some View {
        VStack(spacing: 0) {
            rows
            if let onCustomize {
                if hasShortcuts { BrowserQuickMenuDivider() }
                BrowserQuickMenuRow(ToolText.text("toolbar_menu_settings"), symbol: "slider.horizontal.3",
                                    id: customizeID, action: onCustomize)
            }
        }
        .padding(10)
    }
}

struct BrowserQuickMenuDivider: View {
    var body: some View {
        Divider().padding(.horizontal, 7).padding(.vertical, 6)
    }
}

struct BrowserQuickMenuRow: View {
    let title: String
    let subtitle: String?
    let symbol: String
    let id: String
    let action: () -> Void

    init(_ title: String, subtitle: String? = nil, symbol: String, id: String, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.id = id
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.body.weight(.medium))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body).lineLimit(subtitle == nil ? nil : 2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, subtitle == nil ? 5 : 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(HomePressButtonStyle(scale: 0.97))
        .menuSlideTarget(perform: action)
        .accessibilityIdentifier(id)
    }
}

private extension WebViewModel {
    func runToolbarVideoAction(_ action: WebViewRepresentable.Coordinator.ToolbarVideoAction, videoID: String?) {
        guard let webView, let coordinator = webView.navigationDelegate as? WebViewRepresentable.Coordinator else { return }
        coordinator.performVideoAction(action, videoID: videoID, on: webView)
    }

    var toolbarReloadWillStop: Bool { isLoading && errorMessage == nil }
    var toolbarReloadTitle: String {
        toolbarReloadWillStop ? LanguageManager.shared.localizedString("voice_stop") : BrowserToolbarAction.reload.localizedTitle
    }
    var toolbarReloadSymbol: String { toolbarReloadWillStop ? "xmark" : BrowserToolbarAction.reload.systemImage }
}

private struct BrowserVideoMenu: View {
    @ObservedObject var model: WebViewModel
    let dismiss: (@escaping () -> Void) -> Void
    let customize: () -> Void
    var back: (() -> Void)?
    var reload: (() -> Void)?
    @State private var choosing = false
    @AppStorage(VideoPlaybackPreferences.showsWebDownloadControlsKey) private var downloads = true

    var body: some View {
        BrowserQuickMenu(onCustomize: customize) {
            if let back {
                BrowserQuickMenuRow(BrowserToolbarAction.more.localizedTitle, symbol: "chevron.backward", id: "browser.video.back", action: back)
                BrowserQuickMenuDivider()
            }
            if model.hasToolbarVideo {
                if model.toolbarVideos.count > 1 {
                    BrowserQuickMenuRow(ToolText.text("toolbar_choose_video"),
                        subtitle: model.toolbarVideo.map(caption), symbol: choosing ? "chevron.up" : "chevron.down",
                        id: "browser.video.choose") { choosing.toggle() }
                    if choosing {
                        ForEach(model.toolbarVideos) { video in
                            BrowserQuickMenuRow(name(video), subtitle: time(video),
                                symbol: video.id == model.toolbarVideo?.id ? "checkmark" : "film",
                                id: "browser.video.pick." + video.token) {
                                model.selectedToolbarVideoID = video.id
                                choosing = false
                            }
                        }
                    }
                    BrowserQuickMenuDivider()
                }
                row(.mini, ToolText.text("video_play_in_window"), "pip.enter", "mini")
                row(.fullscreen, ToolText.text("video_fullscreen"), "arrow.up.left.and.arrow.down.right", "fullscreen")
                if downloads { row(.download, AppLocalization.string("download"), "arrow.down.circle", "download") }
                if model.episodeList != nil { row(.episodes, ToolText.text("episodes"), "list.number", "episodes") }
                if model.toolbarVideo != nil { row(.speed, ToolText.text("video_speed"), "speedometer", "speed") }
                BrowserQuickMenuDivider()
            }
            BrowserQuickMenuRow(ToolText.text("video_settings"), symbol: "gearshape", id: "browser.video.settings") {
                dismiss { model.showVideoSettings = true }
            }
            if let reload {
                BrowserQuickMenuRow(model.toolbarReloadTitle, symbol: model.toolbarReloadSymbol,
                                    id: "browser.video.reload") { dismiss(reload) }
            }
        }
    }

    private func name(_ video: ToolbarPageVideo) -> String {
        let number = 1 + (model.toolbarVideos.firstIndex { $0.id == video.id } ?? 0)
        return video.title.isEmpty ? AppLocalization.string("resource_videos") + " \(number)" : video.title
    }

    private func time(_ video: ToolbarPageVideo) -> String? {
        guard video.duration > 0 else { return nil }
        return VideoTimelineClock.text(Double(video.duration))
    }

    private func caption(_ video: ToolbarPageVideo) -> String {
        [name(video), time(video)].compactMap { $0 }.joined(separator: " · ")
    }

    private func row(_ action: WebViewRepresentable.Coordinator.ToolbarVideoAction, _ title: String,
                     _ symbol: String, _ id: String) -> some View {
        let videoID = model.toolbarVideo?.id
        return BrowserQuickMenuRow(title, symbol: symbol, id: "browser.video." + id) {
            dismiss { model.runToolbarVideoAction(action, videoID: videoID) }
        }
    }
}

struct BrowserTabQuickMenu: View {
    @ObservedObject var tabManager: TabManager
    var onNewTab: (() -> Void)?
    var onNewPrivateTab: (() -> Void)?
    var onVoiceSearch: (() -> Void)?
    var onScanQR: (() -> Void)?
    var onShowAllTabs: (() -> Void)?
    var onSelectTab: ((UUID) -> Void)?
    var onCustomize: (() -> Void)?
    var perform: (@escaping () -> Void) -> Void

    private var recentTabs: [BrowserTab] {
        let activeID = tabManager.activeTab?.id
        return Array(tabManager.tabs
            .filter { $0.id != activeID && !$0.isEmpty }
            .sorted { $0.lastAccessedAt > $1.lastAccessedAt }
            .prefix(3))
    }

    var body: some View {
        BrowserQuickMenu(onCustomize: onCustomize.map { action in { perform(action) } },
                         customizeID: "browser.tabs.customize") {
            if let onNewTab {
                BrowserQuickMenuRow(LanguageManager.shared.localizedString("tab_new_tab"), symbol: "plus.app", id: "browser.tabs.new") {
                    perform(onNewTab)
                }
            }
            if let onNewPrivateTab {
                BrowserQuickMenuRow(LanguageManager.shared.localizedString("quick_action_private_tab"), symbol: "eye.slash", id: "browser.tabs.private") {
                    perform(onNewPrivateTab)
                }
            }
            if let onVoiceSearch {
                BrowserQuickMenuRow(CustomizationText.text("layout_option_voice"), symbol: "mic", id: "browser.tabs.voice") {
                    perform(onVoiceSearch)
                }
            }
            if let onScanQR {
                BrowserQuickMenuRow(ToolText.text("scan_qr"), symbol: "qrcode", id: "browser.tabs.scan") {
                    perform(onScanQR)
                }
            }
            let tabs = recentTabs
            if !tabs.isEmpty {
                BrowserQuickMenuDivider()
                ForEach(tabs) { tab in
                    BrowserQuickMenuRow(tab.displayTitle, subtitle: tab.displayURL, symbol: "globe", id: "browser.tabs.recent") {
                        perform {
                            if let onSelectTab { onSelectTab(tab.id) }
                            else { tabManager.switchToTab(id: tab.id) }
                        }
                    }
                }
            }
            BrowserQuickMenuDivider()
            BrowserQuickMenuRow(
                "\(FeatureText.text("browser_all_tabs")) · \(tabManager.tabCount.formatted())",
                symbol: "rectangle.stack",
                id: "browser.tabs.all"
            ) {
                perform {
                    if let onShowAllTabs { onShowAllTabs() }
                    else { tabManager.showTabOverview = true }
                }
            }
        }
    }
}

struct BookmarkOpeningMenu: View {
    let onOpenNew: () -> Void
    let onOpenPrivate: () -> Void

    var body: some View {
        Button(action: onOpenNew) {
            Label(AppLocalization.string("tab_open_new"), systemImage: "plus.square")
        }
        Button(action: onOpenPrivate) {
            Label(AppLocalization.string("quick_action_private_tab"), systemImage: "eye.slash")
        }
    }
}

private struct NativeMoreMenuButton: UIViewRepresentable {
    let accessibilityLabel: String
    let onTap: () -> Void
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: (CGSize) -> Void

    func makeUIView(context: Context) -> DraggableNativeMenuControl {
        let control = DraggableNativeMenuControl()
        control.accessibilityLabel = accessibilityLabel
        control.onTap = onTap
        control.onDragChanged = onDragChanged
        control.onDragEnded = onDragEnded
        return control
    }

    func updateUIView(_ control: DraggableNativeMenuControl, context: Context) {
        control.accessibilityLabel = accessibilityLabel
        control.onTap = onTap
        control.onDragChanged = onDragChanged
        control.onDragEnded = onDragEnded
    }
}

/// Run tool actions after the popover has finished disappearing. Starting a
/// keyboard or another presentation while its native submenu is closing can
/// leave an orphaned popover on screen.
struct MoreMenuDismissalObserver: UIViewControllerRepresentable {
    let onDismiss: () -> Void

    final class Controller: UIViewController {
        var onDismiss: (() -> Void)?

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            onDismiss?()
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.isUserInteractionEnabled = false
        controller.onDismiss = onDismiss
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onDismiss = onDismiss
    }
}

enum BrowserAddressDisplay {
    static func text(keyword: String?, host: String, maximumKeywordLength: Int) -> String {
        guard maximumKeywordLength > 0,
              let keyword = normalizedKeyword(keyword) else {
            return host
        }
        let prefix = String(keyword.prefix(maximumKeywordLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return host }
        return "\(prefix)/\(host)"
    }

    static func fullText(keyword: String?, host: String) -> String {
        guard let keyword = normalizedKeyword(keyword) else { return host }
        return "\(keyword)/\(host)"
    }

    private static func normalizedKeyword(_ value: String?) -> String? {
        let normalized = (value ?? "")
            .split(whereSeparator: \Character.isWhitespace)
            .joined(separator: " ")
        guard !normalized.isEmpty, !normalized.isValidURL else { return nil }
        return normalized
    }
}

private struct BrowserToolbarDownloadBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

struct BrowserToolbarItemMotion: ViewModifier {
    let progress: CGFloat
    let direction: CGFloat
    let position: CGFloat

    func body(content: Content) -> some View {
        let travel = 20 + 4 * position * direction
        let scale = 1 - progress * (0.11 + 0.04 * abs(position))
        content
            .scaleEffect(scale)
            .offset(x: progress * (travel * direction - 8 * position), y: 4 * progress * abs(position))
    }
}

struct BrowserToolbarAddressLabel {
    let url: URL?
    let keyword: String?
    let fallback: String

    var host: String {
        guard let host = url?.host, !host.isEmpty else { return fallback }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var title: String {
        BrowserAddressDisplay.text(keyword: keyword, host: host, maximumKeywordLength: 6)
    }
}

struct BrowserToolbarAddressSwipe {
    let direction: CGFloat
    let progress: CGFloat
    let destination: BrowserToolbarAddressLabel?
}

struct BrowserToolbarAddressMotion: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var addressWidth: CGFloat = 0
    let swipe: BrowserToolbarAddressSwipe?
    let tint: Color?
    let isIncognito: Bool
    let label: BrowserToolbarAddressLabel
    let scale: CGFloat
    let compact: Bool

    private var height: CGFloat {
        BrowserChromeLayout.toolbarPillHeight(scale: scale, compact: compact)
    }

    @ViewBuilder func body(content: Content) -> some View {
        let progress = swipe?.progress ?? 0
        let direction = swipe?.direction ?? 1
        if let destination = swipe?.destination, addressWidth > 0 {
            // Two material surfaces keep their edges separate inside the glass
            // toolbar. A live glass control under the previews would merge and
            // leave its text visible as the capsules trade places.
            let total = addressWidth
            let gap = min(8, total * 0.08) * min(1, 5 * min(progress, 1 - progress))
            let available = max(0, total - gap)
            let outgoing = available * (1 - progress)
            let incoming = available * progress
            let center = total / 2
            let slotHeight = compact ? AppControlMetrics.minimumHitSize : height
            ZStack {
                previewPill(label, width: outgoing)
                    .position(x: center + direction * (total - outgoing) / 2, y: slotHeight / 2)
                previewPill(destination, width: incoming)
                    .position(x: center - direction * (total - incoming) / 2, y: slotHeight / 2)
            }
            .frame(width: total, height: slotHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else {
            content
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                    if width > 0 { addressWidth = width }
                }
                .scaleEffect(x: 1 + 0.045 * progress, y: 1 - 0.04 * progress)
                .offset(x: 16 * progress * direction)
        }
    }

    private func previewPill(_ label: BrowserToolbarAddressLabel, width: CGFloat) -> some View {
        let showsText = width >= 48
        let contentScale = BrowserChromeLayout.toolbarContentScale(scale: scale)
        return HStack(spacing: 5) {
            if !compact && width >= 24 {
                BrowserChromeSymbol.icon(BrowserToolbarAction.siteInformation.systemImage, size: 12 * contentScale)
                    .foregroundStyle(isIncognito ? Color.teal.opacity(0.9) : Color.primary.opacity(0.65))
            }
            if showsText {
                Text(compact ? label.host : label.title)
                    .lineLimit(1)
                    .font(.system(size: compact ? BrowserChromeLayout.compactAddressFontSize : 11 * contentScale, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.9))
            }
            if !compact && width >= 116 {
                Spacer(minLength: 0)
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12 * contentScale, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.68))
            }
        }
        .padding(.horizontal, showsText ? 9 : 0)
        .frame(width: width, height: height, alignment: compact || !showsText ? .center : .leading)
        .background {
            if reduceTransparency {
                Capsule().fill(Color(uiColor: .secondarySystemBackground))
            } else {
                Capsule().fill(.thinMaterial)
                    .overlay { if let tint { Capsule().fill(tint) } }
            }
        }
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.6) }
        .opacity(min(1, width / (height * 0.8)))
    }
}

struct WebViewToolbar: View {
    private enum MoreMenuPage { case main, siteInformation, openPage, pageTools, scriptsAndExtensions, pageVideo }
    private enum DeferredPanel: Equatable {
        case more, platforms, extensions, site(PanelAnchor), quick(PanelAnchor)
    }
    private enum PanelAnchor: Equatable { case addressLeading, addressTrailing, addressVideo, addressTranslation, addressText, toolbarSlot(Int) }

    @Environment(\.openWindow) private var openWindow
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ObservedObject var viewModel: WebViewModel
    @Binding var isBookmarked: Bool
    @ObservedObject private var webAppearance = WebAppearanceService.shared
    @ObservedObject private var toolbarConfiguration = BrowserToolbarConfigurationService.shared
    @ObservedObject private var extensionService = BrowserExtensionService.shared
    @ObservedObject private var externalBrowser = ExternalBrowserService.shared
    @AppStorage(AppConstants.StorageKeys.isIncognito) private var isIncognito = false
    @AppStorage(BrowserImagePolicy.preferenceKey) private var blocksImages = false
    @AppStorage(VideoScreenAwakeService.preferenceKey) private var keepScreenAwake = false
    @AppStorage(VideoPlaybackPreferences.showsToolsKey) private var showsVideoTools = true
    @AppStorage(AppConstants.StorageKeys.selectedLanguage) private var appLanguage = AppConstants.preferredLanguageCode()
    @AppStorage(LibrarySection.orderKey) private var libraryOrder = ""
    @State private var siteInformationSource: PanelAnchor?
    @State private var quickMenuAnchor: PanelAnchor?
    @State private var expandedAddressWidth: CGFloat = 0
    @State private var showToolbarSettings = false
    @State private var pendingTabTap: Task<Void, Never>?
    @State private var pendingSiteAction: (() -> Void)?
    @State private var showZoomControls = false
    @State private var showWebsiteZoomSettings = false
    @State private var showMediaRateControls = false
    @State private var isChangingMediaRate = false
    @State private var showMoreMenu = false
    @State private var moreMenuSlot: Int?
    @State private var copiedMoreMenuLink = false
    @State private var showPlatformMenu = false
    @State private var showExtensionGrid = false
    @State private var expandedScriptGroups: Set<UUID> = []
    @State private var pendingScriptClose: TabManager.ScriptCloseRequest?
    @State private var pendingAuxiliaryAction: (() -> Void)?
    @State private var deferredPanel: DeferredPanel?
    @State private var panelRequest: UInt = 0
    @State private var moreMenuPage: MoreMenuPage = .main
    @State private var pendingMoreMenuAction: (() -> Void)?
    @State private var menuKeyboardVisible = false
    @State private var extensionActionRevision = 0

    var addressSwipe: BrowserToolbarAddressSwipe? = nil
    var swipeProgress: CGFloat = 0
    var platformPicker: BrowserPlatformPickerContext? = nil
    var tabManager: TabManager?
    var onShare: (() -> Void)?
    var onBookmarkToggle: (() -> Void)?
    var onShowPrivacy: (() -> Void)?
    var onPrivacySettings: (() -> Void)?
    var onSetPrivateMode: ((Bool) -> Void)?
    var onManageAdBlock: (() -> Void)?
    var onShowLibrary: (() -> Void)?
    var onOpenLibrary: ((LibraryDestination) -> Void)?
    var onWiFiTransfer: (() -> Void)?
    var onShowExtensions: (() -> Void)?
    var onReorderExtensions: (() -> Void)?
    var onGoHome: (() -> Void)?
    var onNewTab: (() -> Void)?
    var onNewPrivateTab: (() -> Void)?
    var onVoiceSearch: (() -> Void)?
    var onScanQR: (() -> Void)?
    var onEditAddress: (() -> Void)?
    var onAddressTranslation: (() -> Void)?
    var onHideToolbar: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var isFullscreen: Bool = false
    var fullscreenHandleEdge: FullscreenHandleEdge = .bottom
    var showsFullscreenExitHint: Bool = false
    var onToggleFullscreen: (() -> Void)?
    var onOpenSafariCompatibility: (() -> Void)?
    var onOpenDefaultBrowser: (() -> Void)?
    var onCapturePage: (() -> Void)?
    var onWebPiP: (() -> Void)?
    var webPiPRunning = false
    var onInspectResources: (() -> Void)?
    var onReadArticle: (() -> Void)?
    @State private var mediaRateMessage: String?
    @State private var webMediaRate = 1.0
    var onTranslatePage: (() -> Void)?
    var onMoreMenuPresentationChange: ((Bool) -> Void)?
    var showsOnlyMore: Bool = false
    var onExpandCompactToolbar: (() -> Void)? = nil
    var onRestoreToolbar: (() -> Void)?
    var onFloatingMoreDragChanged: ((CGSize) -> Void)?
    var onFloatingMoreDragEnded: ((CGSize) -> Void)?

    var body: some View {
        toolbarWithPopovers
            .alert(item: $pendingScriptClose) { request in
                let title = AppLocalization.string("tab_close_all")
                let message = request.command.scriptName + (request.syncs ? "\n\n" + AppLocalization.string("cloud_tab_close_notice") : "")
                return Alert(
                    title: Text("\(title) (\(request.ids.count))"),
                    message: Text(message),
                    primaryButton: .destructive(Text(AppLocalization.string("tab_close"))) {
                        guard extensionService.userScript(id: request.command.scriptID)?.isEnabled == true else { return }
                        tabManager?.confirmScriptClose(request, from: viewModel)
                    },
                    secondaryButton: .cancel(Text(AppLocalization.string("cancel")))
                )
            }
            // These sheets belong to the whole toolbar. A configured shortcut
            // must keep working after the More button is removed from its slots.
            .onDisappear { pendingTabTap?.cancel(); pendingTabTap = nil }
            .sheet(isPresented: $showToolbarSettings) {
                HomeToolbarDestinationView(action: .browserToolbar)
                    .appPresentationAppearance()
            }
            .sheet(isPresented: $showZoomControls) {
                persistentZoomPanel
                    .sheet(isPresented: $showWebsiteZoomSettings) {
                        NavigationStack {
                            WebsiteZoomSettingsView()
                                .toolbar {
                                    ToolbarItem(placement: .navigationBarLeading) {
                                        Button(ToolText.text("done")) { showWebsiteZoomSettings = false }
                                    }
                                }
                        }
                        .appPresentationAppearance()
                    }
                    .appPresentationAppearance()
                    .presentationDetents([.height(190)])
                    .presentationDragIndicator(.visible)
                    .compatiblePresentationBackground(.ultraThinMaterial)
            }
            .sheet(isPresented: $showMediaRateControls) {
                mediaRatePanel
                    .appPresentationAppearance()
                    .presentationDetents([.height(250)])
                    .presentationDragIndicator(.visible)
                    .compatiblePresentationBackground(.ultraThinMaterial)
            }
            .task(id: showMediaRateControls) { await updateMediaRate() }
            .task(id: showMoreMenu) { externalBrowser.refreshDefaultStatus() }
            .onCompatibleChange(of: viewModel.currentURL) { _, _ in
                webMediaRate = 1
                showMediaRateControls = false
                quickMenuAnchor = nil
            }
            .onCompatibleChange(of: showMoreMenu) { _, isPresented in
                if !isPresented { copiedMoreMenuLink = false }
                reportMoreMenuPresentationState()
            }
            .task(id: copiedMoreMenuLink) {
                guard copiedMoreMenuLink else { return }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
                copiedMoreMenuLink = false
            }
            .onCompatibleChange(of: showZoomControls) { _, _ in reportMoreMenuPresentationState() }
            .onCompatibleChange(of: showMediaRateControls) { _, _ in reportMoreMenuPresentationState() }
    }

    private var toolbarWithPopovers: some View {
        toolbarSurface
            .compatiblePopover(isPresented: Binding(
                get: { showPlatformMenu || showExtensionGrid },
                set: {
                    if !$0 { showPlatformMenu = false; showExtensionGrid = false }
                }
            ), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom, usesAppAppearance: true,
                fitsContentHeight: showExtensionGrid, animatesFromAnchor: true, presentationRequest: panelRequest) {
                auxiliaryPopoverContent
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                menuKeyboardVisible = true
                // A script prompt can be presented from the panel itself.
                guard !viewModel.isPresentingJavaScriptDialog else { return }
                showMoreMenu = false; showPlatformMenu = false
                siteInformationSource = nil; showExtensionGrid = false
                quickMenuAnchor = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                menuKeyboardVisible = false
                presentDeferredPanel()
            }
            .task(id: deferredPanel) {
                guard let pending = deferredPanel else { return }
                // A rotation or a player handoff can drop keyboardDidHide.
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                guard !Task.isCancelled, deferredPanel == pending else { return }
                menuKeyboardVisible = false
                presentDeferredPanel()
            }
            .onDisappear {
                menuKeyboardVisible = false
                deferredPanel = nil
            }
            .onCompatibleChange(of: showPlatformMenu) { _, _ in reportMoreMenuPresentationState() }
            .onCompatibleChange(of: siteInformationSource) { _, _ in reportMoreMenuPresentationState() }
            .onCompatibleChange(of: quickMenuAnchor) { _, _ in reportMoreMenuPresentationState() }
            .onCompatibleChange(of: showExtensionGrid) { _, _ in reportMoreMenuPresentationState() }
            .onCompatibleChange(of: toolbarConfiguration.actions + [toolbarConfiguration.leadingAction, toolbarConfiguration.addressAction]) { _, _ in
                siteInformationSource = nil
                deferredPanel = nil
                quickMenuAnchor = nil
                if let moreMenuSlot, toolbarConfiguration.actions[moreMenuSlot] != .more {
                    showMoreMenu = false
                }
            }
    }

    private var toolbarSurface: AnyView {
        if isFullscreen || showsOnlyMore { return moreMenu() }
        let surface: AnyView
        if #available(iOS 26.0, *) {
            surface = AnyView(GlassEffectContainer(spacing: 4) { toolbarContent })
        } else {
            surface = AnyView(toolbarContent)
        }
        // Keep the progress badge above the glass surface where it overlaps the address capsule.
        return AnyView(surface.overlayPreferenceValue(BrowserToolbarDownloadBounds.self) { bounds in
            if let bounds {
                GeometryReader { proxy in
                    let frame = proxy[bounds]
                    Color.clear
                        .frame(width: frame.width, height: frame.height)
                        .allowsHitTesting(false)
                        .overlay(alignment: .topTrailing) {
                            downloadBadge(placement: .init(
                                capsuleHeight: isCompact ? BrowserChromeLayout.compactPillHeight : frame.height,
                                hitHeight: frame.height
                            ))
                        }
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        })
    }

    private var auxiliaryPopoverContent: AnyView {
        if showExtensionGrid {
            return AnyView(scriptsAndExtensionsPanel(showsBack: false)
                .background(MoreMenuDismissalObserver(onDismiss: completeAuxiliaryAction))
                .compatiblePopoverAdaptation()
                .compatiblePresentationBackground(.regularMaterial)
                .compatiblePresentationCornerRadius(26))
        }
        return platformPopoverContent
    }

    private var platformPopoverContent: AnyView {
        guard let context = platformPicker else { return AnyView(EmptyView()) }
        return AnyView(BrowserPlatformPanel(context: context, onSelect: { scope, platform in
            pendingAuxiliaryAction = { context.onSelect(scope, platform) }
            showPlatformMenu = false
        }, onManage: {
            pendingAuxiliaryAction = context.onManage
            showPlatformMenu = false
        }, onClose: { showPlatformMenu = false })
            .background(MoreMenuDismissalObserver(onDismiss: completeAuxiliaryAction))
            .compatiblePopoverAdaptation()
            .compatiblePresentationBackground(.ultraThinMaterial)
            .compatiblePresentationCornerRadius(26))
    }

    private func completeAuxiliaryAction() {
        guard let action = pendingAuxiliaryAction else { return }
        pendingAuxiliaryAction = nil
        DispatchQueue.main.async(execute: action)
    }

    private func presentSiteInformation(from source: PanelAnchor) {
        guard isToolbarActionEnabled(.siteInformation) else { return }
        requestPanel(.site(source))
    }

    @ViewBuilder
    private func toolbarPanelAnchor<Content: View>(
        for action: BrowserToolbarAction,
        at source: PanelAnchor,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if action == .siteInformation {
            let siteButton = content().compatiblePopover(isPresented: Binding(
                get: { siteInformationSource == source },
                set: { if !$0 && siteInformationSource == source { siteInformationSource = nil } }
            ), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom, usesAppAppearance: true,
                animatesFromAnchor: true, presentationRequest: panelRequest) {
                siteInformationPanel
            }
            // A hold on the address text itself already opens site information.
            if source == .addressText { siteButton }
            else { quickMenuAnchorView(siteButton, for: action, at: source) }
        } else {
            quickMenuAnchorView(content(), for: action, at: source)
        }
    }

    private func quickMenuAnchorView<Content: View>(_ content: Content, for action: BrowserToolbarAction,
                                                    at source: PanelAnchor) -> some View {
        let openMenu = {
            guard quickMenuAnchor == nil, !showMoreMenu, siteInformationSource == nil else { return }
            HapticsManager.selection()
            requestPanel(.quick(source))
        }
        return content
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 12).onEnded { _ in openMenu() })
            .accessibilityAction(named: Text(source == .addressTranslation ? viewModel.toolbarReloadTitle : quickMenuTitle(action)), openMenu)
            .compatiblePopover(isPresented: Binding(
                get: { quickMenuAnchor == source },
                set: { if !$0 && quickMenuAnchor == source { quickMenuAnchor = nil } }
            ), arrowEdge: .bottom, usesAppAppearance: true, fitsContentHeight: true, animatesFromAnchor: true) {
                quickMenu(for: action, at: source)
                    .background(MoreMenuDismissalObserver(onDismiss: completeAuxiliaryAction))
                    .compatiblePopoverAdaptation()
                    .compatiblePresentationBackground(.ultraThinMaterial)
                    .compatiblePresentationCornerRadius(26)
            }
    }

    private func handleTabTap(_ manager: TabManager) {
        guard let previous = manager.previousTabID, !UIAccessibility.isVoiceOverRunning else {
            manager.showTabOverview = true
            return
        }
        if let pendingTabTap {
            pendingTabTap.cancel()
            self.pendingTabTap = nil
            manager.switchToPreviousVisit(previous)
            return
        }
        let source = manager.activeTab?.id
        pendingTabTap = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(205)) } catch { return }
            pendingTabTap = nil
            guard manager.activeTab?.id == source, quickMenuAnchor == nil, !showMoreMenu,
                  UIApplication.shared.applicationState == .active else { return }
            manager.showTabOverview = true
        }
    }

    private func openToolbarSettings() {
        dismissQuickMenu { showToolbarSettings = true }
    }

    private func quickMenuTitle(_ action: BrowserToolbarAction) -> String {
        switch action {
        case .pageVideo: ToolText.text("video_tools")
        case .back: LibrarySection.history.tabTitle
        case .tabs: FeatureText.text("browser_all_tabs")
        case .library: action.localizedTitle
        default: ToolText.text("toolbar_menu_settings")
        }
    }

    @ViewBuilder
    private func quickMenu(for action: BrowserToolbarAction, at source: PanelAnchor) -> some View {
        switch action {
        case .pageVideo:
            BrowserVideoMenu(model: viewModel, dismiss: dismissQuickMenu, customize: openToolbarSettings,
                             reload: source == .addressVideo ? { performToolbarAction(.reload) } : nil)
        case .translate where source == .addressTranslation:
            BrowserQuickMenu(onCustomize: openToolbarSettings) {
                BrowserQuickMenuRow(viewModel.toolbarReloadTitle, symbol: viewModel.toolbarReloadSymbol,
                                    id: "browser.translation.reload") {
                    dismissQuickMenu { performToolbarAction(.reload) }
                }
            }
        case .back where onOpenLibrary != nil:
            BrowserQuickMenu(onCustomize: openToolbarSettings) {
                let items = viewModel.backHistoryItems
                if !items.isEmpty {
                    let entries = LazyVStack(spacing: 0) {
                        ForEach(items, id: \.self) { item in
                            BrowserQuickMenuRow(
                                item.title.flatMap { $0.isEmpty ? nil : $0 } ?? item.url.host ?? item.url.absoluteString,
                                subtitle: item.url.host,
                                symbol: "globe",
                                id: "browser.history.entry"
                            ) {
                                dismissQuickMenu { viewModel.goBack(to: item) }
                            }
                        }
                    }
                    if items.count > 5 {
                        ScrollView { entries }
                            .frame(height: 286)
                    } else {
                        entries
                    }
                    BrowserQuickMenuDivider()
                }
                BrowserQuickMenuRow(FeatureText.text("All history"), symbol: "clock", id: "browser.history.all") {
                    dismissQuickMenu { onOpenLibrary?(.history) }
                }
            }
        case .tabs:
            if let tabManager {
                BrowserTabQuickMenu(
                    tabManager: tabManager,
                    onNewTab: onNewTab,
                    onNewPrivateTab: onNewPrivateTab,
                    onVoiceSearch: onVoiceSearch,
                    onScanQR: onScanQR,
                    onCustomize: { showToolbarSettings = true },
                    perform: dismissQuickMenu
                )
            }
        case .library where onOpenLibrary != nil:
            BrowserQuickMenu(onCustomize: openToolbarSettings) {
                ForEach(LibrarySection.ordered(from: libraryOrder)) { section in
                    BrowserQuickMenuRow(section.tabTitle, symbol: section.systemImage, id: "browser.library." + section.rawValue) {
                        dismissQuickMenu { onOpenLibrary?(LibraryDestination(section: section)) }
                    }
                }
            }
        default:
            BrowserQuickMenu(onCustomize: openToolbarSettings, hasShortcuts: false) { EmptyView() }
        }
    }

    private func dismissQuickMenu(then action: @escaping () -> Void) {
        pendingAuxiliaryAction = action
        quickMenuAnchor = nil
    }

    private func presentPlatforms() {
        requestPanel(.platforms)
    }

    private func presentExtensions() {
        expandedScriptGroups.removeAll()
        requestPanel(.extensions)
    }

    private func requestPanel(_ panel: DeferredPanel) {
        deferredPanel = nil
        if menuKeyboardVisible, let window = viewModel.webView?.window, window.isKeyWindow,
           window.keyboardLayoutGuide.layoutFrame.intersection(window.bounds).height > window.safeAreaInsets.bottom + 1 {
            deferredPanel = panel
            window.endEditing(true)
            return
        }
        menuKeyboardVisible = false
        presentPanel(panel)
    }

    private func presentDeferredPanel() {
        guard let panel = deferredPanel else { return }
        deferredPanel = nil
        presentPanel(panel)
    }

    private func presentPanel(_ panel: DeferredPanel) {
        panelRequest &+= 1
        switch panel {
        case .more:
            if !showMoreMenu { moreMenuPage = .main }
            showMoreMenu = true
        case .site(let source): siteInformationSource = source
        case .quick(let source): quickMenuAnchor = source
        case .platforms: showPlatformMenu = true
        case .extensions: showExtensionGrid = true
        }
    }

    private var toolbarScale: CGFloat { toolbarConfiguration.size }
    private var toolbarContentScale: CGFloat { BrowserChromeLayout.toolbarContentScale(scale: toolbarScale) }

    private var isCompact: Bool { onExpandCompactToolbar != nil }

    private var toolbarContent: some View {
        HStack(spacing: BrowserChromeLayout.toolbarItemSpacing) {
            if !isCompact, toolbarConfiguration.actions[0] != .none {
                toolbarAction(toolbarConfiguration.actions[0], slot: 0)
                    .modifier(toolbarMotion(at: -1))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            if !isCompact, toolbarConfiguration.actions[1] != .none {
                toolbarAction(toolbarConfiguration.actions[1], slot: 1)
                    .modifier(toolbarMotion(at: -0.55))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }

            // Resize the same glass surface and address label in both directions.
            addressControl
                .browserToolbarCapsuleGlass(tint: toolbarGlassTint)
                .frame(minHeight: isCompact ? AppControlMetrics.minimumHitSize : nil)
                .modifier(BrowserToolbarAddressMotion(
                    swipe: addressSwipe, tint: toolbarGlassTint, isIncognito: isIncognito,
                    label: BrowserToolbarAddressLabel(url: viewModel.currentURL, keyword: isCompact ? nil : displayKeyword, fallback: displayHost),
                    scale: toolbarScale, compact: isCompact
                ))
                .anchorPreference(key: BrowserToolbarDownloadBounds.self, value: .bounds) { $0 }
                .layoutPriority(-1)

            if !isCompact, toolbarConfiguration.actions[2] != .none {
                toolbarAction(toolbarConfiguration.actions[2], slot: 2)
                    .modifier(toolbarMotion(at: 0.55))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            if !isCompact, toolbarConfiguration.actions[3] != .none {
                toolbarAction(toolbarConfiguration.actions[3], slot: 3)
                    .modifier(toolbarMotion(at: 1))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .padding(.horizontal, isCompact ? 12 : BrowserChromeLayout.toolbarSidePadding)
    }

    @ViewBuilder private func downloadBadge(placement: BrowserDownloadControl.BadgePlacement) -> some View {
        if let onOpenLibrary {
            BrowserDownloadControl(currentURL: viewModel.currentURL, isPrivate: isIncognito,
                localName: viewModel.downloadFileName, localCount: viewModel.activeDownloadCount,
                tint: toolbarGlassTint, badgePlacement: placement) {
                onOpenLibrary(.downloads)
            }
        }
    }

    private func toolbarMotion(at position: CGFloat) -> BrowserToolbarItemMotion {
        let progress = addressSwipe?.destination == nil ? swipeProgress * 0.42 : swipeProgress
        return BrowserToolbarItemMotion(progress: progress, direction: addressSwipe?.direction ?? 1, position: position)
    }

    private var addressSlots: (minimum: CGFloat, button: CGFloat) {
        let pinned = (toolbarConfiguration.leadingAction == .none ? 0 : 1)
            + (toolbarConfiguration.addressAction == .none ? 0 : 1)
        return BrowserChromeLayout.addressSlots(width: expandedAddressWidth, pinned: pinned,
                                               canPair: toolbarConfiguration.addressControls.canPair)
    }

    private var addressControl: some View {
        HStack(spacing: 0) {
            if !isCompact, toolbarConfiguration.leadingAction != .none {
                addressLeadingAction
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: BrowserChromeLayout.addressDividerWidth, height: 16)
                    .accessibilityHidden(true)
            }

            toolbarPanelAnchor(for: .siteInformation, at: .addressText) {
                addressTextButton
            }

            if !isCompact { addressTrailingControls }
        }
        .frame(minWidth: isCompact ? nil : addressSlots.minimum,
               maxWidth: isCompact ? nil : (verticalSizeClass == .compact ? 420 : 190))
        .onGeometryChange(for: CGFloat?.self) { isCompact ? nil : $0.size.width } action: { width in
            if let width { expandedAddressWidth = width }
        }
        .frame(height: BrowserChromeLayout.toolbarPillHeight(scale: toolbarScale, compact: isCompact))
    }

    private func reloadSlotButton(_ action: BrowserToolbarAction) -> some View {
        let video = action == .pageVideo
        return Button {
            performToolbarAction(action)
        } label: {
            Image(systemName: toolbarSymbol(for: action))
                .font(.system(size: (video ? 15 : 12) * toolbarContentScale, weight: .medium))
                .foregroundStyle(video ? Color.themePrimary : Color.primary.opacity(viewModel.currentURL == nil ? 0.24 : 0.72))
                .frame(width: addressSlots.button, height: BrowserChromeLayout.addressActionHeight(scale: toolbarScale))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isToolbarActionEnabled(action))
        .accessibilityIdentifier(video ? "browser.addressVideo" : "browser.reload")
        .accessibilityLabel(toolbarActionTitle(for: action))
    }

    private var addressTranslationButton: some View {
        Button {
            guard quickMenuAnchor == nil, !quickMenuPending else { return }
            onAddressTranslation?()
        } label: {
            Image(systemName: isAddressTranslationActive ? "character.bubble.fill" : BrowserAddressControls.translationSymbol)
                .font(.system(size: 12 * toolbarContentScale, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(
                    isAddressTranslationActive || viewModel.isTranslatingPage
                        ? Color.themePrimary
                        : Color.primary.opacity(0.68)
                )
                .overlay { translationActivity(for: .translate, diameter: 20 * toolbarContentScale) }
                .frame(width: addressSlots.button, height: BrowserChromeLayout.addressActionHeight(scale: toolbarScale))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(onAddressTranslation == nil)
        .accessibilityLabel(
            LanguageManager.shared.localizedString(
                isAddressTranslationActive && !viewModel.isTranslatingPage ? "web_translate_restore" : "web_translate"
            )
        )
        .accessibilityValue(toolbarAccessibilityValue(for: .translate))
        .accessibilityIdentifier("browser.addressTranslation")
    }

    private var addressTrailingControls: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: BrowserChromeLayout.addressDividerWidth, height: 16)
                .accessibilityHidden(true)

            let actions = toolbarConfiguration.addressControls.automaticActions(
                hasVideo: viewModel.hasToolbarVideo, offersTranslation: offersAddressTranslation
            )
            ForEach(actions) { action in
                if action == .translate {
                    toolbarPanelAnchor(for: action, at: .addressTranslation) { addressTranslationButton }
                } else if action == .pageVideo {
                    toolbarPanelAnchor(for: action, at: .addressVideo) { reloadSlotButton(action) }
                } else {
                    reloadSlotButton(action)
                }
            }

            let trailingAction = toolbarConfiguration.addressAction
            if trailingAction != .none {
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: BrowserChromeLayout.addressDividerWidth, height: 16)
                    .accessibilityHidden(true)

                toolbarPanelAnchor(for: trailingAction, at: .addressTrailing) {
                    Button {
                        performToolbarAction(trailingAction, siteInformationSource: .addressTrailing)
                    } label: {
                        BrowserChromeSymbol.icon(toolbarSymbol(for: trailingAction), size: 12 * toolbarContentScale, weight: .medium)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(toolbarTint(for: trailingAction) ?? Color.primary.opacity(0.68))
                            .overlay { translationActivity(for: trailingAction, diameter: 20 * toolbarContentScale) }
                            .frame(width: min(addressSlots.button, 27 * toolbarContentScale), height: BrowserChromeLayout.addressActionHeight(scale: toolbarScale))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(isToolbarActionEnabled(trailingAction) ? 1 : 0.4)
                    .accessibilityLabel(toolbarActionTitle(for: trailingAction))
                    .accessibilityValue(toolbarAccessibilityValue(for: trailingAction))
                    .accessibilityIdentifier("browser.addressTrailing." + trailingAction.rawValue)
                }
            }
        }
    }

    private var addressTextButton: some View {
        Button {
            guard siteInformationSource != .addressText, deferredPanel != .site(.addressText) else { return }
            if let onExpandCompactToolbar { onExpandCompactToolbar() }
            else { onEditAddress?() }
        } label: {
            addressLabel
                .padding(.horizontal, isCompact ? 11 : (addressSlots.button < BrowserChromeLayout.addressSlotWidth ? 3 : 6))
                .frame(maxWidth: isCompact ? nil : .infinity,
                       minHeight: isCompact ? AppControlMetrics.minimumHitSize
                           : BrowserChromeLayout.toolbarPillHeight(scale: toolbarScale))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45, maximumDistance: 12).onEnded { _ in openAddressSiteInformation() }
        )
        .accessibilityAction(named: Text(LanguageManager.shared.localizedString("site_information")), openAddressSiteInformation)
        .accessibilityIdentifier(isCompact ? "browser.toolbar.compact" : "browser.edit-address")
        .accessibilityLabel(LanguageManager.shared.localizedString("browser_edit_address"))
        .accessibilityValue(fullAddressDisplayText)
        .accessibilityHint(isCompact ? "" : LanguageManager.shared.localizedString("accessibility_edit_address_hint"))
        .anchorPreference(key: BrowserToolbarAddressBounds.self, value: .bounds) { $0 }
        .onDisappear {
            if isCompact, siteInformationSource == .addressText { onMoreMenuPresentationChange?(false) }
        }
    }

    private func openAddressSiteInformation() {
        guard isToolbarActionEnabled(.siteInformation) else { return }
        HapticsManager.selection()
        presentSiteInformation(from: .addressText)
    }

    private var addressLabel: some View {
        HStack(spacing: 5) {
            if isCompact {
                Text(displayHost)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(.system(size: BrowserChromeLayout.compactAddressFontSize, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.85))
            } else {
                ViewThatFits(in: .horizontal) {
                    compactAddressText(maximumKeywordLength: 6)
                    compactAddressText(maximumKeywordLength: 4)
                    compactAddressText(maximumKeywordLength: 2)
                    Text(displayHost).lineLimit(1).minimumScaleFactor(0.78)
                }
                .font(.system(size: 11 * toolbarContentScale, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.9))
                if viewModel.showsAddressLoadingIndicator {
                    Spacer(minLength: 0)
                    ProgressView().controlSize(.mini).tint(Color.primary.opacity(0.75))
                }
            }
        }
    }

    private var addressLeadingAction: some View {
        let action = toolbarConfiguration.leadingAction
        let siteInfo = action == .siteInformation
        return toolbarPanelAnchor(for: action, at: .addressLeading) {
            Button {
                performToolbarAction(action, siteInformationSource: .addressLeading)
            } label: {
                BrowserChromeSymbol.icon(toolbarSymbol(for: action), size: (siteInfo ? 15 : 12) * toolbarContentScale)
                    .foregroundStyle(siteInfo && isIncognito ? Color.teal.opacity(0.9) :
                        toolbarTint(for: action) ?? Color.primary.opacity(isToolbarActionEnabled(action) ? 0.68 : 0.25))
                    .overlay { translationActivity(for: action, diameter: 20 * toolbarContentScale) }
                    .frame(width: min(addressSlots.button, 27 * toolbarContentScale), height: BrowserChromeLayout.addressActionHeight(scale: toolbarScale))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(toolbarActionTitle(for: action))
            .accessibilityValue(siteInfo && isIncognito
                                ? LanguageManager.shared.localizedString("privacy_incognito")
                                : toolbarAccessibilityValue(for: action))
            .accessibilityIdentifier(siteInfo ? "browser.siteInformation" : "browser.addressLeading." + action.rawValue)
        }
    }

    private var toolbarGlassTint: Color? {
        isIncognito ? Color.teal.opacity(0.14) : nil
    }

    private var displayHost: String {
        guard let host = viewModel.currentURL?.host else {
            return LanguageManager.shared.localizedString("tab_new_tab")
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private var displayKeyword: String? {
        tabManager?.activeTab?.keyword
    }

    private var fullAddressDisplayText: String {
        BrowserAddressDisplay.fullText(keyword: displayKeyword, host: displayHost)
    }

    private var isAddressTranslationActive: Bool {
        viewModel.isPageTranslationApplied
            || isGoogleTranslationPageURL(viewModel.currentURL)
    }

    @ViewBuilder
    private func translationActivity(for action: BrowserToolbarAction, diameter: CGFloat) -> some View {
        if action == .translate, let progress = viewModel.pageTranslationProgress {
            TranslationActivityRing(diameter: diameter, progress: progress)
        }
    }

    private func switchState(for action: BrowserToolbarAction) -> Bool? {
        switch action {
        case .blockImages: blocksImages
        case .keepScreenAwake: keepScreenAwake
        case .videoTools: showsVideoTools
        default: nil
        }
    }

    private func switchStatus(for action: BrowserToolbarAction) -> String? {
        guard let enabled = switchState(for: action) else { return nil }
        return LanguageManager.shared.localizedString(enabled ? "accessibility_enabled" : "accessibility_disabled")
    }

    private func toolbarAccessibilityValue(for action: BrowserToolbarAction) -> String {
        if let status = switchStatus(for: action) { return status }
        guard action == .translate, let progress = viewModel.pageTranslationProgress else { return "" }
        return progress.formatted(.percent.precision(.fractionLength(0)))
    }

    private var offersAddressTranslation: Bool {
        guard let url = viewModel.currentURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return false
        }
        return isAddressTranslationActive || viewModel.isTranslatingPage || viewModel.imageTranslationRequest != nil
            || WebPageLanguageMatcher.shouldOfferTranslation(
                pageIdentifier: viewModel.pageLanguageIdentifier,
                appIdentifier: appLanguage
            )
    }

    private func compactAddressText(maximumKeywordLength: Int) -> some View {
        Text(
            BrowserAddressDisplay.text(
                keyword: isCompact ? nil : displayKeyword,
                host: displayHost,
                maximumKeywordLength: maximumKeywordLength
            )
        )
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var siteInformationPanel: some View {
        SiteInformationPopoverView(
            webViewModel: viewModel,
            currentURL: viewModel.currentURL,
            isPrivateMode: isIncognito,
            onSetPrivateMode: { enabled in
                dismissSiteInformation { onSetPrivateMode?(enabled) }
            },
            onReload: {
                viewModel.retryCurrentPage()
            },
            onShowDetails: {
                dismissSiteInformation { onShowPrivacy?() }
            },
            onManageAdBlock: {
                dismissSiteInformation { onManageAdBlock?() }
            },
            onMarkAdvertisement: {
                dismissSiteInformation { viewModel.beginMarkingAdvertisement() }
            },
            onPrivacySettings: {
                dismissSiteInformation { onPrivacySettings?() }
            },
            onBack: showMoreMenu && moreMenuPage == .siteInformation ? { moreMenuPage = .main } : nil
        )
        .onDisappear {
            guard let action = pendingSiteAction else { return }
            pendingSiteAction = nil
            DispatchQueue.main.async(execute: action)
        }
    }

    // MARK: - More Actions Menu

    private func dismissSiteInformation(then action: @escaping () -> Void) {
        if moreMenuPage == .siteInformation { performMoreMenuAction(action); return }
        pendingSiteAction = action
        siteInformationSource = nil
    }

    private func moreMenuLauncher(slot: Int?) -> AnyView {
        AnyView(
            Group {
                if isFullscreen {
                    fullscreenMoreButton
                } else if showsOnlyMore,
                   let onFloatingMoreDragChanged,
                   let onFloatingMoreDragEnded {
                    NativeMoreMenuButton(
                        accessibilityLabel: LanguageManager.shared.localizedString("show_more"),
                        onTap: { presentMoreMenu() },
                        onDragChanged: onFloatingMoreDragChanged,
                        onDragEnded: onFloatingMoreDragEnded
                    )
                    .frame(width: AppControlMetrics.iconDiameter, height: AppControlMetrics.iconDiameter)
                    .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
                    .contentShape(Rectangle())
                } else {
                    Button { presentMoreMenu(from: slot) } label: {
                        moreMenuLauncherLabel
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(LanguageManager.shared.localizedString("show_more"))
                }
            }
        )
    }

    private var fullscreenMoreButton: some View {
        Button { presentMoreMenu() } label: {
            VStack(spacing: 5) {
                Capsule()
                    .fill(.white.opacity(showsFullscreenExitHint || showMoreMenu ? 0.94 : 0.72))
                    .frame(width: FullscreenHandleLayout.indicatorSize.width,
                           height: FullscreenHandleLayout.indicatorSize.height)

                if showsFullscreenExitHint {
                    Text(LanguageManager.shared.localizedString(fullscreenHandleEdge.exitHintKey))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(1)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .padding(.horizontal, showsFullscreenExitHint ? 13 : 10)
            .padding(.vertical, 8)
            .background(.black.opacity(showsFullscreenExitHint || showMoreMenu ? 0.58 : 0.28), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.13), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.2), radius: 7, y: 3)
            .frame(minWidth: FullscreenHandleLayout.minimumHitSize.width,
                   minHeight: FullscreenHandleLayout.minimumHitSize.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(DragGesture(minimumDistance: 10).onEnded { value in
            if FullscreenExitGesture.shouldExit(translation: value.translation, edge: fullscreenHandleEdge) {
                onToggleFullscreen?()
            }
        })
        .accessibilityLabel(LanguageManager.shared.localizedString("show_more"))
        .accessibilityHint(LanguageManager.shared.localizedString(fullscreenHandleEdge.exitHintKey))
    }

    private func moreMenu(slot: Int? = nil) -> AnyView {
        AnyView(moreMenuLauncher(slot: slot)
            .compatiblePopover(isPresented: Binding(
                get: { showMoreMenu && moreMenuSlot == slot },
                set: { if !$0 && moreMenuSlot == slot { showMoreMenu = false } }
            ), attachmentAnchor: .rect(.bounds),
                arrowEdge: isFullscreen && fullscreenHandleEdge == .top ? .top : .bottom,
                tracksSourceView: true, usesAppAppearance: true,
                fitsContentHeight: true, animatesFromAnchor: true, presentationRequest: panelRequest) {
                moreMenuPopoverContent
            }
            .accessibilityIdentifier(isFullscreen ? "fullscreen.handle" : "browser.more")
        )
    }

    private var moreMenuPopoverContent: AnyView {
        let panel: AnyView
        if moreMenuPage == .siteInformation {
            panel = AnyView(siteInformationPanel)
        } else if moreMenuPage == .pageVideo {
            panel = AnyView(BrowserVideoMenu(model: viewModel, dismiss: performMoreMenuAction,
                customize: { performMoreMenuAction { showToolbarSettings = true } },
                back: { moreMenuPage = .main }))
        } else if moreMenuPage == .scriptsAndExtensions {
            panel = AnyView(scriptsAndExtensionsPanel(showsBack: true))
        } else {
            let content: AnyView
            switch moreMenuPage {
            case .openPage: content = AnyView(openPagePanel)
            case .pageTools: content = AnyView(pageToolsPanel)
            default: content = AnyView(moreMenuPanel)
            }
            panel = AnyView(ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            })
        }
        // The presentation owns the shared frosted surface, including submenus.
        return AnyView(panel
            .background(MoreMenuDismissalObserver(onDismiss: completeMoreMenuAction)))
    }

    private func updateMediaRate() async {
        guard showMediaRateControls else { return }
        while !Task.isCancelled {
            if let web = viewModel.webView {
                let url = web.url
                let result = await WebMediaPlaybackBridge.inspect(web)
                if !Task.isCancelled && viewModel.webView === web && web.url == url {
                    if webMediaRate != result.rate { webMediaRate = result.rate }
                }
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    private var moreMenuLauncherLabel: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: AppControlMetrics.iconSize * toolbarContentScale, weight: .semibold))
            .foregroundStyle(Color.primary.opacity(0.85))
            .frame(width: BrowserChromeLayout.toolbarButtonDiameter(scale: toolbarScale), height: BrowserChromeLayout.toolbarButtonDiameter(scale: toolbarScale))
            .browserToolbarButtonGlass(tint: toolbarGlassTint)
            .browserToolbarButtonSlot(scale: toolbarScale)
            .contentShape(Rectangle())
    }

    var moreMenuPanel: some View {
        VStack(spacing: 0) {
            moreMenuActionRow(
                "settings",
                systemImage: "gearshape"
            ) {
                onOpenSettings?()
            }
            .accessibilityIdentifier("browser.moreMenu.settings")

            if toolbarVisibilityAction != nil {
                moreMenuActionRow(toolbarVisibilityTitleKey, systemImage: BrowserChromeSymbol.toolbarVisibility) {
                    performToolbarAction(.hideToolbar)
                }
            }

            if let tabManager, !tabManager.recentlyClosed.isEmpty {
                moreMenuDivider
                moreMenuActionRow(
                    "tab_restore_last",
                    systemImage: "arrow.uturn.backward",
                    isActive: true
                ) {
                    tabManager.restoreLastClosedTab()
                }
            }

            moreMenuDivider

            if viewModel.currentURL != nil {
                openPageMenu
            }

            pageToolsMenu

            addOnShortcuts

            moreMenuDivider
            moreMenuShortcutGrid

            if isFullscreen && !toolbarConfiguration.moreMenu.visibleActions.contains(.fullscreen) {
                moreMenuDivider
                moreMenuActionRow("exit_fullscreen", systemImage: toolbarSymbol(for: .fullscreen)) {
                    performToolbarAction(.fullscreen)
                }
                .accessibilityIdentifier("browser.moreMenu.fullscreen")
            }

            if isFullscreen || showsOnlyMore {
                moreMenuDivider
                hiddenToolbarAddressRow
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(maxWidth: toolbarConfiguration.moreMenu.layout.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: .browserExtensionActionsChanged)) { _ in
            extensionActionRevision &+= 1
        }
    }

    private var hiddenToolbarAddressRow: some View {
        let urlText = viewModel.currentURL?.absoluteString
        return HStack(spacing: 4) {
            Button { moreMenuPage = .siteInformation } label: {
                BrowserChromeSymbol.icon(isIncognito ? "eye.slash.fill" : BrowserToolbarAction.siteInformation.systemImage, size: 14)
                    .foregroundStyle(isIncognito ? Color.teal : Color.primary.opacity(0.72))
                    .frame(width: 44, height: 48).contentShape(Rectangle())
            }
            .disabled(!isToolbarActionEnabled(.siteInformation))
            .accessibilityLabel(LanguageManager.shared.localizedString("site_information"))
            .accessibilityIdentifier("browser.hiddenSiteInformation")
            Button { performMoreMenuAction { onEditAddress?() } } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(fullAddressDisplayText).font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                        if let urlText, !urlText.isEmpty {
                            Text(urlText).font(.system(size: 10)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "pencil").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                }.padding(.trailing, 8).frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
            }
            .disabled(onEditAddress == nil)
            .accessibilityLabel(LanguageManager.shared.localizedString("browser_edit_address"))
            .accessibilityValue(urlText ?? fullAddressDisplayText)
            .accessibilityHint(LanguageManager.shared.localizedString("accessibility_edit_address_hint"))
        }.buttonStyle(.plain)
    }

    private var pageToolsMenu: some View {
        Button {
            moreMenuPage = .pageTools
        } label: {
            moreMenuRowLabel(
                "browser_page_tools",
                systemImage: "wrench.and.screwdriver",
                showsDisclosure: true
            )
        }
        .disabled(viewModel.currentURL == nil)
        .opacity(viewModel.currentURL == nil ? 0.35 : 1)
        .buttonStyle(.plain)
        .accessibilityIdentifier("browser.moreMenu.pageTools")
    }

    private var pageToolsPanel: some View {
        VStack(spacing: 1) {
            Button { moreMenuPage = .main } label: {
                moreMenuRowLabel("browser_page_tools", systemImage: "chevron.left")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ToolText.text("browser_back"))
            .accessibilityIdentifier("browser.moreMenu.pageTools.back")

            moreMenuDivider
            moreMenuActionRow("web_translate", systemImage: "character.bubble", isEnabled: onTranslatePage != nil) { onTranslatePage?() }
                .accessibilityIdentifier("browser.moreMenu.translate")
            moreMenuActionRow("web_zoom", systemImage: "plus.magnifyingglass") { showZoomControls = true }
            if let tabManager {
                moreMenuActionRow("find_in_page", systemImage: "doc.text.magnifyingglass") { tabManager.startFindInPage() }
            }

            moreMenuDivider
            if viewModel.episodeList != nil {
                moreMenuActionRow("episodes", systemImage: "list.number", localizedTitle: ToolText.text("episodes")) { viewModel.showEpisodes = true }
            }
            moreMenuActionRow("resource_inspector_title", systemImage: "dot.radiowaves.left.and.right", isEnabled: onInspectResources != nil) { onInspectResources?() }
            moreMenuActionRow("web_pip", systemImage: webPiPRunning ? "pip.exit" : "pip.enter",
                              isEnabled: isToolbarActionEnabled(.webPiP), isActive: webPiPRunning,
                              localizedTitle: webPiPRunning ? ToolText.text("stop") + " · " + AppLocalization.string("web_pip") : nil) {
                onWebPiP?()
            }
            .accessibilityIdentifier("browser.moreMenu.webPiP")
            moreMenuActionRow("web_capture", systemImage: "camera.viewfinder", isEnabled: onCapturePage != nil) { onCapturePage?() }

            moreMenuDivider
            moreMenuActionRow("userscripts", systemImage: "puzzlepiece.extension", isEnabled: onShowExtensions != nil) { onShowExtensions?() }
                .accessibilityIdentifier("browser.extensions")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(width: 320)
        .fixedSize(horizontal: true, vertical: true)
    }

    private var readerCommandAvailable: Bool {
        onReadArticle != nil && viewModel.webView != nil
            && siteUserScripts.contains { $0.namespace == BuiltInUserScripts.readerNamespace }
    }

    private var activeWebExtensions: [WebExtensionRecord] {
        _ = extensionActionRevision
        return extensionService.webExtensions.filter { record in
            record.isEnabled && (!isIncognito || extensionService.webExtensionAllowsPrivateBrowsing(record))
        }
    }

    private func webExtensionActionItems(for extensions: [WebExtensionRecord]) -> [(record: WebExtensionRecord, action: WebExtensionActionPresentation?, fallback: (() -> Void)?)] {
        extensions.compactMap { record in
            let action = extensionService.webExtensionAction(for: record.id)
            let fallback: (() -> Void)?
            if action?.isEnabled == true {
                fallback = nil
            } else if let tabManager, extensionService.hasWebExtensionOptions(record.id) {
                fallback = { extensionService.openWebExtensionOptions(record.id, in: tabManager) }
            } else if isIncognito, let onShowExtensions, extensionService.webExtensionDeclaresOptions(record.id) {
                // In private tabs, options-only extensions such as Simple Gesture open the installed list.
                // https://microsoftedge.microsoft.com/addons/detail/simple-gesture/hfhdokhgdkcaebhjdblfgafnimchimkd
                fallback = onShowExtensions
            } else {
                fallback = nil
            }
            guard action != nil || fallback != nil else { return nil }
            return (record, action, fallback)
        }
    }

    private var siteUserScripts: [UserScriptRecord] {
        guard !isIncognito else { return [] }
        let running = Set(viewModel.userScriptMenuCommands.map(\.scriptID))
        return extensionService.userScripts.filter { script in
            guard script.isEnabled, script.allowsNormalTabs, script.hasResolvedRequirements else { return false }
            if running.contains(script.id) { return true }
            guard let url = viewModel.committedPageURL else { return false }
            return UserScriptURLMatcher.matches(url: url, patterns: script.matchPatterns)
                && !UserScriptURLMatcher.matches(url: url, patterns: script.excludePatterns ?? [])
        }
    }

    private func scriptsAndExtensionsPanel(showsBack: Bool) -> some View {
        let enabled = activeWebExtensions
        let scripts = siteUserScripts
        let grouped = Dictionary(grouping: viewModel.userScriptMenuCommands, by: \.scriptID)
        let availableWidth = viewModel.webView?.window?.bounds.width ?? 390
        let panelWidth = min(360, availableWidth - 22)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if showsBack {
                    Button { moreMenuPage = .main } label: {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ToolText.text("browser_back"))
                    .accessibilityIdentifier("browser.moreMenu.scriptsAndExtensions.back")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(LanguageManager.shared.localizedString("userscripts")).font(.headline)
                    if let host = viewModel.committedPageURL?.host {
                        Text(host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let onShowExtensions {
                    Button(AppLocalization.string("extension_manage")) { performAddonPanelAction(onShowExtensions) }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("browser.extensionGrid.manage")
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 4)

            Divider()
            if enabled.isEmpty && scripts.isEmpty {
                Text(LanguageManager.shared.localizedString(isIncognito ? "privacy_incognito" : "extensions_empty"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .padding(.horizontal, 14)
            } else {
                let contents = VStack(alignment: .leading, spacing: 11) {
                    if !enabled.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(LanguageManager.shared.localizedString("web_extensions"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            extensionGrid(enabled, width: panelWidth - 28)
                                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    if !scripts.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(LanguageManager.shared.localizedString("userscript_commands"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            VStack(spacing: 0) {
                                ForEach(scripts) { script in
                                    if script.id != scripts.first?.id { Divider().padding(.leading, 34) }
                                    scriptCommandGroup(script, commands: grouped[script.id] ?? [])
                                }
                            }
                            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                if !enabled.isEmpty || !scripts.isEmpty {
                    ViewThatFits(in: .vertical) {
                        contents.fixedSize(horizontal: false, vertical: true)
                        ScrollView { contents }
                    }
                    .frame(maxHeight: 455)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(width: panelWidth)
        .onReceive(NotificationCenter.default.publisher(for: .browserExtensionActionsChanged)) { _ in
            DispatchQueue.main.async { extensionActionRevision &+= 1 }
        }
    }

    private func scriptCommandGroup(_ script: UserScriptRecord, commands: [UserScriptMenuCommand]) -> some View {
        let expanded = expandedScriptGroups.contains(script.id)
        let nativeReader = script.namespace == BuiltInUserScripts.readerNamespace && readerCommandAvailable
        let commandCount = commands.count + (nativeReader ? 1 : 0)
        let name = BuiltInUserScripts.displayName(for: script)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if expanded { expandedScriptGroups.remove(script.id) }
                else { expandedScriptGroups.insert(script.id) }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.themePrimary)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.subheadline.weight(.semibold)).lineLimit(2)
                        if let version = script.version {
                            Text("v" + version)
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if commandCount > 0 {
                        Text(commandCount.formatted())
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(commandCount == 0)
            .accessibilityLabel(name)
            .accessibilityValue(commandCount.formatted())
            .accessibilityAddTraits(expanded ? .isSelected : [])
            .accessibilityIdentifier("browser.scriptGroup." + script.id.uuidString)
            if expanded && commandCount > 0 {
                Divider().padding(.leading, 34)
                VStack(spacing: 0) {
                    if nativeReader {
                        Button { performAddonPanelAction { onReadArticle?() } } label: {
                            Label(ToolText.text("reader_mode"), systemImage: "doc.text")
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 10)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("browser.reader-command")
                    }
                    ForEach(commands) { command in
                        Button {
                            if command.action == .closeNormalTabs {
                                performAddonPanelAction {
                                    pendingScriptClose = tabManager?.scriptCloseRequest(for: command, from: viewModel)
                                }
                            } else {
                                viewModel.executeUserScriptMenuCommand(command)
                            }
                        } label: {
                            Text(command.title)
                                .font(.subheadline)
                                .multilineTextAlignment(.leading)
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 10)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("browser.scriptCommand." + script.id.uuidString + "." + command.id)
                    }
                }
                .padding(.leading, 4)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.12)).frame(width: 1).accessibilityHidden(true)
                }
                .padding(.leading, 25)
            }
        }
    }

    private func performAddonPanelAction(_ action: @escaping () -> Void) {
        if moreMenuPage == .scriptsAndExtensions && showMoreMenu {
            performMoreMenuAction(action)
        } else {
            dismissExtensionGrid(perform: action)
        }
    }

    private func extensionGrid(_ records: [WebExtensionRecord], width: CGFloat) -> some View {
        _ = extensionActionRevision
        let hitSize = AppControlMetrics.minimumHitSize
        let spacing: CGFloat = 6
        let inset: CGFloat = 8
        let count = max(1, Int((width - 2 * inset + spacing) / (hitSize + spacing)))
        let columns = Array(repeating: GridItem(.fixed(hitSize), spacing: spacing), count: min(count, records.count))
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
            ForEach(records) { record in
                let action = extensionService.webExtensionAction(for: record.id)
                let hasOptions = tabManager != nil && extensionService.hasWebExtensionOptions(record.id)
                Button {
                    if let action, action.isEnabled {
                        if action.presentsPopup {
                            performAddonPanelAction {
                                extensionService.performWebExtensionAction(record.id, in: tabManager)
                            }
                        } else {
                            extensionService.performWebExtensionAction(record.id, in: tabManager)
                        }
                    } else {
                        performAddonPanelAction {
                            if let tabManager, extensionService.hasWebExtensionOptions(record.id) {
                                extensionService.openWebExtensionOptions(record.id, in: tabManager)
                            } else {
                                onShowExtensions?()
                            }
                        }
                    }
                } label: {
                    extensionActionIcon(action, packagedIcon: extensionService.installedWebExtensionIcon(record),
                                        size: 30, showsPlaceholderBackground: false)
                        .frame(width: hitSize, height: hitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(action?.isEnabled == false && !hasOptions)
                .opacity(action?.isEnabled == false && !hasOptions ? 0.38 : 1)
                .accessibilityLabel(action?.label ?? record.name)
                .accessibilityValue(action?.badgeText ?? "")
                .accessibilityIdentifier("browser.extensionGrid.item." + record.id.uuidString)
                .appContextMenu(isEnabled: hasExtensionMenu(record.id)) {
                    extensionContextMenu(id: record.id, perform: performAddonPanelAction)
                }
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dismissExtensionGrid(perform action: @escaping () -> Void) {
        pendingAuxiliaryAction = action
        showExtensionGrid = false
    }

    private func extensionActionIcon(_ action: WebExtensionActionPresentation?, packagedIcon: @autoclosure () -> UIImage? = nil, size: CGFloat,
                                     showsPlaceholderBackground: Bool = true) -> some View {
        ZStack(alignment: .topTrailing) {
            if let icon = action?.icon ?? packagedIcon() {
                Image(uiImage: icon).resizable().scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size / 4.5))
            } else {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: size * 0.65, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: size, height: size)
                    .background {
                        if showsPlaceholderBackground {
                            RoundedRectangle(cornerRadius: size / 4.5).fill(.quaternary)
                        }
                    }
            }
            if let action, !action.badgeText.isEmpty {
                Text(action.badgeText)
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(action.badgeTextColor.map(Color.init(uiColor:)) ?? .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 3)
                    .frame(minWidth: 11, minHeight: 11)
                    .background(.red, in: Capsule())
                    .offset(x: 5, y: -5)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var addOnShortcuts: some View {
        let scriptCount = siteUserScripts.count
        let enabled = activeWebExtensions
        let extensionActions = webExtensionActionItems(for: enabled)
        let canManageEnabledExtensions = onShowExtensions != nil && !enabled.isEmpty
        if scriptCount > 0 || !extensionActions.isEmpty || canManageEnabledExtensions {
            moreMenuDivider
            HStack(spacing: 4) {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        if scriptCount > 0 { scriptShortcut(count: scriptCount) }
                        ForEach(extensionActions, id: \.record.id) { item in
                            let isEnabled = item.action?.isEnabled == true || item.fallback != nil
                            Button {
                                if let action = item.action, action.isEnabled {
                                    if action.presentsPopup {
                                        performMoreMenuAction {
                                            extensionService.performWebExtensionAction(item.record.id, in: tabManager)
                                        }
                                    } else {
                                        extensionService.performWebExtensionAction(item.record.id, in: tabManager)
                                    }
                                } else if let fallback = item.fallback {
                                    performMoreMenuAction(fallback)
                                }
                            } label: {
                                extensionActionIcon(item.action, packagedIcon: extensionService.installedWebExtensionIcon(item.record), size: 18)
                                    .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!isEnabled)
                            .opacity(isEnabled ? 1 : 0.38)
                            .accessibilityLabel(item.action?.label ?? item.record.name)
                            .accessibilityIdentifier("browser.moreMenu.extensionAction." + item.record.id.uuidString)
                            .accessibilityValue(item.action?.badgeText ?? "")
                            .help(item.action?.label ?? item.record.name)
                            .appContextMenu(isEnabled: hasExtensionMenu(item.record.id)) {
                                extensionContextMenu(id: item.record.id, perform: performMoreMenuAction)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)

                if let onShowExtensions {
                    if scriptCount > 0 || !extensionActions.isEmpty { Divider().frame(height: 24) }
                    Button { performMoreMenuAction(onShowExtensions) } label: {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(AppLocalization.string("extension_manage"))
                    .accessibilityIdentifier("browser.moreMenu.manageExtensions")
                }
            }
            // Follow the measured panel width, including five columns and narrow windows.
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .padding(.horizontal, 6)
        }
    }

    private func scriptShortcut(count: Int) -> some View {
        Button {
            expandedScriptGroups.removeAll()
            moreMenuPage = .scriptsAndExtensions
        } label: {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.themePrimary)
                .frame(width: 18, height: 18)
                .background(Color.themePrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                .overlay(alignment: .topTrailing) {
                    Text(count.formatted())
                        .font(.system(size: 8, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 12, minHeight: 12)
                        .background(Color.themePrimary, in: Capsule())
                        .offset(x: 7, y: -6)
                }
                .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LanguageManager.shared.localizedString("userscripts"))
        .accessibilityValue(count.formatted())
        .accessibilityIdentifier("browser.moreMenu.scriptCommands")
    }

    private func hasExtensionMenu(_ id: UUID) -> Bool {
        (onReorderExtensions != nil && extensionService.webExtensions.count > 1)
            || (tabManager != nil && extensionService.hasWebExtensionOptions(id))
            || !extensionService.webExtensionCommands(for: id).isEmpty
    }

    @ViewBuilder
    private func extensionContextMenu(id: UUID, perform: @escaping (@escaping () -> Void) -> Void) -> some View {
        if let tabManager, extensionService.hasWebExtensionOptions(id) {
            Button {
                perform { extensionService.openWebExtensionOptions(id, in: tabManager) }
            } label: {
                Label(AppLocalization.string("settings"), systemImage: "gearshape")
            }
        }
        ForEach(extensionService.webExtensionCommands(for: id)) { command in
            Button(command.title) {
                perform { extensionService.performWebExtensionCommand(command.id, id: id) }
            }
        }
        if let onReorderExtensions, extensionService.webExtensions.count > 1 {
            Button {
                perform(onReorderExtensions)
            } label: {
                Label(ToolText.text("extensions_reorder"), systemImage: "line.3.horizontal")
            }
            .accessibilityIdentifier("browser.extensions.reorder")
        }
    }

    private var openPageMenu: some View {
        Button { moreMenuPage = .openPage } label: {
            moreMenuRowLabel("browser_open_page", systemImage: "safari", showsDisclosure: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("browser.moreMenu.openPage")
    }

    private var openPagePanel: some View {
        VStack(spacing: 1) {
            Button { moreMenuPage = .main } label: {
                moreMenuRowLabel("browser_open_page", systemImage: "chevron.left")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ToolText.text("browser_back"))
            .accessibilityIdentifier("browser.moreMenu.openPage.back")

            moreMenuDivider
            if UIDevice.current.userInterfaceIdiom == .pad, let tabManager, let id = tabManager.activeTab?.id {
                moreMenuActionRow("",
                    systemImage: "macwindow",
                    localizedTitle: FeatureText.text("Move tab to new window")
                ) {
                    if let configuration = BrowserWindowTransferService.shared.prepare(from: tabManager, tabID: id) {
                        openWindow(value: configuration)
                    }
                }
            }
            moreMenuActionRow("settings_default_browser", systemImage: "arrow.up.right.square",
                              localizedTitle: externalBrowser.isSouloDefault ? externalBrowser.openTitle : nil) {
                onOpenDefaultBrowser?()
            }
            .accessibilityLabel(externalBrowser.openTitle)
            .accessibilityIdentifier("browser.open-default-browser")

            if WebNavigationPolicyService.shared.canUseSafariCompatibilityMode(for: viewModel.currentURL) {
                moreMenuActionRow("safari_compatibility_mode", systemImage: "safari") {
                    onOpenSafariCompatibility?()
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(width: 320)
        .fixedSize(horizontal: true, vertical: true)
    }

    private var moreMenuShortcutGrid: some View {
        let menu = toolbarConfiguration.moreMenu
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: menu.layout.columns)
        return LazyVGrid(columns: columns, spacing: 2) {
            let actions = menu.panelActions
            ForEach(actions.indices, id: \.self) { index in
                let action = actions[index]
                if action == .none {
                    Color.clear.frame(height: BrowserMoreShortcutLabel.minimumHeight)
                        .allowsHitTesting(false).accessibilityHidden(true)
                } else {
                    moreMenuShortcut(action)
                }
            }
        }.padding(.horizontal, 2)
    }

    private func performMoreShortcut(_ action: BrowserToolbarAction) {
        guard moreMenuPage == .main else { return }
        switch action {
        case .reload, .back, .forward, .desktopMode, .darkMode, .blockImages, .keepScreenAwake, .videoTools:
            performToolbarAction(action)
        case .copyLink:
            performToolbarAction(action)
            copiedMoreMenuLink = true
        case .siteInformation:
            moreMenuPage = .siteInformation
        case .extensionGrid:
            moreMenuPage = .scriptsAndExtensions
        default:
            // Dismiss before presenting page actions, including the bookmark toast.
            performMoreMenuAction { performToolbarAction(action) }
        }
    }

    private func moreMenuShortcutDisplayTitle(for action: BrowserToolbarAction) -> String {
        switch action {
        case .copyLink where copiedMoreMenuLink: ToolText.text("toolbar_short_copied")
        case .fullscreen where isFullscreen: ToolText.text("toolbar_short_exit")
        case .bookmark where isBookmarked: ToolText.text("toolbar_short_saved")
        case .hideToolbar where showsOnlyMore: ToolText.text("toolbar_short_restoreToolbar")
        case .reload where viewModel.toolbarReloadWillStop: ToolText.text("toolbar_short_stop")
        default: action.compactTitle
        }
    }

    private var toolbarVisibilityTitleKey: String {
        showsOnlyMore ? "restore_browser_toolbar" : "hide_browser_toolbar"
    }

    private var toolbarVisibilityAction: (() -> Void)? {
        guard !isFullscreen else { return nil }
        return showsOnlyMore ? onRestoreToolbar : onHideToolbar
    }

    private func moreMenuShortcutTitle(for action: BrowserToolbarAction) -> String {
        switch action {
        case .bookmark where isBookmarked: FeatureText.text("Bookmarked")
        case .hideToolbar: LanguageManager.shared.localizedString(toolbarVisibilityTitleKey)
        case .fullscreen where isFullscreen: LanguageManager.shared.localizedString("exit_fullscreen")
        default: toolbarActionTitle(for: action)
        }
    }

    private func toolbarActionIsActive(_ action: BrowserToolbarAction) -> Bool {
        switch action {
        case .pageVideo: viewModel.hasToolbarVideo
        case .bookmark: isBookmarked
        case .fullscreen: isFullscreen
        case .desktopMode: tabManager?.isDesktopMode == true
        case .darkMode: webAppearance.forceDarkPages
        case .privateBrowsing: isIncognito
        default: switchState(for: action) == true
        }
    }

    private func moreMenuActionRow(
        _ titleKey: String,
        systemImage: String,
        isEnabled: Bool = true,
        isActive: Bool = false,
        activeColor: UIColor = AppTheme.uiAccent,
        localizedTitle: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            performMoreMenuAction(action)
        } label: {
            moreMenuRowLabel(
                titleKey,
                systemImage: systemImage,
                isActive: isActive,
                activeColor: activeColor,
                localizedTitle: localizedTitle
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
    }

    private func moreMenuRowLabel(
        _ titleKey: String,
        systemImage: String,
        showsDisclosure: Bool = false,
        isActive: Bool = false,
        activeColor: UIColor = AppTheme.uiAccent,
        localizedTitle: String? = nil
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(isActive ? Color(uiColor: activeColor) : Color.primary)
                .frame(width: 28, height: 28)

            Text(localizedTitle ?? LanguageManager.shared.localizedString(titleKey))
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if showsDisclosure {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 43)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func moreMenuShortcut(_ action: BrowserToolbarAction) -> some View {
        if action == .pageVideo && viewModel.hasToolbarVideo {
            let showMenu = {
                HapticsManager.selection()
                moreMenuPage = .pageVideo
            }
            moreMenuShortcutButton(action)
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in showMenu() })
                .accessibilityAction(named: Text(ToolText.text("video_tools")), showMenu)
        } else {
            moreMenuShortcutButton(action)
        }
    }

    private func moreMenuShortcutButton(_ action: BrowserToolbarAction) -> some View {
        let copied = action == .copyLink && copiedMoreMenuLink
        let enabled = isToolbarActionEnabled(action)
        let active = toolbarActionIsActive(action)
        let activeColor = action == .bookmark ? UIColor.systemOrange : AppTheme.uiAccent
        let status = copied ? ToolText.text("copied") : switchStatus(for: action)
        return Button { performMoreShortcut(action) } label: {
            BrowserMoreShortcutLabel(
                symbol: copied ? "checkmark" : toolbarSymbol(for: action),
                title: moreMenuShortcutDisplayTitle(for: action),
                tabCount: action == .tabs ? tabManager?.tabCount ?? 0 : nil,
                tint: active ? Color(uiColor: activeColor) : .primary)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.32)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(moreMenuShortcutTitle(for: action))
        .accessibilityValue(status ?? (active ? LanguageManager.shared.localizedString("accessibility_enabled") : ""))
        .accessibilityIdentifier("browser.moreMenu." + action.rawValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(action == .bookmark && isBookmarked ? .isSelected : [])
    }

    private var moreMenuDivider: some View {
        Divider()
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
    }

    private func presentMoreMenu(from slot: Int? = nil) {
        // The binding records intent, not proof UIKit put a menu on screen.
        // Re-check the existing anchor on each tap, without stacking menus.
        guard quickMenuAnchor == nil, !quickMenuPending else { return }
        moreMenuSlot = slot
        requestPanel(.more)
    }

    private func performMoreMenuAction(_ action: @escaping () -> Void) {
        guard showMoreMenu, pendingMoreMenuAction == nil else { return }
        pendingMoreMenuAction = action
        showMoreMenu = false
    }

    private func completeMoreMenuAction() {
        guard let action = pendingMoreMenuAction else { return }
        pendingMoreMenuAction = nil
        DispatchQueue.main.async(execute: action)
    }

    private func reportMoreMenuPresentationState() {
        onMoreMenuPresentationChange?(showMoreMenu || showPlatformMenu || siteInformationSource != nil
            || quickMenuAnchor != nil || showExtensionGrid || showZoomControls || showMediaRateControls)
    }

    private var mediaRatePanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button(ToolText.text("done")) { showMediaRateControls = false }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: AppControlMetrics.minimumHitSize)
                Spacer()
                Label(ToolText.text("web_media_speed"), systemImage: "speedometer")
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach([0.5, 1, 1.5, 2, 4, 8, 16], id: \.self) { rate in
                    Button { changeWebMediaRate(rate) } label: {
                        Text("\(rate.formatted())×")
                            .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                            .frame(maxWidth: .infinity, minHeight: AppControlMetrics.actionHeight)
                            .foregroundStyle(abs(webMediaRate - rate) < 0.001 ? Color.white : Color.primary)
                            .background(abs(webMediaRate - rate) < 0.001 ? Color.themePrimary : Color(uiColor: .tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .disabled(isChangingMediaRate)
                    .accessibilityAddTraits(abs(webMediaRate - rate) < 0.001 ? .isSelected : [])
                }
            }
        }
        .padding(20)
        .alert(ToolText.text("web_media_speed"), isPresented: Binding(
            get: { mediaRateMessage != nil }, set: { if !$0 { mediaRateMessage = nil } }
        )) {
            Button(ToolText.text("done")) { mediaRateMessage = nil }
        } message: { Text(mediaRateMessage ?? "") }
    }

    private func changeWebMediaRate(_ rate: Double) {
        guard !isChangingMediaRate, let web = viewModel.webView else { return }
        let url = web.url
        isChangingMediaRate = true
        Task { @MainActor in
            defer { isChangingMediaRate = false }
            do {
                let actual = try await WebMediaPlaybackBridge.setRate(rate, on: web)
                guard viewModel.webView === web, web.url == url else { return }
                webMediaRate = actual.first ?? rate
            } catch {
                guard viewModel.webView === web, web.url == url else { return }
                mediaRateMessage = error.localizedDescription
            }
        }
    }

    private var persistentZoomPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(
                    LanguageManager.shared.localizedString("web_zoom"),
                    systemImage: "plus.magnifyingglass"
                )
                .font(.headline)
                Spacer()
                Button {
                    showWebsiteZoomSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LanguageManager.shared.localizedString("web_zoom"))
                .accessibilityIdentifier("browser.zoom.settings")

                Button {
                    showZoomControls = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LanguageManager.shared.localizedString("done"))
            }

            HStack(spacing: 10) {
                zoomPanelButton(
                    systemImage: "minus",
                    accessibilityKey: "web_zoom_out",
                    enabled: viewModel.pageZoom > WebsiteZoomStore.supportedRange.lowerBound
                ) {
                    viewModel.decreasePageZoom()
                }

                Button {
                    viewModel.resetPageZoom()
                } label: {
                    Text("\(Int((viewModel.pageZoom * 100).rounded()))%")
                        .font(.system(.body, design: .rounded, weight: .semibold))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LanguageManager.shared.localizedString("web_zoom_reset"))
                .accessibilityValue("\(Int((viewModel.pageZoom * 100).rounded()))%")

                zoomPanelButton(
                    systemImage: "plus",
                    accessibilityKey: "web_zoom_in",
                    enabled: viewModel.pageZoom < WebsiteZoomStore.supportedRange.upperBound
                ) {
                    viewModel.increasePageZoom()
                }
            }
        }
        .padding(18)
        .frame(maxWidth: 420)
    }

    private func zoomPanelButton(
        systemImage: String,
        accessibilityKey: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard enabled else { return }
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 46, height: 44)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(LanguageManager.shared.localizedString(accessibilityKey))
    }

    // MARK: - Button

    @ViewBuilder
    private func toolbarAction(_ action: BrowserToolbarAction, slot: Int) -> some View {
        switch action {
        case .none:
            EmptyView()
        case .tabs:
            if let tabManager {
                toolbarPanelAnchor(for: action, at: .toolbarSlot(slot)) {
                    TabCountBadge(count: tabManager.tabCount, glassTint: toolbarGlassTint, scale: toolbarScale) {
                        guard quickMenuAnchor == nil, !quickMenuPending else { return }
                        handleTabTap(tabManager)
                    }
                }
            } else {
                btn(action.systemImage, labelKey: action.titleKey, enabled: false) {}
            }
        case .more:
            toolbarPanelAnchor(for: action, at: .toolbarSlot(slot)) { moreMenu(slot: slot) }
        default:
            toolbarPanelAnchor(for: action, at: .toolbarSlot(slot)) {
                btn(
                    toolbarSymbol(for: action),
                    labelKey: action.titleKey,
                    enabled: isToolbarActionEnabled(action),
                    allowsLongPress: true,
                    tint: toolbarTint(for: action),
                    showsTranslationActivity: action == .translate && viewModel.isTranslatingPage
                ) {
                    performToolbarAction(action, siteInformationSource: .toolbarSlot(slot))
                }
                .accessibilityLabel(toolbarActionTitle(for: action))
                .accessibilityValue(toolbarAccessibilityValue(for: action))
                .accessibilityIdentifier("browser.action." + action.rawValue)
            }
        }
    }

    // WebViewModel.reload() stops an in-flight load. Keep every entry point,
    // including an already open More panel, in sync with the action a tap takes.
    private func toolbarActionTitle(for action: BrowserToolbarAction) -> String {
        if action == .reload { return viewModel.toolbarReloadTitle }
        return action.localizedTitle
    }

    private func toolbarSymbol(for action: BrowserToolbarAction) -> String {
        switch action {
        case .reload: viewModel.toolbarReloadSymbol
        case .webPiP: webPiPRunning ? "pip.exit" : action.systemImage
        case .bookmark: isBookmarked ? "bookmark.fill" : "bookmark"
        case .fullscreen: isFullscreen ? "arrow.down.right.and.arrow.up.left" : action.systemImage
        case .desktopMode: action.systemImage
        case .darkMode: webAppearance.forceDarkPages ? "moon.fill" : "moon"
        default: switchState(for: action) == true ? action.systemImage + ".fill" : action.systemImage
        }
    }

    private func toolbarTint(for action: BrowserToolbarAction) -> Color? {
        switch action {
        case .pageVideo where viewModel.hasToolbarVideo: Color.themePrimary
        case .bookmark where isBookmarked: .orange
        case .darkMode where webAppearance.forceDarkPages: Color.themePrimary
        case .desktopMode where tabManager?.isDesktopMode == true: Color.themePrimary
        case .privateBrowsing where isIncognito: .teal
        default: switchState(for: action) == true ? Color.themePrimary : nil
        }
    }

    private func isToolbarActionEnabled(_ action: BrowserToolbarAction) -> Bool {
        if action.requiresPage && viewModel.currentURL == nil && !(action == .fullscreen && isFullscreen) { return false }
        return switch action {
        case .none: true
        case .home: onGoHome != nil
        case .newTab: onNewTab != nil
        case .platforms: platformPicker != nil
        case .siteInformation: viewModel.currentURL?.host != nil || onSetPrivateMode != nil || onPrivacySettings != nil
        case .tabs: tabManager != nil
        case .back: viewModel.canGoBack
        case .forward: viewModel.canGoForward
        case .share: onShare != nil
        case .bookmark: onBookmarkToggle != nil
        case .fullscreen: onToggleFullscreen != nil
        case .desktopMode: tabManager != nil
        case .settings: onOpenSettings != nil
        case .extensions: onShowExtensions != nil
        case .library: onShowLibrary != nil
        case .hideToolbar: toolbarVisibilityAction != nil
        case .screenshot: onCapturePage != nil
        case .webPiP: onWebPiP != nil && (webPiPRunning || viewModel.webView?.url != nil)
        case .pageVideo: viewModel.hasToolbarVideo
        case .translate: onTranslatePage != nil
        case .readerMode: readerCommandAvailable
        case .resources: onInspectResources != nil
        case .files, .books, .downloads, .history, .playbackHistory: onOpenLibrary != nil
        case .wifiTransfer: onWiFiTransfer != nil
        case .adBlock: onManageAdBlock != nil
        case .extensionGrid: BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled
        case .findInPage: tabManager != nil && viewModel.webView != nil
        case .pageZoom, .mediaSpeed: viewModel.webView != nil
        case .episodes: viewModel.episodeList != nil
        case .summarize: false
        case .safariCompatibility:
            onOpenSafariCompatibility != nil && WebNavigationPolicyService.shared.canUseSafariCompatibilityMode(for: viewModel.currentURL)
        case .openDefaultBrowser: onOpenDefaultBrowser != nil
        case .restoreTab: tabManager?.recentlyClosed.isEmpty == false
        case .privateBrowsing: onSetPrivateMode != nil
        case .editAddress: onEditAddress != nil
        default: true
        }
    }

    private var quickMenuPending: Bool {
        if case .quick = deferredPanel { return true }
        return false
    }

    private func performToolbarAction(_ action: BrowserToolbarAction, siteInformationSource: PanelAnchor? = nil) {
        guard quickMenuAnchor == nil, !quickMenuPending, isToolbarActionEnabled(action) else { return }
        switch action {
        case .none:
            break
        case .home:
            onGoHome?()
        case .newTab:
            onNewTab?()
        case .back:
            viewModel.goBack()
        case .forward:
            viewModel.goForward()
        case .tabs:
            guard let tabManager else { return }
            if siteInformationSource == nil { tabManager.showTabOverview = true }
            else { handleTabTap(tabManager) }
        case .platforms:
            presentPlatforms()
        case .siteInformation:
            if let siteInformationSource { presentSiteInformation(from: siteInformationSource) }
        case .more:
            break
        case .share:
            onShare?()
        case .bookmark:
            onBookmarkToggle?()
        case .copyLink:
            guard let url = viewModel.currentURL else { return }
            UIPasteboard.general.url = url
            NotificationCenter.default.post(name: .linkCopied, object: nil)
        case .fullscreen:
            onToggleFullscreen?()
        case .desktopMode:
            tabManager?.toggleDesktopMode()
        case .darkMode:
            webAppearance.toggleForceDarkPages()
            if let webView = viewModel.webView { webAppearance.apply(to: webView) }
        case .blockImages:
            // BrowserImagePolicy updates all registered tabs. Replaying a form
            // or interrupting media to replace an already rendered page is unsafe.
            blocksImages.toggle()
        case .keepScreenAwake:
            keepScreenAwake.toggle()
            VideoScreenAwakeService.shared.reloadUserPreference()
        case .pageVideo:
            viewModel.runToolbarVideoAction(.mini, videoID: viewModel.toolbarVideo?.id)
        case .videoTools:
            showsVideoTools.toggle()
        case .settings:
            onOpenSettings?()
        case .extensions:
            onShowExtensions?()
        case .library:
            onShowLibrary?()
        case .reload:
            viewModel.reload()
        case .hideToolbar:
            toolbarVisibilityAction?()
        case .screenshot:
            onCapturePage?()
        case .webPiP:
            onWebPiP?()
        case .translate:
            onTranslatePage?()
        case .readerMode:
            onReadArticle?()
        case .resources:
            onInspectResources?()
        case .files:
            onOpenLibrary?(.files)
        case .books:
            onOpenLibrary?(.files)
        case .downloads:
            onOpenLibrary?(.downloads)
        case .wifiTransfer:
            onWiFiTransfer?()
        case .adBlock:
            onManageAdBlock?()
        case .extensionGrid:
            presentExtensions()
        case .findInPage:
            tabManager?.startFindInPage()
        case .pageZoom:
            showZoomControls = true
        case .mediaSpeed:
            showMediaRateControls = true
        case .episodes:
            viewModel.showEpisodes = true
        case .summarize:
            break
        case .safariCompatibility:
            onOpenSafariCompatibility?()
        case .openDefaultBrowser:
            onOpenDefaultBrowser?()
        case .history:
            onOpenLibrary?(.history)
        case .playbackHistory:
            onOpenLibrary?(.playbackHistory)
        case .restoreTab:
            tabManager?.restoreLastClosedTab()
        case .privateBrowsing:
            onSetPrivateMode?(!isIncognito)
        case .editAddress:
            onEditAddress?()
        }
    }

    private func btn(
        _ icon: String,
        labelKey: String,
        enabled: Bool,
        allowsLongPress: Bool = false,
        tint: Color? = nil,
        showsTranslationActivity: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard enabled else { return }
            action()
        } label: {
            BrowserChromeSymbol.icon(icon, size: AppControlMetrics.iconSize * toolbarContentScale)
                .foregroundStyle(
                    !enabled ? Color.primary.opacity(0.35) :
                    tint ?? Color.primary.opacity(0.85)
                )
                .overlay {
                    if showsTranslationActivity, let progress = viewModel.pageTranslationProgress {
                        TranslationActivityRing(diameter: 27 * toolbarContentScale, progress: progress)
                    }
                }
                .frame(width: BrowserChromeLayout.toolbarButtonDiameter(scale: toolbarScale), height: BrowserChromeLayout.toolbarButtonDiameter(scale: toolbarScale))
                .browserToolbarButtonGlass(tint: toolbarGlassTint)
                .browserToolbarButtonSlot(scale: toolbarScale)
                .contentShape(Rectangle())
        }
        .disabled(!enabled && !allowsLongPress)
        .accessibilityLabel(LanguageManager.shared.localizedString(labelKey))
    }
}


private struct TranslationActivityRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let diameter: CGFloat
    let progress: Double

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color.themePrimary.opacity(0.24), lineWidth: 1.25)
            Circle().trim(from: 0, to: progress)
                .stroke(Color.themePrimary, style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: progress)
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
