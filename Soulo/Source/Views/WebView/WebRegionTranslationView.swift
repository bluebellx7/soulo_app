import SwiftUI
import Translation
import WebKit

struct WebTranslationSelection: Equatable {
    let points: [CGPoint]
    let viewport: CGSize
    let bounds: CGRect

    // UIKit points use one scale for both axes. WebKit's visible height can also
    // change with browser chrome independently of the page scale.
    var viewportRelativePoints: [[String: CGFloat]] {
        points.map { ["x": $0.x / viewport.width, "y": $0.y / viewport.width] }
    }

    var viewportRelativeBounds: [String: CGFloat] {
        ["x": bounds.minX / viewport.width, "y": bounds.minY / viewport.width,
         "width": bounds.width / viewport.width, "height": bounds.height / viewport.width]
    }

    init?(points: [CGPoint], viewport: CGSize) {
        guard points.count >= 3, viewport.width > 0, viewport.height > 0 else { return nil }
        let clipped = points.map { CGPoint(x: min(max(0, $0.x), viewport.width), y: min(max(0, $0.y), viewport.height)) }
        let path = Self.path(clipped)
        let bounds = path.boundingRect
        // Reject taps and lines before submitting any work to Vision.
        let area = zip(clipped, clipped.dropFirst() + [clipped[0]]).reduce(CGFloat.zero) { sum, edge in
            sum + edge.0.x * edge.1.y - edge.0.y * edge.1.x
        }
        guard bounds.width >= 16, bounds.height >= 16, abs(area) >= 256 else { return nil }
        self.points = clipped
        self.viewport = viewport
        self.bounds = bounds
    }

    static func path(_ points: [CGPoint]) -> Path {
        Path { path in
            guard !points.isEmpty else { return }
            path.addLines(points)
            path.closeSubpath()
        }
    }

    func maskedImage(_ image: UIImage) -> CGImage? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        let output = CGRect(origin: .zero, size: image.size)
        let scaled = points.map { point in
            CGPoint(x: (point.x - bounds.minX) / bounds.width * output.width,
                    y: (point.y - bounds.minY) / bounds.height * output.height)
        }
        return UIGraphicsImageRenderer(size: output.size, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(output)
            renderer.cgContext.addPath(Self.path(scaled).cgPath)
            renderer.cgContext.clip(using: .evenOdd)
            image.draw(in: output)
        }.cgImage
    }
}

@MainActor
enum WebRegionTranslationBridge {
    static func capture(_ selection: WebTranslationSelection, from webView: WKWebView) async throws -> UIImage {
        let scaleX = webView.bounds.width / selection.viewport.width
        let scaleY = webView.bounds.height / selection.viewport.height
        let rect = selection.bounds.applying(CGAffineTransform(scaleX: scaleX, y: scaleY))
        guard !rect.isEmpty else { throw WebPageTranslationError.unavailable }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.snapshotWidth = NSNumber(value: Double(rect.width))
        configuration.afterScreenUpdates = true
        return try await WebPageCaptureService.captureViewport(webView, configuration: configuration,
                                                              waitsForPageRendering: false, timeout: .seconds(3))
    }

    static func text(in selection: WebTranslationSelection, id: String, from webView: WKWebView,
                     pageURL: URL) async throws -> PageTranslationSnapshot {
        let result = try await webView.callAsyncJavaScript(#"""
            if (pageURL !== location.href) return null;
            const viewport = window.visualViewport;
            const scale = viewport?.width || innerWidth;
            const polygon = points.map(p => ({
                x: p.x * scale + (viewport?.offsetLeft || 0),
                y: p.y * scale + (viewport?.offsetTop || 0)
            }));
            const bounds = {
                left: Math.min(...polygon.map(p => p.x)), right: Math.max(...polygon.map(p => p.x)),
                top: Math.min(...polygon.map(p => p.y)), bottom: Math.max(...polygon.map(p => p.y))
            };
            const intersects = rect => rect.width > 0 && rect.height > 0 &&
                rect.right > bounds.left && rect.left < bounds.right &&
                rect.bottom > bounds.top && rect.top < bounds.bottom;
            function contains(x, y) {
                let inside = false;
                for (let i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
                    const a = polygon[i], b = polygon[j];
                    if ((a.y > y) !== (b.y > y) && x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x) {
                        inside = !inside;
                    }
                }
                return inside;
            }

            const root = document.body || document.documentElement;
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            const range = document.createRange();
            const segmenter = typeof Intl.Segmenter === 'function'
                ? new Intl.Segmenter(undefined, { granularity: 'word' }) : null;
            const groups = [];
            const fragments = [];
            let scanned = 0, total = 0, node;
            while (scanned < limits.scanned && fragments.length < limits.fragments && (node = walker.nextNode())) {
                scanned++;
                const parent = node.parentElement;
                const captured = node.nodeValue;
                if (!parent || parent.isContentEditable || parent.closest(blocked) ||
                    !captured.trim() || captured.length > limits.fragmentLength) continue;
                range.selectNodeContents(node);
                if (!intersects(range.getBoundingClientRect())) continue;
                const style = getComputedStyle(parent);
                if (style.visibility !== 'visible' || Number(style.opacity) === 0) continue;

                const segments = segmenter ? segmenter.segment(captured)
                    : Array.from(captured.matchAll(/\S+/gu), match => ({ segment: match[0], index: match.index }));
                const ranges = [];
                for (const { segment, index } of segments) {
                    if (!segment.trim()) continue;
                    const end = index + segment.length;
                    range.setStart(node, index);
                    range.setEnd(node, end);
                    const rects = Array.from(range.getClientRects()).filter(rect => rect.width > 0 && rect.height > 0);
                    if (!rects.length || !rects.every(rect => {
                        const x = (rect.left + rect.right) / 2, y = (rect.top + rect.bottom) / 2;
                        return intersects(rect) && contains(x, y) && parent.contains(document.elementFromPoint(x, y));
                    })) continue;
                    const previous = ranges[ranges.length - 1];
                    if (previous && !captured.slice(previous.end, index).trim()) previous.end = end;
                    else ranges.push({ start: index, end });
                }

                const selected = [];
                for (const part of ranges) {
                    const text = captured.slice(part.start, part.end);
                    if (!/\p{L}/u.test(text) || fragments.length === limits.fragments ||
                        total + text.length > limits.characters) continue;
                    const fragmentID = id + '-text-' + fragments.length;
                    fragments.push({ id: fragmentID, text });
                    selected.push({ ...part, id: fragmentID });
                    total += text.length;
                }
                if (selected.length) groups.push({ node, captured, ranges: selected });
            }

            let registry = window.__souloPageTranslation;
            if (registry?.url !== pageURL) {
                registry = window.__souloPageTranslation = { token: id, url: pageURL, entries: {} };
            }
            if (groups.length) {
                registry.regionTextRequests ??= Object.create(null);
                registry.regionTextRequests[id] = groups;
            }
            return { token: registry.token, url: pageURL, declaredLanguage: document.documentElement?.lang, fragments };
            """#, arguments: [
                "points": selection.viewportRelativePoints, "id": id, "pageURL": pageURL.absoluteString,
                "blocked": WebPageTranslationBridge.blockedTextSelector,
                "limits": [
                    "scanned": WebPageTranslationBridge.maximumScannedNodeCount,
                    "fragments": WebPageTranslationBridge.maximumNodeCount,
                    "fragmentLength": WebPageTranslationBridge.maximumFragmentLength,
                    "characters": WebPageTranslationBridge.maximumCharacterCount
                ]
            ], in: nil, contentWorld: .page)
        var snapshot = try WebPageTranslationBridge.decodeSnapshot(result, allowEmpty: true)
        if !snapshot.fragments.isEmpty { snapshot.regionTextRequestID = id }
        return snapshot
    }

    static func anchor(_ selection: WebTranslationSelection, id: String, in webView: WKWebView,
                       pageURL: URL) async throws -> PageTranslationSnapshot {
        let result = try await webView.callAsyncJavaScript(#"""
            if (pageURL !== location.href) return null;
            const viewport = window.visualViewport;
            const scale = viewport?.width || innerWidth;
            const left = (viewport?.offsetLeft || 0) + rect.x * scale;
            const top = (viewport?.offsetTop || 0) + rect.y * scale;
            const width = rect.width * scale, height = rect.height * scale;
            const x = left + width / 2, y = top + height / 2;
            const containsSelection = box => box.width > 0 && box.height > 0 &&
                left >= box.left - 1 && top >= box.top - 1 &&
                left + width <= box.right + 1 && top + height <= box.bottom + 1;
            let anchor = document.elementsFromPoint(x, y).find(element =>
                element.matches('img,canvas,svg') && containsSelection(element.getBoundingClientRect()));
            if (!anchor) {
                let element = document.elementFromPoint(x, y);
                while (element && element !== document.body && element !== document.documentElement) {
                    if (containsSelection(element.getBoundingClientRect())) { anchor = element; break; }
                    element = element.parentElement;
                }
            }
            const box = anchor?.getBoundingClientRect();
            const region = box ? { x: (left - box.left) / box.width, y: (top - box.top) / box.height,
                width: width / box.width, height: height / box.height }
                : { x: left + scrollX, y: top + scrollY, width, height };
            let registry = window.__souloPageTranslation;
            if (registry?.url !== pageURL) {
                registry = window.__souloPageTranslation = { token: id, url: pageURL, entries: {} };
            }
            registry.regionAnchors ??= Object.create(null);
            registry.regionAnchors[id] = { anchor, region, url: anchor?.currentSrc };
            return { token: registry.token, declaredLanguage: document.documentElement.lang };
            """#, arguments: ["rect": selection.viewportRelativeBounds, "id": id, "pageURL": pageURL.absoluteString],
            in: nil, contentWorld: .page)
        guard let result = result as? [String: String], let token = result["token"] else {
            throw WebPageTranslationError.stalePage
        }
        return PageTranslationSnapshot(token: token, pageURL: pageURL.absoluteString, fragments: [], wasLimited: false,
                                       declaredLanguage: result["declaredLanguage"])
    }

    static func discardSelection(_ id: String, snapshot: PageTranslationSnapshot, from webView: WKWebView) async {
        _ = try? await webView.callAsyncJavaScript("""
            const registry = window.__souloPageTranslation;
            if (registry?.token !== token) return;
            delete registry.regionTextRequests?.[id];
            delete registry.regionAnchors?.[id];
            registry.refreshImageTranslationPositions?.();
            """, arguments: ["token": snapshot.token, "id": id], in: nil, contentWorld: .page)
    }
}

@available(iOS 18.0, *)
struct WebRegionTranslationView: View {
    @ObservedObject var viewModel: WebViewModel
    let request: WebRegionTranslationRequest

    @State private var points: [CGPoint] = []
    @State private var selection: WebTranslationSelection?
    @State private var isCapturing = false
    @State private var snapshot: PageTranslationSnapshot?
    @State private var configuration: TranslationSession.Configuration?
    @State private var sourceTargets: [WebTranslationTarget] = []
    @State private var sourceID = ""
    @State private var choosingSource = false

    private var anchorID: String { request.id.uuidString }

    var body: some View {
        GeometryReader { geometry in
            if selection == nil || isCapturing {
                let lasso = WebTranslationSelection.path(points)
                ZStack(alignment: .top) {
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: geometry.size))
                        path.addPath(lasso)
                    }
                    .fill(.black.opacity(0.26), style: FillStyle(eoFill: true))
                    .overlay { lasso.stroke(.white, style: StrokeStyle(lineWidth: 2, lineJoin: .round)) }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard selection == nil else { return }
                            if points.isEmpty { points.append(value.startLocation) }
                            if let last = points.last, hypot(last.x - value.location.x, last.y - value.location.y) < 2 { return }
                            if points.count < 1_000 { points.append(value.location) }
                        }
                        .onEnded { value in
                            guard selection == nil else { return }
                            points.append(value.location)
                            guard let region = WebTranslationSelection(points: points, viewport: geometry.size) else {
                                points.removeAll()
                                return
                            }
                            isCapturing = true
                            selection = region
                        })
                    controls
                }
            } else if !choosingSource {
                controls.frame(maxWidth: .infinity)
            }
        }
        .task(id: selection) {
            if let selection { await prepare(selection) }
        }
        .translationTask(configuration) { session in
            await translate(using: session)
        }
        .sheet(isPresented: $choosingSource, onDismiss: sourcePickerDismissed) {
            NavigationStack {
                TranslationLanguagePicker(targets: sourceTargets, selection: $sourceID, titleKey: "web_translate_region_source")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(LanguageManager.shared.localizedString("cancel")) { choosingSource = false }
                        }
                    }
            }
        }
        .accessibilityAction(.escape) { viewModel.cancelRegionTranslation() }
        .onDisappear {
            guard viewModel.regionTranslationRequest != request,
                  let snapshot, let webView = viewModel.webView else { return }
            Task { await WebRegionTranslationBridge.discardSelection(anchorID, snapshot: snapshot, from: webView) }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if selection == nil {
                Text(LanguageManager.shared.localizedString("web_translate_region_hint"))
                    .font(.subheadline.weight(.medium))
            } else {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(LanguageManager.shared.localizedString("web_translate_region"))
            }
            Button(LanguageManager.shared.localizedString("cancel")) { viewModel.cancelRegionTranslation() }
                .buttonStyle(.bordered)
        }
        .padding(8)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 8)
        .padding(.horizontal, 8)
    }

    @MainActor
    private func prepare(_ selection: WebTranslationSelection) async {
        guard let webView = viewModel.webView else { viewModel.cancelRegionTranslation(); return }
        viewModel.beginPageTranslationWork(request.id)
        do {
            try check(webView)
            let exactText = try await WebRegionTranslationBridge.text(in: selection, id: anchorID,
                                                                      from: webView, pageURL: request.url)
            snapshot = exactText
            let detected: Locale.Language?
            if exactText.fragments.isEmpty {
                detected = try await prepareImageText(selection, on: webView)
            } else {
                detected = exactText.pageLanguage
            }
            isCapturing = false
            try check(webView)
            viewModel.updatePageTranslationProgress(request.id, completed: 2, total: 3)

            let declared = viewModel.pageLanguageIdentifier ?? exactText.declaredLanguage
            let primary = detected ?? request.sourceHint ?? declared.map { Locale.Language(identifier: $0) }
            if let source = WebTranslationSourceDetector.translationSource(primary, target: request.target),
               await LanguageAvailability().status(from: source, to: request.target) != .unsupported {
                try check(webView)
                configuration = TranslationSession.Configuration(source: source, target: request.target)
                return
            }
            if let detected, WebTranslationSourceDetector.translationSource(detected, target: request.target) == nil {
                throw WebPageTranslationError.noText
            }

            let languages = await LanguageAvailability().supportedLanguages
            try check(webView)
            sourceTargets = WebTranslationLanguageCatalog.appleTargets(from: languages.filter {
                WebTranslationSourceDetector.translationSource($0, target: request.target) != nil
            })
            choosingSource = true
        } catch {
            await finish(error, on: webView)
        }
    }

    @MainActor
    private func prepareImageText(_ selection: WebTranslationSelection, on webView: WKWebView) async throws -> Locale.Language? {
        try check(webView)
        let anchor = try await WebRegionTranslationBridge.anchor(selection, id: anchorID, in: webView, pageURL: request.url)
        snapshot = anchor
        try check(webView)
        let image = try await WebRegionTranslationBridge.capture(selection, from: webView)
        try check(webView)
        isCapturing = false
        viewModel.updatePageTranslationProgress(request.id, completed: 1, total: 3)
        guard let cropped = selection.maskedImage(image) else { throw WebPageTranslationError.noText }
        let declared = viewModel.pageLanguageIdentifier ?? anchor.declaredLanguage
        let hint = request.sourceHint?.minimalIdentifier ?? declared
        let imageID = anchorID
        let worker = Task.detached(priority: .userInitiated) {
            try await WebComicTextRecognition.recognize(cropped, imageID: imageID, language: hint)
        }
        let regions = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try check(webView)
        let textRegions = regions.filter { !WebComicTranslationInput.isAddress($0.text) }
        guard !textRegions.isEmpty else { throw WebPageTranslationError.noText }
        snapshot = anchor.withImageRegions(textRegions)
        return WebTranslationSourceDetector.imageLanguage(in: textRegions)
    }

    private func sourcePickerDismissed() {
        guard viewModel.regionTranslationRequest == request else { return }
        guard let source = sourceTargets.first(where: { $0.id == sourceID })?.appleLanguage else {
            viewModel.cancelRegionTranslation()
            return
        }
        configuration = TranslationSession.Configuration(source: source, target: request.target)
    }

    @MainActor
    private func translate(using session: TranslationSession) async {
        guard let webView = viewModel.webView, let snapshot, let source = configuration?.source else { return }
        do {
            try check(webView)
            let requests = snapshot.fragments.compactMap { fragment in
                let text = snapshot.regionTextRequestID == nil
                    ? WebComicTranslationInput.text(fragment.text, source: source) : fragment.text
                return text.map {
                    TranslationSession.Request(sourceText: $0, clientIdentifier: fragment.id)
                }
            }
            let responses = try await session.translations(from: requests)
            try check(webView)
            let values = responses.compactMap { response in response.clientIdentifier.map { ($0, response.targetText) } }
            let applied = try await WebPageTranslationBridge.apply(values, snapshot: snapshot, to: webView, allowNoChanges: true)
            try check(webView)
            guard applied else { throw WebPageTranslationError.noText }
            self.snapshot = nil
            viewModel.updatePageTranslationApplied(true)
            viewModel.cancelRegionTranslation()
        } catch {
            await finish(error, on: webView)
        }
    }

    @MainActor
    private func check(_ webView: WKWebView) throws {
        try Task.checkCancellation()
        guard viewModel.regionTranslationRequest == request, viewModel.webView === webView, webView.window != nil,
              webView.url == request.url else { throw CancellationError() }
    }

    @MainActor
    private func finish(_ error: Error, on webView: WKWebView) async {
        if let snapshot { await WebRegionTranslationBridge.discardSelection(anchorID, snapshot: snapshot, from: webView) }
        snapshot = nil
        guard viewModel.regionTranslationRequest == request else { return }
        if isTranslationCancellation(error) {
            viewModel.cancelRegionTranslation()
        } else if case WebPageTranslationError.stalePage = error {
            viewModel.cancelRegionTranslation()
        } else {
            viewModel.reportRegionTranslationFailure(error, for: request)
        }
    }
}
