import SwiftUI
import CoreData
import WebKit
import Combine

struct SearchResultsView: View {
    var speechService: SpeechRecognitionService
    var onOpenSettings: (() -> Void)? = nil
    var onCustomLandingAction: ((HomeToolbarAction) -> Void)? = nil

    @EnvironmentObject var searchVM: SearchViewModel
    @EnvironmentObject var languageManager: LanguageManager
    @EnvironmentObject var tabManager: TabManager
    @ObservedObject private var defaultSearch = GroupDefaultSearchService.shared
    @ObservedObject private var platformStore = PlatformDataStore.shared
    @ObservedObject private var webAppearance = WebAppearanceService.shared
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var appColorScheme
    @StateObject private var bookmarkVM = BookmarkViewModel()
    @Environment(\.managedObjectContext) private var modelContext
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    @State private var showBookmarkToast = false
    @State private var isFullscreen: Bool = false
    @State private var showVoiceInput = false
    @State private var showPlatformManagement = false
    @State private var showAutoHidePlatformHint = false
    @State private var autoHidePlatformHintTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showTopTabRecovery = false
    @State private var topTabRecoveryTask: Task<Void, Never>?
    @State private var showGroupPicker = false
    @State private var platformBarPageURL: URL?
    @State private var platformBarMatchingSources: [PlatformBarDomainPolicy.Source] = []
    @State private var platformBarMatchingEntries: [PlatformBarDomainPolicy.Entry] = []
    @State private var highlightedPlatformID: UUID?
    @State private var recordedVisit: RecordedVisit?
    @State private var pageEdgePalette: WebPageEdgePalette?
    @State private var topBrowserBarsHeight: CGFloat = 0
    @State private var pipSearchBarVisible: Bool?
    @State private var topBarsCollapsed = false
    @State private var toolbarTabSlide: ToolbarTabSlide?
    @State private var toolbarTabSlideCompletion: Task<Void, Never>?
    @State private var toolbarTabBoundary: BrowserToolbarTabBoundary?
    @State private var toolbarTabBoundaryDismissal: Task<Void, Never>?
    @AppStorage(AppConstants.StorageKeys.extendPageBackground) private var extendPageBackground = BrowserInitialPreferences.extendPageBackground
    @AppStorage(AppConstants.StorageKeys.pageBackgroundGradient) private var pageBackgroundGradient = false
    private var displayedPageEdgePalette: WebPageEdgePalette? { pageEdgePalette?.forDisplay(gradients: pageBackgroundGradient) }
    private var pageEdgePublisher: AnyPublisher<WebPageEdgePalette?, Never> {
        tabManager.activeWebViewModel?.$pageEdgePalette.eraseToAnyPublisher() ?? Just(nil).eraseToAnyPublisher()
    }
    private var topBarsCollapsedPublisher: AnyPublisher<Bool, Never> {
        tabManager.activeWebViewModel?.$topBarsCollapsed.eraseToAnyPublisher() ?? Just(false).eraseToAnyPublisher()
    }
    @State private var userScriptOpenedTabs: [String: UUID] = [:]
    /// Incremented each time performSearch runs; compared to detect new vs. returning
    @State private var lastSearchID: UUID = UUID()
    @State private var lastNavigationRequest: SearchNavigationRequest?

    private struct SearchNavigationRequest: Equatable {
        let searchID: UUID
        let tabID: UUID
        let platformID: UUID
        let scopeID: String
        let template: String
        let keyword: String
    }

    private struct RecordedVisit: Equatable {
        let tab: ObjectIdentifier
        let url: URL
        let title: String
    }

    private struct ToolbarTabSlide {
        let sourceID: UUID
        let neighborID: UUID?
        let direction: CGFloat
        var offset: CGFloat
        var isSettling = false
    }

    // Persist last selected group
    @AppStorage("last_selected_region") private var lastRegion: String = ""
    @AppStorage("last_selected_group_id") private var lastGroupID: String = ""
    @AppStorage("auto_hide_platform_bar") private var autoHidePlatformBar = false
    @ObservedObject private var neverHideStore = PlatformBarNeverHideStore.shared
    @AppStorage(PlatformBarPreferences.visibilityKey) private var showPlatformBar = true
    @AppStorage("show_top_tab_bar") private var showTopTabBar = BrowserInitialPreferences.showsTopTabBarByDefault
    @AppStorage(AppConstants.StorageKeys.shakeAction) private var shakeAction = BrowserShakeAction.none.rawValue
    @AppStorage(AppConstants.StorageKeys.shakeIntensity) private var shakeIntensity = BrowserShakeIntensity.standard.rawValue
    @AppStorage(BrowserShakeDirection.preferenceKey) private var shakeDirection = BrowserShakeDirection.horizontal.rawValue
    @AppStorage(AppConstants.StorageKeys.browserToolbarHidden) private var toolbarManuallyHidden = false

    private var selectedCustomGroup: CustomGroup? {
        platformStore.customGroups.first { $0.id == searchVM.selectedGroupID }
    }

    private var hasVisiblePlatforms: Bool {
        if let group = selectedCustomGroup {
            return !platformStore.visiblePlatforms(forGroup: group).isEmpty
        }
        return !platformStore.visiblePlatforms(for: searchVM.selectedRegion).isEmpty
    }

    private struct PlatformSelectionState: Equatable {
        let id: UUID
        let region: PlatformRegion
        let isVisible: Bool
    }
    // Platform equality compares identity only. Keep the selected engine valid
    // when a drag changes its region or a visibility control removes it.
    private var platformSelectionState: [PlatformSelectionState] {
        platformStore.platforms.map { .init(id: $0.id, region: $0.region, isVisible: $0.isVisible) }
    }

    private var platformBarURLPublisher: AnyPublisher<URL?, Never> {
        tabManager.activeWebViewModel?.$committedPageURL.removeDuplicates().eraseToAnyPublisher()
            ?? Just(nil).eraseToAnyPublisher()
    }

    private var platformBarAutoHidden: Bool {
        autoHidePlatformBar && PlatformBarDomainPolicy.shouldAutoHide(for: platformBarPageURL, hosts: Set(neverHideStore.hosts))
    }

    private var currentPlatformBarSources: [PlatformBarDomainPolicy.Source] {
        currentPlatforms.map(PlatformBarDomainPolicy.Source.init)
    }

    private func synchronizePlatformBarMatchingHosts() {
        let sources = currentPlatformBarSources
        if sources != platformBarMatchingSources {
            let entries = PlatformBarDomainPolicy.entries(for: sources)
            platformBarMatchingSources = sources
            platformBarMatchingEntries = entries
        }
        updatePlatformBarPage(tabManager.activeWebViewModel?.committedPageURL)
    }

    private func updatePlatformBarPage(_ url: URL?) {
        if platformBarPageURL != url { platformBarPageURL = url }
        synchronizePlatformBarHighlight(for: url)
    }

    private func synchronizePlatformBarHighlight(for url: URL?) {
        let id = PlatformBarDomainPolicy.highlightedPlatformID(for: url,
            entries: platformBarMatchingEntries, preferredID: searchVM.selectedPlatform?.id)
        if highlightedPlatformID != id { highlightedPlatformID = id }
    }

    private var platformObservedSurface: some View {
        browserSurface
        .onReceive(pageEdgePublisher) { pageEdgePalette = $0 }
        .onReceive(topBarsCollapsedPublisher) { topBarsCollapsed = $0 }
        .onReceive(platformBarURLPublisher) { updatePlatformBarPage($0) }
        .onCompatibleChange(of: searchVM.selectedPlatform?.id) { _, _ in
            guard searchVM.isSearching, !isFullscreen else { return }
            synchronizePlatformBarHighlight(for: platformBarPageURL)
            guard !searchVM.currentKeyword.isValidURL || searchVM.treatsInputAsSearch else { return }
            guard tabManager.activeWebViewModel?.currentURL?.scheme?.lowercased() != "webkit-extension" else { return }
            loadCurrentPlatformURL()
        }
        .onCompatibleChange(of: currentPlatformBarSources) { _, _ in synchronizePlatformBarMatchingHosts() }
        .onCompatibleChange(of: tabManager.activeTab?.id) { _, _ in
            cancelToolbarTabSlide()
            synchronizePlatformBarMatchingHosts()
            cancelAIInteraction()
        }
        .onCompatibleChange(of: tabManager.showTabOverview) { _, isVisible in
            if isVisible { cancelToolbarTabSlide() }
        }
        .onPreferenceChange(WebPiPSourceKey.self) { source in
            // Clearing Home's search field would insert the platform bar,
            // resize the live viewport and invalidate the user's crop.
            pipSearchBarVisible = source == nil ? nil : showsSearchPlatforms
        }
        .onDisappear { cancelToolbarTabSlide() }
    }

    var body: some View {
        platformObservedSurface
        // Handle "open in new tab" from WebView (target="_blank" links)
        .onReceive(NotificationCenter.default.publisher(for: .openInNewTab), perform: openRequestedBrowserTab)
        .onReceive(NotificationCenter.default.publisher(for: .closeScriptOpenedTab), perform: closeScriptOpenedTab)
        .onReceive(NotificationCenter.default.publisher(for: .closeUserScriptTab)) { notification in
            guard let scriptTabID = notification.userInfo?["userScriptTabID"] as? String,
                  let tabID = userScriptOpenedTabs.removeValue(forKey: scriptTabID) else { return }
            tabManager.closeTab(id: tabID, userInitiated: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .closeUserScriptCurrentTab)) { notification in
            guard let source = notification.object as? WebViewModel,
                  let tab = tabManager.tabs.first(where: { $0.webViewModel === source }) else { return }
            tabManager.closeTab(id: tab.id, userInitiated: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusUserScriptCurrentTab)) { notification in
            guard let source = notification.object as? WebViewModel,
                  let index = tabManager.tabs.firstIndex(where: { $0.webViewModel === source }) else { return }
            tabManager.switchToTab(at: index)
        }
        .sheet(isPresented: $showVoiceInput) {
            VoiceInputView(
                speechService: speechService,
                onConfirm: { text in
                    searchVM.searchText = text
                    showVoiceInput = false
                    searchVM.performSearch(context: modelContext)
                    loadCurrentPlatformURL()
                },
                onDismiss: { showVoiceInput = false }
            )
        }
        .alert(ToolText.text("auto_hide_platform_bar"), isPresented: $showAutoHidePlatformHint) {
            Button(ToolText.text("done"), role: .cancel) { }
        } message: { Text(ToolText.text("auto_hide_platform_bar_hint")) }
        .sheet(isPresented: $showTopTabRecovery) { TopTabBarRecoveryView(tabCount: tabManager.tabCount) }
        .sheet(isPresented: $showPlatformManagement) {
            NavigationStack {
                PlatformManagementView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(languageManager.localizedString("done")) {
                                showPlatformManagement = false
                            }
                        }
                    }
            }
        }
        .onAppear(perform: synchronizeBrowserPage)
        .onCompatibleChange(of: searchVM.isSearching) { _, browsing in
            // Going Home during system PiP leaves this view mounted.
            if browsing { synchronizeBrowserPage() }
            else { cancelAIInteraction(); cancelToolbarTabSlide() }
        }
        .onDisappear { cancelAIInteraction(); topTabRecoveryTask?.cancel(); autoHidePlatformHintTask?.cancel() }
        .onCompatibleChange(of: scenePhase) { _, phase in
            if phase == .background { cancelAIInteraction() }
        }
        .onCompatibleChange(of: searchVM.externalSearchRequestID) { _, requestID in
            guard requestID != nil, searchVM.searchID != lastSearchID,
                  !searchVM.currentKeyword.isEmpty else { return }
            lastSearchID = searchVM.searchID
            loadCurrentPlatformURL()
        }
        .onCompatibleChange(of: defaultSearch.overrides) { _, _ in synchronizeSelectedPlatformAfterStoreChange() }
        .onCompatibleChange(of: platformStore.customGroups) { _, _ in synchronizeSelectedPlatformAfterStoreChange() }
        .onCompatibleChange(of: platformSelectionState) { _, _ in
            synchronizeSelectedPlatformAfterStoreChange()
        }
        .background {
            DeviceShakeDetector(
                isEnabled: searchVM.isSearching && BrowserShakeAction(rawValue: shakeAction) != BrowserShakeAction.none,
                intensity: BrowserShakeIntensity(rawValue: shakeIntensity) ?? .standard,
                direction: BrowserShakeDirection(rawValue: shakeDirection) ?? .horizontal
            ) {
                handleShakeAction()
            }
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
        }
    }

    private func synchronizeBrowserPage() {
        synchronizePlatformBarMatchingHosts()
        if BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled,
           !searchVM.isIncognito, #available(iOS 18.4, *) {
            NativeWebExtensionRuntime.shared.attach(tabManager: tabManager)
        }

        // Extension actions already loaded their own document. Restoring
        // the last platform is not a request to replace that download page.
        if tabManager.activeWebViewModel?.currentURL?.scheme?.lowercased() == "webkit-extension" {
            lastSearchID = searchVM.searchID
            return
        }

        // A link chosen in browser controls already has an explicit
        // destination. Only suppress the request that was current then; a
        // later search must still replace that page.
        if let tab = tabManager.activeTab,
           tab.browserControlSearchID == searchVM.searchID {
            lastSearchID = searchVM.searchID
            return
        }

        // Selection search already created and loaded its own tab before
        // this navigation stack appeared. Restoring the saved group here
        // would replace that request with another platform (and cancel the
        // first navigation). Keep the chosen engine and its pending load.
        if searchVM.isSelectionSearch {
            lastSearchID = searchVM.searchID
            if let group = platformStore.customGroups.first(where: { $0.id.uuidString == lastGroupID }),
               platformStore.platformsForGroup(group).contains(where: { $0.id == searchVM.selectedPlatform?.id }) {
                searchVM.selectedGroupID = group.id
            }
            return
        }

        // Home quick search carries an explicit platform with its request.
        // Only restore the saved group for a new search. Returning from the
        // library must keep the selected engine and the current document.
        let hasNewSearch = searchVM.searchID != lastSearchID && !searchVM.currentKeyword.isEmpty
        if hasNewSearch, searchVM.externalSearchRequestID != searchVM.searchID {
            if !lastGroupID.isEmpty,
               let group = platformStore.customGroups.first(where: { $0.id.uuidString == lastGroupID }) {
                if searchVM.selectedGroupID != group.id { searchVM.selectCustomGroup(group) }
                else { synchronizeSelectedPlatformAfterStoreChange() }
            } else if !lastRegion.isEmpty, let region = PlatformRegion(rawValue: lastRegion) {
                if searchVM.selectedGroupID != nil || searchVM.selectedRegion != region { searchVM.selectRegion(region) }
                else { synchronizeSelectedPlatformAfterStoreChange() }
            }
        }

        if hasNewSearch {
            // New search or bookmark click — load in active tab
            lastSearchID = searchVM.searchID
            loadCurrentPlatformURL()
        } else if tabManager.activeWebViewModel?.currentURL == nil {
            // Empty tab with no content — try loading
            if !searchVM.currentKeyword.isEmpty {
                loadCurrentPlatformURL()
            }
        }
        // Otherwise: returning to existing tabs, keep as-is
    }

    private func handleToolbarTabSwipe(_ event: BrowserToolbarSwipeEvent, from sourceID: UUID, width: CGFloat) {
        guard tabManager.activeTab?.id == sourceID, !tabManager.showTabOverview,
              !isFullscreen, width > 0, toolbarTabSlide?.isSettling != true else { return }

        switch event {
        case .moved(let translation):
            let direction: CGFloat = translation > 0 ? 1 : -1
            let index = tabManager.activeTabIndex - Int(direction)
            guard translation != 0 else {
                toolbarTabSlide?.offset = 0
                return
            }
            let neighborID = tabManager.tabs.indices.contains(index) ? tabManager.tabs[index].id : nil
            if neighborID != nil, toolbarTabBoundary != nil { clearToolbarTabBoundary() }
            if toolbarTabSlide == nil {
                if neighborID == nil { HapticsManager.light() } else { HapticsManager.selection() }
            }
            toolbarTabSlide = ToolbarTabSlide(
                sourceID: sourceID, neighborID: neighborID, direction: direction,
                offset: reduceMotion ? 0 : direction * min(abs(translation), width * 0.9)
            )
        case .ended(let translation, let projected):
            guard let slide = toolbarTabSlide else { return }
            let distance = slide.direction * translation
            let momentum = slide.direction * projected
            let shouldSwitch = slide.neighborID != nil &&
                (distance >= min(80, width * 0.24) || (distance >= 22 && momentum >= 100))
            if slide.neighborID == nil, distance >= 22 {
                let boundary: BrowserToolbarTabBoundary = tabManager.tabCount == 1 ? .only : (slide.direction > 0 ? .first : .last)
                showToolbarTabBoundary(boundary)
            }
            settleToolbarTabSlide(switching: shouldSwitch, width: width)
        case .cancelled:
            settleToolbarTabSlide(switching: false, width: width)
        }
    }

    private func settleToolbarTabSlide(switching: Bool, width: CGFloat) {
        guard let slide = toolbarTabSlide else { return }
        let atEdge = slide.neighborID == nil
        if reduceMotion {
            toolbarTabSlide?.isSettling = true
        } else {
            let animation: Animation = atEdge
                ? .spring(response: 0.27, dampingFraction: 0.72)
                : .timingCurve(0.17, 0.76, 0.32, 1, duration: 0.28)
            withAnimation(animation) {
                toolbarTabSlide?.isSettling = true
                toolbarTabSlide?.offset = switching ? slide.direction * width : 0
            }
        }
        toolbarTabSlideCompletion = Task { @MainActor in
            if !reduceMotion {
                do { try await Task.sleep(for: .milliseconds(atEdge ? 360 : 280)) } catch { return }
            }
            guard !Task.isCancelled, tabManager.activeTab?.id == slide.sourceID else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                toolbarTabSlide = nil
                if switching, let neighborID = slide.neighborID { tabManager.switchToTab(id: neighborID) }
            }
            toolbarTabSlideCompletion = nil
        }
    }

    private func cancelToolbarTabSlide() {
        toolbarTabSlideCompletion?.cancel()
        toolbarTabSlideCompletion = nil
        toolbarTabSlide = nil
        clearToolbarTabBoundary()
    }

    private func showToolbarTabBoundary(_ boundary: BrowserToolbarTabBoundary) {
        toolbarTabBoundaryDismissal?.cancel()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            toolbarTabBoundary = boundary
        }
        toolbarTabBoundaryDismissal = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2.8)) } catch { return }
            toolbarTabBoundaryDismissal = nil
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                toolbarTabBoundary = nil
            }
        }
    }

    private func clearToolbarTabBoundary() {
        toolbarTabBoundaryDismissal?.cancel()
        toolbarTabBoundaryDismissal = nil
        toolbarTabBoundary = nil
    }

    private var browserSurface: some View {
        GeometryReader { geo in
            let topChromeCollapsed = topBarsCollapsed && !voiceOverEnabled
            let reservedBarsHeight = isFullscreen ? 0 : topBrowserBarsHeight
            let visibleBarsHeight = topChromeCollapsed ? 0 : reservedBarsHeight
            let extendsUnderTop = extendsPageUnderTopChrome
            let topLayoutInset = extendsUnderTop ? 0 : reservedBarsHeight
            let topInset = extendsUnderTop ? geo.safeAreaInsets.top + visibleBarsHeight : 0
            let reservedTopInset = extendsUnderTop ? geo.safeAreaInsets.top + reservedBarsHeight : 0
            let topScheme = extendedTopScheme ?? (usesDarkBrowserChrome ? .dark : appColorScheme)
            ZStack(alignment: .top) {
                if topInset > 0, let model = tabManager.activeWebViewModel {
                    WebPageTopBackground(glass: model.topGlass, palette: displayedPageEdgePalette, height: topInset)
                        .environment(\.colorScheme, topScheme)
                        .offset(y: -geo.safeAreaInsets.top)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: topChromeCollapsed)
                        .zIndex(1)
                }
                ZStack(alignment: .top) {
                    if !isFullscreen && !topChromeCollapsed {
                        topBrowserBars
                            .environment(\.colorScheme, topScheme)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: topChromeCollapsed)
                .zIndex(2)

                // WebView — mount only the active tab; WebViewModel keeps the WKWebView alive for instant restores.
                ZStack {
                    if let activeTab = tabManager.activeTab {
                        WebViewContainer(
                            webViewModel: activeTab.webViewModel,
                            bookmarkViewModel: bookmarkVM,
                            isFullscreen: $isFullscreen,
                            tabManager: tabManager,
                            toolbarManuallyHiddenBinding: $toolbarManuallyHidden,
                            isActiveTab: true,
                            addressEditorText: searchVM.currentKeyword,
                            addressEditorInput: searchVM.input,
                            onGoHome: {
                                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                                    if pipSearchBarVisible == nil { isFullscreen = false }
                                    searchVM.clearSearch()
                                }
                            },
                            onAddressSearch: { value, platform in
                                searchVM.searchText = value
                                searchVM.performSearch(context: modelContext, platform: platform)
                                loadCurrentPlatformURL()
                            },
                            onRequestVoiceSearch: {
                                showVoiceInput = true
                            },
                            onOpenSettings: onOpenSettings,
                            onCustomLandingAction: onCustomLandingAction,
                            onAccessibilityPlatformPage: { direction in
                                switchPlatformForAccessibility(direction)
                            },
                            onToolbarTabSwipe: { event in
                                handleToolbarTabSwipe(event, from: activeTab.id, width: geo.size.width)
                            },
                            toolbarTabBoundary: toolbarTabBoundary,
                            toolbarTabTransition: toolbarTabSlide.flatMap { slide in
                                guard !reduceMotion, slide.sourceID == activeTab.id else { return nil }
                                let neighbor = slide.neighborID.flatMap { id in tabManager.tabs.first { $0.id == id } }
                                let distance = abs(slide.offset)
                                let width = max(1, geo.size.width)
                                let progress = neighbor == nil
                                    ? distance / (distance + 38)
                                    : min(1, distance / min(160, width * 0.41))
                                return BrowserToolbarTabTransition(
                                    offset: neighbor == nil ? 0 : slide.offset,
                                    addressSwipe: BrowserToolbarAddressSwipe(
                                        direction: slide.direction, progress: progress,
                                        destination: neighbor.map {
                                            BrowserToolbarAddressLabel(
                                                url: $0.webViewModel.currentURL ?? $0.suspendedURL,
                                                keyword: $0.keyword, fallback: $0.displayTitle
                                            )
                                        }
                                    ),
                                    itemProgress: slide.isSettling && neighbor != nil ? 0 : progress,
                                    preview: neighbor.map {
                                        BrowserToolbarTabTransition.Preview(
                                            offset: slide.offset - slide.direction * width,
                                            model: $0.webViewModel, title: $0.displayTitle
                                        )
                                    }
                                )
                            },
                            onPageStarted: { recordedVisit = nil },
                            onPageLoaded: {
                                recordCurrentPageVisit(from: activeTab.webViewModel)
                            },
                            obscuredTopInset: topInset,
                            reservedTopInset: extendsUnderTop ? reservedTopInset : nil,
                            topLayoutInset: topLayoutInset,
                            bottomSafeAreaInset: geo.safeAreaInsets.bottom,
                            platformPicker: BrowserPlatformPickerContext(scope: searchVM.selectedSearchScope,
                                selectedPlatformID: searchVM.selectedPlatform?.id, onSelect: selectPlatformFromPanel,
                                onManage: { showPlatformManagement = true })
                        )
                        .id(activeTab.id)
                        .environment(\.browserChromeColorScheme, extendPageBackground ? (displayedPageEdgePalette?.bottomScheme ?? appColorScheme) : appColorScheme)
                        .transition(.opacity)
                    }

                    // AI loading overlay
                    if showAILoading {
                        aiLoadingOverlay
                    }

                    // Bookmark toast
                    if showBookmarkToast {
                        VStack {
                            Spacer()
                            HStack(spacing: 8) {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(Color(hex: "7C3AED"))
                                Text(languageManager.localizedString("bookmark_added"))
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .glassCard(cornerRadius: 12)
                            .padding(.bottom, 80)
                        }
                        .frame(maxWidth: .infinity)
                        .allowsHitTesting(false)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .accessibilityHidden(true)
                        .onAppear {
                            AppAccessibility.announce(
                                languageManager.localizedString("bookmark_added")
                            )
                        }
                    }
                }
                // A preview already covers the handoff. A second opacity
                // transition here would reveal the background between tabs.
                .animation(reduceMotion || tabManager.showTabOverview || toolbarTabSlide != nil
                           || tabManager.activeWebViewModel?.tabSwitchID != nil
                           || tabManager.activeWebViewModel?.showSnapshotWhileRestoring == true
                           ? nil : .easeOut(duration: 0.16), value: tabManager.activeTab?.id)
                .clipped()
                .padding(.top, extendsUnderTop ? -geo.safeAreaInsets.top : topLayoutInset)
                .padding(.bottom, -geo.safeAreaInsets.bottom)
            }
            .onCompatibleChange(of: geo.size) { _, _ in cancelToolbarTabSlide() }
        }
        .background(
            Group {
                if isShowingNewTabPage {
                    Color.clear
                } else if extendPageBackground, let model = tabManager.activeWebViewModel {
                    WebPageEdgeBackground(model: model)
                } else if showsInitialLoading {
                    // Match the loading canvas through the chrome and safe
                    // areas, independently of webpage dark-mode preferences.
                    appColorScheme == .dark ? Color.black : Color.white
                } else if verticalSizeClass == .compact {
                    usesDarkBrowserChrome ? Color(hex: "111111") : Color(UIColor.systemBackground)
                } else {
                    // The browser chrome background belongs to the navigation
                    // state, not the document render state. Show it as soon as
                    // a URL starts loading so the top safe area never flashes
                    // the opaque system background while WebKit is rendering.
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: usesDarkBrowserChrome ? [.black.opacity(0.12), .black.opacity(0.06), Color(hex: "111111")] : [
                                Color(hex: "4F46E5").opacity(0.08),
                                Color(hex: "7C3AED").opacity(0.04),
                                Color(UIColor.systemBackground)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 160)

                        usesDarkBrowserChrome ? Color(hex: "111111") : Color(UIColor.systemBackground)

                        LinearGradient(
                            colors: usesDarkBrowserChrome ? [Color(hex: "111111"), Color(hex: "17181D"), Color(hex: "1D1F25")] : [
                                Color(UIColor.systemBackground),
                                Color(hex: "7C3AED").opacity(0.04),
                                Color(hex: "4F46E5").opacity(0.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 100)
                    }
                }
            }
            .ignoresSafeArea()
        )
        // Side insets may be asymmetric on a folding display or in Split View.
        // Keep page controls clear of cameras and system bars on either side.
        .ignoresSafeArea(isFullscreen ? .container : [], edges: .vertical)
        // A floating iPad keyboard must not become a bottom inset for the
        // entire webpage. WebKit and presented editors handle their own input.
        .ignoresSafeArea(.keyboard, edges: UIDevice.current.userInterfaceIdiom == .pad ? .bottom : [])
        .statusBarHidden(isFullscreen)
        // Limit the page preference to browser chrome. preferredColorScheme
        // propagates into the window and can override app settings sheets.
        .toolbarColorScheme(extendedTopScheme, for: .navigationBar)
        .persistentSystemOverlays(isFullscreen ? .hidden : .automatic)
        .overlay(alignment: .top) {
            if showLoginAlert {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 16))
                        .foregroundStyle(.orange)
                    Text(LanguageManager.shared.localizedString("login_required_toast"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
                .padding(.top, 60)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .onAppear {
                    AppAccessibility.announce(
                        LanguageManager.shared.localizedString("login_required_toast")
                    )
                    let delay: TimeInterval = voiceOverEnabled ? 8 : 3
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        withAnimation(.easeOut(duration: 0.3)) { showLoginAlert = false }
                    }
                }
            }
        }
    }

    private var extendsPageUnderTopChrome: Bool {
        guard #available(iOS 26.0, *), extendPageBackground, !isFullscreen,
              let model = tabManager.activeWebViewModel,
              model.isLoading || (model.errorMessage ?? "").isEmpty,
              let scheme = model.currentURL?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private var topBrowserBars: some View {
        VStack(spacing: 0) {
            if showTopTabBar && tabManager.tabs.count > 1 {
                BrowserTabBar(tabManager: tabManager, onHidingTabBar: scheduleTopTabRecovery) {
                    tabManager.openNewTab()
                }
                .accessibilityIdentifier("browser.top-tab-bar")
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            platformSwitcher
        }
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, -4)
        .onGeometryChange(for: CGFloat.self) { max(0, $0.size.height) } action: { topBrowserBarsHeight = $0 }
    }

    private var extendedTopScheme: ColorScheme? {
        extendPageBackground && !isShowingNewTabPage ? displayedPageEdgePalette?.topScheme : nil
    }

    private var usesDarkBrowserChrome: Bool {
        webAppearance.forceDarkPages && !isShowingNewTabPage && !showsInitialLoading
    }

    private var showsInitialLoading: Bool {
        tabManager.activeWebViewModel.map {
            $0.isLoading && !$0.hasPresentedContent && !$0.showSnapshotWhileRestoring
        } == true
    }

    // MARK: - Search Feedback

    private var aiLoadingOverlay: some View {
        ZStack {
            VStack(spacing: 16) {
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.themePrimary, Color.themePrimary.opacity(0.7)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .compatiblePulseSymbol()
                    .accessibilityHidden(true)

                Text(aiLoadingText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .background(
                .ultraThinMaterial.opacity(0.8),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .shadow(color: .black.opacity(0.08), radius: 16, x: 0, y: 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            AppAccessibility.announce(aiLoadingText)
        }
        .transition(.scale(scale: 0.85).combined(with: .opacity))
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: showAILoading)
    }

    private func scheduleTopTabRecovery() {
        topTabRecoveryTask?.cancel()
        topTabRecoveryTask = Task { @MainActor in
            // The popover's anchor is about to disappear. Present from the
            // persistent browser surface after that dismissal has settled.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled, !showTopTabBar else { return }
            showTopTabRecovery = true
        }
    }

    private func setAutoHidePlatformBar(_ enabled: Bool) {
        autoHidePlatformBar = enabled
        autoHidePlatformHintTask?.cancel()
        guard enabled else { return }
        showGroupPicker = false
        autoHidePlatformHintTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled, autoHidePlatformBar, showPlatformBar else { return }
            showAutoHidePlatformHint = true
        }
    }

    private var showsSearchPlatforms: Bool {
        if searchVM.currentKeyword.isEmpty, let pipSearchBarVisible { return pipSearchBarVisible }
        return !searchVM.currentKeyword.isValidURL || searchVM.treatsInputAsSearch
    }

    private var platformSwitcher: some View {
        Group {
            if showPlatformBar && hasVisiblePlatforms && showsSearchPlatforms && !platformBarAutoHidden {
                platformBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: platformBarAutoHidden)
    }

    private var platformBar: some View {
        HStack(spacing: 2) {
            PlatformTabBar(
                platforms: currentPlatforms,
                selectedPlatform: $searchVM.selectedPlatform,
                highlightedPlatformID: highlightedPlatformID,
                onSelection: { _ in loadCurrentPlatformURL() }
            )
            .frame(maxWidth: .infinity)

            Rectangle()
                .fill(Color(UIColor.separator).opacity(0.35))
                .frame(width: 0.5, height: 18)

            groupPickerMenu
                .padding(.trailing, 6)
        }
    }

    private var groupPickerMenu: some View {
        Button {
            showGroupPicker = true
        } label: {
            Image(systemName: selectedCustomGroup != nil ? "folder.fill" : "square.stack.3d.up.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(uiColor: .systemGray).opacity(0.88))
                .frame(width: 32, height: 32)
                .frame(width: 40, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(LanguageManager.shared.localizedString("select_region"))
        .accessibilityIdentifier("search.group-picker")
        .accessibilityValue(
            selectedCustomGroup?.name
                ?? platformStore.regionDisplayName(for: searchVM.selectedRegion)
        )
        .accessibilityHint(languageManager.localizedString("accessibility_group_picker_hint"))
        .compatiblePopover(isPresented: $showGroupPicker, attachmentAnchor: .rect(.bounds), arrowEdge: .top,
            usesAppAppearance: true) {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(PlatformRegion.sortedCases(preferring: searchVM.selectedRegion)) { region in
                            groupPickerRow(
                                title: "\(platformStore.regionDisplayName(for: region)) (\(platformStore.visiblePlatforms(for: region).count))",
                                selected: selectedCustomGroup == nil && searchVM.selectedRegion == region
                            ) {
                                showGroupPicker = false
                                lastGroupID = ""
                                lastRegion = region.rawValue
                                searchVM.selectRegion(region)
                                loadCurrentPlatformURL()
                            }
                        }
                        ForEach(platformStore.customGroups) { group in
                            groupPickerRow(
                                title: "\(group.name) (\(platformStore.visiblePlatforms(forGroup: group).count))",
                                selected: selectedCustomGroup?.id == group.id
                            ) {
                                showGroupPicker = false
                                searchVM.selectCustomGroup(group)
                                lastGroupID = group.id.uuidString
                                lastRegion = ""
                                loadCurrentPlatformURL()
                            }
                        }
                    }
                }
                .frame(maxHeight: 350)

                Divider()
                if showPlatformBar {
                Toggle(ToolText.text("auto_hide_platform_bar"), isOn: Binding(get: { autoHidePlatformBar }, set: setAutoHidePlatformBar))
                    .font(.subheadline)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .accessibilityIdentifier("search.auto-hide-platforms")
                Divider()
                }

                Button {
                    showGroupPicker = false
                    DispatchQueue.main.async { showPlatformManagement = true }
                } label: {
                    Label(languageManager.localizedString("platform_management"), systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .frame(height: 48)
                }
                .buttonStyle(.plain)
            }
            .frame(width: 260)
            .padding(.vertical, 6)
            .compatiblePopoverAdaptation()
        }
    }

    private func groupPickerRow(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .medium))
                    .opacity(selected ? 1 : 0)
                Text(title)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // Computed: platforms for current selection (region or custom group)
    private func selectPlatformFromPanel(_ scope: SearchGroupScope, _ platform: SearchPlatform) {
        switch scope {
        case .region(let region):
            searchVM.selectedRegion = region; searchVM.selectedGroupID = nil
            lastRegion = region.rawValue; lastGroupID = ""
        case .custom(let id):
            guard platformStore.customGroups.contains(where: { $0.id == id }) else { return }
            searchVM.selectedGroupID = id; searchVM.selectedRegion = platform.region
            lastGroupID = id.uuidString; lastRegion = ""
        }
        // Direct webpage/new-tab sessions have no reusable search terms.
        // Opening a platform there should open its home, not reload the old URL.
        if tabManager.activeWebViewModel?.currentURL == nil || searchVM.currentKeyword.isEmpty
            || (searchVM.currentKeyword.isValidURL && !searchVM.treatsInputAsSearch) {
            let home = platform.homeURL.isEmpty ? platform.searchURL(for: "")?.absoluteString : platform.homeURL
            guard let home, let url = URL(string: home), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            searchVM.currentKeyword = url.absoluteString; searchVM.searchText = url.absoluteString
            searchVM.isSelectionSearch = false
        }
        searchVM.selectPlatform(platform)
        loadCurrentPlatformURL()
    }

    private var currentPlatforms: [SearchPlatform] {
        searchVM.availableSearchPlatforms
    }

    private func synchronizeSelectedPlatformAfterStoreChange() {
        let availablePlatforms = currentPlatforms
        guard let selectedID = searchVM.selectedPlatform?.id,
              availablePlatforms.contains(where: { $0.id == selectedID }) else {
            searchVM.selectedPlatform = availablePlatforms.first
            return
        }
    }

    @discardableResult
    private func switchPlatformForAccessibility(
        _ direction: AccessibilityPlatformPagingDirection
    ) -> Bool {
        let platforms = currentPlatforms
        guard !platforms.isEmpty else { return false }

        let currentIndex = searchVM.selectedPlatform
            .flatMap { selected in platforms.firstIndex(where: { $0.id == selected.id }) }
            ?? 0
        guard let targetIndex = PlatformAccessibilityNavigation.adjacentIndex(
            currentIndex: currentIndex,
            count: platforms.count,
            direction: direction
        ) else {
            let key = direction == .next
                ? "accessibility_last_platform"
                : "accessibility_first_platform"
            AppAccessibility.announce(languageManager.localizedString(key))
            return true
        }

        let target = platforms[targetIndex]
        searchVM.selectedPlatform = target
        if !searchVM.currentKeyword.isValidURL || searchVM.treatsInputAsSearch { loadCurrentPlatformURL() }
        AppAccessibility.announce(
            AppAccessibility.formatted(
                "accessibility_platform_loading",
                languageManager.localizedString(target.name),
                targetIndex + 1,
                platforms.count
            )
        )
        return true
    }

    private var isShowingNewTabPage: Bool {
        guard let viewModel = tabManager.activeWebViewModel else { return false }
        return viewModel.currentURL == nil && !viewModel.isLoading
    }

    // MARK: - Actions

    @State private var showLoginAlert = false
    @State private var didShowXiaohongshuLoginHint = false
    @State private var showAILoading = false
    @State private var aiLoadingText = ""
    @State private var aiRequestID = UUID()
    @State private var aiInteractionWebView: WKWebView?

    private func cancelAIInteraction() {
        aiRequestID = UUID()
        showAILoading = false
        AIPlatformInteractionService.cancelInteraction(in: aiInteractionWebView)
        aiInteractionWebView = nil
    }

    private func loadCurrentPlatformURL() {
        guard let platform = searchVM.selectedPlatform ?? currentPlatforms.first else { return }
        let keyword = searchVM.currentKeyword
        guard let tab = tabManager.prepareTabForPlatformNavigation(keyword: keyword, platform: platform) else { return }
        let webVM = tab.webViewModel
        let tabID = tab.id
        let request = SearchNavigationRequest(searchID: searchVM.searchID, tabID: tabID,
            platformID: platform.id, scopeID: searchVM.selectedSearchScope.id, template: platform.searchURLTemplate, keyword: keyword)
        guard lastNavigationRequest != request else { return }
        lastNavigationRequest = request
        cancelAIInteraction()
        let inputKind = searchVM.treatsInputAsSearch ? nil : BrowserNavigationResolver.classify(keyword)
        let directURL: URL?
        if case .webpage(let url)? = inputKind {
            directURL = url
        } else {
            directURL = nil
        }

        // Apply the platform's required content mode before starting navigation,
        // so the very first request already carries the correct user agent.
        let requiresDesktopMode = directURL.map {
            WebCompatibilityService.requiresDesktopMode(for: $0)
        } ?? platform.requiresDesktopMode
        tabManager.setDesktopModeForCurrentNavigation(requiresDesktopMode)

        let isXiaohongshu = platform.name == "platform_xiaohongshu"
            || WebCompatibilityService.requiresDesktopMode(for: directURL)
        if isXiaohongshu {
            showXiaohongshuLoginHintIfNeeded(
                for: platform,
                using: webVM
            )
        }

        // Update active tab metadata
        if let index = tabManager.tabs.firstIndex(where: { $0.id == tabManager.activeTab?.id }) {
            tabManager.tabs[index].keyword = keyword
            tabManager.tabs[index].platform = platform
        }

        // Check if the keyword is a direct URL
        if let url = directURL {
            webVM.loadURL(url)
            return
        }

        switch platform.interactionType {
        case .aiChat:
            if let url = URL(string: platform.homeURL) {
                // Show AI loading indicator
                withAnimation { showAILoading = true }
                aiLoadingText = LanguageManager.shared.localizedString("ai_loading_page")
                webVM.loadURL(url)

                let requestID = aiRequestID
                let searchID = searchVM.searchID
                func isCurrentRequest() -> Bool {
                    aiRequestID == requestID && searchVM.searchID == searchID
                        && tabManager.activeWebViewModel === webVM
                        && searchVM.selectedPlatform?.id == platform.id
                }
                // Poll until page finishes loading or timeout (10s max).
                // Every delayed callback belongs to this exact search and tab.
                func waitForPageLoad(attempt: Int = 0) {
                    guard isCurrentRequest() else { return }
                    // Timeout after 20 attempts * 0.5s = 10 seconds
                    if attempt > 20 {
                        withAnimation { showAILoading = false }
                        return
                    }
                    // Page loaded (skip first attempt to allow loading to start)
                    if !webVM.isLoading && attempt > 1 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            guard isCurrentRequest() else { return }
                            guard let webView = webVM.webView else {
                                showAILoading = false
                                return
                            }
                            let pageURL = webView.url
                            guard pageURL?.host == url.host else {
                                showAILoading = false
                                return
                            }
                            let checkJS = AIPlatformInteractionService.loginDetectionScript(for: platform.name)
                            webView.evaluateJavaScript(checkJS) { result, error in
                                Task { @MainActor in
                                    guard isCurrentRequest() else { return }
                                    guard webVM.webView === webView, webView.url == pageURL else {
                                        showAILoading = false
                                        return
                                    }
                                    guard error == nil else { showAILoading = false; return }
                                    if let status = result as? String, status == "needs_login" {
                                        withAnimation { showAILoading = false }
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                            showLoginAlert = true
                                        }
                                    } else {
                                        aiLoadingText = LanguageManager.shared.localizedString("ai_loading_input")
                                        aiInteractionWebView = webView
                                        AIPlatformInteractionService.interact(
                                            webView: webView,
                                            platform: platform,
                                            keyword: keyword
                                        )
                                        // Hide loading after injection completes
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                                            guard isCurrentRequest() else { return }
                                            withAnimation { showAILoading = false }
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        // Still loading, check again in 0.5s
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            waitForPageLoad(attempt: attempt + 1)
                        }
                    }
                }
                waitForPageLoad()
            }
        case .urlSearch:
            if let url = platform.searchURL(for: keyword) {
                webVM.loadURL(url)
            }
        }
    }

    private func handleShakeAction() {
        guard let action = BrowserShakeAction(rawValue: shakeAction), action != .none else { return }
        var didPerformAction = true

        switch action {
        case .none:
            break
        case .fullscreen:
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                isFullscreen.toggle()
            }
        case .darkMode:
            WebAppearanceService.shared.toggleForceDarkPages()
            if let webView = tabManager.activeWebViewModel?.webView {
                WebAppearanceService.shared.apply(to: webView)
            }
        case .reload:
            if let viewModel = tabManager.activeWebViewModel,
               viewModel.currentURL != nil {
                // A shake always means refresh, even if the previous navigation is still loading.
                viewModel.retryCurrentPage()
            } else {
                didPerformAction = false
            }
        case .closeTab:
            tabManager.closeTab(at: tabManager.activeTabIndex)
        }

        if didPerformAction {
            HapticsManager.success()
        }
    }

    private func recordCurrentPageVisit(from webViewModel: WebViewModel) {
        guard !searchVM.isIncognito, webViewModel.isPrivateBrowserTab != true,
              webViewModel.errorMessage == nil, let url = webViewModel.currentURL
        else { return }

        let webView = webViewModel.webView
        let title = (webView?.url == url ? webView?.title : nil) ?? webViewModel.pageTitle
        // First paint, progress and completion can all report the same visit.
        // Preserve late titles and real reloads without repeating Core Data saves.
        let visit = RecordedVisit(tab: ObjectIdentifier(webViewModel), url: url, title: title)
        guard recordedVisit != visit else { return }
        recordedVisit = visit
        SearchHistoryService.recordWebVisit(
            url: url,
            title: title,
            context: modelContext
        )
    }

    private func showXiaohongshuLoginHintIfNeeded(
        for platform: SearchPlatform,
        using webViewModel: WebViewModel
    ) {
        guard !didShowXiaohongshuLoginHint else { return }
        didShowXiaohongshuLoginHint = true

        let cookieStore = webViewModel.webView?.configuration.websiteDataStore.httpCookieStore
            ?? WKWebsiteDataStore.default().httpCookieStore
        let platformID = platform.id

        cookieStore.getAllCookies { cookies in
            Task { @MainActor in
                guard searchVM.selectedPlatform?.id == platformID else { return }
                guard !WebCompatibilityService.hasAuthenticatedXiaohongshuSession(in: cookies) else {
                    return
                }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    showLoginAlert = true
                }
            }
        }
    }

    private func openRequestedBrowserTab(_ notification: Notification) {
        guard let url = notification.userInfo?["url"] as? URL else { return }
        let suppliedModel = notification.userInfo?["windowModel"] as? WebViewModel
        let source = notification.object as? WebViewModel
        if suppliedModel != nil || source?.isBrowserTab == true {
            guard let opener = source,
                  tabManager.tabs.contains(where: { $0.webViewModel === opener }) else { return }
        }
        let request = notification.userInfo?["request"] as? URLRequest
        let navigationOpenerID = source.flatMap { opener in
            notification.userInfo?["mainFrameNavigation"] as? Bool == true
                ? tabManager.tabs.first(where: { $0.webViewModel === opener })?.id : nil
        }
        let tab = tabManager.createTab(
            url: suppliedModel == nil && request == nil ? url : nil,
            keyword: searchVM.currentKeyword,
            platform: searchVM.selectedPlatform,
            switchTo: notification.userInfo?["switchTo"] as? Bool ?? true,
            webViewModel: suppliedModel,
            navigationOpenerID: navigationOpenerID
        )
        if suppliedModel == nil, let request { tab.webViewModel.loadRequest(request) }
        if notification.userInfo?["showBackgroundConfirmation"] as? Bool == true, let source,
           tabManager.activeWebViewModel === source, tabManager.activeTab?.id != tab.id {
            NotificationCenter.default.post(name: .backgroundTabOpened, object: source)
        }
        if let scriptTabID = notification.userInfo?["userScriptTabID"] as? String, !scriptTabID.isEmpty {
            userScriptOpenedTabs[scriptTabID] = tab.id
        }
    }

    private func closeScriptOpenedTab(_ notification: Notification) {
        guard let source = notification.object as? WebViewModel, source.isScriptOpenedWindow,
              let tab = tabManager.tabs.first(where: { $0.webViewModel === source }) else { return }
        tabManager.closeTab(id: tab.id, userInitiated: false)
    }

    private func toggleBookmark() {
        guard let webVM = tabManager.activeWebViewModel else { return }
        guard let url = webVM.currentURL?.absoluteString else { return }
        let title = webVM.pageTitle.isEmpty ? url : webVM.pageTitle
        let platformName = searchVM.selectedPlatform.map { languageManager.localizedString($0.name) }

        let isAdded = BookmarkService.toggleBookmark(
            title: title,
            url: url,
            platformName: platformName,
            context: modelContext
        )

        if isAdded {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                showBookmarkToast = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                withAnimation { showBookmarkToast = false }
            }
        }

        HapticsManager.medium()
    }
}
