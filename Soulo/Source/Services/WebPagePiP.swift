import AVKit
import Combine
import WebKit

/// Frames are immutable after the producer unlocks the pixel buffer.
struct WebPiPFrame: @unchecked Sendable {
    let sample: CMSampleBuffer
}

actor WebPiPFrames {
    private var pool: CVPixelBufferPool?
    private var size = CGSize.zero
    private var lastBlackSamples: Int?
    private let rotation: Int

    init(rotation: Int = 0) {
        self.rotation = rotation.signum()
    }

    func make(_ image: CGImage, rejectBlack: Bool = false, checkTiles: Bool = false) -> WebPiPFrame? {
        let width = ((rotation == 0 ? image.width : image.height) + 1) & ~1
        let height = ((rotation == 0 ? image.height : image.width) + 1) & ~1
        guard width > 0, height > 0, max(width, height) <= 2048 else { return nil }
        let next = CGSize(width: width, height: height)
        if pool == nil || size != next {
            let attributes: [String: Any] = [
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else { return nil }
            size = next
        }
        var pixel: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey as String: 5] as CFDictionary
        guard let pool, CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &pixel) == kCVReturnSuccess,
              let pixel, CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { return nil }
        let rect = CGRect(origin: .zero, size: next)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else {
            CVPixelBufferUnlockBaseAddress(pixel, [])
            return nil
        }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(rect)
        if rotation == 0 {
            context.draw(image, in: rect)
        } else {
            // Undo the page's CSS quarter turn in the existing pixel buffer,
            // keeping the cropped controls and video in the same coordinates.
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: CGFloat(rotation) * .pi / 2)
            context.draw(image, in: CGRect(x: -rect.midY, y: -rect.midX, width: rect.height, height: rect.width))
        }
        let black = rejectBlack || checkTiles ? Self.blackSamples(pixel) : 0
        CVPixelBufferUnlockBaseAddress(pixel, [])
        if rejectBlack {
            guard black < 1024 else { return nil }
            // A regular page can lose large backing tiles while retaining
            // e.g. a dialog. Compare with the previous accepted frame, never
            // with a fixed brightness threshold for video or game scenes.
            if checkTiles, let lastBlackSamples, black - lastBlackSamples >= 128 { return nil }
        }
        guard let sample = ImmediateVideoFrame.make(pixel) else { return nil }
        if checkTiles { lastBlackSamples = black }
        return WebPiPFrame(sample: sample)
    }

    // A background WebKit backing store can be discarded even while PiP is
    // receiving frames. Do not replace the last valid frame with empty pixels.
    private static func blackSamples(_ pixel: CVPixelBuffer) -> Int {
        guard let bytes = CVPixelBufferGetBaseAddress(pixel)?.assumingMemoryBound(to: UInt8.self) else { return 1024 }
        let width = CVPixelBufferGetWidth(pixel), height = CVPixelBufferGetHeight(pixel)
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        var count = 0
        for y in 0..<32 {
            let row = bytes.advanced(by: (2*y+1) * height / 64 * stride)
            for x in 0..<32 {
                let p = (2*x+1) * width / 64 * 4
                if row[p] | row[p + 1] | row[p + 2] == 0 { count += 1 }
            }
        }
        return count
    }
}

@MainActor
final class WebPagePiP: NSObject, ObservableObject, @preconcurrency AVPictureInPictureControllerDelegate,
    @preconcurrency AVPictureInPictureSampleBufferPlaybackDelegate {
    enum Phase { case idle, selecting, starting, system, floating }

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
        var video: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    }

    @Published private(set) var phase: Phase = .idle
    @Published var notice: String?
    @Published private(set) var videoAvailable = false
    @Published private(set) var preferVideo = false
    private var videoChoice: Bool?
    var restoreSource: (() -> Void)?
    private var frames: [WKFrameInfo] = []
    private var webVideo: WebPagePiPContent?
    private var regionContent: [WebPagePiPContent] = []
    private var sceneObservers: Set<AnyCancellable> = []
    private weak var source: WKWebView?
    private weak var sourceWindow: UIWindow?
    private var url: URL?
    private var observations: [NSKeyValueObservation] = []
    private var stream: Task<Void, Never>?
    private var startup: Task<Void, Never>?
    private var controller: AVPictureInPictureController?
    private var audioOwner: AudioSessionCoordinator.Owner?
    private var paused = false
    private var acknowledged = false
    private var renderEdge: CGFloat = 0
    private var memoryConstrained = false
    private let supportsPiP: () -> Bool
    private(set) var frameCount = 0
    weak var surface: Surface?

    init(supportsPiP: @escaping () -> Bool = { AVPictureInPictureController.isPictureInPictureSupported() }) {
        self.supportsPiP = supportsPiP
    }

    func select(_ web: WKWebView?, frames: [WKFrameInfo] = []) {
        stop()
        guard let web, let window = web.window, let page = web.url, !web.bounds.isEmpty else {
            notice = AppLocalization.string("web_capture_unavailable")
            return
        }
        window.endEditing(true)
        source = web
        self.frames = frames
        videoChoice = nil
        preferVideo = false
        sourceWindow = window
        url = page
        notice = nil
        // A reload can replace the whole document without changing its URL.
        observations = [
            web.observe(\.url, options: [.new]) { [weak self] view, change in
                guard change.newValue != nil else { return }
                Task { @MainActor in
                    guard let self, self.source === view, view.url != self.url else { return }
                    self.stop()
                }
            },
            web.observe(\.isLoading, options: [.new]) { [weak self] view, change in
                guard change.newValue == true else { return }
                Task { @MainActor in
                    guard let self, self.source === view else { return }
                    self.stop()
                }
            }
        ]
        phase = .selecting
    }

    private func matches(_ web: WKWebView) -> Bool {
        web === source && web.window != nil && web.window === sourceWindow && web.url == url
    }

    func chooseVideo(_ video: Bool) {
        videoChoice = video
        preferVideo = video && videoAvailable
    }

    private static func singleVideo(_ targets: [WebPagePiPContent]) -> WebPagePiPContent? {
        guard targets.reduce(0, { $0 + $1.videoCount }) == 1 else { return nil }
        return targets.first(where: { $0.canPresentVideo })
    }

    private static func fullStream(_ targets: [WebPagePiPContent], selectingAll: Bool) -> Bool {
        // The selection controls themselves occupy part of the screen on a
        // phone. A full-page game can extend behind those controls.
        guard targets.count == 1, let target = targets.first, target.frame == nil else { return false }
        return target.fullLiveSelection || (selectingAll && target.fullPageLive)
    }

    @discardableResult
    func inspectSelection(initial: Bool = false, selectingAll: Bool = false) async -> Bool {
        guard phase == .selecting, supportsPiP(), let web = source, let surface else { return false }
        let rect = web.convert(surface.bounds, from: surface).intersection(web.bounds)
        let targets = await WebPagePiPContent.contents(in: web, rect: rect, frames: frames)
        guard !Task.isCancelled, phase == .selecting, matches(web) else { return false }
        videoAvailable = Self.singleVideo(targets) != nil
        preferVideo = videoAvailable && (videoChoice ?? Self.fullStream(targets, selectingAll: selectingAll))
        return initial && videoChoice == nil && targets.count == 1 && targets[0].frame == nil && targets[0].fullPageLive
    }

    func start(selectingAll: Bool = false) {
        guard phase == .selecting else { return }
        guard let web = source, matches(web), let surface, surface.window === web.window else { fail(); return }
        // The SwiftUI viewport may include native browser chrome. Convert the actual
        // selection view, accounting for WebKit's fitted-page and safe-area insets.
        let rect = web.convert(surface.bounds, from: surface).intersection(web.bounds)
        guard rect.width >= 24, rect.height >= 24 else { fail(); return }
        phase = .starting
        frameCount = 0
        let size = web.bounds.size
        stream = Task { [weak self, weak web, weak surface] in
            guard let self, let web, let surface else { self?.stop(); return }
            // Recheck at tap time: scripts can replace an inline video after selection.
            let targets = supportsPiP() ? await WebPagePiPContent.contents(in: web, rect: rect, frames: frames) : []
            guard !Task.isCancelled, phase == .starting else { return }
            guard matches(web), web.bounds.size == size, surface.window === sourceWindow else { stop(); return }
            // A quick tap can precede the last drag's inspection. Use the fresh
            // selection unless the user explicitly chose a mode.
            if videoChoice ?? Self.fullStream(targets, selectingAll: selectingAll),
               let target = Self.singleVideo(targets),
               !MediaSession.shared.pictureInPicture.keepsPlaybackInBackground {
                if await presentVideo(target, in: web) { return }
                guard !Task.isCancelled, phase == .starting, matches(web) else { return }
                if videoChoice == true {
                    stop()
                    notice = ToolText.text("media_pip_unavailable")
                    return
                }
                // Some devices advertise native PiP but reject a MediaStream.
                target.endVideo(in: web)
                webVideo = nil
            }
            regionContent = targets
            startRegion(web, surface: surface, size: size, rect: rect)
        }
    }

    private func presentVideo(_ target: WebPagePiPContent, in web: WKWebView) async -> Bool {
        webVideo = target
        guard await target.requestVideo(in: web) else { return false }
        let deadline = ContinuousClock.now + .seconds(4)
        while !Task.isCancelled, matches(web) {
            // WebKit owns decoding, timing, audio and the controls. No snapshots
            // or page polling are needed while another app is in front.
            if phase == .system && web.window?.windowScene?.activationState != .foregroundActive {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            let state = await target.videoState(in: web)
            guard !Task.isCancelled else { return false }
            if state == "active" {
                if phase == .starting { phase = .system }
                try? await Task.sleep(for: .milliseconds(600))
            } else if phase == .system {
                stop()
                return true
            } else if state != "inline" || ContinuousClock.now >= deadline {
                return false
            } else {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        if !Task.isCancelled { stop() }
        return false
    }

    private func startRegion(_ web: WKWebView, surface: Surface, size: CGSize, rect: CGRect) {
        let media = regionContent.filter { $0.videoCount > 0 || $0.hasCanvas }
        let rotation = media.count == 1 && media[0].videoCount <= 1 ? media[0].gameRotation : 0
        let frames = WebPiPFrames(rotation: rotation)
        let supportsSystemWindow = supportsPiP()
        // Keep the smaller pool until this session ends. Immediately growing
        // it back on the next frame would briefly retain both pools.
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .sink { [weak self] _ in self?.memoryConstrained = true }
            .store(in: &sceneObservers)
        stream = Task { [weak self, weak web, weak surface] in
            var misses = 0
            var backgroundSince: ContinuousClock.Instant?
            let hasVideo = self?.regionContent.contains(where: { $0.videoCount > 0 }) == true
            let hasStream = self?.regionContent.contains(where: \.isLive) == true
            let hasCanvas = self?.regionContent.contains(where: \.hasCanvas) == true
            let checkTiles = !hasVideo && !hasCanvas
            var renderedVideo = false
            while !Task.isCancelled {
                guard let self, let web, let surface, self.matches(web), surface.window === self.sourceWindow,
                      size == web.bounds.size else { self?.stop(); return }
                let state = web.window?.windowScene?.activationState
                let background = state != .foregroundActive
                if backgroundSince != nil && state != .background { misses = 0 }
                if state != .background { backgroundSince = nil }
                else if backgroundSince == nil { backgroundSince = .now }
                if paused || (background && phase != .system) {
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                }
                let layer = surface.video
                if layer.status == .failed { layer.flush() }
                if !layer.isReadyForMoreMediaData {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                let started = ContinuousClock.now
                let reduced = memoryConstrained || !BrowserResourcePolicy.shared.allowsSpeculation
                // The in-app preview is at most 320 points wide.
                let preview = !supportsSystemWindow || phase == .floating
                let renderLimit = Self.renderLimit(for: rect.size, edge: renderEdge, reduced: reduced || preview)
                // On physical devices a snapshot can contain the controls
                // but a black video plane, even before the first app switch.
                let documentMode = background || hasVideo
                if background && !regionContent.isEmpty {
                    // Only the transition needs playback reconciliation. Avoid
                    // a second JS round trip for every later video frame.
                    let transitioning = backgroundSince.map { started - $0 < .seconds(4) } ?? true
                    for target in regionContent {
                        if transitioning { target.controlVideos(.background, in: web) }
                        target.updateAnimations(in: web)
                    }
                }
                var frame: WebPiPFrame?
                let rejectBlack = documentMode && frameCount > 0
                if documentMode, let cg = await Self.documentImage(web, rect: rect, limit: renderLimit) {
                    frame = await frames.make(cg, rejectBlack: rejectBlack, checkTiles: checkTiles)
                    if hasVideo && frame != nil { renderedVideo = true }
                }
                // Do not replace an already working player with a partial
                // WebKit snapshot during a brief loss of the document surface.
                if frame == nil, (!renderedVideo || misses >= 3), !Task.isCancelled, matches(web) {
                    let config = Self.configuration(rect: rect, scale: web.traitCollection.displayScale, limit: renderLimit)
                    let image = try? await WebPageCaptureService.snapshot(web, configuration: config, timeout: .seconds(2))
                    guard !Task.isCancelled else { return }
                    if let cg = image?.cgImage {
                        frame = await frames.make(cg, rejectBlack: rejectBlack, checkTiles: checkTiles)
                    }
                }
                guard !Task.isCancelled else { return }
                guard matches(web), web.bounds.size == size else { stop(); return }
                if let frame, !paused {
                    misses = 0
                    layer.enqueue(frame.sample)
                    frameCount += 1
                    if frameCount == 1 { startSystem(layer) }
                } else if !paused {
                    misses += 1
                    if misses >= 3 && !background && phase != .system { fail(); return }
                }
                let interval: Duration
                if misses > 0 { interval = .milliseconds(misses >= 3 ? 1500 : 500) }
                else if documentMode {
                    if reduced || regionContent.isEmpty { interval = .milliseconds(333) }
                    else { interval = .milliseconds(hasStream || hasCanvas ? 125 : 167) }
                } else { interval = .milliseconds(reduced ? 250 : 83) }
                let remaining = interval - (ContinuousClock.now - started)
                if remaining > .zero { try? await Task.sleep(for: remaining) }
            }
        }
    }

    // Keep detail when AVKit first presents a small window. Use a few stable
    // sizes to avoid rebuilding the pixel buffer pool on every pinch update.
    static func renderLimit(for size: CGSize, edge: CGFloat, reduced: Bool) -> CGFloat {
        if reduced { return 960 }
        let target: CGFloat = edge > 1000 ? 1920 : edge > 720 || edge == 0 ? 1600 : 1280
        let aspect = max(size.width, size.height) / max(1, min(size.width, size.height))
        return min(target, (1_600_000 * aspect).squareRoot().rounded(.down))
    }

    // WebKit treats the PDF rect as the viewport for fixed-position layers.
    // Keep the visible viewport in memory, then rasterize only the selection
    // so a fixed player, header or game HUD cannot move into the crop.
    static func documentImage(_ web: WKWebView, rect: CGRect, limit: CGFloat) async -> CGImage? {
        let scroll = web.scrollView
        let viewport = web.bounds
        guard !rect.isEmpty, viewport.contains(rect) else { return nil }
        let config = WKPDFConfiguration()
        config.rect = viewport.offsetBy(dx: scroll.contentOffset.x, dy: scroll.contentOffset.y)
        let data: Data? = await withCheckedContinuation { continuation in
            var completed = false
            let deadline = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !completed else { return }
                completed = true
                continuation.resume(returning: nil)
            }
            web.createPDF(configuration: config) { result in
                guard !completed else { return }
                completed = true
                deadline.cancel()
                continuation.resume(returning: try? result.get())
            }
        }
        guard let bytes = data,
              !Task.isCancelled, bytes.count < 8 * 1024 * 1024 else { return nil }
        return await Task.detached(priority: .utility) { () -> CGImage? in
            guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
                  let page = document.page(at: 1) else { return nil }
            let box = page.getBoxRect(.mediaBox)
            guard box.width > 0, box.height > 0 else { return nil }
            // PDF coordinates start at the bottom left, UIKit at the top left.
            let sx = box.width / viewport.width, sy = box.height / viewport.height
            let crop = CGRect(x: box.minX + (rect.minX - viewport.minX) * sx,
                              y: box.minY + (viewport.maxY - rect.maxY) * sy,
                              width: rect.width * sx, height: rect.height * sy)
            let scale = min(3, limit / max(rect.width, rect.height))
            guard scale.isFinite, scale > 0 else { return nil }
            let width = Int((rect.width * scale).rounded()), height = Int((rect.height * scale).rounded())
            guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.scaleBy(x: CGFloat(width) / crop.width, y: CGFloat(height) / crop.height)
            context.translateBy(x: -crop.minX, y: -crop.minY)
            context.clip(to: crop)
            context.drawPDFPage(page)
            return context.makeImage()
        }.value
    }

    static func configuration(rect: CGRect, scale: CGFloat, limit: CGFloat) -> WKSnapshotConfiguration {
        let config = WKSnapshotConfiguration()
        config.rect = rect
        config.afterScreenUpdates = false
        let longest = max(rect.width, rect.height)
        let ratio = min(1, limit / max(1, longest * scale))
        config.snapshotWidth = NSNumber(value: Double(rect.width * ratio))
        return config
    }

    private func startSystem(_ layer: AVSampleBufferDisplayLayer) {
        guard supportsPiP(), !MediaSession.shared.pictureInPicture.keepsPlaybackInBackground else {
            phase = .floating
            return
        }
        let owner = AudioSessionCoordinator.Owner.webPiP(UUID())
        audioOwner = owner
        startup = Task { [weak self] in
            do { try await AudioSessionCoordinator.shared.activate(owner) }
            catch {
                if !Task.isCancelled { self?.fallback() }
                return
            }
            guard !Task.isCancelled, let self, phase == .starting else { return }
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
            let pip = AVPictureInPictureController(contentSource: source)
            pip.requiresLinearPlayback = true
            pip.canStartPictureInPictureAutomaticallyFromInline = false
            pip.delegate = self
            controller = pip
            // On a cold start AVKit can briefly ignore a request even when
            // isPictureInPicturePossible is true. Retry only before willStart.
            let deadline = ContinuousClock.now + .seconds(6)
            var nextAttempt = ContinuousClock.now
            while phase == .starting, ContinuousClock.now < deadline {
                guard !Task.isCancelled, controller === pip else { return }
                if !acknowledged, !pip.isPictureInPictureActive, pip.isPictureInPicturePossible,
                   ContinuousClock.now >= nextAttempt {
                    nextAttempt = ContinuousClock.now + .milliseconds(900)
                    pip.startPictureInPicture()
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            if !Task.isCancelled, phase == .starting { fallback() }
        }
    }

    private func fallback() {
        releaseSystem()
        if phase == .starting { phase = .floating }
    }

    private func releaseSystem() {
        startup?.cancel()
        startup = nil
        controller?.delegate = nil
        controller?.stopPictureInPicture()
        controller = nil
        if let audioOwner { AudioSessionCoordinator.shared.deactivate(audioOwner) }
        audioOwner = nil
        acknowledged = false
        paused = false
        renderEdge = 0
    }

    private func fail() {
        stop()
        notice = AppLocalization.string("web_capture_failed")
    }

    func stop() {
        guard phase != .idle else { return }
        stream?.cancel()
        stream = nil
        observations.removeAll()
        if let source {
            webVideo?.endVideo(in: source)
            for target in regionContent {
                target.controlVideos(.stop, in: source)
                target.updateAnimations(in: source, stop: true)
            }
        }
        sceneObservers.removeAll()
        memoryConstrained = false
        regionContent.removeAll()
        webVideo = nil
        restoreSource = nil
        videoAvailable = false
        frames.removeAll()
        releaseSystem()
        surface?.video.flushAndRemoveImage()
        source = nil
        sourceWindow = nil
        url = nil
        phase = .idle
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pip: AVPictureInPictureController) {
        if pip === controller { acknowledged = true }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pip: AVPictureInPictureController) {
        guard pip === controller, phase == .starting else { pip.stopPictureInPicture(); return }
        startup?.cancel()
        startup = nil
        phase = .system
        guard let source else { return }
        if let scene = source.window?.windowScene, regionContent.contains(where: { $0.videoCount > 0 }) {
            for target in regionContent { target.controlVideos(.attach, in: source) }
            for name in [UIScene.willDeactivateNotification, UIScene.didActivateNotification] {
                NotificationCenter.default.publisher(for: name, object: scene)
                    .sink { [weak self, weak source] event in
                        guard let self, let source else { return }
                        let leaving = event.name == UIScene.willDeactivateNotification
                        for target in regionContent {
                            target.controlVideos(leaving ? .leaving : .foreground, in: source)
                        }
                    }.store(in: &sceneObservers)
            }
        }
        for target in regionContent {
            Task { [weak self] in
                guard self?.controller === pip else { return }
                let installed = await target.followAnimations(in: source)
                if installed, self?.controller !== pip { target.updateAnimations(in: source, stop: true) }
            }
        }
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        if pip === controller { fallback() }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pip: AVPictureInPictureController) {
        if pip === controller { stop() }
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        guard pip === controller, source?.window != nil else { completion(false); return }
        restoreSource?()
        completion(true)
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController, setPlaying playing: Bool) {
        guard pip === controller else { return }
        paused = !playing
        if let source {
            for target in regionContent { target.controlVideos(playing ? .resume : .pause, in: source) }
        }
        pip.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pip: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pip: AVPictureInPictureController) -> Bool { paused }

    func pictureInPictureController(_ pip: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {
        guard pip === controller, size.width > 0, size.height > 0 else { return }
        renderEdge = CGFloat(max(size.width, size.height))
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController, skipByInterval interval: CMTime,
                                    completion: @escaping () -> Void) { completion() }
}
