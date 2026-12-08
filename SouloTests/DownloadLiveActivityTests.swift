import ActivityKit
import UIKit
import XCTest
@testable import Soulo

@available(iOS 16.2, *)
final class DownloadLiveActivityTests: XCTestCase {
    private func item(
        _ status: BrowserDownloadStatus = .inProgress,
        progress: Double = 0,
        receivedBytes: Int64 = 0,
        expectedBytes: Int64 = 0
    ) -> BrowserDownloadItem {
        BrowserDownloadItem(id: UUID(), fileName: "sample.mp4", sourceURLString: "", localPath: "/sample.mp4",
            startedAt: Date(), completedAt: nil, status: status, errorMessage: "",
            progress: progress, receivedBytes: receivedBytes, expectedBytes: expectedBytes)
    }

    func testParallelDownloadsReportKnownFractionsAndKeepUnknownSizesIndeterminate() {
        let file = item(progress: 0.2, expectedBytes: 1_000)
        let stream = item(progress: 0.6)
        let unknown = item()
        let state = DownloadLiveActivityPresentation.running([file, stream], finalizing: [],
            foregroundRequired: [], appIsBackgrounded: false)
        XCTAssertEqual(state?.percent, 40)
        XCTAssertEqual(state?.taskCount, 2)
        XCTAssertNil(DownloadLiveActivityPresentation.running([file, unknown], finalizing: [],
            foregroundRequired: [], appIsBackgrounded: false)?.percent)
        XCTAssertEqual(DownloadLiveActivityPresentation.running([item(progress: 1)], finalizing: [],
            foregroundRequired: [], appIsBackgrounded: false)?.percent, 99)
        XCTAssertEqual(DownloadLiveActivityPresentation.running([file], completedCount: 1, finalizing: [],
            foregroundRequired: [], appIsBackgrounded: false)?.percent, 60)
    }

    func testBackgroundRestrictionAndSavingDoNotMaskOtherDownloads() {
        let page = item(progress: 0.6)
        let file = item(progress: 0.9)
        XCTAssertEqual(DownloadLiveActivityPresentation.running([page], finalizing: [],
            foregroundRequired: [page.id], appIsBackgrounded: true)?.phase, .requiresForeground)
        XCTAssertEqual(DownloadLiveActivityPresentation.running([page, file], finalizing: [],
            foregroundRequired: [page.id], appIsBackgrounded: true)?.phase, .downloading)
        XCTAssertEqual(DownloadLiveActivityPresentation.running([page], finalizing: [],
            foregroundRequired: [page.id], appIsBackgrounded: false)?.phase, .downloading)
        let saving = DownloadLiveActivityPresentation.running([file], finalizing: [file.id],
            foregroundRequired: [], appIsBackgrounded: true)
        XCTAssertEqual(saving?.phase, .saving)
        XCTAssertNil(saving?.percent)
    }

    func testDownloadsWithoutATotalReportReceivedBytesAndDecodeOlderActivities() throws {
        let small = DownloadLiveActivityPresentation.running([item(receivedBytes: 12_000)], finalizing: [],
            foregroundRequired: [], appIsBackgrounded: false)
        XCTAssertNil(small?.percent)
        XCTAssertEqual(small?.receivedBytes, 12_000)

        let mixed = DownloadLiveActivityPresentation.running([item(receivedBytes: 2_400_000), item()],
            finalizing: [], foregroundRequired: [], appIsBackgrounded: true)
        XCTAssertNil(mixed?.percent)
        XCTAssertEqual(mixed?.receivedBytes, 2_097_152)

        let old = Data(#"{"phase":"downloading","taskCount":1,"percent":35}"#.utf8)
        let restored = try JSONDecoder().decode(SouloDownloadActivityAttributes.ContentState.self, from: old)
        XCTAssertEqual(restored.percent, 35)
        XCTAssertNil(restored.receivedBytes)
    }

    func testOnlyFinishedBatchesReportSuccess() {
        let file = item(.finished)
        XCTAssertEqual(DownloadLiveActivityPresentation.result([file])?.percent, 100)
        XCTAssertEqual(DownloadLiveActivityPresentation.result([file, item(.failed)])?.phase, .failed)
        XCTAssertEqual(DownloadLiveActivityPresentation.result([file, item(.paused)])?.phase, .paused)
        XCTAssertEqual(DownloadLiveActivityPresentation.result([file, item(.canceled)])?.phase, .canceled)
        XCTAssertNil(DownloadLiveActivityPresentation.result([file, item()]))
        XCTAssertNil(DownloadLiveActivityPresentation.result([]))
    }

    @MainActor
    func testDownloadRecordUpdatesTheSystemActivityThroughPauseAndResume() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_DOWNLOAD_ACTIVITY_QA"] == "1",
                          "Requires an isolated app host with Live Activities enabled")
        XCTAssertTrue(ActivityAuthorizationInfo().areActivitiesEnabled)
        XCTAssertEqual(UIApplication.shared.applicationState, .active)
        let manager = DownloadManagerService.shared
        XCTAssertFalse(manager.downloads.contains { $0.status == .inProgress })
        DownloadLiveActivityService.shared.startObserving()
        let startedAt = Date()
        let (file, _) = manager.beginDownload(suggestedFilename: "Activity QA.zip", sourceURL: nil, transport: .background)
        defer { manager.delete(file) }
        let first = try await waitForActivity(since: startedAt) { $0.phase == .downloading }
        manager.updateProgress(id: file.id, completed: 450, total: 1_000)
        _ = try await waitForActivity(since: startedAt) { $0.percent == 45 }
        manager.markPaused(id: file.id)
        try await waitUntil { first.content.state.phase == .paused && first.activityState == .ended }
        manager.markResumed(id: file.id)
        let resumed = try await waitForActivity(since: startedAt) { $0.phase == .downloading && $0.percent == 45 }
        XCTAssertNotEqual(resumed.id, first.id)
        manager.markFinished(id: file.id)
        try await waitUntil { resumed.content.state.phase == .finished && resumed.activityState == .ended }
    }

    @MainActor
    func testSystemActivityCompletesOnlyAfterTheDownloadedFileIsSaved() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_DOWNLOAD_ACTIVITY_QA"] == "1",
                          "Requires an isolated app host with Live Activities enabled")
        let payload = Data(repeating: 42, count: 128 * 1024)
        let path = "/activity-test.bin"
        let server = try DownloadPlaybackHTTPFixture(files: [path: payload], heldPaths: [path],
            responseHeaders: [path: ["Content-Type": "application/octet-stream"]])
        let origin = try await server.start()
        defer { server.stop() }

        let manager = DownloadManagerService.shared
        DownloadLiveActivityService.shared.startObserving()
        let startedAt = Date()
        let url = origin.appendingPathComponent("activity-test.bin")
        let (file, destination) = manager.beginDownload(suggestedFilename: "Activity Payload.bin",
            sourceURL: url, transport: .background)
        defer {
            manager.delete(file)
            try? FileManager.default.removeItem(at: destination)
        }
        let transfer = Task { try await BackgroundDownloadService.shared.start(request: URLRequest(url: url), item: file) }
        defer { transfer.cancel() }

        let activity = try await waitForActivity(since: startedAt) { $0.phase == .downloading }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        server.releaseDownloads()
        try await waitUntil { activity.content.state.phase == .finished && activity.activityState == .ended }
        let saved = try await transfer.value
        XCTAssertEqual(try Data(contentsOf: saved), payload)
    }

    @MainActor
    private func waitForActivity(since date: Date, where matches: (DownloadLiveActivityPresentation.State) -> Bool)
        async throws -> Activity<SouloDownloadActivityAttributes> {
        var match: Activity<SouloDownloadActivityAttributes>?
        try await waitUntil {
            match = Activity<SouloDownloadActivityAttributes>.activities.first {
                $0.attributes.startedAt >= date && $0.activityState == .active && matches($0.content.state)
            }
            return match != nil
        }
        return try XCTUnwrap(match)
    }

    @MainActor
    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ matches: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !matches() {
            guard ContinuousClock.now < deadline else {
                XCTFail("The system activity did not publish the expected state", file: file, line: line)
                throw ActivityUpdateTimeout()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private struct ActivityUpdateTimeout: Error {}
}
