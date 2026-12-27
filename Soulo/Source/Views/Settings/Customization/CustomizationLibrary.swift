import Combine
import CryptoKit
import ImageIO
import UIKit
import WidgetKit

extension SouloCustomWidgetConfiguration {
    var editorData: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let formatted = try? encoder.encode(self) else { return nil }
        if formatted.count <= Self.maximumBytes { return formatted }
        // A compact imported widget can fit the size limit even when its indented JSON does not.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(self)
    }
}

enum CustomizationModule: String, CaseIterable, Identifiable, Codable {
    case home, newTab, widget, platform, script, webExtension

    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: AppLocalization.string("home_screen")
        case .newTab: AppLocalization.string("tab_new_tab")
        case .widget: CustomizationText.text("widget")
        case .platform: CustomizationText.text("platform")
        case .script: CustomizationText.text("script")
        case .webExtension: CustomizationText.text("web_extension")
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .newTab: "plus.square"
        case .widget: "square.grid.2x2"
        case .platform: "magnifyingglass"
        case .script: "chevron.left.forwardslash.chevron.right"
        case .webExtension: "puzzlepiece.extension"
        }
    }
    var isLanding: Bool { self == .home || self == .newTab }
    var supportsSavedCopies: Bool { self != .platform }
    var byteLimit: Int {
        switch self {
        case .home, .newTab, .platform: 64 * 1024
        case .widget: SouloCustomWidgetConfiguration.maximumBytes
        case .script, .webExtension: 2 * 1024 * 1024
        }
    }
}

struct SavedCustomization: Codable, Identifiable {
    let id: UUID
    let module: CustomizationModule
    let name: String
    let createdAt: Date
}

enum CustomizationText {
    static func text(_ key: String) -> String {
        let language = UserDefaults.standard.string(forKey: "app_language") ?? Locale.preferredLanguages.first ?? "en-US"
        let fallback = LocalizedResourceBundles.english.localizedString(forKey: key, value: key, table: "Customization")
        return LocalizedResourceBundles.selected(language).localizedString(forKey: key, value: fallback, table: "Customization")
    }
    static func format(_ key: String, _ value: String) -> String { String(format: text(key), value) }
}

enum CustomizationInputError: LocalizedError {
    case field(String), format, tooLarge, icon, path(String), unsupportedHTML, newTabsUseHome

    var errorDescription: String? {
        switch self {
        case .field(let name): CustomizationText.format("invalid_field", name)
        case .format: CustomizationText.text("invalid_format")
        case .tooLarge: CustomizationText.text("too_large")
        case .icon: CustomizationText.text("invalid_icon")
        case .path(let name): CustomizationText.format("invalid_path", name)
        case .unsupportedHTML: CustomizationText.text("html_unsupported")
        case .newTabsUseHome: FeatureText.text("new_tabs_use_home_description")
        }
    }
}

enum CustomizationInput {
    static func text(from file: URL, module: CustomizationModule) throws -> String {
        let data = try read(file, limit: module.byteLimit)
        guard let source = String(data: data, encoding: .utf8) else { throw CustomizationInputError.format }
        return source
    }

    static func read(_ file: URL, limit: Int) throws -> Data {
        let scope = file.startAccessingSecurityScopedResource()
        defer { if scope { file.stopAccessingSecurityScopedResource() } }
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CustomizationInputError.format
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(64 * 1024, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw CustomizationInputError.tooLarge }
        }
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from source: String, module: CustomizationModule) throws -> T {
        let fragment = plainSource(source)
        guard fragment.utf8.count <= module.byteLimit else { throw CustomizationInputError.tooLarge }
        do { return try JSONDecoder().decode(type, from: Data(fragment.utf8)) }
        catch DecodingError.keyNotFound(let key, let context) {
            throw CustomizationInputError.field(fieldPath(context.codingPath + [key]))
        } catch DecodingError.typeMismatch(_, let context),
                DecodingError.valueNotFound(_, let context),
                DecodingError.dataCorrupted(let context) {
            guard !context.codingPath.isEmpty else { throw CustomizationInputError.format }
            throw CustomizationInputError.field(fieldPath(context.codingPath))
        }
    }

    static func plainSource(_ source: String) -> String {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source.hasPrefix("```"), source.hasSuffix("\n```"), let start = source.firstIndex(of: "\n") else { return source }
        return String(source[source.index(after: start)...].dropLast(3))
    }

    private static func fieldPath(_ keys: [any CodingKey]) -> String {
        keys.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
    }

    static func site(_ value: String) -> URL? {
        guard value.utf8.count <= 4_096, let url = SearchPlatformURLInput.webURL(from: value),
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func iconImage(_ data: Data, minimumSide: Int = 64) throws -> UIImage {
        guard data.count <= 8 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width == height, (minimumSide...2_048).contains(width),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1_024
              ] as CFDictionary) else {
            throw CustomizationInputError.icon
        }
        return UIImage(cgImage: image)
    }
}

struct CustomizationLanding: Codable, Equatable {
    enum Palette: String, Codable {
        case ink, paper, forest
    }

    struct Shortcut: Codable, Equatable {
        let title: String?
        let action: HomeToolbarAction?
        let url: String?

        var webURL: URL? { url.flatMap(CustomizationInput.site) }
    }

    // Entries route through existing native screens. Destructive operations
    // still require the same confirmation as when reached through Settings.
    static let allowedActions: [HomeToolbarAction] = [
        .settings, .wallpaper, .appearance, .language, .platforms, .extensions, .storage,
        .browserToolbar, .homeToolbar, .browsingDisplay, .webAppearance, .websiteZoom, .videoSettings,
        .gestures, .shake, .feedbackPreferences, .privacy, .adBlock, .backups, .backupList, .translationPreferences, .quickLinks,
        .quickActions, .urlSchemes, .feedback, .version, .playbackHistory, .playLast
    ]

    let version: Int
    let title: String
    let subtitle: String?
    let palette: Palette
    let shortcuts: [Shortcut]
    var html: CustomizationHTML?
    var standardNewTab: Bool?

    private struct LegacyPreset: Decodable {
        let version: Int
        let title: String
        let nativePreset: CustomizationExamples.LandingPreset
        let html: CustomizationHTML?
        let standardNewTab: Bool?
    }

    static func editableSource(_ source: String, for module: CustomizationModule) -> String {
        if module == .newTab {
            let plain = CustomizationInput.plainSource(source)
            let updated = CustomizationHTML.updateStandardNewTabMarker(in: plain)
            if plain != updated { return updated }
        }
        guard module.isLanding, source.contains("\"nativePreset\""),
              !CustomizationInput.plainSource(source).hasPrefix("<"),
              let old = try? CustomizationInput.decode(LegacyPreset.self, from: source, module: module),
              old.version == 1, old.html == nil, old.standardNewTab != true,
              !old.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, old.title.count <= 80 else { return source }
        return old.nativePreset.source(for: module, title: old.title)
    }

    static func parse(_ source: String, module: CustomizationModule) throws -> Self {
        let plain = CustomizationInput.plainSource(editableSource(source, for: module))
        if plain.hasPrefix("<") {
            return Self(version: 1, title: "Soulo", subtitle: nil, palette: .ink,
                        shortcuts: [], html: try CustomizationHTML.parse(plain))
        }
        let layout = try CustomizationInput.decode(Self.self, from: source, module: module)
        try layout.validate()
        return layout
    }

    private func validate() throws {
        guard version == 1 else { throw CustomizationInputError.field("version") }
        if let html { _ = try CustomizationHTML.parse(html.source) }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 80 else {
            throw CustomizationInputError.field("title")
        }
        guard (subtitle?.count ?? 0) <= 160 else { throw CustomizationInputError.field("subtitle") }
        guard shortcuts.count <= 12 else { throw CustomizationInputError.field("shortcuts") }
        for (index, shortcut) in shortcuts.enumerated() {
            let field = "shortcuts.\(index)"
            let label = shortcut.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let label, label.isEmpty || label.count > 48 { throw CustomizationInputError.field(field + ".title") }
            if let action = shortcut.action {
                guard shortcut.url == nil, Self.allowedActions.contains(action) else {
                    throw CustomizationInputError.field(field + ".action")
                }
            } else if shortcut.webURL == nil || label == nil {
                throw CustomizationInputError.field(field + (shortcut.webURL == nil ? ".url" : ".title"))
            }
        }
    }
}

struct CustomizationPlatform {
    let document: PlatformImportDocument

    var needsDestination: Bool {
        document.groups.contains { $0.name == nil && $0.region == nil && !$0.platforms.isEmpty }
    }

    static func parse(_ source: String) throws -> Self {
        let plain = CustomizationInput.plainSource(source)
        guard plain.utf8.count <= CustomizationModule.platform.byteLimit else { throw CustomizationInputError.tooLarge }
        guard let document = try? PlatformImportDocument.parse(plain, acceptsSinglePlatform: true),
              document.rejectedPlatforms == 0,
              document.groups.contains(where: { !$0.platforms.isEmpty }) else { throw CustomizationInputError.format }
        let marker = "soulo-custom-query"
        for item in document.groups.flatMap(\.platforms) {
            if item.interactionType == .aiChat && !item.url.contains("%@") { continue }
            guard !item.url.lowercased().contains(marker),
                  let url = CustomizationInput.site(item.url.replacingOccurrences(of: "%@", with: marker)),
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.percentEncodedPath.split(separator: "/").contains(Substring(marker))
                    || components.queryItems?.contains(where: { $0.value == marker }) == true else {
                throw CustomizationInputError.field("url")
            }
        }
        return Self(document: document)
    }
}

struct CustomizationExtensionPackage {
    let manifest: Data
    let files: [String: Data]
    let name: String
    let summary: String?
    let icon: UIImage?
    let sites: [String]
    let permissions: [String]

    static func parse(_ source: String) throws -> Self {
        // JSONSerialization preserves the extension's manifest values, including
        // numeric and Boolean fields, for the normal extension installer.
        let payload = try CustomizationInput.decode([String: JSONValue].self, from: source, module: .webExtension)
        guard case .object(let manifest)? = payload["manifest"],
              case .string(let name)? = manifest["name"], !name.isEmpty,
              case .string(let version)? = manifest["version"], !version.isEmpty,
              case .number(let manifestVersion)? = manifest["manifest_version"],
              manifestVersion == 2 || manifestVersion == 3 else { throw CustomizationInputError.field("manifest") }
        guard case .object(let entries)? = payload["files"], entries.count <= 64 else {
            throw CustomizationInputError.field("files")
        }
        var paths = Set<String>()
        var files: [String: Data] = [:]
        for (path, value) in entries {
            let components = path.split(separator: "/", omittingEmptySubsequences: false)
            guard path.utf8.count <= 240, !path.isEmpty, components.count <= 8,
                  components.allSatisfy({ part in
                      !part.isEmpty && !part.hasPrefix(".") &&
                      part.utf8.allSatisfy { byte in
                          (48...57).contains(byte) || (65...90).contains(byte) ||
                          (97...122).contains(byte) || [45, 46, 95].contains(byte)
                      }
                  }),
                  path.lowercased() != "manifest.json",
                  paths.insert(path.lowercased()).inserted else { throw CustomizationInputError.path(path) }
            if case .string(let text) = value {
                files[path] = Data(text.utf8)
            } else if path.lowercased().hasSuffix(".png"), case .object(let binary) = value,
                      binary.count == 1, case .string(let encoded)? = binary["base64"],
                      let data = Data(base64Encoded: encoded),
                      data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                      (try? CustomizationInput.iconImage(data, minimumSide: 16)) != nil {
                files[path] = data
            } else { throw CustomizationInputError.path(path) }
        }
        for path in paths {
            let components = path.split(separator: "/").dropLast()
            var prefix = ""
            for part in components {
                prefix += (prefix.isEmpty ? "" : "/") + part
                guard !paths.contains(prefix), prefix != "manifest.json" else { throw CustomizationInputError.path(path) }
            }
        }
        let grants = manifest["permissions"]?.strings ?? []
        let hosts = manifest["host_permissions"]?.strings ?? []
        let summary: String?
        if case .string(let text)? = manifest["description"] { summary = text } else { summary = nil }
        var icon: UIImage?
        if case .object(let icons)? = manifest["icons"] {
            for key in icons.keys.sorted(by: { (Int($0) ?? 0) > (Int($1) ?? 0) }) {
                if case .string(let path)? = icons[key], let data = files[path],
                   let image = try? CustomizationInput.iconImage(data, minimumSide: 16) {
                    icon = image
                    break
                }
            }
        }
        return Self(manifest: try JSONEncoder().encode(JSONValue.object(manifest)), files: files,
                    name: name, summary: summary, icon: icon, sites: Array(Set(hosts + grants.filter(Self.isHostPattern))).sorted(),
                    permissions: grants.filter { !Self.isHostPattern($0) })
    }

    private static func isHostPattern(_ value: String) -> Bool { value == "<all_urls>" || value.contains("://") }

    func write(to directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try manifest.write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
        for (path, data) in files {
            let url = directory.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }

    private enum JSONValue: Codable {
        case object([String: JSONValue]), array([JSONValue]), string(String), number(Double), boolean(Bool), null

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() { self = .null }
            else if let bool = try? value.decode(Bool.self) { self = .boolean(bool) }
            else if let number = try? value.decode(Double.self) { self = .number(number) }
            else if let string = try? value.decode(String.self) { self = .string(string) }
            else if let values = try? value.decode([JSONValue].self) { self = .array(values) }
            else { self = .object(try value.decode([String: JSONValue].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .object(let object): try value.encode(object)
            case .array(let array): try value.encode(array)
            case .string(let string): try value.encode(string)
            case .number(let number): try value.encode(number)
            case .boolean(let bool): try value.encode(bool)
            case .null: try value.encodeNil()
            }
        }

        var strings: [String] {
            guard case .array(let items) = self else { return [] }
            return items.compactMap {
                if case .string(let text) = $0 { return text }
                return nil
            }
        }
    }
}

@MainActor
final class CustomizationLibrary: ObservableObject {
    static let shared = CustomizationLibrary()
    private let fm = FileManager.default
    private let root: URL
    @Published private(set) var layouts: [CustomizationModule: CustomizationLanding] = [:]
    private(set) var artwork: [CustomizationModule: CustomizationHTMLArtwork] = [:]
    @Published private(set) var widget: SouloCustomWidgetConfiguration?
    @Published private(set) var drafts: Set<CustomizationModule> = []
    @Published private(set) var savedCopies: [SavedCustomization] = []

    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("Customization", isDirectory: true)) {
        self.root = root
        let directories = (try? fm.contentsOfDirectory(at: copiesRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        savedCopies = directories.compactMap { directory in
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  let bytes = try? CustomizationInput.read(directory.appendingPathComponent("record.plist"), limit: 8_192),
                  let record = try? PropertyListDecoder().decode(SavedCustomization.self, from: bytes),
                  record.id == id, record.module.supportsSavedCopies,
                  fm.fileExists(atPath: directory.appendingPathComponent("content").path) else { return nil }
            return record
        }.sorted(by: { $0.createdAt > $1.createdAt })
        widget = SouloCustomWidgetConfiguration.load()
        for module in CustomizationModule.allCases {
            if fm.fileExists(atPath: draftURL(module).path) { drafts.insert(module) }
            if module.isLanding,
               let source = try? CustomizationInput.text(from: activeURL(module), module: module),
               let layout = try? CustomizationLanding.parse(source, module: module) {
                layouts[module] = layout
                if let html = layout.html,
                   let data = try? CustomizationInput.read(artworkURL(module, html: html),
                                                           limit: CustomizationHTML.maximumArtworkBytes) {
                    artwork[module] = try? PropertyListDecoder().decode(CustomizationHTMLArtwork.self, from: data)
                }
            }
        }
    }

    func saveCopy(_ data: Data, name: String, for module: CustomizationModule, thumbnail: Data? = nil) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard module.supportsSavedCopies, !title.isEmpty, title.count <= 80, !data.isEmpty else {
            throw CustomizationInputError.format
        }
        guard data.count <= module.byteLimit else { throw CustomizationInputError.tooLarge }
        let item = SavedCustomization(id: UUID(), module: module, name: title, createdAt: .now)
        let staging = copiesRoot.appendingPathComponent(".\(item.id.uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        try PropertyListEncoder().encode(item).write(to: staging.appendingPathComponent("record.plist"))
        try data.write(to: staging.appendingPathComponent("content"))
        if let thumbnail, thumbnail.count <= 65_536 {
            try? thumbnail.write(to: staging.appendingPathComponent("thumbnail.jpg"))
        }
        try fm.moveItem(at: staging, to: copyDirectory(item))
        savedCopies.insert(item, at: 0)
    }

    func content(for copy: SavedCustomization) throws -> Data {
        guard savedCopies.contains(where: { $0.id == copy.id && $0.module == copy.module }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try CustomizationInput.read(copyDirectory(copy).appendingPathComponent("content"), limit: copy.module.byteLimit)
    }

    func thumbnail(for copy: SavedCustomization) -> UIImage? {
        guard let bytes = try? CustomizationInput.read(
            copyDirectory(copy).appendingPathComponent("thumbnail.jpg"), limit: 65_536
        ) else { return nil }
        return UIImage(data: bytes)
    }

    func cacheThumbnail(_ data: Data, for copy: SavedCustomization) {
        guard data.count <= 65_536, savedCopies.contains(where: { $0.id == copy.id }) else { return }
        try? data.write(to: copyDirectory(copy).appendingPathComponent("thumbnail.jpg"), options: .atomic)
    }

    static func thumbnailData(for image: UIImage) -> Data? {
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        let scale = min(1, 150 / longest)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    func deleteCopy(_ copy: SavedCustomization) throws {
        try fm.removeItem(at: copyDirectory(copy))
        savedCopies.removeAll { $0.id == copy.id }
    }

    private var copiesRoot: URL { root.appendingPathComponent("Saved", isDirectory: true) }

    private func copyDirectory(_ item: SavedCustomization) -> URL {
        copiesRoot.appendingPathComponent(item.id.uuidString, isDirectory: true)
    }

    func draft(for module: CustomizationModule) -> Data? {
        try? CustomizationInput.read(draftURL(module), limit: module.byteLimit)
    }

    func saveDraft(_ data: Data, for module: CustomizationModule) throws {
        guard data.count <= module.byteLimit else { throw CustomizationInputError.tooLarge }
        try write(data, to: draftURL(module))
        drafts.insert(module)
    }

    func deleteDraft(_ module: CustomizationModule) throws {
        let url = draftURL(module)
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        drafts.remove(module)
    }

    func apply(_ layout: CustomizationLanding, for module: CustomizationModule, artwork preview: CustomizationHTMLArtwork? = nil,
               preservingDraft: Bool = false) throws {
        precondition(module.isLanding)
        if module == .newTab, UserDefaults.standard.bool(forKey: BrowserInitialPreferences.newTabsUseHomeKey) {
            throw CustomizationInputError.newTabsUseHome
        }
        let data = try layout.html.map { Data($0.source.utf8) } ?? formattedData(layout)
        guard data.count <= module.byteLimit else { throw CustomizationInputError.tooLarge }
        let previous = layouts[module]?.html
        try write(data, to: activeURL(module))
        if !preservingDraft { try? deleteDraft(module) }
        artwork[module] = nil
        layouts[module] = layout
        if let html = layout.html, let preview { cacheArtwork(preview, for: module, html: html) }
        if module == .home { AppQuickActionService.shared.configureShortcuts() }
        if let previous, previous != layout.html { try? fm.removeItem(at: artworkURL(module, html: previous)) }
    }

    func activeSource(for module: CustomizationModule) -> String? {
        if module == .widget, let data = widget?.editorData {
            return String(data: data, encoding: .utf8)
        }
        guard layouts[module] != nil, let source = try? CustomizationInput.text(from: activeURL(module), module: module) else { return nil }
        return CustomizationLanding.editableSource(source, for: module)
    }

    func activeSourceModifiedAt(for module: CustomizationModule) -> Date? {
        let url = module == .widget ? SouloCustomWidgetConfiguration.fileURL : activeURL(module)
        return url.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
    }

    /// Returns the source the editor should open: prefers a draft only when it is newer than the active configuration;
    /// otherwise always opens the currently applied configuration so users never lose sight of what is active.
    func preferredEditorSource(for module: CustomizationModule) -> String? {
        let active = activeSource(for: module)
        let draftText = draft(for: module).flatMap { String(data: $0, encoding: .utf8) }
            .map { CustomizationLanding.editableSource($0, for: module) }
        guard let active else { return draftText }
        guard let draftText else { return active }
        let activeDate = activeSourceModifiedAt(for: module)
        let draftDate = try? draftURL(module).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let draftDate, let activeDate, draftDate > activeDate {
            return draftText
        }
        return active
    }

    func cacheArtwork(_ preview: CustomizationHTMLArtwork, for module: CustomizationModule, html: CustomizationHTML) {
        guard layouts[module]?.html == html, let data = try? PropertyListEncoder().encode(preview),
              data.count <= CustomizationHTML.maximumArtworkBytes else { return }
        // The source digest keeps an older render from being shown for newly applied HTML.
        if (try? write(data, to: artworkURL(module, html: html))) != nil { artwork[module] = preview }
    }

    func restore(_ module: CustomizationModule, preservingDraft: Bool = false) throws {
        if module == .widget {
            guard let url = SouloCustomWidgetConfiguration.fileURL else { throw CocoaError(.fileNoSuchFile) }
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            widget = nil
            WidgetCenter.shared.reloadTimelines(ofKind: SouloCustomWidgetConfiguration.kind)
            return
        }
        let url = activeURL(module)
        if fm.fileExists(atPath: url.path) {
            if preservingDraft {
                let draftFile = draftURL(module)
                if fm.fileExists(atPath: draftFile.path) {
                    let active = try CustomizationInput.read(url, limit: module.byteLimit)
                    if draft(for: module) != active, !savedCopies.contains(where: {
                        $0.module == module && (try? content(for: $0)) == active
                    }) {
                        try saveCopy(active, name: CustomizationText.text("recovered_home_copy"), for: module)
                    }
                    try fm.removeItem(at: url)
                } else {
                    try fm.moveItem(at: url, to: draftFile)
                    drafts.insert(module)
                }
            } else {
                try fm.removeItem(at: url)
            }
        }
        if let html = layouts[module]?.html { try? fm.removeItem(at: artworkURL(module, html: html)) }
        artwork.removeValue(forKey: module)
        layouts.removeValue(forKey: module)
        if module == .home { AppQuickActionService.shared.configureShortcuts() }
    }

    func applyWidget(_ configuration: SouloCustomWidgetConfiguration, preservingDraft: Bool = false) throws {
        guard let url = SouloCustomWidgetConfiguration.fileURL else { throw CocoaError(.fileNoSuchFile) }
        if let field = configuration.invalidField { throw CustomizationInputError.field(field) }
        guard let data = configuration.editorData, data.count <= SouloCustomWidgetConfiguration.maximumBytes else {
            throw CustomizationInputError.tooLarge
        }
        try data.write(to: url, options: .atomic)
        if !preservingDraft { try? deleteDraft(.widget) }
        widget = configuration
        WidgetCenter.shared.reloadTimelines(ofKind: SouloCustomWidgetConfiguration.kind)
    }

    private func formattedData<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static let maximumHTMLStorageBytes = 128 * 1024
    static let maximumHTMLStorageKeys = 256

    func htmlStorage(for module: CustomizationModule) -> [String: String] {
        guard let data = try? CustomizationInput.read(storageURL(module), limit: Self.maximumHTMLStorageBytes),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func saveHTMLStorage(_ values: [String: String], for module: CustomizationModule) {
        let filtered = Dictionary(uniqueKeysWithValues: values.prefix(Self.maximumHTMLStorageKeys).map { ($0.key, $0.value) })
        guard let data = try? JSONEncoder().encode(filtered), data.count <= Self.maximumHTMLStorageBytes else { return }
        try? write(data, to: storageURL(module))
    }

    // Scope private template state to the installed document, never to a
    // template-provided name. The older home editor used the same JSON file.
    private func stateURL(for html: CustomizationHTML, module: CustomizationModule) -> URL {
        let key = SHA256.hash(data: Data(html.source.utf8)).map { String(format: "%02x", $0) }.joined()
        return templateLayoutURL(module, id: "links-" + key)
    }

    func templateState(for html: CustomizationHTML, module: CustomizationModule) -> String? {
        guard let data = try? CustomizationInput.read(stateURL(for: html, module: module),
                                                      limit: Self.maximumHTMLStorageBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveTemplateState(_ json: String, for html: CustomizationHTML, module: CustomizationModule) throws {
        let data = Data(json.utf8)
        guard data.count <= Self.maximumHTMLStorageBytes else { throw CustomizationInputError.tooLarge }
        _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        try write(data, to: stateURL(for: html, module: module))
    }

    func templateLayoutData(for module: CustomizationModule, id: String) -> Data? {
        try? CustomizationInput.read(templateLayoutURL(module, id: id), limit: 8192)
    }

    func saveTemplateLayoutData(_ data: Data, for module: CustomizationModule, id: String) {
        guard (try? write(data, to: templateLayoutURL(module, id: id))) != nil,
              let html = layouts[module]?.html else { return }
        // The template source is unchanged, so discard its previous first-frame snapshot.
        artwork.removeValue(forKey: module)
        try? fm.removeItem(at: artworkURL(module, html: html))
    }

    private func templateLayoutURL(_ module: CustomizationModule, id: String) -> URL {
        root.appendingPathComponent("layout-" + module.rawValue + "-" + id + ".json")
    }

    private func storageURL(_ module: CustomizationModule) -> URL {
        root.appendingPathComponent(module.rawValue + "-storage.json")
    }

    private func draftURL(_ module: CustomizationModule) -> URL {
        root.appendingPathComponent(module.rawValue + ".draft")
    }

    private func activeURL(_ module: CustomizationModule) -> URL {
        root.appendingPathComponent(module.rawValue + ".json")
    }

    private func artworkURL(_ module: CustomizationModule, html: CustomizationHTML) -> URL {
        let hash = SHA256.hash(data: Data(html.source.utf8)).map { String(format: "%02x", $0) }.joined()
        let format = html.isBuiltInHomeTemplate ? "-v3-" : "-v2-"
        return root.appendingPathComponent(module.rawValue + format + hash + ".plist")
    }

    private func write(_ data: Data, to url: URL) throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
