import WebKit

enum WebVideoOrientationRuntime {
    static let world = WebKitNativeContentWorld.media(name: "SouloVideoOrientation")
    static let handler = "souloVideoOrientation"

    @MainActor static func script() -> String {
        let label = (try? JSONSerialization.data(withJSONObject: [ToolText.text("video_fullscreen"), ToolText.text("video_speed"), LanguageManager.shared.localizedString("download"), ToolText.text("video_tools"), ToolText.text("episodes"), ToolText.text("video_tools_collapse"), LanguageManager.shared.localizedString("settings"), ToolText.text("video_play_in_window")]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"Fullscreen\"]"
        return "window.__souloVideoToolsEnabled=\(VideoPlaybackPreferences.showsTools());window.__souloVideoDownloadControlsVisible=\(VideoPlaybackPreferences.showsWebDownloadControls());\n" + WebOverlayControlsRuntime.source + "\n" + source + WebVideoHoldSpeedRuntime.source + "\nwindow.__souloVideoHoldSpeed.setRate(\(VideoPlaybackPreferences.holdSpeed()));\nwindow.__souloVideoOrientation.setLabels(\(label));\nwindow.__souloVideoOrientation.setToolsEnabled(\(VideoPlaybackPreferences.showsTools()));\nwindow.__souloVideoOrientation.setDownloadControlsVisible(\(VideoPlaybackPreferences.showsWebDownloadControls()));"
    }

    // Inject into every frame in an isolated world, so cross-origin embedded
    // players have the same control without exposing the native bridge to pages.
    static let source = #"""
    (() => {
      if (window.__souloVideoOrientation) return;
      const controls = new Map(), roots = new Set(), pending = new Set(), videos = new Set(), visibleVideos = new Set();
      const nativeFullscreenVideos = new WeakSet();
      const overlay = window.__souloOverlayControls, controlSize = 40;
      let labels = ['Fullscreen', 'Speed', 'Download', 'Video tools', 'Episodes', 'Close', 'Settings', 'Play in mini player'], frame = 0, scanTimer = 0, active = null, expandedGroup = null, toolsEnabled = window.__souloVideoToolsEnabled !== false;
      let bottomControls = {needed:false}, episodesAvailable = false, downloadControlsVisible = window.__souloVideoDownloadControlsVisible !== false;
      let reportedViewportScale = null;
      let fallback = null, inlineControlsSeen = false;
      // Document-only placement. Nothing is written to page/native storage.
      let temporaryPlacements = new WeakMap();
      const floatingVideos = new Set();
      let controlDrag = null, controlDragFrame = 0;
      // Website/extension fullscreen APIs keep their original behavior. Only
      // the visible Soulo tool buttons send an explicit player request.
      const actionLabels = [7, 2, 1, 0, 4, 6];
      const expandedWidth = () => (actionLabels.length + 1 - (episodesAvailable ? 0 : 1) - (downloadControlsVisible ? 0 : 1)) * controlSize;
      const observationOptions = () => toolsEnabled ? {childList:true,subtree:true,attributes:true,attributeFilter:['class','style','hidden']} : {childList:true,subtree:true};
      function send(action, token, details = {}) {
        try { window.webkit.messageHandlers.souloVideoOrientation.postMessage({action, token, ...details}); } catch (_) {}
      }
      // Reuse the per-frame video registry even if the floating page controls
      // are turned off. Never send URLs, cookies or progress ticks to the toolbar.
      const toolbarFrame = globalThis.crypto?.randomUUID?.() || Date.now().toString(36)+Math.random().toString(36);
      let toolbarTimer = 0, lastToolbarVideos = '[]';
      function publishToolbarVideos() {
        toolbarTimer = 0;
        const items = [], styles = new Map();
        for (const video of videos) {
          if (!video.isConnected || video.error || !(video.currentSrc || video.src || video.srcObject || video.querySelector('source[src]'))) continue;
          const token = video.getAttribute('data-soulo-media-id');
          if (!token || token.length > 80) continue;
          const playing = !video.paused && !video.ended;
          if (!playing && !visibleVideos.has(video) && items.length >= 24) continue;
          if (!playing && (video.clientWidth < 100 || video.clientHeight < 70 || !isVisible(video, styles))) continue;
          const title = (video.getAttribute('aria-label') || video.title || '').trim().slice(0, 100);
          const rect = visibleVideos.has(video) ? video.getBoundingClientRect() : null;
          const visible = !!rect && rect.right > 0 && rect.left < innerWidth && rect.bottom > 0 && rect.top < innerHeight;
          const autoMini = visible && rect.width >= 160 && rect.height >= 90 && !(video.muted && video.autoplay)
            && !video.srcObject && !video.ended && !(video.loop && video.muted) && !isFullscreen(video);
          const viewport = window.visualViewport;
          const top = autoMini && window === window.top
            ? Math.max(0, rect.top - (viewport?.offsetTop || 0)) / Math.max(1, viewport?.width || innerWidth) : null;
          items.push({token, title, playing, visible, autoMini, top,
                      duration:Number.isFinite(video.duration) ? Math.floor(video.duration) : 0, rate:video.playbackRate});
        }
        items.sort((a,b) => Number(b.playing)-Number(a.playing) || Number(b.visible)-Number(a.visible));
        const list = items.slice(0, 24), signature = JSON.stringify(list);
        if (lastToolbarVideos === signature) return;
        lastToolbarVideos = signature;
        send('toolbarVideos', toolbarFrame, {items:list});
      }
      function scheduleToolbarVideos() {
        if (!toolbarTimer && (videos.size || lastToolbarVideos !== '[]'))
          toolbarTimer = setTimeout(publishToolbarVideos, 65);
      }
      addEventListener('pagehide', () => {
        clearTimeout(toolbarTimer); toolbarTimer = 0;
        if (lastToolbarVideos !== '[]') send('toolbarVideos', toolbarFrame, {items:[]});
        lastToolbarVideos = '[]';
      });
      addEventListener('pageshow', scheduleToolbarVideos);
      function videoLandscape(video) {
        return video.videoWidth > 0 && video.videoHeight > 0 ? video.videoWidth / video.videoHeight > 1.1 : null;
      }
      function isFullscreen(video) {
        const full=document.fullscreenElement || video.getRootNode()?.fullscreenElement;
        let contained=false;
        for(let node=video;full && node;node=node.parentElement || node.getRootNode()?.host) {
          if(node===full){contained=true;break;}
        }
        return nativeFullscreenVideos.has(video) || video.webkitDisplayingFullscreen || video.webkitPresentationMode === 'fullscreen'
          || contained;
      }
      function nativePlaying(video) { return !video.paused && !video.ended && video.readyState >= 3; }
      function nativePlaybackChanged(event) {
        const video=event.currentTarget;
        if(event.type==='playing') { send('sourceReady',video.getAttribute('data-soulo-media-id')||'', {playing:toolsEnabled}); schedule(); }
        if(isFullscreen(video)) send('nativePlayback',video.getAttribute('data-soulo-media-id'),
          {playing:event.type!=='waiting' && nativePlaying(video),muted:video.muted,landscape:videoLandscape(video)});
      }
      function computed(node, styles) {
        if (!styles.has(node)) styles.set(node, getComputedStyle(node));
        return styles.get(node);
      }
      function isVisible(video, styles) {
        for (let node=video;node;node=node.parentElement || node.getRootNode()?.host) {
          const style=computed(node, styles);
          if(style.display==='none'||style.visibility==='hidden'||style.visibility==='collapse'||Number(style.opacity)===0)return false;
        }
        return true;
      }
      function coveredByEmbeddedPlayer(rect) {
        const left=Math.max(rect.left,0), right=Math.min(rect.right,innerWidth);
        const top=Math.max(rect.top,0), bottom=Math.min(rect.bottom,innerHeight);
        if (right <= left || bottom <= top) return false;
        const frame=document.elementFromPoint((left+right)/2,(top+bottom)/2);
        if (!(frame instanceof HTMLIFrameElement)) return false;
        const bounds=frame.getBoundingClientRect();
        if (bounds.left>left+1 || bounds.right<right-1 || bounds.top>top+1 || bounds.bottom<bottom-1) return false;
        const replacement=frame.contentDocument?.querySelector('video');
        if (replacement && replacement.clientWidth>=100 && replacement.clientHeight>=70
            && isVisible(replacement,new Map())) return true;
        // Separate extension origins cannot be inspected from the page.
        try {
          const source=new URL(frame.src);
          return source.protocol==='webkit-extension:' && source.pathname==='/player/index.html';
        } catch (_) { return false; }
      }
      function needsBottomClearance(video, rect, styles) {
        if (window !== window.top || isFullscreen(video)) return false;
        if (rect.width < 100 || rect.height < 70 || rect.bottom <= 0 || rect.top >= innerHeight
            || rect.right <= 0 || rect.left >= innerWidth) return false;
        for (let node = video; node && node !== document.documentElement;
             node = node.parentElement || node.getRootNode()?.host) {
          const style = computed(node, styles);
          if (node === document.body || !['fixed','absolute','sticky'].includes(style.position)) continue;
          const r = node === video ? rect : node.getBoundingClientRect();
          if (r.width < innerWidth * 0.5 || r.height < innerHeight * 0.5
              || r.top > innerHeight * 0.35 || r.right <= innerWidth * 0.25 || r.left >= innerWidth * 0.75
              || Math.abs(r.bottom - innerHeight) > 96) continue;
          // Virtualized feeds absolutely position whole posts. Switching the
          // viewport for one would move the post across this same threshold.
          // Allow a line of control text to overflow a single-screen player.
          // Keep walking for a fixed player wrapping an absolute video.
          if (style.position === 'absolute') {
            const root = document.scrollingElement;
            if (root && root.scrollHeight > Math.max(root.clientHeight, r.height) + 32) continue;
          }
          return true;
        }
        return false;
      }
      function reportBottomControls(needed) {
        if (window !== window.top || bottomControls.needed === needed) return;
        bottomControls.needed = needed;
        send('bottomControls', '', {needed});
      }
      function reportViewportScale(force = false) {
        if (window !== window.top) return;
        const {scale,zoom} = overlay.metrics();
        if (!force && reportedViewportScale?.scale === scale && reportedViewportScale?.zoom === zoom) return;
        reportedViewportScale = {scale,zoom};
        send('viewport','',{scale,zoom,url:location.href});
      }
      function finish(action = 'end') {
        if (!active) return;
        const failed = action === 'failed' ? active.onFailure : null;
        clearTimeout(active.timeout);
        active.cleanup?.();
        if(active.documentControls!==undefined)active.video.controls=active.documentControls;
        send(failed ? 'end' : action, active.token); active = null; schedule();
        failed?.();
      }
      let documentFullscreenVideo = null;
      let fullscreenViewport = null;
      function restoreFullscreenViewport() {
        if (!fullscreenViewport) return;
        const {meta,original,applied,created} = fullscreenViewport;
        fullscreenViewport = null;
        if (meta.getAttribute('content') !== applied) return;
        if (created) meta.remove();
        else if (original === null) meta.removeAttribute('content');
        else meta.setAttribute('content',original);
      }
      function updateFullscreenViewport() {
        // A framed player and its containing document can both participate
        // in fullscreen layout. Restore each document's own settings on exit.
        const element = document.fullscreenElement;
        if (!element) { restoreFullscreenViewport(); return; }
        if (fullscreenViewport || !document.head) return;
        if (!element.matches('video,iframe') && !element.querySelector('video,iframe')
            && ![...videos].some(isFullscreen)) return;
        const existing = document.querySelector('meta[name="viewport" i]');
        const meta = existing || document.createElement('meta');
        const original = meta.getAttribute('content');
        const content = original || '';
        const fit = /\bviewport-fit\s*=\s*[^,;\s]*/i;
        const applied = fit.test(content) ? content.replace(fit,'viewport-fit=cover')
          : content ? content + ', viewport-fit=cover' : 'viewport-fit=cover';
        if (applied === original) return;
        fullscreenViewport = {meta,original,applied,created:!existing};
        meta.setAttribute('content',applied);
        if (!existing) { meta.name = 'viewport'; document.head.append(meta); }
      }
      function fullscreenChanged(event) {
        if(event && ['webkitbeginfullscreen','webkitendfullscreen','webkitpresentationmodechanged'].includes(event.type)
            && !event.isTrusted)return;
        const video = event?.target;
        // AVKit can return to inline playback via a presentation mode change
        // alone. Clear the remembered begin before consulting isFullscreen.
        const leftNative = video instanceof HTMLVideoElement && (event.type === 'webkitendfullscreen' ||
          (event.type === 'webkitpresentationmodechanged' && !video.webkitDisplayingFullscreen &&
            ['inline','picture-in-picture'].includes(video.webkitPresentationMode)));
        if(video instanceof HTMLVideoElement) {
          if(event.type==='webkitbeginfullscreen')nativeFullscreenVideos.add(video);
          if(leftNative)nativeFullscreenVideos.delete(video);
        }
        if(event?.type==='fullscreenchange') {
          updateFullscreenViewport();
          schedule();
        }
        if(event?.type==='fullscreenchange' && !active) {
          const current=[...videos].filter(video=>isFullscreen(video))
            .sort((a,b)=>b.clientWidth*b.clientHeight-a.clientWidth*a.clientHeight)[0];
          if(current) {
            documentFullscreenVideo=current;
            reportFullscreen(current);
          } else if(documentFullscreenVideo) {
            send('nativeFullscreenEnd',documentFullscreenVideo.getAttribute('data-soulo-media-id')||'');
            documentFullscreenVideo=null;
          }
        }
        if(active?.mode==='document') {
          if(isFullscreen(active.video)) reportFullscreen(active.video);
          else if(active.began) send('nativeFullscreenEnd',active.video.getAttribute('data-soulo-media-id')||'');
        }
        if (['webkitbeginfullscreen','webkitpresentationmodechanged'].includes(event?.type)
            && video instanceof HTMLVideoElement && isFullscreen(video))
          reportFullscreen(video);
        if (event?.type === 'webkitendfullscreen' && video instanceof HTMLVideoElement)
          send('nativeFullscreenEnd',video.getAttribute('data-soulo-media-id') || '');
        if(event?.type==='webkitpresentationmodechanged' && video instanceof HTMLVideoElement && !isFullscreen(video))
          send('nativeFullscreenEnd',video.getAttribute('data-soulo-media-id') || '');
        if (!active) return;
        if (active.mode === 'native') {
          // AVKit and document fullscreen have independent event streams.
          // Baidu can dispatch a document transition while AVKit is rotating;
          // only the active video's own native exit should restore portrait.
          if (event?.target !== active.video) return;
          if (leftNative && (active.began || event.type === 'webkitendfullscreen')) { finish(); return; }
          if (event.type !== 'webkitbeginfullscreen' && !isFullscreen(active.video)) return;
        }
        if (active.mode === 'native' || isFullscreen(active.video)) {
          if (!active.began) {
            active.began = true; clearTimeout(active.timeout); active.cleanup?.(); send('begin', active.token); schedule();
          }
        } else if (active.began) finish();
      }
      // YouTube tools also go through the shared native playback coordinator.
      const youtubeFrame = /(^|\.)(youtube\.com|youtube-nocookie\.com)$/i.test(location.hostname);
      function needsPagePlayer(video) {
        return !youtubeFrame && (!!video.srcObject || /^data:/i.test(video.currentSrc || video.src));
      }
      function reportFullscreen(video) {
        // Do not start another player during a WebKit presentation we requested.
        if (needsPagePlayer(video) || active?.video === video) return;
        send('nativeFullscreen', video.getAttribute('data-soulo-media-id') || '', {
          rate:video.playbackRate, playing:nativePlaying(video), muted:video.muted, landscape:videoLandscape(video)
        });
      }
      let pageMini = null;
      function closePageMini() {
        if (!pageMini) return;
        const {video, bar, original, controls, inline, onToggle} = pageMini;
        pageMini = null;
        bar.remove();
        video.removeEventListener('toggle', onToggle);
        if (video.matches(':popover-open')) video.hidePopover();
        if (video.popover === 'manual') video.removeAttribute('popover');
        if (!controls) video.controls = false;
        if (!inline) video.playsInline = false;
        for (const [key, value, priority, applied] of original) {
          if (video.style.getPropertyValue(key) === applied && video.style.getPropertyPriority(key) === 'important')
            video.style.setProperty(key, value, priority);
        }
        schedule();
      }
      function pinPageVideo(video) {
        if (pageMini?.video === video) return true;
        // An iframe's top layer is still clipped to its frame. Use system PiP there.
        if (window !== window.top || !video.showPopover || video.hasAttribute('popover')) return false;
        closePageMini();
        const bar = document.createElement('div'), original = [];
        const onToggle = () => { if (pageMini?.video === video && !video.matches(':popover-open')) closePageMini(); };
        pageMini = {video, bar, original, controls:video.controls, inline:video.playsInline, onToggle};
        try {
          // Never reparent a playing element. Removing it can detach MediaSource.
          video.popover = 'manual';
          video.playsInline = true;
          video.controls = true;
          const style = {position:'fixed',top:'0px',left:'0px',right:'auto',bottom:'auto',margin:'0px',
            padding:'0px',border:'none',width:'100vw',height:videoLandscape(video)===false?'min(100vw, 100dvh)':'min(56.25vw, 100dvh)',
            'max-width':'none','max-height':'none','object-fit':'contain','background-color':'black',
            'border-radius':'0px',transform:'none','pointer-events':'auto'};
          for (const [key, value] of Object.entries(style)) {
            const old = video.style.getPropertyValue(key), priority = video.style.getPropertyPriority(key);
            video.style.setProperty(key, value, 'important');
            original.push([key, old, priority, video.style.getPropertyValue(key)]);
          }
          video.showPopover();
          if (!video.matches(':popover-open')) throw new Error();
          video.addEventListener('toggle',onToggle);
          bar.popover = 'manual';
          // Leave both corners available to WebKit's own media controls.
          bar.style.cssText = 'all:initial;position:fixed;left:0;top:0;width:100vw;box-sizing:border-box;padding:0 52px;display:flex;justify-content:space-between;pointer-events:none';
          const button = (label, icon, action) => {
            const node = document.createElement('button');
            node.type = 'button';
            node.setAttribute('aria-label',label);
            node.style.cssText = 'all:initial;display:grid;place-items:center;pointer-events:auto;color:white;background:#0007;border-radius:50%;width:44px;height:44px;cursor:pointer';
            node.innerHTML = svg(icon);
            node.addEventListener('click', event => {
              event.stopPropagation();
              if (event.isTrusted && pageMini?.video === video) action();
            });
            bar.append(node);
          };
          button(labels[5], '<path d="M5 5l14 14M19 5L5 19"/>', closePageMini);
          button(labels[0], '<path d="M4 9V4h5m6 0h5v5m0 6v5h-5m-6 0H4v-5"/>', () => {
            closePageMini(); enterFullscreen(video);
          });
          document.documentElement.append(bar);
          bar.showPopover();
          if (!bar.matches(':popover-open')) throw new Error();
          schedule();
          return true;
        } catch (_) { closePageMini(); return false; }
      }
      function playInPage(video, mini) {
        if (!mini) { closePageMini(); enterFullscreen(video); return; }
        const failed = () => send('miniFailed', video.getAttribute('data-soulo-media-id') || '');
        if (video.disablePictureInPicture) { failed(); return; }
        const pinned = pinPageVideo(video);
        const show = () => {
          if (pinned || !video.isConnected) return;
          if (document.pictureInPictureEnabled && video.requestPictureInPicture) return video.requestPictureInPicture();
          if (video.webkitSupportsPresentationMode?.('picture-in-picture') && video.webkitSetPresentationMode)
            return video.webkitSetPresentationMode('picture-in-picture');
          failed();
        };
        const reject = () => {
          if (pinned && pageMini?.video !== video) return;
          if (pinned) closePageMini();
          if (video.isConnected) failed();
        };
        try {
          if (video.paused) Promise.resolve(video.play()).then(show).catch(reject);
          else Promise.resolve(show()).catch(reject);
        } catch (_) { reject(); }
      }
      function enterFullscreen(video, onFailure = null) {
        if (active || isFullscreen(video)) return;
        const token = globalThis.crypto?.randomUUID?.() || Date.now().toString(36) + Math.random().toString(36);
        active = {video, token, onFailure, began:false, timeout:setTimeout(() => { if (active?.token === token) finish('failed'); }, 5000)};
        let playbackReady = !video.paused;
        const failed = () => { if (active?.token === token && !active.began) finish('failed'); };
        const request = () => {
          if (active?.token !== token || active.began || active.requested) return;
          if (!video.isConnected) { failed(); return; }
          // Later feed/playlist videos can still be loading or switching source.
          // Transfer an actual decoded frame, never an empty AVKit surface.
          if (!playbackReady || video.readyState < 2 || !video.videoWidth || !video.videoHeight) return;
          active.requested = true;
          const documentFullscreen = () => {
            if (active?.token !== token) return;
            if (!document.fullscreenEnabled || typeof video.requestFullscreen !== 'function') { failed(); return; }
            active.mode = 'document';
            active.documentControls=video.controls;video.controls=true;
            send('prepare', token, {landscape:videoLandscape(video)});
            try { Promise.resolve(video.requestFullscreen()).catch(failed); } catch (_) { failed(); }
          };
          // Enter native fullscreen first; the coordinator waits for AVKit's
          // video transform to settle before applying the landscape preference.
          if (typeof video.webkitEnterFullscreen === 'function' && video.webkitSupportsFullscreen !== false) {
            active.mode = 'native';
            const landscape=videoLandscape(video);
            const enter=()=>{try { video.webkitEnterFullscreen(); } catch (_) { documentFullscreen(); }};
            send('prepare', token, {landscape,native:true});
            enter();
          } else documentFullscreen();
        };
        const readyEvents = ['loadeddata','canplay','playing'];
        readyEvents.forEach(event => video.addEventListener(event, request));
        active.cleanup = () => readyEvents.forEach(event => video.removeEventListener(event, request));
        if (video.paused) {
          // Start loading inside the real user gesture. WebKit grants media
          // playback here; completion only requests fullscreen for this session.
          try {
            Promise.resolve(video.play()).then(() => {
              if (active?.token !== token) return;
              playbackReady = true; request();
            }, failed);
          } catch (_) { failed(); }
        } else {
          // A playing, ready video keeps synchronous native fullscreen entry.
          request();
        }
      }
      function prune() {
        for (const video of videos) if (!video.isConnected) {
          if (pageMini?.video === video) closePageMini();
          intersection.unobserve(video); visibleVideos.delete(video); floatingVideos.delete(video); videos.delete(video);
          scheduleToolbarVideos();
        }
        for (const [video, button] of controls) {
          if (!video.isConnected) {
            if (expandedGroup === button) collapse();
            if (active?.video === video) finish();
            send('inlineVideoUnavailable',video.getAttribute('data-soulo-media-id')||'');
            button.__souloSourceWatch?.();
            button.remove(); resize.unobserve(video); controls.delete(video);
          }
        }
        let removedRoot = false;
        for (const root of roots) if (root.host && !root.host.isConnected) { roots.delete(root); removedRoot = true; }
        if (removedRoot) {
          observer.disconnect();
          roots.forEach(root => observer.observe(root, observationOptions()));
        }
      }
      function layout() {
        frame = 0;
        if(!toolsEnabled){reportBottomControls(false);return;}
        prune();
        if (document.fullscreenElement) {
          finishControlDrag(); collapse();
          controls.forEach(button => setStyleIfChanged(button,'display','none'));
          if(fallback?.group)setStyleIfChanged(fallback.group,'display','none');
          reportBottomControls(false);
          return;
        }
        const viewport = overlay.metrics(), styles = new Map(), updates = [];
        let needsClearance = false;
        const hasEmbeddedFrame = document.querySelector('iframe') !== null;
        // Read all geometry first. Interleaving a floating control's writes with
        // the next video's reads forces repeated layout on result-heavy pages.
        const layoutVideos = new Set(visibleVideos);
        floatingVideos.forEach(video => layoutVideos.add(video));
        for (const video of layoutVideos) {
          const button = controls.get(video);
          if (!button) continue;
          const r = video.getBoundingClientRect();
          const inViewport = r.right > 44 && r.bottom > 44 && r.left < innerWidth - 44 && r.top < innerHeight - 44;
          const videoVisible = pageMini?.video !== video && !active?.began && r.width >= 100 && r.height >= 70
            && (inViewport || floatingVideos.has(video)) && isVisible(video, styles)
            && (!hasEmbeddedFrame || floatingVideos.has(video) || !coveredByEmbeddedPlayer(r));
          if (videoVisible) needsClearance ||= needsBottomClearance(video, r, styles);
          const visible = toolsEnabled && videoVisible;
          if (visible && !button.__souloAvailabilityReported) {
            inlineControlsSeen = true;
            if (fallback) { fallback.group?.remove(); fallback = null; }
            button.__souloAvailabilityReported = true;
            send('inlineVideoAvailable', video.getAttribute('data-soulo-media-id') || '', {playing:nativePlaying(video)});
          }
          const width = (button === expandedGroup ? expandedWidth() : controlSize) * viewport.unit;
          updates.push({button, visible, width,
            left:Math.max(viewport.left+viewport.gap,Math.min(r.right-viewport.gap,viewport.left+viewport.width-viewport.gap)-width),
            top:Math.max(viewport.top+viewport.gap,Math.min(r.top+viewport.gap,viewport.top+viewport.height-controlSize*viewport.unit-viewport.gap))});
        }
        reportBottomControls(needsClearance);
        layoutFallback(viewport, styles);
        for (const {button,visible,left,top,width} of updates) {
          if (!visible && expandedGroup === button) collapse();
          if (!visible && controlDrag?.group === button) finishControlDrag();
          setStyleIfChanged(button,'display',visible ? 'flex' : 'none');
          if (!visible) continue;
          overlay.apply(button,viewport);
          setStyleIfChanged(button,'max-width',Math.max(controlSize,viewport.width/viewport.unit-16)+'px');
          placeControl(button,viewport,left,top,width);
        }
      }
      function setStyleIfChanged(element,property,value) {
        if(element.style.getPropertyValue(property)!==value)element.style.setProperty(property,value,'important');
      }
      function boundedControlPosition(viewport,left,top,width) {
        const x=viewport.left+viewport.gap,y=viewport.top+viewport.gap;
        return {left:Math.max(x,Math.min(left,Math.max(x,viewport.left+viewport.width-width-viewport.gap))),
          top:Math.max(y,Math.min(top,Math.max(y,viewport.top+viewport.height-controlSize*viewport.unit-viewport.gap)))};
      }
      function placeControl(group,viewport,left,top,width) {
        const position=temporaryPlacements.get(group)||{};
        temporaryPlacements.set(group,position);
        // A deliberate drag detaches the control from the video box. Anchor
        // its trailing edge to the viewport so expanding keeps the toggle in
        // place, and scrolling the source video away does not pull it back.
        const pinned=position.pinned;
        const bounded=boundedControlPosition(viewport,
          pinned ? viewport.left+pinned.right*viewport.unit-width : left,
          pinned ? viewport.top+pinned.top*viewport.unit : top,width);
        setStyleIfChanged(group,'left',bounded.left+'px');setStyleIfChanged(group,'top',bounded.top+'px');
      }
      function moveControl(drag) {
        const viewport=overlay.metrics(),position=temporaryPlacements.get(drag.group);
        if(!position||!drag.group.isConnected)return;
        const width=controlSize*viewport.unit;
        const point=boundedControlPosition(viewport,drag.left+drag.dx,drag.top+drag.dy,width);
        if(!position.pinned && Math.hypot(drag.dx,drag.dy)<=4*viewport.unit)return;
        position.pinned={right:(point.left+width-viewport.left)/viewport.unit,top:(point.top-viewport.top)/viewport.unit};
        if(drag.video)floatingVideos.add(drag.video);
        overlay.apply(drag.group,viewport);
        setStyleIfChanged(drag.group,'left',point.left+'px');setStyleIfChanged(drag.group,'top',point.top+'px');
      }
      function finishControlDrag(event) {
        const drag=controlDrag;
        if(!drag||(event&&event.pointerId!==drag.id))return;
        controlDrag=null;clearTimeout(drag.timer);
        if(controlDragFrame)cancelAnimationFrame(controlDragFrame);controlDragFrame=0;
        if(drag.held) {
          moveControl(drag);
          drag.handle.__souloSuppressClickUntil=performance.now()+700;
          drag.group.removeAttribute('data-soulo-video-dragging');
          drag.handle.style.removeProperty('cursor');
          drag.handle.style.setProperty('background','transparent','important');
          try{drag.handle.releasePointerCapture(drag.id);}catch(_){}
          if(event){event.preventDefault();event.stopImmediatePropagation();}
        }
      }
      function installTemporaryDrag(group,handle,video=null) {
        handle.style.setProperty('touch-action','none','important');
        handle.addEventListener('contextmenu',event=>{event.preventDefault();event.stopImmediatePropagation();});
        handle.addEventListener('pointerdown',event=>{
          if(!event.isTrusted||event.button!==0||event.isPrimary===false||controlDrag)return;
          handle.__souloSuppressClickUntil=0;
          if(!temporaryPlacements.has(group))return;
          const rect=handle.getBoundingClientRect();
          const drag={group,handle,video,id:event.pointerId,x:event.clientX,y:event.clientY,left:rect.left,top:rect.top,dx:0,dy:0,held:false,timer:0};
          controlDrag=drag;
          drag.timer=setTimeout(()=>{
            if(controlDrag!==drag||!group.isConnected||!toolsEnabled){finishControlDrag();return;}
            drag.held=true;collapse();
            group.setAttribute('data-soulo-video-dragging','');handle.style.setProperty('cursor','grabbing','important');
            try{handle.setPointerCapture(drag.id);}catch(_){}
            moveControl(drag);
          },450);
        });
        handle.addEventListener('lostpointercapture',finishControlDrag);
      }
      window.addEventListener('pointermove',event=>{
        const drag=controlDrag;if(!drag||event.pointerId!==drag.id)return;
        drag.dx=event.clientX-drag.x;drag.dy=event.clientY-drag.y;
        if(!drag.held) {
          if(Math.hypot(drag.dx,drag.dy)>8*overlay.metrics().unit) {
            drag.handle.__souloSuppressClickUntil=performance.now()+700;finishControlDrag();
          }
          return;
        }
        event.preventDefault();event.stopImmediatePropagation();
        if(!controlDragFrame)controlDragFrame=requestAnimationFrame(()=>{controlDragFrame=0;if(controlDrag===drag)moveControl(drag);});
      },{capture:true,passive:false});
      for(const name of ['pointerup','pointercancel'])window.addEventListener(name,finishControlDrag,{capture:true,passive:false});
      window.addEventListener('blur',()=>finishControlDrag());
      document.addEventListener('visibilitychange',()=>{
        if (document.hidden) finishControlDrag();
        else for (const [v,button] of controls) {
          if (button.__souloSourceWatch && !preloadMark && visibleVideos.has(v))
            send('sourceReady',v.getAttribute('data-soulo-media-id')||'');
        }
      });
      function schedule() { if(toolsEnabled && !frame)frame=requestAnimationFrame(layout); }
      function collapse() {
        if (!expandedGroup) return;
        const group = expandedGroup; expandedGroup = null;
        group.style.setProperty('width', controlSize+'px', 'important');
        group.style.setProperty('height', controlSize+'px', 'important');
        group.querySelectorAll('[data-video-action]').forEach(el => showAction(el, false));
        const toggle = group.querySelector('[data-video-toggle]');
        setToggleState(toggle,false);
        schedule();
      }
      function setControlLabel(button,label) {
        if(!button)return;
        button.setAttribute('aria-label',label);button.title=label;
      }
      function setToggleState(toggle,expanded) {
        toggle.setAttribute('aria-expanded',expanded ? 'true' : 'false');
        toggle.firstElementChild.style.setProperty('display',expanded ? 'none' : 'block','important');
        toggle.lastElementChild.style.setProperty('display',expanded ? 'block' : 'none','important');
        setControlLabel(toggle,labels[expanded ? 5 : 3]);
      }
      window.addEventListener('click',event => {
        const button=(event.composedPath?.() || []).find(node => node instanceof Element && typeof node.__souloVideoAction === 'function');
        if(!button)return;
        event.preventDefault();event.stopImmediatePropagation();
        if(performance.now()<(button.__souloSuppressClickUntil||0)){button.__souloSuppressClickUntil=0;return;}
        button.__souloVideoAction(event);
      },true);
      const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
      function configureMotion(group) {
        // Resize once; animating a blurred surface's width forces repaint on every frame.
        group.style.setProperty('transition', 'none', 'important');
        group.querySelectorAll('[data-video-action]').forEach(action => {
          action.style.setProperty('transition', reducedMotion.matches ? 'none' : 'opacity 100ms ease', 'important');
        });
      }
      function showAction(action, visible) {
        if (action.hasAttribute('data-video-download') && !downloadControlsVisible) visible = false;
        action.style.setProperty('display', visible ? 'flex' : 'none', 'important');
        action.style.setProperty('opacity', visible ? '1' : '0', 'important');
        action.style.setProperty('transform', visible ? 'translateX(0)' : 'translateX(6px)', 'important');
        action.style.setProperty('pointer-events', visible ? 'auto' : 'none', 'important');
        action.setAttribute('aria-hidden', visible ? 'false' : 'true');
        action.tabIndex = visible ? 0 : -1;
      }
      reducedMotion.addEventListener('change', () => controls.forEach(configureMotion));
      const svg = content => '<svg width="20" height="20" style="width:20px!important;height:20px!important;min-width:20px!important;flex:0 0 20px!important;display:block!important" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + content + '</svg>';
      const toolsIcon = svg('<path d="M10 19H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v6"/><path data-video-toggle-play="" d="m8 7 5 3-5 3Z" fill="currentColor" stroke="none"/><path d="M14 16h2m3 0h3m-8 5h5"/><circle cx="17.5" cy="16" r="1.5"/><circle cx="20.5" cy="21" r="1.5"/>');
      const resize = new ResizeObserver(schedule);
      const intersection = new IntersectionObserver(entries => {
        for (const entry of entries) {
          const video = entry.target;
          if (entry.isIntersecting) { visibleVideos.add(video); if(toolsEnabled)createControl(video); }
          else {
            visibleVideos.delete(video);
            const button = controls.get(video);
            if (!floatingVideos.has(video)) {
              if (expandedGroup === button) collapse();
              if (button) setStyleIfChanged(button,'display','none');
            }
          }
        }
        scheduleToolbarVideos();
        schedule();
      }, {rootMargin:'64px'});
      function add(video) {
        if (videos.has(video)) return;
        if (!video.getAttribute('data-soulo-media-id'))
          video.setAttribute('data-soulo-media-id',globalThis.crypto?.randomUUID?.() || Date.now().toString(36)+Math.random().toString(36));
        for (const event of ['webkitbeginfullscreen','webkitendfullscreen','webkitpresentationmodechanged'])
          video.addEventListener(event,fullscreenChanged);
        for (const event of ['play','playing','pause','waiting','ended','volumechange']) video.addEventListener(event,nativePlaybackChanged);
        videos.add(video); intersection.observe(video);
        for (const event of ['loadstart','loadedmetadata','playing','pause','ended','ratechange','emptied','error'])
          video.addEventListener(event, scheduleToolbarVideos);
        scheduleToolbarVideos();
        const sourceReady = () => send('sourceReady', video.getAttribute('data-soulo-media-id') || '');
        video.addEventListener('loadedmetadata', sourceReady);
        sourceReady();
        // Media documents may enter AVKit before a video intersects the page
        // or before our mutation scan runs. Recover the current native session.
        if (isFullscreen(video)) reportFullscreen(video);
      }
      function createGroup() {
        const button = document.createElement('div');
        button.setAttribute('data-soulo-video-rotate', '');
        button.setAttribute('role', 'group');
        button.style.cssText = 'all:initial!important;position:fixed!important;z-index:2147483646!important;display:none!important;width:40px!important;max-width:calc(100vw - 16px)!important;height:40px!important;flex-direction:row!important;align-items:center!important;justify-content:flex-end!important;border-radius:20px!important;background:rgba(24,25,29,.7)!important;backdrop-filter:blur(16px) saturate(1.2)!important;-webkit-backdrop-filter:blur(16px) saturate(1.2)!important;box-shadow:inset 0 0 0 1px rgba(255,255,255,.16),0 2px 8px rgba(0,0,0,.16)!important;color:rgba(255,255,255,.94)!important;pointer-events:auto!important;touch-action:manipulation!important;isolation:isolate!important;overflow:hidden!important;user-select:none!important;-webkit-user-select:none!important;-webkit-touch-callout:none!important;';
        button.__souloControlStyle = 'all:initial!important;box-sizing:border-box!important;width:40px!important;min-width:40px!important;min-height:40px!important;height:40px!important;display:flex!important;flex-direction:row!important;gap:0!important;padding:0!important;align-items:center!important;justify-content:center!important;border-radius:50%!important;color:rgba(255,255,255,.94)!important;cursor:pointer!important;user-select:none!important;-webkit-user-select:none!important;-webkit-touch-callout:none!important;font:600 14px -apple-system,sans-serif!important;';
        return button;
      }
      function fallbackAnchor(token) {
        const usable = node => {
          if (!node?.isConnected || node === document.body || node === document.documentElement) return false;
          const rect=node.getBoundingClientRect();
          return rect.width >= 100 && rect.height >= 70 && isVisible(node,new Map());
        };
        const video=[...videos].find(node=>node.getAttribute('data-soulo-media-id')===token);
        if(video)for(let node=video.parentElement;node && node!==document.body;node=node.parentElement) {
          if(usable(node))return node;
        }
        for(const selector of ['#player','#player_a','#player_b','#playleft','#playbox','#video-player',
          '#videoPlayer','#videoBox','.dplayer','.artplayer-app','.jwplayer','.video-js',
          '.player-box','.player-container','.video-player','.video-container',
          'iframe[src*="player" i]','iframe[src*="playurl" i]']) {
          for(const root of roots)for(const node of root.querySelectorAll(selector))if(usable(node))return node;
        }
        // A selected embedded player document can itself be the video box.
        if(window!==window.top && innerWidth>=100 && innerHeight>=70)return document.documentElement;
        return null;
      }
      function layoutFallback(viewport, styles) {
        if(!fallback)return;
        const anchor=fallbackAnchor(fallback.token), anchored=!!anchor;
        if(fallback.anchored!==anchored) {
          fallback.anchored=anchored;
          send('fallbackPlacement',fallback.token,{anchored,placementID:fallback.placementID});
        }
        if(!anchor || !toolsEnabled || inlineControlsSeen || active?.began) {
          if(fallback.group)setStyleIfChanged(fallback.group,'display','none');return;
        }
        if(!fallback.group) {
          const group=createGroup(), play=document.createElement('button');
          group.setAttribute('data-soulo-video-fallback','');
          play.type='button';play.style.cssText=group.__souloControlStyle;
          play.setAttribute('data-video-fallback-play','');setControlLabel(play,fallback.label);
          play.innerHTML=svg('<path d="M9 5.5 19 12 9 18.5Z" fill="currentColor" stroke-linejoin="round"/>');
          if (fallback.preloaded) play.querySelector('svg').style.setProperty('color','#30d158','important');
          play.__souloVideoAction=event=>{
            event.preventDefault();event.stopImmediatePropagation();
            if(event.isTrusted && fallback && !inlineControlsSeen)send('fallbackPlayer',fallback.token,{placementID:fallback.placementID});
          };
          group.append(play);installTemporaryDrag(group,play);configureMotion(group);document.documentElement.append(group);fallback.group=group;
        }
        const rect=anchor===document.documentElement
          ? {left:0,top:0,right:innerWidth,bottom:innerHeight,width:innerWidth,height:innerHeight}
          : anchor.getBoundingClientRect();
        const size=controlSize*viewport.unit, gap=viewport.gap;
        // Follow the box until a deliberate drag detaches this document's
        // control; a removed/hidden source still retires it above.
        const left=Math.min(rect.right-gap-size,viewport.left+viewport.width-gap-size);
        const top=Math.max(rect.top+gap,viewport.top+gap);
        const group=fallback.group;
        const visible=!!temporaryPlacements.get(group)?.pinned || (rect.right>viewport.left+size+gap && rect.left<viewport.left+viewport.width-size
          && rect.top<viewport.top+viewport.height-size-gap && rect.bottom>top+size+gap);
        setStyleIfChanged(group,'display',visible?'flex':'none');
        if(visible) {
          overlay.apply(group,viewport);
          placeControl(group,viewport,Math.max(rect.left+gap,viewport.left+gap,left),top,size);
        }
      }
      // Web players may cancel touchstart or change layout before WebKit
      // dispatches click. Accept a single, stationary tap on the control itself.
      // Keep click for mouse, keyboard and accessibility activation.
      function installVideoActionTap(control) {
        let contact;
        const cancel = () => { contact = null; };
        const moved = point => !contact || !point || point.identifier !== contact.id ||
          Math.hypot(point.clientX - contact.x, point.clientY - contact.y) > 8;
        control.addEventListener('touchstart', event => {
          cancel();
          if (!event.isTrusted || event.touches.length !== 1) return;
          const point = event.touches[0];
          contact = {id:point.identifier, x:point.clientX, y:point.clientY, time:event.timeStamp};
        }, {passive:true});
        control.addEventListener('touchmove', event => {
          if (event.touches.length !== 1 || moved(event.touches[0])) cancel();
        }, {passive:true});
        control.addEventListener('touchcancel', cancel, {passive:true});
        control.addEventListener('touchend', event => {
          if (!event.isTrusted || !event.cancelable) return;
          const point = event.changedTouches[0];
          const tap = !event.touches.length && !moved(point) && event.timeStamp - contact.time < 500;
          cancel();
          // A hold or slide must not fall through to a synthesized click.
          event.preventDefault();
          if (!tap || !control.isConnected || control.getAttribute('aria-hidden') !== 'false') return;
          // WebKit targets touchend at the original touchstart element. With
          // WKWebView.pageZoom, Touch.clientX/Y can be scaled differently from
          // DOMRect. Compare the two touch samples only, never a second hit test.
          control.__souloVideoAction(event);
        }, {passive:false});
      }
      function createControl(video) {
        if (controls.has(video)) return;
        const button = createGroup();
        button.dataset.souloMediaID = video.getAttribute('data-soulo-media-id');
        const controlStyle = button.__souloControlStyle;

        const fullscreen = document.createElement('button'); fullscreen.type = 'button'; fullscreen.style.cssText = controlStyle;
        fullscreen.setAttribute('data-video-fullscreen','');
        fullscreen.setAttribute('aria-label', labels[0]); fullscreen.title = labels[0];
        fullscreen.innerHTML = svg('<path d="M9 5.5 19 12 9 18.5Z" fill="currentColor" stroke-linejoin="round"/>');
        fullscreen.__souloVideoAction = event => {
          event.preventDefault(); event.stopImmediatePropagation();
          if (!event.isTrusted || !video.isConnected) return;
          collapse();
          if (needsPagePlayer(video)) { playInPage(video,false); return; }
          send('fullscreenPlayer',button.dataset.souloMediaID,{landscape:videoLandscape(video),play:true});
        };
        const mini = document.createElement('button'); mini.type = 'button'; mini.style.cssText = controlStyle;
        mini.setAttribute('data-video-mini','');
        // Match the overlapping outlines of the native pip symbol.
        mini.innerHTML = svg('<path d="M9 17H4a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v3"/><rect x="11" y="11" width="11" height="9" rx="2"/>');
        mini.__souloVideoAction = event => {
          event.preventDefault(); event.stopImmediatePropagation();
          if (!event.isTrusted || !video.isConnected) return;
          collapse();
          if (needsPagePlayer(video)) { playInPage(video,true); return; }
          send('miniPlayer',button.dataset.souloMediaID,{landscape:videoLandscape(video)});
        };
        const download = document.createElement('button'); download.type = 'button'; download.style.cssText = controlStyle;
        download.setAttribute('data-video-download','');
        download.setAttribute('aria-label', labels[2]); download.title = labels[2];
        download.innerHTML = svg('<path d="M12 3v12m-4-4 4 4 4-4M5 17v2a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-2"/>');
        download.__souloVideoAction = event => {
          event.preventDefault(); event.stopImmediatePropagation(); if (!event.isTrusted) return;
          collapse();
          if (video.isConnected) send('download',button.dataset.souloMediaID);
        };
        const speed = document.createElement('button'); speed.type = 'button'; speed.style.cssText = controlStyle;
        speed.setAttribute('aria-label', labels[1]); speed.title = labels[1];
        speed.innerHTML = svg('<circle cx="12" cy="12" r="8.5"/><path d="M12 5v1M5 12h1m12 0h1M7 7l.7.7m4.3 4.3 4-4"/><circle cx="12" cy="12" r="1.3" fill="currentColor" stroke="none"/>');
        const updateRate = () => { speed.setAttribute('aria-valuetext', video.playbackRate + '×'); };
        video.addEventListener('ratechange', updateRate); updateRate();
        speed.__souloVideoAction = event => {
          event.preventDefault(); event.stopImmediatePropagation(); if (!event.isTrusted) return;
          collapse();
          try { window.webkit.messageHandlers.souloVideoOrientation.postMessage({action:'speed',token:button.dataset.souloMediaID,rate:video.playbackRate}); } catch (_) {}
        };
        const episodes = document.createElement('button'); episodes.type='button'; episodes.style.cssText=controlStyle;
        episodes.setAttribute('data-video-episodes','');
        episodes.innerHTML=svg('<path d="M9 6h12M9 12h12M9 18h12M3 5h2v3M3 11h2l-2 3h2M3 18h2"/>');
        episodes.__souloVideoAction = event => {
          event.preventDefault(); event.stopImmediatePropagation(); if (!event.isTrusted) return;
          if (!episodesAvailable) return;
          collapse(); send('episodes',button.dataset.souloMediaID);
        };
        const settings = document.createElement('button'); settings.type='button'; settings.style.cssText=controlStyle;
        settings.setAttribute('data-video-settings','');
        settings.innerHTML=svg('<path d="m9 3-.5 3-2.5 1-2.5-1-1.5 3 2 2v3l-2 2 1.5 3 2.5-1 2.5 1 .5 3h4l.5-3 2.5-1 2.5 1 1.5-3-2-2v-3l2-2-1.5-3-2.5 1-2.5-1-.5-3Z"/><circle cx="11" cy="12" r="3"/>');
        settings.__souloVideoAction = event => {
          event.preventDefault(); event.stopImmediatePropagation();
          if (!event.isTrusted || !video.isConnected) return;
          collapse(); send('settings',button.dataset.souloMediaID);
        };
        const actions = [mini, download, speed, fullscreen, episodes, settings];
        actions.forEach((action,index) => setControlLabel(action,labels[actionLabels[index]]));
        for (const action of actions) {
          installVideoActionTap(action);
          action.style.setProperty('min-width','20px','important');
          action.setAttribute('data-video-action', ''); showAction(action, false);
          action.addEventListener('pointerdown', () => action.style.setProperty('background','rgba(255,255,255,.14)','important'));
          for (const event of ['pointerup','pointercancel','pointerleave']) action.addEventListener(event, () => action.style.setProperty('background','transparent','important'));
        }
        const toggle = document.createElement('button'); toggle.type = 'button'; toggle.style.cssText = controlStyle;
        toggle.setAttribute('data-video-toggle',''); toggle.setAttribute('aria-label', labels[3]);
        toggle.title = labels[3]; toggle.innerHTML = toolsIcon + svg('<path d="m10 7 5 5-5 5"/>'); setToggleState(toggle,false);
        toggle.addEventListener('pointerdown', () => toggle.style.setProperty('background','rgba(255,255,255,.14)','important'));
        for (const event of ['pointerup','pointercancel','pointerleave']) toggle.addEventListener(event, () => toggle.style.setProperty('background','transparent','important'));

        toggle.__souloVideoAction = event => {
          event.preventDefault(); event.stopImmediatePropagation(); if (!event.isTrusted) return;
          const wasExpanded = expandedGroup === button; collapse(); if (wasExpanded) return;
          expandedGroup = button; button.style.setProperty('width',expandedWidth()+'px','important');
          for (const action of actions) showAction(action, action !== episodes || episodesAvailable);
          send('toolsOpened', button.dataset.souloMediaID);
          setToggleState(toggle,true); schedule();
        };
        button.append(...actions, toggle);
        installTemporaryDrag(button,toggle,video);
        configureMotion(button);
        document.documentElement.append(button);
        controls.set(video, button); resize.observe(video);
      }
      function scan(root = document) {
        if ((root === document || root instanceof ShadowRoot) && !roots.has(root)) {
          roots.add(root); observer.observe(root, observationOptions());
        }
        if (root instanceof Element && root.matches('video')) add(root);
        if (root instanceof Element && root.shadowRoot) scan(root.shadowRoot);
        root.querySelectorAll('video').forEach(add);
        if(toolsEnabled)root.querySelectorAll('*').forEach(el => { if (el.shadowRoot) scan(el.shadowRoot); });
        schedule();
      }
      const observer = new MutationObserver(records => {
        // Text-only pages often animate classes/styles while scrolling. There
        // is no video geometry to update until a media element is discovered.
        if (!videos.size && !fallback && records.every(record => record.type === 'attributes')) return;
        const ownUI='[data-soulo-video-rotate],[data-soulo-hold-speed],#soulo-episode-dock';
        if (records.every(r =>
          (r.target instanceof Element && r.target.closest(ownUI))
          || (r.type === 'childList' && [...r.addedNodes, ...r.removedNodes].every(n =>
            n instanceof Element && n.matches(ownUI))))) return;
        for (const record of records) for (const node of record.addedNodes) {
          if (node instanceof Element && !node.matches(ownUI)) pending.add(node);
        }
        if (!scanTimer) scanTimer = setTimeout(() => {
          scanTimer = 0;
          pending.forEach(node => {
            if (!node.isConnected) return;
            // Scanning an added parent already covers its added descendants.
            for (let parent = node.parentElement; parent; parent = parent.parentElement) {
              if (pending.has(parent)) return;
            }
            scan(node);
          }); pending.clear();
          // Hidden tabs may suspend animation frames. Release detached videos
          // and controls even while layout is paused.
          prune();
          schedule();
        }, 150);
      });
      // With preload="none" or a custom page player, currentSrc and
      // duration may stay empty until the first tap. Never call load()/play().
      function preloadSource(video) {
        if (video.srcObject) return '';
        const declared = video.getAttribute('src')?.trim() ? video.src : '';
        if (video.currentSrc && video.currentSrc !== document.URL) {
          return !declared || video.currentSrc === declared ? video.currentSrc : '';
        }
        if (declared) return declared;
        const sources = [...video.querySelectorAll('source[src]')].filter(item=>item.getAttribute('src').trim());
        return sources.length === 1 ? sources[0].src : '';
      }
      function hasHeadroom(video,seconds) {
        if (video.readyState<3) return false;
        const t=video.currentTime;
        const end=Math.min(Number.isFinite(video.duration) ? video.duration-0.25 : Infinity,
                           t+seconds*Math.max(1,video.playbackRate));
        for(let i=0;i<video.buffered.length;++i) {
          if(video.buffered.start(i)<=t && video.buffered.end(i)>=end) return true;
        }
        return false;
      }
      function preloadTarget(token,explicit) {
        const v = [...videos].find(video => video.isConnected && video.getAttribute('data-soulo-media-id') === token);
        const button = controls.get(v);
        if (!button?.isConnected || !toolsEnabled || !button.__souloAvailabilityReported ||
            document.hidden || button.style.display==='none' || youtubeFrame || isFullscreen(v)) return null;
        const r = v.getBoundingClientRect();
        if (Math.min(innerWidth,r.right)-Math.max(0,r.left)<150 ||
            Math.min(innerHeight,r.bottom)-Math.max(0,r.top)<86) return null;
        const src = preloadSource(v);
        // Only an opted-in, visible player gets a source observer. A lazy
        // player may assign src without ever firing loadedmetadata.
        if (!button.__souloSourceWatch) {
          let last = src;
          const changed = () => {
            const next = preloadSource(v);
            if (last === next) return;
            last = next;
            button.__souloWaitingForBuffer?.();
            if (preloadMark?.video===v) {
              if (preloadMark.src===next) return;
              preloadMark.reset();
            }
            send('inlineSourceChanged',token);
          };
          const observer = new MutationObserver(changed);
          observer.observe(v,{subtree:true,childList:true,attributes:true,attributeFilter:['src']});
          v.addEventListener('loadstart',changed);
          v.addEventListener('emptied',changed);
          button.__souloSourceWatch = () => {
            button.__souloWaitingForBuffer?.();
            observer.disconnect();
            v.removeEventListener('loadstart',changed);
            v.removeEventListener('emptied',changed);
            if (preloadMark?.video===v) preloadMark.reset();
          };
        }
        if (!src || v.ended || v.seeking || v.mediaKeys || needsPagePlayer(v) || v.duration===Infinity ||
            (Number.isFinite(v.duration) && v.duration<12) || (!explicit && !v.paused && v.muted)) return null;
        if (!explicit && v.paused && [...visibleVideos].some(other => other!==v &&
            controls.get(other)?.__souloAvailabilityReported && controls.get(other).style.display!=='none')) return null;
        if (!v.paused && !hasHeadroom(v,5)) {
          if (!button.__souloWaitingForBuffer) {
            const retry = () => {
              if (!v.paused && !hasHeadroom(v,5)) return;
              button.__souloWaitingForBuffer?.();
              if (v.isConnected && preloadSource(v)===src) send('sourceReady',token);
            };
            button.__souloWaitingForBuffer = () => {
              v.removeEventListener('progress',retry);
              v.removeEventListener('pause',retry);
              button.__souloWaitingForBuffer=null;
            };
            v.addEventListener('progress',retry);
            v.addEventListener('pause',retry);
          }
          return null;
        }
        button.__souloWaitingForBuffer?.();
        return {src,position:v.currentTime};
      }
      let preloadMark = null;
      function setPreloaded(token,src,id,on,coverage=[]) {
        if (!on) {
          if (preloadMark?.id !== id) return false;
          const {icon,toggle,watch} = preloadMark;
          watch.abort();
          icon.style.removeProperty('color');
          toggle?.style.removeProperty('color');
          preloadMark = null;
          return true;
        }
        const video = [...videos].find(v => v.isConnected && v.getAttribute('data-soulo-media-id')===token);
        const icon = controls.get(video)?.querySelector('[data-video-fullscreen] svg');
        if (!icon || !toolsEnabled || !src || preloadSource(video)!==src || video.ended || video.mediaKeys || needsPagePlayer(video)) return false;
        if (preloadMark) setPreloaded(null,null,preloadMark.id,false);
        const watch = new AbortController(), options = {signal:watch.signal};
        const allowed = () => {
          if (video.ended || video.seeking || preloadSource(video)!==src || video.mediaKeys ||
              document.hidden || !video.isConnected || !visibleVideos.has(video)) return false;
          return video.paused || hasHeadroom(video,12);
        };
        const toggle=controls.get(video)?.querySelector('[data-video-toggle-play]');
        let green = null;
        const paint = () => {
          const t = video.currentTime;
          const ready = coverage.length!==3 || (!video.seeking && t>=coverage[0] && t<coverage[1] &&
            (coverage[1]>=coverage[2] || t+1.5*Math.max(1,video.playbackRate)<=coverage[1]));
          if (green===ready) return;
          green=ready;
          for(const node of [toggle,icon]) {
            if (ready) node?.style.setProperty('color','#30d158','important');
            else node?.style.removeProperty('color');
          }
        };
        paint();
        const reset = () => {
          if (setPreloaded(token,src,id,false)) send('preloadInvalidated',token,{id});
        };
        preloadMark = {id,watch,icon,toggle,allowed,video,src,reset,extend(end) {
          if (coverage.length===3 && end>coverage[1]) { coverage[1]=end; paint(); }
        }};
        for (const name of ['emptied','loadstart']) video.addEventListener(name,() => {
          if (preloadSource(video)!==src) reset();
        },options);
        for (const name of ['ended','encrypted']) video.addEventListener(name,reset,options);
        window.addEventListener('pagehide',reset,options);
        let running = true;
        const update = on => {
          if (on === running) return;
          running = on;
          send(on ? 'preloadResume' : 'preloadInterrupted',token,{id});
        };
        const check = () => { paint(); update(allowed()); };
        for (const name of ['play','waiting','seeking']) video.addEventListener(name,() => { paint(); update(false); },options);
        for (const name of ['pause','playing','progress','timeupdate','seeked','ratechange']) video.addEventListener(name,check,options);
        document.addEventListener('visibilitychange',check,options);
        const visibility = new IntersectionObserver(entries => update(entries[0]?.isIntersecting && allowed()));
        visibility.observe(video);
        watch.signal.addEventListener('abort',()=>visibility.disconnect(),{once:true});
        return true;
      }
      window.__souloVideoOrientation = {preloadTarget,setPreloaded, extendPreload(id,end) {
        if(preloadMark?.id===id)preloadMark.extend(end);
      }, canContinuePreload(id) { return preloadMark?.id===id && preloadMark.allowed(); },setFallbackTarget(token,label,placementID) {
        if(!token || inlineControlsSeen) { fallback?.group?.remove();fallback=null;return false; }
        if(fallback?.token!==token) { fallback?.group?.remove();fallback={token,label:label||labels[0],anchored:null,group:null}; }
        if (fallback.placementID!==placementID) {
          fallback.preloaded=false;
          fallback.group?.querySelector('[data-video-fallback-play] svg')?.style.removeProperty('color');
        }
        fallback.placementID=placementID||'';
        schedule();return !!fallbackAnchor(token);
      },setFallbackPreloaded(placementID,on) {
        if (!fallback || fallback.placementID!==placementID) return;
        fallback.preloaded=on;
        const icon=fallback.group?.querySelector('[data-video-fallback-play] svg');
        if (on) icon?.style.setProperty('color','#30d158','important');
        else icon?.style.removeProperty('color');
      },playInPage(token, mini, fallback) {
        const video = [...videos].find(v => v.isConnected && v.getAttribute('data-soulo-media-id') === token);
        if (!video || youtubeFrame || (!fallback && !needsPagePlayer(video))) return false;
        playInPage(video,mini);
        return true;
      },landscape(token) {
        const video=[...videos].find(video=>video.getAttribute('data-soulo-media-id')===token);
        if(!video || active)return false;
        if(!isFullscreen(video)){enterFullscreen(video);return true;}
        const rotation=globalThis.crypto?.randomUUID?.() || Date.now().toString(36);
        active={video,token:rotation,mode:'native',began:true};
        send('prepare',rotation,{landscape:true,native:true,alreadyFullscreen:true});send('begin',rotation);
        return true;
      },refreshInlineAvailability() {
        lastToolbarVideos = '[]';
        scheduleToolbarVideos();
        controls.forEach(button => { button.__souloAvailabilityReported = false; });
        schedule();
      },setToolsEnabled(value) {
        if (toolsEnabled === (value === true)) return;
        toolsEnabled = value === true;
        observer.disconnect();roots.forEach(root=>observer.observe(root,observationOptions()));
        if (!toolsEnabled) {
          finishControlDrag();
          if(fallback?.group)setStyleIfChanged(fallback.group,'display','none');
          collapse(); controls.forEach(button=>{button.__souloSourceWatch?.();resize.unobserve(button);button.remove()});controls.clear();floatingVideos.clear();
          if(frame)cancelAnimationFrame(frame);frame=0;reportBottomControls(false);
        } else { scan();visibleVideos.forEach(createControl);schedule(); }
      },setDownloadControlsVisible(value) {
        const visible = value === true;
        if (downloadControlsVisible === visible) return;
        downloadControlsVisible = visible;
        controls.forEach(group => {
          const download = group.querySelector('[data-video-download]');
          if (download) showAction(download, group === expandedGroup);
        });
        if (expandedGroup) expandedGroup.style.setProperty('width',expandedWidth()+'px','important');
        schedule();
      },setPageScale(value,zoom = 1) {
        const scaleChanged=overlay.setPageScale(value),zoomChanged=overlay.setContentZoom(zoom);
        if(scaleChanged||zoomChanged)schedule();
      },setContentZoom(zoom) {
        if (overlay.setContentZoom(zoom)) schedule();
        reportViewportScale(true);
      },setLabels(value) {
        labels = value;
        controls.forEach(group => {
          const buttons = group.querySelectorAll(':scope > button');
          [...actionLabels,group === expandedGroup ? 5 : 3].forEach((index,i) => setControlLabel(buttons[i],labels[index]));
        });
      }, setEpisodesAvailable(value) {
        if (episodesAvailable === (value === true)) return;
        episodesAvailable = value === true;
        // Collapsed controls already hide every action. Keep background episode
        // detection from invalidating the hit-test region of a pending tap.
        if (!expandedGroup) return;
        showAction(expandedGroup.querySelector('[data-video-episodes]'),episodesAvailable);
        expandedGroup.style.setProperty('width',expandedWidth()+'px','important');
        schedule();
      },nativeFullscreenState(token) {
        for (const video of videos) if (video.getAttribute('data-soulo-media-id') === token && video.isConnected) {
          const full = document.fullscreenElement || video.getRootNode()?.fullscreenElement;
          return !!(video.webkitDisplayingFullscreen || video.webkitPresentationMode === 'fullscreen'
            || (full && (full === video || full.contains(video))));
        }
        return null;
      },resumeAfterPlayerFailure(token,playing) {
        for (const video of videos) if (video.getAttribute('data-soulo-media-id') === token && video.isConnected) {
          if (playing) Promise.resolve(video.play()).catch(()=>{});
          return;
        }
      },async exitForPlayer(token) {
        for (const video of videos) if (video.getAttribute('data-soulo-media-id') === token && video.isConnected) {
          const time = video.currentTime;
          const playing=video.paused?0:1;
          video.pause();
          if (nativeFullscreenVideos.has(video) || video.webkitDisplayingFullscreen || video.webkitPresentationMode==='fullscreen') {
            if(typeof video.webkitExitFullscreen==='function')video.webkitExitFullscreen();
            else video.webkitSetPresentationMode?.('inline');
          }
          else if(isFullscreen(video)) {
            if(document.exitFullscreen)await document.exitFullscreen();
            else document.webkitExitFullscreen?.();
          }
          return {time:Number.isFinite(time) ? time : 0,playing,rate:video.playbackRate,landscape:videoLandscape(video)};
        }
        return null;
      }, async setRate(token, rate) {
        for (const video of videos) if (video.getAttribute('data-soulo-media-id') === token && video.isConnected) {
          if (![0.5,1,1.5,2,4,8,16].includes(rate)) return false;
          try {
            video.defaultPlaybackRate = rate; video.playbackRate = rate;
            await new Promise(resolve => setTimeout(resolve, 250));
            return Math.abs(video.playbackRate - rate) < 0.01;
          } catch (_) { return false; }
        }
        return false;
      }};
      document.addEventListener('fullscreenchange', fullscreenChanged);
      window.addEventListener('pagehide', () => { closePageMini(); restoreFullscreenViewport(); finishControlDrag();reportBottomControls(false); collapse(); finish(); });
      window.addEventListener('pageshow', () => { updateFullscreenViewport(); schedule(); send('ready',''); });
      const collapseOutside = event => {
        if (expandedGroup && !event.composedPath().includes(expandedGroup)) collapse();
      };
      // iOS may omit pointer events on non-interactive text; touchstart also
      // dismisses the palette when the user taps or begins scrolling the page.
      for (const event of ['pointerdown', 'touchstart']) {
        window.addEventListener(event, collapseOutside, {capture:true, passive:true});
      }
      const scrollLayout = () => { if (visibleVideos.size || floatingVideos.size || fallback) schedule(); };
      window.addEventListener('scroll', scrollLayout, {capture:true,passive:true});
      const viewportChanged = () => { finishControlDrag();schedule(); reportViewportScale(); };
      window.addEventListener('resize', viewportChanged, {passive:true});
      // Report only an actual scale change. Height-only changes and ordinary
      // scrolling keep their local layout without messages to native frames.
      window.visualViewport?.addEventListener('resize', viewportChanged, {passive:true});
      window.visualViewport?.addEventListener('scroll', scrollLayout, {passive:true});
      document.addEventListener('loadedmetadata', schedule, true);
      document.addEventListener('play', schedule, true);
      scan();
      updateFullscreenViewport();
      send('ready','');
    })();
    """#
}

struct WebMediaPlaybackState: Equatable {
    var count = 0
    var rate = 1.0
}

@MainActor enum WebMediaPlaybackBridge {
    /// A small scan for visible browser controls; no article extraction or network requests.
    static func inspect(_ webView: WKWebView) async -> WebMediaPlaybackState {
        let script = #"""
        const items = [], seen = new Set();
        const visit = doc => {
            if (!doc || seen.has(doc) || seen.size >= 12) return;
            seen.add(doc);
            doc.querySelectorAll('video,audio').forEach(m => {
                if (m.currentSrc || m.getAttribute('src') || m.srcObject || m.querySelector('source[src]')) items.push(m);
            });
            doc.querySelectorAll('iframe').forEach(f => { try { visit(f.contentDocument); } catch {} });
        };
        visit(document);
        const area = m => {
            const r = m.getBoundingClientRect(), w = m.ownerDocument.defaultView;
            return Math.max(0, Math.min(r.right,w.innerWidth)-Math.max(r.left,0)) *
                Math.max(0,Math.min(r.bottom,w.innerHeight)-Math.max(r.top,0));
        };
        items.sort((a,b) => Number(!b.paused && !b.ended) - Number(!a.paused && !a.ended) || area(b) - area(a));
        const active = items[0];
        return {count: items.length, rate: active ? active.playbackRate : 1};
        """#
        guard let result = try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient) as? [String: Any] else { return .init() }
        return .init(count: result["count"] as? Int ?? 0, rate: result["rate"] as? Double ?? 1)
    }

    static func setRate(_ rate: Double, on webView: WKWebView) async throws -> [Double] {
        guard MediaSession.validRate(Float(rate)) else { throw ReadingToolError.invalid }
        // The page world may wrap playbackRate. Use WebKit's isolated DOM bindings and
        // verify the native value after the player's initial ratechange handlers run.
        let result = try await webView.callAsyncJavaScript(rateControllerScript,
            arguments: ["requestedRate": rate], in: nil, contentWorld: .defaultClient)
        guard let rates = result as? [Double], let actual = rates.first,
              abs(actual - rate) < 0.001 else { throw ReadingToolError.unsupported }
        return rates
    }

    private static let rateControllerScript = #"""
    const key = '__souloMediaRateController_v1';
    const collect = () => {
        const documents = [], items = [], seen = new Set();
        const visit = doc => {
            if (!doc || seen.has(doc) || seen.size >= 12) return;
            seen.add(doc); documents.push(doc);
            doc.querySelectorAll('video,audio').forEach(m => items.push(m));
            doc.querySelectorAll('iframe').forEach(f => { try { visit(f.contentDocument); } catch {} });
        };
        visit(document);
        return {documents, items};
    };
    const readRate = m => {
        try {
            const proto = m.ownerDocument.defaultView.HTMLMediaElement.prototype;
            return Object.getOwnPropertyDescriptor(proto, 'playbackRate').get.call(m);
        } catch { return m.playbackRate; }
    };
    const writeRate = (m, value) => {
        try {
            const proto = m.ownerDocument.defaultView.HTMLMediaElement.prototype;
            for (const name of ['defaultPlaybackRate', 'playbackRate']) {
                const property = Object.getOwnPropertyDescriptor(proto, name);
                if (Math.abs(property.get.call(m) - value) > .001) property.set.call(m, value);
            }
        } catch {}
    };
    const ordered = items => {
        const visibleArea = m => {
            const r = m.getBoundingClientRect(), w = m.ownerDocument.defaultView;
            return Math.max(0, Math.min(r.right, w.innerWidth) - Math.max(r.left, 0)) *
                Math.max(0, Math.min(r.bottom, w.innerHeight) - Math.max(r.top, 0));
        };
        return [...items].sort((a,b) =>
            Number(!b.paused && !b.ended) - Number(!a.paused && !a.ended) || visibleArea(b) - visibleArea(a));
    };
    let controller = globalThis[key];
    if (!controller && collect().items.length === 0) return [];
    if (requestedRate === 1) {
        if (controller) controller.dispose();
        const items = ordered(collect().items);
        items.forEach(m => writeRate(m, 1));
        await new Promise(resolve => setTimeout(resolve, 160));
        return items.filter(m => m.isConnected).map(readRate);
    }
    if (!controller) {
        const records = new Map(), documents = new Map();
        let refreshTimer = null, disposed = false;
        controller = {
            desired: requestedRate,
            refresh,
            reset() {
                records.forEach((record, media) => { arm(record); writeRate(media, controller.desired); });
            },
            dispose() {
                disposed = true;
                clearTimeout(refreshTimer);
                records.forEach(record => record.remove()); records.clear();
                documents.forEach(record => record.remove()); documents.clear();
                window.removeEventListener('pagehide', controller.dispose);
                if (globalThis[key] === controller) delete globalThis[key];
            }
        };
        function arm(record) { record.retries = 0; record.until = performance.now() + 2000; }
        function schedule() {
            if (!disposed && refreshTimer === null) refreshTimer = setTimeout(() => {
                refreshTimer = null; refresh();
            }, 60);
        }
        function refresh() {
            if (disposed) return;
            const current = collect(), present = new Set(current.items);
            records.forEach((record, media) => {
                if (!present.has(media)) { record.remove(); records.delete(media); }
            });
            documents.forEach((record, doc) => {
                if (!current.documents.includes(doc)) { record.remove(); documents.delete(doc); }
            });
            current.documents.forEach(doc => {
                if (documents.has(doc)) return;
                const relevant = node => node.nodeType === 1 &&
                    (node.matches('video,audio,source,iframe') || node.querySelector('video,audio,source,iframe'));
                const observer = new MutationObserver(changes => {
                    if (changes.some(change => change.type === 'attributes'
                        ? change.target.matches('video,audio,source,iframe')
                        : [...change.addedNodes, ...change.removedNodes].some(relevant))) schedule();
                });
                observer.observe(doc, {subtree: true, childList: true, attributes: true, attributeFilter: ['src']});
                doc.addEventListener('load', schedule, true);
                documents.set(doc, {remove() { observer.disconnect(); doc.removeEventListener('load', schedule, true); }});
            });
            current.items.forEach(media => {
                const source = media.currentSrc || media.getAttribute('src') || media.querySelector('source[src]')?.src || '';
                let record = records.get(media);
                if (record) {
                    if (record.source !== source) {
                        record.source = source; arm(record); writeRate(media, controller.desired);
                    }
                    return;
                }
                record = {source, retries: 0, until: 0};
                const restart = () => {
                    if (performance.now() > record.until) arm(record);
                    if (record.retries < 4 && Math.abs(readRate(media) - controller.desired) > .001) {
                        record.retries++; writeRate(media, controller.desired);
                    }
                };
                const changed = () => {
                    if (disposed || Math.abs(readRate(media) - controller.desired) < .001) return;
                    // Repair startup resets only. Never create an endless ratechange fight,
                    // and allow the site's own speed controls once startup has settled.
                    if (performance.now() <= record.until && record.retries < 4) {
                        record.retries++; writeRate(media, controller.desired);
                    }
                };
                media.addEventListener('loadedmetadata', restart);
                media.addEventListener('play', restart);
                media.addEventListener('ratechange', changed);
                record.remove = () => {
                    media.removeEventListener('loadedmetadata', restart);
                    media.removeEventListener('play', restart);
                    media.removeEventListener('ratechange', changed);
                };
                records.set(media, record); restart();
            });
        }
        globalThis[key] = controller;
        window.addEventListener('pagehide', controller.dispose, {once: true});
    }
    controller.desired = requestedRate;
    controller.refresh();
    controller.reset();
    await new Promise(resolve => setTimeout(resolve, 160));
    return ordered(collect().items).map(readRate);
    """#
}

struct WebMediaPlaybackHandoff {
    let target: URL
    let time: Double
    let duration: Double
    let volume: Double
    let muted: Bool
    let playing: Bool

    init?(target: URL, values: [String: Any]) {
        guard let time = values["time"] as? Double, time.isFinite, (0...43_200).contains(time),
              let duration = values["duration"] as? Double, duration.isFinite, duration >= 0,
              let volume = values["volume"] as? Double, volume.isFinite, (0...1).contains(volume),
              let muted = values["muted"] as? Bool, let playing = values["playing"] as? Bool else { return nil }
        self.target = target; self.time = time; self.duration = duration
        self.volume = volume; self.muted = muted; self.playing = playing
    }

    func matches(_ document: URL) -> Bool {
        guard target.scheme == document.scheme, target.host == document.host,
              target.port == document.port, target.path == document.path else { return false }
        let expected = URLComponents(url: target, resolvingAgainstBaseURL: false)
        let actual = URLComponents(url: document, resolvingAgainstBaseURL: false)
        if let id = expected?.queryItems?.first(where: { $0.name == "nid" })?.value {
            return actual?.queryItems?.first(where: { $0.name == "nid" })?.value == id
        }
        return expected?.query == actual?.query
    }

    var scriptValues: [String: Any] {
        ["time": time, "duration": duration, "volume": volume, "muted": muted, "playing": playing]
    }
}

/// Lives with a tab, not its SwiftUI wrapper. Keeps bounded, in-memory checkpoints
/// for frames (including cross-origin players); private tabs never write these to disk.
@MainActor final class WebMediaSession: NSObject, WKScriptMessageHandler {
    static let handler = "souloMediaSession"
    static let world = WebKitNativeContentWorld.media(name: "SouloMediaSession")
    // Only browser tabs register here. Dedicated web players that render the
    // fullscreen video must keep playing, including their own embedded frames.
    private static let attachedTabs = NSHashTable<WebMediaSession>.weakObjects()
    private static var fullscreenOwners = Set<ObjectIdentifier>()

    static func setFullscreenPlayback(_ active: Bool, owner: AnyObject) {
        let wasEmpty = fullscreenOwners.isEmpty
        let id = ObjectIdentifier(owner)
        if active { fullscreenOwners.insert(id) } else { fullscreenOwners.remove(id) }
        guard wasEmpty != fullscreenOwners.isEmpty else { return }
        for tab in attachedTabs.allObjects { tab.updatePlaybackSuspension() }
    }

    weak var webView: WKWebView? {
        didSet {
            guard oldValue !== webView else { return }
            if let oldValue {
                WebVideoPreloader.discard(on: oldValue)
            }
            if webView != nil { Self.attachedTabs.add(self) } else { Self.attachedTabs.remove(self) }
            fullscreenFrame = nil
            navigationPending = false
            navigationWasCancelled = false
            suspensionApplied = false
            automaticMiniOwner?.automaticMiniSource = nil
            automaticMiniOwner = nil
            updatePlaybackSuspension()
        }
    }
    private(set) var isActive = true
    private var navigationPending = false
    private(set) var navigationWasCancelled = false
    private var suspensionApplied = false
    private var frames: [String: WKFrameInfo] = [:]
    private var liveMediaFrames = Set<String>()
    private var playingFrames = Set<String>()
    private var fullscreenFrame: String?
    private var hasEditedForm = false
    var protectsPageFromClosure: Bool { hasEditedForm || !playingFrames.isEmpty || hasLiveExtensionMedia }
    private weak var installedController: WKUserContentController?
    private var pendingRestoration: [String: [[String: Any]]] = [:]
    private var mainDocumentKey: String?
    private var generation = 0
    private(set) var checkpoints: [String: [[String: Any]]] = [:]
    private var playbackHandoff: WebMediaPlaybackHandoff?
    var recordsWebVideoHistory = false
    var historyEpisodes: WebEpisodeList?
    private struct HistorySource: Equatable {
        let page: URL
        let raw: String
        let episodeID: String?
    }
    private var historyProgress: [String: (source: HistorySource, progress: WebVideoHistoryProgress, fullscreen: Bool)] = [:]
    private var historyProbe: (source: HistorySource, time: ContinuousClock.Instant)?

    /// Replacement players own MediaSource buffers inside an extension frame.
    /// A checkpoint cannot recreate that publisher-owned runtime after eviction.
    var hasLiveExtensionMedia: Bool {
        webView != nil && liveMediaFrames.contains { key in
            frames[key]?.securityOrigin.protocol.lowercased() == "webkit-extension"
        }
    }

    func install(on controller: WKUserContentController) {
        controller.removeScriptMessageHandler(forName: Self.handler, contentWorld: Self.world)
        controller.add(self, contentWorld: Self.world, name: Self.handler)
        // Restore once per newly created runtime. Embedding checkpoints in a
        // user script would replay stale positions on every later navigation.
        if installedController !== controller {
            pendingRestoration = checkpoints
            installedController = controller
        }
        controller.addUserScript(WKUserScript(source: Self.source,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
    }

    func reset() {
        generation += 1
        hasEditedForm = false
        fullscreenFrame = nil
        playingFrames.removeAll()
        checkpoints.removeAll(); pendingRestoration.removeAll(); frames.removeAll(); liveMediaFrames.removeAll()
        mainDocumentKey = nil
        playbackHandoff = nil
        historyProgress.removeAll(); historyProbe = nil
    }

    func preparePlaybackHandoff(_ handoff: WebMediaPlaybackHandoff) {
        playbackHandoff = handoff
    }
    func detach() {
        generation += 1
        playingFrames.removeAll()
        frames.removeAll(); liveMediaFrames.removeAll(); webView = nil; mainDocumentKey = nil
        historyProgress.removeAll(); historyProbe = nil
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if !active {
            WebVideoPreloader.discard(on: webView)
        } else if VideoPlaybackPreferences.preloadsVideo(), let webView {
            for frame in [nil] + frames.values.map(Optional.init) {
                webView.evaluateCompatibleJavaScript("window.__souloVideoOrientation?.refreshInlineAvailability?.();",
                    in: frame, in: WebVideoOrientationRuntime.world, completionHandler: nil)
            }
        }
        updatePlaybackSuspension()
    }

    // Only the original document is paused for an automatic mini player.
    // Manual playback and other tabs keep their usual media policy.
    private weak var automaticMiniOwner: WebMediaPlaybackContext?

    func beginAutomaticMiniPlayback(_ owner: WebMediaPlaybackContext) {
        guard let webView, owner.sourceWebView === webView else { return }
        automaticMiniOwner = owner
        updatePlaybackSuspension()
    }

    func endAutomaticMiniPlayback() {
        guard let owner = automaticMiniOwner else { return }
        automaticMiniOwner = nil
        owner.automaticMiniSource = nil
        updatePlaybackSuspension()
    }

    /// User navigation leaves media and page-cache lifecycle to WebKit.
    func allowUserNavigation() { navigationWasCancelled = false }

    func beginNavigation(to destination: URL, navigationType: WKNavigationType = .other, startsNewRequest: Bool = false) {
        if startsNewRequest { navigationWasCancelled = false }
        guard !navigationWasCancelled else { return }
        finishNavigation()
    }

    func finishNavigation(restoreInterruptedMedia: Bool = false) {
        navigationPending = false
        updatePlaybackSuspension()
        if restoreInterruptedMedia {
            webView?.callAsyncJavaScript("window.__souloMediaResume?.();", arguments: [:],
                in: nil, in: Self.world, completionHandler: nil)
        }
    }

    func cancelNavigation() {
        navigationWasCancelled = true
        finishNavigation(restoreInterruptedMedia: true)
    }

    private func updatePlaybackSuspension() {
        let fullscreen = !Self.fullscreenOwners.isEmpty
        let playerOwnsPlayback = fullscreen || automaticMiniOwner != nil
        let suspended = !isActive || navigationPending || playerOwnsPlayback
        guard let webView, suspensionApplied != suspended else { return }
        // Pause before suspending so WebKit won't resume the original players
        // on dismissal. Suspension also covers cross-origin and future frames.
        if playerOwnsPlayback { webView.pauseAllMediaPlayback(completionHandler: {}) }
        suspensionApplied = suspended
        BrowserStartupTrace.mark("media_suspension", detail: "suspended=\(suspended) active=\(isActive) navigation=\(navigationPending)")
        // Older WebKit builds can invoke the optional block unconditionally.
        webView.setAllMediaPlaybackSuspended(suspended, completionHandler: {})
    }

    static func replacesDocument(from source: URL?, to destination: URL, navigationType: WKNavigationType) -> Bool {
        guard ["http", "https", "file", "about", "blob", "data", "webkit-extension"].contains(destination.scheme?.lowercased() ?? "") else { return false }
        guard let source,
              var previous = URLComponents(url: source, resolvingAgainstBaseURL: true),
              var next = URLComponents(url: destination, resolvingAgainstBaseURL: true) else { return true }
        let oldFragment = previous.fragment, newFragment = next.fragment
        previous.fragment = nil; next.fragment = nil
        let explicitReload = [.reload, .formSubmitted, .formResubmitted].contains(navigationType)
        if !explicitReload, previous.url == next.url,
           newFragment != nil || (navigationType == .backForward && oldFragment != newFragment) { return false }
        return true
    }

    func capture() async {
        guard let webView, !Task.isCancelled else { return }
        let capturedGeneration = generation
        // A suspended WebContent process may never reply. Share one deadline
        // across frames and keep the last reported position if it expires.
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        for key in liveMediaFrames {
            guard let frame = frames[key] else { continue }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard !Task.isCancelled, remaining > .zero else { return }
            let items: [[String: Any]]? = await withCheckedContinuation { continuation in
                let reply = WebKitReply<[[String: Any]]>(timeout: remaining) {
                    continuation.resume(returning: $0)
                }
                webView.callAsyncJavaScript("return window.__souloMediaCheckpoint?.();",
                    arguments: [:], in: frame, in: Self.world) { result in
                    reply.finish((try? result.get()) as? [[String: Any]])
                }
            }
            guard !Task.isCancelled, generation == capturedGeneration, self.webView === webView else { return }
            if let items { save(items, for: key) }
        }
    }

    private func save(_ items: [[String: Any]], for key: String) {
        guard items.count <= 32, key.count < 8192, checkpoints.count < 24 || checkpoints[key] != nil else { return }
        var items = items
        if !isActive, let old = checkpoints[key] {
            for i in items.indices {
                if let previous = old.first(where: { ($0["index"] as? Int) == (items[i]["index"] as? Int) && ($0["src"] as? String) == (items[i]["src"] as? String) }) {
                    items[i]["playing"] = previous["playing"]
                }
            }
        }
        if !items.isEmpty { checkpoints[key] = items }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === webView, message.world.name == Self.world.name,
              let body = message.body as? [String: Any] else { return }
        if body["edited"] as? Bool == true { hasEditedForm = true; return }
        guard let key = body["url"] as? String,
              let items = body["items"] as? [[String: Any]] else { return }
        if body["retired"] as? Bool == true {
            if fullscreenFrame == key { fullscreenFrame = nil }
            updateVideoHistory(items, in: message.frameInfo, frameKey: key)
            historyProgress = historyProgress.filter { !$0.key.hasPrefix(key + "|") }
            playingFrames.remove(key)
            liveMediaFrames.remove(key); frames.removeValue(forKey: key)
            save(items, for: key)
            return
        }
        if message.frameInfo.isMainFrame {
            if let mainDocumentKey, mainDocumentKey != key {
                generation += 1
                fullscreenFrame = nil
                hasEditedForm = false
                playingFrames.removeAll()
                frames.removeAll(); liveMediaFrames.removeAll(); checkpoints.removeAll(); pendingRestoration.removeAll()
                historyProgress.removeAll(); historyProbe = nil
            }
            mainDocumentKey = key
        }
        if frames.count < 24 || frames[key] != nil { frames[key] = message.frameInfo }
        if frames[key] != nil, items.contains(where: { $0["playing"] as? Bool == true }) {
            playingFrames.insert(key)
        } else { playingFrames.remove(key) }
        updatePageFullscreen(key: key, items: items)
        if frames[key] != nil, items.contains(where: { !($0["src"] as? String ?? "").isEmpty }) {
            liveMediaFrames.insert(key)
        } else { liveMediaFrames.remove(key) }
        if body["ready"] as? Bool == true, let webView = message.webView {
            let saved = pendingRestoration.removeValue(forKey: key) ?? []
            webView.callAsyncJavaScript("window.__souloMediaRestore?.(items);", arguments: ["items": saved],
                in: message.frameInfo, in: Self.world, completionHandler: nil)
            if message.frameInfo.isMainFrame, let handoff = playbackHandoff,
               let suffix = key.range(of: "#soulo-frame=", options: .backwards),
               let document = URL(string: String(key[..<suffix.lowerBound])), handoff.matches(document) {
                playbackHandoff = nil
                webView.callAsyncJavaScript("window.__souloMediaRestorePlayback?.(intent);",
                    arguments: ["intent": handoff.scriptValues], in: message.frameInfo,
                    in: Self.world, completionHandler: nil)
            }
        }
        save(items, for: key)
        updateVideoHistory(items, in: message.frameInfo, frameKey: key)
    }

    private func updateVideoHistory(_ items: [[String: Any]], in frame: WKFrameInfo, frameKey: String) {
        guard recordsWebVideoHistory, isActive, let webView, webView.configuration.websiteDataStore.isPersistent,
              !UserDefaults.standard.bool(forKey: "is_incognito"), let page = WebVideoHistoryEntry.webURL(webView.url),
              let frameURL = WebVideoHistoryEntry.webURL(frame.requestURL), frameKey.utf8.count < 8192,
              items.count <= 32 else { return }
        let episode = historyEpisodes.flatMap { list in
            WebEpisodeList.matches(list.pageURL, page)
                ? list.currentSource?.episodes.first { $0.matchesCurrentPage(page) } : nil
        }
        let allowsInlineHistory = WebVideoHistoryPresentation.inline.recordsProgress
        for item in items {
            guard item["historyVideo"] as? Bool == true, let raw = item["src"] as? String, raw.utf8.count <= 16_384,
                  let slot = item["index"] as? Int, (0..<32).contains(slot),
                  let elapsed = item["time"] as? Double, let duration = item["duration"] as? Double,
                  elapsed.isFinite, duration.isFinite, elapsed >= 0.4, duration > 0 else { continue }
            let key = frameKey + "|" + String(slot)
            let source = HistorySource(page: page, raw: raw, episodeID: episode?.id)
            let playing = item["playing"] as? Bool == true
            let fullscreen = item["fullscreen"] as? Bool == true
            let presentation: WebVideoHistoryPresentation = fullscreen ? .fullscreen : .inline
            if var tracked = historyProgress[key], tracked.source == source {
                let leftFullscreen = tracked.fullscreen && !fullscreen
                tracked.fullscreen = fullscreen
                historyProgress[key] = tracked
                guard fullscreen || leftFullscreen || allowsInlineHistory || WebVideoHistory.shared.canRefreshFromOriginal(page) else { continue }
                tracked.progress.update(elapsed: elapsed, duration: duration, playing: playing,
                                        presentation: leftFullscreen ? .fullscreen : presentation,
                                        force: !playing || leftFullscreen)
                continue
            }
            guard playing, fullscreen || allowsInlineHistory || WebVideoHistory.shared.canRefreshFromOriginal(page),
                  historyProgress.count < 64 || historyProgress[key] != nil else { continue }
            let title = episode?.title ?? webView.title ?? ""
            if let url = WebVideoHistoryEntry.webURL(URL(string: raw)) {
                let resource = WebMediaResource(kind: .video, url: url, title: title, posterURL: nil,
                    delivery: WebResourceInspectionService.delivery(for: url), sourcePageURL: frameURL)
                let progress = WebVideoHistoryProgress(resource: resource, page: page, episode: episode, webView: webView)
                historyProgress[key] = (source, progress, fullscreen)
                progress.update(elapsed: elapsed, duration: duration, playing: true, presentation: presentation)
            } else if raw.hasPrefix("blob:"), let token = item["token"] as? String, !token.isEmpty,
                      historyProbe.map({ $0.time.duration(to: .now) >= .seconds(10) }) ?? true {
                historyProbe = (source, .now)
                let checkpoint = generation
                Task { @MainActor [weak self, weak webView] in
                    guard let self, let webView,
                          let resource = await WebResourceInspectionService.currentVideoResource(webView: webView, frame: frame, token: token),
                          self.generation == checkpoint, self.webView === webView, self.isActive,
                          webView.url == page, self.historyProbe?.source == source else { return }
                    let progress = WebVideoHistoryProgress(resource: resource, page: page, episode: episode, webView: webView)
                    self.historyProgress[key] = (source, progress, fullscreen)
                    progress.update(elapsed: elapsed, duration: duration, playing: true, presentation: presentation)
                }
            }
        }
    }

    // In WebKit's own fullscreen mode the page is the decoder. Suspend only
    // other elements, including a player that starts later in a sibling frame.
    private func updatePageFullscreen(key: String, items: [[String: Any]]) {
        guard let webView, frames[key] != nil else { return }
        let previous = fullscreenFrame
        if items.contains(where: { $0["fullscreen"] as? Bool == true }) {
            fullscreenFrame = key
        } else if fullscreenFrame == key {
            fullscreenFrame = nil
        }
        guard fullscreenFrame != nil, !suspensionApplied else { return }
        let entered = previous != fullscreenFrame
        guard entered || items.contains(where: { $0["playing"] as? Bool == true && $0["fullscreen"] as? Bool != true }) else { return }
        for frameKey in entered ? playingFrames : [key] {
            guard let frame = frames[frameKey] else { continue }
            webView.callAsyncJavaScript("window.__souloPauseInlineMedia?.();", arguments: [:],
                in: frame, in: Self.world, completionHandler: nil)
        }
    }

    static let source = #"""
    (() => {
        if (window.__souloMediaCheckpoint) return;
        // One bit per document, including subframes. Never read or send field values.
        function edited(event) {
            if (!event.isTrusted) return;
            window.removeEventListener('input', edited, true);
            window.removeEventListener('change', edited, true);
            try { window.webkit.messageHandlers.souloMediaSession.postMessage({edited:true}); } catch (_) {}
        }
        window.addEventListener('input', edited, true);
        window.addEventListener('change', edited, true);
        const restored = new WeakSet(), registered = new WeakSet(), tracked = new Set();
        const playedVideo = new WeakSet(), nativeFullscreen = new WeakSet();
        const fullscreenProgress = new WeakMap();
        let lastActivation = 0;
        const frameKey = (() => {
            const path = []; let frame = window;
            try {
                for (let depth = 0; frame !== frame.parent && depth < 12; depth++) {
                    const parent = frame.parent;
                    for (let i = 0; i < Math.min(parent.length, 128); i++) if (parent[i] === frame) { path.unshift(i); break; }
                    frame = parent;
                }
            } catch (_) {}
            return location.href + '#soulo-frame=' + path.join('.');
        })();
        let saved = [], restorationResolved = false;
        let playbackIntent = null, playbackStart = null;
        let lastSent = 0;
        function isFullscreen(media) {
            if (media.tagName !== 'VIDEO' || media.webkitPresentationMode === 'picture-in-picture') return false;
            if (nativeFullscreen.has(media) || media.webkitDisplayingFullscreen || media.webkitPresentationMode === 'fullscreen') return true;
            const fullscreenElement = document.fullscreenElement || document.webkitFullscreenElement || media.getRootNode()?.fullscreenElement;
            for (let node = media; fullscreenElement && node; node = node.parentElement || node.getRootNode()?.host) {
                if (node === fullscreenElement) return true;
            }
            return false;
        }
        function snapshot(reporting = false) {
            return [...tracked].filter(m => m.isConnected).slice(0,32).map((m,index) => {
                const fullscreen = isFullscreen(m);
                const src = m.currentSrc || m.src || '';
                const time = Number.isFinite(m.currentTime) ? m.currentTime : 0;
                const duration = Number.isFinite(m.duration) ? m.duration : 0;
                const playing = !m.paused && !m.ended;
                const historyVideo = (playedVideo.has(m) || fullscreen) && !m.mediaKeys;
                if (reporting) {
                    if (!fullscreen) fullscreenProgress.delete(m);
                    else if (historyVideo && playing && time >= 0.4 && duration > 0) fullscreenProgress.set(m, src);
                }
                return {
                    index, src, time, rate:m.playbackRate, playing, historyVideo, fullscreen, duration,
                    token:m.getAttribute('data-soulo-media-id') || ''
                };
            });
        }
        window.__souloMediaCheckpoint = snapshot;
        function send(ready = false, retired = false) {
            lastSent = Date.now();
            try { window.webkit.messageHandlers.souloMediaSession.postMessage({url:frameKey,items:snapshot(true),ready:ready === true,retired:retired === true}); } catch (_) {}
        }
        window.__souloMediaRestore = items => {
            if (restorationResolved) return;
            saved = items; restorationResolved = true;
            tracked.forEach(restore); send();
        };
        window.__souloMediaRestorePlayback = intent => {
            playbackIntent = intent;
            tracked.forEach(schedulePlaybackIntent);
        };
        function schedulePlaybackIntent(media) {
            if (playbackIntent) setTimeout(() => applyPlaybackIntent(media), 0);
        }
        function applyPlaybackIntent(media) {
            if (!playbackIntent || media.tagName !== 'VIDEO' || !media.isConnected || media.readyState < 1) return;
            const customSound = location.hostname === 'm.baidu.com' && location.pathname === '/video/page' && !media.controls;
            const soundControl = customSound ? document.querySelector('[class*="voiceControlContainer"]') : null;
            // Baidu keeps a separate muted flag in its custom player. Changing
            // only HTMLMediaElement.muted leaves its icon and next click stale.
            // Wait for the control, then use its own action to update both.
            if (customSound && !soundControl) return;
            const videos = [...tracked].filter(m => m.tagName === 'VIDEO' && m.isConnected);
            const area = m => {const r=m.getBoundingClientRect();return Math.max(0,Math.min(innerWidth,r.right)-Math.max(0,r.left))*Math.max(0,Math.min(innerHeight,r.bottom)-Math.max(0,r.top));};
            videos.sort((a,b) => area(b)-area(a));
            if (videos[0] !== media) return;
            const intent = playbackIntent; playbackIntent = null;
            if (soundControl) {
                const off = soundControl.querySelector('[class*="voiceOffSvg"]');
                const iconMuted = !!off && getComputedStyle(off).display !== 'none';
                if (iconMuted !== intent.muted) soundControl.click();
            }
            media.muted = intent.muted; media.volume = intent.volume;
            if (intent.time > 0 && Number.isFinite(media.duration) && media.duration > 0
                && (!intent.duration || Math.abs(media.duration-intent.duration) < Math.max(3,intent.duration*0.03))) {
                try { media.currentTime = Math.min(intent.time,Math.max(0,media.duration-0.1)); } catch (_) {}
            }
            if (intent.playing) {
                // iOS can queue a pause while an autoplaying player becomes
                // audible or seeks during startup. Retry once after that pause;
                // a subsequent user gesture always cancels the handoff.
                const start = {media,expires:Date.now()+5000}; playbackStart = start;
                setTimeout(() => {if(playbackStart===start)playbackStart=null;},5000);
                play.call(media)?.catch(() => {});
            }
            send();
        }
        function resumePlaybackStart(media) {
            const start = playbackStart;
            if (!start || start.media !== media || Date.now()>start.expires || !media.paused) return;
            playbackStart = null;
            play.call(media)?.catch(() => {});
        }
        for (const event of ['pointerdown','keydown']) window.addEventListener(event,e => {
            if (e.isTrusted) {playbackIntent = null;playbackStart = null; lastActivation = Date.now();}
        },true);
        function restore(m) {
            if (!restorationResolved || restored.has(m) || m.readyState < 1) return;
            const index = [...tracked].filter(x => x.isConnected).indexOf(m), src = m.currentSrc || m.src || '';
            const old = saved.find(s => s.index === index && (s.src === src || (s.src.startsWith('blob:') && src.startsWith('blob:'))));
            if (!old) { restored.add(m); return; }
            // A changed playlist/video must not inherit an unrelated seek position.
            if (old.duration > 0 && Number.isFinite(m.duration) && Math.abs(old.duration - m.duration) > 3) { restored.add(m); return; }
            if (old.time > 0 && Number.isFinite(m.duration)) {
                try { m.currentTime = Math.min(old.time, Math.max(0,m.duration - 0.1)); } catch (_) { return; }
            }
            if (old.rate >= 0.25 && old.rate <= 16) m.playbackRate = old.rate;
            restored.add(m);
            if (old.playing) m.play()?.catch(() => {});
        }
        function add(m) {
            if (tracked.has(m)) return;
            tracked.add(m);
            if (!registered.has(m)) {
                registered.add(m);
                for (const event of ['loadedmetadata','canplay']) m.addEventListener(event, () => {restore(m);schedulePlaybackIntent(m);resumePlaybackStart(m);});
                m.addEventListener('play', send);
                m.addEventListener('pause', () => {if(playbackStart?.media===m)setTimeout(()=>resumePlaybackStart(m),0);});
                for (const event of ['pause','seeked','ratechange','ended']) m.addEventListener(event, send);
                if (m.tagName === 'VIDEO') {
                    for (const name of ['webkitbeginfullscreen','webkitendfullscreen','webkitpresentationmodechanged']) {
                        m.addEventListener(name, event => {
                            if (!event.isTrusted) return;
                            if (name === 'webkitbeginfullscreen' || (name === 'webkitpresentationmodechanged' && m.webkitPresentationMode === 'fullscreen'))
                                nativeFullscreen.add(m);
                            else nativeFullscreen.delete(m);
                            if (isFullscreen(m) && m.currentTime >= 0.4 && !m.paused) playedVideo.add(m);
                            send();
                        });
                    }
                }
                m.addEventListener('timeupdate', () => {
                    const now = Date.now();
                    if (m.tagName === 'VIDEO' && !m.paused && !m.ended && !m.seeking
                        && m.currentTime >= 0.4 && m.videoWidth > 0 && m.readyState >= 2) {
                        const fullscreen = isFullscreen(m);
                        // Entering fullscreen can precede the first valid timestamp, even if the video played inline before a seek.
                        const needsFullscreenProgress = fullscreen && !m.mediaKeys && Number.isFinite(m.duration) && m.duration > 0
                            && fullscreenProgress.get(m) !== (m.currentSrc || m.src || '');
                        if (needsFullscreenProgress || (!playedVideo.has(m)
                            && (fullscreen || now - lastActivation < 8000 || (!m.muted && !m.loop) || m.controls && !m.autoplay))) {
                            playedVideo.add(m); send(); return;
                        }
                    }
                    if (now - lastSent >= 5000) send();
                });
            }
            restore(m);
            schedulePlaybackIntent(m);
        }
        function scan(root) {
            if (root.matches?.('video,audio')) add(root);
            root.querySelectorAll?.('video,audio').forEach(add);
        }
        const pause = HTMLMediaElement.prototype.pause;
        const play = HTMLMediaElement.prototype.play;
        window.__souloPauseInlineMedia = () => {
            for (const media of tracked) {
                if (media.isConnected && !media.paused && !isFullscreen(media)) {
                    try { pause.call(media); } catch (_) {}
                }
            }
        };
        function prune() {
            const count = tracked.size;
            for (const media of tracked) if (!media.isConnected) {
                try { pause.call(media); } catch (_) {}
                tracked.delete(media);
            }
            if (tracked.size !== count) send();
        }
        const observer = new MutationObserver(records => {
            // A parent record already covers its newly inserted descendants.
            // Discover each live subtree once instead of rescanning it for
            // every result, thumbnail and control inserted in the same batch.
            const pending = new Set();
            for (const record of records) for (const node of record.addedNodes) {
                if (node instanceof Element && node.isConnected) pending.add(node);
            }
            for (const node of pending) {
                let covered = false;
                for (let parent = node.parentElement; parent; parent = parent.parentElement) {
                    if (pending.has(parent)) { covered = true; break; }
                }
                if (!covered) scan(node);
            }
            // Removal-only mutations must also release detached media buffers.
            prune();
            if(playbackIntent)tracked.forEach(schedulePlaybackIntent);
        });
        observer.observe(document, {childList:true,subtree:true});
        scan(document); send(true);
        window.__souloMediaResume = send;
        // WebKit owns BFCache restoration and media teardown. Do not clear
        // src/srcObject or call load() while a native navigation is in flight.
        window.addEventListener('pagehide', () => send(false, true));
        window.addEventListener('pageshow', send);
        for (const event of ['fullscreenchange','webkitfullscreenchange'])
            document.addEventListener(event, () => send());
    })();
    """#
}
