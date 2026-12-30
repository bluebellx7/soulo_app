import UIKit

/// The input system moves this row together with the keyboard, including
/// interactive dismissal. Each field owns its own accessory and selection.
final class SearchKeyboardBar: UIInputView {
    private weak var field: UITextField?
    private let glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let row = UIStackView()
    private let scrubber = SearchCaretControl()
    private var keys: [UIButton] = []

    private func installKeySurface(on key: UIView) {
        let surface = UIView()
        surface.isUserInteractionEnabled = false
        surface.layer.cornerRadius = 10
        surface.layer.cornerCurve = .continuous
        surface.backgroundColor = UIColor { traits in
            .white.withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.11 : 0.72)
        }
        surface.translatesAutoresizingMaskIntoConstraints = false
        key.insertSubview(surface, at: 0)
        let width = surface.widthAnchor.constraint(equalTo: key.widthAnchor, constant: -4)
        width.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            surface.centerXAnchor.constraint(equalTo: key.centerXAnchor), width,
            surface.topAnchor.constraint(equalTo: key.topAnchor, constant: 6),
            surface.bottomAnchor.constraint(equalTo: key.bottomAnchor, constant: -6)
        ])
    }

    private let pasteKey = UIButton(type: .system)
    private let dismissKey = UIButton(type: .system)
    var onFrameSettled: ((CGRect) -> Void)?
    private var frameReadPending = false
    private var finalFrameRead: Task<Void, Never>?

    init(field: UITextField) {
        self.field = field
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 44), inputViewStyle: .keyboard)
        autoresizingMask = .flexibleWidth
        glass.clipsToBounds = true
        glass.layer.cornerRadius = 16
        glass.layer.cornerCurve = .continuous
        glass.isUserInteractionEnabled = false
        addSubview(glass)
        row.axis = .horizontal
        row.semanticContentAttribute = .forceLeftToRight
        row.distribution = .fill
        addSubview(row)
        scrubber.field = field
        scrubber.isExclusiveTouch = true
        scrubber.onTracking = { [weak self] active in
            guard let self else { return }
            for key in self.row.arrangedSubviews where key !== self.scrubber {
                key.isUserInteractionEnabled = !active
                key.alpha = active ? 0 : 1
            }
        }
        for token in ["https", "www", "com", ":", "/", "."] {
            if token == ":" { row.addArrangedSubview(scrubber) }
            let key = UIButton(type: .system)
            key.isExclusiveTouch = true
            key.setTitle(token, for: .normal)
            key.setTitleColor(.label, for: .normal)
            key.titleLabel?.font = .systemFont(ofSize: token.count == 1 ? 18 : 15, weight: .medium)
            key.accessibilityIdentifier = "search.quick." + token
            installKeySurface(on: key)
            key.addAction(UIAction { [weak self] _ in self?.insert(token) }, for: .touchUpInside)
            row.addArrangedSubview(key)
            keys.append(key)
        }
        dismissKey.isExclusiveTouch = true
        dismissKey.setImage(UIImage(systemName: "keyboard.chevron.compact.down") ?? UIImage(systemName: "chevron.down"), for: .normal)
        dismissKey.tintColor = .label
        dismissKey.accessibilityLabel = FeatureText.text("Hide keyboard")
        dismissKey.accessibilityIdentifier = "search.quick.dismiss"
        dismissKey.addAction(UIAction { [weak field] _ in
            guard let field, field.isFirstResponder else { return }
            field.resignFirstResponder()
        }, for: .touchUpInside)
        let punctuationRatio: CGFloat = 0.52
        pasteKey.setImage(UIImage(systemName: "clipboard") ?? UIImage(systemName: "doc.on.clipboard"), for: .normal)
        pasteKey.setPreferredSymbolConfiguration(.init(pointSize: 15, weight: .medium), forImageIn: .normal)
        pasteKey.tintColor = .label
        pasteKey.isExclusiveTouch = true
        pasteKey.accessibilityIdentifier = "search.quick.paste"
        pasteKey.accessibilityLabel = AppLocalization.string("paste_from_clipboard")
        installKeySurface(on: pasteKey)
        pasteKey.addAction(UIAction { [weak self] _ in
            guard let field = self?.field, field.isFirstResponder, field.markedTextRange == nil else { return }
            field.paste(nil)
        }, for: .touchUpInside)
        row.addArrangedSubview(pasteKey)
        let pasteWidth = pasteKey.widthAnchor.constraint(equalTo: scrubber.widthAnchor, multiplier: punctuationRatio)
        // UIStackView sets a required zero width when there is nothing to paste.
        pasteWidth.priority = UILayoutPriority(999)
        pasteWidth.isActive = true
        row.addArrangedSubview(dismissKey)
        for (key, ratio) in zip(keys + [dismissKey], [0.84, 0.72, 0.72, punctuationRatio, punctuationRatio, punctuationRatio, 0.72] as [CGFloat]) {
            key.widthAnchor.constraint(equalTo: scrubber.widthAnchor, multiplier: ratio).isActive = true
        }
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        finalFrameRead?.cancel()
        let notifications = NotificationCenter.default
        for name in [UIPasteboard.changedNotification, UIApplication.didBecomeActiveNotification] {
            notifications.removeObserver(self, name: name, object: nil)
            if window != nil {
                notifications.addObserver(self, selector: #selector(updatePasteKey), name: name, object: nil)
            }
        }
        updatePasteKey()
        for name in [UIResponder.keyboardDidShowNotification, UIResponder.keyboardDidChangeFrameNotification] {
            notifications.removeObserver(self, name: name, object: nil)
            if window != nil {
                notifications.addObserver(self, selector: #selector(keyboardSettled(_:)), name: name, object: nil)
            }
        }
    }

    static func hasPasteableContent(_ board: UIPasteboard) -> Bool {
        board.numberOfItems > 0 && (board.hasStrings || board.hasURLs)
    }

    // Only query types. UIKit handles the actual paste, including the user's
    // selection, through the field's native paste configuration.
    @objc private func updatePasteKey() {
        refreshPasteAvailability(from: .general)
    }

    func refreshPasteAvailability(from board: UIPasteboard) {
        let show = window != nil && Self.hasPasteableContent(board)
        if pasteKey.isHidden == show { pasteKey.isHidden = !show }
        refreshPasteTarget()
    }

    private func refreshPasteTarget() {
        pasteKey.isEnabled = !pasteKey.isHidden && field != nil && field?.markedTextRange == nil
    }

    @objc private func keyboardSettled(_ note: Notification) {
        updatePasteKey()
        guard onFrameSettled != nil else { return }
        scheduleFrameRead()
        // A third-party keyboard can change its candidate row after UIKit
        // has already posted the final frame, without laying out the bar.
        finalFrameRead?.cancel()
        finalFrameRead = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.scheduleFrameRead()
        }
    }

    // Input-method changes can leave the notification's predicted frame above
    // the actual row. Measure the mounted accessory in its own field's window.
    private func scheduleFrameRead() {
        guard onFrameSettled != nil, !frameReadPending, window != nil else { return }
        frameReadPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.frameReadPending = false
            guard let field = self.field, field.isFirstResponder, let host = field.window,
                  let source = self.window, !self.isHidden, !self.bounds.isEmpty else { return }
            let rect = source.convert(self.convert(self.bounds, to: source), to: host)
            self.onFrameSettled?(rect)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scheduleFrameRead()
        let available = bounds.inset(by: safeAreaInsets)
        let width = min(620, max(0, available.width - 24))
        row.frame = CGRect(x: available.midX - width / 2, y: 0, width: width, height: 44)
        glass.frame = row.frame.insetBy(dx: -4, dy: 2)
    }

    func refresh() {
        refreshPasteTarget()
        let ready = field?.markedTextRange == nil
        // Dismissal stays available even while a candidate is marked.
        for key in keys where key.isEnabled != ready { key.isEnabled = ready }
        let enabled = ready && field?.hasText == true
        if scrubber.isEnabled != enabled { scrubber.isEnabled = enabled }
    }

    private func insert(_ token: String) {
        guard let field, field.isFirstResponder, field.markedTextRange == nil else { return }
        // insertText replaces a selection, feeds the normal editing delegates
        // and preserves UIKit's caret, scrolling and undo behaviour.
        field.insertText(token)
    }
}

/// UIKit offsets count UTF-16 units. Index by whole characters for the
/// duration of a drag so a step never lands inside a composed character.
struct SearchCaretMap {
    let stops: [Int]
    var count: Int { stops.count - 1 }

    init(_ text: String) {
        var offsets = [0]
        var offset = 0
        for character in text {
            offset += character.utf16.count
            offsets.append(offset)
        }
        stops = offsets
    }

    func index(at offset: Int) -> Int {
        stops.firstIndex(where: { $0 >= offset }) ?? count
    }

    func target(from origin: Int, translation: CGFloat, travel: CGFloat) -> Int {
        let remaining = translation < 0 ? origin : count - origin
        let fraction = min(1, abs(translation) / max(1, travel))
        // Short movements remain precise on long URLs. Either edge still
        // reaches the corresponding end in one continuous gesture.
        let linear = min(CGFloat(remaining), travel / 8)
        let steps = linear * fraction + (CGFloat(remaining) - linear) * fraction * fraction
        return origin + (translation < 0 ? -1 : 1) * Int(steps.rounded())
    }
}

private final class SearchCaretControl: UIControl {
    weak var field: UITextField?
    var onTracking: ((Bool) -> Void)?
    private let track = UIView()
    private let thumb = UIView()
    private let left = UIImageView(image: UIImage(systemName: "chevron.left"))
    private let right = UIImageView(image: UIImage(systemName: "chevron.right"))
    private var drag: (map: SearchCaretMap, start: Int, end: Int, point: CGFloat)?
    private var expanded = false
    private var displacement: CGFloat = 0
    private var reach: CGFloat {
        guard let row = superview else { return max(1, bounds.midX - 16) }
        return max(1, min(frame.midX - row.bounds.minX, row.bounds.maxX - frame.midX) - 16)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "search.quick.cursor"
        isAccessibilityElement = true
        accessibilityLabel = FeatureText.text("Move cursor")
        accessibilityTraits = .adjustable
        for arrow in [left, right] {
            arrow.preferredSymbolConfiguration = .init(pointSize: 10, weight: .semibold)
            arrow.contentMode = .center
            arrow.tintColor = .secondaryLabel
        }
        track.backgroundColor = .tertiaryLabel
        track.layer.cornerRadius = 1.5
        thumb.layer.cornerCurve = .continuous
        thumb.layer.cornerRadius = 3
        thumb.backgroundColor = .label
        for view in [track, thumb, left, right] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { nil }

    override var isEnabled: Bool {
        didSet { alpha = isEnabled ? 1 : 0.45 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let x = bounds.midX, y = bounds.midY
        let half = expanded ? reach : max(10, x - 17)
        track.frame = CGRect(x: x - half, y: y - 1.5, width: 2 * half, height: 3)
        let size: CGFloat = expanded ? 16 : 6
        thumb.frame = CGRect(x: x + displacement - 6, y: y - size / 2, width: 12, height: size)
        left.frame = CGRect(x: 1, y: y - 10, width: 14, height: 20)
        right.frame = CGRect(x: bounds.width - 15, y: y - 10, width: 14, height: 20)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard let field, field.isFirstResponder, field.markedTextRange == nil,
              let selection = field.selectedTextRange else { return false }
        let map = SearchCaretMap(field.text ?? "")
        let start = map.index(at: field.offset(from: field.beginningOfDocument, to: selection.start))
        let end = map.index(at: field.offset(from: field.beginningOfDocument, to: selection.end))
        drag = (map, start, end, touch.location(in: self).x)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard let drag else { return false }
        let delta = touch.location(in: self).x - drag.point
        guard expanded || abs(delta) >= 3 else { return true }
        if !expanded { setExpanded(true) }
        let travel = max(1, reach + (delta < 0 ? 1 : -1) * (drag.point - bounds.midX))
        displacement = max(-reach, min(reach, delta / travel * reach))
        setNeedsLayout()
        let origin = drag.start + (drag.end - drag.start) / 2
        let index = drag.map.target(from: origin, translation: delta, travel: travel)
        move(to: drag.map.stops[index])
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if touch != nil, !expanded, let drag { step(drag.point < bounds.midX ? -1 : 1) }
        reset()
    }

    override func cancelTracking(with event: UIEvent?) { reset() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { reset() }
    }

    private func reset() {
        drag = nil
        displacement = 0
        if expanded { setExpanded(false) }
    }

    private func setExpanded(_ active: Bool) {
        expanded = active
        setNeedsLayout()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.14,
                       delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.onTracking?(active)
            self.left.alpha = active ? 0 : 1
            self.right.alpha = active ? 0 : 1
            self.thumb.backgroundColor = active ? .systemBlue : .label
            self.layoutIfNeeded()
        }
    }

    override func accessibilityIncrement() { step(1) }
    override func accessibilityDecrement() { step(-1) }

    private func step(_ amount: Int) {
        guard let field, let selection = field.selectedTextRange else { return }
        let map = SearchCaretMap(field.text ?? "")
        let edge = amount < 0 ? selection.start : selection.end
        let index = map.index(at: field.offset(from: field.beginningOfDocument, to: edge))
        let next = selection.isEmpty ? index + amount : index
        move(to: map.stops[min(map.count, max(0, next))])
    }

    private func move(to offset: Int) {
        guard let field, field.isFirstResponder, field.markedTextRange == nil,
              let position = field.position(from: field.beginningOfDocument, offset: offset) else { return }
        if let selection = field.selectedTextRange, selection.isEmpty,
           field.compare(selection.start, to: position) == .orderedSame { return }
        field.selectedTextRange = field.textRange(from: position, to: position)
    }
}
