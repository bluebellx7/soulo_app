import Combine
import WebKit

/// Independent of ad blocking and its per-site exceptions. Hold the first
/// navigation until WebKit can filter even the parser's speculative requests.
@MainActor
final class BrowserImagePolicy {
    nonisolated static let preferenceKey = "browser.blockImages"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: preferenceKey) }
    private static let shared = BrowserImagePolicy()

    private let pages = NSHashTable<WKUserContentController>.weakObjects()
    private let installed = NSHashTable<WKUserContentController>.weakObjects()
    private var rules: WKContentRuleList?
    private var compiling = false
    private var waiting: [(WKNavigationActionPolicy) -> Void] = []
    private var observer: AnyCancellable?

    private init() {
        observer = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .map { _ in UserDefaults.standard.bool(forKey: BrowserImagePolicy.preferenceKey) }
            .prepend(Self.isEnabled).removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
    }

    /// Apply ready rules to new windows before the opener can write into
    /// about:blank. A normal navigation must also wait for a cold compile.
    @discardableResult
    static func register(_ controller: WKUserContentController) -> Bool {
        let enabled = isEnabled
        shared.pages.add(controller)
        if enabled && shared.rules == nil {
            shared.prepareRules()
            return false
        }
        shared.apply(to: controller, enabled: enabled)
        return true
    }

    static func allowNavigation(in view: WKWebView, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if register(view.configuration.userContentController) {
            decisionHandler(.allow)
        } else {
            shared.waiting.append(decisionHandler)
        }
    }

    private func apply(to controller: WKUserContentController, enabled: Bool) {
        guard let rules, installed.contains(controller) != enabled else { return }
        if enabled {
            controller.add(rules)
            installed.add(controller)
        } else {
            controller.remove(rules)
            installed.remove(controller)
        }
    }

    private func refresh(afterCompilation: Bool = false) {
        let enabled = Self.isEnabled
        if enabled && rules == nil && !afterCompilation {
            prepareRules()
            return
        }
        // Include background tabs and re-read the preference after async work.
        // Do not reload documents, which can replay forms or interrupt media.
        for controller in pages.allObjects { apply(to: controller, enabled: enabled) }
        let callbacks = waiting
        waiting.removeAll()
        let policy: WKNavigationActionPolicy = enabled && rules == nil ? .cancel : .allow
        callbacks.forEach { $0(policy) }
    }

    private func prepareRules() {
        guard !compiling else { return }
        compiling = true
        Task {
            if let store = WKContentRuleListStore.default() {
                let identifier = "Soulo.BlockImages.v2"
                rules = try? await store.contentRuleList(forIdentifier: identifier)
                if rules == nil {
                    do {
                        rules = try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: Self.encodedRules)
                    } catch {
                        NSLog("Image blocking rule compilation failed: %@", error.localizedDescription)
                    }
                }
            }
            compiling = false
            refresh(afterCompilation: true)
        }
    }

    private static let encodedRules: String = {
        // WebKit knows the resource type even for extensionless images. Also
        // cover JS fetch/XHR of image files, without matching API query values.
        var rules = [#"{"trigger":{"url-filter":".*","resource-type":["image","svg-document"]},"action":{"type":"block"}}"#]
        for ext in ["jpe?g", "png", "gif", "webp", "avif", "svg", "ico", "bmp", "heic", "heif", "jxl", "apng"] {
            rules.append(#"{"trigger":{"url-filter":"^https?://[^?#]+\\.\#(ext)([?#].*)?$","resource-type":["raw"]},"action":{"type":"block"}}"#)
            // An iframe can navigate directly to a picture. Leave deliberate
            // top-level image links and explicit downloads available.
            rules.append(#"{"trigger":{"url-filter":"^https?://[^?#]+\\.\#(ext)([?#].*)?$","resource-type":["document"],"load-context":["child-frame"]},"action":{"type":"block"}}"#)
        }
        return "[" + rules.joined(separator: ",") + "]"
    }()
}
