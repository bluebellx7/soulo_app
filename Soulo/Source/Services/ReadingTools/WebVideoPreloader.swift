import AVFoundation
import Combine
import Network
import WebKit

/// No playback or audio session until the user taps. Only completed media is shared.
enum WebVideoOpening: Sendable {
    struct Part: Sendable {
        let url: URL
        let start: Double
        let end: Double
    }

    struct Segment: Sendable {
        let url: URL
        let file: URL
        let directory: VideoPlaybackCacheDirectory
        let validUntil: ContinuousClock.Instant
        var encrypted = false
        var parts: [Part] = []
        var index = 0
        var neighbor: URL?

        var next: Part? { parts.indices.contains(index + 1) ? parts[index + 1] : nil }
        var coverage: [Double] {
            guard parts.indices.contains(index), let last = parts.last else { return [] }
            return [parts[index].start, neighbor == nil ? parts[index].end : next?.end ?? parts[index].end, last.end]
        }
    }

    /// A tap may beat the first segment. Transfer the request itself, never
    /// expose the partial file, and let playback retry if validation fails.
    struct PendingSegment: Sendable {
        let url: URL
        let directory: VideoPlaybackCacheDirectory
        let encrypted: Bool
        let task: Task<Segment, Error>
    }

    case progressive(Data, VideoRangeLoader.Info, tail: Data)
    case hls(playlist: String, segment: Segment?, validUntil: ContinuousClock.Instant? = nil)

    static let rangeSize = 2 * 1024 * 1024
    static let playlistLimit = WebMediaManifestCache.maximumBytes

    static func allows(_ url: URL) -> Bool {
        (url.port == nil || url.port == 443) && publicHTTPS(url)
    }

    private static func publicHTTPS(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              BrowserHandoff.eligibleURL(url, isPrivate: false) != nil,
              let host = url.host, !host.hasSuffix("."), inet_addr(host) == INADDR_NONE else { return false }
        return true
    }

    static func configure(_ config: URLSessionConfiguration) {
        config.allowsCellularAccess = false
        config.allowsConstrainedNetworkAccess = false
        config.allowsExpensiveNetworkAccess = false
        config.networkServiceType = .background
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 30
        config.httpMaximumConnectionsPerHost = 1
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
    }

    /// Never extend explicit server freshness or retain data beyond this viewing session.
    static func freshUntil(_ response: HTTPURLResponse, now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
        let control = (response.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased()
        var seconds = 7200
        for part in control.split(separator: ",") {
            let field = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if field.first == "no-store" || field.first == "no-cache" { return nil }
            if field.first == "max-age" {
                guard field.count == 2, let maxAge = Int(field[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))),
                      let age = Int(response.value(forHTTPHeaderField: "Age") ?? "0"), age >= 0, maxAge > age else { return nil }
                seconds = min(seconds, maxAge - age)
            }
        }
        if !control.contains("max-age"), let expires = response.value(forHTTPHeaderField: "Expires") {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
            guard let date = formatter.date(from: expires), date.timeIntervalSinceNow > 1 else { return nil }
            seconds = min(seconds, Int(date.timeIntervalSinceNow))
        }
        return now.advanced(by: .seconds(seconds))
    }

    var hasMedia: Bool {
        switch self {
        case .progressive: return true
        case .hls(_, let segment, _): return segment != nil
        }
    }

    func deadline(forContinuousPlayback: Bool, now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant {
        let maximum = now.advanced(by: .seconds(forContinuousPlayback ? 7200 : 30))
        switch self {
        case .progressive(_, let info, _): return min(maximum, info.validUntil ?? maximum)
        case .hls(_, _, let expiry): return min(maximum, expiry ?? maximum)
        }
    }

    static func safeSegment(_ segment: URL, base: URL) -> Bool {
        segment.host == base.host && segment.port == base.port && segment.scheme == base.scheme &&
            segment.user == nil && segment.password == nil && segment.query == nil && segment.fragment == nil &&
            segment.pathExtension.lowercased() == "ts"
    }

    static func segmentFile(_ target: URL, loader: VideoRangeLoader,
                            directory: VideoPlaybackCacheDirectory, encrypted: Bool = false) async throws -> Segment {
        let url = directory.url.appendingPathComponent(UUID().uuidString + ".ts")
        guard directory.hasPreloadHeadroom, FileManager.default.createFile(atPath: url.path, contents: nil)
        else { throw CocoaError(.fileWriteOutOfSpace) }
        do {
            let file = try FileHandle(forUpdating: url)
            defer { try? file.close() }
            let info = try await loader.streamWhole(target, into: file, directory: directory)
            let count = try file.offset()
            try file.seek(toOffset: 0)
            guard let expiry = info.validUntil, expiry > .now, count >= 564 else { throw URLError(.cannotDecodeContentData) }
            if encrypted {
                // Keep the original bytes. Only the native player processes the key during playback.
                guard info.length == count, count.isMultiple(of: 16),
                      ["video/mp2t", "application/octet-stream"].contains(info.mimeType?.lowercased() ?? "")
                else { throw URLError(.cannotDecodeContentData) }
            } else {
                guard count.isMultiple(of: 188), let head = try file.read(upToCount: 564), head.count == 564,
                      head[0] == 0x47, head[188] == 0x47, head[376] == 0x47 else { throw URLError(.cannotDecodeContentData) }
            }
            try Task.checkCancellation()
            return Segment(url: target, file: url, directory: directory, validUntil: expiry, encrypted: encrypted)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    // A non-fast-start MP4 puts its sample tables after mdat. Read that
    // index before reporting readiness, not during the fullscreen transition.
    private static func mp4(_ loader: VideoRangeLoader) async throws -> Self? {
        // Retry a transient network failure once per opening, preserving
        // completed ranges. Never retry a response rejected by validation.
        var retried = false
        func readRange(_ range: Range<Int64>) async throws -> (Data, VideoRangeLoader.Info) {
            do {
                return try await loader.read(range)
            } catch let error as URLError where !retried && (error.code == .timedOut || error.code == .networkConnectionLost) {
                retried = true
                try await Task.sleep(for: .milliseconds(400))
                return try await loader.read(range)
            }
        }
        var (prefix, info) = try await readRange(0..<Int64(rangeSize))
        let image = info.mimeType?.hasPrefix("image/") == true
        guard DirectMP4Probe.hasVideoHeader(prefix),
              image || ["video/mp4", "application/mp4", "application/octet-stream", "video/quicktime"].contains(info.mimeType ?? ""),
              prefix.count == min(Int64(rangeSize), info.length) else { return nil }
        // Image CDNs may timestamp ranges independently. Retain AVPlayer's
        // direct path unless we can check the version across the file.
        guard !image || info.length == prefix.count || info.usesModificationDate || info.version?.hasPrefix("\"") == true else { return nil }
        let block = ProgressiveVideoPlaybackBridge.cacheBlockSize
        let indexWindow: Int64 = 12 * 1024 * 1024
        var tail = Data()
        func extra(_ range: Range<Int64>) async throws -> Data {
            var data = Data()
            var offset = range.lowerBound
            while offset < range.upperBound {
                let end = offset + min(Int64(rangeSize), range.upperBound - offset)
                let (bytes, part) = try await readRange(offset..<end)
                guard part.length == info.length, part.version == info.version, part.mimeType == info.mimeType,
                      part.usesModificationDate == info.usesModificationDate, bytes.count == end - offset,
                      let fresh = part.validUntil else { throw URLError(.badServerResponse) }
                info.validUntil = min(info.validUntil ?? fresh, fresh)
                data.append(bytes)
                offset = end
            }
            return data
        }
        var offset: Int64 = 0
        var indexed = false
        for _ in 0..<32 {
            guard offset <= info.length - 8 else { return nil }
            let start = Int(offset)
            let bytes: Data
            let i: Int
            if start <= prefix.count - 8 {
                bytes = prefix
                i = start
            } else {
                let aligned = offset / block * block
                guard aligned >= prefix.count, info.length - aligned <= indexWindow else { return nil }
                if tail.isEmpty { tail = try await extra(aligned..<info.length) }
                bytes = tail
                i = start - (Int(info.length) - tail.count)
            }
            let size = bytes[i..<i+4].reduce(Int64(0)) { ($0 << 8) | Int64($1) }
            guard size >= 8, size <= info.length - offset else { return nil }
            let type = String(decoding: bytes[i+4..<i+8], as: UTF8.self)
            offset += size
            if type == "moov" {
                if tail.isEmpty, offset > Int64(prefix.count) - block {
                    guard offset <= indexWindow else { return nil }
                    let end = min(info.length, ((offset + block - 1) / block + 1) * block)
                    prefix.append(try await extra(Int64(prefix.count)..<end))
                }
                indexed = true
                break
            }
            guard ["ftyp", "free", "skip", "wide", "mdat"].contains(type) else { return nil }
        }
        guard indexed else { return nil }
        if tail.isEmpty, info.usesModificationDate, prefix.count < info.length {
            _ = try await extra((info.length - 1)..<info.length)
        }
        return .progressive(prefix, info, tail: tail)
    }

    static func read(_ context: VideoPlaybackRequestContext, delivery: WebMediaResource.Delivery,
                     position: Double, visible: Bool = false,
                     onStart: (@MainActor @Sendable (Self, PendingSegment) -> Void)? = nil) async throws -> Self? {
        let loader = VideoRangeLoader(context: context, speculative: true, visibleOpening: visible && delivery == .hls)
        defer { loader.stop() }
        if delivery == .direct { return try await mp4(loader) }
        guard delivery == .hls else { return nil }
        let url = context.url
        let text: String
        var expiry: ContinuousClock.Instant
        if let capture = context.manifests[url] {
            guard capture.utf8.count <= playlistLimit else { return nil }
            text = capture
            expiry = .now.advanced(by: .seconds(url.query == nil ? 7200 : 30))
        } else {
            guard url.query == nil, url.pathExtension.lowercased() == "m3u8" else { return nil }
            let (data, info) = try await loader.readWhole(url, limit: playlistLimit)
            guard let playlist = String(data: data, encoding: .utf8), let until = info.validUntil else { return nil }
            text = playlist
            expiry = until
        }
        guard let plan = playlistPlan(in: text, base: url, at: position, captured: context.manifests[url] != nil) else { return nil }
        // A playlist can contain short-lived signed links even when its own URL is stable.
        if text.contains("?") { expiry = min(expiry, .now.advanced(by: .seconds(30))) }
        let manifest = Self.hls(playlist: text, segment: nil, validUntil: expiry)
        guard let dir = try? VideoPlaybackCacheDirectory(reserving: 0, extraHeadroom: VideoPlaybackCacheDirectory.preloadReserve)
        else { return manifest }
        try Task.checkCancellation()
        let started = ContinuousClock.now
        var loaded: Segment
        if let onStart {
            let task = Task {
                var first = try await segmentFile(plan.segment, loader: loader, directory: dir, encrypted: plan.encrypted)
                first.parts = plan.parts
                first.index = plan.index
                return first
            }
            let pending = PendingSegment(url: plan.segment, directory: dir, encrypted: plan.encrypted, task: task)
            await onStart(manifest, pending)
            guard let result = try? await task.value else { return manifest }
            loaded = result
            try Task.checkCancellation()
            // The page keeps playing during the request. Near a boundary, make the
            // next segment available to the decoder too, using the same connection.
            let remaining = plan.parts[plan.index].end - position
            if visible, let next = loaded.next, next.url != loaded.url,
               started.duration(to: .now) + .seconds(2) >= .seconds(remaining) {
                expiry = min(expiry, loaded.validUntil)
                let following = Task { try await segmentFile(next.url, loader: loader, directory: dir, encrypted: plan.encrypted) }
                let inProgress = PendingSegment(url: next.url, directory: dir, encrypted: plan.encrypted, task: following)
                await onStart(.hls(playlist: text, segment: loaded, validUntil: expiry), inProgress)
                if let adjacent = try? await following.value {
                    loaded.neighbor = adjacent.file
                    expiry = min(expiry, adjacent.validUntil)
                }
            }
        } else {
            guard let result = try? await segmentFile(plan.segment, loader: loader, directory: dir, encrypted: plan.encrypted)
            else { return manifest }
            loaded = result
            loaded.parts = plan.parts
            loaded.index = plan.index
        }
        return .hls(playlist: text, segment: loaded, validUntil: min(expiry, loaded.validUntil))
    }

    // Leave the active player's cache and server with the decoder. Preserve
    // only the validated opening for a quick return on this page. A hard link
    // survives disposal of the player's temporary directory without copying bytes.
    func forReentry() async -> Self? {
        switch self {
        case .progressive:
            return self
        case .hls(let text, let first?, let expiry):
            guard !text.contains("?"), !Task.isCancelled,
                  let dir = try? VideoPlaybackCacheDirectory(reserving: 0, extraHeadroom: VideoPlaybackCacheDirectory.preloadReserve)
            else { return nil }
            let file = dir.url.appendingPathComponent("opening.ts")
            var replay = Segment(url: first.url, file: file, directory: dir, validUntil: first.validUntil,
                                 encrypted: first.encrypted, parts: first.parts, index: first.index)
            do {
                try FileManager.default.linkItem(at: first.file, to: file)
                if let neighbor = first.neighbor {
                    let adjacent = dir.url.appendingPathComponent("adjacent.ts")
                    try FileManager.default.linkItem(at: neighbor, to: adjacent)
                    replay.neighbor = adjacent
                }
            } catch { return nil }
            return .hls(playlist: text, segment: replay, validUntil: expiry)
        default: return nil
        }
    }

    func covers(position: Double) -> Bool {
        switch self {
        case .progressive: return true
        case .hls(_, let first?, _):
            let range = first.coverage
            return range.count == 3 && range[0] <= position && position < range[1]
        default: return false
        }
    }

    static func candidate(in text: String, base: URL, at position: Double) -> URL? {
        playlistPlan(in: text, base: base, at: position)?.segment
    }

    /// Standalone VOD only. A separate delivery host is common, but a second origin
    /// within the segment list can indicate an ad break or a different rendition.
    static func playlistPlan(in text: String, base: URL, at position: Double, captured: Bool = false) -> (segment: URL, encrypted: Bool, parts: [Part], index: Int)? {
        guard position.isFinite, position >= 0, text.hasPrefix("#EXTM3U"), text.contains("#EXT-X-ENDLIST"),
              !["#EXT-X-STREAM-INF", "#EXT-X-SESSION-KEY", "#EXT-X-BYTERANGE", "#EXT-X-MAP",
                "#EXT-X-GAP", "#EXT-X-DISCONTINUITY", "#EXT-X-PART", "#EXT-X-MEDIA:", "#EXT-X-I-FRAME",
                "#EXT-X-DEFINE", "#EXT-X-PRELOAD-HINT"].contains(where: text.contains) else { return nil }
        var end = 0.0
        var encrypted = false, pending = false, ended = false
        var origin: URL?, selected: Int?
        var parts: [Part] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line == "#EXT-X-ENDLIST" { ended = true; continue }
            if line.hasPrefix("#EXT-X-KEY") {
                guard !encrypted, origin == nil, !ended, line.hasPrefix("#EXT-X-KEY:") else { return nil }
                let attributes = AuthenticatedHLSDownloadService.attributes(line)
                guard attributes["METHOD"] == "AES-128", (attributes["KEYFORMAT"] ?? "identity") == "identity",
                      let uri = attributes["URI"], !uri.isEmpty, line.contains("URI=\"\(uri)\""),
                      let key = URL(string: uri, relativeTo: base)?.absoluteURL,
                      key.scheme == base.scheme, key.host == base.host, key.port == base.port,
                      key.user == nil, key.password == nil, key.query == nil, key.fragment == nil else { return nil }
                encrypted = true
            } else if line.hasPrefix("#EXTINF:") {
                guard !pending, !ended, let length = Double(line.dropFirst(8).prefix { $0 != "," }),
                      length.isFinite, length > 0 else { return nil }
                pending = true
                end += length
            } else if !line.hasPrefix("#") {
                guard pending, !ended, let url = URL(string: line, relativeTo: base)?.absoluteURL else { return nil }
                if origin == nil {
                    // Some players use a dedicated HTTPS port for all segments. Only
                    // trust that port in the exact playlist observed by this tab.
                    let capturedCDN = captured && publicHTTPS(url) && (1...65535).contains(url.port ?? 443)
                    guard safeSegment(url, base: base) || (allows(base) && (allows(url) || capturedCDN)) else { return nil }
                    origin = url
                }
                guard safeSegment(url, base: origin ?? base) else { return nil }
                guard end.isFinite, parts.count < 9998 else { return nil }
                if selected == nil && position < end { selected = parts.count }
                parts.append(Part(url: url, start: parts.last?.end ?? 0, end: end))
                pending = false
            }
        }
        guard let selected, ended, !pending else { return nil }
        return (parts[selected].url, encrypted, parts, selected)
    }
}

/// A single writer for the current video or next episode. The decoder takes ownership of the
/// same directory, including on a mid-request handoff. Never wait for the CDN.
actor WebVideoPreloadFiles {
    struct Snapshot: Sendable {
        let directory: VideoPlaybackCacheDirectory
        var byteCount: Int64 = 0
        var segments: [URL: URL] = [:]
    }

    private var stored: Snapshot?
    private var sealed = false
    private var expiry: ContinuousClock.Instant = .now.advanced(by: .seconds(7200))

    func seal() -> Snapshot? {
        guard !sealed else { return nil }
        sealed = true
        defer { stored = nil }
        return ContinuousClock.now < expiry ? stored : nil
    }

    func fill(_ opening: WebVideoOpening, context: VideoPlaybackRequestContext,
              until deadline: ContinuousClock.Instant, progress: (@MainActor @Sendable (Double) -> Void)? = nil) async throws {
        guard !sealed, !Task.isCancelled, opening.hasMedia,
              deadline > .now.advanced(by: .seconds(30)) else { return }
        expiry = min(expiry, deadline)
        let loader = VideoRangeLoader(context: context, speculative: true)
        defer { loader.stop() }
        switch opening {
        case .progressive(let prefix, let info, let tail):
            let bodyEnd = info.length - Int64(tail.count)
            guard bodyEnd > prefix.count else { return }
            if stored == nil {
                let dir = try VideoPlaybackCacheDirectory(reserving: info.length, extraHeadroom: VideoPlaybackCacheDirectory.preloadReserve)
                try prefix.write(to: dir.url.appendingPathComponent("media"))
                dir.didWriteReservedBytes(Int64(prefix.count))
                stored = Snapshot(directory: dir, byteCount: Int64(prefix.count))
            }
            guard let dir = stored?.directory else { return }
            let file = try FileHandle(forWritingTo: dir.url.appendingPathComponent("media"))
            defer { try? file.close() }
            while let offset = stored?.byteCount, offset < bodyEnd {
                try checkSpace(dir)
                let end = offset + min(Int64(WebVideoOpening.rangeSize), bodyEnd - offset)
                let (data, part) = try await loader.read(offset..<end)
                try checkSpace(dir)
                guard data.count == end - offset, info.version == part.version, info.mimeType == part.mimeType,
                      info.length == part.length, let fresh = part.validUntil, fresh > .now else { return }
                expiry = min(expiry, fresh)
                try file.seek(toOffset: UInt64(offset))
                try file.write(contentsOf: data)
                stored?.byteCount = end
                dir.didWriteReservedBytes(Int64(data.count))
            }
        case .hls(_, let first?, _):
            guard context.url.query == nil, first.parts.indices.contains(first.index) else { return }
            let dir = first.directory
            if stored == nil { stored = Snapshot(directory: dir) }
            // The playlist was validated in full before the initial request.
            let parts = first.parts
            for part in parts.dropFirst(first.index + 1) + parts.prefix(first.index) {
                if part.url == first.url || stored?.segments[part.url] != nil { continue }
                if first.neighbor != nil && part.url == first.next?.url { continue }
                try checkSpace(dir)
                let segment = try await WebVideoOpening.segmentFile(part.url, loader: loader, directory: dir, encrypted: first.encrypted)
                try checkSpace(dir)
                expiry = min(expiry, segment.validUntil)
                stored?.segments[part.url] = segment.file
                if part.end > parts[first.index].end { await progress?(part.end) }
            }
        default: return
        }
    }

    private func checkSpace(_ directory: VideoPlaybackCacheDirectory) throws {
        try Task.checkCancellation()
        guard !sealed, ContinuousClock.now < expiry, directory.hasPreloadHeadroom else { throw CancellationError() }
    }
}

@MainActor final class WebVideoPreloader {
    static let shared = WebVideoPreloader()
    static func discard(on view: WKWebView?) {
        guard VideoPlaybackPreferences.preloadsVideo(), let view else { return }
        shared.cancel(on: view)
        if shared.returnView === view { shared.forgetReturn() }
    }
    private var observers = Set<AnyCancellable>()
    private weak var owner: WKWebView?
    private var work: Task<Void, Never>?
    private var nextID: UUID?
    private var filling: Task<Void, Never>?
    private var inactive = false
    private var indicator: (frame: WKFrameInfo, id: String, source: String)?
    private var inlineToken: String?
    private var configuredIndicator: ((Bool) -> Void)?
    private var lastAttempt: (url: URL, time: ContinuousClock.Instant)?
    private var ready: Entry?
    private var loading: Entry?

    private weak var returnView: WKWebView?
    private var returnTarget: (page: URL, frame: WKFrameInfo, token: String)?
    private var returnSeed: Entry?
    private var returnTask: Task<Void, Never>?

    private func forgetReturn() {
        returnView = nil
        returnTarget = nil
        returnTask?.cancel()
        returnTask = nil
        returnSeed = nil
    }

    private func reset() {
        clear()
        forgetReturn()
    }

    // Dismissal does not necessarily fire a DOM playing/metadata event.
    func willPresent(in view: WKWebView, frame: WKFrameInfo, token: String) {
        if returnView !== view { forgetReturn() }
        guard let page = view.url, eligible(view, forNext: false) else { return }
        returnView = view
        returnTarget = (page, frame, token)
    }

    func didDismiss(in view: WKWebView?) {
        guard let view, view === returnView, let target = returnTarget else { return }
        returnTarget = nil
        guard view.url == target.page, !view.isLoading, eligible(view, forNext: false) else { forgetReturn(); return }
        if owner === view, nextID != nil { clear() }
        inline(in: view, frame: target.frame, token: target.token, explicit: false, returning: true)
    }

    private func rememberOpening(_ entry: Entry, in view: WKWebView) {
        forgetReturn()
        guard entry.context.url.query == nil, entry.opening.hasMedia || entry.pending != nil else { return }
        returnView = view
        let deadline = min(entry.expires, ContinuousClock.now.advanced(by: .seconds(30)))
        // Retain only the validated opening. A request handed to the player
        // before the icon turned green can still finish during this session.
        returnTask = Task { [opening = entry.opening, pending = entry.pending, context = entry.context, page = entry.page] in
            let completed: WebVideoOpening
            if let pending, case .hls(let text, nil, _) = opening {
                guard let first = try? await pending.task.value, !Task.isCancelled else { return }
                completed = .hls(playlist: text, segment: first, validUntil: min(first.validUntil, deadline))
            } else { completed = opening }
            let expires = min(deadline, completed.deadline(forContinuousPlayback: false))
            guard expires > .now, let seed = await completed.forReentry(), !Task.isCancelled, expires > .now else { return }
            returnSeed = Entry(page: page, context: context, opening: seed, expires: expires, returning: true)
            try? await Task.sleep(until: expires, clock: .continuous)
            if !Task.isCancelled { returnSeed = nil }
        }
    }

    struct Entry {
        let page: URL
        let context: VideoPlaybackRequestContext
        let opening: WebVideoOpening
        let expires: ContinuousClock.Instant
        var files: WebVideoPreloadFiles?
        var hlsAsset: AVURLAsset?
        var pending: WebVideoOpening.PendingSegment?
        var detectsAdRanges = false
        var returning = false

        @MainActor func matches(_ request: VideoPlaybackRequestContext, page: URL?) -> Bool {
            guard ContinuousClock.now < expires, self.page == page, context.url == request.url,
                  context.referrer == request.referrer, context.omitsReferrer == request.omitsReferrer,
                  context.userAgent == request.userAgent,
                  context.manifests[request.url] == request.manifests[request.url] else { return false }
            return context.resourceRequest(for: request.url, referrer: context.referrer).allHTTPHeaderFields
                == request.resourceRequest(for: request.url, referrer: request.referrer).allHTTPHeaderFields
        }
    }

    private init() {
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .sink { [weak self] _ in self?.reset() }.store(in: &observers)
        center.publisher(for: UIApplication.willResignActiveNotification).sink { [weak self] _ in
            guard let self else { return }
            inactive = true
            forgetReturn()
            if ready?.returning == true { clear() }
            if ready == nil { clear(); lastAttempt = nil }
            else { pauseFill() }
        }.store(in: &observers)
        center.publisher(for: UIApplication.didBecomeActiveNotification).sink { [weak self] _ in
            guard let self else { return }
            inactive = false
            if indicator != nil || configuredIndicator != nil { startFill() }
        }.store(in: &observers)
        BrowserResourcePolicy.shared.$allowsSpeculation.filter { !$0 }
            .sink { [weak self] _ in self?.reset() }.store(in: &observers)
        DownloadManagerService.shared.transferBecameActive.sink { [weak self] _ in self?.reset() }.store(in: &observers)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                if self?.work != nil || self?.returnView != nil, !VideoPlaybackPreferences.preloadsVideo() { self?.reset() }
            }.store(in: &observers)
    }

    nonisolated static func suitable(_ path: NWPath) -> Bool {
        path.status == .satisfied && !path.isConstrained && !path.isExpensive
            && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
    }

    private func eligible(_ view: WKWebView, forNext: Bool) -> Bool {
        VideoPlaybackPreferences.preloadsVideo() && BrowserResourcePolicy.shared.allowsSpeculation
            && view.configuration.websiteDataStore.isPersistent && !UserDefaults.standard.bool(forKey: "is_incognito")
            && !inactive && UIApplication.shared.applicationState == .active
            && (forNext || view.window?.windowScene?.activationState == .foregroundActive)
            && !DownloadManagerService.shared.hasRecentTransfer()
    }

    private func startFill() {
        guard filling == nil, !inactive, let ready, let files = ready.files,
              let owner, eligible(owner, forNext: nextID != nil) else { return }
        filling = Task(priority: .background) { [weak owner] in
            let monitor = NWPathMonitor()
            monitor.start(queue: .global(qos: .utility))
            defer { monitor.cancel() }
            try? await Task.sleep(for: .milliseconds(400))
            guard let owner, !Task.isCancelled else { return }
            let request = await VideoPlaybackRequestContext.load(url: ready.context.url,
                pageURL: ready.context.referrer, webView: owner)
            guard !Task.isCancelled else { return }
            guard ready.matches(request, page: owner.url) else { clear(); return }
            if let indicator {
                let canContinue = try? await owner.callAsyncJavaScript(
                    "return window.__souloVideoOrientation?.canContinuePreload(id) === true;",
                    arguments: ["id": indicator.id], in: indicator.frame, contentWorld: WebVideoOrientationRuntime.world)
                guard !Task.isCancelled else { return }
                guard canContinue as? Bool == true else { filling = nil; return }
            }
            guard !Task.isCancelled, eligible(owner, forNext: nextID != nil), Self.suitable(monitor.currentPath),
                  owner.url == ready.page else { return }
            let mark = indicator
            try? await files.fill(ready.opening, context: ready.context, until: ready.expires) { [self] end in
                guard let mark, self.indicator?.id == mark.id, !Task.isCancelled else { return }
                owner.callAsyncJavaScript("window.__souloVideoOrientation?.extendPreload(id,end);",
                    arguments: ["id": mark.id, "end": end], in: mark.frame, in: WebVideoOrientationRuntime.world, completionHandler: nil)
            }
        }
    }

    private func pauseFill() {
        filling?.cancel()
        filling = nil
    }

    private func showIndicator(_ on: Bool) {
        guard let indicator, let owner, let inlineToken else { return }
        var coverage: [Double] = []
        if case .hls(_, let first?, _) = ready?.opening { coverage = first.coverage }
        owner.callAsyncJavaScript(
            "return window.__souloVideoOrientation?.setPreloaded(token,src,id,on,coverage);",
            arguments: ["token": inlineToken, "src": indicator.source, "id": indicator.id, "on": on, "coverage": coverage],
            in: indicator.frame, in: WebVideoOrientationRuntime.world) { [weak self, id = indicator.id] result in
                guard on, self?.indicator?.id == id else { return }
                if (try? result.get() as? Bool) != true { self?.clear() }
            }
    }

    private func clear() {
        showIndicator(false)
        indicator = nil
        configuredIndicator?(false)
        configuredIndicator = nil
        pauseFill()
        nextID = nil
        work?.cancel()
        work = nil
        ready = nil
        loading?.pending?.task.cancel()
        loading = nil
        inlineToken = nil
        owner = nil
    }

    func cancel(on view: WKWebView?, keepReady: Bool = false) {
        guard let view, owner === view else { return }
        // Keep the opening alive while the click resolves the current media.
        // take() checks the page, URL and credentials before transferring it.
        if keepReady, work != nil { pauseFill(); return }
        lastAttempt = nil
        clear()
    }

    func resume(in view: WKWebView?, id: String?) {
        guard let id, id == indicator?.id, owner === view else { return }
        startFill()
    }

    func interrupted(in view: WKWebView?, token: String, id: String?, invalidate: Bool) {
        guard token == inlineToken, id == nil || id == indicator?.id else { return }
        cancel(on: view, keepReady: !invalidate)
    }

    func take(for context: VideoPlaybackRequestContext, in view: WKWebView?) -> Entry? {
        guard let view, owner === view else { return nil }
        defer { clear() }
        guard let ready = ready ?? loading, VideoPlaybackPreferences.preloadsVideo(), view.configuration.websiteDataStore.isPersistent,
              !UserDefaults.standard.bool(forKey: "is_incognito"), ready.returning || !WebMediaManifestCache.hasPlayed(context.url, in: view),
              ready.matches(context, page: view.url) else { return nil }
        loading = nil // The playback bridge now owns cancellation of the request.
        if nextID == nil, inlineToken != nil { rememberOpening(ready, in: view) }
        return ready
    }

    private func schedule(on view: WKWebView, nextID: UUID? = nil, token: String? = nil, frame: WKFrameInfo? = nil, explicit: Bool = false,
                  returning: Bool = false,
                  configured: ((Bool) -> Void)? = nil,
                  resolve: @escaping @MainActor (WKWebView) async -> (WebMediaResource, Double, String?)?) {
        let nextEpisode = nextID != nil
        guard eligible(view, forNext: nextEpisode), let page = view.url, WebVideoOpening.allows(page) else { return }
        if work != nil {
            if nextEpisode, self.nextID == nextID { return }
            if !nextEpisode, self.nextID != nil || (owner === view && (inlineToken == token || !explicit)) { return }
        }
        clear()
        owner = view
        self.nextID = nextID
        inlineToken = token
        work = Task(priority: .utility) { [weak view] in
            defer { if !Task.isCancelled { clear() } }
            do {
                let monitor = NWPathMonitor()
                monitor.start(queue: .global(qos: .utility))
                defer { monitor.cancel() }
                try await Task.sleep(for: nextEpisode ? .milliseconds(650) : .milliseconds(120))
                // The first path update may arrive after the toolbar on a busy launch.
                for _ in 0..<3 where monitor.currentPath.status != .satisfied {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard let view, Self.suitable(monitor.currentPath), eligible(view, forNext: nextEpisode),
                      (!nextEpisode || !view.isLoading), view.url == page,
                      let (resource, position, src) = await resolve(view), !Task.isCancelled,
                      Self.supports(resource, boundInline: src != nil), view.url == page,
                      DownloadManagerService.shared.finishedDownload(for: resource.url) == nil,
                      DownloadManagerService.shared.activeDownload(for: resource.url)?.status != .inProgress else { return }
                if !nextEpisode, !explicit, let lastAttempt, lastAttempt.url == resource.url,
                   lastAttempt.time.duration(to: .now) < .seconds(15) { return }
                let referrer = resource.sourcePageURL ?? (resource.delivery == .direct ? page : nil)
                let context = await VideoPlaybackRequestContext.load(url: resource.url, pageURL: referrer, webView: view)
                try Task.checkCancellation()
                guard eligible(view, forNext: nextEpisode), view.url == page, Self.suitable(monitor.currentPath) else { return }
                let replay = returnView === view && !nextEpisode && src != nil ? returnSeed : nil
                let sameSource = replay?.matches(context, page: page) == true
                var entry: Entry
                if let replay, sameSource, replay.opening.covers(position: position) {
                    try Task.checkCancellation()
                    entry = replay
                    forgetReturn()
                } else {
                    // A capture can be stale after the previous fullscreen session.
                    // Without a matching opening, revalidate before preloading again.
                    let played = WebMediaManifestCache.hasPlayed(resource.url, in: view)
                    guard !played || (returning && resource.delivery == .hls && resource.url.query == nil) else { return }
                    if !nextEpisode { lastAttempt = (resource.url, .now) }
                    var source = context
                    if played && !sameSource { source.manifests[resource.url] = nil }
                    let shortRead = returning || sameSource
                    guard let seed = try await WebVideoOpening.read(source, delivery: resource.delivery, position: position,
                        visible: !nextEpisode, onStart: { [self] manifest, pending in
                            guard !Task.isCancelled else { pending.task.cancel(); return }
                            self.loading = Entry(page: page, context: context, opening: manifest,
                                expires: manifest.deadline(forContinuousPlayback: !shortRead), pending: pending, returning: shortRead)
                        }) else { return }
                    try Task.checkCancellation()
                    loading = nil
                    if sameSource { forgetReturn() }
                    let deadline = seed.deadline(forContinuousPlayback: !shortRead)
                    let extend = seed.hasMedia && deadline > .now.advanced(by: .seconds(30))
                    entry = Entry(page: page, context: context, opening: seed, expires: deadline,
                                  files: extend ? WebVideoPreloadFiles() : nil, returning: shortRead)
                }
                monitor.cancel()
                let opening = entry.opening, expires = entry.expires
                guard !Task.isCancelled, eligible(view, forNext: nextEpisode), view.url == page, expires > .now else { return }
                if case .hls(_, .some, _) = opening {
                    // Build the actual fullscreen asset now. No decoder, media
                    // session or key request until the user chooses to play.
                    entry.detectsAdRanges = VideoPlaybackPreferences.skipsHLSAds()
                    guard let asset = await HLSPlaybackBridge.playbackAsset(for: resource, context: context,
                        cacheForPlayback: true, detectsAdRanges: entry.detectsAdRanges, opening: opening),
                        HLSPlaybackBridge.usesLocalBridge(asset), !Task.isCancelled, expires > .now,
                        eligible(view, forNext: nextEpisode), view.url == page else { return }
                    entry.hlsAsset = asset
                }
                ready = entry
                lastAttempt = nil
                if let configured, opening.hasMedia {
                    configuredIndicator = configured
                    configured(true)
                } else if let frame, let src, opening.hasMedia {
                    indicator = (frame, UUID().uuidString, src)
                    showIndicator(true)
                }
                if !nextEpisode, opening.hasMedia { startFill() }
                try await Task.sleep(until: expires, clock: .continuous)
            } catch { /* A speculative miss never changes playback or its error state. */ }
        }
    }

    static func supports(_ resource: WebMediaResource, boundInline: Bool = false) -> Bool {
        guard resource.kind == .video, resource.companionAudioURL == nil, WebVideoOpening.allows(resource.url) else { return false }
        switch resource.delivery {
        case .direct:
            let url = resource.url
            // Only the exact visible video element may supply an opaque CDN
            // path. Its range response and MP4 structure are verified before use.
            return boundInline || (url.query == nil && ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()))
        case .hls: return true
        default: return false
        }
    }
}

extension WebVideoPreloader {
    func configured(_ resource: WebMediaResource, in view: WKWebView, placement: String,
                    indicator: @escaping (Bool) -> Void) {
        // A configuration-only player has no bound DOM source. Only accept
        // stable direct links, as for episodes we have not opened yet.
        guard Self.supports(resource) else { return }
        schedule(on: view, token: placement, configured: indicator) { _ in (resource, 0, nil) }
    }

    func inline(in view: WKWebView, frame: WKFrameInfo, token: String, explicit: Bool, returning: Bool = false) {
        schedule(on: view, token: token, frame: frame, explicit: explicit, returning: returning) { web in
            guard let state = try? await web.callAsyncJavaScript(
                "return window.__souloVideoOrientation?.preloadTarget(token,explicit);",
                arguments: ["token": token, "explicit": explicit], in: frame,
                contentWorld: WebVideoOrientationRuntime.world) as? [String: Any],
                let src = state["src"] as? String, let position = state["position"] as? Double,
                !Task.isCancelled,
                let media = await WebResourceInspectionService.currentVideoResource(webView: web, frame: frame, token: token),
                URL(string: src) == media.url || (src.hasPrefix("blob:") && media.delivery == .hls
                    && WebMediaManifestCache.snapshot(webView: web)[media.url] != nil) else { return nil }
            return (media, position, src)
        }
    }

    static func nextResource(after id: String, in source: WebEpisodeSource, playing: WebMediaResource) -> WebMediaResource? {
        guard !id.isEmpty, let index = source.episodes.firstIndex(where: { $0.id == id }),
              index + 1 < source.episodes.count, let media = source.episodes[index + 1].directMediaResource,
              media.url != playing.url, supports(media),
              media.url.host == playing.url.host || media.url.host == playing.sourcePageURL?.host else { return nil }
        return media
    }

    static func hasHeadroom(elapsed: Double, duration: Double, speed: Double, cache: VideoCacheProgress) -> Bool {
        guard duration.isFinite, elapsed.isFinite, elapsed >= 0, duration > elapsed, speed.isFinite, speed > 0 else { return false }
        let needed = min(duration, elapsed + 30 * speed)
        return cache.timeFractions.contains { $0.lowerBound * duration <= elapsed && $0.upperBound * duration >= needed }
    }

    func follow(_ media: WebMediaResource, context: WebMediaPlaybackContext, view: WKWebView) async {
        let session = MediaSession.shared
        let id = UUID()
        var attempted = false
        defer { if nextID == id { clear() } }
        func canLoad() -> Bool {
            session.webMediaContext === context && session.playing && !session.playbackStalled && !session.showsPlaybackWait
                && session.seekPreview == nil && !session.loop && !session.isVideoAudioMode && session.error == nil
                && Self.hasHeadroom(elapsed: session.elapsed, duration: session.duration, speed: Double(session.rate),
                                    cache: session.soulo?.videoCacheProgress ?? session.videoCacheProgress)
        }
        for await _ in session.$elapsed.combineLatest(session.$playing, session.$playbackStalled).values {
            guard !Task.isCancelled else { break }
            if inactive {
                if nextID != id { attempted = false }
                continue
            }
            if attempted {
                guard nextID == id else { break }
                if ready != nil {
                    if canLoad() { startFill() }
                    else { pauseFill() }
                } else if !canLoad() {
                    clear()
                    attempted = false
                }
                continue
            }
            guard canLoad(), !view.isLoading, eligible(view, forNext: true) else { continue }
            attempted = true
            schedule(on: view, nextID: id) { _ in
                guard canLoad() else { return nil }
                return (media, 0, nil)
            }
        }
    }
}
