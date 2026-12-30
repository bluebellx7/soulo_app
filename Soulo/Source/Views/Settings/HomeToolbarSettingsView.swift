import SwiftUI

/// Keep existing shortcuts and search routes opening the Home section.
struct HomeToolbarSettingsView: View {
    var startsAtVisibility = false
    var body: some View { BrowserToolbarSettingsView(initialSection: .home, startsAtHomeVisibility: startsAtVisibility) }
}

struct HomeDisplayDraft {
    var headingTexts: [HomeHeading: String] = [:]
    var liveActivityEnabled: Bool?
}

/// Home commits immediately. The toolbar editor keeps the same change in its draft.
struct HomeHeadingEditor: View {
    let field: HomeHeading
    let save: (String) -> Void
    @State private var text: String
    @State private var contentHeight: CGFloat = 230
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutDirection) private var direction

    init(field: HomeHeading, initialText: String, save: @escaping (String) -> Void) {
        self.field = field
        self.save = save
        _text = State(initialValue: initialText)
    }

    private var hint: String {
        let path = ["toolbar_settings", "toolbar_section_home", "home_toolbar_visibility"]
            .map { ToolText.text($0) }.joined(separator: direction == .rightToLeft ? " ‹ " : " › ")
        return String(format: ToolText.text("home_heading_clear_hint"), path)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .frame(width: 44, height: 44)
                            .background(.secondary.opacity(0.12), in: Circle())
                    }
                    .accessibilityLabel(LText("cancel"))
                    .accessibilityIdentifier("home-toolbar.heading.cancel")
                    Text(LText(field == .title ? "edit_title" : "edit_subtitle"))
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    Button { save(text) } label: {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.accentColor, in: Circle())
                    }
                    .accessibilityLabel(LText("save"))
                    .accessibilityIdentifier("home-toolbar.heading.done")
                }
                .font(.system(size: 17, weight: .semibold))
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 0) {
                        TextField(ToolText.text("home_toolbar_visibility_" + field.rawValue), text: $text)
                            .focused($focused)
                            .submitLabel(.done)
                            .onSubmit { save(text) }
                            .padding(.vertical, 14)
                            .accessibilityIdentifier("home-toolbar.heading.input")
                        if !text.isEmpty {
                            Button { text = ""; focused = true } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(LText("clear_all"))
                            .accessibilityIdentifier("home-toolbar.heading.clear")
                        }
                    }
                    .padding(.leading, 16).padding(.trailing, 4)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16).strokeBorder(.tint.opacity(focused ? 0.45 : 0), lineWidth: 1)
                    }
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("home-toolbar.heading.hint")
                }
                Button { save(field.defaultText) } label: {
                    Label(LText("platform_reset_defaults"), systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 4)
                .accessibilityIdentifier("home-toolbar.heading.reset")
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { contentHeight = $0 }
        }
        .presentationDetents([.height(contentHeight)])
        .presentationDragIndicator(.hidden)
        .compatiblePresentationBackground(.regularMaterial)
        .appPresentationAppearance()
        .onAppear { focused = true }
    }
}

struct HomeToolbarEditor: View {
    @Binding var draft: [HomeToolbarAction]
    @Binding var layout: HomeToolbarLayout
    @State private var managingQuickLinks = false
    @Binding var sharedVisibility: [HomePageElement: Bool]
    @Binding var displayDraft: HomeDisplayDraft
    @EnvironmentObject private var tabManager: TabManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var direction
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var visibilityIconHeight: CGFloat = 17
    @ScaledMetric(relativeTo: .caption) private var visibilityLabelHeight: CGFloat = 31
    @ScaledMetric(relativeTo: .caption2) private var badgeFontSize: CGFloat = 10
    @ObservedObject private var wallpaper = WallpaperManager.shared
    @AppStorage(HomeHeading.title.preferenceKey) private var storedTitle = HomeHeading.title.defaultText
    @AppStorage(HomeHeading.subtitle.preferenceKey) private var storedSubtitle = HomeHeading.subtitle.defaultText
    @AppStorage(LiveActivityService.enabledKey) private var storedLiveActivityEnabled = LiveActivityService.defaultEnabled
    @AppStorage(HomePageElement.bookmarksKey) private var showsBookmarks = HomePageElement.bookmarks.defaultVisibility
    @AppStorage(HomePageElement.recentSearchesKey) private var showsRecentSearches = HomePageElement.recentSearches.defaultVisibility
    @State private var section: Section
    @State private var headingEditor: HomeHeading?
    @State private var choiceSlot: Int?
    @State private var search = ""
    @State private var previewExamplesHeight: CGFloat = 0
    @State private var wallpaperFrame: CGRect = .zero
    @GestureState private var placementDrag: CGSize = .zero
    @GestureState private var reorderDrag: ReorderDrag?

    init(draft: Binding<[HomeToolbarAction]>, layout: Binding<HomeToolbarLayout>,
         sharedVisibility: Binding<[HomePageElement: Bool]>, displayDraft: Binding<HomeDisplayDraft>,
         startsAtVisibility: Bool) {
        _draft = draft
        _layout = layout
        _sharedVisibility = sharedVisibility
        _displayDraft = displayDraft
        _section = State(initialValue: startsAtVisibility ? .visibility : .buttons)
    }

    private enum Section: String, CaseIterable {
        case buttons, visibility, position

        @MainActor var label: String {
            ToolText.text("home_toolbar_" + rawValue)
        }
        var icon: String {
            switch self {
            case .position: "arrow.up.left.and.down.right"
            case .buttons: "square.grid.2x2"
            case .visibility: "eye"
            }
        }
    }

    private struct ReorderDrag {
        let slot: Int
        let offset: CGSize
    }

    private var wallpaperAppearance: WallpaperAppearance { WallpaperAppearance(colorScheme) }
    private var usesDarkInk: Bool { wallpaper.prefersDarkForeground(for: wallpaperAppearance) }
    private var previewInk: Color { usesDarkInk ? Color(hex: "242635") : .white }
    private var title: String { headingText(.title) }
    private var subtitle: String { headingText(.subtitle) }
    private var liveActivityEnabled: Bool { displayDraft.liveActivityEnabled ?? storedLiveActivityEnabled }

    private func headingText(_ field: HomeHeading) -> String {
        displayDraft.headingTexts[field] ?? (field == .title ? storedTitle : storedSubtitle)
    }

    private func headingLabel(_ field: HomeHeading) -> String {
        LText(field == .title ? "edit_title" : "edit_subtitle")
    }

    var body: some View {
        GeometryReader { geometry in
            let panelHeight = min(176, max(0, geometry.size.height - 60) * 0.46)
            VStack(spacing: 8) {
                preview
                    .frame(maxHeight: .infinity)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("home-toolbar.preview")
                sectionPicker
                ScrollView {
                    sectionControls
                }
                .frame(height: panelHeight)
                .id(section)
                .accessibilityIdentifier("home-toolbar.content")
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: Binding(get: { choiceSlot != nil }, set: { if !$0 { choiceSlot = nil } })) {
            if let slot = choiceSlot, draft.indices.contains(slot) {
                actionPicker(for: slot)
            }
        }
        .sheet(isPresented: $managingQuickLinks) {
            QuickLinksManager { sharedVisibility[.bookmarks] = true }
        }
        .sheet(item: $headingEditor) { field in
            HomeHeadingEditor(field: field, initialText: headingText(field)) { text in
                finishHeadingEdit(text, for: field)
            }
        }
    }

    private func finishHeadingEdit(_ text: String, for field: HomeHeading) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || headingText(field).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            layout.setVisibility(!value.isEmpty, for: field.element)
        }
        displayDraft.headingTexts[field] = value
        headingEditor = nil
    }

    private func shows(_ element: HomePageElement) -> Bool {
        if let edited = sharedVisibility[element] { return edited }
        switch element {
        case .bookmarks: return showsBookmarks
        case .recentSearches: return showsRecentSearches
        default: return layout.shows(element, in: draft)
        }
    }

    private var preview: some View {
        GeometryReader { geometry in
            let availableWidth = max(0, geometry.size.width - 2 * HomeLandingSpacing.toolbarSideInset)
            let visible = draft.indices.filter { draft[$0] != .none }
            let addSlot = section != .visibility && (section == .buttons || visible.isEmpty) ? draft.firstIndex(of: .none) : nil
            let slots = visible + (addSlot.map { [$0] } ?? [])
            let metrics = HomeToolbarMetrics(width: availableWidth, count: slots.count, style: layout.style)
            let topInset: CGFloat = shows(.tabs) || shows(.menu) ? 42 : 14
            let bottomInset = HomeLandingSpacing.toolbarSafeInset
                + (layout.placement == .bottom && !slots.isEmpty ? HomeLandingSpacing.bottomToolbarLift : 0)
            let availableHeight = max(0, geometry.size.height - topInset - bottomInset)
            let examples = section == .visibility ? [HomePageElement.bookmarks, .recentSearches].filter(shows) : []
            let examplesHeight = examples.isEmpty ? 0 : previewExamplesHeight
            let searchAtBottom = shows(.search) && layout.searchPlacement == .bottom
            let hasSubtitle = shows(.subtitle) && !subtitle.isEmpty
            let hasTitle = shows(.title) && !title.isEmpty
            let headingGap = HomeLandingSpacing.headingGap(for: verticalSizeClass, showsSubtitle: hasSubtitle)
            let detailsGap = HomeLandingSpacing.detailsGap(for: verticalSizeClass)
            let headingHeight: CGFloat = (hasTitle ? 46 : 0) + (hasSubtitle ? 16 : 0) + (hasTitle && hasSubtitle ? 6 : 0)
            let toolbarInset = HomeLandingSpacing.bottomToolbarTopInset
                + (searchAtBottom ? HomeLandingSpacing.searchAboveToolbarInset : 0)
            let fixedToolbarHeight = layout.placement == .bottom && !slots.isEmpty ? metrics.size.height + toolbarInset : 0
            let freeToolbarRoom = layout.placement == .free && !slots.isEmpty
                ? metrics.size.height + HomeToolbarLayout.searchClearance : 0
            let detailsBottomInset = freeToolbarRoom > 0 ? freeToolbarRoom + 2 : 0
            let minimumHeight = headingHeight + headingGap + (shows(.search) ? 46 : 0)
                + (examples.isEmpty ? 0 : detailsGap + examplesHeight) + max(fixedToolbarHeight, detailsBottomInset) + 6
            let scale = min(1, max(1, availableHeight) / max(1, minimumHeight))
            let width = availableWidth / scale
            let height = availableHeight / scale
            let usable = CGSize(width: width, height: height)
            let drag = CGSize(width: placementDrag.width / scale, height: placementDrag.height / scale)
            let freeDock = freeToolbarRoom > 0 && (drag == .zero ? layout.freeToolbarAtBottom
                : layout.reachesBottom(in: usable, strip: metrics.size, translation: drag))
            let bottomToolbarHeight = freeDock && searchAtBottom ? freeToolbarRoom : fixedToolbarHeight
            let landingHeight = max(0, height - bottomToolbarHeight)
            let searchWidth = max(1, min(width * 0.88, 380))
            ZStack(alignment: .topLeading) {
                WallpaperBackground(isAnimating: false, appearanceOverride: wallpaperAppearance,
                    onFrameChange: { wallpaperFrame = $0 })
                VStack(spacing: 0) {
                    if shows(.tabs) || shows(.menu) { previewShortcutBar }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, HomeLandingSpacing.toolbarSideInset)
                .padding(.vertical, 8)
                .allowsHitTesting(false)
                SearchLandingLayout(viewportHeight: landingHeight,
                    headingGap: headingGap, detailsGap: detailsGap,
                    searchOffsetRatio: HomeLandingSpacing.searchOffsetRatio(atBottom: searchAtBottom),
                    searchAtBottom: searchAtBottom, centeredDetailsBottomInset: detailsBottomInset) {
                    previewHeading
                        .anchorPreference(key: HomeToolbarContentBounds.self, value: .bounds) { [$0] }
                        .frame(width: searchWidth)
                    previewSearchField.frame(width: searchWidth)
                    HomePreviewExamples(elements: examples, lightWallpaper: usesDarkInk, contrast: wallpaper.contrast(in: wallpaperFrame))
                        .frame(width: searchWidth)
                        .anchorPreference(key: HomeToolbarContentBounds.self, value: .bounds) { [$0] }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { previewExamplesHeight = $0 }
                }
                .frame(width: width, height: landingHeight, alignment: .top)
                .frame(width: width, height: height, alignment: .top)
                .overlayPreferenceValue(HomeToolbarContentBounds.self) { bounds in
                    GeometryReader { canvas in
                        let obstacles = bounds.map { canvas[$0] }
                        if !slots.isEmpty, let center = previewCenter(in: usable, strip: metrics.size,
                            avoiding: obstacles, drag: drag, dockAtBottom: freeDock) {
                            if section == .position, layout.placement == .free, placementDrag != .zero {
                                previewGuides(in: usable, center: center).allowsHitTesting(false)
                            }
                            previewStrip(slots, metrics: metrics, in: usable, avoiding: obstacles, scale: scale)
                                .position(center)
                        }
                    }
                }
                .scaleEffect(scale, anchor: .top)
                .frame(width: geometry.size.width, height: availableHeight, alignment: .top)
                .offset(y: topInset)
            }
        }
        .background(Color(hex: "19202F"))
        .clipShape(RoundedRectangle(cornerRadius: 30))
        .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(.primary.opacity(0.12), lineWidth: 1).allowsHitTesting(false) }
    }

    private var previewShortcutBar: some View {
        HStack {
            if shows(.tabs) {
                Image(systemName: HomePageElement.tabs.symbol)
                    .accessibilityLabel(HomePageElement.tabs.label)
                    .accessibilityIdentifier("home-toolbar.preview.tabs")
            }
            Spacer()
            if shows(.menu) {
                Image(systemName: HomePageElement.menu.symbol)
                    .accessibilityLabel(HomePageElement.menu.label)
                    .accessibilityIdentifier("home-toolbar.preview.menu")
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(previewInk.opacity(0.78))
        .frame(height: 24)
    }

    private var previewHeading: some View {
        let contrast = wallpaper.contrast(in: wallpaperFrame)
        return WallpaperForegroundRegion(contrast: contrast, fallbackDarkInk: usesDarkInk) { darkInk in
            VStack(spacing: 6) {
                if shows(.title) && !title.isEmpty {
                    Text(title).font(.system(size: 38, weight: .bold, design: .rounded)).lineLimit(1)
                        .modifier(HomeWallpaperText(darkInk: darkInk, overPhoto: contrast != nil, role: .title))
                }
                if shows(.subtitle) && !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 13, weight: .medium)).tracking(1.5).lineLimit(1)
                        .modifier(HomeWallpaperText(darkInk: darkInk, overPhoto: contrast != nil, role: .subtitle))
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home-toolbar.preview.heading")
    }

    private var previewSearchField: some View {
        VStack(spacing: 0) {
            if shows(.search) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 26)
                    Text(LanguageManager.shared.localizedString("search_placeholder"))
                        .font(.system(size: 15))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Rectangle().fill(previewInk.opacity(0.15)).frame(width: 1, height: 16)
                    Image(systemName: "mic")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 26)
                }
                .padding(.horizontal, 14)
                .frame(height: 46)
                .background(previewInk.opacity(0.14), in: Capsule())
                .anchorPreference(key: HomeToolbarContentBounds.self, value: .bounds) { [$0] }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(HomePageElement.search.label)
                .accessibilityIdentifier("home-toolbar.preview.search")
            }
        }
        .foregroundStyle(previewInk)
    }

    private func previewCenter(in area: CGSize, strip: CGSize, avoiding obstacles: [CGRect],
                               drag: CGSize, dockAtBottom: Bool) -> CGPoint? {
        switch layout.placement {
        case .free: return layout.freeCenter(in: area, strip: strip, avoiding: obstacles, translation: drag,
            dockAtBottom: dockAtBottom)
        case .bottom:
            var bottom = layout
            bottom.x = layout.alignment.physicalFraction(rightToLeft: direction == .rightToLeft)
            bottom.y = 1
            return bottom.center(in: area, strip: strip)
        }
    }

    private func previewGuides(in area: CGSize, center: CGPoint) -> some View {
        return ZStack {
            if abs(center.x - area.width / 2) < 10 {
                Rectangle().fill(.white.opacity(0.72)).frame(width: 1, height: area.height)
            }
            if abs(center.y - area.height / 2) < 10 {
                Rectangle().fill(.white.opacity(0.72)).frame(width: area.width, height: 1)
            }
        }.frame(width: area.width, height: area.height)
    }

    @ViewBuilder
    private func previewStrip(_ slots: [Int], metrics: HomeToolbarMetrics, in area: CGSize,
                              avoiding obstacles: [CGRect], scale: CGFloat) -> some View {
        if section == .position, layout.placement == .free {
            strip(slots, metrics: metrics, editable: false)
                .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 22))
                .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .updating($placementDrag) { value, drag, _ in drag = value.translation }
                    .onEnded { value in
                        let drag = CGSize(width: value.translation.width / scale, height: value.translation.height / scale)
                        moveFreeToolbar(by: drag, in: area, strip: metrics.size, avoiding: obstacles)
                    })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ToolText.text("home_toolbar_free"))
                .accessibilityIdentifier("home-toolbar.drag")
                .accessibilityActions {
                    nudge("left", dx: -24, dy: 0, in: area, strip: metrics.size, avoiding: obstacles)
                    nudge("right", dx: 24, dy: 0, in: area, strip: metrics.size, avoiding: obstacles)
                    nudge("up", dx: 0, dy: -24, in: area, strip: metrics.size, avoiding: obstacles)
                    nudge("down", dx: 0, dy: 24, in: area, strip: metrics.size, avoiding: obstacles)
                }
        } else {
            strip(slots, metrics: metrics, editable: true)
        }
    }

    private func nudge(_ direction: String, dx: CGFloat, dy: CGFloat, in area: CGSize,
                       strip: CGSize, avoiding obstacles: [CGRect]) -> some View {
        Button(LanguageManager.shared.localizedString("accessibility_move_" + direction)) {
            moveFreeToolbar(by: CGSize(width: dx, height: dy), in: area, strip: strip, avoiding: obstacles)
        }
    }

    private func moveFreeToolbar(by translation: CGSize, in area: CGSize, strip: CGSize, avoiding obstacles: [CGRect]) {
        let docks = layout.reachesBottom(in: area, strip: strip, translation: translation)
        layout.move(by: translation, in: area, strip: strip, avoiding: obstacles, dockAtBottom: docks)
    }

    private func strip(_ slots: [Int], metrics: HomeToolbarMetrics, editable: Bool) -> some View {
        WallpaperForegroundRegion(contrast: wallpaper.contrast(in: wallpaperFrame),
            fallbackDarkInk: usesDarkInk) { darkInk in
            let appearance = HomeToolbarAppearance(lightWallpaper: darkInk, source: wallpaper.source)
            toolbarStrip(slots, metrics: metrics, editable: editable, appearance: appearance)
        }
    }

    private func toolbarStrip(_ slots: [Int], metrics: HomeToolbarMetrics, editable: Bool,
                              appearance: HomeToolbarAppearance) -> some View {
        let actions = draft
        let slots = slots.filter { actions.indices.contains($0) }
        let visible = slots.filter { actions[$0] != .none }
        return HomeToolbarStrip(indices: slots, metrics: metrics, style: layout.style, appearance: appearance) { slot in
            let action = actions[slot]
            Button {
                section = .buttons
                search = ""
                choiceSlot = slot
                HapticsManager.selection()
            } label: {
                if action == .none {
                    let border = RoundedRectangle(cornerRadius: 12)
                    Image(systemName: "plus.circle")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(appearance.ink)
                        .frame(maxWidth: .infinity, minHeight: HomeToolbarMetrics.rowHeight)
                        .background(appearance.outline.opacity(0.16), in: border)
                        .overlay { border.strokeBorder(appearance.ink.opacity(0.8), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])) }
                        .contentShape(border)
                } else {
                    HomeToolbarButtonFace(action: action, appearance: appearance, tabCount: tabManager.tabCount)
                        .overlay {
                            if editable && section == .buttons {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(appearance.ink.opacity(0.42),
                                                  style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 4]))
                                    .padding(3)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
            }
            .buttonStyle(HomeToolbarButtonStyle(appearance: appearance, showsBackground: layout.style == .tiles && action != .none))
            .accessibilityLabel(action == .none ? LanguageManager.shared.localizedString("userscripts_install") :
                String(format: ToolText.text("home_toolbar_slot"), slot + 1) + ", " + action.title)
            .accessibilityIdentifier("home-toolbar.slot.\(slot)")
            .disabled(!editable)
            .offset(reorderDrag?.slot == slot ? reorderDrag?.offset ?? .zero : .zero)
            .zIndex(reorderDrag?.slot == slot ? 1 : 0)
            .highPriorityGesture(
                DragGesture(minimumDistance: 14, coordinateSpace: .global)
                    .updating($reorderDrag) { value, drag, _ in drag = ReorderDrag(slot: slot, offset: value.translation) }
                    .onEnded { value in
                        guard let source = slots.firstIndex(of: slot) else { return }
                        let target = metrics.target(from: source, translation: value.translation, count: visible.count,
                            rightToLeft: direction == .rightToLeft)
                        if visible.indices.contains(target) { reorder(slot, to: visible[target]) }
                    },
                including: editable && section == .buttons && action != .none ? .all : .none
            )
            .accessibilityActions {
                if section == .buttons, action != .none {
                    if let index = visible.firstIndex(of: slot) {
                        if index > 0 { Button(ToolText.text("quick_actions_up")) { reorder(slot, to: visible[index - 1]) } }
                        if index + 1 < visible.count { Button(ToolText.text("quick_actions_down")) { reorder(slot, to: visible[index + 1]) } }
                    }
                }
            }
        }
    }

    private func reorder(_ source: Int, to destination: Int) {
        guard source != destination, draft.indices.contains(source), draft.indices.contains(destination) else { return }
        let action = draft.remove(at: source)
        draft.insert(action, at: destination)
        HapticsManager.selection()
    }

    @ViewBuilder private var sectionControls: some View {
        switch section {
        case .position:
            positionControls
        case .buttons:
            VStack(spacing: 8) {
                optionGroup(ToolText.text("home_toolbar_style"), symbol: "paintbrush", selection: $layout.style,
                    options: HomeToolbarLayout.Style.allCases, identifier: "home-toolbar.style") {
                    ToolText.text("home_toolbar_" + $0.rawValue)
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                Text(ToolText.text("home_toolbar_drag_buttons"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
        case .visibility:
            visibilityControls
        }
    }

    private var positionControls: some View {
        VStack(spacing: 6) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 0) {
                optionGroup(HomePageElement.search.label, symbol: HomePageElement.search.symbol, selection: $layout.searchPlacement,
                    options: HomeToolbarLayout.SearchPlacement.allCases, identifier: "home-toolbar.search-position", compact: true) {
                    ToolText.text($0 == .center ? "home_toolbar_center" : "home_toolbar_search_bottom")
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                optionGroup(ToolText.text("home_toolbar_home_tools"), symbol: "rectangle.bottomthird.inset.filled", selection: $layout.placement,
                    options: HomeToolbarLayout.Placement.allCases, identifier: "home-toolbar.position", compact: true) {
                    ToolText.text("home_toolbar_" + $0.rawValue)
                }
                if layout.placement == .bottom && draft.contains(where: { $0 != .none }) {
                    Divider().gridCellUnsizedAxes(.horizontal)
                    optionGroup(ToolText.text("home_toolbar_alignment"), symbol: "align.horizontal.center", selection: $layout.alignment,
                        options: HomeToolbarLayout.EdgeAlignment.allCases, identifier: "home-toolbar.alignment", compact: true) {
                        ToolText.text("home_toolbar_" + $0.rawValue)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            if layout.placement == .free && draft.contains(where: { $0 != .none }) {
                Text(ToolText.text("home_toolbar_drag_position"))
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
        }
    }

    @ViewBuilder
    private func optionGroup<Option: RawRepresentable & Hashable>(_ label: String, symbol: String,
            selection: Binding<Option>, options: [Option], identifier: String,
            compact: Bool = false,
            title: @escaping (Option) -> String) -> some View where Option.RawValue == String {
        let inline = compact && !dynamicTypeSize.isAccessibilitySize
        let optionLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 4))
            : AnyLayout(HStackLayout(spacing: 6))
        let heading = Label {
            Text(label).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .frame(width: 16)
                .foregroundStyle(Color.themePrimary)
                .accessibilityHidden(true)
        }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
        let choices = optionLayout {
            ForEach(options, id: \.self) { option in
                let selected = selection.wrappedValue == option
                Button {
                    selection.wrappedValue = option
                    HapticsManager.selection()
                } label: {
                    Text(title(option))
                        .font(.footnote.weight(selected ? .semibold : .medium))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(selected ? Color.themePrimary : Color.primary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, minHeight: inline ? 36 : 44, maxHeight: .infinity)
                        .background(selected ? Color.themePrimary.opacity(0.12) : Color(uiColor: .tertiarySystemFill),
                            in: RoundedRectangle(cornerRadius: 9))
                        .padding(.vertical, inline ? 4 : 0)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(identifier + "." + option.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        if inline {
            GridRow {
                heading
                choices
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                heading
                choices
            }
            .padding(.horizontal, compact ? 0 : 10)
            .padding(.vertical, 7)
        }
    }

    private var sectionPicker: some View {
        HStack(spacing: 3) {
            ForEach(Section.allCases, id: \.self) { item in
                Button {
                    section = item
                    HapticsManager.selection()
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(item.label).fixedSize(horizontal: true, vertical: false)
                        Image(systemName: item.icon)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 1)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(section == item ? Color.themePrimary : Color.secondary)
                    .background {
                        if section == item {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.themePrimary.opacity(0.12))
                                .padding(.vertical, 4)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.label)
                .accessibilityIdentifier("home-toolbar.editor." + item.rawValue)
                .accessibilityAddTraits(section == item ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var visibilityControls: some View {
        VStack(alignment: .leading, spacing: 3) {
            visibilityGroup("home_toolbar_visibility_page", elements: [.tabs, .menu, .title, .subtitle],
                            hint: shows(.menu) ? nil : "home_toolbar_visibility_recovery")
            Divider().padding(.horizontal, 2)
            visibilityGroup("home_toolbar_visibility_search_area", elements: [.search, .bookmarks, .recentSearches],
                            hint: shows(.search) ? nil : "home_toolbar_visibility_search_hint", includesLiveActivity: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var liveActivityControl: some View {
        Button {
            displayDraft.liveActivityEnabled = !liveActivityEnabled
            HapticsManager.selection()
        } label: {
            visibilityTileLabel(LText("live_activity"), shown: liveActivityEnabled) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 9, weight: .semibold))
                    Circle().fill(.white.opacity(0.7)).frame(width: 4, height: 4)
                }
                .foregroundStyle(.white)
                .frame(width: 36, height: 16)
                .background(liveActivityEnabled ? Color.black : Color(uiColor: .systemGray), in: Capsule())
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(liveActivityEnabled ? .isSelected : [])
        .accessibilityIdentifier("home-toolbar.visibility.liveActivity")
        .accessibilityHint(LText("live_activity_desc"))
    }

    private func visibilityGroup(_ heading: String, elements: [HomePageElement], hint: String?,
                                 includesLiveActivity: Bool = false) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10),
                            count: dynamicTypeSize.isAccessibilitySize ? 2 : 4)
        return VStack(alignment: .leading, spacing: 2) {
            Text(ToolText.text(heading))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 3)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(heading)

            LazyVGrid(columns: columns, spacing: dynamicTypeSize.isAccessibilitySize ? 18 : 6) {
                ForEach(elements) { element in
                    visibilityTile(element)
                }
                if includesLiveActivity { liveActivityControl }
            }
            .padding(.top, 4)

            if let hint {
                Text(ToolText.text(hint))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(colorScheme == .dark ? Color.themePrimary : Color(hex: "075AB5"))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 3)
            }
        }
    }

    private func visibilityBadge(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        let tint = colorScheme == .dark ? Color.themePrimary : Color(hex: "075AB5")
        let arrow = Image(systemName: "chevron.forward")
            .font(.system(size: badgeFontSize * 0.75, weight: .bold))
            .accessibilityHidden(true)
        return Button(action: action) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 2) {
                    Image(systemName: symbol).imageScale(.small)
                    Text(title)
                    arrow
                }.fixedSize()
                HStack(spacing: 2) {
                    Text(title)
                    arrow
                }.fixedSize()
                Image(systemName: symbol)
            }
            .font(.system(size: badgeFontSize, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            .overlay { Capsule().strokeBorder(tint.opacity(0.65), lineWidth: 1) }
            .frame(minWidth: 44, minHeight: 30, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 14)
        .offset(x: direction == .rightToLeft ? 4 : -4, y: -15)
    }

    private func visibilityTile(_ element: HomePageElement) -> some View {
        let shown = shows(element)
        let heading = HomeHeading(rawValue: element.rawValue)
        return Button {
            if !shown, let heading,
               headingText(heading).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                displayDraft.headingTexts[heading] = heading.defaultText
            }
            if element.sharedPreferenceKey != nil { sharedVisibility[element] = !shown }
            else { layout.setVisibility(!shown, for: element) }
            HapticsManager.selection()
        } label: {
            visibilityTileLabel(element.label, shown: shown) {
                Image(systemName: element.symbol).font(.subheadline.weight(.semibold))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(element.label)
        .accessibilityAddTraits(shown ? .isSelected : [])
        .accessibilityIdentifier("home-toolbar.visibility." + element.rawValue)
        .overlay(alignment: .topLeading) {
            if let heading {
                visibilityBadge(LText("edit"), symbol: "pencil") {
                    headingEditor = heading
                }
                .accessibilityLabel(headingLabel(heading))
                .accessibilityIdentifier("home-toolbar.heading.edit." + heading.rawValue)
            } else if element == .bookmarks {
                visibilityBadge(LText("extension_manage"), symbol: "square.grid.2x2") {
                    managingQuickLinks = true
                }
                .accessibilityLabel(FeatureText.text("Manage Quick Links"))
                .accessibilityIdentifier("home-toolbar.quick-links")
            }
        }
    }

    private func visibilityTileLabel<Symbol: View>(_ label: String, shown: Bool,
                                                    @ViewBuilder symbol: () -> Symbol) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        return VStack(spacing: 2) {
            symbol()
                .frame(height: visibilityIconHeight)
                .accessibilityHidden(true)
            Text(label)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(shown ? Color.themePrimary : Color.secondary)
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .frame(height: visibilityIconHeight + visibilityLabelHeight + 10)
        .background(shown ? Color.themePrimary.opacity(0.12) : Color(uiColor: .tertiarySystemFill), in: shape)
        .overlay(alignment: .topTrailing) {
            if shown {
                Image(systemName: "checkmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.themePrimary)
                    .padding(5)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(shape)
    }

    private func actionPicker(for slot: Int) -> some View {
        NavigationStack {
            VStack(spacing: 0) {
                ToolbarActionSearchField(query: $search, identifier: "home-toolbar.action-search")
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                ScrollView {
                    LazyVGrid(columns: ToolbarActionPickerLayout.columns, spacing: 10) {
                        ForEach(HomeToolbarAction.allCases.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { action in
                            Button {
                                if draft[slot] == .none, action != .none {
                                    let ordered = draft.filter { $0 != .none } + [action]
                                    draft = ordered + Array(repeating: .none, count: draft.count - ordered.count)
                                } else {
                                    draft[slot] = action
                                }
                                choiceSlot = nil
                                HapticsManager.selection()
                            } label: {
                                ToolbarActionChoiceLabel(symbol: action.listSymbol, title: action.title, isSelected: draft[slot] == action,
                                    tabCount: action == .tabs ? tabManager.tabCount : nil)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("home-toolbar.action." + action.rawValue)
                            .accessibilityAddTraits(draft[slot] == action ? .isSelected : [])
                        }
                    }
                    .padding(16)
                }
                .accessibilityIdentifier("home-toolbar.action-list")
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(LanguageManager.shared.localizedString("toolbar_replace_action"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LanguageManager.shared.localizedString("cancel")) { choiceSlot = nil }
                }
            }
        }
    }
}

private extension HomePageElement {
    @MainActor var label: String {
        let language = LanguageManager.shared
        switch self {
        case .tabs: return language.localizedString("browser_tabs")
        case .menu: return language.localizedString("show_more")
        case .title, .subtitle, .search: return ToolText.text("home_toolbar_visibility_" + rawValue)
        case .bookmarks: return language.localizedString("bookmarks")
        case .recentSearches: return language.localizedString("recent_searches")
        }
    }

    var symbol: String {
        switch self {
        case .tabs: "square.on.square"
        case .menu: "ellipsis"
        case .title: "textformat.size.larger"
        case .subtitle: "text.alignleft"
        case .search: "magnifyingglass"
        case .bookmarks: HomeToolbarAction.bookmarks.symbol
        case .recentSearches: "clock.arrow.circlepath"
        }
    }
}

/// Bundled samples keep this preview useful before the user has saved anything.
private struct HomePreviewExamples: View {
    @AppStorage(QuickLinkAppearance.iconSizeKey) private var linkSize = QuickLinkAppearance.standard
    @AppStorage(QuickLinkAppearance.showsNamesKey) private var linkNames = QuickLinkAppearance.defaultShowsNames
    private var linkAppearance: QuickLinkAppearance { QuickLinkAppearance(size: linkSize, showsNames: linkNames) }
    let elements: [HomePageElement]
    let lightWallpaper: Bool
    let contrast: WallpaperRegionContrast?
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private static let bookmarks = [
        (icon: "icon_bilibili", nameKey: "platform_bilibili"),
        (icon: "icon_wikipedia", nameKey: "platform_wikipedia"),
        (icon: "icon_github", nameKey: "platform_github")
    ]

    var body: some View {
        VStack(spacing: HomeLandingSpacing.detailsGap(for: verticalSizeClass)) {
            ForEach(elements) { element in
                example(for: element)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("home-toolbar.preview." + element.rawValue)
                    .padding(.top, element == .recentSearches ? HomeLandingSpacing.recentSearchInset : 0)
            }
        }
    }

    @ViewBuilder
    private func example(for element: HomePageElement) -> some View {
        switch element {
        case .bookmarks:
            WallpaperForegroundRegion(contrast: contrast, fallbackDarkInk: lightWallpaper) { darkInk in
                HStack(spacing: HomeLandingSpacing.bookmarkSpacing) {
                    ForEach(Self.bookmarks, id: \.icon) { bookmark in
                        HomeBookmarkTile(title: LanguageManager.shared.localizedString(bookmark.nameKey), lightWallpaper: darkInk, overPhoto: contrast != nil, appearance: linkAppearance) {
                            Image(bookmark.icon)
                                .resizable().scaledToFit()
                                .frame(width: linkAppearance.iconSize, height: linkAppearance.iconSize)
                                .background(.white.opacity(0.92))
                                .clipShape(RoundedRectangle(cornerRadius: linkAppearance.iconSize * 0.25, style: .continuous))
                                .accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .recentSearches:
            let keywords = ["SwiftUI", LanguageManager.shared.localizedString("settings_wallpaper")]
            SearchSuggestionsView(recentSearches: keywords, horizontalInset: 0, contrast: contrast)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(keywords.joined(separator: ", "))
        default:
            EmptyView()
        }
    }
}

extension HomeToolbarLayout.EdgeAlignment {
    var frameAlignment: Alignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    func physicalFraction(rightToLeft: Bool) -> Double {
        switch self {
        case .leading: rightToLeft ? 1 : 0
        case .center: 0.5
        case .trailing: rightToLeft ? 0 : 1
        }
    }
}

struct HomeToolbarMetrics {
    static let rowHeight: CGFloat = 48
    static let rowSpacing: CGFloat = 8
    let count: Int
    let columns: Int
    let spacing: CGFloat
    let buttonWidth: CGFloat
    let horizontalInset: CGFloat
    let verticalInset: CGFloat

    init(width: CGFloat, count: Int, style: HomeToolbarLayout.Style) {
        self.count = count
        horizontalInset = style == .capsule ? 6 : 0
        verticalInset = style == .capsule ? 3 : 0
        let available = max(0, width - 2 * horizontalInset)
        let minSpacing: CGFloat = style == .capsule ? 0 : 4
        let maxSpacing: CGFloat = style == .capsule ? 4 : 18
        columns = max(1, min(count, Int((available + minSpacing) / (44 + minSpacing))))
        buttonWidth = min(50, max(44, (available - CGFloat(columns - 1) * minSpacing) / CGFloat(columns)))
        spacing = columns > 1 ? min(maxSpacing, max(minSpacing, (available - CGFloat(columns) * buttonWidth) / CGFloat(columns - 1))) : 0
    }

    var rows: Int { (count + columns - 1) / columns }

    // A preference overlay can retain the previous layout for a frame while
    // editing/restoring the toolbar. Partition only the current snapshot.
    func slotRows(_ slots: [Int]) -> [ArraySlice<Int>] {
        stride(from: 0, to: slots.count, by: columns).map { start in
            slots[start...].prefix(columns)
        }
    }

    var size: CGSize {
        CGSize(width: CGFloat(columns) * buttonWidth + CGFloat(columns - 1) * spacing + 2 * horizontalInset,
               height: CGFloat(rows) * Self.rowHeight + CGFloat(max(0, rows - 1)) * Self.rowSpacing + 2 * verticalInset)
    }

    func target(from source: Int, translation: CGSize, count: Int, rightToLeft: Bool) -> Int {
        guard count > 0 else { return 0 }
        let horizontal = translation.width * (rightToLeft ? -1 : 1)
        let column = min(columns - 1, max(0, source % columns + Int((horizontal / (buttonWidth + spacing)).rounded())))
        let row = min(rows - 1, max(0, source / columns + Int((translation.height / (Self.rowHeight + Self.rowSpacing)).rounded())))
        return min(count - 1, row * columns + column)
    }
}

struct HomeToolbarAppearance {
    let lightWallpaper: Bool
    let source: WallpaperSource

    var usesWallpaperContrast: Bool { source != .solid }

    var ink: Color {
        (lightWallpaper ? Color(hex: "242635") : .white).opacity(usesWallpaperContrast ? 1 : 0.85)
    }

    var outline: Color { lightWallpaper ? .white : .black }
}

struct HomeToolbarStrip<Cell: View>: View {
    let indices: [Int]
    let metrics: HomeToolbarMetrics
    let style: HomeToolbarLayout.Style
    let appearance: HomeToolbarAppearance
    @ViewBuilder let cell: (Int) -> Cell

    var body: some View {
        VStack(spacing: HomeToolbarMetrics.rowSpacing) {
            ForEach(metrics.slotRows(indices), id: \.startIndex) { row in
                HStack(spacing: metrics.spacing) {
                    ForEach(row, id: \.self) { index in
                        cell(index)
                            .frame(width: metrics.buttonWidth, height: HomeToolbarMetrics.rowHeight)
                    }
                }
            }
        }
        .padding(.horizontal, metrics.horizontalInset)
        .padding(.vertical, metrics.verticalInset)
        .modifier(HomeToolbarButtonSurface(visible: style == .capsule, appearance: appearance, radius: 26, shared: true))
        .frame(width: metrics.size.width, height: metrics.size.height)
    }
}

struct HomeToolbarButtonFace: View {
    let action: HomeToolbarAction
    let appearance: HomeToolbarAppearance
    var isActive = false
    var isLoading = false
    var tabCount = 2

    @ViewBuilder
    private var glyph: some View {
        if action == .tabs {
            TabCountSymbol(count: tabCount)
        } else {
            Image(systemName: action == .none ? "plus" : action == .privateBrowsing && isActive ? "eye.slash.fill" : action.symbol)
        }
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView().tint(appearance.ink)
            } else {
                glyph.foregroundStyle(appearance.ink)
                    .compositingGroup()
                    .shadow(color: .black.opacity(appearance.lightWallpaper ? 0.16 : 0.50),
                            radius: 1.8, x: 0, y: 1)
            }
        }
        .font(.system(size: 20, weight: .medium))
        .frame(height: 25)
        .frame(minWidth: 44, maxWidth: .infinity)
        .frame(height: HomeToolbarMetrics.rowHeight)
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }
}
struct HomeToolbarButtonStyle: ButtonStyle {
    let appearance: HomeToolbarAppearance
    var showsBackground = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(HomeToolbarButtonSurface(visible: showsBackground || configuration.isPressed,
                appearance: appearance))
            .modifier(HomePressFeedback(isPressed: configuration.isPressed))
    }
}

private struct HomeToolbarButtonSurface: ViewModifier {
    let visible: Bool
    let appearance: HomeToolbarAppearance
    var radius: CGFloat = 16
    var shared = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if visible {
                    if reduceTransparency {
                        shape.fill(appearance.lightWallpaper ? Color(hex: "F0F1F5") : Color(hex: "252734"))
                    } else if appearance.usesWallpaperContrast {
                        shape.fill(appearance.outline.opacity(shared ? 0.42 : 0.32))
                            .overlay { shape.strokeBorder(appearance.ink.opacity(0.18), lineWidth: 1) }
                    } else if appearance.lightWallpaper {
                        shape.fill(Color.black.opacity(shared ? 0.16 : 0.04))
                    } else {
                        shape.fill(.ultraThinMaterial.opacity(shared ? 0.72 : 0.3))
                    }
                }
            }

    }
}
