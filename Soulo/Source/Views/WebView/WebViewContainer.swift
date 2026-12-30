import SwiftUI
import CoreData
import SafariServices
import Combine
import Translation

private struct BrowserEpisodeDock: View {
    private struct DockShape: Shape {
        enum Side { case left, right }
        let squareEdge: Side?

        func path(in rect: CGRect) -> Path {
            let roundedCorners: UIRectCorner
            switch squareEdge {
            case .left: roundedCorners = [.topRight, .bottomRight]
            case .right: roundedCorners = [.topLeft, .bottomLeft]
            case nil: roundedCorners = .allCorners
            }
            return Path(UIBezierPath(roundedRect: rect, byRoundingCorners: roundedCorners,
                                     cornerRadii: CGSize(width: 14, height: 14)).cgPath)
        }
    }

    let bottomClearance: CGFloat
    let open: () -> Void
    @AppStorage("web_episode_dock_edge") private var edge = "right"
    @AppStorage("web_episode_dock_fraction") private var fraction = 0.62
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragTranslation: CGSize? = nil

    var body: some View {
        GeometryReader { geometry in
            let size: CGFloat = 48
            let left = min(size / 2, geometry.size.width / 2)
            let right = max(left, geometry.size.width - left)
            let top = min(size / 2 + 12, geometry.size.height / 2)
            let bottom = max(top, geometry.size.height - max(96, bottomClearance) - size / 2)
            let x = edge == "left" ? left : right
            let y = top + (bottom - top) * min(1, max(0, fraction))
            let dragging = dragTranslation != nil
            let offset = dragTranslation ?? .zero
            let shape = DockShape(squareEdge: dragging ? nil : (edge == "left" ? .left : .right))
            Image(systemName: "list.number")
                .font(.system(size: 19, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color(red: 0.38, green: 0.65, blue: 1))
                .frame(width: size, height: size)
                .background(Color(white: 0.16).opacity(0.88), in: shape)
                .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
                .contentShape(shape)
                .gesture(
                    DragGesture(minimumDistance: 8, coordinateSpace: .global)
                        .updating($dragTranslation) { value, translation, _ in translation = value.translation }
                        .onEnded { value in
                            edge = x + value.translation.width < geometry.size.width / 2 ? "left" : "right"
                            if bottom > top {
                                fraction = min(1, max(0, (y + value.translation.height - top) / (bottom - top)))
                            }
                        }
                        .exclusively(before: TapGesture().onEnded { _ in open() })
                )
                .accessibilityLabel(ToolText.text("episodes"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { open() }
                .position(
                    x: min(right, max(left, x + offset.width)),
                    y: min(bottom, max(top, y + offset.height))
                )
                .animation(dragging || reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86), value: dragging)
        }
    }
}

enum BrowserChromeLayout {
    static let controlHeight: CGFloat = 40
    static let compactPillHeight: CGFloat = 24
    static let compactAddressFontSize: CGFloat = 13
    static let accessoryHeight: CGFloat = 32
    static let bottomSpacing: CGFloat = 16
    static let phoneToolbarLift: CGFloat = 10
    static let toolbarItemSpacing: CGFloat = 4
    static let toolbarSidePadding: CGFloat = 10
    static let toolbarOuterPadding: CGFloat = 4
    static let pageContentClearance: CGFloat = 8

    // Keep the saved percentage and the two end sizes, with a larger 100% baseline.
    static func toolbarSurfaceScale(scale: CGFloat) -> CGFloat {
        let range = BrowserToolbarConfigurationService.sizeRange
        let progress = scale <= 1
            ? (scale - range.lowerBound) / (1 - range.lowerBound)
            : (range.upperBound - scale) / (range.upperBound - 1)
        return scale + 0.10 * max(0, progress)
    }

    static func toolbarContentScale(scale: CGFloat) -> CGFloat {
        toolbarSurfaceScale(scale: min(scale, 1))
    }

    static func toolbarButtonDiameter(scale: CGFloat) -> CGFloat {
        AppControlMetrics.iconDiameter * toolbarSurfaceScale(scale: scale)
    }

    static let buttonGap = AppControlMetrics.minimumHitSize + toolbarItemSpacing - toolbarButtonDiameter(scale: 1)
    static let tabDockDiameter: CGFloat = 44

    // Keep the default gap as the glass grows. Small buttons retain their full hit area.
    static func toolbarButtonWidth(scale: CGFloat) -> CGFloat {
        max(AppControlMetrics.minimumHitSize, toolbarButtonDiameter(scale: scale) + buttonGap - toolbarItemSpacing)
    }

    static func toolbarPillHeight(scale: CGFloat, compact: Bool = false) -> CGFloat {
        compact ? compactPillHeight : controlHeight * toolbarSurfaceScale(scale: scale)
    }

    // Budget for both automatic actions before language or media detection
    // finishes. Their tap targets then stay put when one replaces the other.
    static let addressSlotWidth: CGFloat = 29
    static let addressDividerWidth: CGFloat = 0.5

    static func addressSlots(width: CGFloat, pinned: Int, canPair: Bool) -> (minimum: CGFloat, button: CGFloat) {
        let dividers = CGFloat(pinned + 1) * addressDividerWidth
        let count = CGFloat(pinned + (canPair ? 2 : 1))
        let minimumButton: CGFloat = 24
        let minimum = max(120, AppControlMetrics.minimumHitSize + minimumButton * count + dividers)
        let preferredText = AppControlMetrics.minimumHitSize + 2 * toolbarSidePadding
        let button = (max(width, minimum) - preferredText - dividers) / count
        return (minimum, min(addressSlotWidth, max(minimumButton, button)))
    }

    static func addressActionHeight(scale: CGFloat) -> CGFloat {
        accessoryHeight * toolbarSurfaceScale(scale: scale)
    }

    static func toolbarHitHeight(scale: CGFloat, compact: Bool = false) -> CGFloat {
        max(AppControlMetrics.minimumHitSize, toolbarPillHeight(scale: scale, compact: compact))
    }

    static func showsBottomToolbar(
        isActiveTab: Bool,
        isFullscreen: Bool,
        isManuallyHidden: Bool = false
    ) -> Bool {
        isActiveTab && !isFullscreen && !isManuallyHidden
    }

    static func showsFloatingMore(
        isActiveTab: Bool,
        isFullscreen: Bool,
        isManuallyHidden: Bool
    ) -> Bool {
        isActiveTab && !isFullscreen && isManuallyHidden
    }

    static func bottomToolbarHeight(
        isActiveTab: Bool,
        isFullscreen: Bool,
        bottomLift: CGFloat = 0,
        scale: CGFloat = 1
    ) -> CGFloat {
        guard showsBottomToolbar(isActiveTab: isActiveTab, isFullscreen: isFullscreen) else {
            return 0
        }
        return toolbarPillHeight(scale: scale) + bottomSpacing + bottomLift
    }

    static func pageBottomClearance(
        reportedSafeArea: CGFloat,
        windowSafeArea: CGFloat,
        visibleToolbarHeight: CGFloat
    ) -> CGFloat {
        let safeArea = max(max(reportedSafeArea, windowSafeArea), 0)
        let toolbarClearance = max(visibleToolbarHeight, 0) > 0
            ? visibleToolbarHeight + pageContentClearance
            : 0
        return max(safeArea, toolbarClearance)
    }

    static func pageViewportBottomInset(
        isActiveTab: Bool,
        isVideoPage: Bool,
        showsBottomToolbar: Bool,
        bottomClearance: CGFloat
    ) -> CGFloat {
        guard isActiveTab, isVideoPage || showsBottomToolbar else { return 0 }
        return max(bottomClearance, 0)
    }
}

extension View {
    func browserToolbarButtonSlot(scale: CGFloat) -> some View {
        let height = BrowserChromeLayout.toolbarHitHeight(scale: scale)
        // A narrow split view may need some of the extra width for the address controls.
        return frame(minWidth: AppControlMetrics.minimumHitSize,
                     maxWidth: BrowserChromeLayout.toolbarButtonWidth(scale: scale),
                     minHeight: height, maxHeight: height)
    }
}

enum BrowserToolbarSwipeEvent {
    case moved(CGFloat)
    case ended(CGFloat, projected: CGFloat)
    case cancelled
}

struct BrowserToolbarAddressBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

enum BrowserToolbarTabBoundary: Hashable {
    case first, last, only

    var title: String {
        switch self {
        case .first: FeatureText.text("First tab")
        case .last: FeatureText.text("Last tab")
        case .only: FeatureText.text("Only one tab is open")
        }
    }
}

struct BrowserToolbarTabTransition {
    struct Preview {
        let offset: CGFloat
        let model: WebViewModel
        let title: String
    }

    let offset: CGFloat
    let addressSwipe: BrowserToolbarAddressSwipe
    let itemProgress: CGFloat
    let preview: Preview?
}

private struct ToolbarTabPreview: View {
    @ObservedObject var model: WebViewModel
    let title: String
    let topInset: CGFloat

    var body: some View {
        WebPageEdgeBackground(model: model).overlay {
            if let image = model.snapshot {
                RestoringPageSnapshot(image: image, topInset: topInset)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "globe").font(.title)
                    Text(title).font(.subheadline).lineLimit(2)
                }
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(24)
            }
        }
        .task(id: ObjectIdentifier(model)) {
            await model.loadSnapshotIfNeeded(maximumPixelSize: 1024)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
private final class ToolbarPageDismissal: ObservableObject {
    struct Presentation {
        var distance: CGFloat = 0
        var opacity: Double = 1
        var progress: CGFloat { min(1, distance / 150) }
        var scale: CGFloat { 1 - 0.24 * progress }
        var offsetY: CGFloat { -distance * 0.74 }
        var cornerRadius: CGFloat { 26 * progress }
    }

    @Published var presentation = Presentation()
    @Published var preview: BrowserToolbarTabTransition.Preview?
    var isClosing = false
    @Published var track = AddressSwipeTrack()
    var completion: Task<Void, Never>?

    func reset() {
        completion?.cancel()
        completion = nil
        presentation = Presentation()
        preview = nil
        isClosing = false
        track = AddressSwipeTrack()
    }
}

private struct AddressSwipeFeedback: View {
    @ObservedObject var dismissal: ToolbarPageDismissal
    let actionAt: (AddressSwipeSlot) -> BrowserSwipeAction
    let available: (BrowserSwipeAction) -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let track = dismissal.track
        if track.visible {
            let unavailable = Set(AddressSwipeSlot.allCases.filter { !available(actionAt($0)) })
            let active = unavailable.contains(track.slot) ? nil : track.slot
            let tint: Color = actionAt(track.slot) == .closeTab ? .red : .themePrimary
            VStack(spacing: 4) {
                AddressSwipeStrip { slot in
                    let action = actionAt(slot)
                    let selected = active == slot
                    let armed = selected && track.armed
                    let tile = RoundedRectangle(cornerRadius: 18, style: .continuous)
                    VStack(spacing: 5) {
                        Image(systemName: action.symbol)
                            .font(.system(size: 19, weight: .semibold))
                            .frame(height: 24)
                            .scaleEffect(armed && !reduceMotion ? 1.1 : 1)
                        Text(action.addressTitle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(2).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(armed ? .white : selected ? tint : Color.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, verticalSizeClass == .compact ? 5 : 9)
                    .padding(.horizontal, 4)
                    .background {
                        tile.fill(.regularMaterial)
                            .overlay(tile.fill(tint.opacity(armed ? 1 : selected ? 0.12 : 0)))
                            .overlay(tile.strokeBorder(selected ? tint.opacity(0.18) : Color.primary.opacity(0.07),
                                                       lineWidth: 0.8))
                            .shadow(color: .black.opacity(0.13), radius: 6, y: 2)
                    }
                    .padding(.horizontal, 3)
                    .opacity(unavailable.contains(slot) ? 0.36 : 1)
                    .accessibilityIdentifier("browser.address-swipe." + slot.rawValue)
                }
                .fixedSize(horizontal: false, vertical: true)
                AddressSwipeGuide(active: active, tint: tint, unavailable: unavailable)
            }
            .frame(maxWidth: 288)
            .padding(.horizontal, 10)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: track)
        }
    }
}

private struct ToolbarPageDismissalMotion: ViewModifier {
    @ObservedObject var dismissal: ToolbarPageDismissal
    let topInset: CGFloat
    let bottomBleed: CGFloat

    func body(content: Content) -> some View {
        let presentation = dismissal.presentation
        content
            .clipShape(DismissalOutline(radius: presentation.cornerRadius, bottomBleed: bottomBleed * (1 - presentation.progress)))
            .scaleEffect(presentation.scale)
            .offset(y: presentation.offsetY)
            .opacity(presentation.opacity)
            .background {
                if let preview = dismissal.preview {
                    ToolbarTabPreview(model: preview.model, title: preview.title, topInset: topInset)
                        .overlay(Color.themeGroupedBg.opacity(0.14))
                        .opacity(presentation.progress)
                }
            }
    }

    private struct DismissalOutline: Shape {
        var radius: CGFloat
        var bottomBleed: CGFloat

        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(radius, bottomBleed) }
            set { (radius, bottomBleed) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .path(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + bottomBleed))
        }
    }
}

private struct BrowserDownloadFlightOverlay: UIViewRepresentable {
    let landing: CGPoint?
    let pageURL: URL?
    let localCount: Int
    let color: UIColor

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.isUserInteractionEnabled = false
        view.windowChanged = { [weak coordinator = context.coordinator] view in
            coordinator?.attach(to: view)
        }
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        context.coordinator.update(surface: view, landing: landing, pageURL: pageURL, localCount: localCount, color: color)
    }

    static func dismantleUIView(_ view: Surface, coordinator: Coordinator) {
        view.windowChanged = nil
        coordinator.detach()
    }

    final class Surface: UIView {
        var windowChanged: ((Surface) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            windowChanged?(self)
        }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private struct Origin {
            let point: CGPoint
            let time: TimeInterval
        }

        private weak var surface: Surface?
        private var pageURL: URL?
        private var landing: CGPoint?
        private var localCount: Int?
        private var color: UIColor = .systemBlue
        private var lastTap: Origin?
        private var lastTapPage: URL?
        private var pendingOrigin: Origin?
        private var downloadObservation: AnyCancellable?
        private lazy var tap = {
            let gesture = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            gesture.delegate = self
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = false
            return gesture
        }()

        func attach(to surface: Surface) {
            self.surface = surface
            guard tap.view !== surface.window else { return }
            detach()
            guard let window = surface.window else { return }
            window.addGestureRecognizer(tap)
            downloadObservation = DownloadManagerService.shared.didBeginDownload
                .receive(on: DispatchQueue.main)
                .sink { [weak self] item in
                    guard let self, let page = item.originatingPageURL, page == self.lastTapPage else { return }
                    self.beginFlight()
                }
        }

        func detach() {
            tap.view?.removeGestureRecognizer(tap)
            downloadObservation = nil
            lastTap = nil
            lastTapPage = nil
            pendingOrigin = nil
        }

        func update(surface: Surface, landing: CGPoint?, pageURL: URL?, localCount: Int, color: UIColor) {
            attach(to: surface)
            self.landing = landing
            self.pageURL = pageURL
            self.color = color
            let startedLocally = self.localCount.map { localCount > $0 } ?? false
            self.localCount = localCount
            if startedLocally, pageURL == lastTapPage { beginFlight() }
            flyIfReady()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let surface, let window = surface.window, touch.view?.window === window else { return false }
            return surface.bounds.contains(touch.location(in: surface))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard let window = surface?.window else { return }
            lastTap = Origin(point: tap.location(in: window), time: CACurrentMediaTime())
            lastTapPage = pageURL
        }

        private func beginFlight() {
            guard let lastTap, CACurrentMediaTime() - lastTap.time < 3 else { return }
            self.lastTap = nil
            pendingOrigin = Origin(point: lastTap.point, time: CACurrentMediaTime())
            flyIfReady()
        }

        private func flyIfReady() {
            guard let pendingOrigin, let landing, let surface, let window = surface.window else { return }
            self.pendingOrigin = nil
            guard CACurrentMediaTime() - pendingOrigin.time < 0.75 else { return }
            let origin = surface.convert(pendingOrigin.point, from: window)
            let distance = hypot(landing.x - origin.x, landing.y - origin.y)
            let lift = min(140, max(36, distance * 0.22))
            let bend = (origin.x <= landing.x ? -lift : lift) * 0.56
            let control = CGPoint(
                x: min(max((origin.x + landing.x) / 2 + bend, 10), surface.bounds.maxX - 10),
                y: max(10, min(origin.y, landing.y) - lift)
            )
            let path = UIBezierPath()
            path.move(to: origin)
            path.addQuadCurve(to: landing, controlPoint: control)

            let ball = CALayer()
            ball.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
            ball.cornerRadius = 6
            ball.position = landing
            ball.opacity = 0
            ball.backgroundColor = color.cgColor
            ball.borderColor = UIColor.white.cgColor
            ball.borderWidth = 1
            ball.shadowColor = color.cgColor
            ball.shadowOpacity = 0.35
            ball.shadowRadius = 3
            ball.shadowOffset = .zero
            surface.layer.addSublayer(ball)

            let position = CAKeyframeAnimation(keyPath: "position")
            position.path = path.cgPath
            position.calculationMode = .paced
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.88, 1]
            let flight = CAAnimationGroup()
            flight.duration = 0.64
            position.duration = flight.duration
            fade.duration = flight.duration
            flight.animations = [position, fade]
            flight.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak ball] in ball?.removeFromSuperlayer() }
            ball.add(flight, forKey: "downloadFlight")
            CATransaction.commit()
        }
    }
}

private struct BrowserToolbarSwipe: UIViewRepresentable {
    var onSwipe: (BrowserToolbarSwipeEvent) -> Void
    var underlyingPage: UIView?
    var addressFrame: CGRect?
    var onAddressSwipe: ((BrowserToolbarSwipeEvent, CGFloat) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(onSwipe: onSwipe) }
    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.accessibilityElementsHidden = true
        marker.windowChanged = { [weak coordinator = context.coordinator] marker in
            coordinator?.attach(to: marker)
        }
        return marker
    }
    func updateUIView(_ marker: Marker, context: Context) {
        context.coordinator.onSwipe = onSwipe
        context.coordinator.underlyingPage = underlyingPage
        context.coordinator.addressFrame = addressFrame
        context.coordinator.onAddressSwipe = onAddressSwipe
        context.coordinator.attach(to: marker)
    }
    static func dismantleUIView(_ marker: Marker, coordinator: Coordinator) {
        marker.windowChanged = nil
        coordinator.detach()
    }

    final class Marker: UIView {
        var windowChanged: ((Marker) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            windowChanged?(self)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onSwipe: (BrowserToolbarSwipeEvent) -> Void
        weak var underlyingPage: UIView?
        var addressFrame: CGRect?
        var onAddressSwipe: ((BrowserToolbarSwipeEvent, CGFloat) -> Void)?
        private weak var marker: Marker?
        private var beganInAddress = false
        private var usesAddressGesture = false
        private lazy var pan: UIPanGestureRecognizer = {
            let gesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            gesture.name = "SouloBrowserToolbarPan"
            gesture.maximumNumberOfTouches = 1
            gesture.cancelsTouchesInView = true
            gesture.delegate = self
            return gesture
        }()

        init(onSwipe: @escaping (BrowserToolbarSwipeEvent) -> Void) { self.onSwipe = onSwipe }

        func attach(to marker: Marker) {
            self.marker = marker
            if pan.view !== marker.window {
                detach()
                marker.window?.addGestureRecognizer(pan)
            }
        }
        func detach() { pan.view?.removeGestureRecognizer(pan) }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let marker, let touchedView = touch.view, marker.window === touchedView.window,
                  marker.bounds.contains(touch.location(in: marker)),
                  let toolbarHost = presentationRoot(for: marker),
                  toolbarHost === presentationRoot(for: touchedView) else { return false }
            beganInAddress = addressFrame?.contains(touch.location(in: marker)) == true
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let velocity = pan.velocity(in: pan.view)
            let translation = pan.translation(in: pan.view)
            let direction = abs(velocity.x) + abs(velocity.y) > 0.01 ? velocity : translation
            usesAddressGesture = beganInAddress && onAddressSwipe != nil && -direction.y > abs(direction.x) * 1.3
            return usesAddressGesture || abs(direction.x) > abs(direction.y) * 1.3
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // Beside the compact pill the touch lands on WebKit. Give the toolbar
            // first choice of horizontal drags within its row, leaving taps and
            // vertical scrolling to the page.
            guard let underlyingPage, other is UIPanGestureRecognizer else { return false }
            return other.view?.isDescendant(of: underlyingPage) == true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // WebKit can start tracking touches before either pan has begun.
            guard let underlyingPage, !(other is UIPanGestureRecognizer) else { return false }
            return other.view?.isDescendant(of: underlyingPage) == true
        }

        private func presentationRoot(for view: UIView) -> UIViewController? {
            var responder: UIResponder? = view
            while let current = responder {
                if let view = current as? UIView, view.isHidden || view.alpha < 0.01 { return nil }
                if var controller = current as? UIViewController {
                    while let parent = controller.parent { controller = parent }
                    return controller
                }
                responder = current.next
            }
            return nil
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            let translation = pan.translation(in: pan.view)
            let velocity = pan.velocity(in: pan.view)
            let distance = usesAddressGesture ? -translation.y : translation.x
            let speed = usesAddressGesture ? -velocity.y : velocity.x
            let event: BrowserToolbarSwipeEvent
            switch pan.state {
            case .began, .changed: event = .moved(distance)
            case .ended: event = .ended(distance, projected: distance + speed * 0.16)
            case .cancelled, .failed: event = .cancelled
            default: return
            }
            if usesAddressGesture { onAddressSwipe?(event, translation.x) }
            else { onSwipe(event) }
        }
    }
}

enum BrowserAddressEditorLayout {
    static let compactHeight: CGFloat = 210

    static func panelFrame(in size: CGSize, height: CGFloat, bottomClearance: CGFloat, keyboard: CGRect) -> CGRect {
        let bounds = CGRect(x: 12, y: 12, width: max(0, size.width - 24), height: max(0, size.height - 24))
        let width = min(bounds.width, 580)
        let height = min(bounds.height, height)
        let preferred = CGRect(x: bounds.midX - width / 2,
            y: max(bounds.minY, bounds.maxY - bottomClearance - height), width: width, height: height)
        guard !keyboard.isEmpty else { return preferred }
        let obstruction = keyboard.insetBy(dx: -12, dy: -12).intersection(bounds)
        guard preferred.intersects(obstruction) else { return preferred }

        let available = [
            CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: obstruction.minY - bounds.minY),
            CGRect(x: bounds.minX, y: obstruction.maxY, width: bounds.width, height: bounds.maxY - obstruction.maxY),
            CGRect(x: bounds.minX, y: bounds.minY, width: obstruction.minX - bounds.minX, height: bounds.height),
            CGRect(x: obstruction.maxX, y: bounds.minY, width: bounds.maxX - obstruction.maxX, height: bounds.height)
        ].filter { !$0.isEmpty }
        func fit(in area: CGRect) -> CGRect {
            let fittedWidth = min(width, area.width)
            let fittedHeight = min(height, area.height)
            return CGRect(x: min(max(preferred.midX - fittedWidth / 2, area.minX), area.maxX - fittedWidth),
                y: min(max(preferred.minY, area.minY), area.maxY - fittedHeight), width: fittedWidth, height: fittedHeight)
        }
        func displacement(_ frame: CGRect) -> CGFloat {
            hypot(frame.midX - preferred.midX, frame.midY - preferred.midY)
        }
        let fitted = available.map(fit)
        let fullHeight = fitted.filter { $0.height == height && $0.width >= min(width, 352) }
        // Preserve the editor's size when possible so the URL stays readable.
        return fullHeight.filter { $0.width == width }.min { displacement($0) < displacement($1) }
            ?? fullHeight.min { displacement($0) < displacement($1) }
            ?? fitted.max { $0.width * $0.height < $1.width * $1.height }
            ?? preferred
    }
}

private struct WebExtensionInstallPresentation: Identifiable {
    let id = UUID()
    let link: String
}

private struct BrowserPackageInstallPresentation: Identifiable {
    let id = UUID()
    let source: BrowserPackageInstallView.Source
}

enum BrowserChromeSymbol {
    /// A browser viewport with its bottom control area highlighted. Using the
    /// same object symbol for both states avoids implying navigation direction.
    static let toolbarVisibility = "rectangle.bottomthird.inset.filled"

    @ViewBuilder static func icon(_ symbol: String, size: CGFloat, weight: Font.Weight = .semibold) -> some View {
        if symbol == BrowserToolbarAction.siteInformation.systemImage {
            let thickness = max(1.2, size * 0.10)
            VStack(alignment: .leading, spacing: size * 0.17) {
                Capsule().frame(width: size, height: thickness)
                Capsule().frame(width: size, height: thickness)
                Capsule().frame(width: size * 0.68, height: thickness)
            }
            .accessibilityHidden(true)
        } else {
            Image(systemName: symbol).font(.system(size: size, weight: weight))
        }
    }
}

private enum FloatingMoreAttachment: Equatable {
    case left
    case right
}

enum FullscreenHandleEdge: String, CaseIterable {
    static let preferenceKey = "browser_fullscreen_handle_edge"

    case bottom
    case top

    var titleKey: String {
        self == .bottom ? "fullscreen_handle_swipe_up" : "fullscreen_handle_swipe_down"
    }

    var exitHintKey: String {
        self == .bottom ? "fullscreen_exit_hint" : "fullscreen_exit_hint_top"
    }

    func inwardTravel(_ translation: CGSize) -> CGFloat {
        self == .bottom ? -translation.height : translation.height
    }
}

enum FullscreenExitGesture {
    static func shouldExit(translation: CGSize, edge: FullscreenHandleEdge = .bottom) -> Bool {
        let travel = edge.inwardTravel(translation)
        return travel >= 28 && travel > abs(translation.width) * 1.2
    }
}

enum FullscreenHandleRevealGesture {
    private static let edgeDepth: CGFloat = 32

    static func shouldReveal(translation: CGSize, edge: FullscreenHandleEdge = .bottom) -> Bool {
        let travel = edge.inwardTravel(translation)
        return travel >= 44 && travel > abs(translation.width) * 1.5
    }

    static func beginsNearEdge(
        startY: CGFloat, viewportHeight: CGFloat, edge: FullscreenHandleEdge, safeAreaInset: CGFloat
    ) -> Bool {
        let distance = edge == .bottom ? viewportHeight - startY : startY
        // Allow a swipe to start inside the page, next to the system gesture area.
        let depth = edge == .top ? max(64, edgeDepth + safeAreaInset) : edgeDepth + safeAreaInset
        return startY >= 0 && startY <= viewportHeight && distance <= depth
    }
}

enum FullscreenHandleLayout {
    /// Keep the indicator visually compact while providing a forgiving target.
    static let indicatorSize = CGSize(width: 36, height: 4)
    static let minimumHitSize = CGSize(width: 104, height: 52)
    static let bottomSpacing: CGFloat = 72
}

private struct BrowserNavigationConfirmationBar: View {
    let icon: String
    let title: String
    let destination: String
    var address: String? = nil
    let cancelTitle: String
    let confirmTitle: String
    let identifier: String
    let onCancel: () -> Void
    let onConfirm: () -> Void
    var alternativeTitle: String? = nil
    var onAlternative: (() -> Void)? = nil
    var trustDomain: String? = nil
    var onTrust: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(destination)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(address == nil ? 1 : 2)
                }
                Spacer(minLength: 0)
            }
            if let address {
                Text(address)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("\(identifier).address")
            }
            if let trustDomain, let onTrust {
                Button(action: onTrust) {
                    Label(String(format: ToolText.text("cross_domain_trust"), trustDomain), systemImage: "checkmark.shield")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.yellow)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("\(identifier).trust")
            }
            HStack(spacing: 10) {
                Button(action: onCancel) {
                    Text(cancelTitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("\(identifier).cancel")
                if let alternativeTitle, let onAlternative {
                    Button(action: onAlternative) {
                        Text(alternativeTitle)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("\(identifier).new-tab")
                }
                Button(action: onConfirm) {
                    Text(confirmTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("\(identifier).continue")
            }
        }
        .buttonStyle(.plain)
        .padding(12)
        .frame(maxWidth: UIDevice.current.userInterfaceIdiom == .pad ? 520 : .infinity)
        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

struct WebViewContainer: View {
    @ObservedObject var webViewModel: WebViewModel
    @ObservedObject var bookmarkViewModel: BookmarkViewModel
    @ObservedObject private var toolbarConfiguration = BrowserToolbarConfigurationService.shared
    @Binding var isFullscreen: Bool
    var showsBrowserControls = true
    var extendsPageUnderBottomSafeArea = false
    var tabManager: TabManager? = nil
    var toolbarManuallyHiddenBinding: Binding<Bool>? = nil
    var isActiveTab: Bool = true
    var addressEditorText: String? = nil
    var addressEditorInput: SearchInputState? = nil
    var onGoHome: (() -> Void)? = nil
    var onAddressSearch: ((String, SearchPlatform?) -> Void)? = nil
    var onRequestVoiceSearch: (() -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil
    var onCustomLandingAction: ((HomeToolbarAction) -> Void)? = nil
    var onAccessibilityPlatformPage: ((AccessibilityPlatformPagingDirection) -> Bool)? = nil
    var onToolbarTabSwipe: ((BrowserToolbarSwipeEvent) -> Void)? = nil
    var toolbarTabBoundary: BrowserToolbarTabBoundary? = nil
    var toolbarTabTransition: BrowserToolbarTabTransition? = nil
    var onPageStarted: (() -> Void)? = nil
    var onPageLoaded: (() -> Void)? = nil
    var obscuredTopInset: CGFloat = 0
    var reservedTopInset: CGFloat? = nil
    var topLayoutInset: CGFloat = 0
    var bottomSafeAreaInset: CGFloat = 0
    var platformPicker: BrowserPlatformPickerContext? = nil
    @Environment(\.managedObjectContext) private var modelContext
    @EnvironmentObject private var searchVM: SearchViewModel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var appColorScheme
    @Environment(\.browserChromeColorScheme) private var browserChromeColorScheme
    @ScaledMetric(relativeTo: .body) private var addressEditorHeight = BrowserAddressEditorLayout.compactHeight
    @StateObject private var safariCompatibilityPresenter = SafariCompatibilityPresenter()

    @State private var isBookmarked: Bool = false
    @AppStorage(VideoPlaybackPreferences.showsToolsKey) private var showsWebVideoTools = true
    @State private var videoPlaybackOrientation: WebVideoFullscreenOrientation?
    @State private var sharePreview: WebPageSharePreviewModel?
    @State private var pendingShareCapture: Task<Void, Never>?
    @State private var retryShareCapture = false
    @State private var showExternalConfirm: Bool = false
    @State private var quickLinkCandidate: BookmarkListEntry?
    @State private var bookmarkSaveError: String?
    @AppStorage(HomePageElement.bookmarksKey) private var showBookmarksOnHome = HomePageElement.bookmarks.defaultVisibility
    @State private var bookmarkToastID: UUID?
    private var showBookmarkToast: Bool { bookmarkToastID != nil }
    @State private var showLinkCopiedToast: Bool = false
    private struct ContextNotice: Identifiable {
        let id = UUID()
        let savedPhoto: Bool
    }
    @State private var contextNotice: ContextNotice?
    @State private var externalURL: URL? = nil
    @State private var externalBrowserURL: URL? = nil
    @State private var showNewTabPage: Bool = true
    @State private var toolbarMinimized: Bool = false
    @State private var localToolbarManuallyHidden: Bool = false
    @State private var toolbarInteractionLocked: Bool = false
    @State private var floatingMoreAttachment: FloatingMoreAttachment = .left
    @State private var floatingMoreVerticalFraction: CGFloat = 0.88
    @State private var floatingMoreDragTranslation: CGSize = .zero
    @State private var showAdBlockManager = false
    @State private var markAdAfterDismiss = false
    @State private var showPrivacyPanel = false
    @State private var showPrivacySettings = false
    @State private var libraryDestination: LibraryDestination?
    @State private var showExtensionCenter = false
    @State private var showExtensionOrder = false
    @State private var remoteExtensionInstallPresentation: WebExtensionInstallPresentation?
    @State private var marketWorkPresentation: MarketWorkPresentation?
    @State private var marketLoginPresentation: MarketWebLoginRequest?
    @State private var packageInstallPresentation: BrowserPackageInstallPresentation?
    @State private var packageInstallNotice: String?
    @State private var showExternalOpenFailed = false
    @State private var downloadFailureMessage: String?
    @State private var showAddressEditor = false
    @State private var requestVoiceAfterAddressEditorDismisses = false
    @State private var showFullscreenExitHandle = false
    @AppStorage(FullscreenHandleEdge.preferenceKey) private var fullscreenHandleEdge: FullscreenHandleEdge = .bottom
    @State private var showFullscreenExitHint = false
    @State private var fullscreenControlsPresented = false
    @State private var browserViewportHeight: CGFloat = 0
    private var addressSwipes = AddressSwipeSettings()
    // Only the page transform observes the drag distance. Toolbar controls
    // and the web view keep their identities and layout throughout the pan.
    @State private var toolbarPageDismissal = ToolbarPageDismissal()
    @State private var swipeActionTask: Task<Void, Never>?
    @State private var fullscreenHintDismissTask: Task<Void, Never>?
    @State private var showCaptureOptions = false
    @StateObject private var webPiP = WebPagePiP()
    @State private var showResourceInspector = false
    @State private var showResourcesAfterImagePreview = false
    @State private var showArticleReader = false
    @State private var showWiFiTransfer = false
    @State private var imageTextResult: ImageTextRecognitionResult?
    @State private var imageTextError: String?
    @State private var isCapturingPage = false
    @State private var capturesWebArchive = false
    @State private var completedCaptureParts = 0
    @State private var totalCaptureParts = 0
    @State private var captureResult: WebPageCaptureResult?
    @State private var pdfResult: WebPagePDFResult?
    @State private var captureError: String?
    @State private var archiveNotice: String?
    @State private var contextImageSaveError: String?
    @State private var showTranslationSheet = false
    @State private var translationUsesAppDefault = false
    @AppStorage(WebTranslationPreferences.regionShortcutKey) private var showsRegionTranslationShortcut = false
    @AppStorage(WebTranslationPreferences.appleTargetKey) private var appleTranslationTargetID = ""
    @AppStorage(WebTranslationPreferences.regionTargetKey) private var regionTranslationTargetID = ""

    private var toolbarManuallyHidden: Bool {
        get {
            guard showsBrowserControls else { return true }
            return toolbarManuallyHiddenBinding?.wrappedValue ?? localToolbarManuallyHidden
        }
        nonmutating set {
            guard showsBrowserControls else { return }
            if let toolbarManuallyHiddenBinding {
                toolbarManuallyHiddenBinding.wrappedValue = newValue
            } else {
                localToolbarManuallyHidden = newValue
            }
        }
    }

    var body: some View {
        browserContent
            .accessibilityHidden(showsIPadAddressEditor)
            .overlay {
                if showsIPadAddressEditor {
                    IPadBrowserAddressEditor(
                        height: addressEditorHeight,
                        bottomClearance: showsBottomToolbar ? bottomToolbarHeight : 0,
                        onDismiss: { showAddressEditor = false }
                    ) {
                        addressEditor
                    }
                    .onDisappear(perform: handleAddressEditorDismissal)
                }
            }
            .modifier(SafariCompatibilityFeedback(presenter: safariCompatibilityPresenter))
            .overlay {
                if webPiP.phase != .idle {
                    WebPagePiPOverlay(session: webPiP, top: obscuredTopInset,
                                      bottom: showsBottomToolbar ? pageBottomClearance : 0)
                }
            }
            .statusNotice($webPiP.notice)
            .preference(key: WebPiPSourceKey.self,
                        value: webPiP.phase == .system ? ObjectIdentifier(webViewModel) : nil)
            .onDisappear { webPiP.stop(); dismissSwipePanel(); toolbarPageDismissal.reset() }
    }

    private var showsIPadAddressEditor: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && showAddressEditor
    }

    private struct PageLayers: View {
        let container: WebViewContainer

        var body: some View {
            container.browserPageLayers
        }
    }

    private var browserPageLayers: some View {
        let loadError = webViewModel.isLoading ? nil : webViewModel.errorMessage.flatMap { $0.isEmpty ? nil : $0 }
        let offline = isActiveTab && !isShowingNewTabPage ? webViewModel.offlinePage : nil
        let webPageCovered = isShowingNewTabPage || loadError != nil || offline != nil
        let footer = !webPageCovered && showsBottomToolbar && usesWebPageOverlayToolbar ? webViewModel.pinnedFooter : nil
        let footerBackground = footer.flatMap(pinnedFooterBackground)
        let confirmationClearance = bottomOverlayClearance + (footer?.height ?? 0)
        let toolbarScheme: ColorScheme = footerBackground.map { $0.luminance < 0.5 ? .dark : .light }
            ?? browserChromeColorScheme ?? appColorScheme
        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if !isFullscreen && (reservedTopInset ?? obscuredTopInset) == 0 {
                    Rectangle()
                        .fill(Color(UIColor.separator).opacity(0.2))
                        .frame(height: 0.5)
                }

                ZStack {
                    AdBlockPreparedWebView(
                        viewModel: webViewModel,
                        needsWebView: !isShowingNewTabPage || webViewModel.webView != nil || webViewModel.isScriptOpenedWindow,
                        onAccessibilityPlatformPage: onAccessibilityPlatformPage,
                        obscuredTopInset: obscuredTopInset,
                        reservedTopInset: reservedTopInset,
                        topLayoutInset: topLayoutInset,
                        obscuredBottomInset: webViewObscuredBottomInset,
                        laysOutAboveBottomToolbar: showsBottomToolbar && pageViewportBottomInset > 0,
                        tracksPageEnd: !webPageCovered && tracksPageEnd,
                        fixedControlBottomInset: !webPageCovered && showsBottomToolbar && usesWebPageOverlayToolbar && !usesNativePageViewport
                            ? pageBottomClearance : 0,
                        usesNativePageViewport: !webPageCovered && usesNativePageViewport,
                        onFullscreenHandleSwipe: canRevealFullscreenHandle ? revealFullscreenHandleAfterSwipe : nil,
                        onPullAction: performPullAction,
                        onVideoToolsUsed: { url, title in
                            guard isActiveTab, !searchVM.isIncognito, webViewModel.isPrivateBrowserTab != true else { return }
                            SearchHistoryService.recordWebVisit(url: url, title: title, usedVideoTools: true, context: modelContext)
                        }
                    )
                        .id(webViewModel.runtimeRevision)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay {
                            if #available(iOS 18.0, *), isActiveTab, !webPageCovered,
                               let request = webViewModel.regionTranslationRequest {
                                WebRegionTranslationView(viewModel: webViewModel, request: request)
                                    .id(request.id)
                            }
                        }
                        .ignoresSafeArea(.container, edges: extendsPageUnderBottomSafeArea ? .bottom : [])
                        .opacity(isShowingNewTabPage ? 0 : 1)
                        .allowsHitTesting(!webPageCovered)
                        .accessibilityHidden(webPageCovered)
                        .overlay {
                            ZStack {
                                if let id = webViewModel.tabSwitchID, !webPageCovered {
                                    ToolbarTabPreview(model: webViewModel, title: webViewModel.pageTitle,
                                                      topInset: reservedTopInset ?? obscuredTopInset)
                                        .task(id: id) { await webViewModel.waitForTabPaint(id) }
                                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                                } else if !isShowingNewTabPage, let snapshot = webViewModel.restorationCover {
                                    RestoringPageSnapshot(image: snapshot, topInset: reservedTopInset ?? obscuredTopInset)
                                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                                }
                            }
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: webViewModel.showSnapshotWhileRestoring)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: webViewModel.tabSwitchID)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                        }
                        .overlay {
                            ZStack {
                                if webViewModel.showsInitialLoading, !webPageCovered, let url = webViewModel.currentURL {
                                    BrowserInitialLoadingView(url: url, progress: webViewModel.estimatedProgress,
                                        showsCanvas: !webViewModel.hasPresentedContent,
                                        contentBottomInset: showsBottomToolbar ? max(0, pageBottomClearance - pageViewportBottomInset) : 0)
                                        .padding(.top, obscuredTopInset)
                                }
                            }
                            .allowsHitTesting(false)
                        }

                    // New Tab Page overlay
                    if isShowingNewTabPage {
                        NewTabPageView(tabManager: tabManager, onSearch: newTabSearchAction,
                                       onVoiceSearch: onRequestVoiceSearch,
                                       onCustomAction: onCustomLandingAction.map { actionHandler in
                                           { action in
                                               if action == .search { presentAddressEditor() }
                                               else if action == .tabs { tabManager?.showTabOverview = true }
                                               else { actionHandler(action) }
                                           }
                                       },
                                       onOpenPrivateBookmark: { requestPrivateTab(bookmarkURL: $0) }) { url in
                            openURLFromBrowserControls(url)
                        }
                        .padding(.bottom, showsBottomToolbar ? max(0, pageBottomClearance - pageViewportBottomInset) : 0)
                        .transition(.opacity)
                    }

                    if let offline {
                        RestoredTabPage(record: offline, session: webViewModel.tabPage, cover: webViewModel.snapshot)
                            .id(offline.revision)
                            .padding(.top, reservedTopInset ?? obscuredTopInset)
                            .padding(.bottom, showsBottomToolbar ? max(0, pageBottomClearance - pageViewportBottomInset) : 0)
                    } else if let loadError {
                        BrowserLoadErrorView(
                            message: loadError,
                            url: webViewModel.errorPageURL,
                            onRetry: { webViewModel.retryCurrentPage() },
                            onGoHome: onGoHome,
                            onOpenCompatibility: canOpenSafariCompatibility
                                ? { openSafariCompatibilityMode() }
                                : nil
                        )
                        .padding(.bottom, showsBottomToolbar ? max(0, pageBottomClearance - pageViewportBottomInset) : 0)
                        .transition(.opacity)
                    }
                }
                // Keep the browser chrome outside the requested layout viewport.
                // Automatic video clearance can use native insets on newer WebKit.
                .offset(x: toolbarTabTransition?.offset ?? 0)
                .overlay {
                    if let preview = toolbarTabTransition?.preview {
                        ToolbarTabPreview(model: preview.model, title: preview.title, topInset: reservedTopInset ?? obscuredTopInset)
                            .offset(x: preview.offset)
                    }
                }
                .modifier(ToolbarPageDismissalMotion(dismissal: toolbarPageDismissal,
                    topInset: reservedTopInset ?? obscuredTopInset, bottomBleed: windowSafeAreaInsets.bottom))
                .padding(.bottom, pageViewportBottomInset)
            }
            // A fitted player reserves its clearance inside AdBlockPreparedWebView.
            // Paint behind both layouts so an edge-to-edge page stays visible.
            .background(alignment: .bottom) {
                if !webPageCovered, videoViewportBottomInset > 0 {
                    Color.black
                        .frame(height: videoViewportBottomInset)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            if showsBottomToolbar, !webPageCovered, pageViewportBottomInset > 0,
               let color = webViewModel.pageEndBackdropColor {
                Color(uiColor: color)
                    .frame(height: pageViewportBottomInset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .zIndex(39)
            }

            if let footer = footerBackground {
                footer.color
                    .frame(height: pageBottomClearance + 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .zIndex(41)
            }

            if showsBottomToolbar {
                browserToolbarChrome
                    .environment(\.colorScheme, toolbarScheme)
                    // Leave the page inset stable while scrolling. Anchor the collapsed
                    // hit area independently of the expanded toolbar's size.
                    .frame(height: isUsingCompactToolbar ? nil : bottomToolbarHeight, alignment: .top)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(50)
            }

            if showsBrowserControls && webViewModel.manualAdSelection == nil && webViewModel.manualAdSavedRuleID == nil && BrowserChromeLayout.showsFloatingMore(
                isActiveTab: isActiveTab,
                isFullscreen: isFullscreen,
                isManuallyHidden: toolbarManuallyHidden
            ) {
                floatingMoreOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.72)))
                    .zIndex(51)
            }

            if isActiveTab && isFullscreen && showFullscreenExitHandle {
                fullscreenExitHandle
                    .transition(.move(edge: fullscreenHandleEdge == .top ? .top : .bottom).combined(with: .opacity))
                    .zIndex(70)
            }

            if isActiveTab && !webPageCovered && webViewModel.episodeDockVisible
                && webViewModel.episodeList != nil && webViewModel.manualAdSelection == nil {
                BrowserEpisodeDock(bottomClearance: bottomOverlayClearance) {
                    HapticsManager.light()
                    webViewModel.showEpisodes = true
                }
                .zIndex(58)
            }

            if !webPageCovered && canShowRegionTranslationShortcut {
                regionTranslationShortcut
                    .environment(\.colorScheme, browserChromeColorScheme ?? appColorScheme)
                    .zIndex(59)
            }

            // Toast overlays
            if isActiveTab, let swipe = webViewModel.swipeActionRequest, swipe.url == webViewModel.currentURL {
                BrowserSwipeHint(request: swipe,
                    menu: BrowserSwipePreferences.menu(value: UserDefaults.standard.string(forKey: BrowserSwipePreferences.menuKey)
                        ?? BrowserSwipePreferences.defaultMenuValue),
                    isAvailable: canPerformSwipeAction,
                    onAction: { performSwipeAction($0, request: swipe) })
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: swipe.direction == .right ? -24 : 24)).combined(with: .scale(scale: 0.92)))
                    .zIndex(90)
            }
            if isActiveTab, !webPageCovered, tabManager?.showTabOverview != true,
               webViewModel.hasToolbarVideo {
                Color.clear.frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .task(id: webViewModel.toolbarVideo?.id ?? webViewModel.configuredVideo?.url.absoluteString) {
                        guard let web = webViewModel.webView,
                              let coordinator = web.navigationDelegate as? WebViewRepresentable.Coordinator else { return }
                        await coordinator.openAutomaticMiniIfNeeded(on: web)
                    }
            }
            if isActiveTab, !webPageCovered, showsWebVideoTools, webViewModel.configuredVideo != nil,
               !webViewModel.configuredVideoUsesInlineControl,
               webViewModel.domainNavigationConfirmation == nil {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            guard let web = webViewModel.webView,
                                  let coordinator = web.navigationDelegate as? WebViewRepresentable.Coordinator else { return }
                            coordinator.playConfiguredVideo(on: web)
                        } label: {
                            Image(systemName: "play.fill").font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(webViewModel.configuredVideoPreloaded ? Color.green : Color.white.opacity(0.94))
                                .frame(width: 40, height: 40)
                                .background {
                                    Circle().fill(.ultraThinMaterial)
                                        .overlay(Circle()
                                            .fill(Color(red: 24.0 / 255, green: 25.0 / 255, blue: 29.0 / 255).opacity(0.7)))
                                }
                                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                                .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
                        }
                        .buttonStyle(.plain).accessibilityLabel(ToolText.text("play"))
                        .accessibilityIdentifier("browser.configured-video.play")
                    }
                    Spacer()
                }
                .padding(.top, 12).padding(.trailing, 12).zIndex(70)
            }
            if isActiveTab, let rate = webViewModel.videoHoldSpeed {
                VStack {
                    VideoPlaybackSpeedToast(rate: rate)
                        .accessibilityIdentifier("browser.video-hold-speed")
                        .padding(.top, obscuredTopInset)
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
                .zIndex(80)
            }
            if let id = bookmarkToastID {
                toastView(
                    icon: isBookmarked ? "checkmark.circle.fill" : "bookmark.slash",
                    text: LanguageManager.shared.localizedString(isBookmarked ? "bookmark_added" : "bookmark_removed"),
                    iconColor: isBookmarked ? .green : .white
                )
                .accessibilityIdentifier("bookmark.toast.status")
                .task(id: id) {
                    do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                    if bookmarkToastID == id { withAnimation { bookmarkToastID = nil } }
                }
            }

            if let contextNotice {
                toastView(icon: contextNotice.savedPhoto ? "checkmark.circle.fill" : "square.on.square",
                          text: AppLocalization.string(contextNotice.savedPhoto ? "resource_saved_to_photos" : "context_background_opened"))
                    .id(contextNotice.id)
                    .accessibilityIdentifier(contextNotice.savedPhoto ? "browser.contextImage.saved" : "browser.backgroundTab.opened")
                    .task {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        if self.contextNotice?.id == contextNotice.id {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { self.contextNotice = nil }
                        }
                    }
            } else if showLinkCopiedToast {
                toastView(
                    icon: "checkmark",
                    text: LanguageManager.shared.localizedString("link_copied"),
                    iconColor: .green
                )
            }

            if showExternalOpenFailed {
                toastView(
                    icon: "exclamationmark.triangle.fill",
                    text: LanguageManager.shared.localizedString("open_external_failed"),
                    iconColor: .orange
                )
            }

            if let downloadFailureMessage {
                toastView(
                    icon: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90",
                    text: downloadFailureMessage,
                    iconColor: .orange
                )
            }

            if showsBottomToolbar, let toolbarTabBoundary,
               !showBookmarkToast, !showLinkCopiedToast, !showExternalOpenFailed, downloadFailureMessage == nil,
               webViewModel.domainNavigationConfirmation == nil, !showExternalConfirm {
                toastView(icon: "rectangle.on.rectangle", text: toolbarTabBoundary.title)
                    .id(toolbarTabBoundary)
                    .accessibilityIdentifier("browser.toolbar.tab-boundary")
                    .transition(.opacity)
                    .zIndex(51)
            }

            if isActiveTab, let request = webViewModel.domainNavigationConfirmation {
                VStack {
                    Spacer()
                    BrowserNavigationConfirmationBar(
                        icon: "arrow.up.forward.square",
                        title: ToolText.text("cross_domain_title"),
                        destination: "\(request.sourceURL.host ?? "") → \(request.destinationURL.host ?? "")",
                        address: request.destinationURL.absoluteString,
                        cancelTitle: ToolText.text("cancel"),
                        confirmTitle: ToolText.text("cross_domain_continue"),
                        identifier: "browser.domain-confirmation",
                        onCancel: {
                            withAnimation {
                                webViewModel.resolveDomainNavigationConfirmation(id: request.id, allowed: false)
                            }
                        },
                        onConfirm: {
                            withAnimation {
                                webViewModel.resolveDomainNavigationConfirmation(id: request.id, allowed: true)
                            }
                        },
                        alternativeTitle: tabManager != nil ? ToolText.text("cross_domain_new_tab") : nil,
                        onAlternative: {
                            tabManager?.openDomainNavigationInNewTab(from: webViewModel, confirmationID: request.id)
                        },
                        trustDomain: BrowserDomainNavigationPolicy.trustRule(for: request.destinationURL),
                        onTrust: {
                            guard webViewModel.domainNavigationConfirmation?.id == request.id,
                                  let rule = BrowserDomainNavigationPolicy.trustRule(for: request.destinationURL),
                                  BrowserDomainAllowlist.shared.add(rule) else { return }
                            withAnimation {
                                webViewModel.resolveDomainNavigationConfirmation(id: request.id, allowed: true)
                            }
                        }
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, confirmationClearance)
                }
                .id(request.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(80)
                .onAppear {
                    AppAccessibility.announce(
                        String(format: ToolText.text("cross_domain_message"),
                               request.sourceURL.host ?? "", request.destinationURL.host ?? "")
                    )
                }
            } else if isActiveTab, showExternalConfirm, let extURL = externalURL {
                VStack {
                    Spacer()
                    BrowserNavigationConfirmationBar(
                        icon: "arrow.up.forward.app",
                        title: LanguageManager.shared.localizedString("open_external_title"),
                        destination: WebNavigationPolicyService.shared.externalDestinationName(for: extURL),
                        cancelTitle: LanguageManager.shared.localizedString(externalBrowserURL == nil ? "cancel" : "browser_open_page"),
                        confirmTitle: LanguageManager.shared.localizedString("confirm"),
                        identifier: "browser.external-app-confirmation",
                        onCancel: {
                            withAnimation { showExternalConfirm = false }
                            if let url = externalBrowserURL {
                                externalBrowserURL = nil
                                openURLFromBrowserControls(url)
                            }
                        },
                        onConfirm: {
                            openExternalURL(extURL)
                        }
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, confirmationClearance)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(80)
                .onAppear {
                    AppAccessibility.announce(
                        "\(LanguageManager.shared.localizedString("open_external_title")), \(WebNavigationPolicyService.shared.externalDestinationName(for: extURL))"
                    )
                }
            }

            if showsDownloadStatus, !showsBottomToolbar {
                browserDownloadStatus()
                    .padding(.horizontal, 16)
                    .padding(.bottom, bottomOverlayClearance)
                    .environment(\.colorScheme, browserChromeColorScheme ?? appColorScheme)
                    .zIndex(49)
            }
        }
    }

    private var browserLifecycle: some View {
        // Give the page layout its own SwiftUI body evaluation. Building it
        // inline beneath every lifecycle and presentation modifier exhausts
        // the device's main stack when restoring a page and its toolbar.
        PageLayers(container: self)
        .overlayPreferenceValue(BrowserDownloadBadgeCenter.self) { badge in
            if showsBottomToolbar, showsDownloadStatus, !reduceMotion {
                GeometryReader { proxy in
                    BrowserDownloadFlightOverlay(
                        landing: badge.map { proxy[$0] },
                        pageURL: WebVideoHistoryEntry.webURL(webViewModel.committedPageURL ?? webViewModel.currentURL),
                        localCount: webViewModel.activeDownloadCount,
                        color: UIColor(Color.themePrimary)
                    )
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .background {
            if #available(iOS 18.0, *) {
                ZStack {
                    FollowLinkTranslationRuntime(viewModel: webViewModel)
                    ImageTranslationRuntime(viewModel: webViewModel)
                }
                .frame(width: 0, height: 0)
            }
        }
        .animation(.easeOut(duration: 0.18), value: webViewModel.showSnapshotWhileRestoring)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: webViewModel.videoHoldSpeed)
        .onReceive(NotificationCenter.default.publisher(for: .focusSouloBrowserAddress)) { notification in
            guard let target = notification.object as? WebViewModel, target === webViewModel else { return }
            presentAddressEditor()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            webViewModel.clearVideoHoldSpeed()
            dismissSwipePanel()
            toolbarPageDismissal.reset()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isActiveTab && (webViewModel.manualAdSelection != nil || webViewModel.manualAdSavedRuleID != nil) {
                ManualAdPickerPanel(model: webViewModel)
                    .padding(.bottom, windowSafeAreaInsets.bottom)
                    .background(.regularMaterial)
            }
        }
        .quickLinkToast($quickLinkCandidate, bottomInset: bottomOverlayClearance)
        .statusNotice($bookmarkSaveError)
        .alert(ToolText.text("error"), isPresented: $webViewModel.manualAdError) {
            Button(ToolText.text("done"), role: .cancel) {}
        } message: {
            Text(ToolText.text("manual_ad_error"))
        }
        .modifier(VideoOrientationErrorAlert(message: $webViewModel.videoOrientationError))
        .onCompatibleChange(of: isActiveTab) { _, active in
            if !active {
                toolbarPageDismissal.reset()
                quickLinkCandidate = nil
                webPiP.stop()
                webViewModel.cancelRegionTranslation()
                showAddressEditor = false
                dismissSwipePanel()
                webViewModel.clearVideoHoldSpeed()
                webViewModel.cancelMarkingAdvertisement()
                webViewModel.resolveDomainNavigationConfirmation(allowed: false)
                showExternalConfirm = false
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: webViewModel.domainNavigationConfirmation?.id)
        .onCompatibleChange(of: webViewModel.domainNavigationConfirmation?.id) { _, id in
            guard id != nil else { return }
            guard isActiveTab else {
                webViewModel.resolveDomainNavigationConfirmation(id: id, allowed: false)
                return
            }
            showExternalConfirm = false
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
            if abs(browserViewportHeight - $0) > 1 { toolbarPageDismissal.reset() }
            browserViewportHeight = $0
        }
        .simultaneousGesture(
            fullscreenHandleRevealGesture,
            including: canRevealFullscreenHandle ? .all : .subviews
        )
        .defersSystemGestures(on: canRevealFullscreenHandle && fullscreenHandleEdge == .top ? .top : [])
        .onCompatibleChange(of: webViewModel.isScrollingUp, initial: true) { previous, scrollingUp in
            if isActiveTab {
                guard !voiceOverEnabled, !requiresExpandedToolbar else {
                    toolbarMinimized = false
                    return
                }
                // Switching tabs rebuilds this view. A retained page won't report
                // another upward scroll until its direction changes.
                if previous == scrollingUp {
                    if showsBottomToolbar && !toolbarInteractionLocked {
                        toolbarMinimized = scrollingUp
                    }
                    return
                }
                // A visible More menu or tool sheet owns the browser chrome.
                // The first real page scroll after dismissal releases the lock,
                // but must not also compact the toolbar in the same event.
                if toolbarInteractionLocked {
                    if isUsingCompactToolbar { return }
                    toolbarInteractionLocked = false
                    toolbarMinimized = false
                    return
                }
                // Scrolling can compact browser controls, but full screen is an
                // explicit user choice handled by the toolbar action.
                if !toolbarManuallyHidden, toolbarMinimized != scrollingUp {
                    toolbarMinimized = scrollingUp
                }
            }
        }
        .onCompatibleChange(of: voiceOverEnabled) { _, enabled in
            if enabled {
                toolbarMinimized = false
                toolbarManuallyHidden = false
            }
        }
        .onCompatibleChange(of: requiresExpandedToolbar) { _, enabled in
            if enabled {
                toolbarMinimized = false
            }
        }
        .onCompatibleChange(of: isFullscreen) { _, fullscreen in
            toolbarPageDismissal.reset()
            updateFullscreenPresentation(isFullscreen: fullscreen)
        }
        .onCompatibleChange(of: tabManager?.showTabOverview) { _, shown in
            guard shown == true else { return }
            if toolbarPageDismissal.track.visible || toolbarPageDismissal.presentation.distance > 0 {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { toolbarPageDismissal.reset() }
            }
        }
        .onCompatibleChange(of: addressSwipes.actions) { _, _ in
            toolbarPageDismissal.reset()
        }
        .onCompatibleChange(of: showTranslationSheet) { _, isPresented in
            guard !isPresented else { return }
            translationUsesAppDefault = false
            Task { @MainActor in
                await webViewModel.refreshPageTranslationState()
            }
        }
        .onAppear {
            updateFullscreenPresentation(isFullscreen: isFullscreen)
            if isActiveTab { webViewModel.refreshExtensionRuntimeIfNeeded() }
        }
        .onDisappear {
            webViewModel.cancelRegionTranslation()
            pendingShareCapture?.cancel()
            pendingShareCapture = nil
            webViewModel.clearVideoHoldSpeed()
            webViewModel.cancelMarkingAdvertisement()
            webViewModel.resolveDomainNavigationConfirmation(allowed: false)
            showExternalConfirm = false
            fullscreenHintDismissTask?.cancel()
            fullscreenHintDismissTask = nil
        }
    }

    private var browserNotifications: some View {
        browserLifecycle
        .onReceive(NotificationCenter.default.publisher(for: .searchSelectionInSoulo)) { _ in
            // Pop the library/reader through its presentation binding. Replacing
            // the entire NavigationStack during an edit-menu action can detach
            // the new WebView or leave UIKit navigation items on the old bar.
            libraryDestination = nil
            showArticleReader = false
        }
        .accessibilityAction(.escape) {
            if webViewModel.domainNavigationConfirmation != nil {
                webViewModel.resolveDomainNavigationConfirmation(allowed: false)
            } else if showExternalConfirm {
                showExternalConfirm = false
            } else if isFullscreen {
                exitFullscreen()
            }
        }
        .onCompatibleChange(of: webViewModel.isLoading) { _, loading in
            if loading { onPageStarted?() } else { onPageLoaded?() }
        }
        .onCompatibleChange(of: webViewModel.hasVisibleContent) { _, visible in
            if visible { onPageLoaded?() }
        }
        .onCompatibleChange(of: webViewModel.estimatedProgress) { _, progress in
            if progress >= 0.98 { onPageLoaded?() }
        }
        .onCompatibleChange(of: webViewModel.pageTitle) { _, title in
            if !title.isEmpty, webViewModel.hasVisibleContent || !webViewModel.isLoading {
                onPageLoaded?()
            }
        }
        .modifier(BrowserHandoffModifier(
            url: BrowserHandoff.eligibleURL(webViewModel.currentURL,
                isPrivate: webViewModel.isPrivateBrowserTab ?? searchVM.isIncognito),
            title: webViewModel.pageTitle, enabled: isActiveTab))
        // Home links and retained tabs can already have a URL before this view mounts.
        .onCompatibleChange(of: isActiveTab ? webViewModel.currentURL : nil, initial: true) { _, url in
            syncBookmarkState(for: url)
        }
        .onCompatibleChange(of: ObjectIdentifier(modelContext)) { _, _ in
            if isActiveTab { syncBookmarkState(for: webViewModel.currentURL) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave, object: modelContext)) { note in
            guard isActiveTab, let url = webViewModel.currentURL,
                  [NSInsertedObjectsKey, NSDeletedObjectsKey, NSUpdatedObjectsKey].contains(where: { key in
                      (note.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0 is BookmarkRecord } == true
                  }) else { return }
            syncBookmarkState(for: url)
        }
        .onCompatibleChange(of: webViewModel.currentURL) { _, url in
            if toolbarPageDismissal.track.visible { toolbarPageDismissal.reset() }
            if let selection = webViewModel.regionTranslationRequest, selection.url != url {
                webViewModel.cancelRegionTranslation()
            }
            dismissSwipePanel()
            showExternalConfirm = false
            if isActiveTab { tabManager?.dismissFindInPage() }
            onPageStarted?()
            quickLinkCandidate = nil
            if url != nil {
                withAnimation(.easeOut(duration: 0.2)) { showNewTabPage = false }
            }
        }
        // Scoped notifications — only process when this is the active tab
        .onReceive(NotificationCenter.default.publisher(for: .webViewExternalURLRequest)) { notification in
            guard isActiveTab, notification.object as? WebViewModel === webViewModel else { return }
            if let url = notification.userInfo?["url"] as? URL {
                let browserURL = notification.userInfo?["browserURL"] as? URL
                guard WebNavigationPolicyService.shared.canOfferExternalDestination(url, canOpen: UIApplication.shared.canOpenURL) else {
                    if let browserURL { openURLFromBrowserControls(browserURL) }
                    return
                }
                webViewModel.resolveDomainNavigationConfirmation(allowed: false)
                externalBrowserURL = browserURL
                guard ExternalNavigationService.shared.promptEnabled else {
                    openExternalURL(url)
                    return
                }
                externalURL = url
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    showExternalConfirm = true
                }
                HapticsManager.medium()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .backgroundTabOpened)) { notice in
            guard isActiveTab, notice.object as? WebViewModel === webViewModel else { return }
            HapticsManager.success()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { contextNotice = ContextNotice(savedPhoto: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .linkCopied)) { _ in
            guard isActiveTab else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                showLinkCopiedToast = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation { showLinkCopiedToast = false }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .browserDownloadFailed)) { notification in
            guard isActiveTab,
                  notification.object as AnyObject? === webViewModel else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                downloadFailureMessage = notification.userInfo?["message"] as? String
                    ?? LanguageManager.shared.localizedString("save_failed")
            }
            HapticsManager.error()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                withAnimation { downloadFailureMessage = nil }
            }
        }
        // Link & image long-press handled by native WKUIDelegate context menus
    }

    private func openExternalURL(_ url: URL) {
        withAnimation { showExternalConfirm = false }
        let browserURL = externalBrowserURL
        externalBrowserURL = nil
        let options: [UIApplication.OpenExternalURLOptionsKey: Any] =
            WebNavigationPolicyService.shared.universalAppScheme(for: url) == nil ? [:] : [.universalLinksOnly: true]
        UIApplication.shared.open(url, options: options) { success in
            guard !success else { return }
            DispatchQueue.main.async {
                if let browserURL {
                    if isActiveTab { openURLFromBrowserControls(browserURL) }
                    return
                }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    showExternalOpenFailed = true
                }
                HapticsManager.error()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    withAnimation { showExternalOpenFailed = false }
                }
            }
        }
    }

    private var browserContent: some View {
        browserNotifications
        .sheet(item: $sharePreview, onDismiss: {
            guard retryShareCapture else { return }
            retryShareCapture = false
            shareCurrentPage()
        }) { preview in
            WebPageSharePreview(model: preview) {
                retryShareCapture = true
                sharePreview = nil
            }
        }
        .sheet(
            isPresented: Binding(
                get: { showAddressEditor && UIDevice.current.userInterfaceIdiom != .pad },
                set: { showAddressEditor = $0 }
            ),
            onDismiss: handleAddressEditorDismissal
        ) {
            addressEditor
                .presentationDetents([.height(addressEditorHeight)])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAdBlockManager, onDismiss: {
            if markAdAfterDismiss {
                markAdAfterDismiss = false
                webViewModel.beginMarkingAdvertisement()
            }
        }) {
            NavigationStack {
                ProtectionSettingsView(currentHost: webViewModel.currentURL?.host, showsDoneButton: true,
                    currentURL: webViewModel.currentURL,
                    onMarkAdvertisement: webViewModel.canMarkAdvertisement ? {
                        markAdAfterDismiss = true
                        showAdBlockManager = false
                    } : nil) {
                    WebViewRepresentable.reloadWithCurrentAdRules(webViewModel)
                }
            }
        }
        .sheet(isPresented: $showPrivacySettings) {
            if let tabManager {
                NavigationStack {
                    ProtectionSettingsView(initialPage: .privacy)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button(LanguageManager.shared.localizedString("done")) { showPrivacySettings = false }
                            }
                        }
                }
                .environmentObject(tabManager)
                .environmentObject(searchVM)
            }
        }
        .sheet(isPresented: $showPrivacyPanel) {
            NavigationStack {
                SitePrivacyPanelView(currentURL: webViewModel.currentURL, websiteDataStore: webViewModel.webView?.configuration.websiteDataStore) {
                    if let webView = webViewModel.webView {
                        WebViewRepresentable.synchronizeAdProtection(on: webView, model: webViewModel,
                            enabled: UserDefaults.standard.object(forKey: "ad_block_enabled") as? Bool ?? true,
                            allowlist: AdBlockSettingsService.shared.allowlistedHosts)
                    }
                    webViewModel.reload()
                }
            }
        }
        .compatibleNavigationDestination(item: $libraryDestination) { destination in
            LibraryView(
                destination: destination,
                searchVM: searchVM,
                onClose: { [library = $libraryDestination] in library.wrappedValue = nil }
            )
        }
        .sheet(isPresented: $showExtensionCenter, onDismiss: {
            BrowserExtensionService.shared.applyStagedWebExtensionStates()
            let manager = tabManager
            let model = webViewModel
            let presented = $showExtensionCenter
            model.applyExtensionChangesAfterManagement { [weak manager, weak model] in
                !presented.wrappedValue && (manager == nil || manager?.activeWebViewModel === model)
            }
        }) {
            NavigationStack {
                ExtensionCenterView(onOpenInBrowser: { url in
                    tabManager?.openURLFromBrowserControls(url, searchID: searchVM.searchID, inNewTab: true)
                    showExtensionCenter = false
                }, onForegroundNavigation: {
                    showExtensionCenter = false
                }, appliesChangesOnDisappear: false)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(LanguageManager.shared.localizedString("done")) {
                                showExtensionCenter = false
                            }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showExtensionOrder) {
            WebExtensionOrderView()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $remoteExtensionInstallPresentation) { presentation in
            WebExtensionStoreInstallView(
                initialValue: presentation.link
            )
                .presentationDetents([.height(390), .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $marketWorkPresentation) { presentation in
            CustomMarketWorkSheet(workID: presentation.workID)
        }
        .sheet(item: $marketLoginPresentation) { request in
            MarketWebLoginSheet(ticket: request.ticket)
        }
        .sheet(item: $packageInstallPresentation) { presentation in
            BrowserPackageInstallView(source: presentation.source) {
                packageInstallPresentation = nil
                packageInstallNotice = $0
            }
                .presentationDetents([.height(580), .large])
                .presentationDragIndicator(.visible)
        }
        .statusNotice($packageInstallNotice)
        .navigationDestination(isPresented: $showWiFiTransfer) {
            WiFiTransferView(directory: BookLibrary.directory).toolbar(.visible, for: .navigationBar)
        }
        .sheet(item: $webViewModel.searchPlatformDraft) { draft in
            AddCustomPlatformView(draft: draft)
        }
        .fullScreenCover(isPresented: $showArticleReader) {
            if let webView = webViewModel.webView { ArticleReaderView(source: webView) }
        }
        .sheet(isPresented: $webViewModel.showEpisodes) {
            WebEpisodePickerView(viewModel: webViewModel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $webViewModel.showVideoSettings) {
            NavigationStack {
                VideoSettingsView().toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(ToolText.text("done")) { webViewModel.showVideoSettings = false }
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showResourceInspector, onDismiss: { webViewModel.showContextImages = false }) {
            NavigationStack {
                WebResourceInspectorView(webViewModel: webViewModel, preferImages: webViewModel.showContextImages)
            }
        }
        .fullScreenCover(item: $webViewModel.webVideoPlayback, onDismiss: {
            videoPlaybackOrientation?.end(); videoPlaybackOrientation = nil
            if VideoPlaybackPreferences.preloadsVideo(), webViewModel.webVideoPlayback == nil, webViewModel.mediaSession.isActive {
                WebVideoPreloader.shared.didDismiss(in: webViewModel.webView)
            }
        }) { request in
            WebResourceMediaPlayerView(resource: request.resource,
                pageURL: request.resource.sourcePageURL ?? webViewModel.currentURL,
                sourceWebView: webViewModel.webView,
                assetProvider: { await WebResourceMediaService.asset(for: request.resource, webView: webViewModel.webView, cacheForPlayback: true) },
                downloadAction: {
                    try? await WebResourceDownloadService.shared.download(request.resource,
                        pageURL: request.resource.sourcePageURL, webView: webViewModel.webView)
                }, souloStartAt: request.fullscreen ? request.time : nil, souloPlaying: request.playing, initialRate: request.rate,
                initialFullscreenLandscape: UIDevice.current.userInterfaceIdiom == .phone ? request.initialFullscreenLandscape : nil,
                preparedAsset: request.preparedAsset, refreshSource: request.refreshSource,
                episodeList: webViewModel.episodeList,
                showsEpisodes: request.showsEpisodes)
                .onAppear { videoPlaybackOrientation = request.orientation }
        }
        .fullScreenCover(item: $webViewModel.imagePreview, onDismiss: {
            if showResourcesAfterImagePreview {
                showResourcesAfterImagePreview = false
                showResourceInspector = true
            }
        }) { request in
            WebImagePreview(request: request, onOpenResources: {
                showResourcesAfterImagePreview = true
                webViewModel.imagePreview = nil
            })
        }
        .onCompatibleChange(of: webViewModel.showContextImages) { _, show in
            if show { showResourceInspector = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .webContextFind)) { notification in
            guard isActiveTab, notification.object as AnyObject? === webViewModel else { return }
            if let tabManager { tabManager.startFindInPage() }
            else { webViewModel.webView?.findInteraction?.presentFindNavigator(showingReplace: false) }
        }
        .modifier(ImageTextRecognitionPresentationModifier(
            webViewModel: webViewModel,
            isActiveTab: isActiveTab,
            result: $imageTextResult,
            errorMessage: $imageTextError,
            onSearch: { onAddressSearch?($0, $1) }
        ))
        .modifier(
            WebToolsPresentationModifier(
                webViewModel: webViewModel,
                showCaptureOptions: $showCaptureOptions,
                captureAtTop: isFullscreen,
                isCapturingPage: isCapturingPage,
                capturesWebArchive: capturesWebArchive,
                completedCaptureParts: completedCaptureParts,
                totalCaptureParts: totalCaptureParts,
                captureResult: $captureResult,
                pdfResult: $pdfResult,
                captureError: $captureError,
                showTranslationSheet: $showTranslationSheet,
                translationUsesAppDefault: translationUsesAppDefault,
                onCapture: capturePage,
                onExportPDF: exportPagePDF,
                onSaveArchive: savePageArchive,
                onOpenURL: { webViewModel.loadURL($0) }
            )
        )
        .statusNotice($archiveNotice)
        .onReceive(NotificationCenter.default.publisher(for: .webContextImageSaveCompleted)) { notification in
            guard isActiveTab, notification.object as AnyObject? === webViewModel else { return }
            if let error = notification.userInfo?["error"] as? String {
                contextNotice = nil
                contextImageSaveError = error
            } else {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { contextNotice = ContextNotice(savedPhoto: true) }
            }
        }
        .alert(AppLocalization.string("save_failed"),
               isPresented: Binding(get: { contextImageSaveError != nil },
                                    set: { if !$0 { contextImageSaveError = nil } })) {
            Button(AppLocalization.string("done"), role: .cancel) { contextImageSaveError = nil }
        } message: {
            Text(contextImageSaveError ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .browserExtensionInstallCandidate)) { notification in
            guard isActiveTab,
                  packageInstallPresentation == nil,
                  notification.object as AnyObject? === webViewModel,
                  let candidate = notification.userInfo?["candidate"] as? BrowserExtensionInstallCandidate else {
                return
            }
            if candidate.kind == .userScript,
               let existing = BrowserExtensionService.shared.installedScriptMatchingDownload(candidate.fileURL) {
                packageInstallNotice = AppAccessibility.formatted("extension_installed_success_desc", existing.name)
                return
            }
            packageInstallPresentation = BrowserPackageInstallPresentation(source: .file(candidate))
            HapticsManager.medium()
        }
        .onReceive(NotificationCenter.default.publisher(for: .browserUserScriptInstallRequested)) { notification in
            guard isActiveTab, packageInstallPresentation == nil, remoteExtensionInstallPresentation == nil,
                  notification.object as AnyObject? === webViewModel,
                  let url = notification.userInfo?["url"] as? URL else { return }
            packageInstallPresentation = BrowserPackageInstallPresentation(source: .remote(url))
            HapticsManager.medium()
        }
        .onReceive(NotificationCenter.default.publisher(for: .webExtensionStoreInstallRequested)) { notification in
            guard isActiveTab,
                  notification.object as AnyObject? === webViewModel,
                  let value = notification.userInfo?["url"] as? String else { return }
            remoteExtensionInstallPresentation = WebExtensionInstallPresentation(
                link: value
            )
            HapticsManager.medium()
        }
        .onReceive(NotificationCenter.default.publisher(for: .customMarketWorkRequested)) { notification in
            guard isActiveTab,
                  notification.object as AnyObject? === webViewModel else { return }
            if let ticket = notification.userInfo?["loginTicket"] as? String {
                marketLoginPresentation = MarketWebLoginRequest(ticket: ticket)
            } else if let workID = notification.userInfo?["workID"] as? String {
                marketWorkPresentation = MarketWorkPresentation(workID: workID)
            } else { return }
            HapticsManager.medium()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSouloWebURL)
            .merge(with: NotificationCenter.default.publisher(for: WebVideoHistorySourceRequest.revealPage))) { notification in
            guard isActiveTab, (notification.userInfo?["owner"] as? SearchViewModel) === searchVM else { return }
            libraryDestination = nil
            showResourceInspector = false
            webViewModel.showEpisodes = false
            webViewModel.webVideoPlayback = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .browserExtensionsChanged)) { notification in
            guard tabManager == nil else { return }
            webViewModel.invalidateExtensionRuntime(notification.extensionRuntimeRefresh)
            if isActiveTab { webViewModel.refreshExtensionRuntimeIfNeeded() }
        }
    }

    // MARK: - Toast

    private var showsDownloadStatus: Bool {
        isActiveTab && webViewModel.domainNavigationConfirmation == nil && !showExternalConfirm
            && webViewModel.manualAdSelection == nil && webViewModel.manualAdSavedRuleID == nil
    }

    private func browserDownloadStatus(badgePlacement: BrowserDownloadControl.BadgePlacement? = nil) -> some View {
        BrowserDownloadControl(currentURL: webViewModel.currentURL,
                               isPrivate: webViewModel.isPrivateBrowserTab ?? searchVM.isIncognito,
            localName: webViewModel.downloadFileName, localCount: webViewModel.activeDownloadCount,
            tint: toolbarGlassTint, badgePlacement: badgePlacement) {
            libraryDestination = .downloads
        }
    }

    private var canOpenSafariCompatibility: Bool {
        WebNavigationPolicyService.shared.canUseSafariCompatibilityMode(
            for: webViewModel.currentURL
        )
    }

    private var newTabSearchAction: ((String, PlatformRegion, UUID?, SearchPlatform?) -> Void)? {
        guard let onAddressSearch else { return nil }
        return { value, region, groupID, platform in
            let group = PlatformDataStore.shared.customGroups.first { $0.id == groupID }
            searchVM.prepareForHomeSearch(preferredRegion: region, customGroup: group)
            onAddressSearch(value, platform)
        }
    }

    private var isShowingNewTabPage: Bool {
        showsBrowserControls && showNewTabPage && webViewModel.currentURL == nil && !webViewModel.isLoading
    }

    private func openURLFromBrowserControls(_ url: URL) {
        if let tabManager, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID)
        } else {
            webViewModel.loadURL(url)
        }
    }

    private func setPrivateMode(_ enabled: Bool) {
        guard let tabManager else { return }
        searchVM.setPrivateBrowsing(enabled, tabManager: tabManager, keepBrowsing: true)
    }

    private func requestPrivateTab() {
        requestPrivateTab(bookmarkURL: nil)
    }

    private func requestPrivateTab(bookmarkURL: URL?) {
        guard let tabManager else { return }
        if let url = bookmarkURL {
            searchVM.openBookmark(url.absoluteString, tabManager: tabManager, target: .privateTab)
            return
        }
        let switched = searchVM.setPrivateBrowsing(true, tabManager: tabManager)
        if !switched || tabManager.activeTab?.isEmpty != true {
            tabManager.createTab()
        }
        searchVM.isSearching = true
    }

    private func openSafariCompatibilityMode() {
        guard let url = webViewModel.currentURL,
              WebNavigationPolicyService.shared.canUseSafariCompatibilityMode(for: url) else {
            return
        }
        HapticsManager.selection()
        safariCompatibilityPresenter.present(
            url: url,
            sourceView: webViewModel.webView
        )
    }

    private func openCurrentPageInDefaultBrowser() {
        guard let url = webViewModel.currentURL,
              WebNavigationPolicyService.shared.canUseSafariCompatibilityMode(for: url) else {
            return
        }
        ExternalBrowserService.shared.open(url, safariFallback: {
            safariCompatibilityPresenter.present(url: url, sourceView: webViewModel.webView)
        }, onFailure: {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                showExternalOpenFailed = true
            }
            HapticsManager.error()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                withAnimation { showExternalOpenFailed = false }
            }
        })
    }

    private func toastView(icon: String, text: String, iconColor: Color = .white) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(iconColor)
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.black.opacity(0.6), in: Capsule())
            .padding(.bottom, bottomOverlayClearance)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .onAppear {
            AppAccessibility.announce(text)
        }
    }

    // MARK: - Browser Chrome

    private var bottomToolbarLift: CGFloat {
        UIDevice.current.userInterfaceIdiom == .phone && tabManager != nil ? BrowserChromeLayout.phoneToolbarLift : 0
    }

    private var bottomToolbarHeight: CGFloat {
        BrowserChromeLayout.bottomToolbarHeight(
            isActiveTab: isActiveTab,
            isFullscreen: isFullscreen,
            bottomLift: bottomToolbarLift,
            scale: toolbarConfiguration.size
        )
    }

    private var bottomOverlayClearance: CGFloat {
        if isFullscreen {
            return max(bottomSafeAreaInset, windowSafeAreaInsets.bottom, 12) + 12
        }
        if toolbarManuallyHidden {
            return max(bottomSafeAreaInset, windowSafeAreaInsets.bottom, 12) + 12
        }
        return bottomToolbarHeight + 12
    }

    private var pageBottomClearance: CGFloat {
        BrowserChromeLayout.pageBottomClearance(
            reportedSafeArea: bottomSafeAreaInset,
            windowSafeArea: windowSafeAreaInsets.bottom,
            visibleToolbarHeight: toolbarManuallyHidden ? 0 : bottomToolbarHeight
        )
    }

    private var videoViewportBottomInset: CGFloat {
        return BrowserChromeLayout.pageViewportBottomInset(
            isActiveTab: isActiveTab,
            isVideoPage: webViewModel.hasBottomVideoControls,
            showsBottomToolbar: false,
            bottomClearance: pageBottomClearance
        )
    }

    private var showsBottomToolbar: Bool {
        webViewModel.manualAdSelection == nil
            && webViewModel.manualAdSavedRuleID == nil
            && BrowserChromeLayout.showsBottomToolbar(
                isActiveTab: isActiveTab,
                isFullscreen: isFullscreen,
                isManuallyHidden: toolbarManuallyHidden
            )
    }

    private var requiresExpandedToolbar: Bool {
        webViewModel.hasBottomVideoControls || isExtensionDocument
    }

    private var isExtensionDocument: Bool {
        webViewModel.currentURL?.scheme?.lowercased() == "webkit-extension"
    }

    private var usesWebPageOverlayToolbar: Bool {
        guard !webViewModel.hasBottomVideoControls, !webViewModel.requiresPlayerViewportInset,
              let scheme = webViewModel.currentURL?.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        if #available(iOS 26.0, *) { return true }
        return UIDevice.current.userInterfaceIdiom == .pad
    }

    private var usesNativePageViewport: Bool {
        // A centered tablet toolbar only obscures part of the width.
        guard #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .phone else { return false }
        return usesWebPageOverlayToolbar
    }

    private var requiredPageBottomInset: CGFloat {
        if usesWebPageOverlayToolbar && !usesNativePageViewport { return 0 }
        return BrowserChromeLayout.pageViewportBottomInset(
            isActiveTab: isActiveTab,
            isVideoPage: webViewModel.hasBottomVideoControls,
            showsBottomToolbar: showsBottomToolbar,
            bottomClearance: pageBottomClearance
        )
    }

    private var pageViewportBottomInset: CGFloat {
        if #available(iOS 26.0, *), !isExtensionDocument, !webViewModel.requiresPlayerViewportInset {
            // Native obscured insets clear fixed and sticky controls while allowing
            // ordinary content behind the glass. Keep WebKit's swipe snapshot size.
            // https://bugs.webkit.org/show_bug.cgi?id=294685
            return 0
        }
        // Reserve layout space on older WebKit and when a viewport-bound
        // player still extends past the native inset.
        // https://bugs.webkit.org/show_bug.cgi?id=295283
        return requiredPageBottomInset
    }

    private var webViewObscuredBottomInset: CGFloat {
        max(0, requiredPageBottomInset - pageViewportBottomInset)
    }

    private var tracksPageEnd: Bool {
        guard showsBottomToolbar, !webViewModel.hasBottomVideoControls,
              let scheme = webViewModel.currentURL?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private var windowSafeAreaInsets: UIEdgeInsets {
        // The first foreground scene can belong to another browser window.
        // Use the page's own window when computing toolbar/video clearance.
        webViewModel.webView?.window?.safeAreaInsets ?? .zero
    }

    private var toolbarGlassTint: Color? {
        searchVM.isIncognito ? Color.teal.opacity(0.14) : nil
    }

    private func pinnedFooterBackground(_ footer: WebPagePinnedFooter) -> WebPageEdgeColor? {
        if BrowserInitialPreferences.extendsPageBackground() {
            if let color = footer.color { return color }
            if let palette = webViewModel.pageEdgePalette { return WebPageEdgePalette.dominant(palette.bottom) }
        }
        // A centered iPad toolbar leaves the page visible on either side.
        // Keep the banner's clearance without covering the full width.
        if UIDevice.current.userInterfaceIdiom == .pad { return nil }
        let value = appColorScheme == .dark ? 0.0 : 1.0
        return WebPageEdgeColor(red: value, green: value, blue: value)
    }

    private var isUsingCompactToolbar: Bool {
        toolbarMinimized && !requiresExpandedToolbar
    }

    private var browserToolbarChrome: some View {
        let addressSwipe = toolbarTabTransition?.addressSwipe
        let progress = toolbarTabTransition?.itemProgress ?? 0
        let scale = toolbarConfiguration.size
        return VStack(spacing: 0) {
            // The address capsule and swipe recognizer stay mounted while
            // the side buttons appear or disappear around the same center.
            configuredBrowserToolbar(
                addressSwipe: addressSwipe, itemProgress: progress,
                onExpandCompactToolbar: isUsingCompactToolbar ? { toolbarMinimized = false } : nil
            )
            .frame(maxWidth: 720, minHeight: BrowserChromeLayout.toolbarHitHeight(scale: scale, compact: isUsingCompactToolbar))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isUsingCompactToolbar)
            .padding(.horizontal, BrowserChromeLayout.toolbarOuterPadding)
            .backgroundPreferenceValue(BrowserToolbarAddressBounds.self) { address in
                if !voiceOverEnabled, let onToolbarTabSwipe, tabManager != nil,
                   tabManager?.showTabOverview != true, !showAddressEditor {
                    GeometryReader { proxy in
                        BrowserToolbarSwipe(
                            onSwipe: onToolbarTabSwipe,
                            underlyingPage: isUsingCompactToolbar ? webViewModel.webView : nil,
                            addressFrame: address.map { proxy[$0] },
                            onAddressSwipe: canHandleAddressBarSwipe ? handleAddressBarSwipe : nil
                        )
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .padding(.bottom, BrowserChromeLayout.bottomSpacing + bottomToolbarLift)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            // Keep the choices above the finger at the point of release, including in landscape.
            let clearance = min(browserViewportHeight * 0.34,
                                AddressSwipeTrack.commitDistance(viewportHeight: browserViewportHeight) + 56)
            AddressSwipeFeedback(dismissal: toolbarPageDismissal, actionAt: { addressSwipes[$0] },
                                 available: canPerformAddressSwipe)
                .fixedSize(horizontal: false, vertical: true)
                .alignmentGuide(.top) { $0[.bottom] + clearance }
                .allowsHitTesting(false)
        }
    }

    private var canHandleAddressBarSwipe: Bool {
        isActiveTab && !isFullscreen && !showAddressEditor && addressSwipes.actions.contains { $0 != .none }
            && webViewModel.manualAdSelection == nil && webViewModel.domainNavigationConfirmation == nil
            && tabManager?.activeWebViewModel === webViewModel && tabManager?.showTabOverview != true
    }

    private func canPerformAddressSwipe(_ action: BrowserSwipeAction) -> Bool {
        if isShowingNewTabPage && (action == .closeTab || action == .reload) { return false }
        return canPerformSwipeAction(action)
    }

    private func handleAddressBarSwipe(_ event: BrowserToolbarSwipeEvent, horizontal: CGFloat) {
        let dismissal = toolbarPageDismissal
        guard !dismissal.isClosing else { return }
        guard canHandleAddressBarSwipe, toolbarTabTransition == nil,
              let tabManager, let tabID = tabManager.activeTab?.id else {
            dismissal.reset()
            return
        }
        var track = dismissal.track
        switch event {
        case .moved(let distance):
            dismissal.completion?.cancel()
            dismissal.completion = nil
            track.update(up: distance, horizontal: horizontal, viewportHeight: browserViewportHeight)
            let action = addressSwipes[track.slot]
            let enabled = canPerformAddressSwipe(action)
            if track != dismissal.track {
                if enabled && track.armed && (!dismissal.track.armed || track.slot != dismissal.track.slot) {
                    BrowserSwipeFeedback.selection()
                }
                dismissal.track = track
            }
            guard !reduceMotion else { return }
            guard action == .closeTab && enabled && track.visible else {
                if dismissal.presentation.distance > 0 {
                    withAnimation(.easeOut(duration: 0.15)) { dismissal.presentation = .init() }
                }
                return
            }
            if dismissal.preview == nil {
                let current = tabManager.activeTabIndex
                let next = tabManager.tabs.indices.contains(current + 1) ? current + 1 : current - 1
                if tabManager.tabs.indices.contains(next) {
                    let tab = tabManager.tabs[next]
                    dismissal.preview = .init(offset: 0, model: tab.webViewModel, title: tab.displayTitle)
                }
            }
            dismissal.presentation.distance = min(distance, browserViewportHeight * 0.7)
        case .ended(let distance, let projected):
            track.update(up: distance, horizontal: horizontal, viewportHeight: browserViewportHeight, projected: projected)
            let action = addressSwipes[track.slot]
            guard track.armed && canPerformAddressSwipe(action) else {
                settleToolbarDismissal(tabID: tabID, manager: tabManager)
                return
            }
            if action == .closeTab {
                settleToolbarDismissal(closingSlot: track.slot, tabID: tabID, manager: tabManager)
            } else {
                dismissal.reset()
                executeSwipeAction(action, tabID: tabID)
            }
        case .cancelled:
            settleToolbarDismissal(tabID: tabID, manager: tabManager)
        }
    }

    private func settleToolbarDismissal(closingSlot: AddressSwipeSlot? = nil, tabID: UUID, manager: TabManager) {
        let dismissal = toolbarPageDismissal
        dismissal.track = .init()
        let closing = closingSlot != nil
        if reduceMotion || (!closing && dismissal.presentation.distance == 0) {
            dismissal.reset()
            if closing { manager.closeTab(id: tabID) }
            return
        }
        dismissal.isClosing = closing
        let duration = closing ? 0.23 : 0.30
        withAnimation(closing ? .timingCurve(0.26, 0.65, 0.46, 1, duration: duration)
                             : .spring(response: 0.30, dampingFraction: 0.88)) {
            dismissal.presentation = closing
                ? .init(distance: max(browserViewportHeight * 0.90, dismissal.presentation.distance), opacity: 0)
                : .init()
        }
        dismissal.completion = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            if let closingSlot, manager.activeTab?.id == tabID, canHandleAddressBarSwipe,
               addressSwipes[closingSlot] == .closeTab, canPerformAddressSwipe(.closeTab) {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { manager.closeTab(id: tabID) }
            }
            dismissal.reset()
        }
    }

    private func configuredBrowserToolbar(
        showsOnlyMore: Bool = false,
        isFullscreenMenu: Bool = false,
        addressSwipe: BrowserToolbarAddressSwipe? = nil,
        itemProgress: CGFloat = 0,
        onExpandCompactToolbar: (() -> Void)? = nil,
        onFloatingMoreDragChanged: ((CGSize) -> Void)? = nil,
        onFloatingMoreDragEnded: ((CGSize) -> Void)? = nil
    ) -> some View {
        WebViewToolbar(
            viewModel: webViewModel,
            isBookmarked: $isBookmarked,
            addressSwipe: addressSwipe,
            swipeProgress: itemProgress,
            platformPicker: platformPicker,
            tabManager: tabManager,
            onShare: {
                shareCurrentPage()
            },
            onBookmarkToggle: { handleBookmarkToggle() },
            onShowPrivacy: { showPrivacyPanel = true },
            onPrivacySettings: { showPrivacySettings = true },
            onSetPrivateMode: { enabled in
                setPrivateMode(enabled)
            },
            onManageAdBlock: { showAdBlockManager = true },
            onShowLibrary: { libraryDestination = .bookmarks },
            onOpenLibrary: { libraryDestination = $0 },
            onWiFiTransfer: { showWiFiTransfer = true },
            onShowExtensions: { showExtensionCenter = true },
            onReorderExtensions: { showExtensionOrder = true },
            onGoHome: onGoHome,
            onNewTab: tabManager.map { manager in
                { manager.openNewTab(); searchVM.isSearching = true }
            },
            onNewPrivateTab: tabManager == nil ? nil : requestPrivateTab,
            onVoiceSearch: onRequestVoiceSearch,
            onScanQR: onCustomLandingAction.map { perform in { perform(.scanner) } },
            onEditAddress: { presentAddressEditor() },
            onAddressTranslation: { handleAddressTranslationAction() },
            onHideToolbar: { hideToolbar() },
            onOpenSettings: onOpenSettings,
            isFullscreen: isFullscreenMenu,
            fullscreenHandleEdge: fullscreenHandleEdge,
            showsFullscreenExitHint: showFullscreenExitHint,
            onToggleFullscreen: { toggleFullscreen() },
            onOpenSafariCompatibility: { openSafariCompatibilityMode() },
            onOpenDefaultBrowser: { openCurrentPageInDefaultBrowser() },
            onCapturePage: { showCaptureOptions = true },
            onWebPiP: {
                guard isActiveTab else { return }
                if webPiP.phase != .idle { webPiP.stop(); return }
                webViewModel.cancelRegionTranslation()
                webPiP.select(webViewModel.webView, frames: webViewModel.mediaFrameInfos)
                webPiP.restoreSource = { [weak searchVM, weak tabManager, weak webViewModel] in
                    guard let webViewModel, tabManager?.activeWebViewModel === webViewModel else { return }
                    searchVM?.isSearching = true
                }
            },
            webPiPRunning: webPiP.phase != .idle,
            onInspectResources: { showResourceInspector = true },
            onReadArticle: { showArticleReader = true },
            onTranslatePage: { showTranslationSheet = true },
            onMoreMenuPresentationChange: { isPresented in
                if isFullscreenMenu {
                    fullscreenControlsPresentationChanged(isPresented)
                    return
                }
                toolbarInteractionLocked = isPresented
                if isPresented, toolbarMinimized, onExpandCompactToolbar == nil {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                        toolbarMinimized = false
                    }
                }
            },
            showsOnlyMore: showsOnlyMore,
            onExpandCompactToolbar: onExpandCompactToolbar,
            onRestoreToolbar: { restoreToolbar() },
            onFloatingMoreDragChanged: onFloatingMoreDragChanged,
            onFloatingMoreDragEnded: onFloatingMoreDragEnded
        )
    }

    private var floatingMoreOverlay: some View {
        GeometryReader { proxy in
            let bounds = floatingMoreBounds(
                in: proxy.size,
                safeAreaInsets: proxy.safeAreaInsets
            )
            let basePosition = floatingMorePosition(in: bounds)
            let dragPosition = clampedFloatingMorePosition(
                CGPoint(
                    x: basePosition.x + floatingMoreDragTranslation.width,
                    y: basePosition.y + floatingMoreDragTranslation.height
                ),
                in: bounds
            )

            configuredBrowserToolbar(
                showsOnlyMore: true,
                onFloatingMoreDragChanged: { translation in
                    floatingMoreDragTranslation = translation
                },
                onFloatingMoreDragEnded: { translation in
                    finishFloatingMoreDrag(
                        from: basePosition,
                        translation: translation,
                        in: bounds
                    )
                }
            )
                .position(dragPosition)
        }
        .accessibilityElement(children: .contain)
    }

    private func floatingMoreBounds(
        in size: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGRect {
        let buttonCenterInset: CGFloat = 28
        let minimumX = safeAreaInsets.leading + buttonCenterInset
        let maximumX = max(minimumX, size.width - safeAreaInsets.trailing - buttonCenterInset)
        let minimumY = safeAreaInsets.top + buttonCenterInset
        let maximumY = max(minimumY, size.height - safeAreaInsets.bottom - buttonCenterInset)
        return CGRect(
            x: minimumX,
            y: minimumY,
            width: maximumX - minimumX,
            height: maximumY - minimumY
        )
    }

    private func floatingMorePosition(in bounds: CGRect) -> CGPoint {
        let verticalFraction = min(max(floatingMoreVerticalFraction, 0), 1)
        let y = bounds.minY + bounds.height * verticalFraction
        let x: CGFloat = switch floatingMoreAttachment {
        case .left:
            bounds.minX
        case .right:
            bounds.maxX
        }
        return CGPoint(x: x, y: y)
    }

    private func clampedFloatingMorePosition(
        _ position: CGPoint,
        in bounds: CGRect
    ) -> CGPoint {
        CGPoint(
            x: min(max(position.x, bounds.minX), bounds.maxX),
            y: min(max(position.y, bounds.minY), bounds.maxY)
        )
    }

    private func finishFloatingMoreDrag(
        from start: CGPoint,
        translation: CGSize,
        in bounds: CGRect
    ) {
        let position = clampedFloatingMorePosition(
            CGPoint(
                x: start.x + translation.width,
                y: start.y + translation.height
            ),
            in: bounds
        )
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            floatingMoreDragTranslation = .zero
            if bounds.height > 0 {
                floatingMoreVerticalFraction = (position.y - bounds.minY) / bounds.height
            }
            floatingMoreAttachment = position.x <= bounds.midX ? .left : .right
        }
        HapticsManager.selection()
    }

    private func restoreToolbar() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            toolbarManuallyHidden = false
            toolbarMinimized = false
        }
    }

    private func hideToolbar() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            toolbarMinimized = false
            toolbarManuallyHidden = true
        }
    }

    private var fullscreenExitHandle: some View {
        let isTop = fullscreenHandleEdge == .top
        let inset = isTop ? max(windowSafeAreaInsets.top, 24) + 8
            : max(bottomSafeAreaInset, windowSafeAreaInsets.bottom, 8) + FullscreenHandleLayout.bottomSpacing
        return configuredBrowserToolbar(isFullscreenMenu: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isTop ? .top : .bottom)
            .padding(isTop ? .top : .bottom, inset)
            .padding(.horizontal, 16)
    }

    private func dismissSwipePanel() {
        swipeActionTask?.cancel(); swipeActionTask = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { webViewModel.swipeActionRequest = nil }
    }

    private func performPullAction(_ action: BrowserPullAction) {
        guard isActiveTab, !showAddressEditor, !isShowingNewTabPage,
              tabManager?.showTabOverview != true, webViewModel.manualAdSelection == nil,
              webViewModel.domainNavigationConfirmation == nil else { return }
        if let tabManager, tabManager.activeWebViewModel !== webViewModel { return }
        switch action {
        case .search: presentAddressEditor()
        case .tabs: tabManager?.showTabOverview = true
        case .newTab: tabManager?.openNewTab(); searchVM.isSearching = true
        case .home: onGoHome?()
        case .reload, .forceReload, .none: break
        }
    }

    private func canPerformSwipeAction(_ action: BrowserSwipeAction) -> Bool {
        switch action {
        case .back: webViewModel.canGoBack
        case .forward: webViewModel.canGoForward
        case .tabs, .newTab, .closeTab: tabManager?.activeWebViewModel === webViewModel
        case .restoreTab: tabManager?.isPrivateBrowsingSession == false && tabManager?.recentlyClosed.isEmpty == false
        case .home: onGoHome != nil
        case .none: false
        default: true
        }
    }

    private func performSwipeAction(_ action: BrowserSwipeAction, request: BrowserSwipeRequest) {
        guard isActiveTab, webViewModel.swipeActionRequest?.id == request.id,
              request.phase == .ready, request.url == webViewModel.currentURL else { return }
        guard canPerformSwipeAction(action) else { dismissSwipePanel(); return }
        let tabID = tabManager?.activeTab?.id
        if action == .closeTab, let tabID, !reduceMotion {
            request.phase = .executing
            swipeActionTask?.cancel()
            swipeActionTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
                guard webViewModel.swipeActionRequest?.id == request.id, request.url == webViewModel.currentURL,
                      tabManager?.activeWebViewModel === webViewModel else { return }
                BrowserSwipeFeedback.executed()
                dismissSwipePanel()
                tabManager?.closeTab(id: tabID)
            }
            return
        }
        BrowserSwipeFeedback.executed()
        dismissSwipePanel()
        executeSwipeAction(action, tabID: tabID)
    }

    private func executeSwipeAction(_ action: BrowserSwipeAction, tabID: UUID?) {
        switch action {
        case .restoreTab: tabManager?.restoreLastClosedTab()
        case .closeTab: if let tabID { tabManager?.closeTab(id: tabID) }
        case .tabs: tabManager?.showTabOverview = true
        case .newTab: tabManager?.openNewTab(); searchVM.isSearching = true
        case .back: webViewModel.goBack()
        case .forward: webViewModel.goForward()
        case .reload: webViewModel.reload()
        case .home: onGoHome?()
        case .showToolbar:
            exitFullscreen()
            toolbarManuallyHidden = false
            toolbarMinimized = false
        case .none, .menu: break
        }
    }

    private var canRevealFullscreenHandle: Bool {
        isActiveTab && isFullscreen && !showFullscreenExitHandle
    }

    private var fullscreenHandleRevealGesture: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .local)
            .onEnded { value in
                revealFullscreenHandleAfterSwipe(
                    startY: value.startLocation.y, viewportHeight: browserViewportHeight, translation: value.translation
                )
            }
    }

    private func revealFullscreenHandleAfterSwipe(startY: CGFloat, viewportHeight: CGFloat, translation: CGSize) {
        let inset = fullscreenHandleEdge == .top ? windowSafeAreaInsets.top
            : max(bottomSafeAreaInset, windowSafeAreaInsets.bottom)
        guard canRevealFullscreenHandle, viewportHeight > 0,
              FullscreenHandleRevealGesture.shouldReveal(translation: translation, edge: fullscreenHandleEdge),
              FullscreenHandleRevealGesture.beginsNearEdge(startY: startY, viewportHeight: viewportHeight,
                  edge: fullscreenHandleEdge, safeAreaInset: inset) else { return }
        revealFullscreenExitHandle()
    }

    private func toggleFullscreen() {
        if isFullscreen {
            exitFullscreen(playsFeedback: false)
            return
        }
        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)) {
            isFullscreen = true
            toolbarMinimized = false
        }
    }

    private func exitFullscreen(playsFeedback: Bool = true) {
        guard isFullscreen else { return }
        fullscreenHintDismissTask?.cancel()
        if playsFeedback { HapticsManager.light() }
        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)) {
            fullscreenControlsPresented = false
            isFullscreen = false
            toolbarMinimized = false
        }
    }

    private func updateFullscreenPresentation(isFullscreen: Bool) {
        fullscreenHintDismissTask?.cancel()
        fullscreenHintDismissTask = nil

        guard isFullscreen else {
            fullscreenControlsPresented = false
            showFullscreenExitHandle = false
            showFullscreenExitHint = false
            return
        }

        // Full screen temporarily replaces browser chrome, but it must not
        // overwrite the user's persisted toolbar visibility preference.
        toolbarMinimized = false

        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            fullscreenControlsPresented = false
            showFullscreenExitHandle = true
            showFullscreenExitHint = true
        }
        scheduleFullscreenHandleDismiss()
    }

    private func revealFullscreenExitHandle() {
        guard isFullscreen, !showFullscreenExitHandle else { return }
        fullscreenHintDismissTask?.cancel()

        HapticsManager.light()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            fullscreenControlsPresented = false
            showFullscreenExitHint = false
            showFullscreenExitHandle = true
        }
        scheduleFullscreenHandleDismiss()
    }

    private func fullscreenControlsPresentationChanged(_ isPresented: Bool) {
        guard isFullscreen, fullscreenControlsPresented != isPresented else { return }
        fullscreenControlsPresented = isPresented
        if isPresented {
            fullscreenHintDismissTask?.cancel()
            fullscreenHintDismissTask = nil
            showFullscreenExitHint = false
        } else {
            scheduleFullscreenHandleDismiss()
        }
    }

    private var fullscreenDisplayTitle: String {
        let pageTitle = webViewModel.pageTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !pageTitle.isEmpty {
            return pageTitle
        }

        guard let host = webViewModel.currentURL?.host else {
            return LanguageManager.shared.localizedString("tab_new_tab")
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private func shareCurrentPage() {
        guard pendingShareCapture == nil, sharePreview == nil, let url = webViewModel.currentURL else { return }
        let obscuredBottom = max(0,
            (showsBottomToolbar ? pageBottomClearance : videoViewportBottomInset) - pageViewportBottomInset)
        let source = webViewModel.hasPresentedContent && webViewModel.errorMessage == nil && !webViewModel.showSnapshotWhileRestoring
            ? webViewModel.webView : nil
        let document = webViewModel.snapshotDocumentGeneration
        let preview = WebPageSharePreviewModel(url: url, title: fullscreenDisplayTitle,
                                              webView: source, obscuredBottom: obscuredBottom)
        pendingShareCapture = Task { @MainActor in
            await preview.captureWhilePageIsVisible {
                webViewModel.snapshotDocumentGeneration == document && webViewModel.webView === source
            }
            guard !Task.isCancelled else { return }
            pendingShareCapture = nil
            guard tabManager == nil || tabManager?.activeWebViewModel === webViewModel,
                  webViewModel.currentURL == url else { return }
            sharePreview = preview
        }
    }

    private func handleAddressTranslationAction() {
        let hasTranslation = webViewModel.isPageTranslationApplied
            || webViewModel.isTranslatingPage
            || webViewModel.imageTranslationRequest != nil
            || isGoogleTranslationPageURL(webViewModel.currentURL)
        translationUsesAppDefault = !hasTranslation
        showTranslationSheet = true
    }

    private var canShowRegionTranslationShortcut: Bool {
        showsRegionTranslationShortcut && WebPageTranslationSheet.supportsRegionTranslation
            && isActiveTab && showsBrowserControls && !showAddressEditor && !showTranslationSheet
            && tabManager?.showTabOverview != true && webViewModel.hasPresentedContent
            && webViewModel.manualAdSelection == nil && webViewModel.manualAdSavedRuleID == nil
            && webViewModel.regionTranslationRequest == nil
            && webViewModel.currentURL.map(WebContextLinkPreview.supports) == true
    }

    private var regionTranslationShortcut: some View {
        Button(action: startRegionTranslationFromShortcut) {
            Image(systemName: "lasso")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(.primary.opacity(0.13), lineWidth: 0.5) }
                .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LanguageManager.shared.localizedString("web_translate_region"))
        .accessibilityIdentifier("browser.translate.region.shortcut")
        .appContextMenu {
            Button {
                showsRegionTranslationShortcut = false
            } label: {
                Label(LanguageManager.shared.localizedString("web_translate_region_shortcut_hide"), systemImage: "eye.slash")
            }
            Button {
                showTranslationSheet = true
            } label: {
                Label(LanguageManager.shared.localizedString("web_translate"), systemImage: "character.book.closed")
            }
        }
        .padding(.trailing, 12)
        // Leave room for the page's own chapter controls above the browser toolbar.
        .padding(.bottom, bottomOverlayClearance + 72)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    private func startRegionTranslationFromShortcut() {
        guard #available(iOS 18.0, *), let webView = webViewModel.webView, let url = webView.url else { return }
        if !webViewModel.canStartRegionTranslation {
            showTranslationSheet = true
            return
        }
        Task { @MainActor in
            let languages = await LanguageAvailability().supportedLanguages
            guard canShowRegionTranslationShortcut, webViewModel.webView === webView, webView.url == url else { return }
            guard webViewModel.canStartRegionTranslation else {
                showTranslationSheet = true
                return
            }
            let targets = WebTranslationLanguageCatalog.appleTargets(from: languages)
            let saved = regionTranslationTargetID.isEmpty ? appleTranslationTargetID : regionTranslationTargetID
            let targetID = WebTranslationLanguageCatalog.resolvedTargetID(saved, in: targets)
            guard let target = targets.first(where: { $0.id == targetID })?.appleLanguage else {
                showTranslationSheet = true
                return
            }
            webViewModel.startRegionTranslation(target: target)
        }
    }

    private func capturePage(_ mode: WebPageCaptureMode) {
        guard !isCapturingPage else { return }
        capturesWebArchive = false
        let source = webViewModel.webView
        let document = webViewModel.snapshotDocumentGeneration
        completedCaptureParts = 0; totalCaptureParts = 0
        isCapturingPage = true
        Task { @MainActor in
            do {
                captureResult = try await WebPageCaptureService.capture(mode, from: source, isCurrentDocument: {
                    webViewModel.snapshotDocumentGeneration == document && webViewModel.webView === source
                }) { completed, total in
                    completedCaptureParts = completed; totalCaptureParts = total
                }
                HapticsManager.success()
            } catch {
                captureError = error.localizedDescription
                HapticsManager.error()
            }
            isCapturingPage = false
        }
    }

    private func exportPagePDF() {
        guard !isCapturingPage else { return }
        capturesWebArchive = false
        completedCaptureParts = 0; totalCaptureParts = 0
        isCapturingPage = true
        let title = webViewModel.pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            do {
                pdfResult = try await WebPagePDFService.export(
                    from: webViewModel.webView,
                    title: title,
                    onProgress: { completed, total in
                        completedCaptureParts = completed; totalCaptureParts = total
                    }
                )
                HapticsManager.success()
            } catch {
                captureError = error.localizedDescription
                HapticsManager.error()
            }
            isCapturingPage = false
        }
    }

    private func savePageArchive() {
        guard !isCapturingPage, let source = webViewModel.webView else { return }
        capturesWebArchive = true
        let document = webViewModel.snapshotDocumentGeneration
        completedCaptureParts = 0
        totalCaptureParts = 0
        isCapturingPage = true
        Task { @MainActor in
            defer { isCapturingPage = false }
            do {
                let file = try await WebPageArchiveService.save(from: source) {
                    webViewModel.snapshotDocumentGeneration == document && webViewModel.webView === source
                }
                archiveNotice = AppAccessibility.formatted(
                    "web_capture_offline_saved",
                    AppLocalization.string("library"),
                    AppLocalization.string("library_files_tab"),
                    file.lastPathComponent
                )
            } catch is CancellationError {
                return
            } catch {
                captureError = error.localizedDescription
            }
        }
    }

    private func scheduleFullscreenHandleDismiss() {
        fullscreenHintDismissTask?.cancel()
        fullscreenHintDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            guard !fullscreenControlsPresented else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                showFullscreenExitHint = false
                showFullscreenExitHandle = false
            }
        }
    }

    // MARK: - Bookmark

    private func handleBookmarkToggle() {
        guard let url = webViewModel.currentURL?.absoluteString
                ?? webViewModel.webView?.url?.absoluteString else { return }
        let title = webViewModel.pageTitle.isEmpty ? url : webViewModel.pageTitle
        do {
            let saved = try bookmarkViewModel.toggleBookmark(title: title, url: url, platformName: nil, context: modelContext)
            quickLinkCandidate = nil
            isBookmarked = saved != nil
            if showBookmarksOnHome, let saved, BookmarkService.isQuickLinkURL(saved.urlString) {
                bookmarkToastID = nil
                quickLinkCandidate = BookmarkListEntry(saved)
                return
            }
        } catch {
            bookmarkSaveError = error.localizedDescription
            return
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            bookmarkToastID = UUID()
        }
    }

    private func syncBookmarkState(for url: URL?) {
        guard let s = url?.absoluteString else { isBookmarked = false; return }
        isBookmarked = bookmarkViewModel.isBookmarked(url: s, context: modelContext)
    }

    private var addressEditor: some View {
        BrowserAddressEditorSheet(
            initialText: addressEditorInput.flatMap { $0.text.isEmpty ? nil : $0.text }
                ?? addressEditorText ?? webViewModel.currentURL?.absoluteString ?? "",
            initialURL: webViewModel.currentURL?.absoluteString ?? "",
            onOpen: { value in
                showAddressEditor = false
                onAddressSearch?(value, nil)
            },
            onOpenURL: { url in
                showAddressEditor = false
                openURLFromBrowserControls(url)
            },
            onVoiceInput: {
                requestVoiceAfterAddressEditorDismisses = true
                showAddressEditor = false
            },
            onDismiss: { showAddressEditor = false }
        )
        .background { MiniVideoObstruction().allowsHitTesting(false) }
    }

    private func presentAddressEditor() {
        guard isActiveTab, !showAddressEditor else { return }
        dismissSwipePanel()
        toolbarInteractionLocked = true
        toolbarMinimized = false
        showAddressEditor = true
    }

    private func handleAddressEditorDismissal() {
        guard requestVoiceAfterAddressEditorDismisses else { return }
        requestVoiceAfterAddressEditorDismisses = false
        DispatchQueue.main.async {
            onRequestVoiceSearch?()
        }
    }
}

private struct WebToolsPresentationModifier: ViewModifier {
    @ObservedObject var webViewModel: WebViewModel
    @Binding var showCaptureOptions: Bool
    let captureAtTop: Bool
    let isCapturingPage: Bool
    let capturesWebArchive: Bool
    let completedCaptureParts: Int
    let totalCaptureParts: Int
    @Binding var captureResult: WebPageCaptureResult?
    @Binding var pdfResult: WebPagePDFResult?
    @Binding var captureError: String?
    @Binding var showTranslationSheet: Bool
    let translationUsesAppDefault: Bool
    let onCapture: (WebPageCaptureMode) -> Void
    let onExportPDF: () -> Void
    let onSaveArchive: () -> Void
    let onOpenURL: (URL) -> Void

    func body(content: Content) -> some View {
        content
            .overlay(alignment: captureAtTop ? .top : .bottomTrailing) {
                Color.clear.frame(width: 44, height: 44)
                    .allowsHitTesting(false)
                    .confirmationDialog(
                        LanguageManager.shared.localizedString("web_capture"),
                        isPresented: $showCaptureOptions,
                        titleVisibility: .visible
                    ) {
                        Button(LanguageManager.shared.localizedString("web_capture_viewport")) {
                            onCapture(.viewport)
                        }
                        Button(LanguageManager.shared.localizedString("web_capture_full_page")) {
                            onCapture(.fullPage)
                        }
                        Button(LanguageManager.shared.localizedString("web_capture_pdf")) {
                            onExportPDF()
                        }
                        if let url = webViewModel.webView?.url, WebContextLinkPreview.supports(url) {
                            Button(LanguageManager.shared.localizedString("web_capture_offline"), action: onSaveArchive)
                        }
                        Button(LanguageManager.shared.localizedString("cancel"), role: .cancel) {}
                    } message: {
                        Text(LanguageManager.shared.localizedString("web_capture_full_page_limit_desc"))
                    }
            }
            .sheet(item: $captureResult) { result in
                WebPageCapturePreview(result: result)
            }
            .sheet(item: $pdfResult) { result in
                WebPagePDFPreview(result: result)
            }
            .sheet(isPresented: $showTranslationSheet) {
                WebPageTranslationSheet(
                    webView: webViewModel.webView,
                    pageURL: webViewModel.currentURL,
                    onOpenURL: onOpenURL,
                    onAppleTranslationApplied: { source, target, includeImages in
                        webViewModel.recordAppleTranslation(source: source, target: target, includeImages: includeImages)
                    },
                    onGoogleTranslationOpened: { target in
                        webViewModel.recordGoogleTranslation(target: target)
                    },
                    onRestore: { webViewModel.restoreOriginalTranslation() },
                    onStartImageTranslation: { webViewModel.startImageTranslation(target: $0) },
                    onStartRegionTranslation: { webViewModel.startRegionTranslation(target: $0) },
                    onStopImageTranslation: {
                        webViewModel.cancelRegionTranslation()
                        webViewModel.stopImageTranslation()
                    },
                    onTranslationWorkChanged: { id, active in
                        if active { webViewModel.beginPageTranslationWork(id) }
                        else { webViewModel.endPageTranslationWork(id) }
                    },
                    onTranslationProgress: { id, completed, total in
                        webViewModel.updatePageTranslationProgress(id, completed: completed, total: total)
                    },
                    isImageTranslationActive: webViewModel.imageTranslationRequest != nil,
                    canStartRegionTranslation: webViewModel.canStartRegionTranslation,
                    isPageTranslationApplied: webViewModel.isPageTranslationApplied,
                    preferencePage: webViewModel.translationPage,
                    currentChoice: webViewModel.currentTranslationChoice,
                    usesAppDefault: translationUsesAppDefault,
                    followsLinks: Binding(
                        get: { webViewModel.translatesFollowingLinks },
                        set: { value in
                            let target = webViewModel.currentTranslationChoice?.target
                                ?? WebTranslationLanguageCatalog.preferredIdentifier
                            webViewModel.setTranslationFollowing(value, target: target)
                        }
                    )
                )
                .presentationDetents([.fraction(0.68), .large])
                .presentationDragIndicator(.visible)
            }
            .alert(
                LanguageManager.shared.localizedString("web_translate_failed"),
                isPresented: Binding(
                    get: { webViewModel.imageTranslationError != nil },
                    set: { if !$0 { webViewModel.clearImageTranslationError() } }
                )
            ) {
                Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
            } message: {
                Text(webViewModel.imageTranslationError ?? "")
            }
            .alert(
                LanguageManager.shared.localizedString(capturesWebArchive ? "save_failed" : "web_capture_failed"),
                isPresented: Binding(
                    get: { captureError != nil },
                    set: { if !$0 { captureError = nil } }
                )
            ) {
                Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
            } message: {
                Text(captureError ?? "")
            }
            .overlay {
                if isCapturingPage {
                    ZStack {
                        Color.black.opacity(0.12).ignoresSafeArea()
                        VStack(spacing: 10) {
                            CountedProgressView(completed: completedCaptureParts, total: totalCaptureParts)
                                .frame(maxWidth: totalCaptureParts > 0 ? 250 : nil)
                                .accessibilityIdentifier("browser.captureProgress")
                            Text(LanguageManager.shared.localizedString(capturesWebArchive ? "web_capture_offline" : "web_capture_processing"))
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    }
                    .transition(.opacity)
                }
            }
    }
}

// MARK: - Address Editor

private struct IPadBrowserAddressEditor<Content: View>: View {
    let height: CGFloat
    let bottomClearance: CGFloat
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var keyboardFrame = CGRect.zero
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { geometry in
            let frame = BrowserAddressEditorLayout.panelFrame(in: geometry.size, height: height,
                bottomClearance: bottomClearance, keyboard: keyboardFrame)
            let shape = RoundedRectangle(cornerRadius: 28)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.24)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onDismiss)
                    .accessibilityHidden(true)
                content()
                    .frame(width: frame.width, height: frame.height)
                    .background {
                        if reduceTransparency {
                            shape.fill(Color(uiColor: .systemBackground))
                        } else {
                            shape.fill(.regularMaterial)
                        }
                    }
                    .clipShape(shape)
                    .shadow(color: .black.opacity(0.16), radius: 24, y: 8)
                    .position(x: frame.midX, y: frame.midY)
            }
            .background {
                AddressEditorKeyboardFrame { keyboardFrame = $0 }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .ignoresSafeArea(.keyboard)
    }
}

private struct AddressEditorKeyboardFrame: UIViewRepresentable {
    let onFrameChange: (CGRect) -> Void

    func makeUIView(context: Context) -> TrackingView { TrackingView() }

    func updateUIView(_ view: TrackingView, context: Context) {
        view.onFrameChange = onFrameChange
    }

    final class TrackingView: UIView {
        var onFrameChange: ((CGRect) -> Void)?
        private var lastFrame = CGRect.null

        init() {
            super.init(frame: .zero)
            keyboardLayoutGuide.followsUndockedKeyboard = true
            if #available(iOS 17.0, *) { keyboardLayoutGuide.usesBottomSafeArea = false }
            let marker = UIView()
            marker.translatesAutoresizingMaskIntoConstraints = false
            addSubview(marker)
            let guide = keyboardLayoutGuide
            NSLayoutConstraint.activate([
                marker.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
                marker.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
                marker.topAnchor.constraint(equalTo: guide.topAnchor),
                marker.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            let tracked = keyboardLayoutGuide.layoutFrame.intersection(bounds)
            let frame = tracked.height > safeAreaInsets.bottom + 1 ? tracked : .zero
            guard lastFrame != frame else { return }
            lastFrame = frame
            // Auto Layout can be running inside SwiftUI's own layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastFrame == frame else { return }
                self.onFrameChange?(frame)
            }
        }
    }
}

struct BrowserAddressEditorSheet: View {
    let onOpen: (String) -> Void
    let onOpenURL: (URL) -> Void
    let onVoiceInput: () -> Void
    let onDismiss: (() -> Void)?

    @State private var text: String
    @State private var pageURLText: String
    @State private var didCopyLink = false
    @State private var copyFeedbackID = UUID()
    @State private var pageURLFocused = false
    @State private var queryFocused = false
    @State private var queryFocusRequest = 0
    @State private var pageURLFocusRequest = 0
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 54
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        initialText: String,
        initialURL: String,
        onOpen: @escaping (String) -> Void,
        onOpenURL: @escaping (URL) -> Void,
        onVoiceInput: @escaping () -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        self.onOpen = onOpen
        self.onOpenURL = onOpenURL
        self.onVoiceInput = onVoiceInput
        self.onDismiss = onDismiss
        _text = State(initialValue: initialText)
        _pageURLText = State(initialValue: initialURL)
    }

    private var trimmedQuery: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedPageURL: String { pageURLText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var destinationURL: URL? { ScannedContent(text: trimmedPageURL).webURL }

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad && !dynamicTypeSize.isAccessibilitySize {
                editorFields
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                scrollingFields
            }
        }
        .accessibilityAction(.escape) {
            if let onDismiss { onDismiss() } else { dismiss() }
        }
        .onCompatibleChange(of: pageURLText) { _, _ in
            copyFeedbackID = UUID()
            didCopyLink = false
        }
        .task(id: copyFeedbackID) {
            guard didCopyLink else { return }
            do {
                try await Task.sleep(for: .seconds(1.2))
                withAnimation(.easeInOut(duration: 0.18)) { didCopyLink = false }
            } catch { /* A new copy, edit, or dismissal cancels the old feedback. */ }
        }
    }

    private var scrollingFields: some View {
        ScrollView(.vertical) { editorFields }
            .scrollIndicators(.hidden)
            .compatibleSizeBasedBounce()
            .scrollDismissesKeyboard(.interactively)
    }

    private var editorFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            querySection
            pageURLSection
        }
        .padding(.horizontal, 18)
        .padding(.top, 22)
        .padding(.bottom, 12)
    }

    private var querySection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionLabel("current_keyword")
            HStack(spacing: 2) {
                leadingIcon("magnifyingglass", focused: queryFocused)

                PresentationSearchField(
                    text: $text,
                    placeholder: LanguageManager.shared.localizedString("search_placeholder"),
                    focusRequest: queryFocusRequest,
                    onFocusChanged: { queryFocused = $0 },
                    onSubmit: open
                )
                .frame(minWidth: 40, maxWidth: .infinity, minHeight: 34)
                .accessibilityIdentifier("addressEditor.query")

                if !text.isEmpty {
                    clearButton(label: "accessibility_clear_search", identifier: "addressEditor.clearQuery") {
                        text = ""
                        queryFocusRequest += 1
                    }
                }

                Button {
                    HapticsManager.light()
                    onVoiceInput()
                } label: {
                    Image(systemName: "mic.fill")
                }
                .buttonStyle(AddressEditorIconButtonStyle(tinted: true))
                .accessibilityLabel(LanguageManager.shared.localizedString("voice_record"))
                .accessibilityHint(LanguageManager.shared.localizedString("accessibility_voice_search_hint"))
                .accessibilityIdentifier("addressEditor.voice")

                Button(action: open) {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(AddressEditorIconButtonStyle(prominent: true))
                .disabled(trimmedQuery.isEmpty)
                .accessibilityLabel(LanguageManager.shared.localizedString("search"))
                .accessibilityIdentifier("addressEditor.search")
            }
            .modifier(AddressEditorRowStyle(focused: queryFocused, height: rowHeight))
        }
    }

    private var pageURLSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionLabel("current_page_link")
            HStack(spacing: 2) {
                leadingIcon("link", focused: pageURLFocused)

                PresentationSearchField(
                    text: $pageURLText,
                    placeholder: "https://",
                    accessibilityLabel: LanguageManager.shared.localizedString("current_page_link"),
                    keyboardType: .URL,
                    textStyle: .subheadline,
                    focusesOnPresentation: false,
                    focusRequest: pageURLFocusRequest,
                    onFocusChanged: { pageURLFocused = $0 },
                    onSubmit: openPageURL
                )
                .frame(minWidth: 40, maxWidth: .infinity, minHeight: 34)
                .accessibilityIdentifier("addressEditor.pageURL")

                if !pageURLText.isEmpty {
                    clearButton(label: "privacy_clear_action", identifier: "addressEditor.clearPageURL") {
                        pageURLText = ""
                        pageURLFocusRequest += 1
                    }
                    .accessibilityValue(LanguageManager.shared.localizedString("current_page_link"))
                }

                Button(action: copyPageURL) {
                    Image(systemName: didCopyLink ? "checkmark" : "doc.on.doc")
                        .compatibleSymbolReplacement()
                        .foregroundStyle(didCopyLink ? Color.green : Color.secondary)
                }
                .buttonStyle(AddressEditorIconButtonStyle())
                .disabled(trimmedPageURL.isEmpty)
                .accessibilityLabel(LanguageManager.shared.localizedString(didCopyLink ? "copied" : "copy_link"))
                .accessibilityIdentifier("addressEditor.copy")

                Button(action: openPageURL) {
                    Image(systemName: "arrow.up.right")
                }
                .buttonStyle(AddressEditorIconButtonStyle(prominent: true))
                .disabled(trimmedPageURL.isEmpty)
                .disabled(destinationURL == nil)
                .accessibilityLabel(LanguageManager.shared.localizedString("open_directly"))
                .accessibilityIdentifier("addressEditor.openURL")
            }
            .modifier(AddressEditorRowStyle(focused: pageURLFocused, height: rowHeight))
        }
    }

    private func sectionLabel(_ key: String) -> some View {
        Text(LanguageManager.shared.localizedString(key))
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 2)
    }

    private func leadingIcon(_ name: String, focused: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(focused ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .frame(width: 20)
            .accessibilityHidden(true)
    }

    private func clearButton(label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .buttonStyle(AddressEditorIconButtonStyle())
        .accessibilityLabel(LanguageManager.shared.localizedString(label))
        .accessibilityIdentifier(identifier)
    }

    private func copyPageURL() {
        guard !trimmedPageURL.isEmpty else { return }
        UIPasteboard.general.string = trimmedPageURL
        HapticsManager.light()
        withAnimation(.easeInOut(duration: 0.18)) { didCopyLink = true }
        copyFeedbackID = UUID()
    }

    private func open() {
        guard !trimmedQuery.isEmpty else { return }
        HapticsManager.selection()
        onOpen(trimmedQuery)
    }

    private func openPageURL() {
        guard let url = destinationURL else { return }
        HapticsManager.selection()
        onOpenURL(url)
    }
}

private struct AddressEditorRowStyle: ViewModifier {
    let focused: Bool
    let height: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let row = content
            .padding(.leading, 12)
            .padding(.trailing, 5)
            .frame(minHeight: max(54, height))
            .overlay {
                shape.strokeBorder(focused ? AnyShapeStyle(.tint.opacity(0.55)) : AnyShapeStyle(.primary.opacity(0.10)), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        if reduceTransparency {
            row.background(Color(uiColor: .secondarySystemBackground), in: shape)
        } else if #available(iOS 26.0, *) {
            row.glassEffect(.regular, in: shape)
        } else {
            row.background(.regularMaterial, in: shape)
        }
    }
}

private struct AddressEditorIconButtonStyle: ButtonStyle {
    var prominent = false
    var tinted = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .frame(width: AppControlMetrics.iconDiameter, height: AppControlMetrics.iconDiameter)
            .background {
                if prominent { Circle().fill(.tint) }
            }
            .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.3)
    }
}

// MARK: - Load Error

struct BrowserLoadErrorView: View {
    let message: String
    let url: URL?
    let onRetry: () -> Void
    let onGoHome: (() -> Void)?
    let onOpenCompatibility: (() -> Void)?
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                content
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .compatibleSizeBasedBounce()
        }
        .background(Color(UIColor.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser.error")
        .onCompatibleChange(of: url) { _, _ in copied = false; copyResetTask?.cancel() }
        .onDisappear { copyResetTask?.cancel() }
    }

    // The same native content renders tab covers without an offscreen ScrollView.
    var content: some View {
        VStack(spacing: 24) {
            VStack(spacing: 14) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 27, weight: .regular))
                    .foregroundStyle(Color.themePrimary)
                    .frame(width: 64, height: 64)
                    .background(Color.themePrimary.opacity(0.1), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityHidden(true)
                Text(LanguageManager.shared.localizedString("load_error"))
                    .font(.title2.weight(.semibold))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("browser.error.message")
            }

            if let url {
                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: url.absoluteString)
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.85))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("browser.error.url")
                    Divider()
                    Button { copyAddress(url) } label: {
                        Label(LanguageManager.shared.localizedString(copied ? "link_copied" : "copy_link"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.themePrimary)
                    .transaction { transaction in
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                    .accessibilityIdentifier("browser.error.copy-url")
                }
                .padding(16)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.18), lineWidth: 0.5))
            }

            VStack(spacing: 10) {
                Button(action: onRetry) {
                    Label(LanguageManager.shared.localizedString("retry"), systemImage: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.themePrimary, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .foregroundStyle(.white)
                }
                .accessibilityIdentifier("browser.error.retry")

                if let onGoHome {
                    Button(action: onGoHome) {
                        Label(LanguageManager.shared.localizedString("home_screen"), systemImage: "house")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("browser.error.home")
                }
                if let onOpenCompatibility {
                    Button(action: onOpenCompatibility) {
                        Label(LanguageManager.shared.localizedString("safari_compatibility_mode"), systemImage: "safari")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("browser.error.compatibility")
                }
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, 28)
        .padding(.vertical, 32)
    }

    private func copyAddress(_ url: URL) {
        UIPasteboard.general.string = url.absoluteString
        HapticsManager.selection()
        copied = true
        AppAccessibility.announce(LanguageManager.shared.localizedString("link_copied"))
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }
}

// MARK: - Safari Compatibility Mode

@MainActor
private final class SafariCompatibilityPresenter: NSObject, ObservableObject, @preconcurrency SFSafariViewControllerDelegate {
    private weak var presentedController: SFSafariViewController?
    @Published private(set) var isOpening = false
    @Published var failedToOpen = false
    private var presentationTask: Task<Void, Never>?

    deinit { presentationTask?.cancel() }

    func present(url: URL, sourceView: UIView?) {
        guard presentedController == nil, !isOpening else { return }
        isOpening = true
        failedToOpen = false
        presentationTask = Task { [weak self, weak sourceView] in
            guard let self else { return }
            defer { self.isOpening = false }
            // Menu dismissal and keyboard transitions own the presentation stack.
            // Wait for a stable presenter instead of presenting on a disappearing popover.
            for _ in 0..<40 {
                guard !Task.isCancelled else { return }
                if let presenter = self.topViewController(for: sourceView),
                   !presenter.isBeingDismissed, !presenter.isBeingPresented,
                   presenter.transitionCoordinator == nil,
                   presenter.viewIfLoaded?.window != nil,
                   presenter.modalPresentationStyle != .popover {
                    self.show(url, from: presenter)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            self.failedToOpen = true
        }
    }

    private func show(_ url: URL, from presentingController: UIViewController) {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        configuration.barCollapsingEnabled = true
        let controller = SFSafariViewController(url: url, configuration: configuration)
        controller.dismissButtonStyle = .close
        controller.modalPresentationStyle = .fullScreen
        controller.delegate = self
        presentedController = controller
        presentingController.present(controller, animated: true)
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        controller.dismiss(animated: true) { [weak self] in
            self?.presentedController = nil
        }
    }

    private func topViewController(for sourceView: UIView?) -> UIViewController? {
        let sourceScene = sourceView?.window?.windowScene
        let foregroundScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard let scene = sourceScene ?? foregroundScene,
              let root = scene.keyWindow?.rootViewController else {
            return nil
        }
        return visibleViewController(from: root)
    }

    private func visibleViewController(from root: UIViewController) -> UIViewController {
        if let presented = root.presentedViewController {
            return visibleViewController(from: presented)
        }
        if let navigation = root as? UINavigationController,
           let visible = navigation.visibleViewController {
            return visibleViewController(from: visible)
        }
        if let tabs = root as? UITabBarController,
           let selected = tabs.selectedViewController {
            return visibleViewController(from: selected)
        }
        return root
    }
}

private struct SafariCompatibilityFeedback: ViewModifier {
    @ObservedObject var presenter: SafariCompatibilityPresenter
    func body(content: Content) -> some View {
        content.overlay {
            if presenter.isOpening {
                ProgressView(ToolText.text("safari_opening"))
                    .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .alert(ToolText.text("error"), isPresented: $presenter.failedToOpen) {
            Button(ToolText.text("done"), role: .cancel) {}
        } message: { Text(ToolText.text("safari_open_failed")) }
    }
}

@available(iOS 17.4, *)
final class WebPageShareActivityItem: NSObject, UIActivityItemSource, SFAddToHomeScreenActivityItem {
    let url: URL
    let title: String

    init(url: URL, title: String) {
        self.url = url
        self.title = title
    }

    func activityViewControllerPlaceholderItem(
        _ activityViewController: UIActivityViewController
    ) -> Any {
        url
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        url
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        subjectForActivityType activityType: UIActivity.ActivityType?
    ) -> String {
        title
    }
}

/// A preview must never participate in sizing the live page or its toolbar.
struct RestoringPageSnapshot: View {
    let image: UIImage
    var topInset: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let rect = TabPreviewLayout.pageRect(snapshot: image.size, viewport: geometry.size, topInset: topInset)
            Image(uiImage: image)
                .resizable()
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct MarketWorkPresentation: Identifiable {
    let id = UUID()
    let workID: String
}

/// Keep the live document mounted and independent. Only the foreground tab
/// presents a reader. Keep the still preview in place while it loads.
private struct RestoredTabPage: View {
    let record: TabPageRecord
    let session: TabPageSession
    let cover: UIImage?
    @Environment(\.scenePhase) private var scenePhase
    @State private var ready = false

    var body: some View {
        LocalHTMLPreview(url: TabPageStore.shared.root.appendingPathComponent(record.filename),
                         session: session, onReady: { ready = true }, onFailure: { _ in
            session.previewFailed(record)
        })
        .opacity(ready ? 1 : 0)
        .background {
            if !ready, let cover { RestoringPageSnapshot(image: cover) }
        }
        .accessibilityIdentifier("tabs.offline.reader")
        .task(id: scenePhase == .active && !ready) {
            // A missing WebKit response must not leave an invisible reader
            // covering the live page. Restart the wait after backgrounding.
            guard scenePhase == .active, !ready else { return }
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard !Task.isCancelled, !ready, scenePhase == .active else { return }
            session.previewFailed(record)
        }
        .overlay(alignment: .bottom) {
            if ready {
                Button { session.resumeOnline() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "doc.text")
                        Text(ToolText.text("tab_page_offline"))
                        Text(record.saved.formatted(date: .numeric, time: .shortened)).foregroundStyle(.secondary)
                        Image(systemName: "arrow.clockwise").fontWeight(.semibold)
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityHint(LanguageManager.shared.localizedString("browser_reload"))
                .accessibilityIdentifier("tabs.offline.reload")
                .padding(.bottom, 6)
            }
        }
    }
}
