import Foundation

/// Only the exact host or source language is portable. Never store the page URL,
/// its query or its contents. A Google permission is specific to the device.
enum WebTranslationRules {
    static let storageKey = "web_translation_rules"
    static let googlePermissionKey = "web_translation_google_automatic_allowed"
    static let sitePrefix = "site."
    static let languagePrefix = "language."
    typealias Rules = [String: Rule]

    struct Rule: Codable, Equatable {
        let provider: WebTranslationProvider
        let target: String
        // Older rules applied only to text. Keep that behavior unless the user
        // explicitly included images when setting a website preference.
        var includeImages: Bool?

        func changingTarget(to id: String) -> Rule {
            Rule(provider: provider, target: id, includeImages: includeImages)
        }
    }

    struct Page: Equatable {
        let site: String
        let language: String?

        init?(url: URL?, source: String?, isPrivate: Bool) {
            guard !isPrivate, let url, let original = googleTranslationSourcePageURL(from: url),
                  let host = BrowserHandoff.eligibleURL(original, isPrivate: false)?.host?.lowercased(),
                  !isGoogleTranslationPageURL(original),
                  Self.validHost(host) else { return nil }
            site = sitePrefix + host
            language = source.flatMap(WebTranslationRules.languageKey)
        }

        func match(in rules: Rules) -> Rule? {
            rules[site] ?? language.flatMap { rules[$0] }
        }

        static func validHost(_ host: String) -> Bool {
            host.utf8.count <= 253 && host.contains(".") &&
                host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                    (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                        label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
                }
        }
    }

    /// A page may still be displaying a manual translation after the sheet
    /// dismisses (in particular when the image translator is running).
    static func panelChoice(page: Page?, current: Rule?, defaults: UserDefaults = .standard) -> Rule? {
        current ?? page?.match(in: read(defaults))
    }

    /// Only an explicit target pick edits an opted-in website. Merely opening
    /// the sheet, resolving a locale alias, or showing a language rule must not.
    @MainActor
    static func selectTarget(_ target: String, provider: WebTranslationProvider, on page: Page?,
                             replacing previous: String, defaults: UserDefaults = .standard) {
        let key = provider == .apple ? WebTranslationPreferences.appleTargetKey : WebTranslationPreferences.googleTargetKey
        defaults.set(target, forKey: key)
        guard let site = page?.site, let rule = read(defaults)[site],
              rule.provider == provider, rule.target == previous, rule.target != target else { return }
        update(site, from: rule, to: rule.changingTarget(to: target), defaults: defaults)
    }

    static func languageKey(_ identifier: String) -> String? {
        guard validTag(identifier.replacingOccurrences(of: "_", with: "-")) else { return nil }
        let language = Locale.Language(identifier: identifier)
        guard let code = language.languageCode?.identifier, code != "und" else { return nil }
        // Ignore regional spelling variants, but keep different scripts separate.
        let script = language.script ?? Locale.Language(identifier: language.maximalIdentifier).script
        let id = code + (script.map { "-" + $0.identifier } ?? "")
        return languagePrefix + WebTranslationLanguageCatalog.identifier(for: Locale.Language(identifier: id))
    }

    private static func validTag(_ tag: String) -> Bool {
        let parts = tag.split(separator: "-", omittingEmptySubsequences: false)
        guard tag.utf8.count <= 32, let first = parts.first, (2...3).contains(first.count),
              first.lowercased() != "und", first.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        return parts.dropFirst().allSatisfy { part in
            (2...8).contains(part.count) && part.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter) }
        }
    }

    static func validate(_ rule: Rule?, for key: String) throws {
        let validKey = (key.hasPrefix(sitePrefix) && Page.validHost(String(key.dropFirst(sitePrefix.count)))) ||
            (key.hasPrefix(languagePrefix) && validTag(String(key.dropFirst(languagePrefix.count))))
        guard validKey, rule.map({ validTag($0.target) }) ?? true else { throw CocoaError(.coderReadCorrupt) }
    }

    static func decode(_ data: Data) throws -> Rules {
        let rules = try JSONDecoder().decode(Rules.self, from: data)
        for (key, rule) in rules { try validate(rule, for: key) }
        return rules
    }

    static func read(_ defaults: UserDefaults = .standard) -> Rules {
        guard let data = defaults.data(forKey: storageKey) else { return [:] }
        return (try? decode(data)) ?? [:]
    }

    @MainActor
    static func update(_ key: String, from previous: Rule?, to rule: Rule?, defaults: UserDefaults = .standard) {
        // A different tab or iCloud may have edited the collection while the picker was open.
        let data = defaults.data(forKey: storageKey)
        guard var rules = try? data.map(decode) ?? [:], rules[key] == previous,
              (try? validate(rule, for: key)) != nil else { return }
        rules[key] = rule
        guard !rules.isEmpty else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let encoded = try? encoder.encode(rules) { defaults.set(encoded, forKey: storageKey) }
    }

    static func automaticRule(for url: URL, source: String?, isPrivate: @autoclosure () -> Bool,
                              defaults: UserDefaults = .standard) -> Rule? {
        guard let source, let data = defaults.data(forKey: storageKey), !isPrivate(),
              !isGoogleTranslationPageURL(url),
              let page = Page(url: url, source: source, isPrivate: false), page.language != nil,
              let rules = try? decode(data), let rule = page.match(in: rules),
              !WebPageLanguageMatcher.representsSameLanguage(source, rule.target) else { return nil }
        if rule.provider == .google {
            guard defaults.bool(forKey: googlePermissionKey),
                  url.fragment == nil, url.port == nil || url.port == 443 || url.port == 80 else { return nil }
            let sensitive = ["token", "code", "password", "secret", "session", "signature", "auth", "api_key", "apikey"]
            if let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
               params.contains(where: { item in sensitive.contains { item.name.lowercased().contains($0) } }) {
                return nil
            }
        }
        return rule
    }
}
