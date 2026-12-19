import AVFoundation
import ImageIO
import XCTest
@testable import Soulo

@MainActor
final class VideoClipCaptureTests: XCTestCase {
    private func image(_ index: Int, size: CGSize = CGSize(width: 321, height: 181)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.yellow.setFill()
            context.fill(CGRect(x: CGFloat(index * 4), y: 4, width: 32, height: size.height - 8))
            context.fill(CGRect(x: 2, y: 0, width: 1, height: size.height))
        }
    }

    func testGIFDurationLimitsAndDefaultsAreIndependentOfLivePhoto() {
        XCTAssertEqual(VideoClip.Recording.gif().seconds, 3)
        for seconds in 1...15 {
            XCTAssertEqual(VideoClip.Recording.gif(seconds: seconds).seconds, seconds)
        }
        for invalid in [Int.min, 0, 16, Int.max] {
            XCTAssertEqual(VideoClip.Recording.gif(seconds: invalid).seconds, 3)
        }
        XCTAssertEqual(VideoClip.Recording.livePhoto.seconds, 3)
    }

    func testLongestGIFPreservesFullResolutionAndTimingInPreview() async throws {
        let width = VideoClip.Format.gif.maximumDimension
        XCTAssertEqual(width, 1280)
        var index = 0
        let clip = try await VideoClipCapture().record(.gif(seconds: 15)) {
            index += 1
            return self.image(index, size: CGSize(width: width, height: width * 9 / 16))
        }
        let preview = try await VideoGIFPreview(url: clip.photo)
        let count = await preview.count
        XCTAssertGreaterThan(count, 30)
        XCTAssertLessThanOrEqual(count, 150)
        var duration = 0.0
        for i in 0..<count {
            let frame = try await preview.frame(at: i)
            XCTAssertEqual(frame.image.width, 1280)
            XCTAssertEqual(frame.image.height, 720)
            duration += frame.delay
        }
        XCTAssertEqual(duration, 15, accuracy: 0.01)
        let first = try await preview.frame(at: 0)
        // The one-pixel yellow line must remain distinct from its blue neighbors.
        let strip = try XCTUnwrap(first.image.cropping(to: CGRect(x: 1, y: 0, width: 3, height: 1)))
        let context = try XCTUnwrap(CGContext(data: nil, width: 3, height: 1, bitsPerComponent: 8,
            bytesPerRow: 12, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 3, height: 1))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertLessThan(pixels[0], 32)
        XCTAssertGreaterThan(pixels[4], 224)
        XCTAssertLessThan(pixels[8], 32)
    }

    func testGIFContainsMultipleTimedFramesAndSurvivesSlowRead() async throws {
        var index = 0
        let clip = try await VideoClipCapture().record(.gif()) {
            index += 1
            if index == 3 { try await Task.sleep(for: .milliseconds(250)) }
            return self.image(index)
        }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(clip.photo as CFURL, nil))
        let count = CGImageSourceGetCount(source)
        XCTAssertGreaterThan(count, 2)
        XCTAssertLessThanOrEqual(count, 30)
        let image = try XCTUnwrap(LocalImagePreview.decode(clip.photo))
        XCTAssertEqual(image.images?.count, count)
        XCTAssertEqual(image.duration, 3, accuracy: 0.1)
        let preview = try await VideoGIFPreview(url: clip.photo)
        let frame = try await preview.frame(at: 0)
        XCTAssertEqual(frame.image.width, 321)
        XCTAssertNil(clip.movie)
    }

    func testLivePhotoCanBeOpenedByPhotosAndHasThreeSecondsOfVideo() async throws {
        var index = 0
        let clip = try await VideoClipCapture().record(.livePhoto) {
            index += 1
            return self.image(index)
        }
        let movie = try XCTUnwrap(clip.movie)
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 3, accuracy: 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .metadata)
        XCTAssertEqual(tracks.count, 1)
        let live = await VideoClipPreview.loadLivePhoto(photo: clip.photo, movie: movie)
        XCTAssertNotNil(live)
    }

    func testCancelledCaptureDoesNotKeepSampling() async throws {
        var count = 0
        let task = Task {
            try await VideoClipCapture().record(.gif()) {
                count += 1
                return self.image(count)
            }
        }
        while count == 0 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled recording produced a preview")
        } catch is CancellationError {}
        XCTAssertEqual(count, 1)
    }
}
