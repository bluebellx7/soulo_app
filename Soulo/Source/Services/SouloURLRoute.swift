import Foundation

/// Pure parser shared by external URL entry, Universal Links, and regression tests.
/// Query values are decoded exactly once by URLComponents.
enum SouloURLRoute: Equatable {
    case home
    case search(String?)
    case platformSearch(String, String?)
    case open(URL)
    case download(URL)
    case installExtension(URL)
    case scan
    case files
    case bookmarks
    case history
    case playbackHistory
    case playLast
    case downloads
    case widget(SouloCustomWidgetConfiguration.Destination)
    /// A published custom-market work; the version in the link is only a hint.
    case customMarket(workID: String)
    case customMarketWebLogin(ticket: String)

    static func parse(_ url: URL) -> Self? {
        // Universal Link for published custom-market works: https://soulo.dkluge.com/custom-market/work/<uuid>
        if let universal = parseUniversalCustomMarketLink(url) {
            return universal
        }
        // Default-browser and direct Open In deliveries arrive as the web URL
        // itself rather than as a soulo:// wrapper.
        if let directWebURL = webURL(url.absoluteString) {
            return .open(directWebURL)
        }
        guard url.scheme?.lowercased() == "soulo",
              let separator = url.absoluteString.range(of: "://"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let tail = String(url.absoluteString[separator.upperBound...])
        let command = (components.host ?? "").lowercased()
        func query(_ names: [String]) -> String? {
            components.queryItems?.first(where: { names.contains($0.name.lowercased()) })?.value
        }
        func argument(_ names: [String]) -> String? {
            let path = String(components.percentEncodedPath.drop(while: { $0 == "/" }))
            guard !path.isEmpty else { return query(names) }
            // Legacy path form may contain a nested URL with its own query/fragment.
            if let slash = tail.firstIndex(of: "/") {
                return decodedArgument(String(tail[tail.index(after: slash)...]))
            }
            return nil
        }
        switch command {
        case "", "home": return .home
        case "action": return nil // Reserved for App Intents/share-extension handoff.
        case SearchPlatformDraft.command: return nil // Requires a link tap in the browser.
        case "search":
            let platforms = components.queryItems?.filter { $0.name.lowercased() == "platform" } ?? []
            if !platforms.isEmpty, ["", "/"].contains(components.path) {
                guard platforms.count == 1, let key = platforms.first?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                      SouloCustomWidgetConfiguration.platformURL(key) != nil else { return nil }
                let text = query(["q", "text", "query"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                return .platformSearch(key, text.flatMap { $0.isEmpty ? nil : $0 })
            }
            let value = argument(["q", "text", "query"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .search(value.flatMap { $0.isEmpty ? nil : $0 })
        case "open":
            return argument(["url"]).flatMap(webURL).map(Self.open)
        case "download":
            return argument(["url"]).flatMap(webURL).map(Self.download)
        case "install-extension":
            guard let value = argument(["url"]), let target = webURL(value),
                  target.user == nil, target.password == nil,
                  (try? WebExtensionStoreLinkResolver.resolve(target.absoluteString)) != nil else { return nil }
            return .installExtension(target)
        case "qrcode", "scan": return .scan
        case "files", "books", "bookshelf": return .files
        case "bookmarks": return .bookmarks
        case "history": return .history
        case "playback-history": return .playbackHistory
        case "play-last":
            guard components.user == nil, components.password == nil, components.port == nil,
                  ["", "/"].contains(components.path), components.query == nil, components.fragment == nil else { return nil }
            return .playLast
        case "downloads": return .downloads
        case "custom-market":
            // soulo://custom-market/work/<uuid>?version=<n>: nothing else is accepted.
            let parts = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard components.user == nil, components.password == nil, components.port == nil, components.fragment == nil,
                  parts.count == 2 else { return nil }
            if parts[0] == "login", components.query == nil,
               parts[1].range(of: #"^[A-Za-z0-9_-]{32}$"#, options: .regularExpression) != nil {
                return .customMarketWebLogin(ticket: parts[1])
            }
            guard parts[0] == "work", let id = UUID(uuidString: parts[1]),
                  components.queryItems?.allSatisfy({ $0.name == "version" }) ?? true else { return nil }
            return .customMarket(workID: id.uuidString.lowercased())
        case "widget":
            guard components.user == nil, components.password == nil, components.port == nil,
                  components.query == nil, components.fragment == nil,
                  components.path.split(separator: "/").count == 1,
                  let value = SouloCustomWidgetConfiguration.Destination(rawValue: String(components.path.dropFirst())),
                  value.url?.host == "widget" else { return nil }
            return .widget(value)
        default:
            // Short form: soulo://<search text or http(s) URL>.
            if !command.isEmpty, tail.lowercased().hasPrefix(command + "//") {
                return webURL(command + ":" + tail.dropFirst(command.count)).map(Self.open)
            }
            guard let value = decodedArgument(tail), !value.isEmpty else { return nil }
            if let target = webURL(value) { return .open(target) }
            guard !value.contains("://") else { return nil }
            return .search(value)
        }
    }

    static func parseUniversalCustomMarketLink(_ url: URL) -> Self? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "soulo.dkluge.com",
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil else { return nil }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 3, parts[0] == "custom-market", parts[1] == "work",
              let id = UUID(uuidString: parts[2]),
              components.queryItems?.allSatisfy({ $0.name == "version" }) ?? true else { return nil }
        return .customMarket(workID: id.uuidString.lowercased())
    }

    private static func decodedArgument(_ value: String) -> String? {
        if value.lowercased().hasPrefix("https://") || value.lowercased().hasPrefix("http://") { return value }
        return value.removingPercentEncoding
    }

    private static func webURL(_ value: String) -> URL? {
        guard !value.contains(where: \.isWhitespace),
              let parts = URLComponents(string: value),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              !(parts.host ?? "").isEmpty else { return nil }
        return parts.url
    }
}

extension SearchPlatform {
    /// Built-in names travel across installations. User-created engines keep their local identity after renaming.
    var shortcutID: String {
        guard isBuiltIn, name.hasPrefix("platform_") else { return id.uuidString }
        return String(name.dropFirst("platform_".count))
    }

    static func shortcut(_ key: String, in platforms: [SearchPlatform]) -> SearchPlatform? {
        if let id = UUID(uuidString: key) {
            return platforms.first { $0.id == id && $0.isVisible }
        }
        let normalized = key.lowercased()
        let matches = platforms.filter {
            $0.isVisible && $0.isBuiltIn && ($0.shortcutID == normalized || $0.name == normalized)
        }
        return matches.count == 1 ? matches.first : nil
    }
}
