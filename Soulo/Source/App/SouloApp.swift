import CoreSpotlight
import CoreData
import SwiftUI

struct BrowserWindowConfiguration: Codable, Hashable {
    let id: UUID
    init(id: UUID = UUID()) { self.id = id }

    private static let primaryIDKey = "soulo_primary_browser_window_id"
    @MainActor private static var hasOpenedWindow = false

    @MainActor
    static func primaryID(userDefaults: UserDefaults = .standard) -> UUID {
        if let value = userDefaults.string(forKey: primaryIDKey), let id = UUID(uuidString: value) { return id }
        let id = TabManager.mostRecentSavedWindowID(userDefaults: userDefaults) ?? UUID()
        userDefaults.set(id.uuidString, forKey: primaryIDKey)
        return id
    }

    @MainActor
    static func defaultWindow() -> Self {
        let id = hasOpenedWindow ? UUID() : primaryID()
        hasOpenedWindow = true
        return Self(id: id)
    }

    @MainActor
    static func registerExistingWindow(_ id: UUID) {
        hasOpenedWindow = true
        if UserDefaults.standard.string(forKey: primaryIDKey) == nil {
            UserDefaults.standard.set(id.uuidString, forKey: primaryIDKey)
        }
    }
}

@main
struct SouloApp: App {
    @UIApplicationDelegateAdaptor(SouloAppDelegate.self) private var appDelegate
    @StateObject private var languageManager = LanguageManager.shared
    @StateObject private var themeManager: ThemeManager
    @StateObject private var wallpaperManager = WallpaperManager.shared

    struct OpenLibrary {
        let store: LibraryStore
        let historyExitPolicy: BrowsingHistoryExitPolicy
    }

    @State private var library: OpenLibrary?

    init() {
        _ = BackgroundPrivacyShield.shared
        StorageUsageService.prepareSession()
        StorageAutomaticMaintenance.shared.start()
        _library = State(initialValue: Self.openLibrary())
        BrowserStartupTrace.mark("app_init")
        BrowserStartupTrace.startResponsivenessProbe()
        UserDefaults.standard.register(defaults: [AppConstants.StorageKeys.appearance: "dark"])
        let savedLanguage = UserDefaults.standard.string(
            forKey: AppConstants.StorageKeys.selectedLanguage
        )
        let language = savedLanguage.map(AppConstants.canonicalLanguageCode)
            ?? AppConstants.preferredLanguageCode()
        if savedLanguage != language {
            LanguageManager.shared.setLanguage(language)
        }
        LanguageManager.shared.appGroupID = SouloSharedConstants.appGroupIdentifier
        _themeManager = StateObject(wrappedValue: ThemeManager.shared)
    }

    @MainActor
    static func openLibrary(makeStore: () throws -> LibraryStore = { try LibraryStore() }) -> OpenLibrary? {
        do {
            let store = try makeStore()
            do { try BookmarkService.seedStarterBookmarksIfNeeded(in: store.mainContext) }
            catch { BrowserStartupTrace.mark("starter_bookmarks_failed") }
            if HomePageElement.bookmarks.sharedVisibility() {
                WebsiteFaviconService.shared.prepareQuickLinkIcons(in: store.container)
            }
            let historyExitPolicy = BrowsingHistoryExitPolicy(container: store.container)
            historyExitPolicy.start()
            BrowserIntentLibrary.shared.context = store.mainContext
            BookmarkCloudSyncService.shared.attach(container: store.container)
            CloudDataSync.shared.attach(store.container)
            return OpenLibrary(store: store, historyExitPolicy: historyExitPolicy)
        } catch {
            BrowserStartupTrace.mark("library_open_failed")
            return nil
        }
    }

    var body: some Scene {
        WindowGroup(for: BrowserWindowConfiguration.self) { configuration in
            Group {
                if let library {
                    SouloWindowRoot(windowID: configuration.wrappedValue.id)
                        .environment(\.managedObjectContext, library.store.mainContext)
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "externaldrive.badge.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(languageManager.localizedString("library"))
                            .font(.title2.bold())
                        Text(languageManager.localizedString("load_error"))
                            .foregroundStyle(.secondary)
                        Button(languageManager.localizedString("retry")) {
                            if library == nil { library = Self.openLibrary() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .environmentObject(languageManager)
            .environmentObject(themeManager)
            .environmentObject(wallpaperManager)
            .environment(\.locale, languageManager.locale)
            .environment(\.layoutDirection, languageManager.locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight)
            .tint(Color.themePrimary)
            .accentColor(Color.themePrimary)
        } defaultValue: {
            BrowserWindowConfiguration.defaultWindow()
        }
        .commands { BrowserKeyboardCommands() }
    }
}

private struct SouloWindowRoot: View {
    private let windowID: UUID
    @Environment(\.colorScheme) private var appColorScheme
    @EnvironmentObject private var languageManager: LanguageManager
    @EnvironmentObject private var themeManager: ThemeManager
    @EnvironmentObject private var wallpaperManager: WallpaperManager
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppDiagnostics.preference) private var shareDiagnostics = AppDiagnostics.defaultEnabled
    @StateObject private var searchVM: SearchViewModel
    @StateObject private var tabManager: TabManager
    @State private var activationTask: Task<Void, Never>?
    @State private var didHandleStartup = false
    @AppStorage("is_incognito") private var isIncognito = false
    @AppStorage(WebExtensionStoreInstallService.automaticUpdatesKey) private var automaticallyUpdatesExtensions = true
    @AppStorage(ClipboardPromptPreference.enabledKey)
    private var clipboardPromptEnabled = ClipboardPromptPreference.defaultEnabled

    init(windowID: UUID) {
        self.windowID = windowID
        BrowserWindowConfiguration.registerExistingWindow(windowID)
        _searchVM = StateObject(wrappedValue: SearchViewModel())
        _tabManager = StateObject(
            wrappedValue: TabManager(storageKey: "soulo_saved_tabs.\(windowID.uuidString)")
        )
    }

    var body: some View {
        HomeView()
            .environment(\.appPresentationColorScheme, appColorScheme)
            .dismissKeyboardOnBackgroundTap()
            .environmentObject(searchVM)
            .environmentObject(tabManager)
            .task(id: canAutomaticallyUpdateExtensions) {
                guard canAutomaticallyUpdateExtensions,
                      NSClassFromString("XCTestCase") == nil else { return }
                do {
                    try await Task.sleep(for: .seconds(8))
                    while !Task.isCancelled && canAutomaticallyUpdateExtensions {
                        await CustomMarketInstaller().updateInstalledAddOns(using: CustomMarketClient())
                        await BrowserExtensionService.shared.checkAutomaticUserScriptUpdates()
                        await WebExtensionStoreInstallService.shared.checkAutomaticUpdates(service: BrowserExtensionService.shared)
                        try await Task.sleep(for: .seconds(3_600))
                    }
                } catch { return }
            }
            .task {
                StorageAutomaticMaintenance.shared.register(tabManager)
                CloudDataSync.shared.register(tabManager)
                if !didHandleStartup {
                    didHandleStartup = true
                    if BrowserWindowTransferService.shared.claim(windowID: windowID, into: tabManager) {
                        searchVM.isSearching = true
                    } else {
                        searchVM.restoreLastPageIfEnabled(tabManager: tabManager)
                    }
                    tabManager.rememberVisibleScreen(isBrowsing: searchVM.isSearching)
                }
                VideoScreenAwakeService.shared.reloadUserPreference()
                WidgetWallpaperPublisher.shared.schedule(wallpaperManager)
            }
            .onCompatibleChange(of: shareDiagnostics, initial: true) { _, _ in AppDiagnostics.shared.refresh() }
            .onCompatibleChange(of: scenePhase, initial: true) { _, newPhase in
                if newPhase == .active {
                    if shareDiagnostics { Task { await DiagnosticsQueue.shared.flush() } }
                    CloudSyncService.shared.refresh()
                    BookmarkCloudSyncService.shared.refresh()
                    CloudDataSync.shared.register(tabManager)
                    CloudDataSync.shared.refresh()
                    tabManager.synchronizeDesktopMode()
                    handlePendingSharedAction()
                    AppQuickActionService.shared.configureShortcuts()
                    applyWebAppearanceToOpenTabs()
                    schedulePostActivationWork()
                } else if newPhase == .background {
                    activationTask?.cancel()
                    CloudSyncService.shared.flushBeforeBackground()
                    LiveActivityService.shared.end()
                    tabManager.rememberVisibleScreen(isBrowsing: searchVM.isSearching)
                    tabManager.saveToDisk()
                    CloudDataSync.shared.refreshTabs()
                }
            }
            .onCompatibleChange(of: searchVM.isSearching) { _, isBrowsing in
                tabManager.rememberVisibleScreen(isBrowsing: isBrowsing)
            }
            .onCompatibleChange(of: clipboardPromptEnabled) { _, enabled in
                if !enabled { searchVM.cancelClipboardPrompt() }
            }
            .onCompatibleChange(of: isIncognito) { _, _ in
                if scenePhase == .active, NSClassFromString("XCTestCase") == nil {
                    BrowserWebViewPool.shared.activate(isIncognito: isIncognito)
                }
                if tabManager.synchronizePrivacyMode() {
                    searchVM.clearSearch(keepBrowsing: true)
                    searchVM.clearSuggestions()
                    searchVM.showClipboardPrompt = false
                }
            }
            .onCompatibleChange(of: themeManager.appearance) { _, _ in
                applyWebAppearanceToOpenTabs()
            }
            .onReceive(wallpaperManager.objectWillChange) { _ in
                WidgetWallpaperPublisher.shared.schedule(wallpaperManager)
            }
            .onOpenURL { url in
                if ["magnet", "ed2k", "thunder"].contains(url.scheme?.lowercased() ?? "") {
                    NotificationCenter.default.post(name: .createSouloDownload, object: url)
                } else if url.isFileURL {
                    NotificationCenter.default.post(name: .openSouloDocument, object: url, userInfo: ["owner": searchVM])
                } else if url.scheme?.lowercased() == "soulo" && url.host?.lowercased() == "action" {
                    let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                        .first(where: { $0.name == "id" })?.value.flatMap(UUID.init(uuidString:))
                    if let id { handlePendingSharedAction(matchingID: id) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .souloSharedActionRequested)) { _ in
                handlePendingSharedAction()
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
                if identifier.hasPrefix("search-history-"), let keyword = activity.contentAttributeSet?.title {
                    searchVM.searchText = keyword
                    searchVM.performSearch()
                } else if identifier.hasPrefix("bookmark-"), let url = activity.contentAttributeSet?.contentDescription {
                    searchVM.searchText = url
                    searchVM.performSearch()
                }
            }
    }

    private var canAutomaticallyUpdateExtensions: Bool {
        automaticallyUpdatesExtensions && scenePhase == .active && !isIncognito && !searchVM.isSearching && !searchVM.input.isEditing
    }

    @MainActor
    private func handlePendingSharedAction(matchingID: UUID? = nil) {
        guard scenePhase == .active, let action = SouloSharedAction.consume(matchingID: matchingID) else { return }
        let suppliedText = action.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        NotificationCenter.default.post(name: .prepareSouloExternalEntry, object: searchVM)
        switch action.kind {
        case .openURL:
            guard let suppliedText, let url = SouloSharedContent.webURL(in: suppliedText) else { return }
            searchVM.setPrivateBrowsing(false, tabManager: tabManager)
            NotificationCenter.default.post(name: .openSouloWebURL, object: url, userInfo: ["owner": searchVM])
        case .openHome:
            searchVM.clearSearch()
        case .playbackHistory, .playLast:
            let route: SouloURLRoute = action.kind == .playLast ? .playLast : .playbackHistory
            NotificationCenter.default.post(name: .souloShortcutRoute, object: route, userInfo: ["owner": searchVM])
        case .openDownloads:
            NotificationCenter.default.post(name: .openSouloDownloads, object: nil)
        case .privateSearch:
            searchVM.setPrivateBrowsing(true, tabManager: tabManager)
            searchVM.clearSearch()
            if let suppliedText, !suppliedText.isEmpty {
                searchVM.searchText = suppliedText
                searchVM.performSearch()
            }
        case .search:
            let value = suppliedText.flatMap { $0.isEmpty ? nil : $0 }
                ?? UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            searchVM.setPrivateBrowsing(false, tabManager: tabManager)
            if let value, !value.isEmpty {
                if let name = action.platformName, !name.isEmpty {
                    let visible = PlatformDataStore.shared.allPlatforms().filter(\.isVisible)
                    let matches = visible.filter { LanguageManager.shared.localizedString($0.name) == name }
                    let platform = matches.count == 1 ? matches.first : SearchPlatform.shortcut(name, in: visible)
                    let route = SouloURLRoute.platformSearch(platform?.id.uuidString ?? "", value)
                    NotificationCenter.default.post(name: .souloShortcutRoute, object: route, userInfo: ["owner": searchVM])
                } else {
                    searchVM.performIntentSearch(query: value, platformName: nil)
                }
            } else {
                searchVM.clearSearch()
            }
        }
    }

    @MainActor
    private func schedulePostActivationWork() {
        // Unit tests install isolated preferences and request fixtures. App-level
        // refreshes must not overwrite those fixtures while a test is running.
        guard NSClassFromString("XCTestCase") == nil else { return }
        BrowserWebViewPool.shared.activate(isIncognito: isIncognito)
        BrowserStartupTrace.scheduleBenchmarkSearch(searchVM)
        activationTask?.cancel()
        activationTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            OfflineVideoExportQueue.shared.resumeDeferredDownloads()
            if !isIncognito { BrowserExtensionService.prepareNewTabExtensionIfSelected() }
            // A new user may already be composing the first query. Defer
            // speculative rule preparation until the editor releases focus.
            while searchVM.input.isEditing {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, scenePhase == .active else { return }
            }
            if BrowserResourcePolicy.shared.allowsSpeculation { WebViewRepresentable.preWarm() }
            searchVM.detectClipboard()
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            wallpaperManager.refreshIfNeededAfterForeground()
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, !searchVM.isSearching else { return }
            LiveActivityService.shared.cleanupStaleActivities()
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            // Search may have begun since the earlier idle check. Recheck at
            // the actual call, before initializing/parsing subscription archives.
            guard !Task.isCancelled, !searchVM.isSearching,
                  BrowserResourcePolicy.shared.allowsSpeculation,
                  AdBlockSubscriptionService.needsAutomaticUpdateCheck() else { return }
            BrowserStartupTrace.mark("subscription_check_start")
            await AdBlockSubscriptionService.shared.updateEnabledSubscriptionsIfNeeded()
            BrowserStartupTrace.mark("subscription_check_end")
        }
    }

    @MainActor
    private func applyWebAppearanceToOpenTabs() {
        for tab in tabManager.tabs {
            if let webView = tab.webViewModel.webView { WebAppearanceService.shared.apply(to: webView) }
        }
    }
}

extension Notification.Name {
    static let souloShortcutRoute = Notification.Name("soulo.shortcutRoute")
    static let openSouloDownloads = Notification.Name("soulo.openDownloads")
    static let openSouloDocument = Notification.Name("soulo.openDocument")
    static let openSouloFiles = Notification.Name("soulo.openFiles")
}
