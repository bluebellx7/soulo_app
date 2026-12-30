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
                            },
                            onMoveToWindow: {
                                if let configuration = BrowserWindowTransferService.shared.prepare(from: tabManager, tabID: tab.id) {
                                    openWindow(value: configuration)
                                }
                            }
                        )
                        .id(tab.id)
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
                        usesAppAppearance: true, fitsContentHeight: true, animatesFromAnchor: true) {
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
    let onMoveToWindow: () -> Void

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
        .appContextMenu {
            if UIDevice.current.userInterfaceIdiom == .pad {
                Button(FeatureText.text("Move tab to new window"), action: onMoveToWindow)
            }
            Button(role: .destructive) {
                onClose()
            } label: {
                Label(LanguageManager.shared.localizedString("tab_close"), systemImage: "xmark")
            }
        }
    }
}

// MARK: - Tab Switcher Overlay

extension EnvironmentValues {
    @Entry var tabOverviewZoom: TabOverviewZoom?
}

/// The surface above the switcher survives dismissal. Card markers are
/// transparent and report no geometry while dragging or scrolling.
struct TabZoomSurface: UIViewRepresentable {
    let zoom: TabOverviewZoom
    var model: WebViewModel? = nil
    var radius: CGFloat = 0
    var isGrid = false

    final class Surface: UIView {
        weak var model: WebViewModel?
        weak var zoom: TabOverviewZoom?
        var radius: CGFloat = 0
        var isGrid = false

        override var bounds: CGRect {
            didSet {
                if oldValue.size != bounds.size, zoom?.canvas === self { zoom?.cancel() }
            }
        }
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.isUserInteractionEnabled = false
        surface.accessibilityElementsHidden = true
        return surface
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.zoom = zoom
        view.model = model
        view.radius = radius
        view.isGrid = isGrid
        if let model {
            zoom.cards.setObject(view, forKey: model)
        } else {
            zoom.canvas = view
        }
    }
}

@MainActor
final class TabOverviewZoom {
    static let duration: TimeInterval = 0.36
    static let damping: CGFloat = 0.89
    fileprivate weak var canvas: UIView?
    fileprivate let cards = NSMapTable<WebViewModel, TabZoomSurface.Surface>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .weakMemory)
    private weak var moving: UIView?
    private weak var openingModel: WebViewModel?
    private var animator: UIViewPropertyAnimator?
    private var pending: UUID?

    func cancel() {
        pending = nil
        if animator?.state == .active { animator?.stopAnimation(true) }
        animator = nil
        openingModel = nil
        moving?.removeFromSuperview()
        moving = nil
    }

    func open(from model: WebViewModel?) {
        cancel()
        guard let model else { return }
        let request = UUID()
        pending = request
        // SwiftUI can install the card before its first layout, especially
        // after rotation. Don't hold up the switcher waiting for WebKit.
        DispatchQueue.main.async { [weak self, weak model] in
            guard let self, let model else { return }
            startWhenLaidOut(model, request: request, retries: 2)
        }
    }

    private func startWhenLaidOut(_ model: WebViewModel, request: UUID, retries: Int) {
        guard pending == request else { return }
        if retries > 0, cards.object(forKey: model)?.window == nil ||
            cards.object(forKey: model)?.bounds.isEmpty != false {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(12)) { [weak self, weak model] in
                guard let self, let model else { return }
                startWhenLaidOut(model, request: request, retries: retries - 1)
            }
            return
        }
        pending = nil
        animate(model, current: model, opening: true)
    }

    func close(to model: WebViewModel, current: WebViewModel?) {
        // An immediate tap on the same card should retrace the in-flight
        // transition, without jumping to the fully collapsed starting frame.
        if openingModel === model, current === model, let animator, animator.isRunning {
            openingModel = nil
            animator.isReversed = true
            return
        }
        cancel()
        animate(model, current: current, opening: false)
    }

    private func animate(_ model: WebViewModel, current: WebViewModel?, opening: Bool) {
        guard let canvas, let window = canvas.window, let marker = cards.object(forKey: model),
              marker.model === model, marker.window === window else { return }
        let card = marker.convert(marker.bounds, to: canvas)
        guard card.width > 1, card.height > 1, canvas.bounds.intersects(card) else { return }

        // A just-painted or scrolled page can precede its asynchronous bitmap.
        // Use a temporary compositor snapshot for the animation only. Never
        // start a second WebKit capture or write this surface to disk.
        let web = current?.webView.flatMap { $0.window === window ? $0 : nil }
        let matched = model === current ? web.flatMap { model.matchingOverviewRect(in: $0) } : nil
        let page: CGRect
        let imageSize: CGSize
        let bitmap: UIView
        if opening, let web, matched == nil, model.hasVisibleContent, model.errorMessage == nil,
           model.offlinePage == nil, web.url == model.currentURL,
           let surface = web.resizableSnapshotView(from: WebViewModel.overviewContentRect(in: web),
                                                   afterScreenUpdates: false, withCapInsets: .zero) {
            page = web.convert(WebViewModel.overviewContentRect(in: web), to: canvas)
            imageSize = page.size
            bitmap = surface
        } else if let image = model.snapshot {
            bitmap = UIImageView(image: image)
            imageSize = image.size
            if let web, let matched {
                page = web.convert(matched, to: canvas)
            } else {
                let viewport = web.map { $0.convert($0.bounds, to: canvas) } ?? canvas.bounds.inset(by: canvas.safeAreaInsets)
                let inset = (web?.navigationDelegate as? WebViewRepresentable.Coordinator)?.snapshotTopInset ?? 0
                page = TabPreviewLayout.pageRect(snapshot: imageSize, viewport: viewport.size, topInset: inset)
                    .offsetBy(dx: viewport.minX, dy: viewport.minY)
            }
        } else {
            // Blank, loading and evicted tabs still follow the same trajectory.
            page = web.map { $0.convert($0.bounds, to: canvas) } ?? canvas.bounds.inset(by: canvas.safeAreaInsets)
            imageSize = page.size
            bitmap = UIView()
            bitmap.backgroundColor = model.pageEdgePalette?.top.first.map { UIColor($0.color) } ?? .secondarySystemBackground
        }
        let fillsCard = TabPreviewLayout.fillsCard(snapshot: imageSize, card: card.size)
        guard page.width > 1, page.height > 1, canvas.bounds.intersects(page),
              fillsCard || marker.isGrid else { return }

        // Grid cards may be wider than tall, even for a portrait page. Match
        // the fitted SwiftUI preview at both ends instead of skipping the zoom.
        let clip = UIView()
        let inDeck = marker.radius > 20 && imageSize.height > imageSize.width && UIDevice.current.userInterfaceIdiom == .phone
        if inDeck || !fillsCard {
            let top = model.pageEdgePalette?.top.first
            clip.backgroundColor = top.map { UIColor($0.color) } ?? .systemBackground
        }
        clip.isUserInteractionEnabled = false
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        clip.addSubview(bitmap)
        canvas.addSubview(clip)
        moving = clip

        // Animate two fixed endpoints on the compositor. The image keeps its
        // proportions as its clip moves between the page and the top-aligned card.
        func place(onCard: Bool) {
            let frame = onCard ? card : page
            clip.frame = frame
            clip.layer.cornerRadius = onCard ? marker.radius * card.width / max(1, marker.bounds.width) : 0
            if onCard && !fillsCard {
                bitmap.frame = TabPreviewLayout.fittedRect(snapshot: imageSize, card: frame.size)
            } else if onCard && inDeck {
                bitmap.frame = TabDeckLayout.previewRect(imageSize, in: frame.size)
            } else {
                bitmap.frame = TabPreviewLayout.bitmapRect(snapshot: imageSize, container: frame.size, isCard: onCard)
            }
        }
        UIView.performWithoutAnimation { place(onCard: !opening) }
        let animator = UIViewPropertyAnimator(duration: Self.duration, dampingRatio: Self.damping) {
            place(onCard: opening)
        }
        animator.addAnimations({ clip.alpha = 0 }, delayFactor: 0.84)
        animator.addCompletion { [weak self] _ in
            clip.removeFromSuperview()
            guard let self, moving === clip else { return }
            moving = nil
            openingModel = nil
            self.animator = nil
        }
        self.animator = animator
        openingModel = opening ? model : nil
        animator.startAnimation()
    }
}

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
    @State private var searchAfterMenuDismissal = false
    @State private var showsSearch = false
    @State private var search = ""
    // This lifetime spans filter and grouping changes, unlike a carousel
    // or a recycled card. Only the first presentation unfolds the stack.
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(AppConstants.StorageKeys.extendPageBackground) private var extendPage = BrowserInitialPreferences.extendPageBackground
    @Environment(\.colorScheme) private var appScheme
    @State private var deckPresented = false
    @State private var deckFocus: UUID?
    @State private var resultsFocus: UUID?
    @State private var tabFilter = TabFilter.all
    @FocusState private var isSearchFocused: Bool
    @Environment(\.tabOverviewZoom) private var zoom
    @ObservedObject var tabManager: TabManager
    var onSwitchPrivacyMode: (Bool) -> Void = { _ in }
    let onSelectTab: (Int) -> Void
    let onGoHome: () -> Void
    let onDismiss: () -> Void

    private var orderedTabs: [BrowserTab] {
        let ordered: [BrowserTab]
        if orderedTabIDs.isEmpty {
            ordered = tabManager.tabsForOverview
        } else {
            let tabs = tabManager.tabs
            let byID = Dictionary(uniqueKeysWithValues: tabs.lazy.map { ($0.id, $0) })
            let known = Set(orderedTabIDs)
            ordered = tabs.filter { !known.contains($0.id) } + orderedTabIDs.compactMap { byID[$0] }
        }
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
            overview(size: geo.size)
        }
        .onCompatibleChange(of: tabManager.tabs.map(\.id)) { _, ids in
            let liveIDs = Set(ids), knownIDs = Set(orderedTabIDs)
            orderedTabIDs.removeAll { !liveIDs.contains($0) }
            if !liveIDs.isSubset(of: knownIDs) {
                let added = tabManager.tabsForOverview.map(\.id).filter { !knownIDs.contains($0) }
                orderedTabIDs.insert(contentsOf: added, at: 0)
            }
        }
        .onCompatibleChange(of: tabManager.isPrivateBrowsingSession) { _, _ in
            endSearch()
            deckFocus = nil
            orderedTabIDs = tabManager.tabsForOverview.map(\.id)
        }
        .task {
            guard !deckPresented else { return }
            if reduceMotion || (!showsDomainGroups && UIDevice.current.userInterfaceIdiom != .phone) {
                deckPresented = true
                return
            }
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.timingCurve(0.17, 0.76, 0.26, 1, duration: 0.30).delay(0.045)) {
                deckPresented = true
            }
        }
        .transition(reduceMotion ? .identity : .opacity)
        .zIndex(500)
    }

    private func overview(size: CGSize) -> some View {
        let orderedTabs = self.orderedTabs
        return ZStack {
            Color.clear
                .onAppear {
                    // Reuse the unfiltered first render instead of sorting the
                    // whole session a second time during the entrance.
                    if orderedTabIDs.isEmpty { orderedTabIDs = orderedTabs.map(\.id) }
                }
                .background(.ultraThinMaterial)
                .overlay(Color.black.opacity(tabManager.isPrivateBrowsingSession ? 0.54 : 0.30))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                if showsSearch { searchBar }
                if orderedTabs.isEmpty && !tabManager.tabs.isEmpty {
                    CompatibleUnavailableView(LanguageManager.shared.localizedString("no_results"), systemImage: "magnifyingglass")
                        .foregroundStyle(.primary).frame(maxHeight: .infinity)
                } else if showsDomainGroups && !tabManager.tabs.isEmpty {
                    TabSwitcherDomainGroups(tabManager: tabManager, tabs: orderedTabs, viewportSize: size,
                        presented: deckPresented || reduceMotion || filtering,
                        onSelect: selectTab, onClose: closeTab,
                        onDismiss: { dismiss() })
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
                                    deckPresented: deckPresented,
                                    focusedTabID: filtering ? $resultsFocus : $deckFocus,
                                    filtering: filtering,
                                    onSelect: selectTab,
                                    onClose: closeTab
                                )
                                .id(search + tabFilter.rawValue)
                                .frame(height: max(1, available.size.height - (orderedTabs.count > 20 ? 72 : 12)))
                                .offset(y: orderedTabs.count > 20 ? -30 : 0)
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
                bottomDock
                    .environment(\.colorScheme, dockScheme)
                    .padding(.top, 8)
            }
            // The browser chrome measures its lift from the window edge too.
            // Let the keyboard continue to move the dock during a tab search.
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    private var filtering: Bool {
        tabFilter != .all || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField(LanguageManager.shared.localizedString("search"), text: $search)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .accessibilityIdentifier("tabs.search")
                if !search.isEmpty {
                    Button { search = ""; isSearchFocused = true } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 32, height: 44)
                    }
                    .accessibilityLabel(LanguageManager.shared.localizedString("accessibility_clear_search"))
                }
                if !tabManager.isPrivateBrowsingSession && (tabFilter != .all || tabManager.tabs.contains(where: \.isPinned)) {
                    tabFilterMenu
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(minHeight: 44)
            .background(.white.opacity(0.14), in: Capsule())
            Button(LanguageManager.shared.localizedString("cancel"), action: endSearch)
                .frame(minHeight: 44)
                .accessibilityIdentifier("tabs.cancel-search")
        }
        .foregroundStyle(.white).tint(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 20)
        .padding(.top, 2)
        .onAppear { isSearchFocused = true }
    }

    private func endSearch() {
        isSearchFocused = false
        showsSearch = false
        search = ""
        tabFilter = .all
        resultsFocus = nil
    }

    private var privacyModeButton: some View {
        let isPrivate = tabManager.isPrivateBrowsingSession
        return iconButton(isPrivate ? "eye.slash.fill" : "eye.slash",
                          label: isPrivate ? "privacy_exit_incognito" : "privacy_enter_incognito",
                          foreground: isPrivate ? .themePrimary : .primary.opacity(0.85)) {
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

    private var dockScheme: ColorScheme {
        if extendPage, let scheme = tabManager.activeWebViewModel?.pageEdgePalette?.bottomScheme { return scheme }
        return appScheme
    }

    private var bottomDock: some View {
        let lift = UIDevice.current.userInterfaceIdiom == .phone ? BrowserChromeLayout.phoneToolbarLift : 0
        return HStack(spacing: BrowserChromeLayout.buttonGap) {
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

            iconButton("ellipsis", label: "show_more") { showTabOptions = true }
            .accessibilityIdentifier("tabs.options")
            .compatiblePopover(isPresented: $showTabOptions, arrowEdge: .bottom, usesAppAppearance: true,
                               fitsContentHeight: true, animatesFromAnchor: true) {
                tabOptionsPanel
                    .background(MoreMenuDismissalObserver(onDismiss: finishMenuDismissal))
                    .compatiblePopoverAdaptation()
            }

            iconButton("xmark", label: "done") {
                dismiss()
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.bottom, BrowserChromeLayout.bottomSpacing + lift)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tabs.dock")
    }

    private func selectTab(_ index: Int) {
        guard tabManager.tabs.indices.contains(index) else { return }
        HapticsManager.selection()
        if !isSearchFocused {
            zoom?.close(to: tabManager.tabs[index].webViewModel, current: tabManager.activeWebViewModel)
        }
        onSelectTab(index)
        onDismiss()
    }

    private func closeTab(_ index: Int) {
        guard tabManager.tabs.indices.contains(index) else { return }
        let closedID = tabManager.tabs[index].id
        let nextID = closedID == tabManager.activeTab?.id ? orderedTabs.first(where: { $0.id != closedID })?.id : nil
        HapticsManager.light()
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82)) {
            tabManager.closeTab(at: index, nextActiveTabID: nextID, offersUndo: true)
        }
    }

    private func finishMenuDismissal() {
        guard searchAfterMenuDismissal else { return }
        searchAfterMenuDismissal = false
        // The keyboard changes the dock's position. Wait until UIKit has
        // released its popover anchor before moving that anchor.
        DispatchQueue.main.async {
            if showsSearch { isSearchFocused = true }
            else { showsSearch = true }
        }
    }

    private var tabOptionsPanel: some View {
        BrowserTabOptionsPanel(tabManager: tabManager, onSearch: {
            searchAfterMenuDismissal = true
        }, onDismiss: { showTabOptions = false }, onNewTab: {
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
        foreground: Color = .primary.opacity(0.85),
        action: @escaping () -> Void
    ) -> some View {
        let diameter = BrowserChromeLayout.tabDockDiameter
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: diameter, height: diameter)
                .background {
                    Color.clear
                        .browserToolbarButtonGlass(tint: tabManager.isPrivateBrowsingSession ? .teal.opacity(0.14) : nil)
                        .opacity(reduceTransparency || contrast == .increased ? 1 : 0.84)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LanguageManager.shared.localizedString(label))
        .accessibilityIdentifier("tabs.\(label)")
    }

    private func dismiss() {
        HapticsManager.light()
        if !isSearchFocused, let current = tabManager.activeWebViewModel, current.webView?.window != nil {
            zoom?.close(to: current, current: current)
        }
        onDismiss()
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
    let presented: Bool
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
                            positions: positions, presented: presented,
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
    let presented: Bool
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
                    let detail = String(format: LanguageManager.shared.localizedString("tab_close_group_confirm"),
                                        requested.title, requested.tabs.count)
                    Text(tabManager.syncsTabClosures ? detail + "\n\n" + AppLocalization.string("cloud_tab_close_notice") : detail)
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
                        // The current card is the stable target for TabOverviewZoom.
                        // Only surrounding cards unfold with the grid.
                        let expanded = presented || tab.id == tabManager.activeTab?.id
                        TabOverviewCard(
                            webViewModel: tab.webViewModel,
                            keyword: tab.keyword,
                            suspendedURL: tab.suspendedURL,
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
                        .scaleEffect(expanded ? 1 : 0.84, anchor: .bottom)
                        .offset(y: expanded ? 0 : previewHeight * 0.24)
                        .opacity(expanded ? 1 : 0)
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
    let deckPresented: Bool
    @Binding var focusedTabID: UUID?
    let filtering: Bool
    let onSelect: (Int) -> Void
    let onClose: (Int) -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var horizontalGesture: Bool?
    @State private var readerPaused = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    private var focusedIndex: Int {
        focusedTabID.flatMap { id in tabs.firstIndex { $0.id == id } }
            ?? initialIndex
    }

    private var initialIndex: Int {
        // iPhone leaves the current app at the right edge, with the previous
        // one in reach. Search results always start with their best match.
        guard !filtering, UIDevice.current.userInterfaceIdiom == .phone, tabs.count > 1,
              tabs.first?.id == tabManager.activeTab?.id, !voiceOverEnabled else { return 0 }
        return 1
    }

    private var readerCandidate: BrowserTab? {
        guard !readerPaused, horizontalGesture == nil, !tabManager.isPrivateBrowsingSession,
              let focusedTabID else { return nil }
        return TabDeckLayout.readerCandidate(in: tabs, focusedID: focusedTabID,
            activeID: tabManager.activeTab?.id, pad: UIDevice.current.userInterfaceIdiom == .pad)
    }

    var body: some View {
        GeometryReader { geo in
            let previewRatio = TabPreviewLayout.aspect(isPad: UIDevice.current.userInterfaceIdiom == .pad,
                snapshot: tabManager.activeTab?.webViewModel.snapshot?.size,
                viewport: pageViewport)
            let pad = UIDevice.current.userInterfaceIdiom == .pad
            let cardWidth = pad ? TabPreviewLayout.width(viewport: geo.size, aspect: previewRatio, isPad: true)
                : min(geo.size.width * 0.70, max(1, geo.size.height - 38) * (geo.size.width > pageViewport.height ? 1.7 : 0.56))
            let stepDistance = max(1, cardWidth * 0.78)

            let focus = focusedIndex
            let position = CGFloat(focus) + dragOffset / stepDistance
            TabDeckTrack(position: position, tabs: tabs) { index, tab, distance in
                TabSwitcherCardItem(
                    index: index, tab: tab, isActive: tab.id == tabManager.activeTab?.id,
                    distance: distance, cardWidth: cardWidth, viewportWidth: geo.size.width,
                    folded: !deckPresented && !pad && !reduceMotion && !filtering && tab.id != tabManager.activeTab?.id,
                    cardHeight: pad ? nil : min(max(1, geo.size.height - 38), cardWidth * 2.16),
                    visibleCount: tabs.count, viewportSize: pageViewport,
                    onSelect: { _ in
                        if let index = tabManager.tabs.firstIndex(where: { $0.id == tab.id }) { onSelect(index) }
                    },
                    onClose: { _ in
                        guard let actualIndex = tabManager.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
                        if index == focus {
                            let neighbor = index + 1 < tabs.count ? index + 1 : index - 1
                            focusedTabID = tabs.indices.contains(neighbor) ? tabs[neighbor].id : nil
                        }
                        onClose(actualIndex)
                    },
                    tabManager: tabManager
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard !voiceOverEnabled, tabs.count > 1 else { return }
                        let isHorizontal = abs(value.translation.width) > abs(value.translation.height)

                        if horizontalGesture == nil { horizontalGesture = isHorizontal }
                        if horizontalGesture == true {
                            dragOffset = resistedOffset(value.translation.width, stepDistance: stepDistance)
                        }
                    }
                    .onEnded { value in
                        guard !voiceOverEnabled else {
                            resetDrag()
                            return
                        }
                        guard horizontalGesture == true else {
                            resetDrag()
                            return
                        }

                        let projected = resistedOffset(value.predictedEndTranslation.width, stepDistance: stepDistance)
                        let targetIndex = targetIndex(for: projected, stepDistance: stepDistance)

                        if targetIndex != focus, tabs.indices.contains(targetIndex) {
                            withAnimation(reduceMotion ? nil : .interactiveSpring(response: 0.31, dampingFraction: 0.96, blendDuration: 0.08)) {
                                focusedTabID = tabs[targetIndex].id
                                dragOffset = 0
                            }
                        } else {
                            resetDrag()
                        }
                        horizontalGesture = nil
                    }
            )
            .onAppear {
                if !filtering, let focusedTabID, tabs.contains(where: { $0.id == focusedTabID }) { return }
                if tabs.indices.contains(initialIndex) { focusedTabID = tabs[initialIndex].id }
            }
            .task(id: horizontalGesture == nil && !readerPaused ? focusedTabID : nil) {
                guard horizontalGesture == nil, !readerPaused, let focusedTabID,
                      let focused = tabs.first(where: { $0.id == focusedTabID }) else { return }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                await focused.webViewModel.loadSnapshotIfNeeded(maximumPixelSize: TabSnapshotQuality.fullSize)
            }
            .task(id: readerCandidate?.id) {
                guard let candidate = readerCandidate else { return }
                // Ignore cards skipped during a swipe or a search.
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard !Task.isCancelled else { return }
                await candidate.webViewModel.tabPage.prepareReader(viewport: pageViewport)
            }
            .onCompatibleChange(of: scenePhase) { _, phase in
                readerPaused = phase != .active
            }
            .onReceive(BrowserResourcePolicy.shared.$allowsSpeculation.removeDuplicates()) { allowed in
                if !allowed { LocalHTMLPreview.discardPrepared() }
            }
            .onCompatibleChange(of: readerCandidate?.id) { old, _ in
                if let old { LocalHTMLPreview.releaseUnselected(old) }
            }
            .onDisappear {
                if let id = readerCandidate?.id { LocalHTMLPreview.releaseUnselected(id) }
            }
            .onCompatibleChange(of: geo.size) { _, _ in resetDrag() }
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
                        AppSlider(value: Binding(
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
                    .offset(y: 60)
                }
            }
        }
    }

    private func resetDrag() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.88)) {
            dragOffset = 0
        }
        horizontalGesture = nil
    }

    private func resistedOffset(_ proposed: CGFloat, stepDistance: CGFloat) -> CGFloat {
        let activeIndex = focusedIndex
        let rightLimit = CGFloat(max(tabs.count - 1 - activeIndex, 0)) * stepDistance
        let leftLimit = CGFloat(activeIndex) * stepDistance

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
        let rawDelta = projectedOffset / stepDistance
        var delta = Int(rawDelta.rounded())

        if delta == 0, abs(projectedOffset) > stepDistance * 0.22 {
            delta = projectedOffset > 0 ? 1 : -1
        }

        // Limit the extra coast, not the distance already covered by the finger.
        let reached = Int((dragOffset / stepDistance).rounded())
        let proposedIndex = focusedIndex + min(reached + 2, max(reached - 2, delta))
        return min(max(proposedIndex, 0), max(tabs.count - 1, 0))
    }
}

// MARK: - Tab Switcher Card Item (Extracted to prevent compiler timeout)

/// The front page stays above older pages even as the focal point moves.
/// The left stack compresses while the page on the right follows the finger.
struct TabDeckLayout {
    let offset: CGFloat
    let scale: CGFloat
    let visibleWidth: CGFloat

    // iPad starts centered on the live page. Only consider its immediate
    // neighbor, never scan ahead or prepare more than one local reader.
    @MainActor static func readerCandidate(in tabs: [BrowserTab], focusedID: UUID,
                                          activeID: UUID?, pad: Bool) -> BrowserTab? {
        let target: BrowserTab?
        if focusedID == activeID {
            guard pad, tabs.first?.id == activeID, tabs.count > 1 else { return nil }
            target = tabs[1]
        } else {
            target = tabs.first { $0.id == focusedID }
        }
        guard let target, target.id != activeID, !target.isAlive, target.suspendedURL != nil,
              target.webViewModel.isPrivateBrowserTab == false else { return nil }
        return target
    }

    static func visibleIndices(position: CGFloat, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let center = min(max(Int(position.rounded(.down)), 0), count - 1)
        return max(0, center - 1)..<min(count, center + 4)
    }

    static func previewRect(_ image: CGSize, in card: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, card.width > 0 else { return .zero }
        let height = card.width * image.height / image.width
        return CGRect(x: 0, y: min(card.width * 0.13, max(0, card.height - height)),
                      width: card.width, height: height)
    }

    init(distance: CGFloat, width: CGFloat, card: CGFloat, single: Bool) {
        func leading(_ d: CGFloat) -> CGFloat {
            if single { return (width - card) / 2 }
            let focus = (width - card) / 2 + card * 0.1
            if d < 0 { return focus - card * 0.77 * d }
            if d < 1 { return focus - card * 0.245 * d }
            return focus - card * (0.245 + 0.093 * (d - 1))
        }
        scale = single ? 1 : 1 - min(max(distance + 1, 0), 4) * 0.016
        offset = leading(distance) + card * scale / 2 - width / 2
        visibleWidth = single ? card : min(card, max(0, min(width, leading(distance - 1)) - leading(distance)))
    }
}

/// Interpolate one position. Every card uses the same progress through the
/// compressed side of the deck, including cards entering during a fast flick.
private struct TabDeckTrack<Card: View>: View, Animatable {
    var position: CGFloat
    let tabs: [BrowserTab]
    let card: (Int, BrowserTab, CGFloat) -> Card

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        let indices = TabDeckLayout.visibleIndices(position: position, count: tabs.count)
        ZStack {
            ForEach(indices.map { ($0, tabs[$0]) }, id: \.1.id) { index, tab in
                card(index, tab, CGFloat(index) - position)
                    .zIndex(-Double(index))
                    // A recycled card must never leave a fading copy behind.
                    .transition(.identity)
            }
        }
    }
}

private struct TabSwitcherCardItem: View {
    let index: Int
    let tab: BrowserTab
    let isActive: Bool
    let distance: CGFloat
    let cardWidth: CGFloat
    let viewportWidth: CGFloat
    let folded: Bool
    let cardHeight: CGFloat?
    let visibleCount: Int
    let viewportSize: CGSize
    let onSelect: (Int) -> Void
    let onClose: (Int) -> Void
    @ObservedObject var tabManager: TabManager

    var body: some View {
        let layout = TabDeckLayout(distance: distance, width: viewportWidth, card: cardWidth, single: visibleCount == 1)
        let headerWidth = layout.visibleWidth < 100 ? 26 : layout.visibleWidth - 30
        return CardSwipeWrapper(
            index: index,
            onClose: { onClose(index) },
            onTap: { onSelect(index) }
        ) {
            TabOverviewCard(
                webViewModel: tab.webViewModel,
                keyword: tab.keyword,
                suspendedURL: tab.suspendedURL,
                isActive: isActive,
                position: index + 1,
                total: visibleCount,
                viewportSize: viewportSize,
                deckHeight: cardHeight,
                headerWidth: headerWidth,
                onTap: { onSelect(index) },
                onClose: { onClose(index) },
                isPinned: tab.isPinned,
                onTogglePin: tabManager.isPrivateBrowsingSession ? nil : { tabManager.togglePin(for: tab.id) }
            )
        }
        .frame(width: cardWidth)
        .scaleEffect(layout.scale)
        // Grow from the same lower stack. Deeper cards travel a little
        // farther, without delayed tasks or per-card gesture animations.
        .scaleEffect(folded ? max(0.12, 0.38 - 0.10 * max(0, distance)) : 1, anchor: .bottom)
        .offset(x: folded ? layout.offset * 0.22 + cardWidth * 0.14 : layout.offset,
                y: folded ? cardWidth * 0.20 : 0)
        .opacity(folded ? 0 : 1)
        .allowsHitTesting(layout.visibleWidth > 6)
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
    @State private var verticalGesture: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            .allowsHitTesting(!isDismissed)
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard !voiceOverEnabled else { return }
                        let isVertical = abs(value.translation.height) > abs(value.translation.width)

                        if verticalGesture == nil { verticalGesture = isVertical }
                        if verticalGesture == true {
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
                            verticalGesture = nil
                            return
                        }
                        if verticalGesture == true {
                            let velocity = value.predictedEndLocation.y - value.location.y
                            if value.translation.height < -100 || velocity < -150 {
                                // Fly away animation
                                HapticsManager.light()
                                let duration = reduceMotion ? 0 : 0.23
                                withAnimation(reduceMotion ? nil : .easeOut(duration: duration)) {
                                    dragOffset = CGSize(width: 0, height: -max(900, UIScreen.main.bounds.height * 1.25))
                                    isDismissed = true
                                }
                                // Call onClose after animation
                                DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                                    onClose()
                                }
                            } else {
                                // Snap back
                                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.84)) {
                                    dragOffset = .zero
                                }
                            }
                        }
                        verticalGesture = nil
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
    @Environment(\.tabOverviewZoom) private var zoom
    @ObservedObject var webViewModel: WebViewModel
    let keyword: String?
    var suspendedURL: URL? = nil
    let isActive: Bool
    let position: Int
    let total: Int
    var viewportSize: CGSize = .zero
    var deckHeight: CGFloat? = nil
    var headerWidth: CGFloat? = nil
    let onTap: () -> Void
    let onClose: () -> Void
    var compactPreviewHeight: CGFloat? = nil
    var isPinned = false
    var onTogglePin: (() -> Void)? = nil
    @AppStorage("is_incognito") private var isIncognito = false
    @ScaledMetric(relativeTo: .caption) private var compactTitleHeight: CGFloat = 30
    @State private var previewID = UUID()
    @State private var didReadPreview = false

    private var waitingForPreview: Bool {
        !didReadPreview && webViewModel.snapshot == nil && webViewModel.errorMessage == nil
            && (webViewModel.currentURL != nil || suspendedURL != nil)
    }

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
        VStack(alignment: .leading, spacing: compactPreviewHeight == nil ? 8 : 7) {
            if let compactPreviewHeight {
                previewSurface
                    .frame(height: compactPreviewHeight)
                tabTitle
                    .font(.caption.weight(isActive ? .semibold : .medium))
                    .foregroundStyle(Color.primary.opacity(isActive ? 1 : 0.78))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: compactTitleHeight, maxHeight: compactTitleHeight, alignment: .topLeading)
                    .padding(.horizontal, 2)
            } else if let deckHeight {
                cardHeader
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 26)
                    // Clip a stable title instead of relaying out and dissolving
                    // truncated text on every pixel of a horizontal pan.
                    .mask(alignment: .leading) { Rectangle().frame(width: headerWidth) }
                    .transaction { $0.animation = nil }
                    .padding(.leading, min(24, deckHeight * 0.04))
                previewSurface.frame(height: deckHeight)
            } else {
                cardHeader
                    .padding(.horizontal, 4)
                    .frame(height: 44)
                previewSurface
                    .aspectRatio(TabPreviewLayout.aspect(isPad: UIDevice.current.userInterfaceIdiom == .pad,
                        snapshot: webViewModel.snapshot?.size,
                        viewport: viewportSize), contentMode: .fit)
            }
        }
        .allowsHitTesting(false)
        .overlay { TabOverviewTapSurface(onTap: onTap) }
        .contentShape(Rectangle())
        .appContextMenu {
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
        .onAppear { webViewModel.showOverviewCard(previewID) }
        .task(id: "\(webViewModel.snapshotRevision)-\(viewportSize.width)-\(viewportSize.height)") {
            // Queue the first screen before the entrance animation. Keep the
            // debounce for transient cards passed by the position scrubber.
            if !isActive && position > (compactPreviewHeight == nil ? 5 : 9) {
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
            }
            await webViewModel.prepareOverviewSnapshot(viewport: viewportSize,
                maximumPixelSize: compactPreviewHeight == nil ? 1600 : 512)
            if !Task.isCancelled { didReadPreview = true }
        }
        .onDisappear {
            didReadPreview = false
            webViewModel.hideOverviewCard(previewID, isActive: isActive,
                keepForQuickReopen: !isActive && deckHeight != nil && position == 2)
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
        let iconSize: CGFloat = isPhone ? 25 : 20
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
            .clipShape(RoundedRectangle(cornerRadius: isPhone ? 6 : 8, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                tabTitle
                    .font(.system(size: isPhone ? 14 : 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.24), radius: 2, y: 1)

                if !isPhone && !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: isPhone ? 11 : 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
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
        let radius: CGFloat = deckHeight.map { min(44, $0 * 0.075) } ?? (compactPreviewHeight == nil ? 18 : 12)
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(webViewModel.pageEdgePalette?.top.first?.color ?? Color(UIColor.secondarySystemBackground))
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
            .opacity(waitingForPreview ? 0 : 1)
            .overlay {
                if !waitingForPreview && (compactPreviewHeight != nil || (isActive && deckHeight == nil)) {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(.white.opacity(isActive ? 0.28 : 0.12), lineWidth: isActive ? 0.75 : 0.5)
                }
            }
            .background {
                if let zoom {
                    TabZoomSurface(zoom: zoom, model: webViewModel, radius: radius, isGrid: compactPreviewHeight != nil)
                        .allowsHitTesting(false)
                }
            }
            .shadow(
                color: .black.opacity(isActive ? 0.30 : 0.24),
                radius: compactPreviewHeight == nil ? (isActive ? 26 : 18) : 6,
                y: deckHeight == nil ? (compactPreviewHeight == nil ? (isActive ? 14 : 10) : 3) : 2
            )
    }

    @ViewBuilder
    private var preview: some View {
        if let snapshot = webViewModel.snapshot {
            if let deckHeight, deckHeight > 267, snapshot.size.height > snapshot.size.width {
                GeometryReader { proxy in
                    let frame = TabDeckLayout.previewRect(snapshot.size, in: proxy.size)
                    let edges = webViewModel.pageEdgePalette
                    ZStack(alignment: .top) {
                        LinearGradient(colors: [edges?.top.first?.color ?? Color(uiColor: .systemBackground),
                                                edges?.bottom.first?.color ?? Color(uiColor: .systemBackground)],
                                       startPoint: .top, endPoint: .bottom)
                        Image(uiImage: snapshot).resizable()
                            .frame(width: frame.width, height: frame.height).offset(y: frame.minY)
                    }
                }
            } else {
                TabSnapshotPreview(image: snapshot, isOverviewCard: true)
            }
        } else {
            Color(uiColor: .secondarySystemBackground)
                .overlay(Color(uiColor: .tertiarySystemFill).opacity(0.5))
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
    private static let maximumExactCount = 99
    static func label(for count: Int) -> String {
        count > maximumExactCount ? "\(maximumExactCount)+" : String(count)
    }
    private var overflow: Bool { count > Self.maximumExactCount }
    var outlineOpacity = 1.0
    var numberOpacity = 1.0
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(lineWidth: 1.5).frame(width: overflow ? 22 : 18, height: 18)
                .opacity(outlineOpacity)
            Text(Self.label(for: count))
                .lineLimit(1)
                .font(.system(size: overflow ? 8.5 : 10, weight: .bold, design: .rounded))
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
            .frame(width: BrowserChromeLayout.toolbarButtonDiameter(scale: scale), height: BrowserChromeLayout.toolbarButtonDiameter(scale: scale))
            .contentShape(Circle())
            .browserToolbarButtonGlass(tint: glassTint)
            .browserToolbarButtonSlot(scale: scale)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(count) \(LanguageManager.shared.localizedString("tab_tabs"))")
        .accessibilityIdentifier("browser.tabs")
        .accessibilityHint(LanguageManager.shared.localizedString("accessibility_tab_overview_hint"))
    }
}

// MARK: - Tab Overview Interaction

extension View {
    func tabOverviewBackground(isActive: Bool) -> some View {
        // Preserve structural identity: branching here dismantles and reattaches
        // the live WKWebView while WebKit is presenting its text-selection menu.
        // Keep layout and safe-area geometry unchanged during presentation.
        // Extending safe areas only while active moves both browser toolbars,
        // causing visible jumps beneath the full-screen backdrop.
        self
            .allowsHitTesting(!isActive)
            .accessibilityHidden(isActive)
    }
}

@MainActor
private func tabContextLabel(_ key: String, systemImage: String) -> some View {
    Label(LanguageManager.shared.localizedString(key), systemImage: systemImage)
}

struct TabSnapshotPreview: View {
    let image: UIImage
    var isOverviewCard = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if isOverviewCard, TabPreviewLayout.fillsCard(snapshot: image.size, card: geometry.size) {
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
    // WebKit captures the full page width. A shorter cover may be missing
    // both bars, so filling the height would enlarge and crop the page.
    static func pageRect(snapshot: CGSize, viewport: CGSize, topInset: CGFloat) -> CGRect {
        guard snapshot.width > 0, snapshot.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let height = viewport.width * snapshot.height / snapshot.width
        let top = min(max(0, topInset), max(0, viewport.height - height))
        return CGRect(x: 0, y: top, width: viewport.width, height: height)
    }

    static func bitmapRect(snapshot: CGSize, container: CGSize, isCard: Bool) -> CGRect {
        guard snapshot.width > 0, snapshot.height > 0 else { return .zero }
        let widthScale = container.width / snapshot.width
        let scale = isCard ? max(widthScale, container.height / snapshot.height) : widthScale
        let width = snapshot.width * scale
        return CGRect(x: (container.width - width) / 2, y: 0, width: width, height: snapshot.height * scale)
    }

    static func fittedRect(snapshot: CGSize, card: CGSize) -> CGRect {
        guard snapshot.width > 0, snapshot.height > 0, card.width > 0, card.height > 0 else { return .zero }
        let scale = min(card.width / snapshot.width, card.height / snapshot.height)
        let width = snapshot.width * scale, height = snapshot.height * scale
        return CGRect(x: (card.width - width) / 2, y: (card.height - height) / 2, width: width, height: height)
    }

    static func fillsCard(snapshot: CGSize, card: CGSize) -> Bool {
        guard snapshot.width > 0, snapshot.height > 0, card.width > 0, card.height > 0 else { return false }
        // A snapshot retained across rotation needs both page edges visible.
        // Otherwise keep the page top aligned throughout the card transition.
        return (snapshot.width > snapshot.height) == (card.width > card.height)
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
    private struct CloseRequest {
        let title: String
        let ids: Set<UUID>
    }
    @State private var pendingClose: CloseRequest?
    var dismissWhenHidingBar = false
    var onHidingTabBar: (() -> Void)? = nil
    var onSearch: (() -> Void)? = nil
    let onDismiss: () -> Void
    let onNewTab: () -> Void

    private var menuRows: some View {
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
            if let onSearch {
                Button {
                    onSearch()
                    onDismiss()
                } label: {
                    Label(LanguageManager.shared.localizedString("search"), systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("tabs.open-search")
            }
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
                    requestClose(others: true)
                } label: {
                    Label(LanguageManager.shared.localizedString("tab_close_others"), systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("tabs.close-others")
            }
            Button(role: .destructive) {
                requestClose(others: false)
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
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            menuRows.fixedSize(horizontal: false, vertical: true)
            ScrollView { menuRows }
        }
        .frame(width: 300)
        .confirmationDialog(pendingClose?.title ?? "", isPresented: Binding(
            get: { pendingClose != nil }, set: { if !$0 { pendingClose = nil } }
        ), titleVisibility: .visible, presenting: pendingClose) { request in
            Button(request.title, role: .destructive) {
                guard !tabManager.isPrivateBrowsingSession else { return }
                onDismiss()
                tabManager.closeTabs(ids: request.ids)
            }
            Button(AppLocalization.string("cancel"), role: .cancel) {}
        } message: { _ in Text(AppLocalization.string("cloud_tab_close_notice")) }
    }

    private func requestClose(others: Bool) {
        if tabManager.syncsTabClosures {
            let keep = others ? tabManager.activeTab?.id : nil
            let ids = Set(tabManager.tabs.lazy.map(\.id).filter { $0 != keep })
            pendingClose = CloseRequest(title: AppLocalization.string(others ? "tab_close_others" : "tab_close_all"), ids: ids)
        } else {
            onDismiss()
            if others { tabManager.closeOtherTabs() } else { tabManager.closeAllTabs() }
        }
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
