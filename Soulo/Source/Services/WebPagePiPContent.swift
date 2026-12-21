import WebKit

/// A selection can cover several independent media elements, even in
/// different frames. Only a single, playing live surface can suggest Full video.
@MainActor
struct WebPagePiPContent {
    let frame: WKFrameInfo?
    let token: String
    let hasCanvas: Bool
    let area: [Double]
    let isLive: Bool
    let fullLiveSelection: Bool
    let fullPageLive: Bool
    let gameRotation: Int
    let videoCount: Int
    let canPresentVideo: Bool
    private static let world = WebKitNativeContentWorld.media(name: "SouloPagePiP")

    static func contents(in web: WKWebView, rect: CGRect, frames: [WKFrameInfo]) async -> [Self] {
        guard web.bounds.width > 0, rect.width >= 24, rect.height >= 24 else { return [] }
        let width = web.bounds.width
        // A native inset can leave space above the document. DOM client
        // rectangles start at the page, while the picker starts at the web view.
        // Only account for the still-visible inset, never the scroll distance.
        let scroll = web.scrollView
        let gap = max(0, min(scroll.adjustedContentInset.top, -scroll.contentOffset.y))
        let box = [rect.minX / width, (rect.minY - gap) / width, rect.width / width, rect.height / width]
        var pending: [(WKFrameInfo?, [Double])] = [(nil, box.map { Double($0) })]
        var matches: [Self] = []
        while !pending.isEmpty, !Task.isCancelled {
            let (frame, area) = pending.removeFirst()
            let token = UUID().uuidString
            guard let result = try? await web.callAsyncJavaScript(locate,
                arguments: ["area": area, "token": token], in: frame, contentWorld: world) as? [String: Any]
            else { continue }
            let canvas = result["canvas"] as? Bool == true
            let videos = result["videos"] as? Int ?? 0
            if canvas || videos > 0 || result["motion"] as? Bool == true {
                matches.append(Self(frame: frame, token: token,
                    hasCanvas: canvas, area: area, isLive: result["live"] as? Bool == true,
                    fullLiveSelection: result["fullLive"] as? Bool == true,
                    fullPageLive: result["pageLive"] as? Bool == true,
                    gameRotation: result["rotation"] as? Int ?? 0,
                    videoCount: videos, canPresentVideo: result["native"] as? Bool == true))
            }
            // Only consider unambiguous children that intersect the crop.
            guard frame == nil, !frames.isEmpty, let children = result["children"] as? [[String: Any]] else { continue }
            for entry in children.prefix(8) {
                guard let url = entry["src"] as? String,
                      let child = frames.last(where: { $0.webView === web && $0.requestURL?.absoluteString == url }),
                      let childArea = entry["area"] as? [Double], childArea.count == 4 else { continue }
                pending.append((child, childArea))
            }
        }
        return matches
    }

    private static let locate = #"""
    const vv = window.visualViewport, unit = vv?.width || innerWidth;
    const x = area[0]*unit + (vv?.offsetLeft || 0), y = area[1]*unit + (vv?.offsetTop || 0);
    const w = area[2]*unit, h = area[3]*unit;
    if (!(w>0 && h>0)) return null;
    const roots = new Set([document]), children=[], videos=[];
    for (const [dx,dy] of [[.5,.5],[.2,.2],[.8,.2],[.2,.8],[.8,.8]]) {
        for (const node of document.elementsFromPoint(x+w*dx,y+h*dy)) {
            if (node.shadowRoot) roots.add(node.shadowRoot);
        }
    }
    const overlaps = b => Math.min(x+w,b.right)-Math.max(x,b.left)>=8 &&
        Math.min(y+h,b.bottom)-Math.max(y,b.top)>=8;
    // A landscape game may rotate its entire stage inside a portrait page.
    // Correct only a dominant quarter-turned game surface, never infer a
    // rotation just from a portrait crop, the device or a video aspect ratio.
    function gameRotation(el,b) {
        if (w>=h || b.width>=b.height || el.clientWidth<=el.clientHeight) return 0;
        const cover=(Math.min(x+w,b.right)-Math.max(x,b.left))*(Math.min(y+h,b.bottom)-Math.max(y,b.top));
        if (cover<w*h*0.7) return 0;
        let degrees=0;
        for (let n=el;n;n=n.parentElement || n.getRootNode().host) {
            const s=getComputedStyle(n);
            if (s.transform!=='none') {
                const m=new DOMMatrixReadOnly(s.transform);
                if (!m.is2D && (m.m13 || m.m23 || m.m31 || m.m32)) return 0;
                degrees+=Math.atan2(m.b,m.a)*180/Math.PI;
            }
            if (s.rotate?.endsWith('deg')) degrees+=parseFloat(s.rotate);
        }
        const radians=degrees*Math.PI/180;
        return Math.abs(Math.cos(radians))<0.01 ? Math.sign(Math.sin(radians)) : 0;
    }
    let canvas=false, live=false, rotation=0;
    for (const root of roots) {
        for (const el of root.querySelectorAll('video,canvas,iframe')) {
            const b=el.getBoundingClientRect();
            if (!overlaps(b)) continue;
            const style=getComputedStyle(el);
            if (style.visibility!=='visible' || Number(style.opacity)===0 ||
                (el.checkVisibility && !el.checkVisibility({opacityProperty:true, visibilityProperty:true}))) continue;
            if (el.tagName==='IFRAME') {
                const left=Math.max(x,b.left), top=Math.max(y,b.top);
                const width=Math.min(x+w,b.right)-left, height=Math.min(y+h,b.bottom)-top;
                if (el.src && Array.from(root.querySelectorAll('iframe')).filter(f=>f.src===el.src).length===1)
                    children.push({src:el.src,area:[(left-b.left)/b.width,(top-b.top)/b.width,width/b.width,height/b.width]});
            } else if (el.tagName==='CANVAS') {
                canvas=true;
                rotation ||= gameRotation(el,b);
            }
            else if (!el.disablePictureInPicture && !el.mediaKeys && !el.ended && !el.error) {
                const stream=el.srcObject?.getVideoTracks?.().some(t=>t.readyState==='live');
                if (stream || (el.videoWidth && el.readyState>=2)) videos.push(el);
                if (stream) {
                    live=true;
                    rotation ||= gameRotation(el,b);
                }
            }
        }
    }
    const one=videos.length===1 ? videos[0] : null;
    const native=!!(one && ((document.pictureInPictureEnabled && one.requestPictureInPicture) ||
        one.webkitSupportsPresentationMode?.('picture-in-picture')));
    // Use the rendered box, including the rotation of a parent game stage.
    // A stream next to a score panel or a small crop of a game stays in area mode.
    let fullLive=false, pageLive=false;
    if (native && live && !canvas && !one.paused && one.readyState>=2 && one.videoWidth) {
        const b=one.getBoundingClientRect();
        const overlap=(Math.min(x+w,b.right)-Math.max(x,b.left))*(Math.min(y+h,b.bottom)-Math.max(y,b.top));
        const left=vv?.offsetLeft||0, top=vv?.offsetTop||0, height=vv?.height||innerHeight;
        const visible=(Math.min(left+unit,b.right)-Math.max(left,b.left))*
            (Math.min(top+height,b.bottom)-Math.max(top,b.top));
        pageLive=visible>=unit*height*.8 && overlap>=w*h*.9;
        fullLive=overlap>=w*h*.9 && overlap>=visible*.9;
    }
    if (videos.length) globalThis.__souloPiPCandidate={token,ref:one && new WeakRef(one),
        videos:videos.map(video=>new WeakRef(video)),area};
    const motion=!canvas && !videos.length && document.getAnimations().some(a=>{
        const target=a.effect?.target;
        return a.playState==='running' && target?.getBoundingClientRect && overlaps(target.getBoundingClientRect());
    });
    return {canvas,videos:videos.length,native,children,live,motion,rotation,fullLive,pageLive};
    """#

    func requestVideo(in web: WKWebView) async -> Bool {
        let request = #"""
        const candidate=globalThis.__souloPiPCandidate;
        const video=candidate?.ref?.deref();
        if (!video?.isConnected || candidate.token!==token || video.disablePictureInPicture ||
            video.readyState<2 || video.ended || document.pictureInPictureElement) return false;
        const state={token,video,failed:false,startedPaused:video.paused,presented:false,active:()=>document.pictureInPictureElement===video ||
            video.webkitPresentationMode==='picture-in-picture'};
        globalThis.__souloPiPVideo=state;
        const failed=()=>{state.failed=true;};
        const exit=()=>{
            if (document.pictureInPictureElement===video) document.exitPictureInPicture().catch(()=>{});
            else if (video.webkitPresentationMode==='picture-in-picture') video.webkitSetPresentationMode('inline');
        };
        state.exit=exit;
        try {
            if (video.paused) video.play().catch(failed);
            if (document.pictureInPictureEnabled && video.requestPictureInPicture) {
                video.requestPictureInPicture().then(()=>{
                    if (globalThis.__souloPiPVideo!==state && globalThis.__souloPiPVideo?.video!==video) exit();
                },failed);
            } else video.webkitSetPresentationMode('picture-in-picture');
            return true;
        } catch { return false; }
        """#
        return (try? await web.callAsyncJavaScript(request, arguments: ["token": token],
            in: frame, contentWorld: Self.world) as? Bool) == true
    }

    func videoState(in web: WKWebView) async -> String? {
        let status = """
        const s=globalThis.__souloPiPVideo;
        if (s?.token!==token || !s.video.isConnected) return null;
        if (s.active()) { s.presented=true; return 'active'; }
        return s.failed ? 'failed' : 'inline';
        """
        return try? await web.callAsyncJavaScript(status, arguments: ["token": token],
            in: frame, contentWorld: Self.world) as? String
    }

    func endVideo(in web: WKWebView) {
        let stop = """
        const s=globalThis.__souloPiPVideo;
        if (s?.token===token) {
            delete globalThis.__souloPiPVideo;
            if (s.active()) s.exit();
            if (!s.presented && s.startedPaused) s.video.pause();
        }
        """
        web.callAsyncJavaScript(stop, arguments: ["token": token], in: frame, in: Self.world, completionHandler: nil)
    }
}

extension WebPagePiPContent {
    // WebKit stops delivering animation frames to hidden documents. Track only
    // requests made during this selection session. Keep the browser's real IDs
    // and let native scheduling resume on return or when the session ends.
    func followAnimations(in web: WKWebView) async -> Bool {
        let script = #"""
        if (window.__souloPiPMotion) return false;
        const request=window.requestAnimationFrame, cancel=window.cancelAnimationFrame;
        const pending=new Map();
        let motion=new WeakMap();
        function resetTimeline() { motion=new WeakMap(); }
        // WebKit can freeze the document timeline independently of animation
        // frame callbacks. Advance only stalled movement in the selected area.
        function advanceMotion(now) {
            const vv=window.visualViewport, unit=vv?.width || innerWidth;
            const x=area[0]*unit+(vv?.offsetLeft||0), y=area[1]*unit+(vv?.offsetTop||0);
            const right=x+area[2]*unit, bottom=y+area[3]*unit;
            const overlaps=b=>b.right>x && b.left<right && b.bottom>y && b.top<bottom;
            for (const a of document.getAnimations()) {
                const t=a.currentTime, el=a.effect?.target;
                if (!el?.getBoundingClientRect || a.timeline!==document.timeline || a.playState!=='running' ||
                    !Number.isFinite(t) || !a.playbackRate) { motion.delete(a); continue; }
                let previous=motion.get(a);
                if (previous===false) continue;
                if (!previous) {
                    if (!a.effect.getKeyframes?.().some(k=>['transform','translate','left','right','top','bottom','offsetDistance'].some(p=>p in k))) {
                        motion.set(a,false);
                        continue;
                    }
                    if (!overlaps(el.getBoundingClientRect())) continue;
                    motion.set(a,{time:t,now});
                    continue;
                }
                if (Math.abs(t-previous.time)<1 && now>previous.now) {
                    try { a.currentTime=t+(now-previous.now)*a.playbackRate; } catch {}
                }
                previous.time=a.currentTime;
                previous.now=now;
            }
        }
        let active=true, last=performance.now();
        function schedule(callback) {
            if (!active || typeof callback!=='function') return request.call(window,callback);
            const id=request.call(window, time=>{
                pending.delete(id);
                last=performance.now();
                callback.call(window,time);
            });
            pending.set(id,callback);
            return id;
        }
        function unschedule(id) {
            pending.delete(Number(id));
            cancel.call(window,id);
        }
        function stop() {
            active=false;
            if (window.requestAnimationFrame===schedule) window.requestAnimationFrame=request;
            if (window.cancelAnimationFrame===unschedule) window.cancelAnimationFrame=cancel;
            pending.clear();
            window.removeEventListener('pagehide',stop);
            document.removeEventListener('visibilitychange',resetTimeline);
            if (window.__souloPiPMotion?.token===token) delete window.__souloPiPMotion;
        }
        function tick() {
            const now=performance.now();
            if (!active || !document.hidden) return;
            try { advanceMotion(now); } catch {}
            if (now-last<100) return;
            last=now;
            // Only run callbacks already awaiting a frame. New requests belong
            // to the next frame. A callback may cancel another one in this batch.
            for (const [id,callback] of Array.from(pending)) {
                if (!pending.delete(id)) continue;
                cancel.call(window,id);
                try { callback.call(window,now); } catch (error) { window.reportError?.(error); }
            }
        }
        window.__souloPiPMotion={token,tick,stop};
        window.addEventListener('pagehide',stop);
        document.addEventListener('visibilitychange',resetTimeline);
        window.requestAnimationFrame=schedule;
        window.cancelAnimationFrame=unschedule;
        return true;
        """#
        return (try? await web.callAsyncJavaScript(script, arguments: ["token": token, "area": area],
            in: frame, contentWorld: .page) as? Bool) == true
    }

    func updateAnimations(in web: WKWebView, stop: Bool = false) {
        let action = stop ? "stop" : "tick"
        web.callAsyncJavaScript("const s=window.__souloPiPMotion; if(s?.token===token) s[action]();",
            arguments: ["token": token, "action": action], in: frame, in: .page, completionHandler: nil)
    }
}

extension WebPagePiPContent {
    enum VideoAction: String { case attach, leaving, foreground, background, pause, resume, stop }

    /// Keep the original inline players in the page so WebKit draws their
    /// frames along with captions, overlapping DOM, canvases and the crop.
    /// No stream is opened a second time and no media URL leaves the frame.
    func controlVideos(_ action: VideoAction, in web: WKWebView) {
        guard videoCount > 0 else { return }
        let script = action == .attach ? Self.attachVideos : """
        const session=globalThis.__souloPiPRegion;
        if (session?.token===token) session.control(action);
        """
        web.callAsyncJavaScript(script, arguments: ["token": token, "action": action.rawValue],
            in: frame, in: Self.world, completionHandler: nil)
    }

    private static let attachVideos = #"""
    const match=globalThis.__souloPiPCandidate;
    if (match?.token!==token) return;
    globalThis.__souloPiPRegion?.control('stop');
    const listeners=new AbortController(), options={signal:listeners.signal};
    const tracked=[];
    let leaving=false, hiddenAt;
    function clearRecovery(r) {
        clearTimeout(r.timer);
        clearTimeout(r.loopTimer);
        if (r.frame!=null) r.v.cancelVideoFrameCallback?.(r.frame);
        r.repaint?.cancel();
        r.repaint=null;
        r.frame=r.timer=null;
    }
    function intersects(v) {
        const [left,top,width,height]=match.area;
        const vv=visualViewport, unit=vv?.width || innerWidth;
        const x=left*unit+(vv?.offsetLeft||0), y=top*unit+(vv?.offsetTop||0);
        const b=v.getBoundingClientRect();
        return Math.min(b.right,x+width*unit)-Math.max(b.left,x)>=8 &&
            Math.min(b.bottom,y+height*unit)-Math.max(b.top,y)>=8 &&
            getComputedStyle(v).visibility==='visible' &&
            (!v.checkVisibility || v.checkVisibility({opacityProperty:true,visibilityProperty:true}));
    }
    for (const ref of match.videos) {
        const v=ref.deref();
        if (!v?.isConnected) continue;
        const record={v,playing:!v.paused,src:v.currentSrc,object:v.srcObject,
            attempts:0,resumed:false,held:false};
        tracked.push(record);
        const remember=()=>{
            clearRecovery(record);
            if (leaving || document.hidden || record.held) return;
            record.playing=!v.paused && !v.ended;
            record.src=v.currentSrc;
            record.object=v.srcObject;
        };
        for (const event of ['play','pause','ended','emptied']) v.addEventListener(event,remember,options);
        if (v.loop && !v.srcObject) {
            // WebKit can leave a background loop at time zero with the last
            // frame still displayed. Arm only after observing the end of a
            // playing file, and retry at most once per observed wrap.
            let nearEnd=-Infinity;
            v.addEventListener('timeupdate',()=>{
                if (!v.paused && !v.seeking && v.duration>1 && v.currentTime>v.duration-1)
                    nearEnd=performance.now();
            },options);
            v.addEventListener('seeking',()=>{
                clearRecovery(record);
                if (!document.hidden || v.currentTime!==0 || performance.now()-nearEnd>2000) return;
                nearEnd=-Infinity;
                record.loopTimer=setTimeout(()=>{
                    if (!document.hidden || record.held || !record.playing || !v.loop || v.srcObject ||
                        v.paused || v.playbackRate<=0 || v.currentTime!==0 || !eligible(record)) return;
                    if (v.seeking) v.currentTime=0;
                    else { v.pause(); v.play().catch(()=>{}); }
                },1500);
            },options);
        } else v.addEventListener('seeking',()=>clearRecovery(record),options);
    }
    function eligible(r) {
        const v=r.v;
        return v.isConnected && v.currentSrc===r.src && v.srcObject===r.object && !v.ended &&
            !v.error && !v.disablePictureInPicture && !v.mediaKeys && intersects(v);
    }
    // The visible page and PiP can regain their surfaces at different times.
    // Only recover a player that was active through the transition. A real
    // decoded frame, a user action or a source change cancels the watchdog.
    function recover(r) {
        const v=r.v;
        clearRecovery(r);
        if (!r.playing || r.held || !eligible(r)) return;
        if (v.paused) {
            if (r.resumed) v.play().catch(()=>{});
            return;
        }
        if (v.seeking || v.readyState<2) return;
        // A decoded frame can arrive before WebKit has reattached the inline
        // surface. Request a brief repaint without replacing its inline
        // styles, changing the transform or resetting the media source.
        if (v.animate && getComputedStyle(v).opacity==='1' && !v.getAnimations().length) {
            try {
                r.repaint=v.animate([{opacity:0.999},{opacity:1}],{duration:70});
                r.repaint.onfinish=()=>{r.repaint=null;};
            } catch {}
        }
        if (!v.requestVideoFrameCallback || v.srcObject) return;
        const before=v.currentTime;
        r.frame=v.requestVideoFrameCallback(()=>{
            clearTimeout(r.timer);
            r.frame=r.timer=null;
        });
        r.timer=setTimeout(()=>{
            clearRecovery(r);
            if (document.hidden || leaving || r.held || v.paused || v.seeking ||
                v.readyState<2 || v.currentTime-before<0.25 || !eligible(r)) return;
            v.pause();
            v.play().catch(()=>{});
        },1200);
    }
    function foreground() {
        if (leaving || document.hidden || hiddenAt===undefined) return;
        hiddenAt=undefined;
        for (const r of tracked) {
            recover(r);
            r.attempts=0; r.resumed=false;
            if (!r.held) r.playing=!r.v.paused && !r.v.ended;
        }
    }
    function control(action) {
        // WebKit sends pause before visibilitychange. Preserve what was
        // playing when the scene resigned active, including muted players.
        if (action==='leaving') {
            for (const r of tracked) clearRecovery(r);
            leaving=true;
        }
        if (action==='foreground') {
            leaving=false;
            foreground();
            return;
        }
        const now=performance.now();
        if (action==='background' && document.hidden) { leaving=true; hiddenAt ??= now; }
        for (const r of tracked) {
            const v=r.v;
            if (action==='stop') {
                clearRecovery(r);
                if (r.resumed && document.hidden && !v.paused && v.currentSrc===r.src && v.srcObject===r.object) v.pause();
            } else if (action==='pause') {
                if ((r.playing || !v.paused) && eligible(r)) {
                    clearRecovery(r);
                    r.held=true;
                    if (!v.paused) v.pause();
                }
            } else if (action==='resume') {
                if (r.held && eligible(r)) v.play().catch(()=>{});
                r.held=false;
            } else if (action==='background' && document.hidden && !r.held && v.paused &&
                r.playing && !r.resumed && now-hiddenAt < 3000 && r.attempts < 3 && eligible(r)) {
                r.attempts++;
                r.resumed=true;
                v.play().catch(()=>{ r.resumed=false; });
            }
        }
        if (action==='stop') {
            listeners.abort();
            delete globalThis.__souloPiPRegion;
        }
    }
    document.addEventListener('visibilitychange',()=>{
        if (document.hidden) {
            hiddenAt ??= performance.now();
            for (const r of tracked) clearRecovery(r);
        } else foreground();
    },options);
    window.addEventListener('pagehide',()=>control('stop'),options);
    globalThis.__souloPiPRegion={token,control};
    """#
}
