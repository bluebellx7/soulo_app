import XCTest
import SwiftUI
import CoreData
import WebKit
import PDFKit
import AVFoundation
import Network
import ZipArchive
@testable import Soulo

final class ReadingToolsTests: XCTestCase {
    @MainActor
    func testVideoScreenAwakeWaitsForEveryPlayerToStop() {
        let service = VideoScreenAwakeService.shared
        let first = UUID(), second = UUID()
        let original = UIApplication.shared.isIdleTimerDisabled
        defer {
            service.setActive(false, owner: first)
            service.setActive(false, owner: second)
        }
        service.setActive(true, owner: first)
        service.setActive(true, owner: second)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        service.setActive(false, owner: first)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        service.setActive(false, owner: second)
        XCTAssertEqual(UIApplication.shared.isIdleTimerDisabled, original)
    }
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("reading-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func file(_ name: String, _ data: Data = Data("Soulo 测试 content".utf8)) throws -> URL {
        let url = root.appendingPathComponent(name); try data.write(to: url); return url
    }
    func testTextDecodingAndBoundedChapters() throws {
        let text = "第一章 开始\n" + String(repeating: "这是正文。", count: 20000)
        XCTAssertEqual(try TextBookDecoder.decode(Data(text.utf8)), text)
        XCTAssertEqual(try TextBookDecoder.decode(try XCTUnwrap(text.data(using: .utf16))), text)
        let chunks = TextBookDecoder.chapters(text)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertLessThan(chunks.map(\.count).max()!, 25000)
        XCTAssertEqual(chunks.joined().trimmingCharacters(in: .newlines), text)
    }
    func testPalmDocBackReferencesAndCorruptInput() throws {
        XCTAssertEqual(try TextBookDecoder.decompressPalm(Array("abc".utf8) + [0x80, 0x18]), Data("abcabc".utf8))
        XCTAssertThrowsError(try TextBookDecoder.decompressPalm([0x80, 0x08]))
        XCTAssertThrowsError(try TextBookDecoder.decompressPalm([8, 1, 2]))
        XCTAssertThrowsError(try TextBookDecoder.palmDoc(Data(repeating: 0, count: 80)))
    }
    func testFormatUsesContentRatherThanFilename() throws {
        XCTAssertEqual(try BookFormat.detect(Data("%PDF-1.7".utf8), extension: "azw4"), .pdf)
        XCTAssertThrowsError(try BookFormat.detect(Data("garbage".utf8), extension: "mobi"))
        var data = Data(repeating: 0, count: 80); data.replaceSubrange(60..<68, with: Data("TEXtREAd".utf8))
        XCTAssertEqual(try BookFormat.detect(data, extension: "prc"), .palmDoc)
    }
    func testArchivePathsRejectTraversalAndConflicts() throws {
        for path in ["../escape", "/absolute", "C:\\file", "ok/../../escape", "a\0b", "./file"] { XCTAssertThrowsError(try FileSafety.relativePath(path), path) }
        XCTAssertEqual(try FileSafety.relativePath("小说/第一章.txt"), "小说/第一章.txt")
        XCTAssertThrowsError(try ArchiveService.validate([.init(path: "A.txt", size: 1, directory: false), .init(path: "a.txt", size: 1, directory: false)]))
        XCTAssertThrowsError(try ArchiveService.validate([.init(path: "large", size: ArchiveService.maximumFileSize + 1, directory: false)]))
    }
    func testZIPAndAESZIPRoundTripAndWrongPassword() throws {
        for password in [nil, "中文 Password 42"] as [String?] {
            let input = try file("original.txt")
            let archive = try ArchiveService.create(files: [input], format: "zip", directory: root, password: password)
            XCTAssertEqual(try ArchiveService.list(archive).map(\.path), [input.lastPathComponent])
            let folder = try ArchiveService.extract(archive, to: root, password: password)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(input.lastPathComponent)), try Data(contentsOf: input))
            if password != nil { XCTAssertThrowsError(try ArchiveService.extract(archive, to: root, password: "wrong")) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
        }
    }
    func testSevenZipEncryptedRoundTripAndWrongPassword() throws {
        let input = try file("中文.txt")
        let archive = try ArchiveService.create(files: [input], format: "7z", directory: root, password: "测试-pass")
        XCTAssertThrowsError(try ArchiveService.list(archive, password: "wrong"))
        XCTAssertEqual(try ArchiveService.list(archive, password: "测试-pass").map(\.path), ["中文.txt"])
        let folder = try ArchiveService.extract(archive, to: root, password: "测试-pass")
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("中文.txt")), try Data(contentsOf: input))
    }
    func testArchiveEntryPreviewUsesTheSelectedPathAndRemovesTemporaryFiles() throws {
        let selected = try file("报告.txt", Data("Selected document".utf8))
        let other = try file("other.txt", Data("Other document".utf8))
        let archive = root.appendingPathComponent("preview.zip")
        let zip = SSZipArchive(path: archive.path)
        XCTAssertTrue(zip.open())
        XCTAssertTrue(zip.writeFile(atPath: other.path, withFileName: "Other/报告.txt", compressionLevel: 6, password: "pass", aes: true))
        XCTAssertTrue(zip.writeFile(atPath: selected.path, withFileName: "Selected/报告.txt", compressionLevel: 6, password: "pass", aes: true))
        XCTAssertTrue(zip.close())

        let entry = try XCTUnwrap(ArchiveService.list(archive).first { $0.path == "Selected/报告.txt" })
        XCTAssertThrowsError(try ArchiveService.preview(entry, in: archive, password: "wrong"))
        let canceled = FileOperationProgress()
        canceled.progress.cancel()
        XCTAssertThrowsError(try ArchiveService.preview(entry, in: archive, password: "pass", operation: canceled))

        var preview: ArchiveEntryPreview? = try ArchiveService.preview(entry, in: archive, password: "pass")
        let url = try XCTUnwrap(preview?.url)
        let workspace = url.deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(url.lastPathComponent, "报告.txt")
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: selected))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: workspace.path), ["preview"])
        preview = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
    }
    func testArchiveCancellationLeavesNoOutput() throws {
        let operation = FileOperationProgress(); operation.progress.cancel()
        let input = try file("original.txt")
        XCTAssertThrowsError(try ArchiveService.create(files: [input], format: "zip", directory: root, operation: operation))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["original.txt"])
    }
    func testZIPRejectsSymlinksAndCorruptCentralDirectory() throws {
        let input = try file("original.txt")
        let archive = try ArchiveService.create(files: [input], format: "zip", directory: root)
        var data = try Data(contentsOf: archive)
        let central = try XCTUnwrap(data.range(of: Data([0x50, 0x4b, 0x01, 0x02])))
        data[central.lowerBound + 41] = 0xa0
        XCTAssertThrowsError(try ArchiveService.zipEntries(data))
        XCTAssertThrowsError(try ArchiveService.zipEntries(Data("not a zip".utf8)))
    }
    func testHTTPFramingRejectsAmbiguousRequests() throws {
        let good = try TransferHTTPHead.parse(Data("PUT /file?name=a.txt HTTP/1.1\r\nHost: localhost\r\nContent-Length: 42\r\n".utf8))
        XCTAssertEqual(good.length, 42)
        let large = try TransferHTTPHead.parse(Data("PUT /file?name=large.mp4 HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5368709120\r\n".utf8))
        XCTAssertEqual(large.length, 5_368_709_120)
        for headers in ["Content-Length: -1", "Content-Length: 1\r\nContent-Length: 2", "Transfer-Encoding: chunked", "Content-Length: invalid", "Content-Length: 999999999999999999999999"] {
            XCTAssertThrowsError(try TransferHTTPHead.parse(Data("PUT /file HTTP/1.1\r\nHost: localhost\r\n\(headers)\r\n".utf8)))
        }
    }

    @MainActor func testWiFiTransferPrefersMemorablePortsAndFallsBackIfOccupied() async throws {
        let servers = (0..<3).map { _ in WiFiTransferServer(directory: root) }
        defer { servers.forEach { $0.stop() } }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        var ports: [UInt16] = []
        for server in servers {
            let started = expectation(description: "transfer listener is ready")
            let portBox = TransferPortBox()
            server.onState = { port, _ in
                guard let port else { return }
                portBox.set(port)
                started.fulfill()
            }
            try server.start(wifiOnly: false)
            await fulfillment(of: [started], timeout: 5)
            ports.append(portBox.get())
        }

        XCTAssertEqual(Array(ports.prefix(2)), [12345, 54321])
        XCTAssertEqual(Set(ports).count, 3)
        for port in ports {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/session"))
            let (_, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 5))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
    }

    @MainActor func testWiFiTransferAcceptsFilesLargerThanTheArchiveLimit() async throws {
        let server = WiFiTransferServer(directory: root, requiresPairing: false)
        let started = expectation(description: "server starts")
        let portBox = TransferPortBox()
        server.onState = { value, _ in if let value { portBox.set(value); started.fulfill() } }
        try server.start(wifiOnly: false)
        defer { server.stop() }
        await fulfillment(of: [started], timeout: 5)

        let source = root.appendingPathComponent("large-source.bin")
        let destination = root.appendingPathComponent("large-upload.bin")
        let size = ArchiveService.maximumFileSize + 2
        XCTAssertTrue(FileManager.default.createFile(atPath: source.path, contents: nil))
        let writer = try FileHandle(forWritingTo: source)
        try writer.seek(toOffset: size - 1)
        try writer.write(contentsOf: Data([0xa5]))
        try writer.close()

        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(portBox.get())"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var pair = URLRequest(url: base.appendingPathComponent("pair"))
        pair.httpMethod = "POST"
        pair.httpBody = Data()
        let (_, response) = try await session.data(for: pair)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        var upload = URLRequest(url: try XCTUnwrap(URL(string: "/file?name=large-upload.bin", relativeTo: base)), timeoutInterval: 60)
        upload.httpMethod = "PUT"
        upload.setValue(UUID().uuidString, forHTTPHeaderField: "X-Soulo-Upload-ID")
        upload.setValue(String(size), forHTTPHeaderField: "X-Soulo-Upload-Size")
        upload.setValue("0", forHTTPHeaderField: "X-Soulo-Upload-Offset")
        let (_, sent) = try await session.upload(for: upload, fromFile: source)
        XCTAssertEqual((sent as? HTTPURLResponse)?.statusCode, 201)

        let reader = try FileHandle(forReadingFrom: destination)
        defer { try? reader.close() }
        XCTAssertEqual(try reader.seekToEnd(), size)
        try reader.seek(toOffset: size - 1)
        XCTAssertEqual(try reader.read(upToCount: 1), Data([0xa5]))
    }

    @MainActor func testWiFiPairUploadDownloadConflictAndTraversal() async throws {
        let date = Date()
        let folderID = UUID()
        let nestedID = UUID()
        let bookmarkURL = "https://example.com/article"
        let bookmarks = BookmarkArchive(folders: [
            .init(id: folderID, title: "Reading", dateAdded: date),
            .init(id: nestedID, parentID: folderID, title: "Research", dateAdded: date)
        ], links: [.init(folderID: nestedID, title: "Saved Article", url: bookmarkURL, dateAdded: date, isFavorite: true)])
        let server = WiFiTransferServer(directory: root, code: "123456", bookmarks: bookmarks)
        let started = expectation(description: "server starts")
        let portBox = TransferPortBox()
        server.onState = { value, _ in if let value { portBox.set(value); started.fulfill() } }
        try server.start(wifiOnly: false)
        defer { server.stop() }
        await fulfillment(of: [started], timeout: 5)
        let port = portBox.get()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func request(_ path: String, _ method: String = "GET", _ body: Data? = nil, cookie: String? = nil) async throws -> (Data, HTTPURLResponse) {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)" + path)!)
            req.httpMethod = method; req.httpBody = body; req.timeoutInterval = 5
            if path == "/batch" { req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type") }
            if let cookie { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            let result = try await session.data(for: req)
            return (result.0, try XCTUnwrap(result.1 as? HTTPURLResponse))
        }
        let unauthorized = try await request("/files"); XCTAssertEqual(unauthorized.1.statusCode, 401)
        let discovery = try await request("/session")
        let capabilities = try XCTUnwrap(JSONSerialization.jsonObject(with: discovery.0) as? [String: Bool])
        XCTAssertEqual(capabilities["bookmarksAvailable"], true)
        let privateBookmarks = try await request("/bookmarks")
        XCTAssertEqual(privateBookmarks.1.statusCode, 401)
        XCTAssertTrue(privateBookmarks.0.isEmpty)
        let wrong = try await request("/pair", "POST", Data("000000".utf8)); XCTAssertEqual(wrong.1.statusCode, 403)
        let paired = try await request("/pair", "POST", Data("123456".utf8)); XCTAssertEqual(paired.1.statusCode, 200)
        let cookie = try XCTUnwrap(paired.1.value(forHTTPHeaderField: "Set-Cookie")?.components(separatedBy: ";").first)
        let sharedBookmarks = try await request("/bookmarks", cookie: cookie)
        XCTAssertEqual(sharedBookmarks.1.statusCode, 200)
        XCTAssertEqual(sharedBookmarks.1.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        let snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: sharedBookmarks.0) as? [String: [[String: Any]]])
        XCTAssertEqual(snapshot["folders"]?.last?["parentID"] as? String, folderID.uuidString)
        XCTAssertEqual(snapshot["links"]?.first?["folderID"] as? String, nestedID.uuidString)
        XCTAssertEqual(snapshot["links"]?.first?["url"] as? String, bookmarkURL)
        XCTAssertEqual(snapshot["links"]?.first?["isFavorite"] as? Bool, true)
        let writeBookmark = try await request("/bookmarks", "POST", Data(), cookie: cookie)
        XCTAssertEqual(writeBookmark.1.statusCode, 404)
        let data = Data((0..<262144).map { UInt8($0 % 251) })
        let upload = try await request("/file?name=hello.txt", "PUT", data, cookie: cookie); XCTAssertEqual(upload.1.statusCode, 201)
        let download = try await request("/file?name=hello.txt", cookie: cookie); XCTAssertEqual(download.0, data)
        let conflict = try await request("/file?name=hello.txt", "PUT", data, cookie: cookie); XCTAssertEqual(conflict.1.statusCode, 409)
        let traversal = try await request("/file?name=..%2Foutside.txt", "PUT", Data(), cookie: cookie); XCTAssertEqual(traversal.1.statusCode, 400)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("hello.txt")), data)

        let uploadFolder = try await request("/folder?name=Folder", "PUT", Data(), cookie: cookie)
        XCTAssertEqual(uploadFolder.1.statusCode, 201)
        let repeatedFolder = try await request("/folder?name=Folder", "PUT", Data(), cookie: cookie)
        XCTAssertEqual(repeatedFolder.1.statusCode, 200)
        let childFolder = try await request("/folder?name=Folder%2FNested", "PUT", Data(), cookie: cookie)
        XCTAssertEqual(childFolder.1.statusCode, 201)
        let emptyFolder = try await request("/folder?name=Folder%2FEmpty", "PUT", Data(), cookie: cookie)
        XCTAssertEqual(emptyFolder.1.statusCode, 201)
        let nestedUpload = try await request("/file?name=Folder%2FNested%2Fhello.txt", "PUT", data, cookie: cookie)
        XCTAssertEqual(nestedUpload.1.statusCode, 201)
        let folderCollision = try await request("/folder?name=hello.txt", "PUT", Data(), cookie: cookie)
        XCTAssertEqual(folderCollision.1.statusCode, 409)
        let unsafeFolder = try await request("/folder?name=..%2Foutside", "PUT", Data(), cookie: cookie)
        XCTAssertEqual(unsafeFolder.1.statusCode, 400)
        let downloadedFolder = try await request("/file?name=Folder", cookie: cookie)
        XCTAssertEqual(downloadedFolder.1.statusCode, 200)
        let folderEntries = try ArchiveService.zipEntries(downloadedFolder.0)
        XCTAssertTrue(folderEntries.contains { $0.path == "Folder/Nested/hello.txt" })
        XCTAssertTrue(folderEntries.contains { $0.directory && $0.path == "Folder/Empty/" })

        let batchBody = Data("file=hello.txt&file=Folder&file=hello.txt".utf8)
        let batch = try await request("/batch", "POST", batchBody, cookie: cookie)
        XCTAssertEqual(batch.1.statusCode, 200)
        XCTAssertTrue(batch.1.value(forHTTPHeaderField: "Content-Disposition")?.contains("Soulo%20Files%2Ezip") == true)
        let batchEntries = try ArchiveService.zipEntries(batch.0)
        XCTAssertEqual(batchEntries.filter { $0.path == "hello.txt" }.count, 1)
        XCTAssertTrue(batchEntries.contains { $0.path == "Folder/Nested/hello.txt" })
        let unsafeBatch = try await request("/batch", "POST", Data("file=hello.txt&file=..%2Foutside".utf8), cookie: cookie)
        XCTAssertEqual(unsafeBatch.1.statusCode, 400)

        let folder = root.appendingPathComponent("Videos", isDirectory: true)
        let package = folder.appendingPathComponent("Video.hls", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data("#EXTM3U\n".utf8).write(to: package.appendingPathComponent("index.m3u8"))
        try data.write(to: package.appendingPathComponent("000000.ts"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("HiddenAlias"), withDestinationURL: root)
        let listed = try await request("/files?name=Videos", cookie: cookie)
        XCTAssertEqual(listed.1.statusCode, 200)
        let entries = try XCTUnwrap(JSONSerialization.jsonObject(with: listed.0) as? [[String: Any]])
        XCTAssertEqual(entries.compactMap { $0["name"] as? String }, ["Video.hls"])
        XCTAssertEqual(entries.first?["archive"] as? Bool, true)
        let forbidden = try await request("/files?name=Videos%2FHiddenAlias", cookie: cookie)
        XCTAssertEqual(forbidden.1.statusCode, 400)
        let archive = try await request("/file?name=Videos%2FVideo.hls", cookie: cookie)
        XCTAssertEqual(archive.1.statusCode, 200)
        XCTAssertTrue(archive.1.value(forHTTPHeaderField: "Content-Disposition")?.contains("UTF-8''Video%2Ehls%2Ezip") == true)
        let entriesInArchive = try ArchiveService.zipEntries(archive.0)
        XCTAssertEqual(Set(entriesInArchive.filter { !$0.directory }.map(\.path)), ["Video.hls/index.m3u8", "Video.hls/000000.ts"])
        try Data("{}".utf8).write(to: folder.appendingPathComponent("Legacy.soulohls"))
        let legacy = try await request("/file?name=Videos%2FLegacy.soulohls", cookie: cookie)
        XCTAssertEqual(legacy.1.statusCode, 200)
        XCTAssertEqual(try ArchiveService.zipEntries(legacy.0).map(\.path), ["Legacy.soulohls"])
        let nested = try await request("/file?name=Videos%2Freadme.txt", "PUT", data, cookie: cookie)
        XCTAssertEqual(nested.1.statusCode, 201)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("readme.txt")), data)

        // Photos uses this same staging and commit path before the library serves the file.
        let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
        }
        let jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        let photo = try file(".picker-source.jpg", jpeg)
        let clip = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        for (source, name) in [(photo, "album-photo.jpg"), (clip, "album-video.mp4")] {
            let staged = try LibraryFileImport.stage(source, name: name)
            _ = try LibraryFileImport.commit(staged, to: root)
            let downloaded = try await request("/file?name=" + name, cookie: cookie)
            XCTAssertEqual(downloaded.1.statusCode, 200)
            XCTAssertEqual(downloaded.0, try Data(contentsOf: source))
            if source == photo {
                XCTAssertNotNil(UIImage(data: downloaded.0))
            } else {
                let receivedVideo = try file("received-album-video.mp4", downloaded.0)
                let playable = try await AVURLAsset(url: receivedVideo).load(.isPlayable)
                XCTAssertTrue(playable)
            }
        }
        let listing = try await request("/files", cookie: cookie)
        let files = try XCTUnwrap(JSONSerialization.jsonObject(with: listing.0) as? [[String: Any]])
        XCTAssertTrue(files.contains { $0["name"] as? String == "album-photo.jpg" && $0["kind"] as? String == "image" })
        XCTAssertTrue(files.contains { $0["name"] as? String == "album-video.mp4" && $0["kind"] as? String == "video" })
    }
    func testBrowserDoesNotRequestReadAccessToThePhotoLibrary() {
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription"))
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription"))
    }

    @MainActor func testWiFiNoCodeSharesAlbumAndBookmarks() async throws {
        let bookmarkURL = try XCTUnwrap(URL(string: "https://soulo-wifi-test.example/favicon.ico"))
        let iconURL = try XCTUnwrap(WebsiteFaviconService.iconURL(for: bookmarkURL.absoluteString))
        let icon = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let cache = WebsiteFaviconService.responseCache
        let iconRequest = URLRequest(url: iconURL)
        let response = try XCTUnwrap(HTTPURLResponse(url: iconURL, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png", "X-Soulo-Icon-Version": WebsiteFaviconService.cacheVersion,
                           "X-Soulo-Icon-Date": String(Date().timeIntervalSince1970)]))
        cache.storeCachedResponse(CachedURLResponse(response: response, data: try XCTUnwrap(icon.pngData())), for: iconRequest)
        defer { cache.removeCachedResponse(for: iconRequest) }
        let archive = BookmarkArchive(links: [
            .init(title: "Saved website", url: bookmarkURL.absoluteString, dateAdded: .now)
        ])
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let sourcePhoto = UIGraphicsImageRenderer(size: CGSize(width: 720, height: 540), format: format).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 720, height: 540))
        }
        let photoBytes = try XCTUnwrap(sourcePhoto.pngData())
        let stagedPhoto = try LibraryFileImport.stage(file("album-photo.png", photoBytes))
        defer { LibraryFileImport.discard(stagedPhoto) }
        let photo = try WiFiTransferPhoto(file: stagedPhoto)
        let server = WiFiTransferServer(directory: root, code: "123456", requiresPairing: false, bookmarks: archive, album: [photo])
        let started = expectation(description: "server starts")
        let portBox = TransferPortBox()
        server.onState = { value, _ in if let value { portBox.set(value); started.fulfill() } }
        try server.start(wifiOnly: false)
        defer { server.stop() }
        await fulfillment(of: [started], timeout: 5)
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(portBox.get())"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let (favicon, faviconResponse) = try await session.data(from: base.appendingPathComponent("favicon.ico"))
        XCTAssertEqual((faviconResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(faviconResponse.mimeType, "image/png")
        XCTAssertEqual(try XCTUnwrap(UIImage(data: favicon)).size, CGSize(width: 64, height: 64))
        let (logo, logoResponse) = try await session.data(from: base.appendingPathComponent("soulo-logo.png"))
        XCTAssertEqual((logoResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(logoResponse.mimeType, "image/png")
        XCTAssertEqual(logo, favicon)
        let (discovery, _) = try await session.data(from: base.appendingPathComponent("session"))
        let capabilities = try XCTUnwrap(JSONSerialization.jsonObject(with: discovery) as? [String: Bool])
        XCTAssertEqual(capabilities["bookmarksAvailable"], true)
        let bookmarkEndpoint = base.appendingPathComponent("bookmarks")
        let photoEndpoint = base.appendingPathComponent("photos")
        for endpoint in [bookmarkEndpoint, photoEndpoint] {
            let (_, beforeSession) = try await session.data(from: endpoint)
            XCTAssertEqual((beforeSession as? HTTPURLResponse)?.statusCode, 401)
        }
        var request = URLRequest(url: base.appendingPathComponent("pair"))
        request.httpMethod = "POST"
        let (_, connection) = try await session.data(for: request)
        XCTAssertEqual((connection as? HTTPURLResponse)?.statusCode, 200)
        let (_, files) = try await session.data(from: base.appendingPathComponent("files"))
        XCTAssertEqual((files as? HTTPURLResponse)?.statusCode, 200)
        let (album, albumResponse) = try await session.data(from: photoEndpoint)
        XCTAssertEqual((albumResponse as? HTTPURLResponse)?.statusCode, 200)
        let page = try XCTUnwrap(JSONSerialization.jsonObject(with: album) as? [String: Any])
        let items = try XCTUnwrap(page["items"] as? [[String: Any]])
        XCTAssertEqual(items.first?["name"] as? String, "album-photo.png")
        XCTAssertEqual(items.first?["id"] as? String, photo.id.uuidString)
        XCTAssertNil(items.first?["file"])
        let (data, bookmarks) = try await session.data(from: bookmarkEndpoint)
        XCTAssertEqual((bookmarks as? HTTPURLResponse)?.statusCode, 200)
        let content = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]])
        let iconID = try XCTUnwrap(content["links"]?.first?["iconID"] as? String)
        let iconEndpoint = try XCTUnwrap(URL(string: "bookmark-icon?id=\(iconID)", relativeTo: base))

        let (image, servedIcon) = try await session.data(from: iconEndpoint)
        XCTAssertEqual((servedIcon as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(servedIcon.mimeType, "image/png")
        XCTAssertNotNil(UIImage(data: image))

        let download = try XCTUnwrap(URL(string: "/photo?id=\(photo.id)", relativeTo: base))
        let (photoData, photoResponse) = try await session.data(from: download)
        XCTAssertEqual((photoResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(photoData, photoBytes)
        let preview = try XCTUnwrap(URL(string: "/photo-preview?id=\(photo.id)", relativeTo: base))
        let (previewData, previewResponse) = try await session.data(from: preview)
        XCTAssertEqual(previewResponse.mimeType, "image/png")
        XCTAssertEqual(try XCTUnwrap(UIImage(data: previewData)).size.width, 420)
        let expanded = try XCTUnwrap(URL(string: "/photo-preview?id=\(photo.id)&size=large", relativeTo: base))
        let (expandedData, expandedResponse) = try await session.data(from: expanded)
        XCTAssertEqual((expandedResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(try XCTUnwrap(UIImage(data: expandedData)).size, sourcePhoto.size)
        var batch = URLRequest(url: base.appendingPathComponent("batch"), timeoutInterval: 5)
        batch.httpMethod = "POST"
        batch.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        batch.httpBody = Data("photo=\(photo.id)".utf8)
        let (photoArchive, photoArchiveResponse) = try await session.data(for: batch)
        XCTAssertEqual((photoArchiveResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(try ArchiveService.zipEntries(photoArchive).map(\.path), ["album-photo.png"])
    }

    @MainActor func testWiFiSessionExpiresAtTheConfiguredDeadline() async throws {
        let server = WiFiTransferServer(directory: root, requiresPairing: false, duration: 3)
        let started = expectation(description: "server starts")
        let extended = expectation(description: "session extends on the same port")
        let expired = expectation(description: "configured session expires")
        let portBox = TransferPortBox()
        server.onState = { port, error in
            if let port {
                if portBox.get() == port { extended.fulfill() }
                else { portBox.set(port); started.fulfill() }
            } else if error != nil {
                expired.fulfill()
            }
        }
        try server.start(wifiOnly: false)
        defer { server.stop() }
        await fulfillment(of: [started], timeout: 5)
        let expiry = try XCTUnwrap(server.expirationDate)
        XCTAssertGreaterThan(expiry.timeIntervalSinceNow, 0)
        XCTAssertLessThanOrEqual(expiry.timeIntervalSinceNow, 3)

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(portBox.get())"))
        var request = URLRequest(url: base.appendingPathComponent("pair"), timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpBody = Data()
        let (_, response) = try await session.data(for: request)
        let cookie = try XCTUnwrap((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Set-Cookie"))
        XCTAssertTrue(cookie.contains("HttpOnly"))
        server.extend(by: 2)
        await fulfillment(of: [extended], timeout: 2)
        XCTAssertEqual(try XCTUnwrap(server.expirationDate).timeIntervalSince(expiry), 2, accuracy: 0.1)
        try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow) + 0.2))
        let (_, files) = try await session.data(from: base.appendingPathComponent("files"))
        XCTAssertEqual((files as? HTTPURLResponse)?.statusCode, 200)
        await fulfillment(of: [expired], timeout: 4)
        XCTAssertNil(server.expirationDate)
    }

    @MainActor func testWiFiResumesInterruptedUploadAndServesDownloadRanges() async throws {
        let server = WiFiTransferServer(directory: root, requiresPairing: false)
        let started = expectation(description: "server starts")
        let portBox = TransferPortBox()
        server.onState = { port, _ in if let port { portBox.set(port); started.fulfill() } }
        try server.start(wifiOnly: false)
        defer { server.stop() }
        await fulfillment(of: [started], timeout: 5)
        let port = portBox.get()
        var base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func request(_ path: String, method: String = "GET", body: Data? = nil, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(URL(string: path, relativeTo: base))
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.httpMethod = method
            request.httpBody = body
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
            let (data, response) = try await session.data(for: request)
            return (data, try XCTUnwrap(response as? HTTPURLResponse))
        }
        let (_, pairing) = try await request("/pair", method: "POST", body: Data())
        let cookie = try XCTUnwrap(pairing.value(forHTTPHeaderField: "Set-Cookie")?.components(separatedBy: ";").first)
        let id = UUID()
        let uploadPath = "/file?name=resume.bin"
        let statusPath = "/upload?name=resume.bin&id=\(id)&size=10"
        let raw = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)), using: .tcp)
        defer { raw.cancel() }
        raw.start(queue: DispatchQueue(label: "soulo.transfer.test"))
        let partialRequest = [
            "PUT \(uploadPath) HTTP/1.1", "Host: 127.0.0.1:\(port)", "Cookie: \(cookie)", "Content-Length: 10",
            "X-Soulo-Upload-ID: \(id)", "X-Soulo-Upload-Size: 10", "X-Soulo-Upload-Offset: 0", "", "0123"
        ].joined(separator: "\r\n")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            raw.send(content: Data(partialRequest.utf8), completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
        var offset = 0
        for _ in 0..<30 where offset != 4 {
            let (body, _) = try await request(statusPath)
            offset = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["offset"] as? Int ?? -1
            if offset != 4 { try await Task.sleep(for: .milliseconds(50)) }
        }
        XCTAssertEqual(offset, 4)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("resume.bin").path))
        raw.cancel()
        server.stop()
        let replacement = WiFiTransferServer(directory: root, requiresPairing: false)
        let replacedSession = expectation(description: "new transfer session starts")
        replacement.onState = { port, _ in if let port { portBox.set(port); replacedSession.fulfill() } }
        try replacement.start(wifiOnly: false)
        defer { replacement.stop() }
        await fulfillment(of: [replacedSession], timeout: 5)
        base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(portBox.get())"))
        let (_, joined) = try await request("/pair", method: "POST", body: Data())
        XCTAssertEqual(joined.statusCode, 200)
        let headers = ["X-Soulo-Upload-ID": id.uuidString, "X-Soulo-Upload-Size": "10", "X-Soulo-Upload-Offset": "4"]
        let (_, uploaded) = try await request(uploadPath, method: "PUT", body: Data("456789".utf8), headers: headers)
        XCTAssertEqual(uploaded.statusCode, 201)
        let (receipt, _) = try await request(statusPath)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: receipt) as? [String: Any])?["completedPath"] as? String, "resume.bin")
        let (whole, initial) = try await request(uploadPath)
        XCTAssertEqual(whole, Data("0123456789".utf8))
        let validator = try XCTUnwrap(initial.value(forHTTPHeaderField: "ETag"))
        let (part, ranged) = try await request(uploadPath, headers: ["Range": "bytes=4-", "If-Range": validator])
        XCTAssertEqual(ranged.statusCode, 206)
        XCTAssertEqual(ranged.value(forHTTPHeaderField: "Content-Range"), "bytes 4-9/10")
        XCTAssertEqual(part, Data("456789".utf8))
        let (_, invalid) = try await request(uploadPath, headers: ["Range": "bytes=20-"])
        XCTAssertEqual(invalid.statusCode, 416)
        let (fallback, replaced) = try await request(uploadPath, headers: ["Range": "bytes=4-", "If-Range": "\"obsolete\""])
        XCTAssertEqual(replaced.statusCode, 200)
        XCTAssertEqual(fallback, whole)
        var duplicateHeaders = ["X-Soulo-Upload-ID": UUID().uuidString, "X-Soulo-Upload-Size": "3", "X-Soulo-Upload-Offset": "0"]
        let (_, duplicate) = try await request(uploadPath, method: "PUT", body: Data("new".utf8), headers: duplicateHeaders)
        XCTAssertEqual(duplicate.statusCode, 409)
        XCTAssertEqual(duplicate.value(forHTTPHeaderField: "X-Soulo-Conflict"), "duplicate")
        duplicateHeaders["X-Soulo-Conflict"] = "copy"
        let (_, copy) = try await request(uploadPath, method: "PUT", body: Data("new".utf8), headers: duplicateHeaders)
        XCTAssertEqual(copy.statusCode, 201)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("resume.bin")), whole)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("resume (2).bin")), Data("new".utf8))

        let batchID = UUID()
        let (_, prepared) = try await request("/batch?job=\(batchID)", method: "POST", body: Data("file=resume.bin".utf8),
                                               headers: ["Content-Type": "application/x-www-form-urlencoded"])
        XCTAssertEqual(prepared.statusCode, 200)
        let (zip, archived) = try await request("/batch-download?id=\(batchID)")
        XCTAssertEqual(archived.statusCode, 200)
        XCTAssertEqual(try ArchiveService.zipEntries(zip).map(\.path), ["resume.bin"])
        let (zipTail, archiveRange) = try await request("/batch-download?id=\(batchID)", headers: ["Range": "bytes=8-"])
        XCTAssertEqual(archiveRange.statusCode, 206)
        XCTAssertEqual(zipTail, zip.dropFirst(8))
        let (queue, _) = try await request("/transfers")
        let tasks = try JSONDecoder().decode([WiFiTransferProgress].self, from: queue)
        XCTAssertTrue(tasks.contains { $0.id == id && $0.phase == .completed && $0.bytes == 10 })
        XCTAssertTrue(tasks.contains { $0.id == batchID && $0.direction == .sent && $0.total == Int64(zip.count) })
    }

    @MainActor func testNovelNavigationRestrictsOriginAndLoops() {
        let source = URL(string: "https://example.com/chapter1")!
        XCTAssertNotNil(ArticleReader.validNext(URL(string: "https://example.com/chapter2"), from: source))
        for value in ["https://other.com/chapter2", "javascript:alert(1)", "https://example.com/chapter1#next", "https://example.com:444/chapter2"] {
            XCTAssertNil(ArticleReader.validNext(URL(string: value), from: source))
        }
    }
    @MainActor func testMediaRejectsInvalidRatesAndReplacesSingleSession() async throws {
        let session = MediaSession.shared
        let initialIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        defer { session.stop() }
        XCTAssertFalse(MediaSession.validRate(.nan)); XCTAssertFalse(MediaSession.validRate(0)); XCTAssertFalse(MediaSession.validRate(17))
        XCTAssertTrue(MediaSession.validRate(16))
        let first = try file("first.wav", Self.wav())
        let second = try file("second.wav", Self.wav())
        let obsolete = session.reservePreparation()
        _ = session.reservePreparation()
        session.open(url: first, reservation: obsolete)
        XCTAssertNotEqual(session.url, first, "An obsolete web request must not claim the player")
        session.open(url: first)
        session.captions.configure(.init(url: first, source: Locale(identifier: "en_US"), target: nil))
        session.open(url: second)
        XCTAssertNil(session.captions.selection, "Caption work belongs to one playback item")
        try await wait { session.player.currentItem?.status != .unknown }
        XCTAssertEqual(session.url, second)
        XCTAssertEqual(session.player.currentItem?.status, .readyToPlay)
        XCTAssertEqual(UIApplication.shared.isIdleTimerDisabled, initialIdleTimerDisabled,
            "Audio playback must not prevent the screen from locking")
        XCTAssertTrue(session.setRate(1.5)); XCTAssertEqual(session.rate, 1.5)
        session.pause(); XCTAssertEqual(session.player.rate, 0)
        session.seek(.nan); XCTAssertTrue(session.elapsed.isFinite)
        session.stop(); XCTAssertNil(session.player.currentItem)
        session.open(url: first)
        session.pause()
        try await wait { session.player.currentItem?.status == .readyToPlay }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(session.player.rate, 0, "An interruption while loading must not auto-resume")
    }

    func testCaptionLanguageSearchAndOrdering() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Video captions require iOS 26") }
        let options = [
            VideoCaptionLanguage(id: "de_DE", title: "德语（德国）"),
            VideoCaptionLanguage(id: "en_GB", title: "英语（英国）"),
            VideoCaptionLanguage(id: "en_US", title: "英语（美国）"),
            VideoCaptionLanguage(id: "fr_FR", title: "法语（法国）"),
            VideoCaptionLanguage(id: "ja_JP", title: "日语（日本）", installed: true),
            VideoCaptionLanguage(id: "ko_KR", title: "韩语（韩国）", installed: true)
        ]
        let ordered = VideoCaptionLanguage.ordered(options, selected: "ko_KR", preferred: ["ko", "en", "en-US"])
        XCTAssertEqual(ordered.map(\.id), ["ko_KR", "ja_JP", "en_US", "de_DE", "en_GB", "fr_FR"])
        func ids(_ query: String) -> [String] {
            VideoCaptionLanguage.filtered(ordered, query: query).map(\.id)
        }
        for query in [" 韩语 ", "한국어", "korean", "KO_kr", "ko-KR"] {
            XCTAssertEqual(ids(query), ["ko_KR"], query)
        }
        XCTAssertEqual(ids("英语"), ["en_US", "en_GB"])
        XCTAssertEqual(ids("EN"), ["en_US", "en_GB"])
        XCTAssertEqual(ids("  "), ordered.map(\.id))
        XCTAssertTrue(ids("not-a-language").isEmpty)
    }

    @MainActor func testVideoCaptionWorkerFollowsHostingWindow() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("SpeechAnalyzer requires iOS 26") }
        let notifications = NotificationCenter()
        var starts = 0
        var stops = 0
        let window = host(VideoCaptionWorkerHost(notifications: notifications) {
            Color.clear.task {
                starts += 1
                defer { stops += 1 }
                try? await Task.sleep(for: .seconds(30))
            }
        })
        defer { window.isHidden = true; window.rootViewController = nil }
        let scene = try XCTUnwrap(window.windowScene)
        try await wait { starts == 1 }
        notifications.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        try await wait { stops == 1 }
        notifications.post(name: UIScene.willEnterForegroundNotification, object: scene)
        try await wait { starts == 2 }
        window.rootViewController = nil
        try await wait { stops == 2 }
        XCTAssertEqual(starts, 2)
    }

    @MainActor func testVideoCaptionsFollowSeeksAndDiscardStaleResults() throws {
        let model = VideoCaptions()
        let choice = VideoCaptions.Selection(url: URL(fileURLWithPath: "/test.mp4"),
                                              source: Locale(identifier: "en_US"), target: nil)
        let lines = VideoCaptionLine.joined([
            .init(start: 0, end: 0.25, text: " Good"), .init(start: 0.3, end: 0.7, text: " morning!"),
            .init(start: 0.8, end: 1.3, text: " Hello"), .init(start: 2.4, end: 2.7, text: " world"),
            .init(start: .nan, end: 0, text: "invalid")
        ])
        XCTAssertEqual(lines.map(\.text), ["Good morning!", "Hello", "world"])
        let phrases = VideoCaptionLine.joined([
            .init(start: 0, end: 4.4, text: "欢迎观看今天的视频"),
            .init(start: 4.4, end: 4.6, text: " ，"),
            .init(start: 4.6, end: 6.3, text: "明天见"),
            .init(start: 6.3, end: 6.5, text: "。")
        ])
        XCTAssertEqual(phrases.map(\.text), ["欢迎观看今天的视频，", "明天见。"])
        model.configure(choice)
        XCTAssertEqual(model.phase, .preparing)
        model.follow(10)
        XCTAssertEqual(model.selection?.id, choice.id, "Seeking during setup must not restart the download")
        model.follow(0)
        model.append(lines, for: choice.id)
        XCTAssertEqual(model.phase, .active)
        XCTAssertEqual(model.text(at: 0.1), "Good morning!")
        XCTAssertEqual(model.text(at: 0.85), "Hello")
        XCTAssertEqual(model.nextCaptionTime, 0.8)
        model.follow(1.5)
        XCTAssertEqual(model.nextCaptionTime, 2.4)
        XCTAssertNil(model.text(at: 2.0))
        model.append([.init(start: 2.4, end: 3.2, text: "revised")], for: choice.id)
        XCTAssertEqual(model.lines.count, 3)
        XCTAssertEqual(model.text(at: 2.5), "revised")
        model.follow(2.5)
        XCTAssertEqual(model.selection?.id, choice.id)
        model.follow(36)
        let next = try XCTUnwrap(model.selection?.id)
        XCTAssertNotEqual(next, choice.id)
        XCTAssertTrue(model.lines.isEmpty)
        model.append([.init(start: 36, end: 38, text: "stale")], for: choice.id)
        XCTAssertNil(model.text(at: 37))
        model.append((36..<236).map { .init(start: Double($0), end: Double($0 + 1), text: String($0)) }, for: next)
        XCTAssertLessThanOrEqual(model.lines.count, 160)
        model.follow(0)
        XCTAssertNotEqual(model.selection?.id, next)
        model.configure(nil)
        model.append(lines, for: next)
        XCTAssertNil(model.selection)
        XCTAssertEqual(model.lastLanguages?.source, choice.source)
        XCTAssertNil(model.lastLanguages?.target)
        XCTAssertEqual(model.phase, .off)
        XCTAssertNil(model.nextCaptionTime)
        XCTAssertTrue(model.lines.isEmpty)
    }

    @MainActor func testVideoCaptionWaitUsesObservedProgressAndStopsEstimatingWhenStalled() {
        let wait = VideoCaptionWait(at: 0, fraction: 0.25)
        XCTAssertNil(wait.reading(at: 0, fraction: 0.25))
        XCTAssertEqual(wait.reading(at: 1, fraction: 0.25), .elapsed(1))
        XCTAssertEqual(wait.reading(at: 4, fraction: 0.50), .remaining(8))
        XCTAssertEqual(wait.reading(at: 5, fraction: 0.50, systemEstimate: 5.1), .remaining(6))
        XCTAssertEqual(wait.reading(at: 11, fraction: 0.50, systemEstimate: 5.1), .elapsed(11))
        XCTAssertEqual(wait.reading(at: 13, fraction: 1), .elapsed(13))

        let first = VideoCaptionWait(at: 0, expectedDuration: 4.2)
        XCTAssertEqual(first.reading(at: 2), .remaining(3))
        XCTAssertEqual(first.reading(at: 5), .elapsed(5))
        let unknown = VideoCaptionWait(at: 1)
        XCTAssertEqual(unknown.reading(at: 12, systemEstimate: .infinity), .elapsed(11))
        XCTAssertEqual(unknown.reading(at: 14, fraction: 0.25), .elapsed(13))
        XCTAssertEqual(unknown.reading(at: 16, fraction: 0.5), .remaining(4))
        XCTAssertEqual(unknown.reading(at: 17, fraction: 0.1), .elapsed(16))
    }

    @MainActor func testVideoCaptionStatusDistinguishesDownloadFromEnabled() {
        let progress = Progress(totalUnitCount: -1)
        let phase = VideoCaptions.Phase.downloading(progress)
        XCTAssertTrue(phase.isPreparing)
        XCTAssertFalse(phase.isEnabled)
        XCTAssertNil(phase.fraction)
        progress.totalUnitCount = 200
        progress.completedUnitCount = 70
        XCTAssertEqual(phase.fraction, 0.35)
        progress.completedUnitCount = 200
        XCTAssertFalse(phase.isEnabled, "A complete byte count does not mean installation and setup succeeded")
        XCTAssertFalse(VideoCaptions.Phase.preparingTranslation.isEnabled)
        XCTAssertTrue(VideoCaptions.Phase.recognizing.isEnabled)
        XCTAssertTrue(VideoCaptions.Phase.finished.isEnabled)
        XCTAssertFalse(VideoCaptions.Phase.failed.isEnabled)
    }

    @MainActor func testHLSCaptionsReadCurrentRenditionAndDetachWithoutChangingPlayback() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("Native HLS sample output requires iOS 27") }
        var files: [String: Data] = [:]
        var playlist = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        for index in 0..<4 {
            let segment = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "segment\(index)",
                withExtension: "ts", subdirectory: "ReadingFixtures/HLSFragments"))
            files["/segment\(index).ts"] = try Data(contentsOf: segment)
            playlist += "#EXTINF:2.0,\nsegment\(index).ts\n"
        }
        files["/index.m3u8"] = Data((playlist + "#EXT-X-ENDLIST\n").utf8)
        files["/stream"] = files["/index.m3u8"]
        let server = try DownloadPlaybackHTTPFixture(files: files,
            responseHeaders: ["/stream": ["Content-Type": "application/vnd.apple.mpegurl"]])
        let root = try await server.start()
        defer { server.stop() }
        server.releaseDownloads()
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                                 channels: 1, interleaved: false))
        for path in ["index.m3u8", "stream"] {
            let item = AVPlayerItem(url: root.appendingPathComponent(path))
            let player = AVPlayer(playerItem: item)
            player.volume = 0
            player.play()
            defer { player.pause() }
            try await wait { player.currentTime().seconds > 0.2 }
            XCTAssertTrue(VideoCaptionInput.usesPlayer(asset: item.asset, item: item))
            XCTAssertTrue(VideoCaptionInput.isPlaylist(item))
            let canDownload = try await VideoCaptionInput.hasAudio(asset: item.asset, track: nil, online: true, item: item)
            XCTAssertTrue(canDownload, "The playing rendition supplies audio even when the manifest has no asset tracks")
            let existing = item.outputs
            var previous: VideoCaptionInput?
            for pass in 0...1 {
                if pass == 1 {
                    await player.seek(to: CMTime(seconds: 3, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
                let input = try await VideoCaptionInput(asset: item.asset, item: item, track: nil, format: format)
                let position = player.currentTime().seconds
                try await input.start(at: position)
                defer { input.stop() }
                previous?.stop()
                XCTAssertNil(item.audioMix)
                XCTAssertEqual(item.outputs.count, existing.count + 1)
                let deadline = ContinuousClock.now + .seconds(6)
                var frames = 0
                var end = position - 0.5
                while frames < 16000, let chunk = try await input.next(clock: {
                    if ContinuousClock.now > deadline { throw URLError(.timedOut) }
                    return player.currentTime().seconds
                }) {
                    let start = try XCTUnwrap(chunk.bufferStartTime).seconds
                    XCTAssertGreaterThanOrEqual(start, end - 0.00001)
                    XCTAssertEqual(chunk.buffer.format, format)
                    frames += Int(chunk.buffer.frameLength)
                    end = start + Double(chunk.buffer.frameLength) / format.sampleRate
                }
                XCTAssertGreaterThanOrEqual(frames, 16000, "\(path), pass \(pass), started at \(position)")
                input.stop()
                previous = input
                XCTAssertEqual(item.outputs, existing)
                let before = player.currentTime().seconds
                try await wait { player.currentTime().seconds > before + 0.1 }
            }
        }
    }

    @MainActor func testOnlineCaptionAudioUsesPlayerAndDetachesCleanly() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("SpeechAnalyzer requires iOS 26") }
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let server = try DownloadPlaybackHTTPFixture(files: ["/movie.mp4": Data(contentsOf: fixture)])
        let root = try await server.start()
        defer { server.stop() }
        server.releaseDownloads()
        let item = AVPlayerItem(url: root.appendingPathComponent("movie.mp4"))
        let player = AVPlayer(playerItem: item)
        player.volume = 0
        player.play()
        defer { player.pause() }
        try await wait { player.currentTime().seconds > 0 }
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                                 channels: 1, interleaved: false))
        let input = try await VideoCaptionInput(asset: item.asset, item: item, track: nil, format: format)
        try await input.start(at: player.currentTime().seconds)
        defer { input.stop() }
        XCTAssertNotNil(item.audioMix)
        let began = ProcessInfo.processInfo.systemUptime
        var frames = 0
        var end: Double = -.infinity
        while frames < 24000, let chunk = try await input.next(clock: {
            if ProcessInfo.processInfo.systemUptime - began > 10 { throw URLError(.timedOut) }
            return player.currentTime().seconds
        }) {
            let start = try XCTUnwrap(chunk.bufferStartTime).seconds
            XCTAssertGreaterThanOrEqual(start, end - 0.00001)
            let pcm = chunk.buffer
            XCTAssertEqual(pcm.format.sampleRate, 16000)
            XCTAssertEqual(pcm.format.channelCount, 1)
            frames += Int(pcm.frameLength)
            end = start + Double(pcm.frameLength) / pcm.format.sampleRate
        }
        XCTAssertGreaterThanOrEqual(frames, 24000)
        input.stop()
        XCTAssertNil(item.audioMix)
        let before = player.currentTime().seconds
        try await wait { player.currentTime().seconds > before + 0.25 }
        let existing = AVMutableAudioMix()
        item.audioMix = existing
        let second = try await VideoCaptionInput(asset: item.asset, item: item, track: nil, format: format)
        do {
            try await second.start(at: before)
            XCTFail("Captions must preserve an existing mix")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .featureUnsupported)
        }
        second.stop()
        XCTAssertNotNil(item.audioMix)
    }

    @MainActor func testLiveTranslationCatchesUpOnlyUnchangedVisiblePhrases() async throws {
        let choice = VideoCaptions.Selection(url: URL(fileURLWithPath: "/test.mp4"),
                                             source: Locale(identifier: "ja_JP"), target: .init(identifier: "zh-Hans"))
        let captions = VideoCaptions()
        captions.configure(choice)
        let translator = VideoCaptionTranslation { texts in
            XCTAssertEqual(texts, ["first", "next"])
            return [1: "下一句", 0: "第一句"]
        }
        let originals = [VideoCaptionLine(start: 0, end: 1, text: "expired"),
                         VideoCaptionLine(start: 1, end: 3, text: "first"),
                         VideoCaptionLine(start: 3, end: 5, text: "next")]
        captions.append(originals, for: choice.id)
        translator.remember(originals, at: 0)
        captions.follow(1.5)
        let pending = translator.takePending(at: captions.playhead)
        XCTAssertTrue(translator.takePending(at: captions.playhead).isEmpty)
        let result = try await translator.translate(pending)
        let translated = try XCTUnwrap(result)
        captions.append([.init(start: 3, end: 5, text: "revision")], for: choice.id)
        captions.replacePending(pending, with: translated, for: choice.id)
        XCTAssertEqual(captions.text(at: 1.5), "第一句")
        XCTAssertEqual(captions.text(at: 3.5), "revision")
        captions.follow(20)
        let next = try XCTUnwrap(captions.selection?.id)
        captions.append(originals, for: next)
        captions.follow(1.5)
        captions.append(originals, for: try XCTUnwrap(captions.selection?.id))
        captions.replacePending(pending, with: translated, for: choice.id)
        XCTAssertEqual(captions.text(at: 1.5), "first")
    }

    @MainActor func testCaptionTranslationRecoversAfterSingleAndRepeatedFailures() async throws {
        var attempts = 0
        let translator = VideoCaptionTranslation { _ in
            attempts += 1
            if attempts == 2 || attempts == 6 { return [0: "译文"] }
            if attempts == 3 { return [0: " ", 99: "invalid"] }
            throw CocoaError(.featureUnsupported)
        }
        let original = [VideoCaptionLine(start: 4, end: 6, text: "source")]
        var output: [String?] = []
        for time in [0.0, 1, 2, 3, 4, 5, 20] {
            let batch = try await translator.translate(original, now: time)
            output.append(batch?.first?.text)
        }
        XCTAssertEqual(output, [nil, "译文", nil, nil, nil, nil, "译文"])
        XCTAssertEqual(attempts, 6)
        XCTAssertEqual(original.first?.text, "source")
    }

    func testLateLiveCaptionRemainsReadable() {
        let phrase = VideoCaptionLine(start: 10, end: 12, text: "hello")
        let next = VideoCaptionLine(start: 12, end: 14, text: "next")
        XCTAssertEqual(VideoCaptionLine.livePhrases([phrase, next], at: 11), [phrase, next])
        XCTAssertEqual(VideoCaptionLine.livePhrases([phrase, next], at: 12), [next])
        XCTAssertEqual(VideoCaptionLine.livePhrases([phrase, next], at: 16), [next])
        let late = VideoCaptionLine.live([phrase], at: 13)
        XCTAssertEqual(late.first?.start, 10)
        XCTAssertEqual(late.first?.end, 15)
        XCTAssertEqual(VideoCaptionLine.live([phrase], at: 7), [phrase])
    }

    @MainActor func testVideoCaptionsDecodeAudioAtPlaybackTime() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("SpeechAnalyzer requires iOS 26") }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                                 channels: 1, interleaved: false))
        let asset = AVURLAsset(url: url)
        let canDownload = try await VideoCaptionInput.hasAudio(asset: asset, track: nil, online: false)
        XCTAssertTrue(canDownload)
        let input = try await VideoCaptionAudio(asset: asset, format: format)
        try await input.startReading(at: 3)
        var end: Double = 3
        var samples = 0
        while let item = try await input.next(clock: { 3 }) {
            let start = try XCTUnwrap(item.bufferStartTime).seconds
            XCTAssertEqual(start, end, accuracy: 0.03)
            XCTAssertEqual(item.buffer.format.sampleRate, 16000)
            XCTAssertEqual(item.buffer.format.channelCount, 1)
            samples += Int(item.buffer.frameLength)
            end = start + Double(item.buffer.frameLength) / 16000
        }
        XCTAssertEqual(Double(samples) / 16000, 5, accuracy: 0.05)
        XCTAssertEqual(end, 8, accuracy: 0.05)
        let silent = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "playback-hevc-hev1-no-audio", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        for online in [false, true] {
            let hasAudio = try await VideoCaptionInput.hasAudio(asset: AVURLAsset(url: silent), track: nil, online: online)
            XCTAssertFalse(hasAudio, "Do not download a language pack for a movie without audio")
        }
        do {
            _ = try await VideoCaptionAudio(asset: AVURLAsset(url: silent), format: format)
            XCTFail("A silent movie must not start a speech session")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .featureUnsupported)
        }
    }

    @MainActor func testVideoOrientationAndMiniPlayerSeek() {
        XCTAssertTrue(MediaSession.prefersLandscape(width: 1920, height: 1080))
        XCTAssertFalse(MediaSession.prefersLandscape(width: 1080, height: 1920))
        XCTAssertFalse(MediaSession.prefersLandscape(width: 1000, height: 1000))
        XCTAssertEqual(MiniPlayerDocking.seekTarget(current: 50, duration: 120, translation: 90), 80)
        XCTAssertEqual(MiniPlayerDocking.seekTarget(current: 5, duration: 120, translation: -90), 0)
        XCTAssertNil(MiniPlayerDocking.seekTarget(current: 5, duration: 0, translation: 90))
    }
    @MainActor func testTXTReaderRendersSearchesAndChangesAppearance() async throws {
        let chunks = ["第一章\nSoulo first chapter " + String(repeating: "Readable text. ", count: 100), "第二章\nThe second chapter has a lighthouse."]
        let book = LibraryBook(id: UUID().uuidString, name: "Test", fileName: "test.txt")
        let controller = BookReaderController(book: book)
        let window = host(BookWebSurface(data: Data(), textData: try JSONEncoder().encode(chunks), format: .text, controller: controller))
        defer { window.isHidden = true }
        try await wait { controller.ready || controller.error != nil }
        XCTAssertNil(controller.error); XCTAssertTrue(controller.ready)
        XCTAssertEqual(controller.toc.count, 2)
        let text = try await controller.webView?.evaluateJavaScript("document.querySelector('foliate-view').renderer.getContents()[0].doc.body.textContent") as? String
        XCTAssertTrue(text?.contains("Soulo first chapter") == true, text ?? "No content")
        controller.go("1")
        try await Task.sleep(for: .milliseconds(300))
        let second = try await controller.webView?.evaluateJavaScript("document.querySelector('foliate-view').renderer.getContents()[0].doc.body.textContent") as? String
        XCTAssertTrue(second?.contains("lighthouse") == true)
        controller.theme = "dark"; controller.size = 24; controller.style()
        controller.search("lighthouse")
        try await wait { !controller.results.isEmpty || controller.error != nil }
        XCTAssertFalse(controller.results.isEmpty)
    }
    @MainActor func testMOBIAndPrintReplicaAndDRMRejection() async throws {
        for variant in ["mobi", "azw4", "protected"] {
            var text = Data("<html><body><h1>Soulo sample</h1><p>Original test content for the local reader.</p></body></html>".utf8)
            if variant == "azw4" {
                let pdf = Self.pdf()
                text = Data(repeating: 0, count: 20); text.replaceSubrange(0..<4, with: Data("%MOP".utf8))
                Self.be32(&text, 12, 20); Self.be32(&text, 16, UInt32(pdf.count)); text.append(pdf)
            }
            let bytes = Self.mobi(text, encrypted: variant == "protected")
            let controller = BookReaderController(book: LibraryBook(id: UUID().uuidString, name: "Sample", fileName: "sample." + variant))
            let window = host(BookWebSurface(data: bytes, textData: nil, format: .mobi, controller: controller))
            defer { window.isHidden = true }
            try await wait { controller.ready || controller.error != nil || controller.replicaPDF != nil }
            if variant == "protected" { XCTAssertTrue(controller.error?.contains("DRM") == true) }
            else if variant == "azw4" { XCTAssertNotNil(controller.replicaPDF.flatMap(PDFDocument.init(data:))) }
            else { XCTAssertNil(controller.error); XCTAssertTrue(controller.ready) }
        }
    }
    @MainActor func testEPUBRendersChaptersAndBlocksBookScripts() async throws {
        let content = root.appendingPathComponent("epub"); try FileManager.default.createDirectory(at: content.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try "application/epub+zip".write(to: content.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)
        try "<container xmlns='urn:oasis:names:tc:opendocument:xmlns:container' version='1.0'><rootfiles><rootfile full-path='content.opf' media-type='application/oebps-package+xml'/></rootfiles></container>".write(to: content.appendingPathComponent("META-INF/container.xml"), atomically: true, encoding: .utf8)
        try "<package xmlns='http://www.idpf.org/2007/opf' version='3.0' unique-identifier='id'><metadata xmlns:dc='http://purl.org/dc/elements/1.1/'><dc:title>Soulo EPUB</dc:title><dc:identifier id='id'>test</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id='c1' href='chapter.xhtml' media-type='application/xhtml+xml'/><item id='nav' href='nav.xhtml' media-type='application/xhtml+xml' properties='nav'/></manifest><spine><itemref idref='c1'/></spine></package>".write(to: content.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)
        try "<html xmlns='http://www.w3.org/1999/xhtml'><head><title>Chapter</title></head><body><h1>Soulo EPUB chapter</h1><p>Readable test content. 汉语阅读 頭髮</p><code>汉语阅读</code><script>parent.bookScriptExecuted = true</script></body></html>".write(to: content.appendingPathComponent("chapter.xhtml"), atomically: true, encoding: .utf8)
        try "<html xmlns='http://www.w3.org/1999/xhtml' xmlns:epub='http://www.idpf.org/2007/ops'><body><nav epub:type='toc'><ol><li><a href='chapter.xhtml'>First chapter</a></li></ol></nav></body></html>".write(to: content.appendingPathComponent("nav.xhtml"), atomically: true, encoding: .utf8)
        let zip = root.appendingPathComponent("test.epub")
        XCTAssertTrue(SSZipArchive.createZipFile(atPath: zip.path, withContentsOfDirectory: content.path))
        let controller = BookReaderController(book: LibraryBook(id: UUID().uuidString, name: "EPUB", fileName: "test.epub"))
        let window = host(BookWebSurface(data: try Data(contentsOf: zip), textData: nil, format: .epub, controller: controller))
        defer { window.isHidden = true }
        try await wait { controller.ready || controller.error != nil }
        XCTAssertNil(controller.error); XCTAssertTrue(controller.ready)
        XCTAssertEqual(controller.toc.first?.label, "First chapter")
        let executed = try await controller.webView?.evaluateJavaScript("window.bookScriptExecuted === true") as? Bool
        XCTAssertEqual(executed, false)
        controller.chineseDisplay = "traditional"; controller.style()
        let web = try XCTUnwrap(controller.webView)
        var converted = ""
        for _ in 0..<50 {
            converted = (try await web.evaluateJavaScript("document.querySelector('foliate-view').renderer.getContents()[0].doc.querySelector('p').textContent") as? String) ?? ""
            if converted.contains("漢語閱讀") { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(converted.contains("漢語閱讀 頭髮"), converted)
        let code = try await web.evaluateJavaScript("document.querySelector('foliate-view').renderer.getContents()[0].doc.querySelector('code').textContent") as? String
        XCTAssertEqual(code, "汉语阅读", "Code examples must not be converted")

    }
    func testRAR4RAR5UnicodeEncryptionCRCAndVolumes() throws {
        let bundle = Bundle(for: Self.self)
        for name in ["test", "multibyte", "multibyte.v4", "encrypted", "encrypted-header"] {
            let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "rar", subdirectory: "ReadingFixtures"))
            let password = name.hasPrefix("encrypted") ? "password" : nil
            let entries = try ArchiveService.list(url, password: password)
            XCTAssertFalse(entries.isEmpty, name)
            let extracted = try ArchiveService.extract(url, to: root, password: password)
            for entry in entries where !entry.directory {
                XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent(entry.path)).count, Int(entry.size), name)
            }
            if password != nil { XCTAssertThrowsError(try ArchiveService.extract(url, to: root, password: "wrong")) }
        }
        for name in ["badcrc", "volumes.part1"] {
            let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "rar", subdirectory: "ReadingFixtures"))
            XCTAssertThrowsError(try ArchiveService.extract(url, to: root))
        }
    }
    @MainActor func testRealKF8AndHuffDicAndPalmDocSamples() async throws {
        for name in ["sample-obfuscated-fonts", "sample-unicode-huffdic", "sample-textread"] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "mobi", subdirectory: "ReadingFixtures"))
            let data = try Data(contentsOf: url)
            let format = try BookFormat.detect(data, extension: "mobi")
            if format == .palmDoc {
                let text = try TextBookDecoder.palmDoc(data)
                XCTAssertGreaterThan(text.count, 1000)
                continue
            }
            let controller = BookReaderController(book: LibraryBook(id: UUID().uuidString, name: name, fileName: name + ".azw3"))
            let window = host(BookWebSurface(data: data, textData: nil, format: format, controller: controller))
            defer { window.isHidden = true }
            try await wait { controller.ready || controller.error != nil }
            XCTAssertNil(controller.error, name); XCTAssertTrue(controller.ready, name)
            let text = try await controller.webView?.evaluateJavaScript("document.querySelector('foliate-view').renderer.getContents()[0].doc.body.textContent") as? String
            XCTAssertFalse(text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true, name)
        }
    }
    @MainActor func testArticleExtractionSanitizesAndPreservesOriginalPage() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let paragraph = String(repeating: "这是用于验证阅读模式的原创测试文章，段落需要有足够内容。", count: 30)
        webView.loadHTMLString("<html><head><title>Soulo article</title></head><body><article><h1>Article title</h1><p>" + paragraph + "</p><p onclick='alert(1)'>" + paragraph + "</p><form><input value='private'></form><script>window.original = true</script></article><a rel='next' href='/chapter2'>下一章</a></body></html>", baseURL: URL(string: "https://reader.test/chapter1"))
        for _ in 0..<100 {
            if (try? await webView.evaluateJavaScript("document.querySelectorAll('article p').length")) as? Int == 2 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let article: ReaderArticle
        do { article = try await ArticleReader.extract(webView) }
        catch { let e = error as NSError; XCTFail("Article extraction: \(e.domain) \(e.code) \(e.userInfo)"); return }
        XCTAssertTrue(article.text.contains("原创测试文章"))
        XCTAssertFalse(article.html.contains("onclick")); XCTAssertFalse(article.html.contains("<form")); XCTAssertFalse(article.html.contains("<script"))
        XCTAssertEqual(article.next?.absoluteString, "https://reader.test/chapter2")
        let untouched = try await webView.evaluateJavaScript("document.querySelector('input').value") as? String
        XCTAssertEqual(untouched, "private")
    }
    @MainActor func testRestoringOutOfRangeBookProgressKeepsBookmarksUsable() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        var book = LibraryBook(id: "progress-fixture", name: "Progress fixture", fileName: "book.pdf")
        book.location = "page-1"
        book.fraction = 1e100
        try JSONEncoder().encode([book]).write(to: file)

        let library = BookLibrary(metadata: file)
        XCTAssertEqual(library.books.first?.fraction, 1)
        library.bookmark(book.id)
        XCTAssertEqual(library.books.first?.bookmarks.first?.label, "100%")
    }

    @MainActor func testBookshelfDeduplicatesRestoresProgressAndFollowsMovedFiles() async throws {
        let metadata = root.appendingPathComponent("shelf.json")
        let library = BookLibrary(metadata: metadata)
        let input = try file("Soulo-test-" + UUID().uuidString + ".txt")
        let book = try await library.add(input)
        defer { try? FileManager.default.removeItem(at: book.url) }
        let duplicate = try await library.add(input)
        XCTAssertEqual(duplicate.id, book.id); XCTAssertEqual(library.books.count, 1)
        library.update(book.id, location: "epubcfi(/6/2!/4/2)", fraction: 0.4)
        library.bookmark(book.id); library.bookmark(book.id)
        let restored = BookLibrary(metadata: metadata)
        XCTAssertEqual(restored.books.first?.fraction, 0.4)
        XCTAssertEqual(restored.books.first?.bookmarks.count, 1)
        let moved = BookLibrary.directory.appendingPathComponent("moved-" + UUID().uuidString + ".txt")
        try FileManager.default.moveItem(at: book.url, to: moved)
        defer { try? FileManager.default.removeItem(at: moved) }
        XCTAssertEqual(book.url.standardizedFileURL, moved.standardizedFileURL)
    }
    @MainActor func testPendingAudioActivationCannotRestartPausedOrReplacedMedia() async throws {
        let session = MediaSession.shared
        defer { session.stop() }
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        session.open(url: fixture, persistPosition: false, autoplay: false)
        try await wait { session.player.currentItem?.status == .readyToPlay }
        session.play()
        session.pause()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(session.isPlaybackRequested)
        XCTAssertEqual(session.player.rate, 0)
        session.play()
        session.open(url: fixture, persistPosition: false, autoplay: false)
        try await wait { session.player.currentItem?.status == .readyToPlay }
        XCTAssertFalse(session.isPlaybackRequested)
        XCTAssertEqual(session.player.rate, 0)
        session.play()
        session.stop()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(session.player.currentItem)
        XCTAssertFalse(session.isPlaybackRequested)
        XCTAssertNil(session.error)
    }

    @MainActor func testNativePlaybackActuallyAdvancesAtSupportedRates() async throws {
        let session = MediaSession.shared
        let old = session.rate
        defer { session.setRate(old); session.stop() }
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let url = try file("rates.mp4", Data(contentsOf: fixture))
        session.open(url: url, persistPosition: false, autoplay: false, initialRate: 1)
        try await wait { session.player.currentItem?.status == .readyToPlay }
        session.play()
        try await wait { session.player.currentTime().seconds > 0.25 }
        XCTAssertTrue(session.setRate(0.5))
        let switchedAt = session.player.currentTime().seconds
        try await wait { session.player.rate == 0.5 && session.player.currentTime().seconds > switchedAt + 0.1 }
        session.pause()
        for rate: Float in [0.5, 1, 2, 4, 8, 16] {
            let positioned = await session.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            XCTAssertTrue(positioned)
            let accepted = session.setRate(rate)
            if !accepted { XCTAssertGreaterThan(rate, 2); print("MEDIA_RATE \(rate): unavailable for this asset; UI rejects it"); continue }
            session.play()
            // Readiness is not the same as starting playback: exclude audio-route
            // warm-up before measuring the actual clock advancement.
            try await wait { session.player.timeControlStatus == .playing && session.player.currentTime().seconds > 0 }
            let start = session.player.currentTime().seconds
            try await Task.sleep(for: .milliseconds(250))
            let elapsed = session.player.currentTime().seconds - start
            XCTAssertGreaterThan(elapsed, Double(rate) * 0.1, "Rate \(rate) did not advance")
            XCTAssertEqual(session.player.rate, rate)
            print("MEDIA_RATE \(rate): elapsed=\(elapsed) in 0.25 s, actual rate=\(session.player.rate)")
            session.pause()
        }
    }
    @MainActor func testLocalVideoStartsAtHalfSpeedAndResumesAfterSeek() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let url = try file("half-speed.mp4", Data(contentsOf: fixture))
        let session = MediaSession.shared
        let oldRate = session.rate
        defer { session.setRate(oldRate); session.stop() }
        session.setRate(0.5)
        session.open(url: url)
        try await wait { session.player.currentTime().seconds > 0.2 }
        XCTAssertNil(session.error)
        XCTAssertEqual(session.player.rate, 0.5)
        session.pause()
        session.seek(2)
        try await wait { abs(session.player.currentTime().seconds - 2) < 0.1 }
        session.play()
        try await wait { session.player.currentTime().seconds > 2.2 }
        XCTAssertNil(session.error)
        XCTAssertEqual(session.player.rate, 0.5)
    }

    @MainActor func testLocalVideoAdvancesAfterSeekAndResume() async throws {
        let initialIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let url = try file("video-playback.mp4", Data(contentsOf: fixture))
        let session = MediaSession.shared
        let oldRate = session.rate
        defer { session.setRate(oldRate); session.stop() }
        session.setRate(1)
        session.open(url: url)
        try await wait { session.hasVideo && session.player.currentTime().seconds > 0.2
            && UIApplication.shared.isIdleTimerDisabled }
        XCTAssertTrue(session.videoIsLandscape, "The fullscreen direction must be known when video controls appear")
        XCTAssertNil(session.error)
        session.pause()
        XCTAssertEqual(UIApplication.shared.isIdleTimerDisabled, initialIdleTimerDisabled)
        session.seek(3)
        try await wait { abs(session.player.currentTime().seconds - 3) < 0.1 }
        session.play()
        try await wait { session.player.currentTime().seconds > 3.3 }
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        XCTAssertNil(session.error)
        XCTAssertTrue(session.playing)
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
        session.stop()
        XCTAssertEqual(UIApplication.shared.isIdleTimerDisabled, initialIdleTimerDisabled)
    }

    @MainActor func testHTMLMediaRatesUseActualElementValues() async throws {
        let web = WKWebView()
        web.loadHTMLString("<video id='v'></video><audio></audio>", baseURL: nil)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("document.querySelectorAll('video,audio').length")) as? Int == 2 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        for rate in [0.5, 2, 8, 16] {
            let result = try await WebMediaPlaybackBridge.setRate(rate, on: web)
            XCTAssertEqual(result, [rate, rate])
        }
        do { _ = try await WebMediaPlaybackBridge.setRate(99, on: web); XCTFail("Reject out-of-range speed") } catch {}
    }
    @MainActor func testPDFSearchAndPageNavigation() async throws {
        let pdf = Self.pdf()
        let document = try XCTUnwrap(PDFDocument(data: pdf))
        XCTAssertEqual(document.pageCount, 1)
        XCTAssertEqual(document.findString("Soulo", withOptions: [.caseInsensitive]).count, 1)
        let controller = BookReaderController(book: LibraryBook(id: UUID().uuidString, name: "PDF", fileName: "sample.pdf"))
        let window = host(PDFBookSurface(data: pdf, controller: controller)); defer { window.isHidden = true }
        try await wait { controller.pdfView != nil }
        controller.search("Soulo"); XCTAssertFalse(controller.results.isEmpty)
        controller.go("0"); XCTAssertNotNil(controller.pdfView?.currentPage)
    }
    @MainActor func testFloatingPlayerPreservesDirectoryNavigation() async throws {
        final class Route: ObservableObject { @Published var directory = false }
        struct Harness: View {
            @ObservedObject var route: Route
            var body: some View {
                NavigationStack {
                    Text("Root")
                        .mediaPlayerNavigation()
                        .navigationDestination(isPresented: $route.directory) {
                            Text("Directory").navigationTitle("Directory").mediaPlayerNavigation()
                        }
                }
            }
        }
        func navigation(in controller: UIViewController?) -> UINavigationController? {
            guard let controller else { return nil }
            if let navigation = controller as? UINavigationController { return navigation }
            return controller.children.compactMap { navigation(in: $0) }.first
        }
        let route = Route()
        let window = host(Harness(route: route))
        defer { window.isHidden = true; MediaSession.shared.expanded = false }
        try await wait { navigation(in: window.rootViewController) != nil }
        let nav = try XCTUnwrap(navigation(in: window.rootViewController))
        route.directory = true
        try await wait { nav.viewControllers.count == 2 && nav.transitionCoordinator == nil }
        let directory = try XCTUnwrap(nav.topViewController)
        MediaSession.shared.expanded = true
        try await wait { nav.viewControllers.count == 3 && nav.transitionCoordinator == nil }
        XCTAssertTrue(nav.viewControllers[1] === directory, "Opening the player must retain the directory")
        XCTAssertTrue(route.directory)
        nav.popViewController(animated: false)
        try await wait { nav.viewControllers.count == 2 }
        XCTAssertTrue(nav.topViewController === directory)
    }

    @MainActor func testFloatingPlayerOpensFromEveryLibrarySection() async throws {
        final class Route: ObservableObject { @Published var library = false }
        struct Harness: View {
            @ObservedObject var route: Route
            let section: LibrarySection
            let search: SearchViewModel
            var body: some View {
                NavigationStack {
                    Text("Root").mediaPlayerNavigation()
                        .navigationDestination(isPresented: $route.library) {
                            LibraryView(initialSection: section, searchVM: search)
                        }
                }
            }
        }
        func navigation(in controller: UIViewController?) -> UINavigationController? {
            guard let controller else { return nil }
            if let navigation = controller as? UINavigationController { return navigation }
            return controller.children.compactMap { navigation(in: $0) }.first
        }
        let session = MediaSession.shared
        session.stop()
        let container = try LibraryStore(inMemory: true)
        let key = "mini-player-library-" + UUID().uuidString
        let tabs = TabManager(storageKey: key)
        defer { session.stop(); UserDefaults.standard.removeObject(forKey: key) }
        for section in LibrarySection.allCases {
            print("LIBRARY_EXPANSION stage=mount section=\(section.rawValue)")
            let route = Route(), search = SearchViewModel()
            let window = host(Harness(route: route, section: section, search: search)
                .environmentObject(tabs).environmentObject(search)
                .environmentObject(LanguageManager.shared).environmentObject(ThemeManager.shared)
                .environment(\.managedObjectContext, (container).mainContext))
            defer { window.isHidden = true; window.rootViewController = nil }
            try await wait { navigation(in: window.rootViewController) != nil }
            let nav = try XCTUnwrap(navigation(in: window.rootViewController))
            route.library = true
            print("LIBRARY_EXPANSION stage=push-library section=\(section.rawValue)")
            try await wait { nav.viewControllers.count == 2 && nav.transitionCoordinator == nil }
            let library = try XCTUnwrap(nav.topViewController)
            print("LIBRARY_EXPANSION stage=expand-player section=\(section.rawValue)")
            session.expanded = true
            try await wait { nav.viewControllers.count == 3 && nav.transitionCoordinator == nil }
            XCTAssertEqual(nav.viewControllers.count, 3, "Floating-player expansion must work from \(section)")
            XCTAssertFalse(session.expanded, "The request must be consumed by the active page")
            XCTAssertTrue(nav.viewControllers[1] === library, "Opening playback must preserve the library page")
            print("LIBRARY_EXPANSION stage=player-presented section=\(section.rawValue)")
            if nav.viewControllers.count == 3 {
                print("LIBRARY_EXPANSION stage=pop-player section=\(section.rawValue)")
                nav.popViewController(animated: false)
                print("LIBRARY_EXPANSION stage=popped-player section=\(section.rawValue)")
                try await wait { nav.viewControllers.count == 2 }
                XCTAssertTrue(nav.topViewController === library)
                session.expanded = true
                print("LIBRARY_EXPANSION stage=reexpand-player section=\(section.rawValue)")
                try await wait { nav.viewControllers.count == 3 && nav.transitionCoordinator == nil }
                XCTAssertEqual(nav.viewControllers.count, 3, "A second expansion must still work from \(section)")
            }
            session.expanded = false
            window.isHidden = true; window.rootViewController = nil
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor private func host<V: View>(_ view: V) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene); window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        window.rootViewController = UIHostingController(rootView: view); window.makeKeyAndVisible(); window.layoutIfNeeded()
        return window
    }
    @MainActor private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 { if condition() { return }; try await Task.sleep(for: .milliseconds(25)) }
        XCTFail("Timed out waiting for reading tool state")
    }
    static func be32(_ data: inout Data, _ offset: Int, _ value: UInt32) { for i in 0..<4 { data[offset+i] = UInt8((value >> ((3-i)*8)) & 255) } }
    static func mobi(_ text: Data, encrypted: Bool = false) -> Data {
        var data = Data(repeating: 0, count: 96)
        data.replaceSubrange(60..<68, with: Data("BOOKMOBI".utf8)); data[77] = 2
        be32(&data, 78, 96); be32(&data, 86, 352)
        var header = Data(repeating: 0, count: 256)
        header[1] = 1; header[9] = 1; header[10] = 16; header[13] = encrypted ? 2 : 0
        be32(&header, 4, UInt32(text.count)); header.replaceSubrange(16..<20, with: Data("MOBI".utf8))
        be32(&header, 20, 232); be32(&header, 24, 2); be32(&header, 28, 65001); be32(&header, 36, 6)
        be32(&header, 84, 248); be32(&header, 88, 5); be32(&header, 108, 2); be32(&header, 244, UInt32.max)
        header.replaceSubrange(248..<253, with: Data("Soulo".utf8)); data.append(header); data.append(text); return data
    }
    @MainActor static func pdf() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 500)).pdfData { context in
            context.beginPage(); ("Soulo PDF sample" as NSString).draw(at: CGPoint(x: 20, y: 30), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
        }
    }
    static func wav() -> Data {
        let count: UInt32 = 44100 * 2
        var data = Data("RIFF".utf8)
        func le(_ number: UInt32) -> Data { var n = number.littleEndian; return withUnsafeBytes(of: &n) { Data($0) } }
        data.append(le(36 + count)); data.append(Data("WAVEfmt ".utf8)); data.append(le(16))
        data.append(contentsOf: [1,0,1,0]); data.append(le(44100)); data.append(le(88200)); data.append(contentsOf: [2,0,16,0]); data.append(Data("data".utf8)); data.append(le(count)); data.append(Data(repeating: 0, count: Int(count))); return data
    }
}

private final class TransferPortBox: @unchecked Sendable {
    private let lock = NSLock()
    private var port: UInt16 = 0
    func set(_ value: UInt16) { lock.lock(); port = value; lock.unlock() }
    func get() -> UInt16 { lock.lock(); defer { lock.unlock() }; return port }
}
