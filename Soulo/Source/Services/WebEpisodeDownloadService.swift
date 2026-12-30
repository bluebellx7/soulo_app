import WebKit

/// Only the site's own links for the same title ID and episode number qualify.
/// 麦田影院 https://www.mtyy5.com/vodplay/189491-4-1.html lists other lines for episode 1.
enum MTYYEpisodeDownloadSource {
    static func alternatePages(for page: URL, listedLinks: [URL]) -> [URL] {
        guard let selected = playPath(page), let host = page.host?.lowercased() else { return [] }
        var seen = Set<Int>()
        return listedLinks.compactMap { link -> (url: URL, line: Int)? in
            guard link.host?.lowercased() == host, let candidate = playPath(link),
                  candidate.title == selected.title, candidate.episode == selected.episode,
                  candidate.line != selected.line, seen.insert(candidate.line).inserted else { return nil }
            return (link, candidate.line)
        }.sorted { $0.line < $1.line }.prefix(3).map(\.url)
    }

    @MainActor static func alternatePages(for page: URL, sourceView: WKWebView) async -> [URL] {
        guard playPath(page) != nil, let current = sourceView.url, WebEpisodeList.matches(current, page),
              let links = try? await sourceView.evaluateCompatibleJavaScript(
                #"Array.from(document.querySelectorAll('a[href*="/vodplay/"]'), link => link.href)"#,
                in: nil, contentWorld: .defaultClient) as? [String],
              let after = sourceView.url, WebEpisodeList.matches(after, page) else { return [] }
        return alternatePages(for: page, listedLinks: links.compactMap { URL(string: $0) })
    }

    private static func playPath(_ url: URL) -> (title: Int, line: Int, episode: Int)? {
        guard let host = url.host?.lowercased(), host == "www.mtyy5.com" || host == "mtyy5.com",
              url.scheme == "https", (url.port ?? 443) == 443, url.user == nil, url.password == nil,
              url.query == nil, url.path.hasPrefix("/vodplay/"), url.pathExtension == "html" else { return nil }
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let title = Int(parts[0]), let line = Int(parts[1]), let episode = Int(parts[2]),
              title > 0, line > 0, episode > 0,
              url.path == "/vodplay/\(title)-\(line)-\(episode).html" else { return nil }
        return (title, line, episode)
    }
}

struct WebEpisodeDownloadJob: Identifiable {
    enum Status { case waiting, resolving, downloading, finished, failed, cancelled }
    let id = UUID()
    let episode: WebEpisode
    var status: Status = .waiting
    var errorMessage = ""
    var isActive: Bool { [.waiting, .resolving, .downloading].contains(status) }
}

@MainActor final class WebEpisodeDownloadService: ObservableObject {
    static let shared = WebEpisodeDownloadService()
    @Published private(set) var jobs: [WebEpisodeDownloadJob] = []
    private struct Work {
        let id: UUID
        let episode: WebEpisode
        let pageTitle: String
        let sourceView: WKWebView
        weak var model: WebViewModel?
    }
    private var pending: [Work] = []
    private var workers = 0
    private let resolutionTimeout: TimeInterval

    init(resolutionTimeout: TimeInterval = 20) { self.resolutionTimeout = resolutionTimeout }

    @discardableResult
    func enqueue(_ episodes: [WebEpisode], pageTitle: String, viewModel: WebViewModel) -> Int {
        guard let webView = viewModel.webView else { return 0 }
        var activeURLs = Set(jobs.filter(\.isActive).map { $0.episode.url })
        // Retain active work and the most recent results when starting another batch.
        if jobs.count > 500 { jobs = Self.prunedHistory(jobs) }
        var addedJobs: [WebEpisodeDownloadJob] = []
        var addedWork: [Work] = []
        for episode in episodes where episode.action == nil && activeURLs.insert(episode.url).inserted {
            guard ["http", "https"].contains(episode.url.scheme?.lowercased() ?? "") else { continue }
            let job = WebEpisodeDownloadJob(episode: episode)
            addedJobs.append(job)
            addedWork.append(Work(id: job.id, episode: episode, pageTitle: pageTitle, sourceView: webView, model: viewModel))
        }
        // Publish a complete batch once rather than refreshing the picker for
        // every episode in a large selection.
        if addedJobs.isEmpty { return 0 }
        jobs.append(contentsOf: addedJobs)
        pending.append(contentsOf: addedWork)
        startNext()
        return addedJobs.count
    }

    static func prunedHistory(_ jobs: [WebEpisodeDownloadJob]) -> [WebEpisodeDownloadJob] {
        let recentIDs = Set(jobs.filter { !$0.isActive }.suffix(100).map(\.id))
        // Preserve chronological order so an older result cannot replace a
        // newer active retry when the picker builds its latest-status index.
        return jobs.filter { $0.isActive || recentIDs.contains($0.id) }
    }

    func cancelQueued(episodeURLs: Set<URL>) {
        let ids = Set(pending.filter { episodeURLs.contains($0.episode.url) }.map(\.id))
        guard !ids.isEmpty else { return }
        pending.removeAll { ids.contains($0.id) }
        var updated = jobs
        for index in updated.indices where ids.contains(updated[index].id) { updated[index].status = .cancelled }
        jobs = updated
    }

    private func startNext() {
        while workers < 2, !pending.isEmpty {
            let work = pending.removeFirst()
            workers += 1
            Task {
                await run(work)
                workers -= 1
                startNext()
            }
        }
    }

    private func update(_ id: UUID, status: WebEpisodeDownloadJob.Status, error: String = "") {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].status = status
        jobs[index].errorMessage = error
    }

    private func run(_ work: Work) async {
        update(work.id, status: .resolving)
        let tracked = work.model?.beginMediaDownload(url: work.episode.url, name: work.episode.title) == true
        let resolver = WebEpisodeMediaResolver(episode: work.episode, sourceView: work.sourceView)
        defer {
            resolver.invalidate()
            if tracked { work.model?.finishMediaDownload(url: work.episode.url) }
        }
        do {
            let resource = try await resolver.resolve(timeout: resolutionTimeout)
            update(work.id, status: .downloading)
            let resolvedTitle = await WebVideoTitle.resolve(in: resolver.webView, page: work.episode.url, episode: work.episode.title)
                ?? resolver.webView.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let pageTitle = resolvedTitle.isEmpty ? work.pageTitle : resolvedTitle
            let title = pageTitle.isEmpty ? work.episode.title : WebVideoTitle.display(title: pageTitle, episode: work.episode.title)
            let filename = WebDownloadFilename.media(resource, requested: nil, pageTitle: title)
            _ = try await WebResourceDownloadService.shared.download(resource, preferredFilename: filename,
                pageURL: resource.sourcePageURL ?? work.episode.url, webView: resolver.webView)
            update(work.id, status: .finished)
        } catch {
            let native = error as NSError
            let cancelled = error is CancellationError || (native.domain == NSURLErrorDomain && native.code == NSURLErrorCancelled)
            update(work.id, status: cancelled ? .cancelled : .failed, error: cancelled ? "" : error.localizedDescription)
        }
    }
}

enum WebEpisodeDownloadError: LocalizedError, Equatable {
    case unavailable, ambiguous
    var errorDescription: String? {
        ToolText.text(self == .ambiguous ? "episodes_download_ambiguous" : "episodes_download_unavailable")
    }
}

/// Link-based episodes resolve in a cookie-sharing context. Button catalogs
/// activate only the explicitly selected bound action in the source page.
@MainActor final class WebEpisodeMediaResolver: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let webView: WKWebView
    private let episode: WebEpisode
    private let historyEntry: WebVideoHistoryEntry?
    private weak var actionSourceView: WKWebView?
    private var frames: [WKFrameInfo] = []
    private var committed = false
    private var navigationError: Error?
    private var isYouTubeRetry = false

    init(episode: WebEpisode, sourceView: WKWebView, historyEntry: WebVideoHistoryEntry? = nil) {
        self.episode = episode
        self.historyEntry = historyEntry
        actionSourceView = sourceView
        let config = WKWebViewConfiguration()
        config.websiteDataStore = sourceView.configuration.websiteDataStore
        config.defaultWebpagePreferences.preferredContentMode = sourceView.configuration.defaultWebpagePreferences.preferredContentMode
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 720), configuration: config)
        super.init()
        webView.customUserAgent = sourceView.customUserAgent
        webView.navigationDelegate = self
        let controller = config.userContentController
        controller.add(self, name: "souloEpisodeFrame")
        controller.addUserScript(WKUserScript(source: WebViewScripts.mediaResourceTracking,
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        controller.addUserScript(WKUserScript(source: """
        // A private resolver may need MSE initialization before a URL exists.
        // Permit muted startup here only; never alter the user's source page.
        const originalPlay = HTMLMediaElement.prototype.play;
        HTMLMediaElement.prototype.play = function(...args) {
            this.muted = true; this.playsInline = true;
            return originalPlay.apply(this, args);
        };
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        controller.addUserScript(WKUserScript(source: "window.webkit.messageHandlers.souloEpisodeFrame.postMessage({});",
            injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    }

    private func prepareDocument() async throws {
        BrowserStartupTrace.mark("episode_document_prepare")
        if AdBlockSettingsService.filteringEnabled() {
            let allowlist = AdBlockSettingsService.shared.allowlistedHosts
            let rules: [WKContentRuleList]?
            if let cached = WebViewRepresentable.cachedContentRules(for: allowlist) { rules = cached }
            else { rules = await AdBlockService.compileRuleLists(allowlistedHosts: allowlist) }
            try Task.checkCancellation()
            for rule in rules ?? [] {
                webView.configuration.userContentController.add(rule)
            }
        }
        // List retries can outlive the source tab. Keep their document behind
        // the browser, outside the hierarchy managed by UIHostingController.
        let parent: UIView? = actionSourceView?.superview ?? actionSourceView?.window
            ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        if let parent, webView.superview == nil {
            webView.frame = parent.bounds; webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            if parent is UIWindow { webView.alpha = 0.02 }
            webView.isUserInteractionEnabled = false
            webView.accessibilityElementsHidden = true
            parent.insertSubview(webView, at: 0)
        }
    }

    /// Retry a known watch page, never an unrelated preview from the DOM.
    /// The streaming service verifies the player response's video ID and
    /// needs this view attached until both transfer paths have finished.
    func resolveYouTubeRetry(
        timeout: TimeInterval = 20,
        load: @MainActor (WKWebView, URLRequest) -> Void = { view, request in view.load(request) }
    ) async throws -> WebMediaResource {
        guard WebResourceMediaService.youtubeCanonicalURL(for: episode.url) == episode.url,
              let watchPage = YouTubePlaybackDownload.watchPage(for: episode.url) else {
            throw StreamingMediaDownloadError.unavailable
        }
        try Task.checkCancellation()
        try await prepareDocument()
        isYouTubeRetry = true
        webView.configuration.userContentController.addScriptMessageHandler(
            StreamingMediaDownloadService.shared, contentWorld: .page, name: StreamingMediaDownloadService.messageHandlerName)
        load(webView, URLRequest(url: watchPage, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout))
        let deadline = ContinuousClock.now + .seconds(timeout)
        while !committed {
            if let navigationError { throw navigationError }
            guard .now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard let page = webView.url, matchesRetryPage(page) else {
            throw StreamingMediaDownloadError.unavailable
        }
        return WebMediaResource(kind: .video, url: episode.url, title: episode.title, posterURL: nil,
                                delivery: .youtubeSABR, sourcePageURL: page)
    }

    private func matchesRetryPage(_ url: URL) -> Bool {
        url.scheme == "https" && (url.port ?? 443) == 443 && url.user == nil && url.password == nil
            && WebResourceMediaService.youtubeCanonicalURL(for: url) == episode.url
    }

    func resolve(timeout: TimeInterval = 20) async throws -> WebMediaResource {
        try Task.checkCancellation()
        // Catalogs can link directly to a stream. Loading an M3U8 as an HTML
        // page may trigger a download instead of publishing a DOM video.
        if let resource = episode.directMediaResource {
            guard historyEntry == nil else { throw WebEpisodeDownloadError.unavailable }
            return resource
        }
        if episode.action != nil {
            guard let source = actionSourceView else { throw WebEpisodeDownloadError.unavailable }
            return try await WebEpisodeRuntime.resolveActionMedia(episode, in: source, timeout: timeout)
        }
        try await prepareDocument()
        var request = URLRequest(url: episode.url, cachePolicy: historyEntry == nil
            ? .useProtocolCachePolicy : .reloadIgnoringLocalCacheData)
        request.timeoutInterval = timeout
        if let origin = episode.resourcePageURL { request.setValue(origin.absoluteString, forHTTPHeaderField: "Referer") }
        BrowserStartupTrace.mark("episode_document_request")
        webView.load(request)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var previous: WebMediaResource?
        var ambiguous = false
        #if SOULO_ACCEPTANCE
        var auditIteration = 0
        #endif
        while ProcessInfo.processInfo.systemUptime < deadline {
            var delay: Duration = .milliseconds(committed ? 500 : 120)
            #if SOULO_ACCEPTANCE
            auditIteration += 1
            if auditIteration % 8 == 1 { NSLog("[SouloEpisodeResolve] page:%@ committed:%d frames:%d", webView.url?.lastPathComponent ?? "nil", committed, frames.count) }
            #endif
            try Task.checkCancellation()
            if let navigationError { throw navigationError }
            if committed {
                if let historyEntry { await startHistoryVideo(historyEntry) }
                guard let snapshot = try? await WebResourceInspectionService.inspect(webView: webView, frames: frames) else {
                    try await Task.sleep(for: delay)
                    continue
                }
                let configured = snapshot.configuredVideos.filter { $0.delivery != .dash }
                let mainPlayer = configured.filter { resource in
                    guard let source = resource.sourcePageURL, let page = snapshot.pageURL else { return false }
                    return WebEpisodeList.matches(source, page)
                }
                // An explicit current URL in the page's player configuration
                // identifies this episode. Keep next-episode preloads available
                // in Resources without treating them as competing downloads.
                var candidates = !mainPlayer.isEmpty ? mainPlayer
                    : !configured.isEmpty ? configured : snapshot.videos.filter { $0.delivery != .dash }
                if let historyEntry {
                    candidates = await historyCandidates(historyEntry, in: snapshot, preferred: candidates)
                }
                if mainPlayer.count == 1 { delay = .milliseconds(120) }
                #if SOULO_ACCEPTANCE
                if auditIteration % 8 == 1 {
                    NSLog("[SouloEpisodeResolve] configured:%d videos:%d candidates:%@", configured.count, snapshot.videos.count,
                          candidates.map { ($0.url.host ?? "") + $0.url.path }.joined(separator: "|"))
                }
                #endif
                ambiguous = candidates.count > 1
                if candidates.count == 1, let candidate = candidates.first {
                    // Require two observations so a transient preload does not
                    // win before the player publishes its actual source.
                    if candidate.url == previous?.url {
                        try Task.checkCancellation()
                        for frame in [Optional<WKFrameInfo>.none] + frames.map(Optional.init) {
                            _ = try? await webView.callAsyncJavaScript("""
                                document.querySelectorAll('video,audio').forEach(v=>v.pause());
                                window.hls?.stopLoad?.();
                                if(Array.isArray(window.Artplayer?.instances)) window.Artplayer.instances.forEach(p=>p.hls?.stopLoad?.());
                                """, arguments: [:], in: frame, contentWorld: .page)
                        }
                        if let source = actionSourceView { WebMediaManifestCache.copy(from: webView, to: source) }
                        webView.stopLoading(); webView.removeFromSuperview()
                        return WebMediaResource(kind: .video, url: candidate.url, title: episode.title,
                            posterURL: candidate.posterURL, delivery: candidate.delivery,
                            companionAudioURL: candidate.companionAudioURL,
                            sourcePageURL: candidate.sourcePageURL ?? snapshot.pageURL ?? episode.url,
                            titleIsVerified: historyEntry?.titleIsVerified == true)
                    }
                    previous = candidate
                } else { previous = nil }
            }
            try await Task.sleep(for: delay)
        }
        throw ambiguous ? WebEpisodeDownloadError.ambiguous : WebEpisodeDownloadError.unavailable
    }

    private func historyFrames(_ entry: WebVideoHistoryEntry) -> [WKFrameInfo?] {
        [nil] + frames.filter { frame in
            guard let page = frame.requestURL, let referrer = entry.referrer else { return false }
            return WebEpisodeList.matches(page, referrer)
        }.map(Optional.init)
    }

    private func startHistoryVideo(_ entry: WebVideoHistoryEntry) async {
        for frame in historyFrames(entry) {
            guard !Task.isCancelled else { return }
            _ = try? await webView.callAsyncJavaScript(#"""
                const videos = Array.from(document.querySelectorAll('video')).filter(v => v.isConnected && !v.mediaKeys);
                if (videos.length !== 1) return false;
                const video = videos[0];
                const tried = window.__souloHistoryPlaybackAttempts ??= new WeakSet();
                if (!video.paused || tried.has(video)) return false;
                tried.add(video);
                video.muted = true;
                video.playsInline = true;
                void video.play().catch(() => {});
                return true;
                """#, arguments: [:], in: frame, contentWorld: .defaultClient)
        }
    }

    private func historyCandidates(_ entry: WebVideoHistoryEntry, in snapshot: WebResourceSnapshot,
                                   preferred: [WebMediaResource]) async -> [WebMediaResource] {
        guard let page = snapshot.pageURL, WebEpisodeList.matches(page, entry.sourcePage) else { return [] }
        let identity = WebVideoHistoryEntry.mediaIdentity(entry.mediaURL)
        var seen = Set<URL>()
        let exact = (preferred + snapshot.videos).filter {
            $0.delivery != .dash && $0.url != entry.mediaURL && WebVideoHistoryEntry.webURL($0.url) != nil
                && WebVideoHistoryEntry.mediaIdentity($0.url) == identity && seen.insert($0.url).inserted
        }
        if !exact.isEmpty { return exact }
        // A different CDN path needs stronger evidence than a URL on the same page.
        guard preferred.count == 1, let candidate = preferred.first, candidate.url != entry.mediaURL,
              WebVideoHistoryEntry.webURL(candidate.url) != nil, entry.duration.isFinite, entry.duration > 0 else { return [] }
        if entry.episodePage == nil {
            guard entry.titleIsVerified == true,
                  let title = await WebVideoTitle.resolve(in: webView, page: page),
                  title.localizedCaseInsensitiveCompare(entry.title) == .orderedSame else { return [] }
        }
        for frame in historyFrames(entry) {
            let duration = try? await webView.callAsyncJavaScript(#"""
                const videos = Array.from(document.querySelectorAll('video')).filter(v => !v.mediaKeys);
                if (videos.length !== 1) return null;
                const v = videos[0];
                const controller = [window.hls, ...(Array.isArray(window.Artplayer?.instances)
                    ? window.Artplayer.instances.map(p => p.hls) : [])].find(h => h?.media === v);
                const playlistURL = controller?.levels?.[controller.currentLevel]?.details?.url ?? controller?.url;
                if (![v.currentSrc, v.src, playlistURL].includes(url)) return null;
                return Number.isFinite(v.duration) && v.duration > 0 ? v.duration : null;
                """#, arguments: ["url": candidate.url.absoluteString], in: frame, contentWorld: .page) as? Double
            if let duration, abs(duration - entry.duration) <= 3 { return [candidate] }
        }
        return []
    }

    func invalidate() {
        webView.removeFromSuperview()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "souloEpisodeFrame")
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: StreamingMediaDownloadService.messageHandlerName, contentWorld: .page)
        frames.removeAll()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === webView, !message.frameInfo.isMainFrame, frames.count < 16,
              let url = message.frameInfo.requestURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        frames.removeAll { $0.requestURL == url }
        frames.append(message.frameInfo)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { committed = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !WebNavigationErrorClassifier.isExpectedInterruption(error) { navigationError = error }
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if isYouTubeRetry, response.isForMainFrame, response.response.url.map(matchesRetryPage) != true {
            navigationError = StreamingMediaDownloadError.unavailable
            decisionHandler(.cancel)
            return
        }
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse {
            BrowserStartupTrace.mark("episode_document_response", detail: String(http.statusCode))
            if http.statusCode >= 400 {
                navigationError = WebEpisodeDownloadError.unavailable
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              action.targetFrame != nil else { decisionHandler(.cancel); return }
        // Loading an iframe is necessary for embedded players. A committed
        // document cannot replace this resolver with an advertising landing page.
        if action.targetFrame?.isMainFrame == true, committed { decisionHandler(.cancel); return }
        if action.targetFrame?.isMainFrame == true, let historyEntry,
           !WebEpisodeList.matches(url, historyEntry.sourcePage) {
            navigationError = WebEpisodeDownloadError.unavailable
            decisionHandler(.cancel); return
        }
        BrowserImagePolicy.allowNavigation(in: webView, decisionHandler: decisionHandler)
    }
}
