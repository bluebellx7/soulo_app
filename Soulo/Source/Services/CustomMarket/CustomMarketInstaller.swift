import Foundation
import UIKit
import CryptoKit

/// Local static check matching the backend's readable-source policy before submitting or installing scripts/extensions.
enum CustomMarketCodeAudit {
    static func auditJavaScript(_ source: String) throws {
        let patterns: [(String, String)] = [
            (#"\beval\s*\("#, "eval()"),
            (#"\bnew\s+Function\s*\("#, "new Function()"),
            (#"(?:^|[^\w.$])Function\s*\("#, "Function()"),
            (#"\b(?:setTimeout|setInterval)\s*\(\s*['"`]"#, "setTimeout/setInterval(string)"),
            (#"\bdocument\.write(?:ln)?\s*\("#, "document.write()"),
            (#"\bimportScripts\s*\("#, "importScripts()"),
            (#"(?i)\bimport\s*\(\s*['"`]\s*(?:https?:|//)"#, "remote import()"),
            (#"(?i)eval\s*\(\s*function\s*\(\s*p\s*,\s*a\s*,\s*c\s*,\s*k\s*,\s*e"#, "packed code"),
        ]
        for (regex, _) in patterns {
            if source.range(of: regex, options: .regularExpression) != nil {
                throw CustomMarketError.codePolicy(CustomizationText.text("market_code_policy_rejected"))
            }
        }
        let createsScript = source.range(of: #"(?i)createElement\s*\(\s*['"`]script['"`]\s*\)"#, options: .regularExpression) != nil
        let assignsRemote = source.range(of: #"(?i)(?:\.src\s*=|setAttribute\s*\(\s*['"`]src['"`]\s*,)\s*['"`]?(?:https?:|//)"#, options: .regularExpression) != nil
        if createsScript && assignsRemote {
            throw CustomMarketError.codePolicy(CustomizationText.text("market_code_policy_rejected"))
        }
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.contains(where: { $0.count > 1500 }) {
            throw CustomMarketError.codePolicy(CustomizationText.text("market_code_policy_rejected"))
        }
        if source.count > 1024 && Double(source.count) / Double(max(1, lines.count)) > 400 {
            throw CustomMarketError.codePolicy(CustomizationText.text("market_code_policy_rejected"))
        }
        if source.range(of: #"[A-Za-z0-9+/]{4096,}={0,2}"#, options: .regularExpression) != nil {
            throw CustomMarketError.codePolicy(CustomizationText.text("market_code_policy_rejected"))
        }
        let obfMatches = (try? NSRegularExpression(pattern: #"(?i)\b_0x[0-9a-f]{4,}\b"#))?
            .numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source)) ?? 0
        if obfMatches >= 3 {
            throw CustomMarketError.codePolicy(CustomizationText.text("market_code_policy_rejected"))
        }
    }

    static func auditUserScript(_ source: String) throws {
        if source.range(of: #"(?im)^\s*//\s*@require\s+\S+"#, options: .regularExpression) != nil {
            throw CustomMarketError.codePolicy(CustomizationText.text("market_script_no_require"))
        }
        try auditJavaScript(source)
    }

    static func auditExtension(_ package: CustomizationExtensionPackage) throws {
        if let manifestText = String(data: package.manifest, encoding: .utf8),
           manifestText.range(of: #"(?i)unsafe-eval"#, options: .regularExpression) != nil {
            throw CustomMarketError.codePolicy(CustomizationText.text("market_code_policy_rejected"))
        }
        for (path, data) in package.files {
            let lower = path.lowercased()
            guard let text = String(data: data, encoding: .utf8) else { continue }
            if lower.hasSuffix(".js") || lower.hasSuffix(".mjs") || lower.hasSuffix(".cjs") {
                try auditJavaScript(text)
            } else if lower.hasSuffix(".html") || lower.hasSuffix(".htm") {
                if text.range(of: #"(?i)<script\b[^>]*\bsrc\s*=\s*['"]?\s*(?:https?:|//)"#, options: .regularExpression) != nil {
                    throw CustomMarketError.codePolicy(CustomizationText.text("market_code_policy_rejected"))
                }
            }
        }
    }
}

/// What Soulo remembers about a market work installed on this device (backwards-compatible with phase 1).
struct CustomMarketInstalledWork: Codable, Equatable, Sendable {
    var module: MarketModule
    var version: Int
    var name: String
    var platformID: UUID?
    var ownsPlatform: Bool?
    var scriptID: UUID?
    var extensionID: UUID?
    var packageSha256: String?
    var activeSourceSHA256: String?
    var installedAt: Date
    var firstInstalledAt: Date?
    var revokedAt: Date?
    var revokedReason: String?

    init(module: MarketModule = .platform, version: Int, name: String = "",
         platformID: UUID? = nil, ownsPlatform: Bool? = nil, scriptID: UUID? = nil, extensionID: UUID? = nil,
         packageSha256: String? = nil, activeSourceSHA256: String? = nil, installedAt: Date = Date(),
         revokedAt: Date? = nil, revokedReason: String? = nil) {
        self.module = module
        self.version = version
        self.name = name
        self.platformID = platformID
        self.ownsPlatform = ownsPlatform
        self.scriptID = scriptID
        self.extensionID = extensionID
        self.packageSha256 = packageSha256
        self.activeSourceSHA256 = activeSourceSHA256
        self.installedAt = installedAt
        self.revokedAt = revokedAt
        self.revokedReason = revokedReason
    }

    enum CodingKeys: String, CodingKey {
        case module, version, name, platformID, ownsPlatform, scriptID, extensionID, packageSha256, activeSourceSHA256, installedAt, firstInstalledAt, revokedAt, revokedReason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        module = (try? c.decode(MarketModule.self, forKey: .module)) ?? .platform
        version = try c.decode(Int.self, forKey: .version)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        platformID = try c.decodeIfPresent(UUID.self, forKey: .platformID)
        ownsPlatform = try c.decodeIfPresent(Bool.self, forKey: .ownsPlatform)
        scriptID = try c.decodeIfPresent(UUID.self, forKey: .scriptID)
        extensionID = try c.decodeIfPresent(UUID.self, forKey: .extensionID)
        packageSha256 = try c.decodeIfPresent(String.self, forKey: .packageSha256)
        activeSourceSHA256 = try c.decodeIfPresent(String.self, forKey: .activeSourceSHA256)
        installedAt = (try? c.decode(Date.self, forKey: .installedAt)) ?? Date()
        firstInstalledAt = try? c.decodeIfPresent(Date.self, forKey: .firstInstalledAt)
        revokedAt = try c.decodeIfPresent(Date.self, forKey: .revokedAt)
        revokedReason = try c.decodeIfPresent(String.self, forKey: .revokedReason)
    }
}

struct CustomMarketPlatformBackup: Codable, Equatable, Sendable {
    let workID: String
    let platformID: UUID
    let name: String
    let searchURL: String
    let homeURL: String
    let savedAt: Date
}

final class CustomMarketInstallStore: ObservableObject {
    static let shared = CustomMarketInstallStore(reportsInstallations: true)
    private let defaults: UserDefaults
    private let key = "soulo_custom_market_installed"
    private let backupKey = "soulo_custom_market_platform_backups"
    @Published private(set) var revision = 0
    @Published fileprivate(set) var latestPublishedVersions: [String: Int] = [:]
    fileprivate var checkingAddOns = false
    fileprivate var addOnAttempts: [String: (version: Int, date: Date)] = [:]

    private let reportsInstallations: Bool
    private let receiptsKey = "soulo_custom_market_install_receipts"
    private let identityKey = "soulo_custom_market_install_identity"
    private var flushingInstallations = false

    private struct InstallReceipt: Codable, Equatable {
        let version: Int
        let sha256: String
    }

    init(defaults: UserDefaults = .standard, reportsInstallations: Bool = false) {
        self.defaults = defaults
        self.reportsInstallations = reportsInstallations
    }

    @MainActor
    func reportInstallation(_ work: MarketWorkDetail) {
        guard reportsInstallations, let sha256 = work.packageSha256, sha256.count == 64 else { return }
        var pending = receipts
        pending[work.id] = InstallReceipt(version: work.version, sha256: sha256)
        receipts = pending
        Task { await flushInstallations() }
    }

    @MainActor
    func flushInstallations() async {
        guard reportsInstallations, !flushingInstallations else { return }
        let preparedKey = "soulo_custom_market_install_history_prepared"
        if !defaults.bool(forKey: preparedKey) {
            var pending = receipts
            for (id, work) in all where pending[id] == nil && work.revokedAt == nil {
                if let sha256 = work.packageSha256, sha256.count == 64 {
                    pending[id] = InstallReceipt(version: work.version, sha256: sha256)
                }
            }
            receipts = pending
            defaults.set(true, forKey: preparedKey)
        }
        guard !receipts.isEmpty else { return }
        flushingInstallations = true
        defer { flushingInstallations = false }
        let identity = defaults.string(forKey: identityKey).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(identity.uuidString, forKey: identityKey)
        let client = CustomMarketClient()
        while let (id, value) = receipts.first {
            do {
                try await client.recordInstallation(workID: id, version: value.version,
                                                    installationID: identity, sha256: value.sha256)
            } catch CustomMarketError.api(let status, _, _, _) where [400, 404, 410].contains(status) {
                // A rejected or unavailable version cannot be counted later.
            } catch {
                return
            }
            var pending = receipts
            if pending[id] == value {
                pending.removeValue(forKey: id)
                receipts = pending
            }
        }
    }

    private var receipts: [String: InstallReceipt] {
        get {
            guard let data = defaults.data(forKey: receiptsKey) else { return [:] }
            return (try? JSONDecoder().decode([String: InstallReceipt].self, from: data)) ?? [:]
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: receiptsKey) }
    }

    var all: [String: CustomMarketInstalledWork] {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode([String: CustomMarketInstalledWork].self, from: data) else { return [:] }
        return value
    }

    subscript(workID: String) -> CustomMarketInstalledWork? {
        get { all[workID] }
        set {
            var copy = all
            var entry = newValue
            if let previous = copy[workID] {
                entry?.firstInstalledAt = previous.firstInstalledAt ?? previous.installedAt
            }
            copy[workID] = entry
            defaults.set(try? JSONEncoder().encode(copy), forKey: key)
            revision += 1
        }
    }

    var platformBackups: [CustomMarketPlatformBackup] {
        guard let data = defaults.data(forKey: backupKey),
              let value = try? JSONDecoder().decode([CustomMarketPlatformBackup].self, from: data) else { return [] }
        return value
    }
}

/// Remembers the link between each customization module and the user's submitted market work so editors show review status.
struct CustomMarketAuthoredLink: Codable, Equatable, Sendable {
    var workID: String
    var module: MarketModule
    var name: String
    var summary: String
    var authorName: String
    var contentRating: MarketContentRating
    var latestVersion: Int
    var status: MarketVersionStatus
    var rejectReason: String?
    var revokedReason: String?
    var updatedAt: Date
}

@MainActor
final class CustomMarketSubmissionLinkStore: ObservableObject {
    static let shared = CustomMarketSubmissionLinkStore()
    private let defaults: UserDefaults
    private let key = "soulo_custom_market_authored_links"
    @Published private(set) var byModule: [MarketModule: CustomMarketAuthoredLink] = [:]
    @Published private(set) var returnedWorkIDs: Set<String> = []

    var returnedSummary: String? {
        guard !returnedWorkIDs.isEmpty else { return nil }
        return CustomizationText.format("market_returned_count", String(returnedWorkIDs.count))
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    func link(for module: CustomizationModule) -> CustomMarketAuthoredLink? {
        byModule[MarketModule(customizationModule: module)]
    }

    func record(_ link: CustomMarketAuthoredLink) {
        if link.status == .rejected { returnedWorkIDs.insert(link.workID) }
        else { returnedWorkIDs.remove(link.workID) }
        byModule[link.module] = link
        persist()
    }

    func clearReviewState() {
        returnedWorkIDs = []
        byModule = [:]
        persist()
    }

    func clear(module: CustomizationModule) {
        byModule.removeValue(forKey: MarketModule(customizationModule: module))
        persist()
    }

    /// Merges server submission statuses so editors show up-to-date pending/approved/rejected state and reasons.
    func sync(from works: [MarketMyWork]) {
        let returned = Set(works.filter { $0.latest?.status == .rejected }.map(\.workId))
        if returned != returnedWorkIDs { returnedWorkIDs = returned }
        for work in works {
            guard let latest = work.latest else { continue }
            let existing = byModule[work.module]
            if existing == nil || existing?.workID == work.workId {
                byModule[work.module] = CustomMarketAuthoredLink(
                    workID: work.workId,
                    module: work.module,
                    name: latest.name,
                    summary: latest.summary ?? existing?.summary ?? "",
                    authorName: latest.authorName ?? existing?.authorName ?? "",
                    contentRating: latest.contentRating ?? existing?.contentRating ?? .everyone,
                    latestVersion: latest.version,
                    status: latest.status,
                    rejectReason: latest.rejectReason,
                    revokedReason: latest.revokedReason,
                    updatedAt: Date()
                )
            }
        }
        persist()
    }

    func refreshReviewState(for session: CustomMarketSession) async {
        guard session.isSignedIn else { return }
        let account = session.accountGeneration
        let client = CustomMarketClient(authorizer: session)
        guard let works = try? await client.mySubmissions(), !Task.isCancelled,
              account == session.accountGeneration else { return }
        sync(from: works)
    }

    private func load() {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: CustomMarketAuthoredLink].self, from: data) else { return }
        var map: [MarketModule: CustomMarketAuthoredLink] = [:]
        for (raw, val) in decoded {
            if let mod = MarketModule(rawValue: raw) { map[mod] = val }
        }
        byModule = map
    }

    private func persist() {
        let raw = Dictionary(uniqueKeysWithValues: byModule.map { ($0.key.rawValue, $0.value) })
        defaults.set(try? JSONEncoder().encode(raw), forKey: key)
    }
}

@MainActor
final class CustomMarketBlockedAuthorStore: ObservableObject {
    static let shared = CustomMarketBlockedAuthorStore()
    private let defaults: UserDefaults
    private let key = "soulo_custom_market_blocked_authors"
    @Published private(set) var blocked: [MarketBlockedAuthor] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key),
           let items = try? JSONDecoder().decode([MarketBlockedAuthor].self, from: data) {
            blocked = items
        }
    }

    func isBlocked(_ authorRef: String?) -> Bool {
        guard let authorRef, !authorRef.isEmpty else { return false }
        return blocked.contains { $0.authorRef == authorRef }
    }

    func addLocal(authorRef: String, authorName: String) {
        guard !authorRef.isEmpty, !isBlocked(authorRef) else { return }
        blocked.insert(.init(authorRef: authorRef, authorName: authorName, blockedAt: Date()), at: 0)
        persist()
    }

    func removeLocal(authorRef: String) {
        blocked.removeAll { $0.authorRef == authorRef }
        persist()
    }

    func replace(with remote: [MarketBlockedAuthor]) {
        blocked = remote
        persist()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(blocked), forKey: key)
    }
}

enum CustomMarketInstallState: Equatable {
    case notInstalled
    case installed(version: Int)
    case updateAvailable(installed: Int)
    case revoked(version: Int, reason: String?)
}

enum CustomMarketInstallOutcome: Equatable {
    case installed
    case alreadyInstalled
    case updated
    case requiresExtensionReview
}

/// Validates integrity, installs any of the 6 market work modules,
/// and disables revoked versions on sync.
@MainActor
struct CustomMarketInstaller {
    var platforms: PlatformDataStore = .shared
    var library: CustomizationLibrary = .shared
    var extensions: BrowserExtensionService = .shared
    var records: CustomMarketInstallStore = .shared

    func state(for work: MarketWorkDetail) -> CustomMarketInstallState {
        guard let record = records[work.id] else { return .notInstalled }
        if record.revokedAt != nil {
            if work.version > record.version { return .updateAvailable(installed: record.version) }
            return .revoked(version: record.version, reason: record.revokedReason)
        }
        switch work.module {
        case .platform:
            guard let id = record.platformID, platforms.platforms.contains(where: { $0.id == id }) else {
                return .notInstalled
            }
        case .home, .newTab, .widget:
            guard activeConfigurationWorkID(for: work.module) == work.id else { return .notInstalled }
        case .script:
            guard let id = record.scriptID, extensions.userScripts.contains(where: { $0.id == id }) else {
                return .notInstalled
            }
        case .webExtension:
            guard let id = record.extensionID, extensions.webExtensions.contains(where: { $0.id == id }) else {
                return .notInstalled
            }
        }
        return record.version >= work.version ? .installed(version: record.version) : .updateAvailable(installed: record.version)
    }

    func appliedWorkIDs(for module: MarketModule) -> Set<String> {
        switch module {
        case .home, .newTab, .widget:
            guard let id = activeConfigurationWorkID(for: module), records[id]?.revokedAt == nil else { return [] }
            return [id]
        case .platform:
            let visible = Set(platforms.platforms.filter(\.isVisible).map(\.id))
            return Set(records.all.compactMap { id, record in
                guard record.module == .platform, record.revokedAt == nil,
                      let platformID = record.platformID, visible.contains(platformID) else { return nil }
                return id
            })
        case .script, .webExtension:
            return []
        }
    }

    func applyInstalledWork(_ work: MarketWorkDetail, into scope: SearchGroupScope) throws {
        guard let record = records[work.id], record.module == work.module,
              work.package.module == work.module, work.version >= record.version else {
            throw CustomMarketError.invalidResponse
        }
        if record.revokedAt != nil, work.version == record.version {
            throw CustomMarketError.revoked(reason: record.revokedReason)
        }
        try install(work, into: scope)
        if work.module == .platform, let id = records[work.id]?.platformID,
           let platform = platforms.platforms.first(where: { $0.id == id }), !platform.isVisible {
            platforms.toggleVisibility(platform: platform)
        }
    }

    /// Verifies that the downloaded package matches its approved SHA-256 digest.
    static func verifyIntegrity(of work: MarketWorkDetail) throws {
        guard let expected = work.packageSha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !expected.isEmpty else { return }
        let actual = try work.package.canonicalSHA256()
        guard actual == expected else { throw CustomMarketError.integrityMismatch }
    }

    /// The same checks a pasted platform goes through in Customization.
    static func document(for package: MarketPackage) throws -> CustomizationPlatform {
        guard package.schema == "soulo.custom.v1", package.module == .platform, let p = package.platform else {
            throw CustomizationInputError.format
        }
        let item: [String: String] = ["name": p.name, "url": p.url, "homeURL": p.homeURL]
        guard URL(string: p.url.replacingOccurrences(of: "%@", with: "x"))?.scheme?.lowercased() == "https",
              URL(string: p.homeURL)?.scheme?.lowercased() == "https" else {
            throw CustomizationInputError.field("url")
        }
        guard let data = try? JSONSerialization.data(withJSONObject: item),
              let text = String(data: data, encoding: .utf8) else {
            throw CustomizationInputError.format
        }
        return try CustomizationPlatform.parse(text)
    }

    static func extensionPackage(for package: MarketPackage) throws -> CustomizationExtensionPackage {
        guard package.schema == "soulo.custom.v1", package.module == .webExtension,
              let source = package.editorSourceText() else {
            throw CustomizationInputError.format
        }
        let parsed = try CustomizationExtensionPackage.parse(source)
        try CustomMarketCodeAudit.auditExtension(parsed)
        return parsed
    }

    /// Synchronous install path for `platform` (also kept for backwards compatibility with existing tests).
    @discardableResult
    func install(_ work: MarketWorkDetail, into scope: SearchGroupScope) throws -> CustomMarketInstallOutcome {
        try Self.verifyIntegrity(of: work)
        let outcome: CustomMarketInstallOutcome
        switch work.module {
        case .platform: outcome = try installPlatform(work, into: scope)
        case .home, .newTab: outcome = try installLanding(work)
        case .widget: outcome = try installWidget(work)
        case .script, .webExtension: throw CustomizationInputError.format
        }
        if outcome == .installed || outcome == .updated { records.reportInstallation(work) }
        return outcome
    }

    /// Async install path supporting all 6 modules (including user scripts with requirement resolution and extension staging).
    func installAsync(_ work: MarketWorkDetail, into scope: SearchGroupScope) async throws -> CustomMarketInstallOutcome {
        switch work.module {
        case .platform, .home, .newTab, .widget:
            return try install(work, into: scope)
        case .script:
            try Self.verifyIntegrity(of: work)
            if let preview = try scriptUpdatePreview(for: work) {
                guard !preview.needsNewAccess else { throw CustomMarketError.codePolicy(AppLocalization.string("userscript_permissions_title")) }
                let updated = try await extensions.applyUserScriptUpdate(preview)
                recordScriptInstalled(work, record: updated)
                return .updated
            }
            return try await installScript(work)
        case .webExtension:
            try Self.verifyIntegrity(of: work)
            if case .installed = state(for: work) { return .alreadyInstalled }
            if let saved = records[work.id], saved.module == .webExtension, saved.revokedAt == nil,
               case .updateAvailable = state(for: work) {
                try await updateExtension(work, replacing: saved)
                return .updated
            }
            return .requiresExtensionReview
        }
    }

    /// Prepares a `webExtension` work into a native `WebExtensionInstallPreview` for permission confirmation.
    func prepareExtensionPreview(for work: MarketWorkDetail) async throws -> WebExtensionInstallPreview {
        try Self.verifyIntegrity(of: work)
        let replacingID = records[work.id]?.extensionID.flatMap { id in
            extensions.webExtensions.contains(where: { $0.id == id }) ? id : nil
        }
        if let installURL = work.package.webExtension?.installURL {
            return try await WebExtensionStoreInstallService.shared.preview(from: installURL, replacing: replacingID, service: extensions)
        }
        let parsed = try Self.extensionPackage(for: work.package)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("soulo-market-ext-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try parsed.write(to: directory)
        return try await extensions.previewWebExtension(from: directory, replacing: replacingID)
    }

    func recordExtensionInstalled(_ work: MarketWorkDetail, record: WebExtensionRecord) {
        // The extension manager retains the previous installed resources for rollback.
        records[work.id] = .init(
            module: .webExtension,
            version: work.version,
            name: work.name,
            extensionID: record.id,
            packageSha256: work.packageSha256,
            installedAt: Date()
        )
        records.reportInstallation(work)
    }

    private func updateExtension(_ work: MarketWorkDetail, replacing saved: CustomMarketInstalledWork) async throws {
        guard let id = saved.extensionID, let current = extensions.webExtensions.first(where: { $0.id == id }) else {
            throw CancellationError()
        }
        let preview = try await prepareExtensionPreview(for: work)
        defer { extensions.discardWebExtensionPreview(preview) }
        try Task.checkCancellation()
        guard records[work.id] == saved, preview.replacingID == id,
              preview.replacingResourceName == current.storedResourceName,
              preview.identity == current.packageIdentity,
              preview.verifiedStoreIdentifier == current.verifiedStoreIdentifier else { throw CustomMarketError.integrityMismatch }
        if let old = current.version, let next = preview.version, UserScriptUpdateLoader.isNewer(old, than: next) {
            throw CustomMarketError.invalidResponse
        }
        let updated = try await extensions.installWebExtension(preview, access: preview.access)
        recordExtensionInstalled(work, record: updated)
    }

    /// Reuse the version list from the existing revocation check. Only fetch
    /// newer published add-ons, never home pages, platforms or widgets.
    func updateInstalledAddOns(using api: any CustomMarketAPI, defaults: UserDefaults = .standard, now: Date = Date()) async {
        func allowed() -> Bool {
            !Task.isCancelled && WebExtensionStoreInstallService.automaticUpdatesEnabled(in: defaults)
                && !defaults.bool(forKey: "is_incognito") && BrowserResourcePolicy.shared.allowsSpeculation
        }
        guard allowed(), !records.checkingAddOns, !records.latestPublishedVersions.isEmpty else { return }
        records.checkingAddOns = true
        defer { records.checkingAddOns = false }
        let installed = records.all
        var remaining = 4
        let queue = records.latestPublishedVersions.sorted {
            (records.addOnAttempts[$0.key]?.date ?? .distantPast) < (records.addOnAttempts[$1.key]?.date ?? .distantPast)
        }
        for (id, version) in queue {
            guard remaining > 0, allowed() else { return }
            guard let saved = installed[id], saved.revokedAt == nil, version > saved.version,
                  saved.module == .script || saved.module == .webExtension else { continue }
            if let attempt = records.addOnAttempts[id], attempt.version == version,
               now.timeIntervalSince(attempt.date) < 3_600 { continue }
            if saved.module == .webExtension {
                guard #available(iOS 18.4, *), BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled,
                      extensions.webExtensions.contains(where: { $0.id == saved.extensionID }) else { continue }
            } else {
                guard let scriptID = saved.scriptID, let script = extensions.userScript(id: scriptID),
                      script.isEnabled, script.isBuiltIn != true, !extensions.updatingUserScripts.contains(scriptID),
                      !extensions.isEditingUserScript(scriptID),
                      (script.updatedAt ?? script.installedAt) <= saved.installedAt else { continue }
            }
            remaining -= 1
            // Give the rest of the queue a turn, but retry temporary failures on the next hourly check.
            records.addOnAttempts[id] = (version, now)
            do {
                let work = try await api.work(id: id)
                guard allowed() else { records.addOnAttempts[id] = nil; return }
                guard records[id] == saved, work.id == id, work.module == saved.module, work.package.module == work.module,
                      work.version == version, work.packageSha256?.count == 64,
                      CustomMarketConfiguration.isVersion(CustomMarketConfiguration.appVersion, atLeast: work.minSouloVersion),
                      !CustomMarketBlockedAuthorStore.shared.isBlocked(work.authorRef) else { continue }
                try Self.verifyIntegrity(of: work)
                if work.module == .webExtension {
                    try await updateExtension(work, replacing: saved)
                } else {
                    guard let preview = try scriptUpdatePreview(for: work),
                          (preview.installed.updatedAt ?? preview.installed.installedAt) <= saved.installedAt else { continue }
                    if !preview.needsNewAccess {
                        let script = try await extensions.applyUserScriptUpdate(preview, automatic: true)
                        recordScriptInstalled(work, record: script)
                    }
                }
            } catch {
                if error is CancellationError || Task.isCancelled { records.addOnAttempts[id] = nil }
                if Task.isCancelled { return }
            }
        }
    }

    // MARK: - Per-module installers

    private func installPlatform(_ work: MarketWorkDetail, into scope: SearchGroupScope) throws -> CustomMarketInstallOutcome {
        let parsed = try Self.document(for: work.package)
        let item = parsed.document.groups.flatMap(\.platforms).first!
        switch state(for: work) {
        case .installed:
            return .alreadyInstalled
        case .updateAvailable:
            guard let record = records[work.id], let id = record.platformID else { return .alreadyInstalled }
            platforms.updatePlatform(id: id, name: item.name, searchURL: item.url,
                                     homeURL: item.homeURL ?? SearchPlatformURLInput.derivedHomeURL(from: item.url))
            records[work.id] = .init(module: .platform, version: work.version, name: work.name,
                                     platformID: id, ownsPlatform: record.ownsPlatform,
                                     packageSha256: work.packageSha256, installedAt: Date())
            return .updated
        case .notInstalled, .revoked:
            let beforeImport = Set(platforms.platforms.map(\.id))
            let result: PlatformImportResult
            switch scope {
            case .region(let region): result = platforms.applyImport(parsed.document, groupName: nil, region: region)
            case .custom(let id): result = platforms.applyImport(parsed.document, groupName: nil, intoGroupID: id)
            }
            guard result.matchedPlatforms > 0,
                  let installed = platforms.platforms.first(where: { $0.searchURLTemplate == item.url }) else {
                throw CustomizationInputError.field(CustomizationText.text("destination"))
            }
            records[work.id] = .init(module: .platform, version: work.version, name: work.name,
                                     platformID: installed.id,
                                     ownsPlatform: !beforeImport.contains(installed.id)
                                        || (records[work.id]?.platformID == installed.id && records[work.id]?.ownsPlatform == true),
                                     packageSha256: work.packageSha256, installedAt: Date())
            return result.addedPlatforms > 0 || result.changedGroups > 0 ? .installed : .alreadyInstalled
        }
    }

    private func installLanding(_ work: MarketWorkDetail) throws -> CustomMarketInstallOutcome {
        let mod = work.module.customizationModule
        guard let html = (work.module == .home ? work.package.home?.html : work.package.newTab?.html) else {
            throw CustomizationInputError.format
        }
        let layout = try CustomizationLanding.parse(html, module: mod)
        let current = state(for: work)
        if case .installed = current { return .alreadyInstalled }
        let wasUpdate = records[work.id] != nil
        // Local shortcuts and Orbit layouts are keyed by the document. Only carry them across an
        // in-place update of the same verified work, never a local edit or a switch.
        if mod == .home, case .updateAvailable = current,
           let installed = records[work.id], installed.revokedAt == nil,
           installed.activeSourceSHA256 != nil, installed.packageSha256 != nil, work.packageSha256?.isEmpty == false,
           let previous = library.layouts[mod]?.html, let next = layout.html,
           (previous.isBuiltInHomeTemplate && next.isBuiltInHomeTemplate)
            || work.id == "888e8d93-0f83-4bb8-8b7a-6e901a481ec0", // Official Orbit work, including notes and layout
           library.templateState(for: next, module: mod) == nil,
           let savedState = library.templateState(for: previous, module: mod) {
            try library.saveTemplateState(savedState, for: next, module: mod)
        }
        try library.apply(layout, for: mod, preservingDraft: true)
        records[work.id] = .init(module: work.module, version: work.version, name: work.name,
                                 packageSha256: work.packageSha256, activeSourceSHA256: sourceFingerprint(for: mod))
        return wasUpdate ? .updated : .installed
    }

    private func installWidget(_ work: MarketWorkDetail) throws -> CustomMarketInstallOutcome {
        guard let config = work.package.widget, config.invalidField == nil else {
            throw CustomizationInputError.format
        }
        if case .installed = state(for: work) { return .alreadyInstalled }
        let wasUpdate = records[work.id] != nil
        try library.applyWidget(config, preservingDraft: true)
        records[work.id] = .init(module: .widget, version: work.version, name: work.name,
                                 packageSha256: work.packageSha256, activeSourceSHA256: sourceFingerprint(for: .widget))
        return wasUpdate ? .updated : .installed
    }

    func scriptUpdatePreview(for work: MarketWorkDetail) throws -> UserScriptUpdatePreview? {
        guard work.module == .script, case .updateAvailable = state(for: work),
              let id = records[work.id]?.scriptID, let existing = extensions.userScript(id: id),
              let source = work.package.script?.source else { return nil }
        try Self.verifyIntegrity(of: work)
        try CustomMarketCodeAudit.auditUserScript(source)
        let metadata = try extensions.previewUserScript(source: source, fallbackName: work.name).metadata
        guard metadata.name != nil, !metadata.patterns.isEmpty,
              existing.namespace == metadata.namespace else { throw CustomMarketError.invalidResponse }
        return UserScriptUpdatePreview(installed: existing, source: source, sourceURL: nil, metadata: metadata)
    }

    func recordScriptInstalled(_ work: MarketWorkDetail, record: UserScriptRecord) {
        records[work.id] = .init(module: .script, version: work.version, name: work.name,
                                 scriptID: record.id, packageSha256: work.packageSha256, installedAt: Date())
        records.reportInstallation(work)
    }

    private func installScript(_ work: MarketWorkDetail) async throws -> CustomMarketInstallOutcome {
        guard let source = work.package.script?.source else { throw CustomizationInputError.format }
        try CustomMarketCodeAudit.auditUserScript(source)
        let preview = try extensions.previewUserScript(source: source, fallbackName: work.name)
        guard preview.metadata.name != nil, !preview.metadata.patterns.isEmpty else {
            throw CustomizationInputError.field("@match")
        }
        if case .installed = state(for: work) { return .alreadyInstalled }
        let priorID = records[work.id]?.scriptID.flatMap { extensions.userScript(id: $0)?.id }
        let saved = try await extensions.saveUserScriptResolvingRequirements(
            id: priorID,
            fallbackName: preview.name,
            source: source,
            explicitPatterns: nil,
            injectionTime: nil
        )
        let wasUpdate = priorID != nil
        recordScriptInstalled(work, record: saved)
        return wasUpdate ? .updated : .installed
    }

    // MARK: - Installed version revocation sync

    /// Removes the local installation while leaving saved copies and submissions intact.
    func removeInstalledWork(workID: String) throws {
        guard let record = records[workID] else { return }
        let otherRecords = records.all.filter { $0.key != workID }.values
        switch record.module {
        case .home, .newTab, .widget:
            if activeConfigurationWorkID(for: record.module) == workID {
                try library.restore(record.module.customizationModule)
            }
        case .platform:
            if record.ownsPlatform == true, let id = record.platformID {
                if let successor = records.all.first(where: { $0.key != workID && $0.value.platformID == id }) {
                    var shared = successor.value
                    shared.ownsPlatform = true
                    records[successor.key] = shared
                } else {
                    platforms.deleteCustomPlatform(id: id)
                }
            }
        case .script:
            if let id = record.scriptID, !otherRecords.contains(where: { $0.scriptID == id }) {
                extensions.deleteUserScript(id)
            }
        case .webExtension:
            if let id = record.extensionID, !otherRecords.contains(where: { $0.extensionID == id }) {
                extensions.deleteWebExtension(id)
            }
        }
        records[workID] = nil
        records.latestPublishedVersions[workID] = nil
    }

    private func sourceFingerprint(for module: CustomizationModule) -> String? {
        library.activeSource(for: module).map {
            SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    private func activeConfigurationWorkID(for module: MarketModule) -> String? {
        let entries = records.all.filter { $0.value.module == module }
            .sorted { $0.value.installedAt > $1.value.installedAt }
        guard let newest = entries.first, let fingerprint = sourceFingerprint(for: module.customizationModule) else { return nil }
        // Rows saved before fingerprints can be identified by the on-disk
        // installation time, which precedes the date written to the record.
        if newest.value.activeSourceSHA256 == nil,
           let modifiedAt = library.activeSourceModifiedAt(for: module.customizationModule),
           modifiedAt <= newest.value.installedAt,
           newest.value.installedAt.timeIntervalSince(modifiedAt) < 2 {
            return newest.key
        }
        return entries.first { $0.value.activeSourceSHA256 == fingerprint }?.key
    }

    /// Immediately marks a locally installed market work revoked and disables it on this device.
    func applyRevocation(workID: String, version: Int? = nil, reason: String?) {
        guard var rec = records[workID], rec.revokedAt == nil,
              version.map({ $0 == rec.version }) != false else { return }
        rec.revokedAt = Date()
        rec.revokedReason = reason
        records[workID] = rec
        disableInstalledWork(rec, workID: workID)
    }

    /// Queries the backend for revoked versions and disables any revoked installed works on this device.
    @discardableResult
    func syncRevocations(using api: any CustomMarketAPI) async -> [String] {
        (try? await refreshInstalled(using: api)) ?? []
    }

    func refreshInstalled(using api: any CustomMarketAPI) async throws -> [String] {
        Task { await records.flushInstallations() }
        let installed = records.all
        let queryItems = installed.map { MarketStatusCheckItem(workId: $0.key, version: $0.value.version) }
        var results: [MarketStatusCheckResult] = []
        for offset in stride(from: 0, to: queryItems.count, by: 100) {
            results += try await api.checkStatuses(Array(queryItems[offset..<min(offset + 100, queryItems.count)]))
        }
        var available = records.latestPublishedVersions
        var disabledNames: [String] = []
        for status in results {
            guard let rec = records[status.workId], rec.version == status.version else { continue }
            available[status.workId] = status.latestPublishedVersion
            guard status.revoked, rec.revokedAt == nil else { continue }
            applyRevocation(workID: status.workId, version: status.version, reason: status.revokedReason)
            disabledNames.append(rec.name.isEmpty ? status.workId : rec.name)
        }
        records.latestPublishedVersions = available
        return disabledNames
    }

    private func disableInstalledWork(_ rec: CustomMarketInstalledWork, workID: String) {
        switch rec.module {
        case .home:
            if activeConfigurationWorkID(for: .home) == workID { try? library.restore(.home, preservingDraft: true) }
        case .newTab:
            if activeConfigurationWorkID(for: .newTab) == workID { try? library.restore(.newTab, preservingDraft: true) }
        case .widget:
            if activeConfigurationWorkID(for: .widget) == workID { try? library.restore(.widget) }
        case .script:
            if let id = rec.scriptID { extensions.setUserScriptEnabled(id, enabled: false) }
        case .webExtension:
            if let id = rec.extensionID { extensions.setWebExtensionEnabled(id, enabled: false) }
        case .platform:
            if let id = rec.platformID,
               let platform = platforms.platforms.first(where: { $0.id == id }), platform.isVisible {
                platforms.toggleVisibility(platform: platform)
            }
        }
    }
}
