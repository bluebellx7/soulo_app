import CoreData
import SwiftUI
import WebKit

/// Native Home chrome controls synchronized from custom HTML pages via `Soulo.setChrome(...)`.
struct CustomizationHTMLChromeState: Codable, Equatable {
    var showTopTabs: Bool = true
    var showTopMenu: Bool = true
    var modalOpen: Bool = false
}

/// Read-only local user data injected into `Soulo.getContext()` inside the HTML sandbox.
struct CustomizationHTMLData: Codable, Equatable {
    struct BookmarkItem: Codable, Equatable {
        let title: String
        let url: String
        let favicon: String?
        let id: UUID?
        let isFavorite: Bool?

        init(title: String, url: String, favicon: String? = nil, id: UUID? = nil, isFavorite: Bool? = nil) {
            self.title = title
            self.url = url
            self.favicon = favicon
            self.id = id
            self.isFavorite = isFavorite
        }
    }

    struct ClosedItem: Codable, Equatable {
        let id: UUID
        let title: String
        let host: String?
    }

    struct SearchScope: Codable, Equatable {
        let id: String
        let title: String
        let isSelected: Bool
    }

    var bookmarks: [BookmarkItem] = []
    var quickLinks: [BookmarkItem] = []
    var wrapQuickLinks = QuickLinkAppearance.defaultWrap

    // Only expose pinned web links, in the user's order. The native new tab
    // may fall back to ordinary bookmarks, which are a separate collection.
    @MainActor static func links(from pinned: some Collection<BookmarkRecord>) -> [BookmarkItem] {
        guard pinned.first?.isFavorite == true else { return [] }
        return BookmarkService.quickLinks(from: pinned, limit: 10, favoritesFirst: true).compactMap { item in
            let url = item.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let site = CustomizationInput.site(url) else { return nil }
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return BookmarkItem(title: title.isEmpty ? (site.host ?? url) : String(title.prefix(48)), url: url)
        }
    }

    var recentSearches: [String] = []
    var recentlyClosed: [ClosedItem] = []
    var searchScopes: [SearchScope] = []
    var searchControls: CustomizationHTMLSearch.Controls?

    @MainActor
    static func current(context: NSManagedObjectContext) -> Self {
        let bookmarkReq = BookmarkService.savedRequest()
        bookmarkReq.sortDescriptors = BookmarkService.sortDescriptors
        bookmarkReq.fetchLimit = 12
        let fetchedBookmarks = (try? context.fetch(bookmarkReq)) ?? []
        let bookmarks: [BookmarkItem] = fetchedBookmarks.compactMap { record in
            let url = record.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CustomizationInput.site(url) != nil else { return nil }
            let rawTitle = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawTitle.isEmpty ? (URL(string: url)?.host ?? url) : String(rawTitle.prefix(48))
            return BookmarkItem(title: title, url: url)
        }
        let searches = Array(SearchHistoryService.recentSearchKeywords(context: context).prefix(10))
        return Self(bookmarks: Array(bookmarks.prefix(10)), recentSearches: searches)
    }

}

struct CustomizationHTML: Codable, Equatable {
    static let previewHeight: CGFloat = 400
    static let maximumArtworkBytes = 512 * 1024
    static let homeActions: [HomeToolbarAction] = HomeToolbarAction.allCases.filter {
        $0 != .none && $0 != .more
    }
    static func actions(for module: CustomizationModule) -> [HomeToolbarAction] {
        if module == .home { return homeActions }
        return homeActions
    }
    private static let chromeMarker = #"(?i)<meta\s+name\s*=\s*["']soulo-home["']\s+content\s*=\s*["']wallpaper-and-search["'][^>]*?/?>"#
    private static let wallpaperMarker = #"(?i)<meta\s+name\s*=\s*["']soulo-wallpaper["']\s+content\s*=\s*["']current["'][^>]*?/?>"#
    private static let zoomMarker = #"(?i)<meta\s+name\s*=\s*["']soulo-zoom["']\s+content\s*=\s*["']disabled["'][^>]*?/?>"#
    private static let topControlsMarker = try! NSRegularExpression(
        pattern: #"(?i)<meta\s+name\s*=\s*["']soulo-top-controls["']\s+content\s*=\s*["'](none|tabs|menu|both)["'][^>]*>"#
    )

    let source: String
    // The v2 layout uses a WebKit form on older hosts. Only modal-aware hosts
    // should overlay native Home search while the shortcut editor is present.
    var usesHomeChrome: Bool {
        source.range(of: Self.chromeMarker, options: .regularExpression) != nil ||
            (source.contains("wallpaper-and-search-v2") &&
                CustomizationTemplateLayout.catalogID(in: source) == "wallpaper-and-search-v2")
    }
    var usesInlineSearchControls: Bool { source.contains("data-soulo-search-controls") }
    var hostsHomeSearch: Bool { landingPreset == nil && (usesHomeChrome || usesInlineSearchControls) }
    var defaultHomeChrome: CustomizationHTMLChromeState {
        if let match = Self.topControlsMarker.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
           let value = Range(match.range(at: 1), in: source) {
            let controls = source[value].lowercased()
            if controls == "tabs", CustomizationTemplateLayout.legacyTabsPosition(in: source) != nil {
                return .init(showTopTabs: false, showTopMenu: false)
            }
            return .init(showTopTabs: controls == "tabs" || controls == "both",
                         showTopMenu: controls == "menu" || controls == "both")
        }

        // Older inline-search layouts can already supply these shortcuts inside their own toolbars.
        guard !usesHomeChrome else { return .init() }
        let templateID = CustomizationTemplateLayout.catalogID(in: source)
        guard usesInlineSearchControls || templateID != nil else { return .init() }
        if templateID == "app-desk" || CustomizationTemplateLayout.legacyTabsPosition(in: source) != nil {
            return .init(showTopTabs: false, showTopMenu: false)
        }
        return .init(showTopTabs: !hasInlineButton("tabs"), showTopMenu: !hasInlineButton("settings"))
    }

    private func hasInlineButton(_ action: String) -> Bool {
        source.range(of: #"(?i)<(?:button|a)\b[^>]*\sdata-soulo-action\s*=\s*["']"# + action + #"["'][^>]*>"#,
                     options: .regularExpression) != nil
    }
    var isBuiltInHomeTemplate: Bool {
        usesHomeChrome && source.contains("id=\"cfg-modal\"") && source.contains("id=\"bottom-slots\"")
    }
    var landingPreset: CustomizationExamples.LandingPreset? {
        CustomizationExamples.LandingPreset.allCases.first {
            source.contains("<meta name=\"soulo-landing-preset\" content=\"\($0.rawValue)\">")
        }
    }
    static let legacyStandardNewTabMarker = "<meta name=\"soulo-new-tab\" content=\"standard\">"
    private static let standardNewTabMarker = #"(?i)\A\s*(?:<!doctype\s+html\s*>\s*)?<html\b[^>]*\sdata-soulo-new-tab\s*=\s*["']standard["'][^>]*>"#
    var usesStandardNewTab: Bool {
        source.contains(Self.legacyStandardNewTabMarker)
            || source.range(of: Self.standardNewTabMarker, options: .regularExpression) != nil
    }

    static func updateStandardNewTabMarker(in source: String) -> String {
        guard source.contains(legacyStandardNewTabMarker),
              let openingTag = source.range(of: #"(?i)\A\s*(?:<!doctype\s+html\s*>\s*)?<html\b"#,
                                            options: .regularExpression) else { return source }
        var updated = source
        updated.insert(contentsOf: " data-soulo-new-tab=\"standard\"", at: openingTag.upperBound)
        return updated.replacingOccurrences(of: legacyStandardNewTabMarker, with: "")
    }
    var usesWallpaper: Bool {
        usesHomeChrome || source.range(of: Self.wallpaperMarker, options: .regularExpression) != nil
    }
    // The native search overlay uses the document's unscaled layout coordinates.
    var disablesZoom: Bool { usesHomeChrome || source.range(of: Self.zoomMarker, options: .regularExpression) != nil }

    static func parse(_ source: String) throws -> Self {
        guard source.utf8.count <= CustomizationModule.home.byteLimit else { throw CustomizationInputError.tooLarge }
        let content = body(source)
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CustomizationInputError.format }
        let unsupported = #"(?i)<\s*/?\s*(iframe|frame|object|embed|base)\b"#
        guard content.range(of: unsupported, options: .regularExpression) == nil else {
            throw CustomizationInputError.unsupportedHTML
        }
        return Self(source: source)
    }

    var document: String {
        document(hostsNativeSearch: false)
    }

    func document(hostsNativeSearch: Bool, renderID: UUID? = nil, templateLayout: CustomizationTemplateLayout? = nil) -> String {
        let homeChrome = defaultHomeChrome
        let hostHead = """
        <meta charset="utf-8">
        \(renderID.map { "<meta name=\"soulo-render-id\" content=\"\($0.uuidString)\">" } ?? "")
        \(templateLayout?.encoded().map { "<meta name=\"soulo-template-layout\" content=\"\($0)\">" } ?? "")
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover\(disablesZoom ? ", maximum-scale=1, user-scalable=no" : "")">
        <meta http-equiv="Content-Security-Policy" content="default-src 'self' https: data: blob: soulo-asset:; style-src 'unsafe-inline' https: data:; script-src 'unsafe-inline' blob:; img-src https: data: blob: soulo-asset:; media-src https: data: blob:; font-src https: data:; connect-src https: wss: data: blob:; worker-src blob:; base-uri 'none'; form-action 'none'; frame-src 'none'; object-src 'none'">
        <style>
        html { color-scheme: dark; height: 100%; background: #192b43; color: #f6f1e8; }
        body { margin: 0; min-height: 100%; font: 16px -apple-system, sans-serif; overflow-wrap: anywhere; }
        *, *::before, *::after { box-sizing: border-box; }
        a { color: #f2ce8d; }
        img { max-width: 100%; }
        :is(button, a, input, textarea, select, [tabindex]):focus { outline: none !important; }
        :is(button, a):focus-visible { text-decoration: underline; text-underline-offset: .2em; }
        html.soulo-wallpaper, html.soulo-wallpaper body { color-scheme: light dark; background: transparent; }
        \(!homeChrome.showTopTabs && !homeChrome.showTopMenu ? "html { --soulo-top-controls-space: 0px; }" : "")
        \(isBuiltInHomeTemplate ? """
        body { grid-template-columns: minmax(0, 1fr); }
        main.start, main.start :is(.details, #favorites-panel, #recent-panel, .fav-scroll, .recent-flow) {
            min-width: 0 !important;
            max-width: 100% !important;
        }
        main.start .details { grid-template-columns: minmax(0, 1fr); }
        #bottom-menu { background: transparent !important; border: 0 !important; }
        main.start .layout-trigger-row { display: none !important; }
        html.soulo-hide-toolbar main.start .details:not(.hidden) { display: grid; visibility: hidden; }
        """ : "")
        \(hostsNativeSearch && usesHomeChrome ? """
        html.soulo-wallpaper { --soulo-dock-inset: 28px; --soulo-top-inset: 58px; }
        html.soulo-wallpaper [data-soulo-surface="search"],
        html.soulo-wallpaper :is([data-soulo-surface="title"], [data-soulo-surface="subtitle"]) { visibility: hidden; }
        html.soulo-wallpaper.soulo-hide-toolbar [data-soulo-surface="toolbar"] { visibility: hidden; }
        """ : "html.soulo-wallpaper { --soulo-top-inset: 10px; }")
        </style>
        """
        // Preserve the author's DOM attributes, head script order and body.
        // Install the host policy before any author content, even for fragments.
        var adjustedSource = templateLayout?.fittingTopSpacing(in: source) ?? source
        if isBuiltInHomeTemplate {
            adjustedSource = CustomizationExamples.upgradingLegacyHome(adjustedSource)
        }
        if templateLayout?.shortcuts != nil, disablesZoom {
            // Keep the template's viewport from overriding the host's zoom limits on input focus.
            adjustedSource = adjustedSource.replacingOccurrences(
                of: #"(?i)<meta\s+name\s*=\s*(?:"viewport"|'viewport'|viewport)(?=[\s/>])(?:[^>"']|"[^"]*"|'[^']*')*>"#,
                with: "", options: .regularExpression
            )
        }
        let document = adjustedSource.replacingOccurrences(of: #"(?i)\A\s*<!doctype\s+html\s*>"#,
                                                    with: "", options: .regularExpression)
        let htmlOpening = #"(?is)\A\s*(?:<!--.*?-->\s*)*<html\b(?:[^>"']|"[^"]*"|'[^']*')*>"#
        let headOpening = #"(?is)\A\s*(?:<!--.*?-->\s*)*<head\b(?:[^>"']|"[^"]*"|'[^']*')*>"#
        let htmlTag: String
        var contents: String
        let hasRoot: Bool
        if let range = document.range(of: htmlOpening, options: .regularExpression) {
            htmlTag = Self.wallpaperClass(in: String(document[range]), enabled: usesWallpaper)
            contents = String(document[range.upperBound...])
            hasRoot = true
        } else {
            htmlTag = usesWallpaper ? "<html class=\"soulo-wallpaper\">" : "<html>"
            contents = document
            hasRoot = false
        }
        if let range = contents.range(of: headOpening, options: .regularExpression) {
            contents.insert(contentsOf: hostHead, at: range.upperBound)
        } else {
            contents = "<head>\(hostHead)</head>" + contents
        }
        return "<!doctype html>\(htmlTag)\(contents)\(hasRoot ? "" : "</html>")"
    }

    private static func wallpaperClass(in opening: String, enabled: Bool) -> String {
        guard enabled else { return opening }
        var tag = opening
        let htmlTagStart = #"(?i)<html\b"#
        guard let html = tag.range(of: htmlTagStart, options: [.regularExpression, .backwards]) else { return tag }
        // Tokenize attributes so a class-like string inside another attribute stays intact.
        let attributes = #"([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?"#
        let regex = try! NSRegularExpression(pattern: attributes)
        let tail = NSRange(html.upperBound..<tag.index(before: tag.endIndex), in: tag)
        for match in regex.matches(in: tag, range: tail) {
            guard let name = Range(match.range(at: 1), in: tag), tag[name].lowercased() == "class" else { continue }
            for index in 2...4 {
                guard let value = Range(match.range(at: index), in: tag) else { continue }
                let previous = tag[value]
                if index == 4 { tag.replaceSubrange(value, with: "\"\(previous) soulo-wallpaper\"") }
                else { tag.insert(contentsOf: " soulo-wallpaper", at: value.upperBound) }
                return tag
            }
            tag.replaceSubrange(name, with: "class=\"soulo-wallpaper\"")
            return tag
        }
        tag.insert(contentsOf: " class=\"soulo-wallpaper\"", at: html.upperBound)
        return tag
    }

    private static func body(_ source: String) -> String {
        source.replacingOccurrences(of: [Self.chromeMarker, Self.wallpaperMarker, Self.zoomMarker].joined(separator: "|"),
                                    with: "", options: .regularExpression).replacingOccurrences(
            of: #"(?i)<!doctype\s+html\s*>|</?(?:html|head|body)\b[^>]*>|<meta\s+(?:charset\s*=|http-equiv\s*=|name\s*=\s*["']?viewport\b)[^>]*>"#,
            with: "", options: .regularExpression)
    }
}

/// Only named, built-in artwork and system symbols are available to the page.
final class CustomizationHTMLAssets: NSObject, WKURLSchemeHandler {
    static let scheme = "soulo-asset"
    static let imageNames = [
        "CustomizationAppIcon", "IllustrationAbout", "IllustrationBookmarks", "IllustrationBooks",
        "IllustrationDownloads", "IllustrationFiles", "IllustrationHistory", "IllustrationPageQR",
        "IllustrationPlayback", "IllustrationQuickActions", "IllustrationReview", "IllustrationTransfer",
        "LoadingLogo", "PlatformAutoHideGuide", "PlatformQuickSearchGuide", "SouloLogo",
        "icon_360", "icon_amazon", "icon_baidu", "icon_bilibili", "icon_bing", "icon_csdn",
        "icon_deepseek", "icon_doubao", "icon_douyin", "icon_duckduckgo", "icon_ebay", "icon_github",
        "icon_google", "icon_instagram", "icon_iqiyi", "icon_jd", "icon_juejin", "icon_kimi",
        "icon_linkedin", "icon_netease_music", "icon_niconico", "icon_perplexity", "icon_phind",
        "icon_pinterest", "icon_qianwen", "icon_quark", "icon_rakuten", "icon_reddit", "icon_scholar",
        "icon_shenma", "icon_sogou", "icon_stackoverflow", "icon_taobao", "icon_tiktok", "icon_toutiao",
        "icon_twitter", "icon_vk", "icon_wechat", "icon_weibo", "icon_wikipedia", "icon_xiaohongshu",
        "icon_yahoo_jp", "icon_yandex", "icon_you", "icon_youku", "icon_youtube", "icon_yuanbao", "icon_zhihu"
    ]
    private static let images = Set(imageNames)
    private static let cache: NSCache<NSURL, NSData> = {
        let cache = NSCache<NSURL, NSData>()
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    static func imageData(for url: URL) -> Data? {
        let parts = url.pathComponents
        guard url.scheme == scheme, url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, parts.count == 2 else { return nil }
        let name = parts[1]
        guard !name.isEmpty, name.utf8.count <= 100 else { return nil }
        if let cached = cache.object(forKey: url as NSURL) { return cached as Data }
        let data: Data?
        switch url.host {
        case "image" where images.contains(name):
            data = UIImage(named: name)?.pngData()
        case "symbol":
            if let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 80)) {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let size = CGSize(width: max(1, ceil(image.size.width)), height: max(1, ceil(image.size.height)))
                data = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
                    image.withTintColor(.black, renderingMode: .alwaysOriginal).draw(in: CGRect(origin: .zero, size: size))
                }
            } else { data = nil }
        default:
            data = nil
        }
        if let data { cache.setObject(data as NSData, forKey: url as NSURL, cost: data.count) }
        return data
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let data = Self.imageData(for: url) else {
            task.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        task.didReceive(URLResponse(url: url, mimeType: "image/png", expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

struct CustomizationHTMLArtwork: Codable {
    struct Target: Codable, Equatable {
        let action: String
        let label: String
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat

        var isVisible: Bool {
            let minimum = action.hasPrefix("surface:") ? 0.01 : 0.025
            return x >= 0 && y >= 0 && width >= minimum && height >= minimum && x + width <= 1.01 && y + height <= 1.01
        }

        func rect(in size: CGSize) -> CGRect {
            CGRect(x: x * size.width, y: y * size.height, width: width * size.width, height: height * size.height)
        }
    }

    let imageData: Data
    let targets: [Target]
    private enum CodingKeys: String, CodingKey { case imageData = "jpeg", targets }

    static let captureTargets = """
    const width = window.innerWidth, height = window.innerHeight;
    if (!width || !height) return [];
    const surfaces = Array.from(document.querySelectorAll('[data-soulo-surface]'));
    const actions = Array.from(document.querySelectorAll('[data-soulo-action]:not([data-soulo-surface])'));
    return surfaces.concat(actions).slice(0, 24).map(node => {
      const rect = node.getBoundingClientRect();
      return {action: node.dataset.souloSurface ? 'surface:' + node.dataset.souloSurface : node.dataset.souloAction,
        label: (node.getAttribute('aria-label') || node.textContent || '').trim().slice(0, 80),
        x: rect.left / width, y: rect.top / height, width: rect.width / width, height: rect.height / height};
    });
    """
}

struct CustomizationHTMLSurfaceLayout: Decodable, Equatable {
    let id: UUID
    let width: CGFloat
    let height: CGFloat
    let targets: [CustomizationHTMLArtwork.Target]

    func matches(_ size: CGSize) -> Bool {
        abs(width - size.width) <= 2 && abs(height - size.height) <= 2
    }
}

@MainActor
enum CustomizationHTMLBridge {
    static let channel = "souloCustomization"
    static let event = "soulo:request"

    private static func escapeForScript(_ json: String) -> String {
        json.replacingOccurrences(of: "</", with: "<\\/")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    private static func jsonLiteral<T: Encodable>(_ value: T, fallback: String) -> String {
        guard let data = try? JSONEncoder().encode(value), let str = String(data: data, encoding: .utf8) else { return fallback }
        return escapeForScript(str)
    }

    static var catalogCollections: String {
        let recentsEmpty = jsonLiteral(CustomizationText.text("layout_recent_empty"), fallback: "\"Your searches will appear here.\"")
        let favoritesEmpty = jsonLiteral(CustomizationText.text("layout_favorites_empty"), fallback: "\"Saved websites will appear here.\"")
        return """
        (() => {
          const bridge = window.Soulo;
          if (!bridge || !document.querySelector('meta[name="soulo-template-layout"]')) return;
          const make = (tag, className, text) => {
            const node = document.createElement(tag);
            if (className) node.className = className;
            if (text) node.textContent = text;
            return node;
          };
          let mounted;
          const render = () => {
            mounted ??= document.querySelectorAll('main [data-sl-collection]');
            for (const section of mounted) {
              if (section.hasAttribute('data-soulo-layout-hidden')) continue;
              const favorites = section.dataset.slCollection === 'favorites';
              const reading = section.classList.contains('sl-reading-recents');
              const list = section.querySelector('ul');
              const context = bridge.getContext();
              const links = context.quickLinks?.length ? context.quickLinks : context.bookmarks;
              const items = (favorites ? links : context.recentSearches).slice(0, 8);
              const rows = items.flatMap(item => {
                const row = make('li');
                if (favorites) {
                  let url;
                  try { url = new URL(item.url); } catch { return []; }
                  if (!['https:', 'http:'].includes(url.protocol) || url.username || url.password) return [];
                  const title = item.title || url.hostname;
                  const link = make('a', 'sl-library-item');
                  link.href = url.href;
                  const badge = make('span', 'sl-library-badge', Array.from(title)[0]?.toLocaleUpperCase());
                  badge.setAttribute('aria-hidden', 'true');
                  if (typeof item.favicon === 'string' && item.favicon.startsWith('data:image/')) {
                    const image = make('img');
                    image.alt = '';
                    image.addEventListener('load', () => badge.replaceChildren(image), { once: true });
                    image.src = item.favicon;
                  }
                  const copy = make('span', 'sl-library-copy');
                  copy.append(make('span', 'sl-library-name', title),
                              make('span', 'sl-library-host', url.hostname.replace(/^www\\./, '')));
                  link.append(badge, copy);
                  row.append(link);
                } else {
                  if (typeof item !== 'string' || !item) return [];
                  const button = make('button', reading ? 'sl-reading-term' : 'sl-library-item');
                  button.type = 'button';
                  const badge = make('span', reading ? 'initial' : 'sl-library-badge');
                  const icon = make('span', 'sl-symbol');
                  const image = make('img');
                  image.src = bridge.icon('clock.arrow.circlepath');
                  image.alt = '';
                  icon.append(image);
                  icon.setAttribute('aria-hidden', 'true');
                  badge.append(icon);
                  const title = make('span', reading ? 'label' : 'sl-library-name', item);
                  button.append(badge, title);
                  button.addEventListener('click', event => {
                    if (!event.isTrusted) return;
                    bridge.haptic('light');
                    bridge.search(item);
                  });
                  row.append(button);
                }
                return [row];
              });
              list.replaceChildren(...rows);
              if (!rows.length) list.append(make('li', reading ? 'empty' : 'sl-library-empty',
                                                  favorites ? \(favoritesEmpty) : \(recentsEmpty)));
            }
          };
          const updateLayout = () => {
            mounted = document.querySelectorAll('main [data-sl-collection]');
            const active = document.querySelector('html[data-catalog-layout="tile-desk"] [data-pane][aria-pressed="true"][data-soulo-layout-hidden]');
            if (active) active.parentElement.querySelector('[data-pane]:not([data-soulo-layout-hidden])')?.click();
            render();
          };
          document.addEventListener('soulo:catalog-collections-layout', updateLayout);
          document.addEventListener('soulo:contextchange', render);
          updateLayout();
        })();
        """
    }

    private static var homeItemMenuScript: String {
        let manage = jsonLiteral(FeatureText.text("Manage Quick Links"), fallback: "\"Manage Quick Links\"")
        let unpin = jsonLiteral(FeatureText.text("Remove from Quick Links"), fallback: "\"Remove from Quick Links\"")
        let delete = jsonLiteral(AppLocalization.string("delete"), fallback: "\"Delete\"")
        let favorites = jsonLiteral(AppLocalization.string("my_favorites"), fallback: "\"My Favorites\"")
        let newTab = jsonLiteral(AppLocalization.string("tab_open_new"), fallback: "\"Open in New Tab\"")
        let privateTab = jsonLiteral(AppLocalization.string("quick_action_private_tab"), fallback: "\"New Private Tab\"")
        return """
        const menu = document.createElement('dialog');
        menu.className = 'soulo-home-item-menu';
        const css = document.createElement('style');
        css.textContent = `
          .soulo-home-item-menu {
            box-sizing: border-box; position: fixed; inset: auto; width: min(262px, calc(100% - 24px));
            margin: 0; padding: 4px 0; border: 1px solid var(--edge); border-radius: 15px;
            background: var(--sheet); color: var(--ink); text-align: start;
            box-shadow: 0 8px 30px rgba(0,0,0,.28); z-index: 1120; overflow-y: auto;
            max-height: calc(100dvh - 32px); overscroll-behavior: contain;
          }
          .soulo-home-item-shade { position:fixed; inset:0; z-index:1119; background:rgba(0,0,0,.12); }
          .soulo-home-item-menu button {
            width: 100%; min-height: 44px; border: 0; padding: 8px 14px;
            display: flex; align-items: center; justify-content: space-between; gap: 12px;
            background: transparent; text-align: start; font-size: 14px;
          }
          .soulo-home-item-menu .tool-icon { flex: none; width: 18px; height: 18px; }
          .soulo-home-item-menu .delete .tool-icon {
            filter: invert(58%) sepia(96%) saturate(2083%) hue-rotate(321deg) brightness(110%);
          }
          @media (prefers-color-scheme:light) {
            .soulo-home-item-menu .delete .tool-icon { filter: invert(22%) sepia(96%) saturate(2371%) hue-rotate(348deg) brightness(87%); }
          }
          .soulo-home-item-menu button + button { border-top: 1px solid var(--edge); }
          .soulo-home-item-menu .delete { color: #ff7069; }
          @media (prefers-color-scheme: light) { .soulo-home-item-menu .delete { color: #bc2828; } }
        `;
        const shade = document.createElement('div');
        shade.className = 'soulo-home-item-shade';
        let itemPress;
        let heldItem;
        const dismissItemMenu = () => {
          if (menu.open) menu.close();
          shade.remove();
        };
        const cancelItemPress = () => {
          if (itemPress) clearTimeout(itemPress.timer);
          itemPress = null;
        };
        const itemFor = event => event.target instanceof Element
          ? event.target.closest('#bookmarks-list a.fav-tile, .recent-chip') : null;
        const openItemMenu = item => {
          if (!item?.isConnected || menu.open || !layoutDialog.classList.contains('hidden')) return;
          const href = item.getAttribute('href');
          const bookmark = item.matches('.fav-tile') && /^https?:/i.test(href || '');
          const local = bookmark && item.hasAttribute('data-local');
          if (local && !item.dataset.editLabel) return;
          const term = item.matches('.recent-chip') ? item.querySelector('span')?.textContent : null;
          if (!bookmark && !term) return;
          if (!menu.isConnected) {
            document.head.append(css);
            document.body.append(menu);
          }
          menu.replaceChildren();
          const button = (label, action, value, symbol) => {
            const control = document.createElement('button');
            control.type = 'button';
            control.classList.toggle('delete', action.startsWith('delete'));
            const image = document.createElement('img');
            image.className = 'tool-icon';
            image.alt = '';
            image.src = 'soulo-asset://symbol/' + symbol;
            control.append(document.createTextNode(label), image);
            control.addEventListener('click', event => {
              if (!event.isTrusted || (heldItem && event.detail)) return;
              dismissItemMenu();
              if (action === 'editLink') {
                document.dispatchEvent(new CustomEvent('soulo:edit-link', {detail:value}));
                return;
              }
              if (action === 'manageQuickLinks' && document.querySelector('[data-soulo-link-manager]')) {
                document.dispatchEvent(new Event('soulo:manage-links'));
                return;
              }
              window.webkit.messageHandlers.\(channel).postMessage(['homeItemAction', JSON.stringify([action, value])]);
            });
            return control;
          };
          if (local) menu.append(
            button(item.dataset.editLabel, 'editLink', item.dataset.key, 'pencil'),
            button(\(manage), 'manageQuickLinks', href, 'square.grid.2x2')
          );
          else if (bookmark) menu.append(
            button(\(manage), 'manageQuickLinks', href, 'square.grid.2x2'),
            button(\(newTab), 'openBookmarkNew', href, 'plus.square'),
            button(\(privateTab), 'openBookmarkPrivate', href, 'eye.slash'),
            button(\(favorites), 'favorites', href, 'bookmark')
          );
          if (!local) menu.append(button(bookmark ? \(unpin) : \(delete), bookmark ? 'deleteBookmark' : 'deleteSearch', bookmark ? href : term, 'trash'));
          menu.setAttribute('aria-label', item.getAttribute('aria-label') || item.querySelector('span')?.textContent || \(delete));
          heldItem = item;
          heldItem.dataset.souloHeldItem = '';
          // A modal dialog would make the original touch target inert and
          // interrupt a drag. Keep the grid active until the finger lifts.
          document.body.append(shade);
          menu.show();
          const rect = item.getBoundingClientRect();
          const width = menu.offsetWidth, height = menu.offsetHeight;
          const left = Math.max(12, Math.min(rect.left, innerWidth - width - 12));
          const below = rect.bottom + 6;
          const top = Math.max(12, below + height <= innerHeight - 12 ? below : rect.top - height - 6);
          menu.style.left = left + 'px';
          menu.style.top = top + 'px';
        };
        // The release that follows a long press can synthesize a click on
        // the shade or an action. Only the next press can choose or dismiss.
        shade.addEventListener('click', () => { if (!heldItem) dismissItemMenu(); });
        window.addEventListener('pointerdown', event => {
          cancelItemPress();
          if (heldItem) delete heldItem.dataset.souloHeldItem;
          heldItem = null;
          const item = itemFor(event);
          if (!event.isTrusted || !event.isPrimary || event.button !== 0 || !item || menu.open) return;
          itemPress = {x:event.clientX, y:event.clientY, timer:setTimeout(() => {
            cancelItemPress();
            openItemMenu(item);
          }, 350)};
        }, {capture:true, passive:true});
        window.addEventListener('pointermove', event => {
          if (itemPress && Math.hypot(event.clientX - itemPress.x, event.clientY - itemPress.y) > 10) cancelItemPress();
        }, {passive:true});
        for (const name of ['pointerup', 'pointercancel', 'scroll']) {
          window.addEventListener(name, cancelItemPress, {capture:true, passive:true});
        }
        const interruptPress = () => { cancelItemPress(); dismissItemMenu(); };
        document.addEventListener('soulo:link-drag', interruptPress);
        document.addEventListener('visibilitychange', interruptPress);
        window.addEventListener('resize', interruptPress);
        window.addEventListener('keydown', event => { if (event.key === 'Escape') interruptPress(); });
        window.addEventListener('contextmenu', event => {
          const item = itemFor(event);
          if (!event.isTrusted || !item) return;
          event.preventDefault();
          if (item.matches('.link-slot')) return;
          cancelItemPress();
          openItemMenu(item);
        });
        """
    }

    static func scripts(for module: CustomizationModule, observeSurfaces: Bool, data: CustomizationHTMLData,
                        initialStorage: [String: String], templateState: String? = nil) -> [WKUserScript] {
        let actions = CustomizationHTML.actions(for: module)
        let names = actions.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        let icons = actions.map { action in
            let symbol = action == .tabs ? "square.on.square" : action.symbol
            return "\"\(action.rawValue)\":\"\(symbol)\""
        }.joined(separator: ",")
        let actionLabels = Dictionary(uniqueKeysWithValues: actions.map { ($0.rawValue, $0.title) })
        let actionLabelsJSON = jsonLiteral(actionLabels, fallback: "{}")
        let storageJSON = jsonLiteral(initialStorage, fallback: "{}")
        let images = CustomizationHTMLAssets.imageNames.map { "\"\($0)\"" }.joined(separator: ",")
        let encoded = jsonLiteral(data, fallback: "{}")
        let api = """
        (() => {
          const request = (operation, value) => {
            if (typeof value !== 'string' || value.length > 4096) return;
            document.dispatchEvent(new CustomEvent('\(event)', { detail: JSON.stringify([operation, value]) }));
          };
          const resource = (kind, name) => typeof name === 'string' && name.length <= 100
            ? 'soulo-asset://' + kind + '/' + encodeURIComponent(name) : '';
          let liveData = \(encoded);
          let markedPrivateRead = false;
          const markPrivateRead = () => {
            if (markedPrivateRead) return;
            markedPrivateRead = true;
            document.dispatchEvent(new CustomEvent('soulo:taint', { detail: '1' }));
          };

          // Persistent per-module storage (backs both window.localStorage and Soulo.getState/setState)
          const storeMap = Object.create(null);
          const seedStore = \(storageJSON);
          if (seedStore && typeof seedStore === 'object') {
            for (const [k, v] of Object.entries(seedStore)) {
              if (typeof v === 'string') storeMap[k] = v;
            }
          }
          let storageFlushTimer = 0;
          const flushStorage = () => {
            if (storageFlushTimer) clearTimeout(storageFlushTimer);
            storageFlushTimer = setTimeout(() => {
              storageFlushTimer = 0;
              try {
                const payload = JSON.stringify(storeMap);
                if (payload.length <= 131072) {
                  document.dispatchEvent(new CustomEvent('soulo:storage-sync', { detail: payload }));
                }
              } catch {}
            }, 30);
          };
          const flushStorageNow = () => {
            if (storageFlushTimer) { clearTimeout(storageFlushTimer); storageFlushTimer = 0; }
            try {
              const payload = JSON.stringify(storeMap);
              if (payload.length <= 131072) {
                document.dispatchEvent(new CustomEvent('soulo:storage-sync', { detail: payload }));
              }
            } catch {}
          };
          const storageShim = {
            get length() { return Object.keys(storeMap).length; },
            key(index) { return Object.keys(storeMap)[Number(index)] ?? null; },
            getItem(key) {
              const k = String(key);
              return Object.prototype.hasOwnProperty.call(storeMap, k) ? storeMap[k] : null;
            },
            setItem(key, value) {
              storeMap[String(key)] = String(value);
              flushStorage();
            },
            removeItem(key) {
              delete storeMap[String(key)];
              flushStorage();
            },
            clear() {
              for (const k of Object.keys(storeMap)) delete storeMap[k];
              flushStorageNow();
            }
          };
          try { Object.defineProperty(window, 'localStorage', { value: storageShim, configurable: true }); } catch {}

          const makeContext = () => {
            const obj = {
              version: 2,
              wrapQuickLinks: liveData.wrapQuickLinks === true,
              page: '\(module.rawValue)',
              actions: Object.freeze([\(names)]),
              actionLabels: Object.freeze(\(actionLabelsJSON)),
              icons: Object.freeze({\(icons)}),
              images: Object.freeze([\(images)])
            };
            for (const key of ['bookmarks', 'quickLinks', 'recentSearches', 'recentlyClosed', 'searchScopes']) {
              const items = Object.freeze((liveData[key] || []).map(item => Object.freeze(item)));
              Object.defineProperty(obj, key, { enumerable: true, get: () => { markPrivateRead(); return items; } });
            }
            const controls = liveData.searchControls;
            Object.defineProperty(obj, 'searchControls', { get: () => { markPrivateRead(); return controls; } });
            return Object.freeze(obj);
          };
          // Apply the native preference to previously saved Home templates too.
          const syncQuickLinkLayout = () => document.documentElement?.classList.toggle('soulo-wrap-quick-links', context.wrapQuickLinks);
          let context = makeContext();
          syncQuickLinkLayout();
          document.addEventListener('DOMContentLoaded', syncQuickLinkLayout, {once:true});
          document.addEventListener('soulo:internal-data', event => {
            try {
              liveData = JSON.parse(event.detail);
              context = makeContext();
              syncQuickLinkLayout();
              document.dispatchEvent(new CustomEvent('soulo:contextchange', { detail: context }));
            } catch {}
          });

          // Full native-bridged HTTPS fetch() shim (GET/HEAD/POST/PUT/PATCH/DELETE + headers + body, CORS-free)
          let nextReqId = 0;
          const pendingFetch = new Map();
          const decodeBase64 = b64 => {
            const bin = atob(b64);
            const arr = new Uint8Array(bin.length);
            for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
            return arr;
          };
          const makeHeaders = (rawHeaders, contentType) => {
            const map = Object.create(null);
            if (rawHeaders && typeof rawHeaders === 'object') {
              for (const [k, v] of Object.entries(rawHeaders)) map[String(k).toLowerCase()] = String(v);
            }
            if (!map['content-type'] && contentType) map['content-type'] = contentType;
            return {
              get: name => map[String(name || '').toLowerCase()] ?? null,
              has: name => Object.prototype.hasOwnProperty.call(map, String(name || '').toLowerCase()),
              forEach: cb => { for (const [k, v] of Object.entries(map)) cb(v, k); },
              entries: () => Object.entries(map)[Symbol.iterator]()
            };
          };
          const makeResponse = res => {
            const rawBody = typeof res.body === 'string' ? res.body : '';
            const isB64 = !!res.isBase64;
            const ct = res.contentType || 'application/octet-stream';
            const getBytes = () => isB64 ? decodeBase64(rawBody) : new TextEncoder().encode(rawBody);
            const getText = () => isB64 ? new TextDecoder().decode(decodeBase64(rawBody)) : rawBody;
            return {
              ok: !!res.ok,
              status: Number(res.status || 0),
              statusText: String(res.statusText || ''),
              url: String(res.url || ''),
              headers: makeHeaders(res.headers, ct),
              text: () => Promise.resolve().then(getText),
              json: () => Promise.resolve().then(() => JSON.parse(getText())),
              arrayBuffer: () => Promise.resolve().then(() => getBytes().buffer),
              blob: () => Promise.resolve().then(() => new Blob([getBytes()], { type: ct })),
              clone: () => makeResponse(res)
            };
          };
          document.addEventListener('soulo:fetch-response', ev => {
            try {
              const res = JSON.parse(ev.detail);
              const entry = pendingFetch.get(res.id);
              if (!entry) return;
              pendingFetch.delete(res.id);
              if (res.error) entry.reject(new TypeError(res.error));
              else entry.resolve(makeResponse(res));
            } catch {}
          });
          const normalizeHeaders = raw => {
            if (!raw) return undefined;
            const out = {};
            if (typeof raw.forEach === 'function') {
              raw.forEach((v, k) => { out[String(k)] = String(v); });
            } else if (Array.isArray(raw)) {
              for (const pair of raw) if (Array.isArray(pair) && pair.length >= 2) out[String(pair[0])] = String(pair[1]);
            } else if (typeof raw === 'object') {
              for (const [k, v] of Object.entries(raw)) out[String(k)] = String(v);
            }
            return out;
          };
          const souloFetch = (input, init) => new Promise((resolve, reject) => {
            try {
              const rawUrl = typeof input === 'string' ? input : (input && typeof input.url === 'string' ? input.url : String(input || ''));
              const method = (init && init.method ? String(init.method) : (input && input.method ? String(input.method) : 'GET')).toUpperCase();
              const headers = normalizeHeaders((init && init.headers) || (input && input.headers));
              let body;
              if (init && init.body != null) {
                if (typeof init.body === 'string') body = init.body;
                else if (init.body instanceof URLSearchParams) body = init.body.toString();
                else body = String(init.body);
              }
              const id = 'f' + (++nextReqId);
              pendingFetch.set(id, { resolve, reject });
              const payload = JSON.stringify({ id, url: rawUrl, method, headers, body });
              document.dispatchEvent(new CustomEvent('soulo:fetch-request', { detail: payload }));
            } catch (err) {
              reject(err);
            }
          });
          try { Object.defineProperty(window, 'fetch', { value: souloFetch, configurable: true, writable: false }); } catch {}

          // Native CoreLocation geolocation shim
          const pendingGeo = new Map();
          document.addEventListener('soulo:geo-response', ev => {
            try {
              const res = JSON.parse(ev.detail);
              const entry = pendingGeo.get(res.id);
              if (!entry) return;
              pendingGeo.delete(res.id);
              if (res.ok) {
                entry.success({
                  coords: {
                    latitude: res.latitude,
                    longitude: res.longitude,
                    accuracy: res.accuracy || 1000,
                    altitude: null,
                    altitudeAccuracy: null,
                    heading: null,
                    speed: null
                  },
                  timestamp: res.timestamp || Date.now()
                });
              } else if (typeof entry.error === 'function') {
                entry.error({
                  code: res.errorCode || 2,
                  message: res.errorMessage || 'Location unavailable',
                  PERMISSION_DENIED: 1,
                  POSITION_UNAVAILABLE: 2,
                  TIMEOUT: 3
                });
              }
            } catch {}
          });
          const geoBridge = Object.freeze({
            getCurrentPosition: (success, error, options) => {
              if (typeof success !== 'function') return;
              const id = 'g' + (++nextReqId);
              const timeout = options && Number.isFinite(options.timeout) ? Math.max(1000, Math.min(12000, Number(options.timeout))) : 8000;
              const maximumAge = options && Number.isFinite(options.maximumAge) ? Math.max(0, Number(options.maximumAge)) : 600000;
              pendingGeo.set(id, { success, error });
              document.dispatchEvent(new CustomEvent('soulo:geo-request', { detail: JSON.stringify({ id, timeout, maximumAge }) }));
            },
            watchPosition: (success, error, options) => {
              geoBridge.getCurrentPosition(success, error, options);
              return 1;
            },
            clearWatch: () => {}
          });
          try { Object.defineProperty(navigator, 'geolocation', { value: geoBridge, configurable: true }); } catch {}

          // Document-private JSON. Do not mix this with module-wide localStorage.
          let templateJSON = \(jsonLiteral(templateState, fallback: "null"));
          const getTemplateState = () => {
            markPrivateRead();
            try { return JSON.parse(templateJSON); } catch { return null; }
          };
          const setTemplateState = value => {
            try {
              const json = JSON.stringify(value);
              if (templateJSON === null || typeof json !== 'string' ||
                  new TextEncoder().encode(json).byteLength > \(CustomizationLibrary.maximumHTMLStorageBytes)) return false;
              document.dispatchEvent(new CustomEvent('soulo:template-save', {detail: json}));
              templateJSON = json;
              return true;
            } catch { return false; }
          };
          const stateKey = '__soulo_state__';
          const getState = () => {
            const raw = storageShim.getItem(stateKey);
            if (!raw) return null;
            try { return JSON.parse(raw); } catch { return null; }
          };
          const setState = value => {
            try {
              if (value == null) storageShim.removeItem(stateKey);
              else storageShim.setItem(stateKey, JSON.stringify(value));
              flushStorageNow();
              return true;
            } catch { return false; }
          };
          const haptic = style => {
            document.dispatchEvent(new CustomEvent('soulo:haptic', { detail: String(style || 'light') }));
          };
          const setChrome = opts => {
            if (!opts || typeof opts !== 'object') return;
            try {
              const payload = {};
              if (typeof opts.showTopTabs === 'boolean') payload.showTopTabs = opts.showTopTabs;
              if (typeof opts.showTopMenu === 'boolean') payload.showTopMenu = opts.showTopMenu;
              if (typeof opts.modalOpen === 'boolean') payload.modalOpen = opts.modalOpen;
              document.dispatchEvent(new CustomEvent('soulo:chrome', { detail: JSON.stringify(payload) }));
            } catch {}
          };

          Object.defineProperty(window, 'Soulo', { value: Object.freeze({
            getContext: () => context,
            perform: action => request('perform', action),
            search: query => request('search', query),
            selectSearchScope: id => request('searchScope', id),
            searchOnPlatform: (query, id) => request('searchPlatform', JSON.stringify([query, id])),
            voiceSearch: () => request('voice', ''),
            newTabAction: (action, value) => request('newTabAction', JSON.stringify([action, value])),
            open: url => request('open', url),
            fetch: souloFetch,
            getState,
            setState,
            ...(templateJSON === null ? {} : {getTemplateState, setTemplateState}),
            setChrome,
            haptic,
            icon: name => resource('symbol', name),
            image: name => resource('image', name)
          }) });
        })();
        """
        let receiver = """
        (() => {
          let activation = null;
          const send = (operation, value) => {
            if (!activation || activation.read || performance.now() - activation.at > 800 ||
                (activation.type === 'drop' && operation !== 'newTabAction') ||
                typeof value !== 'string' || value.length > 4096) return;
            activation.read = true;
            window.webkit.messageHandlers.\(channel).postMessage([operation, value]);
          };
          const rememberInteraction = event => {
            if (!event.isTrusted) return;
            activation = { at: performance.now(), type: event.type, read: false };
            if (event.type === 'click' && event.target instanceof Element && event.target.closest('[data-soulo-held-item]')) {
              event.preventDefault();
              event.stopImmediatePropagation();
              activation = null;
              return;
            }
            if (event.type !== 'click') return;
            const anchor = event.target instanceof Element && event.target.closest('a[href]');
            if (!anchor) return;
            const url = anchor.getAttribute('href');
            if (url.startsWith('soulo-custom://action/')) {
              event.preventDefault();
              send('perform', url.slice('soulo-custom://action/'.length));
            } else if (url.toLowerCase().startsWith('https://') || url.toLowerCase().startsWith('http://')) {
              event.preventDefault();
              send('open', url);
            }
          };
          window.addEventListener('click', rememberInteraction, true);
          if (\(module == .newTab)) window.addEventListener('drop', rememberInteraction, true);
          window.addEventListener('keydown', event => {
            if (event.key === 'Enter' || event.key === ' ') rememberInteraction(event);
          }, true);
          document.addEventListener('\(event)', event => {
            if (typeof event.detail !== 'string' || event.detail.length > 4200) return;
            try {
              const value = JSON.parse(event.detail);
              if (Array.isArray(value) && value.length === 2) send(value[0], value[1]);
            } catch {}
          });
          document.addEventListener('soulo:taint', () => {
            window.webkit.messageHandlers.\(channel).postMessage(['taint', '1']);
          });
          document.addEventListener('soulo:fetch-request', event => {
            if (typeof event.detail !== 'string' || event.detail.length > 280000) return;
            window.webkit.messageHandlers.\(channel).postMessage(['fetch', event.detail]);
          });
          document.addEventListener('soulo:geo-request', event => {
            if (typeof event.detail !== 'string' || event.detail.length > 512) return;
            window.webkit.messageHandlers.\(channel).postMessage(['geo', event.detail]);
          });
          document.addEventListener('soulo:template-save', event => {
            if (typeof event.detail !== 'string' || event.detail.length > \(CustomizationLibrary.maximumHTMLStorageBytes)) return;
            window.webkit.messageHandlers.\(channel).postMessage(['templateState', event.detail]);
          });
          document.addEventListener('soulo:storage-sync', event => {
            if (typeof event.detail !== 'string' || event.detail.length > 132000) return;
            window.webkit.messageHandlers.\(channel).postMessage(['storage', event.detail]);
          });
          document.addEventListener('soulo:haptic', event => {
            if (typeof event.detail !== 'string' || event.detail.length > 32) return;
            window.webkit.messageHandlers.\(channel).postMessage(['haptic', event.detail]);
          });
          document.addEventListener('soulo:chrome', event => {
            if (typeof event.detail !== 'string' || event.detail.length > 256) return;
            window.webkit.messageHandlers.\(channel).postMessage(['chrome', event.detail]);
          });
        })();
        """
        var scripts = [
            WKUserScript(source: api, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page),
            WKUserScript(source: receiver, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
        ]
        let observe = """
            (() => {
              const painted = () => {
                const id = document.querySelector('meta[name="soulo-render-id"]')?.content;
                if (id) window.webkit.messageHandlers.\(channel).postMessage(['firstFrame', id]);
              };
              requestAnimationFrame(() => requestAnimationFrame(painted));
              const layoutDialog = document.getElementById('cfg-modal');
              if (document.getElementById('bottom-slots') && layoutDialog) {
                layoutDialog.style.alignItems = 'center';
                \(module == .home ? homeItemMenuScript : "")
                const isBlank = event => event.target instanceof Element &&
                  !event.target.closest('button, a, form, input, textarea, select, [contenteditable], [role="dialog"], [data-soulo-surface="title"], [data-soulo-surface="subtitle"]');
                const open = () => {
                  const legacy = document.getElementById('open-cfg');
                  if (legacy) legacy.click();
                  else document.dispatchEvent(new Event('soulo:home-layout'));
                };
                let press;
                const cancel = () => { if (press) clearTimeout(press.timer); press = null; };
                window.addEventListener('pointerdown', event => {
                  cancel();
                  if (!event.isPrimary || event.button !== 0 || !isBlank(event) ||
                      document.querySelector('.soulo-home-item-menu[open]') ||
                      !layoutDialog.classList.contains('hidden') ||
                      document.documentElement.classList.contains('soulo-hide-toolbar')) return;
                  press = {x: event.clientX, y: event.clientY, timer: setTimeout(() => { cancel(); open(); }, 520)};
                }, {passive: true});
                window.addEventListener('pointermove', event => {
                  if (press && Math.hypot(event.clientX - press.x, event.clientY - press.y) > 10) cancel();
                }, {passive: true});
                for (const name of ['pointerup', 'pointercancel', 'scroll']) window.addEventListener(name, cancel, {passive: true});
                window.addEventListener('contextmenu', event => {
                  if (isBlank(event)) event.preventDefault();
                });
              }
              if (!\(observeSurfaces)) return;
              const input = document.querySelector('form[data-soulo-search-controls] input[type=search]');
              if (input && \(module == .home)) {
                // Animate from the whole pill including the two buttons.
                const form = input.closest('form[data-soulo-search-controls]');
                (form || input).dataset.souloSurface = 'inline';
                input.readOnly = true;
                input.inputMode = 'none';
                const activate = event => {
                  if (!event.isTrusted) return;
                  event.preventDefault();
                  input.blur();
                  window.webkit.messageHandlers.\(channel).postMessage(['focusHome', '']);
                };
                input.addEventListener('click', activate);
                input.addEventListener('keydown', event => {
                  if (event.key === 'Enter' || event.key === ' ') activate(event);
                });
              }
              const send = () => {
                const targets = (() => { \(CustomizationHTMLArtwork.captureTargets) })();
                window.webkit.messageHandlers.\(channel).postMessage(['surfaces',
                  JSON.stringify({
                    id: document.querySelector('meta[name="soulo-render-id"]')?.content,
                    width: innerWidth, height: innerHeight,
                    targets: targets.filter(target => target.action.startsWith('surface:'))
                  })]);
              };
              let frame = 0;
              const schedule = () => {
                if (frame) return;
                frame = requestAnimationFrame(() => { frame = 0; send(); });
              };
              const observer = new ResizeObserver(schedule);
              observer.observe(document.documentElement);
              // A centered search field can move without changing size when
              // a row wraps or a module is hidden in the layout editor.
              const main = document.querySelector('main');
              if (main) observer.observe(main);
              document.querySelectorAll('[data-soulo-surface]').forEach(node => observer.observe(node));
              window.addEventListener('load', schedule);
              window.addEventListener('resize', schedule);
              window.addEventListener('scroll', schedule, { passive: true });
              schedule();
            })();
            """
        if module.isLanding {
            scripts.append(WKUserScript(source: catalogCollections, injectionTime: .atDocumentEnd,
                                        forMainFrameOnly: true, in: .page))
        }
        if module.isLanding, let layoutScript = CustomizationTemplateLayout.script {
            scripts.append(WKUserScript(source: layoutScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        scripts.append(WKUserScript(source: observe, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        scripts.append(WKUserScript(source: CustomizationHTMLSearch.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        return scripts
    }
}

struct CustomizationHTMLView: View {
    let html: CustomizationHTML
    var module: CustomizationModule = .home
    var fillsViewport = false
    var drawsWallpaper = true
    var artwork: CustomizationHTMLArtwork? = nil
    var htmlData: CustomizationHTMLData = .init()
    var persistsStorage = false
    var hostsNativeSearch = false
    var hidesToolbar = false
    var onSurfaces: ((CustomizationHTMLSurfaceLayout) -> Void)? = nil
    var onChromeChange: ((CustomizationHTMLChromeState) -> Void)? = nil
    var onBackgroundTap: (() -> Void)? = nil
    var onAction: ((HomeToolbarAction) -> Void)? = nil
    var onNavigate: ((URL) -> Void)? = nil
    var onSearch: ((String) -> Void)? = nil
    var onSearchScope: ((SearchGroupScope) -> Void)? = nil
    var onSearchPlatform: ((String, SearchPlatform) -> Void)? = nil
    var onVoiceSearch: (() -> Void)? = nil
    var onNewTabAction: ((String, String) -> Void)? = nil
    var onHomeItemAction: ((String, String) -> Void)? = nil
    var onArtwork: ((CustomizationHTMLArtwork?) -> Void)? = nil
    var onSnapshot: ((UIImage?) -> Void)? = nil
    @State private var renderedHTML: CustomizationHTML?
    @State private var bookmarkIcons: [URL: String] = [:]

    private var bookmarkIconOrigins: Set<URL> {
        Set((htmlData.bookmarks + htmlData.quickLinks).compactMap { WebsiteFaviconService.iconURL(for: $0.url) })
    }

    private var contextWithIcons: CustomizationHTMLData {
        var context = htmlData
        func withIcon(_ item: CustomizationHTMLData.BookmarkItem) -> CustomizationHTMLData.BookmarkItem {
            guard let key = WebsiteFaviconService.iconURL(for: item.url), let icon = bookmarkIcons[key] else {
                return item
            }
            return .init(title: item.title, url: item.url, favicon: icon, id: item.id, isFavorite: item.isFavorite)
        }
        context.bookmarks = htmlData.bookmarks.map(withIcon)
        context.quickLinks = htmlData.quickLinks.map(withIcon)
        return context
    }

    private var previewHeight: CGFloat {
        switch html.landingPreset {
        case .studio, .reading: 225
        case .focus, .notepad: 276
        case nil: CustomizationHTML.previewHeight
        }
    }

    private var usableArtwork: CustomizationHTMLArtwork? {
        guard let artwork else { return nil }
        // Legacy JPEG artwork drops alpha channel and paints black over wallpaper pages; skip it.
        if html.usesWallpaper, artwork.imageData.starts(with: [0xFF, 0xD8]) { return nil }
        return artwork
    }

    var body: some View {
        ZStack {
            if html.usesWallpaper && !hostsNativeSearch && drawsWallpaper {
                CustomizationWallpaperBackdrop()
            }
            HTMLEmbed(html: html, module: module, htmlData: contextWithIcons, persistsStorage: persistsStorage,
                      hostsNativeSearch: hostsNativeSearch, hidesToolbar: hidesToolbar, onSurfaces: onSurfaces,
                      onChromeChange: onChromeChange, onBackgroundTap: onBackgroundTap, onAction: onAction, onNavigate: onNavigate, onSearch: onSearch,
                      onSearchScope: onSearchScope, onSearchPlatform: onSearchPlatform,
                      onVoiceSearch: onVoiceSearch, onNewTabAction: onNewTabAction, onHomeItemAction: onHomeItemAction,
                      onFirstFrame: { renderedHTML = $0 }, onReady: contentReady)
                // User scripts contain initial context. Never reuse a template's
                // local shortcuts when switching to a different home document.
                .id(persistsStorage || (module == .home && hostsNativeSearch) ? html.source : nil)
                .id(hostsNativeSearch)
                .id(persistsStorage)
                .id(html.landingPreset)
                .accessibilityIdentifier("customization.html.document")
            if renderedHTML != html, let artwork = usableArtwork, let image = UIImage(data: artwork.imageData) {
                GeometryReader { geometry in
                    let artRatio = image.size.width / max(1, image.size.height)
                    let pageRatio = geometry.size.width / max(1, geometry.size.height)
                    if abs(artRatio - pageRatio) < 0.12 {
                        Image(uiImage: image).resizable()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .onAppear { BrowserStartupTrace.mark("custom_home_artwork_visible") }
                        if abs(artRatio - pageRatio) < 0.035, let onAction {
                            cachedControls(artwork.targets, size: geometry.size, onAction: onAction)
                        }
                    }
                }
            }
        }
        .frame(height: fillsViewport ? nil : previewHeight)
        .background {
            if html.landingPreset != nil { Color(uiColor: .systemGroupedBackground) }
            else if !html.usesWallpaper { Color(hex: "192B43") }
        }
        .modifier(CustomizationScrollEdgeEffectHiddenModifier())
        .clipped()
        .task(id: renderedHTML == html ? bookmarkIconOrigins : []) {
            guard renderedHTML == html else { return }
            await loadBookmarkIcons()
        }
    }

    private func loadBookmarkIcons() async {
        let origins = bookmarkIconOrigins
        bookmarkIcons = bookmarkIcons.filter { origins.contains($0.key) }
        let missing = origins.subtracting(bookmarkIcons.keys)
        await withTaskGroup(of: (URL, String?).self) { group in
            for origin in missing {
                group.addTask { (origin, await WebsiteFaviconService.shared.dataURL(for: origin.absoluteString)) }
            }
            for await (origin, icon) in group {
                guard !Task.isCancelled else { break }
                if let icon { bookmarkIcons[origin] = icon }
            }
        }
    }

    private func cachedControls(_ targets: [CustomizationHTMLArtwork.Target], size: CGSize,
                                onAction: @escaping (HomeToolbarAction) -> Void) -> some View {
        let allowed = CustomizationHTML.actions(for: module)
        return ForEach(Array(targets.prefix(24).enumerated()), id: \.offset) { _, target in
            if target.isVisible, let action = HomeToolbarAction(rawValue: target.action), allowed.contains(action) {
                Button { onAction(action) } label: {
                    Color.clear
                        .frame(width: target.width * size.width, height: target.height * size.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(target.label.isEmpty ? action.title : String(target.label.prefix(80)))
                .position(x: (target.x + target.width / 2) * size.width, y: (target.y + target.height / 2) * size.height)
            }
        }
        .onAppear {
            if !targets.isEmpty { BrowserStartupTrace.mark("custom_home_cached_controls_ready") }
        }
    }

    private func contentReady(_ document: CustomizationHTML, _ webView: WKWebView) {
        renderedHTML = document
        if let customWebView = webView as? CustomizationWebView {
            customWebView.enforceTransparentChrome()
        }
        if let onSnapshot, webView.bounds.width > 10, webView.bounds.height > 10 {
            let snapConfig = WKSnapshotConfiguration()
            snapConfig.afterScreenUpdates = true
            webView.takeSnapshot(with: snapConfig) { image, _ in
                onSnapshot(image)
            }
        }
        guard let onArtwork else { return }
        guard !hidesToolbar else { return }
        // The editor's mock search and background are drawn live. Only the
        // applied page produces transparent foreground artwork for this mode.
        if document.usesWallpaper && !hostsNativeSearch { onArtwork(nil); return }
        if let artwork, !artwork.targets.isEmpty, let image = UIImage(data: artwork.imageData),
           abs(image.size.width / max(1, image.size.height) - webView.bounds.width / max(1, webView.bounds.height)) < 0.035 {
            return
        }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        webView.takeSnapshot(with: configuration) { image, _ in
            guard let imageData = ((hostsNativeSearch || document.usesWallpaper) ? image?.pngData() : image?.jpegData(compressionQuality: 0.86))
            else { onArtwork(nil); return }
            webView.callAsyncJavaScript(CustomizationHTMLArtwork.captureTargets, arguments: [:],
                                        in: nil, in: .defaultClient) { result in
                let nativeValue = (try? result.get()) as? [[String: Any]]
                let encoded = nativeValue.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                let targets = encoded.flatMap { try? JSONDecoder().decode([CustomizationHTMLArtwork.Target].self, from: $0) } ?? []
                onArtwork(CustomizationHTMLArtwork(imageData: imageData, targets: targets.filter(\.isVisible)))
            }
        }
    }
}

private struct CustomizationScrollEdgeEffectHiddenModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .all)
        } else {
            content
        }
    }
}

/// Transparent WKWebView that disables iOS 26 scroll edge pockets and masks its uninitialized
/// compositor layer until WebKit paints the first transparent frame over Soulo's wallpaper.
private final class CustomizationWebView: WKWebView {
    private var initialRevealMask: CALayer?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        enforceTransparentChrome()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        enforceTransparentChrome()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        enforceTransparentChrome()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        enforceTransparentChrome()
        guard let initialRevealMask else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        initialRevealMask.frame = bounds
        CATransaction.commit()
    }

    func enforceTransparentChrome() {
        if isOpaque { isOpaque = false }
        if backgroundColor != .clear { backgroundColor = .clear }
        if underPageBackgroundColor != .clear { underPageBackgroundColor = .clear }
        if scrollView.backgroundColor != .clear { scrollView.backgroundColor = .clear }
        if scrollView.contentInsetAdjustmentBehavior != .never { scrollView.contentInsetAdjustmentBehavior = .never }
        if scrollView.automaticallyAdjustsScrollIndicatorInsets { scrollView.automaticallyAdjustsScrollIndicatorInsets = false }
        if scrollView.showsVerticalScrollIndicator { scrollView.showsVerticalScrollIndicator = false }
        if scrollView.showsHorizontalScrollIndicator { scrollView.showsHorizontalScrollIndicator = false }
        if scrollView.clipsToBounds { scrollView.clipsToBounds = false }
        if #available(iOS 26.0, *) {
            if !scrollView.topEdgeEffect.isHidden { scrollView.topEdgeEffect.isHidden = true }
            if !scrollView.bottomEdgeEffect.isHidden { scrollView.bottomEdgeEffect.isHidden = true }
            if !scrollView.leftEdgeEffect.isHidden { scrollView.leftEdgeEffect.isHidden = true }
            if !scrollView.rightEdgeEffect.isHidden { scrollView.rightEdgeEffect.isHidden = true }
            if obscuredContentInsets != .zero { obscuredContentInsets = .zero }
        }
    }

    func prepareInitialContentReveal() {
        guard initialRevealMask == nil else { return }
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.frame = bounds
        mask.opacity = 0
        initialRevealMask = mask
        layer.mask = mask
    }

    func revealInitialContent() {
        guard let mask = initialRevealMask else { return }
        if layer.mask === mask { layer.mask = nil }
        initialRevealMask = nil
    }
}

private struct HTMLEmbed: UIViewRepresentable {
    let html: CustomizationHTML
    let module: CustomizationModule
    let htmlData: CustomizationHTMLData
    let persistsStorage: Bool
    let hostsNativeSearch: Bool
    let hidesToolbar: Bool
    var onSurfaces: ((CustomizationHTMLSurfaceLayout) -> Void)?
    var onChromeChange: ((CustomizationHTMLChromeState) -> Void)?
    var onBackgroundTap: (() -> Void)?
    var onAction: ((HomeToolbarAction) -> Void)?
    var onNavigate: ((URL) -> Void)?
    var onSearch: ((String) -> Void)?
    var onSearchScope: ((SearchGroupScope) -> Void)?
    var onSearchPlatform: ((String, SearchPlatform) -> Void)?
    var onVoiceSearch: (() -> Void)?
    var onNewTabAction: ((String, String) -> Void)?
    var onHomeItemAction: ((String, String) -> Void)?
    var onFirstFrame: (CustomizationHTML) -> Void
    var onReady: (CustomizationHTML, WKWebView) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.setURLSchemeHandler(CustomizationHTMLAssets(), forURLScheme: CustomizationHTMLAssets.scheme)
        let controller = configuration.userContentController
        let savedStorage = persistsStorage ? initialStorage() : [:]
        let templateState = persistsStorage
            ? (CustomizationLibrary.shared.templateState(for: html, module: module) ?? "null") : nil
        for script in CustomizationHTMLBridge.scripts(for: module, observeSurfaces: hostsNativeSearch,
                                                      data: htmlData, initialStorage: savedStorage, templateState: templateState) {
            controller.addUserScript(script)
        }
        controller.add(context.coordinator, contentWorld: .defaultClient, name: CustomizationHTMLBridge.channel)
        let view = CustomizationWebView(frame: .zero, configuration: configuration)
        view.scrollView.bounces = false
        view.scrollView.contentInset = .zero
        view.navigationDelegate = context.coordinator
        view.allowsLinkPreview = false
        if html.usesWallpaper {
            view.prepareInitialContentReveal()
        }
        if onBackgroundTap != nil {
            let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.backgroundTap))
            tap.cancelsTouchesInView = false
            tap.delegate = context.coordinator
            view.addGestureRecognizer(tap)
        }
        context.coordinator.initialData = htmlData
        return view
    }

    private func initialStorage() -> [String: String] {
        var storage = CustomizationLibrary.shared.htmlStorage(for: module)
        let legacyKey = "customization.nativePreset." + module.rawValue
        let defaults = UserDefaults.standard
        switch html.landingPreset {
        case .notepad:
            let key = CustomizationExamples.LandingPreset.noteKey
            if storage[key] == nil { storage[key] = defaults.string(forKey: legacyKey + ".note") }
        case .focus:
            let key = CustomizationExamples.LandingPreset.timerKey
            if storage[key] == nil, let remaining = defaults.object(forKey: legacyKey + ".remaining") as? Double,
               remaining.isFinite {
                let end = (defaults.object(forKey: legacyKey + ".deadline") as? Date)?.timeIntervalSince1970 ?? 0
                if let data = try? JSONEncoder().encode(["remaining": remaining, "deadline": end * 1000]) {
                    storage[key] = String(decoding: data, as: UTF8.self)
                }
            }
        default: break
        }
        return storage
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        if let customView = view as? CustomizationWebView {
            customView.enforceTransparentChrome()
        }
        let style: UIUserInterfaceStyle = html.usesWallpaper || html.landingPreset != nil
            ? (context.environment.colorScheme == .dark ? .dark : .light) : .unspecified
        if view.overrideUserInterfaceStyle != style { view.overrideUserInterfaceStyle = style }
        let allowsPinch = !html.disablesZoom
        if view.scrollView.pinchGestureRecognizer?.isEnabled != allowsPinch {
            view.scrollView.pinchGestureRecognizer?.isEnabled = allowsPinch
        }
        coordinator.owner = self
        if coordinator.loaded != html { coordinator.load(html, in: view) }
        coordinator.updateDataIfNeeded(htmlData, in: view)
        coordinator.updateToolbarVisibility(in: view)
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.cancelPendingTasks()
        view.configuration.userContentController.removeScriptMessageHandler(
            forName: CustomizationHTMLBridge.channel, contentWorld: .defaultClient)
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
        var owner: HTMLEmbed
        var loaded: CustomizationHTML?
        var initialData: CustomizationHTMLData?
        private var pushedData: CustomizationHTMLData?
        private var initialNavigation: WKNavigation?
        private var renderID: UUID?
        private var allowsInitialPage = false
        private var ready = false
        private var retried = false
        private var toolbarHidden = false
        private var chromeState = CustomizationHTMLChromeState()
        private var templateLayout: CustomizationTemplateLayout?
        private var privateDataAccessed = false
        private var recentFetchTimestamps: [Date] = []
        private var activeTasks: [UUID: Task<Void, Never>] = [:]
        private weak var webView: WKWebView?

        init(owner: HTMLEmbed) { self.owner = owner }

        func cancelPendingTasks() {
            activeTasks.values.forEach { $0.cancel() }
            activeTasks.removeAll()
        }

        func load(_ html: CustomizationHTML, in webView: WKWebView) {
            cancelPendingTasks()
            self.webView = webView
            loaded = html
            pushedData = initialData
            ready = false
            let id = UUID()
            renderID = id
            toolbarHidden = false
            templateLayout = CustomizationTemplateLayout.configuration(for: html, module: owner.module,
                                                                       restoresState: owner.persistsStorage)
            let initialChrome = owner.module == .home ? html.defaultHomeChrome : CustomizationHTMLChromeState()
            chromeState = initialChrome
            if owner.onChromeChange != nil {
                Task { @MainActor [weak self] in
                    guard let self, self.renderID == id, self.chromeState == initialChrome else { return }
                    self.owner.onChromeChange?(initialChrome)
                }
            }
            privateDataAccessed = false
            recentFetchTimestamps.removeAll()
            allowsInitialPage = true
            if html.usesWallpaper, let customView = webView as? CustomizationWebView {
                customView.prepareInitialContentReveal()
            }
            initialNavigation = webView.loadHTMLString(
                html.document(hostsNativeSearch: owner.hostsNativeSearch, renderID: id, templateLayout: templateLayout),
                baseURL: nil
            )
        }

        func updateDataIfNeeded(_ data: CustomizationHTMLData, in webView: WKWebView) {
            guard ready, pushedData != data else { return }
            pushedData = data
            if let encoded = try? JSONEncoder().encode(data),
               let literal = try? JSONEncoder().encode(String(decoding: encoded, as: UTF8.self)),
               let jsString = String(data: literal, encoding: .utf8) {
                webView.evaluateJavaScript("document.dispatchEvent(new CustomEvent('soulo:internal-data',{detail:\(jsString)}))",
                                           in: nil, in: .page, completionHandler: nil)
            }
        }

        @objc func backgroundTap() { owner.onBackgroundTap?() }

        func updateToolbarVisibility(in webView: WKWebView) {
            guard ready, owner.hostsNativeSearch, toolbarHidden != owner.hidesToolbar else { return }
            toolbarHidden = owner.hidesToolbar
            let hide = toolbarHidden ? "true" : "false"
            webView.evaluateJavaScript("document.documentElement.classList.toggle('soulo-hide-toolbar', \(hide))",
                                       in: nil, in: .defaultClient, completionHandler: nil)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.world == .defaultClient,
                  let input = message.body as? [String], input.count == 2 else { return }
            let kind = input[0]
            let value = input[1]
            if kind == "firstFrame", value == renderID?.uuidString,
               let document = loaded, let webView = message.webView {
                revealFirstFrame(document, in: webView)
                return
            }
            if kind == "templateState" {
                guard owner.persistsStorage, let document = loaded, document == owner.html,
                      value.utf8.count <= CustomizationLibrary.maximumHTMLStorageBytes else { return }
                do { try CustomizationLibrary.shared.saveTemplateState(value, for: document, module: owner.module) }
                catch {
                    if let view = message.webView {
                        deliverEvent("soulo:template-save-failed", payload: true, in: view)
                    }
                }
                return
            }
            let maxBytes = (kind == "fetch" ? 280_000 : (kind == "storage" ? 132_000 : (kind == "layout" ? 8192 : 4096)))
            guard value.utf8.count <= maxBytes else { return }
            if kind == "focusHome", owner.module == .home, owner.hostsNativeSearch,
               owner.html.usesInlineSearchControls, !chromeState.modalOpen {
                owner.onAction?(.search)
                return
            }
            if kind == "surfaces", owner.hostsNativeSearch,
               let layout = try? JSONDecoder().decode(CustomizationHTMLSurfaceLayout.self, from: Data(value.utf8)),
               layout.id == renderID {
                owner.onSurfaces?(layout)
                return
            }
            if kind == "taint" {
                privateDataAccessed = true
                return
            }
            if kind == "fetch" {
                handleFetchRequest(value, in: message.webView)
                return
            }
            if kind == "geo" {
                handleGeoRequest(value, in: message.webView)
                return
            }
            if kind == "storage" {
                if owner.persistsStorage,
                   let dict = try? JSONDecoder().decode([String: String].self, from: Data(value.utf8)) {
                    CustomizationLibrary.shared.saveHTMLStorage(dict, for: owner.module)
                }
                return
            }
            if kind == "layout" {
                guard let templateLayout, templateLayout.validatedState(value) != nil else { return }
                if owner.persistsStorage {
                    CustomizationLibrary.shared.saveTemplateLayoutData(Data(value.utf8), for: owner.module, id: templateLayout.id)
                }
                return
            }
            if kind == "layoutAction" {
                guard let templateLayout, let action = HomeToolbarAction(rawValue: value),
                      action == .tabs || action == .settings
                      || templateLayout.shortcuts?.contains(where: { $0.id == value }) == true else { return }
                owner.onAction?(action)
                return
            }
            if kind == "layoutOpen" {
                guard templateLayout != nil else { return }
                chromeState.modalOpen = value == "true"
                owner.onChromeChange?(chromeState)
                return
            }
            if kind == "haptic" {
                switch value {
                case "medium": HapticsManager.medium()
                case "selection": HapticsManager.selection()
                case "success": HapticsManager.success()
                default: HapticsManager.light()
                }
                return
            }
            if kind == "chrome" {
                struct Patch: Decodable {
                    let showTopTabs: Bool?
                    let showTopMenu: Bool?
                    let modalOpen: Bool?
                }
                if let patch = try? JSONDecoder().decode(Patch.self, from: Data(value.utf8)) {
                    var updated = chromeState
                    if let v = patch.showTopTabs { updated.showTopTabs = v }
                    if let v = patch.showTopMenu { updated.showTopMenu = v }
                    if let v = patch.modalOpen { updated.modalOpen = v }
                    if updated != chromeState {
                        if updated.showTopTabs != chromeState.showTopTabs || updated.showTopMenu != chromeState.showTopMenu {
                            let spacing = updated.showTopTabs || updated.showTopMenu ? "initial" : "0px"
                            message.webView?.evaluateJavaScript(
                                "document.documentElement.style.setProperty('--soulo-top-controls-space', '\(spacing)')",
                                in: nil, in: .defaultClient, completionHandler: nil
                            )
                        }
                        chromeState = updated
                        owner.onChromeChange?(updated)
                    }
                }
                return
            }
            guard ready else { return }
            switch kind {
            case "perform":
                let allowed = CustomizationHTML.actions(for: owner.module)
                if let action = HomeToolbarAction(rawValue: value), allowed.contains(action) { owner.onAction?(action) }
            case "open":
                if let url = CustomizationInput.site(value) { owner.onNavigate?(url) }
            case "search":
                let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !query.isEmpty { owner.onSearch?(query) }
            case "searchScope":
                guard owner.htmlData.searchControls?.scopes.contains(where: { $0.id == value }) == true,
                      let scope = CustomizationHTMLSearch.scope(id: value) else { return }
                owner.onSearchScope?(scope)
            case "searchPlatform":
                guard let selection = try? JSONDecoder().decode([String].self, from: Data(value.utf8)),
                      selection.count == 2, let controls = owner.htmlData.searchControls,
                      let scope = CustomizationHTMLSearch.scope(id: controls.scopeID),
                      let platform = SearchPlatform.shortcut(selection[1], in: CustomizationHTMLSearch.platforms(for: scope)),
                      controls.platforms.contains(where: { $0.id == platform.id.uuidString }) else { return }
                let query = selection[0].trimmingCharacters(in: .whitespacesAndNewlines)
                if query.isEmpty {
                    owner.onSearchPlatform?("", platform)
                } else if case .search(let term)? = BrowserNavigationResolver.classify(query) {
                    owner.onSearchPlatform?(term, platform)
                }
            case "voice":
                owner.onVoiceSearch?()
            case "homeItemAction":
                guard owner.module == .home, owner.html.isBuiltInHomeTemplate, owner.persistsStorage,
                      let action = try? JSONDecoder().decode([String].self, from: Data(value.utf8)), action.count == 2 else { return }
                owner.onHomeItemAction?(action[0], action[1])
            case "newTabAction":
                if owner.module == .newTab, owner.html.usesStandardNewTab,
                   let action = try? JSONDecoder().decode([String].self, from: Data(value.utf8)), action.count == 2 {
                    owner.onNewTabAction?(action[0], action[1])
                }
            default: break
            }
        }

        private func handleFetchRequest(_ rawJSON: String, in webView: WKWebView?) {
            guard let req = try? JSONDecoder().decode(CustomizationHTMLFetchService.FetchRequest.self, from: Data(rawJSON.utf8)),
                  let targetWebView = webView ?? self.webView else { return }
            let now = Date()
            recentFetchTimestamps.removeAll { now.timeIntervalSince($0) > 60 }
            if recentFetchTimestamps.count >= 60 {
                deliverEvent("soulo:fetch-response", payload: CustomizationHTMLFetchService.FetchReply(
                    id: req.id, ok: false, status: 429, statusText: "Too Many Requests",
                    url: req.url, contentType: "", body: "", error: "Rate limited"), in: targetWebView)
                return
            }
            recentFetchTimestamps.append(now)
            let tainted = privateDataAccessed
            let snapshotData = owner.htmlData
            let currentLoaded = loaded
            let token = UUID()
            activeTasks[token] = Task { @MainActor [weak self, weak targetWebView] in
                defer { self?.activeTasks.removeValue(forKey: token) }
                let reply = await CustomizationHTMLFetchService.perform(
                    req, dataAccessed: tainted, privateData: snapshotData)
                guard !Task.isCancelled, let self, let targetWebView, self.loaded == currentLoaded else { return }
                self.deliverEvent("soulo:fetch-response", payload: reply, in: targetWebView)
                if reply.ok, let currentLoaded {
                    // Refresh preview snapshot briefly after dynamic data renders (e.g., weather values).
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, self.loaded == currentLoaded else { return }
                    self.owner.onReady(currentLoaded, targetWebView)
                }
            }
        }

        private func handleGeoRequest(_ rawJSON: String, in webView: WKWebView?) {
            struct Req: Decodable { let id: String; let timeout: Int?; let maximumAge: Int? }
            guard let req = try? JSONDecoder().decode(Req.self, from: Data(rawJSON.utf8)),
                  let targetWebView = webView ?? self.webView else { return }
            guard owner.persistsStorage else {
                let reply = CustomizationLocationService.PositionReply(id: req.id, ok: false,
                    latitude: nil, longitude: nil, accuracy: nil, timestamp: nil,
                    errorCode: 1, errorMessage: "Location is unavailable in previews.")
                deliverEvent("soulo:geo-response", payload: reply, in: targetWebView)
                return
            }
            let currentLoaded = loaded
            let token = UUID()
            activeTasks[token] = Task { @MainActor [weak self, weak targetWebView] in
                defer { self?.activeTasks.removeValue(forKey: token) }
                let reply = await CustomizationLocationService.shared.currentPosition(
                    id: req.id, timeoutMs: req.timeout ?? 8000, maximumAgeMs: req.maximumAge ?? 600_000)
                guard !Task.isCancelled, let self, let targetWebView, self.loaded == currentLoaded else { return }
                self.deliverEvent("soulo:geo-response", payload: reply, in: targetWebView)
            }
        }

        private func deliverEvent<T: Encodable>(_ eventName: String, payload: T, in webView: WKWebView) {
            guard let jsonData = try? JSONEncoder().encode(payload),
                  let jsonStr = String(data: jsonData, encoding: .utf8),
                  let literalData = try? JSONEncoder().encode(jsonStr),
                  let literal = String(data: literalData, encoding: .utf8) else { return }
            webView.evaluateJavaScript("document.dispatchEvent(new CustomEvent('\(eventName)',{detail:\(literal)}))",
                                       in: nil, in: .page, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let destination = action.request.url?.absoluteString
            if allowsInitialPage, action.navigationType == .other, action.targetFrame?.isMainFrame == true,
               destination == "about:blank" {
                allowsInitialPage = false
                decisionHandler(.allow)
            } else if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame == true,
                      destination?.hasPrefix("about:blank#") == true {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation == initialNavigation, let loaded else { return }
            allowsInitialPage = false
            let token = UUID()
            activeTasks[token] = Task { @MainActor [weak self, weak webView] in
                defer { self?.activeTasks.removeValue(forKey: token) }
                guard let self, let webView, self.loaded == loaded else { return }
                if !self.ready && loaded.usesWallpaper {
                    // Wait for WebKit's first painted transparent frame before unmasking the layer.
                    _ = try? await webView.callAsyncJavaScript(
                        "return await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))));",
                        arguments: [:], in: nil, in: .defaultClient
                    )
                    guard !Task.isCancelled, self.loaded == loaded else { return }
                }
                self.revealFirstFrame(loaded, in: webView)
                self.owner.onReady(loaded, webView)
            }
        }

        private func revealFirstFrame(_ document: CustomizationHTML, in webView: WKWebView) {
            guard renderID != nil, !ready else { return }
            ready = true
            updateDataIfNeeded(owner.htmlData, in: webView)
            updateToolbarVisibility(in: webView)
            if let customView = webView as? CustomizationWebView {
                customView.enforceTransparentChrome()
                customView.revealInitialContent()
            }
            BrowserStartupTrace.mark("custom_home_html_ready", detail: owner.module.rawValue)
            owner.onFirstFrame(document)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            guard !retried, let loaded else { return }
            retried = true
            load(loaded, in: webView)
        }
    }
}
