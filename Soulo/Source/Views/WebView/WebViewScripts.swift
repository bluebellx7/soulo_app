import Foundation

enum WebViewScripts {
    static let topBarsScrollThreshold: CGFloat = 10

    // Viewport-height sites can scroll inside an element without moving WKWebView's
    // native scroll view. https://bpzhe5.com/
    static let nestedPageScroll = """
    (() => {
        if (!/^https?:$/.test(location.protocol)) return;
        const options = {capture: true, passive: true};
        let gesture, leadingRange = 0, nativeWidth = 0;
        let reportedLeadingOffset;
        globalThis.__souloNestedPageScroll = {
            setLeadingRange(range, width) {
                leadingRange = range;
                nativeWidth = width;
                reportedLeadingOffset = undefined;
                if (gesture) gesture.leadingScale = undefined;
            }
        };
        function leadingScale() {
            const viewport = window.visualViewport, root = document.scrollingElement;
            if (!viewport?.width || !root || Math.abs(viewport.scale - 1) >= 0.1 ||
                root.scrollHeight - root.clientHeight > 2) return 0;
            return nativeWidth / viewport.width;
        }
        function pageScroller(path) {
            const elements = path.filter(node => node instanceof HTMLElement);
            if (elements.some(node => node.matches('dialog,[role=dialog],[aria-modal=true]'))) return;
            return elements.find(node => {
                if (node === document.scrollingElement || node === document.documentElement || node === document.body) return false;
                const height = node.clientHeight;
                if (node.scrollHeight - height <= Math.max(180, height * 0.35)) return false;
                const box = node.getBoundingClientRect();
                if (box.height < innerHeight * 0.55 || box.width < innerWidth * 0.55) return false;
                return ['auto', 'scroll', 'overlay'].includes(getComputedStyle(node).overflowY);
            });
        }
        addEventListener('touchstart', event => {
            if (!event.isTrusted) return;
            gesture = undefined;
            if (event.touches.length !== 1) return;
            const scroller = pageScroller(event.composedPath());
            if (!scroller) return;
            const point = event.touches[0];
            gesture = {scroller, x: point.clientX, y: point.clientY, offset: scroller.scrollTop,
                maxOffset: scroller.scrollHeight - scroller.clientHeight,
                delta: 0, topDelta: 0, moved: false, until: Infinity};
        }, options);
        addEventListener('touchmove', event => {
            if (!gesture || !event.isTrusted) return;
            if (event.touches.length !== 1) { gesture = undefined; return; }
            const point = event.touches[0];
            const dx = Math.abs(point.clientX - gesture.x), dy = Math.abs(point.clientY - gesture.y);
            if (!gesture.moved && dx >= 12 && dx > dy * 1.2) { gesture = undefined; return; }
            if (dy >= 8 && dy > dx * 1.2) gesture.moved = true;
        }, options);
        const finish = event => {
            if (!gesture || !event.isTrusted) return;
            if (gesture.moved) gesture.until = performance.now() + 700;
            else gesture = undefined;
        };
        addEventListener('touchend', finish, options);
        addEventListener('touchcancel', finish, options);
        addEventListener('wheel', event => {
            if (!event.isTrusted) return;
            if (event.ctrlKey || Math.abs(event.deltaY) <= Math.abs(event.deltaX)) {
                if (gesture?.wheel) gesture = undefined;
                return;
            }
            const now = performance.now(), path = event.composedPath();
            if (!gesture?.wheel || now > gesture.until || !path.includes(gesture.scroller)) {
                const scroller = pageScroller(path);
                gesture = scroller ? {scroller, offset: scroller.scrollTop,
                    maxOffset: scroller.scrollHeight - scroller.clientHeight,
                    delta: 0, topDelta: 0, moved: true, wheel: true} : undefined;
            }
            if (gesture) gesture.until = now + 700;
        }, options);
        addEventListener('pagehide', () => { gesture = undefined; });
        addEventListener('scroll', event => {
            if (!gesture || !event.isTrusted || event.target !== gesture.scroller) return;
            if (performance.now() > gesture.until) { gesture = undefined; return; }
            if (!gesture.moved) return;
            const offset = gesture.scroller.scrollTop;
            const previous = gesture.offset, delta = offset - previous;
            gesture.offset = offset;
            if (delta === 0) return;

            const pageOffset = Math.min(gesture.maxOffset, Math.max(0, offset));
            const pageDelta = pageOffset - Math.min(gesture.maxOffset, Math.max(0, previous));
            if (gesture.topDelta * pageDelta < 0) gesture.topDelta = 0;
            gesture.topDelta += pageDelta;
            let topBarsCollapsed;
            if (pageDelta < 0 && pageOffset <= 1) topBarsCollapsed = false;
            else if (Math.abs(gesture.topDelta) >= \(topBarsScrollThreshold)) topBarsCollapsed = gesture.topDelta > 0;

            if (gesture.delta * delta < 0) gesture.delta = 0;
            gesture.delta += delta;
            let compact;
            if (delta < 0 && (offset <= 72 || gesture.delta <= -40)) compact = false;
            else if (offset > 120 && gesture.delta >= 56) compact = true;

            const reportTopBars = topBarsCollapsed !== undefined && topBarsCollapsed !== gesture.reportedTopBars;
            const reportCompact = compact !== undefined && compact !== gesture.reported;
            const message = {};
            // Read root geometry once per gesture, only for a moving inner scroller.
            if (leadingRange && (gesture.leadingScale ??= leadingScale())) {
                const leadingOffset = Math.min(leadingRange, pageOffset * gesture.leadingScale);
                if (leadingOffset !== reportedLeadingOffset) {
                    reportedLeadingOffset = message.leadingOffset = leadingOffset;
                }
            }
            if (!reportTopBars && !reportCompact && message.leadingOffset === undefined) return;
            if (reportTopBars) {
                gesture.reportedTopBars = message.topBarsCollapsed = topBarsCollapsed;
                gesture.topDelta = 0;
            }
            if (reportCompact) {
                gesture.reported = message.compact = compact;
                gesture.delta = 0;
            }
            window.webkit?.messageHandlers?.souloNestedPageScroll?.postMessage(message);
        }, options);
    })();
    """

    // A generic page tap should neither write to the clipboard nor open WebKit's
    // paste confirmation. Explicit paste controls still use WebKit's permission check.
    static let clipboardProtection = #"""
    (() => {
        \#(WebCompatibilityService.verificationContextDetectionScript)
        if (isVerificationResourceContext()) return;
        if (window.__souloClipboardProtectionInstalled) return;
        window.__souloClipboardProtectionInstalled = true;
        let copyIntentUntil = 0, pasteIntentUntil = 0, commandDepth = 0;
        const now = performance.now.bind(performance);
        const copyLabel = /copy|clipboard|复制|複製|拷贝|拷貝|コピー|복사|copier|copiar|copia|còpia|kopi[eéë]r|kopioi|kopiraj|копир|копія|kopiuj|kopyala|kopírova|másolás|salin|sao chép|αντιγραφή|העתק|نسخ|کاپی|कॉपी|प्रतिलिपि|কপি|ਕਾਪੀ|નકલ|କପି|நகலெடுக்க|కాపీ|ನಕಲು|പകർത്തുക|คัดลอก/i;
        const pasteLabel = /\bpaste\b|\b(?:read|import from) (?:the )?clipboard\b|粘贴|黏贴|貼上|贴上|读取剪贴板|讀取剪貼簿|ペースト|貼り付け|붙여넣기|\bcoller\b|\bpegar\b|einfügen|вставить|вставити|\bcolar\b|\bincolla\b|plakken|wklej|vložit|vložiť|beilleszt|yapıştır|dán|วางจากคลิปบอร์ด|הדבק|لصق/i;
        const controls = 'button,a,[role="button"],input[type="button"],[onclick]';
        function clipboardControls(event) {
            let copy = false, paste = false;
            for (const el of event.composedPath()) {
                if (!(el instanceof Element)) continue;
                if (el === document.body || el === document.documentElement) break;
                const label = [el.getAttribute('aria-label'), el.getAttribute('title'),
                    el.getAttribute('data-action'), el.id, typeof el.className === 'string' ? el.className : ''].join(' ');
                const control = el.matches(controls);
                const pasteControl = control || el.matches('[role="menuitem"],input[type="submit"],[data-clipboard-action="paste"]');
                const text = pasteControl ? (el.innerText || el.value || '').slice(0,120) : '';
                copy ||= el.matches('[data-clipboard-text],[data-clipboard-target]')
                    || copyLabel.test(label) || (control && copyLabel.test(text));
                paste ||= pasteControl && (el.getAttribute('data-clipboard-action') === 'paste'
                    || pasteLabel.test((label + ' ' + text).replace(/([a-z0-9])([A-Z])/g,'$1 $2').replace(/_/g,' ')));
                if (copy && paste) break;
            }
            return { copy, paste };
        }
        function interacted(event) {
            if (!event.isTrusted) return;
            if (event.type === 'keydown') {
                const pasteShortcut = ((event.metaKey || event.ctrlKey) && !event.altKey && !event.shiftKey
                    && event.key.toLowerCase() === 'v') || (event.shiftKey && event.key === 'Insert');
                if (pasteShortcut) { pasteIntentUntil = now()+1500; return; }
                if (!['Enter',' '].includes(event.key)) return;
            }
            const { copy, paste } = clipboardControls(event);
            const deadline = now()+1500;
            copyIntentUntil = copy ? deadline : 0;
            pasteIntentUntil = paste ? deadline : 0;
        }
        window.addEventListener('click', interacted, true);
        window.addEventListener('keydown', interacted, true);
        window.addEventListener('paste', event => {
            if (event.isTrusted) pasteIntentUntil = now()+1500;
        }, true);
        function consumeCopyIntent() {
            const allowed = copyIntentUntil > now();
            copyIntentUntil = 0;
            return allowed;
        }
        function protectMethod(object, name, wrap) {
            if (!object || typeof object[name] !== 'function') return;
            const original = object[name];
            try { Object.defineProperty(object, name, {value:wrap(original), configurable:false, writable:false}); }
            catch (_) {}
        }
        const clipboard = navigator.clipboard;
        for (const name of ['writeText','write','readText','read']) {
            if (!clipboard) break;
            const reading = name.startsWith('read');
            protectMethod(clipboard, name, original => function(...args) {
                const allowed = reading ? pasteIntentUntil > now() : consumeCopyIntent();
                if (!allowed) return Promise.reject(new DOMException(
                    reading ? 'User paste action required' : 'User copy action required','NotAllowedError'));
                return Reflect.apply(original,this,args);
            });
            // Protect the prototype entry too, so calling it directly cannot
            // bypass the instance method. Both entries share one wrapper.
            const prototype = Object.getPrototypeOf(clipboard);
            if (Object.prototype.hasOwnProperty.call(prototype,name)) {
                try { Object.defineProperty(prototype,name,{value:clipboard[name],configurable:false,writable:false}); }
                catch (_) {}
            }
        }
        protectMethod(Document.prototype, 'execCommand', original => function(command,...args) {
            const action = String(command);
            if (/^paste$/i.test(action) && pasteIntentUntil <= now()) return false;
            if (!/^(copy|cut)$/i.test(action)) return Reflect.apply(original,this,[command,...args]);
            if (!consumeCopyIntent()) return false;
            commandDepth++;
            try { return Reflect.apply(original,this,[command,...args]); }
            finally { commandDepth--; }
        });
        // Native selection copy retains WebKit's default behavior, while page
        // copy handlers cannot append advertisements or replace selected text.
        // An explicitly authorized legacy copy command may supply clipboardData.
        for (const type of ['copy','cut']) window.addEventListener(type, event => {
            if (commandDepth) return;
            event.stopImmediatePropagation();
            if (!event.isTrusted) event.preventDefault();
        }, true);
    })();
    """#

    /// Bing's in-page app promotion uses #sacs_win. Dismiss it through its own
    /// "stay in browser" action so Bing also restores any scroll lock it set.
    static let bingAppPromptSuppression = """
    (() => {
        const host = location.hostname.toLowerCase();
        if (host !== 'bing.com' && !host.endsWith('.bing.com')) return;

        let popup = null;
        let popupObserver = null;
        let dismissing = false;

        function dismissAppPrompt() {
            const panel = document.getElementById('sacs_win');
            if (!panel || panel.style.display !== 'block' || dismissing) return;
            const stay = panel.querySelector('#sacs_btn_stay, #sacs_close, #sacs_sa_close');
            if (!stay) return;
            dismissing = true;
            stay.click();
            queueMicrotask(() => { dismissing = false; });
        }

        function observePopup() {
            const current = document.getElementById('sacs_win');
            if (!current || current === popup) return;
            popupObserver?.disconnect();
            popup = current;
            popupObserver = new MutationObserver(dismissAppPrompt);
            popupObserver.observe(current, {
                attributes: true,
                attributeFilter: ['style'],
                childList: true,
                subtree: true
            });
            dismissAppPrompt();
        }

        new MutationObserver(observePopup).observe(document, {
            childList: true,
            subtree: true
        });
        observePopup();
    })();
    """

    /// WKWebView.pageZoom scales the document relative to the web view bounds,
    /// which can make the root document wider than the visible viewport. Keep
    /// the rendered page pinned to the device width while allowing all page
    /// content (text, images, controls, and spacing) to scale together.
    static let desktopViewport = #"""
    (() => {
      if (window !== top || !/^https?:$/.test(location.protocol)) return;
      const selector = 'meta[name="viewport" i]';
      let width = 0, observer = null;
      const originals = new Map();
      let inserted = null;

      function restore(meta, state) {
        if (meta.getAttribute('content') !== state.applied) return;
        if (state.content === null) meta.removeAttribute('content');
        else meta.setAttribute('content', state.content);
      }

      function update() {
        const head = document.head;
        if (!width || !head) return;
        const metadata = Array.from(head.querySelectorAll(selector)).filter(meta => meta !== inserted);
        if (metadata.length && inserted) { inserted.remove(); inserted = null; }
        for (const [meta, state] of originals) {
          if (!metadata.includes(meta)) { restore(meta, state); originals.delete(meta); }
        }
        if (!metadata.length) {
          if (!inserted) {
            inserted = document.createElement('meta');
            inserted.name = 'viewport';
            head.append(inserted);
          }
          if (inserted.content !== 'width=' + width) inserted.content = 'width=' + width;
          return;
        }
        for (const meta of metadata) {
          const current = meta.getAttribute('content');
          const saved = originals.get(meta);
          const content = saved?.applied === current ? saved.content : current;
          const entries = (content || '').split(/[,;]/).map(entry => entry.trim())
            .filter(entry => entry && !/^(width|initial-scale|minimum-scale|maximum-scale)\s*=/i.test(entry));
          const applied = ['width=' + width, ...entries].join(', ');
          if (current !== applied) meta.setAttribute('content', applied);
          originals.set(meta, { content, applied });
        }
      }

      function setWidth(nextWidth) {
        if (width === nextWidth) return;
        width = nextWidth;
        if (!width) {
          observer?.disconnect();
          observer = null;
          inserted?.remove();
          inserted = null;
          for (const [meta, state] of originals) restore(meta, state);
          originals.clear();
          return;
        }
        if (!observer && document.documentElement) {
          observer = new MutationObserver(update);
          observer.observe(document.head || document.documentElement, {
            subtree: true, childList: true, attributes: true, attributeFilter: ['name', 'content']
          });
        }
        update();
      }

      document.addEventListener('DOMContentLoaded', update, { once: true });
      globalThis.__souloDesktopViewport = { setWidth };
    })();
    """#

    static func compensatePageZoomWidth(scale: CGFloat, nativeZoom: CGFloat = 1) -> String {
        let range = WebsiteZoomStore.supportedRange
        let scaleLiteral = String(format: "%.5f", min(max(Double(scale), range.lowerBound), range.upperBound))
        let nativeZoomLiteral = String(format: "%.5f", min(max(Double(nativeZoom), range.lowerBound), range.upperBound))
        return """
        (function() {
            var root = document.documentElement;
            if (!root) return;

            var scale = \(scaleLiteral);
            var stateKey = '__souloPageZoomWidthState';
            var state = window[stateKey];
            if (!state || state.element !== root) {
                state = {
                    element: root,
                    width: root.style.getPropertyValue('width'),
                    widthPriority: root.style.getPropertyPriority('width'),
                    minWidth: root.style.getPropertyValue('min-width'),
                    minWidthPriority: root.style.getPropertyPriority('min-width'),
                    maxWidth: root.style.getPropertyValue('max-width'),
                    maxWidthPriority: root.style.getPropertyPriority('max-width'),
                    zoom: root.style.getPropertyValue('zoom'),
                    zoomPriority: root.style.getPropertyPriority('zoom'),
                    originalZoom: parseFloat(getComputedStyle(root).zoom) || 1,
                    reflowZoom: false,
                    adjustedBoxes: new Map()
                };
                window[stateKey] = state;
            }

            function restore(property, value, priority) {
                if (value) root.style.setProperty(property, value, priority || '');
                else root.style.removeProperty(property);
            }

            for (var [box, properties] of state.adjustedBoxes) {
                for (var [property, value, priority] of properties) {
                    if (value) box.style.setProperty(property, value, priority);
                    else box.style.removeProperty(property);
                }
            }
            state.adjustedBoxes.clear();
            restore('width', state.width, state.widthPriority);
            restore('min-width', state.minWidth, state.minWidthPriority);
            restore('max-width', state.maxWidth, state.maxWidthPriority);
            restore('zoom', state.zoom, state.zoomPriority);

            if (Math.abs(scale - 1) < 0.001) {
                delete window[stateKey];
                return false;
            }

            // A viewport-sized scroll shell can already be clipped when a saved
            // native zoom is restored. Test both its current CSS viewport and
            // the unscaled footprint before choosing the renderer.
            var viewportBoxes = new Set();
            if (document.body) {
                var viewportWidth = innerWidth;
                var viewportHeight = innerHeight;
                var startupFactor = \(nativeZoomLiteral);
                var matchesDimension = function(value, size) {
                    return value >= size * 0.85 && value <= size * 1.15;
                };
                var matches = function(rect, width, height) {
                    return Math.abs(rect.left) <= width * 0.12 && Math.abs(rect.top) <= height * 0.15
                        && (matchesDimension(rect.width, width) || matchesDimension(rect.width, width * startupFactor))
                        && (matchesDimension(rect.height, height) || matchesDimension(rect.height, height * startupFactor));
                };
                var visited = new Set();
                var samples = [[0.25, 0.3], [0.5, 0.5], [0.72, 0.68]];
                for (var point of samples) {
                    var hits = document.elementsFromPoint(viewportWidth * point[0], viewportHeight * point[1]);
                    for (var hit of hits) {
                        for (var node = hit; node && node !== root && !visited.has(node); node = node.parentElement) {
                            visited.add(node);
                            if (!node.childElementCount || node.closest('dialog,[role="dialog"],[aria-modal="true"]')) continue;
                            var rect = node.getBoundingClientRect();
                            if (!matches(rect, viewportWidth, viewportHeight)) continue;
                            // Keep the entire chain of viewport boxes, including bodies
                            // capped by 100vw. Inner scroll panes with a header keep
                            // their original flex sizing in the expanded shell.
                            if (Math.abs(rect.left) <= 4 && Math.abs(rect.top) <= 4) viewportBoxes.add(node);
                            if (state.reflowZoom || node === document.body) continue;
                            var style = getComputedStyle(node);
                            var fixedReader = style.position === 'fixed' && (node.innerText || '').length > 200;
                            var scrollsWithinViewport = /^(auto|scroll|hidden|clip)$/.test(style.overflowY);
                            if ((fixedReader || scrollsWithinViewport) && !node.querySelector('video')) {
                                state.reflowZoom = true;
                            }
                        }
                    }
                }
            }
            if (state.reflowZoom) {
                var effectiveZoom = scale * state.originalZoom;
                root.style.setProperty('zoom', String(effectiveZoom), 'important');
                root.style.setProperty('width', '100vw', 'important');
                root.style.setProperty('min-width', '0', 'important');
                root.style.setProperty('max-width', 'none', 'important');
                // Some WebKit builds keep vw/dvh in the original coordinate
                // space under CSS zoom. Expand only boxes that occupied the
                // viewport before zoom; leave the page's other sizing intact.
                // WebKit versions report bounding rectangles in different
                // coordinate spaces. Use the computed CSS width and zoom.
                var renderedWidth = parseFloat(getComputedStyle(root).width) * effectiveZoom;
                if (Math.abs(renderedWidth - innerWidth) > 3) {
                    var inverse = (100 / effectiveZoom).toFixed(5);
                    root.style.setProperty('width', inverse + 'vw', 'important');
                    for (var shell of viewportBoxes) {
                        var original = [];
                        var patch = {width: '100%', 'max-width': 'none',
                            height: inverse + 'dvh', 'min-height': inverse + 'dvh', 'max-height': 'none'};
                        for (var name in patch) {
                            original.push([name, shell.style.getPropertyValue(name), shell.style.getPropertyPriority(name)]);
                            shell.style.setProperty(name, patch[name], 'important');
                        }
                        state.adjustedBoxes.set(shell, original);
                    }
                }
                return true;
            }
            root.style.setProperty('width', (100 / scale).toFixed(5) + '%', 'important');
            root.style.setProperty('min-width', '0', 'important');
            root.style.setProperty('max-width', 'none', 'important');
            return false;
        })();
        """
    }

    static let webAppearanceBootstrap = """
    (function() {
        if (window.__souloApplyWebAppearance) return;
        var originalStyles = new Map();
        var observer = null;
        var scanTimer = null;
        var appliedConfig = null;
        var pendingDarkRoots = new Map();

        function luminance(color) {
            var match = String(color || '').match(/rgba?\\((\\d+)[, ]+(\\d+)[, ]+(\\d+)(?:[, /]+([\\d.]+))?/i);
            if (!match || Number(match[4]) === 0) return null;
            return (Number(match[1]) * 0.2126 + Number(match[2]) * 0.7152 + Number(match[3]) * 0.0722) / 255;
        }

        function override(element, key, value) {
            var saved = originalStyles.get(element);
            if (!saved) originalStyles.set(element, saved = new Map());
            var style = element.style;
            var before = style.getPropertyValue(key), priority = style.getPropertyPriority(key);
            style.setProperty(key, value, 'important');
            saved.set(key, {before:before, priority:priority, applied:style.getPropertyValue(key)});
        }

        function restoreElement(element) {
            var saved = originalStyles.get(element);
            if (!saved) return;
            saved.forEach(function(value, key) {
                // A chapter change may have replaced the site's inline colors.
                // Do not undo those writes when restoring our own overrides.
                if (element.style.getPropertyPriority(key) === 'important' &&
                    element.style.getPropertyValue(key) === value.applied)
                    element.style.setProperty(key, value.before, value.priority);
            });
            originalStyles.delete(element);
        }

        function flushDarkContent() {
            scanTimer = null;
            if (document.hidden || !pendingDarkRoots.size) return;
            var elements = new Set(), changes = [];
            pendingDarkRoots.forEach(function(deep, root) {
                if (!root.isConnected) return;
                for (var parent = root.parentElement; parent; parent = parent.parentElement)
                    if (pendingDarkRoots.get(parent)) return;
                elements.add(root);
                if (!deep) return;
                var walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
                for (var i = 0; i < 2800 && walker.nextNode(); i++) elements.add(walker.currentNode);
            });
            pendingDarkRoots.clear();
            // Restore, measure and write in separate passes. This also reveals
            // a site's own dark theme when it switches class on a reused reader.
            elements.forEach(restoreElement);
            if (elements.has(document.documentElement)) {
                document.documentElement.classList.add('soulo-force-dark');
                override(document.documentElement, 'color-scheme', 'dark');
            }
            elements.forEach(function(element) {
                if (!(element instanceof HTMLElement) || /^(IMG|VIDEO|CANVAS|PICTURE|IFRAME|SOURCE|SCRIPT|LINK|STYLE|META)$/.test(element.tagName)) return;
                var style = getComputedStyle(element);
                var background = luminance(style.backgroundColor), foreground = luminance(style.color);
                var border = luminance(style.borderColor);
                var light = background !== null && background > 0.72;
                if (light || (element === document.documentElement && background === null))
                    changes.push([element, 'background-color', element === document.documentElement ? '#0b0b0d' : background > 0.94 ? '#111113' : '#1c1c1f']);
                if (foreground !== null && foreground < (light ? 0.5 : 0.25))
                    changes.push([element, 'color', '#e7e7eb']);
                if (border !== null && border > 0.72 && style.borderStyle !== 'none')
                    changes.push([element, 'border-color', '#3a3a3f']);
            });
            changes.forEach(function(change) { override(change[0], change[1], change[2]); });
            // Ignore only our synchronous writes, including the restore pass.
            if (observer) observer.takeRecords();
        }

        function queueDarkContent(root, deep) {
            if (!root || root.nodeType !== 1) return;
            if (document.hidden) {
                pendingDarkRoots.clear();
                pendingDarkRoots.set(document.documentElement, true);
                return;
            }
            pendingDarkRoots.set(root, deep || pendingDarkRoots.get(root) || false);
            if (scanTimer === null) scanTimer = setTimeout(flushDarkContent, 60);
        }

        function palette(css) {
            // Ignore transforms, scrolling offsets and other per-frame geometry.
            return (String(css || '').match(/(?:^|;)\\s*(?:background(?:-color)?|color(?:-scheme)?|border-color|--[\\w-]*(?:color|theme|bg)[\\w-]*)\\s*:[^;]*/gi) || []).join('');
        }

        function themeClasses(value) {
            return (value || '').split(/\\s+/).filter(function(name) {
                return /theme|night|dark|light|skin|day/i.test(name);
            }).join(' ');
        }

        function stylesheetLoaded(event) {
            if (event.target.tagName === 'LINK' && event.target.relList.contains('stylesheet'))
                queueDarkContent(document.documentElement, true);
        }

        function observeDarkContent(enabled) {
            if (observer) { observer.disconnect(); observer = null; }
            document.removeEventListener('load', stylesheetLoaded, true);
            clearTimeout(scanTimer); scanTimer = null; pendingDarkRoots.clear();
            if (!enabled || !document.documentElement) return;
            pendingDarkRoots.set(document.documentElement, true);
            flushDarkContent();
            document.addEventListener('load', stylesheetLoaded, true);
            observer = new MutationObserver(function(mutations) {
                mutations.forEach(function(mutation) {
                    var node = mutation.target, attr = mutation.attributeName;
                    if (attr) {
                        var next = node.getAttribute(attr);
                        if (next === mutation.oldValue) return;
                        // Scrolling sites frequently toggle classes on html/body.
                        // Only rescan descendants for changes to a theme or palette.
                        var deep = true;
                        if (attr === 'style') {
                            if (palette(next) === palette(mutation.oldValue)) return;
                        } else if (attr === 'class') {
                            deep = themeClasses(next) !== themeClasses(mutation.oldValue);
                        }
                        queueDarkContent(node, deep);
                        return;
                    }
                    if (node.tagName === 'STYLE' && !node.id.startsWith('soulo-')) queueDarkContent(document.documentElement, true);
                    mutation.addedNodes.forEach(function(child) {
                        if (child.tagName === 'STYLE' && !child.id.startsWith('soulo-')) queueDarkContent(document.documentElement, true);
                        else queueDarkContent(child, true);
                    });
                    mutation.removedNodes.forEach(function(child) {
                        if (child.nodeType !== 1 || child.isConnected) return;
                        restoreElement(child);
                        child.querySelectorAll('[style]').forEach(restoreElement);
                    });
                });
            });
            observer.observe(document.documentElement, {childList:true, subtree:true, attributeOldValue:true,
                attributeFilter:['style','class','data-theme','data-mode','data-color-scheme','data-bs-theme']});
        }

        function setPreferenceStyle(identifier, css, enabled) {
            var style = document.getElementById(identifier);
            if (!enabled) {
                if (style) style.remove();
                return;
            }
            if (!document.documentElement) return;
            if (!style) {
                style = document.createElement('style');
                style.id = identifier;
                document.documentElement.appendChild(style);
            }
            if (style.textContent !== css) style.textContent = css;
        }

        document.addEventListener('visibilitychange', function() {
            if (document.hidden) {
                clearTimeout(scanTimer); scanTimer = null;
            } else {
                flushDarkContent();
            }
        });

        window.__souloApplyWebAppearance = function(config) {
            config = config || {};
            if (!document.documentElement) return;
            var signature = JSON.stringify([!!config.forceDark,
                !!config.reduceMotion, !!config.underlineLinks]);
            if (appliedConfig === signature) return;
            appliedConfig = signature;
            var forceDark = !!config.forceDark;
            if (forceDark !== !!observer) {
                observeDarkContent(forceDark);
                if (!forceDark) {
                    document.documentElement.classList.remove('soulo-force-dark');
                    originalStyles.forEach(function(_, element) { restoreElement(element); });
                }
            }
            setPreferenceStyle(
                'soulo-reduce-motion-style',
                '*,*::before,*::after{animation-duration:.01ms!important;animation-iteration-count:1!important;transition-duration:.01ms!important;scroll-behavior:auto!important}',
                !!config.reduceMotion
            );
            setPreferenceStyle(
                'soulo-underline-links-style',
                'a[href]{text-decoration-line:underline!important;text-decoration-thickness:max(1px,.08em)!important;text-underline-offset:.14em!important}',
                !!config.underlineLinks
            );
        };
    })();
    """

    static func applyWebAppearance(
        forceDark: Bool,
        reduceMotion: Bool,
        underlineLinks: Bool
    ) -> String {
        """
        \(webAppearanceBootstrap)
        window.__souloApplyWebAppearance && window.__souloApplyWebAppearance({
            forceDark: \(forceDark ? "true" : "false"),
            reduceMotion: \(reduceMotion ? "true" : "false"),
            underlineLinks: \(underlineLinks ? "true" : "false")
        });
        """
    }

    /// Adds conservative ARIA metadata to third-party pages without changing
    /// their layout or click behavior. Search engines frequently render result
    /// cards as generic containers, which makes direct-touch navigation vague
    /// or skips the card entirely in VoiceOver.
    static let accessibilityEnhancements = """
    (function() {
        if (window.__souloAccessibilityInstalled) {
            if (typeof window.__souloAccessibilityScan === 'function') {
                window.__souloAccessibilityScan();
            }
            return;
        }
        window.__souloAccessibilityInstalled = true;

        var updates = [];
        function attribute(element, name, value) { updates.push([element, name, value]); }
        function candidates(root, selector) {
            var found = Array.from(root.querySelectorAll(selector));
            if (root instanceof Element && root.matches(selector)) found.unshift(root);
            return found;
        }
        function visible(element) {
            if (!element || !element.getBoundingClientRect) return false;
            var style = window.getComputedStyle(element);
            if (style.display === 'none' || style.visibility === 'hidden') return false;
            var rect = element.getBoundingClientRect();
            return rect.width > 1 && rect.height > 1;
        }

        function cleanText(value) {
            return String(value || '').replace(/\\s+/g, ' ').trim();
        }

        function accessibleName(element) {
            if (!element) return '';
            var explicit = cleanText(
                element.getAttribute('aria-label') ||
                element.getAttribute('title') ||
                element.getAttribute('alt')
            );
            if (explicit) return explicit;
            var labelledBy = element.getAttribute('aria-labelledby');
            if (labelledBy) {
                var labelledText = labelledBy.split(/\\s+/).map(function(identifier) {
                    var label = document.getElementById(identifier);
                    return label ? cleanText(label.innerText || label.textContent) : '';
                }).filter(Boolean).join(' ');
                if (labelledText) return labelledText;
            }
            var image = element.querySelector && element.querySelector('img[alt]');
            var text = cleanText(element.innerText || element.textContent);
            return text || (image ? cleanText(image.getAttribute('alt')) : '');
        }

        function labelInteractiveElements(root) {
            var elements = candidates(root,
                'a[href], button, input, select, textarea, [role="button"], [role="link"]'
            );
            Array.prototype.forEach.call(elements, function(element) {
                if (accessibleName(element) || !visible(element)) return;
                var icon = element.querySelector && element.querySelector('img[alt], svg[aria-label]');
                var name = icon && cleanText(
                    icon.getAttribute('alt') || icon.getAttribute('aria-label')
                );
                if (name) attribute(element, 'aria-label', name);
            });
        }

        function markResultCards(root) {
            var selectors = [
                'article', '[role="article"]',
                '.search-result', '[class*="search-result"]',
                '[data-testid*="result"]'
            ];
            var host = String(location.hostname || '').toLowerCase();
            var path = String(location.pathname || '').toLowerCase();
            if (host.indexOf('google.') >= 0) selectors.push('.g', '[data-snhf="0"]');
            if (host.indexOf('bing.com') >= 0) selectors.push('.b_algo');
            if (/search|result|query/.test(path)) selectors.push('.result');
            var cards;
            try { cards = candidates(root, selectors.join(',')); } catch (_) { return; }
            Array.prototype.forEach.call(cards, function(card) {
                if (card.hasAttribute('aria-label') || !visible(card)) return;
                var primary = card.querySelector('h1, h2, h3, [role="heading"], a[href]');
                var label = accessibleName(primary);
                if (!label) return;
                if (!card.hasAttribute('role') && card.tagName !== 'ARTICLE') {
                    attribute(card, 'role', 'group');
                }
                attribute(card, 'aria-label', label);
                attribute(card, 'data-soulo-accessible-result', 'true');
            });
        }

        function markResultHeadings(root) {
            var selectors = [
                '.g h3', '.b_algo h2', '.result h2', '.result h3',
                '.search-result h2', '.search-result h3',
                '[class*="search-result"] h2', '[class*="search-result"] h3'
            ];
            var headings;
            try { headings = candidates(root, selectors.join(',')); } catch (_) { return; }
            Array.prototype.forEach.call(headings, function(heading) {
                if ((heading.hasAttribute('role') && heading.hasAttribute('aria-level')) || !visible(heading)) return;
                if (!heading.hasAttribute('role')) attribute(heading, 'role', 'heading');
                if (!heading.hasAttribute('aria-level')) attribute(heading, 'aria-level', '2');
            });
        }

        function markClickableContainers(root) {
            var elements = candidates(root,'[onclick]:not(a):not(button):not(input)');
            Array.prototype.forEach.call(elements, function(element) {
                if (element.hasAttribute('role') || !visible(element)) return;
                var name = accessibleName(element);
                if (!name || name.length > 180) return;
                attribute(element, 'role', 'button');
                attribute(element, 'tabindex', '0');
                attribute(element, 'aria-label', name);
            });
        }

        window.__souloAccessibilityScan = function(root = document) {
            if (document.hidden) return;
            updates = [];
            labelInteractiveElements(root);
            markResultCards(root);
            markResultHeadings(root);
            markClickableContainers(root);
            // Read the whole batch before writing accessibility metadata. Search
            // cards otherwise alternate layout reads and DOM invalidation.
            updates.forEach(function(change) { change[0].setAttribute(change[1], change[2]); });
            updates = [];
        };

        window.__souloAccessibilityScan();

        var pendingRoots = new Set();
        function installObserver() {
            if (document.hidden || !document.body || window.__souloAccessibilityObserver) return;
            window.__souloAccessibilityObserver = new MutationObserver(function(mutations) {
                mutations.forEach(function(mutation) {
                    Array.from(mutation.addedNodes).forEach(function(node) {
                        if (!(node instanceof Element) || node.closest('[data-soulo-video-rotate],#soulo-episode-dock,[data-soulo-hold-speed]')) return;
                        for (var root of pendingRoots) {
                            if (root.contains(node)) return;
                            if (node.contains(root)) pendingRoots.delete(root);
                        }
                        pendingRoots.add(node);
                    });
                });
                if (!pendingRoots.size) return;
                clearTimeout(window.__souloAccessibilityTimer);
                window.__souloAccessibilityTimer = setTimeout(function() {
                    pendingRoots.forEach(function(root) { if (root.isConnected) window.__souloAccessibilityScan(root); });
                    pendingRoots.clear();
                }, 300);
            });
            window.__souloAccessibilityObserver.observe(document.body, {
                childList: true,
                subtree: true
            });
        }

        document.addEventListener('visibilitychange', function() {
            if (document.hidden) {
                clearTimeout(window.__souloAccessibilityTimer); pendingRoots.clear();
                if (window.__souloAccessibilityObserver) window.__souloAccessibilityObserver.disconnect();
                window.__souloAccessibilityObserver = null;
            } else {
                window.__souloAccessibilityScan(); installObserver();
            }
        });

        installObserver();
        if (!document.body) {
            document.addEventListener('DOMContentLoaded', installObserver, { once: true });
        }
    })();
    """

    static let blankPageProbe = """
    (function() {
        var body = document.body;
        var text = body ? String(body.innerText || body.textContent || '').replace(/\\s+/g, '') : '';
        var visibleElementCount = 0;
        var ignoredTags = { SCRIPT: true, STYLE: true, LINK: true, META: true, NOSCRIPT: true, TEMPLATE: true };
        if (body) {
            var elements = body.getElementsByTagName('*');
            for (var i = 0; i < elements.length && i < 800; i++) {
                var el = elements[i];
                if (ignoredTags[el.tagName]) continue;
                var style = window.getComputedStyle(el);
                if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) continue;
                var rect = el.getBoundingClientRect();
                if (rect.width > 1 && rect.height > 1) {
                    visibleElementCount++;
                    if (visibleElementCount > 0) break;
                }
            }
        }
        return {
            readyState: document.readyState,
            titleLength: String(document.title || '').trim().length,
            textLength: text.length,
            bodyChildCount: body ? body.children.length : 0,
            bodyHTMLLength: body ? body.innerHTML.length : 0,
            visibleElementCount: visibleElementCount,
            location: location.href
        };
    })();
    """

    enum InstallBannerContent {
        case extensionStore, userScriptCatalog
    }

    static func extensionInstallBridge(
        title: String,
        message: String,
        installButton: String,
        installingButton: String,
        logoDataURL: String,
        installedButton: String = "Installed",
        collapseLabel: String = "Less",
        expandLabel: String = "More",
        content: InstallBannerContent = .extensionStore,
        selectLabel: String = "Select"
    ) -> String {
        let escapedTitle = title.escapedForJavaScriptString
        let escapedMessage = message.escapedForJavaScriptString
        let escapedInstallButton = installButton.escapedForJavaScriptString
        let escapedInstallingButton = installingButton.escapedForJavaScriptString
        let escapedLogoDataURL = logoDataURL.escapedForJavaScriptString
        let escapedInstalledButton = installedButton.escapedForJavaScriptString
        let escapedCollapseLabel = collapseLabel.escapedForJavaScriptString
        let escapedExpandLabel = expandLabel.escapedForJavaScriptString
        let escapedSelectLabel = selectLabel.escapedForJavaScriptString
        return """
    (function() {
        if (window.__souloExtensionInstallBridgeInstalled) return;
        window.__souloExtensionInstallBridgeInstalled = true;

        var isUserScriptCatalog = \(content == .userScriptCatalog);
        var catalogHost = location.hostname.toLowerCase();
        var catalogSelectors = {
            'greasyfork.org': 'a.install-link[href]',
            'openuserjs.org': 'a[href^="/install/"]',
            'userscript.zone': '.script_actions .install a[href^="/go/"]',
            'www.userscript.zone': '.script_actions .install a[href^="/go/"]',
            'github.com': 'a[data-testid="raw-button"][href], a[href^="https://raw.githubusercontent.com/"]'
        };
        var catalogSelector = isUserScriptCatalog && Object.prototype.hasOwnProperty.call(catalogSelectors, catalogHost)
            ? catalogSelectors[catalogHost] : null;

        function userScriptOptions() {
            if (!catalogSelector) return [];
            var options = new Map();
            for (var link of document.querySelectorAll(catalogSelector)) {
                if (link.protocol !== 'https:' || link.username || link.password) continue;
                var zoneRedirect = (catalogHost === 'userscript.zone' || catalogHost === 'www.userscript.zone')
                    && link.hostname === catalogHost && link.pathname.startsWith('/go/');
                if (!zoneRedirect && !link.pathname.toLowerCase().endsWith('.user.js')) continue;
                var key = link.href;
                if (catalogHost === 'openuserjs.org') key = key.replace(/\\.min\\.user\\.js(?=[?#]|$)/i, '.user.js');
                if (options.has(key) && key !== link.href) continue;

                var entry = zoneRedirect ? link.closest('.script') : null;
                var heading = entry?.querySelector('.name');
                var version = entry?.querySelector('.version');
                var filename = link.pathname.split('/').pop().replace(/\\.user\\.js$/i, '');
                try { filename = decodeURIComponent(filename); } catch (_) {}
                var name = heading?.textContent.trim() || (zoneRedirect ? link.textContent.trim() : filename);
                if (version?.textContent.trim()) name += ' · ' + version.textContent.trim();
                options.set(key, {url:link.href, name:name});
            }
            return [...options.values()];
        }

        function supportedExtensionPage() {
            var host = String(location.hostname || '').toLowerCase();
            var path = String(location.pathname || '');
            if (host === 'chromewebstore.google.com' || host === 'chrome.google.com') {
                return /\\/detail\\/[^/]+\\/[a-p]{32}(?:\\/|$)/i.test(path);
            }
            if (host === 'microsoftedge.microsoft.com') {
                return /\\/addons\\/detail\\/[^/]+\\/[a-z]{32}(?:\\/|$)/i.test(path);
            }
            if (host === 'addons.mozilla.org' || host === 'www.addons.mozilla.org') {
                return /\\/firefox\\/addon\\/[A-Za-z0-9._-]+(?:\\/|$)/i.test(path);
            }
            return false;
        }

        function supportedStoreHost() {
            var host = String(location.hostname || '').toLowerCase();
            return host === 'chromewebstore.google.com'
                || host === 'chrome.google.com'
                || host === 'microsoftedge.microsoft.com'
                || host === 'addons.mozilla.org'
                || host === 'www.addons.mozilla.org';
        }

        function requestInstall(button) {
            var handler = window.webkit && window.webkit.messageHandlers
                && window.webkit.messageHandlers.souloExtensionInstaller;
            if (!handler || !supportedExtensionPage()) return;
            handler.postMessage({ pageURL: String(location.href || '') });
        }

        var installButton, scriptPicker, subtitle, scriptOptionsKey = '', collapsed = false, lastPageURL = '';
        window.__souloSetExtensionInstallStatus = function(pageURL, installed) {
            if (pageURL !== location.href || !installButton) return;
            installButton.disabled = !!installed;
            installButton.textContent = installed ? '\(escapedInstalledButton)' : '\(escapedInstallButton)';
            installButton.dataset.installed = String(!!installed);
        };
        function queryStatus() {
            var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.souloExtensionInstaller;
            if (handler && supportedExtensionPage()) handler.postMessage({action:'status', pageURL:location.href});
        }
        function addInstallBar() {
            collapsed = false;
            var host = document.createElement('div');
            host.id = '__soulo-extension-install-host';
            host.style.cssText = 'all:initial;position:fixed;z-index:2147483647;left:12px;right:12px;top:max(10px,env(safe-area-inset-top));pointer-events:none;';
            var shadow = host.attachShadow ? host.attachShadow({mode:'closed'}) : host;
            var bar = document.createElement('div');
            bar.setAttribute('role', 'banner');
            bar.style.cssText = 'box-sizing:border-box;display:flex;align-items:center;gap:12px;width:100%;max-width:760px;margin:0 auto;padding:10px 11px 10px 14px;border:1px solid rgba(128,128,128,.24);border-radius:16px;color:#111;background:rgba(250,250,252,.94);box-shadow:0 8px 28px rgba(0,0,0,.16);backdrop-filter:blur(22px);-webkit-backdrop-filter:blur(22px);font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;pointer-events:auto;';
            if (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) {
                bar.style.color = '#f5f5f7';
                bar.style.background = 'rgba(35,35,38,.94)';
                bar.style.borderColor = 'rgba(255,255,255,.13)';
            }
            var icon = document.createElement('img');
            icon.src = '\(escapedLogoDataURL)';
            icon.alt = '';
            icon.draggable = false;
            icon.setAttribute('aria-hidden', 'true');
            icon.style.cssText = 'box-sizing:border-box;display:block;flex:0 0 34px;width:34px;height:34px;border:1px solid rgba(128,128,128,.18);border-radius:10px;object-fit:cover;background:#fff;box-shadow:0 2px 7px rgba(0,0,0,.12);';
            var copy = document.createElement('div');
            copy.style.cssText = 'min-width:0;flex:1;';
            var title = document.createElement('div');
            title.textContent = '\(escapedTitle)';
            title.style.cssText = 'overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:14px;font-weight:700;line-height:18px;';
            var message = document.createElement('div');
            subtitle = message;
            message.textContent = '\(escapedMessage)';
            message.style.cssText = 'overflow:hidden;text-overflow:ellipsis;white-space:nowrap;margin-top:1px;opacity:.66;font-size:11px;font-weight:450;line-height:15px;';
            var button = document.createElement(isUserScriptCatalog ? 'a' : 'button');
            installButton = button;
            if (!isUserScriptCatalog) button.type = 'button';
            button.textContent = '\(escapedInstallButton)';
            button.style.cssText = 'all:unset;box-sizing:border-box;flex:0 0 auto;min-height:34px;padding:0 14px;border-radius:10px;color:white;background:\(AppTheme.accentCSS(for: .light));cursor:pointer;font-size:13px;font-weight:700;text-align:center;-webkit-tap-highlight-color:transparent;';
            if (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) {
                button.style.backgroundColor = '\(AppTheme.accentCSS(for: .dark))';
            }
            if (isUserScriptCatalog) button.style.lineHeight = '34px';
            button.addEventListener('click', function(event) {
                event.stopPropagation();
                if (isUserScriptCatalog) {
                    if (!userScriptOptions().some(function(item) { return item.url === scriptPicker.value; })) {
                        event.preventDefault();
                    }
                } else {
                    event.preventDefault();
                    requestInstall(button);
                }
            });
            var toggle = document.createElement('button');
            toggle.type = 'button';
            toggle.style.cssText = 'all:unset;box-sizing:border-box;flex:0 0 34px;width:34px;height:34px;cursor:pointer;text-align:center;font-size:20px;touch-action:none;';
            toggle.textContent = '−';
            toggle.setAttribute('aria-label', '\(escapedCollapseLabel)');
            toggle.setAttribute('aria-expanded', 'true');
            var drag = null, moved = false;
            toggle.addEventListener('pointerdown', function(e) {
                drag = {x:e.clientX,y:e.clientY,left:host.getBoundingClientRect().left,top:host.getBoundingClientRect().top};
                moved = false;
                toggle.setPointerCapture(e.pointerId);
            });
            toggle.addEventListener('pointermove', function(e) {
                if (!drag) return;
                var dx = e.clientX-drag.x, dy = e.clientY-drag.y;
                if (Math.abs(dx)+Math.abs(dy)>6) moved = true;
                if (!moved) return;
                var width = bar.getBoundingClientRect().width;
                host.style.right = 'auto'; host.style.width = width+'px';
                host.style.left = Math.max(8, Math.min(innerWidth-width-8,drag.left+dx))+'px';
                host.style.top = Math.max(8, Math.min(innerHeight-bar.offsetHeight-8,drag.top+dy))+'px';
            });
            toggle.addEventListener('pointerup', function(){drag=null;});
            toggle.addEventListener('pointercancel', function(){drag=null;moved=true;});
            toggle.addEventListener('click', function(e) {
                e.preventDefault();e.stopPropagation();
                if (moved) {moved=false;return;}
                collapsed = !collapsed;
                for (var el of [icon,copy,button]) el.style.display = collapsed ? 'none' : '';
                bar.style.gap = collapsed ? '0' : '12px';
                bar.style.padding = collapsed ? '5px' : '10px 11px 10px 14px';
                host.style.right = collapsed ? 'auto' : '12px';
                host.style.left = '12px'; host.style.width = collapsed ? '44px' : 'auto';
                toggle.textContent = collapsed ? '+' : '−';
                toggle.setAttribute('aria-label', collapsed ? '\(escapedExpandLabel)' : '\(escapedCollapseLabel)');
                toggle.setAttribute('aria-expanded', String(!collapsed));
            });
            copy.appendChild(title);
            copy.appendChild(message);
            if (isUserScriptCatalog) {
                scriptPicker = document.createElement('select');
                scriptPicker.setAttribute('aria-label', '\(escapedSelectLabel)');
                scriptPicker.style.cssText = 'width:100%;margin-top:3px;font:inherit;font-size:12px;';
                scriptPicker.addEventListener('change', updateScriptInstallLink);
                copy.appendChild(scriptPicker);
            }
            bar.appendChild(icon);
            bar.appendChild(copy);
            bar.appendChild(button);
            bar.appendChild(toggle);
            shadow.appendChild(bar);
            (document.documentElement || document.body).appendChild(host);
        }

        function updateScriptInstallLink() {
            var selectedURL = scriptPicker.value;
            if (selectedURL) {
                installButton.href = 'soulo://install-userscript?url=' + encodeURIComponent(selectedURL);
                installButton.removeAttribute('aria-disabled');
            } else {
                installButton.removeAttribute('href');
                installButton.setAttribute('aria-disabled', 'true');
            }
            installButton.style.opacity = selectedURL ? '1' : '.5';
        }

        function syncScriptOptions(options) {
            var key = JSON.stringify(options);
            if (key === scriptOptionsKey) return;
            scriptOptionsKey = key;
            var previous = scriptPicker.value;
            scriptPicker.replaceChildren();
            var multiple = options.length > 1;
            scriptPicker.hidden = !multiple;
            subtitle.hidden = multiple;
            if (multiple) scriptPicker.appendChild(new Option('\(escapedSelectLabel)', ''));
            for (var option of options) scriptPicker.appendChild(new Option(option.name, option.url));
            if (multiple && options.some(function(item) { return item.url === previous; })) scriptPicker.value = previous;
            updateScriptInstallLink();
        }

        function syncInstallBar() {
            var host = document.getElementById('__soulo-extension-install-host');
            var options = isUserScriptCatalog ? userScriptOptions() : [];
            if (isUserScriptCatalog ? !options.length : !supportedExtensionPage()) {
                if (host) host.remove();
                return;
            }
            if (!host) { addInstallBar(); lastPageURL = ''; scriptOptionsKey = ''; }
            if (isUserScriptCatalog) {
                syncScriptOptions(options);
            } else if (lastPageURL !== location.href) {
                lastPageURL = location.href;
                window.__souloSetExtensionInstallStatus(location.href, false);
                queryStatus();
            }
        }

        if (!isUserScriptCatalog) document.addEventListener('click', function(event) {
            if (event.composedPath().some(function(el){return el && el.id === '__soulo-extension-install-host';})) return;
            var target = event.target;
            if (target && target.nodeType !== 1) target = target.parentElement;
            var control = target && target.closest ? target.closest('button, a, [role="button"]') : null;
            if (!control) return;

            if (!supportedExtensionPage()) return;
            var label = String(
                control.innerText || control.textContent || control.getAttribute('aria-label') || ''
            ).replace(/\\s+/g, ' ').trim().toLowerCase();
            var installLabel = /add to chrome|add to edge|add to firefox|add extension|install|安装|添加至?\\s*(chrome|edge|firefox)|添加扩展|获取/.test(label);
            if (!installLabel) return;
            event.preventDefault();
            event.stopImmediatePropagation();
            requestInstall(control);
        }, true);

        if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', syncInstallBar, {once:true});
        } else {
            syncInstallBar();
        }

        if (isUserScriptCatalog ? catalogSelector : supportedStoreHost()) {
            var routeTimer = 0;
            var scheduleSync = function() {
                window.clearTimeout(routeTimer);
                routeTimer = window.setTimeout(syncInstallBar, 80);
            };
            window.addEventListener('pageshow', isUserScriptCatalog ? scheduleSync : queryStatus);
            if (isUserScriptCatalog && catalogHost === 'github.com') document.addEventListener('turbo:load', scheduleSync);
            window.addEventListener('popstate', scheduleSync);
            window.addEventListener('hashchange', scheduleSync);
            var root = document.body || document.documentElement;
            if (root) {
                new MutationObserver(scheduleSync).observe(root, {childList:true, subtree:true});
            }
        }
    })();
    """
    }

    static let downloadBridge = """
    (function() {
        if (window.__souloDownloadBridgeInstalled) return;
        window.__souloDownloadBridgeInstalled = true;

        var activeDownloads = Object.create(null);
        var chunkSize = 256 * 1024;
        var maximumGeneratedFileSize = 256 * 1024 * 1024;

        function post(payload) {
            try {
                var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.souloDownload;
                if (!handler) return Promise.reject(new Error('native download handler unavailable'));
                return Promise.resolve(handler.postMessage(payload));
            } catch (error) {
                return Promise.reject(error);
            }
        }

        function normalizedFilename(value) {
            var name = String(value || '').trim();
            if (!name) return 'Download';
            try { name = decodeURIComponent(name); } catch (_) {}
            return name.split('/').pop() || 'Download';
        }

        function filenameFor(anchor, href) {
            var explicitName = anchor && (anchor.getAttribute('download') || anchor.download);
            if (explicitName) return normalizedFilename(explicitName);
            try {
                var pathname = new URL(href, location.href).pathname;
                var candidate = pathname.split('/').pop();
                if (candidate) return normalizedFilename(candidate);
            } catch (_) {}
            return 'Download';
        }

        function downloadID() {
            if (window.crypto && typeof window.crypto.randomUUID === 'function') {
                return window.crypto.randomUUID();
            }
            return String(Date.now()) + '-' + Math.random().toString(36).slice(2);
        }

        function readSlice(blob) {
            return new Promise(function(resolve, reject) {
                var reader = new FileReader();
                reader.onload = function() { resolve(reader.result); };
                reader.onerror = function() { reject(reader.error || new Error('read failed')); };
                reader.readAsArrayBuffer(blob);
            });
        }

        function base64ForArrayBuffer(buffer) {
            var bytes = new Uint8Array(buffer);
            var binary = '';
            var batchSize = 0x8000;
            for (var offset = 0; offset < bytes.length; offset += batchSize) {
                var batch = bytes.subarray(offset, Math.min(offset + batchSize, bytes.length));
                binary += String.fromCharCode.apply(null, batch);
            }
            return btoa(binary);
        }

        window.__souloCancelDownloads = function() {
            Object.keys(activeDownloads).forEach(function(identifier) {
                activeDownloads[identifier] = false;
            });
        };

        window.__souloCancelDownload = function(identifier) {
            if (Object.prototype.hasOwnProperty.call(activeDownloads, identifier)) {
                activeDownloads[identifier] = false;
            }
        };

        async function exportURL(href, filename) {
            filename = normalizedFilename(filename);
            var identifier = downloadID();
            activeDownloads[identifier] = true;

            try {
                await post({
                    type: 'started',
                    downloadID: identifier,
                    filename: filename,
                    sourceURL: location.href
                });

                var response = await fetch(href);
                var blob = await response.blob();
                if (blob.size > maximumGeneratedFileSize) throw new Error('file too large');

                var chunkIndex = 0;
                for (var offset = 0; offset < blob.size; offset += chunkSize) {
                    if (!activeDownloads[identifier]) throw new Error('download canceled');
                    var buffer = await readSlice(blob.slice(offset, Math.min(offset + chunkSize, blob.size)));
                    if (!activeDownloads[identifier]) throw new Error('download canceled');
                    await post({
                        type: 'chunk',
                        downloadID: identifier,
                        index: chunkIndex,
                        base64: base64ForArrayBuffer(buffer)
                    });
                    chunkIndex += 1;
                }

                if (!activeDownloads[identifier]) throw new Error('download canceled');
                await post({
                    type: 'finished',
                    downloadID: identifier,
                    chunkCount: chunkIndex
                });
            } catch (error) {
                try {
                    await post({
                        type: 'failed',
                        downloadID: identifier,
                        filename: filename,
                        message: String(error || '')
                    });
                } catch (_) {}
            } finally {
                delete activeDownloads[identifier];
            }
        }

        document.addEventListener('click', function(event) {
            var target = event.target;
            if (target && target.nodeType !== 1) target = target.parentElement;
            var anchor = target && target.closest ? target.closest('a[href]') : null;
            if (!anchor) return;

            var href = String(anchor.href || anchor.getAttribute('href') || '');
            var isGeneratedFile = href.indexOf('blob:') === 0 || href.indexOf('data:') === 0;
            if (!isGeneratedFile) return;

            event.preventDefault();
            event.stopImmediatePropagation();
            exportURL(href, filenameFor(anchor, href));
        }, true);
    })();
    """

    /// Dismiss initial loading feedback when content can actually paint, even
    /// if an analytics request or a distant image keeps the load event pending.
    static let pageContentReady = #"""
    (() => {
        let sent = false, scheduled = false, restored = false, restoreFrame = null;
        function hasContent(body) {
            // Reject empty app shells without extracting text or forcing
            // layout on a whole article. Leave complex layouts to WebKit.
            const nodes = document.createTreeWalker(body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
            for (let i = 0; i < 48; i++) {
                const node = nodes.nextNode();
                if (!node) return false;
                if (node.nodeType === Node.TEXT_NODE) {
                    if (!/^(SCRIPT|STYLE|NOSCRIPT)$/.test(node.parentNode.nodeName) && /\S/.test(node.data)) return true;
                } else if (node.matches('img,svg,video,canvas,iframe,input:not([type=hidden]),button,textarea,select,object,embed')) {
                    return true;
                }
            }
            return true;
        }
        function check() {
            scheduled = false;
            if (sent || !document.body) return;
            const body = document.body;
            if (!restored && !hasContent(body)) return;
            if (!body.getBoundingClientRect().height) {
                const children = body.children;
                const limit = Math.min(children.length, 32);
                let i = 0;
                while (i < limit && !children[i].getBoundingClientRect().height) i++;
                if (i === limit) return;
            }
            sent = true; observer.disconnect();
            window.__souloPageHasVisibleContent = true;
            try { window.webkit.messageHandlers.souloPageReady.postMessage({visible:true, restored}); } catch (_) {}
        }
        function schedule() {
            if (!sent && !scheduled) {
                scheduled = true;
                requestAnimationFrame(check);
                // Do not use a timer fallback: parser-blocking resources can
                // leave a laid-out document unpainted. Use a rendering callback
                // or completed parsing, never elapsed time alone.
            }
        }
        function parsedContentReady() {
            // A pending async resource can delay animation callbacks even after
            // parsing completes. DOMContentLoaded is a separate readiness signal;
            // unlike a timer, it cannot bypass a parser-blocking script. Wait for
            // applicable stylesheets too, so an unstyled layout is not enough.
            if (sent || document.readyState === 'loading') return;
            const pendingStyles = [...document.querySelectorAll('link[rel~="stylesheet"]')].some(link =>
                !link.disabled && !link.sheet && (!link.media || matchMedia(link.media).matches));
            if (!pendingStyles) check();
        }
        const observer = new MutationObserver(schedule);
        observer.observe(document, {childList:true,subtree:true});
        document.addEventListener('DOMContentLoaded', parsedContentReady, {once:true});
        document.addEventListener('load', () => { schedule(); parsedContentReady(); }, true);
        window.addEventListener('pageshow', event => {
            if (event.persisted) {
                // pageshow precedes the first restored paint. Keep the native
                // preview through that paint, even when load fires in between.
                if (restoreFrame !== null) cancelAnimationFrame(restoreFrame);
                sent = true;
                restored = event.isTrusted;
                restoreFrame = requestAnimationFrame(() => {
                    restoreFrame = requestAnimationFrame(() => {
                        restoreFrame = null;
                        sent = false;
                        check();
                    });
                });
                return;
            }
            schedule();
            parsedContentReady();
        });
        window.addEventListener('pagehide', () => {
            observer.disconnect();
            if (restoreFrame !== null) cancelAnimationFrame(restoreFrame);
            restoreFrame = null;
        });
        schedule();
    })();
    """#

    static let textSelection = #"""
    (() => {
        \#(WebCompatibilityService.verificationContextDetectionScript)
        if (isVerificationResourceContext()) return;
        if (window.__souloTextSelection) return;
        window.__souloTextSelection = true;
        const excluded = 'input,textarea,select,button,video,audio,[contenteditable]:not([contenteditable="false"]),[role="textbox"],[role="slider"],[role="button"],[data-soulo-video-rotate]';
        const css = ':where(html,body,body *):not(img):not(:is(' + excluded + ')):not(:is(' + excluded + ') *){-webkit-user-select:text!important;user-select:text!important;-webkit-touch-callout:default!important}img{-webkit-touch-callout:none!important;-webkit-user-select:none!important;user-select:none!important}a[href] img{-webkit-touch-callout:default!important}';
        function install(root) {
            if (!root || root.querySelector('style[data-soulo-selection]')) return;
            const style = document.createElement('style'); style.dataset.souloSelection = ''; style.textContent = css;
            (root === document ? document.documentElement : root)?.append(style);
        }
        function unlock(event) {
            if (!event.isTrusted) return;
            const target = event.composedPath()[0];
            if (!(target instanceof Element) || target.closest(excluded)) return;
            if (target.closest('img')) {
                const link = target.closest('a[href]');
                const usesWebKitMenu = link && /^https?:/.test(link.href);
                target.style.setProperty('-webkit-touch-callout', usesWebKitMenu ? 'default' : 'none', 'important');
                target.style.setProperty('-webkit-user-select', 'none', 'important');
                return;
            }
            // WebKit decides selection eligibility at touch-down, so a delayed
            // unlock breaks long presses on inline user-select:none!important.
            // Read first and only override properties actually blocking text.
            // Ordinary taps and pans must not restyle all their ancestors.
            const changes = [];
            for (let element=target,depth=0;element&&depth<32;depth++,element=element.parentElement||element.getRootNode()?.host) {
                const style=getComputedStyle(element);
                const selection=style.webkitUserSelect==='none'||style.userSelect==='none';
                const callout=style.webkitTouchCallout==='none';
                if (selection || callout) changes.push({element,selection,callout});
                if (element.shadowRoot) install(element.shadowRoot);
            }
            for (const {element,selection,callout} of changes) {
                if (selection) {
                    element.style.setProperty('-webkit-user-select','text','important');
                    element.style.setProperty('user-select','text','important');
                }
                if (callout) element.style.setProperty('-webkit-touch-callout','default','important');
            }
        }
        window.addEventListener(typeof PointerEvent==='undefined' ? 'touchstart' : 'pointerdown',unlock,{capture:true,passive:true});
        for (const name of ['selectstart', 'copy', 'contextmenu']) window.addEventListener(name, event => {
            const target = event.composedPath()[0];
            if (event.isTrusted && target instanceof Element && !target.closest(excluded)) event.stopImmediatePropagation();
        }, true);
        if (document.documentElement) install(document);
        else new MutationObserver((_, observer) => {
            if (document.documentElement) { install(document); observer.disconnect(); }
        }).observe(document, {childList:true});
    })();
    """#

    static let contextMenuResourceTracking = #"""
    (function() {
        if (window.__souloContextResourceTrackingInstalled) return;
        window.__souloContextResourceTrackingInstalled = true;
        let timer, start, reported = false;
        function address(value) {
            if (!value) return '';
            try {
                const url = new URL(value, document.baseURI).href;
                return /^(https?:|blob:|data:image\/)/i.test(url) ? url : '';
            } catch (_) { return ''; }
        }
        function resource(kind, value) {
            const url = address(value);
            if (!url) return null;
            const result = { kind, url };
            try { result.filename = decodeURIComponent(new URL(url).pathname.split('/').pop() || ''); } catch (_) {}
            return result;
        }
        function contains(node, x, y) {
            if (!node?.isConnected) return false;
            const box = node.getBoundingClientRect();
            return box.width > 0 && box.height > 0 && x >= box.left && x < box.right && y >= box.top && y < box.bottom;
        }
        function nearbyImage(target, x, y) {
            // Media with pointer-events:none can be underneath an interactive sibling.
            // Check only nearby children whose visual bounds include the press.
            for (let node = target, depth = 0; node && node !== document.body && depth < 4; node = node.parentElement, ++depth) {
                if (!contains(node, x, y)) continue;
                for (let index = 0; index < node.children.length && index < 16; ++index) {
                    const child = node.children[index];
                    const image = child.matches('img, image') ? child : child.matches('picture, figure')
                        ? child.querySelector(':scope > img, :scope > picture > img') : null;
                    if (!contains(image, x, y)) continue;
                    const style = getComputedStyle(image);
                    if (style.visibility === 'visible' && Number(style.opacity) > 0) return image;
                }
            }
            return null;
        }
        function imageAt(elements, target, x, y) {
            const image = elements.map(node => node.closest?.('img, image')).find(node => contains(node, x, y))
                || nearbyImage(target, x, y);
            const hit = resource('image', image && (image.currentSrc || image.src || image.dataset.src || image.href?.baseVal));
            if (hit) {
                if (image.naturalWidth && image.naturalHeight) hit.imageAspectRatio = image.naturalWidth / image.naturalHeight;
                return hit;
            }
            for (const node of elements.slice(0, 8)) {
                const background = getComputedStyle(node).backgroundImage.match(/url\(["']?([^"')]+)["']?\)/);
                const backgroundHit = resource('image', background?.[1]);
                if (backgroundHit) return backgroundHit;
            }
            return null;
        }
        function report(x, y, eventTarget) {
            const elements = document.elementsFromPoint(x, y).slice(0, 24);
            const target = eventTarget?.nodeType === 1 ? eventTarget : elements[0];
            if (target?.closest?.('input, textarea, select, [contenteditable]:not([contenteditable="false"])')) {
                send({editable: true}); return;
            }
            const link = target?.closest?.('a[href], area[href]') || elements.map(node => node.closest('a[href]')).find(Boolean);
            const hitStack = target ? [target, ...elements] : elements;
            const image = imageAt(hitStack, target, x, y);
            const video = hitStack.map(node => node.closest?.('video')).find(node => contains(node, x, y));
            const audio = target?.closest?.('audio');
            const file = link && (link.hasAttribute('download') || /\.(pdf|docx?|xlsx?|pptx?|zip|rar|7z|tar|gz|csv|epub)(?:$|[?#])/i.test(link.href))
                ? resource('file', link.href) : null;
            if (video && !video.dataset.souloMediaId) video.dataset.souloMediaId = crypto.randomUUID?.() || String(Date.now());
            // Decide at long-press time, not during normal scrolling. No selected
            // text crosses the bridge. A nearby caret alone is not a text hit.
            let textHit = false;
            if (!link && !image && !video && !audio) {
                const caret = document.caretRangeFromPoint?.(x, y);
                const node = caret?.startContainer;
                if (node?.nodeType === Node.TEXT_NODE && node.length) {
                    const offset = caret.startOffset;
                    caret.setStart(node, Math.max(0, offset - 1));
                    caret.setEnd(node, Math.min(node.length, offset + 1));
                    textHit = !!caret.toString().trim() && Array.from(caret.getClientRects()).some(r =>
                        x >= r.left && x <= r.right && y >= r.top && y <= r.bottom);
                }
            }
            send({textHit, linkURL: link?.href, image, resource: file || resource('audio', audio?.currentSrc || audio?.src),
                videoToken: video?.dataset.souloMediaId, videoRate: video?.playbackRate});
        }
        function send(value) {
            try { window.webkit.messageHandlers.souloContextResource.postMessage(value); } catch (_) {}
        }
        function cancel(event) {
            clearTimeout(timer);
            start = null;
            if (reported && event?.type !== 'touchcancel') send({clear: true});
            reported = false;
        }
        document.addEventListener('touchstart', event => {
            cancel();
            if (!event.isTrusted || event.touches.length !== 1) return;
            const touch = event.touches[0];
            start = touch;
            const target = event.composedPath()[0];
            timer = setTimeout(() => {
                reported = true;
                report(touch.clientX, touch.clientY, target);
            }, 160);
        }, { capture: true, passive: true });
        document.addEventListener('touchmove', event => {
            const touch = event.touches[0];
            if (start && (!touch || Math.hypot(touch.clientX - start.clientX, touch.clientY - start.clientY) > 10)) cancel();
        }, {capture:true, passive:true});
        for (const type of ['touchend', 'touchcancel']) document.addEventListener(type, cancel, {capture:true, passive:true});
    })();
    """#

    static let mediaFrameRegistration = #"""
    (function() {
        function shown(event) {
            try { window.webkit.messageHandlers.souloMediaFrame.postMessage({ ready: true, shown: true,
                history: event.type === 'popstate', restored: event.persisted === true, url: location.href }); } catch (_) {}
        }
        window.addEventListener('popstate', shown);
        if (window === window.top) return;
        try { window.webkit.messageHandlers.souloMediaFrame.postMessage({ ready: true }); } catch (_) {}
        window.addEventListener('pageshow', shown);
    })();
    """#

    static let videoScreenAwake = #"""
    (function() {
        if (window.__souloVideoScreenAwake) return;
        var frameID = String(Date.now()) + '-' + Math.random().toString(36).slice(2);
        var lastActive = false;
        var heartbeat = null;
        function visibleVideo(video) {
            if (video.paused || video.ended || video.readyState < 2) return false;
            var rect = video.getBoundingClientRect(), style = getComputedStyle(video);
            return rect.width >= 120 && rect.height >= 68 && rect.bottom > 0 && rect.top < innerHeight
                && style.display !== 'none' && style.visibility !== 'hidden';
        }
        function send(active) {
            try { window.webkit.messageHandlers.souloVideoAwake.postMessage({id:frameID, active:active}); } catch (_) {}
        }
        function sync() {
            var active = !document.hidden && Array.prototype.some.call(document.querySelectorAll('video'), visibleVideo);
            if (active !== lastActive) { lastActive = active; send(active); }
            if (active && heartbeat === null) {
                heartbeat = setInterval(function() { if (sync()) send(true); }, 10000);
            } else if (!active && heartbeat !== null) {
                clearInterval(heartbeat); heartbeat = null;
            }
            return active;
        }
        var scheduled = false;
        function schedule() {
            if (scheduled) return;
            scheduled = true;
            requestAnimationFrame(function() { scheduled = false; sync(); });
        }
        ['playing','pause','ended','emptied','abort'].forEach(function(type) {
            document.addEventListener(type, sync, true);
        });
        window.addEventListener('scroll', schedule, {passive:true});
        window.addEventListener('resize', schedule);
        document.addEventListener('visibilitychange', sync);
        window.addEventListener('pageshow', sync);
        window.addEventListener('pagehide', function() {
            lastActive = false; send(false);
            if (heartbeat !== null) { clearInterval(heartbeat); heartbeat = null; }
        });
        window.__souloVideoScreenAwake = {sync:function() { sync(); send(lastActive); }};
    })();
    """#

    static let mediaResourceTracking = #"""
    (function() {
        \#(WebCompatibilityService.verificationContextDetectionScript)
        if (isVerificationResourceContext()) return;
        if (window.__souloMediaResourceTrackingInstalled) return;
        window.__souloMediaResourceTrackingInstalled = true;

        var observedURLs = [];
        var observedSet = new Set();
        window.__souloObservedResourceURLs = observedURLs;
        var observedMediaResponses = [];
        var observedMediaResponseSet = new Set();
        window.__souloObservedMediaResponses = observedMediaResponses;

        // Keep already-authorized playlists for native handoff. Some signed
        // manifest endpoints expire before the user can open video tools.
        const playlistLimit = \#(WebMediaManifestCache.maximumBytes);
        var hlsManifests = Object.create(null), hlsOrder = [], hlsSize = 0;
        window.__souloObservedHLSManifests = hlsManifests;
        // A CDN can serve a signed index.txt as plain text. Limit the extra
        // reads to playlist names, and classify only after seeing the body.
        function maybeHLS(url, mime) {
            return /mpegurl/i.test(mime || '') || /\.m3u8(?:$|[?#&])/i.test(url || '')
                || /(?:^|\/)(?:index|master|playlist)\.txt(?:$|[?#])/i.test(url || '');
        }
        function rememberHLS(url, text) {
            if (typeof text !== 'string' || text.length > playlistLimit || !/^\s*#EXTM3U\s/.test(text)
                || !text.includes('#EXT-X-')) return;
            try { url = new URL(url, document.baseURI).href; } catch (_) { return; }
            if (!/^https?:/.test(url)) return;
            rememberMediaResponse(url, 'application/vnd.apple.mpegurl');
            if (hlsManifests[url]) { hlsSize -= hlsManifests[url].length; hlsOrder = hlsOrder.filter(x=>x!==url); }
            hlsManifests[url] = text; hlsSize += text.length; hlsOrder.push(url);
            while (hlsOrder.length > 8 || hlsSize > playlistLimit) { var old = hlsOrder.shift(); hlsSize -= hlsManifests[old].length; delete hlsManifests[old]; }
        }
        var nativeHLSPending = new Set();
        function rememberNativeHLS(event) {
            var video = event && event.target;
            if (!(video instanceof HTMLMediaElement)) return;
            var url = video.currentSrc || video.src || '';
            if (!maybeHLS(url, video.querySelector('source')?.type) || hlsManifests[url] || nativeHLSPending.has(url)) return;
            nativeHLSPending.add(url);
            // Native WebKit media requests do not pass through fetch/XHR.
            // Capture this small playlist while its signed endpoint is valid.
            pageFetch.call(window, url, {credentials:video.crossOrigin === 'use-credentials'?'include':'same-origin'})
                .then(response=>rememberFetchHLS(response,url)).catch(()=>{}).finally(()=>nativeHLSPending.delete(url));
        }
        document.addEventListener('loadstart', rememberNativeHLS, true);
        document.addEventListener('loadedmetadata', rememberNativeHLS, true);

        async function rememberFetchHLS(response, url) {
            if (!response.ok || !maybeHLS(url, response.headers.get('Content-Type')) || Number(response.headers.get('Content-Length')) > playlistLimit) return;
            var copy = response.clone(), reader = copy.body?.getReader();
            if (!reader) return;
            var decoder = new TextDecoder(), length = 0, text = '', headerChecked = false;
            try {
                while (true) { var part = await reader.read(); if (part.done) break;
                    length += part.value.byteLength; if (length > playlistLimit) return;
                    text += decoder.decode(part.value,{stream:true});
                    if (!headerChecked && text.trimStart().length >= 7) {
                        if (!text.trimStart().startsWith('#EXTM3U')) return;
                        headerChecked = true;
                    }
                }
                rememberHLS(response.url || url, text + decoder.decode());
            } finally { reader.cancel().catch(()=>{}); }
        }

        function rememberMediaResponse(value, contentType) {
            var mime = String(contentType || '').split(';')[0].trim().toLowerCase();
            if (!/^(?:video\/(?:mp4|webm|quicktime)|audio\/(?:mpeg|mp4|aac|ogg|webm)|application\/(?:vnd\.apple\.mpegurl|x-mpegurl|dash\+xml))$/.test(mime)) return;
            try { value = new URL(String(value || ''), document.baseURI).href; } catch (_) { return; }
            if (!/^https?:\/\//i.test(value)) return;
            // A player may switch from A to B and back to a renewed A.
            // Keep successful responses in playback order, including repeats.
            if (observedMediaResponseSet.has(value)) {
                if (observedMediaResponses[observedMediaResponses.length - 1]?.url === value) return;
                const index = observedMediaResponses.findIndex(item => item.url === value);
                if (index >= 0) observedMediaResponses.splice(index, 1);
            }
            if (observedMediaResponses.length >= 300) {
                observedMediaResponseSet.delete(observedMediaResponses.shift().url);
            }
            observedMediaResponseSet.add(value);
            observedMediaResponses.push({ url: value, mime: mime });
        }

        function currentYouTubeVideoID() {
            try {
                var pageURL = new URL(location.href);
                var host = String(pageURL.hostname || '').toLowerCase();
                if (host.indexOf('www.') === 0) host = host.slice(4);
                if (host === 'youtu.be') {
                    return pageURL.pathname.split('/').filter(Boolean)[0] || '';
                }
                if (host !== 'youtube.com' && host !== 'm.youtube.com') return '';
                if (pageURL.pathname === '/watch') return pageURL.searchParams.get('v') || '';
                var parts = pageURL.pathname.split('/').filter(Boolean);
                return parts.length >= 2 && ['shorts', 'embed', 'live'].indexOf(parts[0]) >= 0
                    ? parts[1]
                    : '';
            } catch (_) {
                return '';
            }
        }
        window.__souloCurrentYouTubeVideoID = currentYouTubeVideoID;

        function isYouTubeSite() {
            try {
                var host = String(location.hostname || '').toLowerCase();
                return host === 'youtube.com'
                    || host.endsWith('.youtube.com')
                    || host === 'youtu.be';
            } catch (_) {
                return false;
            }
        }

        function cacheYouTubePlayerResponse(value) {
            try {
                if (typeof value === 'string') value = JSON.parse(value);
                var streamingData = value && value.streamingData;
                if (!streamingData || typeof streamingData !== 'object') return null;
                if (!streamingData.serverAbrStreamingUrl
                    || !Array.isArray(streamingData.adaptiveFormats)
                    || !streamingData.adaptiveFormats.length) return null;
                var responseVideoID = String(value.videoDetails && value.videoDetails.videoId || '');
                var snapshot = JSON.parse(JSON.stringify(value));
                window.__souloYouTubePlayerResponses = window.__souloYouTubePlayerResponses || Object.create(null);
                if (responseVideoID) {
                    window.__souloYouTubePlayerResponses[responseVideoID] = snapshot;
                    var cachedIDs = Object.keys(window.__souloYouTubePlayerResponses);
                    while (cachedIDs.length > 8) {
                        delete window.__souloYouTubePlayerResponses[cachedIDs.shift()];
                    }
                }
                if (!currentYouTubeVideoID() || currentYouTubeVideoID() === responseVideoID) {
                    window.__souloYouTubePlayerResponse = snapshot;
                }
                return snapshot;
            } catch (_) {
                return null;
            }
        }
        window.__souloCacheYouTubePlayerResponse = cacheYouTubePlayerResponse;

        var trackedYouTubeVideoID = currentYouTubeVideoID();

        function syncYouTubeVideoState() {
            var videoID = currentYouTubeVideoID();
            if (videoID === trackedYouTubeVideoID) return;
            trackedYouTubeVideoID = videoID;

            var preparedID = String(
                window.__souloPreparedYouTubePlayerResponse?.videoDetails?.videoId || ''
            );
            if (!videoID || preparedID !== videoID) {
                window.__souloPreparedYouTubePlayerResponse = null;
            }
            var currentID = String(window.__souloYouTubePlayerResponse?.videoDetails?.videoId || '');
            if (!videoID || currentID !== videoID) {
                window.__souloYouTubePlayerResponse = null;
            }
            if (!window.__souloLatestPageSABR
                || window.__souloLatestPageSABR.videoID !== videoID) {
                window.__souloLatestPageSABR = null;
            }
        }

        function liveYouTubePlayerResponses() {
            var responses = [];
            var players = [];
            var seen = new Set();
            function addPlayer(value) {
                if (!value || seen.has(value)) return;
                seen.add(value);
                players.push(value);
                try { addPlayer(value.player_); } catch (_) {}
                try { addPlayer(value.player); } catch (_) {}
                try { addPlayer(value.getPlayer && value.getPlayer()); } catch (_) {}
                try { addPlayer(value.querySelector && value.querySelector('#movie_player, #shorts-player')); } catch (_) {}
            }

            try { addPlayer(window.movie_player); } catch (_) {}
            try {
                document.querySelectorAll('#movie_player, #shorts-player, yt-player, ytm-player, #player')
                    .forEach(addPlayer);
            } catch (_) {}

            players.forEach(function(player) {
                try {
                    if (typeof player.getPlayerResponse === 'function') {
                        responses.push(player.getPlayerResponse.call(player));
                    }
                } catch (_) {}
            });
            return responses;
        }

        function resolveCurrentYouTubePlayerResponse() {
            syncYouTubeVideoState();
            var expectedVideoID = currentYouTubeVideoID();
            if (!expectedVideoID) return null;
            var candidates = liveYouTubePlayerResponses();
            try { candidates.push(window.__souloYouTubePlayerResponses?.[expectedVideoID]); } catch (_) {}
            try { candidates.push(window.__souloYouTubePlayerResponse); } catch (_) {}
            try { candidates.push(window.ytInitialPlayerResponse); } catch (_) {}
            try { candidates.push(window.ytplayer?.bootstrapPlayerResponse); } catch (_) {}
            try { candidates.push(window.ytplayer?.config?.args?.raw_player_response); } catch (_) {}
            try { candidates.push(window.ytplayer?.config?.args?.player_response); } catch (_) {}
            try { candidates.push(window.ytcfg?.get?.('PLAYER_RESPONSE')); } catch (_) {}
            try { candidates.push(window.getInitialData?.()?.playerResponse); } catch (_) {}

            for (var candidate of candidates) {
                try {
                    if (typeof candidate === 'string') candidate = JSON.parse(candidate);
                    var candidateVideoID = String(candidate?.videoDetails?.videoId || '');
                    if (candidateVideoID !== expectedVideoID) continue;
                    var cached = cacheYouTubePlayerResponse(candidate);
                    if (cached) return cached;
                } catch (_) {}
            }
            return null;
        }
        window.__souloResolveCurrentYouTubePlayerResponse = resolveCurrentYouTubePlayerResponse;

        function refreshCurrentYouTubePlayerResponse() {
            syncYouTubeVideoState();
            var videoID = currentYouTubeVideoID();
            if (videoID && !window.__souloYouTubePlayerResponses?.[videoID]) {
                resolveCurrentYouTubePlayerResponse();
            }
        }

        if (isYouTubeSite()) {
            // YouTube route events and resource interception already identify
            // changes. Retry briefly for late player data, never poll forever.
            var contextRetries = [];
            function scheduleYouTubeContextRefresh() {
                contextRetries.forEach(clearTimeout);
                contextRetries = [];
                if (document.hidden) return;
                [0, 100, 300, 800, 1500].forEach(function(delay) {
                    contextRetries.push(setTimeout(function() {
                        if (!document.hidden) refreshCurrentYouTubePlayerResponse();
                    }, delay));
                });
            }
            ['yt-navigate-start', 'yt-navigate-finish', 'yt-page-data-updated', 'popstate', 'pageshow']
                .forEach(function(eventName) {
                    window.addEventListener(eventName, scheduleYouTubeContextRefresh, true);
                });
            document.addEventListener('visibilitychange', scheduleYouTubeContextRefresh);
            window.addEventListener('pagehide', function() {
                contextRetries.forEach(clearTimeout); contextRetries = [];
            });
            scheduleYouTubeContextRefresh();
        }

        function cacheYouTubePlayerResponsesDeep(root) {
            var visited = new Set();
            var visitedCount = 0;
            function visit(value, depth, keyHint) {
                if (visitedCount >= 2000 || depth > 10 || value == null) return;
                if (typeof value === 'string') {
                    if (!/player_?response/i.test(keyHint || '')) return;
                    try { value = JSON.parse(value); } catch (_) { return; }
                }
                if (typeof value !== 'object' || visited.has(value)) return;
                visited.add(value);
                visitedCount += 1;
                if (value.videoDetails && value.streamingData) {
                    cacheYouTubePlayerResponse(value);
                }
                var keys = Object.keys(value).slice(0, 300).sort(function(lhs, rhs) {
                    return (/player_?response/i.test(rhs) ? 1 : 0)
                        - (/player_?response/i.test(lhs) ? 1 : 0);
                });
                keys.forEach(function(key) { visit(value[key], depth + 1, key); });
            }
            visit(root, 0, '');
        }
        window.__souloCacheYouTubePlayerResponsesDeep = cacheYouTubePlayerResponsesDeep;

        function remember(value) {
            value = String(value || '');
            if (!value) return;
            try { value = new URL(value, document.baseURI).href; } catch (_) { return; }
            if (!/^https?:\/\//i.test(value) || observedSet.has(value)) return;
            if (observedURLs.length >= 2000) {
                observedSet.delete(observedURLs.shift());
            }
            observedSet.add(value);
            observedURLs.push(value);
        }

        // Resource Timing may omit cross-origin streaming requests. Observe
        // fetch inputs as well so the inspector retains the exact URL after
        // the page has applied any player-specific URL transformation.
        try {
            var pageHost = String(location.hostname || '').toLowerCase();
            var isYouTubePage = pageHost === 'youtube.com'
                || pageHost.endsWith('.youtube.com')
                || pageHost === 'youtu.be';
            var pageFetch = window.fetch;
            if (typeof pageFetch === 'function') {
                window.fetch = function(input) {
                    var value = '';
                    try {
                        syncYouTubeVideoState();
                        value = input instanceof Request ? input.url : String(input || '');
                        remember(value);
                        if (/[?&]sabr=1(?:&|$)/i.test(value)) {
                            window.__souloLatestPageSABR = {
                                url: value,
                                videoID: currentYouTubeVideoID()
                            };
                        }
                    } catch (_) {}
                    var result = pageFetch.apply(this, arguments);
                    Promise.resolve(result).then(function(response) {
                        try {
                            if (!response.ok) return;
                            rememberMediaResponse(response.url || value,
                                response.headers && response.headers.get('content-type'));
                            rememberFetchHLS(response, response.url || value).catch(function() {});
                        } catch (_) {}
                    }).catch(function() {});
                    if (isYouTubePage && /\/youtubei\/v1\/(?:player|next)(?:[?\/]|$)/i.test(value)) {
                        Promise.resolve(result).then(function(response) {
                            try {
                                return response.clone().json()
                                    .then(cacheYouTubePlayerResponsesDeep)
                                    .catch(function() {});
                            } catch (_) {}
                        }).catch(function() {});
                    }
                    return result;
                };
            }

            if (typeof XMLHttpRequest === 'function') {
                var originalOpen = XMLHttpRequest.prototype.open;
                XMLHttpRequest.prototype.open = function(method, url) {
                    try {
                        var value = String(url || '');
                        remember(value);
                        this.addEventListener('load', function() {
                            try {
                                if (this.status < 200 || this.status >= 300) return;
                                const url = this.responseURL || value, mime = this.getResponseHeader('Content-Type');
                                rememberMediaResponse(url, mime);
                                if (!maybeHLS(url, mime)) return;
                                if (!this.responseType || this.responseType === 'text') rememberHLS(url, this.responseText);
                                else if (this.responseType === 'arraybuffer' && this.response?.byteLength <= playlistLimit)
                                    rememberHLS(url, new TextDecoder().decode(this.response));
                            } catch (_) {}
                        }, { once: true });
                        if (isYouTubePage && /\/youtubei\/v1\/(?:player|next)(?:[?\/]|$)/i.test(value)) {
                            this.addEventListener('load', function() {
                                try {
                                    cacheYouTubePlayerResponsesDeep(
                                        this.responseType === 'json' ? this.response : this.responseText
                                    );
                                } catch (_) {}
                            }, { once: true });
                        }
                    } catch (_) {}
                    return originalOpen.apply(this, arguments);
                };
            }
        } catch (_) {}

        try {
            performance.setResourceTimingBufferSize(2500);
            Array.from(performance.getEntriesByType('resource') || []).forEach(function(entry) {
                remember(entry && entry.name);
            });
        } catch (_) {}

        try {
            var observer = new PerformanceObserver(function(list) {
                list.getEntries().forEach(function(entry) { remember(entry && entry.name); });
            });
            try {
                observer.observe({ type: 'resource', buffered: true });
            } catch (_) {
                observer.observe({ entryTypes: ['resource'] });
            }
            window.__souloMediaResourceObserver = observer;
        } catch (_) {}
    })();
    """#

    static let privacyProtectionScriptPrefix = "// soulo-privacy-protection\n"

    static func privacyProtection(gpcEnabled: Bool, cookieBannerHandling: Bool, disabledHosts: [String] = []) -> String {
        let disabledHostsJSON = (try? JSONSerialization.data(withJSONObject: disabledHosts))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return privacyProtectionScriptPrefix + """
        (function() {
            var souloGPCEnabled = \(gpcEnabled ? "true" : "false");
            var souloCookieBannerHandling = \(cookieBannerHandling ? "true" : "false");
            var souloDisabledHosts = \(disabledHostsJSON);
            window.__souloPrivacyConfig = {
                gpcEnabled: souloGPCEnabled,
                cookieBannerHandling: souloCookieBannerHandling,
                disabledHosts: souloDisabledHosts
            };

            function normalizedHost(value) {
                return String(value || '').toLowerCase().replace(/^www\\./, '');
            }

            function domainMatches(pattern, host) {
                pattern = normalizedHost(String(pattern || '').replace(/^\\*/, ''));
                host = normalizedHost(host);
                return souloHostMatches(host, pattern);
            }

            function privacyConfig() {
                return window.__souloPrivacyConfig || {
                    gpcEnabled: souloGPCEnabled,
                    cookieBannerHandling: souloCookieBannerHandling,
                    disabledHosts: souloDisabledHosts
                };
            }

            function siteProtectionDisabled() {
                var host = normalizedHost(location.hostname);
                return (privacyConfig().disabledHosts || []).some(function(domain) { return domainMatches(domain, host); });
            }

            \(WebCompatibilityService.sensitiveChallengeDetectionScript)

            var bypassProtection = siteProtectionDisabled() || isSensitiveChallengePage();
            if (privacyConfig().gpcEnabled && !bypassProtection) {
                try {
                    if (!window.__souloGPCState) {
                        window.__souloGPCState = {
                            original: Object.getOwnPropertyDescriptor(navigator, 'globalPrivacyControl')
                        };
                    }
                    Object.defineProperty(navigator, 'globalPrivacyControl', {
                        value: true,
                        configurable: true
                    });
                } catch (_) {}
            } else if (window.__souloGPCState) {
                try {
                    var originalGPC = window.__souloGPCState.original;
                    if (originalGPC) Object.defineProperty(navigator, 'globalPrivacyControl', originalGPC);
                    else delete navigator.globalPrivacyControl;
                    delete window.__souloGPCState;
                } catch (_) {}
            }

            if (bypassProtection) return;

            if (window.__souloPrivacyProtectionInstalled) {
                if (typeof window.__souloPrivacyScan === 'function') {
                    window.__souloPrivacyScan();
                }
                return;
            }
            window.__souloPrivacyProtectionInstalled = true;

            function postPrivacyMessage(payload) {
                if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.souloPrivacy) return;
                try {
                    payload.host = location.hostname;
                    window.webkit.messageHandlers.souloPrivacy.postMessage(payload);
                } catch (_) {}
            }

            function hostFromURL(value) {
                try {
                    return new URL(value, location.href).hostname;
                } catch (_) {
                    return '';
                }
            }

            function resourceTypeForElement(el) {
                var tag = String(el.tagName || '').toLowerCase();
                if (tag === 'script') return 'script';
                if (tag === 'iframe') return 'document';
                if (tag === 'img') return 'image';
                if (tag === 'link') {
                    var rel = String(el.rel || '').toLowerCase();
                    if (rel.indexOf('stylesheet') >= 0) return 'stylesheet';
                    if (rel.indexOf('icon') >= 0) return 'image';
                    return 'raw';
                }
                if (tag === 'source' || tag === 'video' || tag === 'audio' || tag === 'track') return 'media';
                if (tag === 'embed' || tag === 'object') return 'document';
                return 'raw';
            }

            function resourceURLForElement(el) {
                var tag = String(el.tagName || '').toLowerCase();
                if (tag === 'object') return el.data || '';
                return el.currentSrc || el.src || el.href || el.data || '';
            }

            function scanTrackers() {
                if (siteProtectionDisabled() || isSensitiveChallengePage()) return;
                var hosts = [];
                var observations = [];
                var seen = Object.create(null);
                var selector = [
                    'script[src]',
                    'iframe[src]',
                    'img[src]',
                    'link[href][rel~="stylesheet"]',
                    'link[href][rel~="preload"]',
                    'link[href][rel~="preconnect"]',
                    'link[href][rel~="dns-prefetch"]',
                    'source[src]',
                    'video[src]',
                    'audio[src]',
                    'track[src]',
                    'embed[src]',
                    'object[data]'
                ].join(',');
                try {
                    var elements = document.querySelectorAll(selector);
                    for (var i = 0; i < elements.length && observations.length < 120; i++) {
                        var el = elements[i];
                        var value = resourceURLForElement(el);
                        var host = hostFromURL(value);
                        if (!host || domainMatches(host, location.hostname)) continue;
                        var absoluteURL = '';
                        try {
                            absoluteURL = new URL(value, location.href).href;
                        } catch (_) {
                            continue;
                        }
                        var key = absoluteURL + '|' + location.href;
                        if (seen[key]) continue;
                        seen[key] = true;
                        hosts.push(normalizedHost(host));
                        observations.push({
                            url: absoluteURL,
                            resourceType: resourceTypeForElement(el),
                            potentiallyBlocked: true,
                            pageUrl: location.href
                        });
                    }
                } catch (_) {}
                hosts = Array.from(new Set(hosts)).slice(0, 80);
                if (hosts.length > 0 || observations.length > 0) {
                    postPrivacyMessage({
                        type: 'resourceObserved',
                        trackerHosts: hosts,
                        observations: observations
                    });
                }
            }

            function textOf(el) {
                return String((el && el.textContent) || '').toLowerCase().replace(/\\s+/g, ' ').trim();
            }

            function isProtectedPageElement(el) {
                try {
                    if (!el || el === document.body || el === document.documentElement) return true;
                    var tag = String(el.tagName || '').toLowerCase();
                    if (tag === 'main' || tag === 'article') return true;
                    if (el.closest('nav, [role="navigation"], [role="menu"], [role="menubar"]')) return true;

                    var id = String(el.id || '').toLowerCase();
                    var role = String(el.getAttribute('role') || '').toLowerCase();
                    if (/^(app|root|__next|__nuxt|main|content|page|container|results|lg_wrapper)$/.test(id) || role === 'main') return true;

                    var rect = el.getBoundingClientRect();
                    var textLength = String(el.innerText || el.textContent || '').replace(/\\s+/g, '').length;
                    var linkCount = el.querySelectorAll ? el.querySelectorAll('a').length : 0;
                    var coversViewport = rect.width > window.innerWidth * 0.86 && rect.height > window.innerHeight * 0.6;
                    var topLevelContent = el.parentElement === document.body && rect.width > window.innerWidth * 0.7 && rect.height > window.innerHeight * 0.35;
                    if ((coversViewport || topLevelContent) && (textLength > 120 || linkCount > 6)) return true;
                } catch (_) {}
                return false;
            }

            function hasCookieConsentLanguage(text) {
                text = String(text || '').toLowerCase();
                var hasCookieWord = /cookie|cookies|gdpr|ccpa/.test(text);
                var hasConsentWord = /consent|agree|accept|reject|decline|deny|同意|接受|允许|拒绝|不同意|拒絕/.test(text);
                var hasPrivacyWord = /privacy|隐私|隱私/.test(text);
                return hasCookieWord || (hasPrivacyWord && hasConsentWord);
            }

            function isOverlayLike(el) {
                try {
                    var style = window.getComputedStyle(el);
                    var position = style.position;
                    var zIndex = parseInt(style.zIndex, 10) || 0;
                    var rect = el.getBoundingClientRect();
                    if (rect.width <= 160 || rect.height <= 40) return false;
                    if (position === 'fixed' || position === 'sticky') return true;
                    if (position === 'absolute' && zIndex >= 100) return true;
                    var role = String(el.getAttribute('role') || '').toLowerCase();
                    if (role === 'dialog' || el.tagName === 'DIALOG') return true;
                } catch (_) {}
                return false;
            }

            function clickRejectButton(root) {
                var buttons = Array.prototype.slice.call(root.querySelectorAll('button, [role="button"], input[type="button"], input[type="submit"], a'));
                var rejectPatterns = [
                    'reject', 'decline', 'deny', 'necessary only', 'essential only',
                    '拒绝', '不同意', '仅必要', '必要 cookie', '必要cookies',
                    '拒絕', '不同意', '必要'
                ];
                for (var i = 0; i < buttons.length; i++) {
                    var label = textOf(buttons[i]) || String(buttons[i].value || '').toLowerCase();
                    if (rejectPatterns.some(function(pattern) { return label.indexOf(pattern) >= 0; })) {
                        try {
                            buttons[i].click();
                            return true;
                        } catch (_) {}
                    }
                }
                return false;
            }

            \(WebAdOverlayCleanup.filteredModalCleanup)

            function isServiceAgreement(el) {
                // A contract/privacy-policy gate needs the user's own choice.
                // It is not an optional-cookie banner, even if it says agree.
                var termsLink = Array.from(el.querySelectorAll('a')).some(function(link) {
                    return /用户.{0,6}协议|服务.{0,6}(协议|条款)|使用条款|使用條款|服務.{0,6}(協議|條款)|用戶.{0,6}協議|terms of (service|use)|user agreement|eula/i.test(textOf(link));
                });
                if (!termsLink) return false;
                var text = textOf(el);
                var cookieWords = /cookies?|gdpr|ccpa/i.test(text);
                var bindingChoice = /(?:如|如果|当|當).{0,12}(?:点击|點擊|选择|選擇).{0,12}(?:同意|接受).{0,20}(?:代表|视为|視為|确认|確認)|by (?:clicking|selecting|continuing).{0,80}(?:agree|accept)/i.test(text);
                return !cookieWords || bindingChoice;
            }

            function hideCookieBanner(el) {
                el.setAttribute('data-soulo-hidden-consent', 'true');
                el.style.setProperty('display', 'none', 'important');
            }

            function isCookieBanner(el) {
                try {
                    if (!el || !isOverlayLike(el) || isProtectedPageElement(el) || isServiceAgreement(el)) return false;
                    // Account drawers commonly contain Cookie Policy and
                    // Privacy Policy links. They are navigation, not consent.
                    // Inspect existing text only. A deep clone can create an
                    // autoplaying, detached player whose runtime mute state is
                    // not copied, producing audio outside DOM media queries.
                    var excluded = 'a, [role="link"], nav, [role="navigation"], [role="menu"], [role="menubar"], script, style, template, video, audio, iframe, object, embed';
                    if (el.matches(excluded)) return false;
                    var walker = document.createTreeWalker(el, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
                        acceptNode: function(node) {
                            if (node.nodeType === Node.ELEMENT_NODE) {
                                return node.matches(excluded) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP;
                            }
                            return NodeFilter.FILTER_ACCEPT;
                        }
                    });
                    var parts = [], node;
                    while ((node = walker.nextNode())) {
                        parts.push(String(node.nodeValue || ''));
                    }
                    var text = parts.join('').toLowerCase().replace(/\\s+/g, ' ').trim();
                    if (text.length > 1400) return false;
                    return hasCookieConsentLanguage(text);
                } catch (_) {
                    return false;
                }
            }

            function handleCookieBanners() {
                if (siteProtectionDisabled() || isSensitiveChallengePage() || !privacyConfig().cookieBannerHandling) return;
                var handled = 0;
                var selectors = [
                    '#onetrust-banner-sdk', '#onetrust-consent-sdk', '.ot-sdk-container',
                    '#CybotCookiebotDialog', '.cc-window', '.cc-banner', '.cookie-banner',
                    '.cookie-consent', '[class*="cookie-banner"]', '[class*="cookieConsent"]',
                    '[id*="cookie-banner"]', '[id*="cookieConsent"]', '[class*="consent-banner"]',
                    '[id*="consent"]'
                ];
                selectors.forEach(function(selector) {
                    try {
                        document.querySelectorAll(selector).forEach(function(el) {
                            if (!isCookieBanner(el)) return;
                            if (clickRejectButton(el)) {
                                handled++;
                            } else {
                                hideCookieBanner(el);
                                handled++;
                            }
                        });
                    } catch (_) {}
                });

                try {
                    document.querySelectorAll('div, section, aside, dialog').forEach(function(el) {
                        if (isCookieBanner(el)) {
                            if (!clickRejectButton(el)) {
                                hideCookieBanner(el);
                            }
                            handled++;
                        }
                    });
                } catch (_) {}

                if (handled > 0) {
                    cleanupFilteredModalOverlays(true);
                    postPrivacyMessage({ type: 'cookieBanner', actionCount: handled });
                }
            }

            window.__souloPrivacyScan = function() {
                scanTrackers();
                handleCookieBanners();
            };
            window.__souloPrivacyScan();

            function installPrivacyObserver() {
                if (!document.body || window.__souloPrivacyObserver) return;
                window.__souloPrivacyObserver = new MutationObserver(function(mutations) {
                    var needsScan = false;
                    mutations.forEach(function(m) {
                        var target = m.target.nodeType === 1 ? m.target : m.target.parentElement;
                        var toolSelector = '[data-soulo-video-rotate],#soulo-episode-dock,[data-soulo-hold-speed]';
                        if (target && target.closest(toolSelector)) return;
                        var changed = Array.from(m.addedNodes).concat(Array.from(m.removedNodes));
                        if (changed.length && changed.every(function(node) { return node.nodeType === 1 && node.matches(toolSelector); })) return;
                        if (Array.from(m.addedNodes).some(function(node) { return node.nodeType === 1; })) needsScan = true;
                    });
                    if (needsScan) {
                        clearTimeout(window.__souloPrivacyTimer);
                        window.__souloPrivacyTimer = setTimeout(function() {
                            if (typeof window.__souloPrivacyScan === 'function') {
                                window.__souloPrivacyScan();
                            }
                        }, 250);
                    }
                });
                window.__souloPrivacyObserver.observe(document.body, { childList: true, subtree: true });
            }

            installPrivacyObserver();
            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', function() {
                    window.__souloPrivacyScan();
                    installPrivacyObserver();
                }, { once: true });
            }
        })();
        """
    }

}

private extension String {
    var escapedForJavaScriptString: String {
        replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}
