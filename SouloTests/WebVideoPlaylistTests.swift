import XCTest
import WebKit
@testable import Soulo

@MainActor final class WebVideoPlaylistTests: XCTestCase {
    func testHistoryExportsSelectedInOrderWithSafeTitlesAndSignedURLs() async throws {
        let origin = try XCTUnwrap(URL(string: "https://shows.example/page?private=page"))
        let records = (1...3).map { number in
            WebVideoHistoryEntry(id: UUID(), title: number == 3 ? "剧名\r\n#EXTM3U" : "剧名",
                originalPage: origin, episodePage: nil, episodeTitle: "第\(number)集",
                mediaURL: URL(string: "https://cdn.example/\(number).m3u8?token=A%2Fb+z&expires=1")!,
                referrer: origin, audioURL: nil, delivery: "hls", elapsed: 1, duration: 400, lastPlayed: Date())
        }
        let playlist = WebVideoPlaylist(history: records)
        var progress = 0
        let tracks = try await playlist.tracks(selected: [2, 0]) { progress = $0 }
        XCTAssertEqual(progress, 2)
        XCTAssertEqual(tracks.map(\.url), [records[0].mediaURL, records[2].mediaURL])
        let links = try await WebVideoPlaylist.m3uText(for: tracks)
        XCTAssertEqual(links, [records[0].mediaURL, records[2].mediaURL].map(\.absoluteString).joined(separator: "\n"))
        let plain = try await WebVideoPlaylistFile.write(tracks)
        XCTAssertEqual(plain.url.pathExtension, "m3u")
        XCTAssertEqual(try Data(contentsOf: plain.url), Data(links.utf8))
        let single = try await playlist.track(at: 2)
        XCTAssertEqual(single?.url.absoluteString, records[2].mediaURL.absoluteString)
        var file: WebVideoPlaylistFile? = try await WebVideoPlaylistFile.write(tracks, format: .extended)
        let url = try XCTUnwrap(file?.url)
        XCTAssertEqual(url.pathExtension, "m3u")
        let text = try String(contentsOf: url, encoding: .utf8)
        let clipboard = try await WebVideoPlaylist.m3uText(for: tracks, format: .extended)
        XCTAssertEqual(Data(clipboard.utf8), try Data(contentsOf: url))
        XCTAssertTrue(text.hasPrefix("#EXTM3U\n#EXTINF:-1 group-title=\"shows.example\",剧名 · 第1集\n"))
        XCTAssertTrue(text.contains("/3.m3u8?token=A%2Fb+z&expires=1\n"))
        XCTAssertEqual(text.split(whereSeparator: \.isNewline).count, 5)
        XCTAssertFalse(text.contains("private=page"))
        file = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testClipboardRejectsEmptySelectionAndPreservesDuplicateEpisodeURLs() async throws {
        do {
            _ = try await WebVideoPlaylist.m3uText(for: [])
            XCTFail("No playable tracks must not produce a header-only playlist")
        } catch is CocoaError {}
        let url = try XCTUnwrap(URL(string: "https://shows.example/play.mp4?key=%2F"))
        let tracks: [WebVideoPlaylist.Track] = [
            .init(title: "第一集", group: "Shows", url: url),
            .init(title: "Second", group: "", url: url)
        ]
        let plain = try await WebVideoPlaylist.m3uText(for: tracks)
        XCTAssertEqual(plain, "\(url)\n\(url)")
        let text = try await WebVideoPlaylist.m3uText(for: tracks, format: .extended)
        XCTAssertEqual(text, "#EXTM3U\n#EXTINF:-1 group-title=\"Shows\",第一集\n\(url)\n#EXTINF:-1,Second\n\(url)\n")
    }

    func testInspectorAcceptsExtensionlessMediaAndSkipsNonStandaloneResources() async throws {
        func media(_ address: String, _ delivery: WebMediaResource.Delivery = .direct) -> WebMediaResource {
            .init(kind: .video, url: URL(string: address)!, title: "Video", posterURL: nil, delivery: delivery)
        }
        let resources = [media("https://media.example/stream?id=2"), media("https://example.org/a.mp4"),
            media("blob:https://example.org/abc"), media("file:///tmp/movie.mp4"),
            media("https://user:pass@example.org/a.mp4"), media("https://example.org/a", .separateTracks),
            media("https://example.org/a", .youtubeSABR)]
        let snapshot = WebResourceSnapshot(pageTitle: "Page", pageURL: URL(string: "https://origin.example"),
            images: [], videos: resources, audio: [], links: [], textFragments: [], colors: [], documents: [])
        let playlist = WebVideoPlaylist(snapshot: snapshot)
        let tracks = try await playlist.tracks(selected: Set(resources.indices)) { _ in }
        XCTAssertEqual(tracks.map(\.url), resources.prefix(2).map(\.url))
        XCTAssertTrue(tracks.allSatisfy { $0.group == "origin.example" })
    }

    func testSelectedEpisodesResolveWithoutSwitchingPagesOrActivatingButtons() async throws {
        let server = try DownloadPlaybackHTTPFixture(files: ["/ep1.html": Data("""
        <script>window.player_aaaa={url:location.origin+'/current.mp4',url_next:location.origin+'/next.mp4',encrypt:0}</script>
        """.utf8)])
        let root = try await server.start()
        defer { server.stop() }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        let episodes = [WebEpisode(title: "1", url: root.appendingPathComponent("ep1.html")),
            WebEpisode(title: "2", url: root, action: .init(token: "button", scope: "doc", isCurrent: false)),
            WebEpisode(title: "3", url: root.appendingPathComponent("last.m3u8"))]
        let playlist = WebVideoPlaylist(episodes: episodes, source: root, webView: web)
        var progress = 0
        let tracks = try await playlist.tracks(selected: [0, 1, 2]) { progress = $0 }
        XCTAssertEqual(progress, 3)
        XCTAssertEqual(tracks.map(\.url), [root.appendingPathComponent("current.mp4"), episodes[2].url])
        let resolved = try await playlist.track(at: 0)
        XCTAssertEqual(resolved?.url, root.appendingPathComponent("current.mp4"))
        let unavailable = try await playlist.track(at: 1)
        XCTAssertNil(unavailable)
        XCTAssertNil(web.url)
        let playing = WebMediaResource(kind: .video, url: root.appendingPathComponent("playing.mp4"),
                                       title: "Now", posterURL: nil)
        let current = WebVideoPlaylist(episodes: episodes, source: root, webView: nil,
            playingID: episodes[1].id, playingMedia: playing)
        let selected = try await current.tracks(selected: [1]) { _ in }
        XCTAssertEqual(selected.map(\.url), [playing.url])
    }

    func testCancellationStopsBeforeResolvingMoreEpisodes() async throws {
        let source = try XCTUnwrap(URL(string: "https://shows.example/"))
        let playlist = WebVideoPlaylist(episodes: [.init(title: "1", url: source.appendingPathComponent("one.mp4"))],
                                        source: source, webView: nil)
        let job = Task { try await playlist.tracks(selected: [0]) { _ in XCTFail("Cancelled") } }
        job.cancel()
        do { _ = try await job.value; XCTFail("Expected cancellation") } catch is CancellationError {}
    }
}
