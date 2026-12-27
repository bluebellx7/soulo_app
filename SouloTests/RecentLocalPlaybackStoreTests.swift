import XCTest
@testable import Soulo

private final class RecentPlaybackCountingDefaults: UserDefaults {
    var writes = 0
    override func set(_ value: Any?, forKey defaultName: String) {
        writes += 1
        super.set(value, forKey: defaultName)
    }
}

@MainActor final class WebVideoHistoryTests: XCTestCase {
    private func makeStore() -> (WebVideoHistory, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (WebVideoHistory(directory: directory), directory)
    }

    private func resource(_ path: String, title: String = "Example", page: URL? = nil) -> WebMediaResource {
        .init(kind: .video, url: URL(string: "https://cdn.example/" + path)!, title: title,
              posterURL: nil, delivery: .hls, sourcePageURL: page)
    }

    func testReplayShortcutSelectsLatestSavedVideoAndRespectsPrivacyAndDeletion() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(store.latestForReplay(isPrivate: false))
        let page = try XCTUnwrap(URL(string: "https://movies.example/watch/1"))
        let second = try XCTUnwrap(store.record(resource: resource("second.m3u8"), page: page, episode: nil,
                                                elapsed: 70, duration: 120, now: Date(timeIntervalSince1970: 500)))
        let first = try XCTUnwrap(store.record(resource: resource("first.m3u8"), page: page, episode: nil,
                                               elapsed: 120, duration: 120, now: Date(timeIntervalSince1970: 300)))
        let reloaded = WebVideoHistory(directory: directory)
        XCTAssertNil(reloaded.latestForReplay(isPrivate: true))
        XCTAssertEqual(reloaded.latestForReplay(isPrivate: false)?.id, second)
        XCTAssertEqual(reloaded.latestForReplay(isPrivate: false)?.resumePosition, 70)
        reloaded.delete(second)
        XCTAssertEqual(reloaded.latestForReplay(isPrivate: false)?.id, first)
        XCTAssertEqual(reloaded.latestForReplay(isPrivate: false)?.resumePosition, 0)
    }

    func testSignedAddressUpdatesAndReopeningKeepsTheSameRecord() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let page = URL(string: "https://movies.example/watch/5")!
        let first = resource("movie.m3u8?video=5&token=expired", page: page)
        let second = resource("movie.m3u8?video=5&token=renewed", page: page)
        let other = resource("movie.m3u8?video=6&token=renewed", title: "Other", page: page)
        let id = try XCTUnwrap(store.record(resource: first, page: page, episode: nil, elapsed: 42, duration: 120))
        XCTAssertNotEqual(store.record(resource: other, page: page, episode: nil, elapsed: 6, duration: 120), id)
        XCTAssertEqual(store.record(resource: second, page: page, episode: nil, elapsed: 47, duration: 120), id)
        let saved = WebVideoHistory(directory: directory)
        XCTAssertEqual(saved.records.count, 2)
        XCTAssertEqual(saved.records[id]?.mediaURL, second.url)
        XCTAssertEqual(saved.records[id]?.resumePosition, 47)
        saved.delete(id)
        XCTAssertNil(saved.record(resource: second, page: page, episode: nil, elapsed: 55, duration: 120, id: id))
        XCTAssertNil(WebVideoHistory(directory: directory).records[id])
    }

    func testRefreshOnlyReplacesTheSelectedEpisodeAndKeepsItsPosition() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let series = URL(string: "https://movies.example/watch/series")!
        let first = WebEpisode(title: "Episode 1", url: series.appendingPathComponent("1"))
        let second = WebEpisode(title: "Episode 2", url: series.appendingPathComponent("2"))
        let id = try XCTUnwrap(store.record(resource: resource("old.m3u8"), page: series, episode: first, elapsed: 67, duration: 120))
        let entry = try XCTUnwrap(store.records[id])
        let defaults = UserDefaults.standard
        let privacy = defaults.object(forKey: "is_incognito")
        defer { defaults.set(privacy, forKey: "is_incognito") }
        defaults.set(true, forKey: "is_incognito")
        store.requestRefresh(for: entry)
        XCTAssertFalse(store.canRefreshFromOriginal(first.url))
        defaults.set(false, forKey: "is_incognito")
        store.requestRefresh(for: entry)
        XCTAssertTrue(store.canRefreshFromOriginal(first.url))
        XCTAssertNil(store.refreshFromOriginal(resource: resource("episode2.m3u8"), page: series, episode: second, duration: 120))
        let fresh = resource("new-cdn-path.m3u8", page: first.url)
        XCTAssertEqual(store.refreshFromOriginal(resource: fresh, page: first.url, episode: nil, duration: 120)?.id, id)
        XCTAssertEqual(store.records[id]?.mediaURL, fresh.url)
        XCTAssertEqual(store.records[id]?.resumePosition, 67)
        XCTAssertEqual(store.records[id]?.lastPlayed, entry.lastPlayed)
        XCTAssertEqual(store.records.count, 1)
    }

    func testClearAllRemovesPersistedHistoryAndStopsExistingProgressReporters() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = UserDefaults.standard
        let privacy = defaults.object(forKey: "is_incognito")
        defer { defaults.set(privacy, forKey: "is_incognito") }
        defaults.set(false, forKey: "is_incognito")

        let page = URL(string: "https://movies.example/watch/series")!
        let clip = resource("one.m3u8")
        let otherClip = resource("two.m3u8")
        let progress = WebVideoHistoryProgress(resource: clip, page: page, history: store)
        let waitingProgress = WebVideoHistoryProgress(resource: otherClip, page: page, history: store)
        progress.update(elapsed: 10, duration: 120, playing: true, presentation: .fullscreen)
        let first = try XCTUnwrap(store.records.values.first)
        let secondID = try XCTUnwrap(store.record(resource: otherClip, page: page, episode: nil, elapsed: 20, duration: 120))
        XCTAssertEqual(WebVideoHistory(directory: directory).records.count, 2)
        store.requestRefresh(for: first)
        XCTAssertTrue(store.canRefreshFromOriginal(page))
        try FileManager.default.removeItem(at: directory.appendingPathComponent(secondID.uuidString + ".json"))

        try store.clearAll()
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(WebVideoHistory(directory: directory).records.isEmpty)
        XCTAssertFalse(store.canRefreshFromOriginal(page))
        progress.update(elapsed: 30, duration: 120, playing: true, presentation: .fullscreen, force: true)
        waitingProgress.update(elapsed: 30, duration: 120, playing: true, presentation: .fullscreen)
        XCTAssertTrue(store.records.isEmpty)

        let newProgress = WebVideoHistoryProgress(resource: clip, page: page, history: store)
        newProgress.update(elapsed: 4, duration: 120, playing: true, presentation: .fullscreen)
        XCTAssertEqual(WebVideoHistory(directory: directory).records.values.map(\.elapsed), [4])
    }

    func testHistoryRecordsFullscreenAndRequiresOptInForInlineProgress() throws {
        let defaults = UserDefaults.standard
        let inlineKey = WebVideoHistoryPresentation.recordsInlineKey
        let savedInline = defaults.object(forKey: inlineKey)
        let savedPrivacy = defaults.object(forKey: "is_incognito")
        let page = try XCTUnwrap(URL(string: "https://movies.example/watch/" + UUID().uuidString))
        let store = WebVideoHistory.shared
        defer {
            for entry in store.records.values.filter({ $0.originalPage == page }) { store.delete(entry.id) }
            defaults.set(savedInline, forKey: inlineKey)
            defaults.set(savedPrivacy, forKey: "is_incognito")
        }
        defaults.removeObject(forKey: inlineKey)
        defaults.set(false, forKey: "is_incognito")
        let clip = resource("start.m3u8", page: page)
        let progress = WebVideoHistoryProgress(resource: clip, page: page)

        progress.update(elapsed: 5, duration: 120, playing: true, presentation: .inline)
        XCTAssertFalse(store.records.values.contains { $0.originalPage == page })
        progress.update(elapsed: 11, duration: 120, playing: true, presentation: .fullscreen)
        let entry = try XCTUnwrap(store.records.values.first { $0.originalPage == page })
        XCTAssertEqual(entry.elapsed, 11)
        progress.update(elapsed: 18, duration: 120, playing: true, presentation: .inline, force: true)
        XCTAssertEqual(store.records[entry.id]?.elapsed, 11)

        store.requestRefresh(for: entry)
        let renewed = resource("renewed.m3u8", page: page)
        let refreshedProgress = WebVideoHistoryProgress(resource: renewed, page: page)
        refreshedProgress.update(elapsed: 18, duration: 120, playing: true, presentation: .inline)
        XCTAssertEqual(store.records[entry.id]?.mediaURL, renewed.url)
        XCTAssertEqual(store.records[entry.id]?.elapsed, 11)

        defaults.set(true, forKey: inlineKey)
        refreshedProgress.update(elapsed: 24, duration: 120, playing: true, presentation: .inline, force: true)
        XCTAssertEqual(store.records[entry.id]?.elapsed, 24)
        refreshedProgress.update(elapsed: 30, duration: 120, playing: true, presentation: .inactive, force: true)
        XCTAssertEqual(store.records[entry.id]?.elapsed, 24)
        XCTAssertEqual(store.records.values.filter { $0.originalPage == page }.count, 1)
    }
}

@MainActor
final class RecentLocalPlaybackStoreTests: XCTestCase {
    private var root: URL!
    private var downloads: URL!
    private var suite: String!
    private var defaults: RecentPlaybackCountingDefaults!

    override func setUpWithError() throws {
        suite = "recent-local-playback-" + UUID().uuidString
        defaults = RecentPlaybackCountingDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        downloads = root.appendingPathComponent("old-container/Documents/Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
        defaults = nil
        root = nil
        downloads = nil
        suite = nil
    }

    @discardableResult
    private func write(_ relative: String, in folder: URL? = nil) throws -> URL {
        let url = (folder ?? downloads).appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("test media".utf8).write(to: url)
        return url
    }

    func testRelativeMediaPathAndTitleSurviveAContainerMove() throws {
        let file = try write("Series/Season 1/episode #1.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: file, title: "Episode 1")
        let data = try XCTUnwrap(defaults.data(forKey: RecentLocalPlaybackStore.storageKey))
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(record["relativePath"], "Series/Season 1/episode #1.mp4")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("old-container"))
        let movedDownloads = root.appendingPathComponent("new-container/Documents/Downloads")
        try FileManager.default.createDirectory(at: movedDownloads.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: downloads, to: movedDownloads)
        let restored = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: movedDownloads)
        XCTAssertEqual(restored.latestURL?.path, movedDownloads.appendingPathComponent("Series/Season 1/episode #1.mp4").resolvingSymlinksInPath().path)
        XCTAssertEqual(restored.title, "Episode 1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(restored.latestURL).path))
    }

    func testDismissingContinuationKeepsFileAndPositionAndIgnoresLatePlayerTicks() throws {
        let file = try write("keep.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: file, title: "Keep")
        defaults.set(125.0, forKey: MediaSession.positionKey(file))
        store.dismissLatest()
        for _ in 0..<20 { store.record(url: file, title: "Keep") }
        XCTAssertNil(store.latestURL)
        XCTAssertNil(defaults.data(forKey: RecentLocalPlaybackStore.storageKey))
        XCTAssertNil(RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads).latestURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(file)), 125)
    }

    func testExplicitPlaybackCanRestoreDismissedContinuationButPrivatePlaybackCannot() throws {
        let file = try write("again.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: file, title: "Again")
        store.dismissLatest()
        store.beginPlayback(url: file, persistPosition: false)
        store.record(url: file, title: "Again", persistPosition: false)
        store.record(url: file, title: "Late ordinary callback")
        XCTAssertNil(store.latestURL)
        store.beginPlayback(url: file)
        store.record(url: file, title: "Again")
        XCTAssertEqual(store.latestURL?.path, file.resolvingSymlinksInPath().path)
    }

    func testExternalURLsAndEscapingPathsLeaveThePreviousEntryUnchanged() throws {
        let file = try write("keep.mp3")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: file, title: "Keep")
        let original = defaults.data(forKey: RecentLocalPlaybackStore.storageKey)
        let external = try write("outside.mp4", in: root)
        let candidates: [URL] = [external, try XCTUnwrap(URL(string: "https://example.com/media.mp4")),
                    downloads.appendingPathComponent("../outside.mp4"),
                    downloads.deletingLastPathComponent().appendingPathComponent("Downloads-other/movie.mp4"), downloads]
        for url in candidates {
            store.record(url: url, title: "Should not replace")
        }
        XCTAssertEqual(store.latestURL?.path, file.resolvingSymlinksInPath().path)
        XCTAssertEqual(store.title, "Keep")
        XCTAssertEqual(defaults.data(forKey: RecentLocalPlaybackStore.storageKey), original)
    }

    func testUnsafeOrDamagedStoredPathsAreIgnoredWithoutRewritingPreferences() throws {
        for path in ["", "../outside.mp4", "/absolute.mp4", "Series/../../outside.mp4", "Series//movie.mp4", "Series/./movie.mp4", "movie\u{0000}.mp4"] {
            let data = try JSONEncoder().encode(["relativePath": path, "title": "Unsafe"])
            defaults.set(data, forKey: RecentLocalPlaybackStore.storageKey)
            let before = defaults.writes
            let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
            XCTAssertNil(store.latestURL, path)
            XCTAssertNil(store.title, path)
            XCTAssertEqual(defaults.writes, before)
            XCTAssertEqual(defaults.data(forKey: RecentLocalPlaybackStore.storageKey), data)
        }
        let damaged = Data("broken record".utf8)
        defaults.set(damaged, forKey: RecentLocalPlaybackStore.storageKey)
        XCTAssertNil(RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads).latestURL)
        XCTAssertEqual(defaults.data(forKey: RecentLocalPlaybackStore.storageKey), damaged)
    }

    func testSymlinksCannotRecordOrRestoreAnOutsideFile() throws {
        let external = root.appendingPathComponent("outside")
        let file = try write("movie.mp4", in: external)
        let link = downloads.appendingPathComponent("Linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: link.appendingPathComponent(file.lastPathComponent), title: "Outside")
        XCTAssertNil(store.latestURL)
        let forged = try JSONEncoder().encode(["relativePath": "Linked/movie.mp4", "title": "Outside"])
        defaults.set(forged, forKey: RecentLocalPlaybackStore.storageKey)
        XCTAssertNil(RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads).latestURL)
    }

    func testPrivateAndRepeatedPositionTicksDoNotWriteOrReplaceTheOrdinaryEntry() throws {
        let first = try write("one.mp4"), second = try write("two.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: first, title: "One")
        let before = defaults.writes
        for _ in 0..<20 { store.record(url: first, title: " One \n") }
        store.record(url: second, title: "Private", persistPosition: false)
        XCTAssertEqual(defaults.writes, before)
        XCTAssertEqual(store.latestURL?.path, first.resolvingSymlinksInPath().path)
        XCTAssertEqual(store.title, "One")
        let restored = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        restored.record(url: first, title: "One")
        XCTAssertEqual(defaults.writes, before)
        store.record(url: first, title: "Renamed title")
        XCTAssertEqual(defaults.writes, before + 1)
        XCTAssertEqual(store.title, "Renamed title")
    }

    func testDeletionOnlyClearsTheMatchingFileOrParentAfterRemoval() throws {
        let file = try write("Videos/one.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: file, title: "One")
        store.clearIfContained(in: [root, downloads.appendingPathComponent("Videos 2"), downloads.appendingPathComponent("other.mp4")])
        XCTAssertNotNil(store.latestURL)
        let folder = file.deletingLastPathComponent()
        try FileManager.default.removeItem(at: folder)
        store.clearIfContained(in: [folder])
        XCTAssertNil(store.latestURL)
        XCTAssertNil(store.title)
        XCTAssertNil(defaults.data(forKey: RecentLocalPlaybackStore.storageKey))
        XCTAssertNil(RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads).latestURL)
    }

    func testRenamingTheRecentFileUpdatesItsFilenameTitleAndResumePosition() throws {
        let old = try write("before.mp4"), next = downloads.appendingPathComponent("after.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: old, title: old.lastPathComponent)
        defaults.set(125.0, forKey: MediaSession.positionKey(old))
        try FileManager.default.moveItem(at: old, to: next)
        store.relocate(from: old, to: next)
        XCTAssertEqual(store.latestURL?.path, next.resolvingSymlinksInPath().path)
        XCTAssertEqual(store.title, "after.mp4")
        XCTAssertNil(defaults.object(forKey: MediaSession.positionKey(old)))
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(next)), 125)
        let restored = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        XCTAssertEqual(restored.latestURL?.path, next.resolvingSymlinksInPath().path)
        XCTAssertEqual(restored.title, "after.mp4")
    }

    func testMovingTheParentDirectoryRetainsTheCustomTitleAndNestedPosition() throws {
        let old = try write("Series/Season 1/episode.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: old, title: "Custom episode title")
        defaults.set(66.0, forKey: MediaSession.positionKey(old))
        let source = downloads.appendingPathComponent("Series"), destination = downloads.appendingPathComponent("Moved")
        try FileManager.default.moveItem(at: source, to: destination)
        store.relocate(from: source, to: destination)
        let next = destination.appendingPathComponent("Season 1/episode.mp4")
        XCTAssertEqual(store.latestURL?.path, next.resolvingSymlinksInPath().path)
        XCTAssertEqual(store.title, "Custom episode title")
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(next)), 66)
        XCTAssertNil(defaults.object(forKey: MediaSession.positionKey(old)))
    }

    func testRelocationIgnoresUnrelatedFoldersAndRejectsOutsideOrSymlinkTargets() throws {
        let old = try write("Videos 2/episode.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: old, title: "Keep")
        let external = root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let link = downloads.appendingPathComponent("Linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)
        let before = defaults.writes
        store.relocate(from: downloads.appendingPathComponent("Videos"), to: downloads.appendingPathComponent("Other"))
        store.relocate(from: old, to: external.appendingPathComponent("episode.mp4"))
        store.relocate(from: old, to: link.appendingPathComponent("episode.mp4"))
        store.relocate(from: root, to: downloads.appendingPathComponent("Other"))
        XCTAssertEqual(defaults.writes, before)
        XCTAssertEqual(store.latestURL?.path, old.resolvingSymlinksInPath().path)
        XCTAssertEqual(store.title, "Keep")
    }

    func testRelocationCanFollowAFileOperationRollbackWithoutLosingTheEntry() throws {
        let old = try write("before.mp4"), next = downloads.appendingPathComponent("after.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: old, title: old.lastPathComponent)
        defaults.set(42.0, forKey: MediaSession.positionKey(old))
        try FileManager.default.moveItem(at: old, to: next)
        store.relocate(from: old, to: next)
        try FileManager.default.moveItem(at: next, to: old)
        store.relocate(from: next, to: old)
        XCTAssertEqual(store.latestURL?.path, old.resolvingSymlinksInPath().path)
        XCTAssertEqual(store.title, old.lastPathComponent)
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(old)), 42)
        XCTAssertNil(defaults.object(forKey: MediaSession.positionKey(next)))
    }

    func testALatePositionTickCannotRecreateTheEntryAfterItsFileWasDeleted() throws {
        let file = try write("deleted.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: file, title: "Deleted")
        try FileManager.default.removeItem(at: file)
        store.clearIfContained(in: [file])
        let before = defaults.writes
        store.record(url: file, title: "Late player callback")
        XCTAssertNil(store.latestURL)
        XCTAssertNil(defaults.data(forKey: RecentLocalPlaybackStore.storageKey))
        XCTAssertEqual(defaults.writes, before)
    }

    func testRelocatingBeforeTheTargetExistsDoesNotMoveTheEntryOrPosition() throws {
        let file = try write("before.mp4"), missing = downloads.appendingPathComponent("missing.mp4")
        let store = RecentLocalPlaybackStore(userDefaults: defaults, rootURL: downloads)
        store.record(url: file, title: "Keep")
        defaults.set(20.0, forKey: MediaSession.positionKey(file))
        let before = defaults.writes
        store.relocate(from: file, to: missing)
        XCTAssertEqual(store.latestURL?.path, file.resolvingSymlinksInPath().path)
        XCTAssertEqual(store.title, "Keep")
        XCTAssertEqual(defaults.double(forKey: MediaSession.positionKey(file)), 20)
        XCTAssertNil(defaults.object(forKey: MediaSession.positionKey(missing)))
        XCTAssertEqual(defaults.writes, before)
    }
}
