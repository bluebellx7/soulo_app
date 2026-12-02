import AuthenticationServices
import UIKit
import WebKit

/// Chromium-style redirect addresses and system-owned OAuth sessions for extension pages.
@MainActor
@available(iOS 18.4, *)
final class WebExtensionIdentity: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var active: ASWebAuthenticationSession?
    private var activeOwner: ObjectIdentifier?
    private var activeRequest: UUID?
    private weak var presentationWindow: UIWindow?

    nonisolated static func redirectOrigin(id: UUID, storeIdentifier: String?) -> URL {
        let alphabet = Array("abcdefghijklmnop")
        let localIdentifier = String(id.uuidString.compactMap { $0.hexDigitValue.map { alphabet[$0] } })
        let verified = storeIdentifier.flatMap {
            $0.range(of: #"^[a-p]{32}$"#, options: .regularExpression) == nil ? nil : $0
        }
        return URL(string: "https://" + (verified ?? localIdentifier) + ".chromiumapp.org/")!
    }

    static func install(in root: URL, id: UUID, storeIdentifier: String?) throws {
        let file = root.appendingPathComponent("__soulo_webextension_compatibility.js")
        guard let original = try? String(contentsOf: file, encoding: .utf8) else { return }
        let end = "/* End Soulo identity */\n"
        let publisherBridge: String
        if original.hasPrefix("/* Soulo identity */"), let separator = original.range(of: end) {
            publisherBridge = String(original[separator.upperBound...])
        } else {
            publisherBridge = original
        }
        let origin = redirectOrigin(id: id, storeIdentifier: storeIdentifier).absoluteString
        let updated = "/* Soulo identity */\n(" + javaScript + ")(\"" + origin + "\");\n" + end + publisherBridge
        if updated != original { try Data(updated.utf8).write(to: file, options: .atomic) }
    }

    func authorize(_ details: [String: Any], owner: WKWebExtensionContext, origin: URL,
                   reply: @escaping (Any?, Error?) -> Void) {
        func fail(_ key: String) { reply(["error": CustomizationText.text(key)], nil) }
        guard active == nil else { fail("extension_identity_in_progress"); return }
        guard let raw = details["url"] as? String, raw.utf8.count <= 8192, let address = URL(string: raw),
              let request = URLComponents(url: address, resolvingAgainstBaseURL: false),
              request.scheme == "https", request.host != nil, request.user == nil, request.password == nil,
              let callbackValue = request.queryItems?.filter({ $0.name == "redirect_uri" }),
              callbackValue.count == 1, let redirect = callbackValue[0].value.flatMap({ URL(string: $0) }),
              Self.matchesOrigin(redirect, origin: origin), redirect.query == nil, redirect.fragment == nil,
              let host = redirect.host else { fail("extension_identity_invalid_redirect"); return }
        guard details["interactive"] as? Bool == true else { fail("extension_identity_interaction_required"); return }
        guard let anchor = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive }).compactMap(\.keyWindow).first else {
            fail("extension_identity_interaction_required"); return
        }

        let token = UUID()
        let session = ASWebAuthenticationSession(url: address, callback: .https(host: host, path: redirect.path)) {
            [weak self] url, error in
            Task { @MainActor in
                guard let self, self.activeRequest == token else { return }
                self.active = nil
                self.activeOwner = nil
                self.activeRequest = nil
                self.presentationWindow = nil
                if let url, Self.matchesOrigin(url, origin: origin), url.path == redirect.path {
                    reply(["value": url.absoluteString], nil)
                } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin,
                          (error as NSError?)?.localizedFailureReason == nil {
                    // iOS also reports a rejected HTTPS domain as canceledLogin, with a failure reason.
                    fail("extension_identity_canceled")
                } else {
                    fail("extension_identity_provider_unavailable")
                }
            }
        }
        session.presentationContextProvider = self
        presentationWindow = anchor
        activeOwner = ObjectIdentifier(owner)
        activeRequest = token
        active = session
        if !session.start() {
            active = nil
            activeOwner = nil
            activeRequest = nil
            presentationWindow = nil
            fail("extension_identity_provider_unavailable")
        }
    }

    func cancel(owner: WKWebExtensionContext) {
        guard activeOwner == ObjectIdentifier(owner) else { return }
        active?.cancel()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        presentationWindow ?? ASPresentationAnchor()
    }

    nonisolated static func matchesOrigin(_ url: URL, origin: URL) -> Bool {
        url.scheme == "https" && url.host == origin.host && url.port == nil && url.user == nil && url.password == nil
    }

    private static let javaScript = #"""
    function(origin) {
      const runtime = globalThis.chrome?.runtime || globalThis.browser?.runtime;
      if (!runtime?.sendNativeMessage) return;
      const getRedirectURL = (path = '') => {
        if (typeof path !== 'string') throw new TypeError('The redirect path must be a string.');
        return new URL(origin + path.replace(/^\/+/, '')).href;
      };
      const launchWebAuthFlow = (details, callback) => {
        const payload = {souloCompatibility: 1, api: 'identity', url: details?.url, interactive: details?.interactive === true};
        const pending = new Promise((resolve, reject) => {
          try {
            const result = runtime.sendNativeMessage('com.dkluge.Soulo.WebExtensionCompatibility', payload, response => {
              const error = runtime.lastError;
              if (error) reject(new Error(error.message));
              else if (response?.error) reject(new Error(response.error));
              else resolve(response?.value);
            });
            if (result?.then) result.then(response => {
              if (response?.error) reject(new Error(response.error));
              else resolve(response?.value);
            }, reject);
          } catch (error) { reject(error); }
        });
        if (typeof callback !== 'function') return pending;
        pending.then(callback, () => callback(undefined));
      };
      for (const namespace of new Set([globalThis.chrome, globalThis.browser])) {
        if (!namespace) continue;
        const identity = namespace.identity || {};
        try {
          if (!namespace.identity) Object.defineProperty(namespace, 'identity', {value: identity, configurable: true});
          for (const [name, method] of Object.entries({getRedirectURL, launchWebAuthFlow})) {
            if (typeof identity[name] !== 'function') Object.defineProperty(identity, name, {value: method, configurable: true});
          }
          (globalThis.__souloNativeBindingsObjects ||= []).push(identity);
        } catch (_) {}
      }
    }
    """#
}
