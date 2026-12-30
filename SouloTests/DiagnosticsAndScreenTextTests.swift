import XCTest
import JavaScriptCore
@testable import Soulo

final class DiagnosticsAndScreenTextTests: XCTestCase {
    func testInjectedHostMatchingRespectsDomainBoundaries() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(WebCompatibilityService.verificationContextDetectionScript)
        let matches = try XCTUnwrap(context.objectForKeyedSubscript("souloHostMatches"))
        for host in ["hcaptcha.com", "a.b.hcaptcha.com", "nothcaptcha.com", "hcaptcha.com.invalid", "hcaptcha-com", "com", ""] {
            let result = try XCTUnwrap(matches.call(withArguments: [host, "hcaptcha.com"]))
            XCTAssertEqual(result.toBool(), host == "hcaptcha.com" || host.hasSuffix(".hcaptcha.com"), host)
        }
        XCTAssertFalse(try XCTUnwrap(matches.call(withArguments: ["", ""])).toBool())
        XCTAssertNil(context.exception)
    }

    @MainActor func testOptionalUserScriptsBridgeFollowsGrantAndRevocation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = #"{"manifest_version":3,"name":"Test","version":"1","optional_permissions":["userScripts"],"background":{"scripts":["main.js"]}}"#
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        try Data("void 0".utf8).write(to: root.appendingPathComponent("main.js"))
        for granted in [false, true, false] {
            try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root, allowsUserScripts: granted)
            let script = try String(contentsOf: root.appendingPathComponent("__soulo_webextension_compatibility.js"), encoding: .utf8)
            XCTAssertEqual(script.contains("onUserScriptConnect"), granted)
            XCTAssertEqual(script.contains("getWorldConfigurations"), granted)
        }
    }

    @MainActor func testWorkerFallbackDoesNotTrustFileNameAndVersionAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("background"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent("manifest.json")
        for (entry, version) in [("main_compiled.js", "2.0.18"), ("background/index.js", "4.9.135")] {
            let worker = root.appendingPathComponent(entry)
            let script = Data("function hasDocument(){return self.clients.matchAll()}function setupOffscreenDocument(){}".utf8)
            let original = Data("""
            {"manifest_version":3,"name":"Test","version":"\(version)","permissions":["offscreen"],
             "background":{"service_worker":"\(entry)"}}
            """.utf8)
            try script.write(to: worker)
            try original.write(to: manifest)
            let retry = try await WebExtensionPackagePreparer.prepareClassicBackgroundRetry(in: root)
            XCTAssertNil(retry)
            XCTAssertEqual(try Data(contentsOf: manifest), original)
            XCTAssertEqual(try Data(contentsOf: worker), script)
        }
    }

    @MainActor func testMenuCompatibilityRequiresOriginalPublisherWorker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = #"{"manifest_version":3,"name":"__MSG_brandName__","version":"1.35.2","permissions":["contextMenus"],"background":{"scripts":["background.js"]}}"#
        let worker = root.appendingPathComponent("background.js")
        let source = Data(#"var zb=T$()?["action"]:["browser_action","page_action"];"#.utf8)
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        try source.write(to: worker)
        try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root)
        XCTAssertEqual(try Data(contentsOf: worker), source)
    }

    @MainActor func testLinerStartupVerifiesLoaderAndPreservesCustomNativeHandlers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let scripts = root.appendingPathComponent("backgrounds")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = #"{"manifest_version":3,"name":"__MSG_appName__","short_name":"Liner","version":"7.18.71","permissions":["storage"],"background":{"service_worker":"backgrounds.js"}}"#
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        let names = ["constant", "migration", "utils", "adRelayBudget", "nanoAvailabilityProbe", "endpoints",
                     "quickAnswer", "youtubeSummary", "chatApis", "amplitude", "messageHandlerSync", "handler",
                     "helper", "delivery.bundle"]
        var loader = #"try{importScripts("/backgrounds/secrets.js")}catch(e){}"#
        for name in names {
            loader += "importScripts(\"/backgrounds/\(name).js\");"
            try Data("void 0;".utf8).write(to: scripts.appendingPathComponent(name + ".js"))
        }
        try Data(loader.utf8).write(to: root.appendingPathComponent("backgrounds.js"))
        let handler = scripts.appendingPathComponent("handler.js")
        let custom = Data(#"function connectNativePort(){browser.runtime.connectNative("other.host")}connectNativePort();"#.utf8)
        try custom.write(to: handler)
        for _ in 0..<2 {
            try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root)
            let html = try String(contentsOf: root.appendingPathComponent("__soulo_utf8_background.html"), encoding: .utf8)
            XCTAssertFalse(html.contains("secrets.js"))
            let helper = try XCTUnwrap(html.range(of: "/backgrounds/helper.js"))
            let listener = try XCTUnwrap(html.range(of: "/backgrounds/handler.js"))
            XCTAssertLessThan(helper.lowerBound, listener.lowerBound)
            XCTAssertEqual(try Data(contentsOf: handler), custom)
        }
    }

    @MainActor func testCatCatchPopupFixLeavesOtherDistributionsUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("js"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = #"{"manifest_version":3,"name":"__MSG_catCatch__","version":"2.7.4","permissions":["tabs"]}"#
        let popup = root.appendingPathComponent("js/popup.js")
        let content = root.appendingPathComponent("js/content-script.js")
        let source = Data(#"const html = `<img src="${data.favIconUrl}"/>`;"#.utf8)
        let custom = Data("var Port; Port.onDisconnect.addListener(connect);    connect();".utf8)
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        try source.write(to: popup)
        try custom.write(to: content)
        try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root)
        XCTAssertEqual(try Data(contentsOf: popup), source)
        XCTAssertEqual(try Data(contentsOf: content), custom)
    }

    @MainActor func testCatCatchSessionEntryDropsOnlyUndefinedFieldsAndUsesSnapshot() throws {
        let js = try XCTUnwrap(JSContext())
        js.evaluateScript(#"""
        const cacheData = {42: []};
        const info = {tabId: 42, size: 0, isRegex: false, type: undefined, favIconUrl: undefined,
                      requestHeaders: {referer: 'fixture', cookie: undefined}};
        \#(WebExtensionPackagePreparer.catCatchCacheEntry)
        info.requestHeaders.referer = 'later';
        const entry = cacheData[42][0];
        """#)
        XCTAssertNil(js.exception)
        XCTAssertTrue(js.evaluateScript("!('type' in entry) && !('favIconUrl' in entry) && !('cookie' in entry.requestHeaders)")?.toBool() == true)
        XCTAssertTrue(js.evaluateScript("entry.size === 0 && entry.isRegex === false && entry.requestHeaders.referer === 'fixture'")?.toBool() == true)
    }

    @MainActor func testCatCatchHeartbeatStopsOnPageHideAndResumesOnce() throws {
        let js = try XCTUnwrap(JSContext())
        js.evaluateScript(#"""
        const events={}, ports=[], timers=new Map(), delays=[];
        function addEventListener(name,fn){events[name]=fn;}
        function setTimeout(fn,ms){delays.push(ms);timers.set(fn,ms);return fn;}
        function clearTimeout(fn){timers.delete(fn);}
        function tick(){for(const fn of [...timers.keys()]){timers.delete(fn);fn();}}
        function hide(){events.pagehide({isTrusted:true});}
        function show(){events.pageshow({isTrusted:true});}
        const chrome={runtime:{connect(){
          const port={onMessage:{addListener(fn){port.receive=fn;}},
            onDisconnect:{addListener(fn){port.lost=fn;}},
            postMessage(value){port.sent=value;},
            disconnect(){port.closed=true;port.lost();}};
          ports.push(port);
          return port;
        }}};
        \#(WebExtensionPackagePreparer.catCatchHeartbeat)
        """#)
        XCTAssertNil(js.exception)
        XCTAssertEqual(js.evaluateScript("show();ports[0].sent")?.toString(), "HeartBeat")
        XCTAssertEqual(js.evaluateScript("ports[0].lost();ports[0].lost();timers.size")?.toInt32(), 1)
        XCTAssertEqual(js.evaluateScript("tick();ports[1].lost();delays.join(',')")?.toString(), "250,500")
        XCTAssertEqual(js.evaluateScript("hide();tick();ports.length")?.toInt32(), 2)
        XCTAssertEqual(js.evaluateScript("show();show();ports.length")?.toInt32(), 3)
        XCTAssertEqual(js.evaluateScript("hide();ports[2].closed")?.toBool(), true)
        XCTAssertEqual(js.evaluateScript("show();ports[2].lost();timers.size")?.toInt32(), 0)
        XCTAssertEqual(js.evaluateScript("ports[3].lost();tick();ports[4].receive();ports[4].lost();delays.pop()")?.toInt32(), 250)
        XCTAssertNil(js.exception)
    }

    @MainActor func testScriptCatRedirectsAreSubmittedTogetherOnlyWhenSupported() throws {
        let js = try XCTUnwrap(JSContext())
        js.evaluateScript(#"""
        const submit = (\#(WebExtensionScriptCatAdapter.installRules));
        const messages = [], writes = [];
        const console = {warn(value){messages.push(value)}};
        const condition = {regexFilter:'sample',requestMethods:['get']};
        const options = {removeRuleIds:[1100,1000],addRules:[
          {id:1100,action:{type:'allow'},condition},
          {id:1000,action:{type:'redirect'},condition}
        ]};
        const api = {updateSessionRules(value){writes.push(value)}};
        const check = isSupported => ({...api, isRegexSupported:async ({regex})=>{
          if(regex!=='sample')throw Error('wrong expression');
          return {isSupported};
        }});
        submit(check(false),options);
        """#)
        XCTAssertNil(js.exception)
        XCTAssertEqual(js.evaluateScript("writes.length")?.toInt32(), 0)
        XCTAssertEqual(js.evaluateScript("messages.length")?.toInt32(), 1)
        js.evaluateScript("submit(check(true),options);submit(api,options)")
        XCTAssertEqual(js.evaluateScript("writes.length")?.toInt32(), 2)
        XCTAssertEqual(js.evaluateScript("writes.every(value=>value===options)")?.toBool(), true)
        js.evaluateScript("submit({updateSessionRules(){throw Error('rejected')}},options).catch(e=>messages.push(e.message))")
        XCTAssertEqual(js.evaluateScript("messages[1]")?.toString(), "rejected")
    }

    @MainActor func testTranslatorCancelsAnAbandonedFetchWithoutLosingLiveReplies() throws {
        let js = try XCTUnwrap(JSContext())
        js.evaluateScript(#"""
        const makePort = (\#(WebExtensionPackagePreparer.nextAIFetchPort));
        const events = [];
        function openPort(failure) {
          let listener;
          const raw = {
            onDisconnect:{addListener(f){listener=f},removeListener(f){if(listener===f)listener=null}},
            postMessage(value){if(failure)throw Error(failure);events.push(value)},
            disconnect(){events.push('closed')}
          };
          const reply = makePort(raw,{abort(){events.push('cancelled')}});
          return {reply,close(){listener?.()}};
        }
        const live = openPort();
        live.reply.postMessage('chunk');
        live.reply.postMessage('end');
        live.reply.disconnect();
        live.close();
        const lost = openPort();
        lost.close();
        lost.reply.postMessage('too late');
        lost.reply.disconnect();
        const race = openPort('Invalid call to port.postMessage(). The port is disconnected.');
        race.reply.postMessage('too late');
        race.close();
        try {openPort('other').reply.postMessage('error')} catch(e){events.push(e.message)}
        """#)
        XCTAssertNil(js.exception)
        XCTAssertEqual(js.evaluateScript("events.join(',')")?.toString(), "chunk,end,closed,cancelled,cancelled,other")
    }

    @MainActor func testAdGuardWebRTCProbeDeniesMissingAPIWithoutQueryingInvalidPermissions() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let script = """
        const chrome = {permissions: {contains: async () => { calls++; return true; }}};
        const StealthService = {REQUIRED_PERMISSIONS: ['privacy']};
        let calls = 0, values = [];
        async function probe() {
                const permissions = StealthService.REQUIRED_PERMISSIONS;
                const isPermissionGranted = await chrome.permissions.contains({ permissions });
                values.push(isPermissionGranted);
        }
        async function other(permissions) { return await chrome.permissions.contains({ permissions }); }
        async function run() {
            await probe();
            chrome.privacy = {};
            await probe();
            delete chrome.privacy;
            await other(['tabs']);
        }
        run();
        """
        try Data(script.utf8).write(to: file)
        try WebExtensionAdGuardAdapter.prepareOptionalAPIs(in: file)
        let once = try Data(contentsOf: file)
        try WebExtensionAdGuardAdapter.prepareOptionalAPIs(in: file)
        XCTAssertEqual(try Data(contentsOf: file), once)
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(String(decoding: once, as: UTF8.self))
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("JSON.stringify([values,calls])")?.toString(), "[[false,true],2]")
    }

    @MainActor func testAdGuardRulesStayNarrowAndUpdatesStayOrdered() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(#"""
        const calls = [], results = [];
        const dnr = {
          async isRegexSupported({regex}) { return {isSupported:regex!=='unsupported'}; },
          async updateSessionRules(options) { calls.push(options); }
        };
        var chrome = {declarativeNetRequest:dnr, runtime:{
          getManifest:()=>({declarative_net_request:{rule_resources:[{id:'list'}]}})
        }};
        const mixed = {id:1,condition:{resourceTypes:['object','image']}};
        """#)
        context.evaluateScript(WebExtensionAdGuardAdapter.script)
        context.evaluateScript(WebExtensionAdGuardAdapter.script)
        context.evaluateScript(#"""
        Promise.all([
          dnr.updateSessionRules({addRules:[mixed,
            {id:2,condition:{resourceTypes:['object']}},
            {id:3,condition:{regexFilter:'unsupported'},action:{type:'redirect'}}
          ],removeRuleIds:[9]}),
          dnr.updateSessionRules({removeRuleIds:[1]}),
          dnr.updateSessionRules({addRules:[{id:4,condition:{resourceTypes:['webbundle']}}],removeRuleIds:[3]}),
          dnr.getDisabledRuleIds({rulesetId:'list'}),
          dnr.updateStaticRules({rulesetId:'list',enableRuleIds:[]}),
          dnr.updateStaticRules({rulesetId:'list',disableRuleIds:[2]}).then(()=>false,()=>true),
          dnr.getDisabledRuleIds({rulesetId:'missing'}).then(()=>false,()=>true)
        ]).then(([, , , disabled, , rejected, unknown])=>results.push(disabled.length,rejected,unknown));
        """#)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("JSON.stringify(results)")?.toString(), "[0,true,true]")
        XCTAssertEqual(context.evaluateScript("JSON.stringify(calls)")?.toString(),
                       #"[{"addRules":[{"id":1,"condition":{"resourceTypes":["image"]}}],"removeRuleIds":[9]},{"removeRuleIds":[1]},{"addRules":[],"removeRuleIds":[3]}]"#)
        XCTAssertEqual(context.evaluateScript("mixed.condition.resourceTypes.length")?.toInt32(), 2)
    }

    func testReopeningAnExtensionDoesNotRegisterItsGeneratedBackgroundAsATab() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = """
        {"manifest_version":3,"name":"Test","version":"1","permissions":["storage"],
         "background":{"page":"__soulo_utf8_background.html","persistent":false},"action":{"default_popup":"popup.html"}}
        """
        let background = root.appendingPathComponent("__soulo_utf8_background.html")
        let popup = root.appendingPathComponent("popup.html")
        let tag = #"<script src="/__soulo_webextension_frame_document.js"></script>"#
        let document = #"<!doctype html><meta charset="utf-8"><script src="/__soulo_webextension_frame_background.js"></script>"#
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        try Data((tag + document).utf8).write(to: background)
        try Data("<!doctype html><head></head>".utf8).write(to: popup)
        for _ in 0..<2 {
            try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root)
            XCTAssertEqual(try String(contentsOf: background, encoding: .utf8), document)
            XCTAssertEqual(try String(contentsOf: popup, encoding: .utf8).components(separatedBy: tag).count, 2)
        }
    }

    func testLifetimeDaysIncludeFirstDateAndRespectLocalMidnightAndDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        func date(_ day: Int, _ hour: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour)))
        }
        let first = try date(7, 23)
        let record = SouloPurchaseRecord.verified(first)
        XCTAssertEqual(record.daysSinceFirstDownload(asOf: first, calendar: calendar), 1)
        XCTAssertEqual(record.daysSinceFirstDownload(asOf: try date(8, 0), calendar: calendar), 2)
        // Spring forward. These three dates span only 24 elapsed hours.
        let third = try date(9, 0)
        XCTAssertEqual(third.timeIntervalSince(first), 86_400)
        XCTAssertEqual(record.daysSinceFirstDownload(asOf: third, calendar: calendar), 3)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(record.daysSinceFirstDownload(asOf: third, calendar: calendar), 2)
        XCTAssertNil(record.daysSinceFirstDownload(asOf: first.addingTimeInterval(-1)))
        XCTAssertNil(SouloPurchaseRecord.unavailable.daysSinceFirstDownload(asOf: third))
        XCTAssertNil(SouloPurchaseRecord.loading.daysSinceFirstDownload(asOf: third))
    }

    func testPurchaseRecordRejectsSandboxForeignAndFutureDates() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(SouloPurchaseRecord.verifiedDate(date, production: true, bundleMatches: true), .verified(date))
        XCTAssertEqual(SouloPurchaseRecord.verifiedDate(date, production: false, bundleMatches: true), .unavailable)
        XCTAssertEqual(SouloPurchaseRecord.verifiedDate(date, production: true, bundleMatches: false), .unavailable)
        XCTAssertEqual(SouloPurchaseRecord.verifiedDate(.distantFuture, production: true, bundleMatches: true), .unavailable)
    }

    @MainActor func testExtensionErrorsAreReportedOnlyWhenAdded() {
        let warning = NSError(domain: "WKWebExtensionErrorDomain", code: 6)
        let rules = NSError(domain: "WKWebExtensionErrorDomain", code: 7)
        let background = NSError(domain: "WKWebExtensionContextErrorDomain", code: 6)
        let manifest = Array(repeating: warning, count: 5)
        let tracker = ExtensionDiagnosticTracker(manifestIssues: manifest)
        XCTAssertTrue(tracker.addedIssues(in: manifest).isEmpty)
        XCTAssertEqual(tracker.addedIssues(in: manifest + [rules, rules, background]), [rules, background])
        XCTAssertTrue(tracker.addedIssues(in: [background, rules] + manifest).isEmpty)
        XCTAssertTrue(tracker.addedIssues(in: []).isEmpty)
        XCTAssertEqual(tracker.addedIssues(in: [rules]), [rules])
    }

    func testStoreDownloadAndUnsupportedWebExtensionDiagnostics() {
        XCTAssertEqual(SouloDiagnostic.failure(WebExtensionStoreInstallError.unavailable,
                                              stage: "download")?.1, "extension.7111")
        if #unavailable(iOS 18.4) {
            let error = NSError(domain: "WKWebExtensionContextErrorDomain", code: 7,
                                userInfo: [NSLocalizedDescriptionKey: "TypeError: privateURL is not a function"])
            XCTAssertEqual(SouloDiagnostic.failure(error, stage: "context")?.1, "webkit.7")
        }
    }

    func testNewExtensionFailuresOnlySendStableCategories() throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Requires WebExtension support") }
        for (message, expected) in [("TypeError: privateURL is not a function", "extension.7108"),
                                    ("TypeError: undefined is not an object (privateURL)", "extension.7109"),
                                    ("Error: Invalid call to someAPI(privateURL)", "extension.7110")] {
            let error = NSError(domain: "WKWebExtensionContextErrorDomain", code: 7,
                                userInfo: [NSLocalizedDescriptionKey: message])
            XCTAssertEqual(SouloDiagnostic.failure(error, stage: "context")?.1, expected)
        }
    }

    @MainActor func testContextExceptionsKeepOnlyClassAndRemainDistinctFromRules() throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Requires WebExtension support") }
        let domain = "WKWebExtensionContextErrorDomain"
        let details = "private-token (https://example.org/secret.js:9:10)"
        let reference = NSError(domain: domain, code: 7, userInfo: [NSLocalizedDescriptionKey: "ReferenceError: " + details])
        let type = NSError(domain: domain, code: 7, userInfo: [NSLocalizedDescriptionKey: "TypeError: " + details])
        let network = NSError(domain: domain, code: 7, userInfo: [NSLocalizedDescriptionKey: "TypeError: Load failed (secret.js)"])
        let regex = NSError(domain: domain, code: 7, userInfo: [NSLocalizedDescriptionKey:
            "Error: Invalid call to declarativeNetRequest.updateSessionRules(). Rule with id 1 is invalid. `regexFilter` is not a supported regular expression. " + details])
        let disconnected = NSError(domain: domain, code: 7, userInfo: [NSLocalizedDescriptionKey:
            "Error: Invalid call to port.postMessage(). The port is disconnected. " + details])
        let optionalFetch = NSError(domain: domain, code: 7, userInfo: [NSLocalizedDescriptionKey:
            "Error fetching promotions: " + details])
        let script = NSError(domain: domain, code: 7, userInfo: [NSLocalizedDescriptionKey: "Error: " + details])
        let unknown = NSError(domain: domain, code: 7, userInfo: [NSLocalizedDescriptionKey: details])
        let rules = NSError(domain: "WKWebExtensionErrorDomain", code: 7, userInfo: type.userInfo)
        let tracker = ExtensionDiagnosticTracker(manifestIssues: [rules])
        XCTAssertEqual(tracker.addedIssues(in: [rules, reference, reference]), [reference])
        XCTAssertEqual(tracker.addedIssues(in: [rules, type]), [type])
        XCTAssertTrue(tracker.addedIssues(in: [type]).isEmpty)
        for (error, code) in [(reference, "ReferenceError"), (type, "TypeError"), (network, "NetworkError"),
                              (regex, "extension.7101"), (disconnected, "extension.7102"), (optionalFetch, "extension.7103"),
                              (script, "ScriptError"), (unknown, "webkit.7"), (rules, "webkit.7")] {
            let result = try XCTUnwrap(SouloDiagnostic.failure(error, stage: "context"))
            XCTAssertEqual(result.0, error.domain == domain ? "context" : "manifest")
            XCTAssertEqual(result.1, code)
        }
        XCTAssertEqual(tracker.addedIssues(in: [regex, disconnected, optionalFetch]), [regex, disconnected, optionalFetch])
        for (cause, stage, code) in [(WebExtensionBackgroundStartupError.timedOut as Error, "background", "extension.7104"),
                                     (BrowserExtensionError.incompatiblePersistentBackground as Error, "manifest", "extension.7105")] {
            let result = try XCTUnwrap(SouloDiagnostic.failure(cause, stage: "context"))
            XCTAssertEqual(result.0, stage)
            XCTAssertEqual(result.1, code)
        }
    }

    @MainActor func testContextAPIFamiliesRemainDistinctWithoutSendingArguments() throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Requires WebExtension support") }
        let tracker = ExtensionDiagnosticTracker(manifestIssues: [])
        let cases = [("runtime.sendMessage", 7132), ("port.postMessage", 7132), ("runtime.connect", 7112), ("tabs.query", 7113),
                     ("declarativeNetRequest.updateDynamicRules", 7114), ("userScripts.register", 7115),
                     ("action.setIcon", 7116), ("storage.local.get", 7117), ("storage.local.set", 7134),
                     ("storage.session.clear", 7136), ("chrome.storage.sync.remove", 7135),
                     ("storage.managed.set", 7117), ("storage.local.setAccessLevel", 7117),
                     ("webRequest.onCompleted.addListener", 7118), ("permissions.contains", 7120),
                     ("chrome.cookies.get", 7123), ("browser.alarms.create", 7124), ("downloads.download", 7125),
                     ("offscreen.createDocument", 7126), ("i18n.getMessage", 7127),
                     ("chrome.contextMenus.create", 7128), ("browser.menus.create", 7128),
                     ("contextMenus.update", 7129), ("menus.remove", 7129), ("contextMenus.removeAll", 7129),
                     ("unknown.tabs.query", 7110)]
        func issue(_ text: String) -> NSError {
            NSError(domain: "WKWebExtensionContextErrorDomain", code: 7, userInfo: [NSLocalizedDescriptionKey: text])
        }
        let issues = cases.map { issue("Error: Invalid call to \($0.0)(). secret (https://example.invalid/private)") }
        // Browser aliases and menu methods with the same category are one report.
        let added = tracker.addedIssues(in: issues + issues)
        let expected = Set(cases.map { "extension.\($0.1)" })
        XCTAssertEqual(added.count, expected.count)
        XCTAssertEqual(Set(added.compactMap { SouloDiagnostic.contextScriptCode($0) }), expected)
        XCTAssertTrue(tracker.addedIssues(in: issues).isEmpty)
        for (error, item) in zip(issues, cases) {
            XCTAssertEqual(SouloDiagnostic.failure(error, stage: "context")?.1, "extension.\(item.1)")
        }
        for prefix in ["", "Error: ", "Error: Unchecked runtime.lastError: ", "Unchecked runtime.lastError: ",
                       "Uncaught (in promise) Error: ", "Promise rejected: ", "Exception thrown: "] {
            for method in ["connect", "sendMessage"] {
                let error = issue("\(prefix)Invalid call to runtime.\(method)(). Tab not found. (private.js:1:2)")
                XCTAssertEqual(SouloDiagnostic.failure(error, stage: "context")?.1, "extension.7121")
            }
            for method in ["sendMessage", "connect"] {
                let error = issue("\(prefix)Invalid call to tabs.\(method)(). Tab not found. (private.js:1:2)")
                XCTAssertEqual(SouloDiagnostic.failure(error, stage: "context")?.1, "extension.7133")
            }
            for namespace in ["action", "browserAction", "pageAction"] {
                let error = issue("\(prefix)Invalid call to \(namespace).setTitle(). Tab not found. (private.js:1:2)")
                XCTAssertEqual(SouloDiagnostic.failure(error, stage: "context")?.1, "extension.7130")
            }
            for method in ["getFrame", "getAllFrames"] {
                let error = issue("\(prefix)Invalid call to webNavigation.\(method)(). Tab not found. (private.js:1:2)")
                XCTAssertEqual(SouloDiagnostic.failure(error, stage: "context")?.1, "extension.7122")
            }
            for (method, code) in cases {
                let error = issue("\(prefix)Invalid call to \(method)(). privateURL")
                XCTAssertEqual(SouloDiagnostic.contextScriptCode(error), "extension.\(code)")
            }
        }
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("TypeError: Invalid call to browser.storage.local.set(). private")), "extension.7134")
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("Error: Invalid call to storage.local.get(). storage.local.set().")), "extension.7117")
        XCTAssertNil(SouloDiagnostic.contextScriptCode(issue("Log: Invalid call to webNavigation.getFrame(). Tab not found.")))
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("Promise rejected: TypeError: Load failed")), "NetworkError")
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("Exception thrown: TypeError: undefined is not an object (evaluating 'private.value')")), "extension.7109")
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("Uncaught (in promise) TypeError: privateValue is not a function")), "extension.7108")
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("Invalid call to chrome.runtime.sendMessage(). Tab not found.")), "extension.7121")
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("Invalid call to webNavigation.getFrame(). Other error.")), "extension.7118")
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("Error: Unchecked runtime.lastError: Invalid call to port.postMessage(). The port is disconnected.")), "extension.7102")
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("Error: Invalid call to tabs.query(). Tab not found.")), "extension.7113")
        XCTAssertEqual(SouloDiagnostic.contextScriptCode(issue("Error: Invalid call to runtime.connect(). Other error.")), "extension.7112")
        for name in ["chrome", "browser", "custom"] {
            let error = issue("TypeError: undefined is not an object (evaluating '\(name).private.token')")
            XCTAssertEqual(SouloDiagnostic.contextScriptCode(error), name == "custom" ? "extension.7109" : "extension.7119")
        }
    }

    func testContextFailureReasonOnlyRefinesGenericErrorsWithAnchoredAPICalls() throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Requires WebExtension support") }
        func classify(_ message: String?, _ reason: String, code: Int = 7) -> String? {
            var info = [NSLocalizedFailureReasonErrorKey: reason]
            info[NSLocalizedDescriptionKey] = message
            let error = NSError(domain: "WKWebExtensionContextErrorDomain", code: code, userInfo: info)
            return SouloDiagnostic.contextScriptCode(error)
        }
        let reason = "Invalid call to browser.storage.sync.set(). private-value"
        XCTAssertEqual(classify(nil, reason), "extension.7135")
        XCTAssertEqual(classify("Error: Script failed", reason), "extension.7135")
        XCTAssertEqual(classify("TypeError: Load failed", reason), "NetworkError")
        XCTAssertEqual(classify("Invalid call to storage.session.remove().", reason), "extension.7136")
        XCTAssertNil(classify("未知错误", "Log: " + reason))
        XCTAssertNil(classify("未知错误", reason, code: 6))
        XCTAssertNil(classify("未知错误\nReferenceError: private", "Details\n" + reason))
        XCTAssertEqual(classify("TypeError: value\nis not a function", reason), "TypeError")
    }

    @MainActor func testNativePortDiagnosticsDistinguishPermissionsWithoutCollectingMessages() throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Requires WebExtension support") }
        let messages = [
            ("connectNative", "Extension permission required: userScripts.", "extension.7106"),
            ("sendNativeMessage", "Extension permission required: userScripts.", "extension.7106"),
            ("connectNative", "Soulo on iOS does not support persistent native messaging.", "extension.7107"),
            ("connectNative", "Extension permission required: other.", "extension.7112")
        ]
        for (method, reason, code) in messages {
            let tracker = ExtensionDiagnosticTracker(manifestIssues: [])
            let prefix = "Error: Invalid call to runtime.\(method)(). "
            let error = NSError(domain: "WKWebExtensionContextErrorDomain", code: 7,
                                userInfo: [NSLocalizedDescriptionKey: prefix + reason + " (private-script.js:1:2)"])
            XCTAssertEqual(try XCTUnwrap(SouloDiagnostic.failure(error, stage: "context")).1, code)
            XCTAssertEqual(tracker.addedIssues(in: [error, error]), [error])
            XCTAssertTrue(tracker.addedIssues(in: [error]).isEmpty)
        }
    }

    func testSameWebKitCodeKeepsTheCorrectDiagnosticStage() throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Requires WebExtension support") }
        for (domain, code, stage) in [
            ("WKWebExtensionErrorDomain", 2, "package"),
            ("WKWebExtensionErrorDomain", 6, "manifest"),
            ("WKWebExtensionErrorDomain", 7, "manifest"),
            ("WKWebExtensionContextErrorDomain", 6, "background"),
            ("WKWebExtensionContextErrorDomain", 2, "context"),
            ("WKErrorDomain", 7, "context")
        ] {
            let issue = SouloDiagnostic.failure(NSError(domain: domain, code: code), stage: "context")
            XCTAssertEqual(issue?.0, stage)
            XCTAssertEqual(issue?.1, "webkit.\(code)")
        }
    }

    func testDiagnosticDefaultRespectsExplicitChoice() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(AppDiagnostics.enabled(in: defaults))
        defaults.set(false, forKey: AppDiagnostics.preference)
        XCTAssertFalse(AppDiagnostics.enabled(in: defaults))
        defaults.set(true, forKey: AppDiagnostics.preference)
        XCTAssertTrue(AppDiagnostics.enabled(in: defaults))
    }

    func testUserScriptFailureKeepsOnlyTheFirstLineCategory() {
        for (message, expected) in [("TypeError: Load failed", "NetworkError"),
                                    ("Load failed", "NetworkError"),
                                    ("fn is not a function", "extension.7108"),
                                    ("TypeError: undefined is not an object (evaluating 'private')", "extension.7109"),
                                    ("TypeError: message\nfoo is not a function", "TypeError"),
                                    ("message\nTypeError: private URL", "ScriptError")] {
            XCTAssertEqual(SouloDiagnostic.userScriptCode(message), expected)
        }
    }

    func testFailureMetadataDoesNotSerializeUntrustedText() throws {
        let privateText = "TypeError: private-token https://example.test?secret=1"
        let failure = WebExtensionInstallationFailure(stage: .background(privateText),
            underlying: NSError(domain: privateText, code: 42, userInfo: [NSLocalizedDescriptionKey: privateText]))
        let (stage, code) = try XCTUnwrap(SouloDiagnostic.failure(failure, stage: "context"))
        XCTAssertEqual(stage, "background")
        XCTAssertEqual(code, "other.42")
        XCTAssertNil(SouloDiagnostic.failure(CancellationError(), stage: "context"))
        XCTAssertNil(SouloDiagnostic.failure(URLError(.cancelled), stage: "download"))
        XCTAssertEqual(SouloDiagnostic.scriptCode(privateText), "TypeError")
        let event = SouloDiagnostic.extensionEvent(.install, stage: stage, code: code, store: privateText,
                                                  name: privateText, version: privateText)
        let json = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        XCTAssertFalse(json.contains("private-token"))
        XCTAssertFalse(json.contains("example.test"))
        XCTAssertNil(event.version)
        XCTAssertEqual(event.package?.count, 24)
        XCTAssertFalse(AppDiagnostics.allowed)
    }

    private func diagnostic(_ index: Int, crash: Bool = false) -> SouloDiagnostic {
        SouloDiagnostic(id: UUID(), kind: crash ? .crash : .runtime,
                        stage: crash ? "metrickit" : "context", code: crash ? "signal.5.6" : "webkit.7",
                        appVersion: "1.0", build: "1", os: "27.2", package: nil,
                        version: crash ? nil : String(index), image: nil, offsets: crash ? [index] : [])
    }

    func testExtensionFloodCannotDisplaceCrashesOrTheActiveRequest() throws {
        var backlog = DiagnosticBacklog()
        let now = Date(), first = diagnostic(0)
        XCTAssertTrue(backlog.append(first, now: now, sending: false))
        for n in 1..<64 {
            XCTAssertTrue(backlog.append(diagnostic(n), now: now, sending: true))
        }
        XCTAssertFalse(backlog.append(diagnostic(64), now: now, sending: true))
        let crash = diagnostic(1, crash: true)
        XCTAssertTrue(backlog.append(crash, now: now, sending: true))
        XCTAssertEqual(backlog.items.count, 32)
        XCTAssertEqual(backlog.items.prefix(2).map(\.id), [first.id, crash.id])
        let data = try JSONEncoder().encode(backlog.items)
        let saved = try JSONDecoder().decode([SouloDiagnostic].self, from: data)
        var restored = DiagnosticBacklog(restoring: saved)
        XCTAssertEqual(restored.items.prefix(2).map(\.id), [crash.id, first.id])
        XCTAssertFalse(restored.append(diagnostic(1, crash: true), now: now, sending: false))
        backlog.finishRequest(delivered: false)
        XCTAssertEqual(backlog.items.map(\.id), restored.items.map(\.id))
        backlog.finishRequest(delivered: true)
        XCTAssertEqual(backlog.items.first?.id, first.id)
        XCTAssertFalse(backlog.append(diagnostic(1, crash: true), now: now, sending: false))
        XCTAssertTrue(backlog.append(diagnostic(1, crash: true), now: now.addingTimeInterval(601), sending: false))
    }

    func testFullCrashQueueKeepsItsHeadAndRejectsExtensionErrors() {
        let now = Date(), crashes = (0..<32).map { diagnostic($0, crash: true) }
        var backlog = DiagnosticBacklog(restoring: crashes)
        XCTAssertFalse(backlog.append(diagnostic(1), now: now, sending: false))
        XCTAssertTrue(backlog.append(diagnostic(32, crash: true), now: now, sending: true))
        XCTAssertEqual(backlog.items.count, 32)
        XCTAssertEqual(backlog.items.first?.id, crashes.first?.id)
        XCTAssertEqual(backlog.items.last?.offsets, [32])
        backlog.finishRequest(delivered: true)
        XCTAssertTrue(backlog.append(diagnostic(1), now: now, sending: false))
        XCTAssertEqual(backlog.items.last?.kind, .runtime)
    }

    func testSIGKILLKeepsOnlyKnownTerminationCodesAndNeverReasonText() {
        for code: UInt32 in [0x8badf00d, 0xdead10cc, 0x2182bad2, 0x2182bad3, 0x2182bad4, 0xc00010ff, 0xbaddd15c] {
            let hex = String(code, radix: 16)
            for reason in ["Namespace FRONTBOARD, Code 0x\(hex.uppercased())\nprivate detail",
                           "Termination Reason: Namespace RUNNINGBOARD, Code 0x\(hex)",
                           "Termination Reason:  Namespace SPRINGBOARD, Code \(code)",
                           "RUNNINGBOARD 0x00000000\(hex)", "Code: \(code)", "\(code)"] {
                XCTAssertEqual(SouloDiagnostic.crashCode(signal: 9, exception: 10, terminationReason: reason),
                               "signal.9.10." + hex)
            }
        }
        for reason in ["<RBSTerminateContext| domain:10 code:0x8BADF00D explanation:private detail 0xdead10cc>",
                       "<RBSTerminateContext| domain: 10 code: 2343432205>"] {
            XCTAssertEqual(SouloDiagnostic.crashCode(signal: 9, exception: 10, terminationReason: reason),
                           "signal.9.10.8badf00d")
        }
        let unknown: [String?] = [nil, "", "Code 0xDEADBEEF", "FRONTBOARD 0x8badf00d1",
                                  "<RBSTerminateContext| domain:20 code:0x8badf00d>",
                                  "<RBSTerminateContext| domain:10 code:0 explanation:code:0x8badf00d>",
                                  "<RBSTerminateContext| domain:10 code:0x8badf00d-private>",
                                  "Termination Reason: Namespace UNKNOWN, Code 0x8badf00d",
                                  "private detail\nTermination Reason: Namespace RUNNINGBOARD, Code 0xdead10cc",
                                  "https://example.test/?code=0xdead10cc", "0xdead10cc-private"]
        for reason in unknown {
            XCTAssertEqual(SouloDiagnostic.crashCode(signal: 9, exception: 10, terminationReason: reason), "signal.9.10")
        }
        XCTAssertEqual(SouloDiagnostic.crashCode(signal: 9, exception: 0, terminationReason: "0x8badf00d"),
                       "signal.9.0.8badf00d")
        XCTAssertEqual(SouloDiagnostic.crashCode(signal: 11, exception: 1, terminationReason: "0x8badf00d"),
                       "signal.11.1")
    }

    func testCrashKeepsOnlyAppFrameOffsetsInAttributedStack() throws {
        let id = UUID()
        let frame: [String: Any] = ["binaryName":"Soulo","offsetIntoBinaryTextSegment":12345,
                                   "binaryUUID":id.uuidString, "address":9876]
        let data = try JSONSerialization.data(withJSONObject: ["callStacks": [
            ["threadAttributed":false, "callStackRootFrames":[]],
            ["threadAttributed":true, "callStackRootFrames":[["binaryName":"UIKit","subFrames":[frame]]]]
        ]])
        let result = SouloDiagnostic.appFrames(data)
        XCTAssertEqual(result.0, id)
        XCTAssertEqual(result.1, [12345])
    }

    func testMultiWordSelectionPreservesReadingOrderAndPunctuation() {
        let source = "The Melody, of Love\nTomorrow"
        let words = ["The", "Melody", "of", "Love", "Tomorrow"].compactMap { source.range(of: $0) }
        XCTAssertEqual(ImageWordSelection.text(in: source, words: words, selected: [3, 0]), "The Love")
        XCTAssertEqual(ImageWordSelection.text(in: source, words: words, selected: [1, 2, 4]), "Melody, of\nTomorrow")
        XCTAssertEqual(ImageWordSelection.text(in: source, words: words, selected: []), source)
    }

    func testScreenTextKeepsLogicalOrderAndDisjointOutlines() {
        let words = ["现在", "就", "出发", "第4季"]
        let regions = words.enumerated().map { i, word in
            ImageTextRegion(text: word, separatorBefore: "", bounds: CGRect(x: 22*i, y: 4, width: 26, height: 20))
        }
        let result = ScreenTextLayout.separated(regions)
        XCTAssertEqual(result.map(\.text), words)
        let frames = result.map(\.bounds)
        for i in frames.indices {
            XCTAssertEqual(ScreenTextLayout.hit(CGPoint(x: frames[i].midX, y: 14), in: frames), i)
            if i > 0 {
                let left = ScreenTextLayout.outline(frames[i-1])
                XCTAssertLessThanOrEqual(left.maxX + 1.5, ScreenTextLayout.outline(frames[i]).minX)
            }
        }
    }
}
