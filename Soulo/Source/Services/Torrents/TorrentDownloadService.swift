import Combine
import Foundation
import UIKit

struct TorrentDownloadJob: Codable, Identifiable, Equatable {
    enum State: String, Codable { case metadata, selection, queued, starting, downloading, paused, failed, finished }
    let id: UUID
    let hash: String
    var name: String
    var magnet: String?
    var files: [TorrentFileEntry]
    var selected: Set<Int>
    var state: State
    var error = ""
    var createdAt = Date()
    var directory: String
    // Nil in older ledgers. Only system interruptions opt into automatic resume.
    var resumeAfterSystemPause: Bool? = nil
    var verifiedFileBytes: [Int64]? = nil
    var isActive: Bool { [.metadata, .starting, .downloading].contains(state) }
    var canChangeSelection: Bool { [.selection, .paused, .failed].contains(state) }
    var priorities: [Bool] { files.map { selected.contains($0.index) && !$0.pad } }
    var selectedBytes: Int64 { files.lazy.filter { selected.contains($0.index) && !$0.pad }.reduce(0) { $0 + $1.size } }

    func verifiedProgress(in snapshot: TorrentSnapshot) -> (completed: Int64, total: Int64)? {
        guard !snapshot.checking, !selected.isEmpty else { return nil }
        // Wanted totals can include boundary pieces from unselected files.
        // Prefer the engine's verified per-file bytes for the actual selection.
        if snapshot.fileProgress.count == files.count, files.allSatisfy({ snapshot.fileProgress.indices.contains($0.index) }) {
            var completed: Int64 = 0
            var total: Int64 = 0
            for file in files where selected.contains(file.index) && !file.pad {
                total += file.size
                completed += min(file.size, max(0, snapshot.fileProgress[file.index]))
            }
            return (completed, total)
        }
        let total = selectedBytes
        guard snapshot.total == total else { return nil }
        return (min(total, max(0, snapshot.completed)), total)
    }
}

@MainActor
final class TorrentDownloadService: ObservableObject {
    static let shared = TorrentDownloadService()
    @Published private(set) var jobs: [TorrentDownloadJob] = []
    @Published private(set) var snapshots: [UUID: TorrentSnapshot] = [:]
    @Published private(set) var storageError: String?
    private let worker: any TorrentEngine
    private let manager: DownloadManagerService
    private let workChanged: @MainActor () -> Void
    private let userStartedWork: @MainActor () -> Void
    private let root: URL
    private var engineIDs = Set<UUID>()
    private var pollTask: Task<Void, Never>?
    private var lastPeriodicCheckpoint: ContinuousClock.Instant?
    private var suspended = false
    private var metadataStarted: [UUID: Date] = [:]
    private var generations: [UUID: UUID] = [:]
    private var pauseCheckpoints: [UUID: Task<Void, Never>] = [:]
    private var importingMetadata = Set<UUID>()
    var activeJobs: [TorrentDownloadJob] { jobs.filter(\.isActive) }
    var hasWork: Bool { jobs.contains { $0.isActive || $0.state == .queued } }

    init(manager: DownloadManagerService? = nil, root: URL? = nil, worker: any TorrentEngine = TorrentEngineWorker(),
         workChanged: @escaping @MainActor () -> Void = { TorrentBackgroundCoordinator.shared.workChanged() },
         userStartedWork: @escaping @MainActor () -> Void = { TorrentBackgroundCoordinator.shared.userStartedWork() }) {
        self.manager = manager ?? .shared
        self.worker = worker
        self.workChanged = workChanged
        self.userStartedWork = userStartedWork
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TorrentTasks", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            let ledger = self.root.appendingPathComponent("tasks.json")
            if FileManager.default.fileExists(atPath: ledger.path) {
                jobs = try JSONDecoder().decode([TorrentDownloadJob].self, from: Data(contentsOf: ledger))
                let records = Set(self.manager.downloads.filter { $0.transport == .torrent }.map(\.id))
                jobs = jobs.filter { records.contains($0.id) }
                for i in jobs.indices {
                    if let record = self.manager.downloads.first(where: { $0.id == jobs[i].id }) {
                        jobs[i].directory = record.localURL.path
                    }
                }
                for i in jobs.indices where jobs[i].isActive || jobs[i].state == .queued {
                    jobs[i].state = .paused
                    jobs[i].resumeAfterSystemPause = true
                    self.manager.markPaused(id: jobs[i].id)
                }
                persist()
            }
        } catch { storageError = error.localizedDescription }
    }
    func job(_ id: UUID) -> TorrentDownloadJob? { jobs.first { $0.id == id } }
    func canStream(_ id: UUID, file: TorrentFileEntry) -> Bool {
        guard let job = job(id), !file.pad, file.size > 0,
              job.files.contains(file), job.selected.contains(file.index),
              TorrentMediaFile.supports(file.path) else { return false }
        return [.selection, .queued, .starting, .downloading, .paused, .finished].contains(job.state)
    }
    func openStream(_ id: UUID, file: TorrentFileEntry) async throws -> TorrentPlaybackLease {
        guard canStream(id, file: file) else { throw TorrentTaskError.invalid }
        if let job = job(id), !job.isActive && job.state != .finished { start(id) }
        while !engineIDs.contains(id) {
            try Task.checkCancellation()
            guard let job = job(id), [.queued, .starting, .downloading].contains(job.state) else { throw TorrentTaskError.invalid }
            try await Task.sleep(for: .milliseconds(100))
        }
        let worker = worker
        let server = try await TorrentStreamServer.start(size: file.size, name: file.path) { offset, length in
            try await worker.streamData(id: id, file: file.index, offset: offset, length: length)
        }
        return TorrentPlaybackLease(server: server, id: id, worker: worker)
    }
    func completedFileURL(_ id: UUID, file: TorrentFileEntry) -> URL? {
        guard let job = job(id), job.state == .finished, job.files.contains(file), job.selected.contains(file.index) else { return nil }
        let root = URL(fileURLWithPath: job.directory, isDirectory: true).resolvingSymlinksInPath()
        let url = root.appendingPathComponent(file.path).resolvingSymlinksInPath()
        guard url.path.hasPrefix(root.path + "/"),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return url
    }
    func playbackTarget(for url: URL) -> (id: UUID, file: TorrentFileEntry)? {
        guard url.isFileURL, TorrentMediaFile.supports(url.path) else { return nil }
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        for job in jobs where job.state != .finished {
            let root = URL(fileURLWithPath: job.directory, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path + "/"
            guard path.hasPrefix(root) else { continue }
            let relative = String(path.dropFirst(root.count)).precomposedStringWithCanonicalMapping
            guard let file = job.files.first(where: { $0.path.precomposedStringWithCanonicalMapping == relative }),
                  canStream(job.id, file: file) else { return nil }
            return (job.id, file)
        }
        return nil
    }

    func partialFileProgress(for url: URL) -> (completed: Int64, total: Int64, progress: Double)? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        for job in jobs where job.state != .finished {
            let root = URL(fileURLWithPath: job.directory).standardizedFileURL.resolvingSymlinksInPath().path + "/"
            guard path.hasPrefix(root), let file = job.files.first(where: {
                $0.path.precomposedStringWithCanonicalMapping == String(path.dropFirst(root.count)).precomposedStringWithCanonicalMapping
            }), !file.pad else { continue }
            let values = snapshots[job.id].flatMap { $0.checking ? nil : $0.fileProgress } ?? job.verifiedFileBytes ?? []
            let bytes = values.indices.contains(file.index) ? min(file.size, max(0, values[file.index])) : 0
            return (bytes, file.size, file.size > 0 ? Double(bytes) / Double(file.size) : 0)
        }
        return nil
    }
    private func dataURL(_ id: UUID, _ suffix: String) -> URL { root.appendingPathComponent(id.uuidString + "." + suffix) }
    private func persist() {
        do {
            try JSONEncoder().encode(jobs).write(to: root.appendingPathComponent("tasks.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if storageError != nil { storageError = nil }
        } catch { storageError = error.localizedDescription }
    }
    private func mutate(_ id: UUID, _ work: (inout TorrentDownloadJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        work(&jobs[i]); persist()
    }
    func create(data: Data?, magnet: String?, openExisting: Bool = false) async throws -> UUID {
        let metadata: TorrentMetadata
        if let data { metadata = try await worker.inspect(data: data) }
        else if let magnet { metadata = try await worker.inspect(magnet: magnet) }
        else { throw TorrentTaskError.invalid }
        try Task.checkCancellation()
        if let existing = jobs.first(where: { $0.hash == metadata.hash }) {
            guard openExisting else { throw TorrentTaskError.duplicate }
            if let data, existing.files.isEmpty, !metadata.files.isEmpty {
                try await importMetadata(data, metadata: metadata, for: existing.id)
            }
            return existing.id
        }
        guard jobs.count < 200 else { throw TorrentTaskError.limit }
        let name = metadata.name.isEmpty ? "Torrent " + String(metadata.hash.prefix(8)) : metadata.name
        let (item, destination) = manager.beginDownload(suggestedFilename: name, sourceURL: magnet.flatMap(URL.init(string:)), transport: .torrent)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            if let data { try data.write(to: dataURL(item.id, "torrent"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
            let job = TorrentDownloadJob(id: item.id, hash: metadata.hash, name: name, magnet: magnet, files: metadata.files,
                selected: Set(metadata.files.filter { !$0.pad }.map(\.index)), state: data == nil ? .queued : .selection, directory: destination.path)
            jobs.insert(job, at: 0); persist()
            guard storageError == nil else { throw TorrentTaskError.persistence }
            if data == nil { suspended = false; pump(); userStartedWork() }
            else { manager.markPaused(id: item.id) }
            return item.id
        } catch {
            remove(id: item.id, deleteFiles: true)
            manager.delete(item)
            throw error
        }
    }

    private func importMetadata(_ data: Data, metadata: TorrentMetadata, for id: UUID) async throws {
        guard importingMetadata.insert(id).inserted else { return }
        defer { importingMetadata.remove(id) }
        pause(id)
        await pauseCheckpoints[id]?.value
        try Task.checkCancellation()
        guard let job = job(id) else { throw CancellationError() }
        guard job.files.isEmpty else { return }

        // The old checkpoint only knows the magnet. Restart the existing task
        // with the supplied metainfo after its metadata-only handle is closed.
        _ = await worker.remove(id: id, deleteFiles: false)
        engineIDs.remove(id)
        guard self.job(id) != nil else { throw CancellationError() }
        let resume = dataURL(id, "resume")
        if FileManager.default.fileExists(atPath: resume.path) { try FileManager.default.removeItem(at: resume) }
        try data.write(to: dataURL(id, "torrent"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        metadataStarted[id] = nil
        snapshots[id] = nil
        mutate(id) {
            $0.name = metadata.name
            $0.files = metadata.files
            $0.selected = Set(metadata.files.filter { !$0.pad }.map(\.index))
            $0.state = .selection
            $0.error = ""
            $0.resumeAfterSystemPause = false
        }
        manager.renameTorrent(id: id, name: metadata.name)
        if job.state == .failed { manager.markResumed(id: id) }
        manager.markPaused(id: id)
    }

    func select(_ id: UUID, indices: Set<Int>) {
        guard let job = job(id), job.canChangeSelection else { return }
        let valid = Set(job.files.filter { !$0.pad }.map(\.index))
        mutate(id) { $0.selected = indices.intersection(valid) }
    }
    func start(_ id: UUID) {
        guard !importingMetadata.contains(id), let job = job(id), !job.isActive, job.state != .finished else { return }
        if !job.files.isEmpty && job.selected.isEmpty { return }
        suspended = false
        mutate(id) { $0.state = .queued; $0.error = ""; $0.resumeAfterSystemPause = false }
        self.manager.markResumed(id: id)
        pump()
        userStartedWork()
    }
    private func pump() {
        guard !suspended else { return }
        let active = activeJobs
        let available = 3 - active.count
        guard available > 0 else { return }
        let queued = jobs.filter { $0.state == .queued }
        let downloads = queued.lazy.filter { !$0.files.isEmpty }.prefix(available)
        // Keep a slot available for selected files even when magnet lookups have no peers.
        // qBittorrent also keeps slow transfers from blocking the queue when configured:
        // https://github.com/qbittorrent/qBittorrent/blob/master/src/base/bittorrent/sessionimpl.cpp
        let activeLookups = active.filter { $0.files.isEmpty }.count
        let lookupSlots = min(available - downloads.count, max(0, 2 - activeLookups))
        let lookups = queued.lazy.filter { $0.files.isEmpty }.prefix(lookupSlots)
        for id in downloads.map(\.id) + lookups.map(\.id) {
            mutate(id) { $0.state = .starting }
            Task { await launch(id, metadataOnly: job(id)?.files.isEmpty ?? true) }
        }
    }
    private func launch(_ id: UUID, metadataOnly: Bool) async {
        guard !suspended, job(id)?.isActive == true else { return }
        let generation = UUID(); generations[id] = generation
        await pauseCheckpoints[id]?.value
        guard !suspended, generations[id] == generation, let job = job(id), job.isActive else { return }
        if metadataOnly { metadataStarted[id] = Date() }
        mutate(id) { $0.state = metadataOnly ? .metadata : .starting; $0.error = "" }
        self.manager.markResumed(id: id)
        do {
            if engineIDs.contains(id) && !metadataOnly { await worker.resume(id: id, priorities: job.priorities) }
            else if !engineIDs.contains(id) {
                let torrent = try? Data(contentsOf: dataURL(id, "torrent"))
                let resume = try? Data(contentsOf: dataURL(id, "resume"))
                try await worker.add(id: id, data: torrent, magnet: job.magnet, directory: URL(fileURLWithPath: job.directory),
                    resume: resume, priorities: job.priorities, metadataOnly: metadataOnly)
                if self.job(id) != nil { engineIDs.insert(id) }
            } else { await worker.resumeMetadata(id: id) }
            guard generations[id] == generation, self.job(id)?.isActive == true else { return }
            mutate(id) { $0.state = metadataOnly ? .metadata : .downloading }
            beginPolling()
        } catch {
            guard generations[id] == generation else { return }
            fail(id, error: error)
        }
        workChanged()
    }
    func pause(_ id: UUID) {
        guard let job = job(id) else { return }
        guard job.isActive || job.state == .queued else {
            if job.resumeAfterSystemPause == true { mutate(id) { $0.resumeAfterSystemPause = false } }
            return
        }
        generations[id] = UUID()
        mutate(id) { $0.state = .paused; $0.resumeAfterSystemPause = false }
        self.manager.markPaused(id: id)
        let checkpoint = checkpointPause(id)
        Task { await checkpoint.value; pump(); workChanged() }
    }
    func resumeSystemPausedTasks() {
        let ids = jobs.filter { $0.state == .paused && $0.resumeAfterSystemPause == true }.map(\.id)
        for id in ids { start(id) }
    }
    /// Used by expiration handlers. The completion waits for the native engine and atomic resume writes.
    func suspendAll() async {
        suspended = true
        lastPeriodicCheckpoint = nil
        let ids = jobs.filter { $0.isActive || $0.state == .queued }.map(\.id)
        for id in ids {
            generations[id] = UUID()
            mutate(id) { $0.state = .paused; $0.resumeAfterSystemPause = true }
            self.manager.markPaused(id: id)
        }
        // Register every checkpoint before yielding. A newly resumed job must
        // never be paused later by the remainder of this background batch.
        let checkpoints = ids.map { checkpointPause($0) }
        for checkpoint in checkpoints { await checkpoint.value }
        persist()
    }
    @discardableResult
    private func checkpointPause(_ id: UUID) -> Task<Void, Never> {
        let previous = pauseCheckpoints[id]
        let checkpoint = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                if try await self.saveResumeData(id, pause: true) { self.persist() }
            } catch { self.storageError = error.localizedDescription }
        }
        pauseCheckpoints[id] = checkpoint
        return checkpoint
    }
    private func saveResumeData(_ id: UUID, pause: Bool) async throws -> Bool {
        guard let data = try await worker.save(id: id, pause: pause), self.job(id) != nil else { return false }
        try data.write(to: dataURL(id, "resume"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }
    func remove(id: UUID, deleteFiles: Bool) {
        generations[id] = UUID()
        let existing = job(id)
        jobs.removeAll { $0.id == id }; snapshots[id] = nil; persist()
        engineIDs.remove(id)
        let checkpoint = pauseCheckpoints.removeValue(forKey: id)
        Task {
            // Wait for preceding add/save calls before removing native ownership.
            await checkpoint?.value
            let nativeOwned = await worker.remove(id: id, deleteFiles: deleteFiles)
            if deleteFiles && !nativeOwned, let existing { try? FileManager.default.removeItem(atPath: existing.directory) }
            if deleteFiles, let existing { manager.didDeleteLocalFile(at: URL(fileURLWithPath: existing.directory)) }
            try? FileManager.default.removeItem(at: dataURL(id, "torrent"))
            try? FileManager.default.removeItem(at: dataURL(id, "resume"))
            pump(); workChanged()
        }
    }
    private func fail(_ id: UUID, error: Error) {
        mutate(id) { $0.state = .failed; $0.error = error.localizedDescription }
        self.manager.markFailed(id: id, error: error)
        let checkpoint = checkpointPause(id)
        Task { await checkpoint.value; pump() }
    }
    private func beginPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.hasWork {
                await self.poll()
                try? await Task.sleep(for: .seconds(1))
            }
            self?.lastPeriodicCheckpoint = nil
            self?.pollTask = nil
        }
    }
    private func poll() async {
        let values = await worker.snapshots()
        for value in values {
            guard let job = job(value.id), job.isActive else { continue }
            if snapshots[value.id] != value { snapshots[value.id] = value }
            if !value.checking, !job.files.isEmpty, value.fileProgress.count == job.files.count,
               job.verifiedFileBytes != value.fileProgress, let index = jobs.firstIndex(where: { $0.id == job.id }) {
                jobs[index].verifiedFileBytes = value.fileProgress
            }
            if !value.error.isEmpty { fail(value.id, error: NSError(domain: "Torrent", code: 1, userInfo: [NSLocalizedDescriptionKey: value.error])); continue }
            if job.state == .metadata, let metadata = value.metadata {
                generations[job.id] = UUID()
                mutate(job.id) {
                    $0.files = metadata.files; $0.name = metadata.name
                    $0.selected = Set(metadata.files.filter { !$0.pad }.map(\.index)); $0.state = .selection
                }
                self.manager.renameTorrent(id: job.id, name: metadata.name)
                self.manager.markPaused(id: job.id)
                await checkpointPause(job.id).value
            } else if job.state == .metadata && Date().timeIntervalSince(metadataStarted[job.id] ?? Date()) > 300 {
                fail(job.id, error: TorrentTaskError.metadataTimeout)
            } else if job.state == .downloading, let progress = job.verifiedProgress(in: value) {
                // Initial checking/priority snapshots can temporarily report zero.
                // Only replace persisted progress once the selected data is verified.
                self.manager.updateProgress(id: job.id, completed: progress.completed, total: progress.total)
                if value.finished && progress.completed >= progress.total {
                    mutate(job.id) { $0.state = .finished }
                    await checkpointPause(job.id).value // Do not seed after completion.
                    self.manager.markFinished(id: job.id)
                }
            }
        }
        await checkpointDownloadsIfDue()
        pump()
        workChanged()
    }

    private func checkpointDownloadsIfDue() async {
        guard jobs.contains(where: { $0.state == .downloading }) else {
            lastPeriodicCheckpoint = nil
            return
        }
        let now = ContinuousClock.now
        guard let last = lastPeriodicCheckpoint else {
            lastPeriodicCheckpoint = now
            return
        }
        guard last.duration(to: now) >= .seconds(20) else { return }
        lastPeriodicCheckpoint = now

        // A metadata lookup has no payload progress to checkpoint. Persist the
        // shared ledger once after writing resume data for the active transfers.
        let ids = jobs.filter { $0.state == .downloading }.map(\.id)
        var saved = false
        var checkpointError: Error?
        for id in ids where job(id)?.state == .downloading {
            do {
                if try await saveResumeData(id, pause: false) { saved = true }
            } catch { checkpointError = error }
        }
        if saved { persist() }
        if let checkpointError { storageError = checkpointError.localizedDescription }
    }
}

enum TorrentTaskError: LocalizedError {
    case invalid, duplicate, limit, persistence, metadataTimeout, oversized
    var errorDescription: String? {
        switch self {
        case .invalid: ToolText.text("download_invalid_address")
        case .duplicate: ToolText.text("torrent_duplicate")
        case .limit: ToolText.text("torrent_task_limit")
        case .persistence: ToolText.text("torrent_save_error")
        case .metadataTimeout: ToolText.text("torrent_metadata_timeout")
        case .oversized: ToolText.text("torrent_too_large")
        }
    }
}
