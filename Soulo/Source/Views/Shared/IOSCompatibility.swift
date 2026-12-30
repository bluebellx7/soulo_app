import SwiftUI
import WebKit
import UIKit.UIGestureRecognizerSubclass

private struct AppPresentationColorSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme? = nil
}

private struct BrowserChromeColorSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme? = nil
}

extension EnvironmentValues {
    /// Captured at the window root, before wallpaper or webpage chrome overrides.
    var appPresentationColorScheme: ColorScheme? {
        get { self[AppPresentationColorSchemeKey.self] }
        set { self[AppPresentationColorSchemeKey.self] = newValue }
    }

    var browserChromeColorScheme: ColorScheme? {
        get { self[BrowserChromeColorSchemeKey.self] }
        set { self[BrowserChromeColorSchemeKey.self] = newValue }
    }
}

private struct AppPresentationAppearance: ViewModifier {
    @Environment(\.appPresentationColorScheme) private var appColorScheme
    @Environment(\.colorScheme) private var inheritedColorScheme

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, appColorScheme ?? inheritedColorScheme)
    }
}

extension View {
    func appPresentationAppearance() -> some View {
        modifier(AppPresentationAppearance())
    }
}

private struct SegmentedValueSwipeModifier<Selection: Equatable>: ViewModifier {
    @Binding var selection: Selection
    let values: [Selection]
    @Environment(\.layoutDirection) private var layoutDirection
    @GestureState private var swipeToken: UUID?
    @State private var originToken: UUID?
    @State private var originSelection: Selection?

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .local)
                .updating($swipeToken) { _, token, _ in
                    if token == nil { token = UUID() }
                }
                .onChanged { _ in
                    guard let swipeToken, originToken != swipeToken else { return }
                    originToken = swipeToken
                    originSelection = selection
                }
                .onEnded { drag in
                    defer { originToken = nil; originSelection = nil }
                    let horizontal = drag.translation.width
                    guard abs(horizontal) >= 24,
                          abs(horizontal) > abs(drag.translation.height) * 1.5,
                          let index = values.firstIndex(of: originSelection ?? selection) else { return }
                    let physicalStep = horizontal < 0 ? 1 : -1
                    let next = index + (layoutDirection == .rightToLeft ? -physicalStep : physicalStep)
                    guard values.indices.contains(next) else { return }
                    selection = values[next]
                }
        )
    }
}

extension View {
    /// Attach only to the segmented picker. The surrounding form keeps its
    /// scrolling, text selection and other horizontal interactions.
    func segmentedValueSwipe<Selection: Equatable>(selection: Binding<Selection>, values: [Selection]) -> some View {
        modifier(SegmentedValueSwipeModifier(selection: selection, values: values))
    }
}

extension WKWebView {
    func evaluateCompatibleJavaScript(_ source: String) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            evaluateJavaScript(source, completionHandler: { value, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: value) }
            })
        }
    }

    func evaluateCompatibleJavaScript(_ source: String,
                                      completionHandler: (@MainActor @Sendable (Any?, Error?) -> Void)? = nil) {
        evaluateJavaScript(source, completionHandler: completionHandler)
    }

    /// Older Swift overlays, including iOS 17.4, force-unwrap undefined
    /// results. The public Objective-C callback preserves optional values.
    func evaluateCompatibleJavaScript(_ source: String, in frame: WKFrameInfo? = nil,
                                      contentWorld: WKContentWorld) async throws -> Any? {
        return try await withCheckedThrowingContinuation { continuation in
            __evaluateJavaScript(source, inFrame: frame, in: contentWorld, completionHandler: { value, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: value) }
            })
        }
    }

    func evaluateCompatibleJavaScript(_ source: String, in frame: WKFrameInfo? = nil,
                                      in contentWorld: WKContentWorld,
                                      completionHandler: ((Result<Any, Error>) -> Void)? = nil) {
        __evaluateJavaScript(source, inFrame: frame, in: contentWorld, completionHandler: { value, error in
            if let error { completionHandler?(.failure(error)) }
            else { completionHandler?(.success(value ?? NSNull())) }
        })
    }
}

extension View {
    /// Keep optional navigation state in a Binding instead of capturing the
    /// presenting view, including all of its environment and observed objects.
    func compatibleNavigationDestination<Item, Destination: View>(
        item: Binding<Item?>, @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        navigationDestination(isPresented: Binding(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )) {
            if let value = item.wrappedValue { destination(value) }
        }
    }

    @ViewBuilder
    func compatibleListSectionSpacing(_ spacing: CGFloat) -> some View {
        if #available(iOS 17.0, *) { listSectionSpacing(spacing) }
        else { self }
    }

    @ViewBuilder
    func compatibleTopScrollAnchor() -> some View {
        if #available(iOS 17.0, *) { defaultScrollAnchor(.top) }
        else { self }
    }

    @ViewBuilder
    func compatibleNavigationDestination<Item: Hashable, Destination: View>(
        item: Binding<Item?>, @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        if #available(iOS 17.0, *) {
            navigationDestination(item: item, destination: destination)
        } else {
            navigationDestination(isPresented: Binding(
                get: { item.wrappedValue != nil },
                set: { if !$0 { item.wrappedValue = nil } }
            )) {
                if let value = item.wrappedValue { destination(value) }
            }
        }
    }

    /// iOS 16 cannot reliably push an optional media destination while that
    /// destination immediately presents the fullscreen player. Present media
    /// independently of the navigation stack; keep document previews as pushes.
    @ViewBuilder
    func compatiblePreviewDestination<Item: Identifiable, Destination: View>(
        item: Binding<Item?>, isMedia: @escaping (Item) -> Bool,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        if #available(iOS 17.0, *) {
            compatibleNavigationDestination(item: item, destination: destination)
        } else {
            legacyPreviewDestination(item: item, isMedia: isMedia, destination: destination)
        }
    }

    @ViewBuilder
    func compatiblePreviewDestination<Item: Identifiable & Hashable, Destination: View>(
        item: Binding<Item?>, isMedia: @escaping (Item) -> Bool,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        if #available(iOS 17.0, *) {
            navigationDestination(item: item, destination: destination)
        } else {
            legacyPreviewDestination(item: item, isMedia: isMedia, destination: destination)
        }
    }

    private func legacyPreviewDestination<Item: Identifiable, Destination: View>(
        item: Binding<Item?>, isMedia: @escaping (Item) -> Bool,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        let document = Binding<Item?>(
            get: { item.wrappedValue.flatMap { isMedia($0) ? nil : $0 } },
            set: { item.wrappedValue = $0 })
        let media = Binding<Item?>(
            get: { item.wrappedValue.flatMap { isMedia($0) ? $0 : nil } },
            set: { item.wrappedValue = $0 })
        return compatibleNavigationDestination(item: document, destination: destination)
            .fullScreenCover(item: media) { value in
                NavigationStack { destination(value) }
            }
    }

    @ViewBuilder
    func compatiblePresentationCornerRadius(_ radius: CGFloat?) -> some View {
        if #available(iOS 16.4, *) { presentationCornerRadius(radius) }
        else { self }
    }

    @ViewBuilder
    func compatiblePopoverAdaptation() -> some View {
        if #available(iOS 16.4, *) { presentationCompactAdaptation(.popover) }
        else { self }
    }

    @ViewBuilder
    func compatiblePresentationBackground<Style: ShapeStyle>(_ style: Style) -> some View {
        if #available(iOS 16.4, *) { presentationBackground(style) }
        else { background(style) }
    }

    @ViewBuilder
    func compatibleSizeBasedBounce(allowShortSwipes: Bool = false) -> some View {
        if #available(iOS 16.4, *) { scrollBounceBehavior(allowShortSwipes ? .always : .basedOnSize) }
        else { self }
    }

    @ViewBuilder
    func onCompatibleChange<Value: Equatable>(of value: Value, initial: Bool = false,
                                               _ action: @escaping (Value, Value) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value, initial: initial, action)
        } else {
            modifier(LegacyChangeObserver(value: value, initial: initial, action: action))
        }
    }

    func onCompatibleChange<Value: Equatable>(of value: Value, initial: Bool = false,
                                               _ action: @escaping () -> Void) -> some View {
        onCompatibleChange(of: value, initial: initial) { _, _ in action() }
    }

    func onCompatibleChange<Value: Equatable>(of value: Value,
                                               perform action: @escaping (Value) -> Void) -> some View {
        onCompatibleChange(of: value) { _, newValue in action(newValue) }
    }

    @ViewBuilder
    func compatibleScrollTopMargin(_ value: CGFloat) -> some View {
        if #available(iOS 17.0, *) { contentMargins(.top, value, for: .scrollContent) }
        else { padding(.top, value) }
    }

    func compatibleSuccessFeedback<Value: Equatable>(trigger: Value) -> some View {
        onCompatibleChange(of: trigger) { HapticsManager.success() }
    }

    @ViewBuilder
    func compatibleSymbolReplacement() -> some View {
        if #available(iOS 17.0, *) { contentTransition(.symbolEffect(.replace)) }
        else { contentTransition(.opacity) }
    }

    @ViewBuilder
    func compatiblePulseSymbol() -> some View {
        if #available(iOS 17.0, *) { symbolEffect(.pulse.wholeSymbol, options: .repeating) }
        else { modifier(LegacySymbolPulse()) }
    }

    @ViewBuilder
    func compatibleFocusFeedback(trigger: Int, enabled: Bool) -> some View {
        if #available(iOS 17.0, *) {
            keyframeAnimator(initialValue: CGFloat(1), trigger: trigger) { content, scale in
                content.scaleEffect(enabled ? scale : 1)
            } keyframes: { _ in
                CubicKeyframe(0.975, duration: 0.07)
                SpringKeyframe(1, duration: 0.2, spring: .snappy)
            }
        } else {
            modifier(LegacyFocusFeedback(trigger: trigger, enabled: enabled))
        }
    }
}

extension Animation {
    static var compatibleSnappy: Animation {
        if #available(iOS 17.0, *) { return .snappy }
        return .spring(response: 0.35, dampingFraction: 0.86)
    }
}

private struct LegacyChangeObserver<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void
    @State private var previous: Value

    init(value: Value, initial: Bool, action: @escaping (Value, Value) -> Void) {
        self.value = value
        self.initial = initial
        self.action = action
        _previous = State(initialValue: value)
    }

    func body(content: Content) -> some View {
        content.onAppear {
            previous = value
            if initial { action(value, value) }
        }.onChange(of: value) { newValue in
            let oldValue = previous
            previous = newValue
            action(oldValue, newValue)
        }
    }
}

private struct LegacySymbolPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false
    func body(content: Content) -> some View {
        content.opacity(pulsing && !reduceMotion ? 0.45 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulsing)
            .onAppear { pulsing = true }
            .onDisappear { pulsing = false }
    }
}

private struct LegacyFocusFeedback: ViewModifier {
    let trigger: Int
    let enabled: Bool
    @State private var scale: CGFloat = 1
    func body(content: Content) -> some View {
        content.scaleEffect(enabled ? scale : 1).onChange(of: trigger) { _ in
            guard enabled else { return }
            withAnimation(.easeOut(duration: 0.07)) { scale = 0.975 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { scale = 1 }
            }
        }
    }
}

struct CompatibleUnavailableView<LabelContent: View, Description: View, Actions: View>: View {
    let label: LabelContent
    let description: Description
    let actions: Actions
    private var searchText: String?

    init(@ViewBuilder label: () -> LabelContent, @ViewBuilder description: () -> Description,
         @ViewBuilder actions: () -> Actions) {
        self.label = label()
        self.description = description()
        self.actions = actions()
    }

    @ViewBuilder var body: some View {
        if #available(iOS 17.0, *) {
            if let searchText {
                ContentUnavailableView.search(text: searchText)
            } else {
                ContentUnavailableView { label } description: { description } actions: { actions }
            }
        } else {
            VStack(spacing: 14) {
                label.labelStyle(LegacyEmptyLabelStyle())
                description.font(.subheadline).foregroundStyle(.secondary)
                actions
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension CompatibleUnavailableView where Actions == EmptyView {
    init(@ViewBuilder label: () -> LabelContent, @ViewBuilder description: () -> Description) {
        self.init(label: label, description: description, actions: { EmptyView() })
    }
}

extension CompatibleUnavailableView where Description == EmptyView, Actions == EmptyView {
    init(@ViewBuilder label: () -> LabelContent) {
        self.init(label: label, description: { EmptyView() }, actions: { EmptyView() })
    }
}

extension CompatibleUnavailableView where LabelContent == Label<Text, Image>, Description == Text?, Actions == EmptyView {
    init(_ title: String, systemImage: String, description: Text? = nil) {
        self.init(label: { Label(title, systemImage: systemImage) }, description: { description }, actions: { EmptyView() })
    }

    static func search(text: String) -> Self {
        var view = Self(LanguageManager.shared.localizedString("no_results"), systemImage: "magnifyingglass", description: Text(text))
        view.searchText = text
        return view
    }
}

private struct LegacyEmptyLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 12) {
            configuration.icon.font(.system(size: 42)).foregroundStyle(.secondary)
            configuration.title.font(.headline)
        }
    }
}

extension View {
    /// Before 16.4 SwiftUI adapts every compact popover to a full-height sheet.
    /// Use UIKit's non-adapting popover so the same menu stays content-sized.
    func compatiblePopover<Panel: View>(isPresented: Binding<Bool>,
        attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds), arrowEdge: Edge? = .top,
        tracksSourceView: Bool = false, usesAppAppearance: Bool = false, backgroundColor: UIColor? = nil,
        fitsContentHeight: Bool = false, animatesFromAnchor: Bool = false, presentationRequest: UInt = 0,
        @ViewBuilder content: @escaping () -> Panel) -> AnyView {
        func panel() -> AnyView {
            if usesAppAppearance {
                return AnyView(content().appPresentationAppearance().background {
                    if animatesFromAnchor { MiniVideoObstruction().allowsHitTesting(false) }
                })
            }
            return AnyView(content())
        }
        // Keep both OS branches and the potentially large panel type out of
        // the caller's metadata. On device, resolving a deeply nested toolbar
        // type can exhaust the main stack before the popover is even opened.
        if #available(iOS 16.4, *), !tracksSourceView, backgroundColor == nil, !fitsContentHeight, !animatesFromAnchor {
            return AnyView(popover(isPresented: isPresented, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge) {
                panel()
            })
        } else {
            // A concrete source UIView also avoids stale SwiftUI popover
            // geometry after the keyboard or glass toolbar changes its layout.
            // Build the panel only when shown, keeping the anchor mounted.
            return AnyView(background(LegacyContentPopover(isPresented: isPresented, arrowEdge: arrowEdge,
                usesAppAppearance: usesAppAppearance, backgroundColor: backgroundColor,
                fitsContentHeight: fitsContentHeight, animatesFromAnchor: animatesFromAnchor,
                presentationRequest: presentationRequest, panel: isPresented.wrappedValue ? panel() : AnyView(EmptyView()))))
        }
    }
}

private struct LegacyContentPopover<Panel: View>: UIViewRepresentable {
    @Binding var isPresented: Bool
    let arrowEdge: Edge?
    let usesAppAppearance: Bool
    let backgroundColor: UIColor?
    let fitsContentHeight: Bool
    let animatesFromAnchor: Bool
    let presentationRequest: UInt
    let panel: Panel
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Anchor: UIView {
        var ready: ((UIView) -> Void)?
        private var lastWindowFrame: CGRect?
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { ready?(self) } }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let window else { return }
            let frame = convert(bounds, to: window)
            guard frame != lastWindowFrame else { return }
            lastWindowFrame = frame
            ready?(self)
        }
    }
    func makeUIView(context: Context) -> UIView {
        let view = Anchor()
        view.ready = { [weak coordinator = context.coordinator] anchor in
            coordinator?.scheduleUpdate(anchor: anchor)
        }
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isPresented = $isPresented
        // Scrolling a list can update dozens of dormant menu anchors per frame.
        guard isPresented || coordinator.host != nil else { return }
        coordinator.panel = AnyView(panel.environment(\.self, context.environment))
        let appScheme = usesAppAppearance ? context.environment.appPresentationColorScheme : nil
        coordinator.interfaceStyle = appScheme.map {
            $0 == .dark ? UIUserInterfaceStyle.dark : .light
        } ?? .unspecified
        coordinator.backgroundColor = backgroundColor
        coordinator.fitsContentHeight = fitsContentHeight
        coordinator.animatesFromAnchor = animatesFromAnchor
        coordinator.edge = arrowEdge
        if isPresented { coordinator.checkPresentation(request: presentationRequest) }
        coordinator.scheduleUpdate(anchor: view)
    }
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.isPresented = nil
        coordinator.close()
    }

    final class Coordinator: NSObject, UIPopoverPresentationControllerDelegate, UIViewControllerTransitioningDelegate {
        var isPresented: Binding<Bool>?
        var panel = AnyView(EmptyView()) { didSet { panelNeedsUpdate = true } }
        var edge: Edge? = .top
        var interfaceStyle: UIUserInterfaceStyle = .unspecified
        var backgroundColor: UIColor?
        var fitsContentHeight = false
        var animatesFromAnchor = false
        var host: UIHostingController<AnyView>?
        private weak var sourceView: UIView?
        private var updateScheduled = false
        private var panelNeedsUpdate = true
        private var measuredWindowBounds = CGRect.null
        private var measuredSafeArea = UIEdgeInsets.zero
        private var isOpening = false
        private var isClosing = false
        private var lastRequest: UInt = 0
        private var waitingForTransition = false
        private var transitionRetries = 0

        func checkPresentation(request: UInt) {
            guard request != lastRequest else { return }
            lastRequest = request
            guard let host, !isClosing, !host.isBeingPresented else { return }
            // A dismissal initiated by UIKit doesn't run close()'s completion.
            // Detach the outgoing host now so the next update waits for its
            // transition instead of assigning the new request to a dying view.
            let detached = host.presentingViewController == nil && host.viewIfLoaded?.window == nil
            guard detached || host.isBeingDismissed else { return }
            self.host = nil
            isOpening = false
        }

        func scheduleUpdate(anchor: UIView) {
            guard !updateScheduled, host != nil || isPresented?.wrappedValue == true else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self, weak anchor] in
                guard let self else { return }
                updateScheduled = false
                if let anchor { update(anchor: anchor) }
            }
        }

        // A tap can reach the toolbar before UIKit has finished removing the
        // fullscreen player. Presenting on its parent then fails silently, so
        // never commit a host until the presentation chain is available.
        private func presenter(in window: UIWindow, anchor: UIView) -> UIViewController? {
            guard var current = window.rootViewController else { return nil }
            while let next = current.presentedViewController {
                if next.isBeingDismissed || next.isBeingPresented {
                    waitForTransition(of: next, anchor: anchor)
                    return nil
                }
                current = next
            }
            if current.isBeingDismissed || current.isBeingPresented {
                waitForTransition(of: current, anchor: anchor)
                return nil
            }
            // An exit from landscape can leave a geometry transition on a
            // visible browser controller even after dismissal has completed.
            // Keep the original tap pending until UIKit accepts a presentation.
            if animatesFromAnchor, current.transitionCoordinator != nil,
               VideoOrientation.restoringOrientationMask(in: window) != nil {
                waitForTransition(of: current, anchor: anchor)
                return nil
            }
            if animatesFromAnchor && (current.presentationController is ToolbarPanelPresentation
                || current.popoverPresentationController?.sourceItem != nil) {
                // Extension buttons inside an open panel can have their own
                // context menu. Never stack a menu from a covered source.
                if edge == nil, anchor.isDescendant(of: current.view) { return current }
                waitForTransition(of: current, anchor: anchor)
                return nil
            }
            return current
        }

        private func waitForTransition(of controller: UIViewController, anchor: UIView) {
            guard !waitingForTransition else { return }
            guard transitionRetries < 20 else {
                transitionRetries = 0
                isPresented?.wrappedValue = false
                return
            }
            transitionRetries += 1
            waitingForTransition = true
            let retry = { [weak self, weak anchor] in
                guard let self else { return }
                self.waitingForTransition = false
                if let anchor, self.isPresented?.wrappedValue == true { self.scheduleUpdate(anchor: anchor) }
            }
            if let transition = controller.transitionCoordinator,
               transition.animate(alongsideTransition: nil, completion: { _ in retry() }) { return }
            // Some UIKit presentations have no transition coordinator.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: retry)
        }

        private func update(anchor: UIView) {
            guard isPresented?.wrappedValue == true else { close(); return }
            guard !isOpening, !isClosing, !waitingForTransition, let window = anchor.window else { return }
            let controller: UIHostingController<AnyView>
            let contentChanged = panelNeedsUpdate
            if let host {
                controller = host
                if contentChanged {
                    host.rootView = panel
                    panelNeedsUpdate = false
                }
            } else {
                guard let presenter = presenter(in: window, anchor: anchor) else { return }
                controller = UIHostingController(rootView: panel)
                controller.overrideUserInterfaceStyle = interfaceStyle
                controller.sizingOptions = fitsContentHeight ? [] : .preferredContentSize
                if animatesFromAnchor {
                    sourceView = anchor
                    controller.modalPresentationStyle = .custom
                    controller.transitioningDelegate = self
                    controller.view.backgroundColor = .clear
                } else {
                    controller.modalPresentationStyle = .popover
                    controller.view.backgroundColor = .systemBackground
                    controller.view.accessibilityIdentifier = "soulo.legacy-popover"
                    guard let popover = controller.popoverPresentationController else { return }
                    popover.sourceView = anchor
                    popover.sourceRect = anchor.bounds
                    switch edge {
                    case nil: popover.permittedArrowDirections = [.up, .down]
                    case .top: popover.permittedArrowDirections = .up
                    case .bottom: popover.permittedArrowDirections = .down
                    case .leading: popover.permittedArrowDirections = .left
                    case .trailing: popover.permittedArrowDirections = .right
                    }
                    popover.delegate = self
                }
                host = controller
                panelNeedsUpdate = false
                applyBackground(to: controller, anchor: anchor)
                measure(controller, in: window)
                isOpening = animatesFromAnchor
                // Install the interactive toolbar host immediately. Its chrome
                // animates separately, without UIKit blocking the first touch.
                presenter.present(controller, animated: !animatesFromAnchor) { [self, weak anchor, weak controller] in
                    guard let controller, host === controller else { return }
                    isOpening = false
                    transitionRetries = 0
                    if isPresented?.wrappedValue != true { close() }
                    else if let anchor { scheduleUpdate(anchor: anchor) }
                }
                if controller.presentingViewController == nil && !controller.isBeingPresented {
                    host = nil
                    isOpening = false
                    waitForTransition(of: presenter, anchor: anchor)
                }
                return
            }
            if controller.overrideUserInterfaceStyle != interfaceStyle {
                controller.overrideUserInterfaceStyle = interfaceStyle
            }
            applyBackground(to: controller, anchor: anchor)
            if !animatesFromAnchor { controller.popoverPresentationController?.sourceRect = anchor.bounds }
            if contentChanged || measuredWindowBounds != window.bounds || measuredSafeArea != window.safeAreaInsets {
                measure(controller, in: window)
            }
            (controller.presentationController as? ToolbarPanelPresentation)?.updateLayout()
        }

        private func measure(_ controller: UIHostingController<AnyView>, in window: UIWindow) {
            measuredWindowBounds = window.bounds
            measuredSafeArea = window.safeAreaInsets
            let size = fittingSize(controller, window: window)
            if controller.preferredContentSize != size { controller.preferredContentSize = size }
        }

        private func applyBackground(to controller: UIHostingController<AnyView>, anchor: UIView) {
            guard !animatesFromAnchor, let backgroundColor,
                  let popover = controller.popoverPresentationController else { return }
            // An opaque hosting view can be rounded separately from the popover on device.
            if controller.view.backgroundColor != .clear {
                controller.view.backgroundColor = .clear
            }
            controller.view.isOpaque = false
            let traits = interfaceStyle == .unspecified ? anchor.traitCollection : UITraitCollection(
                traitsFrom: [anchor.traitCollection, UITraitCollection(userInterfaceStyle: interfaceStyle)])
            let color = backgroundColor.resolvedColor(with: traits)
            if popover.backgroundColor != color { popover.backgroundColor = color }
        }

        private func fittingSize(_ controller: UIHostingController<AnyView>, window: UIWindow) -> CGSize {
            let maximum = CGSize(width: min(400, max(240, window.bounds.width - 32)),
                                 height: max(160, window.bounds.height - window.safeAreaInsets.top - window.safeAreaInsets.bottom - 60))
            // The scroll fallback in ViewThatFits takes all available height.
            // Measure the ideal menu first, then constrain it to the window.
            let proposal = fitsContentHeight ? CGSize(width: maximum.width, height: .greatestFiniteMagnitude) : maximum
            let size = controller.sizeThatFits(in: proposal)
            return CGSize(width: min(maximum.width, max(120, size.width)), height: min(maximum.height, max(44, size.height)))
        }
        func close() {
            transitionRetries = 0
            guard let previous = host else { return }
            if !animatesFromAnchor {
                host = nil
                previous.dismiss(animated: true)
                return
            }
            guard !isOpening, !isClosing, !previous.isBeingPresented else { return }
            isClosing = true
            previous.dismiss(animated: true) { [weak self, weak previous] in
                guard let self, self.host === previous else { return }
                host = nil
                isClosing = false
                if let sourceView, isPresented?.wrappedValue == true { scheduleUpdate(anchor: sourceView) }
            }
        }

        func presentationController(forPresented presented: UIViewController, presenting: UIViewController?,
                                    source: UIViewController) -> UIPresentationController? {
            ToolbarPanelPresentation(presentedViewController: presented, presenting: presenting, anchor: sourceView,
                                     edge: edge) { [weak self, weak presented] in
                guard let self, let presented, self.host === presented, !self.isClosing else { return }
                self.isPresented?.wrappedValue = false
                self.close()
            }
        }

        func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
            ToolbarPanelDismissal()
        }
        func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle { .none }
        func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard host === presentationController.presentedViewController else { return }
            isOpening = false
            isClosing = false
            host = nil; isPresented?.wrappedValue = false
        }
        func popoverPresentationControllerDidDismissPopover(_ popoverPresentationController: UIPopoverPresentationController) {
            presentationControllerDidDismiss(popoverPresentationController)
        }
    }
}

/// Browser toolbar menus share a single presentation on all supported iOS
/// versions. UIKit keeps ownership of focus, dismissal and nested presenters.
private final class ToolbarPanelPresentation: UIPresentationController {
    private let chrome = ToolbarPanelChrome()
    private let curtain = UIControl()
    private weak var anchor: UIView?
    private let edge: Edge?
    private var isDismissing = false

    init(presentedViewController: UIViewController, presenting: UIViewController?,
         anchor: UIView?, edge: Edge?, onDismiss: @escaping () -> Void) {
        self.anchor = anchor
        self.edge = edge
        super.init(presentedViewController: presentedViewController, presenting: presenting)
        chrome.onDismiss = onDismiss
        curtain.backgroundColor = UIColor.black.withAlphaComponent(0.025)
        curtain.addAction(UIAction { _ in onDismiss() }, for: .touchUpInside)
        curtain.isAccessibilityElement = false
    }

    override var presentedView: UIView? { chrome }
    override var shouldRemovePresentersView: Bool { false }

    override func presentationTransitionWillBegin() {
        guard let containerView else { return }
        curtain.frame = containerView.bounds
        curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        containerView.insertSubview(curtain, at: 0)
        chrome.content.addSubview(presentedViewController.view)
        presentedViewController.view.frame = chrome.content.bounds
        presentedViewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        updateLayout()
    }

    override func dismissalTransitionWillBegin() {
        isDismissing = true
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in self.curtain.alpha = 0 })
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        guard completed else { curtain.removeFromSuperview(); return }
        updateLayout()
        chrome.reveal()
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        if completed {
            curtain.removeFromSuperview()
        } else {
            isDismissing = false
            updateLayout()
        }
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        updateLayout()
    }

    override func preferredContentSizeDidChange(forChildContentContainer container: any UIContentContainer) {
        super.preferredContentSizeDidChange(forChildContentContainer: container)
        updateLayout()
    }

    func updateLayout() {
        guard !isDismissing, let containerView, let anchor, anchor.window != nil else { return }
        var safe = containerView.bounds.inset(by: containerView.safeAreaInsets).insetBy(dx: 8, dy: 6)
        let keyboard = containerView.keyboardLayoutGuide.layoutFrame
        if !keyboard.isEmpty, keyboard.maxY >= containerView.bounds.maxY - 1, keyboard.minY > safe.minY {
            safe.size.height = min(safe.height, keyboard.minY - safe.minY - 6)
        }
        guard safe.width > 48, safe.height > 48 else { return }
        let anchorFrame = anchor.convert(anchor.bounds, to: containerView)
        // Context menus avoid the entire row. A background press has only
        // a one-point anchor, so reserve extra space for the fingertip.
        let gap: CGFloat = edge == nil ? (anchorFrame.height <= 1 ? 24 : 12) : 7
        let top = min(max(anchorFrame.minY - gap, safe.minY), safe.maxY)
        let bottom = min(max(anchorFrame.maxY + gap, safe.minY), safe.maxY)
        let above = top - safe.minY
        let below = safe.maxY - bottom
        let preferred = presentedViewController.preferredContentSize
        let height = preferred.height
        let opensAbove = edge == .top ? below < height && above > below : above >= height || above >= below
        let size = CGSize(width: min(preferred.width, safe.width), height: min(height, opensAbove ? above : below))
        guard size.width > 0, size.height > 0 else { return }
        let x = min(max(anchorFrame.midX - size.width / 2, safe.minX), safe.maxX - size.width)
        let y = opensAbove ? top - size.height : bottom
        let interfaceStyle = presentedViewController.overrideUserInterfaceStyle
        if chrome.overrideUserInterfaceStyle != interfaceStyle { chrome.overrideUserInterfaceStyle = interfaceStyle }
        if chrome.bounds.size != size { chrome.bounds.size = size }
        let center = CGPoint(x: x + size.width / 2, y: y + size.height / 2)
        if chrome.center != center { chrome.center = center }
        chrome.origin = CGPoint(x: anchorFrame.midX - x, y: opensAbove ? size.height : 0)
    }
}

private final class ToolbarPanelChrome: UIView {
    let content = UIView()
    var onDismiss: (() -> Void)?
    var origin: CGPoint = .zero
    private let surface = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "soulo.toolbar-panel"
        accessibilityViewIsModal = true
        surface.contentView.backgroundColor = Self.tint
        surface.layer.borderWidth = 0.5
        surface.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        for view in [surface, content] {
            view.clipsToBounds = true
            view.layer.cornerCurve = .continuous
            addSubview(view)
        }
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 6)
    }

    required init?(coder: NSCoder) { nil }

    private static let tint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.06, alpha: 0.14)
            : UIColor(white: 1, alpha: 0.2)
    }

    func setBackdropVisible(_ visible: Bool) {
        // Changing alpha on the effect view or its ancestors breaks live blur.
        surface.effect = visible ? UIBlurEffect(style: .systemThinMaterial) : nil
        surface.contentView.backgroundColor = visible ? Self.tint : .clear
        surface.layer.borderWidth = visible ? 0.5 : 0
        layer.shadowOpacity = visible ? 0.18 : 0
    }

    override func accessibilityPerformEscape() -> Bool {
        onDismiss?()
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = min(28, bounds.height / 2, bounds.width / 2)
        for view in [surface, content] {
            view.frame = bounds
            view.layer.cornerRadius = radius
        }
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
    }

    // Keep the point nearest the button stationary, even at the screen edge.
    func anchoredScale(_ scale: CGFloat) -> CGAffineTransform {
        guard !UIAccessibility.isReduceMotionEnabled else { return .identity }
        return CGAffineTransform(translationX: (origin.x - bounds.midX) * (1 - scale),
                                 y: (origin.y - bounds.midY) * (1 - scale))
            .scaledBy(x: scale, y: scale)
    }

    func reveal() {
        layoutIfNeeded()
        transform = anchoredScale(0.78)
        content.alpha = 0.12
        UIView.animate(withDuration: 0.26, delay: 0, usingSpringWithDamping: 0.91, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.transform = .identity
        }
        UIView.animate(withDuration: 0.13, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
            self.content.alpha = 1
        }
    }
}

private final class ToolbarPanelDismissal: NSObject, UIViewControllerAnimatedTransitioning {
    func transitionDuration(using context: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        0.13
    }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        guard let panel = context.view(forKey: .from) as? ToolbarPanelChrome else {
            context.completeTransition(!context.transitionWasCancelled)
            return
        }
        UIView.animate(withDuration: transitionDuration(using: context), delay: 0,
                       options: [.beginFromCurrentState, .curveEaseIn, .allowUserInteraction]) {
            panel.transform = panel.anchoredScale(0.91)
            panel.content.alpha = 0
            panel.setBackdropVisible(false)
        } completion: { _ in
            if context.transitionWasCancelled {
                panel.transform = .identity
                panel.content.alpha = 1
                panel.setBackdropVisible(true)
            }
            context.completeTransition(!context.transitionWasCancelled)
        }
    }
}

// Keep the same presentation for all feedback settings. Only the gesture
// plays feedback, so UIKit's context-menu lift cannot bypass muted channels.
extension View {
    func appContextMenu<Actions: View>(isEnabled: Bool = true, atPressLocation: Bool = false, sourceHighlight: Color? = nil,
        @ViewBuilder actions: @escaping () -> Actions) -> some View {
        modifier(AppContextMenu(enabled: isEnabled, atPressLocation: atPressLocation, sourceHighlight: sourceHighlight, actions: actions))
    }

    func appMenuPopover<Actions: View>(isPresented: Binding<Bool>, @ViewBuilder actions: @escaping () -> Actions) -> some View {
        // UIKit can center an arrowless popover over its source. Use the
        // toolbar presenter so the pressed item stays visible on either side.
        compatiblePopover(isPresented: isPresented, arrowEdge: nil, usesAppAppearance: true,
                          fitsContentHeight: true, animatesFromAnchor: true) {
            AppMenuPanel(presented: isPresented, actions: actions)
        }
    }
}

private struct AppContextMenu<Actions: View>: ViewModifier {
    let enabled: Bool
    let atPressLocation: Bool
    let sourceHighlight: Color?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let actions: () -> Actions
    @State private var presented = false

    private var hold: some Gesture {
        LongPressGesture(minimumDuration: 0.38).onEnded { _ in
            guard !presented else { return }
            BrowserSwipeFeedback.menuOpened()
            presented = true
        }
    }

    @ViewBuilder private func trigger(_ content: Content) -> some View {
        // Suppress the Button's touch-up after a recognized hold. On older
        // SwiftUI versions a high priority hold also blocks ordinary taps.
        if #available(iOS 18, *) {
            content.disabled(presented).highPriorityGesture(hold)
        } else {
            content.disabled(presented).simultaneousGesture(hold)
        }
    }

    func body(content: Content) -> some View {
        if !enabled {
            content
        } else if atPressLocation {
            content
                .accessibilityActions { actions() }
                .overlay { AppBackgroundMenu(actions: actions) }
        } else {
            trigger(content)
                .background {
                    if let sourceHighlight, presented {
                        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                        shape.fill(sourceHighlight.opacity(0.32))
                            .overlay(shape.strokeBorder(Color.white.opacity(0.60), lineWidth: 1))
                            .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                            .padding(-5)
                            .allowsHitTesting(false)
                    }
                }
                .scaleEffect(sourceHighlight != nil && presented && !reduceMotion ? 1.04 : 1)
                .animation(sourceHighlight != nil && !reduceMotion ? .easeOut(duration: 0.14) : nil, value: presented)
                .accessibilityActions { actions() }
                .appMenuPopover(isPresented: $presented, actions: actions)
        }
    }
}

// A full-page background leaves no space outside its bounds for a popover.
// Anchor only the press point, in the same coordinate space as the gesture.
private struct AppBackgroundMenu<Actions: View>: View {
    let actions: () -> Actions
    @State private var point = CGPoint.zero
    @State private var presented = false

    var body: some View {
        PressArea { location in
            guard !presented else { return }
            point = location
            BrowserSwipeFeedback.menuOpened()
            presented = true
        }
        .overlay(alignment: .topLeading) {
            Color.clear.frame(width: 1, height: 1)
                .appMenuPopover(isPresented: $presented, actions: actions)
                .position(point)
                .allowsHitTesting(false)
        }
    }

    private struct PressArea: UIViewRepresentable {
        let onHold: (CGPoint) -> Void

        final class Target: UIView {
            var onHold: ((CGPoint) -> Void)?
            @objc func held(_ gesture: UILongPressGestureRecognizer) {
                if gesture.state == .began { onHold?(gesture.location(in: self)) }
            }
        }

        func makeUIView(context: Context) -> Target {
            let view = Target()
            let hold = UILongPressGestureRecognizer(target: view, action: #selector(Target.held(_:)))
            hold.minimumPressDuration = 0.38
            view.addGestureRecognizer(hold)
            return view
        }

        func updateUIView(_ view: Target, context: Context) { view.onHold = onHold }
    }
}

// Wide symbols (notably eye.slash) otherwise push only their own title
// to the right. Keep normal symbols at their system size.
private struct AppMenuLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 20

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                configuration.icon.fixedSize()
                configuration.icon.imageScale(.small).fixedSize()
            }
            .frame(width: iconWidth)
            configuration.title
        }
    }
}

/// Resolve the natural label width before flexible rows fill the panel.
/// Then measure again at the available width so wrapping and scrolling
/// use the same bounds as the button hit areas and slide selection.
struct MenuContentLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let menu = subviews.first else { return .zero }
        let ideal = menu.sizeThatFits(.unspecified)
        let width = min(ideal.width.rounded(.up), proposal.width ?? .infinity, 340)
        let height = menu.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct AppMenuPanel<Actions: View>: View {
    @Binding var presented: Bool
    let actions: () -> Actions

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) { actions() }
            .font(.body)
            .labelStyle(AppMenuLabelStyle())
            .buttonStyle(AppMenuActionStyle(presented: $presented))
            .padding(8)
    }

    var body: some View {
        MenuContentLayout {
            ViewThatFits(in: .vertical) {
                rows.fixedSize(horizontal: false, vertical: true)
                ScrollView { rows }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("app.longPressMenu")
    }
}

private struct AppMenuActionStyle: PrimitiveButtonStyle {
    @Binding var presented: Bool

    func makeBody(configuration: Configuration) -> some View {
        // The popover's appearance can differ from its source view. Keep
        // SF Symbols as templates and resolve both parts of the label here.
        let ink = configuration.role == .destructive ? Color.red : Color.primary
        let perform = {
            // The primitive button may already be detached by onDisappear.
            // Start the action while it is live, in the same update as dismissal.
            guard presented else { return }
            presented = false
            configuration.trigger()
        }
        return Button(role: configuration.role, action: perform) {
            configuration.label
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(ink)
                .tint(ink)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(HomePressButtonStyle(scale: 0.97))
        .menuSlideTarget(allowed: configuration.role != .destructive, perform: perform)
    }
}

// A popover gets its own hosting controller. Observe the original touch on the
// window so a finger can cross the presentation boundary without a second tap.
// The observer never recognizes or cancels a WebKit, scroll or button gesture.
private final class MenuSlideObserver: UIGestureRecognizer {
    let rows = NSHashTable<MenuSlideRow>.weakObjects()
    private weak var selected: MenuSlideRow?
    private var start: CGPoint = .zero
    private var started: TimeInterval = 0
    private var tracking = false

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !tracking, touches.count == 1, let touch = touches.first, rows.count == 0,
              !UIAccessibility.isVoiceOverRunning else { state = .failed; return }
        tracking = true
        start = touch.location(in: view)
        started = touch.timestamp
    }
    private func update(_ touch: UITouch) {
        guard tracking, touch.timestamp - started >= 0.35, rows.count != 0, let window = view as? UIWindow else { return }
        let point = touch.location(in: window)
        let next = hypot(point.x - start.x, point.y - start.y) < 14 ? nil : rows.allObjects.first {
            $0.window === window && $0.perform != nil && $0.containsVisiblePoint(point, in: window)
        }
        guard selected !== next else { return }
        selected?.setHighlighted(false)
        selected = next
        next?.setHighlighted(true)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first { update(touch) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first { update(touch) }
        let action = selected?.window == nil ? nil : selected?.perform
        state = .failed
        if let action { DispatchQueue.main.async(execute: action) }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func reset() {
        selected?.setHighlighted(false)
        selected = nil
        tracking = false
        super.reset()
    }
}

private final class MenuSlideRow: UIView {
    var perform: (() -> Void)?
    private weak var observer: MenuSlideObserver?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        observer?.rows.remove(self)
        observer = window?.gestureRecognizers?.compactMap { $0 as? MenuSlideObserver }.first
        observer?.rows.add(self)
    }
    func containsVisiblePoint(_ point: CGPoint, in window: UIWindow) -> Bool {
        guard bounds.contains(convert(point, from: window)) else { return false }
        var parent = superview
        while let node = parent, node !== window {
            if node.isHidden || node.alpha < 0.01 || (node.clipsToBounds && !node.bounds.contains(node.convert(point, from: window))) { return false }
            parent = node.superview
        }
        return true
    }
    func setHighlighted(_ active: Bool) {
        backgroundColor = active ? tintColor.withAlphaComponent(0.17) : .clear
    }
}

struct MenuSlideAnchor: UIViewRepresentable {
    final class Anchor: UIView {
        private let observer = MenuSlideObserver(target: nil, action: nil)
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if observer.view !== window {
                observer.view?.removeGestureRecognizer(observer)
                observer.cancelsTouchesInView = false
                observer.delaysTouchesEnded = false
                window?.addGestureRecognizer(observer)
            }
        }
    }
    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) {}
}

private struct MenuSlideMarker: UIViewRepresentable {
    @Environment(\.isEnabled) var enabled
    let action: () -> Void
    func makeUIView(context: Context) -> MenuSlideRow {
        let view = MenuSlideRow()
        view.layer.cornerRadius = 12
        view.layer.cornerCurve = .continuous
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: MenuSlideRow, context: Context) {
        view.perform = enabled ? action : nil
    }
}

extension View {
    @ViewBuilder func menuSlideTarget(allowed: Bool = true, perform: @escaping () -> Void) -> some View {
        background {
            if allowed { MenuSlideMarker(action: perform).allowsHitTesting(false) }
        }
    }
}
