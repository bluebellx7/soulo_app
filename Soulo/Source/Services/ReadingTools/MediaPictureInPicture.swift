import AVKit
import Combine

@MainActor
protocol MediaPiPController: AnyObject {
    var delegate: AVPictureInPictureControllerDelegate? { get set }
    var isPictureInPicturePossible: Bool { get }
    var isPictureInPictureActive: Bool { get }
    var canStartPictureInPictureAutomaticallyFromInline: Bool { get set }
    func startPictureInPicture()
    func stopPictureInPicture()
    func observePossibility(_ changed: @escaping @MainActor () -> Void) -> NSKeyValueObservation?
}

extension AVPictureInPictureController: MediaPiPController {
    func observePossibility(_ changed: @escaping @MainActor () -> Void) -> NSKeyValueObservation? {
        observe(\.isPictureInPicturePossible, options: [.initial, .new]) { _, _ in
            Task { @MainActor in changed() }
        }
    }
}

/// Owns the inline video surface for the entire PiP session, including after navigation away.
@MainActor
final class MediaPictureInPicture: NSObject, ObservableObject, @preconcurrency AVPictureInPictureControllerDelegate {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        weak var owner: MediaPictureInPicture?
        private var mountedSize: CGSize = .zero

        override func didMoveToWindow() {
            super.didMoveToWindow()
            mountedSize = .zero
            if window != nil { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil, !bounds.isEmpty, bounds.size != mountedSize else { return }
            mountedSize = bounds.size
            owner?.didMount(self)
        }
    }

    let supported: Bool
    @Published private(set) var possible = false
    @Published private(set) var active = false
    @Published private(set) var launching = false {
        didSet {
            if !launching {
                retryStart?.cancel()
                retryStart = nil
            }
        }
    }
    @Published private(set) var errorMessage: String?
    private let startupTimeout: Duration
    private(set) var surface: Surface?
    private let makeController: (AVPlayerLayer) -> MediaPiPController?
    private var controller: MediaPiPController?
    private var retryStart: Task<Void, Never>?
    private var retryDelay = 500
    private var observation: NSKeyValueObservation?
    private var readinessObservation: NSKeyValueObservation?
    private var attached = false
    private var attachment: UUID?
    private var attachmentIsPrimary = false
    private var attachmentIsFullscreen = false
    private var miniPlayerEligible = false
    private var decoderLayer: CALayer?
    private var samplePlayback: MiniSamplePlayback?
    private(set) var automatic = false
    #if DEBUG
    private(set) var automaticStartCount = 0
    #endif
    private var returnAfterStart = false
    var automaticStartEnabled: Bool { controller?.canStartPictureInPictureAutomaticallyFromInline == true }
    private var starting = false
    private var stopping = false
    private var requested = false
    var keepsPlaybackInBackground: Bool { active || starting || requested }
    private var startTimeout: Task<Void, Never>?
    private var restoration: ((Bool) -> Void)?
    private var restorationTimeout: Task<Void, Never>?

    init(supported: Bool = AVPictureInPictureController.isPictureInPictureSupported(), startupTimeout: Duration = .seconds(10),
         makeController: @escaping (AVPlayerLayer) -> MediaPiPController? = { layer in
             let pip = AVPictureInPictureController(playerLayer: layer)
             pip?.canStartPictureInPictureAutomaticallyFromInline = false
             return pip
         }) {
        self.supported = supported
        self.startupTimeout = startupTimeout
        self.makeController = makeController
        super.init()
    }

    func dismissError() { errorMessage = nil }

    // Leave the inline layer mounted. AVKit handles the transition, including
    // the system preference for automatic PiP. Never issue a manual start here.
    func configureMiniPlayer(playing: Bool, decoder: MatroskaPlayback?) {
        miniPlayerEligible = playing
        guard supported, !active, !starting, !stopping, !requested else { return }
        let layer = playing ? decoder?.player?.layer : nil
        if decoderLayer != nil, decoderLayer !== layer { releaseSurface() }
        if let decoder, let layer, surface == nil, controller == nil {
            let pip: MediaPiPController?
            if let video = layer as? AVPlayerLayer {
                pip = makeController(video)
            } else if let video = layer as? AVSampleBufferDisplayLayer {
                let playback = MiniSamplePlayback(decoder)
                pip = AVPictureInPictureController(contentSource: .init(
                    sampleBufferDisplayLayer: video, playbackDelegate: playback))
                samplePlayback = playback
            } else { return }
            guard let pip else { return }
            (layer as? AVPlayerLayer)?.player?.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            decoderLayer = layer
            install(pip)
        }
        updateAutomaticStart()
    }

    private func updateAutomaticStart() {
        let inline = decoderLayer != nil || (attached && !attachmentIsPrimary && !attachmentIsFullscreen)
        let enabled = miniPlayerEligible && inline && !requested && !stopping
        if automaticStartEnabled != enabled { controller?.canStartPictureInPictureAutomaticallyFromInline = enabled }
    }

    func returnToMiniPlayer() {
        guard automatic, !stopping else { return }
        if starting {
            returnAfterStart = true
        } else if active {
            stopping = true
            controller?.stopPictureInPicture()
        }
    }

    func attach(id: UUID, primary: Bool = true, fullscreen: Bool = false) -> Surface? {
        // SwiftUI can briefly construct the mini-player while the full player's
        // surface count is being published. Never let that thumbnail steal the
        // primary layer and then detach it as the mini-player disappears.
        guard primary || !attached || !attachmentIsPrimary else { return nil }
        // During rotation the outgoing preview may update again. It must
        // not reparent the live fullscreen layer behind the presented screen.
        if attached, attachmentIsFullscreen, !fullscreen, surface?.window != nil { return nil }
        if decoderLayer != nil {
            guard !starting, !active, !stopping else { return nil }
            releaseSurface()
        }
        attachmentIsPrimary = primary
        attachmentIsFullscreen = fullscreen
        attachment = id
        attached = true
        updateAutomaticStart()
        if let surface { return surface }
        let view = Surface()
        view.owner = self
        view.backgroundColor = .black
        view.playerLayer.player = MediaSession.shared.player
        view.playerLayer.videoGravity = .resizeAspect
        surface = view
        readinessObservation = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak view] _, _ in
            Task { @MainActor in
                guard let self, let view, self.surface === view else { return }
                self.startIfReady()
            }
        }
        return view
    }

    private func prepareController(for view: Surface) {
        // A new SwiftUI host initially has an offscreen, zero-sized layer.
        guard supported, controller == nil, let pip = makeController(view.playerLayer) else { return }
        install(pip)
    }

    private func install(_ pip: MediaPiPController) {
        controller = pip
        pip.delegate = self
        updateAutomaticStart()
        observation = pip.observePossibility { [weak self, weak pip] in
            guard let self, let pip, self.controller === pip else { return }
            self.possible = pip.isPictureInPicturePossible
            self.startIfReady()
        }
    }

    private func didMount(_ view: Surface) {
        guard surface === view, attached else { return }
        finishRestoration(true)
        prepareController(for: view)
        startIfReady()
    }

    func detach(id: UUID) {
        guard attachment == id else { return }
        attachment = nil
        attached = false
        if !active && !starting && !stopping && !requested { releaseSurface() }
    }

    func toggle() {
        if active { controller?.stopPictureInPicture() }
        else { requestStart() }
    }

    /// Decoder handoffs can precede the new AVPlayerLayer by a frame. Retain the
    /// user's request until that actual layer is mounted and ready for PiP.
    func requestStart() {
        guard supported else { errorMessage = ToolText.text("media_pip_unavailable"); return }
        guard !active, !starting, !requested else { return }
        errorMessage = nil; launching = true
        requested = true
        updateAutomaticStart()
        retryDelay = 500
        startTimeout?.cancel()
        startTimeout = Task { @MainActor [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: self.startupTimeout) } catch { return }
            guard self.requested || self.starting else { return }
            self.stopping = self.stopping || (self.starting && self.controller != nil)
            self.requested = false; self.starting = false; self.launching = false
            self.updateAutomaticStart()
            self.controller?.stopPictureInPicture()
            MediaSession.shared.pauseVideoIfBackgrounded()
            self.errorMessage = ToolText.text("media_pip_unavailable")
            if !self.attached && !self.stopping { self.releaseSurface() }
        }
        // A paused, newly loaded item may not render its first frame until
        // playback starts. Prime it while waiting for the PiP source to be ready.
        MediaSession.shared.play()
        startIfReady()
    }
    private func startIfReady() {
        guard requested, !active, !starting, !stopping, attached,
              let surface, surface.window != nil, !surface.bounds.isEmpty,
              surface.playerLayer.isReadyForDisplay else { return }
        guard let controller, controller.isPictureInPicturePossible, retryStart == nil else { return }
        // During a decoder handoff AVKit can report "possible" before its PiP
        // scene is ready, ignoring start without any delegate callback. Keep
        // the same controller and layer alive, and retry only unacknowledged
        // starts. The original request timeout bounds the entire operation.
        let delay = retryDelay
        retryDelay = min(2_000, delay * 2)
        retryStart = Task { @MainActor [weak self, weak controller] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, let controller, self.controller === controller, self.requested,
                  !self.starting, !self.stopping, !controller.isPictureInPictureActive else { return }
            self.retryStart = nil
            self.startIfReady()
        }
        controller.startPictureInPicture()
    }

    func stop() {
        miniPlayerEligible = false
        automatic = false
        returnAfterStart = false
        updateAutomaticStart()
        requested = false; startTimeout?.cancel(); startTimeout = nil
        launching = false; errorMessage = nil
        stopping = stopping || active || (starting && controller != nil) || controller?.isPictureInPictureActive == true
        controller?.stopPictureInPicture()
        starting = false
        active = false
        finishRestoration(false)
        if !attached && !stopping { releaseSurface() }
    }

    private func releaseSurface() {
        stopping = false
        readinessObservation = nil
        observation = nil
        controller?.delegate = nil
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller = nil
        (decoderLayer as? AVPlayerLayer)?.player?.audiovisualBackgroundPlaybackPolicy = .automatic
        decoderLayer = nil
        samplePlayback = nil
        possible = false
        surface?.owner = nil
        surface?.playerLayer.player = nil
        surface = nil
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        willStart(pictureInPictureController)
    }

    func willStart(_ pictureInPictureController: MediaPiPController) {
        guard controller === pictureInPictureController, !stopping else { return }
        if !requested && !starting && !launching {
            guard automaticStartEnabled else { return }
            automatic = true
            returnAfterStart = false
        }
        requested = false
        retryStart?.cancel()
        starting = true; launching = true
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        didStart(pictureInPictureController)
    }

    func didStart(_ pictureInPictureController: MediaPiPController) {
        guard controller === pictureInPictureController, !stopping, starting || launching else {
            pictureInPictureController.stopPictureInPicture(); return
        }
        requested = false
        starting = false
        active = true
        #if DEBUG
        if automatic { automaticStartCount += 1 }
        #endif
        launching = false; startTimeout?.cancel(); startTimeout = nil
        if returnAfterStart { returnToMiniPlayer() }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                   failedToStartPictureInPictureWithError error: Error) {
        failedToStart(pictureInPictureController, error: error)
    }

    func failedToStart(_ pictureInPictureController: MediaPiPController, error: Error) {
        guard controller === pictureInPictureController else { return }
        let wasAutomatic = automatic || (!requested && !starting && automaticStartEnabled)
        automatic = false
        returnAfterStart = false
        starting = false
        active = false
        if stopping && requested {
            stopping = false
            restartAfterStopCallback()
            return
        }
        stopping = false
        requested = false; launching = false; startTimeout?.cancel(); startTimeout = nil
        MediaSession.shared.pauseVideoIfBackgrounded()
        if wasAutomatic {
            MediaSession.shared.automaticMiniPlayerStartFailed(self)
        } else {
            errorMessage = error.localizedDescription
        }
        if !attached && (decoderLayer == nil || !miniPlayerEligible) { releaseSurface() }
        else { updateAutomaticStart() }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        didStop(pictureInPictureController)
    }

    func didStop(_ pictureInPictureController: MediaPiPController) {
        guard controller === pictureInPictureController else { return }
        let wasAutomatic = automatic
        automatic = false
        returnAfterStart = false
        starting = false
        active = false
        stopping = false
        if requested { restartAfterStopCallback() }
        else { launching = false }
        MediaSession.shared.pauseVideoIfBackgrounded()
        if !attached && !requested && !starting && !(wasAutomatic && decoderLayer != nil && miniPlayerEligible) {
            releaseSurface()
        } else { updateAutomaticStart() }
    }

    private func restartAfterStopCallback() {
        // AVKit finishes its stop transition after returning from the delegate.
        // A synchronous restart here can be ignored even while possible is true.
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.startIfReady()
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        if controller === pictureInPictureController, automatic {
            completionHandler(MediaSession.shared.showsMiniPlayer)
            return
        }
        // An explicit stop tears down playback. A late AVKit restore callback
        // must not bring back a player page for that stopped item.
        guard controller === pictureInPictureController, !stopping, MediaSession.shared.url != nil else {
            completionHandler(false)
            return
        }
        if attached, surface?.window != nil { completionHandler(true); return }
        finishRestoration(false)
        restoration = completionHandler
        MediaSession.shared.expanded = true
        restorationTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.finishRestoration(false)
        }
    }

    private func finishRestoration(_ success: Bool) {
        restorationTimeout?.cancel()
        restorationTimeout = nil
        let completion = restoration
        restoration = nil
        completion?(success)
    }
}

/// Extended formats render directly to a sample-buffer layer. Use the same
/// decoder and clock for PiP instead of reopening the source in AVPlayer.
@MainActor private final class MiniSamplePlayback: NSObject, @preconcurrency AVPictureInPictureSampleBufferPlaybackDelegate {
    private weak var playback: MatroskaPlayback?
    init(_ playback: MatroskaPlayback) { self.playback = playback }

    func pictureInPictureController(_ pip: AVPictureInPictureController, setPlaying playing: Bool) {
        if playing { playback?.play() } else { playback?.pause() }
        pip.invalidatePlaybackState()
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pip: AVPictureInPictureController) -> Bool {
        playback?.isPlaybackRequested != true
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pip: AVPictureInPictureController) -> CMTimeRange {
        guard let playback, let decoder = playback.player else { return .invalid }
        guard decoder.isSeekable, playback.duration.isFinite, playback.duration > 0, playback.elapsed.isFinite else {
            return CMTimeRange(start: .zero, duration: .positiveInfinity)
        }
        // The decoder sends immediate frames on the host clock.
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let offset = CMTime(seconds: min(playback.duration, max(0, playback.elapsed)), preferredTimescale: 600)
        return CMTimeRange(start: now - offset, duration: CMTime(seconds: playback.duration, preferredTimescale: 600))
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}

    func pictureInPictureController(_ pip: AVPictureInPictureController, skipByInterval interval: CMTime,
                                    completion: @escaping () -> Void) {
        defer { completion() }
        guard let playback, playback.player?.isSeekable == true, interval.seconds.isFinite else { return }
        playback.seek(playback.elapsed + interval.seconds)
        pip.invalidatePlaybackState()
    }
}
