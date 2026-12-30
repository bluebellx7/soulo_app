import XCTest
import SwiftUI
import Combine
import AVKit
@testable import Soulo

@MainActor
final class MediaPictureInPictureTests: XCTestCase {
    func testUnchangedSouloStateDoesNotRepeatedlyInvalidatePlayerMenus() {
        let session = MediaSession.shared
        session.stop()
        defer { session.stop() }
        let playback = MatroskaPlayback()
        session.adoptSoulo(playback, url: URL(fileURLWithPath: "/tmp/unchanged-player.mp4"), title: nil,
            source: nil, pageURL: nil, systemAvailable: true)
        var changes = 0
        let observation = session.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        for _ in 0..<20 { session.updateSouloState(playback) }
        XCTAssertEqual(changes, 0, "Polling unchanged state must not continuously replace an open native menu")
    }

    private final class SurfaceState: ObservableObject { @Published var primary = true }
    private struct Surfaces: View {
        @ObservedObject var state: SurfaceState
        var body: some View {
            VStack {
                if state.primary { InlineVideoSurface().frame(height: 220) }
                InlineVideoSurface(countsAsPlayerSurface: false).frame(width: 96, height: 54)
            }
        }
    }

    func testMiniSurfaceRecoversAfterPrimarySurfaceDisappears() async throws {
        let session = MediaSession.shared
        session.stop(); session.playerSurfaces = 0
        let state = SurfaceState()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Surfaces(state: state)); window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible(); session.stop() }
        func hosts(_ view: UIView) -> [InlineVideoSurface.Host] {
            (view as? InlineVideoSurface.Host).map { [$0] } ?? view.subviews.flatMap(hosts)
        }
        let root = try XCTUnwrap(window.rootViewController?.view)
        root.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let mini = try XCTUnwrap(hosts(root).first { !$0.countsAsPlayerSurface })
        XCTAssertNil(mini.video, "A thumbnail must not steal the mounted full-player layer")
        state.primary = false
        for _ in 0..<60 {
            if mini.video?.window != nil && session.playerSurfaces == 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(session.pictureInPicture.surface?.superview === mini,
                      "The already-created thumbnail must retry attachment after the full player leaves")
        XCTAssertNotNil(mini.video?.window)
        XCTAssertEqual(session.playerSurfaces, 0)
        window.rootViewController = nil
        try await Task.sleep(for: .milliseconds(50))
    }

    func testQueuedStartTimesOutAndRepeatedTapsDoNotPostponeIt() async throws {
        let pip = MediaPictureInPicture(supported: true, startupTimeout: .milliseconds(60))
        defer { pip.stop() }
        pip.requestStart()
        XCTAssertTrue(pip.launching); XCTAssertTrue(pip.keepsPlaybackInBackground)
        try await Task.sleep(for: .milliseconds(30)); pip.requestStart()
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertFalse(pip.launching); XCTAssertFalse(pip.keepsPlaybackInBackground)
        XCTAssertNotNil(pip.errorMessage)
        pip.requestStart()
        XCTAssertTrue(pip.launching); XCTAssertNil(pip.errorMessage)
        pip.stop()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(pip.errorMessage); XCTAssertFalse(pip.launching)
    }

    func testFullscreenKeepsVideoWhileThePreviousPreviewRelayouts() throws {
        let session = MediaSession.shared
        session.stop()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let inline = InlineVideoSurface.Host(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        let full = InlineVideoSurface.Host(frame: .zero)
        full.fullscreen = true
        let latePreview = InlineVideoSurface.Host(frame: inline.frame)
        let pip = session.pictureInPicture
        defer {
            for view in [full, inline, latePreview] {
                view.removeFromSuperview()
                pip.detach(id: view.attachment)
            }
            session.stop()
        }
        window.addSubview(inline)
        inline.layoutIfNeeded()
        let video = try XCTUnwrap(inline.video)
        window.addSubview(full)
        full.layoutIfNeeded()
        XCTAssertTrue(video.superview === inline)
        full.frame = CGRect(x: 0, y: 0, width: 810, height: 375)
        full.setNeedsLayout()
        full.layoutIfNeeded()
        XCTAssertTrue(video.superview === full)
        window.addSubview(latePreview)
        latePreview.layoutIfNeeded()
        inline.setNeedsLayout()
        inline.layoutIfNeeded()
        XCTAssertTrue(video.superview === full)
        XCTAssertEqual(video.frame, full.bounds)
        XCTAssertTrue(video.playerLayer.player === session.player)
        full.removeFromSuperview()
        inline.setNeedsLayout()
        inline.layoutIfNeeded()
        pip.detach(id: full.attachment)
        XCTAssertTrue(video.superview === inline)
        XCTAssertTrue(pip.surface === video)
        XCTAssertEqual(video.frame, inline.bounds)

        let playback = MatroskaPlayback()
        let extendedFull = MatroskaVideoSurface(frame: full.frame)
        extendedFull.fullscreen = true
        window.addSubview(extendedFull)
        playback.attach(extendedFull)
        playback.attach(latePreview)
        XCTAssertTrue(playback.drawable.superview === extendedFull)
        extendedFull.removeFromSuperview()
        playback.attach(latePreview)
        XCTAssertTrue(playback.drawable.superview === latePreview)
    }

    func testBusyDisplayOnlyDeliversTheLatestDecodedFrame() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: nil)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        defer { reader.cancelReading() }
        let pending = PendingVideoFrame()
        let first = try XCTUnwrap(output.copyNextSampleBuffer())
        let second = try XCTUnwrap(output.copyNextSampleBuffer())
        XCTAssertTrue(pending.replace(with: first))
        XCTAssertFalse(pending.replace(with: second))
        XCTAssertTrue(pending.take() === second)
        XCTAssertNil(pending.take())
        XCTAssertTrue(pending.replace(with: first))
        XCTAssertTrue(pending.take() === first)
    }

    @MainActor private final class Controller: MediaPiPController {
        weak var delegate: AVPictureInPictureControllerDelegate?
        var canStartPictureInPictureAutomaticallyFromInline = false
        var isPictureInPicturePossible = false
        var isPictureInPictureActive = false
        var changed: (@MainActor () -> Void)?
        var starts = 0
        func startPictureInPicture() { starts += 1 }
        var stops = 0
        func stopPictureInPicture() { stops += 1 }
        func observePossibility(_ changed: @escaping @MainActor () -> Void) -> NSKeyValueObservation? {
            self.changed = changed
            return nil
        }
    }

    func testAutoPiPOnlyArmedForPlayingMiniPlayerAndNeverStartsManually() async throws {
        let controller = Controller()
        let pip = MediaPictureInPicture(supported: true) { _ in controller }
        try await withCompactSurface(pip) { surface in
            XCTAssertFalse(pip.automaticStartEnabled)
            pip.configureMiniPlayer(playing: true, decoder: nil)
            XCTAssertTrue(pip.automaticStartEnabled)
            XCTAssertEqual(controller.starts, 0)
            pip.configureMiniPlayer(playing: false, decoder: nil)
            XCTAssertFalse(pip.automaticStartEnabled)
            pip.configureMiniPlayer(playing: true, decoder: nil)
            let primary = UUID()
            XCTAssertTrue(pip.attach(id: primary, primary: true, fullscreen: true) === surface)
            XCTAssertFalse(pip.automaticStartEnabled)
            pip.detach(id: primary)
            XCTAssertFalse(controller.canStartPictureInPictureAutomaticallyFromInline)
        }
    }

    func testEarlyForegroundReturnAndAutomaticStartFailureCanRetry() async throws {
        let source = Controller()
        let pip = MediaPictureInPicture(supported: true) { _ in source }
        try await withCompactSurface(pip) { surface in
            let player = surface.playerLayer.player
            pip.configureMiniPlayer(playing: true, decoder: nil)
            pip.willStart(source)
            XCTAssertTrue(pip.automatic)
            XCTAssertTrue(pip.keepsPlaybackInBackground)
            pip.returnToMiniPlayer()
            pip.failedToStart(source, error: URLError(.cancelled))
            XCTAssertNil(pip.errorMessage)
            XCTAssertFalse(pip.automatic)
            XCTAssertFalse(pip.keepsPlaybackInBackground)
            XCTAssertTrue(pip.automaticStartEnabled)
            pip.willStart(source)
            pip.returnToMiniPlayer()
            pip.didStart(source)
            XCTAssertEqual(source.stops, 1)
            pip.didStop(source)
            XCTAssertFalse(pip.active)
            XCTAssertFalse(pip.automatic)
            XCTAssertTrue(pip.automaticStartEnabled)
            XCTAssertTrue(pip.surface?.playerLayer.player === player)
            pip.willStart(source)
            pip.didStart(source)
            XCTAssertTrue(pip.active)
            pip.returnToMiniPlayer()
            pip.returnToMiniPlayer()
            XCTAssertEqual(source.stops, 2, "A foreground notification can be delivered more than once")
            pip.didStop(source)
            pip.requestStart()
            pip.willStart(source)
            pip.didStart(source)
            XCTAssertFalse(pip.automatic)
            pip.returnToMiniPlayer()
            XCTAssertEqual(source.stops, 2, "Manual PiP remains active")
            pip.didStop(source)
        }
    }

    func testIgnoredStartRetriesWithoutReplacingThePlayingLayer() async throws {
        let controller = Controller()
        controller.isPictureInPicturePossible = true
        var sizes = [CGSize]()
        let pip = MediaPictureInPicture(supported: true) { layer in
            sizes.append(layer.bounds.size)
            return controller
        }
        try await withCompactSurface(pip) { surface in
            let item = surface.playerLayer.player?.currentItem
            pip.requestStart()
            pip.requestStart()
            controller.changed?()
            XCTAssertEqual(controller.starts, 1)
            for _ in 0..<70 where controller.starts < 2 {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(controller.starts, 2)
            XCTAssertEqual(sizes, [CGSize(width: 48, height: 38)])
            XCTAssertTrue(surface === pip.surface)
            XCTAssertTrue(surface.playerLayer.player?.currentItem === item)
            pip.stop()
            pip.requestStart()
            XCTAssertEqual(controller.starts, 3, "An ignored start must not leave PiP waiting for didStop")
        }
    }

    func testCompactRequestDoesNotRetryAfterCancellationOrDirectStart() async throws {
        let controller = Controller()
        let pip = MediaPictureInPicture(supported: true) { _ in controller }
        try await withCompactSurface(pip) { _ in
            pip.requestStart()
            pip.stop()
            try await Task.sleep(for: .milliseconds(650))
            XCTAssertEqual(controller.starts, 0)
            pip.requestStart()
            controller.isPictureInPicturePossible = true
            controller.changed?()
            controller.isPictureInPictureActive = true
            try await Task.sleep(for: .milliseconds(650))
            XCTAssertEqual(controller.starts, 1)
        }
    }

    private func withCompactSurface(_ pip: MediaPictureInPicture,
                                    test: (MediaPictureInPicture.Surface) async throws -> Void) async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let id = UUID(), player = AVPlayer()
        let surface = try XCTUnwrap(pip.attach(id: id, primary: false))
        defer {
            player.pause()
            pip.stop()
            pip.detach(id: id)
            player.replaceCurrentItem(with: nil)
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
        }
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        surface.playerLayer.player = player
        window.rootViewController?.view.addSubview(surface)
        surface.frame = CGRect(x: 12, y: 100, width: 48, height: 38)
        surface.layoutIfNeeded()
        player.isMuted = true
        player.replaceCurrentItem(with: AVPlayerItem(url: file))
        player.play()
        for _ in 0..<100 where !surface.playerLayer.isReadyForDisplay {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard surface.playerLayer.isReadyForDisplay else {
            XCTFail("Video did not render, mounted=\(surface.window === window), status=\(player.status.rawValue), rate=\(player.rate), error=\(String(describing: player.currentItem?.error))")
            return
        }
        try await test(surface)
    }

    private func withNativeMiniPlayer(_ body: (MediaSession, MediaPictureInPicture.Surface) async throws -> Void) async throws {
        let session = MediaSession.shared, pip = session.pictureInPicture
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let oldLoop = session.loop
        session.stop()
        session.loop = true
        defer {
            session.setBackgrounded(false); session.stop(); session.loop = oldLoop
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
        }
        window.rootViewController = UIHostingController(rootView: MediaMiniPlayer())
        window.makeKeyAndVisible()
        session.open(url: file, persistPosition: false)
        for _ in 0..<100 {
            if pip.surface?.playerLayer.isReadyForDisplay == true && session.player.rate > 0 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let thumbnail = try XCTUnwrap(pip.surface)
        XCTAssertEqual(thumbnail.bounds.size, CGSize(width: 48, height: 38))
        XCTAssertTrue(thumbnail.playerLayer.isReadyForDisplay)
        try await body(session, thumbnail)
    }

    func testNativeMiniPlayerKeepsThePlayingItemAcrossBackgroundTransitions() async throws {
        try await withNativeMiniPlayer { session, thumbnail in
            let item = try XCTUnwrap(session.player.currentItem)
            XCTAssertNil(session.soulo)
            for _ in 0..<2 {
                let before = session.player.currentTime().seconds
                session.setBackgrounded(true)
                XCTAssertTrue(session.isPlaybackRequested)
                try await Task.sleep(for: .milliseconds(300))
                session.setBackgrounded(false)
                XCTAssertTrue(session.showsMiniPlayer)
                XCTAssertTrue(session.pictureInPicture.surface === thumbnail)
                XCTAssertTrue(thumbnail.playerLayer.player === session.player)
                XCTAssertTrue(session.player.currentItem === item)
                XCTAssertGreaterThan(session.player.currentTime().seconds, before)
            }
        }
    }

    func testFirstPictureInPictureRequestFromCompactMiniPlayer() async throws {
        let pip = MediaSession.shared.pictureInPicture
        try XCTSkipUnless(pip.supported, "System Picture in Picture is unavailable")
        try await withNativeMiniPlayer { session, thumbnail in
            pip.requestStart()
            for _ in 0..<100 {
                if pip.active || pip.errorMessage != nil { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertFalse(pip.automatic)
            session.setBackgrounded(true)
            session.setBackgrounded(false)
            XCTAssertTrue(pip.active, "First compact PiP request failed: \(pip.errorMessage ?? "pending"), possible=\(pip.possible), bounds=\(thumbnail.bounds), ready=\(thumbnail.playerLayer.isReadyForDisplay), rate=\(session.player.rate)")
            // Let AVKit finish the stop transition before tearing down the scene.
            session.stop()
            for _ in 0..<100 where pip.surface != nil {
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertNil(pip.surface)
            XCTAssertFalse(session.expanded)
        }
    }

    func testNativeVideoStartsPictureInPictureFromPrimaryAndMiniSurfaces() async throws {
        let session = MediaSession.shared
        let pip = session.pictureInPicture
        try XCTSkipUnless(pip.supported, "The operating system does not support Picture in Picture")
        let oldLoop = session.loop
        session.stop(); session.playerSurfaces = 0
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "playback-h264-aac", withExtension: "mp4", subdirectory: "ReadingFixtures"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let state = SurfaceState()
        window.rootViewController = UIHostingController(rootView: Surfaces(state: state)); window.makeKeyAndVisible()
        defer { session.stop(); session.loop = oldLoop; window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        session.open(url: file, title: "Native PiP fixture", autoplay: false)
        session.loop = true
        for primary in [true, false] {
            state.primary = primary
            window.rootViewController?.view.setNeedsLayout()
            pip.requestStart()
            for _ in 0..<120 {
                if pip.active || pip.errorMessage != nil { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(pip.active, "Native PiP must actually start from \(primary ? "primary" : "mini") source: \(pip.errorMessage ?? "not ready"); possible=\(pip.possible), mounted=\(pip.surface?.window != nil), bounds=\(String(describing: pip.surface?.bounds)), ready=\(pip.surface?.playerLayer.isReadyForDisplay == true), item=\(String(describing: session.player.currentItem?.status)), time=\(session.elapsed), rate=\(session.player.rate), playbackError=\(session.error ?? "none")")
            guard pip.active else { return }
            let evidence = XCTAttachment(string: "active=\(pip.active), possible=\(pip.possible), mounted=\(pip.surface?.window != nil), elapsed=\(session.elapsed)")
            evidence.name = primary ? "native-pip-primary" : "native-pip-mini"; evidence.lifetime = .keepAlways; add(evidence)
            pip.stop()
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    func testUnsupportedStartHasAnImmediateVisibleFailure() {
        let pip = MediaPictureInPicture(supported: false)
        pip.requestStart()
        XCTAssertNotNil(pip.errorMessage)
        XCTAssertFalse(pip.launching); XCTAssertFalse(pip.keepsPlaybackInBackground)
        pip.dismissError(); XCTAssertNil(pip.errorMessage)
    }
}
