import Foundation

enum BrowserToolbarAction: String, Codable, CaseIterable, Identifiable {
    case none
    case home
    case back
    case forward
    case tabs
    case newTab
    case platforms
    case siteInformation
    case more
    case share
    case bookmark
    case copyLink
    case fullscreen
    case desktopMode
    case darkMode
    case blockImages
    case keepScreenAwake
    case videoTools
    case pageVideo
    case settings
    case extensions
    case library
    case reload
    case hideToolbar
    case screenshot
    case webPiP
    case translate
    case readerMode
    case resources
    case files
    case books
    case downloads
    case wifiTransfer
    case adBlock
    case extensionGrid
    case findInPage
    case pageZoom
    case mediaSpeed
    case episodes
    case summarize
    case safariCompatibility
    case openDefaultBrowser
    case history
    case playbackHistory
    case restoreTab
    case privateBrowsing
    case editAddress

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .none: "toolbar_action_empty"
        case .home: "home_screen"
        case .back: "browser_back"
        case .forward: "browser_forward"
        case .tabs: "browser_tabs"
        case .newTab: "tab_new_tab"
        case .platforms: "toolbar_platforms"
        case .siteInformation: "site_information"
        case .more: "show_more"
        case .share: "share"
        case .bookmark: "bookmarks"
        case .copyLink: "copy_link"
        case .fullscreen: "enter_fullscreen"
        case .desktopMode: "desktop_mode"
        case .darkMode: "web_force_dark_short"
        case .blockImages: "browser_image_free"
        case .keepScreenAwake: "toolbar_keep_awake"
        case .videoTools: "video_tools"
        case .pageVideo: "resource_videos"
        case .settings: "settings"
        case .extensions: "userscripts"
        case .library: "library"
        case .reload: "browser_reload"
        case .hideToolbar: "hide_browser_toolbar"
        case .screenshot: "web_capture"
        case .webPiP: "web_pip"
        case .translate: "web_translate"
        case .readerMode: "reader_mode"
        case .resources: "resource_inspector_title"
        case .files: "files"
        case .books: "files"
        case .downloads: "downloads"
        case .wifiTransfer: "wifi_transfer"
        case .adBlock: "ad_block"
        case .extensionGrid: "extensions"
        case .findInPage: "find_in_page"
        case .pageZoom: "web_zoom"
        case .mediaSpeed: "web_media_speed"
        case .episodes: "episodes"
        case .summarize: "summarize"
        case .safariCompatibility: "safari_compatibility_mode"
        case .openDefaultBrowser: "open_in_default_browser"
        case .history: "library_history_tab"
        case .playbackHistory: "web_video_history"
        case .restoreTab: "tab_restore_last"
        case .privateBrowsing: "privacy_incognito"
        case .editAddress: "browser_edit_address"
        }
    }

    var systemImage: String {
        switch self {
        case .none: "minus.circle"
        case .home: "house.fill"
        case .back: "chevron.left"
        case .forward: "chevron.right"
        case .tabs: "square"
        case .newTab: "plus.square"
        case .platforms: "square.grid.2x2"
        case .siteInformation: "line.3.horizontal.decrease"
        case .more: "ellipsis"
        case .share: "square.and.arrow.up"
        case .bookmark: "bookmark"
        case .copyLink: "doc.on.doc"
        case .fullscreen: "arrow.up.left.and.arrow.down.right"
        case .desktopMode: "display"
        case .darkMode: "moon.fill"
        case .blockImages:
            if #available(iOS 27, *) { "photo.slash" } else { "photo" }
        case .keepScreenAwake: "sun.max"
        case .videoTools: "video"
        case .pageVideo: "play.rectangle.fill"
        case .settings: "gearshape"
        case .extensions: "curlybraces.square"
        case .library: "books.vertical"
        case .reload: "arrow.clockwise"
        case .hideToolbar: BrowserChromeSymbol.toolbarVisibility
        case .screenshot: "camera.viewfinder"
        case .webPiP: "pip.enter"
        case .translate: "character.bubble"
        case .readerMode: "doc.text"
        case .resources: "play.rectangle.on.rectangle"
        case .files: "folder"
        case .books: "folder"
        case .downloads: "arrow.down.circle"
        case .wifiTransfer: "wifi"
        case .adBlock: "shield.lefthalf.filled"
        case .extensionGrid: "puzzlepiece.extension"
        case .findInPage: "doc.text.magnifyingglass"
        case .pageZoom: "plus.magnifyingglass"
        case .mediaSpeed: "speedometer"
        case .episodes: "list.number"
        case .summarize: "text.alignleft"
        case .safariCompatibility: "safari"
        case .openDefaultBrowser: "arrow.up.right.square"
        case .history: "clock.arrow.circlepath"
        case .playbackHistory: "play.rectangle"
        case .restoreTab: "arrow.uturn.backward"
        case .privateBrowsing: "eye.slash"
        case .editAddress: "pencil"
        }
    }

    @MainActor var localizedTitle: String {
        switch self {
        case .openDefaultBrowser: ExternalBrowserService.shared.openTitle
        case .readerMode, .files, .books, .wifiTransfer, .platforms, .mediaSpeed, .episodes,
             .blockImages, .keepScreenAwake, .videoTools: ToolText.text(titleKey)
        default: LanguageManager.shared.localizedString(titleKey)
        }
    }

    /// Short captions belong to icon grids. Keep the full name for VoiceOver,
    /// help, and places where the action is shown without its icon.
    @MainActor var compactTitle: String {
        switch self {
        case .more, .books, .summarize: localizedTitle
        default: ToolText.text("toolbar_short_" + rawValue)
        }
    }

    @MainActor func matchesToolbarSearch(_ query: String) -> Bool {
        query.isEmpty || localizedTitle.localizedCaseInsensitiveContains(query)
            || compactTitle.localizedCaseInsensitiveContains(query)
    }

    var requiresPage: Bool {
        switch self {
        case .none, .home, .tabs, .newTab, .platforms, .more, .settings, .extensions, .library, .hideToolbar, .siteInformation,
             .blockImages, .keepScreenAwake, .videoTools,
             .files, .books, .downloads, .wifiTransfer, .extensionGrid, .history, .playbackHistory, .restoreTab, .privateBrowsing, .editAddress:
            false
        default:
            true
        }
    }
}

enum BrowserMoreMenuLayout: String, CaseIterable {
    case threeByFour = "3x4"
    case fourByFour = "4x4"
    case fourByFive = "4x5"
    case fiveByFour = "5x4"
    case fiveByFive = "5x5"

    var rows: Int {
        switch self {
        case .threeByFour: 3
        case .fourByFour, .fourByFive: 4
        case .fiveByFour, .fiveByFive: 5
        }
    }

    var columns: Int {
        switch self {
        case .threeByFour, .fourByFour, .fiveByFour: 4
        case .fourByFive, .fiveByFive: 5
        }
    }

    var capacity: Int { rows * columns }
}

/// Keep the slot order across changes in column count. Shrinking the grid
/// only hides the tail, even across saves and launches.
@MainActor
struct BrowserMoreMenu {
    private(set) var layout: BrowserMoreMenuLayout
    private(set) var slots: [BrowserToolbarAction]
    var visibleActions: ArraySlice<BrowserToolbarAction> { slots.prefix(layout.capacity) }

    // Keep intentional gaps in the same positions as the preview, but don't
    // reserve rows for unused trailing slots in the popover.
    var panelActions: ArraySlice<BrowserToolbarAction> {
        let actions = visibleActions
        guard let last = actions.lastIndex(where: { $0 != .none }) else { return [] }
        return actions[...last]
    }

    init(layout: BrowserMoreMenuLayout = .threeByFour, slots: [BrowserToolbarAction] = []) {
        self.layout = layout
        self.slots = slots.prefix(BrowserMoreMenuLayout.fiveByFive.capacity).map { action in
            if action == .books { return .files }
            if action == .more || BrowserToolbarConfigurationService.temporarilyUnavailableActions.contains(action) { return .none }
            return action
        }
        self.slots.append(contentsOf: BrowserToolbarConfigurationService.defaultMoreActions.dropFirst(self.slots.count))
        resize(to: layout)
    }

    mutating func resize(to layout: BrowserMoreMenuLayout) {
        self.layout = layout
        guard slots.count < layout.capacity else { return }
        // Fill only previously unused positions. Never overwrite an explicit blank.
        let suggestions: [BrowserToolbarAction] = [
            .newTab, .history, .downloads, .translate, .findInPage, .webPiP, .screenshot,
            .blockImages, .readerMode, .pageZoom, .mediaSpeed, .resources, .privateBrowsing,
            .playbackHistory, .files, .platforms, .keepScreenAwake, .videoTools, .extensionGrid,
            .siteInformation, .restoreTab, .episodes, .wifiTransfer, .editAddress, .adBlock
        ]
        for action in suggestions where !slots.contains(action) {
            slots.append(action)
            if slots.count == layout.capacity { break }
        }
    }

    mutating func replace(at index: Int, with action: BrowserToolbarAction) {
        guard visibleActions.indices.contains(index), action != .more,
              !BrowserToolbarConfigurationService.temporarilyUnavailableActions.contains(action) else { return }
        slots[index] = action
    }
}

/// The editor and the live toolbar must agree on which actions are already pinned.
/// Translation can still be offered when it is only in More. A pinned video tool
/// in a visible More slot, however, opts out of automatic video placement.
@MainActor
struct BrowserAddressControls {
    let videoEnabled: Bool
    let videoPinned: Bool
    let translationPinned: Bool

    init(actions: [BrowserToolbarAction], leading: BrowserToolbarAction, trailing: BrowserToolbarAction,
         more: BrowserMoreMenu, automaticVideo: Bool) {
        func pinned(_ action: BrowserToolbarAction) -> Bool {
            leading == action || trailing == action || actions.contains(action)
        }
        videoEnabled = automaticVideo
        videoPinned = pinned(.pageVideo) || more.visibleActions.contains(.pageVideo)
        translationPinned = pinned(.translate)
    }

    var canPair: Bool { videoEnabled && !videoPinned && !translationPinned }

    static let pairedActions: [BrowserToolbarAction] = [.translate, .pageVideo]

    /// Both automatic tools share Reload's space. Keep Video next to the
    /// trailing action so it stays in place as language detection completes.
    func automaticActions(hasVideo: Bool, offersTranslation: Bool) -> [BrowserToolbarAction] {
        let video = hasVideo && videoEnabled && !videoPinned
        let translation = offersTranslation && !translationPinned
        switch (translation, video) {
        case (true, true): return Self.pairedActions
        case (true, false): return [.translate]
        case (false, true): return [.pageVideo]
        case (false, false): return [.reload]
        }
    }

    static let translationSymbol = "character.bubble"
}

@MainActor
final class BrowserToolbarConfigurationService: ObservableObject {
    static let shared = BrowserToolbarConfigurationService()
    static let actionsKey = "browser_toolbar_actions"
    static let addressActionKey = "browser_toolbar_address_action"
    static let leadingActionKey = "browser_toolbar_leading_action"
    static let moreActionsKey = "browser_more_menu_actions"
    static let moreLayoutKey = "browser_more_menu_layout"
    static let moreExtraActionsKey = "browser_more_menu_extra_actions"
    static let sizeKey = "browser_toolbar_size_scale"
    nonisolated static let defaultAutomaticVideo = false
    nonisolated static let defaultAutomaticMini = false
    static let automaticVideoKey = "browser_toolbar_auto_video"
    static let automaticMiniKey = "browser_toolbar_auto_mini"
    nonisolated static let sizeRange = 0.85...1.30
    static let defaultSize = 1.0
    static let defaultMoreActions: [BrowserToolbarAction] = [
        .home, .reload, .back, .forward, .fullscreen, .desktopMode, .darkMode, .tabs,
        .share, .copyLink, .bookmark, .library
    ]
    static let defaultActions: [BrowserToolbarAction] = [.home, .back, .tabs, .more]
    static let defaultLeadingAction: BrowserToolbarAction = .siteInformation
    static let defaultAddressAction: BrowserToolbarAction = .darkMode
    static let unsupportedAddressActions: Set<BrowserToolbarAction> = [.tabs, .more]
    /// Keep this hook for actions that must temporarily disappear without
    /// invalidating a saved toolbar layout.
    static let temporarilyUnavailableActions: Set<BrowserToolbarAction> = [.books, .summarize]

    @Published private(set) var actions: [BrowserToolbarAction]
    @Published private(set) var leadingAction: BrowserToolbarAction
    @Published private(set) var addressAction: BrowserToolbarAction
    @Published private(set) var moreMenu: BrowserMoreMenu
    var moreActions: [BrowserToolbarAction] { Array(moreMenu.visibleActions) }
    @Published private(set) var size: Double
    @Published private(set) var automaticVideo: Bool

    var addressControls: BrowserAddressControls {
        BrowserAddressControls(actions: actions, leading: leadingAction, trailing: addressAction,
                               more: moreMenu, automaticVideo: automaticVideo)
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        automaticVideo = Self.readFlag(Self.automaticVideoKey, from: defaults, fallback: Self.defaultAutomaticVideo)
        size = Self.readSize(from: defaults)
        moreMenu = Self.decodedMoreMenu(from: defaults)
        leadingAction = Self.normalizedLeadingAction(defaults.string(forKey: Self.leadingActionKey).flatMap(BrowserToolbarAction.init(rawValue:)))
        actions = Self.decodedActions(from: defaults) ?? Self.defaultActions
        addressAction = Self.normalizedAddressAction(
            defaults.string(forKey: Self.addressActionKey)
                .flatMap(BrowserToolbarAction.init(rawValue:))
        )
    }

    // Preserve UserDefaults' handling of boolean strings from launch arguments
    // and legacy preferences. Only a missing preference uses the factory value.
    private static func readFlag(_ key: String, from defaults: UserDefaults, fallback: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }

    var automaticMini: Bool {
        Self.readFlag(Self.automaticMiniKey, from: defaults, fallback: Self.defaultAutomaticMini)
    }

    func save(actions: [BrowserToolbarAction], addressAction: BrowserToolbarAction,
              moreActions: [BrowserToolbarAction]? = nil, leadingAction: BrowserToolbarAction? = nil,
              size: Double? = nil, automaticVideo: Bool? = nil, automaticMini: Bool? = nil) {
        let normalized = Self.normalized(actions)
        self.actions = normalized
        let normalizedAddressAction = Self.normalizedAddressAction(addressAction)
        self.addressAction = normalizedAddressAction
        defaults.set(normalized.map(\.rawValue), forKey: Self.actionsKey)
        defaults.set(normalizedAddressAction.rawValue, forKey: Self.addressActionKey)
        if let moreActions { saveMoreActions(moreActions) }
        if let leadingAction {
            self.leadingAction = Self.normalizedLeadingAction(leadingAction)
            defaults.set(self.leadingAction.rawValue, forKey: Self.leadingActionKey)
        }
        if let automaticMini { defaults.set(automaticMini, forKey: Self.automaticMiniKey) }
        if let automaticVideo {
            self.automaticVideo = automaticVideo
            defaults.set(automaticVideo, forKey: Self.automaticVideoKey)
        }
        if let size {
            self.size = Self.normalizedSize(size)
            defaults.set(self.size, forKey: Self.sizeKey)
        }
    }

    func saveMoreActions(_ actions: [BrowserToolbarAction]) {
        var menu = BrowserMoreMenu(layout: moreMenu.layout, slots: Array(actions.prefix(moreMenu.layout.capacity)))
        let hidden = moreMenu.slots.dropFirst(moreMenu.layout.capacity)
        if !hidden.isEmpty { menu = BrowserMoreMenu(layout: menu.layout, slots: menu.slots + hidden) }
        saveMoreMenu(menu)
    }

    func saveMoreMenu(_ menu: BrowserMoreMenu) {
        moreMenu = menu
        // Older clients read and write just the first 12 positions. They must
        // not erase the extra tools when editing a synced toolbar.
        let split = Self.defaultMoreActions.count
        defaults.set(menu.slots.prefix(split).map(\.rawValue), forKey: Self.moreActionsKey)
        defaults.set(menu.slots.dropFirst(split).map(\.rawValue), forKey: Self.moreExtraActionsKey)
        defaults.set(menu.layout.rawValue, forKey: Self.moreLayoutKey)
    }

    func resetMoreActions() { saveMoreMenu(BrowserMoreMenu()) }

    private static func decodedMoreMenu(from defaults: UserDefaults) -> BrowserMoreMenu {
        let layout = defaults.string(forKey: moreLayoutKey).flatMap(BrowserMoreMenuLayout.init(rawValue:)) ?? .threeByFour
        let first = defaults.stringArray(forKey: moreActionsKey) ?? []
        let extra = defaults.stringArray(forKey: moreExtraActionsKey) ?? []
        var slots = defaultMoreActions
        for (index, raw) in first.prefix(slots.count).enumerated() {
            if let action = BrowserToolbarAction(rawValue: raw) { slots[index] = action }
        }
        let limit = BrowserMoreMenuLayout.fiveByFive.capacity - slots.count
        slots += extra.prefix(limit).map { BrowserToolbarAction(rawValue: $0) ?? .none }
        return BrowserMoreMenu(layout: layout, slots: slots)
    }

    func reset() {
        save(actions: Self.defaultActions, addressAction: Self.defaultAddressAction,
             leadingAction: Self.defaultLeadingAction, size: Self.defaultSize, automaticVideo: Self.defaultAutomaticVideo,
             automaticMini: Self.defaultAutomaticMini)
    }

    func reloadFromDefaults() {
        automaticVideo = Self.readFlag(Self.automaticVideoKey, from: defaults, fallback: Self.defaultAutomaticVideo)
        size = Self.readSize(from: defaults)
        leadingAction = Self.normalizedLeadingAction(defaults.string(forKey: Self.leadingActionKey).flatMap(BrowserToolbarAction.init(rawValue:)))
        moreMenu = Self.decodedMoreMenu(from: defaults)
        actions = Self.decodedActions(from: defaults) ?? Self.defaultActions
        addressAction = Self.normalizedAddressAction(
            defaults.string(forKey: Self.addressActionKey)
                .flatMap(BrowserToolbarAction.init(rawValue:))
        )
    }

    private static func readSize(from defaults: UserDefaults) -> Double {
        guard defaults.object(forKey: sizeKey) != nil else { return defaultSize }
        return normalizedSize(defaults.double(forKey: sizeKey))
    }

    private static func normalizedSize(_ size: Double) -> Double {
        guard size.isFinite, size > 0 else { return defaultSize }
        return min(sizeRange.upperBound, max(sizeRange.lowerBound, size))
    }

    static func normalized(_ actions: [BrowserToolbarAction]) -> [BrowserToolbarAction] {
        var result = Array(actions.prefix(4)).map {
            $0 == .books ? .files : temporarilyUnavailableActions.contains($0) ? .none : $0
        }
        while result.count < 4 {
            result.append(defaultActions[result.count])
        }
        return result
    }

    static func normalizedLeadingAction(_ action: BrowserToolbarAction?) -> BrowserToolbarAction {
        guard let action, !unsupportedAddressActions.contains(action) else { return defaultLeadingAction }
        if action == .books { return .files }
        return temporarilyUnavailableActions.contains(action) ? .none : action
    }

    static func normalizedAddressAction(_ action: BrowserToolbarAction?) -> BrowserToolbarAction {
        guard let action, !unsupportedAddressActions.contains(action) else {
            return defaultAddressAction
        }
        if action == .books { return .files }
        guard !temporarilyUnavailableActions.contains(action) else { return .none }
        return action
    }

    private static func decodedActions(from defaults: UserDefaults) -> [BrowserToolbarAction]? {
        guard let values = defaults.stringArray(forKey: actionsKey), !values.isEmpty else { return nil }
        return normalized(values.prefix(defaultActions.count).enumerated().map { index, value in
            BrowserToolbarAction(rawValue: value) ?? defaultActions[index]
        })
    }
}
