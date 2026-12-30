import Foundation
import WebKit

/// Navigation metadata follows the live playback session rather than a player
/// page. It never enters download history or persisted browser settings.
@MainActor
final class WebMediaPlaybackContext {
    var resource: WebMediaResource
    private(set) var episodeList: WebEpisodeList?
    var selectedEpisodeID: String? {
        didSet { if oldValue != selectedEpisodeID { updateSelectedPage() } }
    }
    private var selectedPage: URL?
    var selectedSourceID: String?
    var startsInMiniPlayer = false
    let initialMiniTop: CGFloat?

    // Take a single window-space snapshot. The web view may start below the
    // browser bars or extend underneath them. Scrolling the source page later
    // must never move the floating player.
    static func pageTop(in webView: WKWebView?) -> CGFloat? {
        guard let webView, let window = webView.window else { return nil }
        let covered = (webView.navigationDelegate as? WebViewRepresentable.Coordinator)?.snapshotCoveredTop
            ?? webView.scrollView.adjustedContentInset.top
        let top = webView.convert(webView.bounds, to: window).minY + covered
        return max(window.safeAreaInsets.top, top)
    }

    weak var automaticMiniSource: WebMediaSession?
    var initialVideoLandscape: Bool?
    var miniStartupFailure: (@MainActor () async -> Void)?

    func handleMiniStartupFailure() {
        guard let recover = miniStartupFailure else { return }
        miniStartupFailure = nil
        Task { @MainActor in await recover() }
    }
    let pageURL: URL?
    let historyOrigin: URL?
    let historyID: UUID?
    private let replayPage: URL?
    private let episodePageURL: URL?
    private var episodeActionScope: String?
    weak var sourceWebView: WKWebView?

    init(resource: WebMediaResource, pageURL: URL?, sourceWebView: WKWebView?, episodeList: WebEpisodeList?,
         historyEntry: WebVideoHistoryEntry? = nil, initialMiniTop: CGFloat? = nil) {
        self.resource = resource
        self.pageURL = pageURL
        self.sourceWebView = sourceWebView
        self.initialMiniTop = initialMiniTop ?? Self.pageTop(in: sourceWebView)
        self.episodeList = episodeList
        episodePageURL = episodeList?.pageURL ?? sourceWebView?.url ?? pageURL
        episodeActionScope = episodeList?.actionScope
        historyOrigin = historyEntry?.originalPage ?? sourceWebView?.url ?? pageURL
        historyID = historyEntry?.id
        replayPage = historyEntry?.sourcePage
    }

    // A video's network referrer can be an iframe or the CDN itself. Prefer
    // the selected episode and the page captured when playback began.
    private func updateSelectedPage() {
        guard let selectedEpisodeID, let episode = episodeList?.sources.lazy.flatMap(\.episodes)
            .first(where: { $0.id == selectedEpisodeID }), episode.action == nil else {
            selectedPage = nil
            return
        }
        selectedPage = episode.directMediaResource == nil ? episode.url : episode.resourcePageURL
    }

    var originalPage: URL? {
        for candidate in [selectedPage, replayPage, historyOrigin, pageURL, resource.sourcePageURL] {
            if let url = Self.webPage(candidate, media: resource.url) { return url }
        }
        return nil
    }

    static func webPage(_ candidate: URL?, media: URL?) -> URL? {
        guard let url = WebVideoHistoryEntry.webURL(candidate),
              !["m3u8", "mpd", "mp4", "mov", "m4v", "mkv", "webm", "ts"].contains(url.pathExtension.lowercased()),
              url != media || WebResourceMediaService.isYouTubePageURL(url) else { return nil }
        return url
    }

    func historyProgress() -> WebVideoHistoryProgress {
        let episodes = episodeList?.sources.flatMap(\.episodes) ?? []
        let episode = episodes.first { $0.id == selectedEpisodeID }
            ?? episodes.first { $0.matchesCurrentPage(resource.sourcePageURL ?? historyOrigin ?? resource.url) }
        return WebVideoHistoryProgress(resource: resource, page: historyOrigin, episode: episode, id: historyID, webView: sourceWebView)
    }

    func accepts(_ list: WebEpisodeList) -> Bool {
        if let episodeActionScope {
            return list.actionScope == episodeActionScope && episodePageURL?.host == list.pageURL.host
                && episodePageURL?.path == list.pageURL.path
        }
        return episodePageURL.map { WebEpisodeList.matches($0, list.pageURL) } ?? true
    }

    func updateEpisodeList(_ list: WebEpisodeList?) {
        guard let list, accepts(list) else { return }
        episodeList = list
        updateSelectedPage()
        episodeActionScope = list.actionScope
    }
}
