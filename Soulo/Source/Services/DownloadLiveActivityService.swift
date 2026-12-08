import ActivityKit
import Combine
import UIKit

@available(iOS 16.2, *)
enum DownloadLiveActivityPresentation {
    typealias State = SouloDownloadActivityAttributes.ContentState

    static func running(_ items: [BrowserDownloadItem], completedCount: Int = 0, finalizing: Set<UUID>,
                        foregroundRequired: Set<UUID>, appIsBackgrounded: Bool) -> State? {
        guard !items.isEmpty else { return nil }
        let phase: State.Phase
        if appIsBackgrounded && items.allSatisfy({ foregroundRequired.contains($0.id) }) {
            phase = .requiresForeground
        } else if items.allSatisfy({ finalizing.contains($0.id) }) {
            phase = .saving
        } else {
            phase = .downloading
        }
        let knowsProgress = items.allSatisfy { item in
            item.progress.isFinite && (item.expectedBytes > 0 || item.progress > 0)
        }
        // Different transports report different units (bytes or media time).
        // Aggregate their fractions and only publish a percentage if all are known.
        let percent: Int?
        if knowsProgress {
            let units = items.reduce(Double(completedCount)) { $0 + min(1, max(0, $1.progress)) }
            percent = min(99, Int((units / Double(items.count + completedCount) * 100).rounded()))
        } else {
            percent = nil
        }
        let receivedBytes: Int64?
        if phase == .downloading, percent == nil {
            let bytes = items.reduce(Int64(0)) { total, item in
                let (sum, overflow) = total.addingReportingOverflow(max(0, item.receivedBytes))
                return overflow ? Int64.max : sum
            }
            // Refresh at visible byte-count increments when a server omits its total.
            let step: Int64 = bytes >= 1_048_576 ? 1_048_576 : 65_536
            receivedBytes = bytes > 0 ? (bytes < step ? bytes : bytes / step * step) : nil
        } else {
            receivedBytes = nil
        }
        return State(phase: phase, taskCount: items.count, percent: phase == .saving ? nil : percent,
                     receivedBytes: receivedBytes)
    }

    static func result(_ items: [BrowserDownloadItem]) -> State? {
        guard !items.isEmpty else { return nil }
        let phase: State.Phase
        if items.contains(where: { $0.status == .failed }) { phase = .failed }
        else if items.contains(where: { $0.status == .paused }) { phase = .paused }
        else if items.contains(where: { $0.status == .canceled }) { phase = .canceled }
        else if items.allSatisfy({ $0.status == .finished }) { phase = .finished }
        else { return nil }
        return State(phase: phase, taskCount: items.count, percent: phase == .finished ? 100 : nil)
    }
}

/// A display-only observer. Download engines own transfers, progress and storage.
@available(iOS 16.2, *)
@MainActor
final class DownloadLiveActivityService {
    static let shared = DownloadLiveActivityService()
    private typealias DownloadActivity = Activity<SouloDownloadActivityAttributes>
    private let manager = DownloadManagerService.shared
    private var subscriptions = Set<AnyCancellable>()
    private var activity: DownloadActivity?
    private var observedIDs = Set<UUID>()
    private var batchIDs = Set<UUID>()
    private var pendingStart = false
    private var updatePending = false
    private var updateTask: Task<Void, Never>?

    func startObserving() {
        guard subscriptions.isEmpty else { return }
        activity = DownloadActivity.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }.max(by: { $0.attributes.startedAt < $1.attributes.startedAt })
        if let activity {
            // A background URLSession may relaunch Soulo to deliver completion.
            // Keep the existing activity and recover the jobs still represented by it.
            let start = activity.attributes.startedAt
            batchIDs = Set(manager.downloads.filter { item in
                item.status == .inProgress || (item.completedAt.map { $0 >= start } ?? false)
            }.map(\.id))
        }
        let changes = Publishers.Merge3(
            manager.$downloads.map { _ in () },
            manager.$foregroundRequiredDownloadIDs.map { _ in () },
            manager.$finalizingHLSDownloadIDs.map { _ in () }
        )
        let notifications = NotificationCenter.default
        changes.merge(with: MediaExportBackgroundService.shared.$systemDownloadIDs.map { _ in () })
            .merge(with: notifications.publisher(for: UIApplication.didBecomeActiveNotification).map { _ in () })
            .merge(with: notifications.publisher(for: UIApplication.didEnterBackgroundNotification).map { _ in () })
            .sink { [weak self] in self?.scheduleUpdate() }
            .store(in: &subscriptions)
    }

    private func scheduleUpdate() {
        updatePending = true
        guard updateTask == nil else { return }
        updateTask = Task {
            // @Published emits before storage is committed. Read one coherent
            // snapshot on the next turn and coalesce frequent byte callbacks.
            try? await Task.sleep(for: .milliseconds(750))
            updatePending = false
            await synchronize()
            updateTask = nil
            if updatePending { scheduleUpdate() }
        }
    }

    /// Give the completed transfer a chance to publish its final state before
    /// the URLSession completion handler allows iOS to suspend the app again.
    func flushBeforeBackgroundCompletion(_ handler: @escaping () -> Void) {
        startObserving()
        guard activity != nil else {
            handler()
            return
        }
        scheduleUpdate()
        var pendingHandler: (() -> Void)? = handler
        let finish = {
            let handler = pendingHandler
            pendingHandler = nil
            handler?()
        }
        let timeout = Task {
            // ActivityKit communication must never block URLSession's handler.
            try? await Task.sleep(for: .seconds(2))
            finish()
        }
        Task {
            await updateTask?.value
            await updateTask?.value
            timeout.cancel()
            finish()
        }
    }

    private func synchronize() async {
        let downloads = manager.downloads
        var running = downloads.filter { $0.status == .inProgress }
        var systemIDs = MediaExportBackgroundService.shared.systemDownloadIDs
        if #available(iOS 27.0, *), running.contains(where: { $0.transport == .hls }) {
            systemIDs.formUnion(StreamingMediaDownloadService.shared.nativeHLSLiveActivityIDs)
        }
        running.removeAll { systemIDs.contains($0.id) }
        batchIDs.subtract(systemIDs)
        let ids = Set(running.map(\.id))
        pendingStart = !ids.subtracting(observedIDs).isEmpty || pendingStart
        observedIDs = ids
        if let activity, activity.activityState == .ended || activity.activityState == .dismissed {
            self.activity = nil
            batchIDs.removeAll()
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            if let activity { await end(activity, state: nil) }
            pendingStart = false
            return
        }
        let applicationState = UIApplication.shared.applicationState
        // Keep completed jobs in the current batch average so finishing one
        // transfer does not make the card jump back to the slowest transfer.
        let completedCount = downloads.lazy.filter { self.batchIDs.contains($0.id) && $0.status == .finished }.count
        guard let state = DownloadLiveActivityPresentation.running(running,
            completedCount: completedCount,
            finalizing: manager.finalizingHLSDownloadIDs,
            foregroundRequired: manager.foregroundRequiredDownloadIDs,
            appIsBackgrounded: applicationState == .background) else {
            pendingStart = false
            if let activity {
                let items = downloads.filter { batchIDs.contains($0.id) }
                let result = items.count == batchIDs.count ? DownloadLiveActivityPresentation.result(items) : nil
                await end(activity, state: result)
            }
            return
        }
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(30))
        if let activity {
            batchIDs.formUnion(ids)
            pendingStart = false
            if activity.content.state != state || activity.activityState == .stale {
                await activity.update(content)
            }
            return
        }
        guard pendingStart, applicationState == .active else { return }
        pendingStart = false
        // Start only for newly active work. A dismissal does not recreate the
        // card on the next progress tick for the same downloads.
        activity = try? Activity.request(attributes: .init(startedAt: Date()), content: content)
        if activity != nil { batchIDs = ids }
    }

    private func end(_ activity: DownloadActivity, state: DownloadLiveActivityPresentation.State?) async {
        self.activity = nil
        batchIDs.removeAll()
        if let state {
            await activity.end(ActivityContent(state: state, staleDate: nil),
                               dismissalPolicy: .after(Date().addingTimeInterval(12)))
        } else {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
