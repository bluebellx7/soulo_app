import XCTest
import JavaScriptCore
@testable import Soulo

final class DiagnosticsAndScreenTextTests: XCTestCase {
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

    @MainActor func testCatCatchPopupFixLeavesOtherDistributionsUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("js"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = #"{"manifest_version":3,"name":"__MSG_catCatch__","version":"2.7.4","permissions":["tabs"]}"#
        let popup = root.appendingPathComponent("js/popup.js")
        let source = Data(#"const html = `<img src="${data.favIconUrl}"/>`;"#.utf8)
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        try source.write(to: popup)
        try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root)
        XCTAssertEqual(try Data(contentsOf: popup), source)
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
        let cases = [("runtime.sendMessage", 7112), ("tabs.query", 7113),
                     ("declarativeNetRequest.updateDynamicRules", 7114), ("userScripts.register", 7115),
                     ("contextMenus.update", 7116), ("storage.local.set", 7117),
                     ("webRequest.onCompleted.addListener", 7118), ("permissions.contains", 7120),
                     ("unknown.tabs.query", 7110)]
        func issue(_ text: String) -> NSError {
            NSError(domain: "WKWebExtensionContextErrorDomain", code: 7, userInfo: [NSLocalizedDescriptionKey: text])
        }
        let issues = cases.map { issue("Error: Invalid call to \($0.0)(). secret (https://example.invalid/private)") }
        XCTAssertEqual(tracker.addedIssues(in: issues + issues).count, cases.count)
        XCTAssertTrue(tracker.addedIssues(in: issues).isEmpty)
        for (error, item) in zip(issues, cases) {
            XCTAssertEqual(SouloDiagnostic.failure(error, stage: "context")?.1, "extension.\(item.1)")
        }
        for name in ["chrome", "browser", "custom"] {
            let error = issue("TypeError: undefined is not an object (evaluating '\(name).private.token')")
            XCTAssertEqual(SouloDiagnostic.contextScriptCode(error), name == "custom" ? "extension.7109" : "extension.7119")
        }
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

    func testSIGKILLKeepsOnlyKnownTerminationCodesAndNeverReasonText() {
        for code: UInt32 in [0x8badf00d, 0xdead10cc, 0x2182bad2, 0x2182bad3, 0x2182bad4, 0xc00010ff, 0xbaddd15c] {
            let hex = String(code, radix: 16)
            for reason in ["Namespace FRONTBOARD, Code 0x\(hex.uppercased())\nprivate detail",
                           "RUNNINGBOARD 0x00000000\(hex)", "Code: \(code)", "\(code)"] {
                XCTAssertEqual(SouloDiagnostic.crashCode(signal: 9, exception: 10, terminationReason: reason),
                               "signal.9.10." + hex)
            }
        }
        let unknown: [String?] = [nil, "", "Code 0xDEADBEEF", "FRONTBOARD 0x8badf00d1",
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
