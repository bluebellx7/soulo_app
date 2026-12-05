import SwiftUI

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
private struct MoreMenuDismissalObserver: UIViewControllerRepresentable {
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

struct WebViewToolbar: View {
    private enum MoreMenuPage { case main, siteInformation, pageTools, scriptsAndExtensions }

    @Environment(\.openWindow) private var openWindow
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ObservedObject var viewModel: WebViewModel
    @Binding var isBookmarked: Bool
    @ObservedObject private var webAppearance = WebAppearanceService.shared
    @ObservedObject private var toolbarConfiguration = BrowserToolbarConfigurationService.shared
    @ObservedObject private var extensionService = BrowserExtensionService.shared
    @ObservedObject private var externalBrowser = ExternalBrowserService.shared
    @AppStorage(AppConstants.StorageKeys.isIncognito) private var isIncognito = false
    @AppStorage(AppConstants.StorageKeys.selectedLanguage) private var appLanguage = AppConstants.preferredLanguageCode()
    @State private var showSiteInformation = false
    @State private var pendingSiteAction: (() -> Void)?
    @State private var showZoomControls = false
    @State private var showWebsiteZoomSettings = false
    @State private var showMediaRateControls = false
    @State private var isChangingMediaRate = false
    @State private var showMoreMenu = false
    @State private var showPlatformMenu = false
    @State private var showExtensionGrid = false
    @State private var expandedScriptGroups: Set<UUID> = []
    @State private var pendingAuxiliaryAction: (() -> Void)?
    @State private var presentPlatformsAfterKeyboard = false
    @State private var presentSiteInformationAfterKeyboard = false
    @State private var presentExtensionsAfterKeyboard = false
    @State private var moreMenuPage: MoreMenuPage = .main
    @State private var pendingMoreMenuAction: (() -> Void)?
    @State private var menuKeyboardVisible = false
    @State private var presentMenuAfterKeyboard = false
    @State private var extensionActionRevision = 0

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
    var onEditAddress: (() -> Void)?
    var onAddressTranslation: (() -> Void)?
    var onHideToolbar: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var isFullscreen: Bool = false
    var showsFullscreenExitHint: Bool = false
    var onToggleFullscreen: (() -> Void)?
    var onOpenSafariCompatibility: (() -> Void)?
    var onOpenDefaultBrowser: (() -> Void)?
    var onCapturePage: (() -> Void)?
    var onInspectResources: (() -> Void)?
    var onReadArticle: (() -> Void)?
    @State private var mediaRateMessage: String?
    @State private var pageAvailability = WebPageToolsAvailability()
    @State private var webMediaRate = 1.0
    var onTranslatePage: (() -> Void)?
    var onMoreMenuPresentationChange: ((Bool) -> Void)?
    var showsOnlyMore: Bool = false
    var onRestoreToolbar: (() -> Void)?
    var onFloatingMoreDragChanged: ((CGSize) -> Void)?
    var onFloatingMoreDragEnded: ((CGSize) -> Void)?

    var body: some View {
        toolbarWithPopovers
            // These sheets belong to the whole toolbar. A configured shortcut
            // must keep working after the More button is removed from its slots.
            .sheet(isPresented: $showZoomControls) {
                persistentZoomPanel
                    .sheet(isPresented: $showWebsiteZoomSettings) {
                        NavigationStack {
                            WebsiteZoomSettingsView()
                                .toolbar {
                                    ToolbarItem(placement: .confirmationAction) {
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
            .task(id: showMoreMenu || showMediaRateControls) { await updateVisiblePageTools() }
            .task(id: showMoreMenu) { externalBrowser.refreshDefaultStatus() }
            .onCompatibleChange(of: viewModel.currentURL) { _, _ in
                pageAvailability = .init(); webMediaRate = 1; showMediaRateControls = false
            }
            .onCompatibleChange(of: showMoreMenu) { _, _ in reportMoreMenuPresentationState() }
            .onCompatibleChange(of: showZoomControls) { _, _ in reportMoreMenuPresentationState() }
            .onCompatibleChange(of: showMediaRateControls) { _, _ in reportMoreMenuPresentationState() }
    }

    private var toolbarWithPopovers: some View {
        toolbarSurface
            .compatiblePopover(isPresented: Binding(
                get: { showPlatformMenu || showSiteInformation || showExtensionGrid },
                set: {
                    if !$0 { showPlatformMenu = false; showSiteInformation = false; showExtensionGrid = false }
                }
            ), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom, usesAppAppearance: true) {
                auxiliaryPopoverContent
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                menuKeyboardVisible = true
                // A script prompt can be presented from the panel itself.
                guard !viewModel.isPresentingJavaScriptDialog else { return }
                showMoreMenu = false; showPlatformMenu = false
                showSiteInformation = false; showExtensionGrid = false
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                menuKeyboardVisible = false
                if presentExtensionsAfterKeyboard {
                    presentExtensionsAfterKeyboard = false
                    DispatchQueue.main.async { showExtensionGrid = true }
                } else if presentSiteInformationAfterKeyboard {
                    presentSiteInformationAfterKeyboard = false
                    DispatchQueue.main.async { showSiteInformation = true }
                } else if presentPlatformsAfterKeyboard {
                    presentPlatformsAfterKeyboard = false
                    DispatchQueue.main.async { showPlatformMenu = true }
                } else if presentMenuAfterKeyboard {
                    presentMenuAfterKeyboard = false
                    presentMoreMenuOnStableAnchor()
                }
            }
            .onCompatibleChange(of: showPlatformMenu) { _, _ in reportMoreMenuPresentationState() }
            .onCompatibleChange(of: showSiteInformation) { _, _ in reportMoreMenuPresentationState() }
            .onCompatibleChange(of: showExtensionGrid) { _, _ in reportMoreMenuPresentationState() }
    }

    private var toolbarSurface: AnyView {
        if isFullscreen || showsOnlyMore { return moreMenu }
        if #available(iOS 26.0, *) {
            return AnyView(GlassEffectContainer(spacing: 4) { toolbarContent })
        }
        return AnyView(toolbarContent)
    }

    private var auxiliaryPopoverContent: AnyView {
        if showExtensionGrid {
            return AnyView(scriptsAndExtensionsPanel(showsBack: false)
                .background(MoreMenuDismissalObserver(onDismiss: completeAuxiliaryAction))
                .compatiblePopoverAdaptation()
                .compatiblePresentationBackground(.regularMaterial)
                .compatiblePresentationCornerRadius(26))
        }
        if showSiteInformation { return AnyView(siteInformationPanel) }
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

    private func presentSiteInformation() {
        presentExtensionsAfterKeyboard = false
        presentMenuAfterKeyboard = false; presentPlatformsAfterKeyboard = false
        if menuKeyboardVisible {
            presentSiteInformationAfterKeyboard = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } else { showSiteInformation = true }
    }

    private func presentPlatforms() {
        presentExtensionsAfterKeyboard = false
        presentSiteInformationAfterKeyboard = false
        presentMenuAfterKeyboard = false
        if menuKeyboardVisible {
            presentPlatformsAfterKeyboard = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } else { showPlatformMenu = true }
    }

    private func presentExtensions() {
        expandedScriptGroups.removeAll()
        presentSiteInformationAfterKeyboard = false; presentPlatformsAfterKeyboard = false; presentMenuAfterKeyboard = false
        if menuKeyboardVisible {
            presentExtensionsAfterKeyboard = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } else { showExtensionGrid = true }
    }

    private var toolbarContent: some View {
        HStack(spacing: 4) {
            if toolbarConfiguration.actions[0] != .none {
                toolbarAction(toolbarConfiguration.actions[0])
            }
            if toolbarConfiguration.actions[1] != .none {
                toolbarAction(toolbarConfiguration.actions[1])
            }

            addressControl

            if toolbarConfiguration.actions[2] != .none {
                toolbarAction(toolbarConfiguration.actions[2])
            }
            if toolbarConfiguration.actions[3] != .none {
                toolbarAction(toolbarConfiguration.actions[3])
            }
        }
        .padding(.horizontal, 10)
    }

    private var addressControl: some View {
        HStack(spacing: 0) {
            if toolbarConfiguration.leadingAction != .none {
                addressLeadingAction
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 0.5, height: 16)
                    .accessibilityHidden(true)
            }

            Button {
                HapticsManager.light()
                onEditAddress?()
            } label: {
                HStack(spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                        compactAddressText(maximumKeywordLength: 6)
                        compactAddressText(maximumKeywordLength: 4)
                        compactAddressText(maximumKeywordLength: 2)

                        Text(displayHost)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.9))

                    Spacer(minLength: 0)

                    if viewModel.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(Color.primary.opacity(0.75))
                    }
                }
                .padding(.leading, 7)
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, minHeight: BrowserChromeLayout.controlHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("browser.edit-address")
            .accessibilityLabel(LanguageManager.shared.localizedString("browser_edit_address"))
            .accessibilityValue(fullAddressDisplayText)
            .accessibilityHint(LanguageManager.shared.localizedString("accessibility_edit_address_hint"))

            if showsAddressTranslationAction {
                Button {
                    HapticsManager.light()
                    onAddressTranslation?()
                } label: {
                    Image(systemName: isAddressTranslationActive ? "character.bubble.fill" : "character.bubble")
                        .font(.system(size: 12, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(
                            isAddressTranslationActive
                                ? Color.themePrimary
                                : Color.primary.opacity(0.68)
                        )
                        .frame(width: 27, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onAddressTranslation == nil)
                .accessibilityLabel(
                    LanguageManager.shared.localizedString(
                        isAddressTranslationActive ? "web_translate_restore" : "web_translate"
                    )
                )
            }

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 0.5, height: 16)
                .accessibilityHidden(true)

            Button {
                guard viewModel.currentURL != nil else { return }
                HapticsManager.light()
                viewModel.reload()
            } label: {
                Image(systemName: viewModel.isLoading ? "xmark" : "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(viewModel.currentURL == nil ? 0.24 : 0.72))
                    .frame(width: 29, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.currentURL == nil)
            .accessibilityLabel(
                LanguageManager.shared.localizedString(
                    viewModel.isLoading ? "voice_stop" : "browser_reload"
                )
            )

            if toolbarConfiguration.addressAction != .none {
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 0.5, height: 16)
                    .accessibilityHidden(true)

                Button {
                    performToolbarAction(toolbarConfiguration.addressAction)
                } label: {
                    Image(systemName: toolbarSymbol(for: toolbarConfiguration.addressAction))
                        .font(.system(size: 12, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color.primary.opacity(0.68))
                        .frame(width: 27, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isToolbarActionEnabled(toolbarConfiguration.addressAction))
                .accessibilityLabel(
                    toolbarConfiguration.addressAction.localizedTitle
                )
            }
        }
        .frame(minWidth: 120, maxWidth: verticalSizeClass == .compact ? 420 : 190, minHeight: 32)
        .frame(minHeight: 40)
        .browserToolbarCapsuleGlass(tint: toolbarGlassTint)
        .layoutPriority(1)
    }

    private var addressLeadingAction: some View {
        let action = toolbarConfiguration.leadingAction
        let siteInfo = action == .siteInformation
        return Button {
            HapticsManager.light()
            performToolbarAction(action)
        } label: {
            Image(systemName: siteInfo
                ? (isIncognito ? "eye.slash.fill" : viewModel.currentURL?.scheme == "https" ? "lock.fill" : "globe")
                : toolbarSymbol(for: action))
                .font(.system(size: siteInfo ? 10 : 12, weight: .semibold))
                .foregroundStyle(siteInfo && isIncognito ? Color.teal.opacity(0.9) : Color.primary.opacity(isToolbarActionEnabled(action) ? 0.68 : 0.25))
                .frame(width: 27, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isToolbarActionEnabled(action))
        .accessibilityLabel(siteInfo && isIncognito ? LanguageManager.shared.localizedString("privacy_incognito") : action.localizedTitle)
        .accessibilityIdentifier(siteInfo ? "browser.siteInformation" : "browser.addressLeading." + action.rawValue)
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

    private var showsAddressTranslationAction: Bool {
        guard !toolbarConfiguration.actions.contains(.translate),
              toolbarConfiguration.leadingAction != .translate,
              toolbarConfiguration.addressAction != .translate,
              let url = viewModel.currentURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return false
        }
        return isAddressTranslationActive
            || WebPageLanguageMatcher.shouldOfferTranslation(
                pageIdentifier: viewModel.pageLanguageIdentifier,
                appIdentifier: appLanguage
            )
    }

    private func compactAddressText(maximumKeywordLength: Int) -> some View {
        Text(
            BrowserAddressDisplay.text(
                keyword: displayKeyword,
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
            onSetDesktopMode: { enabled in
                if let tabManager { tabManager.setDesktopModeEnabled(enabled, reload: false) }
                else { viewModel.setDesktopModeEnabled(enabled) }
            },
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
            }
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
        showSiteInformation = false
    }

    private func menuLabel(
        _ key: String,
        systemImage: String,
        isActive: Bool? = nil,
        activeColor: UIColor = AppTheme.uiAccent
    ) -> some View {
        Label {
            Text(key == "open_in_default_browser" ? externalBrowser.openTitle : LanguageManager.shared.localizedString(key))
                .foregroundStyle(.primary)
        } icon: {
            menuIcon(systemImage, isActive: isActive, activeColor: activeColor)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(
            isActive.map {
                LanguageManager.shared.localizedString(
                    $0 ? "accessibility_enabled" : "accessibility_disabled"
                )
            } ?? ""
        )
    }

    private func menuIcon(
        _ systemName: String,
        isActive: Bool?,
        activeColor: UIColor
    ) -> some View {
        Image(systemName: systemName)
            .foregroundStyle(isActive == true ? Color(uiColor: activeColor) : Color.primary)
    }

    private var moreMenuLauncher: AnyView {
        AnyView(
            Group {
                if isFullscreen {
                    fullscreenMoreButton
                } else if showsOnlyMore,
                   let onFloatingMoreDragChanged,
                   let onFloatingMoreDragEnded {
                    NativeMoreMenuButton(
                        accessibilityLabel: LanguageManager.shared.localizedString("show_more"),
                        onTap: presentMoreMenu,
                        onDragChanged: onFloatingMoreDragChanged,
                        onDragEnded: onFloatingMoreDragEnded
                    )
                    .frame(width: AppControlMetrics.iconDiameter, height: AppControlMetrics.iconDiameter)
                    .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
                    .contentShape(Circle())
                } else {
                    Button(action: presentMoreMenu) {
                        moreMenuLauncherLabel
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(LanguageManager.shared.localizedString("show_more"))
                }
            }
        )
    }

    private var fullscreenMoreButton: some View {
        Button(action: presentMoreMenu) {
            VStack(spacing: 5) {
                Capsule()
                    .fill(.white.opacity(showsFullscreenExitHint || showMoreMenu ? 0.94 : 0.72))
                    .frame(width: FullscreenHandleLayout.indicatorSize.width,
                           height: FullscreenHandleLayout.indicatorSize.height)

                if showsFullscreenExitHint {
                    Text(LanguageManager.shared.localizedString("fullscreen_exit_hint"))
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
            if FullscreenExitGesture.shouldExit(translation: value.translation) {
                onToggleFullscreen?()
            }
        })
        .accessibilityLabel(LanguageManager.shared.localizedString("show_more"))
        .accessibilityHint(LanguageManager.shared.localizedString("fullscreen_exit_hint"))
    }

    private var moreMenu: AnyView {
        AnyView(moreMenuLauncher
            .compatiblePopover(isPresented: $showMoreMenu, attachmentAnchor: .rect(.bounds),
                arrowEdge: .bottom,
                tracksSourceView: true, usesAppAppearance: true, usesSystemMaterial: true) {
                moreMenuPopoverContent
            }
            .accessibilityIdentifier(isFullscreen ? "fullscreen.handle" : "browser.more")
        )
    }

    private var moreMenuPopoverContent: AnyView {
        let panel: AnyView
        if moreMenuPage == .siteInformation {
            panel = AnyView(siteInformationPanel)
        } else if moreMenuPage == .scriptsAndExtensions {
            panel = AnyView(scriptsAndExtensionsPanel(showsBack: true))
        } else {
            let content = moreMenuPage == .pageTools ? AnyView(pageToolsPanel) : AnyView(moreMenuPanel)
            panel = AnyView(ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            })
        }
        // The UIKit popover draws the background for both the panel and its arrow.
        return AnyView(panel
            .background(MoreMenuDismissalObserver(onDismiss: completeMoreMenuAction)))
    }

    private func updateVisiblePageTools() async {
        guard showMoreMenu || showMediaRateControls else { return }
        // Poll only while a tool panel is visible, so late SPA/video content appears.
        while !Task.isCancelled {
            if let web = viewModel.webView {
                let url = web.url
                let result = await WebPageToolsAvailability.inspect(web)
                if !Task.isCancelled && viewModel.webView === web && web.url == url {
                    if pageAvailability != result { pageAvailability = result }
                    if webMediaRate != result.mediaRate { webMediaRate = result.mediaRate }
                }
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    private var moreMenuLauncherLabel: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: AppControlMetrics.iconSize, weight: .semibold))
            .foregroundStyle(Color.primary.opacity(0.85))
            .frame(width: AppControlMetrics.iconDiameter, height: AppControlMetrics.iconDiameter)
            .browserToolbarButtonGlass(tint: toolbarGlassTint)
            .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
            .contentShape(Circle())
    }

    var moreMenuPanel: some View {
        VStack(spacing: 0) {
            moreMenuActionRow(
                "settings",
                systemImage: "gearshape"
            ) {
                onOpenSettings?()
            }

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

            if isFullscreen && !toolbarConfiguration.moreActions.contains(.fullscreen) {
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
        .frame(width: 320)
        .fixedSize(horizontal: true, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: .browserExtensionActionsChanged)) { _ in
            extensionActionRevision &+= 1
        }
    }

    private var hiddenToolbarAddressRow: some View {
        let isSecurePage = viewModel.currentURL?.scheme == "https"
        let urlText = viewModel.currentURL?.absoluteString
        return HStack(spacing: 4) {
            Button { HapticsManager.light(); moreMenuPage = .siteInformation } label: {
                Image(systemName: isIncognito ? "eye.slash.fill" : isSecurePage ? "lock.fill" : "globe")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isIncognito ? Color.teal : Color.primary.opacity(0.72))
                    .frame(width: 44, height: 48).contentShape(Rectangle())
            }
            .disabled(viewModel.currentURL?.host == nil)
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
            moreMenuActionRow("ad_block_management", systemImage: "shield.lefthalf.filled", isEnabled: onManageAdBlock != nil) { onManageAdBlock?() }
                .accessibilityIdentifier("browser.ad-block-management")
            moreMenuActionRow("web_translate", systemImage: "character.bubble", isEnabled: onTranslatePage != nil) { onTranslatePage?() }
            moreMenuActionRow("web_zoom", systemImage: "plus.magnifyingglass") { showZoomControls = true }
            if let tabManager {
                moreMenuActionRow("find_in_page", systemImage: "doc.text.magnifyingglass") { tabManager.startFindInPage() }
            }

            moreMenuDivider
            if viewModel.episodeList != nil {
                moreMenuActionRow("episodes", systemImage: "list.number", localizedTitle: ToolText.text("episodes")) { viewModel.showEpisodes = true }
            }
            if pageAvailability.shouldShowMediaRate(for: viewModel.currentURL) {
                let rateTitle = ToolText.text("web_media_speed") + (pageAvailability.mediaCount > 0 ? " · " + webMediaRate.formatted() + "×" : "")
                moreMenuActionRow("web_media_speed", systemImage: "speedometer", localizedTitle: rateTitle) { showMediaRateControls = true }
                    .accessibilityIdentifier("browser.media-speed")
            }
            moreMenuActionRow("resource_inspector_title", systemImage: "dot.radiowaves.left.and.right", isEnabled: onInspectResources != nil) { onInspectResources?() }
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

    private var webExtensionActionItems: [(record: WebExtensionRecord, action: WebExtensionActionPresentation?, fallback: (() -> Void)?)] {
        activeWebExtensions.compactMap { record in
            let action = extensionService.webExtensionAction(for: record.id)
            let fallback: (() -> Void)?
            if let tabManager, extensionService.hasWebExtensionOptions(record.id) {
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
                            viewModel.executeUserScriptMenuCommand(command)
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
                    performAddonPanelAction {
                        if let action, action.isEnabled {
                            extensionService.performWebExtensionAction(record.id, in: tabManager)
                        } else if let tabManager, extensionService.hasWebExtensionOptions(record.id) {
                            extensionService.openWebExtensionOptions(record.id, in: tabManager)
                        } else {
                            onShowExtensions?()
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
                .contextMenu {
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

    private func extensionActionIcon(_ action: WebExtensionActionPresentation?, packagedIcon: UIImage? = nil, size: CGFloat,
                                     showsPlaceholderBackground: Bool = true) -> some View {
        ZStack(alignment: .topTrailing) {
            if let icon = action?.icon ?? packagedIcon {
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
        let extensionActions = webExtensionActionItems
        let canManageEnabledExtensions = onShowExtensions != nil && !activeWebExtensions.isEmpty
        if scriptCount > 0 || !extensionActions.isEmpty || canManageEnabledExtensions {
            moreMenuDivider
            HStack(spacing: 4) {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        if scriptCount > 0 { scriptShortcut(count: scriptCount) }
                        ForEach(extensionActions, id: \.record.id) { item in
                            let isEnabled = item.action?.isEnabled == true || item.fallback != nil
                            Button {
                                if item.action?.isEnabled == true {
                                    performWebExtensionAction(item.record.id)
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
                            .contextMenu {
                                extensionContextMenu(id: item.record.id, perform: performMoreMenuAction)
                            }
                        }
                    }
                    .padding(.leading, 4)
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
            .frame(width: 288, height: 48)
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
        Menu {
            if UIDevice.current.userInterfaceIdiom == .pad, let tabManager, let id = tabManager.activeTab?.id {
                Button(FeatureText.text("Move tab to new window")) {
                    performMoreMenuAction {
                        if let configuration = BrowserWindowTransferService.shared.prepare(from: tabManager, tabID: id) {
                            openWindow(value: configuration)
                        }
                    }
                }
            }
            Button {
                performMoreMenuAction {
                    onOpenDefaultBrowser?()
                }
            } label: {
                menuLabel("open_in_default_browser", systemImage: "arrow.up.right.square")
            }

            if WebNavigationPolicyService.shared.canUseSafariCompatibilityMode(
                for: viewModel.currentURL
            ) {
                Button {
                    performMoreMenuAction {
                        onOpenSafariCompatibility?()
                    }
                } label: {
                    menuLabel("safari_compatibility_mode", systemImage: "safari")
                }
            }
        } label: {
            moreMenuRowLabel(
                "browser_open_page",
                systemImage: "safari",
                showsDisclosure: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("browser.moreMenu.openPage")
    }

    private var moreMenuShortcutGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 4), spacing: 2) {
            ForEach(Array(toolbarConfiguration.moreActions.enumerated()).filter { $0.element != .none }, id: \.offset) { _, action in
                moreMenuShortcut(
                    action.titleKey,
                    systemImage: toolbarSymbol(for: action),
                    isEnabled: isToolbarActionEnabled(action),
                    isActive: toolbarActionIsActive(action),
                    activeColor: action == .bookmark ? .systemOrange : AppTheme.uiAccent,
                    localizedTitle: moreMenuShortcutTitle(for: action),
                    displayTitle: action == .fullscreen && isFullscreen
                        ? LanguageManager.shared.localizedString("exit_fullscreen_short") : nil
                ) { performToolbarAction(action) }
                .accessibilityIdentifier("browser.moreMenu." + action.rawValue)
                .accessibilityAddTraits(.isButton)
            }
        }.padding(.horizontal, 2)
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
        case .hideToolbar: LanguageManager.shared.localizedString(toolbarVisibilityTitleKey)
        case .fullscreen where isFullscreen: LanguageManager.shared.localizedString("exit_fullscreen")
        default: action.localizedTitle
        }
    }

    private func toolbarActionIsActive(_ action: BrowserToolbarAction) -> Bool {
        switch action {
        case .bookmark: isBookmarked
        case .fullscreen: isFullscreen
        case .desktopMode: tabManager?.isDesktopMode == true
        case .darkMode: webAppearance.forceDarkPages
        case .privateBrowsing: isIncognito
        default: false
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

    private func moreMenuShortcut(
        _ titleKey: String,
        systemImage: String,
        isEnabled: Bool = true,
        isActive: Bool = false,
        activeColor: UIColor = AppTheme.uiAccent,
        localizedTitle: String? = nil,
        displayTitle: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let title = localizedTitle ?? LanguageManager.shared.localizedString(titleKey)
        return Button {
            performMoreMenuAction(action)
        } label: {
            BrowserMoreShortcutLabel(symbol: systemImage, title: displayTitle ?? title,
                tabCount: titleKey == "browser_tabs" ? tabManager?.tabCount ?? 0 : nil,
                tint: isActive ? Color(uiColor: activeColor) : .primary)
                .frame(width: 74)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.32)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(
            isActive
                ? LanguageManager.shared.localizedString("accessibility_enabled")
                : ""
        )
    }

    private var moreMenuDivider: some View {
        Divider()
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
    }

    private func presentMoreMenu() {
        presentSiteInformationAfterKeyboard = false
        presentPlatformsAfterKeyboard = false
        presentExtensionsAfterKeyboard = false
        HapticsManager.light()
        if menuKeyboardVisible {
            presentMenuAfterKeyboard = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } else {
            presentMoreMenuOnStableAnchor()
        }
    }

    private func presentMoreMenuOnStableAnchor() {
        guard pendingMoreMenuAction == nil else { return }
        // The UIKit presenter tracks its source view through keyboard layout
        // changes. Replacing the anchor can leave two presenters on one binding.
        moreMenuPage = .main
        showMoreMenu = true
    }

    private func performMoreMenuAction(_ action: @escaping () -> Void) {
        pendingMoreMenuAction = action
        showMoreMenu = false
    }

    private func completeMoreMenuAction() {
        guard let action = pendingMoreMenuAction else { return }
        pendingMoreMenuAction = nil
        DispatchQueue.main.async(execute: action)
    }

    private func performWebExtensionAction(_ id: UUID) {
        showMoreMenu = false
        // Let the native More popover finish dismissing before an extension presents its popup.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            extensionService.performWebExtensionAction(id, in: tabManager)
        }
    }

    private func reportMoreMenuPresentationState() {
        onMoreMenuPresentationChange?(showMoreMenu || showPlatformMenu || showSiteInformation
            || showExtensionGrid || showZoomControls || showMediaRateControls)
    }

    private var mediaRatePanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label(ToolText.text("web_media_speed"), systemImage: "speedometer")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                Button(ToolText.text("done")) { showMediaRateControls = false }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: AppControlMetrics.minimumHitSize)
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
                    enabled: viewModel.pageZoom > 0.5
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
                    enabled: viewModel.pageZoom < 2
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
    private func toolbarAction(_ action: BrowserToolbarAction) -> some View {
        switch action {
        case .none:
            EmptyView()
        case .tabs:
            if let tabManager {
                TabCountBadge(count: tabManager.tabCount, glassTint: toolbarGlassTint) {
                    HapticsManager.light()
                    tabManager.refreshSnapshotsForSwitcher()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                        tabManager.showTabOverview = true
                    }
                }
            } else {
                btn(action.systemImage, labelKey: action.titleKey, enabled: false) {}
            }
        case .more:
            moreMenu
        default:
            btn(
                toolbarSymbol(for: action),
                labelKey: action.titleKey,
                enabled: isToolbarActionEnabled(action),
                tint: toolbarTint(for: action)
            ) {
                performToolbarAction(action)
            }
            .accessibilityLabel(action.localizedTitle)
            .accessibilityIdentifier("browser.action." + action.rawValue)
        }
    }

    private func toolbarSymbol(for action: BrowserToolbarAction) -> String {
        switch action {
        case .bookmark: isBookmarked ? "bookmark.fill" : "bookmark"
        case .fullscreen: isFullscreen ? "arrow.down.right.and.arrow.up.left" : action.systemImage
        case .desktopMode: action.systemImage
        case .darkMode: webAppearance.forceDarkPages ? "moon.fill" : "moon"
        default: action.systemImage
        }
    }

    private func toolbarTint(for action: BrowserToolbarAction) -> Color? {
        switch action {
        case .bookmark where isBookmarked: .orange
        case .darkMode where webAppearance.forceDarkPages: Color.themePrimary
        case .desktopMode where tabManager?.isDesktopMode == true: Color.themePrimary
        case .privateBrowsing where isIncognito: .teal
        default: nil
        }
    }

    private func isToolbarActionEnabled(_ action: BrowserToolbarAction) -> Bool {
        if action.requiresPage && viewModel.currentURL == nil && !(action == .fullscreen && isFullscreen) { return false }
        return switch action {
        case .none: true
        case .home: onGoHome != nil
        case .newTab: onNewTab != nil
        case .platforms: platformPicker != nil
        case .siteInformation: viewModel.currentURL?.host != nil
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

    private func performToolbarAction(_ action: BrowserToolbarAction) {
        guard isToolbarActionEnabled(action) else { return }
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
            tabManager.refreshSnapshotsForSwitcher()
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) { tabManager.showTabOverview = true }
        case .platforms:
            presentPlatforms()
        case .siteInformation:
            presentSiteInformation()
        case .more:
            break
        case .share:
            onShare?()
        case .bookmark:
            onBookmarkToggle?()
        case .copyLink:
            guard let url = viewModel.currentURL else { return }
            UIPasteboard.general.url = url
            HapticsManager.success()
            NotificationCenter.default.post(name: .linkCopied, object: nil)
        case .fullscreen:
            onToggleFullscreen?()
        case .desktopMode:
            tabManager?.toggleDesktopMode()
        case .darkMode:
            webAppearance.toggleForceDarkPages()
            if let webView = viewModel.webView { webAppearance.apply(to: webView) }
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
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard enabled else { return }
            HapticsManager.light()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: AppControlMetrics.iconSize, weight: .semibold))
                .foregroundStyle(
                    !enabled ? Color.primary.opacity(0.35) :
                    tint ?? Color.primary.opacity(0.85)
                )
                .frame(width: AppControlMetrics.iconDiameter, height: AppControlMetrics.iconDiameter)
                .contentShape(Circle())
                .browserToolbarButtonGlass(tint: toolbarGlassTint)
                .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
        }
        .disabled(!enabled)
        .accessibilityLabel(LanguageManager.shared.localizedString(labelKey))
    }
}
