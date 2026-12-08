import SwiftUI
import WebKit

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
    func compatibleSizeBasedBounce() -> some View {
        if #available(iOS 16.4, *) { scrollBounceBehavior(.basedOnSize) }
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
        attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds), arrowEdge: Edge = .top,
        tracksSourceView: Bool = false, usesAppAppearance: Bool = false,
        backgroundColor: UIColor? = nil, usesSystemMaterial: Bool = false,
        fitsContentHeight: Bool = false, animatesFromAnchor: Bool = false,
        @ViewBuilder content: @escaping () -> Panel) -> AnyView {
        func panel() -> AnyView {
            if usesAppAppearance { return AnyView(content().appPresentationAppearance()) }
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
                usesSystemMaterial: usesSystemMaterial, fitsContentHeight: fitsContentHeight, animatesFromAnchor: animatesFromAnchor,
                panel: isPresented.wrappedValue ? panel() : AnyView(EmptyView()))))
        }
    }
}

private struct LegacyContentPopover<Panel: View>: UIViewRepresentable {
    @Binding var isPresented: Bool
    let arrowEdge: Edge
    let usesAppAppearance: Bool
    let backgroundColor: UIColor?
    let usesSystemMaterial: Bool
    let fitsContentHeight: Bool
    let animatesFromAnchor: Bool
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
        coordinator.panel = AnyView(panel.environment(\.self, context.environment))
        let appScheme = usesAppAppearance ? context.environment.appPresentationColorScheme : nil
        coordinator.interfaceStyle = appScheme.map {
            $0 == .dark ? UIUserInterfaceStyle.dark : .light
        } ?? .unspecified
        coordinator.backgroundColor = backgroundColor
        coordinator.usesSystemMaterial = usesSystemMaterial
        coordinator.fitsContentHeight = fitsContentHeight
        coordinator.animatesFromAnchor = animatesFromAnchor
        coordinator.edge = arrowEdge
        coordinator.scheduleUpdate(anchor: view)
    }
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.isPresented = nil
        coordinator.close()
    }

    final class Coordinator: NSObject, UIPopoverPresentationControllerDelegate, UIViewControllerTransitioningDelegate {
        var isPresented: Binding<Bool>?
        var panel = AnyView(EmptyView()) { didSet { panelNeedsUpdate = true } }
        var edge: Edge = .top
        var interfaceStyle: UIUserInterfaceStyle = .unspecified
        var backgroundColor: UIColor?
        var usesSystemMaterial = false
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
        private var usesSystemAnchorAnimation: Bool {
            if #available(iOS 26.0, *) { return animatesFromAnchor }
            return false
        }

        func scheduleUpdate(anchor: UIView) {
            guard !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self, weak anchor] in
                guard let self else { return }
                updateScheduled = false
                if let anchor { update(anchor: anchor) }
            }
        }

        private func update(anchor: UIView) {
            guard isPresented?.wrappedValue == true else { close(); return }
            guard !isOpening, !isClosing, let window = anchor.window else { return }
            let controller: UIHostingController<AnyView>
            let contentChanged = panelNeedsUpdate
            if let host {
                controller = host
                if contentChanged {
                    host.rootView = panel
                    panelNeedsUpdate = false
                }
            } else {
                controller = UIHostingController(rootView: panel)
                controller.overrideUserInterfaceStyle = interfaceStyle
                controller.sizingOptions = fitsContentHeight ? [] : .preferredContentSize
                if animatesFromAnchor { sourceView = anchor }
                if animatesFromAnchor && !usesSystemAnchorAnimation {
                    controller.modalPresentationStyle = .custom
                    controller.transitioningDelegate = self
                    controller.view.backgroundColor = .clear
                } else {
                    controller.modalPresentationStyle = .popover
                    controller.view.backgroundColor = .systemBackground
                    controller.view.accessibilityIdentifier = "soulo.legacy-popover"
                    guard let popover = controller.popoverPresentationController else { return }
                    if usesSystemAnchorAnimation {
                        popover.sourceItem = anchor
                        popover.permittedArrowDirections = [.up, .down]
                    } else {
                        popover.sourceView = anchor
                        popover.sourceRect = anchor.bounds
                        switch edge {
                        case .top: popover.permittedArrowDirections = .up
                        case .bottom: popover.permittedArrowDirections = .down
                        case .leading: popover.permittedArrowDirections = .left
                        case .trailing: popover.permittedArrowDirections = .right
                        }
                    }
                    popover.delegate = self
                }
                var presenter = window.rootViewController
                while let next = presenter?.presentedViewController, !next.isBeingDismissed { presenter = next }
                guard let presenter, !presenter.isBeingDismissed else { return }
                if animatesFromAnchor && (presenter.presentationController is ToolbarPanelPresentation
                    || presenter.popoverPresentationController?.sourceItem != nil) { return }
                host = controller
                panelNeedsUpdate = false
                applyBackground(to: controller, anchor: anchor)
                measure(controller, in: window)
                isOpening = animatesFromAnchor
                presenter.present(controller, animated: true) { [self, weak anchor] in
                    isOpening = false
                    if isPresented?.wrappedValue != true { close() }
                    else if let anchor { scheduleUpdate(anchor: anchor) }
                }
                return
            }
            if controller.overrideUserInterfaceStyle != interfaceStyle {
                controller.overrideUserInterfaceStyle = interfaceStyle
            }
            applyBackground(to: controller, anchor: anchor)
            if !usesSystemAnchorAnimation { controller.popoverPresentationController?.sourceRect = anchor.bounds }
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
            let usesMaterial = usesSystemMaterial || usesSystemAnchorAnimation
            guard usesMaterial || backgroundColor != nil,
                  let popover = controller.popoverPresentationController else { return }
            // An opaque hosting view can be rounded separately from the popover on device.
            if controller.view.backgroundColor != .clear {
                controller.view.backgroundColor = .clear
            }
            controller.view.isOpaque = false
            let traits = interfaceStyle == .unspecified ? anchor.traitCollection : UITraitCollection(
                traitsFrom: [anchor.traitCollection, UITraitCollection(userInterfaceStyle: interfaceStyle)])
            let color = usesMaterial ? nil : backgroundColor?.resolvedColor(with: traits)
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
            guard let previous = host else { return }
            if !animatesFromAnchor {
                host = nil
                previous.dismiss(animated: true)
                return
            }
            guard !isOpening, !isClosing, !previous.isBeingPresented else { return }
            isClosing = true
            previous.dismiss(animated: true) { [weak self] in
                guard let self else { return }
                host = nil
                isClosing = false
                if let sourceView, isPresented?.wrappedValue == true { scheduleUpdate(anchor: sourceView) }
            }
        }

        func presentationController(forPresented presented: UIViewController, presenting: UIViewController?,
                                    source: UIViewController) -> UIPresentationController? {
            ToolbarPanelPresentation(presentedViewController: presented, presenting: presenting, anchor: sourceView) { [weak self] in
                self?.isPresented?.wrappedValue = false
                self?.close()
            }
        }

        func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                                 source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
            ToolbarPanelAnimator(opening: true)
        }

        func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
            ToolbarPanelAnimator(opening: false)
        }
        func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle { .none }
        func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            host = nil; isPresented?.wrappedValue = false
        }
        func popoverPresentationControllerDidDismissPopover(_ popoverPresentationController: UIPopoverPresentationController) {
            host = nil; isPresented?.wrappedValue = false
        }
    }
}

/// Browser toolbar menus share a single presentation on all supported iOS
/// versions. UIKit keeps ownership of focus, dismissal and nested presenters.
private final class ToolbarPanelPresentation: UIPresentationController {
    private let chrome = ToolbarPanelChrome()
    private let curtain = UIControl()
    private weak var anchor: UIView?
    private var isDismissing = false

    init(presentedViewController: UIViewController, presenting: UIViewController?,
         anchor: UIView?, onDismiss: @escaping () -> Void) {
        self.anchor = anchor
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
        curtain.alpha = 0
        chrome.content.addSubview(presentedViewController.view)
        presentedViewController.view.frame = chrome.content.bounds
        presentedViewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        updateLayout()
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in self.curtain.alpha = 1 })
    }

    override func dismissalTransitionWillBegin() {
        isDismissing = true
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in self.curtain.alpha = 0 })
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        if !completed { curtain.removeFromSuperview() }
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
        let safe = containerView.bounds.inset(by: containerView.safeAreaInsets).insetBy(dx: 8, dy: 6)
        guard safe.width > 48, safe.height > 48 else { return }
        let anchorFrame = anchor.convert(anchor.bounds, to: containerView)
        let top = min(max(anchorFrame.minY - 2, safe.minY), safe.maxY)
        let bottom = min(max(anchorFrame.maxY + 2, safe.minY), safe.maxY)
        let above = top - safe.minY
        let below = safe.maxY - bottom
        let preferred = presentedViewController.preferredContentSize
        let height = preferred.height + ToolbarPanelChrome.arrowHeight
        let opensAbove = above >= height || above >= below
        let size = CGSize(width: min(preferred.width, safe.width), height: min(height, opensAbove ? above : below))
        guard size.width > 0, size.height > ToolbarPanelChrome.arrowHeight else { return }
        let x = min(max(anchorFrame.midX - size.width / 2, safe.minX), safe.maxX - size.width)
        let y = opensAbove ? top - size.height : bottom
        let interfaceStyle = presentedViewController.overrideUserInterfaceStyle
        if chrome.overrideUserInterfaceStyle != interfaceStyle { chrome.overrideUserInterfaceStyle = interfaceStyle }
        if chrome.bounds.size != size { chrome.bounds.size = size }
        let center = CGPoint(x: x + size.width / 2, y: y + size.height / 2)
        if chrome.center != center { chrome.center = center }
        chrome.position(arrowX: anchorFrame.midX - x, opensAbove: opensAbove, sourceWidth: anchorFrame.width)
    }
}

private final class ToolbarPanelChrome: UIView {
    static let arrowHeight: CGFloat = 10
    private static let shadowOpacity: Float = 0.18
    private static let materialStyle: UIBlurEffect.Style = .systemThinMaterial
    private static let glassTint = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 0.14)
        }
        return UIColor(red: 0.98, green: 0.99, blue: 1, alpha: 0.22)
    }
    let content = UIView()
    var onDismiss: (() -> Void)?
    private let surface = UIVisualEffectView(effect: UIBlurEffect(style: ToolbarPanelChrome.materialStyle))
    private let surfaceMask = CAShapeLayer()
    private var arrowX: CGFloat = 0
    private var opensAbove = true
    private var sourceWidth: CGFloat = 44

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "soulo.toolbar-panel"
        accessibilityViewIsModal = true
        content.clipsToBounds = true
        surface.contentView.backgroundColor = Self.glassTint
        addSubview(surface)
        surface.layer.mask = surfaceMask
        addSubview(content)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = Self.shadowOpacity
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 5)
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityPerformEscape() -> Bool {
        onDismiss?()
        return true
    }

    func setMaterialVisible(_ visible: Bool) {
        surface.effect = visible ? UIBlurEffect(style: Self.materialStyle) : nil
        surface.contentView.backgroundColor = visible ? Self.glassTint : .clear
        layer.shadowOpacity = visible ? Self.shadowOpacity : 0
    }

    func position(arrowX x: CGFloat, opensAbove: Bool, sourceWidth: CGFloat) {
        self.sourceWidth = sourceWidth
        let padding = min(30, bounds.width / 2)
        let x = min(max(x, padding), bounds.width - padding)
        guard arrowX != x || self.opensAbove != opensAbove else { return }
        arrowX = x
        self.opensAbove = opensAbove
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = Self.arrowHeight
        let body = CGRect(x: 0, y: opensAbove ? 0 : height, width: bounds.width, height: max(0, bounds.height - height))
        let radius = min(25, body.height / 2)
        content.frame = body
        content.layer.cornerRadius = radius
        surface.frame = bounds
        surfaceMask.frame = bounds
        let silhouette = UIBezierPath(roundedRect: body, cornerRadius: radius)
        let sign: CGFloat = opensAbove ? 1 : -1
        let joint = opensAbove ? body.maxY : body.minY
        silhouette.move(to: CGPoint(x: arrowX + sign * 12, y: joint - sign * 1.5))
        silhouette.addQuadCurve(to: CGPoint(x: arrowX, y: joint + sign * height),
                                controlPoint: CGPoint(x: arrowX + sign * 3, y: joint + sign * height))
        silhouette.addQuadCurve(to: CGPoint(x: arrowX - sign * 12, y: joint - sign * 1.5),
                                controlPoint: CGPoint(x: arrowX - sign * 3, y: joint + sign * height))
        silhouette.close()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surfaceMask.path = silhouette.cgPath
        layer.shadowPath = silhouette.cgPath
        CATransaction.commit()
    }

    var collapsedTransform: CGAffineTransform {
        let scale = min(0.42, max(0.17, sourceWidth / max(1, bounds.width)))
        let pivotY = opensAbove ? bounds.maxY : bounds.minY
        return CGAffineTransform(translationX: (arrowX - bounds.midX) * (1 - scale),
                                 y: (pivotY - bounds.midY) * (1 - scale))
            .scaledBy(x: scale, y: scale)
    }
}

private final class ToolbarPanelAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let opening: Bool
    init(opening: Bool) { self.opening = opening }

    func transitionDuration(using context: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        if UIAccessibility.isReduceMotionEnabled { return 0.15 }
        return opening ? 0.38 : 0.21
    }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        guard let panel = context.view(forKey: opening ? .to : .from) as? ToolbarPanelChrome else {
            context.completeTransition(false)
            return
        }
        if opening {
            context.containerView.addSubview(panel)
            panel.layoutIfNeeded()
        }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let collapsed = reduceMotion ? .identity : panel.collapsedTransform
        if opening {
            panel.transform = collapsed
            panel.content.alpha = 0
            if reduceMotion { panel.setMaterialVisible(false) }
        }
        let duration = transitionDuration(using: context)
        let animator = opening && !reduceMotion
            ? UIViewPropertyAnimator(duration: duration, dampingRatio: 0.88)
            : UIViewPropertyAnimator(duration: duration, curve: reduceMotion ? .easeInOut : .easeIn)
        animator.addAnimations {
            panel.transform = self.opening ? .identity : collapsed
            if !self.opening || reduceMotion {
                panel.content.alpha = self.opening ? 1 : 0
                panel.setMaterialVisible(self.opening)
            }
        }
        if opening && !reduceMotion {
            animator.addAnimations({ panel.content.alpha = 1 }, delayFactor: 0.18)
        }
        animator.addCompletion { _ in
            let completed = !context.transitionWasCancelled
            if !completed {
                panel.transform = .identity
                panel.content.alpha = 1
                panel.setMaterialVisible(true)
            }
            context.completeTransition(completed)
        }
        animator.startAnimation()
    }
}
