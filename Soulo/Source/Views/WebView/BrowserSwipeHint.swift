import SwiftUI

struct AddressSwipeSettings: DynamicProperty {
    @AppStorage(AddressSwipeSlot.left.key) private var left = AddressSwipeSlot.left.defaultAction.rawValue
    @AppStorage(AddressSwipeSlot.up.key) private var up = AddressSwipeSlot.up.defaultAction.rawValue
    @AppStorage(AddressSwipeSlot.right.key) private var right = AddressSwipeSlot.right.defaultAction.rawValue

    subscript(_ slot: AddressSwipeSlot) -> BrowserSwipeAction {
        get {
            switch slot {
            case .left: slot.resolve(left)
            case .up: slot.resolve(up)
            case .right: slot.resolve(right)
            }
        }
        nonmutating set {
            switch slot {
            case .left: left = newValue.rawValue
            case .up: up = newValue.rawValue
            case .right: right = newValue.rawValue
            }
        }
    }

    var actions: [BrowserSwipeAction] { AddressSwipeSlot.allCases.map { self[$0] } }
}

/// Keep physical left/right consistent with the gesture, including in RTL.
struct AddressSwipeStrip<Content: View>: View {
    @Environment(\.layoutDirection) private var direction
    @ViewBuilder let content: (AddressSwipeSlot) -> Content
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(AddressSwipeSlot.allCases) { slot in
                content(slot)
                    .environment(\.layoutDirection, direction)
                    .frame(maxWidth: .infinity)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// A single touch origin shows why the user must lift first, then turn. The
/// animation is local to the guide and only runs while the hint is on screen.
struct AddressSwipeGuide: View {
    let active: AddressSwipeSlot?
    let tint: Color
    let unavailable: Set<AddressSwipeSlot>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var started = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { timeline in
            let elapsed = max(0, timeline.date.timeIntervalSince(started))
            let phase = CGFloat(elapsed.truncatingRemainder(dividingBy: 1.35) / 1.35)
            Canvas { context, size in
                let origin = CGPoint(x: size.width / 2, y: size.height - 8)
                for slot in AddressSwipeSlot.allCases where slot != active {
                    draw(slot, from: origin, size: size, phase: phase, in: &context)
                }
                if let active { draw(active, from: origin, size: size, phase: phase, in: &context) }
                let color = active == nil ? Color.secondary : tint
                let dot = CGRect(x: origin.x - 3.5, y: origin.y - 3.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: dot.insetBy(dx: -1.5, dy: -1.5)), with: .color(Color(uiColor: .systemBackground)))
                context.fill(Path(ellipseIn: dot.insetBy(dx: -4, dy: -4)), with: .color(color.opacity(0.15)))
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
        }
        .frame(height: verticalSizeClass == .compact ? 36 : 48)
        .accessibilityHidden(true)
    }

    private func draw(_ slot: AddressSwipeSlot, from origin: CGPoint, size: CGSize,
                      phase: CGFloat, in context: inout GraphicsContext) {
        let selected = active == slot
        let disabled = unavailable.contains(slot)
        let color = selected ? tint : Color.primary
        let moving = !reduceMotion && !disabled
        // Ease the heads outward as the light reaches them, then settle back.
        let pulse = moving ? pow(sin(.pi * min(1, phase / 0.9)), 2) : 0
        let side: CGFloat = slot == .up ? 0 : slot == .left ? -1 : 1
        let tip = CGPoint(x: origin.x + side * (size.width / 3 + 5 * pulse),
                          y: slot == .up ? 7 - 3 * pulse : size.height * 0.38)
        var path = Path()
        path.move(to: CGPoint(x: origin.x + side * 3, y: origin.y - 5))
        if slot == .up {
            path.addLine(to: tip)
        } else {
            path.addCurve(to: tip, control1: CGPoint(x: origin.x + side * 15, y: tip.y),
                          control2: CGPoint(x: origin.x + side * 30, y: tip.y))
        }
        let stroke = StrokeStyle(lineWidth: selected ? 2.6 : 2, lineCap: .round, lineJoin: .round)
        // Keep the guide readable directly over page content without covering the space between arrows.
        var outline = stroke
        outline.lineWidth += 2
        let contrast = Color(uiColor: .systemBackground).opacity(disabled ? 0.35 : 0.82)
        context.stroke(path, with: .color(contrast), style: outline)
        context.stroke(path, with: .color(color.opacity(disabled ? 0.12 : selected ? 0.68 : 0.36)), style: stroke)
        if moving {
            let head = min(1, phase * 2)
            let tail = max(0, min(1, phase * 2 - 0.46))
            if tail < head {
                context.stroke(path.trimmedPath(from: tail, to: head),
                               with: .color(color.opacity(selected ? 1 : 0.48)), style: stroke)
            }
        }

        let wing: CGFloat = selected ? 5.5 : 5
        var arrow = Path()
        arrow.move(to: CGPoint(x: tip.x - wing, y: tip.y + wing))
        arrow.addLine(to: tip)
        arrow.addLine(to: CGPoint(x: tip.x + wing, y: tip.y + wing))
        if side != 0 {
            let rotation = CGAffineTransform(translationX: tip.x, y: tip.y)
                .rotated(by: side * .pi / 2).translatedBy(x: -tip.x, y: -tip.y)
            arrow = arrow.applying(rotation)
        }
        context.stroke(arrow, with: .color(contrast), style: outline)
        context.stroke(arrow, with: .color(color.opacity(disabled ? 0.2 : selected ? 1 : 0.72)), style: stroke)
    }
}

/// Only this small view observes touch samples. The webpage stays interactive
/// around the hint, and no dimming layer or full-screen panel is presented.
struct BrowserSwipeHint: View {
    @ObservedObject var request: BrowserSwipeRequest
    var menu: [BrowserSwipeAction] = BrowserSwipePreferences.defaultMenu
    var isAvailable: (BrowserSwipeAction) -> Bool = { _ in true }
    var automaticallyExecute = true
    let onAction: (BrowserSwipeAction) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var hintSize: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            let maximumWidth = min(250, max(180, geometry.size.width - 72))
            let follow = reduceMotion ? 0 : min(12, request.motion.distance * 0.08)
            let isMenu = request.action == .menu
            let maximumHeight = max(100, geometry.size.height - 32)
            let halfHeight: CGFloat = hintSize.height > 0 ? min(maximumHeight, hintSize.height) / 2 : (isMenu ? min(geometry.size.height / 2 - 16, CGFloat(menu.count) * 31) : (dynamicTypeSize.isAccessibilitySize ? 100 : 44))
            let fingerY = request.motion.windowY.map { $0 - geometry.frame(in: .global).minY }
                ?? request.motion.verticalFraction * geometry.size.height
            let y = min(geometry.size.height - halfHeight - 12, max(halfHeight + 12, fingerY - halfHeight - 24))
            HStack(spacing: 0) {
                if request.direction == .left { Spacer(minLength: 0) }
                hintContent(maximumWidth: maximumWidth, maximumHeight: maximumHeight)
                    .environment(\.layoutDirection, layoutDirection)
                if request.direction == .right { Spacer(minLength: 0) }
            }
            .environment(\.layoutDirection, .leftToRight)
            .padding(.horizontal, 10 + follow)
            .frame(width: geometry.size.width)
            .onPreferenceChange(SwipeHintSizeKey.self) { if $0 != .zero && $0 != hintSize { hintSize = $0 } }
            .opacity(request.phase == .dragging ? 0.45 + Double(request.motion.progress) * 0.55 : 1)
            .scaleEffect(reduceMotion ? 1 : 0.92 + request.motion.progress * 0.08)
            .position(x: geometry.size.width / 2, y: y)
        }
        .onAppear(perform: executeIfReady)
        .onCompatibleChange(of: request.phase) { _, _ in executeIfReady() }
    }

    @ViewBuilder
    private func hintContent(maximumWidth: CGFloat, maximumHeight: CGFloat) -> some View {
        let content = rows(maximumWidth: maximumWidth)
            .fixedSize(horizontal: true, vertical: true)
            .background(GeometryReader { proxy in Color.clear.preference(key: SwipeHintSizeKey.self, value: proxy.size) })
        if request.action == .menu && hintSize.height > maximumHeight {
            ScrollView { content }.compatibleSizeBasedBounce()
                .frame(width: min(maximumWidth, hintSize.width), height: maximumHeight)
        } else { content }
    }

    private func rows(maximumWidth: CGFloat) -> some View {
        let physicalLeading = (request.direction == .right) == (layoutDirection == .leftToRight)
        return VStack(alignment: physicalLeading ? .leading : .trailing, spacing: 6) {
            ForEach(request.action == .menu ? menu : [request.action]) { action in
                Button { if request.phase == .ready { onAction(action) } } label: {
                    SwipeHintContentLayout(maximumWidth: maximumWidth) {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle().fill(Color.themePrimary.opacity(request.motion.progress >= 1 ? 1 : 0.1))
                            Circle().stroke(Color.themePrimary.opacity(0.16), lineWidth: 2)
                            Circle().trim(from: 0, to: request.motion.progress)
                                .stroke(Color.themePrimary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Image(systemName: action == .closeTab ? "xmark" : action.symbol)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(request.motion.progress >= 1 ? Color.white : Color.themePrimary)
                                .scaleEffect(request.phase == .executing && action == .closeTab ? 0.2 : 1)
                                .opacity(request.phase == .executing && action == .closeTab ? 0 : 1)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: request.phase)
                            if request.phase == .executing && action == .closeTab && !reduceMotion { SwipeCloseBurst() }
                        }
                        .frame(width: 32, height: 32)
                        .accessibilityHidden(true)
                        Text(action.title).font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    }
                    .modifier(SwipeHintGlass())
                    .opacity(isAvailable(action) ? 1 : 0.4)
                }
                .buttonStyle(.plain)
                .allowsHitTesting(request.phase == .ready && isAvailable(action))
                .accessibilityLabel(action.title)
                .accessibilityValue("\(Int((request.motion.progress * 100).rounded()))%")
                .accessibilityHint(request.execution.title)
                .accessibilityIdentifier("browser.gesture.action.\(action.rawValue)")
            }
        }.padding(4)
    }

    private func executeIfReady() {
        guard automaticallyExecute, request.phase == .ready, request.execution == .release,
              request.action != .menu else { return }
        onAction(request.action)
    }
}

private struct SwipeHintSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct SwipeHintContentLayout: Layout {
    let maximumWidth: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(.unspecified)
        return content.sizeThatFits(.init(width: min(maximumWidth, ideal.width), height: nil))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

private struct SwipeHintGlass: ViewModifier {
    func body(content: Content) -> some View {
        content.background { Capsule().fill(.ultraThinMaterial).opacity(0.82) }
            .overlay(Capsule().stroke(.primary.opacity(0.07), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }
}

private struct SwipeCloseBurst: View {
    @State private var progress: CGFloat = 0
    private let colors: [Color] = [.themePrimary, .purple, .cyan]
    var body: some View {
        ZStack {
            ForEach(0..<14) { index in
                let angle = Double(index) * .pi * 2 / 14
                let radius = (26 + CGFloat(index % 3) * 7) * progress
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(colors[index % colors.count])
                    .frame(width: index.isMultiple(of: 3) ? 4 : 3, height: index.isMultiple(of: 2) ? 7 : 4)
                    .rotationEffect(.degrees(Double(index * 37) + Double(progress) * 90))
                    .offset(x: CGFloat(cos(angle)) * radius, y: CGFloat(sin(angle)) * radius + 10 * progress * progress)
                    .scaleEffect(1 - progress * 0.4).opacity(Double(1 - progress))
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 0.28)) { progress = 1 } }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
