import CryptoKit
import Foundation

struct CustomizationTemplateLayout: Encodable {
    struct State: Codable, Equatable {
        var hidden: [String] = []
        var order: [String] = []
        var hiddenEntries: [String]?
        var colors: [String: String]?
        var title: String?
        var shortcutActions: [String]?
        var readingRoomShortcuts: [String]?
        var readingRoomShowsRecents: Bool?
        var shownCollections: [String]?
    }

    struct Section: Encodable {
        let id: String
        let selector: String
        let label: String
        let required: Bool

        init(_ id: String, _ selector: String, required: Bool = false) {
            self.id = id
            self.selector = selector
            self.label = CustomizationText.text("layout_section_" + id)
            self.required = required
        }
    }

    struct Theme: Encodable {
        let surface: String
        let ink: String
        let accent: String
        let shape: String

        init(_ surface: String, _ ink: String, _ accent: String, _ shape: String = "soft") {
            self.surface = surface
            self.ink = ink
            self.accent = accent
            self.shape = shape
        }
    }

    struct Shortcut: Encodable {
        let id: String
        let label: String
        let compactLabel: String?
        let icon: String
    }

    var id: String
    var name: String
    var theme: Theme
    var sections: [Section]
    var state = State()
    var labels: [String: String] = [:]
    var actionLabels: [String: String] = [:]
    var legacyTabs: String?
    var liveHome = false
    var homeDefaults = false
    var hasSavedLayout = false
    var shortcuts: [Shortcut]?
    var shortcutBar: String?
    var shortcutAnchor: String?
    var shortcutLimit = 5
    var catalogTemplate = false

    static let script = Bundle.main.url(forResource: "template-layout", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    static func catalogID(in source: String) -> String? {
        match(tagPattern, in: source) ?? catalogIDs[match(titlePattern, in: source) ?? ""]
    }

    // Previously installed catalog works still open their in-page tab switcher.
    static func legacyTabsPosition(in source: String) -> String? {
        switch catalogID(in: source) {
        case "daily-index" where source.contains("class=\"edition-bar\""): return ".edition-bar"
        case "command-line" where source.contains("<nav") && source.contains("'/t': 'tabs'"): return "main > nav"
        case "reading-room" where source.contains("class=\"study-tools\""): return ".study-tools"
        case "today-list" where source.contains("class=\"planner-tools\""): return ".planner-tools"
        default: return nil
        }
    }

    private static let genericTheme = Theme("", "", "")
    private static let tagPattern = try! NSRegularExpression(
        pattern: #"(?i)<meta\s+name\s*=\s*["']soulo-layout["']\s+content\s*=\s*["']([a-z0-9-]+)["'][^>]*>"#
    )
    private static let titlePattern = try! NSRegularExpression(pattern: #"(?i)<title>\s*([^<]+?)\s*</title>"#)

    @MainActor
    static func configuration(for html: CustomizationHTML, module: CustomizationModule,
                              restoresState: Bool) -> Self? {
        guard module.isLanding, !html.isBuiltInHomeTemplate else { return nil }
        let source = html.source
        let title = match(titlePattern, in: source)
        let id = catalogID(in: source)
            ?? (html.usesStandardNewTab && module == .newTab ? "standard-new-tab" : nil)
        var configuration = id.flatMap { catalog($0, title: title) } ?? {
            let fingerprint = SHA256.hash(data: Data(source.utf8)).description
            return Self(id: fingerprint, name: title ?? "", theme: genericTheme, sections: [])
        }()
        configuration.labels = [
            "title": CustomizationText.text(module == .home ? "home_cfg_title" : "layout_new_tab"),
            "help": CustomizationText.text("layout_help"),
            "done": AppLocalization.string("done"),
            "reset": CustomizationText.text("home_cfg_reset"),
            "up": CustomizationText.text("layout_move_up"),
            "down": CustomizationText.text("layout_move_down"),
            "section": CustomizationText.text("layout_section_number"),
            "header": CustomizationText.text("layout_section_heading"),
            "nav": CustomizationText.text("layout_section_tools"),
            "footer": CustomizationText.text("layout_section_browserTools")
        ]
        for key in ["contents", "entries", "appearance", "background", "card", "ink", "accent", "original",
                    "title", "resetColor", "searchOptions", "voice", "submit", "settings", "add", "clear",
                    "previous", "next", "today", "weather", "filter", "timer", "contrast",
                    "tasks", "empty", "shortcuts", "addShortcut", "emptyShortcut", "theme", "searchButtons", "templateButtons"] {
            configuration.labels["option_" + key] = CustomizationText.text("layout_option_" + key)
        }
        configuration.actionLabels = Dictionary(uniqueKeysWithValues: CustomizationHTML.actions(for: module).map { ($0.rawValue, $0.title) })
        configuration.homeDefaults = module == .home
        configuration.liveHome = module == .home && restoresState
        if module == .home {
            configuration.legacyTabs = legacyTabsPosition(in: source)
        }
        if configuration.catalogTemplate || source.contains("data-soulo-shortcuts") {
            configuration.shortcuts = CustomizationHTML.actions(for: module).map {
                let compactLabel: String? = switch $0 {
                case .extensions: AppLocalization.string("extensions")
                case .browserToolbar: CustomizationText.text("layout_short_browser_toolbar")
                case .homeToolbar: CustomizationText.text("layout_short_home_toolbar")
                case .webAppearance: CustomizationText.text("layout_short_web_appearance")
                case .websiteZoom: CustomizationText.text("layout_short_page_zoom")
                case .browsingDisplay: CustomizationText.text("layout_short_browsing_display")
                default: nil
                }
                return Shortcut(id: $0.rawValue, label: $0.title, compactLabel: compactLabel,
                                icon: $0 == .tabs ? "square.on.square" : $0.symbol)
            }
            configuration.labels["moveEarlier"] = CustomizationText.text("layout_move_earlier")
            configuration.labels["moveLater"] = CustomizationText.text("layout_move_later")
        }
        if restoresState,
           let data = CustomizationLibrary.shared.templateLayoutData(for: module, id: configuration.id),
           let state = configuration.validatedState(String(decoding: data, as: UTF8.self)) {
            configuration.state = state
            configuration.hasSavedLayout = true
        }
        return configuration
    }

    func encoded() -> String? {
        (try? JSONEncoder().encode(self))?.base64EncodedString()
    }

    func fittingTopSpacing(in source: String) -> String {
        let padding: (old: Int, compact: Int)
        switch id {
        case "app-desk": padding = (68, 18)
        case "panorama": padding = (64, 14)
        case "pocket-tools", "tile-desk": padding = (58, 16)
        case "quiet-grid": padding = (70, 18)
        case "tidal-desk": padding = (58, 12)
        case "daily-index": padding = (58, 12)
        case "command-line": padding = (58, 14)
        case "reading-room", "today-list": padding = (58, 16)
        default: return source
        }
        return source.replacingOccurrences(
            of: "calc(env(safe-area-inset-top) + \(padding.old)px)",
            with: "calc(env(safe-area-inset-top) + \(padding.compact)px + var(--soulo-top-controls-space, \(padding.old - padding.compact)px))"
        )
    }

    @MainActor
    func validatedState(_ json: String) -> State? {
        let data = Data(json.utf8)
        guard data.count <= 8192, let state = try? JSONDecoder().decode(State.self, from: data) else { return nil }
        let ids = Set(sections.map(\.id))
        let hiddenEntries = state.hiddenEntries ?? []
        let colors = state.colors ?? [:]
        let shownCollections = state.shownCollections ?? []
        for selection in [state.shortcutActions, state.readingRoomShortcuts].compactMap({ $0 }) {
            guard let shortcuts, selection.count <= shortcutLimit, Set(selection).count == selection.count,
                  Set(selection).isSubset(of: Set(shortcuts.map(\.id))) else { return nil }
        }
        if (state.readingRoomShowsRecents != nil || state.readingRoomShortcuts != nil), id != "reading-room" { return nil }
        guard state.hidden.count <= 24, state.order.count <= 24,
              shownCollections.count <= 2, Set(shownCollections).count == shownCollections.count,
              Set(shownCollections).isSubset(of: ["favorites", "recent"]),
              Set(state.hidden).count == state.hidden.count, Set(state.order).count == state.order.count,
              hiddenEntries.count <= 96, Set(hiddenEntries).count == hiddenEntries.count,
              hiddenEntries.allSatisfy({ $0.range(of: #"^[a-zA-Z0-9_-]{1,64}$"#, options: .regularExpression) != nil }),
              (state.title?.count ?? 0) <= 80,
              colors.allSatisfy({ ["background", "card", "ink", "accent"].contains($0.key)
                  && $0.value.range(of: #"^#[a-fA-F0-9]{6}$"#, options: .regularExpression) != nil }),
              (state.hidden + state.order).allSatisfy({ id in
                  ids.contains(id) || (sections.isEmpty && id.range(of: #"^(block-[0-9]{1,2}|[a-z0-9-]{1,40})$"#,
                                                               options: .regularExpression) != nil)
              }) else { return nil }
        return state
    }

    private static func match(_ pattern: NSRegularExpression, in source: String) -> String? {
        guard let result = pattern.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let range = Range(result.range(at: 1), in: source) else { return nil }
        return String(source[range])
    }

    private static let catalogIDs: [String: String] = [
        "应用桌面": "app-desk", "指令页": "command-line", "每日索引": "daily-index", "壁纸首页": "panorama",
        "口袋工具箱": "pocket-tools", "留白桌面": "quiet-grid", "阅览台": "reading-room", "潮汐桌面": "tidal-desk",
        "磁贴桌面": "tile-desk", "今日清单": "today-list", "书签抽屉": "bookmark-drawer", "收藏检索": "bookmark-drawer",
        "色彩研究": "color-study", "配色主题": "color-study", "晨昏时钟": "daylight-clock", "专注计时": "focus-session",
        "夜窗": "night-window", "浅夜窗口": "night-window", "单页便笺": "single-sheet", "一页纸": "single-sheet",
        "一周卡片": "week-card", "本周桌签": "week-card", "窗边小憩": "window-seat"
    ]

    private static func catalog(_ id: String, title: String?) -> Self? {
        let theme: Theme
        let sections: [Section]
        switch id {
        case "app-desk":
            theme = .init("#202b3b", "#edf4fd", "#a2cdfd", "glass")
            sections = [
                .init("heading", ".hero-head"), .init("search", "main > .search"),
                .init("clock", ".top .clock"), .init("weather", ".top .weather"),
                .init("favorites", "#favorite-section"), .init("notes", ".notebook"),
                .init("quote", "#quote-card"), .init("recent", "#recent-section"), .init("tools", "#groups")
            ]
        case "command-line":
            theme = .init("#101915", "#bdf5cd", "#83e7a2", "terminal")
            sections = [
                .init("heading", ".chrome-bar"), .init("search", ".search-slot"), .init("recent", "#commands"),
                .init("tools", "main > nav", required: true)
            ]
        case "daily-index":
            theme = .init("#f4eddf", "#25282b", "#9c4335", "paper")
            sections = [
                .init("heading", ".mast"), .init("search", ".search-slot"),
                .init("favorites", ".columns > section:first-child"),
                .init("recent", ".columns > section:last-child"),
                .init("tools", "main > footer", required: true)
            ]
        case "panorama":
            theme = .init("#222638", "#fff9ef", "#ffbf96", "glass")
            sections = [.init("heading", ".ambient-head"), .init("search", ".panel > form"),
                        .init("tools", ".panel > nav", required: true)]
        case "pocket-tools":
            theme = .init("#f5ede8", "#372d33", "#92576d", "soft")
            sections = [
                .init("heading", ".head"), .init("search", ".search-slot"),
                .init("library", ".bay:not(.sage)"), .init("browserTools", ".bay.sage", required: true)
            ]
        case "quiet-grid":
            theme = .init("#ecf1ff", "#222e54", "#425fbc")
            sections = [
                .init("heading", ".top-bar"), .init("search", "main > .search"), .init("calendar", ".month"),
                .init("tasks", ".tasks"), .init("tools", ".dock", required: true)
            ]
        case "reading-room":
            theme = .init("#faf0e5", "#543a28", "#8b5735", "paper")
            sections = [.init("search", ".search-slot"), .init("tools", ".study-tools"),
                        .init("favorites", ".sections:not(.sl-reading-recents)"), .init("heading", ".header-top"),
                        .init("recent", ".sl-reading-recents")]
        case "tidal-desk":
            theme = .init("#132c3e", "#eaf9f6", "#83e4d5", "glass")
            sections = [
                .init("date", ".cover-meta, .cover > .date"), .init("heading", ".cover h1"), .init("search", ".search-slot, .cover form"),
                .init("tools", "#dock", required: true),
                .init("favorites", "[aria-labelledby=bookmarks-heading]"),
                .init("recent", "[aria-labelledby=recents-heading]")
            ]
        case "tile-desk":
            theme = .init("#eee5f7", "#322140", "#6e4d9d")
            sections = [.init("heading", ".head"), .init("search", ".search-slot"),
                        .init("favorites", "[data-pane=bookmarks]"), .init("recent", "[data-pane=recentSearches]"),
                        .init("collections", "#tiles"), .init("tools", ".tools", required: true)]
        case "today-list":
            theme = .init("#f7e9d6", "#462f27", "#a64d3b", "paper")
            sections = [.init("heading", ".top"), .init("search", ".search-slot"), .init("tasks", ".sheet"),
                        .init("tools", ".planner-tools", required: true)]
        case "bookmark-drawer":
            theme = .init("#eaf0ee", "#233831", "#246756", "paper")
            sections = [.init("heading", ".top"), .init("filter", ".filter-box"),
                        .init("favorites", "#drawer"), .init("search", ".search-wrap")]
        case "color-study":
            theme = .init("#f0e6f3", "#352841", "#764795", "soft")
            sections = [.init("heading", ".head"), .init("swatches", ".swatches"), .init("search", ".search-wrap")]
        case "daylight-clock":
            theme = .init("#262520", "#fff6e6", "#f6ce92", "glass")
            sections = [.init("date", "#date-line"), .init("clock", "#clock"),
                        .init("greeting", "#greeting"), .init("tools", ".tools", required: true)]
        case "focus-session":
            theme = .init("#242e47", "#eef1ff", "#adbbff", "soft")
            sections = [.init("heading", ".top"), .init("timer", ".dial-wrap"),
                        .init("notes", ".intent-wrap"), .init("durations", ".durations"),
                        .init("controls", ".controls", required: true), .init("search", ".search-wrap")]
        case "night-window":
            theme = .init("#171b30", "#eef2ff", "#a9b8ff", "glass")
            sections = [.init("heading", ".head"), .init("search", "main > .search"),
                        .init("recent", "#night-links"), .init("tools", "main > nav")]
        case "single-sheet":
            theme = .init("#f6efd9", "#493a2a", "#8c651f", "paper")
            sections = [.init("heading", ".head"), .init("notes", ".note"), .init("search", ".search-wrap")]
        case "week-card":
            theme = .init("#f0e8e0", "#383735", "#8a5741", "soft")
            sections = [.init("heading", ".head"), .init("calendar", ".week"),
                        .init("notes", ".memo-card"), .init("search", ".search-wrap")]
        case "window-seat":
            theme = .init("#f5eadb", "#44322d", "#9d5441", "soft")
            sections = [.init("greeting", "#greeting"), .init("illustration", ".portrait"), .init("search", ".search-wrap")]
        case "standard-new-tab":
            theme = genericTheme
            sections = [.init("heading", "main > header"), .init("search", "main > form"),
                        .init("favorites", ".details")]
        default:
            return nil
        }
        var layout = Self(id: id, name: title ?? "", theme: theme, sections: sections)
        layout.catalogTemplate = true
        for kind in ["favorites", "recent"] where !sections.contains(where: { $0.id == kind }) {
            layout.sections.append(.init(kind, "[data-sl-collection=\(kind)]"))
        }
        switch id {
        case "command-line", "night-window": layout.shortcutBar = "main > nav"
        case "daily-index": layout.shortcutBar = "main > footer"
        case "panorama": layout.shortcutBar = ".panel > nav"
        case "quiet-grid":
            layout.shortcutBar = ".dock"
            layout.shortcutLimit = 6
        case "reading-room": layout.shortcutBar = ".study-tools"
        case "tidal-desk": layout.shortcutBar = "#dock"
        case "tile-desk": layout.shortcutBar = ".tools"
        case "today-list": layout.shortcutBar = ".planner-tools"
        case "app-desk": layout.shortcutAnchor = "main > .search"
        case "pocket-tools": layout.shortcutAnchor = ".search-slot"
        case "daylight-clock": layout.shortcutAnchor = "main > .tools"
        case "standard-new-tab": layout.shortcutAnchor = "main > form"
        default: layout.shortcutAnchor = ".search-wrap"
        }
        return layout
    }
}
