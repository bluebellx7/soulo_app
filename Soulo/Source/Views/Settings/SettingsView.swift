import SwiftUI
import CoreData
import PhotosUI
import StoreKit

struct SettingsView: View {
    var allowsPullToDismiss = false
    @State private var activeSearch: UUID?
    private let neutralIconColor = Color(uiColor: .secondaryLabel)
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @EnvironmentObject var languageManager: LanguageManager
    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var searchVM: SearchViewModel
    @Environment(\.managedObjectContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var settingsQuery = ""
    @State private var settingsPath = NavigationPath()
    @State private var purchaseRecord = SouloPurchaseRecord.loading
    @AppStorage(BrowserLinkOpeningMode.preferenceKey) private var linkOpeningMode = BrowserLinkOpeningMode.defaultMode
    @ObservedObject private var marketSubmissions = CustomMarketSubmissionLinkStore.shared
    @State private var quickClearNotice: String?

    private var appVersion: String {
        let version = AppConstants.appVersion
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private var currentLanguageName: String {
        LanguageManager.shared.currentLanguageName
    }

    var body: some View {
        NavigationStack(path: $settingsPath) {
            ZStack {
                Color.themeGroupedBg.ignoresSafeArea()

                List {
                    if isSearchingSettings {
                        let matches = searchEntries
                        let showsCleanup = showsQuickClearSearchResult
                        if matches.isEmpty && !showsCleanup {
                            CompatibleUnavailableView(LanguageManager.shared.localizedString("no_results"), systemImage: "magnifyingglass")
                        } else {
                            Section {
                                ForEach(matches) { entry in
                                    if entry.destination == .defaultBrowser {
                                        Button { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } } label: {
                                            SettingsActionLabel(icon: entry.icon, color: neutralIconColor, title: settingsTitle(entry.key))
                                        }.buttonStyle(.plain).accessibilityIdentifier("settings.defaultBrowser")
                                    } else {
                                        NavigationLink(value: entry.destination) {
                                            SettingsNavigationLabel(icon: entry.icon, color: neutralIconColor, title: settingsTitle(entry.key))
                                        }.accessibilityIdentifier("settings." + entry.linkID)
                                    }
                                }
                                if showsCleanup { quickClearButton }
                            }
                        }
                    } else {
                        if let entry = membershipEntry {
                            Section {
                                settingsLink(entry.destination, title: AppLocalization.string(entry.key),
                                             icon: entry.icon, id: entry.linkID)
                            }
                        }
                        Section {
                            AppAppearanceSettingsRow()
                            settingsLink(.wallpaper, title: LText("settings_wallpaper"), icon: "photo", id: "wallpaper")
                            NavigationLink(value: Destination.language) {
                                HStack(spacing: 12) {
                                    SettingsNavigationLabel(icon: "globe", color: neutralIconColor, title: LanguageManager.shared.localizedString("settings_language"))
                                    Text(currentLanguageName).foregroundStyle(.secondary).font(.subheadline)
                                }
                            }.accessibilityIdentifier("settings.language")
                            settingsLink(.toolbar, title: ToolText.text("toolbar_settings"), icon: "slider.horizontal.3", id: "toolbar",
                                description: BrowserToolbarSettingsView.Section.allCases.map(\.title).joined(separator: " · "))
                            settingsLink(.customization, title: CustomizationText.text("title"), icon: "square.grid.2x2",
                                         id: "customization", description: marketSubmissions.returnedSummary)
                        } header: {
                            SectionHeader(title: ToolText.text("settings_personalization"))
                                .background {
                                    if allowsPullToDismiss {
                                        SettingsPullToDismiss { dismiss() }
                                    }
                                }
                        }

                        Section {
                            settingsLink(.platforms, title: LanguageManager.shared.localizedString("platform_management"), icon: "square.grid.2x2", id: "platforms")
                            settingsLink(.browsingDisplay, title: ToolText.text("browsing_display_settings"), icon: "rectangle.topthird.inset.filled", id: "browsingDisplay",
                                description: LanguageManager.shared.localizedString("browser_link_opening") + " · "
                                    + LanguageManager.shared.localizedString(linkOpeningMode.titleKey))
                            settingsLink(.video, title: ToolText.text("video_settings"), icon: "play.rectangle", id: "video")
                            settingsLink(.interaction, title: ToolText.text("gestures_shortcuts_settings"), icon: "hand.draw", id: "interaction")
                            settingsLink(.adBlock, title: ToolText.text("settings_ads_and_privacy"), icon: "shield.lefthalf.filled", id: "protection")
                            settingsLink(.extensions, title: LanguageManager.shared.localizedString("userscripts"), icon: "puzzlepiece.extension", id: "extensions")
                        } header: { SectionHeader(title: LanguageManager.shared.localizedString("browsing")) }

                        Section {
                            settingsLink(.backups, title: ToolText.text("settings_sync_backup"), icon: "icloud", id: "backups")
                            settingsLink(.storage, title: FeatureText.text("Storage"), icon: "internaldrive", id: "storage")
                            quickClearButton
                        } header: { SectionHeader(title: ToolText.text("settings_data")) }

                        Section {
                            settingsLink(.version, title: ToolText.text("about_feedback_settings"), icon: "info.circle", id: "version")
                            settingsLink(.telegram, title: TelegramFeedbackView.title, icon: "bubble.left.and.bubble.right", id: "telegram")
                        } header: {
                            SectionHeader(title: LanguageManager.shared.localizedString("settings_section_support"))
                        } footer: {
                            Text("Soulo \(appVersion)").font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 8)
                                .accessibilityIdentifier("settings.footer.version")
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(LanguageManager.shared.localizedString("settings_title"))
            .navigationBarTitleDisplayMode(.inline)
            .alert(ToolText.text("storage_quick_clear"), isPresented: Binding(
                get: { quickClearNotice != nil }, set: { if !$0 { quickClearNotice = nil } }
            )) {
                Button(ToolText.text("done")) { quickClearNotice = nil }
            } message: { Text(quickClearNotice ?? "") }
            .background { SettingsSearchActivity() }
            .searchable(text: $settingsQuery, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: LanguageManager.shared.localizedString("search"))
            .task { await StorageQuickCleanupService.shared.refreshSize() }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                let record = await SouloPurchaseRecord.read()
                guard !Task.isCancelled else { return }
                purchaseRecord = record
            }
            .navigationDestination(for: Destination.self) { [tabManager, searchVM, dismiss, appVersion] destination in
                SettingsDestinationView(destination: destination, tabManager: tabManager,
                    searchVM: searchVM, dismiss: dismiss, appVersion: appVersion)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(uiImage: SettingsNavigationAppearance.placeholder).renderingMode(.original)
                            .background { SettingsNavigationAnchor() }
                    }
                    .tint(Color(uiColor: .label))
                    .accessibilityLabel(LanguageManager.shared.localizedString("done"))
                    .accessibilityIdentifier("settings.close")
                }
            }
            .background {
                SettingsNavigationAppearance(showsBack: !settingsPath.isEmpty, searchActive: activeSearch != nil, permitsAnimation: !reduceMotion)
                    .frame(width: 0, height: 0)
            }
            .task(id: scenePhase) {
                if scenePhase == .active {
                    await marketSubmissions.refreshReviewState(for: .shared)
                }
            }
            // Appearance controlled by UIKit via ThemeManager.applyAppearance()
        }
        .environment(\.settingsSearchOwner, $activeSearch)
        .onCompatibleChange(of: settingsPath.count) { _, _ in activeSearch = nil }
    }

    private func settingsLink(_ destination: Destination, title: String, icon: String, id: String, description: String? = nil) -> some View {
        NavigationLink(value: destination) {
            if let description {
                SettingsDescriptionLabel(icon: icon, color: neutralIconColor, title: title, description: description)
            } else {
                SettingsNavigationLabel(icon: icon, color: neutralIconColor, title: title)
            }
        }.accessibilityIdentifier("settings." + id)
    }

    private struct SearchEntry: Identifiable {
        let destination: Destination
        let key: String
        let icon: String
        var id: Destination { destination }
        var linkID: String {
            if case .membership = destination { return "membership" }
            return String(describing: destination)
        }
    }
    private var membershipEntry: SearchEntry? {
        guard case .verified(let date) = purchaseRecord else { return nil }
        return SearchEntry(destination: .membership(date), key: "app_benefits", icon: SettingsSouloLogo.assetName)
    }
    private static let searchableEntries: [SearchEntry] = [
        .init(destination: .appearance, key: "settings_appearance", icon: "circle.lefthalf.filled"),
        .init(destination: .defaultBrowser, key: "settings_default_browser", icon: "globe"),
        .init(destination: .platforms, key: "platform_management", icon: "square.grid.2x2.fill"),
        .init(destination: .language, key: "settings_language", icon: "globe"),
        .init(destination: .wallpaper, key: "settings_wallpaper", icon: "photo"),
        .init(destination: .webAppearance, key: "web_appearance", icon: "circle.lefthalf.filled"),
        .init(destination: .translation, key: "web_translate_preferences", icon: "character.book.closed"),
        .init(destination: .video, key: "video_settings", icon: "play.rectangle"),
        .init(destination: .interaction, key: "gestures_shortcuts_settings", icon: "hand.draw"),
        .init(destination: .shake, key: "shake_action", icon: "iphone.radiowaves.left.and.right"),
        .init(destination: .gestures, key: "gesture_settings_title", icon: "hand.draw"),
        .init(destination: .feedbackPreferences, key: "feedback_settings", icon: "speaker.wave.2"),
        .init(destination: .websiteZoom, key: "page_zoom", icon: "text.magnifyingglass"),
        .init(destination: .toolbar, key: "toolbar_settings", icon: "slider.horizontal.3"),
        .init(destination: .appIcon, key: "customization_icon", icon: "app.badge"),
        .init(destination: .customization, key: "customization_title", icon: "square.grid.2x2"),
        .init(destination: .homeDisplay, key: "home_toolbar_visibility_page", icon: "eye"),
        .init(destination: .browsingDisplay, key: "browsing_display_settings", icon: "rectangle.topthird.inset.filled"),
        .init(destination: .homeToolbar, key: "home_toolbar_customize", icon: "rectangle.split.2x2"),
        .init(destination: .adBlock, key: "settings_ads_and_privacy", icon: "shield.lefthalf.filled"),
        .init(destination: .privacy, key: "clipboard_prompt", icon: "doc.on.clipboard"),
        .init(destination: .extensions, key: "userscripts", icon: "puzzlepiece.extension"),
        .init(destination: .backups, key: "settings_sync_backup", icon: "icloud"),
        .init(destination: .quickActions, key: "app_icon_shortcuts", icon: "hand.tap"),
        .init(destination: .version, key: "about_feedback_settings", icon: "info.circle.fill"),
        .init(destination: .telegram, key: "feedback_groups", icon: "bubble.left.and.bubble.right"),
        .init(destination: .storage, key: "Storage", icon: "internaldrive")
    ]
    private var isSearchingSettings: Bool { !settingsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var showsQuickClearSearchResult: Bool {
        isSearchingSettings && matchesSettings(["Storage", "storage_quick_clear", "privacy_clear_cache"])
    }
    private var quickClearButton: some View {
        SettingsQuickClearRow(tabManager: tabManager, quickClearNotice: $quickClearNotice)
    }

    private var searchEntries: [SearchEntry] {
        var entries = Self.searchableEntries
        if let entry = membershipEntry { entries.insert(entry, at: 0) }
        return entries.filter { entry in
            let aliases: [String]
            switch entry.destination {
            case .membership: aliases = ["member_lifetime", "member_purchased", "member_days", "member_benefits"]
            case .appearance: aliases = ["dynamic_theme", "settings_section_appearance", "theme_system", "theme_light", "theme_dark"]
            case .wallpaper: aliases = ["appearance_home_settings"]
            case .platforms: aliases = ["settings_platforms", "show_platform_bar", "auto_hide_platform_bar", "home_quick_search"]
            case .adBlock: aliases = ["ad_block_management", "settings_privacy"]
            case .privacy: aliases = ["clipboard_detected", "paste_from_clipboard", "privacy_blur", "privacy_diagnostics"]
            case .storage: aliases = ["privacy_section_data", "privacy_clear_cache", "privacy_clear_history", "privacy_clear_bookmarks", "privacy_clear_browsing_on_exit"]
            case .gestures: aliases = ["gesture_title"]
            case .translation: aliases = ["web_translate", "web_translate_site", "web_translate_language", "web_translate_google"]
            case .interaction: aliases = ["gestures_feedback_settings"]
            case .toolbar: aliases = ["toolbar_customize", "toolbar_more_panel", "home_toolbar_browser_tools"]
            case .feedbackPreferences: aliases = ["gesture_haptics", "gesture_sound"]
            case .homeDisplay: aliases = ["home_screen", "home_display_settings", "edit_title", "edit_subtitle", "show_bookmarks_home", "show_recent_searches_home", "live_activity"]
            case .browsingDisplay: aliases = ["browsing_display_settings_legacy", "browser_pull_down", "browser_pull_refresh", "browser_pull_force_refresh", "tab_page_cache", "browser_image_free", "screen_keep_awake", "browsing_startup_tabs", "browser_link_opening", "context_show_previews", "popup_open_current_tab", "tab_open_new", "browsing_interface", "browsing_web_display", "restore_last_page_on_launch", "extend_page_background", "page_background_gradient", "freeze_page_background_on_scroll"]
            case .backups: aliases = ["settings_backups", "icloud_settings_sync", "icloud_bookmark_sync", "manual_settings_backups", "recovery_settings_backups"]
            case .quickActions: aliases = ["quick_actions_title", "quick_actions_explanation"]
            case .telegram: aliases = ["feedback_telegram", "feedback_qq_group"]
            case .version: aliases = ["settings_section_about_support", "settings_section_support", "settings_version", "settings_rate", "settings_feedback", "URL Scheme"]
            default: aliases = []
            }
            let group: String
            switch entry.destination {
            case .appearance, .language, .wallpaper, .appIcon, .homeDisplay, .toolbar, .homeToolbar, .customization:
                group = "settings_personalization"
            case .backups, .storage:
                group = "settings_data"
            case .membership, .version, .telegram:
                group = "settings_section_support"
            default:
                group = "browsing"
            }
            return matchesSettings([entry.key, group] + aliases)
        }
    }
    private func settingsTitle(_ key: String) -> String {
        if key == "customization_title" { return CustomizationText.text("title") }
        if key == "customization_icon" { return CustomizationText.text("icon") }
        if key == "feedback_groups" || key == "feedback_qq_group" { return CustomizationText.text(key) }
        let primary = LanguageManager.shared.localizedString(key)
        if primary != key { return primary }
        let tool = ToolText.text(key)
        return tool == key ? FeatureText.text(key) : tool
    }

    private func matchesSettings(_ keys: [String]) -> Bool {
        let query = settingsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || keys.contains { key in
            if key == "customization_title" { return CustomizationText.text("title").localizedCaseInsensitiveContains(query) }
            if key == "customization_icon" { return CustomizationText.text("icon").localizedCaseInsensitiveContains(query) }
            return LanguageManager.shared.localizedString(key).localizedCaseInsensitiveContains(query)
                || ToolText.text(key).localizedCaseInsensitiveContains(query)
                || FeatureText.text(key).localizedCaseInsensitiveContains(query)
        }
    }

    // Value-based links defer service/archive initialization until a subpage
    // is actually opened, instead of constructing every destination at once.
    fileprivate enum Destination: Hashable {
        case membership(Date)
        case appearance, defaultBrowser, platforms, language, wallpaper, appIcon, webAppearance, video, shake, toolbar, homeToolbar
        case gestures, websiteZoom, feedbackPreferences, homeDisplay, browsingDisplay, interaction, translation
        case customization
        case adBlock, privacy, extensions, backups, quickActions, version, storage, telegram
    }


}

// Storage scans publish several updates while Settings opens. Only this row
// needs them, including when it appears in search results.
private struct SettingsQuickClearRow: View {
    let tabManager: TabManager
    @Binding var quickClearNotice: String?
    @ObservedObject private var quickCleanup = StorageQuickCleanupService.shared

    var body: some View {
        HStack(spacing: 10) {
            Button {
                guard !quickCleanup.isRunning else { return }
                Task {
                    guard !quickCleanup.isRunning else { return }
                    let report = await quickCleanup.clearDefaults(tabManager: tabManager)
                    if report.failures.isEmpty { HapticsManager.success() }
                }
            } label: {
                HStack(spacing: 12) {
                    SettingsNavigationLabel(icon: "eraser", color: Color(uiColor: .secondaryLabel), title: ToolText.text("storage_quick_clear"))
                    Spacer(minLength: 4)
                    Text(quickCleanup.clearableBytes.map { "≈ " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
                        .foregroundStyle(.secondary).font(.subheadline).monospacedDigit()
                        .accessibilityValue(quickCleanup.clearableBytes.map { String($0) } ?? "")
                        .accessibilityIdentifier("settings.quickClear.size")
                    if quickCleanup.isRunning { ProgressView().controlSize(.small) }
                    else if quickCleanup.didClear {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            .accessibilityLabel(ToolText.text("storage_quick_clear_done"))
                            .accessibilityIdentifier("settings.quickClear.success")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(quickCleanup.isRunning)
            .accessibilityIdentifier("settings.quickClear")
            if !quickCleanup.isRunning, let notice = quickCleanup.lastReport?.notice {
                Button { quickClearNotice = notice } label: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 32, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ToolText.text(quickCleanup.didClear ? "storage_quick_clear_done" : "error"))
                .accessibilityHint(notice)
                .accessibilityIdentifier("settings.quickClear.result")
            }
        }
    }
}

private enum SettingsSearchOwnerKey: EnvironmentKey {
    static let defaultValue: Binding<UUID?> = .constant(nil)
}

private extension EnvironmentValues {
    var settingsSearchOwner: Binding<UUID?> {
        get { self[SettingsSearchOwnerKey.self] }
        set { self[SettingsSearchOwnerKey.self] = newValue }
    }
}

/// Place inside .searchable so an empty, focused search also yields the bar to UIKit.
struct SettingsSearchActivity: View {
    @Environment(\.isSearching) private var isSearching
    @Environment(\.settingsSearchOwner) private var owner
    @State private var id = UUID()

    var body: some View {
        Color.clear.allowsHitTesting(false)
            .onAppear { update(isSearching) }
            .onCompatibleChange(of: isSearching) { _, active in update(active) }
            .onDisappear { update(false) }
    }

    private func update(_ active: Bool) {
        if active { owner.wrappedValue = id }
        else if owner.wrappedValue == id { owner.wrappedValue = nil }
    }
}

/// Keep one glyph on the navigation bar while UIKit handles taps and the
/// interactive back gesture. The two strokes change shape in place.
private struct SettingsNavigationAppearance: UIViewControllerRepresentable {
    let showsBack: Bool
    let searchActive: Bool
    let permitsAnimation: Bool
    static let placeholder = UIGraphicsImageRenderer(size: CGSize(width: 18, height: 18))
        .image { _ in }.withRenderingMode(.alwaysOriginal)

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.glyph.isHidden = searchActive
        controller.permitsAnimation = permitsAnimation
        controller.styleBar()
        controller.setShowsBack(showsBack)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.glyph.removeFromSuperview()
    }

    final class Controller: UIViewController {
        let glyph = SettingsNavigationGlyph()
        var permitsAnimation = true

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            styleBar()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            styleBar()
        }

        func styleBar() {
            guard let navigationController else { return }
            let bar = navigationController.navigationBar
            bar.tintColor = .label
            navigationController.viewControllers.first?.navigationItem.backButtonDisplayMode = .minimal
            guard glyph.superview !== bar else { return }
            bar.backIndicatorImage = SettingsNavigationAppearance.placeholder
            bar.backIndicatorTransitionMaskImage = SettingsNavigationAppearance.placeholder
            glyph.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(glyph)
            glyph.constrain(to: bar)
        }

        func setShowsBack(_ showsBack: Bool) {
            let coordinator = navigationController?.transitionCoordinator
            glyph.setBack(showsBack, duration: permitsAnimation ? min(0.32, coordinator?.transitionDuration ?? 0.28) : 0)
        }
    }
}

/// Measures the close button's image, whose center is set by the system's
/// toolbar layout. The same leading control position is used for Back.
private struct SettingsNavigationAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }
    func updateUIView(_ view: AnchorView, context: Context) { view.setNeedsLayout() }

    final class AnchorView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.alignGlyph() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            alignGlyph()
        }

        private func alignGlyph() {
            guard window != nil, !bounds.isEmpty else { return }
            var ancestor = superview
            while let view = ancestor {
                if let bar = view as? UINavigationBar {
                    let center = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: bar)
                    guard bar.bounds.contains(center) else { return }
                    for case let glyph as SettingsNavigationGlyph in bar.subviews {
                        glyph.align(to: center)
                    }
                    return
                }
                ancestor = view.superview
            }
        }
    }
}

private final class SettingsNavigationGlyph: UIView {
    private let strokes = CAShapeLayer()
    private var showsBack = false
    private var horizontalPosition: NSLayoutConstraint?
    private var verticalPosition: NSLayoutConstraint?

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        strokes.fillColor = nil
        strokes.lineWidth = 1.9
        strokes.lineCap = .round
        strokes.path = path(back: false)
        layer.addSublayer(strokes)
        updateColor()
        if #available(iOS 17, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
                (view: SettingsNavigationGlyph, _) in view.updateColor()
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    func constrain(to bar: UINavigationBar) {
        let inset: CGFloat
        if #available(iOS 26, *) { inset = UIDevice.current.userInterfaceIdiom == .pad ? 32 : 38 }
        else { inset = 23 }
        let rtl = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let horizontal = centerXAnchor.constraint(equalTo: rtl ? bar.rightAnchor : bar.leftAnchor,
                                                  constant: rtl ? -inset : inset)
        let vertical = centerYAnchor.constraint(equalTo: bar.topAnchor, constant: 22)
        horizontalPosition = horizontal
        verticalPosition = vertical
        NSLayoutConstraint.activate([
            horizontal, vertical, widthAnchor.constraint(equalToConstant: 20), heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    func align(to center: CGPoint) {
        guard let bar = superview as? UINavigationBar else { return }
        // Once measured, keep the native leading inset when the bar changes width.
        let horizontal = horizontalPosition?.secondAttribute == .right
            ? center.x - bar.bounds.maxX : center.x - bar.bounds.minX
        let vertical = center.y - bar.bounds.minY
        if let constraint = horizontalPosition, abs(constraint.constant - horizontal) > 0.25 {
            constraint.constant = horizontal
        }
        if let constraint = verticalPosition, abs(constraint.constant - vertical) > 0.25 {
            constraint.constant = vertical
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateColor()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let horizontalScale: CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        strokes.setAffineTransform(CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .scaledBy(x: horizontalScale, y: 1).translatedBy(x: -bounds.midX, y: -bounds.midY))
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #unavailable(iOS 17) { updateColor() }
    }

    private func updateColor() {
        strokes.strokeColor = UIColor.label.resolvedColor(with: traitCollection).cgColor
    }

    func setBack(_ value: Bool, duration: TimeInterval) {
        guard showsBack != value else { return }
        showsBack = value
        let start = strokes.presentation()?.path ?? strokes.path
        let end = path(back: value)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strokes.path = end
        CATransaction.commit()
        guard duration > 0, window != nil else { return }
        let motion = CABasicAnimation(keyPath: "path")
        motion.fromValue = start
        motion.toValue = end
        motion.duration = duration
        motion.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.75, 0.30, 1)
        strokes.add(motion, forKey: "settingsGlyph")
    }

    private func path(back: Bool) -> CGPath {
        let path = CGMutablePath()
        if back {
            path.move(to: CGPoint(x: 13.5, y: 4.3))
            path.addLine(to: CGPoint(x: 7.4, y: 10))
            path.move(to: CGPoint(x: 7.4, y: 10))
            path.addLine(to: CGPoint(x: 13.5, y: 15.7))
        } else {
            path.move(to: CGPoint(x: 14.6, y: 5.4))
            path.addLine(to: CGPoint(x: 5.4, y: 14.6))
            path.move(to: CGPoint(x: 5.4, y: 5.4))
            path.addLine(to: CGPoint(x: 14.6, y: 14.6))
        }
        return path
    }
}

extension View {
    @ViewBuilder func presentsSettings(isPresented: Binding<Bool>) -> some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            fullScreenCover(isPresented: isPresented) { SettingsView(allowsPullToDismiss: true) }
        } else {
            sheet(isPresented: isPresented) { SettingsView() }
        }
    }
}

private struct SettingsPullToDismiss: View {
    @Environment(\.isSearching) private var isSearching
    let dismiss: () -> Void

    var body: some View {
        ScrollEdgeSwipeObserver(minimumDistance: 100) { direction, startedAtEdge in
            if direction == .down, startedAtEdge, !isSearching { dismiss() }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Destination identity depends on its route and stable dependencies, not
/// settings search, cache-size scans, appearance controls or other local state.
private struct SettingsDestinationView: View {
    let destination: SettingsView.Destination
    let tabManager: TabManager
    let searchVM: SearchViewModel
    let dismiss: DismissAction
    let appVersion: String
    @ViewBuilder var body: some View {
        switch destination {
        case .membership(let date): LifetimeMembershipView(purchaseDate: date)
        case .appearance:
            AppAppearanceSettingsView()
        case .defaultBrowser: BrowsingDisplaySettingsView()
        case .platforms: PlatformManagementView()
        case .language: LanguageSettingsView()
        case .wallpaper: WallpaperSettingsView()
        case .appIcon: AppIconSettingsView()
        case .webAppearance: WebAppearanceSettingsView()
        case .video: VideoSettingsView()
        case .interaction: GesturesFeedbackSettingsView()
        case .shake: ShakeActionSettingsView()
        case .gestures: BrowserGestureSettingsView()
        case .feedbackPreferences: AppFeedbackSettingsView()
        case .websiteZoom: WebsiteZoomSettingsView()
        case .toolbar: BrowserToolbarSettingsView(initialSection: searchVM.isSearching ? .browsing : .home)
        case .customization:
            CustomizationView(onOpenInBrowser: { url in
                tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID, inNewTab: true)
                searchVM.isSearching = true
                dismiss()
            })
        case .homeToolbar: HomeToolbarSettingsView()
        case .homeDisplay: HomeToolbarSettingsView(startsAtVisibility: true)
        case .browsingDisplay: BrowsingDisplaySettingsView()
        case .translation: TranslationPreferencesView()
        case .adBlock: ProtectionSettingsView()
        case .privacy: ProtectionSettingsView(initialPage: .privacy)
        case .extensions:
            ExtensionCenterView(onOpenInBrowser: { [tabManager, searchVM, dismiss] url in
                tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID, inNewTab: true)
                searchVM.isSearching = true
                dismiss()
            })
        case .backups: SettingsBackupsView()
        case .quickActions: AppQuickActionSettingsView()
        case .version: AppVersionView(version: appVersion)
        case .telegram: TelegramFeedbackView()
        case .storage:
            StorageUsageView(onOpenInBrowser: { [tabManager, searchVM, dismiss] url in
                tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID, inNewTab: true)
                searchVM.isSearching = true
                dismiss()
            })
        }
    }

}

private struct AppAppearanceSettingsRow: View {
    @EnvironmentObject private var languageManager: LanguageManager
    @ObservedObject private var themeManager = ThemeManager.shared

    private var label: some View {
        SettingsNavigationLabel(icon: "circle.lefthalf.filled", color: Color(uiColor: .secondaryLabel),
            title: languageManager.localizedString("settings_appearance"))
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                choices(fixedWidth: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                choices(fixedWidth: false)
            }
        }
    }

    private func choices(fixedWidth: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(["system", "light", "dark"], id: \.self) { mode in
                let selected = themeManager.appearance == mode
                Button {
                    HapticsManager.selection()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { themeManager.setAppearance(mode) }
                } label: {
                    Text(languageManager.localizedString("theme_" + mode))
                        .font(.caption.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: fixedWidth, vertical: true)
                        .frame(maxWidth: fixedWidth ? nil : .infinity)
                        .padding(.horizontal, 8).padding(.vertical, 7)
                        .foregroundStyle(selected ? Color.themePrimary : .secondary)
                        .background(selected ? Color.themePrimary.opacity(0.14) : Color(uiColor: .secondarySystemFill), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.appearance." + mode)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

struct AppAppearanceSettingsView: View {
    @EnvironmentObject private var languageManager: LanguageManager
    @ObservedObject private var themeManager = ThemeManager.shared
    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    ForEach(["system", "light", "dark"], id: \.self) { mode in
                        let selected = themeManager.appearance == mode
                        Button {
                            HapticsManager.selection()
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { themeManager.setAppearance(mode) }
                        } label: {
                            VStack(spacing: 12) {
                                Image(systemName: mode == "system" ? "circle.lefthalf.filled" : mode == "light" ? "sun.max.fill" : "moon.fill")
                                    .font(.system(size: 24, weight: .medium)).frame(height: 30)
                                Text(languageManager.localizedString("theme_" + mode))
                                    .font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                            }
                            .foregroundStyle(selected ? Color.themePrimary : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 100)
                            .padding(.horizontal, 4)
                            .background(selected ? Color.themePrimary.opacity(0.09) : Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 16))
                            .overlay { RoundedRectangle(cornerRadius: 16).stroke(selected ? Color.themePrimary : .clear, lineWidth: 1.5) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.appearance." + mode)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(.vertical, 4)
            } header: { Text(languageManager.localizedString("dynamic_theme")) }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(languageManager.localizedString("settings_appearance"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BrowsingDisplaySettingsView: View {
    @Environment(\.openURL) private var openURL
    @AppStorage(BrowserPullAction.preferenceKey) private var pullAction = BrowserPullAction.reload
    @AppStorage(VideoScreenAwakeService.preferenceKey) private var keepScreenAwake = false
    @AppStorage(BrowserImagePolicy.preferenceKey) private var blocksImages = false
    @AppStorage(TabPageSession.preferenceKey) private var savesTabPages = true
    @AppStorage(BrowsingHistoryExitPolicy.preferenceKey) private var clearsVisitsOnExit = false
    @AppStorage(AppConstants.StorageKeys.extendPageBackground) private var extendPageBackground = BrowserInitialPreferences.extendPageBackground
    @AppStorage(AppConstants.StorageKeys.pageBackgroundGradient) private var pageBackgroundGradient = false
    @AppStorage(AppConstants.StorageKeys.freezePageBackgroundOnScroll) private var freezePageBackgroundOnScroll = false
    @State private var showBackgroundExample = false
    private let neutralIconColor = Color(uiColor: .secondaryLabel)
    @AppStorage(BrowserInitialPreferences.restoreLastPageKey) private var restoreLastPage = false
    @AppStorage(BrowserLinkOpeningMode.preferenceKey) private var linkOpeningMode = BrowserLinkOpeningMode.defaultMode
    @AppStorage(WebContextPreviewPreference.key) private var showsLongPressPreviews = WebContextPreviewPreference.defaultValue
    @AppStorage(FullscreenHandleEdge.preferenceKey) private var fullscreenHandleEdge: FullscreenHandleEdge = .bottom

    private var pullHint: String? {
        guard pullAction != .none else { return nil }
        return ToolText.text(pullAction == .forceReload ? "browser_pull_force_hint" : "browser_pull_hint")
    }

    // Keep the hint out of the picker's width calculation. On narrow translations
    // give the icon column to the text before allowing larger type to wrap.
    private func pullActionLabel(showIcon: Bool) -> some View {
        HStack(alignment: pullHint == nil ? .center : .top, spacing: 12) {
            if showIcon {
                IconBadge(systemName: "arrow.down.to.line", color: neutralIconColor)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(ToolText.text("browser_pull_down")).foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        Text(pullAction.title)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(.tint)
                }
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let pullHint {
                    Text(pullHint).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, pullHint == nil ? 0 : 2)
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { _ in showIcon ? 44 : 0 }
    }

    var body: some View {
        List {
            Section {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    SettingsActionLabel(icon: "globe", color: neutralIconColor,
                        title: LanguageManager.shared.localizedString("settings_default_browser"))
                }
                .buttonStyle(.plain).accessibilityIdentifier("settings.defaultBrowser")
                .accessibilityHint(LanguageManager.shared.localizedString("settings_default_browser_hint"))
                Toggle(isOn: $restoreLastPage) {
                    SettingsDescriptionLabel(icon: "arrow.counterclockwise", color: restoreLastPage ? Color.themePrimary : Color(uiColor: .systemGray3),
                        title: ToolText.text("restore_last_page_on_launch"), description: ToolText.text("restore_last_page_on_launch_desc"))
                }
                .accessibilityIdentifier("settings.browsingDisplay.restoreLastPage")

                Toggle(isOn: $blocksImages) {
                    SettingsDescriptionLabel(icon: "photo",
                        color: blocksImages ? Color.themePrimary : Color(uiColor: .systemGray3),
                        title: ToolText.text("browser_image_free"), description: ToolText.text("browser_image_free_desc"))
                }
                .accessibilityIdentifier("settings.browsingDisplay.blockImages")

                Toggle(isOn: Binding(get: { savesTabPages && !clearsVisitsOnExit }, set: { savesTabPages = $0 })) {
                    SettingsDescriptionLabel(icon: "doc.text",
                        color: savesTabPages && !clearsVisitsOnExit ? Color.themePrimary : Color(uiColor: .systemGray3),
                        title: ToolText.text("tab_page_cache"), description: clearsVisitsOnExit
                            ? LanguageManager.shared.localizedString("privacy_clear_browsing_on_exit")
                            : ToolText.text("tab_page_cache_desc"))
                }
                .disabled(clearsVisitsOnExit)
                .accessibilityIdentifier("settings.browsingDisplay.tabPages")
                .onCompatibleChange(of: savesTabPages) { _, enabled in
                    if !enabled { Task { _ = await TabPageSession.clear() } }
                }

                Picker(selection: $linkOpeningMode) {
                    ForEach(BrowserLinkOpeningMode.allCases, id: \.self) { mode in
                        Text(LanguageManager.shared.localizedString(mode.titleKey)).tag(mode)
                    }
                } label: {
                    SettingsNavigationLabel(icon: "link", color: neutralIconColor,
                        title: LanguageManager.shared.localizedString("browser_link_opening"))
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.browsingDisplay.linkOpening")
            } header: { Text(ToolText.text("browsing_startup_tabs")) }
            Section {
                Toggle(isOn: $showsLongPressPreviews) {
                    SettingsDescriptionLabel(icon: "eye", color: neutralIconColor,
                        title: AppLocalization.string("context_show_previews"),
                        description: AppLocalization.string("context_show_previews_desc"))
                }
                .accessibilityIdentifier("settings.browsingDisplay.longPressPreviews")

                Menu {
                    Picker(ToolText.text("browser_pull_down"), selection: $pullAction) {
                        ForEach(BrowserPullAction.allCases) { action in
                            Label(action.title, systemImage: action.symbol).tag(action)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    ViewThatFits(in: .horizontal) {
                        pullActionLabel(showIcon: true)
                        pullActionLabel(showIcon: false)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(ToolText.text("browser_pull_down")))
                .accessibilityValue(Text(pullAction.title))
                .accessibilityHint(Text(pullHint ?? ""))
                .accessibilityIdentifier("settings.browsingDisplay.pullDown")

                Picker(selection: $fullscreenHandleEdge) {
                    ForEach(FullscreenHandleEdge.allCases, id: \.self) { edge in
                        Text(LanguageManager.shared.localizedString(edge.titleKey)).tag(edge)
                    }
                } label: {
                    SettingsDescriptionLabel(icon: "hand.draw", color: neutralIconColor,
                        title: LanguageManager.shared.localizedString("fullscreen_handle_gesture"),
                        description: AppLocalization.string(fullscreenHandleEdge.exitHintKey))
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.browsingDisplay.fullscreenHandle")

                Toggle(isOn: $keepScreenAwake) {
                    SettingsDescriptionLabel(icon: "sun.max.fill",
                        color: keepScreenAwake ? Color.themePrimary : Color(uiColor: .systemGray3),
                        title: ToolText.text("screen_keep_awake"), description: ToolText.text("screen_keep_awake_desc"))
                }
                .tint(Color.themePrimary)
                .accessibilityIdentifier("settings.keepScreenAwake")
                .onCompatibleChange(of: keepScreenAwake) { _, _ in
                    VideoScreenAwakeService.shared.reloadUserPreference()
                }
            } header: { Text(ToolText.text("browsing_interface")) }
            Section {
                Toggle(isOn: Binding(get: { extendPageBackground }, set: { extendPageBackground = $0; if $0 { showBackgroundExample = true } })) {
                    SettingsDescriptionLabel(icon: "paintpalette", color: extendPageBackground ? Color.themePrimary : Color(uiColor: .systemGray3),
                        title: ToolText.text("extend_page_background"), description: ToolText.text("extend_page_background_desc"))
                }
                .accessibilityIdentifier("settings.browsingDisplay.backgroundExtension")

                if extendPageBackground {
                    Toggle(isOn: $pageBackgroundGradient) {
                        SettingsDescriptionLabel(icon: "rectangle.lefthalf.filled", color: pageBackgroundGradient ? Color.themePrimary : Color(uiColor: .systemGray3),
                            title: ToolText.text("page_background_gradient"), description: ToolText.text("page_background_gradient_desc"))
                    }
                    .tint(.themePrimary)
                    .accessibilityIdentifier("settings.browsingDisplay.backgroundGradient")
                    Toggle(isOn: $freezePageBackgroundOnScroll) {
                        SettingsDescriptionLabel(icon: "lock.fill", color: freezePageBackgroundOnScroll ? Color.themePrimary : Color(uiColor: .systemGray3),
                            title: ToolText.text("freeze_page_background_on_scroll"), description: ToolText.text("freeze_page_background_on_scroll_desc"))
                    }
                    .tint(.themePrimary)
                    .accessibilityIdentifier("settings.browsingDisplay.freezeBackgroundOnScroll")
                }
                SettingsSubpageLink {
                    WebsiteZoomSettingsView()
                } label: {
                    SettingsNavigationLabel(icon: "text.magnifyingglass", color: neutralIconColor, title: ToolText.text("page_zoom"))
                }.accessibilityIdentifier("settings.websiteZoom")
                SettingsSubpageLink {
                    WebAppearanceSettingsView()
                } label: {
                    SettingsNavigationLabel(icon: "circle.lefthalf.filled", color: neutralIconColor, title: LanguageManager.shared.localizedString("web_appearance"))
                }.accessibilityIdentifier("settings.webAppearance")
                SettingsSubpageLink {
                    TranslationPreferencesView()
                } label: {
                    SettingsNavigationLabel(icon: "character.book.closed", color: neutralIconColor,
                        title: LanguageManager.shared.localizedString("web_translate_preferences"))
                }.accessibilityIdentifier("settings.translation")
            } header: { Text(ToolText.text("browsing_web_display")) }
        }
        .listStyle(.insetGrouped).tint(.themePrimary)
        .navigationTitle(ToolText.text("browsing_display_settings"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showBackgroundExample) {
            BrowsingDisplayGuide(example: .background, enabled: $extendPageBackground)
        }
    }
}

// MARK: - Shared Sub-views

/// Keep nested settings pages usable on iOS 16, where pushing another page
/// inside a settings NavigationStack can repeatedly invalidate the parent.
struct SettingsSubpageLink<Destination: View, Label: View>: View {
    private let destination: () -> Destination
    private let label: () -> Label
    private let isolatesNavigation: Bool
    private let showsLegacyChevron: Bool
    @State private var showsDestination = false

    init(isolatesNavigation: Bool = false, showsLegacyChevron: Bool = true,
         @ViewBuilder destination: @escaping () -> Destination,
         @ViewBuilder label: @escaping () -> Label) {
        self.isolatesNavigation = isolatesNavigation
        self.showsLegacyChevron = showsLegacyChevron
        self.destination = destination
        self.label = label
    }

    var body: some View {
        if #available(iOS 17.0, *), !isolatesNavigation {
            NavigationLink(destination: destination, label: label)
        } else {
            Button { showsDestination = true } label: {
                HStack {
                    label()
                    if showsLegacyChevron {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showsDestination) {
                NavigationStack {
                    destination().toolbar {
                        ToolbarItem(placement: .cancellationAction) { SettingsDetailDoneButton() }
                    }
                }
            }
        }
    }
}

private struct SettingsDetailDoneButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button(LanguageManager.shared.localizedString("done")) { dismiss() }
            .accessibilityIdentifier("settings.subpage.done")
    }
}

private struct SettingsSouloLogo: View {
    static let assetName = SouloAppIconStyle.soulo.previewAssetName
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
        Image(decorative: Self.assetName)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5) }
    }
}

struct IconBadge: View {
    let systemName: String
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color.opacity(0.12))
                .frame(width: 30, height: 30)
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(color.opacity(0.08), lineWidth: 0.5)
                }
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 18, height: 18, alignment: .center)
        }
        .frame(width: 32, height: 32)
    }
}

struct SettingsNavigationLabel: View {
    let icon: String
    let color: Color
    let title: String

    var body: some View {
        SettingsRowLabel(icon: icon, color: color, title: title)
    }
}

struct SettingsActionLabel: View {
    let icon: String
    let color: Color
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            SettingsNavigationLabel(icon: icon, color: color, title: title)
                .foregroundStyle(.primary)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct SettingsDescriptionLabel: View {
    let icon: String
    let color: Color
    let title: String
    let description: String

    var body: some View {
        SettingsRowLabel(icon: icon, color: color, title: title, description: description)
    }
}

/// Every settings row reserves the same icon column and title origin.
/// Navigation, buttons and toggles share this layout, including multiline text.
struct SettingsRowLabel: View {
    let icon: String
    let color: Color
    let title: String
    var description: String? = nil
    private var hasDescription: Bool { description?.isEmpty == false }

    var body: some View {
        HStack(alignment: hasDescription ? .top : .center, spacing: 12) {
            if icon == SettingsSouloLogo.assetName {
                SettingsSouloLogo(size: 30)
                    .frame(width: 32, height: 32)
            } else {
                IconBadge(systemName: icon, color: color)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.primary)
                if let description, !description.isEmpty {
                    Text(description).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, hasDescription ? 2 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 44 }
    }
}

struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.footnote)
            .fontWeight(.medium)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}

// MARK: - Identifiable Image Wrapper

struct IdentifiableImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

#Preview {
    SettingsView()
}

// This is a purchase record for the current paid app. A future free
// download must never be treated as proof of paid access by this view.
enum SouloPurchaseRecord: Equatable {
    case loading, verified(Date), unavailable

    static func verifiedDate(_ date: Date, production: Bool, bundleMatches: Bool, now: Date = Date()) -> Self {
        guard production, bundleMatches, date > Date(timeIntervalSince1970: 0), date <= now else { return .unavailable }
        return .verified(date)
    }

    /// Count local calendar dates, including the first one, even across DST.
    func daysSinceFirstDownload(asOf now: Date, calendar: Calendar = .current) -> Int? {
        guard case .verified(let first) = self, first <= now,
              let elapsed = calendar.dateComponents([.day], from: calendar.startOfDay(for: first),
                                                   to: calendar.startOfDay(for: now)).day,
              elapsed >= 0 else { return nil }
        return elapsed + 1
    }

    static func read() async -> Self {
        #if targetEnvironment(simulator)
        #if DEBUG
        if ProcessInfo.processInfo.environment["SOULO_UI_TEST_PURCHASE_DATE"] == "1" {
            return .verified(Date(timeIntervalSince1970: 1_700_000_000))
        }
        #endif
        // Simulator StoreKit can ask for Apple Account credentials, but can
        // never supply a production purchase date.
        return .unavailable
        #else
        guard case .verified(let transaction) = try? await AppTransaction.shared else { return .unavailable }
        return verifiedDate(transaction.originalPurchaseDate, production: transaction.environment == .production,
                            bundleMatches: transaction.bundleID == Bundle.main.bundleIdentifier)
        #endif
    }
}

private struct LifetimeMembershipView: View {
    let purchaseDate: Date
    @Environment(\.scenePhase) private var scenePhase
    @State private var referenceDate = Date()

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    SettingsSouloLogo(size: 64)
                    Text(AppLocalization.string("member_lifetime"))
                        .font(.title2.bold()).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
            }
            Section {
                LabeledContent(AppLocalization.string("member_purchased")) {
                    Text(purchaseDate, format: .dateTime.year().month().day().hour().minute())
                        .multilineTextAlignment(.trailing)
                }
                .accessibilityIdentifier("membership.purchase")
                if let days = SouloPurchaseRecord.verified(purchaseDate).daysSinceFirstDownload(asOf: referenceDate) {
                    LabeledContent(AppLocalization.string("member_days")) {
                        // The duration is used only for localized day units and plural forms.
                        Text(Duration.seconds(days * 86_400).formatted(
                            .units(allowed: [.days], width: .wide).locale(LanguageManager.shared.locale)
                        ))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("membership.days")
                }
            }
            Section(AppLocalization.string("member_benefits")) {
                Text(AppLocalization.string("member_rights"))
                    .accessibilityIdentifier("membership.benefits")
            }
        }
        .navigationTitle(AppLocalization.string("app_benefits"))
        .navigationBarTitleDisplayMode(.inline)
        .onCompatibleChange(of: scenePhase) { _, state in
            if state == .active { referenceDate = Date() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            referenceDate = Date()
        }
    }
}
