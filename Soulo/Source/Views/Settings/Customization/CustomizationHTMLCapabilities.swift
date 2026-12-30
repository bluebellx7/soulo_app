import CoreLocation
import Foundation

/// Native HTTPS fetch bridge for custom HTML Home / New Tab pages.
/// Supports standard HTTPS methods (GET/HEAD/POST/PUT/PATCH/DELETE), headers, and bodies without CORS `Origin: null`
/// failures, while isolating Soulo's browser cookies, blocking private-LAN SSRF, and preventing private bookmark/history leaks.
enum CustomizationHTMLFetchService {
    struct FetchRequest: Codable, Sendable {
        let id: String
        let url: String
        let method: String?
        let headers: [String: String]?
        let body: String?
    }

    struct FetchReply: Codable, Equatable, Sendable {
        let id: String
        let ok: Bool
        let status: Int
        let statusText: String
        let url: String
        let contentType: String
        let headers: [String: String]
        let body: String
        let isBase64: Bool
        let error: String?

        init(id: String, ok: Bool, status: Int, statusText: String, url: String,
             contentType: String, headers: [String: String] = [:], body: String,
             isBase64: Bool = false, error: String?) {
            self.id = id
            self.ok = ok
            self.status = status
            self.statusText = statusText
            self.url = url
            self.contentType = contentType
            self.headers = headers
            self.body = body
            self.isBase64 = isBase64
            self.error = error
        }
    }

    static let maxRequestBodyBytes = 256 * 1024
    static let maxResponseBytes = 2 * 1024 * 1024
    static let maxRedirects = 5
    static let allowedMethods: Set<String> = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"]
    private static let blockedHeaderPrefixes = ["proxy-", "sec-"]
    private static let blockedHeaders: Set<String> = [
        "host", "cookie", "set-cookie", "origin", "referer", "content-length", "connection",
        "transfer-encoding", "upgrade", "te", "keep-alive"
    ]

    static func validateURL(_ raw: String, dataAccessed: Bool = false, privateData: CustomizationHTMLData = .init(),
                            body: String? = nil, headers: [String: String]? = nil) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        guard isPublicHost(host) else { return nil }
        if dataAccessed {
            let payload = buildInspectionText(url: url, body: body, headers: headers)
            if containsPrivateLeak(in: payload, privateData: privateData) {
                return nil
            }
        }
        return url
    }

    private static func buildInspectionText(url: URL, body: String?, headers: [String: String]?) -> String {
        var parts: [String] = [url.path, url.query ?? ""]
        if let body, !body.isEmpty { parts.append(body) }
        if let headers { parts.append(contentsOf: headers.values) }
        let joined = parts.joined(separator: "\n")
        let decoded = joined.removingPercentEncoding ?? joined
        return (joined + "\n" + decoded).lowercased()
    }

    private static func containsPrivateLeak(in text: String, privateData: CustomizationHTMLData) -> Bool {
        for term in privateData.recentSearches where term.count >= 2 {
            if text.contains(term.lowercased()) { return true }
        }
        for fav in privateData.bookmarks + privateData.quickLinks {
            if let favHost = URL(string: fav.url)?.host?.lowercased(), favHost.count >= 4, text.contains(favHost) {
                return true
            }
        }
        return false
    }

    static func isPublicHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if host.isEmpty || host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || host.hasSuffix(".internal") || host.hasSuffix(".home.arpa") {
            return false
        }
        // IPv4 literal check
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        if octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) {
            let (a, b) = (octets[0], octets[1])
            if a == 0 || a == 10 || a == 127 { return false }
            if a == 169 && b == 254 { return false }
            if a == 172 && (16...31).contains(b) { return false }
            if a == 192 && b == 168 { return false }
            if a == 100 && (64...127).contains(b) { return false }
            if a >= 224 { return false }
            return true
        }
        // IPv6 literal check (block loopback, link-local, unique-local, unspecified)
        if host.contains(":") {
            if host == "::1" || host == "::" || host.hasPrefix("fe8") || host.hasPrefix("fe9")
                || host.hasPrefix("fea") || host.hasPrefix("feb")
                || host.hasPrefix("fc") || host.hasPrefix("fd")
                || host.hasPrefix("::ffff:") {
                return false
            }
            return true
        }
        return host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".")
    }

    static func performGET(id: String, urlString: String, dataAccessed: Bool, privateData: CustomizationHTMLData) async -> FetchReply {
        await perform(
            FetchRequest(id: id, url: urlString, method: "GET", headers: nil, body: nil),
            dataAccessed: dataAccessed, privateData: privateData
        )
    }

    static func perform(_ req: FetchRequest, dataAccessed: Bool, privateData: CustomizationHTMLData) async -> FetchReply {
        let method = (req.method ?? "GET").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard allowedMethods.contains(method) else {
            return FetchReply(id: req.id, ok: false, status: 0, statusText: "", url: req.url,
                              contentType: "", body: "", error: "Unsupported HTTP method")
        }
        if let body = req.body, body.utf8.count > maxRequestBodyBytes {
            return FetchReply(id: req.id, ok: false, status: 0, statusText: "", url: req.url,
                              contentType: "", body: "", error: "Request body too large")
        }
        guard let url = validateURL(req.url, dataAccessed: dataAccessed, privateData: privateData,
                                    body: req.body, headers: req.headers) else {
            return FetchReply(id: req.id, ok: false, status: 0, statusText: "", url: req.url,
                              contentType: "", body: "", error: "Blocked by Soulo fetch policy")
        }

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let delegate = SafeRedirectDelegate(dataAccessed: dataAccessed, privateData: privateData)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json, text/plain;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue(AppConstants.appUserAgent, forHTTPHeaderField: "User-Agent")
        if let headers = req.headers {
            for (rawKey, rawValue) in headers.prefix(24) {
                let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = key.lowercased()
                guard !key.isEmpty, key.utf8.count <= 64, rawValue.utf8.count <= 2048,
                      !blockedHeaders.contains(lower),
                      !blockedHeaderPrefixes.contains(where: { lower.hasPrefix($0) }),
                      !key.contains("\r"), !key.contains("\n"),
                      !rawValue.contains("\r"), !rawValue.contains("\n") else { continue }
                request.setValue(rawValue, forHTTPHeaderField: key)
            }
        }
        if let body = req.body, method != "GET", method != "HEAD" {
            request.httpBody = Data(body.utf8)
        }

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                return FetchReply(id: req.id, ok: false, status: 0, statusText: "", url: url.absoluteString,
                                  contentType: "", body: "", error: "Invalid HTTP response")
            }
            if http.expectedContentLength > Int64(maxResponseBytes) {
                return FetchReply(id: req.id, ok: false, status: 0, statusText: "", url: http.url?.absoluteString ?? url.absoluteString,
                                  contentType: "", body: "", error: "Response too large")
            }
            var data = Data()
            data.reserveCapacity(min(32_768, max(0, Int(http.expectedContentLength))))
            for try await byte in bytes {
                if data.count >= maxResponseBytes {
                    return FetchReply(id: req.id, ok: false, status: 0, statusText: "", url: http.url?.absoluteString ?? url.absoluteString,
                                      contentType: "", body: "", error: "Response too large")
                }
                data.append(byte)
            }
            let status = http.statusCode
            let statusText = HTTPURLResponse.localizedString(forStatusCode: status)
            var responseHeaders: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                let key = String(describing: k).lowercased()
                if key == "set-cookie" { continue }
                responseHeaders[key] = String(describing: v)
            }
            let contentType = responseHeaders["content-type"] ?? "text/plain"
            if let text = String(data: data, encoding: .utf8) {
                return FetchReply(
                    id: req.id,
                    ok: (200...299).contains(status),
                    status: status,
                    statusText: statusText,
                    url: http.url?.absoluteString ?? url.absoluteString,
                    contentType: contentType,
                    headers: responseHeaders,
                    body: text,
                    isBase64: false,
                    error: nil
                )
            }
            return FetchReply(
                id: req.id,
                ok: (200...299).contains(status),
                status: status,
                statusText: statusText,
                url: http.url?.absoluteString ?? url.absoluteString,
                contentType: contentType,
                headers: responseHeaders,
                body: data.base64EncodedString(),
                isBase64: true,
                error: nil
            )
        } catch {
            return FetchReply(id: req.id, ok: false, status: 0, statusText: "", url: url.absoluteString,
                              contentType: "", body: "", error: error.localizedDescription)
        }
    }

    private final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let dataAccessed: Bool
        let privateData: CustomizationHTMLData
        private var redirectCount = 0

        init(dataAccessed: Bool, privateData: CustomizationHTMLData) {
            self.dataAccessed = dataAccessed
            self.privateData = privateData
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            redirectCount += 1
            guard redirectCount <= CustomizationHTMLFetchService.maxRedirects,
                  let target = request.url?.absoluteString,
                  CustomizationHTMLFetchService.validateURL(target, dataAccessed: dataAccessed, privateData: privateData) != nil else {
                completionHandler(nil)
                return
            }
            var sanitized = URLRequest(url: request.url!)
            sanitized.httpMethod = request.httpMethod ?? "GET"
            sanitized.cachePolicy = .reloadIgnoringLocalCacheData
            completionHandler(sanitized)
        }
    }
}

/// Coarse city-level CoreLocation provider backing `navigator.geolocation.getCurrentPosition()` in custom HTML pages.
/// Instantiated lazily only when a custom page actually requests location.
@MainActor
final class CustomizationLocationService: NSObject, CLLocationManagerDelegate {
    struct PositionReply: Codable, Sendable {
        let id: String
        let ok: Bool
        let latitude: Double?
        let longitude: Double?
        let accuracy: Double?
        let timestamp: Double?
        let errorCode: Int?
        let errorMessage: String?
    }

    static let shared = CustomizationLocationService()

    private lazy var manager: CLLocationManager = {
        let m = CLLocationManager()
        m.desiredAccuracy = kCLLocationAccuracyKilometer
        m.delegate = self
        return m
    }()

    private var cachedLocation: CLLocation?
    private var pending: [(id: String, continuation: CheckedContinuation<PositionReply, Never>, timeoutTask: Task<Void, Never>)] = []
    private var requestingLocation = false

    func currentPosition(id: String, timeoutMs: Int, maximumAgeMs: Int) async -> PositionReply {
        let maxAge = max(0, min(Double(maximumAgeMs) / 1000.0, 3600))
        if let cached = cachedLocation, Date().timeIntervalSince(cached.timestamp) <= max(60, maxAge) {
            return Self.successReply(id: id, location: cached)
        }

        let status = manager.authorizationStatus
        switch status {
        case .denied, .restricted:
            return Self.errorReply(id: id, code: 1, message: "Permission denied")
        case .notDetermined, .authorizedWhenInUse, .authorizedAlways:
            break
        @unknown default:
            return Self.errorReply(id: id, code: 2, message: "Location unavailable")
        }

        let clampedTimeoutSec = max(3.0, min(Double(timeoutMs) / 1000.0, 12.0))
        return await withCheckedContinuation { continuation in
            let timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(clampedTimeoutSec))
                guard !Task.isCancelled, let self else { return }
                self.finishSingle(id: id, reply: Self.errorReply(id: id, code: 3, message: "Location request timed out"))
            }
            pending.append((id: id, continuation: continuation, timeoutTask: timeoutTask))
            if status == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else if !requestingLocation {
                requestingLocation = true
                manager.requestLocation()
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self, !self.pending.isEmpty else { return }
            switch status {
            case .authorizedWhenInUse, .authorizedAlways:
                if !self.requestingLocation {
                    self.requestingLocation = true
                    self.manager.requestLocation()
                }
            case .denied, .restricted:
                self.finishAll { Self.errorReply(id: $0, code: 1, message: "Permission denied") }
            case .notDetermined:
                break
            @unknown default:
                self.finishAll { Self.errorReply(id: $0, code: 2, message: "Location unavailable") }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.requestingLocation = false
            self.cachedLocation = latest
            self.finishAll { Self.successReply(id: $0, location: latest) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.requestingLocation = false
            self.finishAll { Self.errorReply(id: $0, code: 2, message: message) }
        }
    }

    private func finishSingle(id: String, reply: PositionReply) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let item = pending.remove(at: index)
        item.timeoutTask.cancel()
        item.continuation.resume(returning: reply)
        if pending.isEmpty { requestingLocation = false }
    }

    private func finishAll(_ makeReply: (String) -> PositionReply) {
        let items = pending
        pending.removeAll()
        for item in items {
            item.timeoutTask.cancel()
            item.continuation.resume(returning: makeReply(item.id))
        }
    }

    private static func successReply(id: String, location: CLLocation) -> PositionReply {
        PositionReply(
            id: id,
            ok: true,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            timestamp: location.timestamp.timeIntervalSince1970 * 1000,
            errorCode: nil,
            errorMessage: nil
        )
    }

    private static func errorReply(id: String, code: Int, message: String) -> PositionReply {
        PositionReply(
            id: id,
            ok: false,
            latitude: nil,
            longitude: nil,
            accuracy: nil,
            timestamp: nil,
            errorCode: code,
            errorMessage: message
        )
    }
}

/// Data and presentation for search controls that share the template's DOM.
enum CustomizationHTMLSearch {
    struct Option: Codable, Equatable {
        let id: String
        let title: String
        let icon: String?
    }

    struct Controls: Codable, Equatable {
        let scopeID: String
        let scopes: [Option]
        let platforms: [Option]
        let labels: [String: String]
        let isPrivate: Bool
    }

    static func scope(id: String) -> SearchGroupScope? {
        if id.hasPrefix("region:"), let region = PlatformRegion(rawValue: String(id.dropFirst(7))) {
            return .region(region)
        }
        if id.hasPrefix("group:"), let uuid = UUID(uuidString: String(id.dropFirst(6))) {
            return .custom(uuid)
        }
        return nil
    }

    @MainActor static func platforms(for scope: SearchGroupScope) -> [SearchPlatform] {
        let store = PlatformDataStore.shared
        switch scope {
        case .region(let region): return store.visiblePlatforms(for: region)
        case .custom(let id):
            return store.customGroups.first(where: { $0.id == id }).map(store.visiblePlatforms(forGroup:)) ?? []
        }
    }

    @MainActor static func controls(for selected: SearchGroupScope, isPrivate: Bool) -> Controls {
        let store = PlatformDataStore.shared
        let language = LanguageManager.shared
        let regions = PlatformRegion.sortedCases(preferring: selected.region).map { region in
            Option(id: SearchGroupScope.region(region).id, title: store.regionDisplayName(for: region), icon: nil)
        }
        let groups = store.customGroups.map { group in
            Option(id: SearchGroupScope.custom(group.id).id, title: group.name, icon: nil)
        }
        let scopes = regions + groups
        let active = scopes.contains(where: { $0.id == selected.id }) ? selected : .region(.international)
        let items = platforms(for: active).map { platform in
            Option(id: platform.id.uuidString, title: language.localizedString(platform.name),
                   icon: CustomizationHTMLAssets.imageNames.contains(platform.iconName) ? platform.iconName : nil)
        }
        return Controls(scopeID: active.id, scopes: scopes, platforms: items, labels: [
            "platforms": HomeToolbarAction.platforms.title,
            "manage": language.localizedString("platform_management"),
            "settings": HomeToolbarAction.settings.title,
            "scan": ToolText.text("scan_qr"),
            "private": language.localizedString(isPrivate ? "privacy_exit_incognito" : "privacy_enter_incognito"),
            "empty": language.localizedString("no_platforms_in_group"),
            "done": language.localizedString("done")
        ], isPrivate: isPrivate)
    }

    static let script = #"""
    (function mount() {
      const form = document.querySelector('form[data-soulo-search-controls]');
      const input = form?.querySelector('input[type="search"]');
      const leading = form?.querySelector('[data-soulo-search-menu]');
      const bridge = window.Soulo;
      if (!input || !leading || !bridge) return;
      if (!bridge.getContext()?.searchControls) {
        document.addEventListener('soulo:contextchange', mount, { once: true });
        return;
      }

      const style = document.createElement('style');
      style.textContent = `
        #soulo-inline-search {
          color: #18181c; background: rgba(249,249,252,.96); border: 1px solid #dcdde2;
          position: fixed; inset: auto; display: block; z-index: 2147483600; margin: 0; padding: 5px;
          border-radius: 18px; box-shadow: 0 10px 32px rgba(0,0,0,.20);
          box-sizing: border-box; overflow: auto; overscroll-behavior: contain;
          text-align: start; font: 15px/1.35 -apple-system, system-ui, sans-serif;
          -webkit-backdrop-filter: blur(20px); backdrop-filter: blur(20px);
        }
        #soulo-inline-search[hidden] { display: none !important; }
        #soulo-inline-search[data-mode="menu"] { display: flex; flex-direction: column; overflow: hidden; }
        #soulo-inline-search[data-mode="menu"] > :not(.sl-scopes) { flex: none; }
        #soulo-inline-search .sl-scopes { min-height: 0; overflow: hidden auto; overscroll-behavior: contain; }
        #soulo-inline-search button {
          box-sizing: border-box; width: auto; height: auto; cursor: pointer; font: inherit; color: inherit;
          background: transparent; border: 0; padding: 0; margin: 0; min-width: 0; box-shadow: none;
        }
        #soulo-inline-search button:focus-visible { outline: none; box-shadow: inset 0 0 0 2px #2274d4; }
        #soulo-inline-search button:active { background: #78788020; transform: none; }
        #soulo-inline-search img { display: block; object-fit: contain; filter: none; flex: none; }
        #soulo-inline-search .sl-row {
          width: 100%; display: flex; align-items: center; gap: 9px; padding: 0 11px;
          min-height: 44px; border-radius: 10px; text-align: start;
        }
        #soulo-inline-search .sl-row img, #soulo-inline-search .sl-head img { width: 18px; height: 18px; }
        #soulo-inline-search .sl-scope { padding-inline-start: 38px; position: relative; }
        #soulo-inline-search .sl-scope[aria-current] { color: #1267c8; font-weight: 600; }
        #soulo-inline-search .sl-scope img { position: absolute; inset-inline-start: 10px; }
        #soulo-inline-search .sl-divider { border-top: 1px solid #72727d2c; margin: 3px 7px; }
        #soulo-inline-search .sl-head { display: flex; align-items: center; gap: 2px; padding-inline: 4px; }
        #soulo-inline-search .sl-head button { min-height: 44px; min-width: 42px; display: grid; place-items: center; border-radius: 10px; }
        #soulo-inline-search .sl-head .sl-group { flex: 1; display: flex; gap: 6px; font-weight: 650; padding-inline: 8px; }
        #soulo-inline-search .sl-group img { width: 12px; height: 12px; opacity: .65; }
        #soulo-inline-search .sl-label { overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
        #soulo-inline-search .sl-grid { display: grid; grid-template-columns: repeat(auto-fill,minmax(57px,1fr)); gap: 4px; padding: 2px 3px 3px; }
        #soulo-inline-search .sl-platform { min-height: 65px; border-radius: 11px; padding: 6px 3px; display: grid; justify-items: center; align-content: start; gap: 5px; }
        #soulo-inline-search .sl-platform .sl-label { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; white-space: normal; max-width: 100%; font-size: 11px; line-height: 1.2; overflow-wrap: anywhere; }
        #soulo-inline-search .sl-icon {
          display: grid; place-items: center; width: 30px; height: 30px; border-radius: 8px;
          background: #72727d19; font-weight: 650;
        }
        #soulo-inline-search .sl-icon img { width: 25px; height: 25px; }
        #soulo-inline-search .sl-empty { color: #64666f; padding: 10px; text-align: center; }
        @media(prefers-color-scheme:dark) {
          #soulo-inline-search { color: #f4f4f7; background: rgba(33,34,39,.96); border-color: #45464e; }
          #soulo-inline-search .sl-row img, #soulo-inline-search .sl-head img { filter: invert(1); }
          #soulo-inline-search .sl-scope[aria-current] { color: #8fc5ff; }
          #soulo-inline-search .sl-empty { color: #b2b3bc; }
        }
      `;
      document.head.append(style);
      const panel = document.createElement('div');
      panel.id = 'soulo-inline-search';
      panel.hidden = true;
      panel.setAttribute('role', 'group');
      panel.setAttribute('aria-hidden', 'true');
      leading.setAttribute('aria-controls', panel.id);
      leading.setAttribute('aria-expanded', 'false');
      // Keep the search panel interactive inside a template's modal dialog.
      (form.closest('dialog') || document.body).append(panel);
      const topLayer = typeof panel.showPopover === 'function';
      if (topLayer) panel.setAttribute('popover', 'manual');

      let mode = '';
      let composing = false;
      let dismissed = '';
      let closeToGrid = false;
      let layoutFrame = 0;
      let pendingScope = '';
      const viewport = window.visualViewport;
      const controls = () => bridge.getContext().searchControls;
      const isAddress = value => !/\s/u.test(value) && (/^https?:\/\//i.test(value) ||
        /^(?:localhost|(?:[\p{L}\d-]+\.)+[\p{L}-]{2,}|(?:\d{1,3}\.){3}\d{1,3}|\[[\da-f:]+\])(?::\d+)?(?:[/?#].*)?$/iu.test(value));
      const text = () => input.value.trim();
      const canOfferPlatforms = () => !composing && text() && text() !== dismissed && !isAddress(text());
      const symbol = name => {
        const image = document.createElement('img');
        image.alt = '';
        image.src = bridge.icon(name);
        return image;
      };
      const label = value => {
        const span = document.createElement('span');
        span.className = 'sl-label';
        span.textContent = value;
        return span;
      };
      const button = (title, action, className) => {
        const item = document.createElement('button');
        item.type = 'button';
        item.className = className || '';
        item.setAttribute('aria-label', title);
        item.addEventListener('click', action);
        return item;
      };
      const close = () => {
        mode = '';
        closeToGrid = false;
        panel.hidden = true;
        panel.setAttribute('aria-hidden', 'true');
        if (topLayer && panel.matches(':popover-open')) panel.hidePopover();
        leading.setAttribute('aria-expanded', 'false');
      };
      const layout = () => {
        layoutFrame = 0;
        if (!mode) return;
        const rect = form.getBoundingClientRect();
        const top = viewport?.offsetTop ?? 0;
        const left = viewport?.offsetLeft ?? 0;
        const right = left + (viewport?.width ?? innerWidth);
        const bottom = top + (viewport?.height ?? innerHeight);
        if (rect.bottom <= top || rect.top >= bottom || !rect.width) { close(); return; }
        const width = Math.max(0, Math.min(rect.width, mode === 'menu' ? 248 : 520, right - left - 16));
        panel.style.width = width + 'px';
        panel.style.left = Math.min(right - width - 8, Math.max(left + 8, rect.left)) + 'px';
        const below = bottom - rect.bottom - 16;
        const above = rect.top - top - 16;
        const scopes = panel.querySelector('.sl-scopes');
        const fixed = scopes
          ? Array.from(panel.children).filter(node => node !== scopes).reduce((height, node) => {
              const style = getComputedStyle(node);
              return height + node.offsetHeight + parseFloat(style.marginTop) + parseFloat(style.marginBottom);
            }, 12)
          : 0;
        const minimum = fixed + 44;
        const opensAbove = below < Math.max(minimum, 204) && above > below;
        const limit = Math.max(0, Math.min(opensAbove ? above : below, mode === 'menu' ? 380 : 280));
        if (limit < minimum) { panel.style.visibility = 'hidden'; return; }
        panel.style.visibility = 'visible';
        panel.style.maxHeight = limit + 'px';
        panel.style.top = (opensAbove ? rect.top - panel.offsetHeight - 8 : rect.bottom + 8) + 'px';
      };
      const schedule = () => {
        if (mode && !layoutFrame) layoutFrame = requestAnimationFrame(layout);
      };
      const divider = () => {
        const line = document.createElement('div');
        line.className = 'sl-divider';
        panel.append(line);
      };
      const perform = action => {
        close();
        input.blur();
        bridge.perform(action);
      };
      const row = (title, image, action) => {
        const item = button(title, action, 'sl-row');
        item.append(symbol(image), label(title));
        panel.append(item);
      };
      const fill = () => {
        if (!mode) return;
        const state = controls();
        if (!state) { close(); return; }
        const {labels, scopes, scopeID, platforms} = state;
        const current = scopes.find(value => value.id === scopeID);
        const previousScopeOffset = panel.querySelector('.sl-scopes')?.scrollTop;
        panel.dataset.mode = mode;
        leading.setAttribute('aria-expanded', String(mode === 'menu'));
        panel.setAttribute('aria-label', labels.platforms);
        panel.replaceChildren();
        if (mode === 'menu') {
          row(labels.private, state.isPrivate ? 'eye' : 'eye.slash', () => perform('privateBrowsing'));
          row(labels.scan, 'qrcode.viewfinder', () => perform('scanner'));
          const hasSettings = Array.from(document.querySelectorAll('[data-soulo-action="settings"]')).some(node =>
            !node.closest('[hidden],[data-soulo-layout-hidden]'));
          if (!hasSettings) {
            row(labels.settings, 'gearshape', () => perform('settings'));
          }
          divider();
          const scopeList = document.createElement('div');
          scopeList.className = 'sl-scopes';
          for (const scope of scopes) {
            const item = button(scope.title, () => {
              let returnToGrid = closeToGrid || (document.activeElement === input && canOfferPlatforms());
              close();
              if (returnToGrid) mode = 'platforms';
              if (scope.id !== scopeID) {
                pendingScope = scope.id;
                bridge.selectSearchScope(scope.id);
              }
              if (mode) fill();
            }, 'sl-row sl-scope');
            if (scope.id === scopeID) {
              item.setAttribute('aria-current', 'true');
              item.append(symbol('checkmark'));
            }
            item.append(label(scope.title));
            scopeList.append(item);
          }
          panel.append(scopeList);
          divider();
          row(labels.manage, 'slider.horizontal.3', () => perform('platforms'));
        } else {
          const header = document.createElement('div');
          header.className = 'sl-head';
          const groupTitle = scopes.find(value => value.id === pendingScope)?.title ?? current?.title ?? labels.platforms;
          const group = button(groupTitle, () => { mode = 'menu'; closeToGrid = true; fill(); }, 'sl-group');
          group.append(label(groupTitle), symbol('chevron.down'));
          const manage = button(labels.manage, () => perform('platforms'));
          manage.append(symbol('slider.horizontal.3'));
          const done = button(labels.done, () => { dismissed = text(); close(); });
          done.append(symbol('xmark'));
          header.append(group, manage, done);
          panel.append(header);
          const grid = document.createElement('div');
          grid.className = 'sl-grid';
          if (!pendingScope) for (const platform of platforms) {
            const item = button(platform.title, () => {
              const query = text();
              if (!query || composing || isAddress(query)) return;
              close();
              input.blur();
              bridge.searchOnPlatform(query, platform.id);
            }, 'sl-platform');
            const icon = document.createElement('span');
            icon.className = 'sl-icon';
            icon.setAttribute('aria-hidden', 'true');
            icon.textContent = Array.from(platform.title)[0]?.toLocaleUpperCase() ?? '';
            if (platform.icon) {
              const image = document.createElement('img');
              image.alt = '';
              image.onload = () => icon.replaceChildren(image);
              image.src = bridge.image(platform.icon);
            }
            item.append(icon, label(platform.title));
            grid.append(item);
          }
          if (!pendingScope && !platforms.length) {
            const empty = label(labels.empty);
            empty.classList.add('sl-empty');
            panel.append(empty);
          } else panel.append(grid);
        }
        panel.hidden = false;
        panel.removeAttribute('aria-hidden');
        if (topLayer && !panel.matches(':popover-open')) panel.showPopover();
        panel.scrollTop = 0;
        layout();
        const scopeList = panel.querySelector('.sl-scopes');
        const selected = scopeList?.querySelector('[aria-current]');
        if (scopeList) scopeList.scrollTop = previousScopeOffset ?? Math.max(0, (selected?.offsetTop ?? 0) - scopeList.offsetTop);
      };
      const refresh = () => {
        if (!canOfferPlatforms()) { if (mode === 'platforms') close(); return; }
        if (mode === 'platforms') { schedule(); return; }
        mode = 'platforms';
        closeToGrid = false;
        fill();
      };
      leading.addEventListener('click', event => {
        event.preventDefault();
        event.stopImmediatePropagation();
        if (mode === 'menu') close();
        else { closeToGrid = mode === 'platforms'; mode = 'menu'; fill(); }
      }, true);
      leading.addEventListener('pointerdown', event => event.stopPropagation());
      for (const element of [leading, panel]) {
        element.addEventListener('mousedown', event => { if (document.activeElement === input) event.preventDefault(); });
      }
      panel.addEventListener('pointerdown', event => event.stopPropagation());
      input.addEventListener('focus', refresh);
      input.addEventListener('input', () => { dismissed = ''; refresh(); });
      input.addEventListener('compositionstart', () => { composing = true; close(); });
      input.addEventListener('compositionend', () => { composing = false; refresh(); });
      form.addEventListener('submit', close, true);
      form.closest('dialog')?.addEventListener('close', close);
      document.addEventListener('pointerdown', event => {
        if (!form.contains(event.target) && !panel.contains(event.target)) close();
      }, true);
      document.addEventListener('keydown', event => {
        if (event.key === 'Escape' && mode) { dismissed = text(); close(); }
      });
      document.addEventListener('soulo:contextchange', () => {
        if (controls()?.scopeID === pendingScope) pendingScope = '';
        fill();
      });
      window.addEventListener('scroll', event => {
        if (!(event.target instanceof Node) || !panel.contains(event.target)) schedule();
      }, { capture: true, passive: true });
      window.addEventListener('resize', schedule, { passive: true });
      viewport?.addEventListener('scroll', schedule, { passive: true });
      viewport?.addEventListener('resize', schedule, { passive: true });
    })();
    """#
}
