import SwiftUI

struct BrowserToolbarSettingsView: View {
    enum Section: Int, CaseIterable {
        case home, browsing, more
        @MainActor var title: String {
            switch self {
            case .home: ToolText.text("toolbar_section_home")
            case .browsing: LanguageManager.shared.localizedString("browsing")
            case .more: LanguageManager.shared.localizedString("show_more")
            }
        }
    }
    private struct SaveFeedback {
        let id = UUID()
        let section: Section
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @ObservedObject private var homeService = HomeToolbarConfigurationService.shared
    @ObservedObject private var customizations = CustomizationLibrary.shared
    @State private var draftHomeActions = HomeToolbarConfigurationService.resolve(nil)
    @State private var draftHomeLayout = HomeToolbarLayout()
    @State private var draftSharedHomeVisibility: [HomePageElement: Bool] = [:]
    @State private var draftHomeDisplay = HomeDisplayDraft()
    @State private var selection: Section
    @State private var search = ""
    @State private var hasLoadedDrafts = false
    private let startsAtHomeVisibility: Bool
    private var editsMore: Bool { selection == .more }

    init(initialSection: Section = .browsing, startsAtHomeVisibility: Bool = false) {
        _selection = State(initialValue: initialSection)
        self.startsAtHomeVisibility = startsAtHomeVisibility
    }

    @ObservedObject private var service = BrowserToolbarConfigurationService.shared
    @State private var draftActions = BrowserToolbarConfigurationService.defaultActions
    @State private var draftLeadingAction = BrowserToolbarConfigurationService.defaultLeadingAction
    @State private var draftAddressAction = BrowserToolbarConfigurationService.defaultAddressAction
    @State private var draftMoreMenu = BrowserMoreMenu()
    @State private var draftAutomaticVideo = BrowserToolbarConfigurationService.defaultAutomaticVideo
    @State private var draftAutomaticMini = BrowserToolbarConfigurationService.defaultAutomaticMini
    @State private var draftSize = BrowserToolbarConfigurationService.defaultSize
    @State private var showsPreviewHelp = false
    // Keep the four outer buttons' persisted indices and the existing accessibility IDs.
    private enum AddressSlot: Int, CaseIterable {
        case leading = 5, automatic = 6, trailing = 4
    }

    @State private var automaticExample: BrowserToolbarAction = .reload
    @State private var selectedToolbarSlot = 0
    private var editingAutomatic: Bool { selectedToolbarSlot == AddressSlot.automatic.rawValue }
    private var draftControls: BrowserAddressControls {
        BrowserAddressControls(actions: draftActions, leading: draftLeadingAction, trailing: draftAddressAction,
                               more: service.moreMenu, automaticVideo: draftAutomaticVideo)
    }
    private var previewAutomaticActions: [BrowserToolbarAction] {
        let showTools = editingAutomatic && automaticExample != .reload
        return draftControls.automaticActions(hasVideo: showTools, offersTranslation: showTools)
    }

    @State private var selectedMoreSlot = 0
    @State private var saveFeedback: SaveFeedback?
    @State private var showRestoreConfirmation = false
    @State private var helpAction: BrowserToolbarAction?
    @State private var showsCustomHomeEditor = false
    @State private var restoreHomeError: String?
    private var homeControlsCovered: Bool { selection == .home && customizations.layouts[.home] != nil }
    private var showsSaveFeedback: Bool { saveFeedback?.section == selection }
    private var saveMessage: String { LanguageManager.shared.localizedString("toolbar_saved") }

    var body: some View {
        VStack(spacing: 0) {
            Picker(ToolText.text("toolbar_settings"), selection: $selection) {
                ForEach(Section.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .accessibilityIdentifier("browser-toolbar.section")

            ZStack {
                VStack(spacing: 0) {
                    TabView(selection: $selection) {
                        HomeToolbarEditor(draft: $draftHomeActions, layout: $draftHomeLayout,
                                          sharedVisibility: $draftSharedHomeVisibility, displayDraft: $draftHomeDisplay,
                                          startsAtVisibility: startsAtHomeVisibility)
                            .tag(Section.home)
                        browsingEditorPage.tag(Section.browsing)
                        moreEditorPage.tag(Section.more)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .overlay(alignment: .bottom) {
                        if showsSaveFeedback { saveFeedbackNotice }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsSaveFeedback)

                    bottomActionBar
                }
                .disabled(homeControlsCovered)
                .allowsHitTesting(!homeControlsCovered)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(homeControlsCovered)
                if homeControlsCovered { customHomeNotice }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        // Anchor the shared footer to the sheet edge across all three tabs.
        .ignoresSafeArea(.container, edges: .bottom)
        .navigationTitle(ToolText.text("toolbar_settings"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(item: $helpAction) { action in
            Alert(title: Text(action.localizedTitle), message: Text(action.usage ?? ""),
                  dismissButton: .default(Text(ToolText.text("done"))))
        }
        .navigationDestination(isPresented: $showsCustomHomeEditor) {
            CustomizationEditorView(module: .home)
        }
        .onAppear {
            guard !hasLoadedDrafts else { return }
            hasLoadedDrafts = true
            draftHomeActions = homeService.actions
            draftHomeLayout = homeService.layout
            draftActions = service.actions
            draftAddressAction = service.addressAction
            draftLeadingAction = service.leadingAction
            draftSize = service.size
            draftAutomaticVideo = service.automaticVideo
            draftAutomaticMini = service.automaticMini
            draftMoreMenu = service.moreMenu
            selectedToolbarSlot = 0
            selectedMoreSlot = 0
        }
        .task(id: saveFeedback?.id) {
            guard let id = saveFeedback?.id else { return }
            do { try await Task.sleep(for: .seconds(voiceOverEnabled ? 6 : 3)) } catch { return }
            if saveFeedback?.id == id { saveFeedback = nil }
        }
        .alert(
            editsMore ? ToolText.text("toolbar_restore") : LanguageManager.shared.localizedString("toolbar_restore_confirm_title"),
            isPresented: $showRestoreConfirmation
        ) {
            Button(
                ToolText.text("toolbar_restore"),
                role: .destructive
            ) {
                restoreDefaults()
            }
            Button(LanguageManager.shared.localizedString("cancel"), role: .cancel) {}
        } message: {
            if !editsMore { Text(LanguageManager.shared.localizedString("toolbar_restore_confirm_message")) }
        }
        .alert(AppLocalization.string("error"), isPresented: Binding(
            get: { restoreHomeError != nil }, set: { if !$0 { restoreHomeError = nil } }
        )) {
            Button(AppLocalization.string("done"), role: .cancel) { restoreHomeError = nil }
        } message: { Text(restoreHomeError ?? "") }
    }

    private var customHomeNotice: some View {
        ViewThatFits(in: .vertical) {
            customHomeNoticeContent
            ScrollView { customHomeNoticeContent }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-toolbar.custom-home-notice")
    }

    private var customHomeNoticeContent: some View {
        VStack(spacing: 12) {
            Image(systemName: "house")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.themePrimary)
                .frame(width: 54, height: 54)
                .background(Color.themePrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 17))
                .accessibilityHidden(true)
            Text(CustomizationText.text("active_home_notice"))
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(CustomizationText.text("active_home_explanation"))
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 10) {
                Button {
                    showsCustomHomeEditor = true
                } label: {
                    Label(CustomizationText.text("edit_custom_home"), systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("home-toolbar.edit-custom-home")
                Button {
                    do {
                        try customizations.restore(.home, preservingDraft: true)
                        HapticsManager.success()
                        AppAccessibility.announce(CustomizationText.text("restored"))
                    } catch { restoreHomeError = error.localizedDescription }
                } label: {
                    Label(CustomizationText.text("restore_home"), systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("home-toolbar.restore-system-home")
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 320)
        .frame(maxWidth: .infinity)
    }

    private var browsingEditorPage: some View {
        GeometryReader { geometry in
            let pinsPreview = geometry.size.height >= 280
            VStack(alignment: .leading, spacing: 12) {
                if pinsPreview {
                    browsingPreview(compact: geometry.size.height < 350)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                }
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if !pinsPreview { browsingPreview(compact: true) }
                            Group {
                                if editingAutomatic { automaticSettings }
                                else { actionEditor(isMore: false) }
                            }
                            .id("browser-toolbar.editor")
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 16)
                    }
                    .accessibilityIdentifier("browser-toolbar.browsing-actions")
                    .onCompatibleChange(of: selectedToolbarSlot) { _, slot in
                        // The pinned preview stays tappable even deep in the action list.
                        if pinsPreview && slot == AddressSlot.automatic.rawValue {
                            reader.scrollTo("browser-toolbar.editor", anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private func browsingPreview(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact {
                HStack(spacing: 4) {
                    Text(LanguageManager.shared.localizedString("toolbar_preview")).font(.headline)
                    Button { showsPreviewHelp = true } label: {
                        Image(systemName: "info.circle").font(.subheadline)
                            .frame(width: 32, height: 28).contentShape(Rectangle())
                    }
                    .accessibilityLabel(LanguageManager.shared.localizedString("toolbar_customize_hint"))
                    .alert(LanguageManager.shared.localizedString("toolbar_preview"), isPresented: $showsPreviewHelp) {
                        Button(ToolText.text("done"), role: .cancel) {}
                    } message: {
                        Text(LanguageManager.shared.localizedString("toolbar_customize_hint"))
                    }
                }
            }
            toolbarPreview
            slotPicker
        }
    }

    private var moreEditorPage: some View {
        GeometryReader { geometry in
            // Unpin on short windows or while typing so the replacement list
            // stays reachable without remounting its focused search field.
            let pinsPreview = geometry.size.height >= CGFloat(draftMoreMenu.layout.rows) * 64 + 280
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: pinsPreview ? [.sectionHeaders] : []) {
                    SwiftUI.Section {
                        actionEditor(isMore: true).padding(.bottom, 16)
                    } header: {
                        VStack(spacing: 8) {
                            HStack {
                                Text(ToolText.text("toolbar_more_panel")).font(.headline)
                                Spacer(minLength: 8)
                                moreLayoutMenu
                            }
                            morePreview
                        }
                        .padding(.bottom, 12)
                        .background(Color(uiColor: .systemGroupedBackground))
                    }
                }
                .padding(.horizontal, 20)
            }
            .accessibilityIdentifier("browser-toolbar.more-actions")
        }
    }

    private var moreLayoutMenu: some View {
        Menu {
            Picker(ToolText.text("toolbar_more_panel"), selection: Binding(
                get: { draftMoreMenu.layout },
                set: { layout in
                    guard draftMoreMenu.layout != layout else { return }
                    draftMoreMenu.resize(to: layout)
                    selectedMoreSlot = min(selectedMoreSlot, layout.capacity - 1)
                    saveFeedback = nil
                    HapticsManager.selection()
                }
            )) {
                ForEach(BrowserMoreMenuLayout.allCases, id: \.self) { layout in
                    Text(layout.title).tag(layout)
                        .accessibilityIdentifier("browser-toolbar.layout." + layout.rawValue)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Text(draftMoreMenu.layout.title).font(.subheadline.weight(.medium))
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
            }
            .foregroundStyle(Color.themePrimary)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color.themePrimary.opacity(0.1), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("browser-toolbar.more-layout")
    }

    private var automaticSettings: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker(ToolText.text("auto"), selection: $automaticExample) {
                Text(ToolText.text("browser_pull_refresh")).tag(BrowserToolbarAction.reload)
                ForEach(BrowserAddressControls.pairedActions) { action in
                    Text(action.compactTitle).tag(action)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("browser-toolbar.automatic-example")
            if automaticExample == .pageVideo {
                videoSettings
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if automaticExample == .reload {
                        automaticSettingLabel("browser_pull_refresh", icon: BrowserToolbarAction.reload.systemImage, color: .themePrimary)
                        automaticHint("toolbar_auto_reload_hint", BrowserToolbarAction.reload.localizedTitle)
                            .accessibilityIdentifier("browser-toolbar.reload-hint")
                    } else {
                        automaticSettingLabel("toolbar_short_translate", icon: BrowserAddressControls.translationSymbol, color: .teal)
                        automaticHint("toolbar_auto_translation_hint")
                            .accessibilityIdentifier("browser-toolbar.translation-hint")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }

    private func automaticHint(_ key: String, _ arguments: CVarArg...) -> some View {
        let text = ToolText.text(key)
        return Text(arguments.isEmpty ? text : String(format: text, arguments: arguments))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var videoSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: $draftAutomaticVideo) {
                automaticSettingLabel("toolbar_auto_video", icon: BrowserToolbarAction.pageVideo.systemImage, color: .themePrimary)
            }
            .accessibilityIdentifier("browser-toolbar.auto-video")
            .padding(.top, 14)
            automaticHint("toolbar_auto_video_hint")
                .padding(.top, 6).padding(.bottom, 14)
            Divider()
            Toggle(isOn: $draftAutomaticMini) {
                automaticSettingLabel("toolbar_auto_mini", icon: "pip.enter", color: .indigo)
            }
            .accessibilityIdentifier("browser-toolbar.auto-mini")
            .padding(.top, 14)
            automaticHint("toolbar_auto_mini_hint")
                .padding(.top, 6).padding(.bottom, 14)
        }
        .tint(Color.themePrimary)
        .padding(.horizontal, 14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func automaticSettingLabel(_ title: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 30, height: 30)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Text(ToolText.text(title)).font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func actionEditor(isMore: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !isMore {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        toolbarPresets.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        toolbarSizeSlider.frame(minWidth: 132, maxWidth: 200)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        toolbarPresets
                        toolbarSizeSlider
                    }
                }
            }

            HStack {
                Text(LanguageManager.shared.localizedString("toolbar_replace_action"))
                    .font(.headline)
                Spacer()
                Text(selectedAction(isMore: isMore).localizedTitle)
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }
            ToolbarActionSearchField(query: $search, identifier: "browser-toolbar.action-search")
            LazyVGrid(columns: ToolbarActionPickerLayout.columns, spacing: 10) {
                ForEach(availableActions(isMore: isMore)) { action in
                    actionChoice(action, isMore: isMore)
                }
            }
            if !isMore {
                Divider().padding(.top, 8)
                IllustratedFeatureIntro(
                    scene: .tabSwipe,
                    message: FeatureText.text("tab_swipe_illustrated_hint"),
                    accessibilityID: "gesture-guide.IllustrationTabSwipe",
                    height: 178
                )
                .padding(.top, 6)
            }
        }
    }

    private var toolbarPresets: some View {
        Menu {
            Button(FeatureText.text("Standard")) { applyPreset([.home, .back, .tabs, .more], address: .darkMode) }
            Button(FeatureText.text("Browsing")) { applyPreset([.back, .forward, .tabs, .more], address: .reload) }
            Button(FeatureText.text("Reading")) { applyPreset([.back, .readerMode, .bookmark, .more], address: .darkMode) }
            Button(FeatureText.text("Media")) { applyPreset([.back, .resources, .downloads, .more], address: .reload) }
        } label: { Label(FeatureText.text("Toolbar presets"), systemImage: "rectangle.3.group") }
        .accessibilityIdentifier("browser-toolbar.presets")
    }

    private var toolbarSizeSlider: some View {
        let title = FeatureText.text("browser_toolbar_size")
        let percent = draftSize.formatted(.percent.precision(.fractionLength(0)))
        return VStack(spacing: 1) {
            HStack(spacing: 6) {
                Text(title)
                Spacer(minLength: 0)
                Text(percent).monospacedDigit()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            AppSlider(value: $draftSize, in: BrowserToolbarConfigurationService.sizeRange, step: 0.05) {
                Text(title)
            }
            .tint(.themePrimary)
            .accessibilityValue(percent)
            .accessibilityIdentifier("browser-toolbar.size")
        }
    }

    private var bottomActionBar: some View {
        AdaptiveActionRow(spacing: 12) {
            Button {
                showRestoreConfirmation = true
            } label: {
                Label(ToolText.text("toolbar_restore"), systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(CompactActionButtonStyle(fillsHeight: true))
            .accessibilityIdentifier("toolbar.restore")

            Button {
                // Saving one section must not persist pending edits in another.
                switch selection {
                case .home: saveHomeDraft()
                case .browsing:
                    service.save(actions: draftActions, addressAction: draftAddressAction,
                                 leadingAction: draftLeadingAction, size: draftSize, automaticVideo: draftAutomaticVideo,
                                 automaticMini: draftAutomaticMini)
                case .more: service.saveMoreMenu(draftMoreMenu)
                }
                saveFeedback = SaveFeedback(section: selection)
                AppAccessibility.announce(saveMessage)
                HapticsManager.success()
            } label: {
                Label(LanguageManager.shared.localizedString(showsSaveFeedback ? "web_capture_saved" : "save"),
                      systemImage: showsSaveFeedback ? "checkmark.circle.fill" : "checkmark")
                    .contentTransition(.opacity)
            }
            .buttonStyle(CompactActionButtonStyle(prominent: true, fillsHeight: true))
            .accessibilityIdentifier(selection == .home ? "home-toolbar.save" : "browser-toolbar.save")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsSaveFeedback)
    }

    private var saveFeedbackNotice: some View {
        Label {
            Text(saveMessage)
        } icon: {
            Image(systemName: "checkmark.circle.fill")
        }
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(uiColor: .label), in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("toolbar.saved")
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    private func applyPreset(_ actions: [BrowserToolbarAction], address: BrowserToolbarAction) {
        draftActions = actions; draftAddressAction = address; draftLeadingAction = .siteInformation; selectedToolbarSlot = 0
        HapticsManager.selection()
    }

    private func saveHomeDraft() {
        homeService.save(draftHomeActions, layout: draftHomeLayout, sharedVisibility: draftSharedHomeVisibility,
                         headingTexts: draftHomeDisplay.headingTexts)
        draftHomeLayout = homeService.layout
        draftSharedHomeVisibility.removeAll()
        if let enabled = draftHomeDisplay.liveActivityEnabled { LiveActivityService.shared.setEnabled(enabled) }
        draftHomeDisplay = HomeDisplayDraft()
    }

    private func restoreDefaults() {
        saveFeedback = nil
        switch selection {
        case .home:
            draftHomeDisplay = HomeDisplayDraft()
            draftHomeActions = HomeToolbarConfigurationService.resolve(nil)
            draftHomeLayout = HomeToolbarLayout()
            draftSharedHomeVisibility = Dictionary(uniqueKeysWithValues: HomePageElement.allCases.compactMap { element in
                element.sharedPreferenceKey.map { _ in (element, element.defaultVisibility) }
            })
            saveHomeDraft()
        case .browsing:
            service.reset()
            draftActions = service.actions
            draftAddressAction = service.addressAction
            draftLeadingAction = service.leadingAction
            draftSize = service.size
            draftAutomaticVideo = service.automaticVideo
            draftAutomaticMini = service.automaticMini
            selectedToolbarSlot = 0
        case .more:
            service.resetMoreActions()
            draftMoreMenu = service.moreMenu
            selectedMoreSlot = 0
        }
        HapticsManager.selection()
    }

    private var morePreview: some View {
        let menu = draftMoreMenu
        let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: menu.layout.columns)
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(menu.visibleActions.indices, id: \.self) { index in
                let action = menu.slots[index]
                Button { selectedMoreSlot = index; HapticsManager.selection() } label: {
                    BrowserMoreShortcutLabel(symbol: action.systemImage, title: action.compactTitle,
                                             tabCount: action == .tabs ? 2 : nil)
                        .background(selectedMoreSlot == index ? Color.themePrimary.opacity(0.1) : .clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10).stroke(selectedMoreSlot == index ? Color.themePrimary : .clear, lineWidth: 1.5)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("browser-toolbar.more-slot.\(index)")
                .accessibilityLabel(String(format: ToolText.text("home_toolbar_slot"), index + 1) + ", " + action.localizedTitle)
                .accessibilityAddTraits(selectedMoreSlot == index ? .isSelected : [])
            }
        }
        .padding(10)
        .frame(maxWidth: menu.layout.panelWidth + 16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26))
        .overlay { RoundedRectangle(cornerRadius: 26).stroke(Color.primary.opacity(0.08), lineWidth: 0.5) }
        .frame(maxWidth: .infinity)
    }

    private var draftContentScale: CGFloat { BrowserChromeLayout.toolbarContentScale(scale: draftSize) }

    private var toolbarPreview: some View {
        // A second example icon and a large toolbar can leave no room for the host
        // on compact screens. Fit the whole preview without changing the saved size.
        let inset: CGFloat = 8
        let sideButtons = CGFloat(draftActions.filter { $0 != .none }.count)
        let outside = sideButtons * (BrowserChromeLayout.toolbarButtonWidth(scale: draftSize) + BrowserChromeLayout.toolbarItemSpacing)
        let inside = 2 * previewAddressButtonWidth + CGFloat(previewAutomaticActions.count) * previewAutomaticButtonWidth
        let minimum = outside + inside + 2 * inset + AppControlMetrics.minimumHitSize
        return GeometryReader { bounds in
            let layoutWidth = max(bounds.size.width, minimum)
            previewButtons
                .padding(.horizontal, inset)
                .frame(width: layoutWidth)
                .scaleEffect(bounds.size.width / layoutWidth)
                .frame(width: bounds.size.width, height: bounds.size.height)
        }
        .frame(height: BrowserChromeLayout.toolbarHitHeight(scale: draftSize))
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }

    private var previewAddressButtonWidth: CGFloat { min(BrowserChromeLayout.toolbarPillHeight(scale: draftSize), 32) }
    private var previewAutomaticButtonWidth: CGFloat { BrowserChromeLayout.addressSlotWidth }

    private var previewButtons: some View {
        HStack(spacing: BrowserChromeLayout.toolbarItemSpacing) {
            if toolbarAction(at: 0) != .none {
                previewAction(toolbarAction(at: 0), slot: 0)
            }
            if toolbarAction(at: 1) != .none {
                previewAction(toolbarAction(at: 1), slot: 1)
            }

            HStack(spacing: 0) {
                addressPreviewButton(.leading)
                Button {
                    selectToolbarSlot(AddressSlot.trailing.rawValue)
                } label: {
                    Text(CustomMarketConfiguration.productionWebsite.host ?? AppConstants.appName)
                        .font(.system(size: 12 * draftContentScale, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: BrowserChromeLayout.toolbarPillHeight(scale: draftSize))
                        .contentShape(Rectangle())
                }
                .accessibilityHidden(true)
                .layoutPriority(-1)
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 0.5, height: 16)
                ForEach(previewAutomaticActions) { action in
                    automaticPreviewButton(action, selected: editingAutomatic && automaticExample == action)
                }
                addressPreviewButton(.trailing)
            }
            .buttonStyle(.plain)
            .background(.thinMaterial, in: Capsule())
            .layoutPriority(-1)
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

            if toolbarAction(at: 2) != .none {
                previewAction(toolbarAction(at: 2), slot: 2)
            }
            if toolbarAction(at: 3) != .none {
                previewAction(toolbarAction(at: 3), slot: 3)
            }
        }
    }

    private func automaticPreviewButton(_ action: BrowserToolbarAction, selected: Bool) -> some View {
        Button {
            automaticExample = action
            if !editingAutomatic { selectToolbarSlot(AddressSlot.automatic.rawValue) }
        } label: {
            Image(systemName: action == .translate ? BrowserAddressControls.translationSymbol : action.systemImage)
                .font(.system(size: (action == .pageVideo ? 15 : 12) * draftContentScale, weight: .medium))
                .frame(width: previewAutomaticButtonWidth, height: previewAutomaticButtonWidth)
                .foregroundStyle(selected ? Color.themePrimary : Color.secondary)
                .background { selectionRing(selected) }
                .frame(height: BrowserChromeLayout.toolbarPillHeight(scale: draftSize))
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("browser-toolbar.automatic-preview." + action.rawValue)
        .accessibilityLabel(action.localizedTitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func highlightsPreview(_ action: BrowserToolbarAction, slot: Int) -> Bool {
        selectedToolbarSlot == slot || (editingAutomatic && automaticExample != .reload && automaticExample == action)
    }

    private func addressPreviewButton(_ position: AddressSlot) -> some View {
        let slot = position.rawValue
        let action = toolbarAction(at: slot)
        let selected = highlightsPreview(action, slot: slot)
        let side = BrowserChromeLayout.toolbarPillHeight(scale: draftSize)
        return Button {
            selectToolbarSlot(slot)
        } label: {
            BrowserChromeSymbol.icon(action.systemImage, size: (action == .siteInformation ? 15 : 12) * draftContentScale)
                .foregroundStyle(selected ? Color.themePrimary : action == .none ? Color.secondary : Color.primary)
                .frame(width: previewAddressButtonWidth, height: side)
                .background { selectionRing(selected, inset: 2) }
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(action.localizedTitle)
        .accessibilityIdentifier(position == .leading ? "browser-toolbar.leading-preview" : "browser-toolbar.trailing-preview")
    }

    private func selectionRing(_ selected: Bool, inset: CGFloat = 0) -> some View {
        Circle()
            .fill(Color.themePrimary.opacity(0.13))
            .overlay { Circle().strokeBorder(Color.themePrimary, lineWidth: 1.5) }
            .padding(inset)
            .opacity(selected ? 1 : 0)
            .allowsHitTesting(false)
    }

    /// Keeps every configurable position reachable even after its visible action
    /// has been removed from the live preview and browser toolbar.
    private var slotPicker: some View {
        HStack(spacing: 6) {
            // Keep the stored slot IDs, but follow the preview across the address field.
            ForEach([0, 1] + AddressSlot.allCases.map(\.rawValue) + [2, 3], id: \.self) { index in
                let isAddress = AddressSlot(rawValue: index) != nil
                let automatic = index == AddressSlot.automatic.rawValue
                let action = toolbarAction(at: index)
                let selected = selectedToolbarSlot == index
                Button {
                    selectToolbarSlot(index)
                } label: {
                    Group {
                        if automatic {
                            ViewThatFits(in: .horizontal) {
                                Text(ToolText.text("auto")).font(.caption.weight(.semibold)).fixedSize().padding(.horizontal, 4)
                                Image(systemName: "sparkles").font(.subheadline)
                            }
                        } else {
                            BrowserChromeSymbol.icon(isAddress ? action.systemImage : "\(index + 1).circle", size: 14)
                        }
                    }
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .background(selected ? Color.themePrimary : Color.primary.opacity(0.045), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("browser-toolbar.slot.\(index)")
                .accessibilityLabel(automatic ? ToolText.text("auto") : isAddress ? action.localizedTitle :
                    "\(LanguageManager.shared.localizedString("toolbar_replace_action")) \(index + 1)")
            }
        }
    }

    private func selectToolbarSlot(_ slot: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            selectedToolbarSlot = slot
        }
        HapticsManager.selection()
    }

    private func previewAction(_ action: BrowserToolbarAction, slot: Int) -> some View {
        let highlighted = highlightsPreview(action, slot: slot)
        return Button {
            selectToolbarSlot(slot)
        } label: {
            ZStack {
                if action != .none {
                    if action == .tabs { TabCountSymbol(count: 2).scaleEffect(draftContentScale) }
                    else { BrowserChromeSymbol.icon(action.systemImage, size: AppControlMetrics.iconSize * draftContentScale) }
                }
            }
                .frame(width: BrowserChromeLayout.toolbarButtonDiameter(scale: draftSize), height: BrowserChromeLayout.toolbarButtonDiameter(scale: draftSize))
                .foregroundStyle(highlighted ? Color.themePrimary : Color.primary)
                .background(Color.primary.opacity(highlighted ? 0 : 0.06), in: Circle())
                .background { selectionRing(highlighted) }
                .browserToolbarButtonSlot(scale: draftSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.localizedTitle)
        .accessibilityAddTraits(selectedToolbarSlot == slot ? .isSelected : [])
        .accessibilityIdentifier("browser-toolbar.preview-slot.\(slot)")
    }

    private func actionChoice(_ action: BrowserToolbarAction, isMore: Bool) -> some View {
        let isSelected = selectedAction(isMore: isMore) == action
        return Button {
            if isMore {
                draftMoreMenu.replace(at: selectedMoreSlot, with: action)
                saveFeedback = nil
            } else if selectedToolbarSlot == AddressSlot.leading.rawValue {
                draftLeadingAction = action
            } else if selectedToolbarSlot == AddressSlot.trailing.rawValue {
                draftAddressAction = action
            } else {
                guard draftActions.indices.contains(selectedToolbarSlot) else { return }
                draftActions[selectedToolbarSlot] = action
            }
            HapticsManager.selection()
        } label: {
            ToolbarActionChoiceLabel(symbol: action.systemImage, title: action.compactTitle, isSelected: isSelected,
                tabCount: action == .tabs ? 2 : nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.localizedTitle)
        .accessibilityIdentifier(selection == (isMore ? .more : .browsing) ? "browser-toolbar.action.\(action.rawValue)" : "browser-toolbar.inactive-action.\(action.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if action.usage != nil {
                Button { helpAction = action } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 20, height: 20)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                        // Keep the larger tap target inside the grid's 10-point gap.
                        .frame(width: 34, height: 34, alignment: .topTrailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.themePrimary)
                .accessibilityLabel(action.localizedTitle + " · " + AppLocalization.string("toolbar_usage"))
                .accessibilityIdentifier("browser-toolbar.help.\(action.rawValue)")
                .padding([.top, .trailing], -7)
            }
        }
    }

    private func selectedAction(isMore: Bool) -> BrowserToolbarAction {
        if isMore {
            return draftMoreMenu.visibleActions.indices.contains(selectedMoreSlot) ? draftMoreMenu.slots[selectedMoreSlot] : .none
        }
        return toolbarAction(at: selectedToolbarSlot)
    }

    private func toolbarAction(at index: Int) -> BrowserToolbarAction {
        switch AddressSlot(rawValue: index) {
        case .automatic: return automaticExample
        case .leading: return draftLeadingAction
        case .trailing: return draftAddressAction
        case nil: return draftActions.indices.contains(index) ? draftActions[index] : .none
        }
    }

    private func availableActions(isMore: Bool) -> [BrowserToolbarAction] {
        // Keep web PiP near the top of both pickers, without replacing a
        // user's saved slots or changing the serialized action order.
        var candidates = BrowserToolbarAction.allCases.filter { $0 != .webPiP }
        candidates.insert(.webPiP, at: 7)
        let visibleActions = candidates.filter {
            !BrowserToolbarConfigurationService.temporarilyUnavailableActions.contains($0)
                && $0.matchesToolbarSearch(search)
        }
        if isMore { return visibleActions.filter { $0 != .more } }
        if AddressSlot(rawValue: selectedToolbarSlot) != nil {
            return visibleActions.filter { ![.more, .tabs].contains($0) }
        }
        return visibleActions
    }
}

private extension BrowserToolbarAction {
    @MainActor var usage: String? {
        switch self {
        case .webPiP: AppLocalization.string("toolbar_help_pip") + "\n\n" + AppLocalization.string("web_pip_hint")
        case .tabs: FeatureText.text("tab_swipe_illustrated_hint")
        case .blockImages: ToolText.text("browser_image_free_desc")
        case .keepScreenAwake: ToolText.text("screen_keep_awake_desc")
        case .pageVideo: ToolText.text("toolbar_auto_video_hint")
        case .videoTools: ToolText.text("video_show_tools_desc")
        case .wifiTransfer: ToolText.text("start_transfer") + "\n" + ToolText.text("wifi_hint")
        case .privateBrowsing: AppLocalization.string("privacy_incognito_desc")
        case .screenshot:
            ["web_capture_viewport", "web_capture_full_page", "web_capture_pdf", "web_capture_offline"]
                .map { AppLocalization.string($0) }.joined(separator: " · ") + "\n\n" + AppLocalization.string("web_capture_live_text_hint")
        default: nil
        }
    }
}

// Both toolbar editors use the same four-column picker and selection treatment.
enum ToolbarActionPickerLayout {
    static var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 10), count: 4) }
}

struct ToolbarActionSearchField: View {
    @Binding var query: String
    let identifier: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(LanguageManager.shared.localizedString("search"), text: $query)
                .accessibilityIdentifier(identifier)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(LanguageManager.shared.localizedString("accessibility_clear_search"))
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ToolbarActionChoiceLabel: View {
    let symbol: String
    let title: String
    let isSelected: Bool
    var tabCount: Int?
    @ScaledMetric(relativeTo: .caption) private var titleHeight: CGFloat = 32
    var body: some View {
        VStack(spacing: 7) {
            Group {
                if let tabCount { TabCountSymbol(count: tabCount) }
                else { BrowserChromeSymbol.icon(symbol, size: 17) }
            }.frame(height: 22)
            Text(title)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .frame(height: titleHeight)
        }
        .foregroundStyle(isSelected ? Color.themePrimary : .primary)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
        .padding(.vertical, 10)
        .frame(minHeight: 82)
        .background(isSelected ? Color.themePrimary.opacity(0.12) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isSelected ? Color.themePrimary.opacity(0.75) : Color.primary.opacity(0.06), lineWidth: isSelected ? 1.5 : 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

extension BrowserMoreMenuLayout {
    var panelWidth: CGFloat { columns == 5 ? 380 : 320 }

    @MainActor var title: String {
        String(format: ToolText.text("toolbar_more_dimensions"), rows, columns)
    }
}

/// Shared by the live More panel and its editor, including icon and caption metrics.
struct BrowserMoreShortcutLabel: View {
    static let minimumHeight: CGFloat = 57
    static let fontSize: CGFloat = 10
    let symbol: String
    let title: String
    var tabCount: Int?
    var tint: Color = .primary

    var body: some View {
        VStack(spacing: 5) {
            Group {
                if let tabCount { TabCountSymbol(count: tabCount) }
                else { BrowserChromeSymbol.icon(symbol, size: 19, weight: .regular) }
            }
            .foregroundStyle(tint).frame(height: 23)
            Text(title).font(.system(size: Self.fontSize, weight: .medium))
                .foregroundStyle(.primary).lineLimit(1).allowsTightening(true)
                .frame(maxWidth: .infinity)
        }
        // Keep the icon row aligned when a translated caption needs a second line.
        .padding(.top, 8)
        .frame(maxWidth: .infinity, minHeight: Self.minimumHeight, alignment: .top)
        .contentShape(Rectangle())
    }
}
