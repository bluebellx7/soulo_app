import Combine
import Foundation

enum PlatformBarPreferences {
    static let visibilityKey = "show_platform_bar"
    static let homeQuickSearchKey = "home_quick_search"
    /// Normalized hosts where the platform bar is never auto-hidden. Synced with iCloud settings.
    static let neverHideHostsKey = "platform_bar_never_hide_hosts"
    /// Search engines that keep the platform bar until the user edits the list.
    struct SearchEngine {
        let nameKey: String?, name: String, iconName: String?, hosts: [String]
    }
    static let defaultSearchEngines: [SearchEngine] = [
        .init(nameKey: "platform_baidu", name: "Baidu", iconName: "icon_baidu", hosts: ["baidu.com"]),
        .init(nameKey: "platform_bing", name: "Bing", iconName: "icon_bing", hosts: ["bing.com"]),
        .init(nameKey: "platform_sogou", name: "Sogou", iconName: "icon_sogou", hosts: ["sogou.com"]),
        .init(nameKey: "platform_360", name: "360", iconName: "icon_360", hosts: ["so.com"]),
        .init(nameKey: "platform_google", name: "Google", iconName: "icon_google", hosts: ["google.com"]),
        .init(nameKey: "platform_yandex", name: "Yandex", iconName: "icon_yandex", hosts: ["yandex.com", "yandex.ru"]),
        .init(nameKey: nil, name: "Yahoo", iconName: "icon_yahoo_jp", hosts: ["yahoo.com", "yahoo.co.jp"]),
        .init(nameKey: nil, name: "Brave", iconName: nil, hosts: ["brave.com"])
    ]
    static var defaultNeverHideHosts: [String] {
        normalizedNeverHideHosts(defaultSearchEngines.flatMap(\.hosts))
    }
    /// One removable row of the never-hide list. Default engines whose hosts are all present
    /// collapse into one row; every other host is its own row, named after a matching platform if any.
    struct NeverHideEntry: Identifiable {
        let id: String
        let title: String
        let detail: String?
        let iconName: String?
        let platform: SearchPlatform?
        let hosts: [String]
    }
    static func neverHideEntries(hosts: [String], platforms: [SearchPlatform],
                                 engineName: (SearchEngine) -> String,
                                 platformName: (SearchPlatform) -> String) -> [NeverHideEntry] {
        var remaining = Set(hosts)
        var entries: [NeverHideEntry] = []
        for engine in defaultSearchEngines where Set(engine.hosts).isSubset(of: remaining) {
            entries.append(.init(id: "engine." + engine.name, title: engineName(engine),
                                 detail: engine.hosts.joined(separator: ", "), iconName: engine.iconName,
                                 platform: nil, hosts: engine.hosts))
            remaining.subtract(engine.hosts)
        }
        for host in remaining.sorted() {
            let platform = platforms.first { PlatformBarDomainPolicy.hosts(for: [$0]).contains(host) }
            entries.append(.init(id: "host." + host, title: platform.map(platformName) ?? host,
                                 detail: platform == nil ? nil : host, iconName: nil, platform: platform, hosts: [host]))
        }
        return entries
    }
    /// An unset key means the defaults. An empty saved list is the user's choice to exempt nothing.
    static func neverHideHosts(in defaults: UserDefaults = .standard) -> [String] {
        guard let saved = defaults.stringArray(forKey: neverHideHostsKey) else { return defaultNeverHideHosts }
        return normalizedNeverHideHosts(saved)
    }
    static func setNeverHideHosts(_ hosts: [String], in defaults: UserDefaults = .standard) {
        defaults.set(normalizedNeverHideHosts(hosts), forKey: neverHideHostsKey)
    }
    /// Synced or restored values are untrusted: drop anything that is not a plain host, then sort for stable sync.
    static func normalizedNeverHideHosts(_ hosts: [String]) -> [String] {
        Array(Set(hosts.compactMap(PlatformBarDomainPolicy.normalizedHost(from:)))).sorted()
    }
    static func isVisible(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: visibilityKey) == nil || defaults.bool(forKey: visibilityKey)
    }
    static func autoHides(in defaults: UserDefaults = .standard) -> Bool {
        isVisible(in: defaults) && defaults.bool(forKey: "auto_hide_platform_bar")
    }
    @MainActor static var hiddenHint: String {
        String(format: ToolText.text("platform_bar_hidden_hint"), ToolText.text("toolbar_platforms"),
               LanguageManager.shared.localizedString("toolbar_customize"))
    }
    @MainActor static var disabledHint: String {
        String(format: ToolText.text("platform_bar_disabled_hint"), ToolText.text("show_platform_bar"))
    }
}

/// Match the actual platform bar's HTTP(S) origins without a network lookup.
/// Keep sibling mobile/www hosts together, while respecting hostname labels
/// (google.co.kr must never match every other site under co.kr).
enum PlatformBarDomainPolicy {
    struct Source: Equatable {
        let id: UUID
        let homeURL: String
        let searchURLTemplate: String

        init(_ platform: SearchPlatform) {
            id = platform.id
            homeURL = platform.homeURL
            searchURLTemplate = platform.searchURLTemplate
        }
    }

    struct Entry {
        let id: UUID
        let hosts: Set<String>
    }

    static func entries(for sources: [Source]) -> [Entry] {
        sources.map { Entry(id: $0.id, hosts: hosts(from: [$0.homeURL, $0.searchURLTemplate])) }
    }

    static func hosts(for platforms: [SearchPlatform]) -> Set<String> {
        hosts(from: Set(platforms.flatMap { [$0.homeURL, $0.searchURLTemplate] }))
    }

    static func hosts(from sources: Set<String>) -> Set<String> {
        Set(sources.compactMap { URL(string: $0.replacingOccurrences(of: "%@", with: "soulo")) }.compactMap(host))
    }

    static func host(_ url: URL) -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let raw = url.host else { return nil }
        var value = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        while let prefix = ["www.", "m.", "mobile."].first(where: { value.hasPrefix($0) }) {
            value.removeFirst(prefix.count)
        }
        return value.isEmpty ? nil : value
    }

    static func matches(_ url: URL?, hosts: Set<String>) -> Bool {
        guard let url, let current = host(url) else { return false }
        return hosts.contains { matches(current, candidate: $0) }
    }

    static func shouldAutoHide(for url: URL?, hosts: Set<String>) -> Bool {
        guard let url, let current = host(url) else { return false }
        return !hosts.contains { matches(current, candidate: $0) }
    }

    static func isCovered(host: String, by hosts: Set<String>) -> Bool {
        hosts.contains { matches(host, candidate: $0) }
    }

    /// Drops hosts that a shorter host in the same set already covers (search.example.com next to example.com).
    static func minimalHosts(_ hosts: Set<String>) -> [String] {
        hosts.filter { host in !hosts.contains { $0 != host && matches(host, candidate: $0) } }.sorted()
    }

    /// Accepts "example.com", "www.example.com/path" or a full http(s) URL. Returns nil for
    /// anything that is not a usable host, so typos are rejected instead of silently saved.
    static func normalizedHost(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        // A platform on an IPv6 literal stores its host without brackets; put them back to parse it.
        let bareIPv6 = !text.contains("://") && !text.contains("[") && !text.contains("/") && text.filter { $0 == ":" }.count > 1
        let candidate = bareIPv6 ? "https://[" + text + "]" : text.contains("://") ? text : "https://" + text
        guard let url = URL(string: candidate), let value = host(url),
              value == "localhost" || value.contains(".") || value.contains(":") else { return nil }
        return value
    }

    /// A display-only match must never change the selected search engine or load a URL.
    /// Prefer the most specific host, then the user's selection, then bar order.
    static func highlightedPlatformID(for url: URL?, entries: [Entry], preferredID: UUID?) -> UUID? {
        guard let url, let current = host(url) else { return nil }
        var result: UUID?
        var specificity = 0
        for entry in entries {
            let score = entry.hosts.filter { matches(current, candidate: $0) }.map(\.count).max() ?? 0
            if score > specificity || (score > 0 && score == specificity && entry.id == preferredID) {
                result = entry.id
                specificity = score
            }
        }
        return result
    }

    private static func matches(_ current: String, candidate: String) -> Bool {
        current == candidate || (!candidate.contains(":")
            && !candidate.allSatisfy { $0.isNumber || $0 == "." }
            && current.hasSuffix("." + candidate))
    }
}

/// Observable view of the synced never-hide list. Remote sync and restores write UserDefaults
/// directly, so the store reloads on every defaults change instead of caching writes.
@MainActor final class PlatformBarNeverHideStore: ObservableObject {
    static let shared = PlatformBarNeverHideStore()
    @Published private(set) var hosts: [String]
    private let defaults: UserDefaults
    private var observer: AnyCancellable?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hosts = PlatformBarPreferences.neverHideHosts(in: defaults)
        observer = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .sink { [weak self] _ in Task { @MainActor in self?.reload() } }
    }

    func reload() {
        let latest = PlatformBarPreferences.neverHideHosts(in: defaults)
        if latest != hosts { hosts = latest }
    }

    /// Returns false when the text is not a valid domain. Adding an existing domain is a no-op success.
    @discardableResult func add(_ input: String) -> Bool {
        guard let host = PlatformBarDomainPolicy.normalizedHost(from: input) else { return false }
        editHosts { $0 + [host] }
        return true
    }

    func remove(_ removed: [String]) {
        editHosts { $0.filter { !removed.contains($0) } }
    }

    /// Adds a platform's or engine's hosts, skipping ones the list already covers.
    func add(hosts added: Set<String>) {
        editHosts { saved in
            let current = Set(saved)
            return saved + PlatformBarDomainPolicy.minimalHosts(added)
                .filter { !PlatformBarDomainPolicy.isCovered(host: $0, by: current) }
        }
    }

    /// True when every host is already matched by the list, so adding it again would change nothing.
    func covers(_ platformHosts: Set<String>) -> Bool {
        let current = Set(hosts)
        return !platformHosts.isEmpty && platformHosts.allSatisfy { PlatformBarDomainPolicy.isCovered(host: $0, by: current) }
    }

    private func editHosts(_ edit: ([String]) -> [String]) {
        // Sync and restore can update defaults before the observer refreshes the UI.
        let saved = PlatformBarPreferences.neverHideHosts(in: defaults)
        PlatformBarPreferences.setNeverHideHosts(edit(saved), in: defaults)
        reload()
    }
}

/// Fallbacks only. Reading defaults never writes over a saved local or synced choice.
enum BrowserLinkOpeningMode: String, CaseIterable {
    case website, currentTab, newTab

    static let preferenceKey = "browser_link_opening_mode"
    static let defaultMode: Self = .currentTab

    static func selected(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? defaultMode
    }

    var titleKey: String {
        switch self {
        case .website: "browser_link_opening_website"
        case .currentTab: "accessibility_active_tab"
        case .newTab: "tab_new_tab"
        }
    }
}

enum WallpaperVibePreset: String, CaseIterable {
    case nature = "Nature"
    case forest = "Forest"
    case ocean = "Ocean"
    case mountains = "Mountains"
    case sunset = "Sunset"
    case minimal = "Minimal"

    private var title: String {
        switch self {
        case .nature: FeatureText.text("wallpaper_vibe_nature")
        case .forest: FeatureText.text("wallpaper_vibe_forest")
        case .ocean: FeatureText.text("wallpaper_vibe_ocean")
        case .mountains: FeatureText.text("wallpaper_vibe_mountains")
        case .sunset: FeatureText.text("wallpaper_vibe_sunset")
        case .minimal: FeatureText.text("wallpaper_vibe_minimal")
        }
    }

    static func displayTitle(for query: String) -> String {
        allCases.first { $0.rawValue.caseInsensitiveCompare(query) == .orderedSame }?.title ?? query
    }

    static func searchQuery(for input: String) -> String {
        allCases.first { $0.title.caseInsensitiveCompare(input) == .orderedSame }?.rawValue ?? input
    }
}

enum BrowserInitialPreferences {
    static let restoreLastPageKey = "restore_last_page_on_launch"
    static let showsTopTabBarByDefault = false
    static let newTabsUseHomeKey = "new_tabs_use_home"
    static let extendPageBackground = true
    static let defaultWallpaperTopic = WallpaperVibePreset.nature.rawValue
    static let defaultWallpaperVibeTags = WallpaperVibePreset.allCases.map(\.rawValue)
    static let wallpaperVibeTagsKey = "wallpaper_vibe_tags"
    static let wallpaperVibeTagsEditedKey = "wallpaper_vibe_tags_edited"
    static func extendsPageBackground(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: AppConstants.StorageKeys.extendPageBackground) != nil else {
            return extendPageBackground
        }
        return defaults.bool(forKey: AppConstants.StorageKeys.extendPageBackground)
    }
    static func wallpaperSource(in defaults: UserDefaults) -> WallpaperSource {
        defaults.string(forKey: "wallpaper_source").flatMap(WallpaperSource.init(rawValue:)) ?? .pixabay
    }
    static func wallpaperTopic(in defaults: UserDefaults) -> String {
        defaults.string(forKey: "wallpaper_topic") ?? defaultWallpaperTopic
    }
    static func wallpaperVibeTags(in defaults: UserDefaults) -> [String] {
        guard let saved = defaults.stringArray(forKey: wallpaperVibeTagsKey) else {
            return defaultWallpaperVibeTags
        }
        // An older backup may contain only the former default. Once users edit
        // the new list, preserve even an empty list or one with just Nature.
        if saved == [defaultWallpaperTopic] && !defaults.bool(forKey: wallpaperVibeTagsEditedKey) {
            return defaultWallpaperVibeTags
        }
        return saved
    }

    static func saveWallpaperVibeTags(_ tags: [String], in defaults: UserDefaults) {
        if !defaults.bool(forKey: wallpaperVibeTagsEditedKey) {
            defaults.set(true, forKey: wallpaperVibeTagsEditedKey)
        }
        defaults.set(tags, forKey: wallpaperVibeTagsKey)
    }
}
