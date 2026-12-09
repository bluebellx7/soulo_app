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
            guard let palette = await self.capture(web), self.generation == token, web.url == url, !Task.isCancelled else { return }
            if model.pageEdgePalette != palette { model.pageEdgePalette = palette }
        }
    }
    func capture(_ web: WKWebView) async -> WebPageEdgePalette? {
        let bounds = web.bounds
        let scroll = web.scrollView
        let inset = scroll.adjustedContentInset
        // The browser's bottom content inset adds scroll range. It does not
        // cover pixels or move the viewport edge that we want to sample.
        var bottomInset = inset.bottom - scroll.contentInset.bottom
        if #available(iOS 26.0, *) {
            // WKWebView's obscured region can contain only the browser backdrop.
            // Sample the actual document edge immediately above that region.
            // https://developer.apple.com/documentation/webkit/wkwebview/obscuredcontentinsets
            bottomInset = max(bottomInset, web.obscuredContentInsets.bottom)
        }
        let top = max(0, inset.top), bottom = bounds.height - max(0, bottomInset)
        guard bounds.width > 1, bottom - top > 24 else { return nil }
        let base = web.underPageBackgroundColor ?? web.backgroundColor ?? .systemBackground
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
        guard !Task.isCancelled, let image else { return nil }
        return WebPageEdgePalette.edgeColors(image, base: base)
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

        init(_ web: WKWebView) {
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
    static let script = #"""
    (() => {
      if (window !== top || !/^https?:$/.test(location.protocol) || globalThis.__souloFixedControls) return;
      const moved = new Map();
      let inset = 0, viewWidth = 0, timer = null, observer = null;

      function restore(element, saved) {
        if (element.style.getPropertyValue('bottom') !== saved.applied ||
            element.style.getPropertyPriority('bottom') !== 'important') return;
        if (saved.bottom) element.style.setProperty('bottom', saved.bottom, saved.priority);
        else element.style.removeProperty('bottom');
      }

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
          let saved = moved.get(element);
          if (saved && (element.style.getPropertyValue('bottom') !== saved.applied ||
                        element.style.getPropertyPriority('bottom') !== 'important')) {
            moved.delete(element);
            saved = null;
          }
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
          } else if (anchored && saved?.shift !== shift) {
            const original = saved || { bottom: element.style.getPropertyValue('bottom'),
              priority: element.style.getPropertyPriority('bottom') };
            const applied = `${cssBottom - (saved?.shift || 0) + shift}px`;
            updates.push(() => {
              element.style.setProperty('bottom', applied, 'important');
              moved.set(element, { ...original, shift, applied: element.style.getPropertyValue('bottom') });
            });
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
          for (const [element, saved] of moved) restore(element, saved);
          moved.clear();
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
    static let script = #"""
    (() => {
      if (window !== top || !/^https?:$/.test(location.protocol)) return;
      const selector = 'button,input,select,textarea,a[href],[role=button],[onclick]';
      let inset = 0, width = 0, height = 0, timer = null, observer = null, observerTimeout = null;

      function stopObserving() {
        observer?.disconnect();
        observer = null;
        clearTimeout(observerTimeout);
        observerTimeout = null;
      }

      function probe() {
        timer = null;
        if (!inset || document.hidden) return;
        const viewport = window.visualViewport;
        if (!viewport || viewport.width <= 0 || Math.abs(viewport.scale - 1) > 0.1) return;
        const scale = viewport.width / width;
        const clearBottom = viewport.offsetTop + (height - inset) * scale;
        if (viewport.height < (height - inset) * scale * 0.7) return;
        const bottom = viewport.offsetTop + height * scale;
        const controls = document.querySelectorAll(selector);
        const tail = Math.max(384, controls.length - 96);
        for (let i = 0; i < controls.length; i = i === 383 ? tail : i + 1) {
          const control = controls[i], rect = control.getBoundingClientRect();
          if (rect.width < 1 || rect.height < 1 || rect.top >= bottom || rect.bottom <= clearBottom + 2 ||
              rect.right <= viewport.offsetLeft || rect.left >= viewport.offsetLeft + viewport.width) continue;
          for (let box = control; box && box !== document.body; box = box.parentElement) {
            const style = getComputedStyle(box);
            if (style.visibility !== 'visible' || Number(style.opacity) === 0) break;
            if (style.position === 'fixed') {
              webkit.messageHandlers.souloViewportShell.postMessage({ url: location.href });
              return;
            }
          }
        }
      }

      function schedule() {
        if (inset && !document.hidden && timer === null) timer = setTimeout(probe, 70);
      }

      function setViewport(nextInset, nextWidth, nextHeight) {
        const wasActive = inset > 0;
        inset = nextWidth > 0 && nextHeight > nextInset ? nextInset : 0;
        width = nextWidth;
        height = nextHeight;
        if (!inset) {
          clearTimeout(timer);
          timer = null;
          stopObserving();
        } else if (!wasActive && document.documentElement) {
          observer = new MutationObserver(schedule);
          observer.observe(document.documentElement, { subtree: true, childList: true });
          observerTimeout = setTimeout(stopObserving, 4000);
        }
        schedule();
      }

      for (const event of ['DOMContentLoaded', 'load', 'pageshow', 'resize', 'visibilitychange', 'pointerup']) {
        addEventListener(event, schedule, { passive: true });
      }
      visualViewport?.addEventListener('resize', schedule, { passive: true });
      globalThis.__souloViewportShell = { setViewport };
    })();
    """#
}
