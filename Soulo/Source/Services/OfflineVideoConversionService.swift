import AVFoundation
import CommonCrypto
import Combine
import Foundation
import OSLog
import SouloHLSMux
import SouloMP3
import UIKit

enum OfflineVideoConversionError: LocalizedError {
    case failed
    case requiresTranscoding
    var errorDescription: String? { ToolText.text("video_export_failed") }
}

/// The local transmuxer keeps compressed H.264/AAC samples. AVFoundation then
/// writes a regular MP4 with a seek index, without encoding or replacing HLS.
@MainActor enum OfflineVideoConversionService {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.dkluge.Soulo", category: "OfflineVideoExport")

    enum Phase: String {
        case preparing, muxing, writing, encoding, validating, saving, extractingAudio
    }

    fileprivate enum TranscodingPolicy {
        case disabled, detectedFormatChanges, manual

        func permitsRecovery(from error: Error) -> Bool {
            if self == .manual { return true }
            guard self == .detectedFormatChanges,
                  case OfflineVideoConversionError.requiresTranscoding = error else { return false }
            return true
        }
    }

    fileprivate struct ExportedVideo {
        let url: URL
        let needsReview: Bool
    }

    nonisolated static func supports(_ url: URL) -> Bool {
        url.isFileURL && [OfflineHLSReference.fileExtension, "movpkg", "hls"].contains(url.pathExtension.lowercased())
    }

    nonisolated static func canExtractAudio(_ source: URL) -> Bool {
        guard source.isFileURL else { return false }
        let ext = source.pathExtension.lowercased()
        return supports(source) || (!LocalHLSMedia.extensions.contains(ext) && FilePresentation.kind(forFileExtension: ext) == .video)
    }

    static func extractAudio(from source: URL, into directory: URL,
                             operation: FileOperationProgress = FileOperationProgress()) async throws -> URL {
        guard canExtractAudio(source) else { throw ReadingToolError.unsupported }
        try check(operation)
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent("SouloAudio-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: scratch) }
        let input: URL
        if supports(source) {
            // Resolve only downloaded packages. A loose playlist may point to the network.
            let preparation = FileOperationProgress()
            operation.progress.addChild(preparation.progress, withPendingUnitCount: 600)
            input = try await exportNativeMP4(from: source, into: scratch, operation: preparation).url
        } else {
            input = source
        }
        try check(operation)
        let finishing = Progress(totalUnitCount: 1000)
        operation.progress.addChild(finishing, withPendingUnitCount: supports(source) ? 400 : 1000)
        let output = scratch.appendingPathComponent("audio.mp3")
        let expected = try await encodeMP3(from: input, to: output, operation: operation, progress: finishing)
        try check(operation)
        let result = AVURLAsset(url: output)
        let duration = try await result.load(.duration).seconds
        guard duration.isFinite, duration > 0, abs(duration - expected) < 1,
              let track = try await result.loadTracks(withMediaType: .audio).first,
              let format = try await track.load(.formatDescriptions).first,
              CMFormatDescriptionGetMediaSubType(format) == kAudioFormatMPEGLayer3,
              try await result.loadTracks(withMediaType: .video).isEmpty else { throw OfflineVideoConversionError.failed }
        try check(operation)
        guard manager.fileExists(atPath: source.path) else { throw CocoaError(.fileNoSuchFile) }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = source.deletingPathExtension().lastPathComponent + ".mp3"
        let reserved = directory.standardizedFileURL == DownloadManagerService.downloadsDirectory.standardizedFileURL
            ? Set(DownloadManagerService.shared.downloads.filter { [.inProgress, .paused].contains($0.status) }.map(\.fileName)) : []
        let target = FileSafety.availableURL(name: name, directory: directory, excluding: reserved)
        try manager.moveItem(at: output, to: target)
        finishing.completedUnitCount = 1000
        return target
    }

    // Read a single language track, never decode the video. Keep both the PCM
    // and the encoder buffers bounded independently of the length of the movie.
    nonisolated private static func encodeMP3(from input: URL, to output: URL, operation: FileOperationProgress,
                                              progress: Progress) async throws -> Double {
        let asset = AVURLAsset(url: input)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ReadingToolError.unsupported
        }
        let range = try await track.load(.timeRange)
        let seconds = range.duration.seconds
        guard range.isValid, seconds.isFinite, seconds > 0 else { throw ReadingToolError.unsupported }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let pcm = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        pcm.alwaysCopiesSampleData = false
        guard reader.canAdd(pcm) else { throw ReadingToolError.unsupported }
        reader.add(pcm)
        guard let writer = SouloMP3Open(output.path) else { throw OfflineVideoConversionError.failed }
        defer { SouloMP3Close(writer) }
        guard reader.startReading() else { throw reader.error ?? OfflineVideoConversionError.failed }
        defer { if reader.status == .reading { reader.cancelReading() } }

        let capacity = 8192
        let samples = UnsafeMutablePointer<Int16>.allocate(capacity: capacity * 2)
        defer { samples.deallocate() }
        var written: Int64 = 0
        while true {
            try Task.checkCancellation()
            try operation.check()
            let frames = try autoreleasepool { () throws -> Int in
                guard let sample = pcm.copyNextSampleBuffer() else { return 0 }
                guard let description = CMSampleBufferGetFormatDescription(sample),
                      let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                      format.mSampleRate == 44_100, format.mChannelsPerFrame == 2, format.mBitsPerChannel == 16,
                      format.mBytesPerFrame == 4, let block = CMSampleBufferGetDataBuffer(sample) else {
                    throw OfflineVideoConversionError.failed
                }
                let count = CMSampleBufferGetNumSamples(sample)
                guard count > 0, count <= CMBlockBufferGetDataLength(block) / 4 else {
                    throw OfflineVideoConversionError.failed
                }
                for offset in stride(from: 0, to: count, by: capacity) {
                    let chunk = min(capacity, count - offset)
                    guard CMBlockBufferCopyDataBytes(block, atOffset: offset * 4, dataLength: chunk * 4,
                                                     destination: samples) == kCMBlockBufferNoErr,
                          SouloMP3Append(writer, samples, Int32(chunk)) else {
                        throw OfflineVideoConversionError.failed
                    }
                }
                return count
            }
            if frames == 0 { break }
            written += Int64(frames)
            let units = Int64(min(990, 990 * Double(written) / 44_100 / seconds))
            if units > progress.completedUnitCount { progress.completedUnitCount = units }
        }
        guard reader.status == .completed, written > 0, SouloMP3Finish(writer) else {
            throw reader.error ?? OfflineVideoConversionError.failed
        }
        return seconds
    }

    static func exportMP4(from source: URL, into directory: URL,
                          preferredFilename: String? = nil,
                          allowTranscoding: Bool = true,
                          operation: FileOperationProgress = FileOperationProgress()) async throws -> URL {
        try await MediaExportBackgroundService.shared.perform(progress: operation.progress) {
            try await exportNativeMP4(from: source, into: directory, preferredFilename: preferredFilename,
                                      transcoding: allowTranscoding ? .manual : .disabled, operation: operation).url
        }
    }

    fileprivate static func exportNativeMP4(from source: URL, into directory: URL,
                                            preferredFilename: String? = nil,
                                            transcoding: TranscodingPolicy = .manual,
                                            keepPlayableCopy: Bool = false,
                                            operation: FileOperationProgress,
                                            onPhase: @escaping @MainActor @Sendable (Phase) -> Void = { _ in }) async throws -> ExportedVideo {
        var phase = Phase.preparing
        let start = ContinuousClock.now
        let report: @MainActor @Sendable (Phase) -> Void = { next in
            phase = next
            onPhase(next)
        }
        do {
            let result = try await convert(from: source, into: directory, preferredFilename: preferredFilename,
                                           transcoding: transcoding,
                                           keepPlayableCopy: keepPlayableCopy, operation: operation, onPhase: report)
            logger.info("MP4 export finished in \(String(describing: start.duration(to: .now)), privacy: .public)")
            return result
        } catch {
            if !operation.progress.isCancelled && !Task.isCancelled {
                let failure = error as NSError
                logger.error("MP4 export failed during \(phase.rawValue, privacy: .public): \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
                if let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError {
                    logger.error("Underlying MP4 export error: \(cause.domain, privacy: .public) \(cause.code, privacy: .public)")
                }
            }
            throw error
        }
    }

    private static func convert(from source: URL, into directory: URL, preferredFilename: String?,
                                transcoding: TranscodingPolicy, keepPlayableCopy: Bool,
                                operation: FileOperationProgress,
                                onPhase: @escaping @MainActor @Sendable (Phase) -> Void) async throws -> ExportedVideo {
        guard supports(source) else { throw ReadingToolError.unsupported }
        try check(operation)
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent("SouloMP4-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: scratch) }
        let preparation = FileOperationProgress(), muxing = Progress(totalUnitCount: 1), finishing = Progress(totalUnitCount: 1000)
        operation.progress.totalUnitCount = 1000
        operation.progress.addChild(preparation.progress, withPendingUnitCount: 100)
        operation.progress.addChild(muxing, withPendingUnitCount: 600)
        operation.progress.addChild(finishing, withPendingUnitCount: 300)
        let fragmented = scratch.appendingPathComponent("fragmented.mp4")
        let work = Task.detached(priority: .userInitiated) { () async throws -> PreparedMedia in
            try preparation.check()
            let reference = source.pathExtension.lowercased() == OfflineHLSReference.fileExtension ? source : nil
            let package = try reference.map(OfflineHLSReference.packageURL(for:)) ?? source
            let origin = reference.flatMap { OfflineHLSReference.sourceURL(for: $0) }
            var encryption = try reference.flatMap { try OfflineHLSReference.encryptionMaterial(for: $0) }
            let portable = source.pathExtension.lowercased() == "hls"
            if encryption == nil, !portable {
                encryption = try await PortableHLSBundle.encryptionMaterial(packageURL: package, sourceURL: origin)
                if let reference, let encryption { try OfflineHLSReference.storeEncryption(encryption, for: reference) }
            }
            let bundle = portable ? source : try await PortableHLSBundle.export(packageURL: package, name: "Input", into: scratch,
                sourceURL: origin, operation: preparation, linkFragments: true, encryption: encryption)
            let playlist = try LocalHLSExport.playlists(in: bundle)
            preparation.progress.completedUnitCount = preparation.progress.totalUnitCount
            await onPhase(.muxing)
            if let media = try LocalHLSExport.stageFragments(playlist, in: scratch, operation: operation, progress: muxing) {
                return .fragmented(media)
            }
            guard playlist.audio == nil else { throw OfflineVideoConversionError.failed }
            do {
                let info = try HLSMP4Transmuxer.write(playlist: playlist.video, output: fragmented,
                    operation: operation, progress: muxing)
                return .transportStream(info)
            } catch {
                try operation.check()
                try Task.checkCancellation()
                guard transcoding.permitsRecovery(from: error) else { throw error }
                try? manager.removeItem(at: fragmented)
                let parts = try HLSMP4Transmuxer.discontinuousParts(playlist: playlist.video, in: scratch,
                    operation: operation, progress: muxing)
                guard !parts.isEmpty else { throw error }
                return .discontinuous(parts)
            }
        }
        operation.progress.cancellationHandler = { work.cancel() }
        defer { operation.progress.cancellationHandler = nil }
        let media = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try check(operation)
        muxing.completedUnitCount = muxing.totalUnitCount
        let output = scratch.appendingPathComponent("output.mp4")
        let asset: AVAsset
        let info: HLSMP4Transmuxer.Info
        let playableFallback: URL?
        var timingNeedsReview = false
        var videoComposition: AVVideoComposition?
        var preferFragments = false
        switch media {
        case .transportStream(let transportInfo):
            onPhase(.writing)
            asset = AVURLAsset(url: fragmented)
            info = transportInfo
            playableFallback = fragmented
            // A complete fragmented MP4 needs no second rewrite. AVFoundation
            // can fail late while rewriting multi-gigabyte TS exports.
            let stagedBytes = (try? fragmented.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            preferFragments = stagedBytes >= Int(Int32.max)
        case .fragmented(let source):
            onPhase(.writing)
            (asset, info, timingNeedsReview) = try await prepareFragmentedMedia(source, keepPlayableCopy: keepPlayableCopy)
            playableFallback = source.audio == nil ? source.video.url : nil
        case .discontinuous(let clips):
            onPhase(.encoding)
            (asset, videoComposition, info) = try await prepareDiscontinuousMedia(clips)
            playableFallback = nil
        }
        let candidate: URL
        let needsReview: Bool
        if preferFragments { onPhase(.validating) }
        if preferFragments, let playableFallback,
           let reviewed = try? await validate(playableFallback, info: info, keepPlayableCopy: false, needsReview: false, probeFrames: true) {
            candidate = playableFallback
            needsReview = reviewed
        } else {
            try check(operation)
            if preferFragments { onPhase(.writing) }
            do {
                try await flatten(asset, to: output, operation: operation, progress: finishing,
                                  videoComposition: videoComposition)
                onPhase(.validating)
                needsReview = try await validate(output, info: info, keepPlayableCopy: keepPlayableCopy,
                                                 needsReview: timingNeedsReview, probeFrames: videoComposition != nil)
                candidate = output
            } catch {
                try check(operation)
                guard let playableFallback else { throw error }
                let failure = error as NSError
                logger.error("MP4 finalization failed, checking the fragmented copy: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
                onPhase(.validating)
                needsReview = try await validate(playableFallback, info: info, keepPlayableCopy: keepPlayableCopy,
                                                 needsReview: timingNeedsReview, probeFrames: true)
                candidate = playableFallback
            }
        }
        finishing.completedUnitCount = 950
        try check(operation)
        onPhase(.saving)
        guard manager.fileExists(atPath: source.path) else { throw CocoaError(.fileNoSuchFile) }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let reserved = directory.standardizedFileURL == DownloadManagerService.downloadsDirectory.standardizedFileURL
            ? Set(DownloadManagerService.shared.downloads.filter { [.inProgress, .paused].contains($0.status) }.map(\.fileName)) : []
        let stem = preferredFilename.map { ($0 as NSString).deletingPathExtension }
            ?? source.deletingPathExtension().lastPathComponent
        let name = needsReview ? "[\(ToolText.text("video_export_review"))] \(stem).mp4" : stem + ".mp4"
        let target = FileSafety.availableURL(name: name, directory: directory, excluding: reserved)
        try manager.moveItem(at: candidate, to: target)
        finishing.completedUnitCount = 1000
        return ExportedVideo(url: target, needsReview: needsReview)
    }

    private struct ExportHandle: @unchecked Sendable { let session: AVAssetExportSession }
    private enum PreparedMedia: Sendable {
        case transportStream(HLSMP4Transmuxer.Info)
        case fragmented(LocalHLSExport.FragmentedMedia)
        case discontinuous([HLSMP4Transmuxer.Clip])
    }

    private static func prepareFragmentedMedia(_ source: LocalHLSExport.FragmentedMedia,
                                                keepPlayableCopy: Bool) async throws -> (AVAsset, HLSMP4Transmuxer.Info, Bool) {
        let main = AVURLAsset(url: source.video.url)
        let videoTracks = try await main.loadTracks(withMediaType: .video)
        let embeddedAudio = try await main.loadTracks(withMediaType: .audio)
        guard videoTracks.count == 1, let video = videoTracks.first, embeddedAudio.count <= 1 else {
            throw OfflineVideoConversionError.failed
        }
        let videoRange = try await video.load(.timeRange)
        let videoDurationMatches = matchesDuration(videoRange, duration: source.video.duration)
        guard videoRange.duration.seconds.isFinite, videoRange.duration.seconds > 0,
              videoDurationMatches || keepPlayableCopy else { throw OfflineVideoConversionError.failed }
        guard let alternate = source.audio else {
            return (main, .init(duration: source.video.duration, audio: !embeddedAudio.isEmpty), !videoDurationMatches)
        }
        let audioAsset = AVURLAsset(url: alternate.url)
        let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        guard audioTracks.count == 1, let audio = audioTracks.first else {
            throw OfflineVideoConversionError.failed
        }
        let audioRange = try await audio.load(.timeRange)
        let audioDurationMatches = matchesDuration(audioRange, duration: alternate.duration)
        guard audioRange.duration.seconds.isFinite, audioRange.duration.seconds > 0,
              audioDurationMatches || keepPlayableCopy else { throw OfflineVideoConversionError.failed }
        let composition = AVMutableComposition()
        guard let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw OfflineVideoConversionError.failed
        }
        try picture.insertTimeRange(videoRange, of: video, at: .zero)
        picture.preferredTransform = try await video.load(.preferredTransform)
        try sound.insertTimeRange(audioRange, of: audio, at: .zero)
        return (composition, .init(duration: max(source.video.duration, alternate.duration), audio: true),
                !videoDurationMatches || !audioDurationMatches)
    }

    private static func checkedRange(_ track: AVAssetTrack, duration: Double) async throws -> CMTimeRange? {
        let range = try await track.load(.timeRange)
        return matchesDuration(range, duration: duration) ? range : nil
    }

    private static func matchesDuration(_ range: CMTimeRange, duration: Double) -> Bool {
        let seconds = range.duration.seconds
        return seconds.isFinite && seconds > 0 && abs(seconds - duration) <= max(0.5, duration * 0.0001)
    }

    private static func prepareDiscontinuousMedia(_ clips: [HLSMP4Transmuxer.Clip]) async throws
        -> (AVAsset, AVVideoComposition, HLSMP4Transmuxer.Info) {
        struct Part {
            let range: CMTimeRange
            let bounds: CGRect
            let transform: CGAffineTransform
        }
        let composition = AVMutableComposition()
        guard let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw OfflineVideoConversionError.failed }
        var parts: [Part] = [], renderSize = CGSize.zero
        var cursor = CMTime.zero
        var frameDuration = CMTime(value: 1, timescale: 30)
        let hasAudio = clips.first?.info.audio == true
        for clip in clips {
            try Task.checkCancellation()
            let source = AVURLAsset(url: clip.url)
            guard clip.info.audio == hasAudio, let video = try await source.loadTracks(withMediaType: .video).first,
                  let range = try await checkedRange(video, duration: clip.info.duration)
            else { throw OfflineVideoConversionError.failed }
            let transform = try await video.load(.preferredTransform)
            if parts.isEmpty {
                let rate = try await video.load(.nominalFrameRate)
                if rate.isFinite, (12...60).contains(rate) {
                    frameDuration = CMTime(seconds: 1 / Double(rate), preferredTimescale: 60_000)
                }
            }
            let bounds = CGRect(origin: .zero, size: try await video.load(.naturalSize)).applying(transform).standardized
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.width >= 2, bounds.height >= 2,
                  bounds.width <= 4096, bounds.height <= 4096 else { throw OfflineVideoConversionError.failed }
            renderSize.width = max(renderSize.width, bounds.width)
            renderSize.height = max(renderSize.height, bounds.height)
            try picture.insertTimeRange(range, of: video, at: cursor)
            if hasAudio {
                guard let audio = try await source.loadTracks(withMediaType: .audio).first else {
                    throw OfflineVideoConversionError.failed
                }
                let audioRange = try await audio.load(.timeRange)
                let overlap = CMTimeRangeGetIntersection(range, otherRange: audioRange)
                guard overlap.duration.seconds > 0,
                      abs(overlap.duration.seconds - range.duration.seconds) <= 0.5
                else { throw OfflineVideoConversionError.failed }
                let audioStart = cursor + (overlap.start - range.start)
                if audioStart > sound.timeRange.end {
                    sound.insertEmptyTimeRange(CMTimeRange(start: sound.timeRange.end, end: audioStart))
                }
                try sound.insertTimeRange(overlap, of: audio, at: audioStart)
            }
            parts.append(Part(range: CMTimeRange(start: cursor, duration: range.duration), bounds: bounds, transform: transform))
            cursor = cursor + range.duration
        }
        if !hasAudio { composition.removeTrack(sound) }
        let video = AVMutableVideoComposition()
        renderSize = CGSize(width: ceil(renderSize.width / 2) * 2, height: ceil(renderSize.height / 2) * 2)
        video.renderSize = renderSize
        video.frameDuration = frameDuration
        video.instructions = parts.map { part in
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = part.range
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: picture)
            let x = (renderSize.width - part.bounds.width) / 2 - part.bounds.minX
            let y = (renderSize.height - part.bounds.height) / 2 - part.bounds.minY
            layer.setTransform(part.transform.concatenating(CGAffineTransform(translationX: x, y: y)), at: part.range.start)
            instruction.layerInstructions = [layer]
            return instruction
        }
        return (composition, video, .init(duration: clips.reduce(0) { $0 + $1.info.duration }, audio: hasAudio))
    }

    private static func flatten(_ asset: AVAsset, to target: URL, operation: FileOperationProgress, progress: Progress,
                                videoComposition: AVVideoComposition?) async throws {
        let preset = videoComposition == nil ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        let fileType: AVFileType = .mp4
        guard try await asset.load(.isExportable), let session = AVAssetExportSession(asset: asset, presetName: preset),
              session.supportedFileTypes.contains(fileType) else { throw OfflineVideoConversionError.failed }
        session.outputURL = target
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = false
        session.videoComposition = videoComposition
        let handle = ExportHandle(session: session)
        operation.progress.cancellationHandler = { handle.session.cancelExport() }
        let updates = Task {
            while !Task.isCancelled {
                let completed = Int64(min(950, max(0, session.progress * 950)))
                progress.completedUnitCount = max(progress.completedUnitCount, completed)
                do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
            }
        }
        defer { updates.cancel(); operation.progress.cancellationHandler = nil }
        try check(operation)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                session.exportAsynchronously {
                    switch handle.session.status {
                    case .completed: continuation.resume()
                    case .cancelled: continuation.resume(throwing: ReadingToolError.canceled)
                    default: continuation.resume(throwing: handle.session.error ?? OfflineVideoConversionError.failed)
                    }
                }
            }
        } onCancel: { handle.session.cancelExport() }
    }

    private static func check(_ operation: FileOperationProgress) throws {
        try Task.checkCancellation(); try operation.check()
    }

    private static func validate(_ url: URL, info: HLSMP4Transmuxer.Info,
                                 keepPlayableCopy: Bool, needsReview: Bool, probeFrames: Bool = false) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let video = try await asset.loadTracks(withMediaType: .video), audio = try await asset.loadTracks(withMediaType: .audio)
        let tolerance = max(0.5, info.duration * 0.0001)
        // Transport timestamps can include a short encoder tail beyond EXTINF.
        let playable = try await asset.load(.isPlayable)
        let matchesSource = duration >= info.duration - tolerance && duration <= info.duration + max(1, tolerance)
            && audio.count == (info.audio ? 1 : 0)
        guard playable, duration.isFinite, duration > 0, video.count == 1,
              matchesSource || keepPlayableCopy else {
            logger.error("MP4 validation: expected \(info.duration, privacy: .public)s, got \(duration, privacy: .public)s, playable \(playable, privacy: .public), video \(video.count, privacy: .public), audio \(audio.count, privacy: .public)")
            throw OfflineVideoConversionError.failed
        }
        for track in video + audio {
            guard !(try await track.load(.formatDescriptions)).isEmpty else { throw OfflineVideoConversionError.failed }
        }
        let requiresReview = !matchesSource || needsReview
        guard requiresReview || probeFrames else { return false }
        let pictures = AVAssetImageGenerator(asset: asset)
        pictures.maximumSize = CGSize(width: 320, height: 320)
        let videoRange = try await video[0].load(.timeRange)
        let videoStart = videoRange.start.seconds, videoDuration = videoRange.duration.seconds
        guard videoStart.isFinite, videoDuration.isFinite, videoDuration > 0 else { throw OfflineVideoConversionError.failed }
        for portion in [0.05, 0.5, 0.95] {
            try Task.checkCancellation()
            let time = CMTime(seconds: videoStart + videoDuration * portion, preferredTimescale: 600)
            let frame = try await pictures.image(at: time)
            guard frame.image.width > 0, frame.image.height > 0 else { throw OfflineVideoConversionError.failed }
        }
        if requiresReview {
            logger.notice("Keeping a playable MP4 for review: expected \(info.duration, privacy: .public)s, got \(duration, privacy: .public)s, audio tracks \(audio.count, privacy: .public)")
        }
        return requiresReview
    }
}

/// Exports outlive the Files and Downloads views. Limit concurrent I/O and
/// register each request with the background service when it starts.
@MainActor final class OfflineVideoExportQueue: ObservableObject {
    static let shared = OfflineVideoExportQueue()

    enum Destination {
        case folder(URL)
        case download(BrowserDownloadItem)
        case deferredDownload(BrowserDownloadItem)
    }

    enum Status {
        case queued
        case exporting(OfflineVideoConversionService.Phase, FileOperationProgress)
        case savedWithWarning
        case failed(String)
    }

    private struct Request {
        let operation: FileOperationProgress
        let start: AsyncStream<Void>.Continuation
        let initialPhase: OfflineVideoConversionService.Phase
    }

    @Published private var statuses: [String: Status] = [:]
    private var requests: [String: Request] = [:]
    private var waiting: [String] = []
    private var running: Set<String> = []
    private var deferredDownloadID: UUID?
    let didSave = PassthroughSubject<URL, Never>()

    var hasPendingExports: Bool { !requests.isEmpty }

    func status(for source: URL) -> Status? {
        statuses[source.standardizedFileURL.path]
    }

    func isExporting(_ source: URL) -> Bool {
        requests[source.standardizedFileURL.path] != nil
    }

    func containsExport(in urls: [URL]) -> Bool {
        requests.keys.contains { LibraryFileActions.contains(URL(fileURLWithPath: $0), in: urls) }
    }

    func cancel(_ source: URL) {
        requests[source.standardizedFileURL.path]?.operation.progress.cancel()
    }

    func cancelAll() {
        for request in requests.values { request.operation.progress.cancel() }
    }

    func resumeDeferredDownloads() {
        guard UIApplication.shared.applicationState == .active, deferredDownloadID == nil else { return }
        let playing = MediaSession.shared.url
        guard let next = DownloadManagerService.shared.downloads.last(where: { item in
            item.status == .finished && item.pendingForegroundMP4 == true
                && OfflineVideoConversionService.supports(item.localURL) && !isExporting(item.localURL)
                && !(playing.map { LibraryFileActions.contains($0, in: [item.localURL]) } ?? false)
        }) else { return }
        enqueue(next.localURL, to: .deferredDownload(next))
    }

    func enqueue(_ source: URL, to destination: Destination, audioOnly: Bool = false) {
        let path = source.standardizedFileURL.path
        guard !isExporting(source),
              audioOnly ? OfflineVideoConversionService.canExtractAudio(source) : OfflineVideoConversionService.supports(source) else { return }
        let deferred: BrowserDownloadItem?
        if case .deferredDownload(let item) = destination {
            guard !audioOnly, deferredDownloadID == nil else { return }
            deferred = item
            deferredDownloadID = item.id
        } else {
            deferred = nil
        }
        let operation = FileOperationProgress()
        let (stream, start) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        operation.progress.cancellationHandler = { start.finish() }
        requests[path] = Request(operation: operation, start: start, initialPhase: audioOnly ? .extractingAudio : .preparing)
        waiting.append(path)
        statuses[path] = .queued
        startWaiting()

        Task {
            let manager = DownloadManagerService.shared
            var resumeNextDownload = false
            do {
                for await _ in stream { break }
                try operation.check()
                if deferred != nil, UIApplication.shared.applicationState != .active {
                    throw MediaExportBackgroundError.interrupted
                }
                let output = try await MediaExportBackgroundService.shared.perform(progress: operation.progress) { () async throws -> OfflineVideoConversionService.ExportedVideo? in
                    let directory: URL
                    switch destination {
                    case .folder(let folder): directory = folder
                    case .download, .deferredDownload:
                        directory = FileManager.default.temporaryDirectory
                            .appendingPathComponent("SouloMP4Export-\(UUID())", isDirectory: true)
                    }
                    defer {
                        switch destination {
                        case .folder: break
                        case .download, .deferredDownload:
                            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
                        }
                    }
                    let exported: OfflineVideoConversionService.ExportedVideo
                    if audioOnly {
                        let audio = try await OfflineVideoConversionService.extractAudio(from: source, into: directory, operation: operation)
                        exported = .init(url: audio, needsReview: false)
                    } else {
                        exported = try await OfflineVideoConversionService.exportNativeMP4(
                            from: source, into: directory, transcoding: deferred == nil ? .manual : .detectedFormatChanges,
                            keepPlayableCopy: deferred == nil, operation: operation
                        ) { phase in
                            self.statuses[path] = .exporting(phase, operation)
                        }
                    }
                    try operation.check()
                    if let deferred {
                        guard let committed = try manager.adoptDeferredMP4(from: exported.url, original: deferred) else { return nil }
                        return OfflineVideoConversionService.ExportedVideo(url: committed, needsReview: false)
                    }
                    var result = exported
                    if case .download(let original) = destination {
                        guard manager.downloads.contains(where: {
                            $0.id == original.id && $0.localURL.standardizedFileURL.path == path
                        }) else { throw ReadingToolError.canceled }
                        let adopted = try manager.addConvertedVideo(from: exported.url, original: original,
                                                                    keepExportedName: exported.needsReview, audioOnly: audioOnly)
                        result = OfflineVideoConversionService.ExportedVideo(url: adopted.localURL, needsReview: exported.needsReview)
                    }
                    if !audioOnly, !exported.needsReview, let original = manager.downloads.first(where: {
                        $0.pendingForegroundMP4 == true && $0.localURL.standardizedFileURL.path == path
                    }) { manager.clearPendingMP4(for: original) }
                    return result
                }
                statuses[path] = output?.needsReview == true ? .savedWithWarning : nil
                if let output { didSave.send(output.url) }
                resumeNextDownload = true
            } catch ReadingToolError.canceled {
                if let deferred { manager.clearPendingMP4(for: deferred) }
                statuses[path] = nil
            } catch is CancellationError {
                if let deferred { manager.clearPendingMP4(for: deferred) }
                statuses[path] = nil
            } catch MediaExportBackgroundError.interrupted where deferred != nil {
                statuses[path] = nil
            } catch {
                if let deferred { manager.clearPendingMP4(for: deferred) }
                let failure = error as NSError
                var message = failure.localizedDescription
                if let reason = failure.localizedFailureReason, reason != message {
                    message += "\n" + reason
                }
                statuses[path] = .failed(message)
                resumeNextDownload = true
            }
            requests[path] = nil
            waiting.removeAll { $0 == path }
            running.remove(path)
            if deferred != nil { deferredDownloadID = nil }
            startWaiting()
            if resumeNextDownload { resumeDeferredDownloads() }
        }
    }

    private func startWaiting() {
        while running.count < 2, !waiting.isEmpty {
            let path = waiting.removeFirst()
            guard let request = requests[path], !request.operation.progress.isCancelled else { continue }
            running.insert(path)
            statuses[path] = .exporting(request.initialPhase, request.operation)
            request.start.yield(())
            request.start.finish()
        }
    }
}

/// The offline downloader stores byte ranges as separate local files. Rebuild
/// their fragmented MP4 tracks in playlist order without fetching the origin.
private enum LocalHLSExport {
    struct Playlists {
        let root: URL
        let video: URL
        let audio: URL?
    }
    private struct Rendition {
        let files: [URL]
        let duration: Double
    }
    struct Track: Sendable {
        let url: URL
        let duration: Double
    }
    struct FragmentedMedia: Sendable {
        let video: Track
        let audio: Track?
    }

    static func playlists(in bundle: URL) throws -> Playlists {
        let playlist = try LocalHLSMedia.playlistURL(for: bundle)
        let root = bundle.standardizedFileURL.resolvingSymlinksInPath()
        let lines = try read(playlist)
        // A saved master already describes the rendition(s) downloaded by Soulo.
        let variants = lines.indices.filter { lines[$0].hasPrefix("#EXT-X-STREAM-INF:") }
        guard let selected = variants.first else { return .init(root: root, video: playlist, audio: nil) }
        guard variants.count == 1, lines.indices.contains(selected + 1) else { throw OfflineVideoConversionError.failed }
        let video = try localFile(lines[selected + 1], relativeTo: playlist, root: root)
        let audioGroup = AuthenticatedHLSDownloadService.attributes(lines[selected])["AUDIO"]
        guard let audioGroup else { return .init(root: root, video: video, audio: nil) }
        let audio = lines.lazy.filter { $0.hasPrefix("#EXT-X-MEDIA:") }
            .map(AuthenticatedHLSDownloadService.attributes)
            .first { $0["TYPE"] == "AUDIO" && $0["GROUP-ID"] == audioGroup }
        guard let audioURI = audio?["URI"] else { throw OfflineVideoConversionError.failed }
        return try .init(root: root, video: video, audio: localFile(audioURI, relativeTo: playlist, root: root))
    }

    static func stageFragments(_ playlists: Playlists, in directory: URL, operation: FileOperationProgress,
                               progress: Progress) throws -> FragmentedMedia? {
        guard let video = try rendition(playlists.video, root: playlists.root) else { return nil }
        let audio = try playlists.audio.flatMap { try rendition($0, root: playlists.root) }
        guard playlists.audio == nil || audio != nil else { throw OfflineVideoConversionError.failed }
        progress.totalUnitCount = Int64(video.files.count + (audio?.files.count ?? 0))
        let picture = try stage(video, at: directory.appendingPathComponent("picture.mp4"), operation: operation, progress: progress)
        let sound = try audio.map { try stage($0, at: directory.appendingPathComponent("sound.m4a"), operation: operation, progress: progress) }
        return FragmentedMedia(video: picture, audio: sound)
    }

    private static func rendition(_ playlist: URL, root: URL) throws -> Rendition? {
        let lines = try read(playlist)
        let maps = lines.filter { $0.hasPrefix("#EXT-X-MAP:") }
        guard let map = maps.first else { return nil }
        let attributes = AuthenticatedHLSDownloadService.attributes(map)
        guard maps.count == 1, let initialization = attributes["URI"], attributes["BYTERANGE"] == nil,
              lines.contains("#EXT-X-ENDLIST"), !lines.contains(where: {
                  $0.hasPrefix("#EXT-X-BYTERANGE:") || $0 == "#EXT-X-DISCONTINUITY"
                      || ($0.hasPrefix("#EXT-X-KEY:") && AuthenticatedHLSDownloadService.attributes($0)["METHOD"] != "NONE")
              }) else { throw OfflineVideoConversionError.failed }
        let names = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        let durations = lines.filter { $0.hasPrefix("#EXTINF:") }.compactMap { $0.dropFirst(8).split(separator: ",").first.flatMap(Double.init) }
        let duration = durations.reduce(0, +)
        guard names.count == durations.count, !names.isEmpty, names.count <= 10_000,
              durations.allSatisfy({ $0.isFinite && $0 > 0 }), duration.isFinite else { throw OfflineVideoConversionError.failed }
        let files = try ([initialization] + names).map { try localFile($0, relativeTo: playlist, root: root) }
        return Rendition(files: files, duration: duration)
    }

    private static func stage(_ rendition: Rendition, at url: URL, operation: FileOperationProgress,
                              progress: Progress) throws -> Track {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        for file in rendition.files {
            try autoreleasepool {
                let input = try FileHandle(forReadingFrom: file)
                defer { try? input.close() }
                while let bytes = try input.read(upToCount: 256 * 1024), !bytes.isEmpty {
                    try Task.checkCancellation(); try operation.check()
                    try output.write(contentsOf: bytes)
                }
            }
            progress.completedUnitCount += 1
        }
        return Track(url: url, duration: rendition.duration)
    }

    private static func read(_ playlist: URL) throws -> [String] {
        guard let size = try playlist.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4 * 1_024 * 1_024 else {
            throw OfflineVideoConversionError.failed
        }
        let text = try String(contentsOf: playlist, encoding: .utf8)
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard lines.first == "#EXTM3U" else { throw OfflineVideoConversionError.failed }
        return lines
    }

    private static func localFile(_ name: String, relativeTo playlist: URL, root: URL) throws -> URL {
        let path = try FileSafety.relativePath(name.removingPercentEncoding ?? name)
        let url = playlist.deletingLastPathComponent().appendingPathComponent(path).standardizedFileURL
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size > 0 else {
            throw ReadingToolError.unsafePath
        }
        return url
    }
}

/// One synchronous worker runs the bundled script in an interpreter without JIT.
/// Only media chunks cross the bridge. The worker owns the destination file.
private final class HLSMP4Transmuxer {
    struct Info: Sendable { let duration: Double; let audio: Bool }
    struct Clip: Sendable { let url: URL; let info: Info }
    private final class Output {
        let file: FileHandle
        var failure: Error?
        var written = 0

        init(file: FileHandle) { self.file = file }
        deinit { try? file.close() }

        static let write: SouloHLSMuxWrite = { context, bytes, count in
            guard let context, let bytes else { return false }
            let output = Unmanaged<Output>.fromOpaque(context).takeUnretainedValue()
            do {
                // The QuickJS buffer remains valid for the synchronous write.
                let fragment = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: count, deallocator: .none)
                try output.file.write(contentsOf: fragment)
                output.written += count
                return true
            } catch {
                output.failure = error
                return false
            }
        }
    }

    private let engine: OpaquePointer
    private let output: Output
    private var formats = MPEGTSExportFormats()

    private init(output: URL) throws {
        guard let url = Bundle.main.url(forResource: "mux-7.1.0.min", withExtension: "js") else {
            throw OfflineVideoConversionError.failed
        }
        let library = try String(contentsOf: url, encoding: .utf8)
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let writer = Output(file: try FileHandle(forWritingTo: output))
        let writerContext = Unmanaged.passUnretained(writer).toOpaque()
        let handle = library.withCString { script in
            Self.setupScript.withCString { setup in
                soulo_hls_mux_create(script, library.utf8.count, setup, Self.setupScript.utf8.count, Output.write, writerContext)
            }
        }
        guard let handle else { throw OfflineVideoConversionError.failed }
        self.output = writer
        engine = handle
    }

    private static let setupScript = """
            var souloMux = new muxjs.mp4.Transmuxer();
            var souloFirst = true, souloFormat = null, souloSequence = 1;
            // Read box types directly as FourCC integers.
            var mvhd = 0x6d766864, tkhd = 0x746b6864, mdhd = 0x6d646864, mfhd = 0x6d666864;
            var moov = 0x6d6f6f76, trak = 0x7472616b, mdia = 0x6d646961, moof = 0x6d6f6f66;
            var mdat = 0x6d646174, traf = 0x74726166, tfhd = 0x74666864, tfdt = 0x74666474;
            var trun = 0x7472756e, sdtp = 0x73647470, souloPreviousVideo = null;
            function souloNormalize(bytes, initialization) {
                var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
                function boxes(start, end) {
                    while (start + 8 <= end) {
                        var size = view.getUint32(start), type = view.getUint32(start + 4);
                        if (size < 8 || start + size > end) throw new Error('Invalid box');
                        if (initialization && (type === mvhd || type === tkhd || type === mdhd)) {
                            var durationOffset = type === tkhd ? 28 : 24;
                            if (size < durationOffset + 4 || view.getUint8(start + 8) !== 0) throw new Error('Unsupported header');
                            // mux.js uses UINT32_MAX for MSE's unknown duration.
                            // A file must use zero, so AVFoundation derives it from its fragments.
                            view.setUint32(start + durationOffset, 0);
                        } else if (!initialization && type === mfhd) {
                            // Audio and video moofs share a sequence in MSE output.
                            // A single MP4 file needs an increasing sequence across both tracks.
                            if (size < 16) throw new Error('Invalid fragment header');
                            view.setUint32(start + 12, souloSequence++);
                        }
                        if (type === moov || type === trak || type === mdia || type === moof) boxes(start + 8, start + size);
                        start += size;
                    }
                    if (start !== end) throw new Error('Invalid box boundary');
                }
                boxes(0, bytes.byteLength);
                return bytes;
            }
            function souloChild(view, parent, end, type) {
                for (var offset = parent + 8; offset + 8 <= end;) {
                    var size = view.getUint32(offset);
                    if (size < 8 || offset + size > end) break;
                    if (view.getUint32(offset + 4) === type) return offset;
                    offset += size;
                }
                return -1;
            }
            function souloVideoFragment(bytes) {
                var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
                var moofSize = view.getUint32(0);
                if (moofSize + 8 > bytes.length || view.getUint32(moofSize + 4) !== mdat) return bytes;
                var track = souloChild(view, 0, moofSize, traf);
                if (track < 0 || track + view.getUint32(track) !== moofSize) return bytes;
                var id = souloChild(view, track, moofSize, tfhd);
                var time = souloChild(view, track, moofSize, tfdt);
                var run = souloChild(view, track, moofSize, trun);
                var dependencies = souloChild(view, track, moofSize, sdtp);
                // mux.js emits a single run of H.264 samples with explicit
                // duration, size, flags and composition offset, plus sdtp.
                if (id < 0 || time < 0 || run < 0 || dependencies < 0 ||
                    view.getUint32(id) < 16 || view.getUint32(time) !== 20 ||
                    view.getUint8(time + 8) !== 1 || view.getUint32(run) < 20 ||
                    view.getUint32(run + 8) !== 0xf01) return bytes;
                var count = view.getUint32(run + 12);
                if (!count || view.getUint32(run) !== 20 + count * 16 ||
                    view.getUint32(dependencies) !== 12 + count ||
                    dependencies !== run + view.getUint32(run) || dependencies + 12 + count !== moofSize ||
                    view.getInt32(run + 16) !== moofSize + 8) return bytes;
                var start = view.getUint32(time + 12) * 0x100000000 + view.getUint32(time + 16);
                var trackID = view.getUint32(id + 12), entries = run + 20, payload = moofSize + 8;
                var cursor = payload;
                var dts = start;
                for (var index = 0; index < count; index++) {
                    var entry = entries + index * 16;
                    var duration = view.getUint32(entry);
                    var size = view.getUint32(entry + 4);
                    if (!duration || !size || cursor + size > bytes.length || !Number.isSafeInteger(dts + duration)) return bytes;
                    dts += duration;
                    cursor += size;
                }
                if (cursor !== bytes.length) return bytes;
                var previous = souloPreviousVideo;
                souloPreviousVideo = { track: trackID, start: start, end: dts, entries: entries, payload: payload, view: view, bytes: bytes };
                if (!previous || previous.track !== trackID || start < previous.start ||
                    start >= previous.end || dts <= previous.end) return bytes;
                var oldTime = previous.start, oldEntry = previous.entries, oldPayload = previous.payload;
                while (oldTime < start) {
                    oldTime += previous.view.getUint32(oldEntry);
                    oldPayload += previous.view.getUint32(oldEntry + 4);
                    oldEntry += 16;
                }
                if (oldTime !== start) return bytes;
                var dropped = 0;
                var payloadStart = payload;
                // Some HLS packagers repeat the last GOP across segments.
                // Remove only samples with identical timing and compressed bytes.
                while (oldTime < previous.end) {
                    var nextEntry = entries + dropped * 16;
                    var sampleSize = view.getUint32(nextEntry + 4);
                    for (var field = 0; field < 16; field += 4) {
                        if (view.getUint32(nextEntry + field) !== previous.view.getUint32(oldEntry + field)) return bytes;
                    }
                    for (var byte = 0; byte < sampleSize; byte++) {
                        if (bytes[payloadStart + byte] !== previous.bytes[oldPayload + byte]) return bytes;
                    }
                    oldTime += view.getUint32(nextEntry);
                    payloadStart += sampleSize;
                    oldPayload += sampleSize;
                    oldEntry += 16;
                    dropped++;
                }
                var removedHeaders = dropped * 17;
                var result = new Uint8Array(moofSize - removedHeaders + 8 + bytes.length - payloadStart);
                var output = new DataView(result.buffer);
                result.set(bytes.subarray(0, entries), 0);
                result.set(bytes.subarray(entries + dropped * 16, dependencies), entries);
                var newDependencies = dependencies - dropped * 16;
                result.set(bytes.subarray(dependencies, dependencies + 12), newDependencies);
                result.set(bytes.subarray(dependencies + 12 + dropped, moofSize + 8), newDependencies + 12);
                var newMoofSize = moofSize - removedHeaders;
                result.set(bytes.subarray(payloadStart), newMoofSize + 8);
                output.setUint32(0, newMoofSize);
                output.setUint32(track, view.getUint32(track) - removedHeaders);
                output.setUint32(run, view.getUint32(run) - dropped * 16);
                output.setUint32(run + 12, count - dropped);
                output.setInt32(run + 16, newMoofSize + 8);
                output.setUint32(time + 12, Math.floor(previous.end / 0x100000000));
                output.setUint32(time + 16, previous.end % 0x100000000);
                output.setUint32(newDependencies, view.getUint32(dependencies) - dropped);
                output.setUint32(newMoofSize, result.length - newMoofSize);
                return result;
            }
            function souloWriteFragments(bytes) {
                var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
                var writtenUntil = 0;
                for (var offset = 0; offset < bytes.length;) {
                    var data = offset + view.getUint32(offset);
                    if (view.getUint32(offset + 4) !== moof || data + 8 > bytes.length || view.getUint32(data + 4) !== mdat)
                        throw new Error('Invalid fragment pair');
                    var size = view.getUint32(data);
                    if (size < 8 || data + size > bytes.length) throw new Error('Invalid fragment data');
                    var end = data + size;
                    var fragment = bytes.subarray(offset, end);
                    var video = souloVideoFragment(fragment);
                    if (video !== fragment) {
                        if (offset > writtenUntil) souloWrite(bytes.subarray(writtenUntil, offset));
                        souloWrite(video);
                        writtenUntil = end;
                    }
                    offset = end;
                }
                if (writtenUntil < bytes.length) souloWrite(bytes.subarray(writtenUntil));
            }
            souloMux.on('data', function(segment) {
                var format = JSON.stringify(segment.info);
                if (souloFormat !== null && format !== souloFormat) souloRejectFormatChange();
                souloFormat = format;
                if (souloFirst) { souloWrite(souloNormalize(segment.initSegment, true)); souloFirst = false; }
                souloWriteFragments(souloNormalize(segment.data, false));
            });
            """

    deinit { soulo_hls_mux_destroy(engine) }

    static func write(playlist: URL, output: URL, operation: FileOperationProgress, progress: Progress) throws -> Info {
        let lines = try String(contentsOf: playlist, encoding: .utf8).components(separatedBy: .newlines)
        return try write(lines: lines, bundle: playlist.deletingLastPathComponent(), output: output,
                         operation: operation, progress: progress)
    }

    /// A decoder configuration change at an HLS discontinuity cannot share
    /// the first MP4 initialization segment. Build independently decodable
    /// sections and let AVFoundation normalize them into a single track.
    static func discontinuousParts(playlist: URL, in directory: URL, operation: FileOperationProgress,
                                   progress: Progress) throws -> [Clip] {
        let lines = try String(contentsOf: playlist, encoding: .utf8).components(separatedBy: .newlines)
        let parts = lines.split(separator: "#EXT-X-DISCONTINUITY").filter { part in
            part.contains { !$0.isEmpty && !$0.hasPrefix("#") }
        }
        guard (2...64).contains(parts.count) else { return [] }
        let sequence = lines.first { $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") }.flatMap { UInt64($0.dropFirst(22)) } ?? 0
        let keys = lines.filter { $0.hasPrefix("#EXT-X-KEY:") }
        guard keys.count <= 1 else { return [] }
        let bundle = playlist.deletingLastPathComponent()
        let count = lines.filter({ $0.hasPrefix("#EXTINF:") }).count
        progress.completedUnitCount = 0
        progress.totalUnitCount = Int64(count)
        var offset: UInt64 = 0
        var result: [Clip] = []
        for part in parts {
            try Task.checkCancellation()
            try operation.check()
            guard sequence <= UInt64.max - offset else { throw OfflineVideoConversionError.failed }
            let section = part.filter { !$0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") && !$0.hasPrefix("#EXT-X-KEY:") }
            let video = directory.appendingPathComponent("section-\(result.count).mp4")
            let segmentCount = section.filter({ $0.hasPrefix("#EXTINF:") }).count
            guard segmentCount > 0 else { throw OfflineVideoConversionError.failed }
            let partProgress = Progress(totalUnitCount: Int64(segmentCount))
            progress.addChild(partProgress, withPendingUnitCount: Int64(segmentCount))
            let info = try write(lines: ["#EXT-X-MEDIA-SEQUENCE:\(sequence + offset)"] + keys + section,
                bundle: bundle, output: video, operation: operation, progress: partProgress)
            result.append(Clip(url: video, info: info))
            offset += UInt64(segmentCount)
        }
        return result
    }

    private static func write(lines: [String], bundle: URL, output: URL, operation: FileOperationProgress,
                              progress: Progress) throws -> Info {
        let mux = try HLSMP4Transmuxer(output: output)
        let names = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        let durations = lines.filter { $0.hasPrefix("#EXTINF:") }.compactMap { $0.dropFirst(8).split(separator: ",").first.flatMap { Double($0) } }
        guard names.count == durations.count, !names.isEmpty else { throw OfflineVideoConversionError.failed }
        let keyLine = lines.first { $0.hasPrefix("#EXT-X-KEY:") }
        let key = try keyLine.map { _ in try Data(contentsOf: bundle.appendingPathComponent("key.bin")) }
        if let key, key.count != 16 { throw OfflineVideoConversionError.failed }
        let iv = keyLine.flatMap { $0.components(separatedBy: "IV=").dropFirst().first }.map { String($0.prefix(34)) }
        let sequence = lines.first { $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") }.flatMap { UInt64($0.dropFirst(22)) } ?? 0
        progress.totalUnitCount = Int64(names.count)
        var index = 0, discontinuity = false, elapsed = 0.0
        for line in lines {
            try Task.checkCancellation(); try operation.check()
            if line == "#EXT-X-DISCONTINUITY" { discontinuity = true }
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard line.range(of: #"^\d{6}\.ts$"#, options: .regularExpression) != nil,
                  index < names.count, sequence <= UInt64.max - UInt64(index) else { throw OfflineVideoConversionError.failed }
            if discontinuity {
                try mux.check(soulo_hls_mux_set_decode_time(mux.engine, (elapsed * 90000).rounded()))
                discontinuity = false
            }
            let input = bundle.appendingPathComponent(line)
            guard (try input.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 64 * 1024 * 1024 else { throw ReadingToolError.limit }
            try autoreleasepool {
                try mux.append(input, key: key, iv: try initializationVector(iv, sequence: sequence + UInt64(index)), operation: operation)
                try mux.check(soulo_hls_mux_flush(mux.engine))
            }
            elapsed += durations[index]; index += 1
            progress.completedUnitCount = Int64(index)
        }
        guard elapsed.isFinite, elapsed > 0, mux.output.written > 0, mux.formats.hasVideo else { throw OfflineVideoConversionError.failed }
        return Info(duration: elapsed, audio: mux.formats.hasAudio)
    }

    private static func initializationVector(_ value: String?, sequence: UInt64) throws -> Data {
        if let value {
            guard value.hasPrefix("0x"), value.count == 34 else { throw OfflineVideoConversionError.failed }
            let chars = Array(value.dropFirst(2))
            let bytes = stride(from: 0, to: 32, by: 2).compactMap { UInt8(String(chars[$0...($0 + 1)]), radix: 16) }
            guard bytes.count == 16 else { throw OfflineVideoConversionError.failed }
            return Data(bytes)
        }
        return Data(repeating: 0, count: 8) + withUnsafeBytes(of: sequence.bigEndian) { Data($0) }
    }

    private func append(_ url: URL, key: Data?, iv: Data, operation: FileOperationProgress) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var cryptor: CCCryptorRef?
        if let key {
            let status = key.withUnsafeBytes { keyBytes in
                iv.withUnsafeBytes { ivBytes in
                    CCCryptorCreate(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress, key.count, ivBytes.baseAddress, &cryptor)
                }
            }
            guard status == kCCSuccess else { throw OfflineVideoConversionError.failed }
        }
        defer { if let cryptor { CCCryptorRelease(cryptor) } }
        let chunkSize = 188 * 1_392 // Approximately 256 KiB, aligned to transport packets.
        let capacity = chunkSize + kCCBlockSizeAES128
        var buffer = cryptor == nil ? [] : [UInt8](repeating: 0, count: capacity)
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            try Task.checkCancellation(); try operation.check()
            if let cryptor {
                var count = 0
                let status = chunk.withUnsafeBytes { bytes in
                    buffer.withUnsafeMutableBytes { out in
                        CCCryptorUpdate(cryptor, bytes.baseAddress, chunk.count, out.baseAddress, capacity, &count)
                    }
                }
                guard status == kCCSuccess else { throw OfflineVideoConversionError.failed }
                if count > 0 { try push(Data(buffer.prefix(count))) }
            } else { try push(chunk) }
        }
        if let cryptor {
            var count = 0
            let status = buffer.withUnsafeMutableBytes { CCCryptorFinal(cryptor, $0.baseAddress, capacity, &count) }
            guard status == kCCSuccess else { throw OfflineVideoConversionError.failed }
            if count > 0 { try push(Data(buffer.prefix(count))) }
        }
        try formats.finishSegment()
    }

    private func push(_ data: Data) throws {
        try formats.append(data)
        try data.withUnsafeBytes { buffer in
            try check(soulo_hls_mux_push(engine, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count))
        }
    }

    private func check(_ succeeded: Bool) throws {
        guard !succeeded else { return }
        if let failure = output.failure { throw failure }
        if soulo_hls_mux_format_changed(engine) { throw OfflineVideoConversionError.requiresTranscoding }
        throw OfflineVideoConversionError.failed
    }
}

/// Read PAT/PMT sections before accepting a segment. Unknown audio/video codecs
/// must fail instead of quietly exporting a silent or incomplete movie.
struct MPEGTSExportFormats {
    private(set) var remainder = Data()
    private var sections: [Int: Data] = [:], pids = Set<Int>()
    private(set) var hasVideo = false, hasAudio = false

    mutating func append(_ data: Data) throws {
        let buffer = remainder.isEmpty ? data : remainder + data
        let count = buffer.count / 188
        try buffer.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for packet in 0..<count {
                let start = packet * 188
                guard bytes[start] == 0x47, bytes[start + 1] & 0x80 == 0 else { throw OfflineVideoConversionError.failed }
                let pid = Int(bytes[start + 1] & 31) << 8 | Int(bytes[start + 2])
                guard pid == 0 || pids.contains(pid) else { continue }
                let control = (bytes[start + 3] >> 4) & 3
                guard control & 1 != 0 else { continue }
                var offset = start + 4
                if control == 3 { offset += Int(bytes[offset]) + 1 }
                guard offset < start + 188 else { continue }
                if bytes[start + 1] & 0x40 != 0 {
                    let pointer = Int(bytes[offset]); offset += 1
                    guard offset + pointer <= start + 188 else { throw OfflineVideoConversionError.failed }
                    if pointer > 0, sections[pid] != nil {
                        sections[pid]!.append(contentsOf: bytes[offset..<(offset + pointer)])
                        try consume(pid)
                    }
                    offset += pointer; sections[pid] = Data()
                } else if sections[pid] == nil {
                    continue
                }
                sections[pid, default: Data()].append(contentsOf: bytes[offset..<(start + 188)])
                try consume(pid)
            }
        }
        // Rebase the partial packet. Data.removeFirst can retain the consumed offset
        // and backing storage, causing long exports to fail on a later append.
        remainder = Data(buffer.suffix(buffer.count % 188))
    }

    private mutating func consume(_ pid: Int) throws {
        while var section = sections[pid], section.count >= 3, section.first != 0xff {
            let length = Int(section[1] & 15) << 8 | Int(section[2])
            guard length >= 4, length <= 1021 else { throw OfflineVideoConversionError.failed }
            guard section.count >= length + 3 else { return }
            let body = Array(section.prefix(length + 3)), end = body.count - 4
            section.removeFirst(length + 3); sections[pid] = Data(section)
            if pid == 0, body[0] == 0, end >= 8 {
                for index in stride(from: 8, to: end - 3, by: 4) where body[index] != 0 || body[index + 1] != 0 {
                    pids.insert(Int(body[index + 2] & 31) << 8 | Int(body[index + 3]))
                }
            } else if body[0] == 2, end >= 12 {
                var index = 12 + (Int(body[10] & 15) << 8 | Int(body[11]))
                var video = 0, audio = 0
                while index + 5 <= end {
                    switch body[index] {
                    case 0x1b: video += 1
                    case 0x0f: audio += 1
                    case 0x15, 0x86: break // Timed metadata, not an audio or video track.
                    default: throw OfflineVideoConversionError.failed
                    }
                    index += 5 + (Int(body[index + 3] & 15) << 8 | Int(body[index + 4]))
                }
                guard index == end, video == 1, audio <= 1 else { throw OfflineVideoConversionError.failed }
                if hasVideo, hasAudio != (audio == 1) { throw OfflineVideoConversionError.failed }
                hasVideo = true; hasAudio = audio == 1
            }
        }
        if sections[pid]?.first == 0xff { sections[pid] = nil }
    }

    func finishSegment() throws {
        guard remainder.isEmpty, hasVideo else { throw OfflineVideoConversionError.failed }
    }
}
