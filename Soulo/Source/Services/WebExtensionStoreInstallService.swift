import Combine
import CryptoKit
import Foundation

struct WebExtensionRemotePackage: Equatable {
    enum Store: String, Equatable {
        case chrome
        case edge
        case firefox
        case direct
    }

    let store: Store
    let downloadURL: URL
    let fileExtension: String
    var identifier: String? = nil
}

enum WebExtensionStoreInstallError: LocalizedError {
    case invalidLink
    case insecureLink
    case insecureRedirect
    case invalidResponse
    case packageTooLarge
    case unavailable

    var errorDescription: String? {
        switch self {
        case .invalidLink:
            AppLocalization.string("web_extension_store_invalid_link")
        case .insecureLink:
            AppLocalization.string("web_extension_store_https_required")
        case .insecureRedirect:
            AppLocalization.string("web_extension_store_insecure_redirect")
        case .invalidResponse:
            AppLocalization.string("web_extension_store_download_failed")
        case .packageTooLarge:
            AppLocalization.string("web_extension_store_package_too_large")
        case .unavailable:
            AppLocalization.string("cloud_store_missing")
        }
    }
}

enum WebExtensionStoreRedirectPolicy {
    static func allows(_ redirectURL: URL, store: WebExtensionRemotePackage.Store) -> Bool {
        if redirectURL.scheme?.lowercased() == "https" { return true }
        guard store == .edge,
              redirectURL.scheme?.lowercased() == "http",
              let host = redirectURL.host?.lowercased() else { return false }
        return host == "delivery.mp.microsoft.com"
            || host.hasSuffix(".delivery.mp.microsoft.com")
    }
}

final class WebExtensionStoreSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let store: WebExtensionRemotePackage.Store
    private let lock = NSLock()
    private var sizeLimitExceeded = false
    private var receivedBytes = false

    var hasReceivedBytes: Bool { lock.withLock { receivedBytes } }

    var exceededSizeLimit: Bool { lock.withLock { sizeLimitExceeded } }

    init(store: WebExtensionRemotePackage.Store) {
        self.store = store
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        BrowserStartupTrace.mark("extension_store_transport_finished")
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten == bytesWritten {
            lock.withLock { receivedBytes = true }
            BrowserStartupTrace.mark("extension_store_first_bytes", detail: "expected=\(totalBytesExpectedToWrite)")
        }
        if totalBytesWritten > WebExtensionStoreInstallService.maximumPackageSize
            || totalBytesExpectedToWrite > WebExtensionStoreInstallService.maximumPackageSize {
            lock.withLock { sizeLimitExceeded = true }
            downloadTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        BrowserStartupTrace.mark("extension_store_redirect", detail: (request.url?.scheme ?? "") + ":" + (request.url?.host ?? ""))
        guard let url = request.url,
              WebExtensionStoreRedirectPolicy.allows(url, store: store) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        for metric in metrics.transactionMetrics {
            BrowserStartupTrace.mark("extension_store_transaction", detail:
                "\(metric.request.url?.host ?? ""):status=\((metric.response as? HTTPURLResponse)?.statusCode ?? 0):proxy=\(metric.isProxyConnection):protocol=\(metric.networkProtocolName ?? "")")
        }
    }
}

extension Notification.Name {
    static let webExtensionStoreInstallRequested = Notification.Name("soulo.webExtensionStoreInstallRequested")
}

enum WebExtensionStoreLinkResolver {
    private static let chromeHosts = Set(["chromewebstore.google.com", "chrome.google.com"])
    private static let edgeHosts = Set(["microsoftedge.microsoft.com"])
    private static let firefoxHosts = Set(["addons.mozilla.org", "www.addons.mozilla.org"])

    static func resolve(_ rawValue: String) throws -> WebExtensionRemotePackage {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw WebExtensionStoreInstallError.invalidLink }

        if isChromeIdentifier(value) {
            return chromePackage(identifier: value)
        }

        guard let url = URL(string: value), let host = url.host?.lowercased() else {
            throw WebExtensionStoreInstallError.invalidLink
        }
        guard url.scheme?.lowercased() == "https" else {
            throw WebExtensionStoreInstallError.insecureLink
        }

        let pathExtension = url.pathExtension.lowercased()
        if ["crx", "xpi", "zip"].contains(pathExtension) {
            return WebExtensionRemotePackage(
                store: .direct,
                downloadURL: url,
                fileExtension: pathExtension
            )
        }

        if chromeHosts.contains(host), let identifier = identifier(in: url, pattern: #"^[a-p]{32}$"#) {
            return chromePackage(identifier: identifier)
        }
        if edgeHosts.contains(host), let identifier = identifier(in: url, pattern: #"^[a-z]{32}$"#) {
            return edgePackage(identifier: identifier)
        }
        if firefoxHosts.contains(host), let slug = firefoxSlug(in: url) {
            var components = URLComponents()
            components.scheme = "https"
            components.host = "addons.mozilla.org"
            components.path = "/firefox/downloads/latest/\(slug)/latest.xpi"
            guard let downloadURL = components.url else {
                throw WebExtensionStoreInstallError.invalidLink
            }
            return WebExtensionRemotePackage(store: .firefox, downloadURL: downloadURL, fileExtension: "xpi")
        }

        throw WebExtensionStoreInstallError.invalidLink
    }

    static func canInstall(from url: URL?) -> Bool {
        guard let url else { return false }
        return (try? resolve(url.absoluteString)) != nil
    }

    static func storePage(for source: String?) -> URL? {
        guard let source = source?.trimmingCharacters(in: .whitespacesAndNewlines),
              let package = try? resolve(source), package.store != .direct else { return nil }
        if isChromeIdentifier(source) {
            return URL(string: "https://chromewebstore.google.com/detail/" + source)
        }
        guard var page = URLComponents(string: source), page.user == nil, page.password == nil, page.port == nil else { return nil }
        page.query = nil
        page.fragment = nil
        if package.store == .firefox, let url = page.url, let slug = firefoxSlug(in: url) {
            page.host = "addons.mozilla.org"
            page.path = "/firefox/addon/\(slug)/"
        }
        return page.url
    }

    // These protocol versions are independent of the device OS and the Safari UA.
    // Keep the tested order in one signed profile. Direct downloads never use it.
    static let chromeProductVersions: [String] = {
        guard let url = Bundle.main.url(forResource: "extension-store", withExtension: "json", subdirectory: "UserScripts"),
              let data = try? Data(contentsOf: url),
              let profile = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [] }
        var seen = Set<String>()
        return (profile["chromeProductVersions"] ?? []).filter { value in
            let parts = value.split(separator: ".", omittingEmptySubsequences: false)
            return parts.count == 4 && parts.allSatisfy { UInt32($0) != nil && $0.allSatisfy(\.isNumber) }
                && seen.insert(value).inserted
        }
    }()

    private static func chromePackage(identifier: String) -> WebExtensionRemotePackage {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "clients2.google.com"
        components.path = "/service/update2/crx"
        components.queryItems = [
            URLQueryItem(name: "response", value: "redirect"),
            chromeProductVersions.first.map { URLQueryItem(name: "prodversion", value: $0) },
            URLQueryItem(name: "acceptformat", value: "crx2,crx3"),
            URLQueryItem(name: "x", value: "id=\(identifier)&uc")
        ].compactMap { $0 }
        return WebExtensionRemotePackage(store: .chrome, downloadURL: components.url!, fileExtension: "crx", identifier: identifier)
    }

    private static func edgePackage(identifier: String) -> WebExtensionRemotePackage {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "edge.microsoft.com"
        components.path = "/extensionwebstorebase/v1/crx"
        components.queryItems = [
            URLQueryItem(name: "response", value: "redirect"),
            URLQueryItem(name: "x", value: "id=\(identifier)&installsource=ondemand&uc")
        ]
        return WebExtensionRemotePackage(store: .edge, downloadURL: components.url!, fileExtension: "crx", identifier: identifier)
    }

    private static func identifier(in url: URL, pattern: String) -> String? {
        url.pathComponents
            .map { $0.lowercased() }
            .last { $0.range(of: pattern, options: .regularExpression) != nil }
    }

    private static func firefoxSlug(in url: URL) -> String? {
        let components = url.pathComponents.filter { $0 != "/" }
        guard let addonIndex = components.firstIndex(of: "addon"),
              components.indices.contains(addonIndex + 1) else { return nil }
        let slug = components[addonIndex + 1].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !slug.isEmpty,
              slug.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else { return nil }
        return slug
    }

    private static func isChromeIdentifier(_ value: String) -> Bool {
        value.range(of: #"^[a-p]{32}$"#, options: .regularExpression) != nil
    }
}

final class EdgeExtensionUpdateManifest: NSObject, XMLParserDelegate {
    struct Package {
        let url: URL
        let version: String
        let sha256: String
    }

    private let identifier: String
    private var matchingApp = false
    private var update: [String: String]?

    private init(identifier: String) {
        self.identifier = identifier
    }

    static func read(_ data: Data, identifier: String) throws -> Package? {
        let manifest = EdgeExtensionUpdateManifest(identifier: identifier)
        let parser = XMLParser(data: data)
        parser.delegate = manifest
        guard parser.parse(), let update = manifest.update else { throw WebExtensionStoreInstallError.invalidResponse }
        if update["status"] == "noupdate" { return nil }
        guard update["status"] == "ok",
              let url = update["codebase"].flatMap(URL.init(string:)),
              url.user == nil, url.password == nil,
              WebExtensionStoreRedirectPolicy.allows(url, store: .edge),
              let version = update["version"], !version.isEmpty,
              let sha256 = update["hash_sha256"]?.lowercased(),
              sha256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
            throw WebExtensionStoreInstallError.invalidResponse
        }
        return Package(url: url, version: version, sha256: sha256)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if elementName == "app" { matchingApp = attributes["appid"] == identifier && attributes["status"] == "ok" }
        if elementName == "updatecheck", matchingApp { update = attributes }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if elementName == "app" { matchingApp = false }
    }
}

@MainActor
final class WebExtensionStoreInstallService: ObservableObject {
    static let shared = WebExtensionStoreInstallService()
    nonisolated static let maximumPackageSize: Int64 = 100 * 1_024 * 1_024
    nonisolated static let automaticUpdatesKey = "web_extensions.automatic_updates"
    private static let automaticCheckTimesKey = "web_extensions.automatic_update_checks"
    nonisolated private static let officialUpdateSources: Set<String> = [
        "https://soulo.dkluge.com/downloads/soulo-search-platform.zip"
    ]
    @Published private(set) var updating: Set<UUID> = []
    private var checkingAutomatically = false

    private init() {}

    nonisolated static func automaticUpdatesEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: automaticUpdatesKey) == nil || defaults.bool(forKey: automaticUpdatesKey)
    }

    // A direct package is eligible only when the installation has a stable
    // identity to check against the replacement downloaded from the same URL.
    nonisolated static func updateSource(for record: WebExtensionRecord) -> String? {
        if let source = storeUpdateSource(for: record.sourceURL) { return source }
        guard let source = record.sourceURL, record.packageIdentity?.isEmpty == false,
              let package = try? WebExtensionStoreLinkResolver.resolve(source), package.store == .direct,
              package.downloadURL.user == nil, package.downloadURL.password == nil else { return nil }
        return source
    }

    nonisolated static func officialUpdateSource(for source: String?) -> String? {
        guard let source, officialUpdateSources.contains(source) else { return nil }
        return source
    }

    nonisolated static func storeUpdateSource(for source: String?) -> String? {
        if let official = officialUpdateSource(for: source) { return official }
        guard WebExtensionStoreLinkResolver.storePage(for: source) != nil else { return nil }
        return source
    }

    nonisolated static func updateDetailsURL(for source: String?) -> URL? {
        if officialUpdateSource(for: source) != nil { return URL(string: "https://soulo.dkluge.com/extensions.html") }
        return WebExtensionStoreLinkResolver.storePage(for: source)
    }

    func checkAutomaticUpdates(service: BrowserExtensionService, defaults: UserDefaults = .standard, now: Date = .now) async {
        guard #available(iOS 18.4, *), BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled,
              !checkingAutomatically, !Task.isCancelled, Self.automaticUpdatesEnabled(in: defaults), !defaults.bool(forKey: "is_incognito"),
              BrowserResourcePolicy.shared.allowsSpeculation else { return }
        let time = now.timeIntervalSince1970
        let installedIDs = Set(service.webExtensions.map { $0.id.uuidString })
        var checked = (defaults.dictionary(forKey: Self.automaticCheckTimesKey) as? [String: Double] ?? [:])
            .filter { installedIDs.contains($0.key) }
        let candidates = service.webExtensions.filter { record in
            guard Self.updateSource(for: record) != nil else { return false }
            let previous = checked[record.id.uuidString] ?? .zero
            return previous > time || time - previous >= 24 * 60 * 60
        }.sorted { checked[$0.id.uuidString, default: 0] < checked[$1.id.uuidString, default: 0] }
        guard !candidates.isEmpty else { return }
        checkingAutomatically = true
        defer { checkingAutomatically = false }
        for record in candidates.prefix(4) {
            guard !Task.isCancelled, Self.automaticUpdatesEnabled(in: defaults), !defaults.bool(forKey: "is_incognito"),
                  BrowserResourcePolicy.shared.allowsSpeculation else { return }
            guard !updating.contains(record.id), !service.loadingWebExtensions.contains(record.id) else { continue }
            do {
                _ = try await applyStoreUpdate(for: record.id, service: service, automaticDefaults: defaults)
            } catch {
                // A failed request has the same backoff. Users can retry from Check Updates.
                if Task.isCancelled { return }
            }
            guard !Task.isCancelled else { return }
            checked[record.id.uuidString] = time
            defaults.set(checked, forKey: Self.automaticCheckTimesKey)
        }
    }

    /// Store updates reuse the existing consent and the installer's transactional rollback.
    func applyStoreUpdate(for id: UUID, service: BrowserExtensionService? = nil,
                          automaticDefaults: UserDefaults? = nil) async throws -> WebExtensionRecord? {
        let service = service ?? .shared
        guard let record = service.webExtensions.first(where: { $0.id == id }),
              let source = Self.updateSource(for: record) else {
            throw WebExtensionStoreInstallError.invalidLink
        }
        if Self.officialUpdateSource(for: source) != nil, record.packageIdentity != "url:" + source {
            throw WebExtensionStoreInstallError.invalidResponse
        }
        guard updating.insert(id).inserted else { throw CancellationError() }
        defer { updating.remove(id) }
        let package = try WebExtensionStoreLinkResolver.resolve(source)
        let verifiedEdgePackage: EdgeExtensionUpdateManifest.Package?
        if package.store == .edge {
            verifiedEdgePackage = try await edgeUpdate(for: package, installedVersion: record.version)
            guard let edge = verifiedEdgePackage else { return nil }
            if let installed = record.version, !UserScriptUpdateLoader.isNewer(edge.version, than: installed) { return nil }
        } else {
            verifiedEdgePackage = nil
        }
        guard let preview = try await previewUpdate(for: record, service: service, edge: verifiedEdgePackage,
                                                    automatic: automaticDefaults != nil) else { return nil }
        defer { service.discardWebExtensionPreview(preview) }
        try Task.checkCancellation()
        if let defaults = automaticDefaults {
            guard Self.automaticUpdatesEnabled(in: defaults), !defaults.bool(forKey: "is_incognito"),
                  BrowserResourcePolicy.shared.allowsSpeculation else { throw CancellationError() }
        }
        return try await service.installWebExtension(preview, access: preview.access)
    }

    func previewUpdate(for record: WebExtensionRecord) async throws -> WebExtensionInstallPreview? {
        try await previewUpdate(for: record, service: .shared, edge: nil)
    }

    private func previewUpdate(for record: WebExtensionRecord, service: BrowserExtensionService,
                               edge: EdgeExtensionUpdateManifest.Package?, automatic: Bool = false) async throws -> WebExtensionInstallPreview? {
        guard let source = record.sourceURL else { return nil }
        let update = try await preview(from: source, replacing: record.id, service: service, edge: edge, automatic: automatic)
        var keepPreview = false
        defer {
            if !keepPreview { service.discardWebExtensionPreview(update) }
        }
        try Task.checkCancellation()
        guard let version = update.version, !version.isEmpty,
              record.packageIdentity.map({ update.identity == $0 }) ?? true,
              record.verifiedStoreIdentifier.map({ update.verifiedStoreIdentifier == $0 }) ?? true,
              update.replacingID == record.id, update.replacingResourceName == record.storedResourceName else {
            throw WebExtensionStoreInstallError.invalidResponse
        }
        if let edge, UserScriptUpdateLoader.isNewer(edge.version, than: version)
            || UserScriptUpdateLoader.isNewer(version, than: edge.version) {
            throw WebExtensionStoreInstallError.invalidResponse
        }
        if let currentVersion = record.version, !UserScriptUpdateLoader.isNewer(version, than: currentVersion) {
            return nil
        }
        keepPreview = true
        return update
    }

    private func edgeUpdate(for package: WebExtensionRemotePackage, installedVersion: String?) async throws -> EdgeExtensionUpdateManifest.Package? {
        guard let identifier = package.identifier,
              var endpoint = URLComponents(url: package.downloadURL, resolvingAgainstBaseURL: false) else {
            throw WebExtensionStoreInstallError.invalidResponse
        }
        let version = installedVersion.flatMap {
            $0.range(of: #"^\d+(\.\d+){0,3}$"#, options: .regularExpression) == nil ? nil : $0
        } ?? "0.0.0.0"
        endpoint.queryItems = [
            URLQueryItem(name: "response", value: "updatecheck"),
            URLQueryItem(name: "x", value: "id=\(identifier)&v=\(version)&installsource=ondemand&uc")
        ]
        guard let url = endpoint.url else { throw WebExtensionStoreInstallError.invalidResponse }
        let session = makeSession(for: .direct)
        defer { session.finishTasksAndInvalidate() }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == url.host else { throw WebExtensionStoreInstallError.invalidResponse }
        var metadata = Data()
        for try await byte in bytes {
            guard metadata.count < 64 * 1_024 else { throw WebExtensionStoreInstallError.invalidResponse }
            metadata.append(byte)
        }
        return try EdgeExtensionUpdateManifest.read(metadata, identifier: identifier)
    }

    private func makeSession(for store: WebExtensionRemotePackage.Store, requestTimeout: TimeInterval = 60,
                             resourceTimeout: TimeInterval = 180) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        return URLSession(
            configuration: configuration,
            delegate: WebExtensionStoreSessionDelegate(store: store),
            delegateQueue: nil
        )
    }

    func install(from rawValue: String, allowPrivateBrowsing: Bool = true) async throws -> WebExtensionRecord {
        let preview = try await preview(from: rawValue)
        defer { BrowserExtensionService.shared.discardWebExtensionPreview(preview) }
        try Task.checkCancellation()
        var access = preview.reviewAccess
        if preview.replacingID == nil { access.privateBrowsingAllowed = allowPrivateBrowsing && preview.supportsPrivateBrowsing }
        return try await BrowserExtensionService.shared.installWebExtension(preview, access: access)
    }

    func preview(from rawValue: String, replacing id: UUID? = nil,
                 service: BrowserExtensionService? = nil, automatic: Bool = false) async throws -> WebExtensionInstallPreview {
        try await preview(from: rawValue, replacing: id, service: service ?? .shared, edge: nil, automatic: automatic)
    }

    private func preview(from rawValue: String, replacing id: UUID?, service: BrowserExtensionService,
                         edge: EdgeExtensionUpdateManifest.Package?, automatic: Bool = false) async throws -> WebExtensionInstallPreview {
        let package = try WebExtensionStoreLinkResolver.resolve(rawValue)
        var download = package
        if let edge {
            download = WebExtensionRemotePackage(store: .edge, downloadURL: edge.url, fileExtension: package.fileExtension,
                                                 identifier: package.identifier)
        }
        let localURL = try await downloadPackage(download, automatic: automatic)
        defer { try? FileManager.default.removeItem(at: localURL) }
        if let edge {
            // Edge may deliver via HTTP. Authenticate the bytes using the hash from Microsoft's HTTPS update endpoint.
            let hash = try await Task.detached(priority: .utility) {
                let contents = try Data(contentsOf: localURL, options: .mappedIfSafe)
                return SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined()
            }.value
            guard hash == edge.sha256 else { throw WebExtensionStoreInstallError.invalidResponse }
        }
        try Task.checkCancellation()
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let source: URL
        if value.range(of: #"^[a-p]{32}$"#, options: .regularExpression) != nil {
            source = URL(string: "https://chromewebstore.google.com/detail/" + value)!
        } else { source = URL(string: value) ?? package.downloadURL }
        return try await service.previewWebExtension(from: localURL, sourceURL: source, replacing: id,
                                                     verifiedStoreIdentifier: package.identifier)
    }

    func downloadPackage(from rawValue: String) async throws -> URL {
        let package = try WebExtensionStoreLinkResolver.resolve(rawValue)
        return try await downloadPackage(package)
    }

    /// All caller-supplied links pass the HTTPS resolver above. This separated
    /// transport also covers the store's approved CDN redirects.
    func downloadPackage(_ package: WebExtensionRemotePackage, automatic: Bool = false) async throws -> URL {
        try await downloadPackage(package, requestTimeout: automatic ? 12 : 60, resourceTimeout: automatic ? 35 : 180)
    }

    // Share one deadline across the store lookup, Chrome compatibility fallback and
    // a single reconnect. Never replay a direct link or re-download a partial package.
    private func transfer(_ package: WebExtensionRemotePackage, requestTimeout: TimeInterval,
                          resourceTimeout: TimeInterval) async throws -> (URL, URLResponse) {
        var request = URLRequest(url: package.downloadURL)
        request.setValue(AppConstants.desktopWebViewUserAgent, forHTTPHeaderField: "User-Agent")
        let deadline = ProcessInfo.processInfo.systemUptime + resourceTimeout
        var compatibilityURL = package.chromeCompatibilityRetryURL
        var mayReconnect = package.store != .direct
        while true {
            try Task.checkCancellation()
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw URLError(.timedOut) }
            let session = makeSession(for: package.store, requestTimeout: min(requestTimeout, remaining),
                                      resourceTimeout: remaining)
            defer { session.finishTasksAndInvalidate() }
            do {
                let result = try await session.download(for: request)
                guard (result.1 as? HTTPURLResponse)?.statusCode == 204,
                      let retryURL = compatibilityURL else { return result }
                try? FileManager.default.removeItem(at: result.0)
                compatibilityURL = nil
                request.url = retryURL
            } catch {
                try Task.checkCancellation()
                let delegate = session.delegate as? WebExtensionStoreSessionDelegate
                if delegate?.exceededSizeLimit == true { throw WebExtensionStoreInstallError.packageTooLarge }
                let code = (error as? URLError)?.code
                if code == .appTransportSecurityRequiresSecureConnection {
                    throw WebExtensionStoreInstallError.insecureRedirect
                }
                guard mayReconnect, code == .timedOut || code == .networkConnectionLost,
                      delegate?.hasReceivedBytes == false,
                      deadline - ProcessInfo.processInfo.systemUptime > 1 else { throw error }
                mayReconnect = false
                BrowserStartupTrace.mark("extension_store_reconnect")
                try await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    func downloadPackage(_ package: WebExtensionRemotePackage, requestTimeout: TimeInterval,
                         resourceTimeout: TimeInterval) async throws -> URL {
        do {
            BrowserStartupTrace.mark("extension_store_download_start")
            let (temporaryDownload, response) = try await transfer(package, requestTimeout: requestTimeout,
                                                                  resourceTimeout: resourceTimeout)
            defer { try? FileManager.default.removeItem(at: temporaryDownload) }
            if let status = (response as? HTTPURLResponse)?.statusCode, [404, 410].contains(status) {
                throw WebExtensionStoreInstallError.unavailable
            }
            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                throw WebExtensionStoreInstallError.invalidResponse
            }
            if response.expectedContentLength > Self.maximumPackageSize {
                throw WebExtensionStoreInstallError.packageTooLarge
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: temporaryDownload.path)
            let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard fileSize > 0 else { throw WebExtensionStoreInstallError.invalidResponse }
            guard fileSize <= Self.maximumPackageSize else {
                throw WebExtensionStoreInstallError.packageTooLarge
            }

            let localURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("SouloExtension-\(UUID().uuidString)")
                .appendingPathExtension(package.fileExtension)
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: temporaryDownload, to: localURL)
            return localURL
        } catch {
            BrowserStartupTrace.mark("extension_store_download_error", detail: "\((error as NSError).domain):\((error as NSError).code)")
            AppDiagnostics.report(error, kind: .install, stage: "download", store: package.identifier)
            throw error
        }
    }
}

extension WebExtensionRemotePackage {
    /// Keep the original store request stable for records with a saved package identity.
    var chromeCompatibilityRetryURL: URL? {
        guard store == .chrome, identifier != nil,
              var components = URLComponents(url: downloadURL, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == "clients2.google.com",
              components.path == "/service/update2/crx",
              let version = components.queryItems?.first(where: { $0.name == "prodversion" })?.value,
              let retryVersion = WebExtensionStoreLinkResolver.chromeProductVersions.first(where: { $0 != version })
        else { return nil }
        components.queryItems = components.queryItems?.map { item in
            item.name == "prodversion" ? URLQueryItem(name: item.name, value: retryVersion) : item
        }
        return components.url
    }
}
