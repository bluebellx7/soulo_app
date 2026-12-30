import SwiftUI

enum AppControlMetrics {
    static let iconDiameter: CGFloat = 34
    static let iconSize: CGFloat = 13
    static let minimumHitSize: CGFloat = 44
    static let actionHeight: CGFloat = 44
}

/// A full-width, thumb-free track with native slider semantics for VoiceOver.
struct AppSlider<Label: View>: View {
    @Binding private var value: Double
    private let bounds: ClosedRange<Double>
    private let step: Double?
    private let label: Label
    private let onEditingChanged: (Bool) -> Void
    @Environment(\.layoutDirection) private var direction
    @Environment(\.isEnabled) private var isEnabled

    init(value: Binding<Double>, in bounds: ClosedRange<Double> = 0...1, step: Double? = nil,
         @ViewBuilder label: () -> Label = { EmptyView() },
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        _value = value
        self.bounds = bounds
        self.step = step
        self.label = label()
        self.onEditingChanged = onEditingChanged
    }

    @ViewBuilder private var control: some View {
        if let step {
            Slider(value: $value, in: bounds, step: step, label: { label }, onEditingChanged: onEditingChanged)
        } else {
            Slider(value: $value, in: bounds, label: { label }, onEditingChanged: onEditingChanged)
        }
    }

    var body: some View {
        let span = bounds.upperBound - bounds.lowerBound
        let fraction = span > 0 ? min(1, max(0, (value - bounds.lowerBound) / span)) : 0
        // Keep the real control in the hierarchy so assistive clients can
        // query its track bounds, minimum, maximum and adjustable value.
        Group {
            if #available(iOS 26.0, *) {
                control.sliderThumbVisibility(.hidden)
            } else {
                control.mask(Color.clear).overlay {
                    GeometryReader { proxy in
                        Capsule().fill(Color(uiColor: .systemFill))
                            .overlay(alignment: .leading) {
                                Capsule().fill(.tint).frame(width: proxy.size.width * fraction)
                            }
                    }
                    .frame(height: 7)
                    .opacity(isEnabled ? 1 : 0.4)
                    .accessibilityHidden(true)
                }
            }
        }
        .frame(minHeight: AppControlMetrics.minimumHitSize)
        .overlay {
            SliderInput { position in
                var offset = (direction == .rightToLeft ? 1 - position : position) * span
                if let step { offset = (offset / step).rounded() * step }
                let next = min(bounds.upperBound, max(bounds.lowerBound, bounds.lowerBound + offset))
                if next != value { value = next }
            } editing: { onEditingChanged($0) }
            .allowsHitTesting(isEnabled)
            .accessibilityHidden(true)
        }
    }
}

/// A vertical pan must reach the enclosing list even if it starts on the track.
private struct SliderInput: UIViewRepresentable {
    let update: (Double) -> Void
    let editing: (Bool) -> Void

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        view.input = self
    }

    final class Surface: UIView {
        var input: SliderInput?

        override init(frame: CGRect) {
            super.init(frame: frame)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(track(_:)))
            pan.maximumNumberOfTouches = 1
            addGestureRecognizer(pan)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(track(_:))))
        }

        required init?(coder: NSCoder) { nil }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard gesture.view === self, let pan = gesture as? UIPanGestureRecognizer else {
                return super.gestureRecognizerShouldBegin(gesture)
            }
            let translation = pan.translation(in: self)
            return abs(translation.x) > abs(translation.y)
        }

        @objc private func track(_ gesture: UIGestureRecognizer) {
            guard let input, bounds.width > 0 else { return }
            if gesture.state == .began || gesture is UITapGestureRecognizer { input.editing(true) }
            if gesture.state != .cancelled {
                let x = min(1, max(0, gesture.location(in: self).x / bounds.width))
                input.update(x)
            }
            if gesture.state == .ended || gesture.state == .cancelled { input.editing(false) }
        }
    }
}

extension View {
    func statusNotice(_ message: Binding<String?>, identifier: String = "status.notice",
                      onDismiss: (() -> Void)? = nil) -> some View {
        modifier(AppStatusNotice(message: message, identifier: identifier, onDismiss: onDismiss))
    }
}

private struct AppStatusNotice: ViewModifier {
    @Binding var message: String?
    let identifier: String
    let onDismiss: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let message {
                    Label {
                        Text(message)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(identifier)
                        .allowsHitTesting(false)
                        .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: message)
            .task(id: message) {
                guard let message else { return }
                AppAccessibility.announce(message)
                let seconds = min(7, max(3, Double(message.count) / 20))
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard !Task.isCancelled, self.message == message else { return }
                self.message = nil
                onDismiss?()
            }
    }
}

/// One restrained press response for home controls, with no layout changes.
struct HomePressFeedback: ViewModifier {
    let isPressed: Bool
    var scale: CGFloat = 0.96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressed && !reduceMotion ? scale : 1)
            .animation(reduceMotion ? nil : (isPressed
                ? .easeOut(duration: 0.065)
                : .spring(response: 0.22, dampingFraction: 0.8)), value: isPressed)
    }
}

struct HomePressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    var enabled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(HomePressFeedback(isPressed: enabled && configuration.isPressed, scale: scale))
    }
}

/// Standard actions share shape, typography, state feedback and the inherited tint.
struct CompactActionButtonStyle: ButtonStyle {
    var prominent = false
    var fillsHeight = false
    var horizontalPadding: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var labelSize: CGFloat = 15
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        configuration.label
            .font(.system(size: labelSize, weight: .semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .frame(minHeight: AppControlMetrics.actionHeight)
            .frame(maxHeight: fillsHeight ? .infinity : nil)
            .foregroundStyle(prominent ? Color.white : destructive ? Color.red : Color.primary)
            .background {
                Capsule().fill(prominent
                    ? (destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint))
                    : AnyShapeStyle(Color(uiColor: .tertiarySystemFill)))
            }
            .overlay { if !prominent { Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) } }
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1) : 0.4)
            .modifier(HomePressFeedback(isPressed: isEnabled && configuration.isPressed))
            .contentShape(Capsule())
    }
}

extension View {
    func pageActionFooter() -> some View {
        padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial)
            .overlay(alignment: .top) { Divider().opacity(0.65) }
    }
}

/// For standalone icon actions in content rows; navigation bars supply their own background.
struct CompactIconLabel: View {
    let systemImage: String
    var emphasized = false
    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: AppControlMetrics.iconSize, weight: .semibold))
            .foregroundStyle(emphasized ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .frame(width: AppControlMetrics.iconDiameter, height: AppControlMetrics.iconDiameter)
            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
            .contentShape(Rectangle())
    }
}

/// Equal columns when possible, with more room for longer labels before stacking.
struct AdaptiveActionRow: Layout {
    var spacing: CGFloat = 12

    private func measurement(width: CGFloat?, subviews: Subviews) -> (width: CGFloat, stacked: Bool, sizes: [CGSize]) {
        let idealWidths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let idealWidth = idealWidths.reduce(0, +)
        let totalSpacing = spacing * CGFloat(max(0, subviews.count - 1))
        let available = max(0, width ?? idealWidth + totalSpacing)
        let count = CGFloat(max(1, subviews.count))
        let columnsWidth = max(0, available - totalSpacing)
        let equalColumn = columnsWidth / count
        let usesEqualColumns = (idealWidths.max() ?? 0) <= equalColumn + 0.5
        let stacked = idealWidth > columnsWidth + 0.5
        let extra = max(0, (columnsWidth - idealWidth) / count)
        let sizes = zip(subviews, idealWidths).map { view, ideal in
            let column: CGFloat
            if stacked { column = available }
            else if usesEqualColumns { column = equalColumn }
            else { column = ideal + extra }
            return view.sizeThatFits(ProposedViewSize(width: column, height: nil))
        }
        return (available, stacked, sizes)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let m = measurement(width: proposal.width, subviews: subviews)
        let height = m.stacked
            ? m.sizes.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, subviews.count - 1))
            : m.sizes.map(\.height).max() ?? 0
        return CGSize(width: m.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let m = measurement(width: bounds.width, subviews: subviews)
        var origin = bounds.origin
        for (index, view) in subviews.enumerated() {
            let size = CGSize(width: m.sizes[index].width, height: m.stacked ? m.sizes[index].height : bounds.height)
            // SwiftUI mirrors these positions in right-to-left layouts.
            // https://developer.apple.com/documentation/swiftui/layoutsubviews/layoutdirection
            view.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(size))
            if m.stacked { origin.y += size.height + spacing } else { origin.x += size.width + spacing }
        }
    }
}

enum CaptureActionLayout {
    static func verticalPadding(bottomSafeArea: CGFloat) -> CGFloat { max(12, bottomSafeArea) }
}

/// Keep compact actions in four columns when their labels fit; use two otherwise.
/// Rows share a height so wrapping does not produce uneven button backgrounds.
struct AdaptiveIconActionGrid: Layout {
    var spacing: CGFloat = 8

    private func measurement(width: CGFloat?, subviews: Subviews) -> (CGFloat, Int, CGFloat, [CGFloat]) {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        let available = max(0, width ?? ideal.map(\.width).reduce(0, +) + spacing * 3)
        let columns = (ideal.map(\.width).max() ?? 0) * 4 + spacing * 3 <= available + 0.5 ? 4 : 2
        let cellWidth = max(0, (available - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        var heights = [CGFloat](repeating: 0, count: (subviews.count + columns - 1) / columns)
        for (index, view) in subviews.enumerated() {
            heights[index / columns] = max(heights[index / columns], view.sizeThatFits(.init(width: cellWidth, height: nil)).height)
        }
        return (available, columns, cellWidth, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (width, _, _, heights) = measurement(width: proposal.width, subviews: subviews)
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (_, columns, width, heights) = measurement(width: bounds.width, subviews: subviews)
        for (index, view) in subviews.enumerated() {
            let row = index / columns
            let column = index % columns
            let y = heights.prefix(row).reduce(0, +) + spacing * CGFloat(row)
            view.place(at: CGPoint(x: bounds.minX + CGFloat(column) * (width + spacing), y: bounds.minY + y),
                       anchor: .topLeading, proposal: .init(width: width, height: heights[row]))
        }
    }
}
