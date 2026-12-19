import Foundation
import WebKit

/// Snapshot the visible list when export opens. Selection uses positions so two
/// separately titled episodes can legitimately refer to the same media URL.
struct WebVideoPlaylist: Identifiable {
    struct Item {
        let title: String
        let group: String
        let url: URL?
        let page: WebEpisode?

        init(_ media: WebMediaResource, source: URL?, title: String) {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            self.title = name.isEmpty ? media.suggestedFilename : name
            group = source?.host ?? media.sourcePageURL?.host ?? media.url.host ?? ""
            url = Self.playableURL(media)
            page = nil
        }

        init(_ episode: WebEpisode, source: URL, current: WebMediaResource?) {
            title = episode.title
            group = source.host ?? ""
            if let media = current ?? episode.directMediaResource {
                url = Self.playableURL(media)
                page = nil
            } else {
                url = nil
                // SPA buttons are bound to the live document. Activating them
                // in a batch would interrupt playback and switch the user's page.
                page = episode.action == nil ? episode : nil
            }
        }

        static func playableURL(_ media: WebMediaResource) -> URL? {
            guard media.kind == .video, media.delivery != .youtubeSABR,
                  media.delivery != .separateTracks, media.companionAudioURL == nil,
                  !["html", "htm"].contains(media.url.pathExtension.lowercased()) else { return nil }
            return WebVideoHistoryEntry.webURL(media.url)
        }
    }

    let id = UUID()
    let items: [Item]
    private weak var sourceView: WKWebView?

    init(history: [WebVideoHistoryEntry]) {
        items = history.map {
            Item($0.resource, source: $0.originalPage, title: WebVideoTitle.display(title: $0.title, episode: $0.episodeTitle))
        }
    }

    init(snapshot: WebResourceSnapshot) {
        items = snapshot.videos.map {
            Item($0, source: snapshot.pageURL, title: $0.title.isEmpty ? snapshot.pageTitle : $0.title)
        }
    }

    init(episodes: [WebEpisode], source: URL, webView: WKWebView?,
         playingID: String? = nil, playingMedia: WebMediaResource? = nil) {
        sourceView = webView
        items = episodes.map { Item($0, source: source, current: $0.id == playingID ? playingMedia : nil) }
    }

    struct Track: Sendable {
        let title: String
        let group: String
        let url: URL
    }

    enum Format: Sendable { case links, extended }

    @MainActor
    func track(at index: Int) async throws -> Track? {
        try Task.checkCancellation()
        guard items.indices.contains(index) else { return nil }
        let item = items[index]
        var url = item.url
        var title = item.title
        if let page = item.page, let sourceView {
            // Resolve in isolation without changing the active page or playback history.
            let resolver = WebEpisodeMediaResolver(episode: page, sourceView: sourceView)
            defer { resolver.invalidate() }
            if let media = try? await resolver.resolve(timeout: 12) {
                url = Item.playableURL(media)
                if media.titleIsVerified && !media.title.isEmpty {
                    title = WebVideoTitle.display(title: media.title, episode: page.title)
                }
            }
            try Task.checkCancellation()
        }
        return url.map { Track(title: title, group: item.group, url: $0) }
    }

    @MainActor
    func tracks(selected: Set<Int>, progress: (Int) -> Void) async throws -> [Track] {
        var result: [Track] = []
        var completed = 0
        for index in items.indices where selected.contains(index) {
            if let track = try await track(at: index) { result.append(track) }
            completed += 1
            if items[index].page != nil || completed % 100 == 0 || completed == selected.count {
                progress(completed)
                await Task.yield()
            }
        }
        try Task.checkCancellation()
        return result
    }

    /// The clipboard and the file use the same M3U formatting. Preserve
    /// URL queries but never include page URLs, cookies or request headers.
    static func m3uText(for tracks: [Track], format: Format = .links) async throws -> String {
        guard !tracks.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        var text = format == .extended ? "#EXTM3U\n" : ""
        let separators = CharacterSet.newlines.union(.controlCharacters)
        for track in tracks {
            try Task.checkCancellation()
            if format == .links {
                if !text.isEmpty { text.append("\n") }
                text.append(track.url.absoluteString)
                continue
            }
            let title = track.title.components(separatedBy: separators).joined(separator: " ")
            let group = track.group.components(separatedBy: separators).joined().replacingOccurrences(of: "\"", with: "")
            let attribute = group.isEmpty ? "" : " group-title=\"\(group)\""
            text.append("#EXTINF:-1\(attribute),\(title)\n\(track.url.absoluteString)\n")
        }
        return text
    }
}

/// Retain the temporary file through the system share activity.
final class WebVideoPlaylistFile: Identifiable, Sendable {
    let url: URL

    static func write(_ tracks: [WebVideoPlaylist.Track], format: WebVideoPlaylist.Format = .links) async throws -> WebVideoPlaylistFile {
        let text = try await WebVideoPlaylist.m3uText(for: tracks, format: format)
        try Task.checkCancellation()
        return try WebVideoPlaylistFile(data: Data(text.utf8))
    }

    private init(data: Data) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SouloPlaylist-\(UUID())", isDirectory: true)
        url = directory.appendingPathComponent("Soulo.m3u")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}
