import SwiftUI

struct SearchBarView: View {
    @ObservedObject var input: SearchInputState
    @EnvironmentObject private var tabManager: TabManager
    var isIncognito: Bool = false
    var isRecording: Bool = false
    var respondsToHomeFocus: Bool = true
    var searchActionsArrowEdge: Edge = .top
    var usesWallpaperGlass: Bool = false
    var expandedOnPhone = false
    var onSubmit: () -> Void
    var onMicTap: (() -> Void)? = nil
    var onClear: (() -> Void)?
    var onIncognitoTap: (() -> Void)?
    var onScanTap: (() -> Void)?
    var selectedRegion: PlatformRegion?
    var selectedGroupID: UUID?
    var onRegionSelect: ((PlatformRegion) -> Void)?
    var onGroupSelect: ((CustomGroup) -> Void)?
    var onPlatformManagementTap: (() -> Void)?

    @ObservedObject var wallpaperManager = WallpaperManager.shared
    @ObservedObject private var platformStore = PlatformDataStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isFocused = false
    @State private var focusFeedback = 0
    @State private var focusRequest = 0
    @State private var animateGlow = false
    @State private var showSearchActions = false
    @State private var showAutoHidePlatformHint = false
    @State private var autoHidePlatformHintTask: Task<Void, Never>?
    @AppStorage("auto_hide_platform_bar") private var autoHidePlatformBar = false
    @AppStorage(PlatformBarPreferences.visibilityKey) private var showPlatformBar = true

    private var isLight: Bool {
        if usesWallpaperGlass { return colorScheme == .light }
        return wallpaperManager.prefersDarkForeground(for: WallpaperAppearance(colorScheme))
    }

    // Adaptive colors based on mode
    private var iconColor: Color {
        if isIncognito { return privateIconColor }
        return isLight ? Color(hex: "2E2A47").opacity(0.8) : .white.opacity(0.85)
    }
    private var iconActiveColor: Color {
        if isIncognito { return privateIconColor }
        return isLight ? Color(hex: "2E2A47").opacity(0.85) : .white.opacity(0.9)
    }
    private var privateIconColor: Color { isLight ? Color(hex: "087F79") : Color(hex: "6BE6D6") }
    private var menuBackground: UIColor? {
        guard usesWallpaperGlass else { return nil }
        return UIColor.secondarySystemGroupedBackground.resolvedColor(with: UITraitCollection(
            userInterfaceStyle: colorScheme == .dark ? .dark : .light))
    }
    private var textColor: Color {
        isLight ? Color(hex: "2E2A47") : .white
    }
    private var placeholderColor: Color {
        isLight ? Color(hex: "2E2A47").opacity(0.7) : .white.opacity(0.75)
    }
    private var clearColor: Color {
        isLight ? Color(hex: "2E2A47").opacity(0.75) : .white.opacity(0.8)
    }
    private var dividerColor: Color {
        isLight ? Color(hex: "2E2A47").opacity(0.15) : .white.opacity(0.15)
    }

    var body: some View {
        HStack(spacing: expandedOnPhone ? 6 : 10) {
            if onIncognitoTap != nil || onRegionSelect != nil || onGroupSelect != nil {
                Button {
                    showSearchActions = true
                } label: {
                    Image(systemName: isIncognito ? "eye.slash.fill" : "magnifyingglass")
                        .font(.system(size: expandedOnPhone ? 16 : 14, weight: .medium))
                        .foregroundStyle(isFocused ? iconActiveColor : iconColor)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("search.actions")
                .accessibilityLabel(
                    LanguageManager.shared.localizedString(
                        isIncognito ? "accessibility_incognito_active" : "search"
                    )
                )
                .accessibilityHint(
                    LanguageManager.shared.localizedString(
                        isIncognito ? "privacy_exit_incognito" : "privacy_enter_incognito"
                    )
                )
                .compatiblePopover(isPresented: $showSearchActions, attachmentAnchor: .rect(.bounds), arrowEdge: searchActionsArrowEdge,
                    usesAppAppearance: !usesWallpaperGlass, backgroundColor: menuBackground) {
                    searchActionsPanel(onIncognitoTap: onIncognitoTap, onScanTap: onScanTap)
                        .environment(\.colorScheme, colorScheme)
                        .compatiblePopoverAdaptation()
                }
            } else {
                Image(systemName: isIncognito ? "eye.slash.fill" : "magnifyingglass")
                    .font(.system(size: expandedOnPhone ? 16 : 14, weight: .medium))
                    .foregroundStyle(isFocused ? iconActiveColor : iconColor)
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)
            }

            SearchInputField(
                input: input,
                placeholder: LanguageManager.shared.localizedString(expandedOnPhone ? "search" : "search_placeholder"),
                fontSize: expandedOnPhone ? 17 : 15,
                textColor: UIColor(textColor),
                placeholderColor: UIColor(placeholderColor),
                focusRequest: focusRequest,
                wantsFocus: isFocused,
                onFocusChanged: { isFocused = $0 },
                onSubmit: onSubmit
            )
            .accessibilityIdentifier("search.query")
            .accessibilityLabel(
                LanguageManager.shared.localizedString(
                    isIncognito ? "privacy_search_placeholder" : "search_placeholder"
                )
            )
            .onReceive(NotificationCenter.default.publisher(for: .focusHomeSearch)) { notification in
                if let target = notification.object as? TabManager, target !== tabManager { return }
                guard respondsToHomeFocus else { return }
                isFocused = true
                focusRequest &+= 1
            }

            if !input.text.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { input.text = "" }
                    onClear?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(clearColor)
                }
                .transition(.scale.combined(with: .opacity))
                .accessibilityIdentifier("search.clear")
                .accessibilityLabel(LanguageManager.shared.localizedString("accessibility_clear_search"))
                .preservesKeyboardFocusOnTap()
            }

            if let onMicTap {
                Rectangle()
                    .fill(expandedOnPhone ? Color.clear : dividerColor)
                    .frame(width: 1, height: 16)
                    .accessibilityHidden(true)

                Button(action: onMicTap) {
                    ZStack {
                        if isRecording {
                            Circle()
                                .fill(Color.red.opacity(0.2))
                                .frame(width: 26, height: 26)
                                .scaleEffect(animateGlow ? 1.4 : 1.0)
                                .opacity(animateGlow ? 0 : 0.8)
                        }
                        Image(systemName: isRecording ? "mic.fill" : "mic")
                            .font(.system(size: expandedOnPhone ? 16 : 14, weight: .medium))
                            .foregroundStyle(isRecording ? .red : iconColor)
                    }
                    .frame(width: 26, height: 26)
                }
                .onCompatibleChange(of: isRecording) { _, recording in
                    if recording {
                        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: false)) {
                            animateGlow = true
                        }
                    } else {
                        animateGlow = false
                    }
                }
                .accessibilityLabel(
                    LanguageManager.shared.localizedString(isRecording ? "voice_stop" : "voice_record")
                )
                .accessibilityValue(
                    LanguageManager.shared.localizedString(
                        isRecording ? "accessibility_voice_recording" : "accessibility_voice_idle"
                    )
                )
                .accessibilityHint(LanguageManager.shared.localizedString("accessibility_voice_search_hint"))
            }

        }
        .padding(.horizontal, 14)
        .padding(.vertical, expandedOnPhone ? 11 : 10)
        .background {
            if #available(iOS 26.0, *), expandedOnPhone {
                Color.clear.glassEffect(.regular, in: Capsule())
                    .environment(\.colorScheme, isLight ? .light : .dark)
                    .transition(.identity)
            } else {
                Capsule()
                    .fill(.white.opacity(isLight ? 0.68 : 0.22))
                    .overlay {
                        Capsule().strokeBorder(
                            isLight ? Color(hex: "2E2A47").opacity(0.14) : .white.opacity(0.16), lineWidth: 0.5)
                    }
                    .transition(.identity)
            }
        }
        .modifier(SearchBarGeometryModifier())
        .compatibleFocusFeedback(trigger: focusFeedback, enabled: !reduceMotion)
        .onCompatibleChange(of: isFocused) { _, focused in
            if focused && !reduceMotion { focusFeedback &+= 1 }
        }
        .alert(ToolText.text("auto_hide_platform_bar"), isPresented: $showAutoHidePlatformHint) {
            Button(ToolText.text("done"), role: .cancel) { }
        } message: { Text(ToolText.text("auto_hide_platform_bar_hint")) }
        .onDisappear { autoHidePlatformHintTask?.cancel() }
    }

    private func searchActionsPanel(
        onIncognitoTap: (() -> Void)?,
        onScanTap: (() -> Void)?
    ) -> some View {
        VStack(spacing: 0) {
            if let onIncognitoTap {
                Button {
                    showSearchActions = false
                    isFocused = false
                    focusRequest &+= 1
                    onIncognitoTap()
                } label: {
                    Label(LanguageManager.shared.localizedString(isIncognito ? "privacy_exit_incognito" : "privacy_enter_incognito"), systemImage: isIncognito ? "eye" : "eye.slash")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .frame(height: menuRowHeight)
                        .foregroundStyle(isIncognito ? privateIconColor : .primary)
                }
                .buttonStyle(HomePressButtonStyle())
            }

            if let onScanTap {
                Button {
                    showSearchActions = false
                    isFocused = false
                    focusRequest &+= 1
                    onScanTap()
                } label: {
                    Label(ToolText.text("scan_qr"), systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .frame(height: menuRowHeight)
                }
                .buttonStyle(HomePressButtonStyle())
                .accessibilityIdentifier("search.scan")
            }

            if let onRegionSelect {
                menuDivider

                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(PlatformRegion.sortedCases(preferring: selectedRegion ?? .international)) { region in
                            searchActionRow(
                                title: "\(platformStore.regionDisplayName(for: region)) (\(platformStore.visiblePlatforms(for: region).count))",
                                systemImage: selectedGroupID == nil && selectedRegion == region ? "checkmark" : nil
                            ) {
                                showSearchActions = false
                                onRegionSelect(region)
                            }
                        }

                        if let onGroupSelect {
                            ForEach(platformStore.customGroups) { group in
                                searchActionRow(
                                    title: "\(group.name) (\(platformStore.visiblePlatforms(forGroup: group).count))",
                                    systemImage: selectedGroupID == group.id ? "checkmark" : nil
                                ) {
                                    showSearchActions = false
                                    onGroupSelect(group)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: usesWallpaperGlass ? 124 : 190)

                if showPlatformBar {
                menuDivider
                Toggle(ToolText.text("auto_hide_platform_bar"), isOn: Binding(
                    get: { autoHidePlatformBar },
                    set: { enabled in
                        autoHidePlatformBar = enabled
                        autoHidePlatformHintTask?.cancel()
                        guard enabled else { return }
                        showSearchActions = false
                        autoHidePlatformHintTask = Task { @MainActor in
                            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                            guard !Task.isCancelled, autoHidePlatformBar, showPlatformBar else { return }
                            showAutoHidePlatformHint = true
                        }
                    }
                ))
                .font(.subheadline)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityIdentifier("home.auto-hide-platforms")
                }

                if let onPlatformManagementTap {
                    menuDivider
                    Button {
                        showSearchActions = false
                        DispatchQueue.main.async { onPlatformManagementTap() }
                    } label: {
                        Label(LanguageManager.shared.localizedString("platform_management"), systemImage: "slider.horizontal.3")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .frame(height: menuRowHeight)
                    }
                    .buttonStyle(HomePressButtonStyle())
                }
            }
        }
        .font(usesWallpaperGlass ? .subheadline : .body)
        .padding(.horizontal, usesWallpaperGlass ? 6 : 0)
        .frame(width: usesWallpaperGlass ? 236 : 280)
        .padding(.vertical, usesWallpaperGlass ? 8 : 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search.actions.panel")
    }

    private var menuRowHeight: CGFloat { usesWallpaperGlass ? 40 : 46 }

    private var menuDivider: some View {
        Divider().padding(.horizontal, usesWallpaperGlass ? 10 : 0)
    }

    private func searchActionRow(title: String, systemImage: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage ?? "checkmark")
                    .font(.system(size: 14, weight: .medium))
                    .opacity(systemImage == nil ? 0 : 1)
                Text(title)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(height: menuRowHeight)
            .foregroundStyle(usesWallpaperGlass && systemImage != nil ? Color.themePrimary : .primary)
            .background {
                if usesWallpaperGlass && systemImage != nil {
                    RoundedRectangle(cornerRadius: 10).fill(Color.themePrimary.opacity(0.13))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(HomePressButtonStyle())
    }
}

private struct SearchBarGeometryModifier: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17, *) { content.geometryGroup() }
        else { content }
    }
}
