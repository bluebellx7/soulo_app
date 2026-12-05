import CryptoKit
import Foundation

/// All 6 custom work categories supported by `soulo.custom.v1`.
enum MarketModule: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case home, newTab, widget, platform, script, webExtension

    var id: String { rawValue }

    var customizationModule: CustomizationModule {
        switch self {
        case .home: .home
        case .newTab: .newTab
        case .widget: .widget
        case .platform: .platform
        case .script: .script
        case .webExtension: .webExtension
        }
    }

    init(customizationModule: CustomizationModule) {
        switch customizationModule {
        case .home: self = .home
        case .newTab: self = .newTab
        case .widget: self = .widget
        case .platform: self = .platform
        case .script: self = .script
        case .webExtension: self = .webExtension
        }
    }

    var title: String { customizationModule.title }
    var symbol: String { customizationModule.symbol }

    var maxPackageBytes: Int {
        switch self {
        case .platform: 16 * 1024
        case .widget: 8 * 1024
        case .home, .newTab: 64 * 1024
        case .script: 256 * 1024
        case .webExtension: 512 * 1024
        }
    }
}

enum MarketContentRating: String, Codable, CaseIterable, Identifiable, Sendable {
    case everyone, teen
    var id: String { rawValue }
    var title: String { CustomizationText.text("market_rating_" + rawValue) }
}

enum MarketReportCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case malicious, inappropriate, copyright, broken, spam, other
    var id: String { rawValue }
    var title: String { CustomizationText.text("market_report_cat_" + rawValue) }
}

/// Canonical JSON value producing byte-for-byte identical output to the backend's `canonicalJson()`.
enum MarketJSONValue: Codable, Equatable, Sendable {
    case object([String: MarketJSONValue])
    case array([MarketJSONValue])
    case string(String)
    case integer(Int64)
    case number(Double)
    case boolean(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let bool = try? container.decode(Bool.self) { self = .boolean(bool) }
        else if let int = try? container.decode(Int64.self) { self = .integer(int) }
        else if let double = try? container.decode(Double.self) {
            if double.isFinite, double.rounded(.towardZero) == double,
               double >= Double(Int64.min), double < Double(Int64.max) {
                self = .integer(Int64(double))
            } else {
                self = .number(double)
            }
        } else if let string = try? container.decode(String.self) { self = .string(string) }
        else if let array = try? container.decode([MarketJSONValue].self) { self = .array(array) }
        else { self = .object(try container.decode([String: MarketJSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let map): try container.encode(map)
        case .array(let list): try container.encode(list)
        case .string(let s): try container.encode(s)
        case .integer(let n): try container.encode(n)
        case .number(let d): try container.encode(d)
        case .boolean(let b): try container.encode(b)
        case .null: try container.encodeNil()
        }
    }

    func canonicalJSONString() -> String {
        switch self {
        case .null: return "null"
        case .boolean(let b): return b ? "true" : "false"
        case .integer(let n): return String(n)
        case .number(let d):
            if d.isFinite, d.rounded(.towardZero) == d, abs(d) < 9_007_199_254_740_992 {
                return String(Int64(d))
            }
            return String(d)
        case .string(let s): return Self.escapeJSONString(s)
        case .array(let items):
            return "[" + items.map { $0.canonicalJSONString() }.joined(separator: ",") + "]"
        case .object(let map):
            let keys = map.keys.sorted { a, b in
                Array(a.utf16).lexicographicallyPrecedes(Array(b.utf16))
            }
            return "{" + keys.map { Self.escapeJSONString($0) + ":" + map[$0]!.canonicalJSONString() }.joined(separator: ",") + "}"
        }
    }

    private static func escapeJSONString(_ value: String) -> String {
        var out = "\""
        out.reserveCapacity(value.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00...0x1F: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }
}

/// Wire types of docs/CUSTOM_MARKET_CONTRACT.md (`soulo.custom.v1`, all 6 modules).
struct MarketPackage: Codable, Equatable, Sendable {
    struct Platform: Codable, Equatable, Sendable {
        var name: String
        var homeURL: String
        var url: String
    }
    struct HTMLPayload: Codable, Equatable, Sendable {
        var html: String
    }
    struct ScriptPayload: Codable, Equatable, Sendable {
        var source: String
        var sourceURL: String? = nil
    }
    struct WebExtensionPayload: Codable, Equatable, Sendable {
        var manifest: [String: MarketJSONValue]? = nil
        var files: [String: MarketJSONValue]? = nil
        var installURL: String? = nil
    }

    var schema: String = "soulo.custom.v1"
    var module: MarketModule
    var minSouloVersion: String
    var platform: Platform?
    var home: HTMLPayload?
    var newTab: HTMLPayload?
    var widget: SouloCustomWidgetConfiguration?
    var script: ScriptPayload?
    var webExtension: WebExtensionPayload?

    init(schema: String = "soulo.custom.v1", minSouloVersion: String, platform: Platform) {
        self.schema = schema
        self.module = .platform
        self.minSouloVersion = minSouloVersion
        self.platform = platform
    }

    init(schema: String = "soulo.custom.v1", module: MarketModule, minSouloVersion: String, html: String) {
        self.schema = schema
        self.module = module
        self.minSouloVersion = minSouloVersion
        if module == .home { self.home = .init(html: html) }
        else { self.newTab = .init(html: html) }
    }

    init(schema: String = "soulo.custom.v1", minSouloVersion: String, widget: SouloCustomWidgetConfiguration) {
        self.schema = schema
        self.module = .widget
        self.minSouloVersion = minSouloVersion
        self.widget = widget
    }

    init(schema: String = "soulo.custom.v1", minSouloVersion: String, scriptSource: String, sourceURL: String? = nil) {
        self.schema = schema
        self.module = .script
        self.minSouloVersion = minSouloVersion
        self.script = .init(source: scriptSource, sourceURL: sourceURL)
    }

    init(schema: String = "soulo.custom.v1", minSouloVersion: String, webExtension: WebExtensionPayload) {
        self.schema = schema
        self.module = .webExtension
        self.minSouloVersion = minSouloVersion
        self.webExtension = webExtension
    }

    func canonicalSHA256() throws -> String {
        let data = try JSONEncoder().encode(self)
        let value = try JSONDecoder().decode(MarketJSONValue.self, from: data)
        let canonical = value.canonicalJSONString()
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Reconstructs the editable source text for opening a submitted work back in its module editor.
    func editorSourceText() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        switch module {
        case .home: return home?.html
        case .newTab: return newTab?.html
        case .widget:
            guard let widget, let data = try? encoder.encode(widget) else { return nil }
            return String(data: data, encoding: .utf8)
        case .platform:
            guard let platform else { return nil }
            let item: [String: String] = ["name": platform.name, "url": platform.url, "homeURL": platform.homeURL]
            guard let data = try? JSONSerialization.data(withJSONObject: item, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
            return String(data: data, encoding: .utf8)
        case .script: return script?.source
        case .webExtension:
            guard let webExtension, let data = try? encoder.encode(webExtension) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }
}

struct MarketPreviewUpload: Codable, Equatable, Sendable {
    var mimeType: String
    var dataBase64: String
}

struct MarketConfig: Decodable, Equatable, Sendable {
    struct Toggles: Decodable, Equatable, Sendable {
        let script: Bool
        let webExtension: Bool
    }
    let visibleModules: [MarketModule]
    let toggles: Toggles
}

struct MarketWork: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let module: MarketModule
    let name: String
    let summary: String
    let authorName: String
    let authorRef: String?
    let version: Int
    let minSouloVersion: String
    let host: String
    let hasScript: Bool
    let permissions: [String]
    let sites: [String]
    let contentRating: MarketContentRating
    let packageSha256: String?
    let packageBytes: Int?
    let previewImageUrl: String?

    enum CodingKeys: String, CodingKey {
        case id, module, name, summary, authorName, authorRef, version, minSouloVersion, host
        case hasScript, permissions, sites, contentRating, packageSha256, packageBytes, previewImageUrl
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        module = (try? c.decode(MarketModule.self, forKey: .module)) ?? .platform
        name = try c.decode(String.self, forKey: .name)
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        authorName = try c.decode(String.self, forKey: .authorName)
        authorRef = try? c.decodeIfPresent(String.self, forKey: .authorRef)
        version = try c.decode(Int.self, forKey: .version)
        minSouloVersion = try c.decode(String.self, forKey: .minSouloVersion)
        host = (try? c.decode(String.self, forKey: .host)) ?? ""
        hasScript = (try? c.decode(Bool.self, forKey: .hasScript)) ?? false
        permissions = (try? c.decode([String].self, forKey: .permissions)) ?? []
        sites = (try? c.decode([String].self, forKey: .sites)) ?? []
        contentRating = (try? c.decode(MarketContentRating.self, forKey: .contentRating)) ?? .everyone
        packageSha256 = try? c.decodeIfPresent(String.self, forKey: .packageSha256)
        packageBytes = try? c.decodeIfPresent(Int.self, forKey: .packageBytes)
        previewImageUrl = try? c.decodeIfPresent(String.self, forKey: .previewImageUrl)
    }
}

struct MarketWorkDetail: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let module: MarketModule
    let name: String
    let summary: String
    let authorName: String
    let authorRef: String?
    let version: Int
    let minSouloVersion: String
    let host: String
    let hasScript: Bool
    let permissions: [String]
    let sites: [String]
    let contentRating: MarketContentRating
    let packageSha256: String?
    let packageBytes: Int?
    let previewImageUrl: String?
    let package: MarketPackage

    enum CodingKeys: String, CodingKey {
        case id, module, name, summary, authorName, authorRef, version, minSouloVersion, host
        case hasScript, permissions, sites, contentRating, packageSha256, packageBytes, previewImageUrl, package
    }

    init(id: String, module: MarketModule = .platform, name: String, summary: String, authorName: String,
         authorRef: String? = nil, version: Int, minSouloVersion: String, host: String,
         hasScript: Bool = false, permissions: [String] = [], sites: [String] = [],
         contentRating: MarketContentRating = .everyone, packageSha256: String? = nil,
         packageBytes: Int? = nil, previewImageUrl: String? = nil, package: MarketPackage) {
        self.id = id
        self.module = module
        self.name = name
        self.summary = summary
        self.authorName = authorName
        self.authorRef = authorRef
        self.version = version
        self.minSouloVersion = minSouloVersion
        self.host = host
        self.hasScript = hasScript
        self.permissions = permissions
        self.sites = sites
        self.contentRating = contentRating
        self.packageSha256 = packageSha256
        self.packageBytes = packageBytes
        self.previewImageUrl = previewImageUrl
        self.package = package
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        package = try c.decode(MarketPackage.self, forKey: .package)
        module = (try? c.decode(MarketModule.self, forKey: .module)) ?? package.module
        name = try c.decode(String.self, forKey: .name)
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        authorName = try c.decode(String.self, forKey: .authorName)
        authorRef = try? c.decodeIfPresent(String.self, forKey: .authorRef)
        version = try c.decode(Int.self, forKey: .version)
        minSouloVersion = try c.decode(String.self, forKey: .minSouloVersion)
        host = (try? c.decode(String.self, forKey: .host)) ?? ""
        hasScript = (try? c.decode(Bool.self, forKey: .hasScript)) ?? false
        permissions = (try? c.decode([String].self, forKey: .permissions)) ?? []
        sites = (try? c.decode([String].self, forKey: .sites)) ?? []
        contentRating = (try? c.decode(MarketContentRating.self, forKey: .contentRating)) ?? .everyone
        packageSha256 = try? c.decodeIfPresent(String.self, forKey: .packageSha256)
        packageBytes = try? c.decodeIfPresent(Int.self, forKey: .packageBytes)
        previewImageUrl = try? c.decodeIfPresent(String.self, forKey: .previewImageUrl)
    }
}

struct MarketPage: Decodable, Equatable, Sendable {
    let items: [MarketWork]
    let nextCursor: String?
    let visibleModules: [MarketModule]?
}

struct MarketSubmission: Encodable, Equatable, Sendable {
    var workId: String?
    var replacesPendingVersion: Int? = nil
    var name: String
    var summary: String
    var authorName: String
    var contentRating: MarketContentRating = .everyone
    var previewImage: MarketPreviewUpload? = nil
    var package: MarketPackage
}

struct MarketSubmitResult: Decodable, Equatable, Sendable {
    let workId: String
    let module: MarketModule?
    let version: Int
    let status: String
    let packageSha256: String?
}

enum MarketVersionStatus: String, Codable, Sendable {
    case pending, approved, rejected, withdrawn, superseded, unpublished, revoked
}

struct MarketMyVersion: Decodable, Equatable, Identifiable, Sendable {
    let version: Int
    let status: MarketVersionStatus
    let name: String
    let summary: String?
    let authorName: String?
    let contentRating: MarketContentRating?
    let hasScript: Bool?
    let previewImageUrl: String?
    let submittedAt: Date?
    let reviewedAt: Date?
    let rejectReason: String?
    let revokedReason: String?
    var id: Int { version }
}

struct MarketMyWork: Decodable, Equatable, Identifiable, Sendable {
    let workId: String
    let module: MarketModule
    let publishedVersion: Int?
    let versions: [MarketMyVersion]
    var id: String { workId }
    var latest: MarketMyVersion? { versions.first }

    enum CodingKeys: String, CodingKey { case workId, module, publishedVersion, versions }

    init(workId: String, module: MarketModule = .platform, publishedVersion: Int?, versions: [MarketMyVersion]) {
        self.workId = workId
        self.module = module
        self.publishedVersion = publishedVersion
        self.versions = versions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workId = try c.decode(String.self, forKey: .workId)
        module = (try? c.decode(MarketModule.self, forKey: .module)) ?? .platform
        publishedVersion = try c.decodeIfPresent(Int.self, forKey: .publishedVersion)
        versions = try c.decode([MarketMyVersion].self, forKey: .versions)
    }
}

struct MarketStatusCheckItem: Codable, Equatable, Sendable {
    let workId: String
    let version: Int
}

struct MarketStatusCheckResult: Decodable, Equatable, Sendable {
    let workId: String
    let version: Int
    let status: String
    let revoked: Bool
    let revokedReason: String?
    let latestPublishedVersion: Int?
}

struct MarketReportRequest: Encodable, Equatable, Sendable {
    var version: Int?
    var category: MarketReportCategory
    var detail: String
    var contact: String?
}

struct MarketReportResult: Decodable, Equatable, Sendable {
    let id: Int
    let status: String
}

struct MarketBlockedAuthor: Codable, Equatable, Identifiable, Sendable {
    let authorRef: String
    let authorName: String
    let blockedAt: Date?
    var id: String { authorRef }
}

/// Failures the screens can explain; the codes match the contract's `error.code` values.
enum CustomMarketError: Error, Equatable, LocalizedError {
    case offline
    case unauthenticated
    case revoked(reason: String?)
    case integrityMismatch
    case codePolicy(String)
    case api(status: Int, code: String, field: String?, message: String? = nil)
    case invalidResponse

    var errorDescription: String? { localizedMessage }

    var localizedMessage: String {
        switch self {
        case .offline: CustomizationText.text("market_error")
        case .unauthenticated: CustomizationText.text("market_session_expired")
        case .invalidResponse: CustomizationText.text("market_error")
        case .integrityMismatch: CustomizationText.text("market_integrity_failed")
        case .codePolicy(let detail): detail
        case .revoked(let reason):
            if let reason, !reason.isEmpty {
                CustomizationText.format("market_revoked_reason", reason)
            } else {
                CustomizationText.text("market_revoked")
            }
        case .api(_, let code, let field, let message):
            switch code {
            case "VALIDATION_FAILED", "UNSUPPORTED_SCHEMA":
                if let message, message.contains("not permitted") || message.contains("obfuscated") {
                    CustomizationText.text("market_code_policy_rejected")
                } else {
                    CustomizationText.format("invalid_field", field.map { $0.split(separator: ".").last.map(String.init) ?? $0 } ?? "")
                }
            case "PACKAGE_TOO_LARGE", "PREVIEW_TOO_LARGE": CustomizationText.text("too_large")
            case "MODULE_MISMATCH": CustomizationText.text("market_module_mismatch")
            case "VERSION_REVOKED":
                if let message, !message.isEmpty { CustomizationText.format("market_revoked_reason", message) }
                else { CustomizationText.text("market_revoked") }
            case "INTEGRITY_MISMATCH": CustomizationText.text("market_integrity_failed")
            case "RATE_LIMITED": CustomizationText.text("market_rate_limited")
            case "PENDING_EXISTS": CustomizationText.text("market_pending_exists")
            case "NOT_PENDING": CustomizationText.text("market_not_pending")
            case "NOT_FOUND": CustomizationText.text("market_unavailable")
            case "ACCOUNT_UNAVAILABLE": CustomizationText.text("market_account_unavailable")
            case "UNAUTHENTICATED": CustomizationText.text("market_session_expired")
            default: CustomizationText.text("market_error")
            }
        }
    }

    var isNotFound: Bool { if case .api(404, _, _, _) = self { return true } else { return false } }
    var isRevoked: Bool {
        if case .revoked = self { return true }
        if case .api(410, "VERSION_REVOKED", _, _) = self { return true }
        return false
    }
}

/// Where the market lives. Debug builds may point at a local server; release builds cannot.
enum CustomMarketConfiguration {
    static let production = URL(string: "https://api2.dkluge.com/api")!
    static let productionWebsite = URL(string: "https://soulo.dkluge.com/custom-market.html")!
    static let appStoreURL = URL(string: "https://apps.apple.com/app/id6761165330")!

    static var apiBase: URL {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["SOULO_MARKET_API"], let url = URL(string: value),
           ["127.0.0.1", "localhost"].contains(url.host ?? "") { return url }
        #endif
        return production
    }

    static var websiteURL: URL {
        #if DEBUG
        if let site = ProcessInfo.processInfo.environment["SOULO_MARKET_SITE"], let url = URL(string: site),
           ["127.0.0.1", "localhost"].contains(url.host ?? "") {
            var components = URLComponents(url: url.appendingPathComponent("custom-market.html"), resolvingAgainstBaseURL: false)
            if apiBase != production {
                components?.queryItems = [URLQueryItem(name: "api", value: marketBase.absoluteString)]
            }
            if let local = components?.url { return local }
        }
        #endif
        return productionWebsite
    }

    static var marketBase: URL { apiBase.appendingPathComponent("soulo/custom-market/v1") }

    static func websiteURL(for module: MarketModule) -> URL {
        websiteURL.appending(queryItems: [URLQueryItem(name: "module", value: module.rawValue)])
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? AppConstants.appVersion
    }

    /// Dotted-number comparison: 1.2.23 < 1.10.0 and a missing part counts as 0.
    static func isVersion(_ current: String, atLeast required: String) -> Bool {
        let parse: (String) -> [Int] = { $0.split(separator: ".").map { Int($0) ?? 0 } }
        let a = parse(current), b = parse(required)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return true
    }
}

extension JSONDecoder {
    static let customMarket: JSONDecoder = {
        let decoder = JSONDecoder()
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            if let date = fractional.date(from: value) ?? plain.date(from: value) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date"))
        }
        return decoder
    }()
}
