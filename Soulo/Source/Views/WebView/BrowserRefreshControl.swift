import UIKit

enum BrowserPullAction: String, CaseIterable, Identifiable {
    case reload, forceReload, search, tabs, newTab, home, none
    static let preferenceKey = "browser.pagePull.action"
    var id: String { rawValue }
    var isRefresh: Bool { self == .reload || self == .forceReload }

    @MainActor var title: String {
        switch self {
        case .reload: ToolText.text("browser_pull_refresh")
        case .forceReload: ToolText.text("browser_pull_force_refresh")
        case .search: LanguageManager.shared.localizedString("search")
        case .tabs: BrowserSwipeAction.tabs.title
        case .newTab: BrowserSwipeAction.newTab.title
        case .home: BrowserSwipeAction.home.title
        case .none: BrowserSwipeAction.none.title
        }
    }

    var symbol: String {
        switch self {
        case .reload: "arrow.clockwise"
        case .forceReload: "arrow.triangle.2.circlepath"
        case .search: "magnifyingglass"
        case .tabs: "square.on.square"
        case .newTab: "plus.square"
        case .home: "house"
        case .none: "minus.circle"
        }
    }
}

/// Keep the native pull gesture and refresh lifecycle, with a quiet monochrome ring.
/// Core Animation runs the rotation without a display link or per-frame Swift work.
final class BrowserRefreshControl: UIRefreshControl {
    // Measured after scroll-view rubber banding, relative to the resting page top.
    private static let triggerDistance: CGFloat = 76
    private static let minimumDrag: CGFloat = 140
    private enum Phase { case idle, tracking, cancelled, ready, issued }
    private var phase = Phase.idle
    private var restingTop: CGFloat = 0
    private let actionIcon = UIImageView(frame: CGRect(x: 7, y: 7, width: 12, height: 12))
    var action = BrowserPullAction.reload {
        didSet {
            guard action != oldValue else { return }
            endRefreshing()
            actionIcon.image = action.isRefresh ? nil : UIImage(systemName: action.symbol)
            indicator.accessibilityLabel = action.title
        }
    }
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
        actionIcon.contentMode = .scaleAspectFit
        actionIcon.tintColor = .secondaryLabel
        indicator.addSubview(actionIcon)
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
        // Explicit refreshes (including accessibility) can also occur without a drag.
        if phase == .idle, !isRefreshing { phase = .ready }
        super.beginRefreshing()
        updateIndicator()
    }

    override func endRefreshing() {
        refreshTimeout?.cancel()
        refreshTimeout = nil
        phase = .idle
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
        guard !isRefreshing else { return }
        restingTop = -scrollView.adjustedContentInset.top
        let atTop = abs(scrollView.contentOffset.y - restingTop) <= 1
        phase = atTop && isApplicationActive && !scrollView.isZooming && !scrollView.isZoomBouncing
            && scrollView.panGestureRecognizer.numberOfTouches <= 1 ? .tracking : .cancelled
    }

    func cancelPull() {
        guard phase == .tracking else { return }
        if isRefreshing { endRefreshing() }
        phase = .cancelled
        guard pullProgress > 0 else { return }
        pullProgress = 0
        updateIndicator()
    }

    // UIKit may start refreshing before release or send valueChanged twice.
    // Only the release we accepted (or an explicit beginRefreshing) may act.
    func takeAction() -> BrowserPullAction? {
        guard isRefreshing else { return nil }
        guard phase == .ready, isApplicationActive, isEnabled, action != .none else {
            if phase != .tracking && phase != .issued { endRefreshing() }
            return nil
        }
        phase = .issued
        return action
    }

    func endPull(in scrollView: UIScrollView, translation: CGPoint) {
        guard phase == .tracking || phase == .cancelled else { return }
        let pan = scrollView.panGestureRecognizer
        guard phase == .tracking, isApplicationActive, isEnabled, action != .none,
              !scrollView.isZooming, !scrollView.isZoomBouncing,
              pan.state != .cancelled, pan.state != .failed,
              translation.y >= Self.minimumDrag, translation.y > 1.4 * abs(translation.x),
              restingTop - scrollView.contentOffset.y >= Self.triggerDistance else {
            if isRefreshing || pullProgress > 0 {
                endRefreshing()
            } else {
                phase = .idle
            }
            return
        }
        phase = .ready
        if !isRefreshing { beginRefreshing() }
        sendActions(for: .valueChanged)
    }

    func updatePull(distance: CGFloat) {
        if isRefreshing || distance > 0 { positionIndicator() }
        guard phase == .tracking, !isRefreshing else { return }
        // A drag that first scrolled into the document cannot turn into a pull.
        if distance < -8 || (browserScrollView?.panGestureRecognizer.numberOfTouches ?? 0) > 1 {
            cancelPull()
            return
        }
        let progress = min(1, max(0, (distance - 8) / (Self.triggerDistance - 8)))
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

    @objc private func refreshStarted() { updateIndicator() }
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
        arc.strokeEnd = isRefreshing ? 0.78 : max(0.025, pullProgress)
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
