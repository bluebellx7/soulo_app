import AVFoundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// Files stay private to the preview until the user explicitly saves them.
final class VideoClip: Sendable {
    enum Format: Sendable {
        case gif, livePhoto

        var name: String { self == .gif ? "GIF" : ToolText.text("media_live_photo") }
        var maximumDimension: CGFloat { self == .gif ? 1280 : 960 }
        var fps: Int { self == .gif ? 10 : 15 }
    }

    /// Freeze the duration at the tap so the timer and encoder always agree.
    struct Recording: Sendable {
        static let gifSecondsRange = 1...15
        static let defaultGIFSeconds = 3
        static let livePhoto = Self(format: .livePhoto, seconds: 3)

        let format: Format
        let seconds: Int

        private init(format: Format, seconds: Int) {
            self.format = format
            self.seconds = seconds
        }

        static func gif(seconds: Int = defaultGIFSeconds) -> Self {
            Self(format: .gif, seconds: gifSecondsRange.contains(seconds) ? seconds : defaultGIFSeconds)
        }
    }

    let format: Format
    let photo: URL
    let movie: URL?
    private let directory: URL

    fileprivate init(_ format: Format) throws {
        self.format = format
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        photo = directory.appendingPathComponent(format == .gif ? "clip.gif" : "clip.jpg")
        movie = format == .livePhoto ? directory.appendingPathComponent("clip.mov") : nil
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func save() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "Soulo.VideoClip", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: AppLocalization.string("web_capture_photo_permission")])
        }
        try Task.checkCancellation()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: self.photo, options: nil)
            if let movie = self.movie { request.addResource(with: .pairedVideo, fileURL: movie, options: nil) }
        }
    }
}

/// Sample the rendered video, never the screen, microphone or original URL.
/// Only one frame is in flight. Encoding runs off the player/UI executor.
actor VideoClipCapture {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    func record(_ recording: VideoClip.Recording, frame: @MainActor () async throws -> UIImage) async throws -> VideoClip {
        let format = recording.format
        let clip = try VideoClip(format)
        let clock = ContinuousClock()
        let count = recording.seconds * format.fps
        let first = try await frame()
        try Task.checkCancellation()
        let writer = try clip.movie.map { try LiveWriter(movie: $0, cover: clip.photo, image: first) }
        let gif = try writer == nil ? GIFWriter(url: clip.photo, count: count) : nil
        defer { writer?.cancelIfNeeded() }
        let start = clock.now
        var index = 0
        while index < count {
            let deadline = start.advanced(by: .seconds(Double(index) / Double(format.fps)))
            try await clock.sleep(until: deadline)
            let image = index == 0 ? first : try await frame()
            try Task.checkCancellation()
            // Skip missed deadlines instead of queuing work behind slow decoders.
            let elapsed = start.duration(to: clock.now)
            let time = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let tick = min(count - 1, max(index, Int(time * Double(format.fps))))
            try autoreleasepool {
                guard let cg = image.cgImage else { throw ReadingToolError.unsupported }
                let mirrored = image.imageOrientation == .upMirrored
                if let writer {
                    let source = CIImage(cgImage: cg).oriented(mirrored ? .upMirrored : .up)
                    try writer.append(source, tick: tick, fps: format.fps)
                }
                if let gif { try gif.append(cg, mirrored: mirrored, tick: tick, fps: format.fps) }
            }
            index = tick + 1
        }
        try Task.checkCancellation()
        try gif?.finish(count: count, fps: format.fps)
        try await writer?.finish()
        try Task.checkCancellation()
        return clip
    }

    private final class GIFWriter {
        let output: CGImageDestination
        private var last: (image: CGImage, tick: Int)?

        init(url: URL, count: Int) throws {
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString,
                                                                  count, nil) else { throw ReadingToolError.unsupported }
            output = destination
            // A shared palette makes ImageIO revisit every decoded frame at finalization.
            // Use per-frame palettes so long HD clips can be written incrementally.
            CGImageDestinationSetProperties(output, [kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0, kCGImagePropertyGIFHasGlobalColorMap: false
            ]] as CFDictionary)
        }

        private func flush(until tick: Int, fps: Int) {
            guard let last else { return }
            let delay = Double(tick - last.tick) / Double(fps)
            CGImageDestinationAddImage(output, last.image, [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFHasGlobalColorMap: false
                ]
            ] as CFDictionary)
        }

        func append(_ image: CGImage, mirrored: Bool, tick: Int, fps: Int) throws {
            flush(until: tick, fps: fps)
            // The player already provides a bounded frame. Only render again for mirroring.
            if mirrored {
                let source = CIImage(cgImage: image).oriented(.upMirrored)
                guard let flipped = context.createCGImage(source, from: source.extent) else { throw ReadingToolError.unsupported }
                last = (flipped, tick)
            } else {
                last = (image, tick)
            }
        }

        func finish(count: Int, fps: Int) throws {
            flush(until: count, fps: fps)
            guard CGImageDestinationFinalize(output) else { throw ReadingToolError.unsupported }
        }
    }

    private final class LiveWriter {
        private let seconds = VideoClip.Recording.livePhoto.seconds
        private let id = UUID().uuidString
        private let cover: URL
        private let movie: AVAssetWriter
        private let video: AVAssetWriterInput
        private let pixels: AVAssetWriterInputPixelBufferAdaptor
        private let marker: AVAssetWriterInputMetadataAdaptor
        private let size: CGSize
        private var hasCover = false

        init(movie url: URL, cover: URL, image: UIImage) throws {
            self.cover = cover
            guard let frame = image.cgImage else { throw ReadingToolError.unsupported }
            let w = frame.width / 2 * 2, h = frame.height / 2 * 2
            guard min(w, h) >= 16 else { throw ReadingToolError.unsupported }
            size = CGSize(width: w, height: h)
            movie = try AVAssetWriter(outputURL: url, fileType: .mov)
            let contentID = AVMutableMetadataItem()
            contentID.identifier = .quickTimeMetadataContentIdentifier
            contentID.dataType = kCMMetadataBaseDataType_UTF8 as String
            contentID.value = id as NSString
            movie.metadata = [contentID]
            video = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h
            ])
            video.expectsMediaDataInRealTime = true
            pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ])
            var description: CMMetadataFormatDescription?
            let specification = [
                kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
                kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String
            ]
            guard CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault,
                metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [specification] as CFArray,
                formatDescriptionOut: &description) == noErr, let description else { throw ReadingToolError.unsupported }
            let metadata = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
            marker = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadata)
            guard movie.canAdd(video) else { throw ReadingToolError.unsupported }
            movie.add(video)
            guard movie.canAdd(metadata) else { throw ReadingToolError.unsupported }
            movie.add(metadata)
            guard movie.startWriting() else { throw movie.error ?? ReadingToolError.unsupported }
            movie.startSession(atSourceTime: .zero)
        }

        func append(_ image: CIImage, tick: Int, fps: Int) throws {
            guard movie.status == .writing else { throw movie.error ?? ReadingToolError.unsupported }
            guard video.isReadyForMoreMediaData else { return }
            var buffer: CVPixelBuffer?
            guard let pool = pixels.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                throw ReadingToolError.unsupported
            }
            let frame = image.transformed(by: .init(scaleX: size.width / image.extent.width, y: size.height / image.extent.height))
            let time = CMTime(value: Int64(tick), timescale: Int32(fps))
            context.render(frame, to: buffer)
            guard pixels.append(buffer, withPresentationTime: time) else { throw movie.error ?? ReadingToolError.unsupported }
            if !hasCover, tick >= seconds * fps / 2 {
                try writeCover(frame, at: time, fps: fps)
                hasCover = true
            }
        }

        private func writeCover(_ frame: CIImage, at time: CMTime, fps: Int) throws {
            guard let cg = context.createCGImage(frame, from: CGRect(origin: .zero, size: size)),
                  let jpeg = CGImageDestinationCreateWithURL(cover as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw ReadingToolError.unsupported }
            CGImageDestinationAddImage(jpeg, cg, [kCGImagePropertyMakerAppleDictionary: ["17": id]] as CFDictionary)
            guard CGImageDestinationFinalize(jpeg) else { throw ReadingToolError.unsupported }
            let still = AVMutableMetadataItem()
            still.identifier = AVMetadataIdentifier(rawValue: "mdta/com.apple.quicktime.still-image-time")
            still.dataType = kCMMetadataBaseDataType_SInt8 as String
            still.value = NSNumber(value: Int8(0))
            let range = CMTimeRange(start: time, duration: CMTime(value: 1, timescale: Int32(fps)))
            guard marker.append(AVTimedMetadataGroup(items: [still], timeRange: range)) else {
                throw movie.error ?? ReadingToolError.unsupported
            }
            marker.assetWriterInput.markAsFinished()
        }

        func finish() async throws {
            guard hasCover else { throw ReadingToolError.unsupported }
            video.markAsFinished()
            movie.endSession(atSourceTime: CMTime(value: Int64(seconds), timescale: 1))
            await movie.finishWriting()
            guard movie.status == .completed else { throw movie.error ?? ReadingToolError.unsupported }
        }

        func cancelIfNeeded() {
            if movie.status == .writing { movie.cancelWriting() }
        }
    }
}
