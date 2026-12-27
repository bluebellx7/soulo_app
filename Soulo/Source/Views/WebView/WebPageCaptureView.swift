import Photos
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VisionKit
import WebKit

@MainActor
enum WebPageArchiveService {
    static let fileExtension = "webarchive"
    nonisolated private static let maximumSize = 64 * 1024 * 1024

    static func save(from webView: WKWebView, isCurrentDocument: () -> Bool) async throws -> URL {
        guard let url = webView.url, WebContextLinkPreview.supports(url) else { throw ReadingToolError.unsupported }
        let title = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = DownloadFilenameSanitizer.sanitize(
            "\(title.flatMap { $0.isEmpty ? nil : $0 } ?? url.host ?? "Webpage").\(fileExtension)"
        )
        let archive: Data = try await withCheckedThrowingContinuation { continuation in
            webView.createWebArchiveData { continuation.resume(with: $0) }
        }
        try Task.checkCancellation()
        guard isCurrentDocument(), webView.url == url else { throw CancellationError() }
        guard !archive.isEmpty else { throw ReadingToolError.invalid }
        guard archive.count <= maximumSize else { throw ReadingToolError.limit }

        return try await Task.detached(priority: .utility) {
            let directory = BookLibrary.directory
            let files = FileManager.default
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let staging = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: staging) }
            let stagedFile = staging.appendingPathComponent(name)
            try archive.write(to: stagedFile)
            return try LibraryFileImport.commit(stagedFile, to: directory)
        }.value
    }

    /// Keep the validated bytes available for an automatic tab restore.
    /// Reading the archive a second time through a file navigation can delay
    /// WebKit's first commit, even for small, fully local pages.
    static func preparePreview(for url: URL) async throws -> (rules: WKContentRuleList, data: Data) {
        let (rules, data) = try await Task.detached(priority: .utility) { try resourceRules(for: url) }.value
        try Task.checkCancellation()
        let identifier = "Soulo.OfflineWebArchive.\(UUID().uuidString)"
        let store = WKContentRuleListStore.default()!
        defer { store.removeContentRuleList(forIdentifier: identifier, completionHandler: { _ in }) }
        guard let list = try await store.compileContentRuleList(forIdentifier: identifier,
                                                                encodedContentRuleList: rules) else {
            throw ReadingToolError.unsupported
        }
        try Task.checkCancellation()
        return (list, data)
    }

    nonisolated private static func resourceRules(for url: URL) throws -> (String, Data) {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maximumSize else { throw ReadingToolError.limit }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let archive = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              archive["WebMainResource"] is [String: Any] else { throw ReadingToolError.invalid }

        // WebKit applies content rules before looking up archived bytes. Permit
        // only URLs already packaged in the archive and block missing resources.
        var resources = archive["WebSubresources"] as? [[String: Any]] ?? []
        var frames = archive["WebSubframeArchives"] as? [[String: Any]] ?? []
        while let frame = frames.popLast() {
            if let main = frame["WebMainResource"] as? [String: Any] { resources.append(main) }
            resources.append(contentsOf: frame["WebSubresources"] as? [[String: Any]] ?? [])
            frames.append(contentsOf: frame["WebSubframeArchives"] as? [[String: Any]] ?? [])
        }
        let archivedURLs = Set(resources.compactMap { resource -> String? in
            guard resource["WebResourceData"] is Data, let address = resource["WebResourceURL"] as? String,
                  let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return url.absoluteString
        })
        var rules: [[String: [String: Any]]] = [["trigger": ["url-filter": "^https?://"], "action": ["type": "block"]]]
        rules.append(contentsOf: archivedURLs.sorted().map { address in
            ["trigger": ["url-filter": "^" + NSRegularExpression.escapedPattern(for: address) + "$",
                         "url-filter-is-case-sensitive": true],
             "action": ["type": "ignore-previous-rules"]]
        })
        return (String(decoding: try JSONSerialization.data(withJSONObject: rules), as: UTF8.self), data)
    }
}

enum WebPageCaptureMode: String, Identifiable {
    case viewport
    case fullPage

    var id: String { rawValue }
    var titleKey: String { self == .viewport ? "web_capture_viewport" : "web_capture_full_page" }
}

struct WebPageCaptureResult: Identifiable {
    let id = UUID()
    let image: UIImage
    let mode: WebPageCaptureMode
    let wasHeightLimited: Bool
}

struct WebPagePDFResult: Identifiable {
    let id = UUID()
    let data: Data
    let fileName: String
    let pageCount: Int
    let wasPageLimited: Bool
}

struct WebPagePDFDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw WebPageCaptureError.captureFailed
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum WebPageCaptureError: LocalizedError {
    case unavailable
    case emptyPage
    case captureFailed
    case timedOut

    var errorDescription: String? {
        switch self {
        case .unavailable: AppLocalization.string("web_capture_unavailable")
        case .emptyPage: AppLocalization.string("web_capture_empty")
        case .captureFailed, .timedOut: AppLocalization.string("web_capture_failed")
        }
    }
}

@MainActor
enum WebPageCaptureService {
    static let maximumFullPageHeight: CGFloat = 12_000
    /// Avoid pathological pages creating a bitmap wider than Core Graphics can
    /// safely allocate. Ordinary mobile and desktop layouts remain uncapped.
    static let maximumFullPageWidth: CGFloat = 4_096
    /// Keeps the finished bitmap near 80 MB while retaining Retina detail for
    /// ordinary pages. Very long pages scale down gradually instead of always
    /// being flattened to a blurry 1× canvas.
    static let maximumFullPagePixelCount: CGFloat = 20_000_000
    static let pageBackgroundColorScript = #"""
    (function() {
        function usable(color) {
            if (!color || color === 'transparent') return null;
            var compact = String(color).replace(/\s+/g, '');
            if (compact === 'rgba(0,0,0,0)') return null;
            return color;
        }
        var bodyColor = document.body ? usable(getComputedStyle(document.body).backgroundColor) : null;
        var rootColor = document.documentElement
            ? usable(getComputedStyle(document.documentElement).backgroundColor)
            : null;
        return bodyColor || rootColor || 'rgb(255, 255, 255)';
    })();
    """#
    static let resourcePreparationScript = #"""
    const originalX = window.scrollX;
    const originalY = window.scrollY;
    const viewport = Math.max(window.innerHeight || 0, 1);
    const documentHeight = Math.max(
        document.documentElement ? document.documentElement.scrollHeight : 0,
        document.body ? document.body.scrollHeight : 0,
        viewport
    );
    const limit = Math.min(documentHeight, maximumHeight);
    const step = Math.max(viewport * 0.8, 320);
    const pause = (milliseconds) => new Promise(resolve => setTimeout(resolve, milliseconds));

    // Visit the capture range so intersection observers and native lazy-loading
    // have a chance to request off-screen images before the snapshot is taken.
    for (let y = 0; y < limit; y += step) {
        window.scrollTo(originalX, y);
        await pause(90);
    }
    window.scrollTo(originalX, Math.max(0, limit - viewport));
    await pause(160);

    const imageTasks = Array.from(document.images).slice(0, 240).map(image => {
        if (image.complete) {
            return typeof image.decode === 'function' ? image.decode().catch(() => {}) : Promise.resolve();
        }
        return new Promise(resolve => {
            const finish = () => resolve();
            image.addEventListener('load', finish, { once: true });
            image.addEventListener('error', finish, { once: true });
        });
    });
    const resourcesReady = Promise.all(imageTasks);
    const fontsReady = document.fonts && document.fonts.ready
        ? document.fonts.ready.catch(() => {})
        : Promise.resolve();
    await Promise.race([
        Promise.all([resourcesReady, fontsReady]),
        pause(2800)
    ]);

    window.scrollTo(originalX, originalY);
    await new Promise(resolve => {
        // A page can stop producing animation frames while timers still run.
        // Keep capture responsive instead of waiting indefinitely for a frame.
        const timer = setTimeout(resolve, 250);
        requestAnimationFrame(() => requestAnimationFrame(() => {
            clearTimeout(timer);
            resolve();
        }));
    });
    return { imageCount: imageTasks.length, documentHeight: documentHeight };
    """#

    static func capture(_ mode: WebPageCaptureMode, from webView: WKWebView?,
                        isCurrentDocument: () -> Bool = { true },
                        onProgress: ((Int, Int) -> Void)? = nil) async throws -> WebPageCaptureResult {
        guard let webView else { throw WebPageCaptureError.unavailable }
        let bounds = captureBounds(for: webView.bounds)
        guard bounds.width > 1, bounds.height > 1 else { throw WebPageCaptureError.emptyPage }
        webView.layoutIfNeeded()

        switch mode {
        case .viewport:
            let image = try await captureRenderedViewport(webView, rect: bounds, isCurrentDocument: isCurrentDocument)
            return WebPageCaptureResult(image: image, mode: mode, wasHeightLimited: false)
        case .fullPage:
            await waitForRenderingCycle(in: webView)
            await prepareResourcesForCapture(
                in: webView,
                maximumHeight: maximumFullPageHeight
            )
            let contentSize = webView.scrollView.contentSize
            let contentWidth = max(contentSize.width, bounds.width)
            let contentHeight = max(contentSize.height, bounds.height)
            let captureWidth = fullPageCaptureWidth(
                contentWidth: contentWidth,
                viewportWidth: bounds.width
            )
            let captureHeight = fullPageCaptureHeight(contentHeight: contentHeight, viewportHeight: bounds.height)
            let image = try await captureFullPage(
                webView,
                bounds: bounds,
                contentSize: contentSize,
                captureSize: CGSize(width: captureWidth, height: captureHeight),
                onProgress: onProgress
            )
            return WebPageCaptureResult(
                image: image,
                mode: mode,
                wasHeightLimited: contentHeight > captureHeight + 1
            )
        }
    }

    static func captureViewport(
        _ webView: WKWebView,
        configuration: WKSnapshotConfiguration,
        waitsForPageRendering: Bool = true,
        timeout: Duration? = nil
    ) async throws -> UIImage {
        func capture() async throws -> UIImage {
            if waitsForPageRendering { await waitForRenderingCycle(in: webView) }
            return try await snapshot(webView, configuration: configuration, timeout: timeout)
        }
        if #available(iOS 26.0, *) {
            let topEdge = webView.scrollView.topEdgeEffect
            let wasHidden = topEdge.isHidden
            topEdge.isHidden = true
            defer { topEdge.isHidden = wasHidden }
            return try await capture()
        }
        return try await capture()
    }

    static func captureRenderedViewport(
        _ webView: WKWebView,
        rect: CGRect,
        isCurrentDocument: () -> Bool = { true }
    ) async throws -> UIImage {
        guard webView.window != nil, isCurrentDocument() else { throw WebPageCaptureError.unavailable }
        let url = webView.url
        // A timed-out WebKit snapshot can still have a fully rendered view on screen.
        let rendered = try? await captureViewport(webView, configuration: snapshotConfiguration(for: rect),
            waitsForPageRendering: false, timeout: .seconds(3))
        guard !Task.isCancelled, webView.window != nil, webView.url == url, isCurrentDocument() else {
            throw WebPageCaptureError.unavailable
        }
        let sample = rendered.map { pagePixels($0) } ?? .empty
        if let rendered, sample == .content { return rendered }

        // A nearly blank frame can include a scroll indicator or just the page
        // background. Draw only the WebView, excluding browser controls and dialogs.
        if let visible = drawVisibleRect(rect, from: webView, afterScreenUpdates: true) {
            if sample == .empty || pagePixels(visible) == .content { return visible }
        }
        if let rendered, sample == .solid { return rendered }
        throw WebPageCaptureError.captureFailed
    }

    nonisolated static func containsPagePixels(_ image: UIImage) -> Bool {
        pagePixels(image) != .empty
    }

    // A tiny spinner in the middle of an otherwise flat canvas is a loading
    // frame. Keep this heuristic local to tab covers, never user screenshots.
    nonisolated static func containsTabContent(_ image: UIImage) -> Bool {
        pagePixels(image, ignoreIndicator: true) == .content
    }

    private enum PagePixels { case empty, solid, content }

    nonisolated private static func pagePixels(_ image: UIImage, ignoreIndicator: Bool = false) -> PagePixels {
        guard let source = image.cgImage else { return .empty }
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        return pixels.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: side, height: side,
                    bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .empty }
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
            // Ignore the outer sample ring when looking for detail. A single
            // edge or isolated speck is not enough to confirm the page rendered.
            let reference = (side + 1) * 4
            var colored = 0, different = 0
            for y in 1..<(side - 1) {
                for x in 1..<(side - 1) {
                    if ignoreIndicator && (11...20).contains(x) && (13...18).contains(y) { continue }
                    let i = (y * side + x) * 4
                    if min(storage[i], storage[i + 1], storage[i + 2]) < 249 { colored += 1 }
                    if abs(Int(storage[i]) - Int(storage[reference])) > 6 ||
                        abs(Int(storage[i + 1]) - Int(storage[reference + 1])) > 6 ||
                        abs(Int(storage[i + 2]) - Int(storage[reference + 2])) > 6 {
                        different += 1
                    }
                    if colored >= 2 && different >= 2 { return .content }
                }
            }
            return colored >= 2 ? .solid : .empty
        }
    }

    static func drawVisibleRect(_ rect: CGRect, from webView: WKWebView, afterScreenUpdates: Bool = false) -> UIImage? {
        guard webView.window != nil else { return nil }
        var drewPage = false
        let image = UIGraphicsImageRenderer(size: rect.size).image { context in
            context.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
            drewPage = webView.drawHierarchy(in: webView.bounds, afterScreenUpdates: afterScreenUpdates)
        }
        return drewPage && containsPagePixels(image) ? image : nil
    }

    static func snapshot(
        _ webView: WKWebView,
        configuration: WKSnapshotConfiguration,
        timeout: Duration? = nil
    ) async throws -> UIImage {
        try await withCheckedThrowingContinuation { continuation in
            var timedOut = false
            let deadline = timeout.map { duration in
                Task { @MainActor in
                    do { try await Task.sleep(for: duration) } catch { return }
                    timedOut = true
                    continuation.resume(throwing: WebPageCaptureError.timedOut)
                }
            }
            webView.takeSnapshot(with: configuration) { image, error in
                guard !timedOut else { return }
                deadline?.cancel()
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? WebPageCaptureError.captureFailed)
                }
            }
        }
    }

    private static func captureFullPage(
        _ webView: WKWebView,
        bounds: CGRect,
        contentSize: CGSize,
        captureSize: CGSize,
        onProgress: ((Int, Int) -> Void)?
    ) async throws -> UIImage {
        let originalOffset = webView.scrollView.contentOffset
        let maximumOffsetX = max(0, contentSize.width - bounds.width)
        let maximumOffsetY = max(0, contentSize.height - bounds.height)
        let pageBackground = await pageBackgroundColor(in: webView)
        let captureScale = fullPageCaptureScale(
            width: captureSize.width,
            height: captureSize.height,
            displayScale: webView.traitCollection.displayScale
        )
        let pixelWidth = max(Int(ceil(captureSize.width * captureScale)), 1)
        let pixelHeight = max(Int(ceil(captureSize.height * captureScale)), 1)
        guard let canvas = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw WebPageCaptureError.captureFailed
        }

        // Make the bitmap context use UIKit's point-based, top-left coordinate
        // system so each tile can be drawn immediately and then released.
        canvas.translateBy(x: 0, y: CGFloat(pixelHeight))
        canvas.scaleBy(x: captureScale, y: -captureScale)
        canvas.setFillColor(pageBackground.cgColor)
        canvas.fill(CGRect(origin: .zero, size: captureSize))
        canvas.interpolationQuality = .high

        let horizontalTiles = tileSpans(
            totalLength: captureSize.width,
            viewportLength: bounds.width,
            maximumContentOffset: maximumOffsetX
        )
        let verticalTiles = tileSpans(
            totalLength: captureSize.height,
            viewportLength: bounds.height,
            maximumContentOffset: maximumOffsetY
        )
        var renderedTileCount = 0
        let totalTileCount = horizontalTiles.count * verticalTiles.count
        onProgress?(0, totalTileCount)

        do {
            for horizontalTile in horizontalTiles {
                for verticalTile in verticalTiles {
                    try Task.checkCancellation()
                    webView.scrollView.setContentOffset(
                        CGPoint(
                            x: horizontalTile.contentOffset,
                            y: verticalTile.contentOffset
                        ),
                        animated: false
                    )
                    webView.layoutIfNeeded()
                    try? await Task.sleep(nanoseconds: 130_000_000)

                    let configuration = snapshotConfiguration(for: bounds)
                    let image = try await snapshot(webView, configuration: configuration)
                    let destinationRect = CGRect(
                        x: horizontalTile.destinationOrigin,
                        y: verticalTile.destinationOrigin,
                        width: horizontalTile.length,
                        height: verticalTile.length
                    )

                    canvas.saveGState()
                    canvas.clip(to: destinationRect)
                    UIGraphicsPushContext(canvas)
                    image.draw(
                        in: CGRect(
                            x: horizontalTile.destinationOrigin - horizontalTile.sourceOrigin,
                            y: verticalTile.destinationOrigin - verticalTile.sourceOrigin,
                            width: bounds.width,
                            height: bounds.height
                        )
                    )
                    UIGraphicsPopContext()
                    canvas.restoreGState()
                    renderedTileCount += 1
                    onProgress?(renderedTileCount, totalTileCount)
                }
            }
        } catch {
            webView.scrollView.setContentOffset(originalOffset, animated: false)
            throw error
        }

        webView.scrollView.setContentOffset(originalOffset, animated: false)
        webView.layoutIfNeeded()
        guard renderedTileCount > 0, let cgImage = canvas.makeImage() else {
            throw WebPageCaptureError.captureFailed
        }
        return UIImage(cgImage: cgImage, scale: captureScale, orientation: .up)
    }

    static func fullPageCaptureHeight(contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        min(max(contentHeight, viewportHeight), maximumFullPageHeight)
    }

    static func fullPageCaptureWidth(contentWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
        min(max(contentWidth, viewportWidth), maximumFullPageWidth)
    }

    static func fullPageCaptureScale(
        width: CGFloat,
        height: CGFloat,
        displayScale: CGFloat
    ) -> CGFloat {
        guard width > 0, height > 0 else { return 1 }
        let pixelBudgetScale = sqrt(maximumFullPagePixelCount / (width * height))
        return max(0.5, min(max(displayScale, 1), 3, pixelBudgetScale))
    }

    static func captureBounds(for bounds: CGRect) -> CGRect {
        CGRect(
            origin: .zero,
            size: CGSize(width: max(bounds.width, 0), height: max(bounds.height, 0))
        )
    }

    /// `snapshotWidth` is measured in points. Setting it to the WebView width
    /// makes WebKit return the complete viewport deterministically without
    /// accidentally multiplying the logical width by the display scale.
    static func snapshotConfiguration(for bounds: CGRect) -> WKSnapshotConfiguration {
        let rect = captureBounds(for: bounds)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.snapshotWidth = NSNumber(value: Double(rect.width))
        configuration.afterScreenUpdates = true
        return configuration
    }

    struct TileSpan: Equatable {
        let destinationOrigin: CGFloat
        let contentOffset: CGFloat
        let sourceOrigin: CGFloat
        let length: CGFloat
    }

    static func tileSpans(
        totalLength: CGFloat,
        viewportLength: CGFloat,
        maximumContentOffset: CGFloat
    ) -> [TileSpan] {
        guard totalLength > 0, viewportLength > 0 else { return [] }
        var result: [TileSpan] = []
        var destination: CGFloat = 0
        let maximumOffset = max(maximumContentOffset, 0)

        while destination < totalLength - 0.5 {
            let offset = min(destination, maximumOffset)
            let source = max(destination - offset, 0)
            let length = min(viewportLength - source, totalLength - destination)
            guard length > 0.5 else { break }
            result.append(
                TileSpan(
                    destinationOrigin: destination,
                    contentOffset: offset,
                    sourceOrigin: source,
                    length: length
                )
            )
            destination += length
        }
        return result
    }

    static func colorFromComputedCSS(_ value: String?) -> UIColor? {
        guard let value else { return nil }
        let components = value
            .components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .filter { !$0.isEmpty }
            .compactMap(Double.init)
        guard components.count >= 3 else { return nil }
        let alpha = components.count >= 4 ? components[3] : 1
        return UIColor(
            red: min(max(components[0] / 255, 0), 1),
            green: min(max(components[1] / 255, 0), 1),
            blue: min(max(components[2] / 255, 0), 1),
            alpha: min(max(alpha, 0), 1)
        )
    }

    private static func pageBackgroundColor(in webView: WKWebView) async -> UIColor {
        let value = try? await webView.evaluateCompatibleJavaScript(pageBackgroundColorScript)
        return colorFromComputedCSS(value as? String) ?? .white
    }

    static func prepareResourcesForCapture(
        in webView: WKWebView,
        maximumHeight: CGFloat
    ) async {
        _ = try? await webView.callAsyncJavaScript(
            resourcePreparationScript,
            arguments: ["maximumHeight": Double(max(maximumHeight, 1))],
            in: nil,
            contentWorld: .page
        )
    }

    private static func waitForRenderingCycle(in webView: WKWebView) async {
        let script = #"""
        await new Promise(resolve => {
            // A page can stop producing animation frames while timers still run.
            // Keep capture responsive instead of waiting indefinitely for a frame.
            const timer = setTimeout(resolve, 250);
            requestAnimationFrame(() => requestAnimationFrame(() => {
                clearTimeout(timer);
                resolve();
            }));
        });
        return true;
        """#
        _ = try? await webView.callAsyncJavaScript(
            script,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
    }

    static func saveToPhotoLibrary(_ image: UIImage) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(
                domain: "Soulo.WebPageCapture",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: LanguageManager.shared.localizedString("web_capture_photo_permission")]
            )
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }
    }
}

@MainActor
enum WebPagePDFService {
    static let pageAspectRatio: CGFloat = 297 / 210
    static let maximumPageCount = 200
    static let maximumPageWidth = WebPageCaptureService.maximumFullPageWidth

    static func export(
        from webView: WKWebView?,
        title: String,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws -> WebPagePDFResult {
        guard let webView else { throw WebPageCaptureError.unavailable }
        let bounds = WebPageCaptureService.captureBounds(for: webView.bounds)
        guard bounds.width > 1, bounds.height > 1 else { throw WebPageCaptureError.emptyPage }

        webView.layoutIfNeeded()
        let initialContentWidth = max(webView.scrollView.contentSize.width, bounds.width)
        await WebPageCaptureService.prepareResourcesForCapture(
            in: webView,
            maximumHeight: maximumPreparedContentHeight(pageWidth: initialContentWidth)
        )

        let contentSize = webView.scrollView.contentSize
        let layout = pageLayout(
            contentSize: contentSize,
            viewportSize: bounds.size
        )
        guard !layout.rects.isEmpty else { throw WebPageCaptureError.emptyPage }

        let output = PDFDocument()
        output.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: title,
            PDFDocumentAttribute.creatorAttribute: "Soulo",
            PDFDocumentAttribute.producerAttribute: "Soulo WebKit PDF"
        ]

        onProgress?(0, layout.rects.count)
        for rect in layout.rects {
            try Task.checkCancellation()
            let configuration = WKPDFConfiguration()
            configuration.rect = rect
            if #available(iOS 17.0, *) {
                configuration.allowTransparentBackground = false
            }
            let data = try await webView.pdf(configuration: configuration)
            guard let pageDocument = PDFDocument(data: data),
                  let page = pageDocument.page(at: 0),
                  let copiedPage = page.copy() as? PDFPage else {
                throw WebPageCaptureError.captureFailed
            }
            output.insert(copiedPage, at: output.pageCount)
            onProgress?(output.pageCount, layout.rects.count)
        }

        guard output.pageCount == layout.rects.count,
              let data = output.dataRepresentation(),
              !data.isEmpty else {
            throw WebPageCaptureError.captureFailed
        }

        let fallbackTitle = webView.url?.host ?? "Web Page"
        let fileName = DownloadFilenameSanitizer.sanitize(
            title,
            fallbackBaseName: fallbackTitle,
            preferredExtension: "pdf"
        )
        return WebPagePDFResult(
            data: data,
            fileName: fileName,
            pageCount: output.pageCount,
            wasPageLimited: layout.wasLimited
        )
    }

    struct PageLayout: Equatable {
        let rects: [CGRect]
        let wasLimited: Bool
    }

    static func pageLayout(
        contentSize: CGSize,
        viewportSize: CGSize
    ) -> PageLayout {
        let pageWidth = min(max(max(contentSize.width, viewportSize.width), 1), maximumPageWidth)
        let pageHeight = max(pageWidth * pageAspectRatio, 1)
        let contentHeight = max(max(contentSize.height, viewportSize.height), 1)
        let requiredPageCount = max(Int(ceil(contentHeight / pageHeight)), 1)
        let pageCount = min(requiredPageCount, maximumPageCount)
        let rects = (0..<pageCount).map { index in
            CGRect(
                x: 0,
                y: CGFloat(index) * pageHeight,
                width: pageWidth,
                height: pageHeight
            )
        }
        return PageLayout(rects: rects, wasLimited: requiredPageCount > pageCount)
    }

    private static func maximumPreparedContentHeight(pageWidth: CGFloat) -> CGFloat {
        let width = min(max(pageWidth, 1), maximumPageWidth)
        return width * pageAspectRatio * CGFloat(maximumPageCount)
    }
}

struct WebPageCapturePreview: View {
    let result: WebPageCaptureResult

    @Environment(\.dismiss) private var dismiss
    @State private var showShareSheet = false
    @State private var isSaving = false
    @State private var saveNotice: String?
    @State private var saveError: String?
    @State private var saveSucceeded = false

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView(.vertical) {
                    let size = previewSize(in: proxy.size)
                    VStack(spacing: 12) {
                        if result.wasHeightLimited {
                            Label(
                                LanguageManager.shared.localizedString("web_capture_height_limited"),
                                systemImage: "scissors"
                            )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Label(
                            LanguageManager.shared.localizedString("web_capture_live_text_hint"),
                            systemImage: "text.viewfinder"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        LiveTextCaptureImage(image: result.image)
                            .frame(width: size.width, height: size.height)
                            .background(Color.white)
                            .overlay {
                                Rectangle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                            }
                            .shadow(color: .black.opacity(0.12), radius: 12, y: 5)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(16)
                }
            }
            .background(Color(uiColor: .secondarySystemBackground).ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) { captureActions }
            .navigationTitle(LanguageManager.shared.localizedString(result.mode.titleKey))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(LanguageManager.shared.localizedString("done")) { dismiss() }
                }
            }
            .overlay {
                if isSaving {
                    ProgressView()
                        .padding(22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .statusNotice($saveNotice)
            .alert(
                LanguageManager.shared.localizedString("save_failed"),
                isPresented: Binding(
                    get: { saveError != nil },
                    set: { if !$0 { saveError = nil } }
                )
            ) {
                Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .sheet(isPresented: $showShareSheet) {
                CaptureShareSheet(items: [result.image])
            }
        }
    }

    private var captureActions: some View {
        AdaptiveActionRow(spacing: 8) {
            Button {
                saveImage()
            } label: {
                Label(
                    LanguageManager.shared.localizedString("web_capture_save"),
                    systemImage: saveSucceeded ? "checkmark.circle.fill" : "square.and.arrow.down"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(CompactActionButtonStyle(prominent: true, fillsHeight: true))
            .disabled(isSaving || saveSucceeded)

            Button {
                showShareSheet = true
            } label: {
                Label(LanguageManager.shared.localizedString("share"), systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CompactActionButtonStyle(fillsHeight: true))
        }
        .pageActionFooter()
    }

    private func previewSize(in availableSize: CGSize) -> CGSize {
        let maximumWidth = max(availableSize.width - 32, 1)
        let aspectRatio = result.image.size.height / max(result.image.size.width, 1)
        let width: CGFloat
        if result.mode == .viewport {
            // Fit against the sheet's actual content area rather than the
            // device screen. This keeps every edge visible in compact sheets,
            // split view, landscape, and devices with horizontal safe areas.
            let maximumHeight = max(availableSize.height - 96, 220)
            width = min(result.image.size.width, maximumWidth, maximumHeight / max(aspectRatio, 0.01))
        } else {
            // Long captures remain vertically scrollable and always scale the
            // complete bitmap width into the actual presentation container.
            width = min(result.image.size.width, maximumWidth)
        }
        return CGSize(width: width, height: width * aspectRatio)
    }

    private func saveImage() {
        guard !isSaving else { return }
        isSaving = true
        Task { @MainActor in
            do {
                try await WebPageCaptureService.saveToPhotoLibrary(result.image)
                saveSucceeded = true
                saveNotice = LanguageManager.shared.localizedString("web_capture_saved_desc")
                HapticsManager.success()
            } catch {
                saveSucceeded = false
                saveError = error.localizedDescription
                HapticsManager.error()
            }
            isSaving = false
        }
    }
}

struct WebPagePDFPreview: View {
    let result: WebPagePDFResult

    @Environment(\.dismiss) private var dismiss
    @State private var showExporter = false
    @State private var showShareSheet = false
    @State private var shareURL: URL?
    @State private var shareDirectory: URL?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    if result.wasPageLimited {
                        Label(
                            LanguageManager.shared.localizedString("web_capture_pdf_limited"),
                            systemImage: "doc.badge.ellipsis"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.1))
                    }

                    PDFDocumentView(data: result.data)
                        .background(Color(uiColor: .secondarySystemBackground))

                    pdfActions(bottomSafeArea: geometry.safeAreaInsets.bottom)
                }
                .ignoresSafeArea(.container, edges: .bottom)
                .navigationTitle(LanguageManager.shared.localizedString("web_capture_pdf"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(LanguageManager.shared.localizedString("done")) { dismiss() }
                    }
                }
                .fileExporter(
                    isPresented: $showExporter,
                    document: WebPagePDFDocument(data: result.data),
                    contentType: .pdf,
                    defaultFilename: result.fileName
                ) { exportResult in
                    if case let .failure(error) = exportResult {
                        errorMessage = error.localizedDescription
                    }
                }
                .sheet(isPresented: $showShareSheet) {
                    if let shareURL {
                        CaptureShareSheet(items: [shareURL])
                    }
                }
                .alert(
                    LanguageManager.shared.localizedString("save_failed"),
                    isPresented: Binding(
                        get: { errorMessage != nil },
                        set: { if !$0 { errorMessage = nil } }
                    )
                ) {
                    Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
                } message: {
                    Text(errorMessage ?? "")
                }
                .onDisappear(perform: removeTemporaryShareFile)

            }
        }
    }

    private func pdfActions(bottomSafeArea: CGFloat) -> some View {
        AdaptiveActionRow(spacing: 12) {
            Button {
                showExporter = true
            } label: {
                Label(LanguageManager.shared.localizedString("save"), systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CompactActionButtonStyle(prominent: true, fillsHeight: true))

            Button(action: sharePDF) {
                Label(LanguageManager.shared.localizedString("share"), systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CompactActionButtonStyle(fillsHeight: true))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, CaptureActionLayout.verticalPadding(bottomSafeArea: bottomSafeArea))
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private func sharePDF() {
        do {
            removeTemporaryShareFile()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("Soulo-PDF-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let url = directory.appendingPathComponent(result.fileName)
            try result.data.write(to: url, options: .atomic)
            shareDirectory = directory
            shareURL = url
            showShareSheet = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeTemporaryShareFile() {
        if let shareDirectory {
            try? FileManager.default.removeItem(at: shareDirectory)
        }
        shareDirectory = nil
        shareURL = nil
    }
}

private struct PDFDocumentView: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.backgroundColor = .secondarySystemBackground
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        // The preview data is immutable for the lifetime of this sheet. Avoid
        // reserializing a potentially large PDF during unrelated SwiftUI updates.
    }
}

private struct LiveTextCaptureImage: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIImageView {
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = true

        let interaction = ImageAnalysisInteraction()
        interaction.preferredInteractionTypes = .automatic
        imageView.addInteraction(interaction)
        context.coordinator.interaction = interaction
        context.coordinator.analyze(image)
        return imageView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ imageView: UIImageView, context: Context) {
        guard imageView.image !== image else { return }
        imageView.image = image
        context.coordinator.analyze(image)
    }

    final class Coordinator {
        weak var interaction: ImageAnalysisInteraction?
        private var analysisTask: Task<Void, Never>?

        deinit {
            analysisTask?.cancel()
        }

        func analyze(_ image: UIImage) {
            analysisTask?.cancel()
            analysisTask = Task { @MainActor [weak self] in
                guard ImageAnalyzer.isSupported else { return }
                let configuration = ImageAnalyzer.Configuration([.text])
                guard let analysis = try? await ImageAnalyzer().analyze(
                    image,
                    orientation: image.imageOrientation,
                    configuration: configuration
                ), !Task.isCancelled else { return }
                self?.interaction?.analysis = analysis
            }
        }
    }
}

private struct CaptureShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
