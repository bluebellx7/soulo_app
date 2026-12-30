import Foundation
import CryptoKit
import MetricKit
import WebKit

// This schema deliberately has no free-form message, stack text, URL, user ID or device ID.
struct SouloDiagnostic: Codable, Sendable {
    enum Kind: String, Codable { case install, runtime, crash }
    let id: UUID
    let kind: Kind
    let stage: String
    let code: String
    let appVersion: String
    let build: String
    let os: String
    let package: String?
    let version: String?
    let image: UUID?
    let offsets: [Int]

    static func numericVersion(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 24,
              value.range(of: #"^[0-9]+(?:\.[0-9]+){0,4}\z"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    static func packageID(_ store: String?, name: String?) -> String? {
        if let store, store.utf8.count == 32, store.allSatisfy({ ("a"..."p").contains(String($0)) && $0.isASCII }) {
            return store
        }
        guard let name, !name.isEmpty else { return nil }
        return "pkg-" + SHA256.hash(data: Data(name.prefix(256).utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    static func scriptCode(_ text: String) -> String {
        let sample = text.prefix(256)
        for code in ["ReferenceError", "SyntaxError", "TypeError", "RangeError", "SecurityError", "NetworkError"] {
            if sample.contains(code) { return code }
        }
        if sample.contains("is not an object") || sample.contains("is not a function") { return "TypeError" }
        return "ScriptError"
    }

    // Userscript bridges pass Error.message followed by an optional stack,
    // often without the TypeError prefix. Keep the stack out of classification.
    static func userScriptCode(_ message: String) -> String {
        let line = message.prefix(256).prefix { !$0.isNewline }
        if line == "Load failed" || line == "TypeError: Load failed" { return "NetworkError" }
        let code = scriptCode(String(line))
        guard code == "TypeError" else { return code }
        if line.contains(" is not a function") { return ExtensionIssue.missingFunction }
        if line.contains(" is not an object") { return ExtensionIssue.missingObject }
        return code
    }

    // Stable app codes in the API's existing extension.* namespace. Keep the
    // labels in ops/site/diagnostics.js in sync. Never send exception text,
    // request data, resource paths or page URLs.
    private enum ExtensionIssue {
        static let unsupportedRuleRegex = "extension.7101"
        static let disconnectedPort = "extension.7102"
        static let promotionFetch = "extension.7103"
        static let startupTimeout = "extension.7104"
        static let persistentBackground = "extension.7105"
        static let userScriptPortDenied = "extension.7106"
        static let persistentNativePort = "extension.7107"
        static let missingFunction = "extension.7108"
        static let missingObject = "extension.7109"
        static let invalidAPICall = "extension.7110"
        static let storeUnavailable = "extension.7111"
        static let missingMessageTab = "extension.7121"
        static let missingFrameTab = "extension.7122"

        // WebKit reports the same rejection as a thrown error, a rejected
        // promise or runtime.lastError. Match only anchored API diagnostics.
        static func invalidCall(in message: String) -> String? {
            var call = message[...]
            for prefix in ["Uncaught (in promise) ", "Promise rejected: ", "Exception thrown: "] where call.hasPrefix(prefix) {
                call = call.dropFirst(prefix.count)
                break
            }
            for prefix in ["Error: ", "TypeError: ", "Unchecked runtime.lastError: "] where call.hasPrefix(prefix) {
                call = call.dropFirst(prefix.count)
            }
            let invalidCall = "Invalid call to "
            guard call.hasPrefix(invalidCall) else { return nil }
            call = call.dropFirst(invalidCall.count)
            for namespace in ["chrome.", "browser."] where call.hasPrefix(namespace) {
                call = call.dropFirst(namespace.count)
                break
            }
            if call.hasPrefix("runtime.connect(). Tab not found.") || call.hasPrefix("runtime.sendMessage(). Tab not found.") {
                return missingMessageTab
            }
            if call.hasPrefix("webNavigation.getFrame(). Tab not found.") || call.hasPrefix("webNavigation.getAllFrames(). Tab not found.") {
                return missingFrameTab
            }
            if (call.hasPrefix("declarativeNetRequest.updateSessionRules().") ||
                call.hasPrefix("declarativeNetRequest.updateDynamicRules().")),
               call.prefix(512).contains("`regexFilter` is not a supported regular expression") {
                return unsupportedRuleRegex
            }
            if call.hasPrefix("port.postMessage(). The port is disconnected.") { return disconnectedPort }
            if call.hasPrefix("runtime.connectNative(). Extension permission required: userScripts.")
                || call.hasPrefix("runtime.sendNativeMessage(). Extension permission required: userScripts.") {
                return userScriptPortDenied
            }
            if call.hasPrefix("runtime.connectNative(). Soulo on iOS does not support persistent native messaging.") {
                return persistentNativePort
            }
            // Never forward method names, arguments, resource paths or URLs.
            call = call.prefix(64)
            guard let dot = call.firstIndex(of: ".") else { return invalidAPICall }
            switch call[..<dot] {
            case "runtime", "port":
                if call.hasPrefix("runtime.sendMessage().") || call.hasPrefix("port.postMessage().") {
                    return "extension.7132"
                }
                return "extension.7112"
            case "tabs", "windows":
                if call.hasPrefix("tabs.sendMessage(). Tab not found.") || call.hasPrefix("tabs.connect(). Tab not found.") {
                    return "extension.7133"
                }
                return "extension.7113"
            case "declarativeNetRequest": return "extension.7114"
            case "scripting", "userScripts": return "extension.7115"
            case "action", "browserAction", "pageAction":
                if let end = call.firstIndex(of: "("), call[end...].hasPrefix("(). Tab not found.") {
                    return "extension.7130"
                }
                return "extension.7116"
            case "menus", "contextMenus":
                let method = call[dot...]
                if method.hasPrefix(".create().") { return "extension.7128" }
                if method.hasPrefix(".update().") || method.hasPrefix(".remove().") || method.hasPrefix(".removeAll().") {
                    return "extension.7129"
                }
                return "extension.7116"
            case "storage":
                // Older builds used 7131 for all three areas. Keep those
                // reports distinct from writes with a known destination.
                for (area, code) in [("local", "extension.7134"), ("sync", "extension.7135"), ("session", "extension.7136")] {
                    let prefix = "storage.\(area)."
                    guard call.hasPrefix(prefix) else { continue }
                    let method = call.dropFirst(prefix.count)
                    if method.hasPrefix("set().") || method.hasPrefix("remove().") || method.hasPrefix("clear().") {
                        return code
                    }
                }
                return "extension.7117"
            case "webRequest", "webNavigation": return "extension.7118"
            case "permissions": return "extension.7120"
            case "cookies": return "extension.7123"
            case "alarms": return "extension.7124"
            case "downloads": return "extension.7125"
            case "sidePanel", "sidebarAction", "offscreen": return "extension.7126"
            case "i18n": return "extension.7127"
            default: return invalidAPICall
            }
        }
    }

    // Error 7 has a different meaning in the manifest and context domains.
    static func contextScriptCode(_ error: NSError) -> String? {
        guard #available(iOS 18.4, *), error.domain == WKWebExtensionContext.Error.errorDomain,
              error.code == 7 else { return nil }
        // A localized description can wrap a more specific API rejection.
        // Only use an anchored WebKit diagnostic from the reason, never a stack line.
        let primary = (error.userInfo[NSLocalizedDescriptionKey] as? String).flatMap(contextMessageCode)
        if primary == nil || primary == "ScriptError",
           let reason = error.userInfo[NSLocalizedFailureReasonErrorKey] as? String,
           let code = ExtensionIssue.invalidCall(in: String(reason.prefix(512).prefix { !$0.isNewline })) {
            return code
        }
        return primary
    }

    private static func contextMessageCode(_ text: String) -> String? {
        let message = String(text.prefix(512).prefix { !$0.isNewline })
        if message.hasPrefix("Error fetching promotions:") { return ExtensionIssue.promotionFetch }
        if let code = ExtensionIssue.invalidCall(in: message) { return code }
        var prefix = message.prefix(256)
        for wrapper in ["Uncaught (in promise) ", "Promise rejected: ", "Exception thrown: "] where prefix.hasPrefix(wrapper) {
            prefix = prefix.dropFirst(wrapper.count)
            break
        }
        if prefix.hasPrefix("TypeError: ") {
            if prefix == "TypeError: Load failed" || prefix.hasPrefix("TypeError: Load failed (") { return "NetworkError" }
            if prefix.contains(" is not a function") { return ExtensionIssue.missingFunction }
            if prefix.contains(" is not an object") {
                if prefix.contains(" is not an object (evaluating 'chrome.") ||
                    prefix.contains(" is not an object (evaluating 'browser.") { return "extension.7119" }
                return ExtensionIssue.missingObject
            }
        }
        let code = scriptCode(message)
        if code != "ScriptError" || message.hasPrefix("Error: ") { return code }
        return nil
    }

    static func failure(_ error: Error, stage: String) -> (String, String)? {
        let underlying = (error as? WebExtensionInstallationFailure)?.underlying ?? error
        let ns = underlying as NSError
        if underlying is CancellationError || (underlying as? URLError)?.code == .cancelled { return nil }
        let phase: String
        switch (error as? WebExtensionInstallationFailure)?.stage {
        case .package: phase = "package"
        case .manifest: phase = "manifest"
        case .context: phase = "context"
        case .background: phase = "background"
        case .save: phase = "save"
        case nil:
            // The same number has different meanings in WebKit's three domains.
            // Preserve the stage on explicitly wrapped installation failures.
            if #available(iOS 18.4, *), stage == "context", ns.domain == WKWebExtension.errorDomain {
                phase = ns.code == WKWebExtension.Error.Code.resourceNotFound.rawValue ? "package" : "manifest"
            } else if #available(iOS 18.4, *), stage == "context",
                      ns.domain == WKWebExtensionContext.Error.errorDomain,
                      ns.code == WKWebExtensionContext.Error.Code.backgroundContentFailedToLoad.rawValue {
                phase = "background"
            } else {
                phase = stage
            }
        }
        if underlying is WebExtensionBackgroundStartupError { return ("background", ExtensionIssue.startupTimeout) }
        if let store = underlying as? WebExtensionStoreInstallError, case .unavailable = store {
            return (phase, ExtensionIssue.storeUnavailable)
        }
        if let failure = underlying as? BrowserExtensionError, case .incompatiblePersistentBackground = failure {
            return ("manifest", ExtensionIssue.persistentBackground)
        }
        if let script = contextScriptCode(ns) { return (phase, script) }
        let category: String
        switch ns.domain {
        case NSURLErrorDomain: category = "network"
        case NSCocoaErrorDomain: category = "cocoa"
        case "WKErrorDomain", "WKWebExtensionErrorDomain", "WKWebExtensionContextErrorDomain": category = "webkit"
        default: category = underlying is BrowserExtensionError ? "extension" :
            underlying is WebExtensionStoreInstallError ? "store" : "other"
        }
        return (phase, category + "." + String(Int32(clamping: ns.code)))
    }

    static func extensionEvent(_ kind: Kind, stage: String, code: String, store: String?, name: String?,
                               version: String?) -> Self {
        let info = Bundle.main.infoDictionary
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return Self(id: UUID(), kind: kind, stage: stage, code: code,
            appVersion: numericVersion(info?["CFBundleShortVersionString"] as? String) ?? "0",
            build: numericVersion(info?["CFBundleVersion"] as? String) ?? "0",
            os: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            package: packageID(store, name: name), version: numericVersion(version), image: nil, offsets: [])
    }

    // SIGKILL alone doesn't distinguish a watchdog timeout from a suspended
    // file lock. Only send codes documented for iOS, never the reason text.
    // https://developer.apple.com/documentation/xcode/sigkill
    static func crashCode(signal: Int32, exception: Int32, terminationReason: String?) -> String {
        let base = "signal.\(signal).\(exception)"
        guard signal == 9, exception == 10 || exception == 0,
              let reason = terminationReason else { return base }
        let text = reason.prefix(512).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // RunningBoard can wrap the code in a termination context. Only
        // inspect the leading fields, never numbers from the explanation.
        let pattern: String
        if text.hasPrefix("<rbsterminatecontext|") {
            pattern = #"^<rbsterminatecontext\|[ \t]*domain:[ \t]*10[ \t]+code:[ \t]*(0x[0-9a-f]{1,16}|[0-9]{1,10})(?=[ \t>])"#
        } else {
            pattern = #"^(?:termination reason:[ \t]*)?(?:(?:namespace\s+)?(?:frontboard|runningboard|springboard)[,\s]+)?(?:code\b[\s:=]*)?(0x[0-9a-f]{1,16}|[0-9]{1,10})(?=$|[\s,;])"#
        }
        guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(
            in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return base }
        let raw = text[range]
        let value = raw.hasPrefix("0x") ? UInt32(raw.dropFirst(2), radix: 16) : UInt32(raw)
        guard let value else { return base }
        switch value {
        case 0x8badf00d, 0xdead10cc, 0x2182bad2, 0x2182bad3, 0x2182bad4, 0xc00010ff, 0xbaddd15c:
            return base + "." + String(value, radix: 16)
        default:
            return base
        }
    }

    // Only send offsets into the Soulo executable. Addresses, symbols, exception
    // descriptions, device metadata and third-party frames never leave the device.
    static func appFrames(_ data: Data) -> (UUID?, [Int]) {
        guard let tree = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stacks = tree["callStacks"] as? [[String: Any]] else { return (nil, []) }
        let stack = stacks.first { $0["threadAttributed"] as? Bool == true } ?? stacks.first
        var pending = stack?["callStackRootFrames"] as? [[String: Any]] ?? []
        var offsets: [Int] = []
        var image: UUID?
        for _ in 0..<256 {
            guard offsets.count < 16, let frame = pending.popLast() else { break }
            if let children = frame["subFrames"] as? [[String: Any]] { pending.append(contentsOf: children.prefix(32)) }
            guard frame["binaryName"] as? String == "Soulo", let value = frame["binaryUUID"] as? String,
                  let uuid = UUID(uuidString: value), image == nil || image == uuid,
                  let offset = frame["offsetIntoBinaryTextSegment"] as? Int, (0...Int(Int32.max)).contains(offset)
            else { continue }
            image = uuid
            offsets.append(offset)
        }
        return (image, offsets)
    }

    var fingerprint: String {
        [kind.rawValue, stage, code, appVersion, build, os, package ?? "", version ?? "",
         image?.uuidString ?? "", offsets.description].joined(separator: "|")
    }
}

/// WebKit publishes the entire issue list on additions and removals, including
/// nonfatal manifest warnings. Keep counts only, never messages or resource paths.
@MainActor
final class ExtensionDiagnosticTracker {
    private struct Key: Hashable {
        let domain: String
        let code: Int
        let script: String?
    }
    private var previous: [Key: Int] = [:]

    init(manifestIssues: [Error]) {
        _ = addedIssues(in: manifestIssues)
    }

    func addedIssues(in issues: [Error]) -> [NSError] {
        var current: [Key: Int] = [:]
        var additions: [NSError] = []
        for issue in issues {
            let error = issue as NSError
            let key = Key(domain: error.domain, code: error.code, script: SouloDiagnostic.contextScriptCode(error))
            current[key, default: 0] += 1
            if current[key] == (previous[key] ?? 0) + 1 { additions.append(error) }
        }
        previous = current
        return additions
    }
}

final class AppDiagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = AppDiagnostics()
    static let preference = "privacy_share_diagnostics"
    static let consentDate = "privacy_share_diagnostics_since"
    static let defaultEnabled = true
    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: preference) as? Bool ?? defaultEnabled
    }
    static var allowed: Bool {
        enabled(in: .standard) && NSClassFromString("XCTestCase") == nil
    }
    @MainActor private var subscribed = false

    @MainActor func refresh() {
        if Self.allowed {
            if !subscribed {
                if UserDefaults.standard.object(forKey: Self.consentDate) == nil {
                    UserDefaults.standard.set(Date(), forKey: Self.consentDate)
                }
                MXMetricManager.shared.add(self)
                subscribed = true
            }
            Task { await DiagnosticsQueue.shared.flush() }
        } else {
            if subscribed { MXMetricManager.shared.remove(self); subscribed = false }
            UserDefaults.standard.removeObject(forKey: Self.consentDate)
            Task { await DiagnosticsQueue.shared.clear() }
        }
    }

    static func report(_ error: Error, kind: SouloDiagnostic.Kind, stage: String, store: String? = nil,
                       name: String? = nil, version: String? = nil) {
        guard allowed, let (phase, code) = SouloDiagnostic.failure(error, stage: stage) else { return }
        enqueue(.extensionEvent(kind, stage: phase, code: code, store: store, name: name, version: version))
    }

    static func enqueue(_ event: SouloDiagnostic) {
        guard allowed else { return }
        Task(priority: .utility) { await DiagnosticsQueue.shared.add(event) }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard Self.allowed, let start = UserDefaults.standard.object(forKey: Self.consentDate) as? Date else { return }
        for payload in payloads where payload.timeStampBegin >= start {
            for crash in payload.crashDiagnostics ?? [] {
                let (uuid, offsets) = SouloDiagnostic.appFrames(crash.callStackTree.jsonRepresentation())
                let os = crash.metaData.osVersion.split { !$0.isNumber && $0 != "." }.first.map(String.init)
                let code = SouloDiagnostic.crashCode(signal: crash.signal?.int32Value ?? 0,
                    exception: crash.exceptionType?.int32Value ?? 0, terminationReason: crash.terminationReason)
                Self.enqueue(SouloDiagnostic(id: UUID(), kind: .crash, stage: "metrickit", code: code,
                    appVersion: SouloDiagnostic.numericVersion(crash.applicationVersion) ?? "0",
                    build: SouloDiagnostic.numericVersion(crash.metaData.applicationBuildVersion) ?? "0",
                    os: SouloDiagnostic.numericVersion(os) ?? "0", package: nil, version: nil, image: uuid, offsets: offsets))
            }
        }
    }
}

private final class NoDiagnosticRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Only normal TLS server validation is needed. Never negotiate login
        // credentials for an API outage page or a captive portal.
        let serverTrust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(serverTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Keep the existing disk format and limits. A burst of extension errors must
/// not evict a pending crash or block it behind the ten-minute rate limit.
struct DiagnosticBacklog {
    private static let capacity = 32
    private(set) var items: [SouloDiagnostic] = []
    private var recent: [String: (date: Date, crash: Bool)] = [:]

    init(restoring saved: [SouloDiagnostic] = []) {
        let pending = saved.suffix(Self.capacity)
        items = pending.filter { $0.kind == .crash } + pending.filter { $0.kind != .crash }
    }

    mutating func append(_ item: SouloDiagnostic, now: Date, sending: Bool) -> Bool {
        let key = item.fingerprint
        let crash = item.kind == .crash
        recent = recent.filter { now.timeIntervalSince($0.value.date) < 600 }
        guard recent[key] == nil, !items.contains(where: { $0.fingerprint == key }) else { return false }
        var replaceKey: String?
        if recent.count >= 64 {
            guard crash, let oldest = recent.filter({ !$0.value.crash }).min(by: { $0.value.date < $1.value.date })
            else { return false }
            replaceKey = oldest.key
        }

        // flush() awaits the request. Its response still belongs to the head.
        let start = sending && !items.isEmpty ? 1 : 0
        let firstExtension = items.dropFirst(start).firstIndex { $0.kind != .crash }
        if items.count == Self.capacity {
            guard let victim = firstExtension ?? (crash ? start : nil) else { return false }
            items.remove(at: victim)
        }
        if crash {
            items.insert(item, at: firstExtension ?? items.endIndex)
        } else {
            items.append(item)
        }
        if let replaceKey { recent[replaceKey] = nil }
        recent[key] = (now, crash)
        return true
    }

    mutating func finishRequest(delivered: Bool) {
        if delivered {
            items.removeFirst()
        } else if items.first?.kind != .crash, items.dropFirst().first?.kind == .crash {
            // A crash arrived during a failed extension request. Let it go
            // first on retry, keeping FIFO order within each category.
            let failed = items.removeFirst()
            items.insert(failed, at: items.firstIndex { $0.kind != .crash } ?? items.endIndex)
        }
    }
}

actor DiagnosticsQueue {
    static let shared = DiagnosticsQueue()
    private static let endpoint = URL(string: "https://api2.dkluge.com/api/soulo/diagnostics/v1/events")!
    private let storage = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("soulo-diag-v1.json")
    private var backlog = DiagnosticBacklog()
    private var sending = false
    private var retry: Task<Void, Never>?
    private var delay = 30
    private var session: URLSession?
    private var restored = false

    private func restore() {
        guard !restored else { return }
        restored = true
        guard let storage, let data = try? Data(contentsOf: storage),
              let items = try? JSONDecoder().decode([SouloDiagnostic].self, from: data) else { return }
        backlog = DiagnosticBacklog(restoring: items)
    }

    private func persist() {
        guard let storage else { return }
        if backlog.items.isEmpty { try? FileManager.default.removeItem(at: storage) }
        else { try? JSONEncoder().encode(backlog.items).write(to: storage, options: [.atomic, .completeFileProtection]) }
    }

    func clear() {
        guard !AppDiagnostics.allowed else { return }
        retry?.cancel()
        retry = nil
        session?.invalidateAndCancel()
        session = nil
        backlog = DiagnosticBacklog()
        delay = 30
        persist()
    }

    func add(_ item: SouloDiagnostic) async {
        guard AppDiagnostics.allowed else { return }
        restore()
        guard backlog.append(item, now: Date(), sending: sending) else { return }
        persist()
        await flush()
    }

    func flush() async {
        guard AppDiagnostics.allowed, !sending, retry == nil else { return }
        restore()
        sending = true
        defer { sending = false }
        while AppDiagnostics.allowed, let event = backlog.items.first {
            if session == nil {
                let config = URLSessionConfiguration.ephemeral
                config.httpCookieStorage = nil
                config.urlCredentialStorage = nil
                config.urlCache = nil
                config.waitsForConnectivity = false
                config.timeoutIntervalForRequest = 8
                config.timeoutIntervalForResource = 15
                session = URLSession(configuration: config, delegate: NoDiagnosticRedirect(), delegateQueue: nil)
            }
            guard let session else { return }
            var request = URLRequest(url: Self.endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(event)
            // Diagnostics only needs the status. Don't buffer an outage page
            // or wait for a slow response body from a proxy.
            let result = try? await session.bytes(for: request)
            result?.0.task.cancel()
            guard AppDiagnostics.allowed, backlog.items.first?.id == event.id else { continue }
            let status = (result?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) || [400, 413, 422].contains(status) {
                backlog.finishRequest(delivered: true)
                delay = 30
                persist()
            } else {
                backlog.finishRequest(delivered: false)
                let wait = delay
                delay = min(3600, delay * 2)
                retry = Task {
                    do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                    retry = nil
                    await flush()
                }
                return
            }
        }
    }
}
