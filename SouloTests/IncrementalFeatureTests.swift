import XCTest
import AVFoundation
import AVKit
import SwiftUI
import Combine
import WebKit
import UniformTypeIdentifiers
@testable import Soulo

final class IncrementalFeatureTests: XCTestCase {
    @MainActor func testEpisodeGridFitsNumbersAndCapsLongLabels() {
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        XCTAssertEqual(EpisodeGridSizing.minimumWidth(titles: ["01", "36"], font: font), 52)
        let normal = EpisodeGridSizing.minimumWidth(titles: ["Episode 1", "Episode 12"], font: font)
        XCTAssertGreaterThan(normal, 52)
        XCTAssertLessThanOrEqual(normal, 140)
        XCTAssertEqual(EpisodeGridSizing.minimumWidth(titles: [String(repeating: "Long episode title ", count: 20)], font: font), 140)
    }

    func testNextEpisodeFollowsTheCurrentPlaylist() {
        let episodes = [FileVideoEpisode(id: "a", title: "Episode 1"),
                        FileVideoEpisode(id: "b", title: "Special"),
                        FileVideoEpisode(id: "c", title: "Episode 2")]
        func playlist(selectedID: String) -> FileVideoPlaylist {
            FileVideoPlaylist(episodes: episodes, selectedID: selectedID, select: { _ in })
        }
        XCTAssertEqual(playlist(selectedID: "a").nextEpisode, episodes[1])
        XCTAssertEqual(playlist(selectedID: "b").nextEpisode, episodes[2])
        XCTAssertNil(playlist(selectedID: "c").nextEpisode)
        XCTAssertNil(playlist(selectedID: "").nextEpisode)
        XCTAssertNil(playlist(selectedID: "different-source").nextEpisode)
    }

    func testHoldSpeedDefaultsAndRejectsInvalidSavedValues() throws {
        let suite = "HoldSpeed-\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(VideoPlaybackPreferences.holdSpeed(in: defaults), 2)
        for rate in VideoPlaybackPreferences.holdSpeeds {
            defaults.set(rate, forKey: VideoPlaybackPreferences.holdSpeedKey)
            XCTAssertEqual(VideoPlaybackPreferences.holdSpeed(in: defaults), rate)
        }
        for rate in [-1.0, 0, 0.5, 1, 8, Double.nan, Double.infinity] {
            defaults.set(rate, forKey: VideoPlaybackPreferences.holdSpeedKey)
            XCTAssertEqual(VideoPlaybackPreferences.holdSpeed(in: defaults), 2)
        }
    }

    func testSeekKeepsTargetWhileBufferingAndReleasesOnArrivalOrTimeout() {
        let start = ContinuousClock.now, seek = VideoPlaybackSeek(target: 120, started: start)
        XCTAssertTrue(seek.isPending(actual: 8, now: start.advanced(by: .seconds(3))))
        XCTAssertTrue(seek.isPending(actual: 35, now: start.advanced(by: .seconds(8))))
        XCTAssertFalse(seek.isPending(actual: 120.3, now: start.advanced(by: .seconds(9))))
        XCTAssertFalse(seek.isPending(actual: 8, now: start.advanced(by: .seconds(21))))
    }

    @MainActor func testNativePlayerHandoffKeepsPausedPositionNearTheEnd() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared, defaults = UserDefaults.standard
        let oldRate = defaults.object(forKey: "media.rate"), previousRate = session.rate, key = MediaSession.positionKey(video)
        let oldPosition = defaults.object(forKey: key)
        session.stop(); session.setBackgrounded(false); session.setRate(1)
        defer {
            session.setRate(previousRate); session.stop(); defaults.set(oldRate, forKey: "media.rate")
            defaults.set(oldPosition, forKey: key)
        }
        let duration = try await AVURLAsset(url: video).load(.duration).seconds
        let target = duration - 1.2
        session.open(url: video, persistPosition: false, startAt: target, autoplay: false)
        try await wait { session.player.currentItem?.status == .readyToPlay }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(session.player.currentTime().seconds, target, accuracy: 0.15,
                       "An explicit decoder handoff must retain even the last two seconds")
        XCTAssertEqual(session.elapsed, target, accuracy: 0.2)
        XCTAssertFalse(session.isPlaybackRequested)
        XCTAssertEqual(session.player.rate, 0)
        session.play()
        try await wait { session.player.currentTime().seconds > target + 0.2 }
        session.pause()

        // A normal reopen still restarts an almost-finished saved video.
        defaults.set(target, forKey: key)
        session.open(url: video, persistPosition: true, autoplay: false)
        try await wait { session.player.currentItem?.status == .readyToPlay }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(session.player.currentTime().seconds, 0, accuracy: 0.15)
    }

    @MainActor func testSouloPlayerHandoffKeepsPausedPositionNearTheEndAndReturnsToSystem() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared, defaults = UserDefaults.standard
        let oldRate = defaults.object(forKey: "media.rate"), previousRate = session.rate, oldLoop = session.loop
        session.stop(); session.setBackgrounded(false); session.setRate(1); session.loop = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene), root = UIViewController()
        window.rootViewController = root; window.makeKeyAndVisible()
        let playback = MatroskaPlayback(); playback.attach(root.view)
        defer {
            session.setRate(previousRate); playback.stop(); session.stop(); session.loop = oldLoop
            defaults.set(oldRate, forKey: "media.rate")
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
        }
        let duration = try await AVURLAsset(url: video).load(.duration).seconds
        let target = duration - 1.2
        playback.open(video, startAt: target, autoplay: false)
        try await wait {
            playback.duration > 0 && playback.player?.isPlaying == false
                && abs((playback.player?.currentTime ?? 0) - target) < 0.35
        }
        let paused = (playback.player?.currentTime ?? 0)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual((playback.player?.currentTime ?? 0), target, accuracy: 0.35,
                       "Verify the decoder clock, not just the optimistic progress label")
        XCTAssertEqual((playback.player?.currentTime ?? 0), paused, accuracy: 0.1,
                       "The transferred video must remain paused")
        XCTAssertFalse(playback.isPlaybackRequested)
        XCTAssertFalse(playback.playing)
        session.restoreSystemFromSoulo()
        try await wait { session.player.currentItem?.status == .readyToPlay }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(session.soulo)
        XCTAssertEqual(session.player.currentTime().seconds, target, accuracy: 0.35)
        XCTAssertFalse(session.isPlaybackRequested)
        XCTAssertEqual(session.player.rate, 0)
        session.play()
        try await wait { session.player.currentTime().seconds > target + 0.2 }
        session.pause()
    }

    @MainActor func testLandscapeFullscreenUsesLandscapeForItsFirstLayout() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Exercises iPhone fullscreen entry")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        let owner = UUID()
        defer {
            SharedVideoFullscreenHost.current(in: window)?.dismiss(owner: owner)
            window.isHidden = true
            previous?.makeKeyAndVisible()
        }
        VideoOrientation.request(.portrait, in: scene) { XCTFail($0.localizedDescription) }
        try await wait { scene.interfaceOrientation == .portrait }
        var initialSize: CGSize?
        let probe = GeometryReader { geometry in
            Color.black.onAppear { if initialSize == nil { initialSize = geometry.size } }
        }
        var dismissalDirection: UIInterfaceOrientation?
        let host = try XCTUnwrap(SharedVideoFullscreenHost.present(owner: owner, in: window,
            content: AnyView(probe), identifier: "media.fullscreen.player", landscape: true,
            onClose: { _ in dismissalDirection = scene.interfaceOrientation }))
        try await wait { initialSize != nil }
        let size = try XCTUnwrap(initialSize)
        XCTAssertGreaterThan(size.width, size.height)
        try await wait { scene.interfaceOrientation.isLandscape }
        host.dismiss(owner: owner)
        XCTAssertTrue(window.subviews.contains { $0.accessibilityIdentifier == "media.fullscreen.source-cover" },
                      "Cover the browser until portrait layout is restored")
        try await wait { root.presentedViewController == nil }
        try await wait { dismissalDirection != nil }
        if let cover = window.subviews.first(where: { $0.accessibilityIdentifier == "media.fullscreen.source-cover" }) {
            XCTAssertTrue(root.view.accessibilityElementsHidden)
            XCTAssertTrue(window.accessibilityElementsHidden)
            XCTAssertTrue(cover.isUserInteractionEnabled)
        }
        XCTAssertEqual(dismissalDirection?.isLandscape, true, "Restore portrait after dismissing the video")
        await VideoOrientation.waitForRestoration(in: scene)
        XCTAssertEqual(scene.interfaceOrientation, .portrait)
        XCTAssertFalse(root.view.accessibilityElementsHidden)
        XCTAssertFalse(window.accessibilityElementsHidden)
        XCTAssertFalse(window.subviews.contains { $0.accessibilityIdentifier == "media.fullscreen.source-cover" })
    }

    @MainActor func testFullscreenWaitsForVideoDimensionsBeforeFirstLayout() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Exercises iPhone fullscreen entry")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let root = UIViewController(); window.rootViewController = root; window.makeKeyAndVisible()
        let owner = UUID()
        defer {
            SharedVideoFullscreenHost.current(in: window)?.dismiss(owner: owner)
            window.isHidden = true; previous?.makeKeyAndVisible()
        }
        VideoOrientation.request(.portrait, in: scene) { XCTFail($0.localizedDescription) }
        try await wait { scene.interfaceOrientation == .portrait }
        var initialSize: CGSize?
        let content = GeometryReader { geometry in
            Color.black.onAppear { if initialSize == nil { initialSize = geometry.size } }
        }
        var frameReady = false
        let host = try XCTUnwrap(SharedVideoFullscreenHost.present(owner: owner, in: window, content: AnyView(content),
            identifier: "media.fullscreen.player", landscape: nil, isFirstFrameReady: { frameReady }, onClose: { _ in }))
        func hasSourceCover(_ view: UIView?) -> Bool {
            guard let view else { return false }
            return view.accessibilityIdentifier == "media.fullscreen.source-cover" || view.subviews.contains { hasSourceCover($0) }
        }
        try await wait { root.presentedViewController === host.screen }
        XCTAssertNil(initialSize, "The waiting screen must not lay out video in portrait")
        XCTAssertEqual(host.screen?.view.backgroundColor, .clear)
        try await wait { hasSourceCover(host.screen?.view) }
        host.resolveVideoOrientation(owner: owner, landscape: true)
        try await wait { initialSize != nil }
        let dimensions = try XCTUnwrap(initialSize)
        XCTAssertGreaterThan(dimensions.width, dimensions.height)
        XCTAssertTrue(hasSourceCover(host.screen?.view), "Keep showing the source while the player prepares the first frame")
        frameReady = true
        try await wait { !hasSourceCover(host.screen?.view) }
        host.dismiss(owner: owner)
        try await wait { root.presentedViewController == nil }
        await VideoOrientation.waitForRestoration(in: scene)
    }

    @MainActor func testSoftwareDecoderOutputsFramesWithPortraitRotationMetadata() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac",
            withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let asset = AVURLAsset(url: fixture)
        let composition = AVMutableComposition()
        try await composition.insertTimeRange(CMTimeRange(start: .zero, duration: asset.load(.duration)),
                                              of: asset, at: .zero)
        let videoTrack = try XCTUnwrap(composition.tracks(withMediaType: .video).first)
        videoTrack.preferredTransform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0,
                                                          tx: videoTrack.naturalSize.height, ty: 0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let exporter = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        exporter.outputURL = url
        exporter.outputFileType = .mp4
        await withCheckedContinuation { continuation in exporter.exportAsynchronously { continuation.resume() } }
        XCTAssertEqual(exporter.status, .completed)

        let decoder = ExtendedPlaybackDecoder(url: url, context: nil, hls: false)
        defer { decoder.stop(retaining: nil) }
        decoder.play()
        try await wait { decoder.decodedFrameCount > 3 }
        XCTAssertGreaterThan(decoder.videoSize.height, decoder.videoSize.width)
    }

    @MainActor func testDecoderSwitchKeepsOneFullscreenWindowAndSourceMounted() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let root = UIViewController(); window.rootViewController = root; window.makeKeyAndVisible()
        let firstOwner = UUID(), nextOwner = UUID()
        var closed: [String] = []
        var reasons: [VideoFullscreenDismissal] = []
        defer {
            SharedVideoFullscreenHost.current(in: window)?.dismiss(owner: nextOwner)
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
        }
        let first = try XCTUnwrap(SharedVideoFullscreenHost.present(owner: firstOwner, in: window,
            content: AnyView(Color.black), identifier: "media.fullscreen.player", landscape: false,
            onClose: { _ in closed.append("old") }))
        try await wait { first.screen?.view.window === window }
        let controller = try XCTUnwrap(first.screen)
        XCTAssertTrue(root.view.window === window, "The destination decoder must be able to mount before the old player closes")
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        if isPhone {
            first.setLandscape(true)
            try await wait { scene.interfaceOrientation.isLandscape }
            XCTAssertEqual(controller.supportedInterfaceOrientations, .landscape)
        }
        let fullscreenOrientation = scene.interfaceOrientation
        let fullscreenMask = controller.supportedInterfaceOrientations
        first.beginHandoff(owner: firstOwner)
        first.release(owner: firstOwner)
        XCTAssertTrue(root.presentedViewController === controller, "Retiring the old adapter must not dismiss the shared window")
        let next = try XCTUnwrap(SharedVideoFullscreenHost.present(owner: nextOwner, in: window,
            content: AnyView(Text("Soulo")), identifier: "media.mkv.fullscreen.player", landscape: false,
            onClose: { reason in closed.append("new"); reasons.append(reason) }))
        XCTAssertTrue(next === first)
        XCTAssertTrue(next.screen === controller)
        XCTAssertEqual(controller.supportedInterfaceOrientations, fullscreenMask, "A decoder change must keep the selected fullscreen direction")
        XCTAssertEqual(scene.interfaceOrientation, fullscreenOrientation)
        first.release(owner: firstOwner)
        XCTAssertTrue(root.presentedViewController === controller)
        if isPhone {
            next.setLandscape(false)
            try await wait { scene.interfaceOrientation == .portrait }
            XCTAssertTrue(root.presentedViewController === controller, "Changing direction must not exit fullscreen")
            XCTAssertEqual(controller.supportedInterfaceOrientations, .portrait)
        }
        next.dismiss(owner: nextOwner)
        try await wait { root.presentedViewController == nil }
        await VideoOrientation.waitForRestoration(in: scene)
        XCTAssertEqual(closed, ["new"], "Only the active playback mode owns the close callback")
        XCTAssertEqual(reasons, [.exitFullscreen])
        let closeOwner = UUID()
        let closing = try XCTUnwrap(SharedVideoFullscreenHost.present(owner: closeOwner, in: window,
            content: AnyView(Color.black), identifier: "media.fullscreen.player", landscape: false,
            onClose: { reasons.append($0) }))
        try await wait { closing.screen?.view.window === window }
        closing.dismiss(owner: closeOwner, reason: .closePlayback)
        try await wait { root.presentedViewController == nil }
        await VideoOrientation.waitForRestoration(in: scene)
        XCTAssertEqual(reasons, [.exitFullscreen, .closePlayback], "Closing playback and shrinking video are separate actions")

    }

    @MainActor func testForegroundRestoresLandscapeWithoutDeviceRotationAndRespectsManualPortrait() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Exercises iPhone scene rotation")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, original = scene.interfaceOrientation
        let window = UIWindow(windowScene: scene), root = OrientationTestController()
        window.rootViewController = root; window.makeKeyAndVisible()
        let rotation = WebVideoFullscreenOrientation(deviceOrientation: { .portrait })
        let fullscreen = OrientationTestController()
        fullscreen.modalPresentationStyle = .fullScreen
        defer {
            rotation.end(); root.dismiss(animated: false)
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            VideoOrientation.request(VideoOrientation.mask(for: original), in: scene) { _ in }
        }
        // Presenting before the test window appears overlaps two UIKit transitions.
        try await wait { root.hasAppeared }
        rotation.prepare(token: "foreground-qa", scene: scene, prefersLandscape: true)
        root.present(fullscreen, animated: false)
        rotation.begin(token: "foreground-qa") { XCTFail($0.localizedDescription) }
        try await wait { scene.interfaceOrientation.isLandscape && fullscreen.transitionCoordinator == nil }

        // Model UIKit restoring portrait while the physical phone stays upright.
        // No UIDevice orientation notification is generated on return.
        VideoOrientation.request(.portrait, in: scene) { XCTFail($0.localizedDescription) }
        try await wait { scene.interfaceOrientation == .portrait }
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        try await wait { scene.interfaceOrientation.isLandscape }

        rotation.setFullscreenOrientation(false, in: scene, sourceView: nil) { XCTFail($0.localizedDescription) }
        try await wait { scene.interfaceOrientation == .portrait }
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(scene.interfaceOrientation, .portrait, "Returning must retain an explicit portrait selection")
        rotation.end(); fullscreen.dismiss(animated: false)
        await VideoOrientation.waitForRestoration(in: scene)
        let restored = scene.interfaceOrientation
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(scene.interfaceOrientation, restored, "After exit, foreground events must not rotate the page")
    }

    @MainActor func testAudioExtractionPreservesSourceAndDoesNotOverwriteExistingFile() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Sample.mp4")
        try files.copyItem(at: fixture, to: source)
        let existing = directory.appendingPathComponent("Sample.mp3")
        try Data([42]).write(to: existing)
        let progress = FileOperationProgress()
        let output = try await OfflineVideoConversionService.extractAudio(from: source, into: directory, operation: progress)
        XCTAssertEqual(output.pathExtension, "mp3")
        XCTAssertNotEqual(output, existing)
        XCTAssertEqual(try Data(contentsOf: existing), Data([42]))
        XCTAssertTrue(files.contentsEqual(atPath: source.path, andPath: fixture.path))
        XCTAssertEqual(progress.progress.fractionCompleted, 1, accuracy: 0.001)
        let asset = AVURLAsset(url: output)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let video = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(audio.count, 1)
        let track = try XCTUnwrap(audio.first)
        let descriptions = try await track.load(.formatDescriptions)
        let format = try XCTUnwrap(descriptions.first)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(format), kAudioFormatMPEGLayer3)
        XCTAssertTrue(video.isEmpty)
        let cancelled = FileOperationProgress()
        cancelled.progress.cancel()
        do {
            _ = try await OfflineVideoConversionService.extractAudio(from: source, into: directory, operation: cancelled)
            XCTFail("Cancelled output must not be published")
        } catch ReadingToolError.canceled {}
        XCTAssertEqual(try files.contentsOfDirectory(atPath: directory.path).count, 3)
    }

    @MainActor func testVideoAudioModeKeepsPlayerAndResetsBackgroundPolicy() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared, owner = UUID(), oldRate = session.rate
        session.stop(); session.setBackgrounded(false); session.setRate(1)
        session.playerPages += 1
        defer {
            session.setBackgrounded(false); session.stop(); session.setRate(oldRate)
            session.playerPages -= 1
        }
        session.open(url: video, persistPosition: false)
        try await wait { session.hasVideo && session.player.currentTime().seconds > 0.15 }
        let item = session.player.currentItem
        let start = session.player.currentTime().seconds
        XCTAssertTrue(session.beginVideoAudioMode(owner: owner, source: video))
        session.setBackgrounded(true)
        try await wait { session.player.currentTime().seconds > start + 0.2 }
        XCTAssertTrue(session.isPlaybackRequested)
        session.setBackgrounded(false)
        session.endVideoAudioMode(owner: UUID())
        XCTAssertTrue(session.isVideoAudioMode)
        session.endVideoAudioMode(owner: owner)
        XCTAssertFalse(session.isVideoAudioMode)
        XCTAssertTrue(session.player.currentItem === item)
        session.setBackgrounded(true)
        XCTAssertFalse(session.isPlaybackRequested)
    }

    @MainActor func testBackgroundPausesNativeVideoAndRetainsPositionUntilManualResume() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared, oldRate = session.rate
        session.stop(); session.setBackgrounded(false); session.setRate(1)
        session.playerPages += 1
        defer {
            session.setBackgrounded(false); session.stop(); session.setRate(oldRate)
            session.playerPages -= 1
        }
        session.open(url: video, persistPosition: false)
        try await wait { session.hasVideo && session.player.currentTime().seconds > 0.2 }
        session.setBackgrounded(true)
        XCTAssertFalse(session.isPlaybackRequested)
        XCTAssertEqual(session.player.rate, 0)
        session.play()
        XCTAssertEqual(session.player.rate, 0, "A delayed play callback must not restart video in the background")
        let paused = session.player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(session.player.currentTime().seconds, paused, accuracy: 0.1)
        session.setBackgrounded(false)
        session.handleInterruption(began: false, shouldResume: true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(session.player.rate, 0, "Foreground and a late interruption-end event must not restart video")
        session.play()
        try await wait { session.player.currentTime().seconds > paused + 0.2 }
    }

    @MainActor func testNativeVideoBecomingReadyInBackgroundDoesNotAutoplay() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared
        session.stop(); session.setBackgrounded(true)
        defer { session.setBackgrounded(false); session.stop() }
        session.open(url: video, persistPosition: false)
        try await wait { session.hasVideo && session.player.currentItem?.status == .readyToPlay }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(session.isPlaybackRequested)
        XCTAssertEqual(session.player.rate, 0)
        session.setBackgrounded(false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(session.player.rate, 0)
    }

    @MainActor func testBackgroundPausesSouloVideoBeforeMountAndDuringPlayback() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared, oldRate = session.rate
        session.stop(); session.setBackgrounded(false); session.setRate(1)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene), root = UIViewController()
        window.rootViewController = root; window.makeKeyAndVisible()
        let playback = MatroskaPlayback()
        defer {
            session.setBackgrounded(false); session.stop(); session.setRate(oldRate)
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
        }
        playback.open(video)
        session.setBackgrounded(true)
        playback.attach(root.view)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(playback.isPlaybackRequested)
        XCTAssertFalse(playback.player?.isPlaying ?? true, "A late video surface must not restart the paused decoder")
        session.setBackgrounded(false)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(playback.isPlaybackRequested)
        playback.play()
        try await wait { playback.elapsed > 0.2 && playback.playing }
        session.setBackgrounded(true)
        XCTAssertFalse(playback.isPlaybackRequested)
        XCTAssertFalse(session.playing)
        playback.play()
        XCTAssertFalse(playback.isPlaybackRequested)
        let paused = playback.elapsed
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(playback.elapsed, paused, accuracy: 0.3)
    }

    @MainActor func testLocalAudioContinuesInBackgroundInBothPlayerModes() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("background-audio-\(UUID()).m4a")
        let export = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: video), presetName: AVAssetExportPresetAppleM4A))
        try await export.export(to: audio, as: .m4a)
        let session = MediaSession.shared, oldRate = session.rate
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene), root = UIViewController()
        window.rootViewController = root; window.makeKeyAndVisible()
        session.stop(); session.setBackgrounded(false); session.setRate(1)
        defer {
            session.setBackgrounded(false); session.stop(); session.setRate(oldRate)
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            try? FileManager.default.removeItem(at: audio)
        }
        for soulo in [false, true] {
            session.setBackgrounded(false); session.stop()
            if soulo {
                let playback = MatroskaPlayback()
                playback.attach(root.view)
                playback.open(audio)
            } else {
                session.open(url: audio, persistPosition: false)
                session.playerPages += 1
            }
            defer { if !soulo { session.playerPages -= 1 } }
            try await wait { session.elapsed > 0.1 && session.playing && !session.hasVideo }
            session.outputVolumeChanged(0.36)
            XCTAssertEqual((soulo ? session.soulo?.gestureFeedback : session.gestureFeedback)?.text, "36%")
            session.setBackgrounded(true)
            session.outputVolumeChanged(0.84)
            XCTAssertEqual((soulo ? session.soulo?.gestureFeedback : session.gestureFeedback)?.text, "36%")
            let start = session.elapsed
            try await wait { session.elapsed > start + 0.3 }
            XCTAssertTrue(session.isPlaybackRequested, "Background music must continue in both decoder modes")
            XCTAssertTrue(session.playing)
        }
    }

    @MainActor func testLateNativeCompatibilityUpdatesTheMiniPlayerWithoutRestartingSoulo() async throws {
        final class Compatibility: ObservableObject { @Published var available = false }
        struct Harness: View {
            @ObservedObject var compatibility: Compatibility
            let url: URL
            var body: some View {
                MatroskaPlayerView(url: url, persistPosition: false, autoplay: false,
                    options: FileVideoOptions(usesSystem: false, systemAvailable: compatibility.available))
            }
        }
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        let compatibility = Compatibility(), session = MediaSession.shared
        session.stop(); session.setBackgrounded(false)
        window.rootViewController = UIHostingController(rootView: Harness(compatibility: compatibility, url: video))
        window.makeKeyAndVisible()
        defer { session.stop(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await wait { session.soulo != nil }
        let playback = try XCTUnwrap(session.soulo)
        XCTAssertFalse(session.souloSystemAvailable)
        compatibility.available = true
        try await wait { session.souloSystemAvailable }
        XCTAssertTrue(session.soulo === playback, "Resolving native compatibility must not restart the active decoder")
        session.updateSouloSystemAvailability(false, for: MatroskaPlayback())
        XCTAssertTrue(session.souloSystemAvailable, "A retired player's result cannot disable the current PiP action")
        compatibility.available = false
        try await wait { !session.souloSystemAvailable }
        XCTAssertTrue(session.soulo === playback)
    }

    @MainActor func testPendingLocalCompatibilityFinishesWithoutTheFilePageAndRejectsUnsupportedMP4() async throws {
        let session = MediaSession.shared
        session.stop(); session.setBackgrounded(false)
        defer { session.stop() }
        for (name, expected) in [("playback-h264-aac", true), ("playback-hevc-hev1", false)] {
            session.stop()
            let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "mp4", subdirectory: "ReadingFixtures"))
            let playback = MatroskaPlayback()
            playback.open(video, persistPosition: false, autoplay: false, systemAvailable: false, systemAvailabilityPending: true)
            XCTAssertTrue(session.souloSystemAvailabilityPending)
            try await wait { !session.souloSystemAvailabilityPending }
            XCTAssertEqual(session.souloSystemAvailable, expected, "Native compatibility must reflect the codecs, not just the MP4 suffix: \(name)")
            XCTAssertTrue(session.soulo === playback)
            session.stop()
            session.updateSouloSystemAvailability(!expected, for: playback)
            XCTAssertNil(session.soulo)
            XCTAssertFalse(session.souloSystemAvailabilityPending)
        }
    }

    @MainActor func testExplicitPictureInPictureContinuesUntilStoppedInBackground() async throws {
        try XCTSkipUnless(AVPictureInPictureController.isPictureInPictureSupported(), "System PiP is unavailable on this test device; real PiP requires a supported device")
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared, oldRate = session.rate, oldLoop = session.loop
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: InlineVideoSurface().frame(height: 220))
        window.makeKeyAndVisible()
        session.stop(); session.setBackgrounded(false); session.setRate(1)
        session.loop = true
        defer {
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            session.setBackgrounded(false); session.stop(); session.setRate(oldRate); session.loop = oldLoop
        }
        session.open(url: video, persistPosition: false)
        try await wait { session.hasVideo && session.player.currentTime().seconds > 0.2 }
        let pip = session.pictureInPicture
        pip.requestStart()
        session.setBackgrounded(true)
        XCTAssertTrue(session.isPlaybackRequested, "PiP startup must not be interrupted by backgrounding")
        try await wait { pip.active || pip.errorMessage != nil }
        XCTAssertTrue(pip.active, pip.errorMessage ?? "PiP did not become active")
        let start = session.player.currentTime().seconds
        try await wait { session.player.currentTime().seconds > start + 0.2 }
        pip.stop()
        try await wait { !session.isPlaybackRequested }
        XCTAssertFalse(session.isPlaybackRequested)
        XCTAssertEqual(session.player.rate, 0, "Closing PiP in the background must not leave video audio playing")
    }

    @MainActor func testScrubLoadingAndFrameHaveIdenticalBounds() throws {
        let source = try XCTUnwrap(ImageRenderer(content: Color.blue.frame(width: 160, height: 90)).cgImage)
        for width: CGFloat in [56, 100, 152] {
            let waiting = VideoScrubThumbnail(image: nil, progress: 4.0 / 7, width: width, mirrored: false)
            let loaded = VideoScrubThumbnail(image: source, progress: 1, width: width, mirrored: false)
            let loader = ImageRenderer(content: waiting)
            loader.scale = 3
            let final = ImageRenderer(content: loaded)
            final.scale = 3
            let placeholder = try XCTUnwrap(loader.cgImage)
            let result = try XCTUnwrap(final.cgImage)
            XCTAssertEqual(placeholder.width, result.width)
            XCTAssertEqual(placeholder.height, result.height)
            XCTAssertEqual(placeholder.width, Int(width * 3))
            XCTAssertEqual(Double(placeholder.height), Double(placeholder.width) * 9 / 16, accuracy: 1)
            let attachment = XCTAttachment(image: UIImage(cgImage: placeholder))
            attachment.name = "Scrub loading \(Int(width))"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor func testTimelinePreviewGeneratesSmallFrameAndClearsOnRelease() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let preview = VideoScrubImages()
        defer { preview.stop() }
        let start = CACurrentMediaTime()
        preview.start(asset: asset, time: 0, duration: duration)
        XCTAssertTrue(preview.isLoading)
        XCTAssertFalse(preview.showsLoadingIndicator)
        var showedIndicator = false
        let visibility = preview.objectWillChange.sink {
            if preview.showsLoadingIndicator { showedIndicator = true }
        }
        for step in 1...30 { preview.move(to: duration * Double(step) / 60, duration: duration) }
        let frame = try await waitForScrubFrame(preview, since: start)
        visibility.cancel()
        if CACurrentMediaTime() - start < 0.15 {
            XCTAssertFalse(showedIndicator, "Fast frames must bypass the loading UI")
        }
        XCTAssertFalse(preview.showsLoadingIndicator)
        XCTAssertLessThanOrEqual(frame.width, 360)
        XCTAssertLessThanOrEqual(frame.height, 270)
        preview.move(to: duration, duration: duration)
        preview.stop()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(preview.showsLoadingIndicator)
        XCTAssertNil(preview.image, "A late image must not outlive the drag")
        preview.start(asset: nil, time: 1, duration: duration)
        XCTAssertFalse(preview.isLoading)
        XCTAssertNil(preview.image)
    }

    @MainActor func testRepeatedScrubReusesFrameOnlyForSamePlayback() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let asset = AVURLAsset(url: url)
        let cache = VideoScrubImages.FrameCache()
        let generation = UUID()
        let first = VideoScrubImages()
        first.start(asset: asset, time: 0.6, duration: 4, cache: cache, generation: generation)
        let frame = try await waitForScrubFrame(first, since: CACurrentMediaTime())
        first.stop()
        XCTAssertNil(first.image)
        let second = VideoScrubImages()
        defer { second.stop() }
        second.start(asset: asset, time: 0.6, duration: 4, cache: cache, generation: generation)
        XCTAssertTrue(second.image === frame)
        XCTAssertFalse(second.isLoading)
        second.start(asset: asset, time: 0.6, duration: 4, cache: cache, generation: UUID())
        XCTAssertNil(second.image)
        XCTAssertTrue(second.isLoading)
    }

    @MainActor func testScrubLoadingStopsForUnavailableVideo() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: ["/held.m3u8": Data("#EXTM3U".utf8)], heldPaths: ["/held.m3u8"])
        let root = try await server.start()
        defer { server.stop() }
        let preview = VideoScrubImages()
        defer { preview.stop() }
        let asset = AVURLAsset(url: root.appendingPathComponent("held.m3u8"))
        let started = ContinuousClock.now
        preview.start(asset: asset, time: 2, duration: 8)
        XCTAssertTrue(preview.isLoading)
        XCTAssertFalse(preview.showsLoadingIndicator)
        let queued = preview.progress
        XCTAssertGreaterThan(queued, 0)
        try await wait { !server.receivedRequests.isEmpty }
        try await wait { preview.showsLoadingIndicator }
        XCTAssertGreaterThanOrEqual(started.duration(to: .now), .milliseconds(150))
        XCTAssertGreaterThan(preview.progress, queued)
        XCTAssertLessThan(preview.progress, 1)
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while preview.isLoading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        server.releaseDownloads()
        XCTAssertFalse(preview.isLoading)
        XCTAssertFalse(preview.showsLoadingIndicator)
        XCTAssertEqual(preview.progress, 0)
        XCTAssertNil(preview.image)
    }

    @MainActor func testScrubCancelsInFlightRemoteFrameOnReplacement() async throws {
        let local = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let server = try DownloadPlaybackHTTPFixture(files: ["/slow.mp4": try Data(contentsOf: local)], heldPaths: ["/slow.mp4"])
        let root = try await server.start()
        defer { server.stop() }
        let preview = VideoScrubImages()
        defer { preview.stop() }
        preview.start(asset: AVURLAsset(url: root.appendingPathComponent("slow.mp4")), time: 0.5, duration: 8)
        XCTAssertTrue(preview.isLoading)
        XCTAssertFalse(preview.showsLoadingIndicator)
        let queued = preview.progress
        try await wait { !server.receivedRequests.isEmpty }
        try await wait { preview.showsLoadingIndicator }
        XCTAssertTrue(preview.isLoading)
        XCTAssertGreaterThan(preview.progress, queued)
        preview.move(to: 6, duration: 8)
        XCTAssertTrue(preview.showsLoadingIndicator, "Retargeting while waiting must not blink the ring")
        XCTAssertEqual(preview.progress, queued, "Changing target discards the previous request's progress")
        preview.start(asset: AVURLAsset(url: local), time: 5, duration: 8)
        XCTAssertFalse(preview.showsLoadingIndicator)
        XCTAssertEqual(preview.progress, queued)
        server.releaseDownloads()
        try await wait { preview.image != nil }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(try XCTUnwrap(preview.imageTime), 5, accuracy: 0.25)
        XCTAssertEqual(preview.progress, 1)
        preview.stop()
        XCTAssertEqual(preview.progress, 0)
        XCTAssertNil(preview.image)
    }

    @MainActor func testScrubDefersLoadingUntilRapidMovementSettles() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: ["/held.m3u8": Data("#EXTM3U".utf8)], heldPaths: ["/held.m3u8"])
        let root = try await server.start()
        defer { server.stop() }
        let preview = VideoScrubImages()
        defer { preview.stop() }
        preview.start(asset: AVURLAsset(url: root.appendingPathComponent("held.m3u8")), time: 0, duration: 120)
        for step in 1...12 {
            preview.move(to: Double(step * 4), duration: 120)
            try await Task.sleep(for: .milliseconds(25))
            XCTAssertFalse(preview.showsLoadingIndicator)
        }
        XCTAssertTrue(preview.isLoading)
        try await wait { preview.showsLoadingIndicator }
        XCTAssertNil(preview.displayImage)
        XCTAssertLessThan(preview.progress, 1)
        preview.stop()
        server.releaseDownloads()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(preview.showsLoadingIndicator)
        XCTAssertNil(preview.displayImage)
    }

    @MainActor func testScrubExtendedFormatsWithoutMovingPlayback() async throws {
        for (name, ext) in [("playback-h264-aac", "mkv"), ("playback-vp9-opus", "webm"), ("playback-hevc-hev1", "mp4")] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext, subdirectory: "ReadingFixtures"))
            let playback = ExtendedPlaybackDecoder(url: url, context: nil, hls: false)
            defer { playback.stop(retaining: nil) }
            let preview = VideoScrubImages()
            defer { preview.stop() }
            preview.start(asset: nil, time: 0.6, duration: 5, extended: playback)
            try await checkScrubFrames(preview, duration: 5, target: 3.7, minimumStages: 2)
            XCTAssertLessThan(playback.currentTime, 0.2)
            XCTAssertFalse(playback.isPlaying)
        }
    }

    private func scrubHLSFiles() throws -> [String: Data] {
        var files: [String: Data] = [:]
        var playlist = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:3\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        for part in 0..<4 {
            let segment = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "segment\(part)", withExtension: "ts",
                                                                  subdirectory: "ReadingFixtures/HLSFragments"))
            files["/segment\(part).ts"] = try Data(contentsOf: segment)
            playlist += "#EXTINF:2.022,\nsegment\(part).ts\n"
        }
        files["/video.m3u8"] = Data((playlist + "#EXT-X-ENDLIST\n").utf8)
        return files
    }

    @MainActor func testScrubBridgedHLSKeepsPlaybackAndCachedSegment() async throws {
        let cache = ["Cache-Control": "private, max-age=300"]
        let server = try DownloadPlaybackHTTPFixture(files: scrubHLSFiles(),
            responseHeaders: ["/video.m3u8": cache, "/segment0.ts": cache])
        let root = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }
        let url = root.appendingPathComponent("video.m3u8")
        let media = WebMediaResource(kind: .video, url: url, title: "Preview", posterURL: nil, delivery: .hls)
        let context = await VideoPlaybackRequestContext.load(url: url, pageURL: root, webView: nil)
        let opening = try await WebVideoOpening.read(context, delivery: .hls, position: 0)
        let prepared = await HLSPlaybackBridge.playbackAsset(for: media, context: context, cacheForPlayback: true,
                                                             detectsAdRanges: false, opening: opening)
        let asset = try XCTUnwrap(prepared)
        XCTAssertTrue(HLSPlaybackBridge.usesLocalBridge(asset))
        let hasPreviewPlaylist = await HLSPlaybackBridge.hasIFramePlaylist(asset)
        XCTAssertEqual(hasPreviewPlaylist, false)
        let item = AVPlayerItem(asset: asset)
        let playback = AVPlayer(playerItem: item)
        defer { playback.replaceCurrentItem(with: nil) }
        try await wait { item.status == .readyToPlay }
        let before = item.currentTime().seconds
        let preview = VideoScrubImages()
        defer { preview.stop() }
        preview.start(asset: item.asset, time: 0.6, duration: 8)
        try await checkScrubFrames(preview, duration: 8, target: 6.8, minimumStages: 5)
        XCTAssertEqual(item.currentTime().seconds, before, accuracy: 0.05)
        XCTAssertEqual(playback.rate, 0)
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/video.m3u8" }.count, 1)
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/segment0.ts" }.count, 1)
    }

    @MainActor func testBridgedScrubReadsOnlyTargetSegmentWhenOpeningIsSlow() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: scrubHLSFiles(), heldPaths: ["/segment0.ts"])
        let root = try await server.start()
        defer { server.releaseDownloads(); server.stop() }
        let url = root.appendingPathComponent("video.m3u8")
        let context = await VideoPlaybackRequestContext.load(url: url, pageURL: root, webView: nil)
        let media = WebMediaResource(kind: .video, url: url, title: "Preview", posterURL: nil, delivery: .hls)
        let prepared = await HLSPlaybackBridge.playbackAsset(for: media, context: context, cacheForPlayback: true,
                                                             detectsAdRanges: false, opening: nil)
        let asset = try XCTUnwrap(prepared)
        let preview = VideoScrubImages()
        defer { preview.stop() }
        preview.start(asset: asset, time: 6.8, duration: 8)
        _ = try await waitForScrubFrame(preview, since: CACurrentMediaTime())
        XCTAssertEqual(try XCTUnwrap(preview.imageTime), 6.8, accuracy: 0.5)
        XCTAssertEqual(server.receivedRequests.map(\.path).filter { $0.hasSuffix(".ts") }, ["/segment3.ts"])
    }

    @MainActor func testRapidScrubSkipsStalledPreviewAndShowsLatestTarget() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: scrubHLSFiles(), heldPaths: ["/segment0.ts", "/segment3.ts"])
        let root = try await server.start()
        defer { server.releaseDownloads(); server.stop() }
        let url = root.appendingPathComponent("video.m3u8")
        let context = await VideoPlaybackRequestContext.load(url: url, pageURL: root, webView: nil)
        let media = WebMediaResource(kind: .video, url: url, title: "Preview", posterURL: nil, delivery: .hls)
        let prepared = await HLSPlaybackBridge.playbackAsset(for: media, context: context, cacheForPlayback: true,
                                                             detectsAdRanges: false, opening: nil)
        let asset = try XCTUnwrap(prepared)
        let preview = VideoScrubImages()
        defer { preview.stop() }
        preview.start(asset: asset, time: 6.8, duration: 8)
        try await wait { server.receivedRequests.contains { $0.path == "/segment3.ts" } }
        for step in 1...30 {
            preview.move(to: 4.6 * Double(step) / 30, duration: 8)
        }
        _ = try await waitForScrubFrame(preview, since: CACurrentMediaTime())
        XCTAssertEqual(try XCTUnwrap(preview.imageTime), 4.6, accuracy: 0.5)
        XCTAssertFalse(server.receivedRequests.contains { $0.path == "/segment0.ts" })
    }

    @MainActor func testSlowHLSScrubWaitsForFrameWithoutMovingPlayback() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: scrubHLSFiles(), heldPaths: ["/segment3.ts"])
        let root = try await server.start()
        defer { server.stop() }
        let asset = AVURLAsset(url: root.appendingPathComponent("video.m3u8"))
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        defer { player.replaceCurrentItem(with: nil) }
        try await wait { item.status == .readyToPlay }
        let before = item.currentTime().seconds
        let preview = VideoScrubImages()
        defer { preview.stop() }
        preview.start(asset: asset, time: 6.8, duration: 8)
        try await wait { server.receivedRequests.contains { $0.path == "/segment3.ts" } }
        try await Task.sleep(for: .milliseconds(2600))
        XCTAssertTrue(preview.showsLoadingIndicator)
        XCTAssertEqual(item.currentTime().seconds, before, accuracy: 0.05)
        server.releaseDownloads()
        _ = try await waitForScrubFrame(preview, since: CACurrentMediaTime())
        XCTAssertEqual(try XCTUnwrap(preview.imageTime), 6.8, accuracy: 0.5)
        XCTAssertEqual(item.currentTime().seconds, before, accuracy: 0.05)
        XCTAssertEqual(player.rate, 0)
    }

    @MainActor func testHLSPreviewDoesNotStartPlaybackPrefetch() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: scrubHLSFiles())
        let root = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }
        let url = root.appendingPathComponent("video.m3u8")
        let context = await VideoPlaybackRequestContext.load(url: url, pageURL: root, webView: nil)
        let media = WebMediaResource(kind: .video, url: url, title: "Preview", posterURL: nil, delivery: .hls)
        let prepared = await HLSPlaybackBridge.playbackAsset(for: media, context: context, cacheForPlayback: true,
                                                             detectsAdRanges: false, opening: nil)
        let asset = try XCTUnwrap(prepared)
        let preview = HLSPlaybackBridge.scrubAsset(for: asset)
        XCTAssertNotEqual(asset.url, preview.url)
        let (data, _) = try await URLSession.shared.data(from: preview.url)
        let segments = String(decoding: data, as: UTF8.self).split(separator: "\n").filter { $0.hasSuffix(".ts") }
        let name = String(try XCTUnwrap(segments.first))
        let (bytes, _) = try await URLSession.shared.data(from: preview.url.deletingLastPathComponent().appendingPathComponent(name))
        XCTAssertEqual(bytes, try scrubHLSFiles()["/segment0.ts"])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(server.receivedRequests.contains { $0.path == "/segment1.ts" })
        let segment = await HLSPlaybackBridge.previewSegment(preview, at: 4.6)
        XCTAssertEqual(try XCTUnwrap(segment?.start), 4.044, accuracy: 0.001)
        let third = String(try XCTUnwrap(segments.dropFirst(2).first))
        let (warmed, _) = try await URLSession.shared.data(from: preview.url.deletingLastPathComponent().appendingPathComponent(third))
        XCTAssertEqual(warmed, try scrubHLSFiles()["/segment2.ts"])
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/segment2.ts" }.count, 1)
        XCTAssertFalse(server.receivedRequests.contains { $0.path == "/segment3.ts" })
        _ = try await URLSession.shared.data(from: asset.url.deletingLastPathComponent().appendingPathComponent(name))
        try await wait { server.receivedRequests.contains { $0.path == "/segment1.ts" } }
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/segment0.ts" }.count, 1)
        withExtendedLifetime((asset, preview)) {}
    }

    @MainActor func testScrubHLSWithoutIFramePlaylist() async throws {
        let files = try scrubHLSFiles()
        let server = try DownloadPlaybackHTTPFixture(files: files)
        let root = try await server.start()
        server.releaseDownloads()
        defer { server.stop() }
        let preview = VideoScrubImages()
        defer { preview.stop() }
        preview.start(asset: AVURLAsset(url: root.appendingPathComponent("video.m3u8")), time: 0.6, duration: 8)
        try await checkScrubFrames(preview, duration: 8, target: 6.8, minimumStages: 5)
        XCTAssertTrue(server.receivedRequests.contains { $0.path == "/segment3.ts" })
    }

    @MainActor private func waitForScrubFrame(_ preview: VideoScrubImages, since start: Double) async throws -> CGImage {
        while preview.image == nil && CACurrentMediaTime() - start < 5 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let frame = try XCTUnwrap(preview.image)
        XCTAssertFalse(preview.isLoading)
        XCTAssertEqual(preview.progress, 1)
        print("SCRUB_FRAME_MS|\(Int((CACurrentMediaTime() - start) * 1000))")
        return frame
    }

    @MainActor private func checkScrubFrames(_ preview: VideoScrubImages, duration: Double, target: Double, minimumStages: Int) async throws {
        var start = CACurrentMediaTime()
        func pixels(at time: Double) async throws -> Data {
            let frame = try await waitForScrubFrame(preview, since: start)
            XCTAssertEqual(try XCTUnwrap(preview.imageTime), time, accuracy: 0.3)
            XCTAssertLessThanOrEqual(frame.width, 360)
            XCTAssertLessThanOrEqual(frame.height, 270)
            let space = CGColorSpaceCreateDeviceGray()
            let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 18, bitsPerComponent: 8, bytesPerRow: 32,
                                                  space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(frame, in: CGRect(x: 0, y: 0, width: 32, height: 18))
            let data = Data(bytes: try XCTUnwrap(context.data), count: 32 * 18)
            XCTAssertTrue(data.contains { $0 > 50 }, "Must show video, not an empty renderer")
            return data
        }
        XCTAssertTrue(preview.isLoading)
        var stages: [CGFloat] = []
        let observation = preview.objectWillChange.sink { stages.append(preview.progress) }
        let first = try await pixels(at: 0.6)
        observation.cancel()
        XCTAssertEqual(stages, stages.sorted())
        XCTAssertGreaterThanOrEqual(Set(stages).count, minimumStages)
        XCTAssertTrue(stages.allSatisfy { $0 > 0 && $0 < 1 }, "Only an available frame should complete the ring")
        let initial = try XCTUnwrap(preview.image)
        start = CACurrentMediaTime()
        for step in 1...30 { preview.move(to: target * Double(step) / 30, duration: duration) }
        XCTAssertNil(preview.image, "Do not keep a stale preview under the new time")
        let second = try await pixels(at: target)
        XCTAssertNotEqual(first, second)
        start = CACurrentMediaTime()
        preview.move(to: 1.6, duration: duration)
        let back = try await pixels(at: 1.6)
        XCTAssertNotEqual(second, back)
        preview.move(to: 0.6, duration: duration)
        XCTAssertTrue(preview.image === initial, "A recently visited frame is available synchronously")
        XCTAssertFalse(preview.showsLoadingIndicator)
        XCTAssertEqual(preview.progress, 1)
        XCTAssertFalse(preview.isLoading)
        preview.move(to: 3.1, duration: duration)
        XCTAssertTrue(preview.isLoading)
        XCTAssertFalse(preview.showsLoadingIndicator)
        preview.stop()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(preview.showsLoadingIndicator)
        XCTAssertNil(preview.image)
        XCTAssertNil(preview.imageTime)
        XCTAssertFalse(preview.isLoading)
        XCTAssertEqual(preview.progress, 0)
    }

    @MainActor func testUnknownDurationNeverShowsACompletedTimeline() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let completedCache = VideoCacheCoverage(isComplete: true)
        let root = UIHostingController(rootView: VideoPlaybackTimeline(elapsed: 4, duration: 0,
            identifier: "timeline.unknown", cacheProgress: .init(cache: completedCache),
            seek: { _ in XCTFail("Unknown duration cannot seek") }))
        window.rootViewController = root; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await Task.sleep(for: .milliseconds(100))
        func slider(in view: UIView) -> UISlider? {
            if let slider = view as? UISlider { return slider }
            return view.subviews.lazy.compactMap { slider(in: $0) }.first
        }
        let control = try XCTUnwrap(slider(in: root.view))
        XCTAssertFalse(control.isEnabled); XCTAssertEqual(control.value, 0)
        let track = try XCTUnwrap(control.superview?.layer.sublayers?.first { $0.name == "video.timeline.track" })
        let buffered = try XCTUnwrap(track.sublayers?.first { $0.name == "video.timeline.buffered" } as? CAShapeLayer)
        let cached = try XCTUnwrap(track.sublayers?.first { $0.name == "video.timeline.cached" } as? CAShapeLayer)
        XCTAssertNil(buffered.path)
        XCTAssertNil(cached.path)
        root.rootView = VideoPlaybackTimeline(elapsed: 4, duration: 20, identifier: "timeline.unknown",
            cacheProgress: .init(duration: 20, cache: completedCache), seek: { _ in })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(control.isEnabled); XCTAssertEqual(control.value, 4, accuracy: 0.01)
        let cacheBounds = try XCTUnwrap(cached.path).boundingBoxOfPath
        XCTAssertEqual(cacheBounds.intersection(track.bounds), track.bounds)
        XCTAssertEqual(cached.fillColor, UIColor.systemGreen.resolvedColor(with: control.traitCollection).cgColor)
        XCTAssertNotEqual(buffered.fillColor, cached.fillColor)
        XCTAssertTrue(track.masksToBounds)
        XCTAssertEqual(control.bounds.height, 44, accuracy: 0.5)
        XCTAssertEqual(track.position.y, control.bounds.midY + 6, accuracy: 0.5)
        XCTAssertEqual(track.bounds.width, control.bounds.width, accuracy: 0.5)
        XCTAssertEqual(track.bounds.height, 3)
        let played = try XCTUnwrap(track.sublayers?.first { $0.name == "video.timeline.played" })
        XCTAssertEqual(played.bounds.width, track.bounds.width * 0.2, accuracy: 0.5)
        root.rootView = VideoPlaybackTimeline(elapsed: 4, duration: 20, identifier: "timeline.unknown",
            cacheProgress: .init(duration: 20, cache: completedCache), seek: { _ in }, compact: true, visualOffsetY: 10)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(track.position.y, control.bounds.midY + 10, accuracy: 0.5)
        XCTAssertEqual(control.bounds.height, 44, accuracy: 0.5)
        XCTAssertEqual(cached.fillColor, UIColor.systemGreen.resolvedColor(with: control.traitCollection).cgColor)
        let temporary = CMTimeRange(start: .zero, duration: CMTime(value: 10, timescale: 1))
        root.rootView = VideoPlaybackTimeline(elapsed: 4, duration: 20, identifier: "timeline.unknown",
            cacheProgress: .init(duration: 20, buffered: [temporary], cache: .init(fileFraction: 0.8)), seek: { _ in })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(cached.path)
        XCTAssertEqual(try XCTUnwrap(buffered.path).boundingBoxOfPath.width, track.bounds.width / 2, accuracy: 0.5)
        root.rootView = VideoPlaybackTimeline(elapsed: 4, duration: 20, identifier: "timeline.unknown",
            cacheProgress: .init(duration: 20, cache: .init(fileFraction: 0.8)), seek: { _ in })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(cached.path)
        XCTAssertNil(buffered.path)
    }

    @MainActor func testTimelineResumesProgressAfterCancelledScrubbing() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        let controls = VideoControlsVisibility()
        var seeks: [Double] = []
        controls.update(enabled: true, playing: true, buffering: false, voiceOver: false)
        let root = UIHostingController(rootView: VideoPlaybackTimeline(elapsed: 1, duration: 20,
            identifier: "timeline.qa", seek: { seeks.append($0) }, interactionChanged: controls.interaction, scrub: controls.scrub))
        window.rootViewController = root; window.makeKeyAndVisible()
        defer { controls.cancel(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func find(_ view: UIView) -> UISlider? {
            if let slider = view as? UISlider { return slider }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        try await Task.sleep(for: .milliseconds(100))
        let slider = try XCTUnwrap(find(root.view))
        XCTAssertTrue(slider.isEnabled && slider.isUserInteractionEnabled, "The native adjustable control must remain enabled")
        let scale = (slider.maximumValue - slider.minimumValue) / 20
        XCTAssertEqual(slider.value, slider.minimumValue + scale, accuracy: 0.01)
        let track = try XCTUnwrap(slider.superview?.layer.sublayers?.first { $0.name == "video.timeline.track" })
        let played = try XCTUnwrap(track.sublayers?.first { $0.name == "video.timeline.played" })
        let center = track.position
        slider.sendActions(for: .touchDown)
        slider.value = slider.minimumValue + 9 * scale; slider.sendActions(for: .valueChanged)
        XCTAssertEqual(track.bounds.height, 9)
        XCTAssertEqual(track.position, center)
        XCTAssertEqual(played.bounds.width, track.bounds.width * 0.45, accuracy: 0.5)
        XCTAssertEqual(controls.scrub.time, 9)
        XCTAssertTrue(seeks.isEmpty)
        root.rootView = VideoPlaybackTimeline(elapsed: 2, duration: 20,
            identifier: "timeline.qa", seek: { seeks.append($0) }, interactionChanged: controls.interaction, scrub: controls.scrub)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(slider.value, slider.minimumValue + 9 * scale, accuracy: 0.01,
            "Clock updates must not reset a drag before UIKit delivers release or cancellation")
        slider.sendActions(for: .touchCancel)
        XCTAssertEqual(track.bounds.height, 3)
        XCTAssertNil(controls.scrub.time)
        XCTAssertTrue(seeks.isEmpty, "A cancelled drag must not seek")
        slider.value = 12
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpOutside)
        XCTAssertTrue(seeks.isEmpty, "Late events after cancellation must not seek")
        root.rootView = VideoPlaybackTimeline(elapsed: 3.2, duration: 20,
            identifier: "timeline.qa", seek: { seeks.append($0) }, interactionChanged: controls.interaction, scrub: controls.scrub)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(slider.value, slider.minimumValue + 3.2 * scale, accuracy: 0.01, "A cancelled drag must return to the playback clock")
        slider.sendActions(for: .touchDown)
        slider.value = slider.minimumValue + 7 * scale; slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
        slider.sendActions(for: .valueChanged)
        XCTAssertNil(controls.scrub.time)
        XCTAssertEqual(track.bounds.height, 3)
        XCTAssertEqual(seeks, [7], "A slider release must commit one seek, including UIKit's final valueChanged")
        root.rootView = VideoPlaybackTimeline(elapsed: 7.5, duration: 20,
            identifier: "timeline.qa", seek: { seeks.append($0) }, interactionChanged: controls.interaction, scrub: controls.scrub)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(slider.value, slider.minimumValue + 7.5 * scale, accuracy: 0.01, "A completed drag must resume following the playback clock")
        slider.accessibilityIncrement()
        XCTAssertEqual(seeks.count, 2, "VoiceOver adjusts once without a touch release")
        XCTAssertGreaterThan(try XCTUnwrap(seeks.last), 7.5)
    }

    @MainActor func testSharedControlsDuringPreparationKeepTheLatestPlaybackIntentInBothModes() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared, defaults = UserDefaults.standard
        let savedRate = defaults.object(forKey: "media.rate"), previousRate = session.rate
        session.stop(); session.setBackgrounded(false); session.setRate(1)
        defer { session.setRate(previousRate); session.stop(); defaults.set(savedRate, forKey: "media.rate") }
        for usesSoulo in [false, true] {
            for (actions, shouldPlay) in [(["play"], true), (["toggle"], true), (["play", "pause"], false), (["toggle", "toggle"], false)] {
                let scenario = "\(usesSoulo ? "Soulo" : "System"): \(actions)"
                let server = try DownloadPlaybackHTTPFixture(files: ["/clip.mp4": Data(contentsOf: video)], heldPaths: ["/clip.mp4"])
                let root = try await server.start(); defer { server.stop() }
                let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
                let previous = scene.keyWindow, window = UIWindow(windowScene: scene), host = UIViewController()
                window.rootViewController = host; window.makeKeyAndVisible()
                let playback = MatroskaPlayback(); playback.attach(host.view)
                defer {
                    playback.stop(); session.stop(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
                }
                let url = root.appendingPathComponent("clip.mp4")
                if usesSoulo { playback.open(url, startAt: 2, autoplay: false) }
                else { session.open(url: url, persistPosition: false, startAt: 2, autoplay: false) }
                func actualTime() -> Double {
                    usesSoulo ? (playback.player?.currentTime ?? 0) : session.player.currentTime().seconds
                }
                for _ in 0..<100 where server.receivedRequests.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertFalse(server.receivedRequests.isEmpty, "Hold the actual decoder request before pressing Play")
                // The mini player and remote controls dispatch through this shared
                // action even before the new decoder has received its metadata.
                for action in actions {
                    if action == "play" { session.play() }
                    else if action == "pause" { session.pause() }
                    else { session.toggle() }
                }
                XCTAssertEqual(session.isPlaybackRequested, shouldPlay, scenario)
                server.releaseDownloads()
                if shouldPlay {
                    for _ in 0..<80 {
                        if session.playing && actualTime() > 2.2 { break }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                } else {
                    // Pausing while the decoder opens a stream can also pause metadata
                    // loading. The seek may wait until the next explicit Play.
                    try await Task.sleep(for: .milliseconds(700))
                }
                let actual = actualTime()
                XCTAssertNil(session.error, scenario)
                XCTAssertEqual(session.isPlaybackRequested, shouldPlay, scenario)
                XCTAssertEqual(session.playing, shouldPlay, "Initial autoplay=false must not override newer controls: \(scenario)")
                if !shouldPlay {
                    try await Task.sleep(for: .milliseconds(300))
                    XCTAssertEqual(actualTime(), actual, accuracy: 0.1,
                                   "A later Pause must override the pending Play action: \(scenario)")
                    session.play()
                    for _ in 0..<80 {
                        if session.playing && actualTime() > 2.2 { break }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    XCTAssertTrue(session.playing, "Manual resume must unblock the paused decoder: \(scenario)")
                    XCTAssertGreaterThan(actualTime(), 2.2, "Resume must apply the pending position: \(scenario)")
                } else { XCTAssertGreaterThan(actual, 2.2, "Check the actual decoder clock: \(scenario)") }
            }
        }
    }

    @MainActor func testBoostDoesNotShowControlsOrBecomeADragDuringBuffering() {
        let controls = VideoControlsVisibility()
        defer { controls.cancel() }
        controls.update(enabled: true, playing: true, buffering: false, voiceOver: false)
        controls.beginVideoTouch()
        controls.setSpeedHold(true)
        controls.interaction(true)
        controls.update(enabled: true, playing: false, buffering: true, voiceOver: false)
        XCTAssertFalse(controls.visible)
        controls.interaction(false)
        controls.update(enabled: true, playing: true, buffering: false, voiceOver: false)
        controls.setSpeedHold(false)
        XCTAssertFalse(controls.visible)
        XCTAssertTrue(controls.speedHoldConsumedTouch)
        controls.beginVideoTouch()
        XCTAssertFalse(controls.speedHoldConsumedTouch)
        controls.toggle()
        XCTAssertTrue(controls.visible)
    }

    @MainActor func testControlsAutoHideByDefaultAndWaitForInteraction() async throws {
        let controls = VideoControlsVisibility(); defer { controls.cancel() }
        controls.update(enabled: true, playing: true, buffering: false, voiceOver: false)
        try await Task.sleep(for: .milliseconds(3150))
        XCTAssertFalse(controls.visible)
        controls.interaction(true)
        try await Task.sleep(for: .milliseconds(3150))
        XCTAssertTrue(controls.visible)
        controls.interaction(false)
        try await Task.sleep(for: .milliseconds(3150))
        XCTAssertFalse(controls.visible)
    }

    @MainActor func testFullscreenFollowsBothDeviceSidesAndStopsFollowingAfterExit() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Exercises iPhone scene rotation")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, original = scene.interfaceOrientation
        let window = UIWindow(windowScene: scene), root = OrientationTestController()
        window.rootViewController = root; window.makeKeyAndVisible()
        var physical = UIDeviceOrientation.landscapeLeft
        var errors: [String] = []
        let rotation = WebVideoFullscreenOrientation(deviceOrientation: { physical })
        defer {
            rotation.end()
            root.dismiss(animated: false)
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            VideoOrientation.request(VideoOrientation.mask(for: original), in: scene) { _ in }
        }
        try await wait { root.hasAppeared }
        let pageOrientation = scene.interfaceOrientation
        rotation.prepare(token: "sides-qa", scene: scene, prefersLandscape: true)
        let fullscreen = OrientationTestController()
        fullscreen.modalPresentationStyle = .fullScreen
        root.present(fullscreen, animated: false)
        rotation.begin(token: "sides-qa") { errors.append($0.localizedDescription) }
        try await wait { scene.interfaceOrientation == .landscapeRight }
        for direction in [UIDeviceOrientation.landscapeRight, .landscapeLeft, .landscapeRight] {
            physical = direction
            NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: UIDevice.current)
            let expected: UIInterfaceOrientation = direction == .landscapeLeft ? .landscapeRight : .landscapeLeft
            try await wait { scene.interfaceOrientation == expected }
        }
        rotation.stopTracking()
        physical = .landscapeLeft
        NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: UIDevice.current)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(scene.interfaceOrientation, .landscapeLeft)
        rotation.setFullscreenOrientation(true, in: scene, sourceView: nil, fullscreenController: fullscreen) {
            errors.append($0.localizedDescription)
        }
        try await wait { scene.interfaceOrientation == .landscapeRight }
        physical = .faceUp
        NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: UIDevice.current)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(scene.interfaceOrientation, .landscapeRight, "Laying the phone flat must keep the current side")
        rotation.end()
        fullscreen.dismiss(animated: false)
        try await wait { scene.interfaceOrientation == pageOrientation }
        physical = .landscapeLeft
        NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: UIDevice.current)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(scene.interfaceOrientation, pageOrientation, "Late orientation events must not rotate the underlying page")
        XCTAssertTrue(errors.isEmpty, errors.joined(separator: "\n"))
    }
    @MainActor func testAlreadyFullscreenRestoresBrowserInsteadOfNativeKeyWindow() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Exercises iPhone scene rotation")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, original = scene.interfaceOrientation
        let browser = UIWindow(windowScene: scene), page = OrientationTestController()
        let native = UIWindow(windowScene: scene), fullscreen = OrientationTestController()
        browser.rootViewController = page; browser.makeKeyAndVisible()
        let rotation = WebVideoFullscreenOrientation(deviceOrientation: { .landscapeLeft })
        defer {
            rotation.end()
            native.isHidden = true; native.rootViewController = nil
            browser.isHidden = true; browser.rootViewController = nil; previous?.makeKeyAndVisible()
            VideoOrientation.request(VideoOrientation.mask(for: original), in: scene) { _ in }
        }
        VideoOrientation.request(.portrait, in: scene) { _ in }
        try await wait { scene.interfaceOrientation == .portrait }
        // Direct media documents can already have made AVKit's window key
        // when the user chooses Play in landscape.
        native.rootViewController = fullscreen; native.makeKeyAndVisible()
        rotation.prepare(token: "late-native", scene: scene, prefersLandscape: true,
                         nativeWebKit: true, sourceView: page.view)
        var errors: [String] = []
        rotation.begin(token: "late-native") { errors.append($0.localizedDescription) }
        try await wait { scene.interfaceOrientation == .landscapeRight }
        rotation.nativeFullscreenEnded()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(scene.interfaceOrientation, .landscapeRight, "Do not rotate the dismissing native window")
        native.isHidden = true; browser.makeKeyAndVisible()
        await VideoOrientation.waitForRestoration(in: scene)
        XCTAssertEqual(scene.interfaceOrientation, .portrait, "The browser must recover its original orientation")
        NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: UIDevice.current)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(scene.interfaceOrientation, .portrait)
        XCTAssertTrue(errors.isEmpty, errors.joined(separator: "\n"))
    }

    @MainActor func testFullscreenExitRestoresPortraitAfterSourceControllerIsRemoved() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Exercises iPhone scene rotation")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, original = scene.interfaceOrientation
        let window = UIWindow(windowScene: scene), browser = OrientationTestController()
        window.rootViewController = browser; window.makeKeyAndVisible()
        defer {
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
            VideoOrientation.request(VideoOrientation.mask(for: original), in: scene) { _ in }
        }
        VideoOrientation.request(.portrait, in: scene) { _ in }
        try await wait { scene.interfaceOrientation == .portrait }
        let source = OrientationTestController()
        source.modalPresentationStyle = .overFullScreen
        browser.present(source, animated: false)
        try await wait { source.viewIfLoaded?.window === window }
        VideoOrientation.request(.landscapeRight, in: scene) { _ in }
        try await wait { scene.interfaceOrientation.isLandscape }

        source.dismiss(animated: false)
        try await wait { browser.presentedViewController == nil }
        // The fullscreen SwiftUI cover can disappear before its player runs
        // the restoration task. The browser underneath must still rotate back.
        VideoOrientation.restore(.portrait, in: scene, sourceWindow: window, sourceController: source)
        await VideoOrientation.waitForRestoration(in: scene)
        XCTAssertEqual(scene.interfaceOrientation, .portrait)
        XCTAssertLessThan(window.bounds.width, window.bounds.height)

        VideoOrientation.request(.landscapeRight, in: scene) { _ in }
        try await wait { scene.interfaceOrientation.isLandscape }
        var uncoveredAt: UIInterfaceOrientation?
        VideoOrientation.restore(.portrait, in: scene, sourceWindow: window, sourceController: source) {
            uncoveredAt = scene.interfaceOrientation
        }
        XCTAssertEqual(VideoOrientation.restoringOrientationMask(in: window), .portrait,
                       "The browser must accept portrait as soon as the player closes")
        var browserReady = 0
        VideoOrientation.restore(.portrait, in: scene, sourceWindow: window, sourceController: browser) {
            XCTAssertLessThan(window.bounds.width, window.bounds.height)
            browserReady += 1
        }
        await VideoOrientation.waitForRestoration(in: scene)
        XCTAssertEqual(browserReady, 1)
        XCTAssertNil(VideoOrientation.restoringOrientationMask(in: window))
        XCTAssertEqual(uncoveredAt, .portrait, "The replacement restoration must keep the exit cover until portrait")
    }

    @MainActor func testFullscreenUsesStableMotionAndReversesWhenSceneRotationIsDeferred() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Exercises the iPhone fullscreen scene")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, initial = scene.interfaceOrientation
        let window = UIWindow(windowScene: scene), root = OrientationTestController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        var requests: [UIInterfaceOrientationMask] = []
        var reversed = false
        let rotation = WebVideoFullscreenOrientation(deviceOrientation: { .landscapeLeft },
            requestOrientation: { mask, _ in requests.append(mask) })
        rotation.setReversedLandscape = { reversed = $0 }
        defer {
            rotation.end()
            root.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            VideoOrientation.request(VideoOrientation.mask(for: initial), in: scene) { _ in }
        }
        VideoOrientation.request(.landscapeRight, in: scene) { _ in }
        try await wait { scene.interfaceOrientation == .landscapeRight }
        rotation.prepare(token: "motion-no-uikit-notification", scene: scene, prefersLandscape: true)
        let player = OrientationTestController()
        player.modalPresentationStyle = .overFullScreen
        root.present(player, animated: false)
        rotation.begin(token: "motion-no-uikit-notification", controller: player) { XCTFail($0.localizedDescription) }

        rotation.receiveLandscapeGravity(x: 0.95, y: 0.04, at: 1)
        rotation.receiveLandscapeGravity(x: 0.01, y: -0.98, at: 1.04)
        rotation.receiveLandscapeGravity(x: 0.03, y: 0.04, at: 1.1)
        XCTAssertTrue(requests.isEmpty, "A transient tilt or flat hold must not request a new orientation")

        rotation.receiveLandscapeGravity(x: 0.96, y: 0.02, at: 2)
        rotation.receiveLandscapeGravity(x: 0.96, y: 0.02, at: 2.18)
        try await wait { reversed }
        XCTAssertFalse(requests.isEmpty)
        XCTAssertTrue(requests.allSatisfy { $0 == .landscapeLeft })
        XCTAssertEqual(scene.interfaceOrientation, .landscapeRight, "The canvas must support the other side while the scene stays put")

        VideoOrientation.request(.landscapeLeft, in: scene) { _ in }
        try await wait { scene.interfaceOrientation == .landscapeLeft && !reversed }
        rotation.stopTracking()
        let count = requests.count
        rotation.receiveLandscapeGravity(x: -0.98, y: -0.01, at: 3)
        rotation.receiveLandscapeGravity(x: -0.98, y: -0.01, at: 3.2)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(requests.count, count, "Locked playback must stop receiving rotation requests")
    }

    @MainActor func testFullscreenLandscapeRespectsDeviceSideAndKeepsFlatOrientation() {
        XCTAssertEqual(VideoOrientation.landscapeMask(device: .landscapeLeft, interface: .portrait), .landscapeRight)
        XCTAssertEqual(VideoOrientation.landscapeMask(device: .landscapeRight, interface: .portrait), .landscapeLeft)
        XCTAssertEqual(VideoOrientation.landscapeMask(device: .faceUp, interface: .landscapeRight), .landscapeRight)
        XCTAssertEqual(VideoOrientation.landscapeMask(device: .faceDown, interface: .landscapeLeft), .landscapeLeft)
        XCTAssertEqual(VideoOrientation.landscapeMask(device: .unknown, interface: .portrait), .landscape)
        XCTAssertEqual(VideoOrientation.landscapeMask(device: .portrait, interface: .landscapeLeft), .landscapeLeft)
    }
    func testHandoffDoesNotPublishPrivateOrLocalContent() {
        for address in ["file:///tmp/a", "http://127.0.0.1/", "http://192.168.1.2/", "http://[::1]/", "https://host.local/a", "https://user:pass@example.com/", "data:text/plain,secret", "https://localhost/"] {
            XCTAssertNil(BrowserHandoff.eligibleURL(URL(string: address), isPrivate: false), address)
        }
        let url = URL(string: "https://example.com/page?q=hello#section")!
        XCTAssertNil(BrowserHandoff.eligibleURL(url, isPrivate: true))
        XCTAssertEqual(BrowserHandoff.eligibleURL(url, isPrivate: false), url)
    }
    func testExplicitEncodingAndBOMDetection() throws {
        let value = "书籍 繁體 café 😀"
        for encoding: String.Encoding in [.utf8, .utf16, .utf32] {
            XCTAssertEqual(try TextBookDecoder.decode(XCTUnwrap(value.data(using: encoding))), value)
        }
        let log = "\u{1b}[32mgreen\u{1b}[0m"
        XCTAssertEqual(try TextBookDecoder.decode(Data(log.utf8)), log, "ANSI text logs remain readable")
        let western = Data([0x63, 0x61, 0x66, 0xe9])
        XCTAssertEqual(try TextBookDecoder.decode(western, encoding: "Windows-1252"), "café")
        XCTAssertThrowsError(try TextBookDecoder.decode(western, encoding: "UTF-8"))
        XCTAssertThrowsError(try TextBookDecoder.decode(Data([0, 1, 2, 3]), encoding: "ISO-8859-1"))
        XCTAssertThrowsError(try TextBookDecoder.decode(Data("text".utf8), encoding: "invalid"))
    }
    func testChineseDisplayPreservesOriginalAndNonChinese() {
        XCTAssertEqual(ChineseTextDisplay.convert("汉语阅读", mode: "traditional"), "漢語閱讀")
        XCTAssertEqual(ChineseTextDisplay.convert("漢語閱讀", mode: "simplified"), "汉语阅读")
        XCTAssertEqual(ChineseTextDisplay.convert("Hello 😀 123", mode: "traditional"), "Hello 😀 123")
        XCTAssertEqual(ChineseTextDisplay.convert("頭髮", mode: "original"), "頭髮")
    }
    func testStagingOwnsTemporaryFileAndAvoidsOverwriting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("中文.txt")
        try Data("original".utf8).write(to: source)
        let staged = try LibraryFileImport.stage(source)
        let copy = try LibraryFileImport.commit(staged, to: root)
        XCTAssertNotEqual(copy, source)
        XCTAssertEqual(try Data(contentsOf: copy), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: source), Data("original".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
        let link = root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try LibraryFileImport.stage(link))
        XCTAssertThrowsError(try LibraryFileImport.stage(root))
    }
    func testProviderFileSurvivesCompletion() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("provider data".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let provider = try XCTUnwrap(NSItemProvider(contentsOf: source))
        provider.suggestedName = "Imported.txt"
        let staged = try await LibraryFileImport.receive(provider)
        defer { LibraryFileImport.discard(staged) }
        XCTAssertEqual(try Data(contentsOf: staged), Data("provider data".utf8))
        XCTAssertEqual(staged.lastPathComponent, "Imported.txt")
    }
    func testFileURLProviderWithUnrelatedMetadata() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("URL file".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let provider = NSItemProvider(item: source as NSURL, typeIdentifier: UTType.fileURL.identifier)
        provider.registerDataRepresentation(forTypeIdentifier: "com.example.metadata", visibility: .all) { reply in
            reply(Data(), nil); return nil
        }
        let staged = try await LibraryFileImport.receive(provider)
        defer { LibraryFileImport.discard(staged) }
        XCTAssertEqual(try Data(contentsOf: staged), Data("URL file".utf8))
    }
    @MainActor func testMiniPlayerCannotStealAndDetachPrimaryVideoSurface() throws {
        let pip = MediaPictureInPicture()
        let mini = UUID(), primary = UUID()
        let thumbnail = try XCTUnwrap(pip.attach(id: mini, primary: false))
        let full = try XCTUnwrap(pip.attach(id: primary))
        XCTAssertTrue(full === thumbnail)
        XCTAssertNil(pip.attach(id: mini, primary: false))
        pip.detach(id: mini)
        XCTAssertTrue(pip.surface === full)
        XCTAssertNotNil(full.playerLayer.player)
        pip.detach(id: primary)
        XCTAssertNil(pip.surface)
        XCTAssertNotNil(pip.attach(id: mini, primary: false))
        pip.detach(id: mini)
    }
    @MainActor func testNativeHoldSpeedAboveTwoAdvancesAtTheSelectedRateForMP4AndHLS() async throws {
        let defaults = UserDefaults.standard, session = MediaSession.shared
        let savedHold = defaults.object(forKey: VideoPlaybackPreferences.holdSpeedKey)
        let savedRate = defaults.object(forKey: "media.rate"), oldRate = session.rate
        defer {
            session.stop(); session.setRate(oldRate)
            defaults.set(savedHold, forKey: VideoPlaybackPreferences.holdSpeedKey)
            defaults.set(savedRate, forKey: "media.rate")
        }
        let mp4 = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        var files: [String: Data] = [:]
        var playlist = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:3\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        for index in 0..<12 {
            let part = index % 4
            let segment = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "segment\(part)", withExtension: "ts", subdirectory: "ReadingFixtures/HLSFragments"))
            files["/segment\(part).ts"] = try Data(contentsOf: segment)
            if index > 0, part == 0 { playlist += "#EXT-X-DISCONTINUITY\n" }
            playlist += "#EXTINF:2.022,\nsegment\(part).ts\n"
        }
        files["/video.m3u8"] = Data((playlist + "#EXT-X-ENDLIST\n").utf8)
        let server = try DownloadPlaybackHTTPFixture(files: files)
        let root = try await server.start(); server.releaseDownloads(); defer { server.stop() }
        defaults.set(2.5, forKey: VideoPlaybackPreferences.holdSpeedKey)
        for url in [mp4, root.appendingPathComponent("video.m3u8")] {
            session.stop(); session.setRate(1)
            session.open(url: url, persistPosition: false, startAt: 0)
            try await wait { session.hasVideo && session.player.currentTime().seconds > 1.5 && session.player.rate > 0 }
            let capability = session.player.currentItem?.canPlayFastForward == true
            session.beginTemporaryRate()
            XCTAssertEqual(session.player.rate, 2.5, url.pathExtension)
            XCTAssertEqual(session.temporaryRateFeedback, 2.5, url.pathExtension)
            // Exclude the audio time-pitch pipeline's rate-change startup.
            try await Task.sleep(for: .milliseconds(250))
            let start = session.player.currentTime().seconds
            let measuredAt = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(url.pathExtension == "m3u8" ? 2500 : 1200))
            let advanced = session.player.currentTime().seconds - start
            let wallTime = measuredAt.duration(to: .now).components
            let seconds = Double(wallTime.seconds) + Double(wallTime.attoseconds) / 1e18
            let observedRate = advanced / seconds
            print("NATIVE_HOLD_RATE|type=\(url.pathExtension)|fastForward=\(capability)|rate=\(session.player.rate)|observed=\(observedRate)")
            XCTAssertEqual(observedRate, 2.5, accuracy: 0.35, "The playback clock must follow the selected rate: \(url.pathExtension)")
            session.endTemporaryRate()
            XCTAssertEqual(session.player.rate, 1)
            XCTAssertEqual(session.temporaryRateFeedback, 1)
            XCTAssertEqual(defaults.float(forKey: "media.rate"), 1)
            XCTAssertNil(session.error)
        }
    }

    @MainActor func testVideoBoostInterruptionAndCapture() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        // Keep the native rate/interruption unit independent of the app's
        // floating-player surface and the preceding shared decoder sessions.
        let session = MediaSession()
        let oldRate = session.rate, savedHold = UserDefaults.standard.object(forKey: VideoPlaybackPreferences.holdSpeedKey)
        UserDefaults.standard.removeObject(forKey: VideoPlaybackPreferences.holdSpeedKey)
        defer {
            session.setRate(oldRate); session.stop()
            UserDefaults.standard.set(savedHold, forKey: VideoPlaybackPreferences.holdSpeedKey)
        }
        session.open(url: fixture)
        session.setRate(1.5)
        try await wait { session.hasVideo && session.player.rate > 0 && session.player.currentTime().seconds > 0.1 }
        let savedRate = UserDefaults.standard.float(forKey: "media.rate")
        session.beginTemporaryRate()
        XCTAssertTrue(session.temporaryRate)
        XCTAssertEqual(session.player.rate, 2)
        XCTAssertEqual(session.temporaryRateFeedback, 2)
        XCTAssertEqual(UserDefaults.standard.float(forKey: "media.rate"), savedRate)
        session.endTemporaryRate()
        XCTAssertEqual(session.player.rate, 1.5)
        XCTAssertEqual(session.temporaryRateFeedback, 1.5)
        UserDefaults.standard.set(1.75, forKey: VideoPlaybackPreferences.holdSpeedKey)
        session.beginTemporaryRate()
        XCTAssertEqual(session.player.rate, 1.75)
        session.endTemporaryRate()
        XCTAssertEqual(session.player.rate, 1.5)
        UserDefaults.standard.removeObject(forKey: VideoPlaybackPreferences.holdSpeedKey)
        // AVKit's own controls can change the current rate independently of
        // the browser's saved preference; restore that actual prior rate.
        session.player.rate = 0.75
        session.beginTemporaryRate()
        XCTAssertEqual(session.player.rate, 2)
        session.endTemporaryRate()
        XCTAssertEqual(session.player.rate, 0.75)
        session.setRate(1.5)
        XCTAssertEqual(session.player.rate, 1.5)
        session.beginTemporaryRate()
        // UIKit also observes this system notification and requires delivery
        // on the main thread, just as during an actual app interruption.
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        try await wait { !session.temporaryRate && session.player.rate == 1.5 }
        XCTAssertEqual(session.player.rate, 1.5)
        let image = try await session.captureFrame()
        XCTAssertGreaterThan(image.size.width, 0)
        session.beginTemporaryRate()
        session.handleInterruption(began: true, shouldResume: false)
        XCTAssertFalse(session.temporaryRate)
        XCTAssertEqual(session.player.rate, 0)
        session.handleInterruption(began: false, shouldResume: true)
        try await wait { session.player.rate == 1.5 }
        session.handleInterruption(began: true, shouldResume: false)
        session.pause() // A user pause must override a later system resume.
        session.handleInterruption(began: false, shouldResume: true)
        XCTAssertEqual(session.player.rate, 0)
        session.beginTemporaryRate()
        XCTAssertFalse(session.temporaryRate)
        session.stop()
        XCTAssertNil(session.temporaryRateFeedback)
    }
    @MainActor func testReaderChineseConversionIsReversibleInWebKit() async throws {
        let original = "汉语阅读 頭髮 😀 Original"
        let controller = BookReaderController(book: LibraryBook(id: UUID().uuidString, name: "Conversion", fileName: "conversion.txt"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: BookWebSurface(
            data: Data(original.utf8), textData: try JSONEncoder().encode([original, "第二章 汉语阅读"]), format: .text, controller: controller))
        window.makeKeyAndVisible(); window.layoutIfNeeded()
        defer { window.isHidden = true }
        try await wait { controller.ready || controller.error != nil }
        XCTAssertNil(controller.error)
        let web = try XCTUnwrap(controller.webView)
        let script = "document.querySelector('foliate-view').renderer.getContents().map(x => x.doc.body.textContent).join(' ')"
        for (mode, expected) in [("traditional", "漢語閱讀 頭髮"), ("simplified", "汉语阅读 头发"), ("original", "汉语阅读 頭髮")] {
            controller.chineseDisplay = mode; controller.style()
            var text = ""
            for _ in 0..<50 {
                text = (try await web.evaluateJavaScript(script) as? String) ?? ""
                if text.contains(expected) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(text.contains(expected), "\(mode): \(text)")
            XCTAssertTrue(text.contains("😀 Original"))
        }
    }
    @MainActor private func wait(file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool) async throws {
        let end = Date().addingTimeInterval(15)
        while !predicate() && Date() < end { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(predicate(), file: file, line: line)
    }
}

private final class OrientationTestController: UIViewController {
    private(set) var hasAppeared = false
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
    }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var shouldAutorotate: Bool { true }
}

extension IncrementalFeatureTests {
    @MainActor func testVideoFeedbackStaysCompactAndClearsTheTopInset() throws {
        // Measure rendered capsules, not the full-size transparent gesture overlay.
        func rows(_ kind: VideoGestureFeedback.Kind, height: Int, top: CGFloat) throws -> ClosedRange<Int> {
            let view = VideoGestureFeedbackView(feedback: .init(kind: kind, value: kind == .rate ? 2.5 : 0.6),
                                               identifier: "test.feedback")
                .environment(\.videoFullscreenInsets, EdgeInsets(top: top, leading: 0, bottom: 0, trailing: 0))
                .environment(\.dynamicTypeSize, .large)
                .frame(width: 320, height: CGFloat(height))
            let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
            let context = try XCTUnwrap(CGContext(data: nil, width: 320, height: height, bitsPerComponent: 8,
                bytesPerRow: 1280, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 320, height: CGFloat(height)))
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let visible = (0..<height).filter { pixels[($0 * 320 + 160) * 4 + 3] > 0 }
            return try XCTUnwrap(visible.first)...XCTUnwrap(visible.last)
        }
        for (height, top) in [(360, 0), (800, 56)] {
            let rate = try rows(.rate, height: height, top: CGFloat(top))
            XCTAssertGreaterThanOrEqual(rate.lowerBound, top)
            XCTAssertLessThan(rate.lowerBound, top + 12)
            XCTAssertLessThan(rate.count, 34)
            let volume = try rows(.volume, height: height, top: CGFloat(top))
            XCTAssertEqual(try rows(.brightness, height: height, top: CGFloat(top)), volume)
            XCTAssertEqual(Double(volume.lowerBound + volume.upperBound) / 2, Double(height) * 0.19, accuracy: 2)
        }
    }

    func testPlaybackRejectsOversizedClocksAndKeepsFractionalPositions() {
        for invalid in [Double.nan, .infinity, -.infinity, -1, Double(Int.max), .greatestFiniteMagnitude] {
            XCTAssertFalse(VideoPlaybackTime.isValid(invalid))
            XCTAssertEqual(VideoPlaybackTime.normalized(invalid), 0)
            XCTAssertEqual(VideoPlaybackTime.wholeSeconds(invalid), 0)
            XCTAssertNil(VideoSeekGesture.target(start: 5, duration: invalid, translation: 4, width: 320))
        }
        XCTAssertEqual(VideoPlaybackTime.normalized(7543.25), 7543.25)
        XCTAssertEqual(VideoPlaybackTime.wholeSeconds(7543.25), 7543)
        XCTAssertEqual(VideoGestureFeedback(kind: .seek, value: .greatestFiniteMagnitude, delta: .infinity).text, "0:00  +0:00")
        XCTAssertEqual(VideoGestureFeedback(kind: .brightness, value: .nan).text, "0%")
        XCTAssertEqual(VideoGestureFeedback(kind: .volume, value: 0.625).text, "63%")
    }

    func testHorizontalVideoSeekBoundsAndInvalidStreams() {
        XCTAssertEqual(VideoSeekGesture.target(start: 50, duration: 600, translation: 100, width: 400), 125)
        XCTAssertEqual(VideoSeekGesture.target(start: 50, duration: 600, translation: -100, width: 400), 0)
        XCTAssertEqual(VideoSeekGesture.target(start: 2, duration: 10, translation: 100, width: 400), 4.5)
        XCTAssertEqual(VideoSeekGesture.target(start: 2, duration: 10, translation: -400, width: 400), 0)
        XCTAssertEqual(VideoSeekGesture.target(start: 598, duration: 600, translation: 400, width: 400), 600)
        for duration in [0.0, -1, .nan, .infinity] {
            XCTAssertNil(VideoSeekGesture.target(start: 2, duration: duration, translation: 100, width: 400))
        }
        XCTAssertNil(VideoSeekGesture.target(start: .nan, duration: 60, translation: 100, width: 400))
        XCTAssertNil(VideoSeekGesture.target(start: 2, duration: 60, translation: 100, width: 0))
        XCTAssertEqual(VideoGestureFeedback(kind: .seek, value: 125, delta: -20).text, "2:05  −0:20")
    }
    func testStartupWarningIgnoresPauseAndRecoversAfterFirstFrame() {
        var watch = VideoStartupWatch()
        XCTAssertFalse(watch.update(now: 0, requested: true, ready: false))
        XCTAssertFalse(watch.update(now: 4.9, requested: true, ready: false))
        XCTAssertTrue(watch.update(now: 5, requested: true, ready: false))
        XCTAssertFalse(watch.update(now: 6, requested: false, ready: false))
        XCTAssertFalse(watch.update(now: 30, requested: true, ready: false))
        XCTAssertFalse(watch.update(now: 34.9, requested: true, ready: false))
        XCTAssertTrue(watch.update(now: 35, requested: true, ready: false))
        XCTAssertFalse(watch.update(now: 36, requested: true, ready: true))
        XCTAssertFalse(watch.update(now: 60, requested: true, ready: false), "Buffering after playback starts is not a startup failure")
    }
    func testMovingAudioClockWithStoppedFramesAndRecovery() {
        var watch = VideoFrameProgressWatch()
        let start = ContinuousClock.now
        for second in 0...9 {
            let frame = second < 2 || second >= 9 ? Double(second) : 2
            let stopped = watch.stalled(at: 10 + Double(second), duration: 60, frame: frame,
                                        now: start.advanced(by: .seconds(second)))
            XCTAssertEqual(stopped, (4...8).contains(second))
        }
    }

    func testFrameWatchResetsOnPauseSeekSuspensionAndMissingVideo() {
        let start = ContinuousClock.now
        for interruption in 0...7 {
            var watch = VideoFrameProgressWatch()
            for second in 0...10 {
                var position = Double(second)
                // One missed sample on either side of a discontinuity
                // must never add up to a freeze.
                var frame: Double? = Double((3...6).contains(second) ? 3 : second)
                var now = start.advanced(by: .seconds(second))
                switch interruption {
                case 0: if second == 5 { frame = nil }
                case 1: if second >= 5 { position += 30 }
                case 2: if second >= 5 { now = now.advanced(by: .seconds(10)) }
                case 3: if second >= 5 { position -= 3 }
                case 4: frame = 1
                case 5: frame = Double(second)
                case 6: if second == 5 { watch.resetContinuity() }
                default: position = 1
                }
                XCTAssertFalse(watch.stalled(at: position, duration: 60, frame: frame, now: now))
            }
        }
    }

    func testFreezeOnFirstFrameAfterSeekingHasItsOwnGracePeriod() {
        var watch = VideoFrameProgressWatch()
        let start = ContinuousClock.now
        XCTAssertFalse(watch.stalled(at: 1, duration: 90, frame: 1, now: start))
        XCTAssertFalse(watch.stalled(at: 2, duration: 90, frame: 2, now: start.advanced(by: .seconds(1))))
        XCTAssertFalse(watch.stalled(at: 2, duration: 90, frame: nil, now: start.advanced(by: .seconds(2))))
        for second in 0...6 {
            let stopped = watch.stalled(at: 60 + Double(second), duration: 90, frame: 60,
                                        now: start.advanced(by: .seconds(20 + second)))
            XCTAssertEqual(stopped, second >= 2)
        }
        XCTAssertFalse(watch.stalled(at: 89, duration: 90, frame: 60, now: start.advanced(by: .seconds(27))))
    }

    func testOnlinePlaybackStallRequiresRequestedPlaybackWithoutProgress() {
        var watch = VideoProgressWatch()
        let start = ContinuousClock.now
        XCTAssertFalse(watch.stalled(at: 10, requested: true, now: start))
        XCTAssertFalse(watch.stalled(at: 10, requested: true, now: start.advanced(by: .seconds(11))))
        XCTAssertTrue(watch.stalled(at: 10, requested: true, now: start.advanced(by: .seconds(12))))
        XCTAssertFalse(watch.stalled(at: 10.5, requested: true, now: start.advanced(by: .seconds(13))))
        XCTAssertFalse(watch.stalled(at: 10.5, requested: false, now: start.advanced(by: .seconds(40))))
        XCTAssertFalse(watch.stalled(at: 10.5, requested: true, now: start.advanced(by: .seconds(60))))
    }
    func testOnlinePlaybackAllowsActiveBufferingBeforeReconnecting() {
        var watch = VideoProgressWatch()
        let start = ContinuousClock.now
        XCTAssertFalse(watch.stalled(at: 10, requested: true, now: start))
        XCTAssertFalse(watch.stalled(at: 10, requested: true, receivingData: true, now: start.advanced(by: .seconds(11))))
        XCTAssertFalse(watch.stalled(at: 10, requested: true, now: start.advanced(by: .seconds(22))))
        XCTAssertTrue(watch.stalled(at: 10, requested: true, now: start.advanced(by: .seconds(23))))
        XCTAssertTrue(watch.stalled(at: 10, requested: true, receivingData: true, now: start.advanced(by: .seconds(30))))
        XCTAssertFalse(watch.stalled(at: 10.5, requested: true, now: start.advanced(by: .seconds(31))))
    }
    func testVideoLoadingUsesMeasuredBytesAndRequiresFullBufferCoverage() {
        var transfer = VideoTransferMeter()
        let start = ContinuousClock.now
        XCTAssertNil(transfer.rate(totalBytes: 500, now: start))
        XCTAssertEqual(transfer.rate(totalBytes: 9500, now: start.advanced(by: .seconds(2))), .rate(4500))
        XCTAssertNil(transfer.rate(totalBytes: 9500, now: start.advanced(by: .seconds(3))))
        XCTAssertNil(transfer.rate(totalBytes: 0, now: start.advanced(by: .seconds(4))))
        XCTAssertNil(transfer.rate(totalBytes: nil, now: start.advanced(by: .seconds(5))))

        func time(_ seconds: Int64) -> CMTime { CMTime(value: seconds, timescale: 1) }
        let opening = CMTimeRange(start: time(0), end: time(4))
        let ending = CMTimeRange(start: time(4), end: time(10))
        XCTAssertTrue(VideoLoadingStatus.coversVideo([ending, opening], duration: time(10)))
        XCTAssertFalse(VideoLoadingStatus.coversVideo([ending], duration: time(10)))
        let later = CMTimeRange(start: time(5), end: time(10))
        XCTAssertFalse(VideoLoadingStatus.coversVideo([opening, later], duration: time(10)))
        XCTAssertFalse(VideoLoadingStatus.coversVideo([opening, ending], duration: .indefinite))
    }
    func testTimelineCachePreservesGapsAndKeepsFileBytesSeparate() {
        let buffered = CMTimeRange(start: CMTime(value: 15, timescale: 1), duration: CMTime(value: 10, timescale: 1))
        let cache = VideoCacheCoverage(ranges: [0..<2, 12..<16])
        let progress = VideoCacheProgress(duration: 20, buffered: [buffered], cache: cache)
        XCTAssertEqual(progress.timeFractions, [0..<0.1, 0.6..<1])
        XCTAssertEqual(progress.cachedTimeFractions, [0..<0.1, 0.6..<0.8])
        XCTAssertNil(progress.fileFraction)
        let fileWithPlaybackBuffer = VideoCacheProgress(duration: 20, buffered: [buffered], cache: .init(fileFraction: 0.8))
        XCTAssertEqual(fileWithPlaybackBuffer.timeFractions, [0.75..<1])
        XCTAssertTrue(fileWithPlaybackBuffer.cachedTimeFractions.isEmpty)
        XCTAssertEqual(fileWithPlaybackBuffer.fileFraction, 0.8)
        let byteOnly = VideoCacheProgress(duration: 20, cache: .init(fileFraction: 0.4))
        XCTAssertTrue(byteOnly.timeFractions.isEmpty)
        XCTAssertTrue(byteOnly.cachedTimeFractions.isEmpty)
        XCTAssertEqual(byteOnly.fileFraction, 0.4)
        XCTAssertTrue(VideoCacheProgress(duration: .infinity, cache: .init(isComplete: true)).timeFractions.isEmpty)
        let complete = VideoCacheProgress(duration: 20, cache: .init(isComplete: true))
        XCTAssertEqual(complete.timeFractions, [0..<1])
        XCTAssertEqual(complete.cachedTimeFractions, [0..<1])
        XCTAssertNil(complete.fileFraction)
    }

    func testOnlyRewindsInsideBufferedTimeRangesDeferSpinner() {
        let progress = VideoCacheProgress(duration: 60, buffered: [.init(start: .zero, duration: CMTime(value: 7, timescale: 1))],
                                         cache: .init(ranges: [12..<19]))
        func rewind(_ target: Double) -> Bool {
            VideoPlaybackSeek(target: target).isBufferedRewind(from: 16, duration: 60, progress: progress)
        }
        XCTAssertTrue(rewind(4))
        XCTAssertTrue(rewind(13))
        XCTAssertFalse(rewind(7))
        XCTAssertFalse(rewind(10))
        XCTAssertFalse(rewind(17))
        XCTAssertFalse(rewind(.nan))
    }

    func testNowPlayingClockCoalescesTicksButPublishesPauseSeekAndRateChanges() {
        var clock = VideoNowPlayingClock()
        func update(_ time: Double, _ elapsed: Double, _ rate: Float) -> Bool {
            clock.needsUpdate(now: time, elapsed: elapsed, duration: 120, rate: rate, title: "Clip")
        }
        let ticks = (0..<100).filter { update(Double($0) / 10, Double($0) / 10, 1) }
        XCTAssertEqual(ticks, [0, 50])
        XCTAssertTrue(update(10, 10, 0))
        XCTAssertFalse(update(20, 10, 0))
        XCTAssertTrue(update(20.1, 40, 0))
        XCTAssertTrue(update(20.2, 40, 1))
        XCTAssertTrue(update(20.3, 40.1, 2))
        XCTAssertFalse(update(20.4, 40.3, 2))
        XCTAssertTrue(update(20.5, 8, 2))
    }

    func testBufferedPlayDoesNotReadTheLocalSegmentIndex() {
        let loaded = CMTimeRange(start: .zero, end: CMTime(value: 11, timescale: 1))
        func readIndex() -> VideoCacheCoverage {
            XCTFail("A ready system buffer should short-circuit the cache lookup")
            return .init()
        }
        XCTAssertTrue(VideoPlaybackSeek.canResume(target: 9, duration: 20, rate: 2, buffered: [loaded], cache: readIndex()))
    }

    func testCachedSeekRequiresContiguousMediaAtTheRequestedRate() {
        let loaded = CMTimeRange(start: CMTime(value: 8, timescale: 1), end: CMTime(value: 11, timescale: 1))
        func canResume(_ target: Double, rate: Float = 1, buffered: [CMTimeRange] = [],
                       cache: VideoCacheCoverage = .init(), duration: Double = 20) -> Bool {
            VideoPlaybackSeek.canResume(target: target, duration: duration, rate: rate, buffered: buffered, cache: cache)
        }
        XCTAssertTrue(canResume(10, buffered: [loaded]))
        XCTAssertFalse(canResume(10, rate: 2, buffered: [loaded]))
        XCTAssertTrue(canResume(10, rate: 2, buffered: [loaded], cache: .init(ranges: [11..<13])))
        XCTAssertFalse(canResume(10, rate: 2, buffered: [loaded], cache: .init(ranges: [11.1..<13])))
        XCTAssertTrue(canResume(10, rate: 2, cache: .init(ranges: [11..<12, 9..<11])))
        XCTAssertFalse(canResume(10, cache: .init(fileFraction: 0.95)))
        XCTAssertTrue(canResume(19.8, cache: .init(ranges: [19..<20])))
        XCTAssertFalse(canResume(20, cache: .init(isComplete: true)))
        XCTAssertFalse(canResume(10, rate: 0, cache: .init(isComplete: true)))
        XCTAssertFalse(canResume(.nan, cache: .init(isComplete: true)))
        XCTAssertFalse(canResume(10, buffered: [loaded], duration: .infinity))
    }

    @MainActor func testSelectingSupportedVideoRateClearsRateErrorWithoutClearingPlaybackError() {
        let session = MediaSession()
        let defaults = UserDefaults.standard, previous = defaults.object(forKey: "media.rate")
        defer { defaults.set(previous, forKey: "media.rate") }
        XCTAssertFalse(session.setRate(4))
        XCTAssertEqual(session.error, ToolText.text("media_rate_unavailable"))
        XCTAssertTrue(session.setRate(1.5))
        XCTAssertEqual(session.rate, 1.5)
        XCTAssertNil(session.error)

        let playbackError = ToolText.text("media_unavailable")
        session.error = playbackError
        XCTAssertTrue(session.setRate(1))
        XCTAssertEqual(session.error, playbackError)
    }
    @MainActor func testIPadPreviewFitsWindowAndFullscreenDoesNotForceRotation() {
        XCTAssertFalse(VideoOrientation.fullscreenLandscape(video: true, isPad: true, currentLandscape: false))
        XCTAssertTrue(VideoOrientation.fullscreenLandscape(video: false, isPad: true, currentLandscape: true))
        XCTAssertTrue(VideoOrientation.fullscreenLandscape(video: true, isPad: false, currentLandscape: false))
        XCTAssertFalse(VideoOrientation.fullscreenLandscape(video: false, isPad: false, currentLandscape: true))
        XCTAssertTrue(VideoOrientation.fullscreenLandscape(video: nil, isPad: false, currentLandscape: true))
        let landscape = CGSize(width: 1366, height: 900)
        let aspect = TabPreviewLayout.aspect(isPad: true, snapshot: landscape, viewport: .zero)
        XCTAssertEqual(aspect, 1366.0 / 900, accuracy: 0.01)
        XCTAssertGreaterThan(TabPreviewLayout.width(viewport: landscape, aspect: aspect, isPad: true), 340)
        let split = CGSize(width: 390, height: 600)
        let width = TabPreviewLayout.width(viewport: split, aspect: 0.6, isPad: true)
        XCTAssertLessThanOrEqual(width / 0.6 + 54, split.height)
        XCTAssertLessThan(width, split.width)
        XCTAssertEqual(TabPreviewLayout.aspect(isPad: false, snapshot: landscape, viewport: landscape), 0.56)
        XCTAssertEqual(TabPreviewLayout.width(viewport: CGSize(width: 390, height: 800), aspect: 0.56, isPad: false), 249.6, accuracy: 0.1)
    }
    @MainActor func testPlatformReorderingKeepsRegionAndCustomGroupIndependent() throws {
        let store = PlatformDataStore.shared, original = store.platforms, groups = store.customGroups
        defer { store.platforms = original; store.customGroups = groups; store.savePlatforms(); store.saveGroups() }
        store.platforms = PlatformDataStore.defaultPlatforms()
        store.customGroups = []
        let china = store.platforms(for: .china), other = store.platforms(for: .international)
        XCTAssertGreaterThan(china.count, 2)
        let group = CustomGroup(name: "Drag QA", platformIDs: Array(china.prefix(3)).map(\.id))
        store.customGroups.append(group)
        store.movePlatform(from: IndexSet(integer: 0), to: 3, within: .china)
        XCTAssertEqual(Array(store.platforms(for: .china).prefix(3)).map(\.id), [china[1].id, china[2].id, china[0].id])
        XCTAssertEqual(store.platforms(for: .international).map(\.id), other.map(\.id))
        XCTAssertEqual(store.platformsForGroup(group).map(\.id), group.platformIDs)
        store.movePlatform(from: IndexSet(integer: 2), to: 0, withinGroup: group.id)
        let moved = try XCTUnwrap(store.customGroups.first { $0.id == group.id })
        XCTAssertEqual(store.platformsForGroup(moved).map(\.id), [china[2].id, china[0].id, china[1].id])
        let saved = try JSONDecoder().decode([CustomGroup].self, from: XCTUnwrap(UserDefaults.standard.data(forKey: "custom_groups")))
        XCTAssertEqual(saved.first { $0.id == group.id }?.platformIDs, moved.platformIDs)
        XCTAssertEqual(store.platforms(for: .china)[0].id, china[1].id)
    }
    @MainActor func testBothDecodersWarnForStalledStartupAndRecoverWithoutReopening() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let data = try Data(contentsOf: video)
        let session = MediaSession.shared, oldRate = session.rate
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene), root = UIViewController()
        window.rootViewController = root; window.makeKeyAndVisible()
        defer { session.stop(); session.setRate(oldRate); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        for extended in [false, true] {
            session.stop(); session.setRate(1)
            let server = try DownloadPlaybackHTTPFixture(files: ["/held.mp4": data], heldPaths: ["/held.mp4"])
            let url = try await server.start().appendingPathComponent("held.mp4")
            defer { server.stop() }
            let playback = MatroskaPlayback(), attachment = UUID()
            if extended {
                playback.attach(root.view); playback.open(url, persistPosition: false)
            } else {
                let surface = try XCTUnwrap(session.pictureInPicture.attach(id: attachment, primary: true))
                root.view.addSubview(surface); surface.frame = root.view.bounds
                session.playerSurfaces += 1
                session.open(url: url, persistPosition: false)
            }
            try await wait { extended ? playback.startupWarning != nil : session.startupWarning != nil }
            XCTAssertNil(extended ? playback.error : session.error, "A slow connection must remain recoverable")
            server.releaseDownloads()
            try await wait {
                extended ? (playback.player?.decodedFrameCount ?? 0) > 0 : session.pictureInPicture.surface?.playerLayer.isReadyForDisplay == true
            }
            try await wait { extended ? playback.startupWarning == nil : session.startupWarning == nil }
            session.outputVolumeChanged(0.42)
            XCTAssertEqual((extended ? playback.gestureFeedback : session.gestureFeedback)?.text, "42%")
            if !extended { session.pictureInPicture.detach(id: attachment); session.playerSurfaces -= 1 }
            playback.stop(); session.stop()
            session.outputVolumeChanged(0.8)
            XCTAssertNil(session.gestureFeedback, "Closed/background audio must not get a video HUD")
        }
    }
}


extension IncrementalFeatureTests {
    @MainActor func testPauseImmediatelyClearsIntentAndStopsTheActualVideoClockInBothModes() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared, oldRate = session.rate
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene), root = UIViewController()
        window.rootViewController = root; window.makeKeyAndVisible()
        defer { session.stop(); session.setRate(oldRate); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        for extended in [false, true] {
            session.stop(); session.setBackgrounded(false); session.setRate(1)
            let server = try DownloadPlaybackHTTPFixture(files: ["/clip.mp4": Data(contentsOf: video)])
            let url = try await server.start().appendingPathComponent("clip.mp4")
            defer { server.stop() }
            let playback = MatroskaPlayback(), attachment = UUID()
            if extended { playback.attach(root.view); playback.open(url) }
            else {
                let surface = try XCTUnwrap(session.pictureInPicture.attach(id: attachment, primary: true))
                root.view.addSubview(surface); surface.frame = root.view.bounds
                session.playerSurfaces += 1
                session.open(url: url, persistPosition: false)
            }
            defer {
                playback.stop(); session.stop()
                if !extended { session.pictureInPicture.detach(id: attachment); session.playerSurfaces -= 1 }
            }
            func clock() -> Double { extended ? (playback.player?.currentTime ?? 0) : session.player.currentTime().seconds }
            try await wait { session.playing && clock() > 0.4 }
            for attempt in 0..<3 {
                // Exercise both the normal and temporary-speed pause paths.
                if attempt == 1 { if extended { playback.beginTemporaryRate() } else { session.beginTemporaryRate() } }
                let before = clock(), start = ContinuousClock.now
                session.toggle()
                let commandTime = start.duration(to: .now)
                XCTAssertLessThan(commandTime, .milliseconds(150), "Pause must not block the main thread")
                XCTAssertFalse(session.isPlaybackRequested)
                XCTAssertFalse(session.playing, "Update the control during the same action, without waiting for a decoder callback")
                try await Task.sleep(for: .milliseconds(250))
                let stopped = clock()
                let displayedPictures = playback.player?.decodedFrameCount ?? 0
                if extended { XCTAssertFalse(playback.player?.isPlaying ?? true) }
                else { XCTAssertEqual(session.player.timeControlStatus, .paused) }
                XCTAssertLessThan(stopped - before, 0.45, "Decoded video must stop promptly in \(extended ? "Soulo" : "System")")
                try await Task.sleep(for: .milliseconds(650))
                XCTAssertEqual(clock(), stopped, accuracy: 0.1, "Check the decoder clock rather than the displayed timeline")
                XCTAssertFalse(session.playing)
                if extended {
                    XCTAssertLessThanOrEqual((playback.player?.decodedFrameCount ?? 0) - displayedPictures, 1,
                        "Rendered frames must stop too; a frozen clock label alone is insufficient")
                }
                print("PAUSE QA extended=\(extended) attempt=\(attempt) command=\(commandTime) clockAdvance=\(stopped-before)")
                session.toggle()
                try await wait { session.playing && clock() > stopped + 0.25 }
            }
        }
    }

    @MainActor func testPauseDuringInitialBufferingCancelsAutoplayInBothModes() async throws {
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let session = MediaSession.shared, oldRate = session.rate
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene), root = UIViewController()
        window.rootViewController = root; window.makeKeyAndVisible()
        defer { session.stop(); session.setRate(oldRate); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        for extended in [false, true] {
            session.stop(); session.setBackgrounded(false); session.setRate(1)
            let server = try DownloadPlaybackHTTPFixture(files: ["/clip.mp4": Data(contentsOf: video)], heldPaths: ["/clip.mp4"])
            let url = try await server.start().appendingPathComponent("clip.mp4")
            defer { server.stop() }
            let playback = MatroskaPlayback(); playback.attach(root.view)
            defer { playback.stop(); session.stop() }
            if extended { playback.open(url) } else { session.open(url: url, persistPosition: false) }
            try await wait { !server.receivedRequests.isEmpty }
            XCTAssertTrue(session.isPlaybackRequested)
            session.toggle()
            XCTAssertFalse(session.isPlaybackRequested, "A stopped decoder clock during buffering does not mean the user's intent was paused")
            XCTAssertFalse(session.playing)
            XCTAssertFalse(session.showsPlaybackWait)
            session.toggle()
            XCTAssertTrue(session.showsPlaybackWait, "A pending Play tap must give immediate feedback")
            session.toggle()
            XCTAssertFalse(session.showsPlaybackWait, "A second tap should cancel the pending Play immediately")
            server.releaseDownloads()
            try await Task.sleep(for: .milliseconds(900))
            let clock = extended ? (playback.player?.currentTime ?? 0) : session.player.currentTime().seconds
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(extended ? (playback.player?.currentTime ?? 0) : session.player.currentTime().seconds, clock, accuracy: 0.1)
            XCTAssertFalse(session.isPlaybackRequested); XCTAssertFalse(session.playing)
            if extended { XCTAssertFalse(playback.buffering) }
            session.toggle()
            try await wait { session.playing }
        }
    }
}


extension IncrementalFeatureTests {
    @MainActor func testLateExplicitWebSourceStartsSouloWithoutWarmingNativePlayer() async throws {
        final class LateSource: ObservableObject { @Published var source: DownloadPlaybackSource? }
        struct Harness: View {
            @ObservedObject var state: LateSource
            var body: some View {
                MediaPlaybackContent(initialSouloPlayback: state.source == nil ? nil : (time: 0, playing: false),
                    initialSouloSource: state.source, ownsExplicitSource: true)
            }
        }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let state = LateSource(), session = MediaSession.shared
        session.stop(); session.setBackgrounded(false)
        window.rootViewController = UIHostingController(rootView: Harness(state: state))
        window.makeKeyAndVisible()
        defer { session.stop(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await Task.sleep(for: .milliseconds(150))
        let webView = WKWebView(); webView.loadHTMLString("<p>Cookie source</p>", baseURL: URL(string: "https://media.test/"))
        try await wait { !webView.isLoading }
        state.source = DownloadPlaybackSource(asset: AVURLAsset(url: url), pageURL: URL(string: "https://media.test/"), webView: webView, persistPosition: false)
        try await wait { session.soulo != nil }
        XCTAssertEqual(session.soulo?.sourceURL, url)
        XCTAssertNil(session.player.currentItem)
    }
}
