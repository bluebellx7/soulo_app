import Foundation

enum CloudTransferPhase: Equatable {
    case queued, checking, downloading, uploading, complete, failed
}

/// Keep the status list lightweight. It never contains source code, archive
/// bytes, permissions, storage, or the original download address.
struct CloudExtensionRow: Identifiable, Equatable {
    enum Source: Equatable { case link, package, missing, unsupported }
    let id: UUID
    let name: String
    let source: Source
    var received = false
}

struct CloudExtensionInventory {
    var rows: [CloudExtensionRow] = []
    var links: [CloudExtension] = []
    var packages: [CloudPackageFile] = []
}

extension WebExtensionRecord {
    /// Older installs can retain the store identity even if their source
    /// is a temporary download link. Never publish that original URL.
    var cloudStorePage: URL? {
        let resolver = WebExtensionStoreLinkResolver.self
        if let page = resolver.storePage(for: sourceURL) { return page }
        // The adapter also assigns this identity to a locally imported ZIP
        // for messaging and deduplication. It is not proof of a store source.
        // Fall through to the reviewed archive or market entry for such imports.
        if packageIdentity == WebExtensionTYTYAdapter.packageIdentity, verifiedStoreIdentifier == nil { return nil }
        if let identity = packageIdentity {
            if identity.hasPrefix("url:"), let page = resolver.storePage(for: String(identity.dropFirst(4))) { return page }
            if identity.hasPrefix("edge:"), let id = verifiedStoreIdentifier,
               id.range(of: #"\A[a-z]{32}\z"#, options: .regularExpression) != nil {
                return resolver.storePage(for: "https://microsoftedge.microsoft.com/addons/detail/" + id)
            }
            if identity.hasPrefix("chrome:") {
                if let page = resolver.storePage(for: String(identity.dropFirst(7))) { return page }
            }
        }
        return resolver.storePage(for: verifiedStoreIdentifier)
    }
}

/// A common installation ID links only devices that restored the same item.
/// An independent local installation keeps its own settings.
struct CloudExtensionConfiguration: Codable, Equatable, Sendable {
    var installation: UUID
    var changed: Date
    var enabled: Bool
    var access: WebExtensionAccess?
    var newTab = false

    static func deletionKey(_ id: UUID) -> String { CloudIdentity.hash("installation:" + id.uuidString) }
    var deletionKey: String { Self.deletionKey(installation) }

    func valid(script: Bool) -> Bool {
        guard changed.timeIntervalSinceReferenceDate.isFinite, changed <= Date().addingTimeInterval(300) else { return false }
        if script { return access == nil && !newTab }
        guard let access, access.blockedHosts.count <= 4096,
              access.blockedHosts.allSatisfy({ WebExtensionAccess.normalizedHost($0) == $0 }) else { return false }
        return [access.permissions, access.deniedPermissions, access.sites, access.deniedSites].allSatisfy { values in
            values.count <= 4096 && values.allSatisfy { key, date in
                !key.isEmpty && key.utf8.count <= 4096 && date == .distantFuture
            }
        }
    }
}

extension WebExtensionAccess {
    /// Never turn a temporary grant into lasting access on another device.
    var portableAccess: Self {
        Self(permissions: permissions.filter { $0.value == .distantFuture },
             sites: sites.filter { $0.value == .distantFuture },
             deniedPermissions: deniedPermissions.filter { $0.value == .distantFuture },
             deniedSites: deniedSites.filter { $0.value == .distantFuture },
             blockedHosts: blockedHosts, privateBrowsingAllowed: privateBrowsingAllowed)
    }

    func respecting(permissions declared: [String], sites patterns: [String], supportsPrivate: Bool) -> Self {
        var value = self
        let permissionSet = Set(declared), siteSet = Set(patterns)
        value.permissions = permissions.filter { permissionSet.contains($0.key) && deniedPermissions[$0.key] == nil }
        value.sites = sites.filter { siteSet.contains($0.key) && deniedSites[$0.key] == nil }
        if !supportsPrivate { value.privateBrowsingAllowed = false }
        return value
    }
}

extension CloudExtension {
    typealias PreviewLoader = @MainActor (CloudExtension, BrowserExtensionService) async throws -> (WebExtensionInstallPreview, MarketWorkDetail?)

    @MainActor func prepareCloudPreview(service: BrowserExtensionService, automatic: Bool = false) async throws -> (WebExtensionInstallPreview, MarketWorkDetail?) {
        guard #available(iOS 18.4, *) else { throw BrowserExtensionError.unsupportedSystem }
        var marketWork: MarketWorkDetail?
        var candidate: WebExtensionInstallPreview
        if let marketID = self.marketID {
            let work = try await CustomMarketClient().work(id: marketID)
            guard work.id == marketID, work.module == .webExtension,
                  CustomMarketConfiguration.isVersion(CustomMarketConfiguration.appVersion, atLeast: work.minSouloVersion)
            else { throw CloudDataError.invalid }
            candidate = try await CustomMarketInstaller(extensions: service).prepareExtensionPreview(for: work)
            marketWork = work
        } else if let url = self.storePage {
            candidate = try await WebExtensionStoreInstallService.shared.preview(from: url.absoluteString, service: service,
                                                                                automatic: automatic)
        } else if let bytes = self.archive {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
            defer { try? FileManager.default.removeItem(at: file) }
            try await Task.detached(priority: .utility) {
                try bytes.write(to: file, options: [.atomic, .completeFileProtection])
            }.value
            try Task.checkCancellation()
            candidate = try await service.previewWebExtension(from: file)
        } else { throw CloudDataError.invalid }
        return (candidate, marketWork)
    }
}
