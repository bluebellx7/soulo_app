import XCTest
import SwiftUI
import WebKit
import QuickLook
@testable import Soulo

final class BrowsingRefinementTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("refinement-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @MainActor func testExtensionlessAndMisnamedImagesGetPreviewableAliasesWithoutChangingOriginals() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
            UIColor.orange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        for (name, data, ext) in [("extensionless", image.jpegData(compressionQuality: 0.8)!, "jpeg"),
                                  ("wrong.txt", image.pngData()!, "png"),
                                  (String(repeating: "a", count: 250), image.pngData()!, "png")] {
            let url = root.appendingPathComponent(name); try data.write(to: url)
            let info = FilePresentation.inspect(url)
            XCTAssertEqual(info.kind, .image); XCTAssertEqual(info.fileExtension, ext)
            let prepared = try PreparedFilePreview.prepare(url)
            XCTAssertEqual(prepared.url.pathExtension, ext)
            XCTAssertTrue(QLPreviewController.canPreview(prepared.url as NSURL))
            XCTAssertNotNil(UIImage(contentsOfFile: prepared.url.path))
            prepared.removeTemporaryFile()
            XCTAssertEqual(try Data(contentsOf: url), data)
            XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.url.path))
        }
    }
    func testFileTypesAndOriginalPreviewLifetime() throws {
        for (ext,kind) in [("mp4",FilePresentation.Kind.video),("mp3",.audio),("pdf",.pdf),("epub",.book),("7z",.archive),
                           ("txt",.text),("bin",.other),("soulohls",.video),("docx",.document),("odt",.document),
                           ("xlsx",.spreadsheet),("csv",.spreadsheet),("pptx",.presentation),("key",.presentation),
                           ("swift",.code),("otf",.font),("tar",.archive),("xz",.archive),("ape",.audio),("rmvb",.video)] {
            let url = root.appendingPathComponent("sample." + ext); try Data().write(to: url)
            XCTAssertEqual(FilePresentation.inspect(url).kind, kind)
            let preview = try PreparedFilePreview.prepare(url); XCTAssertNil(preview.temporaryDirectory)
            preview.removeTemporaryFile(); XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @MainActor func testRemovingBookDeletesOnlyItsCoverAndPreservesOriginalFile() throws {
        let removed = LibraryBook(id: UUID().uuidString, name: "Removed",
            fileName: "cover-cleanup-\(UUID().uuidString).txt")
        let retained = LibraryBook(id: UUID().uuidString, name: "Retained", fileName: "retained.txt")
        let metadata = root.appendingPathComponent("books.json")
        try JSONEncoder().encode([removed, retained]).write(to: metadata)
        try FileManager.default.createDirectory(at: BookLibrary.directory, withIntermediateDirectories: true)
        let original = Data("Keep the original book".utf8)
        try original.write(to: removed.url)
        defer {
            for url in [removed.url, removed.coverURL, retained.coverURL] {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let library = BookLibrary(metadata: metadata)
        library.storeCover(removed.id, data: Data("Removed cover".utf8))
        library.storeCover(retained.id, data: Data("Retained cover".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: removed.coverURL.path))
        library.remove(removed.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: removed.coverURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: retained.coverURL.path))
        XCTAssertEqual(try Data(contentsOf: removed.url), original)
        XCTAssertEqual(BookLibrary(metadata: metadata).books.map(\.id), [retained.id])
    }

    @MainActor func testRemovingBookDoesNotDeleteCoverOutsideOwnedDirectory() throws {
        let book = LibraryBook(id: "../outside-cover-\(UUID().uuidString)",
            name: "Invalid cover location", fileName: "unused.txt")
        let metadata = root.appendingPathComponent("books.json")
        try JSONEncoder().encode([book]).write(to: metadata)
        let outside = book.coverURL.standardizedFileURL
        let sentinel = Data("Preserve this unrelated file".utf8)
        try FileManager.default.createDirectory(at: outside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sentinel.write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        BookLibrary(metadata: metadata).remove(book.id)
        XCTAssertEqual(try Data(contentsOf: outside), sentinel)
    }

    func testSharedFileThumbnailGeneratesABoundedVideoPoster() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let original = try Data(contentsOf: fixture)
        let file = LocalFile(url: fixture, directory: false, info: FilePresentation.inspect(fixture))
        let image = await FileThumbnailCache().thumbnail(file)
        let bitmap = try XCTUnwrap(image?.cgImage)
        XCTAssertLessThanOrEqual(max(bitmap.width, bitmap.height), 420)
        XCTAssertGreaterThan(min(bitmap.width, bitmap.height), 0)
        XCTAssertEqual(try Data(contentsOf: fixture), original, "A preview must not modify the downloaded file")
    }
    func testOfflineHLSReferenceKeepsPackageAtSystemLocationAndDeletesBothFiles() throws {
        let packageFolder = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/HLSRefTest-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: packageFolder) }
        let package = packageFolder.appendingPathComponent("movie.movpkg")
        let reference = root.appendingPathComponent("movie.soulohls")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4096).write(to: package.appendingPathComponent("part.ts"))
        let nested = package.appendingPathComponent("video")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 2, count: 2048).write(to: nested.appendingPathComponent("segment.ts"))
        let outside = packageFolder.appendingPathComponent("outside.bin")
        try Data(repeating: 3, count: 8192).write(to: outside)
        try FileManager.default.createSymbolicLink(at: package.appendingPathComponent("ignored-link"), withDestinationURL: outside)
        let systemCallbackURL = URL(fileURLWithPath: "/.nofollow/private" + package.path)
        XCTAssertEqual(try OfflineHLSReference.canonicalPackageURL(for: systemCallbackURL).path, package.path)
        let source = try XCTUnwrap(URL(string: "https://example.test/master.m3u8"))
        try OfflineHLSReference.write(packageURL: systemCallbackURL, sourceURL: source, to: reference)
        XCTAssertEqual(try OfflineHLSReference.packageURL(for: reference).path, package.path)
        XCTAssertEqual(OfflineHLSReference.sourceURL(for: reference), source)
        XCTAssertEqual(FilePresentation.inspect(package).kind, .video)
        XCTAssertEqual(FilePresentation.inspect(reference).kind, .video)
        XCTAssertEqual(FilePresentation.inspect(package).size, 6144)
        XCTAssertEqual(FilePresentation.inspect(reference).size, 6144, "Show the media package size, not the small reference JSON")
        XCTAssertEqual(FileStorageSize.bytes(at: outside), 8192)
        XCTAssertNil(FileStorageSize.bytes(at: root.appendingPathComponent("missing.bin")))
        try LibraryFileActions.delete([reference], in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: reference.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: package.path))
    }
    func testDeletionPreflightRejectsOutsideItemsHiddenFilesAndSymlinks() throws {
        let file = root.appendingPathComponent("keep.txt"); try Data("keep".utf8).write(to: file)
        let child = root.appendingPathComponent("child"); try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let outside = child.appendingPathComponent("outside.txt"); try Data().write(to: outside)
        let link = root.appendingPathComponent("link"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let hidden = root.appendingPathComponent(".hidden"); try Data().write(to: hidden)
        for invalid in [outside, root!, link, hidden] {
            XCTAssertThrowsError(try LibraryFileActions.delete([file, invalid], in: root))
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
        try LibraryFileActions.delete([file], in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }
    func testDeletingFoldersRemovesAllContentsAndEmptyFoldersWithoutFollowingLinks() throws {
        let folder = root.appendingPathComponent("folder")
        let nested = folder.appendingPathComponent("nested/deeper")
        let empty = root.appendingPathComponent("empty")
        let outside = root.appendingPathComponent("folder-other")
        for url in [nested, empty, outside] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let sentinel = outside.appendingPathComponent("keep.txt")
        try Data("keep outside".utf8).write(to: sentinel)
        try Data("nested".utf8).write(to: nested.appendingPathComponent("child.txt"))
        try Data("hidden".utf8).write(to: folder.appendingPathComponent(".hidden"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("file-link"), withDestinationURL: sentinel)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("folder-link"), withDestinationURL: outside)
        let file = root.appendingPathComponent("selected.txt")
        try Data().write(to: file)
        try LibraryFileActions.delete([folder, empty, file], in: root)
        for url in [folder, empty, file] { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("keep outside".utf8))
    }

    func testDeletingFolderAlsoRemovesNestedOfflineHLSPackage() throws {
        let folder = root.appendingPathComponent("videos/subfolder")
        let packageFolder = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/HLSFolderTest-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: packageFolder) }
        let package = packageFolder.appendingPathComponent("system-video.movpkg")
        let unrelatedPackage = packageFolder.appendingPathComponent("unrelated.movpkg")
        let outside = root.appendingPathComponent("outside")
        for url in [folder, package, unrelatedPackage, outside] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data([1, 2, 3]).write(to: package.appendingPathComponent("segment.ts"))
        let reference = folder.appendingPathComponent("video.soulohls")
        try OfflineHLSReference.write(packageURL: package, to: reference)
        let outsideReference = outside.appendingPathComponent("keep.soulohls")
        try OfflineHLSReference.write(packageURL: unrelatedPackage, to: outsideReference)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("outside-link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.soulohls"), withDestinationURL: outsideReference)
        try LibraryFileActions.delete([folder.deletingLastPathComponent()], in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: package.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedPackage.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideReference.path))
    }

    func testDeletionScopeIncludesDescendantsButKeepsSimilarlyNamedSiblings() {
        let folder = root.appendingPathComponent("folder")
        XCTAssertTrue(LibraryFileActions.contains(folder, in: [folder]))
        XCTAssertTrue(LibraryFileActions.contains(folder.appendingPathComponent("nested/book.txt"), in: [folder]))
        XCTAssertFalse(LibraryFileActions.contains(root.appendingPathComponent("folder-other/book.txt"), in: [folder]))
        XCTAssertFalse(LibraryFileActions.contains(root.appendingPathComponent("other.txt"), in: [folder]))
        XCTAssertFalse(LibraryFileActions.contains(root, in: [folder]))
    }

    func testReviewRequestAfterSevenDaysOnlyOnceAndNeverRewritesFirstUse() throws {
        let suite = "review-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        let date = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(ReviewPromptPolicy.consumeIfEligible(defaults: defaults, now: date))
        ReviewPromptPolicy.recordUse(defaults: defaults, now: date)
        ReviewPromptPolicy.recordUse(defaults: defaults, now: date.addingTimeInterval(100))
        XCTAssertEqual(defaults.object(forKey: ReviewPromptPolicy.firstUseKey) as? Date, date)
        XCTAssertFalse(ReviewPromptPolicy.consumeIfEligible(defaults: defaults, now: date.addingTimeInterval(-1)))
        XCTAssertFalse(ReviewPromptPolicy.consumeIfEligible(defaults: defaults, now: date.addingTimeInterval(ReviewPromptPolicy.delay - 1)))
        XCTAssertTrue(ReviewPromptPolicy.consumeIfEligible(defaults: defaults, now: date.addingTimeInterval(ReviewPromptPolicy.delay)))
        XCTAssertFalse(ReviewPromptPolicy.consumeIfEligible(defaults: defaults, now: date.addingTimeInterval(ReviewPromptPolicy.delay * 2)))
    }
    func testMiniVideoCornersUseFingerAndSafeAreaAndCancelOutside() {
        XCTAssertEqual(MiniVideoDropZones.Corner.allCases, [.topLeft, .topRight])
        for frame in [CGRect(x: 0, y: 62, width: 402, height: 778), CGRect(x: 62, y: 0, width: 750, height: 380)] {
            let zones = MiniVideoDropZones(safeFrame: frame)
            let drag = CGSize(width: -120, height: 180)
            for corner in MiniVideoDropZones.Corner.allCases {
                let finger = zones.center(of: corner)
                XCTAssertEqual(zones.target(at: finger, translation: drag), corner)
                XCTAssertEqual(corner.closes, finger.x < frame.midX && finger.y < frame.midY)
                XCTAssertNil(zones.target(at: finger, translation: CGSize(width: 6, height: 12)))
            }
            for x in [frame.minX, frame.minX + 42, frame.maxX - 42, frame.maxX] {
                XCTAssertNil(zones.target(at: CGPoint(x: x, y: frame.maxY - 42), translation: drag))
                XCTAssertNil(zones.target(at: CGPoint(x: x, y: frame.maxY), translation: drag))
            }
            XCTAssertNil(zones.target(at: CGPoint(x: frame.midX, y: frame.midY), translation: drag))
            XCTAssertNil(zones.target(at: CGPoint(x: frame.midX, y: 0), translation: drag))
            XCTAssertEqual(zones.target(at: .zero, translation: drag), .topLeft)
        }
    }

    func testMiniPlayerStartsInsideSafeAreaWhileVideoSizeIsUnknown() {
        let initial = MiniPlayerDocking.videoHeight(width: 400, availableHeight: 850, landscape: nil)
        XCTAssertEqual(initial, 225)
        XCTAssertEqual(MiniPlayerDocking.videoHeight(width: 400, availableHeight: 850, landscape: true), initial)
        XCTAssertEqual(MiniPlayerDocking.videoHeight(width: 400, availableHeight: 850, landscape: false), 400)
        XCTAssertEqual(MiniPlayerDocking.videoHeight(width: 850, availableHeight: 400, landscape: nil), 300)
        for origin: CGFloat in [0, 62] {
            for height: CGFloat in [initial, 400] {
                let bottom = MiniPlayerDocking.verticalPosition(offset: nil, height: 850, videoHeight: height, originY: origin)
                XCTAssertEqual(bottom - height, 0)
                let dragged = MiniPlayerDocking.verticalPosition(offset: nil, height: 850, videoHeight: height, originY: origin, translation: 70)
                XCTAssertEqual(dragged - bottom, 70)
            }
        }
        XCTAssertEqual(MiniPlayerDocking.verticalPosition(offset: nil, height: 850), 710)
    }

    func testAutomaticMiniAnchorsToTheVideoUntilMoved() {
        func layout(_ top: CGFloat, _ placement: MiniVideoLayout.Placement? = nil) -> MiniVideoLayout {
            MiniVideoLayout(size: CGSize(width: 402, height: 778), originY: 62, safeTop: 0, landscape: true,
                            placement: placement, offset: nil, initialTop: top)
        }
        let player = layout(140)
        XCTAssertEqual(player.start.minY, 78, accuracy: 0.01)
        XCTAssertEqual(layout(-50).start.minY, 0)
        XCTAssertLessThanOrEqual(layout(900).start.maxY, 678)
        let moved = player.moved(by: CGSize(width: 0, height: 100))
        XCTAssertEqual(layout(300, player.placement(for: moved)).start.minY, moved.minY, accuracy: 0.01)
    }

    func testMiniVideoClearanceKeepsStatusBarAndKeyboardClear() {
        let placement = MiniVideoLayout.Placement(size: CGSize(width: 390, height: 220), x: 0.5, y: 1)
        let layout = MiniVideoLayout(size: CGSize(width: 390, height: 780), originY: 59, safeTop: 0,
                                     landscape: true, placement: placement, offset: nil, bottomLimit: 233)
        XCTAssertGreaterThanOrEqual(layout.start.minY, 0)
        XCTAssertLessThanOrEqual(layout.start.maxY + 59, 233)
        XCTAssertEqual(layout.start.width / layout.start.height, 390.0 / 220, accuracy: 0.001)
        let regular = MiniVideoLayout(size: CGSize(width: 390, height: 780), originY: 59, safeTop: 0,
                                      landscape: true, placement: placement, offset: nil)
        XCTAssertEqual(regular.start.size, placement.size)
    }

    func testMiniVideoResizeAndMoveUseSeparateAnchors() {
        let size = CGSize(width: 400, height: 800)
        let initial = MiniVideoLayout(size: size, originY: 0, safeTop: 0, landscape: true, placement: nil, offset: nil)
        XCTAssertEqual(initial.start, CGRect(x: 0, y: 0, width: 400, height: 225))
        let smaller = initial.resized(by: CGSize(width: -80, height: -45))
        XCTAssertEqual(smaller, CGRect(x: 0, y: 0, width: 320, height: 180))
        let small = MiniVideoLayout(size: size, originY: 0, safeTop: 0, landscape: true,
                                    placement: initial.placement(for: smaller), offset: nil)
        XCTAssertEqual(small.start, smaller)
        let moved = small.moved(by: CGSize(width: 50, height: 220))
        XCTAssertEqual(moved, CGRect(x: 50, y: 220, width: 320, height: 180))
        let atEdge = small.moved(by: CGSize(width: 1000, height: 1000))
        XCTAssertEqual(atEdge, CGRect(x: 80, y: 520, width: 320, height: 180))
        let edge = MiniVideoLayout(size: size, originY: 0, safeTop: 0, landscape: true,
                                   placement: small.placement(for: atEdge), offset: nil)
        XCTAssertEqual(edge.resized(by: CGSize(width: 0, height: 500)),
                       CGRect(x: 80, y: 20, width: 320, height: 680))
    }

    func testMiniVideoResizeKeepsControlsReachableAcrossInsetsAndRotation() {
        let phone = MiniVideoLayout(size: CGSize(width: 390, height: 780), originY: 59, safeTop: 0,
                                    landscape: true, placement: nil, offset: nil)
        XCTAssertEqual(phone.start.minY, 0)
        XCTAssertEqual(phone.moved(by: CGSize(width: 0, height: -100)).minY, -59)
        let smallest = phone.resized(by: CGSize(width: -2000, height: -2000))
        XCTAssertEqual(smallest, CGRect(x: 0, y: 0, width: 164, height: 96))
        XCTAssertEqual(phone.resized(by: CGSize(width: -120, height: 0)).height, phone.start.height)
        XCTAssertEqual(phone.resized(by: CGSize(width: 0, height: 70)).width, phone.start.width)
        let tall = phone.resized(by: CGSize(width: -120, height: 120))
        XCTAssertEqual(tall.size, CGSize(width: 270, height: phone.start.height + 120))
        let restored = MiniVideoLayout(size: CGSize(width: 390, height: 780), originY: 59, safeTop: 0,
                                       landscape: false, placement: phone.placement(for: tall), offset: nil)
        XCTAssertEqual(restored.start, tall)
        let placement = phone.placement(for: smallest)
        for size in [CGSize(width: 780, height: 390), CGSize(width: 320, height: 500),
                     CGSize(width: 1024, height: 1100), .zero] {
            for landscape in [true, false] {
                let layout = MiniVideoLayout(size: size, originY: 0, safeTop: 0,
                                             landscape: landscape, placement: placement, offset: nil)
                for frame in [layout.start, layout.moved(by: CGSize(width: -5000, height: 5000)),
                              layout.resized(by: CGSize(width: 5000, height: 5000))] {
                    XCTAssertGreaterThanOrEqual(frame.minX, 0)
                    XCTAssertGreaterThanOrEqual(frame.minY, 0)
                    XCTAssertLessThanOrEqual(frame.maxX, size.width)
                    XCTAssertLessThanOrEqual(frame.maxY, max(0, size.height - 100))
                }
            }
        }
    }

    func testDockingBoundariesAndVerticalClamping() {
        XCTAssertTrue(MiniPlayerDocking.shouldDock(center: 20, width: 390))
        XCTAssertTrue(MiniPlayerDocking.shouldDock(center: 370, width: 390))
        XCTAssertFalse(MiniPlayerDocking.shouldDock(center: 195, width: 390))
        XCTAssertEqual(MiniPlayerDocking.verticalPosition(offset: -2000, height: 844), 40)
        XCTAssertEqual(MiniPlayerDocking.verticalPosition(offset: 2000, height: 844), 744)
        for origin: CGFloat in [0, 20, 62] {
            let center = MiniPlayerDocking.verticalPosition(offset: 0, height: 760, videoHeight: 214,
                                                           originY: origin, translation: -1000)
            XCTAssertEqual(origin + center - 214, 0)
            let down = MiniPlayerDocking.verticalPosition(offset: -2000, height: 760, videoHeight: 214,
                                                         originY: origin, translation: 32)
            XCTAssertEqual(down, center + 32)
        }
    }
    @MainActor func testNovelExtractionRetainsBreaksRemovesControlsAndIsolatesPageGlobals() async throws {
        let web = WKWebView()
        let paragraph = String(repeating: "这是一段原创的小说正文，雨后的巷子里，一盏灯慢慢亮了起来。", count: 10)
        let pixel = "R0lGODdhAQABAIEAAP///wAAAAAAAAAAACwAAAAAAQABAAAIBAABBAQAOw=="
        let image = try XCTUnwrap(Data(base64Encoded: pixel))
        let html = """
        <html><head><title>第一章 · 测试小说</title></head><body><nav>首页 分类 排行</nav><h1>第一章 雨后</h1>
        <div id='chaptercontent'>\(paragraph)<br><br>\(paragraph)<div class='ads'>广告测试应移除</div>
        <a href='/prev'>上一章</a><a href='/contents'>目录</a><img data-src='/cover.gif' src='data:image/gif;base64,\(pixel)' onerror='window.readerFixtureImageFailed = true'>
        <iframe srcdoc='<p>广告测试应移除</p>'></iframe></div><a href='/chapter2'>下一章 »</a>
        <script>window.Readability = function(){throw Error('Page must not override the reader')};</script></body></html>
        """
        let fixture = try DownloadPlaybackHTTPFixture(files: ["/chapter1": Data(html.utf8), "/cover.gif": image],
            responseHeaders: ["/chapter1": ["Content-Type": "text/html; charset=utf-8"], "/cover.gif": ["Content-Type": "image/gif"]])
        let address = try await fixture.start()
        fixture.releaseDownloads()
        defer { fixture.stop() }
        web.load(URLRequest(url: address.appendingPathComponent("chapter1")))
        var ready = false
        for _ in 0..<120 {
            ready = (try? await web.evaluateJavaScript("document.querySelector('#chaptercontent img')?.naturalWidth === 1")) as? Bool == true
            if ready { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(ready)
        let article = try await ArticleReader.extract(web)
        XCTAssertEqual(article.title, "第一章 雨后")
        XCTAssertEqual(article.next, address.appendingPathComponent("chapter2"))
        XCTAssertTrue(article.text.contains(paragraph)); XCTAssertTrue(article.html.contains("<p>")); XCTAssertTrue(article.isNovel)
        XCTAssertTrue(article.html.contains(address.appendingPathComponent("cover.gif").absoluteString))
        for removed in ["广告测试应移除", "onerror", "<iframe", "上一章", "目录"] { XCTAssertFalse(article.html.contains(removed), removed) }
        let originalAd = try await web.evaluateJavaScript("document.querySelector('.ads').textContent") as? String
        XCTAssertEqual(originalAd, "广告测试应移除")
        let imageFailed = try await web.evaluateJavaScript("Boolean(window.readerFixtureImageFailed)") as? Bool
        XCTAssertEqual(imageFailed, false)
        XCTAssertFalse(fixture.receivedRequests.contains { $0.path == "/cover.gif" })
    }
    @MainActor func testSplitChapterMarkupAndShortNextLabel() async throws {
        let config = WKWebViewConfiguration(); config.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: config)
        let paragraph = String(repeating: "这是原创章节正文，测试同一章分成多个网页时的衔接。", count: 15)
        web.loadHTMLString("<h1 id='chaptername'>第一章</h1><div id='txt'><a href='javascript:report()'>『如果章节错误，点此举报』</a><br>第(1/3)页<br>" + paragraph + "<br>(本章未完,请翻页)<script>location.href='https://ads.test'</script></div><a id='pt_next' href='/chapter_2.html'>下章</a>", baseURL: URL(string: "https://novel.test/chapter.html"))
        for _ in 0..<120 {
            if (try? await web.evaluateJavaScript("document.querySelector('#txt') !== null")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let article = try await ArticleReader.extract(web)
        XCTAssertEqual(article.next?.absoluteString, "https://novel.test/chapter_2.html")
        XCTAssertEqual(article.title, "第一章")
        XCTAssertEqual(article.text.trimmingCharacters(in: .whitespacesAndNewlines), paragraph)
        XCTAssertFalse(article.html.contains("本章未完")); XCTAssertFalse(article.html.contains("点此举报"))
    }
    @MainActor func testGenericArticleKeepsStructureLazyImagesFootnotesAndLanguage() async throws {
        let web = WKWebView()
        let paragraph = String(repeating: "هذا نص أصلي لاختبار القراءة، ويشرح تجربة علمية بخطوات واضحة وملاحظات مفيدة. ", count: 12)
        web.loadHTMLString("""
            <html lang="ar" dir="rtl"><head><title>ملاحظات علمية</title></head><body>
            <header><a rel="next" href="https://other.test/next">Next</a></header>
            <div id="content"><aside>SIDEBAR NOISE</aside><article><h1>ملاحظات علمية</h1>
            <p>\(paragraph)</p><p><a href="#note">Reference</a></p>
            <figure><img src="/loading.gif" data-src="/figure.jpg"><figcaption>Original figure caption</figcaption></figure>
            <img src="/loading2.gif" data-srcset="/responsive.jpg 640w, /responsive-large.jpg 1280w"><pre><code>let total = 1 &lt; 2;</code></pre>
            <table><tr><th>Value</th><th>Unit</th></tr><tr><td>12</td><td>cm</td></tr></table>
            <math><mfrac><mi>x</mi><mn>2</mn></mfrac></math>
            <p id="note">\(paragraph)</p><p hidden>HIDDEN DUPLICATE</p>
            <div class="ads">ADVERTISEMENT NOISE</div></article></div>
            <a rel="next" href="/page2">Next page</a></body></html>
            """, baseURL: URL(string: "https://reader.test/page1"))
        for _ in 0..<120 {
            if (try? await web.evaluateJavaScript("document.querySelector('article') !== null")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let article = try await ArticleReader.extract(web)
        XCTAssertEqual(article.language, "ar"); XCTAssertEqual(article.direction, "rtl")
        XCTAssertEqual(article.next?.absoluteString, "https://reader.test/page2")
        for expected in ["<table", "<pre", "<code", "<math", "<mfrac", "id=\"note\"", "href=\"#note\"", "https://reader.test/figure.jpg", "https://reader.test/responsive.jpg"] {
            XCTAssertTrue(article.html.contains(expected), expected)
        }
        for removed in ["SIDEBAR NOISE", "HIDDEN DUPLICATE", "ADVERTISEMENT NOISE", "loading.gif"] {
            XCTAssertFalse(article.html.contains(removed), removed)
        }
    }

    @MainActor func testReaderAppendsWithoutReloadAndKeepsFootnotesScopedToEachPage() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let text = String(repeating: "<p>Original reading content for scroll and pagination verification.</p>", count: 80)
        let first = ReaderArticle(title: "Chapter", html: text + "<a href='#note'>Note</a><p id='note'>First note</p>", text: "first", url: URL(string: "https://reader.test/1")!, next: nil)
        let second = ReaderArticle(title: "Chapter", html: "<a href='#note'>Note</a><p id='note'>Second note</p>", text: "second", url: URL(string: "https://reader.test/2")!, next: nil)
        let host = UIHostingController(rootView: ArticleSurface(articles: [first], size: 18, line: 1.6, theme: "paper"))
        window.rootViewController = host; window.makeKeyAndVisible()
        func findWeb(_ view: UIView) -> WKWebView? { if let web = view as? WKWebView { return web }; return view.subviews.compactMap(findWeb).first }
        var web: WKWebView?
        for _ in 0..<160 {
            web = findWeb(host.view)
            if let web, (try? await web.evaluateJavaScript("document.querySelectorAll('article').length")) as? Int == 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let surface = try XCTUnwrap(web)
        try await Task.sleep(for: .milliseconds(150))
        _ = try await surface.evaluateJavaScript("window.retainedPage=42;window.scrollTo(0,600)")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertGreaterThan(surface.scrollView.contentOffset.y, 500, "Initial page must be laid out before testing append")
        host.rootView = ArticleSurface(articles: [first, second], size: 18, line: 1.6, theme: "paper")
        for _ in 0..<120 {
            if (try? await surface.evaluateJavaScript("document.querySelectorAll('article').length")) as? Int == 2 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let result = try await surface.evaluateJavaScript("""
            ({marker:window.retainedPage, count:document.querySelectorAll('article').length,
              headings:document.querySelectorAll('h1').length,
              notes:[...document.querySelectorAll('a[href^="#"]')].every(a => a.closest('article').contains(document.getElementById(a.getAttribute('href').slice(1))))})
            """) as? [String: Any]
        XCTAssertEqual(result?["marker"] as? Int, 42)
        XCTAssertEqual(result?["count"] as? Int, 2)
        XCTAssertEqual(result?["headings"] as? Int, 1)
        XCTAssertEqual(result?["notes"] as? Bool, true)
        XCTAssertGreaterThan(surface.scrollView.contentOffset.y, 500)
    }

    @MainActor func testReaderWideContentAndLinksStayInsideTheReadingSurface() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let cells = (0..<16).map { "<td>Column \($0)</td>" }.joined()
        let html = "<p>Read an article with technical content and references.</p><pre><code>" + String(repeating: "long_code_line(); ", count: 30) + "</code></pre><table><tr>" + cells + "</tr></table><a href='https://reader.test/original'>Open original</a>"
        let article = ReaderArticle(title: "Technical notes", html: html, text: "notes", url: URL(string: "https://reader.test/article")!, next: nil)
        var opened: URL?
        let host = UIHostingController(rootView: ArticleSurface(articles: [article], size: 18, line: 1.6, theme: "paper", onOpenLink: { opened = $0 }))
        window.rootViewController = host; window.makeKeyAndVisible()
        func findWeb(_ view: UIView) -> WKWebView? { if let web = view as? WKWebView { return web }; return view.subviews.compactMap(findWeb).first }
        var web: WKWebView?
        for _ in 0..<160 {
            web = findWeb(host.view)
            if let web, (try? await web.evaluateJavaScript("document.querySelector('table') !== null")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let surface = try XCTUnwrap(web)
        try await Task.sleep(for: .milliseconds(150))
        let fits = try await surface.evaluateJavaScript("document.documentElement.scrollWidth <= innerWidth + 1 && document.querySelector('pre').scrollWidth > document.querySelector('pre').clientWidth && document.querySelector('td').clientWidth > 60") as? Bool
        XCTAssertEqual(fits, true, "Wide content should scroll inside its own block")
        let screenshot = try await surface.takeSnapshot(configuration: nil)
        let attachment = XCTAttachment(image: screenshot); attachment.name = "reader-technical-layout"; attachment.lifetime = .keepAlways; add(attachment)
        _ = try await surface.evaluateJavaScript("document.querySelector('a').click()")
        for _ in 0..<80 { if opened != nil { break }; try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(opened?.absoluteString, "https://reader.test/original")
        XCTAssertEqual(surface.url?.host, "soulo-reader.invalid", "External links should be handed back to the browser")
    }

    @MainActor func testReaderAppearanceUpdatesWithoutReloadingOrRepeatingChapterTitle() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let body = String(repeating: "<p>这是一段用于验证阅读字号调整和页面位置的原创内容。</p>", count: 60)
        let pages = [ReaderArticle(title: "同一章", html: body, text: "page one", url: URL(string: "https://reader.test/1")!, next: nil),
                     ReaderArticle(title: "同一章", html: body, text: "page two", url: URL(string: "https://reader.test/2")!, next: nil)]
        let host = UIHostingController(rootView: ArticleSurface(articles: pages, size: 18, line: 1.6, theme: "paper"))
        window.rootViewController = host; window.makeKeyAndVisible()
        func findWeb(_ view: UIView) -> WKWebView? { if let web = view as? WKWebView { return web }; return view.subviews.lazy.compactMap { findWeb($0) }.first }
        var web: WKWebView?
        for _ in 0..<120 {
            web = findWeb(host.view)
            if let web, (try? await web.evaluateJavaScript("document.querySelectorAll('article').length")) as? Int == 2 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let surface = try XCTUnwrap(web)
        let headings = try await surface.evaluateJavaScript("document.querySelectorAll('h1').length") as? Int
        XCTAssertEqual(headings, 1)
        for _ in 0..<100 {
            if surface.scrollView.contentSize.height > surface.bounds.height + 1000 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try await surface.evaluateJavaScript("window.souloRetained=42;window.scrollTo(0,800)")
        // DOM insertion and scrollTo finish before WebKit commits the native
        // scroll geometry. Establish the position before testing preservation.
        for _ in 0..<100 {
            if surface.scrollView.contentOffset.y > 400 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThan(surface.scrollView.contentOffset.y, 400, "Initial reading position must be established")
        host.rootView = ArticleSurface(articles: pages, size: 24, line: 2, theme: "dark")
        for _ in 0..<100 {
            if (try? await surface.evaluateJavaScript("getComputedStyle(document.body).fontSize === '24px' && getComputedStyle(document.body).lineHeight === '48px'")) as? Bool == true,
               surface.scrollView.contentOffset.y > 400 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let retained = try await surface.evaluateJavaScript("window.souloRetained") as? Int
        let size = try await surface.evaluateJavaScript("getComputedStyle(document.body).fontSize") as? String
        let line = try await surface.evaluateJavaScript("getComputedStyle(document.body).lineHeight") as? String
        XCTAssertEqual(retained, 42); XCTAssertEqual(size, "24px"); XCTAssertEqual(line, "48px")
        XCTAssertGreaterThan(surface.scrollView.contentOffset.y, 400)
    }
    func testPasswordFreeTransferStillUsesSessionAndReportsSuccessfulTransfers() async throws {
        let server = WiFiTransferServer(directory: root, requiresPairing: false)
        let ready = expectation(description: "ready"), received = expectation(description: "received"), sent = expectation(description: "sent")
        let box = RefinementPortBox()
        server.onState = { port, _ in if let port { box.set(port); ready.fulfill() } }
        server.onTransfer = { event in
            XCTAssertEqual(event.name, "hello.txt"); XCTAssertEqual(event.kind, .text); XCTAssertEqual(event.size, 5)
            if event.direction == .received { received.fulfill() } else { sent.fulfill() }
        }
        try server.start(wifiOnly: false); defer { server.stop() }
        await fulfillment(of: [ready], timeout: 5)
        let config = URLSessionConfiguration.ephemeral; config.httpCookieStorage = nil
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        func request(_ path: String, method: String = "GET", body: Data? = nil, cookie: String? = nil, origin: String? = nil, host: String? = nil) async throws -> (Data, HTTPURLResponse) {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(box.get())" + path)!)
            req.httpMethod = method; req.httpBody = body; req.timeoutInterval = 5
            if let cookie { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            if let origin { req.setValue(origin, forHTTPHeaderField: "Origin") }
            if let host { req.setValue(host, forHTTPHeaderField: "Host") }
            let (data,response) = try await session.data(for: req)
            return (data, try XCTUnwrap(response as? HTTPURLResponse))
        }
        let info = try await request("/session")
        XCTAssertEqual((try JSONSerialization.jsonObject(with: info.0) as? [String: Bool])?["requiresPairing"], false)
        let blocked = try await request("/files"); XCTAssertEqual(blocked.1.statusCode, 401)
        let crossOrigin = try await request("/pair", method: "POST", body: Data(), origin: "https://unrelated.test")
        XCTAssertEqual(crossOrigin.1.statusCode, 403)
        let rebound = try await request("/pair", method: "POST", body: Data(), origin: "http://unrelated.test:\(box.get())", host: "unrelated.test:\(box.get())")
        XCTAssertEqual(rebound.1.statusCode, 403)
        let pair = try await request("/pair", method: "POST", body: Data())
        XCTAssertEqual(pair.1.statusCode, 200)
        let cookie = try XCTUnwrap(pair.1.value(forHTTPHeaderField: "Set-Cookie")?.components(separatedBy: ";").first)
        let upload = try await request("/file?name=hello.txt", method: "PUT", body: Data("hello".utf8), cookie: cookie)
        XCTAssertEqual(upload.1.statusCode, 201)
        let downloaded = try await request("/file?name=hello.txt", cookie: cookie)
        XCTAssertEqual(downloaded.0, Data("hello".utf8))
        let list = try await request("/files", cookie: cookie)
        let files = try XCTUnwrap(try JSONSerialization.jsonObject(with: list.0) as? [[String: Any]])
        XCTAssertEqual(files.first?["kind"] as? String, "text")
        XCTAssertEqual(files.first?["extension"] as? String, "txt")
        await fulfillment(of: [received, sent], timeout: 5)
    }
}
private final class RefinementPortBox: @unchecked Sendable {
    private let lock = NSLock(); private var port: UInt16 = 0
    func set(_ value: UInt16) { lock.lock(); defer { lock.unlock() }; port = value }
    func get() -> UInt16 { lock.lock(); defer { lock.unlock() }; return port }
}
