import SwiftUI
import AVFoundation

/// Report just this browser's source up the view tree, scoped to its window.
struct WebPiPSourceKey: PreferenceKey {
    static var defaultValue: ObjectIdentifier? { nil }
    static func reduce(value: inout ObjectIdentifier?, nextValue: () -> ObjectIdentifier?) {
        if let source = nextValue() { value = source }
    }
}

struct WebPiPRegion {
    private enum Action { case move, resize(CGPoint), draw }
    private let original: CGRect
    private let start: CGPoint
    private let action: Action

    static func initial(in bounds: CGRect) -> CGRect {
        let width = min(bounds.width * 0.84, bounds.height * 1.1, 720)
        let height = width * 9 / 16
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    static func corners(_ rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
    }

    init(rect: CGRect, start: CGPoint) {
        self.original = rect
        self.start = start
        let corners = Self.corners(rect)
        if let index = corners.firstIndex(where: { abs($0.x - start.x) < 23 && abs($0.y - start.y) < 23 }) {
            action = .resize(corners[3 - index])
        } else {
            action = rect.contains(start) ? .move : .draw
        }
    }

    func drag(to point: CGPoint, within bounds: CGRect) -> CGRect {
        switch action {
        case .move:
            return Self.fit(original.offsetBy(dx: point.x - start.x, dy: point.y - start.y), in: bounds)
        case .draw:
            return Self.fit(CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                                   width: abs(point.x - start.x), height: abs(point.y - start.y)), in: bounds)
        case .resize(let fixed):
            func edge(_ p: CGFloat, _ anchor: CGFloat, _ initial: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
                initial < anchor ? max(low, min(anchor - 52, p)) : min(high, max(anchor + 52, p))
            }
            let x = edge(point.x, fixed.x, start.x, bounds.minX, bounds.maxX)
            let y = edge(point.y, fixed.y, start.y, bounds.minY, bounds.maxY)
            return CGRect(x: min(x, fixed.x), y: min(y, fixed.y), width: abs(x - fixed.x), height: abs(y - fixed.y))
        }
    }

    static func fit(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let w = min(bounds.width, max(52, rect.width)), h = min(bounds.height, max(52, rect.height))
        return CGRect(x: max(bounds.minX, min(rect.minX, bounds.maxX - w)),
                      y: max(bounds.minY, min(rect.minY, bounds.maxY - h)), width: w, height: h)
    }
}

private struct WebPiPSurface: UIViewRepresentable {
    let session: WebPagePiP
    func makeUIView(context: Context) -> WebPagePiP.Surface {
        let view = WebPagePiP.Surface()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.video.videoGravity = .resizeAspect
        view.isOpaque = false
        session.surface = view
        return view
    }
    func updateUIView(_ uiView: WebPagePiP.Surface, context: Context) {}
}

struct WebPagePiPOverlay: View {
    @ObservedObject var session: WebPagePiP
    let top: CGFloat
    let bottom: CGFloat
    @State private var selection: CGRect?
    @State private var drag: WebPiPRegion?
    @State private var inspectedRect: CGRect?
    @State private var position: CGPoint?
    @GestureState private var movement = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            let y = max(top, geo.safeAreaInsets.top)
            let bounds = CGRect(x: 0, y: y, width: max(1, geo.size.width),
                                height: max(1, geo.size.height - y - max(72 + geo.safeAreaInsets.bottom, bottom)))
            let rect = WebPiPRegion.fit(selection ?? WebPiPRegion.initial(in: bounds), in: bounds)
            let floating = session.phase == .floating
            let floatingArea = bounds.insetBy(dx: 10, dy: 10)
            let display = floating ? floatingRect(rect, in: floatingArea) : rect
            ZStack(alignment: .topLeading) {
                WebPiPSurface(session: session)
                    .frame(width: display.width, height: display.height)
                    .background(floating ? Color.black : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: floating ? 14 : 0))
                    .shadow(color: .black.opacity(floating ? 0.25 : 0), radius: 8, y: 4)
                    .position(x: display.midX, y: display.midY)
                    // AVKit places a poster over its inline source. The webpage
                    // underneath must remain visible and interactive during PiP.
                    .opacity(session.phase == .system ? 0 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                if session.phase == .selecting || session.phase == .starting {
                    selector(rect, bounds: bounds, size: geo.size, safeBottom: geo.safeAreaInsets.bottom)
                        .task(id: drag == nil ? rect : nil) {
                            // The previous mode belongs to a different crop. Inspect once
                            // when a drag ends, after SwiftUI lays out the new surface.
                            inspectedRect = nil
                            guard drag == nil else { return }
                            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                            let expand = await session.inspectSelection(initial: selection == nil, selectingAll: rect == bounds)
                            guard !Task.isCancelled, drag == nil else { return }
                            if expand, selection == nil, rect != bounds { selection = bounds }
                            else { inspectedRect = rect }
                        }
                } else if floating {
                    floatingControls(display, in: floatingArea)
                } else if session.phase == .system {
                    closeButton("pip.exit")
                        .background(.black.opacity(0.72), in: Circle())
                        .offset(x: bounds.maxX - 58, y: bounds.midY - 22)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            session.stop()
        }
    }

    private func selector(_ rect: CGRect, bounds: CGRect, size: CGSize, safeBottom: CGFloat) -> some View {
        let selecting = session.phase == .selecting
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRect(rect)
            }
            .fill(.black.opacity(0.54), style: FillStyle(eoFill: true))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { value in
                    guard selecting else { return }
                    if drag == nil { drag = WebPiPRegion(rect: rect, start: value.startLocation) }
                    selection = drag?.drag(to: value.location, within: bounds)
                }
                .onEnded { _ in drag = nil })
            .accessibilityHidden(true)

            selectionBorder(rect, in: bounds)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("web-pip.region")
                .accessibilityLabel(AppLocalization.string("web_pip"))
                .accessibilityValue("\(Int(rect.width)) × \(Int(rect.height))")
                .accessibilityAdjustableAction { direction in
                    let delta: CGFloat = direction == .increment ? -16 : 16
                    selection = WebPiPRegion.fit(rect.insetBy(dx: delta, dy: delta), in: bounds)
                }
                .position(x: rect.midX, y: rect.midY)

            if selecting && drag == nil && inspectedRect == rect && session.videoAvailable {
                Picker(AppLocalization.string("web_pip"), selection: Binding(
                    get: { session.preferVideo }, set: { session.chooseVideo($0) })) {
                    Text(AppLocalization.string("web_pip_area")).tag(false)
                    Text(AppLocalization.string("web_pip_video")).tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("web-pip.mode")
                .padding(5)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: min(340, bounds.width - 20))
                .position(x: bounds.midX, y: rect.midY < bounds.midY ? bounds.maxY - 30 : bounds.minY + 30)
            } else if selecting && drag == nil && max(rect.minY - bounds.minY, bounds.maxY - rect.maxY) > 72 {
                Text(AppLocalization.string("web_pip_hint"))
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 17))
                    .frame(maxWidth: min(440, bounds.width - 12))
                    .position(x: bounds.midX, y: rect.midY >= bounds.midY ? bounds.minY + 39 : bounds.maxY - 39)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 12) {
                closeButton("xmark")
                Button {
                    selection = bounds
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(ToolText.text("image_batch_select_all"))
                .accessibilityIdentifier("web-pip.all")
                .disabled(!selecting)
                Button {
                    session.start(selectingAll: rect == bounds)
                } label: {
                    HStack(spacing: 7) {
                        if selecting { Image(systemName: "pip.enter") }
                        else { ProgressView().tint(.white) }
                        Text(AppLocalization.string("web_pip_start"))
                    }
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 17)
                    .frame(minHeight: 44)
                    .background(Color.themePrimary, in: Capsule())
                }
                .accessibilityIdentifier("web-pip.start")
                .disabled(!selecting || bounds.width < 52 || bounds.height < 52)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .padding(6)
            .background(Color(white: 0.09), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
            .frame(maxWidth: size.width - 16)
            .position(x: size.width / 2, y: size.height - safeBottom - 40)
        }
        .frame(width: size.width, height: size.height)
        .accessibilityElement(children: .contain)
    }

    private func selectionBorder(_ rect: CGRect, in bounds: CGRect) -> some View {
        ZStack {
            Rectangle().stroke(.white, lineWidth: 1.5)
            if drag != nil {
                Path { path in
                    for step in [1.0 / 3, 2.0 / 3] {
                        path.move(to: CGPoint(x: rect.width * step, y: 0))
                        path.addLine(to: CGPoint(x: rect.width * step, y: rect.height))
                        path.move(to: CGPoint(x: 0, y: rect.height * step))
                        path.addLine(to: CGPoint(x: rect.width, y: rect.height * step))
                    }
                }.stroke(.white.opacity(0.55), lineWidth: 1)
            }
            ForEach(0..<4, id: \.self) { index in
                let handle = WebPiPRegion.corners(rect.intersection(bounds.insetBy(dx: 9, dy: 9)))[index]
                Circle().fill(Color.themePrimary)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
                    .frame(width: 17, height: 17)
                    .position(x: handle.x - rect.minX, y: handle.y - rect.minY)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 2)
        .frame(width: rect.width, height: rect.height)
    }

    private func closeButton(_ icon: String) -> some View {
        Button { session.stop() } label: {
            Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(session.phase == .selecting ? ToolText.text("cancel") : ToolText.text("stop"))
        .accessibilityIdentifier("web-pip.close")
        .accessibilityAction(.escape) { session.stop() }
    }

    private func floatingRect(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let scale = min(min(320, bounds.width * 0.66) / rect.width, bounds.height * 0.48 / rect.height)
        let w = max(150, rect.width * scale), h = max(90, rect.height * scale)
        let origin = position ?? CGPoint(x: bounds.maxX - w, y: rect.midY < bounds.midY ? bounds.maxY - h : bounds.minY)
        return WebPiPRegion.fit(CGRect(origin: origin, size: CGSize(width: w, height: h))
            .offsetBy(dx: movement.width, dy: movement.height), in: bounds)
    }

    private func floatingControls(_ display: CGRect, in bounds: CGRect) -> some View {
        ZStack(alignment: .topTrailing) {
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($movement) { value, state, _ in state = value.translation }
                    .onEnded { _ in
                        position = display.origin
                    })
            HStack(spacing: 2) {
                Text(AppLocalization.string("web_pip_local")).font(.caption.weight(.medium))
                    .padding(.leading, 12)
                closeButton("xmark")
            }
            .foregroundStyle(.white)
            .background(.black.opacity(0.82), in: Capsule())
            .offset(y: display.minY - bounds.minY >= 48 ? -48 : display.height + 4)
        }
        .frame(width: display.width, height: display.height)
        .position(x: display.midX, y: display.midY)
    }
}
