import UIKit
import WebKit

struct WebHistoryPreview {
    let url: URL
    let image: UIImage?
}

/// Keep WebKit's history semantics and reuse bounded, in-memory page previews
/// while a traversal restores its destination document.
@MainActor final class WebHistoryTransition {
    // Track intent without ever recognizing a gesture or delaying page touches.
    // WebKit continues to own the interactive animation, including cancellations.
    private final class BackTouch: UIGestureRecognizer {
        weak var history: WebHistoryTransition?
        private var start = CGPoint.zero
        private var direction: CGFloat = 1
        private var furthestDistance: CGFloat = 0
        private var startInset: CGFloat = 0

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            history?.swipeOrigin = nil
            history?.cancelPositionRestore()
            guard let web = view as? WKWebView, web.canGoBack, web.allowsBackForwardNavigationGestures,
                  event.allTouches?.count == 1, let touch = touches.first, touch.type == .direct,
                  !UIAccessibility.isVoiceOverRunning else { state = .failed; return }
            direction = web.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
            let x = touch.location(in: web).x
            startInset = direction > 0 ? x : web.bounds.width - x
            guard startInset <= 24 else { state = .failed; return }
            start = touch.location(in: web.window)
            furthestDistance = 0
            history?.noteEdgeTouch(in: web)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let touch = touches.first, let web = view else { return }
            furthestDistance = max(furthestDistance, direction * (touch.location(in: web.window).x - start.x))
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            defer { state = .failed }
            guard let web = view as? WKWebView, let touch = touches.first else { return }
            let end = touch.location(in: web.window)
            let distance = direction * (end.x - start.x)
            guard distance > web.bounds.width * 0.6, distance > abs(end.y - start.y) * 2 else { return }
            // Respect a reversal at the end, even after crossing the distance threshold.
            guard furthestDistance - distance < 12 else { return }
            // A page that was still loading may have no interactive preview.
            // Only infer intent from a near-complete edge swipe on an unzoomed page.
            let scroll = web.scrollView
            let fullSwipe = WebHistoryTransition.reachedBackEdgeTarget(startInset: startInset, distance: distance,
                                                                      width: web.bounds.width)
                && scroll.contentSize.width <= scroll.bounds.width + 1 && !scroll.isZooming
            history?.finishLongSwipe(in: web, fullSwipe: fullSwipe)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            history?.swipeOrigin = nil
            state = .failed
        }
    }

    // Judge the release position from the leading edge, including the initial
    // finger inset. UIKit can round either endpoint to a whole point.
    static func reachedBackEdgeTarget(startInset: CGFloat, distance: CGFloat, width: CGFloat) -> Bool {
        width > 0 && startInset <= 12 && startInset + distance >= width * 0.8 - 1
    }

    private weak var observer: BackTouch?
    weak var automaticLaunchPage: WKBackForwardListItem?
    private weak var swipeOrigin: WKBackForwardListItem?
    private var swipeExpiry = ContinuousClock.now

    func observeNativeBack(on webView: WKWebView?) {
        if let observer { observer.view?.removeGestureRecognizer(observer) }
        guard let webView else { return }
        let touch = BackTouch(target: nil, action: nil)
        touch.history = self
        touch.delaysTouchesBegan = false
        touch.delaysTouchesEnded = false
        touch.cancelsTouchesInView = false
        webView.addGestureRecognizer(touch)
        observer = touch
    }

    func noteEdgeTouch(in webView: WKWebView) {
        swipeOrigin = webView.backForwardList.currentItem
        swipeExpiry = .now.advanced(by: .seconds(2))
    }

    private func finishLongSwipe(in webView: WKWebView, fullSwipe: Bool) {
        let list = webView.backForwardList
        guard let origin = swipeOrigin, list.currentItem === origin, let previous = list.backItem else { return }
        // A native swipe can reveal the previous page and then snap back without
        // issuing a navigation. Keep the original threshold for duplicate entries.
        guard fullSwipe || previous.url == origin.url || isVideoCompletion(from: previous, to: origin) else { return }
        // Give WebKit priority. Its history delegate invalidates this request as
        // soon as traversal starts, even while the destination is still loading.
        let request = backwardRequestID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self, weak webView] in
            guard let self, let webView, webView.window != nil, !webView.isLoading,
                  webView.allowsBackForwardNavigationGestures, webView.fullscreenState == .notInFullscreen,
                  self.backwardRequestID == request, self.swipeOrigin === origin,
                  webView.backForwardList.currentItem === origin,
                  webView.backForwardList.backItem === previous else { return }
            self.goBack(in: webView)
        }
    }

    private func isVideoCompletion(from item: WKBackForwardListItem, to next: WKBackForwardListItem) -> Bool {
        guard automaticLaunchPage === item || automaticLaunchPage === next else { return false }
        return WebNavigationPolicyService.shared.completesVideoURL(next.url, from: item.url)
    }

    private func resumeBackIfNeeded(in webView: WKWebView) {
        guard backwardWebView == nil, let origin = swipeOrigin, swipeExpiry > .now else { return }
        let list = webView.backForwardList
        // A committed backward move puts the exact item we left ahead of the cursor.
        guard list.forwardItem === origin else { return }
        swipeOrigin = nil
        backwardWebView = webView
        backwardDepth = list.backList.count + 1
    }

    private struct PageSnapshot {
        weak var item: WKBackForwardListItem?
        let image: UIImage
    }
    private var snapshots: [PageSnapshot] = []
    var onTraversalExhausted: (() -> Void)?
    private weak var backwardWebView: WKWebView?
    private var backwardDepth = 0
    private var backwardFrameURL: URL?
    private var backwardRequestID = UUID()
    private let automaticRedirectEntries = NSHashTable<WKBackForwardListItem>.weakObjects()

    // A video detail view may change the document height or scroll the source
    // to zero before WebKit snapshots it. Associate offsets with actual history
    // entries so two visits to the same URL never share a reading position.
    private final class ReadingPosition {
        let y: CGFloat
        let width: CGFloat
        let zoom: CGFloat
        init(y: CGFloat, width: CGFloat, zoom: CGFloat) {
            self.y = y
            self.width = width
            self.zoom = zoom
        }
    }
    private let positions = NSMapTable<WKBackForwardListItem, ReadingPosition>.weakToStrongObjects()
    private var restoreURL: URL?
    private var positionTask: Task<Void, Never>?

    func cancelPositionRestore() {
        restoreURL = nil
        positionTask?.cancel()
        positionTask = nil
    }

    func rememberPosition(in web: WKWebView, userInteraction: Bool = false) {
        guard let item = web.backForwardList.currentItem, item.url == web.url else { return }
        let scroll = web.scrollView
        let y = scroll.contentOffset.y
        guard y.isFinite, !scroll.isZooming, scroll.bounds.width > 1 else { return }
        if y > 32 {
            positions.setObject(ReadingPosition(y: y, width: scroll.bounds.width, zoom: scroll.zoomScale), forKey: item)
        } else if userInteraction {
            // An explicit tap at the top supersedes an older reading position.
            // A zero reported during navigation can instead be a transient reset.
            positions.removeObject(forKey: item)
        }
    }

    func restorePositionIfNeeded(in web: WKWebView) {
        guard let destination = restoreURL, destination == web.url,
              let item = web.backForwardList.currentItem, item.url == destination else { return }
        restoreURL = nil
        guard let saved = positions.object(forKey: item) else { return }
        positionTask?.cancel()
        positionTask = Task { @MainActor [weak web, weak item] in
            // Let native restoration and pageshow win. A small number of checks
            // tolerates a late layout without polling the DOM or reloading.
            var zoomClampedY: CGFloat?
            for delay in [100, 180, 350, 650, 1100] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let web, let item, web.window != nil, web.url == destination,
                      web.backForwardList.currentItem === item else { return }
                let scroll = web.scrollView
                guard !scroll.isDragging, !scroll.isDecelerating, !scroll.isZooming,
                      abs(scroll.bounds.width - saved.width) < 2,
                      abs(scroll.zoomScale - saved.zoom) < 0.01 else { return }
                let y = scroll.contentOffset.y
                guard !scroll.isTracking, y >= -scroll.adjustedContentInset.top - 1 else { continue }
                let limit = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                if limit < saved.y - 1 {
                    // A viewport-height placeholder at 105% has 5% scroll range.
                    // WebKit can clamp its restored offset to that temporary end.
                    if web.pageZoom > 1, y > 2, abs(y - limit) <= 1,
                       scroll.contentSize.height <= scroll.bounds.height * web.pageZoom + 1 {
                        zoomClampedY = y
                    }
                    continue
                }
                guard y <= 2 || zoomClampedY.map({ abs(y - $0) <= 1 }) == true else { continue }
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: min(limit, saved.y)), animated: false)
                return
            }
        }
    }

    func recordAutomaticRedirect(in webView: WKWebView) {
        // Keep an initial entry when there is no earlier page to return to.
        guard webView.canGoBack, let entry = webView.backForwardList.currentItem else { return }
        automaticRedirectEntries.add(entry)
    }

    func recordInteraction(in webView: WKWebView) {
        cancelPositionRestore()
        rememberPosition(in: webView, userInteraction: true)
        if let entry = webView.backForwardList.currentItem { automaticRedirectEntries.remove(entry) }
    }

    private func pageTarget(in entries: [WKBackForwardListItem]) -> WKBackForwardListItem? {
        entries.first { !automaticRedirectEntries.contains($0) }
    }

    func cache(_ image: UIImage, for item: WKBackForwardListItem) {
        snapshots.removeAll { $0.item == nil || $0.item === item }
        snapshots.append(PageSnapshot(item: item, image: image))
        if snapshots.count > 6 { snapshots.removeFirst(snapshots.count - 6) }
    }

    private func preview(for item: WKBackForwardListItem?) -> WebHistoryPreview? {
        guard let item else { return nil }
        return WebHistoryPreview(url: item.url, image: snapshots.last { $0.item === item }?.image)
    }

    func backPreview(in webView: WKWebView) -> WebHistoryPreview? {
        preview(for: pageTarget(in: Array(webView.backForwardList.backList.reversed())))
    }

    func backItems(in webView: WKWebView) -> [WKBackForwardListItem] {
        webView.backForwardList.backList.reversed().filter { !automaticRedirectEntries.contains($0) }
    }

    func preview(to url: URL, in webView: WKWebView) -> WebHistoryPreview {
        let entries = webView.backForwardList.backList
            + (webView.backForwardList.currentItem.map { [$0] } ?? [])
            + webView.backForwardList.forwardList
        let matches = entries.filter { $0.url == url }
        // Same-URL SPA entries can represent different views. Do not substitute
        // another entry's pixels when the exact destination is ambiguous.
        if matches.count == 1, let result = preview(for: matches[0]) { return result }
        return WebHistoryPreview(url: url, image: nil)
    }

    /// Also handles WebKit's own Back/Forward gestures. Identify the exact
    /// recorded entry conservatively; equal-URL SPA states remain untouched.
    func targetSkippingAutomaticRedirects(to url: URL, from source: URL?, in webView: WKWebView) -> WKBackForwardListItem? {
        guard let current = webView.backForwardList.currentItem, let source else { return nil }
        let entries = webView.backForwardList.backList + [current] + webView.backForwardList.forwardList
        let sources = entries.indices.filter { entries[$0].url == source }
        let targets = entries.indices.filter { entries[$0].url == url }
        guard sources.count == 1, targets.count == 1, let origin = sources.first, let target = targets.first,
              automaticRedirectEntries.contains(entries[target]) else { return nil }
        if target < origin { return pageTarget(in: Array(entries[...target].reversed())) }
        if target > origin { return pageTarget(in: Array(entries[target...])) }
        return nil
    }

    func goForward(in webView: WKWebView) {
        cancel()
        if let target = pageTarget(in: webView.backForwardList.forwardList), target !== webView.backForwardList.forwardItem { webView.go(to: target) }
        else { webView.goForward() }
    }

    func goBack(in webView: WKWebView) {
        cancel()
        guard webView.canGoBack else { return }
        backwardWebView = webView
        backwardDepth = webView.backForwardList.backList.count
        let target = pageTarget(in: Array(webView.backForwardList.backList.reversed()))
        if let target, target !== webView.backForwardList.backItem { webView.go(to: target) }
        else { webView.goBack() }
    }

    func mainFrameDidPop(in webView: WKWebView) {
        let list = webView.backForwardList
        guard webView.canGoBack, let current = list.currentItem, let next = list.forwardItem,
              isVideoCompletion(from: current, to: next) else {
            cancelBackwardTraversal()
            return
        }
        resumeBackIfNeeded(in: webView)
        guard backwardWebView === webView else { return }
        self.automaticLaunchPage = nil
        continueBack(in: webView)
    }

    /// A browser Back action leaves the page, rather than stepping through a
    /// player's child-frame loads. Main-frame history (including SPA states)
    /// still stops traversal, even when its URL has not changed.
    func willNavigateHistory(in webView: WKWebView, isMainFrame: Bool, frameURL: URL?) {
        if isMainFrame {
            cancelBackwardTraversal()
            cancelPositionRestore()
            restoreURL = frameURL
            return
        }
        resumeBackIfNeeded(in: webView)
        guard backwardWebView === webView else { return }
        backwardFrameURL = frameURL
    }

    func frameDidShow(in webView: WKWebView, url: URL?, isHistoryTraversal: Bool) {
        // Child pushState traversals only send popstate.
        if isHistoryTraversal { resumeBackIfNeeded(in: webView) }
        guard backwardWebView === webView, let url else { return }
        if let backwardFrameURL {
            guard backwardFrameURL == url else { return }
        } else {
            guard isHistoryTraversal else { return }
        }
        continueBack(in: webView)
    }

    private func continueBack(in webView: WKWebView) {
        backwardFrameURL = nil
        let sourceDepth = backwardDepth
        backwardRequestID = UUID()
        let requestID = backwardRequestID
        DispatchQueue.main.async { [weak self, weak webView] in
            guard let self, let webView,
                  self.backwardWebView === webView, self.backwardRequestID == requestID else { return }
            // Wait for pageshow before traversing again. Advancing while a child
            // is restoring can leave the native cursor and SPA state out of sync.
            guard webView.canGoBack, webView.backForwardList.backList.count < sourceDepth else {
                self.cancelBackwardTraversal()
                self.onTraversalExhausted?()
                return
            }
            self.backwardDepth = webView.backForwardList.backList.count
            webView.goBack()
        }
    }

    func cancelBackwardTraversal(preservingEdgeTouch: Bool = false) {
        if !preservingEdgeTouch { swipeOrigin = nil }
        backwardWebView = nil
        backwardDepth = 0
        backwardFrameURL = nil
        backwardRequestID = UUID()
    }

    func cancel() {
        cancelPositionRestore()
        cancelBackwardTraversal()
    }

    func clearSnapshots() {
        snapshots.removeAll()
    }

    func reset() {
        cancel()
        automaticLaunchPage = nil
        positions.removeAllObjects()
        clearSnapshots()
    }
}
