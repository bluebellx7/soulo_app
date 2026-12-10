import WebKit

@MainActor
enum WebImageTranslationBridge {
    struct Candidate {
        let id: String
        let url: URL
        let language: String?
    }

    static func nextImages(in webView: WKWebView, snapshot: PageTranslationSnapshot, limit: Int = 1) async throws -> [Candidate] {
        let value = try await webView.callAsyncJavaScript(#"""
            const registry = window.__souloPageTranslation;
            if (!registry || registry.token !== token || registry.url !== location.href) return null;
            const root = document.body || document.documentElement;
            if (!registry.images) {
                registry.images = Object.create(null);
                registry.imageIDs = new WeakMap();
                registry.nextImageID = 0;
                registry.imageSource = (image) => {
                    const current = image.currentSrc || image.getAttribute('src');
                    const lazy = image.getAttribute('data-src') || image.getAttribute('data-lazy-src') ||
                        image.getAttribute('data-original');
                    const placeholder = !current || current.startsWith('data:') ||
                        (image.complete && image.naturalWidth < 20);
                    const source = placeholder && lazy ? lazy : current || lazy;
                    if (!source || source.length > 600000) return null;
                    try {
                        const url = new URL(source.trim(), document.baseURI);
                        return /^(https?:|data:|blob:)$/.test(url.protocol) ? url.href : null;
                    } catch { return null; }
                };
            }
            if (!registry.stopImageScanner) {
                registry.imageScanNeeded = true;
                const scheduleScan = () => {
                    registry.imageScanNeeded = true;
                    registry.wakeImageScanner?.(true);
                };
                let scrollTimer = { id: undefined };
                const scheduleScrollScan = () => {
                    if (scrollTimer.id !== undefined) return;
                    scrollTimer.id = setTimeout(() => {
                        scrollTimer.id = undefined;
                        scheduleScan();
                    }, 70);
                };
                registry.waitForImageChange = timeout => {
                    if (registry.imageScanNeeded) return true;
                    return new Promise(resolve => {
                        registry.wakeImageScanner?.(false);
                        const finish = ready => {
                            clearTimeout(timer);
                            delete registry.wakeImageScanner;
                            resolve(ready);
                        };
                        const timer = setTimeout(() => finish(true), timeout);
                        registry.wakeImageScanner = finish;
                    });
                };
                const hasImage = node => node.nodeType === 1 && (node.matches('img,picture,source') || node.querySelector('img'));
                const imageChanges = new MutationObserver(records => {
                    if (records.some(record => record.type === 'attributes'
                        ? hasImage(record.target)
                        : Array.from(record.addedNodes).some(hasImage) || Array.from(record.removedNodes).some(hasImage))) {
                        scheduleScan();
                    }
                });
                imageChanges.observe(document.documentElement, {
                    subtree: true, childList: true, attributes: true,
                    attributeFilter: ['src','srcset','data-src','data-lazy-src','data-original','hidden','style','class','width','height']
                });
                const imageLoaded = event => { if (event.target.tagName === 'IMG') scheduleScan(); };
                window.addEventListener('load', imageLoaded, true);
                window.addEventListener('scroll', scheduleScrollScan, { capture: true, passive: true });
                window.visualViewport?.addEventListener('scroll', scheduleScrollScan, { passive: true });
                window.addEventListener('resize', scheduleScan);
                registry.stopImageScanner = () => {
                    imageChanges.disconnect();
                    window.removeEventListener('load', imageLoaded, true);
                    window.removeEventListener('scroll', scheduleScrollScan, true);
                    window.visualViewport?.removeEventListener('scroll', scheduleScrollScan);
                    clearTimeout(scrollTimer);
                    window.removeEventListener('resize', scheduleScan);
                    registry.wakeImageScanner?.(false);
                    delete registry.waitForImageChange;
                    delete registry.stopImageScanner;
                };
            }
            const language = document.documentElement.lang;
            if (!registry.imageScanNeeded) return { images: [], language };

            for (const [id, entry] of Object.entries(registry.images)) {
                if (!entry.image.isConnected || registry.imageSource(entry.image) !== entry.url) {
                    delete registry.images[id];
                }
            }
            const candidates = [];
            const viewport = window.visualViewport;
            const viewTop = viewport?.offsetTop ?? 0;
            const viewHeight = viewport?.height ?? window.innerHeight;
            const viewBottom = viewTop + viewHeight;
            const viewLeft = viewport?.offsetLeft ?? 0;
            const viewRight = viewLeft + (viewport?.width ?? window.innerWidth);
            const images = root.getElementsByTagName('img');
            for (const image of images) {
                const previous = registry.images[registry.imageIDs.get(image)];
                if (previous || image.closest('[translate="no"],[aria-hidden="true"],[contenteditable]')) continue;
                const rect = image.getBoundingClientRect();
                if (rect.width < 72 || rect.height < 36) continue;
                const distance = Math.max(viewTop - rect.bottom, rect.top - viewBottom, 0);
                const visible = distance === 0 && rect.right >= viewLeft && rect.left <= viewRight;
                const nearby = distance <= viewHeight;
                const comic = image.matches('.wp-manga-chapter-img,.reading-content img,.chapter-content img,.chapter-images img');
                // Keep one screen of lead for the reader. A distant comic page
                // shouldn't occupy the only OCR slot while the reader scrolls.
                if (!nearby && (comic || !image.complete || image.naturalWidth < 72)) continue;
                const style = getComputedStyle(image);
                if (style.visibility !== 'visible' || Number(style.opacity) === 0) continue;
                const url = registry.imageSource(image);
                if (!url) continue;
                const priority = (visible ? 0 : nearby ? 2 : 4) + (comic ? 0 : 1);
                candidates.push({ image, url, priority, distance });
            }
            candidates.sort((first, second) => first.priority - second.priority || first.distance - second.distance);
            const selected = candidates.slice(0, limit).map(({ image, url }) => {
                const id = 'image-' + registry.nextImageID++;
                registry.imageIDs.set(image, id);
                registry.images[id] = { image, url };
                return { id, url };
            });
            registry.imageScanNeeded = candidates.length > limit;
            return { images: selected, language };
            """#, arguments: ["token": snapshot.token, "limit": limit], in: nil, contentWorld: .page)
        guard let result = value as? [String: Any],
              let rows = result["images"] as? [[String: String]] else { throw WebPageTranslationError.stalePage }
        let language = (result["language"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return rows.compactMap { row in
            guard let id = row["id"], let address = row["url"], let url = URL(string: address) else { return nil }
            return Candidate(id: id, url: url, language: language)
        }
    }

    static func waitForChanges(in webView: WKWebView, snapshot: PageTranslationSnapshot,
                               timeoutMilliseconds: Int = 2_500) async throws {
        let value = try await webView.callAsyncJavaScript("""
            const registry = window.__souloPageTranslation;
            if (registry?.token !== token || registry.url !== location.href || !registry.waitForImageChange) return false;
            return await registry.waitForImageChange(timeout);
            """, arguments: ["token": snapshot.token, "timeout": timeoutMilliseconds], in: nil, contentWorld: .page)
        guard (value as? Bool) == true else { throw WebPageTranslationError.stalePage }
    }

    static func stopScanning(in webView: WKWebView, token: String) async {
        _ = try? await webView.callAsyncJavaScript("""
            const registry = window.__souloPageTranslation;
            if (registry?.token === token) registry.stopImageScanner?.();
            """, arguments: ["token": token], in: nil, contentWorld: .page)
    }

    @available(iOS 18.0, *)
    static func recognize(_ candidate: Candidate, in webView: WKWebView, pageURL: String,
                          onBatch: (@Sendable (WebComicRecognitionBatch) -> Void)? = nil) async throws -> [WebComicTextRegion] {
        let file = try await WebResourceDownloadService.shared.temporaryImageFile(
            candidate.url, pageURL: URL(string: pageURL), webView: webView, requestTimeout: 12
        )
        defer { try? FileManager.default.removeItem(at: file) }
        let recognition = Task.detached(priority: .utility) {
            try await WebComicTextRecognition.recognize(
                file: file, imageID: candidate.id, language: candidate.language, onBatch: onBatch
            )
        }
        return try await withTaskCancellationHandler {
            try await recognition.value
        } onCancel: {
            recognition.cancel()
        }
    }

    static let renderingScript = #"""
        function renderImageTranslations(registry, regions, values) {
            if ((!registry.images && !registry.regionAnchors) || !regions.length) return 0;
            if (!registry.addImageTranslations) installImageTranslations(registry);
            return registry.addImageTranslations(regions, values);
        }

        function installImageTranslations(registry) {
            const host = document.createElement('div');
            host.setAttribute('data-soulo-image-translations', '');
            host.style.cssText = 'all:initial;position:absolute;top:0;left:0;width:0;height:0;z-index:2;pointer-events:none';
            const shadow = host.attachShadow({ mode: 'open' });
            const overlays = new Map();
            let frame = 0;

            const elementFor = entry => entry.image || entry.anchor;
            const isCurrent = (entry, id) => entry.region
                ? registry.regionAnchors?.[id] === entry &&
                    (!entry.anchor || (entry.anchor.isConnected && (!entry.url || entry.anchor.currentSrc === entry.url)))
                : (entry.image.isConnected && registry.imageSource(entry.image) === entry.url);

            function fit(item, width, height) {
                const { label, content, region } = item;
                const left = region.x * width;
                const top = region.y * height;
                const boxWidth = region.width * width;
                const boxHeight = region.height * height;
                const fontSize = Math.min(34, Math.max(7, region.lineHeight * height * 1.07));
                const dark = region.background === 'dark';
                const fill = '#' + region.fillColor.toString(16).padStart(6, '0');
                Object.assign(label.style, {
                    left: left + 'px', top: top + 'px', width: boxWidth + 'px', height: boxHeight + 'px',
                    background: fill, color: dark ? '#fff' : '#111',
                    padding: '0 1px', borderRadius: '1px', fontSize: fontSize + 'px'
                });
                content.style.transform = 'none';
                if (region.background !== 'artwork') {
                    let size = fontSize;
                    while (content.getBoundingClientRect().height > boxHeight && size > 7) {
                        size = Math.max(7, size - 0.75);
                        label.style.fontSize = size + 'px';
                    }
                    // Small images and minimum font settings can leave the
                    // glyphs taller than the patch even after reducing type.
                    // Scale the wrapped text while keeping the erasing patch fixed.
                    const textHeight = content.getBoundingClientRect().height;
                    if (textHeight > boxHeight) content.style.transform = 'scale(' + (boxHeight / textHeight) + ')';
                    return;
                }
                const captionWidth = Math.min(width, Math.max(82, boxWidth));
                Object.assign(label.style, {
                    left: Math.max(0, Math.min(width - captionWidth, left + (boxWidth - captionWidth) / 2)) + 'px',
                    top: top + boxHeight + 'px', width: captionWidth + 'px', height: 'auto',
                    padding: '2px 4px', borderRadius: '4px',
                    background: 'rgba(20,20,20,.90)', color: '#fff', fontSize: Math.max(9, fontSize) + 'px'
                });
                if (top + boxHeight + label.offsetHeight > height) {
                    label.style.top = Math.max(0, height - label.offsetHeight) + 'px';
                }
            }

            function position() {
                frame = 0;
                const origin = host.getBoundingClientRect();
                for (const [id, overlay] of overlays) {
                    const { image, anchor, region } = overlay.entry;
                    if (!isCurrent(overlay.entry, id)) {
                        overlay.element.remove();
                        overlays.delete(id);
                        const element = elementFor(overlay.entry);
                        if (element && !Array.from(overlays.values()).some(other => elementFor(other.entry) === element)) {
                            sizeObserver.unobserve(element);
                        }
                        if (region) delete registry.regionAnchors[id];
                        continue;
                    }
                    if (region) {
                        const box = anchor?.getBoundingClientRect();
                        const left = box ? box.left + region.x * box.width : region.x - window.scrollX;
                        const top = box ? box.top + region.y * box.height : region.y - window.scrollY;
                        const width = box ? region.width * box.width : region.width;
                        const height = box ? region.height * box.height : region.height;
                        overlay.element.hidden = width <= 0 || height <= 0;
                        if (overlay.element.hidden) continue;
                        Object.assign(overlay.element.style, {
                            left: left - origin.left + 'px', top: top - origin.top + 'px',
                            width: width + 'px', height: height + 'px'
                        });
                        if (overlay.width !== width || overlay.height !== height) {
                            overlay.width = width;
                            overlay.height = height;
                            overlay.imageSpace.style.width = width + 'px';
                            overlay.imageSpace.style.height = height + 'px';
                            overlay.labels.forEach(item => fit(item, width, height));
                        }
                        continue;
                    }
                    const rect = image.getBoundingClientRect();
                    const ratio = image.naturalWidth / image.naturalHeight;
                    if (!image.complete || !ratio || !rect.width || !rect.height) {
                        overlay.element.hidden = true;
                        continue;
                    }
                    const style = getComputedStyle(image);
                    const xInset = parseFloat(style.paddingLeft) + parseFloat(style.borderLeftWidth);
                    const yInset = parseFloat(style.paddingTop) + parseFloat(style.borderTopWidth);
                    const width = rect.width - xInset - parseFloat(style.paddingRight) - parseFloat(style.borderRightWidth);
                    const height = rect.height - yInset - parseFloat(style.paddingBottom) - parseFloat(style.borderBottomWidth);
                    if (width <= 0 || height <= 0) {
                        overlay.element.hidden = true;
                        continue;
                    }
                    let imageWidth = width, imageHeight = height;
                    if (style.objectFit !== 'fill') {
                        const fitWidth = width / image.naturalWidth;
                        const fitHeight = height / image.naturalHeight;
                        const scale = style.objectFit === 'cover' ? Math.max(fitWidth, fitHeight)
                            : style.objectFit === 'none' ? 1
                            : Math.min(fitWidth, fitHeight, style.objectFit === 'scale-down' ? 1 : Infinity);
                        imageWidth = image.naturalWidth * scale;
                        imageHeight = image.naturalHeight * scale;
                    }
                    const [horizontal = '50%', vertical = '50%'] = style.objectPosition.split(' ');
                    const offset = (value, remaining) => value.endsWith('%') ? parseFloat(value) / 100 * remaining
                        : value.endsWith('px') ? parseFloat(value) : remaining / 2;
                    overlay.element.hidden = false;
                    Object.assign(overlay.element.style, {
                        left: rect.left + xInset - origin.left + 'px',
                        top: rect.top + yInset - origin.top + 'px',
                        width: width + 'px',
                        height: height + 'px'
                    });
                    overlay.imageSpace.style.left = offset(horizontal, width - imageWidth) + 'px';
                    overlay.imageSpace.style.top = offset(vertical, height - imageHeight) + 'px';
                    if (overlay.width !== imageWidth || overlay.height !== imageHeight) {
                        overlay.width = imageWidth;
                        overlay.height = imageHeight;
                        overlay.imageSpace.style.width = imageWidth + 'px';
                        overlay.imageSpace.style.height = imageHeight + 'px';
                        overlay.labels.forEach(item => fit(item, imageWidth, imageHeight));
                    }
                }
            }

            function schedule() {
                if (!frame) frame = requestAnimationFrame(position);
            }
            registry.refreshImageTranslationPositions = schedule;
            const sizeObserver = new ResizeObserver(schedule);
            if (document.body) sizeObserver.observe(document.body);
            window.addEventListener('scroll', schedule, { capture: true, passive: true });
            window.addEventListener('resize', schedule);
            window.addEventListener('load', schedule, true);
            registry.clearImageTranslations = () => {
                if (frame) cancelAnimationFrame(frame);
                sizeObserver.disconnect();
                window.removeEventListener('scroll', schedule, true);
                window.removeEventListener('resize', schedule);
                window.removeEventListener('load', schedule, true);
                host.remove();
                delete registry.addImageTranslations;
                delete registry.clearImageTranslations;
                delete registry.refreshImageTranslationPositions;
            };
            document.documentElement.append(host);
            registry.addImageTranslations = (regions, values) => {
                let applied = 0;
                for (const region of regions) {
                    const entry = registry.regionAnchors?.[region.imageID] || registry.images?.[region.imageID];
                    const text = values[region.id];
                    if (!entry || !isCurrent(entry, region.imageID) ||
                        typeof text !== 'string' || !text.trim()) continue;
                    if (text.trim().toLowerCase() === region.text.trim().toLowerCase()) continue;

                    let overlay = overlays.get(region.imageID);
                    if (!overlay) {
                        const element = document.createElement('div');
                        element.style.cssText = 'position:absolute;overflow:hidden;pointer-events:none';
                        const imageSpace = document.createElement('div');
                        imageSpace.style.cssText = 'position:absolute;pointer-events:none';
                        element.append(imageSpace);
                        shadow.append(element);
                        overlay = { element, imageSpace, entry, labels: [], width: 0, height: 0 };
                        overlays.set(region.imageID, overlay);
                        const elementToObserve = elementFor(entry);
                        if (elementToObserve) sizeObserver.observe(elementToObserve);
                    }
                    if (overlay.labels.some(item => item.region.id === region.id)) continue;
                    const label = document.createElement('div');
                    label.style.cssText = 'position:absolute;box-sizing:border-box;display:flex;align-items:center;justify-content:center;' +
                        'text-align:center;font-family:system-ui,sans-serif;font-weight:650;line-height:1.14;' +
                        '-webkit-text-size-adjust:none;overflow-wrap:anywhere;overflow:hidden;margin:0;pointer-events:none';
                    const content = document.createElement('span');
                    content.style.cssText = 'min-width:0;max-width:100%';
                    content.textContent = text;
                    label.append(content);
                    overlay.imageSpace.append(label);
                    overlay.labels.push({ label, content, region });
                    overlay.width = 0;
                    applied += 1;
                }
                if (frame) cancelAnimationFrame(frame);
                position();
                return applied;
            };
        }
        """#
}
