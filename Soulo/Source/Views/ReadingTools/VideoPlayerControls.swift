import SwiftUI
import AVFoundation
import MediaPlayer

enum VideoPlayerSymbols {
    static let mini = "pip"
}

struct VideoGestureFeedback {
    enum Kind: Equatable { case rate, brightness, volume, seek }
    let kind: Kind
    let value: Double
    var delta: Double? = nil
    var symbol: String {
        switch kind { case .rate: "speedometer"; case .brightness: "sun.max.fill"; case .volume: "speaker.wave.2.fill"; case .seek: (delta ?? 0) < 0 ? "gobackward" : "goforward" }
    }
    var text: String {
        if kind == .seek {
            let seconds = VideoPlaybackTime.wholeSeconds(value)
            let change = VideoPlaybackTime.wholeSeconds(abs(delta ?? 0))
            return String(format: "%d:%02d  %@%d:%02d", seconds / 60, seconds % 60, (delta ?? 0) < 0 ? "−" : "+", change / 60, change % 60)
        }
        if kind == .rate { return String(format: "%g×", value) }
        let level = value.isFinite ? min(1, max(0, value)) : 0
        return "\(Int((level * 100).rounded()))%"
    }
}

struct VideoPlaybackSpeedToast: View {
    @Environment(\.videoFullscreenInsets) private var insets
    @Environment(\.videoSpeedHintSpacing) private var topSpacing
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let rate: Double

    var body: some View {
        let speed = String(format: "%g×", rate)
        HStack(spacing: 4) {
            Image(systemName: "forward.fill").imageScale(.small)
            Text(speed).monospacedDigit()
        }
        .font(.system(.footnote, design: .rounded).weight(.medium))
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.black.opacity(reduceTransparency ? 1 : 0.58), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ToolText.text("web_media_speed") + " " + speed)
        .padding(.top, insets.top + topSpacing)
        .allowsHitTesting(false)
    }
}

/// Keep adjustment feedback clear of the central transport controls.
struct VideoGestureFeedbackView: View {
    @Environment(\.videoFullscreenInsets) private var insets
    let feedback: VideoGestureFeedback
    let identifier: String
    var isVideo = true

    var body: some View {
        if feedback.kind == .rate {
            VideoPlaybackSpeedToast(rate: feedback.value)
                .accessibilityIdentifier(identifier)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
        } else {
            GeometryReader { geometry in
                let adjustment = isVideo && feedback.kind != .seek
                let fraction: CGFloat = adjustment ? 0.19 : 0.25
                Label(feedback.text, systemImage: feedback.symbol)
                    .font(.system(size: 16, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(height: adjustment ? 20 : nil)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.black.opacity(0.72), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(feedback.text)
                    .accessibilityIdentifier(identifier)
                    .position(x: geometry.size.width / 2, y: max(insets.top + 32, geometry.size.height * fraction))
            }
            .allowsHitTesting(false)
        }
    }
}

/// Shared horizontal seek and vertical adjustment routing for both decoders. Player state owns brightness
/// restoration; moving an output surface between inline/fullscreen keeps it intact.
final class VideoVerticalGestureHandler: NSObject, UIGestureRecognizerDelegate {
    private weak var view: UIView?
    private let canHold: () -> Bool
    private let volumeControl = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 120, height: 40))
    private let enabled: () -> Bool
    private let brightness: (CGFloat, UIScreen) -> Void
    private let feedback: (VideoGestureFeedback.Kind, Double) -> Void
    private let ended: () -> Void
    private let position: () -> (elapsed: Double, duration: Double)
    private let previewSeek: (Double, Double) -> Void
    private let seek: (Double) -> Void
    private var seeking = false
    private var startTime = 0.0
    private var seekDuration = 0.0
    private var adjustingBrightness = false
    private var startingValue: CGFloat = 0
    private var volumeSlider: UISlider? { volumeControl.subviews.compactMap { $0 as? UISlider }.first }

    init(in view: UIView, after hold: UILongPressGestureRecognizer, canHold: @escaping () -> Bool,
         enabled: @escaping () -> Bool, brightness: @escaping (CGFloat, UIScreen) -> Void,
         feedback: @escaping (VideoGestureFeedback.Kind, Double) -> Void,
         position: @escaping () -> (elapsed: Double, duration: Double), previewSeek: @escaping (Double, Double) -> Void,
         seek: @escaping (Double) -> Void, ended: @escaping () -> Void) {
        self.view = view; self.canHold = canHold; self.enabled = enabled
        self.brightness = brightness; self.feedback = feedback; self.ended = ended
        self.position = position; self.previewSeek = previewSeek; self.seek = seek
        super.init()
        volumeControl.showsRouteButton = false
        volumeControl.isUserInteractionEnabled = false
        volumeControl.accessibilityElementsHidden = true
        view.addSubview(volumeControl)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(adjusted(_:)))
        pan.maximumNumberOfTouches = 1; pan.delegate = self
        // Allow small finger movement while the hold is deciding. Once a
        // hold wins, the same touch cannot also seek or change volume.
        hold.allowableMovement = 20
        hold.delegate = self
        pan.require(toFail: hold)
        view.addGestureRecognizer(pan)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(gestureRecognizer is UILongPressGestureRecognizer) || canHold()
    }
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UILongPressGestureRecognizer { return canHold() }
        guard enabled(), let view, view.bounds.width >= 100, view.bounds.height >= 80,
              let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: view)
        if abs(velocity.x) > abs(velocity.y) * 1.2 {
            let state = position()
            return VideoSeekGesture.target(start: state.elapsed, duration: state.duration, translation: 0, width: view.bounds.width) != nil
        }
        return abs(velocity.y) > abs(velocity.x) * 1.2
    }
    @objc private func adjusted(_ gesture: UIPanGestureRecognizer) {
        guard let view, let screen = view.window?.windowScene?.screen else { return }
        switch gesture.state {
        case .began:
            let velocity = gesture.velocity(in: view)
            seeking = abs(velocity.x) > abs(velocity.y)
            if seeking {
                let state = position(); startTime = state.elapsed; seekDuration = state.duration
                previewSeek(startTime, startTime)
                return
            }
            volumeControl.layoutIfNeeded()
            adjustingBrightness = gesture.location(in: view).x < view.bounds.midX
            startingValue = adjustingBrightness ? screen.brightness : CGFloat(volumeSlider?.value ?? AVAudioSession.sharedInstance().outputVolume)
            feedback(adjustingBrightness ? .brightness : .volume, Double(startingValue))
        case .changed:
            if seeking {
                if let target = VideoSeekGesture.target(start: startTime, duration: seekDuration,
                    translation: gesture.translation(in: view).x, width: view.bounds.width) { previewSeek(target, startTime) }
                return
            }
            let value = min(1, max(0, startingValue - gesture.translation(in: view).y / max(150, view.bounds.height * 0.7)))
            if adjustingBrightness { brightness(value, screen) }
            else {
                volumeSlider?.setValue(Float(value), animated: false)
                volumeSlider?.sendActions(for: .valueChanged)
                feedback(.volume, Double(value))
            }
        case .ended, .cancelled, .failed:
            if seeking {
                if gesture.state == .ended, let target = VideoSeekGesture.target(start: startTime, duration: seekDuration,
                    translation: gesture.translation(in: view).x, width: view.bounds.width) { seek(target) }
                seeking = false
            } else if !adjustingBrightness { volumeSlider?.sendActions(for: .touchUpInside) }
            ended()
        default: break
        }
    }
}

extension View {
    func videoMenuPopover<Panel: View>(isPresented: Binding<Bool>, arrowEdge: Edge = .top,
                                      @ViewBuilder content: @escaping () -> Panel) -> some View {
        compatiblePopover(isPresented: isPresented, arrowEdge: arrowEdge,
                          tracksSourceView: true, backgroundColor: UIColor(white: 0.12, alpha: 1)) {
            content().environment(\.colorScheme, .dark).foregroundStyle(.white)
        }
    }
}

struct FullscreenVideoMenuLabel: View {
    let title: String
    let symbol: String
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 20

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .resizable()
                .symbolRenderingMode(.monochrome)
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
                .frame(width: iconSize + 4)
                .accessibilityHidden(true)
            Text(title)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Size the popover to its rows, then let the scrollable variant take over
/// when the proposed height is shorter than the rows.
private struct FullscreenVideoMenuLayout: Layout {
    let maximumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let menu = subviews.first else { return .zero }
        let ideal = menu.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, maximumHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

private struct VideoFullscreenInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}
extension EnvironmentValues {
    var videoFullscreenInsets: EdgeInsets {
        get { self[VideoFullscreenInsetsKey.self] }
        set { self[VideoFullscreenInsetsKey.self] = newValue }
    }
}

/// A fullscreen session survives decoder changes. Switching modes updates the
/// content of this controller, preserving its window, geometry and orientation.
enum VideoFullscreenDismissal { case closePlayback, exitFullscreen, audioMode }
private struct VideoFullscreenRotationKey: EnvironmentKey {
    static let defaultValue: ((Bool, @escaping (Error) -> Void) -> Void)? = nil
}
private struct VideoOrientationLockControl {
    let isLocked: Bool
    let toggle: () -> Void
}
private struct VideoOrientationLockKey: EnvironmentKey {
    static let defaultValue: VideoOrientationLockControl? = nil
}
private extension EnvironmentValues {
    @Entry var videoSpeedHintSpacing: CGFloat = 6

    var videoFullscreenRotation: ((Bool, @escaping (Error) -> Void) -> Void)? {
        get { self[VideoFullscreenRotationKey.self] }
        set { self[VideoFullscreenRotationKey.self] = newValue }
    }
    var videoOrientationLock: VideoOrientationLockControl? {
        get { self[VideoOrientationLockKey.self] }
        set { self[VideoOrientationLockKey.self] = newValue }
    }
}

@MainActor final class SharedVideoFullscreenHost {
    private final class SourceCover: UIView {
        private let snapshot: UIView
        private let sourceSize: CGSize
        private let sourceOrientation: UIInterfaceOrientation
        var targetOrientation: UIInterfaceOrientation?

        init?(source: UIView, orientation: UIInterfaceOrientation) {
            guard source.bounds.width > 0, source.bounds.height > 0,
                  let snapshot = source.snapshotView(afterScreenUpdates: false)
                    ?? source.snapshotView(afterScreenUpdates: true) else { return nil }
            self.snapshot = snapshot
            sourceSize = source.bounds.size
            sourceOrientation = orientation
            super.init(frame: source.bounds)
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            accessibilityIdentifier = "media.fullscreen.source-cover"
            clipsToBounds = true
            backgroundColor = .black
            addSubview(snapshot)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            let orientation = window?.windowScene?.interfaceOrientation ?? .unknown
            let sourceIsLandscape = sourceSize.width > sourceSize.height
            let rotates = UIDevice.current.userInterfaceIdiom == .phone
                && sourceIsLandscape != (bounds.width > bounds.height)
            let available = rotates ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
            let scale = min(available.width / sourceSize.width, available.height / sourceSize.height)
            // A replicant view preserves its captured pixels. Resize via its
            // transform so the bounds do not clip the captured content.
            snapshot.bounds = CGRect(origin: .zero, size: sourceSize)
            snapshot.center = CGPoint(x: bounds.midX, y: bounds.midY)
            let scaled = CGAffineTransform(scaleX: scale, y: scale)
            if rotates {
                // Keep the captured screen upright as UIKit changes the window axes.
                // Filling the new bounds directly magnifies a strip of the source page.
                let landscape = sourceIsLandscape ? sourceOrientation
                    : orientation.isLandscape ? orientation : targetOrientation
                let quarterTurn: CGFloat = landscape == .landscapeLeft ? -.pi / 2 : .pi / 2
                snapshot.transform = scaled.rotated(by: sourceIsLandscape ? quarterTurn : -quarterTurn)
            } else {
                snapshot.transform = scaled
            }
        }
    }

    private struct EntryCover: UIViewRepresentable {
        let cover: SourceCover
        func makeUIView(context: Context) -> UIView {
            let container = UIView()
            cover.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(cover)
            NSLayoutConstraint.activate([
                cover.topAnchor.constraint(equalTo: container.topAnchor),
                cover.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                cover.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                cover.trailingAnchor.constraint(equalTo: container.trailingAnchor)
            ])
            return container
        }
        func updateUIView(_ view: UIView, context: Context) {}
    }

    private struct FirstFrameCover: ViewModifier {
        let cover: AnyView?
        let isReady: (() -> Bool)?
        @State private var revealed = false

        func body(content: Content) -> some View {
            let waiting = isReady != nil && !revealed
            content
                .opacity(waiting && cover == nil ? 0.001 : 1)
                .accessibilityHidden(waiting)
                .overlay {
                    if waiting {
                        cover?.ignoresSafeArea().accessibilityHidden(true).allowsHitTesting(false)
                    }
                }
                .task {
                    guard let isReady, !revealed else { return }
                    // A snapshot hides the drawable handoff. If decoding takes
                    // longer, let the actual player report progress immediately.
                    for _ in 0..<6 {
                        if isReady() {
                            // Give the newly attached video layer a display cycle.
                            do { try await Task.sleep(for: .milliseconds(17)) } catch { return }
                            break
                        }
                        do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    }
                    revealed = true
                }
        }
    }

    final class Screen: UIHostingController<AnyView> {
        private var playerContent = AnyView(EmptyView())
        private var playerInsets = EdgeInsets()
        private(set) var canvasLandscape: Bool?
        private var pendingEntryOrientation: UIInterfaceOrientation?
        var entryLandscapeDirection: UIInterfaceOrientation? {
            pendingEntryOrientation?.isLandscape == true ? pendingEntryOrientation : nil
        }
        var waitingForVideoDimensions = false { didSet { if oldValue != waitingForVideoDimensions { rebuildCanvas() } } }
        fileprivate var entryCover: AnyView?
        fileprivate var isFirstFrameReady: (() -> Bool)?
        private var reversedLandscape = false
        var closed: (() -> Void)?
        var rotate: ((Bool, @escaping (Error) -> Void) -> Void)?
        var toggleOrientationLock: (() -> Void)?
        var directionLocked = false { didSet { if oldValue != directionLocked { rebuildCanvas() } } }
        var openingOrientation: UIInterfaceOrientation = .portrait
        var allowedOrientations: UIInterfaceOrientationMask = .allButUpsideDown
        override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { openingOrientation }
        override var supportedInterfaceOrientations: UIInterfaceOrientationMask { allowedOrientations }
        override var prefersStatusBarHidden: Bool { true }
        func setContent(_ content: AnyView, initialInsets: UIEdgeInsets? = nil,
                        initialCanvasLandscape: Bool? = nil,
                        entryOrientation: UIInterfaceOrientation? = nil) {
            playerContent = content
            if let initialInsets { playerInsets = Self.insets(initialInsets) }
            if let initialCanvasLandscape { canvasLandscape = initialCanvasLandscape }
            if let entryOrientation { pendingEntryOrientation = entryOrientation }
            rebuildCanvas()
        }
        func setCanvasLandscape(_ value: Bool?, entryOrientation: UIInterfaceOrientation? = nil) {
            pendingEntryOrientation = entryOrientation
            canvasLandscape = value
            rebuildCanvas()
        }
        func setReversedLandscape(_ value: Bool) {
            guard reversedLandscape != value else { return }
            reversedLandscape = value
            rebuildCanvas()
        }
        func useCanvasIfGeometryIsUnavailable() {
            guard let pendingEntryOrientation else { return }
            setCanvasLandscape(pendingEntryOrientation.isLandscape)
        }
        private func rebuildCanvas() {
            let content = playerContent
            if pendingEntryOrientation != nil || waitingForVideoDimensions {
                rootView = AnyView((entryCover ?? AnyView(Color.clear))
                    .ignoresSafeArea().accessibilityHidden(true).allowsHitTesting(false))
                return
            }
            let frameReady: (() -> Bool)? = isFirstFrameReady == nil ? nil : { [weak self] in
                self?.isFirstFrameReady?() ?? true
            }
            rootView = AnyView(VideoFullscreenCanvas(landscape: canvasLandscape,
                                                     entryLandscapeDirection: canvasLandscape == true ? openingOrientation : nil,
                                                     reversedLandscape: reversedLandscape, insets: playerInsets) { _ in
                content
            }
                .modifier(FirstFrameCover(cover: entryCover, isReady: frameReady))
                .environment(\.videoOrientationLock, toggleOrientationLock.map { .init(isLocked: directionLocked, toggle: $0) })
                .environment(\.videoFullscreenRotation, rotate).preferredColorScheme(.dark))
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard let target = pendingEntryOrientation,
                  let interfaceOrientation = view.window?.windowScene?.interfaceOrientation,
                  interfaceOrientation != .unknown, interfaceOrientation.isLandscape == target.isLandscape,
                  (view.bounds.width > view.bounds.height) == target.isLandscape else { return }
            pendingEntryOrientation = nil
            rebuildCanvas()
        }
        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            guard view.window != nil else { return }
            let next = Self.insets(view.safeAreaInsets)
            guard next != playerInsets else { return }
            playerInsets = next; rebuildCanvas()
        }
        private static func insets(_ value: UIEdgeInsets) -> EdgeInsets {
            EdgeInsets(top: value.top, leading: value.left, bottom: value.bottom, trailing: value.right)
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if isBeingDismissed || presentingViewController == nil { closed?() }
        }
    }
    private static var sessions: [ObjectIdentifier: SharedVideoFullscreenHost] = [:]
    private let key: ObjectIdentifier
    private(set) var owner: UUID
    private(set) var screen: Screen?
    private var onClose: ((VideoFullscreenDismissal) -> Void)?
    private var handoffTask: Task<Void, Never>?
    private var handingOff = false
    private var rotationTask: Task<Void, Never>?
    private var rotationID = UUID()
    private var dismissalOrientation: UIInterfaceOrientationMask?
    private var awaitsVideoOrientation = false
    private var videoOrientationTimeout: Task<Void, Never>?
    private var detectedVideoLandscape: Bool?
    private var dismissalCompletion: (() -> Void)?
    private var sceneActivation: NSObjectProtocol?
    private weak var sourceWindow: UIWindow?
    private var exitCover: SourceCover?
    private weak var accessibilitySource: UIView?
    private var sourceAccessibilityWasHidden = false
    private let orientation = WebVideoFullscreenOrientation(followsDeviceMotion: true)
    private init(scene: UIWindowScene, owner: UUID) { key = ObjectIdentifier(scene); self.owner = owner }
    static func current(in window: UIWindow) -> SharedVideoFullscreenHost? {
        window.windowScene.flatMap { sessions[ObjectIdentifier($0)] }
    }
    static var isPresenting: Bool { sessions.values.contains { $0.screen?.isBeingDismissed == false } }
    static func supportedOrientationMask(in window: UIWindow) -> UIInterfaceOrientationMask? {
        guard let host = current(in: window), host.sourceWindow === window, let screen = host.screen else { return nil }
        return host.dismissalOrientation ?? (screen.isBeingDismissed ? nil : screen.allowedOrientations)
    }
    static func window(for source: UIViewController) -> UIWindow? {
        var controller: UIViewController? = source
        while let current = controller {
            if let window = current.viewIfLoaded?.window ?? current.presentedViewController?.viewIfLoaded?.window { return window }
            controller = current.parent
        }
        return nil
    }
    static func present(owner: UUID, in window: UIWindow, content: AnyView, identifier: String,
                        landscape: Bool?, handoffLoadingOrientation: (() -> Void)? = nil,
                        isFirstFrameReady: (() -> Bool)? = nil,
                        onClose: @escaping (VideoFullscreenDismissal) -> Void) -> SharedVideoFullscreenHost? {
        guard let scene = window.windowScene else { return nil }
        // A scene can replace its source window while the old controller
        // disappears. Never hand the new decoder to an invisible screen.
        if let previous = current(in: window), previous.sourceWindow !== window,
           previous.sourceWindow?.isHidden != false {
            previous.finished(reason: .exitFullscreen)
        }
        if let current = current(in: window), let screen = current.screen {
            guard current.sourceWindow === window, current.dismissalOrientation == nil, !screen.isBeingDismissed else { return nil }
            current.handoffTask?.cancel(); current.handoffTask = nil; current.handingOff = false
            if current.owner != owner { current.detectedVideoLandscape = nil }
            current.owner = owner; current.onClose = onClose
            screen.isFirstFrameReady = isFirstFrameReady
            screen.view.accessibilityIdentifier = identifier; screen.setContent(content)
            current.resolveVideoOrientation(owner: owner, landscape: landscape)
            return current
        }
        guard let source = VideoOrientation.topController(in: window),
              !source.isBeingPresented, !source.isBeingDismissed, source.transitionCoordinator == nil else { return nil }
        let current = SharedVideoFullscreenHost(scene: scene, owner: owner)
        current.sourceWindow = window
        let screen = Screen(rootView: content)
        screen.isFirstFrameReady = isFirstFrameReady
        let cover = SourceCover(source: window, orientation: scene.interfaceOrientation)
        if let cover {
            screen.entryCover = AnyView(EntryCover(cover: cover))
        }
        // UIKit menus and popovers must share the fullscreen canvas appearance.
        screen.overrideUserInterfaceStyle = .dark
        screen.rotate = { [weak current] landscape, failure in
            guard let current else { failure(CocoaError(.featureUnsupported)); return }
            current.setLandscape(landscape, onError: failure)
        }
        screen.toggleOrientationLock = { [weak current] in current?.toggleOrientationLock() }
        current.orientation.setReversedLandscape = { [weak screen] in screen?.setReversedLandscape($0) }
        screen.modalPresentationCapturesStatusBarAppearance = true
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let startsLandscape = VideoOrientation.fullscreenLandscape(video: landscape, scene: scene)
        current.awaitsVideoOrientation = isPhone && landscape == nil
        screen.waitingForVideoDimensions = current.awaitsVideoOrientation
        let requestsPortrait = isPhone && !startsLandscape
        screen.openingOrientation = isPhone ? (startsLandscape ? VideoOrientation.landscapePresentation(in: scene) : .portrait)
            : scene.interfaceOrientation
        cover?.targetOrientation = screen.openingOrientation
        // Let UIKit settle the landscape window before revealing the video.
        // A provisional rotated canvas would animate again with the scene.
        let entryOrientation = isPhone && screen.openingOrientation.isLandscape != scene.interfaceOrientation.isLandscape
            ? screen.openingOrientation : nil
        screen.setContent(content, initialInsets: window.safeAreaInsets, initialCanvasLandscape: requestsPortrait ? false : nil,
                          entryOrientation: entryOrientation)
        screen.allowedOrientations = startsLandscape ? .landscape : (requestsPortrait ? .portrait : .allButUpsideDown)
        // Keep the source mounted so the destination decoder can start while
        // this same fullscreen controller remains visible during a handoff.
        screen.modalPresentationStyle = .overFullScreen; screen.view.backgroundColor = .clear
        screen.view.accessibilityIdentifier = identifier; screen.view.accessibilityViewIsModal = true
        screen.closed = { [weak current] in current?.finished(reason: .exitFullscreen) }
        current.screen = screen; current.onClose = onClose; sessions[current.key] = current
        WebMediaSession.setFullscreenPlayback(true, owner: current)
        current.sceneActivation = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak current, weak scene] _ in
                Task { @MainActor in
                    if let scene { current?.restoreLockedDirection(in: scene) }
                }
            }
        // Keep the browser's original orientation if the loading cover has already rotated.
        handoffLoadingOrientation?()
        current.orientation.prepare(token: "shared-video", scene: scene, prefersLandscape: startsLandscape, sourceView: source.view)
        // Preparing can finish a previous exit on this same window. Capture
        // the underlying accessibility state only after that handoff.
        current.accessibilitySource = source.view
        current.sourceAccessibilityWasHidden = source.view.accessibilityElementsHidden
        source.view.accessibilityElementsHidden = true
        source.present(screen, animated: false) {
            guard current.screen === screen, current.dismissalOrientation == nil else { return }
            current.orientation.begin(token: "shared-video", controller: screen, requestPortrait: requestsPortrait,
                                      initialLandscapeDirection: screen.entryLandscapeDirection) { [weak screen] _ in
                screen?.useCanvasIfGeometryIsUnavailable()
            }
            current.resolveVideoOrientation(owner: current.owner, landscape: current.detectedVideoLandscape)
            if current.awaitsVideoOrientation {
                current.videoOrientationTimeout = Task { @MainActor [weak current, weak screen] in
                    do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                    guard let current, let screen, current.screen === screen, current.awaitsVideoOrientation else { return }
                    // Reveal the controls while slow streams are buffering. The
                    // first decoded size can still choose the initial direction.
                    current.videoOrientationTimeout = nil
                    screen.waitingForVideoDimensions = false
                }
            }
        }
        // UIKit may decline a presentation during an orientation transition.
        // Release the unpresented host and let the existing presenter retry.
        if screen.presentingViewController == nil && source.presentedViewController !== screen {
            current.onClose = nil
            current.finished(reason: .exitFullscreen)
            return nil
        }
        return current
    }
    func update(owner: UUID, content: AnyView) {
        guard self.owner == owner else { return }
        handoffTask?.cancel(); handoffTask = nil; handingOff = false
        screen?.setContent(content)
    }
    func resolveVideoOrientation(owner: UUID, landscape: Bool?) {
        guard self.owner == owner, dismissalOrientation == nil, awaitsVideoOrientation,
              let screen, let landscape else { return }
        detectedVideoLandscape = landscape
        guard screen.viewIfLoaded?.window != nil, !screen.isBeingPresented else { return }
        awaitsVideoOrientation = false
        videoOrientationTimeout?.cancel(); videoOrientationTimeout = nil
        if landscape != screen.openingOrientation.isLandscape { setLandscape(landscape, resolvingVideo: true) }
        screen.waitingForVideoDimensions = false
    }
    private func toggleOrientationLock() {
        guard dismissalOrientation == nil, let screen, let scene = screen.viewIfLoaded?.window?.windowScene,
              !screen.isBeingDismissed, scene.interfaceOrientation != .unknown else { return }
        rotationTask?.cancel(); rotationID = UUID()
        awaitsVideoOrientation = false
        orientation.stopTracking()
        screen.directionLocked.toggle()
        if screen.directionLocked {
            let surfaceIsLandscape = screen.canvasLandscape
                ?? (screen.entryLandscapeDirection != nil || screen.view.bounds.width > screen.view.bounds.height)
            let direction = surfaceIsLandscape == scene.interfaceOrientation.isLandscape ? scene.interfaceOrientation
                : surfaceIsLandscape ? (screen.entryLandscapeDirection ?? VideoOrientation.landscapePresentation(in: scene)) : .portrait
            screen.openingOrientation = direction
            screen.allowedOrientations = VideoOrientation.mask(for: direction)
            BrowserStartupTrace.mark("video_orientation_locked", detail: "\(direction.rawValue)")
        } else {
            screen.allowedOrientations = screen.openingOrientation.isLandscape ? .landscape : .portrait
            if screen.canvasLandscape == nil, screen.openingOrientation.isLandscape {
                orientation.setFullscreenOrientation(true, in: scene, sourceView: nil,
                    fullscreenController: screen) { _ in }
            }
        }
        screen.setNeedsUpdateOfSupportedInterfaceOrientations()
        if screen.directionLocked { restoreLockedDirection(in: scene) }
    }
    private func restoreLockedDirection(in scene: UIWindowScene) {
        guard let screen, dismissalOrientation == nil, screen.directionLocked else { return }
        rotationTask?.cancel()
        let request = UUID(), mask = screen.allowedOrientations
        BrowserStartupTrace.mark("video_orientation_restore_lock", detail: "\(mask.rawValue)")
        rotationID = request
        rotationTask = Task { @MainActor [weak self, weak screen, weak scene] in
            for attempt in 0..<12 {
                do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
                guard let self, let screen, let scene, self.rotationID == request, screen.directionLocked,
                      screen.viewIfLoaded?.window?.windowScene === scene, !screen.isBeingDismissed else { return }
                if attempt % 3 == 0, !mask.contains(VideoOrientation.mask(for: scene.interfaceOrientation)) {
                    VideoOrientation.request(mask, in: scene) {
                        BrowserStartupTrace.mark("video_orientation_restore_lock_error", detail: $0.localizedDescription)
                    }
                }
            }
        }
    }
    func setLandscape(_ landscape: Bool, resolvingVideo: Bool = false,
                      onError: @escaping (Error) -> Void = { _ in }) {
        guard dismissalOrientation == nil, let screen, !screen.directionLocked,
              !screen.isBeingDismissed, let scene = screen.view.window?.windowScene else {
            onError(CocoaError(.featureUnsupported)); return
        }
        rotationTask?.cancel(); rotationID = UUID()
        awaitsVideoOrientation = false
        videoOrientationTimeout?.cancel(); videoOrientationTimeout = nil
        screen.waitingForVideoDimensions = false
        let request = rotationID, previous = screen.allowedOrientations
        screen.setReversedLandscape(false)
        screen.openingOrientation = landscape ? VideoOrientation.landscapePresentation(in: scene) : .portrait
        screen.setCanvasLandscape(resolvingVideo && !landscape ? false : nil,
            entryOrientation: resolvingVideo ? screen.openingOrientation : nil)
        screen.allowedOrientations = landscape ? .landscape : .portrait
        screen.setNeedsUpdateOfSupportedInterfaceOrientations()
        orientation.setFullscreenOrientation(landscape, in: scene, sourceView: nil,
            fullscreenController: screen) { [weak self, weak screen] _ in
            guard let self, let screen, self.rotationID == request, !screen.isBeingDismissed else { return }
            self.orientation.stopTracking()
            screen.allowedOrientations = previous
            screen.setNeedsUpdateOfSupportedInterfaceOrientations()
            // Stage Manager/windowed iPad scenes can refuse scene rotation.
            // Rotate this same canvas instead of dismissing playback or alerting.
            screen.setCanvasLandscape(landscape)
        }
    }
    func beginHandoff(owner: UUID) {
        guard self.owner == owner else { return }
        handingOff = true; handoffTask?.cancel()
        handoffTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, self.owner == owner, self.handingOff else { return }
            self.handingOff = false; self.dismiss(owner: owner)
        }
    }
    func release(owner: UUID) {
        guard self.owner == owner, !handingOff else { return }
        dismiss(owner: owner)
    }
    func afterDismissal(_ action: @escaping () -> Void) {
        if screen == nil { action() } else { dismissalCompletion = action }
    }
    func dismiss(owner: UUID, reason: VideoFullscreenDismissal = .exitFullscreen) {
        guard self.owner == owner, let screen, dismissalOrientation == nil, !screen.isBeingDismissed else { return }
        // Keep the source visible through the first correctly laid-out frame
        // after dismissal, including a return from landscape to portrait.
        let current = sourceWindow?.windowScene?.interfaceOrientation
        let mask = current.flatMap { $0 == .unknown ? nil : VideoOrientation.mask(for: $0) } ?? screen.allowedOrientations
        // UIKit can query the window's mask for the returning page before
        // dismiss() completes. A landscape-only mask would rotate it back.
        let destination = reason == .audioMode && UIDevice.current.userInterfaceIdiom == .phone
            ? UIInterfaceOrientationMask.portrait : orientation.sourceOrientationMask
        dismissalOrientation = mask.union(destination)
        screen.allowedOrientations = mask.union(destination)
        rotationID = UUID(); rotationTask?.cancel(); rotationTask = nil
        orientation.stopTracking()
        awaitsVideoOrientation = false
        videoOrientationTimeout?.cancel(); videoOrientationTimeout = nil
        handoffTask?.cancel(); handoffTask = nil
        screen.closed = nil
        if let sourceWindow, !orientation.isSourceOrientationRestored(in: sourceWindow),
           let cover = SourceCover(source: screen.view, orientation: current ?? .unknown) {
            // Keep the player on screen while the browser or library returns.
            // The entry snapshot can contain a preparation spinner or sheet.
            exitCover = cover
            // The toolbar behind the snapshot still has landscape hit targets.
            // Don't let touches on the outgoing video activate an unrelated control.
            cover.isUserInteractionEnabled = true
            cover.frame = sourceWindow.bounds
            sourceWindow.addSubview(cover)
        }
        // Hand the existing decoder to the music page only after UIKit removes
        // the video controller. A replacement track must not inherit the handoff.
        let generation = MediaSession.shared.generation
        let source = MediaSession.shared.url
        let decoder = MediaSession.shared.soulo
        screen.dismiss(animated: false) { [weak self] in
            guard let self else { return }
            if reason == .audioMode {
                let session = MediaSession.shared
                guard session.generation == generation, session.soulo === decoder, let source,
                      session.beginVideoAudioMode(owner: UUID(), source: source) else {
                    self.finished(reason: .exitFullscreen)
                    return
                }
            }
            self.finished(reason: reason)
        }
    }
    private func finished(reason: VideoFullscreenDismissal) {
        guard screen != nil else { return }
        videoOrientationTimeout?.cancel(); videoOrientationTimeout = nil
        rotationID = UUID(); rotationTask?.cancel(); rotationTask = nil
        if let sceneActivation { NotificationCenter.default.removeObserver(sceneActivation) }
        sceneActivation = nil
        screen?.closed = nil; screen = nil
        handoffTask?.cancel(); handoffTask = nil
        Self.sessions.removeValue(forKey: key)
        WebMediaSession.setFullscreenPlayback(false, owner: self)
        let source = accessibilitySource
        let wasHidden = sourceAccessibilityWasHidden
        accessibilitySource = nil
        let cover = exitCover
        exitCover = nil
        // The original presenter can be a transient sheet. In that case
        // the browser underneath it is already a different accessibility tree.
        let coveredWindow = cover?.window
        let windowWasHidden = coveredWindow?.accessibilityElementsHidden ?? false
        coveredWindow?.accessibilityElementsHidden = true
        if cover == nil { source?.accessibilityElementsHidden = wasHidden }
        orientation.end(restorePreparedPresentation: dismissalOrientation != nil,
                        preferPortrait: reason == .audioMode) { [weak source, weak coveredWindow] in
            guard let cover else { return }
            cover.removeFromSuperview()
            source?.accessibilityElementsHidden = wasHidden
            coveredWindow?.accessibilityElementsHidden = windowWasHidden
        }
        let callback = onClose; onClose = nil; callback?(reason)
        let completion = dismissalCompletion
        dismissalCompletion = nil
        completion?()
    }
}

struct VideoPlaybackControls: View {
    let elapsed: Double
    let duration: Double
    let rate: Float
    let playing: Bool
    let identifier: String
    var options: FileVideoOptions?
    var videoLoading: VideoLoadingStatus?
    var cacheProgress = VideoCacheProgress()
    var showEpisodes: (() -> Void)?
    var expand: (() -> Void)?
    var interactionChanged: ((Bool) -> Void)?
    var scrub: VideoScrubPosition?
    var gestureActive = false
    let seek: (Double) -> Void
    let setRate: (Float) -> Void
    var body: some View {
        VStack(spacing: 6) {
            VideoPlaybackTimeline(elapsed: elapsed, duration: duration, identifier: identifier + ".timeline", cacheProgress: cacheProgress,
                                  seek: seek, interactionChanged: interactionChanged, scrub: scrub, gestureActive: gestureActive)
            HStack(spacing: 12) {
                FileVideoMenus(rate: rate, playbackState: { (elapsed, playing) }, setRate: setRate,
                    options: options, videoLoading: videoLoading, showEpisodes: showEpisodes, menuInteraction: interactionChanged,
                    interaction: { interactionChanged?(false) })
                if options?.usesSystem == true {
                    AirPlayRoutePicker(prioritizesVideoDevices: true, presentRequested: options?.airPlayPresentation)
                        .frame(width: 44, height: 44)
                }
                if let expand {
                    VideoPlayerIconButton(symbol: "arrow.up.left.and.arrow.down.right", label: ToolText.text("media_fullscreen"),
                        identifier: identifier == "media.native" ? "media.fullscreen" : identifier + ".fullscreen", action: expand)
                        .frame(width: 44, height: 44)
                }
            }
        }
    }
}

/// Both playback engines use this chrome. Decoder state and actions are the
/// only differences between web, download and file fullscreen playback.
/// Keeps the decoder mounted when a window cannot change its orientation.
/// The logical canvas, chrome and touch targets rotate together inside that window.
struct VideoFullscreenCanvas<Content: View>: View {
    var landscape: Bool? = nil
    var entryLandscapeDirection: UIInterfaceOrientation? = nil
    var reversedLandscape = false
    let insets: EdgeInsets
    var identifier = "media.fullscreen.canvas"
    @ViewBuilder var content: (EdgeInsets) -> Content
    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > geometry.size.height
            let logicalLandscape = landscape ?? (entryLandscapeDirection != nil || wide)
            let rotated = logicalLandscape != wide
            let counterclockwise = entryLandscapeDirection == .landscapeLeft
            let reversed = wide && !rotated && reversedLandscape
            let logicalInsets = if rotated {
                counterclockwise
                    ? EdgeInsets(top: insets.leading, leading: insets.bottom, bottom: insets.trailing, trailing: insets.top)
                    : EdgeInsets(top: insets.trailing, leading: insets.top, bottom: insets.leading, trailing: insets.bottom)
            } else if reversed {
                EdgeInsets(top: insets.bottom, leading: insets.trailing, bottom: insets.top, trailing: insets.leading)
            } else {
                insets
            }
            content(logicalInsets)
                .environment(\.videoFullscreenInsets, logicalInsets)
                .environment(\.videoSpeedHintSpacing, 14)
                .frame(width: rotated ? geometry.size.height : geometry.size.width,
                       height: rotated ? geometry.size.width : geometry.size.height)
                .rotationEffect(.degrees(rotated ? (counterclockwise ? -90 : 90) : reversed ? 180 : 0))
                .frame(width: geometry.size.width, height: geometry.size.height)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(identifier)
                .accessibilityValue(logicalLandscape ? "landscape" : "portrait")
        }
        .ignoresSafeArea().background(.black)
    }
}

@MainActor final class FullscreenFrameOutput: ObservableObject {
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
    private weak var item: AVPlayerItem?
    private var lastFrameTime: Double?

    func attach(to newItem: AVPlayerItem?) {
        guard item !== newItem else { return }
        item?.remove(output)
        item = newItem
        lastFrameTime = nil
        newItem?.add(output)
    }

    // Reuse the capture output at the existing 1 Hz playback sample rate.
    // No second decoder, image conversion or retained video buffers.
    func frameTime(for current: AVPlayerItem) -> Double? {
        guard item === current else { return nil }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard time.isNumeric else { return nil }
        guard output.hasNewPixelBuffer(forItemTime: time) else { return lastFrameTime }
        var presentation = CMTime.invalid
        guard output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &presentation) != nil,
              presentation.isNumeric else { lastFrameTime = nil; return nil }
        lastFrameTime = presentation.seconds
        return lastFrameTime
    }
}

struct VideoFullscreenChrome<More: View>: ViewModifier {
    @AppStorage(VideoPlaybackPreferences.showsWebDownloadControlsKey) private var showsVideoDownloadControls = true
    @Environment(\.videoFullscreenInsets) private var windowInsets
    @Environment(\.videoFullscreenRotation) private var rotateFullscreen
    @Environment(\.videoOrientationLock) private var orientationLock
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var rotationError: String?
    @ObservedObject var visibility: VideoControlsVisibility
    var overlaysPlayer = false
    let title: String
    let elapsed: Double
    let duration: Double
    var gestureTime: Double? = nil
    let rate: Float
    let playing: Bool
    var buffering = false
    var startup: VideoStartupInterval? = nil
    var error: String?
    let identifier: String
    let closeIdentifier: String
    var options: FileVideoOptions?
    var videoLoading: VideoLoadingStatus?
    var cacheProgress = VideoCacheProgress()
    var retry: (() -> Void)?
    var subtitlePlayer: AVPlayer? = nil
    var captionURL: URL?
    let close: () -> Void
    var exitFullscreen: ((VideoFullscreenDismissal) -> Void)? = nil
    var captureFrame: ((VideoClip.Format?) async throws -> UIImage)? = nil
    let toggle: () -> Void
    let seek: (Double) -> Void
    let setRate: (Float) -> Void
    var holdBegan: (() -> Void)? = nil
    var holdEnded: (() -> Void)? = nil
    @ViewBuilder var more: () -> More
    @State private var episodesVisible = false
    @State private var captionsVisible = false
    @State private var captionSources: [Locale] = []
    @State private var settingsVisible = false
    @State private var historyVisible = false
    @State private var morePresented = false
    @State private var opensSettings = false
    @State private var pendingAction: (() -> Void)?
    @State private var mounted = false
    @State private var playbackWindow = VideoPlaybackWindow()
    @State private var historyPresentationID = UUID()
    @State private var capturedFrame: VideoCapturePreview?
    @State private var recording: VideoClip.Recording?
    @State private var recordingStart: Date?
    @State private var pauseAfterRecording: (() -> Void)?
    @Environment(\.scenePhase) private var scenePhase
    @State private var captureTask: Task<Void, Never>?
    @State private var captureError: String?

    private var awaitingEpisode: Bool { options?.playlist?.resolvingID != nil }
    private var recoveryLoading: String? {
        if options?.historyRecovery?.isRetrying == true { return "media.history.retrying" }
        if options?.historyRecovery?.isRefreshing == true { return "media.history.refreshing" }
        return nil
    }
    private var displayedTitle: String { options?.playlist?.resolvingEpisode?.title ?? title }
    private var originalPage: URL? {
        guard !awaitingEpisode else { return nil }
        let session = MediaSession.shared
        return session.webMediaContext?.originalPage
            ?? WebMediaPlaybackContext.webPage(options?.historyRecovery?.entry.sourcePage ?? session.pageURL, media: session.url)
    }

    private func playerContent(_ content: Content) -> some View {
        GeometryReader { geometry in
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if #available(iOS 26, *), let captionURL, !awaitingEpisode, error == nil {
                        VideoCaptionOverlay(url: captionURL, elapsed: elapsed, controlsVisible: visibility.visible)
                            .padding(.bottom, max(windowInsets.bottom, geometry.safeAreaInsets.bottom) + (visibility.visible ? 106 : 20))
                            .allowsHitTesting(false)
                    }
                }
                .overlay {
                    if error != nil && !awaitingEpisode {
                        Color.black.opacity(0.75).allowsHitTesting(false)
                    }
                }
                .modifier(VideoTransportOverlay(visibility: visibility, enabled: recording == nil && !awaitingEpisode && recoveryLoading == nil && error == nil,
                    playing: playing, buffering: buffering, startup: startup,
                    identifier: identifier + ".play", duration: duration, gestureTime: gestureTime,
                    toggle: toggle, seek: { seek(elapsed + $0) }))
                .overlay {
                    if awaitingEpisode && !episodesVisible {
                        VideoBufferingIndicator(identifier: "media.file.episode-loading")
                            .frame(width: 80, height: 80)
                            .background(.black.opacity(0.55), in: Circle())
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .top) {
                    // Keep the popover anchor mounted while UIKit dismisses the recording menu.
                    if (visibility.visible || recording != nil) && !episodesVisible {
                        HStack(spacing: geometry.size.width < 500 ? 2 : 10) {
                            VideoFullscreenBackTitle(title: displayedTitle, identifier: closeIdentifier, action: close)
                            if let originalPage {
                                VideoPlayerIconButton(symbol: "safari", label: AppLocalization.string("web_video_history_open_original"),
                                    identifier: "media.fullscreen.original-page", tintColor: .white) {
                                        guard let window = playbackWindow.window else { return }
                                        WebVideoHistorySourceRequest.afterClosing(.page(originalPage), in: window, close: close)
                                    }
                                    .frame(width: 44, height: 44)
                                    .padding(.leading, geometry.size.width < 500 ? 0 : -8)
                            }
                            Spacer(minLength: 0)
                            if geometry.size.width > geometry.size.height {
                                VideoFullscreenClock()
                            }
                            if captureFrame != nil {
                                VideoPlayerIconButton(symbol: "camera.viewfinder", label: ToolText.text("media_snapshot"),
                                    identifier: "media.fullscreen.capture-frame", tintColor: .white, action: captureCurrentFrame)
                                    .frame(width: 44, height: 44)
                                    .disabled(captureTask != nil || awaitingEpisode || error != nil)
                                VideoClipMenu(visibility: visibility, select: recordClip)
                                    .disabled(captureTask != nil || awaitingEpisode || buffering || recoveryLoading != nil || error != nil)
                            }
                            if let orientationLock {
                                VideoPlayerIconButton(symbol: orientationLock.isLocked ? "lock.fill" : "lock.open",
                                    label: ToolText.text(orientationLock.isLocked ? "media_unlock_orientation" : "media_lock_orientation"),
                                    identifier: "media.fullscreen.orientation-lock") {
                                        visibility.show()
                                        orientationLock.toggle()
                                    }
                                    .frame(width: 44, height: 44)
                            }
                            Button { morePresented.toggle() } label: {
                                Image(systemName: "ellipsis").font(.system(size: 18)).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(ToolText.text("media_options"))
                            .accessibilityIdentifier("media.fullscreen.options")
                            .videoMenuPopover(isPresented: $morePresented) {
                                let rows = VStack(alignment: .leading, spacing: 8) {
                                    if let request = options?.requestPictureInPicture {
                                        Button {
                                            pendingAction = { request(elapsed, playing) }
                                            morePresented = false
                                        } label: {
                                            FullscreenVideoMenuLabel(title: ToolText.text("media_pip"), symbol: VideoPlayerSymbols.mini)
                                        }
                                        .disabled(options?.systemAvailable == false)
                                        .accessibilityIdentifier("media.picture-in-picture")
                                    }
                                    if !overlaysPlayer, let exitFullscreen, let source = MediaSession.shared.url,
                                       MediaSession.shared.hasVideo, MediaSession.shared.pagePlayer == nil {
                                        Button {
                                            pendingAction = {
                                                guard mounted, MediaSession.shared.url == source else { return }
                                                exitFullscreen(.audioMode)
                                            }
                                            morePresented = false
                                        } label: {
                                            FullscreenVideoMenuLabel(title: AppLocalization.string("video_audio_mode"), symbol: "headphones")
                                        }
                                        .accessibilityIdentifier("media.fullscreen.audio-mode")
                                    }
                                    more()
                                    if #available(iOS 26, *), let captionURL, !captionSources.isEmpty,
                                       VideoCaptionMenuLabel.canOffer(for: captionURL) {
                                        Button {
                                            pendingAction = { captionsVisible = true }
                                            morePresented = false
                                        } label: {
                                            VideoCaptionMenuLabel(url: captionURL)
                                        }
                                        .accessibilityIdentifier("media.fullscreen.captions")
                                    }
                                    PlaybackSleepTimerMenu(fullscreen: true)
                                    if let download = options?.download, showsVideoDownloadControls || options?.downloadIsVideo == false {
                                        Button { morePresented = false; download() } label: {
                                            FullscreenVideoMenuLabel(title: LanguageManager.shared.localizedString("download"), symbol: "arrow.down.circle")
                                        }.accessibilityIdentifier("media.download")
                                    }
                                    if let url = options?.shareURL {
                                        ShareLink(item: url) {
                                            FullscreenVideoMenuLabel(title: ToolText.text("share_media"), symbol: "square.and.arrow.up")
                                        }
                                        .accessibilityIdentifier("media.fullscreen.share")
                                    }
                                    Button { opensSettings = true; morePresented = false } label: {
                                        FullscreenVideoMenuLabel(title: LanguageManager.shared.localizedString("settings"), symbol: "gearshape")
                                    }
                                    .accessibilityIdentifier("media.fullscreen.settings")
                                }
                                .padding(.horizontal, 16).padding(.vertical, 10).buttonStyle(.plain)
                                FullscreenVideoMenuLayout(maximumHeight: min(420, max(100, geometry.size.height - 92))) {
                                    ViewThatFits(in: .vertical) {
                                        rows.fixedSize(horizontal: false, vertical: true)
                                        ScrollView { rows }
                                            .accessibilityIdentifier("media.fullscreen.options.scroll")
                                    }
                                }
                                .frame(width: 280)
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("media.fullscreen.options.panel")
                                .onDisappear {
                                    if opensSettings { opensSettings = false; DispatchQueue.main.async { settingsVisible = true } }
                                    if let action = pendingAction {
                                        pendingAction = nil
                                        Task { @MainActor in
                                            // A mode handoff must wait for UIKit to
                                            // remove the menu that owns this action.
                                            for _ in 0..<24 {
                                                let host = VideoOrientation.topController(in: playbackWindow.window)
                                                if host?.modalPresentationStyle != .popover,
                                                   host?.isBeingDismissed != true, host?.transitionCoordinator == nil { break }
                                                try? await Task.sleep(for: .milliseconds(25))
                                            }
                                            action()
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.leading, max(16, max(windowInsets.leading, geometry.safeAreaInsets.leading)))
                        .padding(.trailing, max(16, max(windowInsets.trailing, geometry.safeAreaInsets.trailing)))
                        .padding(.top, max(12, max(windowInsets.top, geometry.safeAreaInsets.top))).padding(.bottom, 20)
                        .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))
                        .opacity(recording == nil ? 1 : 0)
                        .accessibilityHidden(recording != nil)
                        .transition(.opacity)
                    }
                }
                .overlay(alignment: .bottom) {
                    if visibility.visible && !episodesVisible && recording == nil {
                        VStack(spacing: 0) {
                            VideoPlaybackTimeline(elapsed: awaitingEpisode ? 0 : (gestureTime ?? elapsed), duration: awaitingEpisode ? 0 : duration,
                                identifier: identifier + ".timeline", cacheProgress: awaitingEpisode ? VideoCacheProgress() : cacheProgress,
                                seek: seek, interactionChanged: visibility.interaction, compact: true,
                                scrub: visibility.scrub, gestureActive: gestureTime != nil, visualOffsetY: 10)
                                .allowsHitTesting(!awaitingEpisode)
                                .accessibilityHidden(awaitingEpisode)
                            HStack(spacing: 8) {
                                FileVideoMenus(rate: rate, playbackState: { (elapsed, playing) }, setRate: setRate,
                                    options: options, videoLoading: awaitingEpisode ? nil : videoLoading,
                                    showEpisodes: { episodesVisible = true },
                                    showHistory: { historyVisible = true },
                                    menuInteraction: visibility.interaction,
                                    interaction: visibility.show)
                                if options?.usesSystem == true {
                                    AirPlayRoutePicker(prioritizesVideoDevices: true, presentRequested: options?.airPlayPresentation)
                                        .frame(width: 44, height: 44)
                                }
                                if let subtitlePlayer { SystemSubtitleMenu(player: subtitlePlayer, interaction: visibility.show) }
                                let landscape = geometry.size.width > geometry.size.height
                                VideoPlayerIconButton(symbol: UIDevice.current.userInterfaceIdiom == .pad
                                    ? (landscape ? "ipad" : "ipad.landscape") : (landscape ? "iphone" : "iphone.landscape"),
                                    label: ToolText.text(landscape ? "media_portrait" : "media_landscape"),
                                    identifier: "media.fullscreen.rotate") {
                                        guard let rotateFullscreen else { rotationError = CocoaError(.featureUnsupported).localizedDescription; return }
                                        rotateFullscreen(!landscape) { rotationError = $0.localizedDescription }
                                        visibility.show()
                                    }
                                    .frame(width: 44, height: 44)
                                    .disabled(orientationLock?.isLocked == true)
                                if let exitFullscreen, options?.fullscreenOnly != true {
                                    VideoPlayerIconButton(symbol: "arrow.down.right.and.arrow.up.left",
                                        label: LanguageManager.shared.localizedString("exit_fullscreen"),
                                        identifier: closeIdentifier.replacingOccurrences(of: ".close", with: ".exit"),
                                        action: { exitFullscreen(.exitFullscreen) })
                                        .frame(width: 44, height: 44)
                                }
                            }
                        }
                        .padding(.leading, max(24, max(windowInsets.leading, geometry.safeAreaInsets.leading)))
                        .padding(.trailing, max(24, max(windowInsets.trailing, geometry.safeAreaInsets.trailing)))
                        .padding(.top, 28).padding(.bottom, max(16, max(windowInsets.bottom, geometry.safeAreaInsets.bottom)))
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom))
                        .transition(.opacity)
                    }
                }
        }
    }

    private func interactiveContent(_ content: Content) -> some View {
        playerContent(content)
        .accessibilityHidden(historyVisible || capturedFrame != nil)
        .allowsHitTesting(!historyVisible && capturedFrame == nil && recording == nil)
        .overlay(alignment: .top) {
            if let recording {
                VideoRecordingIndicator(recording: recording, start: recordingStart, cancel: cancelCapture)
                    .padding(.top, max(12, windowInsets.top))
            }
        }
        // Status belongs to the video surface. It must never change the
        // canvas height or move the timeline and transport controls.
        .overlay {
            if let recoveryLoading, !historyVisible, !episodesVisible {
                VideoBufferingIndicator(identifier: recoveryLoading)
                    .allowsHitTesting(false)
            } else if let error, !awaitingEpisode, !historyVisible, !episodesVisible {
                VideoPlaybackRecoveryNotice(message: error, identifier: identifier + ".status", retry: options?.historyRecovery?.retry ?? options?.retryWebPlayback ?? retry,
                    openOriginal: options?.historyRecovery.map { recovery in { playHistorySelection(.open(recovery.entry)) } })
                    .padding(.leading, max(24, windowInsets.leading))
                    .padding(.trailing, max(24, windowInsets.trailing))
            }
        }
        .modifier(VideoOrientationErrorAlert(message: $rotationError))
        .modifier(FileVideoEpisodeDrawer(isPresented: $episodesVisible, playlist: options?.playlist, fullscreen: true))
        .overlay {
            if historyVisible { historyPanel }
        }
        .overlay {
            if let capturedFrame {
                FullscreenFramePreview(preview: capturedFrame, safeArea: windowInsets) {
                    self.capturedFrame = nil
                    visibility.show()
                }
            }
        }
        .alert(ToolText.text("media_snapshot"), isPresented: Binding(
            get: { captureError != nil }, set: { if !$0 { captureError = nil } }
        )) {
            Button(AppLocalization.string("confirm"), role: .cancel) {}
        } message: {
            Text(captureError ?? "")
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: historyVisible)
        .ignoresSafeArea().foregroundStyle(.white.opacity(0.9)).tint(.white).background(overlaysPlayer ? Color.clear : Color.black)
        .preferredColorScheme(.dark)
        .background {
            VideoFullscreenTapReader(controlsVisible: visibility.visible, action: {
                if capturedFrame == nil && captureTask == nil { visibility.toggle() }
            }, doubleTap: {
                guard capturedFrame == nil, captureTask == nil, !awaitingEpisode, recoveryLoading == nil,
                      !historyVisible, error == nil else { return }
                toggle(); visibility.show()
            }, holdBegan: capturedFrame == nil && captureTask == nil && playing && !awaitingEpisode
                && recoveryLoading == nil && !historyVisible && error == nil ? holdBegan : nil, holdEnded: holdEnded)
        }
        .background(VideoPlaybackWindowReader(context: playbackWindow))
        #if DEBUG
        .overlay(alignment: .topLeading) { VideoVolumeDiagnostics() }
        #endif
    }

    func body(content: Content) -> some View {
        interactiveContent(content)
        .onAppear {
            mounted = true
            MediaSession.shared.setHistoryFullscreenPresentation(historyPresentationID, visible: true)
            if options?.showsEpisodesOnAppear == true { episodesVisible = true }
        }
        .onDisappear {
            mounted = false
            pendingAction = nil
            cancelCapture()
            MediaSession.shared.setHistoryFullscreenPresentation(historyPresentationID, visible: false)
        }
        .onCompatibleChange(of: scenePhase) { _, phase in
            if phase != .active, recording != nil { cancelCapture() }
        }
        .onCompatibleChange(of: awaitingEpisode) { _, loading in
            if loading { cancelCapture() }
            visibility.show()
        }
        .onCompatibleChange(of: error) { _, message in visibility.interaction(message != nil) }
        .onCompatibleChange(of: rotationError) { _, message in visibility.interaction(message != nil) }
        .onCompatibleChange(of: episodesVisible) { _, shown in visibility.interaction(shown) }
        .onCompatibleChange(of: settingsVisible) { _, shown in visibility.interaction(shown) }
        .onCompatibleChange(of: captionsVisible) { _, shown in visibility.interaction(shown) }
        .onCompatibleChange(of: historyVisible) { _, shown in visibility.interaction(shown) }
        .onCompatibleChange(of: morePresented) { _, shown in visibility.interaction(shown) }
        .task(id: captionURL != nil) {
            guard captionURL != nil, captionSources.isEmpty else { return }
            let sources = await VideoCaptions.supportedSources()
            if !Task.isCancelled { captionSources = sources }
        }
        .sheet(isPresented: $captionsVisible) {
            if #available(iOS 26, *), let captionURL, !captionSources.isEmpty {
                VideoCaptionSettings(url: captionURL, availableSources: captionSources).id(captionURL)
            }
        }
        .sheet(isPresented: $settingsVisible) {
            NavigationStack { VideoSettingsView().toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button(ToolText.text("done")) { settingsVisible = false } }
            } }
        }
    }

    private func cancelCapture() {
        guard let captureTask else { return }
        // A decoder can still be waiting for a frame. Release the UI immediately.
        captureTask.cancel()
        finishCapture()
    }

    private func finishCapture() {
        pauseAfterRecording?()
        pauseAfterRecording = nil
        recording = nil
        recordingStart = nil
        captureTask = nil
        visibility.show()
    }

    private func captureCurrentFrame() {
        guard let captureFrame, captureTask == nil else { return }
        captureTask = Task { @MainActor in
            defer { if !Task.isCancelled { finishCapture() } }
            do {
                try Task.checkCancellation()
                let image = try await captureFrame(nil)
                try Task.checkCancellation()
                capturedFrame = .frame(image)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { captureError = error.localizedDescription }
            }
        }
    }

    private func recordClip(_ request: VideoClip.Recording) {
        guard let captureFrame, captureTask == nil else { return }
        let session = MediaSession.shared
        let generation = session.generation, url = session.url
        let resume = !session.isPlaybackRequested
        recording = request
        if resume {
            pauseAfterRecording = {
                if session.generation == generation, session.url == url { session.pause() }
            }
        }
        captureTask = Task { @MainActor in
            // A cancelled task may finish after the user has started another clip.
            defer { if !Task.isCancelled { finishCapture() } }
            do {
                try Task.checkCancellation()
                if resume { session.play() }
                for _ in 0..<40 where !session.playing {
                    try await Task.sleep(for: .milliseconds(50))
                }
                let clip = try await VideoClipCapture().record(request) {
                    try Task.checkCancellation()
                    guard session.generation == generation, session.url == url else { throw CancellationError() }
                    guard session.playing else { throw ReadingToolError.unsupported }
                    let image = try await captureFrame(request.format)
                    try Task.checkCancellation()
                    if recordingStart == nil { recordingStart = Date() }
                    return image
                }
                try Task.checkCancellation()
                guard session.generation == generation, session.url == url else { return }
                if !resume { session.pause() }
                capturedFrame = .clip(clip)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { captureError = error.localizedDescription }
            }
        }
    }

    private var historyPanel: some View {
        GeometryReader { geometry in
            let leftEdge: Edge = layoutDirection == .rightToLeft ? .trailing : .leading
            let leftAlignment: Alignment = layoutDirection == .rightToLeft ? .trailing : .leading
            let landscape = geometry.size.width > geometry.size.height
            let width = landscape ? min(420, max(320, geometry.size.width * 0.46)) : geometry.size.width - 40
            ZStack(alignment: leftAlignment) {
                Color.black.opacity(0.38).contentShape(Rectangle())
                    .onTapGesture { historyVisible = false }.accessibilityHidden(true)
                VStack(spacing: 0) {
                    HStack {
                        Text(AppLocalization.string("web_video_history")).font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button(ToolText.text("done")) { historyVisible = false }
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("media.history.close")
                    }
                    .padding(.horizontal, LibraryPageLayout.horizontalMargin).padding(.vertical, 4)
                    Divider()
                    WebVideoHistoryList(onPlay: { playHistorySelection(.play($0)) }, onOpen: { playHistorySelection(.open($0)) })
                        .scrollContentBackground(.hidden)
                }
                .padding(layoutDirection == .rightToLeft ? .trailing : .leading, max(windowInsets.leading, 0))
                .padding(.top, max(windowInsets.top, geometry.safeAreaInsets.top))
                .padding(.bottom, max(windowInsets.bottom, geometry.safeAreaInsets.bottom))
                .frame(width: max(0, min(width, geometry.size.width - 24)))
                .frame(height: geometry.size.height, alignment: .top)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .foregroundStyle(Color.primary).tint(Color.themePrimary)
                .environment(\.locale, LanguageManager.shared.locale)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityIdentifier("media.history.drawer")
                .transition(.move(edge: leftEdge))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: leftAlignment)
        }
    }

    private func playHistorySelection(_ action: WebVideoHistoryAction) {
        if let queueAction = options?.historyRecovery?.onDismissAction {
            queueAction(action)
            historyVisible = false
            close()
            return
        }
        guard let window = playbackWindow.window else { return }
        historyVisible = false
        action.performAfterClosing(in: window, close: close)
    }
}

#if DEBUG
private struct VideoVolumeDiagnostics: View {
    @ObservedObject private var session = MediaSession.shared
    private var frameReady: Bool {
        if let page = session.pagePlayer { return page.ready }
        if let playback = session.soulo { return (playback.player?.decodedFrameCount ?? 0) > 0 }
        return session.pictureInPicture.surface?.playerLayer.isReadyForDisplay == true
    }
    var body: some View {
        if ProcessInfo.processInfo.environment["SOULO_VIDEO_VOLUME_TRACE"] == "1" {
            Text(verbatim: "clock=\(session.pagePlayer != nil ? session.elapsed : session.soulo.map { ($0.player?.currentTime ?? 0) } ?? session.player.currentTime().seconds) autoPiPStarts=\(session.pictureInPicture.automaticStartCount) pipActive=\(session.pictureInPicture.active) autoPiPEnabled=\(session.pictureInPicture.automaticStartEnabled) pauseDelay=\(session.pauseInputLatency ?? -1) events=\(session.volumeObservationEvents) raw=\(AVAudioSession.sharedInstance().outputVolume) state=\(UIApplication.shared.applicationState.rawValue) video=\(session.hasVideo) nativeSurfaces=\(session.playerSurfaces) soulo=\(session.soulo != nil) souloVideo=\(session.soulo?.hasVideo == true) visible=\(session.soulo?.hasVisibleSurface == true) frameReady=\(frameReady) duration=\(session.duration) page=\(session.pageURL?.lastPathComponent ?? "") episode=\(session.webMediaContext?.selectedEpisodeID ?? "")")
                .font(.system(size: 8)).foregroundStyle(.white.opacity(0.3))
                .accessibilityIdentifier("media.volume.diagnostics")
                .allowsHitTesting(false)
            if #available(iOS 26, *), frameReady, let url = session.url,
               ProcessInfo.processInfo.environment["SOULO_LIVE_CAPTION_QA"] == "1" {
                VideoCaptionInputDiagnostic(url: url).allowsHitTesting(false)
            }
        }
    }
}
#endif

private struct FullscreenFramePreview: View {
    let preview: VideoCapturePreview
    @State private var clipReady = false
    let safeArea: EdgeInsets
    let close: () -> Void
    @State private var saving = false
    @State private var saved = false
    @State private var saveError: String?

    var body: some View {
        // Size the controls from the player canvas, independent of the photo's
        // intrinsic size and of the transition from loading to playback.
        Color.black.overlay {
            switch preview {
            case .frame(let image):
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(ToolText.text("media_snapshot"))
            case .clip(let clip):
                VideoClipPreview(clip: clip, ready: $clipReady)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, max(16, safeArea.top) + 44)
                    .padding(.bottom, max(12, safeArea.bottom) + 44)
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
            let distance = drag.translation
            if preview.isClip, !saving, distance.height > 64, distance.height > abs(distance.width) * 1.5 {
                close()
            }
        })
        .overlay(alignment: preview.isClip ? .bottom : .center) {
            Button {
                saving = true
                Task { @MainActor in
                    defer { saving = false }
                    do {
                        try await preview.save()
                        saved = true
                    } catch { saveError = error.localizedDescription }
                }
            } label: {
                Label(AppLocalization.string(saved ? "web_capture_saved" : "web_capture_save"),
                      systemImage: saved ? "checkmark" : "square.and.arrow.down")
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(.black.opacity(0.7), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(saving || saved || (preview.isClip && !clipReady))
            .accessibilityIdentifier("media.fullscreen.frame.save")
            .padding(.bottom, preview.isClip ? max(12, safeArea.bottom) : 0)
        }
        .overlay(alignment: .topTrailing) {
            VideoPlayerIconButton(symbol: "xmark", label: ToolText.text("close"),
                                  identifier: "media.fullscreen.frame.close", tintColor: .white, action: close)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.7), in: Circle())
                .padding(.top, max(16, safeArea.top))
                .padding(.trailing, max(16, safeArea.trailing))
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
        .alert(AppLocalization.string("web_capture_save"), isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button(AppLocalization.string("confirm"), role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }
}

private struct VideoFullscreenClock: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(context.date, format: .dateTime.hour().minute())
                .font(.subheadline.weight(.medium).monospacedDigit())
                .fixedSize()
                .accessibilityIdentifier("media.fullscreen.clock")
        }
    }
}

/// Own fullscreen taps at the common controller, above either rendering
/// surface. Decoder subviews cannot consume the tap that reveals the controls.
private struct VideoFullscreenTapReader: UIViewRepresentable {
    let controlsVisible: Bool
    let action: () -> Void
    let doubleTap: () -> Void
    var holdBegan: (() -> Void)?
    var holdEnded: (() -> Void)?
    final class Anchor: UIView {
        var ready: (() -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { ready?() } }
        override func layoutSubviews() { super.layoutSubviews(); if window != nil { ready?() } }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> Anchor {
        let view = Anchor(); view.isUserInteractionEnabled = false
        view.ready = { [weak view, weak coordinator = context.coordinator] in if let view { coordinator?.attach(from: view) } }
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) {
        context.coordinator.controlsVisible = controlsVisible; context.coordinator.action = action; context.coordinator.doubleTapAction = doubleTap
        context.coordinator.holdBegan = holdBegan; context.coordinator.holdEnded = holdEnded
        context.coordinator.attach(from: view)
    }
    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) { coordinator.detach() }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var controlsVisible = true
        var action: (() -> Void)?
        var doubleTapAction: (() -> Void)?
        var holdBegan: (() -> Void)?
        var holdEnded: (() -> Void)?
        private weak var controller: UIViewController?
        private var tap: UITapGestureRecognizer?
        private var doubleTap: UITapGestureRecognizer?
        private var lastDoubleTap: CFTimeInterval = 0
        private var hold: UILongPressGestureRecognizer?
        func attach(from view: UIView) {
            // SwiftUI can update the anchor while the presenting view and its
            // responder chain are being torn down.
            guard let window = view.window else { return }
            var candidate = window.rootViewController
            var fullscreen: UIViewController?
            while let current = candidate {
                if ["media.fullscreen.player", "media.mkv.fullscreen.player"].contains(current.viewIfLoaded?.accessibilityIdentifier ?? "") {
                    fullscreen = current
                }
                candidate = current.presentedViewController
            }
            guard let owner = fullscreen ?? VideoOrientation.owningController(of: view),
                  owner.viewIfLoaded?.window === window, !owner.isBeingDismissed, controller !== owner else { return }
            detach(); controller = owner
            let tap = UITapGestureRecognizer(target: self, action: #selector(activate))
            tap.name = "SouloFullscreenControlsTap"
            tap.cancelsTouchesInView = false; tap.delaysTouchesBegan = false; tap.delegate = self
            owner.view.addGestureRecognizer(tap); self.tap = tap
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
            doubleTap.numberOfTapsRequired = 2; doubleTap.delegate = self
            doubleTap.name = "SouloFullscreenPlaybackDoubleTap"
            doubleTap.cancelsTouchesInView = false
            doubleTap.delaysTouchesBegan = false; doubleTap.delaysTouchesEnded = false
            owner.view.addGestureRecognizer(doubleTap); self.doubleTap = doubleTap
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            hold.minimumPressDuration = 0.4; hold.delegate = self
            hold.cancelsTouchesInView = false
            hold.delaysTouchesBegan = false; hold.delaysTouchesEnded = false
            hold.name = "SouloFullscreenHoldSpeed"
            owner.view.addGestureRecognizer(hold); self.hold = hold
            tap.require(toFail: hold)
        }
        func detach() {
            if let tap { tap.view?.removeGestureRecognizer(tap) }
            if let hold { hold.view?.removeGestureRecognizer(hold) }
            if let doubleTap { doubleTap.view?.removeGestureRecognizer(doubleTap) }
            holdEnded?(); tap = nil; doubleTap = nil; hold = nil; controller = nil
        }
        @objc private func activate() {
            guard CACurrentMediaTime() - lastDoubleTap > 0.25 else { return }
            action?()
        }
        @objc private func doubleTapped() {
            lastDoubleTap = CACurrentMediaTime()
            doubleTapAction?()
        }
        @objc private func held(_ gesture: UILongPressGestureRecognizer) {
            if gesture.state == .began { holdBegan?() }
            else if [.ended, .cancelled, .failed].contains(gesture.state) { holdEnded?() }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let controller, controller.presentedViewController == nil else { return false }
            // A paused video still accepts a drag after the finger rests on it.
            if gestureRecognizer === hold, holdBegan == nil { return false }
            let view = controller.view!, point = touch.location(in: view)
            #if DEBUG
            if controlsVisible, gestureRecognizer === tap,
               CGRect(x: view.bounds.midX - 140, y: view.bounds.midY - 48, width: 280, height: 96).contains(point) {
                MediaSession.shared.recordVideoControlTouch(timestamp: touch.timestamp)
            }
            #endif
            // Neither recognizer may delay or cancel a control's touch. In
            // particular, long-press speed must not compete with Pause.
            var target = touch.view
            while let node = target {
                if node is UIControl, node.bounds.width * node.bounds.height < view.bounds.width * view.bounds.height / 2 { return false }
                target = node.superview
            }
            let insets = view.safeAreaInsets
            if gestureRecognizer === hold || controlsVisible {
                if point.y < max(12, insets.top) + 64 || point.y > view.bounds.height - max(16, insets.bottom) - 120 { return false }
            }
            guard controlsVisible else { return true }
            let transport = CGRect(x: view.bounds.midX - 140, y: view.bounds.midY - 48, width: 280, height: 96)
            return !transport.contains(point)
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }
}

struct VideoFullscreenBackTitle: View {
    let title: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: -5) {
            VideoPlayerIconButton(symbol: "chevron.left", label: ToolText.text("close"),
                identifier: identifier, tintColor: .white, action: action)
                .frame(width: 44, height: 44)
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                .allowsHitTesting(false)
        }
    }
}

struct VideoPlayerIconButton: UIViewRepresentable {
    let symbol: String
    let label: String
    let identifier: String
    var tintColor: UIColor? = nil
    let action: () -> Void
    final class Button: UIButton {
        var action: (() -> Void)?
        @objc func activate() { action?() }
    }
    func makeUIView(context: Context) -> Button {
        let button = Button(type: .system)
        button.addTarget(button, action: #selector(Button.activate), for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: Button, context: Context) {
        button.setImage(UIImage(systemName: symbol), for: .normal)
        if let tintColor { button.tintColor = tintColor }
        button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(
            pointSize: symbol == "arrow.up.left.and.arrow.down.right" ? 17 : 20), forImageIn: .normal)
        button.accessibilityLabel = label; button.accessibilityIdentifier = identifier; button.action = action
    }
}

struct VideoBufferingIndicator: View {
    let identifier: String
    var showsPause = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    var body: some View {
        ZStack {
            Circle().strokeBorder(.white.opacity(0.24), lineWidth: 2)
                .accessibilityHidden(true)
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .padding(1)
                .rotationEffect(.degrees(rotating && !reduceMotion ? 270 : -90))
                .animation(reduceMotion ? nil : .linear(duration: 1.5).repeatForever(autoreverses: false),
                           value: rotating)
                .accessibilityHidden(true)
            Group {
                if showsPause {
                    Image(systemName: "pause.fill").font(.system(size: 22, weight: .semibold))
                } else {
                    ProgressView().tint(.white).controlSize(.small)
                }
            }
            .accessibilityLabel(ToolText.text("loading"))
            .accessibilityIdentifier(identifier)
        }
        .frame(width: 54, height: 54)
        .onAppear { rotating = true }
    }
}

private struct VideoTransportButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(configuration.isPressed || reduceMotion ? nil : .easeOut(duration: 0.12),
                       value: configuration.isPressed)
    }
}

struct VideoTransportButtons: View {
    let playing: Bool
    var buffering = false
    let identifier: String
    let toggle: () -> Void
    let seek: (Double) -> Void
    var interaction: (() -> Void)?
    var compact = false
    var minimal = false

    var body: some View {
        let skipSize: CGFloat = compact ? 44 : 64
        let playSize: CGFloat = minimal ? 44 : compact ? 52 : 80
        HStack(spacing: compact ? 12 : 28) {
            if !minimal {
                Button { seek(-10); interaction?() } label: {
                    Image(systemName: "gobackward.10").font(.system(size: compact ? 19 : 27, weight: .medium))
                        .frame(width: skipSize, height: skipSize).background(.black.opacity(0.22), in: Circle())
                        .contentShape(Rectangle())
                }
            }
            Button { toggle(); interaction?() } label: {
                ZStack {
                    if buffering {
                        VideoBufferingIndicator(identifier: identifier + ".buffering", showsPause: true)
                            .allowsHitTesting(false)
                    } else {
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .font(.system(size: minimal ? 18 : compact ? 26 : 40, weight: .semibold))
                    }
                }
                .frame(width: playSize, height: playSize).background(.black.opacity(0.22), in: Circle())
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(ToolText.text(playing || buffering ? "pause" : "play"))
            if !minimal {
                Button { seek(10); interaction?() } label: {
                    Image(systemName: "goforward.10").font(.system(size: compact ? 19 : 27, weight: .medium))
                        .frame(width: skipSize, height: skipSize).background(.black.opacity(0.22), in: Circle())
                        .contentShape(Rectangle())
                }
            }
        }
        .buttonStyle(VideoTransportButtonStyle()).foregroundStyle(.white.opacity(0.94))
        .fixedSize().shadow(color: .black.opacity(0.2), radius: 3, y: 1)
    }
}

@MainActor final class VideoScrubPosition: ObservableObject {
    @Published var time: Double?
    let thumbnails = VideoScrubImages.FrameCache()
}

@MainActor final class VideoControlsVisibility: ObservableObject {
    // High frequency drag updates only invalidate the track and its preview.
    let scrub = VideoScrubPosition()
    @Published private(set) var visible = true
    private var enabled = true, playing = false, buffering = false, voiceOver = false, interacting = false
    private(set) var holdingSpeed = false
    // UIKit can end the hold before SwiftUI delivers the same pan's end.
    // Only a new touch on the video can turn that pan back into a drag.
    private(set) var speedHoldConsumedTouch = false
    func beginVideoTouch() { speedHoldConsumedTouch = holdingSpeed }
    private var hideTask: Task<Void, Never>?

    func update(enabled: Bool, playing: Bool, buffering: Bool, voiceOver: Bool) {
        let becameReady = playing && (!self.playing || self.buffering)
        self.enabled = enabled; self.playing = playing; self.buffering = buffering; self.voiceOver = voiceOver
        if !visible && !holdingSpeed && (becameReady || !playing || buffering || voiceOver) { visible = true }
        scheduleHide()
    }
    func setSpeedHold(_ active: Bool) {
        holdingSpeed = active
        if active {
            speedHoldConsumedTouch = true
            hideTask?.cancel()
            if visible && !voiceOver { visible = false }
        } else if !playing || buffering || voiceOver {
            show()
        }
    }
    func toggle() {
        guard enabled, !holdingSpeed else { return }
        withAnimation(.easeInOut(duration: 0.18)) { visible.toggle() }
        scheduleHide()
    }
    func show() {
        guard !holdingSpeed else { return }
        if !visible { visible = true }
        scheduleHide()
    }
    func interaction(_ active: Bool) { interacting = active; show() }
    func cancel() { hideTask?.cancel(); interacting = false; holdingSpeed = false; speedHoldConsumedTouch = false }
    private func scheduleHide() {
        hideTask?.cancel()
        guard enabled, visible, playing, !buffering, !voiceOver, !interacting else { return }
        hideTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.18)) { self?.visible = false }
        }
    }
    deinit { hideTask?.cancel() }
}

/// The decoders expose milestones, not a reliable byte count for one frame.
/// Reserve the complete circle for a validated image at the requested time.
private enum ScrubFrameStage: Int {
    case queued = 1, reading, preparing, seeking, positioned, rendering, ready

    var fraction: CGFloat { CGFloat(rawValue) / CGFloat(Self.ready.rawValue) }
}

/// For HLS without an I-frame rendition, ask a paused, independent item for
/// a frame. Bridged assets share the authorized bytes, not the playback cursor.
@MainActor private final class PausedPreviewFrames {
    private let player = AVPlayer()
    private let item: AVPlayerItem
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)

    init(asset: AVAsset) {
        item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 0.25
        item.preferredMaximumResolution = CGSize(width: 360, height: 270)
        item.add(output)
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.replaceCurrentItem(with: item)
    }

    var failed: Bool { item.status == .failed }

    func image(at seconds: Double, remoteHLS: Bool, hasFallback: Bool, progress: (ScrubFrameStage) -> Void,
               superseded: () -> Bool) async -> (CGImage, Double)? {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        // Allow time for a complete HLS segment, but immediately give way to
        // a newer target. Offline playback has a second decoder available.
        let timeout: Duration = hasFallback ? .milliseconds(350) : (remoteHLS ? .seconds(12) : .seconds(2))
        let start = ContinuousClock.now
        var seeking = false
        while !Task.isCancelled, player.currentItem === item, item.status != .failed, start.duration(to: .now) < timeout {
            if superseded(), start.duration(to: .now) > .milliseconds(155) {
                item.cancelPendingSeeks()
                return nil
            }
            if item.status == .readyToPlay {
                if !seeking {
                    seeking = true
                    progress(.seeking)
                    // HLS previews can use a nearby keyframe. Keep the actual
                    // playback seek and local frame selection sample-accurate.
                    let tolerance = remoteHLS ? CMTime(seconds: 0.25, preferredTimescale: 600) : .zero
                    player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in }
                }
                let current = item.currentTime()
                if abs(current.seconds - seconds) < 0.4 {
                    progress(.positioned)
                    var actual = CMTime.invalid
                    if let pixel = output.copyPixelBuffer(forItemTime: current, itemTimeForDisplay: &actual),
                       actual.isNumeric, abs(actual.seconds - seconds) < 0.5 {
                        progress(.rendering)
                        if let image = try? await VideoFrameImage.make(from: pixel, item: item, maximumDimension: 360).cgImage {
                            return (image, actual.seconds)
                        }
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(start.duration(to: .now) < .milliseconds(400) ? 16 : 50))
        }
        return nil
    }

    func stop() {
        item.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
    }
}

/// Decoders and in-flight work belong to one drag. Only validated thumbnails
/// can survive a release, scoped to this control and playback item.
@MainActor final class VideoScrubImages: ObservableObject {
    fileprivate struct Thumbnail {
        let image: CGImage
        let time: Double
    }
    final class FrameCache {
        private weak var asset: AVAsset?
        private var generation: UUID?
        fileprivate var frames: [Thumbnail] = []

        fileprivate func bind(_ asset: AVAsset, generation: UUID) {
            if self.asset !== asset || self.generation != generation { frames.removeAll() }
            self.asset = asset
            self.generation = generation
        }
    }
    private enum Presentation {
        case hidden, loading(ScrubFrameStage, target: Double), ready(Thumbnail)
    }
    private var indicatorDelay: Task<Void, Never>?
    private var indicatorAfter = ContinuousClock.now
    private var motionTarget: Double?
    private var motionFrame: Thumbnail?
    var showsLoadingIndicator: Bool { isLoading && indicatorDelay == nil }
    // During a sweep keep a sampled frame on screen between decoder results.
    // It never counts as a match and expires when the finger settles.
    var displayImage: CGImage? { image ?? (indicatorDelay == nil ? nil : motionFrame?.image) }

    @Published private var presentation: Presentation = .hidden {
        didSet {
            switch presentation {
            case .loading(_, let target):
                if case .loading = oldValue { return }
                motionTarget = target
                delayIndicator()
            case .ready, .hidden:
                indicatorDelay?.cancel()
                indicatorDelay = nil
                motionTarget = nil
                motionFrame = current
            }
        }
    }

    private func delayIndicator() {
        indicatorAfter = .now.advanced(by: .milliseconds(150))
        guard indicatorDelay == nil else { return }
        // Move the deadline in place instead of starting a task per touch sample.
        indicatorDelay = Task { @MainActor [weak self] in
            while let deadline = self?.indicatorAfter, deadline > .now {
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
            }
            guard !Task.isCancelled, let self, self.isLoading else { return }
            self.objectWillChange.send()
            self.indicatorDelay = nil
            self.motionFrame = nil
        }
    }

    private var current: Thumbnail? {
        if case .ready(let frame) = presentation { return frame }
        return nil
    }
    var image: CGImage? { current?.image }
    var imageTime: Double? { current?.time }
    var isLoading: Bool {
        if case .loading = presentation { return true }
        return false
    }

    var progress: CGFloat {
        switch presentation {
        case .hidden: return 0
        case .loading(let stage, _): return stage.fraction
        case .ready: return 1
        }
    }

    private func advance(_ stage: ScrubFrameStage, at request: Double) {
        guard !Task.isCancelled, case .loading(let previous, _) = presentation,
              let pending, abs(request - pending) <= 0.5, stage.rawValue > previous.rawValue else { return }
        presentation = .loading(stage, target: request)
    }

    private enum Source {
        case generator(AVAssetImageGenerator)
        case paused(PausedPreviewFrames)
        case extended(ExtendedScrubDecoder)
    }
    private var source: Source?
    private var offlineFallback: ExtendedScrubDecoder?
    private var work: Task<Void, Never>?
    private var pending: Double?
    private var nextRead = ContinuousClock.now
    private var cache = FrameCache()
    private var generatingAt: Double?
    private var segmentReadAfter = ContinuousClock.now
    private var local = false
    private var hls = false
    private var failures = 0
    private var reuseTolerance: Double { local ? 0.1 : 0.35 }

    func start(session: MediaSession, time: Double, duration: Double, cache: FrameCache? = nil) {
        guard session.pagePlayer == nil else { stop(); return }
        let playback = session.soulo
        let asset = playback == nil ? session.player.currentItem?.asset : playback?.scrubPreviewAsset
        let prepared = playback?.preparedPlaybackSource
            ?? (session.url?.isFileURL == true ? session.playbackTransferSource()?.resourceLease as? SouloMediaPlaybackSource : nil)
        let extended = playback?.player as? ExtendedPlaybackDecoder
        let retryNative = playback?.systemDecoderFailed != true || extended == nil
        start(asset: retryNative ? asset : nil, time: time, duration: duration,
              hls: session.webMediaContext?.resource.delivery == .hls, extended: extended, prepared: prepared,
              cache: cache, generation: session.generation)
    }

    func start(asset: AVAsset?, time: Double, duration: Double, hls: Bool = false,
               extended: ExtendedPlaybackDecoder? = nil, prepared: SouloMediaPlaybackSource? = nil,
               cache: FrameCache? = nil, generation: UUID? = nil) {
        stop()
        if let cache, let asset, let generation {
            cache.bind(asset, generation: generation)
            self.cache = cache
        }
        let urlAsset = asset as? AVURLAsset
        let url = extended?.sourceURL ?? urlAsset?.url
        local = url?.isFileURL == true
        self.hls = hls || extended?.isHLS == true || url?.pathExtension.lowercased() == "m3u8"
            || urlAsset.map(HLSPlaybackBridge.usesLocalBridge) == true
        // Offline playlists often lack an I-frame track and AVFoundation can
        // label saved HLS as protected. Use the exact local playback listener
        // and an independent, muted decoder for both playback engines.
        if let urlAsset, let playlist = prepared?.offlinePlaylist(for: urlAsset.url) {
            local = true
            let decoder = ExtendedPlaybackDecoder.localHLSScrubDecoder(url: urlAsset.url, playlist: playlist)
            if extended?.usesHEVC == true {
                source = .extended(decoder)
            } else {
                offlineFallback = decoder
                source = .paused(PausedPreviewFrames(asset: urlAsset))
            }
        } else if let urlAsset, urlAsset.url.isFileURL, urlAsset.url.pathExtension.lowercased() == "movpkg",
                  urlAsset.assetCache?.isPlayableOffline == true {
            source = .paused(PausedPreviewFrames(asset: urlAsset))
        } else if let extended, !self.hls || asset == nil {
            source = .extended(extended.makeScrubDecoder())
        } else if let asset {
            let generator = AVAssetImageGenerator(asset: urlAsset.map(HLSPlaybackBridge.scrubAsset(for:)) ?? asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 360, height: 270)
            let tolerance = CMTime(seconds: local ? 0.25 : 1, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            source = .generator(generator)
        }
        // Coalesce the initial touch samples and avoid network reads for quick taps.
        nextRead = .now.advanced(by: .milliseconds(local ? 0 : 65))
        move(to: time, duration: duration)
    }

    private func generatedFrame(_ generator: AVAssetImageGenerator, at request: Double) async -> (CGImage, Double)? {
        var timeout = 1500
        if hls, let asset = generator.asset as? AVURLAsset {
            switch await HLSPlaybackBridge.hasIFramePlaylist(asset) {
            case false: return nil
            case true: break
            case nil: timeout = 100
            }
        }
        guard !Task.isCancelled, let pending, abs(pending - request) <= 0.5 else { return nil }
        generatingAt = request
        let deadline = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(timeout))
            generator.cancelAllCGImageGeneration()
        }
        defer {
            deadline.cancel()
            if !Task.isCancelled { generatingAt = nil }
        }
        guard let result = try? await generator.image(at: CMTime(seconds: request, preferredTimescale: 600)),
              abs(result.actualTime.seconds - request) <= 1 else { return nil }
        return (result.image, result.actualTime.seconds)
    }

    /// Avoid initializing a second HLS player and loading its opening segments
    /// just to preview a distant frame. Fall back for non-standalone segments.
    private func segmentFrame(_ asset: AVURLAsset, at request: Double) async -> (CGImage, Double)? {
        // A continuing swipe should not initiate a transfer for every tile.
        if segmentReadAfter > .now {
            try? await Task.sleep(until: segmentReadAfter, clock: .continuous)
        }
        guard !Task.isCancelled, let latest = pending, abs(latest - request) <= 0.5 else { return nil }
        var result: (CGImage, Double)?
        var complete = false
        var decoder: ExtendedScrubDecoder?
        let read = Task { @MainActor [weak self] in
            defer { complete = true }
            guard let segment = await HLSPlaybackBridge.previewSegment(asset, at: request),
                  !Task.isCancelled, let active = ExtendedPlaybackDecoder.transportScrubDecoder(file: segment.file) else { return }
            decoder = active
            self?.advance(.seeking, at: request)
            if let (image, offset) = await active.image(at: request - segment.start, onSeek: { [weak self] in
                self?.advance(.positioned, at: request)
            }), !Task.isCancelled, offset.isFinite, offset >= 0, abs(segment.start + offset - request) < 0.5 {
                self?.advance(.rendering, at: request)
                result = (image, segment.start + offset)
            }
        }
        defer { read.cancel(); decoder?.stop() }
        // A shared transfer may still be needed for playback. Don't wait for
        // that transfer to finish when the finger has moved away.
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !complete, !Task.isCancelled, let pending, abs(pending - request) <= 0.5, .now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return result
    }

    private func frame(at request: Double) async -> (CGImage, Double)? {
        let paused: PausedPreviewFrames
        switch source {
        case .generator(let generator):
            if let result = await generatedFrame(generator, at: request) { return result }
            // Use the authorized asset, including its resource loader. A validated
            // identity-AES playlist can be labelled protected by AVFoundation.
            guard !Task.isCancelled, let target = pending, abs(target - request) <= 0.5,
                  let asset = generator.asset as? AVURLAsset else { return nil }
            advance(.preparing, at: request)
            if hls, !local, HLSPlaybackBridge.usesLocalBridge(asset) {
                if let result = await segmentFrame(asset, at: request) { return result }
                guard !Task.isCancelled, let latest = pending, abs(latest - request) <= 0.5 else { return nil }
            }
            // An unreachable origin can leave the asset waiting on metadata
            // after the generator was cancelled. Never spin for the network timeout.
            let deadline = Task { @MainActor [weak self] in
                try await Task.sleep(for: .seconds(2))
                self?.stop()
            }
            defer { deadline.cancel() }
            guard let protected = try? await asset.load(.hasProtectedContent), !Task.isCancelled else { return nil }
            if protected {
                guard await HLSPlaybackBridge.usesIdentityEncryption(asset), !Task.isCancelled else { return nil }
            }
            paused = PausedPreviewFrames(asset: asset)
            source = .paused(paused)
        case .paused(let item):
            paused = item
        case .extended(let decoder):
            return await decoder.image(at: request) { [weak self] in
                self?.advance(.seeking, at: request)
            }
        case nil:
            return nil
        }
        guard let target = pending, abs(target - request) <= 0.5 else { return nil }
        let result = await paused.image(at: request, remoteHLS: hls && !local, hasFallback: offlineFallback != nil,
                                        progress: { self.advance($0, at: request) }) {
            guard let latest = self.pending else { return true }
            return abs(latest - request) > 0.5
        }
        guard result == nil, !Task.isCancelled, let fallback = offlineFallback,
              let latest = pending, abs(latest - request) <= 0.5 else { return result }
        paused.stop()
        offlineFallback = nil
        source = .extended(fallback)
        return await fallback.image(at: request) { [weak self] in
            self?.advance(.seeking, at: request)
        }
    }

    func move(to time: Double, duration: Double) {
        guard source != nil, VideoPlaybackTime.isValid(time),
              VideoPlaybackTime.isValid(duration), duration > 0 else { return }
        let target = min(time, max(0, duration - 0.05))
        // Don't wait out a slow network seek before serving a newer position.
        if !local, let generatingAt, abs(generatingAt - target) > 1, case .generator(let generator) = source {
            self.generatingAt = nil
            generator.cancelAllCGImageGeneration()
        }
        if let cached = cache.frames.last(where: { abs($0.time - target) <= reuseTolerance }) {
            pending = nil
            if image !== cached.image { presentation = .ready(cached) }
            return
        }
        if let motionTarget, abs(motionTarget - target) > 0.5 {
            segmentReadAfter = .now.advanced(by: .milliseconds(85))
            self.motionTarget = target
            // A single correction should not blink an already visible ring.
            // Once continuous movement resumes, wait for the next pause.
            if indicatorDelay != nil || ContinuousClock.now < indicatorAfter {
                delayIndicator()
            } else {
                indicatorAfter = .now.advanced(by: .milliseconds(150))
            }
        }
        switch presentation {
        case .ready(let frame) where abs(frame.time - target) <= 1.5: break
        case .loading(.queued, _): break
        case .loading(_, let previous) where abs(previous - target) <= 0.5: break
        default: presentation = .loading(.queued, target: target)
        }
        pending = target
        guard work == nil else { return }
        work = Task { @MainActor [weak self] in
            while let self, self.pending != nil, !Task.isCancelled {
                // Throttle request starts, not completions. A slow decode should
                // not impose another fixed delay on a newer finger position.
                if self.nextRead > .now {
                    try? await Task.sleep(until: self.nextRead, clock: .continuous)
                }
                guard !Task.isCancelled, let request = self.pending else { break }
                let started = ContinuousClock.now
                self.nextRead = started.advanced(by: .milliseconds(self.local ? 55 : 140))
                self.advance(.reading, at: request)
                let result = await self.frame(at: request)
                guard !Task.isCancelled else { return }
                guard let latest = self.pending else { break }
                if let (image, time) = result, abs(time - request) <= 1 {
                    let frame = Thumbnail(image: image, time: time)
                    if self.cache.frames.count == 6 { self.cache.frames.removeFirst() }
                    self.cache.frames.append(frame)
                    self.failures = 0
                    if abs(time - latest) <= 1 {
                        self.presentation = .ready(frame)
                    } else if self.indicatorDelay != nil, started.duration(to: .now) < .milliseconds(250),
                              abs(time - latest) < abs((self.motionFrame?.time ?? .infinity) - latest) {
                        self.objectWillChange.send()
                        self.motionFrame = frame
                    }
                    if latest == request || abs(time - latest) <= self.reuseTolerance { self.pending = nil }
                } else if latest == request {
                    self.pending = nil
                    if self.isLoading { self.presentation = .hidden }
                    // A slow or missing remote segment says nothing about a
                    // different target. Only reuse a still-viable player.
                    if self.hls, !self.local, case .paused(let player) = self.source, !player.failed { continue }
                    self.failures += 1
                    if self.failures >= 2 { self.stop(); return }
                }
            }
            if !Task.isCancelled { self?.work = nil }
        }
    }

    func stop() {
        work?.cancel()
        work = nil
        switch source {
        case .generator(let generator): generator.cancelAllCGImageGeneration()
        case .paused(let paused): paused.stop()
        case .extended(let decoder): decoder.stop()
        case nil: break
        }
        source = nil
        offlineFallback = nil
        pending = nil
        failures = 0
        generatingAt = nil
        segmentReadAfter = .now
        cache = FrameCache()
        presentation = .hidden
    }

    deinit {
        indicatorDelay?.cancel()
        work?.cancel()
    }
}

private struct VideoScrubOverlay<Controls: View>: View {
    @ObservedObject var scrub: VideoScrubPosition
    let gestureTime: Double?
    let duration: Double
    let compact: Bool
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        if let time = scrub.time ?? gestureTime, VideoPlaybackTime.isValid(time),
           VideoPlaybackTime.isValid(duration), duration > 0 {
            VideoScrubPreview(time: min(time, duration), duration: duration, compact: compact,
                              fromTimeline: scrub.time != nil, cache: scrub.thumbnails)
                .id(MediaSession.shared.generation)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            controls()
        }
    }
}

/// The clock and the frame keep the same positions while a thumbnail arrives.
struct VideoScrubThumbnail: View {
    let image: CGImage?
    let progress: CGFloat
    let width: CGFloat
    let mirrored: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(9, width * 0.08), style: .continuous)
        ZStack {
            if let image {
                Color.black
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            } else {
                Color.black.opacity(0.82)
                LinearGradient(colors: [.white.opacity(0.14), .white.opacity(0.035), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VideoScrubLoadingRing(diameter: min(28, max(16, width * 0.2)), progress: progress)
            }
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(shape)
        .overlay(shape.strokeBorder(
            LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0.45)],
                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
        .animation(image == nil || reduceMotion ? nil : .easeOut(duration: 0.09), value: image != nil)
    }
}

private struct VideoScrubLoadingRing: View {
    let diameter: CGFloat
    let progress: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false

    var body: some View {
        let waiting = visible && scenePhase == .active && !reduceMotion && progress < 1
        let gold = Color(red: 1, green: 0.81, blue: 0.52)
        let line = max(1.5, diameter * 0.085)
        ZStack {
            Circle().strokeBorder(.white.opacity(0.17), lineWidth: line)
            // Keep the arc tied to real decoder stages. A moving highlight
            // signals a wait for bytes without inventing a download percentage.
            if waiting {
                ScrubWaitingHighlight(line: line)
            }
            Circle().inset(by: line / 2)
                .trim(from: 0, to: progress)
                .stroke(LinearGradient(colors: [gold, Color(red: 1, green: 0.96, blue: 0.82)],
                                       startPoint: .trailing, endPoint: .leading),
                        style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion || progress == ScrubFrameStage.queued.fraction
                           ? nil : .easeOut(duration: 0.09), value: progress)
            Image(systemName: "play.fill")
                .font(.system(size: diameter * 0.35, weight: .medium))
                .foregroundStyle(.white)
                .offset(x: diameter * 0.03)
                .opacity(waiting ? 0.62 : 1)
                .animation(waiting ? .easeInOut(duration: 0.75).repeatForever(autoreverses: true) : nil, value: waiting)
        }
        .frame(width: diameter, height: diameter)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

private struct ScrubWaitingHighlight: View {
    let line: CGFloat
    @State private var rotating = false

    var body: some View {
        Circle().inset(by: line / 2)
            .trim(from: 0, to: 0.19)
            .stroke(AngularGradient(colors: [.white.opacity(0), .white.opacity(0.95)],
                                    center: .center, startAngle: .zero, endAngle: .degrees(69)),
                    style: StrokeStyle(lineWidth: line, lineCap: .round))
            .rotationEffect(.degrees(rotating ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 1.05).repeatForever(autoreverses: false)) { rotating = true }
            }
    }
}

private struct VideoScrubPreview: View {
    let time: Double
    let duration: Double
    let compact: Bool
    let fromTimeline: Bool
    let cache: VideoScrubImages.FrameCache
    @StateObject private var frames = VideoScrubImages()

    var body: some View {
        GeometryReader { geometry in
            let height = max(0, geometry.size.height - (compact ? 132 : 204))
            let width = min(compact ? 100.0 : 152.0, height * 16 / 9, geometry.size.width * 0.6)
            VStack(spacing: compact ? 5 : 10) {
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Text(verbatim: "\(VideoTimelineClock.text(time)) / \(VideoTimelineClock.text(duration))")
                            .font(.system(size: compact ? 12 : 15, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                        if fromTimeline && !compact {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up")
                                Text(ToolText.text("cancel"))
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.78))
                        }
                    }
                    Capsule().fill(.white.opacity(0.34))
                        .frame(width: compact ? 86 : 116, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(.white).frame(width: (compact ? 86 : 116) * CGFloat(time / duration))
                        }
                }
                .padding(.horizontal, 12).padding(.vertical, compact ? 6 : 9)
                .background(.black.opacity(0.57), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                if width >= 56 {
                    // Reserve the frame's space so the clock doesn't jump when the first image arrives.
                    Color.clear.frame(width: width, height: width * 9 / 16)
                        .overlay {
                            if frames.showsLoadingIndicator || frames.displayImage != nil {
                                VideoScrubThumbnail(image: frames.displayImage, progress: frames.progress,
                                                    width: width, mirrored: MediaSession.shared.mirrored)
                            }
                        }
                }
            }
            .position(x: geometry.size.width / 2, y: geometry.size.height * (compact ? 0.5 : 0.48))
            .onCompatibleChange(of: width >= 56, initial: true) { _, enoughSpace in
                if enoughSpace {
                    frames.start(session: .shared, time: time, duration: duration, cache: cache)
                } else { frames.stop() }
            }
            .onCompatibleChange(of: time) { _, next in frames.move(to: next, duration: duration) }
            .onDisappear { frames.stop() }
        }
    }
}

struct VideoTransportOverlay: ViewModifier {
    @ObservedObject var visibility: VideoControlsVisibility
    var enabled = true
    let playing: Bool
    var buffering = false
    var startup: VideoStartupInterval? = nil
    var transportInset: CGFloat = 0
    let identifier: String
    let duration: Double
    var gestureTime: Double? = nil
    let toggle: () -> Void
    let seek: (Double) -> Void
    var compact = false
    var minimal = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    func body(content: Content) -> some View {
        content.overlay {
            if let startup, !minimal {
                VideoStartupStatus(interval: startup)
            } else if enabled {
                VideoScrubOverlay(scrub: visibility.scrub, gestureTime: gestureTime, duration: duration, compact: compact) {
                    if visibility.visible {
                        VideoTransportButtons(playing: playing, buffering: buffering || startup != nil, identifier: identifier, toggle: toggle,
                                              seek: seek, interaction: visibility.show, compact: compact, minimal: minimal)
                            .padding(.top, transportInset + (minimal ? 48 : 0))
                    }
                }
            }
        }
        .onAppear { visibility.show(); update() }
        .onDisappear { visibility.cancel() }
        .onCompatibleChange(of: playing) { _, _ in update() }
        .onCompatibleChange(of: buffering) { _, _ in update() }
        .onCompatibleChange(of: voiceOver) { _, _ in update() }
        .onCompatibleChange(of: enabled) { _, _ in update() }
    }
    private func update() { visibility.update(enabled: enabled, playing: playing, buffering: buffering, voiceOver: voiceOver) }
}

/// The first gesture to begin owns this touch until release. Movement before
/// recognition can drag the window. Movement during a boost cannot.
struct EmbeddedVideoHoldSurface: UIViewRepresentable {
    static let moveDistance: CGFloat = 10
    let session: MediaSession
    let visibility: VideoControlsVisibility

    func makeCoordinator() -> Coordinator { Coordinator(session: session, visibility: visibility) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held(_:)))
        hold.minimumPressDuration = 0.4
        hold.allowableMovement = Self.moveDistance
        hold.delegate = context.coordinator
        view.addGestureRecognizer(hold)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) { coordinator.finish() }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private let session: MediaSession
        private let visibility: VideoControlsVisibility
        private var restore: (() -> Void)?

        init(session: MediaSession, visibility: VideoControlsVisibility) {
            self.session = session
            self.visibility = visibility
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(finish),
                name: UIApplication.willResignActiveNotification, object: nil)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            visibility.beginVideoTouch()
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            session.soulo?.canBeginTemporaryRate ?? session.canBeginTemporaryRate
        }

        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                if let playback = session.soulo {
                    guard playback.canBeginTemporaryRate else { return }
                    playback.beginTemporaryRate()
                    restore = { [weak playback] in playback?.endTemporaryRate() }
                } else if session.canBeginTemporaryRate {
                    session.beginTemporaryRate()
                    restore = { [weak session] in session?.endTemporaryRate() }
                }
                if restore != nil { visibility.setSpeedHold(true) }
            case .ended, .cancelled, .failed: finish()
            default: break
            }
        }

        @objc func finish() {
            guard let restore else { return }
            self.restore = nil
            restore()
            visibility.setSpeedHold(false)
        }
    }
}

private struct EmbeddedSouloSpeedFeedback: View {
    @ObservedObject var playback: MatroskaPlayback
    var body: some View {
        if let feedback = playback.gestureFeedback, feedback.kind == .rate {
            VideoPlaybackSpeedToast(rate: feedback.value)
        }
    }
}

struct EmbeddedVideoControls<WindowDrag: Gesture, PictureInPicture: View>: View {
    let session: MediaSession
    @ObservedObject var visibility: VideoControlsVisibility
    @Environment(\.layoutDirection) private var layoutDirection
    let elapsed: Double
    let duration: Double
    let playing: Bool
    let buffering: Bool
    var startup: VideoStartupInterval? = nil
    let cacheProgress: VideoCacheProgress
    let toggle: () -> Void
    let seek: (Double) -> Void
    let fullscreen: () -> Void
    let shrink: () -> Void
    let close: () -> Void
    let buttonInset: CGFloat
    let minimal: Bool
    let moveWindow: WindowDrag
    @ViewBuilder var pictureInPicture: () -> PictureInPicture

    private func control(_ symbol: String, _ label: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ToolText.text(label))
        .accessibilityIdentifier("media.mini." + id)
        .background(.black.opacity(0.32), in: Circle().inset(by: 5))
    }

    var body: some View {
        EmbeddedVideoHoldSurface(session: session, visibility: visibility)
            .contentShape(Rectangle())
            .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { tap in
                switch tap {
                case .first: toggle(); visibility.show()
                case .second: visibility.toggle()
                }
            })
            .accessibilityHidden(true)
            .modifier(VideoTransportOverlay(visibility: visibility, playing: playing, buffering: buffering, startup: startup,
                transportInset: buttonInset, identifier: "media.mini.play", duration: duration, toggle: toggle,
                seek: { seek(elapsed + $0) }, compact: true, minimal: minimal))
            .overlay(alignment: .top) {
                if visibility.visible {
                    HStack(spacing: 0) {
                        control("xmark", "close", "close", action: close)
                        if !minimal {
                            pictureInPicture().background(.black.opacity(0.32), in: Circle().inset(by: 5))
                        }
                        Spacer(minLength: 0)
                        if !minimal {
                            control("arrow.down.right.and.arrow.up.left", "media_mini_shrink", "resize", action: shrink)
                        }
                        control("viewfinder", "media_fullscreen", "fullscreen", action: fullscreen)
                    }
                    .padding(.horizontal, 8).padding(.top, buttonInset + 4)
                    .transition(.opacity)
                }
            }
            // A button moves with the finger, so it can still receive touch-up
            // inside after a drag. Let a recognized drag cancel that press.
            // The timeline above this layer owns scrubbing exclusively.
            .highPriorityGesture(moveWindow)
            .overlay(alignment: .top) {
                Group {
                    if let playback = session.soulo {
                        EmbeddedSouloSpeedFeedback(playback: playback)
                    } else if session.temporaryRate, let rate = session.temporaryRateFeedback {
                        VideoPlaybackSpeedToast(rate: Double(rate))
                    }
                }
                .environment(\.videoSpeedHintSpacing, buttonInset + (visibility.visible ? 21 : 6))
                .accessibilityIdentifier("media.mini.hold-speed")
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                if !minimal, visibility.visible {
                    VideoPlaybackTimeline(elapsed: elapsed, duration: duration, identifier: "media.mini.timeline",
                        cacheProgress: cacheProgress, seek: seek, interactionChanged: visibility.interaction,
                        compact: true, animatesProgress: false, scrub: visibility.scrub)
                        // Keep the 44 pt bottom-right resize target out of the scrubber, including in RTL.
                        .padding(.leading, layoutDirection == .leftToRight ? 14 : 44)
                        .padding(.trailing, layoutDirection == .leftToRight ? 44 : 14)
                        .padding(.bottom, 6)
                        .background(alignment: .bottom) {
                            LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                                .padding(.top, -22)
                                .allowsHitTesting(false)
                        }
                        .transition(.opacity)
                }
            }
            .foregroundStyle(.white.opacity(0.94))
            .environment(\.colorScheme, .dark)
            .tint(.white)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("media.mini.video")
            #if DEBUG
            .overlay(alignment: .topLeading) { VideoVolumeDiagnostics() }
            #endif
    }
}

enum VideoTimelineClock {
    static func text(_ value: Double) -> String {
        let seconds = VideoPlaybackTime.wholeSeconds(value)
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct VideoPlaybackTimeline: View {
    let elapsed: Double
    let duration: Double
    let identifier: String
    var cacheProgress = VideoCacheProgress()
    let seek: (Double) -> Void
    var interactionChanged: ((Bool) -> Void)?
    var compact = false
    var animatesProgress = true
    var scrub: VideoScrubPosition?
    var gestureActive = false
    // Only move the rail and both labels. Keep the full 44 pt touch area.
    var visualOffsetY: CGFloat = 6
    @State private var scrubTime: Double?
    @State private var precision = 1
    @State private var returnTime: Double?
    @State private var returnID = UUID()

    private func commitSeek(_ time: Double) {
        returnTime = abs(time - elapsed) >= 15 && elapsed.isFinite && elapsed >= 0 ? elapsed : nil
        returnID = UUID()
        seek(time)
    }

    var body: some View {
        let total = VideoPlaybackTime.isValid(duration) && duration > 0 ? VideoTimelineClock.text(duration) : "—:—"
        HStack(spacing: compact ? 7 : 10) {
            // Keep the gesture's coordinate space fixed across 9:59 / 10:00 and hour boundaries.
            ZStack(alignment: .leading) {
                Text(verbatim: total).hidden().accessibilityHidden(true)
                Text(verbatim: VideoTimelineClock.text(scrubTime ?? elapsed))
                    .accessibilityIdentifier(identifier + ".elapsed")
            }
            .fixedSize()
            .offset(y: visualOffsetY)
            PlaybackTimelineSlider(elapsed: elapsed, duration: duration, identifier: identifier, cacheProgress: cacheProgress,
                visualOffsetY: visualOffsetY, gestureActive: gestureActive, animatesProgress: animatesProgress,
                seek: commitSeek, precision: { precision = $0 }, preview: { target in
                    if target != nil && scrubTime == nil { returnTime = nil }
                    scrubTime = target
                    scrub?.time = target
                }, interaction: { interactionChanged?($0) })
                .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            Text(verbatim: total).fixedSize().offset(y: visualOffsetY)
        }
        .font(.caption.weight(.medium).monospacedDigit())
        .lineLimit(1)
        .overlay(alignment: .topLeading) {
            if precision > 1 && scrubTime != nil {
                Label("1/\(precision)", systemImage: "scope")
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(.black.opacity(0.68), in: Capsule())
                    .foregroundStyle(.white).offset(y: -28)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier(identifier + ".precision")
            } else if let time = returnTime, scrubTime == nil {
                Button {
                    returnTime = nil
                    guard duration >= time else { return }
                    seek(time)
                    interactionChanged?(false)
                } label: {
                    Label(VideoTimelineClock.text(time), systemImage: "arrow.uturn.backward")
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(.black.opacity(0.72), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.22)))
                        .foregroundStyle(.white)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(HomePressButtonStyle())
                .accessibilityLabel(ToolText.text("manual_ad_undo") + " " + VideoTimelineClock.text(time))
                .accessibilityIdentifier(identifier + ".undo")
                .offset(y: -40)
                .task(id: returnID) {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    returnTime = nil
                }
            }
        }
        .onCompatibleChange(of: duration) { old, new in
            if !new.isFinite || abs(new - old) > 1 { returnTime = nil }
        }
        .onDisappear { returnTime = nil; precision = 1 }
    }
}

/// VoiceOver adjustments are complete actions and have no touch-up event.
private final class PlaybackAdjustableSlider: UISlider {
    var adjusted: ((Float) -> Void)?

    override func accessibilityIncrement() { adjust(by: 1) }
    override func accessibilityDecrement() { adjust(by: -1) }

    private func adjust(by direction: Float) {
        guard isEnabled, maximumValue > minimumValue else { return }
        let step = min(10, (maximumValue - minimumValue) / 20)
        let next = min(maximumValue, max(minimumValue, value + direction * step))
        guard value != next else { return }
        value = next
        adjusted?(next)
    }
}

/// Keep UIKit's adjustable slider for VoiceOver. One 44 pt touch surface handles
/// direct input, independently of the thin visual track and without a thumb.
private final class PlaybackPositionControl: UIControl {
    let slider = PlaybackAdjustableSlider()
    private let rail = CALayer()
    private let bufferTrack = CAShapeLayer()
    private let cacheTrack = CAShapeLayer()
    private let played = CALayer()
    private static let expandedHeight: CGFloat = 9
    private var expanded = false
    var visualOffsetY: CGFloat = 0 {
        didSet { if oldValue != visualOffsetY { setNeedsLayout() } }
    }
    var gestureActive = false {
        didSet { if oldValue != gestureActive { updateHeight() } }
    }
    private var pressing = false
    private var dragStartY: CGFloat?
    private var previousX: CGFloat = 0
    private var lastPrecision = 1
    var precisionChanged: ((Int) -> Void)?
    var cacheProgress = VideoCacheProgress() {
        didSet { if oldValue != cacheProgress { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // A transparent UIKit control would disappear from accessibility. Mask
        // only its stock artwork, including the system's pressed appearance.
        slider.layer.mask = CALayer()
        slider.maximumTrackTintColor = .clear
        slider.minimumTrackTintColor = .clear
        addSubview(slider)
        rail.name = "video.timeline.track"
        rail.masksToBounds = true
        layer.addSublayer(rail)
        bufferTrack.name = "video.timeline.buffered"
        rail.addSublayer(bufferTrack)
        cacheTrack.name = "video.timeline.cached"
        rail.addSublayer(cacheTrack)
        played.name = "video.timeline.played"
        rail.addSublayer(played)
        slider.addTarget(self, action: #selector(beginTrackingPosition), for: .touchDown)
        slider.addTarget(self, action: #selector(updateTrackingPosition), for: .valueChanged)
        slider.addTarget(self, action: #selector(endTrackingPosition), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(track(_:)))
        gesture.minimumPressDuration = 0
        gesture.allowableMovement = .greatestFiniteMagnitude
        addGestureRecognizer(gesture)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var reversed: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
    private var trackHeight: CGFloat { expanded ? Self.expandedHeight : 3 }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        slider.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let ink = UIColor.label.resolvedColor(with: traitCollection)
        rail.backgroundColor = ink.withAlphaComponent(0.30).cgColor
        rail.position = CGPoint(x: bounds.midX, y: bounds.midY + visualOffsetY)
        rail.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: trackHeight)
        rail.cornerRadius = trackHeight / 2
        played.backgroundColor = ink.cgColor
        bufferTrack.fillColor = ink.withAlphaComponent(0.55).cgColor
        cacheTrack.fillColor = UIColor.systemGreen.resolvedColor(with: traitCollection).cgColor
        updateProgress(animated: false)
        // A partial file may contain disjoint byte ranges with no time mapping.
        bufferTrack.path = trackPath(cacheProgress.timeFractions)
        cacheTrack.path = trackPath(cacheProgress.cachedTimeFractions)
    }

    private func trackPath(_ fractions: [Range<Double>]) -> CGPath? {
        guard !fractions.isEmpty else { return nil }
        let path = CGMutablePath()
        for range in fractions {
            let start = reversed ? 1 - range.upperBound : range.lowerBound
            path.addRect(CGRect(x: CGFloat(start) * bounds.width, y: 0,
                                width: CGFloat(range.upperBound - range.lowerBound) * bounds.width,
                                height: Self.expandedHeight))
        }
        return path
    }

    private func updateHeight() {
        let active = pressing || gestureActive
        guard expanded != active else { return }
        expanded = active
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let current = rail.presentation() ?? rail
        let previousHeight = current.bounds.height
        rail.bounds.size.height = trackHeight
        rail.cornerRadius = trackHeight / 2
        if !UIAccessibility.isReduceMotionEnabled, window != nil, previousHeight > 0 {
            for key in ["bounds.size.height", "cornerRadius"] {
                let animation = CABasicAnimation(keyPath: key)
                animation.fromValue = key == "cornerRadius" ? previousHeight / 2 : previousHeight
                animation.duration = active ? 0.12 : 0.18
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                rail.add(animation, forKey: key)
            }
        }
        CATransaction.commit()
    }

    func updateProgress(animated: Bool) {
        let fraction = slider.isEnabled && slider.maximumValue > 0 ? CGFloat(slider.value / slider.maximumValue) : 0
        let width = bounds.width * min(1, max(0, fraction))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let from = played.presentation()?.bounds.width ?? played.bounds.width
        played.anchorPoint = CGPoint(x: reversed ? 1 : 0, y: 0)
        played.position = CGPoint(x: reversed ? bounds.width : 0, y: 0)
        played.bounds = CGRect(x: 0, y: 0, width: width, height: Self.expandedHeight)
        if animated && !expanded && !UIAccessibility.isReduceMotionEnabled && abs(from - width) > 0.5 {
            let animation = CABasicAnimation(keyPath: "bounds.size.width")
            animation.fromValue = from
            animation.duration = 0.15
            played.add(animation, forKey: "progress")
        } else {
            played.removeAnimation(forKey: "progress")
        }
        CATransaction.commit()
    }

    @objc private func beginTrackingPosition() {
        pressing = true
        updateHeight()
        updateTrackingPosition()
    }
    @objc private func updateTrackingPosition() { updateProgress(animated: false) }
    @objc private func endTrackingPosition() {
        dragStartY = nil
        if lastPrecision != 1 { lastPrecision = 1; precisionChanged?(1) }
        pressing = false
        updateHeight()
        updateTrackingPosition()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        super.hitTest(point, with: event) == nil ? nil : self
    }

    @objc private func track(_ gesture: UILongPressGestureRecognizer) {
        guard isEnabled, bounds.width > 0 else { return }
        switch gesture.state {
        case .began, .changed, .ended:
            guard gesture.state == .began || pressing else { return }
            let point = gesture.location(in: self)
            if gesture.state == .began { dragStartY = point.y }
            // Cancel once and ignore the rest of this touch, even if the
            // finger crosses the rail again before lifting.
            if let dragStartY, dragStartY - point.y >= 64 {
                slider.sendActions(for: .touchCancel)
                return
            }
            // Integrate relative movement after landing. Changing precision at
            // the same x must never move the target or seek the underlying video.
            let lift = abs((dragStartY ?? point.y) - point.y)
            let precision = lift >= 44 ? 12 : lift >= 24 ? 4 : 1
            if precision != lastPrecision {
                lastPrecision = precision
                precisionChanged?(precision)
            }
            let fraction = min(1, max(0, (point.x - bounds.minX) / bounds.width))
            if gesture.state == .began {
                slider.value = Float(reversed ? 1 - fraction : fraction) * slider.maximumValue
            } else {
                let delta = (point.x - previousX) / bounds.width / CGFloat(precision)
                slider.value += Float(reversed ? -delta : delta) * slider.maximumValue
            }
            previousX = point.x
            slider.sendActions(for: gesture.state == .began ? .touchDown : gesture.state == .ended ? .touchUpInside : .valueChanged)
        case .cancelled, .failed:
            slider.sendActions(for: .touchCancel)
        default: break
        }
    }
}

private struct PlaybackTimelineSlider: UIViewRepresentable {
    let elapsed: Double
    let duration: Double
    let identifier: String
    let cacheProgress: VideoCacheProgress
    let visualOffsetY: CGFloat
    let gestureActive: Bool
    let animatesProgress: Bool
    let seek: (Double) -> Void
    let precision: (Int) -> Void
    let preview: (Double?) -> Void
    let interaction: (Bool) -> Void

    final class Coordinator: NSObject {
        var parent: PlaybackTimelineSlider
        var editing = false
        init(_ parent: PlaybackTimelineSlider) { self.parent = parent }
        @objc func began(_ slider: UISlider) {
            guard slider.isEnabled else { return }
            editing = true; parent.preview(Double(slider.value)); parent.interaction(true)
        }
        @objc func changed(_ slider: UISlider) {
            // UIKit can deliver a stale valueChanged after cancellation or
            // release. Only the explicit release of this drag can seek.
            guard editing, slider.isEnabled else { return }
            parent.preview(Double(slider.value))
        }
        @objc func ended(_ slider: UISlider) {
            guard editing else { return }
            editing = false
            if slider.isEnabled { parent.seek(Double(slider.value)) }
            parent.preview(nil); parent.interaction(false)
        }
        @objc func cancelled(_ slider: UISlider) {
            guard editing else { return }
            if slider.isEnabled {
                slider.setValue(Float(VideoPlaybackTime.normalized(parent.elapsed)), animated: false)
                (slider.superview as? PlaybackPositionControl)?.updateProgress(animated: false)
            }
            editing = false; parent.preview(nil); parent.interaction(false)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PlaybackPositionControl {
        let control = PlaybackPositionControl(frame: .zero)
        let slider = control.slider
        slider.adjusted = { [weak coordinator = context.coordinator] value in
            guard let coordinator, !coordinator.editing else { return }
            coordinator.parent.seek(Double(value))
            coordinator.parent.interaction(false)
        }
        slider.addTarget(context.coordinator, action: #selector(Coordinator.began(_:)), for: .touchDown)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.ended(_:)), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(context.coordinator, action: #selector(Coordinator.cancelled(_:)), for: .touchCancel)
        return control
    }
    func updateUIView(_ control: PlaybackPositionControl, context: Context) {
        let slider = control.slider
        control.visualOffsetY = visualOffsetY
        context.coordinator.parent = self
        slider.minimumValue = 0
        let seekable = VideoPlaybackTime.isValid(duration) && duration > 0
        let previousMaximum = slider.maximumValue
        slider.maximumValue = seekable ? Float(duration) : 1
        if !seekable && context.coordinator.editing {
            // The source changed mid-drag. Release the preview after the SwiftUI
            // update, without submitting the previous item's timestamp.
            DispatchQueue.main.async { [weak control] in
                guard let control, !control.isEnabled else { return }
                control.slider.sendActions(for: .touchCancel)
            }
        }
        slider.isEnabled = seekable
        control.isEnabled = slider.isEnabled
        control.precisionChanged = precision
        control.gestureActive = gestureActive
        control.cacheProgress = seekable ? cacheProgress : VideoCacheProgress()
        slider.accessibilityLabel = ToolText.text("position")
        slider.accessibilityIdentifier = identifier
        // UIKit can stop reporting isTracking before its final release action.
        // Keep the preview until that action commits or explicitly cancels it.
        guard !slider.isTracking, !context.coordinator.editing else { return }
        // Unknown duration is unavailable, never a fictitious one-second video.
        let value = slider.isEnabled ? Float(min(VideoPlaybackTime.normalized(elapsed), Double(slider.maximumValue))) : 0
        let difference = value - slider.value
        if difference != 0 || previousMaximum != slider.maximumValue {
            slider.setValue(value, animated: false)
            control.updateProgress(animated: animatesProgress && difference > 0 && difference < 2 && previousMaximum == slider.maximumValue)
        }
    }
    static func dismantleUIView(_ control: PlaybackPositionControl, coordinator: Coordinator) {
        if coordinator.editing { coordinator.cancelled(control.slider) }
    }
}

struct VideoPlaybackRecoveryNotice: View {
    let message: String
    let identifier: String
    var retry: (() -> Void)?
    var openOriginal: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle")
                .font(.title2.weight(.medium))
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
            if retry != nil || openOriginal != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 24) { actions }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 0) { actions }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier + ".recovery")
    }

    @ViewBuilder private var actions: some View {
        if let openOriginal {
            action(AppLocalization.string("web_video_history_open_original"), symbol: "safari", emphasized: true,
                   handler: openOriginal)
                .accessibilityIdentifier("media.history.error.open-original")
        }
        if let retry {
            action(ToolText.text("retry"), symbol: "arrow.clockwise", emphasized: openOriginal == nil, handler: retry)
                .accessibilityIdentifier(identifier + ".retry")
        }
    }

    private func action(_ title: String, symbol: String, emphasized: Bool, handler: @escaping () -> Void) -> some View {
        Button(action: handler) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(emphasized ? Color(red: 0.56, green: 0.78, blue: 1) : .white.opacity(0.85))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Status text gets its own row, outside the video/transport overlay stack.
struct VideoPlaybackStatus: View {
    let message: String
    let identifier: String
    var retry: (() -> Void)?
    var body: some View {
        HStack(spacing: 16) {
            Text(message).font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier(identifier)
            if let retry {
                Button(ToolText.text("retry"), action: retry)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier(identifier + ".retry")
            }
        }
    }
}
