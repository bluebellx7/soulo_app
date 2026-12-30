import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

@MainActor
private func contextPreviewBounds(in source: WKWebView) -> CGSize {
    let bounds = source.window.map { $0.bounds.inset(by: $0.safeAreaInsets) } ?? source.bounds
    return CGSize(width: min(148, max(1, bounds.width - 32)), height: min(96, max(1, bounds.height * 0.68)))
}

@MainActor
final class WebContextLinkPreview: UIViewController, WKNavigationDelegate {
    private let url: URL
    private let page: WKWebView
    private let viewportWidth: CGFloat
    private let loading = UIActivityIndicatorView(style: .medium)
    private let unavailable = UILabel()

    init(url: URL, source: WKWebView) {
        self.url = url
        let size = contextPreviewBounds(in: source)
        let width = max(size.width, source.bounds.width)
        viewportWidth = width
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        page = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: size.height * width / size.width),
                         configuration: configuration)
        super.init(nibName: nil, bundle: nil)

        preferredContentSize = size
        page.customUserAgent = source.customUserAgent
        page.pageZoom = source.pageZoom
        page.allowsLinkPreview = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    static func supports(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") &&
            url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        page.navigationDelegate = self
        page.scrollView.contentInsetAdjustmentBehavior = .never
        page.accessibilityIdentifier = "browser.contextLink.web"
        page.isHidden = true
        loading.hidesWhenStopped = true
        unavailable.text = url.host
        unavailable.font = .preferredFont(forTextStyle: .footnote)
        unavailable.adjustsFontForContentSizeCategory = true
        unavailable.textColor = .secondaryLabel
        unavailable.textAlignment = .center
        unavailable.lineBreakMode = .byTruncatingMiddle
        unavailable.isHidden = true

        view.addSubview(page)
        view.clipsToBounds = true
        for element in [loading, unavailable] {
            element.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(element)
        }
        NSLayoutConstraint.activate([
            loading.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loading.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            unavailable.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            unavailable.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            unavailable.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        loading.startAnimating()
        page.load(URLRequest(url: url, timeoutInterval: 20))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.width > 0 else { return }
        let scale = view.bounds.width / viewportWidth
        page.bounds = CGRect(x: 0, y: 0, width: viewportWidth, height: view.bounds.height / scale)
        page.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        page.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        page.stopLoading()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let destination = navigationAction.request.url, !navigationAction.shouldPerformDownload,
              navigationAction.targetFrame?.isMainFrame == false || Self.supports(destination) else {
            if navigationAction.targetFrame?.isMainFrame == true { showUnavailable() }
            decisionHandler(.cancel)
            return
        }
        // A text link to a picture is a document navigation for WebKit.
        if BrowserImagePolicy.isEnabled, UTType(filenameExtension: destination.pathExtension)?.conforms(to: .image) == true {
            if navigationAction.targetFrame?.isMainFrame == true { showUnavailable() }
            decisionHandler(.cancel)
            return
        }
        BrowserImagePolicy.allowNavigation(in: webView) { [weak self] result in
            if result == .cancel { self?.showUnavailable() }
            decisionHandler(result)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased()
        guard navigationResponse.canShowMIMEType, disposition?.hasPrefix("attachment") != true else {
            if navigationResponse.isForMainFrame { showUnavailable() }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        loading.stopAnimating()
        unavailable.isHidden = true
        page.isHidden = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if (error as? URLError)?.code != .cancelled { showUnavailable() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if (error as? URLError)?.code != .cancelled { showUnavailable() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        showUnavailable()
    }

    private func showUnavailable() {
        loading.stopAnimating()
        page.isHidden = true
        unavailable.isHidden = false
    }
}

struct WebContextMenuAction {
    let title: String
    let symbol: String
    var caption: String? = nil
    var compactCaption: String? = nil
    var identifier: String? = nil
    let perform: () -> Void
}

enum WebContextPreviewPreference {
    static let key = "browser_long_press_previews"
    static let defaultValue = true
    static var isEnabled: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil ? defaultValue : defaults.bool(forKey: key)
    }
}

struct WebContextMenuSection {
    enum Layout { case rows, labeledIcons }

    var title: String? = nil
    var layout: Layout = .rows
    let actions: [WebContextMenuAction]

    var height: CGFloat {
        let bodyHeight: CGFloat = switch layout {
        case .rows: 42 * CGFloat(actions.count)
        case .labeledIcons: 52
        }
        return bodyHeight + (title == nil ? 0 : 22)
    }
}

struct WebContextMenuPreview {
    let controller: UIViewController
    var allowsCardResize = false
}

@MainActor
final class WebContextMenuPopover: UIHostingController<WebContextMenuPanel>, UIPopoverPresentationControllerDelegate {
    func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle { .none }
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection)
    -> UIModalPresentationStyle { .none }
}

struct WebContextMenuPanel: View {
    let sections: [WebContextMenuSection]
    var onPull: ((CGFloat, Bool) -> Void)? = nil
    let perform: (WebContextMenuAction) -> Void
    @Environment(\.layoutDirection) private var layoutDirection
    private static let captionSize: CGFloat = 10

    var preferredHeight: CGFloat {
        sections.reduce(16) { $0 + $1.height } + CGFloat(max(0, sections.count - 1) * 13)
    }

    var preferredWidth: CGFloat {
        let maximumWidth: CGFloat = 306
        let iconSections = sections.filter { $0.layout == .labeledIcons }
        if !iconSections.isEmpty {
            let font = UIFont.systemFont(ofSize: Self.captionSize)
            return iconSections.reduce(maximumWidth) { width, section in
                let widest = section.actions.map {
                    (($0.caption ?? $0.title) as NSString).size(withAttributes: [.font: font]).width
                }.max() ?? 0
                let column = min(52, max(47, ceil(widest) + 4))
                return max(width, CGFloat(max(6, section.actions.count)) * column + 24)
            }
        }
        let font = UIFont.preferredFont(forTextStyle: .body)
        let titleWidth = sections.flatMap(\.actions).map {
            ($0.title as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        return min(maximumWidth, max(156, ceil(titleWidth) + 72))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections.indices, id: \.self) { index in
                    if index > 0 {
                        Divider().padding(.vertical, 6)
                    }
                    section(sections[index])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if let onPull { WebContextMenuPanReader(observesScroll: true, onMove: onPull) }
            }
        }
    }

    private func section(_ section: WebContextMenuSection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = section.title {
                Text(title).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(height: 22)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            if section.layout == .rows {
                ForEach(section.actions.indices, id: \.self) { index in
                    let action = section.actions[index]
                    Button { perform(action) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: action.symbol).frame(width: 44)
                            Text(action.title).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HomePressButtonStyle(scale: 0.97))
                    .menuSlideTarget { perform(action) }
                    .accessibilityLabel(action.title)
                }
            } else {
                GeometryReader { geometry in
                    let columnWidth = geometry.size.width / CGFloat(max(6, section.actions.count))
                    let centerInset = (columnWidth - min(44, columnWidth)) / 2
                    HStack(spacing: 0) {
                        ForEach(section.actions.indices, id: \.self) { index in
                            let action = section.actions[index]
                            Button { perform(action) } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: action.symbol)
                                        .font(.system(size: 17, weight: .medium))
                                        .frame(height: 20)
                                    ViewThatFits(in: .horizontal) {
                                        Text(action.caption ?? action.title)
                                        if let compact = action.compactCaption { Text(compact) }
                                    }
                                    .font(.system(size: Self.captionSize))
                                    .lineLimit(1)
                                }
                                .frame(width: columnWidth, height: 52)
                                .offset(x: layoutDirection == .rightToLeft ? centerInset : -centerInset)
                                .frame(width: columnWidth, height: 52)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(HomePressButtonStyle(scale: 0.97))
                            .menuSlideTarget { perform(action) }
                            .accessibilityLabel(action.title)
                            .accessibilityIdentifier(action.identifier ?? action.title)
                        }
                    }
                }
                .frame(height: 52)
            }
        }
    }
}

struct WebContextMenuPreviewOverlay: View {
    let panel: WebContextMenuPanel
    let preview: WebContextMenuPreview
    let anchor: CGPoint
    let dismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var expansion: CGFloat = 0
    @GestureState private var dragDistance: CGFloat = 0
    @State private var panDistance: CGFloat = 0

    private let handleHeight: CGFloat = 30

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let bounds = CGRect(
                x: 12, y: 8,
                width: max(1, geometry.size.width - 24),
                height: max(1, geometry.size.height - 16)
            )
            let menuWidth = min(panel.preferredWidth, bounds.width)
            let preferredLeading = max(bounds.minX, anchor.x - insets.leading - menuWidth / 2)
            let maxPreviewWidth = min(540, bounds.width)
            let compact = preview.controller.preferredContentSize
            let maxPreviewHeight = max(1, min(520, bounds.height * 0.62,
                bounds.height - min(panel.preferredHeight, 152) - handleHeight))
            let start = min(1, maxPreviewWidth / compact.width, maxPreviewHeight / compact.height)
            let fit = min(maxPreviewWidth / compact.width, maxPreviewHeight / compact.height)
            let compactSize = CGSize(width: compact.width * start, height: compact.height * start)
            let expandedSize = preview.allowsCardResize
                ? CGSize(width: compact.width * fit, height: compact.height * fit)
                : CGSize(width: maxPreviewWidth, height: maxPreviewHeight)
            let distance = max(80, min(210, expandedSize.height - compactSize.height))
            let progress = min(1, max(0, expansion + (dragDistance + panDistance) / distance))
            let previewSize = CGSize(
                width: compactSize.width + (expandedSize.width - compactSize.width) * progress,
                height: compactSize.height + (expandedSize.height - compactSize.height) * progress
            )
            let menuHeight = max(1, min(panel.preferredHeight, bounds.height - previewSize.height - handleHeight))
            let totalHeight = previewSize.height + handleHeight + menuHeight
            let overlayWidth = max(previewSize.width, menuWidth)
            let centerX = min(preferredLeading, bounds.maxX - overlayWidth) + overlayWidth / 2
            let top = min(bounds.maxY - totalHeight, max(bounds.minY, anchor.y - insets.top - compactSize.height / 2))

            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismiss)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    previewCard(size: previewSize, distance: distance)
                    resizeHandle(progress: progress, distance: distance)
                        .frame(width: previewSize.width)
                    menuSurface(width: menuWidth, height: menuHeight, distance: distance)
                }
                .position(x: centerX, y: top + totalHeight / 2)
            }
        }
        .accessibilityAction(.escape, dismiss)
    }

    private func previewCard(size: CGSize, distance: CGFloat) -> some View {
        ContextPreviewContent(controller: preview.controller)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
            .simultaneousGesture(resizeDrag(distance: distance), including: preview.allowsCardResize ? .all : .subviews)
    }

    private func resizeHandle(progress: CGFloat, distance: CGFloat) -> some View {
        WebContextMenuPanReader(observesScroll: false) { translation, ended in
            resize(by: translation, distance: distance, ended: ended)
        }
        .overlay {
            Capsule()
                .fill(Color.white.opacity(0.9))
                .frame(width: 34, height: 4)
                .shadow(color: .black.opacity(0.55), radius: 2)
                .allowsHitTesting(false)
        }
        .frame(width: 96, height: handleHeight)
        .contentShape(Rectangle())
        .onTapGesture { setExpansion(expansion < 0.5 ? 1 : 0) }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(AppLocalization.string(expansion < 0.5 ? "web_zoom_in" : "web_zoom_out"))
        .accessibilityValue(Double(progress).formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAction { setExpansion(expansion < 0.5 ? 1 : 0) }
        .accessibilityIdentifier("browser.contextMenu.preview.resize")
    }

    private func resize(by translation: CGFloat, distance: CGFloat, ended: Bool) {
        if ended {
            panDistance = 0
            setExpansion(expansion + translation / distance)
        } else {
            panDistance = translation
        }
    }

    private func resizeDrag(distance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($dragDistance) { drag, state, _ in state = drag.translation.height }
            .onEnded { drag in
                setExpansion(expansion + drag.translation.height / distance)
            }
    }

    private func setExpansion(_ value: CGFloat) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            expansion = min(1, max(0, value))
        }
    }

    @ViewBuilder
    private func menuSurface(width: CGFloat, height: CGFloat, distance: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28)
        let content = WebContextMenuPanel(sections: panel.sections, onPull: { translation, ended in
            resize(by: translation, distance: distance, ended: ended)
        }, perform: panel.perform)
        .frame(width: width, height: height)
        .clipShape(shape)
        if reduceTransparency {
            content.background(Color(uiColor: .secondarySystemBackground), in: shape)
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .shadow(color: .black.opacity(0.17), radius: 14, y: 5)
        }
    }
}

private struct WebContextMenuPanReader: UIViewRepresentable {
    let observesScroll: Bool
    let onMove: (CGFloat, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(observesScroll: observesScroll, onMove: onMove) }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = !observesScroll
        view.onAttach = { [weak coordinator = context.coordinator] view in coordinator?.attach(from: view) }
        return view
    }

    func updateUIView(_ uiView: Anchor, context: Context) {
        context.coordinator.onMove = onMove
        context.coordinator.attach(from: uiView)
    }

    static func dismantleUIView(_ uiView: Anchor, coordinator: Coordinator) { coordinator.detach() }

    final class Anchor: UIView {
        var onAttach: ((UIView) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onAttach?(self) }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        let observesScroll: Bool
        var onMove: (CGFloat, Bool) -> Void
        private weak var scrollView: UIScrollView?
        private weak var attachedPan: UIPanGestureRecognizer?
        private var translationOrigin: CGFloat?

        init(observesScroll: Bool, onMove: @escaping (CGFloat, Bool) -> Void) {
            self.observesScroll = observesScroll
            self.onMove = onMove
        }

        func attach(from view: UIView) {
            guard attachedPan == nil else { return }
            if observesScroll {
                var parent = view.superview
                while let candidate = parent, !(candidate is UIScrollView) { parent = candidate.superview }
                guard let scroll = parent as? UIScrollView else { return }
                scrollView = scroll
                scroll.alwaysBounceVertical = true
                attachedPan = scroll.panGestureRecognizer
                scroll.panGestureRecognizer.addTarget(self, action: #selector(panned(_:)))
            } else {
                let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
                view.addGestureRecognizer(pan)
                attachedPan = pan
            }
        }

        func detach() {
            attachedPan?.removeTarget(self, action: #selector(panned(_:)))
            attachedPan = nil
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            let translation = pan.translation(in: pan.view?.window).y
            switch pan.state {
            case .began, .changed:
                if translationOrigin == nil {
                    if let scrollView {
                        guard scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 1,
                              pan.velocity(in: scrollView.window).y > 0 else { return }
                    }
                    translationOrigin = pan.state == .began ? 0 : translation
                }
                guard let translationOrigin else { return }
                onMove(observesScroll ? max(0, translation - translationOrigin) : translation - translationOrigin, false)
            case .ended, .cancelled, .failed:
                guard let origin = translationOrigin else { return }
                translationOrigin = nil
                let distance = pan.state == .ended ? translation - origin : 0
                onMove(observesScroll ? max(0, distance) : distance, true)
            default: break
            }
        }
    }
}

private struct ContextPreviewContent: UIViewControllerRepresentable {
    let controller: UIViewController

    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

extension Notification.Name {
    static let webContextFind = Notification.Name("soulo.webContextFind")
    static let webContextImageSaveCompleted = Notification.Name("soulo.webContextImageSaveCompleted")
}

@MainActor
final class WebContextImagePreview: UIViewController {
    let request: WebImagePreviewRequest
    private let imageView = UIImageView()
    private let loading = UIActivityIndicatorView(style: .medium)
    private var imageTask: Task<Void, Never>?

    init(request: WebImagePreviewRequest, aspectRatio: Double?, source: WKWebView) {
        self.request = request
        let maximumSize = contextPreviewBounds(in: source)
        let ratio = min(8, max(0.125, aspectRatio ?? 4.0 / 3.0))
        let height = min(maximumSize.height, maximumSize.width / ratio)
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: min(maximumSize.width, max(68, height * ratio)),
                                      height: min(maximumSize.height, max(68, height)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit { imageTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = ToolText.text("image_view_full")
        imageView.accessibilityIdentifier = "browser.contextMenu.image"
        loading.hidesWhenStopped = true

        for element in [imageView, loading] {
            element.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(element)
        }
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            loading.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loading.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        loading.startAnimating()
        imageTask = Task { [weak self, request] in
            let image = await Self.loadImage(request)
            guard !Task.isCancelled, let self else { return }
            self.loading.stopAnimating()
            if let image {
                self.imageView.image = image
            } else {
                self.imageView.contentMode = .center
                self.imageView.image = UIImage(systemName: "photo")
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        imageTask?.cancel()
    }

    private static func loadImage(_ request: WebImagePreviewRequest) async -> UIImage? {
        do {
            let file = try await WebResourceDownloadService.shared.temporaryImageFile(
                request.url, pageURL: request.pageURL, webView: request.webView, frame: request.frame)
            defer { try? FileManager.default.removeItem(at: file) }
            let decoding = Task.detached(priority: .userInitiated) { Self.thumbnail(at: file) }
            return await withTaskCancellationHandler { await decoding.value } onCancel: { decoding.cancel() }
        } catch {
            return nil
        }
    }

    nonisolated private static func thumbnail(at url: URL) -> UIImage? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1320,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
