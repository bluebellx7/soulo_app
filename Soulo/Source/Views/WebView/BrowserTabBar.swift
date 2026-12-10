import SwiftUI
import UIKit.UIGestureRecognizerSubclass

// MARK: - Browser Tab Bar (Scrollable Strip)

struct BrowserTabBar: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var tabManager: TabManager
    var onHidingTabBar: (() -> Void)? = nil
    let onNewTab: () -> Void

    @State private var showTabOptions = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(Array(tabManager.tabs.enumerated()), id: \.element.id) { index, tab in
                        BrowserTabChip(
                            webViewModel: tab.webViewModel,
                            keyword: tab.keyword,
                            isActive: index == tabManager.activeTabIndex,
                            position: index + 1,
                            total: tabManager.tabs.count,
                            onTap: {
                                HapticsManager.selection()
                                tabManager.switchToTab(id: tab.id)
                            },
                            onClose: {
                                HapticsManager.light()
                                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8)) {
                                    tabManager.closeTab(id: tab.id)
                                }
                            }
                        )
                        .id(tab.id)
                        .contextMenu {
                            if UIDevice.current.userInterfaceIdiom == .pad {
                                Button(FeatureText.text("Move tab to new window")) {
                                    if let configuration = BrowserWindowTransferService.shared.prepare(from: tabManager, tabID: tab.id) {
                                        openWindow(value: configuration)
                                    }
                                }
                            }
                        }
                        .transition(reduceMotion ? .identity : .asymmetric(
                            insertion: .scale(scale: 0.8).combined(with: .opacity),
                            removal: .scale(scale: 0.8).combined(with: .opacity)
                        ))
                    }

                    Button {
                        HapticsManager.light()
                        showTabOptions = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 30, height: 30)
                            .browserToolbarButtonGlass()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(LanguageManager.shared.localizedString("settings"))
                    .accessibilityIdentifier("browser.top-tab-options")
                    .compatiblePopover(isPresented: $showTabOptions, attachmentAnchor: .rect(.bounds), arrowEdge: .top,
                        usesAppAppearance: true) {
                        BrowserTabOptionsPanel(tabManager: tabManager, dismissWhenHidingBar: true, onHidingTabBar: onHidingTabBar,
                            onDismiss: { showTabOptions = false }, onNewTab: onNewTab)
                            .compatiblePopoverAdaptation()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .frame(height: 42)
            .task(id: tabManager.activeTab?.id) {
                let id = tabManager.activeTab?.id
                // Closing a tab changes both the lazy stack and its selection.
                // Scroll after that update, and cancel if the strip disappears
                // (including the two-tabs-to-one transition on older SwiftUI).
                await Task.yield()
                guard !Task.isCancelled, let id, tabManager.tabs.count > 1,
                      tabManager.activeTab?.id == id else { return }
                // On iOS 26, animating a lazy stack's first horizontal scroll
                // can keep invalidating layout as the active chip changes width.
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }
}

// MARK: - Single Tab Chip (observes WebViewModel directly)

private struct BrowserTabChip: View {
    @ObservedObject var webViewModel: WebViewModel
    let keyword: String?
    let isActive: Bool
    let position: Int
    let total: Int
    let onTap: () -> Void
    let onClose: () -> Void

    private var displayTitle: String {
        let title = webViewModel.pageTitle
        if !title.isEmpty { return title }
        if let host = webViewModel.currentURL?.host { return host }
        if let kw = keyword, !kw.isEmpty { return kw }
        return LanguageManager.shared.localizedString("tab_new_tab")
    }

    private var chipVisual: some View {
        HStack(spacing: 6) {
            Image(systemName: webViewModel.currentURL?.scheme == "https" ? "lock.fill" : "globe")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isActive ? Color.primary.opacity(0.86) : Color.secondary)
                .frame(width: 14, height: 14)

            Text(displayTitle)
                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? Color.primary.opacity(0.9) : Color.primary.opacity(0.6))
                .lineLimit(1)
                .frame(maxWidth: 100)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(isActive ? Color.primary.opacity(0.58) : Color.secondary)
                    .frame(width: 16, height: 16)
                    .background(
                        Circle().fill(
                            isActive
                                ? Color.primary.opacity(0.09)
                                : Color(UIColor.tertiarySystemFill)
                        )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .browserToolbarCapsuleGlass(tint: isActive ? Color.primary.opacity(0.06) : nil)
        .overlay(
            Capsule()
                .stroke(
                    isActive
                        ? Color.primary.opacity(0.18)
                        : Color(UIColor.separator).opacity(0.22),
                    lineWidth: isActive ? 0.8 : 0.5
                )
        )
        .contentShape(Capsule())
    }

    var body: some View {
        chipVisual
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            AppAccessibility.formatted(
                "accessibility_tab_position",
                displayTitle,
                position,
                total
            )
        )
        .accessibilityValue(
            isActive
                ? LanguageManager.shared.localizedString("accessibility_active_tab")
                : ""
        )
        .accessibilityHint(LanguageManager.shared.localizedString("accessibility_open_tab_hint"))
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { onTap() }
        .accessibilityAction(named: Text(LanguageManager.shared.localizedString("tab_close"))) {
            onClose()
        }
        .contextMenu {
            Button(role: .destructive) {
                onClose()
            } label: {
                Label(LanguageManager.shared.localizedString("tab_close"), systemImage: "xmark")
            }
        }
    }
}

// MARK: - Tab Switcher Overlay

struct TabSwitcherOverlay: View {
    private enum TabFilter: String, CaseIterable {
        case all, pinned, other

        var key: String {
            switch self {
            case .all: "all"
            case .pinned: "tab_pinned_tabs"
            case .other: "tab_unpinned_tabs"
            }
        }
    }

    // Drive the visible hierarchy from view state. iOS 16 can defer an
    // AppStorage-only invalidation until another interaction or presentation.
    @State private var showsDomainGroups = UserDefaults.standard.bool(forKey: "tab_overview_grouped")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showTabOptions = false
    @State private var orderedTabIDs: [UUID] = []
    @State private var search = ""
    @State private var tabFilter = TabFilter.all
    @FocusState private var isSearchFocused: Bool
    @State private var overviewVisible = false
    @State private var previewLocation = TabOverviewPreviewLocation()
    @State private var flight: TabOverviewFlight?
    @State private var isClosing = false
    @State private var selectedTabID: UUID?
    @ObservedObject var tabManager: TabManager
    var hasBrowserPage = false
    var onSwitchPrivacyMode: (Bool) -> Void = { _ in }
    let onSelectTab: (Int) -> Void
    let onGoHome: () -> Void
    let onDismiss: () -> Void

    private var canMovePreview: Bool { hasBrowserPage && !reduceMotion && !isSearchFocused }
    private var showsOverviewContent: Bool { hasBrowserPage || isClosing ? overviewVisible : true }

    private var orderedTabs: [BrowserTab] {
        let byID = Dictionary(uniqueKeysWithValues: tabManager.tabs.map { ($0.id, $0) })
        let known = Set(orderedTabIDs)
        let ordered = orderedTabIDs.isEmpty ? tabManager.tabsForOverview
            : tabManager.tabs.filter { !known.contains($0.id) } + orderedTabIDs.compactMap { byID[$0] }
        let filtered = tabFilter == .all ? ordered : ordered.filter { $0.isPinned == (tabFilter == .pinned) }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? filtered : filtered.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(query)
                || ($0.webViewModel.currentURL ?? $0.suspendedURL)?.absoluteString.localizedCaseInsensitiveContains(query) == true
                || $0.keyword?.localizedCaseInsensitiveContains(query) == true
        }
    }

    var body: some View {
        GeometryReader { geo in
            let viewport = geo.frame(in: .global)
            ZStack {
                overview(viewport: viewport, size: geo.size)
                    .opacity(showsOverviewContent ? 1 : 0)
                    .allowsHitTesting(showsOverviewContent && !isClosing)
                    .accessibilityHidden(!showsOverviewContent || isClosing)

                if let flight {
                    TabOverviewMovingPreview(flight: flight, progress: overviewVisible ? 1 : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .environment(\.tabOverviewMeasuresPreviews, !reduceMotion)
            .environment(\.tabOverviewMovingTabID, flight?.tabID)
            .onPreferenceChange(TabOverviewPreviewFrames.self) { previewLocation.frames = $0 }
            .onAppear {
                orderedTabIDs = tabManager.tabsForOverview.map(\.id)
                showsDomainGroups = UserDefaults.standard.bool(forKey: "tab_overview_grouped")
            }
            .task {
                guard hasBrowserPage else { return }
                guard !isClosing, !overviewVisible else { return }
                if canMovePreview {
                    // Let the card report its frame while the browser begins
                    // dimming. Slow layout or capture falls back within four frames.
                    for attempt in 0...4 {
                        if let transition = activePreviewFlight(in: viewport, direction: .opening) {
                            flight = transition
                            return
                        }
                        if attempt < 4 {
                            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                        }
                    }
                }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    overviewVisible = true
                }
                if tabManager.tabOverviewSwipeSource != nil {
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                    tabManager.finishTabOverviewSwipe()
                }
            }
            .task(id: flight?.direction) {
                guard let flight else { return }
                // Mount the image in its starting frame before changing progress.
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                let opening = flight.direction == .opening
                let duration = opening && flight.startCornerRadius > 0 ? 0.24 : 0.29
                withAnimation(.timingCurve(0.22, 0.75, 0.24, 1, duration: duration)) {
                    overviewVisible = opening
                }
                do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                if opening {
                    // Reveal the real card and release the temporary image in one update.
                    withoutAnimation {
                        self.flight = nil
                        if tabManager.tabOverviewSwipeSource != nil { tabManager.finishTabOverviewSwipe() }
                    }
                } else {
                    finishDismissal()
                }
            }
            .onCompatibleChange(of: geo.size) { _, _ in
                guard flight != nil else { return }
                if isClosing {
                    finishDismissal()
                } else {
                    withoutAnimation {
                        flight = nil
                        overviewVisible = true
                        if tabManager.tabOverviewSwipeSource != nil { tabManager.finishTabOverviewSwipe() }
                    }
                }
            }
        }
        .onCompatibleChange(of: tabManager.tabs.map(\.id)) { _, ids in
            let liveIDs = Set(ids), knownIDs = Set(orderedTabIDs)
            orderedTabIDs.removeAll { !liveIDs.contains($0) }
            let added = tabManager.tabsForOverview.map(\.id).filter { !knownIDs.contains($0) }
            orderedTabIDs.insert(contentsOf: added, at: 0)
        }
        .onCompatibleChange(of: tabManager.isPrivateBrowsingSession) { _, _ in
            if isClosing {
                finishDismissal()
                return
            }
            withoutAnimation {
                flight = nil
                selectedTabID = nil
                overviewVisible = true
                tabFilter = .all
                search = ""
                orderedTabIDs = tabManager.tabsForOverview.map(\.id)
            }
        }
        .transition(.opacity)
        .zIndex(500)
    }

    private func overview(viewport: CGRect, size: CGSize) -> some View {
        ZStack {
            Color.clear
                .background(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.12))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss(in: viewport) }
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField(LanguageManager.shared.localizedString("search"), text: $search)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .focused($isSearchFocused)
                        .accessibilityIdentifier("tabs.search")
                    if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") } }
                    if !tabManager.isPrivateBrowsingSession && (tabFilter != .all || tabManager.tabs.contains(where: \.isPinned)) {
                        tabFilterMenu
                    }
                }
                .foregroundStyle(.primary).padding(.horizontal, 16).frame(minHeight: 44)
                .background(Color.primary.opacity(0.10), in: Capsule())
                .padding(.horizontal, 24)
                .padding(.top, 8)
                if orderedTabs.isEmpty && !tabManager.tabs.isEmpty {
                    CompatibleUnavailableView(LanguageManager.shared.localizedString("no_results"), systemImage: "magnifyingglass")
                        .foregroundStyle(.primary).frame(maxHeight: .infinity)
                } else if showsDomainGroups && !tabManager.tabs.isEmpty {
                    TabSwitcherDomainGroups(tabManager: tabManager, tabs: orderedTabs, viewportSize: size,
                        onSelect: { selectTab($0, in: viewport) }, onClose: closeTab,
                        onDismiss: { dismiss(in: viewport) })
                        .padding(.top, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                } else {
                    GeometryReader { available in
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            if tabManager.tabs.isEmpty {
                                emptyState
                            } else {
                                TabSwitcherCarousel(
                                    tabManager: tabManager,
                                    tabs: orderedTabs,
                                    pageViewport: size,
                                    onSelect: { selectTab($0, in: viewport) },
                                    onClose: closeTab
                                )
                                .id(search + tabFilter.rawValue)
                                .frame(height: max(0, min(available.size.height * 0.84, 600)))
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomDock(viewport: viewport)
                    .padding(.vertical, 12)
            }
        }
    }

    private var privacyModeButton: some View {
        let isPrivate = tabManager.isPrivateBrowsingSession
        return iconButton(isPrivate ? "eye.slash.fill" : "eye.slash",
                          label: isPrivate ? "privacy_exit_incognito" : "privacy_enter_incognito",
                          foreground: isPrivate ? .themePrimary : .white.opacity(0.9)) {
            guard !isClosing else { return }
            isSearchFocused = false
            onSwitchPrivacyMode(!isPrivate)
        }
        .accessibilityValue(LanguageManager.shared.localizedString(isPrivate ? "privacy_incognito" : "browser_tabs"))
        .accessibilityIdentifier("tabs.privacy-mode")
    }

    private var tabFilterMenu: some View {
        Menu {
            Picker(LanguageManager.shared.localizedString("tab_pinned_tabs"), selection: $tabFilter) {
                ForEach(TabFilter.allCases, id: \.self) { filter in
                    Text(LanguageManager.shared.localizedString(filter.key)).tag(filter)
                }
            }
        } label: {
            Image(systemName: tabFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(LanguageManager.shared.localizedString("tab_pinned_tabs"))
        .accessibilityValue(LanguageManager.shared.localizedString(tabFilter.key))
        .accessibilityIdentifier("tabs.pin-filter")
    }

    private func bottomDock(viewport: CGRect) -> some View {
        let padding: CGFloat = 14
        let buttonCount: CGFloat = tabManager.recentlyClosed.isEmpty ? 5 : 6
        let spacing = min(14, max(0, (viewport.width - 2 * padding - 44 * buttonCount) / (buttonCount - 1)))
        return HStack(spacing: spacing) {
            privacyModeButton

            if let closed = tabManager.recentlyClosed.first {
                iconButton("arrow.uturn.backward", label: "tab_restore_last", foreground: .orange) {
                    HapticsManager.selection()
                    tabManager.restoreClosedTab(closed)
                }
            }

            iconButton(showsDomainGroups ? "rectangle.stack" : "rectangle.3.group",
                       label: showsDomainGroups ? "tab_view_carousel" : "tab_view_grouped") {
                HapticsManager.selection()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    showsDomainGroups.toggle()
                }
                UserDefaults.standard.set(showsDomainGroups, forKey: "tab_overview_grouped")
            }
            .accessibilityValue(LanguageManager.shared.localizedString(showsDomainGroups ? "tab_view_grouped" : "tab_view_carousel"))
            .accessibilityIdentifier("tabs.view-mode")

            iconButton("plus", label: "browser_home") {
                HapticsManager.light()
                onGoHome()
            }

            Button { showTabOptions = true } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.34), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.14), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LanguageManager.shared.localizedString("show_more"))
            .accessibilityIdentifier("tabs.options")
            .compatiblePopover(isPresented: $showTabOptions, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                tabOptionsPanel
                    .compatiblePopoverAdaptation()
            }

            iconButton("xmark", label: "done") {
                dismiss(in: viewport)
            }
        }
        .padding(.horizontal, padding)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tabs.dock")
    }

    private func selectTab(_ index: Int, in viewport: CGRect) {
        guard !isClosing, tabManager.tabs.indices.contains(index) else { return }
        HapticsManager.selection()
        let tab = tabManager.tabs[index]
        if !reduceMotion, flight == nil,
           let transition = selectedPreviewFlight(for: tab, in: viewport) {
            isClosing = true
            selectedTabID = tab.id
            withoutAnimation {
                overviewVisible = true
                flight = transition
                if hasBrowserPage { tabManager.focusTabInSwitcher(at: index) }
            }
            return
        }
        withoutAnimation {
            onSelectTab(index)
            onDismiss()
        }
    }

    private func closeTab(_ index: Int) {
        guard tabManager.tabs.indices.contains(index) else { return }
        let closedID = tabManager.tabs[index].id
        let nextID = closedID == tabManager.activeTab?.id ? orderedTabs.first(where: { $0.id != closedID })?.id : nil
        HapticsManager.light()
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82)) {
            tabManager.closeTab(at: index, nextActiveTabID: nextID)
        }
    }

    private var tabOptionsPanel: some View {
        BrowserTabOptionsPanel(tabManager: tabManager, onDismiss: { showTabOptions = false }, onNewTab: {
            // Close the overview before publishing the changed tab list. Older SwiftUI
            // can repeatedly lay out both the departing grid and the new tab during its spring.
            HapticsManager.light()
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                onDismiss()
                let tab = tabManager.openNewTab()
                if tab.webViewModel.currentURL != nil {
                    onSelectTab(tabManager.activeTabIndex)
                }
            }
        })
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "square.on.square.dashed")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.white.opacity(0.8))
            Text(LanguageManager.shared.localizedString("tab_no_tabs"))
                .font(.headline)
                .foregroundStyle(.white.opacity(0.85))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func iconButton(
        _ systemName: String,
        label: String,
        foreground: Color = .white.opacity(0.9),
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.34), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.14), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LanguageManager.shared.localizedString(label))
        .accessibilityIdentifier("tabs.\(label)")
    }

    private func dismiss(in viewport: CGRect) {
        guard !isClosing else { return }
        HapticsManager.light()
        closeOverview(in: viewport)
    }

    private func closeOverview(in viewport: CGRect) {
        isClosing = true
        if flight == nil, let transition = activePreviewFlight(in: viewport, direction: .closing) {
            flight = transition
        } else {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { onDismiss() }
        }
    }

    private func finishDismissal() {
        withoutAnimation {
            if let selectedTabID, let index = tabManager.tabs.firstIndex(where: { $0.id == selectedTabID }) {
                onSelectTab(index)
            }
            onDismiss()
        }
    }

    private func withoutAnimation(_ update: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, update)
    }

    private func activePreviewFlight(in viewport: CGRect, direction: TabOverviewFlight.Direction) -> TabOverviewFlight? {
        guard canMovePreview, let tab = tabManager.activeTab, let card = previewLocation.frames[tab.id],
              card.width > 1, card.height > 1, viewport.contains(card),
              tab.webViewModel.hasVisibleContent else { return nil }
        let model = tab.webViewModel
        guard
              !model.showSnapshotWhileRestoring, model.errorMessage == nil,
              let webView = model.webView, let window = webView.window,
              webView.url == model.currentURL,
              let image = model.snapshotForOverviewTransition(in: webView) else { return nil }

        let swipe = direction == .opening && tabManager.tabOverviewSwipeSource?.tabID == tab.id
            ? tabManager.tabOverviewSwipeSource : nil
        let page = swipe?.frame ?? webView.convert(webView.bounds, to: window)
        guard page.width > 1, page.height > 1, image.size.height > 1,
              abs(image.size.width / image.size.height / (page.width / page.height) - 1) < 0.12 else { return nil }
        return TabOverviewFlight(
            direction: direction, tabID: tab.id, image: image, title: tab.displayTitle,
            pageFrame: page.offsetBy(dx: -viewport.minX, dy: -viewport.minY),
            cardFrame: card.offsetBy(dx: -viewport.minX, dy: -viewport.minY),
            compact: showsDomainGroups,
            startCornerRadius: swipe?.cornerRadius ?? 0
        )
    }

    private func selectedPreviewFlight(for tab: BrowserTab, in viewport: CGRect) -> TabOverviewFlight? {
        if tab.id == tabManager.activeTab?.id,
           let active = activePreviewFlight(in: viewport, direction: .closing) { return active }
        guard let card = previewLocation.frames[tab.id], card.width > 1, card.height > 1,
              card.intersection(viewport).width > 1, card.intersection(viewport).height > 1 else { return nil }
        let page = tabManager.activeWebViewModel?.webView.flatMap { web in
            web.window.map { web.convert(web.bounds, to: $0) }
        } ?? viewport
        return TabOverviewFlight(
            direction: .closing, tabID: tab.id, image: tab.webViewModel.snapshot, title: tab.displayTitle,
            pageFrame: page.offsetBy(dx: -viewport.minX, dy: -viewport.minY),
            cardFrame: card.offsetBy(dx: -viewport.minX, dy: -viewport.minY),
            compact: showsDomainGroups,
            crossfadesIntoPage: hasBrowserPage
        )
    }
}

private final class TabOverviewPreviewLocation {
    // Read by a presentation or selection action. Dragging and scrolling
    // update the location without invalidating the overlay's view hierarchy.
    var frames: [UUID: CGRect] = [:]
}

private struct TabOverviewPreviewFrames: PreferenceKey {
    static var defaultValue: [UUID: CGRect] { [:] }
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newer in newer })
    }
}

private extension EnvironmentValues {
    @Entry var tabOverviewMeasuresPreviews = false
    @Entry var tabOverviewMovingTabID: UUID?
}

private struct TabOverviewFlight {
    enum Direction { case opening, closing }

    let direction: Direction
    let tabID: UUID
    let image: UIImage?
    let title: String
    let pageFrame: CGRect
    let cardFrame: CGRect
    let compact: Bool
    var startCornerRadius: CGFloat = 0
    var crossfadesIntoPage = false
}

private struct TabOverviewMovingPreview: View, Animatable {
    let flight: TabOverviewFlight
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let start = flight.pageFrame
        let end = flight.cardFrame
        let size = CGSize(width: interpolate(start.width, end.width), height: interpolate(start.height, end.height))
        let cornerRadius = interpolate(flight.startCornerRadius, flight.compact ? 12 : 18)
        let imageSize = flight.image?.size ?? size
        let fillsWidth = (flight.compact || UIDevice.current.userInterfaceIdiom == .phone)
            && TabPreviewLayout.canFillWidth(snapshot: imageSize, card: end.size, allowsLargerBottomCrop: flight.compact)
        let scale = fillsWidth ? size.width / imageSize.width
            : min(size.width / imageSize.width, size.height / imageSize.height)

        Color(uiColor: .secondarySystemBackground)
            .overlay(alignment: fillsWidth ? .top : .center) {
                if let image = flight.image {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: imageSize.width * scale, height: imageSize.height * scale)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "globe").font(.title2)
                        Text(flight.title).font(.subheadline).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .position(x: interpolate(start.midX, end.midX), y: interpolate(start.midY, end.midY))
            .opacity(flight.crossfadesIntoPage ? min(1, progress * 4) : 1)
    }

    private func interpolate(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        start + (end - start) * progress
    }
}

// MARK: - Domain Groups

@MainActor
struct TabOverviewDomainGroup: Identifiable {
    let id: String
    let title: String
    var tabs: [BrowserTab]

    /// A confirmation only applies to tabs that still belong to its original snapshot.
    func tabIDsStillInGroup(_ currentTabs: [BrowserTab]) -> Set<UUID> {
        let originalIDs = Set(tabs.map(\.id))
        let currentGroup = Self.make(from: currentTabs).first { $0.id == id }
        return Set((currentGroup?.tabs ?? []).map(\.id)).intersection(originalIDs)
    }

    /// Keep the supplied overview order within each site and the first-seen order of
    /// sites. Only the conventional www alias is folded; unrelated subdomains,
    /// hosted sites and IP addresses must never be merged by a suffix guess.
    static func make(from tabs: [BrowserTab], preservingGroupOrder order: [String] = []) -> [Self] {
        var groups: [Self] = []
        var positions: [String: Int] = [:]
        for tab in tabs {
            let url = tab.webViewModel.currentURL ?? tab.suspendedURL
            let key: String
            let title: String
            if url?.scheme?.lowercased() == "webkit-extension" {
                key = "web-extensions"
                title = LanguageManager.shared.localizedString("web_extensions")
            } else if url?.isFileURL == true {
                key = "local-files"
                title = LanguageManager.shared.localizedString("library_files_tab")
            } else if var host = url?.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), !host.isEmpty {
                if host.hasPrefix("www.") { host.removeFirst(4) }
                key = "host:\(host)"
                title = host
            } else if let scheme = url?.scheme {
                key = "scheme:\(scheme.lowercased())"
                title = scheme + ":"
            } else {
                key = "new-tabs"
                title = LanguageManager.shared.localizedString("tab_new_tab")
            }
            if let position = positions[key] {
                groups[position].tabs.append(tab)
            } else {
                positions[key] = groups.count
                groups.append(Self(id: key, title: title, tabs: [tab]))
            }
        }
        guard !order.isEmpty else { return groups }
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let known = Set(order)
        return order.compactMap { byID[$0] } + groups.filter { !known.contains($0.id) }
    }
}

private struct TabSwitcherDomainGroups: View {
    @ObservedObject var tabManager: TabManager
    let tabs: [BrowserTab]
    let viewportSize: CGSize
    let onSelect: (Int) -> Void
    let onClose: (Int) -> Void
    let onDismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var orderedGroupIDs: [String] = []

    var body: some View {
        GeometryReader { geometry in
            let groups = TabOverviewDomainGroup.make(from: tabs, preservingGroupOrder: orderedGroupIDs)
                .map { TabOverviewDomainGroup(id: $0.id, title: tabManager.overviewGroupNames[$0.id] ?? $0.title, tabs: $0.tabs) }
                .sorted { tabManager.pinnedOverviewGroupIDs.contains($0.id) && !tabManager.pinnedOverviewGroupIDs.contains($1.id) }
            let positions = Dictionary(uniqueKeysWithValues: tabs.enumerated().map { ($0.element.id, $0.offset + 1) })
            let isWide = geometry.size.width >= 600
            let largeText = dynamicTypeSize.isAccessibilitySize
            let availableWidth = max(1, geometry.size.width - 48)
            let spacing: CGFloat = 12
            let minimumWidth: CGFloat = isWide ? (largeText ? 200 : 140) : (largeText ? 132 : 90)
            let maximumColumns = isWide ? (largeText ? 5 : 8) : (largeText ? 2 : 3)
            let fittingColumns = max(1, Int((availableWidth + spacing) / (minimumWidth + spacing)))
            let columns = min(maximumColumns, fittingColumns)
            let maximumWidth: CGFloat = isWide ? (largeText ? 280 : 196) : 156
            let cardWidth = min(maximumWidth, (availableWidth - CGFloat(columns - 1) * spacing) / CGFloat(columns))
            let previewHeight = min(132, max(96, geometry.size.height / 3.5 - 58))
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(groups) { group in
                        TabDomainGroupRow(
                            group: group, tabManager: tabManager,
                            positions: positions,
                            cardWidth: cardWidth, columnCount: columns, previewHeight: previewHeight,
                            viewportSize: viewportSize,
                            onSelect: onSelect, onClose: onClose,
                            onCloseGroup: closeGroup
                        )
                        .id(group.id)
                    }
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                .backgroundPreferenceValue(TabGroupOccupiedBoundsKey.self) { anchors in
                    GeometryReader { proxy in
                        TabGroupBlankTapGesture(excludedRects: anchors.map { proxy[$0] }, onTap: onDismiss)
                    }
                }
            }
            .accessibilityIdentifier("tabs.groups")
            .onAppear {
                if orderedGroupIDs.isEmpty { orderedGroupIDs = groups.map(\.id) }
            }
            .compatibleTopScrollAnchor()
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 8)
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 16)
                }
            }
        }
    }

    private func closeGroup(_ group: TabOverviewDomainGroup) {
        let ids = group.tabIDsStillInGroup(tabManager.tabs)
        guard !ids.isEmpty else { return }
        HapticsManager.light()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            tabManager.closeTabs(ids: ids)
        }
    }
}

private struct TabDomainGroupRow: View {
    let group: TabOverviewDomainGroup
    @ObservedObject var tabManager: TabManager
    let positions: [UUID: Int]
    let cardWidth: CGFloat
    let columnCount: Int
    let previewHeight: CGFloat
    let viewportSize: CGSize
    let onSelect: (Int) -> Void
    let onClose: (Int) -> Void
    let onCloseGroup: (TabOverviewDomainGroup) -> Void
    @State private var pendingClose: TabOverviewDomainGroup?
    @State private var renaming = false
    @State private var groupName = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var isCollapsed: Bool { tabManager.collapsedOverviewGroupIDs.contains(group.id) }
    private var isPinned: Bool { tabManager.pinnedOverviewGroupIDs.contains(group.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    HapticsManager.selection()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        tabManager.toggleCollapsedOverviewGroup(group.id)
                    }
                } label: { HStack(spacing: 8) {
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    if isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(Color.primary.opacity(0.8)) }
                    groupIcon
                    Text(group.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary.opacity(0.94))
                        .lineLimit(1)
                    Text("\(group.tabs.count)")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.65))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint(ToolText.text(isCollapsed ? "tab_group_expand" : "tab_group_collapse"))
                .accessibilityIdentifier("tabs.group.\(group.id)")
                Menu {
                    Button { tabManager.togglePinnedOverviewGroup(group.id) } label: {
                        Label(FeatureText.text(isPinned ? "Unpin group" : "Pin group"), systemImage: isPinned ? "pin.slash" : "pin")
                    }
                    Button { groupName = group.title; renaming = true } label: {
                        Label(FeatureText.text("Rename group"), systemImage: "pencil")
                    }
                    if tabManager.overviewGroupNames[group.id] != nil {
                        Button { tabManager.renameOverviewGroup(group.id, to: "") } label: {
                            Label(FeatureText.text("Use website name"), systemImage: "arrow.uturn.backward")
                        }
                    }
                    Button(role: .destructive) { pendingClose = group } label: {
                        Label(LanguageManager.shared.localizedString("tab_close_group"), systemImage: "trash")
                    }
                    .accessibilityIdentifier("tabs.group.close.\(group.id)")
                } label: { Image(systemName: "ellipsis").foregroundStyle(Color.primary.opacity(0.8)).frame(width: 44, height: 44) }
                .accessibilityLabel(LanguageManager.shared.localizedString("show_more"))
                .accessibilityIdentifier("tabs.group.options.\(group.id)")
                .confirmationDialog(LanguageManager.shared.localizedString("tab_close_group"), isPresented: Binding(
                    get: { pendingClose != nil },
                    set: { if !$0 { pendingClose = nil } }
                ), titleVisibility: .visible, presenting: pendingClose) { requested in
                    Button(LanguageManager.shared.localizedString("tab_close_group"), role: .destructive) {
                        pendingClose = nil
                        onCloseGroup(requested)
                    }
                    Button(LanguageManager.shared.localizedString("cancel"), role: .cancel) { pendingClose = nil }
                } message: { requested in
                    Text(String(format: LanguageManager.shared.localizedString("tab_close_group_confirm"),
                        requested.title, requested.tabs.count))
                }
                .alert(FeatureText.text("Rename group"), isPresented: $renaming) {
                    TextField(LanguageManager.shared.localizedString("group_name"), text: $groupName)
                    Button(LanguageManager.shared.localizedString("save")) { tabManager.renameOverviewGroup(group.id, to: groupName) }
                    Button(ToolText.text("cancel"), role: .cancel) {}
                }
            }
            .padding(.horizontal, 24)
            .anchorPreference(key: TabGroupOccupiedBoundsKey.self, value: .bounds) { [$0] }

            if !isCollapsed {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: 12, alignment: .top), count: columnCount), alignment: .leading, spacing: 14) {
                    ForEach(group.tabs) { tab in
                        TabOverviewCard(
                            tabID: tab.id,
                            webViewModel: tab.webViewModel,
                            keyword: tab.keyword,
                            isActive: tab.id == tabManager.activeTab?.id,
                            position: positions[tab.id] ?? 1,
                            total: tabManager.tabCount,
                            viewportSize: viewportSize,
                            onTap: { select(tab.id, action: onSelect) },
                            onClose: { select(tab.id, action: onClose) },
                            compactPreviewHeight: previewHeight,
                            isPinned: tab.isPinned,
                            onTogglePin: tabManager.isPrivateBrowsingSession ? nil : { tabManager.togglePin(for: tab.id) }
                        )
                        .frame(width: cardWidth)
                        .modifier(GroupedTabSwipeToClose(width: cardWidth) {
                            select(tab.id, action: onClose)
                        })
                        .anchorPreference(key: TabGroupOccupiedBoundsKey.self, value: .bounds) { [$0] }
                        .id(tab.id)
                    }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("tabs.group-row.\(group.id)")
            }
        }
    }

    @ViewBuilder private var groupIcon: some View {
        if let url = group.tabs.first.flatMap({ $0.webViewModel.currentURL ?? $0.suspendedURL }),
           WebsiteFaviconService.iconURL(for: url.absoluteString) != nil {
            BookmarkFaviconView(urlString: url.absoluteString, size: 20)
        } else {
            Image(systemName: group.id == "local-files" ? "doc" : "square.on.square")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
        }
    }

    private func select(_ id: UUID, action: (Int) -> Void) {
        if let index = tabManager.tabs.firstIndex(where: { $0.id == id }) { action(index) }
    }
}

private struct TabGroupOccupiedBoundsKey: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

/// Listen only to genuinely empty parts of the grouped scroll content. Reject
/// card/header touches before recognition so their menus, taps and left drags
/// never compete with this recognizer. Native scrolling keeps priority.
private struct TabGroupBlankTapGesture: UIViewRepresentable {
    var excludedRects: [CGRect]
    var onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> MarkerView {
        let view = MarkerView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.onHierarchyChange = { [weak coordinator = context.coordinator] marker in coordinator?.attach(to: marker) }
        return view
    }
    func updateUIView(_ view: MarkerView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attach(to: view)
    }
    static func dismantleUIView(_ view: MarkerView, coordinator: Coordinator) {
        view.onHierarchyChange = nil
        coordinator.detach()
    }

    final class MarkerView: UIView {
        var onHierarchyChange: ((MarkerView) -> Void)?
        override func didMoveToSuperview() { super.didMoveToSuperview(); onHierarchyChange?(self) }
        override func didMoveToWindow() { super.didMoveToWindow(); onHierarchyChange?(self) }
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TabGroupBlankTapGesture
        private weak var marker: MarkerView?
        private weak var scrollView: UIScrollView?
        private lazy var tap: UITapGestureRecognizer = {
            let gesture = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            gesture.name = "SouloTabGroupBlankTap"
            gesture.numberOfTouchesRequired = 1
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = false
            gesture.delegate = self
            return gesture
        }()
        init(parent: TabGroupBlankTapGesture) { self.parent = parent }
        func attach(to marker: MarkerView) {
            var ancestor = marker.superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            guard marker.window != nil, let scroll = ancestor as? UIScrollView else { detach(); return }
            if scrollView === scroll { self.marker = marker; return }
            detach()
            self.marker = marker; scrollView = scroll
            scroll.addGestureRecognizer(tap)
        }
        func detach() {
            scrollView?.removeGestureRecognizer(tap)
            marker = nil; scrollView = nil
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let marker, marker.window != nil, let scrollView,
                  !parent.excludedRects.isEmpty,
                  !scrollView.isDragging, !scrollView.isDecelerating else { return false }
            let point = touch.location(in: marker)
            return marker.bounds.contains(point) && !parent.excludedRects.contains { $0.contains(point) }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            otherGestureRecognizer === scrollView?.panGestureRecognizer
        }
        @objc private func tapped(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let scrollView,
                  !scrollView.isDragging, !scrollView.isDecelerating else { return }
            parent.onTap()
        }
    }
}

private struct GroupedTabSwipeToClose: ViewModifier {
    let width: CGFloat
    let onClose: () -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var isClosing = false

    private var threshold: CGFloat { min(48, max(28, width * 0.34)) }

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .opacity(isClosing ? 0 : 1)
            .background(alignment: .trailing) {
                Image(systemName: "trash")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.red)
                    .frame(width: 44, height: 44)
                    .background(.red.opacity(0.12), in: Circle())
                    .padding(.trailing, 5)
                    .opacity(min(1, -offset / threshold))
                    .accessibilityHidden(true)
            }
            .clipped()
            .allowsHitTesting(!isClosing)
            .background {
                GroupedTabLeftSwipeGesture(enabled: !voiceOverEnabled && !isClosing,
                    onChanged: { translation in
                        let next = min(0, max(-width, translation))
                        if next < -threshold, offset >= -threshold { HapticsManager.light() }
                        offset = next
                    }, onEnded: { translation, velocity, cancelled in
                        guard !isClosing else { return }
                        let projected = translation + min(0, velocity) * 0.15
                        let shouldClose = !cancelled && !voiceOverEnabled && (translation < -threshold
                            || (translation < -20 && projected < -width * 0.7))
                        if shouldClose {
                            if reduceMotion { isClosing = true; onClose(); return }
                            withAnimation(.easeOut(duration: 0.18)) { isClosing = true; offset = -width }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { onClose() }
                        } else {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.82)) { offset = 0 }
                        }
                    })
            }
            .onDisappear { if !isClosing { offset = 0 } }
    }
}

/// Reject non-leftward drags before recognition, so the enclosing ScrollView
/// can begin its own pan on the same touch sequence. A SwiftUI onChanged guard
/// runs after recognition and cannot reliably hand that gesture back.
private struct GroupedTabLeftSwipeGesture: UIViewRepresentable {
    var enabled: Bool
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> MarkerView {
        let view = MarkerView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.onHierarchyChange = { [weak coordinator = context.coordinator] view in
            coordinator?.attach(to: view)
        }
        return view
    }

    func updateUIView(_ view: MarkerView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attach(to: view)
    }

    static func dismantleUIView(_ view: MarkerView, coordinator: Coordinator) {
        view.onHierarchyChange = nil
        coordinator.detach()
    }

    final class MarkerView: UIView {
        var onHierarchyChange: ((MarkerView) -> Void)?
        override func didMoveToSuperview() { super.didMoveToSuperview(); onHierarchyChange?(self) }
        override func didMoveToWindow() { super.didMoveToWindow(); onHierarchyChange?(self) }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: GroupedTabLeftSwipeGesture
        private weak var marker: MarkerView?
        private weak var scrollView: UIScrollView?
        private var isDetaching = false
        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            recognizer.name = "SouloGroupedTabLeftSwipe"
            recognizer.maximumNumberOfTouches = 1
            recognizer.cancelsTouchesInView = true
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            return recognizer
        }()

        init(parent: GroupedTabLeftSwipeGesture) { self.parent = parent }

        func attach(to marker: MarkerView) {
            var ancestor = marker.superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            guard marker.window != nil, let scroll = ancestor as? UIScrollView else { detach(); return }
            if scrollView === scroll { self.marker = marker; return }
            detach()
            self.marker = marker
            scrollView = scroll
            scroll.addGestureRecognizer(pan)
        }

        func detach() {
            isDetaching = true
            scrollView?.removeGestureRecognizer(pan)
            marker = nil
            scrollView = nil
            isDetaching = false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard parent.enabled, let marker, marker.window != nil else { return false }
            return marker.bounds.contains(touch.location(in: marker))
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.enabled, let scrollView else { return false }
            let velocity = pan.velocity(in: scrollView)
            let translation = pan.translation(in: scrollView)
            let direction = abs(velocity.x) + abs(velocity.y) > 0.01 ? velocity : translation
            return direction.x < 0 && abs(direction.x) > abs(direction.y) * 1.35
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // This is per attempt, not a permanent dependency for every card
            // ever visited. Vertical pans fail here before the list starts.
            parent.enabled && otherGestureRecognizer === scrollView?.panGestureRecognizer
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard !isDetaching, let scrollView else { return }
            let translation = pan.translation(in: scrollView).x
            switch pan.state {
            case .began, .changed:
                if parent.enabled { parent.onChanged(translation) }
            case .ended:
                parent.onEnded(translation, pan.velocity(in: scrollView).x, !parent.enabled)
            case .cancelled, .failed:
                parent.onEnded(translation, 0, true)
            default: break
            }
        }
    }
}

// MARK: - Tab Switcher Carousel

private struct TabSwitcherCarousel: View {
    @ObservedObject var tabManager: TabManager
    let tabs: [BrowserTab]
    let pageViewport: CGSize
    let onSelect: (Int) -> Void
    let onClose: (Int) -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var isHorizontalDragging = false
    @State private var focusedTabID: UUID?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    private var focusedIndex: Int {
        focusedTabID.flatMap { id in tabs.firstIndex { $0.id == id } }
            ?? 0
    }

    private func previewIndices(stepDistance: CGFloat) -> Range<Int> {
        guard !tabs.isEmpty else { return 0..<0 }
        let offset = stepDistance > 0 ? Int((dragOffset / stepDistance).rounded()) : 0
        let center = min(max(focusedIndex - offset, 0), tabs.count - 1)
        return max(0, center - 2)..<min(tabs.count, center + 3)
    }

    var body: some View {
        GeometryReader { geo in
            let previewRatio = TabPreviewLayout.aspect(isPad: UIDevice.current.userInterfaceIdiom == .pad,
                snapshot: tabManager.activeTab?.webViewModel.snapshot?.size,
                viewport: pageViewport)
            let cardWidth = TabPreviewLayout.width(viewport: geo.size, aspect: previewRatio,
                isPad: UIDevice.current.userInterfaceIdiom == .pad)
            let cardSpacing = -cardWidth * 0.24
            let stepDistance = cardWidth + cardSpacing

            ZStack {
                // Only nearby cards participate in layout, image loading and
                // gestures, regardless of the number of saved tabs.
                ForEach(previewIndices(stepDistance: stepDistance).map { ($0, tabs[$0]) }, id: \.1.id) { index, tab in
                    TabSwitcherCardItem(
                        index: index,
                        tab: tab,
                        isActive: tab.id == tabManager.activeTab?.id,
                        focusedIndex: focusedIndex,
                        cardWidth: cardWidth,
                        stepDistance: stepDistance,
                        dragOffset: dragOffset,
                        viewportWidth: geo.size.width,
                        viewportSize: pageViewport,
                        onSelect: { _ in
                            if let index = tabManager.tabs.firstIndex(where: { $0.id == tab.id }) { onSelect(index) }
                        },
                        onClose: { _ in
                            guard let actualIndex = tabManager.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
                            if index == focusedIndex {
                                let neighbor = index + 1 < tabs.count ? index + 1 : index - 1
                                focusedTabID = tabs.indices.contains(neighbor) ? tabs[neighbor].id : nil
                            }
                            onClose(actualIndex)
                        },
                        tabManager: tabManager
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard !voiceOverEnabled, tabs.count > 1 else { return }
                        let isHorizontal = abs(value.translation.width) > abs(value.translation.height)

                        if !isHorizontalDragging && isHorizontal {
                            isHorizontalDragging = true
                        }

                        if isHorizontalDragging {
                            dragOffset = resistedOffset(value.translation.width, stepDistance: stepDistance)
                        }
                    }
                    .onEnded { value in
                        guard !voiceOverEnabled else {
                            resetDrag()
                            return
                        }
                        guard isHorizontalDragging else {
                            resetDrag()
                            return
                        }

                        let projected = resistedOffset(value.predictedEndTranslation.width, stepDistance: stepDistance)
                        let targetIndex = targetIndex(for: projected, stepDistance: stepDistance)

                        if targetIndex != focusedIndex {
                            HapticsManager.selection()
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                                focusedTabID = tabs[targetIndex].id
                                dragOffset = 0
                            }
                        } else {
                            resetDrag()
                        }
                        isHorizontalDragging = false
                    }
            )
            .onAppear { focusedTabID = tabs.first?.id }
            .onCompatibleChange(of: tabs.map(\.id)) { _, ids in
                if let focusedTabID, ids.contains(focusedTabID) { return }
                focusedTabID = tabs.first?.id
                resetDrag()
            }
            .accessibilityScrollAction { direction in
                let delta = direction == .leading ? 1 : -1
                let index = min(max(focusedIndex + delta, 0), tabs.count - 1)
                if tabs.indices.contains(index) { focusedTabID = tabs[index].id }
            }
            .overlay(alignment: .bottom) {
                if tabs.count > 20 {
                    VStack(spacing: 0) {
                        Text("\(focusedIndex + 1) / \(tabs.count)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                        Slider(value: Binding(
                            get: { Double(focusedIndex) },
                            set: { value in
                                let index = Int(value)
                                if tabs.indices.contains(index) { focusedTabID = tabs[index].id }
                            }
                        ), in: 0...Double(tabs.count - 1), step: 1)
                        .tint(.white)
                        .accessibilityLabel(LanguageManager.shared.localizedString("tab_tabs"))
                        .accessibilityValue("\(focusedIndex + 1) / \(tabs.count)")
                        .accessibilityIdentifier("tabs.position")
                    }
                    .padding(.horizontal, 40)
                    .offset(y: 42)
                }
            }
        }
    }

    private func resetDrag() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            dragOffset = 0
        }
        isHorizontalDragging = false
    }

    private func resistedOffset(_ proposed: CGFloat, stepDistance: CGFloat) -> CGFloat {
        let activeIndex = focusedIndex
        let rightLimit = CGFloat(activeIndex) * stepDistance
        let leftLimit = CGFloat(max(tabs.count - 1 - activeIndex, 0)) * stepDistance

        if proposed > rightLimit {
            return rightLimit + (proposed - rightLimit) * 0.24
        }
        if proposed < -leftLimit {
            return -leftLimit + (proposed + leftLimit) * 0.24
        }
        return proposed
    }

    private func targetIndex(for projectedOffset: CGFloat, stepDistance: CGFloat) -> Int {
        guard stepDistance > 0 else { return focusedIndex }
        let rawDelta = -projectedOffset / stepDistance
        var delta = Int(rawDelta.rounded())

        if delta == 0, abs(projectedOffset) > stepDistance * 0.22 {
            delta = projectedOffset < 0 ? 1 : -1
        }

        let proposedIndex = focusedIndex + delta
        return min(max(proposedIndex, 0), max(tabs.count - 1, 0))
    }
}

// MARK: - Tab Switcher Card Item (Extracted to prevent compiler timeout)

private struct TabSwitcherCardItem: View {
    let index: Int
    let tab: BrowserTab
    let isActive: Bool
    let focusedIndex: Int
    let cardWidth: CGFloat
    let stepDistance: CGFloat
    let dragOffset: CGFloat
    let viewportWidth: CGFloat
    let viewportSize: CGSize
    let onSelect: (Int) -> Void
    let onClose: (Int) -> Void
    @ObservedObject var tabManager: TabManager

    var body: some View {
        let baseOffsetX = CGFloat(index - focusedIndex) * stepDistance + dragOffset
        let layerDistance = stepDistance > 0 ? abs(baseOffsetX / stepDistance) : 0
        let zIndexVal = 100.0 - min(layerDistance, 5.0)

        GeometryReader { _ in
            let normalizedDistance = stepDistance > 0 ? (baseOffsetX / stepDistance) : 0.0
            let clampedDistance = min(abs(normalizedDistance), 1.4)
            let centeredness = max(0.0, 1.0 - clampedDistance / 1.4)

            let scaleVal = 0.82 + centeredness * 0.18
            let offsetValX = normalizedDistance * cardWidth * -0.14
            let offsetValY = (1.0 - centeredness) * 22.0
            let opacityVal = 0.74 + centeredness * 0.26

            ZStack {
                CardSwipeWrapper(
                    index: index,
                    onClose: { onClose(index) },
                    onTap: { onSelect(index) }
                ) {
                    TabOverviewCard(
                        tabID: tab.id,
                        webViewModel: tab.webViewModel,
                        keyword: tab.keyword,
                        suspendedURL: tab.suspendedURL,
                        isActive: isActive,
                        position: index + 1,
                        total: tabManager.tabs.count,
                        viewportSize: viewportSize,
                        onTap: { onSelect(index) },
                        onClose: { onClose(index) },
                        isPinned: tab.isPinned,
                        onTogglePin: tabManager.isPrivateBrowsingSession ? nil : { tabManager.togglePin(for: tab.id) }
                    )
                }
                .scaleEffect(scaleVal)
                .offset(x: baseOffsetX + offsetValX, y: offsetValY)
                .opacity(opacityVal)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: cardWidth)
        .zIndex(zIndexVal)
    }
}

// MARK: - Card Swipe Wrapper for Gesture dismiss

struct CardSwipeWrapper<Content: View>: View {
    let index: Int
    let onClose: () -> Void
    let onTap: () -> Void
    let content: Content

    @State private var dragOffset: CGSize = .zero
    @State private var isDismissed = false
    @State private var isDraggingVertically = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    init(index: Int, onClose: @escaping () -> Void, onTap: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.index = index
        self.onClose = onClose
        self.onTap = onTap
        self.content = content()
    }

    var body: some View {
        content
            .offset(y: dragOffset.height)
            .opacity(isDismissed ? 0 : (1.0 - min(max(0, -dragOffset.height) / 250.0, 0.85)))
            .scaleEffect(isDismissed ? 0.8 : (1.0 - min(max(0, -dragOffset.height) / 1000.0, 0.15)))
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard !voiceOverEnabled else { return }
                        let isVertical = abs(value.translation.height) > abs(value.translation.width)

                        if !isDraggingVertically && isVertical {
                            isDraggingVertically = true
                        }

                        if isDraggingVertically {
                            // Only allow dragging upwards (or tiny bit down with resistance)
                            let previousHeight = dragOffset.height
                            if value.translation.height < 0 {
                                dragOffset = value.translation

                                // Haptic feedback when crossing the threshold
                                if value.translation.height < -120 && previousHeight >= -120 {
                                    HapticsManager.light()
                                }
                            } else {
                                dragOffset = CGSize(width: 0, height: value.translation.height * 0.15)
                            }
                        }
                    }
                    .onEnded { value in
                        guard !voiceOverEnabled else {
                            dragOffset = .zero
                            isDraggingVertically = false
                            return
                        }
                        if isDraggingVertically {
                            let velocity = value.predictedEndLocation.y - value.location.y
                            if value.translation.height < -100 || velocity < -150 {
                                // Fly away animation
                                HapticsManager.light()
                                withAnimation(.easeOut(duration: 0.22)) {
                                    dragOffset = CGSize(width: 0, height: -600)
                                    isDismissed = true
                                }
                                // Call onClose after animation
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                                    onClose()
                                }
                            } else {
                                // Snap back
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                                    dragOffset = .zero
                                }
                            }
                        }
                        isDraggingVertically = false
                    }
            )
    }
}

// MARK: - Tab Overview Card (observes WebViewModel directly)

private struct TabOverviewTapSurface: UIViewRepresentable {
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.accessibilityElementsHidden = true
        let tap = TapRecognizer(target: context.coordinator, action: #selector(Coordinator.selectCard))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.onTap = onTap
    }

    final class Coordinator: NSObject {
        var onTap: () -> Void
        init(onTap: @escaping () -> Void) { self.onTap = onTap }
        @objc func selectCard() { onTap() }
    }

    private final class TapRecognizer: UITapGestureRecognizer {
        private var start: CGPoint?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard start == nil, touches.count == 1, let touch = touches.first else {
                state = .failed
                return
            }
            start = touch.location(in: touch.window)
            super.touchesBegan(touches, with: event)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard staysWithinTapDistance(touches, event: event) else { state = .failed; return }
            super.touchesMoved(touches, with: event)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            guard staysWithinTapDistance(touches, event: event) else { state = .failed; return }
            super.touchesEnded(touches, with: event)
        }

        override func reset() {
            super.reset()
            start = nil
        }

        private func staysWithinTapDistance(_ touches: Set<UITouch>, event: UIEvent) -> Bool {
            guard let start else { return false }
            // The card can move with the carousel. Measure in window coordinates
            // and check the final sample even if a quick flick skipped a move event.
            func movedTooFar(_ touch: UITouch) -> Bool {
                let point = touch.location(in: touch.window)
                let dx = point.x - start.x, dy = point.y - start.y
                return dx * dx + dy * dy > 5 * 5
            }
            return !touches.contains { touch in
                movedTooFar(touch) || event.coalescedTouches(for: touch)?.contains(where: movedTooFar) == true
            }
        }
    }
}

private struct TabOverviewCard: View {
    let tabID: UUID
    @ObservedObject var webViewModel: WebViewModel
    let keyword: String?
    var suspendedURL: URL? = nil
    let isActive: Bool
    let position: Int
    let total: Int
    var viewportSize: CGSize = .zero
    let onTap: () -> Void
    let onClose: () -> Void
    var compactPreviewHeight: CGFloat? = nil
    var isPinned = false
    var onTogglePin: (() -> Void)? = nil
    @AppStorage("is_incognito") private var isIncognito = false
    @ScaledMetric(relativeTo: .caption) private var compactTitleHeight: CGFloat = 30
    @Environment(\.tabOverviewMeasuresPreviews) private var measuresPreviews
    @Environment(\.tabOverviewMovingTabID) private var movingTabID

    private var displayTitle: String {
        let title = webViewModel.pageTitle
        if !title.isEmpty { return title }
        if let host = webViewModel.currentURL?.host { return host }
        if let kw = keyword, !kw.isEmpty { return kw }
        return LanguageManager.shared.localizedString("tab_new_tab")
    }

    private var subtitle: String {
        if let host = webViewModel.currentURL?.host { return host }
        if let kw = keyword, !kw.isEmpty { return kw }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compactPreviewHeight == nil ? 10 : 7) {
            if let compactPreviewHeight {
                previewSurface
                    .frame(height: compactPreviewHeight)
                    .background { previewFrameReader }
                tabTitle
                    .font(.caption.weight(isActive ? .semibold : .medium))
                    .foregroundStyle(Color.primary.opacity(isActive ? 1 : 0.78))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: compactTitleHeight, maxHeight: compactTitleHeight, alignment: .topLeading)
                    .padding(.horizontal, 2)
            } else {
                cardHeader
                    .padding(.horizontal, 4)
                    .frame(height: 44)
                previewSurface
                    .aspectRatio(TabPreviewLayout.aspect(isPad: UIDevice.current.userInterfaceIdiom == .pad,
                        snapshot: webViewModel.snapshot?.size,
                        viewport: viewportSize), contentMode: .fit)
                    .background { previewFrameReader }
            }
        }
        .allowsHitTesting(false)
        .overlay { TabOverviewTapSurface(onTap: onTap) }
        .contentShape(Rectangle())
        .contextMenu {
            if let onTogglePin {
                Button(action: onTogglePin) {
                    tabContextLabel(pinTitleKey, systemImage: isPinned ? "pin.slash" : "pin")
                }
            }
            Button(role: .destructive) {
                onClose()
            } label: {
                Label(LanguageManager.shared.localizedString("tab_close"), systemImage: "xmark")
            }

            if let url = webViewModel.currentURL {
                Button {
                    UIPasteboard.general.url = url
                    HapticsManager.success()
                    NotificationCenter.default.post(name: .linkCopied, object: nil)
                } label: {
                    tabContextLabel("copy_link", systemImage: "doc.on.doc")
                }

                Button {
                    NotificationCenter.default.post(
                        name: .openInNewTab,
                        object: nil,
                        userInfo: ["url": url]
                    )
                } label: {
                    tabContextLabel("tab_duplicate", systemImage: "plus.square.on.square")
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            AppAccessibility.formatted(
                "accessibility_tab_position",
                displayTitle,
                position,
                total
            )
        )
        .accessibilityValue(
            isActive
                ? LanguageManager.shared.localizedString("accessibility_active_tab")
                : subtitle
        )
        .accessibilityHint(LanguageManager.shared.localizedString("accessibility_open_tab_hint"))
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction {
            onTap()
        }
        .accessibilityAction(named: Text(LanguageManager.shared.localizedString("tab_close"))) {
            onClose()
        }
        .accessibilityIdentifier(webViewModel.snapshot == nil ? "tabs.card.placeholder" : "tabs.card.preview")
        .accessibilityActions {
            if let onTogglePin {
                Button(LanguageManager.shared.localizedString(pinTitleKey), action: onTogglePin)
            }
        }
        .task(id: "\(webViewModel.snapshotRevision)-\(viewportSize.width)-\(viewportSize.height)") {
            // Fast drags and the position slider can pass many cards. Let
            // transient cards leave before queueing their image reads.
            do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
            await webViewModel.prepareOverviewSnapshot(viewport: viewportSize,
                maximumPixelSize: compactPreviewHeight == nil ? 1600 : 512)
        }
        .onDisappear {
            // Keep the current page's matching image ready for another opening.
            if isActive, measuresPreviews, webViewModel.webView?.window != nil { return }
            if !webViewModel.showSnapshotWhileRestoring { webViewModel.releaseSnapshotMemory() }
        }
    }

    @ViewBuilder
    private var previewFrameReader: some View {
        if measuresPreviews {
            GeometryReader { proxy in
                Color.clear.preference(key: TabOverviewPreviewFrames.self, value: [tabID: proxy.frame(in: .global)])
            }
        }
    }

    private var pinTitleKey: String { isPinned ? "tab_unpin_one" : "tab_pin_one" }

    private var tabTitle: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(displayTitle)
        }
    }

    private var cardHeader: some View {
        let url = webViewModel.currentURL ?? suspendedURL
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let iconSize: CGFloat = isPhone ? 18 : 20
        let iconSlotSize: CGFloat = isPhone ? iconSize : 32
        return HStack(spacing: isPhone ? 6 : 10) {
            Group {
                if !isIncognito, let url, WebsiteFaviconService.iconURL(for: url.absoluteString) != nil {
                    BookmarkFaviconView(urlString: url.absoluteString, size: iconSize)
                } else {
                    Image(systemName: overviewIcon(for: url))
                        .font(.system(size: isPhone ? 13 : 15, weight: .semibold))
                        .foregroundStyle(isPhone ? .white : Color.primary.opacity(0.82))
                }
            }
            .frame(width: iconSlotSize, height: iconSlotSize)
            .background {
                if isPhone {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(.black.opacity(0.14))
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.regularMaterial)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: isPhone ? 4 : 8, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                tabTitle
                    .font(.system(size: isPhone ? 14 : 17, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(.white.opacity(isActive ? 1 : 0.88))
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.24), radius: 2, y: 1)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: isPhone ? 11 : 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)
        }
    }

    private func overviewIcon(for url: URL?) -> String {
        switch url?.scheme?.lowercased() {
        case "webkit-extension": return "puzzlepiece.extension"
        case "file": return "doc"
        case nil, "about": return "square.on.square"
        default: return "globe"
        }
    }

    private var previewSurface: some View {
        let radius: CGFloat = compactPreviewHeight == nil ? 18 : 12
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color(UIColor.secondarySystemBackground))
            // The card owns the aspect ratio. Snapshot dimensions must never
            // participate in layout because WKWebView can briefly report a
            // transitional viewport while the switcher is opening.
            .overlay {
                GeometryReader { proxy in
                    preview
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                        .clipped()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                if isActive || compactPreviewHeight != nil {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(.white.opacity(isActive ? 0.28 : 0.12), lineWidth: isActive ? 0.75 : 0.5)
                }
            }
            .shadow(
                color: .black.opacity(isActive ? 0.30 : 0.24),
                radius: compactPreviewHeight == nil ? (isActive ? 26 : 18) : 6,
                y: compactPreviewHeight == nil ? (isActive ? 14 : 10) : 3
            )
            .opacity(tabID == movingTabID ? 0 : 1)
    }

    @ViewBuilder
    private var preview: some View {
        if let snapshot = webViewModel.snapshot {
            TabSnapshotPreview(image: snapshot,
                               prefersFullWidth: compactPreviewHeight != nil || UIDevice.current.userInterfaceIdiom == .phone,
                               allowsLargerBottomCrop: compactPreviewHeight != nil)
        } else {
            Rectangle()
                .fill(Color(UIColor.tertiarySystemFill).opacity(0.5))
                .overlay {
                    if webViewModel.currentURL == nil {
                        Image(systemName: "plus")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(.quaternary)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: webViewModel.errorMessage == nil ? "globe" : "wifi.exclamationmark")
                                .font(.system(size: 30, weight: .light))
                                .foregroundStyle(.quaternary)
                            if let host = webViewModel.currentURL?.host {
                                Text(host)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 12)
                            }
                            Text(LanguageManager.shared.localizedString(webViewModel.errorMessage == nil ? "browser_open_page" : "load_error"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
        }
    }
}

/// The same count symbol appears in the toolbar and the More panel.
struct TabCountSymbol: View {
    let count: Int
    var outlineOpacity = 1.0
    var numberOpacity = 1.0
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(lineWidth: 1.5).frame(width: count > 99 ? 22 : 18, height: 18)
                .opacity(outlineOpacity)
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .opacity(numberOpacity)
        }.frame(width: 23, height: 23)
        .accessibilityHidden(true)
    }
}

// MARK: - Tab Count Badge (for toolbar)

struct TabCountBadge: View {
    let count: Int
    var glassTint: Color? = nil
    var scale: CGFloat = 1
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            TabCountSymbol(count: count, outlineOpacity: 0.72, numberOpacity: 0.86)
            .scaleEffect(BrowserChromeLayout.toolbarContentScale(scale: scale))
            .foregroundStyle(Color.primary)
            .frame(width: AppControlMetrics.iconDiameter * scale, height: AppControlMetrics.iconDiameter * scale)
            .contentShape(Circle())
            .browserToolbarButtonGlass(tint: glassTint)
            .frame(width: AppControlMetrics.minimumHitSize, height: BrowserChromeLayout.toolbarHitHeight(scale: scale))
        }
        .accessibilityLabel("\(count) \(LanguageManager.shared.localizedString("tab_tabs"))")
        .accessibilityIdentifier("browser.tabs")
        .accessibilityHint(LanguageManager.shared.localizedString("accessibility_tab_overview_hint"))
    }
}

// MARK: - View Extension for Tab Overview Scale

extension View {
    func tabOverviewBackground(isActive: Bool) -> some View {
        // Preserve structural identity: branching here dismantles and reattaches
        // the live WKWebView while WebKit is presenting its text-selection menu.
        // Keep layout and safe-area geometry unchanged during presentation.
        // Extending safe areas only while active moves both browser toolbars,
        // causing visible jumps beneath the full-screen backdrop.
        self
            .opacity(isActive ? 0.45 : 1)
            .allowsHitTesting(!isActive)
            .accessibilityHidden(isActive)
    }
}

// Native context menus otherwise inherit the app accent color for template images.
@MainActor
private func tabContextLabel(_ key: String, systemImage: String) -> some View {
    Label {
        Text(LanguageManager.shared.localizedString(key))
    } icon: {
        if let image = UIImage(systemName: systemImage)?.withTintColor(.label, renderingMode: .alwaysOriginal) {
            Image(uiImage: image)
        } else {
            Image(systemName: systemImage).foregroundStyle(.primary)
        }
    }
}

struct TabSnapshotPreview: View {
    let image: UIImage
    var prefersFullWidth = false
    var allowsLargerBottomCrop = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if prefersFullWidth, TabPreviewLayout.canFillWidth(snapshot: image.size, card: geometry.size,
                                                                  allowsLargerBottomCrop: allowsLargerBottomCrop) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                } else {
                    if abs(image.size.width / max(1, image.size.height) - geometry.size.width / max(1, geometry.size.height)) > 0.02 {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped().scaleEffect(1.12).blur(radius: 14, opaque: true)
                            .overlay(Color.black.opacity(0.12))
                    }
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }
        .accessibilityHidden(true)
    }
}

/// The current window owns iPad card geometry; cached portrait images cannot pin it.
enum TabPreviewLayout {
    static func canFillWidth(snapshot: CGSize, card: CGSize, allowsLargerBottomCrop: Bool = false) -> Bool {
        guard snapshot.width > 0, snapshot.height > snapshot.width,
              card.width > 0, card.height > card.width else { return false }
        let snapshotAspect = snapshot.width / snapshot.height
        let cardAspect = card.width / card.height
        // Filling the card may trim up to 16% off the bottom, keeping both side edges intact.
        return snapshotAspect < cardAspect && (allowsLargerBottomCrop || snapshotAspect >= cardAspect * 0.84)
    }

    static func aspect(isPad: Bool, snapshot: CGSize?, viewport: CGSize) -> CGFloat {
        guard isPad else { return 0.56 }
        for size in [viewport, snapshot].compactMap({ $0 }) {
            if size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
                return min(3, max(0.4, size.width / size.height))
            }
        }
        return 4.0 / 3.0
    }
    static func width(viewport: CGSize, aspect: CGFloat, isPad: Bool) -> CGFloat {
        guard isPad else { return min(max(viewport.width * 0.64, 220), 340) }
        return max(1, min(720, viewport.width * 0.68, max(1, viewport.height - 80) * aspect))
    }
}


private struct BrowserTabOptionsPanel: View {
    @ObservedObject var tabManager: TabManager
    @AppStorage("show_top_tab_bar") private var showTopTabBar = BrowserInitialPreferences.showsTopTabBarByDefault
    var dismissWhenHidingBar = false
    var onHidingTabBar: (() -> Void)? = nil
    let onDismiss: () -> Void
    let onNewTab: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Toggle(isOn: Binding(get: { showTopTabBar }, set: { value in
                if !value && dismissWhenHidingBar { onDismiss(); onHidingTabBar?() }
                showTopTabBar = value
            })) {
                Text(ToolText.text("show_top_tab_bar"))
                    .font(.subheadline.weight(.semibold))
            }
            .tint(Color.themePrimary)
            .accessibilityIdentifier("tabs.show-top-bar")

            HStack(spacing: 12) {
                tabBarPreview(isVisible: true)
                tabBarPreview(isVisible: false)
            }
            .accessibilityHidden(true)
            Text(ToolText.text("top_tab_bar_hint"))
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            Divider()
            Button {
                onDismiss()
                onNewTab()
            } label: {
                Label(LanguageManager.shared.localizedString("tab_new_tab"), systemImage: "plus")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier("tabs.new-tab")
            if tabManager.tabs.count > 1 {
                Button {
                    onDismiss()
                    tabManager.closeOtherTabs()
                } label: {
                    Label(LanguageManager.shared.localizedString("tab_close_others"), systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("tabs.close-others")
            }
            Button(role: .destructive) {
                onDismiss()
                tabManager.closeAllTabs()
            } label: {
                Label(LanguageManager.shared.localizedString("tab_close_all"), systemImage: "trash")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.red)
            .accessibilityIdentifier("tabs.close-all")
        }
        .buttonStyle(.plain)
        .padding(16)
        .frame(width: 300)
    }

    private func tabBarPreview(isVisible: Bool) -> some View {
        VStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 7) {
                if isVisible {
                    HStack(spacing: 4) {
                        Capsule().fill(Color.themePrimary.opacity(0.65))
                        Capsule().fill(Color.primary.opacity(0.14))
                    }
                    .frame(height: 12)
                }
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.16)).frame(height: 6)
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.09)).frame(height: 5)
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.09)).frame(width: 55, height: 5)
                Spacer(minLength: 0)
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: 10)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .frame(height: 88)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(
                showTopTabBar == isVisible ? Color.themePrimary.opacity(0.65) : Color.primary.opacity(0.12), lineWidth: 1))
            Text(LanguageManager.shared.localizedString(isVisible ? "accessibility_enabled" : "accessibility_disabled"))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

}


struct TopTabBarRecoveryView: View {
    let tabCount: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label(ToolText.text("top_tab_bar_hidden_title"), systemImage: "rectangle.topthird.inset.filled")
                    .font(.title3.weight(.semibold))
                illustration.accessibilityHidden(true)
                Text(ToolText.text("top_tab_bar_reopen_hint"))
                    .font(.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24).frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button { dismiss() } label: {
                Text(ToolText.text("done"))
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
            }
                .buttonStyle(.borderedProminent).tint(Color.themePrimary)
                .padding(.horizontal, 24).padding(.bottom, 16)
                .accessibilityIdentifier("tabs.recovery.dismiss")
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var illustration: some View {
        HStack(spacing: 12) {
            VStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)).frame(height: 6)
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)).frame(height: 6)
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    Image(systemName: "house").font(.caption)
                    Capsule().fill(Color.primary.opacity(0.1)).frame(height: 12)
                    TabCountSymbol(count: max(1, tabCount))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.themePrimary)
                        .frame(width: 32, height: 32)
                        .background(Color.themePrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(12).frame(maxWidth: .infinity).frame(height: 116)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "ellipsis").font(.title3.weight(.semibold))
                HStack(spacing: 6) {
                    Text(ToolText.text("show_top_tab_bar")).font(.caption2.weight(.semibold))
                    Spacer(minLength: 0)
                    Capsule().fill(Color.themePrimary).frame(width: 32, height: 20)
                        .overlay(alignment: .trailing) { Circle().fill(.white).padding(2).frame(width: 20, height: 20) }
                }
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)).frame(height: 5)
            }
            .padding(12).frame(maxWidth: .infinity).frame(height: 116)
            .background(Color.themePrimary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.themePrimary.opacity(0.3), lineWidth: 1))
        }
    }
}
