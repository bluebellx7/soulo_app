import SwiftUI
import CoreData
import UIKit
import CoreSpotlight
import Combine

enum BookmarkOpenTarget {
    case currentTab, emptyTab, newTab, privateTab
}

@MainActor
class SearchViewModel: ObservableObject {

    // MARK: - Core Published Properties

    let input = SearchInputState()
    var searchText: String {
        get { input.text }
        set { input.text = newValue }
    }
    @Published var isSearching: Bool = false
    /// Unique ID that changes each time a new search is performed. Used to detect new vs. returning.
    @Published var searchID: UUID = UUID()
    @Published var externalSearchRequestID: UUID?
    @Published var currentKeyword: String = "" {
        didSet { explicitPlatformSearchID = nil }
    }
    var isSelectionSearch = false
    private var explicitPlatformSearchID: UUID?
    var treatsInputAsSearch: Bool { isSelectionSearch || explicitPlatformSearchID == searchID }
    @Published var selectedRegion: PlatformRegion = .international
    @Published var selectedGroupID: UUID?
    @Published var selectedPlatform: SearchPlatform?
    @Published var clipboardContent: String? = nil
    @Published var showClipboardPrompt: Bool = false {
        didSet {
            if !showClipboardPrompt {
                clipboardSearchID = UUID()
                isReadingClipboard = false
            }
        }
    }
    @Published private(set) var isReadingClipboard = false
    private var clipboardSearchID = UUID()
    private var clipboardDetectionTask: Task<Void, Never>?
    @Published var recentSearches: [String] = []

    // Live autocomplete suggestions
    var suggestions: [String] {
        get { input.suggestions }
        set { if input.suggestions != newValue { input.suggestions = newValue } }
    }
    var isLoadingSuggestions: Bool {
        get { input.isLoadingSuggestions }
        set { if input.isLoadingSuggestions != newValue { input.isLoadingSuggestions = newValue } }
    }
    private var suggestionTask: Task<Void, Never>?
    private var homeAutocompleteEnabled = true
    private var suggestionRequestID = UUID()
    private let suggestionProvider: @Sendable (String, PlatformRegion) async -> [String]
    private var suggestCancellables = Set<AnyCancellable>()
    private let clipboardReader: any ClipboardReading

    init(clipboardReader: (any ClipboardReading)? = nil,
         suggestionProvider: @escaping @Sendable (String, PlatformRegion) async -> [String] = { query, region in
             await SearchSuggestionService.fetch(query: query, region: region)
         }) {
        self.clipboardReader = clipboardReader ?? SystemClipboardReader()
        self.suggestionProvider = suggestionProvider
        selectedRegion = Self.initialRegion()
        if let id = UserDefaults.standard.string(forKey: "last_selected_group_id").flatMap(UUID.init(uuidString:)),
           PlatformDataStore.shared.customGroups.contains(where: { $0.id == id }) { selectedGroupID = id }
        selectedPlatform = availableSearchPlatforms.first
        setupSuggestionDebouncer()
    }

    // MARK: - Autocomplete Suggestions

    private func setupSuggestionDebouncer() {
        input.$edit
            .combineLatest($selectedRegion)
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .sink { [weak self] edit, region in
                self?.fetchSuggestions(for: edit, region: region)
            }
            .store(in: &suggestCancellables)
    }

    private func fetchSuggestions(for edit: SearchInputState.Edit, region: PlatformRegion) {
        // Cancel any in-flight request
        suggestionTask?.cancel()
        suggestionRequestID = UUID()
        let requestID = suggestionRequestID
        let trimmed = edit.text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Don't fetch if:
        // - empty
        // - URL (user is pasting a link)
        // - text matches the last submitted search (user just arrived at results page)
        guard isSearching || homeAutocompleteEnabled, !edit.isComposing, !trimmed.isEmpty,
              !trimmed.isValidURL,
              trimmed != currentKeyword
        else {
            suggestions = []
            isLoadingSuggestions = false
            return
        }

        suggestions = []
        isLoadingSuggestions = false
        let provider = suggestionProvider
        suggestionTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            guard self?.suggestionRequestID == requestID else { return }
            self?.isLoadingSuggestions = true
            let results = await provider(trimmed, region)
            guard !Task.isCancelled, let self else { return }
            // Re-check conditions on completion (user may have submitted in flight)
            let current = self.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard self.suggestionRequestID == requestID, !self.input.edit.isComposing,
                  self.selectedRegion == region, current == trimmed, current != self.currentKeyword else { return }
            self.suggestions = results
            self.isLoadingSuggestions = false
        }
    }

    func setHomeAutocompleteEnabled(_ enabled: Bool) {
        let wasEnabled = homeAutocompleteEnabled
        homeAutocompleteEnabled = enabled
        guard !isSearching else { return }
        if !enabled { clearSuggestions() }
        else if !wasEnabled { fetchSuggestions(for: input.edit, region: selectedRegion) }
    }

    func clearSuggestions() {
        suggestionTask?.cancel()
        suggestionRequestID = UUID()
        suggestions = []
        isLoadingSuggestions = false
    }

    deinit { suggestionTask?.cancel() }

    /// Detect if user is likely in China based on locale/timezone
    static func initialRegion(in defaults: UserDefaults = .standard) -> PlatformRegion {
        if let selected = defaults.string(forKey: "last_selected_region").flatMap(PlatformRegion.init(rawValue:)) {
            return selected
        }
        let locale = Locale.current
        let regionCode = locale.region?.identifier ?? ""
        let langCode = locale.language.languageCode?.identifier ?? ""
        let timezone = TimeZone.current.identifier

        // China: region CN, language zh, or timezone Asia/Shanghai etc.
        if regionCode == "CN" || langCode == "zh" || timezone.hasPrefix("Asia/Shanghai") || timezone.hasPrefix("Asia/Chongqing") {
            return .china
        }
        // Japan
        if regionCode == "JP" || langCode == "ja" || timezone.hasPrefix("Asia/Tokyo") {
            return .japan
        }
        if regionCode == "KR" || langCode == "ko" || timezone == "Asia/Seoul" { return .korea }
        // Russia
        if regionCode == "RU" || langCode == "ru" || timezone.hasPrefix("Europe/Moscow") {
            return .russia
        }
        return .international
    }

    // MARK: - F7: Enhanced Clipboard
    @Published var clipboardContentType: ClipboardContentType = .generalText
    @Published var suggestedClipboardPlatforms: [SearchPlatform] = []

    @AppStorage("is_incognito") var isIncognito: Bool = false
    @AppStorage("last_clipboard_hash") private var lastClipboardHash: String = ""
    @AppStorage("last_clipboard_change_count") private var lastClipboardChangeCount: Int = 0

    @discardableResult
    func setPrivateBrowsing(_ enabled: Bool, tabManager: TabManager, keepBrowsing: Bool = false) -> Bool {
        isIncognito = enabled
        guard tabManager.synchronizePrivacyMode() else { return false }
        clearSearch(keepBrowsing: keepBrowsing)
        clearSuggestions()
        showClipboardPrompt = false
        return true
    }

    // MARK: - Search

    @discardableResult
    func performHomeSearch(
        tabManager: TabManager,
        preferredRegion: PlatformRegion?,
        customGroup: CustomGroup?,
        platform: SearchPlatform? = nil,
        context: NSManagedObjectContext? = nil
    ) -> Bool {
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let tab = tabManager.prepareTabForHomeSearch() else { return false }

        prepareForHomeSearch(preferredRegion: preferredRegion, customGroup: customGroup)
        performSearch(context: context, platform: platform)
        // Reserve the tab before SwiftUI starts loading, so another submission
        // cannot mistake a pending search for an unused blank tab.
        if let index = tabManager.tabs.firstIndex(where: { $0.id == tab.id }) {
            tabManager.tabs[index].keyword = currentKeyword
            tabManager.tabs[index].platform = selectedPlatform
        }
        if platform != nil {
            explicitPlatformSearchID = searchID
            externalSearchRequestID = searchID
        }
        return true
    }

    /// Saved entries start a separate browsing task, reusing only a genuinely
    /// empty tab. Publish an explicit request so an already-mounted browser also
    /// loads the selection when its keyword matches the previous search.
    @discardableResult
    func openLibrarySelection(_ value: String, tabManager: TabManager, context: NSManagedObjectContext? = nil) -> Bool {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return false }
        let group = PlatformDataStore.shared.customGroups.first { $0.id == selectedGroupID }
        searchText = value
        guard performHomeSearch(tabManager: tabManager, preferredRegion: selectedRegion,
            customGroup: group, context: context) else { return false }
        externalSearchRequestID = searchID
        return true
    }

    @discardableResult
    func openBookmark(_ value: String, tabManager: TabManager, target: BookmarkOpenTarget = .currentTab) -> Bool {
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedURL = BrowserNavigationResolver.webURL(for: input)
        // The HTML importer accepts legacy FTP bookmarks. Keep their existing
        // search fallback because the embedded browser only loads HTTP(S).
        let ftpSearch = URL(string: input)?.scheme?.lowercased() == "ftp"
            ? BrowserNavigationResolver.resolve(input, preferredSearchPlatform: selectedPlatform) : nil
        guard let url = savedURL ?? ftpSearch else { return false }
        let inNewTab: Bool
        switch target {
        case .currentTab:
            inNewTab = false
        case .emptyTab:
            inNewTab = tabManager.activeTab?.isEmpty != true
        case .newTab:
            inNewTab = true
        case .privateTab:
            let switched = setPrivateBrowsing(true, tabManager: tabManager)
            inNewTab = !switched || tabManager.activeTab?.isEmpty != true
        }
        guard tabManager.openURLFromBrowserControls(url, searchID: searchID, inNewTab: inNewTab) != nil else { return false }
        clearSearch(keepBrowsing: true)
        isSearching = true
        return true
    }

    func openBookmarkFolder(_ links: [(title: String, url: URL)], tabManager: TabManager) {
        guard let first = links.first,
              openBookmark(first.url.absoluteString, tabManager: tabManager, target: .emptyTab) else { return }
        tabManager.appendBackgroundBookmarks(links.dropFirst(), searchID: searchID)
    }

    func performSearch(context: NSManagedObjectContext? = nil, platform: SearchPlatform? = nil) {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        BrowserStartupTrace.mark("search_submit")
        if !isSearching {
            BrowserWebViewPool.shared.prepareForSubmittedNavigation(isIncognito: isIncognito)
        }
        currentKeyword = trimmed
        isSelectionSearch = false
        isSearching = true
        searchID = UUID()
        clearSuggestions()

        if case .search? = BrowserNavigationResolver.classify(trimmed) {
            if !isIncognito, let context {
                recordHistory(keyword: trimmed, context: context)
            }
        }

        let available = availableSearchPlatforms
        selectedPlatform = platform ?? available.first(where: { $0.id == selectedPlatform?.id }) ?? available.first

        if !isIncognito, var platform = selectedPlatform {
            platform.recordUse()
            selectedPlatform = platform
            PlatformDataStore.shared.incrementUsage(for: platform.id)
        }

        // F6: Live Activity
        if !isIncognito, let platform = selectedPlatform {
            LiveActivityService.shared.startOrUpdate(
                keyword: trimmed,
                platformName: LanguageManager.shared.localizedString(platform.name)
            )
        }
    }

    // MARK: - F1: Siri Intent Search

    func performIntentSearch(query: String, platformName: String?, context: NSManagedObjectContext? = nil) {
        searchText = query

        // Try to find platform by localized name
        if let name = platformName {
            let all = PlatformDataStore.shared.allPlatforms()
            if let match = all.first(where: { LanguageManager.shared.localizedString($0.name) == name }) {
                selectedRegion = match.region
                selectedGroupID = nil
                selectedPlatform = match
            }
        }

        performSearch(context: context)
    }

    // MARK: - Region & Platform Selection

    /// A search submitted from Home starts with the first platform in the user's
    /// current ordering. `SearchViewModel` can outlive platform-management edits,
    /// so its cached selection must be refreshed before entering results.
    func prepareForHomeSearch(preferredRegion: PlatformRegion?, customGroup: CustomGroup?) {
        if let customGroup { selectCustomGroup(customGroup) }
        else { selectRegion(preferredRegion ?? selectedRegion) }
    }

    var selectedSearchScope: SearchGroupScope {
        if let id = selectedGroupID,
           PlatformDataStore.shared.customGroups.contains(where: { $0.id == id }) { return .custom(id) }
        return .region(selectedRegion)
    }

    /// A default engine is a fallback, not a visibility change in the user's platform list.
    var availableSearchPlatforms: [SearchPlatform] {
        let store = PlatformDataStore.shared
        let visible: [SearchPlatform]
        if let id = selectedGroupID, let group = store.customGroups.first(where: { $0.id == id }) {
            visible = store.visiblePlatforms(forGroup: group)
        } else { visible = store.visiblePlatforms(for: selectedRegion) }
        return visible.isEmpty ? [GroupDefaultSearchService.shared.platform(for: selectedSearchScope, region: selectedRegion)] : visible
    }

    func selectRegion(_ region: PlatformRegion) {
        selectedRegion = region
        selectedGroupID = nil
        selectedPlatform = availableSearchPlatforms.first
    }

    func selectCustomGroup(_ group: CustomGroup) {
        selectedGroupID = group.id
        let first = PlatformDataStore.shared.visiblePlatforms(forGroup: group).first
        let language = UserDefaults.standard.string(forKey: "app_language") ?? Locale.preferredLanguages.first ?? "en"
        selectedRegion = first?.region ?? (language.hasPrefix("zh") ? .china : .international)
        selectedPlatform = availableSearchPlatforms.first
    }

    func selectPlatform(_ platform: SearchPlatform) {
        selectedPlatform = platform
        if !isIncognito {
            PlatformDataStore.shared.incrementUsage(for: platform.id)
        }

        // F6: Update Live Activity
        if !isIncognito, !currentKeyword.isEmpty {
            LiveActivityService.shared.startOrUpdate(
                keyword: currentKeyword,
                platformName: LanguageManager.shared.localizedString(platform.name)
            )
        }
    }

    // MARK: - Clipboard (F7 Enhanced)

    func detectClipboard() {
        guard ClipboardPromptPreference.isEnabled else { return }
        let changeCount = clipboardReader.changeCount
        guard changeCount != lastClipboardChangeCount else { return }
        clipboardDetectionTask?.cancel()
        clipboardDetectionTask = Task { @MainActor [weak self, clipboardReader] in
            guard !Task.isCancelled, ClipboardPromptPreference.isEnabled,
                  await clipboardReader.hasSearchableContent(), !Task.isCancelled, ClipboardPromptPreference.isEnabled, let self,
                  clipboardReader.changeCount == changeCount,
                  self.lastClipboardChangeCount != changeCount else { return }
            self.lastClipboardChangeCount = changeCount
            // Show the existing generic prompt. Read copied text only after
            // the user presses Search, so activation cannot interrupt browsing
            // with a paste-permission dialog or expose a stale preview.
            self.clipboardContent = nil
            self.clipboardContentType = .generalText
            self.suggestedClipboardPlatforms = []
            self.showClipboardPrompt = true
        }
    }

    func cancelClipboardPrompt() {
        clipboardDetectionTask?.cancel()
        clipboardDetectionTask = nil
        showClipboardPrompt = false
    }

    func dismissClipboard() {
        cancelClipboardPrompt()
        lastClipboardChangeCount = clipboardReader.changeCount
        if let content = clipboardContent {
            lastClipboardHash = Self.stableHash(for: content)
        }
    }

    func searchFromClipboard(onSearch: @escaping () -> Void) {
        guard !isReadingClipboard else { return }
        let requestID = UUID()
        clipboardSearchID = requestID
        isReadingClipboard = true
        Task { @MainActor [weak self, clipboardReader] in
            let text = await clipboardReader.readText()
            guard let self, self.clipboardSearchID == requestID else { return }
            guard let content = text, !content.isEmpty else {
                self.dismissClipboard()
                return
            }
            self.updateClipboardAnalysis(content)
            self.searchText = content
            onSearch()
            self.dismissClipboard()
        }
    }

    private func updateClipboardAnalysis(_ text: String) {
        clipboardContent = text

        let analysis = ClipboardAnalyzer.analyze(text)
        clipboardContentType = analysis.type

        let allPlatforms = PlatformDataStore.shared.allPlatforms()
        suggestedClipboardPlatforms = analysis.suggestedPlatforms.compactMap { name in
            allPlatforms.first { $0.name == name && $0.isVisible }
        }
    }

    // MARK: - Clear

    /// Resume the saved destination without submitting its old search again.
    @discardableResult
    func restoreLastPageIfEnabled(tabManager: TabManager, defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: BrowserInitialPreferences.restoreLastPageKey),
              !isIncognito, !isSearching,
              tabManager.didLeaveBrowserVisible,
              let tab = tabManager.activeTab,
              let url = tab.webViewModel.currentURL ?? tab.suspendedURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        currentKeyword = tab.keyword ?? ""
        selectedPlatform = tab.platform
        tabManager.tabs[tabManager.activeTabIndex].browserControlSearchID = searchID
        isSearching = true
        return true
    }

    func clearSearch(keepBrowsing: Bool = false) {
        searchText = ""
        if !keepBrowsing { isSearching = false }
        currentKeyword = ""
        isSelectionSearch = false
        // F6: End Live Activity
        LiveActivityService.shared.end()
    }

    // MARK: - History

    func loadRecentSearches(context: NSManagedObjectContext) {
        recentSearches = SearchHistoryService.recentSearchKeywords(context: context)
    }

    func deleteRecentSearches(matching keyword: String?, context: NSManagedObjectContext) throws {
        try SearchHistoryService.deleteSearches(matching: keyword, context: context)
        loadRecentSearches(context: context)
    }

    func clearAllHistory(context: NSManagedObjectContext) {
        let descriptor = SearchHistoryRecord.request()
        do {
            let items = try context.fetch(descriptor)
            for item in items { context.delete(item) }
            try context.save()
            recentSearches = []
            // F2: Deindex all history from Spotlight
            SpotlightIndexingService.deindexAll(domain: "soulo.history")
        } catch {}
    }

    // MARK: - Private Helpers

    private func recordHistory(keyword: String, context: NSManagedObjectContext) {
        if let item = SearchHistoryService.addEntry(keyword: keyword, platformID: nil, context: context) {
            SpotlightIndexingService.indexHistoryItem(keyword: item.keyword, id: item.id)
        }
    }

    private static func stableHash(for text: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
