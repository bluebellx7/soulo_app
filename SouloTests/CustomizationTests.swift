import XCTest
import WebKit
import SwiftUI
@testable import Soulo

final class CustomizationTests: XCTestCase {
    #if targetEnvironment(simulator)
    @MainActor func testOrbitHomeTemplate() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("examples/home/orbit.html"), encoding: .utf8)
        XCTAssertLessThan(source.utf8.count, 64 * 1024)
        let html = try CustomizationHTML.parse(source)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let fixture = """
        window.failures = [];
        addEventListener('error', e => { if(e.message) window.failures.push(e.message) });
        const db = new Map();
        Object.defineProperty(window,'localStorage',{configurable:true,value:{
          getItem:key=>db.get(key)??null,setItem:(k,v)=>db.set(k,v)
        }});
        const events = window.orbitEvents = [];
        const context = {
          actions:['quickLinks','tabs','platforms','settings','extensions','wallpaper'],
          searchControls:{
            scopeID:'region:china',scopes:[{id:'region:china',title:'中国'},{id:'region:international',title:'国际'}],
            platforms:[],labels:{platforms:'搜索平台',private:'隐私',scan:'扫码',manage:'平台管理',settings:'设置'}
          },
          quickLinks:[{title:'Test',url:'https://example.org'},{title:'Invalid',url:'javascript:alert(1)'}]
        };
        window.Soulo={getContext:()=>context,icon:()=>'',perform:id=>events.push(id),
          selectSearchScope:id=>events.push(id),search:q=>events.push('query:'+q),voiceSearch:()=>events.push('voice')};
        // This WKWebView is intentionally offscreen. Exercise the template's foreground updates.
        Object.defineProperty(document,'hidden',{configurable:true,value:false});
        window.fetch=async url=>({
          ok:true,
          text:async()=>url.includes('weibotop')
            ? 'self.__next_f.push('+JSON.stringify([1,'4:'+JSON.stringify({id:'current-hotlist',
                time:new Date().toISOString(),data:[{name:"Weibo A",hotindex:38124}]
              })])+')</script>'
            : 's-data:'+JSON.stringify({data:{cards:[{content:[{word:'Baidu A'}]}]}})+'-->',
          json:async()=>url.includes('position')?{code:'TestCity'}:url.includes('iesdouyin')
            ? {active_time:new Date(Date.now()+28800000).toISOString().slice(0,19),
               word_list:[{word:'Douyin '+ ++window.sample,hot_value:31000}]}
            : {station:{city:'成都'},weather:{temperature:0},publish_time:new Date(Date.now()+28800000).toISOString().slice(0,16)}
        });
        window.sample=0;
        """
        config.userContentController.addUserScript(WKUserScript(source: fixture, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.addUserScript(WKUserScript(source: CustomizationHTMLSearch.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        defer { view.stopLoading() }
        let document = html.document.replacingOccurrences(of: "img-src https:", with: "img-src")
        view.loadHTMLString(document, baseURL: nil)
        for _ in 0..<80 {
            if (try? await view.evaluateJavaScript("!!document.querySelector('#grid .slot')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let dataChecks = try await view.callAsyncJavaScript("""
          const get = id => document.getElementById(id);
          const results = [get('rail').hidden, get('hotItems').textContent.includes('Baidu A')];
          get('toggle').click();
          results.push(!get('rail').hidden && get('toggle').getAttribute('aria-expanded') === 'true');
          results.push(get('rail').clientWidth <= 52);
          get('groups').children[1].click();
          results.push(!get('rail').hidden);
          get('groups').children[0].click();
          get('fold').click();
          results.push(get('rail').hidden);
          const settle = () => new Promise(resolve => setTimeout(resolve, 0));
          for (const [index, word] of [[1,'Weibo A'], [2,'Douyin 1'], [3,'Douyin 2'], [1,'Weibo A']]) {
            get('hotNav').children[index]?.click();
            await settle();
            results.push(get('hotItems').textContent.includes(word));
          }
          const node = get('grid').firstElementChild;
          document.dispatchEvent(new Event('soulo:contextchange'));
          results.push(get('grid').firstElementChild===node);
          node.click();
          Array.from(get('panel').querySelectorAll('button')).find(b=>b.textContent==='按网络查天气')?.click();
          await settle();
          results.push(get('temp').textContent==='0°' && get('station').textContent==='成都');
          get('close').click();
          return results;
        """, arguments: [:], in: nil, contentWorld: .page) as? [Bool]
        XCTAssertEqual(dataChecks, Array(repeating: true, count: 12))
        let result = try await view.evaluateJavaScript("""
        (() => {
          const get = id => document.getElementById(id);
          if (!get('clock').textContent || !get('grid').querySelector('a[href="https://example.org/"]')
              || get('grid').querySelector('a[href^="javascript:"]')) return false;
          if(document.querySelector('a[href*="itab.link"],.profile') || get('tabs').hidden) return false;
          get('tabs').click();
          get('engines').click();
          const panel=get('soulo-inline-search');
          if(!panel||panel.hidden||orbitEvents.length!==1)return false;
          panel.querySelectorAll('.sl-scope')[1].click();
          get('engines').click();
          panel.lastElementChild.click();
          get('voice').click();
          get('query').value='  Soulo  ';
          get('query').form.requestSubmit();
          for(const id of ['platforms','quickLinks','extensions','settings']){
            get('prefs').click();
            get('panel').querySelector('[data-soulo-action="'+id+'"]').click();
            if(get('sheet').open)return false;
          }
          const site=get('grid').querySelector('[data-id="l0"]');
          site.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true}));
          if(!get('quick').open || !get('quick').textContent.includes('编辑图标'))return false;
          get('quick').querySelector('button').click();
          if(get('quick').open||!get('sheet').open||!get('panel').querySelector('input[type=url]'))return false;
          get('close').click();
          get('grid').querySelector('[data-id="wallpaper"]').click();
          if(get('art').dataset.skin!=='wall')return false;
          get('grid').querySelector('[data-id="memo"]').click();
          get('panel').querySelector('textarea').value='Test note';
          get('panel').querySelector('.ok').click();
          if(get('excerpt').textContent!=='Test note')return false;
          get('simple').click();
          if(get('grid').clientWidth)return false;
          get('simple').click();
          get('groups').children[1].click();
          get('grid').querySelector('[data-id="add"]').click();
          get('panel').querySelector('button').click();
          get('panel').querySelector('[type=url]').value='example.com';
          get('panel').querySelector('.ok').click();
          return !!get('grid').querySelector('a[href="https://example.com/"]') &&
            document.documentElement.scrollWidth <= innerWidth && !window.failures.length;
        })()
        """) as? Bool
        XCTAssertEqual(result, true)
        let actions = try await view.evaluateJavaScript("window.orbitEvents") as? [String]
        XCTAssertEqual(actions, ["tabs", "region:international", "platforms", "voice", "query:Soulo",
                                 "platforms", "quickLinks", "extensions", "settings", "wallpaper"])
    }
    #endif

    @MainActor func testQuickLinkContextExcludesOrdinaryBookmarksAndUsesManagedOrder() throws {
        let store = try LibraryStore(inMemory: true)
        let context = store.mainContext
        _ = try BookmarkService.create(title: "Keep", address: "ordinary.example", folderID: nil, favorite: false, context: context)
        let request = BookmarkService.quickLinkRequest()
        XCTAssertTrue(CustomizationHTMLData.links(from: try context.fetch(request)).isEmpty)
        let a = try BookmarkService.create(title: "A", address: "a.example", folderID: nil, favorite: true, context: context)
        let b = try BookmarkService.create(title: "B", address: "b.example", folderID: nil, favorite: true, context: context)
        try BookmarkService.reorderQuickLinks([b.id, a.id], context: context)
        XCTAssertEqual(CustomizationHTMLData.links(from: try context.fetch(request)).map(\.title), ["B", "A"])
        for module in [CustomizationModule.home, .newTab] {
            for action in [HomeToolbarAction.quickLinks, .translationPreferences, .backupList, .backups] {
                XCTAssertTrue(CustomizationLanding.allowedActions.contains(action))
                XCTAssertTrue(CustomizationHTML.actions(for: module).contains(action))
                XCTAssertTrue(CustomizationExamples.prompt(for: module).contains(action.rawValue))
            }
        }
    }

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

    @MainActor func testTemplateStateIsScopedBySourceAndModule() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = CustomizationExamples.source(for: .home)
        XCTAssertTrue(source.contains("function createShortcutGrid("))
        XCTAssertTrue(source.contains("setTemplateState"))
        XCTAssertFalse(source.contains("soulo-custom://action/quickLinks"))
        let html = try CustomizationHTML.parse(source)
        let other = try CustomizationHTML.parse(source + "<!-- other -->")
        let json = #"{"custom":[{"title":"Local","url":"https://example.org"}],"order":[]}"#
        let library = CustomizationLibrary(root: root)
        try library.saveTemplateState(json, for: html, module: .home)
        XCTAssertTrue(library.htmlStorage(for: .home).isEmpty)
        let reopened = CustomizationLibrary(root: root)
        XCTAssertNil(reopened.templateState(for: other, module: .home))
        XCTAssertNil(reopened.templateState(for: html, module: .newTab))
        XCTAssertThrowsError(try reopened.saveTemplateState("{", for: html, module: .home))
        XCTAssertThrowsError(try reopened.saveTemplateState(String(repeating: " ", count: 131073), for: html, module: .home))
        XCTAssertEqual(reopened.templateState(for: html, module: .home), json)
        XCTAssertEqual(CustomizationExamples.upgradingLegacyHome(source), source)
    }

    @MainActor
    private func checkQuickLinkPicker(_ web: WKWebView) async throws {
        let result = try await web.evaluateJavaScript("""
        (() => {
          const requests = [];
          const record = e => requests.push(JSON.parse(e.detail));
          document.addEventListener('soulo:request', record);
          const add = () => document.querySelector('.link-add').click();
          const picker = () => document.querySelector('.link-picker[open]');
          const before = JSON.stringify(Soulo.getTemplateState?.() || Soulo.getState());
          try {
            add();
            const box = picker().getBoundingClientRect();
            if (box.left < 0 || box.right > innerWidth || box.top < 0 || box.bottom > innerHeight) return 'layout';
            if (document.querySelector('.link-editor') || !picker().querySelector('.link-local')) return 'editor';
            picker().dispatchEvent(new Event('cancel', {cancelable:true}));
            if (picker() || requests.length) return 'cancel';
            add();
            const native = picker().querySelector('.link-native');
            native.click();
            native.click();
            if (picker() || document.querySelector('.link-editor')) return 'not closed';
            if (before !== JSON.stringify(Soulo.getTemplateState?.() || Soulo.getState())) return 'state changed';
            return JSON.stringify(requests);
          } finally { document.removeEventListener('soulo:request', record); }
        })()
        """) as? String
        XCTAssertEqual(result, #"[["perform","quickLinks"]]"#)
    }

    @MainActor func testTemplateGridRestoresPreviousHomeEditorDataAndKeepsBookmarksReadOnly() async throws {
        let html = try CustomizationHTML.parse(CustomizationExamples.source(for: .home))
        let id = UUID()
        let data = CustomizationHTMLData(bookmarks: [
            .init(title: "Pinned", url: "https://example.com", id: id, isFavorite: true)
        ])
        let old = """
        {"custom":[{"id":"local","title":"Local","url":"https://example.org","local":true}],
         "order":["local","\(id.uuidString)"]}
        """
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(CustomizationHTMLAssets(), forURLScheme: CustomizationHTMLAssets.scheme)
        for script in CustomizationHTMLBridge.scripts(for: .home, observeSurfaces: false, data: data,
                                                       initialStorage: [:], templateState: old) {
            config.userContentController.addUserScript(script)
        }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 780), configuration: config)
        view.loadHTMLString(html.document, baseURL: nil)
        let labels = "Array.from(document.querySelectorAll('#bookmarks-list a'), el => el.getAttribute('aria-label'))"
        var names = [String]()
        for _ in 0..<80 {
            names = (try? await view.evaluateJavaScript(labels) as? [String]) ?? []
            if names.count == 2 { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(names, ["Local", "Pinned"])
        try await checkQuickLinkPicker(view)
        let result = try await view.evaluateJavaScript("""
        (() => {
          const grid = document.getElementById('bookmarks-list');
          const inline = () => grid === document.getElementById('bookmarks-list') &&
            grid.parentElement.querySelector('.link-tools') && grid.getClientRects().length &&
            !document.querySelector('.cfg-backdrop:not(.hidden), [role="dialog"]:not(.hidden)');
          cfg.showFavorites = false;
          renderLists();
          if (grid.getClientRects().length) return false;
          document.dispatchEvent(new Event('soulo:home-layout'));
          document.querySelector('[data-soulo-link-manager]').click();
          document.dispatchEvent(new Event('soulo:contextchange'));
          if (!inline() || grid.querySelector('a')) return false;
          document.querySelectorAll('#bookmarks-list button')[1].click();
          if (!inline() || document.querySelector('.link-remove') || !document.querySelector('#favorites-panel .link-editor input').readOnly) return false;
          document.querySelector('.link-actions button').click();
          if (Soulo.getTemplateState().order[0] !== '\(id.uuidString)' ||
              JSON.stringify(Soulo.getTemplateState()).includes('example.com')) return false;
          document.querySelector('#bookmarks-list .link-add').click();
          document.querySelector('.link-picker[open] .link-local').click();
          const fields = document.querySelectorAll('body > dialog.link-editor[open] input');
          document.documentElement.classList.add('soulo-hide-toolbar');
          if (getComputedStyle(fields[0]).visibility !== 'visible' || document.activeElement !== fields[0]) return false;
          document.documentElement.classList.remove('soulo-hide-toolbar');
          for (const url of ['javascript:alert(1)', 'https://user:password@example.org', 'example.org/']) {
            fields[1].value = url;
            document.querySelector('dialog.link-editor[open] .cfg-done').click();
            if (!document.querySelector('.link-alert')?.textContent) return false;
          }
          document.querySelector('.link-cancel').click();
          document.querySelector('#bookmarks-list [data-local]').click();
          document.querySelector('#favorites-panel .link-editor input').value = 'Edited';
          document.querySelector('#favorites-panel .link-editor .cfg-done').click();
          if (!inline() || grid.inert) return false;
          document.querySelector('.link-tools .cfg-done').click();
          if (cfg.showFavorites || grid.getClientRects().length) return false;
          cfg.showFavorites = true;
          renderLists();
          document.dispatchEvent(new Event('soulo:manage-links'));
          if (!inline()) return false;
          document.querySelector('.link-tools .cfg-done').click();
          document.dispatchEvent(new CustomEvent('soulo:internal-data',{detail:'{"bookmarks":[]}'}));
          return Soulo.getTemplateState().custom.length === 1 && !Soulo.getState();
        })()
        """) as? Bool
        XCTAssertEqual(result, true)
        let remaining = try await view.evaluateJavaScript(labels) as? [String]
        XCTAssertEqual(remaining, ["Edited"])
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

    /// Wallpapers belong to the test host. No photo or preview state is installed with the template.
    @MainActor
    private func setCoverWallpaper(_ key: String, on view: WKWebView) async throws {
        guard let path = ProcessInfo.processInfo.environment[key] else { return }
        let file = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let mime = file.pathExtension == "svg" ? "image/svg+xml" : "image/jpeg"
        _ = try await view.callAsyncJavaScript("""
            const image = new Image();
            image.src = 'data:' + mime + ';base64,' + data;
            await image.decode();
            document.documentElement.style.setProperty('background', 'url(' + image.src + ') center/cover fixed', 'important');
            """, arguments: ["mime": mime, "data": data.base64EncodedString()], in: nil, contentWorld: .page)
    }

    @MainActor
    func testSouloHomeWorksWithLegacyStorageAndAfterUpgrade() async throws {
        guard let root = ProcessInfo.processInfo.environment["SOULO_CATALOG_FIXTURES"] else {
            throw XCTSkip("Requires the local catalog fixtures")
        }
        let path = URL(fileURLWithPath: root).appendingPathComponent("home/soulo.html")
        let html = try CustomizationHTML.parse(String(contentsOf: path, encoding: .utf8))
        XCTAssertTrue(html.isBuiltInHomeTemplate)
        XCTAssertTrue(html.usesInlineSearchControls)
        // Simulate 1.2.37 ignoring the newer native chrome marker.
        let legacy = try CustomizationHTML.parse(html.source.replacingOccurrences(
            of: "wallpaper-and-search-v2", with: "template-search"))
        XCTAssertTrue(legacy.usesInlineSearchControls)
        XCTAssertTrue(legacy.usesWallpaper)
        XCTAssertEqual(CustomizationExamples.upgradingLegacyHome(html.source), html.source)
        var data = CustomizationHTMLData(bookmarks: [.init(title: "Other", url: "https://other.example/")],
            quickLinks: [.init(title: "设计", url: "https://design.example/", favicon: "soulo-asset://symbol/paintbrush.fill"),
                         .init(title: "阅读", url: "https://read.example/", favicon: "soulo-asset://symbol/book.fill"),
                         .init(title: "地图", url: "https://maps.example/", favicon: "soulo-asset://symbol/map.fill"),
                         .init(title: "照片", url: "https://photo.example/", favicon: "soulo-asset://symbol/photo"),
                         .init(title: "旅行", url: "https://trip.example/", favicon: "soulo-asset://symbol/airplane")],
            recentSearches: ["History"])
        data.searchControls = CustomizationHTMLSearch.controls(for: .region(.international), isPrivate: false)
        let key = "com.dkluge.soulo.classic.links.v1"
        let previous = #"{"showRecent":true,"another":"untouched"}"#
        func open(_ storage: [String:String], _ state: String? = nil) async throws -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.setURLSchemeHandler(CustomizationHTMLAssets(), forURLScheme: CustomizationHTMLAssets.scheme)
            // Omitting templateState exposes only the older per-module storage API.
            let scripts = CustomizationHTMLBridge.scripts(for: .home, observeSurfaces: state != nil, data: data,
                                                         initialStorage: storage, templateState: state)
            for script in scripts { config.userContentController.addUserScript(script) }
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 540), configuration: config)
            let backdrop = """
            <style>html.soulo-wallpaper {
              background: radial-gradient(ellipse at 8% 46%, #789aa5, transparent 66%),
                          radial-gradient(ellipse at 95% 85%, #b18158, transparent 54%),
                          linear-gradient(155deg,#182537,#203744 60%,#20212b) !important;
            }
            @media(prefers-color-scheme:light) {
              html.soulo-wallpaper {
                background:radial-gradient(ellipse at 88% 24%, #faf4d8, transparent 55%),
                           radial-gradient(ellipse at 12% 83%, #f3c9b2, transparent 62%),
                           linear-gradient(150deg,#9fcbd5,#e2e7e6 60%,#b3cad8) !important;
              }
            }</style>
            """
            let page = state == nil ? legacy : html
            view.loadHTMLString(page.document.replacingOccurrences(of: "</head>", with: backdrop + "</head>"), baseURL: nil)
            for _ in 0..<80 {
                if (try? await view.evaluateJavaScript("!!document.querySelector('[data-soulo-link-manager]')") as? Bool) == true { return view }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTFail("Missing Soulo grid")
            return view
        }
        // An update to the original listing must preserve v1 layout choices.
        let v1 = #"{"showTopTabs":false,"showTopMenu":true,"showFavorites":false,"showRecent":true,"bottomMenu":["files","settings"]}"#
        let existing = try await open(["__soulo_state__":v1])
        let inherited = try await existing.evaluateJavaScript("""
        !document.getElementById('favorites-panel').getClientRects().length &&
        document.querySelector('.recent-chip').textContent.includes('History') &&
        [...document.querySelectorAll('#bottom-menu button')].map(b=>b.dataset.souloAction).join() === 'files,settings'
        """) as? Bool
        XCTAssertEqual(inherited, true)
        let initial = ["__soulo_state__":previous]
        let web = try await open(initial)
        try await checkQuickLinkPicker(web)
        let correct = try await web.evaluateJavaScript("""
            !Soulo.getTemplateState && !!document.querySelector('#legacy-links') &&
            !!document.querySelector('form[data-soulo-search-controls] input[type=search]:not([readonly])') &&
            !!document.querySelector('#soulo-inline-search') &&
            document.querySelectorAll('a.fav-tile').length === 5 &&
            !document.getElementById('recent-panel').getClientRects().length &&
            document.documentElement.scrollWidth <= 320
            """) as? Bool
        XCTAssertEqual(correct, true)
        web.frame.size = CGSize(width: 402, height: 760)
        try await setCoverWallpaper("SOULO_CATALOG_SOULO_WALLPAPER", on: web)
        try await Task.sleep(for: .milliseconds(300))
        let shot = XCTAttachment(image: try await web.takeSnapshot(configuration: nil))
        shot.name = "home/soulo.html"
        shot.lifetime = .keepAlways
        add(shot)
        let added = try await web.evaluateJavaScript("""
        (() => {
          document.querySelector('.link-add').click();
          document.querySelector('.link-picker[open] .link-local').click();
          const [title, url] = document.querySelectorAll('body > dialog.link-editor[open] input');
          document.documentElement.classList.add('soulo-hide-toolbar');
          if (getComputedStyle(title).visibility !== 'visible' || document.activeElement !== title) return false;
          document.documentElement.classList.remove('soulo-hide-toolbar');
          title.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter', isComposing:true}));
          if (document.activeElement !== title) return false;
          title.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter'}));
          if (document.activeElement !== url) return false;
          title.value = '我的网站';
          const save = document.querySelector('.link-editor .cfg-done');
          for (const address of ['javascript:alert(1)', 'https://name:password@example.org', 'design.example']) {
            url.value = address;
            save.click();
            if (!save.isConnected) return false;
          }
          url.value = 'example.org';
          save.click();
          document.dispatchEvent(new Event('soulo:home-layout'));
          document.querySelector('#opt-recent').click();
          document.querySelector('#close-cfg').click();
          return document.querySelector('[data-local]').href === 'https://example.org/' &&
            document.querySelector('.recent-chip').textContent.includes('History');
        })()
        """) as? Bool
        XCTAssertEqual(added, true)
        let stored = try await web.evaluateJavaScript("""
        Object.fromEntries(Array.from({length:localStorage.length}, (_,i) => {
          const k = localStorage.key(i); return [k,localStorage.getItem(k)];
        }))
        """) as? [String:String]
        let snapshot = try XCTUnwrap(stored)
        XCTAssertEqual(snapshot["__soulo_state__"], previous)
        XCTAssertFalse(try XCTUnwrap(snapshot[key]).contains("design.example"))
        let reopened = try await open(snapshot)
        let restored = try await reopened.evaluateJavaScript("""
        document.querySelector('[data-local]').href === 'https://example.org/' &&
        document.querySelector('.recent-chip').textContent.includes('History')
        """) as? Bool
        XCTAssertEqual(restored, true)
        let refreshed = try await reopened.evaluateJavaScript("""
        (() => {
          const update = quickLinks => {
            const bookmarks = [{title:'Other', url:'https://other.example/'}];
            document.dispatchEvent(new CustomEvent('soulo:internal-data', {detail:JSON.stringify({bookmarks, quickLinks})}));
            return [...document.querySelectorAll('#legacy-links a.fav-tile')].map(a => a.getAttribute('aria-label'));
          };
          const before = localStorage.getItem('\(key)');
          const added = update([{title:'Native', url:'https://native.example/'}]);
          const cleared = update([]);
          return added.includes('Native') && added.includes('我的网站') &&
            cleared.length === 1 && cleared[0] === '我的网站' && localStorage.getItem('\(key)') === before;
        })()
        """) as? Bool
        XCTAssertEqual(refreshed, true)
        let modern = try await open(snapshot, "null")
        let nativeSearch = try await modern.evaluateJavaScript("""
        document.querySelector('#query').readOnly && document.querySelector('#query').inputMode === 'none' &&
        getComputedStyle(document.querySelector('#search')).visibility === 'visible' &&
        document.querySelector('#search').dataset.souloSurface === 'inline'
        """) as? Bool
        XCTAssertEqual(nativeSearch, true)
        try await checkQuickLinkPicker(modern)
        let migrated = try await modern.evaluateJavaScript("""
        (() => {
          document.dispatchEvent(new Event('soulo:manage-links'));
          document.querySelector('#bookmarks-list [data-local]').click();
          document.querySelector('.link-editor input').value = 'Edited';
          document.querySelector('.link-editor .cfg-done').click();
          return JSON.stringify(Soulo.getTemplateState());
        })()
        """) as? String
        let upgraded = try await open(snapshot, try XCTUnwrap(migrated))
        let retained = try await upgraded.evaluateJavaScript("""
        document.querySelector('[data-local]').getAttribute('aria-label') === 'Edited' &&
        localStorage.getItem('\(key)') === null && Soulo.getState().another === 'untouched'
        """) as? Bool
        XCTAssertEqual(retained, true)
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
        XCTAssertEqual(Dictionary(grouping: entries, by: \.module).mapValues(\.count), ["home": 12, "newTab": 8, "widget": 11])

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
                ].slice(0, document.querySelector('#favorites') ? 4 : 6),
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
            "new-tab/daylight-clock.html": "SOULO_CATALOG_CLOCK_WALLPAPER",
            "home/quiet-grid.html": "SOULO_CATALOG_QUIET_DESK_WALLPAPER",
            "home/panorama.html": "SOULO_CATALOG_PANORAMA_WALLPAPER"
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
            // Orbit manages its own groups and layout. Exercise its native actions separately.
            if entry.file == "home/orbit.html" {
                XCTAssertEqual(module, .home)
                XCTAssertTrue(html.usesInlineSearchControls)
                XCTAssertTrue(html.usesWallpaper)
                continue
            }
            // Soulo owns its layout controls and has a separate legacy bridge test above.
            if entry.file == "home/soulo.html" {
                XCTAssertTrue(html.isBuiltInHomeTemplate)
                continue
            }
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
                let layoutOK = try await view.evaluateJavaScript("""
                    (() => {
                      const find = selector => document.querySelector(selector);
                      if (find('#rec-head')?.getClientRects().length) return false;
                      if (find('.columns #bookmarks') && !find('.columns #recent').getClientRects().length &&
                          find('#bookmarks').clientWidth < find('.columns').clientWidth - 4) return false;
                      if (find('.tools .tool-badge')) {
                        const labels = document.querySelectorAll('.tools .sl-dock-label');
                        if ([...labels].some(label => label.scrollWidth > label.clientWidth + 1)) return false;
                        if (!find('.clock-chip')?.textContent) return false;
                      }
                      return true;
                    })()
                    """) as? Bool
                XCTAssertEqual(layoutOK, true, entry.name)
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
            if layout.id == "quiet-grid" {
                let oneRow = try await view.evaluateJavaScript("""
                    (() => {
                      const items = [...document.querySelectorAll('.dock button')];
                      return items.length === 6 && items.every(item => item.offsetTop === items[0].offsetTop &&
                          item.offsetWidth >= 44 && item.scrollWidth <= item.clientWidth + 1);
                    })()
                    """) as? Bool
                XCTAssertEqual(oneRow, true, entry.name)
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
            if let key = wallpaperKeys[entry.file] {
                try await setCoverWallpaper(key, on: view)
            }
            // Capture the opt-in recent searches layout using the six local fixture terms.
            if layout.id == "command-line" {
                let count = try await view.evaluateJavaScript("""
                    document.querySelector('#commands').removeAttribute('data-soulo-layout-hidden');
                    [...document.querySelectorAll('#command-list button')].filter(b => b.offsetHeight > 0).length
                    """) as? Int
                XCTAssertEqual(count, 6)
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
            if layout.id == "today-list" {
                let clockReady = try await view.evaluateJavaScript("""
                    ['hours','minutes'].every(id => document.getElementById(id)?.textContent.length === 2)
                    """) as? Bool
                XCTAssertEqual(clockReady, true, entry.name)
            }
            let shot = XCTAttachment(image: try await view.takeSnapshot(configuration: nil))
            shot.name = entry.file
            shot.lifetime = .keepAlways
            add(shot)
            if layout.id == "command-line" {
                _ = try await view.evaluateJavaScript("document.querySelector('#commands').setAttribute('data-soulo-layout-hidden','')")
            }
            if layout.id == "quiet-grid" {
                let bottom = try await view.evaluateJavaScript("innerHeight - document.querySelector('.dock').getBoundingClientRect().bottom") as? Double
                XCTAssertTrue((0...24).contains(try XCTUnwrap(bottom)))
            }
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
                  if (form.offsetHeight !== 50 || leading.offsetWidth < 44 || input.clientWidth < 100 ||
                      form.querySelector('button[type=submit]')?.offsetWidth) return false;
                  input.value = 'Soulo';
                  if (!(form.querySelector('button[type=submit]')?.offsetWidth >= 44)) return false;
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

            // 1.2.37 only sends the saved state. Its layout script has no Home defaults.
            let oldHomeSections = ["app-desk", "command-line", "daily-index", "reading-room", "tidal-desk", "tile-desk"]
            if module == .home && oldHomeSections.contains(layout.id) {
                let selector = try XCTUnwrap(layout.sections.first { $0.id == "recent" }?.selector)
                let encodedSelector = String(decoding: try JSONEncoder().encode(selector), as: UTF8.self)
                // Read the embedded value. Re-encoding a dictionary can change the key order.
                let prefix = try XCTUnwrap(document.range(of: #"<meta name="soulo-template-layout" content=""#))
                let end = try XCTUnwrap(document[prefix.upperBound...].firstIndex(of: "\""))
                let current = String(document[prefix.upperBound..<end])
                let bytes = try XCTUnwrap(Data(base64Encoded: current))
                var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                legacy.removeValue(forKey: "homeDefaults")
                legacy.removeValue(forKey: "hasSavedLayout")
                for saved in [false, true] {
                    if saved {
                        legacy["state"] = ["hidden": [], "order": [], "hiddenEntries": [], "shownCollections": []] as [String: [String]]
                    }
                    let code = try JSONSerialization.data(withJSONObject: legacy).base64EncodedString()
                    let marker = UUID().uuidString
                    let page = document.replacingOccurrences(of: current, with: code)
                        .replacingOccurrences(of: stamp, with: marker)
                    view.loadHTMLString(page, baseURL: nil)
                    var hidden: Bool?
                    for _ in 0..<70 {
                        hidden = try? await view.evaluateJavaScript("""
                            window.qa?.stamp === '\(marker)' && document.readyState !== 'loading'
                              ? document.querySelector(\(encodedSelector))?.hasAttribute('data-soulo-layout-hidden') : null
                            """) as? Bool
                        if hidden != nil { break }
                        try await Task.sleep(for: .milliseconds(30))
                    }
                    XCTAssertEqual(hidden, !saved, entry.name)
                }
            }

            var personalized = layout
            personalized.hasSavedLayout = true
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
            try await assertCompactTemplateLayout(in: view, template: entry.file)
        }
    }

    @MainActor
    private func assertCompactTemplateLayout(in view: WKWebView, template: String) async throws {
        // A docked keyboard changes only the height. A portrait phone must not
        // switch to a narrow side column or squeeze the shortcut buttons.
        let widths = """
            ['main', '#task', '#query'].map(selector => document.querySelector(selector)?.offsetWidth ?? 0)
            """
        let original = try await view.evaluateJavaScript(widths) as? [Int]
        for size in [CGSize(width: 402, height: 410), CGSize(width: 320, height: 340)] {
            view.frame.size = size
            for _ in 0..<40 {
                let resized = try await view.evaluateJavaScript(
                    "innerWidth === \(Int(size.width)) && innerHeight === \(Int(size.height))"
                ) as? Bool
                if resized == true { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            let compact = try await view.evaluateJavaScript(widths) as? [Int]
            if size.width == 402 {
                XCTAssertEqual(compact, original, template)
            }
            let failures = try await view.evaluateJavaScript("""
                (() => {
                  const buttons = [...document.querySelectorAll('[data-layout-shortcuts] > button')];
                  const problems = [];
                  if (innerWidth !== \(Int(size.width)) || innerHeight !== \(Int(size.height)) ||
                      document.documentElement.scrollWidth > innerWidth) problems.push('viewport');
                  // Probe the same three-character label regardless of the simulator locale.
                  if (buttons.length !== 5) problems.push('missing shortcuts');
                  for (const button of buttons) {
                    const label = button.querySelector('.sl-dock-label');
                    if (label) label.textContent = '标签页';
                    if (button.offsetWidth < 44 || button.offsetHeight < 44 || !label ||
                        label.clientWidth === 0 || label.scrollWidth > label.clientWidth + 1)
                      problems.push(button.dataset.souloAction);
                  }
                  return problems;
                })()
                """) as? [String]
            XCTAssertEqual(failures, [], "\(template) \(size)")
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
            quickLinks: [.init(title: "Pinned", url: "https://pinned.corp.example/")],
            recentSearches: ["my secret query"]
        )
        XCTAssertNotNil(CustomizationHTMLFetchService.validateURL(weatherURL, dataAccessed: true, privateData: privateData))
        XCTAssertNotNil(CustomizationHTMLFetchService.validateURL(geocodeURL, dataAccessed: true, privateData: privateData))
        XCTAssertNotNil(CustomizationHTMLFetchService.validateURL("https://api.github.com/zen", dataAccessed: true, privateData: privateData))
        XCTAssertNil(CustomizationHTMLFetchService.validateURL(weatherURL + "&q=my%20secret%20query", dataAccessed: true, privateData: privateData))
        XCTAssertNil(CustomizationHTMLFetchService.validateURL(weatherURL + "&ref=private.corp.example", dataAccessed: true, privateData: privateData))
        XCTAssertNil(CustomizationHTMLFetchService.validateURL(weatherURL + "&ref=pinned.corp.example", dataAccessed: true, privateData: privateData))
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
