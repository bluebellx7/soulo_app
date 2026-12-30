import AVKit
import MediaPlayer
import Combine
import WebKit
import CryptoKit

@MainActor
final class VideoScreenAwakeService {
    static let shared = VideoScreenAwakeService()
    static let preferenceKey = "keep_screen_awake"
    private let preferenceOwner = UUID()
    private var userPreferenceEnabled = false
    private var owners = Set<UUID>()
    private var previousIdleTimerDisabled: Bool?

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.suspend() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reloadUserPreference() }
        }
        reloadUserPreference()
    }

    /// Use the same lease collection as playback, so disabling the setting
    /// never releases another player's request to keep the display awake.
    func reloadUserPreference() {
        let enabled = UserDefaults.standard.bool(forKey: Self.preferenceKey)
        guard enabled != userPreferenceEnabled else { return }
        userPreferenceEnabled = enabled
        setActive(enabled, owner: preferenceOwner)
    }

    func setActive(_ active: Bool, owner: UUID) {
        if active {
            if owners.isEmpty { previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled }
            owners.insert(owner)
        } else {
            owners.remove(owner)
        }
        refresh()
    }

    private func refresh() {
        if owners.isEmpty {
            if let previousIdleTimerDisabled {
                UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
                self.previousIdleTimerDisabled = nil
            }
        } else if UIApplication.shared.applicationState == .active {
            UIApplication.shared.isIdleTimerDisabled = true
        } else if let previousIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
        }
    }

    private func suspend() {
        if let previousIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
        }
    }
}

// The system advances the lock-screen clock using the supplied rate. Refresh
// it on state changes, discontinuities or occasional drift corrections.
struct VideoNowPlayingClock {
    private var last: (time: Double, elapsed: Double, duration: Double, rate: Float, title: String)?

    mutating func needsUpdate(now: Double, elapsed: Double, duration: Double, rate: Float, title: String) -> Bool {
        if let last, last.rate == rate, last.title == title, last.duration == duration {
            let delta = now - last.time
            if rate == 0 && elapsed == last.elapsed { return false }
            if rate > 0, delta < 5, abs(elapsed - last.elapsed - delta * Double(rate)) < 0.5 { return false }
        }
        last = (now, elapsed, duration, rate, title)
        return true
    }
}

/// One player shared by local files, resource previews, the mini-player and system controls.
@MainActor
final class MediaSession: ObservableObject {
    static let shared = MediaSession()
    lazy var player = AVPlayer()
    private var configured = false
    #if DEBUG
    @Published private(set) var volumeObservationEvents = 0
    @Published private(set) var pauseInputLatency: TimeInterval?
    private var lastControlTouch: TimeInterval?
    func recordVideoControlTouch(timestamp: TimeInterval) {
        guard ProcessInfo.processInfo.environment["SOULO_VIDEO_VOLUME_TRACE"] == "1" else { return }
        lastControlTouch = timestamp
    }
    func recordVideoPauseInput() {
        guard let lastControlTouch else { pauseInputLatency = nil; return }
        let delay = ProcessInfo.processInfo.systemUptime - lastControlTouch
        pauseInputLatency = (0..<5).contains(delay) ? delay : nil
        self.lastControlTouch = nil
    }
    #endif
    private var playbackObservationTask: Task<Void, Never>?
    @Published private(set) var startupWarning: String?
    @Published private(set) var playbackStalled = false
    @Published private(set) var videoLoading: VideoLoadingStatus?
    @Published private(set) var videoCacheProgress = VideoCacheProgress()
    @Published var retainedPiPController: AVPlayerViewController?
    var retainedPiPDelegate: AnyObject?
    let pictureInPicture = MediaPictureInPicture()
    let captions = VideoCaptions()
    @Published private(set) var url: URL? {
        didSet {
            if url != oldValue, captions.selection != nil { captions.configure(nil) }
        }
    }
    @Published private(set) var title = ""
    @Published private(set) var pageURL: URL?
    @Published private(set) var elapsed = 0.0
    private var pendingSeek: VideoPlaybackSeek?
    private var observedNativeTime = 0.0
    private var videoFrames = VideoFrameProgressWatch()
    weak var fullscreenFrameOutput: FullscreenFrameOutput?
    private var latestSeekID: UUID?
    private var hlsAdSkipState: HLSAdSkipState?
    private var pendingHLSAdInspection: HLSAdInspection?
    private var hlsAdFingerprintTask: Task<Void, Never>?
    private var hlsAdBoundaryObserver: Any?
    private var seekLoadingDelay: Task<Void, Never>?
    @Published private(set) var defersSeekSpinner = false
    @Published private(set) var duration = 0.0
    @Published private(set) var playing = false
    @Published var error: String?
    @Published var expanded = false
    @Published private(set) var hasVideo = false {
        didSet { if hasVideo != oldValue { updateAutomaticMiniPlayer() } }
    }
    @Published private(set) var videoIsLandscape = false
    @Published var playerSurfaces = 0
    @Published var playerPages = 0
    @Published var musicPlayerPages = 0
    @Published private(set) var webMediaContext: WebMediaPlaybackContext? {
        didSet {
            // Both native decoders and the dedicated page player adopt this
            // context synchronously. A failed probe never takes over the page.
            guard oldValue !== webMediaContext else { return }
            oldValue?.automaticMiniSource?.endAutomaticMiniPlayback()
            if let context = webMediaContext {
                context.automaticMiniSource?.beginAutomaticMiniPlayback(context)
            }
        }
    }
    @Published var pendingWebVideo: PendingWebVideo?
    @Published private(set) var pagePlayer: YouTubePlayerSource?
    @Published private(set) var showingPageAd = false
    @Published private(set) var soulo: MatroskaPlayback?
    @Published private(set) var souloSystemAvailable = true
    @Published private(set) var souloSystemAvailabilityPending = false
    private var souloCompatibilityTask: Task<Void, Never>?
    @Published private(set) var localAudioPlaylist: [URL] = []
    var localAudioIndex: Int? {
        guard let url, !localAudioPlaylist.isEmpty else { return nil }
        if let index = localAudioPlaylist.firstIndex(of: url) { return index }
        let resolved = url.resolvingSymlinksInPath()
        return localAudioPlaylist.firstIndex { $0.resolvingSymlinksInPath() == resolved }
    }
    var isAudioPlayback: Bool {
        if retainedDownloadSource?.webMediaContext?.resource.kind == .audio { return true }
        return url.map { FileVideoEpisodes.isAudio($0.path) } ?? false
    }
    private var remoteControlsInstalled = false
    @Published var loop = false
    @Published var mirrored = false
    @Published private(set) var rate: Float
    @Published private(set) var temporaryRate = false
    @Published private(set) var temporaryRateFeedback: Float?
    private var rateFeedbackDismissal: Task<Void, Never>?
    private var rateBeforeTemporary: Float?
    @Published private(set) var gestureFeedback: VideoGestureFeedback?
    @Published private(set) var seekPreview: Double?
    private var gestureFeedbackDismissal: Task<Void, Never>?
    private weak var adjustedScreen: UIScreen?
    private var originalBrightness: CGFloat?
    private var interruptedGeneration: UUID?
    private var timer: Any?
    private var observations = Set<AnyCancellable>()
    private var itemObservation: NSKeyValueObservation?
    private var presentationSizeObservation: NSKeyValueObservation?
    private(set) var generation = UUID()
    private var preparation = UUID()
    func reservePreparation() -> UUID { preparation = UUID(); return preparation }
    func ownsPreparation(_ token: UUID) -> Bool { preparation == token }
    private var lastSavedSecond = -1
    @Published private var wantsPlayback = false {
        didSet { if wantsPlayback != oldValue { updateAutomaticMiniPlayer() } }
    }
    private(set) var playbackIntentRevision = 0
    private var isInBackground = UIApplication.shared.applicationState == .background
    private var miniPlayerPresentations = Set<UUID>()
    // Audio mode survives dismissing the music page. Stop or replace the
    // playback session to leave it, just like an ordinary audio track.
    @Published private(set) var videoAudioOwner: UUID?
    var isVideoAudioMode: Bool { videoAudioOwner != nil }
    private var backgroundMiniPlayerGeneration: UUID?
    private var miniAudioFallback: Task<Void, Never>?
    private weak var suspendedMiniPlayerSurface: MediaPictureInPicture.Surface?
    private weak var suspendedMiniPlayerDecoder: AVPlaybackDecoder?
    private var foregroundVideoResume: (context: WebMediaPlaybackContext, generation: UUID, intent: Int)?
    var isPlaybackRequested: Bool { soulo?.isPlaybackRequested ?? wantsPlayback }
    // The audio session and decoder may still be starting after the button
    // has switched to Pause. Keep the controls in sync with toggle().
    var showsPlaybackWait: Bool {
        if let soulo { return soulo.showsBuffering }
        return wantsPlayback && error == nil && !defersSeekSpinner && (!playing || playbackStalled)
    }
    var showsMiniPlayer: Bool {
        url != nil && playerSurfaces == 0 && playerPages == 0 && musicPlayerPages == 0
            && soulo?.hasVisibleSurface != true && pagePlayer?.fullscreen != true && !expanded
            && (!pictureInPicture.active || pictureInPicture.automatic) && retainedPiPController == nil
    }
    private var persistsPosition = true
    private weak var sourceWebView: WKWebView?
    private var retainedDownloadSource: DownloadPlaybackSource?
    private var webHistoryProgress: WebVideoHistoryProgress?
    private var historyFullscreenPresentations = Set<UUID>()

    private var historyPresentation: WebVideoHistoryPresentation {
        !historyFullscreenPresentations.isEmpty && !isInBackground && !pictureInPicture.active ? .fullscreen : .inactive
    }

    func setHistoryFullscreenPresentation(_ id: UUID, visible: Bool) {
        if visible {
            historyFullscreenPresentations.insert(id)
            return
        }
        guard historyFullscreenPresentations.contains(id) else { return }
        if historyFullscreenPresentations.count == 1 {
            webHistoryProgress?.update(elapsed: soulo?.elapsed ?? observedNativeTime, duration: duration,
                                       playing: playing, presentation: historyPresentation, force: true)
        }
        historyFullscreenPresentations.remove(id)
    }

    func playbackTransferSource() -> DownloadPlaybackSource? {
        guard let asset = player.currentItem?.asset as? AVURLAsset else { return nil }
        if let retainedDownloadSource, retainedDownloadSource.asset === asset { return retainedDownloadSource }
        let source = DownloadPlaybackSource(asset: asset, pageURL: pageURL, webView: sourceWebView, persistPosition: persistsPosition)
        source.webMediaContext = webMediaContext
        return source
    }

    func deferDownloadPackageRemoval(for asset: AVURLAsset, at url: URL) -> Bool {
        guard let source = retainedDownloadSource,
              source.asset === asset || source.downloadAsset === asset else { return false }
        let souloSource = soulo?.preparedPlaybackSource?.native
        guard player.currentItem?.asset === source.asset || souloSource === source else { return false }
        source.removePackageWhenReleased(url)
        return true
    }
    private let screenAwakeOwner = UUID()
    lazy var sleepTimer = PlaybackSleepTimerService(pause: { [weak self] in self?.pause() })

    init() {
        let saved = UserDefaults.standard.float(forKey: "media.rate")
        rate = Self.validRate(saved) ? saved : 1
    }

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true
        player.allowsExternalPlayback = true
        AVAudioSession.sharedInstance().publisher(for: \.outputVolume).dropFirst()
            .receive(on: DispatchQueue.main).sink { [weak self] value in
                #if DEBUG
                self?.volumeObservationEvents += 1
                #endif
                self?.outputVolumeChanged(Double(value))
            }.store(in: &observations)
        timer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.updateTime(time) }
        }
        player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.soulo == nil, self.pagePlayer == nil else { return }
            self.playing = self.wantsPlayback && self.player.timeControlStatus == .playing && self.player.currentItem != nil
            self.updateScreenAwake()
            self.updateNowPlaying()
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime).receive(on: DispatchQueue.main).sink { [weak self] event in
            guard let self, event.object as? AVPlayerItem === self.player.currentItem else { return }
            self.endTemporaryRate()
            if self.sleepTimer.playbackEnded() { self.seek(0); return }
            if !self.loop, self.advanceLocalAudio(by: 1, wrapping: true) { return }
            self.seek(0)
            if self.loop { self.play() } else { self.pause() }
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] event in
            guard let raw = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = (event.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
            self?.handleInterruption(began: type == .began,
                shouldResume: AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume))
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] event in
            if (event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.pause() }
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification).receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.endTemporaryRate()
            self?.prepareMiniPlayerForBackground()
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification).receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.setBackgrounded(true)
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.sleepTimer.refresh()
            self?.setBackgrounded(false)
        }.store(in: &observations)
        installRemoteControls()
    }

    static func validRate(_ value: Float) -> Bool { value.isFinite && (0.5...16).contains(value) }

    static func prefersLandscape(width: CGFloat, height: CGFloat) -> Bool {
        width.isFinite && height.isFinite && height > 0 && width > height * 1.1
    }

    static func fullscreenLandscape(for size: CGSize) -> Bool? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return prefersLandscape(width: size.width, height: size.height)
    }

    static func videoTrackDisplaySize(in asset: AVAsset) async -> CGSize? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return nil }
        let transformed = size.applying(transform)
        return CGSize(width: abs(transformed.width), height: abs(transformed.height))
    }

    func open(url: URL, title: String? = nil, pageURL: URL? = nil, asset: AVURLAsset? = nil, webView: WKWebView? = nil, reservation: UUID? = nil, persistPosition: Bool? = nil, downloadSource: DownloadPlaybackSource? = nil, startAt: Double? = nil, autoplay: Bool = true, initialRate: Float? = nil) {
        if let reservation, !ownsPreparation(reservation) { return }
        if let videoAudioOwner { endVideoAudioMode(owner: videoAudioOwner) }
        releasePagePlayer()
        finishWebHistoryProgress()
        let audioOnly = downloadSource?.webMediaContext?.resource.kind == .audio || FileVideoEpisodes.isAudio(url.path)
        webMediaContext = downloadSource?.webMediaContext.flatMap { $0.resource.kind == .video ? $0 : nil }
        cancelSouloCompatibilityCheck()
        if let extended = soulo { soulo = nil; extended.stop(deactivateAudioSession: false) }
        if !localAudioPlaylist.contains(where: { $0.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }) { setLocalAudioPlaylist([]) }
        preparation = UUID()
        configureIfNeeded()
        savePosition()
        endTemporaryRate()
        clearTemporaryRateFeedback()
        interruptedGeneration = nil
        playbackObservationTask?.cancel(); startupWarning = nil; playbackStalled = false; videoLoading = nil
        clearHLSAdSkipping()
        videoCacheProgress = .init()
        generation = UUID()
        player.pause()
        sourceWebView = webView
        persistsPosition = persistPosition ?? webView?.configuration.websiteDataStore.isPersistent ?? true
        webHistoryProgress = persistsPosition ? webMediaContext?.historyProgress() : nil
        wantsPlayback = autoplay
        // Pause page media only when explicitly handing this page's media to the player.
        webView?.pauseAllMediaPlayback(completionHandler: {})
        self.url = url
        self.title = title?.isEmpty == false ? title! : url.lastPathComponent
        RecentLocalPlaybackStore.shared.beginPlayback(url: url,
            persistPosition: persistsPosition && !UserDefaults.standard.bool(forKey: "is_incognito"))
        self.pageURL = pageURL
        #if SOULO_ACCEPTANCE
        DeviceAcceptanceRun.shared.recordMediaPlayback(stage: "native", url: url, pageURL: pageURL,
            userAgent: webView?.customUserAgent, cookies: 0)
        #endif
        let savedRate = UserDefaults.standard.float(forKey: "media.rate")
        if let initialRate, Self.validRate(initialRate) { rate = initialRate }
        else if Self.validRate(savedRate) { rate = savedRate }
        elapsed = 0; duration = 0; error = nil; lastSavedSecond = -1
        pendingSeek = nil; observedNativeTime = 0
        latestSeekID = nil
        hasVideo = false
        videoIsLandscape = false
        mirrored = false
        updateScreenAwake()
        let playbackAsset: AVURLAsset
        if let asset {
            playbackAsset = asset
        } else if url.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
            do {
                playbackAsset = try OfflineHLSReference.playableAsset(for: url)
            } catch {
                player.replaceCurrentItem(with: nil)
                retainedDownloadSource = nil
                self.error = ToolText.text("media_unavailable")
                return
            }
        } else if url.pathExtension.lowercased() == "movpkg" {
            do {
                playbackAsset = try OfflineHLSReference.playablePackage(at: url)
            } catch {
                player.replaceCurrentItem(with: nil)
                retainedDownloadSource = nil
                self.error = ToolText.text("media_unavailable")
                return
            }
        } else {
            playbackAsset = AVURLAsset(url: url)
        }
        let item = AVPlayerItem(asset: playbackAsset)
        // Preserve pitch across the full speed range. The spectral algorithm also
        // avoids the observed time-domain clock stall when starting at 0.5×.
        item.audioTimePitchAlgorithm = .spectral
        player.replaceCurrentItem(with: item)
        if let inspection = HLSPlaybackBridge.adInspection(for: playbackAsset) {
            switch inspection {
            case .confirmed(let timeline): configureHLSAdSkipping(timeline, item: item)
            case .fingerprint: pendingHLSAdInspection = inspection
            }
        }
        retainedDownloadSource = downloadSource
        let cacheTransfer = HLSPlaybackBridge.transfer(for: playbackAsset) ?? ProgressiveVideoPlaybackBridge.transfer(for: playbackAsset)
        let onlineVideo = VideoLoadingStatus.isOnline(playbackAsset.url) && !url.isFileURL
            && !(downloadSource?.resourceLease is TorrentPlaybackLease)
        let observationStart = ContinuousClock.now
        videoFrames = VideoFrameProgressWatch()
        let token = generation
        playbackObservationTask = Task { @MainActor [weak self, weak item] in
            var watch = VideoStartupWatch()
            var progress = VideoProgressWatch()
            var transfer = VideoTransferMeter()
            _ = transfer.rate(totalBytes: 0, now: observationStart)
            var nextSample = observationStart.advanced(by: .seconds(1))
            while !Task.isCancelled {
                guard let self, let item, self.generation == token, self.player.currentItem === item, self.soulo == nil else { return }
                let itemReady = item.status == .readyToPlay
                let frameReady = itemReady && self.hasVideo
                    && self.pictureInPicture.surface?.playerLayer.isReadyForDisplay == true
                if frameReady, self.webMediaContext?.miniStartupFailure != nil { self.webMediaContext?.miniStartupFailure = nil }
                let audioReady = !self.hasVideo && self.webMediaContext?.resource.kind != .video
                    && itemReady && self.playing && self.elapsed > 0.1
                let active = UIApplication.shared.applicationState == .active
                    && (self.playerSurfaces > 0 || self.playerPages > 0)
                let warning = watch.update(now: Date.timeIntervalSinceReferenceDate,
                    requested: self.wantsPlayback && active && self.interruptedGeneration == nil, ready: frameReady || audioReady || self.player.isExternalPlaybackActive)
                let message = warning ? ToolText.text("media_start_timeout") : nil
                if self.startupWarning != message { self.startupWarning = message }
                if watch.completed, !onlineVideo { return }
                if onlineVideo, ContinuousClock.now >= nextSample {
                    nextSample = .now.advanced(by: .seconds(1))
                    let isVideo = self.hasVideo || self.webMediaContext?.resource.kind == .video
                    let buffered = isVideo && itemReady ? item.loadedTimeRanges.map(\.timeRangeValue) : []
                    let length = itemReady ? item.duration : CMTime.invalid
                    let complete = isVideo && VideoLoadingStatus.coversVideo(buffered, duration: length)
                    let bytes = cacheTransfer != nil || !isVideo || !itemReady ? nil : item.accessLog()?.events.reduce(nil as Int64?) { total, event in
                        let count = event.numberOfBytesTransferred
                        return count >= 0 ? (total ?? 0) + count : total
                    }
                    let loadStatus = cacheTransfer?.status ?? transfer.rate(totalBytes: bytes)
                    let loading: VideoLoadingStatus? = complete ? .complete : loadStatus
                    if self.videoLoading != loading { self.videoLoading = loading }
                    let cacheProgress = isVideo ? VideoCacheProgress(duration: length.seconds, buffered: buffered,
                        cache: cacheTransfer?.coverage ?? .init()) : .init()
                    if self.videoCacheProgress != cacheProgress { self.videoCacheProgress = cacheProgress }
                    let position = self.observedNativeTime
                    let requested = isVideo && watch.completed && active && self.wantsPlayback
                        && self.pendingSeek?.isPending(actual: position) != true
                        && self.interruptedGeneration == nil && !self.player.isExternalPlaybackActive
                    let clockStopped = progress.stalled(at: position, requested: requested,
                        receivingData: loadStatus?.isTransferring == true)
                    let monitoring = requested && itemReady && !self.isVideoAudioMode && !self.isInBackground
                        && self.player.timeControlStatus == .playing && !self.pictureInPicture.keepsPlaybackInBackground
                        && self.pictureInPicture.surface?.window != nil && self.latestSeekID == nil
                        && self.pendingSeek == nil && self.seekPreview == nil && !self.defersSeekSpinner
                    let frame = monitoring ? self.fullscreenFrameOutput?.frameTime(for: item) : nil
                    let videoStopped = self.videoFrames.stalled(at: position, duration: length.seconds, frame: frame)
                        && !item.tracks.contains { $0.currentVideoFrameRate > 0 }
                    let stalled = clockStopped || videoStopped
                    if self.playbackStalled != stalled { self.playbackStalled = stalled }
                }
                do { try await Task.sleep(for: watch.completed ? .seconds(1) : .milliseconds(250)) } catch { return }
            }
        }
        Task {
            guard !audioOnly else { return }
            if let size = await Self.videoTrackDisplaySize(in: item.asset),
               self.generation == token {
                // The presentation size is authoritative for adaptive streams.
                // Publish the video surface and its orientation together so a
                // quick fullscreen tap cannot use the old portrait default.
                let presented = item.presentationSize
                let width = presented.width > 0 ? presented.width : size.width
                let height = presented.height > 0 ? presented.height : size.height
                if width > 0, height > 0 {
                    self.videoIsLandscape = Self.prefersLandscape(width: width, height: height)
                    self.hasVideo = true
                    self.pauseVideoIfBackgrounded()
                    self.updateScreenAwake()
                }
            }
        }
        presentationSizeObservation = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard !audioOnly, let self, self.generation == token,
                      item.presentationSize.width > 0, item.presentationSize.height > 0 else { return }
                self.videoIsLandscape = Self.prefersLandscape(
                    width: item.presentationSize.width, height: item.presentationSize.height
                )
                self.hasVideo = true
                self.pauseVideoIfBackgrounded()
                self.updateScreenAwake()
            }
        }
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if item.status == .failed {
                    self.error = item.error?.localizedDescription ?? ToolText.text("media_unavailable")
                    self.webMediaContext?.handleMiniStartupFailure()
                    self.updateScreenAwake()
                } else if item.status == .readyToPlay {
                    if onlineVideo, item.duration.isNumeric,
                       self.hasVideo || self.webMediaContext?.resource.kind == .video || item.presentationSize.width > 0 {
                        // Build up a forward buffer for on-demand video. Live playback keeps AVPlayer's own target.
                        item.preferredForwardBufferDuration = 30
                    }
                    self.updateTime(self.player.currentTime())
                    let saved = startAt ?? (self.persistsPosition ? UserDefaults.standard.double(forKey: Self.positionKey(url)) : 0)
                    if VideoPlaybackTime.isValid(saved), saved > 0, item.duration.seconds.isFinite,
                       startAt != nil || saved < item.duration.seconds - 2 {
                        // A decoder handoff is an explicit position, including
                        // the final seconds. Only saved history restarts there.
                        self.seek(min(saved, max(0, item.duration.seconds - 0.1)))
                    }
                    if self.rate > 2 && !item.canPlayFastForward { self.rate = 2 }
                    self.pauseVideoIfBackgrounded()
                    if self.wantsPlayback && self.interruptedGeneration == nil { self.play() }
                }
            }
        }
    }

    func play() {
        playbackIntentRevision &+= 1
        if let pagePlayer {
            wantsPlayback = true
            pauseVideoIfBackgrounded()
            guard wantsPlayback else { return }
            interruptedGeneration = nil
            pagePlayer.command("play")
            return
        }
        if let soulo { soulo.play(); return }
        guard player.currentItem != nil else { return }
        let resuming = !wantsPlayback && interruptedGeneration == nil
        wantsPlayback = true
        pauseVideoIfBackgrounded()
        guard wantsPlayback else { return }
        interruptedGeneration = nil
        let token = generation, intent = playbackIntentRevision
        Task { [weak self] in
            guard let self, self.canStartPlayback(token, intent: intent) else { return }
            do {
                try await AudioSessionCoordinator.shared.activate(.playback)
            } catch {
                guard self.canStartPlayback(token, intent: intent) else { return }
                self.wantsPlayback = false
                if !(error is CancellationError) { self.error = error.localizedDescription }
                self.updateScreenAwake()
                return
            }
            guard self.canStartPlayback(token, intent: intent) else { return }
            let resume = resuming && !self.isInBackground && self.latestSeekID == nil
                && !(self.retainedDownloadSource?.resourceLease is TorrentPlaybackLease)
            VideoPlaybackSeek.play(self.player, rate: self.rate, resumingAt: resume ? self.elapsed : nil)
            self.updateScreenAwake()
        }
    }
    private func canStartPlayback(_ token: UUID, intent: Int) -> Bool {
        generation == token && playbackIntentRevision == intent && wantsPlayback
            && interruptedGeneration == nil && soulo == nil && player.currentItem != nil
    }
    func pause() {
        videoFrames.resetContinuity()
        playbackIntentRevision &+= 1
        if let pagePlayer {
            wantsPlayback = false
            interruptedGeneration = nil
            endTemporaryRate()
            pagePlayer.command("pause")
            return
        }
        if let soulo { soulo.pause(); return }
        #if DEBUG
        recordVideoPauseInput()
        #endif
        wantsPlayback = false; interruptedGeneration = nil
        endSeekLoadingDelay()
        player.pause(); playing = false
        endTemporaryRate(); savePosition(); updateNowPlaying()
        webHistoryProgress?.update(elapsed: observedNativeTime, duration: duration, playing: false,
                                   presentation: historyPresentation, force: true)
        updateScreenAwake()
    }
    func setMiniPlayerPresentation(_ id: UUID, visible: Bool) {
        if visible { miniPlayerPresentations.insert(id) }
        else { miniPlayerPresentations.remove(id) }
        if !isInBackground { updateMiniPlayerBackgroundPolicy() }
    }

    @discardableResult
    func beginVideoAudioMode(owner: UUID, source: URL) -> Bool {
        guard url == source, pagePlayer == nil, hasVideo, !isAudioPlayback,
              !pictureInPicture.active, videoAudioOwner == nil else { return false }
        videoAudioOwner = owner
        updateMiniPlayerBackgroundPolicy()
        updateScreenAwake()
        return true
    }

    func endVideoAudioMode(owner: UUID) {
        guard videoAudioOwner == owner else { return }
        videoAudioOwner = nil
        if isInBackground {
            backgroundMiniPlayerGeneration = nil
            pauseVideoIfBackgrounded()
            restoreMiniPlayerVideo()
        }
        updateMiniPlayerBackgroundPolicy()
        updateScreenAwake()
    }

    private func updateAutomaticMiniPlayer() {
        guard !isInBackground else { return }
        let eligible = !miniPlayerPresentations.isEmpty && showsMiniPlayer && hasVideo && isPlaybackRequested
            && !isVideoAudioMode && pagePlayer == nil && !player.isExternalPlaybackActive
        pictureInPicture.configureMiniPlayer(playing: eligible, decoder: soulo)
    }

    private func updateMiniPlayerBackgroundPolicy() {
        updateAutomaticMiniPlayer()
        player.audiovisualBackgroundPlaybackPolicy = isVideoAudioMode || (!miniPlayerPresentations.isEmpty && showsMiniPlayer)
            ? .continuesIfPossible : .automatic
    }

    private func prepareMiniPlayerForBackground() {
        guard isVideoAudioMode || (!miniPlayerPresentations.isEmpty && showsMiniPlayer) else { return }
        backgroundMiniPlayerGeneration = generation
        guard !pictureInPicture.keepsPlaybackInBackground, !player.isExternalPlaybackActive else { return }
        if pictureInPicture.automaticStartEnabled {
            // Detaching now prevents AVKit from picking up the inline layer.
            // Keep the existing background-audio path if the system declines.
            miniAudioFallback?.cancel()
            miniAudioFallback = Task { @MainActor [weak self, generation] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.isInBackground, self.generation == generation,
                      self.backgroundMiniPlayerGeneration == generation,
                      !self.pictureInPicture.keepsPlaybackInBackground, !self.player.isExternalPlaybackActive else { return }
                self.suspendMiniPlayerVideo()
            }
        } else {
            suspendMiniPlayerVideo()
        }
    }

    func automaticMiniPlayerStartFailed(_ source: MediaPictureInPicture) {
        guard source === pictureInPicture, isInBackground, backgroundMiniPlayerGeneration == generation,
              !pictureInPicture.keepsPlaybackInBackground, !player.isExternalPlaybackActive else { return }
        suspendMiniPlayerVideo()
    }

    private func suspendMiniPlayerVideo() {
        if let soulo {
            prepareMiniPlayerDecoderForBackground(soulo)
        } else if let surface = pictureInPicture.surface, surface.playerLayer.player === player {
            // Leave the same player and audio session running without an onscreen video output.
            suspendedMiniPlayerSurface = surface
            surface.playerLayer.player = nil
        }
    }

    func prepareMiniPlayerDecoderForBackground(_ playback: MatroskaPlayback) {
        guard backgroundMiniPlayerGeneration == generation, !pictureInPicture.keepsPlaybackInBackground, soulo === playback,
              let decoder = playback.player as? AVPlaybackDecoder, suspendedMiniPlayerDecoder !== decoder else { return }
        suspendedMiniPlayerDecoder = decoder
        decoder.setBackgroundAudio(true)
    }

    private func restoreMiniPlayerVideo() {
        if let surface = suspendedMiniPlayerSurface, surface === pictureInPicture.surface {
            surface.playerLayer.player = player
        }
        suspendedMiniPlayerSurface = nil
        if let decoder = suspendedMiniPlayerDecoder, soulo?.player === decoder {
            decoder.setBackgroundAudio(false)
        }
        suspendedMiniPlayerDecoder = nil
    }

    func setBackgrounded(_ backgrounded: Bool) {
        if isInBackground != backgrounded { videoFrames.resetContinuity() }
        let enteringBackground = backgrounded && !isInBackground
        if enteringBackground { prepareMiniPlayerForBackground() }
        isInBackground = backgrounded
        if backgrounded {
            let context = enteringBackground && isPlaybackRequested && SharedVideoFullscreenHost.isPresenting ? webMediaContext : nil
            pauseVideoIfBackgrounded()
            if let context, !isPlaybackRequested {
                foregroundVideoResume = (context, generation, playbackIntentRevision)
            }
        } else {
            miniAudioFallback?.cancel()
            miniAudioFallback = nil
            backgroundMiniPlayerGeneration = nil
            pictureInPicture.returnToMiniPlayer()
            restoreMiniPlayerVideo()
            updateMiniPlayerBackgroundPolicy()
            let resume = foregroundVideoResume
            foregroundVideoResume = nil
            if let resume, resume.context === webMediaContext, resume.generation == generation,
               resume.intent == playbackIntentRevision, SharedVideoFullscreenHost.isPresenting {
                play()
            }
            updateScreenAwake()
        }
    }
    /// Background audio and video in the mini-player or PiP/AirPlay continue.
    /// A normal video pause also clears playback intent so delayed readiness,
    /// seek completion or an interruption cannot restart it offscreen.
    func pauseVideoIfBackgrounded() {
        guard isInBackground, hasVideo || webMediaContext?.resource.kind == .video, isPlaybackRequested,
              !isVideoAudioMode, backgroundMiniPlayerGeneration != generation,
              !pictureInPicture.keepsPlaybackInBackground,
              !player.isExternalPlaybackActive else { return }
        pause()
    }
    func handleInterruption(began: Bool, shouldResume: Bool) {
        videoFrames.resetContinuity()
        if let soulo { soulo.handleInterruption(began: began, shouldResume: shouldResume); return }
        if began {
            if interruptedGeneration == nil { interruptedGeneration = wantsPlayback ? generation : nil }
            endTemporaryRate()
            if let pagePlayer { pagePlayer.command("pause") }
            else { player.pause(); savePosition() }
            updateNowPlaying()
            updateScreenAwake()
        } else {
            let resume = shouldResume && interruptedGeneration == generation && wantsPlayback
            interruptedGeneration = nil
            if resume { play() } else { wantsPlayback = false; updateScreenAwake() }
        }
    }
    private var currentPlaybackRate: Float {
        pagePlayer == nil ? player.rate : (playing ? rate : 0)
    }
    var canBeginTemporaryRate: Bool {
        gestureFeedback?.kind != .seek && !temporaryRate && hasVideo && wantsPlayback
            && currentPlaybackRate > 0 && currentPlaybackRate < Float(VideoPlaybackPreferences.holdSpeed())
    }

    func beginTemporaryRate() {
        // HLS can report no fast-forward support while still accepting 2.5×.
        // Apply the shared setting and read back AVPlayer's rate for feedback.
        let target = Float(VideoPlaybackPreferences.holdSpeed())
        guard canBeginTemporaryRate else { return }
        rateBeforeTemporary = currentPlaybackRate
        temporaryRate = true
        if let pagePlayer { pagePlayer.command("rate", Double(target)) }
        else { player.rate = target }
        rateFeedbackDismissal?.cancel()
        temporaryRateFeedback = pagePlayer == nil ? player.rate : target
        updateNowPlaying()
    }
    func endTemporaryRate() {
        guard temporaryRate else { return }
        temporaryRate = false
        let restoredRate = rateBeforeTemporary ?? rate
        rateBeforeTemporary = nil
        if let pagePlayer { pagePlayer.command("rate", Double(restoredRate)) }
        else if player.rate > 0 { player.rate = restoredRate }
        temporaryRateFeedback = currentPlaybackRate > 0 ? currentPlaybackRate : nil
        rateFeedbackDismissal?.cancel()
        rateFeedbackDismissal = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            self?.temporaryRateFeedback = nil
        }
        updateNowPlaying()
    }
    private func clearTemporaryRateFeedback() {
        rateFeedbackDismissal?.cancel()
        rateFeedbackDismissal = nil
        temporaryRateFeedback = nil
    }
    func adjustBrightness(_ value: CGFloat, screen: UIScreen) {
        if adjustedScreen == nil { adjustedScreen = screen; originalBrightness = screen.brightness }
        screen.brightness = min(1, max(0, value))
        showAdjustment(.brightness, value: Double(screen.brightness))
    }
    func showAdjustment(_ kind: VideoGestureFeedback.Kind, value: Double) {
        endTemporaryRate()
        gestureFeedbackDismissal?.cancel()
        gestureFeedback = VideoGestureFeedback(kind: kind, value: min(1, max(0, value)))
    }
    func showSeekPreview(_ target: Double, start: Double) {
        endTemporaryRate(); gestureFeedbackDismissal?.cancel()
        seekPreview = target
        gestureFeedback = VideoGestureFeedback(kind: .seek, value: target, delta: target - start)
    }
    func outputVolumeChanged(_ value: Double) {
        guard value.isFinite, !isInBackground, UIApplication.shared.applicationState == .active else { return }
        if musicPlayerPages > 0, !hasVideo || isVideoAudioMode, url != nil {
            showAdjustment(.volume, value: value)
            finishAdjustment(after: .milliseconds(2200))
        } else if let soulo {
            guard soulo.hasVisibleSurface else { return }
            soulo.showAdjustment(.volume, value: value); soulo.finishAdjustment(after: .milliseconds(2200))
        } else if pagePlayer?.fullscreen == true || (player.currentItem != nil && (playerSurfaces > 0 || playerPages > 0)) {
            gestureFeedbackDismissal?.cancel()
            gestureFeedback = VideoGestureFeedback(kind: .volume, value: min(1, max(0, value)))
            finishAdjustment(after: .milliseconds(2200))
        }
    }
    func finishAdjustment(after delay: Duration = .milliseconds(1500)) {
        seekPreview = nil
        gestureFeedbackDismissal?.cancel()
        gestureFeedbackDismissal = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.gestureFeedback = nil
        }
    }
    func updateFileReference(from oldURL: URL, to newURL: URL) {
        let defaults = UserDefaults.standard
        let oldCurrent = url
        let current = oldCurrent.flatMap { LibraryFileActions.relocated($0, from: oldURL, to: newURL) }
        let positions = Set(localAudioPlaylist + [oldCurrent].compactMap { $0 }).compactMap { old -> (URL, URL, Any)? in
            guard let next = LibraryFileActions.relocated(old, from: oldURL, to: newURL),
                  let value = defaults.object(forKey: Self.positionKey(old)) else { return nil }
            return (old, next, value)
        }
        let queue = localAudioPlaylist.map { LibraryFileActions.relocated($0, from: oldURL, to: newURL) ?? $0 }
        setLocalAudioPlaylist(queue)
        if let current {
            let time = elapsed, resume = wantsPlayback
            if let soulo { soulo.relocate(from: oldURL, to: newURL, logicalURL: current) }
            else {
                let oldAsset = player.currentItem?.asset as? AVURLAsset
                let nextAsset = oldAsset.flatMap { LibraryFileActions.relocated($0.url, from: oldURL, to: newURL) }.map { AVURLAsset(url: $0) } ?? oldAsset
                let retained = retainedDownloadSource
                let source = nextAsset.map { DownloadPlaybackSource(asset: $0, pageURL: pageURL, webView: sourceWebView, persistPosition: persistsPosition) }
                source?.resourceLease = retained
                open(url: current, title: current.lastPathComponent, asset: nextAsset, persistPosition: persistsPosition,
                     downloadSource: source, startAt: time, autoplay: resume)
            }
            setLocalAudioPlaylist(queue)
        }
        for (old, next, value) in positions {
            defaults.set(value, forKey: Self.positionKey(next)); defaults.removeObject(forKey: Self.positionKey(old))
        }
    }

    func toggle() {
        if let soulo { playbackIntentRevision &+= 1; soulo.togglePlayback(); return }
        // Intent is authoritative even while readiness, interruption or a seek
        // leaves the decoder clock stopped. A second tap cancels that Play.
        wantsPlayback ? pause() : play()
    }
    func stop() { stop(deactivateAudioSession: true) }
    func stop(deactivateAudioSession: Bool) {
        if let videoAudioOwner { endVideoAudioMode(owner: videoAudioOwner) }
        releasePagePlayer()
        finishWebHistoryProgress()
        playbackObservationTask?.cancel(); playbackObservationTask = nil; startupWarning = nil; playbackStalled = false; videoLoading = nil
        clearHLSAdSkipping()
        videoCacheProgress = .init()
        cancelSouloCompatibilityCheck()
        if let extended = soulo { soulo = nil; extended.stop(deactivateAudioSession: false) }
        if deactivateAudioSession { setLocalAudioPlaylist([]); sleepTimer.cancel(); webMediaContext = nil }
        pause(); generation = UUID(); preparation = UUID(); itemObservation = nil; presentationSizeObservation = nil
        clearTemporaryRateFeedback()
        pictureInPicture.stop()
        gestureFeedbackDismissal?.cancel(); gestureFeedbackDismissal = nil; gestureFeedback = nil; seekPreview = nil
        if let originalBrightness { adjustedScreen?.brightness = originalBrightness }
        adjustedScreen = nil; originalBrightness = nil
        retainedPiPController?.player = nil; retainedPiPController = nil; retainedPiPDelegate = nil
        player.replaceCurrentItem(with: nil); url = nil; expanded = false
        playing = false; elapsed = 0; duration = 0; error = nil
        pendingSeek = nil; observedNativeTime = 0
        latestSeekID = nil
        retainedDownloadSource = nil
        hasVideo = false; videoIsLandscape = false
        updateScreenAwake()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if deactivateAudioSession {
            AudioSessionCoordinator.shared.deactivate(.playback)
        }
    }
    @discardableResult func setRate(_ value: Float) -> Bool {
        if let pagePlayer {
            guard Self.validRate(value) else { return false }
            endTemporaryRate()
            rate = value
            pagePlayer.command("rate", Double(value))
            return true
        }
        if let soulo {
            guard value.isFinite, (0.5...4).contains(value) else { return false }
            soulo.setRate(value); updateSouloState(soulo); return true
        }
        guard Self.validRate(value) else { return false }
        let rateUnavailable = ToolText.text("media_rate_unavailable")
        guard value <= 2 || player.currentItem?.canPlayFastForward == true else {
            error = rateUnavailable; return false
        }
        if error == rateUnavailable { error = nil }
        endTemporaryRate()
        rate = value
        UserDefaults.standard.set(value, forKey: "media.rate")
        player.defaultRate = value
        if player.rate > 0 { player.rate = value }
        clearTemporaryRateFeedback()
        updateNowPlaying(); return true
    }
    func captureFrame(from output: AVPlayerItemVideoOutput? = nil, clip: VideoClip.Format? = nil) async throws -> UIImage {
        guard let item = player.currentItem, hasVideo else { throw ReadingToolError.unsupported }
        let token = generation
        let mirror = mirrored
        let time = player.currentTime()
        if let buffer = output?.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            let frame = try await VideoFrameImage.make(from: buffer, item: item, mirrored: mirror, maximumDimension: clip?.maximumDimension ?? 3840)
            guard token == generation else { throw CancellationError() }
            return frame
        }
        // Never start a second decoder or network read for each recorded frame.
        guard clip == nil else { throw ReadingToolError.unsupported }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 3840, height: 3840)
        let result = try await withTaskCancellationHandler {
            try await generator.image(at: time)
        } onCancel: { generator.cancelAllCGImageGeneration() }
        try Task.checkCancellation()
        guard token == generation else { throw CancellationError() }
        return UIImage(cgImage: result.image, scale: 1, orientation: mirror ? .upMirrored : .up)
    }
    func seek(_ seconds: Double) {
        if let pagePlayer {
            guard !showingPageAd, seconds.isFinite, duration > 0 else { return }
            pagePlayer.command("seek", min(duration, max(0, seconds)))
            return
        }
        if let soulo { soulo.seek(seconds); return }
        seekNative(to: seconds)
    }

    private func seekNative(to seconds: Double, isAdSkip: Bool = false) {
        guard seconds.isFinite, let item = player.currentItem else { return }
        let limit = item.duration.seconds
        guard VideoPlaybackTime.isValid(limit), limit > 0 else { return }
        let target = min(max(0, seconds), limit)
        let request = VideoPlaybackSeek(target: target), token = generation
        videoFrames.resetContinuity()
        if isAdSkip || (wantsPlayback && playing && request.isBufferedRewind(
            from: elapsed, duration: limit, progress: videoCacheProgress)) { delaySeekLoading() }
        else { endSeekLoadingDelay() }
        pendingSeek = request
        latestSeekID = request.id
        let streamingTorrent = retainedDownloadSource?.resourceLease is TorrentPlaybackLease
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                if finished, !streamingTorrent, !isAdSkip, let player = self?.player {
                    await VideoPlaybackSeek.settleSeekStatus(player)
                }
                guard let self, self.generation == token, self.latestSeekID == request.id else { return }
                self.latestSeekID = nil
                if isAdSkip { BrowserStartupTrace.mark("hls_ad_seek_finished", detail: String(finished)) }
                guard finished else {
                    self.pendingSeek = nil
                    self.endSeekLoadingDelay()
                    if isAdSkip {
                        self.resumeAfterFailedAdSeek(item)
                    }
                    return
                }
                guard self.wantsPlayback, self.interruptedGeneration == nil else { return }
                if streamingTorrent {
                    self.play()
                } else if !self.isInBackground {
                    request.resumeIfBuffered(self.player, rate: self.player.rate > 0 ? self.player.rate : self.rate)
                }
            }
        }
        elapsed = target
        if isAdSkip {
            Task { @MainActor [weak self, weak item] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, let item, self.generation == token,
                      self.player.currentItem === item, self.latestSeekID == request.id else { return }
                // Never cancel a seek that the user submitted after this skip.
                self.latestSeekID = nil
                self.pendingSeek = nil
                item.cancelPendingSeeks()
                BrowserStartupTrace.mark("hls_ad_seek_timed_out")
                self.resumeAfterFailedAdSeek(item)
                self.updateTime(self.player.currentTime())
            }
        }
    }
    static func positionKey(_ url: URL) -> String {
        "media.position." + SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func savePosition() {
        guard persistsPosition, let url, elapsed.isFinite else { return }
        guard !url.isFileURL || FileManager.default.fileExists(atPath: url.path) else { return }
        UserDefaults.standard.set(elapsed, forKey: Self.positionKey(url))
        if !UserDefaults.standard.bool(forKey: "is_incognito") { RecentLocalPlaybackStore.shared.record(url: url, title: title) }
    }
    private func finishWebHistoryProgress() {
        webHistoryProgress?.update(elapsed: soulo?.elapsed ?? observedNativeTime, duration: duration,
                                   playing: false, presentation: historyPresentation, force: true)
        webHistoryProgress = nil
    }

    private func updateTime(_ time: CMTime) {
        guard soulo == nil, let item = player.currentItem, item.status == .readyToPlay, time.seconds.isFinite else { return }
        // Reading AVPlayerItem.currentTime synchronously while a remote asset
        // opens can block the main queue. Use AVPlayer's clock callback.
        let actual = VideoPlaybackTime.normalized(time.seconds)
        observedNativeTime = actual
        if let pendingSeek, !pendingSeek.isPending(actual: actual) { self.pendingSeek = nil }
        let position = pendingSeek?.target ?? actual
        if elapsed != position { elapsed = position }
        let length = VideoPlaybackTime.normalized(item.duration.seconds)
        if duration != length { duration = length }
        if pendingSeek == nil {
            webHistoryProgress?.update(elapsed: actual, duration: duration, playing: player.timeControlStatus == .playing,
                                       presentation: historyPresentation)
        }
        let interval = VideoPlaybackTime.wholeSeconds(elapsed) / 5
        if interval != lastSavedSecond {
            lastSavedSecond = interval; savePosition(); updateNowPlaying()
        }
        if latestSeekID == nil, player.timeControlStatus == .playing {
            verifyPendingHLSAd(item: item)
            updateAdForwardBuffer(at: actual, item: item)
        }
        skipHLSAd(at: actual, item: item)
    }

    func configureHLSAdSkipping(_ timeline: HLSAdTimeline, item: AVPlayerItem) {
        clearHLSAdSkipping()
        hlsAdSkipState = HLSAdSkipState(timeline: timeline)
        let times = timeline.ranges.map { NSValue(time: CMTime(seconds: $0.lowerBound, preferredTimescale: 600)) }
        hlsAdBoundaryObserver = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self, weak item] in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item, self.player.timeControlStatus == .playing else { return }
                self.skipHLSAd(at: self.player.currentTime().seconds, item: item)
            }
        }
    }

    private func clearHLSAdSkipping() {
        pendingHLSAdInspection = nil
        hlsAdFingerprintTask?.cancel()
        hlsAdFingerprintTask = nil
        if let hlsAdBoundaryObserver { player.removeTimeObserver(hlsAdBoundaryObserver) }
        hlsAdBoundaryObserver = nil
        hlsAdSkipState = nil
        endSeekLoadingDelay()
    }

    private func verifyPendingHLSAd(item: AVPlayerItem) {
        guard let inspection = pendingHLSAdInspection, !isInBackground,
              VideoPlaybackPreferences.skipsHLSAds(),
              abs(item.duration.seconds - inspection.duration) < 0.75 else { return }
        pendingHLSAdInspection = nil
        hlsAdFingerprintTask = Task { @MainActor [weak self, weak item] in
            let timeline = await inspection.verifyFingerprint()
            guard !Task.isCancelled, let self, let item, self.player.currentItem === item else { return }
            self.hlsAdFingerprintTask = nil
            if let timeline, VideoPlaybackPreferences.skipsHLSAds() {
                self.configureHLSAdSkipping(timeline, item: item)
            }
        }
    }

    private func updateAdForwardBuffer(at time: Double, item: AVPlayerItem) {
        guard let timeline = hlsAdSkipState?.timeline,
              abs(item.duration.seconds - timeline.duration) < 0.75 else { return }
        // Raise the existing VOD buffer target only around a recognised break so
        // the decoder has a better chance of already holding the next programme segment.
        let standard = 30.0
        let target = VideoPlaybackPreferences.skipsHLSAds()
            ? timeline.forwardBufferDuration(at: time, standard: standard) : standard
        if item.preferredForwardBufferDuration != target { item.preferredForwardBufferDuration = target }
    }

    private func delaySeekLoading() {
        seekLoadingDelay?.cancel()
        defersSeekSpinner = true
        seekLoadingDelay = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: VideoPlaybackSeek.spinnerDelay) } catch { return }
            self?.endSeekLoadingDelay()
        }
    }

    private func endSeekLoadingDelay() {
        seekLoadingDelay?.cancel()
        seekLoadingDelay = nil
        if defersSeekSpinner { defersSeekSpinner = false }
    }

    private func skipHLSAd(at time: Double, item: AVPlayerItem) {
        guard hlsAdSkipState != nil, item.status == .readyToPlay, soulo == nil,
              wantsPlayback, !isInBackground, interruptedGeneration == nil, !player.isExternalPlaybackActive,
              player.timeControlStatus == .playing, pendingSeek == nil, latestSeekID == nil,
              time.isFinite, VideoPlaybackPreferences.skipsHLSAds() else { return }
        let target = hlsAdSkipState?.destination(at: time, duration: item.duration.seconds) { target in
            // AVPlayer's forward buffer can end inside a 25-second ad even when
            // it can already seek to the next program segment on demand.
            item.seekableTimeRanges.contains { value in
                let range = value.timeRangeValue
                return range.start.seconds <= target && CMTimeRangeGetEnd(range).seconds > target
            }
        }
        if let target {
            BrowserStartupTrace.mark("hls_ad_seek_requested", detail: "\(time)->\(target)")
            seekNative(to: target, isAdSkip: true)
        }
    }

    private func resumeAfterFailedAdSeek(_ item: AVPlayerItem) {
        guard player.currentItem === item, item.status == .readyToPlay, wantsPlayback,
              interruptedGeneration == nil, !isInBackground, player.timeControlStatus == .paused else { return }
        player.play()
    }
    private var souloNowPlayingClock = VideoNowPlayingClock()
    private func updateNowPlaying() {
        guard url != nil else { return }
        let playbackRate = playing ? (soulo?.player?.rate ?? currentPlaybackRate) : 0
        if soulo != nil, !souloNowPlayingClock.needsUpdate(now: CACurrentMediaTime(), elapsed: elapsed,
            duration: duration, rate: playbackRate, title: title) { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: playbackRate]
    }
    private func updateScreenAwake() {
        guard soulo == nil else { VideoScreenAwakeService.shared.setActive(false, owner: screenAwakeOwner); return }
        let shouldStayAwake = UIApplication.shared.applicationState == .active
            && url != nil && hasVideo && wantsPlayback && !isVideoAudioMode
            && player.currentItem?.status != .failed
            && (pagePlayer == nil ? player.timeControlStatus != .paused : playing)
        VideoScreenAwakeService.shared.setActive(shouldStayAwake, owner: screenAwakeOwner)
    }
    private func installRemoteControls() {
        guard !remoteControlsInstalled else { return }; remoteControlsInstalled = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.play() }; return .success }
        center.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(event.positionTime) }; return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in _ = self?.advanceLocalAudio(by: 1) }; return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in _ = self?.advanceLocalAudio(by: -1) }; return .success
        }
    }

    func adoptPagePlayer(_ source: YouTubePlayerSource, context: WebMediaPlaybackContext,
                         time: Double, initialRate: Float, landscape: Bool, fullscreen: Bool) {
        stop(deactivateAudioSession: false)
        configureIfNeeded()
        setLocalAudioPlaylist([])
        persistsPosition = false
        webMediaContext = context
        title = context.resource.title
        pageURL = context.pageURL
        url = context.resource.url
        hasVideo = true
        videoIsLandscape = landscape
        rate = Self.validRate(initialRate) ? initialRate : 1
        elapsed = VideoPlaybackTime.normalized(time)
        wantsPlayback = true
        playbackStalled = true
        pagePlayer = source
        source.start(time: elapsed, rate: rate, fullscreen: fullscreen)
    }

    func updatePagePlayer(_ source: YouTubePlayerSource, state: [String: Any]) {
        guard pagePlayer === source, let event = state["event"] as? String else { return }
        if event == "ad" {
            showingPageAd = state["active"] as? Bool == true
            return
        }
        if event == "failed" { source.fail(); return }
        // Preserve the movie's clock, orientation and history during mid-rolls.
        guard !showingPageAd else { return }
        if event == "ended" {
            endTemporaryRate()
            if sleepTimer.playbackEnded() || !loop { pause() }
            else { seek(0); play() }
            return
        }
        guard let time = state["time"] as? Double, VideoPlaybackTime.isValid(time),
              let length = state["duration"] as? Double, VideoPlaybackTime.isValid(length),
              let paused = state["paused"] as? Bool else { return }
        if elapsed != time { elapsed = time }
        if duration != length { duration = length }
        if let landscape = state["landscape"] as? Bool, videoIsLandscape != landscape {
            videoIsLandscape = landscape
        }
        let buffering = !paused && state["waiting"] as? Bool == true
        if playbackStalled != buffering { playbackStalled = buffering }
        if interruptedGeneration == nil, event == "playing" || event == "pause" { wantsPlayback = !paused }
        if playing != !paused {
            playing = !paused
            updateScreenAwake()
            updateNowPlaying()
        } else if event == "seeked" || event == "ratechange" { updateNowPlaying() }
    }

    private func releasePagePlayer() {
        guard let source = pagePlayer else { return }
        pagePlayer = nil
        showingPageAd = false
        source.close()
    }

    /// Both decoders publish to one session, so navigation away, the mini player
    /// and lock-screen controls retain the same source and playback clock.
    func adoptSoulo(_ playback: MatroskaPlayback, url: URL, title: String?, source: DownloadPlaybackSource?,
                    pageURL: URL?, systemAvailable: Bool, systemAvailabilityPending: Bool = false) {
        if let videoAudioOwner { endVideoAudioMode(owner: videoAudioOwner) }
        releasePagePlayer()
        finishWebHistoryProgress()
        clearHLSAdSkipping()
        cancelSouloCompatibilityCheck()
        configureIfNeeded()
        if let old = soulo, old !== playback { soulo = nil; old.stop(deactivateAudioSession: false) }
        playbackObservationTask?.cancel(); playbackObservationTask = nil; startupWarning = nil; playbackStalled = false; videoLoading = nil
        videoCacheProgress = .init()
        souloNowPlayingClock = VideoNowPlayingClock()
        soulo = playback; self.url = url
        mirrored = false
        webMediaContext = source?.webMediaContext.flatMap { $0.resource.kind == .video ? $0 : nil }
        persistsPosition = playback.persistsPosition
        webHistoryProgress = persistsPosition ? webMediaContext?.historyProgress() : nil
        self.title = title?.isEmpty == false ? title! : url.lastPathComponent
        self.pageURL = pageURL; retainedDownloadSource = source
        souloSystemAvailable = systemAvailable
        // A file can begin playing before the page finishes its native-decoder
        // check. Keep this local check with the session, so leaving the page
        // cannot freeze the mini-player's capability at its initial false value.
        if systemAvailabilityPending, url.isFileURL, let sourceURL = playback.sourceURL, sourceURL.isFileURL {
            souloSystemAvailabilityPending = true
            let asset = AVURLAsset(url: sourceURL)
            souloCompatibilityTask = Task { @MainActor [weak self, weak playback] in
                do {
                    let extended = try await TorrentFileDecoder.prefersExtended(asset, path: sourceURL.path)
                    try Task.checkCancellation()
                    guard let self, let playback, self.soulo === playback else { return }
                    self.updateSouloSystemAvailability(!extended, for: playback)
                } catch { }
            }
        }
        if !localAudioPlaylist.contains(where: { $0.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }) { setLocalAudioPlaylist([]) }
        updateSouloState(playback)
    }
    func updateSouloSystemAvailability(_ available: Bool, for playback: MatroskaPlayback) {
        guard soulo === playback else { return }
        cancelSouloCompatibilityCheck()
        if souloSystemAvailable != available { souloSystemAvailable = available }
    }
    private func cancelSouloCompatibilityCheck() {
        souloCompatibilityTask?.cancel(); souloCompatibilityTask = nil
        if souloSystemAvailabilityPending { souloSystemAvailabilityPending = false }
    }
    func updateSouloState(_ playback: MatroskaPlayback) {
        guard soulo === playback else { return }
        if elapsed != playback.elapsed { elapsed = playback.elapsed }
        if duration != playback.duration { duration = playback.duration }
        if playing != playback.playing { playing = playback.playing }
        if hasVideo != playback.hasVideo { hasVideo = playback.hasVideo }
        if rate != playback.rate { rate = playback.rate }
        if wantsPlayback != playback.isPlaybackRequested { wantsPlayback = playback.isPlaybackRequested }
        if error != playback.error { error = playback.error }
        if !miniPlayerPresentations.isEmpty { updateAutomaticMiniPlayer() }
        if (playback.player?.decodedFrameCount ?? 0) > 0, let clock = playback.player?.currentTime {
            if webMediaContext?.miniStartupFailure != nil { webMediaContext?.miniStartupFailure = nil }
            webHistoryProgress?.update(elapsed: clock, duration: duration, playing: playback.playing,
                                       presentation: historyPresentation)
        } else if playback.error != nil {
            webMediaContext?.handleMiniStartupFailure()
        }
        updateNowPlaying()
        pauseVideoIfBackgrounded()
    }
    func releaseSoulo(_ playback: MatroskaPlayback) {
        guard soulo === playback else { return }
        if let videoAudioOwner { endVideoAudioMode(owner: videoAudioOwner) }
        finishWebHistoryProgress()
        cancelSouloCompatibilityCheck()
        soulo = nil; url = nil; playing = false; hasVideo = false; elapsed = 0; duration = 0
        retainedDownloadSource = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    func setLocalAudioPlaylist(_ files: [URL]) {
        if localAudioPlaylist != files { localAudioPlaylist = files }
        let enabled = files.count > 1
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = enabled
        MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = enabled
    }
    @discardableResult func advanceLocalAudio(by offset: Int, wrapping: Bool = false) -> Bool {
        guard let index = localAudioIndex, localAudioPlaylist.count > 1 else { return false }
        let (destination, overflow) = index.addingReportingOverflow(offset)
        guard !overflow else { return false }
        if wrapping, destination == localAudioPlaylist.count { return playLocalAudio(at: 0) }
        if wrapping, destination == -1 { return playLocalAudio(at: localAudioPlaylist.count - 1) }
        return playLocalAudio(at: destination)
    }
    @discardableResult func playLocalAudio(at index: Int) -> Bool {
        guard localAudioPlaylist.indices.contains(index), index != localAudioIndex else { return false }
        let next = localAudioPlaylist[index]
        if let soulo {
            let files = localAudioPlaylist
            soulo.open(next, persistPosition: true, startAt: 0, title: next.lastPathComponent)
            setLocalAudioPlaylist(files)
        } else { open(url: next, title: next.lastPathComponent, persistPosition: true, startAt: 0) }
        return true
    }
    func souloEnded(_ playback: MatroskaPlayback) {
        guard soulo === playback else { return }
        if sleepTimer.playbackEnded() { return }
        if loop { playback.seek(0); playback.play() }
        else { _ = advanceLocalAudio(by: 1, wrapping: true) }
    }
    func restoreSystemFromSoulo(pictureInPicture: Bool = false) {
        guard let playback = soulo, let url else { return }
        let time = playback.elapsed, resume = playback.isPlaybackRequested, title = self.title, page = pageURL
        let source = retainedDownloadSource ?? DownloadPlaybackSource(asset: AVURLAsset(url: playback.sourceURL ?? url),
            pageURL: page, webView: nil, persistPosition: playback.persistsPosition)
        let queue = localAudioPlaylist
        open(url: url, title: title, pageURL: page, asset: source.asset, webView: source.webView,
             persistPosition: source.persistsPosition, downloadSource: source, startAt: time, autoplay: resume)
        setLocalAudioPlaylist(queue)
        if pictureInPicture { self.pictureInPicture.requestStart() }
    }
}
