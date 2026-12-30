import AVFoundation
import Combine
import XCTest
@testable import Soulo

@MainActor
final class DownloadManagerServiceTests: XCTestCase {
    func testCopyDownloadLinkPreservesTheActualResourceAcrossStates() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let source = "https://cdn.example.test/part%20one.m3u8?part=2&value=A%2BB%3D&part=3"
        var (item, _) = service.beginDownload(suggestedFilename: "clip.hls", sourceURL: URL(string: source),
            transport: .hls, originatingPageURL: URL(string: "https://example.test/watch"), startedInPrivateBrowsing: false)
        for status in [BrowserDownloadStatus.inProgress, .paused, .finished, .failed, .canceled] {
            item.status = status
            XCTAssertEqual(item.copyableDownloadLink, source)
            XCTAssertEqual(item.canRetryDownload, status == .failed)
        }
        item.status = .failed
        for invalid in ["", "data:text/plain,test", "blob:https://example.test/id", "file:///clip.mp4", "https://user:pass@example.test/"] {
            item.sourceURLString = invalid
            XCTAssertNil(item.copyableDownloadLink)
            XCTAssertFalse(item.canRetryDownload)
        }
    }

    func testRetryDoesNotReplayAFormOrAnIncompleteTrackAsAGet() throws {
        let manager = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let url = try XCTUnwrap(URL(string: "https://example.test/export"))
        let form = manager.beginDownload(suggestedFilename: "export.pdf", sourceURL: url,
            transport: .background, requiresOriginalRequest: true).0
        manager.markFailed(id: form.id, error: URLError(.timedOut))
        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        var item = try XCTUnwrap(restored.downloads.first)
        XCTAssertFalse(item.canRetryDownload)
        item.requiresOriginalRequest = nil
        item.transport = .separated
        XCTAssertFalse(item.canRetryDownload)
        item.originatingPageURL = URL(string: "https://example.test/watch")
        item.startedInPrivateBrowsing = false
        XCTAssertTrue(item.canRetryDownload)
        item.startedInPrivateBrowsing = true
        XCTAssertFalse(item.canRetryDownload)
    }

    func testRetryProtectsPausedWorkAndAReusedFilename() throws {
        let manager = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let url = try XCTUnwrap(URL(string: "https://example.test/document.pdf"))
        let failed = manager.beginDownload(suggestedFilename: "document.pdf", sourceURL: url, transport: .background).0
        manager.markFailed(id: failed.id, error: URLError(.timedOut))
        let saved = Data("already saved".utf8)
        try saved.write(to: failed.localURL)
        let active = manager.beginDownload(suggestedFilename: "document.pdf", sourceURL: url, transport: .background).0
        manager.markPaused(id: active.id)
        XCTAssertThrowsError(try manager.replaceFailedRecord(failed.id, for: url))
        XCTAssertEqual(manager.activeDownload(for: url)?.status, .paused)
        manager.markCanceled(id: active.id)
        XCTAssertThrowsError(try manager.replaceFailedRecord(failed.id, for: url.appendingPathComponent("other")))
        try manager.replaceFailedRecord(failed.id, for: url)
        let retry = manager.beginDownload(suggestedFilename: failed.fileName, sourceURL: url, transport: .background).0
        XCTAssertThrowsError(try manager.replaceFailedRecord(failed.id, for: url))
        XCTAssertNotEqual(retry.localURL, failed.localURL)
        XCTAssertEqual(try Data(contentsOf: failed.localURL), saved)
    }

    func testOnlyUntouchedLegacyHLSTasksAreRescheduled() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        var (item, _) = service.beginDownload(suggestedFilename: "clip.hls", sourceURL: URL(string: "https://example.test/index.m3u8"),
            transport: .hls, hlsUsesPersistentCookies: true, startedInPrivateBrowsing: false)
        func eligible(_ received: Int64 = 0, fraction: Double = 0, prefix: String = "") -> Bool {
            StreamingMediaDownloadService.canRescheduleLegacyHLS(item, taskDescription: prefix + item.id.uuidString,
                                                                received: received, fraction: fraction)
        }
        XCTAssertTrue(eligible())
        XCTAssertFalse(eligible(1))
        XCTAssertFalse(eligible(fraction: 0.01))
        XCTAssertFalse(eligible(prefix: "immediate:"))
        item.status = .paused
        XCTAssertFalse(eligible())
        item.status = .inProgress
        item.receivedBytes = 4096
        XCTAssertFalse(eligible())
        item.receivedBytes = 0
        item.startedInPrivateBrowsing = true
        XCTAssertFalse(eligible())
    }

    func testDownloadMenuResolvesSharedTitles() {
        XCTAssertEqual(ToolText.text("web_video_history_open_original", language: "zh-Hans"), "打开原网页")
        XCTAssertEqual(ToolText.text("web_video_history_open_original", language: "en"), "Open original page")
        XCTAssertEqual(ToolText.text("install", language: "zh-Hans"), "安装")
    }

    func testFailedDownloadKeepsItsWebpageAcrossRelaunch() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let page = try XCTUnwrap(URL(string: "https://example.test/watch?episode=2#player"))
        let file = try XCTUnwrap(URL(string: "https://cdn.example.test/video.m3u8"))
        let (regular, _) = service.beginDownload(suggestedFilename: "regular.hls", sourceURL: file, transport: .hls,
            originatingPageURL: page, startedInPrivateBrowsing: false)
        let (privateItem, _) = service.beginDownload(suggestedFilename: "private.hls", sourceURL: file, transport: .hls,
            originatingPageURL: page, startedInPrivateBrowsing: true)
        let (direct, _) = service.beginDownload(suggestedFilename: "direct.hls", sourceURL: file, transport: .hls,
            originatingPageURL: file, startedInPrivateBrowsing: false)
        let (legacy, _) = service.beginDownload(suggestedFilename: "legacy.hls", sourceURL: file, transport: .hls,
            startedInPrivateBrowsing: false)
        XCTAssertNil(regular.failedSourcePageURL)
        for item in [regular, privateItem, direct, legacy] {
            service.markFailed(id: item.id, error: URLError(.resourceUnavailable))
        }

        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        XCTAssertEqual(restored.downloads.first { $0.id == regular.id }?.failedSourcePageURL, page)
        XCTAssertNil(restored.downloads.first { $0.id == privateItem.id }?.originatingPageURL)
        XCTAssertNil(restored.downloads.first { $0.id == privateItem.id }?.failedSourcePageURL)
        XCTAssertNil(restored.downloads.first { $0.id == direct.id }?.failedSourcePageURL)
        XCTAssertNil(restored.downloads.first { $0.id == legacy.id }?.failedSourcePageURL)
    }

    func testBrowserDownloadActivityTracksBytesSavingAndPrivacy() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let page = try XCTUnwrap(URL(string: "https://example.test/article"))
        let file = try XCTUnwrap(URL(string: "https://cdn.example.test/sample.mp4"))
        let (item, _) = service.beginDownload(suggestedFilename: "sample.mp4", sourceURL: file,
            originatingPageURL: page, startedInPrivateBrowsing: false)
        let (privateItem, _) = service.beginDownload(suggestedFilename: "private.mp4", sourceURL: file,
            originatingPageURL: page, startedInPrivateBrowsing: true)

        func activity() -> BrowserDownloadActivity? {
            BrowserDownloadActivity.make(downloads: service.downloads, finalizing: service.finalizingHLSDownloadIDs,
                foreground: service.foregroundRequiredDownloadIDs, currentURL: page)
        }
        XCTAssertEqual(item.originatingPageHost, "example.test")
        XCTAssertNil(privateItem.originatingPageHost)
        XCTAssertEqual(activity()?.title, "sample.mp4")
        XCTAssertEqual(activity()?.state, .preparing)
        service.updateProgress(id: item.id, completed: 120_000, total: 0)
        XCTAssertEqual(activity()?.state, .received(119_808))
        service.updateProgress(id: item.id, completed: 120_000, total: 200_000)
        XCTAssertEqual(activity()?.state, .percent(60))
        let (second, _) = service.beginDownload(suggestedFilename: "second.mp4", sourceURL: file, startedInPrivateBrowsing: false)
        service.updateProgress(id: second.id, completed: 80_000, total: 800_000)
        XCTAssertEqual(activity()?.count, 2)
        XCTAssertEqual(activity()?.state, .percent(20))
        service.markPaused(id: second.id)
        service.setHLSFinalizing(true, for: item.id)
        XCTAssertEqual(activity()?.state, .saving)
        service.markFinished(id: item.id)
        XCTAssertNil(activity())
        XCTAssertEqual(service.downloads.first { $0.id == privateItem.id }?.status, .inProgress)
    }

    func testStreamingProgressReachesOneHundredOnlyAfterSaving() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (hls, _) = service.beginDownload(suggestedFilename: "HLS.mp4", sourceURL: nil, transport: .hls)
        let (stream, _) = service.beginDownload(suggestedFilename: "SABR.mp4", sourceURL: nil, transport: .streaming)
        service.updateHLSProgress(id: hls.id, fraction: 1, receivedBytes: 890_000)
        service.updateProgress(id: stream.id, completed: 890_000, total: 890_000)
        XCTAssertTrue(service.downloads.allSatisfy { $0.status == .inProgress && $0.progress == 0.99 })
        service.markFinished(id: hls.id)
        service.markFinished(id: stream.id)
        XCTAssertTrue(service.downloads.allSatisfy { $0.status == .finished && $0.progress == 1 })
    }

    func testHLSTimeFractionNeverBecomesAFictitiousMegabyte() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, _) = service.beginDownload(suggestedFilename: "stream.mp4", sourceURL: nil, transport: .hls)
        service.updateProgress(id: item.id, completed: 88_000, total: 1_000_000)
        service.updateHLSProgress(id: item.id, fraction: 0.09, receivedBytes: nil)
        XCTAssertEqual(service.downloads[0].progress, 0.09, accuracy: 0.0001)
        XCTAssertEqual(service.downloads[0].receivedBytes, 0)
        XCTAssertEqual(service.downloads[0].expectedBytes, 0)
        service.updateHLSProgress(id: item.id, fraction: 0.25, receivedBytes: 125_000_000)
        XCTAssertEqual(service.downloads[0].receivedBytes, 125_000_000)
        XCTAssertEqual(service.downloads[0].expectedBytes, 0, "Duration fraction does not reveal a whole-file byte size")
        service.markPaused(id: item.id)
        service.updateHLSProgress(id: item.id, fraction: 0.9, receivedBytes: 450_000_000)
        XCTAssertEqual(service.downloads[0].progress, 0.25, accuracy: 0.0001)
        service.markResumed(id: item.id)
        service.updateHLSProgress(id: item.id, fraction: .nan, receivedBytes: 500)
        XCTAssertEqual(service.downloads[0].progress, 0.25, accuracy: 0.0001)
    }

    func testDeletingPartialMediaClearsItsRecentEntryAndPositionAfterRemoval() throws {
        let recent = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: directory)
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory, recentPlaybackStore: recent)
        let (item, url) = service.beginDownload(suggestedFilename: "partial.mp4", sourceURL: nil)
        try Data("partial media".utf8).write(to: url)
        recent.record(url: url, title: "Partial")
        defaults.set(25.0, forKey: MediaSession.positionKey(url))
        let unrelated = directory.appendingPathComponent("other.mp4")
        defaults.set(99.0, forKey: MediaSession.positionKey(unrelated))
        service.delete(item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(recent.latestURL)
        XCTAssertNil(defaults.object(forKey: MediaSession.positionKey(url)))
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(unrelated)), 99)
    }

    func testDeletingOnlyAFinishedRecordPreservesRecentPlaybackAndPosition() throws {
        let recent = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: directory)
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory, recentPlaybackStore: recent)
        let (stale, url) = service.beginDownload(suggestedFilename: "completed.mp4", sourceURL: nil)
        let bytes = Data("saved media".utf8)
        try bytes.write(to: url)
        service.markFinished(id: stale.id)
        recent.record(url: url, title: "Keep")
        defaults.set(100.0, forKey: MediaSession.positionKey(url))
        service.delete(stale)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(recent.latestURL?.path, url.resolvingSymlinksInPath().path)
        XCTAssertEqual(recent.title, "Keep")
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(url)), 100)
    }

    func testFailedFileRemovalDoesNotDiscardRecentPlaybackOrItsPosition() throws {
        let recent = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: directory)
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory, recentPlaybackStore: recent,
            fileRemover: { _ in throw CocoaError(.fileWriteNoPermission) })
        let (item, url) = service.beginDownload(suggestedFilename: "keep.mp4", sourceURL: nil)
        let bytes = Data("cannot remove this media".utf8)
        try bytes.write(to: url)
        recent.record(url: url, title: "Keep")
        defaults.set(75.0, forKey: MediaSession.positionKey(url))
        service.delete(item)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(recent.latestURL?.path, url.resolvingSymlinksInPath().path)
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(url)), 75)
    }

    func testARemoverThatLeavesTheFileDoesNotClearPlaybackMetadata() throws {
        let recent = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: directory)
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory, recentPlaybackStore: recent, fileRemover: { _ in })
        let (item, url) = service.beginDownload(suggestedFilename: "owned.mp4", sourceURL: nil)
        try Data("still owned".utf8).write(to: url)
        recent.record(url: url, title: "Keep")
        defaults.set(15.0, forKey: MediaSession.positionKey(url))
        service.delete(item)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNotNil(recent.latestURL)
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(url)), 15)
    }

    func testDeletingADirectoryAlsoClearsTheRecentDescendantPosition() throws {
        let recent = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: directory)
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory, recentPlaybackStore: recent)
        let (item, folder) = service.beginDownload(suggestedFilename: "PartialFolder", sourceURL: nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let child = folder.appendingPathComponent("episode.mp4")
        try Data("partial episode".utf8).write(to: child)
        recent.record(url: child, title: "Episode")
        defaults.set(35.0, forKey: MediaSession.positionKey(child.resolvingSymlinksInPath()))
        service.delete(item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertNil(recent.latestURL)
        XCTAssertNil(defaults.object(forKey: MediaSession.positionKey(child.resolvingSymlinksInPath())))
    }

    func testConfirmedDeletionHookRejectsRetainedFilesAndCleansOnlyAfterNativeOrFileRemoval() throws {
        let recent = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: directory)
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory, recentPlaybackStore: recent)
        let (item, url) = service.beginDownload(suggestedFilename: "complete.mp4", sourceURL: nil)
        try Data("retained media".utf8).write(to: url)
        service.markFinished(id: item.id)
        recent.record(url: url, title: "Keep")
        defaults.set(50.0, forKey: MediaSession.positionKey(url))
        XCTAssertFalse(service.didDeleteLocalFile(at: url))
        XCTAssertFalse(service.didDeleteLocalFile(at: directory.deletingLastPathComponent().appendingPathComponent("external.mp4")))
        XCTAssertNotNil(recent.latestURL)
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(url)), 50)
        service.delete(item)
        XCTAssertNotNil(recent.latestURL, "Removing the completed row retains the file and its continuation")
        try FileManager.default.removeItem(at: url)
        XCTAssertTrue(service.didDeleteLocalFile(at: url))
        XCTAssertNil(recent.latestURL)
        XCTAssertNil(defaults.object(forKey: MediaSession.positionKey(url)))
    }

    func testReturningToFilesClearsMissingContinuationAndStopsOnlyTheDeletedPlayback() throws {
        let recent = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: directory)
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory, recentPlaybackStore: recent)
        let (_, playing) = service.beginDownload(suggestedFilename: "playing.mp4", sourceURL: nil)
        let (_, previous) = service.beginDownload(suggestedFilename: "previous.mp4", sourceURL: nil)
        try Data("playing media".utf8).write(to: playing)
        try Data("previous media".utf8).write(to: previous)

        let session = MediaSession.shared
        session.open(url: playing, persistPosition: false, autoplay: false)
        defer { session.stop() }
        recent.record(url: previous, title: "Previous")
        try FileManager.default.removeItem(at: previous)
        service.reconcileMissingLocalPlayback()
        XCTAssertNil(recent.latestURL)
        XCTAssertEqual(session.url, playing)

        recent.record(url: playing, title: "Playing")
        defaults.set(42.0, forKey: MediaSession.positionKey(playing))
        try FileManager.default.removeItem(at: playing)
        service.reconcileMissingLocalPlayback()
        XCTAssertNil(recent.latestURL)
        XCTAssertNil(session.url)
        XCTAssertNil(defaults.object(forKey: MediaSession.positionKey(playing)))
    }

    func testNestedFinishedDownloadSurvivesRelocatedAppContainer() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, original) = service.beginDownload(suggestedFilename: "episode.mp4", sourceURL: nil)
        let bytes = Data("nested downloaded video".utf8)
        try bytes.write(to: original); service.markFinished(id: item.id)
        let folder = directory.appendingPathComponent("Series/Season 1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(original.lastPathComponent)
        try FileManager.default.moveItem(at: original, to: target)
        service.updateFileReference(from: original, to: target)
        var saved = try JSONDecoder().decode([BrowserDownloadItem].self, from: XCTUnwrap(defaults.data(forKey: "soulo_browser_downloads")))
        saved[0].localPath = "/old-container/Documents/Downloads/Series/Season 1/episode.mp4"
        defaults.set(try JSONEncoder().encode(saved), forKey: "soulo_browser_downloads")
        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        XCTAssertEqual(restored.downloads.count, 1)
        XCTAssertEqual(restored.downloads.first?.id, item.id)
        XCTAssertEqual(restored.downloads.first?.localURL, target)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
    }

    func testMovingParentFolderUpdatesNestedDownloadReferencesAndPreservesTorrentTitle() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let parent = directory.appendingPathComponent("before")
        let target = directory.appendingPathComponent("after")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let (file, fileURL) = service.beginDownload(suggestedFilename: "notes.txt", sourceURL: nil)
        try Data("notes".utf8).write(to: fileURL)
        let nestedFile = parent.appendingPathComponent("notes.txt")
        try FileManager.default.moveItem(at: fileURL, to: nestedFile)
        service.updateFileReference(from: fileURL, to: nestedFile); service.markFinished(id: file.id)
        let (torrent, torrentURL) = service.beginDownload(suggestedFilename: "reserved-torrent", sourceURL: nil, transport: .torrent)
        try FileManager.default.createDirectory(at: torrentURL, withIntermediateDirectories: true)
        let nestedTorrent = parent.appendingPathComponent("reserved-torrent")
        try FileManager.default.moveItem(at: torrentURL, to: nestedTorrent)
        service.updateFileReference(from: torrentURL, to: nestedTorrent)
        service.renameTorrent(id: torrent.id, name: "Movie metadata title")
        try FileManager.default.moveItem(at: parent, to: target)
        service.updateFileReference(from: parent, to: target)
        XCTAssertEqual(service.downloads.first(where: { $0.id == file.id })?.localURL, target.appendingPathComponent("notes.txt"))
        XCTAssertEqual(service.downloads.first(where: { $0.id == torrent.id })?.localURL, target.appendingPathComponent("reserved-torrent"))
        XCTAssertEqual(service.downloads.first(where: { $0.id == torrent.id })?.fileName, "Movie metadata title")
    }

    func testUnreadableHistoryIsNotAutomaticallyOverwrittenOnStartup() {
        let original = Data("{broken download history".utf8)
        defaults.set(original, forKey: "soulo_browser_downloads")
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        XCTAssertTrue(service.hasUnreadableHistory)
        XCTAssertTrue(service.downloads.isEmpty)
        service.removeMissingFiles()
        service.reconcileBackgroundDownloads(activeIDs: [])
        service.reconcileHLSDownloads(activeIDs: [])
        XCTAssertTrue(service.hasUnreadableHistory)
        XCTAssertEqual(defaults.data(forKey: "soulo_browser_downloads"), original)
    }

    func testSavedDownloadsSurviveRelocatedAppContainerWithoutAdoptingUnrelatedFiles() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, url) = service.beginDownload(suggestedFilename: "episode.mp4", sourceURL: nil)
        try Data("saved video".utf8).write(to: url)
        service.markFinished(id: item.id)
        var saved = try JSONDecoder().decode([BrowserDownloadItem].self, from: XCTUnwrap(defaults.data(forKey: "soulo_browser_downloads")))
        saved[0].localPath = "/old-container/Documents/Downloads/episode.mp4"
        var unrelated = saved[0]
        unrelated.fileName = "unrelated.mp4"
        unrelated.localPath = "/external/other/unrelated.mp4"
        try Data("different file".utf8).write(to: directory.appendingPathComponent(unrelated.fileName))
        defaults.set(try JSONEncoder().encode(saved + [unrelated]), forKey: "soulo_browser_downloads")

        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        XCTAssertEqual(restored.downloads.count, 1)
        XCTAssertEqual(restored.downloads.first?.id, item.id)
        XCTAssertEqual(restored.downloads.first?.localURL, url)
        XCTAssertEqual(restored.downloads.first?.status, .finished)
        XCTAssertEqual(try Data(contentsOf: url), Data("saved video".utf8))
        let persisted = try JSONDecoder().decode([BrowserDownloadItem].self, from: XCTUnwrap(defaults.data(forKey: "soulo_browser_downloads")))
        XCTAssertEqual(persisted.first?.localURL, url)
    }

    func testRenamedMagnetFolderAndProgressSurviveRelocatedContainer() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, url) = service.beginDownload(suggestedFilename: "Torrent abc123", sourceURL: nil, transport: .torrent)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("partial torrent".utf8).write(to: url.appendingPathComponent("partial.bin"))
        service.renameTorrent(id: item.id, name: "Movie from metadata")
        service.updateProgress(id: item.id, completed: 500, total: 1000)
        service.markPaused(id: item.id)
        var saved = try JSONDecoder().decode([BrowserDownloadItem].self, from: XCTUnwrap(defaults.data(forKey: "soulo_browser_downloads")))
        saved[0].localPath = "/old-container/Documents/Downloads/" + url.lastPathComponent
        defaults.set(try JSONEncoder().encode(saved), forKey: "soulo_browser_downloads")
        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let record = try XCTUnwrap(restored.downloads.first)
        XCTAssertEqual(record.localURL.path, url.path)
        XCTAssertEqual(record.fileName, "Movie from metadata")
        XCTAssertEqual(record.status, .paused)
        XCTAssertEqual(record.progress, 0.5)
        XCTAssertEqual(try Data(contentsOf: record.localURL.appendingPathComponent("partial.bin")), Data("partial torrent".utf8))
    }

    func testMediaDownloadsUsePageTitleAndKeepOutputExtension() {
        let hls = WebMediaResource(
            kind: .video,
            url: URL(string: "https://cdn.example.com/play/index.m3u8")!,
            title: "index.m3u8",
            posterURL: nil,
            delivery: .hls
        )
        let filename = WebDownloadFilename.media(
            hls, requested: hls.suggestedFilename,
            pageTitle: "动漫《财神窦占龙》第1集 - 片吧影院"
        )
        XCTAssertTrue(filename.contains("财神窦占龙"))
        XCTAssertTrue(filename.hasSuffix(".mp4"))
        XCTAssertFalse(filename.contains("index"))

        let direct = WebMediaResource(
            kind: .video,
            url: URL(string: "https://cdn.example.com/videoplayback.webm")!,
            title: "videoplayback",
            posterURL: nil
        )
        XCTAssertEqual(WebDownloadFilename.media(
            direct, requested: nil, pageTitle: "Nature Documentary"
        ), "Nature Documentary.webm")
        XCTAssertEqual(WebDownloadFilename.media(
            direct, requested: nil, pageTitle: "Nature Documentary.webm"
        ), "Nature Documentary.webm")
        XCTAssertEqual(WebDownloadFilename.media(
            direct, requested: "My Clip.webm", pageTitle: "Nature Documentary"
        ), "My Clip.webm")
        let audio = WebMediaResource(
            kind: .audio,
            url: URL(string: "https://cdn.example.com/stream.mp3")!,
            title: "stream.mp3",
            posterURL: nil
        )
        XCTAssertEqual(WebDownloadFilename.media(
            audio, requested: audio.suggestedFilename, pageTitle: "Podcast Episode"
        ), "Podcast Episode.mp3")
    }

    func testPlaceholderExtensionIsReplacedOnlyForIdentifiedMedia() throws {
        let url = try XCTUnwrap(URL(string: "https://cdn.example.org/clip.DAT?mime=video%2Fmp4"))
        let video = WebMediaResource(kind: .video, url: url, title: "", posterURL: nil)
        XCTAssertEqual(video.suggestedFilename, "clip.mp4")
        XCTAssertEqual(WebDownloadFilename.media(video, requested: nil, pageTitle: nil), "clip.mp4")
        XCTAssertEqual(WebDownloadFilename.media(video, requested: "clip.DAT", pageTitle: "Reel"), "Reel.mp4")
        XCTAssertEqual(WebDownloadFilename.media(video, requested: "notes.dat", pageTitle: nil), "notes.dat")
        let titled = WebMediaResource(kind: .video, url: url, title: "clip.DAT", posterURL: nil)
        XCTAssertEqual(WebDownloadFilename.media(titled, requested: nil, pageTitle: nil), "clip.mp4")
        let menu = WebContextResource(dictionary: ["kind": "video", "url": url.absoluteString, "filename": "clip.DAT"])
        XCTAssertEqual(menu?.suggestedFilename, "clip.mp4")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "video/mp4"])
        XCTAssertEqual(WebDownloadFilename.native(suggested: "clip.DAT", pageTitle: nil, response: response), "clip.mp4")
        XCTAssertEqual(WebDownloadFilename.native(suggested: "download.dat", pageTitle: "Reel", response: response), "Reel.mp4")
        XCTAssertEqual(WebDownloadFilename.native(suggested: "index.dat", pageTitle: nil), "index.dat")
        let data = WebContextResource(dictionary: ["kind": "file", "url": url.absoluteString])
        XCTAssertEqual(data?.suggestedFilename, "clip.DAT")
        let unknown = WebMediaResource(kind: .video, url: try XCTUnwrap(URL(string: "https://cdn.example.org/test.dat?mime=application%2Foctet-stream")), title: "", posterURL: nil)
        XCTAssertEqual(unknown.suggestedFilename, "test.mp4")
    }

    func testNativeDownloadsUsePageTitleOnlyForGenericServerNames() {
        let url = URL(string: "https://example.com/download")!
        let ordinary = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "application/pdf"]
        )!
        XCTAssertEqual(WebDownloadFilename.native(
            suggested: "index.pdf", pageTitle: "Research Paper", response: ordinary
        ), "Research Paper.pdf")
        XCTAssertEqual(WebDownloadFilename.native(
            suggested: "annual-report.pdf", pageTitle: "Research Paper", response: ordinary
        ), "annual-report.pdf")
        XCTAssertEqual(WebDownloadFilename.native(
            suggested: "download.pdf", pageTitle: "Research Paper"
        ), "Research Paper.pdf")

        let named = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Disposition": "attachment; filename=official.pdf"]
        )!
        XCTAssertEqual(WebDownloadFilename.native(
            suggested: "index.pdf", pageTitle: "Research Paper", response: named
        ), "index.pdf")

        let torrent = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Type": "application/x-bittorrent", "Content-Disposition": "attachment; filename=sample.php"
        ])!
        XCTAssertEqual(WebDownloadFilename.native(suggested: "sample.php", pageTitle: nil, response: torrent), "sample.torrent")
    }

    func testCompletionNoticeIsSentOnceAndNotForCanceledOrFailedDownloads() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        var completed: [UUID] = []
        let subscription = service.didFinishDownload.sink { completed.append($0.id) }
        defer { subscription.cancel() }
        let (item, url) = service.beginDownload(suggestedFilename: "notice.txt", sourceURL: nil)
        try Data("Saved file".utf8).write(to: url)
        service.markFinished(id: item.id)
        service.markFinished(id: item.id)
        let canceled = service.beginDownload(suggestedFilename: "canceled.txt", sourceURL: nil).0
        service.markCanceled(id: canceled.id)
        service.markFinished(id: canceled.id)
        let failed = service.beginDownload(suggestedFilename: "failed.txt", sourceURL: nil).0
        service.markFailed(id: failed.id, error: URLError(.networkConnectionLost))
        service.markFinished(id: failed.id)
        XCTAssertEqual(completed, [item.id])
    }

    func testPausedDownloadsKeepTheirFilenameReservationAcrossRelaunch() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let first = service.beginDownload(suggestedFilename: "report.pdf", sourceURL: nil, transport: .background).0
        service.markPaused(id: first.id, resumeData: Data("resume".utf8))
        defer { service.removeResumeData(id: first.id) }

        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let second = restored.beginDownload(suggestedFilename: "report.pdf", sourceURL: nil).0
        XCTAssertNotEqual(first.localPath, second.localPath)
        XCTAssertEqual(second.fileName, "report 1.pdf")
    }

    func testLateResumeAndPauseCallbacksCannotReviveTerminalDownloads() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let canceled = service.beginDownload(suggestedFilename: "canceled.pdf", sourceURL: nil).0
        service.markCanceled(id: canceled.id)
        let (finished, url) = service.beginDownload(suggestedFilename: "finished.pdf", sourceURL: nil)
        try Data("finished".utf8).write(to: url)
        service.markFinished(id: finished.id)

        for item in [canceled, finished] {
            service.markResumed(id: item.id)
            service.markPaused(id: item.id, resumeData: Data("late".utf8))
            XCTAssertNil(service.resumeData(id: item.id))
        }
        XCTAssertEqual(service.downloads.first { $0.id == canceled.id }?.status, .canceled)
        XCTAssertEqual(service.downloads.first { $0.id == finished.id }?.status, .finished)
        XCTAssertEqual(try Data(contentsOf: url), Data("finished".utf8))
    }

    func testFailedBackgroundDownloadCanStillRetryWithFreshState() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let item = service.beginDownload(suggestedFilename: "retry.pdf", sourceURL: nil, transport: .background).0
        service.markFailed(id: item.id, error: URLError(.unknown))
        service.markResumed(id: item.id)
        let updated = try XCTUnwrap(service.downloads.first { $0.id == item.id })
        XCTAssertEqual(updated.status, .inProgress)
        XCTAssertNil(updated.completedAt)
        XCTAssertEqual(updated.errorMessage, "")
    }

    func testStreamingMuxCapsDuplicatedTracksToPageDuration() {
        let duration = StreamingMediaDownloadService.constrainedDuration(
            videoDuration: CMTime(seconds: 1_904.13, preferredTimescale: 600),
            audioDuration: CMTime(seconds: 1_904.13, preferredTimescale: 600),
            maximumDurationSeconds: 952.081
        )
        XCTAssertEqual(duration.seconds, 952.081, accuracy: 0.01)
    }

    func testHLSDownloadCanPauseResumeAndCancelBeforeAssetTaskExists() {
        let manager = DownloadManagerService.shared
        let item = manager.beginDownload(
            suggestedFilename: "hls-startup-race.mp4",
            sourceURL: URL(string: "https://media.example.com/startup-race.m3u8"),
            transport: .hls
        ).0
        defer { manager.delete(item) }

        StreamingMediaDownloadService.shared.pause(itemID: item.id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.status, .paused)
        StreamingMediaDownloadService.shared.resume(itemID: item.id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.status, .inProgress)
        StreamingMediaDownloadService.shared.cancel(itemID: item.id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.status, .canceled)
    }

    func testBackgroundDownloadFallsBackOnlyForURLSessionUnknownError() {
        XCTAssertTrue(
            BackgroundDownloadService.shouldUseForegroundFallback(
                for: NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown)
            )
        )
        XCTAssertFalse(
            BackgroundDownloadService.shouldUseForegroundFallback(
                for: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
            )
        )
        XCTAssertFalse(
            BackgroundDownloadService.shouldUseForegroundFallback(
                for: NSError(domain: "Example", code: NSURLErrorUnknown)
            )
        )
    }

    func testVideoDownloadRejectsHTMLResponseSavedAsMP4() throws {
        let url = directory.appendingPathComponent("response.tmp")
        try Data("<!doctype html><html>Open the app</html>".utf8).write(to: url)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(URL(string: "https://video.example.com/play")),
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/octet-stream"]
        ))
        XCTAssertThrowsError(try BackgroundDownloadService.validateDownloadedFile(
            at: url, filename: "movie.mp4", response: response
        ))
        XCTAssertNoThrow(try BackgroundDownloadService.validateDownloadedFile(
            at: url, filename: "page.html", response: response
        ))
        try (Data([0, 0, 0, 24]) + Data("ftypisom".utf8)).write(to: url)
        XCTAssertNoThrow(try BackgroundDownloadService.validateDownloadedFile(
            at: url, filename: "movie.mp4", response: response
        ))
        let playlist = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(URL(string: "https://video.example.com/master.m3u8")),
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "text/plain"]
        ))
        try Data("#EXTM3U\n#EXT-X-VERSION:3\n".utf8).write(to: url)
        XCTAssertNoThrow(try BackgroundDownloadService.validateDownloadedFile(
            at: url, filename: "master.m3u8", response: playlist
        ))
    }
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var directory: URL!

    override func setUp() {
        super.setUp()
        suiteName = "DownloadManagerServiceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        directory = nil
        super.tearDown()
    }

    func testBackgroundDownloadStagesCFNetworkFileBeforeDelegateReturns() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloBackgroundStageTest-\(UUID().uuidString)", isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("CFNetwork", isDirectory: true)
        let stagingDirectory = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceURL = sourceDirectory.appendingPathComponent("CFNetworkDownload.tmp")
        let expectedData = Data("downloaded-media".utf8)
        try expectedData.write(to: sourceURL)
        let id = UUID()

        let stagedURL = try BackgroundDownloadService.stageDownloadedFile(
            at: sourceURL,
            id: id,
            directory: stagingDirectory
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedURL.path))
        XCTAssertEqual(try Data(contentsOf: stagedURL), expectedData)
        XCTAssertEqual(stagedURL.lastPathComponent, "\(id.uuidString).download")
    }

    func testDownloadLifecyclePersistsFinishedItems() throws {
        let first = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)

        let (item, fileURL) = first.beginDownload(
            suggestedFilename: "bad/name?.pdf",
            sourceURL: URL(string: "https://example.com/report.pdf")
        )
        try Data("pdf".utf8).write(to: fileURL)
        first.markFinished(id: item.id)

        XCTAssertEqual(first.finishedDownload(for: URL(string: "https://example.com/report.pdf")!)?.id, item.id)

        let second = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let persisted = try XCTUnwrap(second.downloads.first)

        XCTAssertEqual(persisted.status, .finished)
        XCTAssertEqual(persisted.sourceURLString, "https://example.com/report.pdf")
        XCTAssertFalse(persisted.fileName.contains("/"))
        XCTAssertFalse(persisted.fileName.contains("?"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: persisted.localPath))
    }

    func testUniqueFilenameAvoidsExistingFiles() throws {
        try Data().write(to: directory.appendingPathComponent("Report.pdf"))
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)

        let (item, fileURL) = service.beginDownload(
            suggestedFilename: "Report.pdf",
            sourceURL: URL(string: "https://example.com/report.pdf")
        )

        XCTAssertEqual(item.fileName, "Report 1.pdf")
        XCTAssertEqual(fileURL.lastPathComponent, "Report 1.pdf")
    }

    func testFilenameSanitizerRemovesUnsafeCharactersAndLimitsLength() {
        let unsafeName = String(repeating: "超长图片名称", count: 60)
            + "/\\:*?\"<>|😀%23.jpeg"

        let sanitized = DownloadFilenameSanitizer.sanitize(
            unsafeName,
            fallbackBaseName: "Image"
        )

        XCTAssertLessThanOrEqual(
            sanitized.utf8.count,
            DownloadFilenameSanitizer.maximumUTF8ByteCount
        )
        XCTAssertTrue(sanitized.hasSuffix(".jpeg"))
        ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "😀", "#"].forEach {
            XCTAssertFalse(sanitized.contains($0))
        }
    }

    func testFilenameSanitizerUsesImageFallbackAndPreferredExtension() {
        XCTAssertEqual(
            DownloadFilenameSanitizer.sanitize(
                "////",
                fallbackBaseName: "Image",
                preferredExtension: "PNG"
            ),
            "Image.png"
        )
    }

    func testConcurrentDownloadsReserveDifferentFilenamesBeforeFilesExist() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let first = service.beginDownload(
            suggestedFilename: "report.pdf",
            sourceURL: URL(string: "https://example.com/first")
        ).0
        let second = service.beginDownload(
            suggestedFilename: "report.pdf",
            sourceURL: URL(string: "https://example.com/second")
        ).0

        XCTAssertEqual(first.fileName, "report.pdf")
        XCTAssertEqual(second.fileName, "report 1.pdf")
    }

    func testActiveDownloadLookupAndFailedRetryCleanupUseStableSourceURL() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let sourceURL = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=fixture"))
        let active = service.beginDownload(
            suggestedFilename: "Fixture.mp4",
            sourceURL: sourceURL,
            transport: .streaming
        ).0

        XCTAssertEqual(service.activeDownload(for: sourceURL)?.id, active.id)

        service.markFailed(id: active.id, error: NSError(domain: "test", code: 1))
        let retry = service.beginDownload(
            suggestedFilename: "Fixture.mp4",
            sourceURL: sourceURL,
            transport: .streaming
        ).0
        service.markFailed(id: retry.id, error: NSError(domain: "test", code: 2))

        XCTAssertEqual(service.downloads.filter { $0.status == .failed }.count, 2)
        service.removeFailedDownloads(for: sourceURL)
        XCTAssertFalse(service.downloads.contains { $0.sourceURLString == sourceURL.absoluteString })
    }

    func testCancelAllDownloadsMarksInProgressItemsCanceled() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, fileURL) = service.beginDownload(
            suggestedFilename: "Report.pdf",
            sourceURL: URL(string: "https://example.com/report.pdf")
        )
        try? Data("partial".utf8).write(to: fileURL)

        service.cancelAllDownloads()

        XCTAssertEqual(service.downloads.first(where: { $0.id == item.id })?.status, .canceled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testInterruptedStreamingDownloadIsCanceledButHLSRemainsAttachable() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let streaming = service.beginDownload(
            suggestedFilename: "stream.mp4",
            sourceURL: URL(string: "https://example.com/stream"),
            transport: .streaming
        ).0
        let hls = service.beginDownload(
            suggestedFilename: "hls.mp4",
            sourceURL: URL(string: "https://example.com/master.m3u8"),
            transport: .hls
        ).0

        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        XCTAssertEqual(restored.downloads.first(where: { $0.id == streaming.id })?.status, .canceled)
        XCTAssertEqual(restored.downloads.first(where: { $0.id == hls.id })?.status, .inProgress)
    }

    func testCanceledDownloadCannotLaterBecomeFinished() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, _) = service.beginDownload(
            suggestedFilename: "Report.pdf",
            sourceURL: URL(string: "https://example.com/report.pdf")
        )

        service.markCanceled(id: item.id)
        service.markFinished(id: item.id)

        XCTAssertEqual(service.downloads.first(where: { $0.id == item.id })?.status, .canceled)
    }

    func testFailedDownloadRemovesPartialFile() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, fileURL) = service.beginDownload(
            suggestedFilename: "Report.pdf",
            sourceURL: URL(string: "https://example.com/report.pdf")
        )
        try? Data("partial".utf8).write(to: fileURL)

        service.markFailed(
            id: item.id,
            error: NSError(domain: "test", code: 1)
        )

        XCTAssertEqual(service.downloads.first(where: { $0.id == item.id })?.status, .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testInProgressDownloadCanBeCanceledAndDeleted() {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, _) = service.beginDownload(
            suggestedFilename: "Report.pdf",
            sourceURL: URL(string: "https://example.com/report.pdf")
        )

        service.delete(item)

        XCTAssertNil(service.downloads.first(where: { $0.id == item.id }))
    }

    func testRemovingFinishedRecordsKeepsFilesAcrossReloadAndRedownload() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        for transport in [BrowserDownloadItem.Transport.webKit, .background, .streaming, .hls] {
            let name = "Completed-\(transport.rawValue).m4a"
            let (staleItem, url) = service.beginDownload(suggestedFilename: name, sourceURL: nil, transport: transport)
            let bytes = Data("completed audio \(transport.rawValue)".utf8)
            try bytes.write(to: url)
            service.markFinished(id: staleItem.id)

            // The user may tap a row whose captured state predates completion.
            service.delete(staleItem)
            service.delete(staleItem)
            service.markCanceled(id: staleItem.id)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
            XCTAssertNil(restored.downloads.first { $0.id == staleItem.id })
            let (next, destination) = service.beginDownload(suggestedFilename: name, sourceURL: nil)
            XCTAssertNotEqual(destination, url)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            service.delete(next)
        }
    }

    func testStaleInProgressDownloadIsCanceledWhenManagerReloads() {
        let first = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, _) = first.beginDownload(
            suggestedFilename: "Report.pdf",
            sourceURL: URL(string: "https://example.com/report.pdf")
        )

        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)

        XCTAssertEqual(restored.downloads.first(where: { $0.id == item.id })?.status, .canceled)
    }

    func testPreloadingYieldsToTransfersButNotIdleBackgroundRecords() throws {
        let manager = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, _) = manager.beginDownload(suggestedFilename: "queued.zip",
            sourceURL: URL(string: "https://example.com/queued.zip"), transport: .background)
        XCTAssertTrue(manager.hasRecentTransfer())
        XCTAssertFalse(manager.hasRecentTransfer(at: .now.advanced(by: .seconds(20))))
        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        XCTAssertEqual(restored.downloads.first?.status, .inProgress)
        XCTAssertFalse(restored.hasRecentTransfer())
        restored.updateProgress(id: item.id, completed: 0, total: 512)
        XCTAssertFalse(restored.hasRecentTransfer())
        restored.updateProgress(id: item.id, completed: 32, total: 512)
        XCTAssertTrue(restored.hasRecentTransfer())
        restored.markPaused(id: item.id)
        XCTAssertFalse(restored.hasRecentTransfer())
        restored.markResumed(id: item.id)
        XCTAssertTrue(restored.hasRecentTransfer())
    }

    func testProgressPauseAndResumeStateArePersisted() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, _) = service.beginDownload(
            suggestedFilename: "Archive.zip",
            sourceURL: URL(string: "https://example.com/archive.zip"),
            transport: .background
        )

        service.updateProgress(id: item.id, completed: 256, total: 1024)
        var updated = try XCTUnwrap(service.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(updated.progress, 0.25, accuracy: 0.001)
        XCTAssertEqual(updated.receivedBytes, 256)
        XCTAssertEqual(updated.expectedBytes, 1024)
        XCTAssertEqual(updated.transport, .background)

        let resumeData = Data("resume".utf8)
        service.markPaused(id: item.id, resumeData: resumeData)
        updated = try XCTUnwrap(service.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(updated.status, .paused)
        XCTAssertEqual(service.resumeData(id: item.id), resumeData)

        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        XCTAssertEqual(restored.downloads.first(where: { $0.id == item.id })?.status, .paused)
        restored.delete(updated)
        XCTAssertNil(restored.resumeData(id: item.id))
    }

    func testUnknownProgressDropsAnOldPercentageAndCanRecover() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let item = service.beginDownload(suggestedFilename: "Progress.mp4", sourceURL: nil, transport: .streaming).0
        service.updateProgress(id: item.id, completed: 10, total: 20)
        XCTAssertEqual(service.downloads.first { $0.id == item.id }?.progress, 0.5)
        service.updateProgress(id: item.id, completed: 11, total: -1)
        XCTAssertEqual(service.downloads.first { $0.id == item.id }?.expectedBytes, 0)
        XCTAssertEqual(service.downloads.first { $0.id == item.id }?.progress, 0)
        service.updateProgress(id: item.id, completed: 12, total: 20)
        XCTAssertEqual(service.downloads.first { $0.id == item.id }?.progress, 0.6)
    }

    func testMissingResumeDataDoesNotCreateAnUnresumablePausedDownload() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, _) = service.beginDownload(
            suggestedFilename: "Archive.zip",
            sourceURL: URL(string: "https://example.com/archive.zip"),
            transport: .background
        )

        service.markPaused(id: item.id, resumeData: nil)

        let updated = try XCTUnwrap(service.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(updated.status, .inProgress)
        XCTAssertNil(service.resumeData(id: item.id))
    }

    func testStreamingDownloadCanPauseResumeAndDelete() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, fileURL) = service.beginDownload(
            suggestedFilename: "Video.mp4",
            sourceURL: URL(string: "https://example.com/video.mp4"),
            transport: .streaming
        )
        try Data("partial-video".utf8).write(to: fileURL)
        service.updateProgress(id: item.id, completed: 300, total: 1_000)

        service.markPaused(id: item.id)
        var updated = try XCTUnwrap(service.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(updated.status, .paused)
        XCTAssertEqual(updated.progress, 0.3, accuracy: 0.001)

        service.markResumed(id: item.id)
        updated = try XCTUnwrap(service.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(updated.status, .inProgress)

        service.markPaused(id: item.id)
        service.delete(updated)
        XCTAssertNil(service.downloads.first(where: { $0.id == item.id }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testClearFinishedPreservesPausedDownloads() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (paused, _) = service.beginDownload(
            suggestedFilename: "Paused.mp4",
            sourceURL: URL(string: "https://example.com/paused.mp4"),
            transport: .hls
        )
        service.markPaused(id: paused.id)
        let (finished, finishedURL) = service.beginDownload(
            suggestedFilename: "Finished.pdf",
            sourceURL: URL(string: "https://example.com/finished.pdf")
        )
        try Data("finished".utf8).write(to: finishedURL)
        service.markFinished(id: finished.id)

        service.clearFinished()

        XCTAssertEqual(service.downloads.map(\.id), [paused.id])
        XCTAssertEqual(service.downloads.first?.status, .paused)
        XCTAssertEqual(try Data(contentsOf: finishedURL), Data("finished".utf8))
        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        XCTAssertNil(restored.downloads.first { $0.id == finished.id })
        XCTAssertEqual(try Data(contentsOf: finishedURL), Data("finished".utf8))
    }

    func testInterruptedPausedStreamingDownloadIsCanceledAfterRelaunch() throws {
        let service = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, fileURL) = service.beginDownload(
            suggestedFilename: "Streaming.mp4",
            sourceURL: URL(string: "https://example.com/streaming.mp4"),
            transport: .streaming
        )
        try Data("partial".utf8).write(to: fileURL)
        service.markPaused(id: item.id)

        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)

        XCTAssertEqual(restored.downloads.first(where: { $0.id == item.id })?.status, .canceled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testBackgroundDownloadSurvivesReloadAndOrphansAreReconciled() throws {
        let first = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        let (item, _) = first.beginDownload(
            suggestedFilename: "Video.mp4",
            sourceURL: URL(string: "https://example.com/video.mp4"),
            transport: .background
        )

        let restored = DownloadManagerService(userDefaults: defaults, storageDirectory: directory)
        XCTAssertEqual(restored.downloads.first(where: { $0.id == item.id })?.status, .inProgress)

        restored.reconcileBackgroundDownloads(
            activeIDs: [],
            now: item.startedAt.addingTimeInterval(10)
        )
        XCTAssertEqual(restored.downloads.first(where: { $0.id == item.id })?.status, .failed)
    }

    func testSharedDownloadLocationUsesDocumentsDownloadsFolder() {
        XCTAssertEqual(DownloadManagerService.downloadsDirectory.lastPathComponent, "Downloads")
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool,
            true
        )
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool,
            true
        )
    }

    func testWebResourceCookiesRespectDomainPathSecureAndExpiration() throws {
        let now = Date()
        let cookies = [
            try makeCookie(name: "domain", domain: ".example.com", path: "/account", secure: true),
            try makeCookie(name: "hostOnly", domain: "example.com", path: "/"),
            try makeCookie(name: "wrongPath", domain: ".example.com", path: "/private"),
            try makeCookie(
                name: "expired",
                domain: ".example.com",
                path: "/account",
                expires: now.addingTimeInterval(-60)
            )
        ]

        let secureURL = try XCTUnwrap(URL(string: "https://sub.example.com/account/profile"))
        XCTAssertEqual(
            WebResourceDownloadService.matchingCookies(from: cookies, for: secureURL, now: now).map(\.name),
            ["domain"]
        )

        let insecureURL = try XCTUnwrap(URL(string: "http://sub.example.com/account/profile"))
        XCTAssertTrue(
            WebResourceDownloadService.matchingCookies(from: cookies, for: insecureURL, now: now).isEmpty
        )

        let pathBoundaryURL = try XCTUnwrap(URL(string: "https://sub.example.com/accounting"))
        XCTAssertTrue(
            WebResourceDownloadService.matchingCookies(from: cookies, for: pathBoundaryURL, now: now).isEmpty
        )
    }

    func testWebResourceReferrerUsesStrictOriginBehavior() throws {
        let pageURL = try XCTUnwrap(URL(string: "https://example.com/private?q=secret"))
        let sameOrigin = try XCTUnwrap(URL(string: "https://example.com/image.jpg"))
        let crossOrigin = try XCTUnwrap(URL(string: "https://cdn.example.net/image.jpg"))
        let downgrade = try XCTUnwrap(URL(string: "http://cdn.example.net/image.jpg"))

        XCTAssertEqual(
            WebResourceDownloadService.referrerHeader(pageURL: pageURL, resourceURL: sameOrigin),
            pageURL.absoluteString
        )
        XCTAssertEqual(
            WebResourceDownloadService.referrerHeader(pageURL: pageURL, resourceURL: crossOrigin),
            "https://example.com/"
        )
        XCTAssertNil(
            WebResourceDownloadService.referrerHeader(pageURL: pageURL, resourceURL: downgrade)
        )
    }

    private func makeCookie(
        name: String,
        domain: String,
        path: String,
        secure: Bool = false,
        expires: Date? = nil
    ) throws -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: "value",
            .domain: domain,
            .path: path
        ]
        if secure {
            properties[.secure] = "TRUE"
        }
        if let expires {
            properties[.expires] = expires
        }
        return try XCTUnwrap(HTTPCookie(properties: properties))
    }
}
