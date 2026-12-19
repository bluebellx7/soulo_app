import UIKit

/// Keep the native pull gesture and refresh lifecycle, with a quiet monochrome ring.
/// Core Animation runs the rotation without a display link or per-frame Swift work.
final class BrowserRefreshControl: UIRefreshControl {
    // Measured after scroll-view rubber banding, relative to the resting page top.
    private static let triggerDistance: CGFloat = 44
    private var startedAtTop = false
    private var refreshTimeout: Task<Void, Never>?
    private let indicator = UIView(frame: CGRect(x: 0, y: 0, width: 26, height: 26))
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private var pullProgress: CGFloat = 0
    private var isApplicationActive = true
    private weak var browserScrollView: UIScrollView?
    private var topClearance: CGFloat = 0

    override init() {
        super.init()
        tintColor = .clear
        clipsToBounds = false
        // WebKit may reorder its page surface above the control on short pulls.
        layer.zPosition = 1
        indicator.isUserInteractionEnabled = false
        indicator.alpha = 0
        indicator.accessibilityIdentifier = "browser.refresh-indicator"
        indicator.isAccessibilityElement = true
        indicator.accessibilityLabel = LanguageManager.shared.localizedString("loading")
        addSubview(indicator)

        let circle = UIBezierPath(arcCenter: CGPoint(x: 13, y: 13), radius: 10.5,
                                  startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        track.path = circle
        track.frame = indicator.bounds
        track.fillColor = UIColor.clear.cgColor
        track.lineWidth = 2
        indicator.layer.addSublayer(track)

        arc.path = circle
        arc.frame = indicator.bounds
        arc.fillColor = UIColor.clear.cgColor
        arc.lineWidth = 2
        arc.lineCap = .round
        indicator.layer.addSublayer(arc)
        updateColors()
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (control: BrowserRefreshControl, _: UITraitCollection) in
                control.updateColors()
            }
        }

        addTarget(self, action: #selector(refreshStarted), for: .valueChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(becameInactive),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive),
            name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #unavailable(iOS 17.0) { updateColors() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        positionIndicator()
        bringSubviewToFront(indicator)
        updateIndicator()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelPull() }
        positionIndicator()
        updateIndicator()
    }

    override func beginRefreshing() {
        cancelPull()
        super.beginRefreshing()
        updateIndicator()
    }

    override func endRefreshing() {
        refreshTimeout?.cancel()
        refreshTimeout = nil
        cancelPull()
        if isRefreshing { super.endRefreshing() }
        pullProgress = 0
        updateIndicator()
    }

    // A retained tab can reuse this control for another pull before the old deadline.
    func scheduleTimeout(after delay: Duration = .seconds(15),
                         isCurrent: @escaping @MainActor (BrowserRefreshControl) -> Bool) {
        refreshTimeout?.cancel()
        refreshTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, self.isRefreshing, isCurrent(self) else { return }
            self.endRefreshing()
        }
    }

    func updateTopClearance(_ clearance: CGFloat, in scrollView: UIScrollView) {
        guard browserScrollView !== scrollView || topClearance != clearance else { return }
        browserScrollView = scrollView
        topClearance = clearance
        positionIndicator()
    }

    func beginPull(in scrollView: UIScrollView) {
        // A fast return from the middle of a page can bounce past the top.
        startedAtTop = !isRefreshing && !scrollView.isZooming && !scrollView.isZoomBouncing
            && abs(scrollView.contentOffset.y + scrollView.adjustedContentInset.top) <= 1
    }

    func cancelPull() {
        startedAtTop = false
    }

    func endPull(in scrollView: UIScrollView, translation: CGPoint) {
        guard startedAtTop else { return }
        cancelPull()
        let pan = scrollView.panGestureRecognizer
        guard !isRefreshing, isEnabled, !scrollView.isZooming, !scrollView.isZoomBouncing,
              pan.state != .cancelled, pan.state != .failed,
              -scrollView.contentOffset.y - scrollView.adjustedContentInset.top >= Self.triggerDistance else { return }
        guard translation.y > abs(translation.x) else { return }

        // A longer pull may already have started UIKit's native refresh.
        beginRefreshing()
        sendActions(for: .valueChanged)
    }

    func updatePull(distance: CGFloat) {
        if isRefreshing || distance > 0 { positionIndicator() }
        guard !isRefreshing else { return }
        let progress = min(1, max(0, distance / Self.triggerDistance))
        guard progress != pullProgress else { return }
        pullProgress = progress
        updateIndicator()
    }

    private func positionIndicator() {
        var centerY = bounds.midY
        if topClearance > 0, let scrollView = browserScrollView, window != nil {
            let minimumY = scrollView.bounds.minY + topClearance + 8 + indicator.bounds.midY
            centerY = max(centerY, convert(CGPoint(x: scrollView.bounds.midX, y: minimumY), from: scrollView).y)
        }
        indicator.center = CGPoint(x: bounds.midX, y: centerY)
    }

    @objc private func refreshStarted() {
        cancelPull()
        updateIndicator()
    }
    @objc private func motionChanged() { updateIndicator() }
    @objc private func becameInactive() {
        cancelPull()
        isApplicationActive = false
        updateIndicator()
    }
    @objc private func becameActive() {
        isApplicationActive = true
        updateIndicator()
    }

    private func updateColors() {
        track.strokeColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.08).cgColor
        arc.strokeColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection).cgColor
    }

    private func updateIndicator() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.strokeEnd = isRefreshing ? 0.78 : max(0.025, pullProgress * 0.95)
        indicator.alpha = isRefreshing ? 1 : min(1, pullProgress * 3)
        let scale = isRefreshing || UIAccessibility.isReduceMotionEnabled ? 1 : 0.7 + pullProgress * 0.3
        indicator.transform = CGAffineTransform(scaleX: scale, y: scale)
        CATransaction.commit()

        if isRefreshing && window != nil && isApplicationActive && !UIAccessibility.isReduceMotionEnabled {
            if arc.animation(forKey: "orbit") == nil {
                let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
                rotation.fromValue = 0
                rotation.toValue = CGFloat.pi * 2
                rotation.duration = 1.1
                rotation.repeatCount = .infinity
                arc.add(rotation, forKey: "orbit")
            }
        } else {
            arc.removeAnimation(forKey: "orbit")
        }
    }
}
