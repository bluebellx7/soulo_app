import XCTest
import WebKit
import SwiftUI
@testable import Soulo

final class CustomizationTests: XCTestCase {
    func testPromptUsesPreviewHTMLAndKeepsEmptyEditorExample() {
        let html = "<main><h1>Current preview only</h1></main>"
        for module in [CustomizationModule.home, .newTab] {
            let prompt = CustomizationExamples.prompt(for: module, previewHTML: html)
            XCTAssertTrue(prompt.hasSuffix(html))
            XCTAssertTrue(prompt.contains("data-soulo-shortcuts"))
            XCTAssertTrue(prompt.contains("data-soulo-search-controls"))
            XCTAssertFalse(prompt.contains(CustomizationExamples.source(for: module)))
            XCTAssertTrue(CustomizationExamples.prompt(for: module).hasSuffix(CustomizationExamples.source(for: module)))
        }
    }

    func testHomeCornerControlsFollowTemplateAndSupportOlderLayouts() throws {
        let button = "<button data-soulo-action='settings'>Settings</button>"
        let source = "<main><form data-soulo-search-controls></form>" + button + "</main>"
        let legacy = try CustomizationHTML.parse(source)
        XCTAssertTrue(legacy.defaultHomeChrome.showTopTabs)
        XCTAssertFalse(legacy.defaultHomeChrome.showTopMenu)
        let inline = try CustomizationHTML.parse(source + "<a data-soulo-action='tabs'>Tabs</a>")
        XCTAssertFalse(inline.defaultHomeChrome.showTopTabs)
        for (mode, tabs, menu) in [("none", false, false), ("tabs", true, false),
                                   ("menu", false, true), ("both", true, true)] {
            let html = try CustomizationHTML.parse("<meta name='soulo-top-controls' content='\(mode)'>" + source)
            XCTAssertEqual(html.defaultHomeChrome, .init(showTopTabs: tabs, showTopMenu: menu))
        }
    }

    func testSourceSharingPreservesLongDraftAndUsesSourceFileTypes() throws {
        let html = "<!doctype html>\r\n" + String(repeating: "<!-- 自定义首页 -->\r\n", count: 8_000)
        let cases: [(CustomizationModule, String, String)] = [
            (.home, html, "soulo-home.html"),
            (.newTab, "<main>新标签页</main>", "soulo-new-tab.html"),
            (.home, "  {\"title\":\"旧布局\"}\n", "soulo-home.json"),
            (.widget, "{}", "soulo-widget.json"),
            (.platform, "{}", "soulo-search-platform.json"),
            (.script, "// ==UserScript==\n// @name 测试\n// ==/UserScript==\n", "soulo-script.user.js"),
            (.webExtension, "{}", "soulo-extension.json")
        ]
        for (module, source, name) in cases {
            var file: CustomizationSourceShareFile? = try CustomizationSourceShareFile(source: source, module: module)
            let url = try XCTUnwrap(file?.url)
            XCTAssertEqual(url.lastPathComponent, name)
            XCTAssertEqual(try Data(contentsOf: url), Data(source.utf8))
            file = nil
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        }
    }

    @MainActor
    func testOfficialCatalogRendersAndRunsItsControls() async throws {
        struct Entry: Decodable {
            let module: String
            let file: String
            let name: String
        }
        guard let root = ProcessInfo.processInfo.environment["SOULO_CATALOG_FIXTURES"] else {
            throw XCTSkip("Requires the local catalog fixtures")
        }
        let folder = URL(fileURLWithPath: root, isDirectory: true)
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appendingPathComponent("catalog.json")))
        XCTAssertEqual(Dictionary(grouping: entries, by: \.module).mapValues(\.count), ["home": 10, "newTab": 8, "widget": 8])

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(CustomizationHTMLAssets(), forURLScheme: CustomizationHTMLAssets.scheme)
        for name in Set(CustomizationHTML.homeActions.map(\.symbol) + ["square.on.square", "plus.circle", "chevron.down"]) {
            let url = try XCTUnwrap(URL(string: "soulo-asset://symbol/\(name)"))
            XCTAssertNotNil(CustomizationHTMLAssets.imageData(for: url), name)
        }
        let fixture = """
        window.qa = {queries:[], actions:[], scopes:[], platformSearches:[], errors:[]};
        const entries = new Map();
        Object.defineProperty(window,'localStorage',{configurable:true,value:{
            getItem: key => entries.get(key) ?? null,
            setItem: (key,value) => entries.set(key,value)
        }});
        addEventListener('error', event => { if (event.message) window.qa.errors.push(event.message); });
        window.Soulo = {
            search: query => window.qa.queries.push(query),
            perform: action => window.qa.actions.push(action),
            selectSearchScope: id => {
                window.qa.scopes.push(id);
                searchControls.scopeID = id;
                document.dispatchEvent(new Event('soulo:contextchange'));
            },
            searchOnPlatform: (query, id) => window.qa.platformSearches.push([query, id]),
            voiceSearch: () => window.qa.actions.push('voice'),
            icon: name => 'soulo-asset://symbol/' + name,
            image: name => 'soulo-asset://image/' + name,
            getContext: () => ({
                bookmarks: [
                    {title:'设计笔记',url:'https://example.com/design',favicon:'soulo-asset://symbol/star.fill'},
                    {title:'阅读清单',url:'https://example.org/read',favicon:'soulo-asset://symbol/missing-symbol-test'},
                    {title:'本周摄影与展览',url:'https://example.net/photo'},
                    {title:'城市骑行地图',url:'https://example.com/cycling'},
                    {title:'山野手记',url:'https://example.net/mountain'},
                    {title:'旅行计划',url:'https://example.com/travel'}
                ],
                recentSearches:['城市漫步','纸张与字体','周末天气','附近的博物馆','山间步道','日落时间'],
                searchControls: window.qa.hasSearchControls ? searchControls : undefined
            })
        };
        const searchControls = {
            scopeID: 'region:international',
            scopes: [{id:'region:international',title:'International'},{id:'region:china',title:'China'},
                ...Array.from({length: 14}, (_, index) => ({id:'group:' + index,title:'Group ' + index}))],
            platforms: [{id:'test-engine',title:'Test engine',icon:'icon_google'}],
            labels: {platforms:'Platforms',manage:'Platform Management',settings:'Settings',scan:'Scan QR code',private:'Private Browsing',empty:'No platforms',done:'Done'},
            isPrivate: false
        };
        """
        configuration.userContentController.addUserScript(WKUserScript(source: fixture, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.addUserScript(WKUserScript(source: CustomizationHTMLSearch.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let layoutScript = try XCTUnwrap(CustomizationTemplateLayout.script)
        configuration.userContentController.addUserScript(WKUserScript(
            source: layoutScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient
        ))
        configuration.userContentController.addUserScript(WKUserScript(source: CustomizationHTMLBridge.catalogCollections, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 520), configuration: configuration)
        let newDesks = ["home/app-desk.html", "home/quiet-grid.html"]
        let wallpaperKeys = [
            "home/app-desk.html": "SOULO_CATALOG_APP_DESK_WALLPAPER",
            "new-tab/daylight-clock.html": "SOULO_CATALOG_APP_DESK_WALLPAPER",
            "home/quiet-grid.html": "SOULO_CATALOG_QUIET_DESK_WALLPAPER",
            "home/panorama.html": "SOULO_CATALOG_QUIET_DESK_WALLPAPER"
        ]
        let faviconSurfaces = [
            "home/tidal-desk.html": "#bookmarks",
            "home/daily-index.html": "#bookmarks",
            "home/reading-room.html": "#shelf",
            "home/tile-desk.html": "#tiles",
            "new-tab/bookmark-drawer.html": "#drawer",
            "home/app-desk.html": "#favorites"
        ]
        for entry in entries {
            let data = try Data(contentsOf: folder.appendingPathComponent(entry.file))
            if entry.module == "widget" {
                let widget = try JSONDecoder().decode(SouloCustomWidgetConfiguration.self, from: data)
                XCTAssertNil(widget.invalidField, entry.name)
                for url in [widget.widgetURL] + (widget.shortcuts ?? []).map(\.link) {
                    XCTAssertNotNil(url.flatMap(SouloURLRoute.parse), entry.name)
                }
                for wide in [false, true] {
                    let content = SouloCustomWidgetContent(configuration: widget, isWide: wide)
                        .padding(14)
                        .frame(width: wide ? 336 : 154, height: 154)
                        .background {
                            SouloCustomWidgetBackground(palette: widget.palette, wallpaper: nil,
                                customColor: SouloCustomWidgetConfiguration.Colors.color(widget.colors?.background))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 23))
                    let renderer = ImageRenderer(content: content)
                    renderer.scale = 2
                    let shot = XCTAttachment(image: try XCTUnwrap(renderer.uiImage, entry.name))
                    shot.name = entry.file + (wide ? " medium" : " small")
                    shot.lifetime = .keepAlways
                    add(shot)
                }
                var edited = widget
                edited.title = "Catalog test"
                edited.colors = .init(background: "#427861", text: "#FCF8EC", accent: "#E7D298")
                XCTAssertNil(edited.invalidField, entry.name)
                let restored = try JSONDecoder().decode(SouloCustomWidgetConfiguration.self, from: JSONEncoder().encode(edited))
                XCTAssertEqual(restored, edited, entry.name)
                edited.colors?.background = "url(https://example.org/)"
                XCTAssertEqual(edited.invalidField, "colors", entry.name)
                continue
            }

            let html = try CustomizationHTML.parse(try XCTUnwrap(String(data: data, encoding: .utf8)))
            let module: CustomizationModule = entry.module == "home" ? .home : .newTab
            let layout = try XCTUnwrap(CustomizationTemplateLayout.configuration(for: html, module: module, restoresState: false))
            XCTAssertTrue(Set(["favorites", "recent"]).isSubset(of: Set(layout.sections.map(\.id))), entry.name)
            XCTAssertEqual(layout.id, URL(fileURLWithPath: entry.file).deletingPathExtension().lastPathComponent, entry.name)
            XCTAssertGreaterThanOrEqual(layout.sections.count, 3, entry.name)
            let firstSection = try XCTUnwrap(layout.sections.first { !$0.required })
            let stamp = UUID().uuidString
            var document = html.document(hostsNativeSearch: false, templateLayout: layout)
                .replacingOccurrences(of: "</body>", with: "<script>window.qa.stamp='\(stamp)';</script></body>")
            if html.usesWallpaper {
                let background = "<style>html.soulo-wallpaper{background:linear-gradient(155deg,#788d88,#304c48 57%,#202b26)!important}</style>"
                document = document.replacingOccurrences(of: "</head>", with: background + "</head>")
            }
            view.frame.size = CGSize(width: 320, height: 520)
            let start = Date()
            view.loadHTMLString(document, baseURL: nil)
            var ready = false
            for _ in 0..<70 {
                ready = (try? await view.evaluateJavaScript("window.qa?.stamp === '\(stamp)' && document.readyState !== 'loading'")) as? Bool == true
                if ready { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertTrue(ready, entry.name)
            let selectors = String(decoding: try JSONEncoder().encode(layout.sections.map(\.selector)), as: UTF8.self)
            let missing = try await view.evaluateJavaScript("""
                \(selectors).filter(selector => !document.querySelector('main')?.querySelector(selector))
                """) as? [String]
            XCTAssertEqual(missing, [], entry.name)
            print("CATALOG_RENDER \(entry.file) \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            let width = try await view.evaluateJavaScript("document.documentElement.scrollWidth") as? Double
            XCTAssertLessThanOrEqual(try XCTUnwrap(width), 321, entry.name)
            if entry.module == "home" {
                XCTAssertTrue(html.usesWallpaper, entry.name)
                XCTAssertFalse(html.usesHomeChrome, entry.name)
                let positions = try await view.evaluateJavaScript("""
                    (() => {
                      const fields = document.querySelectorAll('#query');
                      if (fields.length !== 1 || document.querySelector('[data-soulo-surface=search]') ||
                          getComputedStyle(fields[0]).visibility !== 'visible') return null;
                      const field = fields[0];
                      const scroll = document.scrollingElement;
                      const tail = document.createElement('div');
                      tail.style.height = `${scroll.clientHeight + 48}px`;
                      document.body.append(tail);
                      const start = field.getBoundingClientRect().top;
                      scroll.scrollTop = 48;
                      const result = [start, field.getBoundingClientRect().top, scroll.scrollTop];
                      scroll.scrollTop = 0;
                      tail.remove();
                      return result;
                    })()
                    """) as? [Double]
                let frame = try XCTUnwrap(positions, entry.name)
                XCTAssertGreaterThan(frame[2], 0, entry.name)
                XCTAssertEqual(frame[0] - frame[1], frame[2], accuracy: 1, entry.name)
            }
            if entry.file.hasSuffix("window-seat.html") {
                for _ in 0..<30 {
                    if (try? await view.evaluateJavaScript("document.querySelector('.portrait').naturalWidth > 0")) as? Bool == true { break }
                    try await Task.sleep(for: .milliseconds(30))
                }
                let decoded = try await view.evaluateJavaScript("document.querySelector('.portrait').naturalWidth > 0") as? Bool
                XCTAssertEqual(decoded, true, entry.name)
            }
            if let list = faviconSurfaces[entry.file] {
                let icon = """
                    document.querySelector('\(list) a[href*="example.com"] img')?.naturalWidth > 0
                """
                for _ in 0..<24 {
                    if (try? await view.evaluateJavaScript(icon)) as? Bool == true { break }
                    try await Task.sleep(for: .milliseconds(25))
                }
                let iconLoaded = try await view.evaluateJavaScript(icon) as? Bool
                XCTAssertEqual(iconLoaded, true, entry.name)
                let fallbackVisible = try await view.evaluateJavaScript("""
                    document.querySelector('\(list) a[href*="example.org"] span').textContent.trim().length > 0
                """) as? Bool
                XCTAssertEqual(fallbackVisible, true, entry.name)
            }
            if newDesks.contains(entry.file) {
                view.frame.size = CGSize(width: 820, height: 640)
                var wideLayout: Bool?
                for _ in 0..<20 {
                    wideLayout = try await view.evaluateJavaScript(
                        "innerWidth >= 800 && document.documentElement.scrollWidth <= innerWidth"
                    ) as? Bool
                    if wideLayout == true { break }
                    try await Task.sleep(for: .milliseconds(30))
                }
                XCTAssertEqual(wideLayout, true, entry.name)
            }
            // Supply the wallpaper only for the cover. Keep the template and the
            // subsequent no-embedded-images assertion independent of the fixture.
            if let key = wallpaperKeys[entry.file], let path = ProcessInfo.processInfo.environment[key] {
                let photo = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
                _ = try await view.callAsyncJavaScript("""
                    const image = new Image();
                    image.src = 'data:image/jpeg;base64,' + jpeg;
                    await image.decode();
                    document.documentElement.style.setProperty('background', 'url(' + image.src + ') center/cover fixed', 'important');
                    """, arguments: ["jpeg": photo.base64EncodedString()], in: nil, contentWorld: .page)
            }
            // Keep the narrow layout assertions above independent of the market's portrait cover.
            view.frame.size = CGSize(width: 402, height: 760)
            for _ in 0..<40 {
                let ready = try await view.evaluateJavaScript("""
                    innerWidth === 402 && document.documentElement.scrollWidth <= innerWidth &&
                    Array.from(document.images).every(image => image.complete)
                    """) as? Bool
                if ready == true { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            let coverWidth = try await view.evaluateJavaScript("document.documentElement.scrollWidth") as? Int
            XCTAssertEqual(coverWidth, 402, entry.name)
            try await Task.sleep(for: .milliseconds(120))
            let shot = XCTAttachment(image: try await view.takeSnapshot(configuration: nil))
            shot.name = entry.file
            shot.lifetime = .keepAlways
            add(shot)
            if let key = wallpaperKeys[entry.file], ProcessInfo.processInfo.environment[key] != nil {
                _ = try await view.evaluateJavaScript("document.documentElement.style.removeProperty('background'); void 0")
            }

            let actions = try await view.evaluateJavaScript("""
            [...document.querySelectorAll('[data-soulo-action]')].map(button=>button.dataset.souloAction)
            """) as? [String] ?? []
            XCTAssertTrue(actions.allSatisfy { HomeToolbarAction(rawValue: $0) != nil }, entry.name)
            if entry.module == "home" {
                XCTAssertFalse(html.defaultHomeChrome.showTopTabs, entry.name)
                XCTAssertFalse(html.defaultHomeChrome.showTopMenu, entry.name)
                for action in ["tabs", "settings"] {
                    XCTAssertEqual(actions.filter { $0 == action }.count, 1, "\(entry.name) \(action)")
                    let isReachable = try await view.evaluateJavaScript("""
                        (() => {
                          const button = document.querySelector('[data-soulo-action="\(action)"]');
                          if (!button) return false;
                          const original = scrollY;
                          button.scrollIntoView({ block: 'center' });
                          const rect = button.getBoundingClientRect();
                          const hit = document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2);
                          window.scrollTo(0, original);
                          return rect.width >= 40 && rect.height >= 40 && button.contains(hit);
                        })()
                        """) as? Bool
                    XCTAssertEqual(isReachable, true, "\(entry.name) \(action)")
                }
            }
            let controls = try await view.evaluateJavaScript("""
            (() => {
              document.querySelector('#open-search')?.click();
              const field = document.getElementById('query');
              if (!field) return false;
              field.value = 'catalog-smoke-search';
              field.form.requestSubmit();
              document.querySelectorAll('[data-soulo-action]').forEach(button => button.click());
              return window.qa.queries.at(-1) === 'catalog-smoke-search';
            })()
            """) as? Bool
            XCTAssertEqual(controls, true, entry.name)
            let handled = try await view.evaluateJavaScript("window.qa.actions") as? [String]
            XCTAssertEqual(handled, actions, entry.name)
            let searchControlsWork = try await view.evaluateJavaScript("""
                (() => {
                  const form = document.querySelector('[data-soulo-search-controls]');
                  const leading = form?.querySelector('[data-soulo-search-menu]');
                  const input = form?.querySelector('input[type=search]');
                  if (!input || !leading) return false;
                  if (document.getElementById('soulo-inline-search')) return false;
                  window.qa.hasSearchControls = true;
                  document.dispatchEvent(new Event('soulo:contextchange'));
                  const dialog = form.closest('dialog');
                  if (dialog && !dialog.open) dialog.showModal();
                  input.value = '';
                  leading.click();
                  const panel = document.querySelector('#soulo-inline-search');
                  const menuHasSettings = !!panel.querySelector('button[aria-label=Settings]');
                  if (panel.hidden || menuHasSettings === !!document.querySelector('[data-soulo-action="settings"]')) return false;
                  const groups = panel.querySelector('.sl-scopes');
                  const manage = panel.querySelector('button[aria-label="Platform Management"]');
                  const scan = panel.querySelector('button[aria-label="Scan QR code"]');
                  const fixed = [scan.offsetTop, manage.offsetTop];
                  groups.scrollTop = 100;
                  if (groups.scrollTop <= 0 || panel.scrollTop !== 0 ||
                      manage.offsetTop !== fixed[1] || scan.offsetTop !== fixed[0]) return false;
                  panel.querySelector('button[aria-label=China]').click();
                  if (!panel.hidden || window.qa.scopes.at(-1) !== 'region:china') return false;
                  input.value = 'a keyword';
                  input.dispatchEvent(new Event('input'));
                  const option = panel.querySelector('button[aria-label="Test engine"]');
                  if (panel.hidden || !option) return false;
                  option.click();
                  const picked = window.qa.platformSearches.at(-1);
                  if (!panel.hidden || picked?.join('|') !== 'a keyword|test-engine') return false;
                  input.value = 'https://example.org';
                  input.dispatchEvent(new Event('input'));
                  return panel.hidden;
                })()
                """) as? Bool
            XCTAssertEqual(searchControlsWork, true, entry.name)
            let errors = try await view.evaluateJavaScript("window.qa.errors") as? [String]
            XCTAssertEqual(errors, [], entry.name)

            let interaction: String?
            if newDesks.contains(entry.file) {
                let hasDeskContent = try await view.evaluateJavaScript("document.querySelector('#clock, #days') !== null") as? Bool
                XCTAssertEqual(hasDeskContent, true, entry.name)
                let menu = try await view.evaluateJavaScript("""
                    document.querySelector('#voice').click();
                    window.qa.actions.at(-1)
                """) as? String
                XCTAssertEqual(menu, "voice", entry.name)
            }
            switch entry.file {
            case "home/app-desk.html":
                XCTAssertEqual(Set(actions), Set(CustomizationHTML.homeActions.map(\.rawValue)))
                interaction = """
                const note = document.querySelector('#note');
                note.value = 'Desk note';
                note.dispatchEvent(new Event('blur'));
                document.querySelector('#recent button').click();
                return localStorage.getItem('soulo.app-desk.note.v1') === note.value
                    && window.qa.queries.at(-1) === '城市漫步'
                    && document.querySelector('#clock').dateTime.length > 12;
                """
            case "home/quiet-grid.html":
                interaction = """
                const month = document.querySelector('#month-title');
                const original = month.textContent;
                document.querySelector('#next').click();
                if (original === month.textContent) return false;
                document.querySelector('#prev').click();
                document.querySelector('#task').value = 'Desk task';
                document.querySelector('#tasks-form').requestSubmit();
                document.querySelector('#tasks input').click();
                const done = JSON.parse(localStorage.getItem('soulo.quiet-grid.tasks.v1'))[0].done;
                document.querySelector('#tasks .remove').click();
                return done && original === month.textContent && !document.querySelector('#tasks li');
                """
            case "home/tile-desk.html":
                interaction = """
                document.querySelector('[data-pane="recentSearches"]').click();
                return document.querySelector('#tiles button').textContent.includes('城市漫步');
                """
            case "home/today-list.html":
                interaction = """
                document.querySelector('#task').value = 'Test task';
                document.querySelector('#task-form').requestSubmit();
                document.querySelector('#tasks input').click();
                const saved = JSON.parse(localStorage.getItem('soulo.today-list.tasks.v1'));
                document.querySelector('#tasks button').click();
                return saved[0].done && !document.querySelector('#tasks li');
                """
            case "home/panorama.html", "new-tab/daylight-clock.html":
                interaction = """
                const tools = document.querySelector('.stage .tools');
                return document.documentElement.classList.contains('soulo-wallpaper') &&
                    !document.documentElement.innerHTML.includes('data:image/') &&
                    (!tools || innerHeight - tools.getBoundingClientRect().bottom >= 66);
                """
            case "new-tab/focus-session.html":
                interaction = """
                document.querySelector('[data-min="5"]').click();
                document.querySelector('#toggle').click();
                let state = JSON.parse(localStorage.getItem('soulo.focus-session.v1'));
                document.querySelector('#toggle').click();
                const paused = JSON.parse(localStorage.getItem('soulo.focus-session.v1'));
                document.querySelector('#reset').click();
                return state.deadline > Date.now() && paused.deadline === 0 && document.querySelector('#timer').textContent === '05:00';
                """
            case "new-tab/single-sheet.html":
                interaction = """
                const note = document.querySelector('#note');
                note.value = 'A test note';
                note.dispatchEvent(new Event('input'));
                return JSON.parse(localStorage.getItem('soulo.single-sheet.note.v1')) === note.value;
                """
            case "new-tab/color-study.html":
                interaction = """
                document.querySelector('button[data-color="grove"]').click();
                return document.documentElement.dataset.color === 'grove';
                """
            case "new-tab/bookmark-drawer.html":
                interaction = """
                const filter = document.querySelector('#filter');
                filter.value = 'example.org';
                filter.dispatchEvent(new Event('input'));
                return document.querySelectorAll('#drawer a').length === 1 && document.querySelector('#drawer a').href.endsWith('/read');
                """
            case "new-tab/week-card.html":
                interaction = """
                const days = document.querySelectorAll('#week button'), memo = document.querySelector('#memo');
                days[0].click();
                memo.value = 'Monday';
                memo.dispatchEvent(new Event('input'));
                days[1].click();
                const separate = memo.value !== 'Monday';
                days[0].click();
                return separate && memo.value === 'Monday';
                """
            default: interaction = nil
            }
            if let interaction {
                let worked = try await view.evaluateJavaScript("(() => { \(interaction) })()") as? Bool
                XCTAssertEqual(worked, true, entry.name)
            }

            var personalized = layout
            personalized.state.hidden = [firstSection.id]
            personalized.state.hiddenEntries = ["control-voice"]
            let reading = layout.id == "reading-room"
            personalized.state.colors = ["accent": "#cbaa80"]
            personalized.state.shownCollections = ["favorites", "recent"]
            let shortcutIDs = ["extensions", "history", "tabs", "settings", "browserToolbar"]
            personalized.state.shortcutActions = shortcutIDs
            if reading {
                personalized.state.readingRoomShowsRecents = true
            }
            personalized.state.title = "Personalized template"
            let stateJSON = String(decoding: try JSONEncoder().encode(personalized.state), as: UTF8.self)
            XCTAssertEqual(layout.validatedState(stateJSON), personalized.state, entry.name)
            view.loadHTMLString(html.document(hostsNativeSearch: false, templateLayout: personalized), baseURL: nil)
            let selector = String(decoding: try JSONEncoder().encode(firstSection.selector), as: UTF8.self)
            let shortcutJSON = String(decoding: try JSONEncoder().encode(shortcutIDs), as: UTF8.self)
            var checks: [Bool]?
            for _ in 0..<60 {
                checks = try? await view.evaluateJavaScript("""
                    (() => {
                      const hidden = node => node?.hasAttribute('data-soulo-layout-hidden') === true;
                      const title = document.querySelector('main h1');
                      const root = document.documentElement;
                      const dock = document.querySelector('[data-layout-shortcuts]');
                      const shortcuts = Array.from(dock?.querySelectorAll(':scope > button[data-soulo-action]') ?? []);
                      const width = root.clientWidth;
                      return [
                        hidden(document.querySelector('main')?.querySelector(\(selector))),
                        hidden(document.querySelector('#voice')),
                        root.style.getPropertyValue('--soulo-theme-color') === '#cbaa80' &&
                          (root.hasAttribute('data-template-theme') || root.hasAttribute('data-reading-theme')),
                        JSON.stringify(shortcuts.map(button => button.dataset.souloAction)) === JSON.stringify(\(shortcutJSON)) &&
                          shortcuts.every(button => {
                            const box = button.getBoundingClientRect();
                            return box.left >= 0 && box.right <= width &&
                              getComputedStyle(button.querySelector('.sl-dock-label')).whiteSpace === 'nowrap';
                          }) && root.scrollWidth === width,
                        \(reading ? "!hidden(document.querySelector('.sl-reading-recents')) && document.querySelectorAll('.sl-reading-term').length === 6"
                                  : "true"),
                        document.querySelectorAll('meta[name="viewport"]').length === 1,
                        !title || title.textContent === 'Personalized template',
                        [...document.querySelectorAll('main [data-sl-collection]')].every(section =>
                          !hidden(section) && section.querySelectorAll('li').length === 6),
                        root.dataset.catalogLayout !== 'tidal-desk' ||
                          !getComputedStyle(document.querySelector('.cover')).backgroundImage.includes('19, 53, 72')
                      ];
                    })()
                    """) as? [Bool]
                if checks?.allSatisfy({ $0 }) == true { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertEqual(checks, Array(repeating: true, count: 9), entry.name)
            if layout.id != "command-line" {
                try await assertShortcutGlyphDraws(in: view, template: entry.file)
            }
        }
    }

    @MainActor
    private func assertShortcutGlyphDraws(in view: WKWebView, template: String) async throws {
        let selector = "[data-layout-shortcuts] > button[data-soulo-action=extensions] .sl-symbol"
        let bounds = try await view.evaluateJavaScript("""
        (() => {
          const glyph = document.querySelector('\(selector)');
          if (!glyph) return null;
          glyph.scrollIntoView({block: 'center', inline: 'nearest'});
          const box = glyph.getBoundingClientRect();
          return [box.x, box.y, box.width, box.height];
        })()
        """) as? [Double]
        let box = try XCTUnwrap(bounds, template)
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3]).integral
        try await Task.sleep(for: .milliseconds(90))
        let visible = try await view.takeSnapshot(configuration: snapshot).pngData()
        _ = try await view.evaluateJavaScript("document.querySelector('\(selector)').style.visibility = 'hidden'")
        let hidden = try await view.takeSnapshot(configuration: snapshot).pngData()
        _ = try await view.evaluateJavaScript("document.querySelector('\(selector)').style.visibility = ''")
        XCTAssertNotNil(visible, template)
        XCTAssertNotNil(hidden, template)
        XCTAssertNotEqual(visible, hidden, "The replacement icon must paint pixels in \(template)")
    }

    @MainActor
    func testOlderSavedLandingCanRenderAThumbnail() async throws {
        let layout = try CustomizationLanding.parse("<h1>Saved home</h1><style>body{background:#81563e}</style>", module: .home)
        let rendered = await CustomizationCopyThumbnailRenderer().image(for: layout, module: .home)
        let image = try XCTUnwrap(rendered)
        XCTAssertGreaterThan(image.size.width, 20)
        XCTAssertGreaterThan(image.size.height, 20)
        XCTAssertNotNil(CustomizationLibrary.thumbnailData(for: image))
    }

    @MainActor
    func testLayoutSettingsKeepLegacyStateAndRejectInvalidColors() throws {
        let source = """
        <!doctype html><html><head><title>阅览台</title><meta name="soulo-top-controls" content="tabs"></head>
        <body><main><h1>阅览台</h1><nav class="study-tools"></nav></main></body></html>
        """
        let html = try CustomizationHTML.parse(source)
        let config = try XCTUnwrap(CustomizationTemplateLayout.configuration(for: html, module: .home, restoresState: false))
        XCTAssertEqual(config.legacyTabs, ".study-tools")
        XCTAssertFalse(html.defaultHomeChrome.showTopTabs)
        let oldState = #"{"hidden":["favorites"],"order":["search","favorites"]}"#
        XCTAssertEqual(config.validatedState(oldState)?.hidden, ["favorites"])
        let invalidState = #"{"hidden":[],"order":[],"colors":{"background":"transparent"}}"#
        XCTAssertNil(config.validatedState(invalidState))
        let duplicates = #"{"hidden":[],"order":[],"readingRoomShortcuts":["tabs","tabs"]}"#
        XCTAssertNil(config.validatedState(duplicates))
        let invalidShortcut = #"{"hidden":[],"order":[],"readingRoomShortcuts":["more"]}"#
        XCTAssertNil(config.validatedState(invalidShortcut))
        let fiveShortcuts = #"{"hidden":[],"order":[],"readingRoomShortcuts":["tabs","downloads","scanner","settings","bookmarks"]}"#
        XCTAssertEqual(config.validatedState(fiveShortcuts)?.readingRoomShortcuts?.count, 5)
    }

    @MainActor
    func testLandingRendersClassicModuleAndWorkerJavaScript() async throws {
        let source = """
        <!doctype html><html lang="en" data-purpose="render-test"><head>
          <script>window.classic = 41;</script>
        </head><body>
          <button onclick="document.body.dataset.clicked = 'yes'">Click</button>
          <script type="module">
            await Promise.resolve();
            localStorage.setItem('render-test', String(window.classic + 1));
            document.body.dataset.module = localStorage.getItem('render-test');
            const url = URL.createObjectURL(new Blob(['postMessage(73);'], {type:'text/javascript'}));
            const worker = new Worker(url);
            worker.onmessage = event => {
              document.body.dataset.worker = event.data;
              worker.terminate();
              URL.revokeObjectURL(url);
            };
          </script>
        </body></html>
        """
        let html = try CustomizationHTML.parse(source)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        for script in CustomizationHTMLBridge.scripts(for: .home, observeSurfaces: false, data: .init(), initialStorage: [:]) {
            config.userContentController.addUserScript(script)
        }
        let view = WKWebView(frame: .zero, configuration: config)
        view.loadHTMLString(html.document, baseURL: nil)
        var values: [String]?
        for _ in 0..<80 {
            values = try? await view.evaluateJavaScript("""
            document.querySelector('button')?.click();
            [document.documentElement.dataset.purpose, document.body.dataset.module,
             document.body.dataset.worker, document.body.dataset.clicked].map(value => value || '');
            """) as? [String]
            if values == ["render-test", "42", "73", "yes"] { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(values, ["render-test", "42", "73", "yes"])
    }

    func testEveryLandingAndWidgetPresetProducesAnInstallableSource() throws {
        for module in [CustomizationModule.home, .newTab] {
            for preset in CustomizationExamples.LandingPreset.allCases {
                let source = preset.source(for: module)
                let layout = try CustomizationLanding.parse(source, module: module)
                XCTAssertEqual(layout.html?.source, source)
                XCTAssertEqual(layout.html?.landingPreset, preset)
                XCTAssertTrue(source.hasPrefix("<!doctype html>"))
            }
        }
        for preset in CustomizationExamples.WidgetPreset.allCases {
            let config = try CustomizationInput.decode(SouloCustomWidgetConfiguration.self,
                                                       from: preset.source, module: .widget)
            XCTAssertNil(config.invalidField, preset.rawValue)
        }
    }

    func testPreviousPresetSourceOpensAsEditableHTML() throws {
        let source = """
        {"version": 1, "title": "Notes <test>", "palette": "ink", "shortcuts": [], "nativePreset": "notepad"}
        """
        for module in [CustomizationModule.home, .newTab] {
            let html = CustomizationLanding.editableSource(source, for: module)
            XCTAssertTrue(html.contains("<title>Notes &lt;test&gt;</title>"))
            XCTAssertEqual(try CustomizationLanding.parse(source, module: module).html?.source, html)
            XCTAssertEqual(CustomizationLanding.editableSource(html, for: module), html)
        }
    }

    func testDefaultNewTabUsesTheMarketCompatibleMarkerAndMigratesExistingSources() throws {
        let source = CustomizationExamples.source(for: .newTab)
        let marker = " data-soulo-new-tab=\"standard\""
        XCTAssertTrue(source.contains(marker))
        XCTAssertFalse(source.contains(CustomizationHTML.legacyStandardNewTabMarker))
        let legacy = source.replacingOccurrences(of: marker, with: "")
            .replacingOccurrences(of: "<title>", with: CustomizationHTML.legacyStandardNewTabMarker + "<title>")
        XCTAssertTrue(try CustomizationLanding.parse(legacy, module: .newTab).html?.usesStandardNewTab == true)
        XCTAssertEqual(CustomizationLanding.editableSource(legacy, for: .newTab), source)
    }

    @MainActor
    func testCompactLandingExamplesAndSavedHomeKeepSearchWithinTheViewport() async throws {
        let longText = String(repeating: "长书签与搜索词", count: 15)
        let data = CustomizationHTMLData(
            bookmarks: (0..<10).map { .init(title: longText, url: "https://example.com/\($0)") },
            recentSearches: (0..<10).map { "\(longText)\($0)" },
            recentlyClosed: [.init(id: UUID(), title: "Closed test tab", host: "example.com")],
            searchScopes: [.init(id: "international", title: "International", isSelected: true)]
        )
        for module in [CustomizationModule.home, .newTab] {
            let example = CustomizationExamples.source(for: module)
            var samples = [("Default", example)] + CustomizationExamples.LandingPreset.allCases.map { ($0.rawValue, $0.source(for: module)) }
            if module == .home {
                let saved = example.replacingOccurrences(of: "grid-template-columns: minmax(0,1fr);", with: "")
                    .replacingOccurrences(of: "min(100%, 420px)", with: "min(100%, 560px)")
                    .replacingOccurrences(of: "min-width: 0;", with: "")
                    .replacingOccurrences(of: "max-width: 100%; overflow-x: auto", with: "overflow-x: auto")
                samples.append(("Previously saved Home", saved))
                if let tidalDesk = ProcessInfo.processInfo.environment["SOULO_TIDAL_DESK_QA"] {
                    samples.append(("Tidal Desk", tidalDesk))
                }
            } else {
                if let clock = ProcessInfo.processInfo.environment["SOULO_CLOCK_TAB_QA"] {
                    samples.append(("Daylight Clock", clock))
                }
                if let window = ProcessInfo.processInfo.environment["SOULO_WINDOW_TAB_QA"] {
                    samples.append(("Window Seat", window))
                }
            }
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.setURLSchemeHandler(CustomizationHTMLAssets(), forURLScheme: CustomizationHTMLAssets.scheme)
            for script in CustomizationHTMLBridge.scripts(for: module, observeSurfaces: false,
                                                            data: data, initialStorage: [:]) {
                configuration.userContentController.addUserScript(script)
            }
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 425), configuration: configuration)
            for (name, source) in samples {
                let html = try CustomizationHTML.parse(source)
                let marker = UUID().uuidString
                var document = html.document(hostsNativeSearch: html.usesHomeChrome)
                    .replacingOccurrences(of: "</body>", with: "<span hidden id='\(marker)'></span></body>")
                if name == "Daylight Clock" {
                    let backdrop = "<style>html.soulo-wallpaper{background:linear-gradient(135deg,#626656,#21342d)!important}</style>"
                    document = document.replacingOccurrences(of: "</head>", with: backdrop + "</head>")
                }
                view.loadHTMLString(document, baseURL: nil)
                let resultScript = """
                (() => {
                    if (!document.getElementById('\(marker)')) return null;
                    const rect = document.querySelector('#clock.clock, form')?.getBoundingClientRect();
                    return [innerWidth, document.documentElement.scrollWidth,
                        rect?.left ?? 0, rect?.right ?? 0, rect?.height ?? 0,
                        document.querySelector('#bookmarks-list')?.children.length ?? -1];
                })();
                """
                var result: [Double]?
                for _ in 0..<80 {
                    result = (try? await view.evaluateJavaScript(resultScript)) as? [Double]
                    if let result, !html.usesHomeChrome || result[5] > 0 { break }
                    try await Task.sleep(for: .milliseconds(35))
                }
                let metrics = try XCTUnwrap(result, name)
                XCTAssertEqual(metrics[0], 320, accuracy: 1, name)
                XCTAssertLessThanOrEqual(metrics[1], metrics[0] + 1, name)
                XCTAssertGreaterThanOrEqual(metrics[2], 0, name)
                XCTAssertLessThanOrEqual(metrics[3], metrics[0], name)
                XCTAssertGreaterThanOrEqual(metrics[4], 44, name)
                if html.usesHomeChrome { XCTAssertEqual(metrics[5], 10, name) }
                if name == "Tidal Desk" {
                    let counts = try await view.evaluateJavaScript("""
                    [document.querySelector('#bookmarks').children.length,
                     document.querySelector('#recents').children.length,
                     document.querySelectorAll('[data-soulo-action]').length]
                    """) as? [Int]
                    XCTAssertEqual(counts, [5, 5, 4])
                    let focusOK = try await view.evaluateJavaScript("""
                    (() => {
                        const input = document.querySelector('#query');
                        input.focus();
                        const style = getComputedStyle(input);
                        const borderless = document.activeElement === input && style.outlineStyle === 'none';
                        document.body.dispatchEvent(new PointerEvent('pointerdown', {bubbles:true}));
                        return borderless && document.activeElement !== input;
                    })()
                    """) as? Bool
                    XCTAssertEqual(focusOK, true)
                    let shot = XCTAttachment(image: try await view.takeSnapshot(configuration: nil))
                    shot.name = name
                    shot.lifetime = .keepAlways
                    add(shot)
                }
                if name == "Window Seat" {
                    var decoded = false
                    for _ in 0..<30 {
                        decoded = (try? await view.evaluateJavaScript(
                            "document.querySelector('.portrait').naturalWidth > 0")) as? Bool == true
                        if decoded { break }
                        try await Task.sleep(for: .milliseconds(45))
                    }
                    XCTAssertTrue(decoded)
                    let shot = XCTAttachment(image: try await view.takeSnapshot(configuration: nil))
                    shot.name = "Window Seat"
                    shot.lifetime = .keepAlways
                    add(shot)
                }
                if name == "Daylight Clock" {
                    let clockOK = try await view.evaluateJavaScript("""
                    (() => {
                        const time = document.querySelector('#clock');
                        const before = time.textContent.trim().includes(':') &&
                            !document.querySelector('#search-panel').open && !document.querySelector('#tasks-panel').open;
                        document.querySelector('#open-search').click();
                        const search = document.querySelector('#search-panel');
                        if (!search.open) return false;
                        search.close();
                        document.querySelector('#open-tasks').click();
                        if (!document.querySelector('#tasks-panel').open) return false;
                        document.querySelector('#task').value = 'Read on a sunny afternoon';
                        document.querySelector('#task-form').requestSubmit();
                        const task = document.querySelector('#todo-list input');
                        task?.click();
                        const saved = JSON.parse(localStorage.getItem('daylight-clock.tasks.v1'));
                        return before && saved.length === 1 && saved[0].done;
                    })()
                    """) as? Bool
                    XCTAssertEqual(clockOK, true)
                    _ = try await view.evaluateJavaScript("""
                    document.querySelector('.item button')?.click();
                    document.querySelector('#tasks-panel').close();
                    document.activeElement?.blur();
                    """)
                    let shot = XCTAttachment(image: try await view.takeSnapshot(configuration: nil))
                    shot.name = "Daylight Clock"
                    shot.lifetime = .keepAlways
                    add(shot)
                }
                if html.usesStandardNewTab {
                    let rows = try await view.evaluateJavaScript("""
                    [document.querySelectorAll('#links a').length, document.querySelectorAll('#closed button').length,
                     document.querySelectorAll('#scopes button').length]
                    """) as? [Int]
                    XCTAssertEqual(rows, [8, 1, 1])
                    var symbolsLoaded = false
                    for _ in 0..<40 {
                        symbolsLoaded = (try? await view.evaluateJavaScript("""
                        ['header img', 'form img', '#empty img'].every(selector => {
                            const image = document.querySelector(selector);
                            return image?.complete && image.naturalWidth > 0;
                        })
                        """)) as? Bool == true
                        if symbolsLoaded { break }
                        try await Task.sleep(for: .milliseconds(40))
                    }
                    XCTAssertTrue(symbolsLoaded, "The HTML icons must pixel-render through the bundled asset scheme.")
                }
            }
        }
    }
    @MainActor
    func testNamedCopiesPersistIndependently() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = CustomizationLibrary(root: directory)
        let first = Data("<h1>First</h1>".utf8)
        let second = Data("<h1>Second</h1>".utf8)
        try library.saveCopy(first, name: "Morning", for: .home)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 40)).image { renderer in
            UIColor.blue.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 24, height: 40))
        }
        try library.saveCopy(second, name: "Evening", for: .home, thumbnail: image.jpegData(compressionQuality: 0.8))
        XCTAssertThrowsError(try library.saveCopy(first, name: "Platform", for: .platform))

        let reopened = CustomizationLibrary(root: directory)
        XCTAssertEqual(reopened.savedCopies.map(\.name), ["Evening", "Morning"])
        XCTAssertEqual(try reopened.savedCopies.map { try reopened.content(for: $0) }, [second, first])
        XCTAssertNotNil(reopened.thumbnail(for: try XCTUnwrap(reopened.savedCopies.first)))
        XCTAssertNil(reopened.thumbnail(for: try XCTUnwrap(reopened.savedCopies.last)))
        try reopened.deleteCopy(XCTUnwrap(reopened.savedCopies.first))
        XCTAssertEqual(CustomizationLibrary(root: directory).savedCopies.map(\.name), ["Morning"])
    }

    @MainActor
    func testApplyingClearsStaleDraftAndPreferredEditorSourceReturnsAppliedContent() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = CustomizationLibrary(root: directory)
        let staleDraft = "<!doctype html><html><body><h1>Stale Draft</h1></body></html>"
        try library.saveDraft(Data(staleDraft.utf8), for: .home)
        XCTAssertEqual(library.preferredEditorSource(for: .home), staleDraft)

        let appliedHTML = "<!doctype html><html><body><h1>My Applied Home</h1></body></html>"
        try library.apply(try CustomizationLanding.parse(appliedHTML, module: .home), for: .home)
        XCTAssertFalse(library.drafts.contains(.home))
        XCTAssertEqual(library.preferredEditorSource(for: .home), appliedHTML)

        // Saving a brand-new draft after apply should become preferred again
        let newerDraft = "<!doctype html><html><body><h1>Newer Draft</h1></body></html>"
        Thread.sleep(forTimeInterval: 0.05)
        try library.saveDraft(Data(newerDraft.utf8), for: .home)
        XCTAssertEqual(library.preferredEditorSource(for: .home), newerDraft)
    }

    func testLandingExamplesResolveOnlySupportedNativeActionsAndWebLinks() throws {
        let home = try CustomizationLanding.parse(CustomizationExamples.source(for: .home), module: .home)
        let html = try XCTUnwrap(home.html)
        XCTAssertTrue(html.usesHomeChrome)
        XCTAssertTrue(html.disablesZoom)
        XCTAssertTrue(html.document.contains("maximum-scale=1, user-scalable=no"))
        let live = html.document(hostsNativeSearch: true)
        XCTAssertTrue(live.contains("[data-soulo-surface=\"search\"]"))
        XCTAssertTrue(live.contains("[data-soulo-surface=\"title\"]"))
        XCTAssertTrue(html.document.contains("Content-Security-Policy"))
        XCTAssertTrue(CustomizationHTML.homeActions.contains(.wallpaper))
        XCTAssertTrue(CustomizationHTML.homeActions.contains(.refreshWallpaper))
        XCTAssertTrue(CustomizationHTML.homeActions.contains(.privateBrowsing))
        XCTAssertTrue(CustomizationHTML.homeActions.contains(.restoreTab))
        XCTAssertEqual(html.source.components(separatedBy: "button data-soulo-action=").count - 1, 5)
        XCTAssertTrue(html.source.contains("id=\"cfg-modal\""))
        XCTAssertTrue(html.source.contains("Soulo.setState"))
        XCTAssertTrue(html.source.contains("Soulo.setChrome"))
        XCTAssertTrue(html.source.contains("icon-grid"))
        XCTAssertFalse(html.source.contains("id=\"top-menu\""))
        XCTAssertFalse(html.source.contains("base64,"))
        XCTAssertThrowsError(try CustomizationLanding.parse("<iframe src='https://example.com'></iframe>", module: .home))
        let newTab = try CustomizationLanding.parse(CustomizationExamples.source(for: .newTab), module: .newTab)
        let newTabHTML = try XCTUnwrap(newTab.html)
        XCTAssertTrue(newTabHTML.usesWallpaper)
        XCTAssertFalse(newTabHTML.disablesZoom)
        XCTAssertFalse(newTabHTML.usesHomeChrome)
        XCTAssertTrue(newTabHTML.source.contains("Soulo.search("))
        XCTAssertTrue(CustomizationHTML.actions(for: .newTab).contains(.bookmarks))
        XCTAssertNotNil(CustomizationHTMLAssets.imageData(for: try XCTUnwrap(URL(string: "soulo-asset://symbol/globe.desk"))))
        XCTAssertNotNil(CustomizationHTMLAssets.imageData(for: try XCTUnwrap(URL(string: "soulo-asset://image/IllustrationAbout"))))
        XCTAssertNil(CustomizationHTMLAssets.imageData(for: try XCTUnwrap(URL(string: "soulo-asset://image/Info.plist"))))
    }

    @MainActor
    func testShortcutGridSupportsSixteenTargetsAndPreservesCardLimits() throws {
        typealias Widget = SouloCustomWidgetConfiguration
        var grid = try CustomizationInput.decode(Widget.self, from: CustomizationExamples.WidgetPreset.grid.source, module: .widget)
        XCTAssertNil(grid.invalidField)
        XCTAssertEqual(grid.widgetURL.flatMap(SouloURLRoute.parse), .playLast)
        XCTAssertTrue(CustomizationHTML.actions(for: .home).contains(.playLast))
        XCTAssertTrue(CustomizationHTML.actions(for: .newTab).contains(.playLast))
        let shortcuts = try XCTUnwrap(grid.shortcuts)
        XCTAssertEqual(shortcuts[1].link.flatMap(SouloURLRoute.parse), .playbackHistory)
        XCTAssertEqual(shortcuts[2].link.flatMap(SouloURLRoute.parse), .platformSearch("baidu", nil))
        XCTAssertEqual(shortcuts[3].link.flatMap(SouloURLRoute.parse), .platformSearch("wechat", nil))
        grid.shortcuts = shortcuts + shortcuts
        XCTAssertNil(grid.invalidField)
        XCTAssertEqual(try JSONDecoder().decode(Widget.self, from: XCTUnwrap(grid.editorData)), grid)
        for size in [CGSize(width: 130, height: 130), CGSize(width: 292, height: 130), CGSize(width: 292, height: 292)] {
            let content = SouloCustomWidgetContent(configuration: grid, isWide: size.width > 200, isLarge: size.height > 200)
                .frame(width: size.width, height: size.height)
            XCTAssertNotNil(ImageRenderer(content: content).uiImage)
        }
        grid.shortcuts?.append(shortcuts[0])
        XCTAssertEqual(grid.invalidField, "shortcuts")
        grid.shortcuts = []
        XCTAssertEqual(grid.invalidField, "shortcuts")
        grid.shortcuts = shortcuts
        grid.tapURL = "https://example.org"
        XCTAssertEqual(grid.invalidField, "tapURL")
        grid.tapURL = nil
        grid.layout = nil
        XCTAssertEqual(grid.invalidField, "shortcuts")
        grid.shortcuts = Array(shortcuts.prefix(3))
        XCTAssertNil(grid.invalidField)
        grid.shortcuts?[0].platform = "wechat"
        XCTAssertEqual(grid.invalidField, "shortcuts")
        grid.shortcuts = [.init(title: "Site", url: "https://example.org", platform: "baidu")]
        XCTAssertEqual(grid.invalidField, "shortcuts")
        grid.shortcuts = [.init(title: "Search", platform: "baidu&x=q")]
        XCTAssertEqual(grid.invalidField, "shortcuts")
    }

    func testWidgetExampleRoutesToIntegratedSouloAction() throws {
        let widget = try CustomizationInput.decode(SouloCustomWidgetConfiguration.self,
            from: CustomizationExamples.source(for: .widget), module: .widget)
        XCTAssertNil(widget.invalidField)
        XCTAssertEqual(widget.palette, .wallpaper)
        XCTAssertEqual(widget.destination.url.flatMap(SouloURLRoute.parse), .search(nil))
        XCTAssertEqual(widget.shortcuts?.last?.link.flatMap(SouloURLRoute.parse), .widget(.newTab))

        let quote = try CustomizationInput.decode(SouloCustomWidgetConfiguration.self,
            from: CustomizationExamples.WidgetPreset.quote.source, module: .widget)
        XCTAssertNil(quote.invalidField)
        XCTAssertEqual(try quote.feed?.value(from: Data(#"[{"q":"A fresh start."}]"#.utf8)), "A fresh start.")
        XCTAssertEqual(quote.feed?.refreshInterval, 86_400)
        XCTAssertThrowsError(try XCTUnwrap(quote.feed).value(from: Data(#"[{"a":"missing value"}]"#.utf8)))

        let weather = try CustomizationInput.decode(SouloCustomWidgetConfiguration.self,
            from: CustomizationExamples.WidgetPreset.weather.source, module: .widget)
        XCTAssertNil(weather.invalidField)
        XCTAssertEqual(try weather.feed?.value(from: Data(#"{"properties":{"periods":[{"temperature":68}]}}"#.utf8)), "68 °F")
    }

    func testSearchTemplateNormalizesPlaceholderAndPreservesPercentEncoding() throws {
        let platform = try CustomizationPlatform.parse(#"{"name":"My Platform","url":"https://example.com/news%20feed?q=s%&lang=en"}"#)
        XCTAssertEqual(platform.document.groups.first?.platforms.first?.url, "https://example.com/news%20feed?q=%@&lang=en")
        let batch = try CustomizationPlatform.parse(CustomizationExamples.source(for: .platform))
        XCTAssertEqual(batch.document.groups.compactMap(\.name), ["Search", "Reference"])
        XCTAssertFalse(batch.needsDestination)
        XCTAssertThrowsError(try CustomizationPlatform.parse(#"{"name":"Bad Host","url":"https://s%.example.com/"}"#))
    }

    func testExtensionExampleWritesNativeManifestWithoutFileCollisions() throws {
        let source = CustomizationExamples.source(for: .webExtension)
        let example = try CustomizationExtensionPackage.parse(source)
        XCTAssertEqual(example.name, "Soulo Page Note")
        XCTAssertNotNil(example.summary)
        XCTAssertNotNil(example.icon)
        XCTAssertEqual(example.permissions, ["activeTab"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try example.write(to: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("popup.js").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("icons/page-note.png").path))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: example.manifest) as? [String: Any])
        XCTAssertEqual(manifest["manifest_version"] as? Int, 3)
        for invalidPath in ["../popup.js", "/popup.js", "manifest.json", "popup.html/popup.js"] {
            XCTAssertThrowsError(try CustomizationExtensionPackage.parse(
                source.replacingOccurrences(of: "\"popup.js\":", with: "\"\(invalidPath)\":")))
        }
    }

    func testHTMLFetchServiceAllowsPublicWeatherAPIsAndBlocksSSRFOrExfiltration() {
        let weatherURL = "https://api.open-meteo.com/v1/forecast?latitude=30.5728&longitude=104.0668&current=temperature_2m,weather_code"
        let geocodeURL = "https://api.bigdatacloud.net/data/reverse-geocode-client?latitude=30.5728&longitude=104.0668&localityLanguage=zh"
        XCTAssertNotNil(CustomizationHTMLFetchService.validateURL(weatherURL))
        XCTAssertNotNil(CustomizationHTMLFetchService.validateURL(geocodeURL))

        // Block non-HTTPS, private IPs, loopback, local domains, non-443 ports
        for blocked in [
            "http://api.open-meteo.com/v1/forecast",
            "https://localhost/api",
            "https://127.0.0.1/secret",
            "https://192.168.1.1/admin",
            "https://10.0.0.5/internal",
            "https://169.254.169.254/latest/meta-data",
            "https://[::1]/local",
            "https://api.open-meteo.com:8443/v1/forecast",
            "https://user:pass@api.open-meteo.com/v1/forecast"
        ] {
            XCTAssertNil(CustomizationHTMLFetchService.validateURL(blocked), blocked)
        }

        // When page read local bookmarks/recentSearches, allow clean public HTTPS APIs while blocking private-data leaks in URL or body.
        let privateData = CustomizationHTMLData(
            bookmarks: [.init(title: "Secret Docs", url: "https://private.corp.example/secret")],
            recentSearches: ["my secret query"]
        )
        XCTAssertNotNil(CustomizationHTMLFetchService.validateURL(weatherURL, dataAccessed: true, privateData: privateData))
        XCTAssertNotNil(CustomizationHTMLFetchService.validateURL(geocodeURL, dataAccessed: true, privateData: privateData))
        XCTAssertNotNil(CustomizationHTMLFetchService.validateURL("https://api.github.com/zen", dataAccessed: true, privateData: privateData))
        XCTAssertNil(CustomizationHTMLFetchService.validateURL(weatherURL + "&q=my%20secret%20query", dataAccessed: true, privateData: privateData))
        XCTAssertNil(CustomizationHTMLFetchService.validateURL(weatherURL + "&ref=private.corp.example", dataAccessed: true, privateData: privateData))
        XCTAssertNil(CustomizationHTMLFetchService.validateURL("https://api.example.com/post", dataAccessed: true, privateData: privateData, body: #"{"q":"my secret query"}"#))

        // Verify meta markers with extra attributes (e.g., Doubao exported HTML) and stylesheet links parse cleanly
        let doubaoSnippet = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="soulo-home" content="wallpaper-and-search" data-inspector-id="html:1"><link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter"></head>
        <body><div id="temp">--°</div></body></html>
        """
        let parsed = try? CustomizationLanding.parse(doubaoSnippet, module: .home)
        XCTAssertEqual(parsed?.html?.usesHomeChrome, true)
        XCTAssertEqual(parsed?.html?.usesWallpaper, true)
    }

    @MainActor
    func testPersistentHTMLStorageSurvivesReopen() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = CustomizationLibrary(root: directory)
        library.saveHTMLStorage(["__soulo_state__": #"{"showTopMenu":false}"#, "theme": "sunset"], for: .home)
        let reopened = CustomizationLibrary(root: directory)
        XCTAssertEqual(reopened.htmlStorage(for: .home), ["__soulo_state__": #"{"showTopMenu":false}"#, "theme": "sunset"])
    }
}
