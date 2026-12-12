import SwiftUI
import WebKit

struct WebPageEdgeColor: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    var color: Color { Color(red: red, green: green, blue: blue) }
    var luminance: Double { red * 0.2126 + green * 0.7152 + blue * 0.0722 }
}

struct WebPageEdgePalette: Equatable, Sendable {
    let top: [WebPageEdgeColor]
    let bottom: [WebPageEdgeColor]
    var topScheme: ColorScheme { top.map(\.luminance).reduce(0, +) / Double(max(1, top.count)) < 0.5 ? .dark : .light }
    var bottomScheme: ColorScheme { bottom.map(\.luminance).reduce(0, +) / Double(max(1, bottom.count)) < 0.5 ? .dark : .light }

    func forDisplay(gradients: Bool) -> Self {
        guard !gradients else { return self }
        return Self(top: [Self.dominant(top)], bottom: [Self.dominant(bottom)])
    }

    static func dominant(_ colors: [WebPageEdgeColor]) -> WebPageEdgeColor {
        // Prefer the repeated background color; a smooth gradient has no
        // dominant region, so use its middle sample instead of mixing hues.
        let middle = colors.count / 2
        func count(_ color: WebPageEdgeColor) -> Int {
            colors.filter { abs($0.red - color.red) < 0.08 && abs($0.green - color.green) < 0.08 && abs($0.blue - color.blue) < 0.08 }.count
        }
        return colors.indices.max {
            let lhs = count(colors[$0]), rhs = count(colors[$1])
            return lhs == rhs ? abs($0 - middle) > abs($1 - middle) : lhs < rhs
        }.map { colors[$0] } ?? WebPageEdgeColor(red: 1, green: 1, blue: 1)
    }

    /// Ignore text/antialiasing outliers and retain three horizontal color stops.
    static func edgeColors(_ image: UIImage, base: UIColor) -> [WebPageEdgeColor]? {
        let width = 96, height = 9
        let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 4)
        pixels.initialize(repeating: 0, count: width * height * 4)
        defer { pixels.deallocate() }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let cg = image.cgImage,
              let context = CGContext(data: pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(base.cgColor); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (0..<3).map { segment in
            var histogram: [Int: (count: Int, r: Int, g: Int, b: Int)] = [:]
            for y in 1..<(height - 1) {
                for x in (segment * width / 3)..<((segment + 1) * width / 3) {
                    let i = (y * width + x) * 4
                    let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                    let key = (r >> 4) << 8 | (g >> 4) << 4 | (b >> 4)
                    let old = histogram[key] ?? (0, 0, 0, 0)
                    histogram[key] = (old.count + 1, old.r + r, old.g + g, old.b + b)
                }
            }
            let dominant = histogram.min {
                $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
            }!.value
            let divisor = Double(dominant.count * 255)
            return WebPageEdgeColor(red: Double(dominant.r) / divisor, green: Double(dominant.g) / divisor, blue: Double(dominant.b) / divisor)
        }
    }
}

struct WebPageEdgeBackground: View {
    @ObservedObject var model: WebViewModel
    @AppStorage(AppConstants.StorageKeys.pageBackgroundGradient) private var pageBackgroundGradient = false
    var body: some View {
        Group {
            if let palette = model.pageEdgePalette?.forDisplay(gradients: pageBackgroundGradient) {
                if pageBackgroundGradient {
                ZStack {
                    LinearGradient(colors: palette.top.map(\.color), startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: palette.bottom.map(\.color), startPoint: .leading, endPoint: .trailing)
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black, location: 0.75)], startPoint: .top, endPoint: .bottom))
                }
                } else {
                    VStack(spacing: 0) {
                        (palette.top.first?.color ?? Color(uiColor: .systemBackground)).frame(maxHeight: .infinity)
                        (palette.bottom.first?.color ?? Color(uiColor: .systemBackground)).frame(maxHeight: .infinity)
                    }
                }
            } else { Color(uiColor: .systemBackground) }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Captures only two narrow strips of the actual rendered page, so CSS images,
/// gradients, transparency, frames and forced-dark rendering all count.
@MainActor
final class WebPageEdgeSampler {
    private final class SnapshotReply {
        var continuation: CheckedContinuation<UIImage?, Never>?
        var timeout: Task<Void, Never>?
        func finish(_ image: UIImage?) {
            guard let continuation else { return }
            self.continuation = nil; timeout?.cancel(); timeout = nil
            continuation.resume(returning: image)
        }
    }
    private var pending: Task<Void, Never>?
    private var generation = UUID()
    private var lastCapture = Date.distantPast
    static func shouldFreeze(_ model: WebViewModel, enabled: Bool? = nil) -> Bool {
        (enabled ?? UserDefaults.standard.bool(forKey: AppConstants.StorageKeys.freezePageBackgroundOnScroll))
            && model.pageEdgesHaveScrolled && model.pageEdgePalette != nil
    }
    func reset() { generation = UUID(); pending?.cancel(); pending = nil }
    func schedule(on web: WKWebView, model: WebViewModel) {
        guard BrowserInitialPreferences.extendsPageBackground(),
              !Self.shouldFreeze(model),
              web.window != nil, !web.isHidden, model.hasPresentedContent, pending == nil else { return }
        let token = generation, url = web.url
        pending = Task { @MainActor [weak self, weak web, weak model] in
            guard let self else { return }
            defer { if self.generation == token { self.pending = nil } }
            do { try await Task.sleep(for: .seconds(max(0.2, 0.8 - Date().timeIntervalSince(self.lastCapture)))) } catch { return }
            guard let web, let model, self.generation == token, web.url == url,
                  BrowserInitialPreferences.extendsPageBackground(), web.window != nil else { return }
            guard !Self.shouldFreeze(model) else { return }
            // Wait for touch/deceleration to settle instead of competing with scrolling.
            if web.scrollView.isDragging || web.scrollView.isDecelerating { return }
            self.lastCapture = Date()
            let scroll = web.scrollView
            let isAtPageStart = scroll.contentOffset.y + scroll.adjustedContentInset.top <= 1
            let position = scroll.contentOffset
            guard let palette = await self.capture(web),
                  self.generation == token, web.url == url, !Task.isCancelled else { return }
            if isAtPageStart && scroll.contentOffset == position && !scroll.isDragging {
                model.setPageStartColor(WebPageEdgePalette.dominant(palette.top))
            }
            if model.pageEdgePalette != palette { model.pageEdgePalette = palette }
        }
    }

    func capture(_ web: WKWebView) async -> WebPageEdgePalette? {
        let bounds = web.bounds
        let scroll = web.scrollView
        let inset = scroll.adjustedContentInset
        // Scroll range added by the app lies outside the document's painted edges.
        var bottomInset = inset.bottom - scroll.contentInset.bottom
        var topInset = inset.top - scroll.contentInset.top
        if #available(iOS 26.0, *) {
            bottomInset = max(bottomInset, web.obscuredContentInsets.bottom)
            topInset = max(topInset, web.obscuredContentInsets.top)
        }
        let top = max(0, topInset, -scroll.contentOffset.y)
        let bottom = bounds.height - max(0, bottomInset)
        guard bounds.width > 1, bottom - top > 24 else { return nil }
        let base = (web.underPageBackgroundColor ?? web.backgroundColor ?? .systemBackground)
            .resolvedColor(with: web.traitCollection)
        let height = min(12, (bottom - top) / 4)
        let topRect = CGRect(x: 0, y: top, width: bounds.width, height: height)
        let bottomRect = CGRect(x: 0, y: bottom - height, width: bounds.width, height: height)
        guard let topColors = await Self.captureStrip(topRect, in: web, base: base), !Task.isCancelled,
              let bottomColors = await Self.captureStrip(bottomRect, in: web, base: base) else { return nil }
        return WebPageEdgePalette(top: topColors, bottom: bottomColors)
    }

    static func captureStrip(_ rect: CGRect, in web: WKWebView, base: UIColor) async -> [WebPageEdgeColor]? {
        let config = WKSnapshotConfiguration()
        config.rect = rect
        config.snapshotWidth = 144
        let image: UIImage? = await withCheckedContinuation { continuation in
            let reply = SnapshotReply(); reply.continuation = continuation
            reply.timeout = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                reply.finish(nil)
            }
            web.takeSnapshot(with: config) { image, _ in reply.finish(image) }
        }
        guard let image, !Task.isCancelled else { return nil }
        return WebPageEdgePalette.edgeColors(image, base: base)
    }
}

/// Extends the document's leading edge into the scroll view's top content inset.
@MainActor
final class WebPageStartBackdrop {
    private let view = UIView()

    init() {
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
    }

    func remove() { view.removeFromSuperview() }

    func update(in scroll: UIScrollView, spacing: CGFloat, color: UIColor) {
        guard spacing > 0 else {
            view.removeFromSuperview()
            return
        }
        let frame = CGRect(x: 0, y: -spacing, width: max(scroll.contentSize.width, scroll.bounds.width), height: spacing)
        if view.frame != frame { view.frame = frame }
        if view.backgroundColor != color { view.backgroundColor = color }
        if view.superview !== scroll {
            if let refreshControl = scroll.refreshControl, refreshControl.superview === scroll {
                scroll.insertSubview(view, belowSubview: refreshControl)
            } else {
                scroll.addSubview(view)
            }
        }
    }
}

/// Fills the added scroll range and shares its color with the surface behind
/// the browser toolbar when the bottom of the document is in view.
@MainActor
final class WebPageEndBackdrop {
    private struct Geometry: Equatable {
        let contentSize: CGSize
        let viewportSize: CGSize
        let zoomScale: CGFloat
        let pageZoom: CGFloat

        @MainActor init(_ web: WKWebView) {
            contentSize = web.scrollView.contentSize
            viewportSize = web.bounds.size
            zoomScale = web.scrollView.zoomScale
            pageZoom = web.pageZoom
        }
    }

    private let view = UIView()
    private let onColorChange: (UIColor?) -> Void
    private var pending: Task<Void, Never>?
    private var sampledGeometry: Geometry?
    private var sampledColor: UIColor?
    private var visibleColor: UIColor?
    private var colorPublicationScheduled = false

    init(onColorChange: @escaping (UIColor?) -> Void) {
        self.onColorChange = onColorChange
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
    }

    func reset() {
        hide()
        sampledGeometry = nil
        sampledColor = nil
    }

    func update(in web: WKWebView, spacing: CGFloat, canCapture: Bool) {
        guard spacing > 0, web.isOpaque else {
            hide()
            return
        }
        let scroll = web.scrollView
        let size = scroll.contentSize
        let documentEnd = size.height - scroll.contentOffset.y
        // Color the exposed scroll range whenever the end is in the viewport.
        let visibleBottom = scroll.bounds.height
        guard documentEnd < visibleBottom else {
            if view.superview != nil { view.removeFromSuperview() }
            // Keep the sampled backdrop on a short reverse scroll after the
            // extra scroll range leaves the viewport.
            if visibleColor != nil, documentEnd - visibleBottom > 2 * spacing {
                // The next visit can pick up a changed footer even when the
                // site repaints it without changing document size.
                sampledGeometry = nil
                updateVisibleColor(nil)
            }
            return
        }
        let frame = CGRect(x: 0, y: size.height, width: max(size.width, scroll.bounds.width),
                           height: max(spacing, scroll.contentInset.bottom))
        let base = web.underPageBackgroundColor ?? .systemBackground
        let color = sampledColor ?? base
        if view.frame != frame { view.frame = frame }
        if view.backgroundColor != color { view.backgroundColor = color }
        if view.superview !== scroll { scroll.addSubview(view) }
        updateVisibleColor(color)

        guard canCapture, pending == nil, web.window != nil, Self.canSample(scroll),
              web.bounds.width > 1, documentEnd >= 12 else { return }
        let geometry = Geometry(web)
        guard sampledGeometry != geometry else { return }
        let strip = CGRect(x: 0, y: documentEnd - 12, width: web.bounds.width, height: 12)
        let offset = scroll.contentOffset
        let url = web.url
        pending = Task { [weak self, weak web] in
            // Coalesce footer movement while late images load or a viewport
            // resizes. Never start a snapshot while the scroll view is moving.
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.pending = nil
                    if self.sampledGeometry != geometry, let web, web.url == url,
                       self.view.superview === web.scrollView {
                        self.update(in: web, spacing: spacing, canCapture: canCapture)
                    }
                }
            }
            guard let web, web.url == url, self.view.superview === web.scrollView,
                  Self.canSample(web.scrollView), Geometry(web) == geometry,
                  web.scrollView.contentOffset == offset else { return }
            let samples = await Self.captureStrip(strip, in: web, base: base)
            guard !Task.isCancelled, web.url == url, self.view.superview === web.scrollView,
                  Self.canSample(web.scrollView), Geometry(web) == geometry,
                  web.scrollView.contentOffset == offset else { return }
            self.sampledGeometry = geometry
            if let samples { self.updateSample(WebPageEdgePalette.dominant(samples)) }
            let color = self.sampledColor ?? base
            if self.view.backgroundColor != color { self.view.backgroundColor = color }
            self.updateVisibleColor(color)
        }
    }

    private func updateSample(_ color: WebPageEdgeColor) {
        // Ignore minor rasterization differences when revisiting the same page
        // end so text antialiasing does not recolor the entire toolbar.
        if let previous = sampledColor?.cgColor.components, previous.count >= 3,
           abs(previous[0] - color.red) < 0.02,
           abs(previous[1] - color.green) < 0.02,
           abs(previous[2] - color.blue) < 0.02 { return }
        sampledColor = UIColor(red: color.red, green: color.green, blue: color.blue, alpha: 1)
    }

    func hide() {
        cancelPendingSample()
        if view.superview != nil { view.removeFromSuperview() }
        updateVisibleColor(nil)
    }

    func cancelPendingSample() {
        pending?.cancel()
        pending = nil
    }

    private static func canSample(_ scroll: UIScrollView) -> Bool {
        !scroll.isTracking && !scroll.isDragging && !scroll.isDecelerating
            && !scroll.isZooming && !scroll.isZoomBouncing
    }

    private func updateVisibleColor(_ color: UIColor?) {
        guard visibleColor != color else { return }
        visibleColor = color
        publishCurrentColor()
    }

    func publishCurrentColor() {
        guard !colorPublicationScheduled else { return }
        colorPublicationScheduled = true
        Task { [weak self] in
            guard let self else { return }
            self.colorPublicationScheduled = false
            self.onColorChange(self.visibleColor)
        }
    }

    private static func captureStrip(_ rect: CGRect, in web: WKWebView, base: UIColor) async -> [WebPageEdgeColor]? {
        if #available(iOS 26.0, *) {
            return await WebPageEdgeSampler.captureStrip(rect, in: web, base: base)
        }
        // Older WebKit snapshots can use the page's clamped offset when the
        // scroll view has already moved into the extra native scroll range.
        guard web.window != nil, web.bounds.contains(rect) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(1, 144 / rect.width)
        let image = UIGraphicsImageRenderer(bounds: rect, format: format).image { _ in
            web.drawHierarchy(in: web.bounds, afterScreenUpdates: false)
        }
        return WebPageEdgePalette.edgeColors(image, base: base)
    }
}

enum WebPageEdgeRuntime {
    static let world = WKContentWorld.world(name: "SouloPageEdges")
    static let handler = "souloPageEdges"
    static func script(enabled: Bool) -> String {
        #"""
        (()=>{
          if(window!==top)return;
          let enabled=false,timer=null,observer=null;
          const notify=()=>{if(!enabled||timer||document.hidden)return;timer=setTimeout(()=>{timer=null;try{webkit.messageHandlers.souloPageEdges.postMessage({changed:true});}catch(_){}},250);};
          function setEnabled(value){
            enabled=!!value;observer?.disconnect();observer=null;
            if(!enabled){clearTimeout(timer);timer=null;return;}
            observer=new MutationObserver(records=>{
              if(records.some(r=>{if(r.target===document.documentElement||r.target===document.body||r.target.nodeName==='HEAD'||r.target.parentElement?.nodeName==='STYLE')return true;const box=r.target.getBoundingClientRect?.();return box&&box.width>innerWidth*.5&&(box.top<20||box.bottom>innerHeight-20);}))notify();
            });
            if(document.documentElement)observer.observe(document.documentElement,{subtree:true,childList:true,characterData:true,attributes:true,attributeFilter:['class','style']});
            notify();
          }
          for(const event of ['load','pageshow','resize','scroll'])addEventListener(event,notify,{passive:true});
          document.addEventListener('load',notify,true);
          document.addEventListener('transitionend',notify,{passive:true});
          document.addEventListener('DOMContentLoaded',()=>setEnabled(enabled),{once:true});
          matchMedia('(prefers-color-scheme: dark)').addEventListener('change',notify);
          globalThis.__souloPageEdges={setEnabled};setEnabled(__ENABLED__);
        })();
        """#.replacingOccurrences(of: "__ENABLED__", with: enabled ? "true" : "false")
    }
}

enum WebPageFixedControlsRuntime {
    static let controlOffsetsScript = #"""
      const moved = new Map();

      function savedOffset(element) {
        const saved = moved.get(element);
        if (!saved) return null;
        if (element.style.getPropertyValue(saved.property) === saved.applied &&
            element.style.getPropertyPriority(saved.property) === 'important') return saved;
        moved.delete(element);
        return null;
      }

      function restore(element, saved) {
        if (element.style.getPropertyValue(saved.property) !== saved.applied ||
            element.style.getPropertyPriority(saved.property) !== 'important') return;
        if (saved.value) element.style.setProperty(saved.property, saved.value, saved.priority);
        else element.style.removeProperty(saved.property);
      }

      function setOffset(element, property, value, shift, saved) {
        if (shift === saved?.shift) return;
        const original = saved || { property, value: element.style.getPropertyValue(property),
          priority: element.style.getPropertyPriority(property) };
        element.style.setProperty(property, value, 'important');
        moved.set(element, { ...original, shift, applied: element.style.getPropertyValue(property) });
      }

      function setBottomOffset(element, cssBottom, shift, saved) {
        setOffset(element, 'bottom', `${cssBottom - (saved?.shift || 0) + shift}px`, shift, saved);
      }

      function resetOffsets() {
        for (const [element, saved] of moved) restore(element, saved);
        moved.clear();
      }
    """#

    // Regression sites: fixed headers at https://4kcz.com/ and https://bpzhe5.com/,
    // sticky navigation at https://niupanpan.com/ after a video viewport.
    static let topScript = #"""
    (() => {
      if (!/^https?:$/.test(location.protocol)) return;
      const viewport = window.visualViewport;
      if (!viewport) return;
      const interactive = 'a[href],button,input,select,textarea,[role=button],[role=toolbar],[contenteditable=true]';
      const headers = new Map();
      let offset = 0, nativeWidth = 0, limit = 0, scale = 0;

      // Pages that opt out of WebKit's safe area position controls themselves.
      // Report this once per document, including history restores.
      function reportViewport() {
        const meta = document.querySelector('meta[name="viewport" i]');
        const viewportCover = /viewport-fit\s*=\s*cover\b/i.test(meta?.content || '');
        window.webkit?.messageHandlers?.souloPageEdges?.postMessage({viewportCover});
      }
      document.addEventListener('DOMContentLoaded', reportViewport, {once:true});
      addEventListener('pageshow', event => { if (event.persisted) reportViewport(); });

      function reset() {
        for (const header of headers.values()) header.animation.cancel();
        headers.clear();
        scale = 0;
      }

      // Move the sticky threshold, not the element in normal document flow.
      // Paused additive animations preserve inline styles and CSS transitions.
      function track(element, {top, sticky}) {
        const travel = viewport.height;
        const animation = element.animate(
          sticky ? [{top:'0px'}, {top:travel + 'px'}] : [{translate:'0 0'}, {translate:'0 ' + travel + 'px'}],
          {duration:travel, fill:'both', composite:'add'}
        );
        animation.pause();
        headers.set(element, {animation, top});
      }

      function findHeaders(limit) {
        const visited = new Set(), matches = new Map();
        for (const column of [0.08, 0.5, 0.92]) {
          const x = viewport.offsetLeft + viewport.width * column;
          for (const distance of [2, limit * 0.6]) {
            for (const hit of document.elementsFromPoint(x, viewport.offsetTop + distance).slice(0, 4)) {
              for (let node = hit, depth = 0; node && node !== document.body && depth < 12 && !visited.has(node);
                   node = node.parentElement, depth++) {
                visited.add(node);
                if (headers.has(node)) break;
                const style = getComputedStyle(node);
                const sticky = style.position === 'sticky';
                if (!sticky && style.position !== 'fixed') continue;
                const inset = parseFloat(style.top);
                if (!Number.isFinite(inset)) continue;
                const rect = node.getBoundingClientRect();
                const top = rect.top - viewport.offsetTop;
                if (sticky && (inset < 0 || inset >= limit || rect.width < viewport.width * 0.5)) continue;
                if (style.visibility === 'visible' &&
                    rect.height >= 12 && rect.height < viewport.height * 0.28 &&
                    top >= -8 && top < limit && (node.matches(interactive) || node.querySelector(interactive))) {
                  matches.set(node, {top:sticky ? inset : top, sticky});
                }
                break;
              }
            }
          }
        }
        for (const [node, metrics] of matches) track(node, metrics);
      }

      function update(discover = false) {
        if (!offset || !nativeWidth || document.hidden || document.fullscreenElement) { reset(); return; }
        if (!scale || discover) {
          if (!viewport.width || Math.abs(viewport.scale - 1) > 0.1) return;
          scale = viewport.width / nativeWidth;
          findHeaders(limit * scale);
        }
        for (const [node, header] of headers) {
          if (!node.isConnected) {
            header.animation.cancel();
            headers.delete(node);
            continue;
          }
          const shift = Math.max(0, offset * scale - header.top);
          if (header.animation.currentTime !== shift) header.animation.currentTime = shift;
        }
      }

      function setClearance(value, width, maximum) {
        if (nativeWidth !== width) reset();
        offset = value;
        nativeWidth = width;
        limit = maximum;
        update();
      }

      for (const event of ['load', 'pageshow', 'visibilitychange', 'fullscreenchange', 'scrollend']) {
        addEventListener(event, () => { if (offset) update(true); }, {passive:true});
      }
      globalThis.__souloTopControls = {setClearance};
    })();
    """#

    static let script = #"""
    (() => {
      if (window !== top || !/^https?:$/.test(location.protocol) || globalThis.__souloFixedControls) return;
      \#(controlOffsetsScript)
      let inset = 0, viewWidth = 0, timer = null, observer = null;

      function layout() {
        timer = null;
        if (!inset || document.hidden) return;
        const viewport = window.visualViewport;
        const width = viewport?.width || innerWidth;
        const height = viewport?.height || innerHeight;
        const top = viewport?.offsetTop || 0, left = viewport?.offsetLeft || 0;
        const scale = viewWidth > 0 ? width / viewWidth : 1;
        const clearance = Math.min(height / 3, inset * scale);
        if (clearance < 1 || width < 1) return;
        const bottom = top + height, limit = bottom - clearance;
        const center = left + width / 2, halfWidth = Math.min(width * 0.22, 180 * scale);
        const candidates = new Set(moved.keys());
        const visited = new Set();
        for (const x of [center - halfWidth, center, center + halfWidth]) {
          for (const distance of [2, clearance * 0.4, clearance * 0.8]) {
            for (const hit of document.elementsFromPoint(x, bottom - distance).slice(0, 5)) {
              for (let node = hit; node && node !== document.body && !visited.has(node); node = node.parentElement) {
                visited.add(node);
                if (getComputedStyle(node).position === 'fixed') {
                  candidates.add(node);
                  break;
                }
              }
            }
          }
        }

        // Read every candidate before writing styles to avoid extra layouts.
        const updates = [];
        for (const element of candidates) {
          const saved = savedOffset(element);
          if (!element.isConnected) {
            if (saved) restore(element, saved);
            moved.delete(element);
            continue;
          }
          const style = getComputedStyle(element);
          const rect = element.getBoundingClientRect();
          const cssBottom = parseFloat(style.bottom);
          const shift = Math.max(0, Math.ceil(rect.bottom + (saved?.shift || 0) - limit));
          const anchored = style.position === 'fixed' && Number.isFinite(cssBottom) &&
            style.visibility === 'visible' && rect.height >= 8 && rect.height < height * 0.42 &&
            rect.right > center - halfWidth && rect.left < center + halfWidth &&
            rect.top < bottom && shift > 0 && shift <= clearance + 12;
          if (!anchored && saved) {
            updates.push(() => { restore(element, saved); moved.delete(element); });
          } else if (anchored) {
            updates.push(() => setBottomOffset(element, cssBottom, shift, saved));
          }
        }
        updates.forEach(update => update());
      }

      function schedule() {
        if (!inset || document.hidden) return;
        if (!observer && document.documentElement) {
          observer = new MutationObserver(schedule);
          observer.observe(document.documentElement, { subtree: true, childList: true,
            attributes: true, attributeFilter: ['class', 'style', 'hidden'] });
        }
        if (timer === null) timer = setTimeout(layout, 90);
      }

      function setInset(value, width) {
        inset = value;
        viewWidth = width;
        if (!inset) {
          clearTimeout(timer); timer = null;
          observer?.disconnect(); observer = null;
          resetOffsets();
          return;
        }
        schedule();
      }

      for (const event of ['DOMContentLoaded', 'load', 'pageshow', 'resize',
                           'transitionend', 'animationend', 'visibilitychange']) {
        addEventListener(event, schedule, { passive: true });
      }
      visualViewport?.addEventListener('resize', schedule, { passive: true });
      globalThis.__souloFixedControls = { setInset };
    })();
    """#
}

enum WebPageViewportShellRuntime {
    static let handler = "souloViewportShell"
    // Regression pages for fixed bottom controls and viewport-sized video players:
    // https://mc.baidu.com/s?word=describe
    // https://aquamanga.io/manga/nano-machine/chapter-332/
    // https://www.douyin.com/video/7670376559123115750
    // https://so.douyin.com/s?keyword=vitas&actv_aid=7670376559123115750
    static let script = #"""
    (() => {
      if (window !== top || !/^https?:$/.test(location.protocol)) return;
      \#(WebPageFixedControlsRuntime.controlOffsetsScript)
      const seekSelector = 'input[type=range],[role=slider]:not([aria-orientation=vertical])';
      const selector = 'button,input,select,textarea,a[href],[role=button],[role=slider],[onclick]';
      const groupSelector = 'nav,footer,dialog,[role=navigation],[role=toolbar],[role=tablist],[role=menu]';
      const mediaFrameURLs = new Set();
      let inset = 0, width = 0, height = 0, centered = false, overlay = false;
      let timer = null, settling = false, observer = null, observerTimeout = null, observedDocument = false;
      let controlGroups = null;

      function frameDocumentURL(value) {
        try {
          const url = new URL(value, document.baseURI);
          url.hash = '';
          return url.href;
        } catch (_) { return ''; }
      }

      function noteMediaFrame(value) {
        const url = frameDocumentURL(value);
        if (!url || mediaFrameURLs.has(url)) return;
        if (mediaFrameURLs.size >= 16) mediaFrameURLs.delete(mediaFrameURLs.values().next().value);
        mediaFrameURLs.add(url);
        schedule();
      }

      function isEmbeddedVideo(frame) {
        // A fixed full-screen frame can also be a prompt, an ad or a reader
        // overlay. Require a video in the frame before changing the viewport.
        const video = frame.contentDocument?.querySelector('video');
        if (video && video.clientWidth >= 100 && video.clientHeight >= 70) return true;
        return frame.hasAttribute('src') && mediaFrameURLs.has(frameDocumentURL(frame.src));
      }

      function stopObserving() {
        observer?.disconnect();
        observer = null;
        clearTimeout(observerTimeout);
        observerTimeout = null;
      }

      function probe() {
        timer = null;
        settling = false;
        if (!inset || document.hidden || document.fullscreenElement) return;
        const viewport = window.visualViewport;
        if (!viewport || viewport.width <= 0 || Math.abs(viewport.scale - 1) > 0.1) return;
        const scale = viewport.width / width;
        if (viewport.height < (height - inset) * scale * 0.7) return;
        const bottom = viewport.offsetTop + height * scale;
        // Until the leading spacer has scrolled away, the visual viewport
        // ends above the layout viewport. A native video inset already accounts for it.
        const visibleBottom = overlay ? Math.min(bottom, viewport.offsetTop + viewport.height) : bottom;
        const clearBottom = visibleBottom - inset * scale;
        const maximumHeight = viewport.height * 0.6;
        const center = viewport.offsetLeft + viewport.width / 2;
        const halfWidth = centered ? Math.min(viewport.width * 0.22, 180 * scale) : viewport.width / 2;
        const left = center - halfWidth, right = center + halfWidth;
        const containers = new Set();
        const embeddedPlayers = new Set();
        for (const [element, saved] of moved) {
          (saved.property === 'height' ? embeddedPlayers : containers).add(element);
        }
        const playerControls = new Set();
        const measurements = new Map();
        function measure(element) {
          if (!measurements.has(element)) {
            let style;
            measurements.set(element, {
              rect: element.getBoundingClientRect(),
              get style() { return style ??= getComputedStyle(element); }
            });
          }
          return measurements.get(element);
        }
        const intersectsToolbar = rect => rect.width >= 1 && rect.height >= 1 &&
          rect.top < bottom && rect.bottom > clearBottom + 2 && rect.right > left && rect.left < right;
        const largePlayer = rect => rect.width >= viewport.width * 0.5 && rect.height >= viewport.height * 0.5 &&
          rect.top <= viewport.offsetTop + viewport.height * 0.35 && intersectsToolbar(rect);

        function dockedAncestor(element) {
          let panel = null;
          for (let box = element, depth = 0; box && box !== document.body && depth < 16;
               box = box.parentElement || box.getRootNode()?.host, depth++) {
            const {style, rect} = measure(box);
            if (style.visibility !== 'visible' || Number(style.opacity) === 0) return null;
            if (style.position === 'fixed' || (style.position === 'sticky' && style.bottom !== 'auto') ||
                (style.position === 'absolute' && largePlayer(rect))) {
              return {box, panel: rect.height <= maximumHeight ? box : panel};
            }
            if (style.position === 'absolute' && style.bottom !== 'auto' && rect.height <= maximumHeight) panel = box;
          }
          return null;
        }

        function protectControl(control) {
          const {rect} = measure(control);
          if (rect.height > maximumHeight || !intersectsToolbar(rect)) return;
          const panel = dockedAncestor(control)?.panel;
          if (panel) containers.add(panel);
        }

        function protectBottomBar(element) {
          if (containers.has(element)) return;
          const {rect} = measure(element);
          if (!intersectsToolbar(rect) || rect.height < 12 * scale || rect.height > maximumHeight ||
              rect.width < Math.min(120 * scale, viewport.width * 0.35)) return;
          const {style} = measure(element);
          const anchored = style.position === 'fixed' || (style.position === 'sticky' && style.bottom !== 'auto');
          if (anchored && style.visibility === 'visible' && Number(style.opacity) > 0) containers.add(element);
        }

        function previousPageElement(element) {
          if (element.lastElementChild) return element.lastElementChild;
          while (element && element !== document.body) {
            if (element.previousElementSibling) return element.previousElementSibling;
            element = element.parentElement;
          }
          return null;
        }

        // WebKit can exclude the obscured strip from hit testing. Cache a
        // bounded set of control groups so a bar entirely in that strip
        // can still be moved. Ordinary scroll events never rebuild the list.
        if (!controlGroups) {
          const groups = document.querySelectorAll(groupSelector);
          controlGroups = [];
          const tail = Math.max(16, groups.length - 16);
          for (let i = 0; i < groups.length; i = i === 15 ? tail : i + 1) {
            if (groups[i].querySelector(selector)) controlGroups.push(groups[i]);
          }
        }
        for (const group of controlGroups) {
          if (group.isConnected) protectControl(group);
        }

        // App banners are often appended at the end of the document as plain
        // containers. Probe a fixed number of nearby nodes even if WebKit
        // cannot hit-test that strip. Check positioning before moving anything.
        let candidate = document.body?.lastElementChild;
        for (let count = 0; candidate && count < 48; count++, candidate = previousPageElement(candidate)) {
          if (candidate.matches('div,aside,section')) protectBottomBar(candidate);
        }

        // Inspect only the pixels occupied by the toolbar. The number of
        // hit tests stays constant even on long pages with thousands of links.
        const hits = new Set();
        for (const fraction of [0.04, 0.2, 0.36, 0.5, 0.64, 0.8, 0.96]) {
          const x = left + (right - left) * fraction;
          for (const y of [clearBottom - 3, clearBottom + (bottom - clearBottom) * 0.25,
                           clearBottom + (bottom - clearBottom) * 0.65, bottom - 2]) {
            for (const hit of document.elementsFromPoint(x, y).slice(0, 5)) hits.add(hit);
          }
        }
        const checkedMedia = new Set();
        for (const hit of hits) {
          if (hit === document.body || hit === document.documentElement) continue;
          const control = hit.closest(selector);
          if (control) protectControl(control);
          const {rect, style} = measure(hit);
          if (intersectsToolbar(rect) && rect.height <= maximumHeight &&
              (style.position === 'fixed' || style.position === 'sticky') && !containers.has(hit)) {
            // A hit can land on a banner or between buttons on a toolbar.
            if (hit.matches('div,aside,section')) protectBottomBar(hit);
            if (!containers.has(hit) && hit.querySelector(selector)) protectControl(hit);
          }
          const media = hit.matches('video,iframe') ? hit : hit.shadowRoot?.querySelector('video,iframe') ||
            (largePlayer(rect) && ['fixed','absolute','sticky'].includes(style.position)
              ? hit.querySelector('video,iframe') : null);
          if (!media || checkedMedia.has(media)) continue;
          const mediaRect = measure(media).rect;
          if (!intersectsToolbar(mediaRect)) continue;
          checkedMedia.add(media);
          const anchor = dockedAncestor(media);
          if (!anchor) continue;
          if (media.matches('iframe')) {
            if (anchor.panel) containers.add(anchor.panel);
            else if (!containers.has(media) && largePlayer(mediaRect) && isEmbeddedVideo(media)) embeddedPlayers.add(media);
            continue;
          }
          const isPlayer = mediaRect.width >= 100 * scale && mediaRect.height >= 70 * scale;
          if (anchor.panel) {
            containers.add(anchor.panel);
            if (isPlayer) playerControls.add(media);
            continue;
          }
          if (!isPlayer || !largePlayer(measure(anchor.box).rect)) continue;
          // Custom seek bars can move with their panel. Native controls and
          // unlabelled seek bars may have no DOM target.
          const seek = media.matches('video:not([controls])')
            ? (hit.shadowRoot?.querySelector(seekSelector) || anchor.box.querySelector(seekSelector)) : null;
          if (seek && measure(seek).rect.width >= mediaRect.width * 0.2) {
            protectControl(seek);
            playerControls.add(seek);
          } else {
            playerControls.add(media);
          }
        }

        const updates = [];
        for (const frame of embeddedPlayers) {
          const saved = savedOffset(frame);
          const {style, rect} = measure(frame);
          const previous = saved?.shift || 0;
          const height = parseFloat(style.height) + previous;
          const shift = Math.ceil(rect.bottom + previous - clearBottom + 4);
          // Resize the embedded document, leaving the parent page's scroll
          // viewport intact even when a viewport-sized video ad appears.
          if (frame.isConnected && style.visibility === 'visible' && Number(style.opacity) > 0 &&
              rect.width >= viewport.width * 0.5 && rect.top <= viewport.offsetTop + viewport.height * 0.35 &&
              height - shift >= viewport.height * 0.35 && shift > 0 && shift <= bottom - clearBottom + 12 &&
              dockedAncestor(frame) && isEmbeddedVideo(frame)) {
            updates.push(() => setOffset(frame, 'height', `${height - shift}px`, shift, saved));
          } else if (saved) {
            updates.push(() => { restore(frame, saved); moved.delete(frame); });
          }
        }
        for (const element of containers) {
          if (embeddedPlayers.has(element)) continue;
          const saved = savedOffset(element);
          const {style, rect} = measure(element);
          const shift = Math.ceil(rect.bottom + (saved?.shift || 0) - clearBottom + 4);
          if (element.isConnected && style.visibility === 'visible' && Number(style.opacity) > 0 &&
              (style.position === 'fixed' || style.position === 'sticky' ||
                (style.position === 'absolute' && dockedAncestor(element)?.panel === element)) &&
              rect.height > 0 && rect.height <= maximumHeight &&
              rect.top < bottom && shift > 0 && shift <= (bottom - clearBottom) + 12) {
            // Translate the whole control group without touching its authored
            // transform or relying on CSS bottom to win against top/height.
            if (saved?.property === 'translate' || (!saved && style.translate === 'none')) {
              updates.push(() => setOffset(element, 'translate', `0 ${-shift}px`, shift, saved));
              continue;
            }
            const cssBottom = parseFloat(style.bottom);
            if (Number.isFinite(cssBottom)) {
              updates.push(() => setBottomOffset(element, cssBottom, shift, saved));
              continue;
            }
          }
          if (saved) {
            updates.push(() => { restore(element, saved); moved.delete(element); });
          }
        }
        for (const update of updates) update();
        // Reserve a shorter viewport only for a player which still overlaps.
        for (const control of playerControls) {
          const rect = updates.length ? control.getBoundingClientRect() : measure(control).rect;
          if (!intersectsToolbar(rect)) continue;
          webkit.messageHandlers.souloViewportShell.postMessage({ url: location.href });
          break;
        }
      }

      function schedule() {
        if (!inset || document.hidden) return;
        settling = false;
        if (timer === null) timer = setTimeout(probe, 110);
      }

      // The leading scroll range changes the visual viewport on each frame.
      // Coalesce those resizes without postponing an explicit control update.
      function scheduleAfterScroll() {
        if (!inset || document.hidden || (timer !== null && !settling)) return;
        clearTimeout(timer);
        settling = true;
        timer = setTimeout(probe, 110);
      }

      function setViewport(nextInset, nextWidth, nextHeight, centeredToolbar = false, overlayToolbar = false) {
        inset = nextWidth > 0 && nextHeight > nextInset ? nextInset : 0;
        width = nextWidth;
        height = nextHeight;
        centered = centeredToolbar;
        overlay = overlayToolbar;
        if (!inset) {
          clearTimeout(timer);
          timer = null;
          stopObserving();
          resetOffsets();
        } else if (!observedDocument && document.documentElement) {
          observedDocument = true;
          observer = new MutationObserver(() => {
            controlGroups = null;
            schedule();
          });
          observer.observe(document.documentElement, { subtree: true, childList: true });
          observerTimeout = setTimeout(stopObserving, 4000);
        }
        schedule();
      }

      for (const event of ['visibilitychange', 'pointerup', 'fullscreenchange', 'transitionend', 'animationend']) {
        addEventListener(event, schedule, { passive: true });
      }
      for (const event of ['DOMContentLoaded', 'load', 'pageshow']) {
        addEventListener(event, () => {
          controlGroups = null;
          schedule();
        }, { passive: true });
      }
      document.addEventListener('loadedmetadata', schedule, { capture: true, passive: true });
      document.addEventListener('play', schedule, { capture: true, passive: true });
      addEventListener('resize', scheduleAfterScroll, { passive: true });
      document.addEventListener('scrollend', scheduleAfterScroll, { capture: true, passive: true });
      visualViewport?.addEventListener('resize', scheduleAfterScroll, { passive: true });
      globalThis.__souloViewportShell = { setViewport, noteMediaFrame };
    })();
    """#
}
