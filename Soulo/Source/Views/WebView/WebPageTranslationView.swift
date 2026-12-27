import SwiftUI
import Translation
import WebKit
import NaturalLanguage
import OSLog

private let webPageTranslationLogger = Logger(
    subsystem: "com.dkluge.Soulo",
    category: "WebPageTranslation"
)

enum WebTranslationPreferences {
    static let googleTargetKey = "web_translation_google_target"
    static let appleTargetKey = "web_translation_apple_target"
    static let regionTargetKey = "web_translation_region_target"
    static let regionShortcutKey = "web_translation_region_shortcut"
}

struct WebPageTranslationSheet: View {
    let webView: WKWebView?
    let pageURL: URL?
    let onOpenURL: (URL) -> Void
    let onAppleTranslationApplied: (Locale.Language, Locale.Language, Bool) -> Void
    let onGoogleTranslationOpened: (String) -> Void
    let onRestore: () -> Void
    var onStartImageTranslation: ((Locale.Language) -> Void)? = nil
    var onStartRegionTranslation: ((Locale.Language) -> Void)? = nil
    var onStopImageTranslation: (() -> Void)? = nil
    var onTranslationWorkChanged: ((UUID, Bool) -> Void)? = nil
    var onTranslationProgress: ((UUID, Int, Int) -> Void)? = nil
    var isImageTranslationActive = false
    var canStartRegionTranslation = true
    var isPageTranslationApplied = false
    var preferencePage: WebTranslationRules.Page?
    var currentChoice: WebTranslationRules.Rule?
    var usesAppDefault = false
    var followsLinks: Binding<Bool> = .constant(false)

    static var supportsRegionTranslation: Bool {
        if #available(iOS 18.0, *) { return WebTranslationProvider.availableCases.contains(.apple) }
        return false
    }

    var body: some View {
        if #available(iOS 18.0, *) {
            SystemWebPageTranslationView(
                webView: webView, pageURL: pageURL, onOpenURL: onOpenURL,
                onAppleTranslationApplied: onAppleTranslationApplied,
                onGoogleTranslationOpened: onGoogleTranslationOpened,
                onRestore: onRestore, onStartImageTranslation: onStartImageTranslation,
                onStartRegionTranslation: onStartRegionTranslation,
                onStopImageTranslation: onStopImageTranslation,
                onTranslationWorkChanged: onTranslationWorkChanged,
                onTranslationProgress: onTranslationProgress,
                isImageTranslationActive: isImageTranslationActive,
                canStartRegionTranslation: canStartRegionTranslation,
                isPageTranslationApplied: isPageTranslationApplied,
                preferencePage: preferencePage, currentChoice: currentChoice,
                usesAppDefault: usesAppDefault, followsLinks: followsLinks
            )
        } else {
            LegacyWebPageTranslationView(
                pageURL: pageURL, onOpenURL: onOpenURL,
                onGoogleTranslationOpened: onGoogleTranslationOpened,
                onRestore: onRestore, preferencePage: preferencePage, currentChoice: currentChoice,
                usesAppDefault: usesAppDefault, followsLinks: followsLinks
            )
        }
    }
}

enum WebTranslationProvider: String, CaseIterable, Identifiable, Codable {
    case apple
    case google

    var id: String { rawValue }

    static var availableCases: [WebTranslationProvider] {
        #if targetEnvironment(simulator)
        // Apple's Translation framework exposes its API in Simulator builds,
        // but the on-device models only run on physical iOS/iPadOS devices.
        [.google]
        #else
        allCases
        #endif
    }

    static var defaultProvider: WebTranslationProvider {
        availableCases.first ?? .google
    }

    var compactTitle: String {
        switch self {
        case .apple: "Apple"
        case .google: "Google"
        }
    }

    var titleKey: String {
        switch self {
        case .apple: "web_translate_system"
        case .google: "web_translate_google"
        }
    }

    var descriptionKey: String {
        switch self {
        case .apple: "web_translate_system_desc"
        case .google: "web_translate_google_desc"
        }
    }

    var systemImage: String {
        switch self {
        case .apple: "character.book.closed.fill"
        case .google: "globe"
        }
    }

    var tint: Color {
        switch self {
        case .apple: Color.themePrimary
        case .google: .green
        }
    }
}

private enum WebTranslationProgressPhase {
    case analyzing
    case preparingLanguagePack
    case translating
}

struct WebTranslationTarget: Identifiable {
    let id: String
    let title: String
    let flag: String
    let appleLanguage: Locale.Language?
}

enum WebTranslationLanguageCatalog {
    // Google Cloud Translation's published NMT target-language list. The
    // translated-page URL uses the same BCP-47/ISO language identifiers.
    private static let googleLanguageCodes: [String] = """
    ab ace ach af sq alz am ar hy as awa ay az ban bm ba eu btx bts bbc be bem bn bew bho bik bs br bg bua yue ca ceb ny zh-CN zh-TW cv co crh hr cs da din dv doi dov nl dz en eo et ee fj fil fi fr fr-FR fr-CA fy ff gaa gl lg ka de el gn gu ht cnh ha haw he hil hi hmn hu hrx is ig ilo id ga it ja jv pam kk km cgg rw ktu gom kn ko kri ku ckb ky lo ltg la lv lij li ln lt lmo luo lb mk mai mak mg ms ms-Arab ml mt mi mr chm mni-Mtei min lus mn my nr new ne nso no nus oc or om pag pap ps fa pl pt pt-PT pt-BR pa pa-Arab qu rom ro rn ru sm sg sa gd sr st crs shn sn scn szl sd si sk sl so es su sw ss sv tg ta tt te tet th ti ts tn tr tk ak uk ur ug uz vi cy xh yi yo yua zu
    """
        .split(whereSeparator: { $0.isWhitespace })
        .map(String.init)

    static var preferredIdentifier: String {
        let current = UserDefaults.standard.string(forKey: AppConstants.StorageKeys.selectedLanguage)
            ?? Locale.preferredLanguages.first
            ?? "en"
        let canonical = AppConstants.canonicalLanguageCode(current)
        switch canonical {
        case "zh-Hans": return "zh-CN"
        case "zh-Hant": return "zh-TW"
        default: return canonical
        }
    }

    @MainActor
    static func googleTargets() -> [WebTranslationTarget] {
        makeTargets(googleLanguageCodes.map { ($0, nil) })
    }

    @MainActor
    static func appleTargets(from languages: [Locale.Language]) -> [WebTranslationTarget] {
        let values = languages.map { language in
            (identifier(for: language), Optional(language))
        }
        return makeTargets(values)
    }

    static func identifier(for language: Locale.Language) -> String {
        language.minimalIdentifier.replacingOccurrences(of: "_", with: "-")
    }

    static func bestMatch(for preferred: String, in targets: [WebTranslationTarget]) -> String? {
        guard !targets.isEmpty else { return nil }
        if let exact = targets.first(where: { $0.id.caseInsensitiveCompare(preferred) == .orderedSame }) {
            return exact.id
        }

        let preferredLanguage = Locale.Language(identifier: preferred)
        let preferredCode = preferredLanguage.languageCode?.identifier
        let preferredScript = scriptIdentifier(for: preferred)
        let preferredRegion = preferredLanguage.region?.identifier

        let scored = targets.compactMap { target -> (target: WebTranslationTarget, score: Int)? in
            let language = target.appleLanguage ?? Locale.Language(identifier: target.id)
            guard language.languageCode?.identifier == preferredCode else { return nil }
            var score = 1
            let targetScript = scriptIdentifier(for: target.id)
            if let preferredScript {
                score += targetScript == preferredScript ? 20 : 0
            } else if targetScript == nil {
                score += 4
            }
            if let preferredRegion {
                score += language.region?.identifier == preferredRegion ? 10 : 0
            } else if language.region == nil {
                score += 2
            }
            return (target, score)
        }
        return scored.max(by: { $0.score < $1.score })?.target.id
    }

    static func resolvedTargetID(_ saved: String, in targets: [WebTranslationTarget]) -> String? {
        if !saved.isEmpty, let match = bestMatch(for: saved, in: targets) { return match }
        return bestMatch(for: preferredIdentifier, in: targets) ?? targets.first?.id
    }

    static func matchingAppleTarget(for targetID: String, in targets: [WebTranslationTarget]) -> WebTranslationTarget? {
        guard let match = bestMatch(for: targetID, in: targets),
              WebPageLanguageMatcher.representsSameLanguage(match, targetID) else { return nil }
        return targets.first { $0.id == match }
    }

    private static func scriptIdentifier(for identifier: String) -> String? {
        switch identifier.lowercased() {
        case "zh-cn", "zh-hans": return "Hans"
        case "zh-tw", "zh-hant", "zh-hk": return "Hant"
        default: return Locale.Language(identifier: identifier).script?.identifier
        }
    }

    @MainActor
    private static func makeTargets(
        _ values: [(identifier: String, appleLanguage: Locale.Language?)]
    ) -> [WebTranslationTarget] {
        let displayLocale = Locale(identifier: LanguageManager.shared.selectedLanguage)
        var seen = Set<String>()
        return values.compactMap { value -> WebTranslationTarget? in
            let normalized = value.identifier.replacingOccurrences(of: "_", with: "-")
            let key = normalized.lowercased()
            guard !normalized.isEmpty, seen.insert(key).inserted else { return nil }
            let title = displayLocale.localizedString(forIdentifier: normalized)
                ?? Locale(identifier: "en").localizedString(forIdentifier: normalized)
                ?? normalized
            return WebTranslationTarget(
                id: normalized,
                title: title.capitalized(with: displayLocale),
                flag: flag(for: normalized),
                appleLanguage: value.appleLanguage
            )
        }
        .sorted { lhs, rhs in
            lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private static func flag(for identifier: String) -> String {
        let language = Locale.Language(identifier: identifier)
        if language.languageCode?.identifier == "zh" { return "🇨🇳" }
        let maximizedLanguage = Locale.Language(identifier: language.maximalIdentifier)
        guard let region = language.region?.identifier ?? maximizedLanguage.region?.identifier else {
            return "🌐"
        }
        let letters = region.uppercased().unicodeScalars
        guard letters.count == 2,
              letters.allSatisfy({ (65...90).contains($0.value) }) else {
            return "🌐"
        }
        return String(String.UnicodeScalarView(letters.compactMap {
            UnicodeScalar(127_397 + $0.value)
        }))
    }
}

struct PageTranslationFragment {
    let id: String
    let text: String
}

struct PageTranslationSnapshot {
    let token: String
    let pageURL: String
    let fragments: [PageTranslationFragment]
    let wasLimited: Bool
    var imageRegions: [WebComicTextRegion] = []
    var declaredLanguage: String? = nil
    var regionTextRequestID: String? = nil

    var pageLanguage: Locale.Language? {
        WebTranslationSourceDetector.dominantLanguage(in: fragments, declaredLanguage: declaredLanguage)
    }

    func withImageRegions(_ regions: [WebComicTextRegion]) -> Self {
        Self(token: token, pageURL: pageURL, fragments: regions.map { PageTranslationFragment(id: $0.id, text: $0.text) },
             wasLimited: wasLimited, imageRegions: regions)
    }
}

enum WebTranslationSourceDetector {
    private static let maximumSampleLength = 24_000
    private static let minimumFragmentLetterCount = 12
    private static let confidentMismatchThreshold = 0.72
    private static let unspacedText = try! NSRegularExpression(
        pattern: #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}]"#
    )

    static func dominantLanguage(in fragments: [PageTranslationFragment], declaredLanguage: String? = nil) -> Locale.Language? {
        pageLanguage(in: languageSample(fragments.lazy.map(\.text)), declaredLanguage: declaredLanguage)
    }

    static func pageLanguage(in sample: String, declaredLanguage: String?) -> Locale.Language? {
        if sample.unicodeScalars.lazy.filter({ CharacterSet.letters.contains($0) }).prefix(20).count == 20,
           let detected = confidentLanguage(in: sample, minimumConfidence: 0.65) {
            return detected
        }
        guard let tag = declaredLanguage?.trimmingCharacters(in: .whitespacesAndNewlines),
              let code = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first,
              (2...3).contains(code.count), code.lowercased() != "und",
              code.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
        return Locale.Language(identifier: tag)
    }

    static func imageLanguage(in regions: [WebComicTextRegion]) -> Locale.Language? {
        // Logos, short labels and URLs are useful OCR results, but cannot
        // choose a language pack. Keep them eligible for translation once a
        // source has been established from dialogue or page text.
        let dialogue = regions.filter { !WebComicTranslationInput.isAddress($0.text) }
        let phrases = dialogue.map(\.text).filter { text in
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if unspacedText.numberOfMatches(in: text, range: range) >= 10 { return true }
            return hasWords(text, atLeast: 4) && text.lazy.filter(\.isLetter).prefix(20).count == 20
        }
        if !phrases.isEmpty {
            return confidentLanguage(in: languageSample(phrases), minimumConfidence: 0.80)
        }

        // Vision can split a single speech bubble into short lines. Combine
        // lines with enough words from the same image, keeping logos and
        // isolated labels out of the language sample.
        let lines = dialogue.filter { hasWords($0.text, atLeast: 3) && $0.text.lazy.filter(\.isLetter).prefix(10).count == 10 }
        let byImage = Dictionary(grouping: lines, by: \.imageID)
        let combined = byImage.keys.sorted().compactMap { id -> String? in
            guard let group = byImage[id], group.count >= 2 else { return nil }
            let text = group.map(\.text).joined(separator: "\n")
            return text.lazy.filter(\.isLetter).prefix(30).count == 30 ? text : nil
        }
        return confidentLanguage(in: languageSample(combined), minimumConfidence: 0.80)
    }

    private static func hasWords(_ text: String, atLeast count: Int) -> Bool {
        text.split(whereSeparator: \.isWhitespace).lazy.filter { $0.contains(where: \.isLetter) }.prefix(count).count == count
    }

    static func translationSource(_ source: Locale.Language?, target: Locale.Language) -> Locale.Language? {
        guard let source, !WebPageLanguageMatcher.representsSameLanguage(
            source.minimalIdentifier, target.minimalIdentifier
        ) else { return nil }
        return source
    }

    private static func languageSample(_ texts: some Sequence<String>) -> String {
        var sample = ""
        sample.reserveCapacity(maximumSampleLength)
        for text in texts {
            let remaining = maximumSampleLength - sample.count - (sample.isEmpty ? 0 : 1)
            guard remaining > 0 else { break }
            if !sample.isEmpty { sample.append("\n") }
            sample.append(contentsOf: text.prefix(remaining))
        }
        return sample
    }

    private static func confidentLanguage(in sample: String, minimumConfidence: Double) -> Locale.Language? {
        guard !sample.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2).sorted { $0.value > $1.value }
        guard let (language, confidence) = hypotheses.first,
              language != .undetermined, confidence >= minimumConfidence,
              confidence - (hypotheses.dropFirst().first?.value ?? 0) >= 0.15 else { return nil }
        return Locale.Language(identifier: language.rawValue)
    }

    static func matchingFragments(
        _ fragments: [PageTranslationFragment],
        source: Locale.Language
    ) -> [PageTranslationFragment] {
        guard let sourceCode = source.languageCode?.identifier else { return fragments }
        return fragments.filter { fragment in
            let letterCount = fragment.text.unicodeScalars.reduce(into: 0) { count, scalar in
                if CharacterSet.letters.contains(scalar) { count += 1 }
            }
            // Short labels don't provide enough context for reliable language
            // recognition, so keep them with the dominant page language.
            guard letterCount >= minimumFragmentLetterCount else { return true }

            let recognizer = NLLanguageRecognizer()
            recognizer.processString(fragment.text)
            guard let hypothesis = recognizer.languageHypotheses(withMaximum: 1).first,
                  hypothesis.key != .undetermined,
                  hypothesis.value >= confidentMismatchThreshold else { return true }
            let fragmentLanguage = Locale.Language(identifier: hypothesis.key.rawValue)
            return fragmentLanguage.languageCode?.identifier == sourceCode
        }
    }
}

enum WebPageTranslationError: LocalizedError {
    case unavailable
    case noText
    case stalePage

    var errorDescription: String? {
        switch self {
        case .noText:
            AppLocalization.string("web_translate_no_text")
        case .unavailable, .stalePage:
            AppLocalization.string("web_translate_failed")
        }
    }
}

enum WebPageLanguageMatcher {
    static func shouldOfferTranslation(
        pageIdentifier: String?,
        appIdentifier: String
    ) -> Bool {
        guard let pageIdentifier,
              !pageIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return !representsSameLanguage(pageIdentifier, appIdentifier)
    }

    static func representsSameLanguage(_ lhs: String, _ rhs: String) -> Bool {
        let left = Locale.Language(identifier: lhs.replacingOccurrences(of: "_", with: "-"))
        let right = Locale.Language(identifier: rhs.replacingOccurrences(of: "_", with: "-"))
        guard let leftCode = left.languageCode?.identifier,
              let rightCode = right.languageCode?.identifier,
              leftCode.caseInsensitiveCompare(rightCode) == .orderedSame else {
            return false
        }

        let leftScript = left.script?.identifier
            ?? Locale.Language(identifier: left.maximalIdentifier).script?.identifier
        let rightScript = right.script?.identifier
            ?? Locale.Language(identifier: right.maximalIdentifier).script?.identifier
        if let leftScript, let rightScript {
            return leftScript.caseInsensitiveCompare(rightScript) == .orderedSame
        }
        return true
    }
}

@MainActor
enum WebPageTranslationBridge {
    static let maximumNodeCount = 1_500
    static let maximumCharacterCount = 120_000
    static let maximumScannedNodeCount = 10_000
    static let maximumFragmentLength = 4_000
    static let blockedTextSelector = #"script,style,noscript,textarea,input,select,option,code,pre,svg,canvas,[aria-hidden="true"],[translate="no"],[contenteditable="true"]"#

    private static var extractionScript: String {
        #"""
        (function() {
            var existing = window.__souloPageTranslation;
            if (existing && existing.stopImageScanner) existing.stopImageScanner();
            if (existing && existing.clearImageTranslations) existing.clearImageTranslations();
            if (existing && existing.url === location.href && existing.entries) {
                Object.keys(existing.entries).forEach(function(id) {
                    var entry = existing.entries[id];
                    if (entry && entry.node && entry.node.isConnected &&
                        typeof entry.translated === 'string' && entry.node.nodeValue === entry.translated) {
                        entry.node.nodeValue = entry.original;
                    }
                });
            }

            var root = document.body || document.documentElement;
            if (!root) return { token: '', url: location.href, limited: false, fragments: [] };

            var blockedSelector = '\#(blockedTextSelector)';
            var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            var candidates = [];
            var scanned = 0;
            var node;
            var visibilityCache = new WeakMap();

            function isVisible(element) {
                var current = element;
                var visited = [];
                var visible = true;
                while (current && current !== document.documentElement) {
                    if (visibilityCache.has(current)) {
                        visible = visibilityCache.get(current);
                        break;
                    }
                    visited.push(current);
                    var style = getComputedStyle(current);
                    if (style.display === 'none' || style.visibility === 'hidden' || Number(style.opacity) === 0) {
                        visible = false;
                        break;
                    }
                    current = current.parentElement;
                }
                visited.forEach(function(item) { visibilityCache.set(item, visible); });
                return visible;
            }

            while ((node = walker.nextNode()) && scanned < (\#(maximumScannedNodeCount))) {
                scanned += 1;
                var parent = node.parentElement;
                if (!parent || parent.isContentEditable || parent.closest(blockedSelector) || !isVisible(parent)) continue;
                var raw = node.nodeValue || '';
                var text = raw.trim();
                if (text.length < 2 || text.length > (\#(maximumFragmentLength))) continue;
                var rect = parent.getBoundingClientRect();
                var inViewport = rect.bottom >= 0 && rect.top <= window.innerHeight && rect.right >= 0 && rect.left <= window.innerWidth;
                candidates.push({ node: node, text: text, priority: inViewport ? 0 : 1, order: scanned });
            }

            candidates.sort(function(a, b) {
                return a.priority === b.priority ? a.order - b.order : a.priority - b.priority;
            });

            var token = (window.crypto && typeof window.crypto.randomUUID === 'function')
                ? window.crypto.randomUUID()
                : 'soulo-' + Date.now() + '-' + Math.random().toString(36).slice(2);
            var registry = { token: token, url: location.href, entries: {} };
            var fragments = [];
            var total = 0;

            for (var index = 0; index < candidates.length && fragments.length < (\#(maximumNodeCount)); index += 1) {
                var candidate = candidates[index];
                if (total + candidate.text.length > (\#(maximumCharacterCount))) break;
                var id = 'soulo-' + (fragments.length + 1);
                registry.entries[id] = { node: candidate.node, original: candidate.node.nodeValue || '' };
                fragments.push({ id: id, text: candidate.text });
                total += candidate.text.length;
            }

            window.__souloPageTranslation = registry;
            return {
                token: token,
                url: location.href,
                declaredLanguage: document.documentElement && document.documentElement.lang,
                limited: scanned >= (\#(maximumScannedNodeCount)) || fragments.length < candidates.length,
                fragments: fragments
            };
        })();
        """#
    }

    static func extract(from webView: WKWebView?, allowEmpty: Bool = false) async throws -> PageTranslationSnapshot {
        guard let webView else { throw WebPageTranslationError.unavailable }
        let value = try await webView.evaluateCompatibleJavaScript(extractionScript)
        return try decodeSnapshot(value, allowEmpty: allowEmpty)
    }

    static func decodeSnapshot(_ value: Any?, allowEmpty: Bool) throws -> PageTranslationSnapshot {
        guard let result = value as? [String: Any],
              let token = result["token"] as? String,
              !token.isEmpty,
              let pageURL = result["url"] as? String,
              let rows = result["fragments"] as? [[String: Any]] else {
            throw WebPageTranslationError.unavailable
        }
        let fragments = rows.compactMap { row -> PageTranslationFragment? in
            guard let id = row["id"] as? String,
                  let text = row["text"] as? String,
                  !text.isEmpty else { return nil }
            return PageTranslationFragment(id: id, text: text)
        }
        guard allowEmpty || !fragments.isEmpty else { throw WebPageTranslationError.noText }
        return PageTranslationSnapshot(token: token, pageURL: pageURL, fragments: fragments,
                                       wasLimited: (result["limited"] as? Bool) ?? false,
                                       declaredLanguage: result["declaredLanguage"] as? String)
    }

    @discardableResult
    static func apply(
        _ translations: [(id: String, text: String)],
        snapshot: PageTranslationSnapshot,
        to webView: WKWebView?,
        allowNoChanges: Bool = false
    ) async throws -> Bool {
        guard let webView else { throw WebPageTranslationError.unavailable }
        // Missing client identifiers can make a positional fallback collide
        // with a named response. Reject ambiguous batches before changing the page.
        var values: [String: String] = [:]
        values.reserveCapacity(translations.count)
        for (id, text) in translations {
            if let previous = values.updateValue(text, forKey: id), previous != text {
                throw WebPageTranslationError.unavailable
            }
        }
        var payload: [String: Any] = [
            "token": snapshot.token,
            "url": snapshot.pageURL,
            "values": values,
            "imageRegions": snapshot.imageRegions.map { region -> [String: Any] in
                [
                    "id": region.id, "imageID": region.imageID, "text": region.text,
                    "x": region.rect.minX, "y": region.rect.minY,
                    "width": region.rect.width, "height": region.rect.height,
                    "lineHeight": region.lineHeight, "background": region.background.rawValue,
                    "fillColor": region.fillColor ?? (region.background == .dark ? 0 : 0xFFFFFF)
                ]
            }
        ]
        if let id = snapshot.regionTextRequestID { payload["regionTextRequestID"] = id }
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let json = String(data: data, encoding: .utf8) else {
            throw WebPageTranslationError.unavailable
        }
        let script = #"""
        (function(payload) {
            var registry = window.__souloPageTranslation;
            if (!registry || registry.token !== payload.token || registry.url !== payload.url || location.href !== payload.url) {
                return { stale: true, applied: 0 };
            }
            \#(WebImageTranslationBridge.renderingScript)
            var applied = 0;
            if (payload.regionTextRequestID) {
                const region = registry.regionTextRequests?.[payload.regionTextRequestID];
                if (!region) return { stale: true, applied: 0 };
                const prior = new Map(Object.values(registry.entries)
                    .filter(entry => typeof entry.translated === 'string' && entry.node?.nodeValue === entry.translated)
                    .map(entry => [entry.node, entry]));
                for (const group of region) {
                    const { node, captured, ranges } = group;
                    if (!node.isConnected || node.nodeValue !== captured || !node.parentElement ||
                        node.parentElement.isContentEditable) continue;
                    let result = captured;
                    for (let index = ranges.length - 1; index >= 0; index--) {
                        const { id, start, end } = ranges[index];
                        if (!Object.hasOwn(payload.values, id) || !payload.values[id].trim()) continue;
                        result = result.slice(0, start) + payload.values[id].trim() + result.slice(end);
                    }
                    if (result === captured) continue;
                    let entry = prior.get(node);
                    if (!entry) {
                        entry = { node, original: captured };
                        registry.entries[ranges[0].id] = entry;
                    }
                    entry.translated = result;
                    node.nodeValue = result;
                    applied += 1;
                }
                delete registry.regionTextRequests[payload.regionTextRequestID];
            } else {
                Object.keys(payload.values).forEach(function(id) {
                    var entry = registry.entries[id];
                    if (!entry || !entry.node || !entry.node.isConnected) return;
                    // A live page may update text while translation is running.
                    // Only replace the exact text captured for this request.
                    if (entry.node.nodeValue !== entry.original ||
                        (entry.node.parentElement && entry.node.parentElement.isContentEditable)) return;
                    var original = entry.original || '';
                    var leading = (original.match(/^\s*/) || [''])[0];
                    var trailing = (original.match(/\s*$/) || [''])[0];
                    entry.translated = leading + payload.values[id] + trailing;
                    entry.node.nodeValue = entry.translated;
                    applied += 1;
                });
            }
            applied += renderImageTranslations(registry, payload.imageRegions, payload.values);
            registry.isTranslated = registry.isTranslated || applied > 0;
            return { stale: false, applied: applied };
        })(\#(json));
        """#
        let value = try await webView.evaluateCompatibleJavaScript(script)
        guard let result = value as? [String: Any],
              (result["stale"] as? Bool) == false else { throw WebPageTranslationError.stalePage }
        let applied = (result["applied"] as? Int ?? 0) > 0
        guard applied || allowNoChanges else { throw WebPageTranslationError.stalePage }
        return applied
    }

    static func restore(on webView: WKWebView?) async throws {
        guard let webView else { throw WebPageTranslationError.unavailable }
        let value = try await webView.evaluateCompatibleJavaScript(#"""
        (function() {
            var registry = window.__souloPageTranslation;
            if (!registry || registry.url !== location.href || !registry.entries) return false;
            if (registry.stopImageScanner) registry.stopImageScanner();
            if (registry.clearImageTranslations) registry.clearImageTranslations();
            Object.keys(registry.entries).forEach(function(id) {
                var entry = registry.entries[id];
                if (!entry || !entry.node || !entry.node.isConnected) return;
                if (typeof entry.translated !== 'string' || entry.node.nodeValue !== entry.translated ||
                    (entry.node.parentElement && entry.node.parentElement.isContentEditable)) return;
                entry.node.nodeValue = entry.original;
            });
            delete window.__souloPageTranslation;
            return true;
        })();
        """#)
        guard (value as? Bool) == true else { throw WebPageTranslationError.stalePage }
    }

    static func hasAppliedTranslation(on webView: WKWebView?) async -> Bool {
        guard let webView,
              let value = try? await webView.evaluateCompatibleJavaScript(
                "Boolean(window.__souloPageTranslation && window.__souloPageTranslation.isTranslated)"
              ) else { return false }
        return (value as? Bool) ?? false
    }
}

@available(iOS 18.0, *)
struct FollowLinkTranslationRuntime: View {
    @ObservedObject var viewModel: WebViewModel
    @State private var configuration: TranslationSession.Configuration?
    @State private var configuredRevision = 0

    var body: some View {
        Color.clear
            .task(id: viewModel.requestedPageTranslation) {
                guard !viewModel.isTranslatingPage,
                      let preference = viewModel.requestedPageTranslation,
                      viewModel.pageRevision > preference.startAfterPageRevision,
                      let url = viewModel.webView?.url,
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }

                let source = Locale.Language(identifier: preference.sourceIdentifier)
                let target = Locale.Language(identifier: preference.targetIdentifier)
                // A saved rule must not surprise the user with a system download prompt.
                if viewModel.followLinkTranslation == nil {
                    guard await LanguageAvailability().status(from: source, to: target) == .installed,
                          !Task.isCancelled, viewModel.requestedPageTranslation == preference else { return }
                }
                if preference.includeImages {
                    configuration = nil
                    if viewModel.imageTranslationRequest == nil {
                        viewModel.startImageTranslation(target: target, sourceHint: source)
                    }
                    return
                }
                configuredRevision = viewModel.pageRevision
                if var current = configuration,
                   current.source == source, current.target == target {
                    current.invalidate()
                    configuration = current
                } else {
                    configuration = TranslationSession.Configuration(source: source, target: target)
                }
            }
            .translationTask(configuration) { session in
                await translateFollowingPage(using: session)
            }
    }

    @MainActor
    private func translateFollowingPage(using session: TranslationSession) async {
        let revision = configuredRevision
        guard !viewModel.isTranslatingPage,
              revision == viewModel.pageRevision,
              let preference = viewModel.requestedPageTranslation,
              revision > preference.startAfterPageRevision,
              !preference.includeImages, viewModel.imageTranslationRequest == nil,
              !viewModel.isPageTranslationApplied,
              let webView = viewModel.webView,
              let pageURL = webView.url?.absoluteString else { return }

        func isCurrent() -> Bool {
            !Task.isCancelled && revision == viewModel.pageRevision &&
                viewModel.requestedPageTranslation == preference && viewModel.imageTranslationRequest == nil &&
                viewModel.webView === webView && webView.url?.absoluteString == pageURL
        }
        let workID = UUID()
        viewModel.beginPageTranslationWork(workID)
        defer { viewModel.endPageTranslationWork(workID) }
        do {
            try await Task.sleep(for: .milliseconds(250))
            guard isCurrent() else { return }
            let snapshot = try await WebPageTranslationBridge.extract(from: webView)
            guard snapshot.pageURL == pageURL else { return }
            if let detected = snapshot.pageLanguage,
               !WebPageLanguageMatcher.representsSameLanguage(
                detected.minimalIdentifier, preference.sourceIdentifier
               ) {
                return
            }

            let fragments = WebTranslationSourceDetector.matchingFragments(
                snapshot.fragments,
                source: Locale.Language(identifier: preference.sourceIdentifier)
            )
            var translated: [(id: String, text: String)] = []
            for start in stride(from: 0, to: fragments.count, by: 24) {
                guard isCurrent() else { return }
                let batch = Array(fragments[start..<min(start + 24, fragments.count)])
                let requests = batch.map {
                    TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id)
                }
                let responses = try await session.translations(from: requests)
                translated.append(contentsOf: responses.enumerated().compactMap { index, response in
                    let identifier = response.clientIdentifier
                        ?? (batch.indices.contains(index) ? batch[index].id : nil)
                    return identifier.map { (id: $0, text: response.targetText) }
                })
                viewModel.updatePageTranslationProgress(workID, completed: start + batch.count, total: fragments.count)
            }
            guard isCurrent(), !translated.isEmpty else { return }
            try await WebPageTranslationBridge.apply(translated, snapshot: snapshot, to: webView)
            guard isCurrent() else { return }
            viewModel.recordAppleTranslation(source: Locale.Language(identifier: preference.sourceIdentifier),
                                             target: Locale.Language(identifier: preference.targetIdentifier),
                                             includeImages: false)
        } catch {
            webPageTranslationLogger.debug(
                "Follow-link translation skipped: \(String(reflecting: error), privacy: .public)"
            )
        }
    }
}

@available(iOS 18.0, *)
struct ImageTranslationRuntime: View {
    private struct Job {
        let request: WebImageTranslationRequest
        let snapshot: PageTranslationSnapshot
        let source: Locale.Language
        let firstRegions: [WebComicTextRegion]
        let translatePageText: Bool
    }

    @ObservedObject var viewModel: WebViewModel
    @State private var job: Job?
    @State private var configuration: TranslationSession.Configuration?
    @State private var runningID: UUID?

    var body: some View {
        Color.clear
            .task(id: viewModel.imageTranslationRequest?.id) {
                await prepare(viewModel.imageTranslationRequest)
            }
            .translationTask(configuration) { session in
                await run(using: session)
            }
    }

    @MainActor
    private func prepare(_ request: WebImageTranslationRequest?) async {
        if request == nil, let previous = job, let webView = viewModel.webView {
            await WebImageTranslationBridge.stopScanning(in: webView, token: previous.snapshot.token)
            guard viewModel.imageTranslationRequest == nil else { return }
        }
        job = nil
        if request == nil { configuration = nil }
        guard let request, let webView = viewModel.webView else { return }
        viewModel.beginPageTranslationWork(request.id)
        var scannerToken: String?
        do {
            // Let the app's translation panel dismiss before Apple presents
            // any language-pack confirmation above the browser.
            if request.sourceHint == nil { try await Task.sleep(for: .milliseconds(350)) }
            try check(request, on: webView)
            let snapshot = try await WebPageTranslationBridge.extract(from: webView, allowEmpty: true)
            scannerToken = snapshot.token
            try check(request, on: webView)
            viewModel.updatePageTranslationApplied(false)
            let pageSource = snapshot.pageLanguage
            let textSource = snapshot.fragments.isEmpty ? nil
                : WebTranslationSourceDetector.translationSource(pageSource, target: request.target)
            let fallback = textSource ?? WebTranslationSourceDetector.translationSource(request.sourceHint, target: request.target)
            let (source, firstRegions) = try await sampleSource(request, snapshot: snapshot, fallback: fallback, in: webView) {
                try await recognize($0, in: webView, snapshot: snapshot)
            }
            try await waitForRegionSelection(request, on: webView)
            viewModel.beginPageTranslationWork(request.id)
            guard await LanguageAvailability().status(from: source, to: request.target) != .unsupported else {
                throw TranslationError.unsupportedLanguagePairing
            }
            try check(request, on: webView)
            let translatePageText = pageSource == nil || WebTranslationSourceDetector.translationSource(
                pageSource, target: request.target
            ) != nil
            job = Job(request: request, snapshot: snapshot, source: source, firstRegions: firstRegions,
                      translatePageText: translatePageText)
            if var current = configuration, current.source == source, current.target == request.target {
                current.invalidate()
                configuration = current
            } else {
                configuration = TranslationSession.Configuration(source: source, target: request.target)
            }
        } catch {
            if let scannerToken { await WebImageTranslationBridge.stopScanning(in: webView, token: scannerToken) }
            viewModel.endPageTranslationWork(request.id)
            handleFailure(error, for: request)
        }
    }

    @MainActor
    func sampleSource(_ request: WebImageTranslationRequest, snapshot: PageTranslationSnapshot, fallback: Locale.Language?,
                      in webView: WKWebView,
                      recognize: (WebImageTranslationBridge.Candidate) async throws -> [WebComicTextRegion]) async throws
        -> (Locale.Language, [WebComicTextRegion]) {
        let sampleLimit = 6
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var sampledImages = 0
        var recentRegions: [[WebComicTextRegion]] = []

        // The page menu and the comic dialogue can use different languages.
        // A text fallback can start translation promptly. Without one, keep
        // watching for dialogue as the reader scrolls or images finish loading.
        while true {
            try await waitForRegionSelection(request, on: webView)
            if let fallback, sampledImages >= sampleLimit || ContinuousClock.now >= deadline {
                return (fallback, recentRegions.flatMap { $0 })
            }
            let images = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: snapshot)
            try await waitForRegionSelection(request, on: webView)
            guard let image = images.first else {
                if let fallback { return (fallback, recentRegions.flatMap { $0 }) }
                viewModel.endPageTranslationWork(request.id)
                try await WebImageTranslationBridge.waitForChanges(in: webView, snapshot: snapshot)
                continue
            }
            if fallback != nil { sampledImages += 1 }
            viewModel.beginPageTranslationWork(request.id)
            let recognized = try await recognize(image)
            guard !recognized.isEmpty else { continue }
            if recentRegions.count == sampleLimit { recentRegions.removeFirst() }
            recentRegions.append(recognized)
            let regions = recentRegions.flatMap { $0 }
            if let source = WebTranslationSourceDetector.translationSource(
                WebTranslationSourceDetector.imageLanguage(in: regions), target: request.target
            ) {
                return (source, regions)
            }
        }
    }

    @MainActor
    private func run(using session: TranslationSession) async {
        guard let job, viewModel.imageTranslationRequest == job.request,
              session.sourceLanguage == configuration?.source,
              session.targetLanguage == configuration?.target,
              runningID != job.request.id, let webView = viewModel.webView else { return }
        runningID = job.request.id
        defer {
            if runningID == job.request.id {
                runningID = nil
                viewModel.endPageTranslationWork(job.request.id)
            }
        }
        do {
            try await waitForRegionSelection(job.request, on: webView)
            let sample = job.snapshot.withImageRegions(job.firstRegions)
            try await apply(sample, job: job, session: session, on: webView, reportsFragmentProgress: true)
            let pageText = job.translatePageText
                ? WebTranslationSourceDetector.matchingFragments(job.snapshot.fragments, source: job.source)
                : []
            var textIndex = 0
            while true {
                try await waitForRegionSelection(job.request, on: webView)
                let images = try await WebImageTranslationBridge.nextImages(in: webView, snapshot: job.snapshot)
                try await waitForRegionSelection(job.request, on: webView)
                if let image = images.first {
                    viewModel.beginPageTranslationWork(job.request.id)
                    viewModel.updatePageTranslationProgress(job.request.id, completed: 0, total: 1)
                    try await translateImage(image, job: job, session: session, on: webView)
                }
                if textIndex < pageText.count {
                    viewModel.beginPageTranslationWork(job.request.id)
                    viewModel.updatePageTranslationProgress(job.request.id, completed: textIndex, total: pageText.count)
                    let end = min(textIndex + 24, pageText.count)
                    let text = PageTranslationSnapshot(token: job.snapshot.token, pageURL: job.snapshot.pageURL,
                                                       fragments: Array(pageText[textIndex..<end]), wasLimited: job.snapshot.wasLimited)
                    try await apply(text, job: job, session: session, on: webView)
                    textIndex = end
                    viewModel.updatePageTranslationProgress(job.request.id, completed: textIndex, total: pageText.count)
                } else if images.isEmpty {
                    viewModel.endPageTranslationWork(job.request.id)
                    try await WebImageTranslationBridge.waitForChanges(in: webView, snapshot: job.snapshot)
                }
            }
        } catch {
            handleFailure(error, for: job.request)
        }
    }

    @MainActor
    private func translateImage(_ image: WebImageTranslationBridge.Candidate, job: Job,
                                session: TranslationSession, on webView: WKWebView) async throws {
        let (batches, continuation) = AsyncStream.makeStream(of: WebComicRecognitionBatch.self)
        let producer = Task {
            defer { continuation.finish() }
            _ = try await recognize(image, in: webView, snapshot: job.snapshot, language: job.source) { batch in
                continuation.yield(batch)
            }
        }
        defer { producer.cancel() }
        for await batch in batches {
            try check(job.request, on: webView)
            if !batch.regions.isEmpty {
                try await apply(job.snapshot.withImageRegions(batch.regions), job: job, session: session, on: webView)
            }
            viewModel.updatePageTranslationProgress(job.request.id, completed: batch.completedTiles, total: batch.totalTiles)
        }
        try await producer.value
    }

    @MainActor
    private func apply(_ snapshot: PageTranslationSnapshot, job: Job, session: TranslationSession,
                       on webView: WKWebView, reportsFragmentProgress: Bool = false) async throws {
        for start in stride(from: 0, to: snapshot.fragments.count, by: 24) {
            try check(job.request, on: webView)
            let fragments = snapshot.fragments[start..<min(start + 24, snapshot.fragments.count)]
            let batch: [PageTranslationFragment] = fragments.compactMap { fragment in
                guard !snapshot.imageRegions.isEmpty else { return fragment }
                return WebComicTranslationInput.text(fragment.text, source: job.source).map {
                    PageTranslationFragment(id: fragment.id, text: $0)
                }
            }
            guard !batch.isEmpty else { continue }
            let requests = batch.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id) }
            let translations: [(id: String, text: String)]
            do {
                let responses = try await session.translations(from: requests)
                translations = responses.compactMap { response in
                    response.clientIdentifier.map { ($0, response.targetText) }
                }
            } catch {
                try check(job.request, on: webView)
                guard !isTranslationCancellation(error),
                      await LanguageAvailability().status(from: job.source, to: job.request.target) == .installed else {
                    throw error
                }
                var recovered: [(id: String, text: String)] = []
                for fragment in batch {
                    try check(job.request, on: webView)
                    do {
                        recovered.append((fragment.id, try await session.translate(fragment.text).targetText))
                    } catch {
                        if isTranslationCancellation(error) { throw error }
                    }
                }
                translations = recovered
            }
            guard !translations.isEmpty else { continue }
            try check(job.request, on: webView)
            let applied = try await WebPageTranslationBridge.apply(translations, snapshot: snapshot, to: webView,
                                                                  allowNoChanges: true)
            try check(job.request, on: webView)
            if applied, !viewModel.isPageTranslationApplied {
                viewModel.recordAppleTranslation(source: job.source, target: job.request.target, includeImages: true)
            }
            if reportsFragmentProgress {
                viewModel.updatePageTranslationProgress(job.request.id, completed: start + fragments.count,
                                                          total: snapshot.fragments.count)
            }
        }
    }

    @MainActor
    private func recognize(_ image: WebImageTranslationBridge.Candidate, in webView: WKWebView,
                           snapshot: PageTranslationSnapshot, language: Locale.Language? = nil,
                           onBatch: (@Sendable (WebComicRecognitionBatch) -> Void)? = nil) async throws -> [WebComicTextRegion] {
        do {
            return try await WebImageTranslationBridge.recognize(image, in: webView, pageURL: snapshot.pageURL,
                                                                 language: language, onBatch: onBatch)
        } catch {
            try Task.checkCancellation()
            webPageTranslationLogger.debug("Skipping unreadable translation image: \(String(reflecting: type(of: error)), privacy: .public)")
            return []
        }
    }

    @MainActor
    private func waitForRegionSelection(_ request: WebImageTranslationRequest, on webView: WKWebView) async throws {
        while viewModel.regionTranslationRequest != nil {
            try check(request, on: webView)
            try await Task.sleep(for: .milliseconds(250))
        }
        try check(request, on: webView)
    }

    @MainActor
    private func check(_ request: WebImageTranslationRequest, on webView: WKWebView) throws {
        try Task.checkCancellation()
        guard viewModel.imageTranslationRequest == request, viewModel.webView === webView,
              webView.url == request.url else { throw CancellationError() }
    }

    @MainActor
    private func handleFailure(_ error: Error, for request: WebImageTranslationRequest) {
        guard !Task.isCancelled, viewModel.imageTranslationRequest == request else { return }
        if isTranslationCancellation(error) {
            viewModel.cancelImageTranslation()
        } else if case WebPageTranslationError.stalePage = error {
            viewModel.cancelImageTranslation()
        } else {
            viewModel.reportImageTranslationFailure(error, for: request)
        }
    }
}

@available(iOS 18.0, *)
func isTranslationCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    let cocoaError = error as NSError
    if cocoaError.domain == NSCocoaErrorDomain,
       cocoaError.code == CocoaError.userCancelled.rawValue { return true }
    if #available(iOS 26.0, *), TranslationError.alreadyCancelled ~= error { return true }
    return false
}

struct TranslationLanguagePicker: View {
    let targets: [WebTranslationTarget]
    @Binding var selection: String
    var titleKey = "web_translate_target"
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var filteredTargets: [WebTranslationTarget] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return targets }
        return targets.filter {
            $0.title.localizedCaseInsensitiveContains(normalized)
                || $0.id.localizedCaseInsensitiveContains(normalized)
        }
    }

    var body: some View {
        List(filteredTargets) { target in
            Button {
                selection = target.id
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    Text(target.flag)
                        .font(.title3)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(target.title)
                            .foregroundStyle(.primary)
                        Text(target.id)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if target.id == selection {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .navigationTitle(LanguageManager.shared.localizedString(titleKey))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            prompt: LanguageManager.shared.localizedString("search")
        )
    }
}

@available(iOS 18.0, *)
private struct SystemWebPageTranslationView: View {
    let webView: WKWebView?
    let pageURL: URL?
    let onOpenURL: (URL) -> Void
    let onAppleTranslationApplied: (Locale.Language, Locale.Language, Bool) -> Void
    let onGoogleTranslationOpened: (String) -> Void
    let onRestore: () -> Void
    let onStartImageTranslation: ((Locale.Language) -> Void)?
    let onStartRegionTranslation: ((Locale.Language) -> Void)?
    let onStopImageTranslation: (() -> Void)?
    let onTranslationWorkChanged: ((UUID, Bool) -> Void)?
    let onTranslationProgress: ((UUID, Int, Int) -> Void)?
    let isImageTranslationActive: Bool
    let canStartRegionTranslation: Bool
    let isPageTranslationApplied: Bool
    let preferencePage: WebTranslationRules.Page?
    let currentChoice: WebTranslationRules.Rule?
    let usesAppDefault: Bool
    let followsLinks: Binding<Bool>
    @State private var didLoadChoice = false
    @AppStorage(WebTranslationRules.storageKey) private var storedRules: Data?

    @Environment(\.dismiss) private var dismiss
    @State private var provider = WebTranslationProvider.defaultProvider
    @State private var appleTargets: [WebTranslationTarget] = []
    @State private var googleTargets: [WebTranslationTarget] = []
    @State private var selectedAppleTargetID = ""
    @State private var selectedGoogleTargetID = ""
    @AppStorage("web_translation_include_images") private var includeImages = false
    @AppStorage(WebTranslationPreferences.regionShortcutKey) private var showsRegionShortcut = false
    @AppStorage(WebTranslationPreferences.regionTargetKey) private var regionTargetID = ""
    @State private var configuration: TranslationSession.Configuration?
    @State private var pendingSnapshot: PageTranslationSnapshot?
    @State private var activeRequestID: UUID?
    @State private var executingRequestID: UUID?
    @State private var activeSession: TranslationSession?
    @State private var analysisTask: Task<Void, Never>?
    @State private var isLoadingAppleLanguages = true
    @State private var isTranslating = false
    @State private var didTranslate = false
    @State private var translatedFragmentCount = 0
    @State private var totalFragmentCount = 0
    @State private var translationPhase = WebTranslationProgressPhase.analyzing
    @State private var languagePackRequiresDownload = false
    @State private var languagePackPrepared = false
    @State private var failure: (message: String, offersImageTranslation: Bool)?

    private var currentTargets: [WebTranslationTarget] {
        provider == .apple ? appleTargets : googleTargets
    }

    private var selectedTargetID: Binding<String> {
        Binding(
            get: { provider == .apple ? selectedAppleTargetID : selectedGoogleTargetID },
            set: { value in
                let previous = provider == .apple ? selectedAppleTargetID : selectedGoogleTargetID
                WebTranslationRules.selectTarget(value, provider: provider, on: preferencePage, replacing: previous)
                if provider == .apple {
                    selectedAppleTargetID = value
                } else {
                    selectedGoogleTargetID = value
                }
            }
        )
    }

    private var selectedTarget: WebTranslationTarget? {
        currentTargets.first { $0.id == selectedTargetID.wrappedValue }
    }

    private var regionTarget: WebTranslationTarget? {
        if provider == .apple { return selectedTarget }
        if let selectedTarget,
           let match = WebTranslationLanguageCatalog.matchingAppleTarget(for: selectedTarget.id, in: appleTargets) {
            return match
        }
        return appleTargets.first { $0.id == selectedAppleTargetID }
    }

    private var canTranslateCurrentPage: Bool {
        guard let selectedTarget else { return false }
        switch provider {
        case .apple:
            return webView != nil && selectedTarget.appleLanguage != nil
        case .google:
            return googleTranslationURL(pageURL: pageURL, target: selectedTarget.id) != nil
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Text(LanguageManager.shared.localizedString("web_translate"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        Menu {
                            Picker("", selection: $provider) {
                                ForEach(WebTranslationProvider.availableCases) { item in
                                    Label(item.compactTitle, systemImage: item.systemImage)
                                        .tag(item)
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: provider.systemImage)
                                Text(provider.compactTitle)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .accessibilityIdentifier("browser.translate.provider")
                    }
                    .disabled(isTranslating)

                    if isLoadingAppleLanguages && provider == .apple {
                        HStack {
                            Text(LanguageManager.shared.localizedString("web_translate_target"))
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    } else if !currentTargets.isEmpty {
                        NavigationLink {
                            TranslationLanguagePicker(targets: currentTargets, selection: selectedTargetID)
                        } label: {
                            HStack {
                                Text(LanguageManager.shared.localizedString("web_translate_target"))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.78)
                                    .layoutPriority(1)
                                Spacer(minLength: 12)
                                HStack(spacing: 5) {
                                    if let selectedTarget {
                                        Text(selectedTarget.flag)
                                            .accessibilityHidden(true)
                                    }
                                    Text(selectedTarget?.title ?? selectedTargetID.wrappedValue)
                                        .lineLimit(1)
                                }
                                .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(isTranslating)
                    }
                    if let preferencePage, let selectedTarget {
                        TranslationPreferenceLink(page: preferencePage,
                            choice: .init(provider: provider, target: selectedTarget.id,
                                          includeImages: provider == .apple && includeImages ? true : nil),
                            followsLinks: followsLinks)
                            .disabled(isTranslating)
                    }
                    if provider == .apple, onStartImageTranslation != nil {
                        let title = LanguageManager.shared.localizedString("web_translate_image_text")
                        Button {
                            includeImages.toggle()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: includeImages ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(includeImages ? Color.themePrimary : .secondary)
                                Text(title)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityRepresentation { Toggle(title, isOn: $includeImages) }
                        .accessibilityIdentifier("browser.translate.imageText")
                        .disabled(isTranslating || selectedTarget?.appleLanguage == nil)
                    }
                } footer: {
                    Text(LanguageManager.shared.localizedString("web_translate_target_desc"))
                }

                Section {
                    Button {
                        performTranslation()
                    } label: {
                        translationRow(provider: provider)
                    }
                    .disabled(
                        isTranslating
                            || !canTranslateCurrentPage
                    )
                    .buttonStyle(.plain)
                    .opacity((isTranslating || !canTranslateCurrentPage) ? 0.52 : 1)

                    if let onStartRegionTranslation {
                        regionTranslationRow(onStart: onStartRegionTranslation)
                    }

                    if isTranslating {
                        VStack(alignment: .leading, spacing: 14) {
                            if translationPhase == .analyzing {
                                HStack(spacing: 10) {
                                    ProgressView().controlSize(.small)
                                    Text(LanguageManager.shared.localizedString(
                                        includeImages ? "web_translate_image_text" : "web_translate_target_desc"
                                    ))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            if languagePackRequiresDownload {
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "character.book.closed")
                                            .foregroundStyle(Color.themePrimary)
                                        Text(
                                            "\(LanguageManager.shared.localizedString("download")) · "
                                                + (selectedTarget?.title ?? selectedTargetID.wrappedValue)
                                        )
                                        .font(.subheadline.weight(.medium))
                                        Spacer()
                                        if languagePackPrepared {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.green)
                                        } else {
                                            ProgressView().controlSize(.small)
                                        }
                                    }
                                    Text(LanguageManager.shared.localizedString("web_translate_system_desc"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .accessibilityElement(children: .combine)
                            }

                            if totalFragmentCount > 0 {
                                VStack(alignment: .leading, spacing: 7) {
                                    ProgressView(
                                        value: Double(translatedFragmentCount),
                                        total: Double(max(totalFragmentCount, 1))
                                    )
                                    .tint(translationPhase == .translating ? provider.tint : .secondary)
                                    HStack {
                                        Text(LanguageManager.shared.localizedString("web_translate"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("\(translatedFragmentCount) / \(totalFragmentCount)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .padding(.vertical, 2)

                        Button(role: .cancel) {
                            cancelTranslation()
                        } label: {
                            Label(LanguageManager.shared.localizedString("cancel"), systemImage: "xmark.circle")
                        }
                    }
                }

                if provider == .apple, isImageTranslationActive {
                    Section {
                        Button(role: .cancel) { onStopImageTranslation?() } label: {
                            Label(LanguageManager.shared.localizedString("cancel"),
                                  systemImage: "xmark.circle")
                        }
                    } header: {
                        Text(LanguageManager.shared.localizedString("web_translate_image_text"))
                    }
                }

                if didTranslate || isPageTranslationApplied {
                    Section {
                        Button {
                            restoreOriginalPage()
                        } label: {
                            Label(LanguageManager.shared.localizedString("web_translate_restore"), systemImage: "arrow.uturn.backward")
                        }
                        .disabled(isTranslating)
                    }
                }
            }
            .navigationTitle(LanguageManager.shared.localizedString("web_translate"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LanguageManager.shared.localizedString("done")) {
                        cancelTranslation()
                        dismiss()
                    }
                }
            }
            // Apple's language-pack confirmation temporarily covers this view
            // and can trigger onDisappear. Cancellation therefore belongs only
            // to explicit Done/Cancel actions; cancelling on disappearance
            // closes the system sheet and creates a presentation loop.
            .interactiveDismissDisabled(isTranslating)
            .translationTask(configuration) { session in
                await translate(using: session)
            }
            .task {
                if !didLoadChoice {
                    didLoadChoice = true
                    if !usesAppDefault {
                        selectedAppleTargetID = UserDefaults.standard.string(forKey: WebTranslationPreferences.appleTargetKey) ?? ""
                        selectedGoogleTargetID = UserDefaults.standard.string(forKey: WebTranslationPreferences.googleTargetKey) ?? ""
                    }
                    if isGoogleTranslationPageURL(pageURL) { provider = .google }
                    applyChoice(WebTranslationRules.panelChoice(page: preferencePage, current: currentChoice))
                }
                googleTargets = WebTranslationLanguageCatalog.googleTargets()
                selectedGoogleTargetID = validTargetID(
                    selectedGoogleTargetID,
                    in: googleTargets
                )
                let hasAppliedSystemTranslation = await WebPageTranslationBridge
                    .hasAppliedTranslation(on: webView)
                didTranslate = isGoogleTranslationPageURL(pageURL)
                    || hasAppliedSystemTranslation
                if WebTranslationProvider.availableCases.contains(.apple) {
                    await loadAppleLanguages()
                } else {
                    isLoadingAppleLanguages = false
                }
            }
            .onCompatibleChange(of: storedRules) { old, new in
                guard !isTranslating, let preferencePage else { return }
                let previous = preferencePage.match(in: old.flatMap { try? WebTranslationRules.decode($0) } ?? [:])
                let next = preferencePage.match(in: new.flatMap { try? WebTranslationRules.decode($0) } ?? [:])
                if previous != next { applyChoice(next) }
            }
            .onCompatibleChange(of: selectedAppleTargetID) { _, _ in
                guard !isTranslating else { return }
                configuration = nil
                activeSession = nil
            }
            .alert(
                LanguageManager.shared.localizedString(failure?.offersImageTranslation == true
                    ? "web_translate" : "web_translate_failed"),
                isPresented: Binding(
                    get: { failure != nil },
                    set: { if !$0 { failure = nil } }
                ),
                presenting: failure
            ) { failure in
                if failure.offersImageTranslation,
                   let target = selectedTarget?.appleLanguage, let onStartImageTranslation {
                    Button(LanguageManager.shared.localizedString("web_translate_image_text")) {
                        dismiss()
                        onStartImageTranslation(target)
                    }
                }
                Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
            } message: { failure in
                Text(failure.message)
            }
        }
    }

    private func translationRow(
        provider: WebTranslationProvider
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            translationRowIcon(provider.systemImage, tint: provider.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(LanguageManager.shared.localizedString(provider.titleKey))
                    .foregroundStyle(.primary)
                Text(LanguageManager.shared.localizedString(provider.descriptionKey))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func regionTranslationRow(onStart: @escaping (Locale.Language) -> Void) -> some View {
        let isWebPage = pageURL.map(WebContextLinkPreview.supports) == true
        let target = regionTarget
        let showsRegionLanguage = provider == .google && target.map { target in
            selectedTarget.map { !WebPageLanguageMatcher.representsSameLanguage($0.id, target.id) } ?? true
        } == true
        return HStack(spacing: 0) {
            Button {
                guard let target, let language = target.appleLanguage else { return }
                regionTargetID = target.id
                dismiss()
                onStart(language)
            } label: {
                HStack(spacing: 12) {
                    translationRowIcon("lasso", tint: WebTranslationProvider.apple.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LanguageManager.shared.localizedString("web_translate_region"))
                            .foregroundStyle(.primary)
                        if showsRegionLanguage, let target {
                            Text(target.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    if provider == .google {
                        Text("Apple").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: AppControlMetrics.minimumHitSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isTranslating || target?.appleLanguage == nil || !canStartRegionTranslation || !isWebPage)
            .accessibilityIdentifier("browser.translate.region")

            Button {
                if let target { regionTargetID = target.id }
                showsRegionShortcut.toggle()
            } label: {
                Image(systemName: showsRegionShortcut ? "pin.fill" : "pin")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(showsRegionShortcut ? Color.themePrimary : .secondary)
                    .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LanguageManager.shared.localizedString(
                showsRegionShortcut ? "web_translate_region_shortcut_hide" : "web_translate_region_shortcut_pin"
            ))
            .accessibilityIdentifier("browser.translate.region.pin")
            .disabled(target?.appleLanguage == nil)
        }
    }

    private func translationRowIcon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 34, height: 34)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }

    private func applyChoice(_ rule: WebTranslationRules.Rule?) {
        guard let rule, WebTranslationProvider.availableCases.contains(rule.provider) else { return }
        provider = rule.provider
        if rule.provider == .apple { selectedAppleTargetID = rule.target }
        else { selectedGoogleTargetID = rule.target }
    }

    private func loadAppleLanguages() async {
        let languages = await LanguageAvailability().supportedLanguages
        guard !Task.isCancelled else { return }
        appleTargets = WebTranslationLanguageCatalog.appleTargets(from: languages)
        selectedAppleTargetID = validTargetID(selectedAppleTargetID, in: appleTargets)
        isLoadingAppleLanguages = false
    }

    private func validTargetID(
        _ savedTargetID: String,
        in targets: [WebTranslationTarget]
    ) -> String {
        WebTranslationLanguageCatalog.resolvedTargetID(savedTargetID, in: targets) ?? ""
    }

    private func performTranslation() {
        switch provider {
        case .apple:
            beginSystemTranslation()
        case .google:
            openGoogleTranslation()
        }
    }

    private func beginSystemTranslation() {
        guard !isTranslating,
              let target = selectedTarget?.appleLanguage else { return }
        if includeImages, let onStartImageTranslation {
            dismiss()
            onStartImageTranslation(target)
            return
        }
        onStopImageTranslation?()
        let requestID = UUID()
        activeRequestID = requestID
        executingRequestID = nil
        isTranslating = true
        onTranslationWorkChanged?(requestID, true)
        translatedFragmentCount = 0
        totalFragmentCount = 0
        translationPhase = .analyzing
        languagePackRequiresDownload = false
        languagePackPrepared = false

        analysisTask = Task { @MainActor in
            do {
                let snapshot = try await WebPageTranslationBridge.extract(from: webView)
                guard activeRequestID == requestID, !Task.isCancelled else { return }
                translatedFragmentCount = 0
                totalFragmentCount = 0
                didTranslate = false

                guard let source = WebTranslationSourceDetector.translationSource(snapshot.pageLanguage, target: target) else {
                    throw WebPageTranslationError.noText
                }
                let status = await LanguageAvailability().status(from: source, to: target)
                guard status != .unsupported else {
                    throw TranslationError.unsupportedLanguagePairing
                }
                guard activeRequestID == requestID, !Task.isCancelled else { return }
                languagePackRequiresDownload = status == .supported
                languagePackPrepared = status == .installed
                translationPhase = languagePackRequiresDownload
                    ? .preparingLanguagePack
                    : .translating

                let fragments = WebTranslationSourceDetector.matchingFragments(
                    snapshot.fragments,
                    source: source
                )
                guard !fragments.isEmpty else { throw WebPageTranslationError.noText }

                let preparedSnapshot = PageTranslationSnapshot(
                    token: snapshot.token,
                    pageURL: snapshot.pageURL,
                    fragments: fragments,
                    wasLimited: snapshot.wasLimited,
                    imageRegions: snapshot.imageRegions
                )
                webPageTranslationLogger.debug(
                    "Prepared webpage translation source=\(source.minimalIdentifier, privacy: .public) fragments=\(fragments.count, privacy: .public) extracted=\(snapshot.fragments.count, privacy: .public)"
                )

                pendingSnapshot = preparedSnapshot
                totalFragmentCount = fragments.count
                var nextConfiguration = TranslationSession.Configuration(source: source, target: target)
                if var currentConfiguration = configuration,
                   currentConfiguration.source == nextConfiguration.source,
                   currentConfiguration.target == nextConfiguration.target {
                    currentConfiguration.invalidate()
                    nextConfiguration = currentConfiguration
                }
                configuration = nextConfiguration
            } catch is CancellationError {
                finishCancelledTranslation(requestID: requestID)
            } catch {
                finishFailedTranslation(error, requestID: requestID)
            }
        }
    }

    @MainActor
    private func translate(using session: TranslationSession) async {
        guard let requestID = activeRequestID,
              let snapshot = pendingSnapshot,
              session.targetLanguage == configuration?.target,
              isTranslating,
              executingRequestID != requestID else { return }
        executingRequestID = requestID
        activeSession = session

        do {
            var isWaitingForLanguagePack = languagePackRequiresDownload
            if #available(iOS 26.0, *) {
                isWaitingForLanguagePack = !(await session.isReady)
                languagePackRequiresDownload = isWaitingForLanguagePack
            }
            if isWaitingForLanguagePack {
                translationPhase = .preparingLanguagePack
                languagePackPrepared = false
            } else {
                languagePackPrepared = true
                translationPhase = .translating
            }

            // Translation calls request missing language models themselves.
            // Avoid prepareTranslation() here: it is intended for prefetching
            // before translation and creates a second system-presentation
            // lifecycle when the person has already started translating.

            var translated: [(id: String, text: String)] = []
            var processedCount = 0
            for batch in batches(from: snapshot.fragments) {
                guard activeRequestID == requestID, !Task.isCancelled else {
                    throw CancellationError()
                }
                translated.append(contentsOf: try await translateBatch(batch, using: session))
                if isWaitingForLanguagePack {
                    isWaitingForLanguagePack = false
                    languagePackPrepared = true
                    translationPhase = .translating
                }
                processedCount += batch.count
                translatedFragmentCount = min(processedCount, snapshot.fragments.count)
                onTranslationProgress?(requestID, translatedFragmentCount, snapshot.fragments.count)
            }

            guard activeRequestID == requestID,
                  !translated.isEmpty,
                  !Task.isCancelled else {
                throw CancellationError()
            }
            try await WebPageTranslationBridge.apply(translated, snapshot: snapshot, to: webView)
            guard activeRequestID == requestID else { return }
            if let source = configuration?.source, let target = configuration?.target {
                onAppleTranslationApplied(source, target, false)
            }

            isTranslating = false
            onTranslationWorkChanged?(requestID, false)
            didTranslate = true
            activeRequestID = nil
            executingRequestID = nil
            pendingSnapshot = nil
            activeSession = nil
            analysisTask = nil
            HapticsManager.success()
        } catch is CancellationError {
            finishCancelledTranslation(requestID: requestID)
        } catch {
            finishFailedTranslation(error, requestID: requestID)
        }
    }

    private func batches(from fragments: [PageTranslationFragment]) -> [[PageTranslationFragment]] {
        var result: [[PageTranslationFragment]] = []
        var current: [PageTranslationFragment] = []
        var characters = 0

        for fragment in fragments {
            if !current.isEmpty && (current.count >= 24 || characters + fragment.text.count > 8_000) {
                result.append(current)
                current = []
                characters = 0
            }
            current.append(fragment)
            characters += fragment.text.count
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private func translateBatch(
        _ batch: [PageTranslationFragment],
        using session: TranslationSession
    ) async throws -> [(id: String, text: String)] {
        let requests = batch.map {
            TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id)
        }
        do {
            let responses = try await session.translations(from: requests)
            return responses.enumerated().compactMap { index, response in
                let identifier = response.clientIdentifier
                    ?? (batch.indices.contains(index) ? batch[index].id : nil)
                return identifier.map { (id: $0, text: response.targetText) }
            }
        } catch {
            guard !isTranslationCancellation(error) else { throw error }

            // Do not retry every fragment while the system is still waiting
            // for language assets or the person declined the download. Doing
            // so can request the same system confirmation many times.
            if languagePackRequiresDownload && !languagePackPrepared {
                guard let source = session.sourceLanguage,
                      let target = session.targetLanguage,
                      await LanguageAvailability().status(from: source, to: target) == .installed else {
                    throw error
                }
                languagePackPrepared = true
                translationPhase = .translating
            }

            // Real webpages occasionally contain an isolated label in another
            // language. One such node must not make the whole page fail.
            var recovered: [(id: String, text: String)] = []
            var firstError: Error?
            for fragment in batch {
                guard !Task.isCancelled else { throw CancellationError() }
                do {
                    let response = try await session.translate(fragment.text)
                    recovered.append((id: fragment.id, text: response.targetText))
                } catch {
                    if isTranslationCancellation(error) { throw error }
                    firstError = firstError ?? error
                }
            }
            guard !recovered.isEmpty else { throw firstError ?? error }
            return recovered
        }
    }

    private func cancelTranslation() {
        guard isTranslating || activeRequestID != nil else { return }
        if let activeRequestID { onTranslationWorkChanged?(activeRequestID, false) }
        analysisTask?.cancel()
        analysisTask = nil
        if #available(iOS 26.0, *) {
            activeSession?.cancel()
        }
        activeRequestID = nil
        executingRequestID = nil
        pendingSnapshot = nil
        activeSession = nil
        configuration = nil
        isTranslating = false
        translatedFragmentCount = 0
        totalFragmentCount = 0
        translationPhase = .analyzing
        languagePackRequiresDownload = false
        languagePackPrepared = false
    }

    private func finishCancelledTranslation(requestID: UUID) {
        guard activeRequestID == requestID else { return }
        onTranslationWorkChanged?(requestID, false)
        analysisTask = nil
        activeRequestID = nil
        executingRequestID = nil
        pendingSnapshot = nil
        activeSession = nil
        configuration = nil
        isTranslating = false
        translationPhase = .analyzing
        languagePackRequiresDownload = false
        languagePackPrepared = false
    }

    private func finishFailedTranslation(_ error: Error, requestID: UUID) {
        guard activeRequestID == requestID else { return }
        onTranslationWorkChanged?(requestID, false)
        analysisTask = nil
        activeRequestID = nil
        executingRequestID = nil
        pendingSnapshot = nil
        activeSession = nil
        configuration = nil
        isTranslating = false
        translatedFragmentCount = 0
        totalFragmentCount = 0
        translationPhase = .analyzing
        languagePackRequiresDownload = false
        languagePackPrepared = false
        let nsError = error as NSError
        webPageTranslationLogger.error(
            "Translation failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) error=\(String(reflecting: error), privacy: .public)"
        )
        if case WebPageTranslationError.noText = error, onStartImageTranslation != nil {
            failure = (error.localizedDescription, true)
        } else {
            failure = (translationErrorMessage(error), false)
            HapticsManager.error()
        }
    }

    private func translationErrorMessage(_ error: Error) -> String {
        let nsError = error as NSError
        var details = [error.localizedDescription]
        if let reason = nsError.localizedFailureReason,
           !reason.isEmpty,
           !details.contains(reason) {
            details.append(reason)
        }
        if let suggestion = nsError.localizedRecoverySuggestion,
           !suggestion.isEmpty,
           !details.contains(suggestion) {
            details.append(suggestion)
        }
        return details.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func restoreOriginalPage() {
        if let pageURL,
           isGoogleTranslationPageURL(pageURL),
           let sourceURL = googleTranslationSourcePageURL(from: pageURL) {
            onRestore()
            onOpenURL(sourceURL)
            HapticsManager.success()
            dismiss()
            return
        }

        onStopImageTranslation?()
        Task { @MainActor in
            do {
                try await WebPageTranslationBridge.restore(on: webView)
                onRestore()
                didTranslate = false
                HapticsManager.success()
            } catch {
                failure = (error.localizedDescription, false)
            }
        }
    }

    private func openGoogleTranslation() {
        guard let target = selectedTarget,
              let url = googleTranslationURL(pageURL: pageURL, target: target.id) else { return }
        onGoogleTranslationOpened(target.id)
        onOpenURL(url)
        dismiss()
    }
}

private struct LegacyWebPageTranslationView: View {
    let pageURL: URL?
    let onOpenURL: (URL) -> Void
    let onGoogleTranslationOpened: (String) -> Void
    let onRestore: () -> Void
    let preferencePage: WebTranslationRules.Page?
    let currentChoice: WebTranslationRules.Rule?
    let usesAppDefault: Bool
    let followsLinks: Binding<Bool>
    @State private var didLoadChoice = false
    @AppStorage(WebTranslationRules.storageKey) private var storedRules: Data?

    @Environment(\.dismiss) private var dismiss
    @State private var targets: [WebTranslationTarget] = []
    @State private var selectedTargetID = ""

    private var canOpenGoogleTranslation: Bool {
        googleTranslationURL(pageURL: pageURL, target: selectedTargetID) != nil
    }

    private var isTranslatedPage: Bool {
        isGoogleTranslationPageURL(pageURL)
    }

    var body: some View {
        NavigationStack {
            List {
                if !targets.isEmpty {
                    NavigationLink {
                        TranslationLanguagePicker(targets: targets, selection: Binding(
                            get: { selectedTargetID },
                            set: { id in
                                WebTranslationRules.selectTarget(id, provider: .google, on: preferencePage,
                                                                 replacing: selectedTargetID)
                                selectedTargetID = id
                            }
                        ))
                    } label: {
                        HStack {
                            Text(LanguageManager.shared.localizedString("web_translate_target"))
                            Spacer(minLength: 12)
                            let selectedTarget = targets.first { $0.id == selectedTargetID }
                            HStack(spacing: 5) {
                                if let selectedTarget {
                                    Text(selectedTarget.flag)
                                        .accessibilityHidden(true)
                                }
                                Text(selectedTarget?.title ?? selectedTargetID)
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                if let preferencePage, !selectedTargetID.isEmpty {
                    TranslationPreferenceLink(page: preferencePage,
                        choice: .init(provider: .google, target: selectedTargetID), followsLinks: followsLinks)
                }

                Section {
                    Label {
                        Text(LanguageManager.shared.localizedString("web_translate_system_requires_ios18"))
                            .font(.footnote)
                    } icon: {
                        Image(systemName: "character.book.closed.fill").foregroundStyle(.secondary)
                    }

                    Button {
                        guard let url = googleTranslationURL(pageURL: pageURL, target: selectedTargetID) else { return }
                        onGoogleTranslationOpened(selectedTargetID)
                        onOpenURL(url)
                        dismiss()
                    } label: {
                        Label(LanguageManager.shared.localizedString("web_translate_google"), systemImage: "globe")
                    }
                    .disabled(!canOpenGoogleTranslation)
                }

                if isTranslatedPage {
                    Section {
                        Button {
                            guard let pageURL,
                                  let sourceURL = googleTranslationSourcePageURL(from: pageURL) else {
                                return
                            }
                            onRestore()
                            onOpenURL(sourceURL)
                            dismiss()
                        } label: {
                            Label(
                                LanguageManager.shared.localizedString("web_translate_restore"),
                                systemImage: "arrow.uturn.backward"
                            )
                        }
                    }
                }
            }
            .navigationTitle(LanguageManager.shared.localizedString("web_translate"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LanguageManager.shared.localizedString("done")) { dismiss() }
                }
            }
            .task {
                guard !didLoadChoice else { return }
                didLoadChoice = true
                if let rule = WebTranslationRules.panelChoice(page: preferencePage, current: currentChoice),
                   rule.provider == .google {
                    selectedTargetID = rule.target
                } else if !usesAppDefault {
                    selectedTargetID = UserDefaults.standard.string(forKey: WebTranslationPreferences.googleTargetKey) ?? ""
                }
                targets = WebTranslationLanguageCatalog.googleTargets()
                let requestedTargetID = selectedTargetID.isEmpty
                    ? WebTranslationLanguageCatalog.preferredIdentifier
                    : selectedTargetID
                selectedTargetID = WebTranslationLanguageCatalog.bestMatch(
                    for: requestedTargetID,
                    in: targets
                ) ?? targets.first?.id ?? "en"
            }
            .onCompatibleChange(of: storedRules) { _, _ in
                if let rule = preferencePage?.match(in: WebTranslationRules.read()), rule.provider == .google {
                    selectedTargetID = rule.target
                }
            }
        }
    }
}

func googleTranslationURL(pageURL: URL?, target: String) -> URL? {
    guard let pageURL,
          ["http", "https"].contains(pageURL.scheme?.lowercased() ?? ""),
          let sourcePageURL = googleTranslationSourcePageURL(from: pageURL),
          var components = URLComponents(string: "https://translate.google.com/translate") else { return nil }
    let googleTarget: String
    switch target.lowercased() {
    case "zh-hans", "zh-cn", "zh": googleTarget = "zh-CN"
    case "zh-hant", "zh-tw", "zh-hk": googleTarget = "zh-TW"
    default: googleTarget = target
    }
    components.queryItems = [
        URLQueryItem(name: "sl", value: "auto"),
        URLQueryItem(name: "tl", value: googleTarget),
        URLQueryItem(name: "u", value: sourcePageURL.absoluteString)
    ]
    return components.url
}

func isGoogleTranslationPageURL(_ pageURL: URL?) -> Bool {
    guard let host = pageURL?.host?.lowercased() else { return false }
    return host == "translate.google.com"
        || host == "translate.googleusercontent.com"
        || host.hasSuffix(".translate.goog")
}

func googleTranslationSourcePageURL(from pageURL: URL) -> URL? {
    guard var components = URLComponents(url: pageURL, resolvingAgainstBaseURL: false),
          let host = components.host?.lowercased() else { return nil }

    if host == "translate.google.com" || host == "translate.googleusercontent.com" {
        guard let source = components.queryItems?.first(where: { $0.name == "u" })?.value,
              let sourceURL = URL(string: source),
              ["http", "https"].contains(sourceURL.scheme?.lowercased() ?? ""),
              sourceURL.host != nil else { return nil }
        return sourceURL
    }

    if host.hasSuffix(".translate.goog") {
        let encodedHost = String(host.dropLast(".translate.goog".count))
        var decodedHost = ""
        var index = encodedHost.startIndex
        while index < encodedHost.endIndex {
            if encodedHost[index] == "-" {
                let next = encodedHost.index(after: index)
                if next < encodedHost.endIndex, encodedHost[next] == "-" {
                    decodedHost.append("-")
                    index = encodedHost.index(after: next)
                } else {
                    decodedHost.append(".")
                    index = next
                }
            } else {
                decodedHost.append(encodedHost[index])
                index = encodedHost.index(after: index)
            }
        }
        guard decodedHost.contains(".") else { return nil }
        components.host = decodedHost
        components.queryItems = components.queryItems?.filter {
            !$0.name.hasPrefix("_x_tr_")
        }
        return components.url
    }

    return pageURL
}
