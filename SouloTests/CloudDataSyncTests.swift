import UIKit
import CoreData
import XCTest
@testable import Soulo

@MainActor
final class CloudDataSyncTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let a = CloudIdentity.hash("A")
    private let b = CloudIdentity.hash("B")

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func defaults() -> UserDefaults {
        let name = "CloudTests." + UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }
    private func make(_ db: LibraryStore, _ d: UserDefaults, video: WebVideoHistory? = nil,
                      wallpaper: WallpaperManager? = nil, extensions: BrowserExtensionService? = nil,
                      account: String = "same") -> CloudDataSync {
        let folder = root.appendingPathComponent("cloud")
        let service = CloudDataSync(defaults: d, locationProvider: { (folder, account) },
                                    video: video, wallpaper: wallpaper, extensions: extensions)
        service.attach(db.container)
        return service
    }
    private func keywords(_ db: LibraryStore) throws -> Set<String> {
        let context = db.container.newBackgroundContext()
        return try context.performAndWait { Set(try context.fetch(SearchHistoryRecord.request()).map(\.keyword)) }
    }

    func testLocalAdapterIdentityIsNotAStoreReceipt() async throws {
        var record = WebExtensionRecord(id: UUID(), name: "TYTY", version: "0.6.7", storedResourceName: "Extension",
            requestedPermissionCount: 0, requestedSiteCount: 0, isEnabled: false, installedAt: Date())
        record.packageIdentity = WebExtensionTYTYAdapter.packageIdentity
        XCTAssertNil(record.cloudStorePage)
        record.sourceURL = "https://downloads.example.org/package.zip?private=token"
        XCTAssertNil(record.cloudStorePage)
        record.verifiedStoreIdentifier = WebExtensionTYTYAdapter.chromeID
        let page = try XCTUnwrap(record.cloudStorePage)
        record.verifiedStoreIdentifier = nil
        record.sourceURL = page.absoluteString
        XCTAssertEqual(record.cloudStorePage, page)
        if #unavailable(iOS 18.4) {
            let service = BrowserExtensionService(extensionRoot: root, updateDefaults: defaults())
            let item = CloudExtension(name: record.name, version: record.version, storePage: nil, script: nil)
            do {
                _ = try await item.prepareCloudPreview(service: service, automatic: true)
                XCTFail("Unsupported WebExtensions must stop before preparing the package")
            } catch BrowserExtensionError.unsupportedSystem { }
        }
    }

    func testUnavailableStoreDoesNotFailCloudOrBlockOtherExtensions() async throws {
        let folder = root.appendingPathComponent("cloud")
        let original = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        var missing = WebExtensionRecord(id: UUID(), name: "A", version: "1", storedResourceName: "Extension",
            requestedPermissionCount: 0, requestedSiteCount: 0, isEnabled: false, installedAt: Date())
        missing.verifiedStoreIdentifier = "abcdefghijklmnopabcdefghijklmnop"
        let payload = try JSONEncoder().encode([missing])
        let data = try JSONSerialization.data(withJSONObject: ["userScripts": [], "webExtensions": try JSONSerialization.jsonObject(with: payload)])
        try data.write(to: original.appendingPathComponent("extensions.json"))
        let source = BrowserExtensionService(extensionRoot: original, updateDefaults: defaults())
        let target = BrowserExtensionService(extensionRoot: root.appendingPathComponent("target"), updateDefaults: defaults())
        _ = try source.saveUserScript(id: nil, fallbackName: "Z", source: "// ==UserScript==\n// @name Z\n// @match https://example.org/*\n// ==/UserScript==\nvoid 0;", explicitPatterns: nil, injectionTime: .documentStart)
        let sender = make(try LibraryStore(inMemory: true), defaults(), extensions: source)
        var attempts = 0
        let receiver = CloudDataSync(defaults: defaults(), locationProvider: { (folder, "same") },
                                     extensions: target, previewExtension: { _, _ in
            attempts += 1
            throw WebExtensionStoreInstallError.unavailable
        })
        receiver.attach(try LibraryStore(inMemory: true).container)
        sender.setEnabled(true, for: .extensions)
        receiver.setEnabled(true, for: .extensions)
        await sender.synchronizeNow()
        await receiver.synchronizeNow()
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(receiver.issues.isEmpty)
        XCTAssertEqual(receiver.installFailures.count, 1)
        XCTAssertNil(receiver.installingExtension)
        XCTAssertEqual(target.userScripts.filter { $0.name == "Z" }.count, 1)
        // A successfully restored script posts a local inventory change. The
        // follow-up exchange publishes it without retrying the missing store item.
        await receiver.synchronizeNow()
        XCTAssertEqual(receiver.phases[.extensions], .complete)
        XCTAssertEqual(receiver.installFailures.count, 1)
        XCTAssertEqual(attempts, 1)
        await receiver.synchronizeNow(retryInstallations: true)
        XCTAssertEqual(attempts, 2)
        receiver.setEnabled(false, for: .extensions)
        XCTAssertTrue(receiver.installFailures.isEmpty)
    }

    func testDriveNotificationsPreserveSwitchesAndRetryOnlyForOriginalAccount() async throws {
        let d = defaults()
        var state = CloudAccount.ready("original")
        let folder = root.appendingPathComponent("cloud")
        let db = try LibraryStore(inMemory: true)
        let sync = CloudDataSync(defaults: d, locationProvider: { (folder, "original") }, accountCheck: { state })
        sync.attach(db.container)
        sync.setEnabled(true, for: .searches)
        d.set(true, forKey: BookmarkCloudSyncService.enabledKey)
        SearchHistoryService.addEntry(keyword: "keep", platformID: nil, context: db.mainContext)
        state = .unavailable
        sync.identityDidChange()
        await sync.synchronizeNow()
        XCTAssertTrue(sync.accountUnavailable)
        XCTAssertTrue(sync.enabled.contains(.searches))
        XCTAssertTrue(d.bool(forKey: BookmarkCloudSyncService.enabledKey))
        XCTAssertFalse(sync.accountChanged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        state = .ready("original")
        sync.identityDidChange()
        await sync.synchronizeNow()
        XCTAssertFalse(sync.accountUnavailable)
        XCTAssertTrue(sync.enabled.contains(.searches))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        sync.identityDidChange()
        XCTAssertFalse(sync.accountChanged)
        state = .changed
        sync.identityDidChange()
        XCTAssertTrue(sync.accountChanged)
        XCTAssertTrue(sync.enabled.isEmpty)
        XCTAssertFalse(d.bool(forKey: BookmarkCloudSyncService.enabledKey))
        XCTAssertEqual(try keywords(db), ["keep"])
    }

    func testUnverifiableLegacyBindingPausesUntilExplicitReset() {
        let d = defaults()
        d.set(CloudIdentity.hash("legacy"), forKey: CloudAccount.scopeKey)
        let check = { CloudAccount.evaluate("current" as NSString, defaults: d, bind: true) }
        let sync = CloudDataSync(defaults: d, locationProvider: { nil }, accountCheck: check)
        sync.setEnabled(true, for: .extensions)
        sync.setEnabled(true, for: .tabs)
        XCTAssertFalse(sync.verifyAccount())
        XCTAssertTrue(sync.needsAccountReview)
        XCTAssertFalse(sync.accountChanged)
        XCTAssertEqual(sync.enabled, [.extensions, .tabs])
        sync.resetUnverifiedAccount()
        XCTAssertFalse(sync.needsAccountReview)
        XCTAssertTrue(sync.enabled.isEmpty)
        XCTAssertNil(d.string(forKey: CloudAccount.scopeKey))
        sync.setEnabled(true, for: .tabs)
        XCTAssertTrue(sync.verifyAccount())
        XCTAssertEqual(sync.enabled, [.tabs])
    }

    func testAccountBindingUsesObjectEqualityAndPreservesLegacyScope() throws {
        let d = defaults()
        let archive = try NSKeyedArchiver.archivedData(withRootObject: "first" as NSString, requiringSecureCoding: false)
        let scope = CloudIdentity.hash(archive)
        d.set(scope, forKey: CloudAccount.scopeKey)
        XCTAssertEqual(CloudAccount.evaluate("first" as NSString, defaults: d, bind: true), .ready(scope))
        XCTAssertEqual(CloudAccount.evaluate(nil, defaults: d, bind: false), .unavailable)
        XCTAssertEqual(CloudAccount.evaluate(NSMutableString(string: "first"), defaults: d, bind: false), .ready(scope))
        XCTAssertEqual(CloudAccount.evaluate("second" as NSString, defaults: d, bind: true), .changed)
        XCTAssertEqual(CloudAccount.evaluate("first" as NSString, defaults: d, bind: false), .ready(scope))
    }

    func testBulkTabsStaySuspendedAndDoNotReappearAfterRestart() async throws {
        let standard = UserDefaults.standard
        let old = standard.object(forKey: "is_incognito")
        let storage = "soulo.test.tabs." + UUID().uuidString
        defer {
            standard.set(old, forKey: "is_incognito")
            standard.removeObject(forKey: storage)
        }
        standard.set(false, forKey: "is_incognito")
        let folder = root.appendingPathComponent("cloud")
        let disk = CloudDataDisk(provider: { (folder, "same") })
        let records = try (0..<86).map { index -> CloudDataJournal.Record in
            let url = URL(string: "https://example.org/\(index)")
            let item = try XCTUnwrap(CloudTab(url, device: "iPad", writer: a, tabID: UUID(), position: index))
            return .init(date: .distantPast, origin: a, value: .tab(item))
        }
        let snapshot = try await disk.makeLocal(kind: .tabs, writer: a, entries: records, photoFiles: [:])
        let plan = try await disk.plan(snapshot, account: "same", metadata: [], removals: [:])
        try await disk.commit(plan)
        let prefs = defaults()
        let initial = TabManager(storageKey: storage)
        let local = try XCTUnwrap(initial.activeTab)
        local.webViewModel.currentURL = URL(string: "https://example.org/1")
        let receiver = make(try LibraryStore(inMemory: true), prefs)
        receiver.register(initial)
        receiver.setEnabled(true, for: .tabs)
        for expected in [41, 81, 86] {
            await receiver.synchronizeNow()
            XCTAssertEqual(initial.tabs.count, expected)
            XCTAssertEqual(initial.activeTab?.id, local.id)
            XCTAssertTrue(initial.tabs.dropFirst().allSatisfy { !$0.isAlive && $0.webViewModel.webView == nil })
        }
        let closed = try XCTUnwrap(initial.tabs.last)
        initial.closeTab(id: closed.id)
        initial.saveToDisk()
        receiver.setEnabled(false, for: .tabs)
        let restarted = TabManager(storageKey: storage)
        let service = make(try LibraryStore(inMemory: true), prefs)
        service.register(restarted)
        service.setEnabled(true, for: .tabs)
        await service.synchronizeNow()
        XCTAssertEqual(restarted.tabs.count, 85)
        XCTAssertEqual(restarted.activeTab?.id, local.id)
        XCTAssertFalse(restarted.tabs.contains { $0.webViewModel.currentURL == closed.suspendedURL })
        service.setEnabled(false, for: .tabs)
    }

    func testTabsMergeLiveWindowsIgnorePrivateAndNeverInferClosureFromMissingURLs() async throws {
        let standard = UserDefaults.standard, key = "is_incognito"
        let old = standard.object(forKey: key)
        let ids = (0..<3).map { _ in "soulo_saved_tabs." + UUID().uuidString }
        defer {
            standard.set(old, forKey: key)
            for id in ids { standard.removeObject(forKey: id) }
        }
        standard.set(false, forKey: key)
        let windows = ids.map { TabManager(storageKey: $0) }
        let first = make(try LibraryStore(inMemory: true), defaults())
        let second = make(try LibraryStore(inMemory: true), defaults())
        first.register(windows[0])
        first.register(windows[1])
        second.register(windows[2])
        first.setEnabled(true, for: .tabs)
        second.setEnabled(true, for: .tabs)
        windows[0].activeWebViewModel?.currentURL = URL(string: "https://example.org/home?id=2&access_token=secret#fragment")
        windows[1].activeWebViewModel?.currentURL = URL(string: "https://second.example.org/")
        let original = URL(string: "https://receiver.example.org/")
        windows[2].activeWebViewModel?.currentURL = original
        standard.set(true, forKey: key)
        XCTAssertTrue(windows[0].synchronizePrivacyMode())
        windows[0].activeWebViewModel?.currentURL = URL(string: "https://private.example.org/")
        await first.synchronizeNow()
        await second.synchronizeNow()
        let receiver = windows[2]
        XCTAssertEqual(Set(receiver.normalTabs.compactMap { $0.webViewModel.currentURL?.absoluteString }),
                       ["https://example.org/home?id=2", "https://second.example.org/", "https://receiver.example.org/"])
        XCTAssertEqual(receiver.activeWebViewModel?.currentURL, original)
        XCTAssertTrue(receiver.tabs.dropFirst().allSatisfy { !$0.isAlive && $0.webViewModel.webView == nil })
        let restored = TabManager(storageKey: ids[2])
        XCTAssertEqual(restored.normalTabs.count, 3)
        XCTAssertEqual(restored.normalTabs.compactMap(\.importedAddress).count, 2)
        await second.synchronizeNow()
        XCTAssertEqual(receiver.tabs.count, 3)
        await first.synchronizeNow()
        XCTAssertEqual(windows[0].tabs.count, 1)
        XCTAssertEqual(windows[0].activeWebViewModel?.currentURL?.host, "private.example.org")
        standard.set(false, forKey: key)
        XCTAssertTrue(windows[0].synchronizePrivacyMode())
        XCTAssertEqual(windows[0].tabs.count + windows[1].tabs.count, 3)
        windows[1].activeWebViewModel?.currentURL = URL(string: "https://third.example.org/")
        await first.synchronizeNow()
        await second.synchronizeNow()
        XCTAssertEqual(receiver.tabs.count, 3)
        let updated = try XCTUnwrap(receiver.tabs.first { $0.suspendedURL?.host == "third.example.org" })
        receiver.closeTab(id: updated.id)
        await second.synchronizeNow()
        XCTAssertEqual(receiver.tabs.count, 2)
        windows[0].activeWebViewModel?.currentURL = nil
        windows[1].activeWebViewModel?.currentURL = URL(fileURLWithPath: "/private/test")
        await first.synchronizeNow()
        await second.synchronizeNow()
        XCTAssertEqual(receiver.tabs.count, 2)
        first.setEnabled(false, for: .tabs)
        XCTAssertNil(CloudTab(URL(string: "https://u:p@example.org/"), device: "iPad", writer: a))
        XCTAssertNil(CloudTab(URL(string: "webkit-extension://internal/index.html"), device: "iPad", writer: a))
    }

    func testExtensionInventoryRecoversStoreAndMarketSourcesReportsMissingArchiveAndIsolatesBadPeer() async throws {
        let d = defaults()
        let local = root.appendingPathComponent("extensions")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        func record(_ name: String) -> WebExtensionRecord {
            WebExtensionRecord(id: UUID(), name: name, version: "1", storedResourceName: "Extension",
                requestedPermissionCount: 0, requestedSiteCount: 0, isEnabled: false, installedAt: Date())
        }
        var known = record("Store")
        known.verifiedStoreIdentifier = "abcdefghijklmnopabcdefghijklmnop"
        known.sourceURL = "https://downloads.example.org/extension.zip?token=secret"
        let market = record("Market"), missing = record("Legacy")
        CustomMarketInstallStore(defaults: d)["work-123"] = .init(module: .webExtension, version: 2, extensionID: market.id)
        let payload = try JSONEncoder().encode([known, market, missing])
        let store = try JSONSerialization.data(withJSONObject: ["userScripts": [], "webExtensions": try JSONSerialization.jsonObject(with: payload)])
        try store.write(to: local.appendingPathComponent("extensions.json"))
        let sender = BrowserExtensionService(extensionRoot: local, updateDefaults: d)
        let receiver = BrowserExtensionService(extensionRoot: root.appendingPathComponent("other"), updateDefaults: defaults())
        let one = make(try LibraryStore(inMemory: true), d, extensions: sender)
        let folder = root.appendingPathComponent("cloud")
        let two = CloudDataSync(defaults: defaults(), locationProvider: { (folder, "same") }, extensions: receiver,
                                previewExtension: { _, _ in throw CloudDataError.conflict })
        two.attach(try LibraryStore(inMemory: true).container)
        one.setEnabled(true, for: .extensions)
        two.setEnabled(true, for: .extensions)
        await one.synchronizeNow()
        XCTAssertEqual(one.phases[.extensions], .complete)
        XCTAssertTrue(one.uploadedInventories.contains(.extensions))
        XCTAssertEqual(one.extensionRows.map(\.source), [.link, .link, .missing])
        let corrupt = root.appendingPathComponent("cloud").appendingPathComponent(a + CloudDataKind.extensions.suffix)
        try Data([1, 2, 3]).write(to: corrupt)
        await two.synchronizeNow()
        XCTAssertTrue(two.issues.contains(.extensions))
        XCTAssertEqual(two.phases[.extensions], .failed)
        XCTAssertEqual(two.extensions.count, 2)
        XCTAssertEqual(two.extensions.compactMap(\.marketID), ["work-123"])
        XCTAssertEqual(two.extensions.compactMap(\.storePage), [known.cloudStorePage])
        XCTAssertFalse(try XCTUnwrap(known.cloudStorePage).absoluteString.contains("secret"))
        XCTAssertTrue(receiver.webExtensions.isEmpty)
        try FileManager.default.removeItem(at: corrupt)
        await two.synchronizeNow()
        XCTAssertFalse(two.issues.contains(.extensions))
        XCTAssertEqual(two.extensions.count, 2)
        two.setEnabled(false, for: .extensions)
        XCTAssertTrue(two.extensions.isEmpty)
        XCTAssertTrue(two.extensionRows.isEmpty)
        XCTAssertTrue(two.uploadedInventories.isEmpty)
        XCTAssertFalse(CloudExtension(name: "Unsafe", version: nil, storePage: nil, script: nil, marketID: "../bad").valid)
    }

    func testLargeSearchExchangeKeepsMainActorAvailableAndReplaysWithoutDuplicates() async throws {
        let count = 3_000
        let first = try LibraryStore(inMemory: true), second = try LibraryStore(inMemory: true)
        let one = make(first, defaults()), two = make(second, defaults())
        let seed = first.container.newBackgroundContext()
        try await seed.perform {
            for i in 0..<count { seed.insert(SearchHistoryRecord(keyword: "fixture-\(i)")) }
            try seed.save()
        }
        one.setEnabled(true, for: .searches)
        two.setEnabled(true, for: .searches)
        let started = ProcessInfo.processInfo.systemUptime
        let probe = Task { @MainActor in
            var tick = started, longest = 0.0, samples = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
                let next = ProcessInfo.processInfo.systemUptime
                longest = max(longest, next - tick)
                samples += 1
                tick = next
            }
            return (samples, longest)
        }
        await one.synchronizeNow()
        await two.synchronizeNow()
        let received = ProcessInfo.processInfo.systemUptime
        await two.synchronizeNow()
        let replayed = ProcessInfo.processInfo.systemUptime
        probe.cancel()
        let (samples, longest) = await probe.value
        print("CloudHistoryBench count=\(count) exchange=\(received - started) replay=\(replayed - received) ticks=\(samples) maxGap=\(longest)")
        XCTAssertGreaterThan(samples, 1)
        XCTAssertTrue(one.issues.isEmpty && two.issues.isEmpty)
        let context = second.container.newBackgroundContext()
        let rows = try await context.perform { try context.fetch(SearchHistoryRecord.request()).map(\.keyword) }
        XCTAssertEqual(rows.count, count)
        XCTAssertEqual(Set(rows), Set((0..<count).map { "fixture-\($0)" }))
    }

    func testIndependentHistoriesDelayedNewDeviceDeleteAndReAdd() async throws {
        let first = try LibraryStore(inMemory: true), second = try LibraryStore(inMemory: true)
        let one = make(first, defaults()), two = make(second, defaults())
        let ctx = first.mainContext
        SearchHistoryService.addEntry(keyword: "old", platformID: nil, context: ctx)
        ctx.insert(SearchHistoryRecord(keyword: "private to A", visitedURLString: "https://example.org/page"))
        try ctx.save()
        SearchHistoryService.addEntry(keyword: "new", platformID: nil, context: second.mainContext)
        one.setEnabled(true, for: .searches)
        two.setEnabled(true, for: .searches)
        await two.synchronizeNow()
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertTrue(one.issues.isEmpty && two.issues.isEmpty)
        XCTAssertEqual(try keywords(first), ["old", "new", "private to A"])
        XCTAssertEqual(try keywords(second), ["old", "new"])
        try SearchHistoryService.deleteSearches(matching: "old", context: ctx)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try keywords(second), ["new"])
        SearchHistoryService.addEntry(keyword: "old", platformID: nil, context: second.mainContext)
        await two.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertTrue(try keywords(first).contains("old"))
    }

    func testBulkPlaybackRejectsObsoletePlanAndPersistsIndependentEpisodes() async throws {
        let folder = root.appendingPathComponent("bulk")
        let history = WebVideoHistory(directory: folder)
        let page = URL(string: "https://example.org/watch")!
        let date = Date()
        let identifier = UUID()
        var updates = [String: CloudDataJournal.Record]()
        for index in 0..<256 {
            let item = WebVideoHistoryEntry(id: identifier, title: "Show", originalPage: page, episodePage: nil,
                episodeTitle: "Episode \(index)", mediaURL: page.appendingPathComponent("\(index).mp4"),
                referrer: nil, audioURL: nil, delivery: WebMediaResource.Delivery.direct.rawValue,
                elapsed: 12, duration: 100, lastPlayed: date)
            updates[item.cloudKey] = .init(date: date, origin: a, value: .playback(item))
        }
        try await history.applyCloudRecords(updates) { false }
        XCTAssertTrue(history.records.isEmpty)
        var slices = 0
        let start = ProcessInfo.processInfo.systemUptime
        try await history.applyCloudRecords(updates) { slices += 1; return true }
        print("CloudPlaybackBench count=\(updates.count) slices=\(slices) elapsed=\(ProcessInfo.processInfo.systemUptime - start)")
        XCTAssertEqual(history.records.count, 256)
        XCTAssertEqual(WebVideoHistory(directory: folder).records, history.records)
        var removed = [String: CloudDataJournal.Record]()
        for key in updates.keys { removed[key] = .init(date: date, origin: b, value: nil) }
        try await history.applyCloudRecords(removed) { true }
        XCTAssertTrue(WebVideoHistory(directory: folder).records.isEmpty)
    }

    func testPortableKeysKeepTheirCanonicalSpelling() {
        XCTAssertEqual(CloudIdentity.hash("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testPlaybackWaitsForMetadataOnlyPeerBeforeMerging() async throws {
        let folder = root.appendingPathComponent("cloud")
        let disk = CloudDataDisk(provider: { (folder, "same") })
        let peerURL = folder.appendingPathComponent(b + CloudDataKind.playback.suffix)
        let video = WebVideoHistory(directory: root.appendingPathComponent("sender"))
        let url = URL(string: "https://test.example/video.mp4")!
        let resource = WebMediaResource(kind: .video, url: url, title: "video", posterURL: nil, delivery: .direct)
        XCTAssertNotNil(video.record(resource: resource, page: url, episode: nil, elapsed: 15, duration: 90))
        let reader = try await disk.makeLocal(kind: .playback, writer: a, entries: [], photoFiles: [:], movies: video.records)
        XCTAssertEqual(reader.records.count, 1)
        do {
            _ = try await disk.plan(reader, account: "same", metadata: [peerURL], removals: [:])
            XCTFail("A missing peer must block publication until the next scan")
        } catch CloudDataError.incomplete { }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])

        let placeholder = folder.appendingPathComponent("." + peerURL.lastPathComponent + ".icloud")
        try Data().write(to: placeholder)
        do {
            _ = try await disk.plan(reader, account: "same", metadata: [], removals: [:])
            XCTFail("A placeholder must also block publication")
        } catch CloudDataError.incomplete { }
        try FileManager.default.removeItem(at: placeholder)
        XCTAssertNotNil(video.record(resource: resource, page: url, episode: nil, elapsed: 31, duration: 90))
        let writer = try await disk.makeLocal(kind: .playback, writer: b, entries: [], photoFiles: [:], movies: video.records)
        let upload = try await disk.plan(writer, account: "same", metadata: [], removals: [:])
        try await disk.commit(upload)
        let result = try await disk.plan(reader, account: "same", metadata: [peerURL], removals: [:])
        XCTAssertEqual(result.changes.count, 1)
        guard case .playback(let item) = result.changes.values.first?.value else { return XCTFail("Missing peer progress") }
        XCTAssertEqual(item.elapsed, 31)
    }

    func testPlaybackAwaitsUploadAndExplainsFailuresWithoutLeakingPaths() async throws {
        let folder = root.appendingPathComponent("cloud")
        let db = try LibraryStore(inMemory: true)
        let video = WebVideoHistory(directory: root.appendingPathComponent("sender"))
        let url = URL(string: "https://test.example/secret.mp4")!
        let resource = WebMediaResource(kind: .video, url: url, title: "video", posterURL: nil, delivery: .direct)
        XCTAssertNotNil(video.record(resource: resource, page: url, episode: nil, elapsed: 15, duration: 90))
        let quota = CocoaError.ubiquitousFileNotUploadedDueToQuota.rawValue
        let service = CloudDataSync(defaults: defaults(), locationProvider: { (folder, "same") }, uploadStatus: { file in
            let directory = file.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("full").path) {
                throw NSError(domain: NSCocoaErrorDomain, code: quota,
                              userInfo: [NSLocalizedDescriptionKey: url.absoluteString, NSFilePathErrorKey: file.path])
            }
            return FileManager.default.fileExists(atPath: directory.appendingPathComponent("uploaded").path)
        }, video: video)
        service.attach(db.container)
        service.setEnabled(true, for: .playback)
        await service.synchronizeNow()
        XCTAssertEqual(service.phases[.playback], .uploading)
        XCTAssertNil(service.lastCompleted)
        XCTAssertFalse(service.issues.contains(.playback))
        let full = folder.appendingPathComponent("full")
        try Data().write(to: full)
        await service.synchronizeNow()
        XCTAssertEqual(service.phases[.playback], .failed)
        XCTAssertEqual(service.playbackFailure, .system(NSCocoaErrorDomain, quota))
        let message = try XCTUnwrap(service.playbackFailure?.message)
        XCTAssertFalse(message.contains("secret"))
        XCTAssertFalse(message.contains(folder.path))
        try FileManager.default.removeItem(at: full)
        try Data().write(to: folder.appendingPathComponent("uploaded"))
        await service.synchronizeNow()
        XCTAssertEqual(service.phases[.playback], .complete)
        XCTAssertNil(service.playbackFailure)
        XCTAssertFalse(service.issues.contains(.playback))

        let badPeer = folder.appendingPathComponent(b + CloudDataKind.playback.suffix)
        let bytes = Data([1, 2, 3])
        try bytes.write(to: badPeer)
        let before = video.records
        await service.synchronizeNow()
        XCTAssertEqual(service.phases[.playback], .failed)
        XCTAssertEqual(service.playbackFailure, .invalid)
        XCTAssertEqual(video.records, before)
        XCTAssertEqual(try Data(contentsOf: badPeer), bytes)
        service.setEnabled(false, for: .playback)
        XCTAssertNil(service.playbackFailure)
    }

    func testPlaybackArchiveRoundTripsThroughTwoIsolatedStores() async throws {
        guard let path = ProcessInfo.processInfo.environment["SOULO_QA_PLAYBACK_DIRECTORY"] else {
            throw XCTSkip("Requires a local playback history fixture")
        }
        // Keep the input read-only. Neither replica uses the device's iCloud container.
        let source = URL(fileURLWithPath: path, isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
        XCTAssertFalse(files.isEmpty)
        let first = root.appendingPathComponent("sender")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        for file in files { try FileManager.default.copyItem(at: file, to: first.appendingPathComponent(file.lastPathComponent)) }
        let second = root.appendingPathComponent("receiver")
        let va = WebVideoHistory(directory: first), vb = WebVideoHistory(directory: second)
        XCTAssertEqual(va.records.count, files.count)
        let expected = Set(va.records.values.compactMap { $0.portableCopy?.cloudKey })
        XCTAssertFalse(expected.isEmpty)
        let aDB = try LibraryStore(inMemory: true), bDB = try LibraryStore(inMemory: true)
        let one = make(aDB, defaults(), video: va), two = make(bDB, defaults(), video: vb)
        one.setEnabled(true, for: .playback)
        two.setEnabled(true, for: .playback)
        for replica in [one, two, one, two] {
            await replica.synchronizeNow()
            XCTAssertEqual(replica.phases[.playback], .complete)
            XCTAssertFalse(replica.issues.contains(.playback))
        }
        let restored = WebVideoHistory(directory: second)
        XCTAssertTrue(Set(restored.records.values.map(\.cloudKey)) == expected)
        XCTAssertEqual(restored.records.count, expected.count)
        XCTAssertEqual(va.records.count, files.count)
    }

    func testPlaybackUsesLatestEvenAfterSeekBackAndKeepsLocalURL() async throws {
        let aDB = try LibraryStore(inMemory: true), bDB = try LibraryStore(inMemory: true)
        let va = WebVideoHistory(directory: root.appendingPathComponent("a"))
        let vb = WebVideoHistory(directory: root.appendingPathComponent("b"))
        let one = make(aDB, defaults(), video: va), two = make(bDB, defaults(), video: vb)
        let original = URL(string: "https://test.example/watch?episode=3")!
        let now = Date()
        for (video, time, offset, signature) in [(va, now.addingTimeInterval(-15), 81.0, "devicea"), (vb, now, 14.0, "deviceb")] {
            let url = URL(string: "https://test.example/v.m3u8?token=\(signature)&episode=3")!
            let resource = WebMediaResource(kind: .video, url: url, title: "title", posterURL: nil, delivery: .hls)
            XCTAssertNotNil(video.record(resource: resource, page: original, episode: nil, elapsed: offset, duration: 120, now: time))
        }
        one.setEnabled(true, for: .playback)
        two.setEnabled(true, for: .playback)
        await one.synchronizeNow()
        await two.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertTrue(one.issues.isEmpty && two.issues.isEmpty)
        XCTAssertEqual(va.records.count, 1)
        XCTAssertEqual(va.records.values.first?.elapsed, 14)
        XCTAssertTrue(va.records.values.first?.mediaURL.absoluteString.contains("devicea") == true)
        for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("cloud"), includingPropertiesForKeys: nil) {
            let data = try Data(contentsOf: file)
            XCTAssertNil(data.range(of: Data("devicea".utf8)))
            XCTAssertNil(data.range(of: Data("deviceb".utf8)))
        }
        try vb.clearAll()
        await two.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertTrue(va.records.isEmpty)
    }

    func testPreferencesMergePerKeyAndDefaultDoesNotReplacePreviousDevice() async throws {
        let da = defaults(), db = defaults()
        da.set(23.0, forKey: "reader.fontSize")
        db.set("dark", forKey: "reader.theme")
        db.set(true, forKey: "is_incognito")
        let one = make(try LibraryStore(inMemory: true), da)
        let two = make(try LibraryStore(inMemory: true), db)
        one.setEnabled(true, for: .preferences)
        two.setEnabled(true, for: .preferences)
        await one.synchronizeNow()
        await two.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertEqual(da.string(forKey: "reader.theme"), "dark")
        XCTAssertEqual(db.double(forKey: "reader.fontSize"), 23)
        XCTAssertNil(da.object(forKey: "is_incognito"))
        db.set(18.0, forKey: "reader.fontSize")
        await two.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertEqual(da.double(forKey: "reader.fontSize"), 18)
    }

    func testSignedOutAccountAndCorruptPeerDoNotChangeLocalData() async throws {
        let store = try LibraryStore(inMemory: true)
        let d = defaults()
        let first = make(store, d)
        first.setEnabled(true, for: .searches)
        SearchHistoryService.addEntry(keyword: "keep", platformID: nil, context: store.mainContext)
        await first.synchronizeNow()
        let directory = root.appendingPathComponent("cloud")
        let existing = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let original = try Data(contentsOf: existing)
        try Data([0, 1]).write(to: directory.appendingPathComponent(b + ".searches.soulodata"))
        SearchHistoryService.addEntry(keyword: "local", platformID: nil, context: store.mainContext)
        await first.synchronizeNow()
        XCTAssertEqual(try keywords(store), ["keep", "local"])
        XCTAssertTrue(first.issues.contains(.searches))
        XCTAssertEqual(try Data(contentsOf: existing), original)
        let changed = make(store, d, account: "different")
        await changed.synchronizeNow()
        XCTAssertTrue(changed.accountChanged)
        XCTAssertFalse(d.bool(forKey: CloudDataKind.searches.key))
    }

    func testRejectsInvalidLastItemAndStaleWriterDuringCommit() async throws {
        let now = Date()
        let entry = try XCTUnwrap(CloudHistory(keyword: "A", platform: nil, address: nil, videoTools: false, timestamp: now))
        let disk = CloudDataDisk(provider: { [root] in (root, "x") })
        let base = CloudDataJournal(kind: .searches, writer: a)
        var local = base
        local.accept(.init(date: now, origin: a, value: .history(entry)), for: entry.key)
        var broken = local
        broken.records[b] = .init(date: now, origin: a, value: .preference("is_incognito", .toggle(true)))
        XCTAssertThrowsError(try CloudDataJournal.reconcile(local: base, peers: [local, broken], removals: [:], now: now))
        let pending = try await disk.plan(local, account: "x", metadata: [], removals: [:])
        try await disk.commit(pending)
        do { try await disk.commit(pending); XCTFail("Stale write") }
        catch CloudDataError.conflict {}
        let merged = try CloudDataJournal.reconcile(local: base, peers: [local], removals: [:], now: now)
        XCTAssertEqual(merged.records.count, 1)
    }

    func testVisitsRetentionAndCredentials() throws {
        let now = Date()
        let stamp = now.addingTimeInterval(-4 * 86400)
        let old = try XCTUnwrap(CloudHistory(keyword: "old", platform: nil, address: "https://example.com/", videoTools: false, timestamp: stamp))
        var journal = CloudDataJournal(kind: .visits, writer: a)
        journal.accept(.init(date: stamp, origin: a, value: .history(old)), for: old.key)
        XCTAssertTrue(try CloudDataJournal.reconcile(local: journal, peers: [], removals: [:], now: now).records.isEmpty)
        XCTAssertNil(CloudIdentity.portable(URL(string: "https://name:pw@example.com/")))
        XCTAssertNil(CloudIdentity.portable(URL(string: "file:///tmp/secret")))
        XCTAssertEqual(CloudIdentity.portable(URL(string: "https://test.example/?v=3&access_token=x&session=abc#secret"))?.absoluteString, "https://test.example/?v=3")
    }
}

extension CloudDataSyncTests {
    func testDarkLightPhotoTransferAndNoSilentReplacement() async throws {
        func png(_ color: UIColor) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: 12, height: 14)).pngData { _ in
                color.setFill()
                UIRectFill(CGRect(x: 0, y: 0, width: 12, height: 14))
            }
        }
        let first = WallpaperManager(photoDirectory: root.appendingPathComponent("one"))
        let second = WallpaperManager(photoDirectory: root.appendingPathComponent("two"))
        let light = png(.white), dark = png(.black), own = png(.blue)
        try await first.saveCustomPhoto(light, for: .light)
        try await first.saveCustomPhoto(dark, for: .dark)
        try await second.saveCustomPhoto(own, for: .dark)
        let one = make(try LibraryStore(inMemory: true), defaults(), wallpaper: first)
        let two = make(try LibraryStore(inMemory: true), defaults(), wallpaper: second)
        one.setEnabled(true, for: .wallpapers)
        two.setEnabled(true, for: .wallpapers)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try Data(contentsOf: second.customPhotoFile(for: .light)), light)
        XCTAssertEqual(try Data(contentsOf: second.customPhotoFile(for: .dark)), own)
        XCTAssertEqual(two.photos.map(\.data), [dark])
        XCTAssertTrue(two.issues.isEmpty)
        await one.synchronizeNow()
        XCTAssertEqual(try Data(contentsOf: first.customPhotoFile(for: .dark)), dark)
        XCTAssertEqual(one.photos.map(\.data), [own])
        let replacement = png(.orange)
        try await first.saveCustomPhoto(replacement, for: .light)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try Data(contentsOf: second.customPhotoFile(for: .light)), replacement)
        XCTAssertEqual(try Data(contentsOf: second.customPhotoFile(for: .dark)), own)
        let back = png(.green)
        try await second.saveCustomPhoto(back, for: .light)
        await two.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertEqual(try Data(contentsOf: first.customPhotoFile(for: .light)), back)
        XCTAssertEqual(one.photos.map(\.data), [own])
        two.setEnabled(false, for: .wallpapers)
        XCTAssertTrue(two.photos.isEmpty)
    }

    func testArchiveSharingRequiresFreshSeparateOptIn() throws {
        let d = defaults()
        d.set(true, forKey: CloudDataKind.packages.key)
        let sync = make(try LibraryStore(inMemory: true), d)
        XCTAssertTrue(sync.enabled.isEmpty)
        sync.setEnabled(true, for: .packages)
        XCTAssertTrue(sync.enabled.isEmpty)
        sync.setEnabled(true, for: .extensions)
        XCTAssertEqual(sync.enabled, [.extensions])
        sync.setEnabled(true, for: .packages)
        XCTAssertEqual(sync.enabled, [.extensions, .packages])
        sync.setEnabled(false, for: .extensions)
        XCTAssertTrue(sync.enabled.isEmpty)
        XCTAssertFalse(d.bool(forKey: CloudDataKind.packages.key))
        sync.setEnabled(true, for: .extensions)
        XCTAssertEqual(sync.enabled, [.extensions])
    }

    func testScriptAutomaticallyInstalledOnceAndLinkedPreferencesFollow() async throws {
        let first = BrowserExtensionService(extensionRoot: root.appendingPathComponent("first"), updateDefaults: defaults())
        let second = BrowserExtensionService(extensionRoot: root.appendingPathComponent("second"), updateDefaults: defaults())
        let source = "// ==UserScript==\n// @name Example\n// @match https://example.org/*\n// ==/UserScript==\nvoid 1"
        let item = try first.saveUserScript(id: nil, fallbackName: "Example", source: source,
                                           explicitPatterns: ["https://example.org/safe/*"], injectionTime: .documentStart)
        first.setUserScriptEnabled(item.id, enabled: false)
        let one = make(try LibraryStore(inMemory: true), defaults(), extensions: first)
        let two = make(try LibraryStore(inMemory: true), defaults(), extensions: second)
        one.setEnabled(true, for: .extensions)
        two.setEnabled(true, for: .extensions)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertTrue(two.extensions.isEmpty)
        XCTAssertTrue(two.issues.isEmpty)
        let imported = try XCTUnwrap(second.userScripts.first { $0.source == source })
        XCTAssertFalse(imported.isEnabled)
        XCTAssertEqual(imported.matchPatterns, ["https://example.org/safe/*"])
        XCTAssertEqual(imported.injectionTime, .documentStart)
        XCTAssertEqual(imported.cloudInstallation, item.id)
        XCTAssertTrue(two.extensionRows.contains { $0.id == imported.id && $0.received })
        first.setUserScriptEnabled(item.id, enabled: true)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(second.userScript(id: imported.id)?.isEnabled, true)
        XCTAssertEqual(second.userScripts.filter { $0.source == source }.count, 1)
        second.deleteUserScript(imported.id)
        await two.synchronizeNow()
        XCTAssertFalse(second.userScripts.contains { $0.source == source })
        await one.synchronizeNow()
        XCTAssertNil(first.userScript(id: item.id))
        let reinstalled = try first.saveUserScript(id: nil, fallbackName: "Example", source: source,
                                                   explicitPatterns: ["https://example.org/safe/*"], injectionTime: .documentStart)
        XCTAssertNotEqual(reinstalled.id, item.id)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(second.userScripts.first { $0.source == source }?.cloudInstallation, reinstalled.id)
        first.deleteUserScript(reinstalled.id)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertFalse(second.userScripts.contains { $0.source == source })
        XCTAssertTrue(one.issues.isEmpty && two.issues.isEmpty)
    }

    func testConflictingScriptsAreProposalsWithNoStorageOrAutomaticExecution() async throws {
        let first = BrowserExtensionService(extensionRoot: root.appendingPathComponent("ext1"), updateDefaults: defaults())
        let second = BrowserExtensionService(extensionRoot: root.appendingPathComponent("ext2"), updateDefaults: defaults())
        let source = "// ==UserScript==\n// @name Example\n// @namespace sample\n// @match https://example.com/*\n// ==/UserScript==\nvoid 1"
        let existing = try second.saveUserScript(id: nil, fallbackName: "Example", source: source + "0", explicitPatterns: nil, injectionTime: nil)
        _ = try first.saveUserScript(id: nil, fallbackName: "Example", source: source, explicitPatterns: ["https://example.com/safe/*"], injectionTime: .documentStart)
        let one = make(try LibraryStore(inMemory: true), defaults(), extensions: first)
        let two = make(try LibraryStore(inMemory: true), defaults(), extensions: second)
        one.setEnabled(true, for: .extensions)
        two.setEnabled(true, for: .extensions)
        await one.synchronizeNow()
        await two.synchronizeNow()
        let proposed = try XCTUnwrap(two.extensions.first)
        XCTAssertEqual(proposed.script, source)
        XCTAssertEqual(proposed.injection, .documentStart)
        XCTAssertEqual(proposed.patterns, ["https://example.com/safe/*"])
        XCTAssertFalse(second.userScripts.contains { $0.source == source })
        let copy = try await second.saveUserScriptResolvingRequirements(id: nil, fallbackName: proposed.name, source: source,
            explicitPatterns: proposed.patterns, injectionTime: proposed.injection, saveDisabledCopy: true)
        XCTAssertFalse(copy.isEnabled)
        XCTAssertNotEqual(existing.id, copy.id)
        XCTAssertEqual(second.userScript(id: existing.id), existing)
        XCTAssertTrue(copy.storedValues?.isEmpty == true)
        await two.synchronizeNow()
        XCTAssertTrue(two.extensions.isEmpty)
    }

    func testStoreAllowListAndMaliciousPhotos() throws {
        let id = "abcdefghijklmnopabcdefghijklmnop"
        for raw in ["https://chromewebstore.google.com/detail/" + id,
                    "https://microsoftedge.microsoft.com/addons/detail/" + id,
                    "https://addons.mozilla.org/firefox/addon/example/"] {
            XCTAssertTrue(CloudExtension(name: "Example", version: nil, storePage: URL(string: raw), script: nil).valid)
        }
        for raw in ["https://invalid.example/ext.zip", "https://chromewebstore.google.com/detail/" + id + "?token=private", "file:///tmp/a"] {
            XCTAssertFalse(CloudExtension(name: "Example", version: nil, storePage: URL(string: raw), script: nil).valid)
        }
        XCTAssertFalse(CloudValue.photo(.init(appearance: "dark", data: Data("not a photo".utf8))).valid(for: .wallpapers))
        XCTAssertFalse(CloudValue.favorite(.init(id: "../secret", url: "https://example.org", previewURL: "https://example.org", source: "bing", isFavorite: true)).valid(for: .wallpapers))
    }

    func testClearOnExitBlocksVisitImportButNotSearches() async throws {
        let da = defaults(), db = defaults()
        db.set(true, forKey: BrowsingHistoryExitPolicy.preferenceKey)
        let source = try LibraryStore(inMemory: true), destination = try LibraryStore(inMemory: true)
        let one = make(source, da), two = make(destination, db)
        let ctx = source.mainContext
        ctx.insert(SearchHistoryRecord(keyword: "visit", visitedURLString: "https://example.org/visit"))
        ctx.insert(SearchHistoryRecord(keyword: "query"))
        try ctx.save()
        for item in [one, two] {
            item.setEnabled(true, for: .searches)
            item.setEnabled(true, for: .visits)
            await item.synchronizeNow()
        }
        XCTAssertEqual(try keywords(destination), ["query"])
        db.set(false, forKey: BrowsingHistoryExitPolicy.preferenceKey)
        two.setEnabled(true, for: .visits)
        await two.synchronizeNow()
        XCTAssertEqual(try keywords(destination), ["query", "visit"])
    }
}

extension CloudDataSyncTests {
    func testDeletionSurvivesOfflineRestartAndRepeatedDelivery() async throws {
        let da = defaults(), db = defaults()
        let first = try LibraryStore(inMemory: true)
        let second = try LibraryStore(inMemory: true)
        var one: CloudDataSync? = make(first, da)
        let two = make(second, db)
        SearchHistoryService.addEntry(keyword: "removed", platformID: nil, context: first.mainContext)
        one?.setEnabled(true, for: .searches)
        two.setEnabled(true, for: .searches)
        await one?.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try keywords(second), ["removed"])
        one = nil
        var offline: CloudDataSync? = CloudDataSync(defaults: da, locationProvider: { nil })
        offline?.attach(first.container)
        try SearchHistoryService.clearAll(in: first.mainContext)
        await offline?.synchronizeNow()
        XCTAssertTrue(offline?.issues.contains(.searches) == true)
        XCTAssertEqual(try keywords(first), [])
        offline = nil
        let restored = make(first, da)
        await restored.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try keywords(second), [])
        let cloud = root.appendingPathComponent("cloud")
        let files = try FileManager.default.contentsOfDirectory(at: cloud, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 2)
        let before = try files.map { try Data(contentsOf: $0) }
        await restored.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, before)
    }

    func testDisabledCategoryAndMalformedPeerAreIsolated() async throws {
        let da = defaults(), db = defaults()
        let first = try LibraryStore(inMemory: true), second = try LibraryStore(inMemory: true)
        let one = make(first, da), two = make(second, db)
        one.setEnabled(true, for: .searches)
        two.setEnabled(true, for: .searches)
        SearchHistoryService.addEntry(keyword: "search", platformID: nil, context: first.mainContext)
        first.mainContext.insert(SearchHistoryRecord(keyword: "web", visitedURLString: "https://example.org/1"))
        try first.mainContext.save()
        await one.synchronizeNow()
        let directory = root.appendingPathComponent("cloud")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(files[0].lastPathComponent.hasSuffix(".searches.soulodata"))
        try Data([0,1,2]).write(to: directory.appendingPathComponent(a + CloudDataKind.visits.suffix))
        two.setEnabled(true, for: .visits)
        await two.synchronizeNow()
        XCTAssertEqual(two.issues, [.visits])
        XCTAssertEqual(try keywords(second), ["search"])
    }

    func testLateOldSnapshotCannotReplaceNewerPlayOrExplicitDeletion() throws {
        let date = Date()
        let old = try XCTUnwrap(CloudHistory(keyword: "keyword", platform: nil, address: nil, videoTools: false, timestamp: date))
        var fresh = old
        fresh.timestamp = date.addingTimeInterval(10)
        var peer = CloudDataJournal(kind: .searches, writer: b)
        peer.accept(.init(date: date, origin: b, value: .history(old)), for: old.key)
        let deleted = try CloudDataJournal.reconcile(local: .init(kind: .searches, writer: a), peers: [peer],
            removals: [old.key: date.addingTimeInterval(5)], now: date)
        XCTAssertNil(deleted.records[old.key]?.value)
        let replayed = try CloudDataJournal.reconcile(local: deleted, peers: [peer,peer], removals: [:], now: date)
        XCTAssertEqual(deleted, replayed)
        peer.accept(.init(date: fresh.timestamp, origin: b, value: .history(fresh)), for: fresh.key)
        XCTAssertEqual(try CloudDataJournal.reconcile(local: deleted, peers: [peer], removals: [:], now: date).records[fresh.key]?.value, .history(fresh))
    }
}

extension CloudDataSyncTests {
    private func tabWindow() -> TabManager {
        let storage = "soulo_saved_tabs.tests." + UUID().uuidString
        let original = UserDefaults.standard.object(forKey: "is_incognito")
        UserDefaults.standard.set(false, forKey: "is_incognito")
        addTeardownBlock {
            UserDefaults.standard.set(original, forKey: "is_incognito")
            UserDefaults.standard.removeObject(forKey: storage)
        }
        return TabManager(storageKey: storage)
    }

    func testTabCloseBothWaysDefersActiveDownloadAndPinAndAllowsReopening() async throws {
        let a = tabWindow(), b = tabWindow()
        let one = make(try LibraryStore(inMemory: true), defaults())
        let two = make(try LibraryStore(inMemory: true), defaults())
        one.register(a)
        two.register(b)
        for sync in [one, two] { sync.setEnabled(true, for: .tabs) }
        let original = try XCTUnwrap(a.activeTab)
        original.webViewModel.currentURL = URL(string: "https://tab.example/active")
        let links = (0..<4).map { URL(string: "https://tab.example/\($0)")! }
        let pages = links.map { a.createTab(url: $0, switchTo: false) }
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(b.tabs.count, 6)
        let active = try XCTUnwrap(b.tabs.first { $0.importedAddress == original.webViewModel.currentURL })
        let copies = try links.map { link in try XCTUnwrap(b.tabs.first { $0.importedAddress == link }) }
        b.togglePin(for: copies[0].id)
        copies[1].webViewModel.activeDownloadCount = 1
        copies[2].webViewModel.hasBottomVideoControls = true
        a.closeTabs(ids: Set(pages.map(\.id)))
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(b.tabs.count, 5)
        XCTAssertFalse(b.tabs.contains { $0.id == copies[3].id })
        b.togglePin(for: copies[0].id)
        copies[1].webViewModel.activeDownloadCount = 0
        copies[2].webViewModel.hasBottomVideoControls = false
        await two.synchronizeNow()
        XCTAssertEqual(b.tabs.count, 2)
        b.switchToTab(id: active.id)
        b.closeTab(id: active.id)
        await two.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertEqual(a.activeTab?.id, original.id)
        let replacement = a.createTab()
        await one.synchronizeNow()
        XCTAssertEqual(a.tabs.map(\.id), [replacement.id])
        _ = a.createTab(url: links[3], switchTo: false)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(b.tabs.compactMap(\.importedAddress), [links[3]])
        XCTAssertTrue(one.issues.isEmpty && two.issues.isEmpty)
    }

    func testOfflineCloseSurvivesRestartAndDoesNotAffectDifferentPageOrLocalDuplicate() async throws {
        let a = tabWindow(), b = tabWindow()
        let db = try LibraryStore(inMemory: true)
        let prefs = defaults()
        let one = make(try LibraryStore(inMemory: true), defaults())
        var two: CloudDataSync? = make(db, prefs)
        one.register(a)
        two?.register(b)
        one.setEnabled(true, for: .tabs)
        two?.setEnabled(true, for: .tabs)
        let url = URL(string: "https://tab.example/one")!
        let same = URL(string: "https://tab.example/independent")!
        let changed = URL(string: "https://tab.example/new")!
        let old = a.createTab(url: url, switchTo: false)
        let next = a.createTab(url: URL(string: "https://tab.example/two")!, switchTo: false)
        _ = a.createTab(url: same, switchTo: false)
        let local = b.createTab(url: same, switchTo: false)
        await one.synchronizeNow()
        await two?.synchronizeNow()
        XCTAssertEqual(b.tabs.count, 4)
        two = nil
        var offline: CloudDataSync? = CloudDataSync(defaults: prefs, locationProvider: { nil })
        offline?.attach(db.container)
        offline?.register(b)
        b.closeTabs(ids: Set(b.tabs.filter { $0.importedAddress != nil }.map(\.id)))
        await offline?.synchronizeNow()
        XCTAssertEqual(offline?.issues, [.tabs])
        offline = nil
        old.webViewModel.currentURL = changed
        await one.synchronizeNow()
        let restored = make(db, prefs)
        restored.register(b)
        await restored.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertTrue(a.tabs.contains { $0.id == old.id })
        XCTAssertFalse(a.tabs.contains { $0.id == next.id })
        a.closeOtherTabs()
        await one.synchronizeNow()
        await restored.synchronizeNow()
        XCTAssertTrue(b.tabs.contains { $0.id == local.id })
        XCTAssertTrue(b.tabs.compactMap(\.importedAddress).isEmpty)
    }

    func testScriptedWindowCloseAndEmptySnapshotAreNotDeletionEvents() async throws {
        let a = tabWindow(), b = tabWindow()
        let one = make(try LibraryStore(inMemory: true), defaults())
        let two = make(try LibraryStore(inMemory: true), defaults())
        one.register(a)
        two.register(b)
        for service in [one, two] { service.setEnabled(true, for: .tabs) }
        let page = a.createTab(url: URL(string: "https://tab.example/page")!, switchTo: false)
        await one.synchronizeNow()
        await two.synchronizeNow()
        a.closeTab(id: page.id, userInitiated: false)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(b.tabs.count, 2)
        let received = try XCTUnwrap(b.tabs.last)
        b.closeAllTabs(userInitiated: false)
        XCTAssertEqual(b.tabs.count, 1)
        XCTAssertNotEqual(b.tabs.first?.id, received.id)
    }

    func testExplicitWallpaperRemovalBothWaysRespectsAppearanceAndLaterReplacement() async throws {
        func image(_ color: UIColor) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: 9, height: 9)).pngData { ctx in
                color.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 9, height: 9))
            }
        }
        let a = WallpaperManager(photoDirectory: root.appendingPathComponent("a"))
        let b = WallpaperManager(photoDirectory: root.appendingPathComponent("b"))
        let one = make(try LibraryStore(inMemory: true), defaults(), wallpaper: a)
        let two = make(try LibraryStore(inMemory: true), defaults(), wallpaper: b)
        for sync in [one, two] { sync.setEnabled(true, for: .wallpapers) }
        let light = image(.red), dark = image(.black), fresh = image(.green)
        try await a.saveCustomPhoto(light, for: .light)
        try await a.saveCustomPhoto(dark, for: .dark)
        await one.synchronizeNow()
        await two.synchronizeNow()
        await two.synchronizeNow()
        try b.removeCustomPhoto(for: .light)
        await two.synchronizeNow()
        await one.synchronizeNow()
        await two.synchronizeNow()
        for manager in [a, b] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: manager.customPhotoFile(for: .light).path))
            XCTAssertEqual(try Data(contentsOf: manager.customPhotoFile(for: .dark)), dark)
        }
        try await a.saveCustomPhoto(fresh, for: .light)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try Data(contentsOf: b.customPhotoFile(for: .light)), fresh)
        try a.removeCustomPhoto(for: .light)
        try a.removeCustomPhoto(for: .dark)
        try await b.saveCustomPhoto(light, for: .dark)
        await one.synchronizeNow()
        await two.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.customPhotoFile(for: .light).path))
        XCTAssertEqual(try Data(contentsOf: b.customPhotoFile(for: .dark)), light)
        XCTAssertEqual(try Data(contentsOf: a.customPhotoFile(for: .dark)), light)
        XCTAssertTrue(one.issues.isEmpty && two.issues.isEmpty)
    }

    func testLegacySharedWallpaperOnlyRemovesRequestedAppearance() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let legacy = root.appendingPathComponent("custom_wallpaper.jpg")
        let data = Data([1, 2, 3])
        try data.write(to: legacy)
        let manager = WallpaperManager(photoDirectory: root)
        XCTAssertThrowsError(try manager.removeCustomPhoto(for: .light, matching: .distantPast))
        XCTAssertEqual(try Data(contentsOf: legacy), data)
        try manager.removeCustomPhoto(for: .light)
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.customPhotoFile(for: .light).path))
        XCTAssertEqual(try Data(contentsOf: manager.customPhotoFile(for: .dark)), data)
    }

    func testInvalidInventoryDeletionIsRejectedAndOlderDocumentsAreCompatible() throws {
        var journal = CloudDataJournal(kind: .tabs, writer: a)
        let data = try PropertyListEncoder().encode(journal)
        let decoded = try PropertyListDecoder().decode(CloudDataJournal.self, from: data)
        XCTAssertNil(decoded.inventoryDeletions)
        journal.inventoryDeletions = ["bad-key": Date()]
        XCTAssertThrowsError(try journal.validate(now: Date()))
        journal.inventoryDeletions = [b: Date().addingTimeInterval(3600)]
        XCTAssertThrowsError(try journal.validate(now: Date()))
        var history = CloudDataJournal(kind: .visits, writer: a)
        history.inventoryDeletions = [b: Date()]
        XCTAssertThrowsError(try history.validate(now: Date()))
    }
}

extension CloudDataSyncTests {
    func testThirdDeviceStaleScriptCannotReinstallOrDeleteIndependentScript() async throws {
        let services = ["origin", "linked", "stale", "independent", "fresh"].map {
            BrowserExtensionService(extensionRoot: root.appendingPathComponent($0), updateDefaults: defaults())
        }
        let peers = try services.map { make(try LibraryStore(inMemory: true), defaults(), extensions: $0) }
        let source = "// ==UserScript==\n// @name Shared\n// @match https://example.org/*\n// ==/UserScript==\nvoid 1"
        let first = try services[0].saveUserScript(id: nil, fallbackName: "Shared", source: source, explicitPatterns: nil, injectionTime: nil)
        for peer in peers { peer.setEnabled(true, for: .extensions) }
        await peers[0].synchronizeNow()
        await peers[1].synchronizeNow()
        await peers[2].synchronizeNow()
        await peers[2].synchronizeNow()
        let linked = try XCTUnwrap(services[1].userScripts.first { $0.cloudInstallation == first.id })
        services[1].deleteUserScript(linked.id)
        await peers[1].synchronizeNow()
        await peers[4].synchronizeNow()
        XCTAssertFalse(services[4].userScripts.contains { $0.source == source })
        XCTAssertTrue(services[2].userScripts.contains { $0.cloudInstallation == first.id })
        let own = try services[3].saveUserScript(id: nil, fallbackName: "Shared", source: source, explicitPatterns: nil, injectionTime: nil)
        await peers[3].synchronizeNow()
        XCTAssertNotNil(services[3].userScript(id: own.id))
        await peers[2].synchronizeNow()
        XCTAssertFalse(services[2].userScripts.contains { $0.cloudInstallation == first.id })
        XCTAssertTrue(services[2].userScripts.contains { $0.cloudInstallation == own.id })
        XCTAssertTrue(peers.allSatisfy { $0.issues.isEmpty })
    }

    func testCacheCleanupAndDisabledDeletesStayLocal() async throws {
        let db = try LibraryStore(inMemory: true), peer = try LibraryStore(inMemory: true)
        let one = make(db, defaults()), two = make(peer, defaults())
        peer.mainContext.insert(SearchHistoryRecord(keyword: "visit", visitedURLString: "https://example.org/visit"))
        try peer.mainContext.save()
        for service in [one, two] { service.setEnabled(true, for: .visits) }
        await two.synchronizeNow()
        await one.synchronizeNow()
        XCTAssertEqual(try keywords(db), ["visit"])
        SearchHistoryService.clearBrowsingHistory(context: db.mainContext, userInitiated: false)
        XCTAssertEqual(try keywords(db), [])
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try keywords(peer), ["visit"])
        one.setEnabled(false, for: .visits)
        SearchHistoryService.clearBrowsingHistory(context: db.mainContext)
        one.setEnabled(true, for: .visits)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try keywords(peer), ["visit"])
        SearchHistoryService.clearBrowsingHistory(context: db.mainContext)
        await one.synchronizeNow()
        await two.synchronizeNow()
        XCTAssertEqual(try keywords(peer), [])
    }
}
