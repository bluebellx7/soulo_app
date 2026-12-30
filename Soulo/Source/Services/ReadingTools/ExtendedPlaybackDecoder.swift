import AVFoundation
import SouloDecoder
import UIKit

@MainActor final class ExtendedPlaybackDecoder: PlaybackDecoder {
    private let videoLayer = AVSampleBufferDisplayLayer()
    private let worker = DecoderWorker()
    let sourceURL: URL
    let isHLS: Bool
    private let options: [String: String]
    private var snapshot = DecoderWorker.Snapshot()
    private var active = true
    private var frameBuffer: CVPixelBuffer?
    private(set) var decodedFrameCount = 0
    var onFirstFrame: (() -> Void)?
    var layer: CALayer { videoLayer }

    init(url: URL, context: VideoPlaybackRequestContext?, hls: Bool) {
        sourceURL = url
        isHLS = hls
        videoLayer.videoGravity = .resizeAspect
        videoLayer.isOpaque = true
        options = Self.decoderOptions(url: url, context: context, hls: hls)
        worker.open(url, options: options) { [weak self] snapshot, frame in
            guard let self, self.active else { return }
            if let snapshot { self.snapshot = snapshot }
            if let frame {
                if self.videoLayer.status == .failed { self.videoLayer.flush() }
                if self.videoLayer.isReadyForMoreMediaData {
                    self.videoLayer.enqueue(frame)
                    self.frameBuffer = CMSampleBufferGetImageBuffer(frame)
                    self.decodedFrameCount += 1
                    if self.decodedFrameCount == 1 { self.onFirstFrame?() }
                }
            }
        }
    }

    func makeScrubDecoder() -> ExtendedScrubDecoder {
        ExtendedScrubDecoder(url: sourceURL, options: options)
    }

    static func localHLSScrubDecoder(url: URL, playlist: URL) -> ExtendedScrubDecoder {
        ExtendedScrubDecoder(url: url, options: decoderOptions(url: url, context: nil, hls: true),
                             localPlaylist: playlist)
    }

    static func transportScrubDecoder(file: URL) -> ExtendedScrubDecoder? {
        guard file.isFileURL else { return nil }
        // Preview segments are at most 15 seconds. Decode from the opening
        // keyframe even when a TS file has no seek index or later keyframe.
        return ExtendedScrubDecoder(url: file, options: [
            "demuxer": "lavf", "demuxer-lavf-format": "mpegts", "hr-seek-demuxer-offset": "16",
            "sub-auto": "no", "audio-file-auto": "no", "access-references": "no"
        ])
    }

    private static func decoderOptions(url: URL, context: VideoPlaybackRequestContext?, hls: Bool) -> [String: String] {
        var options: [String: String] = ["tls-verify": "yes"]
        if VideoLoadingStatus.isOnline(url) {
            if let context {
                options["user-agent"] = context.userAgent.filter { $0 != "\r" && $0 != "\n" }
                let request = context.resourceRequest(for: url, referrer: context.referrer)
                if let value = request.value(forHTTPHeaderField: "Referer"), let referrer = URL(string: value),
                   let host = referrer.host, let scheme = referrer.scheme {
                    // FFmpeg reuses custom headers on redirects. Pass only the page origin.
                    var origin = URLComponents()
                    origin.scheme = scheme
                    origin.host = host
                    origin.port = referrer.port
                    options["referrer"] = origin.url?.absoluteString
                }
                let cookies = WebResourceDownloadService.matchingCookies(from: context.cookies, for: url)
                    .filter { !($0.name + $0.value + $0.domain + $0.path).contains { "\r\n;".contains($0) } }
                    .map { cookie in
                        var entry = "\(cookie.name)=\(cookie.value); domain=\(cookie.domain); path=\(cookie.path)"
                        if !cookie.domain.hasPrefix(".") { entry += "; host-only=1" }
                        if cookie.isSecure { entry += "; secure=1" }
                        if let expiry = cookie.expiresDate {
                            let date = DateFormatter()
                            date.locale = Locale(identifier: "en_US_POSIX")
                            date.timeZone = TimeZone(secondsFromGMT: 0)
                            date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                            entry += "; expires=" + date.string(from: expiry)
                        }
                        return entry
                    }.joined(separator: "\n")
                if !cookies.isEmpty { options["stream-lavf-o"] = "cookies=%\(cookies.utf8.count)%\(cookies)" }
            }
            // A site's extensionless endpoint may return a playlist as text/plain.
            if hls { options["demuxer-lavf-format"] = "hls" }
        }
        return options
    }

    var state: PlaybackDecoderState { snapshot.state }
    var currentTime: Double { snapshot.time }
    var duration: Double { snapshot.duration }
    var videoSize: CGSize { snapshot.size }
    var hasVideo: Bool? { snapshot.hasVideo }
    var usesHEVC: Bool { snapshot.usesHEVC }
    var isSeekable: Bool { snapshot.seekable }
    var isPlaying: Bool { state == .playing }
    var loadedRanges: [CMTimeRange] { [] }
    var receivedBytes: Int64? { nil }
    var loadingRate: VideoLoadingStatus? { snapshot.networkRate.map(VideoLoadingStatus.rate) }
    var tracks: [PlaybackDecoderTrack] { snapshot.tracks }
    var rate: Float = 1 {
        didSet { worker.set("speed", String(rate)) }
    }

    func play() { worker.set("pause", "no") }
    func pause() { worker.set("pause", "yes") }
    func seek(to seconds: Double) {
        worker.command(["seek", String(seconds), "absolute+exact"])
    }
    func selectTrack(_ id: String?, kind: PlaybackDecoderTrack.Kind) {
        worker.set(kind == .audio ? "aid" : "sid", id ?? "no")
    }
    func update() {}
    func captureFrame(maximumDimension: CGFloat) async throws -> UIImage {
        guard let frameBuffer else { throw ReadingToolError.unsupported }
        return try VideoFrameImage.make(from: frameBuffer, mirrored: videoLayer.affineTransform().a < 0, maximumDimension: maximumDimension)
    }

    func stop(retaining lease: AnyObject?) {
        active = false
        frameBuffer = nil
        snapshot = .init(state: .failed)
        videoLayer.flushAndRemoveImage()
        worker.stop(retaining: lease)
    }
    deinit { worker.stop(retaining: nil) }
}

/// One muted, paused decoder for a drag. No playback surface, audio session or
/// history. The caller serializes requests and cancels them on finger-up.
@MainActor final class ExtendedScrubDecoder {
    private let worker = DecoderWorker(preview: true)
    private var response: CheckedContinuation<(CGImage, Double)?, Never>?
    private var timeout: Task<Void, Never>?
    private var opened = false
    private var stopped = false

    private let url: URL
    private let options: [String: String]

    private let localPlaylist: URL?
    private var segmentStarts: [Double]?

    fileprivate init(url: URL, options: [String: String], localPlaylist: URL? = nil) {
        self.url = url
        self.options = options
        self.localPlaylist = localPlaylist
    }

    // MPEG-TS seeks can land at the next segment's first keyframe. Give the
    // demuxer just enough lead-in to decode from the target segment instead.
    private nonisolated static func starts(in playlist: URL) -> [Double] {
        guard playlist.isFileURL, playlist.pathExtension.lowercased() == "m3u8",
              let handle = try? FileHandle(forReadingFrom: playlist) else { return [] }
        defer { try? handle.close() }
        let limit = 2 * 1024 * 1024
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit,
              let text = String(data: data, encoding: .utf8) else { return [] }
        var result: [Double] = []
        var start = 0.0
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("#EXTINF:") {
            guard let value = line.dropFirst(8).split(separator: ",").first, let seconds = Double(value),
                  seconds.isFinite, seconds > 0, seconds <= 600, result.count < 10_000 else { return [] }
            result.append(start)
            start += seconds
        }
        return result
    }

    func image(at seconds: Double, onSeek: @escaping @MainActor @Sendable () -> Void) async -> (CGImage, Double)? {
        guard !stopped, !Task.isCancelled, response == nil else { return nil }
        if let localPlaylist, segmentStarts == nil {
            segmentStarts = await Task.detached(priority: .utility) { Self.starts(in: localPlaylist) }.value
            guard !stopped, !Task.isCancelled, response == nil else { return nil }
        }
        let segmentLead = segmentStarts?.last(where: { $0 <= seconds }).map { min(15, seconds - $0 + 0.25) }
        let lead = min(max(0, seconds - 0.01), segmentLead ?? 10)
        return await withCheckedContinuation { continuation in
            response = continuation
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { self?.stop() }
            }
            if opened {
                onSeek()
                if options["demuxer-lavf-format"] == "hls" { worker.set("hr-seek-demuxer-offset", String(lead)) }
                worker.command(["seek", String(seconds), "absolute+exact"])
                return
            }
            opened = true
            var options = self.options
            if options["demuxer-lavf-format"] == "hls" {
                options["hr-seek-demuxer-offset"] = String(lead)
            }
            options.merge([
                "start": String(seconds), "keep-open": "yes", "audio": "no", "ao": "null", "sid": "no",
                "autoload-files": "no", "sub-auto": "no", "network-timeout": "3",
                "cache": "no", "demuxer-readahead-secs": "0", "demuxer-max-bytes": "2MiB",
                "demuxer-max-back-bytes": "0", "vd-lavc-threads": localPlaylist == nil ? "1" : "2",
            ]) { _, value in value }
            worker.open(url, options: options, onLoaded: { [weak self] in
                guard let self, !self.stopped, self.response != nil else { return }
                onSeek()
            }) { [weak self] snapshot, frame in
                guard let self, !self.stopped, let snapshot else { return }
                guard let frame, let pixel = CMSampleBufferGetImageBuffer(frame),
                      let image = try? VideoFrameImage.make(from: pixel, maximumDimension: 360).cgImage
                else { self.stop(); return }
                self.finish((image, snapshot.time))
            }
        }
    }

    private func finish(_ frame: (CGImage, Double)?) {
        timeout?.cancel()
        timeout = nil
        response?.resume(returning: frame)
        response = nil
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        finish(nil)
        worker.stop(retaining: nil)
    }

    deinit { if !stopped { worker.stop(retaining: nil) } }
}

private final class DecoderWorker: @unchecked Sendable {
    struct Snapshot: Sendable {
        var state: PlaybackDecoderState = .opening
        var time = 0.0
        var duration = 0.0
        var size = CGSize.zero
        var hasVideo: Bool? = nil
        var usesHEVC = false
        var seekable = false
        var networkRate: Int64? = nil
        var tracks: [PlaybackDecoderTrack] = []
    }
    typealias Output = @MainActor @Sendable (Snapshot?, CMSampleBuffer?) -> Void
    private let queue: DispatchQueue
    private let preview: Bool
    private var handle: OpaquePointer?
    private var renderer: OpaquePointer?
    private var timer: DispatchSourceTimer?
    private var snapshot = Snapshot()
    private var loaded = false
    private var needsTracks = false
    private var online = false
    private var bufferPool: CVPixelBufferPool?
    private var frameSize = CGSize.zero
    private var nextPoll: ContinuousClock.Instant = .now
    private let pendingFrame = PendingVideoFrame()

    init(preview: Bool = false) {
        self.preview = preview
        queue = DispatchQueue(label: preview ? "com.soulo.scrub" : "com.soulo.extended-playback",
                              qos: preview ? .utility : .userInitiated)
    }

    func open(_ url: URL, options: [String: String], onLoaded: (@MainActor @Sendable () -> Void)? = nil,
              output: @escaping Output) {
        queue.async { [self] in
            guard let handle = mpv_create() else {
                Task { @MainActor in output(Snapshot(state: .failed), nil) }
                return
            }
            self.handle = handle
            self.online = VideoLoadingStatus.isOnline(url)
            // The host owns the audio session, media controls, and playlist.
            let defaults = [
                "config": "no", "terminal": "no", "idle": "yes", "pause": "yes",
                "input-default-bindings": "no", "load-scripts": "no", "ao": "audiounit",
                "vo": "libmpv", "hwdec": "videotoolbox-copy", "hwdec-codecs": "all",
                "autoload-files": url.isFileURL ? "yes" : "no",
                "sub-auto": url.isFileURL ? "exact" : "no", "audio-file-auto": "no",
                "network-timeout": "25", "cache": "auto", "demuxer-readahead-secs": "15",
                "demuxer-max-bytes": "48MiB", "demuxer-max-back-bytes": "16MiB",
            ]
            for (name, value) in defaults.merging(options, uniquingKeysWith: { _, value in value }) {
                mpv_set_option_string(handle, name, value)
            }
            guard mpv_initialize(handle) >= 0 else {
                self.destroy()
                Task { @MainActor in output(Snapshot(state: .failed), nil) }
                return
            }
            let renderResult = "sw".withCString { api in
                var parameters = [
                    mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: api)),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                return mpv_render_context_create(&self.renderer, handle, &parameters)
            }
            guard renderResult >= 0 else {
                self.destroy()
                Task { @MainActor in output(Snapshot(state: .failed), nil) }
                return
            }
            if !preview { mpv_observe_property(handle, 1, "track-list", MPV_FORMAT_NONE) }
            self.send(["loadfile", url.isFileURL ? url.path : url.absoluteString])
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(preview ? 24 : 12), leeway: .milliseconds(3))
            timer.setEventHandler { [weak self] in self?.poll(output, onLoaded: onLoaded) }
            self.timer = timer
            timer.resume()
        }
    }

    func set(_ name: String, _ value: String) { command(["set", name, value]) }
    func command(_ values: [String]) { queue.async { self.send(values) } }
    private func send(_ values: [String]) {
        guard let handle else { return }
        let strings = values.map { strdup($0) }
        defer { strings.forEach { free($0) } }
        var arguments = strings.map { $0.map { UnsafePointer<CChar>($0) } } + [nil]
        arguments.withUnsafeMutableBufferPointer { _ = mpv_command_async(handle, 0, $0.baseAddress) }
    }

    private func poll(_ output: @escaping Output, onLoaded: (@MainActor @Sendable () -> Void)?) {
        guard let handle else { return }
        var restarted = false
        while let event = mpv_wait_event(handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
            switch event.event_id {
            case MPV_EVENT_FILE_LOADED:
                loaded = true
                needsTracks = true
                if let onLoaded { Task { @MainActor in onLoaded() } }
            case MPV_EVENT_END_FILE:
                let detail = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                loaded = false
                snapshot.state = detail?.reason == MPV_END_FILE_REASON_EOF ? .ended : .failed
                Task { @MainActor [snapshot] in output(snapshot, nil) }
            case MPV_EVENT_PROPERTY_CHANGE:
                needsTracks = true
            case MPV_EVENT_PLAYBACK_RESTART:
                restarted = true
            default:
                break
            }
        }
        if preview {
            // A render update can precede seek completion and still show the
            // previous frame. Only publish the still after playback restarts.
            guard loaded, let renderer else { return }
            let updated = mpv_render_context_update(renderer) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0
            guard restarted, let time = number("time-pos"), let width = number("dwidth"), let height = number("dheight") else {
                if updated { _ = skipFrame(renderer) }
                return
            }
            snapshot.size = CGSize(width: width, height: height)
            snapshot.time = time
            let frame = render(renderer)
            Task { @MainActor [snapshot] in output(snapshot, frame) }
            return
        }
        if loaded, .now >= nextPoll {
            nextPoll = .now.advanced(by: .milliseconds(100))
            snapshot.time = number("time-pos") ?? snapshot.time
            snapshot.duration = number("duration") ?? snapshot.duration
            snapshot.seekable = flag("seekable")
            snapshot.state = flag("pause") ? .paused : (flag("paused-for-cache") ? .buffering : .playing)
            if let width = number("dwidth"), let height = number("dheight"), width > 0, height > 0 {
                snapshot.size = CGSize(width: width, height: height)
            }
            let rate = online ? number("demuxer-cache-state/raw-input-rate") : nil
            snapshot.networkRate = rate.flatMap { $0 > 0 && $0 < Double(Int64.max) ? Int64($0) : nil }
            if needsTracks { readTracks() }
            Task { @MainActor [snapshot] in output(snapshot, nil) }
        }
        if loaded, let renderer, mpv_render_context_update(renderer) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0,
           let frame = render(renderer), pendingFrame.replace(with: frame) {
            Task { @MainActor [pendingFrame] in
                if let latest = pendingFrame.take() { output(nil, latest) }
            }
        }
    }

    private func readTracks() {
        needsTracks = false
        let count = min(256, Int(number("track-list/count") ?? 0))
        var foundVideo = false
        var usesHEVC = false
        var tracks: [PlaybackDecoderTrack] = []
        for index in 0..<count {
            let path = "track-list/\(index)/"
            let type = string(path + "type")
            if type == "video" {
                if !flag(path + "albumart") {
                    foundVideo = true
                    if flag(path + "selected"), string(path + "codec") == "hevc" { usesHEVC = true }
                }
                continue
            }
            guard let id = string(path + "id"), type == "audio" || type == "sub" else { continue }
            let language = string(path + "lang")
            let name = string(path + "title") ?? language.flatMap(Locale.current.localizedString(forLanguageCode:))
                ?? language ?? "#\(id)"
            tracks.append(.init(id: id, kind: type == "audio" ? .audio : .subtitle, name: name,
                                selected: flag(path + "selected")))
        }
        if count > 0 { snapshot.hasVideo = foundVideo }
        snapshot.usesHEVC = usesHEVC
        snapshot.tracks = tracks
    }

    private func render(_ renderer: OpaquePointer) -> CMSampleBuffer? {
        let size = snapshot.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = preview ? min(1, 360 / size.width, 270 / size.height) : min(1, 1920 / max(size.width, size.height))
        let width = max(2, Int(size.width * scale))
        let height = max(2, Int(size.height * scale))
        let dimensions = CGSize(width: width, height: height)
        if dimensions != frameSize || bufferPool == nil {
            frameSize = dimensions
            bufferPool = nil
            let attributes: [String: Any] = [
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferBytesPerRowAlignmentKey as String: 64,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &bufferPool)
        }
        guard let bufferPool else { return skipFrame(renderer) }
        var pixel: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey as String: 6] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, bufferPool, limit, &pixel) == kCVReturnSuccess,
              let pixel, CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { return skipFrame(renderer) }
        var stride = CVPixelBufferGetBytesPerRow(pixel)
        var sizeValues = [Int32(width), Int32(height)]
        var block: Int32 = 0
        let result = "bgr0".withCString { format in
            withUnsafeMutablePointer(to: &stride) { stride in
                withUnsafeMutablePointer(to: &block) { block in
                    sizeValues.withUnsafeMutableBufferPointer { size in
                        var parameters = [
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: size.baseAddress),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(mutating: format)),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: stride),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: CVPixelBufferGetBaseAddress(pixel)),
                            mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: block),
                            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                        ]
                        return mpv_render_context_render(renderer, &parameters)
                    }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        guard result >= 0 else { return nil }
        return ImmediateVideoFrame.make(pixel)
    }

    // An update must be consumed even if the display still owns the pool.
    private func skipFrame(_ renderer: OpaquePointer) -> CMSampleBuffer? {
        var skip: Int32 = 1, block: Int32 = 0
        withUnsafeMutablePointer(to: &skip) { skip in
            withUnsafeMutablePointer(to: &block) { block in
                var parameters = [
                    mpv_render_param(type: MPV_RENDER_PARAM_SKIP_RENDERING, data: skip),
                    mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: block),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                _ = mpv_render_context_render(renderer, &parameters)
            }
        }
        return nil
    }

    private func number(_ property: String) -> Double? {
        guard let handle else { return nil }
        var value: Double = 0
        return mpv_get_property(handle, property, MPV_FORMAT_DOUBLE, &value) >= 0 && value.isFinite ? value : nil
    }
    private func flag(_ property: String) -> Bool {
        guard let handle else { return false }
        var value: Int32 = 0
        return mpv_get_property(handle, property, MPV_FORMAT_FLAG, &value) >= 0 && value != 0
    }
    private func string(_ property: String) -> String? {
        guard let handle, let value = mpv_get_property_string(handle, property) else { return nil }
        defer { mpv_free(value) }
        return String(validatingUTF8: value)
    }
    func stop(retaining lease: AnyObject?) { queue.async { withExtendedLifetime(lease) { self.destroy() } } }
    private func destroy() {
        timer?.cancel()
        timer = nil
        if let renderer { mpv_render_context_free(renderer) }
        renderer = nil
        if let handle { mpv_terminate_destroy(handle) }
        handle = nil
    }
}

/// The renderer publishes immutable samples. When UIKit is busy rotating or
/// switching windows, queue one delivery and replace its stale image in place.
final class PendingVideoFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: CMSampleBuffer?

    func replace(with next: CMSampleBuffer) -> Bool {
        lock.withLock {
            let needsDelivery = frame == nil
            frame = next
            return needsDelivery
        }
    }

    func take() -> CMSampleBuffer? {
        lock.withLock {
            defer { frame = nil }
            return frame
        }
    }
}

enum ImmediateVideoFrame {
    static func make(_ pixel: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel, formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var frame: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: format,
                  sampleTiming: &timing, sampleBufferOut: &frame) == noErr, let frame else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(frame, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0, let value = CFArrayGetValueAtIndex(attachments, 0) {
            let item = Unmanaged<CFMutableDictionary>.fromOpaque(value).takeUnretainedValue()
            CFDictionarySetValue(item, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return frame
    }
}
