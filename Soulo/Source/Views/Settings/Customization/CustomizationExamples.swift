import SwiftUI

enum CustomizationExamples {
    private static let homeTools: [(HomeToolbarAction, String)] = [
        (.wallpaper, "settings_wallpaper"), (.downloads, "downloads"), (.files, "library_files_tab"),
        (.tabs, "tab_tabs"), (.settings, "settings")
    ]

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static var homeToolbarMarkup: String {
        homeTools.map { action, key in
            let label = escape(AppLocalization.string(key))
            let symbol = action == .tabs ? "square.on.square" : action.symbol
            return "<button data-soulo-action=\"\(action.rawValue)\" aria-label=\"\(label)\"><img class=\"tool-icon\" src=\"soulo-asset://symbol/\(symbol)\" alt=\"\"><span>\(label)</span></button>"
        }.joined(separator: "\n")
    }

    private static let noteIcon: String = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 96, height: 96)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            UIColor(red: 0.17, green: 0.35, blue: 0.77, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 22).fill()
            let config = UIImage.SymbolConfiguration(pointSize: 43, weight: .medium)
            if let image = UIImage(systemName: "note.text", withConfiguration: config) {
                image.withTintColor(.white).draw(at: CGPoint(x: (96 - image.size.width) / 2, y: (96 - image.size.height) / 2))
            }
        }.base64EncodedString()
    }()

    // Embed the complete editor in exported HTML. Installed v1 copies use the
    // same template fragment at render time without changing their source ID.
    private static let shortcutScript = Bundle.main.url(forResource: "soulo-home-links", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private static var homeShortcuts: String {
        let labels = [
            "manage": FeatureText.text("Manage Quick Links"),
            "templateOnly": CustomizationText.text("home_link_template_only"),
            "add": FeatureText.text("Add to Quick Links"),
            "plus": ToolText.text("cross_domain_add"),
            "title": ToolText.text("home_toolbar_visibility_title"),
            "url": AppLocalization.string("intent_webpage_url"),
            "invalid": AppLocalization.string("platform_invalid_web_url"),
            "failed": AppLocalization.string("save_failed"),
            "edit": AppLocalization.string("edit"),
            "delete": AppLocalization.string("delete"),
            "cancel": AppLocalization.string("cancel"),
            "confirm": AppLocalization.string("confirm"),
            "save": AppLocalization.string("save"),
            "done": AppLocalization.string("done"),
            "up": AppLocalization.string("accessibility_move_up"),
            "down": AppLocalization.string("accessibility_move_down"),
            "pinned": AppLocalization.string("my_favorites")
        ]
        let strings = labels.keys.sorted().map { "\($0):\(jsonString(labels[$0]!))" }.joined(separator: ",")
        return """
        \(shortcutScript ?? "function createShortcutGrid() { return () => {}; }")
        const renderShortcuts = createShortcutGrid({\(strings)});
        """
    }

    static func upgradingLegacyHome(_ source: String) -> String {
        guard !source.contains("const renderShortcuts = createShortcutGrid("),
              shortcutScript != nil,
              let start = source.range(of: "function renderLists() {"),
              let links = source.range(of: "bookmarksBox.replaceChildren();", range: start.upperBound..<source.endIndex),
              let recent = source.range(of: "if (cfg.showRecent) {", range: links.upperBound..<source.endIndex),
              source[links.lowerBound..<recent.lowerBound].contains("const favs = (ctx."),
              source.contains("const bookmarksBox = document.querySelector('#bookmarks-list');"),
              source.contains("function closeModal() {") else { return source }
        var result = source
        result.replaceSubrange(links.lowerBound..<recent.lowerBound, with: "renderShortcuts(ctx);\n}\n")
        result.insert(contentsOf: homeShortcuts + "\n", at: start.lowerBound)
        return result.replacingOccurrences(of: "showRecent: true,", with: "showRecent: false,")
    }

    static func source(for module: CustomizationModule) -> String {
        switch module {
        case .home:
            """
            <!doctype html>
            <html><head><meta charset="utf-8">
              <meta name="soulo-home" content="wallpaper-and-search">
              <meta name="soulo-zoom" content="disabled">
              <style>
                html {
                  --ink: #fff; --subtle-ink: rgba(255,255,255,0.82); --fav-ink: rgba(255,255,255,0.62);
                  --tint: rgba(255,255,255,0.22); --chip-bg: rgba(0,0,0,0.42); --chip-edge: rgba(255,255,255,0.14);
                  --fav-bg: rgba(255,255,255,0.09); --edge: rgba(255,255,255,0.17);
                  --sheet: rgba(24,26,34,0.94); --card: rgba(255,255,255,0.08); --accent: #6e8efb;
                  --label-shadow: 0 0 2px rgba(0,0,0,0.55);
                }
                @media (prefers-color-scheme: light) {
                  html {
                    --ink: #2e2a47; --subtle-ink: rgba(46,42,71,0.8); --fav-ink: rgba(46,42,71,0.7);
                    --tint: rgba(255,255,255,0.68); --chip-bg: rgba(255,255,255,0.66); --chip-edge: rgba(46,42,71,0.12);
                    --fav-bg: rgba(46,42,71,0.06); --edge: rgba(46,42,71,0.14);
                    --sheet: rgba(247,247,251,0.96); --card: rgba(46,42,71,0.05); --accent: #4f63e7;
                    --label-shadow: 0 0 2px rgba(255,255,255,0.55);
                  }
                }
                body { min-height: 100dvh; display: grid; grid-template-columns: minmax(0,1fr); place-items: center; text-align: center;
                  -webkit-user-select: none; user-select: none; -webkit-touch-callout: none;
                  color: var(--ink);
                  padding: calc(env(safe-area-inset-top) + 44px) clamp(16px, 5vw, 24px) calc(env(safe-area-inset-bottom) + 88px); }
                body.no-bottom { padding-bottom: calc(env(safe-area-inset-bottom) + 28px); }
                .hidden { display: none !important; }
                .start { width: min(100%, 420px); min-width: 0; }
                h1 { font-size: clamp(30px, 8vw, 36px); line-height: 1.08; letter-spacing: -0.045em; margin: 0; font-weight: 700; }
                p { margin: 6px 0 15px; line-height: 1.4; color: var(--subtle-ink); letter-spacing: 0.03em; font-size: 13px; }
                form { display: flex; align-items: center; min-height: 46px; border-radius: 999px;
                  background: var(--tint); border: 1px solid var(--edge); overflow: hidden; text-align: left; }
                input { flex: 1; min-width: 0; border: 0; outline: 0; font: inherit; padding: 12px 6px;
                  color: var(--ink); background: none; -webkit-user-select: text; user-select: text; -webkit-touch-callout: default; }
                input::placeholder { color: var(--subtle-ink); }
                button { color: var(--ink); font: inherit; }
                form button { border: 0; background: none; width: 44px; min-height: 45px; }
                form .voice-symbol { width: 38px; min-width: 38px; height: 22px;
                  display: grid; place-items: center; border-inline-start: 1px solid var(--edge); }
                form .voice-symbol img { width: 15px; height: 17px; }
                svg { width: 21px; height: 21px; display: block; margin: auto; fill: none; stroke: currentColor;
                  stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round; }

                /* Native-matched Favorites row (HomeBookmarkTile + BookmarkFaviconView) */
                .details { margin-top: 13px; display: grid; grid-template-columns: minmax(0,1fr); gap: 11px; text-align: left; }
                .details > section { min-width: 0; }
                .fav-scroll { display: flex; align-items: flex-start; gap: 10px; max-width: 100%; overflow-x: auto;
                  -webkit-overflow-scrolling: touch; scrollbar-width: none; padding: 2px 4px; }
                .fav-scroll::-webkit-scrollbar { display: none; }
                .fav-tile { flex: 0 0 auto; width: 44px; min-height: 44px; display: flex; flex-direction: column; align-items: center;
                  gap: 4px; text-decoration: none; color: inherit; cursor: pointer; }
                .fav-tile:active { opacity: 0.72; }
                .fav-icon-box { width: 28px; height: 28px; border-radius: 8px; background: var(--fav-bg);
                  display: grid; place-items: center; overflow: hidden; }
                .fav-icon-box img.favicon { width: 22px; height: 22px; object-fit: contain; border-radius: 4px; }
                .fav-icon-box img.fallback { width: 12px; height: 12px; object-fit: contain; opacity: 0.72; }
                .fav-label { width: 100%; font-size: 10px; line-height: 1.2; color: var(--fav-ink);
                  white-space: nowrap; overflow: hidden; text-overflow: ellipsis; text-align: center; }
                .fav-empty { width: auto; flex-direction: row; align-items: center; gap: 6px; }
                .fav-empty .fav-label { width: auto; font-size: 11px; }

                /* Native-matched Recent Searches (SearchSuggestionsView + SuggestionChipLabel) */
                .recent-block { padding: 0 4px; }
                .recent-head { display: flex; align-items: center; justify-content: space-between; margin-bottom: 6px; }
                .recent-title { font-size: 13px; font-weight: 500; color: var(--subtle-ink); text-shadow: var(--label-shadow); }
                .recent-toggle { border: 0; background: none; padding: 2px 4px; font-size: 12px; font-weight: 500;
                  color: var(--subtle-ink); text-shadow: var(--label-shadow); cursor: pointer; }
                .recent-flow { display: flex; min-width: 0; flex-wrap: wrap; gap: 6px; }
                .recent-chip { display: inline-flex; align-items: center; gap: 4px; max-width: 100%;
                  padding: 6px 12px; border-radius: 999px; background: var(--chip-bg);
                  border: 0.5px solid var(--chip-edge); color: var(--ink);
                  font-size: 12px; font-weight: 500; line-height: 1.25; cursor: pointer; }
                .recent-chip:active { opacity: 0.78; }
                .recent-chip img { width: 10px; height: 10px; flex: 0 0 auto; opacity: 0.85; }
                .recent-chip span { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; max-width: 150px; }
                .recent-empty { font-size: 12px; color: var(--fav-ink); padding: 2px 0; }

                html.soulo-hide-toolbar .details { visibility: hidden; }

                nav { position: fixed; inset: auto 18px calc(env(safe-area-inset-bottom) + var(--soulo-dock-inset, 16px)); margin: 0 auto;
                  max-width: 400px; display: grid; grid-template-columns: repeat(5,minmax(0,1fr)); gap: 4px;
                  padding: 4px; z-index: 10; }
                nav button { display: grid; gap: 3px; justify-items: center; align-content: center; min-height: 44px;
                  min-width: 0; padding: 3px; background: none; border: 0; border-radius: 14px;
                  font-size: 10px; line-height: 1.15; cursor: pointer; }
                nav button span { max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
                .tool-icon { width: 20px; height: 20px; object-fit: contain; filter: invert(1); }
                @media (prefers-color-scheme: light) { .tool-icon { filter: none; } }
                nav button:active, button:focus-visible { background: #ffffff24; outline: 1px solid #ffffff84; }

                /* Topmost floating customization sheet with horizontal margins */
                .cfg-backdrop { position: fixed; inset: 0; z-index: 999; background: rgba(0,0,0,0.48);
                  display: flex; align-items: center; justify-content: center;
                  padding: calc(env(safe-area-inset-top) + 14px) 16px calc(env(safe-area-inset-bottom) + 14px); }
                .cfg-sheet { width: 100%; max-width: 460px; max-height: 82dvh; display: flex; flex-direction: column;
                  background: var(--sheet); color: var(--ink); border-radius: 26px;
                  border: 1px solid var(--edge); text-align: left; overflow: hidden;
                  box-shadow: 0 22px 54px rgba(0,0,0,0.46);
                  backdrop-filter: blur(26px); -webkit-backdrop-filter: blur(26px); }
                .cfg-head { display: flex; align-items: center; justify-content: space-between;
                  padding: 15px 18px 12px; border-bottom: 1px solid var(--edge); flex: 0 0 auto; }
                .cfg-head h2 { margin: 0; font-size: 16px; font-weight: 600; }
                .cfg-done { border: 0; background: var(--accent); color: #fff; font-size: 13px; font-weight: 600;
                  padding: 6px 14px; border-radius: 999px; cursor: pointer; }
                .cfg-body { overflow-y: auto; -webkit-overflow-scrolling: touch; padding: 14px 16px 18px; display: grid; gap: 16px; }
                .cfg-group { display: grid; gap: 8px; }
                .cfg-group-head { display: flex; align-items: center; justify-content: space-between;
                  font-size: 12px; font-weight: 600; color: var(--subtle-ink); padding: 0 2px; }
                .cfg-add { border: 1px solid var(--edge); background: var(--card); color: var(--ink);
                  font-size: 11px; font-weight: 600; padding: 5px 11px; border-radius: 999px; cursor: pointer; }
                .cfg-add:disabled { opacity: 0.4; }
                .cfg-card { background: var(--card); border: 1px solid var(--edge); border-radius: 16px; overflow: hidden; }
                .cfg-toggle-row { display: flex; align-items: center; justify-content: space-between;
                  padding: 11px 14px; font-size: 14px; border-bottom: 1px solid var(--edge); cursor: pointer; }
                .cfg-toggle-row:last-child { border-bottom: 0; }
                .cfg-toggle-row input[type="checkbox"] { width: 42px; height: 24px; appearance: none; -webkit-appearance: none;
                  background: rgba(142,142,147,0.42); border-radius: 999px; position: relative; transition: background 0.18s; cursor: pointer; flex: 0 0 auto; }
                .cfg-toggle-row input[type="checkbox"]::after { content: ""; position: absolute; top: 2px; left: 2px;
                  width: 20px; height: 20px; border-radius: 50%; background: #fff; transition: transform 0.18s; }
                .cfg-toggle-row input[type="checkbox"]:checked { background: var(--accent); }
                .cfg-toggle-row input[type="checkbox"]:checked::after { transform: translateX(18px); }

                .cfg-slot-wrap { border-bottom: 1px solid var(--edge); }
                .cfg-slot-wrap:last-child { border-bottom: 0; }
                .cfg-slot-row { display: flex; align-items: center; gap: 6px; padding: 8px 10px; }
                .cfg-slot-idx { font-size: 11px; color: var(--subtle-ink); width: 18px; text-align: center; flex: 0 0 auto; }
                .cfg-slot-pick { flex: 1; min-width: 0; height: 36px; border-radius: 11px; border: 1px solid var(--edge);
                  background: var(--tint); color: var(--ink); font-size: 13px; font-weight: 500;
                  display: flex; align-items: center; gap: 8px; padding: 0 10px; cursor: pointer; }
                .cfg-slot-pick.open { border-color: var(--accent); box-shadow: 0 0 0 1px var(--accent); }
                .cfg-slot-pick img { width: 16px; height: 16px; flex: 0 0 auto; }
                .cfg-slot-pick .name { flex: 1; text-align: left; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
                .cfg-slot-pick .chev { font-size: 11px; color: var(--subtle-ink); }
                .cfg-mini { width: 28px; height: 28px; border-radius: 8px; border: 1px solid var(--edge);
                  background: var(--tint); color: var(--ink); font-size: 12px; display: grid; place-items: center; cursor: pointer; flex: 0 0 auto; }
                .cfg-mini:disabled { opacity: 0.32; }
                .cfg-mini.danger { color: #ff6b6b; }

                /* Icon Grid Picker for Bottom Menu slots */
                .icon-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 7px;
                  padding: 4px 10px 12px; }
                .icon-grid-item { display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 5px;
                  padding: 9px 4px; border-radius: 12px; border: 1px solid var(--edge);
                  background: var(--tint); color: var(--ink); font-size: 10.5px; line-height: 1.2; cursor: pointer; }
                .icon-grid-item img { width: 19px; height: 19px; object-fit: contain; }
                .icon-grid-item span { max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; padding: 0 2px; }
                .icon-grid-item.selected { border-color: var(--accent); background: rgba(110,142,251,0.22); font-weight: 600; }
                .icon-grid-item:active { transform: scale(0.95); }

                .cfg-reset { width: 100%; padding: 11px; border-radius: 14px; border: 1px solid var(--edge);
                  background: transparent; color: var(--subtle-ink); font-size: 13px; font-weight: 500; cursor: pointer; }
              </style>
            </head><body>
              <main class="start">
                <h1 data-soulo-surface="title">Soulo</h1>
                <p data-soulo-surface="subtitle">\(AppConstants.defaultHomeSubtitle)</p>
                <form id="search" data-soulo-surface="search">
                  <button aria-label="Search"><svg viewBox="0 0 24 24"><circle cx="10" cy="10" r="6"/><path d="m15 15 5 5"/></svg></button>
                  <input id="query" aria-label="\(escape(AppLocalization.string("search_placeholder")))" placeholder="\(escape(AppLocalization.string("search_placeholder")))"
                         enterkeyhint="search" autocomplete="off" autocapitalize="off">
                  <span class="voice-symbol" aria-hidden="true"><img class="tool-icon" src="soulo-asset://symbol/mic" alt=""></span>
                </form>
                <div id="details" class="details">
                  <section id="favorites-panel" aria-label="\(escape(AppLocalization.string("my_favorites")))">
                    <div id="bookmarks-list" class="fav-scroll"></div>
                  </section>
                  <section id="recent-panel" class="recent-block" aria-label="\(escape(AppLocalization.string("recent_searches")))">
                    <div class="recent-head">
                      <span class="recent-title">\(escape(AppLocalization.string("recent_searches")))</span>
                      <button id="recent-more" type="button" class="recent-toggle hidden"></button>
                    </div>
                    <div id="recent-list" class="recent-flow"></div>
                  </section>
                </div>
              </main>
              <nav id="bottom-menu" aria-label="Soulo tools" data-soulo-surface="toolbar">
                \(homeToolbarMarkup)
              </nav>
              <div id="cfg-modal" class="cfg-backdrop hidden" role="dialog" aria-modal="true" aria-label="\(escape(CustomizationText.text("home_cfg_title")))">
                <div class="cfg-sheet">
                  <div class="cfg-head">
                    <h2>\(escape(CustomizationText.text("home_cfg_title")))</h2>
                    <button id="close-cfg" type="button" class="cfg-done">\(escape(AppLocalization.string("done")))</button>
                  </div>
                  <div class="cfg-body">
                    <div class="cfg-group">
                      <div class="cfg-group-head"><span>\(escape(CustomizationText.text("home_cfg_sections")))</span></div>
                      <div class="cfg-card">
                        <label class="cfg-toggle-row"><span>\(escape(CustomizationText.text("home_cfg_top_tabs")))</span><input id="opt-top-tabs" type="checkbox"></label>
                        <label class="cfg-toggle-row"><span>\(escape(CustomizationText.text("home_cfg_top_more")))</span><input id="opt-top-more" type="checkbox"></label>
                        <label class="cfg-toggle-row"><span>\(escape(AppLocalization.string("my_favorites")))</span><input id="opt-fav" type="checkbox"></label>
                        <label class="cfg-toggle-row"><span>\(escape(AppLocalization.string("recent_searches")))</span><input id="opt-recent" type="checkbox"></label>
                        <label class="cfg-toggle-row"><span>\(escape(CustomizationText.text("home_cfg_bottom_menu")))</span><input id="opt-bottom" type="checkbox"></label>
                      </div>
                    </div>
                    <div class="cfg-group">
                      <div class="cfg-group-head">
                        <span>\(escape(CustomizationText.text("home_cfg_bottom_menu")))</span>
                        <button id="add-bottom" type="button" class="cfg-add">+ \(escape(CustomizationText.text("home_cfg_add")))</button>
                      </div>
                      <div id="bottom-slots" class="cfg-card"></div>
                    </div>
                    <button id="reset-cfg" type="button" class="cfg-reset">\(escape(CustomizationText.text("home_cfg_reset")))</button>
                  </div>
                </div>
              </div>
              <script>
                const search = document.querySelector('#search');
                const query = document.querySelector('#query');
                const bottomMenu = document.querySelector('#bottom-menu');
                const detailsBox = document.querySelector('#details');
                const favPanel = document.querySelector('#favorites-panel');
                const recentPanel = document.querySelector('#recent-panel');
                const bookmarksBox = document.querySelector('#bookmarks-list');
                const recentBox = document.querySelector('#recent-list');
                const recentMoreBtn = document.querySelector('#recent-more');
                const modal = document.querySelector('#cfg-modal');
                const emptyRecent = \(jsonString(CustomizationText.text("home_example_empty_recent")));
                const showMoreText = \(jsonString(AppLocalization.string("show_more")));
                const showLessText = \(jsonString(AppLocalization.string("show_less")));
                const DEFAULT_CFG = {
                  showTopTabs: true,
                  showTopMenu: true,
                  showFavorites: true,
                  showRecent: false,
                  showBottomMenu: true,
                  bottomMenu: ['wallpaper', 'downloads', 'files', 'tabs', 'settings']
                };

                let showAllRecent = false;
                let expandedSlot = -1;
                let modalOpen = false;

                function actionLabel(ctx, act) {
                  return (ctx.actionLabels && ctx.actionLabels[act]) || act;
                }
                function actionIcon(ctx, act) {
                  return Soulo.icon((ctx.icons && ctx.icons[act]) || 'sparkles');
                }
                function sanitizeActions(list, fallback, ctx) {
                  const allowed = new Set(ctx.actions || []);
                  const cleaned = Array.isArray(list) ? [...new Set(list.filter(a => allowed.has(a)))].slice(0, 6) : [];
                  return cleaned.length ? cleaned : fallback.filter(a => allowed.has(a));
                }
                function loadCfg() {
                  const ctx = Soulo.getContext();
                  const saved = (typeof Soulo.getState === 'function' ? Soulo.getState() : null) || {};
                  return {
                    showTopTabs: typeof saved.showTopTabs === 'boolean' ? saved.showTopTabs : DEFAULT_CFG.showTopTabs,
                    showTopMenu: typeof saved.showTopMenu === 'boolean' ? saved.showTopMenu : DEFAULT_CFG.showTopMenu,
                    showFavorites: typeof saved.showFavorites === 'boolean' ? saved.showFavorites : DEFAULT_CFG.showFavorites,
                    showRecent: typeof saved.showRecent === 'boolean' ? saved.showRecent : DEFAULT_CFG.showRecent,
                    showBottomMenu: typeof saved.showBottomMenu === 'boolean' ? saved.showBottomMenu : DEFAULT_CFG.showBottomMenu,
                    bottomMenu: sanitizeActions(saved.bottomMenu, DEFAULT_CFG.bottomMenu, ctx)
                  };
                }
                let cfg = loadCfg();

                function syncChrome() {
                  if (typeof Soulo.setChrome === 'function') {
                    Soulo.setChrome({
                      showTopTabs: cfg.showTopTabs,
                      showTopMenu: cfg.showTopMenu,
                      modalOpen
                    });
                  }
                }
                function persistCfg() {
                  if (typeof Soulo.setState === 'function') Soulo.setState(cfg);
                  else try { localStorage.setItem('soulo_home_cfg', JSON.stringify(cfg)); } catch {}
                  syncChrome();
                }

                function renderMenus() {
                  const ctx = Soulo.getContext();
                  bottomMenu.replaceChildren();
                  const showBottom = cfg.showBottomMenu && cfg.bottomMenu.length > 0;
                  bottomMenu.classList.toggle('hidden', !showBottom);
                  document.body.classList.toggle('no-bottom', !showBottom);
                  if (showBottom) {
                    bottomMenu.style.gridTemplateColumns = 'repeat(' + cfg.bottomMenu.length + ', minmax(0, 1fr))';
                    cfg.bottomMenu.forEach(act => {
                      const btn = document.createElement('button');
                      btn.type = 'button';
                      btn.dataset.souloAction = act;
                      const label = actionLabel(ctx, act);
                      btn.setAttribute('aria-label', label);
                      const img = document.createElement('img');
                      img.className = 'tool-icon';
                      img.src = actionIcon(ctx, act);
                      img.alt = '';
                      const span = document.createElement('span');
                      span.textContent = label;
                      btn.append(img, span);
                      bottomMenu.append(btn);
                    });
                  }
                }

                function makeFallbackIcon(symbolName) {
                  const img = document.createElement('img');
                  img.className = 'tool-icon fallback';
                  img.src = Soulo.icon(symbolName || 'globe');
                  img.alt = '';
                  return img;
                }

                \(homeShortcuts)
                function renderLists() {
                  const ctx = Soulo.getContext();
                  favPanel.classList.toggle('hidden', !cfg.showFavorites);
                  recentPanel.classList.toggle('hidden', !cfg.showRecent);
                  detailsBox.classList.toggle('hidden', !cfg.showFavorites && !cfg.showRecent);

                  if (cfg.showFavorites) renderShortcuts(ctx);

                  if (cfg.showRecent) {
                    recentBox.replaceChildren();
                    const allRecents = ctx.recentSearches || [];
                    const hasMore = allRecents.length > 6;
                    recentMoreBtn.classList.toggle('hidden', !hasMore);
                    if (hasMore) recentMoreBtn.textContent = showAllRecent ? showLessText : showMoreText;
                    const visible = showAllRecent ? allRecents : allRecents.slice(0, 6);
                    if (visible.length) {
                      visible.forEach(term => {
                        const btn = document.createElement('button');
                        btn.type = 'button';
                        btn.className = 'recent-chip';
                        const icon = document.createElement('img');
                        icon.className = 'tool-icon';
                        icon.src = Soulo.icon('clock');
                        icon.alt = '';
                        const label = document.createElement('span');
                        label.textContent = term;
                        btn.append(icon, label);
                        btn.addEventListener('click', () => Soulo.search(term));
                        recentBox.append(btn);
                      });
                    } else {
                      const span = document.createElement('span');
                      span.className = 'recent-empty';
                      span.textContent = emptyRecent;
                      recentBox.append(span);
                    }
                  }
                }

                function renderBottomSlots() {
                  const ctx = Soulo.getContext();
                  const allActions = ctx.actions || [];
                  const container = document.querySelector('#bottom-slots');
                  const list = cfg.bottomMenu;
                  container.replaceChildren();
                  list.forEach((act, idx) => {
                    const wrap = document.createElement('div');
                    wrap.className = 'cfg-slot-wrap';

                    const row = document.createElement('div');
                    row.className = 'cfg-slot-row';
                    const num = document.createElement('span');
                    num.className = 'cfg-slot-idx';
                    num.textContent = String(idx + 1);

                    const pick = document.createElement('button');
                    pick.type = 'button';
                    pick.className = 'cfg-slot-pick' + (expandedSlot === idx ? ' open' : '');
                    const icon = document.createElement('img');
                    icon.className = 'tool-icon';
                    icon.src = actionIcon(ctx, act);
                    icon.alt = '';
                    const name = document.createElement('span');
                    name.className = 'name';
                    name.textContent = actionLabel(ctx, act);
                    const chev = document.createElement('span');
                    chev.className = 'chev';
                    chev.textContent = expandedSlot === idx ? '▴' : '▾';
                    pick.append(icon, name, chev);
                    pick.addEventListener('click', () => {
                      expandedSlot = expandedSlot === idx ? -1 : idx;
                      renderBottomSlots();
                      if (Soulo.haptic) Soulo.haptic('light');
                    });

                    const up = document.createElement('button');
                    up.type = 'button';
                    up.className = 'cfg-mini';
                    up.textContent = '↑';
                    up.disabled = idx === 0;
                    up.addEventListener('click', () => {
                      if (idx === 0) return;
                      [cfg.bottomMenu[idx - 1], cfg.bottomMenu[idx]] = [cfg.bottomMenu[idx], cfg.bottomMenu[idx - 1]];
                      if (expandedSlot === idx) expandedSlot = idx - 1;
                      else if (expandedSlot === idx - 1) expandedSlot = idx;
                      persistCfg();
                      renderMenus();
                      renderBottomSlots();
                    });

                    const down = document.createElement('button');
                    down.type = 'button';
                    down.className = 'cfg-mini';
                    down.textContent = '↓';
                    down.disabled = idx === list.length - 1;
                    down.addEventListener('click', () => {
                      if (idx >= list.length - 1) return;
                      [cfg.bottomMenu[idx + 1], cfg.bottomMenu[idx]] = [cfg.bottomMenu[idx], cfg.bottomMenu[idx + 1]];
                      if (expandedSlot === idx) expandedSlot = idx + 1;
                      else if (expandedSlot === idx + 1) expandedSlot = idx;
                      persistCfg();
                      renderMenus();
                      renderBottomSlots();
                    });

                    const del = document.createElement('button');
                    del.type = 'button';
                    del.className = 'cfg-mini danger';
                    del.textContent = '×';
                    del.disabled = list.length <= 1;
                    del.addEventListener('click', () => {
                      if (list.length <= 1) return;
                      cfg.bottomMenu.splice(idx, 1);
                      if (expandedSlot === idx) expandedSlot = -1;
                      else if (expandedSlot > idx) expandedSlot -= 1;
                      persistCfg();
                      renderMenus();
                      renderModal();
                    });

                    row.append(num, pick, up, down, del);
                    wrap.append(row);

                    if (expandedSlot === idx) {
                      const grid = document.createElement('div');
                      grid.className = 'icon-grid';
                      allActions.forEach(optAct => {
                        const tile = document.createElement('button');
                        tile.type = 'button';
                        tile.className = 'icon-grid-item' + (optAct === act ? ' selected' : '');
                        const tIcon = document.createElement('img');
                        tIcon.className = 'tool-icon';
                        tIcon.src = actionIcon(ctx, optAct);
                        tIcon.alt = '';
                        const tLbl = document.createElement('span');
                        tLbl.textContent = actionLabel(ctx, optAct);
                        tile.append(tIcon, tLbl);
                        tile.addEventListener('click', () => {
                          const previousIndex = cfg.bottomMenu.indexOf(optAct);
                          if (previousIndex >= 0 && previousIndex !== idx) cfg.bottomMenu[previousIndex] = act;
                          cfg.bottomMenu[idx] = optAct;
                          expandedSlot = -1;
                          persistCfg();
                          renderMenus();
                          renderBottomSlots();
                          if (Soulo.haptic) Soulo.haptic('selection');
                        });
                        grid.append(tile);
                      });
                      wrap.append(grid);
                    }
                    container.append(wrap);
                  });
                }

                function renderModal() {
                  document.querySelector('#opt-top-tabs').checked = cfg.showTopTabs;
                  document.querySelector('#opt-top-more').checked = cfg.showTopMenu;
                  document.querySelector('#opt-fav').checked = cfg.showFavorites;
                  document.querySelector('#opt-recent').checked = cfg.showRecent;
                  document.querySelector('#opt-bottom').checked = cfg.showBottomMenu;
                  document.querySelector('#add-bottom').disabled = cfg.bottomMenu.length >= 6;
                  renderBottomSlots();
                }

                function openModal() {
                  modalOpen = true;
                  expandedSlot = -1;
                  renderModal();
                  modal.classList.remove('hidden');
                  syncChrome();
                  if (Soulo.haptic) Soulo.haptic('light');
                }
                function closeModal() {
                  modalOpen = false;
                  expandedSlot = -1;
                  modal.classList.add('hidden');
                  syncChrome();
                }

                function renderAll() {
                  renderMenus();
                  renderLists();
                  syncChrome();
                }

                renderAll();
                document.addEventListener('soulo:contextchange', renderLists);

                recentMoreBtn.addEventListener('click', () => {
                  showAllRecent = !showAllRecent;
                  renderLists();
                });

                document.addEventListener('soulo:home-layout', openModal);
                document.querySelector('#close-cfg').addEventListener('click', closeModal);
                modal.addEventListener('click', ev => { if (ev.target === modal) closeModal(); });

                [
                  ['#opt-top-tabs', 'showTopTabs'],
                  ['#opt-top-more', 'showTopMenu'],
                  ['#opt-fav', 'showFavorites'],
                  ['#opt-recent', 'showRecent'],
                  ['#opt-bottom', 'showBottomMenu']
                ].forEach(([sel, key]) => {
                  document.querySelector(sel).addEventListener('change', ev => {
                    cfg[key] = !!ev.target.checked;
                    persistCfg();
                    renderAll();
                    if (Soulo.haptic) Soulo.haptic('selection');
                  });
                });

                document.querySelector('#add-bottom').addEventListener('click', () => {
                  if (cfg.bottomMenu.length >= 6) return;
                  const ctx = Soulo.getContext();
                  const next = (ctx.actions || []).find(a => !cfg.bottomMenu.includes(a)) || 'settings';
                  cfg.bottomMenu.push(next);
                  expandedSlot = cfg.bottomMenu.length - 1;
                  persistCfg();
                  renderMenus();
                  renderModal();
                  if (Soulo.haptic) Soulo.haptic('light');
                });

                document.querySelector('#reset-cfg').addEventListener('click', () => {
                  cfg = {
                    showTopTabs: DEFAULT_CFG.showTopTabs,
                    showTopMenu: DEFAULT_CFG.showTopMenu,
                    showFavorites: DEFAULT_CFG.showFavorites,
                    showRecent: DEFAULT_CFG.showRecent,
                    showBottomMenu: DEFAULT_CFG.showBottomMenu,
                    bottomMenu: [...DEFAULT_CFG.bottomMenu]
                  };
                  expandedSlot = -1;
                  persistCfg();
                  renderAll();
                  renderModal();
                  if (Soulo.haptic) Soulo.haptic('success');
                });

                search.addEventListener('submit', event => {
                  event.preventDefault();
                  Soulo.search(query.value);
                });
                document.addEventListener('click', event => {
                  if (!search.contains(event.target)) query.blur();
                });
                bottomMenu.addEventListener('click', event => {
                  const button = event.target.closest('button[data-soulo-action]');
                  if (button) Soulo.perform(button.dataset.souloAction);
                });
              </script>
            </body></html>
            """
        case .newTab:
            """
            <!doctype html>
            <html data-soulo-new-tab="standard"><head><meta charset="utf-8">
              <meta name="soulo-wallpaper" content="current">
              <title>\(escape(AppLocalization.string("tab_new_tab")))</title>
              <style>
                html {
                  --ink: #fff; --muted: #ffffff9e; --card: #ffffff1a; --field: #ffffff38;
                  --edge: #ffffff29; --menu: #27272b; --chip: #ffffff21; --symbol-filter: invert(1);
                }
                @media (prefers-color-scheme: light) {
                  html {
                    --ink: #2e2a47; --muted: #2e2a479e; --card: #ffffffad; --field: #ffffffad;
                    --edge: #2e2a4724; --menu: #f2f2f7; --chip: #0000000c; --symbol-filter: invert(.2);
                  }
                }
                body { min-height: 100dvh; padding: 16px 0 48px; color: var(--ink);
                  font: 16px/1.3 -apple-system, system-ui, sans-serif; -webkit-text-size-adjust: 100%; }
                main { width: min(100%, 656px); min-width: 0; margin: 0 auto; padding-top: max(0px, calc(50dvh - 163px)); }
                header { display: grid; justify-items: center; gap: 10px; margin-bottom: 24px; }
                h1 { font: 650 20px/1.2 ui-rounded, -apple-system, sans-serif; margin: 0; text-align: center; }
                .symbol { display: block; flex: 0 0 16px; width: 16px; height: 16px;
                  object-fit: contain; filter: var(--symbol-filter); opacity: .84; }
                header .symbol { width: 36px; height: 36px;
                  filter: invert(42%) sepia(70%) saturate(1900%) hue-rotate(222deg); opacity: 1; }
                button, input { font: inherit; color: inherit; }
                button { border: 0; background: none; cursor: pointer; }
                button:active, a:active { opacity: .65; }
                :focus-visible { outline: 2px solid #8585f5; outline-offset: 2px; }
                form { position: relative; display: flex; align-items: center; min-height: 46px; gap: 8px;
                  margin: 0 clamp(16px, 7vw, 28px); padding: 0 10px 0 6px; border-radius: 999px;
                  background: var(--field); box-shadow: inset 0 0 0 .5px var(--edge); }
                form > button { display: grid; place-items: center; width: 38px; height: 44px; color: var(--muted); }
                input { flex: 1; min-width: 0; border: 0; outline: none; background: none; font-size: 15px; padding: 0; }
                input:focus { outline: none; }
                input::placeholder { color: var(--muted); }
                .popover { position: absolute; z-index: 2; top: calc(100% + 8px); left: 0; width: min(100%, 280px); }
                .popover, dialog { background: var(--menu); color: var(--ink); border: 0; border-radius: 16px; padding: 6px 0; }
                .popover button, dialog button { display: flex; align-items: center; width: 100%; min-height: 44px;
                  text-align: start; padding: 8px 14px; font-size: .92rem; }
                .popover button + button, dialog button + button { border-top: 1px solid var(--edge); }
                dialog { width: min(88%, 290px); }
                dialog::backdrop { background: #0006; }
                .details { margin: 20px clamp(14px, 6vw, 24px) 0; display: grid; gap: 24px; }
                .empty { display: flex; align-items: center; gap: 12px; min-height: 56px; padding: 16px;
                  color: var(--muted); background: var(--card); border-radius: 18px; font-size: .89rem; }
                .empty .symbol { width: 22px; height: 22px; flex-basis: 22px; }
                .links { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 16px 12px; }
                .link { display: grid; gap: 8px; justify-items: center; align-content: start; min-width: 0;
                  min-height: 64px; color: inherit; text-decoration: none; font-size: 11px; font-weight: 550;
                  -webkit-touch-callout: none; -webkit-user-select: none; }
                .link .tile { width: 40px; height: 40px; display: grid; place-items: center; }
                .link .tile img { width: 28px; height: 28px; border-radius: 6px; object-fit: contain; }
                .link .tile .symbol { width: 24px; height: 24px; }
                .truncate { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; max-width: 100%; }
                .closed { display: grid; gap: 10px; }
                h2 { display: flex; align-items: center; gap: 5px; padding: 0 4px; margin: 0;
                  font-size: 13px; color: var(--muted); }
                h2 .symbol { width: 13px; height: 13px; flex-basis: 13px; }
                .closed button { display: grid; align-items: center; grid-template-columns: 28px minmax(0,1fr) 16px;
                  gap: 10px; min-height: 48px; padding: 10px 12px; width: 100%; text-align: start;
                  background: var(--card); border-radius: 12px; }
                .closed .tile { display: grid; place-items: center; width: 28px; height: 28px; border-radius: 8px;
                  background: var(--chip); color: var(--muted); }
                .closed .title { display: block; font-size: 13px; font-weight: 550; }
                .closed .host { display: block; color: var(--muted); font-size: 11px; }
                .closed .restore { filter: invert(56%) sepia(54%) saturate(1400%) hue-rotate(211deg); }
                [hidden] { display: none !important; }
              </style>
            </head><body>
              <main>
                <header>
                  <img class="symbol" src="soulo-asset://symbol/globe.desk" alt="">
                  <h1>\(escape(AppLocalization.string("tab_new_tab")))</h1>
                </header>
                <form role="search">
                  <button id="open-scopes" type="button" aria-label="\(escape(AppLocalization.string("search")))">
                    <img class="symbol" src="soulo-asset://symbol/magnifyingglass" alt="">
                  </button>
                  <input id="query" type="search" aria-label="\(escape(AppLocalization.string("search_placeholder")))"
                    placeholder="\(escape(AppLocalization.string("search_placeholder")))" enterkeyhint="search" autocomplete="off">
                  <div class="popover" id="scopes" hidden></div>
                </form>
                <div class="details">
                  <a href="soulo-custom://action/quickLinks" id="empty" class="empty">
                    <img class="symbol" src="soulo-asset://symbol/plus.circle" alt="">
                    \(escape(FeatureText.text("Manage Quick Links")))
                  </a>
                  <div class="links" id="links"></div>
                  <section class="closed" id="closed" hidden>
                    <h2><img class="symbol" src="soulo-asset://symbol/clock.arrow.circlepath" alt="">
                      \(escape(AppLocalization.string("tab_recently_closed")))</h2>
                  </section>
                </div>
              </main>
              <dialog id="link-menu" aria-label="\(escape(AppLocalization.string("bookmarks")))"></dialog>
              <script>
                const links = document.getElementById('links');
                const closed = document.getElementById('closed');
                const menu = document.getElementById('link-menu');
                const scopes = document.getElementById('scopes');
                const query = document.getElementById('query');
                const labels = {
                  newTab: \(jsonString(AppLocalization.string("tab_open_new"))),
                  privateTab: \(jsonString(AppLocalization.string("quick_action_private_tab"))),
                  favorite: \(jsonString(FeatureText.text("Add to Quick Links"))),
                  quickLinks: \(jsonString(FeatureText.text("Manage Quick Links"))),
                  rename: \(jsonString(AppLocalization.string("edit"))),
                  share: \(jsonString(ToolText.text("share"))),
                  delete: \(jsonString(AppLocalization.string("delete"))),
                  cancel: \(jsonString(AppLocalization.string("cancel")))
                };
                const node = (tag, className = '', label = '') => {
                  const element = document.createElement(tag);
                  element.className = className;
                  element.textContent = label;
                  return element;
                };
                const icon = name => {
                  const element = node('img', 'symbol');
                  element.alt = '';
                  element.src = Soulo.icon(name);
                  return element;
                };
                const button = (label, action) => {
                  const item = node('button', '', label);
                  item.type = 'button';
                  item.addEventListener('click', action);
                  return item;
                };
                const openMenu = bookmark => {
                  if (!bookmark.id || menu.open) return;
                  const menuLabels = { ...labels };
                  if (bookmark.isFavorite) menuLabels.favorite = \(jsonString(FeatureText.text("Remove from Quick Links")));
                  menu.replaceChildren(...Object.entries(menuLabels).map(([action, label]) => button(label, () => {
                    menu.close();
                    if (action === 'quickLinks') Soulo.perform(action);
                    else if (action !== 'cancel') Soulo.newTabAction(action, bookmark.id);
                  })));
                  menu.showModal();
                };
                const render = () => {
                  const data = Soulo.getContext();
                  const bookmarks = data.bookmarks.slice(0, 8);
                  document.getElementById('empty').hidden = bookmarks.length > 0;
                  links.hidden = bookmarks.length === 0;
                  links.replaceChildren(...bookmarks.map(bookmark => {
                    const link = node('a', 'link');
                    link.href = bookmark.url;
                    link.setAttribute('aria-label', bookmark.title);
                    link.dataset.id = bookmark.id || '';
                    link.draggable = !!bookmark.id;
                    const tile = node('span', 'tile');
                    if (bookmark.favicon) {
                      const image = node('img');
                      image.src = bookmark.favicon;
                      image.alt = '';
                      image.addEventListener('error', () => tile.replaceChildren(icon('globe')), {once:true});
                      tile.append(image);
                    } else tile.append(icon('globe'));
                    const title = Array.from(bookmark.title);
                    link.append(tile, node('span', 'truncate', title.length > 8 ? title.slice(0,8).join('') + '…' : bookmark.title));
                    link.addEventListener('contextmenu', event => { event.preventDefault(); openMenu(bookmark); });
                    link.addEventListener('dragstart', event => event.dataTransfer.setData('text/plain', bookmark.id));
                    link.addEventListener('dragover', event => event.preventDefault());
                    link.addEventListener('drop', event => {
                      event.preventDefault();
                      const order = bookmarks.map(item => item.id);
                      const from = order.indexOf(event.dataTransfer.getData('text/plain'));
                      const to = order.indexOf(bookmark.id);
                      if (from < 0 || to < 0 || from === to) return;
                      order.splice(to, 0, order.splice(from, 1)[0]);
                      Soulo.newTabAction('reorder', order.join(','));
                    });
                    return link;
                  }));
                  closed.querySelectorAll('button').forEach(item => item.remove());
                  closed.hidden = data.recentlyClosed.length === 0;
                  for (const tab of data.recentlyClosed) {
                    const item = button('', () => Soulo.newTabAction('restore', tab.id));
                    const tile = node('span', 'tile');
                    tile.append(icon('globe'));
                    const text = node('span', 'truncate');
                    text.append(node('span', 'title truncate', tab.title));
                    if (tab.host) text.append(node('span', 'host truncate', tab.host));
                    const restore = icon('arrow.uturn.backward');
                    restore.classList.add('restore');
                    item.append(tile, text, restore);
                    closed.append(item);
                  }
                  scopes.replaceChildren(...data.searchScopes.map(scope => {
                    const item = button(scope.title, () => { scopes.hidden = true; Soulo.newTabAction('scope', scope.id); });
                    if (scope.isSelected) item.append(icon('checkmark'));
                    return item;
                  }));
                };
                document.getElementById('open-scopes').addEventListener('click', () => {
                  if (scopes.children.length) scopes.hidden = !scopes.hidden;
                  else query.focus();
                });
                document.querySelector('form').addEventListener('submit', event => {
                  event.preventDefault();
                  if (query.value.trim()) Soulo.search(query.value);
                });
                document.addEventListener('click', event => {
                  if (!event.target.closest('form')) { scopes.hidden = true; query.blur(); }
                });
                document.addEventListener('soulo:contextchange', render);
                render();
              </script>
            </body></html>
            """
        case .platform:
            PlatformImportPrompt.exampleJSON
        case .widget:
            WidgetPreset.shortcuts.source
        case .script:
            """
            // ==UserScript==
            // @name         Example Reader
            // @description  Makes text easier to read on example.com.
            // @namespace    soulo.customization.examples
            // @version      1.0
            // @match        https://example.com/*
            // @run-at       document-end
            // @grant        none
            // ==/UserScript==
            document.body.style.fontSize = "1.2rem";
            """
        case .webExtension:
            #"""
            {
              "manifest": {
                "manifest_version": 3,
                "name": "Soulo Page Note",
                "description": "Shows the current page title in a compact popup.",
                "version": "1.0",
                "icons": { "96": "icons/page-note.png" },
                "action": { "default_popup": "popup.html" },
                "permissions": ["activeTab"]
              },
              "files": {
                "popup.html": "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>Page Note</title><style>*{box-sizing:border-box}body{color-scheme:light dark;margin:0;min-width:180px;max-width:260px;padding:12px;font:14px system-ui;background:Canvas;color:CanvasText}p{margin:0;padding:10px 12px;border-inline-start:3px solid #5979d6;border-radius:8px;background:color-mix(in srgb,CanvasText 8%,Canvas);overflow-wrap:anywhere}</style><body><p id=\"title\">Page Note</p><script src=\"popup.js\"></script></body></html>",
                "popup.js": "browser.tabs.query({ active: true, currentWindow: true }).then(([tab]) => { document.getElementById('title').textContent = tab?.title || 'Page Note'; });",
                "icons/page-note.png": { "base64": "\#(noteIcon)" }
              }
            }
            """#
        }
    }

    enum LandingPreset: String, Codable, CaseIterable {
        case studio, reading, focus, notepad

        var title: String { CustomizationText.text("landing_preset_" + rawValue) }

        var symbol: String {
            switch self {
            case .studio: "square.grid.2x2.fill"
            case .reading: "books.vertical.fill"
            case .focus: "timer"
            case .notepad: "note.text"
            }
        }

        private var accent: (light: String, dark: String) {
            switch self {
            case .studio: ("#3d66b3", "#95b8ff")
            case .reading: ("#825730", "#e6ba90")
            case .focus: ("#6655a5", "#bdb3f5")
            case .notepad: ("#276f72", "#8fcbca")
            }
        }

        func source(for module: CustomizationModule, title customTitle: String? = nil) -> String {
            let heading = escape(customTitle ?? title)
            let locale = escape(UserDefaults.standard.string(forKey: "app_language") ?? Locale.preferredLanguages.first ?? "en")
            let searchLabel = escape(AppLocalization.string("search_placeholder"))
            let mic = module == .home ? """
                <button id="voice" aria-label="\(escape(AppLocalization.string("voice_record")))" type="button">
                  \(icon("mic"))
                </button>
                """ : ""
            let search = """
                <form role="search">
                  <button type="submit" aria-label="\(escape(AppLocalization.string("search")))">\(icon("magnifyingglass"))</button>
                  <input id="query" type="search" placeholder="\(searchLabel)" aria-label="\(searchLabel)"
                    autocomplete="off" enterkeyhint="search">
                  \(mic)
                </form>
                """
            return """
            <!doctype html>
            <html lang="\(locale)"><head>
              <meta charset="utf-8">
              <meta name="soulo-landing-preset" content="\(rawValue)">
              <title>\(heading)</title>
              <style>
                html {
                  color-scheme: light dark; background: #f2f2f7; color: #1c1c1e;
                  --card: #fff; --muted: #565660; --line: #3c3c431f; --accent: \(accent.light);
                  --on-accent: #fff; --symbol-filter: invert(.2); --toggle-filter: invert(1);
                }
                @media (prefers-color-scheme: dark) {
                  html {
                    background: #151517; color: #f5f5f7;
                    --card: #252528; --muted: #c1c1c9; --line: #f1f1f520; --accent: \(accent.dark);
                    --on-accent: #18161e; --symbol-filter: invert(1); --toggle-filter: invert(.1);
                  }
                }
                body {
                  padding: 15px clamp(12px, 4.5vw, 20px) 20px; min-width: 0;
                  font: 16px/1.35 -apple-system, system-ui, sans-serif;
                }
                main { width: min(100%, 420px); margin: 0 auto; display: grid; gap: 11px; }
                header { display: flex; align-items: center; gap: 10px; min-width: 0; }
                h1 { font: 700 1.32rem/1.15 -apple-system, system-ui, sans-serif; margin: 0; }
                #today { font-size: .76rem; color: var(--muted); margin: 3px 0 0; }
                .symbol {
                  --symbol-size: 17px; display: inline-block; flex: 0 0 var(--symbol-size);
                  width: var(--symbol-size); height: var(--symbol-size); object-fit: contain; filter: var(--symbol-filter);
                }
                .badge {
                  width: 40px; height: 40px; flex: 0 0 40px; display: grid; place-items: center;
                  border-radius: 12px; color: var(--accent); background: color-mix(in srgb, var(--accent) 13%, transparent);
                }
                form, .tiles > button, .rows, .timer, .note { background: var(--card); border-radius: 14px; }
                form { display: flex; align-items: center; min-width: 0; padding: 0 2px; }
                button, input, textarea { font: inherit; color: inherit; }
                button, input, textarea { border: 0; background: transparent; }
                button { cursor: pointer; -webkit-tap-highlight-color: transparent; }
                button:active { opacity: .68; }
                :focus-visible { outline: 2px solid var(--accent); outline-offset: -2px; }
                form:focus-within { box-shadow: inset 0 0 0 1px var(--accent); }
                form button { min-width: 44px; min-height: 46px; display: grid; place-items: center; color: var(--muted); }
                input { flex: 1; min-width: 0; padding: 9px 0; outline: none; }
                input:focus, input:focus-visible { outline: none; }
                input::placeholder { color: var(--muted); }
                .tiles { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 7px; }
                .tiles > button {
                  display: flex; flex-direction: column; align-items: start; text-align: start;
                  justify-content: center; gap: 6px; min-height: 61px; padding: 8px 9px; font-size: .76rem; font-weight: 600;
                }
                .tiles .symbol, .rows .symbol { color: var(--accent); }
                .rows > button {
                  width: 100%; min-height: 44px; display: flex; align-items: center; gap: 10px;
                  padding: 6px 12px; text-align: start; font-size: .89rem; font-weight: 550;
                }
                .rows > button + button { border-top: 1px solid var(--line); }
                .rows .chevron { margin-inline-start: auto; --symbol-size: 10px; color: var(--muted); }
                .timer { padding: 10px 14px 9px; text-align: center; }
                #clock { display: block; color: var(--accent); font: 650 2.2rem/1.2 ui-rounded, -apple-system; font-variant-numeric: tabular-nums; }
                progress { display: block; width: 100%; height: 5px; margin: 6px 0; accent-color: var(--accent); }
                .timer-actions { display: flex; align-items: center; justify-content: center; gap: 7px; }
                .timer-actions button { min-height: 44px; padding: 0 12px; font-size: .84rem; font-weight: 650; }
                .timer-action { display: inline-flex; align-items: center; gap: 6px; padding: 7px 12px; border-radius: 18px; }
                #toggle { color: var(--on-accent); }
                #toggle .timer-action { background: var(--accent); }
                #toggle .symbol { filter: var(--toggle-filter); }
                #reset { padding: 0; min-width: 44px; color: var(--accent); }
                #reset .timer-action { background: color-mix(in srgb, var(--accent) 15%, transparent); }
                .note { padding: 9px 12px 5px; }
                .note label { color: var(--accent); font-size: .78rem; font-weight: 600; }
                textarea { width: 100%; display: block; resize: none; min-height: 85px; padding: 5px 0; }
              </style>
            </head><body>
              <main>
                <header><span class="badge">\(icon(symbol))</span>
                  <div><h1>\(heading)</h1>\(self == .studio ? "<p id=\"today\"></p>" : "")</div>
                </header>
                \(self == .studio || self == .reading ? search + content : content + search)
              </main>
              <script>
                document.querySelector('form').addEventListener('submit', event => {
                  event.preventDefault();
                  const input = document.getElementById('query');
                  if (input.value.trim()) Soulo.search(input.value);
                });
                document.getElementById('voice')?.addEventListener('click', () => Soulo.voiceSearch());
                document.querySelectorAll('[data-soulo-action]').forEach(button => {
                  button.addEventListener('click', () => Soulo.perform(button.dataset.souloAction));
                });
                \(activityScript)
              </script>
            </body></html>
            """
        }

        private var content: String {
            switch self {
            case .studio:
                "<div class=\"tiles\">" + [HomeToolbarAction.downloads, .files, .settings].map { shortcut($0) }.joined() + "</div>"
            case .reading:
                "<div class=\"rows\">" + [HomeToolbarAction.bookmarks, .history].map { shortcut($0, row: true) }.joined() + "</div>"
            case .focus:
                """
                <section class="timer" aria-label="\(escape(title))">
                  <output id="clock" aria-live="off">25:00</output>
                  <progress id="progress" value="0" max="1500" aria-label="\(escape(title))"></progress>
                  <div class="timer-actions">
                    <button type="button" id="toggle"><span class="timer-action">\(icon("play.fill"))<span id="toggle-label">\(escape(CustomizationText.text("preset_start")))</span></span></button>
                    <button type="button" id="reset" aria-label="\(escape(CustomizationText.text("preset_reset")))">
                      <span class="timer-action">\(icon("arrow.counterclockwise"))</span>
                    </button>
                  </div>
                </section>
                """
            case .notepad:
                """
                <div class="note">
                  <label for="note">\(escape(CustomizationText.text("preset_note_label")))</label>
                  <textarea id="note" maxlength="2000"></textarea>
                </div>
                """
            }
        }

        private func shortcut(_ action: HomeToolbarAction, row: Bool = false) -> String {
            let chevron = row ? icon("chevron.right", extraClass: "chevron") : ""
            let key: String
            switch action {
            case .files: key = "library_files_tab"
            case .history: key = "library_history_tab"
            default: key = action.rawValue
            }
            return "<button type=\"button\" data-soulo-action=\"\(action.rawValue)\">\(icon(action.symbol))<span>\(escape(AppLocalization.string(key)))</span>\(chevron)</button>"
        }

        private func icon(_ name: String, extraClass: String = "") -> String {
            "<img class=\"symbol \(extraClass)\" src=\"soulo-asset://symbol/\(name)\" alt=\"\">"
        }

        static let noteKey = "soulo.landing.notepad"
        static let timerKey = "soulo.landing.focus"

        private var activityScript: String {
            switch self {
            case .studio:
                "document.getElementById('today').textContent = new Intl.DateTimeFormat(document.documentElement.lang, {weekday:'long', month:'short', day:'numeric'}).format(new Date());"
            case .reading: ""
            case .notepad:
                """
                const note = document.getElementById('note');
                const key = '\(Self.noteKey)';
                note.value = (localStorage.getItem(key) || '').slice(0, 2000);
                note.addEventListener('input', () => localStorage.setItem(key, note.value));
                """
            case .focus:
                """
                const duration = 1500;
                const key = '\(Self.timerKey)';
                let saved = {};
                try { saved = JSON.parse(localStorage.getItem(key)) || {}; } catch {}
                let remaining = Number.isFinite(saved.remaining) ? Math.min(duration, Math.max(0, saved.remaining)) : duration;
                let deadline = Number.isFinite(saved.deadline) ? saved.deadline : 0;
                const clock = document.getElementById('clock');
                const progress = document.getElementById('progress');
                const label = document.getElementById('toggle-label');
                const toggleIcon = document.querySelector('#toggle .symbol');
                const secondsLeft = () => Math.ceil(Math.max(0, Math.min(duration, deadline ? (deadline - Date.now()) / 1000 : remaining)));
                const store = () => localStorage.setItem(key, JSON.stringify({remaining, deadline}));
                const update = () => {
                  const seconds = secondsLeft();
                  const ticking = deadline > Date.now();
                  clock.value = String(Math.floor(seconds / 60)).padStart(2, '0') + ':' + String(seconds % 60).padStart(2, '0');
                  progress.value = duration - seconds;
                  label.textContent = ticking ? \(jsonString(CustomizationText.text("preset_pause"))) : \(jsonString(CustomizationText.text("preset_start")));
                  toggleIcon.src = Soulo.icon(ticking ? 'pause.fill' : 'play.fill');
                };
                document.getElementById('toggle').addEventListener('click', () => {
                  if (deadline > Date.now()) {
                    remaining = secondsLeft();
                    deadline = 0;
                  } else {
                    remaining = secondsLeft() || duration;
                    deadline = Date.now() + remaining * 1000;
                  }
                  store(); update();
                });
                document.getElementById('reset').addEventListener('click', () => {
                  deadline = 0; remaining = duration;
                  store(); update();
                });
                update();
                setInterval(update, 1000);
                """
            }
        }
    }

    enum WidgetPreset: String, CaseIterable {
        case shortcuts, grid, quote, weather, reading

        var title: String {
            CustomizationText.text(self == .grid ? "layout_option_shortcuts" : "widget_preset_" + rawValue)
        }

        var symbol: String {
            switch self {
            case .shortcuts: "square.grid.2x2"
            case .grid: "square.grid.3x3"
            case .quote: "quote.opening"
            case .weather: "cloud.sun.fill"
            case .reading: "book.closed.fill"
            }
        }

        var accent: Color {
            switch self {
            case .shortcuts, .grid: Color.themePrimary
            case .quote: Color(hex: "91633D")
            case .weather: Color(hex: "3D6AA9")
            case .reading: Color(hex: "427862")
            }
        }

        var source: String {
            switch self {
            case .grid:
                """
                {
                  "version": 1,
                  "title": "Soulo",
                  "layout": "shortcuts",
                  "palette": "ink",
                  "destination": "search",
                  "shortcuts": [
                    { "title": \(jsonString(String(FeatureText.text("Continue playing").prefix(18)))), "destination": "playLast" },
                    { "title": \(jsonString(String(AppLocalization.string("web_video_history").prefix(18)))), "destination": "playbackHistory" },
                    { "title": \(jsonString(String(AppLocalization.string("platform_baidu").prefix(18)))), "platform": "baidu", "icon": "magnifyingglass" },
                    { "title": \(jsonString(String(AppLocalization.string("platform_wechat").prefix(18)))), "platform": "wechat", "icon": "bubble.left" },
                    { "title": \(jsonString(String(AppLocalization.string("bookmarks").prefix(18)))), "destination": "bookmarks" },
                    { "title": \(jsonString(String(AppLocalization.string("downloads").prefix(18)))), "destination": "downloads" },
                    { "title": \(jsonString(String(ToolText.text("scan_qr").prefix(18)))), "destination": "scan" },
                    { "title": \(jsonString(String(AppLocalization.string("tab_new_tab").prefix(18)))), "destination": "newTab" }
                  ]
                }
                """
            case .shortcuts:
                """
                {
                  "version": 1,
                  "title": \(jsonString(CustomizationText.text("widget_search_title"))),
                  "subtitle": "Soulo",
                  "palette": "wallpaper",
                  "destination": "search",
                  "shortcuts": [
                    { "title": \(jsonString(AppLocalization.string("library_files_tab"))), "destination": "files" },
                    { "title": \(jsonString(AppLocalization.string("downloads"))), "destination": "downloads" },
                    { "title": \(jsonString(AppLocalization.string("tab_new_tab"))), "destination": "newTab" }
                  ]
                }
                """
            case .quote:
                """
                {
                  "version": 1,
                  "title": \(jsonString(title)),
                  "subtitle": "ZenQuotes API",
                  "palette": "paper",
                  "symbol": "quote.opening",
                  "destination": "home",
                  "tapURL": "https://zenquotes.io/",
                  "feed": {
                    "url": "https://zenquotes.io/api/today",
                    "path": ["0", "q"],
                    "fallback": \(jsonString(CustomizationText.text("widget_quote_fallback"))),
                    "refreshMinutes": 1440
                  }
                }
                """
            case .weather:
                """
                {
                  "version": 1,
                  "title": \(jsonString(title)),
                  "subtitle": "Topeka, KS · NOAA / NWS",
                  "palette": "ink",
                  "symbol": "cloud.sun",
                  "destination": "home",
                  "tapURL": "https://www.weather.gov/top/",
                  "feed": {
                    "url": "https://api.weather.gov/gridpoints/TOP/31,80/forecast",
                    "path": ["properties", "periods", "0", "temperature"],
                    "suffix": " °F",
                    "fallback": "—",
                    "refreshMinutes": 60
                  }
                }
                """
            case .reading:
                """
                {
                  "version": 1,
                  "title": \(jsonString(title)),
                  "subtitle": "Soulo",
                  "palette": "forest",
                  "symbol": "book.closed",
                  "destination": "bookmarks",
                  "shortcuts": [
                    { "title": \(jsonString(AppLocalization.string("bookmarks"))), "destination": "bookmarks" },
                    { "title": \(jsonString(AppLocalization.string("library_history_tab"))), "destination": "history" }
                  ]
                }
                """
            }
        }
    }

    private static func jsonString(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value), let string = String(data: data, encoding: .utf8) else { return "\"\"" }
        return string
    }

    static func prompt(for module: CustomizationModule, previewHTML: String? = nil,
                       previewWidget: SouloCustomWidgetConfiguration? = nil) -> String {
        var prompt = CustomizationText.text("prompt_" + module.rawValue)
        if module == .widget {
            let preview = previewWidget?.editorData.map { String(decoding: $0, as: UTF8.self) }
            let grid = CustomizationText.text("layout_option_shortcuts")
                + #" → layout="shortcuts", shortcuts[1…16], 2×2 / 4×2 / 4×4, feed=null, tapURL=null"#
                + "\n" + WidgetPreset.grid.source
            return prompt + "\n" + CustomizationText.text("prompt_widget_theme") + "\n" + grid + "\n\n"
                + (preview.map { CustomizationText.text("prompt_current_widget") + "\n\n" + $0 } ?? source(for: .widget))
        }
        if module.isLanding {
            let actions = CustomizationHTML.actions(for: module)
            prompt += "\n\n" + actions.map(\.rawValue).joined(separator: ", ")
            prompt += "\n\n" + CustomizationText.text("html_api_cached_actions")
            prompt += "\nSoulo.voiceSearch(): " + CustomizationText.text("html_api_voice")
            prompt += "\nsoulo:contextchange: " + CustomizationText.text("html_api_context_event")
            prompt += "\n" + #"Soulo.getContext().quickLinks · Soulo.getContext().wrapQuickLinks · Soulo.perform("quickLinks")"#
            prompt += "\n" + #"Soulo.perform("translationPreferences") · Soulo.perform("backups") · Soulo.perform("backupList")"#
            prompt += "\n\n" + CustomizationText.text("prompt_inline_search")
            prompt += "\n" + #"Soulo.searchOnPlatform(query, id) · Soulo.searchOnPlatform("", "baidu") · Soulo.perform("playLast")"#
            prompt += "\n" + CustomizationText.text("html_api_managed_shortcuts")
            prompt += "\n" + CustomizationText.text("prompt_adaptive_template")
            if module == .home { prompt += "\n" + CustomizationText.text("prompt_home_layout_standard") }
            prompt += "\n" + CustomizationText.text("prompt_landing_collections")
            prompt += "\n\n" + CustomizationText.text("html_api_wallpaper")
            if module == .home, previewHTML == nil || previewHTML?.contains("wallpaper-and-search") == true {
                prompt += "\n" + CustomizationText.text("html_api_home_chrome")
            }
            prompt += "\n" + CustomizationText.text("html_api_zoom")
            prompt += "\n\n" + CustomizationText.text("html_api_icon") + "\n" + CustomizationText.text("html_api_image")
            prompt += "\n" + CustomizationHTMLAssets.imageNames.joined(separator: ", ")
            if let previewHTML, !previewHTML.isEmpty {
                return prompt + "\n\n" + CustomizationText.text("prompt_current_html") + "\n\n" + previewHTML
            }
        }
        let example = source(for: module)
        return example.isEmpty ? prompt : prompt + "\n\n" + example
    }
}
