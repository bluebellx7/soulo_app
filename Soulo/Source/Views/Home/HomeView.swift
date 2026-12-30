import SwiftUI
import Combine
import CoreData
import StoreKit

private let homeSearchScrollTarget = "home.search.scroll-target"
private let homeSearchBottomScrollTarget = "home.search.bottom-target"

struct HomeView: View {
    @AppStorage(BrowserInitialPreferences.newTabsUseHomeKey) private var usesHomeForNewTabs = false
    @Environment(\.colorScheme) private var homeColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("appearance") private var appAppearance = "system"
    @AppStorage(PlatformBarPreferences.homeQuickSearchKey) private var homeQuickSearch = false
    private var wallpaperAppearance: WallpaperAppearance {
        // Refresh for trait changes, but never use browser chrome's override
        // to select a different home wallpaper or gradient preset.
        let _ = homeColorScheme
        return .appPreference(appAppearance, systemIsDark: UIScreen.main.traitCollection.userInterfaceStyle == .dark)
    }
    private var usesLightWallpaperContent: Bool {
        if customLanding?.html?.landingPreset != nil { return homeColorScheme == .light }
        if let customLanding, !showsHomeWallpaper { return customLanding.palette.colorScheme == .light }
        return wallpaperManager.prefersDarkForeground(for: wallpaperAppearance)
    }
    @EnvironmentObject var searchVM: SearchViewModel
    @EnvironmentObject var languageManager: LanguageManager
    @EnvironmentObject var tabManager: TabManager
    @ObservedObject private var homeToolbar: HomeToolbarConfigurationService
    @ObservedObject private var customization: CustomizationLibrary

    init() {
        self.init(homeToolbar: .shared, customization: .shared)
    }

    init(homeToolbar: HomeToolbarConfigurationService, customization: CustomizationLibrary) {
        self.homeToolbar = homeToolbar
        self.customization = customization
    }

    private var customLanding: CustomizationLanding? { customization.layouts[.home] }
    private var usesCustomHomeChrome: Bool { customLanding?.html?.hostsHomeSearch == true }
    private var showsHomeWallpaper: Bool { customLanding == nil || customLanding?.html?.usesWallpaper == true }
    @State private var customHTMLSurfaces: (html: CustomizationHTML, layout: CustomizationHTMLSurfaceLayout)?
    @State private var customHTMLChrome: (html: CustomizationHTML, state: CustomizationHTMLChromeState)?
    @State private var homeToolbarDestination: HomeToolbarAction?
    @ObservedObject private var platformStore = PlatformDataStore.shared
    @ObservedObject var wallpaperManager = WallpaperManager.shared
    @StateObject private var speechService = SpeechRecognitionService()
    @Environment(\.managedObjectContext) private var modelContext
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var homeKeyboard: HomeKeyboardPhase = .hidden
    private var keyboardVisible: Bool { homeKeyboard != .hidden }
    @State private var homeSearchEditing = false
    @State private var homeSearchReveal: ScrollEdgeSwipeDirection?
    @State private var awaitingSearchFocus = false
    @State private var showClearRecentSearches = false
    @State private var searchDeletionFailed = false
    @State private var wallpaperFrame: CGRect = .zero
    @State private var landscapeIPadWidth: CGFloat = 0
    @State private var quickSearchKeyboard = CGRect.zero
    @StateObject private var keyboardContext = BrowserKeyboardContext()
    @State private var reviewTask: Task<Void, Never>?

    @State private var showSettings = false
    @State private var showCustomHomeSearch = false
    @State private var showExtensionCenter = false
    @State private var isRefreshingWallpaper = false
    @State private var libraryDestination: LibraryDestination?
    @State private var navigationSession = UUID()
    @State private var pendingSelectionSearch: (text: String, platform: SearchPlatform, url: URL)?
    @State private var selectionSearchID = UUID()
    @State private var platformPrompt: PlatformSearchPrompt.Request?
    @State private var replayEntry: WebVideoHistoryEntry?
    @State private var replayBlocked = false
    @State private var pendingURLRoute: SouloURLRoute?
    @State private var urlRouteID = UUID()
    @State private var downloadCreation: DownloadCreationRequest?
    @State private var extensionStoreRequest: ExtensionStoreRequest?
    @State private var marketWorkRequest: MarketWorkRequest?
    @State private var marketLoginRequest: MarketWebLoginRequest?
    @State private var incomingDocument: IncomingDocument?
    @State private var showScanner = false
    @State private var showPlatformManagement = false
    @State private var pendingScan: String?
    @State private var scannedContent: ScannedContent?
    @State private var showVoiceInput = false
    @State private var showAppShareSheet = false
    @State private var wallpaperPreview: WallpaperExportPreviewModel?
    @State private var showTabOverviewFromHome = false
    @State private var tabZoom = TabOverviewZoom()
    @State private var homeTabMenuAnchor: Int?
    @State private var pendingHomeTabMenuAction: (() -> Void)?
    @State private var headingEditor: HomeHeading?
    @State private var wallpaperLoadTask: Task<Void, Never>?
    @AppStorage(HomeHeading.title.preferenceKey) private var homeTitle = HomeHeading.title.defaultText
    @AppStorage(HomeHeading.subtitle.preferenceKey) private var homeSubtitle = HomeHeading.subtitle.defaultText
    @State private var managingQuickLinks = false
    @AppStorage(QuickLinkAppearance.iconSizeKey) private var linkSize = QuickLinkAppearance.standard
    @AppStorage(QuickLinkAppearance.showsNamesKey) private var linkNames = QuickLinkAppearance.defaultShowsNames
    private var linkAppearance: QuickLinkAppearance { QuickLinkAppearance(size: linkSize, showsNames: linkNames) }
    @AppStorage(HomePageElement.wrapQuickLinksKey) private var wrapQuickLinks = QuickLinkAppearance.defaultWrap
    @State private var quickLinkError: String?
    @AppStorage(HomePageElement.bookmarksKey) private var showBookmarksOnHome = HomePageElement.bookmarks.defaultVisibility
    @AppStorage(HomePageElement.recentSearchesKey) private var showRecentSearchesOnHome = HomePageElement.recentSearches.defaultVisibility
    @AppStorage("last_selected_region") private var lastRegion: String = ""
    @AppStorage("last_selected_group_id") private var lastGroupID: String = ""
    @State private var dynamicTheme: DynamicTheme = DynamicTheme(rawValue: UserDefaults.standard.string(forKey: "dynamic_theme") ?? "midnight") ?? .midnight

    private var displayedHomeTitle: String {
        showsHomeElement(.title) ? homeTitle.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    private var displayedHomeSubtitle: String {
        showsHomeElement(.subtitle) ? homeSubtitle.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    private func showsHomeElement(_ element: HomePageElement) -> Bool {
        homeToolbar.layout.shows(element, in: homeToolbar.actions)
    }

    private var phoneSearch: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && (customLanding?.html == nil || usesCustomHomeChrome)
    }
    private var docksHomeSearch: Bool { phoneSearch || homeQuickSearch || usesCustomHomeChrome }
    private var searchFocusAnimation: Animation? {
        guard phoneSearch, !reduceMotion, !showsBrowsingPage else { return nil }
        return .spring(response: 0.36, dampingFraction: 0.88)
    }
    private var homeSearchAnimation: Animation? {
        reduceMotion || docksHomeSearch ? nil : .easeOut(duration: 0.18)
    }
    private var showsHomeSearch: Bool { customLanding != nil || showsHomeElement(.search) || homeSearchReveal != nil }
    private var showsHomePlatformPicker: Bool { homeQuickSearch || usesCustomHomeChrome }
    private var usesHomeSuggestions: Bool { showsHomeSearch }
    private var searchAtBottom: Bool {
        // Dock a newly revealed field before UIKit grants focus. The resting
        // placement of a visible field remains the user's toolbar preference.
        showsHomeSearch && (homeToolbar.layout.searchPlacement == .bottom || homeSearchDocked)
    }
    private var freeToolbarSharesBottom: Bool {
        searchAtBottom && reservesHomeToolbar(.free) && homeToolbar.layout.freeToolbarAtBottom
    }

    private var showsTabOverview: Bool {
        showTabOverviewFromHome || tabManager.showTabOverview
    }

    private var showsHomeInNewTab: Bool {
        usesHomeForNewTabs && searchVM.isSearching && tabManager.activeTab?.isEmpty == true
    }

    private var showsBrowsingPage: Bool {
        searchVM.isSearching && !showsHomeInNewTab
    }

    @State private var pipSource: ObjectIdentifier?
    private var keepsPiPPage: Bool {
        guard let pipSource, !showsHomeInNewTab, let model = tabManager.activeWebViewModel else { return false }
        return pipSource == ObjectIdentifier(model)
    }

    private var keyboardCommandsEnabled: Bool {
        scenePhase == .active && !managingQuickLinks && !showSettings && !showCustomHomeSearch && libraryDestination == nil && !showExtensionCenter
            && !showScanner && !showPlatformManagement && !showVoiceInput && !showAppShareSheet && wallpaperPreview == nil
            && headingEditor == nil && !showClearRecentSearches && !searchDeletionFailed
            && !showsTabOverview && homeToolbarDestination == nil && platformPrompt == nil && replayEntry == nil && !replayBlocked
            && downloadCreation == nil && incomingDocument == nil && scannedContent == nil
            && extensionStoreRequest == nil
    }

    var body: some View {
        NavigationStack {
            // Keep the navigation stack independent of the full type of the
            // home overlays and destinations during SwiftUI's first layout.
            AnyView(homeSurface)
                .toolbar(.hidden, for: .navigationBar)
                .toolbarBackground(.hidden, for: .navigationBar)
                .mediaPlayerNavigation()
        }
        .background { BrowserKeyboardWindowReader(context: keyboardContext).frame(width: 0, height: 0).allowsHitTesting(false) }
        .background {
            if homeQuickSearch && UIDevice.current.userInterfaceIdiom == .pad {
                ViewWindowReader { window in
                    let size = window?.bounds.size ?? .zero
                    landscapeIPadWidth = size.width > size.height ? size.width : 0
                }
                .allowsHitTesting(false)
            }
        }
        .focusedSceneValue(\.souloBrowserKeyboardActions,
            BrowserKeyboardActions(enabled: keyboardCommandsEnabled,
                canPerform: { keyboardContext.canPerform },
                focus: {
                    if showsBrowsingPage, let model = tabManager.activeWebViewModel {
                        NotificationCenter.default.post(name: .focusSouloBrowserAddress, object: model)
                    } else { focusHomeSearch() }
                },
                newTab: { tabManager.openNewTab(); searchVM.isSearching = true },
                closeTab: { tabManager.closeTab(at: tabManager.activeTabIndex) },
                restoreTab: { tabManager.restoreLastClosedTab(); searchVM.isSearching = true },
                reload: { tabManager.activeWebViewModel?.reload() },
                back: { tabManager.activeWebViewModel?.goBack() },
                forward: { tabManager.activeWebViewModel?.goForward() },
                find: { tabManager.startFindInPage() },
                newWindow: { openWindow(value: BrowserWindowConfiguration()) },
                moveTabToWindow: {
                    if let id = tabManager.activeTab?.id,
                       let configuration = BrowserWindowTransferService.shared.prepare(from: tabManager, tabID: id) {
                        openWindow(value: configuration)
                    }
                }, showTabs: { tabManager.showTabOverview = true },
                showDownloads: { libraryDestination = .downloads },
                showExtensions: { showExtensionCenter = true }))
        .tabOverviewBackground(isActive: showsTabOverview)
        .onCompatibleChange(of: tabManager.lastTabClosedRevision) { _, _ in
            returnHomeFromTabOverview()
        }
        .onReceive(tabManager.extensionForegroundNavigation) {
            showExtensionCenter = false
            showSettings = false
            showTabOverviewFromHome = false
            searchVM.isSearching = true
        }
        .id(navigationSession)
        .task {
            await CustomMarketInstaller().syncRevocations(using: CustomMarketClient())
        }
        .task(id: urlRouteID) {
            guard let route = pendingURLRoute else { return }
            pendingURLRoute = nil
            handleURLRoute(route)
        }
        .onReceive(NotificationCenter.default.publisher(for: WebVideoHistorySourceRequest.notification)) { notification in
            guard let request = notification.object as? WebVideoHistorySourceRequest,
                  request.sceneSessionIdentifier == keyboardContext.sceneSessionIdentifier else { return }
            resetNavigationForExternalEntry(recreateStack: false)
            request.open(searchVM: searchVM, tabManager: tabManager)
        }
        .task(id: selectionSearchID) {
            // Dismiss reader destinations before publishing a new tab, while
            // keeping the navigation controller and browser root mounted.
            guard let request = pendingSelectionSearch else { return }
            pendingSelectionSearch = nil
            let tab = tabManager.createTab(keyword: request.text, platform: request.platform)
            tabManager.setDesktopModeForCurrentNavigation(request.platform.requiresDesktopMode)
            tab.webViewModel.loadURL(request.url)
        }
        .background {
            MenuSlideAnchor().frame(width: 0, height: 0).allowsHitTesting(false)
            MiniPlayerWindowAnchor(overviewVisible: showsTabOverview)
                .frame(width: 0, height: 0).allowsHitTesting(false)
        }
        .fullScreenCover(item: $incomingDocument) { ExternalDocumentView(document: $0) }
        #if SOULO_ACCEPTANCE
        .overlay(alignment: .topLeading) {
            if ProcessInfo.processInfo.environment["SOULO_ACCEPTANCE_PROBE"] == "1" {
                DeviceAcceptanceProbe(speech: speechService, openVoice: { showVoiceInput = true })
            }
        }
        #endif
        .overlay(alignment: .top) {
            DownloadCompletionToast { libraryDestination = .downloads }
        }
        // Present once above the entire navigation surface, including browser
        // chrome and safe areas. A page-local overlay leaves hard backdrop edges.
        .overlay {
            // Animate the overlay alone. The mounted browser never waits for
            // a card frame, a WebKit capture or an animation completion.
            ZStack {
                if showsTabOverview {
                    TabSwitcherOverlay(
                        tabManager: tabManager,
                        onSwitchPrivacyMode: { isPrivate in
                            searchVM.setPrivateBrowsing(isPrivate, tabManager: tabManager, keepBrowsing: true)
                        },
                        onSelectTab: { index in
                            tabManager.switchToTab(at: index)
                            searchVM.isSearching = true
                        },
                        onGoHome: returnHomeFromTabOverview,
                        onDismiss: {
                            showTabOverviewFromHome = false
                            if tabManager.showTabOverview { tabManager.showTabOverview = false }
                        }
                    )
                    .environment(\.tabOverviewZoom, reduceMotion ? nil : tabZoom)
                    .onAppear {
                        if showsBrowsingPage, !reduceMotion { tabZoom.open(from: tabManager.activeWebViewModel) }
                        tabManager.refreshSnapshotsForSwitcher()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(showsTabOverview)
            .accessibilityHidden(!showsTabOverview)
            // Cover the stationary page before its copy starts moving, then
            // clear the deck before that copy hands off to the live page.
            .animation(reduceMotion || (showsTabOverview && showsBrowsingPage)
                       ? nil : .easeOut(duration: 0.12), value: showsTabOverview)
            .overlay {
                TabZoomSurface(zoom: tabZoom)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onCompatibleChange(of: scenePhase) { _, phase in
                if phase != .active { tabZoom.cancel() }
            }
            .onCompatibleChange(of: tabManager.isPrivateBrowsingSession) { _, _ in tabZoom.cancel() }
            .onCompatibleChange(of: reduceMotion) { _, reduced in if reduced { tabZoom.cancel() } }
        }
        .overlay(alignment: .bottom) {
            if let notice = tabManager.tabFeedback, !tabManager.isPrivateBrowsingSession,
               notice.closedID == nil || showsTabOverview || !showsBrowsingPage {
                TabFeedbackBanner(notice: notice) {
                    if tabManager.undoTabClosure(notice, searchID: searchVM.searchID) {
                        showTabOverviewFromHome = false
                        searchVM.isSearching = true
                    }
                } dismiss: {
                    if tabManager.tabFeedback?.id == notice.id { tabManager.tabFeedback = nil }
                }
                .id(notice.id)
                .onDisappear {
                    if notice.closedID != nil, tabManager.tabFeedback?.id == notice.id { tabManager.tabFeedback = nil }
                }
                .padding(.bottom, 86)
            }
        }
    }

    private func returnHomeFromTabOverview() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showTabOverviewFromHome = false
            tabManager.showTabOverview = false
            searchVM.clearSearch()
        }
    }

    private var homeSurfaceBase: some View {
        ZStack {
            // Keep the wallpaper outside every content transition and tab-card
            // transform. Scaling the wallpaper with the page exposes the hosting
            // controller's default background around the safe-area edges.
            if showsHomeWallpaper || showsBrowsingPage {
                WallpaperBackground(isAnimating: !showsBrowsingPage && !showsTabOverview
                    && !keyboardVisible && !showSettings && libraryDestination == nil && wallpaperPreview == nil,
                    appearanceOverride: wallpaperAppearance, onFrameChange: { wallpaperFrame = $0 })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
            }

            if phoneSearch && showsHomeWallpaper && !showsBrowsingPage {
                ZStack {
                    if homeSearchDocked {
                        Rectangle().fill(.ultraThinMaterial)
                            .environment(\.colorScheme, usesLightWallpaperContent ? .light : .dark)
                            .transition(.opacity)
                    }
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: homeSearchDocked)
            }

            Group {
                // The current page owns both the WebKit stream and AVKit's
                // source view. Going Home must not unmount either during PiP.
                if showsBrowsingPage || keepsPiPPage {
                    SearchResultsView(
                        speechService: speechService,
                        onOpenSettings: { showSettings = true },
                        onCustomLandingAction: performHomeToolbarAction
                    )
                    .opacity(showsBrowsingPage ? 1 : 0)
                    .allowsHitTesting(showsBrowsingPage)
                    .disabled(!showsBrowsingPage)
                    .accessibilityHidden(!showsBrowsingPage)
                    .transition(reduceMotion ? .identity :
                        .opacity.combined(with: .offset(x: 18)))
                }
                if !showsBrowsingPage {
                    Group {
                        if let html = customLanding?.html, html.landingPreset != nil {
                            VStack(spacing: 0) {
                                customHTMLShortcutBar(html)
                                customHTMLPage(html)
                            }
                            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                        } else if let html = customLanding?.html {
                            customHTMLHome(html)
                                .ignoresSafeArea(html.hostsHomeSearch && (homeSearchDocked || chrome(for: html).modalOpen) ? .keyboard : [], edges: .bottom)
                        } else {
                            homeContent
                                // The search viewport already clips to the keyboard's final frame.
                                // A second keyboard inset here would move the entire landing page.
                                .ignoresSafeArea(phoneSearch || !quickSearchKeyboard.isEmpty ? .keyboard : [], edges: .bottom)
                                .onAppear {
                                    if customLanding == nil { BrowserStartupTrace.mark("native_home_controls_ready") }
                                }
                        }
                    }
                        .background {
                            if !showsHomeWallpaper { customLanding?.palette.background.ignoresSafeArea() }
                        }
                        .environment(\.colorScheme, customLanding?.html?.landingPreset != nil ? homeColorScheme
                            : customLanding?.html?.usesWallpaper == true ? (usesLightWallpaperContent ? .light : .dark)
                            : customLanding?.palette.colorScheme ?? (wallpaperAppearance == .dark ? .dark : .light))
                        .transition(.opacity)
                    if isRefreshingWallpaper && !homeToolbar.actions.contains(.refreshWallpaper) {
                        VStack {
                            ProgressView()
                                .padding(11)
                                .background(.regularMaterial, in: Circle())
                                .accessibilityLabel(ToolText.text("wallpaper_refresh"))
                                .padding(.top, 12)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }
                }

                // Clipboard prompt
                if searchVM.showClipboardPrompt {
                    ClipboardPromptView(onSearch: { performSearch() }, onOpenSettings: {
                        searchVM.dismissClipboard()
                        homeToolbarDestination = .privacy
                    })
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(100)
                }


            }
            .animation(reduceMotion || showsTabOverview ? nil : .easeOut(duration: 0.2), value: showsBrowsingPage)
            // Reuse the mounted wallpaper as the switcher backdrop. A second
            // full-size live page behind the moving preview creates ghost text.
            .opacity(showsTabOverview ? 0 : 1)
            .accessibilityHidden(showsTabOverview)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10).delay(showsTabOverview ? 0 : 0.11),
                       value: showsTabOverview)
        }
        .onPreferenceChange(WebPiPSourceKey.self) { pipSource = $0 }
        .background {
            // Match the system launch screen until the wallpaper is available.
            Color("LaunchScreenColor").ignoresSafeArea()
        }
    }

    private var homeSurfaceDestinations: some View {
        AnyView(homeSurfaceBase)
        .sheet(item: $platformPrompt) { request in
            PlatformSearchPrompt(request: request, onSubmit: runPlatformSearch)
        }
        .modifier(WebVideoHistoryPlayer(selected: $replayEntry) { entry in
            WebVideoHistorySourceRequest.open(entry, searchVM: searchVM, tabManager: tabManager)
        })
        .alert(FeatureText.text("Continue playing"), isPresented: $replayBlocked) {
            Button(AppLocalization.string("cancel"), role: .cancel) {}
        } message: { Text(AppLocalization.string("accessibility_incognito_active")) }
        .sheet(isPresented: $managingQuickLinks) { QuickLinksManager() }
        .statusNotice($quickLinkError)
        .sheet(item: $homeToolbarDestination) { HomeToolbarDestinationView(action: $0) }
        .sheet(item: $downloadCreation) { NewDownloadTaskView(initialURL: $0.url) }
        .sheet(item: $extensionStoreRequest) { request in
            WebExtensionStoreInstallView(initialValue: request.url.absoluteString)
                .presentationDetents([.height(390), .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $marketWorkRequest) { request in
            CustomMarketWorkSheet(workID: request.workID)
        }
        .sheet(item: $marketLoginRequest) { request in
            MarketWebLoginSheet(ticket: request.ticket)
        }
        .presentsSettings(isPresented: $showSettings)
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
        .sheet(isPresented: $showExtensionCenter, onDismiss: {
            BrowserExtensionService.shared.applyStagedWebExtensionStates()
            let manager = tabManager
            let presented = $showExtensionCenter
            guard let model = manager.activeWebViewModel else { return }
            model.applyExtensionChangesAfterManagement { [weak manager, weak model] in
                !presented.wrappedValue && manager?.activeWebViewModel === model
            }
        }) {
            NavigationStack {
                ExtensionCenterView(onOpenInBrowser: { url in
                    tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID, inNewTab: true)
                    searchVM.isSearching = true
                    showExtensionCenter = false
                }, appliesChangesOnDisappear: false)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(LanguageManager.shared.localizedString("done")) {
                                showExtensionCenter = false
                            }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .compatibleNavigationDestination(item: $libraryDestination) { destination in
            LibraryView(
                destination: destination,
                searchVM: searchVM,
                bookmarkOpenTarget: showsBrowsingPage ? .currentTab : .emptyTab,
                onClose: { [library = $libraryDestination] in library.wrappedValue = nil }
            )
        }
    }

    private var homeSurfacePresentation: some View {
        AnyView(homeSurfaceDestinations)
        .sheet(isPresented: $showScanner, onDismiss: {
            guard let value = pendingScan else { return }
            pendingScan = nil
            if let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
               let route = SouloURLRoute.parse(url) {
                switch route {
                case .customMarket, .customMarketWebLogin:
                    handleURLRoute(route)
                    return
                default: break
                }
            }
            let result = ScannedContent(text: value)
            if let url = result.webURL {
                searchVM.searchText = url.absoluteString
                performSearch()
            } else { scannedContent = result }
        }) {
            QRCodeScannerView { value in pendingScan = value; showScanner = false }
        }
        .compatibleNavigationDestination(item: $scannedContent) { content in LocalScanResultView(content: content) }
        .sheet(isPresented: $showVoiceInput) {
            VoiceInputView(
                speechService: speechService,
                onConfirm: { text in
                    searchVM.searchText = text
                    showVoiceInput = false
                    performSearch()
                },
                onDismiss: { showVoiceInput = false }
            )
        }
        .sheet(item: $wallpaperPreview) { WallpaperExportPreview(model: $0) }
        .sheet(isPresented: $showAppShareSheet) {
            HomeActivityView(items: [
                LanguageManager.shared.localizedString("share_app_message"),
                URL(string: "https://apps.apple.com/app/id6761165330")!
            ])
        }
        .alert(languageManager.localizedString("clear_search_history"), isPresented: $showClearRecentSearches) {
            Button(languageManager.localizedString("clear_all"), role: .destructive) {
                deleteRecentSearches(matching: nil)
            }
            Button(languageManager.localizedString("cancel"), role: .cancel) {}
        } message: {
            if CloudDeletionNotice.enabled(.searches) { Text(CloudDeletionNotice.warning) }
        }
        .alert(languageManager.localizedString("save_failed"), isPresented: $searchDeletionFailed) {
            Button(languageManager.localizedString("done"), role: .cancel) {}
        }
        .sheet(item: $headingEditor) { field in
            let value = field == .title ? homeTitle : homeSubtitle
            HomeHeadingEditor(field: field, initialText: value.isEmpty ? field.defaultText : value) { text in
                homeToolbar.setHeadingText(text, for: field)
                headingEditor = nil
            }
        }
    }

    private func keyboardAnimation(_ note: Notification) -> Animation? {
        guard !reduceMotion, !showsBrowsingPage, customLanding?.html == nil || usesCustomHomeChrome,
              let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber,
              duration.doubleValue > 0 else { return nil }
        return .easeOut(duration: duration.doubleValue)
    }

    private func trackQuickSearchKeyboard(_ note: Notification) {
        // UIKit can send the target frame before textFieldDidBeginEditing,
        // especially when a swipe has just mounted the hidden search field.
        guard docksHomeSearch, showsHomeSearch, !showsBrowsingPage, customLanding?.html == nil || usesCustomHomeChrome,
              searchVM.input.isEditing || (!usesCustomHomeChrome && keyboardCommandsEnabled),
              let window = keyboardContext.window, let screen = window.windowScene?.screen,
              let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        if let source = note.object as? UIScreen, source !== screen { return }
        let frame = window.convert(end, from: screen.coordinateSpace).intersection(window.bounds)
        // Input mode changes can briefly send an offscreen frame. Keep the last
        // position until the replacement keyboard arrives or editing ends.
        guard !frame.isEmpty, frame != quickSearchKeyboard else { return }
        if phoneSearch, !quickSearchKeyboard.isEmpty, frame.height < 80,
           note.name == UIResponder.keyboardWillChangeFrameNotification { return }
        quickSearchKeyboard = frame
    }

    private func alignHomeSearchToAccessory(_ frame: CGRect) {
        guard phoneSearch, homeSearchDocked, searchVM.input.isEditing, !showsBrowsingPage,
              let window = keyboardContext.window,
              let actual = HomeQuickSearchLayout.dockedKeyboard(in: window.bounds, accessory: frame),
              abs(quickSearchKeyboard.minY - actual.minY) > 1 || quickSearchKeyboard.isEmpty else { return }
        quickSearchKeyboard = actual
    }

    private var homeSurfaceWithKeyboard: some View {
        AnyView(homeSurfacePresentation)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            trackQuickSearchKeyboard(note)
            homeKeyboard = .visible
        }
        .onReceive(searchVM.input.$isEditing.removeDuplicates()) { editing in
            homeSearchEditing = editing
            if editing { awaitingSearchFocus = false }
            else { quickSearchKeyboard = .zero }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
            .merge(with: NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)),
            perform: trackQuickSearchKeyboard)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
            guard homeKeyboard == .visible else { return }
            withAnimation(keyboardAnimation(note)) { homeKeyboard = .hiding }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            if homeKeyboard == .hiding {
                homeKeyboard = .hidden
                // The system briefly removes its keyboard while switching input
                // methods. The active field still owns the last docked position.
                if !homeSearchEditing { quickSearchKeyboard = .zero }
            }
        }
    }

    private var homeSurfaceWithLifecycle: some View {
        homeSurfaceWithKeyboard
        .onAppear {
            BrowserStartupTrace.mark("home_appear")
            ReviewPromptPolicy.recordUse()
            searchVM.loadRecentSearches(context: modelContext)
            searchVM.setHomeAutocompleteEnabled(usesHomeSuggestions)
            wallpaperLoadTask?.cancel()
            wallpaperLoadTask = Task { @MainActor in
                guard !Task.isCancelled else { return }
                while searchVM.input.isEditing {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                }
                if showsHomeWallpaper || searchVM.isSearching { wallpaperManager.ensureLoaded() }
            }
            if let action = AppQuickActionService.shared.consumePendingAction() {
                handleQuickAction(action)
            }
        }
        .onDisappear {
            reviewTask?.cancel()
            wallpaperLoadTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .souloCloudSearchesChanged, object: modelContext)) { _ in
            guard !UserDefaults.standard.bool(forKey: "is_incognito") else { return }
            searchVM.loadRecentSearches(context: modelContext)
        }
        .onCompatibleChange(of: showsHomeInNewTab) { _, usesHome in
            if usesHome { searchVM.clearSearch(keepBrowsing: true) }
        }
        .onCompatibleChange(of: showsBrowsingPage) { _, isSearching in
            reviewTask?.cancel()
            if isSearching { homeSearchReveal = nil }
            if !isSearching {
                searchVM.loadRecentSearches(context: modelContext)
                reviewTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, !showsBrowsingPage, !keyboardVisible, scenePhase == .active,
                          !showSettings, !showExtensionCenter, !managingQuickLinks, libraryDestination == nil,
                          !showVoiceInput, !showAppShareSheet, wallpaperPreview == nil, !showTabOverviewFromHome,
                          headingEditor == nil, !MediaSession.shared.expanded else { return }
                    if ReviewPromptPolicy.consumeIfEligible() { requestReview() }
                }
            }
        }
        .onCompatibleChange(of: showsHomeElement(.search)) { _, _ in homeSearchReveal = nil }
        .onCompatibleChange(of: showsHomeWallpaper) { _, visible in
            if visible { wallpaperManager.ensureLoaded() }
        }
        .onCompatibleChange(of: customLanding != nil) { _, customized in
            if !customized {
                customHTMLChrome = nil
                searchVM.loadRecentSearches(context: modelContext)
            }
        }
        .onCompatibleChange(of: usesHomeSuggestions) { _, enabled in searchVM.setHomeAutocompleteEnabled(enabled) }
    }

    private var homeSurface: some View {
        homeSurfaceWithLifecycle
        .onReceive(NotificationCenter.default.publisher(for: .customMarketLandingRequested)) { notification in
            guard let module = notification.object as? MarketModule,
                  module == .home || module == .newTab else { return }
            marketWorkRequest = nil
            showSettings = false
            if module == .home {
                showCustomHomeSearch = false
                searchVM.clearSearch()
            } else {
                performHomeToolbarAction(.newTab)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appQuickActionReceived)) { notification in
            guard let action = notification.object as? AppQuickAction else { return }
            _ = AppQuickActionService.shared.consumePendingAction()
            handleQuickAction(action)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSouloDownloads)) { _ in
            libraryDestination = .downloads
        }
        .onReceive(NotificationCenter.default.publisher(for: .createSouloDownload)) { notification in
            downloadCreation = DownloadCreationRequest(url: notification.object as? URL)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSouloDocument)) { notification in
            guard (notification.userInfo?["owner"] as? SearchViewModel) === searchVM,
                  let url = notification.object as? URL,
                  incomingDocument?.url.standardizedFileURL != url.standardizedFileURL else { return }
            incomingDocument = IncomingDocument(url: url)
        }
        .onReceive(NotificationCenter.default.publisher(for: .searchSelectionInSoulo), perform: handleSelectionSearchNotification)
        .onContinueUserActivity(BrowserHandoff.activityType) { activity in
            guard let url = BrowserHandoff.eligibleURL(activity.webpageURL, isPrivate: false) else { return }
            resetNavigationForExternalEntry(recreateStack: false)
            pendingURLRoute = .open(url)
            urlRouteID = UUID()
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            guard let url = activity.webpageURL, let route = SouloURLRoute.parse(url) else { return }
            switch route {
            case .open, .search, .platformSearch, .installExtension, .customMarket: resetNavigationForExternalEntry(recreateStack: false)
            default: resetNavigationForExternalEntry()
            }
            pendingURLRoute = route
            urlRouteID = UUID()
        }
        .onOpenURL { url in
            guard !ExternalBrowserService.shared.consumeReturnedURL(url) else { return }
            guard let route = SouloURLRoute.parse(url) else { return }
            // Reusing the browser's live navigation items in a replacement stack
            // can make UIKit attach the same item to two navigation bars.
            // Opening/searching a URL only needs to dismiss external destinations.
            switch route {
            case .open, .search, .platformSearch, .installExtension, .customMarket: resetNavigationForExternalEntry(recreateStack: false)
            default: resetNavigationForExternalEntry()
            }
            pendingURLRoute = route
            urlRouteID = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .souloShortcutRoute)) { notification in
            guard (notification.userInfo?["owner"] as? SearchViewModel) === searchVM,
                  let route = notification.object as? SouloURLRoute else { return }
            pendingURLRoute = route
            urlRouteID = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .prepareSouloExternalEntry)) { notification in
            guard (notification.object as? SearchViewModel) === searchVM else { return }
            resetNavigationForExternalEntry(recreateStack: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSouloWebURL)) { notification in
            guard (notification.userInfo?["owner"] as? SearchViewModel) === searchVM,
                  let url = notification.object as? URL else { return }
            resetNavigationForExternalEntry(recreateStack: false)
            pendingURLRoute = .open(url)
            urlRouteID = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSouloFiles)) { _ in
            resetNavigationForExternalEntry()
            libraryDestination = .files
        }
    }

    private func handleSelectionSearchNotification(_ notification: Notification) {
        guard let text = notification.object as? String, !text.isEmpty else { return }
        searchVM.searchText = text
        searchVM.performSearch(context: modelContext)
        searchVM.isSelectionSearch = true
        if let platform = searchVM.selectedPlatform, let url = platform.searchURL(for: text) {
            pendingSelectionSearch = (text, platform, url)
            resetNavigationForExternalEntry(recreateStack: false)
            selectionSearchID = UUID()
        }
    }

    private func handleURLRoute(_ route: SouloURLRoute) {
        searchVM.showClipboardPrompt = false
        switch route {
        case .home:
            homeSearchReveal = nil
            searchVM.clearSearch()
        case .search(let text):
            if let text {
                searchVM.searchText = text
                performSearch()
                searchVM.externalSearchRequestID = searchVM.searchID
            } else {
                handleQuickAction(.search)
            }
        case .platformSearch(let key, let text):
            let platform = SearchPlatform.shortcut(key, in: PlatformDataStore.shared.allPlatforms())
            if let text, let platform {
                runPlatformSearch(text, platform)
            } else {
                platformPrompt = .init(platform: platform, query: text ?? "")
            }
        case .open(let url):
            searchVM.searchText = url.absoluteString
            performSearch()
            searchVM.externalSearchRequestID = searchVM.searchID
        case .scan:
            searchVM.clearSearch()
            showScanner = true
        case .files: libraryDestination = .files
        case .bookmarks: libraryDestination = .bookmarks
        case .history: libraryDestination = .history
        case .playbackHistory: libraryDestination = .playbackHistory
        case .playLast: playLastVideo()
        case .downloads: libraryDestination = .downloads
        case .widget(let destination):
            switch destination {
            case .newTab: performHomeToolbarAction(.newTab)
            case .privateSearch: handleQuickAction(.newPrivateTab)
            case .settings: performHomeToolbarAction(.settings)
            case .wallpaper: performHomeToolbarAction(.wallpaper)
            case .platforms: performHomeToolbarAction(.platforms)
            case .extensions: performHomeToolbarAction(.extensions)
            case .wifiTransfer: performHomeToolbarAction(.wifiTransfer)
            case .storage: performHomeToolbarAction(.storage)
            default: break
            }
        case .download(let url):
            libraryDestination = .downloads
            Task {
                // The existing background service owns progress, errors and the
                // completion toast. No website cookies are attached to an external URL.
                _ = try? await WebResourceDownloadService.shared.download(url)
            }
        case .installExtension(let url):
            extensionStoreRequest = ExtensionStoreRequest(url: url)
        case .customMarket(let workID):
            marketWorkRequest = MarketWorkRequest(workID: workID)
        case .customMarketWebLogin(let ticket):
            marketLoginRequest = MarketWebLoginRequest(ticket: ticket)
        }
    }

    private func playLastVideo() {
        if searchVM.isIncognito { replayBlocked = true; return }
        Task { @MainActor in
            let history = await WebVideoHistory.loadShared()
            guard !searchVM.isIncognito, replayEntry == nil, libraryDestination == nil else { return }
            if let entry = history.latestForReplay(isPrivate: false) {
                replayEntry = entry
            } else {
                libraryDestination = .playbackHistory
            }
        }
    }

    private func runPlatformSearch(_ text: String, _ platform: SearchPlatform) {
        searchVM.searchText = text
        searchVM.performHomeSearch(tabManager: tabManager, preferredRegion: platform.region,
                                   customGroup: nil, platform: platform, context: modelContext)
    }

    private func resetNavigationForExternalEntry(recreateStack: Bool = true) {
        platformPrompt = nil
        replayEntry = nil
        replayBlocked = false
        showCustomHomeSearch = false
        // A widget route must work even with a reader pushed above the library.
        // Recreate the navigation stack while retaining tab models.
        libraryDestination = nil
        homeToolbarDestination = nil
        extensionStoreRequest = nil
        marketWorkRequest = nil
        marketLoginRequest = nil
        incomingDocument = nil
        scannedContent = nil
        pendingScan = nil
        showScanner = false
        showSettings = false
        showExtensionCenter = false
        showVoiceInput = false
        showTabOverviewFromHome = false
        homeSearchReveal = nil
        showAppShareSheet = false
        wallpaperPreview = nil
        if recreateStack { navigationSession = UUID() }
    }

    // MARK: - Home Content

    private var homeSearchDocked: Bool {
        docksHomeSearch && showsHomeSearch && (homeSearchEditing || !quickSearchKeyboard.isEmpty
            || (homeSearchReveal != nil && awaitingSearchFocus))
    }

    private var homeContent: some View {
        // On a wide iPad, the 600pt search field fits between the corner
        // buttons. Keep its identity (and first responder) during the switch.
        let shareTopRow = homeSearchDocked && landscapeIPadWidth >= 920
        let layout = shareTopRow ? AnyLayout(ZStackLayout(alignment: .top)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            if showsHomeTabs || !hidesHomeMenu {
                homeShortcutBar.padding(.top, 8).zIndex(1)
            }
            GeometryReader { viewport in
                let width = max(0, viewport.size.width - 2 * HomeLandingSpacing.toolbarSideInset)
                let toolbar = HomeToolbarMetrics(width: homeToolbar.layout.placement == .bottom ? min(526, width) : width,
                    count: homeToolbar.actions.count(where: { $0 != .none }), style: homeToolbar.layout.style)
                homeContent(toolbar: toolbar, bottomSafeArea: viewport.safeAreaInsets.bottom)
                    .overlayPreferenceValue(HomeToolbarContentBounds.self) { bounds in
                        ZStack {
                            Color.clear.allowsHitTesting(false)
                            if !keyboardVisible && reservesHomeToolbar(.free) {
                                freeHomeToolbar(width: width, toolbar: toolbar, avoiding: bounds)
                            } else if !keyboardVisible && reservesHomeToolbar(.bottom) {
                                liveHomeToolbar(metrics: toolbar)
                                    .frame(maxWidth: .infinity, alignment: homeToolbar.layout.alignment.frameAlignment)
                                    .padding(.horizontal, HomeLandingSpacing.toolbarSideInset)
                                    .padding(.bottom, HomeLandingSpacing.bottomToolbarLift)
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                            }
                        }
                        // Leave room for the home indicator at the edge.
                        .padding(.bottom, min(viewport.safeAreaInsets.bottom, HomeLandingSpacing.toolbarSafeInset))
                        .ignoresSafeArea(.container, edges: .bottom)
                    }
            }
        }
        .buttonStyle(HomePressButtonStyle())
        // Keep the surrounding chrome out of the search field's animation.
        .animation(nil, value: homeSearchDocked)
        .animation(nil, value: quickSearchKeyboard)
    }

    private func customHTMLHome(_ html: CustomizationHTML) -> some View {
        ZStack {
            Group {
                if html.hostsHomeSearch { nativeHTMLHome(html) }
                else { customHTMLPage(html) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .vertical)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(CustomHomeScrollEdgeEffectHiddenModifier())
        .overlay(alignment: .top) {
            customHTMLShortcutBar(html)
        }
            .sheet(isPresented: $showCustomHomeSearch) {
                NavigationStack {
                    VStack {
                        SearchBarView(input: searchVM.input, isIncognito: searchVM.isIncognito, onSubmit: {
                            showCustomHomeSearch = false
                            performSearch()
                        })
                        .padding(20)
                        Spacer()
                    }
                    .navigationTitle(AppLocalization.string("search"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(AppLocalization.string("done")) { showCustomHomeSearch = false }
                        }
                    }
                }
            }
    }

    private func chrome(for html: CustomizationHTML) -> CustomizationHTMLChromeState {
        if let customHTMLChrome, customHTMLChrome.html == html { return customHTMLChrome.state }
        return html.defaultHomeChrome
    }

    @ViewBuilder
    private func customHTMLShortcutBar(_ html: CustomizationHTML) -> some View {
        let chrome = chrome(for: html)
        // A template with its own switches owns their visibility independently
        // of the user's layout for the standard Home screen.
        let tabs = chrome.showTopTabs && (html.isBuiltInHomeTemplate || showsHomeTabs)
        let menu = chrome.showTopMenu && (html.isBuiltInHomeTemplate || !hidesHomeMenu)
        if !chrome.modalOpen, !homeSearchDocked, tabs || menu {
            homeShortcutBar(allowsTabs: tabs, allowsMenu: menu)
                .padding(.top, 8)
        }
    }

    private func nativeHTMLHome(_ html: CustomizationHTML) -> some View {
        GeometryReader { viewport in
            let latestLayout = customHTMLSurfaces.flatMap { $0.html == html ? $0.layout : nil }
            let matchingLayout = latestLayout.flatMap { $0.matches(viewport.size) ? $0 : nil }
            let displayedTargets = (html.isBuiltInHomeTemplate ? matchingLayout : latestLayout)?.targets ?? []
            let showsFallback = html.isBuiltInHomeTemplate && matchingLayout == nil
            let hideOverlay = chrome(for: html).modalOpen
            let docked = !hideOverlay && homeSearchDocked
            // Resizing for a template input can briefly invalidate the measured search
            // frame. Keep the focused web view interactive while its own dialog is open.
            let hidesWebContent = !hideOverlay && (showsFallback || docked)
            let inline = html.usesInlineSearchControls
            let searchFrame = customHomeSearchFrame(targets: displayedTargets, size: viewport.size,
                                                     showsFallback: showsFallback || inline)
            let origin = viewport.frame(in: .global).origin
            let keyboard = quickSearchKeyboard.offsetBy(dx: -origin.x, dy: -origin.y)
            let area = HomeQuickSearchLayout.visibleArea(in: viewport.size, avoiding: keyboard)
            let safe = keyboardContext.window?.safeAreaInsets ?? .zero
            let top = max(0, safe.top - origin.y)
            let bottom = area.maxY - (quickSearchKeyboard.isEmpty ? safe.bottom : 0)
            ZStack {
                customHTMLPage(html)
                    .frame(width: viewport.size.width, height: viewport.size.height)
                    .opacity(hidesWebContent ? 0 : 1)
                    .allowsHitTesting(!hidesWebContent)
                    .accessibilityHidden(hidesWebContent)
                    .transaction { $0.animation = nil }
                if docked {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { keyboardContext.window?.endEditing(true) }
                }
                if !hideOverlay && !docked {
                    if let frame = customHomeHeadingFrame("title", targets: displayedTargets, size: viewport.size,
                                                          fallback: showsFallback ? searchFrame : nil, offset: 49) {
                        homeTitleButton(homeTitle.isEmpty ? HomeHeading.title.defaultText : homeTitle)
                            .lineLimit(1)
                            .frame(width: frame.width, height: max(44, frame.height))
                            .position(x: frame.midX, y: frame.midY)
                    }
                    if let frame = customHomeHeadingFrame("subtitle", targets: displayedTargets, size: viewport.size,
                                                          fallback: showsFallback ? searchFrame : nil, offset: 19) {
                        homeSubtitleButton(homeSubtitle.isEmpty ? HomeHeading.subtitle.defaultText : homeSubtitle)
                            .lineLimit(1)
                            .frame(width: frame.width, height: max(30, frame.height))
                            .position(x: frame.midX, y: frame.midY)
                    }
                }
                // Keep one native field mounted while it moves to the keyboard.
                // Inline templates retain their own resting field and voice/scope buttons.
                if !hideOverlay, let frame = searchFrame {
                    homeSearchBar(usesWallpaperGlass: !docked)
                        .frame(width: docked ? min(600, max(1, viewport.size.width - 16)) : frame.width)
                        .anchorPreference(key: HomeSearchBounds.self, value: .bounds) { $0 }
                        .position(x: docked ? viewport.size.width / 2 : frame.midX,
                                  y: docked ? max(top + 26, bottom - 34) : frame.midY)
                        .opacity(inline && !docked ? 0 : 1)
                        .allowsHitTesting(!inline || docked)
                        .accessibilityHidden(inline && !docked)
                }
            }
            .overlayPreferenceValue(HomeSearchBounds.self) { bounds in
                if docked, let bounds {
                    GeometryReader { panel in
                        homeSearchPanel(at: bounds, in: panel, prefersAbove: true)
                    }
                    .padding(.top, top)
                }
            }
            .animation(searchFocusAnimation, value: docked)
            .animation(searchFocusAnimation, value: quickSearchKeyboard.isEmpty)
        }
    }

    private func customHomeTargets(for html: CustomizationHTML) -> [CustomizationHTMLArtwork.Target] {
        guard let value = customHTMLSurfaces, value.html == html else { return [] }
        return value.layout.targets.filter(\.isVisible)
    }

    private func customHomeSearchFrame(targets: [CustomizationHTMLArtwork.Target], size: CGSize,
                                       showsFallback: Bool) -> CGRect? {
        if let target = targets.first(where: { ($0.action == "surface:search" || $0.action == "surface:inline") && $0.isVisible }) {
            return target.rect(in: size)
        }
        guard showsFallback else { return nil }
        let width = min(420, max(0, size.width - 40))
        return CGRect(x: (size.width - width) / 2, y: max(88, size.height * 0.4 - 22), width: width, height: 48)
    }

    private func customHomeHeadingFrame(_ surface: String, targets: [CustomizationHTMLArtwork.Target], size: CGSize,
                                        fallback: CGRect?, offset: CGFloat) -> CGRect? {
        if let target = targets.first(where: { $0.action == "surface:" + surface && $0.isVisible }) {
            return target.rect(in: size)
        }
        guard let fallback else { return nil }
        return CGRect(x: fallback.minX, y: fallback.minY - offset - 12, width: fallback.width, height: 24)
    }

    private func liveHTMLData(_ bookmarks: FetchedResults<BookmarkRecord>, pinned: FetchedResults<BookmarkRecord>) -> CustomizationHTMLData {
        let favs: [CustomizationHTMLData.BookmarkItem] = bookmarks.prefix(10).compactMap { record in
            let url = record.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CustomizationInput.site(url) != nil else { return nil }
            let title = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(title: title.isEmpty ? (URL(string: url)?.host ?? url) : String(title.prefix(48)), url: url)
        }
        let recents = Array(searchVM.recentSearches.prefix(10))
        return CustomizationHTMLData(bookmarks: favs, quickLinks: CustomizationHTMLData.links(from: pinned),
                                     wrapQuickLinks: wrapQuickLinks, recentSearches: recents)
    }

    private func customHTMLPage(_ html: CustomizationHTML) -> some View {
        HomeBookmarks(quickLinks: true) { pinned in
            if html.isBuiltInHomeTemplate {
                customHTMLPage(html, bookmarks: pinned, pinned: pinned)
            } else {
                HomeBookmarks(quickLinks: false) { bookmarks in
                    customHTMLPage(html, bookmarks: bookmarks, pinned: pinned)
                }
            }
        }
    }

    private func customHTMLPage(_ html: CustomizationHTML, bookmarks: FetchedResults<BookmarkRecord>, pinned: FetchedResults<BookmarkRecord>) -> some View {
        var data = CustomizationHTMLData()
        if !searchVM.isIncognito {
            if html.isBuiltInHomeTemplate {
                // Give the template stable read-only references. Its custom URLs and
                // ordering never enter the global bookmark collection.
                data.bookmarks = BookmarkService.quickLinks(from: pinned, limit: .max).compactMap { item in
                    guard item.isFavorite, let site = CustomizationInput.site(item.urlString) else { return nil }
                    let name = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    return .init(title: name.isEmpty ? (site.host ?? item.urlString) : String(name.prefix(64)),
                                 url: item.urlString, id: item.id, isFavorite: true)
                }
                data.quickLinks = Array(data.bookmarks.prefix(10))
                data.wrapQuickLinks = wrapQuickLinks
                data.recentSearches = Array(searchVM.recentSearches.prefix(10))
            } else {
                data = liveHTMLData(bookmarks, pinned: pinned)
            }
        }
        if html.usesInlineSearchControls {
            data.searchControls = CustomizationHTMLSearch.controls(for: homeSearchScope, isPrivate: searchVM.isIncognito)
        }
        return CustomizationHTMLView(html: html, fillsViewport: true, drawsWallpaper: false,
            artwork: html.usesHomeChrome ? nil : customization.artwork[.home],
            htmlData: data, persistsStorage: !searchVM.isIncognito,
            hostsNativeSearch: html.hostsHomeSearch,
            hidesToolbar: html.usesHomeChrome && !chrome(for: html).modalOpen && homeSearchDocked,
            onSurfaces: { layout in
                if customHTMLSurfaces?.html != html || customHTMLSurfaces?.layout != layout {
                    customHTMLSurfaces = (html, layout)
                }
            }, onChromeChange: { chrome in
                if customLanding?.html == html,
                   customHTMLChrome?.html != html || customHTMLChrome?.state != chrome {
                    customHTMLChrome = (html, chrome)
                }
            }, onBackgroundTap: html.hostsHomeSearch ? {
                guard !chrome(for: html).modalOpen else { return }
                if searchVM.input.isEditing { keyboardContext.window?.endEditing(true) }
            } : nil, onAction: performHomeToolbarAction, onNavigate: { url in
                if html.isBuiltInHomeTemplate,
                   bookmarks.contains(where: { BrowserNavigationResolver.webURL(for: $0.urlString) == url }) {
                    searchVM.openBookmark(url.absoluteString, tabManager: tabManager, target: .emptyTab)
                } else {
                    openCustomHomeLink(url)
                }
            }, onSearch: { query in
                searchVM.searchText = query
                performSearch()
            }, onSearchScope: selectHomeSearchScope, onSearchPlatform: { query, platform in
                if query.isEmpty {
                    platformPrompt = .init(platform: platform, query: "")
                    return
                }
                searchVM.searchText = query
                searchOnHomePlatform(homeSearchScope, platform)
            }, onVoiceSearch: { showVoiceInput = true }, onHomeItemAction: { action, value in
                handleCustomHomeItemAction(action, value, bookmarks: bookmarks)
            },
            onArtwork: html.usesHomeChrome ? nil : { data in
                if let data { customization.cacheArtwork(data, for: .home, html: html) }
            })
    }

    private func handleCustomHomeItemAction(_ action: String, _ value: String, bookmarks: FetchedResults<BookmarkRecord>) {
        guard !searchVM.isIncognito else { return }
        switch action {
        case "manageQuickLinks":
            managingQuickLinks = true
        case "favorites":
            libraryDestination = .bookmarks
        case "openBookmarkNew", "openBookmarkPrivate":
            guard bookmarks.contains(where: {
                $0.urlString.trimmingCharacters(in: .whitespacesAndNewlines) == value
            }) else { return }
            if action == "openBookmarkPrivate" {
                requestPrivateTabFromHome(bookmarkURL: value)
            } else {
                searchVM.openBookmark(value, tabManager: tabManager, target: .newTab)
            }
        case "deleteBookmark":
            guard let bookmark = bookmarks.first(where: {
                $0.urlString.trimmingCharacters(in: .whitespacesAndNewlines) == value
            }) else { return }
            guard let entry = BookmarkListEntry(bookmark) else { return }
            do { try QuickLinkActions.set(entry, enabled: false, in: modelContext) }
            catch { quickLinkError = error.localizedDescription }
        case "deleteSearch":
            guard searchVM.recentSearches.prefix(10).contains(value) else { return }
            deleteRecentSearches(matching: value)
        default:
            break
        }
    }

    private func freeHomeToolbar(width: CGFloat, toolbar: HomeToolbarMetrics, avoiding bounds: [Anchor<CGRect>]) -> some View {
        GeometryReader { geometry in
            let sideMargin = HomeLandingSpacing.toolbarSideInset
            let area = CGSize(width: width, height: geometry.size.height)
            let obstacles = bounds.map { geometry[$0].offsetBy(dx: -sideMargin, dy: 0) }
            if let center = homeToolbar.layout.freeCenter(in: area, strip: toolbar.size, avoiding: obstacles,
                dockAtBottom: homeToolbar.layout.freeToolbarAtBottom) {
                liveHomeToolbar(metrics: toolbar)
                    .position(x: center.x + sideMargin, y: center.y)
            }
        }
    }

    private func homeContent(toolbar: HomeToolbarMetrics, bottomSafeArea: CGFloat) -> some View {
        VStack(spacing: 0) {
            // Keep the search field mounted while the window or keyboard changes the viewport.
            GeometryReader { geometry in
                let bottomInset = homeSearchBottomInset(toolbar: toolbar, bottomSafeArea: bottomSafeArea)
                let origin = geometry.frame(in: .global).origin
                let keyboard = homeSearchDocked ? quickSearchKeyboard.offsetBy(dx: -origin.x, dy: -origin.y) : .zero
                let area = HomeQuickSearchLayout.visibleArea(in: geometry.size, avoiding: keyboard)
                let bottomSearchViewportHeight = searchAtBottom ? area.height.rounded() : nil
                let topInset: CGFloat = homeSearchDocked ? 8 : 16
                let sideInset: CGFloat = phoneSearch && homeSearchDocked ? 8 : HomeLandingSpacing.contentInset
                ScrollViewReader { scroll in
                    ScrollView {
                        SearchLandingLayout(viewportHeight: max(0, area.height - topInset - bottomInset),
                            headingGap: homeSearchDocked ? 0 : HomeLandingSpacing.headingGap(
                                for: verticalSizeClass, showsSubtitle: !(customLanding?.subtitle ?? displayedHomeSubtitle).isEmpty),
                            detailsGap: HomeLandingSpacing.detailsGap(for: verticalSizeClass),
                            searchOffsetRatio: HomeLandingSpacing.searchOffsetRatio(atBottom: searchAtBottom, keyboardVisible: homeKeyboard.occupiesLayout),
                            searchAtBottom: searchAtBottom) {
                            VStack(spacing: 0) {
                                if !homeSearchDocked {
                                    Group {
                                        if let customLanding { CustomizationLandingHeading(layout: customLanding) }
                                        else { homeHeading }
                                    }
                                    .anchorPreference(key: HomeToolbarContentBounds.self, value: .bounds) { [$0] }
                                    .padding(.horizontal, 24)
                                    .transition(.identity)
                                }
                            }
                            VStack(spacing: 0) {
                                if showsHomeSearch {
                                    homeSearchField(width: min(600, max(0, geometry.size.width - 2 * sideInset)), inset: sideInset)
                                        .id(homeSearchScrollTarget)
                                        .zIndex(1)
                                        .transition(homeSearchTransition)
                                        .task(id: homeSearchReveal) {
                                            guard let direction = homeSearchReveal else { return }
                                            await Task.yield()
                                            guard !Task.isCancelled, homeSearchReveal == direction else { return }
                                            // Request focus as soon as the field is mounted. An unanchored
                                            // scroll only moves an offscreen field. The bottom layout
                                            // already follows viewport changes as the keyboard appears.
                                            if !searchAtBottom && !docksHomeSearch { scroll.scrollTo(homeSearchScrollTarget) }
                                            postHomeSearchFocus()
                                        }
                                }
                            }
                            .zIndex(1)
                            // Keep three layout slots and a single, mounted first responder.
                            // Links underneath translucent suggestions must not be drawn or tappable.
                            VStack(spacing: 0) {
                                if !homeSearchDocked {
                                    Group {
                                        if let customLanding {
                                            CustomizationLandingShortcuts(layout: customLanding, onAction: performHomeToolbarAction,
                                                                          onNavigate: openCustomHomeLink)
                                                .padding(.horizontal, HomeLandingSpacing.contentInset)
                                        } else { homeSearchDetails }
                                    }
                                    .transition(.identity)
                                }
                            }
                            .anchorPreference(key: HomeToolbarContentBounds.self, value: .bounds) { [$0] }
                        }
                        .frame(maxWidth: 656)
                        .frame(maxWidth: .infinity)
                        .padding(.top, topInset)
                        .padding(.bottom, bottomInset)
                        .id(homeSearchBottomScrollTarget)
                        .background {
                            if hidesHomeMenu { homeMenuRecovery }
                        }
                        .background(alignment: .topLeading) {
                            if !showsHomeElement(.search) && customLanding == nil {
                                ScrollEdgeSwipeObserver(onSwipe: handleHomeSearchSwipe)
                                    .frame(width: 0, height: 0)
                            }
                        }
                    }
                    // SwiftUI reapplies this on layout, even after the edge observer
                    // has enabled its pan gesture. A short home still needs that
                    // gesture when swiping is how the hidden field is revealed.
                    .compatibleSizeBasedBounce(allowShortSwipes: customLanding == nil && !showsHomeElement(.search))
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityIdentifier("home.search.area")
                    .task(id: bottomSearchViewportHeight) {
                        guard bottomSearchViewportHeight != nil else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        scroll.scrollTo(homeSearchBottomScrollTarget, anchor: .bottom)
                    }
                }
                // Anchor over the visible viewport so the panels can receive taps
                // without changing the scroll content or sitting behind the keyboard.
                .overlayPreferenceValue(HomeSearchBounds.self) { bounds in
                    if let bounds {
                        GeometryReader { viewport in
                            // Focus arrives before the keyboard frame. Keep history on
                            // the same side of the field when the platform grid opens.
                            homeSearchPanel(at: bounds, in: viewport, prefersAbove: searchAtBottom || homeQuickSearch)
                                // The expanded panel covers the old swipe margin. Keep
                                // that edge available to dismiss a swipe-revealed field.
                                .simultaneousGesture(DragGesture(minimumDistance: 48, coordinateSpace: .global)
                                    .onEnded { drag in
                                        guard phoneSearch, let reveal = homeSearchReveal,
                                              let window = keyboardContext.window else { return }
                                        let x = drag.startLocation.x
                                        let delta = drag.translation
                                        guard min(x, window.bounds.width - x) < HomeLandingSpacing.contentInset,
                                              abs(delta.height) > abs(delta.width) * 1.25 else { return }
                                        let direction: ScrollEdgeSwipeDirection = delta.height > 0 ? .down : .up
                                        if direction != reveal { handleHomeSearchSwipe(direction, startedAtEdge: true) }
                                    }, including: homeSearchReveal == nil ? .subviews : .all)
                        }
                    }
                }
                .frame(height: area.height)
                .padding(.top, area.minY)
                .frame(maxHeight: .infinity, alignment: .top)
                // Animate only the persistent landing field and its anchored panel.
                // A keyboard language switch should not replay the focus animation.
                .animation(searchFocusAnimation, value: homeSearchDocked)
                .animation(searchFocusAnimation, value: quickSearchKeyboard.isEmpty)
            }
        }
        .padding(.bottom, reservesHomeToolbar(.bottom) ? max(0, toolbar.size.height + HomeLandingSpacing.bottomToolbarTopInset
            + HomeLandingSpacing.bottomToolbarLift
            - HomeLandingSpacing.toolbarSafeAreaExtension(bottomSafeArea)) : 0)
    }

    private func homeSearchBottomInset(toolbar: HomeToolbarMetrics, bottomSafeArea: CGFloat) -> CGFloat {
        if searchAtBottom && homeSearchDocked { return 8 }
        guard searchAtBottom, !homeKeyboard.occupiesLayout else { return 16 }
        if reservesHomeToolbar(.bottom) { return HomeLandingSpacing.searchAboveToolbarInset }
        if freeToolbarSharesBottom {
            let strip = toolbar.size.height
            let safeAreaExtension = HomeLandingSpacing.toolbarSafeAreaExtension(bottomSafeArea)
            return max(HomeLandingSpacing.searchAboveToolbarInset, strip + HomeToolbarLayout.searchClearance - safeAreaExtension)
        }
        return 16
    }

    private var homeHeading: some View {
        let contrast = wallpaperManager.contrast(in: wallpaperFrame)
        return WallpaperForegroundRegion(contrast: contrast, fallbackDarkInk: usesLightWallpaperContent) { darkInk in
            VStack(spacing: 6) {
                if !displayedHomeTitle.isEmpty {
                    homeTitleButton(displayedHomeTitle, darkInk: darkInk)
                }
                if !displayedHomeSubtitle.isEmpty {
                    homeSubtitleButton(displayedHomeSubtitle, darkInk: darkInk)
                }
            }
        }
    }

    private func homeTitleButton(_ title: String, darkInk: Bool? = nil) -> some View {
        Button { headingEditor = .title } label: {
            Text(title)
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .modifier(HomeWallpaperText(darkInk: darkInk ?? usesLightWallpaperContent,
                    overPhoto: showsHomeWallpaper && wallpaperManager.contrast(in: wallpaperFrame) != nil, role: .title))
        }
        .accessibilityIdentifier("home.heading.title")
        .accessibilityLabel(AppAccessibility.formatted("accessibility_home_title", title))
        .accessibilityHint(languageManager.localizedString("accessibility_edit_title_hint"))
        .accessibilityAddTraits(.isHeader)
    }

    private func homeSubtitleButton(_ subtitle: String, darkInk: Bool? = nil) -> some View {
        Button { headingEditor = .subtitle } label: {
            Text(subtitle)
                .font(.system(size: 13, weight: .medium))
                .tracking(1.5)
                .modifier(HomeWallpaperText(darkInk: darkInk ?? usesLightWallpaperContent,
                    overPhoto: showsHomeWallpaper && wallpaperManager.contrast(in: wallpaperFrame) != nil, role: .subtitle))
        }
        .accessibilityIdentifier("home.heading.subtitle")
        .accessibilityLabel(AppAccessibility.formatted("accessibility_home_subtitle", subtitle))
        .accessibilityHint(languageManager.localizedString("accessibility_edit_subtitle_hint"))
    }

    private var homeSearchRegion: PlatformRegion {
        PlatformRegion(rawValue: lastRegion) ?? searchVM.selectedRegion
    }

    private var homeSearchGroup: CustomGroup? {
        platformStore.customGroups.first { $0.id.uuidString == lastGroupID }
    }

    private var homeSearchScope: SearchGroupScope {
        homeSearchGroup.map { .custom($0.id) } ?? .region(homeSearchRegion)
    }

    private var homePlatformPicker: BrowserPlatformPickerContext? {
        guard showsHomePlatformPicker else { return nil }
        return BrowserPlatformPickerContext(scope: homeSearchScope,
            selectedPlatformID: nil, onSelect: searchOnHomePlatform,
            onManage: { showPlatformManagement = true },
            onScopeChange: { scope in
                selectHomeSearchScope(scope)
                retainHomePlatformSearchFocus()
            })
    }

    private func selectHomeSearchScope(_ scope: SearchGroupScope) {
        switch scope {
        case .region(let region):
            lastRegion = region.rawValue
            lastGroupID = ""
            searchVM.selectRegion(region)
        case .custom(let id):
            guard let group = platformStore.customGroups.first(where: { $0.id == id }) else { return }
            lastGroupID = group.id.uuidString
            lastRegion = ""
            searchVM.selectCustomGroup(group)
        }
    }

    private func searchOnHomePlatform(_ scope: SearchGroupScope, _ platform: SearchPlatform) {
        guard case .search? = BrowserNavigationResolver.classify(searchVM.searchText) else { return }
        if scope != homeSearchScope { selectHomeSearchScope(scope) }
        performSearch(platform: platform)
    }

    private func retainHomePlatformSearchFocus() {
        if let window = keyboardContext.window { AppKeyboardDismissal.cancelPendingDismissal(in: window) }
        if showsHomeSearch, keyboardCommandsEnabled, !searchVM.input.isEditing { postHomeSearchFocus() }
    }

    private func homeSearchField(width: CGFloat, inset: CGFloat) -> some View {
        homeSearchBar()
            .frame(width: width)
            .anchorPreference(key: HomeSearchBounds.self, value: .bounds) { $0 }
            .anchorPreference(key: HomeToolbarContentBounds.self, value: .bounds) { [$0] }
            .padding(.horizontal, inset)
    }

    private func homeSearchBar(usesWallpaperGlass: Bool = false) -> some View {
        SearchBarView(
                input: searchVM.input,
                isIncognito: searchVM.isIncognito,
                isRecording: speechService.isRecording,
                usesWallpaperGlass: usesWallpaperGlass,
                expandedOnPhone: phoneSearch && homeSearchDocked,
                onAccessoryFrame: phoneSearch ? alignHomeSearchToAccessory : nil,
                onSubmit: { performSearch() },
                onMicTap: { showVoiceInput = true },
                onIncognitoTap: { togglePrivateModeFromSearchBar() },
                onScanTap: { showScanner = true },
                selectedRegion: homeSearchRegion,
                selectedGroupID: homeSearchGroup?.id,
                onRegionSelect: { selectHomeSearchScope(.region($0)) },
                onGroupSelect: { selectHomeSearchScope(.custom($0.id)) },
                onPlatformManagementTap: { showPlatformManagement = true }
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.search.field")
    }

    private func homeSearchPanel(at bounds: Anchor<CGRect>, in viewport: GeometryProxy, prefersAbove: Bool) -> some View {
        HomeSearchPanel(input: searchVM.input, searchFrame: viewport[bounds],
            viewportHeight: viewport.size.height, prefersAbove: prefersAbove,
            rowLimit: landscapeIPadWidth > 0 ? 4 : 3, platformPicker: homePlatformPicker,
            tabManager: tabManager, privateMode: searchVM.isIncognito,
            openDestination: { destination in
                guard !searchVM.isIncognito, !tabManager.isPrivateBrowsingSession else { return }
                if let id = destination.tabID, tabManager.tabs.contains(where: { $0.id == id }) {
                    searchVM.clearSearch(keepBrowsing: true)
                    tabManager.switchToTab(id: id)
                    searchVM.isSearching = true
                } else {
                    searchVM.openBookmark(destination.address, tabManager: tabManager, target: .emptyTab)
                }
            },
            history: searchVM.isIncognito ? [] : searchVM.recentSearches,
            showsHistoryWhenEmpty: homeSearchDocked || !showRecentSearchesOnHome,
            darkVariant: !usesLightWallpaperContent,
            onSuggestionSelect: { suggestion in
                searchVM.searchText = suggestion
                performSearch()
            }, onSuggestionFill: { searchVM.searchText = $0 },
            onDelete: { deleteRecentSearches(matching: $0) },
            onClear: { showClearRecentSearches = true })
    }

    private func deleteRecentSearches(matching keyword: String?) {
        guard !searchVM.isIncognito else { return }
        do { try searchVM.deleteRecentSearches(matching: keyword, context: modelContext) }
        catch { searchDeletionFailed = true }
    }

    private var homeSearchDetails: some View {
        VStack(spacing: HomeLandingSpacing.detailsGap(for: verticalSizeClass)) {
            if showBookmarksOnHome {
                HomeBookmarks(quickLinks: true) { bookmarks in
                    let links = BookmarkService.quickLinks(from: bookmarks, limit: .max)
                    if !links.isEmpty { homeBookmarksRow(links) }
                }
            }

            // Recent searches (hidden while typing, shown when empty)
            if showRecentSearchesOnHome && !searchVM.isIncognito
                && !searchVM.recentSearches.isEmpty {
                HomeRecentSearches(
                    input: searchVM.input,
                    recentSearches: searchVM.recentSearches,
                    contrast: wallpaperManager.contrast(in: wallpaperFrame),
                    onTap: { keyword in
                        searchVM.searchText = keyword
                        performSearch()
                    },
                    onDelete: { deleteRecentSearches(matching: $0) },
                    onClear: { showClearRecentSearches = true }
                )
                .frame(maxWidth: .infinity)
                .clipped()
                .padding(.top, HomeLandingSpacing.recentSearchInset)
            }
        }
    }


    // MARK: - Top Bar

    private func reservesHomeToolbar(_ placement: HomeToolbarLayout.Placement) -> Bool {
        homeToolbar.isVisible && !homeKeyboard.occupiesLayout && !homeSearchDocked
            && homeToolbar.layout.placement == placement
    }

    private func liveHomeToolbar(metrics: HomeToolbarMetrics) -> some View {
        WallpaperForegroundRegion(contrast: wallpaperManager.contrast(in: wallpaperFrame),
            fallbackDarkInk: usesLightWallpaperContent) { darkInk in
            let appearance = HomeToolbarAppearance(lightWallpaper: darkInk, source: wallpaperManager.source)
            let actions = homeToolbar.actions
            HomeToolbarStrip(indices: actions.indices.filter { actions[$0] != .none }, metrics: metrics, style: homeToolbar.layout.style,
                appearance: appearance) { homeToolbarButton($0, action: actions[$0], appearance: appearance) }
        }
    }

    private var homeToolbarSettingsButton: some View {
        Button { homeToolbarDestination = .homeToolbar } label: {
            Label(ToolText.text("toolbar_menu_settings"), systemImage: "slider.horizontal.3")
        }
        .accessibilityIdentifier("home.toolbar.customize")
    }

    private func homeToolbarButton(_ index: Int, action: HomeToolbarAction, appearance: HomeToolbarAppearance) -> some View {
        let face = HomeToolbarButtonFace(action: action, appearance: appearance,
            isActive: action == .privateBrowsing && searchVM.isIncognito,
            isLoading: action == .refreshWallpaper && isRefreshingWallpaper,
            tabCount: tabManager.tabCount)
        return Group {
            if action == .more {
                Menu {
                    homeMenuActions(includesSettings: true)
                    Divider()
                    homeToolbarSettingsButton
                } label: { face }
            } else if action == .tabs {
                homeTabMenu(at: index) {
                    Button {
                        guard homeTabMenuAnchor == nil else { return }
                        performHomeToolbarAction(.tabs)
                    } label: { face }
                }
            } else {
                Button { performHomeToolbarAction(action) } label: { face }
                    .appContextMenu {
                        if action == .settings && hidesHomeMenu {
                            homeMenuActions(includesSettings: false)
                            Divider()
                        }
                        homeToolbarSettingsButton
                    }
            }
        }
        .buttonStyle(HomeToolbarButtonStyle(appearance: appearance, showsBackground: homeToolbar.layout.style == .tiles))
        .accessibilityLabel(action.title)
        .accessibilityIdentifier("home.toolbar.\(index)")
        .accessibilityAddTraits(action == .privateBrowsing && searchVM.isIncognito ? .isSelected : [])
        .disabled(action == .refreshWallpaper && (isRefreshingWallpaper || wallpaperManager.networkLoading))
    }

    // MARK: - Home Bookmarks Row

    private func homeBookmarksRow(_ quickLinks: [BookmarkRecord]) -> some View {
        let contrast = wallpaperManager.contrast(in: wallpaperFrame)
        return WallpaperForegroundRegion(contrast: contrast, fallbackDarkInk: usesLightWallpaperContent) { darkInk in
            HomeQuickLinkLayout(wraps: wrapQuickLinks, tileWidth: linkAppearance.tileWidth) {
                homeBookmarkItems(quickLinks, darkInk: darkInk, overPhoto: contrast != nil)
            }
        }
        .accessibilityIdentifier("home.bookmarks")
    }

    private func homeBookmarkItems(_ quickLinks: [BookmarkRecord], darkInk: Bool, overPhoto: Bool) -> some View {
        ForEach(quickLinks.compactMap(BookmarkListEntry.init)) { bookmark in
            Button {
                searchVM.openBookmark(bookmark.urlString, tabManager: tabManager, target: .emptyTab)
            } label: {
                HomeBookmarkTile(title: bookmark.title, lightWallpaper: darkInk, overPhoto: overPhoto, appearance: linkAppearance) {
                    BookmarkFaviconView(urlString: bookmark.urlString, size: linkAppearance.iconSize,
                                        fillsTile: true, title: bookmark.title)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(bookmark.title)
            .accessibilityValue(URL(string: bookmark.urlString)?.host ?? bookmark.urlString)
            .accessibilityHint(
                languageManager.localizedString("accessibility_open_bookmark_hint")
            )
            .buttonStyle(HomePressButtonStyle())
            .appContextMenu(sourceHighlight: darkInk ? .white : .black) {
                Button { managingQuickLinks = true } label: {
                    Label(FeatureText.text("Manage Quick Links"), systemImage: "square.grid.2x2")
                }
                .accessibilityIdentifier("home.quick-links.manage")
                Divider()
                BookmarkOpeningMenu(
                    onOpenNew: { searchVM.openBookmark(bookmark.urlString, tabManager: tabManager, target: .newTab) },
                    onOpenPrivate: { requestPrivateTabFromHome(bookmarkURL: bookmark.urlString) }
                )
                Divider()
                Button { libraryDestination = .bookmarks } label: {
                    Label(languageManager.localizedString("my_favorites"), systemImage: HomeToolbarAction.bookmarks.symbol)
                }
                Button(role: .destructive) {
                    do { try QuickLinkActions.set(bookmark, enabled: false, in: modelContext) }
                    catch { quickLinkError = error.localizedDescription }
                } label: {
                    Label(FeatureText.text("Remove from Quick Links"), systemImage: "minus.circle")
                }
            }
        }
    }

    /// Show the tab switcher whenever there is anything worth restoring or previewing.
    private var shouldShowTabEntry: Bool {
        tabManager.tabs.count > 1 || tabManager.tabs.contains {
            $0.webViewModel.currentURL != nil || $0.webViewModel.snapshot != nil
        }
    }

    private var showsHomeTabs: Bool {
        showsHomeElement(.tabs) && (shouldShowTabEntry || searchVM.isIncognito)
    }

    private var hidesHomeMenu: Bool {
        !showsHomeElement(.menu)
    }

    private var homeMenuRecovery: some View {
        Color.clear
            .contentShape(Rectangle())
            .appContextMenu(atPressLocation: true) { homeMenuActions(includesSettings: true) }
            .accessibilityElement()
            .accessibilityLabel(languageManager.localizedString("show_more"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showSettings = true }
            .accessibilityIdentifier("home.menu.recovery")
    }

    private var homeShortcutBar: some View {
        homeShortcutBar(allowsTabs: showsHomeTabs, allowsMenu: !hidesHomeMenu)
    }

    private func homeShortcutBar(allowsTabs: Bool, allowsMenu: Bool) -> some View {
        HStack(spacing: 10) {
            // Existing tabs and the tab switcher remain available in private mode.
            // Privacy changes what is persisted, not which browser controls are shown.
            if allowsTabs {
                homeTabMenu(at: -1) { Button {
                    guard homeTabMenuAnchor == nil else { return }
                    HapticsManager.light()
                    openHomeTabSwitcher()
                } label: {
                    HStack(spacing: 5) {
                        TabCountSymbol(count: tabManager.tabCount,
                                       outlineOpacity: usesLightWallpaperContent ? 0.8 : 0.6,
                                       numberOpacity: usesLightWallpaperContent ? 0.8 : 0.7)
                            .foregroundStyle(usesLightWallpaperContent ? Color(hex: "2E2A47") : .white)
                            .frame(height: 18)
                        Text(LanguageManager.shared.localizedString("tab_tabs"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(usesLightWallpaperContent ? Color(hex: "2E2A47").opacity(0.8) : .white.opacity(0.8))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        if usesLightWallpaperContent {
                            Capsule().fill(Color.black.opacity(0.04))
                        } else {
                            Capsule().fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    "\(tabManager.tabCount) \(LanguageManager.shared.localizedString("tab_tabs"))"
                )
                .accessibilityHint(
                    languageManager.localizedString("accessibility_tab_overview_hint")
                )
                .accessibilityIdentifier("home.tabs")
                .accessibilityValue("\(tabManager.tabCount)")
                }
            }

            Spacer()

            if allowsMenu { homeMenu }
        }
        .padding(.horizontal, HomeLandingSpacing.toolbarSideInset)
    }

    private var homeMenu: some View {
        Menu {
            homeMenuActions(includesSettings: true)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: AppControlMetrics.iconSize, weight: .semibold))
                .foregroundStyle(usesLightWallpaperContent ? Color(hex: "2E2A47").opacity(0.9) : .white.opacity(0.9))
                .frame(width: AppControlMetrics.iconDiameter, height: AppControlMetrics.iconDiameter)
                .background {
                    if usesLightWallpaperContent {
                        Circle().fill(Color.black.opacity(0.04))
                    } else {
                        Circle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                    }
                }
                .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
                .contentShape(Circle())
        }
        .accessibilityLabel(LanguageManager.shared.localizedString("show_more"))
        .accessibilityIdentifier("home.menu")
    }

    @ViewBuilder
    private func homeMenuActions(includesSettings: Bool) -> some View {
        if !showsHomeElement(.search) {
            Button { focusHomeSearch() } label: {
                homeMenuLabel("search", systemImage: "magnifyingglass")
            }
            .accessibilityIdentifier("home.menu.search")
        }
        if UIDevice.current.userInterfaceIdiom == .pad {
            Button { openWindow(value: BrowserWindowConfiguration()) } label: {
                Label(FeatureText.text("New window"), systemImage: "rectangle.badge.plus")
            }
            if let id = tabManager.activeTab?.id {
                Button(FeatureText.text("Move tab to new window")) {
                    if let configuration = BrowserWindowTransferService.shared.prepare(from: tabManager, tabID: id) {
                        openWindow(value: configuration)
                    }
                }
            }
        }
        Button {
            libraryDestination = .bookmarks
        } label: {
            homeMenuLabel("my_favorites", systemImage: HomeToolbarAction.bookmarks.symbol)
        }

        Button {
            libraryDestination = .history
        } label: {
            homeMenuLabel("search_history", systemImage: "clock.arrow.circlepath")
        }

        Button {
            libraryDestination = .downloads
        } label: {
            homeMenuLabel("my_downloads", systemImage: "arrow.down.circle")
        }

        Divider()

        Button {
            refreshHomeWallpaper()
        } label: {
            homeMenuLabel("wallpaper_refresh", systemImage: "sparkles")
        }
        .disabled(isRefreshingWallpaper || wallpaperManager.networkLoading)

        if wallpaperManager.canPreviewCurrentWallpaper {
            Button {
                wallpaperPreview = wallpaperManager.exportPreview()
                HapticsManager.light()
            } label: {
                homeMenuLabel("wallpaper_download", systemImage: "square.and.arrow.down")
            }
            .accessibilityIdentifier("home.wallpaper.download")
        }

        Divider()

        if includesSettings {
            Button {
                showSettings = true
            } label: {
                homeMenuLabel("settings", systemImage: "gearshape")
            }
        }

        Button {
            showExtensionCenter = true
        } label: {
            homeMenuLabel("userscripts", systemImage: "puzzlepiece.extension")
        }
    }

    private func homeMenuLabel(_ key: String, systemImage: String) -> some View {
        Label(languageManager.localizedString(key), systemImage: systemImage)
    }

    private func openHomeTabSwitcher() {
        showTabOverviewFromHome = true
    }

    private func homeTabMenu<Label: View>(at anchor: Int, @ViewBuilder label: () -> Label) -> some View {
        let showMenu = {
            HapticsManager.selection()
            homeTabMenuAnchor = anchor
        }
        return label()
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 12).onEnded { _ in showMenu() })
            .accessibilityAction(named: Text(FeatureText.text("browser_all_tabs")), showMenu)
            .compatiblePopover(isPresented: Binding(
                get: { homeTabMenuAnchor == anchor },
                set: { if !$0 && homeTabMenuAnchor == anchor { homeTabMenuAnchor = nil } }
            ), arrowEdge: .bottom, usesAppAppearance: true, fitsContentHeight: true, animatesFromAnchor: true) {
                BrowserTabQuickMenu(
                    tabManager: tabManager,
                    onNewTab: { performHomeToolbarAction(.newTab) },
                    onNewPrivateTab: { requestPrivateTabFromHome() },
                    onVoiceSearch: { showVoiceInput = true },
                    onScanQR: { showScanner = true },
                    onShowAllTabs: openHomeTabSwitcher,
                    onSelectTab: { id in
                        tabManager.switchToTab(id: id)
                        searchVM.isSearching = true
                    },
                    onCustomize: anchor >= 0 ? { homeToolbarDestination = .homeToolbar } : nil
                ) { action in
                    pendingHomeTabMenuAction = action
                    homeTabMenuAnchor = nil
                }
                .background(MoreMenuDismissalObserver {
                    guard let action = pendingHomeTabMenuAction else { return }
                    pendingHomeTabMenuAction = nil
                    DispatchQueue.main.async(execute: action)
                })
                .compatiblePopoverAdaptation()
                .compatiblePresentationBackground(.ultraThinMaterial)
                .compatiblePresentationCornerRadius(26)
            }
    }

    private func requestPrivateTabFromHome(bookmarkURL: String? = nil) {
        if let url = bookmarkURL {
            searchVM.openBookmark(url, tabManager: tabManager, target: .privateTab)
            return
        }
        let switched = searchVM.setPrivateBrowsing(true, tabManager: tabManager)
        if !switched || tabManager.activeTab?.isEmpty != true {
            tabManager.createTab()
        }
        searchVM.isSearching = true
    }

    private func performHomeToolbarAction(_ action: HomeToolbarAction) {
        switch action {
        case .none, .more: break
        case .refreshWallpaper: refreshHomeWallpaper()
        case .search: focusHomeSearch()
        case .newTab:
            tabManager.openNewTab()
            searchVM.isSearching = true
        case .privateBrowsing: togglePrivateModeFromSearchBar(playsFeedback: false)
        case .shareApp: showAppShareSheet = true
        case .downloads: libraryDestination = .downloads
        case .files: libraryDestination = .files
        case .bookmarks: libraryDestination = .bookmarks
        case .history: libraryDestination = .history
        case .playbackHistory: libraryDestination = .playbackHistory
        case .playLast: playLastVideo()
        case .quickLinks: managingQuickLinks = true
        case .settings: showSettings = true
        case .platforms: showPlatformManagement = true
        case .extensions: showExtensionCenter = true
        case .newDownload: downloadCreation = DownloadCreationRequest()
        case .scanner: showScanner = true
        case .tabs: openHomeTabSwitcher()
        case .restoreTab:
            guard !tabManager.recentlyClosed.isEmpty else { return }
            tabManager.restoreLastClosedTab()
            searchVM.isSearching = true
        default: homeToolbarDestination = action
        }
    }

    private func openCustomHomeLink(_ url: URL) {
        tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID, inNewTab: !showsHomeInNewTab)
        searchVM.isSearching = true
    }

    private func refreshHomeWallpaper() {
        guard !isRefreshingWallpaper, !wallpaperManager.networkLoading else { return }
        if wallpaperManager.source == .photo {
            homeToolbarDestination = .wallpaper
            return
        }
        isRefreshingWallpaper = wallpaperManager.source.isRemote
        Task {
            defer { isRefreshingWallpaper = false }
            await wallpaperManager.refreshRandom(appearance: wallpaperAppearance)
        }
    }

    // MARK: - Actions

    @State private var showSwitchToBing = false

    private var homeSearchTransition: AnyTransition {
        guard !reduceMotion, !docksHomeSearch, let direction = homeSearchReveal else { return .identity }
        return .offset(x: 0, y: direction == .down ? -10 : 10).combined(with: .opacity)
    }

    private func revealHomeSearch(_ direction: ScrollEdgeSwipeDirection) {
        // The field mounts before the focus request can run. Lay it out at
        // the bottom immediately instead of flashing the centered layout.
        awaitingSearchFocus = docksHomeSearch
        withAnimation(homeSearchAnimation) { homeSearchReveal = direction }
    }

    private func handleHomeSearchSwipe(_ direction: ScrollEdgeSwipeDirection, startedAtEdge: Bool) {
        if let revealDirection = homeSearchReveal {
            if direction == revealDirection {
                // A short landing can bounce without scrolling far enough for
                // the system's interactive keyboard dismissal.
                if searchVM.input.isEditing { keyboardContext.window?.endEditing(true) }
                return
            }
            withAnimation(homeSearchAnimation) { homeSearchReveal = nil }
        } else if startedAtEdge {
            revealHomeSearch(direction)
        }
    }

    private func focusHomeSearch() {
        if let html = customLanding?.html {
            if html.usesInlineSearchControls || html.isBuiltInHomeTemplate || (html.usesHomeChrome && customHomeTargets(for: html).contains(where: { $0.action == "surface:search" })) {
                postHomeSearchFocus()
            } else { showCustomHomeSearch = true }
        }
        else if showsHomeSearch { postHomeSearchFocus() }
        else { revealHomeSearch(.down) }
    }

    private func postHomeSearchFocus() {
        NotificationCenter.default.post(name: .focusHomeSearch, object: tabManager)
    }

    private static let homeCommands: [String: HomeToolbarAction] = [
        "/b": .bookmarks, "/d": .downloads, "/f": .files, "/h": .history,
        "/s": .settings, "/t": .tabs, "/p": .privateBrowsing
    ]

    private func performSearch(platform: SearchPlatform? = nil) {
        if platform == nil, let html = customLanding?.html,
           CustomizationTemplateLayout.catalogID(in: html.source) == "command-line",
           let action = Self.homeCommands[searchVM.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] {
            keyboardContext.window?.endEditing(true)
            searchVM.clearSearch()
            performHomeToolbarAction(action)
            return
        }
        searchVM.performHomeSearch(
            tabManager: tabManager,
            preferredRegion: homeSearchRegion,
            customGroup: homeSearchGroup,
            platform: platform,
            context: modelContext
        )
    }

    private func togglePrivateModeFromSearchBar(playsFeedback: Bool = true) {
        let isEnteringPrivateMode = !searchVM.isIncognito
        searchVM.setPrivateBrowsing(isEnteringPrivateMode, tabManager: tabManager)
        searchVM.clearSearch()
        searchVM.showClipboardPrompt = false
        LiveActivityService.shared.end()
        if playsFeedback { HapticsManager.light() }
        AppAccessibility.announce(
            languageManager.localizedString(
                isEnteringPrivateMode ? "privacy_enter_incognito" : "privacy_exit_incognito"
            )
        )
    }

    private func handleQuickAction(_ action: AppQuickAction) {
        switch action {
        case .restoreHome:
            do {
                try customization.restore(.home, preservingDraft: true)
                resetNavigationForExternalEntry(recreateStack: false)
                searchVM.clearSearch()
                HapticsManager.success()
                AppAccessibility.announce(CustomizationText.text("restored"))
            } catch {
                HapticsManager.error()
                AppAccessibility.announce(error.localizedDescription)
            }
        case .scan:
            resetNavigationForExternalEntry()
            searchVM.clearSearch()
            showScanner = true
        case .search:
            searchVM.clearSearch()
            DispatchQueue.main.async {
                focusHomeSearch()
            }
        case .newPrivateTab:
            let switched = searchVM.setPrivateBrowsing(true, tabManager: tabManager)
            if !switched || tabManager.activeTab?.isEmpty != true {
                tabManager.createTab()
            }
            searchVM.clearSearch()
            DispatchQueue.main.async {
                focusHomeSearch()
            }
        case .clearCache:
            Task {
                await BrowserCacheService.clear(
                    tabManager: tabManager,
                    historyContext: modelContext
                )
                HapticsManager.success()
                AppAccessibility.announce(
                    LanguageManager.shared.localizedString("cache_cleared")
                )
            }
        case .files, .bookmarks, .downloads, .history:
            resetNavigationForExternalEntry()
            libraryDestination = action.librarySection.map { LibraryDestination(section: $0) }
        case .shareApp:
            showAppShareSheet = true
        }
    }
}

private struct CustomHomeScrollEdgeEffectHiddenModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .all)
        } else {
            content
        }
    }
}

enum ScrollEdgeSwipeDirection: Equatable { case up, down }

/// Observe an existing scroll gesture without competing with scrolling or row taps.
struct ScrollEdgeSwipeObserver: UIViewRepresentable {
    var minimumDistance: CGFloat = 48
    var tracksDirection = false
    let onSwipe: (ScrollEdgeSwipeDirection, Bool) -> Void

    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ view: Marker, context: Context) {
        view.onSwipe = onSwipe
        view.minimumDistance = minimumDistance
        view.tracksDirection = tracksDirection
    }
    static func dismantleUIView(_ view: Marker, coordinator: ()) { view.disconnect() }

    final class Marker: UIView {
        var onSwipe: ((ScrollEdgeSwipeDirection, Bool) -> Void)?
        var minimumDistance: CGFloat = 48
        private weak var scrollView: UIScrollView?
        var tracksDirection = false
        private var lastTranslation = CGPoint.zero
        private var lastDirection: ScrollEdgeSwipeDirection?
        private var wasAlwaysBouncing = false
        private var startedAtTop = false
        private var startedAtBottom = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            disconnect()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            guard let scroll = ancestor as? UIScrollView else { return }
            scrollView = scroll
            wasAlwaysBouncing = scroll.alwaysBounceVertical
            scroll.alwaysBounceVertical = true
            scroll.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
        }

        func disconnect() {
            scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
            scrollView?.alwaysBounceVertical = wasAlwaysBouncing
            scrollView = nil
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let scrollView else { return }
            switch pan.state {
            case .began:
                lastTranslation = .zero
                lastDirection = nil
                let top = -scrollView.adjustedContentInset.top
                let bottom = max(top, scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height)
                startedAtTop = scrollView.contentOffset.y <= top + 2
                startedAtBottom = scrollView.contentOffset.y >= bottom - 2
            case .changed, .ended:
                guard tracksDirection || pan.state == .ended else { return }
                // Use finger travel, not content offset. Resizing the grid and
                // elastic overscroll must not trigger the opposite transition.
                let point = pan.translation(in: nil)
                let translation = CGPoint(x: point.x - lastTranslation.x, y: point.y - lastTranslation.y)
                guard abs(translation.y) >= minimumDistance, abs(translation.y) > abs(translation.x) * 1.25 else { return }
                let direction: ScrollEdgeSwipeDirection = translation.y > 0 ? .down : .up
                lastTranslation = point
                guard direction != lastDirection else { return }
                lastDirection = direction
                onSwipe?(direction, direction == .down ? startedAtTop : startedAtBottom)
            default: break
            }
        }
    }
}

/// Keep the search field's position stable when the first marked letter arrives.
/// Only this small section observes the draft; typing never rebuilds HomeView.
private struct HomeRecentSearches: View {
    @ObservedObject var input: SearchInputState
    let recentSearches: [String]
    let contrast: WallpaperRegionContrast?
    let onTap: (String) -> Void
    let onDelete: (String) -> Void
    let onClear: () -> Void

    var body: some View {
        SearchSuggestionsView(recentSearches: recentSearches, onTap: onTap, onDelete: onDelete, onClear: onClear, contrast: contrast)
            .opacity(input.text.isEmpty ? 1 : 0)
            .allowsHitTesting(input.text.isEmpty)
            .accessibilityHidden(!input.text.isEmpty)
    }
}

private struct MarketWorkRequest: Identifiable {
    let id = UUID()
    let workID: String
}

private struct ExtensionStoreRequest: Identifiable {
    let id = UUID()
    let url: URL
}

private struct HomeActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct HomeSearchPanel: View {
    @ObservedObject var input: SearchInputState
    let searchFrame: CGRect
    let viewportHeight: CGFloat
    let prefersAbove: Bool
    let rowLimit: Int
    let platformPicker: BrowserPlatformPickerContext?
    let tabManager: TabManager
    let privateMode: Bool
    let openDestination: (SearchDestination) -> Void
    @Environment(\.managedObjectContext) private var modelContext
    @State private var results: (query: String, entries: [SearchDestination])?
    @State private var lookupStore: (coordinator: NSPersistentStoreCoordinator, context: NSManagedObjectContext)?
    let history: [String]
    let showsHistoryWhenEmpty: Bool
    let darkVariant: Bool
    let onSuggestionSelect: (String) -> Void
    let onSuggestionFill: (String) -> Void
    let onDelete: (String) -> Void
    let onClear: () -> Void
    @State private var dismissedText: String?
    @State private var suggestionsCollapsed = false
    @ScaledMetric(relativeTo: .caption) private var platformRowHeight: CGFloat = 64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if input.isEditing, !input.edit.isComposing, searchFrame.width > 0,
               searchFrame.minY >= 0, searchFrame.maxY <= viewportHeight + 1 {
                panel
            }
        }
        .onCompatibleChange(of: input.text) { _, _ in
            dismissedText = nil
            suggestionsCollapsed = false
        }
        .onCompatibleChange(of: input.isEditing) { _, active in
            if active { dismissedText = nil }
            suggestionsCollapsed = false
        }
        .task(id: lookupQuery) {
            let query = lookupQuery
            results = nil
            guard !query.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            var candidates = [SearchDestination]()
            for tab in tabManager.tabs.reversed() {
                guard let address = (tab.webViewModel.currentURL ?? tab.suspendedURL)?.absoluteString,
                      tab.displayTitle.localizedStandardContains(query) || address.localizedStandardContains(query),
                      let entry = SearchDestination(.tab, title: tab.displayTitle, address: address, tabID: tab.id) else { continue }
                candidates.append(entry)
                if candidates.count >= 6 { break }
            }
            if !candidates.isEmpty { results = (query, SearchDestination.ranked(candidates)) }
            if let coordinator = modelContext.persistentStoreCoordinator {
                if lookupStore?.coordinator !== coordinator {
                    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
                    context.persistentStoreCoordinator = coordinator
                    lookupStore = (coordinator, context)
                }
                if let store = lookupStore {
                    candidates += await SearchDestination.libraryMatches(query, in: store.context)
                }
            }
            guard !Task.isCancelled, query == lookupQuery else { return }
            results = (query, SearchDestination.ranked(candidates))
        }
        .onCompatibleChange(of: platformPicker?.scope) { _, _ in suggestionsCollapsed = false }
    }

    private var lookupQuery: String {
        guard input.isEditing, !input.edit.isComposing, !privateMode, !tabManager.isPrivateBrowsingSession else { return "" }
        let value = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.count <= 160 ? value : ""
    }

    private var panel: some View {
        let query = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSearch: Bool = if case .search? = BrowserNavigationResolver.classify(query) { true } else { false }
        let picker = isSearch && input.text != dismissedText ? platformPicker : nil
        let terms = (query.isEmpty && showsHistoryWhenEmpty) || (isSearch && input.text != dismissedText)
            ? SearchAutocompleteView.Item.results(query: query, history: history,
                suggestions: input.suggestions, limit: picker == nil ? 6 : history.count + input.suggestions.count)
            : []
        let local = results?.query == query && !lookupQuery.isEmpty && input.text != dismissedText
            ? results?.entries.map(SearchAutocompleteView.Item.init) ?? [] : []
        let uniqueTerms = terms.filter { item in
            !local.contains { $0.destination?.address == item.term || $0.term == item.term }
        }
        let items = Array((local + uniqueTerms).prefix(picker == nil ? 6 : local.count + uniqueTerms.count))
        let gap: CGFloat = 8
        let above = searchFrame.minY - gap
        let below = viewportHeight - searchFrame.maxY - gap
        let minimumHeight = picker == nil
            ? SearchAutocompleteView.rowHeight * (query.isEmpty ? 2 : 1)
            : BrowserPlatformPanel.InlineLayout.headerHeight + 24
        let opensAbove = prefersAbove ? above >= minimumHeight || above >= below
                                      : below < minimumHeight && above > below
        let availableHeight = opensAbove ? above : below
        return Group {
            if picker != nil || !items.isEmpty, availableHeight >= minimumHeight {
                Group {
                    if let picker {
                        platformPanel(picker, items: items, query: query, availableHeight: availableHeight, fieldBelow: opensAbove)
                    } else {
                        ViewThatFits(in: .vertical) {
                            suggestions(items, query: query, fieldBelow: opensAbove).fixedSize(horizontal: false, vertical: true)
                            ScrollView { suggestions(items, query: query, fieldBelow: opensAbove) }
                                .scrollDismissesKeyboard(.never)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("home.search.suggestions")
                    }
                }
                .preservesKeyboardFocusOnTap()
                .frame(width: searchFrame.width, height: availableHeight, alignment: opensAbove ? .bottom : .top)
                .position(x: searchFrame.midX, y: opensAbove ? above / 2 : viewportHeight - below / 2)
            }
        }
    }

    private func platformPanel(_ picker: BrowserPlatformPickerContext, items: [SearchAutocompleteView.Item],
                               query: String, availableHeight: CGFloat, fieldBelow: Bool) -> some View {
        let recent = items.first(where: \.isHistory)
        let suggested = items.first { !$0.isHistory }
        let featured = if let recent, let suggested { [recent, suggested] } else { Array(items.prefix(2)) }
        let layout = HomeQuickSearchLayout(width: searchFrame.width, height: availableHeight,
            rowHeight: platformRowHeight, rowLimit: rowLimit, itemCount: featured.count,
            allowsColumns: !dynamicTypeSize.isAccessibilitySize,
            collapsed: suggestionsCollapsed && !voiceOver)
        let matches = Array(featured.prefix(layout.matchCount))
        let inline = BrowserPlatformPanel.InlineLayout(width: searchFrame.width, gridHeight: layout.gridHeight,
            rowHeight: platformRowHeight, onSwipe: matches.isEmpty || voiceOver ? nil : handlePlatformSwipe)
        return VStack(spacing: 0) {
            BrowserPlatformPanel(context: picker, inline: inline, onSelect: picker.onSelect,
                onManage: { picker.onManage?() }, onClose: { dismissedText = input.text })
                .scrollDismissesKeyboard(.never)
                .accessibilityIdentifier("home.quick-search.platforms")
            if !matches.isEmpty {
                Divider().padding(.horizontal, 12)
                Group {
                    if layout.isCollapsed {
                        Button { handlePlatformSwipe(.down) } label: {
                            Capsule().fill(.secondary.opacity(0.55))
                                .frame(width: 36, height: 4)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(LanguageManager.shared.localizedString("show_more"))
                        .accessibilityIdentifier("home.quick-search.expand")
                    } else {
                        quickSearchMatches(matches, query: query, sideBySide: layout.sideBySide, fieldBelow: fieldBelow)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("home.quick-search.suggestions")
                    }
                }
                .frame(height: layout.footerHeight)
                .clipped()
                .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { value in
                    let delta = value.translation
                    guard abs(delta.height) > abs(delta.width) else { return }
                    handlePlatformSwipe(delta.height < 0 ? .up : .down)
                })
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .environment(\.colorScheme, darkVariant ? .dark : .light)
    }

    private func handlePlatformSwipe(_ direction: ScrollEdgeSwipeDirection) {
        let collapse = direction == .up
        guard !voiceOver, collapse != suggestionsCollapsed else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            suggestionsCollapsed = collapse
        }
    }

    @ViewBuilder private func quickSearchMatches(_ matches: [SearchAutocompleteView.Item], query: String,
                                                  sideBySide: Bool, fieldBelow: Bool) -> some View {
        if sideBySide {
            HStack(spacing: 0) {
                ForEach(matches) { match in
                    if match.id != matches.first?.id { Divider().padding(.vertical, 10) }
                    SearchAutocompleteView(items: [match], query: query, darkVariant: darkVariant,
                        embedded: true, fieldBelow: fieldBelow, onSelect: onSuggestionFill, onDelete: onDelete, openDestination: openDestination)
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            SearchAutocompleteView(items: matches, query: query, darkVariant: darkVariant,
                embedded: true, fieldBelow: fieldBelow, onSelect: onSuggestionFill, onDelete: onDelete, openDestination: openDestination)
        }
    }

    private func suggestions(_ items: [SearchAutocompleteView.Item], query: String, fieldBelow: Bool) -> some View {
        SearchAutocompleteView(items: items, query: query, darkVariant: darkVariant, fieldBelow: fieldBelow,
            onSelect: platformPicker == nil || query.isEmpty ? onSuggestionSelect : onSuggestionFill,
            onFill: onSuggestionFill, onDelete: onDelete, onClear: onClear, openDestination: openDestination)
    }
}

struct HomeQuickSearchLayout {
    // Only a full-width row attached above a docked keyboard can replace the
    // predicted frame. Ignore transition frames and off-window accessories.
    static func dockedKeyboard(in window: CGRect, accessory: CGRect) -> CGRect? {
        guard !window.isEmpty, !accessory.isEmpty,
              abs(accessory.minX - window.minX) <= 1, abs(accessory.maxX - window.maxX) <= 1,
              accessory.minY > window.minY, accessory.maxY <= window.maxY else { return nil }
        return CGRect(x: window.minX, y: accessory.minY, width: window.width, height: window.maxY - accessory.minY)
    }

    // Size the field and its overlay in the same space. A floating keyboard
    // off to one side should not displace the centered search column.
    static func visibleArea(in size: CGSize, avoiding keyboard: CGRect) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        guard !keyboard.isEmpty else { return bounds }
        // During keyboard presentation SwiftUI may still propose the full
        // height. Clip to the final top edge once, never subtract it twice.
        if keyboard.minX <= 1, keyboard.maxX >= bounds.maxX - 1, keyboard.maxY >= bounds.maxY - 1 {
            return CGRect(origin: .zero, size: CGSize(width: size.width, height: min(size.height, max(0, keyboard.minY))))
        }
        let margin: CGFloat = keyboard.width < size.width - 1 ? 8 : 0
        let obstacle = keyboard.insetBy(dx: -margin, dy: -margin).intersection(bounds)
        guard !obstacle.isEmpty, obstacle.maxX > bounds.midX - 300, obstacle.minX < bounds.midX + 300 else {
            return bounds
        }
        let top = obstacle.minY
        let bottom = bounds.height - obstacle.maxY
        guard max(top, bottom) >= 120 else { return bounds }
        return CGRect(x: 0, y: top >= bottom ? 0 : obstacle.maxY, width: size.width, height: max(top, bottom))
    }

    let gridHeight: CGFloat
    let matchCount: Int
    let sideBySide: Bool
    let isCollapsed: Bool
    let footerHeight: CGFloat

    init(width: CGFloat, height: CGFloat, rowHeight: CGFloat, rowLimit: Int, itemCount: Int,
         allowsColumns: Bool, collapsed: Bool) {
        let space = max(0, height - BrowserPlatformPanel.InlineLayout.headerHeight)
        let stride = rowHeight + BrowserPlatformPanel.InlineLayout.rowSpacing
        let row = SearchAutocompleteView.rowHeight + 1
        // Keep at least one full platform row. On wide keyboards two
        // suggestions fit in one line without shrinking the tap targets.
        let rows = min(itemCount, 2, Int(max(0, space - stride) / row))
        sideBySide = rows > 0 && itemCount > 1 && allowsColumns && width >= 480
        matchCount = sideBySide ? 2 : rows
        let reserved = CGFloat(sideBySide ? 1 : rows) * row
        isCollapsed = collapsed && matchCount > 0
        let footer = isCollapsed ? 24 : reserved
        footerHeight = max(0, footer - 1)
        // Hand the released space to the grid even when it was already
        // at the row limit. The panel stays anchored to the search field.
        gridHeight = min(space - footer, CGFloat(rowLimit) * stride + reserved - footer)
    }
}

struct HomeSearchBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

struct HomeToolbarContentBounds: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }

    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

enum HomeKeyboardPhase {
    case hidden, visible, hiding

    var occupiesLayout: Bool { self == .visible }
}

enum HomeLandingSpacing {
    static let toolbarSideInset: CGFloat = 16
    static let contentInset: CGFloat = 28
    static let bottomToolbarTopInset: CGFloat = 8
    static let bottomToolbarLift: CGFloat = 10
    static let searchAboveToolbarInset: CGFloat = 4
    static let toolbarSafeInset: CGFloat = 12
    static let recentSearchInset: CGFloat = 12
    static let bookmarkSpacing: CGFloat = 16
    static let bookmarkTileWidth = QuickLinkAppearance().tileWidth

    static func toolbarSafeAreaExtension(_ safeArea: CGFloat) -> CGFloat {
        max(0, safeArea - toolbarSafeInset)
    }

    static func detailsGap(for sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        sizeClass == .compact ? 12 : 16
    }

    static func searchOffsetRatio(atBottom: Bool, keyboardVisible: Bool = false) -> CGFloat {
        atBottom || keyboardVisible ? -0.5 : 0.5
    }

    static func headingGap(for sizeClass: UserInterfaceSizeClass?, showsSubtitle: Bool) -> CGFloat {
        if showsSubtitle { return sizeClass == .compact ? 12 : 24 }
        return sizeClass == .compact ? 8 : 12
    }
}

/// Keep the fetch out of the browser, settings and homes without a bookmark row.
private struct HomeBookmarks<Content: View>: View {
    @FetchRequest private var bookmarks: FetchedResults<BookmarkRecord>
    let content: (FetchedResults<BookmarkRecord>) -> Content

    init(quickLinks: Bool, @ViewBuilder content: @escaping (FetchedResults<BookmarkRecord>) -> Content) {
        _bookmarks = FetchRequest(fetchRequest: quickLinks
            ? BookmarkService.quickLinkRequest(pinnedOnly: true) : BookmarkService.displayRequest(batchSize: 10))
        self.content = content
    }

    var body: some View { content(bookmarks) }
}

struct HomeQuickLinkLayout<Items: View>: View {
    let wraps: Bool
    var tileWidth = HomeLandingSpacing.bookmarkTileWidth
    @ViewBuilder let items: () -> Items

    var body: some View {
        Group {
            if wraps {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth),
                                             spacing: HomeLandingSpacing.bookmarkSpacing, alignment: .top)],
                          alignment: .leading, spacing: HomeLandingSpacing.bookmarkSpacing) {
                    items()
                }
                .padding(.horizontal, HomeLandingSpacing.contentInset)
            } else {
                // Give the selection room inside the scroll view's clip without
                // shifting the row or letting offscreen links bleed sideways.
                let clearance = HomeLandingSpacing.bookmarkSpacing / 2
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: HomeLandingSpacing.bookmarkSpacing) {
                        items()
                    }
                    .padding(.horizontal, HomeLandingSpacing.contentInset)
                    .padding(.vertical, clearance)
                }
                .padding(.vertical, -clearance)
            }
        }
    }
}

struct HomeWallpaperText: ViewModifier {
    enum Role { case title, subtitle, caption }
    let darkInk: Bool
    let overPhoto: Bool
    let role: Role

    private var opacity: Double {
        switch role {
        case .title: 1
        case .subtitle: overPhoto ? 0.96 : 0.8
        case .caption: overPhoto ? 0.98 : (darkInk ? 0.7 : 0.6)
        }
    }

    func body(content: Content) -> some View {
        let shade = overPhoto ? (darkInk ? Color.white.opacity(0.60) : .black.opacity(0.68)) : .clear
        content
            .foregroundStyle((darkInk ? Color(hex: "2E2A47") : .white).opacity(opacity))
            .shadow(color: shade, radius: role == .title ? 2.5 : 1.25, y: 0.75)
            .shadow(color: role == .title ? .black.opacity(darkInk ? 0.05 : 0.2) : .clear, radius: 4, y: 2)
    }
}

struct HomeBookmarkTile<Icon: View>: View {
    let title: String
    let lightWallpaper: Bool
    var overPhoto = false
    var appearance = QuickLinkAppearance()
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        VStack(spacing: 6) {
            icon()
            if appearance.showsNames {
                Text(title)
                    .font(.system(size: 9))
                    .modifier(HomeWallpaperText(darkInk: lightWallpaper, overPhoto: overPhoto, role: .caption))
                    .lineLimit(1)
            }
        }
        .frame(width: appearance.tileWidth)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Anchor the field itself, so branding and the number of rows below it cannot
/// move the search target. Short windows still get a scrollable content height.
struct SearchLandingLayout: Layout {
    var viewportHeight: CGFloat
    var headingGap: CGFloat
    var detailsGap: CGFloat
    var searchOffsetRatio: CGFloat = 0
    var searchAtBottom = false
    var centeredDetailsBottomInset: CGFloat?

    private func metrics(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (width: CGFloat, sizes: [CGSize], tops: [CGFloat], height: CGFloat) {
        let width = proposal.width ?? 656
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        // Conditional details can resolve to an empty SwiftUI subview.
        guard sizes.count == 3 else {
            var bottom: CGFloat = 0
            let tops = sizes.map { size in
                let top = bottom
                bottom += size.height
                return top
            }
            return (width, sizes, tops, max(viewportHeight, bottom))
        }
        let preferredCenter = viewportHeight / 2 + sizes[1].height * searchOffsetRatio
        let maxCenter = centeredDetailsBottomInset.map { inset in
            sizes[2].height > 0 ? viewportHeight - inset - detailsGap - sizes[2].height - sizes[1].height / 2 : preferredCenter
        } ?? preferredCenter
        let minimumCenter = sizes[0].height + headingGap + sizes[1].height / 2
        let center = max(min(preferredCenter, maxCenter), minimumCenter)
        let headingTop = center - sizes[1].height / 2 - headingGap - sizes[0].height
        if searchAtBottom {
            let detailsHeight = sizes[2].height
            let belowHeading = detailsHeight > 0 ? detailsHeight + detailsGap : 0
            let searchTop = max(viewportHeight - sizes[1].height, sizes[0].height + headingGap + belowHeading)
            let detailsTop = searchTop - belowHeading
            let top = min(headingTop, detailsTop - headingGap - sizes[0].height)
            return (width, sizes, [top, searchTop, detailsTop], searchTop + sizes[1].height)
        }
        let detailsTop = center + sizes[1].height / 2 + detailsGap
        return (width, sizes, [headingTop, center - sizes[1].height / 2, detailsTop], max(viewportHeight, detailsTop + sizes[2].height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let layout = metrics(proposal, subviews)
        return CGSize(width: layout.width, height: layout.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = metrics(ProposedViewSize(width: bounds.width, height: nil), subviews)
        for i in subviews.indices {
            subviews[i].place(at: CGPoint(x: bounds.midX, y: bounds.minY + layout.tops[i]), anchor: .top,
                proposal: ProposedViewSize(width: layout.width, height: layout.sizes[i].height))
        }
    }
}


private struct TabFeedbackBanner: View {
    let notice: TabManager.TabFeedback
    let undo: () -> Void
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var visible = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.closedID == nil ? "arrow.left.arrow.right" : "xmark.square")
                .foregroundStyle(.secondary)
            Text(verbatim: notice.title).lineLimit(1).truncationMode(.tail).font(.subheadline.weight(.medium))
            if notice.closedID != nil {
                Divider().frame(height: 18)
                Button(action: undo) {
                    Label(ToolText.text("manual_ad_undo"), systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold)).fixedSize()
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("tabs.undo")
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 46)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.09)))
        .shadow(color: .black.opacity(0.13), radius: 10, y: 4)
        .frame(maxWidth: 356).padding(.horizontal, 18)
        .opacity(visible ? 1 : 0).offset(y: visible || reduced ? 0 : 8)
        .task {
            withAnimation(.easeOut(duration: 0.15)) { visible = true }
            do {
                try await Task.sleep(for: .seconds(voiceOver ? 8 : notice.closedID == nil ? 1.35 : 4))
                withAnimation(.easeOut(duration: 0.14)) { visible = false }
                try await Task.sleep(for: .milliseconds(150))
                dismiss()
            } catch {}
        }
    }
}
