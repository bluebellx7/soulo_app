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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var homeService = HomeToolbarConfigurationService.shared
    @ObservedObject private var customizations = CustomizationLibrary.shared
    @State private var draftHomeActions = Array(repeating: HomeToolbarAction.none, count: HomeToolbarConfigurationService.slotCount)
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
    @State private var draftMoreActions = BrowserToolbarConfigurationService.defaultMoreActions
    @State private var draftSize = BrowserToolbarConfigurationService.defaultSize
    @State private var selectedToolbarSlot = 0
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
                        editorPage(isMore: false).tag(Section.browsing)
                        editorPage(isMore: true).tag(Section.more)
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
            draftMoreActions = service.moreActions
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

    @ViewBuilder private func editorPage(isMore: Bool) -> some View {
        if horizontalSizeClass == .compact {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    editorPreview(isMore: isMore, compact: false)
                    actionEditor(isMore: isMore)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .accessibilityIdentifier(isMore ? "browser-toolbar.more-actions" : "browser-toolbar.browsing-actions")
        } else {
            regularEditorPage(isMore: isMore)
        }
    }

    private func regularEditorPage(isMore: Bool) -> some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 350
            VStack(alignment: .leading, spacing: 12) {
                if geometry.size.height >= 180 {
                    editorPreview(isMore: isMore, compact: compact)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                }
                ScrollView {
                    actionEditor(isMore: isMore)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 16)
                }
                .accessibilityIdentifier(isMore ? "browser-toolbar.more-actions" : "browser-toolbar.browsing-actions")
            }
        }
    }

    private func editorPreview(isMore: Bool, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact {
                Text(isMore ? ToolText.text("toolbar_more_panel") : LanguageManager.shared.localizedString("toolbar_preview"))
                    .font(.headline)
            }
            if isMore {
                morePreview(compact: compact)
            } else {
                toolbarPreview
                slotPicker
            }
        }
    }

    private func actionEditor(isMore: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !isMore {
                Text(LanguageManager.shared.localizedString("toolbar_customize_hint"))
                    .font(.footnote).foregroundStyle(.secondary)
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
                                 leadingAction: draftLeadingAction, size: draftSize)
                case .more: service.saveMoreActions(draftMoreActions)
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
            draftHomeActions = Array(repeating: .none, count: HomeToolbarConfigurationService.slotCount)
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
            selectedToolbarSlot = 0
        case .more:
            service.resetMoreActions()
            draftMoreActions = service.moreActions
            selectedMoreSlot = 0
        }
        HapticsManager.selection()
    }

    private func morePreview(compact: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 4), spacing: 4) {
            ForEach(draftMoreActions.indices, id: \.self) { index in
                let action = draftMoreActions[index]
                Button { selectedMoreSlot = index; HapticsManager.selection() } label: {
                    Group {
                        if compact {
                            Group {
                                if action == .siteInformation { BrowserChromeSymbol.icon(action.systemImage, size: 15) }
                                else { Image(systemName: action.systemImage).font(.subheadline) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 32)
                        } else {
                            BrowserMoreShortcutLabel(symbol: action.systemImage, title: action.localizedTitle,
                                tabCount: action == .tabs ? 2 : nil)
                        }
                    }
                        .contentShape(Rectangle())
                        .background(selectedMoreSlot == index ? Color.themePrimary.opacity(0.1) : .clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10).stroke(selectedMoreSlot == index ? Color.themePrimary : .clear, lineWidth: 1.5)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("browser-toolbar.more-slot.\(index)")
                .accessibilityLabel(String(format: ToolText.text("home_toolbar_slot"), index + 1) + ", " + action.localizedTitle)
            }
        }
        .padding(compact ? 6 : 10)
        .frame(maxWidth: 336)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26))
        .overlay { RoundedRectangle(cornerRadius: 26).stroke(Color.primary.opacity(0.08), lineWidth: 0.5) }
        .frame(maxWidth: .infinity)
    }

    private var draftContentScale: CGFloat { BrowserChromeLayout.toolbarContentScale(scale: draftSize) }

    private var toolbarPreview: some View {
        HStack(spacing: 4) {
            if toolbarAction(at: 0) != .none {
                previewAction(toolbarAction(at: 0), slot: 0)
            }
            if toolbarAction(at: 1) != .none {
                previewAction(toolbarAction(at: 1), slot: 1)
            }

            HStack(spacing: 0) {
                Button {
                    selectedToolbarSlot = 5; HapticsManager.selection()
                } label: {
                    BrowserChromeSymbol.icon(draftLeadingAction.systemImage, size: (draftLeadingAction == .siteInformation ? 15 : 11) * draftContentScale)
                        .frame(width: 30 * draftContentScale, height: 36 * draftSize)
                        .foregroundStyle(selectedToolbarSlot == 5 ? Color.themePrimary : .secondary)
                        .background(selectedToolbarSlot == 5 ? Color.themePrimary.opacity(0.12) : .clear, in: Capsule())
                }
                .accessibilityLabel(draftLeadingAction.localizedTitle)
                .accessibilityIdentifier("browser-toolbar.leading-preview")
                Button {
                    selectedToolbarSlot = 4; HapticsManager.selection()
                } label: {
                    HStack(spacing: 4) {
                        Text("soulo.dkluge.com").font(.system(size: 12 * draftContentScale, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                        if draftAddressAction != .none {
                            BrowserChromeSymbol.icon(draftAddressAction.systemImage, size: 11 * draftContentScale)
                        }
                    }
                    .padding(.trailing, 10).frame(maxWidth: .infinity, minHeight: 36 * draftSize)
                    .contentShape(Capsule())
                }
                .accessibilityLabel(draftAddressAction.localizedTitle)
            }
            .buttonStyle(.plain)
            .background(.thinMaterial, in: Capsule())
            .overlay {
                Capsule().stroke([4, 5].contains(selectedToolbarSlot) ? Color.themePrimary : Color.primary.opacity(0.08), lineWidth: [4, 5].contains(selectedToolbarSlot) ? 2 : 0.5)
            }

            if toolbarAction(at: 2) != .none {
                previewAction(toolbarAction(at: 2), slot: 2)
            }
            if toolbarAction(at: 3) != .none {
                previewAction(toolbarAction(at: 3), slot: 3)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }

    /// Keeps every configurable position reachable even after its visible action
    /// has been removed from the live preview and browser toolbar.
    private var slotPicker: some View {
        HStack(spacing: 8) {
            ForEach(0..<6, id: \.self) { index in
                Button {
                    selectedToolbarSlot = index
                    HapticsManager.selection()
                } label: {
                    BrowserChromeSymbol.icon(index == 5 ? BrowserToolbarAction.siteInformation.systemImage : index == 4 ? "link" : "\(index + 1).circle", size: 13)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .foregroundStyle(selectedToolbarSlot == index ? Color.themePrimary : .secondary)
                        .background(
                            selectedToolbarSlot == index
                                ? Color.themePrimary.opacity(0.12)
                                : Color.primary.opacity(0.045),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("browser-toolbar.slot.\(index)")
                .accessibilityLabel(
                    index == 5 ? LanguageManager.shared.localizedString("site_information") : index == 4
                        ? LanguageManager.shared.localizedString("browser_edit_address")
                        : "\(LanguageManager.shared.localizedString("toolbar_replace_action")) \(index + 1)"
                )
            }
        }
    }

    private func previewAction(_ action: BrowserToolbarAction, slot: Int) -> some View {
        Button {
            selectedToolbarSlot = slot
            HapticsManager.selection()
        } label: {
            ZStack {
                if action != .none {
                    if action == .tabs { TabCountSymbol(count: 2).scaleEffect(draftContentScale) }
                    else { BrowserChromeSymbol.icon(action.systemImage, size: AppControlMetrics.iconSize * draftContentScale) }
                }
            }
                .frame(width: AppControlMetrics.iconDiameter * draftSize, height: AppControlMetrics.iconDiameter * draftSize)
                .background(
                    selectedToolbarSlot == slot
                        ? Color.themePrimary.opacity(0.16)
                        : action == .none ? Color.clear : Color.primary.opacity(0.06),
                    in: Circle()
                )
                .overlay {
                    Circle().stroke(selectedToolbarSlot == slot ? Color.themePrimary : .clear, lineWidth: 1.5)
                }
                .frame(width: AppControlMetrics.minimumHitSize, height: BrowserChromeLayout.toolbarHitHeight(scale: draftSize))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.localizedTitle)
        .accessibilityIdentifier("browser-toolbar.preview-slot.\(slot)")
    }

    private func actionChoice(_ action: BrowserToolbarAction, isMore: Bool) -> some View {
        let isSelected = selectedAction(isMore: isMore) == action
        return Button {
            if isMore {
                guard draftMoreActions.indices.contains(selectedMoreSlot) else { return }
                draftMoreActions[selectedMoreSlot] = action
            } else if selectedToolbarSlot == 5 {
                draftLeadingAction = action
            } else if selectedToolbarSlot == 4 {
                draftAddressAction = action
            } else {
                guard draftActions.indices.contains(selectedToolbarSlot) else { return }
                draftActions[selectedToolbarSlot] = action
            }
            HapticsManager.selection()
        } label: {
            ToolbarActionChoiceLabel(symbol: action.systemImage, title: action.localizedTitle, isSelected: isSelected,
                tabCount: action == .tabs ? 2 : nil)
        }
        .buttonStyle(.plain)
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
            return draftMoreActions.indices.contains(selectedMoreSlot) ? draftMoreActions[selectedMoreSlot] : .none
        }
        if selectedToolbarSlot == 5 { return draftLeadingAction }
        if selectedToolbarSlot == 4 { return draftAddressAction }
        return toolbarAction(at: selectedToolbarSlot)
    }

    private func toolbarAction(at index: Int) -> BrowserToolbarAction {
        draftActions.indices.contains(index) ? draftActions[index] : .none
    }

    private func availableActions(isMore: Bool) -> [BrowserToolbarAction] {
        // Keep web PiP near the top of both pickers, without replacing a
        // user's saved slots or changing the serialized action order.
        var candidates = BrowserToolbarAction.allCases.filter { $0 != .webPiP }
        candidates.insert(.webPiP, at: 7)
        let visibleActions = candidates.filter {
            !BrowserToolbarConfigurationService.temporarilyUnavailableActions.contains($0)
                && (search.isEmpty || $0.localizedTitle.localizedCaseInsensitiveContains(search))
        }
        if isMore { return visibleActions.filter { $0 != .more } }
        if selectedToolbarSlot == 4 || selectedToolbarSlot == 5 {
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

/// Shared by the live More panel and its editor, including icon and caption metrics.
struct BrowserMoreShortcutLabel: View {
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
            Text(title).font(.system(size: 10, weight: .medium))
                .foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.center).allowsTightening(true)
                .frame(maxWidth: .infinity)
        }
        // Keep the icon row aligned when a translated caption needs a second line.
        .padding(.top, 8)
        .frame(maxWidth: .infinity, minHeight: 57, alignment: .top)
        .contentShape(Rectangle())
    }
}
