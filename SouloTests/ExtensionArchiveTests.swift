import XCTest
import zlib
@testable import Soulo

final class ExtensionArchiveTests: XCTestCase {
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
