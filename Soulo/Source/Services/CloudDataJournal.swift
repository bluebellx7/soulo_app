import Foundation
import CryptoKit

/// These are independent from the v3 KVS journal. Older clients reject unknown
/// preference keys, and a large photo must never consume the settings quota.
enum CloudDataKind: String, CaseIterable, Codable, Sendable {
    case preferences, searches, visits, extensions, packages, tabs, playback, wallpapers
    var key: String {
        self == .preferences ? AppConstants.StorageKeys.iCloudSyncEnabled : "icloud.data." + rawValue
    }
    var suffix: String { "." + rawValue + ".soulodata" }
    var supportsDeletion: Bool { self != .extensions && self != .preferences && self != .packages && self != .tabs }
    var hasInventory: Bool { self == .tabs || self == .extensions || self == .packages || self == .wallpapers }
    var byteLimit: Int {
        switch self {
        case .tabs: 4 * 1024 * 1024
        case .preferences: 256 * 1024
        case .wallpapers: 64 * 1024 * 1024
        case .packages: 48 * 1024 * 1024
        case .extensions: 32 * 1024 * 1024
        default: 24 * 1024 * 1024
        }
    }
}

enum CloudDataError: Error { case unavailable, incomplete, accountChanged, invalid, conflict }

enum CloudIdentity {
    private static let hex = Array("0123456789abcdef".utf8)
    static func hash(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return String(unsafeUninitializedCapacity: SHA256.Digest.byteCount * 2) { buffer in
            var index = 0
            for byte in digest {
                buffer[index] = hex[Int(byte >> 4)]
                buffer[index + 1] = hex[Int(byte & 15)]
                index += 2
            }
            return index
        }
    }
    static func hash(_ value: String) -> String { hash(Data(value.utf8)) }
    static func valid(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    // Keep the page and playback position portable, never authentication or
    // expiring media grants. A device's own usable signed URL stays local.
    static func portable(_ url: URL?) -> URL? {
        guard let url = WebVideoHistoryEntry.webURL(url),
              var parts = URLComponents(url: WebVideoHistoryEntry.mediaIdentity(url), resolvingAgainstBaseURL: false)
        else { return nil }
        let sensitive = ["password", "passwd", "auth", "authorization", "token", "key", "apikey",
                         "session", "sessionid", "sid", "cookie", "code", "ticket", "credential", "jwt"]
        let safe = parts.percentEncodedQueryItems?.filter {
            let name = ($0.name.removingPercentEncoding ?? $0.name).lowercased()
                .replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
            return !sensitive.contains(name) && !name.hasSuffix("token") && !name.hasSuffix("signature")
                && !name.hasSuffix("sessionid") && !name.hasSuffix("password") && !name.hasSuffix("apikey")
        }
        parts.percentEncodedQueryItems = safe?.isEmpty == false ? safe : nil
        return parts.url
    }
}

struct CloudHistory: Codable, Equatable, Sendable {
    var keyword: String
    var platform: UUID?
    var page: String?
    var videoTools: Bool
    var timestamp: Date
    var kind: CloudDataKind { page == nil ? .searches : .visits }
    var key: String {
        CloudIdentity.hash(page ?? ((platform?.uuidString ?? "-") + ":" + keyword.lowercased()))
    }
    init?(keyword: String, platform: UUID?, address: String?, videoTools: Bool, timestamp: Date) {
        self.keyword = keyword
        self.platform = platform
        self.videoTools = videoTools
        self.timestamp = timestamp
        if let address {
            guard let url = CloudIdentity.portable(URL(string: address)),
                  let page = SearchHistoryService.canonicalHistoryURLString(for: url) else { return nil }
            self.page = page
        }
    }
    var valid: Bool {
        !keyword.isEmpty && keyword.utf8.count <= 16_384
            && self == CloudHistory(keyword: keyword, platform: platform, address: page, videoTools: videoTools, timestamp: timestamp)
    }
}

extension WebVideoHistoryEntry {
    var portableCopy: Self? {
        guard let media = CloudIdentity.portable(mediaURL), let page = CloudIdentity.portable(originalPage),
              duration.isFinite, duration > 0, elapsed.isFinite, elapsed >= 0, elapsed <= duration,
              title.utf8.count <= 8192, (episodeTitle?.utf8.count ?? 0) <= 4096,
              WebMediaResource.Delivery(rawValue: delivery) != nil else { return nil }
        return .init(id: id, title: title, originalPage: page, episodePage: CloudIdentity.portable(episodePage),
                     episodeTitle: episodeTitle, mediaURL: media, referrer: nil,
                     audioURL: CloudIdentity.portable(audioURL), delivery: delivery,
                     elapsed: elapsed, duration: duration, lastPlayed: lastPlayed, titleIsVerified: titleIsVerified)
    }
    var cloudKey: String {
        let page = CloudIdentity.portable(originalPage)?.absoluteString ?? ""
        let episode = episodeTitle?.lowercased()
        return CloudIdentity.hash(page + "\n" + (episode ?? CloudIdentity.portable(mediaURL)?.absoluteString ?? ""))
    }
}

/// Only the sanitized address and device family travel between devices.
/// The writer identifies a device without publishing its user-assigned name.
struct CloudTab: Codable, Equatable, Identifiable, Sendable {
    let address: URL
    let device: String
    let writer: String
    var id: String { CloudIdentity.hash(writer + "\n" + address.absoluteString) }

    var tabID: UUID?
    var position: Int?
    static func sourceKey(writer: String, id: UUID) -> String { CloudIdentity.hash(writer + id.uuidString) }
    var sourceKey: String { tabID.map { Self.sourceKey(writer: writer, id: $0) } ?? id }
    // Closing a received page must not close a different page that the
    // sending device has since opened in the same tab.
    static func pageKey(source: String, address: URL) -> String {
        CloudIdentity.hash(source + "\n" + address.absoluteString)
    }

    init?(_ url: URL?, device: String, writer: String, tabID: UUID? = nil, position: Int? = nil) {
        self.tabID = tabID
        self.position = position
        guard let address = CloudIdentity.portable(url) else { return nil }
        self.address = address
        self.device = device
        self.writer = writer
    }

    var valid: Bool {
        ["iPhone", "iPad", "Mac", "iPod"].contains(device) && CloudIdentity.valid(writer)
            && CloudIdentity.portable(address) == address
    }
}

struct CloudExtension: Codable, Equatable, Identifiable, Sendable {
    let name: String
    let version: String?
    let storePage: URL?
    let script: String?
    // Only validated publisher archives may be proposed. Prepared directories
    // contain device-specific wrappers and must never be copied between devices.
    static let archiveName = "PublisherPackage.zip"
    static let packageLimit = 16 * 1024 * 1024
    var configuration: CloudExtensionConfiguration? = nil
    var marketID: String? = nil
    var archive: Data? = nil
    var patterns: [String]? = nil
    var injection: UserScriptInjectionTime? = nil
    // Populate only after validating the peer's content key on the disk actor.
    // SwiftUI requests this identity repeatedly, even for multi-megabyte packages.
    private enum CodingKeys: CodingKey { case name, version, storePage, script, configuration, marketID, archive, patterns, injection }
    var verifiedID: String? = nil
    var id: String {
        if let verifiedID { return verifiedID }
        if let marketID { return CloudIdentity.hash("soulo:" + marketID) }
        if let archive { return CloudIdentity.hash(archive) }
        if let storePage, let package = try? WebExtensionStoreLinkResolver.resolve(storePage.absoluteString) {
            return CloudIdentity.hash(package.store.rawValue + ":" + package.downloadURL.absoluteString)
        }
        return CloudIdentity.hash([name, script ?? "", (patterns ?? []).joined(separator: "\n"), injection?.rawValue ?? ""].joined(separator: "\0"))
    }
    var valid: Bool {
        guard configuration?.valid(script: script != nil) != false, !name.isEmpty, name.utf8.count <= 2048, (version?.utf8.count ?? 0) <= 128 else { return false }
        if let marketID {
            return archive == nil && storePage == nil && script == nil && patterns == nil && injection == nil
                && marketID.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil
        }
        if let archive {
            return archive.count <= Self.packageLimit && archive.starts(with: [0x50, 0x4b, 3, 4])
                && storePage == nil && script == nil && patterns == nil && injection == nil
        }
        if let storePage {
            return script == nil && storePage.scheme == "https" && storePage.absoluteString.utf8.count <= 4096
                && WebExtensionStoreLinkResolver.storePage(for: storePage.absoluteString) == storePage
        }
        return script.map { !$0.isEmpty && $0.utf8.count <= 2 * 1024 * 1024 } == true
            && (patterns?.count ?? 0) <= 1024
            && (patterns ?? []).allSatisfy { $0.utf8.count <= 4096 && !$0.contains("\n") }
    }
}

struct CloudPhoto: Codable, Equatable, Identifiable, Sendable {
    let appearance: String
    let data: Data
    let digest: String
    var family: String?
    var modified: Date?
    var id: String { CloudIdentity.hash(appearance + digest) }
    static func deletionKey(appearance: String, family: String) -> String {
        CloudIdentity.hash("photo:" + appearance + ":" + family)
    }

    init(appearance: String, data: Data) {
        self.appearance = appearance
        self.data = data
        digest = CloudIdentity.hash(data)
    }
}

/// Additional portable preferences only. Authentication, tracking consent,
/// private sessions and pairing are device decisions.
enum CloudPreference: Codable, Equatable, Sendable {
    case toggle(Bool), text(String), number(Double), order([String])
    static let factory: [String: Self] = [
        "browser_toolbar_size_scale": .number(1), "library.sectionOrder": .text(""),
        "app_icon_quick_action_order": .order(AppQuickAction.defaultOrder.map(\.rawValue)),
        "video.gifDurationSeconds": .number(3),
        "reader.fontSize": .number(18), "reader.lineHeight": .number(1.6),
        "reader.font": .text("serif"), "reader.theme": .text("paper"),
        "reader.chineseDisplay": .text("original"), "reader.continuous": .toggle(true),
        "video.history.recordsInline": .toggle(false), "video.skipsHLSAds": .toggle(false),
        "web_episodes_descending": .toggle(false), "web_episode_dock_edge": .text("right"),
        "web_episode_dock_fraction": .number(0.62), "web_translation_apple_target": .text(""),
        "web_translation_google_target": .text(""), "files.gridView": .toggle(false),
        "platform_management_layout": .text("grid"), "home_recent_searches_collapsed": .toggle(false),
        "tab_overview_grouped": .toggle(false), "fav_section_collapsed": .toggle(false),
        "bookmark_sort_mode": .text(BookmarkSort.manual.rawValue), "wallpaper_collapsed_sections": .text("")
    ]
    static func snapshot(_ defaults: UserDefaults) -> [String: Self] {
        var values = factory
        for (key, type) in factory where defaults.object(forKey: key) != nil {
            let value: Self
            switch type {
            case .order: value = .order(defaults.stringArray(forKey: key) ?? [])
            case .toggle: value = .toggle(defaults.bool(forKey: key))
            case .text: value = .text(defaults.string(forKey: key) ?? "")
            case .number: value = .number(defaults.double(forKey: key))
            }
            if value.valid(for: key) { values[key] = value }
        }
        return values
    }
    func valid(for key: String) -> Bool {
        switch (Self.factory[key], self) {
        case (.order?, .order(let items)):
            return items.count <= AppQuickAction.maximumCount && AppQuickAction.resolvedOrder(items).map(\.rawValue) == items
        case (.toggle?, .toggle): return true
        case (.text?, .text(let value)):
            if key == "bookmark_sort_mode" { return BookmarkSort(rawValue: value) != nil }
            return value.utf8.count <= 128 && !value.contains("\0")
        case (.number?, .number(let n)):
            switch key {
            case "browser_toolbar_size_scale": return (0.85...1.30).contains(n)
            case "video.gifDurationSeconds": return (1...15).contains(n) && n.rounded() == n
            case "reader.fontSize": return (8...96).contains(n)
            case "reader.lineHeight": return (0.5...5).contains(n)
            case "web_episode_dock_fraction": return (0...1).contains(n)
            default: return false
            }
        default: return false
        }
    }
    func apply(key: String, to defaults: UserDefaults) {
        guard valid(for: key) else { return }
        switch self {
        case .order(let items): defaults.set(items, forKey: key)
        case .toggle(let value): defaults.set(value, forKey: key)
        case .text(let value): defaults.set(value, forKey: key)
        case .number(let value):
            if key == "video.gifDurationSeconds" { defaults.set(Int(value), forKey: key) }
            else { defaults.set(value, forKey: key) }
        }
    }
}

enum CloudValue: Codable, Equatable, Sendable {
    case history(CloudHistory)
    case playback(WebVideoHistoryEntry)
    case addon(CloudExtension)
    case tab(CloudTab)
    case photo(CloudPhoto)
    case favorite(RemoteWallpaper)
    case preference(String, CloudPreference)

    var key: String {
        switch self {
        case .history(let item): return item.key
        case .playback(let item): return item.cloudKey
        case .tab(let item): return item.id
        case .addon(let item): return item.id
        case .photo(let item): return item.id
        case .favorite(let item): return CloudIdentity.hash("favorite:" + item.id)
        case .preference(let key, _): return CloudIdentity.hash(key)
        }
    }
    var isInventory: Bool {
        switch self { case .addon, .photo, .tab: return true; default: return false }
    }
    // Content keys deduplicate identical links or files. They cannot identify
    // the specific tab, installation, or photo slot the user actually removed.
    func isRemoved(by dates: [String: Date]) -> Bool {
        guard !dates.isEmpty else { return false }
        switch self {
        case .tab(let tab):
            return dates[tab.sourceKey] != nil || dates[CloudTab.pageKey(source: tab.sourceKey, address: tab.address)] != nil
        case .addon(let item):
            guard let config = item.configuration else { return false }
            return dates[config.deletionKey] != nil
        case .photo(let item):
            guard let family = item.family,
                  let date = dates[CloudPhoto.deletionKey(appearance: item.appearance, family: family)] else { return false }
            return (item.modified ?? .distantPast) <= date
        default: return false
        }
    }

    var eventDate: Date? {
        switch self {
        case .history(let item): return item.timestamp
        case .playback(let item): return item.lastPlayed
        default: return nil
        }
    }
    func valid(for kind: CloudDataKind) -> Bool {
        switch self {
        case .history(let item): return item.kind == kind && item.valid
        case .playback(let item): return kind == .playback && item.portableCopy == item
        case .tab(let item): return kind == .tabs && item.valid
        case .addon(let item): return kind == (item.archive == nil ? .extensions : .packages) && item.valid
        case .preference(let name, let value): return kind == .preferences && value.valid(for: name)
        case .photo(let item):
            return kind == .wallpapers && ["light", "dark"].contains(item.appearance)
                && item.family.map(CloudIdentity.valid) != false
                && item.modified.map { $0.timeIntervalSince1970.isFinite && $0 <= Date().addingTimeInterval(300) } != false
                && !item.data.isEmpty && item.data.count <= 30 * 1024 * 1024 && item.digest == CloudIdentity.hash(item.data)
                && WallpaperImageDecoder.decode(item.data, targetPixels: .init(width: 32, height: 32)) != nil
        case .favorite(let item):
            return kind == .wallpapers && item.isFavorite && !item.id.isEmpty && item.id.utf8.count <= 256
                && item.id.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\\0")) == nil
                && item.source.utf8.count <= 128 && item.topic.utf8.count <= 1024
                && [item.url, item.previewURL].allSatisfy { string in
                    guard let url = URL(string: string) else { return false }
                    return url.scheme == "https" && CloudIdentity.portable(url) == url
                }
        }
    }
}

struct CloudDataJournal: Codable, Equatable, Sendable {
    struct Record: Codable, Equatable, Sendable {
        let date: Date
        let origin: String
        let value: CloudValue?
        func precedes(_ other: Self) -> Bool {
            if date != other.date { return date < other.date }
            if (value == nil) != (other.value == nil) { return other.value == nil }
            if case .history(let a) = value, case .history(let b) = other.value,
               a.videoTools != b.videoTools { return b.videoTools }
            if case .playback(let a) = value, case .playback(let b) = other.value,
               (a.titleIsVerified == true) != (b.titleIsVerified == true) { return b.titleIsVerified == true }
            return origin < other.origin
        }
    }
    var version = 1
    let kind: CloudDataKind
    let writer: String
    var records: [String: Record] = [:]
    // Optional for v1 clients. Each writer retains only its own explicit
    // removals, separately from nil records for histories and favorites.
    var inventoryDeletions: [String: Date]?

    func validateInventoryDeletions(now: Date) throws {
        if let deletions = inventoryDeletions {
            guard kind.hasInventory, deletions.count <= 100_000,
                  deletions.allSatisfy({ CloudIdentity.valid($0.key) && $0.value.timeIntervalSince1970.isFinite
                      && $0.value <= now.addingTimeInterval(300) }) else { throw CloudDataError.invalid }
        }
    }

    func validate(now: Date) throws {
        guard version == 1, CloudIdentity.valid(writer), records.count <= 100_000 else { throw CloudDataError.invalid }
        try validateInventoryDeletions(now: now)
        var photos = Set<String>()
        for (key, row) in records {
            guard CloudIdentity.valid(key), CloudIdentity.valid(row.origin),
                  row.date.timeIntervalSince1970.isFinite, row.date <= now.addingTimeInterval(86400)
            else { throw CloudDataError.invalid }
            if let value = row.value {
                guard value.valid(for: kind), value.key == key, value.eventDate.map({ $0 == row.date }) ?? true else {
                    throw CloudDataError.invalid
                }
                if case .tab(let tab) = value, tab.writer != writer || row.origin != writer { throw CloudDataError.invalid }
                if case .photo(let item) = value, !photos.insert(item.appearance).inserted { throw CloudDataError.invalid }
            } else if !kind.supportsDeletion { throw CloudDataError.invalid }
        }
    }

    mutating func accept(_ record: Record, for key: String) {
        if let previous = records[key], !previous.precedes(record) { return }
        records[key] = record
    }

    /// Only successful, explicit user removals supply tombstones. Missing
    /// files, retention, interrupted imports and empty devices never do.
    static func reconcile(local: Self, peers: [Self], removals: [String: Date], now: Date) throws -> Self {
        try local.validate(now: now)
        var result = local
        for peer in peers {
            guard peer.kind == local.kind else { throw CloudDataError.invalid }
            try peer.validate(now: now)
            for (key, record) in peer.records where record.value?.isInventory != true {
                result.accept(record, for: key)
            }
        }
        for (key, date) in removals {
            guard local.kind.supportsDeletion, CloudIdentity.valid(key), date <= now.addingTimeInterval(86400)
            else { throw CloudDataError.invalid }
            result.accept(.init(date: date, origin: local.writer, value: nil), for: key)
        }
        if local.kind == .visits {
            let cutoff = now.addingTimeInterval(-SearchHistoryService.browsingHistoryLifetime)
            result.records = result.records.filter { $0.value.date >= cutoff }
        }
        guard result.records.count <= 100_000 else { throw CloudDataError.invalid }
        return result
    }
}
