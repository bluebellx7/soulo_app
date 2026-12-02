import Foundation

enum SearchPlatformURLInput {
    static func webURL(from value: String) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains(where: \.isWhitespace),
              let url = URL(string: value) ?? URLComponents(string: value)?.url,
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func searchTemplate(_ value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.contains("%@"),
              webURL(from: value.replacingOccurrences(of: "%@", with: "test")) != nil else { return nil }
        return value
    }

    static func derivedHomeURL(from template: String) -> String {
        guard let url = webURL(from: template.replacingOccurrences(of: "%@", with: "test")),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "" }
        components.path = ""
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.url?.absoluteString ?? ""
    }
}

struct SearchPlatformDraft: Identifiable {
    let id = UUID()
    let template: String
    let name: String?
    static let command = "add-search-platform"

    init?(link: URL) {
        guard link.scheme?.lowercased() == "soulo", link.host?.lowercased() == Self.command,
              link.user == nil, link.password == nil, link.port == nil, ["", "/"].contains(link.path),
              link.fragment == nil, link.absoluteString.utf8.count <= 12_288,
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              items.count == 1 || items.count == 2,
              Set(items.map(\.name)).count == items.count, items.allSatisfy({ ["name", "template"].contains($0.name) }),
              let value = items.first(where: { $0.name == "template" })?.value,
              value.utf8.count <= 4096,
              let template = SearchPlatformURLInput.searchTemplate(value),
              template.components(separatedBy: "%@").count == 2 else { return nil }
        let marker = "soulo-search-placeholder"
        guard !template.lowercased().contains(marker),
              let parts = URLComponents(string: template.replacingOccurrences(of: "%@", with: marker)),
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.percentEncodedPath.split(separator: "/").contains(where: { $0 == marker })
                || parts.queryItems?.contains(where: { $0.value == marker }) == true else { return nil }
        let displayName = items.first(where: { $0.name == "name" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = displayName.flatMap { (1...80).contains($0.count) ? $0 : nil }
        self.template = template
    }
}

enum PlatformInteractionType: String, Codable {
    case urlSearch       // Standard: load search URL directly
    case aiChat          // AI chat: need to inject text into chat input and send
}

struct SearchPlatform: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var iconName: String
    var searchURLTemplate: String
    var homeURL: String
    var region: PlatformRegion
    var isBuiltIn: Bool
    var isVisible: Bool
    var sortOrder: Int
    var usageCount: Int
    var isCustom: Bool
    var requiresLogin: Bool
    var interactionType: PlatformInteractionType
    var faviconURL: String?

    // Default init for backward compatibility
    init(id: UUID, name: String, iconName: String, searchURLTemplate: String, homeURL: String,
         region: PlatformRegion, isBuiltIn: Bool, isVisible: Bool, sortOrder: Int,
         usageCount: Int, isCustom: Bool,
         requiresLogin: Bool = false,
         interactionType: PlatformInteractionType = .urlSearch,
         faviconURL: String? = nil) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.searchURLTemplate = searchURLTemplate
        self.homeURL = homeURL
        self.region = region
        self.isBuiltIn = isBuiltIn
        self.isVisible = isVisible
        self.sortOrder = sortOrder
        self.usageCount = usageCount
        self.isCustom = isCustom
        self.requiresLogin = requiresLogin
        self.interactionType = interactionType
        self.faviconURL = faviconURL
    }

    // Custom Codable to handle backward compatibility with old cached data
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        iconName = try container.decode(String.self, forKey: .iconName)
        searchURLTemplate = try container.decode(String.self, forKey: .searchURLTemplate)
        homeURL = try container.decode(String.self, forKey: .homeURL)
        region = try container.decode(PlatformRegion.self, forKey: .region)
        isBuiltIn = try container.decode(Bool.self, forKey: .isBuiltIn)
        isVisible = try container.decode(Bool.self, forKey: .isVisible)
        sortOrder = try container.decode(Int.self, forKey: .sortOrder)
        usageCount = try container.decode(Int.self, forKey: .usageCount)
        isCustom = try container.decode(Bool.self, forKey: .isCustom)
        requiresLogin = try container.decodeIfPresent(Bool.self, forKey: .requiresLogin) ?? false
        interactionType = try container.decodeIfPresent(PlatformInteractionType.self, forKey: .interactionType) ?? .urlSearch
        faviconURL = try container.decodeIfPresent(String.self, forKey: .faviconURL)
    }

    /// A placeholder can be a query value or a single path segment. Encode
    /// delimiters for both so keywords never change the template's structure.
    func searchURL(for keyword: String) -> URL? {
        guard let encoded = SearchQueryEncoding.encode(keyword) else {
            return nil
        }
        let urlString = searchURLTemplate.replacingOccurrences(of: "%@", with: encoded)
        return URL(string: urlString) ?? URLComponents(string: urlString)?.url
    }

    mutating func recordUse() {
        if usageCount < 0 { usageCount = 0 }
        if usageCount < Int.max { usageCount += 1 }
    }

    var homePageURL: URL? {
        URL(string: homeURL) ?? URLComponents(string: homeURL)?.url
    }

    /// Xiaohongshu's web search and authentication flows require a desktop
    /// content mode inside WKWebView to remain fully usable.
    var requiresDesktopMode: Bool {
        name == "platform_xiaohongshu"
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: SearchPlatform, rhs: SearchPlatform) -> Bool {
        lhs.id == rhs.id
    }
}
