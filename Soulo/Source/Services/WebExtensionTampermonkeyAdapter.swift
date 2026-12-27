import Foundation
import CryptoKit

/// Integrates the verified publisher package with Soulo's extension runtime.
enum WebExtensionTampermonkeyAdapter {
    static let javaScript = #"""
    (()=>{
      if(globalThis.__souloExpandTampermonkeyRules)return;
      function branches(pattern) {
        const stack=[{start:-1,content:0,pipes:[]}];let escaped=false,characterClass=false;
        for(let i=0;i<pattern.length;i++) {
          const char=pattern[i];
          if(escaped){escaped=false;continue;}if(char==='\\'){escaped=true;continue;}
          if(char==='['){characterClass=true;continue;}if(char===']'&&characterClass){characterClass=false;continue;}
          if(characterClass)continue;
          if(char==='('){stack.push({start:i,content:pattern.startsWith('(?:',i)?i+3:i+1,pipes:[]});continue;}
          if(char==='|'){stack[stack.length-1].pipes.push(i);continue;}
          if(char===')') {
            if(stack.length===1)throw Error('Unbalanced extension rule expression.');
            const group=stack.pop();if(group.pipes.length)return split(group,i);
          }
        }
        if(stack.length!==1)throw Error('Unbalanced extension rule expression.');
        return stack[0].pipes.length?split(stack[0],pattern.length):null;
        function split(group,end) {
          const ends=[...group.pipes,end],values=[];let start=group.content;
          for(const stop of ends){values.push(pattern.slice(0,group.content)+pattern.slice(start,stop)+pattern.slice(end));start=stop+1;}
          return values;
        }
      }
      Object.defineProperty(globalThis,'__souloExpandTampermonkeyRules',{value:function(rules,nextID) {
        const result=[];
        for(const rule of rules) {
          const expression=rule.condition?.regexFilter;
          if(typeof expression!=='string'){result.push(rule);continue;}
          let pending=[expression],expanded=[];
          while(pending.length) {
            const pattern=pending.pop(),parts=branches(pattern);
            if(parts)pending.push(...parts);else expanded.push(pattern);
            if(pending.length+expanded.length>128)throw Error('The extension rule has too many alternatives.');
          }
          if(expanded.length>1 && /\\[1-9]/.test(rule.action?.redirect?.regexSubstitution||''))
            throw Error('Numbered rule substitutions cannot be expanded safely.');
          for(let i=0;i<expanded.length;i++)result.push({...rule,id:i===0?rule.id:nextID(),condition:{...rule.condition,regexFilter:expanded[i]}});
          if(result.length>4096)throw Error('Too many extension rules.');
        }
        return result;
      }});
      // Only the pinned publisher program calls this path. These rewrites
      // preserve URL matches; its redirect uses the entire match (\\0).
      Object.defineProperty(globalThis,'__souloCompileTampermonkeyRules',{value:function(rules,nextID) {
        const prepared=rules.map(rule=>{
          let pattern=rule.condition?.regexFilter;
          if(typeof pattern!=='string')return rule;
          pattern=pattern.replaceAll('[0-9]{1,9}','[0-9]'+'[0-9]?'.repeat(8))
            .replaceAll('[^/-]{1,1}','[^/-]');
          return {...rule,condition:{...rule.condition,regexFilter:pattern}};
        });
        const compiled=globalThis.__souloExpandTampermonkeyRules(prepared,nextID).map(rule=>{
          let pattern=rule.condition?.regexFilter;
          if(typeof pattern!=='string')return rule;
          // WebKit requires the end anchor outside its surrounding group.
          pattern=pattern.replaceAll('(?:$)','$').replaceAll('($)','$');
          return {...rule,condition:{...rule.condition,regexFilter:pattern}};
        });
        const result=[];
        for(const rule of compiled){
          const priority=rule.priority||1;
          if(rule.action.type==='modifyHeaders'){
            // Generated allow rules must not suppress the publisher's CSP or
            // GM request-header rules, which previously had no allow action.
            result.push({...rule,priority:1000+priority});continue;
          }
          if(rule.action.type!=='redirect'){result.push(rule);continue;}
          const {excludedRequestDomains,...condition}=rule.condition;
          if(excludedRequestDomains?.length&&condition.requestMethods){
            // WebKit cannot compile a method list together with excluded
            // request domains. Express the same exclusion with an allow rule;
            // specific publisher domains retain their higher redirect tier.
            result.push({...rule,priority:priority*4,condition});
            result.push({id:nextID(),priority:priority*4+1,condition:{...condition,requestDomains:excludedRequestDomains},action:{type:'allow'}});
          }else result.push({...rule,priority:priority*4+2});
        }
        return result;
      }});
      Object.defineProperty(globalThis,'__souloTampermonkeyRulePriority',{value:priority=>priority>=1000?priority-1000:priority>=12&&priority<=18?Math.floor(priority/4):priority});
    })();
    """#
    private static let originalHash = "7377109daee3340f6f1f89d06f8099e92583229231b25d0f950653a63fb7dd32"
    private static let originalName = "__soulo_tampermonkey_background_original.js"
    private static let originalEditorHash = "4de33a82e08870c32719de1a578320f50d52760fb219de9b6093fd4d3b4bc9aa"
    private static let originalContentHash = "714e145673e5cc504d140f226e87852fa76eb77231675765aaec872f979b52ce"

    static var supportsIsolatedMode: Bool {
        if #available(iOS 27.2, *) { return true }
        // Keep the content-script mode on the iOS 26 generation. Repeated
        // GitHub translation runs can terminate its WebContent process.
        if #available(iOS 26.0, *) { return false }
        if #available(iOS 18.6, *) { return true }
        return false
    }

    static func isPrepared(in root: URL) -> Bool {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("__soulo_tampermonkey_adapter.json")),
              let state = try? JSONDecoder().decode([String: String].self, from: data) else { return false }
        return state["originalSHA256"] == originalHash
    }

    @discardableResult
    static func prepare(worker: URL, root: URL, manifest: inout [String: Any], allowsUserScripts: Bool) throws -> Bool {
        guard manifest["version"] as? String == "5.5.1", manifest["name"] as? String == "__MSG_extName__",
              let commands = manifest["commands"] as? [String: Any], commands["open-dashboard"] != nil,
              commands["open-new-script"] != nil, worker.lastPathComponent == "background.js" else { return false }
        let backup = root.appendingPathComponent(originalName)
        let stateURL = root.appendingPathComponent("__soulo_tampermonkey_adapter.json")
        let current = try Data(contentsOf: worker)
        let original = (try? Data(contentsOf: backup)) ?? current
        guard SHA256.hash(data: original).map({ String(format: "%02x", $0) }).joined() == originalHash,
              var source = String(data: original, encoding: .utf8) else { return false }
        let defaultRuntime = supportsIsolatedMode && allowsUserScripts ? "userscripts-dynamic" : "content"
        source = source.replacingOccurrences(of: #"runtime_content_mode:"userscripts""#, with: "runtime_content_mode:\"\(defaultRuntime)\"")
            // This verified worker runs as a document on WebKit. Its optional
            // worker probe would log a ReferenceError on every background start.
            .replacingOccurrences(of: #"importScripts("/test.js")"#,
                                  with: #"if(typeof importScripts==="function")importScripts("/test.js")"#)
            .replacingOccurrences(of: #"INTERNAL_PAGE_PROTOCOLS:["chrome-extension:"]"#,
                                  with: #"INTERNAL_PAGE_PROTOCOLS:[new URL(chrome.runtime.getURL("")).protocol]"#)
            // WebKit rejects the publisher's local-file pattern for web menus.
            .replacingOccurrences(of: #"Du=["http://*/*","https://*/*","file://*/*"]"#,
                                  with: #"Du=["http://*/*","https://*/*"]"#)
            .replacingOccurrences(of: "if(!pt)throw new Error(", with: "if(!pt&&!globalThis.__souloWebExtensionStarting)throw new Error(")
            .replacingOccurrences(of: "sendBinary:async e=>{", with: "sendBinary:async e=>{if(typeof globalThis.__souloOffscreenBinary==='function')return (await globalThis.__souloOffscreenBinary(e)).result;")
            // An offscreen blob URL can be unreadable in the background
            // document. Use the publisher's inline transfer for script text,
            // including the previous revision. Saving must not need downloads.
            .replacingOccurrences(of: #"await ro(new Blob([s],{type:"text/javascript"}),ya)"#,
                                  with: #"new Gs({blob:new Blob([s],{type:"text/javascript"})})"#)
            .replacingOccurrences(of: #"await ro(new Blob([e],{type:"text/javascript"}),ya)"#,
                                  with: #"new Gs({blob:new Blob([e],{type:"text/javascript"})})"#)
            .replacingOccurrences(of: "textContent:await new Response(e).text()};n.flags.modification",
                                  with: "textContent:await new Response(e).text()};if(!s.textContent)return t.reject();n.flags.modification")
            .replacingOccurrences(of: "addRules:e,removeRuleIds:t", with: "addRules:globalThis.__souloCompileTampermonkeyRules(e,()=>KA++),removeRuleIds:t")
            .replacingOccurrences(of: "getSessionRules:(...e)=>C.declarativeNetRequest.getSessionRules(...e)",
                with: "getSessionRules:async(...e)=>(await C.declarativeNetRequest.getSessionRules(...e)).map(rule=>({...rule,priority:globalThis.__souloTampermonkeyRulePriority(rule.priority)}))")
            // WebKit grants hosts across ports and rejects ports in patterns.
            // Normalize only this permission query; keep the actual request URL.
            .replacingOccurrences(of: "Hn(t,{\nnopath:!0})", with: "Hn(t,{\nnopath:!0,noport:!0})")
            .replacingOccurrences(of: "C.runtime.onInstalled.addListener(e)", with: "globalThis.__souloAddInstallationListener(e)")
        if defaultRuntime == "content" {
            // The publisher registers both listener pairs even in content mode.
            // Connecting the optional userScripts port without its grant fails at
            // startup. Retain normal runtime listeners and restore the original
            // registrations from the verified backup when the grant changes.
            source = source
                .replacingOccurrences(of: #"C.runtime.onUserScriptConnect?C.runtime.onUserScriptConnect.addListener(e):console.error("chrome.runtime.onUserScriptConnect is not available!"),"#, with: "")
                .replacingOccurrences(of: #"C.runtime.onUserScriptMessage?C.runtime.onUserScriptMessage.addListener(t):console.error("chrome.runtime.onUserScriptMessage is not available!"),"#, with: "")
                .replacingOccurrences(of: "supported:!0,register:(...e)=>C.userScripts.register", with: "supported:!1,register:(...e)=>C.userScripts.register")
        }
        let contentOnly = #"select:[{name:Qr.getMessage("Content_Script"),value:"content"}]"#
        let choices: String
        if supportsIsolatedMode {
            // Use the publisher's dynamic mode and its own isolated registrations.
            choices = allowsUserScripts
                ? #"select:[{name:Qr.getMessage("Content_Script"),value:"content"},{name:Qr.getMessage("UserScripts_API_Dynamic"),value:"userscripts-dynamic"}]"#
                : contentOnly
            // The Chrome static registration mode was never available in WebKit.
            let migratedModes = allowsUserScripts ? "n[e]==='userscripts'" : "(n[e]==='userscripts'||n[e]==='userscripts-dynamic')"
            source = source.replacingOccurrences(of: "return n instanceof Object||(n={}),void 0!==(t=n[e])?t:",
                with: "return n instanceof Object||(n={}),e==='runtime_content_mode'&&\(migratedModes)?'\(defaultRuntime)':void 0!==(t=n[e])?t:")
            if allowsUserScripts {
                // Greasy Fork 435208 only needs the DOM and its granted GM APIs.
                // Preserve page-world requests and the website's CSP.
                source = source.replacingOccurrences(of: #"const a="raw"===t||null===t,c="JavaScript"===t"#,
                    with: #"if(null===t&&e.script?.namespace==='https://github.com/maboloshi/github-chinese'&&wn.values.sandbox_mode==='default'&&wn.values.runtime_content_mode==='userscripts-dynamic'){r.push(e);return}const a="raw"===t||null===t,c="JavaScript"===t"#)
                    .replacingOccurrences(of: #"4jtg2+${E()}"#, with: #"4jtg2+${E()}+soulo1"#)
            }
        } else {
            choices = contentOnly
            source = source.replacingOccurrences(of: "An=e=>{let t,n=",
                with: "An=e=>{if(e==='runtime_content_mode')return 'content';let t,n=")
        }
        let start = #"select:"content"!=wn.values.runtime_content_mode?"#
        if let first = source.range(of: start), let end = source.range(of: ",\nvalue:wn.values.runtime_content_mode", range: first.upperBound..<source.endIndex)
            ?? source.range(of: ",value:wn.values.runtime_content_mode", range: first.upperBound..<source.endIndex) {
            source.replaceSubrange(first.lowerBound..<end.lowerBound, with: choices)
        }
        let patched = Data(("globalThis.__souloWebExtensionStarting=true;try{\n" + source + "\n}finally{globalThis.__souloWebExtensionStarting=false;}\n").utf8)
        // Preserve an extension package that somebody has edited after preparation.
        let previous = (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        let currentHash = SHA256.hash(data: current).map({ String(format: "%02x", $0) }).joined()
        guard current == original || current == patched || previous?["preparedSHA256"] == currentHash else { return false }
        try prepareEditor(in: root)
        try prepareTabInfoRetries(in: root)
        if !FileManager.default.fileExists(atPath: backup.path) { try original.write(to: backup, options: .atomic) }
        try patched.write(to: worker, options: .atomic)
        try JSONEncoder().encode(["originalSHA256": originalHash,
            "preparedSHA256": SHA256.hash(data: patched).map({ String(format: "%02x", $0) }).joined()])
            .write(to: stateURL, options: .atomic)
        manifest["content_scripts"] = contentScripts(from: manifest["content_scripts"] as? [[String: Any]] ?? [])
        manifest["permissions"] = (manifest["permissions"] as? [String] ?? []).filter { $0 != "userScripts" }
        var optional = manifest["optional_permissions"] as? [String] ?? []
        optional.removeAll { $0 == "userScripts" }
        if supportsIsolatedMode { optional.append("userScripts") }
        manifest["optional_permissions"] = optional
        return true
    }

    static func contentScripts(from existing: [[String: Any]]) -> [[String: Any]] {
        let files = ["page.js", "content.js"]
        let registration: [String: Any] = [
            "js": files, "matches": ["<all_urls>"], "all_frames": true, "run_at": "document_start"
        ]
        // Preparation prepends Soulo helpers. Match both forms when reopening
        // an installed package and keep the first registration in its original position.
        var hasPublisherScripts = false
        var keptRegistration = false
        var scripts = existing.filter { entry in
            guard let js = entry["js"] as? [String] else { return true }
            let publisherFiles = js.filter {
                $0 != WebExtensionPackagePreparer.nativeBindingsFilename && $0 != WebExtensionPackagePreparer.idleCallbacksFilename
            }
            guard publisherFiles == files else { return true }
            // A customized match scope must not acquire an extra all-URLs registration.
            hasPublisherScripts = true
            var normalized = entry
            normalized["js"] = files
            guard (normalized as NSDictionary).isEqual(to: registration) else { return true }
            guard !keptRegistration else { return false }
            keptRegistration = true
            return true
        }
        if !hasPublisherScripts { scripts.append(registration) }
        return scripts
    }

    private static func prepareTabInfoRetries(in root: URL) throws {
        let url = root.appendingPathComponent("content.js")
        guard let data = try? Data(contentsOf: url),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == originalContentHash,
              var source = String(data: data, encoding: .utf8) else { return }
        // WebKit may return a port and immediately disconnect it while the background
        // is starting. Use the publisher's existing 100 ms retry delay for this case too.
        for retry in ["Rs()", "Ps(e)"] {
            let callbacks = "t.onDisconnect.addListener((()=>{\(retry)})),t.onError.addListener((()=>{try{t.disconnect()}catch(e){}\(retry)}))"
            guard let range = source.range(of: callbacks) else { return }
            source.replaceSubrange(range, with: callbacks.replacingOccurrences(of: retry, with: "no(()=>\(retry),100)"))
        }
        try Data(source.utf8).write(to: url, options: .atomic)
    }

    private static func prepareEditor(in root: URL) throws {
        let url = root.appendingPathComponent("extension.js")
        guard let data = try? Data(contentsOf: url),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == originalEditorHash,
              var source = String(data: data, encoding: .utf8),
              let defaultVersion = source.range(of: "Ui=Li>=94?2022") else { return }
        // The editor derives its ECMAScript version from the Chromium user agent.
        // With WebKit, use the same default as current Chromium.
        source.replaceSubrange(defaultVersion, with: "Ui=Li===void 0?2022:Li>=94?2022")
        try Data(source.utf8).write(to: url, options: .atomic)
    }
}
