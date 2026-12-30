import XCTest
import zlib
@testable import Soulo

final class ExtensionArchiveTests: XCTestCase {
    func testEmptyScriptsDoNotRequireAPersistentBackground() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("manifest.json")
        try Data(#"{"manifest_version":2,"name":"No background","version":"1","background":{"scripts":[],"persistent":true}}"#.utf8).write(to: url)
        try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root)
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertNil(result["background"])
        XCTAssertNil(result["permissions"])
        try Data(#"{"manifest_version":2,"name":"Has page","version":"1","background":{"scripts":[],"page":"missing.html"}}"#.utf8).write(to: url)
        await assertExtensionPreparationThrows({ try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root) }) {
            XCTAssertEqual(($0 as? WebExtensionInstallationFailure)?.stage, .background("missing.html"))
        }
    }

    func testFirefoxMV3UsesShippedEventScriptsWhenOnlyTheOtherWorkerIsAbsent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("manifest.json")
        let original = Data(#"{"manifest_version":3,"name":"Dual","version":"1","browser_specific_settings":{"gecko":{"id":"test@example.org"}},"background":{"service_worker":"chrome.js","scripts":["init.js","events.js"]}}"#.utf8)
        try original.write(to: file)
        try Data("let ready = true;".utf8).write(to: root.appendingPathComponent("init.js"))
        await assertExtensionPreparationThrows({ try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root) }) {
            XCTAssertEqual(($0 as? WebExtensionInstallationFailure)?.stage, .background("events.js"))
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
        try Data("void ready;".utf8).write(to: root.appendingPathComponent("events.js"))
        try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root)
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let bg = try XCTUnwrap(result["background"] as? [String: Any])
        XCTAssertNil(bg["service_worker"])
        let scripts = try XCTUnwrap(bg["scripts"] as? [String])
        // Soulo adds its native bridge before publisher code.
        XCTAssertEqual(scripts.filter { !$0.hasPrefix("__soulo_") }, ["init.js", "events.js"])
        XCTAssertNil(result["permissions"])
    }

    func testPreparationIdentifiesAnInvalidManifestAndAMissingRequiredBackground() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent("manifest.json")
        try Data("{".utf8).write(to: manifest)
        await assertExtensionPreparationThrows({ try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root) }) {
            XCTAssertEqual(($0 as? WebExtensionInstallationFailure)?.stage, .manifest)
        }
        try Data(#"{"manifest_version":3,"name":"Missing background","version":"1.0","background":{"service_worker":"missing.js"}}"#.utf8).write(to: manifest)
        await assertExtensionPreparationThrows({ try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root) }) {
            XCTAssertEqual(($0 as? WebExtensionInstallationFailure)?.stage, .background("missing.js"))
        }
    }

    private let manifest = Data(#"{"manifest_version":3,"name":"Archive fixture","version":"1.0"}"#.utf8)

    private func archive(extraPath: String = "scripts/test.js", badCRC: Bool = false, encrypted: Bool = false,
                         declaredSize: UInt32? = nil, entries: [(String, Data)]? = nil) -> Data {
        let files = entries ?? [("manifest.json", manifest), (extraPath, Data("var answer=42;".utf8))]
        var local = Data(), directory = Data()
        for (path, payload) in files {
            let name = Data(path.utf8), size = UInt32(payload.count)
            let crc = payload.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) } ^ (badCRC ? 1 : 0)
            let offset = UInt32(local.count), flags: UInt16 = encrypted ? 1 : 0
            local.u32(0x04034b50); local.u16(20); local.u16(flags); local.u16(0); local.u16(0); local.u16(0)
            local.u32(crc); local.u32(size); local.u32(declaredSize ?? size); local.u16(UInt16(name.count)); local.u16(0)
            local.append(name); local.append(payload)
            directory.u32(0x02014b50); directory.u16(20); directory.u16(20); directory.u16(flags); directory.u16(0)
            directory.u16(0); directory.u16(0); directory.u32(crc); directory.u32(size); directory.u32(declaredSize ?? size)
            directory.u16(UInt16(name.count)); directory.u16(0); directory.u16(0); directory.u16(0); directory.u16(0)
            directory.u32(0); directory.u32(offset); directory.append(name)
        }
        var result = local
        result.append(directory)
        result.u32(0x06054b50); result.u16(0); result.u16(0); result.u16(UInt16(files.count)); result.u16(UInt16(files.count))
        result.u32(UInt32(directory.count)); result.u32(UInt32(local.count)); result.u16(0)
        return result
    }

    func testDownloadedZIPOffersInstallationOnlyForWebExtensionManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try XCTUnwrap(URL(string: "https://downloads.example.test/package.zip"))
        let file = root.appendingPathComponent("package 2.ZIP")
        XCTAssertFalse(BrowserExtensionInstallCandidate.recognizedDownloadURL(source))
        XCTAssertTrue(BrowserDownloadPolicy.shouldDownload(mimeType: "application/zip", responseURL: source))

        let ordinaryArchives = [
            archive(entries: [("document.pdf", Data("%PDF-1.7".utf8))]),
            archive(entries: [("manifest.json", Data(#"{"name":"Export","version":"1.0"}"#.utf8))]),
            archive(entries: [("backup/manifest.json", manifest)]),
            archive(badCRC: true),
            Data("<html>Server error</html>".utf8)
        ]
        for data in ordinaryArchives {
            try data.write(to: file)
            XCTAssertNil(BrowserExtensionInstallCandidate.detect(fileURL: file, sourceURL: source))
            XCTAssertEqual(try Data(contentsOf: file), data)
        }

        try archive().write(to: file)
        let candidate = try XCTUnwrap(BrowserExtensionInstallCandidate.detect(fileURL: file, sourceURL: source))
        XCTAssertEqual(candidate.kind, .webExtension)
        XCTAssertEqual(candidate.fileURL, file)
    }

    private func prepare(_ data: Data, at root: URL, suffix: String = "zip") async throws -> URL {
        let install = root.appendingPathComponent("installed")
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("fixture." + suffix)
        try data.write(to: file)
        return try await WebExtensionPackagePreparer.prepare(sourceURL: file, in: install)
    }

    @MainActor func testAutomaticStoreRestoreUsesValidatedPreviewAndOnlyPermanentDeclaredAccess() async throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Native extensions") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = "StoreSync." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: name)
        }
        let folder = root.appendingPathComponent("cloud")
        let file = root.appendingPathComponent("fixture.zip")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = Data(#"{"manifest_version":3,"name":"Cloud fixture","version":"1.0","permissions":["storage"],"host_permissions":["https://example.org/*"]}"#.utf8)
        try archive(entries: [("manifest.json", manifest)]).write(to: file)
        let id = "abcdefghijklmnopabcdefghijklmnop"
        let page = try XCTUnwrap(WebExtensionStoreLinkResolver.storePage(for: id))
        var access = WebExtensionAccess.requested(permissions: ["storage", "unrequested"], sites: ["https://example.org/*"])
        access.permissions["temporary"] = Date().addingTimeInterval(300)
        access.setSite("https://example.org/*", allowed: false)
        let installation = UUID()
        let config = CloudExtensionConfiguration(installation: installation, changed: Date(), enabled: true, access: access.portableAccess)
        XCTAssertNil(config.access?.permissions["temporary"])
        let item = CloudExtension(name: "Cloud fixture", version: "1.0", storePage: page, script: nil, configuration: config)
        let disk = CloudDataDisk(provider: { (folder, "test") })
        let writer = CloudIdentity.hash("sender")
        let journal = try await disk.makeLocal(kind: .extensions, writer: writer,
            entries: [.init(date: .distantPast, origin: writer, value: .addon(item))], photoFiles: [:])
        try await disk.commit(disk.plan(journal, account: "test", metadata: [], removals: [:]))
        let receiver = BrowserExtensionService(extensionRoot: root.appendingPathComponent("receiver"), updateDefaults: defaults)
        var previews = 0
        let sync = CloudDataSync(defaults: defaults, locationProvider: { (folder, "test") }, extensions: receiver,
                                 previewExtension: { received, service in
            previews += 1
            XCTAssertEqual(received.storePage, page)
            return (try await service.previewWebExtension(from: file, sourceURL: page), nil)
        })
        sync.attach(try LibraryStore(inMemory: true).container)
        sync.setEnabled(true, for: .extensions)
        await sync.synchronizeNow()
        let copy = try XCTUnwrap(receiver.webExtensions.first)
        defer { receiver.deleteWebExtension(copy.id) }
        XCTAssertTrue(copy.isEnabled)
        XCTAssertEqual(copy.cloudInstallation, installation)
        XCTAssertEqual(copy.access?.permissions, ["storage": .distantFuture])
        XCTAssertEqual(copy.access?.deniedSites, ["https://example.org/*": .distantFuture])
        await sync.synchronizeNow()
        XCTAssertEqual(previews, 1)
        XCTAssertEqual(receiver.webExtensions.count, 1)
        XCTAssertTrue(sync.extensions.isEmpty)
    }

    @MainActor func testLocalArchiveReimportAllowsAutomaticInstallAndRestoresAccess() async throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Native extensions") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = "ArchiveSync." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            try? FileManager.default.removeItem(at: root)
            d.removePersistentDomain(forName: name)
        }
        let directory = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try manifest.write(to: directory.appendingPathComponent("manifest.json"))
        let sender = BrowserExtensionService(extensionRoot: root.appendingPathComponent("sender"), updateDefaults: d)
        let legacy = try await sender.installWebExtension(from: directory)
        defer { sender.deleteWebExtension(legacy.id) }
        XCTAssertEqual(try sender.cloudInventory().rows.map(\.source), [.missing])
        let package = root.appendingPathComponent("original.zip")
        let bytes = archive()
        try bytes.write(to: package)
        let preview = try await sender.previewWebExtension(from: package, replacing: legacy.id)
        let updated = try await sender.installWebExtension(preview, access: preview.access)
        XCTAssertEqual(updated.id, legacy.id)
        var access = preview.access
        access.blockedHosts = ["blocked.example.org"]
        access.privateBrowsingAllowed = false
        try sender.setWebExtensionAccess(access, id: updated.id)
        sender.setWebExtensionEnabled(updated.id, enabled: false)
        XCTAssertEqual(try sender.cloudInventory().rows.map(\.source), [.package])
        let folder = root.appendingPathComponent("cloud")
        let service = CloudDataSync(defaults: d, locationProvider: { (folder, "test") }, extensions: sender)
        service.attach(try LibraryStore(inMemory: true).container)
        service.setEnabled(true, for: .extensions)
        await service.synchronizeNow()
        XCTAssertFalse(service.uploadedInventories.contains(.packages))
        let disk = CloudDataDisk(provider: { (folder, "test") })
        let remote = CloudDataJournal(kind: .packages, writer: CloudIdentity.hash("receiver"))
        let before = try await disk.plan(remote, account: "test", metadata: [], removals: [:])
        XCTAssertTrue(before.suggestions.isEmpty)
        service.setEnabled(true, for: .packages)
        await service.synchronizeNow()
        XCTAssertTrue(service.uploadedInventories.contains(.packages))
        let after = try await disk.plan(remote, account: "test", metadata: [], removals: [:])
        guard case let .addon(proposal) = after.suggestions.first else { return XCTFail("Expected a package for review") }
        XCTAssertEqual(proposal.archive, bytes)
        XCTAssertEqual(proposal.name, legacy.name)
        let suite = name + ".receiver"
        let other = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { other.removePersistentDomain(forName: suite) }
        let receiver = BrowserExtensionService(extensionRoot: root.appendingPathComponent("receiver"), updateDefaults: other)
        let receiving = CloudDataSync(defaults: other, locationProvider: { (folder, "test") }, extensions: receiver)
        receiving.attach(try LibraryStore(inMemory: true).container)
        receiving.setEnabled(true, for: .extensions)
        receiving.setEnabled(true, for: .packages)
        await receiving.synchronizeNow()
        XCTAssertTrue(receiving.issues.isEmpty)
        XCTAssertTrue(receiving.packages.isEmpty)
        let restored = try XCTUnwrap(receiver.webExtensions.first)
        XCTAssertEqual(restored.name, updated.name)
        XCTAssertFalse(restored.isEnabled)
        XCTAssertEqual(restored.access?.blockedHosts, access.blockedHosts)
        XCTAssertEqual(restored.access?.privateBrowsingAllowed, false)
        access.blockedHosts = ["other.example.org"]
        try sender.setWebExtensionAccess(access, id: updated.id)
        await service.synchronizeNow()
        await receiving.synchronizeNow()
        XCTAssertEqual(receiver.webExtensions.first?.access?.blockedHosts, access.blockedHosts)
        XCTAssertEqual(receiver.webExtensions.count, 1)
        receiver.deleteWebExtension(restored.id)
        await receiving.synchronizeNow()
        XCTAssertTrue(receiver.webExtensions.isEmpty)
        await service.synchronizeNow()
        XCTAssertTrue(sender.webExtensions.isEmpty)
        XCTAssertTrue(service.issues.isEmpty && receiving.issues.isEmpty)
    }

    @MainActor func testCloudPackageUsesOriginalReviewedArchiveWithoutProfileOrAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = root.appendingPathComponent("Local")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let bytes = archive()
        let file = root.appendingPathComponent("sample.zip")
        try bytes.write(to: file)
        let installed = try await WebExtensionPackagePreparer.prepare(sourceURL: file, in: local, retainLocalArchive: true)
        let original = local.appendingPathComponent(CloudExtension.archiveName)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.appendingPathComponent(CloudExtension.archiveName).path))
        try Data("secret".utf8).write(to: local.appendingPathComponent("profile.json"))
        let disk = CloudDataDisk(provider: { (root.appendingPathComponent("cloud"), "sample") })
        let item = CloudPackageFile(name: "Test", version: "1", url: original, root: local)
        let journal = try await disk.makeLocal(kind: .packages, writer: CloudIdentity.hash("sender"), entries: [], photoFiles: [:], packages: [item])
        let send = try await disk.plan(journal, account: "sample", metadata: [], removals: [:])
        try await disk.commit(send)
        let receive = try await disk.plan(.init(kind: .packages, writer: CloudIdentity.hash("receiver")), account: "sample", metadata: [], removals: [:])
        guard case .addon(let synced) = receive.suggestions.first else { return XCTFail("Missing package") }
        XCTAssertEqual(synced.archive, bytes)
        XCTAssertNil(synced.script)
        XCTAssertNil(synced.storePage)
        _ = try await prepare(try XCTUnwrap(synced.archive), at: root.appendingPathComponent("Reinstall"))
    }

    func testZIPXPIAndBothCRXHeadersPreserveExtensionResources() async throws {
        let zip = archive()
        var crx2 = Data("Cr24".utf8)
        crx2.u32(2); crx2.u32(2); crx2.u32(2); crx2.append(contentsOf: [0,0,0,0]); crx2.append(zip)
        var crx3 = Data("Cr24".utf8)
        crx3.u32(3); crx3.u32(4); crx3.append(contentsOf: [0,0,0,0]); crx3.append(zip)
        for (data, suffix) in [(zip,"zip"),(zip,"xpi"),(crx2,"crx"),(crx3,"crx")] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let prepared = try await prepare(data, at: root, suffix: suffix)
            XCTAssertEqual(try Data(contentsOf: prepared.appendingPathComponent("manifest.json")), manifest)
            XCTAssertEqual(try String(contentsOf: prepared.appendingPathComponent("scripts/test.js"), encoding: .utf8), "var answer=42;")
        }
    }

    func testCorruptionEncryptionTraversalAndOversizeEntriesAreRejected() async throws {
        for data in [archive(extraPath:"../outside.js"), archive(extraPath:"/outside.js"), archive(badCRC:true), archive(encrypted:true), archive(declaredSize:256 * 1_024 * 1_024 + 1), Data("Cr24".utf8), Data(archive().dropLast(12))] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            await assertExtensionPreparationThrows { try await prepare(data, at: root) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("installed/Extension").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("outside.js").path))
        }
    }

    func testArchiveCanInstallThroughAnAliasedContainerDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real")
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        let prepared = try await prepare(archive(), at: alias)
        XCTAssertEqual(try Data(contentsOf: prepared.appendingPathComponent("manifest.json")), manifest)
        XCTAssertEqual(try String(contentsOf: prepared.appendingPathComponent("scripts/test.js"), encoding: .utf8), "var answer=42;")
        XCTAssertEqual(prepared.resolvingSymlinksInPath().path, real.appendingPathComponent("installed/Extension").resolvingSymlinksInPath().path)
        await assertExtensionPreparationThrows { try await prepare(archive(extraPath: "../../outside.js"), at: alias) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("outside.js").path))
    }

    func testPopupQueryAndFragmentDoNotPreventCompatibilityInjection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"manifest_version":3,"name":"Popup query","version":"1.0","permissions":["notifications"],"action":{"default_popup":"popup.html?screen=main#fragment"}}"#.utf8)
            .write(to: root.appendingPathComponent("manifest.json"))
        try Data("<html><head></head><body>Popup</body></html>".utf8).write(to: root.appendingPathComponent("popup.html"))
        try await WebExtensionPackagePreparer.installCompatibilityLayer(in: root)
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent("popup.html"), encoding: .utf8).contains("__soulo_webextension_compatibility.js"))
    }
}

func assertExtensionPreparationThrows<Value>(
    _ operation: () async throws -> Value,
    verify: (Error) -> Void = { _ in },
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await operation()
        XCTFail("Expected extension preparation to fail", file: file, line: line)
    } catch {
        verify(error)
    }
}

private extension Data {
    mutating func u16(_ value: UInt16) { append(UInt8(truncatingIfNeeded:value)); append(UInt8(truncatingIfNeeded:value >> 8)) }
    mutating func u32(_ value: UInt32) { for shift in stride(from:0,through:24,by:8) { append(UInt8(truncatingIfNeeded:value >> shift)) } }
}
