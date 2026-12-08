import WebKit

struct AdBlockService {
    static let hidingScriptPrefix = "/* SouloAdHiding v2 */"

    static func isMTYYBottomAdRedirect(_ url: URL, from source: URL?) -> Bool {
        guard let sourceHost = source?.host?.lowercased(),
              sourceHost == "mtyy5.com" || sourceHost.hasSuffix(".mtyy5.com"),
              url.scheme == "https", url.port == 902, url.path == "/cc/1244",
              let host = url.host?.lowercased(), host.hasSuffix("1244c.hcxftcl.com") else { return false }
        let prefix = host.dropLast("1244c.hcxftcl.com".count)
        return !prefix.isEmpty && prefix.allSatisfy(\.isASCII) && prefix.allSatisfy(\.isNumber)
    }

    static var defaultBuiltInRules: [BuiltInAdRule] {
        let adDomains = [
            // Google Ads
            "googlesyndication\\.com", "googleadservices\\.com", "googleads\\.g\\.doubleclick\\.net",
            "pagead2\\.googlesyndication\\.com", "adservice\\.google\\.com",
            "doubleclick\\.net", "tpc\\.googlesyndication\\.com",
            // Facebook / Meta
            "facebook\\.com/tr", "connect\\.facebook\\.net.*fbevents",
            // Baidu Ads
            "cpro\\.baidustatic\\.com", "pos\\.baidu\\.com", "hm\\.baidu\\.com",
            "cpro\\.baidu\\.com", "eclick\\.baidu\\.com", "baidustatic\\.com/cpro",
            // Alibaba Ads
            "tanx\\.com", "mmstat\\.com", "atanx\\.alicdn\\.com",
            // Sina / Weibo
            "ad\\.sina\\.com\\.cn", "beacon\\.sina\\.com\\.cn",
            // Amazon
            "mads\\.amazon\\.com", "aax-.*\\.amazon\\.com",
            // Yahoo
            "ads\\.yahoo\\.com", "adtech\\.de",
            // Major ad networks
            "adnxs\\.com", "adsrvr\\.org", "serving-sys\\.com",
            "moatads\\.com", "outbrain\\.com", "taboola\\.com",
            "criteo\\.com", "pubmatic\\.com", "rubiconproject\\.com",
            "openx\\.net", "carbonads\\.com", "buysellads\\.com",
            "adroll\\.com", "googletag\\.cmd", "securepubads",
            // Analytics / Tracking
            "analytics\\.tiktok\\.com", "ads-api\\.tiktok\\.com",
            "hotjar\\.com", "clarity\\.ms", "mouseflow\\.com",
            // Chinese ad networks
            "union\\.bytedance\\.com", "ad\\.oceanengine\\.com",
            "e\\.qq\\.com", "gdt\\.qq\\.com", "mi\\.gdt\\.qq\\.com",
            "c\\.cnzz\\.com", "s\\.cnzz\\.com",
            // Popup / overlay ads
            "popads\\.net", "popcash\\.net", "propellerads\\.com",
            "adform\\.net", "adzerk\\.net", "adition\\.com", "yieldmo\\.com",
            "media\\.net", "lijit\\.com", "sovrn\\.com", "sharethrough\\.com",
            "smartadserver\\.com", "adsafeprotected\\.com", "zedo\\.com",
            "scorecardresearch\\.com", "quantserve\\.com", "amazon-adsystem\\.com",
            "ads-twitter\\.com", "ads\\.linkedin\\.com", "bat\\.bing\\.com",
            "ad\\.doubleclick\\.net", "partner\\.googleadservices\\.com",
            "imasdk\\.googleapis\\.com", "google-analytics\\.com", "googletagmanager\\.com/gtag/js",
            "static\\.doubleclick\\.net", "fls\\.doubleclick\\.net", "adservice\\.google\\.",
            "ads\\.pubmatic\\.com", "pixel\\.rubiconproject\\.com", "fastlane\\.rubiconproject\\.com",
            "ib\\.adnxs\\.com", "secure\\.adnxs\\.com", "sync\\.outbrain\\.com",
            "trc\\.taboola\\.com", "cdn\\.taboola\\.com", "analytics\\.google\\.com",
        ]
        let adPatterns = [
            "/ads/", "/adserver", "/adclick", "/adview",
            "adsense", "adsbygoogle", "/pagead/",
            "doubleclick\\.net", "/ad\\.js", "/ads\\.js",
            "/advert/", "/advertising/", "/sponsor/", "/sponsored/",
            "\\?ad=", "&ad=", "\\?ads=", "&ads=",
            "\\?adid=", "&adid=", "\\?adunit=", "&adunit=",
            "\\?adslot=", "&adslot=",
            "/prebid", "prebid\\.js", "gpt\\.js", "pubads_impl",
            "/cpcad", "cpcad", "gudingwei", "jioeidd", "cqlkxq1wc",
            "/union/", "/tuiguang/", "/gg/", "/gg\\.js", "/adver",
            "/adpic", "adpic", "adimg", "/adimg/", "/adsimg/", "/adv/",
            "/adfile/", "/ad_code/", "/adcode/", "/adstatic/", "/adverts/",
            "/adsystem/", "adbanner", "ad_banner", "floatad", "float_ad",
            "popupad", "popup_ad", "rightad", "leftad", "topad", "bottomad",
        ]
        let resources = ["script", "image", "style-sheet", "font", "media", "raw", "popup"]
        var rules = adDomains.map { BuiltInAdRule(id: "domain:" + $0, kind: .network, pattern: $0, resourceTypes: resources) }
        // This first-party loader fetches an obfuscated mobile click-through ad
        // script. Keep the rule scoped to the verified host and exact path.
        rules.append(BuiltInAdRule(id: "pbpbw-click-ad-loader", kind: .network,
            pattern: #"^https?://(www\.)?pbpbw\.com/assets/chunks/site-config\.js([?].*)?$"#,
            resourceTypes: ["script"]))
        // https://pbpbw.com/yingshi/html/228208.html now loads the mobile click-through
        // ad from this CDN. The first-party playlist and player scripts remain separate.
        rules.append(BuiltInAdRule(id: "pbpbw-cdn-click-ad-loader", kind: .network,
            pattern: #"^https://static\.wafen\.ccwu\.cc/assets/chunks/site-config\.js([?].*)?$"#,
            domains: ["pbpbw.com"], resourceTypes: ["script"]))
        // PBKan paints the overlay with tiles whose tag names change on reload.
        rules.append(BuiltInAdRule(id: "pbkan-tiled-overlay", kind: .cosmetic,
            pattern: #"[style*="2147483646"][style*="position"][style*="fixed"][style*="background-position"][style*="background-size"]:not([id]):not([class]):is(body > *)"#,
            domains: ["pbkan.com", "www.pbkan.com"]))
        rules.append(BuiltInAdRule(id: "mtyy-mobile-bottom-ad", kind: .network,
            pattern: #"^https://[0-9]+1244c\.hcxftcl\.com:902/d/1244([?]|$)"#,
            domains: ["mtyy5.com"], resourceTypes: ["script"]))
        rules.append(BuiltInAdRule(id: "mtyy-bottom-ad-loader", kind: .network,
            pattern: #"^https://[0-9]+1244g\.nf65hwr\.com:902/sc/1244([?]|$)"#,
            domains: ["mtyy5.com"], resourceTypes: ["script"]))
        rules.append(BuiltInAdRule(id: "mtyy-bottom-ad-tiles", kind: .cosmetic,
            pattern: #"div:empty[style^="position:fixed; bottom:"][style*="z-index:100;display:block;width:9.6vw;height:7.96875vw;"][style*="opacity:0.01"]"#,
            domains: ["mtyy5.com"]))
        rules += adPatterns.map { BuiltInAdRule(id: "pattern:" + $0, kind: .network, pattern: $0, resourceTypes: ["script", "image", "raw"]) }
        let selectors = [
            ".adsbygoogle",
            "ins.adsbygoogle",
            "[id^='div-gpt-ad']",
            "[id*='google_ads']",
            "[data-ad-slot]",
            "[data-ad-position]",
            "[class*='taboola']",
            "[class*='outbrain']",
            "iframe[src*='doubleclick']",
            "iframe[src*='googlesyndication']",
            "[aria-label*='advertisement' i]",
            "[aria-label*='广告']",
            "[class*='banner-ad']",
            "[class*='sticky-ad']",
            "[class*='popup-ad']",
            ".cpcad",
            ".pcad",
            ".adpic",
            ".adpicbox",
            ".gg",
            "[class*=' cpcad']",
            "[class*='gudingwei']",
            "[id*='gudingwei']",
            "[class*='jioeidd']",
            "[id*='jioeidd']",
            "[class*='cqlkxq1wc']",
            "[id*='cqlkxq1wc']",
            "#float-bottom-ad",
            // First-party template ads: explicit ad wrapper, not the player.
            ".ec-ad.ads_w[data-id]",
            "[class*='floatad']",
            "[id*='floatad']",
            "[class*='popupad']",
            "[id*='popupad']",
            "div[id^=\"div-gpt-ad\"]",
            "iframe[src*=\"doubleclick\"]",
            "iframe[src*=\"googlesyndication\"]",
            "iframe[src*=\"ads.\"]",
            "[id*=\"google_ads\"]",
            "div[class*=\"ad-container\"]",
            "div[class*=\"ad-wrapper\"]",
            "[class*=\"outbrain-widget\"]",
            "[class*=\"taboola\"]",
            "div[id*=\"ad-\"]",
            "div[data-ad]",
            "#content_right .result-op[data-click]",
            ".ec_tuiguang_pplink",
            "[class*=\" cpcad\"]",
            "[class^=\"gg-\"]",
            "[class*=\"-gg\"]",
            "[id^=\"gg\"]",
            "[class*=\"广告\"]",
            "[id*=\"广告\"]",
            "[class*=\"gudingwei\"]",
            "[id*=\"gudingwei\"]",
            "[class*=\"jioeidd\"]",
            "[id*=\"jioeidd\"]",
            "[class*=\"cqlkxq1wc\"]",
            "[id*=\"cqlkxq1wc\"]",
            "[class*=\"tuiguang\"]",
            "[id*=\"tuiguang\"]",
            "[class*=\"floatad\"]",
            "[id*=\"floatad\"]",
            "[class*=\"popupad\"]",
            "[id*=\"popupad\"]",
            "[class*=\"adpic\"]",
            "[id*=\"adpic\"]",
            "[class*=\"adimg\"]",
            "[id*=\"adimg\"]",
            "[class*=\"adsbygoogle\"]",
            "[id*=\"div-gpt-ad\"]",
            "div[data-ad-slot]",
            "iframe[src*=\"adserver\"]",
            ".ec_tuiguang_pptitle",
            "[class*=\"s_side_ad\"]",
            "[class*=\"ec_wise_ad\"]",
            "#ec_im_container",
            ".ec-result-container",
            "[class*=\"outbrain\"]",
            "[aria-label*=\"advertisement\" i]",
            "[aria-label*=\"广告\"]",
            "[class*=\"popup-ad\"]",
            "[class*=\"overlay-ad\"]",
            "[id*=\"popup-ad\"]",
            "[class*=\"floating-ad\"]",
            "[class*=\"sticky-ad\"]",

        ]
        rules += selectors.map { BuiltInAdRule(id: "selector:" + $0, kind: .cosmetic, pattern: $0) }
        rules.append(BuiltInAdRule(id: "tiled-bottom-banner", kind: .tiledBanner, pattern: ""))
        rules.append(BuiltInAdRule(id: "paired-image-banner", kind: .cosmetic, pattern: ManualAdBlockRuntime.imageBannerSelector))
        return rules.map(conservativeDefault)
    }

    // Keep stable IDs so explicitly edited rules survive default revisions.
    // Ambiguous legacy rules remain visible/editable, but no longer run by default.
    private static func conservativeDefault(_ original: BuiltInAdRule) -> BuiltInAdRule {
        var rule = original
        if rule.id.hasPrefix("domain:") {
            let ambiguous = ["googletag\\.cmd", "securepubads", "adservice\\.google\\."]
            if ambiguous.contains(rule.pattern) {
                rule.isEnabled = false
            } else if rule.pattern == "connect\\.facebook\\.net.*fbevents" {
                rule.pattern = #"^https?://connect\.facebook\.net/[^?]*fbevents\.js([?]|$)"#
            } else {
                let parts = rule.pattern.split(separator: "/", maxSplits: 1).map(String.init)
                let host = parts[0].replacingOccurrences(of: "aax-.*", with: "aax-[a-z0-9-]+")
                rule.pattern = #"^https?://([a-z0-9-]+\.)*"# + host
                rule.pattern += parts.count == 1 ? #"(:[0-9]+)?/"# : "/" + parts[1] + #"([/?]|$)"#
            }
        } else if rule.id.hasPrefix("pattern:") {
            let ambiguous: Set<String> = [
                "/sponsor/", "/sponsored/", "/union/", "/tuiguang/", "/gg/", "/gg\\.js", "/adver",
                "/adpic", "adpic", "adimg", "/adimg/", "/adsimg/", "/adv/", "gpt\\.js",
                "gudingwei", "jioeidd", "cqlkxq1wc", "rightad", "leftad", "topad", "bottomad"
            ]
            if ambiguous.contains(rule.pattern) || rule.pattern.hasPrefix("\\?") || rule.pattern.hasPrefix("&") {
                rule.isEnabled = false
            } else if rule.pattern == "doubleclick\\.net" {
                rule.pattern = #"^https?://([a-z0-9-]+\.)*doubleclick\.net(:[0-9]+)?/"#
            } else {
                let component = rule.pattern.hasPrefix("/") ? String(rule.pattern.dropFirst()) : rule.pattern
                rule.pattern = #"^https?://[^/]+/([^?#]*/)?"# + component
                if !component.hasSuffix("/") {
                    rule.pattern += component.hasSuffix("\\.js") ? #"([?]|$)"# : #"([/._?-]|$)"#
                }
            }
        } else if rule.kind == .cosmetic {
            // "div[id*=ad-]" also matches "download-panel"; gg is a common
            // icon prefix. These need site-specific evidence before enabling.
            let ambiguous: Set<String> = [
                ".gg", ".adpic", ".adpicbox", "div[id*=\"ad-\"]", "iframe[src*=\"ads.\"]",
                "[class^=\"gg-\"]", "[class*=\"-gg\"]", "[id^=\"gg\"]"
            ]
            let weakNames = ["gudingwei", "jioeidd", "cqlkxq1wc", "tuiguang", "adpic", "adimg"]
            if ambiguous.contains(rule.pattern) || weakNames.contains(where: { rule.pattern.contains($0) && rule.pattern.contains("*=") }) {
                rule.isEnabled = false
            } else if rule.pattern.contains("[class*=") {
                // Match complete class tokens rather than substrings such as
                // "not-popup-ad" or "taboola-settings".
                rule.pattern = rule.pattern.replacingOccurrences(of: "[class*=", with: "[class~=")
                    .replacingOccurrences(of: "' cpcad'", with: "'cpcad'")
                    .replacingOccurrences(of: "\" cpcad\"", with: "\"cpcad\"")
            } else if rule.pattern.contains("[id*=") && !rule.pattern.contains("google_ads") && !rule.pattern.contains("div-gpt-ad") {
                rule.pattern = rule.pattern.replacingOccurrences(of: "[id*=", with: "[id=")
            } else if rule.pattern.contains("iframe[src*=") {
                if rule.pattern.contains("doubleclick") {
                    rule.pattern = #"iframe:is([src^="https://doubleclick.net/"],[src^="https://ad.doubleclick.net/"],[src^="https://googleads.g.doubleclick.net/"])"#
                } else if rule.pattern.contains("googlesyndication") {
                    rule.pattern = #"iframe:is([src^="https://googlesyndication.com/"],[src^="https://tpc.googlesyndication.com/"],[src^="https://pagead2.googlesyndication.com/"])"#
                } else {
                    rule.isEnabled = false
                }
            }
            if ["#content_right .result-op[data-click]", ".ec_tuiguang_pplink", ".ec_tuiguang_pptitle", "#ec_im_container", ".ec-result-container"].contains(original.pattern)
                || original.pattern.contains("s_side_ad") || original.pattern.contains("ec_wise_ad") {
                rule.domains = ["baidu.com"]
            }
        }
        return rule
    }

    // MARK: - Content Rule List (blocks network requests to ad domains)

    // Each network batch carries the full exception set: an exception in one
    // WKContentRuleList cannot undo a block in another list.
    private static func contentRuleBatches(allowlistedHosts: [String], batchSize: Int) -> [[[String: Any]]] {
        let rules = contentRules(allowlistedHosts: allowlistedHosts)
        func action(_ rule: [String: Any]) -> String { (rule["action"] as? [String: Any])?["type"] as? String ?? "" }
        let exceptions = rules.filter { action($0) == "ignore-previous-rules" }
        let blocks = rules.filter { action($0) == "block" }
        let cosmetic = rules.filter { action($0) == "css-display-none" }
        var batches: [[[String: Any]]] = []
        for group in [blocks, cosmetic] {
            for start in stride(from: 0, to: group.count, by: max(1, batchSize)) {
                var batch = Array(group[start..<min(start + max(1, batchSize), group.count)])
                if action(batch[0]) == "block" {
                    batch += exceptions.filter { ($0["trigger"] as? [String: Any])?["resource-type"] as? [String] != ["document"] }
                } else {
                    batch += exceptions.filter {
                        let trigger = $0["trigger"] as? [String: Any]
                        return trigger?["if-top-url"] != nil
                            || WebCompatibilityService.verificationResourceURLFilters.contains(trigger?["url-filter"] as? String ?? "")
                    }
                }
                batches.append(batch)
            }
        }
        return batches
    }

    static func encodedContentRuleLists(allowlistedHosts: [String] = [], batchSize: Int = 20_000) -> [String] {
        contentRuleBatches(allowlistedHosts: allowlistedHosts, batchSize: batchSize).compactMap(encodeRules)
    }

    private static func encodeRules(_ rules: [[String: Any]]) -> String? {
        (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    @MainActor private static var compilationIdentifiers: [UUID: Set<String>] = [:]
    static func compileRuleLists(allowlistedHosts: [String] = []) async -> [WKContentRuleList]? {
        let job = UUID()
        await MainActor.run { compilationIdentifiers[job] = [] }
        defer { Task { @MainActor in compilationIdentifiers.removeValue(forKey: job) } }
        BrowserStartupTrace.mark("content_rules_start")
        defer { BrowserStartupTrace.mark("content_rules_end") }
        let cacheKey = startupCacheKey(allowlistedHosts: allowlistedHosts)
        if let cacheKey,
           let identifiers = AdBlockStartupCache.shared.read([String].self, slot: .contentRuleIdentifiers, key: cacheKey),
           !identifiers.isEmpty {
            var cached: [WKContentRuleList] = []
            for identifier in identifiers {
                guard let list = await lookupContentRules(identifier: identifier) else { break }
                cached.append(list)
            }
            if cached.count == identifiers.count, cacheKey == startupCacheKey(allowlistedHosts: allowlistedHosts) {
                BrowserStartupTrace.mark("content_rules_disk_hit")
                await MainActor.run { compilationIdentifiers[job] = Set(identifiers) }
                await pruneObsoleteCompiledRules(keeping: Set(identifiers))
                return cached
            }
        }
        var compiled: [WKContentRuleList] = []
        // Encode only the current batch; do not retain every large JSON string.
        for batch in contentRuleBatches(allowlistedHosts: allowlistedHosts, batchSize: 20_000) {
            guard let json = encodeRules(batch) else { return nil }
            let identifier = "SouloAdBlockV6-\(stableIdentifierHash(json))"
            await MainActor.run { _ = compilationIdentifiers[job]?.insert(identifier) }
            guard let list = await compileContentRules(identifier: identifier, json: json) else { return nil }
            compiled.append(list)
        }
        if let cacheKey {
            let identifiers = await MainActor.run { [compiled] in compiled.map { $0.identifier } }
            if cacheKey == startupCacheKey(allowlistedHosts: allowlistedHosts) {
                AdBlockStartupCache.shared.write(identifiers, slot: .contentRuleIdentifiers, key: cacheKey)
            }
        }
        let identifiers = await MainActor.run { Set(compiled.compactMap(\.identifier)) }
        await pruneObsoleteCompiledRules(keeping: identifiers)
        return compiled
    }

    @MainActor
    private static func pruneObsoleteCompiledRules(keeping identifiers: Set<String>) async {
        let store = WKContentRuleListStore.default()!
        let available: [String] = await withCheckedContinuation { continuation in
            store.getAvailableContentRuleListIdentifiers { continuation.resume(returning: $0 ?? []) }
        }
        let retained = identifiers.union(compilationIdentifiers.values.flatMap { $0 })
        for id in available where id.hasPrefix("SouloAdBlock") && !retained.contains(id) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.removeContentRuleList(forIdentifier: id) { _ in continuation.resume() }
            }
        }
    }

    @MainActor
    private static func lookupContentRules(identifier: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    @MainActor
    private static func compileContentRules(identifier: String, json: String) async -> WKContentRuleList? {
        // WebKit parses CSS selectors synchronously before dispatching compilation.
        // Keep its initialization on the main actor; JSON preparation stays off it.
        if let cached = await lookupContentRules(identifier: identifier) { return cached }
        return await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { ruleList, error in
                if let error { NSLog("Ad block compilation failed: %@", error.localizedDescription) }
                continuation.resume(returning: ruleList)
            }
        }
    }

    static func encodedContentRuleList(allowlistedHosts: [String] = []) -> String? {
        encodeRules(contentRules(allowlistedHosts: allowlistedHosts))
    }

    private static func contentRules(allowlistedHosts: [String]) -> [[String: Any]] {
        let excludedDomains = normalizedAllowlist(allowlistedHosts)
            .flatMap { ["*\($0)", $0] }
        let defaultBlockedResourceTypes = ["script", "image", "style-sheet", "font", "media", "raw", "popup"]

        func trigger(_ urlFilter: String, resourceTypes: [String]? = nil) -> [String: Any] {
            var value: [String: Any] = ["url-filter": urlFilter]
            if let resourceTypes {
                value["resource-type"] = resourceTypes
            }
            if !excludedDomains.isEmpty {
                value["unless-domain"] = excludedDomains
            }
            return value
        }

        func overlapsGlobalExclusion(_ domain: String) -> Bool {
            let root = domain
                .trimmingCharacters(in: CharacterSet(charactersIn: "*."))
                .lowercased()
            guard !root.isEmpty else { return true }
            return excludedDomains.contains { excluded in
                let excludedRoot = excluded
                    .trimmingCharacters(in: CharacterSet(charactersIn: "*."))
                    .lowercased()
                return root == excludedRoot
                    || root.hasSuffix(".\(excludedRoot)")
                    || excludedRoot.hasSuffix(".\(root)")
            }
        }

        func trigger(for rule: AdBlockNetworkRule) -> [String: Any]? {
            guard let urlFilter = sanitizedContentBlockerURLFilter(rule.urlFilter) else { return nil }
            if rule.isException && rule.exceptionScope != "network" {
                guard rule.exceptionScope != "generichide" else { return nil }
                var value: [String: Any] = ["url-filter": ".*", "if-top-url": [urlFilter]]
                if rule.exceptionScope == "elemhide" { value["resource-type"] = ["document"] }
                return value
            }
            let resourceTypes = rule.resourceTypes.filter { $0 != "document" }
            // WebKit permits only one domain/top-URL condition. Retain positive
            // branches only when their full subtree is outside every exclusion;
            // never broaden a mixed condition by dropping its exclusions.
            var value: [String: Any] = [
                "url-filter": urlFilter,
                "resource-type": resourceTypes.isEmpty ? defaultBlockedResourceTypes : resourceTypes
            ]
            if rule.caseSensitive { value["url-filter-is-case-sensitive"] = true }
            if !rule.loadTypes.isEmpty {
                value["load-type"] = rule.loadTypes
            }
            if !rule.ifDomains.isEmpty {
                let filteredDomains = rule.ifDomains.filter { domain in
                    guard !overlapsGlobalExclusion(domain) else { return false }
                    let root = domain.trimmingCharacters(in: CharacterSet(charactersIn: "*."))
                    return !rule.unlessDomains.contains { excluded in
                        let other = excluded.trimmingCharacters(in: CharacterSet(charactersIn: "*."))
                        return root == other || root.hasSuffix("." + other) || other.hasSuffix("." + root)
                    }
                }
                guard !filteredDomains.isEmpty else { return nil }
                value["if-domain"] = filteredDomains
            } else {
                let domains = Set(excludedDomains).union(rule.unlessDomains)
                if !domains.isEmpty {
                    value["unless-domain"] = Array(domains).sorted()
                }
            }
            return value
        }

        let builtInRules = BuiltInAdRuleStore.effectiveRules().filter(\.isEnabled)
        var rulesArray: [[String: Any]] = []
        for rule in builtInRules where rule.kind == .network {
            if let value = trigger(for: rule.networkRule) {
                rulesArray.append(["trigger": value, "action": ["type": "block"]])
            }
        }

        let cachedRules = AdBlockSubscriptionService.cachedRules()
        let structuredNetworkRules = cachedRules.networkRules.isEmpty
            ? cachedRules.networkURLFilters.map {
                AdBlockNetworkRule(urlFilter: $0, resourceTypes: ["script", "image", "raw", "popup"])
            }
            : cachedRules.networkRules

        for networkRule in structuredNetworkRules {
            guard let networkTrigger = trigger(for: networkRule) else { continue }
            rulesArray.append([
                "trigger": networkTrigger,
                "action": ["type": networkRule.isException ? "ignore-previous-rules" : "block"]
            ])
        }
        // Exceptions must follow every block, including blocks from later subscriptions.
        let exceptions = rulesArray.filter { ($0["action"] as? [String: String])?["type"] == "ignore-previous-rules" }
        rulesArray.removeAll { ($0["action"] as? [String: String])?["type"] == "ignore-previous-rules" }

        // Selectors with exceptions are resolved by the DOM layer per frame.
        // A blanket native hide would defeat that exception before JS can act.
        let exceptionSelectors = Set(cachedRules.cosmeticExceptions.map(\.selector))
        let hasGenericExceptions = cachedRules.networkRules.contains { $0.exceptionScope == "generichide" }
        let cosmeticRules = (cachedRules.cosmeticRules + builtInRules.filter { $0.kind == .cosmetic }.map(\.cosmeticRule))
            .filter { !exceptionSelectors.contains($0.selector) && !(hasGenericExceptions && $0.ifDomains.isEmpty) }
        var hideSelectors: [String] = []

        hideSelectors.append(
            contentsOf: cosmeticRules
                .filter { $0.ifDomains.isEmpty && $0.unlessDomains.isEmpty }
                .compactMap { sanitizedContentBlockerSelector($0.selector) }
        )
        hideSelectors = hideSelectors.compactMap { sanitizedContentBlockerSelector($0) }
        for selectorGroup in chunkedSelectors(hideSelectors) {
            rulesArray.append([
                "trigger": trigger(".*"),
                "action": ["type": "css-display-none", "selector": switchableNativeSelector(selectorGroup.joined(separator: ","))]
            ])
        }

        for cosmeticRule in cosmeticRules where !cosmeticRule.ifDomains.isEmpty || !cosmeticRule.unlessDomains.isEmpty {
            guard let selector = sanitizedContentBlockerSelector(cosmeticRule.selector) else { continue }
            // As above, leave mixed positive/negative domain rules to the JS
            // cosmetic engine so one unsupported trigger cannot disable all rules.
            guard cosmeticRule.ifDomains.isEmpty || cosmeticRule.unlessDomains.isEmpty else { continue }
            var cosmeticTrigger: [String: Any] = ["url-filter": ".*"]
            if !cosmeticRule.ifDomains.isEmpty {
                let filteredDomains = cosmeticRule.ifDomains.filter { !overlapsGlobalExclusion($0) }
                guard !filteredDomains.isEmpty else { continue }
                cosmeticTrigger["if-domain"] = filteredDomains
            } else {
                let domains = Set(excludedDomains).union(cosmeticRule.unlessDomains)
                if !domains.isEmpty {
                    cosmeticTrigger["unless-domain"] = Array(domains).sorted()
                }
            }
            rulesArray.append([
                "trigger": cosmeticTrigger,
                "action": ["type": "css-display-none", "selector": switchableNativeSelector(selector)]
            ])
        }

        rulesArray += exceptions
        for filter in WebCompatibilityService.verificationResourceURLFilters {
            rulesArray.append([
                "trigger": ["url-filter": filter],
                "action": ["type": "ignore-previous-rules"]
            ])
        }
        // The mobile player stalls at its storage check if this bootstrap
        // script and its logging fallback are both blocked on a fresh visit.
        for filter in [#"^https://log\.mmstat\.com/eg\.js$"#, #"^https://log\.mmstat\.com/eg\.js[?]"#] {
            rulesArray.append([
                "trigger": ["url-filter": filter, "resource-type": ["script"],
                            "if-top-url": [#"^https?://m\.youku\.com/alipay_video/"#]],
                "action": ["type": "ignore-previous-rules"]
            ])
        }
        return rulesArray
    }

    private static func normalizedAllowlist(_ hosts: [String]) -> [String] {
        AdBlockSettingsService.normalizedAllowlistedHosts(hosts)
    }

    /// WebKit retains cosmetic styles in already loaded documents after their
    /// rule list is removed. One root attribute can disable those styles live.
    private static func switchableNativeSelector(_ selector: String) -> String {
        let authentication = WebCompatibilityService.authenticationContentSelector
        return ":root:not([data-soulo-native-ads-disabled]) :is(\(selector)):not(:is(\(authentication))):not(:has(:is(\(authentication)))):not(:is(.cf-turnstile,.g-recaptcha,.h-captcha,.grecaptcha-badge) *)"
    }

    static func sanitizedContentBlockerURLFilter(_ value: String) -> String? {
        let filter = value.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !filter.isEmpty,
              filter.count <= 1_024,
              filter.unicodeScalars.allSatisfy({ $0.isASCII }),
              !filter.contains("|"),
              !filter.contains("(?"),
              !filter.contains("(?<"),
              !filter.contains("\\1"),
              !filter.contains("\\2")
        else {
            return nil
        }
        return filter
    }

    private static let contentBlockerRootPatterns = [
        #"(?i)^\s*(html|body|main|article)\b"#,
        #"(?i)^\s*#(app|root|__next|__nuxt|main|content|page|container)\b"#,
        #"(?i)^\s*\[role=['"]?main['"]?\]"#
    ].map { try! NSRegularExpression(pattern: $0) }
    private static let dynamicAdSelectorPattern = try! NSRegularExpression(
        pattern: "popup|overlay|modal|interstitial|float|sticky", options: .caseInsensitive
    )

    static func sanitizedContentBlockerSelector(_ value: String) -> String? {
        let selector = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = selector.lowercased()
        guard !selector.isEmpty,
              selector.count <= 240,
              !selector.contains("{"),
              !selector.contains("}"),
              !selector.contains("<"),
              !selector.contains(">"),
              !selector.contains("`"),
              !lowercased.contains(":-abp-"),
              !lowercased.contains(":contains"),
              !lowercased.contains(":matches-css"),
              !lowercased.contains(":xpath"),
              !lowercased.contains(":upward"),
              !lowercased.contains(":remove"),
              !lowercased.contains("+js(")
        else {
            return nil
        }

        let range = NSRange(selector.startIndex..., in: selector)
        guard !contentBlockerRootPatterns.contains(where: { $0.firstMatch(in: selector, range: range) != nil }) else {
            return nil
        }
        return selector
    }

    private static func stableIdentifierHash(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    private static func chunkedSelectors(_ selectors: [String], chunkSize: Int = 80) -> [[String]] {
        var chunks: [[String]] = []
        var current: [String] = []

        for selector in selectors where !selector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            current.append(selector)
            if current.count >= chunkSize {
                chunks.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    // MARK: - CSS + JS injection to hide ad elements

    private static let hidingScriptCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 2
        return cache
    }()

    private static let startupBuildIdentity: String = {
        let executable = Bundle.main.executableURL.flatMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        }
        return "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "")|\(executable?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(executable?.fileSize ?? 0)"
    }()

    /// Include source revisions, file replacement, overrides and allowlist.
    /// Legacy/in-memory fixtures deliberately bypass persistent derived caches.
    static func startupCacheKey(allowlistedHosts: [String], cosmetic: Bool? = nil, nativeCosmeticFiltering: Bool = false) -> String? {
        let defaults = UserDefaults.standard
        guard defaults.data(forKey: "soulo_ad_block_subscription_rules") == nil else { return nil }
        let archive = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AdBlock/merged-rules.json")
        let attributes = archive.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) }
        let fields = [
            cosmetic == nil ? "startup-cache-v12" : "startup-cache-v13",
            startupBuildIdentity, String(nativeCosmeticFiltering),
            normalizedAllowlist(allowlistedHosts).joined(separator: ","),
            cosmetic.map(String.init) ?? "native", AdBlockSubscriptionService.rulesSignature(),
            BuiltInAdRuleStore.signature(),
            defaults.data(forKey: BuiltInAdRuleStore.storageKey)?.base64EncodedString() ?? "",
            String(attributes?.contentModificationDate?.timeIntervalSince1970 ?? 0),
            String(attributes?.fileSize ?? 0)
        ]
        return (try? JSONEncoder().encode(fields)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func javaScriptCosmeticRules(
        _ rules: [AdBlockCosmeticRule], exceptions: [AdBlockCosmeticRule],
        hasGenericExceptions: Bool, nativeFiltering: Bool
    ) -> [AdBlockCosmeticRule] {
        guard nativeFiltering else { return rules }
        let exceptionSelectors = Set(exceptions.map(\.selector))
        return rules.filter { rule in
            sanitizedContentBlockerSelector(rule.selector) == nil
                || exceptionSelectors.contains(rule.selector)
                || (hasGenericExceptions && rule.ifDomains.isEmpty)
                || (!rule.ifDomains.isEmpty && !rule.unlessDomains.isEmpty)
                || rule.ifDomains.contains { !$0.hasPrefix("*") }
                || rule.unlessDomains.contains { !$0.hasPrefix("*") }
                || dynamicAdSelectorPattern.firstMatch(in: rule.selector,
                    range: NSRange(rule.selector.startIndex..., in: rule.selector)) != nil
        }
    }

    static func adHidingScript(cosmetic: Bool = true, allowlistedHosts: [String] = [], nativeCosmeticFiltering: Bool = false) -> String {
        let persistentKey = startupCacheKey(allowlistedHosts: allowlistedHosts, cosmetic: cosmetic, nativeCosmeticFiltering: nativeCosmeticFiltering)
        let cacheSlot: AdBlockStartupCache.Slot = nativeCosmeticFiltering ? .nativeCosmeticScript : .cosmeticScript
        if let persistentKey {
            if let cached = hidingScriptCache.object(forKey: persistentKey as NSString) { return cached as String }
            if let cached = AdBlockStartupCache.shared.read(String.self, slot: cacheSlot, key: persistentKey) {
                hidingScriptCache.setObject(cached as NSString, forKey: persistentKey as NSString)
                BrowserStartupTrace.mark("ad_script_disk_hit")
                return cached
            }
        }
        BrowserStartupTrace.mark("ad_script_build_start", detail: "main=\(Thread.isMainThread) native=\(nativeCosmeticFiltering)")
        defer { BrowserStartupTrace.mark("ad_script_build_end") }
        let cachedRules = AdBlockSubscriptionService.cachedRules()
        let builtInRules = BuiltInAdRuleStore.effectiveRules().filter(\.isEnabled)
        let subscriptionRules = cachedRules.cosmeticRules.isEmpty
            ? cachedRules.cosmeticSelectors.map { AdBlockCosmeticRule(selector: $0) }
            : cachedRules.cosmeticRules
        BrowserStartupTrace.mark("ad_script_rules_ready")
        let cosmeticRules = javaScriptCosmeticRules(
            subscriptionRules + builtInRules.filter { $0.kind == .cosmetic }.map(\.cosmeticRule),
            exceptions: cachedRules.cosmeticExceptions,
            hasGenericExceptions: cachedRules.networkRules.contains { $0.exceptionScope == "generichide" },
            nativeFiltering: nativeCosmeticFiltering
        )
        BrowserStartupTrace.mark("ad_script_selection_ready")
        // Compact triples avoid repeating field names for tens of thousands of
        // subscription entries. JSON.parse also avoids compiling a huge nested
        // JavaScript object literal before the document can render.
        let cosmeticPayload = cosmeticRules.map { rule in
            [rule.selector, rule.ifDomains, rule.unlessDomains] as [Any]
        }
        let subscriptionCosmeticRulesJSON = (try? JSONSerialization.data(withJSONObject: cosmeticPayload))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        BrowserStartupTrace.mark("ad_script_payload_ready")
        let literalEncoder = JSONEncoder()
        literalEncoder.outputFormatting = .withoutEscapingSlashes
        let subscriptionCosmeticRulesLiteral = (try? literalEncoder.encode(subscriptionCosmeticRulesJSON))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "\"[]\""
        let pageExceptionScopes: Set<String> = ["document", "elemhide", "generichide"]
        var pageExceptionPatterns: [String: [String]] = [:]
        for rule in cachedRules.networkRules where rule.isException && pageExceptionScopes.contains(rule.exceptionScope) {
            pageExceptionPatterns[rule.exceptionScope, default: []].append(rule.urlFilter)
        }
        let pageExceptionsJSON = (try? JSONEncoder().encode(pageExceptionPatterns))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let cosmeticExceptionsJSON = (try? JSONEncoder().encode(cachedRules.cosmeticExceptions))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let allowlistJSON = (try? JSONSerialization.data(withJSONObject: normalizedAllowlist(allowlistedHosts)))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let script = hidingScriptPrefix + "\n" + ManualAdBlockRuntime.tiledBannerDetection + "\n" + """
        (function() {
            var souloCosmeticEnabled = \(cosmetic ? "true" : "false");
            var souloAllowlistedHosts = \(allowlistJSON);
            var souloSubscriptionCosmeticRules = [];
            window.__souloAdBlockConfig = {
                nativeCosmeticFiltering: \(nativeCosmeticFiltering ? "true" : "false"),
                cosmeticEnabled: souloCosmeticEnabled,
                tiledBanners: \(builtInRules.contains { $0.kind == .tiledBanner } ? "true" : "false"),
                allowlistedHosts: souloAllowlistedHosts,
                subscriptionCosmeticRules: souloSubscriptionCosmeticRules,
                cosmeticExceptions: \(cosmeticExceptionsJSON),
                pageExceptions: \(pageExceptionsJSON)
            };

            function normalizedHost(value) {
                return String(value || '').toLowerCase();
            }

            function domainMatches(pattern, host) {
                pattern = normalizedHost(String(pattern || '').replace(/^\\*/, ''));
                host = normalizedHost(host);
                if (!pattern) return false;
                return host === pattern || host.endsWith('.' + pattern);
            }

            function adBlockConfig() {
                return window.__souloAdBlockConfig || {
                    cosmeticEnabled: souloCosmeticEnabled,
                    allowlistedHosts: souloAllowlistedHosts,
                    subscriptionCosmeticRules: souloSubscriptionCosmeticRules
                };
            }

            \(WebCompatibilityService.sensitiveChallengeDetectionScript)

            // Cross-origin player frames share the top site's protection choice.
            // Read WebKit's ancestor origins once; no frame messaging or DOM scan.
            var souloTopPageHost = '';
            try {
                var ancestors = location.ancestorOrigins;
                if (ancestors && ancestors.length) {
                    souloTopPageHost = normalizedHost(new URL(ancestors.item(ancestors.length - 1)).hostname);
                }
            } catch (_) {}

            function isSouloAllowlisted() {
                var host = normalizedHost(location.hostname);
                return (adBlockConfig().allowlistedHosts || []).some(function(domain) {
                    return domainMatches(domain, host) || domainMatches(domain, souloTopPageHost);
                });
            }

            var exceptionConfig, compiledExceptions, exceptionURL, matchedExceptions;
            function pageExceptionMatches(scope) {
                var config = adBlockConfig(), href = location.href;
                if (exceptionConfig !== config) {
                    exceptionConfig = config;
                    compiledExceptions = Object.create(null);
                    exceptionURL = null;
                }
                if (exceptionURL !== href) {
                    exceptionURL = href;
                    matchedExceptions = Object.create(null);
                }
                if (scope in matchedExceptions) return matchedExceptions[scope];
                if (!(scope in compiledExceptions)) {
                    compiledExceptions[scope] = (config.pageExceptions?.[scope] || []).flatMap(function(pattern) {
                        try { return [new RegExp(pattern, 'i')]; } catch (_) { return []; }
                    });
                }
                var matched = compiledExceptions[scope].some(function(expression) { return expression.test(href); });
                matchedExceptions[scope] = matched;
                return matched;
            }

            function shouldDisableAdBlock() {
                return isSensitiveChallengePage() || isSouloAllowlisted() || pageExceptionMatches('document');
            }

            // Allowlisted and challenge documents must not allocate/scan the
            // subscription payload. A live bypass still clears existing styles.
            if (!souloCosmeticEnabled || shouldDisableAdBlock()) {
                document.documentElement?.setAttribute('data-soulo-native-ads-disabled', '');
                if (typeof window.__souloAdBlockRemoveAds === 'function') window.__souloAdBlockRemoveAds();
                return;
            }
            souloSubscriptionCosmeticRules = JSON.parse(\(subscriptionCosmeticRulesLiteral));
            window.__souloAdBlockConfig.subscriptionCosmeticRules = souloSubscriptionCosmeticRules;

            if (window.__souloAdBlockInstalled) {
                if (typeof window.__souloAdBlockRemoveAds === 'function') {
                    window.__souloAdBlockRemoveAds();
                }
                return;
            }

            window.__souloAdBlockInstalled = true;

            var matchedConfig = null, matchedHost = '', matchedURL = '', matchedSelectors = [], matchedCSS = '', selectorGroups = [];
            function matchingSubscriptionSelectors() {
                var host = normalizedHost(location.hostname);
                var config = adBlockConfig();
                if (config === matchedConfig && host === matchedHost && matchedURL === location.href) return matchedSelectors;
                var selectors = [];
                var hideDisabled = pageExceptionMatches('document') || pageExceptionMatches('elemhide');
                var genericDisabled = pageExceptionMatches('generichide');
                var excepted = new Set((adBlockConfig().cosmeticExceptions || []).filter(function(rule) {
                    return (!(rule.ifDomains || []).length || rule.ifDomains.some(function(domain) { return domainMatches(domain, host); }))
                        && !(rule.unlessDomains || []).some(function(domain) { return domainMatches(domain, host); });
                }).map(function(rule) { return rule.selector; }));
                (adBlockConfig().subscriptionCosmeticRules || []).forEach(function(rule) {
                    var selector = rule[0] || '';
                    if (!selector || hideDisabled || excepted.has(selector)) return;
                    if (genericDisabled && !(rule[1] || []).length) return;
                    if (isUnsafeSelector(selector)) return;
                    var ifDomains = rule[1] || [];
                    var unlessDomains = rule[2] || [];
                    var included = ifDomains.length === 0 || ifDomains.some(function(domain) { return domainMatches(domain, host); });
                    var excluded = unlessDomains.some(function(domain) { return domainMatches(domain, host); });
                    if (included && !excluded) selectors.push(selector);
                });
                matchedConfig = config;
                matchedHost = host;
                matchedSelectors = Array.from(new Set(selectors));
                matchedURL = location.href;
                var authentication = \(WebCompatibilityService.authenticationContentSelectorJSON);
                // Share the expensive authentication guard across small groups.
                // Repeating :has(authentication) for every subscription rule
                // makes stylesheet parsing and layout needlessly expensive.
                var protection = ':not(:is('+authentication+')):not(:has(:is('+authentication+'))):not(:is(.cf-turnstile,.g-recaptcha,.h-captcha,.grecaptcha-badge) *) { display:none !important; }';
                var cssRules = [], cssGroup = [];
                function flushCSSGroup() {
                    if (cssGroup.length) cssRules.push(':is('+cssGroup.join(',')+')'+protection);
                    cssGroup = [];
                }
                matchedSelectors.forEach(function(selector) {
                    // Keep selectors that cannot participate in a selector()
                    // test standalone, preserving the existing fallback.
                    if (window.CSS && CSS.supports('selector('+selector+')')) {
                        cssGroup.push(selector);
                        if (cssGroup.length === 80) flushCSSGroup();
                    } else {
                        flushCSSGroup(); cssRules.push(':is('+selector+')'+protection);
                    }
                });
                flushCSSGroup();
                matchedCSS = cssRules.join('\\n');
                selectorGroups = [];
                var inlineSelectors = matchedSelectors.filter(function(sel) { return sel !== '\(ManualAdBlockRuntime.imageBannerSelector)'; });
                for (var i = 0; i < inlineSelectors.length; i += 80) selectorGroups.push(inlineSelectors.slice(i, i + 80));
                return matchedSelectors;
            }

            function applyStaticStyles() {
                var existingStyle = document.getElementById('soulo-ad-hiding-style');
                if (!adBlockConfig().cosmeticEnabled || shouldDisableAdBlock()) {
                    if (existingStyle) existingStyle.remove();
                    return;
                }
                if (!document.documentElement) return;
                var souloSubscriptionSelectors = matchingSubscriptionSelectors();
                var style = existingStyle;
                if (!style) {
                    style = document.createElement('style');
                    style.id = 'soulo-ad-hiding-style';
                    (document.head || document.documentElement).appendChild(style);
                }
                if (style.textContent !== matchedCSS) style.textContent = matchedCSS;
            }
            applyStaticStyles();

            function normalizedTrackerHost(value) {
                return String(value || '').toLowerCase().replace(/^www\\./, '');
            }

            function hostFromElement(el) {
                try {
                    var value = el.src || el.href || '';
                    if (!value && el.querySelector) {
                        var child = el.querySelector('[src], [href]');
                        value = (child && (child.src || child.href)) || '';
                    }
                    if (!value) {
                        var html = String(el.outerHTML || '');
                        var match = html.match(/https?:\\/\\/([^\\/"'\\s>]+)/i);
                        value = match ? match[0] : '';
                    }
                    return normalizedTrackerHost(new URL(value, location.href).hostname);
                } catch(e) {
                    return '';
                }
            }

            function looksLikeTrackerHost(host) {
                host = normalizedTrackerHost(host);
                if (!host || domainMatches(host, location.hostname)) return false;
                return /doubleclick|googlesyndication|googleadservices|google-analytics|googletagmanager|facebook|connect\\.facebook|tiktok|bytedance|oceanengine|hm\\.baidu|cnzz|umeng|clarity\\.ms|hotjar|mouseflow|taboola|outbrain|criteo|adnxs|rubiconproject|pubmatic|openx|scorecardresearch|quantserve|amazon-adsystem|ads-twitter|linkedin|adservice|ads?\\./i.test(host);
            }

            function isUnsafeSelector(selector) {
                selector = String(selector || '').trim().toLowerCase();
                if (!selector || selector.length > 240) return true;
                if (/(:-abp-|:contains|:matches-css|:xpath|:upward|:remove|\\+js\\()/i.test(selector)) return true;
                return /^(html|body|main|article|#app|#root|#__next|#__nuxt|\\[role=["']?main)/i.test(selector);
            }

            function hasAdLikeResource(el) {
                try {
                    var html = (el.outerHTML || '').toLowerCase();
                    var bg = window.getComputedStyle(el).backgroundImage || '';
                    return /cpcad|gudingwei|jioeidd|cqlkxq1wc|adpic|adimg|floatad|popupad|\\/ads?\\/|adserver|doubleclick|googlesyndication|tuiguang|广告|推广|sponsor/.test(html + ' ' + bg);
                } catch(e) {
                    return false;
                }
            }

            function isAuthenticationElement(el) {
                try {
                    if (!el) return false;
                    if (el.matches(\(WebCompatibilityService.authenticationContentSelectorJSON)) || el.querySelector(\(WebCompatibilityService.authenticationContentSelectorJSON)) || el.closest('.cf-turnstile')) return true;
                    var identity = [
                        el.id || '',
                        typeof el.className === 'string' ? el.className : '',
                        el.getAttribute && (el.getAttribute('role') || ''),
                        el.getAttribute && (el.getAttribute('aria-label') || '')
                    ].join(' ').toLowerCase();
                    if (/(^|[\\s_-])(login|log-in|signin|sign-in|signup|sign-up|register|auth|passport)([\\s_-]|$)/.test(identity)) {
                        return true;
                    }
                    if (el.matches && el.matches('input[type="tel"], input[type="password"], input[autocomplete*="one-time-code"]')) {
                        return true;
                    }
                    if (el.querySelector && el.querySelector('input[type="tel"], input[type="password"], input[autocomplete*="one-time-code"], input[name*="captcha" i], input[name*="verify" i]')) {
                        return true;
                    }
                } catch(e) {}
                return false;
            }

            function isProtectedPageElement(el) {
                try {
                    if (!el || el === document.body || el === document.documentElement) return true;
                    var tag = String(el.tagName || '').toLowerCase();
                    if (tag === 'main' || tag === 'article') return true;

                    var id = String(el.id || '').toLowerCase();
                    var role = String(el.getAttribute('role') || '').toLowerCase();
                    if (/^(app|root|__next|__nuxt|main|content|page|container)$/.test(id) || role === 'main') return true;

                    var rect = el.getBoundingClientRect();
                    var textLength = String(el.innerText || el.textContent || '').replace(/\\s+/g, '').length;
                    var coversViewport = rect.width > window.innerWidth * 0.88 && rect.height > window.innerHeight * 0.62;
                    var topLevelContent = el.parentElement === document.body && rect.width > window.innerWidth * 0.7 && rect.height > window.innerHeight * 0.35;
                    if ((coversViewport || topLevelContent) && textLength > 80 && !hasAdLikeResource(el)) return true;
                } catch(e) {}
                return false;
            }

            var hiddenStyles = new Map();
            var hiddenProperties = {'display':'none', 'height':'0px', 'max-height':'0px', 'overflow':'hidden', 'visibility':'hidden', 'pointer-events':'none'};
            function restoreUnmatchedAds() {
                var selectors = matchingSubscriptionSelectors();
                hiddenStyles.forEach(function(style, el) {
                    var keepHidden = adBlockConfig().cosmeticEnabled && !shouldDisableAdBlock()
                        && !isAuthenticationElement(el) && !isProtectedPageElement(el)
                        && selectors.some(function(selector) { try { return el.matches(selector); } catch (_) { return false; } });
                    if (keepHidden && el.isConnected) return;
                    Object.keys(hiddenProperties).forEach(function(property) {
                        if (el.style.getPropertyValue(property) !== hiddenProperties[property] || el.style.getPropertyPriority(property) !== 'important') return;
                        var original = style[property];
                        if (original.value) el.style.setProperty(property, original.value, original.priority);
                        else el.style.removeProperty(property);
                    });
                    el.removeAttribute('data-soulo-hidden-ad');
                    hiddenStyles.delete(el);
                });
            }

            function hideAdElement(el) {
                try {
                    if (!el || el.hasAttribute('data-soulo-hidden-ad') || isProtectedPageElement(el) || isAuthenticationElement(el)) return false;
                    el.setAttribute('data-soulo-hidden-ad', 'true');
                    var original = {};
                    Object.keys(hiddenProperties).forEach(function(property) {
                        original[property] = {value: el.style.getPropertyValue(property), priority: el.style.getPropertyPriority(property)};
                        el.style.setProperty(property, hiddenProperties[property], 'important');
                    });
                    hiddenStyles.set(el, original);
                    return true;
                } catch(e) {
                    return false;
                }
            }

            \(WebAdOverlayCleanup.source)

            var mosaicSheet = null, mosaicCSS = '';
            function maskMosaics(groups) {
                if (!mosaicSheet) {
                    if ('adoptedStyleSheets' in document) {
                        mosaicSheet = new CSSStyleSheet();
                        document.adoptedStyleSheets = document.adoptedStyleSheets.concat([mosaicSheet]);
                    } else {
                        var mosaicStyle = document.createElement('style');
                        (document.head || document.documentElement).appendChild(mosaicStyle);
                        mosaicSheet = { replaceSync: function(css) { mosaicStyle.textContent = css; } };
                    }
                }
                var selectors = [];
                groups.forEach(function(group) {
                    window.__souloBannerInteractions.remember(group);
                    group.elements.forEach(function(el) {
                        // Match only the inline styles of a confirmed mosaic.
                        // Leave its DOM, display and measured size untouched:
                        // anti-block scripts otherwise rebuild it and cause flashes.
                        var parent = el.parentElement;
                        var scope = parent === document.body ? 'body' : (parent && parent.id ? '#' + CSS.escape(parent.id) : null);
                        if (!scope && parent) {
                            var parts = [], node = parent;
                            while (node && node !== document.documentElement) {
                                var siblings = Array.from(node.parentElement?.children || []).filter(function(sibling) { return sibling.localName === node.localName; });
                                parts.unshift(CSS.escape(node.localName) + ':nth-of-type(' + (siblings.indexOf(node) + 1) + ')');
                                node = node.parentElement;
                            }
                            if (node) scope = 'html > ' + parts.join(' > ');
                        }
                        if (scope) {
                            var siblings = Array.from(parent.children).filter(function(sibling) { return sibling.localName === el.localName; });
                            var identity = el.style.backgroundPosition && el.getAttribute('style')
                                ? '[style="' + CSS.escape(el.getAttribute('style')) + '"]'
                                : ':nth-of-type(' + (siblings.indexOf(el) + 1) + ')';
                            selectors.push(scope + ' > ' + CSS.escape(el.localName) + identity);
                        }
                    });
                });
                var css = selectors.length ? selectors.join(',') + ' { clip-path:inset(50%) !important; pointer-events:none !important; }' : '';
                if (css !== mosaicCSS) { mosaicSheet.replaceSync(css); mosaicCSS = css; }
            }
            function refreshMosaics() {
                window.__souloImageBanners.all().forEach(window.__souloImageBanners.mark);
                if (!adBlockConfig().cosmeticEnabled || !adBlockConfig().tiledBanners || shouldDisableAdBlock() || pageExceptionMatches('elemhide')) {
                    if (mosaicSheet) { mosaicSheet.replaceSync(''); mosaicCSS = ''; }
                    return;
                }
                maskMosaics(window.__souloTiledBanners.all());
            }
            document.addEventListener('soulo-ad-picker-started', refreshMosaics);
            function scheduleAdCleanup() {
                clearTimeout(window.__souloAdBlockTimer);
                window.__souloAdBlockTimer = setTimeout(function() {
                    if (typeof window.__souloAdBlockRemoveAds === 'function') window.__souloAdBlockRemoveAds();
                }, 100);
            }
            document.addEventListener('load', function(event) {
                if (event.target instanceof Element && event.target.matches('link[rel=stylesheet]')) refreshMosaics();
                else if (event.target instanceof HTMLImageElement) scheduleAdCleanup();
            }, true);

            function removeAds() {
                if (!document.documentElement) return;
                document.documentElement.toggleAttribute('data-soulo-native-ads-disabled', !adBlockConfig().cosmeticEnabled || shouldDisableAdBlock());
                applyStaticStyles();
                restoreUnmatchedAds();
                updateMTYYBottomAdSpacing();
                refreshMosaics();
                if (shouldDisableAdBlock()) return;
                // Keep visible targets stable while the user marks them. The
                // explicit picker-end event resumes normal filtering after exit.
                if (document.documentElement.hasAttribute('data-soulo-ad-picker-active')) return;
                var trackerHosts = [];
                if (adBlockConfig().cosmeticEnabled) {
                    matchingSubscriptionSelectors();
                    // Reuse compiled selector groups across DOM mutations.
                    function hideMatches(selector) {
                        document.querySelectorAll(selector).forEach(function(el) {
                            if (hideAdElement(el)) {
                                var host = hostFromElement(el);
                                if (looksLikeTrackerHost(host)) trackerHosts.push(host);
                            }
                        });
                    }
                    for (var i = 0; i < selectorGroups.length; i++) {
                        var group = selectorGroups[i];
                        try { hideMatches(group.join(',')); }
                        catch (_) { group.forEach(function(sel) { try { hideMatches(sel); } catch (_) {} }); }
                    }
                    cleanupAdOverlays();
                }

                if (trackerHosts.length > 0 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.souloAdBlocker) {
                    try {
                        window.webkit.messageHandlers.souloAdBlocker.postMessage({
                            host: location.hostname,
                            trackerHosts: Array.from(new Set(trackerHosts)).slice(0, 80)
                        });
                    } catch(e) {}
                }
            }

            document.addEventListener('soulo-ad-picker-ended', removeAds);
            window.__souloAdBlockRemoveAds = removeAds;
            window.__souloAdBlockRemoveAds();

            function installAdBlockObserver() {
                if (window.__souloAdBlockObserver) return;
                window.__souloAdBlockObserver = new MutationObserver(function(mutations) {
                    var needsClean = false;
                    mutations.forEach(function(m) {
                        var target = m.target.nodeType === 1 ? m.target : m.target.parentElement;
                        var toolSelector = '[data-soulo-video-rotate],#soulo-episode-dock,[data-soulo-hold-speed]';
                        if (target && target.closest(toolSelector)) return;
                        var changed = Array.from(m.addedNodes).concat(Array.from(m.removedNodes));
                        if (changed.length && changed.every(function(node) { return node.nodeType === 1 && node.matches(toolSelector); })) return;
                        // Clocks, subtitles and counters only replace text. They
                        // cannot insert an ad element and need no full DOM scan.
                        if (Array.from(m.addedNodes).some(function(n) { return n.nodeType === 1; }) ||
                            (m.target.nodeName === 'STYLE' && m.target.id !== 'soulo-ad-hiding-style')) needsClean = true;
                    });
                    if (needsClean) {
                        // Mutation callbacks run before paint. Mask new tiles
                        // immediately; ordinary cosmetic work stays debounced.
                        refreshMosaics();
                        scheduleAdCleanup();
                    }
                });
                window.__souloAdBlockObserver.observe(document, { childList: true, subtree: true });
            }

            installAdBlockObserver();

        })();
        """
        if let persistentKey, persistentKey == startupCacheKey(allowlistedHosts: allowlistedHosts, cosmetic: cosmetic, nativeCosmeticFiltering: nativeCosmeticFiltering) {
            hidingScriptCache.setObject(script as NSString, forKey: persistentKey as NSString)
            AdBlockStartupCache.shared.write(script, slot: cacheSlot, key: persistentKey)
        }
        return script
    }
}
