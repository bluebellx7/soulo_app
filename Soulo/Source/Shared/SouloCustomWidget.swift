import SwiftUI

struct SouloCustomWidgetConfiguration: Codable, Equatable {
    static let kind = "com.dkluge.Soulo.custom"
    static let maximumBytes = 8 * 1024

    enum Palette: String, Codable, CaseIterable {
        case wallpaper, ink, paper, forest

        var colors: [Color] {
            switch self {
            case .wallpaper: [Color(red: 0.14, green: 0.25, blue: 0.39), Color(red: 0.06, green: 0.12, blue: 0.22)]
            case .ink: [Color(red: 0.12, green: 0.17, blue: 0.30), Color(red: 0.06, green: 0.08, blue: 0.16)]
            case .paper: [Color(red: 0.996, green: 0.976, blue: 0.933), Color(red: 0.935, green: 0.885, blue: 0.805)]
            case .forest: [Color(red: 0.11, green: 0.29, blue: 0.23), Color(red: 0.05, green: 0.16, blue: 0.13)]
            }
        }

        var foreground: Color { self == .paper ? Color(red: 0.19, green: 0.13, blue: 0.10) : Color(red: 0.97, green: 0.98, blue: 0.99) }

        var accent: Color {
            switch self {
            case .wallpaper: Color(red: 0.54, green: 0.84, blue: 1.0)
            case .ink: Color(red: 0.62, green: 0.76, blue: 1.0)
            case .paper: Color(red: 0.68, green: 0.30, blue: 0.18)
            case .forest: Color(red: 0.56, green: 0.89, blue: 0.76)
            }
        }

        var glow: Color {
            switch self {
            case .wallpaper: Color(red: 0.42, green: 0.74, blue: 0.96).opacity(0.24)
            case .ink: Color(red: 0.45, green: 0.58, blue: 0.98).opacity(0.24)
            case .paper: Color(red: 0.95, green: 0.78, blue: 0.55).opacity(0.26)
            case .forest: Color(red: 0.44, green: 0.84, blue: 0.68).opacity(0.22)
            }
        }

        var surfaceFill: Color {
            self == .paper ? Color.white.opacity(0.68) : Color.white.opacity(0.11)
        }

        var surfaceStroke: Color {
            self == .paper ? Color(red: 0.35, green: 0.25, blue: 0.18).opacity(0.14) : Color.white.opacity(0.18)
        }
    }

    enum Destination: String, Codable, CaseIterable {
        case home, search, files, downloads, bookmarks, history, playbackHistory, playLast
        case scan, newTab, privateSearch, wallpaper, settings, platforms, extensions, wifiTransfer, storage

        var url: URL? {
            switch self {
            case .home, .search, .files, .downloads, .bookmarks, .history, .scan:
                URL(string: "soulo://" + rawValue)
            case .playLast:
                URL(string: "soulo://play-last")
            case .playbackHistory:
                URL(string: "soulo://playback-history")
            default:
                URL(string: "soulo://widget/" + rawValue)
            }
        }
        var symbol: String {
            switch self {
            case .home: "house"
            case .search: "magnifyingglass"
            case .files: "folder"
            case .downloads: "arrow.down.circle"
            case .bookmarks: "bookmark"
            case .history: "clock.arrow.circlepath"
            case .playbackHistory: "play.rectangle"
            case .playLast: "play.circle"
            case .scan: "qrcode.viewfinder"
            case .newTab: "plus.square"
            case .privateSearch: "eye.slash"
            case .wallpaper: "photo"
            case .settings: "gearshape"
            case .platforms: "square.grid.2x2"
            case .extensions: "puzzlepiece.extension"
            case .wifiTransfer: "wifi"
            case .storage: "internaldrive"
            }
        }
    }

    struct Feed: Codable, Equatable {
        var url: String
        var path: [String]
        var prefix: String?
        var suffix: String?
        var fallback: String
        var refreshMinutes: Int?

        var refreshInterval: TimeInterval { Double(refreshMinutes ?? 1_440) * 60 }
        var endpoint: URL? { SouloCustomWidgetConfiguration.httpsURL(url) }

        var isValid: Bool {
            endpoint != nil && path.count <= 12 && path.allSatisfy { !$0.isEmpty && $0.count <= 64 }
                && !fallback.isEmpty && fallback.count <= 160 && (prefix?.count ?? 0) <= 24
                && (suffix?.count ?? 0) <= 24 && (30...1_440).contains(refreshMinutes ?? 1_440)
        }

        func value(from data: Data) throws -> String {
            var value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            for key in path {
                if let object = value as? [String: Any], let next = object[key] { value = next }
                else if let array = value as? [Any], let index = Int(key), array.indices.contains(index) { value = array[index] }
                else { throw CocoaError(.coderReadCorrupt) }
            }
            let text: String
            if let string = value as? String { text = string }
            else if let number = value as? NSNumber { text = number.stringValue }
            else { throw CocoaError(.coderReadCorrupt) }
            let singleLine = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !singleLine.isEmpty else { throw CocoaError(.coderReadCorrupt) }
            return (prefix ?? "") + String(singleLine.prefix(160)) + (suffix ?? "")
        }

        func fetch() async throws -> String {
            guard let endpoint else { throw URLError(.badURL) }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 5
            configuration.timeoutIntervalForResource = 7
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            var request = URLRequest(url: endpoint)
            request.setValue("Soulo Widget (https://soulo.dkluge.com/)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json, application/geo+json", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request)
            let maximumBytes = 64 * 1024
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.url?.scheme == "https", http.expectedContentLength <= maximumBytes else {
                throw URLError(.badServerResponse)
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            return try value(from: data)
        }
    }

    enum Layout: String, Codable { case shortcuts }

    static func platformURL(_ key: String) -> URL? {
        guard (1...80).contains(key.utf8.count), key.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        var link = URLComponents()
        link.scheme = "soulo"
        link.host = "search"
        link.queryItems = [URLQueryItem(name: "platform", value: key)]
        return link.url
    }

    struct Shortcut: Codable, Equatable {
        var title: String
        var destination: Destination?
        var url: String?
        var platform: String?
        var icon: String?

        var link: URL? {
            if let platform {
                guard destination == nil, url == nil else { return nil }
                return SouloCustomWidgetConfiguration.platformURL(platform)
            }
            if let destination, url == nil { return destination.url }
            guard destination == nil, let url, let target = SouloCustomWidgetConfiguration.httpsURL(url) else { return nil }
            var link = URLComponents()
            link.scheme = "soulo"
            link.host = "open"
            link.queryItems = [URLQueryItem(name: "url", value: target.absoluteString)]
            return link.url
        }

        var defaultSymbol: String { platform != nil ? "magnifyingglass" : destination?.symbol ?? "link" }
        var symbol: String { icon ?? defaultSymbol }
    }

    struct Colors: Codable, Equatable {
        var background: String?
        var text: String?
        var accent: String?

        var isValid: Bool { [background, text, accent].compactMap { $0 }.allSatisfy { Self.rgb($0) != nil } }

        static func rgb(_ value: String?) -> UInt32? {
            guard let value, value.utf8.count == 7, value.hasPrefix("#"),
                  value.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
            else { return nil }
            return UInt32(value.dropFirst(), radix: 16)
        }

        static func color(_ value: String?) -> Color? {
            guard let rgb = rgb(value) else { return nil }
            return Color(red: Double((rgb >> 16) & 255) / 255,
                         green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        }

        var backgroundIsLight: Bool {
            guard let rgb = Self.rgb(background) else { return false }
            let red = Double((rgb >> 16) & 255)
            let green = Double((rgb >> 8) & 255)
            let blue = Double(rgb & 255)
            return 0.299 * red + 0.587 * green + 0.114 * blue >= 145
        }
    }

    let version: Int
    var title: String
    var subtitle: String?
    var palette: Palette
    var destination: Destination
    var feed: Feed?
    var shortcuts: [Shortcut]?
    var symbol: String?
    var tapURL: String?
    var colors: Colors?
    var layout: Layout?
    var shortcutLimit: Int { layout == .shortcuts ? 16 : 3 }

    var displaySymbol: String { symbol ?? destination.symbol }
    var textColor: Color {
        if let text = Colors.color(colors?.text) { return text }
        if let colors, colors.background != nil { return colors.backgroundIsLight ? .black : .white }
        return palette.foreground
    }
    var accentColor: Color {
        Colors.color(colors?.accent) ?? (colors?.background == nil ? palette.accent : textColor)
    }
    var widgetURL: URL? {
        if layout == .shortcuts { return shortcuts?.first?.link }
        if let tapURL { return Shortcut(title: title, destination: nil, url: tapURL).link }
        return destination.url
    }

    static let standard = Self(version: 1, title: "Soulo", subtitle: nil, palette: .wallpaper, destination: .search)

    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SouloSharedConstants.appGroupIdentifier)?
            .appendingPathComponent("CustomWidget.json", isDirectory: false)
    }

    static func load() -> Self? {
        guard let fileURL, let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...maximumBytes).contains(size), let data = try? Data(contentsOf: fileURL),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.invalidField == nil else { return nil }
        return value
    }

    var invalidField: String? {
        if version != 1 { return "version" }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > 28 { return "title" }
        if (subtitle?.count ?? 0) > 60 { return "subtitle" }
        if let feed, !feed.isValid { return "feed" }
        if layout == .shortcuts {
            if shortcuts?.isEmpty != false { return "shortcuts" }
            if feed != nil { return "feed" }
            if tapURL != nil { return "tapURL" }
        }
        if let shortcuts, shortcuts.count > shortcutLimit || shortcuts.contains(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.title.count > 18 || $0.link == nil
                || ($0.icon.map { $0.count > 48 || UIImage(systemName: $0) == nil } ?? false)
        }) { return "shortcuts" }
        if let symbol, symbol.count > 48 || UIImage(systemName: symbol) == nil { return "symbol" }
        if tapURL != nil, widgetURL == nil { return "tapURL" }
        if let colors, !colors.isValid { return "colors" }
        return nil
    }

    private static func httpsURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 2_048, !raw.contains(where: \.isWhitespace),
              let parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }
}

struct SouloCustomWidgetContent: View {
    let configuration: SouloCustomWidgetConfiguration
    let isWide: Bool
    var feedValue: String? = nil
    var linksEnabled = false
    var isLarge = false

    var body: some View {
        Group {
            if configuration.layout == .shortcuts {
                shortcutGrid
            } else if configuration.feed != nil {
                standardContent
            } else {
                switch configuration.destination {
                case .scan: scanContent
                case .bookmarks: shelfContent
                case .wifiTransfer: transferContent
                case .privateSearch: quietContent
                case .platforms: platformContent
                case .wallpaper: wallpaperContent
                case .downloads: downloadContent
                case .storage: storageContent
                default: standardContent
                }
            }
        }
        .foregroundStyle(configuration.textColor)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var palette: SouloCustomWidgetConfiguration.Palette { configuration.palette }

    private var shortcutGrid: some View {
        let items = configuration.shortcuts ?? []
        let capacity = isLarge ? 16 : isWide ? 8 : 4
        let count = min(items.count, capacity)
        let columns = min(max(count, 1), isLarge && (5...9).contains(count) ? 3 : isWide ? 4 : 2)
        let rows = max(1, (count + columns - 1) / columns)
        return VStack(spacing: 6) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(0..<columns, id: \.self) { column in
                        let index = row * columns + column
                        if index < count {
                            let item = items[index]
                            if linksEnabled, let link = item.link {
                                Link(destination: link) { gridItem(item) }
                                    .buttonStyle(.plain)
                            } else {
                                gridItem(item)
                            }
                        } else {
                            Color.clear.accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func gridItem(_ item: SouloCustomWidgetConfiguration.Shortcut) -> some View {
        VStack(spacing: isLarge ? 6 : 2) {
            Image(systemName: item.symbol)
                .font(.system(size: isLarge ? 23 : 18, weight: .medium))
                .foregroundStyle(configuration.accentColor)
                .frame(height: isLarge ? 26 : 20)
            Text(item.title)
                .font(.caption2.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.surfaceFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
    }

    private var standardContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                glyphBadge(size: 17, box: 36, corner: 11)
                Spacer(minLength: 0)
                shortcutStrip
            }
            Spacer(minLength: 6)
            if let feed = configuration.feed {
                Text(configuration.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(configuration.accentColor)
                    .lineLimit(1)
                Text(feedValue ?? feed.fallback)
                    .font(isWide ? .headline.weight(.semibold) : .subheadline.weight(.semibold))
                    .lineLimit(isWide ? 3 : 4)
            } else {
                textBlock
            }
        }
    }

    @ViewBuilder private var shortcutStrip: some View {
        if isWide, let shortcuts = configuration.shortcuts, !shortcuts.isEmpty {
            HStack(spacing: 6) {
                ForEach(Array(shortcuts.enumerated()), id: \.offset) { _, shortcut in
                    if linksEnabled, let link = shortcut.link {
                        Link(destination: link) { shortcutLabel(shortcut) }
                    } else {
                        shortcutLabel(shortcut)
                    }
                }
            }
        }
    }

    private var hasWideShortcuts: Bool { isWide && configuration.shortcuts?.isEmpty == false }

    private func glyph(size: CGFloat, weight: Font.Weight = .semibold) -> some View {
        Image(systemName: configuration.displaySymbol)
            .font(.system(size: size, weight: weight))
            .accessibilityHidden(true)
    }

    private func glyphBadge(size: CGFloat, box: CGFloat = 42, corner: CGFloat = 13) -> some View {
        glyph(size: size)
            .foregroundStyle(configuration.accentColor)
            .frame(width: box, height: box)
            .background(palette.surfaceFill, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(palette.surfaceStroke, lineWidth: 0.75)
            }
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(configuration.title)
                .font((isWide ? Font.title3 : .headline).weight(.bold))
                .tracking(-0.2)
                .lineLimit(1)
            if let subtitle = configuration.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(configuration.textColor.opacity(0.74))
                    .lineLimit(2)
            }
        }
    }

    private var scanContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(palette.surfaceFill)
                    ScannerReticleShape(cornerLength: 9)
                        .stroke(configuration.accentColor.opacity(0.75), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .padding(6)
                    glyph(size: 22)
                        .foregroundStyle(configuration.textColor)
                }
                .frame(width: 48, height: 48)
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(palette.surfaceStroke, lineWidth: 0.75)
                }
                Spacer(minLength: 0)
                shortcutStrip
            }
            Spacer(minLength: 0)
            textBlock
        }
    }

    private var shelfContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isWide {
                HStack(alignment: .center, spacing: 11) {
                    glyphBadge(size: 20, box: 42, corner: 12)
                    textBlock
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Capsule().fill(configuration.accentColor.opacity(0.75)).frame(width: 24, height: 3)
                    Rectangle().fill(configuration.textColor.opacity(0.18)).frame(height: 1)
                }
                if hasWideShortcuts {
                    HStack {
                        Spacer(minLength: 0)
                        shortcutStrip
                    }
                }
            } else {
                glyphBadge(size: 19, box: 38, corner: 11)
                Spacer(minLength: 4)
                textBlock
                HStack(spacing: 6) {
                    Capsule().fill(configuration.accentColor.opacity(0.75)).frame(width: 22, height: 3)
                    Rectangle().fill(configuration.textColor.opacity(0.18)).frame(height: 1)
                }
                .padding(.top, 2)
            }
        }
    }

    private var transferContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isWide {
                HStack(alignment: .top, spacing: 8) {
                    textBlock
                    Spacer(minLength: 4)
                    ZStack {
                        Circle().stroke(configuration.accentColor.opacity(0.18), lineWidth: 1).frame(width: 48, height: 48)
                        Circle().stroke(configuration.accentColor.opacity(0.32), lineWidth: 1).frame(width: 36, height: 36)
                        glyph(size: 18)
                            .foregroundStyle(configuration.accentColor)
                    }
                    .frame(width: 48, height: 48)
                }
                Spacer(minLength: 0)
                if hasWideShortcuts {
                    shortcutStrip
                }
            } else {
                HStack(alignment: .center) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(configuration.accentColor)
                        .frame(width: 30, height: 30)
                        .background(palette.surfaceFill, in: Circle())
                        .overlay { Circle().strokeBorder(palette.surfaceStroke, lineWidth: 0.75) }
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    ZStack {
                        Circle().stroke(configuration.accentColor.opacity(0.18), lineWidth: 1).frame(width: 42, height: 42)
                        Circle().stroke(configuration.accentColor.opacity(0.32), lineWidth: 1).frame(width: 32, height: 32)
                        glyph(size: 16)
                            .foregroundStyle(configuration.accentColor)
                    }
                    .frame(width: 42, height: 42)
                }
                Spacer(minLength: 4)
                textBlock
            }
        }
    }

    private var quietContent: some View {
        VStack(spacing: isWide ? 8 : 7) {
            if isWide {
                if !hasWideShortcuts { Spacer(minLength: 0) }
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        Circle().fill(configuration.accentColor.opacity(0.12)).frame(width: 50, height: 50)
                        Circle().strokeBorder(configuration.accentColor.opacity(0.36), lineWidth: 1).frame(width: 50, height: 50)
                        glyph(size: 21)
                            .foregroundStyle(configuration.accentColor)
                    }
                    textBlock
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                if hasWideShortcuts {
                    HStack {
                        Spacer(minLength: 0)
                        shortcutStrip
                    }
                }
            } else {
                Spacer(minLength: 0)
                ZStack {
                    Circle().fill(configuration.accentColor.opacity(0.13)).frame(width: 46, height: 46)
                    Circle().strokeBorder(configuration.accentColor.opacity(0.38), lineWidth: 1).frame(width: 46, height: 46)
                    glyph(size: 20)
                        .foregroundStyle(configuration.accentColor)
                }
                VStack(alignment: .center, spacing: 3) {
                    Text(configuration.title)
                        .font(.headline.weight(.bold))
                        .tracking(-0.2)
                        .lineLimit(1)
                    if let subtitle = configuration.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(configuration.textColor.opacity(0.74))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var platformContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                glyphBadge(size: 19, box: 42, corner: 12)
                Spacer(minLength: 0)
                if hasWideShortcuts {
                    shortcutStrip
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10, weight: .semibold))
                        Capsule().fill(configuration.textColor.opacity(0.28)).frame(width: 22, height: 3)
                    }
                    .foregroundStyle(configuration.textColor.opacity(0.62))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(palette.surfaceFill, in: Capsule())
                    .overlay { Capsule().strokeBorder(palette.surfaceStroke, lineWidth: 0.75) }
                    .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 0)
            textBlock
        }
    }

    private var wallpaperContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                if hasWideShortcuts {
                    shortcutStrip
                }
                Spacer(minLength: 0)
                glyphBadge(size: 18, box: 38, corner: 11)
            }
            Spacer(minLength: 0)
            textBlock
        }
    }

    private var downloadContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top) {
                glyphBadge(size: 20, box: 40, corner: 12)
                Spacer(minLength: 0)
                shortcutStrip
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Circle().fill(configuration.accentColor.opacity(0.7)).frame(width: 5, height: 5)
                GeometryReader { geometry in
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 0.5))
                        path.addLine(to: CGPoint(x: geometry.size.width, y: 0.5))
                    }
                    .stroke(configuration.textColor.opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
                .frame(height: 1)
                Circle().fill(configuration.accentColor.opacity(0.7)).frame(width: 5, height: 5)
            }
            textBlock
        }
    }

    private var storageContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                glyphBadge(size: 18, box: 40, corner: 11)
                if isWide {
                    textBlock
                    Spacer(minLength: 0)
                }
            }
            if !isWide { textBlock }
            if hasWideShortcuts {
                Spacer(minLength: 0)
                HStack {
                    Spacer(minLength: 0)
                    shortcutStrip
                }
            }
        }
    }

    private func shortcutLabel(_ shortcut: SouloCustomWidgetConfiguration.Shortcut) -> some View {
        VStack(spacing: 3) {
            Image(systemName: shortcut.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(configuration.accentColor)
            Text(shortcut.title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(configuration.textColor)
                .lineLimit(1)
        }
        .frame(minWidth: 46, minHeight: 42)
        .padding(.horizontal, 4)
        .background(palette.surfaceFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.surfaceStroke, lineWidth: 0.75)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortcut.title)
    }
}

private struct ScannerReticleShape: Shape {
    let cornerLength: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let l = min(cornerLength, rect.width / 3, rect.height / 3)
        // Top-left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
        // Top-right
        path.move(to: CGPoint(x: rect.maxX - l, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))
        // Bottom-right
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - l))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        // Bottom-left
        path.move(to: CGPoint(x: rect.minX + l, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - l))
        return path
    }
}

struct SouloCustomWidgetBackground: View {
    let palette: SouloCustomWidgetConfiguration.Palette
    let wallpaper: UIImage?
    var customColor: Color? = nil

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let customColor {
                    customColor
                    LinearGradient(colors: [.white.opacity(0.13), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    LinearGradient(colors: palette.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    RadialGradient(
                        colors: [palette.glow, .clear],
                        center: .topTrailing,
                        startRadius: 4,
                        endRadius: max(geometry.size.width, geometry.size.height) * 0.85
                    )
                }
                if customColor == nil, palette == .wallpaper, let wallpaper {
                    Image(uiImage: wallpaper)
                        .resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    LinearGradient(
                        colors: [.black.opacity(0.22), .black.opacity(0.36), .black.opacity(0.72)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .clipped()
        }
    }
}
