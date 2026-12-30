import AVKit
import Combine
import WebKit
import SwiftUI
import UniformTypeIdentifiers

private struct NativeVideoHoldSpeedFeedback: View {
    @ObservedObject private var session = MediaSession.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack {
            if let rate = session.temporaryRateFeedback, session.pagePlayer != nil ? session.playing : session.player.rate > 0 {
                VideoPlaybackSpeedToast(rate: Double(rate))
                    .accessibilityIdentifier("media.video-hold-speed")
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: session.temporaryRateFeedback)
        .overlay {
            if let feedback = session.gestureFeedback, feedback.kind != .seek || session.seekPreview == nil {
                VideoGestureFeedbackView(feedback: feedback, identifier: "media.native.gesture.feedback")
            }
        }
        .allowsHitTesting(false)
    }
}

struct VideoOrientationErrorAlert: ViewModifier {
    @Binding var message: String?
    func body(content: Content) -> some View {
        content.alert(ToolText.text("error"), isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button(ToolText.text("done")) { message = nil }
        } message: { Text(message ?? "") }
    }
}

@MainActor enum VideoOrientation {
    static func fullscreenLandscape(video: Bool?, scene: UIWindowScene?) -> Bool {
        fullscreenLandscape(video: video, isPad: UIDevice.current.userInterfaceIdiom == .pad,
                            currentLandscape: scene?.interfaceOrientation.isLandscape == true)
    }
    static func fullscreenLandscape(video: Bool?, isPad: Bool, currentLandscape: Bool) -> Bool {
        isPad ? currentLandscape : (video ?? currentLandscape)
    }
    private struct Restoration {
        let id: UUID
        let orientation: UIInterfaceOrientation
        var awaitingHandoff: Bool
        let task: Task<Void, Never>
        weak var window: UIWindow?
        weak var controller: UIViewController?
        var onSourceLayout: (() -> Void)?
    }
    private static var restorations: [ObjectIdentifier: Restoration] = [:]

    static func owningController(of view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let current = responder {
            if let controller = current as? UIViewController {
                var owner = controller
                while let parent = owner.parent { owner = parent }
                return owner
            }
            responder = current.next
        }
        return nil
    }

    static func capture(in scene: UIWindowScene, sourceView: UIView? = nil) -> (UIInterfaceOrientation, UIWindow?, UIViewController?, Bool) {
        // A quick re-entry inherits the page's orientation, not the landscape
        // geometry left over from a fullscreen session on the same window.
        let key = ObjectIdentifier(scene)
        // AVKit can make its own window key before a WebKit message reaches us.
        let window = sourceView?.window ?? scene.keyWindow
        if let pending = restorations[key], let window, pending.window === window {
            restorations.removeValue(forKey: key)
            pending.task.cancel()
            pending.onSourceLayout?()
            return (pending.orientation, pending.window, pending.controller, true)
        }
        let orientation = scene.interfaceOrientation == .unknown ? UIInterfaceOrientation.portrait : scene.interfaceOrientation
        var responder: UIResponder? = sourceView
        var owner: UIViewController?
        while let current = responder {
            if let controller = current as? UIViewController {
                owner = controller
                while let parent = owner?.parent { owner = parent }
                break
            }
            responder = current.next
        }
        return (orientation, window, owner ?? topController(in: window), false)
    }

    static func waitForRestoration(in scene: UIWindowScene) async {
        await restorations[ObjectIdentifier(scene)]?.task.value
    }

    static func restoringOrientationMask(in window: UIWindow) -> UIInterfaceOrientationMask? {
        guard let scene = window.windowScene, let restoration = restorations[ObjectIdentifier(scene)],
              restoration.window === window, !restoration.awaitingHandoff else { return nil }
        return mask(for: restoration.orientation)
    }

    static func topController(in window: UIWindow?) -> UIViewController? {
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        return controller
    }

    static func isInForeground(_ scene: UIWindowScene) -> Bool {
        let state = scene.activationState
        return state == .foregroundActive || state == .foregroundInactive
    }

    static func restore(_ orientation: UIInterfaceOrientation, in scene: UIWindowScene,
                        sourceWindow: UIWindow?, sourceController: UIViewController?, handoff: Bool = false,
                        onSourceLayout: (() -> Void)? = nil) {
        let key = ObjectIdentifier(scene), id = UUID()
        var completion = onSourceLayout
        if let previous = restorations[key] {
            if let sourceWindow, previous.window === sourceWindow, let previousCompletion = previous.onSourceLayout {
                // A SwiftUI cover and its fullscreen player can both request
                // restoration. Keep the exit snapshot until the browser is ready.
                completion = { previousCompletion(); onSourceLayout?() }
            } else {
                previous.onSourceLayout?()
            }
            // The player and the SwiftUI cover often close on successive
            // frames. Don't restart a rotation already returning this window.
            if !handoff, !previous.awaitingHandoff, let sourceWindow, previous.window === sourceWindow,
               previous.orientation == orientation {
                restorations[key]?.onSourceLayout = completion
                return
            }
            previous.task.cancel()
        }
        let task = Task { @MainActor [weak scene, weak sourceWindow] in
            defer {
                if restorations[key]?.id == id {
                    restorations.removeValue(forKey: key)?.onSourceLayout?()
                }
            }
            // The replacement player consumes this restoration context. Give
            // its presentation a chance to mount before restoring the page.
            if handoff { do { try await Task.sleep(for: .milliseconds(500)) } catch { return } }
            var settled = 0
            var lastRequest = -10
            for attempt in 0..<120 {
                guard !Task.isCancelled, let scene, let sourceWindow else { break }
                let controller = topController(in: sourceWindow)
                // Never ask the dismissing AVKit/SwiftUI fullscreen controller
                // to rotate. SwiftUI can also remove the captured source cover
                // before this task runs, leaving a different browser host.
                let ready = isInForeground(scene)
                    && scene.keyWindow === sourceWindow && controller?.viewIfLoaded?.window === sourceWindow
                    && SharedVideoFullscreenHost.current(in: sourceWindow)?.screen == nil
                    && controller?.isBeingPresented == false
                    && controller?.isBeingDismissed == false
                    && controller?.transitionCoordinator == nil
                let mask = mask(for: orientation)
                if ready {
                    if lastRequest < 0 {
                        // Supersede a landscape request still in flight even
                        // when UIKit still has the player's orientation mask cached.
                        restorations[key]?.awaitingHandoff = false
                        lastRequest = attempt
                        request(mask, in: scene) { _ in }
                    }
                    if scene.interfaceOrientation == orientation,
                       (sourceWindow.bounds.width > sourceWindow.bounds.height) == orientation.isLandscape {
                        // UIKit publishes the target bounds before the window has
                        // stopped rotating. Revealing the browser now can map a
                        // tap on the toolbar to a different point on screen.
                        if restorations[key]?.onSourceLayout != nil,
                           sourceWindow.rootViewController?.transitionCoordinator == nil,
                           geometryHasSettled(sourceWindow.layer) {
                            finishSourceLayout(for: key, id: id)
                        }
                        settled += 1
                        if settled >= 20 { break }
                    } else {
                        settled = 0
                        if attempt - lastRequest >= 10 {
                            lastRequest = attempt
                            // UIKit can reject a request while its geometry is
                            // changing. Keep checking and retry after it settles.
                            request(mask, in: scene) { _ in }
                        }
                    }
                } else { settled = 0 }
                if attempt >= 18 {
                    // A window that refuses rotation must remain usable.
                    finishSourceLayout(for: key, id: id)
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        restorations[key] = Restoration(id: id, orientation: orientation, awaitingHandoff: handoff, task: task, window: sourceWindow,
                                        controller: sourceController, onSourceLayout: completion)
    }

    private static func geometryHasSettled(_ layer: CALayer) -> Bool {
        guard let visible = layer.presentation() else { return true }
        return visible.bounds == layer.bounds && visible.position == layer.position
            && CATransform3DEqualToTransform(visible.transform, layer.transform)
    }

    private static func finishSourceLayout(for key: ObjectIdentifier, id: UUID) {
        guard let restoration = restorations[key], restoration.id == id,
              let completion = restoration.onSourceLayout else { return }
        restorations[key]?.onSourceLayout = nil
        restoration.window?.layoutIfNeeded()
        completion()
    }

    static func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return .portrait
        }
    }

    static func landscapeMask(device: UIDeviceOrientation, interface: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
        // UIKit's interface and physical-device landscape names are reversed.
        switch device {
        case .landscapeLeft: return .landscapeRight
        case .landscapeRight: return .landscapeLeft
        default:
            if interface == .landscapeLeft { return .landscapeLeft }
            if interface == .landscapeRight { return .landscapeRight }
            return .landscape
        }
    }

    static func landscapePresentation(in scene: UIWindowScene?) -> UIInterfaceOrientation {
        let mask = landscapeMask(device: UIDevice.current.orientation, interface: scene?.interfaceOrientation ?? .unknown)
        return mask == .landscapeLeft ? .landscapeLeft : .landscapeRight
    }

    static func request(_ orientations: UIInterfaceOrientationMask, in scene: UIWindowScene?,
                        onError: @escaping (Error) -> Void) {
        guard let scene else { onError(CocoaError(.featureUnsupported)); return }
        for window in scene.windows {
            var controller = window.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations), errorHandler: onError)
    }
}

struct LandscapeMotionDetector {
    private var candidate: UIDeviceOrientation?
    private var since: TimeInterval = 0

    mutating func direction(gravityX: Double, gravityY: Double, at time: TimeInterval) -> UIDeviceOrientation? {
        // Only follow a deliberate sideways hold. A flat or portrait device
        // leaves the last landscape side in place.
        guard abs(gravityX) >= 0.62, abs(gravityX) > abs(gravityY) * 1.25 else {
            candidate = nil
            return nil
        }
        let next: UIDeviceOrientation = gravityX < 0 ? .landscapeLeft : .landscapeRight
        if candidate != next {
            candidate = next
            since = time
        }
        return time - since >= 0.12 ? next : nil
    }
}

/// A fullscreen session may originate from any frame, but only that session
/// can rotate and restore its owning window. A failed entry never rotates.
@MainActor final class WebVideoFullscreenOrientation {
    private var token: String?
    private weak var scene: UIWindowScene?
    private weak var sourceWindow: UIWindow?
    private weak var sourceController: UIViewController?
    private var original: UIInterfaceOrientation = .portrait
    private(set) var prefersLandscape = true
    private var nativeWebKit = false
    private(set) var handingOff = false
    private var began = false
    private var inheritedRestoration = false
    private var transition: Task<Void, Never>?
    private var tracksDeviceOrientation = false
    private var orientationObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var deactivationObserver: NSObjectProtocol?
    private var motionObservation: UUID?
    private var motionDetector = LandscapeMotionDetector()
    private var lastLandscapeDirection: UIDeviceOrientation?
    private var orientationError: ((Error) -> Void)?
    var setReversedLandscape: ((Bool) -> Void)?
    private weak var explicitFullscreenController: UIViewController?
    private weak var fullscreenController: UIViewController?
    private weak var fullscreenWindow: UIWindow?
    private let deviceOrientation: @MainActor () -> UIDeviceOrientation
    private let followsDeviceMotion: Bool
    private let requestOrientation: @MainActor (UIInterfaceOrientationMask, UIWindowScene) -> Void

    init(deviceOrientation: @escaping @MainActor () -> UIDeviceOrientation = { UIDevice.current.orientation },
         followsDeviceMotion: Bool = false,
         requestOrientation: @escaping @MainActor (UIInterfaceOrientationMask, UIWindowScene) -> Void = {
             VideoOrientation.request($0, in: $1) { _ in }
         }) {
        self.deviceOrientation = deviceOrientation
        self.followsDeviceMotion = followsDeviceMotion
        self.requestOrientation = requestOrientation
    }

    func prepare(token: String, scene: UIWindowScene, prefersLandscape: Bool,
                 nativeWebKit: Bool = false, sourceView: UIView? = nil) {
        guard self.token == nil else { return }
        transition?.cancel()
        self.token = token
        self.scene = scene
        (original, sourceWindow, sourceController, inheritedRestoration) = VideoOrientation.capture(in: scene, sourceView: sourceView)
        self.prefersLandscape = prefersLandscape
        self.nativeWebKit = nativeWebKit
        handingOff = false
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        tracksDeviceOrientation = true
        began = false
    }

    func handOff() {
        handingOff = true
        stopTracking()
    }

    func stopTracking() {
        transition?.cancel()
        transition = nil
        if let orientationObserver { NotificationCenter.default.removeObserver(orientationObserver) }
        orientationObserver = nil
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }
        deactivationObserver = nil
        stopMotionTracking()
        lastLandscapeDirection = nil
    }
    func rebaseSource(on view: UIView) {
        guard let scene, view.window?.windowScene === scene else { return }
        // Document fullscreen temporarily reparents WKWebView. Restore to the
        // browser controller it returns to, not the dismissed WebKit host.
        let owner = VideoOrientation.capture(in: scene, sourceView: view)
        sourceWindow = owner.1; sourceController = owner.2
    }
    func setFullscreenOrientation(_ landscape: Bool, in scene: UIWindowScene, sourceView: UIView?, fullscreenController: UIViewController? = nil, onError: @escaping (Error) -> Void) {
        if token == nil { prepare(token: "native-tools", scene: scene, prefersLandscape: landscape, nativeWebKit: true, sourceView: sourceView) }
        stopTracking()
        self.fullscreenController = nil; fullscreenWindow = nil
        prefersLandscape = landscape; began = false
        if let token { begin(token: token, controller: fullscreenController, requestPortrait: !landscape, onError: onError) }
    }

    func begin(token: String, controller: UIViewController? = nil, requestPortrait: Bool = false,
               initialLandscapeDirection: UIInterfaceOrientation? = nil,
               onError: @escaping (Error) -> Void) {
        guard self.token == token, !began else { return }
        began = true
        explicitFullscreenController = controller
        orientationError = onError
        guard prefersLandscape || requestPortrait else { return }
        if prefersLandscape {
            let initial = deviceOrientation()
            lastLandscapeDirection = initial.isLandscape ? initial : nil
            orientationObserver = NotificationCenter.default.addObserver(
                forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.token == token else { return }
                    self.followLandscapeDirection(self.deviceOrientation())
                }
            }
            if followsDeviceMotion {
                deactivationObserver = NotificationCenter.default.addObserver(
                    forName: UIScene.willDeactivateNotification, object: scene, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.token == token, self.scene?.activationState != .foregroundActive else { return }
                        self.transition?.cancel()
                        self.transition = nil
                        self.stopMotionTracking()
                    }
                }
                startMotionTracking()
            }
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: scene, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.token == token, self.began, self.activationObserver != nil, !self.handingOff,
                      let scene = self.scene, VideoOrientation.isInForeground(scene) else { return }
                if self.prefersLandscape {
                    let direction = self.deviceOrientation()
                    if direction.isLandscape { self.lastLandscapeDirection = direction }
                    self.startMotionTracking()
                }
                self.alignFullscreen(token: token, deviceDirection: self.lastLandscapeDirection)
            }
        }
        alignFullscreen(token: token, deviceDirection: lastLandscapeDirection, initialLandscapeDirection: initialLandscapeDirection)
    }

    private func startMotionTracking() {
        guard followsDeviceMotion, UIDevice.current.userInterfaceIdiom == .phone, motionObservation == nil,
              scene?.activationState == .foregroundActive else { return }
        motionObservation = DeviceMotionSource.shared.observe(interval: 0.05) { [weak self] motion in
            guard let self, self.motionObservation != nil, self.scene?.activationState == .foregroundActive else { return }
            self.receiveLandscapeGravity(x: motion.gravity.x, y: motion.gravity.y, at: motion.timestamp)
        }
    }

    private func stopMotionTracking() {
        if let motionObservation { DeviceMotionSource.shared.remove(motionObservation) }
        motionObservation = nil
        motionDetector = LandscapeMotionDetector()
    }

    func receiveLandscapeGravity(x: Double, y: Double, at time: TimeInterval) {
        guard let direction = motionDetector.direction(gravityX: x, gravityY: y, at: time) else { return }
        followLandscapeDirection(direction)
    }

    private func followLandscapeDirection(_ direction: UIDeviceOrientation) {
        guard let token, began, orientationObserver != nil, !handingOff, direction.isLandscape,
              lastLandscapeDirection != direction else { return }
        lastLandscapeDirection = direction
        alignFullscreen(token: token, deviceDirection: direction)
    }

    private func alignFullscreen(token: String, deviceDirection: UIDeviceOrientation? = nil,
                                 initialLandscapeDirection: UIInterfaceOrientation? = nil) {
        transition?.cancel()
        transition = Task { @MainActor [weak self] in
            // AVKit's video transform outlives the controller presentation
            // transition. Rotate its settled scene once, without invalidating
            // every browser and overlay controller during native entry.
            if self?.nativeWebKit == true {
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            }
            // WebKit reports begin before AVKit finishes presenting. During
            // that transition AVKit temporarily supports portrait only. Wait
            // for the fullscreen controller's actual supported orientations.
            let direction = deviceDirection ?? self?.deviceOrientation() ?? .unknown
            var lastRequest = -5
            var lastTarget: UIInterfaceOrientationMask?
            for attempt in 0..<60 {
                guard !Task.isCancelled, let self, self.token == token, !self.handingOff,
                      let scene = self.scene else { return }
                let window = self.explicitFullscreenController?.viewIfLoaded?.window ?? scene.keyWindow
                var controller = self.explicitFullscreenController ?? window?.rootViewController
                if self.explicitFullscreenController == nil {
                    while let presented = controller?.presentedViewController { controller = presented }
                }
                let fullscreenPresented = window !== self.sourceWindow
                    || controller !== self.sourceController
                let allowed: UIInterfaceOrientationMask = self.prefersLandscape ? .landscape : .portrait
                if VideoOrientation.isInForeground(scene), fullscreenPresented, let window, let controller,
                   (self.fullscreenController == nil || (controller === self.fullscreenController && window === self.fullscreenWindow)),
                   !controller.isBeingPresented, !controller.isBeingDismissed, controller.transitionCoordinator == nil,
                   !controller.supportedInterfaceOrientations.intersection(allowed).isEmpty {
                    self.fullscreenController = controller; self.fullscreenWindow = window
                    let preferred: UIInterfaceOrientationMask
                    if self.prefersLandscape, let initialLandscapeDirection {
                        preferred = VideoOrientation.mask(for: initialLandscapeDirection)
                    } else {
                        preferred = self.prefersLandscape
                            ? VideoOrientation.landscapeMask(device: direction, interface: scene.interfaceOrientation)
                            : .portrait
                    }
                    // If this fullscreen controller supports only one side,
                    // retain its supported landscape rather than failing entry.
                    let supported = preferred.intersection(controller.supportedInterfaceOrientations)
                    let target = supported.isEmpty ? allowed.intersection(controller.supportedInterfaceOrientations) : supported
                    lastTarget = target
                    if scene.interfaceOrientation != .unknown,
                       target.contains(VideoOrientation.mask(for: scene.interfaceOrientation)) {
                        self.setReversedLandscape?(false)
                        return
                    }
                    if attempt - lastRequest >= 5 {
                        lastRequest = attempt
                        // UIKit can reject or defer a request while scene geometry settles.
                        if self.nativeWebKit {
                            scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { _ in }
                        } else {
                            self.requestOrientation(target, scene)
                        }
                    }
                    if attempt >= 14, self.setReversedLandscape != nil, scene.interfaceOrientation.isLandscape,
                       target == .landscapeLeft || target == .landscapeRight { break }
                }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            // Do not rotate the underlying page if presentation never finishes.
            guard let scene = self?.scene, VideoOrientation.isInForeground(scene),
                  !Task.isCancelled, self?.token == token, self?.handingOff == false,
                  lastRequest >= 0 || self?.explicitFullscreenController != nil else { return }
            if let target = lastTarget, target == .landscapeLeft || target == .landscapeRight,
               scene.interfaceOrientation.isLandscape, !target.contains(VideoOrientation.mask(for: scene.interfaceOrientation)),
               let setReversedLandscape = self?.setReversedLandscape {
                setReversedLandscape(true)
                // A late UIKit geometry update already rotated the canvas.
                // Keep watching until it settles, the user turns again, or the session ends.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                    guard self?.token == token else { return }
                    if target.contains(VideoOrientation.mask(for: scene.interfaceOrientation)) {
                        setReversedLandscape(false)
                        return
                    }
                }
            } else {
                self?.orientationError?(CocoaError(.featureUnsupported))
            }
        }
    }

    func nativeFullscreenEnded() {
        if nativeWebKit, !handingOff { end() }
    }

    var sourceOrientationMask: UIInterfaceOrientationMask { VideoOrientation.mask(for: original) }

    func isSourceOrientationRestored(in window: UIWindow) -> Bool {
        window.windowScene?.interfaceOrientation == original
            && (window.bounds.width > window.bounds.height) == original.isLandscape
    }

    func end(token: String? = nil, handoff: Bool = false, restorePreparedPresentation: Bool = false,
             preferPortrait: Bool = false, onSourceLayout: (() -> Void)? = nil) {
        guard self.token != nil, token == nil || self.token == token else { onSourceLayout?(); return }
        stopTracking()
        orientationError = nil
        fullscreenController = nil; fullscreenWindow = nil; explicitFullscreenController = nil
        if tracksDeviceOrientation { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        tracksDeviceOrientation = false
        let scene = scene, source = sourceWindow, controller = sourceController, orientation = original,
            restore = began || inheritedRestoration || handingOff || restorePreparedPresentation
        self.token = nil
        self.scene = nil
        self.sourceWindow = nil
        self.sourceController = nil
        began = false
        inheritedRestoration = false
        handingOff = false
        guard restore, let scene else { onSourceLayout?(); return }
        let target: UIInterfaceOrientation = preferPortrait && scene.traitCollection.userInterfaceIdiom == .phone
            ? .portrait : orientation
        VideoOrientation.restore(target, in: scene, sourceWindow: source, sourceController: controller,
                                 handoff: handoff, onSourceLayout: onSourceLayout)
    }

    deinit {
        transition?.cancel()
        if let orientationObserver { NotificationCenter.default.removeObserver(orientationObserver) }
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }
        if let motionObservation { Task { @MainActor in DeviceMotionSource.shared.remove(motionObservation) } }
        if tracksDeviceOrientation {
            Task { @MainActor in UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        }
    }
}

/// Phone and rotation arrow, matching the inline web player control.
struct LandscapePlaybackIcon: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 24
            context.scaleBy(x: scale, y: scale)
            var phone = Path(roundedRect: CGRect(x: 3, y: 3, width: 10, height: 18), cornerRadius: 2.5)
            phone.move(to: CGPoint(x: 6.5, y: 6)); phone.addLine(to: CGPoint(x: 9.5, y: 6))
            phone.addEllipse(in: CGRect(x: 7.1, y: 16.6, width: 1.8, height: 1.8))
            phone.move(to: CGPoint(x: 16, y: 12)); phone.addLine(to: CGPoint(x: 18.5, y: 12))
            phone.addQuadCurve(to: CGPoint(x: 21, y: 14.5), control: CGPoint(x: 21, y: 12))
            phone.addLine(to: CGPoint(x: 21, y: 18.5))
            phone.addQuadCurve(to: CGPoint(x: 18.5, y: 21), control: CGPoint(x: 21, y: 21))
            phone.addLine(to: CGPoint(x: 16, y: 21))
            phone.move(to: CGPoint(x: 16, y: 3))
            phone.addCurve(to: CGPoint(x: 21, y: 9), control1: CGPoint(x: 19, y: 3.5), control2: CGPoint(x: 20.5, y: 6))
            phone.move(to: CGPoint(x: 18, y: 8)); phone.addLine(to: CGPoint(x: 21, y: 9))
            phone.addLine(to: CGPoint(x: 21.5, y: 6))
            context.stroke(phone, with: .foreground, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
        }.frame(width: 24, height: 24).accessibilityHidden(true)
    }
}

/// A mounted control uses its own scene, including when another iPad window is open.
private struct VideoRotationButton: UIViewRepresentable {
    final class Button: UIButton {
        override func layoutSubviews() {
            super.layoutSubviews()
            let landscape = window?.windowScene?.interfaceOrientation.isLandscape == true
            accessibilityLabel = ToolText.text(landscape ? "media_portrait" : "media_landscape")
            setImage(UIImage(systemName: landscape ? "iphone" : "iphone.landscape"), for: .normal)
        }
        @objc func rotateVideo() {
            guard let scene = window?.windowScene else { return }
            VideoOrientation.request(scene.interfaceOrientation.isLandscape ? .portrait : .landscape, in: scene) {
                MediaSession.shared.error = $0.localizedDescription
            }
        }
    }
    func makeUIView(context: Context) -> Button {
        let button = Button(type: .system)
        button.setImage(UIImage(systemName: "iphone.landscape"), for: .normal)
        button.tintColor = .white
        button.accessibilityIdentifier = "media.rotate"
        button.addTarget(button, action: #selector(Button.rotateVideo), for: .touchUpInside)
        return button
    }
    func updateUIView(_ view: Button, context: Context) { view.setNeedsLayout() }
}

/// Capture the playback page's window before presenting the fullscreen cover.
@MainActor final class VideoPlaybackWindow {
    weak var window: UIWindow?
}

struct VideoPlaybackWindowReader: UIViewRepresentable {
    let context: VideoPlaybackWindow
    final class Host: UIView {
        var context: VideoPlaybackWindow?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { context?.window = window }
        }
    }
    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.context = self.context
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Host, context: Context) {}
}

/// Present AVKit itself rather than embedding it inside a SwiftUI fullscreen
/// cover. AVKit owns the close button and the visibility of every native control.
private struct SessionPlayerController: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onDismiss: () -> Void
    var options: FileVideoOptions?
    var videoLandscape: Bool?

    func makeCoordinator() -> Presenter { Presenter() }
    func makeUIViewController(context: Context) -> Host {
        let host = Host()
        host.onReady = { [weak host, weak presenter = context.coordinator] in
            guard let host else { return }; presenter?.synchronize(host)
        }
        return host
    }
    func updateUIViewController(_ host: Host, context: Context) {
        context.coordinator.selection = $isPresented
        context.coordinator.onDismiss = onDismiss
        context.coordinator.options = options
        context.coordinator.videoLandscape = videoLandscape
        #if SOULO_ACCEPTANCE
        NSLog("[SouloEpisodeSource] native options %@", options?.playlist?.selectedSourceID ?? "none")
        #endif
        context.coordinator.synchronize(host)
    }
    static func dismantleUIViewController(_ host: Host, coordinator: Presenter) { coordinator.dismiss() }
    final class Host: UIViewController {
        var onReady: (() -> Void)?
        final class Anchor: UIView {
            var ready: (() -> Void)?
            override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { ready?() } }
        }
        override func loadView() {
            let anchor = Anchor(); anchor.ready = { [weak self] in self?.onReady?() }; view = anchor
        }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); onReady?() }
    }
    @MainActor final class Presenter {
        var selection: Binding<Bool>?
        var onDismiss: (() -> Void)?
        var options: FileVideoOptions?
        var videoLandscape: Bool?
        private let ownerID = UUID()
        private var sharedHost: SharedVideoFullscreenHost?
        private var presentedOptions: FileVideoOptions?
        private var presentationRetry: Task<Void, Never>?
        func synchronize(_ host: Host) {
            guard selection?.wrappedValue == true else { dismiss(); return }
            let landscape = options?.initialFullscreenLandscape ?? videoLandscape
            if let sharedHost, sharedHost.owner == ownerID {
                sharedHost.resolveVideoOrientation(owner: ownerID, landscape: landscape)
                if presentedOptions != options { sharedHost.update(owner: ownerID, content: AnyView(content())); presentedOptions = options }
                return
            }
            guard let window = SharedVideoFullscreenHost.window(for: host) else { return }
            sharedHost = SharedVideoFullscreenHost.present(owner: ownerID, in: window, content: AnyView(content()),
                identifier: "media.fullscreen.player",
                landscape: landscape,
                handoffLoadingOrientation: options?.handoffLoadingOrientation,
                isFirstFrameReady: {
                    let session = MediaSession.shared
                    return session.pictureInPicture.surface?.playerLayer.isReadyForDisplay == true
                        || session.error != nil
                },
                onClose: { [weak self] reason in self?.finish(reason: reason) })
            if sharedHost == nil {
                if presentationRetry == nil {
                    presentationRetry = Task { @MainActor [weak self, weak host] in
                        do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                        self?.presentationRetry = nil
                        if let host { self?.synchronize(host) }
                    }
                }
                return
            }
            presentedOptions = options
        }
        private func content() -> NativeFullscreenContent {
            var actions = options
            if let original = options {
                if let playlist = original.playlist {
                    var value = playlist
                    value.select = { id in
                        guard id != playlist.selectedID else { return }
                        original.fullscreenChanged?(true)
                        playlist.select(id)
                    }
                    actions?.playlist = value
                }
            }
            return NativeFullscreenContent(options: actions, close: { [weak self] in
                guard let self else { return }; self.sharedHost?.dismiss(owner: self.ownerID, reason: .closePlayback)
            }, exitFullscreen: { [weak self] reason in
                guard let self else { return }; self.sharedHost?.dismiss(owner: self.ownerID, reason: reason)
            })
        }
        func dismiss() {
            presentationRetry?.cancel(); presentationRetry = nil
            sharedHost?.release(owner: ownerID)
        }
        private func finish(reason: VideoFullscreenDismissal) {
            sharedHost = nil; presentedOptions = nil
            MediaSession.shared.endTemporaryRate()
            options?.fullscreenChanged?(false)
            selection?.wrappedValue = false; onDismiss?()
            if reason != .audioMode, reason == .closePlayback || options?.fullscreenOnly == true {
                options?.closePlayback?(reason)
            }
        }
    }
}

private struct NativeFullscreenContent: View {
    var options: FileVideoOptions?
    let close: () -> Void
    let exitFullscreen: (VideoFullscreenDismissal) -> Void
    @ObservedObject private var session = MediaSession.shared
    @ObservedObject private var pip = MediaSession.shared.pictureInPicture
    @StateObject private var controls = VideoControlsVisibility()
    @StateObject private var frameCapture = FullscreenFrameOutput()
    @State private var retryTask: Task<Void, Never>?
    @State private var automaticRetryURL: URL?
    private var waitingForPlayback: Bool {
        retryTask != nil || session.showsPlaybackWait || (session.isPlaybackRequested && session.error == nil
            && !session.defersSeekSpinner && session.webMediaContext?.resource.kind == .video
            && session.pictureInPicture.surface?.playerLayer.isReadyForDisplay != true)
    }

    private func retryPlayback(automatic: Bool = false) {
        guard retryTask == nil, let source = session.playbackTransferSource(), let url = session.url else { return }
        let title = session.title, page = session.pageURL, reservation = session.reservePreparation()
        let intent = session.playbackIntentRevision
        retryTask = Task { @MainActor in
            defer { retryTask = nil }
            let retrySource: DownloadPlaybackSource
            if !automatic, let context = source.webMediaContext {
                let asset = await WebResourceMediaService.asset(for: context.resource, webView: source.webView, cacheForPlayback: true)
                let fresh = DownloadPlaybackSource(asset: asset, pageURL: source.pageURL, webView: source.webView,
                    persistPosition: source.persistsPosition, downloadAsset: source.downloadAsset)
                fresh.resourceLease = source.resourceLease; fresh.webMediaContext = context
                retrySource = fresh
            } else {
                // Recreate the player item without depending on the originating
                // web page or refreshing credentials for an in-flight stream.
                retrySource = source
            }
            guard !Task.isCancelled, session.ownsPreparation(reservation),
                  !automatic || (session.playbackIntentRevision == intent && session.isPlaybackRequested && session.playbackStalled) else { return }
            let position = session.duration > 0 ? session.elapsed : nil
            session.open(url: url, title: title, pageURL: page, asset: retrySource.asset, webView: source.webView,
                reservation: reservation, persistPosition: source.persistsPosition, downloadSource: retrySource,
                startAt: position, autoplay: true, initialRate: session.rate)
        }
    }
    @State private var audioGroup: AVMediaSelectionGroup?
    @State private var subtitleGroup: AVMediaSelectionGroup?
    @State private var selectedAudio: Int?
    @State private var selectedSubtitle: Int?

    var body: some View {
        MediaPlaybackSurface(fullscreen: true)
            .overlay { NativeVideoHoldSpeedFeedback() }
            .modifier(VideoFullscreenChrome(visibility: controls, title: session.title,
                elapsed: session.elapsed, duration: session.duration, gestureTime: session.seekPreview, rate: session.rate,
                playing: session.playing || (session.defersSeekSpinner && session.isPlaybackRequested), buffering: waitingForPlayback,
                error: retryTask == nil ? (session.error ?? session.startupWarning ?? (session.playbackStalled ? ToolText.text("media_playback_stalled") : nil)) : nil,
                identifier: "media.native", closeIdentifier: "media.fullscreen.close", options: options, videoLoading: session.videoLoading,
                cacheProgress: session.videoCacheProgress, retry: { retryPlayback() }, subtitlePlayer: session.player,
                captionURL: session.url,
                close: close, exitFullscreen: exitFullscreen, captureFrame: { clip in
                    if clip == nil { session.pause() }
                    return try await session.captureFrame(from: frameCapture.output, clip: clip)
                }, toggle: session.toggle, seek: session.seek, setRate: { _ = session.setRate($0) },
                holdBegan: session.beginTemporaryRate, holdEnded: session.endTemporaryRate) {
                    if let audioGroup {
                        trackMenu(audioGroup, title: ToolText.text("media_audio_tracks"), symbol: "waveform", selected: $selectedAudio)
                    }
                    if let subtitleGroup {
                        trackMenu(subtitleGroup, title: ToolText.text("media_subtitles"), symbol: "captions.bubble", selected: $selectedSubtitle)
                    }
                    Toggle(isOn: $session.loop) {
                        FullscreenVideoMenuLabel(title: ToolText.text("loop"), symbol: "repeat.1")
                    }
                    Toggle(isOn: $session.mirrored) {
                        FullscreenVideoMenuLabel(title: ToolText.text("media_mirror"), symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                })
        .onAppear {
            frameCapture.attach(to: session.player.currentItem)
            session.fullscreenFrameOutput = frameCapture
        }
        .onReceive(session.player.publisher(for: \.currentItem)) { item in frameCapture.attach(to: item) }
        .onDisappear {
            if session.fullscreenFrameOutput === frameCapture { session.fullscreenFrameOutput = nil }
            frameCapture.attach(to: nil)
        }
        .onCompatibleChange(of: session.playbackStalled) { _, stalled in
            guard stalled, session.isPlaybackRequested, options?.playlist?.resolvingID == nil,
                  let url = session.url, automaticRetryURL != url else { return }
            automaticRetryURL = url
            retryPlayback(automatic: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if session.webMediaContext != nil { automaticRetryURL = nil }
        }
        .onDisappear { retryTask?.cancel() }
        .onCompatibleChange(of: pip.active) { _, active in if active { close() } }
        .task(id: session.player.currentItem.map(ObjectIdentifier.init)) {
            audioGroup = nil; subtitleGroup = nil; selectedAudio = nil; selectedSubtitle = nil
            guard let item = session.player.currentItem else { return }
            let audio = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            let subtitles = try? await item.asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled, session.player.currentItem === item else { return }
            audioGroup = audio; subtitleGroup = subtitles
            if let audio { selectedAudio = audio.options.firstIndex { item.currentMediaSelection.selectedMediaOption(in: audio)?.isEqual($0) == true } }
            if let subtitles { selectedSubtitle = subtitles.options.firstIndex { item.currentMediaSelection.selectedMediaOption(in: subtitles)?.isEqual($0) == true } }
        }
    }
    private func trackMenu(_ group: AVMediaSelectionGroup, title: String, symbol: String, selected: Binding<Int?>) -> some View {
        Menu {
            if group.allowsEmptySelection {
                Button {
                    session.player.currentItem?.select(nil, in: group); selected.wrappedValue = nil; controls.show()
                } label: {
                    if selected.wrappedValue == nil { Label(ToolText.text("media_track_off"), systemImage: "checkmark") }
                    else { Text(ToolText.text("media_track_off")) }
                }
            }
            ForEach(group.options.indices, id: \.self) { index in
                Button {
                    session.player.currentItem?.select(group.options[index], in: group)
                    selected.wrappedValue = index; controls.show()
                } label: {
                    if selected.wrappedValue == index { Label(group.options[index].displayName, systemImage: "checkmark") }
                    else { Text(group.options[index].displayName) }
                }
            }
        } label: { FullscreenVideoMenuLabel(title: title, symbol: symbol) }
    }
}

struct MediaControls: View {
    @ObservedObject var session = MediaSession.shared
    @ObservedObject private var pip = MediaSession.shared.pictureInPicture
    var fullScreen: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 20) {
            if session.hasVideo {
                HStack {
                    if pip.supported {
                    Button { pip.toggle() } label: {
                        Label(ToolText.text("media_pip"), systemImage: pip.active ? "pip.exit" : VideoPlayerSymbols.mini)
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                    .disabled(pip.launching)
                    .accessibilityIdentifier("media.picture-in-picture")
                    .accessibilityHint(ToolText.text("media_pip_hint"))
                    }
                    Spacer()
                    AirPlayRoutePicker().frame(width: 44, height: 44)
                    if let fullScreen {
                        Button(action: fullScreen) {
                            Group {
                                if session.videoIsLandscape {
                                    LandscapePlaybackIcon()
                                } else {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                }
                            }
                            .frame(width: 44, height: 44)
                        }
                        .disabled(pip.active)
                        .accessibilityLabel(ToolText.text(session.videoIsLandscape ? "media_landscape" : "media_fullscreen"))
                        .accessibilityIdentifier("media.fullscreen")
                    }
                }
                .foregroundStyle(.primary)
                .buttonStyle(.borderless)
            }
            if session.duration > 0 {
                HStack {
                    Text(clock(session.elapsed))
                    Spacer()
                    Text(clock(session.duration))
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                AppSlider(
                    value: Binding(get: { session.elapsed }, set: { session.seek($0) }),
                    in: 0...max(1, session.duration)
                )
                .accessibilityLabel(ToolText.text("position"))
            }
            HStack(spacing: 4) {
                Button {
                    session.seek(session.elapsed - 15)
                } label: {
                    CompactIconLabel(systemImage: "gobackward.15")
                }
                Button {
                    session.toggle()
                } label: {
                    Image(systemName: session.playing ? "pause.fill" : "play.fill").font(.title).frame(
                        width: 44, height: 44)
                }
                Button {
                    session.seek(session.elapsed + 15)
                } label: {
                    CompactIconLabel(systemImage: "goforward.15")
                }
                Spacer()
                Button {
                    session.loop.toggle()
                } label: {
                    CompactIconLabel(systemImage: "repeat.1", emphasized: session.loop)
                }
                .accessibilityLabel(ToolText.text("loop"))
                Menu {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 2, 4, 8, 16], id: \.self) { value in
                        Button("\(value.formatted())×") { session.setRate(Float(value)) }
                    }
                    ControlGroup {
                        Button("−0.1") { session.setRate(max(0.5, session.rate - 0.1)) }
                        Button("+0.1") { session.setRate(min(16, session.rate + 0.1)) }
                    }
                } label: {
                    Text("\(session.rate.formatted())×").monospacedDigit().frame(minWidth: 44, minHeight: 44)
                }
            }
            .buttonStyle(.borderless)
            .frame(minHeight: 44)
            if let error = session.error ?? session.startupWarning {
                Text(error).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.padding()
    }
    private func clock(_ value: Double) -> String {
        let seconds = VideoPlaybackTime.wholeSeconds(value)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// File/download entry points use the same fullscreen host and controls as
/// webpage playback, without exposing a compact player between orientations.
struct FullscreenMediaPlaybackContent: View {
    @Environment(\.dismiss) private var dismiss
    var resumesExistingSession = false
    @ObservedObject private var session = MediaSession.shared
    var body: some View {
        MediaPlaybackContent(restoredSoulo: session.soulo, initialFullscreen: true, fullscreenOnly: true,
            initialSystemPlayer: resumesExistingSession && session.soulo == nil, onFullscreenClose: { dismiss() })
            .toolbar(.hidden, for: .navigationBar)
    }
}

struct MediaPlayerPage: View {
    @ObservedObject var session = MediaSession.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Group {
            if session.isVideoAudioMode, let url = session.url {
                MusicPlaybackView(url: url, title: session.title)
            } else if let context = session.webMediaContext {
                WebResourceMediaPlayerView(resource: context.resource, pageURL: context.pageURL,
                    sourceWebView: context.sourceWebView,
                    assetProvider: { await WebResourceMediaService.asset(for: context.resource, webView: context.sourceWebView, cacheForPlayback: true) },
                    downloadAction: { try? await WebResourceDownloadService.shared.download(context.resource,
                        pageURL: context.resource.sourcePageURL ?? context.pageURL, webView: context.sourceWebView) },
                    souloStartAt: session.elapsed, souloPlaying: session.isPlaybackRequested, episodeList: context.episodeList,
                    restoredContext: context, embedded: true)
            } else if let url = session.url, url.isFileURL {
                FileMediaPlaybackView(url: url, initialSystemPlayer: session.soulo == nil)
            } else if let url = session.url, session.isAudioPlayback {
                MusicPlaybackView(url: url, title: session.title)
            } else if let playback = session.soulo, let source = playback.sourceURL {
                MatroskaPlayerView(url: source, title: session.title, options: restoredOptions, startsFullscreen: true)
            } else { FullscreenMediaPlaybackContent(resumesExistingSession: true) }
        }
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
    }
    private var restoredOptions: FileVideoOptions {
        var result = FileVideoOptions(usesSystem: false, systemAvailable: session.souloSystemAvailable)
        result.shareURL = session.url
        result.closePlayback = { _ in dismiss() }
        result.fullscreenOnly = true
        if session.hasVideo, session.pictureInPicture.supported {
            result.requestPictureInPicture = { _, _ in session.restoreSystemFromSoulo(pictureInPicture: true) }
        }
        return result
    }
}

enum MiniPlayerDocking {
    static let rowHeight: CGFloat = 58
    static func shouldDock(center: CGFloat, width: CGFloat) -> Bool { center < 48 || center > width - 48 }
    static func videoHeight(width: CGFloat, availableHeight: CGFloat, landscape: Bool?) -> CGFloat {
        // Unknown dimensions are common before the first frame. Match the regular
        // movie layout until the decoder (or the source page) identifies a portrait video.
        min(width * (landscape == false ? 1 : 9.0 / 16), max(0, availableHeight - 100))
    }

    static func verticalPosition(offset: CGFloat?, height: CGFloat, videoHeight: CGFloat = 0,
                                 originY: CGFloat = 0, translation: CGFloat = 0) -> CGFloat {
        // Anchor the compact bar by its center and the bare video by its bottom.
        let minimum = videoHeight > 0 ? videoHeight - originY : 40
        let maximum = max(minimum, height - 100)
        // Start inside the host's safe area. A drag can still reach the screen edge.
        let initial = videoHeight > 0 ? videoHeight : height - 140
        let resting = min(max(minimum, offset.map { height - 140 + $0 } ?? initial), maximum)
        return min(max(minimum, resting + translation), maximum)
    }

    static func seekTarget(current: Double, duration: Double, translation: CGFloat) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        return min(duration, max(0, current + Double(translation) / 3))
    }
}

/// Keep the enlarged video inside its own scene, including after rotation
/// or a split-view resize. Coordinates are relative to the host, not UIScreen.
struct MiniVideoLayout {
    struct Placement {
        let size: CGSize
        let x: CGFloat
        let y: CGFloat
    }

    private let bounds: CGRect
    private let safeTop: CGFloat
    // Two rows of 44 pt targets, with room between the top buttons for moving.
    static let minimumSize = CGSize(width: 164, height: 96)
    private let minimum: CGSize
    let start: CGRect

    init(size: CGSize, originY: CGFloat, safeTop: CGFloat, landscape: Bool?,
         placement: Placement?, offset: CGFloat?, bottomLimit: CGFloat? = nil, initialTop: CGFloat? = nil) {
        let width = max(0, size.width)
        let height = MiniPlayerDocking.videoHeight(width: width, availableHeight: size.height, landscape: landscape)
        // Project a user placement into the unobstructed area. Hiding a panel
        // must restore the original size and position without a second drag.
        let fullHeight = max(0, size.height - 100 + originY)
        let limit = min(size.height - 100, (bottomLimit ?? .greatestFiniteMagnitude) - originY)
        let top = bottomLimit == nil ? -originY : min(safeTop, limit - Self.minimumSize.height)
        bounds = CGRect(x: 0, y: max(-originY, top), width: width, height: max(0, limit - max(-originY, top)))
        self.safeTop = safeTop
        minimum = CGSize(width: min(width, Self.minimumSize.width),
                         height: min(bounds.height, Self.minimumSize.height))
        // Only the first presentation follows the movie. Manual dimensions
        // stay independent, including when the decoder updates its metadata.
        let preferredHeight = max(minimum.height, placement?.size.height ?? height)
        let h = min(bounds.height, preferredHeight)
        let scale = bottomLimit == nil ? 1 : h / max(1, preferredHeight)
        let w = min(width, max(minimum.width, (placement?.size.width ?? width) * scale))
        let initial = MiniPlayerDocking.verticalPosition(offset: offset, height: size.height,
            videoHeight: h, originY: originY) - h
        let contracted = scale < 1 && (placement?.size.width ?? width) >= width
        let x = (contracted ? 0.5 : (placement?.x ?? 0)) * (width - w)
        let y: CGFloat
        if let placement { y = placement.y * max(0, fullHeight - h) - originY }
        else if let initialTop, initialTop.isFinite, offset == nil { y = max(safeTop, initialTop - originY) }
        else { y = offset == nil ? max(safeTop, initial) : initial }
        start = Self.fit(CGRect(x: x, y: y, width: w, height: h), in: bounds, safeTop: safeTop)
    }

    private static func fit(_ frame: CGRect, in bounds: CGRect, safeTop: CGFloat) -> CGRect {
        // Make room below the status bar for controls even at minimum size.
        let top = max(bounds.minY, safeTop - max(0, frame.height - 152))
        return CGRect(x: min(max(bounds.minX, frame.minX), bounds.maxX - frame.width),
                      y: min(max(top, frame.minY), bounds.maxY - frame.height),
                      width: frame.width, height: frame.height)
    }

    func moved(by delta: CGSize) -> CGRect {
        Self.fit(start.offsetBy(dx: delta.width, dy: delta.height), in: bounds, safeTop: safeTop)
    }

    func resized(by delta: CGSize) -> CGRect {
        let size = CGSize(width: min(bounds.width, max(minimum.width, start.width + delta.width)),
                          height: min(bounds.height, max(minimum.height, start.height + delta.height)))
        return Self.fit(CGRect(origin: start.origin, size: size), in: bounds, safeTop: safeTop)
    }

    func placement(for frame: CGRect) -> Placement {
        Placement(size: frame.size,
                  x: (frame.minX - bounds.minX) / max(1, bounds.width - frame.width),
                  y: (frame.minY - bounds.minY) / max(1, bounds.height - frame.height))
    }
}

/// Use a monotonic clock for both the visible countdown and its actual timeout.
struct VideoStartupInterval {
    let start = ContinuousClock.now
    let seconds: Int
    var deadline: ContinuousClock.Instant { start.advanced(by: .seconds(seconds)) }

    func times(at instant: ContinuousClock.Instant) -> (elapsed: Int, remaining: Int) {
        let elapsed = min(seconds, max(0, Int(start.duration(to: instant).components.seconds)))
        return (elapsed, seconds - elapsed)
    }
}

@MainActor final class PendingWebVideo {
    let interval = VideoStartupInterval(seconds: 12)
    let mini: Bool
    let landscape: Bool?
    let initialMiniTop: CGFloat?
    private let cancelRequest: (Bool) -> Void
    private var timer: Task<Void, Never>?

    init(mini: Bool, landscape: Bool?, initialMiniTop: CGFloat? = nil, cancel: @escaping (Bool) -> Void) {
        self.mini = mini
        self.landscape = landscape
        self.initialMiniTop = initialMiniTop
        cancelRequest = cancel
    }

    func show() {
        MediaSession.shared.pendingWebVideo?.cancel()
        MediaSession.shared.pendingWebVideo = self
        let deadline = interval.deadline
        timer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.cancel(timedOut: true)
        }
    }

    func cancel(timedOut: Bool = false) {
        guard MediaSession.shared.pendingWebVideo === self else { return }
        finish()
        cancelRequest(timedOut)
    }

    func finish() {
        timer?.cancel()
        timer = nil
        if MediaSession.shared.pendingWebVideo === self { MediaSession.shared.pendingWebVideo = nil }
    }
}

struct VideoStartupStatus: View {
    let interval: VideoStartupInterval
    var checking = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let times = interval.times(at: .now)
            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text(ToolText.text(checking ? "media_check_source" : "loading"))
                        .font(.subheadline.weight(.medium))
                }
                HStack(spacing: 6) {
                    Text(label("media_caption_elapsed", times.elapsed))
                    Text("·").accessibilityHidden(true)
                    Text(label("media_stage_timeout", times.remaining))
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.white.opacity(0.8))
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("media.startup.status")
        }
        .allowsHitTesting(false)
    }

    private func label(_ key: String, _ seconds: Int) -> String {
        let clock = Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
        return String(format: ToolText.text(key), clock)
    }
}

private struct PendingVideoWindow: View {
    let request: PendingWebVideo
    let topInset: CGFloat
    let leadingInset: CGFloat

    var body: some View {
        GeometryReader { geometry in
            let height = request.mini ? MiniPlayerDocking.videoHeight(width: geometry.size.width,
                availableHeight: geometry.size.height, landscape: request.landscape) : geometry.size.height
            let origin = geometry.frame(in: .global).minY
            let top = request.mini ? min(geometry.size.height - height,
                max(0, (request.initialMiniTop ?? topInset) - origin)) : 0
            ZStack {
                Color.black
                VideoStartupStatus(interval: request.interval, checking: true)
                    .padding(.horizontal, 12)
                Button { request.cancel() } label: {
                    Image(systemName: "xmark").font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ToolText.text("close"))
                .accessibilityIdentifier("media.startup.close")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, 8 + leadingInset)
                .padding(.top, 4 + max(0, topInset - top - origin))
            }
            .frame(width: geometry.size.width, height: height)
            .background { MiniPlayerTouchRegion().allowsHitTesting(false) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(request.mini ? "media.startup.mini" : "media.startup.fullscreen")
            .offset(y: top)
        }
        .ignoresSafeArea()
    }
}

/// Page-bound YouTube streams have no standalone AVAsset. Keep one WebKit
/// renderer across both native surfaces, isolated from the browsing tab.
@MainActor
final class YouTubePlayerSource: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let id = UUID()
    private weak var window: UIWindow?
    private let url: URL
    let webView: WKWebView
    private var host: SharedVideoFullscreenHost?
    private var timeout: Task<Void, Never>?
    private var onFailure: (() -> Void)?
    var onFinish: ((Double) -> Void)?
    private var closed = false
    private(set) var ready = false
    let startup = VideoStartupInterval(seconds: 18)
    var startupInterval: VideoStartupInterval? { ready ? nil : startup }
    var fullscreen: Bool { host != nil }

    // A feed is a valid source of a user action, never a playable destination.
    static func isPreviewPage(_ url: URL) -> Bool {
        #if DEBUG
        if url.host == "127.0.0.1", url.path == "/results",
           ProcessInfo.processInfo.environment["SOULO_PAGE_VIDEO_FIXTURE"] == "1" { return true }
        #endif
        return url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
            && WebResourceMediaService.isYouTubeCollectionPage(url)
    }

    static func supportsPlayback(from url: URL) -> Bool { accepts(url) || isPreviewPage(url) }

    static func accepts(_ url: URL) -> Bool {
        #if DEBUG
        if url.host == "127.0.0.1", url.path == "/watch",
           ProcessInfo.processInfo.environment["SOULO_PAGE_VIDEO_FIXTURE"] == "1" { return true }
        #endif
        guard url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        if ["www.youtube-nocookie.com","youtube-nocookie.com","music.youtube.com"].contains(host) {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.host = "www.youtube.com"
            return components?.url.map(WebResourceMediaService.isYouTubePageURL) == true
        }
        return WebResourceMediaService.isYouTubePageURL(url)
    }

    init(url: URL, original: WKWebView, onFailure: @escaping () -> Void) {
        self.url = url
        window = original.window
        self.onFailure = onFailure
        let config = WKWebViewConfiguration()
        config.websiteDataStore = original.configuration.websiteDataStore
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = false
        webView = WKWebView(frame: original.bounds, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.customUserAgent = original.customUserAgent
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.alpha = 0.01
    }

    func start(time: Double, rate: Float, fullscreen: Bool) {
        let controller = webView.configuration.userContentController
        controller.add(self, contentWorld: .defaultClient, name: "playerState")
        let source = "const initialTime = \(time), initialRate = \(rate);\n" + Self.script
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: .defaultClient))
        webView.load(URLRequest(url: url))
        let deadline = startup.deadline
        timeout = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.fail()
        }
        if fullscreen { presentFullscreen() }
    }

    func presentFullscreen() {
        guard host == nil, !closed, let window = webView.window ?? window else { return }
        let session = MediaSession.shared
        host = SharedVideoFullscreenHost.present(owner: id, in: window, content: AnyView(PageFullscreen(source: self)),
            identifier: "media.fullscreen.player", landscape: session.videoIsLandscape,
            onClose: { [weak self] reason in
                guard let self, session.pagePlayer === self else { return }
                self.host = nil
                if reason == .closePlayback { session.stop() }
                else { session.objectWillChange.send() }
            })
        session.objectWillChange.send()
    }

    func dismiss(_ reason: VideoFullscreenDismissal) { host?.dismiss(owner: id, reason: reason) }

    func command(_ command: String, _ value: Double = 0) {
        guard !closed, value.isFinite else { return }
        webView.callAsyncJavaScript("window.controlVideo?.(action,value)",
            arguments: ["action": command, "value": value], in: nil, in: .defaultClient, completionHandler: nil)
    }

    func captureFrame(mirrored: Bool, clip: VideoClip.Format? = nil) async throws -> UIImage {
        let unavailable = NSError(domain: "VideoFrame", code: 1,
            userInfo: [NSLocalizedDescriptionKey: AppLocalization.string("web_capture_unavailable")])
        guard ready, !closed else { throw unavailable }
        let result = try await webView.callAsyncJavaScript("return window.captureVideoFrame?.(mirror,limit);",
            arguments: ["mirror": mirrored, "limit": Int(clip?.maximumDimension ?? 0)], in: nil, contentWorld: .defaultClient)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        guard let encoded = result as? String, let data = Data(base64Encoded: encoded),
              let image = UIImage(data: data) else { throw unavailable }
        return image
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !closed, message.webView === webView, message.frameInfo.isMainFrame,
              let state = message.body as? [String: Any] else { return }
        let event = state["event"] as? String
        let advertising = event == "ad" && state["active"] as? Bool == true
        if event == "ad" {
            webView.isUserInteractionEnabled = advertising
            webView.accessibilityElementsHidden = !advertising
            if advertising { webView.alpha = 1 }
        }
        if !ready, event == "playing" || event == "adPlaying" {
            ready = true
            timeout?.cancel(); timeout = nil; onFailure = nil
            webView.alpha = 1
        }
        MediaSession.shared.updatePagePlayer(self, state: state)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true else { decisionHandler(.allow); return }
        guard let target = action.request.url, target == url || Self.accepts(target) else {
            decisionHandler(.cancel)
            fail()
            return
        }
        BrowserImagePolicy.allowNavigation(in: webView, decisionHandler: decisionHandler)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { fail() }
    }
    func fail() {
        guard !closed, MediaSession.shared.pagePlayer === self else { return }
        let recover = onFailure
        MediaSession.shared.stop()
        recover?()
    }
    func close() {
        guard !closed else { return }
        closed = true
        timeout?.cancel(); timeout = nil; onFailure = nil
        if ready { onFinish?(MediaSession.shared.elapsed) }
        onFinish = nil
        host?.release(owner: id); host = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "playerState", contentWorld: .defaultClient)
        webView.navigationDelegate = nil
        webView.pauseAllMediaPlayback()
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    static let script = #"""
    (() => {
      let current, start = initialTime, rate = initialRate, requested = true, started = false;
      let player, ad=false, surface, listeners;
      const inAd = () => !!player?.matches('.ad-showing,.ad-interrupting');
      const send = event => {
        const v = current;
        if (!v || ad || inAd()) return;
        webkit.messageHandlers.playerState.postMessage({event, paused:v.paused, waiting:v.readyState<3 || v.seeking,
          time:v.currentTime||0, duration:Number.isFinite(v.duration)?v.duration:0,
          landscape:v.videoWidth>=v.videoHeight});
      };
      // This WebView belongs only to the explicit Soulo playback request.
      // YouTube can restore the preview's mute/zero volume *after* metadata.
      // Never change the browsing tab or the system output volume.
      let audioRepairs = 0;
      function enableAudio(v) {
        if (v!==current || !requested || v.mediaKeys || v.closest('.ad-showing,.ad-interrupting')) return;
        if (!v.muted && v.volume!==0) return;
        if (audioRepairs>=4) return;
        audioRepairs++;
        if (v.muted) v.muted=false;
        if (v.volume===0) { try { v.volume=1; } catch (_) {} }
      }
      function apply() {
        const v = current;
        if (!v || !v.readyState || ad || inAd()) return;
        if (!started) {
          if (v.mediaKeys) { send('failed'); return; }
          started = true;
          if (Number.isFinite(v.duration) && start>0 && start<v.duration) v.currentTime=start;
          v.playbackRate=rate;
        }
        enableAudio(v);
        if (requested && v.paused) v.play().catch(()=>{if (requested && v===current && v.paused) send('failed')});
        if (!requested && !v.paused) v.pause();
        if (v.readyState>=3 && !v.paused) send('playing');
      }
      // Read the current decoded frame only on request. The canvas enforces
      // the document's media permissions and excludes WebKit and app controls.
      window.captureVideoFrame = async (mirror,limit) => {
        const v=current;
        if (ad || inAd() || !v?.isConnected || v.mediaKeys || v.readyState<2 || !v.videoWidth || !v.videoHeight) return null;
        if(!limit)v.pause();
        const canvas=document.createElement('canvas');
        const scale=Math.min(1,(limit||3840)/Math.max(v.videoWidth,v.videoHeight),
          Math.sqrt(3840*2160/(v.videoWidth*v.videoHeight)));
        canvas.width=Math.round(v.videoWidth*scale);
        canvas.height=Math.round(v.videoHeight*scale);
        try {
          const ctx=canvas.getContext('2d',{alpha:false});
          if(mirror)ctx.setTransform(-1,0,0,1,canvas.width,0);
          ctx.drawImage(v,0,0,canvas.width,canvas.height);
          const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',0.96));
          if(!blob)return null;
          return await new Promise(resolve=>{
            const reader=new FileReader();
            reader.onload=()=>resolve(reader.result.split(',')[1]);
            reader.onerror=()=>resolve(null);
            reader.readAsDataURL(blob);
          });
        } catch (_) { return null; }
        finally { canvas.width=canvas.height=0; }
      };
      window.controlVideo = (action,value) => {
        if (ad || inAd()) {
          if (action==='pause') { requested=false; current?.pause(); }
          if (action==='play') { requested=true; current?.play().catch(()=>{}); }
          return;
        }
        if (action==='seek') { start=value; if(started)current.currentTime=value; }
        if (action==='rate') { rate=value; if(started)current.playbackRate=value; }
        if (action==='play'||action==='pause') {
          requested=action==='play';
          if(requested)audioRepairs=0;
          apply();
        }
      };
      // Keep the actual YouTube controls (including countdown and Skip) in the
      // same top layer as the ad. Never synthesize clicks or seek an ad.
      const sheet = document.createElement('style');
      sheet.textContent = `
        [data-soulo-surface] {
          position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;height:100dvh!important;
          margin:0!important;max-width:none!important;max-height:none!important;padding:0!important;border:0!important;
          transform:none!important;background:black!important;z-index:2147483647!important;
        }
        video[data-soulo-surface], [data-soulo-surface] video {object-fit:contain!important;}
        [data-soulo-surface] .html5-video-container, [data-soulo-surface] video {
          width:100%!important;height:100%!important;left:0!important;top:0!important;transform:none!important;
        }`;
      document.documentElement.appendChild(sheet);
      function present(element) {
        if (surface === element) return;
        if (surface) {
          if (surface.hidePopover && surface.matches(':popover-open')) surface.hidePopover();
          surface.removeAttribute('popover');
          surface.removeAttribute('data-soulo-surface');
        }
        surface=element;
        if (!surface) return;
        surface.setAttribute('data-soulo-surface','');
        if (surface.showPopover) {
          try { surface.popover='manual'; surface.showPopover(); } catch (_) { /* fixed positioning remains */ }
        }
      }
      const playerChanges = new MutationObserver(attach);
      function attach() {
        if (player?.isConnected && current?.isConnected && player.contains(current) && inAd()===ad) return;
        const root = document.getElementById('movie_player') || document.querySelector('.html5-video-player');
        if (root!==player) {
          playerChanges.disconnect();
          player=root;
          if (player) playerChanges.observe(player,{attributes:true,attributeFilter:['class']});
        }
        const advertising=inAd();
        const changed=advertising!==ad;
        if (changed) {
          ad=advertising;
          webkit.messageHandlers.playerState.postMessage({event:'ad',active:ad});
        }
        const video = player?.querySelector('video.html5-main-video') || player?.querySelector('video') ||
          (document.querySelectorAll('video').length===1 ? document.querySelector('video') : null);
        present(ad ? player : video);
        if (ad && video && !video.paused && changed) {
          webkit.messageHandlers.playerState.postMessage({event:'adPlaying'});
        }
        if (!video) return;
        if (current===video) {
          if (changed && !ad) apply();
          return;
        }
        listeners?.abort();
        listeners=new AbortController();
        started=false;
        current=video;
        audioRepairs=0;
        video.playsInline=true;
        video.controls=false;
        for (const type of ['loadedmetadata','playing','volumechange','timeupdate','durationchange','waiting','seeking','seeked','pause','ended','ratechange','error']) {
          video.addEventListener(type, () => {
            if (current!==video) return;
            if (ad || inAd()) {
              if (type==='playing') webkit.messageHandlers.playerState.postMessage({event:'adPlaying'});
              return;
            }
            if (type==='loadedmetadata') { apply(); return; }
            if (type==='error') { send('failed'); return; }
            if (!started) return;
            if (type==='playing' || type==='volumechange') enableAudio(video);
            if (type==='volumechange') return;
            if (type==='timeupdate' && !video.seeking) start=video.currentTime;
            send(type);
          },{signal:listeners.signal});
        }
        apply();
      }
      attach();
      new MutationObserver(attach).observe(document.documentElement,{subtree:true,childList:true});
    })();
    """#
}

private struct PageVideoSurface: UIViewRepresentable {
    let source: YouTubePlayerSource
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        let player = source.webView
        player.removeFromSuperview()
        player.frame = view.bounds
        player.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        view.addSubview(player)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// Keep gestures on an unmirrored surface, independent of the video renderer.
class SessionVideoGestureView: UIView {
    private var verticalGesture: VideoVerticalGestureHandler?

    @discardableResult func installPlaybackGestures() -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = 0.4
        addGestureRecognizer(hold)
        verticalGesture = VideoVerticalGestureHandler(in: self, after: hold,
            canHold: { MediaSession.shared.canBeginTemporaryRate },
            enabled: { MediaSession.shared.hasVideo },
            brightness: { MediaSession.shared.adjustBrightness($0, screen: $1) },
            feedback: { MediaSession.shared.showAdjustment($0, value: $1) },
            position: { (MediaSession.shared.elapsed, MediaSession.shared.duration) },
            previewSeek: { MediaSession.shared.showSeekPreview($0, start: $1) },
            seek: { MediaSession.shared.seek($0) },
            ended: { MediaSession.shared.finishAdjustment() })
        return hold
    }

    @objc func handleHold(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { MediaSession.shared.beginTemporaryRate() }
        else if [.ended, .cancelled, .failed].contains(gesture.state) { MediaSession.shared.endTemporaryRate() }
    }
}

private struct PageFullscreenGestures: UIViewRepresentable {
    func makeUIView(context: Context) -> SessionVideoGestureView {
        let view = SessionVideoGestureView()
        view.installPlaybackGestures()
        return view
    }
    func updateUIView(_ view: SessionVideoGestureView, context: Context) {}
    static func dismantleUIView(_ view: SessionVideoGestureView, coordinator: Void) {
        MediaSession.shared.endTemporaryRate()
    }
}

private struct PageAdControls: View {
    let fullscreen: Bool
    let close: () -> Void
    let resize: () -> Void

    var body: some View {
        HStack {
            Button(action: close) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityIdentifier(fullscreen ? "media.fullscreen.close" : "media.mini.close")
                .accessibilityLabel(ToolText.text("close"))
            Spacer()
            Button(action: resize) {
                Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "viewfinder")
                    .frame(width: 44, height: 44)
            }
            .accessibilityIdentifier(fullscreen ? "media.fullscreen.exit" : "media.mini.fullscreen")
            .accessibilityLabel(fullscreen ? LanguageManager.shared.localizedString("exit_fullscreen") : ToolText.text("media_fullscreen"))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .shadow(color: .black, radius: 3)
        .padding(.horizontal, 12)
    }
}

private struct PageFullscreen: View {
    let source: YouTubePlayerSource
    @ObservedObject private var session = MediaSession.shared
    @StateObject private var controls = VideoControlsVisibility()

    var body: some View {
        PageVideoSurface(source: source)
            .allowsHitTesting(session.showingPageAd)
            .scaleEffect(x: session.mirrored && !session.showingPageAd ? -1 : 1)
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                if session.showingPageAd {
                    PageAdControls(fullscreen: true, close: { source.dismiss(.closePlayback) },
                        resize: { source.dismiss(.exitFullscreen) })
                } else {
                    movieControls
                }
            }
            .background(.black)
    }

    private var movieControls: some View {
        PageFullscreenGestures()
            .overlay { NativeVideoHoldSpeedFeedback() }
            .modifier(VideoFullscreenChrome(visibility: controls, overlaysPlayer: true, title: session.title,
                elapsed: session.elapsed, duration: session.duration, gestureTime: session.seekPreview, rate: session.rate, playing: session.playing,
                buffering: session.showsPlaybackWait, startup: source.startupInterval, error: session.error, identifier: "media.native",
                closeIdentifier: "media.fullscreen.close",
                options: FileVideoOptions(usesSystem: false, systemAvailable: false, shareURL: session.url),
                close: { source.dismiss(.closePlayback) }, exitFullscreen: { source.dismiss($0) },
                captureFrame: source.ready ? { clip in
                    if clip == nil { session.pause() }
                    return try await source.captureFrame(mirrored: session.mirrored, clip: clip)
                } : nil, toggle: session.toggle, seek: session.seek, setRate: { _ = session.setRate($0) },
                holdBegan: session.beginTemporaryRate, holdEnded: session.endTemporaryRate) {
                    Toggle(isOn: $session.loop) { FullscreenVideoMenuLabel(title: ToolText.text("loop"), symbol: "repeat.1") }
                    Toggle(isOn: $session.mirrored) {
                        FullscreenVideoMenuLabel(title: ToolText.text("media_mirror"), symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                })
    }
}

/// Targets follow the finger, even if a full-width window is already pinned
/// against the edge. Keep the visible targets and hit testing in one space.
struct MiniVideoDropZones {
    enum Corner: CaseIterable {
        case topLeft, topRight
        var closes: Bool { self == .topLeft }
    }

    let safeFrame: CGRect

    func center(of corner: Corner) -> CGPoint {
        CGPoint(x: corner == .topLeft ? safeFrame.minX + 42 : safeFrame.maxX - 42,
                y: safeFrame.minY + 42)
    }

    func target(at point: CGPoint, translation: CGSize) -> Corner? {
        // Crossing the drag threshold near a corner is not a drop.
        guard safeFrame.width >= 200, safeFrame.height >= 200,
              hypot(translation.width, translation.height) >= 36 else { return nil }
        let x = min(safeFrame.maxX, max(safeFrame.minX, point.x))
        let y = min(safeFrame.maxY, max(safeFrame.minY, point.y))
        guard y < safeFrame.midY else { return nil }
        let corner: Corner = x < safeFrame.midX ? .topLeft : .topRight
        let center = center(of: corner)
        return hypot(x - center.x, y - center.y) <= 60 ? corner : nil
    }
}

private struct MiniVideoDropHints: View {
    let zones: MiniVideoDropZones
    let origin: CGPoint
    let selected: MiniVideoDropZones.Corner?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let left = zones.center(of: .topLeft)
        let right = zones.center(of: .topRight)
        // Grow the active label inward without moving either hit target.
        HStack(spacing: 0) {
            ForEach(MiniVideoDropZones.Corner.allCases, id: \.self) { corner in
                if corner == .topRight { Spacer(minLength: 12) }
                let active = selected == corner
                let tint: Color = corner.closes ? .red : .blue
                HStack(spacing: 0) {
                    if active && !corner.closes { label(for: corner) }
                    Image(systemName: corner.closes ? "xmark" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(tint.opacity(active ? 1 : 0.26), in: Circle())
                    if active && corner.closes { label(for: corner) }
                }
                .padding(4)
                .background(.ultraThinMaterial, in: Capsule())
                .background(.black.opacity(0.36), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(active ? 0.42 : 0.24), lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                .opacity(selected == nil || active ? 1 : 0.55)
            }
        }
        .frame(width: right.x - left.x + 48)
        .position(x: zones.safeFrame.midX - origin.x, y: left.y - origin.y)
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88), value: selected)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func label(for corner: MiniVideoDropZones.Corner) -> some View {
        Text(ToolText.text(corner.closes ? "close" : "media_fullscreen"))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .environment(\.layoutDirection, layoutDirection)
            .padding(.horizontal, 12)
            .transition(.opacity)
    }
}

/// A separate, non-key surface keeps the player above sheets and tab transitions.
/// Limit hit testing to the actual player, including on systems where SwiftUI's
/// transparent root returns a hit for the entire window.
final class MiniVideoWindow: UIWindow {
    weak var playerRegion: UIView?
    override var canBecomeKey: Bool { false }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if rootViewController?.presentedViewController == nil {
            guard let region = playerRegion, region.window === self,
                  region.bounds.contains(region.convert(point, from: self)) else { return nil }
        }
        return super.hitTest(point, with: event)
    }
}

private struct MiniPlayerTouchRegion: UIViewRepresentable {
    final class Region: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            (window as? MiniVideoWindow)?.playerRegion = self
        }
    }
    func makeUIView(context: Context) -> Region { Region() }
    func updateUIView(_ view: Region, context: Context) {}
}

// Content in the main window and the floating player use different safe
// areas. Share only visible panel rectangles, converted to the player's window.
struct MiniVideoObstruction: UIViewRepresentable {
    final class Marker: UIView {
        static let visible = NSHashTable<Marker>.weakObjects()
        static let changed = Notification.Name("Soulo.MiniVideoObstruction")
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { Self.visible.add(self) } else { Self.visible.remove(self) }
            notify()
        }
        override func layoutSubviews() { super.layoutSubviews(); notify() }
        private var pending = false
        private func notify() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [self] in
                pending = false
                NotificationCenter.default.post(name: Marker.changed, object: nil)
            }
        }
    }
    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ view: Marker, context: Context) {}
}

private struct MiniVideoClearance: UIViewRepresentable {
    @Binding var bottom: CGFloat?
    final class Reader: UIView {
        var setLimit: ((CGFloat?) -> Void)?
        private var keyboard: CGRect?
        private var last: CGFloat?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard window != nil else { return }
            center.addObserver(self, selector: #selector(refresh), name: MiniVideoObstruction.Marker.changed, object: nil)
            for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillHideNotification] {
                center.addObserver(self, selector: #selector(keyboardChanged(_:)), name: name, object: nil)
            }
            refresh()
        }
        override func layoutSubviews() { super.layoutSubviews(); refresh() }
        @objc private func keyboardChanged(_ note: Notification) {
            guard let window, window.windowScene?.activationState == .foregroundActive else { return }
            if let screen = note.object as? UIScreen, screen !== window.windowScene?.screen { return }
            keyboard = note.name == UIResponder.keyboardWillHideNotification ? nil :
                note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            refresh()
        }
        @objc private func refresh() {
            guard let window, let scene = window.windowScene else { return }
            var limit = window.bounds.maxY
            if let keyboard {
                let rect = scene.screen.coordinateSpace.convert(keyboard, to: window)
                if rect.intersects(window.bounds) { limit = min(limit, rect.minY) }
            }
            for item in MiniVideoObstruction.Marker.visible.allObjects {
                guard let source = item.window, source.windowScene === scene else { continue }
                let rect = source.convert(item.convert(item.bounds, to: source), to: window)
                if rect.minY >= 112 && rect.maxY > window.bounds.midY && rect.intersects(window.bounds) {
                    limit = min(limit, rect.minY)
                }
            }
            // A full-width video must leave a tappable strip outside the sheet.
            // Give the transport controls priority in short landscape viewports.
            let gap = min(44, max(10, limit - window.safeAreaInsets.top - 152))
            let result: CGFloat? = limit < window.bounds.maxY ? max(100, limit - gap) : nil
            guard last != result else { return }
            last = result
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.last == result else { return }
                self.setLimit?(result)
            }
        }
    }
    func makeUIView(context: Context) -> Reader { Reader() }
    func updateUIView(_ view: Reader, context: Context) {
        view.setLimit = { if bottom != $0 { bottom = $0 } }
    }
}

struct MiniPlayerWindowAnchor: UIViewRepresentable {
    let overviewVisible: Bool

    final class Anchor: UIView {
        var overviewVisible = false
        private weak var source: UIWindow?
        private var overlay: MiniVideoWindow?
        private var observation: AnyCancellable?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // A full-screen cover may temporarily remove the original view
            // hierarchy. Keep the same window and the same video layer alive.
            guard let window else { return }
            source = window
            if overlay?.windowScene !== window.windowScene { removeOverlay() }
            let session = MediaSession.shared
            observation = session.$url.map { $0 != nil }
                .combineLatest(session.$pendingWebVideo.map { $0 != nil })
                .map { $0 || $1 }.removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.updateOverlay() }
        }

        private func updateOverlay() {
            let session = MediaSession.shared
            guard session.url != nil || session.pendingWebVideo != nil else { removeOverlay(); return }
            guard overlay == nil, let scene = source?.windowScene else { return }
            let window = MiniVideoWindow(windowScene: scene)
            let host = UIHostingController(rootView: MediaMiniPlayer(expandOverPresentation: { [weak self] in
                self?.expandOverPresentation() ?? false
            }).appPresentationAppearance())
            host.view.backgroundColor = .clear
            window.backgroundColor = .clear
            window.windowLevel = .normal + 1
            window.rootViewController = host
            overlay = window
            window.isHidden = false
        }

        private func expandOverPresentation() -> Bool {
            guard let source, let presenter = VideoOrientation.topController(in: source),
                  overviewVisible || presenter !== source.rootViewController else { return false }
            guard !presenter.isBeingDismissed, !presenter.isBeingPresented,
                  presenter.transitionCoordinator == nil, !(presenter is UIAlertController) else { return true }
            let page = UIHostingController(rootView: LegacyPlayerPage())
            page.modalPresentationStyle = .overFullScreen
            presenter.present(page, animated: false)
            return true
        }

        func removeOverlay() {
            overlay?.isHidden = true
            overlay?.rootViewController = nil
            overlay = nil
        }
    }

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ anchor: Anchor, context: Context) { anchor.overviewVisible = overviewVisible }
    static func dismantleUIView(_ anchor: Anchor, coordinator: ()) { anchor.removeOverlay() }
}

struct MediaMiniPlayer: View {
    var expandOverPresentation: (() -> Bool)?
    private static let buttonWidth = AppControlMetrics.minimumHitSize
    private static let thumbnailWidth: CGFloat = 48
    private static let spacing: CGFloat = 4
    private static let rowHeight = MiniPlayerDocking.rowHeight
    private static let arrowInset = buttonWidth + spacing

    @ObservedObject var session = MediaSession.shared
    @ObservedObject private var pip = MediaSession.shared.pictureInPicture
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var presentationID = UUID()
    @State private var trailing = true
    @State private var docked = false
    @State private var enlarged = false
    @State private var y: CGFloat?
    @State private var seekPreview: Double?
    @State private var clearance: CGFloat?
    @State private var videoPlacement: MiniVideoLayout.Placement?
    @StateObject private var videoControls = VideoControlsVisibility()
    @GestureState private var windowMotion: DragGesture.Value?
    private var drag: CGSize { windowMotion?.translation ?? .zero }
    @GestureState private var resizeDrag: CGSize?

    // AVPlayer can publish the presentation size after the mini player opens.
    private var showsVideo: Bool {
        !session.isVideoAudioMode && (session.hasVideo ||
            (session.webMediaContext?.startsInMiniPlayer == true && session.webMediaContext?.resource.kind == .video))
    }

    private func expandPlayer() {
        if let page = session.pagePlayer { page.presentFullscreen() }
        else if expandOverPresentation?() != true { session.expanded = true }
    }

    private var compactVideoWidth: CGFloat {
        let buttonCount: CGFloat = pip.supported && session.pagePlayer == nil ? 4 : 3
        return Self.arrowInset + Self.thumbnailWidth + buttonCount * (Self.buttonWidth + Self.spacing) + Self.spacing
    }

    var body: some View {
        GeometryReader { geometry in
            if let request = session.pendingWebVideo {
                PendingVideoWindow(request: request,
                    topInset: max(geometry.safeAreaInsets.top, geometry.frame(in: .global).minY),
                    leadingInset: geometry.safeAreaInsets.leading)
            } else if session.showsMiniPlayer {
                let showLargerVideo = enlarged && showsVideo && !docked
                let screen = geometry.frame(in: .global)
                let originY = max(0, screen.minY)
                let safeTop = max(0, geometry.safeAreaInsets.top - originY)
                let zones = showsVideo && !docked ? dropZones(in: geometry, safeTop: safeTop) : nil
                let selected = windowMotion.flatMap { zones?.target(at: $0.location, translation: $0.translation) }
                let landscape = session.soulo?.videoLandscape
                    ?? (session.soulo == nil && session.hasVideo ? session.videoIsLandscape : session.webMediaContext?.initialVideoLandscape)
                let layout = MiniVideoLayout(size: geometry.size, originY: originY, safeTop: safeTop,
                    landscape: landscape, placement: videoPlacement, offset: y, bottomLimit: clearance,
                    initialTop: session.webMediaContext?.initialMiniTop)
                let frame = resizeDrag.map { layout.resized(by: $0) } ?? layout.moved(by: drag)
                let videoHeight = showLargerVideo ? frame.height : 0
                let compactVideo = showsVideo && videoHeight == 0
                let barWidth = compactVideo ? min(compactVideoWidth, geometry.size.width)
                    : min(320, max(Self.buttonWidth, geometry.size.width - 24))
                let width = docked ? Self.buttonWidth : (videoHeight > 0 ? frame.width : barWidth)
                let edgeInset: CGFloat = docked || showsVideo ? 0 : 12
                let center = trailing ? geometry.size.width - width / 2 - edgeInset : width / 2 + edgeInset
                let barY = min(MiniPlayerDocking.verticalPosition(offset: y, height: geometry.size.height, translation: drag.height),
                               (clearance ?? .greatestFiniteMagnitude) - originY - Self.rowHeight / 2)
                let buttonInset = max(0, safeTop - frame.minY)
                let moveWindow = windowDrag(center: center, size: geometry.size, video: videoHeight > 0 ? layout : nil, zones: zones)
                let radius: CGFloat = videoHeight > 0 ? min(13, max(0, geometry.size.width - width)) : (docked ? 16 : 20)
                let shape = panelShape(radius: radius, attached: docked || compactVideo)
                ZStack {
                    if docked {
                        Color.clear.frame(height: Self.rowHeight)
                    } else { panelContent(width: width, videoHeight: videoHeight, buttonInset: buttonInset, moveWindow: moveWindow) }
                }
                .frame(width: width)
                .overlay(alignment: .bottomLeading) {
                    if videoHeight == 0 { dockArrow(moveWindow: moveWindow) }
                }
                .background(.regularMaterial, in: shape)
                .background { MiniPlayerTouchRegion().allowsHitTesting(false) }
                .clipShape(shape)
                .accessibilityIdentifier("media.mini-player")
                .overlay {
                    if videoHeight > 0, videoControls.visible || session.showingPageAd {
                        windowHandles(layout: layout, width: width, inset: buttonInset,
                            moveWindow: windowDrag(center: center, size: geometry.size, video: layout, zones: zones, fromHandle: true))
                    }
                }
                .onCompatibleChange(of: videoHeight > 0 && (resizeDrag != nil || drag != .zero)) { _, active in
                    videoControls.interaction(active)
                }
                .onAppear { session.setMiniPlayerPresentation(presentationID, visible: true) }
                .onDisappear { session.setMiniPlayerPresentation(presentationID, visible: false) }
                .overlay(alignment: .top) {
                    if let seekPreview {
                        let seconds = VideoPlaybackTime.wholeSeconds(seekPreview)
                        Text("\(seconds / 60):\(String(format: "%02d", seconds % 60))")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .offset(y: -38)
                            .allowsHitTesting(false)
                    }
                }
                .alert(ToolText.text("media_pip"), isPresented: Binding(
                    get: { pip.errorMessage != nil }, set: { if !$0 { pip.dismissError() } }
                )) { Button(ToolText.text("done")) { pip.dismissError() } } message: { Text(pip.errorMessage ?? "") }
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                .position(x: videoHeight > 0 ? frame.midX : center + drag.width,
                          y: videoHeight > 0 ? frame.midY : barY)
                .accessibilityAction(named: ToolText.text(docked ? "expand_player" : "dock_player")) {
                    withAnimation(.compatibleSnappy) { docked.toggle() }
                }
                .onCompatibleChange(of: selected) { _, target in
                    if target != nil { HapticsManager.selection() }
                }
                if let zones, windowMotion != nil {
                    MiniVideoDropHints(zones: zones, origin: screen.origin, selected: selected)
                }
            }
        }
        .background { MiniVideoClearance(bottom: $clearance).allowsHitTesting(false) }
        .animation(reduceMotion || windowMotion != nil || resizeDrag != nil ? nil : .easeOut(duration: 0.22), value: clearance)
        .onCompatibleChange(of: session.url) { _, _ in
            videoPlacement = nil
            enlarged = session.webMediaContext?.startsInMiniPlayer == true
        }
        .onCompatibleChange(of: session.webMediaContext.map(ObjectIdentifier.init), initial: true) { _, _ in
            // A second request for the same URL must also reveal a docked or compact player.
            guard session.webMediaContext?.startsInMiniPlayer == true else { return }
            y = nil
            videoPlacement = nil
            docked = false
            enlarged = true
        }
    }

    private func dropZones(in geometry: GeometryProxy, safeTop: CGFloat) -> MiniVideoDropZones? {
        // The hosting window can already place the reader below the status bar.
        // Use the same remaining top inset as the player and its move handle.
        let frame = geometry.frame(in: .global)
        let insets = geometry.safeAreaInsets
        let safe = frame.inset(by: UIEdgeInsets(
            top: safeTop, left: layoutDirection == .leftToRight ? insets.leading : insets.trailing,
            bottom: max(insets.bottom, frame.maxY - (clearance ?? frame.maxY)),
            right: layoutDirection == .leftToRight ? insets.trailing : insets.leading))
        return safe.width >= 200 && safe.height >= 200 ? MiniVideoDropZones(safeFrame: safe) : nil
    }

    private func windowDrag(center: CGFloat, size: CGSize, video: MiniVideoLayout?,
                            zones: MiniVideoDropZones?, fromHandle: Bool = false) -> some Gesture {
        DragGesture(minimumDistance: video == nil ? 12 : (fromHandle ? 5 : EmbeddedVideoHoldSurface.moveDistance), coordinateSpace: .global)
            .updating($windowMotion) { value, state, _ in
                guard resizeDrag == nil, !videoControls.holdingSpeed,
                      video == nil || fromHandle || !videoControls.speedHoldConsumedTouch else { return }
                state = value
            }
            .onEnded { value in
                guard resizeDrag == nil, !videoControls.holdingSpeed,
                      video == nil || fromHandle || !videoControls.speedHoldConsumedTouch else { return }
                if let target = zones?.target(at: value.location, translation: value.translation) {
                    if target.closes { session.stop() } else { expandPlayer() }
                    return
                }
                if let video {
                    let frame = video.moved(by: value.translation)
                    videoPlacement = video.placement(for: frame)
                    y = frame.maxY - (size.height - 140)
                    return
                }
                withAnimation(reduceMotion ? nil : .compatibleSnappy) {
                    videoPlacement = nil
                    if abs(value.translation.width) >= 12 {
                        let end = center + value.translation.width
                        trailing = end > size.width / 2
                        docked = MiniPlayerDocking.shouldDock(center: end, width: size.width)
                    }
                    let finalY = MiniPlayerDocking.verticalPosition(offset: y, height: size.height,
                        translation: value.translation.height)
                    y = finalY - (size.height - 140)
                }
            }
    }

    private func windowHandles(layout: MiniVideoLayout, width: CGFloat, inset: CGFloat, moveWindow: some Gesture) -> some View {
        let resize = DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($resizeDrag) { value, state, _ in
                guard !videoControls.holdingSpeed, windowMotion == nil else { return }
                state = value.translation
            }
            .onEnded { value in
                guard !videoControls.holdingSpeed, windowMotion == nil else { return }
                videoPlacement = layout.placement(for: layout.resized(by: value.translation))
            }

        func move(_ x: CGFloat, _ y: CGFloat) {
            videoPlacement = layout.placement(for: layout.moved(by: CGSize(width: x, height: y)))
        }

        return ZStack {
            Capsule()
                .fill(.white.opacity(0.78))
                .frame(width: 46, height: 4)
                .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                .offset(y: -7)
                .frame(width: min(68, max(44, width - 112)), height: 44)
                .contentShape(Rectangle())
                .gesture(moveWindow)
                .accessibilityElement()
                .accessibilityLabel(ToolText.text("files_move"))
                .accessibilityIdentifier("media.mini.move-handle")
                .accessibilityAction(named: Text(AppLocalization.string("accessibility_move_left"))) { move(-36, 0) }
                .accessibilityAction(named: Text(AppLocalization.string("accessibility_move_right"))) { move(36, 0) }
                .accessibilityAction(named: Text(AppLocalization.string("accessibility_move_up"))) { move(0, -36) }
                .accessibilityAction(named: Text(AppLocalization.string("accessibility_move_down"))) { move(0, 36) }
                .padding(.top, inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Path { path in
                for start: CGFloat in [22, 29] {
                    path.move(to: CGPoint(x: start, y: 35))
                    path.addLine(to: CGPoint(x: 35, y: start))
                }
            }
            .stroke(.white.opacity(0.88), style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
            .frame(width: 44, height: 44)
            .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
            .contentShape(Rectangle())
            .gesture(resize)
            .accessibilityElement()
            .accessibilityLabel(CustomizationText.text("layout_short_page_zoom"))
            .accessibilityValue("\(Int(layout.start.width)) × \(Int(layout.start.height))")
            .opacity(windowMotion == nil ? 1 : 0)
            .accessibilityIdentifier("media.mini.resize-handle")
            .accessibilityAdjustableAction { direction in
                let delta: CGFloat = direction == .increment ? 48 : -48
                videoPlacement = layout.placement(for: layout.resized(by: CGSize(width: delta, height: delta * 9 / 16)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .environment(\.layoutDirection, .leftToRight)
        .transition(.opacity)
    }

    private func panelContent(width: CGFloat, videoHeight: CGFloat, buttonInset: CGFloat, moveWindow: some Gesture) -> some View {
        let isLarge = videoHeight > 0
        let layout = isLarge ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: Self.spacing))
        return layout {
            if showsVideo {
                videoPreview(width: isLarge ? width : Self.thumbnailWidth, height: isLarge ? videoHeight : 38,
                             enlarged: isLarge, buttonInset: buttonInset, moveWindow: moveWindow)
                    .padding(.leading, isLarge ? 0 : Self.arrowInset)
            }
            if !isLarge {
                controls
                    .padding(.leading, showsVideo ? 0 : Self.arrowInset)
                    .padding(.trailing, Self.spacing)
                    .contentShape(Rectangle())
                    .gesture(moveWindow)
            }
        }
    }

    private func panelShape(radius: CGFloat, attached: Bool) -> UnevenRoundedRectangle {
        let squareEdge = attached && abs(drag.width) < 1
        let rightIsTrailing = layoutDirection == .leftToRight
        let leadingRadius = squareEdge && trailing != rightIsTrailing ? 0 : radius
        let trailingRadius = squareEdge && trailing == rightIsTrailing ? 0 : radius
        return UnevenRoundedRectangle(topLeadingRadius: leadingRadius, bottomLeadingRadius: leadingRadius,
            bottomTrailingRadius: trailingRadius, topTrailingRadius: trailingRadius)
    }

    private func dockArrow(moveWindow: some Gesture) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .compatibleSnappy) { docked.toggle() }
        } label: {
            Image(systemName: trailing != docked ? "chevron.right" : "chevron.left")
                .font(.system(size: docked ? AppControlMetrics.iconSize : 11, weight: .semibold))
                .foregroundStyle(docked ? .primary : .secondary)
                .frame(width: Self.buttonWidth, height: Self.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ToolText.text(docked ? "expand_player" : "dock_player"))
        .highPriorityGesture(moveWindow)
    }

    private func videoPreview(width: CGFloat, height: CGFloat, enlarged: Bool, buttonInset: CGFloat, moveWindow: some Gesture) -> some View {
        let minimal = width < 260 || height - buttonInset < 152
        return Group {
            if let page = session.pagePlayer { PageVideoSurface(source: page).id(ObjectIdentifier(page)) }
            else if let playback = session.soulo { MatroskaSurface(playback: playback, primary: false) }
            else { InlineVideoSurface(countsAsPlayerSurface: false) }
        }
        .allowsHitTesting(enlarged && session.showingPageAd)
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: enlarged ? 0 : 7))
        .frame(height: max(height, 44))
        .overlay(alignment: .bottom) {
            if #available(iOS 26, *), enlarged, session.pagePlayer == nil, let url = session.url {
                VideoCaptionOverlay(url: url, elapsed: session.elapsed, compact: true)
                    .padding(.bottom, minimal ? 6 : 56).allowsHitTesting(false)
            }
        }
        .overlay {
            if enlarged && session.showingPageAd {
                PageAdControls(fullscreen: false, close: session.stop, resize: expandPlayer)
                    .opacity(windowMotion == nil ? 1 : 0)
                    .padding(.top, buttonInset + 4)
                    .highPriorityGesture(moveWindow)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if enlarged {
                EmbeddedVideoControls(session: session, visibility: videoControls, elapsed: session.elapsed, duration: session.duration,
                    playing: session.soulo?.showsPlaying ?? session.playing,
                    buffering: session.showsPlaybackWait,
                    startup: session.pagePlayer?.startupInterval,
                    cacheProgress: session.soulo?.videoCacheProgress ?? session.videoCacheProgress,
                    toggle: session.toggle, seek: session.seek, fullscreen: expandPlayer,
                    shrink: toggleVideoSize, close: session.stop, buttonInset: buttonInset, minimal: minimal, moveWindow: moveWindow) {
                        if pip.supported, session.pagePlayer == nil { pictureInPictureButton }
                    }
                    // Keep the gesture surface mounted while moving the window.
                    .opacity(windowMotion == nil ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: windowMotion != nil)
            } else {
                Button(action: expandPlayer) {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ToolText.text("expand_player"))
                .accessibilityIdentifier("media.mini.open")
                .highPriorityGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { seekPreview = seekTarget($0.translation) }
                        .onEnded {
                            if let target = seekTarget($0.translation) { session.seek(target) }
                            seekPreview = nil
                        }
                )
                .accessibilityHint(ToolText.text("position"))
            }
        }
        .clipped()
    }

    private func seekTarget(_ translation: CGSize) -> Double? {
        guard abs(translation.width) > abs(translation.height) else { return nil }
        return MiniPlayerDocking.seekTarget(current: session.elapsed, duration: session.duration, translation: translation.width)
    }

    private func toggleVideoSize() {
        withAnimation(reduceMotion ? nil : .compatibleSnappy) { enlarged.toggle() }
    }

    private var pictureInPictureButton: some View {
        Button {
            if session.soulo != nil { session.restoreSystemFromSoulo(pictureInPicture: true) }
            else { pip.requestStart() }
        } label: {
            Group {
                if session.souloSystemAvailabilityPending || pip.launching { ProgressView().controlSize(.small) }
                else { Image(systemName: VideoPlayerSymbols.mini).font(.system(size: 17)) }
            }.frame(width: Self.buttonWidth, height: Self.buttonWidth)
        }.buttonStyle(.plain)
            .accessibilityLabel(ToolText.text("media_pip"))
            .accessibilityValue(session.souloSystemAvailabilityPending ? ToolText.text("loading") : "")
            .accessibilityIdentifier("media.mini.picture-in-picture")
            .disabled(pip.launching || (session.soulo != nil && !session.souloSystemAvailable))
    }

    private var controls: some View {
        HStack(spacing: showsVideo ? Self.spacing : 6) {
            if !showsVideo {
                Image(systemName: "waveform").foregroundStyle(Color.themePrimary)
                Button { session.expanded = true } label: {
                    Text(session.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("media.mini.open-audio")
            }
            if showsVideo {
                Button(action: toggleVideoSize) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 16, weight: .medium))
                    .frame(width: Self.buttonWidth, height: Self.buttonWidth)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ToolText.text("media_mini_enlarge"))
                .accessibilityIdentifier("media.mini.resize")
            }
            if showsVideo, session.hasVideo, pip.supported, session.pagePlayer == nil { pictureInPictureButton }
            Button { session.toggle() } label: {
                CompactIconLabel(systemImage: session.playing ? "pause.fill" : "play.fill")
            }.buttonStyle(.plain)
                .accessibilityLabel(ToolText.text(session.playing ? "pause" : "play"))
            Button { session.stop() } label: {
                CompactIconLabel(systemImage: "xmark")
            }.buttonStyle(.plain).accessibilityLabel(ToolText.text("close"))
        }
        .frame(height: Self.rowHeight)
    }
}

struct MediaPlaybackSurface: View {
    @ObservedObject private var session = MediaSession.shared
    var fullscreen = false
    var onTap: (() -> Void)?
    var body: some View {
        if session.hasVideo {
            if session.retainedPiPController != nil {
                // A native full-screen player's PiP still owns video rendering.
                // Attaching a second AVPlayerLayer here would interrupt that window.
                Label(ToolText.text("media_pip"), systemImage: VideoPlayerSymbols.mini)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
            } else {
                InlineVideoSurface(fullscreen: fullscreen, onTap: onTap)
            }
        } else {
            VStack(spacing: 24) {
                Spacer()
                Image(systemName: "waveform")
                    .font(.system(size: 72, weight: .light))
                    .foregroundStyle(Color.themePrimary)
                    .frame(width: 180, height: 180)
                    .background(Color.themePrimary.opacity(0.09), in: RoundedRectangle(cornerRadius: 36))
                VStack(spacing: 8) {
                    Text(session.title).font(.title2.weight(.semibold)).multilineTextAlignment(.center).lineLimit(3)
                    Text(
                        session.pageURL?.host
                            ?? (session.url?.isFileURL == true ? ToolText.text("local_media") : session.url?.host ?? "")
                    )
                    .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.horizontal, 28)
                Spacer()
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle()).onTapGesture { onTap?() }
                .onAppear { session.playerSurfaces += 1 }
                .onDisappear { session.playerSurfaces = max(0, session.playerSurfaces - 1) }
        }
    }
}
struct AirPlayRoutePicker: UIViewRepresentable {
    var prioritizesVideoDevices = false
    var presentRequested: Binding<Bool>?
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = prioritizesVideoDevices
        view.accessibilityLabel = "AirPlay"
        view.accessibilityIdentifier = "media.airplay.routePicker"
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        view.prioritizesVideoDevices = prioritizesVideoDevices
        if let presentRequested, presentRequested.wrappedValue { context.coordinator.present(view, request: presentRequested) }
    }
    static func dismantleUIView(_ view: AVRoutePickerView, coordinator: Coordinator) { coordinator.task?.cancel() }
    @MainActor final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var task: Task<Void, Never>?
        private var beganPresentation = false
        nonisolated func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            Task { @MainActor [weak self] in self?.beganPresentation = true }
        }
        func present(_ view: AVRoutePickerView, request: Binding<Bool>) {
            guard task == nil else { return }
            task = Task { @MainActor [weak self, weak view] in
                defer { self?.task = nil }
                for _ in 0..<40 {
                    guard !Task.isCancelled, request.wrappedValue, let view else { return }
                    if let window = view.window, window.windowScene?.activationState == .foregroundActive,
                       !view.bounds.isEmpty, !view.isHidden,
                       let controller = VideoOrientation.topController(in: window),
                       controller.transitionCoordinator == nil, !controller.isBeingPresented, !controller.isBeingDismissed,
                       let button = view.subviews.compactMap({ $0 as? UIButton }).first {
                        request.wrappedValue = false
                        self?.beganPresentation = false
                        button.sendActions(for: .touchUpInside)
                        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                        if self?.beganPresentation == false { button.sendActions(for: .primaryActionTriggered) }
                        return
                    }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                request.wrappedValue = false
            }
        }
        deinit { task?.cancel() }
    }
}

// Present from the visible page so expanding the floating player preserves
// the user's directory and the existing back stack.
private struct MediaPlayerNavigation: ViewModifier {
    var enabled: Bool
    @Environment(\.libraryPageIsActive) private var libraryPageIsActive
    @ObservedObject private var session = MediaSession.shared
    @StateObject private var presentation = MediaPlayerNavigationContext()
    @State private var showingPlayer = false
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17.0, *), !enabled { content } else { presenting(content) }
    }
    private func presenting(_ content: Content) -> some View {
        content
            .background { MediaPlayerNavigationAnchor(context: presentation).allowsHitTesting(false) }
            .task(id: session.expanded && libraryPageIsActive) {
                guard session.expanded, libraryPageIsActive else { return }
                // Retained pager content does not reliably receive another
                // onAppear after a destination is popped. Use the actual top
                // navigation controller, and allow an in-flight pop to finish.
                for _ in 0..<80 {
                    guard !Task.isCancelled, session.expanded else { return }
                    if !showingPlayer, presentation.canPresent {
                        if #unavailable(iOS 17.0) {
                            if presentation.presentLegacyPlayer() { session.expanded = false }
                            return
                        }
                        // Only the active page may consume the shared request.
                        session.expanded = false
                        showingPlayer = true
                        return
                    }
                    do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                }
            }
            .modifier(NativePlayerDestination(isPresented: $showingPlayer))
    }
}

@MainActor private final class MediaPlayerNavigationContext: ObservableObject {
    weak var anchor: UIView?
    private var navigation: UINavigationController? {
        var responder: UIResponder? = anchor
        while let current = responder {
            if let controller = current as? UIViewController, let navigation = controller.navigationController { return navigation }
            responder = current.next
        }
        return nil
    }
    func presentLegacyPlayer() -> Bool {
        guard canPresent, let navigation else { return false }
        navigation.pushViewController(UIHostingController(rootView: LegacyPlayerPage()), animated: true)
        return true
    }
    var canPresent: Bool {
        guard let anchor, anchor.window?.isKeyWindow == true else { return false }
        var responder: UIResponder? = anchor
        while let current = responder {
            if let controller = current as? UIViewController, let navigation = controller.navigationController {
                guard let top = navigation.topViewController, navigation.transitionCoordinator == nil,
                      !top.isBeingDismissed, top.presentedViewController == nil,
                      let visibleView = top.viewIfLoaded else { return false }
                return anchor.isDescendant(of: visibleView)
            }
            responder = current.next
        }
        return false
    }
}

private struct MediaPlayerNavigationAnchor: UIViewRepresentable {
    let context: MediaPlayerNavigationContext
    func makeUIView(context: Context) -> UIView {
        let view = UIView(); view.isUserInteractionEnabled = false
        self.context.anchor = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { self.context.anchor = view }
}

extension View {
    func mediaPlayerNavigation(enabled: Bool = true) -> some View { modifier(MediaPlayerNavigation(enabled: enabled)) }
}

private struct NativePlayerDestination: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.navigationDestination(isPresented: $isPresented) {
                MediaPlayerPage().toolbar(.hidden, for: .navigationBar)
            }
        } else { content }
    }
}

private struct LegacyPlayerPage: View {
    @ObservedObject private var language = LanguageManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    var body: some View {
        MediaPlayerPage().toolbar(.hidden, for: .navigationBar)
            .environmentObject(language).environmentObject(theme)
            .environment(\.locale, language.locale)
            .environment(\.layoutDirection, language.locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight)
            .tint(Color.themePrimary)
            .accentColor(Color.themePrimary)
    }
}

struct InlineVideoSurface: UIViewRepresentable {
    @ObservedObject private var session = MediaSession.shared
    var countsAsPlayerSurface = true
    var fullscreen = false
    var onTap: (() -> Void)?
    init(countsAsPlayerSurface: Bool = true, fullscreen: Bool = false, onTap: (() -> Void)? = nil) {
        self.countsAsPlayerSurface = countsAsPlayerSurface; self.fullscreen = fullscreen; self.onTap = onTap
    }
    final class Host: SessionVideoGestureView {
        let attachment = UUID()
        var countsAsPlayerSurface = true
        var fullscreen = false
        var onTap: (() -> Void)?
        var doubleTap: UITapGestureRecognizer?
        private var lastDoubleTap: CFTimeInterval = 0
        weak var video: MediaPictureInPicture.Surface?
        override func willRemoveSubview(_ subview: UIView) {
            // The primary host may reparent a surface first mounted by the thumbnail.
            if subview === video { video = nil }
            super.willRemoveSubview(subview)
        }
        func mountVideoIfNeeded() {
            guard window != nil, !bounds.isEmpty, video?.superview !== self, video?.window == nil,
                  let surface = MediaSession.shared.pictureInPicture.attach(id: attachment,
                      primary: countsAsPlayerSurface, fullscreen: fullscreen) else { return }
            video = surface
            addSubview(surface)
        }
        @objc func handleTap() {
            if CACurrentMediaTime() - lastDoubleTap > 0.25 { onTap?() }
        }
        @objc func handleDoubleTap() {
            lastDoubleTap = CACurrentMediaTime()
            MediaSession.shared.toggle()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            mountVideoIfNeeded()
            // The old host can still receive layout callbacks after a handoff.
            guard let video, video.superview === self, !bounds.isEmpty else { return }
            video.transform = .identity
            video.frame = bounds
            video.transform = CGAffineTransform(scaleX: MediaSession.shared.mirrored ? -1 : 1, y: 1)
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { setNeedsLayout() }
        }
    }
    func makeUIView(context: Context) -> Host {
        let host = Host()
        host.countsAsPlayerSurface = countsAsPlayerSurface
        host.fullscreen = fullscreen
        host.onTap = onTap
        host.backgroundColor = .black
        if countsAsPlayerSurface {
            let hold = host.installPlaybackGestures()
            let tap = UITapGestureRecognizer(target: host, action: #selector(Host.handleTap))
            tap.require(toFail: hold)
            let doubleTap = UITapGestureRecognizer(target: host, action: #selector(Host.handleDoubleTap))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.name = "SouloInlinePlaybackDoubleTap"
            doubleTap.isEnabled = onTap != nil
            host.doubleTap = doubleTap; host.addGestureRecognizer(doubleTap)
            host.addGestureRecognizer(tap)
            Task { @MainActor in MediaSession.shared.playerSurfaces += 1 }
        }
        return host
    }
    func updateUIView(_ view: Host, context: Context) {
        view.onTap = onTap; view.doubleTap?.isEnabled = onTap != nil
        view.setNeedsLayout()
    }
    static func dismantleUIView(_ view: Host, coordinator: Void) {
        // The session keeps the source layer alive while system PiP is active.
        if view.video?.superview === view { view.video?.removeFromSuperview() }
        Task { @MainActor in
            MediaSession.shared.pictureInPicture.detach(id: view.attachment)
            if view.countsAsPlayerSurface {
                MediaSession.shared.endTemporaryRate()
                MediaSession.shared.playerSurfaces = max(0, MediaSession.shared.playerSurfaces - 1)
            }
        }
    }
}

/// The same controls and PiP source are used by file, download and web-resource previews.
private struct ExtendedMediaTransfer {
    let source: DownloadPlaybackSource
    let originalURL: URL
    let title: String
    let context: VideoPlaybackRequestContext
    let prepared: SouloMediaPlaybackSource
    let time: Double
    let playing: Bool
    var rate: Float? = nil
}

private struct PendingSouloPlayback {
    let id = UUID()
    let time: Double
    let playing: Bool
    let reportsFailure: Bool
}

struct MediaPlaybackContent: View {
    var videoOptions: FileVideoOptions?
    var showEpisodes: (() -> Void)?
    var airPlayRequested: Binding<Bool>?
    var initialSouloPlayback: (time: Double, playing: Bool)?
    var initialSouloSource: DownloadPlaybackSource?
    var initialRate: Float?
    var restoredSoulo: MatroskaPlayback?
    var initialFullscreen = false
    var initialFullscreenLandscape: Bool?
    var handoffLoadingOrientation: (() -> Void)?
    var fullscreenOnly = false
    var initialSystemPlayer = false
    var initialEpisodes = false
    var initialTitle: String?
    var audioOnly = false
    var ownsExplicitSource = false
    var externalPlaylist: FileVideoPlaylist?
    var onFullscreenClose: (() -> Void)?
    var downloadAction: (() -> Void)?
    var downloadIsVideo = true
    var historyRecovery: WebVideoHistoryRecovery?
    var retryWebPlayback: (() -> Void)?
    @AppStorage(VideoPlaybackPreferences.showsWebDownloadControlsKey) private var showsVideoDownloadControls = true
    @ObservedObject private var session = MediaSession.shared
    @ObservedObject private var pip = MediaSession.shared.pictureInPicture
    @StateObject private var controls = VideoControlsVisibility()
    @State private var transfer: ExtendedMediaTransfer?
    @State private var switchTask: Task<Void, Never>?
    @State private var pendingSouloPlayback: PendingSouloPlayback?
    @State private var isVisible = false
    @State private var switchError: String?
    @State private var ownAirPlayRequest = false
    @State private var appliedInitialPlayer = false
    @State private var appliedSource: ObjectIdentifier?
    @State private var preserveFullscreen = false
    @State private var episodesVisible = false
    @State private var showingFullScreen = false
    private var showsMusic: Bool {
        audioOnly || (session.isVideoAudioMode && appliedInitialPlayer && session.soulo == nil)
    }
    @State private var playbackWindow = VideoPlaybackWindow()
    @State private var frame: CapturedMediaFrame?
    @State private var capturing = false
    @State private var captureTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    private func restoreExistingSouloPlayback() {
        guard !appliedInitialPlayer, let playback = restoredSoulo,
              let prepared = playback.preparedPlaybackSource else { return }
        let source = prepared.native
        transfer = ExtendedMediaTransfer(source: source, originalURL: session.url ?? prepared.url,
            title: session.title,
            context: playback.playbackRequestContext ?? VideoPlaybackRequestContext(
                url: prepared.url, referrer: source.pageURL, userAgent: AppConstants.mobileWebViewUserAgent, cookies: []),
            prepared: prepared, time: playback.elapsed, playing: playback.isPlaybackRequested)
        appliedInitialPlayer = true
    }

    private func fullscreen() {
        showingFullScreen = true
    }

    private var options: FileVideoOptions? {
        if var videoOptions {
            let notify = videoOptions.fullscreenChanged
            videoOptions.fullscreenChanged = { preserveFullscreen = $0; notify?($0) }
            if pip.supported, session.hasVideo { videoOptions.requestPictureInPicture = { _, _ in pip.requestStart() } }
            videoOptions.download = downloadAction
            videoOptions.downloadIsVideo = downloadIsVideo
            videoOptions.historyRecovery = historyRecovery
            videoOptions.retryWebPlayback = retryWebPlayback
            videoOptions.fullscreenOnly = fullscreenOnly || videoOptions.fullscreenOnly
            videoOptions.initialFullscreenLandscape = initialFullscreenLandscape ?? videoOptions.initialFullscreenLandscape
            videoOptions.handoffLoadingOrientation = handoffLoadingOrientation ?? videoOptions.handoffLoadingOrientation
            return videoOptions
        }
        var result = FileVideoOptions(usesSystem: true, systemAvailable: true, playlist: externalPlaylist)
        result.fullscreenChanged = { preserveFullscreen = $0 }
        result.shareURL = session.url
        result.showsEpisodesOnAppear = initialEpisodes
        result.fullscreenOnly = fullscreenOnly
        result.initialFullscreenLandscape = initialFullscreenLandscape
        result.handoffLoadingOrientation = handoffLoadingOrientation
        if let onFullscreenClose { result.closePlayback = { _ in onFullscreenClose() } }
        result.airPlayPresentation = airPlayRequested ?? $ownAirPlayRequest
        result.download = downloadAction
        result.downloadIsVideo = downloadIsVideo
        result.historyRecovery = historyRecovery
        result.retryWebPlayback = retryWebPlayback
        if pip.supported, session.hasVideo { result.requestPictureInPicture = { _, _ in pip.requestStart() } }
        return result
    }

    private func switchToSoulo(time: Double, playing: Bool, reportsFailure: Bool = true) {
        pendingSouloPlayback = PendingSouloPlayback(time: time, playing: playing, reportsFailure: reportsFailure)
        startPendingSouloPlayback()
    }

    private func startPendingSouloPlayback() {
        guard isVisible || transfer != nil || preserveFullscreen, let request = pendingSouloPlayback else { return }
        guard switchTask == nil, let source = initialSouloSource ?? session.playbackTransferSource() else { return }
        let intentRevision = session.playbackIntentRevision
        let explicitSource = initialSouloSource != nil, item = session.player.currentItem
        guard explicitSource || item != nil else { return }
        let explicitURL = source.asset.url.isFileURL ? source.asset.url : (source.webMediaContext?.resource.url ?? source.asset.url)
        let originalURL = explicitSource ? explicitURL : (session.url ?? source.asset.url)
        let title = explicitSource ? (initialTitle ?? source.pageURL?.host ?? source.asset.url.lastPathComponent) : session.title
        switchTask = Task { @MainActor in
            defer {
                switchTask = nil
                // A fullscreen dismissal can deliver onAppear before the
                // cancelled operation has unwound. Resume the pending choice
                // only after its owning playback view is visible again.
                if isVisible || transfer != nil || preserveFullscreen, pendingSouloPlayback != nil { startPendingSouloPlayback() }
            }
            do {
                let (prepared, context) = try await SouloMediaPlaybackSource.prepareTransfer(native: source, originalURL: originalURL)
                guard pendingSouloPlayback?.id == request.id else { return }
                guard explicitSource || session.player.currentItem === item else { pendingSouloPlayback = nil; return }
                // Keep the asset/cache/authentication context alive before the
                // native session releases it, including private playback leases.
                let next = ExtendedMediaTransfer(source: source, originalURL: originalURL, title: title,
                                                  context: context, prepared: prepared,
                                                  time: explicitSource ? request.time : session.elapsed,
                                                  playing: session.playbackIntentRevision == intentRevision ? request.playing : session.isPlaybackRequested,
                                                  rate: explicitSource ? initialRate : session.rate)
                pendingSouloPlayback = nil
                // The replacement stops the native session when it opens,
                // keeping its source leased until the new view takes ownership.
                transfer = next
                if explicitSource { historyRecovery?.onSourcePreparationFinished?() }
            } catch is CancellationError { }
            catch {
                guard pendingSouloPlayback?.id == request.id else { return }
                pendingSouloPlayback = nil
                if explicitSource { historyRecovery?.onSourcePreparationFinished?() }
                if request.reportsFailure {
                    if !originalURL.isFileURL, let recover = historyRecovery?.onStartupFailure { recover(originalURL) }
                    else { switchError = ToolText.text("media_unavailable") }
                }
            }
        }
    }

    private func applyExplicitSouloSource() {
        guard let source = initialSouloSource, appliedSource != ObjectIdentifier(source),
              let initial = initialSouloPlayback else { return }
        appliedSource = ObjectIdentifier(source)
        appliedInitialPlayer = true
        switchTask?.cancel()
        switchToSoulo(time: initial.time, playing: initial.playing)
    }
    private func applyAutomaticPlayback() {
        guard !ownsExplicitSource, !appliedInitialPlayer, !initialSystemPlayer, videoOptions == nil,
              initialSouloPlayback == nil, session.playbackTransferSource() != nil else { return }
        appliedInitialPlayer = true
        switchToSoulo(time: session.elapsed, playing: session.isPlaybackRequested)
    }

    private func souloOptions(_ transfer: ExtendedMediaTransfer) -> FileVideoOptions {
        var result = FileVideoOptions(usesSystem: false, systemAvailable: true, playlist: externalPlaylist)
        // Continue showing the requested episode while the new decoder
        // source is prepared and the previous transfer still owns fullscreen.
        if result.playlist?.resolvingID == nil, let source = initialSouloSource,
           source !== transfer.source, let selectedID = externalPlaylist?.selectedID, !selectedID.isEmpty,
           appliedSource != ObjectIdentifier(source) || pendingSouloPlayback != nil {
            result.playlist?.resolvingID = selectedID
        }
        result.requestAirPlay = { time, playing in
            (airPlayRequested ?? $ownAirPlayRequest).wrappedValue = true
            restoreSystem(transfer, time: time, playing: playing)
        }
        if pip.supported, UTType(filenameExtension: transfer.originalURL.pathExtension)?.conforms(to: .audio) != true {
            result.requestPictureInPicture = { time, playing in
                restoreSystem(transfer, time: time, playing: playing)
                pip.requestStart()
            }
        }
        result.fullscreenChanged = { preserveFullscreen = $0 }
        if let onFullscreenClose { result.closePlayback = { _ in onFullscreenClose() } }
        result.fullscreenOnly = fullscreenOnly
        result.initialFullscreenLandscape = initialFullscreenLandscape
        result.handoffLoadingOrientation = handoffLoadingOrientation
        result.shareURL = transfer.originalURL
        result.download = downloadAction
        result.downloadIsVideo = downloadIsVideo
        result.historyRecovery = historyRecovery
        result.retryWebPlayback = retryWebPlayback
        return result
    }
    private func restoreSystem(_ transfer: ExtendedMediaTransfer, time: Double, playing: Bool) {
        switchTask?.cancel(); pendingSouloPlayback = nil
        session.open(url: transfer.originalURL, title: transfer.title, pageURL: transfer.source.pageURL,
                     asset: transfer.source.asset, webView: transfer.source.webView,
                     persistPosition: transfer.source.persistsPosition, downloadSource: transfer.source,
                     startAt: time, autoplay: playing, initialRate: session.soulo?.rate ?? session.rate)
        self.transfer = nil
        // Present the destination immediately; resolving HLS metadata must not
        // expose a portrait preview between two landscape players.
        if preserveFullscreen { fullscreen() }
    }

    private var playbackControls: some View {
        VStack(spacing: 6) {
            VideoPlaybackControls(elapsed: session.seekPreview ?? session.elapsed, duration: session.duration, rate: session.rate,
                playing: session.playing, identifier: "media.native", options: options, videoLoading: session.videoLoading,
                cacheProgress: session.videoCacheProgress, showEpisodes: showEpisodes ?? { episodesVisible = true }, expand: fullscreen,
                interactionChanged: controls.interaction, scrub: controls.scrub, gestureActive: session.seekPreview != nil,
                seek: session.seek, setRate: { _ = session.setRate($0) })
            if let error = session.error ?? session.startupWarning { VideoPlaybackStatus(message: error, identifier: "media.native.status").foregroundStyle(.secondary) }
        }.padding(20).background(Color(UIColor.secondarySystemGroupedBackground))
    }

    private var playbackPreview: some View {
        MediaPlaybackSurface(onTap: controls.toggle).overlay { NativeVideoHoldSpeedFeedback() }
    }

    var body: some View {
        ZStack {
            if let transfer {
                MatroskaPlayerView(url: transfer.prepared.url, resourceLease: transfer.prepared,
                                   requestContext: transfer.context, title: transfer.title,
                                   persistPosition: transfer.source.persistsPosition, startAt: transfer.time,
                                   autoplay: transfer.playing, initialRate: transfer.rate, options: souloOptions(transfer),
                                   startsFullscreen: preserveFullscreen, audioOnly: audioOnly)
                    .navigationTitle(transfer.title)
            } else if showsMusic, let url = options?.shareURL ?? session.url ?? initialSouloSource?.asset.url {
                MusicPlaybackView(url: url, title: initialTitle ?? session.title, options: options,
                    download: downloadAction, close: onFullscreenClose)
            } else {
                VStack(spacing: 0) {
                    if !showingFullScreen && !fullscreenOnly {
                        playbackPreview
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityIdentifier("media.preview")
                            .modifier(VideoTransportOverlay(visibility: controls, playing: session.playing, buffering: session.showsPlaybackWait,
                                identifier: "media.native.play", duration: session.duration, gestureTime: session.seekPreview, toggle: session.toggle,
                                seek: { session.seek(session.elapsed + $0) }))
                        playbackControls
                    }
                    else {
                        Color.clear.overlay {
                            if fullscreenOnly && !showingFullScreen && !ownsExplicitSource { ProgressView() }
                        }
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if pip.launching {
                HStack(spacing: 8) { ProgressView(); Text(ToolText.text("media_pip")) }
                    .font(.subheadline).padding(12).background(.regularMaterial, in: Capsule())
                    .padding(12).allowsHitTesting(false)
                    .accessibilityIdentifier("media.pip.preparing")
            }
        }
        .alert(ToolText.text("media_pip"), isPresented: Binding(
            get: { pip.errorMessage != nil }, set: { if !$0 { pip.dismissError() } }
        )) { Button(ToolText.text("done")) { pip.dismissError() } } message: { Text(pip.errorMessage ?? "") }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if transfer == nil && !showsMusic {
                    Menu {
                        PlaybackSleepTimerMenu()
                        if let request = options?.requestPictureInPicture {
                            Button { request(session.elapsed, session.playing) } label: {
                                ToolMenuLabel(key: "media_pip", symbol: VideoPlayerSymbols.mini)
                            }.accessibilityIdentifier("media.picture-in-picture")
                        }
                        if let downloadAction, showsVideoDownloadControls || !downloadIsVideo {
                            Button(action: downloadAction) { Label(LanguageManager.shared.localizedString("download"), systemImage: "arrow.down.circle") }
                                .accessibilityIdentifier("media.compact.download")
                        }
                        if session.hasVideo {
                            Toggle(isOn: $session.loop) { ToolMenuLabel(key: "loop", symbol: "repeat.1") }
                            Toggle(isOn: $session.mirrored) {
                                ToolMenuLabel(key: "media_mirror", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                            }
                            Button {
                                capturing = true
                                captureTask = Task {
                                    defer { capturing = false; captureTask = nil }
                                    do { frame = CapturedMediaFrame(image: try await session.captureFrame()) }
                                    catch is CancellationError { }
                                    catch { session.error = error.localizedDescription }
                                }
                            } label: { ToolMenuLabel(key: "media_snapshot", symbol: "camera") }
                            .disabled(capturing)
                        }
                        if let url = transfer?.originalURL ?? session.url {
                            ShareLink(item: url) { ToolMenuLabel(key: "share_media", symbol: "square.and.arrow.up") }
                        }
                        if let url = transfer?.source.pageURL ?? session.pageURL {
                            ShareLink(item: url) { ToolMenuLabel(key: "share_page", symbol: "globe") }
                        }
                        Button(ToolText.text("stop"), role: .destructive) { session.stop(); dismiss() }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityIdentifier("media.options")
                }
            }
        }
        .background(VideoPlaybackWindowReader(context: playbackWindow))
        .background {
            if !showsMusic {
                SessionPlayerController(isPresented: Binding(
                    get: { showingFullScreen },
                    set: { showingFullScreen = $0 }
                ), onDismiss: {}, options: options, videoLandscape: session.hasVideo ? session.videoIsLandscape : nil)
                    .frame(width: 0, height: 0)
            }
        }
        .onDisappear {
            if isVisible { session.playerPages = max(0, session.playerPages - 1) }
            isVisible = false
            captureTask?.cancel(); switchTask?.cancel(); session.endTemporaryRate()
        }
        .onAppear {
            if !isVisible { session.playerPages += 1 }
            isVisible = true
            if !appliedInitialPlayer && initialFullscreen { preserveFullscreen = true }
            restoreExistingSouloPlayback()
            if initialSystemPlayer, initialFullscreen, !appliedInitialPlayer {
                appliedInitialPlayer = true; fullscreen()
            }
            applyExplicitSouloSource()
            applyAutomaticPlayback()
            startPendingSouloPlayback()
        }
        .task(id: initialSouloSource.map(ObjectIdentifier.init)) { applyExplicitSouloSource() }
        .onCompatibleChange(of: session.url) { _, _ in if isVisible { applyAutomaticPlayback() } }
        .onCompatibleChange(of: session.hasVideo, initial: true) { _, hasVideo in
            guard !audioOnly, hasVideo, (isVisible || showingFullScreen || preserveFullscreen), !appliedInitialPlayer else { return }
            guard !ownsExplicitSource || initialSouloSource != nil else { return }
            if initialSystemPlayer {
                appliedInitialPlayer = true
                if initialFullscreen { preserveFullscreen = true; fullscreen() }
                return
            }
            guard initialSouloPlayback == nil || initialSouloSource != nil else { return }
            let initial = initialSouloPlayback ?? (videoOptions == nil
                ? (time: session.elapsed, playing: session.isPlaybackRequested) : nil)
            guard let initial else { return }
            appliedInitialPlayer = true
            switchToSoulo(time: initial.time, playing: initial.playing, reportsFailure: initialSouloPlayback != nil)
        }
        .modifier(VideoOrientationErrorAlert(message: $switchError))
        .modifier(FileVideoEpisodeDrawer(isPresented: $episodesVisible, playlist: externalPlaylist))
        .sheet(item: $frame) { item in MediaFrameShare(image: item.image) }

    }
}

private struct CapturedMediaFrame: Identifiable {
    let id = UUID()
    let image: UIImage
}
private struct MediaFrameShare: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }
    func updateUIViewController(_ view: UIActivityViewController, context: Context) {}
}

struct ToolMenuLabel: View {
    let key: String
    let symbol: String

    var body: some View {
        Label(ToolText.text(key), systemImage: symbol)
    }
}
