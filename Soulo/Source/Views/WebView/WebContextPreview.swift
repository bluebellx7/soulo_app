import ImageIO
import UIKit
import WebKit

@MainActor
private func contextPreviewBounds(in source: WKWebView) -> CGSize {
    let bounds = source.window.map { $0.bounds.inset(by: $0.safeAreaInsets) } ?? source.bounds
    return CGSize(width: min(460, max(1, bounds.width - 32)), height: min(540, max(1, bounds.height * 0.68)))
}

@MainActor
final class WebContextLinkPreview: UIViewController, WKNavigationDelegate {
    private let url: URL
    private let page: WKWebView
    private let loading = UIActivityIndicatorView(style: .medium)
    private let unavailable = UILabel()

    init(url: URL, source: WKWebView) {
        self.url = url
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        page = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)

        preferredContentSize = contextPreviewBounds(in: source)
        page.customUserAgent = source.customUserAgent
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

        for element in [page, loading, unavailable] {
            element.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(element)
        }
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            page.topAnchor.constraint(equalTo: view.topAnchor),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            loading.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loading.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            unavailable.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            unavailable.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            unavailable.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        loading.startAnimating()
        page.load(URLRequest(url: url, timeoutInterval: 20))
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
        decisionHandler(.allow)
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
    let perform: () -> Void
}

@MainActor
final class WebContextImagePreview: UIViewController {
    let request: WebImagePreviewRequest
    private let maximumSize: CGSize
    private let aspectRatio: Double?
    private let imageView = UIImageView()
    private let loading = UIActivityIndicatorView(style: .medium)
    private var imageTask: Task<Void, Never>?

    init(request: WebImagePreviewRequest, aspectRatio: Double?, source: WKWebView) {
        self.request = request
        self.aspectRatio = aspectRatio
        maximumSize = contextPreviewBounds(in: source)
        super.init(nibName: nil, bundle: nil)
        updatePreferredSize(aspectRatio ?? 4.0 / 3.0)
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
                if self.aspectRatio == nil, image.size.height > 0 {
                    self.updatePreferredSize(image.size.width / image.size.height)
                }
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

    private func updatePreferredSize(_ aspectRatio: CGFloat) {
        let ratio = min(8, max(0.125, aspectRatio))
        let height = min(maximumSize.height, maximumSize.width / ratio)
        preferredContentSize = CGSize(width: min(maximumSize.width, max(68, height * ratio)),
                                      height: min(maximumSize.height, max(68, height)))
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
