import AVFoundation
import MediaToolbox
import Speech
import Synchronization

@available(iOS 26, *)
protocol VideoCaptionPlayerAudio: Sendable {
    @MainActor func start() throws
    @MainActor func stop()
    func next(clock: @MainActor @Sendable () throws -> Double) async throws -> AnalyzerInput?
}

/// AVAssetReader cannot open ordinary HTTP MP4 assets. Observe the playing
/// item's decoded audio before playback-rate effects, without a second request.
@available(iOS 26, *)
@MainActor
final class VideoCaptionPlaybackAudio: VideoCaptionPlayerAudio {
    private let item: AVPlayerItem
    private let track: AVAssetTrack
    private let queue = CaptionAudioQueue()
    private var tap: MTAudioProcessingTap?
    private nonisolated let stream: CaptionAudioStream

    init(item: AVPlayerItem, track: AVAssetTrack, format: AVAudioFormat) {
        self.item = item
        self.track = track
        stream = CaptionAudioStream(queue: queue, format: format)
    }

    nonisolated func next(clock: @MainActor @Sendable () throws -> Double) async throws -> AnalyzerInput? {
        try await stream.next(clock: clock)
    }

    func start() throws {
        guard item.audioMix == nil else { throw CocoaError(.featureUnsupported) }
        let tap = try queue.makeTap()
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        self.tap = tap
        item.audioMix = mix
    }

    func stop() {
        if let tap, item.audioMix?.inputParameters.first?.audioTapProcessor === tap {
            item.audioMix = nil
        }
        tap = nil
        queue.ended.store(true, ordering: .releasing)
    }
}

/// Single producer (MediaToolbox) and single consumer (CaptionAudioStream).
/// Allocate once. Never wait, convert, allocate PCM buffers or run recognition
/// inside the player's render callback. Drop a block if the reader falls behind.
@available(iOS 26, *)
private final class CaptionAudioQueue: @unchecked Sendable {
    final class Block {
        static let size = 64 * 1024
        let data = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        var format = AudioStreamBasicDescription()
        var frames = 0
        var bufferCount = 0
        var start = CMTime.invalid
        deinit { data.deallocate() }
    }

    private let blocks = (0..<32).map { _ in Block() }
    private let head = Atomic(0)
    private let tail = Atomic(0)
    let ended = Atomic(false)
    private var format = AudioStreamBasicDescription()

    private func copy(_ buffers: UnsafeMutablePointer<AudioBufferList>, count: Int, start: CMTime) {
        let index = head.load(ordering: .relaxed)
        let next = (index + 1) % blocks.count
        guard next != tail.load(ordering: .acquiring), start.isNumeric, count > 0,
              format.mFormatID == kAudioFormatLinearPCM, format.mBytesPerFrame > 0 else { return }
        let input = UnsafeMutableAudioBufferListPointer(buffers)
        let bytes = Int(format.mBytesPerFrame) * count
        guard !input.isEmpty, bytes <= Block.size / input.count else { return }
        let block = blocks[index]
        for i in input.indices {
            guard let src = input[i].mData, input[i].mDataByteSize >= bytes else { return }
            memcpy(block.data.advanced(by: i * bytes), src, bytes)
        }
        block.format = format
        block.frames = count
        block.bufferCount = input.count
        block.start = start
        head.store(next, ordering: .releasing)
    }

    func read() throws -> (AVAudioPCMBuffer, CMTime)? {
        let index = tail.load(ordering: .relaxed)
        guard index != head.load(ordering: .acquiring) else { return nil }
        defer { tail.store((index + 1) % blocks.count, ordering: .releasing) }
        let block = blocks[index]
        guard let format = AVAudioFormat(streamDescription: &block.format),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block.frames)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        buffer.frameLength = buffer.frameCapacity
        let output = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let bytes = Int(block.format.mBytesPerFrame) * block.frames
        guard output.count == block.bufferCount, !output.isEmpty, bytes <= Block.size / output.count else { throw CocoaError(.fileReadCorruptFile) }
        for i in output.indices {
            guard let dst = output[i].mData, output[i].mDataByteSize >= bytes else { throw CocoaError(.fileReadCorruptFile) }
            memcpy(dst, block.data.advanced(by: i * bytes), bytes)
        }
        return (buffer, block.start)
    }

    func makeTap() throws -> MTAudioProcessingTap {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, info, storage in
                storage.pointee = Unmanaged<CaptionAudioQueue>.fromOpaque(info!).retain().toOpaque()
            }, finalize: { tap in
                Unmanaged<CaptionAudioQueue>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            }, prepare: { tap, _, format in
                let queue = Unmanaged<CaptionAudioQueue>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                queue.format = format.pointee
            }, unprepare: nil, process: { tap, count, _, buffers, rendered, flags in
                var time = CMTimeRange.invalid
                guard MTAudioProcessingTapGetSourceAudio(tap, count, buffers, flags, &time, rendered) == noErr else { return }
                let queue = Unmanaged<CaptionAudioQueue>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                queue.copy(buffers, count: rendered.pointee, start: time.start)
                if flags.pointee & kMTAudioProcessingTapFlag_EndOfStream != 0 {
                    queue.ended.store(true, ordering: .releasing)
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(nil, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) == noErr,
              let tap else { throw CocoaError(.featureUnsupported) }
        return tap
    }
}

@available(iOS 26, *)
actor CaptionAudioStream {
    private let queue: CaptionAudioQueue
    private var converter: CaptionPCMConverter

    fileprivate init(queue: CaptionAudioQueue, format: AVAudioFormat) {
        self.queue = queue
        converter = CaptionPCMConverter(format: format)
    }

    func next(clock: @MainActor @Sendable () throws -> Double) async throws -> AnalyzerInput? {
        var waitingAt: Double?
        while !Task.isCancelled {
            guard let (buffer, start) = try queue.read() else {
                if queue.ended.load(ordering: .acquiring) { return nil }
                // Pausing a player is not an audio failure.
                let current = try await clock()
                if let waitingAt, current - waitingAt > 6 { throw CocoaError(.featureUnsupported) }
                if waitingAt == nil { waitingAt = current }
                try await Task.sleep(for: .milliseconds(60))
                continue
            }
            if let input = try converter.convert(buffer, at: start) { return input }
        }
        throw CancellationError()
    }
}

@available(iOS 26, *)
private struct CaptionPCMConverter {
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?
    private var nextTime = CMTime.invalid

    init(format: AVAudioFormat) { self.format = format }

    mutating func convert(_ buffer: AVAudioPCMBuffer, at start: CMTime) throws -> AnalyzerInput? {
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        let capacity = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 16
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)) else {
            throw CocoaError(.featureUnsupported)
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        guard status != .error else { throw CocoaError(.fileReadCorruptFile) }
        guard output.frameLength > 0 else { return nil }
        // Resampling a block often produces a fractional frame. Anchor the
        // converted stream to the asset once, then advance in output samples
        // so rounded input timestamps never overlap in SpeechAnalyzer.
        let scale = CMTimeScale(format.sampleRate)
        if !nextTime.isNumeric || start.seconds - nextTime.seconds > 0.05 {
            nextTime = start.convertScale(scale, method: .roundTowardPositiveInfinity)
        }
        let timestamp = nextTime
        nextTime = timestamp + CMTime(value: CMTimeValue(output.frameLength), timescale: scale)
        return AnalyzerInput(buffer: output, bufferStartTime: timestamp)
    }
}

/// HLS can have playable audio but no readable AVAsset tracks. Pull PCM from
/// the current rendition, retaining the player's cookies, cache and timebase.
@available(iOS 27, *)
actor VideoCaptionHLSAudio: VideoCaptionPlayerAudio {
    @MainActor private static var outputKey: UInt8 = 0
    private let item: AVPlayerItem
    private let output: AVPlayerItemSampleBufferOutput
    private nonisolated let stopped = Atomic(false)
    private var converter: CaptionPCMConverter
    private let format: AVAudioFormat
    private var limit: Double = 0

    // WebKit handoffs and seeks can restart the worker on the same item.
    // AVPlayer may leave a replacement output empty after removing the first.
    // Retain the output only for that item, detached while captions are off.
    @MainActor static func make(item: AVPlayerItem, format: AVAudioFormat) -> VideoCaptionHLSAudio {
        let output: AVPlayerItemSampleBufferOutput
        if let existing = objc_getAssociatedObject(item, &outputKey) as? AVPlayerItemSampleBufferOutput {
            output = existing
        } else {
            let config = AVPlayerItemSampleBufferOutputAudioConfiguration()
            config.requestedAudioFormat = format.formatDescription
            output = AVPlayerItemSampleBufferOutput(configuration: config)
            objc_setAssociatedObject(item, &outputKey, output, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        return VideoCaptionHLSAudio(item: item, output: output, format: format)
    }

    private init(item: AVPlayerItem, output: AVPlayerItemSampleBufferOutput, format: AVAudioFormat) {
        self.output = output
        self.item = item
        self.format = format
        converter = CaptionPCMConverter(format: format)
    }

    @MainActor func start() throws {
        guard !stopped.load(ordering: .acquiring), !item.outputs.contains(output) else { return }
        item.add(output)
    }

    @MainActor func stop() {
        // An older worker's defer must not disconnect its successor.
        guard !stopped.exchange(true, ordering: .acquiringAndReleasing) else { return }
        if item.outputs.contains(output) { item.remove(output) }
    }

    func next(clock: @MainActor @Sendable () throws -> Double) async throws -> AnalyzerInput? {
        var waitingAt: Double?
        while !Task.isCancelled {
            guard !stopped.load(ordering: .acquiring) else { return nil }
            guard let packet = output.nextAvailableSampleBuffer() else {
                // An empty output can also mean that playback is paused or buffering.
                let now = try await clock()
                if await MainActor.run(body: { item.status == .failed || now >= item.duration.seconds - 0.05 }) {
                    return nil
                }
                if let waitingAt, now - waitingAt > 6 { throw CocoaError(.featureUnsupported) }
                if waitingAt == nil { waitingAt = now }
                try await Task.sleep(for: .milliseconds(80))
                continue
            }
            if packet.sequenceWasRestarted {
                converter = CaptionPCMConverter(format: format)
                limit = 0
            }
            let start = packet.sampleBuffer.withUnsafeSampleBuffer { $0.outputPresentationTimeStamp }
            guard start.isNumeric else { continue }
            // Don't drain a long VOD into memory or run recognition while paused.
            while start.seconds >= limit {
                guard !stopped.load(ordering: .acquiring) else { return nil }
                limit = try await clock() + 8
                if start.seconds >= limit { try await Task.sleep(for: .milliseconds(200)) }
            }
            let pcm: AVAudioPCMBuffer? = try packet.sampleBuffer.withUnsafeSampleBuffer { sample in
                // Discontinuity markers carry no audio.
                guard sample.numSamples > 0 else { return nil }
                guard let description = sample.formatDescription, sample.numSamples <= Int(Int32.max),
                      let source = AVAudioFormat(formatDescription: description),
                      let buffer = AVAudioPCMBuffer(pcmFormat: source,
                                                    frameCapacity: AVAudioFrameCount(sample.numSamples)) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                buffer.frameLength = buffer.frameCapacity
                guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                                    into: buffer.mutableAudioBufferList) == noErr else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return buffer
            }
            if let pcm, let input = try converter.convert(pcm, at: start) { return input }
        }
        throw CancellationError()
    }
}
