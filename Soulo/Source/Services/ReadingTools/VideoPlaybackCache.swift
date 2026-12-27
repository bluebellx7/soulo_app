import AVFoundation
import Foundation

/// Playback owns the lease. Cleanup can remove abandoned directories after an
/// app exit, while a minimized or fullscreen decoder keeps its files leased.
final class VideoPlaybackCacheDirectory: @unchecked Sendable {
    static let name = "SouloVideoPlayback"
    static let preloadReserve: Int64 = 1024 * 1024 * 1024
    private static let freeSpaceReserve: Int64 = 128 * 1024 * 1024
    private static let storage = Storage()
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var active: [String: Int64] = [:]
    }

    let url: URL
    private var path: String { url.standardizedFileURL.path }

    private static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
    }

    init(reserving bytes: Int64, extraHeadroom: Int64 = 0) throws {
        let root = Self.root
        url = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try Self.storage.lock.withLock {
            let fm = FileManager.default
            guard bytes >= 0, extraHeadroom >= 0, bytes <= Self.availableForNewCacheBytes() - extraHeadroom else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw ReadingToolError.unsafePath }
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            Self.storage.active[path] = bytes
        }
    }

    // The lock protects reservations for files that are filling concurrently.
    // Written bytes are already reflected in the volume's free-space reading.
    private static func availableForNewCacheBytes() -> Int64 {
        let values = try? root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free >= freeSpaceReserve else { return -1 }
        return free - freeSpaceReserve - storage.active.values.reduce(0, +)
    }

    var hasHeadroom: Bool { Self.storage.lock.withLock { Self.availableForNewCacheBytes() >= 0 } }

    var hasPreloadHeadroom: Bool { Self.storage.lock.withLock { Self.availableForNewCacheBytes() >= Self.preloadReserve } }

    func didWriteReservedBytes(_ bytes: Int64) {
        Self.storage.lock.withLock {
            if let remaining = Self.storage.active[path] { Self.storage.active[path] = max(0, remaining - bytes) }
        }
    }

    func releaseUnusedReservation() {
        Self.storage.lock.withLock { Self.storage.active[path] = 0 }
    }

    deinit {
        let url = url
        DispatchQueue.global(qos: .utility).async {
            Self.storage.lock.withLock {
                try? FileManager.default.removeItem(at: url)
                Self.storage.active.removeValue(forKey: url.standardizedFileURL.path)
            }
        }
    }

    static func clearUnused() throws -> StorageCleanupReport {
        try storage.lock.withLock {
            let root = root, fm = FileManager.default
            guard fm.fileExists(atPath: root.path) else { return .init() }
            guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw ReadingToolError.unsafePath }
            var report = StorageCleanupReport()
            for entry in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                guard UUID(uuidString: entry.lastPathComponent) != nil else { continue }
                if storage.active[entry.standardizedFileURL.path] != nil {
                    report.retainedCategories.insert(.videoPlaybackCache)
                } else {
                    do { try fm.removeItem(at: entry) }
                    catch { report.failures.append(error.localizedDescription) }
                }
            }
            return report
        }
    }
}

/// Validate the range before receiving a body. A server that ignores Range
/// must not launch an unbounded download or fill memory with the whole video.
final class VideoRangeLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Info {
        let length: Int64
        let byteCount: Int
        let mimeType: String?
        let version: String?
        let usesModificationDate: Bool
        var validUntil: ContinuousClock.Instant?
    }
    typealias BodyConsumer = @Sendable (Data, Info) throws -> Void

    private struct Request {
        let range: Range<Int64>
        let result: CheckedContinuation<(Data, Info), Error>
        let consume: BodyConsumer?
        let whole: Bool
        var bytes = Data()
        var received = 0
        var info: Info?
        var consumerError: Error?
    }

    private let lock = NSLock()
    private let context: VideoPlaybackRequestContext
    private var requests: [Int: Request] = [:]
    private let speculative: Bool
    private let visibleOpening: Bool
    private var session: URLSession?

    init(context: VideoPlaybackRequestContext, resourceTimeout: TimeInterval = 20, speculative: Bool = false, visibleOpening: Bool = false) {
        self.speculative = speculative
        self.visibleOpening = visibleOpening
        self.context = context
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false; config.urlCache = nil
        config.timeoutIntervalForResource = resourceTimeout
        if speculative {
            WebVideoOpening.configure(config)
            // Background QoS can starve the first segment behind WebKit's own
            // HLS stream. Only this opening gets normal scheduling. The rest
            // of the file and the next episode remain low priority.
            if visibleOpening { config.networkServiceType = .default }
        }
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func stop() {
        let activeSession = lock.withLock {
            let activeSession = session
            session = nil
            return activeSession
        }
        activeSession?.invalidateAndCancel()
    }

    func read(_ range: Range<Int64>, probing: Bool = false) async throws -> (Data, Info) {
        try await load(range, probing: probing, consume: nil)
    }

    func stream(_ range: Range<Int64>, consume: @escaping BodyConsumer) async throws {
        _ = try await load(range, probing: false, consume: consume)
    }

    /// Keep the same bounded, low-priority and redirect-free transport for whole HLS files.
    func readWhole(_ target: URL, limit: Int) async throws -> (Data, Info) {
        guard speculative, limit > 0 else { throw URLError(.badURL) }
        return try await load(0..<Int64(limit), probing: false, consume: nil, whole: target)
    }

    /// A TS can be larger than the in-memory range window. Stream directly to
    /// its lease and recheck available space while receiving unknown lengths.
    func streamWhole(_ target: URL, into file: FileHandle, directory: VideoPlaybackCacheDirectory) async throws -> Info {
        guard speculative else { throw URLError(.badURL) }
        let (_, info) = try await load(0..<Int64.max, probing: false, consume: { data, _ in
            let offset = try file.offset()
            if offset / 1_048_576 != (offset + UInt64(data.count)) / 1_048_576, !directory.hasPreloadHeadroom {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try file.write(contentsOf: data)
        }, whole: target)
        return info
    }

    private func load(_ range: Range<Int64>, probing: Bool, consume: BodyConsumer?, whole: URL? = nil) async throws -> (Data, Info) {
        var ranged = await context.resourceRequest(for: whole ?? context.url, referrer: context.referrer ?? context.url)
        ranged.timeoutInterval = speculative ? (visibleOpening ? 6 : 3) : (probing ? 4 : 15)
        ranged.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if whole == nil { ranged.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
        try Task.checkCancellation()
        // Foundation raises an Objective-C exception if task creation races
        // with session invalidation. Retire the session under the same lock.
        guard let task = lock.withLock({ session?.dataTask(with: ranged) }) else { throw CancellationError() }
        if speculative && !visibleOpening { task.priority = URLSessionTask.lowPriority }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let started = lock.withLock {
                    guard session != nil, !Task.isCancelled else { return false }
                    requests[task.taskIdentifier] = Request(range: range, result: continuation, consume: consume, whole: whole != nil)
                    task.resume()
                    return true
                }
                if !started { task.cancel(); continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let allowed = lock.withLock {
            guard let request = requests[dataTask.taskIdentifier], let http = response as? HTTPURLResponse,
                  (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity" else { return false }
            let expiry = speculative ? WebVideoOpening.freshUntil(http) : nil
            if speculative, expiry == nil { return false }
            if request.whole {
                let length = http.expectedContentLength
                guard http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Range") == nil,
                      length != 0, length <= request.range.upperBound,
                      !["text/html", "application/json"].contains(http.mimeType ?? "") else { return false }
                requests[dataTask.taskIdentifier]?.info = Info(length: length,
                    byteCount: Int(length < 0 ? request.range.upperBound : length), mimeType: http.mimeType,
                    version: nil, usesModificationDate: false, validUntil: expiry)
                return true
            }
            guard http.statusCode == 206, let header = http.value(forHTTPHeaderField: "Content-Range") else { return false }
            let prefix = "bytes \(request.range.lowerBound)-"
            guard header.hasPrefix(prefix) else { return false }
            let bounds = header.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
            guard bounds.count == 2, let last = Int64(bounds[0]), let total = Int64(bounds[1]),
                  last >= request.range.lowerBound, last < request.range.upperBound, last < total else { return false }
            let count = Int(last - request.range.lowerBound + 1)
            let entityTag = http.value(forHTTPHeaderField: "ETag")
            let modified = http.value(forHTTPHeaderField: "Last-Modified")
            requests[dataTask.taskIdentifier]?.info = Info(length: total, byteCount: count, mimeType: http.mimeType?.lowercased(),
                version: entityTag ?? modified, usesModificationDate: entityTag == nil && modified != nil, validUntil: expiry)
            return true
        }
        completionHandler(allowed ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let delivery: (Info, BodyConsumer?)? = lock.withLock {
            guard let request = requests[dataTask.taskIdentifier], let info = request.info,
                  data.count <= info.byteCount - request.received else { return nil }
            requests[dataTask.taskIdentifier]?.received += data.count
            if request.consume == nil { requests[dataTask.taskIdentifier]?.bytes.append(data) }
            return (info, request.consume)
        }
        guard let (info, consume) = delivery else { dataTask.cancel(); return }
        do { try consume?(data, info) }
        catch {
            lock.withLock { requests[dataTask.taskIdentifier]?.consumerError = error }
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let request = lock.withLock({ requests.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let error = request.consumerError ?? error { request.result.resume(throwing: error) }
        else if let info = request.info, request.received == info.byteCount || (request.whole && info.length < 0 && request.received > 0) { request.result.resume(returning: (request.bytes, info)) }
        else { request.result.resume(throwing: URLError(.networkConnectionLost)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard !speculative, let target = newRequest.url, VideoLoadingStatus.isOnline(target), let original = task.originalRequest else {
            completionHandler(nil); return
        }
        Task { @MainActor in
            var scoped = context.resourceRequest(for: target, referrer: context.referrer ?? context.url)
            scoped.timeoutInterval = original.timeoutInterval
            scoped.setValue(original.value(forHTTPHeaderField: "Range"), forHTTPHeaderField: "Range")
            scoped.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            completionHandler(scoped)
        }
    }
}

/// A separate file handle lets the origin stream append while the decoder reads
/// verified blocks from its own handle. The network callback retains no body data.
private final class VideoBodyStream: @unchecked Sendable {
    let start: Int64
    private let total: Int64
    private let version: String?
    private let blockSize: Int64
    private let directory: VideoPlaybackCacheDirectory
    private let file: FileHandle
    private let lock = NSLock()
    private var end: Int64
    private var nextSpaceCheck: Int64
    private var cancelled = false

    init(start: Int64, total: Int64, version: String?, blockSize: Int64, directory: VideoPlaybackCacheDirectory) throws {
        self.start = start; self.total = total; self.version = version; self.blockSize = blockSize
        self.directory = directory; end = start; nextSpaceCheck = start
        file = try FileHandle(forWritingTo: directory.url.appendingPathComponent("media"))
        try file.seek(toOffset: UInt64(start))
    }

    var availableEnd: Int64 { lock.withLock { end } }

    /// Returns true when a new cache block can be made available to the player.
    func append(_ data: Data, info: VideoRangeLoader.Info) throws -> Bool {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            guard info.length == total, version == nil || version == info.version,
                  info.mimeType != "text/html", info.mimeType != "application/json" else { throw URLError(.badServerResponse) }
            if end >= nextSpaceCheck {
                guard directory.hasHeadroom else { throw CocoaError(.fileWriteOutOfSpace) }
                nextSpaceCheck = end + blockSize
            }
            try file.write(contentsOf: data)
            let previous = end
            end += Int64(data.count)
            return end == total || (end - start) / blockSize != (previous - start) / blockSize
        }
    }

    func cancel() { lock.withLock { cancelled = true } }
}

/// Direct files play through the same range cache that fills in the background.
/// Only verified ranges are read from the sparse file.
private actor ProgressiveVideoCache {
    static let chunkSize: Int64 = 512 * 1024
    private static let openingChunkSize: Int64 = 2 * 1024 * 1024
    let total: Int64
    let transfer = VideoPlaybackTransfer()
    private let directory: VideoPlaybackCacheDirectory
    private let network: VideoRangeLoader
    private let context: VideoPlaybackRequestContext
    private let file: FileHandle
    private let version: String?
    private let openingLimit: Int64
    private let openingChunkCount: Int64
    private var cached: Set<Int64> = []
    private var cachedByteCount: Int64 = 0
    private var pending: [Int64: Task<Data, Error>] = [:]
    private var prefetch: Task<Void, Never>?
    private var nextPrefetchIndex: Int64?
    private var stopped = false
    private var canFillCache = true
    private var streamedChunk: (index: Int64, bytes: Data)?
    private var bodyStream: VideoBodyStream?
    private var nextBodyIndex: Int64 = 0
    private var bodySampleAt: ContinuousClock.Instant = .now
    private var triedBodyStream = false
    private var openingBytes: Data?
    private var openingTail: Data?

    init(total: Int64, version: String?, network: VideoRangeLoader, context: VideoPlaybackRequestContext, mp4Prefix: Data, openingBytes: Data? = nil, openingTail: Data? = nil, prepared: WebVideoPreloadFiles.Snapshot? = nil) throws {
        self.openingBytes = openingBytes
        self.openingTail = openingTail
        self.total = total; self.version = version; self.network = network
        self.context = context
        let openingLimit = Self.openingLimit(in: mp4Prefix, total: total)
        self.openingLimit = openingLimit
        openingChunkCount = openingLimit == 0 ? 0 : (openingLimit - 1) / Self.openingChunkSize + 1
        directory = try prepared?.directory ?? VideoPlaybackCacheDirectory(reserving: total)
        let url = directory.url.appendingPathComponent("media")
        if let prepared {
            // The speculative writer has relinquished this lease. Publish only
            // complete blocks, including a possible short last block.
            var index: Int64 = 0
            while cachedByteCount < prepared.byteCount {
                let end = index < openingChunkCount ? min(openingLimit, (index + 1) * Self.openingChunkSize)
                    : min(total, openingLimit + (index - openingChunkCount + 1) * Self.chunkSize)
                guard end > cachedByteCount, end <= prepared.byteCount else { break }
                cached.insert(index)
                cachedByteCount = end
                index += 1
            }
            transfer.setCachedBytes(cachedByteCount, total: total)
            self.openingBytes = nil
        } else {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        file = try FileHandle(forUpdating: url)
    }

    deinit { network.stop(); try? file.close() }

    // A fast-start MP4 can have several megabytes of sample tables before any
    // frames. Use larger requests only for that prefix, keeping seeks small.
    private static func openingLimit(in prefix: Data, total: Int64) -> Int64 {
        var offset = prefix.startIndex
        while prefix.endIndex - offset >= 8 {
            let size = prefix[offset..<(offset + 4)].reduce(Int64(0)) { ($0 << 8) + Int64($1) }
            let start = Int64(offset - prefix.startIndex)
            guard size >= 8, size <= total - start else { return 0 }
            let type = String(decoding: prefix[(offset + 4)..<(offset + 8)], as: UTF8.self)
            if type == "moov" {
                let end = start + size
                guard end > chunkSize, end <= 12 * 1024 * 1024 else { return 0 }
                return min(total, ((end - 1) / chunkSize + 1) * chunkSize)
            }
            guard ["ftyp", "free", "skip", "wide"].contains(type), size <= prefix.endIndex - offset else { return 0 }
            offset += Int(size)
        }
        return 0
    }

    private var chunkCount: Int64 { chunkIndex(at: total - 1) + 1 }

    private func chunkIndex(at offset: Int64) -> Int64 {
        if offset < openingLimit { return offset / Self.openingChunkSize }
        return openingChunkCount + (offset - openingLimit) / Self.chunkSize
    }

    private func chunkOffset(_ index: Int64) -> Int64 {
        if index < openingChunkCount { return index * Self.openingChunkSize }
        return openingLimit + (index - openingChunkCount) * Self.chunkSize
    }

    func read(offset: Int64, count: Int) async throws -> Data {
        let index = chunkIndex(at: offset)
        if index >= openingChunkCount, !cached.contains(index), pending[index] == nil {
            // A cold read ending at a block boundary would otherwise wait for
            // two consecutive origin requests. Only move the next block ahead
            // of the normal fill, leaving cached reads and open streams alone.
            let end = chunkOffset(index + 1)
            nextPrefetchIndex = end < total && end - offset <= Int64(count) ? index + 1 : nil
        }
        let readingOpeningIndex = index < openingChunkCount && openingChunkCount > 1
        if readingOpeningIndex { startPrefetch() }
        let data = try await chunk(index)
        if !readingOpeningIndex { startPrefetch() }
        let start = Int(offset - chunkOffset(index))
        return data.subdata(in: start..<min(data.count, start + count))
    }

    private func startPrefetch() {
        if prefetch == nil, !stopped, canFillCache, cached.count < chunkCount {
            prefetch = Task(priority: .utility) { [weak self] in await self?.fill() }
        }
    }

    private func fill() async {
        defer { prefetch = nil }
        do {
            if openingChunkCount > 0, total - openingLimit >= 16 * 1024 * 1024, !triedBodyStream {
                try await fillChunks(0..<openingChunkCount)
                if canFillCache, !Task.isCancelled { await fillBodyStream() }
            }
            try await fillChunks(0..<chunkCount, followPlayback: true)
        } catch { /* Playback requests can still retry their own range. */ }
    }

    private func fillChunks(_ range: Range<Int64>, followPlayback: Bool = false) async throws {
        // Decoder reads join pending blocks. A delayed response leaves one slot free for progress.
        try await withThrowingTaskGroup(of: Void.self) { group in
            var active = 0
            var cursor = range.lowerBound
            while cursor < range.upperBound {
                if active == 2 {
                    _ = try await group.next()
                    active -= 1
                }
                guard canFillCache, !Task.isCancelled else { group.cancelAll(); return }
                let block: Int64
                if followPlayback, let nextPrefetchIndex {
                    block = nextPrefetchIndex
                    self.nextPrefetchIndex = nil
                    if block == cursor { cursor += 1 }
                    if pending[block] != nil { continue }
                } else {
                    block = cursor
                    cursor += 1
                }
                guard !cached.contains(block) else { continue }
                group.addTask { _ = try await self.chunk(block) }
                active += 1
            }
            try await group.waitForAll()
        }
    }

    private func fillBodyStream() async {
        triedBodyStream = true
        guard let index = (openingChunkCount..<chunkCount).first(where: { !cached.contains($0) }),
              let writer = try? VideoBodyStream(start: chunkOffset(index), total: total, version: version,
                                               blockSize: Self.chunkSize, directory: directory) else { return }
        bodyStream = writer
        nextBodyIndex = index
        bodySampleAt = .now
        // Some media URLs only authorize new requests briefly. A valid open
        // response can keep delivering the body after that window closes.
        let loader = VideoRangeLoader(context: context, resourceTimeout: 12 * 60 * 60)
        defer { commitBodyBlocks(writer); bodyStream = nil; loader.stop() }
        do {
            try await loader.stream(writer.start..<total) { [weak self] data, info in
                if try writer.append(data, info: info) {
                    Task { await self?.commitBodyBlocks(writer) }
                }
            }
        } catch { /* Retain complete blocks and resume with bounded ranges. */ }
    }

    private func commitBodyBlocks(_ writer: VideoBodyStream) {
        guard bodyStream === writer, !stopped else { return }
        let available = writer.availableEnd
        var added: Int64 = 0
        while nextBodyIndex < chunkCount {
            let end = min(total, chunkOffset(nextBodyIndex + 1))
            guard available >= end else { break }
            if cached.insert(nextBodyIndex).inserted { added += end - chunkOffset(nextBodyIndex) }
            nextBodyIndex += 1
        }
        guard added > 0 else { return }
        let now = ContinuousClock.now
        transfer.record(bytes: added, started: bodySampleAt, finished: now)
        bodySampleAt = now
        cachedByteCount += added
        directory.didWriteReservedBytes(added)
        transfer.setCachedBytes(cachedByteCount, total: total)
    }

    private func chunk(_ index: Int64) async throws -> Data {
        guard !stopped else { throw CancellationError() }
        if let streamedChunk, streamedChunk.index == index { return streamedChunk.bytes }
        let offset = chunkOffset(index)
        let count = Int(min(chunkOffset(index + 1), total) - offset)
        if !cached.contains(index), let writer = bodyStream, offset >= writer.start,
           offset - writer.availableEnd < 2 * Self.chunkSize {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while bodyStream === writer, !cached.contains(index), writer.availableEnd < offset + Int64(count), .now < deadline {
                try await Task.sleep(for: .milliseconds(60))
            }
            guard !stopped else { throw CancellationError() }
            commitBodyBlocks(writer)
        }
        if cached.contains(index) {
            try file.seek(toOffset: UInt64(offset))
            if let data = try file.read(upToCount: count), data.count == count { return data }
            cached.remove(index)
            cachedByteCount -= Int64(count)
            transfer.setCachedBytes(cachedByteCount, total: total)
        }
        if let task = pending[index] { return try await task.value }
        let task = Task { try await fetch(index, offset: offset, count: count) }
        pending[index] = task
        defer { pending[index] = nil }
        return try await task.value
    }

    private func fetch(_ index: Int64, offset: Int64, count: Int) async throws -> Data {
        let end = offset + Int64(count)
        var deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var requestSize = Int64(count)
        // A large MP4 index may span several blocks. Continue the first
        // read after the validated prefix instead of requesting it again.
        var bytes = Data()
        if let openingBytes, offset < openingBytes.count {
            let upper = min(Int(end), openingBytes.count)
            bytes = openingBytes.subdata(in: Int(offset)..<upper)
        } else if let openingTail, total - offset <= openingTail.count {
            let lower = openingTail.count - Int(total - offset)
            bytes = openingTail.subdata(in: lower..<(lower + count))
        }
        bytes.reserveCapacity(count)
        while bytes.count < count {
            try Task.checkCancellation()
            let started = ContinuousClock.now
            guard started < deadline else { throw URLError(.timedOut) }
            let rangeStart = offset + Int64(bytes.count)
            let rangeEnd = rangeStart + min(requestSize, end - rangeStart)
            let part: Data
            let info: VideoRangeLoader.Info
            do {
                (part, info) = try await network.read(rangeStart..<rangeEnd)
            } catch {
                guard requestSize > Self.chunkSize, !stopped, !Task.isCancelled else { throw error }
                requestSize = Self.chunkSize
                deadline = .now.advanced(by: .seconds(20))
                continue
            }
            guard !stopped, info.length == total, version == nil || info.version == version,
                  info.mimeType != "text/html", info.mimeType != "application/json" else { throw URLError(.badServerResponse) }
            transfer.record(bytes: Int64(part.count), started: started, finished: .now)
            bytes.append(part)
        }
        // A system purge or disk error must not turn successfully received media
        // into a playback error. Retain just the latest streamed chunk so
        // the player's smaller reads don't repeatedly request it from the origin.
        guard canFillCache else { streamedChunk = (index, bytes); return bytes }
        do {
            guard directory.hasHeadroom else { throw CocoaError(.fileWriteOutOfSpace) }
            try file.seek(toOffset: UInt64(offset))
            try file.write(contentsOf: bytes)
            if cached.insert(index).inserted {
                if let openingBytes, offset < openingBytes.count, (0...chunkIndex(at: Int64(openingBytes.count - 1))).allSatisfy(cached.contains) {
                    self.openingBytes = nil
                }
                if let openingTail, total - offset <= openingTail.count,
                   (chunkIndex(at: total - Int64(openingTail.count))..<chunkCount).allSatisfy(cached.contains) {
                    self.openingTail = nil
                }
                cachedByteCount += Int64(bytes.count)
                directory.didWriteReservedBytes(Int64(bytes.count))
                transfer.setCachedBytes(cachedByteCount, total: total)
            }
        } catch {
            canFillCache = false
            bodyStream?.cancel()
            streamedChunk = (index, bytes)
            directory.releaseUnusedReservation()
        }
        return bytes
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        bodyStream?.cancel()
        directory.releaseUnusedReservation()
        prefetch?.cancel(); pending.values.forEach { $0.cancel() }
        network.stop()
    }
}

/// Some CDNs return JPEG metadata even for a playable MP4. Never infer a
/// movie just from an image URL or from "ftyp" (HEIF/AVIF use it too).
enum DirectMP4Probe {
    static func hasVideoHeader(_ prefix: Data) -> Bool {
        guard prefix.count >= 24 else { return false }
        let size = prefix.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard size >= 16, size.isMultiple(of: 4), size <= prefix.count - 8,
              prefix.dropFirst(4).starts(with: "ftyp".utf8) else { return false }
        func tag(_ offset: Int) -> String {
            String(decoding: prefix.dropFirst(offset).prefix(4), as: UTF8.self)
        }
        let nextSize = prefix.dropFirst(size).prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard nextSize >= 8, ["isom", "iso2", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V "].contains(tag(8)),
              ["free", "skip", "moov", "mdat", "wide"].contains(tag(size + 4)) else { return false }
        return true
    }

    static func isImagePath(_ url: URL) -> Bool {
        ["image", "jpg", "jpeg", "png", "webp"].contains(url.pathExtension.lowercased())
    }

    @MainActor static func verify(_ context: VideoPlaybackRequestContext) async -> Bool {
        let loader = VideoRangeLoader(context: context, resourceTimeout: 4)
        defer { loader.stop() }
        guard let (prefix, info) = try? await loader.read(0..<4096, probing: true),
              info.mimeType?.hasPrefix("image/") == true else { return false }
        return hasVideoHeader(prefix)
    }
}

@MainActor enum ProgressiveVideoPlaybackBridge {
    nonisolated static let cacheBlockSize = ProgressiveVideoCache.chunkSize
    private static var key: UInt8 = 0
    private static var downloadKey: UInt8 = 0
    private final class Lease: Sendable {
        let cache: ProgressiveVideoCache
        let server: TorrentStreamServer
        init(cache: ProgressiveVideoCache, server: TorrentStreamServer) { self.cache = cache; self.server = server }
        deinit { server.stop(); let cache = cache; Task { await cache.stop() } }
    }

    static func transfer(for asset: AVURLAsset) -> VideoPlaybackTransfer? {
        (objc_getAssociatedObject(asset, &key) as? Lease)?.cache.transfer
            ?? objc_getAssociatedObject(asset, &downloadKey) as? VideoPlaybackTransfer
    }

    static func associateDownloadTransfer(_ transfer: VideoPlaybackTransfer, with asset: AVURLAsset) {
        objc_setAssociatedObject(asset, &downloadKey, transfer, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private static func probe(_ network: VideoRangeLoader) async throws -> (Data, VideoRangeLoader.Info) {
        do {
            return try await network.read(0..<4_096, probing: true)
        } catch let error as URLError where error.code == .timedOut {
            throw error
        } catch {
            // Some servers only accept a one-byte probe.
            try Task.checkCancellation()
            return try await network.read(0..<1, probing: true)
        }
    }

    static func asset(for resource: WebMediaResource, context: VideoPlaybackRequestContext,
                      opening: WebVideoOpening? = nil, files: WebVideoPreloadFiles? = nil) async -> AVURLAsset? {
        guard resource.kind == .video, resource.delivery == .direct, VideoLoadingStatus.isOnline(resource.url) else { return nil }
        let network = VideoRangeLoader(context: context)
        do {
            let (prefix, info): (Data, VideoRangeLoader.Info)
            var openingBytes: Data?
            var openingTail: Data?
            if case .progressive(let bytes, let metadata, let tail) = opening {
                if !tail.isEmpty { openingTail = tail }
                prefix = Data(bytes.prefix(4096))
                info = metadata
                openingBytes = bytes
            } else {
                (prefix, info) = try await probe(network)
            }
            let fileExtension: String
            switch info.mimeType {
            case "video/mp4", "application/mp4": fileExtension = "mp4"
            case "video/quicktime": fileExtension = "mov"
            case "video/x-matroska", "video/matroska": fileExtension = "mkv"
            case "video/webm": fileExtension = "webm"
            case "video/x-msvideo": fileExtension = "avi"
            case "video/x-flv": fileExtension = "flv"
            case "video/x-ms-wmv": fileExtension = "wmv"
            case let mime? where mime.hasPrefix("image/") && DirectMP4Probe.hasVideoHeader(prefix):
                // A CDN may timestamp individual ranges differently. Without a
                // strong ETag, stream directly instead of merging those ranges.
                if #available(iOS 17, *), openingBytes == nil, info.version?.hasPrefix("\"") != true {
                    network.stop()
                    var options: [String: Any] = [AVURLAssetHTTPUserAgentKey: context.userAgent,
                                                  AVURLAssetOverrideMIMETypeKey: "video/mp4"]
                    if !context.cookies.isEmpty { options[AVURLAssetHTTPCookiesKey] = context.cookies }
                    return AVURLAsset(url: resource.url, options: options)
                }
                fileExtension = "mp4"
            case "application/octet-stream", nil:
                fileExtension = openingBytes == nil ? resource.url.pathExtension.lowercased() : "mp4"
                guard TorrentMediaFile.extensions.contains(fileExtension),
                      FilePresentation.kind(forFileExtension: fileExtension) == .video else {
                    throw URLError(.unsupportedURL)
                }
            default: throw URLError(.unsupportedURL)
            }
            try Task.checkCancellation()
            // Some CDNs timestamp each stored range independently. If those dates
            // differ, a sparse cache would reject the rest of the file after the
            // first block. Let AVPlayer open the original URL before playback starts.
            let prepared = await files?.seal()
            if info.usesModificationDate, openingBytes == nil, info.length > ProgressiveVideoCache.chunkSize {
                let (_, tail) = try await network.read((info.length - 1)..<info.length, probing: true)
                guard tail.length == info.length, tail.usesModificationDate, tail.version == info.version else {
                    throw URLError(.badServerResponse)
                }
                try Task.checkCancellation()
            }
            let cache = try ProgressiveVideoCache(total: info.length, version: info.version, network: network, context: context,
                                                  mp4Prefix: fileExtension == "mp4" ? prefix : Data(), openingBytes: openingBytes,
                                                  openingTail: openingTail, prepared: prepared)
            let server = try await TorrentStreamServer.start(size: info.length, name: "video." + fileExtension) { [weak cache] offset, count in
                guard let cache else { throw CancellationError() }
                return try await cache.read(offset: offset, count: count)
            }
            let asset = AVURLAsset(url: server.url)
            objc_setAssociatedObject(asset, &key, Lease(cache: cache, server: server), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return asset
        } catch {
            network.stop()
            return nil
        }
    }
}
