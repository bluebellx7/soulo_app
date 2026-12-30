import Foundation
import AVFAudio
import UserNotifications
import WebKit
import zlib
import JavaScriptCore
import CryptoKit
import Security

/// Converts store packages into a private resource directory and installs a
/// small compatibility layer before an extension's own background code runs.
/// WebKit remains the extension engine; this only fills APIs that have a safe,
/// native iOS equivalent.
enum WebExtensionPackagePreparer {
    static let preparedResourceName = "Extension"
    private static let requiredWebRequestKey = "__soulo_required_web_request"
    static let managedPermissionNames = ["downloads", "offscreen", "userScripts", "proxy", "bookmarks", "identity", "history", "notifications", "fontSettings"]
    static var compatibilitySourceForTesting: String { nativeBindingsJavaScript() + compatibilityBridgeJavaScript }
    static var nativeBindingsSourceForTesting: String { nativeBindingsJavaScript() }
    static var mediaLayoutSourceForTesting: String { ExtensionMediaLayoutScript.javaScript }

    /// Some published manifests and locale files contain line comments. Keep the strict JSON
    /// fast path and the original bytes used for publisher fingerprints.
    private static func parsePackageJSON(_ data: Data) -> (object: [String: Any], normalized: Bool)? {
        if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return (object, false)
        }
        guard data.range(of: Data("//".utf8)) != nil else { return nil }
        // Replace comments with whitespace so separated tokens cannot be
        // concatenated into a different value. Never strip URL or string data.
        var bytes = Array(data)
        var index = 0
        var quoted = false
        while index < bytes.count {
            if quoted && bytes[index] == 0x5c { // escaped byte
                index += 2
            } else if bytes[index] == 0x22 {
                quoted.toggle()
                index += 1
            } else if !quoted, bytes[index] == 0x2f, index + 1 < bytes.count, bytes[index + 1] == 0x2f {
                while index < bytes.count, bytes[index] != 0x0a, bytes[index] != 0x0d {
                    bytes[index] = 0x20
                    index += 1
                }
            } else {
                index += 1
            }
        }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [String: Any] else { return nil }
        return (object, true)
    }

    // Run once in the prepared install copy. A single broken translation can
    // leave the popup entirely blank even when the default locale is valid.
    private static func prepareMessageCatalogs(in root: URL) throws {
        let locales = root.appendingPathComponent("_locales", isDirectory: true)
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: locales, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return }
        let marker = Data("//".utf8)
        for folder in folders {
            try Task.checkCancellation()
            let file = folder.appendingPathComponent("messages.json")
            guard let properties = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  properties.isRegularFile == true, let bytes = properties.fileSize, bytes <= 512 * 1024,
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe),
                  data.range(of: marker) != nil,
                  let parsed = parsePackageJSON(data), parsed.normalized else { continue }
            try JSONSerialization.data(withJSONObject: parsed.object, options: [.sortedKeys])
                .write(to: file, options: .atomic)
        }
    }

    static func containsWebExtensionManifest(inZIP fileURL: URL) -> Bool {
        guard let archive = try? Data(contentsOf: fileURL, options: .alwaysMapped),
              let data = try? SafeZIPExtractor.rootManifest(in: archive),
              let manifest = parsePackageJSON(data)?.object,
              let manifestVersion = manifest["manifest_version"] as? Int,
              [2, 3].contains(manifestVersion),
              let name = manifest["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let version = manifest["version"] as? String, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return true
    }

    @MainActor
    static func refreshInstalledExtensionIdentity(in root: URL, id: UUID, storeIdentifier: String?) throws {
        let file = root.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: file),
              let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              ((manifest["permissions"] as? [String] ?? []) + (manifest["optional_permissions"] as? [String] ?? [])).contains("identity") else { return }
        if #available(iOS 18.4, *) {
            try WebExtensionIdentity.install(in: root, id: id, storeIdentifier: storeIdentifier)
        }
    }

    static func prepare(sourceURL: URL, in installDirectory: URL, reusingInstalledResources: Bool = false,
                        retainLocalArchive: Bool = false) async throws -> URL {
        let destination = installDirectory.appendingPathComponent(
            preparedResourceName,
            isDirectory: true
        )
        if sourceURL.standardizedFileURL == destination.standardizedFileURL {
            try await installCompatibilityLayer(in: destination, reusingInstalledResources: reusingInstalledResources)
            return destination
        }

        let fileManager = FileManager.default
        try? fileManager.removeItem(at: destination)
        var preparationStage = "source"
        do {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory) else {
                throw BrowserExtensionError.invalidExtension
            }
            if isDirectory.boolValue {
                preparationStage = "directory-copy"
                try fileManager.copyItem(at: sourceURL, to: destination)
            } else {
                preparationStage = "archive-read"
                let packageData = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
                BrowserStartupTrace.mark("extension_archive_read", detail: "bytes=\(packageData.count)")
                preparationStage = "archive-envelope"
                let zipData = try zipPayload(from: packageData)
                BrowserStartupTrace.mark("extension_archive_payload", detail: "bytes=\(zipData.count)")
                preparationStage = "archive-extraction"
                try SafeZIPExtractor.extract(zipData, to: destination)
                // Store a small original beside this version, outside WebKit's
                // served resources. Failure to retain it must not block installation.
                if retainLocalArchive && zipData.count <= CloudExtension.packageLimit {
                    let copy = installDirectory.appendingPathComponent(CloudExtension.archiveName)
                    try? zipData.write(to: copy, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }
            preparationStage = "compatibility"
            try await installCompatibilityLayer(in: destination, reusingInstalledResources: reusingInstalledResources)
            return destination
        } catch {
            BrowserStartupTrace.mark("extension_prepare_failure", detail: preparationStage + ":" + String(describing: error))
            try? fileManager.removeItem(at: destination)
            if error is CancellationError || error is WebExtensionInstallationFailure { throw error }
            throw WebExtensionInstallationFailure(stage: .package, underlying: error)
        }
    }

    static func installCompatibilityLayer(
        in resourceDirectory: URL, reusingInstalledResources: Bool = true, allowsUserScripts: Bool = false
    ) async throws {
        try validateResourceTree(in: resourceDirectory)
        let manifestURL = resourceDirectory.appendingPathComponent("manifest.json")
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let parsed = parsePackageJSON(manifestData)
        else {
            throw WebExtensionInstallationFailure(stage: .manifest, underlying: BrowserExtensionError.invalidExtension)
        }
        var manifest = parsed.object
        if !reusingInstalledResources, manifest["default_locale"] is String {
            try prepareMessageCatalogs(in: resourceDirectory)
        }
        // Some Firefox packagers serialize optional defaults as empty
        // containers. WebKit diagnoses them even though they declare nothing.
        if let scripts = manifest["content_scripts"] as? [Any], scripts.isEmpty {
            manifest.removeValue(forKey: "content_scripts")
        }
        if manifest["manifest_version"] as? Int == 3,
           let policy = manifest["content_security_policy"] as? [String: Any], policy.isEmpty {
            manifest.removeValue(forKey: "content_security_policy")
        }
        narrowSearchHostGlobs(in: &manifest)
        selectPackagedEventPage(in: resourceDirectory, manifest: &manifest)
        try requireBackgroundFiles(in: manifest, root: resourceDirectory)
        let manifestKey = reviewedManifestKey(manifestData, version: manifest["version"] as? String)
        let review = manifestKey.flatMap { reviewedPrograms[$0] }
        try prepareFirefoxBackground(in: resourceDirectory, manifest: &manifest,
                                     rule: review?.prepareFirefoxBackground, key: manifestKey)
        try prepareSearchProvider(in: resourceDirectory, manifest: &manifest)
        if let rule = review?.prepareDesktopTools, let manifestKey,
           try rule.matches(in: resourceDirectory, manifestKey: manifestKey) {
            try prepareDesktopTools(in: resourceDirectory, rule: rule, manifest: &manifest)
        }
        if manifestKey == searchByImageManifest {
            try prepareSearchByImage(in: resourceDirectory)
        }
        try prepareCookieList(in: resourceDirectory, manifestData: manifestData)
        removeEmptyActionShortcut(from: &manifest)
        try prepareCircleSettings(in: resourceDirectory, manifest: manifest)
        if !reusingInstalledResources { manifest.removeValue(forKey: requiredWebRequestKey) }

        // Earlier builds hosted all module backgrounds as pages. Restore the
        // publisher's worker for 1Password, which uses the worker Clients API.
        if let background = manifest["background"] as? [String: Any],
           (background["scripts"] as? [String])?.last == "background/__soulo_webextension_background_v4.js",
           prefersOnePasswordWorker(resourceDirectory.appendingPathComponent("background/background.js"), manifest: manifest) {
            manifest["background"] = ["service_worker": "background/background.js", "type": "module"]
        }
        try prepareOnePasswordSetup(in: resourceDirectory, manifest: manifest)

        // A declarative Chrome panel can use the same native presentation as
        // extension popups on iPhone. Preserve any publisher-supplied popup.
        let panelFallbackMarker = resourceDirectory.appendingPathComponent("__soulo_synthesized_panel_popup")
        // SingleFile uses the toolbar click to save. Assigning its optional
        // task list as a popup suppresses action.onClicked in WebKit.
        if usesSingleFileSaveAction(in: resourceDirectory, manifest: manifest) {
            try prepareSingleFileControllerHook(in: resourceDirectory)
            if reusingInstalledResources, FileManager.default.fileExists(atPath: panelFallbackMarker.path),
               var action = manifest["action"] as? [String: Any],
               action["default_popup"] as? String == "src/ui/pages/panel.html" {
                action.removeValue(forKey: "default_popup")
                manifest["action"] = action
                try FileManager.default.removeItem(at: panelFallbackMarker)
            }
        } else if let panel = manifest["side_panel"] as? [String: Any],
           let path = panel["default_path"] as? String,
           var action = manifest["action"] as? [String: Any],
           (action["default_popup"] as? String)?.isEmpty != false,
           let page = try? resourceURL(path, in: resourceDirectory),
           ["html", "htm"].contains(page.pathExtension.lowercased()),
           (try? page.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            action["default_popup"] = String(path.drop(while: { $0 == "/" }))
            manifest["action"] = action
            try Data().write(to: panelFallbackMarker, options: .atomic)
        }
        let externalMessaging = publisherUsesAPI(
            ["onMessageExternal", "sendMessage"], in: resourceDirectory
        )
        let nativeBindings = nativeBindingsJavaScript(
            synthesizedPanelPopup: FileManager.default.fileExists(atPath: panelFallbackMarker.path)
        ) + (externalMessaging ? WebExtensionExternalMessagingScript.source : "")

        // Chrome's explicit wildcard ports are not portable to WebKit.
        // Omitting the port already matches every port; fixed ports stay intact.
        if var external = manifest["externally_connectable"] as? [String: Any],
           let matches = external["matches"] as? [String] {
            let normalized = matches.map(normalizeWildcardPort)
            if normalized != matches {
                external["matches"] = normalized
                manifest["externally_connectable"] = external
            }
        }

        // Chrome's <all_urls> already covers permitted file URLs. WebKit can
        // reject a resource entry that also lists the explicit file pattern.
        // Keep file-only entries and all other resource scopes intact.
        // https://developer.chrome.com/docs/extensions/develop/concepts/match-patterns#special-cases
        if let resources = manifest["web_accessible_resources"] as? [[String: Any]] {
            manifest["web_accessible_resources"] = resources.map { entry in
                guard let matches = entry["matches"] as? [String],
                      matches.contains("<all_urls>"), matches.contains("file:///*") else { return entry }
                var entry = entry
                entry["matches"] = matches.filter { $0 != "file:///*" }
                return entry
            }
        }

        // Chrome uses its host grants for redirects and header rewrites.
        // WebKit additionally requires this permission, which is reviewed
        // with the same manifest and still subject to the user's site grants.
        if var permissions = manifest["permissions"] as? [String],
           permissions.contains("declarativeNetRequest"),
           (manifest["host_permissions"] as? [String])?.isEmpty == false,
           !permissions.contains("declarativeNetRequestWithHostAccess"),
           (manifest["optional_permissions"] as? [String])?.contains("declarativeNetRequestWithHostAccess") != true {
            permissions.append("declarativeNetRequestWithHostAccess")
            manifest["permissions"] = permissions
        }
        try protectLocalExtensionResources(in: resourceDirectory, manifest: &manifest)

        try WebExtensionSimpleGestureAdapter.prepare(in: resourceDirectory, manifest: manifest)
        try WebExtensionViolentmonkeyAdapter.prepare(in: resourceDirectory, manifest: manifest, generatedScripts: [
            nativeBindingsFilename, ExtensionFrameMessagingScript.documentFilename, "__soulo_webextension_compatibility.js"
        ])
        _ = try WebExtensionTYTYAdapter.prepare(in: resourceDirectory, manifest: &manifest)
        var needsUTF8EventPage = false
        var usesFloccusPage = false
        var adaptedTampermonkey = false
        if let background = manifest["background"] as? [String: Any],
           let worker = background["service_worker"] as? String,
           (background["type"] as? String)?.lowercased() != "module" {
            let original = try originalWorkerURL(worker, isModule: false, in: resourceDirectory)
            try repairImageyePopupSelection(worker: original, manifest: manifest)
            if #available(iOS 27, *), WebExtensionAdGuardAdapter.canHostAsPage(
                in: resourceDirectory, worker: original, manifest: manifest
            ) {
                // These bundled workers exceed the classic retry parser's size
                // limit. Keep the publisher's script and the normal permission gate.
                manifest["background"] = ["scripts": [WebExtensionAdGuardAdapter.entry], "persistent": false]
            } else if let page = try await publisherEventPage(in: resourceDirectory, worker: original, manifest: manifest) {
                manifest["background"] = ["scripts": page.scripts, "persistent": false]
                needsUTF8EventPage = page.utf8
                usesFloccusPage = page.isFloccus
            } else if let scripts = verifiedEventPageScripts(in: resourceDirectory, worker: original, manifest: manifest)
                ?? WebExtensionQuickSnipAdapter.eventPageScripts(worker: original, manifest: manifest) {
                if scripts.last == "abp-background.js" { try prepareAdBlockBackground(in: original) }
                let isAdblockPlus = scripts == ["polyfill.js", "background.js"]
                if isAdblockPlus { try prepareAdblockPlusBackground(in: original) }
                manifest["background"] = ["scripts": scripts, "persistent": false]
                // Declare the publisher's UTF-8 encoding in the event page.
                // https://html.spec.whatwg.org/multipage/semantics.html#attr-meta-charset
                needsUTF8EventPage = scripts == ["background/index.js"]
                    || scripts.last == "src/service_worker.js" || scripts.last == "abp-background.js"
                    || scripts.last == "backgrounds/delivery.bundle.js" || isAdblockPlus
            } else {
                adaptedTampermonkey = try WebExtensionTampermonkeyAdapter.prepare(
                    worker: original, root: resourceDirectory, manifest: &manifest, allowsUserScripts: allowsUserScripts
                )
                if !adaptedTampermonkey {
                    try await installClassicBackground(in: resourceDirectory, worker: original, manifest: &manifest)
                }
            }
        } else if let background = manifest["background"] as? [String: Any],
                  (background["scripts"] as? [String])?.last == "background.js",
                  WebExtensionTampermonkeyAdapter.isPrepared(in: resourceDirectory) {
            let worker = resourceDirectory.appendingPathComponent("background.js")
            _ = try WebExtensionTampermonkeyAdapter.prepare(worker: worker, root: resourceDirectory,
                                                           manifest: &manifest, allowsUserScripts: allowsUserScripts)
        } else if let background = manifest["background"] as? [String: Any],
                  (background["scripts"] as? [String])?.last == "src/service_worker.js",
                  let worker = try? resourceURL("src/service_worker.js", in: resourceDirectory),
                  verifiedEventPageScripts(in: resourceDirectory, worker: worker, manifest: manifest) != nil {
            // Migrate the implicit event page from an earlier Soulo build.
            needsUTF8EventPage = true
        } else if (manifest["background"] as? [String: Any])?["scripts"] as? [String] == [bitwardenEventPageScript] {
            needsUTF8EventPage = true
        }
        // Check the final list too. A valid entry point does not imply that
        // every file in an event page is present.
        try requireBackgroundFiles(in: manifest, root: resourceDirectory)
        try WebExtensionScriptCatAdapter.prepare(in: resourceDirectory, manifest: &manifest)
        try prepareLinerStartup(in: resourceDirectory, manifest: manifest)
        try prepareCatCatch(in: resourceDirectory, manifest: manifest)
        if #available(iOS 27, *) {
            try prepareNextAITranslatorPorts(in: resourceDirectory, manifest: manifest)
            try prepareImmersiveTranslateMenus(in: resourceDirectory, manifest: manifest)
            try prepareUBOLiteFrameStyles(in: resourceDirectory, manifest: manifest)
        }
        try prepareCookieEditor(in: resourceDirectory, manifest: manifest)
        try prepareMobileStoreScripts(in: resourceDirectory, manifest: &manifest)
        try prepareLiveCaptions(in: resourceDirectory, manifest: manifest)
        try prepareKeepaCookieChanges(in: resourceDirectory, manifest: manifest)
        try prepareGrammarly(in: resourceDirectory, manifest: manifest)
        try prepareBitwardenPopup(in: resourceDirectory, manifest: manifest)
        try WebExtensionGoFullPageAdapter.prepare(in: resourceDirectory, manifest: &manifest)
        try installNativeBindings(nativeBindings, in: resourceDirectory, manifest: &manifest)
        if externalMessaging {
            var permissions = manifest["permissions"] as? [String] ?? []
            if !permissions.contains("nativeMessaging") {
                permissions.append("nativeMessaging")
                manifest["permissions"] = permissions
            }
        }
        let permissions = (manifest["permissions"] as? [String]) ?? []
        let declaredPermissions = permissions + (manifest["optional_permissions"] as? [String] ?? [])
        let needsNotifications = declaredPermissions.contains("notifications")
        let needsOffscreen = declaredPermissions.contains("offscreen")
        let needsDownloads = declaredPermissions.contains("downloads")
        let needsUserScripts = declaredPermissions.contains("userScripts")
        let needsProxy = declaredPermissions.contains("proxy")
        let hasRequiredHosts = (manifest["host_permissions"] as? [String])?.isEmpty == false
            || permissions.contains { $0 == "<all_urls>" || $0.contains("://") }
        let needsTabMetadata = declaredPermissions.contains("tabs") && !hasRequiredHosts
        let needsNativeBridge = needsNotifications || needsOffscreen || needsDownloads || needsUserScripts
            || needsProxy || needsTabMetadata || declaredPermissions.contains("bookmarks")
            || declaredPermissions.contains("identity") || declaredPermissions.contains("history")
            || declaredPermissions.contains("fontSettings") || manifest["commands"] != nil
        let needsBadgeColors = !needsNativeBridge && (manifest["action"] != nil || manifest["browser_action"] != nil)
            && publisherUsesAPI(["setBadgeTextColor", "getBadgeTextColor"], in: resourceDirectory)
        if needsDownloads || needsUserScripts || manifest["commands"] != nil || needsNotifications || needsOffscreen {
            try Data("<!doctype html><meta charset='utf-8'><title>Download</title>".utf8)
                .write(to: resourceDirectory.appendingPathComponent(WebExtensionDownloadsScript.helperFilename), options: .atomic)
        }
        guard needsNativeBridge || needsBadgeColors else {
            try prepareUTF8BackgroundPage(in: resourceDirectory, manifest: &manifest, force: needsUTF8EventPage)
            // Plain packages need no manifest rewrite. Preserve their original
            // bytes while still persisting actual worker/port migrations.
            if parsed.normalized || !(manifest as NSDictionary).isEqual(parsed.object as NSDictionary) {
                try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
                    .write(to: manifestURL, options: .atomic)
            }
            return
        }

        var updatedPermissions = permissions
        if !updatedPermissions.contains("nativeMessaging") {
            updatedPermissions.append("nativeMessaging")
            manifest["permissions"] = updatedPermissions
        }

        let compatibilityFilename = "__soulo_webextension_compatibility.js"
        let compatibilityURL = resourceDirectory.appendingPathComponent(compatibilityFilename)
        // Extensions probe the synchronous API surface before subscribing. A
        // declared optional permission alone does not grant the native channel.
        let bridge = !allowsUserScripts && hasOptionalUserScripts(in: manifest)
            ? bridgeWithoutUserScripts : compatibilityBridgeJavaScript
        try Data((nativeBindings + bridge + WebExtensionFastStreamSourceAdapter.source(in: resourceDirectory)).utf8).write(to: compatibilityURL, options: .atomic)

        if var background = manifest["background"] as? [String: Any] {
            if let serviceWorker = background["service_worker"] as? String {
                let isModule = (background["type"] as? String)?.lowercased() == "module"
                let workerURL = try originalWorkerURL(serviceWorker, isModule: isModule, in: resourceDirectory)
                let root = resourceDirectory.resolvingSymlinksInPath().standardizedFileURL
                let relativeDirectory = String(workerURL.deletingLastPathComponent().path.dropFirst(root.path.count))
                    .split(separator: "/").map(String.init)
                let wrapperName = (relativeDirectory + ["__soulo_webextension_background_v4.js"]).joined(separator: "/")
                let compatibilityImport = relativeDirectory.isEmpty ? "./\(compatibilityFilename)"
                    : String(repeating: "../", count: relativeDirectory.count) + compatibilityFilename
                let frameImport = relativeDirectory.isEmpty ? "./" + ExtensionFrameMessagingScript.backgroundFilename
                    : String(repeating: "../", count: relativeDirectory.count) + ExtensionFrameMessagingScript.backgroundFilename
                var imports = [compatibilityImport, frameImport]
                if needsDownloads && !isModule {
                    imports.append(String(repeating: "../", count: relativeDirectory.count) + WebExtensionBlobScript.backgroundFilename)
                }
                imports.append("./" + workerURL.lastPathComponent)
                let quoted = imports.map { "\"" + javaScriptString($0) + "\"" }
                let wrapper = isModule ? quoted.map { "import \($0);\n" }.joined()
                    : "importScripts(\(quoted.joined(separator: ", ")));\n"
                try Data(wrapper.utf8).write(
                    to: try resourceURL(wrapperName, in: resourceDirectory),
                    options: .atomic
                )
                if isModule && !prefersOnePasswordWorker(workerURL, manifest: manifest) {
                    // WebKit supports nonpersistent module event pages. Keep
                    // the publisher's import graph intact while avoiding a
                    // restored worker registration with stale listeners.
                    background = ["scripts": [wrapperName], "type": "module", "persistent": false]
                } else if adaptedTampermonkey {
                    // The verified publisher program also runs in a document.
                    // Avoid waiting on WebKit's stalled service-worker startup.
                    background = ["scripts": [compatibilityFilename,
                        (relativeDirectory + [workerURL.lastPathComponent]).joined(separator: "/")], "persistent": false]
                } else {
                    background["service_worker"] = wrapperName
                }
            } else if var scripts = background["scripts"] as? [String],
                      !scripts.contains(compatibilityFilename) {
                for script in scripts { _ = try resourceURL(script, in: resourceDirectory) }
                scripts.insert(compatibilityFilename, at: 0)
                background["scripts"] = scripts
            }
            manifest["background"] = background
        }

        for page in extensionPages(in: manifest) {
            try injectCompatibilityScript(
                filename: compatibilityFilename,
                into: try resourceURL(page, in: resourceDirectory)
            )
        }
        if let files = FileManager.default.enumerator(at: resourceDirectory, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let page as URL in files where ["html", "htm"].contains(page.pathExtension.lowercased()) {
                try injectCompatibilityScript(filename: compatibilityFilename, into: page)
            }
        }

        if needsDownloads { try installBlobBackground(nativeBindings, in: resourceDirectory, manifest: &manifest) }
        try prepareUTF8BackgroundPage(in: resourceDirectory, manifest: &manifest, force: needsUTF8EventPage)
        // UI resources are independent of the worker graph and the identity permission.
        if usesFloccusPage || WebExtensionFloccusAdapter.isPrepared(in: resourceDirectory, manifest: manifest) {
            var pages = Set(optionPageReferences(in: manifest))
            if let popup = (manifest["action"] as? [String: Any])?["default_popup"] as? String,
               !popup.isEmpty { pages.insert(popup) }
            for reference in pages {
                let file = try resourceURL(reference, in: resourceDirectory)
                try WebExtensionFloccusAdapter.prepareLayout(in: resourceDirectory, file: file)
            }
        }
        let updatedManifest = try JSONSerialization.data(
            withJSONObject: manifest,
            options: [.prettyPrinted, .sortedKeys]
        )
        try updatedManifest.write(to: manifestURL, options: .atomic)
    }

    private static func publisherUsesAPI(_ apiNames: [String], in root: URL) -> Bool {
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return false }
        let scriptExtensions: Set<String> = ["js", "mjs", "cjs", "html", "htm"]
        let names = apiNames.map { Data($0.utf8) }
        for case let file as URL in files where scriptExtensions.contains(file.pathExtension.lowercased()) {
            guard !file.lastPathComponent.hasPrefix("__soulo_"),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let source = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
            if names.contains(where: { source.range(of: $0) != nil }) { return true }
        }
        return false
    }

    static func prepareClassicBackgroundRetry(in root: URL) async throws -> Data? {
        let manifestURL = root.appendingPathComponent("manifest.json")
        let backup = try Data(contentsOf: manifestURL)
        guard var manifest = try JSONSerialization.jsonObject(with: backup) as? [String: Any],
              let background = manifest["background"] as? [String: Any],
              let worker = background["service_worker"] as? String else { return nil }
        let isModule = (background["type"] as? String)?.lowercased() == "module"
        let original = try originalWorkerURL(worker, isModule: isModule, in: root)
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard original.path.hasPrefix(base) else { return nil }
        let entry = String(original.path.dropFirst(base.count))
        if isModule {
            manifest["background"] = ["scripts": [entry], "type": "module", "persistent": false]
        } else if let adapted = try prepareBitwardenEventPage(in: root, worker: original, entry: entry, manifest: manifest) {
            manifest["background"] = ["scripts": [adapted], "persistent": false]
        } else if let adapted = try prepareVerifiedEventPageRetry(in: root, worker: original, entry: entry, manifest: manifest) {
            manifest["background"] = ["scripts": [adapted], "persistent": false]
        } else {
            let source = try String(contentsOf: original, encoding: .utf8)
            guard source.utf8.count <= 8_000_000 else { return nil }
            let parser = try await WebExtensionSourceAnalyzer(function: WebExtensionClassicImports.javaScript)
            if let imports = try await parser.analyze(source, as: [String].self), imports.isEmpty {
                manifest["background"] = ["scripts": [entry], "persistent": false]
            } else {
                try await installClassicBackground(in: root, worker: original, manifest: &manifest, allowsGuardedRetry: true)
                guard (manifest["background"] as? [String: Any])?["scripts"] != nil else { return nil }
            }
        }
        try Task.checkCancellation()
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: manifestURL, options: .atomic)
        return backup
    }

    // Only reached after native worker startup failed. Do not relax the generic
    // parser's rejection of worker globals for unknown programs.
    private static func prepareVerifiedEventPageRetry(in root: URL, worker: URL, entry: String,
                                                       manifest: [String: Any]) throws -> String? {
        guard manifest["manifest_version"] as? Int == 3 else { return nil }
        switch entry {
        case "main_compiled.js":
            // Google Translate only uses Clients to look for its own offscreen
            // document. Query the same permission-checked host from the event page.
            guard (manifest["permissions"] as? [String])?.contains("offscreen") == true,
                  let bytes = try? Data(contentsOf: worker, options: .mappedIfSafe),
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
                    == "96eac93a0f13be20a8325a1fd13b1874667e82f7344608581947a5230b1aaf48",
                  let start = bytes.range(of: Data("function hasDocument(){".utf8)),
                  let end = bytes.range(of: Data("function setupOffscreenDocument(".utf8),
                                        in: start.upperBound..<bytes.endIndex) else { return nil }
            let name = "__soulo_translate_background.js"
            try writePatchedScript(bytes, replacing: start.lowerBound..<end.lowerBound,
                                   with: "function hasDocument(){return chrome.offscreen.hasDocument()}\n",
                                   to: root.appendingPathComponent(name))
            return name
        case "background/index.js":
            // Dark Reader's local variable named caches is not the Worker CacheStorage API.
            guard let bytes = try? Data(contentsOf: worker, options: .mappedIfSafe),
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
                    == "0d6d19b154983aca65dc19c6412ce995391595e070ab943a0d0acc8c3f5d97c8" else { return nil }
            return entry
        default: return nil
        }
    }

    private static func prepareBitwardenEventPage(in root: URL, worker: URL, entry: String,
                                                   manifest: [String: Any]) throws -> String? {
        guard entry == "background.js",
              (manifest["action"] as? [String: Any])?["default_popup"] as? String == "popup/index.html",
              let bytes = try? Data(contentsOf: worker, options: .mappedIfSafe),
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
                == "3a7bd6e9019a319dc252f91de02bec28f269bf8240d0196bcca25d657285dd04",
              let source = String(data: bytes, encoding: .utf8),
              let loader = source.range(of: "i.f.i=(t,r)=>{e[t]||importScripts(i.p+i.u(t))};") else { return nil }
        // Keep the publisher's Wasm selection. Load its packaged chunks with
        // same-origin scripts when WebKit has to run the worker as a page.
        let replacement = #"""
        const loadingChunks=new Map();
        i.f.i=(t,r)=>{
          if(e[t])return;
          if(t!==685&&t!==916){
            r.push(Promise.reject(new Error("Unexpected Bitwarden background chunk")));
            return;
          }
          let pending=loadingChunks.get(t);
          if(!pending){
            pending=new Promise((resolve,reject)=>{
              const script=document.createElement("script");
              script.src=chrome.runtime.getURL(i.u(t));
              script.onload=()=>{script.remove();e[t]?resolve():reject(new Error("Bitwarden chunk did not register"));};
              script.onerror=()=>{script.remove();reject(new Error("Could not load Bitwarden chunk"));};
              document.head.append(script);
            }).finally(()=>loadingChunks.delete(t));
            loadingChunks.set(t,pending);
          }
          r.push(pending);
        };
        """#
        let adapted = bitwardenEventPageScript
        let updated = source.replacingCharacters(in: loader, with: replacement)
        try Data(bitwardenWebKitDeviceDetection(updated).utf8)
            .write(to: root.appendingPathComponent(adapted), options: .atomic)
        return adapted
    }

    private static func prepareBitwardenPopup(in root: URL, manifest: [String: Any]) throws {
        guard (manifest["action"] as? [String: Any])?["default_popup"] as? String == "popup/index.html" else { return }
        let file = root.appendingPathComponent("popup/main.js")
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
                == "022e6b931e5704a04f476650b79f5f2c82ba4adeb59d314ba848440f1aae74c9",
              let source = String(data: data, encoding: .utf8) else { return }
        try Data(bitwardenWebKitDeviceDetection(source).utf8).write(to: file, options: .atomic)
    }

    private static func bitwardenWebKitDeviceDetection(_ source: String) -> String {
        // WebKit extension views can omit the Safari product token. The
        // publisher's Safari classifier is the matching device type here.
        source.replacingOccurrences(
            of: #"&&-1!==navigator.userAgent.indexOf(" Safari/")}static safariVersion"#,
            with: #"&&(-1!==navigator.userAgent.indexOf(" Safari/")||location.protocol==="webkit-extension:")}static safariVersion"#
        )
    }

    private static let bitwardenEventPageScript = "__soulo_bitwarden_background.js"

    // Accept the publisher worker and the prepared copy on subsequent loads.
    private static let onePasswordWorkerHashes: Set<String> = [
        "9e47f906215f6bede6c1b90f50ae314d5c3eb1912726e104b3da8eaa3ee0898a",
        "61db4fc02ab5d415dc6127b054ff4cf81d24da9d1f1697f524ef31e85c7a8f8b",
        "d5e17d26b69234404f52948072a362b50f320956cf3a056cf0112f5781ab07a9",
        "8a694a4dd7083a54dfe5f52337df0f9639b9b8458e042023e572a9170875d6ed",
    ]

    private static func prefersOnePasswordWorker(_ worker: URL, manifest: [String: Any]) -> Bool {
        guard worker.lastPathComponent == "background.js",
              (manifest["action"] as? [String: Any])?["default_popup"] as? String == "popup/index.html",
              let bytes = try? Data(contentsOf: worker, options: .mappedIfSafe) else { return false }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return onePasswordWorkerHashes.contains(digest)
    }

    private static func prepareOnePasswordSetup(in root: URL, manifest: [String: Any]) throws {
        let background = root.appendingPathComponent("background/background.js")
        guard prefersOnePasswordWorker(background, manifest: manifest),
              let backgroundSource = try? String(contentsOf: background, encoding: .utf8) else { return }

        // The publisher normally hands no-account setup to its desktop welcome
        // action. Keep its sign-in destination available from the toolbar.
        let page = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark"><title>1Password</title>
        <script src="/__soulo_onepassword_setup.js" defer></script></head>
        <body style="font: -apple-system-body; margin: 20px">
        <h1 style="font-size: 1.25em; margin: 0 0 12px">1Password</h1>
        <a id="add-account" href="https://start.1password.com/signin/?auth-only=1">Add an account</a>
        </body></html>
        """
        let script = #"""
        const link=document.getElementById("add-account");
        if(/^zh(?:-|$)/i.test(navigator.language))link.textContent=/Hant|TW|HK/i.test(navigator.language)?"新增帳號":"新增帐户";
        link.addEventListener("click",event=>{
          event.preventDefault();
          chrome.tabs.create({url:link.href}).catch(error=>console.error(error));
        });
        """#
        try Data(page.utf8).write(to: root.appendingPathComponent("__soulo_onepassword_setup.html"), options: .atomic)
        try Data(script.utf8).write(to: root.appendingPathComponent("__soulo_onepassword_setup.js"), options: .atomic)
        if let action = backgroundSource.range(of: "async function e2(A){return Ql()?") {
            let source = backgroundSource.replacingCharacters(in: action, with: #"async function e2(A){if(A===""&&location.protocol==="webkit-extension:"&&!G.hasAccountHandlers&&!c$())A="/__soulo_onepassword_setup.html";return Ql()?"#)
            try Data(source.utf8).write(to: background, options: .atomic)
        } else if let action = backgroundSource.range(of: "async function bq(A){return dc()?") {
            let source = backgroundSource.replacingCharacters(in: action, with: #"async function bq(A){if(A===""&&location.protocol==="webkit-extension:"&&!w.hasAccountHandlers&&!Se())A="/__soulo_onepassword_setup.html";return dc()?"#)
            try Data(source.utf8).write(to: background, options: .atomic)
        }
    }

    static let nativeBindingsFilename = "__soulo_webextension_native_bindings.js"
    private static let localExtensionRulesetID = "__soulo_local_extension_resources"

    static func requestedPermissions(in manifest: [String: Any]) -> [String] {
        var entries = manifest["permissions"] as? [String] ?? []
        if manifest[requiredWebRequestKey] as? Bool == true,
           (manifest["optional_permissions"] as? [String])?.contains("webRequest") == true,
           !entries.contains("webRequest") {
            entries.append("webRequest")
        }
        return entries
    }

    static func managedOptionalPermissions(in manifest: [String: Any]) -> [String] {
        (manifest["optional_permissions"] as? [String] ?? []).filter { managedPermissionNames.contains($0) }
    }

    static func hasOptionalUserScripts(in manifest: [String: Any]) -> Bool {
        managedOptionalPermissions(in: manifest).contains("userScripts")
            && (manifest["permissions"] as? [String])?.contains("userScripts") != true
    }

    /// iOS 18 rejects required webRequest during manifest validation, but
    /// exposes its native events when the same permission is explicitly granted.
    /// Keep the publisher's request in Soulo's review and permission settings.
    static func prepareNonpersistentWebRequest(at manifestURL: URL) throws -> Data? {
        let original = try Data(contentsOf: manifestURL)
        guard var manifest = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              manifest["manifest_version"] as? Int == 3,
              let background = manifest["background"] as? [String: Any],
              background["persistent"] as? Bool != true,
              var permissions = manifest["permissions"] as? [String], permissions.contains("webRequest") else { return nil }
        permissions.removeAll { $0 == "webRequest" }
        var optional = manifest["optional_permissions"] as? [String] ?? []
        if !optional.contains("webRequest") { optional.append("webRequest") }
        manifest["permissions"] = permissions
        manifest["optional_permissions"] = optional
        manifest[requiredWebRequestKey] = true
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: manifestURL, options: .atomic)
        return original
    }

    private static func protectLocalExtensionResources(in root: URL, manifest: inout [String: Any]) throws {
        let declared = (manifest["permissions"] as? [String] ?? []) + (manifest["optional_permissions"] as? [String] ?? [])
        guard declared.contains("declarativeNetRequest") || declared.contains("declarativeNetRequestWithHostAccess") else { return }
        var networkRules = manifest["declarative_net_request"] as? [String: Any] ?? [:]
        var resources = networkRules["rule_resources"] as? [[String: Any]] ?? []
        // WebKit applies an extension's rule list to its own UI and background.
        // A static allow also covers already-persisted dynamic rules on launch.
        // Match the requested URL so HTTP(S) fetches from those pages still use DNR.
        let identifier = localExtensionRulesetID
        let filename = identifier + ".json"
        if !resources.contains(where: { $0["id"] as? String == identifier && $0["path"] as? String == filename }) {
            resources.insert(["id": identifier, "enabled": true, "path": filename], at: 0)
            networkRules["rule_resources"] = resources
            manifest["declarative_net_request"] = networkRules
        }
        let allow: [[String: Any]] = [[
            "id": 1, "priority": Int32.max, "action": ["type": "allow"],
            "condition": [
                "urlFilter": "|webkit-extension://",
                "resourceTypes": ["main_frame", "sub_frame", "script", "stylesheet", "image", "font",
                                  "xmlhttprequest", "media", "ping", "websocket", "other"]
            ]
        ]]
        try JSONSerialization.data(withJSONObject: allow, options: .sortedKeys)
            .write(to: root.appendingPathComponent(filename), options: .atomic)
    }

    private static let utf8BackgroundFilename = "__soulo_utf8_background.html"

    private static func prepareUTF8BackgroundPage(in root: URL, manifest: inout [String: Any], force: Bool = false) throws {
        guard var background = manifest["background"] as? [String: Any],
              background["page"] == nil, force || background["service_worker"] != nil,
              background["type"] as? String != "module", background["preferred_environment"] == nil,
              let scripts = background["scripts"] as? [String], !scripts.isEmpty else { return }
        // Declare UTF-8 for dual-environment manifests and verified publisher
        // scripts whose Unicode regular expressions require it.
        let html = try scripts.map { reference -> String in
            _ = try resourceURL(reference, in: root)
            guard let encoded = URLComponents(string: reference)?.percentEncodedPath else { throw BrowserExtensionError.invalidExtension }
            let path = ("/" + String(encoded.drop(while: { $0 == "/" })))
                .replacingOccurrences(of: "&", with: "&amp;")
            return "<script src=\"\(path)\"></script>"
        }.joined(separator: "\n")
        let page = utf8BackgroundFilename
        try Data(("<!doctype html><meta charset=\"utf-8\">\n" + html).utf8)
            .write(to: root.appendingPathComponent(page), options: .atomic)
        background.removeValue(forKey: "scripts")
        background.removeValue(forKey: "service_worker")
        background["page"] = page
        manifest["background"] = background
    }
    static let idleCallbacksFilename = "__soulo_content_idle_callbacks.js"
    private static let idleCallbacks = #"""
    (()=>{
      if(typeof globalThis.requestIdleCallback==='function')return;
      const request=(callback,options)=>{
        const scheduled=performance.now();
        const timeout=options?.timeout;
        return setTimeout(()=>{
          const start=performance.now(),didTimeout=typeof timeout==='number'&&start-scheduled>=timeout;
          callback({didTimeout,timeRemaining:()=>didTimeout?0:Math.max(0,8-(performance.now()-start))});
        },0);
      };
      Object.defineProperties(globalThis,{
        requestIdleCallback:{configurable:true,writable:true,value:request},
        cancelIdleCallback:{configurable:true,writable:true,value:id=>clearTimeout(id)}
      });
    })();
    """#

    private static func repairImageyePopupSelection(worker: URL, manifest: [String: Any]) throws {
        guard worker.lastPathComponent == "background.js",
              let source = try? Data(contentsOf: worker), source.count == 37_080,
              SHA256.hash(data: source).map({ String(format: "%02x", $0) }).joined()
                == "9dfd9af7109cdd31646eeb24217966918430cad3b00a19af6fce2953e48ddaaf"
        else { return }
        // The publisher's fallback selects popup mode when sidePanel is
        // unavailable. Its subsequent tab query can clear that popup using
        // the saved desktop display mode. Keep the original capability check.
        let original = Data(#"case 8:"sidePanel"===(r=e.sent)?chrome.action.setPopup({popup:""}):m(t[0].id,r)"#.utf8)
        let corrected = Data(#"case 8:"sidePanel"===(r=e.sent)&&globalThis.canDisplayInSidePanel?chrome.action.setPopup({popup:""}):m(t[0].id,r)"#.utf8)
        guard let range = source.range(of: original) else { return }
        var updated = source
        updated.replaceSubrange(range, with: corrected)
        try updated.write(to: worker, options: .atomic)
    }

    // Edge and Chrome publish distinct builds with the same menu code.
    private static let immersiveTranslateWorkers: [String: (menu: String, replacement: String)] = {
        let recent = (#"K5=_ce()?["action"]:["browser_action","page_action"]"#, #"K5=["action"]"#)
        return [
            "652a90851f272f89b696ba7c042a8ff9bfac858167c11e9273e60f5423ca7755":
                (#"zb=T$()?["action"]:["browser_action","page_action"]"#, #"zb=["action"]"#),
            "b5110ffed8adcf4fdb437c62558577b26d4ecd3110861d964c631473e0e91f8d": recent,
            "ae94191e6f30414395083a3ec91432b03b816ed16a90c2d7b3471d22fb87227e": recent
        ]
    }()

    /// Resolve a publisher's static imports, never evaluate the worker to
    /// discover them. Keep this separate from digest-gated source edits.
    private static func publisherEventPage(in root: URL, worker: URL, manifest: [String: Any]) async throws
        -> (scripts: [String], utf8: Bool, isFloccus: Bool)? {
        guard manifest["manifest_version"] as? Int == 3 else { return nil }
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard worker.path.hasPrefix(base) else { throw BrowserExtensionError.invalidExtension }
        let entry = String(worker.path.dropFirst(base.count))
        let mode: String
        if WebExtensionFloccusAdapter.matches(manifest, worker: worker) {
            mode = "floccus"
        } else if manifest["name"] as? String == "TWP - Translate Web Pages" {
            mode = "loader-only"
        } else if manifest["name"] as? String == "__MSG_catCatch__" {
            mode = "cat-catch"
        } else { return nil }

        func failure(_ path: String) -> WebExtensionInstallationFailure {
            .init(stage: .background(path), underlying: BrowserExtensionError.invalidExtension)
        }
        let source = try String(contentsOf: worker, encoding: .utf8)
        let parser = try await WebExtensionSourceAnalyzer(function: WebExtensionClassicImports.javaScript)
        let imports = try await parser.analyze(source, as: [String].self, mode: mode)
        guard let imports, !imports.isEmpty, imports.count <= 128 else {
            // Floccus silently loses sync replies on the native worker path.
            if mode == "floccus" { throw failure(entry + " · importScripts") }
            return nil
        }
        var scripts: [String] = []
        var seen: Set<String> = [entry]
        let directory = String(entry.prefix(upTo: entry.lastIndex(of: "/").map { entry.index(after: $0) } ?? entry.startIndex))
        for path in imports {
            let reference = path.hasPrefix("/") ? String(path.dropFirst()) : directory + path
            let url = try resourceURL(reference, in: root)
            let relative = String(url.path.dropFirst(base.count))
            guard url.pathExtension == "js", !url.lastPathComponent.hasPrefix("__soulo_"),
                  seen.insert(relative).inserted else { throw failure(entry + " · importScripts") }
            do {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, (info.fileSize ?? 0) > 0 else { throw failure(relative) }
                if mode == "floccus" {
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    guard data.range(of: Data(WebExtensionFloccusAdapter.chunkMarker.utf8)) != nil,
                          data.range(of: Data("importScripts".utf8)) == nil else { throw failure(relative) }
                }
            } catch {
                throw WebExtensionInstallationFailure(stage: .background(relative), underlying: error)
            }
            scripts.append(relative)
        }
        if mode == "loader-only" {
            for script in scripts { try prepareTranslateWebPagesMenus(at: resourceURL(script, in: root)) }
        } else {
            scripts.append(entry)
        }
        return (scripts, mode != "loader-only", mode == "floccus")
    }

    private static func verifiedEventPageScripts(in root: URL, worker: URL, manifest: [String: Any]) -> [String]? {
        guard let permissions = manifest["permissions"] as? [String] else { return nil }
        let scripts: [String]
        var loader: String?
        // Avoid reading unrelated workers. A matching filename alone never enables an adapter.
        guard ["service-worker.js", "background.js", "backgrounds.js", "abp-background.js", "index.js", "service_worker.js"]
                .contains(worker.lastPathComponent),
              let bytes = try? Data(contentsOf: worker, options: .mappedIfSafe), !bytes.isEmpty else { return nil }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        switch digest {
        case "e5e56a6968592a1f8b38d243674503ff3e2bc95c9d7126f6a753bde10b0b9264" where manifest["name"] as? String == "__MSG_extension_lite_name__":
            // Stay exchanges script lists through window CustomEvents.
            scripts = ["service/service-worker.js"]
        case _ where manifest["name"] as? String == "__MSG_brandName__" && immersiveTranslateWorkers[digest] != nil:
            guard #available(iOS 27, *), manifest["manifest_version"] as? Int == 3 else { return nil }
            scripts = ["background.js"]
        case "b14736e16a61e5b7301d5c465b60fe617c0b472b8c32d123ef72e2c998f0402c" where manifest["name"] as? String == "__MSG_appName__" && manifest["short_name"] as? String == "Liner":
            // This loader only imports scripts. Its first, optional import is
            // absent in the store package. Leave custom distributions alone.
            guard !FileManager.default.fileExists(atPath: root.appendingPathComponent("backgrounds/secrets.js").path) else { return nil }
            loader = "backgrounds.js"
            // The handler can finish its first storage read before WebKit
            // loads the next script. Define the UUID helper before that read.
            scripts = ["constant", "migration", "utils", "adRelayBudget", "nanoAvailabilityProbe",
                       "endpoints", "quickAnswer", "youtubeSummary", "chatApis", "amplitude",
                       "messageHandlerSync", "helper", "handler", "delivery.bundle"].map { "backgrounds/" + $0 + ".js" }
        case "3943d2335b67d1e1ec9e0634cf7c17a49c11a8a5326d45dab96bf8ed009de108" where permissions.contains("declarativeNetRequestWithHostAccess"):
            // AdBlock loads these classic dependencies before its bundled
            // background. The guarded importScripts block skips them in an
            // event page, where WebKit loads the same files in order.
            // https://chromewebstore.google.com/detail/gighmmpiobklfepjocnamgkkbiglidom
            scripts = ["polyfill.js", "ext/common.js", "ext/background.js", "abp-background.js"]
        case "313fab898ae9977d770b2fbad9b682d3ae80067ca72c047089433cc044308dc7" where permissions.contains("declarativeNetRequestWithHostAccess"):
            // Adblock Plus loses popup messages after its worker idles on iOS 18.
            scripts = ["background.js"]
        case "cc19b46d6b2eb5cc3e91f77ea948c194ebcce701eec28f145078e044084db159" where permissions.contains("declarativeNetRequestWithHostAccess"):
            // The bundle already guards its classic import. Load that same
            // dependency first when WebKit hosts the background as a page.
            // https://chromewebstore.google.com/detail/cfhdojbkjhnklbpkdaibdccddilifddb
            scripts = ["polyfill.js", "background.js"]
        case "09b0602ddbc3881a5abcb749f3357c44a36713b7bf87f5c4f5fe90a3e74b24ff" where permissions.contains("offscreen") && permissions.contains("downloads"):
            // FetchV's worker misses native video requests in a browser tab.
            // Its original listeners handle the same requests in an event page.
            scripts = ["background.js"]
        case "1da78c3e595041dc26b8bce72e443d03b7a9c67c3f40ef49057c8b1962918c5d" where manifest["name"] as? String == "Dark Reader":
            // This bundle uses extension alarms and storage, no worker-only
            // APIs. Its worker can drop popup replies while restoring state.
            scripts = ["background/index.js"]
        case WebExtensionScriptCatAdapter.workerHash where manifest["name"] as? String == "__MSG_scriptcat__"
                || (permissions.contains("userScripts") && permissions.contains("offscreen")):
            // The same verified script ships as a worker and as a Firefox
            // event script. Both need explicit UTF-8 when hosted in a page.
            // https://microsoftedge.microsoft.com/addons/detail/scriptcat/liilgpjgabokdklappibcjfablkpcekh
            scripts = ["src/service_worker.js"]
        default:
            return nil
        }
        guard let entry = loader ?? scripts.last,
              worker.path == root.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(entry).path else { return nil }
        return scripts
    }

    private static func prepareTranslateWebPagesMenus(at url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
            == "572f9f7bf1d78592db9da7e613d5a4922cdfa2c8b8c34bf3eb5c761dd438a155" else { return }
        // WebKit rejects the entire context menu when it contains FTP.
        let source = String(decoding: data, as: UTF8.self)
        // This MV3 package already has equivalent action entries. Avoid
        // registering duplicates when WebKit rejects page_action.
        let updated = source
            .replacingOccurrences(of: #", "ftp://*/*""#, with: "")
            .replacingOccurrences(of: #", "page_action""#, with: "")
            .replacingOccurrences(
                of: #"chrome\.contextMenus\.create\(\{\s*id: "pageAction-(?:showPopup|translate-pdf)",[^{}]+contexts: \["page_action"\]\s*\}\);"#,
                with: "", options: .regularExpression
            )
        try Data(updated.utf8).write(to: url, options: .atomic)
    }

    private static func prepareLinerStartup(in root: URL, manifest: [String: Any]) throws {
        // Recheck the original loader even for previously prepared event pages.
        guard manifest["short_name"] as? String == "Liner",
              let worker = try? resourceURL("backgrounds.js", in: root),
              let scripts = verifiedEventPageScripts(in: root, worker: worker, manifest: manifest),
              scripts.last == "backgrounds/delivery.bundle.js",
              let background = manifest["background"] as? [String: Any],
              background["page"] as? String == utf8BackgroundFilename || background["scripts"] as? [String] == scripts,
              let file = try? resourceURL("backgrounds/handler.js", in: root),
              let bytes = try? Data(contentsOf: file, options: .mappedIfSafe),
              let start = bytes.range(of: Data("function connectNativePort(){".utf8)),
              let call = bytes.range(of: Data("connectNativePort();".utf8), in: start.upperBound..<bytes.endIndex)
        else { return }
        // Only this exact block starts a listener for the Mac companion on
        // launch. Preserve explicit requests and all other native messaging.
        let block = bytes[start.lowerBound..<call.upperBound]
        guard SHA256.hash(data: block).map({ String(format: "%02x", $0) }).joined()
            == "e258eb03367edaf0866ca98cec6bab7289519376318670029495d81ade1c4895" else { return }
        try writePatchedScript(bytes, replacing: call, with: "", to: file)
    }

    private static func prepareAdBlockBackground(in worker: URL) throws {
        // This is called only for the matching publisher digest above.
        // Keep filtering initialization independent of desktop-only reminder
        // prompts and supplementary rule-count diagnostics.
        // https://developer.chrome.com/docs/extensions/reference/api/idle
        // https://developer.chrome.com/docs/extensions/reference/api/declarativeNetRequest#method-getAvailableStaticRuleCount
        let source = try String(contentsOf: worker, encoding: .utf8)
        let updated = source
            .replacingOccurrences(of: "browser.idle.onStateChanged.", with: "browser.idle?.onStateChanged?.")
            .replacingOccurrences(of: "const state = await browser.idle.queryState(30);",
                                  with: "const state = await browser.idle?.queryState?.(30); if (state === undefined) return;")
            .replacingOccurrences(of: "const extensionInfo = await browser.management.getSelf();",
                                  with: "const extensionInfo = await browser.management?.getSelf?.();")
            .replacingOccurrences(of: #"if (extensionInfo.installType !== "admin")"#,
                                  with: #"if (extensionInfo && extensionInfo.installType !== "admin")"#)
            .replacingOccurrences(of: ".getAvailableStaticRuleCount()", with: ".getAvailableStaticRuleCount?.()")
        if updated != source { try Data(updated.utf8).write(to: worker, options: .atomic) }
    }

    private static func prepareAdblockPlusBackground(in worker: URL) throws {
        // Rule capacity is used for diagnostics. Rule updates and errors
        // still go through WebKit when it cannot report the capacity.
        // https://developer.chrome.com/docs/extensions/reference/api/declarativeNetRequest#method-getAvailableStaticRuleCount
        let source = try String(contentsOf: worker, encoding: .utf8)
        let updated = source.replacingOccurrences(of: ".getAvailableStaticRuleCount()", with: ".getAvailableStaticRuleCount?.()")
        if updated != source { try Data(updated.utf8).write(to: worker, options: .atomic) }
    }

    private static func prepareNextAITranslatorPorts(in root: URL, manifest: [String: Any]) throws {
        guard manifest["name"] as? String == "NextAI Translator",
              manifest["manifest_version"] as? Int == 3 else { return }
        // The two release bundles have the same fetch listener. Only wrap the
        // reply channel for this listener, leaving other ports and requests alone.
        for (path, digest) in [
            ("assets/background-5743bd1b.js", "e071b17064aad89a91632a955b520d9bc2b9c64fea87e12d1df18f2885dfccaa"),
            ("assets/src/browser-extension/background/index-f24d73ed.js", "e8d9dc7a263b602475c1ad202535cb57fb45f46e470cbc56527ae8b42b089f70")
        ] {
            guard let file = try? resourceURL(path, in: root),
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe),
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest,
                  let range = data.range(of: Data(#"case"open":S(e,r,a);break"#.utf8)) else { continue }
            let replacement = #"case"open":S((\#(nextAIFetchPort))(e,s),r,a);break"#
            try writePatchedScript(data, replacing: range, with: replacement, to: file)
        }
    }

    // A popup can close between a stream read and its reply. WebKit can
    // reject the send before onDisconnect is delivered to the background.
    static let nextAIFetchPort = #"""
    (port,controller)=>{
      let closed=false;
      function lost(){
        if(closed)return;
        closed=true;
        controller.abort();
      }
      port.onDisconnect.addListener(lost);
      return {
        postMessage(message){
          if(closed)return;
          try{port.postMessage(message);}
          catch(error){
            if(!/\bport is disconnected\b/i.test(String(error?.message)))throw error;
            lost();
          }
        },
        disconnect(){
          if(closed)return;
          closed=true;
          port.onDisconnect.removeListener(lost);
          port.disconnect();
        }
      };
    }
    """#

    private static func prepareImmersiveTranslateMenus(in root: URL, manifest: [String: Any]) throws {
        // WebKit rejects the entire MV3 menu if it includes a legacy action
        // context. Use the bundle's existing MV3 path, including on upgrade.
        guard manifest["name"] as? String == "__MSG_brandName__",
              manifest["manifest_version"] as? Int == 3,
              let scripts = (manifest["background"] as? [String: Any])?["scripts"] as? [String],
              scripts.last == "background.js",
              let url = try? resourceURL("background.js", in: root),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              !bytes.isEmpty else { return }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard let worker = immersiveTranslateWorkers[digest],
              let range = bytes.range(of: Data(worker.menu.utf8)) else { return }
        // The implicit background page relies on the file's UTF-8 BOM.
        try writePatchedScript(bytes, replacing: range, with: worker.replacement, to: url)
    }

    private static func prepareUBOLiteFrameStyles(in root: URL, manifest: [String: Any]) throws {
        guard manifest["name"] as? String == "uBO Lite", manifest["short_name"] as? String == "uBO Lite",
              let helper = try? resourceURL("js/scripting/css-procedural-api.js", in: root),
              FileManager.default.isReadableFile(atPath: helper.path) else { return }
        // WKWebExtension uses webkit-extension: here. insertCSS targeting only
        // an iframe can change the main document instead. Select the publisher's
        // WebKit guards and preload path without changing strict blocking.
        for (path, hash) in [
            ("js/background.js", "dc9c75957758ef954676a4b6b8124b0fa5aa6c686e6f9837eb9e9a8d621b838e"),
            ("js/scripting-manager.js", "970356f9b7fd59b3dd6be4b263dbd260f155f83bc2aa67631c466c63db0c6909")
        ] {
            guard let url = try? resourceURL(path, in: root), let bytes = try? Data(contentsOf: url),
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == hash,
                  let source = String(data: bytes, encoding: .utf8) else { continue }
            let updated = source.replacingOccurrences(of: "webextFlavor === 'safari'",
                with: "(webextFlavor === 'safari' || globalThis.location.protocol === 'webkit-extension:')")
            try Data(updated.utf8).write(to: url, options: .atomic)
        }
    }

    private static let catCatchWorkerHash = "20b0810a110e2781d7385651debdf97b2a4da94fd368e59bfcca44b1980ccc7f"

    // The event page collects optional fields (including nested header
    // values) as undefined. Make a JSON snapshot of just the new record;
    // never re-encode the entire media list on each storage.session write.
    static let catCatchCacheEntry = "cacheData[info.tabId].push(JSON.parse(JSON.stringify(info)));"

    private static func prepareCatCatch(in root: URL, manifest: [String: Any]) throws {
        guard manifest["name"] as? String == "__MSG_catCatch__" else { return }
        // This empty Chromium worker keepalive starts a frame lookup for every
        // tab transition in our event page. No media handling depends on it.
        if let background = manifest["background"] as? [String: Any], background["service_worker"] == nil,
           let file = try? resourceURL("js/background.js", in: root),
           let bytes = try? Data(contentsOf: file),
           // Store original and the previous event-page adaptation.
           [catCatchWorkerHash, "e41208d315c51d08e035735c8e4e777b1ce752a906b8cb9e02b3425c385e841e"].contains(
               SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()),
           let source = String(data: bytes, encoding: .utf8) {
            let updated = source.replacingOccurrences(of: "chrome.webNavigation.onHistoryStateUpdated.addListener(function () { return; });", with: "")
                .replacingOccurrences(of: "cacheData[info.tabId].push(info);", with: catCatchCacheEntry)
            try Data(updated.utf8).write(to: file, options: .atomic)
        }
        // No favicon is normal. Keep the publisher's placeholder and late
        // update, but don't request a packaged image literally named "undefined".
        if let popup = try? resourceURL("js/popup.js", in: root),
           let bytes = try? Data(contentsOf: popup),
           ["3ca61bce64c6d566485e41868bbc7ab4b90b2797241fbd47c5c809fee8272e47",
            "269814f32591f4a3f010f35390e6cf440b30eaf37fd8c854c5c3cf91e29aba33"].contains(
                SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()),
           let source = String(data: bytes, encoding: .utf8) {
            // Both the publisher file and the previous favicon-only patch use
            // -1 when tabs.query returns no active tab. It has no frame tree.
            let frames = "chrome.webNavigation.getAllFrames({ tabId: G.tabId },"
            let updated = source.replacingOccurrences(of: #"src="${data.favIconUrl}""#,
                with: #"${data.favIconUrl ? `src="${data.favIconUrl}"` : ""}"#)
                .replacingOccurrences(of: frames, with: "if (Number.isInteger(G.tabId) && G.tabId > 0) " + frames)
            if updated != source { try Data(updated.utf8).write(to: popup, options: .atomic) }
        }
        guard let file = try? resourceURL("js/content-script.js", in: root),
              let data = try? Data(contentsOf: file),
              // Store original and the previous fixed-delay adaptation.
              ["0977c5564b5a40eedc617b891a59253f7b24e4a0c0773e4028537ef5c0d03ff3",
               "3703132231572a6e8d2b1d15c80583a907cffd7b233c5fbe40f8e2ae4d79cb54"].contains(
                SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()),
              let start = data.range(of: Data("var Port;".utf8)),
              let end = data.range(of: Data("    connect();".utf8), in: start.upperBound..<data.endIndex) else { return }
        try writePatchedScript(data, replacing: start.lowerBound..<end.upperBound, with: catCatchHeartbeat, to: file)
    }

    // Each frame owns at most one port or retry. Stop on pagehide (including
    // the back/forward cache) and resume only when that document returns.
    static let catCatchHeartbeat = #"""
    (()=>{
      let port, timer, suspended=false, delay=250;
      function retry(){
        if(suspended || timer!==undefined)return;
        timer=setTimeout(()=>{timer=undefined;connect();},delay);
        delay=Math.min(30000, delay*2);
      }
      function connect(){
        if(suspended || port || timer!==undefined)return;
        try{
          const current=port=chrome.runtime.connect(chrome.runtime.id,{name:"HeartBeat"});
          current.onDisconnect.addListener(()=>{
            void chrome.runtime.lastError;
            if(port!==current)return;
            port=undefined;
            retry();
          });
          current.onMessage.addListener(()=>{if(port===current)delay=250;});
          current.postMessage("HeartBeat");
        }catch(_){
          closePort();
          retry();
        }
      }
      function closePort(){
        const old=port;
        port=undefined;
        try{old?.disconnect();}catch(_){}
      }
      addEventListener("pagehide",event=>{
        if(!event.isTrusted)return;
        suspended=true;
        clearTimeout(timer);
        timer=undefined;
        closePort();
      },true);
      addEventListener("pageshow",event=>{
        if(!event.isTrusted || !suspended)return;
        suspended=false;
        delay=250;
        connect();
      },true);
      connect();
    })();
    """#

    // Chrome and Edge ship identical modules in 1.13.0, but Chrome requests
    // host access at runtime. Leave the manifest and existing grants intact.
    private static func prepareCookieEditor(in root: URL, manifest: [String: Any]) throws {
        guard manifest["name"] as? String == "Cookie-Editor",
              (manifest["action"] as? [String: Any])?["default_popup"] as? String == "interface/popup/cookie-list.html"
        else { return }

        func patch(_ path: String, _ hash: String, _ edit: (inout String) -> Void) throws {
            guard let url = try? resourceURL(path, in: root), let data = try? Data(contentsOf: url),
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash,
                  var source = String(data: data, encoding: .utf8) else { return }
            edit(&source)
            try Data(source.utf8).write(to: url, options: .atomic)
        }
        try patch("cookie-editor.js", "c479bbce44477b1f4e9ff881079cbf4e51660632cec989e9a21051c0e79671ac") {
            $0 = $0.replacingOccurrences(of: ".cookies.onChanged.addListener", with: ".cookies?.onChanged?.addListener")
        }
        try patch("interface/lib/permissionHandler.js", "a317f537997ab3988477bd13a211ce9da91cca4f698b6511ca33acd4d8e58588") {
            // A single-host grant suffices. Do not request every sibling too.
            $0 = $0.replacingOccurrences(of: "        `${protocol}//*.${rootDomain}/*`,", with: "")
        }
        try patch("interface/popup/cookieHandlerPopup.js", "90b642b00144eb33d838e99f4c94a1fe42eaacfdce44cee0152ff27a73cb3d05") { source in
            guard let start = source.range(of: "  init = (tabInfo) => {"),
                  let events = source.range(of: "  onTabsChanged = "),
                  let update = source.range(of: "  updateCurrentTab = (tabInfo) => {") else { return }
            let listeners = String(source[events.lowerBound..<update.lowerBound])
            source.replaceSubrange(start.lowerBound..., with: #"""
              init = (tabs) => {
                const api = this.browserDetector.getApi();
                api.tabs.onUpdated.addListener(this.onTabsChanged);
                api.tabs.onActivated.addListener(this.onTabActivated);
                api.cookies?.onChanged?.addListener(() => this.emit('refresh'));
                this.updateCurrentTab(tabs);
              };

            \#(listeners)\#(cookieEditorTabSelection)
            }
            """#)
        }
        try patch("interface/lib/genericCookieHandler.js", "e992ecf3daed6e2d8e0b3727b4118bed34db36ecb5d807a0c35f176a934a774e") {
            // Empty domains can report success without storing a cookie, and
            // WebKit's default path can include the document filename.
            $0 = $0.replacingOccurrences(of: "domain: cookie.domain || ''", with: "domain: cookie.domain || undefined")
                .replacingOccurrences(of: "path: cookie.path || null", with: #"path: cookie.path || new URL(url).pathname.replace(/\/[^/]*$/, '') || '/'"#)
        }
        try patch("interface/lib/headerstringFormat.js", "e897ab78e5c11c9b40e31620075c95a4baf302e87ce4c0af84de0c0a1884ae1d") {
            // Values may contain '='. Don't mistake a tab-delimited Netscape
            // record with a padded value for an HTTP Cookie header.
            $0 = $0.replacingOccurrences(of: "const cookieParts = rawCookie.split('=');",
                with: #"const cookieParts = rawCookie.match(/^([^=;\s]+)=([^\t\r\n]*)$/)?.slice(1) || [];"#)
        }
        try patch("interface/lib/netscapeFormat.js", "d5e540071c9b57052bc8e137b4448618d70686109926e8dfedc32e10688ca8a1") {
            $0 = $0.replacingOccurrences(of: "expiration: elements[4],", with: "expirationDate: Number(elements[4]) || null,")
        }
        try patch("interface/popup/cookie-list.js", "4c3acedaf110a46ffe8532e1aaa817ac5a2c697557b2b129221684fe21cb1183") {
            $0 = $0.replacingOccurrences(of: "cookieHandler.on('cookiesChanged', onCookiesChanged);",
                with: "cookieHandler.on('cookiesChanged', onCookiesChanged);\n" + cookieEditorLegacyRefresh + cookieEditorRefresh)
                .replacingOccurrences(of: "Cookie.hashCode(", with: "cookieKey(")
                .replacingOccurrences(of: "removeCookie(listElement.dataset.name);", with: "removeListedCookie(loadedCookies[listElement.id]?.cookie);")
                .replacingOccurrences(of: "removeCookie(loadedCookies[cookieId].cookie.name);", with: "removeListedCookie(loadedCookies[cookieId].cookie);")
                .replacingOccurrences(of: "let cookie = cookieContainer ? cookieContainer.cookie : null;",
                    with: "let cookie = cookieContainer ? {...cookieContainer.cookie} : null;")
                .replacingOccurrences(of: "cookie.sameSite = sameSite;", with: #"""
                  // WebKit also reports no_restriction for a cookie with no SameSite
                  // attribute. A value-only edit should not turn on Secure.
                  cookie.sameSite = sameSite === 'no_restriction' && cookie.sameSite === sameSite &&
                    !cookie.secure && !secure ? undefined : sameSite;
                """#)
            if let start = $0.range(of: "      if (oldName !== name || oldHostOnly !== hostOnly) {"),
               let end = $0.range(of: "\n    }", range: start.upperBound..<$0.endIndex) {
                $0.replaceSubrange(start.lowerBound..<end.lowerBound, with: #"""
                      const original = cookieContainer?.cookie;
                      const tab = cookieHandler.currentTab;
                      if (!tab?.cookieStoreId) return;
                      cookieHandler.saveCookie(cookie, tab.url, (error, saved) => {
                        if (error) return sendNotification(error);
                        if (!saved || tab !== cookieHandler.currentTab) return;
                        if (original && (oldName !== name || oldHostOnly !== hostOnly) &&
                            cookieKey(original) !== cookieKey(saved)) {
                          removeListedCookie(original, saved);
                        } else {
                          cookieContainer?.showSuccessAnimation();
                        }
                        cookieHandler.emit('refresh');
                      });
                """#)
            }
            if let start = $0.range(of: "  function removeCookie(name, url, callback) {"),
               let end = $0.range(of: "\n  }", range: start.upperBound..<$0.endIndex) {
                $0.replaceSubrange(start.lowerBound..<end.upperBound, with: cookieEditorRemoval)
            }
        }
    }

    // The publisher keys rows by name + domain only. Removing by the current
    // document URL can delete the more specific cookie instead of the one
    // selected. Resolve against the selected path and check the native match.
    private static let cookieEditorRemoval = #"""
    function cookieKey(cookie) {
      return JSON.stringify([cookie.name, cookie.domain, cookie.path]);
    }

    async function removeListedCookie(cookie, replacement) {
      const tab = cookieHandler.currentTab;
      if (!cookie || !tab?.cookieStoreId) return;
      try {
        const api = browserDetector.getApi().cookies;
        const details = item => {
          const url = new URL(tab.url);
          url.pathname = item.path;
          return {name:item.name, url:url.href, storeId:tab.cookieStoreId};
        };
        const matches = async item => {
          const match = await api.get(details(item));
          return match && cookieKey(match) === cookieKey(item) && match.value === item.value;
        };
        // A failed rename must not destroy the original.
        if ((replacement && !await matches(replacement)) || !await matches(cookie) || cookieHandler.currentTab !== tab) {
          cookieHandler.emit('refresh');
          return;
        }
        await api.remove(details(cookie));
        cookieHandler.emit('refresh');
      } catch (error) { sendNotification(error.message); }
    }
    """#

    // WebKit omits cookieStoreId on Tab. Omitting storeId on a cookie API
    // call selects the persistent store even when the active tab is private.
    static let cookieEditorTabSelection = #"""
      updateCurrentTab = async ([tab] = []) => {
        const request = this.pendingTab = {};
        let store;
        if (typeof tab?.incognito === 'boolean' && /^https?:\/\//i.test(tab.url)) {
          try {
            const stores = await this.browserDetector.getApi().cookies.getAllCookieStores();
            store = stores.find(s => s.incognito === tab.incognito && s.tabIds.includes(tab.id));
          } catch (_) {}
        }
        if (request !== this.pendingTab) return;
        const previous = this.currentTab;
        this.currentTabId = tab?.id;
        const next = store?.id ? {...tab, cookieStoreId:store.id} : {url:''};
        if (previous && previous.id === next.id && previous.url === next.url &&
            previous.cookieStoreId === next.cookieStoreId) return;
        this.currentTab = next;
        if (!this.isReady) {
          this.isReady = true;
          this.emit('ready');
        } else {
          this.emit('cookiesChanged');
        }
      };
    """#

    // iOS 18 exposes the event but delivers no changes. The user agent on
    // iOS 27 also reports OS 18, so decide using the native OS version.
    private static var cookieEditorLegacyRefresh: String {
        if #available(iOS 26, *) { return "" }
        return #"""
        {
          let timer;
          const stop = () => { clearInterval(timer); timer = null; };
          const resume = () => {
            stop();
            if (!document.hidden) timer = setInterval(() => cookieHandler.emit('refresh'), 1500);
          };
          document.addEventListener('visibilitychange', resume);
          window.addEventListener('pagehide', stop);
          window.addEventListener('pageshow', resume);
          resume();
        }

        """#
    }

    // WebKit sends a notification without a changeInfo object. Coalesce
    // bursts, diff only the selected store and URL, and keep unrelated drafts.
    private static let cookieEditorRefresh = #"""
    let refreshTimer;
    cookieHandler.on('refresh', () => {
      if (refreshTimer) return;
      refreshTimer = setTimeout(() => {
        refreshTimer = null;
        const tab = cookieHandler.currentTab;
        const visible = () => tab === cookieHandler.currentTab && !document.hidden && !disableButtons &&
          document.querySelector('#button-bar-default.active');
        if (!tab?.cookieStoreId || !visible()) return;
        cookieHandler.getAllCookies(cookies => {
          if (!visible()) return;
          const seen = new Set();
          for (const cookie of cookies) {
            const id = cookieKey(cookie);
            seen.add(id);
            const old = loadedCookies[id]?.cookie;
            if (!old || Object.keys(cookie).some(key => key !== 'storeId' && cookie[key] !== old[key]))
              onCookiesChanged({cookie, removed:false});
          }
          for (const id of Object.keys(loadedCookies)) {
            if (seen.has(id)) continue;
            loadedCookies[id].html.remove();
            delete loadedCookies[id];
          }
          if (!seen.size && cookiesListHtml) showNoCookies();
          const search = document.getElementById('searchField');
          if (search?.value && cookiesListHtml) filterCookies(search, search.value);
        });
      }, 100);
    });
    """#

    // Use NextPage's own rules, XPath matching, scroll threshold, decoding and
    // presentation. Resolve links before append() moves nodes to the live page.
    private static let nextPageLoader = #"""
    async function loadNextPages() {
      const initial = location.href;
      function pageURL(value, base) {
        if (!value || !value.trim()) return null;
        const url = new URL(value, base);
        if (url.origin !== location.origin || url.username || url.password || !/^https?:$/.test(url.protocol)) return null;
        url.hash = '';
        return url.href;
      }
      function nextLink(doc, xpath, base) {
        const link = getElementByXPath(doc, xpath);
        if (!link) return null;
        const value = link.getAttribute('href') || link.getAttribute('action') || link.value;
        try { return pageURL(value, base); } catch { return null; }
      }
      const seen = new Set([pageURL(initial)]);
      const decode = makeResponseDecodingFunction(getCurrentWebpageEncoding());
      const rules = await getRulesForUrl(initial);
      for (const {pageElement: items, nextLink: link} of rules) {
        let parent, next;
        try {
          parent = findCommonAncestor(document, items);
          if (parent) next = nextLink(document, link, document.baseURI);
        } catch { continue; }
        if (!next || seen.has(next)) continue;
        let page = 0;
        while (next && !seen.has(next)) {
          await nodeProximityEvent(parent, 400);
          if (!parent.isConnected || location.href !== initial) return;
          const response = await fetch(next, {mode:'same-origin'});
          const finalURL = pageURL(response.url);
          if (!response.ok || !finalURL || seen.has(finalURL)) return;
          seen.add(next);
          seen.add(finalURL);
          const html = stripHtmlTag(await decode(response));
          const doc = await sanitizeNextPage(new DOMParser().parseFromString(html, 'text/html'));
          const base = new URL(doc.querySelector('base[href]')?.getAttribute('href') || '', finalURL);
          const fragments = getAllElementsByXPath(doc, items);
          if (!fragments.snapshotLength || !parent.isConnected || location.href !== initial) return;
          next = nextLink(doc, link, base);
          for (const node of doc.querySelectorAll('a[href], img[src]')) {
            const key = node.localName === 'a' ? 'href' : 'src';
            const value = node.getAttribute(key);
            if (value && !value.startsWith('#')) {
              try {
                const url = new URL(value, base);
                if (/^https?:$/.test(url.protocol)) node.setAttribute(key, url.href);
              } catch {}
            }
          }
          append(parent, fragments, ++page);
          // Apply the publisher's pacing between requests, not before showing results.
          if (next && !seen.has(next)) await new Promise(resolve => setTimeout(resolve, 500));
        }
        return;
      }
    }
    const startNextPage = () => loadNextPages().catch(log.error);
    if (document.readyState === 'complete') startNextPage();
    else window.addEventListener('load', startNextPage, {once:true});
    """#

    // Baidu also puts channel fields in the path (e.g. /from=.../ssid=.../s).
    // Only search endpoints on these exact hosts can use the mobile pager.
    static let nextPageBaiduSearch = #"""
    page => (page.hostname === 'm.baidu.com' || page.hostname === 'mc.baidu.com') &&
      /^\/(?:[a-z0-9_-]+=[^/]*\/)*s\/?$/i.test(page.pathname)
    """#

    private static func prepareMobileStoreScripts(in root: URL, manifest: inout [String: Any]) throws {
        guard let name = manifest["name"] as? String else { return }
        func verified(_ path: String, _ digest: String) -> (URL, String)? {
            guard let url = try? resourceURL(path, in: root),
                  let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest,
                  let source = String(data: bytes, encoding: .utf8) else { return nil }
            return (url, source)
        }
        switch name {
        case "__MSG_extensionName__" where manifest["short_name"] as? String == "nextpage":
            // NextPage reuses the first document's URL for every relative link,
            // including links back to the same page. Only adapt the known scripts.
            if let (file, source) = verified("src/contentScript.js",
                "bd13d86ba52f9fc5cd70878db7c3ecf6130aa99767a1a1fa4dbbb48215c7129b"),
               let start = source.range(of: "window.addEventListener('load'"),
               let end = source.range(of: "async function getRulesForUrl") {
                var updated = source
                updated.replaceSubrange(start.lowerBound..<end.lowerBound, with: nextPageLoader + "\n")
                try Data(updated.utf8).write(to: file, options: .atomic)
            }
            // An empty src tries to load the options document as an image in WebKit.
            if let (file, source) = verified("options-page/index.html",
                "1311335a33b0fe1024fef5d4dc30b1680b99c7824e8c724f83b088daa2f0340d") {
                let updated = source.replacingOccurrences(of: #"<img src="" alt="Enlarged view""#,
                                                          with: #"<img alt="Enlarged view""#)
                try Data(updated.utf8).write(to: file, options: .atomic)
            }
            if let (file, source) = verified("src/handlers/handleFindUrlRules.js",
                "ab66bff8ebf08bd452e1dab6a1f7a861d98eea48ec0ef4442914a6c4cf7d3c96") {
                // The publisher only checks custom rules after a successful server
                // response. Respect the blacklist first and keep local matches local.
                guard let serverRules = source.range(of: "let resultsArray = JSON.parse(text);"),
                      let errorHandler = source.range(of: "  }).catch(error => {") else { return }
                var handler = source
                handler.replaceSubrange(serverRules.lowerBound..<errorHandler.lowerBound, with: "return JSON.parse(text);\n")
                let updated = handler
                    .replacingOccurrences(of: "let userToken = await getUserToken();", with: """
                    const local = await matchLocal(request.url, rules => rules);
                    if (local.length) return local;
                    // Baidu's mobile pager is an empty anchor followed by a
                    // separate label. Resolve it locally, without sending queries.
                    const page = new URL(request.url);
                    if ((\(nextPageBaiduSearch))(page)) {
                      return [{
                        pageElement: "//*[@id='results']/*[contains(concat(' ',normalize-space(@class),' '),' c-result ')]",
                        nextLink: "//*[@id='page-controller']//a[@href and contains(@class,'new-nextpage')]"
                      }];
                    }
                    let userToken = await getUserToken();
                    """)
                    .replacingOccurrences(of: "let rx = new RegExp(url);", with: """
                    if (!url || !pageElement || !nextLink) continue;
                    let rx;
                    try { rx = new RegExp(url); } catch { continue; }
                    """)
                try Data(updated.utf8).write(to: file, options: .atomic)
            } else if let (file, source) = verified("src/handlers/handleFindUrlRules.js",
                "0845c0fc9c55c57a06ea6eded365c46a57ad95d5c666bb19abbf8495901b783c") {
                // Upgrade only the previous Soulo adaptation, without resetting user rules.
                let updated = source.replacingOccurrences(of: "page.hostname === 'm.baidu.com' && page.pathname === '/s'",
                                                          with: "(\(nextPageBaiduSearch))(page)")
                try Data(updated.utf8).write(to: file, options: .atomic)
            }
        case "__MSG_extension_lite_name__":
            // Stay's file parser and content script both declare t at document_start.
            guard let (url, source) = verified("source/downloader/file/parse.file.js",
                "cc33e64053525e0e1cce1e84d67cfa03a985527aaf9efea467d3c40d90848d4b") else { return }
            try Data("(function(){\n\(source)\n}).call(globalThis);".utf8).write(to: url, options: .atomic)
        case "__MSG_manifest_name__":
            // Ghostery can query a tab while its first document is still unavailable.
            guard let (url, source) = verified("background/adblocker/ancestors.js",
                "f3eeeb0a2b55366f71ec377b3205980a015053580cdc4e1d5464cdad5369bb9b") else { return }
            let updated = source.replacingOccurrences(of: "this.sync(tab.id, frames.map(",
                                                      with: "if (!Array.isArray(frames)) return; this.sync(tab.id, frames.map(")
            try Data(updated.utf8).write(to: url, options: .atomic)
        case "Raindrop.io":
            guard var commands = manifest["commands"] as? [String: Any],
                  (commands["_execute_action"] as? [String: Any])?.isEmpty == true,
                  verified("background.js", "77b2e27b65ee8d742eab78a89eac29acc637ae0c575db5226f0c3d3af82b7c55") != nil else { return }
            commands.removeValue(forKey: "_execute_action")
            manifest["commands"] = commands
        case "__MSG_extensionName__":
            // I don't care about cookies refreshes whitelist rule 1 concurrently
            // with installing the full ruleset. WebKit can reject the whole batch.
            guard let (url, source) = verified("data/background.js",
                "5815726aebd555124970839e34ad838c7e976bb3958d8eb6c6d48e9b46c38c6e") else { return }
            if manifest["description"] == nil { manifest["description"] = "__MSG_extensionDescription__" }
            let updated = source.replacingOccurrences(of: "chrome.declarativeNetRequest.updateDynamicRules(",
                                                       with: "queueDynamicRules(")
            let queue = """
            let pendingRules = Promise.resolve();
            function queueDynamicRules(rules) {
              pendingRules = pendingRules.then(() => chrome.declarativeNetRequest.updateDynamicRules(rules))
                .catch(error => console.error(error));
            }

            """
            try Data((queue + updated).utf8).write(to: url, options: .atomic)
        default: break
        }
    }

    private static func prepareLiveCaptions(in root: URL, manifest: [String: Any]) throws {
        guard manifest["name"] as? String == "__MSG_appName__",
              (manifest["side_panel"] as? [String: Any])?["default_path"] as? String == "static/sidepanel.html",
              let worker = try? resourceURL("service-worker.js", in: root) else { return }
        // The setup tab also checks pin state before registering its buttons.
        if let setup = try? resourceURL("setup.js", in: root),
           let bytes = try? Data(contentsOf: setup, options: .mappedIfSafe),
           SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
               == "91a9c0a105ecb62932e61dad45dce6e198fcbf9dad7209e60dc97a57e86728e6",
           let source = String(data: bytes, encoding: .utf8) {
            let updated = source.replacingOccurrences(of: "chrome.action.getUserSettings()",
                with: "(chrome.action.getUserSettings?.() ?? Promise.resolve({isOnToolbar:false}))")
            try Data(updated.utf8).write(to: setup, options: .atomic)
        }
        guard let data = try? Data(contentsOf: worker),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
                == "cadd08c040dae96e9c2a1da5c7c52d62791a6d27081debc032cb978db4831513",
              let source = String(data: data, encoding: .utf8) else { return }
        // The optional desktop zoom listener precedes the installation, action
        // and message listeners. Use the publisher's null path for pin state.
        let updated = source.replacingOccurrences(of: "chrome.tabs.onZoomChange.addListener(",
            with: "chrome.tabs.onZoomChange?.addListener(")
            .replacingOccurrences(of: "chrome.action.getUserSettings().catch(",
                with: "(chrome.action.getUserSettings?.() ?? Promise.resolve(null)).catch(")
        try Data(updated.utf8).write(to: worker, options: .atomic)
    }

    private static func prepareKeepaCookieChanges(in root: URL, manifest: [String: Any]) throws {
        let hashes: Set<String> = [
            "6c2e6d1b0792b41d5d6f058dc78bf4ff96800bd881511300aedfbfbe6e83f825",
            "2c844c16aa91ac68e878ec18a8bbb1eb2b97cb7ee80ea9f56b4b3aa92810457e"
        ]
        guard manifest["update_url"] as? String == "https://edge.microsoft.com/extensionwebstorebase/v1/crx" else { return }
        guard let worker = try? resourceURL("keepa.js", in: root),
              let bytes = try? Data(contentsOf: worker, options: .mappedIfSafe),
              var source = String(data: bytes, encoding: .utf8) else { return }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard hashes.contains(digest),
              let opener = source.range(of: "  chrome.cookies.onChanged.addListener(b => {\n"),
              let closer = source.range(of: "\n  });", range: opener.upperBound..<source.endIndex) else { return }

        // WebKit signals cookie changes without changeInfo. Re-read only the
        // publisher's own setting cookies and apply its existing validation.
        // https://bugs.webkit.org/show_bug.cgi?id=267514
        let callback = source[opener.upperBound..<closer.lowerBound]
        source.replaceSubrange(opener.lowerBound..<closer.upperBound, with: #"""
          const applyCookieChange = b => {
        \#(callback)
          };
          let queuedRefresh = false, refresh = Promise.resolve();
          chrome.cookies.onChanged.addListener(change => {
            if (change) { applyCookieChange(change); return; }
            if (queuedRefresh) return;
            queuedRefresh = true;
            refresh = refresh.then(() => new Promise(resolve => setTimeout(resolve, 120))).then(async () => {
              queuedRefresh = false;
              const settings = await Promise.all(["token", ...settingKeys$$module$keepa].map(name =>
                chrome.cookies.get({url:"https://keepa.com/extension",name}).catch(() => null)));
              for (const cookie of settings) {
                if (cookie) applyCookieChange({removed:false,cookie});
              }
            }).catch(() => {});
          });
        """#)
        try Data(source.utf8).write(to: worker, options: .atomic)
    }

    private static func prepareGrammarly(in root: URL, manifest: [String: Any]) throws {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("src/js/Grammarly-bg.js").path) else { return }
        try prepareGrammarlyPopupRetry(in: root)
        let worker = root.appendingPathComponent("src/js/Grammarly-bg.js")
        guard let bytes = try? Data(contentsOf: worker, options: .mappedIfSafe),
              var source = String(data: bytes, encoding: .utf8) else { return }
        switch SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() {
        case "53ccaf55a264500925a87b8a2d0addb8440c09b48b7fc111d79050e761a8f519":
            prepareGrammarlyCookieChanges(in: &source)
        case "2696220280f8fc721b94d7818265a7a74a62d6b6bcaf97b426a0c3c3d25a510f":
            break // A previously installed copy already has the cookie adapter.
        default:
            return
        }
        guard let classifier = source.range(of: "function _l(e){") else { return }
        // WebKit sends the popup's extension URL in the port sender. Assign its
        // exact origin and path to the popup channel before publisher UA checks.
        source.insert(contentsOf: #"""
        if(e)try{
          const sender=new URL(e),popup=new URL(chrome.runtime.getURL("/src/popup.html"));
          if(sender.protocol==="webkit-extension:"&&sender.protocol===popup.protocol&&
             sender.host===popup.host&&sender.pathname===popup.pathname)return true;
        }catch{}
        """#, at: classifier.upperBound)
        try Data(source.utf8).write(to: worker, options: .atomic)
    }

    private static func prepareGrammarlyPopupRetry(in root: URL) throws {
        let file = root.appendingPathComponent("src/js/Grammarly-popup.js")
        guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe),
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
                == "3728edbf5784f0f7adbb488bd313083bd3356ac99df14feabd6fa2b5982a1907",
              var source = String(data: bytes, encoding: .utf8),
              let retry = source.range(of: "setTimeout(()=>k(t+1),1e3*t)") else { return }
        // Reannounce the popup on the publisher's existing one-time retry,
        // after the background has had time to finish cold initialization.
        source.replaceSubrange(retry, with: #"""
        setTimeout(()=>{
          if(location.protocol==="webkit-extension:")try{
            (0,popup_env._K)().message.sendBackground("tab-connected",{tab:"popup"});
          }catch{}
          k(t+1);
        },1e3*t)
        """#)
        // The publisher leaves the loading view mounted after its final
        // timeout. Keep retry and official sign-in available in that view.
        let failure = #"popup_log.error("All initialization attempts failed, giving up"),"#
        if let timeout = source.range(of: failure) {
            source.insert(contentsOf: #"""
            (()=>{
              if(location.protocol!=="webkit-extension:")return;
              const status=document.querySelector(".popup [role=status]");
              if(!status||status.dataset.souloStartupRecovery)return;
              status.dataset.souloStartupRecovery="1";
              status.removeAttribute("aria-label");
              const title=document.createElement("p"),retry=document.createElement("button"),
                signIn=document.createElement("button");
              title.textContent=(0,i18n.t)("assistant.errorBoundary.title");
              retry.textContent=(0,i18n.t)("sidelines.ipr.error.tryAgain");
              signIn.textContent=(0,i18n.t)("settings.sessionTimeout.signIn");
              retry.addEventListener("click",()=>location.reload());
              signIn.addEventListener("click",()=>{
                chrome.tabs.create({url:"https://app.grammarly.com/"}).catch(error=>console.error(error));
              });
              status.replaceChildren(title,retry,signIn);
            })(),
            """#, at: timeout.upperBound)
        }
        try Data(source.utf8).write(to: file, options: .atomic)
    }

    private static func prepareGrammarlyCookieChanges(in source: inout String) {
        guard let watch = source.range(of: "watch(e,t){const n=n=>{const{cookie:i,cause:r}=n;"),
              let subscribe = source.range(of: "return chrome.cookies.onChanged.addListener(n),()=>chrome.cookies.onChanged.removeListener(n)",
                  range: watch.upperBound..<source.endIndex) else { return }
        // WebKit may omit changeInfo. Use the watcher's existing cookie URL
        // and name to detect a change without forwarding unrelated events.
        let handler = source[watch.lowerBound..<subscribe.lowerBound]
            .replacingOccurrences(of: "const n=n=>{const", with: "const n=n=>{if(!n?.cookie){read(true);return}const")
        source.replaceSubrange(watch.lowerBound..<subscribe.upperBound, with: handler + #"""
        let active=true,observed=false,last,reads=Promise.resolve();
        const read=notify=>{
          if(!e.url||!e.name)return;
          reads=reads.then(()=>active?new Promise(resolve=>{
            chrome.cookies.get({url:e.url,name:e.name},cookie=>{
              try{
                if(active&&!chrome.runtime.lastError){
                  const current=cookie?.value;
                  const changed=notify&&observed&&last!==current;
                  last=current;
                  observed=true;
                  if(changed)t(cookie||undefined);
                }
              }finally{resolve()}
            });
          }):undefined).catch(()=>{});
        };
        read(false);
        chrome.cookies.onChanged.addListener(n);
        return()=>{active=false;chrome.cookies.onChanged.removeListener(n)}
        """#)
    }

    /// Move classic backgrounds with a static import list to an event page.
    /// Also use an event page for debugger-dependent Chrome backgrounds when
    /// the same parser confirms they have no worker-only APIs.
    private static func installClassicBackground(in root: URL, worker: URL, manifest: inout [String: Any],
                                                 allowsGuardedRetry: Bool = false) async throws {
        let usesDebugger = (manifest["permissions"] as? [String])?.contains("debugger") == true
        guard let initial = try? String(contentsOf: worker, encoding: .utf8),
              initial.utf8.count <= 8_000_000, usesDebugger || initial.contains("importScripts") else { return }
        guard let parser = try? await WebExtensionSourceAnalyzer(function: WebExtensionClassicImports.javaScript) else { return }
        let directImports = try? await parser.analyze(initial, as: [String].self)
        let entryImports: [String]?
        if let directImports {
            entryImports = directImports
        } else if allowsGuardedRetry {
            entryImports = try? await parser.analyze(initial, as: [String].self, mode: "guarded-entry")
        } else {
            entryImports = nil
        }
        guard let firstImports = entryImports else {
            try Task.checkCancellation()
            return
        }
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        func relative(_ file: URL) -> String { String(file.standardizedFileURL.path.dropFirst(base.path.count + 1)) }
        if firstImports.isEmpty {
            if usesDebugger { manifest["background"] = ["scripts": [relative(worker)], "persistent": false] }
            return
        }
        var ordered: [URL] = [], discovered = Set<URL>()
        var remainingBytes = 8_000_000 - initial.utf8.count
        func visit(_ file: URL, knownImports: [String]? = nil) async throws -> Bool {
            try Task.checkCancellation()
            let file = file.resolvingSymlinksInPath().standardizedFileURL
            // Re-importing a script can intentionally repeat side effects.
            // Leave those programs on their original native worker path.
            guard file.path.hasPrefix(base.path + "/"), discovered.count < 128, discovered.insert(file).inserted else { return false }
            let dependencies: [String]
            if let knownImports {
                dependencies = knownImports
            } else {
                guard let source = try? String(contentsOf: file, encoding: .utf8), source.utf8.count <= remainingBytes,
                      let imports = try? await parser.analyze(source, as: [String].self,
                          mode: directImports == nil ? "guarded-dependency" : "") else { return false }
                remainingBytes -= source.utf8.count
                dependencies = imports
            }
            for reference in dependencies {
                let next = reference.hasPrefix("/") ? base.appendingPathComponent(String(reference.dropFirst()))
                    : worker.deletingLastPathComponent().appendingPathComponent(reference)
                guard try await visit(next) else { return false }
            }
            ordered.append(file)
            return true
        }
        guard try await visit(worker, knownImports: firstImports) else { return }
        let paths = ordered.map(relative)
        let encoded = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        let entry = String(decoding: try JSONEncoder().encode(relative(worker)), as: UTF8.self)
        let loader = "__soulo_classic_worker_imports.js"
        let script = """
        (()=>{const base=chrome.runtime.getURL(\(entry));const loaded=new Set(\(encoded).map(path=>chrome.runtime.getURL(path)));
          Object.defineProperty(globalThis,'importScripts',{configurable:true,value:function(...paths){
            for(const path of paths)if(!loaded.has(new URL(path,base).href))throw new Error('Dynamic worker imports require native service worker support.');
          }});
        })();
        """
        try Data(script.utf8).write(to: root.appendingPathComponent(loader), options: .atomic)
        try JSONSerialization.data(withJSONObject: ["entry": relative(worker), "scripts": paths])
            .write(to: root.appendingPathComponent("__soulo_classic_background.json"), options: .atomic)
        manifest["background"] = ["scripts": [loader] + paths, "persistent": false]
    }

    /// WebKit native API functions require their owning object as receiver.
    /// Chrome extensions also call i18n through detached references and Proxy.
    /// Plain JavaScript wrappers preserve that receiver in every calling form.
    private static func nativeBindingsJavaScript(synthesizedPanelPopup: Bool = false) -> String {
        let supportsRequestMethods: Bool
        if #available(iOS 26, *) { supportsRequestMethods = true }
        else { supportsRequestMethods = false }
        return #"""
    (()=>{
      // Some Chromium extensions read the brand list without checking for
      // Client Hints. WebKit has no Chromium brand to report.
      const navigator=globalThis.navigator;
      const inExtension=globalThis.location?.protocol==='webkit-extension:';
      // Page scripts (including a new-tab override) do not run in a content
      // script's world. Install the same fallback there before the publisher.
      if(inExtension && typeof document!=='undefined'){
        \#(idleCallbacks)
      }
      if(inExtension&&navigator&&!navigator.userAgentData){
        const ua=navigator.userAgent||'';
        const mobile=/\b(iPhone|iPad|iPod)\b/i.test(ua)||(/Macintosh/.test(ua)&&navigator.maxTouchPoints>1);
        const brands=Object.freeze([]),platform=mobile?'iOS':(/Macintosh/.test(ua)?'macOS':'');
        const lowEntropy=()=>({brands,mobile,platform});
        const version=ua.match(mobile?/\bOS ([\d_]+)/:/\bMac OS X ([\d_]+)/)?.[1]?.replaceAll('_','.')||'';
        try{Object.defineProperty(navigator,'userAgentData',{configurable:true,value:Object.freeze({
          ...lowEntropy(),toJSON:lowEntropy,
          async getHighEntropyValues(hints){
            const result=lowEntropy();
            if(hints.includes('fullVersionList'))result.fullVersionList=brands;
            if(hints.includes('platformVersion'))result.platformVersion=version;
            return result;
          }
        })});}catch(_){}
      }
      // Native namespace accessors can recreate weakly held JS wrappers after
      // GC. Keep their owners reachable so installed methods survive between
      // the bootstrap, publisher scripts and later user interactions.
      const retained=globalThis.__souloNativeBindingsObjects||(globalThis.__souloNativeBindingsObjects=[]);
      // Match the types accepted by native WebKit when it omits the enum.
      const resourceTypes={
        MAIN_FRAME:'main_frame',SUB_FRAME:'sub_frame',STYLESHEET:'stylesheet',SCRIPT:'script',IMAGE:'image',
        FONT:'font',OBJECT:'object',XMLHTTPREQUEST:'xmlhttprequest',PING:'ping',CSP_REPORT:'csp_report',
        MEDIA:'media',WEBSOCKET:'websocket',OTHER:'other'
      };
      const localResourceRuleset='\#(localExtensionRulesetID)';
      const publisherRulesets=ids=>Array.isArray(ids)?ids.filter(id=>id!==localResourceRuleset):ids;
      const wrapMethod=(owner,key,wrap)=>{
        const native=owner?.[key];
        if(typeof native!=='function'||native.__souloRulesetBinding)return;
        const bound=wrap(native,owner);
        Object.defineProperty(bound,'__souloRulesetBinding',{value:true});
        try{Object.defineProperty(owner,key,{configurable:true,writable:true,value:bound});}catch(_){}
      };
      const ungroupedTab=tab=>Number.isInteger(tab?.id)&&tab.groupId==null?{...tab,groupId:-1}:tab;
      const mapResult=(value,transform)=>Array.isArray(value)?value.map(transform):transform(value);
      const tabResultOwners=globalThis.__souloUngroupedTabResultOwners||(globalThis.__souloUngroupedTabResultOwners=new WeakSet());
      const wrapResult=(original,owner,transform)=>function(...args){
        const callback=args.at(-1);
        if(typeof callback==='function'){
          args[args.length-1]=function(value){return callback.call(this,mapResult(value,transform));};
          return Reflect.apply(original,owner,args);
        }
        const promise=Reflect.apply(original,owner,args);
        return typeof promise?.then==='function'?promise.then(value=>mapResult(value,transform)):promise;
      };
      const wrapTabResults=(owner,methods,transform)=>{
        if(!owner||tabResultOwners.has(owner))return;
        tabResultOwners.add(owner);
        for(const method of methods)wrapMethod(owner,method,(original,receiver)=>wrapResult(original,receiver,transform));
      };
      const wrapTabEvent=(owner,key,position)=>{
        const event=owner?.[key];
        const add=event?.addListener,remove=event?.removeListener,has=event?.hasListener;
        if(typeof add!=='function'||add.__souloUngroupedTabEvent||typeof remove!=='function'||typeof has!=='function')return;
        const listeners=new WeakMap();
        const addListener=function(listener,...filters){
          if(typeof listener!=='function')return add.call(event,listener,...filters);
          let callback=listeners.get(listener);
          if(!callback){
            callback=function(...args){
              if(args.length>position)args[position]=ungroupedTab(args[position]);
              return Reflect.apply(listener,this,args);
            };
            listeners.set(listener,callback);
          }
          return add.call(event,callback,...filters);
        };
        Object.defineProperty(addListener,'__souloUngroupedTabEvent',{value:true});
        try{
          Object.defineProperties(event,{
            removeListener:{configurable:true,writable:true,value:listener=>remove.call(event,listeners.get(listener)||listener)},
            hasListener:{configurable:true,writable:true,value:listener=>has.call(event,listeners.get(listener)||listener)},
            addListener:{configurable:true,writable:true,value:addListener}
          });
          if(!retained.includes(event))retained.push(event);
        }catch(_){}
      };
      let sessionRuleWrite=Promise.resolve();
      for(const namespace of [globalThis.chrome,globalThis.browser]){
        if(!namespace)continue;
        for(const object of [namespace,...['i18n','tabs','windows','action','browserAction','pageAction','runtime','extension','permissions','management','webRequest','declarativeNetRequest','webNavigation','scripting','storage'].map(key=>namespace[key])]){
          if(object&&!retained.includes(object))retained.push(object);
        }
        // AdGuard and Zotero ask for their own metadata without a management grant.
        // https://developer.chrome.com/docs/extensions/reference/api/management#method-getSelf
        const runtime=namespace.runtime;
        // Soulo has no enterprise policy provider. Treat a declared managed
        // storage area as empty and preserve WebKit's implementation when present.
        // https://developer.chrome.com/docs/extensions/reference/api/storage#property-managed
        const storage=namespace.storage;
        const declared=inExtension?runtime?.getManifest?.():null;
        const geckoID=declared?.browser_specific_settings?.gecko?.id??declared?.applications?.gecko?.id;
        const needsFirefoxBindings=geckoID==='{2e5ff8c8-32fe-46d0-9fc8-6b8986621f3c}'||geckoID==='firefox@tampermonkey.net';
        // These Firefox builds read policy without a Chromium managed_schema.
        if(storage&&!storage.managed&&(typeof declared?.storage?.managed_schema==='string'||
            (needsFirefoxBindings&&declared.permissions?.includes('storage')))){
          const listeners=new Set();
          const onChanged=Object.freeze({
            addListener(listener){if(typeof listener!=='function')throw new TypeError('Expected a storage change listener.');listeners.add(listener)},
            removeListener(listener){listeners.delete(listener)},
            hasListener(listener){return listeners.has(listener)},
            hasListeners(){return listeners.size>0}
          });
          function get(keys,callback){
            if(typeof keys==='function'){callback=keys;keys=undefined}
            const values=keys&&typeof keys==='object'&&!Array.isArray(keys)?{...keys}:{};
            if(typeof callback==='function'){Promise.resolve(values).then(callback);return}
            return Promise.resolve(values);
          }
          try{Object.defineProperty(storage,'managed',{configurable:true,value:Object.freeze({get,onChanged})})}catch(_){}
        }
        // These extensions ask for the host version on startup.
        // Do not advertise a Firefox API to packages that use it for detection.
        if((needsFirefoxBindings||geckoID==='Maps_Assist___Custom_Web_Search_VeyzPDMlKh@mapsassist.com'||
            geckoID==='{91aa5abe-9de4-4347-b7b5-322c38dd9271}'|| // Clippings
            geckoID==='move_tabs_hotkeys@jmmerz.github')&&typeof runtime.getBrowserInfo!=='function'){
          const getBrowserInfo=callback=>{
            const info={name:'Soulo',vendor:'DKluge',
            version:"\#(javaScriptString(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"))",
            buildID:"\#(javaScriptString(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"))"};
            if(typeof callback==='function'){Promise.resolve(info).then(callback);return}
            return Promise.resolve(info);
          };
          try{Object.defineProperty(runtime,'getBrowserInfo',{configurable:true,value:getBrowserInfo})}catch(_){}
        }
        if(inExtension&&typeof runtime?.getManifest==='function'&&typeof runtime?.getURL==='function'&&typeof namespace.management?.getSelf!=='function'){
          const localize=value=>{
            const message=/^__MSG_(.+)__$/.exec(value??'');
            return message&&typeof namespace.i18n?.getMessage==='function'?
              namespace.i18n.getMessage(message[1])||value:value??'';
          };
          const getInfo=async()=>{
            const manifest=runtime.getManifest();
            const access=await namespace.permissions?.getAll?.();
            const name=localize(manifest.name);
            const options=manifest.options_ui?.page??manifest.options_page;
            const info={
              id:runtime.id,name,shortName:localize(manifest.short_name)||name,
              description:localize(manifest.description),version:manifest.version,
              enabled:true,isApp:false,type:'extension',installType:'other',mayDisable:true,
              offlineEnabled:manifest.offline_enabled===true,
              optionsUrl:options?runtime.getURL(options):'',
              permissions:access?.permissions??[],hostPermissions:access?.origins??[]
            };
            if(manifest.homepage_url)info.homepageUrl=manifest.homepage_url;
            if(manifest.update_url)info.updateUrl=manifest.update_url;
            if(manifest.version_name)info.versionName=manifest.version_name;
            if(manifest.icons)info.icons=Object.entries(manifest.icons).map(([size,path])=>({size:Number(size),url:runtime.getURL(path)}));
            return info;
          };
          const getSelf=function(callback){
            if(arguments.length>1||(callback!==undefined&&typeof callback!=='function'))throw new TypeError('Invalid management.getSelf arguments.');
            const result=getInfo();
            if(typeof callback!=='function')return result;
            result.then(callback,()=>callback(undefined));
          };
          try{
            const management=namespace.management;
            const property={configurable:true,writable:true,value:management?getSelf:{getSelf}};
            Object.defineProperty(management??namespace,management?'getSelf':'management',property);
          }catch(_){}
        }
        if(!globalThis.chrome?.tabGroups&&!globalThis.browser?.tabGroups){
          // Chrome includes the ungrouped sentinel on every local tab. Older
          // WebKit omits it from both tab queries and toolbar click events.
          wrapTabResults(namespace.tabs,['query','get','getCurrent','create','update','duplicate','move','discard'],ungroupedTab);
          const populate=window=>Array.isArray(window?.tabs)?{...window,tabs:window.tabs.map(ungroupedTab)}:window;
          wrapTabResults(namespace.windows,['get','getCurrent','getLastFocused','getAll','create','update'],populate);
          wrapTabEvent(namespace.tabs,'onCreated',0);
          wrapTabEvent(namespace.tabs,'onUpdated',2);
          for(const action of [namespace.action,namespace.browserAction,namespace.pageAction]){
            wrapTabEvent(action,'onClicked',0);
          }
        }
        // SimpRead passes an exact page address to tabs.query. WebKit match
        // patterns reject explicit ports. Keep all other filters and only
        // return visible tabs whose full URL (including the port) is identical.
        if(declared?.homepage_url==='https://simpread.pro'&&namespace.tabs?.query&&!namespace.tabs.query.__souloExactPort){
          const tabs=namespace.tabs, original=tabs.query;
          const exactPort=function(...args){
            const url=args[0]?.url;
            if(typeof url!=='string'||!/^https?:\/\/[^\s\/@*?#]+:\d+\//i.test(url)||url.includes('*')||
               args.length>2||(args.length===2&&typeof args[1]!=='function')){
              return Reflect.apply(original,tabs,args);
            }
            let page;
            try{page=new URL(url)}catch(_){return Reflect.apply(original,tabs,args)}
            if(!page.port)return Reflect.apply(original,tabs,args);
            const query={...args[0],url:page.protocol+'//'+page.hostname+'/*'};
            const matching=values=>Array.isArray(values)?values.filter(tab=>tab?.url===page.href):values;
            if(args.length===2)return original.call(tabs,query,values=>args[1](matching(values)));
            return original.call(tabs,query).then(matching);
          };
          Object.defineProperty(exactPort,'__souloExactPort',{value:true});
          try{Object.defineProperty(tabs,'query',{configurable:true,writable:true,value:exactPort})}catch(_){}
        }
        const windows=namespace.windows,tabs=namespace.tabs;
        // Simple Gesture's batch-close confirmation still uses the legacy CSS API.
        // https://microsoftedge.microsoft.com/addons/detail/simple-gesture/hfhdokhgdkcaebhjdblfgafnimchimkd
        if(tabs&&typeof tabs.insertCSS!=='function'&&typeof namespace.scripting?.insertCSS==='function'){
          const scripting=namespace.scripting;
          const insertCSS=function(tabId,details,callback){
            if(tabId&&typeof tabId==='object'){
              callback=details;
              details=tabId;
              tabId=undefined;
            }
            if((tabId!==undefined&&!Number.isSafeInteger(tabId))||!details||typeof details!=='object'||
               details.matchAboutBlank||details.runAt!==undefined||
               (details.allFrames&&details.frameId!==undefined)||
               (details.code!==undefined)===(details.file!==undefined)||
               typeof (details.file??details.code)!=='string'||
               (details.cssOrigin!==undefined&&!['author','user'].includes(details.cssOrigin)))
              throw new TypeError('Invalid or unsupported tabs.insertCSS options.');
            const inject=id=>{
              const target={tabId:id};
              if(details.allFrames!==undefined)target.allFrames=details.allFrames;
              if(details.frameId!==undefined)target.frameIds=[details.frameId];
              const request={target,...(details.file!==undefined?{files:[details.file]}:{css:details.code})};
              if(details.cssOrigin!==undefined)request.origin=details.cssOrigin.toUpperCase();
              return typeof callback==='function'?scripting.insertCSS(request,callback):scripting.insertCSS(request);
            };
            if(tabId!==undefined)return inject(tabId);
            return tabs.query({active:true,currentWindow:true}).then(([tab])=>inject(tab?.id));
          };
          try{Object.defineProperty(tabs,'insertCSS',{configurable:true,writable:true,value:insertCSS});}catch(_){}
        }
        if(windows&&typeof windows.create!=='function'&&typeof windows.getCurrent==='function'&&typeof tabs?.create==='function'){
          // Older iOS WebKit exposes one browser window and omits windows.create.
          // Match the native Soulo delegate by opening its URLs in that window.
          const open=async(options={})=>{
            const {url,focused=true,incognito=false,type='normal',state='normal',tabId}=options;
            if(incognito||type!=='normal'||state!=='normal'||tabId!==undefined)
              throw new Error('Only standard browser tabs can be opened on this system.');
            const urls=Array.isArray(url)?url:url===undefined?[]:[url];
            if(urls.some(address=>typeof address!=='string')||typeof focused!=='boolean')
              throw new TypeError('Invalid windows.create options.');
            const window=await windows.getCurrent();
            if(!Number.isInteger(window?.id)||window.incognito)throw new Error('The browser window is unavailable.');
            const created=[];
            for(const address of urls.length?urls:[undefined]){
              const request={windowId:window.id,active:focused&&created.length===0};
              if(address!==undefined)request.url=address;
              created.push(await tabs.create(request));
            }
            return {...window,tabs:created};
          };
          const create=function(options,callback){
            if(typeof options==='function'){callback=options;options=undefined;}
            const operation=open(options);
            if(typeof callback!=='function')return operation;
            operation.then(callback,()=>callback(undefined));
          };
          try{Object.defineProperty(windows,'create',{configurable:true,writable:true,value:create});}catch(_){}
        }
        const installEnum=(object,name,values)=>{
          if(!object||object[name])return;
          try{Object.defineProperty(object,name,{value:Object.freeze(values),configurable:true,enumerable:true});}catch(_){}
        };
        installEnum(namespace.runtime,'OnInstalledReason',{
          INSTALL:'install',UPDATE:'update',CHROME_UPDATE:'chrome_update',SHARED_MODULE_UPDATE:'shared_module_update'
        });
        // Existing Chrome packages still call the deprecated getURL alias.
        // Native runtime.getURL keeps URL resolution within the current context.
        if (typeof runtime?.getURL === 'function') {
          const extension = namespace.extension || {};
          try {
            if (typeof extension.getURL !== 'function') {
              Object.defineProperty(extension, 'getURL', {
                configurable: true, writable: true, value: runtime.getURL.bind(runtime)
              });
            }
            if (!namespace.extension) {
              Object.defineProperty(namespace, 'extension', {configurable: true, value: extension});
            }
          } catch (_) {}
        }
        if (runtime && !runtime.onUpdateAvailable) {
          // Soulo installs extension updates after review. It has no staged,
          // background update to announce through Chrome's event.
          const listeners = new Set();
          try { Object.defineProperty(runtime, 'onUpdateAvailable', {configurable:true, value:{
            addListener(listener) { if (typeof listener === 'function') listeners.add(listener); },
            removeListener(listener) { listeners.delete(listener); },
            hasListener(listener) { return listeners.has(listener); },
            hasListeners() { return listeners.size > 0; }
          }}); } catch (_) {}
        }
        const permissions = namespace.permissions;
        const contains = permissions?.contains;
        if (typeof contains === 'function' && !contains.__souloPermissionQuery) {
          // Chrome extensions build origin queries from location.host, including
          // the port. WebKit host permissions cover all ports. Only translate
          // concrete HTTP(S) queries; never change a grant, request or removal.
          const queryOrigin = origin => {
            if (typeof origin !== 'string') return origin;
            const match = /^(https?:\/\/[a-zA-Z0-9.-]+):([0-9]{1,5})\/\*$/.exec(origin);
            return match && Number(match[2]) <= 65535 ? match[1] + '/*' : origin;
          };
          // Older WebKit throws on queries for unknown Chrome permissions.
          // An unsupported read-only query can report the permission absent.
          // Preserve native validation and all grants, requests and events.
          const wrapped = function(request, callback) {
            if (Array.isArray(request?.origins)) {
              const origins = request.origins.map(queryOrigin);
              if (origins.some((value, index) => value !== request.origins[index])) {
                const args = Array.from(arguments);
                args[0] = {...request, origins};
                return Reflect.apply(contains, permissions, args);
              }
            }
            try { return Reflect.apply(contains, permissions, arguments); }
            catch (error) {
              const name = request && Object.keys(request).length === 1 && Array.isArray(request.permissions)
                && request.permissions.length === 1 ? request.permissions[0] : null;
              if (!['privacy','clipboardRead','debugger','webRequestBlocking','tabGroups'].includes(name) || (name==='privacy' && namespace.privacy) || arguments.length > 2
                  || (callback !== undefined && typeof callback !== 'function')
                  || !String(error).includes("'" + name + "' is not a valid permission")) throw error;
              if (callback) { queueMicrotask(() => callback(false)); return; }
              return Promise.resolve(false);
            }
          };
          Object.defineProperty(wrapped, '__souloPermissionQuery', {value:true});
          try { Object.defineProperty(permissions, 'contains', {configurable:true, writable:true, value:wrapped}); } catch (_) {}
        }
        installEnum(namespace.webRequest,'ResourceType',resourceTypes);
        installEnum(namespace.scripting,'ExecutionWorld',{ISOLATED:'ISOLATED',MAIN:'MAIN'});
        installEnum(namespace.tabs,'TabStatus',{UNLOADED:'unloaded',LOADING:'loading',COMPLETE:'complete'});
        installEnum(namespace.storage,'AccessLevel',{
          TRUSTED_CONTEXTS:'TRUSTED_CONTEXTS',TRUSTED_AND_UNTRUSTED_CONTEXTS:'TRUSTED_AND_UNTRUSTED_CONTEXTS'
        });
        const rules=namespace.declarativeNetRequest;
        // WebKit methods require their native receiver. Chromium packages
        // commonly destructure runtime.getManifest before registering events.
        if(inExtension&&!rules)wrapMethod(runtime,'getManifest',(original,owner)=>original.bind(owner));
        if(rules){
          // Ruleset managers compare these lists to the publisher's own IDs.
          // Hide the local-resource guard from those lists and keep it enabled.
          wrapMethod(runtime,'getManifest',(original,owner)=>function(){
            const manifest=Reflect.apply(original,owner,arguments);
            const network=manifest?.declarative_net_request;
            if(!network?.rule_resources?.some(entry=>entry.id===localResourceRuleset))return manifest;
            const entries=network.rule_resources.filter(entry=>entry.id!==localResourceRuleset);
            const effective={...manifest};
            if(entries.length)effective.declarative_net_request={...network,rule_resources:entries};
            else delete effective.declarative_net_request;
            return effective;
          });
          wrapMethod(rules,'getEnabledRulesets',(original,owner)=>function(callback){
            if(arguments.length===0)return Reflect.apply(original,owner,[]).then(publisherRulesets);
            if(arguments.length!==1||typeof callback!=='function')return Reflect.apply(original,owner,arguments);
            return Reflect.apply(original,owner,[ids=>callback(publisherRulesets(ids))]);
          });
          wrapMethod(rules,'updateEnabledRulesets',(original,owner)=>function(...args){
            const options=args[0];
            if(Array.isArray(options?.disableRulesetIds)&&options.disableRulesetIds.includes(localResourceRuleset)){
              args[0]={...options,disableRulesetIds:publisherRulesets(options.disableRulesetIds)};
            }
            return Reflect.apply(original,owner,args);
          });
          installEnum(rules,'ResourceType',resourceTypes);
          installEnum(rules,'RuleActionType',{
            BLOCK:'block',REDIRECT:'redirect',ALLOW:'allow',UPGRADE_SCHEME:'upgradeScheme',
            MODIFY_HEADERS:'modifyHeaders',ALLOW_ALL_REQUESTS:'allowAllRequests'
          });
          installEnum(rules,'HeaderOperation',{APPEND:'append',SET:'set',REMOVE:'remove'});
          installEnum(rules,'DomainType',{FIRST_PARTY:'firstParty',THIRD_PARTY:'thirdParty'});
          // Older WebKit can accept a block rule and ignore its method
          // constraint. Reject the update before it blocks other methods.
          const methodBlockUnsupported=options=>!\#(supportsRequestMethods)&&Array.isArray(options?.addRules)&&
            options.addRules.some(rule=>rule?.action?.type==='block'&&
              (rule.condition?.requestMethods?.length||rule.condition?.excludedRequestMethods?.length));
          const rejectMethodBlock=callback=>{
            const error=new Error('This WebKit version does not support blocking rules limited to HTTP methods.');
            if(typeof callback==='function')throw error;
            return Promise.reject(error);
          };
          if(!\#(supportsRequestMethods)){
            wrapMethod(rules,'updateDynamicRules',(original,owner)=>function(options,callback){
              if(methodBlockUnsupported(options))return rejectMethodBlock(callback);
              return Reflect.apply(original,owner,arguments);
            });
          }
          const update=rules.updateSessionRules;
          if(typeof update==='function'&&!update.__souloSerializedSessionRules){
            function normalizeSessionRuleHeaders(options){
              if(!Array.isArray(options.addRules))return options;
              let changed=false;
              const addRules=options.addRules.map(rule=>{
                const action=rule?.action;
                if(action?.type!=='modifyHeaders')return rule;
                const hasName=(header,name)=>typeof header?.header==='string'&&header.header.toLowerCase()===name;
                const removesAlias=header=>header?.operation==='remove'&&hasName(header,'referrer');
                const removesPolicyValue=header=>header?.operation==='remove'&&hasName(header,'same-origin');
                let {requestHeaders,responseHeaders}=action;
                if(Array.isArray(requestHeaders)&&requestHeaders.some(header=>hasName(header,'referer'))&&requestHeaders.some(removesAlias)){
                  requestHeaders=requestHeaders.filter(header=>!removesAlias(header));
                }
                // Some CORS rules list the policy value `same-origin` as a
                // response header. WebKit rejects the whole rule on that entry.
                if(Array.isArray(responseHeaders)&&responseHeaders.some(header=>header?.operation==='set'&&hasName(header,'access-control-allow-origin'))
                    &&responseHeaders.some(removesPolicyValue)){
                  responseHeaders=responseHeaders.filter(header=>!removesPolicyValue(header));
                }
                if(requestHeaders===action.requestHeaders&&responseHeaders===action.responseHeaders)return rule;
                changed=true;
                const normalized={...action};
                if(requestHeaders!==action.requestHeaders)normalized.requestHeaders=requestHeaders;
                if(responseHeaders!==action.responseHeaders)normalized.responseHeaders=responseHeaders;
                return {...rule,action:normalized};
              });
              return changed?{...options,addRules}:options;
            }
            // Overlapping promise writes from an extension background can
            // collide in WebKit's session-rules database savepoints.
            const wrapped=function(options,callback){
              if(methodBlockUnsupported(options))return rejectMethodBlock(callback);
              if(arguments.length!==1||!options||typeof options!=='object'||Array.isArray(options)){
                return Reflect.apply(update,rules,arguments);
              }
              const result=sessionRuleWrite.then(()=>Reflect.apply(update,rules,[normalizeSessionRuleHeaders(options)]));
              sessionRuleWrite=result.then(()=>{},()=>{});
              return result;
            };
            Object.defineProperty(wrapped,'__souloSerializedSessionRules',{value:true});
            try{Object.defineProperty(rules,'updateSessionRules',{configurable:true,writable:true,value:wrapped});}catch(_){}
          }
        }
      }
      for(const api of [globalThis.chrome?.i18n,globalThis.browser?.i18n]){
        if(!api)continue;
        for(const key of ['getMessage','getUILanguage','getAcceptLanguages','detectLanguage','getSystemUILanguage','getPreferredSystemLanguages']){
          const original=api[key];
          if(typeof original!=='function'||original.__souloNativeBinding)continue;
          const wrapped=function(...args){return Reflect.apply(original,api,args);};
          Object.defineProperty(wrapped,'__souloNativeBinding',{value:true});
          try{Object.defineProperty(api,key,{value:wrapped,configurable:true,writable:true});}
          catch(_){try{api[key]=wrapped;}catch(_){}}
        }
      }
      const api=globalThis.chrome||globalThis.browser;
      if(!api)return;
      const manifest=api.runtime?.getManifest?.();
      const panel=manifest?.side_panel?.default_path, action=api.action;
      if(typeof panel==='string'&&panel&&manifest.permissions?.includes('sidePanel')&&
         typeof action?.setPopup==='function'&&typeof action?.getPopup==='function'){
        const synthesized=\#(synthesizedPanelPopup), popup=synthesized?'':manifest.action?.default_popup||'';
        const session=api.storage?.session, key='__souloSidePanelOptions';
        let memory={}, pending=Promise.resolve();
        const read=async()=>session?(await session.get(key))[key]||{}:memory;
        const write=async state=>{memory=state;if(session)await session.set({[key]:state});};
        const queue=operation=>{
          const result=pending.then(operation);
          pending=result.then(()=>{},()=>{});
          return result;
        };
        const choices=(state,tabId)=>({path:panel,enabled:true,...state.default,...state.tabs?.[tabId],...(tabId===undefined?{}:{tabId})});
        const validatePath=path=>{
          const base=new URL(api.runtime.getURL('/')), target=new URL(path,base);
          if(typeof path!=='string'||!path||target.protocol!==base.protocol||target.host!==base.host)
            throw new TypeError('The side panel path must be an extension resource.');
          return target.pathname.slice(1)+target.search+target.hash;
        };
        const restorePopup=async(target,panelPath,replacement)=>{
          const current=await action.getPopup(target);
          const base=api.runtime.getURL('/');
          // Disabling a panel can race with the extension configuring its own popup.
          if(current&&new URL(current,base).href===new URL(panelPath,base).href)
            await action.setPopup({...target,popup:replacement});
        };
        const updatePopup=async(previous,state,tabId)=>{
          const target=tabId===undefined?{}:{tabId}, options=choices(state,tabId);
          if(state.behavior&&options.enabled)await action.setPopup({...target,popup:options.path});
          else if(previous.behavior||synthesized)await restorePopup(target,choices(previous,tabId).path,popup);
        };
        for(const namespace of [globalThis.chrome,globalThis.browser]){
          if(!namespace||namespace.sidePanel)continue;
          const sidePanel={
            setPanelBehavior({openPanelOnActionClick}){return queue(async()=>{
              if(typeof openPanelOnActionClick!=='boolean')throw new TypeError('openPanelOnActionClick must be a boolean.');
              const previous=await read(), state={...previous,behavior:openPanelOnActionClick};
              await updatePopup(previous,state);
              const tabs=await api.tabs?.query?.({});
              for(const tab of tabs||[])if(state.tabs?.[tab.id])await updatePopup(previous,state,tab.id);
              await write(state);
            });},
            async getPanelBehavior(){return {openPanelOnActionClick:(await read()).behavior===true};},
            async getOptions({tabId}={}){return choices(await read(),tabId);},
            setOptions({tabId,path,enabled}){return queue(async()=>{
              const previous=await read(), state={...previous}, values={};
              if(path!==undefined)values.path=validatePath(path);
              if(enabled!==undefined){
                if(typeof enabled!=='boolean')throw new TypeError('The side panel enabled flag must be a boolean.');
                values.enabled=enabled;
              }
              if(tabId===undefined)state.default={...state.default,...values};
              else{
                if(!Number.isInteger(tabId)||tabId<0)throw new TypeError('Invalid side panel tab.');
                await api.tabs.get(tabId);
                const tabs=state.tabs||{};
                state.tabs={...tabs,[tabId]:{...tabs[tabId],...values}};
              }
              if(state.behavior)await updatePopup(previous,state,tabId);
              await write(state);
            });},
            async open({windowId,tabId}={}){
              if(typeof action.openPopup!=='function')throw new Error('Opening a side panel requires the extension toolbar action.');
              const tab=tabId===undefined?(await api.tabs.query(windowId===undefined?{active:true,currentWindow:true}:{active:true,windowId}))[0]:await api.tabs.get(tabId);
              if(!tab?.active)throw new Error('The side panel requires the active tab.');
              const state=await read(), options=choices(state,tab.id);
              if(!options.enabled)throw new Error('The side panel is disabled for this tab.');
              const target={tabId:tab.id}, previousPopup=await action.getPopup(target);
              await action.setPopup({...target,popup:options.path});
              try{await action.openPopup({windowId:tab.windowId});}
              finally{await restorePopup(target,options.path,previousPopup||'');}
            }
          };
          try{Object.defineProperty(namespace,'sidePanel',{configurable:true,value:Object.freeze(sidePanel)});}catch(_){}
        }
      }
      // iPhone exposes ManagedMediaSource instead of MediaSource. Let injected
      // hook scripts reach that real native prototype during synchronous setup,
      // then restore the website's feature detection before returning. No UA,
      // player selection, or permanent website API polyfill is installed.
      if(api.scripting?.executeScript&&!api.scripting.executeScript.__souloNativeBinding){
        const scripting=api.scripting,original=scripting.executeScript;
        const wrapped=function(details,callback){
          if(details?.world!=='MAIN'||!Array.isArray(details.files)||!details.files.length||details.files.some(file=>typeof file!=='string'))return Reflect.apply(original,scripting,arguments);
          const request={...details,files:['__soulo_media_source_enter.js',...details.files,'__soulo_media_source_exit.js']};
          const filter=values=>values?.filter(value=>value.result?.__souloMediaSourceScope!==1);
          // WebKit reports per-file exceptions in the results and continues to
          // the exit file. Keep callbacks inside its native lastError scope.
          if(typeof callback==='function')return Reflect.apply(original,scripting,[request,values=>callback(filter(values))]);
          return Reflect.apply(original,scripting,[request]).then(filter);
        };
        Object.defineProperty(wrapped,'__souloNativeBinding',{value:true});
        try{Object.defineProperty(scripting,'executeScript',{value:wrapped,configurable:true,writable:true});}catch(_){}
      }
      // Chrome accepts tab ID 0 and reports a missing tab asynchronously.
      // WebKit reserves 0 and throws before invoking the callback, which can
      // interrupt an extension restoring its default media-control selection.
      if(api.tabs?.get&&!api.tabs.get.__souloNativeBinding){
        const tabs=api.tabs,original=tabs.get;
        const wrapped=function(...args){
          try{return Reflect.apply(original,tabs,args);}
          catch(error){
            if(args[0]!==0)throw error;
            const callback=args[1];
            if(typeof callback!=='function')return Promise.reject(error);
            // Native lastError is a host accessor; JS cannot shadow it. Use an
            // unallocated positive sentinel to enter WebKit's real missing-tab
            // callback/error scope. Soulo never issues IDs near this value.
            return Reflect.apply(original,tabs,[Number.MAX_SAFE_INTEGER,callback]);
          }
        };
        Object.defineProperty(wrapped,'__souloNativeBinding',{value:true});
        try{Object.defineProperty(tabs,'get',{value:wrapped,configurable:true,writable:true});}catch(_){}
      }
      // Safari omits Chrome's option-enum objects. Expose only option values
      // that its native events support; optional EXTRA_HEADERS stays absent.
      if(api.webRequest)for(const [key,values] of Object.entries({
        OnBeforeSendHeadersOptions:{REQUEST_HEADERS:'requestHeaders'},
        OnSendHeadersOptions:{REQUEST_HEADERS:'requestHeaders'},
        OnHeadersReceivedOptions:{RESPONSE_HEADERS:'responseHeaders'},
        OnResponseStartedOptions:{RESPONSE_HEADERS:'responseHeaders'}
      }))if(!api.webRequest[key])try{Object.defineProperty(api.webRequest,key,{value:values,configurable:true});}catch(_){}
      const navigation=api.webNavigation,tabs=api.tabs;
      \#(WebExtensionRequestEventCompatibility.javaScript)(api,navigation,retained,wrapMethod);
      if(navigation?.getAllFrames){
        const missingFrameTree=message=>/(?:^|\s)(?:tab|main frame) not found\.?$/i.test(message||'');
        wrapMethod(navigation,'getAllFrames',(original,owner)=>function(details,callback){
          if(!Number.isInteger(details?.tabId)||details.tabId<=0||arguments.length>2||
            (callback!==undefined&&typeof callback!=='function'))return Reflect.apply(original,owner,arguments);
          if(typeof callback==='function'){
            return Reflect.apply(original,owner,[details,frames=>{
              // Chromium returns no frame result for either a closed tab or
              // one without renderer contents. Leave the native error scope first.
              if(missingFrameTree(api.runtime?.lastError?.message))queueMicrotask(()=>callback(null));
              else callback(frames);
            }]);
          }
          const result=Reflect.apply(original,owner,arguments);
          if(typeof result?.catch!=='function')return result;
          return result.catch(error=>{
            if(missingFrameTree(error?.message))return null;
            throw error;
          });
        });
      }
      const matchesNavigationURL=(url,filter)=>{
          if(!filter?.url)return true;
          const parsed=new URL(url);
          return filter.url.some(rule=>Object.entries(rule).every(([key,value])=>{
            if(key==='schemes')return value.includes(parsed.protocol.slice(0,-1));
            if(key==='ports')return value.some(port=>Array.isArray(port)?Number(parsed.port|| (parsed.protocol==='https:'?443:80))>=port[0]&&Number(parsed.port||(parsed.protocol==='https:'?443:80))<=port[1]:Number(parsed.port||(parsed.protocol==='https:'?443:80))===port);
            if(key==='urlMatches')return new RegExp(value).test(url);
            if(key==='originAndPathMatches')return new RegExp(value).test(parsed.origin+parsed.pathname);
            const part=key.startsWith('host')?parsed.hostname:key.startsWith('path')?parsed.pathname:key.startsWith('query')?parsed.search.slice(1):url;
            if(key.endsWith('Equals'))return part===value;
            if(key.endsWith('Contains'))return part.includes(value);
            if(key.endsWith('Prefix'))return part.startsWith(value);
            if(key.endsWith('Suffix'))return part.endsWith(value);
            return false;
          }));
      };
      if(navigation&&!navigation.onCreatedNavigationTarget&&tabs?.onCreated){
        const listeners=new Map();
        const receive=async tab=>{
          const url=tab.pendingUrl||tab.url;
          if(!listeners.size||tab.incognito||!url||!Number.isInteger(tab.id)||!Number.isInteger(tab.openerTabId))return;
          try{
            if(!await api.permissions?.contains({permissions:['webNavigation']}))return;
          }catch(_){return;}
          // Soulo supplies a native opener for browser-created tabs when
          // WebKit identifies the source as the main frame.
          const details={tabId:tab.id,sourceTabId:tab.openerTabId,sourceFrameId:0,sourceProcessId:-1,url,timeStamp:Date.now()};
          for(const [listener,filter] of listeners){
            try{if(matchesNavigationURL(url,filter))listener(details);}catch(error){console.error(error);}
          }
        };
        const event={
          addListener(listener,filter){
            if(typeof listener!=='function')throw new TypeError('Navigation listener must be a function.');
            if(listeners.has(listener))return;
            if(!listeners.size)tabs.onCreated.addListener(receive);
            listeners.set(listener,filter);
          },
          removeListener(listener){if(listeners.delete(listener)&&!listeners.size)tabs.onCreated.removeListener(receive);},
          hasListener(listener){return listeners.has(listener);},
          hasListeners(){return listeners.size>0;}
        };
        try{Object.defineProperty(navigation,'onCreatedNavigationTarget',{value:event,configurable:true});}catch(_){}
      }
      if(navigation&&(!navigation.onHistoryStateUpdated||!navigation.onReferenceFragmentUpdated)&&tabs?.onUpdated&&navigation.getFrame){
        const documents=new Map(),subscriptions=new Map(),pending=new Map();
        let observing=false,initialQuery;
        const hasListeners=()=>[...subscriptions.values()].some(listeners=>listeners.size);
        // A tab can close or navigate again during either WebKit round trip.
        // Only the latest lookup may run fallback code or publish an event.
        async function refresh(tabId,notify=false){
          if(!Number.isSafeInteger(tabId)||tabId<=0||!hasListeners())return;
          const lookup={};
          pending.set(tabId,lookup);
          try{
            const frame=await navigation.getFrame({tabId,frameId:0});
            if(pending.get(tabId)!==lookup)return;
            let current;
            if(frame?.documentId)current={url:frame.url,id:frame.documentId};
            else{
              if(!api.scripting?.executeScript)return;
              const result=await api.scripting.executeScript({target:{tabId,frameIds:[0]},func:()=>({url:location.href,id:String(performance.timeOrigin)})});
              if(pending.get(tabId)!==lookup)return;
              current=result?.[0]?.result;
            }
            if(!current?.id||typeof current.url!=='string')return;
            const before=documents.get(tabId);
            documents.set(tabId,current);
            if(!notify||!before||before.id!==current.id||before.url===current.url)return;
            const details={tabId,frameId:0,parentFrameId:-1,url:current.url,timeStamp:Date.now(),documentId:current.id,documentLifecycle:'active',frameType:'outermost_frame'};
            const fragmentOnly=before.url.split('#')[0]===current.url.split('#')[0];
            for(const [name,listeners] of subscriptions){
              if(name==='onReferenceFragmentUpdated'&&!fragmentOnly)continue;
              for(const [listener,filter] of listeners)if(matchesNavigationURL(current.url,filter))try{listener(details);}catch(error){console.error(error);}
            }
          }catch(_){}finally{if(pending.get(tabId)===lookup)pending.delete(tabId);}
        }
        function seed(tabId){
          if(!pending.has(tabId)&&!documents.has(tabId))return refresh(tabId);
        }
        function start(){
          if(!observing){
            observing=true;
            tabs.onUpdated.addListener((tabId,change)=>{if(change.url)return refresh(tabId,true);});
            navigation.onCommitted?.addListener(details=>{if(details.frameId===0)return refresh(details.tabId);});
            tabs.onActivated?.addListener(details=>seed(details.tabId));
            tabs.onRemoved?.addListener(tabId=>{
              documents.delete(tabId);
              pending.delete(tabId);
              initialQuery?.add(tabId);
            });
          }
          const closed=initialQuery=new Set();
          tabs.query({active:true,currentWindow:true}).then(values=>{
            if(initialQuery===closed)for(const tab of values)if(!closed.has(tab.id))seed(tab.id);
          },()=>{}).finally(()=>{if(initialQuery===closed)initialQuery=null;});
        }
        for(const name of ['onHistoryStateUpdated','onReferenceFragmentUpdated']){
          if(navigation[name])continue;
          const listeners=new Map();
          const event={
            addListener(listener,filter){
              const first=!hasListeners();
              listeners.set(listener,filter);
              if(first)start();
            },
            removeListener(listener){
              if(listeners.delete(listener)&&!hasListeners()){
                documents.clear();
                pending.clear();
                initialQuery=null;
              }
            },
            hasListener(listener){return listeners.has(listener);},hasListeners(){return listeners.size>0;}
          };
          try{Object.defineProperty(navigation,name,{value:event,configurable:true});subscriptions.set(name,listeners);}catch(_){}
        }
      }
    })();
    """# + WebExtensionBlobScript.javaScript + ExtensionFrameMessagingScript.javaScript + ExtensionMediaLayoutScript.javaScript + WebExtensionClipboardPolicy.javaScript + WebExtensionTouchInput.javaScript + WebExtensionMediaStartup.javaScript + WebExtensionDialogLayout.javaScript
    }

    /// Keep extensions that initialize optional desktop debugging features
    /// from crashing before they can register unrelated background features.
    private static let unavailableDebuggerBackground = #"""
    ;(()=>{
      const event=()=>{
        const listeners=new Set();
        return Object.freeze({
          addListener(listener){if(typeof listener==='function')listeners.add(listener);},
          removeListener(listener){listeners.delete(listener);},
          hasListener(listener){return listeners.has(listener);},
          hasListeners(){return listeners.size>0;}
        });
      };
      const unavailable=(...args)=>{
        const error=new Error('Extension debugging is unavailable on iOS.');
        if(typeof args[args.length-1]==='function')throw error;
        return Promise.reject(error);
      };
      for(const api of [globalThis.chrome,globalThis.browser]){
        if(!api||api.debugger)continue;
        const debuggerAPI=Object.freeze({
          onEvent:event(),onDetach:event(),
          getTargets(callback){
            if(typeof callback==='function'){Promise.resolve().then(()=>callback([]));return;}
            return Promise.resolve([]);
          },
          attach:unavailable,detach:unavailable,sendCommand:unavailable
        });
        try{Object.defineProperty(api,'debugger',{value:debuggerAPI,configurable:true});}catch(_){}
      }
    })();
    """#

    // Infinity sizes the whole search control from desktop viewport ratios,
    // producing a 16pt field on a phone. Its shadow DOM inherits these variables.
    private static let compactNewTabStyles = #"""
    (()=>{
      if (typeof document === 'undefined' || location.protocol !== 'webkit-extension:') return;
      const runtime = globalThis.browser?.runtime || globalThis.chrome?.runtime;
      const page = runtime?.getManifest?.()?.chrome_url_overrides?.newtab;
      if (!page || location.pathname !== new URL(runtime.getURL(page)).pathname) return;
      async function fitSearch() {
        await customElements.whenDefined('newtab-main');
        const main = document.querySelector('newtab-main');
        if (!main) return;
        await main?.updateComplete;
        await customElements.whenDefined('newtab-search');
        const search = main?.shadowRoot?.querySelector('newtab-search');
        await search?.updateComplete;
        const root = search?.shadowRoot;
        if (!root || root.querySelector('style[data-soulo-compact]')) return;
        const style = document.createElement('style');
        style.dataset.souloCompact = '';
        style.textContent = `
          @media (max-width: 600px) and (min-height: 460px) {
            .newtab-search {
              --search-height: 44px;
              --search-width: min(84vw, 460px);
              --search-ratio: 0.75;
              max-width: 88vw;
            }
            .search-type {
              margin: 0 0 10px;
              justify-content: space-evenly;
              overflow-x: auto;
              scrollbar-width: none;
            }
            .search-type .search-type-item {
              white-space: nowrap;
              padding: 6px 8px;
              margin: 0;
              font-size: 14px;
              font-weight: 500;
              text-shadow: 0 1px 4px #0008;
            }
            .search-type .search-type-item:not(.active) { opacity: .85; }
            .search-card-input { font-size: 16px; }
          }`;
        root.appendChild(style);
      }
      const apply = () => fitSearch().catch(()=>{});
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded',apply,{once:true});
      else apply();
    })();
    """#

    private static func installNativeBindings(_ nativeBindings: String, in root: URL, manifest: inout [String: Any]) throws {
        let overrides = manifest["chrome_url_overrides"] as? [String: Any]
        let newTabStyle = (overrides?["newtab"] as? String)?.isEmpty == false ? compactNewTabStyles : ""
        let source = nativeBindings + WebExtensionFastStreamSourceAdapter.source(in: root) + "\n" + newTabStyle
        try Data(source.utf8).write(to: root.appendingPathComponent(nativeBindingsFilename), options: .atomic)
        try Data("globalThis.__souloFrameDocumentRequested=true;globalThis.__souloInstallExtensionFrameDocument?.();".utf8)
            .write(to: root.appendingPathComponent(ExtensionFrameMessagingScript.documentFilename), options: .atomic)
        let declaresDebugger = (manifest["permissions"] as? [String])?.contains("debugger") == true
        var backgroundBootstrap = "globalThis.__souloInstallExtensionFrameBackground?.();globalThis.__souloInstallCrossExtensionRelay?.();"
            + (declaresDebugger ? unavailableDebuggerBackground : "")
            + (try WebExtensionQuickSnipAdapter.prepare(in: root, manifest: manifest))
        if #available(iOS 27, *), WebExtensionAdGuardAdapter.matches(manifest) {
            if let file = try? resourceURL(WebExtensionAdGuardAdapter.entry, in: root) {
                try WebExtensionAdGuardAdapter.prepareOptionalAPIs(in: file)
            }
            backgroundBootstrap += WebExtensionAdGuardAdapter.script
        }
        try Data(backgroundBootstrap.utf8)
            .write(to: root.appendingPathComponent(ExtensionFrameMessagingScript.backgroundFilename), options: .atomic)
        try Data(#"""
        (()=>{const state=globalThis.__souloMediaSourceScope;
        if(state&&globalThis.MediaSource===state.native)state.depth++;
        else if(typeof globalThis.MediaSource==='undefined'&&typeof globalThis.ManagedMediaSource==='function'){
          Object.defineProperty(globalThis,'__souloMediaSourceScope',{configurable:true,value:{native:globalThis.ManagedMediaSource,depth:1,previous:Object.getOwnPropertyDescriptor(globalThis,'MediaSource')}});
          Object.defineProperty(globalThis,'MediaSource',{configurable:true,writable:true,value:globalThis.ManagedMediaSource});
        }return {__souloMediaSourceScope:1};})();
        """#.utf8).write(to: root.appendingPathComponent("__soulo_media_source_enter.js"), options: .atomic)
        try Data(#"""
        (()=>{const state=globalThis.__souloMediaSourceScope;if(state&&--state.depth===0){
          if(globalThis.MediaSource===state.native){if(state.previous)Object.defineProperty(globalThis,'MediaSource',state.previous);else delete globalThis.MediaSource;}
          delete globalThis.__souloMediaSourceScope;
        }return {__souloMediaSourceScope:1};})();
        """#.utf8).write(to: root.appendingPathComponent("__soulo_media_source_exit.js"), options: .atomic)
        // A generated event page owns the background listener. On subsequent
        // launches it must not also register as a tab frame and intercept fetch.
        let backgroundPage = (manifest["background"] as? [String: Any])?["page"] as? String
        if let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let page as URL in files where ["html", "htm"].contains(page.pathExtension.lowercased()) {
                if backgroundPage == utf8BackgroundFilename, page.lastPathComponent == utf8BackgroundFilename,
                   page.standardizedFileURL == root.appendingPathComponent(utf8BackgroundFilename).standardizedFileURL {
                    let tag = "<script src=\"/\(ExtensionFrameMessagingScript.documentFilename)\"></script>"
                    if let html = try? String(contentsOf: page, encoding: .utf8), html.hasPrefix(tag + "<!doctype html>") {
                        try Data(html.dropFirst(tag.count).utf8).write(to: page, options: .atomic)
                    }
                    continue
                }
                try injectCompatibilityScript(filename: ExtensionFrameMessagingScript.documentFilename, into: page)
                try injectCompatibilityScript(filename: nativeBindingsFilename, into: page)
            }
        }
        if var scripts = manifest["content_scripts"] as? [[String: Any]] {
            for index in scripts.indices {
                guard var files = scripts[index]["js"] as? [String] else { continue }
                if !files.contains(nativeBindingsFilename) { files.insert(nativeBindingsFilename, at: 0) }
                if !files.contains(idleCallbacksFilename), files.contains(where: { reference in
                    guard reference != nativeBindingsFilename, let script = try? resourceURL(reference, in: root),
                          let bytes = try? Data(contentsOf: script, options: .mappedIfSafe) else { return false }
                    return bytes.range(of: Data("requestIdleCallback(".utf8)) != nil
                }) {
                    files.insert(idleCallbacksFilename, at: 0)
                }
                if files.contains(idleCallbacksFilename) {
                    try Data(idleCallbacks.utf8).write(to: root.appendingPathComponent(idleCallbacksFilename), options: .atomic)
                }
                scripts[index]["js"] = files
            }
            manifest["content_scripts"] = scripts
        }
        guard var background = manifest["background"] as? [String: Any] else { return }
        if var scripts = background["scripts"] as? [String] {
            scripts.removeAll { $0 == nativeBindingsFilename || $0 == ExtensionFrameMessagingScript.backgroundFilename }
            scripts.insert(contentsOf: [nativeBindingsFilename, ExtensionFrameMessagingScript.backgroundFilename], at: 0)
            background["scripts"] = scripts
        } else if let worker = background["service_worker"] as? String {
            let isModule = (background["type"] as? String)?.lowercased() == "module"
            let original = try originalWorkerURL(worker, isModule: isModule, in: root)
            let base = root.resolvingSymlinksInPath().standardizedFileURL
            let directory = String(original.deletingLastPathComponent().path.dropFirst(base.path.count))
                .split(separator: "/").map(String.init)
            let wrapper = (directory + ["__soulo_webextension_background_bindings.js"]).joined(separator: "/")
            let binding = directory.isEmpty ? "./" + nativeBindingsFilename : String(repeating: "../", count: directory.count) + nativeBindingsFilename
            let frameBinding = directory.isEmpty ? "./" + ExtensionFrameMessagingScript.backgroundFilename
                : String(repeating: "../", count: directory.count) + ExtensionFrameMessagingScript.backgroundFilename
            let entry = javaScriptString("./" + original.lastPathComponent)
            let source = isModule ? "import \"\(binding)\";\nimport \"\(frameBinding)\";\nimport \"\(entry)\";\n"
                : "importScripts(\"\(binding)\", \"\(frameBinding)\", \"\(entry)\");\n"
            try Data(source.utf8).write(to: try resourceURL(wrapper, in: root), options: .atomic)
            background["service_worker"] = wrapper
        }
        manifest["background"] = background
    }

    private static func installBlobBackground(_ nativeBindings: String, in root: URL, manifest: inout [String: Any]) throws {
        let name = WebExtensionBlobScript.backgroundFilename
        let source = nativeBindings + "\nglobalThis.__souloInstallBlobRelay?.();\n"
        try Data(source.utf8).write(to: root.appendingPathComponent(name), options: .atomic)
        var background = manifest["background"] as? [String: Any] ?? ["scripts": [String](), "persistent": false]
        if var scripts = background["scripts"] as? [String] {
            if !scripts.contains(name) { scripts.insert(name, at: 0) }
            background["scripts"] = scripts
        }
        manifest["background"] = background
    }

    private static func normalizeWildcardPort(_ pattern: String) -> String {
        guard let separator = pattern.range(of: "://"),
              ["http", "https", "*"].contains(String(pattern[..<separator.lowerBound])),
              let path = pattern[separator.upperBound...].firstIndex(of: "/") else { return pattern }
        let authority = pattern[separator.upperBound..<path]
        guard authority.hasSuffix(":*"), authority.count > 2,
              !authority.contains("@") else { return pattern }
        return String(pattern[..<separator.upperBound]) + authority.dropLast(2) + pattern[path...]
    }

    private static func extensionPages(in manifest: [String: Any]) -> Set<String> {
        var pages = Set<String>()
        for key in ["action", "browser_action", "page_action"] {
            if let values = manifest[key] as? [String: Any],
               let popup = values["default_popup"] as? String,
               !popup.isEmpty {
                pages.insert(popup)
            }
        }
        pages.formUnion(optionPageReferences(in: manifest))
        if let background = manifest["background"] as? [String: Any],
           let page = background["page"] as? String, !page.isEmpty { pages.insert(page) }
        return pages
    }

    private static func optionPageReferences(in manifest: [String: Any]) -> [String] {
        let options = manifest["options_ui"] as? [String: Any]
        return [options?["page"] as? String, manifest["options_page"] as? String]
            .compactMap { $0 }.filter { !$0.isEmpty }
    }

    static func hasPackagedOptionsPage(in root: URL) -> Bool {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
              let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return optionPageReferences(in: manifest).contains { reference in
            guard let url = try? resourceURL(reference, in: root) else { return false }
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    private static func injectCompatibilityScript(filename: String, into pageURL: URL) throws {
        guard FileManager.default.fileExists(atPath: pageURL.path),
              var html = try? String(contentsOf: pageURL, encoding: .utf8),
              !html.contains(filename) else { return }
        let tag = "<script src=\"/\(filename)\"></script>"
        if let headRange = html.range(of: "<head", options: .caseInsensitive),
           let closeRange = html.range(of: ">", range: headRange.lowerBound..<html.endIndex) {
            html.insert(contentsOf: tag, at: closeRange.upperBound)
        } else {
            html.insert(contentsOf: tag, at: html.startIndex)
        }
        try Data(html.utf8).write(to: pageURL, options: .atomic)
    }

    private static func validateResourceTree(in root: URL) throws {
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw BrowserExtensionError.invalidExtension
        }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
            throw BrowserExtensionError.invalidExtension
        }
        for case let url as URL in enumerator {
            if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw BrowserExtensionError.invalidExtension
            }
        }
    }

    private static func resourceURL(_ reference: String, in root: URL) throws -> URL {
        guard let components = URLComponents(string: reference), components.scheme == nil, components.host == nil,
              !components.path.isEmpty, !components.path.contains("\\"), !components.path.contains("\0"),
              !components.path.split(separator: "/").contains("..") else {
            throw BrowserExtensionError.invalidExtension
        }
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let path = components.path.drop(while: { $0 == "/" })
        let target = base.appendingPathComponent(String(path)).resolvingSymlinksInPath().standardizedFileURL
        guard target.path.hasPrefix(base.path + "/") else { throw BrowserExtensionError.invalidExtension }
        return target
    }

    // Circle uses the same entry point on articles and on its own settings
    // page. Include WKWebExtension's scheme in its internal page check.
    private static func prepareCircleSettings(in root: URL, manifest: [String: Any]) throws {
        guard manifest["homepage_url"] as? String == "https://circlereader.com",
              manifest["options_page"] as? String == "view/index.html" ||
                (manifest["options_ui"] as? [String: Any])?["page"] as? String == "view/index.html" else { return }
        let fingerprints = [
            "app.js": ["ad7a7f89f72828b2edb29addb475a3d86d3601c39e7f0ca48c7b1eda7ca0f63c",
                       "45a59945337573ea12adb44e0956bbbbd2831498873beeb5da2f087ab6db2bf4"],
            "controller/setting.js": ["6f259a2ba5bc0150bb5354f8f5d74695f384cd8e8237d82ee1cbebf07b44a2fe"]
        ]
        for (path, allowed) in fingerprints {
            guard let file = try? resourceURL(path, in: root),
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count < 600_000,
                  allowed.contains(SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()),
                  let range = data.range(of: Data(#"e.startsWith("safari-web-extension")"#.utf8)) else { continue }
            try writePatchedScript(data, replacing: range,
                with: #"e.startsWith("safari-web-extension")||e.startsWith("webkit-extension://")"#, to: file)
        }
    }

    private static func usesSingleFileSaveAction(in root: URL, manifest: [String: Any]) -> Bool {
        guard manifest["name"] as? String == "SingleFile",
              manifest["manifest_version"] as? Int == 3,
              (manifest["side_panel"] as? [String: Any])?["default_path"] as? String == "src/ui/pages/panel.html",
              let url = try? resourceURL("lib/single-file-extension-background.js", in: root),
              let worker = try? Data(contentsOf: url, options: .mappedIfSafe), worker.count < 2_000_000 else { return false }
        return SHA256.hash(data: worker).map({ String(format: "%02x", $0) }).joined()
            == "1d20017ecd8fe3e8908ba687aa736dde0009ab7ac27844a7686dc6680c8b4ef4"
    }

    // The Chromium build imports this hook in a document without a service
    // worker controller on WebKit. Keep the hook on hosts where it exists.
    private static func prepareSingleFileControllerHook(in root: URL) throws {
        guard let url = try? resourceURL("src/core/bg/page-orphan-hack.js", in: root),
              let source = try? Data(contentsOf: url), source.count < 512,
              SHA256.hash(data: source).map({ String(format: "%02x", $0) }).joined()
                == "3fe220e07c252291e2aea22c5a9d19bb7a66f85d027201d3e27dca3d8ce1ca12" else { return }
        try (Data("if (navigator.serviceWorker) {\n".utf8) + source + Data("\n}\n".utf8)).write(to: url, options: .atomic)
    }

    // WKWebView can reject tabs.sendMessage from a nested extension frame
    // and terminate its process. Use this build's own worker routes. Keep its
    // parent verification and the collector's sender/frame checks intact.
    private static func prepareImageDownloader(in root: URL, files: [String], manifest: inout [String: Any]) throws {
        // WebKit service workers cannot create object URLs. Use a nonpersistent
        // document for this classic worker so the ZIP owner starts the download.
        manifest["background"] = ["scripts": ["worker.js"], "persistent": false]
        for path in files {
            let file = try resourceURL(path, in: root)
            var script = try String(contentsOf: file, encoding: .utf8)
            switch path {
            case "worker.js":
                script = script.replacingOccurrences(of: "if (navigator.userAgent.includes('Firefox')) {",
                    with: "if (sender.tab && request.cmd === 'download-image') {")
                script += "\n" + imageCollectorRelay + "\n" + imageArchiveReceiver
            case "data/inject/core/index.js":
                // An embedded extension frame cannot call tabs.sendMessage directly.
                script = script.replacingOccurrences(of: "if (origin === 'worker') {",
                    with: "if (origin === 'worker' || message.cmd === 'stop-collector' || message.cmd === 'download-image') {")
                    .replacingOccurrences(of: "type: navigator.userAgent.includes('Firefox') ? 'datauri' : 'blob'", with: "type: 'datauri'")
                    .replacingOccurrences(of: "if (chrome.downloads) {", with: "if (chrome.downloads && !options.url.startsWith('data:')) {")
                guard let start = script.range(of: "url = URL.createObjectURL(blob);"),
                      let end = script.range(of: "if (signal && signal.aborted)", range: start.upperBound..<script.endIndex)
                else { throw BrowserExtensionError.invalidExtension }
                script.replaceSubrange(start.lowerBound..<end.lowerBound, with: "const id=await souloSaveZip(blob,request,signal);\n")
                script = script.replacingOccurrences(of: "URL.revokeObjectURL(r.url);", with: "if(r.url)URL.revokeObjectURL(r.url);")
                script += "\n" + imageArchiveSender
            case "data/ui/index.js":
                // Keep gallery commands on the original listener. Only collector
                // notifications use a tab-scoped port, never a page postMessage.
                script = script.replacingOccurrences(of: "if (chrome.tabs && chrome.tabs.sendMessage) {",
                    with: "if (typeof showDirectoryPicker === 'function' && chrome.tabs && chrome.tabs.sendMessage) {")
                    .replacingOccurrences(of: "chrome.runtime.onMessage.addListener((request, sender, response) => {",
                                          with: "const souloReceive=(request, sender, response) => {")
                    .replacingOccurrences(of: "});\n\n// construct ZIP filename",
                                          with: "};\nchrome.runtime.onMessage.addListener(souloReceive);\n" + imagePanelPort + "\n// construct ZIP filename")
            default:
                script = script.replacingOccurrences(of: "if (chrome.tabs && chrome.tabs.sendMessage) {",
                    with: "if (window === window.top && chrome.tabs && chrome.tabs.sendMessage) {")
            }
            try Data(script.utf8).write(to: file, options: .atomic)
        }
    }

    static let imageCollectorRelay = #"""
    const souloPanels=new Map();
    chrome.runtime.onConnect.addListener(port=>{
      const id=port.sender?.tab?.id;
      if(port.name!=='soulo-panel'||!Number.isInteger(id))return;
      souloPanels.set(id,port);
      port.onDisconnect.addListener(()=>{if(souloPanels.get(id)===port)souloPanels.delete(id)});
    });
    chrome.runtime.onMessage.addListener((request,sender)=>{
      if(!['progress','links','new-frame','images','alternative-image-may-work','state','save-state'].includes(request?.cmd))return;
      const id=sender.tab?.id,port=souloPanels.get(id);
      if(!port)return;
      try{port.postMessage({request,id,frameId:sender.frameId})}
      catch(_){if(souloPanels.get(id)===port)souloPanels.delete(id)}
    });
    """#

    static let imagePanelPort = #"""
    const souloPanel=chrome.runtime.connect({name:'soulo-panel'});
    souloPanel.onMessage.addListener(({request,id,frameId})=>{
      if(id===tabId)souloReceive(request,{tab:{id},frameId});
    });
    """#

    // Pass at most 256 KiB per message, awaiting the exact byte offset before
    // sending another slice. The receiver chooses the MIME type and owns the URL.
    static let imageArchiveReceiver = #"""
    chrome.runtime.onConnect.addListener(port=>{
      if(port.name!=='soulo-zip'||!Number.isInteger(port.sender?.tab?.id))return;
      const parts=[];
      let size=0,done=false;
      port.onDisconnect.addListener(()=>{done=true;parts.length=0});
      port.onMessage.addListener(async msg=>{
        if(done)return;
        try{
          if(typeof msg.part==='string'&&msg.part.length<=349528){
            const raw=atob(msg.part);
            if(!raw.length||raw.length>262144)throw Error('Invalid ZIP chunk');
            const bytes=new Uint8Array(raw.length);
            for(let i=0;i<raw.length;i++)bytes[i]=raw.charCodeAt(i);
            parts.push(bytes);
            size+=bytes.length;
            port.postMessage({offset:size});
            return;
          }
          if(!size||size!==msg.size||typeof msg.filename!=='string')throw Error('Invalid ZIP transfer');
          done=true;
          const url=URL.createObjectURL(new Blob(parts,{type:'application/zip'}));
          parts.length=0;
          try{
            const id=await chrome.downloads.download({url,filename:msg.filename,conflictAction:'uniquify',saveAs:!!msg.saveAs});
            port.postMessage({id});
          }finally{URL.revokeObjectURL(url)}
        }catch(e){done=true;parts.length=0;try{port.postMessage({error:String(e)})}catch(_){}}
      });
    });
    """#

    static let imageArchiveSender = #"""
    function souloSaveZip(blob,request,signal){
      return new Promise((resolve,reject)=>{
        const port=chrome.runtime.connect({name:'soulo-zip'});
        let done=false,offset=0;
        const finish=(err,id)=>{
          if(done)return;
          done=true;
          signal?.removeEventListener('abort',cancel);
          try{port.disconnect()}catch(_){}
          if(err)reject(err);else resolve(id);
        };
        const cancel=()=>finish(abortError());
        port.onDisconnect.addListener(()=>finish(Error('ZIP transfer disconnected')));
        signal?.addEventListener('abort',cancel,{once:true});
        const next=async msg=>{
          if(done)return;
          if(msg.error)return finish(Error(msg.error));
          if(Number.isSafeInteger(msg.id))return finish(null,msg.id);
          if(msg.offset!==offset)return finish(Error('Incomplete ZIP transfer'));
          try{
            if(offset===blob.size){
              port.postMessage({size:offset,filename:request.filename,saveAs:!!request.saveAs});
              return;
            }
            const bytes=new Uint8Array(await blob.slice(offset,offset+262144).arrayBuffer());
            let raw='';
            for(let i=0;i<bytes.length;i+=8192)raw+=String.fromCharCode(...bytes.subarray(i,i+8192));
            offset+=bytes.length;
            if(!done)port.postMessage({part:btoa(raw)});
          }catch(e){finish(e)}
        };
        port.onMessage.addListener(next);
        if(signal?.aborted)cancel();else next({offset:0});
      });
    }
    """#

    // Firefox permits an empty action shortcut for later keyboard customization.
    // WebKit rejects it. Keep every binding that has a key or description.
    static func removeEmptyActionShortcut(from manifest: inout [String: Any]) {
        guard var commands = manifest["commands"] as? [String: Any] else { return }
        let key = manifest["manifest_version"] as? Int == 3 ? "_execute_action" : "_execute_browser_action"
        guard let shortcut = commands[key] as? [String: Any], shortcut.isEmpty else { return }
        commands.removeValue(forKey: key)
        if commands.isEmpty { manifest.removeValue(forKey: "commands") }
        else { manifest["commands"] = commands }
    }

    // WebKit may deliver an empty reply while the background is waking.
    // Retry only the popup's read, never a toggle or a developer edit.
    static let darkReaderPopupRequest = #"""
    return new Promise((resolve, reject) => {
        const request = (attempt) => chrome.runtime.sendMessage({type, data}, (reply) => {
            const failure = chrome.runtime.lastError?.message;
            if (reply == null) {
                // Cold launches can overlap the first popup request. Keep the
                // warm path immediate and cap the total retry delay at 1.55 s.
                if (type === MessageTypeUItoBG.GET_DATA && attempt < 5) {
                    setTimeout(() => request(attempt + 1), 50 * (1 << attempt));
                } else {
                    reject(new Error(failure || "No background response"));
                }
            } else if (reply.error) {
                reject(reply.error);
            } else {
                resolve(reply.data);
            }
        });
        request(0);
    });
    """#

    private static func prepareCookieList(in root: URL, manifestData: Data) throws {
        guard SHA256.hash(data: manifestData).map({ String(format: "%02x", $0) }).joined()
                == "196493de0b1484f4bb23c35fbde27b173c5377d987c1c3e590915b45d0103f6f" else { return }
        let file = try resourceURL("cookies.js", in: root)
        guard let data = try? Data(contentsOf: file),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
                == "154b06a5aec99cc62c89783e886c56fa8af4435cddc423a6c9f1e2d3d5e64e72" else { return }
        // xcookie 1.3 refers to a removed list when a page has no cookies.
        // Only render text. No permission or clipboard access is added.
        let script = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "var parent = cookieList.parentNode;", with: """
                var parent = document.body;
                document.querySelectorAll('button,textarea').forEach(el => el.disabled = true);
                """)
            .replacingOccurrences(of: "document.getElementById(\"output\").innerHTML=", with: "document.getElementById('output').value=")
        try Data(script.utf8).write(to: file, options: .atomic)
    }

    // Scripts below must also match, even on metadata-only releases.
    private static let searchByImageManifest = "d76c9a3ceee36d7a8109b73c8e9676883f7658d585d4672ffea0780aa898a58e"

    private static func prepareSearchByImage(in root: URL) throws {
        // WebKit reports the active website as the owner of the action popup.
        // Closing it with tabs.remove would discard the image the user selected.
        // Embedded extension views must use the publisher's frame messaging
        // path. Calling tabs.getCurrent there can terminate the web process.
        let scripts = [
            "engines/sogou": "8ab4d9d94533559949383c1445d590f95f486ddbc7c72e95fd1e8cb465fe2fa2",
            "background": "e19c0181fd6fcd152e6f0a606d6edae182c3e578d507f29909d233012f641594",
            "action": "4eb81621ee143d11deb376ebccf348d0373b3dd0b25d26cc7ce794590a1a3326",
            "capture": "3c5224cb93c492ffbd74ddcc26ff28ff5b10df0105eb665c2fa2686a32db0383",
            "confirm": "5eb78ad4531ab7193e353594f4cd35b23d8f4f0c4b9af22fb458daa1d1a1a4a0",
            "overlay": "dacb4c3406fce2bb960f8527af040721e768d50576e50541c4b92a9bbe6b8069",
            "select": "14a329c6dc9255ec9e45104d188c12338ea2c5c1a806c182a34a17bb4a1ae8bc"
        ]
        var writes: [(URL, Data)] = []
        for (view, digest) in scripts {
            let file = try resourceURL("src/\(view)/script.js", in: root)
            guard let data = try? Data(contentsOf: file),
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else { return }
            let original = String(decoding: data, as: UTF8.self)
            let updated: String
            switch view {
            case "engines/sogou":
                // The desktop search form now exposes the upload control directly.
                updated = original.replacingOccurrences(
                    of: #"await(0,t.Fr)()||(await(0,t.cy)("a#cameraIco",{timeout:12e4})).click();"#,
                    with: #"if(location.origin!=="https://pic.sogou.com"||location.pathname!=="/")return;"#
                )
            case "action":
                updated = original.replacingOccurrences(of: "const e=await O.tabs.getCurrent();!await(0,B.kL)({tab:e})||this.$env.isSafari||this.$env.isSamsung?window.close():O.tabs.remove(e.id)", with: "window.close()")
            case "background":
                // WebKit can accept a redirect out of the setup document
                // without ever committing it. Use a regular tab instead. Run
                // the original engine setup against its ID before navigating.
                let setupStart = "if(\"setupTab\"===e.id)return "
                let setupEnd = "(t.tab.id,e.data);"
                guard let start = original.range(of: setupStart),
                      let end = original.range(of: setupEnd, range: start.upperBound..<original.endIndex)
                else { return }
                let setup = original[start.upperBound..<end.lowerBound]
                let marker = "const g={tabUrl:u?(0,dn.bY)(u):l,keepHistory:!1};"
                updated = original.replacingOccurrences(of: marker, with: """
                    if(!u && l.startsWith('https://')){
                        const create=dn.aI;
                        if(!d.steps.length)return create({url:l,index:t.sourceTabIndex,active:s});
                        const tab=await create({url:'about:blank',index:t.sourceTabIndex,active:s,getTab:true});
                        if(!Number.isInteger(tab?.id))throw new Error('Missing search tab');
                        await (\(setup))(tab.id,d);
                        return hi.tabs.update(tab.id,{url:l});
                    }
                    \(marker)
                    """)
                    .replacingOccurrences(of: #"image:{target:"https://pic.sogou.com/",isExec:!0}"#,
                                          with: #"image:{target:"https://pic.sogou.com/#soulo-image-upload",isExec:!0}"#)
            default:
                updated = original.replacingOccurrences(of: "if(this.$env.isFirefox)", with: "if(window!==window.top||this.$env.isFirefox)")
            }
            guard updated != original else { return }
            writes.append((file, Data(updated.utf8)))
        }
        for (file, data) in writes { try data.write(to: file, options: .atomic) }
    }

    private static func prepareDarkReaderPopup(in root: URL) throws {
        let file = try resourceURL("ui/popup/index.js", in: root)
        let data = try Data(contentsOf: file)
        var source = String(decoding: data, as: UTF8.self)
        guard let start = source.range(of: "async sendRequest(type, data) {"),
              let end = source.range(of: "async firefoxSendRequestWithResponse", range: start.upperBound..<source.endIndex)
        else { return }
        source.replaceSubrange(start.upperBound..<end.lowerBound, with: "\n" + darkReaderPopupRequest + "\n}\n")
        try Data(source.utf8).write(to: file, options: .atomic)
    }

    private static func prepareNoFollow(in root: URL) throws {
        let file = try resourceURL("cross.js", in: root)
        let data = try Data(contentsOf: file)
        // Toolbar popups and embedded settings have no owning tab. Never
        // substitute the active website's tab when the extension closes.
        let updated = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "await browser.tabs.remove(tab.id);",
                                  with: "if (tab?.id != null) await browser.tabs.remove(tab.id); else window.close();")
            .replacingOccurrences(of: "$.openShortcuts = function() {",
                                  with: "if (browser.commands?.openShortcutSettings) $.openShortcuts = function() {")
        try Data(updated.utf8).write(to: file, options: .atomic)
    }

    // Simple Youtube Video Speed Controller 1.0 uses array indices when
    // removing IDs based on fractional rates. Clean up only its own buttons.
    private static func repairVideoSpeedControls(in root: URL) throws {
        let url = try resourceURL("includes/load.js", in: root)
        let script = try Data(contentsOf: url, options: .mappedIfSafe)
        let source = String(decoding: script, as: UTF8.self)
        guard let start = source.range(of: "var observer =") else { throw BrowserExtensionError.invalidExtension }
        // Keep the publisher's choices. Scope to the visible player and
        // reattach after navigation without leaving a permanent DOM observer.
        let updated = String(source[..<start.lowerBound]) + """
        (() => {
          let timer;
          const observer = new MutationObserver(attach);
          function stop() { clearTimeout(timer); observer.disconnect(); }
          function attach() {
            const menu = document.querySelector('#menu-container #menu #top-level-buttons, #top-level-buttons-computed, ytm-slim-video-action-bar-renderer');
            if (!menu || !document.querySelector('video')) return;
            stop();
            if (menu.querySelector('[data-soulo-speed-list]')) return;
            const list = document.createElement('span');
            list.dataset.souloSpeedList = '';
            list.style.cssText = 'display:flex;overflow-x:auto;align-items:center;max-width:100%;flex-shrink:0';
            for (const [rate, label] of speedList) {
              const button = document.createElement('button');
              button.type = 'button';
              button.textContent = label;
              button.style.cssText = 'background:transparent;color:inherit;border:0;font:600 14px system-ui;min-height:44px;min-width:44px';
              button.onclick = () => {
                const videos = Array.from(document.querySelectorAll('video')).filter(v => v.getClientRects().length);
                const video = videos.find(v => !v.paused) || videos[0];
                if (video) video.playbackRate = rate;
              };
              list.append(button);
            }
            menu.append(list);
          }
          function refresh() {
            stop();
            observer.observe(document, {childList:true, subtree:true});
            timer = setTimeout(stop, 12000);
            attach();
          }
          for (const event of ['yt-page-data-updated','yt-navigate-finish','pageshow']) window.addEventListener(event, refresh);
          window.addEventListener('pagehide', stop);
          refresh();
        })();
        """
        try Data(updated.utf8).write(to: url, options: .atomic)
    }

    private static func prepareVideoDownloaderPopup(in root: URL) throws {
        let popup = try resourceURL("popup.js", in: root)
        let content = try resourceURL("content.js", in: root)
        // Each row is hidden until its HEAD request finishes. The response
        // handler used the message field's spelling instead of the XHR field.
        let script = try String(contentsOf: popup, encoding: .utf8)
            .replacingOccurrences(of: "showItem(this.idcontrol)", with: "showItem(this.idControl)")
            .replacingOccurrences(of: "if (this.status >= 400) {", with: "this.ob.status = this.status; if (this.status >= 400) {")
            .replacingOccurrences(of: #"curElement.innerText = "Download " + mb + "MB";"#,
                                  with: #"curElement.innerText = "Download " + (mb ? mb + " MB" : Math.ceil(bytes / 1024) + " KB");"#)
            .replacingOccurrences(of: #"else if ("- _()".indexOf(curchar) >= 0)"#,
                                  with: #"else if ("- _()".includes(curchar) || /[\p{L}\p{N}]/u.test(curchar))"#)
            .replacingOccurrences(of: #"txt += "." + GetFileExtension(item);"#,
                                  with: #"txt = (txt.trim() || "video") + "." + GetFileExtension(item);"#)
        // Resolve against the actual base, including ports and protocol-relative
        // sources. Dropping the port also created a second, unreachable entry.
        var scanner = try String(contentsOf: content, encoding: .utf8)
        guard let start = scanner.range(of: #"if (sTxt.indexOf("http://") == 0"#),
              let end = scanner.range(of: "continue;", range: start.upperBound..<scanner.endIndex) else { return }
        scanner.replaceSubrange(start.lowerBound..<end.lowerBound, with: #"""
            const raw = sTxt.replace(/\\\//g, "/").replace(/&amp;/g, "&");
            if (/^(?:https?:\/\/|\/|\.\.?\/)/i.test(raw)) {
                try {
                    const resolved = new URL(raw, document.baseURI);
                    if (/^https?:$/.test(resolved.protocol) && !resolved.username && !resolved.password)
                        return {mp4: resolved.href, start: idx1};
                } catch {}
            }
            """#)
        try Data(scanner.utf8).write(to: content, options: .atomic)
        try Data(script.utf8).write(to: popup, options: .atomic)
    }

    private static let pagePDFAction = #"""
    const button = document.querySelector('#popup-content .download');
    const zh = chrome.i18n.getUILanguage().startsWith('zh');
    const label = zh ? '预览 PDF' : 'Preview PDF';
    button.textContent = label;
    button.setAttribute('role', 'button');
    button.tabIndex = 0;
    button.onkeydown = event => {
      if (event.key === 'Enter' || event.key === ' ') {event.preventDefault();button.click()}
    };
    button.onclick = () => {
      if (button.getAttribute('aria-busy') === 'true') return;
      if (typeof chrome.runtime.sendNativeMessage !== 'function') {
        button.textContent = zh ? '请检查扩展权限' : 'Check extension permissions';
        return;
      }
      button.setAttribute('aria-busy','true');
      button.textContent = zh ? '正在生成…' : 'Preparing…';
      chrome.runtime.sendNativeMessage("com.dkluge.Soulo.WebExtensionCompatibility",
        {souloCompatibility:1,api:"previewPagePDF"}, result => {
          const ok = !chrome.runtime.lastError && result?.presented;
          button.setAttribute('aria-busy','false');
          button.textContent = ok ? label : result?.permissionDenied
            ? (zh ? '请检查扩展权限' : 'Check extension permissions')
            : (zh ? '请在网页加载完成后重试' : 'Wait for the page to load and try again');
        });
    };
    """#

    // Do not rely on a package's self-reported display name for the native action.
    fileprivate static func hasPagePDFAction(in root: URL?) -> Bool {
        guard let root, let file = try? resourceURL("popup/download.js", in: root),
              (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) == pagePDFAction.utf8.count,
              let script = try? Data(contentsOf: file) else { return false }
        return script.elementsEqual(pagePDFAction.utf8)
    }

    private static let googleImageButton = #"""
    (() => {
      if (!/^(?:(?:www|images)\.)?google\.(?:com|[a-z]{2}|(?:com|co)\.[a-z]{2})$/i.test(location.hostname)) return;
      if (!/^\/(?:search|imgres|images|webhp)\/?$/.test(location.pathname)) return;
      const selector = '.irc_c.immersive-container';
      const pending = new Set();
      let frame = 0;
      function update(panel) {
        const first = panel.querySelector('.irc_but_r tr td:first-child');
        const src = panel.querySelector('.irc_mimg .irc_mi')?.getAttribute('src');
        let cell = panel.querySelector('[data-soulo-image-link]');
        if (!first || !src || !URL.canParse(src, document.baseURI)) { cell?.remove(); return; }
        const url = new URL(src, document.baseURI);
        if (!['https:', 'http:'].includes(url.protocol)) { cell?.remove(); return; }
        if (cell && cell.previousElementSibling !== first) { cell.remove(); cell = null; }
        if (!cell) {
          cell = document.createElement('td');
          cell.dataset.souloImageLink = '';
          cell.className = 'view_image_button';
          const link = document.createElement('a');
          link.className = 'irc_lth';
          link.textContent = 'Image';
          cell.append(link);
          first.after(cell);
        }
        const link = cell.querySelector('a');
        if (link && link.href !== url.href) link.href = url.href;
      }
      function queue(panel) {
        if (!panel) return;
        pending.add(panel);
        if (!frame) frame = requestAnimationFrame(() => {
          frame = 0;
          for (const item of pending) if (item.isConnected) update(item);
          pending.clear();
        });
      }
      document.querySelectorAll(selector).forEach(queue);
      new MutationObserver(changes => {
        for (const change of changes) {
          queue(change.target.closest?.(selector));
          for (const node of change.addedNodes) {
            if (node.nodeType !== 1) continue;
            if (node.matches(selector)) queue(node);
            else node.querySelectorAll(selector).forEach(queue);
          }
        }
      }).observe(document.documentElement, {subtree:true, childList:true, attributes:true, attributeFilter:['src']});
    })();
    """#

    private static func prepareImagesQuicky(in root: URL) throws {
        let worker = try resourceURL("background.js", in: root)
        let script = try String(contentsOf: worker, encoding: .utf8)
            // Reconcile each real tab below. A global disable also masks explicit tab
            // overrides on some WebKit builds.
            .replacingOccurrences(of: "await browser.action.disable(); // global default; tabs override it", with: "")
            .replacingOccurrences(of: "browser.menus.", with: "menu.")
            .replacingOccurrences(of: "const MENU_ROOT =", with: """
            const menu = browser.menus || browser.contextMenus;
            const MENU_ROOT =
            """)
            .replacingOccurrences(of: "(tabId, changeInfo) => updateAction(tabId, changeInfo.url),", with: """
            (tabId, changeInfo, tab) => {
              if (changeInfo.url || changeInfo.status === 'complete') {
                const url = changeInfo.url || tab?.url;
                if (url) updateAction(tabId, url);
              }
            },
            """)
            .replacingOccurrences(of: "{ properties: ['url'] },", with: "")
            .replacingOccurrences(of: "menu.onShown.addListener", with: "menu.onShown?.addListener")
            .replacingOccurrences(of: "menu.refresh();", with: "menu.refresh?.();")
            .replacingOccurrences(of: "  createMenus();", with: "  if (menu.onShown) createMenus();")
        // WebKit has no Firefox onShown event. Reconcile the menu on activation and
        // committed navigation, including a worker waking after the initial URL event.
        let fallback = """
        if (!menu.onShown) {
          let generation = 0, visible;
          async function syncGalleryMenu() {
            const key = ++generation;
            const [tab] = await browser.tabs.query({active:true, currentWindow:true});
            if (key !== generation) return;
            if (tab?.id != null && tab.url) updateAction(tab.id, tab.url);
            const show = isGallery(tab?.url);
            if (visible === show) return;
            visible = show;
            if (show) createMenus();
            else menu.removeAll();
          }
          browser.tabs.onActivated.addListener(syncGalleryMenu);
          browser.tabs.onUpdated.addListener((id, info, tab) => {
            if (tab?.active && (info.url || info.status === 'complete')) syncGalleryMenu();
          });
          syncGalleryMenu();
        }
        """
        let popup = try resourceURL("popup/popup.js", in: root)
        let page = try String(contentsOf: popup, encoding: .utf8)
            .replacingOccurrences(of: "browser.tabs.onZoomChange.addListener", with: "browser.tabs.onZoomChange?.addListener")
            .replacingOccurrences(of: "  runAction(action);", with: """
              runAction(action).then(async () => {
                if (action.startsWith('zoom-') && !browser.tabs.onZoomChange && currentTab) {
                  const tab = currentTab;
                  const zoom = await browser.tabs.getZoom(tab.id);
                  if (tab === currentTab) showZoom(zoom);
                }
              });
            """)
        try Data((script + "\n" + fallback).utf8).write(to: worker, options: .atomic)
        try Data(page.utf8).write(to: popup, options: .atomic)
    }

    // Windowed only opens a port to ping the page and ask it to re-read site preferences.
    // Use a one-shot request and require the acknowledgement from the actual content script.
    private static func prepareWindowed(in root: URL) throws {
        let popup = try resourceURL("Popup/Popup.html", in: root)
        // Popup.js already imports the bundled polyfill through Vendor/Browser.js.
        let page = try String(contentsOf: popup, encoding: .utf8)
            .replacingOccurrences(of: #"<script src="../Javascript/browser-polyfill.min.js"></script>"#, with: "")
        try Data(page.utf8).write(to: popup, options: .atomic)

        let content = try resourceURL("Content.js", in: root)
        var code = try String(contentsOf: content, encoding: .utf8)
        // The developer self-check fetches the very same script a second time on every
        // page. Leave the original script element and its page event handling in place.
        if let start = code.range(of: "//// This is just for myself as debugging"),
           let end = code.range(of: "const send_event =", range: start.upperBound..<code.endIndex) {
            code.removeSubrange(start.lowerBound..<end.lowerBound)
        }
        code += """
        ;
        browser.runtime.onMessage.addListener((message, sender, reply) => {
          if (message?.type !== 'windowed:sync') return;
          check_disabled_state();
          reply({type:'I_exists_ping'});
        });
        """
        try Data(code.utf8).write(to: content, options: .atomic)
        for name in ["Popup/Popup.js", "Background/BackgroundModule.js"] {
            let file = try resourceURL(name, in: root)
            var source = try String(contentsOf: file, encoding: .utf8)
            if let start = source.range(of: "current_port_promises[tabId] = new Promise("),
               let end = source.range(of: "return await current_port_promises[tabId];", range: start.upperBound..<source.endIndex) {
                source.replaceSubrange(start.lowerBound..<end.lowerBound, with: """
                current_port_promises[tabId] = browser.tabs.sendMessage(tabId, {type:'windowed:sync'})
                  .then(message => message?.type === 'I_exists_ping', () => false);
                """)
            }
            source = source.replacingOccurrences(of: "let port = browser.tabs.connect(tabId);",
                                                 with: "await ping_content_script(tabId);")
            try Data(source.utf8).write(to: file, options: .atomic)
        }
    }

    private static let promotedPinFilter = #"""
    (() => {
      const selector = 'div[data-grid-item="true"]', changed = new Set(), previous = new WeakMap();
      let scheduled = false;
      const flush = () => {
        scheduled = false;
        for (const item of changed) {
          if (item.matches(selector) && item.textContent.includes('Promoted')) {
            if (!previous.has(item)) previous.set(item, item.style.display);
            if (item.style.display !== 'none') item.style.display = 'none';
          } else if (previous.has(item)) {
            if (item.style.display === 'none') item.style.display = previous.get(item);
            previous.delete(item);
          }
        }
        changed.clear();
      };
      const queue = item => {
        if (!item) return;
        changed.add(item);
        if (!scheduled) { scheduled = true; requestAnimationFrame(flush); }
      };
      const added = node => {
        if (node.nodeType !== 1) return;
        if (node.matches(selector)) queue(node);
        node.querySelectorAll(selector).forEach(queue);
      };
      added(document.documentElement);
      new MutationObserver(records => {
        for (const record of records) {
          const el = record.target.nodeType === 1 ? record.target : record.target.parentElement;
          if (el && previous.has(el)) queue(el);
          queue(el?.closest(selector));
          record.addedNodes.forEach(added);
        }
      }).observe(document.documentElement, {
        childList:true, subtree:true, characterData:true, attributes:true, attributeFilter:['data-grid-item']
      });
    })();
    """#

    // Only the unique top-level version value may change. All other manifest
    // bytes (including permissions and entry points) and every reviewed file
    // must still match the packaged review. Ambiguous manifests opt out.
    static func reviewedManifestKey(_ data: Data, version: String?) -> String? {
        guard let version, !version.isEmpty, let text = String(data: data, encoding: .utf8),
              let pattern = versionField else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, range: range),
              let value = Range(match.range(at: 1), in: text), text[value] == version,
              pattern.firstMatch(in: text, range: NSRange(value.upperBound..., in: text)) == nil else { return nil }
        var normalized = text
        normalized.removeSubrange(value)
        return SHA256.hash(data: Data(normalized.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static let versionField = try? NSRegularExpression(pattern: #""version"\s*:\s*"([a-zA-Z0-9._+-]+)""#)
    private struct ReviewedProgram: Decodable {
        let prepareDesktopTools: Rule?
        let prepareFirefoxBackground: Rule?
    }
    private static let reviewedPrograms: [String: ReviewedProgram] = {
        guard let url = Bundle.main.url(forResource: "extension-reviews", withExtension: "json", subdirectory: "UserScripts"),
              let bytes = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: ReviewedProgram].self, from: bytes)) ?? [:]
    }()

    private struct Rule: Decodable {
        let action: String
        let files: [String]
        let fingerprint: String

        func matches(in root: URL, manifestKey: String) throws -> Bool {
            guard !files.isEmpty, manifestKey.utf8.count == 64, manifestKey.allSatisfy(\.isHexDigit) else { return false }
            var hashes = Data()
            var offset = manifestKey.startIndex
            while offset < manifestKey.endIndex {
                let end = manifestKey.index(offset, offsetBy: 2)
                guard let byte = UInt8(manifestKey[offset..<end], radix: 16) else { return false }
                hashes.append(byte)
                offset = end
            }
            for path in files {
                let url = try WebExtensionPackagePreparer.resourceURL(path, in: root)
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
                hashes.append(contentsOf: SHA256.hash(data: data))
            }
            return SHA256.hash(data: hashes).map { String(format: "%02x", $0) }.joined() == fingerprint
        }
    }

    // WebKit can ignore static include_globs. Restrict injection before any
    // publisher JS or CSS runs. Only replace a full web match and a single
    // known whole-host glob. Keep narrower matches and existing exclusions.
    private static func narrowSearchHostGlobs(in manifest: inout [String: Any]) {
        guard var scripts = manifest["content_scripts"] as? [[String: Any]],
              scripts.contains(where: { $0["include_globs"] != nil }) else { return }
        let suffixes = """
        ad ae am as at az ba be bf bg bi bj bs by ca cat cd cf cg ch ci cl cm cn co.ao co.bw co.ck co.cr
        co.id co.il co.in co.jp co.ke co.kr co.ls co.ma co.mz co.nz co.th co.tz co.ug co.uk co.uz co.ve
        co.vi co.za co.zm co.zw com com.af com.ag com.ai com.ar com.au com.bd com.bh com.bn com.bo com.br
        com.bz com.co com.cu com.cy com.do com.ec com.eg com.et com.fj com.gh com.gi com.gt com.hk com.jm
        com.kh com.kw com.lb com.ly com.mt com.mx com.my com.na com.nf com.ng com.ni com.np com.om com.pa
        com.pe com.ph com.pk com.pr com.py com.qa com.sa com.sb com.sg com.sl com.sv com.tj com.tr com.tw
        com.ua com.uy com.vc com.vn cv cz de dj dk dm dz ee es fi fm fr ga ge gg gl gm gp gr gy hn hr ht hu
        ie im iq is it je jo kg ki kz la li lk lt lu lv md me mg mk ml mn ms mu mv mw ne nl no nr nu pl pn
        ps pt ro rs ru rw sc se sh si sk sm sn so st td tg tk tl tm tn to tt vg vu ws
        """.split(whereSeparator: { $0.isWhitespace })
        for index in scripts.indices {
            guard scripts[index]["matches"] as? [String] == ["*://*/*"],
                  let globs = scripts[index]["include_globs"] as? [String], globs.count == 1,
                  let glob = globs.first, glob == "*://www.google.*/*" || glob == "*://*.google.*/*" else { continue }
            let wildcard = glob == "*://*.google.*/*"
            if wildcard {
                // A match pattern's *. also covers the bare domain. A glob's *. does not.
                var excluded = scripts[index]["exclude_matches"] as? [String] ?? []
                excluded += suffixes.map { "*://google.\($0)/*" }
                scripts[index]["exclude_matches"] = excluded
            }
            scripts[index]["matches"] = suffixes.map { "*://\(wildcard ? "*" : "www").google.\($0)/*" }
            scripts[index].removeValue(forKey: "include_globs")
        }
        manifest["content_scripts"] = scripts
    }

    private static func prepareDesktopTools(in root: URL, rule: Rule, manifest: inout [String: Any]) throws {
        switch rule.action {
        case "faviconCustomizer": try prepareFaviconCustomizer(in: root, files: rule.files)
        case "videoDownloaderPopup": try prepareVideoDownloaderPopup(in: root)
        case "imageDownloader": try prepareImageDownloader(in: root, files: rule.files, manifest: &manifest)
        case "videoSpeed": try repairVideoSpeedControls(in: root)
        case "darkReader": try prepareDarkReaderPopup(in: root)
        case "noFollow": try prepareNoFollow(in: root)
        case "searchPlus":
            let options = try resourceURL("options/options.js", in: root)
            let form = try String(contentsOf: options, encoding: .utf8)
                .replacingOccurrences(of: #"browser.storage.sync.get(["settings"], function(value) {"#,
                                      with: #"browser.storage.sync.get(["settings"]).then(function(value) {"#)
                .replacingOccurrences(of: "if (value.settings.length == 0)", with: "if (!Array.isArray(value.settings) || !value.settings.length)")
                .replacingOccurrences(of: "form.parentElement.insertBefore(form, form.previousElementSibling);",
                                      with: "if (form.previousElementSibling?.matches('.form')) form.parentElement.insertBefore(form, form.previousElementSibling);")
                .replacingOccurrences(of: "form.parentElement.insertBefore(form, form.nextElementSibling.nextElementSibling);",
                                      with: "if (form.nextElementSibling?.matches('.form')) form.parentElement.insertBefore(form, form.nextElementSibling.nextElementSibling);")
            try Data(form.utf8).write(to: options, options: .atomic)
            let script = try resourceURL("G-Search-Plus.js", in: root)
            let menu = try String(contentsOf: script, encoding: .utf8)
                .replacingOccurrences(of: #"document.querySelector("textarea").value;"#,
                                      with: #"document.querySelector('textarea, input[name="q"]')?.value; if (!searchWord || !Array.isArray(settings)) return;"#)
                .replacingOccurrences(of: #"menu.querySelectorAll("g-menu-item")[1].cloneNode(true);"#,
                                      with: #"menu.querySelector("g-menu-item:has(a)")?.cloneNode(true); if (!menuItem) return;"#)
                .replacingOccurrences(of: #"menuItem.querySelector("div").replaceChild(newLink, oldLink);"#, with: "oldLink.replaceWith(newLink);")
            try Data(menu.utf8).write(to: script, options: .atomic)
        case "subredditColors":
            for path in rule.files {
                let file = try resourceURL(path, in: root)
                let updated = try String(contentsOf: file, encoding: .utf8)
                    .replacingOccurrences(of: "item.index.forEach(", with: "(Array.isArray(item.index) ? item.index : []).forEach(")
                    // Old Reddit also serves pages without a discussion list.
                    .replacingOccurrences(of: "siteTable.insertBefore(tooltip, siteTable.firstChild);",
                                          with: "if (siteTable) siteTable.insertBefore(tooltip, siteTable.firstChild);")
                    .replacingOccurrences(of: "setInterval(mainLoop, 100);",
                                          with: "if (siteTable) setInterval(mainLoop, 100);")
                    .replacingOccurrences(of: "function makeNRMTnode(parsed) {", with: """
                    function makeNRMTnode(parsed) {
                        if (!Array.isArray(parsed?.children) || !parsed.children[0]?.data?.author) return;
                    """)
                    .replacingOccurrences(of: "const mostFrequented = sortable[sortable.length - 1][0];",
                                          with: "if (!sortable.length) return; const mostFrequented = sortable.at(-1)[0];")
                try Data(updated.utf8).write(to: file, options: .atomic)
            }
        case "rssDetector":
            // Soulo already exposes the popup in the extension menu. WebKit
            // supports per-tab icons but not Firefox's pageAction.show.
            let background = try resourceURL("scripts/detector_bg.js", in: root)
            let notifications = try String(contentsOf: background, encoding: .utf8)
                .replacingOccurrences(of: "chrome.pageAction.show(tab.id);", with: "chrome.pageAction.show?.(tab.id);")
            try Data(notifications.utf8).write(to: background, options: .atomic)
            let popup = try resourceURL("scripts/detector_popup.js", in: root)
            let buttons = try String(contentsOf: popup, encoding: .utf8)
                .replacingOccurrences(of: "if (message.action == 'response-list')",
                                      with: "if (message?.action === 'response-list' && Array.isArray(message.value))")
                .replacingOccurrences(of: "tmp.innerHTML = '• <span>' + data.title + '</span>';", with: """
                const title = d.createElement('span');
                title.textContent = data.title;
                tmp.append('• ', title);
                """)
            try Data(buttons.utf8).write(to: popup, options: .atomic)
        case "csvReader":
            // With no receiver, WebKit can resolve sendMessage with undefined.
            // The publisher injects the reader only on rejection, leaving its
            // stylesheet active with no table. Require the real ping response.
            let popup = try resourceURL("popup.js", in: root)
            let script = try String(contentsOf: popup, encoding: .utf8)
                .replacingOccurrences(of: "try{await chrome.tabs.sendMessage(e,{command:`ping`})}catch{",
                                      with: "let reply;try{reply=await chrome.tabs.sendMessage(e,{command:`ping`})}catch{}if(!reply?.pong){")
            try Data(script.utf8).write(to: popup, options: .atomic)
        case "bugzilla":
            // WebKit has no Firefox wrappedJSObject. Require both the publisher's
            // include globs and Bugzilla markup without crossing the isolated world.
            guard let programs = manifest["content_scripts"] as? [[String: Any]],
                  let globs = programs.first?["include_globs"] as? [String], !globs.isEmpty,
                  globs.allSatisfy({ $0.hasPrefix("*") && $0.hasSuffix("*") && $0.count > 2 }) else { return }
            let patterns = globs.map { String($0.dropFirst().dropLast()) }
            let markers = String(decoding: try JSONEncoder().encode(patterns), as: UTF8.self)
            let file = try resourceURL("js/bugzilla.js", in: root)
            let page = #"(\#(markers).some(token => location.href.includes(token)) && document.querySelector('.bz_comment_text,#bugzilla-body,#bugzilla-body-page,body.skin-Mozilla .comment-text'))"#
            let updated = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "window.wrappedJSObject.BUGZILLA", with: page)
                .replacingOccurrences(of: "var notifyElt = getNotifyElt(prefMenu);", with: "if (!prefMenu) return; var notifyElt = getNotifyElt(prefMenu);")
            try Data(updated.utf8).write(to: file, options: .atomic)
            // Anonymous and read-only pages omit product and component fields.
            // Skip only unavailable links so the rest of the preferences still run.
            let misc = try resourceURL("js/bugzilla-misc.js", in: root)
            let links = try String(contentsOf: misc, encoding: .utf8)
                .replacingOccurrences(of: "if (!settings.relatedbug) {", with: """
                if (!settings.relatedbug ||
                    !document.querySelector('#product option[selected], #field_container_product') ||
                    (!document.querySelector('#component option[selected]') &&
                     !document.querySelector('#field_container_component')?.firstChild)) {
                """)
                .replacingOccurrences(of: "if (!settings.browseComponent) {", with: """
                if (!settings.browseComponent || !document.querySelector('#product option[selected]') ||
                    !document.querySelector('#component option[selected]')) {
                """)
                .replacingOccurrences(of: "while (td.nodeName.toLowerCase() != 'td') {",
                                      with: "if (!td.closest('td')) return; while (td.nodeName.toLowerCase() != 'td') {")
            try Data(links.utf8).write(to: misc, options: .atomic)
            // Anonymous comments must not prevent later comments from receiving
            // reporter/assignee labels. A read-only field may omit its value.
            let comments = try resourceURL("js/bugzilla-comments.js", in: root)
            let labels = try String(contentsOf: comments, encoding: .utf8)
                .replacingOccurrences(of: "reporter = field.nextElementSibling.querySelector('.vcard .fn').",
                                      with: "reporter = field.nextElementSibling?.querySelector('.vcard .fn')?.")
                .replacingOccurrences(of: "var commenter = comment.parentNode.querySelector('.vcard .fn');",
                                      with: "const commenter = comment.parentNode?.querySelector('.vcard .fn'); if (!commenter) return;")
            try Data(labels.utf8).write(to: comments, options: .atomic)
        case "elementHider":
            // iPad hardware keyboards and WebKit can report the key with a zero
            // legacy keyCode. Hover may also be empty and hidden elements can detach.
            let file = try resourceURL("src.js", in: root)
            let code = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "if (e.keyCode == 90)", with: "if (e.keyCode === 90 || e.key === 'z' || e.key === 'Z')")
                .replacingOccurrences(of: "addHighlight(n.item(n.length - 1));", with: "if (n.length) addHighlight(n.item(n.length - 1));")
                .replacingOccurrences(of: "toshow.classList.remove", with: "toshow?.classList.remove")
            try Data(code.utf8).write(to: file, options: .atomic)
        case "searchShortcut":
            // Only rewrite the reviewed script. New results pages may have a
            // named input instead of a textarea, or no search field at all.
            guard let path = rule.files.first else { return }
            let file = try resourceURL(path, in: root)
            var source = try String(contentsOf: file, encoding: .utf8)
            guard let start = source.range(of: "element = document.querySelector('textarea');"),
                  let end = source.range(of: "if (element) {", range: start.upperBound..<source.endIndex) else { return }
            source.replaceSubrange(start.lowerBound..<end.upperBound, with: """
            const element = document.querySelector('textarea[name="q"]:enabled, input[name="q"]:enabled:not([type="hidden"])')
                || document.querySelector('#gs_lc0 input:enabled:not([type="hidden"]), #gs_lc0 textarea:enabled');
                if (element && typeof element.select === 'function') {
            """)
            try Data(source.utf8).write(to: file, options: .atomic)
        case "equalizer":
            // A tab update can arrive before the first-run equalizer settings are stored.
            let file = try resourceURL("lib/config.js", in: root)
            let code = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: #""update": function (eq, loc) {"#,
                                      with: #""update": function (eq = config.setting.EQ, loc) {"#)
            try Data(code.utf8).write(to: file, options: .atomic)
        case "popupBlocker":
            // A dynamic registration may run twice in one isolated world. Keep
            // a single request queue there, also used by the worker's frame callbacks.
            let worker = try resourceURL("worker.js", in: root)
            let isolated = try resourceURL("data/inject/block/isolated.js", in: root)
            let config = try String(contentsOf: resourceURL("config.js", in: root), encoding: .utf8)
            let injected = try String(contentsOf: isolated, encoding: .utf8)
                .replacingOccurrences(of: "const scope = {};", with: "const scope = globalThis.__souloPopupScope = {};")
            let script = """
            (() => {
              'use strict';
              if (Object.hasOwn(globalThis, '__souloPopupScope')) return;
              \(config)
              \(injected)
            })();
            """
            let code = try String(contentsOf: worker, encoding: .utf8)
                .replacingOccurrences(of: "['/config.js', '/data/inject/block/isolated.js']", with: "['/data/inject/block/isolated.js']")
                .replacingOccurrences(of: "scope.requests", with: "globalThis.__souloPopupScope.requests")
                .replacingOccurrences(of: "scope.container", with: "globalThis.__souloPopupScope.container")
            try Data(script.utf8).write(to: isolated, options: .atomic)
            try Data(code.utf8).write(to: worker, options: .atomic)
        case "googleTranslatePopup":
            // On the first save, storage emits all fields, including the implicit
            // defaults used to create the original menus. Only apply actual changes.
            let file = try resourceURL("data/options/index.js", in: root)
            let code = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "chrome.storage.onChanged.addListener(prefs => {", with: """
                chrome.storage.onChanged.addListener((prefs, area) => {
                  if (area !== 'local') return;
                  const changed = (key, initial) => {
                    const item = prefs[key];
                    if (!item) return false;
                    const before = item.oldValue ?? initial;
                    const after = item.newValue ?? initial;
                    return before !== after && {newValue:after};
                  };
                """)
                .replacingOccurrences(of: "const mouse = prefs['use-pointer'];", with: "const mouse = changed('use-pointer', true);")
                .replacingOccurrences(of: "const google = prefs['google-page'];", with: "const google = changed('google-page', true);")
                .replacingOccurrences(of: "const bing = prefs['bing-page'];", with: "const bing = changed('bing-page', false);")
            try Data(code.utf8).write(to: file, options: .atomic)
        case "unchecker":
            // WebKit reports many updates for a single document. Reset the action
            // only when the next navigation starts, not after an in-page click.
            let file = try resourceURL("uncheck.js", in: root)
            let code = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "initializebrowserAction(tab, true)",
                                      with: "if (changeInfo.status === 'loading' && tab.url) initializebrowserAction(tab, true)")
            try Data(code.utf8).write(to: file, options: .atomic)
        case "gmailTime":
            // Saving or resetting should not navigate away while sync storage is being written.
            let html = try resourceURL("options.html", in: root)
            let markup = try String(contentsOf: html, encoding: .utf8)
                .replacingOccurrences(of: #"<button id="reset">"#, with: #"<button id="reset" type="button">"#)
            let file = try resourceURL("options.js", in: root)
            let code = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "function tab_switcher(e){", with: "function tab_switcher(e){e.preventDefault();")
                .replacingOccurrences(of: #"document.getElementById("save").addEventListener("click",options_save)"#,
                                      with: #"document.getElementById("save").form.addEventListener("submit",e=>{e.preventDefault();options_save()})"#)
            try Data(markup.utf8).write(to: html, options: .atomic)
            try Data(code.utf8).write(to: file, options: .atomic)
        case "fullscreenMaps":
            // There is no pageAction.show in WebKit. The extension already loads
            // jQuery on its declared map sites. Run the same packaged effects there,
            // keeping the toggle in that document instead of racing tab storage.
            let background = try resourceURL("background.js", in: root)
            let source = try String(contentsOf: background, encoding: .utf8)
            guard let start = source.range(of: "var checkPage = function"),
                  let end = source.range(of: "chrome.tabs.onUpdated") else { return }
            let match = source[start.lowerBound..<end.lowerBound]
            let script = """
            \(match)
            const supported = tab => {
              if (!tab.url || !URL.canParse(tab.url)) return false;
              const host = new URL(tab.url).hostname;
              const patterns = chrome.runtime.getManifest().content_scripts[0].matches;
              return patterns.some(pattern => pattern.split('/')[2] === host)
                && ['openstreet', 'google', 'bing'].includes(checkPage(tab)?.provider);
            };
            chrome.tabs.onUpdated.addListener((id, change, tab) => {
              if (!change.url && change.status !== 'complete') return;
              if (supported(tab)) chrome.browserAction.enable(id);
              else chrome.browserAction.disable(id);
            });
            chrome.browserAction.onClicked.addListener(tab => {
              if (!supported(tab)) return;
              chrome.tabs.sendMessage(tab.id, {toggleMap:true}, {frameId:0}, reply => {
                if (chrome.runtime.lastError || !reply) return;
                chrome.browserAction.setIcon({tabId:tab.id, path:reply.hidden ? 'icons/icon_grn_19.png' : 'icons/icon_gry_19.png'});
              });
            });
            """
            let effects = try ["bing only", "google mymaps", "google new", "openstreet only"].map { provider in
                let hide = try String(contentsOf: resourceURL(provider + " hide.js", in: root), encoding: .utf8)
                var show = try String(contentsOf: resourceURL(provider + " show.js", in: root), encoding: .utf8)
                if provider == "openstreet only" { show += "\n$('#map-ui').fadeIn('fast');" }
                return "'\(provider)': [() => {\n\(hide)\n}, () => {\n\(show)\n}]"
            }
            let file = try resourceURL("jquery.js", in: root)
            let client = try String(contentsOf: file, encoding: .utf8) + "\n" + """
            ;(() => {
              \(match)
              const effects = {\(effects.joined(separator: ",\n"))};
              let hidden = false;
              chrome.runtime.onMessage.addListener((msg, sender, reply) => {
                if (!msg?.toggleMap || sender.id !== chrome.runtime.id) return;
                const map = checkPage({url:location.href});
                const pair = map && effects[map.provider+' '+map.version];
                if (!pair) return;
                pair[hidden ? 1 : 0]();
                hidden = !hidden;
                reply({hidden});
              });
            })();
            """
            manifest["browser_action"] = manifest.removeValue(forKey: "page_action")
            try Data(client.utf8).write(to: file, options: .atomic)
            try Data(script.utf8).write(to: background, options: .atomic)
        case "windowed":
            try prepareWindowed(in: root)
        case "darkMode":
            // A literal address including a port is not a valid WebExtension match pattern.
            // The parent already supplied that tab. Do not broaden the query to other origins.
            let file = try resourceURL("lib/resources/dark.update.js", in: root)
            let code = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "app.tab.query.all(options, function (tabs) {", with: """
                const query = tab?.id != null && tab.url && options?.url === tab.url
                  ? (filter, done) => done([tab])
                  : (filter, done) => app.tab.query.all(filter, done);
                query(options, function (tabs) {
                """)
            try Data(code.utf8).write(to: file, options: .atomic)
        case "searchURLFixup":
            // WebKit can match the path without the query. Keep the exact original hosts,
            // and require the search query in the script before touching a result.
            guard var groups = manifest["content_scripts"] as? [[String: Any]], groups.count == 1,
                  let patterns = groups[0]["matches"] as? [String] else { return }
            groups[0]["matches"] = patterns + patterns.map { $0.replacingOccurrences(of: "/search?*", with: "/search") }
            manifest["content_scripts"] = groups
            let file = try resourceURL("linkfix.js", in: root)
            let code = """
            (() => {
              if (location.pathname !== '/search' || !location.search) return;
              for (const a of document.links) {
                if (a.origin !== location.origin || a.pathname !== '/url') continue;
                const target = new URLSearchParams(a.search).get('q');
                if (!target || !URL.canParse(target)) continue;
                const url = new URL(target);
                if (url.protocol === 'https:' || url.protocol === 'http:') a.href = url.href;
              }
            })();
            """
            try Data(code.utf8).write(to: file, options: .atomic)
        case "promotedPinHider":
            // Reconcile only changed pins instead of scanning the entire feed every 1 ms.
            guard var groups = manifest["content_scripts"] as? [[String: Any]], groups.count == 1 else { return }
            groups[0]["js"] = ["background.js"]
            manifest["content_scripts"] = groups
            let file = try resourceURL("background.js", in: root)
            try Data(promotedPinFilter.utf8).write(to: file, options: .atomic)
        case "menuAndPrint":
            // Print and Proper Menubar open settings in a standalone WebKit view. Return the
            // extension's own permissions on the originating channel, without a tab or broadcast.
            let worker = try resourceURL("scripts/background.js", in: root)
            let background = try String(contentsOf: worker, encoding: .utf8)
                .replacingOccurrences(of: "function request(request, sender){", with: "function request(request, sender, sendResponse){")
                .replacingOccurrences(of: #"chrome.tabs.sendMessage(sender.tab.id, {text: "receiveallpermissions", value: result});"#,
                                      with: #"sendResponse({text: "receiveallpermissions", value: result});"#)
            let page = try resourceURL("scripts/options.js", in: root)
            let options = try String(contentsOf: page, encoding: .utf8)
                .replacingOccurrences(of: "chrome.runtime.onMessage.addListener(function(msg){",
                                      with: "const renderInstalledPermissions = (function(msg){")
                .replacingOccurrences(of: #"chrome.runtime.sendMessage({name: "getallpermissions"});"#,
                                      with: #"chrome.runtime.sendMessage({name: "getallpermissions"}, msg => { if (msg) renderInstalledPermissions(msg); });"#)
            try Data(background.utf8).write(to: worker, options: .atomic)
            try Data(options.utf8).write(to: page, options: .atomic)
        case "recap":
            // During first launch the options write is asynchronous. The original save
            // routine updates the toolbar again once the defaults are in storage.
            let toolbar = try resourceURL("utils/toolbar_button.js", in: root)
            let source = try String(contentsOf: toolbar, encoding: .utf8)
                .replacingOccurrences(of: "setDefaultOptions({});", with: "return setDefaultOptions({});")
            let worker = try resourceURL("service_worker.js", in: root)
            let script = try String(contentsOf: worker, encoding: .utf8)
                .replacingOccurrences(of: "items.options['dismiss_news_badge'] = true;",
                                      with: "if (!items.options) return; items.options['dismiss_news_badge'] = true;")
            try Data(source.utf8).write(to: toolbar, options: .atomic)
            try Data(script.utf8).write(to: worker, options: .atomic)
        case "ecosia":
            let worker = try resourceURL("background.js", in: root)
            let source = try String(contentsOf: worker, encoding: .utf8)
                .replacingOccurrences(of: "{menus:a,tabs:i,", with: "{menus:a=browser.contextMenus,tabs:i,")
            try Data(source.utf8).write(to: worker, options: .atomic)
        case "imagesQuicky":
            try prepareImagesQuicky(in: root)
        case "googleImageView":
            // This version polls the entire document every millisecond and starts a
            // new interval on each click. Only reconcile image panels when they change.
            guard var groups = manifest["content_scripts"] as? [[String: Any]], groups.count == 1 else { return }
            groups[0]["js"] = ["js/content_script.js"]
            manifest["content_scripts"] = groups
            let file = try resourceURL("js/content_script.js", in: root)
            try Data(googleImageButton.utf8).write(to: file, options: .atomic)
        case "betterImageViewer":
            // An image response is an HTMLDocument in WebKit. Require both the raster
            // MIME type and the generated image, never an HTML article or SVG document.
            let file = try resourceURL("betterimageviewer.js", in: root)
            let source = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "document.toString() == '[object ImageDocument]'", with: """
                /^image\\/(png|jpeg|gif|webp|avif|bmp|tiff|heic)$/i.test(document.contentType) &&
                    document.body?.firstElementChild instanceof HTMLImageElement &&
                    document.body.firstElementChild.src === location.href
                """)
            let styles = try resourceURL("betterimageviewer.css", in: root)
            let css = try String(contentsOf: styles, encoding: .utf8) + """
            \n@media (hover:none) {
              body { margin:0; overflow:auto; }
              body > img:first-child { max-width:none !important; max-height:none !important; }
              #toolbar { top:auto; bottom:env(safe-area-inset-bottom,0px); width:100%; height:52px;
                flex-direction:row; opacity:1; overflow-x:auto; background:rgba(24,24,26,.8); z-index:2; }
              #toolbar > button { flex:0 0 44px; height:44px; background-size:30px 30px;
                background-repeat:no-repeat; background-position:center; margin:0; }
            }
            """
            try Data(source.utf8).write(to: file, options: .atomic)
            try Data(css.utf8).write(to: styles, options: .atomic)
        case "strava":
            // Reject unknown calls with the request's own ID. A late/duplicate reply
            // must not consume another port's pending callback after reconnection.
            for path in ["src/bg/proxy.js", "src/common/proxy.js", "src/ext/proxy.js"] {
                let file = try resourceURL(path, in: root)
                let source = try String(contentsOf: file, encoding: .utf8)
                    .replacingOccurrences(of: "ns._wrapError(new Error('Invalid proxy call:",
                                          with: "ns._wrapError(data.pid, new Error('Invalid proxy call:")
                    .replacingOccurrences(of: "const resolve = inflight.get(msg.pid);", with: """
                    if (bgPort !== activeBGPort || !inflight.has(msg?.pid)) return;
                                const resolve = inflight.get(msg.pid);
                    """)
                try Data(source.utf8).write(to: file, options: .atomic)
            }
        case "commentBlocker":
            // This build already saves session state on each change and tab close.
            // A provisional tab can have an empty URL before the first navigation.
            let bridge = try resourceURL("core/ui-bridge.js", in: root)
            let source = try String(contentsOf: bridge, encoding: .utf8)
                .replacingOccurrences(of: "browser.runtime.onSuspend.addListener", with: "browser.runtime.onSuspend?.addListener")
                .replacingOccurrences(of: "const host = new URL(t.url).hostname", with: """
                if (!Utils.urlEligible(t.url)) return false
                        const host = new URL(t.url).hostname
                """)
                .replacingOccurrences(of: "browser.action.setBadgeTextColor(", with: "browser.action.setBadgeTextColor?.(")
            let utils = try resourceURL("core/utils.js", in: root)
            let helpers = try String(contentsOf: utils, encoding: .utf8)
                .replacingOccurrences(of: "const parsedUrl = new URL(url)", with: """
                if (!URL.canParse(url)) return false
                    const parsedUrl = new URL(url)
                """)
            let storage = try resourceURL("core/storage.js", in: root)
            let data = try String(contentsOf: storage, encoding: .utf8)
                .replacingOccurrences(of: "(await Storage.get(this._rootKey))[this._rootKey]",
                                      with: "(await Storage.get(this._rootKey))[this._rootKey] ?? this._cache")
            try Data(source.utf8).write(to: bridge, options: .atomic)
            try Data(helpers.utf8).write(to: utils, options: .atomic)
            try Data(data.utf8).write(to: storage, options: .atomic)
        case "vimeo":
            // document_end may run after Vimeo's last mutation. Inspect the mounted player once.
            let file = try resourceURL("vimeo.content.js", in: root)
            let source = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "if ( $player ) {", with: "if ( $player ) {\n    tryToInitPlayer(0, $player);")
            try Data(source.utf8).write(to: file, options: .atomic)
        case "zipReader":
            // Use the existing tab path instead of a separate 1080x700 desktop window.
            let config = try resourceURL("lib/config.js", in: root)
            let source = try String(contentsOf: config, encoding: .utf8)
                .replacingOccurrences(of: #""context": "win""#, with: #""context": "tab""#)
            try Data(source.utf8).write(to: config, options: .atomic)
        case "bookmarkDial":
            try prepareBookmarkDial(in: root)
        case "newTabOverride":
            try prepareNewTabOverride(in: root)
        case "emojiCheatsheet":
            try prepareEmojiSearch(in: root)
        case "colorPicker":
            try prepareColorPalette(in: root)
        case "mp3":
            // A normal extension tab keeps the encoder alive during file selection.
            // No desktop window geometry or additional permissions are needed.
            let script = #"""
            chrome.browserAction.onClicked.addListener(() => {
              chrome.tabs.create({url: chrome.runtime.getURL("data/popup/popup.html"), active: true});
            });
            """#
            try Data(script.utf8).write(to: resourceURL("background.js", in: root), options: .atomic)
            let page = try resourceURL("data/popup/popup.html", in: root)
            let html = try String(contentsOf: page, encoding: .utf8)
                .replacingOccurrences(of: #"accept="audio""#, with: #"accept="audio/*""#)
            let popup = try resourceURL("data/popup/popup.js", in: root)
            let listener = "document.getElementById('selectfiles').addEventListener('change', handleselectfiles, false);"
            let source = try String(contentsOf: popup, encoding: .utf8).replacingOccurrences(of: listener, with: "")
            try Data(html.utf8).write(to: page, options: .atomic)
            try Data((source + "\n" + listener).utf8).write(to: popup, options: .atomic)
        case "showHTML":
            try prepareElementInfo(in: root)
        case "myNotes":
            try prepareMyNotes(in: root)
        case "notepad":
            try prepareBrowserNotepad(in: root)
        case "webToPDF":
            // The native PDF stays in Soulo's preview. Only the user can save or share it.
            try Data(pagePDFAction.utf8).write(to: resourceURL("popup/download.js", in: root), options: .atomic)
            manifest["permissions"] = ["activeTab", "nativeMessaging"]
        case "torrentDownload":
            let html = try resourceURL("popup.html", in: root)
            let page = try String(contentsOf: html, encoding: .utf8)
                .replacingOccurrences(of: "<head>", with: #"<head><meta charset="utf-8">"#)
            let popup = try resourceURL("popup.js", in: root)
            let script = try String(contentsOf: popup, encoding: .utf8)
                .replacingOccurrences(of: "itemTitle.innerHTML = title;", with: "itemTitle.textContent = title;")
                .replacingOccurrences(of: "links = links[0];", with: "links = links?.[0];")
            let collector = try resourceURL("js/list_torrent.js", in: root)
            let source = try String(contentsOf: collector, encoding: .utf8)
                .replacingOccurrences(of: "var linkDecode = decodeURIComponent(magnetLink);",
                                      with: #"magnetLink = magnetLink.replace(/&amp;/g, "&");"#)
                .replacingOccurrences(of: "var titleLink = nameRegex.exec(magnetLink);",
                                      with: "var titleLink = new URLSearchParams(magnetLink.slice(8)).get('dn');")
                .replacingOccurrences(of: "titleLink && titleLink[1] ? titleLink[1] :", with: "titleLink ||")
            try Data(source.utf8).write(to: collector, options: .atomic)
            try Data(page.utf8).write(to: html, options: .atomic)
            try Data(script.utf8).write(to: popup, options: .atomic)
        default: break
        }
    }

    private static func prepareBookmarkDial(in root: URL) throws {
        let file = try resourceURL("content-scripts/bookmark-dial.js", in: root)
        // WebKit can load newtab before the install event sets defaults. Keep
        // the folder choice explicit, including if a folder was removed.
        let prompt = #"""
        let updateGeneration = 0;
        async function __updateDial() {
          const generation = ++updateGeneration;
          let items = [];
          if (bookmarkFolder) {
            try { items = await browser.bookmarks.getChildren(bookmarkFolder); }
            catch { items = []; }
          }
          if (generation !== updateGeneration) return;
          bookmarks = items.filter(item => item.url && !item.url.startsWith('place:'));
          __replaceBookmarkList();
          document.getElementById('choose-folder')?.remove();
          if (!bookmarks.length) {
            const button = document.createElement('button');
            button.id = 'choose-folder';
            button.textContent = browser.i18n.getUILanguage().startsWith('zh') ? '选择书签文件夹' : 'Choose bookmark folder';
            button.style.cssText = 'position:fixed;top:50%;left:50%;transform:translate(-50%,-50%);border:0;border-radius:24px;padding:14px 22px;color:white;background:#1266db;font:16px system-ui';
            button.addEventListener('click', () => browser.tabs.create({url:browser.runtime.getURL('options/options.html')}));
            document.body.appendChild(button);
            return;
          }
          __makeBookmarkListSortable();
          __makeDeleteLinksClickable();
          __makeLayout();
        }
        """#
        var script = try String(contentsOf: file, encoding: .utf8)
        guard let start = script.range(of: "function __updateDial() {"),
              let end = script.range(of: "let debounceTimeout;", range: start.upperBound..<script.endIndex) else { return }
        script.replaceSubrange(start.lowerBound..<end.lowerBound, with: prompt + "\n")
        script = script.replacingOccurrences(of: "background-image: url(${backgroundImageURL});",
                                             with: #"background-image: ${backgroundImageURL ? 'url(' + JSON.stringify(backgroundImageURL) + ')' : 'none'};"#)
            .replacingOccurrences(of: "backgroundColor = result[OPTION_BACKGROUND_COLOR];",
                                  with: "backgroundColor = result[OPTION_BACKGROUND_COLOR] || '#000000';")
            .replacingOccurrences(of: "backgroundSize = result[OPTION_BACKGROUND_SIZE];",
                                  with: "backgroundSize = result[OPTION_BACKGROUND_SIZE] || 'auto';")
            .replacingOccurrences(of: "if (!bookmarks) {",
                                  with: "if (!bookmarks?.length || window.innerWidth <= LIST_MARGIN || window.innerHeight <= LIST_MARGIN) {")
        try Data(script.utf8).write(to: file, options: .atomic)
    }

    private static func prepareNewTabOverride(in root: URL) throws {
        // Desktop listeners must not prevent toolbar and settings handlers
        // from registering. Remove unavailable controls from the tab preferences.
        let background = try resourceURL("js/core/background.js", in: root)
        let source = try String(contentsOf: background, encoding: .utf8)
            .replacingOccurrences(of: "browser.omnibox.", with: "browser.omnibox?.")
            .replacingOccurrences(of: "browser.sessions.onChanged.", with: "browser.sessions?.onChanged?.")
            .replacingOccurrences(of: "browser.menus.create(", with: "browser.menus?.create?.(")
            .replacingOccurrences(of: "Background.#pendingClosedNewTabs.push(",
                                  with: "if (browser.sessions?.onChanged) Background.#pendingClosedNewTabs.push(")
        let options = try resourceURL("js/core/options_page.js", in: root)
        let settings = try String(contentsOf: options, encoding: .utf8)
            .replacingOccurrences(of: "browser.browserSettings.newTabPosition.get({})",
                                  with: "browser.browserSettings?.newTabPosition?.get({})")
            .replacingOccurrences(of: "browser.contextualIdentities.query({}).catch(() => [])",
                                  with: "browser.contextualIdentities?.query({}).catch(() => []) ?? []")
            .replacingOccurrences(of: "browser.tabGroups.query({}).catch(() => [])",
                                  with: "browser.tabGroups?.query({}).catch(() => []) ?? []")
            .replacingOccurrences(of: "browser.runtime.getBrowserInfo()", with: "browser.runtime.getBrowserInfo?.() ?? {}")
            .replacingOccurrences(of: "OptionsPage.#$elements.$tabPosition.querySelector(",
                                  with: """
                                  if (!browser.browserSettings?.homepageOverride) document.querySelector('#type [value="homepage"]').disabled = true;
                                  if (!tabPosition) document.getElementById('tab-position-option').hidden = true;
                                  else OptionsPage.#$elements.$tabPosition.querySelector(
                                  """)
        let page = try resourceURL("js/core/newtab.js", in: root)
        let script = try String(contentsOf: page, encoding: .utf8)
            .replacingOccurrences(of: "void browser.history.deleteUrl(", with: "void browser.history?.deleteUrl?.(")
            .replacingOccurrences(of: "case 'homepage':", with: """
            case 'homepage':
                    if (!browser.browserSettings?.homepageOverride) {
                      await NewTab.#openNewTabPage('', false, tab, true);
                      break;
                    }
            """)
        try Data(source.utf8).write(to: background, options: .atomic)
        try Data(settings.utf8).write(to: options, options: .atomic)
        try Data(script.utf8).write(to: page, options: .atomic)
    }

    private static func prepareEmojiSearch(in root: URL) throws {
        let file = try resourceURL("popup.js", in: root)
        var script = try String(contentsOf: file, encoding: .utf8)
        guard let start = script.range(of: "let lastVal;"),
              let end = script.range(of: "}());", range: start.upperBound..<script.endIndex) else { return }
        // Touch keyboards and paste do not reliably emit keyup. Coalesce both paths
        // and leave the recent list untouched when rendering search results.
        script.replaceSubrange(start.lowerBound..<end.lowerBound, with: #"""
        let timer, lastVal, composing = false;
        function schedule(event) {
          clearTimeout(timer);
          if (composing || event.isComposing) return;
          setActiveGroup(searchInput);
          const query = searchInput.value.trim().toLowerCase();
          if (query === lastVal) return;
          timer = setTimeout(() => {
            if (query !== searchInput.value.trim().toLowerCase()) return;
            const items = document.createDocumentFragment();
            for (const emoji of emojis) {
              if (!emoji.name.includes(query) && !emoji.tags.some(tag => tag.includes(query))) continue;
              appendItem(items, emoji);
              if (items.childElementCount >= MAX_SEARCH_RESULTS) break;
            }
            searchContainer.replaceChildren(items);
            lastVal = query;
          }, 100);
        }
        searchInput.addEventListener("compositionstart", () => { composing = true; clearTimeout(timer); });
        searchInput.addEventListener("compositionend", event => { composing = false; schedule(event); });
        searchInput.addEventListener("input", schedule);
        searchInput.addEventListener("keyup", schedule);
        """#)
        try Data(script.utf8).write(to: file, options: .atomic)
    }

    private static func prepareColorPalette(in root: URL) throws {
        let page = try resourceURL("app.html", in: root)
        let js = try resourceURL("scripts/app.js", in: root)
        let css = try resourceURL("css/custom.css", in: root)
        let html = try String(contentsOf: page, encoding: .utf8).components(separatedBy: .newlines)
            .filter { !$0.contains("maxcdn.bootstrapcdn.com") && !$0.contains(">SOON<") }
            .joined(separator: "\n")
        var script = try String(contentsOf: js, encoding: .utf8)
        // The publisher binds another copy listener on every palette or format
        // change. Bind once per swatch and always use the current color value.
        guard let start = script.range(of: "colors[x].addEventListener('click'"),
              let end = script.range(of: "});", range: start.upperBound..<script.endIndex) else { return }
        script.replaceSubrange(start.lowerBound..<end.upperBound, with: #"colors[x].setAttribute("aria-label", colors[x].name);"#)
        script += #"""

        for (const tile of colors) {
          tile.tabIndex = 0;
          tile.setAttribute("role", "button");
          tile.addEventListener("click", () => {
            clipInput.value = tile.name;
            clipInput.select();
            document.execCommand("copy");
          });
          tile.addEventListener("keydown", event => {
            if (event.key !== "Enter" && event.key !== " ") return;
            event.preventDefault();
            if (!event.repeat) tile.click();
          });
        }
        """#
        // Keep the format menu positioned inside the popup without a CDN stylesheet.
        let styles = try String(contentsOf: css, encoding: .utf8) + """

        body { font-family: system-ui; height: min(400px, 100vh); }
        .navbar { display: flex; align-items: center; justify-content: space-between; position: relative; padding: 0 12px; }
        .clip { width: 78%; min-width: 0; font-size: 16px; }
        .format img { object-fit: contain; max-height: 44px; }
        .menu { right: 8px; top: 94%; width: min(200px, 94%); height: auto; overflow: hidden; z-index: 1; }
        .menu .menu-btn { display: block; height: 44px; line-height: 44px; cursor: pointer; }
        .menu-bottom { height: 44px; }
        .menu-bottom .menu-btn { border-bottom: 0; }
        """
        try Data(html.utf8).write(to: page, options: .atomic)
        try Data(script.utf8).write(to: js, options: .atomic)
        try Data(styles.utf8).write(to: css, options: .atomic)
    }

    private static func prepareElementInfo(in root: URL) throws {
        let file = try resourceURL("showHTML.js", in: root)
        let source = try String(contentsOf: file, encoding: .utf8)
        guard let start = source.range(of: "function setTheme()"),
              let end = source.range(of: "function addHover()") else { return }
        // Keep the publisher's positioning, size and theme controls. Replace
        // its per-element listener stack (which assumes a parent mouseenter)
        // with one inspector for touch, pointer, and dynamically added nodes.
        let script = """
        (() => {
          if (globalThis.__souloElementInfoClose) { globalThis.__souloElementInfoClose(); return; }
          if (!document.body) return;
          const controller = new AbortController();
          const pane = document.createElement('div');
          pane.id = 'showHTMLwDiv';
          const wStyle = pane.style;
          wStyle.cssText = 'position:fixed;left:0;width:100%;z-index:999998;box-sizing:border-box;font-family:monospace;white-space:pre-wrap;overflow-wrap:anywhere;overflow:auto;max-height:25vh';
          let theme, textSize, wrapperPos = 'top', bgVar;
          \(source[start.lowerBound..<end.lowerBound])
          function render() { setTheme(); setTextSize(); setPos(); wStyle.height='auto'; }
          render();
          (browser.storage.sync ?? browser.storage.local).get(null).then(settings => {
            theme=settings.theme; textSize=settings.textSize;
            wrapperPos=settings.divLoc==='bottom' ? 'bottom' : 'top';
            wStyle.top=wStyle.bottom=''; render();
          }).catch(() => {});
          function show(el) {
            if (!(el instanceof Element) || pane.contains(el)) return;
            pane.textContent = 'Element: <'+el.tagName+'>    ID: '+el.id+'    Class(es): '+(el.getAttribute('class')||'');
          }
          const options = {capture:true,passive:true,signal:controller.signal};
          document.addEventListener('mouseenter',e=>show(e.target),options);
          document.addEventListener('pointerup',e=>show(e.target),options);
          pane.addEventListener('click',togglePos,{signal:controller.signal});
          document.body.prepend(pane);
          show(document.body);
          globalThis.__souloElementInfoClose = () => {
            controller.abort(); pane.remove(); delete globalThis.__souloElementInfoClose;
          };
        })();
        """
        try Data(script.utf8).write(to: file, options: .atomic)
    }

    private static func prepareMyNotes(in root: URL) throws {
        let page = try resourceURL("mynotes.html", in: root)
        let css = try resourceURL("style.css", in: root)
        let file = try resourceURL("java.js", in: root)
        let html = try String(contentsOf: page, encoding: .utf8)
            .replacingOccurrences(of: #"<link rel="stylesheet" href="https://cdnjs.cloudflare.com/ajax/libs/font-awesome/4.7.0/css/font-awesome.min.css"/>"#, with: "")
        let style = try String(contentsOf: css, encoding: .utf8) + """

        body { margin: 0; overflow: auto; }
        .editor, #mnotes { box-sizing: border-box; width: 100%; resize: none; }
        .editor { height: auto; padding: 8px; overflow: hidden; }
        #mnotes { height: 50vh; min-height: 140px; max-height: 440px; overflow-wrap: anywhere; }
        .toolbar { grid-template-columns: repeat(5, minmax(0, 1fr)); gap: 6px; padding: 8px; }
        .tool-items { font: 17px system-ui; min-height: 40px; border-radius: 8px; }
        #bold { font-weight: bold; } #italic { font-style: italic; }
        #underline { text-decoration: underline; } #cut { text-decoration: line-through; }
        @media (min-width: 560px) { .toolbar { grid-template-columns: repeat(10,minmax(0,1fr)); } }
        """
        var script = try String(contentsOf: file, encoding: .utf8)
        guard let link = script.range(of: "function linkk()"),
              let cut = script.range(of: "function cutt()"), link.upperBound < cut.lowerBound,
              let paste = script.range(of: "function handlePaste (e)"), cut.upperBound < paste.lowerBound else { return }
        // The editor used keyup and a remote font. Input also fires for IME
        // commits and paste. Keep selection intact when pressing a tool.
        script.removeSubrange(paste.lowerBound...)
        script.replaceSubrange(link.lowerBound..<cut.lowerBound, with: #"""
            function insertLink(value) {
                const raw = value?.trim();
                if (!raw) return false;
                let url;
                try { url = new URL(/^https?:\/\//i.test(raw) ? raw : 'https://' + raw); }
                catch { return false; }
                if (!['https:','http:'].includes(url.protocol)) return false;
                const link = document.createElement('a');
                link.href = url.href;
                link.textContent = window.getSelection()?.toString() || raw;
                document.execCommand('insertHTML',false,link.outerHTML);
                return true;
            }
            function linkk() { insertLink(prompt('URL')); }
            MyNotes.addEventListener('paste', e => {
                const text = e.clipboardData?.getData('text/plain');
                if (!text) return;
                e.preventDefault();
                if (!/^(https?:\/\/|www\.)\S+$/i.test(text) || !insertLink(text))
                    document.execCommand('insertText',false,text);
            });
            const labels = {underline:'U',italic:'I',bold:'B',link:'↗',cut:'S',
                            left:'⇤',center:'↔',right:'⇥',undo:'↶',redo:'↷'};
            document.querySelectorAll('.toolbar button').forEach(button => {
                button.textContent = labels[button.id] || button.title;
                button.setAttribute('aria-label',button.title);
                button.addEventListener('mousedown', e => e.preventDefault());
            });

            """#)
        script = script.replacingOccurrences(of: "MyNotes.addEventListener('keyup'", with: "MyNotes.addEventListener('input'")
        try Data(html.utf8).write(to: page, options: .atomic)
        try Data(style.utf8).write(to: css, options: .atomic)
        try Data(script.utf8).write(to: file, options: .atomic)
    }

    private static func prepareBrowserNotepad(in root: URL) throws {
        let file = try resourceURL("main.js", in: root)
        var source = try String(contentsOf: file, encoding: .utf8)
        guard let start = source.range(of: "var documentText = localStorage.getItem('Content');"),
              let end = source.range(of: "functions.addColorBoxes(", range: start.upperBound..<source.endIndex),
              let unload = source.range(of: "windowObject.addEventListener('unload'"),
              let tail = source.range(of: "});", range: unload.upperBound..<source.endIndex) else { return }
        // WebKit can suspend a tab without an unload event. Save while editing
        // and flush on hide. Keep the original storage key and outer div format.
        source.removeSubrange(unload.lowerBound..<tail.upperBound)
        source.replaceSubrange(start.lowerBound..<end.lowerBound, with: #"""
            const area = writeAreaDiv;
            const status = document.createElement('div');
            status.setAttribute('role','status');
            area.before(status);
            const warn = () => {
                status.textContent = navigator.language.startsWith('zh')
                  ? '笔记未保存，请复制后再关闭' : 'Note not saved. Copy the text before closing.';
            };
            try {
                const saved = localStorage.getItem('Content');
                if (saved) {
                    // Previous notes may contain pasted markup. Restore only
                    // the editor's text and formatting, never live resources.
                    const fragment = document.createElement('template');
                    fragment.innerHTML = saved;
                    const root = fragment.content.querySelector('#writeArea');
                    if (root) {
                        for (const el of root.querySelectorAll('*')) {
                            if (!['B','I','U','STRONG','EM','FONT','BR','P','DIV','SPAN'].includes(el.tagName)) {
                                el.replaceWith(document.createTextNode(el.textContent));
                                continue;
                            }
                            const props = ['font-weight','font-style','text-decoration-line','font-size','font-family','color'];
                            const styles = props.map(key => [key,el.style.getPropertyValue(key)]);
                            for (const attr of [...el.attributes]) {
                                if (el.tagName !== 'FONT' || !['color','face','size'].includes(attr.name))
                                    el.removeAttribute(attr.name);
                            }
                            for (const [key,val] of styles) if (val) el.style.setProperty(key,val);
                        }
                        area.replaceChildren();
                        while (root.firstChild) area.appendChild(root.firstChild);
                    }
                } else area.textContent = '';
            } catch { warn(); }
            let timer, dirty = false;
            function save() {
                clearTimeout(timer);
                if (!dirty) return;
                try {
                    localStorage.setItem('Content',area.outerHTML);
                    dirty = false;
                    status.textContent = '';
                } catch { warn(); }
            }
            area.addEventListener('input', () => {
                dirty = true;
                clearTimeout(timer);
                timer = setTimeout(save,180);
            });
            area.addEventListener('blur',save);
            window.addEventListener('pagehide',save);
            document.addEventListener('visibilitychange', () => { if (document.hidden) save(); });

            """#)
        try Data(source.utf8).write(to: file, options: .atomic)
    }

    private static func prepareFaviconCustomizer(in root: URL, files: [String]) throws {
        for file in files where file.hasSuffix(".js") {
            let url = try resourceURL(file, in: root)
            let script = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(of: "results[SETTINGS_KEY];", with: "results[SETTINGS_KEY] ?? [];")
                .replacingOccurrences(of: "tab.url.startsWith(item.origin)", with: "tab?.url?.startsWith(item.origin)")
                .replacingOccurrences(of: "tab.title.indexOf", with: "(tab.title || '').indexOf")
                .replacingOccurrences(of: "browser.tabs.executeScript({", with: "browser.tabs.executeScript(tabId, {")
                .replacingOccurrences(of: "sender.id === 'favicon-customizer@muffinresearch.co.uk'",
                                      with: "!!sender.id && sender.id === browser.runtime.id")
            try Data(script.utf8).write(to: url, options: .atomic)
        }
    }

    // Firefox MV2 defaults to a persistent page. Only use WebKit event pages
    // for reviewed builds. Fingerprint the original manifest and each background
    // resource in load order, before adding bindings to the private install copy.
    private static func prepareFirefoxBackground(in root: URL, manifest: inout [String: Any],
                                                 rule: Rule?, key: String?) throws {
        guard manifest["manifest_version"] as? Int == 2,
              var background = manifest["background"] as? [String: Any] else { return }
        // A generator may leave an empty MV2 scripts list. There is no
        // background program to run or suspend. Never discard a page/worker.
        if Set(background.keys).isSubset(of: ["scripts", "persistent"]),
           let scripts = background["scripts"] as? [String], scripts.isEmpty {
            manifest.removeValue(forKey: "background")
            return
        }
        guard background["persistent"] as? Bool != false else { return }
        // Older signed Firefox builds can omit gecko.id. In the empty-ID
        // cases below both the original manifest and scripts must still match.
        let settings = (manifest["browser_specific_settings"] ?? manifest["applications"]) as? [String: Any]
        let gecko = settings?["gecko"] as? [String: Any]
        let id = gecko?["id"] as? String ?? ""
        guard let rule, let key, try rule.matches(in: root, manifestKey: key) else { return }
        let files = rule.files
        let actionFix = rule.action
        if actionFix == "countTabs" {
            // Installation can precede the attachment of the initial tab to the
            // extension controller. Refresh on activation and completed loads.
            let url = try resourceURL(files[0], in: root)
            let original = try String(contentsOf: url, encoding: .utf8)
            let script = original.replacingOccurrences(of: "setTimeout(function () {", with: """
                clearTimeout(countTabs.pending);
                countTabs.pending = setTimeout(function () {
                """)
            try Data((script + """

                browser.tabs.onActivated.addListener(countTabs);
                browser.tabs.onUpdated.addListener((id, change) => {
                  if (change.status === 'complete') countTabs();
                });
                """).utf8).write(to: url, options: .atomic)
        }
        if actionFix == "specialCharacters" {
            // The only background statement clears the popup's saved scroll
            // position. Its own popup already handles an absent initial value.
            manifest.removeValue(forKey: "background")
            return
        }
        if actionFix == "iTab" {
            // The default new tab belongs to the user. Opening a second
            // desktop from onInstalled competes with Soulo's new-tab action.
            // Keep the publisher's startup, storage and alarm handlers.
            let url = try resourceURL(files[0], in: root)
            let script = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(
                    of: #"navigator.userAgent.includes("Firefox")?chrome.tabs.create({url:"index.html"}):chrome.tabs.create({url:"chrome://newtab"})"#,
                    with: "void 0"
                )
                .replacingOccurrences(of: "chrome.action.", with: "chrome.browserAction.")
            try Data(script.utf8).write(to: url, options: .atomic)
        }
        if actionFix == "pasteLinks" {
            // A suspended background has no focused paste target. Run the
            // publisher's parser and preferences in a user-opened action page.
            let source = try String(contentsOf: resourceURL(files[0], in: root), encoding: .utf8)
            guard let start = source.range(of: "const editableArea ="),
                  let end = source.range(of: "})();", options: .backwards),
                  start.lowerBound < end.lowerBound else { return }
            let script = String(source[..<start.lowerBound]) + pasteLinksAction + "\n" + String(source[end.lowerBound...])
            try writeMobileAction(in: root, script: script, manifest: &manifest)
            // Keep the fields available to the publisher's preference code,
            // but don't offer discarded tabs or custom schemes on iOS.
            let options = try resourceURL("options.html", in: root)
            let html = try String(contentsOf: options, encoding: .utf8)
                .replacingOccurrences(of: "</head>", with: """
                    <style>.form-row:has(#discardNewTabs),.form-row:has(#additionalSchemes){display:none}</style></head>
                    """)
            try Data(html.utf8).write(to: options, options: .atomic)
            manifest["permissions"] = ["storage"]
            manifest.removeValue(forKey: "background")
            return
        }
        if actionFix == "sharePage" {
            // Read the tab and preference on each click. Do not open the
            // publisher welcome tab or register desktop-only menu contexts.
            let url = try resourceURL(files[0], in: root)
            let source = try String(contentsOf: url, encoding: .utf8)
            guard let firstRun = source.range(of: "// first run") else { return }
            let script = String(source[..<firstRun.lowerBound])
                .replacingOccurrences(of: #""image", "tab", "tools_menu""#, with: #""image""#)
                .replacingOccurrences(of: "browser.menus.", with: "(browser.menus || browser.contextMenus)?.")
            try Data(script.utf8).write(to: url, options: .atomic)
        }
        if actionFix == "linkedImages" {
            guard files.count >= 2 else { return }
            let url = try resourceURL(files[0], in: root)
            let source = try String(contentsOf: url, encoding: .utf8)
            guard let start = source.range(of: "browser.menus.onClicked") else { return }
            let menus = source[..<start.lowerBound]
                .replacingOccurrences(of: "browser.menus.", with: "(browser.menus || browser.contextMenus)?.")
            try Data((menus + "\n" + linkedImageMessages).utf8).write(to: url, options: .atomic)
            let collector = try resourceURL(files[1], in: root)
            let content = try String(contentsOf: collector, encoding: .utf8)
                .replacingOccurrences(of: "list.push(elm.src)", with: "list.push(elm.currentSrc || elm.src)")
                .replacingOccurrences(of: "if(elm.href.match(", with: "if(elm.pathname?.match(")
            try Data(content.utf8).write(to: collector, options: .atomic)
            try writeMobileAction(in: root, script: linkedImageAction, manifest: &manifest)
        }
        if actionFix == "measure" {
            // This build also declares an unrelated, remote-configured link
            // rewriter. Measurement only needs the tab the user tapped.
            manifest.removeValue(forKey: "content_scripts")
            manifest["permissions"] = ["activeTab"]
            let script = try resourceURL("background.js", in: root)
            let source = try String(contentsOf: script, encoding: .utf8)
            try Data(source.replacingOccurrences(of: "tab.Id", with: "tab.id").utf8).write(to: script, options: .atomic)

            let tool = try resourceURL("script.js", in: root)
            let original = try String(contentsOf: tool, encoding: .utf8)
            // Keep the original drawing code. Bind one set of handlers to the
            // overlay, including a cancellation path for interrupted touches.
            guard let start = original.range(of: "  letsGo =") else { throw BrowserExtensionError.invalidExtension }
            var body = original[..<start.lowerBound].split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.contains(".addEventListener('mouse") }.joined(separator: "\n")
            body += """
              const previous = document.getElementById("tslOverlay");
              if (previous) { previous.remove(); return; }
              manipulators.init();
              const overlay = manipulators.overlay;
              overlay.style.touchAction = "none";
              overlay.style.userSelect = "none";
              overlay.tabIndex = -1;
              overlay.focus({preventScroll: true});
              overlay.addEventListener("keydown", e => {
                if (e.key === "Escape") manipulators.destroy();
              });
              overlay.addEventListener("pointerdown", e => {
                if (!e.isPrimary || e.button !== 0) return;
                e.preventDefault();
                if (e.isTrusted) overlay.setPointerCapture(e.pointerId);
                x2 = e.clientX;
                y2 = e.clientY;
                manipulators.mDown(e);
              });
              overlay.addEventListener("pointermove", e => {
                if (e.isPrimary && drawIt) manipulators.mMove(e);
              });
              overlay.addEventListener("pointerup", e => {
                if (!e.isPrimary || !drawIt) return;
                manipulators.mMove(e);
                manipulators.mUp(e);
              });
              for (const event of ["lostpointercapture", "pointercancel"]) {
                overlay.addEventListener(event, e => { if (e.isPrimary) manipulators.mUp(e); });
              }
            })();
            """
            try Data(body.utf8).write(to: tool, options: .atomic)
        }
        if actionFix == "reload" {
            // WebKit can send the action without Firefox's modifier object.
            let script = try resourceURL("reload.js", in: root)
            let source = try String(contentsOf: script, encoding: .utf8)
            let updated = source.replacingOccurrences(of: "typeof(onClickData !== \"undefined\")", with: "onClickData")
                .replacingOccurrences(of: "onClickData.modifiers.includes", with: "onClickData.modifiers?.includes")
            try Data(updated.utf8).write(to: script, options: .atomic)
        }
        if id == certificateViewerID {
            try prepareCertificateViewer(in: root, manifest: &manifest)
            return
        }
        if id == "user-agent-switcher@ninetailed.ninja" {
            try prepareUserAgentSwitcher(in: root, manifest: &manifest)
        }
        if id == "weautopagerize@wantora.github.io" {
            try prepareAutoPagerize(in: root, manifest: &manifest)
        }
        if id == "{600b5fd4-9981-44e7-94d5-028ea5971f08}" {
            // Use the actual stylesheet in the current document as the state.
            // A single background flag gets out of sync on tab switches,
            // page reloads and event page suspensions.
            let content = try resourceURL("content.js", in: root)
            let source = try String(contentsOf: content, encoding: .utf8)
            let updated = source.replacingOccurrences(of: "if (message.command === \"activate\") {", with: """
            if (message.command !== "toggle") return;
              if (!injectedStylesheet?.isConnected) injectedStylesheet = null;
              if (!injectedStylesheet) {
            """).replacingOccurrences(of: "else if (message.command === \"deactivate\")", with: "else")
                .replacingOccurrences(of: "\n});", with: "\n  return Promise.resolve(!!injectedStylesheet?.isConnected);\n});")
            try Data(updated.utf8).write(to: content, options: .atomic)
            let script = """
            browser.browserAction.onClicked.addListener(async ({id: tabId}) => {
              const active = await browser.tabs.sendMessage(tabId, {command: 'toggle'}, {frameId: 0}).catch(() => null);
              if (typeof active !== 'boolean') return;
              await browser.browserAction.setIcon({tabId, path: active ? 'icon-active.png' : 'icon.png'});
            });
            browser.tabs.onUpdated.addListener((tabId, change) => {
              if (change.status === 'loading') browser.browserAction.setIcon({tabId, path: 'icon.png'});
            });
            """
            try Data(script.utf8).write(to: resourceURL("background.js", in: root), options: .atomic)
        }
        if id == "default-zoom@jamielinux.com" {
            // Match the native toolbar's limits in the form as well as the
            // event page. Present old off-step settings at their actual zoom.
            let page = try resourceURL("preferences.html", in: root)
            let form = try String(contentsOf: page, encoding: .utf8)
                .replacingOccurrences(of: "<code>300</code></strong>.", with: "<code>200</code></strong> in steps of 5.")
                .replacingOccurrences(of: #"step="1" min="30" max="300""#, with: #"required step="5" min="30" max="200""#)
            try Data(form.utf8).write(to: page, options: .atomic)
            let normalize = """
            function souloZoomPercent(value) {
              const n = Number(value);
              return Number.isFinite(n) && n >= 30 && n <= 300 ? Math.min(200, Math.round(n / 5) * 5) : 100;
            }

            """
            let preferences = try resourceURL("preferences.js", in: root)
            let options = try String(contentsOf: preferences, encoding: .utf8)
                .replacingOccurrences(of: "result.defaultZoom || defaultZoom", with: "souloZoomPercent(result.defaultZoom)")
            try Data((normalize + options).utf8).write(to: preferences, options: .atomic)
            let script = try resourceURL("background.js", in: root)
            let original = try String(contentsOf: script, encoding: .utf8)
            // onCreated can run before either the saved zoom or the site's
            // own preference has loaded. Use the publisher's conditional
            // setZoom on completed navigation, including after worker wake.
            let updated = original
                .replacingOccurrences(of: "gettingDefaultZoom.then", with: "const ready = gettingDefaultZoom.then")
                .replacingOccurrences(of: "defaultZoom = parsedZoom / 100;", with: "defaultZoom = souloZoomPercent(parsedZoom) / 100;")
                .replacingOccurrences(of: "if (changeInfo.status) {", with: "if (changeInfo.status === 'complete') {")
                .replacingOccurrences(of: "  defaultZoom = parseFloat(newSettings.defaultZoom.newValue) / 100;",
                                      with: "  if (newSettings.defaultZoom) defaultZoom = souloZoomPercent(newSettings.defaultZoom.newValue) / 100;")
                .replacingOccurrences(of: """
                browser.tabs.onCreated.addListener((tab) => {
                  browser.tabs.setZoom(tab.id, defaultZoom);
                });

                browser.tabs.onUpdated.addListener(setZoom);
                """, with: "browser.tabs.onUpdated.addListener((id, change) => ready.then(() => setZoom(id, change)));")
            try Data((normalize + updated).utf8).write(to: script, options: .atomic)
        }
        background["persistent"] = false
        manifest["background"] = background
    }

    // iOS ignores Firefox search-provider declarations. Give declarative
    // providers an explicit action without changing the user's search engine,
    // sending keystrokes to suggestions, or taking over another action.
    private static func prepareSearchProvider(in root: URL, manifest: inout [String: Any]) throws {
        guard let overrides = manifest["chrome_settings_overrides"] as? [String: Any],
              let provider = overrides["search_provider"] as? [String: Any],
              let version = manifest["manifest_version"] as? Int, [2, 3].contains(version),
              let name = provider["name"] as? String, !name.isEmpty, !name.contains("__MSG_"),
              var template = provider["search_url"] as? String,
              provider["search_url_post_params"] == nil,
              (provider["encoding"] as? String ?? "UTF-8").uppercased() == "UTF-8" else { return }
        let metadata: Set<String> = ["name", "short_name", "version", "manifest_version", "description", "icons",
                                     "developer", "author", "applications", "browser_specific_settings", "homepage_url",
                                     "chrome_settings_overrides", "web_accessible_resources", "permissions"]
        guard overrides.count == 1, metadata.isSuperset(of: manifest.keys) else { return }
        if let params = provider["search_url_get_params"] as? String, !params.isEmpty {
            guard !template.contains("#") else { return }
            template += (template.contains("?") ? "&" : "?") + params
        }
        let pieces = template.components(separatedBy: "{searchTerms}")
        guard pieces.count == 2, pieces[0].contains("?") || pieces[0].contains("#"),
              !template.contains("__MSG_"), !template.contains("\\"),
              !pieces.joined().contains(where: { "{}".contains($0) || $0.isWhitespace }),
              let address = URLComponents(string: pieces.joined(separator: "query")),
              address.scheme == "https", let host = address.host, !host.isEmpty,
              address.user == nil, address.password == nil, address.port == nil,
              !FileManager.default.fileExists(atPath: root.appendingPathComponent("__soulo_action.html").path),
              !FileManager.default.fileExists(atPath: root.appendingPathComponent("__soulo_action.js").path) else { return }
        let encoded = try JSONSerialization.data(withJSONObject: [name, template])
        let script = #"""
        (() => {
          const [name, template] = \#(String(decoding: encoded, as: UTF8.self));
          const destination = new URL(template.replace('{searchTerms}', 'query'));
          const zh = browser.i18n.getUILanguage().startsWith('zh');
          const label = document.createElement('label'), site = document.createElement('small');
          const form = document.createElement('form'), field = document.createElement('input');
          const submit = document.createElement('button'), status = document.createElement('output');
          label.textContent = name;
          label.htmlFor = field.id = 'query';
          label.style.cssText = 'font-weight:600;overflow-wrap:anywhere';
          site.textContent = destination.hostname;
          site.style.cssText = 'opacity:.72;overflow-wrap:anywhere;margin-top:-6px';
          form.style.cssText = 'display:flex;gap:8px';
          field.type = 'search';
          field.enterKeyHint = 'search';
          field.autocomplete = 'off';
          field.required = true;
          field.style.cssText = 'font:inherit;min-width:0;flex:1;border:0;border-radius:14px;padding:0 12px;background:#80808020';
          submit.textContent = field.placeholder = zh ? '搜索' : 'Search';
          submit.disabled = true;
          status.setAttribute('role','status');
          form.append(field, submit);
          document.body.append(label, site, form, status);
          let busy = false;
          field.addEventListener('input', () => {
            submit.disabled = busy || !field.value.trim();
            status.textContent = '';
          });
          form.addEventListener('submit', async event => {
            event.preventDefault();
            const query = field.value.trim();
            if (!query || busy) return;
            busy = submit.disabled = true;
            try {
              const url = new URL(template.replace('{searchTerms}', encodeURIComponent(query)));
              if (url.origin !== destination.origin) throw new Error();
              await browser.tabs.create({url:url.href, active:true});
              window.close();
            } catch {
              status.textContent = zh ? '无法打开，请重试' : 'Could not open. Try again.';
            } finally {
              busy = false;
              submit.disabled = !field.value.trim();
            }
          });
        })();
        """#
        try writeMobileAction(in: root, script: script, manifest: &manifest)
    }

    private static func writeMobileAction(in root: URL, script: String, manifest: inout [String: Any]) throws {
        let html = """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        :root{color-scheme:light dark;font:16px -apple-system,sans-serif}
        body{width:min(310px,calc(100vw - 28px));margin:14px;display:grid;gap:10px}
        button,textarea{font:inherit;min-height:44px;border:0;border-radius:14px;padding:10px 14px}
        button{background:#1266db;color:white}button+button{background:#80808024;color:inherit}
        textarea{resize:vertical;background:#8080801a;min-height:112px;box-sizing:border-box;width:100%}
        button:disabled{opacity:.45}output{font-size:14px}output:empty{display:none}
        </style><body><script src="__soulo_action.js"></script></body>
        """
        try Data(html.utf8).write(to: root.appendingPathComponent("__soulo_action.html"), options: .atomic)
        try Data(script.utf8).write(to: root.appendingPathComponent("__soulo_action.js"), options: .atomic)
        let key = manifest["manifest_version"] as? Int == 3 ? "action" : "browser_action"
        var action = manifest[key] as? [String: Any] ?? [:]
        action["default_popup"] = "__soulo_action.html"
        manifest[key] = action
    }

    private static let pasteLinksAction = #"""
    const zh = browser.i18n.getUILanguage().startsWith('zh');
    const field = document.createElement('textarea'), open = document.createElement('button'), status = document.createElement('output');
    field.placeholder = zh ? '粘贴网址，每行一个' : 'Paste links, one per line';
    field.setAttribute('aria-label',field.placeholder);
    field.autocapitalize='off'; field.spellcheck=false;
    open.textContent = zh ? '打开链接' : 'Open links';
    document.body.append(field, open, status);
    const webLink = url => { try { return /^https?:$/i.test(new URL(url).protocol); } catch { return false; } };
    let useHTML = false;
    lib_Prefs.get(['supportHTMLLink']).then(prefs => { useHTML = prefs.supportHTMLLink; });
    field.addEventListener('paste', event => {
      const html = event.clipboardData?.getData('text/html');
      if (!useHTML || !html || field.value) return;
      const tpl = document.createElement('template');
      tpl.innerHTML = html;
      const links = Array.from(tpl.content.querySelectorAll('a[href],area[href]'), a=>a.getAttribute('href')).filter(webLink);
      if (!links.length) return;
      event.preventDefault();
      // Never open hidden anchors without showing their URLs for review.
      const text = event.clipboardData.getData('text/plain');
      field.value = [text, ...links.filter(link => !text.includes(link))].join('\n').trim();
    });
    open.onclick = async () => {
      open.disabled = true;
      try {
        const prefs = await lib_Prefs.get(['switchToNewTabs','heuristicMode','additionalSchemes','removeURLDup']);
        const urls = urlListParser(field.value, prefs);
        if (!urls.length && prefs.heuristicMode) urls.push(parseURLHeuristic(field.value));
        let links = urls.filter(webLink);
        if (prefs.removeURLDup) links = [...new Set(links)];
        if (!links.length) { status.textContent = zh ? '请输入有效的网址' : 'Enter a valid link'; return; }
        for (const [i,url] of links.entries()) await browser.tabs.create({url,active:prefs.switchToNewTabs && i===links.length-1});
        window.close();
      } catch { status.textContent=zh ? '打开失败，请检查网址' : 'Could not open links'; }
      finally { open.disabled=false; }
    };
    """#

    private static let linkedImageMessages = #"""
    async function collectImages(mode, tab) {
      if (!tab) [tab] = await browser.tabs.query({currentWindow:true,active:true});
      const {list} = await browser.tabs.sendMessage(tab.id,{greeting:mode});
      const urls = [...new Set(list)].filter(url => /^https?:\/\//i.test(url));
      let saved = 0;
      for (const url of urls) {
        try { await chrome.downloads.download({url,conflictAction:'uniquify'}); saved++; } catch {}
      }
      return {count:urls.length,saved};
    }
    (browser.menus || browser.contextMenus)?.onClicked.addListener((info,tab) => {
      const mode = info.menuItemId==='downloadDisp' ? 'disp' : info.menuItemId==='downloadLink' ? 'link' : null;
      if (mode) return collectImages(mode,tab).catch(() => {});
    });
    browser.runtime.onMessage.addListener((request, sender) => {
      if (sender.id !== browser.runtime.id || sender.url !== browser.runtime.getURL('__soulo_action.html') ||
          !['link','disp'].includes(request?.collect)) return;
      return collectImages(request.collect);
    });
    """#

    private static let linkedImageAction = #"""
    const zh = browser.i18n.getUILanguage().startsWith('zh');
    const status = document.createElement('output');
    for (const [mode,label] of [['disp',zh?'下载页面图片':'Download page images'],['link',zh?'下载链接中的图片':'Download linked images']]) {
      const button = document.createElement('button');
      button.id=mode; button.textContent=label;
      button.onclick = async () => {
        const buttons = document.querySelectorAll('button');
        buttons.forEach(b=>b.disabled=true);
        try {
          const {saved,count} = await browser.runtime.sendMessage({collect:mode});
          status.textContent = count ? (zh?'已提交 ':'Queued ')+saved+'/'+count : (zh?'未找到图片':'No images found');
        } catch { status.textContent = zh?'请刷新网页后重试':'Reload the page and try again'; }
        finally { buttons.forEach(b=>b.disabled=false); }
      };
      document.body.append(button);
    }
    document.body.append(status);
    """#

    // Only weAutoPagerize's tabDisable flag needs Firefox sessions. Keep it
    // private to this extension and browser session, including across event
    // page suspensions. Never persist browsing addresses in local storage.
    static let autoPagerTabState = #"""
    const souloPagerTabs = (() => {
      if (browser.sessions?.getTabValue && browser.sessions?.setTabValue) return browser.sessions;
      const area = browser.storage.session;
      const key = id => 'weAutoPagerize.tabDisable.' + id;
      browser.tabs.onRemoved.addListener(id => area.remove(key(id)));
      return {
        async getTabValue(id) { const k = key(id); return (await area.get(k))[k]; },
        setTabValue(id, _, value) {
          return value === 'true' ? area.set({[key(id)]: value}) : area.remove(key(id));
        }
      };
    })();
    """#

    private static func prepareAutoPagerize(in root: URL, manifest: inout [String: Any]) throws {
        let script = try resourceURL("background.js", in: root)
        let source = try String(contentsOf: script, encoding: .utf8)
        // Register the listener before reading the bundled rules. Otherwise
        // the first getData on a cold event page is lost.
        let updated = source
            .replacingOccurrences(of: "await Promise.all([siteinfoManager.init(), excludeList.init()]);",
                                  with: "const ready = Promise.all([siteinfoManager.init(), excludeList.init()]);")
            .replacingOccurrences(of: "if (message) {", with: "await ready; if (message) {")
            // The bundled 2.4 MB rule set is already on disk. Only cache
            // custom rule feeds, which the publisher updates incrementally.
            .replacingOccurrences(of: "await Prefs_default.set({ siteinfoData });",
                                  with: "if (siteinfoURL) await Prefs_default.set({ siteinfoData });")
            .replacingOccurrences(of: "browser.sessions.", with: "souloPagerTabs.")
            .replacingOccurrences(of: "browser.menus.onShown.addListener", with: """
            if (!browser.menus.onShown) {
                  const refresh = async tabId => {
                    const revision = ++lastMenuInstanceId;
                    const checked = await souloPagerTabs.getTabValue(tabId, "tabDisable") === "true";
                    if (revision === lastMenuInstanceId) browser.menus.update("tabDisableMenu", {checked});
                  };
                  browser.tabs.onActivated.addListener(({tabId}) => refresh(tabId));
                  const [active] = await browser.tabs.query({active: true, currentWindow: true});
                  if (active && !lastMenuInstanceId) await refresh(active.id);
                  return;
                }
                browser.menus.onShown.addListener
            """)
            .replacingOccurrences(of: "browser.menus.onHidden.addListener", with: "browser.menus.onHidden?.addListener")
            .replacingOccurrences(of: "browser.menus.refresh()", with: "browser.menus.refresh?.()")
            .replacingOccurrences(of: #"`button.svg#${state}`"#, with: #"`__soulo_pager_${state}.svg`"#)
        try Data((autoPagerTabState + "\n" + updated).utf8).write(to: script, options: .atomic)

        // WKWebExtension resolves icon paths as files, including the fragment.
        // Materialize the publisher's SVG states as separate resources.
        let icon = try String(contentsOf: resourceURL("button.svg", in: root), encoding: .utf8)
        for state in ["default", "disable", "enable", "loading", "error"] {
            let image = icon.replacingOccurrences(of: "#\(state):target", with: "#\(state)")
                .replacingOccurrences(of: "#\(state):not(:target)", with: "#\(state):not(#\(state))")
            try Data(image.utf8).write(to: resourceURL("__soulo_pager_\(state).svg", in: root), options: .atomic)
        }
        var action = manifest["browser_action"] as? [String: Any] ?? [:]
        action["default_icon"] = "icon.svg"
        manifest["browser_action"] = action
    }

    // This build only changes the User-Agent header. Translate the user's
    // choices to extension-owned session rules, scoped to granted hosts. Do not
    // expose a blocking webRequest API or change WKWebView's global settings.
    private static func prepareUserAgentSwitcher(in root: URL, manifest: inout [String: Any]) throws {
        let file = try resourceURL("background/main.js", in: root)
        var source = try String(contentsOf: file, encoding: .utf8)
        guard let start = source.range(of: "browser.webRequest.onBeforeSendHeaders.addListener("),
              let end = source.range(of: ");", range: start.upperBound..<source.endIndex),
              var permissions = manifest["permissions"] as? [String] else { throw BrowserExtensionError.invalidExtension }
        source.removeSubrange(start.lowerBound..<end.upperBound)
        source = source.replacingOccurrences(of: "browser.webRequest.onBeforeSendHeaders.removeListener(requestListener);", with: "")
            .replacingOccurrences(of: "browser.webRequest.handlerBehaviorChanged().catch(console.error);",
                                  with: "await souloApplyUserAgent();")
        try Data((userAgentSessionRules + "\n" + source).utf8).write(to: file, options: .atomic)
        permissions.removeAll { $0 == "webRequest" || $0 == "webRequestBlocking" }
        permissions.append("declarativeNetRequestWithHostAccess")
        manifest["permissions"] = permissions
    }

    static let userAgentSessionRules = #"""
    'use strict';
    let souloAgentUpdate=Promise.resolve();
    function souloApplyUserAgent(){
      const apply=async()=>{
        const api=browser.declarativeNetRequest;
        const removeRuleIds=(await api.getSessionRules()).map(rule=>rule.id);
        const addRules=[];
        function add(value,condition,priority){
          // WebKit excludes main-frame navigations when types are omitted.
          condition.resourceTypes=['main_frame','sub_frame','xmlhttprequest','script','stylesheet','image','media','font','other'];
          const valid=typeof value==='string'&&/^[\x20-\x7e]{1,4096}$/.test(value);
          if(!valid&&priority===1)return;
          const action=valid?{type:'modifyHeaders',requestHeaders:[{header:'User-Agent',operation:'set',value}]}:{type:'allow'};
          addRules.push({id:addRules.length+1,priority,action,condition});
        }
        for(const scheme of ['http','https'])add(options.current,{urlFilter:'|'+scheme+'://'},1);
        const overrides=Array.from(matchingEngine.enumerateCachedItems());
        let priority=overrides.length+1;
        for(const {pattern,content} of overrides){
          const scheme=pattern.minimalProtocol,host=pattern.hostname,port=pattern.minimalPort;
          if(!['http','https'].includes(scheme)||typeof host!=='string'||!host||
             !/^[a-zA-Z0-9.-]+$/.test(host)||(port!==null&&(!Number.isInteger(port)||port<1||port>65535)))continue;
          const suffix=host+(port?':'+port:'')+'/';
          add(content.userAgent,{urlFilter:'|'+scheme+'://'+suffix},priority);
          if(pattern.isWildcard){
            add(content.userAgent,{urlFilter:'|'+scheme+'://*.'+suffix,requestDomains:[host]},priority);
          }
          priority--;
        }
        if(!addRules.length&&!removeRuleIds.length)return;
        try{await api.updateSessionRules({removeRuleIds,addRules})}
        catch(error){
          // Never leave the previous identity active after an invalid change.
          if(removeRuleIds.length)await api.updateSessionRules({removeRuleIds});
          throw error;
        }
      };
      souloAgentUpdate=souloAgentUpdate.catch(()=>{}).then(apply);
      return souloAgentUpdate;
    }
    """#

    static let certificateViewerID = "a2fff151f5ad0ef63cbd7e454e8907c1fa9cc32008f489178775570374f408a7@pokeinthe.io"

    // WebKit has no Firefox request-ID/security-info lookup. Ask for the visible
    // page's certificate on demand, using the publisher's viewer and DER parser.
    // Don't reload existing tabs or keep a cross-tab certificate cache.
    private static func prepareCertificateViewer(in root: URL, manifest: inout [String: Any]) throws {
        let url = try resourceURL("viewer/index.js", in: root)
        let bytes = try Data(contentsOf: url)
        let call = #"chrome.runtime.sendMessage({action:"getSecurityInfo",tabId:e},async e=>{"#
        guard let range = bytes.range(of: Data(call.utf8)) else { return }
        let replacement = #"""
        chrome.runtime.sendNativeMessage("com.dkluge.Soulo.WebExtensionCompatibility",
          {souloCompatibility:1,api:"activeTabCertificate"},async response=>{
            const e=response?.chain?.length ? {certificates:response.chain.map(b64=>({
              rawDER:Array.from(atob(b64),c=>c.charCodeAt(0))
            }))} : undefined;
            if(!e){document.body.textContent=chrome.i18n.getUILanguage().startsWith("zh")
              ?"请在已授权的 HTTPS 网页加载完成后查看证书。"
              :"Open a permitted HTTPS page and wait for it to finish loading.";return}
        """#
        try writePatchedScript(bytes, replacing: range, with: replacement, to: url)
        manifest.removeValue(forKey: "background")
        manifest.removeValue(forKey: "page_action")
        manifest["browser_action"] = ["default_title": "Certainly Something", "default_popup": "viewer/index.html",
                                      "default_icon": "icons/secure.svg"]
        manifest["options_ui"] = ["page": "viewer/upload.html", "open_in_tab": true]
        manifest["permissions"] = ["https://*/*", "tabs", "webRequest", "nativeMessaging"]
    }

    // Some Firefox MV3 packages ship their event scripts but leave the
    // Chromium-only worker in the manifest. Only select an explicit alternative
    // when the local worker is absent. Validate every script in the usual path.
    private static func selectPackagedEventPage(in root: URL, manifest: inout [String: Any]) {
        guard manifest["manifest_version"] as? Int == 3,
              let settings = manifest["browser_specific_settings"] as? [String: Any],
              settings["gecko"] is [String: Any],
              var background = manifest["background"] as? [String: Any],
              Set(background.keys) == ["scripts", "service_worker"],
              let scripts = background["scripts"] as? [String], !scripts.isEmpty,
              let worker = background["service_worker"] as? String,
              !worker.contains("__soulo"), worker.hasSuffix(".js"),
              let url = try? resourceURL(worker, in: root),
              !FileManager.default.fileExists(atPath: url.path) else { return }
        background.removeValue(forKey: "service_worker")
        manifest["background"] = background
    }

    private static func requireBackgroundFiles(in manifest: [String: Any], root: URL) throws {
        guard let background = manifest["background"] as? [String: Any] else { return }
        var files = (background["scripts"] as? [String] ?? []) + [background["page"] as? String].compactMap { $0 }
        if let worker = background["service_worker"] as? String {
            files.append(worker)
            // Prepared packages can point at a generated bootstrap on disk.
            // Check its publisher entry point as well.
            do {
                let original = try originalWorkerURL(worker, isModule: background["type"] as? String == "module", in: root)
                if original.lastPathComponent != worker.split(separator: "/").last.map(String.init) {
                    files.append(String(original.path.dropFirst(root.resolvingSymlinksInPath().standardizedFileURL.path.count + 1)))
                }
            } catch {
                throw WebExtensionInstallationFailure(stage: .background(worker), underlying: error)
            }
        }
        for path in files {
            do {
                let file = try resourceURL(path, in: root)
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw CocoaError(.fileNoSuchFile)
                }
            } catch {
                throw WebExtensionInstallationFailure(stage: .background(path), underlying: error)
            }
        }
    }

    private static func originalWorkerURL(_ reference: String, isModule: Bool, in root: URL) throws -> URL {
        // Recover the original entry point from wrappers installed by earlier
        // Soulo versions, so updating compatibility never nests wrappers.
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let pattern = isModule ? #"import\s+("(?:[^"\\]|\\.)*")\s*;"#
            : #"importScripts\((?:\s*"(?:[^"\\]|\\.)*"\s*,\s*)+("(?:[^"\\]|\\.)*")\s*\);"#
        let regex = try NSRegularExpression(pattern: pattern)
        var current = try resourceURL(reference, in: root)
        var visited = Set<URL>()
        while true {
            let name = current.lastPathComponent
            let isBlobLoader = name == "__soulo_blob_worker.js"
            guard isBlobLoader || name.hasPrefix("__soulo_webextension_background_"),
                  let source = try? String(contentsOf: current, encoding: .utf8),
                  isBlobLoader ? source.contains(WebExtensionBlobScript.backgroundFilename)
                    : source.contains("__soulo_webextension_compatibility.js") || source.contains(nativeBindingsFilename)
            else { return current }
            guard visited.insert(current).inserted,
                  let match = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).last,
                  let range = Range(match.range(at: 1), in: source),
                  let original = try JSONSerialization.jsonObject(with: Data(source[range].utf8), options: [.fragmentsAllowed]) as? String,
                  let url = URL(string: original, relativeTo: current)?.absoluteURL,
                  url.path.hasPrefix(base)
            else { throw BrowserExtensionError.invalidExtension }
            current = try resourceURL(String(url.path.dropFirst(base.count)), in: root)
        }
    }

    private static func javaScriptString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    private static func zipPayload(from data: Data) throws -> Data {
        guard data.count >= 4 else { throw BrowserExtensionError.invalidExtension }
        if data[0] == 0x50, data[1] == 0x4B {
            return data
        }
        guard String(data: data.prefix(4), encoding: .ascii) == "Cr24",
              let version = data.littleEndianUInt32(at: 4) else {
            throw BrowserExtensionError.invalidExtension
        }
        let offset: Int
        switch version {
        case 2:
            guard let publicKeyLength = data.littleEndianUInt32(at: 8),
                  let signatureLength = data.littleEndianUInt32(at: 12) else {
                throw BrowserExtensionError.invalidExtension
            }
            offset = 16 + Int(publicKeyLength) + Int(signatureLength)
        case 3:
            guard let headerLength = data.littleEndianUInt32(at: 8) else {
                throw BrowserExtensionError.invalidExtension
            }
            offset = 12 + Int(headerLength)
        default:
            throw BrowserExtensionError.invalidExtension
        }
        guard offset >= 0, offset + 4 <= data.count,
              data[offset] == 0x50, data[offset + 1] == 0x4B else {
            throw BrowserExtensionError.invalidExtension
        }
        return data.subdata(in: offset..<data.count)
    }

    private static let compatibilityBridgeJavaScript = makeBridge(userScripts: WebExtensionUserScriptsScript.javaScript)
    private static let bridgeWithoutUserScripts = makeBridge(userScripts: "")

    private static func makeBridge(userScripts: String) -> String {
        #"""
    (() => {
      'use strict';
      const root = globalThis;
      const chrome = root.chrome || root.browser;
      if (!chrome || !chrome.runtime || root.__souloCompatibilityInstalled) return;
      try { Object.defineProperty(root, '__souloCompatibilityInstalled', { value: true }); }
      catch (_) { root.__souloCompatibilityInstalled = true; }
      if (!root.chrome) {
        try { root.chrome = chrome; } catch (_) {}
      }
      const setIfMissing = (target, key, value) => {
        if (!target || target[key]) return target && target[key];
        try { target[key] = value; } catch (_) {}
        if (target[key]) return target[key];
        try { Object.defineProperty(target, key, { configurable: true, value }); } catch (_) {}
        return target[key] || value;
      };
      const host = 'com.dkluge.Soulo.WebExtensionCompatibility';
      \#(WebExtensionTampermonkeyAdapter.javaScript)
      const event = () => ({
        addListener() {}, removeListener() {}, hasListener() { return false; },
        hasListeners() { return false; }
      });
      // iOS has no desktop keyboard shortcuts. Keep registration safe without
      // rewriting the extension's source; the management page reports this limit.
      const commands = chrome.commands || {};
      setIfMissing(commands, 'onCommand', event());
      setIfMissing(commands, 'getAll', function(callback) {
        if (typeof callback === 'function') { callback([]); return; }
        return Promise.resolve([]);
      });
      setIfMissing(chrome, 'commands', commands);
      if (root.browser && root.browser !== chrome) setIfMissing(root.browser, 'commands', commands);
      const native = (payload, callback, transform = value => value) => {
        let settled = false;
        let resolveReply, rejectReply;
        const promise = new Promise((resolve, reject) => { resolveReply = resolve; rejectReply = reject; });
        if (typeof callback === 'function') promise.catch(() => {});
        const done = value => {
          if (settled) return;
          const lastError = chrome.runtime.lastError;
          if (lastError) {
            failed(new Error(lastError.message || String(lastError)));
            return;
          }
          settled = true;
          try {
            const result = transform(value);
            resolveReply(result);
            if (typeof callback === 'function') callback(result);
          } catch (error) { rejectReply(error); }
        };
        const failed = error => {
          if (settled) return;
          settled = true;
          rejectReply(error);
          if (typeof callback === 'function') callback(undefined);
        };
        try {
          if (typeof chrome.runtime.sendNativeMessage !== 'function') {
            failed(new Error('The native extension compatibility host is unavailable.'));
          } else {
            const result = chrome.runtime.sendNativeMessage(host, payload, done);
            if (result && typeof result.then === 'function') result.then(done, failed);
          }
        } catch (error) { failed(error); }
        return typeof callback === 'function' ? undefined : promise;
      };
      const manifest = chrome.runtime.getManifest?.() || {};
      (\#(WebExtensionBookmarksScript.javaScript))(chrome,root,manifest,native,setIfMissing,host);
      \#(WebExtensionActionColorCompatibility.javaScript)(root,chrome,manifest,native,setIfMissing);
      const declaredPermissions = [...(manifest.permissions || []), ...(manifest.optional_permissions || [])];
      if (root.location?.protocol === 'webkit-extension:' && declaredPermissions.includes('fontSettings')) {
        // Dark Reader uses the device's actual font families in its theme picker.
        // https://developer.chrome.com/docs/extensions/reference/api/fontSettings#method-getFontList
        function getFontList(callback) {
          if (arguments.length > 1 || (callback !== undefined && typeof callback !== 'function'))
            throw new TypeError('Invalid fontSettings.getFontList arguments.');
          // Keep pickers renderable when a user revokes access. A Promise
          // caller still receives the native permission error.
          const receive = callback && (fonts => callback(fonts ?? []));
          return native({souloCompatibility:1, api:'fontSettings', operation:'getFontList'}, receive);
        }
        for (const api of new Set([chrome, root.browser])) {
          if (!api) continue;
          if (api.fontSettings) setIfMissing(api.fontSettings, 'getFontList', getFontList);
          else setIfMissing(api, 'fontSettings', {getFontList});
        }
      }
      const managedPermissions = [\#(managedPermissionNames.map { "'\($0)'" }.joined(separator: ","))];
      for(const permissions of new Set([chrome.permissions,root.browser?.permissions])){
        for(const method of ['contains','request']){
          const original=permissions?.[method];
          if(typeof original!=='function')continue;
          const wrapped=function(request,callback){
            const name=request&&Object.keys(request).every(key=>key==='permissions'||key==='origins')
              &&(request.origins===undefined||Array.isArray(request.origins)&&request.origins.length===0)
              &&Array.isArray(request.permissions)&&request.permissions.length===1?request.permissions[0]:null;
            if(arguments.length>2||(callback!==undefined&&typeof callback!=='function')||!managedPermissions.includes(name)||!declaredPermissions.includes(name)){
              return Reflect.apply(original,permissions,arguments);
            }
            const requestAccess = method === 'request' && ['history','notifications'].includes(name)
              && root.location?.protocol === 'webkit-extension:' && root.navigator?.userActivation?.isActive === true;
            return native({souloCompatibility:1,api:'permissionStatus',name,requestAccess},callback);
          };
          try{Object.defineProperty(permissions,method,{configurable:true,writable:true,value:wrapped});}catch(_){}
        }
      }
      const hasRequiredHosts = !!manifest.host_permissions?.length
        || (manifest.permissions || []).some(value => value === '<all_urls>' || value.includes('://'));
      if (declaredPermissions.includes('tabs') && !hasRequiredHosts) {
        for (const tabs of new Set([chrome.tabs, root.browser?.tabs])) {
          if (!tabs?.query) continue;
          const query = tabs.query.bind(tabs);
          // WebKit can return a tab ID while withholding its URL when only
          // the Chrome tabs permission was granted. Match the original tab
          // IDs against a fresh native enumeration before filling fields.
          const enrich = async value => {
            const items = Array.isArray(value) ? value : [value];
            const missing = items.filter(tab => tab && !tab.incognito && !tab.url
              && Number.isInteger(tab.index) && Number.isSafeInteger(tab.id));
            if (!missing.length) return value;
            try {
              const data = await native({souloCompatibility:1, api:'tabMetadata',
                indexes:missing.map(tab => tab.index)});
              if (!Array.isArray(data) || !data.length) return value;
              const live = new Map((await query({})).map(tab => [tab.id,tab]));
              const metadata = new Map(data.map(tab => [tab.index,tab]));
              for (const tab of missing) {
                const current = live.get(tab.id), entry = metadata.get(tab.index);
                if (!entry || !current || current.incognito || current.index !== tab.index
                    || current.windowId !== tab.windowId || current.active !== entry.active) continue;
                tab.url = current.url || entry.url;
                if (!tab.title && entry.title) tab.title = entry.title;
              }
            } catch (_) {}
            return value;
          };
          for (const method of ['query','get','getCurrent']) {
            if (typeof tabs[method] !== 'function' || tabs[method].__souloTabMetadata) continue;
            const original = tabs[method];
            const wrapped = function(...args) {
              const callback = typeof args.at(-1) === 'function' ? args.pop() : null;
              if (!callback) return Reflect.apply(original,tabs,args).then(enrich);
              return Reflect.apply(original,tabs,[...args,value => {
                if (chrome.runtime.lastError || value == null) callback(value);
                else enrich(value).then(callback);
              }]);
            };
            Object.defineProperty(wrapped,'__souloTabMetadata',{value:true});
            try { Object.defineProperty(tabs,method,{value:wrapped,configurable:true,writable:true}); } catch (_) {}
          }
        }
      }
      if (declaredPermissions.includes('proxy') && !chrome.proxy?.settings) {
        // No extension owns the system proxy. Listeners may register, but
        // Soulo cannot report route changes or failures it does not observe.
        const readOnlyEvent = () => {
          const listeners = new Set();
          return {
            addListener(listener) { if (typeof listener === 'function') listeners.add(listener); },
            removeListener(listener) { listeners.delete(listener); },
            hasListener(listener) { return listeners.has(listener); },
            hasListeners() { return listeners.size > 0; }
          };
        };
        const settings = {
          get(details, callback) {
            return native({souloCompatibility:1, api:'proxy', operation:'get'}, callback);
          },
          set(details, callback) {
            return native({souloCompatibility:1, api:'proxy', operation:'set'}, callback);
          },
          clear(details, callback) {
            return native({souloCompatibility:1, api:'proxy', operation:'clear'}, callback);
          },
          onChange: readOnlyEvent()
        };
        const proxy = chrome.proxy || {};
        setIfMissing(proxy, 'settings', settings);
        setIfMissing(proxy, 'onProxyError', readOnlyEvent());
        setIfMissing(chrome, 'proxy', proxy);
        if (root.browser && root.browser !== chrome) setIfMissing(root.browser, 'proxy', proxy);
      }
      \#(WebExtensionDownloadsScript.javaScript)
      \#(userScripts)
      // WebKit can report install again when a context is re-created. All
      // publishers, including welcome-page listeners, share the native version
      // gate; the old adapter entry point uses this same event subscription.
      if (!root.__souloAddInstallationListener) {
        const source=chrome.runtime.onInstalled;
        const originalAdd=source?.addListener?.bind(source);
        const originalRemove=source?.removeListener?.bind(source);
        if(originalAdd) {
          const listeners=new Set();let registered=false;
          const dispatch=details=>{
            for(const listener of Array.from(listeners)) {
              if(!listeners.has(listener))continue;
              try{listener(details);}catch(error){console.error(error);}
            }
          };
          const receive=details=>native({souloCompatibility:1,api:'lifecycle',operation:'installation',details}).then(result=>{
            if(!result?.skip)dispatch(result?.details||details);
          },error=>{console.error(error);dispatch(details);});
          const methods={
            addListener(listener) {
              if(typeof listener!=='function')throw new TypeError('Installation listener must be a function.');
              listeners.add(listener);
              if(!registered){originalAdd(receive);registered=true;}
            },
            removeListener(listener) {
              listeners.delete(listener);
              if(!listeners.size&&registered&&originalRemove){originalRemove(receive);registered=false;}
            },
            hasListener(listener){return listeners.has(listener);},
            hasListeners(){return listeners.size>0;}
          };
          Object.defineProperty(root,'__souloAddInstallationListener',{value:methods.addListener});
          const replace=(target,key,value)=>{
            try{Object.defineProperty(target,key,{configurable:true,writable:true,value});}catch(_) {
              try{target[key]=value;}catch(_){}
            }
            return target[key]===value;
          };
          const events=new Set([source,root.browser?.runtime?.onInstalled]);
          for(const installation of events) {
            if(!installation)continue;
            // Shadow native event methods, retaining the real add/remove pair
            // above. Minified aliases of chrome/browser use the same wrapper.
            for(const [key,value] of Object.entries(methods))replace(installation,key,value);
          }
          // Prefer a stable facade even if a native namespace getter creates
          // another event wrapper on the next property access.
          for(const runtime of new Set([chrome.runtime,root.browser?.runtime])) {
            if(runtime)replace(runtime,'onInstalled',methods);
          }
        }
      }

      const nativeEvent = (permission, name) => {
        const listeners = new Set();
        let connection;
        const connect = () => {
          if (connection || !listeners.size || !declaredPermissions.includes(permission)) return;
          try {
            const port = chrome.runtime.connectNative(host + '.' + permission);
            connection = port;
            port.onMessage.addListener(message => {
              if (message?.event !== name || !Array.isArray(message.args)) return;
              for (const listener of [...listeners]) {
                try { listener(...message.args); } catch (_) {}
              }
            });
            port.onDisconnect.addListener(() => {
              if (connection === port) connection = undefined;
            });
          } catch (_) {}
        };
        return {
          addListener(listener) { if (typeof listener === 'function') { listeners.add(listener); connect(); } },
          removeListener(listener) {
            listeners.delete(listener);
            if (!listeners.size && connection) {
              const port = connection;
              connection = undefined;
              port.disconnect();
            }
          },
          hasListener(listener) { return listeners.has(listener); },
          hasListeners() { return listeners.size > 0; }
        };
      };
      if (declaredPermissions.includes('history')) {
        const history = chrome.history || {};
        setIfMissing(history, 'onVisited', nativeEvent('history', 'onVisited'));
        setIfMissing(chrome, 'history', history);
        if (root.browser && root.browser !== chrome) {
          const browserHistory = root.browser.history || {};
          setIfMissing(browserHistory, 'onVisited', history.onVisited);
          setIfMissing(root.browser, 'history', browserHistory);
        }
      }
      const notifications = chrome.notifications || {};
      setIfMissing(notifications, 'TemplateType', Object.freeze({
        BASIC:'basic', IMAGE:'image', LIST:'list', PROGRESS:'progress'
      }));
      setIfMissing(notifications, 'onClicked', nativeEvent('notifications', 'onClicked'));
      setIfMissing(notifications, 'onButtonClicked', event());
      setIfMissing(notifications, 'onClosed', event());
      setIfMissing(notifications, 'onPermissionLevelChanged', event());
      if (typeof notifications.create !== 'function') {
        setIfMissing(notifications, 'create', function(id, options, callback) {
            if (typeof id === 'object') { callback = options; options = id; id = ''; }
            return native({ souloCompatibility: 1, api: 'notifications', operation: 'create',
              id: id || '', options: options || {} }, callback, value => value && value.id || id || 'soulo');
          });
      }
      if (typeof notifications.update !== 'function') {
        setIfMissing(notifications, 'update', function(id, options, callback) {
            return native({ souloCompatibility: 1, api: 'notifications', operation: 'update',
              id, options: options || {} }, callback, value => !!(value && value.success));
          });
      }
      if (typeof notifications.clear !== 'function') {
        setIfMissing(notifications, 'clear', function(id, callback) {
            return native({ souloCompatibility: 1, api: 'notifications', operation: 'clear', id },
              callback, value => !!(value && value.success));
          });
      }
      if (typeof notifications.getAll !== 'function') {
        setIfMissing(notifications, 'getAll', function(callback) {
            return native({ souloCompatibility: 1, api: 'notifications', operation: 'getAll' },
              callback, value => value && value.notifications || {});
          });
      }
      if (typeof notifications.getPermissionLevel !== 'function') {
        setIfMissing(notifications, 'getPermissionLevel', function(callback) {
            return native({ souloCompatibility: 1, api: 'notifications', operation: 'permission' },
              callback, value => value && value.level || 'denied');
          });
      }
      setIfMissing(chrome, 'notifications', notifications);
      if (root.browser && root.browser !== chrome) {
        const browserNotifications = root.browser.notifications || {};
        for (const key of Object.keys(notifications)) {
          setIfMissing(browserNotifications, key, notifications[key]);
        }
        setIfMissing(root.browser, 'notifications', browserNotifications);
      }

      // Chrome's legacy extension.getViews API has no iOS equivalent. Returning
      // an empty list preserves the common "focus existing, otherwise tabs.create"
      // flow used by options, history and dashboard buttons.
      const extension = chrome.extension || {};
      setIfMissing(extension, 'getViews', function() { return []; });
      setIfMissing(extension, 'getBackgroundPage', function() { return null; });
      setIfMissing(chrome, 'extension', extension);
      if (root.browser && root.browser !== chrome) setIfMissing(root.browser, 'extension', extension);

      let offscreenOpen = false;
      const offscreen = chrome.offscreen || {};
      const usesOffscreenCompatibility = typeof offscreen.createDocument !== 'function';
      setIfMissing(offscreen, 'Reason', Object.fromEntries(['AUDIO_PLAYBACK','CLIPBOARD','DOM_PARSER',
        'LOCAL_STORAGE','BLOBS','IFRAME_SCRIPTING','DOM_SCRAPING','WORKERS','MATCH_MEDIA','TESTING']
        .map(value => [value, value])));
      if (typeof offscreen.createDocument !== 'function') setIfMissing(offscreen, 'createDocument', function(options) {
        return native({souloCompatibility:1, api:'offscreen', operation:'create', options}, undefined,
          () => { offscreenOpen = true; });
      });
      if (typeof offscreen.closeDocument !== 'function') setIfMissing(offscreen, 'closeDocument', function() {
        return native({souloCompatibility:1, api:'offscreen', operation:'close'}, undefined,
          () => { offscreenOpen = false; });
      });
      if (typeof offscreen.hasDocument !== 'function') {
        setIfMissing(offscreen, 'hasDocument', function() {
          return native({souloCompatibility:1, api:'offscreen', operation:'has'}, undefined,
            value => (offscreenOpen = !!value?.open));
        });
      }
      setIfMissing(chrome, 'offscreen', offscreen);
      if (root.browser && root.browser !== chrome) setIfMissing(root.browser, 'offscreen', offscreen);
      if (usesOffscreenCompatibility && !root.__souloOffscreenBinary) {
        const codec = \#(WebExtensionStructuredMessageCodec.javaScript);
        Object.defineProperty(root,'__souloOffscreenBinary',{value:async function(message) {
          const packet=await codec.encode(message);
          const response=await native({souloCompatibility:1,api:'offscreen',operation:'structuredMessage',packet});
          return codec.decode(response);
        }});
      }
      setIfMissing(chrome.runtime, 'getContexts', function(filter, callback) {
        return native({souloCompatibility:1, api:'offscreen', operation:'contexts', filter:filter || {}}, callback,
          value => value?.contexts || []);
      });
      if (root.browser && root.browser !== chrome) {
        setIfMissing(root.browser.runtime, 'getContexts', chrome.runtime.getContexts);
      }

      // Tomato Clock's MV3 worker cannot currently be kept alive by WebKit on
      // iOS. Keep its public message/storage contract intact in extension
      // pages so the original panel, options and persistence continue to work.
      // The command check deliberately limits this adapter to Tomato Clock.
      const usesTomatoTimerContract = !!(manifest.commands && manifest.commands['start-tomato']
        && manifest.commands['start-short-break'] && manifest.commands['start-long-break']);
      const localStorageArea = chrome.storage && chrome.storage.local;
      const storageCall = (method, value) => new Promise((resolve, reject) => {
        if (!localStorageArea || typeof localStorageArea[method] !== 'function') {
          reject(new Error('Local extension storage is unavailable.'));
          return;
        }
        let settled = false;
        const done = result => { if (!settled) { settled = true; resolve(result); } };
        try {
          const result = localStorageArea[method](value, done);
          if (result && typeof result.then === 'function') result.then(done, reject);
        } catch (error) { reject(error); }
      });
      const idleTimerState = () => ({ status: 'idle', type: null,
        scheduledTime: null, totalTime: null });
      const getTomatoTimerState = async () => {
        const values = await storageCall('get', 'timer');
        const state = values && values.timer;
        if (!state || state.status === 'idle') return idleTimerState();
        if (state.status === 'running' && Number(state.scheduledTime) <= Date.now()) {
          await storageCall('remove', 'timer');
          return idleTimerState();
        }
        return state;
      };
      const setTomatoTimerState = async state => {
        await storageCall('set', { timer: state });
        return state;
      };
      const handleTomatoTimerMessage = async message => {
        const action = String(message && message.action || '');
        if (action === 'getTimerState') return getTomatoTimerState();
        if (action === 'resetTimer') {
          await storageCall('remove', 'timer');
          return idleTimerState();
        }
        if (action === 'setTimer') {
          const type = message && message.data && message.data.type;
          const settingsValues = await storageCall('get', 'settings');
          const settings = settingsValues && settingsValues.settings || {};
          const minutes = type === 'shortBreak' ? Number(settings.minutesInShortBreak || 5)
            : type === 'longBreak' ? Number(settings.minutesInLongBreak || 15)
            : Number(settings.minutesInTomato || 25);
          const totalTime = Math.max(1, minutes) * 60 * 1000;
          return setTomatoTimerState({ status: 'running', type: type || 'tomato',
            scheduledTime: Date.now() + totalTime, totalTime });
        }
        if (action === 'pauseTimer') {
          const state = await getTomatoTimerState();
          if (state.status !== 'running') return state;
          return setTomatoTimerState({ status: 'paused', type: state.type,
            remainingTime: Math.max(0, state.scheduledTime - Date.now()), totalTime: state.totalTime });
        }
        if (action === 'resumeTimer') {
          const state = await getTomatoTimerState();
          if (state.status !== 'paused') return state;
          return setTomatoTimerState({ status: 'running', type: state.type,
            scheduledTime: Date.now() + state.remainingTime, totalTime: state.totalTime });
        }
        return undefined;
      };

      const originalSendMessage = typeof chrome.runtime.sendMessage === 'function'
        ? chrome.runtime.sendMessage.bind(chrome.runtime) : null;
      const compatibleSendMessage = function(...args) {
        const firstMessageIndex = typeof args[0] === 'string' ? 1 : 0;
        const message = args[firstMessageIndex];
        const action = String(message && message.action || '').toLowerCase();
        const source = message && message.data && message.data.src;
        const callback = typeof args[args.length - 1] === 'function'
          ? args[args.length - 1] : undefined;
        if (usesTomatoTimerContract && ['settimer', 'resettimer', 'gettimerstate',
          'pausetimer', 'resumetimer'].includes(action)) {
          const result = handleTomatoTimerMessage(message);
          if (callback) {
            result.then(callback, () => callback(undefined));
            return undefined;
          }
          return result;
        }
        if (offscreenOpen && action.includes('offscreen') && (source || action.includes('stop'))) {
          return native({ souloCompatibility: 1, api: 'audio',
            operation: action.includes('stop') ? 'stop' : 'play', source: source || '' }, callback);
        }
        return originalSendMessage ? originalSendMessage(...args) : Promise.resolve();
      };
      try { chrome.runtime.sendMessage = compatibleSendMessage; } catch (_) {}
    })();
    """#
    }
}

private enum SafeZIPExtractor {
    private struct Entry {
        let path: String
        let flags: UInt16
        let compressionMethod: UInt16
        let crc: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private static let maximumEntryCount = 20_000
    private static let maximumEntrySize = 256 * 1_024 * 1_024
    private static let maximumExpandedSize = 768 * 1_024 * 1_024

    static func rootManifest(in archive: Data) throws -> Data? {
        guard archive.littleEndianUInt32(at: 0) == 0x04034B50 else { return nil }
        let manifests = try centralDirectoryEntries(in: archive).filter {
            $0.path == "manifest.json" || $0.path == "./manifest.json"
        }
        let maximumManifestSize = 1_024 * 1_024
        guard manifests.count == 1, let manifest = manifests.first,
              (1...maximumManifestSize).contains(manifest.uncompressedSize),
              manifest.compressedSize <= 2 * maximumManifestSize else { return nil }
        // Read just the manifest. Other entries are validated during install.
        return try payload(for: manifest, in: archive)
    }

    static func extract(_ archive: Data, to destination: URL) throws {
        let entries = try centralDirectoryEntries(in: archive)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        // Device container URLs can spell the same directory through /var and
        // /private/var. Compare canonical paths on both sides of the boundary.
        let canonicalDestination = destination.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = canonicalDestination.path + "/"

        for entry in entries {
            guard !entry.path.isEmpty, !entry.path.hasPrefix("/"), !entry.path.contains("\0") else {
                throw BrowserExtensionError.invalidExtension
            }
            let outputURL = canonicalDestination
                .appendingPathComponent(entry.path)
                .resolvingSymlinksInPath()
                .standardizedFileURL
            guard outputURL.path.hasPrefix(rootPath) else {
                BrowserStartupTrace.mark("extension_archive_path_rejected", detail: "rootTrailingSlash=\(destination.standardizedFileURL.path.hasSuffix("/")) entry=\(entry.path)")
                throw BrowserExtensionError.invalidExtension
            }
            if entry.path.hasSuffix("/") {
                try fileManager.createDirectory(at: outputURL, withIntermediateDirectories: true)
                continue
            }
            try fileManager.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let payload = try payload(for: entry, in: archive)
            try payload.write(to: outputURL, options: .atomic)
        }
    }

    private static func centralDirectoryEntries(in data: Data) throws -> [Entry] {
        let eocdSignature: UInt32 = 0x06054B50
        let minimumEOCDSize = 22
        guard data.count >= minimumEOCDSize else { throw BrowserExtensionError.invalidExtension }
        let searchStart = max(0, data.count - minimumEOCDSize - 65_535)
        var eocdOffset: Int?
        var cursor = data.count - minimumEOCDSize
        while cursor >= searchStart {
            if data.littleEndianUInt32(at: cursor) == eocdSignature {
                eocdOffset = cursor
                break
            }
            cursor -= 1
        }
        guard let eocdOffset,
              data.littleEndianUInt16(at: eocdOffset + 4) == 0,
              data.littleEndianUInt16(at: eocdOffset + 6) == 0,
              let entryCountValue = data.littleEndianUInt16(at: eocdOffset + 10),
              let directorySizeValue = data.littleEndianUInt32(at: eocdOffset + 12),
              let directoryOffsetValue = data.littleEndianUInt32(at: eocdOffset + 16)
        else { throw BrowserExtensionError.invalidExtension }

        let entryCount = Int(entryCountValue)
        let directorySize = Int(directorySizeValue)
        let directoryOffset = Int(directoryOffsetValue)
        guard entryCount <= maximumEntryCount,
              directoryOffset >= 0,
              directorySize >= 0,
              directoryOffset + directorySize <= data.count else {
            throw BrowserExtensionError.invalidExtension
        }

        var entries: [Entry] = []
        entries.reserveCapacity(entryCount)
        var totalExpandedSize = 0
        var offset = directoryOffset
        for _ in 0..<entryCount {
            guard data.littleEndianUInt32(at: offset) == 0x02014B50,
                  let flags = data.littleEndianUInt16(at: offset + 8),
                  let method = data.littleEndianUInt16(at: offset + 10),
                  let crc = data.littleEndianUInt32(at: offset + 16),
                  let compressedValue = data.littleEndianUInt32(at: offset + 20),
                  let uncompressedValue = data.littleEndianUInt32(at: offset + 24),
                  let nameLengthValue = data.littleEndianUInt16(at: offset + 28),
                  let extraLengthValue = data.littleEndianUInt16(at: offset + 30),
                  let commentLengthValue = data.littleEndianUInt16(at: offset + 32),
                  let localOffsetValue = data.littleEndianUInt32(at: offset + 42)
            else { throw BrowserExtensionError.invalidExtension }
            guard flags & 0x0001 == 0 else { throw BrowserExtensionError.invalidExtension }

            let compressedSize = Int(compressedValue)
            let uncompressedSize = Int(uncompressedValue)
            let nameLength = Int(nameLengthValue)
            let extraLength = Int(extraLengthValue)
            let commentLength = Int(commentLengthValue)
            let nextOffset = offset + 46 + nameLength + extraLength + commentLength
            guard nameLength > 0, nextOffset <= data.count,
                  compressedSize <= maximumEntrySize,
                  uncompressedSize <= maximumEntrySize else {
                throw BrowserExtensionError.invalidExtension
            }
            let nameData = data.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            guard let path = String(data: nameData, encoding: .utf8)
                    ?? String(data: nameData, encoding: .isoLatin1) else {
                throw BrowserExtensionError.invalidExtension
            }
            totalExpandedSize += uncompressedSize
            guard totalExpandedSize <= maximumExpandedSize else {
                throw BrowserExtensionError.invalidExtension
            }
            entries.append(Entry(
                path: path.replacingOccurrences(of: "\\", with: "/"),
                flags: flags,
                compressionMethod: method,
                crc: crc,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: Int(localOffsetValue)
            ))
            offset = nextOffset
        }
        return entries
    }

    private static func payload(for entry: Entry, in data: Data) throws -> Data {
        let offset = entry.localHeaderOffset
        guard data.littleEndianUInt32(at: offset) == 0x04034B50,
              let nameLength = data.littleEndianUInt16(at: offset + 26),
              let extraLength = data.littleEndianUInt16(at: offset + 28) else {
            throw BrowserExtensionError.invalidExtension
        }
        let payloadOffset = offset + 30 + Int(nameLength) + Int(extraLength)
        guard payloadOffset >= 0,
              entry.compressedSize >= 0,
              payloadOffset + entry.compressedSize <= data.count else {
            throw BrowserExtensionError.invalidExtension
        }
        let compressed = data.subdata(in: payloadOffset..<(payloadOffset + entry.compressedSize))
        let result: Data
        switch entry.compressionMethod {
        case 0:
            guard compressed.count == entry.uncompressedSize else {
                throw BrowserExtensionError.invalidExtension
            }
            result = compressed
        case 8:
            result = try inflateRaw(compressed, expectedSize: entry.uncompressedSize)
        default:
            throw BrowserExtensionError.invalidExtension
        }
        let calculatedCRC = result.withUnsafeBytes { bytes in
            crc32(0, bytes.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count))
        }
        guard UInt32(calculatedCRC) == entry.crc else {
            throw BrowserExtensionError.invalidExtension
        }
        return result
    }

    private static func inflateRaw(_ compressed: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0 else { throw BrowserExtensionError.invalidExtension }
        if expectedSize == 0 { return Data() }
        var output = Data(count: expectedSize)
        var stream = z_stream()
        let status: Int32 = compressed.withUnsafeBytes { inputBytes in
            output.withUnsafeMutableBytes { outputBytes in
                stream.next_in = UnsafeMutablePointer(
                    mutating: inputBytes.bindMemory(to: Bytef.self).baseAddress
                )
                stream.avail_in = uInt(inputBytes.count)
                stream.next_out = outputBytes.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(outputBytes.count)
                guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                    return Z_STREAM_ERROR
                }
                defer { inflateEnd(&stream) }
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END,
              stream.total_out == expectedSize,
              stream.avail_in == 0 else {
            throw BrowserExtensionError.invalidExtension
        }
        return output
    }
}

private extension Data {
    func littleEndianUInt16(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func littleEndianUInt32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        return UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}

/// Routes only to the extension's own documents, bound to native sender IDs.
/// Preserve a padding-ratio video box when an injected extension frame
/// replaces a zero-height overflowing wrapper. WebKit masks frame URLs even
/// from the owning content world; this changes geometry only, never access.
private enum ExtensionMediaLayoutScript {
    static let javaScript = #"""
    (()=>{
      const api=globalThis.chrome||globalThis.browser;
      if(typeof document==='undefined'||!/^https?:$/.test(location.protocol)||!api?.runtime?.getURL||globalThis.__souloExtensionMediaLayout)return;
      let own;try{own=new URL(api.runtime.getURL(''));}catch(_){return;}
      if(own.protocol!=='webkit-extension:')return;
      Object.defineProperty(globalThis,'__souloExtensionMediaLayout',{value:true});
      const records=new Map(),videos=new Set(),frames=new Map();let scheduled=false;
      const owns=f=>{try{const u=new URL(f.getAttribute('src')||f.src,location.href);return u.protocol===own.protocol&&u.host===own.host||u.protocol==='webkit-masked-url:'&&u.host==='hidden';}catch(_){return false;}};
      function capture(v){
        const r=v.getBoundingClientRect();if(r.width<100||r.height<80)return;
        for(let e=v.parentElement,n=0;e&&e!==document.body&&n<8;e=e.parentElement,n++){
          const parent=e.parentElement;if(!parent)break;
          const z=e.getBoundingClientRect(),p=parent.getBoundingClientRect(),s=getComputedStyle(parent);
          const padding=(parseFloat(s.paddingTop)||0)+(parseFloat(s.paddingBottom)||0);
          // A visible, absolutely positioned video can overflow a zero-height
          // wrapper inside a padding-ratio box. Replacing that wrapper loses the
          // video's bounds even though the surrounding player still reserves them.
          if(z.height<=1&&Math.abs(p.width-r.width)<4&&Math.abs(p.height-r.height)<4&&padding>=r.height*.85&&s.position!=='static'){
            records.set(parent,{wrapper:e,video:v});
            if(records.size>32)records.delete(records.keys().next().value);
          }
        }
      }
      function repair(f,parent){
        if(!owns(f)||!parent.isConnected)return;
        const s=getComputedStyle(f),p=getComputedStyle(parent);
        if(s.display==='none'||s.position==='fixed'||document.fullscreenElement?.contains(f))return;
        const height=(parseFloat(p.paddingTop)||0)+(parseFloat(p.paddingBottom)||0),width=parent.clientWidth;
        if(height<80||width<100||p.position==='static')return;
        const previous=frames.get(f),actual=f.getBoundingClientRect();
        if(!previous&&actual.height>=height*.75)return;
        if(!previous){
          if(frames.size>=16)return;
          const observer=new MutationObserver(()=>schedule());
          observer.observe(f,{attributes:true,attributeFilter:['style','class','src']});
          frames.set(f,{parent,observer,before:{},written:{}});resize.observe(parent);
        }
        for(const [key,value] of Object.entries({position:'absolute',top:'0px',left:'0px',width:width+'px',height:height+'px',padding:'0px'})){
          const state=frames.get(f);
          if(!(key in state.before))state.before[key]=[f.style.getPropertyValue(key),f.style.getPropertyPriority(key)];
          state.written[key]=value;
          if(f.style.getPropertyValue(key)!==value||f.style.getPropertyPriority(key)!=='important')f.style.setProperty(key,value,'important');
        }
      }
      function update(){
        scheduled=false;
        for(const [frame,value] of frames){
          if(!frame.isConnected||!owns(frame)){value.observer.disconnect();resize.unobserve(value.parent);frames.delete(frame);for(const [key,old]of Object.entries(value.before))if(frame.style.getPropertyValue(key)===value.written[key]&&frame.style.getPropertyPriority(key)==='important'){if(old[0])frame.style.setProperty(key,...old);else frame.style.removeProperty(key);}continue;}
          repair(frame,value.parent);
        }
        for(const [parent,value] of records){
          if(!parent.isConnected){records.delete(parent);continue;}
          for(const frame of parent.children){
            if(frame.tagName!=='IFRAME'||!owns(frame))continue;
            const w=value.wrapper;
            if(!w.isConnected||w.parentElement===parent&&(w.getBoundingClientRect().height<=1||w.getBoundingClientRect().width<=1))repair(frame,parent);
          }
        }
      }
      function schedule(){if(!scheduled){scheduled=true;requestAnimationFrame(update);}}
      const resize=new ResizeObserver(entries=>{for(const entry of entries)if(entry.target.tagName==='VIDEO')capture(entry.target);schedule();});
      function watch(v){if(videos.has(v)){capture(v);return;}if(videos.size>=32){for(const old of videos)if(!old.isConnected){resize.unobserve(old);videos.delete(old);}}if(videos.size>=32)return;videos.add(v);resize.observe(v);capture(v);}
      function scan(node){if(node.nodeType!==1&&node.nodeType!==9)return;if(node.tagName==='VIDEO')watch(node);for(const v of node.querySelectorAll('video'))watch(v);}
      const mutations=new MutationObserver(entries=>{let changed=false;for(const entry of entries)for(const node of entry.addedNodes){if(node.nodeType!==1)continue;scan(node);if(node.tagName==='IFRAME'||node.querySelector('iframe'))changed=true;}if(changed||frames.size)schedule();});
      mutations.observe(document,{childList:true,subtree:true});
      for(const type of ['loadedmetadata','play'])addEventListener(type,e=>{if(e.target?.tagName==='VIDEO')watch(e.target);},true);
      addEventListener('resize',()=>{for(const v of videos)capture(v);schedule();},{passive:true});
      addEventListener('DOMContentLoaded',()=>scan(document),{once:true});scan(document);
    })();
    """#
}

private enum ExtensionFrameMessagingScript {
    static let documentFilename = "__soulo_webextension_frame_document.js"
    static let backgroundFilename = "__soulo_webextension_frame_background.js"
    static let javaScript = #"""
    (()=>{
      const api=globalThis.chrome||globalThis.browser,runtime=api?.runtime,event=runtime?.onMessage;
      if(!event?.addListener||!runtime.sendMessage||!runtime.getURL||typeof URL!=='function'||globalThis.__souloFrameMessagingCore)return;
      const marker='__soulo_extension_frame_v1';
      const own=new URL(runtime.getURL(''));
      const send=runtime.sendMessage.bind(runtime),add=event.addListener.bind(event);
      const remove=event.removeListener.bind(event),has=event.hasListener.bind(event);
      const listeners=new Map();
      function ownURL(value){try{const u=new URL(value);return u.protocol===own.protocol&&u.host===own.host;}catch(_){return false;}}
      function trusted(sender){return sender?.id===runtime.id&&(sender.url==null||ownURL(sender.url));}
      // WebKit exposes the container on custom-scheme documents, but rejects
      // registering any same-origin worker (only HTTP/HTTPS are accepted).
      // Advertise that actual document capability so packaged libraries can
      // use their Blob fallback. The native extension background stays intact.
      if(typeof document!=='undefined'&&ownURL(location.href)&&own.protocol==='webkit-extension:'&&!globalThis.__souloOffscreenWorkerReceiver){
        try{Object.defineProperty(navigator,'serviceWorker',{configurable:true,value:undefined});}catch(_){}
      }
      function protocol(value){return value&&value[marker]===1;}
      function packet(kind,extra){return {[marker]:1,kind,...extra};}
      function isMediaHint(message,sender){
        return ['mediaSourceChanged','checkObservedMediaAccess','coveredAudio','takeReloadAudio'].includes(message.kind)&&sender?.id===runtime.id&&/^https?:/.test(sender.url||'');
      }
      function request(message){return new Promise((resolve,reject)=>{
        try{send(message,value=>{const error=runtime.lastError;error?reject(new Error(error.message||String(error))):resolve(value);});}
        catch(error){reject(error);}
      });}
      // Real ManagedMediaSource supplies MSE on iPhone. Restrict the alias and
      // required remote-playback setting to extension-owned documents and URLs.
      if(typeof document!=='undefined'&&ownURL(location.href)&&typeof globalThis.MediaSource==='undefined'&&typeof globalThis.ManagedMediaSource==='function'){
        const Managed=globalThis.ManagedMediaSource,urls=new Set();
        const create=URL.createObjectURL.bind(URL),revoke=URL.revokeObjectURL.bind(URL);
        Object.defineProperty(globalThis,'MediaSource',{configurable:true,writable:true,value:Managed});
        URL.createObjectURL=function(value){const url=create(value);if(value instanceof Managed)urls.add(url);return url;};
        URL.revokeObjectURL=function(url){urls.delete(String(url));return revoke(url);};
        function prepare(media,value){
          if(!urls.has(String(value)))return;
          const alternative=Array.from(media.querySelectorAll('source')).some(source=>{
            try{return ['http:','https:'].includes(new URL(source.src).protocol)&&!!source.type&&!!media.canPlayType(source.type);}catch(_){return false;}
          });
          if(!alternative)media.disableRemotePlayback=true;
        }
        const descriptor=Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype,'src');
        if(descriptor?.set&&descriptor.configurable)Object.defineProperty(HTMLMediaElement.prototype,'src',{
          ...descriptor,set(value){prepare(this,value);return Reflect.apply(descriptor.set,this,[value]);}
        });
        const setAttribute=Element.prototype.setAttribute;
        Element.prototype.setAttribute=function(name,value){if(this instanceof HTMLMediaElement&&String(name).toLowerCase()==='src')prepare(this,value);return Reflect.apply(setAttribute,this,[name,value]);};
      }

      const core={ownURL,trusted,protocol,packet,request,send,add,listeners};
      const ownedBlobs=new Set();
      if(typeof document!=='undefined'&&ownURL(location.href)&&typeof Blob==='function'){
        const create=URL.createObjectURL.bind(URL),revoke=URL.revokeObjectURL.bind(URL);
        const size=Object.getOwnPropertyDescriptor(Blob.prototype,'size').get;
        URL.createObjectURL=function(value){const url=create(value);try{Reflect.apply(size,value,[]);ownedBlobs.add(url);}catch(_){}return url;};
        URL.revokeObjectURL=function(url){ownedBlobs.delete(String(url));return revoke(url);};
      }
      function frameNetwork(){
        const nativeFetch=globalThis.fetch?.bind(globalThis),active=new Map();
        const bytesToText=bytes=>{let text='';for(let i=0;i<bytes.length;i+=8192)text+=String.fromCharCode(...bytes.subarray(i,i+8192));return btoa(text);};
        const textToBytes=text=>Uint8Array.from(atob(text),c=>c.charCodeAt(0));
        const same=(a,b)=>a.tabId===b.tabId&&a.frameId===b.frameId&&a.nonce===b.nonce;
        function close(id){const item=active.get(id);if(item){active.delete(id);item.controller.abort();item.reader?.cancel().catch(()=>{});}}
        function closeFrame(frame){for(const[id,item]of active)if(same(item,frame))close(id);}
        async function handle(m,frame){
          if(m.operation==='open'){
            const url=new URL(m.url),method=m.method;
            if(!['http:','https:'].includes(url.protocol)||!['GET','HEAD'].includes(method)||url.username||url.password)throw new Error('Unsupported embedded extension request');
            if(active.size>=24||typeof m.id!=='string'||!/^[a-f0-9-]{36}$/.test(m.id)||active.has(m.id))throw new Error('Invalid embedded extension request identifier');
            const controller=new AbortController(),id=m.id;
            const item={...frame,controller,touched:Date.now(),reader:null,left:null};active.set(id,item);startReaper();
            try{
              if(!await api.permissions.contains({origins:[url.protocol+'//'+url.hostname+'/*']}))throw new Error('Host permission is not granted');
              if(active.get(id)!==item)throw new DOMException('Aborted','AbortError');
              const response=await nativeFetch(url.href,{method,headers:m.headers,credentials:m.credentials,redirect:m.redirect,cache:m.cache,signal:controller.signal});
              if(!active.has(id))throw new DOMException('Aborted','AbortError');
              item.reader=response.body?.getReader();
              if(!item.reader)active.delete(id);
              return {id,status:response.status,statusText:response.statusText,url:response.url,redirected:response.redirected,headers:Array.from(response.headers),done:!item.reader};
            }catch(error){close(id);throw error;}
          }
          const item=active.get(m.id);
          if(!item||!same(item,frame))throw new Error('The embedded extension request is no longer active');
          item.touched=Date.now();
          if(m.operation==='cancel'){close(m.id);return {};}
          if(m.operation!=='read'||item.reading)throw new Error('Invalid embedded extension read');
          item.reading=true;
          try{
            const result=item.left?{value:item.left,done:false}:await item.reader.read();
            if(result.done){active.delete(m.id);return {done:true};}
            const bytes=result.value,part=bytes.subarray(0,96*1024);
            item.left=part.length<bytes.length?bytes.subarray(part.length):null;
            return {done:false,data:bytesToText(part)};
          }catch(error){close(m.id);throw error;}finally{item.reading=false;}
        }
        function installDocument(sendRequest){
          if(core.networkDocumentInstalled||!nativeFetch)return;core.networkDocumentInstalled=true;
          const crossHTTP=value=>{try{const u=new URL(value,location.href);return ['http:','https:'].includes(u.protocol)&&!ownURL(u.href);}catch(_){return false;}};
          async function relay(input,init){
            const requestObject=new Request(input,init),signal=requestObject.signal;
            if(signal.aborted)throw signal.reason||new DOMException('Aborted','AbortError');
            const id=crypto.randomUUID();
            const abort=()=>{if(id)sendRequest({operation:'cancel',id}).catch(()=>{});};
            signal.addEventListener('abort',abort,{once:true});
            try{
              const head=await sendRequest({operation:'open',id,url:requestObject.url,method:requestObject.method,headers:Array.from(requestObject.headers),credentials:requestObject.credentials,redirect:requestObject.redirect,cache:requestObject.cache});
              if(signal.aborted){abort();throw signal.reason||new DOMException('Aborted','AbortError');}
              const detach=()=>signal.removeEventListener('abort',abort);
              const body=head.done?null:new ReadableStream({
                async pull(controller){try{if(signal.aborted)throw signal.reason||new DOMException('Aborted','AbortError');const chunk=await sendRequest({operation:'read',id});if(chunk.done){detach();controller.close();}else controller.enqueue(textToBytes(chunk.data));}catch(error){detach();abort();controller.error(error);}},
                cancel(){detach();abort();}
              },{highWaterMark:0});
              if(head.done)detach();
              const response=new Response(body,{status:head.status,statusText:head.statusText,headers:head.headers});
              Object.defineProperties(response,{url:{value:head.url},redirected:{value:head.redirected}});
              return response;
            }catch(error){signal.removeEventListener('abort',abort);throw error;}
          }
          globalThis.fetch=async function(input,init){
            const method=String(init?.method??(input instanceof Request?input.method:'GET')).toUpperCase();
            const url=input instanceof Request?input.url:String(input);
            try{return await nativeFetch(input,init);}catch(error){
              if(error?.name!=='TypeError'||!['GET','HEAD'].includes(method)||!crossHTTP(url)||init?.signal?.aborted||input?.signal?.aborted)throw error;
              return relay(input,init);
            }
          };
          const NativeXHR=globalThis.XMLHttpRequest;
          if(!NativeXHR)return;
          globalThis.XMLHttpRequest=new Proxy(NativeXHR,{construct(Target,args){
            const native=Reflect.construct(Target,args),hub=new EventTarget(),handlers={},listeners=new Map();
            let proxy,method,url,asynchronous=true,headers=[],started=0,controller,relaying=false,done=false,override=null,timer,epoch=0;
            const emit=(type,event)=>{
              const e=new ProgressEvent(type,{lengthComputable:event?.lengthComputable??false,loaded:event?.loaded??0,total:event?.total??0});
              Object.defineProperties(e,{target:{value:proxy},currentTarget:{value:proxy}});
              if(typeof handlers[type]==='function')try{handlers[type].call(proxy,e);}catch(error){setTimeout(()=>{throw error;});}
              hub.dispatchEvent(e);
            };
            const end=(type)=>{if(done)return;done=true;clearTimeout(timer);override.readyState=4;emit('readystatechange');emit(type);emit('loadend');};
            async function retry(){
              if(relaying||done)return;relaying=true;const requestEpoch=epoch,requestController=new AbortController();controller=requestController;
              const remaining=native.timeout?native.timeout-(Date.now()-started):0;
              if(native.timeout){if(remaining<=0){override={readyState:4,status:0,statusText:'',response:null,responseText:''};end('timeout');return;}timer=setTimeout(()=>{if(epoch===requestEpoch){requestController.abort();end('timeout');}},remaining);}
              override={readyState:1,status:0,statusText:'',response:null,responseText:'',responseURL:'',responseXML:null,headers:new Headers()};
              try{
                const response=await relay(url,{method,headers,credentials:native.withCredentials?'include':'same-origin',signal:requestController.signal});
                if(epoch!==requestEpoch||done){response.body?.cancel();return;}
                Object.assign(override,{readyState:2,status:response.status,statusText:response.statusText,responseURL:response.url,headers:response.headers});emit('readystatechange');
                const chunks=[];let loaded=0;const total=Number(response.headers.get('Content-Length'))||0,reader=response.body?.getReader();
                if(reader)while(!done&&epoch===requestEpoch){const chunk=await reader.read();if(chunk.done||epoch!==requestEpoch)break;chunks.push(chunk.value);loaded+=chunk.value.length;override.readyState=3;emit('readystatechange');emit('progress',{loaded,total,lengthComputable:total>0});}
                if(done||epoch!==requestEpoch)return;
                const blob=new Blob(chunks,{type:response.headers.get('Content-Type')||''}),type=native.responseType;
                if(type==='arraybuffer')override.response=await blob.arrayBuffer();
                else if(type==='blob')override.response=blob;
                else {const text=await blob.text();override.responseText=text;if(type==='json'){try{override.response=JSON.parse(text);}catch(_){override.response=null;}}else if(type==='document'){override.responseXML=new DOMParser().parseFromString(text,'application/xml');override.response=override.responseXML;}else override.response=text;}
                if(epoch===requestEpoch)end('load');
              }catch(error){if(!done&&epoch===requestEpoch)end(requestController.signal.aborted?'abort':'error');}
            }
            for(const type of ['loadstart','readystatechange','progress','load','error','abort','timeout','loadend'])native.addEventListener(type,event=>{
              const fallback=asynchronous&&['GET','HEAD'].includes(method)&&crossHTTP(url);
              if(relaying)return;
              if(fallback&&native.readyState===4&&native.status===0){if(type==='error'){retry();return;}if(type==='readystatechange'||type==='loadend')return;}
              emit(type,event);
            });
            proxy=new Proxy(native,{
              get(target,key){
                if(key==='open')return function(m,u,async=true,...rest){epoch++;controller?.abort();clearTimeout(timer);method=String(m).toUpperCase();url=new URL(String(u),location.href).href;asynchronous=async!==false;headers=[];relaying=false;done=false;override=null;return native.open(m,u,async,...rest);};
                if(key==='send')return function(body){started=Date.now();return native.send(body);};
                if(key==='abort')return function(){if(relaying&&!done){controller.abort();end('abort');}else native.abort();};
                if(key==='setRequestHeader')return function(name,value){native.setRequestHeader(name,value);headers.push([String(name),String(value)]);};
                if(key==='getAllResponseHeaders')return ()=>override?Array.from(override.headers,([k,v])=>k+': '+v+'\r\n').join(''):native.getAllResponseHeaders();
                if(key==='getResponseHeader')return name=>override?override.headers.get(name):native.getResponseHeader(name);
                if(key==='addEventListener')return (type,listener,options)=>{if(!listener)return;let wrapped=listeners.get(listener);if(!wrapped){wrapped=e=>typeof listener==='function'?listener.call(proxy,e):listener.handleEvent(e);listeners.set(listener,wrapped);}hub.addEventListener(type,wrapped,options);};
                if(key==='removeEventListener')return (type,listener,options)=>hub.removeEventListener(type,listeners.get(listener)||listener,options);
                if(typeof key==='string'&&key.startsWith('on'))return handlers[key.slice(2)]??null;
                if(override&&key==='responseText'&&!['','text'].includes(native.responseType))throw new DOMException('The response type is not text','InvalidStateError');
                if(override&&Object.hasOwn(override,key))return override[key];
                const value=Reflect.get(target,key,target);return typeof value==='function'?value.bind(target):value;
              },
              set(target,key,value){if(typeof key==='string'&&key.startsWith('on')){handlers[key.slice(2)]=value;return true;}return Reflect.set(target,key,value,target);}
            });return proxy;
          }});
        }
        function startReaper(){if(core.networkReaper)return;core.networkReaper=setInterval(()=>{for(const[id,item]of active)if(Date.now()-item.touched>120000)close(id);if(!active.size){clearInterval(core.networkReaper);core.networkReaper=null;}},30000);}
        return {handle,closeFrame,installDocument,startReaper};
      }

      core.network=frameNetwork();
      globalThis.__souloFrameMessagingCore=core;
      globalThis.__souloNativeBindingsObjects?.push(event,core);
      // Retain the actual publisher callback identity. Internal routing envelopes
      // never enter publisher handlers, while ordinary messages stay native.
      Object.defineProperties(event,{
        addListener:{configurable:true,writable:true,value:function(listener){
          if(typeof listener!=='function')return add(listener);
          if(listeners.has(listener))return;
          const wrapped=function(message,sender,reply){if(protocol(message)&&(trusted(sender)||isMediaHint(message,sender)))return;core.observeOwnedSender?.(sender);return Reflect.apply(listener,this,[message,sender,reply]);};
          listeners.set(listener,wrapped);return add(wrapped);
        }},
        removeListener:{configurable:true,writable:true,value:function(listener){const wrapped=listeners.get(listener)||listener;listeners.delete(listener);return remove(wrapped);}},
        hasListener:{configurable:true,writable:true,value:function(listener){return has(listeners.get(listener)||listener);}},
        hasListeners:{configurable:true,writable:true,value:function(){return listeners.size>0;}}
      });
      globalThis.__souloInstallExtensionFrameDocument=()=>{
        if(core.documentInstalled||typeof document==='undefined'||!ownURL(location.href))return;
        core.documentInstalled=true;
        const nonce=Array.from(crypto.getRandomValues(new Uint8Array(16)),n=>n.toString(16).padStart(2,'0')).join('');
        let identity,registration;
        function register(){
          if(identity)return Promise.resolve(identity);
          if(registration)return registration;
          registration=request(packet('register',{nonce,parentFrameId:Number(new URLSearchParams(location.search).get('parent_frame_id')??-1)})).then(value=>{identity=value?.nonce===nonce?value:null;return identity;}).catch(()=>null).finally(()=>{registration=null;});
          return registration;
        }
        function dispatch(message,sender){return new Promise((resolve,reject)=>{
          let settled=false,waiting=false;
          const reply=value=>{if(!settled){settled=true;resolve({[marker]:1,nonce,hasValue:value!==undefined,value:value===undefined?null:value});}};
          if(!listeners.size){reject(new Error('Could not establish connection. Receiving end does not exist.'));return;}
          for(const listener of listeners.keys()){
            try{const value=Reflect.apply(listener,undefined,[message,sender,reply]);
              if(value===true)waiting=true;
              else if(value&&typeof value.then==='function'){waiting=true;value.then(reply,error=>{if(!settled){settled=true;reject(error);}});}
            }catch(error){if(!settled){settled=true;reject(error);}}
          }
          if(!waiting&&!settled)reply(undefined);
        });}
        add((message,sender,reply)=>{
          if(!protocol(message)||!trusted(sender))return;
          if(message.kind==='nativeProbe'&&message.nonce===nonce){reply(packet('nativeProbeReply',{nonce}));return;}
          if(message.kind==='backgroundReady'){identity=null;register();return;}
          if(message.nonce===nonce&&identity&&['ownedDocumentQuery','saveOwnedDocument'].includes(message.kind)){
            if(message.kind==='ownedDocumentQuery'){reply({owned:ownedBlobs.has(message.options?.url)});return;}
            if(!ownedBlobs.has(message.options?.url)){reply({error:'The document no longer owns this Blob'});return;}
            const options=message.options;
            try{
              runtime.sendNativeMessage('com.dkluge.Soulo.WebExtensionCompatibility',
                {souloCompatibility:1,api:'documentDownload',operation:'observe',options},result=>{
                  const error=runtime.lastError;reply(error?{error:error.message}:result);
                });
              const link=document.createElement('a');link.href=options.url;link.download=options.filename||'download';
              document.body.appendChild(link);link.click();link.remove();
            }catch(error){reply({error:String(error?.message??error)});}
            return true;
          }
          if(message.kind==='mediaSourceDelivery'&&message.nonce===nonce&&identity&&message.tabId===identity.tabId&&message.frameId===identity.frameId){
            if(typeof core.applyMediaSource!=='function'){reply({handled:false});return;}
            Promise.resolve(core.applyMediaSource(message)).then(reply,error=>reply({handled:false,error:String(error?.message??error)}));return true;
          }
          if(message.kind!=='deliver'||message.nonce!==nonce)return;
          // A publisher can send its first ready message before our registration
          // reply returns. Keep the original message until that handshake settles.
          (async()=>{
            const current=await register();
            if(!current||message.tabId!==current.tabId||message.frameId!==current.frameId)throw new Error('Extension frame is unavailable');
            return await dispatch(message.message,sender);
          })().then(reply,error=>reply(packet('error',{nonce,error:String(error?.message??error)})));
          return true;
        });
        core.network.installDocument(async values=>{await register();if(!identity)throw new Error('Extension frame is unavailable');const result=await request(packet('network',{nonce,...values}));if(result?.error)throw new Error(result.error);return result;});
        register();
        addEventListener('pageshow',()=>register());
        addEventListener('pagehide',()=>{identity=null;try{send(packet('unregister',{nonce}),()=>{void runtime.lastError;});}catch(_){}});
      };
      globalThis.__souloInstallExtensionFrameBackground=()=>{
        if(core.backgroundInstalled||!api.tabs?.sendMessage)return;
        core.backgroundInstalled=true;
        const tabs=api.tabs,native=tabs.sendMessage.bind(tabs),frames=new Map(),pendingFrames=new Map();
        core.saveOwnedDocument=async options=>{
          if(typeof options?.url!=='string'||!options.url.startsWith('blob:'+runtime.getURL('')))throw new Error('Not an owned extension document');
          for(const frame of frames.values()){
            const owner=await request(packet('ownedDocumentQuery',{nonce:frame.nonce,options}));
            if(owner?.owned){
              const result=await request(packet('saveOwnedDocument',{nonce:frame.nonce,options}));
              if(result?.error)throw new Error(result.error);
              return result;
            }
          }
          throw new Error('The originating extension document is no longer available');
        };
        const key=(tabId,frameId)=>tabId+':'+frameId;
        function settleFrame(id){
          const pending=pendingFrames.get(id);if(!pending)return;
          pendingFrames.delete(id);clearTimeout(pending.timer);pending.resolve(frames.get(id)||null);
        }
        core.observeOwnedSender=sender=>{
          const tabId=sender?.tab?.id,frameId=sender?.frameId;
          if(!trusted(sender)||!ownURL(sender.url)||!Number.isSafeInteger(tabId)||tabId<1||!Number.isSafeInteger(frameId)||frameId<0)return;
          const id=key(tabId,frameId);if(frames.has(id)||pendingFrames.has(id)||pendingFrames.size>=128)return;
          let resolve;const promise=new Promise(done=>{resolve=done;});
          const pending={tabId,frameId,documentId:sender.documentId,promise,resolve,timer:setTimeout(()=>settleFrame(id),1000)};
          pendingFrames.set(id,pending);
        };
        function nativeRequest(tabId,message,options){return new Promise((resolve,reject)=>{
          try{native(tabId,message,options,value=>{const error=runtime.lastError;error?reject(new Error(error.message||String(error))):resolve(value);});}
          catch(error){reject(error);}
        });}
        add((message,sender,reply)=>{
          if(protocol(message)&&message.kind==='checkObservedMediaAccess'&&isMediaHint(message,sender)){
            (async()=>{
              if(!sender.tab||typeof message.url!=='string'||message.url.length>8192)return false;
              const url=new URL(message.url),page=new URL(sender.url);
              if(!['http:','https:'].includes(url.protocol)||url.username||url.password)return false;
              return await api.permissions.contains({origins:[url.protocol+'//'+url.hostname+'/*',page.protocol+'//'+page.hostname+'/*']});
            })().then(reply,()=>reply(false));return true;
          }
          if(protocol(message)&&message.kind==='mediaSourceChanged'&&sender?.id===runtime.id&&/^https?:/.test(sender.url||'')){
            const tabId=sender.tab?.id,parentId=sender.frameId;
            const targets=Array.from(frames.values()).filter(frame=>frame.tabId===tabId&&frame.parentFrameId===parentId);
            if(targets.length!==1||typeof message.url!=='string'||message.url.length>8192){reply({handled:false});return;}
            (async()=>{
              const url=new URL(message.url),page=new URL(sender.url);
              if(!['http:','https:'].includes(url.protocol)||url.username||url.password)return {handled:false};
              if(!await api.permissions.contains({origins:[url.protocol+'//'+url.hostname+'/*',page.protocol+'//'+page.hostname+'/*']}))return {handled:false};
              const target=targets[0];return await request(packet('mediaSourceDelivery',{...target,url:url.href,play:message.play===true}));
            })().then(reply,error=>reply({handled:false,error:String(error?.message??error)}));return true;
          }
          if(!protocol(message)||!trusted(sender)||!ownURL(sender.url))return;
          const tabId=sender.tab?.id,frameId=sender.frameId;
          if(!Number.isSafeInteger(tabId)||tabId<1||!Number.isSafeInteger(frameId)||frameId<0)return;
          const id=key(tabId,frameId);
          if(message.kind==='saveDocument'){
            if(!frames.has(id))return;
            core.saveOwnedDocument(message.options).then(reply,error=>reply({error:String(error?.message??error)}));return true;
          }
          if(message.kind==='network'){
            const frame=frames.get(id);if(!frame||frame.nonce!==message.nonce)return;
            core.network.handle(message,frame).then(reply,error=>reply({error:String(error?.message??error)}));return true;
          }
          if(message.kind==='unregister'){const frame=frames.get(id);if(frame?.nonce===message.nonce){core.network.closeFrame(frame);frames.delete(id);settleFrame(id);}return;}
          if(message.kind!=='register'||typeof message.nonce!=='string'||!/^[a-f0-9]{32}$/.test(message.nonce))return;
          let frame=frames.get(id);
          if(!frame||frame.nonce!==message.nonce){
            if(frame)core.network.closeFrame(frame);
            frame={tabId,frameId,nonce:message.nonce,documentId:sender.documentId,parentFrameId:Number.isSafeInteger(message.parentFrameId)?message.parentFrameId:-1};frames.set(id,frame);
            // Probe only our own control listener. A future WebKit implementation
            // that delivers natively must never execute the publisher message twice.
            frame.nativeReady=Promise.race([nativeRequest(tabId,packet('nativeProbe',{nonce:frame.nonce}),{frameId})
              .then(value=>value?.kind==='nativeProbeReply'&&value.nonce===frame.nonce,()=>false),new Promise(resolve=>setTimeout(()=>resolve(false),1000))]);
          }
          reply({tabId,frameId,nonce:frame.nonce});
          settleFrame(id);
        });
        Object.defineProperty(tabs,'sendMessage',{configurable:true,writable:true,value:function(tabId,message,options,callback){
          const args=Array.from(arguments);
          if(typeof options==='function'){callback=options;options=undefined;}
          if(options&&typeof options!=='object')return native(...args);
          const frame=Number.isSafeInteger(options?.frameId)?frames.get(key(tabId,options.frameId)):
            typeof options?.documentId==='string'?Array.from(frames.values()).find(f=>f.tabId===tabId&&f.documentId===options.documentId):null;
          if(!frame){
            const pending=Number.isSafeInteger(options?.frameId)?pendingFrames.get(key(tabId,options.frameId)):
              typeof options?.documentId==='string'?Array.from(pendingFrames.values()).find(f=>f.tabId===tabId&&f.documentId===options.documentId):null;
            if(!pending)return native(...args);
            if(typeof callback==='function'){pending.promise.then(()=>tabs.sendMessage(...args));return;}
            return pending.promise.then(()=>tabs.sendMessage(...args));
          }
          if(options?.documentId&&frame.documentId!==options.documentId)return native(...args);
          const route=async()=>{
            const supported=await frame.nativeReady;
            if(supported)return {native:true};
            return {message:packet('deliver',{nonce:frame.nonce,tabId:frame.tabId,frameId:frame.frameId,message})};
          };
          const unpack=value=>value?.[marker]===1&&value.nonce===frame.nonce&&value.hasValue?value.value:undefined;
          const promiseReply=value=>{
            if(value?.[marker]===1&&value.nonce===frame.nonce&&value.kind==='error')throw new Error(value.error||'The extension message receiver failed');
            return unpack(value);
          };
          if(typeof callback==='function'){
            route().then(path=>{
              if(path.native)return native(...args);
              // Keep the callback inside WebKit's real lastError scope.
              send(path.message,value=>callback(unpack(value)));
            });return;
          }
          return route().then(path=>path.native?native(...args):request(path.message).then(promiseReply));
        }});
        tabs.onRemoved?.addListener(tabId=>{for(const [id,frame]of frames)if(frame.tabId===tabId){core.network.closeFrame(frame);frames.delete(id);}for(const [id,pending]of pendingFrames)if(pending.tabId===tabId)settleFrame(id);});

        try{send(packet('backgroundReady',{}),()=>{void runtime.lastError;});}catch(_){}
      };
      if(globalThis.__souloFrameDocumentRequested)globalThis.__souloInstallExtensionFrameDocument();
    })();
    """#
}

/// Supplies one-time extension messages on WebKit releases that only route
/// runtime.sendMessage to the caller's own extension.
@MainActor
@available(iOS 18.4, *)
private final class WebExtensionExternalMessaging {
    static let portIdentifier = WebExtensionCompatibilityHost.applicationIdentifier + ".externalMessaging"

    private struct Receiver {
        let context: WKWebExtensionContext
        let port: WKWebExtension.MessagePort
    }

    private struct Request {
        let source: WKWebExtensionContext
        let destination: WKWebExtensionContext
        let reply: (Any?, Error?) -> Void
        let timeout: Task<Void, Never>
        var receivers: Set<ObjectIdentifier> = []
    }

    private var receivers: [ObjectIdentifier: Receiver] = [:]
    private var requests: [UUID: Request] = [:]
    private var storeIDs: [ObjectIdentifier: String] = [:]

    func setStoreIdentifier(_ identifier: String?, for context: WKWebExtensionContext) {
        storeIDs[ObjectIdentifier(context)] = identifier
    }

    func connect(_ port: WKWebExtension.MessagePort, context: WKWebExtensionContext,
                 completion: @escaping (Error?) -> Void) {
        guard available(context), receivers.values.filter({ $0.context === context }).count < 32 else {
            completion(Self.unavailable); return
        }
        let key = ObjectIdentifier(port)
        receivers[key] = Receiver(context: context, port: port)
        port.disconnectHandler = { [weak self] _ in self?.disconnect(key) }
        port.messageHandler = { [weak self] message, _ in
            guard let self, let packet = message as? [String: Any],
                  let id = (packet["id"] as? String).flatMap(UUID.init(uuidString:)),
                  let request = requests[id], request.receivers.contains(key) else { return }
            guard available(request.source), available(request.destination), allows(request.source, to: request.destination) else {
                finish(id, error: Self.unavailable); return
            }
            if let error = packet["error"] as? String {
                finish(id, error: Self.failure(String(error.prefix(1_024))))
            } else if packet["ignored"] as? Bool == true {
                receiverEnded(key, for: id)
            } else if Self.isBoundedJSON(packet) {
                finish(id, value: packet["value"])
            } else {
                finish(id, error: Self.failure("Invalid extension message response."))
            }
        }
        completion(nil)
    }

    func send(_ packet: [String: Any], from source: WKWebExtensionContext,
              reply: @escaping (Any?, Error?) -> Void) {
        guard available(source), let controller = source.webExtensionController,
              let target = packet["target"] as? String, target.utf8.count <= 256,
              let destination = resolve(target, in: controller), destination !== source,
              available(destination), allows(source, to: destination) else {
            reply(nil, Self.unavailable); return
        }
        guard let message = packet["message"], Self.isBoundedJSON([message]),
              requests.values.filter({ $0.source === source || $0.destination === destination }).count < 32 else {
            reply(nil, Self.failure("Extension message size or queue limit exceeded.")); return
        }

        let id = UUID()
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.finish(id, error: Self.failure("The extension message response timed out."))
        }
        requests[id] = Request(source: source, destination: destination, reply: reply, timeout: timeout)
        Task { [weak self] in
            guard let self else { return }
            if !receivers.values.contains(where: { $0.context === destination }), destination.webExtension.hasBackgroundContent {
                _ = try? await WebExtensionBackgroundStartup.wait { destination.loadBackgroundContent(completionHandler: $0) }
            }
            // The port connection can arrive after WebKit's background-load completion.
            for _ in 0..<15 {
                guard requests[id] != nil, available(source), available(destination), allows(source, to: destination) else {
                    finish(id, error: Self.unavailable); return
                }
                let ports = receivers.filter { $0.value.context === destination && !$0.value.port.isDisconnected }
                if !ports.isEmpty {
                    requests[id]?.receivers = Set(ports.keys)
                    let delivery: [String: Any] = ["id": id.uuidString, "from": identifier(source), "message": message]
                    for (key, receiver) in ports {
                        Task { [weak self] in
                            do { try await receiver.port.sendMessage(delivery) }
                            catch { self?.receiverEnded(key, for: id, error: Self.unavailable) }
                        }
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            finish(id, error: Self.unavailable)
        }
    }

    func remove(_ context: WKWebExtensionContext) {
        storeIDs[ObjectIdentifier(context)] = nil
        for (id, request) in Array(requests) where request.source === context || request.destination === context {
            finish(id, error: Self.unavailable)
        }
        for (key, receiver) in Array(receivers) where receiver.context === context {
            disconnect(key)
            receiver.port.disconnect(throwing: nil)
        }
    }

    private func available(_ context: WKWebExtensionContext) -> Bool {
        context.isLoaded && context.hasPermission(WKWebExtension.Permission(rawValue: "nativeMessaging"))
            && !UserDefaults.standard.bool(forKey: "is_incognito")
    }

    private func allows(_ source: WKWebExtensionContext, to destination: WKWebExtensionContext) -> Bool {
        guard let policy = destination.webExtension.manifest["externally_connectable"] else { return true }
        guard let ids = (policy as? [String: Any])?["ids"] as? [String] else { return false }
        let allowedIDs = [source.uniqueIdentifier, identifier(source)]
        return ids.contains("*") || ids.contains { id in
            allowedIDs.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
        }
    }

    private func resolve(_ target: String, in controller: WKWebExtensionController) -> WKWebExtensionContext? {
        let matches = controller.extensionContexts.filter { context in
            [context.uniqueIdentifier, storeIDs[ObjectIdentifier(context)]].compactMap { $0 }
                .contains { $0.caseInsensitiveCompare(target) == .orderedSame }
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func identifier(_ context: WKWebExtensionContext) -> String {
        guard let storeID = storeIDs[ObjectIdentifier(context)], let controller = context.webExtensionController,
              resolve(storeID, in: controller) === context else { return context.uniqueIdentifier }
        return storeID
    }

    private func disconnect(_ key: ObjectIdentifier) {
        receivers[key] = nil
        for id in Array(requests.keys) { receiverEnded(key, for: id, error: Self.unavailable) }
    }

    private func receiverEnded(_ key: ObjectIdentifier, for id: UUID, error: Error? = nil) {
        guard requests[id]?.receivers.remove(key) != nil else { return }
        if requests[id]?.receivers.isEmpty == true { finish(id, error: error) }
    }

    private func finish(_ id: UUID, value: Any? = nil, error: Error? = nil) {
        guard let request = requests.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.reply(error == nil ? value.map { ["value": $0] } ?? [:] : nil, error)
    }

    private static func isBoundedJSON(_ object: Any) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return data.count <= 1_048_576
    }

    private static var unavailable: Error { failure("Could not establish connection. Receiving end does not exist.") }
    private static func failure(_ message: String) -> Error {
        NSError(domain: "Soulo.WebExtensionExternalMessaging", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private enum WebExtensionExternalMessagingScript {
    static let source = #"""
    ;(() => {
      const api = globalThis.chrome || globalThis.browser, runtime = api?.runtime;
      if (typeof runtime?.getURL !== 'function' || typeof runtime.sendMessage !== 'function' || globalThis.__souloCrossExtensionMessaging) return;
      const extensionURL = new URL(runtime.getURL('/'));
      if (extensionURL.protocol !== 'webkit-extension:') return;
      const ownID = runtime.id || extensionURL.hostname;
      Object.defineProperty(globalThis, '__souloCrossExtensionMessaging', { value: true });
      const host = 'com.dkluge.Soulo.WebExtensionCompatibility';
      const relay = '__souloCrossExtensionRequest';
      const privileged = globalThis.location?.protocol === 'webkit-extension:';
      const nativeSend = runtime.sendMessage.bind(runtime);
      const hostRequest = (target, message, nativeCallback) =>
        ({souloCompatibility: 1, api: 'extensionMessage', target, message, nativeCallback});
      const callHost = (target, message) => new Promise((resolve, reject) => {
        runtime.sendNativeMessage(host, hostRequest(target, message, false), response => {
          const error = runtime.lastError?.message || response?.error;
          if (error) reject(new Error(error));
          else resolve(response?.value);
        });
      });
      const replace = (object, key, value) => {
        try { Object.defineProperty(object, key, { configurable: true, writable: true, value }); }
        catch (_) { try { object[key] = value; } catch (_) {} }
      };
      let relayInstalled = false;
      const installRelay = () => {
        if (!privileged || relayInstalled) return;
        relayInstalled = true;
        runtime.onConnect.addListener(port => {
          // WebKit supplies the internal port's sender. Publisher onMessage
          // listeners continue to receive their own application messages.
          if (port.name !== relay || port.sender?.id?.toLowerCase() !== ownID.toLowerCase() || !port.sender?.tab) return;
          const receive = message => {
            port.onMessage.removeListener(receive);
            callHost(message.target, message.value).then(
              value => port.postMessage(value === undefined ? {} : {value}),
              error => port.postMessage({error: error.message})
            ).catch(() => {});
          };
          port.onMessage.addListener(receive);
        });
      };
      if (privileged) {
        globalThis.__souloInstallCrossExtensionRelay = installRelay;
        const page = runtime.getManifest?.().background?.page;
        if (page && new URL(runtime.getURL(page)).pathname === location.pathname) installRelay();
      }
      const fallback = (target, message) => privileged ? callHost(target, message) : new Promise((resolve, reject) => {
        const port = runtime.connect({name: relay});
        const timeout = setTimeout(() => {
          reject(new Error('The extension message response timed out.'));
          port.disconnect();
        }, 11000);
        port.onDisconnect.addListener(() => {
          clearTimeout(timeout);
          reject(new Error(port.error?.message || runtime.lastError?.message || 'Could not establish connection. Receiving end does not exist.'));
        });
        port.onMessage.addListener(reply => {
          clearTimeout(timeout);
          if (reply?.error) reject(new Error(reply.error));
          else resolve(reply?.value);
          port.disconnect();
        });
        try { port.postMessage({target, value: message}); }
        catch (error) { clearTimeout(timeout); port.disconnect(); reject(error); }
      });
      const targetID = /^(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|[a-z]{32}|[\w.+-]+@[\w.-]+)$/i;
      const isUnsupported = error => /cross-extension messaging is not supported/i.test(String(error?.message ?? error));
      const sendMessage = function(...args) {
        const target = args[0];
        if (args.length < 2 || typeof args[1] === 'function' || typeof target !== 'string' ||
            target.toLowerCase() === ownID.toLowerCase() || !targetID.test(target)) return nativeSend(...args);
        const callback = typeof args.at(-1) === 'function' ? args.pop() : null;
        const options = args[2];
        if (args.length > 3 || (options != null && typeof options !== 'object')) return nativeSend(...(callback ? [...args, callback] : args));
        if (callback && privileged) {
          const relayCallback = () => {
            // The publisher's callback must run while WebKit exposes lastError.
            runtime.sendNativeMessage(host, hostRequest(target, args[1], true), response => callback(response?.value));
          };
          try {
            return nativeSend(...args, value => {
              if (isUnsupported(runtime.lastError)) relayCallback();
              else callback(value);
            });
          } catch (error) {
            if (!isUnsupported(error)) throw error;
            relayCallback();
          }
          return;
        }
        const send = async () => {
          const message = args[1];
          // An explicit content-script destination can use the internal
          // relay directly. Leave the two-argument string/options overload
          // with WebKit unless it explicitly rejects the destination.
          const couldBeOptions = message == null || (typeof message === 'object' &&
            Object.keys(message).every(key => key === 'includeTlsChannelId'));
          if (!privileged && (args.length === 3 || !couldBeOptions)) return fallback(target, message);
          try { return await nativeSend(...args); }
          catch (error) {
            if (!isUnsupported(error)) throw error;
            return fallback(target, message);
          }
        };
        if (!callback) return send();
        send().then(callback, error => {
          const original = Object.getOwnPropertyDescriptor(runtime, 'lastError');
          replace(runtime, 'lastError', {message: error.message});
          try { callback(); }
          finally {
            if (original) Object.defineProperty(runtime, 'lastError', original);
            else delete runtime.lastError;
          }
        });
      };
      const namespaces = new Set([runtime, globalThis.browser?.runtime, globalThis.chrome?.runtime].filter(Boolean));
      // WebKit can recreate isolated-world API objects after the bootstrap.
      const retained = globalThis.__souloNativeBindingsObjects;
      retained?.push(globalThis.chrome, globalThis.browser, ...namespaces);
      for (const namespace of namespaces) replace(namespace, 'sendMessage', sendMessage);
      if (!privileged || typeof runtime.connectNative !== 'function') return;

      const listeners = new Set(), events = new Set([...namespaces].map(value => value.onMessageExternal).filter(Boolean));
      let receiver;
      const connect = () => {
        if (receiver) return;
        const port = runtime.connectNative(host + '.externalMessaging');
        receiver = port;
        port.onDisconnect.addListener(() => { if (receiver === port) receiver = undefined; });
        port.onMessage.addListener(({id, from, message}) => {
          let sent = false, pending = 0, dispatching = true;
          const complete = packet => {
            if (sent) return;
            try { port.postMessage({id, ...packet}); }
            catch (error) { try { port.postMessage({id, error: String(error.message)}); } catch (_) {} }
            sent = true;
          };
          const options = {id: from};
          const ignored = () => { if (!dispatching && pending === 0) complete({ignored: true}); };
          for (const listener of [...listeners]) {
            try {
              const result = listener(message, options, value => complete(value === undefined ? {} : {value}));
              if (result === true) pending++;
              else if (typeof result?.then === 'function') {
                pending++;
                Promise.resolve(result).then(
                  value => complete(value === undefined ? {} : {value}),
                  error => complete({error: String(error?.message || error)})
                ).finally(() => { pending--; ignored(); });
              }
            } catch (error) { complete({error: String(error?.message || error)}); }
          }
          dispatching = false;
          ignored();
        });
      };
      for (const event of events) {
        const add = event.addListener.bind(event), remove = event.removeListener.bind(event);
        replace(event, 'addListener', listener => {
          add(listener);
          listeners.add(listener);
          try { connect(); } catch (_) {}
        });
        replace(event, 'removeListener', listener => {
          remove(listener);
          if (![...events].some(candidate => candidate.hasListener(listener))) listeners.delete(listener);
          if (!listeners.size && receiver) { receiver.disconnect(); receiver = undefined; }
        });
      }
    })();
    """#
}

@MainActor
@available(iOS 18.4, *)
final class WebExtensionCompatibilityHost {
    static let applicationIdentifier = "com.dkluge.Soulo.WebExtensionCompatibility"

    private var audioPlayers: [ObjectIdentifier: AVAudioPlayer] = [:]
    private var offscreenDocuments: [ObjectIdentifier: WebExtensionOffscreenDocument] = [:]
    private let downloads = WebExtensionDownloads()
    private let bookmarks = WebExtensionBookmarks()
    private let identity = WebExtensionIdentity()
    private var identityStoreIdentifiers: [ObjectIdentifier: String] = [:]
    private struct EventSubscription {
        let owner: String
        let permission: String
        let port: WKWebExtension.MessagePort
    }
    private var eventSubscriptions: [ObjectIdentifier: EventSubscription] = [:]
    private var pendingNotificationClicks: [(owner: String, identifier: String)] = []
    private let blobs = WebExtensionBlobBridge()
    private let externalMessaging = WebExtensionExternalMessaging()
    let userScripts = WebExtensionUserScripts()
    private final class BadgeTextColors {
        var defaultColor: [Int]?
        let tabs = NSMapTable<AnyObject, NSArray>.weakToStrongObjects()
    }
    private var badgeTextColors: [ObjectIdentifier: BadgeTextColors] = [:]
    private struct InstallationEvent {
        let previousVersion: String?
        let version: String
        var delivered = false
    }
    private var installationEvents: [ObjectIdentifier: InstallationEvent] = [:]

    func setStoreIdentifier(_ identifier: String?, context: WKWebExtensionContext) {
        externalMessaging.setStoreIdentifier(identifier, for: context)
        identityStoreIdentifiers[ObjectIdentifier(context)] = identifier
    }

    func prepareInstallation(context: WKWebExtensionContext) {
        let identity = ObjectIdentifier(context)
        guard installationEvents[identity] == nil, let version = context.webExtension.version, !version.isEmpty else { return }
        let key = Self.installationKey(context.uniqueIdentifier)
        installationEvents[identity] = InstallationEvent(previousVersion: UserDefaults.standard.string(forKey: key), version: version)
        // Persist the instance load even if WebKit omits/delays its initial event.
        UserDefaults.standard.set(version, forKey: key)
    }

    func refreshAccess(_ access: WebExtensionAccess, context: WKWebExtensionContext) {
        userScripts.refresh(context: context, access: access)
        let key = ObjectIdentifier(context)
        if !hasPermission("identity", context: context, access: access) {
            identity.cancel(owner: context)
        }
        disconnectEvents(owner: context.uniqueIdentifier) { !hasPermission($0, context: context, access: access) }
        offscreenDocuments[key]?.access = access
        if !hasPermission("offscreen", context: context, access: access) {
            offscreenDocuments.removeValue(forKey: key)?.close()
            audioPlayers.removeValue(forKey: key)?.stop()
        }
        if !hasPermission("downloads", context: context, access: access) {
            downloads.disconnect(owner: context.uniqueIdentifier)
            blobs.remove(owner: context.uniqueIdentifier)
        }
        if !hasPermission("bookmarks", context: context, access: access) {
            bookmarks.disconnect(owner: context.uniqueIdentifier)
        }
    }

    func connect(_ port: WKWebExtension.MessagePort, context: WKWebExtensionContext,
                 access: WebExtensionAccess?, completion: @escaping (Error?) -> Void) -> Bool {
        for permission in ["history", "notifications"] where port.applicationIdentifier == Self.applicationIdentifier + "." + permission {
            guard hasPermission(permission, context: context, access: access) else {
                let error = NativeWebExtensionCompatibilityError.missingPermission(permission)
                completion(error)
                port.disconnect(throwing: error)
                return true
            }
            let key = ObjectIdentifier(port)
            let owner = context.uniqueIdentifier
            eventSubscriptions[key] = EventSubscription(owner: owner, permission: permission, port: port)
            port.disconnectHandler = { [weak self] _ in self?.eventSubscriptions.removeValue(forKey: key) }
            completion(nil)
            if permission == "notifications" {
                let pending = pendingNotificationClicks.filter { $0.owner == owner }
                pendingNotificationClicks.removeAll { $0.owner == owner }
                for click in pending { emitNotificationClick(owner: owner, identifier: click.identifier) }
            }
            return true
        }
        if port.applicationIdentifier == WebExtensionBookmarks.portIdentifier {
            guard hasPermission("bookmarks", context: context, access: access) else {
                let error = NativeWebExtensionCompatibilityError.missingPermission("bookmarks")
                completion(error)
                port.disconnect(throwing: error)
                return true
            }
            bookmarks.connect(port, owner: context.uniqueIdentifier, completion: completion)
            return true
        }
        if port.applicationIdentifier == WebExtensionExternalMessaging.portIdentifier {
            externalMessaging.connect(port, context: context, completion: completion)
            return true
        }
        if port.applicationIdentifier == WebExtensionUserScripts.portIdentifier {
            guard hasPermission("userScripts", context: context, access: access) else {
                let error = NativeWebExtensionCompatibilityError.missingPermission("userScripts")
                completion(error); port.disconnect(throwing: error); return true
            }
            userScripts.connect(port, context: context, completion: completion); return true
        }
        guard port.applicationIdentifier == WebExtensionDownloads.portIdentifier else { return false }
        guard hasPermission("downloads", context: context, access: access) else {
            let error = NativeWebExtensionCompatibilityError.missingPermission("downloads")
            completion(error); port.disconnect(throwing: error); return true
        }
        downloads.connect(port, owner: context.uniqueIdentifier, completion: completion)
        return true
    }

    func emitNotificationClick(owner: String, identifier: String) {
        let listeners = eventSubscriptions.values.filter { $0.owner == owner && $0.permission == "notifications" }
        if listeners.isEmpty {
            pendingNotificationClicks.append((owner, identifier))
            if pendingNotificationClicks.count > 12 { pendingNotificationClicks.removeFirst() }
            return
        }
        for listener in listeners {
            listener.port.sendMessage(["event": "onClicked", "args": [identifier]], completionHandler: nil)
        }
    }

    func emitPageVisit(url: URL, title: String, permitted: (String) -> Bool) {
        let time = Date().timeIntervalSince1970 * 1000
        let visit: [String: Any] = ["id": url.absoluteString, "url": url.absoluteString, "title": title,
                                    "lastVisitTime": time, "visitCount": 1, "typedCount": 0]
        for listener in eventSubscriptions.values where listener.permission == "history" && permitted(listener.owner) {
            listener.port.sendMessage(["event": "onVisited", "args": [visit]], completionHandler: nil)
        }
    }

    private func disconnectEvents(owner: String, matching: (String) -> Bool) {
        for (key, listener) in eventSubscriptions where listener.owner == owner && matching(listener.permission) {
            eventSubscriptions.removeValue(forKey: key)
            listener.port.disconnect(throwing: nil)
        }
        if matching("notifications") { pendingNotificationClicks.removeAll { $0.owner == owner } }
    }

    func handle(
        message: Any,
        applicationIdentifier: String?,
        context: WKWebExtensionContext,
        resourceURL: URL?,
        access: WebExtensionAccess? = nil,
        webView: WKWebView? = nil,
        blobSources: [WKWebView] = [],
        tabMetadata: ([Int]) -> [[String: Any]] = { _ in [] },
        badgeTab: (Int) -> AnyObject? = { _ in nil },
        requestManagedPermission: (String, @escaping (Bool) -> Void) -> Void = { _, complete in complete(false) },
        replyHandler: @escaping (Any?, Error?) -> Void
    ) -> Bool {
        guard applicationIdentifier == Self.applicationIdentifier,
              let values = message as? [String: Any],
              (values["souloCompatibility"] as? Int) == 1,
              let api = values["api"] as? String else { return false }
        switch api {
        case "previewPagePDF":
            guard context.isLoaded, let webView, !webView.isLoading,
                  let url = webView.url, ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  context.webExtension.manifest["name"] as? String == "WebToPDF",
                  WebExtensionPackagePreparer.hasPagePDFAction(in: resourceURL) else {
                replyHandler(["presented": false], nil)
                return true
            }
            guard access?.blocks(url) != true, hasPermission("activeTab", context: context, access: access) else {
                replyHandler(["presented": false, "permissionDenied": true], nil)
                return true
            }
            WebExtensionPopupPresenter.previewPagePDF(for: context, webView: webView, url: url) { shown in
                replyHandler(["presented": shown], nil)
            }
            return true
        case "activeTabCertificate":
            // No caller-selected URL, request ID or tab. Only expose public
            // certificate bytes from the visible page, never a trust verdict.
            let applications = context.webExtension.manifest["applications"] as? [String: Any]
            let gecko = applications?["gecko"] as? [String: Any]
            guard gecko?["id"] as? String == WebExtensionPackagePreparer.certificateViewerID,
                  context.isLoaded, hasPermission("tabs", context: context, access: access),
                  hasPermission("webRequest", context: context, access: access),
                  let webView, !webView.isLoading, let url = webView.url,
                  url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
                  access?.blocks(url) != true, context.hasAccess(to: url),
                  let trust = webView.serverTrust,
                  let certificates = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  (1...16).contains(certificates.count) else {
                replyHandler(["chain": [String]()], nil)
                return true
            }
            let chain = certificates.map { SecCertificateCopyData($0) as Data }
            guard chain.reduce(0, { $0 + $1.count }) <= 512 * 1024 else {
                replyHandler(["chain": [String]()], nil)
                return true
            }
            replyHandler(["chain": chain.map { $0.base64EncodedString() }], nil)
        case "identity":
            guard hasPermission("identity", context: context, access: access),
                  let id = UUID(uuidString: context.uniqueIdentifier) else {
                replyHandler(["error": NativeWebExtensionCompatibilityError.missingPermission("identity").localizedDescription], nil)
                return true
            }
            let origin = WebExtensionIdentity.redirectOrigin(id: id, storeIdentifier: identityStoreIdentifiers[ObjectIdentifier(context)])
            identity.authorize(values, owner: context, origin: origin, reply: replyHandler)
        case "bookmarks":
            guard hasPermission("bookmarks", context: context, access: access) else {
                replyHandler(["error": NativeWebExtensionCompatibilityError.missingPermission("bookmarks").localizedDescription], nil)
                return true
            }
            do {
                let value = try bookmarks.handle(values)
                replyHandler(value.map { ["value": $0] } ?? [:], nil)
            } catch {
                replyHandler(["error": error.localizedDescription], nil)
            }
        case "extensionMessage":
            if values["nativeCallback"] as? Bool == true {
                externalMessaging.send(values, from: context, reply: replyHandler)
                return true
            }
            externalMessaging.send(values, from: context) { response, error in
                // WebKit substitutes its own error text for a native NSError.
                // Preserve extension API errors through the private response.
                if let error { replyHandler(["error": error.localizedDescription], nil) }
                else { replyHandler(response, nil) }
            }
        case "actionBadgeTextColor":
            let manifest = context.webExtension.manifest
            guard manifest["action"] != nil || manifest["browser_action"] != nil,
                  let operation = values["operation"] as? String else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.unsupportedAPI); return true
            }
            let tab = (values["index"] as? Int).flatMap(badgeTab)
            guard values["index"] == nil || tab != nil else {
                replyHandler(nil, URLError(.resourceUnavailable)); return true
            }
            let key = ObjectIdentifier(context)
            switch operation {
            case "set":
                guard let color = values["color"] as? [Int], color.count == 4,
                      color.allSatisfy({ (0...255).contains($0) }), color[3] > 0 else {
                    replyHandler(nil, URLError(.cannotDecodeContentData)); return true
                }
                let state = badgeTextColors[key] ?? BadgeTextColors()
                if let tab { state.tabs.setObject(color as NSArray, forKey: tab) }
                else { state.defaultColor = color }
                badgeTextColors[key] = state
                NotificationCenter.default.post(name: .browserExtensionActionsChanged, object: nil)
                replyHandler(true, nil)
            case "get": replyHandler(badgeTextRGBA(for: context, tab: tab) ?? [255, 255, 255, 255], nil)
            default: replyHandler(nil, NativeWebExtensionCompatibilityError.unsupportedOperation)
            }
        case "permissionStatus":
            guard let permission = values["name"] as? String,
                  WebExtensionPackagePreparer.managedPermissionNames.contains(permission) else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.unsupportedAPI); return true
            }
            let granted = hasPermission(permission, context: context, access: access)
            let optional = context.webExtension.manifest["optional_permissions"] as? [String] ?? []
            if !granted, values["requestAccess"] as? Bool == true,
               ["history", "notifications"].contains(permission), optional.contains(permission) {
                requestManagedPermission(permission) { replyHandler($0, nil) }
            } else {
                replyHandler(granted, nil)
            }
        case "tabMetadata":
            guard hasPermission("tabs", context: context, access: access),
                  let indexes = values["indexes"] as? [Int] else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("tabs")); return true
            }
            replyHandler(tabMetadata(indexes), nil)
        case "userScripts":
            guard hasPermission("userScripts", context: context, access: access), let resourceURL else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("userScripts")); return true
            }
            if values["operation"] as? String == "execute" {
                userScripts.execute(values, context: context, resourceURL: resourceURL, access: access, reply: replyHandler)
            } else {
                do { replyHandler(try userScripts.handle(values, context: context, resourceURL: resourceURL, access: access), nil) }
                catch { replyHandler(nil, error) }
            }
        case "documentDownload":
            BrowserStartupTrace.mark("extension_document_download", detail: values["operation"] as? String ?? "start")
            // An extension without the downloads permission can still save
            // its own generated document, just like an <a download> element.
            // This grants no network downloads or access to download history.
            let manifest = context.webExtension.manifest
            let permissions = (manifest["permissions"] as? [String] ?? []) + (manifest["optional_permissions"] as? [String] ?? [])
            guard !permissions.contains("downloads"),
                  let options = values["options"] as? [String: Any],
                  let text = options["url"] as? String, let url = URL(string: text),
                  url.scheme == "data" || (url.scheme == "blob" && URL(string: String(text.dropFirst(5))).map {
                      $0.scheme == context.baseURL.scheme && $0.host == context.baseURL.host && $0.port == context.baseURL.port
                  } == true) else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("downloads")); return true
            }
            let restricted: [String: Any] = ["operation": "download", "options": ["url": text, "filename": options["filename"] as? String ?? "download"]]
            if values["operation"] as? String == "observe" {
                downloads.adoptDocumentSave(url: text, owner: context.uniqueIdentifier, reply: replyHandler)
                return true
            }
            // A background request can refer to a Blob created in an existing
            // extension tab. Start WebKit's download in that live storage
            // partition instead of inventing a separate helper document.
            let source = owningDownloadDocument(options: options, context: context, preferred: webView, sources: blobSources)
            downloads.handle(restricted, context: context, webView: source, reply: replyHandler)
        case "blobs":
            guard hasPermission("downloads", context: context, access: access) else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("downloads")); return true
            }
            blobs.handle(values, context: context, sources: blobSources, access: access, reply: replyHandler)
        case "ownedCapture":
            guard context.webExtension.manifest[WebExtensionGoFullPageAdapter.manifestKey] as? Bool == true else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.unsupportedAPI); return true
            }
            blobs.handle(values, context: context, sources: [], access: access, ownedCaptureOnly: true, reply: replyHandler)
        case "downloads":
            guard hasPermission("downloads", context: context, access: access) else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("downloads")); return true
            }
            let source = owningDownloadDocument(options: values["options"] as? [String: Any] ?? [:], context: context, preferred: webView, sources: blobSources)
            downloads.handle(values, context: context, webView: source, reply: replyHandler)
        case "offscreen":
            if values["operation"] as? String == "contexts" {
                replyHandler(["contexts": extensionContexts(values["filter"] as? [String: Any] ?? [:],
                                                              context: context, access: access)], nil)
                return true
            }
            guard hasPermission("offscreen", context: context, access: access) else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("offscreen"))
                return true
            }
            handleOffscreen(values, context: context, resourceURL: resourceURL, access: access, replyHandler: replyHandler)
        case "proxy":
            guard hasPermission("proxy", context: context, access: access) else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("proxy")); return true
            }
            if values["operation"] as? String == "get" {
                replyHandler(["value": ["mode": "system"], "levelOfControl": "not_controllable"], nil)
            } else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.unsupportedAPI)
            }
        case "notifications":
            guard hasPermission("notifications", context: context, access: access) else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("notifications"))
                return true
            }
            handleNotification(values, context: context, replyHandler: replyHandler)
        case "fontSettings":
            guard hasPermission("fontSettings", context: context, access: access) else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("fontSettings"))
                return true
            }
            guard values["operation"] as? String == "getFontList" else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.unsupportedAPI)
                return true
            }
            let fonts = UIFont.familyNames.sorted().map { ["fontId": $0, "displayName": $0] }
            replyHandler(fonts, nil)
        case "audio":
            guard hasPermission("offscreen", context: context, access: access) else {
                replyHandler(nil, NativeWebExtensionCompatibilityError.missingPermission("offscreen"))
                return true
            }
            handleAudio(values, context: context, resourceURL: resourceURL, replyHandler: replyHandler)
        case "lifecycle":
            if values["operation"] as? String == "installation" {
                var details = values["details"] as? [String: Any] ?? [:]
                guard let version = context.webExtension.version, !version.isEmpty else {
                    replyHandler(["details": details, "skip": false], nil); return true
                }
                prepareInstallation(context: context)
                let identity = ObjectIdentifier(context)
                var event = installationEvents[identity]!
                let previous = event.previousVersion
                let isVersionEvent = ["install", "update"].contains(details["reason"] as? String ?? "")
                if isVersionEvent && (event.delivered || previous == version) {
                    replyHandler(["skip": true], nil)
                } else {
                    if details["reason"] as? String == "install", let previous {
                        details["reason"] = "update"; details["previousVersion"] = previous
                    }
                    replyHandler(["details": details, "skip": false], nil)
                }
                if ["install", "update"].contains(details["reason"] as? String ?? "") { event.delivered = true }
                installationEvents[identity] = event
            } else {
                // Accepted for packages prepared by an earlier wrapper.
                replyHandler(["success": true], nil)
            }
        default:
            replyHandler(nil, NativeWebExtensionCompatibilityError.unsupportedAPI)
        }
        return true
    }

    private func owningDownloadDocument(options: [String: Any], context: WKWebExtensionContext,
                                        preferred: WKWebView?, sources: [WKWebView]) -> WKWebView? {
        guard let text = options["url"] as? String, let url = URL(string: text),
              ["blob", "data"].contains(url.scheme?.lowercased() ?? "") else { return preferred }
        let owner = context.baseURL
        if url.scheme == "blob" {
            guard let origin = URL(string: String(text.dropFirst(5))),
                  origin.scheme == owner.scheme, origin.host?.lowercased() == owner.host?.lowercased(),
                  origin.port == owner.port else { return preferred }
        }
        func owns(_ view: WKWebView) -> Bool {
            view.url?.scheme == owner.scheme && view.url?.host?.lowercased() == owner.host?.lowercased()
                && view.url?.port == owner.port
        }
        if let preferred, owns(preferred) { return preferred }
        return sources.first(where: owns) ?? preferred
    }

    private func hasPermission(_ permission: String, context: WKWebExtensionContext, access: WebExtensionAccess?) -> Bool {
        let manifest = context.webExtension.manifest
        let declared = (manifest["permissions"] as? [String] ?? []) + (manifest["optional_permissions"] as? [String] ?? [])
        guard declared.contains(permission) else { return false }
        return access?.allowsPermission(permission) ?? context.hasPermission(.init(rawValue: permission))
    }

    private func badgeTextRGBA(for context: WKWebExtensionContext, tab: AnyObject?) -> [Int]? {
        guard let state = badgeTextColors[ObjectIdentifier(context)] else { return nil }
        return tab.flatMap { state.tabs.object(forKey: $0) as? [Int] } ?? state.defaultColor
    }

    func badgeTextColor(for context: WKWebExtensionContext, tab: AnyObject?) -> UIColor? {
        guard let rgba = badgeTextRGBA(for: context, tab: tab) else { return nil }
        return UIColor(red: CGFloat(rgba[0]) / 255, green: CGFloat(rgba[1]) / 255,
                       blue: CGFloat(rgba[2]) / 255, alpha: CGFloat(rgba[3]) / 255)
    }

    func remove(context: WKWebExtensionContext) {
        externalMessaging.remove(context)
        userScripts.remove(context: context)
        let key = ObjectIdentifier(context)
        identity.cancel(owner: context)
        identityStoreIdentifiers.removeValue(forKey: key)
        disconnectEvents(owner: context.uniqueIdentifier) { _ in true }
        badgeTextColors.removeValue(forKey: key)
        audioPlayers[key]?.stop()
        audioPlayers.removeValue(forKey: key)
        offscreenDocuments.removeValue(forKey: key)?.close()
        installationEvents.removeValue(forKey: key)
        downloads.disconnect(owner: context.uniqueIdentifier)
        bookmarks.disconnect(owner: context.uniqueIdentifier)
        blobs.remove(owner: context.uniqueIdentifier)
    }

    private static func installationKey(_ id: String) -> String { "soulo.webextension.installation." + id }

    func forgetInstallation(id: UUID) {
        UserDefaults.standard.removeObject(forKey: Self.installationKey(id.uuidString))
        downloads.forget(owner: id.uuidString)
    }

    private func handleOffscreen(_ values: [String: Any], context: WKWebExtensionContext, resourceURL: URL?,
                                 access: WebExtensionAccess?, replyHandler: @escaping (Any?, Error?) -> Void) {
        let key = ObjectIdentifier(context)
        switch values["operation"] as? String {
        case "create":
            guard offscreenDocuments[key]?.descriptor == nil else {
                replyHandler(nil, WebExtensionOffscreenDocument.failure("Only one offscreen document may be open.")); return
            }
            guard let root = resourceURL, let options = values["options"] as? [String: Any],
                  let reference = options["url"] as? String, let reasons = options["reasons"] as? [String], !reasons.isEmpty,
                  let justification = options["justification"] as? String, !justification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                replyHandler(nil, WebExtensionOffscreenDocument.failure("An offscreen URL, reasons and justification are required.")); return
            }
            let supported: Set<String> = ["AUDIO_PLAYBACK", "DOM_PARSER", "LOCAL_STORAGE", "BLOBS", "IFRAME_SCRIPTING", "DOM_SCRAPING", "WORKERS", "MATCH_MEDIA", "TESTING"]
            guard reasons.allSatisfy(supported.contains) else {
                replyHandler(nil, WebExtensionOffscreenDocument.failure("The requested offscreen reason is unavailable on iOS.")); return
            }
            do {
                let document = try WebExtensionOffscreenDocument(reference: reference, root: root, context: context, access: access)
                offscreenDocuments[key] = document
                document.open(completion: replyHandler)
            } catch { replyHandler(nil, error) }
        case "close":
            guard let document = offscreenDocuments.removeValue(forKey: key), document.descriptor != nil else {
                replyHandler(nil, WebExtensionOffscreenDocument.failure("There is no open offscreen document.")); return
            }
            document.close(); replyHandler(["success": true], nil)
        case "has": replyHandler(["open": offscreenDocuments[key]?.descriptor != nil], nil)
        case "structuredMessage":
            guard let packet = values["packet"], let document = offscreenDocuments[key], document.descriptor != nil,
                  JSONSerialization.isValidJSONObject(packet),
                  let size = try? JSONSerialization.data(withJSONObject: packet).count, size <= 32 * 1024 * 1024 else {
                replyHandler(nil, WebExtensionOffscreenDocument.failure("The offscreen document or message is unavailable.")); return
            }
            document.sendStructuredMessage(packet, completion: replyHandler)
        default: replyHandler(nil, NativeWebExtensionCompatibilityError.unsupportedOperation)
        }
    }

    private func extensionContexts(_ filter: [String: Any], context: WKWebExtensionContext,
                                   access: WebExtensionAccess?) -> [[String: Any]] {
        // Use active app-managed documents owned by the requesting extension.
        var descriptors = [WebExtensionPopupPresenter.contextDescriptor(for: context)].compactMap { $0 }
        if hasPermission("offscreen", context: context, access: access),
           let descriptor = offscreenDocuments[ObjectIdentifier(context)]?.descriptor {
            descriptors.append(descriptor)
        }
        for (key, field) in [("contextTypes", "contextType"), ("contextIds", "contextId"), ("documentIds", "documentId"),
                             ("documentUrls", "documentUrl"), ("documentOrigins", "documentOrigin"),
                             ("frameIds", "frameId"), ("tabIds", "tabId"), ("windowIds", "windowId")] {
            guard let value = filter[key] else { continue }
            guard let accepted = value as? [AnyHashable] else { return [] }
            descriptors = descriptors.filter { descriptor in
                (descriptor[field] as? AnyHashable).map(accepted.contains) == true
            }
        }
        if let incognito = filter["incognito"] as? Bool {
            descriptors = descriptors.filter { $0["incognito"] as? Bool == incognito }
        }
        return descriptors
    }

    private func handleNotification(
        _ values: [String: Any],
        context: WKWebExtensionContext,
        replyHandler: @escaping (Any?, Error?) -> Void
    ) {
        let center = UNUserNotificationCenter.current()
        let operation = values["operation"] as? String ?? ""
        let extensionPrefix = context.uniqueIdentifier + ":"
        let requestedID = (values["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let notificationID = extensionPrefix + ((requestedID?.isEmpty == false) ? requestedID! : UUID().uuidString)

        switch operation {
        case "create", "update":
            let options = values["options"] as? [String: Any] ?? [:]
            let content = UNMutableNotificationContent()
            content.title = (options["title"] as? String)?.nonEmpty
                ?? context.webExtension.displayName?.nonEmpty
                ?? "Soulo"
            content.body = (options["message"] as? String)?.nonEmpty
                ?? (options["contextMessage"] as? String)?.nonEmpty
                ?? ""
            content.sound = AppFeedbackPreferences.soundEnabled() ? .default : nil
            content.userInfo[SouloAppDelegate.webExtensionNotificationKey] = true
            Task { @MainActor in
                do {
                    let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                    guard granted else {
                        replyHandler(nil, NativeWebExtensionCompatibilityError.notificationPermissionDenied)
                        return
                    }
                    try await center.add(UNNotificationRequest(
                        identifier: notificationID,
                        content: content,
                        trigger: nil
                    ))
                    replyHandler([
                        "id": String(notificationID.dropFirst(extensionPrefix.count)),
                        "success": true
                    ], nil)
                } catch {
                    replyHandler(nil, error)
                }
            }
        case "clear":
            center.removePendingNotificationRequests(withIdentifiers: [notificationID])
            center.removeDeliveredNotifications(withIdentifiers: [notificationID])
            replyHandler(["success": true], nil)
        case "getAll":
            Task { @MainActor in
                let requests = await center.pendingNotificationRequests()
                let delivered = await center.deliveredNotifications()
                var notifications: [String: [String: Any]] = [:]
                for identifier in requests.map(\.identifier) + delivered.map({ $0.request.identifier }) {
                    guard identifier.hasPrefix(extensionPrefix) else { continue }
                    notifications[String(identifier.dropFirst(extensionPrefix.count))] = [:]
                }
                replyHandler(["notifications": notifications], nil)
            }
        case "permission":
            Task { @MainActor in
                let settings = await center.notificationSettings()
                var granted: Set<UNAuthorizationStatus> = [.authorized, .provisional]
                #if os(iOS)
                granted.insert(.ephemeral)
                #endif
                replyHandler(["level": granted.contains(settings.authorizationStatus) ? "granted" : "denied"], nil)
            }
        default:
            replyHandler(nil, NativeWebExtensionCompatibilityError.unsupportedOperation)
        }
    }

    private func handleAudio(
        _ values: [String: Any],
        context: WKWebExtensionContext,
        resourceURL: URL?,
        replyHandler: @escaping (Any?, Error?) -> Void
    ) {
        let key = ObjectIdentifier(context)
        if values["operation"] as? String == "stop" {
            audioPlayers[key]?.stop()
            audioPlayers.removeValue(forKey: key)
            replyHandler(["success": true], nil)
            return
        }
        guard values["operation"] as? String == "play",
              let resourceURL,
              var relativePath = values["source"] as? String else {
            replyHandler(nil, NativeWebExtensionCompatibilityError.invalidResource)
            return
        }
        while relativePath.hasPrefix("/") { relativePath.removeFirst() }
        let audioURL = resourceURL.appendingPathComponent(relativePath).standardizedFileURL
        let rootPath = resourceURL.standardizedFileURL.path + "/"
        guard audioURL.path.hasPrefix(rootPath), FileManager.default.fileExists(atPath: audioURL.path) else {
            replyHandler(nil, NativeWebExtensionCompatibilityError.invalidResource)
            return
        }
        do {
            let player = try AVAudioPlayer(contentsOf: audioURL)
            player.prepareToPlay()
            guard player.play() else { throw NativeWebExtensionCompatibilityError.audioPlaybackFailed }
            audioPlayers[key] = player
            replyHandler(["success": true], nil)
        } catch {
            replyHandler(nil, error)
        }
    }
}

/// Dynamic scripts use a real WebKit world owned by this extension, without
/// exposing its privileged content-script API to the less-trusted program.
@MainActor
@available(iOS 18.4, *)
final class WebExtensionUserScripts: NSObject, WKScriptMessageHandlerWithReply {
    private struct Entry {
        let context: WKWebExtensionContext
        let resources: URL
        var access: WebExtensionAccess?
        var scripts: [[String: Any]] = []
        var worlds: [String: [String: Any]] = [:]
    }
    private var entries: [String: Entry] = [:]
    private let executionHost = WebExtensionUserScriptExecutionHost()
    private let driverWorld = WKContentWorld.world(name: "Soulo.UserScriptFrameDirectory")
    private let frameEvent = "soulo-user-script-frame-" + UUID().uuidString
    private struct LocatedFrame {
        weak var webView: WKWebView?
        let info: WKFrameInfo
        let frameID: Int
        let documentID: String
    }
    private var locating: [String: [String: WKFrameInfo]] = [:]
    private struct MessageSubscription {
        let owner: String
        let port: WKWebExtension.MessagePort
        var receivesMessages = false
        var receivesConnections = false
    }
    private var subscriptions: [ObjectIdentifier: MessageSubscription] = [:]
    private struct PendingReply {
        let source: MessageEndpoint
        let reply: (Any?, Error?) -> Void
        let deadline: Task<Void, Never>
        var receivers: Set<ObjectIdentifier>
        var receiverError: Error? = nil
    }
    private var replies: [String: PendingReply] = [:]
    private struct MessageEndpoint {
        let owner: String
        let worldID: String
        let nonce: String
        let frame: LocatedFrame
        let world: WKContentWorld
    }
    private var channels: [String: MessageEndpoint] = [:]
    private var worlds: [String: (owner: String, id: String, csp: String)] = [:]
    static let portIdentifier = WebExtensionCompatibilityHost.applicationIdentifier + ".userScripts"
    private var injected: [WKUserScript] = []
    private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "com.dkluge.Soulo.UserScripts", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]), as: UTF8.self)
    }
    func attach(_ controller: WKUserContentController) {
        guard !controllers.allObjects.contains(where: { $0 === controller }) else { return }
        controllers.add(controller)
        controller.addScriptMessageHandler(self, contentWorld: driverWorld, name: "souloUserScriptFrame")
        let event = (try? Self.json(frameEvent)) ?? "\"\""
        controller.addUserScript(WKUserScript(source: """
        (()=>{if(!/^https?:$/.test(location.protocol))return;
          addEventListener(\(event),event=>{
            if(typeof event.detail!=='string'||event.detail.length>100)return;
            event.stopImmediatePropagation();
            window.webkit.messageHandlers.souloUserScriptFrame.postMessage(event.detail).catch(()=>{});
          },true);
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: driverWorld))
        for (name, _) in worlds {
            controller.addScriptMessageHandler(self, contentWorld: WKContentWorld.world(name: name), name: "souloUserScript")
        }
        injected.forEach(controller.addUserScript)
    }
    func restore(context: WKWebExtensionContext, resourceURL: URL, access: WebExtensionAccess?) {
        let owner = context.uniqueIdentifier
        guard entries[owner] == nil else { return }
        var entry = Entry(context: context, resources: resourceURL, access: access)
        if let data = try? Data(contentsOf: Self.storeURL(entry)), data.count < 5_000_000,
           let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           state["version"] as? String == context.webExtension.version,
           let scripts = state["scripts"] as? [[String: Any]], scripts.count <= 128,
           let worlds = state["worlds"] as? [String: [String: Any]], worlds.count <= 50 {
            do {
                for (id, world) in worlds { try Self.checkWorld(world, id: id) }
                entry.worlds = worlds
                entry.scripts = try scripts.map { try Self.validated($0, entry: entry) }
            } catch { entry.scripts = []; entry.worlds = [:] }
        }
        entries[owner] = entry
        rebuild()
    }
    func refresh(context: WKWebExtensionContext, access: WebExtensionAccess) {
        guard var entry = entries[context.uniqueIdentifier] else { return }
        entry.access = access; entries[context.uniqueIdentifier] = entry; rebuild()
    }
    func remove(context: WKWebExtensionContext) {
        let owner = context.uniqueIdentifier
        entries.removeValue(forKey: owner)
        executionHost.remove(owner: owner)
        for (id, channel) in Array(channels) where channel.owner == owner { closeChannel(id, error: "The extension was disabled.") }
        for (id, pending) in Array(replies) where pending.source.owner == owner { finishReply(id, value: nil, error: Self.failure("The extension was disabled.")) }
        for (key, subscription) in Array(subscriptions) where subscription.owner == owner {
            subscriptions.removeValue(forKey: key); subscription.port.disconnect()
        }
        rebuild()
    }
    private static func storeURL(_ entry: Entry) -> URL {
        entry.resources.deletingLastPathComponent().appendingPathComponent("UserScripts-v1.json")
    }
    func handle(_ values: [String: Any], context: WKWebExtensionContext, resourceURL: URL, access: WebExtensionAccess?) throws -> Any {
        restore(context: context, resourceURL: resourceURL, access: access)
        let owner = context.uniqueIdentifier
        var entry = entries[owner]!
        let operation = values["operation"] as? String ?? ""
        let filter = values["filter"] as? [String: Any] ?? [:]
        let ids = filter["ids"] as? [String]
        switch operation {
        case "getScripts": return entry.scripts.filter { script in ids.map { $0.contains(script["id"] as? String ?? "") } ?? true }
        case "getWorldConfigurations": return entry.worlds.sorted { $0.key < $1.key }.map { id, raw in
            var value = raw; if !id.isEmpty { value["worldId"] = id }; return value
        }
        case "configureWorld":
            guard let properties = values["properties"] as? [String: Any] else { throw Self.failure("World properties are required.") }
            let id = properties["worldId"] as? String ?? ""
            let existingWorld = entry.worlds[id]
            var world = existingWorld ?? [:]
            for (key, value) in properties where key != "worldId" { world[key] = value }
            try Self.checkWorld(world, id: id)
            if let existingWorld, (existingWorld as NSDictionary).isEqual(to: world) { return NSNull() }
            entry.worlds[id] = world
            guard entry.worlds.count <= 50 else { throw Self.failure("Too many user script worlds.") }
        case "resetWorldConfiguration":
            guard entry.worlds.removeValue(forKey: values["worldId"] as? String ?? "") != nil else { return NSNull() }
        case "unregister":
            let previousCount = entry.scripts.count
            entry.scripts.removeAll { script in ids.map { $0.contains(script["id"] as? String ?? "") } ?? true }
            guard entry.scripts.count != previousCount else { return NSNull() }
        case "register", "update":
            guard let changes = values["scripts"] as? [[String: Any]], !changes.isEmpty else { throw Self.failure("Scripts are required.") }
            var seen = Set<String>()
            for change in changes {
                guard let id = change["id"] as? String, seen.insert(id).inserted else { throw Self.failure("Script IDs must be unique.") }
                let index = entry.scripts.firstIndex { $0["id"] as? String == id }
                if operation == "register", index != nil { throw Self.failure("A script with this ID is already registered.") }
                if operation == "update", index == nil { throw Self.failure("The script ID is not registered.") }
                var raw = index.map { entry.scripts[$0] } ?? [:]
                for (key, value) in change { raw[key] = value }
                let checked = try Self.validated(raw, entry: entry)
                if let index { entry.scripts[index] = checked } else { entry.scripts.append(checked) }
            }
            guard entry.scripts.count <= 128 else { throw Self.failure("Too many registered user scripts.") }
        default: throw Self.failure("This userScripts operation is unavailable.")
        }
        let state: [String: Any] = ["version": context.webExtension.version ?? "", "scripts": entry.scripts, "worlds": entry.worlds]
        let data = try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
        guard data.count < 5_000_000 else { throw Self.failure("Registered scripts exceed the storage limit.") }
        try data.write(to: Self.storeURL(entry), options: .atomic)
        entries[owner] = entry; rebuild(); return NSNull()
    }
    private static func checkWorld(_ world: [String: Any], id: String) throws {
        guard id.count <= 256, !id.hasPrefix("_") else { throw failure("Invalid user script world ID.") }
        if let messaging = world["messaging"], !(messaging is Bool) { throw failure("World messaging must be a Boolean.") }
        if let csp = world["csp"] as? String {
            guard csp.utf8.count <= 2048 else { throw failure("The world CSP is too long.") }
            for directive in csp.split(separator: ";") {
                let parts = directive.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                guard let name = parts.first else { continue }
                let allowed: Set<String>
                switch name {
                case "script-src", "default-src", "connect-src":
                    allowed = ["'self'", "'none'", "'unsafe-eval'", "'wasm-unsafe-eval'", "'unsafe-inline'", "'strict-dynamic'", "*"]
                case "object-src": allowed = ["'none'", "'self'"]
                case "trusted-types": allowed = ["'none'"]
                default: throw failure("This user script CSP directive is not supported.")
                }
                guard parts.dropFirst().allSatisfy({ value in
                    if allowed.contains(value) { return true }
                    guard ["script-src", "default-src", "connect-src"].contains(name) else { return false }
                    if value.hasPrefix("'nonce-") || value.hasPrefix("'sha256-") || value.hasPrefix("'sha384-") || value.hasPrefix("'sha512-") { return name != "connect-src" && value.hasSuffix("'") }
                    return value.range(of: #"^(?:[a-zA-Z][a-zA-Z0-9+.-]*:|(?:(?:https?|wss?)://)?(?:\*\.)?[a-zA-Z0-9._-]+(?::(?:[0-9]+|\*))?(?:/[^\s;]*)?)$"#, options: .regularExpression) != nil
                }) else { throw failure("This user script CSP source is not supported.") }
            }
        }
    }
    private static func sources(_ raw: [String: Any], entry: Entry) throws -> [String] {
        guard let sources = raw["js"] as? [[String: Any]], !sources.isEmpty, sources.count <= 64 else { throw failure("Script sources are required.") }
        var size = 0
        return try sources.map { source in
            let code: String
            if let inline = source["code"] as? String, source["file"] == nil { code = inline }
            else if let path = source["file"] as? String, source["code"] == nil {
                let root = entry.resources.resolvingSymlinksInPath().standardizedFileURL
                let file = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
                guard file.path.hasPrefix(root.path + "/"),
                      (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 4_000_000 else { throw failure("Invalid user script resource.") }
                code = try String(contentsOf: file, encoding: .utf8)
            } else { throw failure("Each script source must specify exactly one file or code string.") }
            size += code.utf8.count
            guard size <= 4_000_000 else { throw failure("The user script is too large.") }
            return code
        }
    }
    private static func validated(_ raw: [String: Any], entry: Entry) throws -> [String: Any] {
        guard let id = raw["id"] as? String, !id.isEmpty, id.count <= 256, !id.hasPrefix("_"),
              let matches = raw["matches"] as? [String], !matches.isEmpty,
              ["document_start", "document_end", "document_idle"].contains(raw["runAt"] as? String ?? "document_idle"),
              ["USER_SCRIPT", "MAIN"].contains(raw["world"] as? String ?? "USER_SCRIPT") else { throw failure("Invalid user script definition.") }
        for pattern in matches + (raw["excludeMatches"] as? [String] ?? []) {
            _ = try WKWebExtension.MatchPattern(string: pattern)
            guard UserScriptURLMatcher.regularExpression(for: pattern) != nil else { throw failure("Only web match patterns are supported.") }
        }
        let worldID = raw["worldId"] as? String ?? ""
        guard worldID.count <= 256, !worldID.hasPrefix("_"), raw["world"] as? String != "MAIN" || worldID.isEmpty else { throw failure("Invalid user script world.") }
        let source = try sources(raw, entry: entry).joined(separator: "\n;\n")
        guard let check = JSContext() else { throw failure("Unable to validate user script syntax.") }
        check.evaluateScript("new Function(" + (try json(source)) + ")")
        guard check.exception == nil else { throw failure("User script syntax error: " + (check.exception?.toString() ?? "invalid source")) }
        return raw
    }
    private static func conditions(_ patterns: [String]) -> [String] { patterns.compactMap(UserScriptURLMatcher.regularExpression) }
    private func allowsMessaging(from source: MessageEndpoint) -> Bool {
        guard let entry = entries[source.owner], let web = source.frame.webView,
              entry.worlds[source.worldID]?["messaging"] as? Bool == true else { return false }
        return Self.allowed(entry, frame: source.frame.info, webView: web)
    }

    private func rebuild() {
        for (id, channel) in Array(channels) where !allowsMessaging(from: channel) {
            closeChannel(id, error: "User script permission was revoked.")
        }
        for (id, pending) in Array(replies) where !allowsMessaging(from: pending.source) {
            finishReply(id, value: nil, error: Self.failure("User script permission was revoked."))
        }
        if entries.isEmpty { executionHost.close() }
        let previous = Set(injected.map(ObjectIdentifier.init)); var next: [WKUserScript] = []
        var bootstrapped = Set<String>()
        for (owner, entry) in entries.sorted(by: { $0.key < $1.key }) {
            guard entry.access?.allowsPermission("userScripts") == true else { continue }
            let allowed = entry.access?.sites.compactMap { pattern, expiry -> [String: Any]? in
                guard let expression = UserScriptURLMatcher.regularExpression(for: pattern) else { return nil }
                return ["pattern": expression, "until": expiry.timeIntervalSince1970 * 1000]
            } ?? []
            var denied = entry.access?.deniedSites ?? [:]
            for host in entry.access?.blockedHosts ?? [] { denied["*://\(host)/*"] = .distantFuture; denied["*://*.\(host)/*"] = .distantFuture }
            let deniedRules = denied.compactMap { pattern, expiry -> [String: Any]? in
                guard let expression = UserScriptURLMatcher.regularExpression(for: pattern) else { return nil }
                return ["pattern": expression, "until": expiry.timeIntervalSince1970 * 1000]
            }
            for raw in entry.scripts {
                guard let code = try? Self.sources(raw, entry: entry).joined(separator: "\n;\n") else { continue }
                let main = raw["world"] as? String == "MAIN", worldID = raw["worldId"] as? String ?? ""
                let worldProperties = entry.worlds[worldID] ?? [:]
                let csp = worldProperties["csp"] as? String ?? "script-src 'self' 'wasm-unsafe-eval'"
                let worldName = "Soulo.UserScripts.\(owner).\(worldID.utf8.count):\(worldID):\(csp)"
                let world = main ? WKContentWorld.page : WKContentWorld.world(name: worldName)
                if !main, worlds[worldName] == nil {
                    worlds[worldName] = (owner, worldID, csp)
                    for controller in controllers.allObjects {
                        controller.addScriptMessageHandler(self, contentWorld: world, name: "souloUserScript")
                    }
                }
                if !main, bootstrapped.insert(worldName).inserted {
                    // A script can reach same-origin child-window globals even
                    // when its registration only targets the top frame.
                    next.append(WKUserScript(source: Self.worldBootstrap(owner: owner, worldID: worldID, messaging: worldProperties["messaging"] as? Bool == true) + Self.worldPolicy(csp: csp), injectionTime: .atDocumentStart,
                        forMainFrameOnly: false, in: world))
                }
                let values: [String: Any] = ["matches": Self.conditions(raw["matches"] as? [String] ?? []),
                    "exclude": Self.conditions(raw["excludeMatches"] as? [String] ?? []), "includeGlobs": raw["includeGlobs"] as? [String] ?? [],
                    "excludeGlobs": raw["excludeGlobs"] as? [String] ?? [], "allowed": allowed, "denied": deniedRules,
                    "until": (entry.access?.permissions["userScripts"]?.timeIntervalSince1970 ?? 0) * 1000]
                guard let options = try? Self.json(values) else { continue }
                let guardSource = """
                const o=\(options),u=new URL(location.href);u.hash='';const href=u.href;
                const match=patterns=>patterns.some(p=>new RegExp(p).test(href));
                const glob=p=>new RegExp('^'+p.split('').map(c=>c==='*'?'.*':c==='?'?'.':c.replace(/[.*+?^${}()|[\\]\\\\]/g,'\\\\$&')).join('')+'$').test(href);
                const now=Date.now(),granted=rules=>rules.some(r=>r.until>now&&new RegExp(r.pattern).test(href));
                if(!/^https?:$/.test(u.protocol)||o.until<=now||!match(o.matches)||match(o.exclude)||!granted(o.allowed)||granted(o.denied)
                  ||(o.includeGlobs.length&&!o.includeGlobs.some(glob))||o.excludeGlobs.some(glob))return;
                """
                let runAt = raw["runAt"] as? String ?? "document_idle"
                let body = code
                let run = runAt == "document_idle" ? "const run=()=>{\(body)\n};if(document.readyState==='complete')setTimeout(run,0);else addEventListener('load',()=>setTimeout(run,0),{once:true});" : body
                next.append(WKUserScript(source: "(()=>{\(guardSource)\n\(run)\n})();", injectionTime: runAt == "document_start" ? .atDocumentStart : .atDocumentEnd,
                    forMainFrameOnly: raw["allFrames"] as? Bool != true, in: world))
            }
        }
        if previous.isEmpty && next.isEmpty { return }
        for controller in controllers.allObjects {
            if !previous.isEmpty {
                let others = controller.userScripts.filter { !previous.contains(ObjectIdentifier($0)) }
                controller.removeAllUserScripts()
                others.forEach(controller.addUserScript)
            }
            next.forEach(controller.addUserScript)
        }
        injected = next
    }
    private static func allowed(_ entry: Entry, frame: WKFrameInfo, webView: WKWebView) -> Bool {
        guard !UserDefaults.standard.bool(forKey: "is_incognito"), webView.configuration.websiteDataStore.isPersistent,
              entry.access?.allowsPermission("userScripts") == true,
              let url = frame.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              entry.access?.blocks(url) != true, entry.context.hasAccess(to: url) else { return false }
        let now = Date()
        let matches: (Dictionary<String, Date>.Element) -> Bool = { $0.value > now && UserScriptURLMatcher.matches(url: url, patterns: [$0.key]) }
        return entry.access?.sites.contains(where: matches) == true && entry.access?.deniedSites.contains(where: matches) != true
    }

    private func locatedFrames(target: [String: Any], entry: Entry) async throws -> [LocatedFrame] {
        guard let tab = target["tabId"] as? NSNumber, tab.doubleValue == Double(tab.intValue), tab.intValue > 0,
              !(target["allFrames"] as? Bool == true && (target["frameIds"] != nil || target["documentIds"] != nil)),
              !(target["frameIds"] != nil && target["documentIds"] != nil) else { throw Self.failure("Invalid user script injection target.") }
        let token = UUID().uuidString
        locating[token] = [:]; defer { locating[token] = nil }
        let (results, expectedWebView) = try await executionHost.frames(target: target, event: frameEvent, token: token, owner: entry.context)
        guard results.count <= 256 else { throw Self.failure("Too many target frames.") }
        for _ in 0..<40 {
            if results.allSatisfy({ (($0["result"] as? [String: Any])?["nonce"] as? String).map { locating[token]?[$0] != nil } == true }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        var frames: [LocatedFrame] = []
        for result in results {
            guard let nonce = (result["result"] as? [String: Any])?["nonce"] as? String,
                  let info = locating[token]?[nonce], let web = info.webView, web === expectedWebView,
                  let id = result["frameId"] as? Int, let document = result["documentId"] as? String,
                  Self.allowed(entry, frame: info, webView: web) else { throw Self.failure("The target frame is unavailable or host permission was denied.") }
            frames.append(LocatedFrame(webView: web, info: info, frameID: id, documentID: document))
        }
        guard !frames.isEmpty else { throw Self.failure("No matching target frame.") }
        return frames.sorted { $0.frameID == 0 || ($1.frameID != 0 && $0.frameID < $1.frameID) }
    }

    func execute(_ values: [String: Any], context: WKWebExtensionContext, resourceURL: URL,
                 access: WebExtensionAccess?, reply: @escaping (Any?, Error?) -> Void) {
        restore(context: context, resourceURL: resourceURL, access: access)
        Task { @MainActor [weak self] in
            do {
                guard let self, let entry = self.entries[context.uniqueIdentifier],
                      let injection = values["injection"] as? [String: Any], let target = injection["target"] as? [String: Any],
                      ["MAIN", "USER_SCRIPT"].contains(injection["world"] as? String ?? "USER_SCRIPT") else { throw Self.failure("Invalid user script injection.") }
                let main = injection["world"] as? String == "MAIN", worldID = injection["worldId"] as? String ?? ""
                guard worldID.count <= 256, !worldID.hasPrefix("_"), !main || worldID.isEmpty else { throw Self.failure("Invalid user script world.") }
                let code = try Self.sources(injection, entry: entry).joined(separator: "\n;\n")
                let completions = try await WebExtensionUserScriptParser.completions(in: code)
                let frames = try await self.locatedFrames(target: target, entry: entry)
                var output: [[String: Any]] = []
                for frame in frames {
                    guard let web = frame.webView, let current = self.entries[context.uniqueIdentifier], Self.allowed(current, frame: frame.info, webView: web) else { throw Self.failure("User script permission was revoked.") }
                    var result: [String: Any] = ["frameId": frame.frameID, "documentId": frame.documentID]
                    do {
                        if injection["injectImmediately"] as? Bool != true {
                            _ = try await web.callAsyncJavaScript("if(document.readyState!=='complete')await new Promise((resolve,reject)=>{const t=setTimeout(()=>reject(Error('The target document did not become idle.')),15000);addEventListener('load',()=>{clearTimeout(t);resolve();},{once:true});});return true;", arguments: [:], in: frame.info, contentWorld: self.driverWorld)
                        }
                        guard let active = self.entries[context.uniqueIdentifier], Self.allowed(active, frame: frame.info, webView: web) else { throw Self.failure("User script permission was revoked.") }
                        let world: WKContentWorld
                        if main { world = .page } else {
                            let properties = active.worlds[worldID] ?? [:]
                            let csp = properties["csp"] as? String ?? "script-src 'self' 'wasm-unsafe-eval'"
                            let name = "Soulo.UserScripts.\(context.uniqueIdentifier).\(worldID.utf8.count):\(worldID):\(csp)"
                            world = WKContentWorld.world(name: name)
                            if self.worlds[name] == nil {
                                self.worlds[name] = (context.uniqueIdentifier, worldID, csp)
                                for controller in self.controllers.allObjects { controller.addScriptMessageHandler(self, contentWorld: world, name: "souloUserScript") }
                            }
                            _ = try await web.evaluateCompatibleJavaScript(Self.worldBootstrap(owner: context.uniqueIdentifier, worldID: worldID, messaging: properties["messaging"] as? Bool == true) + Self.worldPolicy(csp: csp), in: frame.info, contentWorld: world)
                        }
                        if !completions.isEmpty {
                            // Parse real statement boundaries rather than eval or
                            // semicolon splitting. Native execution retains global
                            // lexical declarations and does not weaken world CSP.
                            // Simple Gesture returns a promise from a conditional block.
                            // https://microsoftedge.microsoft.com/addons/detail/simple-gesture/hfhdokhgdkcaebhjdblfgafnimchimkd
                            let slot = "__soulo_result_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
                            let key = try Self.json(slot)
                            let captured = NSMutableString(string: code)
                            for completion in completions.reversed() {
                                let value = captured.substring(with: completion.expression)
                                captured.replaceCharacters(in: completion.statement, with: "{globalThis[\(key)]=(\(value));}")
                            }
                            captured.append("\n;if(!Object.prototype.hasOwnProperty.call(globalThis,\(key)))globalThis[\(key)]=undefined;\n;null;")
                            _ = try await web.evaluateCompatibleJavaScript(captured as String, in: frame.info, contentWorld: world)
                            result["result"] = try await web.callAsyncJavaScript("""
                            if(!Object.prototype.hasOwnProperty.call(globalThis,slot))throw Error('The target document changed.');
                            let timer;try{return await Promise.race([globalThis[slot],new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('User script execution timed out.')),15000);})]);}
                            finally{clearTimeout(timer);delete globalThis[slot];}
                            """, arguments: ["slot": slot], in: frame.info, contentWorld: world)
                        } else { result["result"] = try await web.evaluateCompatibleJavaScript(code, in: frame.info, contentWorld: world) }
                        if result["result"] == nil { result["result"] = NSNull() }
                    } catch {
                        let native = error as NSError
                        result["error"] = native.userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                    }
                    output.append(result)
                }
                reply(output, nil)
            } catch { reply(nil, error) }
        }
    }

    func connect(_ port: WKWebExtension.MessagePort, context: WKWebExtensionContext, completion: @escaping (Error?) -> Void) {
        let key = ObjectIdentifier(port), owner = context.uniqueIdentifier
        subscriptions[key] = MessageSubscription(owner: owner, port: port)
        port.disconnectHandler = { [weak self] _ in
            guard let self else { return }; self.subscriptions[key] = nil
            let error = Self.failure("The extension message receiver disconnected.")
            for (id, pending) in Array(self.replies) where pending.receivers.contains(key) {
                self.receiverFinished(key, for: id, error: error)
            }
            if !self.subscriptions.values.contains(where: { $0.owner == owner }) {
                for (id, channel) in Array(self.channels) where channel.owner == owner { self.closeChannel(id, error: "The extension message receiver disconnected.") }
            }
        }
        port.messageHandler = { [weak self] value, _ in
            guard let self, let packet = value as? [String: Any] else { return }
            if packet["operation"] as? String == "subscriptions" {
                self.subscriptions[key]?.receivesMessages = packet["messages"] as? Bool == true
                self.subscriptions[key]?.receivesConnections = packet["connections"] as? Bool == true
                return
            }
            guard let id = packet["id"] as? String else { return }
            switch packet["operation"] as? String {
            case "reply":
                guard let pending = self.replies[id], pending.receivers.contains(key) else { return }
                guard self.allowsMessaging(from: pending.source) else {
                    self.finishReply(id, value: nil, error: Self.failure("User script permission was revoked.")); return
                }
                self.finishReply(id, value: packet["value"] ?? NSNull(), error: (packet["error"] as? String).map(Self.failure))
            case "ignored":
                self.receiverFinished(key, for: id)
            case "post":
                guard let channel = self.channels[id], channel.owner == owner else { return }
                self.deliver(id, packet: ["operation": "message", "id": id, "value": packet["value"] ?? NSNull()], channel: channel)
            case "disconnect":
                guard self.channels[id]?.owner == owner else { return }; self.closeChannel(id, error: nil)
            default: break
            }
        }
        completion(nil)
    }

    private func finishReply(_ id: String, value: Any?, error: Error?) {
        guard let pending = replies.removeValue(forKey: id) else { return }
        pending.deadline.cancel(); pending.reply(value, error)
    }
    private func receiverFinished(_ key: ObjectIdentifier, for id: String, error: Error? = nil) {
        guard var pending = replies[id], pending.receivers.remove(key) != nil else { return }
        pending.receiverError = pending.receiverError ?? error
        replies[id] = pending
        if pending.receivers.isEmpty {
            finishReply(id, value: pending.receiverError == nil ? NSNull() : nil, error: pending.receiverError)
        }
    }
    private func waitForReceiver(owner: String, connection: Bool) async throws -> [ObjectIdentifier: MessageSubscription] {
        for attempt in 0..<12 {
            let available = subscriptions.filter { $0.value.owner == owner && !$0.value.port.isDisconnected }
            let receivers = available.filter { connection ? $0.value.receivesConnections : $0.value.receivesMessages }
            if !receivers.isEmpty { return receivers }
            if attempt > 0 && available.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Self.failure("Could not establish connection. Receiving end does not exist.")
    }
    func detach(_ webView: WKWebView) {
        for (id, channel) in Array(channels) where channel.frame.webView === webView { closeChannel(id, error: "The user script tab was closed.") }
        for (id, pending) in Array(replies) where pending.source.frame.webView === webView {
            finishReply(id, value: nil, error: Self.failure("The user script tab was closed."))
        }
    }
    private func send(_ owner: String, packet: [String: Any]) throws {
        let operation = packet["operation"] as? String
        let ports = subscriptions.values.filter {
            $0.owner == owner && !$0.port.isDisconnected &&
            (operation != "send" || $0.receivesMessages) && (operation != "connect" || $0.receivesConnections)
        }
        guard !ports.isEmpty else { throw Self.failure("Could not establish connection. Receiving end does not exist.") }
        for receiver in ports { receiver.port.sendMessage(packet, completionHandler: nil) }
    }
    private func deliver(_ id: String, packet: [String: Any], channel: MessageEndpoint) {
        guard let web = channel.frame.webView, allowsMessaging(from: channel) else { closeChannel(id, error: "User script permission was revoked."); return }
        Task { @MainActor [weak self] in
            do { _ = try await web.callAsyncJavaScript("if(globalThis.__souloUserScriptEndpoint!==nonce)throw Error('Document changed');globalThis.__souloUserScriptDeliver(packet);return true;", arguments: ["nonce": channel.nonce, "packet": packet], in: channel.frame.info, contentWorld: channel.world) }
            catch { self?.closeChannel(id, error: "The user script document was closed.") }
        }
    }
    private func closeChannel(_ id: String, error: String?) {
        guard let channel = channels.removeValue(forKey: id) else { return }
        try? send(channel.owner, packet: ["operation": "disconnect", "id": id, "error": error ?? NSNull()])
        guard let web = channel.frame.webView else { return }
        Task { @MainActor in
            _ = try? await web.callAsyncJavaScript("if(globalThis.__souloUserScriptEndpoint===nonce)globalThis.__souloUserScriptDeliver({operation:'disconnect',id,error});return true;", arguments: ["nonce": channel.nonce, "id": id, "error": error ?? NSNull()], in: channel.frame.info, contentWorld: channel.world)
        }
    }

    private func identify(_ web: WKWebView, nonce: String, world: WKContentWorld, entry: Entry) async throws -> (LocatedFrame, [String: Any]) {
        guard let tab = entry.context.openTabs.compactMap { $0.base as? any WKWebExtensionTab }.first(where: { $0.webView?(for: entry.context) === web }),
              let index = tab.indexInWindow?(for: entry.context) else { throw Self.failure("The user script tab is unavailable.") }
        let identity = try await executionHost.tab(at: index, owner: entry.context)
        guard tab.webView?(for: entry.context) === web, tab.indexInWindow?(for: entry.context) == index,
              let id = identity["id"] as? Int else { throw Self.failure("The user script tab changed.") }
        let frames = try await locatedFrames(target: ["tabId": id, "allFrames": true], entry: entry)
        for frame in frames {
            let value = try? await web.evaluateCompatibleJavaScript("globalThis.__souloUserScriptEndpoint", in: frame.info, contentWorld: world) as? String
            if value == nonce { return (frame, identity) }
        }
        throw Self.failure("The user script document changed.")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        if message.name == "souloUserScriptFrame", message.world.name == driverWorld.name,
           let value = message.body as? String, let separator = value.firstIndex(of: ":") {
            let token = String(value[..<separator]), nonce = String(value[value.index(after: separator)...])
            guard locating[token] != nil, locating[token]!.count < 256, UUID(uuidString: nonce) != nil,
                  message.webView?.configuration.websiteDataStore.isPersistent == true else { replyHandler(nil, "Unknown frame request"); return }
            if locating[token]?[nonce] == nil { locating[token]?[nonce] = message.frameInfo }
            replyHandler(true, nil); return
        }
        guard message.name == "souloUserScript", let name = message.world.name, let configured = worlds[name],
              let entry = entries[configured.owner], let web = message.webView,
              Self.allowed(entry, frame: message.frameInfo, webView: web),
              let packet = message.body as? [String: Any], let operation = packet["operation"] as? String,
              let nonce = packet["nonce"] as? String, UUID(uuidString: nonce) != nil else { replyHandler(nil, "User script permission was denied."); return }
        if operation == "pagehide" {
            for (id, channel) in Array(channels) where channel.owner == configured.owner && channel.nonce == nonce { closeChannel(id, error: "The document was closed.") }
            for (id, pending) in Array(replies) where pending.source.owner == configured.owner && pending.source.nonce == nonce {
                finishReply(id, value: nil, error: Self.failure("The document was closed."))
            }
            replyHandler(true, nil); return
        }
        guard entry.worlds[configured.id]?["messaging"] as? Bool == true,
              ["send", "connect", "post", "disconnect"].contains(operation),
              (try? JSONSerialization.data(withJSONObject: packet).count) ?? Int.max <= 262_144 else { replyHandler(nil, "User script messaging is unavailable."); return }
        if ["post", "disconnect"].contains(operation) {
            guard let id = packet["id"] as? String, let channel = channels[id], channel.owner == configured.owner,
                  channel.nonce == nonce, channel.world.name == name, channel.frame.webView === web else { replyHandler(nil, "The user script port is disconnected."); return }
            if operation == "disconnect" { closeChannel(id, error: nil) }
            else { do { try send(configured.owner, packet: ["operation": "post", "id": id, "value": packet["value"] ?? NSNull()]) } catch { closeChannel(id, error: error.localizedDescription) } }
            replyHandler(true, nil); return
        }
        guard replies.count < 128, channels.count < 128 else { replyHandler(nil, "Too many active user script requests."); return }
        Task { @MainActor [weak self] in
            do {
                guard let self else { throw Self.failure("The user script host was closed.") }
                let (frame, tab) = try await self.identify(web, nonce: nonce, world: message.world, entry: entry)
                guard let current = self.entries[configured.owner], Self.allowed(current, frame: frame.info, webView: web),
                      current.worlds[configured.id]?["messaging"] as? Bool == true else { throw Self.failure("User script messaging permission was revoked.") }
                let receivers = try await self.waitForReceiver(owner: configured.owner, connection: operation == "connect")
                let source = MessageEndpoint(owner: configured.owner, worldID: configured.id, nonce: nonce, frame: frame, world: message.world)
                guard self.allowsMessaging(from: source) else { throw Self.failure("User script messaging permission was revoked.") }
                guard self.replies.count < 128, self.channels.count < 128 else { throw Self.failure("Too many active user script requests.") }
                var origin = URLComponents(); origin.scheme = frame.info.securityOrigin.protocol; origin.host = frame.info.securityOrigin.host
                let port = frame.info.securityOrigin.port
                if port > 0 && !(origin.scheme == "http" && port == 80) && !(origin.scheme == "https" && port == 443) { origin.port = port }
                let sender: [String: Any] = ["id": configured.owner, "url": frame.info.request.url?.absoluteString ?? "", "origin": origin.string ?? "null",
                    "tab": tab, "frameId": frame.frameID, "documentId": frame.documentID, "documentLifecycle": "active", "userScriptWorldId": configured.id]
                if operation == "connect" {
                    guard let id = packet["id"] as? String, UUID(uuidString: id) != nil, self.channels[id] == nil else { throw Self.failure("Invalid user script port.") }
                    self.channels[id] = source
                    do { try self.send(configured.owner, packet: ["operation": "connect", "id": id, "name": packet["name"] as? String ?? "", "sender": sender]) }
                    catch { self.channels[id] = nil; throw error }
                    replyHandler(true, nil)
                } else {
                    let id = UUID().uuidString
                    let deadline = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(15)); guard !Task.isCancelled else { return }
                        self?.finishReply(id, value: nil, error: Self.failure("The user script message timed out."))
                    }
                    self.replies[id] = PendingReply(source: source, reply: { value, error in
                        replyHandler(value, error?.localizedDescription)
                    }, deadline: deadline, receivers: Set(receivers.keys))
                    let request: [String: Any] = ["operation": "send", "id": id, "value": packet["value"] ?? NSNull(), "sender": sender]
                    for (key, receiver) in receivers {
                        receiver.port.sendMessage(request) { [weak self] error in
                            if let error { self?.receiverFinished(key, for: id, error: error) }
                        }
                    }
                }
            } catch { replyHandler(nil, error.localizedDescription) }
        }
    }

    private static func worldBootstrap(owner: String, worldID: String, messaging: Bool) -> String {
        let identity = (try? json(owner)) ?? "\"\"", identifier = (try? json(worldID)) ?? "\"\""
        return #"""
        (()=>{
          if(globalThis.__souloUserScriptEndpoint){if(\#(messaging))globalThis.__souloUserScriptEnableMessaging();return;}
          const then=Function.prototype.call.bind(Promise.prototype.then),stringify=JSON.stringify.bind(JSON),parse=JSON.parse.bind(JSON);
          const post=window.webkit.messageHandlers.souloUserScript.postMessage.bind(window.webkit.messageHandlers.souloUserScript);
          const nonce=crypto.randomUUID(),ports=new Map();let lastError;
          const call=packet=>post({...packet,nonce});
          const clone=value=>parse(stringify(value)??'null');
          const define=(key,value)=>Object.defineProperty(globalThis,key,{value,writable:false,configurable:false});
          define('__souloUserScriptEndpoint',nonce);
          const event=()=>{const set=new Set();return {addListener(fn){if(typeof fn==='function')set.add(fn);},removeListener:fn=>set.delete(fn),hasListener:fn=>set.has(fn),hasListeners:()=>set.size,emit(...args){for(const fn of set)try{fn(...args);}catch(error){console.error(error);}}};};
          const notify=(error,fn,value)=>{lastError=error?{message:String(error?.message??error)}:undefined;try{fn(value);}finally{lastError=undefined;}};
          define('__souloUserScriptDeliver',packet=>{
            const port=ports.get(packet.id);if(!port)return;
            if(packet.operation==='message')port.onMessage.emit(packet.value,port);
            if(packet.operation==='disconnect'){ports.delete(packet.id);port.closed=true;lastError=packet.error?{message:packet.error}:undefined;try{port.onDisconnect.emit(port);}finally{lastError=undefined;}}
          });
          const enable=()=>{
            if(Object.prototype.hasOwnProperty.call(globalThis,'chrome'))return;
            const runtime={id:\#(identity),get lastError(){return lastError;}};
            runtime.sendMessage=function(...args){
              const callback=typeof args.at(-1)==='function'?args.pop():null;
              if(args[0]===runtime.id&&args.length>1)args.shift();
              const pending=(()=>{try{return call({operation:'send',value:clone(args[0])});}catch(error){return Promise.reject(error);}})();
              if(!callback)return pending;
              then(pending,value=>notify(null,callback,value),error=>notify(error,callback,undefined));
            };
            runtime.connect=function(...args){
              if(args[0]===runtime.id)args.shift();
              if(args.length>1||typeof args[0]==='string')throw new Error('User scripts can connect only to their owning extension');
              const options=args[0]||{},id=crypto.randomUUID();let ready;
              const port={name:String(options.name||''),onMessage:event(),onDisconnect:event(),closed:false,
                postMessage(value){if(port.closed)throw new Error('The port is disconnected');const copy=clone(value);then(ready,()=>{if(!port.closed)return call({operation:'post',id,value:copy});}).catch(error=>close(error));},
                disconnect(){if(port.closed)return;ports.delete(id);port.closed=true;then(ready,()=>call({operation:'disconnect',id})).catch(()=>{});}
              };
              const close=error=>{if(!port.closed)globalThis.__souloUserScriptDeliver({operation:'disconnect',id,error:String(error?.message??error)});};
              ports.set(id,port);ready=call({operation:'connect',id,name:port.name});then(ready,()=>{},close);return port;
            };
            define('chrome',Object.freeze({runtime}));define('browser',globalThis.chrome);
          };
          define('__souloUserScriptEnableMessaging',enable);if(\#(messaging))enable();
          addEventListener('pagehide',()=>{call({operation:'pagehide'}).catch(()=>{});});
        })();
        """#
    }

    private static func connectionPolicy(sources: String) -> String {
        #"""
        {
          const sources=\#(sources),NativeURL=URL,origin=location.origin;
          const allowed=value=>{
            if(sources===null)return true;
            let url;try{url=new NativeURL(value,location.href);}catch(_){return false;}
            return sources.some(source=>{
              if(source==="'none'")return false;
              if(source==='*')return ['http:','https:','ws:','wss:'].includes(url.protocol);
              if(source==="'self'")return url.origin===origin;
              if(/^[a-z][a-z0-9+.-]*:$/i.test(source))return url.protocol===source.toLowerCase();
              try{
                const withScheme=source.includes('://')?source:location.protocol+'//'+source;
                const anyPort=withScheme.replace(/:\*(?=\/|$)/,':65535'),pattern=new NativeURL(anyPort);
                const scheme=pattern.protocol===url.protocol||pattern.protocol==='http:'&&url.protocol==='https:'||pattern.protocol==='ws:'&&url.protocol==='wss:';
                const host=pattern.hostname.startsWith('*.')?url.hostname.endsWith(pattern.hostname.slice(1)):url.hostname===pattern.hostname;
                const port=withScheme!==anyPort||pattern.port===url.port;
                const path=pattern.pathname==='/'||pattern.pathname.endsWith('/')&&url.pathname.startsWith(pattern.pathname)||pattern.pathname===url.pathname;
                return scheme&&host&&port&&path;
              }catch(_){return false;}
            });
          };
          if(sources!==null){
            const fail=()=>new DOMException('Blocked by user script connect-src policy','SecurityError');
            if(typeof fetch==='function'){const native=fetch;Object.defineProperty(globalThis,'fetch',{configurable:false,writable:false,value:(input,options)=>allowed(typeof input==='string'||input instanceof NativeURL?String(input):input?.url)?Reflect.apply(native,globalThis,[input,options]):Promise.reject(new TypeError('Blocked by user script connect-src policy'))});}
            if(globalThis.XMLHttpRequest){const native=XMLHttpRequest.prototype.open;Object.defineProperty(XMLHttpRequest.prototype,'open',{configurable:false,writable:false,value:function(method,url,...rest){if(!allowed(url))throw fail();return Reflect.apply(native,this,[method,url,...rest]);}});}
            for(const key of ['WebSocket','EventSource'])if(typeof globalThis[key]==='function'){const Native=globalThis[key];Object.defineProperty(globalThis,key,{configurable:false,writable:false,value:new Proxy(Native,{construct(target,args,newTarget){if(!allowed(args[0]))throw fail();return Reflect.construct(target,args,newTarget);}})});}
            if(typeof navigator.sendBeacon==='function'){const native=navigator.sendBeacon.bind(navigator);Object.defineProperty(navigator,'sendBeacon',{configurable:false,writable:false,value:(url,...args)=>{if(!allowed(url))throw fail();return native(url,...args);}});}
          }
        }
        """#
    }

    private static func worldPolicy(csp: String) -> String {
        let directives = csp.split(separator: ";")
        let fallback = directives.first { $0.split(whereSeparator: { $0.isWhitespace }).first == "default-src" }
        let script = directives.first { $0.split(whereSeparator: { $0.isWhitespace }).first == "script-src" }.map(String.init) ?? fallback.map(String.init) ?? "script-src 'self' 'wasm-unsafe-eval'"
        let connections = directives.first { $0.split(whereSeparator: { $0.isWhitespace }).first == "connect-src" } ?? fallback
        let sources = connections.map { $0.split(whereSeparator: { $0.isWhitespace }).dropFirst().map(String.init) }
        let networkSources = (try? json(sources as Any? ?? NSNull())) ?? "null"
        let blocksTrustedTypes = directives.contains { $0.split(whereSeparator: { $0.isWhitespace }).first == "trusted-types" && $0.contains("'none'") }
        let blocksEval = !script.contains("'unsafe-eval'")
        let blocksWasm = !script.contains("'wasm-unsafe-eval'") && blocksEval
        return """
        if(!globalThis.__souloUserScriptPolicy){
          Object.defineProperty(globalThis,'__souloUserScriptPolicy',{value:true});
          function blocked(){throw new EvalError('Blocked by user script Content Security Policy');}
          \(connectionPolicy(sources: networkSources))
          if(\(blocksEval)){
            for(const fn of [function(){},async function(){},function*(){},async function*(){}])Object.defineProperty(Object.getPrototypeOf(fn),'constructor',{value:blocked,writable:false,configurable:false});
            for(const key of ['eval','Function'])Object.defineProperty(globalThis,key,{value:blocked,writable:false,configurable:false});
            for(const key of ['setTimeout','setInterval']){const native=globalThis[key];Object.defineProperty(globalThis,key,{value:(fn,...args)=>{if(typeof fn!=='function')return blocked();return native(fn,...args);},writable:false,configurable:false});}
          }
          if(\(blocksWasm)&&globalThis.WebAssembly){
            const Module=WebAssembly.Module,instantiate=WebAssembly.instantiate;
            Object.defineProperty(WebAssembly,'instantiate',{value:(input,...args)=>input instanceof Module?instantiate(input,...args):blocked(),writable:false,configurable:false});
            for(const key of ['Module','compile','compileStreaming','instantiateStreaming'])Object.defineProperty(WebAssembly,key,{value:blocked,writable:false,configurable:false});
          }
          for(const key of ['Worker','SharedWorker'])if(key in globalThis)Object.defineProperty(globalThis,key,{value:blocked,writable:false,configurable:false});
          if(\(blocksTrustedTypes)&&globalThis.trustedTypes){
            Object.defineProperty(Object.getPrototypeOf(trustedTypes),'createPolicy',{value:function(){throw new TypeError('Blocked by user script Trusted Types policy');},writable:false,configurable:false});
          }
        }
        """
    }
}

private enum WebExtensionUserScriptsScript {
    static let javaScript = #"""
    (()=>{
      if(typeof chrome.runtime.getManifest!=='function')return;
      const declared=[...(chrome.runtime.getManifest().permissions||[]),...(chrome.runtime.getManifest().optional_permissions||[])];
      if(chrome.userScripts||!declared.includes('userScripts'))return;
      if(typeof document!=='undefined'&&!location.href.startsWith(chrome.runtime.getURL('')))return;
      const call=(operation,values={})=>native({souloCompatibility:1,api:'userScripts',operation,...values});
      const api={execute:injection=>call('execute',{injection}),getScripts:filter=>call('getScripts',{filter:filter||{}}),register:scripts=>call('register',{scripts}),update:scripts=>call('update',{scripts}),
        unregister:filter=>call('unregister',{filter:filter||{}}),configureWorld:properties=>call('configureWorld',{properties}),
        getWorldConfigurations:()=>call('getWorldConfigurations'),resetWorldConfiguration:worldId=>call('resetWorldConfiguration',{worldId:worldId||''})};
      setIfMissing(chrome,'userScripts',api);if(root.browser&&root.browser!==chrome)setIfMissing(root.browser,'userScripts',api);
      const receivers={},channels=new Map();let connection;
      function configure(){if(connection)connection.postMessage({operation:'subscriptions',messages:!!receivers.onUserScriptMessage?.listeners.size,connections:!!receivers.onUserScriptConnect?.listeners.size});}
      function connect(){
        if(connection){configure();return;}
        const port=chrome.runtime.connectNative(host+'.userScripts');connection=port;
        const post=packet=>{try{port.postMessage(packet);}catch(error){console.error(error);}};
        port.onMessage.addListener(packet=>{
          if(packet.operation==='send'){
            let settled=false,waiting=false;
            const reply=value=>{if(!settled){settled=true;post({operation:'reply',id:packet.id,value:value??null});}};
            const fail=error=>{if(!settled){settled=true;post({operation:'reply',id:packet.id,error:String(error?.message??error)});}};
            const listeners=receivers.onUserScriptMessage?.listeners;
            if(!listeners?.size){post({operation:'ignored',id:packet.id});return;}
            for(const listener of listeners){try{
              const response=listener(packet.value,packet.sender,reply);
              if(response===true)waiting=true;
              else if(response&&typeof response.then==='function'){waiting=true;response.then(reply,fail);}
            }catch(error){fail(error);}}
            if(!waiting&&!settled)post({operation:'ignored',id:packet.id});
          }else if(packet.operation==='connect'){
            const listeners=receivers.onUserScriptConnect?.listeners;
            if(!listeners?.size){post({operation:'disconnect',id:packet.id});return;}
            const event=()=>{const listeners=new Set();return {addListener:fn=>listeners.add(fn),removeListener:fn=>listeners.delete(fn),hasListener:fn=>listeners.has(fn),hasListeners:()=>!!listeners.size,emit(...args){for(const fn of listeners)try{fn(...args);}catch(error){console.error(error);}}};};
            const channel={name:packet.name,sender:packet.sender,onMessage:event(),onDisconnect:event(),closed:false,
              postMessage(value){if(channel.closed)throw Error('The port is disconnected');post({operation:'post',id:packet.id,value});},
              disconnect(){if(channel.closed)return;channel.closed=true;channels.delete(packet.id);post({operation:'disconnect',id:packet.id});}
            };
            channels.set(packet.id,channel);for(const listener of listeners)try{listener(channel);}catch(error){console.error(error);}
          }else if(packet.operation==='post'){
            const channel=channels.get(packet.id);if(channel&&!channel.closed)channel.onMessage.emit(packet.value,channel);
          }else if(packet.operation==='disconnect'){
            const channel=channels.get(packet.id);if(channel){channels.delete(packet.id);channel.closed=true;channel.onDisconnect.emit(channel);}
          }
        });
        port.onDisconnect.addListener(()=>{void chrome.runtime.lastError;if(connection===port)connection=null;for(const channel of channels.values()){channel.closed=true;channel.onDisconnect.emit(channel);}channels.clear();});
        configure();
      }
      for(const key of ['onUserScriptMessage','onUserScriptConnect']){
        const listeners=new Set(),event={listeners,addListener(fn){if(typeof fn!=='function')throw TypeError('Listener must be a function');listeners.add(fn);connect();},removeListener(fn){listeners.delete(fn);configure();},hasListener:fn=>listeners.has(fn),hasListeners:()=>!!listeners.size};
        receivers[key]=event;setIfMissing(chrome.runtime,key,event);if(root.browser?.runtime&&root.browser.runtime!==chrome.runtime)setIfMissing(root.browser.runtime,key,event);
      }

    })();
    """#
}

private enum NativeWebExtensionCompatibilityError: LocalizedError {
    case missingPermission(String)
    case unsupportedAPI
    case unsupportedOperation
    case invalidResource
    case audioPlaybackFailed
    case notificationPermissionDenied

    var errorDescription: String? {
        switch self {
        case let .missingPermission(permission): "Extension permission required: \(permission)."
        case .unsupportedAPI: "The requested compatibility API is unsupported."
        case .unsupportedOperation: "The requested compatibility operation is unsupported."
        case .invalidResource: "The extension resource is invalid or unavailable."
        case .audioPlaybackFailed: "The extension audio resource could not be played."
        case .notificationPermissionDenied: "System notification permission was denied."
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// App-owned WebKit primitives. This private context has no publisher code,
/// content scripts, background, external messaging or web-accessible resources.
/// Publisher permissions remain unchanged; all user code is separately checked
/// against its owning context before it enters that owner's isolated world.
@MainActor
@available(iOS 18.4, *)
private final class WebExtensionUserScriptExecutionHost {
    private var context: WKWebExtensionContext?
    private var view: WKWebView?
    private var container: UIView?
    private var directory: URL?
    private var pending: Task<WKWebView, Error>?
    private var facades: [String: (view: WKWebView, container: UIView?)] = [:]
    private var pendingFacades: [String: Task<WKWebView, Error>] = [:]

    private func facade(_ owner: WKWebExtensionContext) async throws -> WKWebView {
        if let value = facades[owner.uniqueIdentifier] { return value.view }
        if let task = pendingFacades[owner.uniqueIdentifier] { return try await task.value }
        let task = Task { @MainActor in
            guard let configuration = owner.webViewConfiguration else { throw URLError(.cancelled) }
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
            var host: UIView?
            if let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow) {
                let container = UIView(frame: web.bounds); container.isUserInteractionEnabled = false; container.accessibilityElementsHidden = true
                container.alpha = 0.01; container.clipsToBounds = true; container.addSubview(web); window.insertSubview(container, at: 0); host = container
            }
            self.facades[owner.uniqueIdentifier] = (web, host)
            web.load(URLRequest(url: owner.baseURL.appendingPathComponent(WebExtensionDownloadsScript.helperFilename)))
            for _ in 0..<150 {
                if (try? await web.evaluateCompatibleJavaScript("document.readyState==='complete'&&typeof globalThis.chrome?.tabs?.query==='function'")) as? Bool == true { return web }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw URLError(.timedOut)
        }
        pendingFacades[owner.uniqueIdentifier] = task; defer { pendingFacades[owner.uniqueIdentifier] = nil }
        do { return try await task.value } catch { remove(owner: owner.uniqueIdentifier); throw error }
    }

    private func document(controller: WKWebExtensionController?) async throws -> WKWebView {
        guard let controller else { throw URLError(.cancelled) }
        if let view, context?.webExtensionController === controller { return view }
        if let pending { return try await pending.value }
        let task = Task { @MainActor in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("extension-script-host-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            self.directory = root
            try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Soulo Script Execution Host", "version": "1.0",
                "permissions": ["scripting", "tabs", "webNavigation"], "host_permissions": ["http://*/*", "https://*/*"]]).write(to: root.appendingPathComponent("manifest.json"))
            try Data("<!doctype html><title>Soulo Script Host</title><body id='soulo-script-host'>".utf8).write(to: root.appendingPathComponent("host.html"))
            let object = try await WKWebExtension(resourceBaseURL: root), context = WKWebExtensionContext(for: object)
            context.uniqueIdentifier = UUID().uuidString
            context.grantedPermissions = Dictionary(uniqueKeysWithValues: object.requestedPermissions.map { ($0, Date.distantFuture) })
            context.grantedPermissionMatchPatterns = Dictionary(uniqueKeysWithValues: object.requestedPermissionMatchPatterns.map { ($0, Date.distantFuture) })
            try controller.load(context); self.context = context
            guard let configuration = context.webViewConfiguration else { throw URLError(.cannotLoadFromNetwork) }
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
            if let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow) {
                let host = UIView(frame: web.bounds); host.isUserInteractionEnabled = false; host.accessibilityElementsHidden = true
                host.alpha = 0.01; host.clipsToBounds = true; host.addSubview(web); window.insertSubview(host, at: 0); self.container = host
            }
            self.view = web; web.load(URLRequest(url: context.baseURL.appendingPathComponent("host.html")))
            for _ in 0..<150 {
                if (try? await web.evaluateCompatibleJavaScript("!!document.getElementById('soulo-script-host')")) as? Bool == true { return web }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw URLError(.timedOut)
        }
        pending = task; defer { pending = nil }
        do { return try await task.value }
        catch { close(); throw error }
    }
    func frames(target: [String: Any], event: String, token: String, owner: WKWebExtensionContext) async throws -> ([[String: Any]], WKWebView) {
        let source = try await facade(owner)
        guard let sourceTab = try await source.callAsyncJavaScript("return await chrome.tabs.get(id);", arguments: ["id": target["tabId"]!], in: nil, contentWorld: .page) as? [String: Any], let index = sourceTab["index"] as? Int,
              let nativeTab = owner.openTabs.compactMap({ $0.base as? any WKWebExtensionTab }).first(where: { $0.indexInWindow?(for: owner) == index }),
              let expectedView = nativeTab.webView?(for: owner) else { throw URLError(.resourceUnavailable) }
        let web = try await document(controller: owner.webExtensionController)
        var translated = target
        guard let internalTab = try await web.callAsyncJavaScript("return (await chrome.tabs.query({currentWindow:true})).find(t=>t.index===index)?.id;", arguments: ["index": index], in: nil, contentWorld: .page) as? Int else { throw URLError(.resourceUnavailable) }
        translated["tabId"] = internalTab
        let results = try await web.callAsyncJavaScript("""
        const metadata=await chrome.webNavigation.getAllFrames({tabId:target.tabId});
        const results=await chrome.scripting.executeScript({target,world:'ISOLATED',func:(name,token)=>{
          const nonce=crypto.randomUUID();dispatchEvent(new CustomEvent(name,{detail:token+':'+nonce}));return {nonce};
        },args:[event,token]});
        return results.map(value=>({...value,documentId:value.documentId||metadata.find(frame=>frame.frameId===value.frameId)?.documentId}));
        """, arguments: ["target": translated, "event": event, "token": token], in: nil, contentWorld: .page) as? [[String: Any]] ?? []
        guard nativeTab.webView?(for: owner) === expectedView, nativeTab.indexInWindow?(for: owner) == index else { throw URLError(.cancelled) }
        return (results, expectedView)
    }
    func tab(at index: Int, owner: WKWebExtensionContext) async throws -> [String: Any] {
        let web = try await facade(owner)
        guard let tab = try await web.callAsyncJavaScript("return (await chrome.tabs.query({currentWindow:true})).find(tab=>tab.index===index);", arguments: ["index": index], in: nil, contentWorld: .page) as? [String: Any] else { throw URLError(.resourceUnavailable) }
        return tab
    }
    func remove(owner: String) {
        pendingFacades.removeValue(forKey: owner)?.cancel()
        if let facade = facades.removeValue(forKey: owner) { facade.view.stopLoading(); facade.container?.removeFromSuperview() }
    }
    func close() {
        for owner in Array(facades.keys) { remove(owner: owner) }
        pending?.cancel(); pending = nil
        view?.stopLoading(); view = nil; container?.removeFromSuperview(); container = nil
        if let context, let controller = context.webExtensionController { try? controller.unload(context) }; context = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }; directory = nil
    }
}

// Parse publisher source as data in a private WebContent process. A parser
// process failure leaves the original worker available to WebKit.
@MainActor
private final class WebExtensionSourceAnalyzer {
    private static let engine: String? = Bundle.main.url(forResource: "acorn-8.15.0", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    private let web: WKWebView
    private let world = WKContentWorld.world(name: "Soulo Extension Source Analysis")
    private let function: String
    private var initialized = false

    init(function: String) throws {
        guard Self.engine != nil else { throw URLError(.fileDoesNotExist) }
        self.function = function
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        self.web = WKWebView(frame: .zero, configuration: configuration)
    }

    func analyze<Value: Sendable>(_ source: String, as type: Value.Type, mode: String = "") async throws -> Value? {
        try Task.checkCancellation()
        let body: String
        if initialized {
            body = "return globalThis.__souloAnalyzeSource(source, mode);"
        } else {
            guard let engine = Self.engine else { throw URLError(.fileDoesNotExist) }
            body = engine + "\n;globalThis.__souloAnalyzeSource = " + function
                + ";return globalThis.__souloAnalyzeSource(source, mode);"
        }
        let value: Value? = try await withCheckedThrowingContinuation { continuation in
            var pending: CheckedContinuation<Value?, Error>? = continuation
            func finish(_ result: Result<Value?, Error>) {
                guard let current = pending else { return }
                pending = nil
                current.resume(with: result)
            }
            let deadline = Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { finish(.failure(URLError(.timedOut))) }
            }
            web.callAsyncJavaScript(body, arguments: ["source": source, "mode": mode], in: nil, in: world) { result in
                deadline.cancel()
                finish(result.map { $0 as? Value })
            }
        }
        initialized = true
        try Task.checkCancellation()
        return value
    }
}

// Keep native listeners, filters and site grants authoritative. This adapter
// supplies the source document for nonblocking events on WebKit versions
// that omit Chrome's initiator field.
private enum WebExtensionRequestEventCompatibility {
    static let javaScript = #"""
    ((api,navigation,retained,wrapMethod)=>{
      if(!api.webRequest)return;
      function addRequestListener(add,owner,args){
        let current=args;
        for(;;){
          try{return Reflect.apply(add,owner,current);}
          catch(error){
            const filter=current[1],patterns=filter?.urls;
            if(!Array.isArray(patterns))throw error;
            // Preserve the native subscription for schemes accepted by this WebKit.
            const unsupported=patterns.find(pattern=>typeof pattern==='string'&&/^wss?:\/\//i.test(pattern)&&String(error).includes(pattern));
            if(!unsupported)throw error;
            const urls=patterns.filter(pattern=>pattern!==unsupported);
            if(!urls.length)throw error;
            current=Array.from(current);current[1]={...filter,urls};
          }
        }
      }
      const pendingOrigins=new Map();
      const transportHeaders=new Set([
        'authorization','cache-control','connection','content-length','host','if-modified-since',
        'if-none-match','if-range','partial-data','pragma','proxy-authorization','proxy-connection',
        'transfer-encoding','x-playback-session-id'
      ]);
      function publisherRequestHeaders(headers){
        return headers?.filter(({name})=>{
          const key=name.toLowerCase();
          return !transportHeaders.has(key)&&!key.startsWith('sec-fetch-');
        });
      }
      function requestOrigin(details){
        const {tabId,frameId,documentId,type}=details;
        if(!Number.isSafeInteger(tabId)||tabId<=0||!Number.isInteger(frameId)||frameId<0||!documentId
          ||type==='main_frame'||type==='sub_frame')return null;
        const key=JSON.stringify([tabId,frameId,documentId]);
        if(pendingOrigins.has(key))return pendingOrigins.get(key);
        const lookup=Promise.resolve().then(async()=>{
          try{
            const frame=await navigation.getFrame({tabId,frameId});
            if(frame?.documentId?.toLowerCase()!==documentId.toLowerCase())return null;
            const source=new URL(frame.url);
            if(source.protocol!=='https:'&&source.protocol!=='http:')return null;
            const allowed=await api.permissions.contains({origins:[source.protocol+'//'+source.hostname+'/*']});
            return allowed?source.origin:null;
          }catch(_){return null;}
          finally{pendingOrigins.delete(key);}
        });
        pendingOrigins.set(key,lookup);
        return lookup;
      }
      for(const name of ['onBeforeRequest','onBeforeSendHeaders','onSendHeaders','onHeadersReceived','onAuthRequired',
        'onBeforeRedirect','onResponseStarted','onCompleted','onErrorOccurred']){
        const event=api.webRequest[name];
        const optionsName=name[0].toUpperCase()+name.slice(1)+'Options';
        const supportsExtraHeaders=api.webRequest[optionsName]?.EXTRA_HEADERS==='extraHeaders';
        if(!event||event.addListener?.__souloRulesetBinding)continue;
        if(!retained.includes(event))retained.push(event);
        if(!navigation?.getFrame||!api.permissions?.contains||!['onBeforeSendHeaders','onSendHeaders','onResponseStarted'].includes(name)){
          wrapMethod(event,'addListener',(add,owner)=>function(...args){return addRequestListener(add,owner,args);});
          continue;
        }
        const listeners=new WeakMap();
        wrapMethod(event,'addListener',(add,owner)=>function(listener,filter,extra){
          if(typeof listener!=='function'||(extra!==undefined&&!Array.isArray(extra))
            ||extra?.some(value=>value==='blocking'||value==='asyncBlocking'))
            return addRequestListener(add,owner,arguments);
          if(listeners.has(listener))return;
          let active=true;
          const usesExtraHeadersFallback=!supportsExtraHeaders&&extra?.includes('extraHeaders');
          const wrapped=details=>{
            // The native transport exposes headers generated by the browser
            // itself. They cannot be replayed by the extension.
            const value=usesExtraHeadersFallback&&Array.isArray(details.requestHeaders)
              ? {...details,requestHeaders:publisherRequestHeaders(details.requestHeaders)} : details;
            if('initiator' in value||value.originUrl||value.documentUrl)return listener(value);
            const origin=requestOrigin(value);
            if(!origin)return listener(value);
            // A nonblocking event cannot change the request. Preserve the
            // listener's lifetime while resolving the exact source document.
            origin.then(source=>{
              if(active)listener(source?{...value,initiator:source}:value);
            }).catch(error=>console.error(error));
          };
          const args=[wrapped,filter];
          if(extra!==undefined)args.push(usesExtraHeadersFallback?extra.filter(value=>value!=='extraHeaders'):extra);
          const result=addRequestListener(add,owner,args);
          listeners.set(listener,{wrapped,cancel:()=>{active=false;}});
          return result;
        });
        wrapMethod(event,'removeListener',(remove,owner)=>function(listener){
          const registration=listeners.get(listener);
          const result=Reflect.apply(remove,owner,[registration?.wrapped||listener]);
          registration?.cancel();
          listeners.delete(listener);
          return result;
        });
        wrapMethod(event,'hasListener',(has,owner)=>function(listener){
          return Reflect.apply(has,owner,[listeners.get(listener)?.wrapped||listener]);
        });
      }
    })
    """#
}

// Badge color remains owned by the native context and the matching browser tab.
private enum WebExtensionActionColorCompatibility {
    static let javaScript = #"""
    ((root,chrome,manifest,native,setIfMissing)=>{
      if(!manifest.action&&!manifest.browser_action)return;
      const colorBytes = color => {
        if (Array.isArray(color)) {
          if (color.length === 4 && color.every(value => Number.isInteger(value) && value >= 0 && value <= 255) && color[3] > 0)
            return Array.from(color);
          throw new TypeError('Expected a non-transparent RGBA color.');
        }
        if (typeof color !== 'string' || !color.trim()) throw new TypeError('Expected a CSS color.');
        const canvas = typeof OffscreenCanvas === 'function' ? new OffscreenCanvas(1, 1) : root.document?.createElement('canvas');
        const drawing = canvas?.getContext('2d');
        if (!drawing) throw new Error('Color parsing is unavailable.');
        // Assign twice to distinguish invalid values from the canvas's current color.
        drawing.fillStyle = '#000000'; drawing.fillStyle = color;
        const first = drawing.fillStyle;
        drawing.fillStyle = '#ffffff'; drawing.fillStyle = color;
        if (first !== drawing.fillStyle) throw new TypeError('Invalid CSS color.');
        drawing.fillRect(0, 0, 1, 1);
        const bytes = Array.from(drawing.getImageData(0, 0, 1, 1).data);
        if (!bytes[3]) throw new TypeError('Expected a non-transparent RGBA color.');
        return bytes;
      };
      const badgeColor = (operation, details, callback) => {
        const message = {souloCompatibility:1,api:'actionBadgeTextColor',operation};
        if (operation === 'set') message.color = colorBytes(details?.color);
        const transform = operation === 'set' ? () => undefined : value => value;
        if (details?.tabId === undefined) return native(message,callback,transform);
        if (!Number.isSafeInteger(details.tabId) || details.tabId < 1) throw new TypeError('Invalid tab ID.');
        if (typeof callback === 'function') {
          chrome.tabs.get(details.tabId, tab => {
            if (chrome.runtime.lastError || !tab) { callback(undefined); return; }
            native({...message,index:tab.index},callback,transform);
          });
          return;
        }
        return chrome.tabs.get(details.tabId).then(tab=>native({...message,index:tab.index},undefined,transform));
      };
      for (const action of new Set([chrome.action,root.browser?.action])) {
        setIfMissing(action,'setBadgeTextColor',(details,callback)=>badgeColor('set',details,callback));
        setIfMissing(action,'getBadgeTextColor',(details,callback)=>typeof details==='function'
          ? badgeColor('get',undefined,details) : badgeColor('get',details,callback));
      }
    })
    """#
}

private enum WebExtensionClassicImports {
    static let javaScript = #"""
        (function(source, mode){
          try {
            if(source.length>8000000)return null;
            const program=acorn.parse(source,{ecmaVersion:'latest',sourceType:'script'});
            const imports=[], accepted=new Set();
            const workerOnly=new Set(['ServiceWorkerGlobalScope','WorkerGlobalScope','skipWaiting','clients','registration','caches','oninstall','onactivate','onfetch']);
            function literal(node){
              if(node.type==='Literal')return node.value;
              if(node.type==='TemplateLiteral'&&!node.expressions.length)return node.quasis[0].value.cooked;
              return null;
            }
            function call(statement){
              const node=statement?.type==='ExpressionStatement'&&statement.expression;
              return node?.type==='CallExpression'&&!node.optional&&node.callee.type==='Identifier'&&node.callee.name==='importScripts' ? node : null;
            }
            // Chrome packages also use a guard for a helper that supplies a global.
            function guardedCall(statement){
              if(statement.type!=='IfStatement'||statement.alternate||statement.consequent.type!=='BlockStatement'||statement.consequent.body.length!==1)return null;
              const test=statement.test;
              if(test.type!=='BinaryExpression'||!['===','=='].includes(test.operator)||test.left.type!=='UnaryExpression'||
                 test.left.operator!=='typeof'||test.left.argument.type!=='Identifier'||test.left.argument.name==='importScripts'||test.right.value!=='undefined')return null;
              return call(statement.consequent.body[0]);
            }
            // Preload only an initial static list. Diagnostics around imports
            // must be observational, including the catch path if a load fails.
            function diagnostic(statement, method, errorName){
              const node=statement?.type==='ExpressionStatement'&&statement.expression;
              if(node?.type!=='CallExpression'||node.optional||node.callee.type!=='MemberExpression'||node.callee.computed||
                 node.callee.object.name!=='console'||node.callee.property.name!==method)return false;
              function plainArgument(arg){
                if(arg.type==='Literal')return typeof arg.value==='string';
                if(arg.type==='BinaryExpression'&&arg.operator==='+')return plainArgument(arg.left)&&plainArgument(arg.right);
                if(errorName)return arg.type==='Identifier'&&arg.name===errorName;
                return arg.type==='NewExpression'&&arg.callee.name==='Date'&&!arg.arguments.length;
              }
              return node.arguments.every(plainArgument);
            }
            function guardedTryCall(statement){
              if(statement?.type!=='TryStatement'||statement.finalizer||statement.block.body.length!==1||
                 statement.handler?.param?.type!=='Identifier'||statement.handler.body.body.length!==1||
                 !diagnostic(statement.handler.body.body[0],'error',statement.handler.param.name))return null;
              const guard=statement.block.body[0];
              if(guard.type!=='IfStatement'||guard.alternate||guard.consequent.type!=='BlockStatement'||guard.consequent.body.length!==1)return null;
              const test=guard.test;
              if(test.type!=='UnaryExpression'||test.operator!=='!'||test.argument.type!=='MemberExpression'||
                 test.argument.optional||test.argument.computed||test.argument.object.name!=='globalThis')return null;
              return call(guard.consequent.body[0]);
            }
            const guardedEntry=mode==='guarded-entry', guardedDependency=mode==='guarded-dependency';
            let statements=program.body;
            if(mode==='loader-only'&&!statements.every(s=>s.type==='EmptyStatement'||s.directive||call(s)))return null;
            if(mode==='cat-catch'){
              const guard=statements.find(s=>!s.directive&&s.type!=='EmptyStatement');
              if(!guard||!guardedCall(guard)||guard.test.left.argument.name!=='G')return null;
            }
            if(mode==='floccus'){
              // The worker imports chunks only outside a document. In a
              // document Floccus instead listens via runtime.onMessage.
              const guard=statements.find(s=>!s.directive&&s.type!=='EmptyStatement');
              const test=guard?.test, left=test?.left, right=test?.right;
              if(guard?.type!=='IfStatement'||guard.alternate||guard.consequent.type!=='BlockStatement'||
                 test?.operator!=='&&'||!['!=','!=='].includes(left?.operator)||left.left.value!=='undefined'||
                 left.right.operator!=='typeof'||left.right.argument.name!=='self'||
                 right?.operator!=='in'||right.left.value!=='importScripts'||right.right.name!=='self')return null;
              for(const statement of guard.consequent.body){
                if(statement.type==='EmptyStatement')continue;
                const node=statement.type==='ExpressionStatement'&&statement.expression;
                if(node?.type!=='CallExpression'||node.optional||node.callee.type!=='MemberExpression'||
                   node.callee.optional||node.callee.computed||node.callee.object.name!=='self'||
                   node.callee.property.name!=='importScripts'||!node.arguments.length)return null;
                for(const arg of node.arguments){
                  const path=literal(arg);
                  if(typeof path!=='string'||!/^(?:\.\/)?(?:[\w-]+\/)*[\w-][\w.-]*\.js$/.test(path))return null;
                  imports.push(path);
                }
              }
              let webpack=false, messages=false, unlocked=false;
              for(const s of statements){
                if(s===guard)continue;
                for(const node of descendants(s)){
                  if(node.type==='ImportExpression'||node.name==='importScripts'||literal(node)==='importScripts'||
                     ['skipWaiting','registration','caches','oninstall','onactivate','onfetch'].includes(node.name))return null;
                  if(node.type==='CallExpression'&&(node.callee.name==='addEventListener'||node.callee.property?.name==='addEventListener')&&
                     !['online','offline','message'].includes(node.arguments[0]?.value))return null;
                  if(node.type==='MemberExpression'&&node.property.name==='webpackChunkfloccus')webpack=true;
                  if(node.type==='CallExpression'&&node.callee.property?.name==='addListener'&&
                     node.callee.object?.property?.name==='onMessage'&&node.callee.object.object?.property?.name==='runtime')messages=true;
                  if(node.type==='MethodDefinition'&&node.key.name==='getUnlocked')unlocked=true;
                }
              }
              return webpack&&messages&&unlocked ? imports : null;
            }
            if(guardedEntry){
              const prefix=statements.find(statement=>!statement.directive&&statement.type!=='EmptyStatement'&&!diagnostic(statement,'log'));
              if(!guardedTryCall(prefix))return null;
              statements=[prefix];
            }
            for(const statement of statements){
              if(statement.directive||statement.type==='EmptyStatement')continue;
              const direct=call(statement), entry=direct||(!accepted.size&&(guardedEntry?guardedTryCall(statement):guardedCall(statement)));
              if(!entry)break;
              if(!entry.arguments.length)return null;
              for(const argument of entry.arguments) {
                const path=literal(argument);
                if(typeof path!=='string'||!/^[A-Za-z0-9_./@+\-]+$/.test(path)||path.startsWith('//'))return null;
                imports.push(path);
              }
              accepted.add(entry.callee);
              if(!direct)break;
            }
            const standalone=imports.length===0;
            // A generated background document has a different URL and
            // cannot deliver service worker events.
            const extraWorkerEvents=new Set(['message','messageerror','push','pushsubscriptionchange','sync','periodicsync',
              'notificationclick','notificationclose','backgroundfetchabort','backgroundfetchclick','backgroundfetchfail',
              'backgroundfetchsuccess','contentdelete','cookiechange']);
            function registrationGuard(test){
              return test?.type==='MemberExpression'&&!test.optional&&!test.computed&&
                test.object.name==='globalThis'&&test.property.name==='registration';
            }
            function* descendants(tree){
              const remaining=[tree];
              while(remaining.length){
                const item=remaining.pop();
                yield item;
                for(const value of Object.values(item)){
                  if(Array.isArray(value)){for(const child of value)if(child?.type)remaining.push(child);}
                  else if(value?.type)remaining.push(value);
                }
              }
            }
            function hasDocumentNotification(guard){
              const createsWorkerNotification=Array.from(descendants(guard.consequent)).some(node=>
                node.type==='CallExpression'&&node.callee.object?.name==='registration'&&node.callee.property?.name==='showNotification');
              if(!createsWorkerNotification)return false;
              const assignments=Array.from(descendants(guard.alternate)).filter(node=>node.type==='AssignmentExpression'&&node.operator==='=');
              return assignments.some(({left,right})=>left.type==='Identifier'&&right.type==='NewExpression'&&right.callee.name==='Notification'&&
                assignments.some(({left:target,right:handler})=>target.type==='MemberExpression'&&!target.computed&&target.object.name===left.name&&
                  target.property.name==='onclick'&&['FunctionExpression','ArrowFunctionExpression'].includes(handler.type)));
            }
            let requiresNotificationFallback=false, hasNotificationFallback=false;
            const queue=[{node:program, inFunction:false, hasRegistration:false}];
            while(queue.length){
              const {node,inFunction,hasRegistration}=queue.pop();
              if(node.type==='Identifier'&&(workerOnly.has(node.name)&&!(hasRegistration&&node.name==='registration')||
                 node.name==='importScripts'&&!accepted.has(node)))return null;
              const value=literal(node);
              if(workerOnly.has(value)||value==='importScripts')return null;
              const stricter=standalone||guardedEntry||guardedDependency;
              if(stricter&&(node.type==='ImportExpression'||
                (node.name==='location'||value==='location')&&!(guardedDependency&&inFunction)||
                (node.type==='Identifier'&&node.name.startsWith('on')&&extraWorkerEvents.has(node.name.slice(2)))))return null;
              if(node.type==='CallExpression'&&node.arguments.length&&
                 (node.callee.name==='addEventListener'||node.callee.property?.name==='addEventListener'||node.callee.property&&literal(node.callee.property)==='addEventListener')){
                const event=literal(node.arguments[0]);
                if(guardedEntry&&event==='notificationclick'&&node.callee.object?.name==='globalThis')requiresNotificationFallback=true;
                else if(['install','activate','fetch'].includes(event)||stricter&&extraWorkerEvents.has(event))return null;
              }
              const insideFunction=inFunction||['FunctionDeclaration','FunctionExpression','ArrowFunctionExpression'].includes(node.type);
              const hasGuard=guardedEntry&&node.type==='IfStatement'&&registrationGuard(node.test)&&node.alternate;
              if(hasGuard&&!hasNotificationFallback)hasNotificationFallback=hasDocumentNotification(node);
              for(const child of Object.values(node)){
                if(Array.isArray(child)){for(const item of child)if(item?.type)queue.push({node:item,inFunction:insideFunction,hasRegistration});}
                else if(child?.type)queue.push({node:child,inFunction:insideFunction,
                  hasRegistration:hasRegistration||!!(hasGuard&&(child===node.test||child===node.consequent))});
              }
            }
            if(requiresNotificationFallback&&!hasNotificationFallback)return null;
            return imports;
          } catch (_) { return null; }
        })
        """#
}

private enum WebExtensionUserScriptParser {
    struct Completion: Sendable { let statement: NSRange; let expression: NSRange }
    private struct Result: Decodable { let ranges: [[Int]]?; let error: String? }

    static func completions(in source: String) async throws -> [Completion] {
        let parser = try await WebExtensionSourceAnalyzer(function: #"""
        (function(source){
          try {
            function completions(node){
              if(!node||node.type==='EmptyStatement')return [];
              if(node.type==='ExpressionStatement'&&!node.directive)
                return [[node.start,node.end,node.expression.start,node.expression.end]];
              if(node.type==='BlockStatement')return completions(node.body.findLast(child=>child.type!=='EmptyStatement'));
              if(node.type==='IfStatement'){
                const yes=completions(node.consequent),no=completions(node.alternate);
                return yes&&no?[...yes,...no]:null;
              }
              return null;
            }
            const last=acorn.parse(source,{ecmaVersion:'latest',sourceType:'script'}).body.at(-1);
            return JSON.stringify({ranges:completions(last)});
          } catch(error) { return JSON.stringify({error:String(error)}); }
        })
        """#)
        guard let value = try await parser.analyze(source, as: String.self) else { return [] }
        let result = try JSONDecoder().decode(Result.self, from: Data(value.utf8))
        if let error = result.error {
            throw NSError(domain: "com.dkluge.Soulo.UserScripts", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
        }
        return (result.ranges ?? []).map {
            Completion(statement: NSRange(location: $0[0], length: $0[1] - $0[0]),
                       expression: NSRange(location: $0[2], length: $0[3] - $0[2]))
        }
    }
}

// The source can be a read-only memory mapping. In-place replacements,
// especially shrinking the file, can fault in Foundation's memmove.
private func writePatchedScript(_ bytes: Data, replacing range: Range<Data.Index>, with text: String, to url: URL) throws {
    var result = Data(capacity: bytes.count - range.count + text.utf8.count)
    result.append(bytes[..<range.lowerBound])
    result.append(contentsOf: text.utf8)
    result.append(bytes[range.upperBound...])
    try result.write(to: url, options: .atomic)
}

enum WebExtensionAdGuardAdapter {
    static let entry = "pages/background.js"

    static func matches(_ manifest: [String: Any]) -> Bool {
        guard manifest["manifest_version"] as? Int == 3,
              manifest["author"] as? String == "Adguard Software Ltd",
              manifest["name"] as? String == "__MSG_name__",
              manifest["short_name"] as? String == "__MSG_short_name__",
              manifest["options_page"] as? String == "pages/options.html",
              (manifest["action"] as? [String: Any])?["default_popup"] as? String == "pages/popup.html",
              let version = manifest["version"] as? String,
              version == "5.6.4.25" || version.range(of: #"^5\.(?:5\.4|6\.[23])\.[0-9]+\z"#, options: .regularExpression) != nil,
              let rules = manifest["declarative_net_request"] as? [String: Any],
              let resources = rules["rule_resources"] as? [[String: Any]] else { return false }
        return resources.contains { $0["id"] as? String == "ruleset_2" }
    }

    static func canHostAsPage(in root: URL, worker: URL, manifest: [String: Any]) -> Bool {
        guard matches(manifest),
              worker.path == root.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(entry).path,
              let bytes = try? Data(contentsOf: worker, options: .mappedIfSafe),
              bytes.count <= 12_000_000,
              bytes.starts(with: "(() => {\nvar __webpack_modules__ = ".utf8) else { return false }
        return !["importScripts(", "skipWaiting(", "clients.claim(", "self.registration", "self.clients",
                 "ServiceWorkerGlobalScope"].contains { bytes.range(of: Data($0.utf8)) != nil }
    }

    static func prepareOptionalAPIs(in file: URL) throws {
        guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe), bytes.count <= 12_000_000 else { return }
        // Only change AdGuard's WebRTC probe. WebKit rejects the Chrome-only
        // permission even when the setting is off. Keep the publisher's denial
        // path for explicit requests and its permission check on supported hosts.
        let check = "await chrome.permissions.contains({ permissions });"
        let probe = "const permissions = StealthService.REQUIRED_PERMISSIONS;\n        const isPermissionGranted = "
        var edits: [(Range<Data.Index>, String)] = []
        if let range = bytes.range(of: Data((probe + check).utf8)) {
            edits.append((range, probe + "!!chrome.privacy && " + check))
        }
        // Preserve the native handler cache flush wherever it exists.
        let call = Data("await browser_polyfill.webRequest.handlerBehaviorChanged();".utf8)
        if let range = bytes.range(of: call),
           bytes.range(of: Data("static async flushMemoryCache()".utf8),
                       in: max(0, range.lowerBound - 100)..<range.lowerBound) != nil {
            edits.append((range, "await browser_polyfill.webRequest.handlerBehaviorChanged?.();"))
        }
        guard !edits.isEmpty else { return }
        var result = Data(capacity: bytes.count + 32)
        var index = bytes.startIndex
        for (range, replacement) in edits.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            result.append(bytes[index..<range.lowerBound])
            result.append(contentsOf: replacement.utf8)
            index = range.upperBound
        }
        result.append(bytes[index...])
        try result.write(to: file, options: .atomic)
    }

    // WebKit does not expose per-ID static overrides on every release. In
    // that case there are none to restore. Never acknowledge an actual edit.
    static let script = #"""
    ;(()=>{
      for (const api of new Set([globalThis.browser, globalThis.chrome])) {
        const dnr=api?.declarativeNetRequest;
        if(!dnr)continue;
        const install=(name,value)=>{
          try{Object.defineProperty(dnr,name,{configurable:true,writable:true,value});}catch(_){}
        };
        if(!dnr.getDisabledRuleIds&&!dnr.updateStaticRules){
          const ids=new Set(api.runtime.getManifest().declarative_net_request?.rule_resources?.map(r=>r.id));
          const check=({rulesetId})=>{if(!ids.has(rulesetId))throw Error('Unknown static ruleset');};
          install('getDisabledRuleIds',async options=>{check(options);return [];});
          install('updateStaticRules',async options=>{
            check(options);
            if([options.enableRuleIds,options.disableRuleIds].some(v=>v!==undefined&&(!Array.isArray(v)||v.length)))
              throw Error('This WebKit version cannot edit individual static rules');
          });
        }
        const update=dnr.updateSessionRules;
        if(typeof update!=='function'||update.__souloAdGuard)continue;
        const unsupported=new Set(['object','csp_report','webtransport','webbundle']);
        // A single unsupported resource or redirect expression rejects the
        // entire batch. Never convert an empty type list into a wildcard.
        async function compatible(options){
          const addRules=[];
          for(const rule of options.addRules){
            const condition=rule?.condition,types=condition?.resourceTypes;
            let next=rule;
            if(Array.isArray(types)&&types.some(t=>unsupported.has(t))){
              const remaining=types.filter(t=>!unsupported.has(t));
              if(!remaining.length)continue;
              next={...rule,condition:{...condition,resourceTypes:remaining}};
            }
            if(rule?.action?.type==='redirect' && condition?.regexFilter && typeof dnr.isRegexSupported==='function'){
              const result=await dnr.isRegexSupported({regex:condition.regexFilter});
              if(result?.isSupported===false)continue;
            }
            addRules.push(next);
          }
          // AdGuard also sends batches containing only unsupported targets.
          // An empty addRules array still lets WebKit apply explicit removals.
          return {...options,addRules};
        }
        let pending=Promise.resolve();
        const wrapped=function(options){
          if(arguments.length!==1||!options||typeof options!=='object'||Array.isArray(options))
            return Reflect.apply(update,dnr,arguments);
          // Removal-only updates must not overtake an asynchronous regex check.
          const result=pending.then(async()=>Reflect.apply(update,dnr,[
            Array.isArray(options.addRules)?await compatible(options):options
          ]));
          pending=result.catch(()=>{});
          return result;
        };
        Object.defineProperty(wrapped,'__souloAdGuard',{value:true});
        install('updateSessionRules',wrapped);
      }
    })();
    """#
}

enum WebExtensionScriptCatAdapter {
    static let workerHash = "648bc2205430fa192ee24f9e599806e632d7d5011aab7f44a78dd08dd58c1e0d"
    private static let previousEdgeHash = "a5307e8b3e60f8481f51e652f9ff8fd2da02218454c6d5931c26fec15e16fbcc"

    // WebKit rejects this entire batch synchronously on the first expression
    // (rule 1100). Keep the manager running without broadening redirects or
    // applying only half of an allow/redirect pair.
    static let installRules = #"""
    async (api,options)=>{
      if(typeof api.isRegexSupported==='function'){
        const regex=options.addRules[0].condition.regexFilter;
        if((await api.isRegexSupported({regex}))?.isSupported===false){
          console.warn('ScriptCat install redirects unavailable: unsupported URL expression');
          return;
        }
      }
      await api.updateSessionRules(options);
    }
    """#

    static func prepare(in root: URL, manifest: inout [String: Any]) throws {
        guard manifest["manifest_version"] as? Int == 3,
              manifest["name"] as? String == "__MSG_scriptcat__"
                || manifest["update_url"] as? String == "https://edge.microsoft.com/extensionwebstorebase/v1/crx" else { return }
        let worker = root.appendingPathComponent("src/service_worker.js")
        guard let data = try? Data(contentsOf: worker, options: .mappedIfSafe) else { return }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard hash == workerHash || hash == previousEdgeHash,
              let source = String(data: data, encoding: .utf8) else { return }

        let options = "{removeRuleIds:[...i.map(e=>e.id),...s.map(e=>e.id)],addRules:[...i,...s]}"
        let original = #"chrome.declarativeNetRequest.updateSessionRules(\#(options),()=>{chrome.runtime.lastError&&console.error("chrome.runtime.lastError in chrome.declarativeNetRequest.updateSessionRules:",chrome.runtime.lastError)})"#
        let legacy = #"Promise.resolve().then(()=>chrome.declarativeNetRequest.updateSessionRules(\#(options))).catch(e=>console.error("chrome.declarativeNetRequest.updateSessionRules:",e))"#
        guard let range = source.range(of: hash == workerHash ? original : legacy) else { return }
        let submit = #"(\#(installRules))(chrome.declarativeNetRequest,\#(options)).catch(e=>console.error(e))"#
        let updated = source.replacingCharacters(in: range, with: submit)
            // WebKit accepts (name, info). These callbacks only inspect
            // runtime.lastError and are misinterpreted as the info argument.
            .replacingOccurrences(of: #",()=>{let e=chrome.runtime.lastError;e&&(console.error("chrome.runtime.lastError in chrome.alarms.create:",e),console.error("Chrome alarm is unable to create. Please check whether limit is reached."))}"#, with: "")
            .replacingOccurrences(of: #",()=>{let e=chrome.runtime.lastError;e&&console.error("chrome.runtime.lastError in chrome.alarms.create:",e)}"#, with: "")
            // The event page has no service-worker clients. Use the publisher's
            // in-page sandbox and request queue, which sends no marker header.
            // https://developer.chrome.com/docs/extensions/reference/api/offscreen
            // https://github.com/scriptscat/scriptcat/releases
            .replacingOccurrences(of: #"if("function"==typeof chrome.offscreen?.createDocument){let n=new OQ"#,
                                  with: #"if(globalThis.clients&&"function"==typeof chrome.offscreen?.createDocument){let n=new OQ"#)
            .replacingOccurrences(of: "let _Z=_K?new _J:", with: "let _Z=(_K||!globalThis.clients)?new _J:")
        try Data(updated.utf8).write(to: worker, options: .atomic)
        if var commands = manifest["commands"] as? [String: Any],
           (commands["_execute_action"] as? [String: Any])?.isEmpty == true {
            commands.removeValue(forKey: "_execute_action")
            if commands.isEmpty { manifest.removeValue(forKey: "commands") }
            else { manifest["commands"] = commands }
        }
    }
}

private enum WebExtensionViolentmonkeyAdapter {
    static func prepare(in root: URL, manifest: [String: Any], generatedScripts: [String]) throws {
        guard let updateURL = manifest["update_url"] as? String,
              ["https://edge.microsoft.com/extensionwebstorebase/v1/crx",
               "https://clients2.google.com/service/update2/crx"].contains(updateURL),
              !FileManager.default.fileExists(atPath: root.appendingPathComponent("get-data.js").path)
        else { return }

        let worker = root.appendingPathComponent("sw.js")
        if let data = try? Data(contentsOf: worker, options: .mappedIfSafe),
           SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
             == "1ad1b29f46fd6a71e8b3fdff1826f550db1290535ec6872d9f7268181f0ce93a",
           let source = String(data: data, encoding: .utf8) {
            // WebKit's document policy still governs CSS. Configure the user
            // script world's supported directives and messaging before using
            // the injector, including a registration saved by an older build.
            // https://developer.chrome.com/docs/extensions/reference/api/userScripts#method-configureWorld
            // https://github.com/violentmonkey/violentmonkey/blob/v2.50.0/src/background/sw.js
            let configure = #"t=O.userScripts;const w={csp:"script-src 'self' 'unsafe-inline' 'unsafe-eval'",messaging:!0};if(!(await t.getWorldConfigurations()).some(e=>!e.worldId&&e.csp===w.csp&&e.messaging===!0))await t.configureWorld(w);!e&&"#
            let oldPolicy = #"t.configureWorld({csp:"script-src 'self' 'unsafe-inline' 'unsafe-eval';style-src * 'unsafe-inline' data: blob:",messaging:!0}),"#
            let updated = source.replacingOccurrences(of: "t=O.userScripts,!e&&", with: configure)
                .replacingOccurrences(of: oldPolicy, with: "")
            try Data(updated.utf8).write(to: worker, options: .atomic)
        }

        let injector = root.appendingPathComponent("injected.js")
        if let data = try? Data(contentsOf: injector, options: .mappedIfSafe),
           SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
             == "427b95e3f309b915a1ea0ce17dd55bd586aa48d047e5a42a92c9a4eb3680292e",
           let source = String(data: data, encoding: .utf8) {
            // The user-script world can initiate messages to its owner. Guard
            // the optional reverse event and reuse the existing browser alias.
            // https://developer.chrome.com/docs/extensions/reference/api/userScripts#messaging
            // https://github.com/violentmonkey/violentmonkey/releases/tag/v2.50.0
            let updated = source.replacingOccurrences(of: "e=i.onMessage,e[ue]=p(e,e[ue])", with: "e=i.onMessage,e&&(e[ue]=p(e,e[ue]))")
                .replacingOccurrences(of: "ve.runtime.onMessage.addListener", with: "ve.runtime.onMessage?.addListener")
                .replacingOccurrences(of: "e.browser=E}const ve=E", with: "e.browser!==E&&(e.browser=E)}const ve=E")
            try Data(updated.utf8).write(to: injector, options: .atomic)
        }

        let commonUI = root.appendingPathComponent("common-ui.js")
        if let data = try? Data(contentsOf: commonUI),
           SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
             == "ec635e5f529003d2f073d7a464ca80bce1b7ce6960c7c37af069a3ffeceeafec",
           let source = String(data: data, encoding: .utf8) {
            // Extension pages on iOS have no navigator.serviceWorker. Send the
            // same command to the publisher's runtime listener with WebKit's
            // own sender identity.
            // https://developer.chrome.com/docs/extensions/reference/api/runtime#method-sendMessage
            let updated = source.replacingOccurrences(of: "s=navigator.serviceWorker,i=", with: "s=navigator.serviceWorker||{},i=")
                .replacingOccurrences(of: "async function u(e,t,n){return d(e,t,a||await i(),n)}",
                                      with: "async function u(e,t,n){return s.ready?d(e,t,a||await i(),n):chrome.runtime.sendMessage({cmd:e,data:t})}")
            try Data(updated.utf8).write(to: commonUI, options: .atomic)
        }

        // The 2.50.0 worker serves get-data.js virtually. On WebKit the
        // publisher's popup and options use their existing message fallback.
        // https://github.com/violentmonkey/violentmonkey/blob/v2.50.0/src/background/sw.js
        let pages = [
            ("popup", "66b5d4bc2fc6e10ea8f1e78f8c81191bb9d0cae6a062fe0c3f2fa2233b116520"),
            ("options", "c46b93f0f434a6c8cede1252aded31fe48a06deeb04a9650392ed9392fa80793")
        ]
        for (name, digest) in pages {
            let page = root.appendingPathComponent(name).appendingPathComponent("index.html")
            guard let source = try? String(contentsOf: page, encoding: .utf8) else { continue }
            // Match the publisher's HTML even when reloading an installed copy.
            let original = generatedScripts.reduce(source) {
                $0.replacingOccurrences(of: "<script src=\"/\($1)\"></script>", with: "")
            }
            guard SHA256.hash(data: Data(original.utf8)).map({ String(format: "%02x", $0) }).joined() == digest else { continue }
            let virtualScript = "<script src=/get-data.js?\(name)></script>"
            try Data(source.replacingOccurrences(of: virtualScript, with: "").utf8).write(to: page, options: .atomic)
        }
    }
}

// Apply compatibility fixes only to the known Edge 8.0 resources. The archive
// itself is untouched, and a changed publisher file is left to its own version.
// https://microsoftedge.microsoft.com/addons/detail/simple-gesture/hfhdokhgdkcaebhjdblfgafnimchimkd
private enum WebExtensionSimpleGestureAdapter {
    static func prepare(in root: URL, manifest: [String: Any]) throws {
        guard manifest["update_url"] as? String == "https://edge.microsoft.com/extensionwebstorebase/v1/crx"
        else { return }

        let content = root.appendingPathComponent("content.js")
        if let source = verifiedSource(at: content, hashes: [
            "f396557fc84f259afd482dbb421ed2d751dd339d69e1671f0b418262a2f1956a",
            "04ed75f4046ee5143237c267ca1ecaef1dbceea1d74609a33a3282ac49656af9",
            "ceb2e09cc8f8a9814f753c9fd44b1b664332f9c404bac287dafd7dd57538c20a"
        ]) {
            // In quirks-mode documents WebKit scrolls the BODY, even when
            // touch recognition succeeds and documentElement has a scrollTo.
            var corrected = source.replacingOccurrences(
                of: "t = t && t.tagName !== 'BODY' ? t : document.documentElement;",
                with: "t = t && t.tagName !== 'BODY' ? t : (document.scrollingElement || document.documentElement);"
            )
            if !corrected.contains("message?.souloSimpleGestureRefresh") {
                corrected = corrected.replacingOccurrences(of: "\tawait SimpleGesture.loadIni();", with: """
                \tawait SimpleGesture.loadIni();
                \tbrowser.runtime.onMessage.addListener(message => {
                \t\tif (typeof message?.souloSimpleGestureRefresh === 'number') {
                \t\t\treturn SimpleGesture.loadIni(message.souloSimpleGestureRefresh);
                \t\t}
                \t});
                """)
            }
            // A quick double tap can finish before the 200 ms hint even creates
            // its view. Cancel the timer before hide()'s visibility checks.
            corrected = corrected.replacingOccurrences(
                of: "if (!toast.div) return;\n\t\t\tif (!toast.isVisible) return;\n\t\t\tclearTimeout(toast.timer);",
                with: "clearTimeout(toast.timer);\n\t\t\tif (!toast.div || !toast.isVisible) return;"
            )
            // Reading a custom command name can finish after touchend, cancel,
            // or a new stroke. Never use the next gesture's arrows or hide its hint.
            corrected = corrected.replacingOccurrences(of: "if (await toast.setCurrentGesture()) {", with: """
            if (!arrows) return;
            \t\t\tconst stroke = arrows, count = stroke.length;
            \t\t\tconst current = () => arrows === stroke && stroke.length === count;
            \t\t\tconst ready = await toast.setCurrentGesture(current);
            \t\t\tif (!current()) return;
            \t\t\tif (ready) {
            """).replacingOccurrences(of: "async setCurrentGesture() {", with: "async setCurrentGesture(current) {")
                .replacingOccurrences(of: "const s = await suggestGestures(list, g?.cmd, input);",
                                      with: "const s = await suggestGestures(list, g?.cmd, input, current);\n\t\t\tif (!current()) return false;")
                .replacingOccurrences(of: "const suggestGestures = async (list, cmd, input) =>",
                                      with: "const suggestGestures = async (list, cmd, input, current) =>")
                .replacingOccurrences(of: "const name = await gestureName(v);",
                                      with: "const name = await gestureName(v);\n\t\t\tif (!current()) return;")
                .replacingOccurrences(of: "if (SimpleGesture.ini.toast) await toast.showGesture(false);", with: """
                const held = arrows, length = held.length;
                \t\t\tif (SimpleGesture.ini.toast) await toast.showGesture(false);
                \t\t\tif (arrows !== held || held.length !== length) return;
                """)
            try Data(corrected.utf8).write(to: content, options: .atomic)
        }

        let background = root.appendingPathComponent("background.js")
        if var source = verifiedSource(at: background, hashes: [
            "2b877af59e7e057c64d411a31dcbc4ec9a2e360f56be45dbbb49a1d63d0fdb84",
            "5f77cd41b723d97cdbaf65befc261c88416680b60ea0b989fc13933eb5ab94fe",
            "1d1c61e1b84fb23f4cb4e04e0e129c81fe9e42ccfa69025288641497d3312d76"
        ]) {
            if let start = source.range(of: "\t\t\tif (matchType === 'domain') {"),
               let end = source.range(of: "\t\t\texec.closeIf(arg, tab => tab.url === arg.tab.url);") {
                // Parse URL boundaries before the publisher collects IDs for its existing confirmation.
                source.replaceSubrange(start.lowerBound..<end.lowerBound, with: matchingModes + "\n")
            }
            // Keep bookmarklets on the publisher's existing, permission-checked script path.
            source = source.replacingOccurrences(of: "exec.executeScript({ tabId: arg.tab.id, code: script });",
                                                with: "await exec.executeScript({ tab: arg.tab, code: script });")
            // Soulo already delays loading tabs created with active:false. The
            // destination can load directly on selection, even before a
            // publisher placeholder would receive its first visibility event.
            source = source.replacingOccurrences(of: "const decorateUrl = arg => (arg.discarded ? 'modules/discarded.html?' : '') + arg.url;",
                                                with: "const decorateUrl = arg => arg.url;")
            // Commit the deletion before the publisher reloads the main document.
            source = source.replacingOccurrences(of: "\t\t\t\tchrome.declarativeNetRequest.updateSessionRules(",
                                                with: "\t\t\t\tawait chrome.declarativeNetRequest.updateSessionRules(")
            source = source.replacingOccurrences(of: "const rules = {\n\t\t\t\t\taddRules:",
                                                with: "const rules = {\n\t\t\t\t\tremoveRuleIds: [ID],\n\t\t\t\t\taddRules:")
            // Deliver custom actions from the publisher's background context so
            // they also work on a tab that has no injected gesture script.
            source = source.replacingOccurrences(of: externalGestureDelivery,
                                                with: "await browser.runtime.sendMessage(c.extensionId, msg);")
            let originalHandler = "import(browser.runtime.getURL('/modules/externalMessageHandler.js'))"
                + "\n\t\t\t.then(mod => mod.handler(msg, sender, callback));\n\t\treturn true;"
            let handler = "return import(browser.runtime.getURL('/modules/externalMessageHandler.js'))"
                + "\n\t\t\t.then(mod => mod.handler(msg, sender));"
            source = source.replacingOccurrences(of: originalHandler, with: handler)
            // Activation also fires for blank tabs and extension settings.
            // Only an already running content script needs a refresh.
            if let start = source.range(of: "\tconst reloadIni = tabId => {"),
               let end = source.range(of: "\t// and For switch to last tab") {
                source.replaceSubrange(start.lowerBound..<end.lowerBound, with: """
                \tconst reloadIni = tabId => {
                \t\tif (!Number.isInteger(tabId) || tabId < 0) return;
                \t\tbrowser.tabs.sendMessage(tabId, { souloSimpleGestureRefresh: iniTimestamp }).catch(() => {});
                \t};

                """)
            }
            try Data(source.utf8).write(to: background, options: .atomic)
        }

        let external = root.appendingPathComponent("modules/externalMessageHandler.js")
        if var source = verifiedSource(at: external, hashes: ["cb3dc43d7f9821843ee2a1dc3a7b85f1e6563ad22b969dd75d1a01db534f7990"]) {
            source = source.replacingOccurrences(of: "handler = async (msg, sender, callback) => {",
                                                with: "handler = async (msg, sender) => {")
            source = source.replacingOccurrences(of: "const r = f && await f(arg);\n\tcallback(r);",
                                                with: """
                                                if (!f) return;
                                                if (arg.command !== 'register' && arg.command !== 'delete') return f(arg);
                                                const next = updates.then(() => f(arg));
                                                updates = next.catch(() => {});
                                                return next;
                                                """)
            source = source.replacingOccurrences(of: "export const handler =", with: "let updates = Promise.resolve();\n\nexport const handler =")
            source = source.replacingOccurrences(of: "#${arg.excludeId}`", with: "#${arg.id}`")
            source = source.replacingOccurrences(of: "SimpleGesture.doCommand(", with: "SimpleGesture.doCmd(")
            source = source.replacingOccurrences(of: "\t\tbrowser.scripting.executeScript(",
                                                with: "\t\treturn browser.scripting.executeScript(")
            source = source.replacingOccurrences(of: "\tbrowser.storage.local.set({ simple_gesture_exdata });",
                                                with: "\tawait browser.storage.local.set({ simple_gesture_exdata });")
            // Publish the registered action and the index entry together.
            source = source.replacingOccurrences(of: "await saveExData(exData);\n\t\tconst details = {};",
                                                with: "const details = {simple_gesture_exdata: exData};")
            try Data(source.utf8).write(to: external, options: .atomic)
        }
    }

    private static func verifiedSource(at file: URL, hashes: Set<String>) -> String? {
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size < 32_768,
              let data = try? Data(contentsOf: file),
              hashes.contains(SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static let externalGestureDelivery = [
        "browser.scripting.executeScript({",
        "\t\t\t\t\ttarget: { tabId: arg.tab.id },",
        "\t\t\t\t\targs: [c.extensionId, msg],",
        "\t\t\t\t\tfunc: (id, msg) => {",
        "\t\t\t\t\t\tbrowser.runtime.sendMessage(id, msg)",
        "\t\t\t\t\t\t\t.catch(e => { alert(e.message); });",
        "\t\t\t\t\t}",
        "\t\t\t\t}).catch(e => { console.log(e.message); });"
    ].joined(separator: "\n")

    private static let matchingModes = #"""
                if (matchType === 'domain' || matchType === 'contextRoot') {
                    const parse = value => {
                        try {
                            const url = new URL(value);
                            if (url.protocol === 'http:' || url.protocol === 'https:') return url;
                        } catch (_) {}
                        return null;
                    };
                    const current = parse(arg.tab.url);
                    if (current) {
                        const contextRoot = current.pathname.split('/')[1];
                        exec.closeIf(arg, tab => {
                            const candidate = parse(tab.url);
                            return candidate?.origin === current.origin &&
                                (matchType === 'domain' || candidate.pathname.split('/')[1] === contextRoot);
                        });
                        return;
                    }
                }
    """#

}

/// Source lifecycle integration for the unmodified FastStream package. The
/// public WebExtension API remains generic; this adapter only connects the
/// publisher's existing source API to a site's same-document video changes and
/// media already loaded from the browser cache.
enum WebExtensionFastStreamSourceAdapter {
    static func source(in root: URL) -> String {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("player/FastStreamClient.mjs").path),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("player/VideoSource.mjs").path) else { return "" }
        return javaScript
    }
    static let javaScript = #"""
    ;(()=>{
      const api=globalThis.chrome||globalThis.browser,core=globalThis.__souloFrameMessagingCore;
      if(!api?.runtime||!core||globalThis.__souloFastStreamSourceLifecycle)return;
      Object.defineProperty(globalThis,'__souloFastStreamSourceLifecycle',{value:true});
      // FastStream switches off by calling tabs.reload. Only a reload by
      // this extension may carry the previous audio state into a new document.
      if(api.tabs?.reload && (typeof document==='undefined'||core.ownURL(location.href))){
        const audio=new Map(),reload=api.tabs.reload.bind(api.tabs);
        Object.defineProperty(api.tabs,'reload',{configurable:true,writable:true,value:function(id,...args){
          const item=audio.get(id);
          if(item)item.expires=Date.now()+15000;
          return reload(id,...args);
        }});
        api.tabs.onRemoved?.addListener(id=>audio.delete(id));
        core.add((message,sender,reply)=>{
          if(!core.protocol(message)||sender?.id!==api.runtime.id||sender.frameId!==0||!/^https?:/.test(sender.url||''))return;
          const id=sender.tab?.id;if(!Number.isSafeInteger(id))return;
          if(message.kind==='coveredAudio'){
            audio.delete(id);
            const {source,volume,defaultMuted}=message;
            if(typeof source==='string'&&source.length<=8192&&/^https?:/.test(source)&&volume>0&&volume<=1){
              if(audio.size>=64)audio.delete(audio.keys().next().value);
              audio.set(id,{page:sender.url,source,volume,defaultMuted,expires:0});
            }
            reply(true);
          }else if(message.kind==='takeReloadAudio'){
            const item=audio.get(id);audio.delete(id);
            reply(item && item.expires>Date.now() && item.page===sender.url ? item : null);
          }
        });
      }
      if(typeof document==='undefined')return;
      if(core.ownURL(location.href)&&location.pathname.endsWith('/player/index.html')){
        Object.defineProperty(globalThis,'__souloNativeMediaSource',{value:video=>{
          const client=globalThis.fastStream,source=client?.source;
          if(!source||client.player?.getVideo?.()!==video)return null;
          const url=new URL(source.url,location.href);if(!/^https?:$/.test(url.protocol))return null;
          const referrer=Object.entries(source.headers||{}).find(([key])=>key.toLowerCase()==='referer')?.[1]||'';
          const mode=String(source.mode||'');
          return {url:url.href,referrer,mime:mode.includes('hls')?'application/vnd.apple.mpegurl':mode.includes('dash')?'application/dash+xml':''};
        }});
        let revision=0;
        core.applyMediaSource=async message=>{
          const current=++revision,until=Date.now()+8000;
          while(!globalThis.fastStream?.setSource&&current===revision&&Date.now()<until)await new Promise(resolve=>setTimeout(resolve,40));
          const client=globalThis.fastStream;if(current!==revision||typeof client?.setSource!=='function')return {handled:false};
          if(client.source?.url===message.url)return {handled:true};
          const [{VideoSource},{URLUtils},{PlayerModes}]=await Promise.all([
            import(api.runtime.getURL('player/VideoSource.mjs')),import(api.runtime.getURL('player/utils/URLUtils.mjs')),import(api.runtime.getURL('player/enums/PlayerModes.mjs'))
          ]);
          if(current!==revision)return {handled:false};
          const previous=client.source,mode=URLUtils.getModeFromExtension(URLUtils.get_url_extension(message.url))||PlayerModes.ACCELERATED_MP4;
          let headers={};try{if(previous&&new URL(previous.url).origin===new URL(message.url).origin)headers={...previous.headers};}catch(_){}
          const source=new VideoSource(message.url,headers,mode);
          await client.setSource(source);
          if(current===revision&&message.play)try{await client.play();}catch(_){}
          return {handled:current===revision};
        };
        return;
      }
      if(!/^https?:$/.test(location.protocol))return;
      const watched=new Map(),reported=new Set();let pending=false,needsSourceCheck=false;
      // Some sites mute on pause when their player is covered. Restore only
      // the same source that was audible before FastStream took its place.
      const coveredAudio=new WeakMap();
      const audioSource=video=>video.currentSrc||video.src||url(video);
      const topFrame=window===window.top && !!core.request;
      let reloadAudio=null;
      function restoreAudio(video,old){
        if(!old.source||old.source!==audioSource(video)||video.defaultMuted!==old.defaultMuted)return false;
        if(video.muted)video.muted=false;
        if(video.volume===0)video.volume=old.volume;
        return true;
      }
      function restoreReloadAudio(video){
        if(!reloadAudio||!video.isConnected||video.readyState<1)return;
        if(Date.now()>=reloadAudio.expires || restoreAudio(video,reloadAudio))reloadAudio=null;
      }
      if(topFrame && (performance.getEntriesByType('navigation')[0]?.type==='reload'||performance.navigation?.type===1)){
        let interacted=false;
        const cancel=event=>{if(event.isTrusted){interacted=true;reloadAudio=null;}};
        core.request(core.packet('takeReloadAudio',{})).then(old=>{
          if(!old||interacted||old.expires<=Date.now())return;
          reloadAudio=old;
          for(const video of watched.keys())restoreReloadAudio(video);
        }).catch(()=>{});
        addEventListener('pointerdown',cancel,{once:true,capture:true});
      }
      function rememberAudio(video,state){
        if(!video.paused && !video.muted && video.volume>0){
          state.audible={source:audioSource(video),volume:video.volume,defaultMuted:video.defaultMuted};
        }else if(video.muted||video.volume===0)state.audible=null;
      }
      function updateReplacement(video,state){
        const old=coveredAudio.get(video);
        if(!old||!video.isConnected||old.frame.isConnected)return;
        coveredAudio.delete(video);
        restoreAudio(video,old);
        if(topFrame)core.request(core.packet('coveredAudio',{})).catch(()=>{});
        state.audible=null;
      }
      const owns=frame=>core.ownURL(frame.src)||frame.src.startsWith('webkit-masked-url:');
      function hasReplacement(video){
        for(let node=video,depth=0;node&&node!==document.body&&depth<8;node=node.parentElement,depth++){
          const parent=node.parentElement;if(!parent)break;
          const frames=Array.from(parent.children).filter(child=>child.tagName==='IFRAME'&&owns(child));
          if(frames.length)return frames.length===1;
        }
        return false;
      }
      function url(video){
        const value=video.getAttribute('src')||video.querySelector('source[src]')?.getAttribute('src');
        if(!value)return null;try{const result=new URL(value,location.href);return ['http:','https:'].includes(result.protocol)&&!result.username&&!result.password?result.href:null;}catch(_){return null;}
      }
      function mediaURL(value){
        if(!value)return null;
        try{const target=new URL(value,location.href);return /^https?:$/.test(target.protocol)&&!target.username&&!target.password?target:null;}catch(_){return null;}
      }
      function cachedSource(video){
        const direct=mediaURL(video.currentSrc||url(video)||'');
        if(direct&&/\.(m3u8|mp4)$/i.test(direct.pathname))return direct;
        // MTYY 189491-1-1 embeds an MSE player. A cached playlist can be
        // visible in this frame's timings without a new webRequest event.
        if(!video.currentSrc.startsWith('blob:')||!/(^|\.)mtyy5\.com$/i.test(location.hostname))return null;
        const found=new Map();
        for(const entry of performance.getEntriesByType('resource')){
          if(!['fetch','xmlhttprequest'].includes(entry.initiatorType)||entry.responseStatus>=400)continue;
          const target=mediaURL(entry.name);
          if(target&&/\.m3u8$/i.test(target.pathname))found.set(target.href,target);
        }
        const [first,...variants]=found.values();
        if(!first)return null;
        const directory=first.pathname.slice(0,first.pathname.lastIndexOf('/')+1);
        if(variants.length&&(!/^\/[^/].+\/$/.test(directory)||variants.some(target=>
          target.origin!==first.origin||!target.pathname.startsWith(directory)||!target.pathname.slice(directory.length).includes('/'))))return null;
        return first;
      }
      function reportObservedMedia(){
        const candidates=[...watched.keys()].filter(video=>{
          if(!video.isConnected||video.readyState===0)return false;
          const {width,height}=video.getBoundingClientRect();return width>=32&&height>=32&&!hasReplacement(video);
        });
        if(candidates.length!==1||reported.size>=32)return;
        const video=candidates[0],target=cachedSource(video);
        if(!target||reported.has(target.href))return;
        reported.add(target.href);
        core.request(core.packet('checkObservedMediaAccess',{url:target.href})).then(allowed=>{
          if(allowed!==true)return;
          if(!video.isConnected||hasReplacement(video)||cachedSource(video)?.href!==target.href){reported.delete(target.href);return;}
          return core.request({type:'DETECTED_SOURCE',url:target.href,ext:target.pathname.split('.').pop().toLowerCase()});
        }).catch(()=>reported.delete(target.href));
      }
      function flush(){
        pending=false;
        for(const[video,state]of watched){
          if(!video.isConnected){state.observer.disconnect();watched.delete(video);continue;}
          if(coveredAudio.has(video))updateReplacement(video,state);
          const next=url(video);if(!next||next===state.url)continue;
          if(coveredAudio.has(video) && topFrame)core.request(core.packet('coveredAudio',{})).catch(()=>{});
          if(!hasReplacement(video)){state.url=next;continue;}
          state.url=next;
          core.request(core.packet('mediaSourceChanged',{url:next,play:state.play||!video.paused})).catch(()=>{});
          state.play=false;
        }
        if(needsSourceCheck){needsSourceCheck=false;reportObservedMedia();}
      }
      function schedule(){if(!pending){pending=true;setTimeout(flush,120);}}
      function scheduleSourceCheck(){needsSourceCheck=true;schedule();}
      function watch(video){
        if(watched.has(video))return;
        if(watched.size>=32){for(const[old,state]of watched)if(!old.isConnected){state.observer.disconnect();watched.delete(old);}}
        if(watched.size>=32)return;
        const observer=new MutationObserver(scheduleSourceCheck);observer.observe(video,{attributes:true,attributeFilter:['src'],childList:true,subtree:true});
        const state={url:url(video),play:!video.paused,observer};
        watched.set(video,state);
        restoreReloadAudio(video);
        rememberAudio(video,state);
        if(coveredAudio.has(video))updateReplacement(video,state);
        scheduleSourceCheck();
      }
      function scan(node){if(node.nodeType!==1&&node.nodeType!==9)return;if(node.tagName==='VIDEO')watch(node);for(const video of node.querySelectorAll('video'))watch(video);}
      const observer=new MutationObserver(entries=>{
        for(const entry of entries)for(const node of entry.addedNodes){
          scan(node);
          if(node.tagName!=='IFRAME'||!owns(node))continue;
          for(const[video,state]of watched){
            if(!state.audible||coveredAudio.has(video))continue;
            // FastStream inserts before the original, replaces it, or overlays the whole page.
            if(entry.nextSibling?.contains(video)||Array.from(entry.removedNodes).some(root=>root.contains(video))||
                (entry.target===document.body&&!entry.nextSibling&&watched.size===1)){
              coveredAudio.set(video,{...state.audible,frame:node});
              if(topFrame)core.request(core.packet('coveredAudio',state.audible)).catch(()=>{});
            }
          }
        }
        schedule();
      });
      observer.observe(document,{childList:true,subtree:true});
      addEventListener('play',({target:video})=>{
        const state=watched.get(video);if(!state)return;
        // A site can restart the original synchronously before the batched scan.
        if(coveredAudio.has(video))updateReplacement(video,state);
        state.play=true;scheduleSourceCheck();
      },true);
      for(const event of ['loadedmetadata','loadstart','emptied'])addEventListener(event,value=>{if(value.target?.tagName==='VIDEO'){watch(value.target);scheduleSourceCheck();}},true);
      for(const event of ['loadedmetadata','playing','volumechange'])addEventListener(event,({target:video})=>{
        const state=watched.get(video);if(!state||coveredAudio.has(video))return;
        restoreReloadAudio(video);
        rememberAudio(video,state);
      },true);
      addEventListener('DOMContentLoaded',()=>scan(document),{once:true});scan(document);
    })();
    """#
}

private enum WebExtensionFloccusAdapter {
    // Only the publisher's guarded worker and matching webpack chunks may
    // become a document background. No assumption about UI paths or version.
    static let chunkMarker = "webpackChunkfloccus"
    static let stylesheetName = "__soulo_floccus_layout.css"

    private static func supportsBookmarks(_ manifest: [String: Any]) -> Bool {
        let permissions = Set(manifest["permissions"] as? [String] ?? [])
        return manifest["manifest_version"] as? Int == 3 && permissions.isSuperset(of: ["bookmarks", "storage"])
    }

    static func matches(_ manifest: [String: Any], worker: URL) -> Bool {
        guard supportsBookmarks(manifest) else { return false }
        // A localized manifest need not use the publisher's English title.
        if manifest["name"] as? String == "floccus bookmarks sync" { return true }
        guard let bytes = try? Data(contentsOf: worker, options: .mappedIfSafe) else { return false }
        return bytes.range(of: Data(chunkMarker.utf8)) != nil
    }

    static func isPrepared(in root: URL, manifest: [String: Any]) -> Bool {
        guard supportsBookmarks(manifest),
              (manifest["background"] as? [String: Any])?["page"] as? String != nil else { return false }
        return manifest["name"] as? String == "floccus bookmarks sync"
            || FileManager.default.fileExists(atPath: root.appendingPathComponent(stylesheetName).path)
    }

    static func prepareLayout(in root: URL, file: URL) throws {
        guard ["html", "htm"].contains(file.pathExtension.lowercased()),
              var html = try? String(contentsOf: file, encoding: .utf8),
              html.range(of: #"<div\b[^>]*\bid\s*=\s*["']app["']"#, options: [.caseInsensitive, .regularExpression]) != nil,
              html.range(of: "</head>", options: .caseInsensitive) != nil else { return }
        let name = stylesheetName
        let stylesheet = root.appendingPathComponent(name)
        let css = Data("""
        html { height: auto; min-height: 100%; overflow-y: auto !important; scroll-behavior: auto; }
        body { margin: 0; min-height: 100dvh !important; overflow: visible !important; }
        #app .v-application--wrap {
            min-height: 100dvh !important; overflow: visible;
            -webkit-backface-visibility: visible; backface-visibility: visible;
        }
        #app .v-application--wrap > :is(.v-main, .v-content) {
            flex: 1 0 auto; min-width: 0; padding-bottom: 52px !important;
            overflow: visible; touch-action: pan-y;
        }
        #app .v-application--wrap > .v-footer {
            position: fixed !important; inset: auto 0 0 !important; width: 100%;
        }
        #app .v-stepper__header { height: auto; min-height: 52px; }
        @media (max-width: 520px) {
            #app .v-stepper__content { padding: 16px 14px; }
        }
        #app .v-card:has(.account-card__footer) {
            --surface: #f0f4fa; --ink: #31465e; --accent: #1268cb;
            --line: rgba(84, 109, 142, .17); --error: #b23239;
            border: 1px solid var(--line); border-radius: 18px; box-shadow: none;
        }
        #app .theme--dark.v-card:has(.account-card__footer) {
            --surface: #2c3541; --ink: #e1ecfa; --accent: #2577d4; --error: #ffa7a2;
        }
        #app .account-card__header {
            flex-direction: row !important; align-items: center; gap: 6px; overflow-wrap: anywhere;
        }
        #app .account-card__header > .col { min-width: 0; }
        #app .account-card__statusColumn { flex: 0 0 auto; width: auto; max-width: 45%; }
        #app .account-card__statusColumn > div.pa-3 { padding: 4px 0 !important; font-weight: 500 !important; }
        #app .v-card:has(.account-card__footer) .v-alert {
            border-radius: 12px; margin-bottom: 4px; padding: 10px 12px !important; overflow-wrap: anywhere;
        }
        #app .v-card:has(.account-card__footer) .v-alert.error--text {
            color: var(--error) !important; border: 0; background: rgba(226,63,71,.08) !important;
        }
        #app .v-alert__content:has(> .v-btn.float-end) {
            display: flex; flex-wrap: wrap; align-items: stretch; column-gap: 6px; min-width: 0;
        }
        #app .v-alert__content:has(> .v-btn.float-end)::before {
            content: ""; order: 1; flex: 0 0 100%; margin-top: 4px;
        }
        #app .v-alert__content > .v-btn.float-end {
            order: 2; flex: 1 1 auto; float: none !important; padding: 6px 8px; margin: 6px 0 0 !important;
            min-width: 0; max-width: 100%; height: auto; min-height: 36px;
            border-radius: 9px; box-shadow: none; text-transform: none; font-size: 12px; letter-spacing: normal;
        }
        #app .v-alert__content > .v-btn.float-end.error {
            background: rgba(215,54,62,.09) !important; color: var(--error) !important;
        }
        #app .account-card__footer {
            display: grid; grid-template-columns: minmax(0,1fr) minmax(0,1.85fr); gap: 8px;
            padding-top: 4px;
        }
        #app .account-card__footer .account-card__actions {
            display: grid !important; grid-template-columns: 1fr 1fr 1.35fr; gap: 8px;
        }
        #app .account-card__footer .v-btn {
            width: 100%; min-width: 0; margin: 0 !important; padding: 6px 4px;
            min-height: 44px; height: auto; border-radius: 12px;
            background: var(--surface); color: var(--ink); box-shadow: none;
            font-size: 14px; letter-spacing: normal; text-transform: none;
        }
        #app .account-card__footer .v-btn.primary:not(.v-btn--disabled) {
            color: white; background: var(--accent) !important;
        }
        #app .account-card__footer .v-btn__content, #app .v-alert__content > .float-end .v-btn__content {
            white-space: normal; overflow-wrap: anywhere; min-width: 0; line-height: 1.3;
        }
        #app .account-card__options .v-icon { margin-inline-end: 4px; }
        @media (max-width: 330px) {
            #app .account-card__footer { grid-template-columns: 1fr; }
        }
        #soulo-floccus-log {
            color-scheme: light dark; color: CanvasText; background: Canvas; width: min(92vw,680px);
            border: 0; border-radius: 18px; padding: 14px; max-height: 86dvh; overflow: hidden;
        }
        #soulo-floccus-log::backdrop { background: rgba(10,26,50,.36); }
        #soulo-floccus-log header { display: flex; flex-wrap: wrap; gap: 6px; align-items: center; }
        #soulo-floccus-log strong { flex: 1; overflow-wrap: anywhere; }
        #soulo-floccus-log button { padding: 10px; border-radius: 12px; color: #fff; background: #1268cb; }
        #soulo-floccus-log pre {
            max-height: 63dvh; overflow: auto; margin: 10px 0 0;
            user-select: text; -webkit-user-select: text; white-space: pre-wrap;
            overflow-wrap: anywhere; font: 13px/1.5 ui-monospace, monospace; overscroll-behavior: contain;
        }
        """.utf8)
        if (try? Data(contentsOf: stylesheet)) != css { try css.write(to: stylesheet, options: .atomic) }
        let scriptName = "__soulo_floccus_log.js"
        let scriptURL = root.appendingPathComponent(scriptName)
        let script = Data(#"""
        (() => {
          // Floccus revokes the Blob immediately after anchor.click(). Read it here,
          // while the owning document is still alive, without navigating another tab.
          const label = (key, fallback) => chrome.i18n.getMessage(key) || fallback;
          document.addEventListener('click', async event => {
            const link = event.target.closest?.('a[download]');
            if (!link || !/\.log$/i.test(link.download) ||
                !link.href.startsWith('blob:' + chrome.runtime.getURL(''))) return;
            event.preventDefault();
            const response = fetch(link.href);
            document.getElementById('soulo-floccus-log')?.close();
            const panel = document.createElement('dialog'), bar = document.createElement('header');
            const title = document.createElement('strong'), text = document.createElement('pre');
            const done = document.createElement('button');
            panel.id = 'soulo-floccus-log';
            title.textContent = label('LabelDebuglogs','Debug logs');
            panel.setAttribute('aria-label', title.textContent);
            done.textContent = label('LabelDone','Done');
            done.onclick = () => panel.close();
            panel.onclose = () => panel.remove();
            text.textContent = '…';
            text.tabIndex = 0;
            bar.append(title, done);
            panel.append(bar, text);
            document.body.append(panel);
            panel.showModal();
            try {
              const result = await response;
              if (!result.ok) throw new Error();
              const blob = await result.blob();
              const tail = 256 * 1024;
              text.textContent = (blob.size > tail ? '…\n' : '') +
                (await blob.slice(-tail).text() || '—');
              const files = [new File([blob],link.download,{type:'text/plain'})];
              if (!navigator.canShare?.({files})) return;
              const share = document.createElement('button');
              share.textContent = label('LabelShareitem','Share');
              share.onclick = async () => {
                try { await navigator.share({files}); }
                catch (error) { if (error.name !== 'AbortError') share.disabled = true; }
              };
              done.before(share);
            } catch {
              text.textContent = label('StatusError','Error');
              panel.dataset.failed = 'true';
            }
          }, true);
        })();
        """#.utf8)
        if (try? Data(contentsOf: scriptURL)) != script { try script.write(to: scriptURL, options: .atomic) }
        let original = html
        if !html.contains(name), let head = html.range(of: "</head>", options: .caseInsensitive) {
            html.insert(contentsOf: "<link rel=\"stylesheet\" href=\"/\(name)\">\n", at: head.lowerBound)
        }
        if !html.contains(scriptName), let head = html.range(of: "</head>", options: .caseInsensitive) {
            html.insert(contentsOf: "<script src=\"/\(scriptName)\" defer></script>\n", at: head.lowerBound)
        }
        if !html.contains("data-soulo-native-scroll"), let opening = html.range(of: "<html>", options: .caseInsensitive) {
            html.replaceSubrange(opening, with: "<html data-soulo-native-scroll>")
        }
        if html != original { try Data(html.utf8).write(to: file, options: .atomic) }
    }
}
