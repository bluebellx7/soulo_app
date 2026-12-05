import Foundation
import WebKit

/// Navigation metadata follows the live playback session rather than a player
/// page. It never enters download history or persisted browser settings.
@MainActor
final class WebMediaPlaybackContext {
    var resource: WebMediaResource
    private(set) var episodeList: WebEpisodeList?
    var selectedEpisodeID: String?
    var selectedSourceID: String?
    let pageURL: URL?
    let historyOrigin: URL?
    let historyID: UUID?
    private let episodePageURL: URL?
    private var episodeActionScope: String?
    weak var sourceWebView: WKWebView?

    init(resource: WebMediaResource, pageURL: URL?, sourceWebView: WKWebView?, episodeList: WebEpisodeList?,
         historyEntry: WebVideoHistoryEntry? = nil) {
        self.resource = resource
        self.pageURL = pageURL
        self.sourceWebView = sourceWebView
        self.episodeList = episodeList
        episodePageURL = episodeList?.pageURL ?? sourceWebView?.url ?? pageURL
        episodeActionScope = episodeList?.actionScope
        historyOrigin = historyEntry?.originalPage ?? sourceWebView?.url ?? pageURL
        historyID = historyEntry?.id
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
        episodeActionScope = list.actionScope
    }
}
