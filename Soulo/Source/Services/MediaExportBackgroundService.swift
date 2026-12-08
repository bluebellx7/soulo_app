import AVFoundation
import BackgroundTasks
import Combine
import UIKit

enum MediaExportBackgroundError: LocalizedError {
    case interrupted
    var errorDescription: String? { ToolText.text("video_export_failed") }
}

/// A system-visible task covers user-initiated exports and app-managed HLS work.
/// Network transfers retain their URLSession background sessions.
@MainActor
final class MediaExportBackgroundService {
    static let shared = MediaExportBackgroundService()
    static let identifier = (Bundle.main.bundleIdentifier ?? "com.dkluge.Soulo") + ".media.exports"
    enum Work {
        case exportMP4
        case hlsDownload(UUID)
    }

    @Published private(set) var systemDownloadIDs = Set<UUID>()
    private var registered = false
    private var submitted = false
    private struct Job {
        let work: Work
        let progress: () -> Double
        let cancel: () -> Void
    }
    private var jobs: [UUID: Job] = [:]
    private var interrupted: Set<UUID> = []
    private var systemTask: BGTask?
    private var backgroundAssertion: UIBackgroundTaskIdentifier = .invalid
    private var timer: Timer?
    private var allSucceeded = true
    private var batchUnits: Int64 = 0
    private var completedUnits: Int64 = 0
    var isRunning: Bool { systemTask != nil }
    var hasJobsForStorageCleanup: Bool { !jobs.isEmpty || OfflineVideoExportQueue.shared.hasPendingExports }
    func cancelForStorageCleanup() {
        OfflineVideoExportQueue.shared.cancelAll()
        interrupted.formUnion(jobs.keys)
        Array(jobs.values).forEach { $0.cancel() }
    }
    #if SOULO_ACCEPTANCE
    private(set) var acceptanceRegistration: Bool?
    private(set) var acceptanceSubmissionError: String?
    var acceptanceProgress: Double? {
        guard #available(iOS 26.0, *), let task = systemTask as? BGContinuedProcessingTask else { return nil }
        return task.progress.fractionCompleted
    }
    #endif

    func register() {
        guard !registered else { return }; registered = true
        if #available(iOS 26.0, *) {
            let accepted = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
                Task { @MainActor in Self.shared.accept(task) }
            }
            #if SOULO_ACCEPTANCE
            acceptanceRegistration = accepted
            #else
            _ = accepted
            #endif
        }
    }

    @available(iOS 26.0, *)
    private func accept(_ task: BGTask) {
        submitted = false
        guard let task = task as? BGContinuedProcessingTask, !jobs.isEmpty else {
            task.setTaskCompleted(success: false); return
        }
        systemTask = task
        endBackgroundAssertion()
        task.expirationHandler = { [weak self, weak task] in
            Task { @MainActor in
                guard let self, let task, self.systemTask === task else { return }
                self.interrupted.formUnion(self.jobs.keys)
                self.jobs.values.forEach { $0.cancel() }
                self.systemTask = nil
                self.updateActivityPresentation()
                task.setTaskCompleted(success: false)
            }
        }
        updateActivityPresentation()
        updateProgress()
    }

    private func begin(work: Work, progress: @escaping () -> Double, cancel: @escaping () -> Void) -> UUID {
        register()
        if jobs.isEmpty { allSucceeded = true; batchUnits = 0; completedUnits = 0 }
        let id = UUID(); jobs[id] = Job(work: work, progress: progress, cancel: cancel)
        if systemTask == nil, backgroundAssertion == .invalid, jobs.count == 1 {
            backgroundAssertion = UIApplication.shared.beginBackgroundTask(withName: "Soulo media export") { [weak self] in
                Task { @MainActor in
                    guard let self, self.backgroundAssertion != .invalid else { return }
                    self.interrupted.formUnion(self.jobs.keys)
                    Array(self.jobs.values).forEach { $0.cancel() }
                    self.endBackgroundAssertion()
                }
            }
        }
        batchUnits += 10_000
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                Task { @MainActor in Self.shared.updateProgress() }
            }
        }
        if #available(iOS 26.0, *), UIApplication.shared.applicationState == .active,
           !submitted, systemTask == nil {
            let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier,
                title: activityTitle, subtitle: LanguageManager.shared.localizedString("resource_videos"))
            request.strategy = .queue
            do { try BGTaskScheduler.shared.submit(request); submitted = true }
            catch {
                #if SOULO_ACCEPTANCE
                acceptanceSubmissionError = String(describing: error)
                #endif
                // The finite UIKit assertion remains available until the queue drains.
            }
        }
        updateActivityPresentation()
        updateProgress()
        return id
    }

    private func finish(_ id: UUID, success: Bool) {
        allSucceeded = allSucceeded && success
        jobs.removeValue(forKey: id); interrupted.remove(id)
        completedUnits += 10_000
        guard jobs.isEmpty else {
            updateActivityPresentation()
            updateProgress()
            return
        }
        endBackgroundAssertion()
        timer?.invalidate(); timer = nil
        systemTask?.setTaskCompleted(success: allSucceeded); systemTask = nil
        updateActivityPresentation()
        if #available(iOS 26.0, *), submitted {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        }
        submitted = false
    }

    private func endBackgroundAssertion() {
        guard backgroundAssertion != .invalid else { return }
        let assertion = backgroundAssertion
        backgroundAssertion = .invalid
        UIApplication.shared.endBackgroundTask(assertion)
    }

    private var activityTitle: String {
        let exporting = jobs.values.contains { job in
            if case .exportMP4 = job.work { return true }
            return false
        }
        if exporting {
            return ToolText.text("video_export_mp4")
        }
        return LanguageManager.shared.localizedString("downloads_in_progress")
    }

    private func updateActivityPresentation() {
        guard #available(iOS 26.0, *), let task = systemTask as? BGContinuedProcessingTask else {
            if !systemDownloadIDs.isEmpty { systemDownloadIDs = [] }
            return
        }
        let downloadIDs = Set(jobs.values.compactMap { job -> UUID? in
            if case .hlsDownload(let id) = job.work { return id }
            return nil
        })
        if systemDownloadIDs != downloadIDs { systemDownloadIDs = downloadIDs }
        let title = activityTitle
        if task.title != title {
            task.updateTitle(title, subtitle: LanguageManager.shared.localizedString("resource_videos"))
        }
    }

    private func updateProgress() {
        guard #available(iOS 26.0, *), let task = systemTask as? BGContinuedProcessingTask else { return }
        task.progress.totalUnitCount = batchUnits
        task.progress.completedUnitCount = jobs.values.reduce(completedUnits) {
            let fraction = $1.progress()
            return $0 + Int64((fraction.isFinite ? min(1, max(0, fraction)) : 0) * 10_000)
        }
    }

    func perform<Result>(progress: Progress, work: Work = .exportMP4,
                         operation: () async throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        let id = begin(work: work, progress: { progress.fractionCompleted }, cancel: { progress.cancel() })
        do {
            let result = try await operation()
            try Task.checkCancellation()
            if progress.isCancelled { throw CancellationError() }
            finish(id, success: true)
            return result
        } catch {
            let wasInterrupted = interrupted.contains(id)
            finish(id, success: false)
            if wasInterrupted { throw MediaExportBackgroundError.interrupted }
            throw error
        }
    }

    func export(_ exporter: AVAssetExportSession) async throws {
        try Task.checkCancellation()
        let id = begin(work: .exportMP4, progress: { Double(exporter.progress) }, cancel: { exporter.cancelExport() })
        let box = ExporterBox(exporter)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                    exporter.exportAsynchronously {
                        switch box.value.status {
                        case .completed: reply.resume()
                        case .cancelled: reply.resume(throwing: CancellationError())
                        default: reply.resume(throwing: box.value.error ?? StreamingMediaDownloadError.exportFailed(""))
                        }
                    }
                }
            } onCancel: { box.value.cancelExport() }
            try Task.checkCancellation()
            finish(id, success: true)
        } catch {
            let wasInterrupted = interrupted.contains(id)
            finish(id, success: false)
            if wasInterrupted { throw MediaExportBackgroundError.interrupted }
            throw error
        }
    }
}

private final class ExporterBox: @unchecked Sendable {
    let value: AVAssetExportSession
    init(_ value: AVAssetExportSession) { self.value = value }
}
