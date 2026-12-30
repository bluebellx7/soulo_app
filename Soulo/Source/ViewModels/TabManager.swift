import SwiftUI
import WebKit
import Combine

// MARK: - BrowserTab Model

@MainActor
struct BrowserTab: Identifiable, Equatable {
    let id: UUID
    let webViewModel: WebViewModel
    var keyword: String?
    var platform: SearchPlatform?
    /// The main-frame browser tab that initiated this new navigation, if known.
    let navigationOpenerID: UUID?
    /// Search request already current when browser chrome explicitly loaded this tab.
    var browserControlSearchID: UUID?
    var createdAt: Date
    var isAlive: Bool = true
    var isPinned = false
    var suspendedURL: URL?
    var lastAccessedAt = Date()
    var importedAddress: URL?
    var unopenedSource: String?
    var importedSource: String?

    init(id: UUID = UUID(), keyword: String? = nil, platform: SearchPlatform? = nil,
         webViewModel: WebViewModel? = nil, navigationOpenerID: UUID? = nil,
         isPrivate: Bool = UserDefaults.standard.bool(forKey: "is_incognito")) {
        self.id = id
        let webViewModel = webViewModel ?? WebViewModel()
        webViewModel.configureSnapshotPersistence(id: id, isPrivate: isPrivate)
        self.webViewModel = webViewModel
        self.keyword = keyword
        self.platform = platform
        self.navigationOpenerID = navigationOpenerID
        self.createdAt = Date()
    }

    nonisolated static func == (lhs: BrowserTab, rhs: BrowserTab) -> Bool {
        lhs.id == rhs.id
    }

    var displayTitle: String {
        let title = webViewModel.pageTitle
        if !title.isEmpty { return title }
        if let host = webViewModel.currentURL?.host { return host }
        if let kw = keyword, !kw.isEmpty { return kw }
        return LanguageManager.shared.localizedString("tab_new_tab")
    }

    var displayURL: String {
        webViewModel.currentURL?.host ?? ""
    }

    var isEmpty: Bool {
        webViewModel.currentURL == nil && suspendedURL == nil && keyword?.isEmpty != false
    }
}

// MARK: - Recently Closed Tab

struct RecentlyClosedTab: Identifiable {
    let id: UUID
    let title: String
    let url: URL?
    let keyword: String?
    let platform: SearchPlatform?
    let closedAt: Date
    var readingOffset: CGFloat = 0
    var isPinned = false
    var browserIdentity: BrowserIdentity = .automatic
}

// MARK: - Persistence Model

private struct SavedTab: Codable {
    let id: String
    let urlString: String?
    let keyword: String?
    let platformName: String?
    let pageTitle: String?
    let createdAt: Date?
    let lastAccessedAt: Date?
    var interactionState: Data? = nil
    var edgePalette: WebPageEdgePalette?
    var verticalOffset: CGFloat?
    var isPinned: Bool? = nil
    var browserIdentity: BrowserIdentity? = nil
    var importedAddress: URL?
    var unopenedSource: String?
    var importedSource: String?
}

private struct SavedState: Codable {
    let tabs: [SavedTab]
    let activeIndex: Int
    let savedAt: Date?
}

private struct SavedOverviewGroupPreferences: Codable {
    var version = 1
    let names: [String: String]
    let pinnedIDs: [String]
    var collapsedIDs: [String]? = nil
}

// MARK: - TabManager

@MainActor
final class TabManager: ObservableObject {

    private struct TabGroup {
        var tabs: [BrowserTab] = []
        var activeIndex = 0
        var recentTabIDs: [UUID] = []
        var recentlyClosed: [RecentlyClosedTab] = []
        var overviewNames: [String: String] = [:]
        var pinnedOverviewIDs: Set<String> = []
        var collapsedOverviewIDs: Set<String> = []
    }

    // MARK: - Published State

    @Published var tabs: [BrowserTab] = [] {
        didSet { synchronizePersistenceObservers() }
    }
    @Published var activeTabIndex: Int = 0
    @Published var showTabOverview = false
    @Published private(set) var lastTabClosedRevision = 0
    struct TabFeedback: Identifiable {
        let id = UUID()
        let title: String
        let closedID: UUID?
        var index = 0
        var replacement: UUID?
    }
    @Published var tabFeedback: TabFeedback?
    @Published var recentlyClosed: [RecentlyClosedTab] = []
    @Published private(set) var overviewGroupNames: [String: String] = [:]
    @Published private(set) var pinnedOverviewGroupIDs: Set<String> = []
    @Published private(set) var collapsedOverviewGroupIDs: Set<String> = []
    let extensionForegroundNavigation = PassthroughSubject<Void, Never>()

    private weak var findWebView: WKWebView?

    // Desktop mode is a browser preference; individual sites may additionally require it.
    @Published var desktopModeTabs: Set<UUID> = []
    @Published private(set) var prefersDesktopMode = false

    static let maxRecentlyClosed = 10
    /// Retain recent tabs, independent of their position in the tab bar.
    /// Older tabs keep their URL, snapshot and media checkpoint without WebKit.
    static let maxAliveTabs = ProcessInfo.processInfo.physicalMemory >= 4 * 1_024 * 1_024 * 1_024 ? 6 : 4
    private var memoryPressureUntil: ContinuousClock.Instant?
    private var tabSuspensions: [UUID: Task<Void, Never>] = [:]
    private var memoryWarningObserver: AnyCancellable?
    private var desktopModeObserver: AnyCancellable?
    private var extensionConfigurationObserver: AnyCancellable?
    private var extensionRefreshTask: Task<Void, Never>?
    private var recentTabIDs: [UUID] = []
    private var saveTask: Task<Void, Never>?
    private var backgroundObserver: AnyCancellable?
    private var persistenceObservers: [UUID: AnyCancellable] = [:]

    private let storageKey: String
    private var lastVisibleScreenStorageKey: String { "\(storageKey).last_visible_screen" }
    private let desktopModeStorageKey: String
    private let overviewGroupPreferencesStorageKey: String
    @Published private(set) var isPrivateBrowsingSession = false
    private var inactiveGroup = TabGroup()

    // MARK: - Init

    init(storageKey: String = "soulo_saved_tabs") {
        self.storageKey = storageKey
        overviewGroupPreferencesStorageKey = "\(storageKey).overview_groups"
        desktopModeStorageKey = storageKey.hasPrefix("soulo_saved_tabs")
            ? "soulo_desktop_mode"
            : "\(storageKey).desktop_mode"
        prefersDesktopMode = UserDefaults.standard.bool(forKey: desktopModeStorageKey)
        if storageKey != "soulo_saved_tabs",
           UserDefaults.standard.data(forKey: storageKey) == nil,
           let legacy = UserDefaults.standard.data(forKey: "soulo_saved_tabs") {
            UserDefaults.standard.set(legacy, forKey: storageKey)
            UserDefaults.standard.removeObject(forKey: "soulo_saved_tabs")
        }
        memoryWarningObserver = NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.releaseInactiveTabsForMemoryPressure() }
            }
        desktopModeObserver = NotificationCenter.default.publisher(for: .souloDesktopModeChanged)
            .sink { [weak self] _ in
                Task { @MainActor in self?.synchronizeDesktopMode() }
            }
        extensionConfigurationObserver = NotificationCenter.default.publisher(for: .browserExtensionsChanged)
            .sink { [weak self] notification in
                let refresh = notification.extensionRuntimeRefresh
                MainActor.assumeIsolated { self?.scheduleExtensionRuntimeRefresh(refresh) }
            }
        backgroundObserver = NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    LocalHTMLPreview.discardPrepared()
                    self?.activeWebViewModel?.takeSnapshot()
                    self?.saveToDisk()
                }
            }
        restoreOverviewGroupPreferences()
        restoreFromDisk()
        if synchronizePrivacyMode() { return }
        if tabs.isEmpty {
            createTab()
        }
        manageTabLifecycles(recordAccess: true)
    }

    // MARK: - Computed

    var activeTab: BrowserTab? {
        guard tabs.indices.contains(activeTabIndex) else { return nil }
        return tabs[activeTabIndex]
    }

    var activeWebViewModel: WebViewModel? {
        activeTab?.webViewModel
    }

    var tabCount: Int { tabs.count }

    func togglePin(for id: UUID) {
        guard !isPrivateBrowsingSession, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].isPinned.toggle()
        scheduleSaveToDisk()
    }

    /// Overview order is independent of the tab strip and never activates WebKit.
    var tabsForOverview: [BrowserTab] {
        let activeID = activeTab?.id
        return tabs.enumerated().sorted { lhs, rhs in
            if lhs.element.id == activeID { return rhs.element.id != activeID }
            if rhs.element.id == activeID { return false }
            if lhs.element.lastAccessedAt != rhs.element.lastAccessedAt {
                return lhs.element.lastAccessedAt > rhs.element.lastAccessedAt
            }
            if lhs.element.createdAt != rhs.element.createdAt { return lhs.element.createdAt > rhs.element.createdAt }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    var isDesktopMode: Bool {
        activeWebViewModel?.isDesktopModeEnabled ?? prefersDesktopMode
    }

    // MARK: - Site Group Preferences

    /// These preferences decorate existing site groups only. They do not create
    /// groups, move tabs, alter recent visits or instantiate webpage runtimes.
    func renameOverviewGroup(_ id: String, to name: String) {
        synchronizePrivacyMode()
        guard TabOverviewDomainGroup.make(from: tabs).contains(where: { $0.id == id }) else { return }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = trimmed.isEmpty ? nil : trimmed
        guard overviewGroupNames[id] != replacement else { return }
        overviewGroupNames[id] = replacement
        persistOverviewGroupPreferences()
    }

    func togglePinnedOverviewGroup(_ id: String) {
        synchronizePrivacyMode()
        guard TabOverviewDomainGroup.make(from: tabs).contains(where: { $0.id == id }) else { return }
        if !pinnedOverviewGroupIDs.insert(id).inserted { pinnedOverviewGroupIDs.remove(id) }
        persistOverviewGroupPreferences()
    }

    func toggleCollapsedOverviewGroup(_ id: String) {
        synchronizePrivacyMode()
        guard TabOverviewDomainGroup.make(from: tabs).contains(where: { $0.id == id }) else { return }
        if !collapsedOverviewGroupIDs.insert(id).inserted { collapsedOverviewGroupIDs.remove(id) }
        persistOverviewGroupPreferences()
    }

    private func restoreOverviewGroupPreferences() {
        overviewGroupNames = [:]
        pinnedOverviewGroupIDs = []
        collapsedOverviewGroupIDs = []
        guard let data = UserDefaults.standard.data(forKey: overviewGroupPreferencesStorageKey),
              let saved = try? JSONDecoder().decode(SavedOverviewGroupPreferences.self, from: data),
              saved.version == 1 else { return }
        overviewGroupNames = saved.names.reduce(into: [:]) { names, entry in
            let name = String(entry.value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { names[entry.key] = name }
        }
        pinnedOverviewGroupIDs = Set(saved.pinnedIDs)
        collapsedOverviewGroupIDs = Set(saved.collapsedIDs ?? [])
    }

    private func persistOverviewGroupPreferences() {
        // The shared mode can change in another window before this window has
        // reconciled its tabs. Never let that transition write private choices.
        guard !isPrivateBrowsingSession, !UserDefaults.standard.bool(forKey: "is_incognito") else { return }
        let saved = SavedOverviewGroupPreferences(names: overviewGroupNames,
            pinnedIDs: pinnedOverviewGroupIDs.sorted(), collapsedIDs: collapsedOverviewGroupIDs.sorted())
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: overviewGroupPreferencesStorageKey)
        }
    }

    // MARK: - Snapshots

    func refreshSnapshotsForSwitcher() {
        // Background pages retain their last snapshot; no simultaneous WebKit
        // captures across every warm tab when opening the switcher.
        activeWebViewModel?.refreshOverviewSnapshot(afterScreenUpdates: true)
        scheduleSaveToDisk()
    }

    // MARK: - Tab Creation

    @discardableResult
    func moveTab(_ id: UUID, to destination: TabManager) -> Bool {
        guard destination !== self else { return false }
        synchronizePrivacyMode(); destination.synchronizePrivacyMode()
        guard let index = tabs.firstIndex(where: { $0.id == id }),
              !destination.tabs.contains(where: { $0.id == id }) else { return false }
        let tab = tabs[index]
        let desktop = desktopModeTabs.contains(id)
        if findWebView === tab.webViewModel.webView { dismissFindInPage() }
        tabSuspensions.removeValue(forKey: id)?.cancel()
        // Do not call closeTab: it destroys the runtime, snapshot and history.
        tabs.remove(at: index)
        desktopModeTabs.remove(id); recentTabIDs.removeAll { $0 == id }
        if tabs.isEmpty { createTab() }
        else { activeTabIndex = min(activeTabIndex - (index < activeTabIndex ? 1 : 0), tabs.count - 1) }
        if destination.tabs.count == 1, let blank = destination.tabs.first,
           blank.webViewModel.webView == nil, blank.webViewModel.currentURL == nil,
           blank.suspendedURL == nil, blank.keyword?.isEmpty != false {
            destination.tabs.removeAll()
            destination.desktopModeTabs.remove(blank.id)
            destination.recentTabIDs.removeAll { $0 == blank.id }
        }
        destination.tabs.append(tab)
        if desktop { destination.desktopModeTabs.insert(id) }
        destination.activeTabIndex = destination.tabs.count - 1
        manageTabLifecycles(); destination.manageTabLifecycles()
        saveToDisk(); destination.saveToDisk()
        return true
    }

    /// Home begins a separate browsing task unless the active tab is still empty.
    func prepareTabForHomeSearch() -> BrowserTab? {
        if let tab = activeTab, tab.isEmpty { return tab }
        return createTab()
    }

    @discardableResult
    func openNewTab(extensionService: BrowserExtensionService? = nil) -> BrowserTab {
        if UserDefaults.standard.bool(forKey: BrowserInitialPreferences.newTabsUseHomeKey)
            || CustomizationLibrary.shared.layouts[.newTab] != nil { return createTab() }
        let service = extensionService ?? BrowserExtensionService.existingShared
        return createTab(url: service?.preferredNewTabURL())
    }

    @discardableResult
    func createTab(url: URL? = nil, keyword: String? = nil, platform: SearchPlatform? = nil,
                   switchTo: Bool = true, webViewModel: WebViewModel? = nil, navigationOpenerID: UUID? = nil) -> BrowserTab {
        let sourceID = activeTab?.id
        var tab = BrowserTab(keyword: keyword, platform: platform, webViewModel: webViewModel,
                             navigationOpenerID: navigationOpenerID, isPrivate: isPrivateBrowsingSession)
        if url?.scheme?.lowercased() == "webkit-extension", let sourceID {
            tab.webViewModel.returnToSourceTab = { [weak self] in
                guard let self, self.tabs.contains(where: { $0.id == sourceID }) else { return false }
                self.switchToTab(id: sourceID)
                return true
            }
        }
        if switchTo {
            activeWebViewModel?.takeSnapshot()
            dismissFindInPage()
        }
        tab.webViewModel.setDesktopModeEnabled(prefersDesktopMode)
        if !switchTo {
            tab.lastAccessedAt = .distantPast
            tab.isAlive = false
        }
        tabs.append(tab)

        if switchTo {
            activeTabIndex = tabs.count - 1
        }
        manageTabLifecycles(recordAccess: switchTo)

        if let url = url {
            tab.webViewModel.loadURL(url)
        }

        scheduleSaveToDisk()
        return tab
    }

    /// Append once so a large folder doesn't re-run tab lifecycle and persistence
    /// work for each link. WebKit is attached only when a tab is selected.
    func appendBackgroundBookmarks(_ links: ArraySlice<(title: String, url: URL)>, searchID: UUID) {
        guard !links.isEmpty else { return }
        // Equal timestamps keep this batch together in the overview, whose
        // tie-breaker is the original tab order.
        let openedAt = Date()
        let pending = links.map { link in
            var tab = BrowserTab(isPrivate: isPrivateBrowsingSession)
            tab.isAlive = false
            tab.createdAt = openedAt
            tab.lastAccessedAt = openedAt
            tab.browserControlSearchID = searchID
            tab.webViewModel.mediaSession.setActive(false)
            tab.webViewModel.setDesktopModeEnabled(prefersDesktopMode)
            tab.webViewModel.updateTitle(link.title)
            tab.webViewModel.loadURL(link.url)
            return tab
        }
        tabs.append(contentsOf: pending)
        scheduleSaveToDisk()
    }

    /// Extension documents use an origin-bound WebKit configuration and may
    /// own an active download/merge. Keep that document alive when browser
    /// chrome requests a platform search instead of loading the web in it.
    func prepareTabForPlatformNavigation(keyword: String, platform: SearchPlatform) -> BrowserTab? {
        guard let tab = activeTab else { return nil }
        guard Self.ownsExtensionDocument(tab.webViewModel) else { return tab }
        return createTab(keyword: keyword, platform: platform)
    }

    private static func ownsExtensionDocument(_ model: WebViewModel) -> Bool {
        // The address can change during provisional navigation. Check the
        // live view as well so an extension's download page stays mounted.
        model.currentURL?.scheme?.lowercased() == "webkit-extension"
            || model.webView?.url?.scheme?.lowercased() == "webkit-extension"
    }

    /// Extension pages use an origin-bound WebKit configuration. Links chosen
    /// in browser settings must open in an ordinary tab, leaving any extension
    /// download or merge document mounted in its original tab.
    @discardableResult
    func openURLFromBrowserControls(_ url: URL, searchID: UUID? = nil, inNewTab: Bool = false,
                                    cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy) -> BrowserTab? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let tab: BrowserTab
        if !inNewTab, let active = activeTab, !Self.ownsExtensionDocument(active.webViewModel) {
            tab = active
        } else {
            tab = createTab()
        }
        if let index = tabs.firstIndex(where: { $0.id == tab.id }) {
            tabs[index].keyword = nil
            tabs[index].platform = nil
            tabs[index].browserControlSearchID = searchID
        }
        tab.webViewModel.loadURL(url, cachePolicy: cachePolicy)
        scheduleSaveToDisk()
        return tab
    }

    /// Cancel the held navigation and open its address in a separate tab.
    @discardableResult
    func openDomainNavigationInNewTab(from source: WebViewModel, confirmationID: UUID) -> Bool {
        guard let confirmation = source.domainNavigationConfirmation,
              confirmation.id == confirmationID else { return false }
        let request = confirmation.requestForNewTab
        source.resolveDomainNavigationConfirmation(id: confirmationID, allowed: false)
        createTab().webViewModel.loadRequest(request)
        return true
    }

    // MARK: - Tab Closing

    func closeTab(at index: Int, animated: Bool = true, nextActiveTabID: UUID? = nil,
                  userInitiated: Bool = true, offersUndo: Bool = false) {
        guard tabs.indices.contains(index) else { return }
        let wasActive = index == activeTabIndex
        if wasActive { dismissFindInPage() }
        let tab = tabs[index]
        let replacingLast = tabs.count == 1
        if userInitiated || !tab.isEmpty {
            rememberClosedTabs([tab], userInitiated: userInitiated)
        }
        tabSuspensions.removeValue(forKey: tab.id)?.cancel()
        tab.webViewModel.releaseWebViewRuntime()
        UserScriptTabStore.shared.remove(tabID: tab.webViewModel.userScriptTabID)
        tab.webViewModel.tabPage.close()
        tab.webViewModel.deletePersistedSnapshot()

        desktopModeTabs.remove(tab.id)
        recentTabIDs.removeAll { $0 == tab.id }
        tabs.remove(at: index)

        if tabs.isEmpty {
            replaceLastClosedTabAndReturnHome()
        } else if wasActive, let nextActiveTabID,
                  let nextIndex = tabs.firstIndex(where: { $0.id == nextActiveTabID }) {
            activeTabIndex = nextIndex
        } else if activeTabIndex >= tabs.count {
            activeTabIndex = tabs.count - 1
        } else if activeTabIndex > index {
            activeTabIndex -= 1
        }

        manageTabLifecycles(recordAccess: wasActive)
        scheduleSaveToDisk()
        if offersUndo, userInitiated, !isPrivateBrowsingSession, !tab.isEmpty, recentlyClosed.first?.id == tab.id {
            tabFeedback = TabFeedback(title: tab.displayTitle, closedID: tab.id, index: index,
                                      replacement: replacingLast ? activeTab?.id : nil)
        } else if userInitiated, tabFeedback != nil {
            tabFeedback = nil
        }
    }

    func closeTab(id: UUID, userInitiated: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        closeTab(at: index, userInitiated: userInitiated)
    }

    /// Close an identity snapshot in one pass without activating intermediate tabs.
    func closeTabs(ids: Set<UUID>, userInitiated: Bool = true) {
        let closing = tabs.filter { ids.contains($0.id) }
        guard !closing.isEmpty else { return }
        let closingIDs = Set(closing.map(\.id))
        let currentID = activeTab?.id
        let closesCurrent = currentID.map(closingIDs.contains) ?? false
        let nextID = closesCurrent
            ? tabsForOverview.first(where: { !closingIDs.contains($0.id) })?.id
            : currentID
        if closesCurrent { dismissFindInPage() }

        rememberClosedTabs(tabsForOverview.filter { closingIDs.contains($0.id) }, userInitiated: userInitiated)
        for tab in closing {
            tabSuspensions.removeValue(forKey: tab.id)?.cancel()
            tab.webViewModel.releaseWebViewRuntime()
            UserScriptTabStore.shared.remove(tabID: tab.webViewModel.userScriptTabID)
            tab.webViewModel.tabPage.close()
            tab.webViewModel.deletePersistedSnapshot()
        }
        desktopModeTabs.subtract(closingIDs)
        recentTabIDs.removeAll { closingIDs.contains($0) }
        tabs.removeAll { closingIDs.contains($0.id) }
        if tabs.isEmpty {
            replaceLastClosedTabAndReturnHome()
            return
        }
        activeTabIndex = nextID.flatMap { id in tabs.firstIndex { $0.id == id } }
            ?? max(0, min(activeTabIndex, tabs.count - 1))
        manageTabLifecycles(recordAccess: closesCurrent)
        scheduleSaveToDisk()
    }

    // A menu registration can offer this command, but only the native toolbar
    // can request confirmation. Neither tab identifiers nor a close API enter JS.
    struct ScriptCloseRequest: Identifiable {
        let id = UUID()
        let command: UserScriptMenuCommand
        let source: UUID
        let page: Int
        let ids: Set<UUID>
        let syncs: Bool
    }

    func scriptCloseRequest(for command: UserScriptMenuCommand, from source: WebViewModel) -> ScriptCloseRequest? {
        guard command.action == .closeNormalTabs, !isPrivateBrowsingSession,
              !UserDefaults.standard.bool(forKey: AppConstants.StorageKeys.isIncognito),
              let tab = activeTab, tab.webViewModel === source,
              source.isRegisteredScriptCommand(command) else { return nil }
        return ScriptCloseRequest(command: command, source: tab.id, page: source.pageRevision,
                                  ids: Set(tabs.map(\.id)), syncs: syncsTabClosures)
    }

    func confirmScriptClose(_ request: ScriptCloseRequest, from source: WebViewModel) {
        guard let current = scriptCloseRequest(for: request.command, from: source),
              current.source == request.source, current.page == request.page,
              current.syncs == request.syncs else { return }
        closeTabs(ids: request.ids)
    }

    func closeAllTabs(userInitiated: Bool = true) {
        dismissFindInPage()
        rememberClosedTabs(Array(tabs.reversed()), userInitiated: userInitiated)
        discardTabs(tabs)
        clearActiveTabGroup()
        replaceLastClosedTabAndReturnHome()
    }

    /// Keep both groups in memory while exposing only the selected group's tabs.
    @discardableResult
    func synchronizePrivacyMode() -> Bool {
        let isPrivate = UserDefaults.standard.bool(forKey: "is_incognito")
        guard isPrivate != isPrivateBrowsingSession else { return false }
        tabFeedback = nil
        LocalHTMLPreview.discardPrepared()
        if !isPrivateBrowsingSession, !tabs.isEmpty { saveToDisk() }
        dismissFindInPage()

        var outgoing = tabs
        for index in outgoing.indices {
            let tab = outgoing[index]
            let model = tab.webViewModel
            model.mediaSession.setActive(false)
            tabSuspensions.removeValue(forKey: tab.id)?.cancel()
            // Keep one warm page in the other group so switching back keeps
            // the current document, including forms and scroll position.
            if index == activeTabIndex { continue }
            releaseInactiveGroupTab(&outgoing[index])
        }
        let incoming = inactiveGroup
        inactiveGroup = TabGroup(tabs: outgoing, activeIndex: activeTabIndex, recentTabIDs: recentTabIDs,
            recentlyClosed: recentlyClosed, overviewNames: overviewGroupNames,
            pinnedOverviewIDs: pinnedOverviewGroupIDs, collapsedOverviewIDs: collapsedOverviewGroupIDs)
        isPrivateBrowsingSession = isPrivate
        tabs = incoming.tabs
        activeTabIndex = incoming.activeIndex
        recentTabIDs = incoming.recentTabIDs
        recentlyClosed = incoming.recentlyClosed
        overviewGroupNames = incoming.overviewNames
        pinnedOverviewGroupIDs = incoming.pinnedOverviewIDs
        collapsedOverviewGroupIDs = incoming.collapsedOverviewIDs
        desktopModeTabs = Set(tabs.filter { $0.webViewModel.isDesktopModeEnabled }.map(\.id))
        if tabs.isEmpty { createTab() }
        else { manageTabLifecycles(recordAccess: true) }
        return true
    }

    func resetTabsForPrivacy() {
        dismissFindInPage()
        discardTabs(tabs)
        discardTabs(inactiveGroup.tabs)
        inactiveGroup = TabGroup()
        clearActiveTabGroup()
        tabFeedback = nil
        recentlyClosed.removeAll()
        isPrivateBrowsingSession = UserDefaults.standard.bool(forKey: "is_incognito")
        restoreOverviewGroupPreferences()
        if isPrivateBrowsingSession {
            inactiveGroup.overviewNames = overviewGroupNames
            inactiveGroup.pinnedOverviewIDs = pinnedOverviewGroupIDs
            inactiveGroup.collapsedOverviewIDs = collapsedOverviewGroupIDs
            overviewGroupNames = [:]
            pinnedOverviewGroupIDs = []
            collapsedOverviewGroupIDs = []
        }
        WebViewModel.deleteAllPersistedSnapshots()
        UserDefaults.standard.removeObject(forKey: storageKey)
        UserDefaults.standard.removeObject(forKey: lastVisibleScreenStorageKey)
        createTab()
    }

    private func discardTabs(_ tabs: [BrowserTab]) {
        for tab in tabs {
            tabSuspensions.removeValue(forKey: tab.id)?.cancel()
            tab.webViewModel.mediaSession.setActive(false)
            tab.webViewModel.releaseWebViewRuntime()
            UserScriptTabStore.shared.remove(tabID: tab.webViewModel.userScriptTabID)
            tab.webViewModel.tabPage.close()
            tab.webViewModel.deletePersistedSnapshot()
        }
    }

    private func clearActiveTabGroup() {
        desktopModeTabs.removeAll()
        recentTabIDs.removeAll()
        tabs.removeAll()
        activeTabIndex = 0
    }

    private func rememberClosedTabs(_ closing: [BrowserTab], userInitiated: Bool = true) {
        guard !isPrivateBrowsingSession, !UserDefaults.standard.bool(forKey: "is_incognito") else { return }
        tabFeedback = nil
        if userInitiated { cloudSync?.closedTabs(closing) }
        let closed = closing.map { tab in
            RecentlyClosedTab(id: tab.id, title: tab.displayTitle, url: tab.webViewModel.currentURL ?? tab.suspendedURL,
                keyword: tab.keyword, platform: tab.platform, closedAt: Date(), readingOffset: tab.webViewModel.readingOffset, isPinned: tab.isPinned,
                browserIdentity: tab.webViewModel.browserIdentity)
        }
        recentlyClosed = Array((closed + recentlyClosed).prefix(Self.maxRecentlyClosed))
    }

    private func replaceLastClosedTabAndReturnHome() {
        createTab()
        showTabOverview = false
        lastTabClosedRevision &+= 1
    }

    func closeOtherTabs() {
        guard let current = activeTab else { return }
        let closing = tabs.filter { $0.id != current.id }
        rememberClosedTabs(Array(closing.reversed()))
        discardTabs(closing)
        desktopModeTabs.subtract(closing.map(\.id))
        tabs = [current]
        recentTabIDs = [current.id]
        activeTabIndex = 0
        manageTabLifecycles()
        scheduleSaveToDisk()
    }

    // MARK: - Restore Closed Tab

    func restoreClosedTab(_ closed: RecentlyClosedTab) {
        guard !isPrivateBrowsingSession else { return }
        if tabFeedback?.closedID == closed.id { tabFeedback = nil }
        recentlyClosed.removeAll { $0.id == closed.id }
        let model = WebViewModel()
        model.setBrowserIdentity(closed.browserIdentity)
        let tab = createTab(url: closed.url, keyword: closed.keyword, platform: closed.platform, webViewModel: model)
        if let url = closed.url { model.rememberReadingOffset(closed.readingOffset, for: url) }
        if closed.isPinned { togglePin(for: tab.id) }
    }

    @discardableResult
    func undoTabClosure(_ notice: TabFeedback, searchID: UUID) -> Bool {
        guard !isPrivateBrowsingSession, notice.id == tabFeedback?.id,
              let closed = recentlyClosed.first(where: { $0.id == notice.closedID }) else { return false }
        let removeEmpty = tabs.count == 1 && activeTab?.id == notice.replacement && activeTab?.isEmpty == true
        restoreClosedTab(closed)
        if removeEmpty { closeTab(at: 0, animated: false, userInitiated: false) }
        tabs[activeTabIndex].browserControlSearchID = searchID
        if notice.index < activeTabIndex {
            moveTab(from: IndexSet(integer: activeTabIndex), to: notice.index)
        }
        showTabOverview = false
        return true
    }

    var previousTabID: UUID? {
        let active = activeTab?.id
        return recentTabIDs.first { id in id != active && tabs.contains { $0.id == id } }
            ?? tabs.lazy.filter { $0.id != active && $0.lastAccessedAt > .distantPast }
                .max { $0.lastAccessedAt < $1.lastAccessedAt }?.id
    }

    func switchToPreviousVisit(_ id: UUID) {
        guard id == previousTabID else { return }
        switchToTab(id: id)
        if let tab = activeTab, !isPrivateBrowsingSession {
            tabFeedback = TabFeedback(title: tab.displayTitle, closedID: nil)
        }
    }

    func restoreLastClosedTab() {
        guard let last = recentlyClosed.first else { return }
        restoreClosedTab(last)
    }

    // MARK: - Tab Switching

    func switchToTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        guard index != activeTabIndex else {
            showTabOverview = false
            return
        }
        BrowserStartupTrace.mark("tab_switch_start")
        if showTabOverview {
            activeWebViewModel?.refreshOverviewSnapshot(afterScreenUpdates: false)
        } else {
            activeWebViewModel?.takeSnapshot()
        }
        dismissFindInPage()
        activeWebViewModel?.finishTabSwitch()
        tabs[index].webViewModel.prepareTabSwitch()
        activeTabIndex = index
        showTabOverview = false
        manageTabLifecycles(recordAccess: true)
        scheduleSaveToDisk()
    }

    func switchToTab(id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        switchToTab(at: index)
    }

    func switchToNextTab() {
        let next = (activeTabIndex + 1) % tabs.count
        switchToTab(at: next)
    }

    func switchToPreviousTab() {
        let prev = activeTabIndex > 0 ? activeTabIndex - 1 : tabs.count - 1
        switchToTab(at: prev)
    }

    // MARK: - Tab Reordering

    func moveTab(from source: IndexSet, to destination: Int) {
        guard let currentID = activeTab?.id else { return }
        tabs.move(fromOffsets: source, toOffset: destination)
        if let newIndex = tabs.firstIndex(where: { $0.id == currentID }) {
            activeTabIndex = newIndex
        }
        scheduleSaveToDisk()
    }

    // MARK: - Memory Management

    /// Keep at most one recent background replacement player. Its extension
    /// iframe cannot be reconstructed from the original page's media checkpoint.
    private var retainedExtensionMediaTabID: UUID? {
        tabs.enumerated().filter { index, tab in
            index != activeTabIndex && tab.isAlive && tab.webViewModel.mediaSession.hasLiveExtensionMedia
        }.max { $0.element.lastAccessedAt < $1.element.lastAccessedAt }?.element.id
    }

    private func manageTabLifecycles(recordAccess: Bool = false) {
        guard tabs.indices.contains(activeTabIndex) else { return }
        if recordAccess { tabs[activeTabIndex].lastAccessedAt = Date() }
        let activeID = tabs[activeTabIndex].id
        recentTabIDs.removeAll { $0 == activeID }
        recentTabIDs.insert(activeID, at: 0)
        let hasMemoryPressure = memoryPressureUntil.map { ContinuousClock.now < $0 } ?? false
        let warmLimit = hasMemoryPressure ? 3 : Self.maxAliveTabs
        recentTabIDs = Array(recentTabIDs.prefix(warmLimit))
        let retainedID = retainedExtensionMediaTabID
        let needsReservedSlot = retainedID.map { !recentTabIDs.contains($0) } ?? false
        var warmIDs = Set(recentTabIDs.prefix(warmLimit - (needsReservedSlot ? 1 : 0)))
        if let retainedID { warmIDs.insert(retainedID) }
        let previewRange = max(0, activeTabIndex - 3)...min(tabs.count - 1, activeTabIndex + 3)
        for i in tabs.indices {
            if !previewRange.contains(i) { tabs[i].webViewModel.releaseSnapshotMemory() }
            let model = tabs[i].webViewModel
            model.mediaSession.setActive(i == activeTabIndex)
            if i == activeTabIndex {
                if !tabs[i].isAlive { restoreTabMemory(at: i) }
                model.refreshExtensionRuntimeIfNeeded()
                if recordAccess { model.tabPage.schedule() }
            } else if tabs[i].isAlive, !model.isDownloading, model.activeDownloadCount == 0 {
                let emptyTab = model.currentURL == nil && !model.isLoading && !model.isScriptOpenedWindow
                    && !model.hasPresentedContent && model.errorMessage == nil
                if emptyTab || !warmIDs.contains(tabs[i].id) {
                    suspendTab(at: i, waitForPreview: !emptyTab)
                }
            }
        }
    }

    private func scheduleExtensionRuntimeRefresh(_ refresh: ExtensionRuntimeRefresh) {
        for tab in tabs + inactiveGroup.tabs { tab.webViewModel.invalidateExtensionRuntime(refresh) }
        guard refresh != .deferred, extensionRefreshTask == nil else { return }
        // Rebuild only the visible browser surface. Retained tabs adopt the
        // new document-start configuration when they become active again.
        extensionRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.extensionRefreshTask = nil
            guard let model = self.activeWebViewModel, model.webView?.window != nil else { return }
            model.refreshExtensionRuntimeIfNeeded()
        }
    }

    func releaseInactiveTabsForMemoryPressure() {
        TabPageSession.memoryWarning()
        memoryPressureUntil = ContinuousClock.now.advanced(by: .seconds(60))
        for index in inactiveGroup.tabs.indices {
            releaseInactiveGroupTab(&inactiveGroup.tabs[index])
        }
        let retainedID = retainedExtensionMediaTabID
        recentTabIDs = activeTab.map { [$0.id] } ?? []
        if let retainedID { recentTabIDs.append(retainedID) }
        for i in tabs.indices where i != activeTabIndex {
            let tab = tabs[i]
            tab.webViewModel.releaseSnapshotMemory()
            guard tab.id != retainedID, tab.isAlive || tabSuspensions[tab.id] != nil else { continue }
            suspendTab(at: i, waitForPreview: false)
        }
    }

    private func releaseInactiveGroupTab(_ tab: inout BrowserTab) {
        let model = tab.webViewModel
        guard !model.hasActivePageDownload, !model.isDownloading, model.activeDownloadCount == 0 else { return }
        if model.webView != nil {
            tab.suspendedURL = model.currentURL ?? tab.suspendedURL
            tab.isAlive = false
            model.releaseWebViewRuntime()
        }
        model.releaseSnapshotMemory()
    }

    private func suspendTab(at index: Int, waitForPreview: Bool) {
        guard tabs.indices.contains(index) else { return }
        let tabID = tabs[index].id
        let model = tabs[index].webViewModel
        guard !model.hasActivePageDownload, !model.isDownloading, model.activeDownloadCount == 0 else { return }
        tabSuspensions.removeValue(forKey: tabID)?.cancel()
        tabs[index].suspendedURL = model.currentURL
        tabs[index].isAlive = false
        tabSuspensions[tabID] = Task { @MainActor [weak self, weak model] in
            guard !Task.isCancelled, let model else { return }
            // Switching away already requests a preview. Reuse it without
            // asking background pages for another snapshot during eviction.
            if waitForPreview { await model.waitForSnapshotCapture() }
            await model.mediaSession.capture()
            guard !Task.isCancelled, let self else { return }
            self.tabSuspensions.removeValue(forKey: tabID)
            guard let currentIndex = self.tabs.firstIndex(where: { $0.id == tabID }),
                  !self.tabs[currentIndex].isAlive else { return }
            if model.hasActivePageDownload || model.isDownloading || model.activeDownloadCount > 0 {
                self.restoreTabMemory(at: currentIndex)
                return
            }
            // A redirect or same-document navigation can finish while
            // WebKit is saving the preview and media state.
            if let url = model.currentURL, self.tabs[currentIndex].suspendedURL != url {
                self.tabs[currentIndex].suspendedURL = url
            }
            model.releaseWebViewRuntime()
        }
    }

    private func restoreTabMemory(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        tabSuspensions.removeValue(forKey: tabs[index].id)?.cancel()
        tabs[index].unopenedSource = nil
        tabs[index].isAlive = true
        // A quick switch back can beat asynchronous checkpoint capture. Reuse
        // the original runtime in that case, rather than reloading its page.
        if let url = tabs[index].suspendedURL, tabs[index].webViewModel.webView == nil {
            let model = tabs[index].webViewModel
            model.loadCachedURL(model.currentURL ?? url)
            Task { @MainActor [weak model] in
                await model?.loadSnapshotIfNeeded(forRestoration: true)
            }
        }
        tabs[index].suspendedURL = nil
    }

    // MARK: - Find in Page

    func startFindInPage() {
        dismissFindInPage()
        guard let webView = activeWebViewModel?.webView, webView.window != nil else { return }
        webView.isFindInteractionEnabled = true
        findWebView = webView
        guard let interaction = webView.findInteraction else { return }
        interaction.searchText = ""
        interaction.presentFindNavigator(showingReplace: false)
        // On iPad a floating keyboard can leave a live find session without
        // ever presenting the navigator. Retry once after keyboard placement.
        guard webView.traitCollection.userInterfaceIdiom == .pad,
              !interaction.isFindNavigatorVisible, let session = interaction.activeFindSession else { return }
        Task { @MainActor [weak self, weak webView, weak interaction, weak session] in
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(150))
                guard let webView, let interaction, let session,
                      self?.findWebView === webView, webView.window?.isKeyWindow == true,
                      webView.findInteraction === interaction, interaction.activeFindSession === session,
                      !interaction.isFindNavigatorVisible else { return }
            }
            interaction?.presentFindNavigator(showingReplace: false)
        }
    }

    func dismissFindInPage() {
        if let webView = findWebView {
            webView.findInteraction?.dismissFindNavigator()
            // iOS 17 can retain a visible navigator after dismissing it. A
            // subsequent explicit Find action re-enables this interaction.
            webView.isFindInteractionEnabled = false
            webView.endEditing(true)
        }
        findWebView = nil
    }

    // MARK: - Desktop Mode

    func toggleDesktopMode() {
        if let model = activeWebViewModel, [.mobile, .desktop].contains(model.browserIdentity.mode) {
            model.setBrowserIdentity(BrowserIdentity(mode: model.isDesktopModeEnabled ? .mobile : .desktop))
            model.retryCurrentPage()
            return
        }
        setDesktopModeEnabled(!prefersDesktopMode)
    }

    func setDesktopModeEnabled(_ enabled: Bool, reload: Bool = true) {
        applyDesktopMode(enabled, reload: reload)
        UserDefaults.standard.set(enabled, forKey: desktopModeStorageKey)
        NotificationCenter.default.post(name: .souloDesktopModeChanged, object: self)
    }

    func synchronizeDesktopMode() {
        let enabled = UserDefaults.standard.bool(forKey: desktopModeStorageKey)
        guard enabled != prefersDesktopMode else { return }
        applyDesktopMode(enabled, reload: true)
    }

    private func applyDesktopMode(_ enabled: Bool, reload: Bool) {
        let activeModel = activeWebViewModel
        let previousActiveMode = activeModel?.isDesktopModeEnabled
        prefersDesktopMode = enabled
        for tab in tabs + inactiveGroup.tabs {
            tab.webViewModel.setDesktopModeEnabled(enabled)
        }
        desktopModeTabs = Set(tabs.filter { $0.webViewModel.isDesktopModeEnabled }.map(\.id))
        if reload, let activeModel, previousActiveMode != activeModel.isDesktopModeEnabled,
           let url = activeModel.currentURL {
            activeModel.webView?.stopLoading()
            activeModel.loadURL(url, cachePolicy: .reloadIgnoringLocalCacheData)
        }
    }

    /// Compatibility requirements affect the next page without overwriting the user's preference.
    func setDesktopModeForCurrentNavigation(_ required: Bool) {
        guard let tab = activeTab else { return }
        let enabled = prefersDesktopMode || required
        tab.webViewModel.setDesktopModeEnabled(enabled, expandsViewport: prefersDesktopMode)
        if tab.webViewModel.isDesktopModeEnabled { desktopModeTabs.insert(tab.id) }
        else { desktopModeTabs.remove(tab.id) }
    }

    // MARK: - Persistence

    weak var cloudSync: CloudDataSync?

    var normalTabs: [BrowserTab] { isPrivateBrowsingSession ? inactiveGroup.tabs : tabs }

    var syncsTabClosures: Bool { !isPrivateBrowsingSession && cloudSync?.enabled.contains(.tabs) == true }

    // Keep a protected tab in place and reconsider it on the next exchange.
    // Closing by URL alone could destroy an unrelated local copy of a page.
    func applyCloudClosures(_ deletions: [String: Date], writer: String) {
        let group = normalTabs
        let selected = isPrivateBrowsingSession ? inactiveGroup.activeIndex : activeTabIndex
        var closing = Set<UUID>()
        for (index, tab) in group.enumerated() where index != selected && !tab.isPinned {
            let model = tab.webViewModel
            guard let address = CloudIdentity.portable(model.currentURL ?? tab.suspendedURL) else { continue }
            let key: String
            if tab.importedAddress == address {
                guard let source = tab.importedSource ?? tab.unopenedSource else { continue }
                key = source
            } else {
                key = CloudTab.sourceKey(writer: writer, id: tab.id)
            }
            guard deletions[key] != nil || deletions[CloudTab.pageKey(source: key, address: address)] != nil,
                  !model.hasActivePageDownload, !model.isDownloading, model.activeDownloadCount == 0,
                  !model.mediaSession.protectsPageFromClosure, !model.hasBottomVideoControls, model.configuredVideo == nil,
                  model.webView == nil || !model.isLoading else { continue }
            let player = MediaSession.shared
            if player.url != nil && CloudIdentity.portable(player.pageURL) == address { continue }
            closing.insert(tab.id)
        }
        guard !closing.isEmpty else { return }
        if isPrivateBrowsingSession {
            // Do not switch groups or expose normal pages in private recents.
            let selectedID = group.indices.contains(selected) ? group[selected].id : nil
            discardTabs(group.filter { closing.contains($0.id) })
            inactiveGroup.tabs.removeAll { closing.contains($0.id) }
            inactiveGroup.recentTabIDs.removeAll { closing.contains($0) }
            inactiveGroup.activeIndex = inactiveGroup.tabs.firstIndex { $0.id == selectedID } ?? 0
        } else {
            closeTabs(ids: closing, userInitiated: false)
        }
        saveToDisk()
    }

    /// Combine the batch in memory. No request, history entry, new WebKit
    /// instance or selection change occurs until a tab is actually opened.
    func mergeCloudTabs(_ incoming: [CloudTab], replacing: [String: CloudTab]) {
        var group = normalTabs
        var changed = false
        let selected = isPrivateBrowsingSession ? inactiveGroup.activeIndex : activeTabIndex
        for index in group.indices where index != selected {
            guard let key = group[index].unopenedSource, let update = replacing[key],
                  !group[index].isAlive, group[index].suspendedURL == group[index].importedAddress else { continue }
            group[index].importedAddress = update.address
            group[index].suspendedURL = update.address
            group[index].webViewModel.restoreSuspendedPage(update.address, interactionState: nil)
            changed = true
        }
        for item in incoming {
            var tab = BrowserTab(isPrivate: false)
            tab.isAlive = false
            tab.suspendedURL = item.address
            tab.importedAddress = item.address
            tab.unopenedSource = item.sourceKey
            tab.importedSource = item.sourceKey
            tab.webViewModel.mediaSession.setActive(false)
            tab.webViewModel.setDesktopModeEnabled(prefersDesktopMode)
            tab.webViewModel.restoreSuspendedPage(item.address, interactionState: nil)
            group.append(tab)
            changed = true
        }
        guard changed else { return }
        if isPrivateBrowsingSession { inactiveGroup.tabs = group }
        else { tabs = group }
        saveToDisk()
    }

    private func synchronizePersistenceObservers() {
        let ids = Set(tabs.map(\.id))
        persistenceObservers = persistenceObservers.filter { ids.contains($0.key) }
        for tab in tabs where persistenceObservers[tab.id] == nil {
            persistenceObservers[tab.id] = tab.webViewModel.$currentURL
                .combineLatest(tab.webViewModel.$pageTitle, tab.webViewModel.$browserIdentity)
                .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
                .dropFirst()
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    // Domain groups and home controls also depend on child
                    // metadata, including redirects that finish offscreen.
                    self?.objectWillChange.send()
                    self?.scheduleSaveToDisk()
                }
        }
    }

    /// Coalesce bursts of tab creation, closing and switching into one write.
    private func scheduleSaveToDisk() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.saveToDisk()
        }
    }

    // An active tab can stay open while the window shows Home. Keep the
    // visible screen separate so changing it doesn't serialize all the tabs.
    var didLeaveBrowserVisible: Bool {
        UserDefaults.standard.bool(forKey: lastVisibleScreenStorageKey)
    }

    func rememberVisibleScreen(isBrowsing: Bool) {
        let defaults = UserDefaults.standard
        guard !isPrivateBrowsingSession, !defaults.bool(forKey: "is_incognito") else { return }
        if didLeaveBrowserVisible != isBrowsing {
            defaults.set(isBrowsing, forKey: lastVisibleScreenStorageKey)
        }
    }

    /// Flush immediately when the app backgrounds or a caller needs a checkpoint.
    func saveToDisk() {
        saveTask?.cancel()
        saveTask = nil
        if !isPrivateBrowsingSession { cloudSync?.mark(.tabs) }
        let tabs = isPrivateBrowsingSession ? inactiveGroup.tabs : self.tabs
        let activeTabIndex = isPrivateBrowsingSession ? inactiveGroup.activeIndex : self.activeTabIndex
        guard !tabs.isEmpty else { return }

        // WKWebExtension origins are scoped to the loaded extension context.
        // Persisting them across launches restores a stale, unresolvable page.
        // Keep those tabs for the current session only.
        let restorableTabs = tabs.filter { tab in
            Self.isRestorableAcrossLaunches(tab.webViewModel.currentURL ?? tab.suspendedURL)
        }
        let saved = restorableTabs.map { tab in
            SavedTab(
                id: tab.id.uuidString,
                urlString: (tab.webViewModel.currentURL ?? tab.suspendedURL)?.absoluteString,
                keyword: tab.keyword,
                platformName: tab.platform?.name,
                pageTitle: tab.webViewModel.pageTitle,
                createdAt: tab.createdAt,
                lastAccessedAt: tab.lastAccessedAt,
                interactionState: tab.webViewModel.browserInteractionState(forPersistence: true),
                edgePalette: tab.webViewModel.pageEdgePalette,
                verticalOffset: tab.webViewModel.tabPage.offset,
                isPinned: tab.isPinned ? true : nil,
                browserIdentity: tab.webViewModel.browserIdentity == .automatic ? nil : tab.webViewModel.browserIdentity,
                importedAddress: tab.importedAddress, unopenedSource: tab.unopenedSource, importedSource: tab.importedSource
            )
        }
        let restoredActiveIndex: Int
        if let activeID = tabs.indices.contains(activeTabIndex) ? tabs[activeTabIndex].id : nil,
           let index = restorableTabs.firstIndex(where: { $0.id == activeID }) {
            restoredActiveIndex = index
        } else {
            let restorableBeforeActive = tabs.prefix(activeTabIndex).filter { tab in
                Self.isRestorableAcrossLaunches(tab.webViewModel.currentURL ?? tab.suspendedURL)
            }.count
            restoredActiveIndex = max(0, min(restorableBeforeActive, restorableTabs.count - 1))
        }
        let state = SavedState(tabs: saved, activeIndex: restoredActiveIndex, savedAt: Date())
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    /// Include inactive windows. Decode only identifiers on the maintenance
    /// queue, without restoring WebKit histories or constructing any models.
    nonisolated static func savedPageIDs(userDefaults: UserDefaults = .standard) -> Set<UUID> {
        struct Window: Decodable {
            struct Entry: Decodable { let id: String }
            let tabs: [Entry]
        }
        var ids = Set<UUID>()
        let prefix = "soulo_saved_tabs."
        for (key, value) in userDefaults.dictionaryRepresentation() where key == "soulo_saved_tabs" ||
            (key.hasPrefix(prefix) && UUID(uuidString: String(key.dropFirst(prefix.count))) != nil) {
            if let data = value as? Data, let window = try? JSONDecoder().decode(Window.self, from: data) {
                ids.formUnion(window.tabs.compactMap { UUID(uuidString: $0.id) })
            }
        }
        return ids
    }

    /// Recover the last normal window when older versions generated a new
    /// default window identity on each cold launch. Other windows stay intact.
    static func mostRecentSavedWindowID(userDefaults: UserDefaults = .standard) -> UUID? {
        let prefix = "soulo_saved_tabs."
        let candidates = userDefaults.dictionaryRepresentation().compactMap { key, value -> (UUID, Date, Int)? in
            guard key.hasPrefix(prefix), let id = UUID(uuidString: String(key.dropFirst(prefix.count))),
                  let data = value as? Data, let state = try? JSONDecoder().decode(SavedState.self, from: data) else { return nil }
            let count = state.tabs.filter { tab in
                guard let url = tab.urlString.flatMap(URL.init(string:)) else { return false }
                return Self.isRestorableAcrossLaunches(url)
            }.count
            guard count > 0 else { return nil }
            return (id, state.savedAt ?? .distantPast, count)
        }
        return candidates.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            if $0.2 != $1.2 { return $0.2 > $1.2 }
            return $0.0.uuidString < $1.0.uuidString
        }.first?.0
    }

    /// Restore tabs from UserDefaults. Called once at init.
    private func restoreFromDisk() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let state = try? JSONDecoder().decode(SavedState.self, from: data) else { return }

        let allPlatforms = PlatformDataStore.shared.allPlatforms()

        var restoredTabs: [BrowserTab] = []
        var restoredIDs: Set<UUID> = []
        var restoredActiveIndex: Int?
        let discardHistory = UserDefaults.standard.bool(forKey: BrowsingHistoryExitPolicy.preferenceKey)
        restoredTabs.reserveCapacity(state.tabs.count)
        for (savedIndex, saved) in state.tabs.enumerated() {
            let restoredURL = saved.urlString.flatMap(URL.init(string:))
            guard Self.isRestorableAcrossLaunches(restoredURL) else { continue }
            let platform = saved.platformName.flatMap { name in
                allPlatforms.first { $0.name == (name == "platform_shenma" ? "platform_quark" : name) }
            }
            // The tab bar and snapshots both use each UUID as a unique key.
            // Keep both pages if a saved session contains a repeated ID.
            var id = UUID(uuidString: saved.id) ?? UUID()
            while !restoredIDs.insert(id).inserted { id = UUID() }
            var tab = BrowserTab(
                id: id,
                keyword: saved.keyword,
                platform: platform,
                isPrivate: false
            )
            tab.createdAt = saved.createdAt ?? state.savedAt ?? .distantPast
            tab.lastAccessedAt = saved.lastAccessedAt ?? .distantPast
            tab.isPinned = saved.isPinned ?? false
            tab.importedAddress = saved.importedAddress
            tab.unopenedSource = saved.unopenedSource
            tab.importedSource = saved.importedSource ?? saved.unopenedSource
            tab.webViewModel.setDesktopModeEnabled(prefersDesktopMode)
            if let identity = saved.browserIdentity { tab.webViewModel.setBrowserIdentity(identity) }
            tab.webViewModel.updateTitle(saved.pageTitle)
            if let url = restoredURL {
                tab.webViewModel.restoreSuspendedPage(url, interactionState: discardHistory ? nil : saved.interactionState)
                if let palette = saved.edgePalette, palette.isValid { tab.webViewModel.pageEdgePalette = palette }
                if let y = saved.verticalOffset, y.isFinite { tab.webViewModel.tabPage.retainedOffset = max(0, y) }
            }
            tab.isAlive = false
            tab.suspendedURL = restoredURL
            if savedIndex == state.activeIndex { restoredActiveIndex = restoredTabs.count }
            restoredTabs.append(tab)
        }
        tabs = restoredTabs

        if let restoredActiveIndex { activeTabIndex = restoredActiveIndex }
    }

    private static func isRestorableAcrossLaunches(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() != "webkit-extension"
    }
}

// MARK: - String JS Escaping

extension String {
    var escapedForJS: String {
        self.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}

// MARK: - Notification for Opening New Tabs

extension Notification.Name {
    static let souloDesktopModeChanged = Notification.Name("souloDesktopModeChanged")
    static let backgroundTabOpened = Notification.Name("soulo.backgroundTabOpened")
    static let openInNewTab = Notification.Name("soulo.openInNewTab")
    static let closeScriptOpenedTab = Notification.Name("soulo.closeScriptOpenedTab")
    static let closeUserScriptTab = Notification.Name("soulo.closeUserScriptTab")
    static let closeUserScriptCurrentTab = Notification.Name("soulo.closeUserScriptCurrentTab")
    static let focusUserScriptCurrentTab = Notification.Name("soulo.focusUserScriptCurrentTab")
    static let cancelActiveDownloads = Notification.Name("soulo.cancelActiveDownloads")
    static let linkCopied = Notification.Name("soulo.linkCopied")
    static let browserDownloadFailed = Notification.Name("soulo.browserDownloadFailed")
}
