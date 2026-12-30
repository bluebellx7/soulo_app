import AVFoundation
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers
import UIKit
import WebKit

enum WebDownloadFilename {
    static func media(
        _ resource: WebMediaResource,
        requested: String?,
        pageTitle: String?
    ) -> String {
        let suggested = resource.suggestedFilename
        if let requested, !requested.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           requested != suggested, requested != resource.url.lastPathComponent {
            return requested
        }
        let verifiedTitle = resource.titleIsVerified ? usableTitle(resource.title) : nil
        guard let title = verifiedTitle ?? usableTitle(pageTitle) ?? usableTitle(resource.title) else {
            // A video selected by the page can have only an image CDN path.
            // Keep it in the video download and playback flow even without a title.
            if resource.kind == .video, resource.delivery == .direct, DirectMP4Probe.isImagePath(resource.url) {
                return "Video.mp4"
            }
            return suggested
        }
        let fileExtension: String
        if resource.delivery == .direct {
            let sourceExtension = (suggested as NSString).pathExtension.lowercased()
            let videoExtensions: Set<String> = [
                "mp4", "m4v", "mov", "webm", "mkv", "avi", "ts", "m2ts", "3gp", "3g2",
                "ogv", "mpeg", "mpg", "wmv", "flv", "f4v", "vob"
            ]
            let audioExtensions: Set<String> = [
                "mp3", "m4a", "m4b", "aac", "wav", "flac", "ogg", "oga", "opus",
                "wma", "aiff", "ape", "alac", "amr"
            ]
            fileExtension = (resource.kind == .video ? videoExtensions : audioExtensions)
                .contains(sourceExtension) ? sourceExtension : (resource.kind == .video ? "mp4" : "m4a")
        } else {
            fileExtension = "mp4"
        }
        let stem = (title as NSString).pathExtension.lowercased() == "dat" ? (title as NSString).deletingPathExtension : title
        return titledFilename(stem, fileExtension: fileExtension)
    }

    static func native(
        suggested: String,
        pageTitle: String?,
        response: URLResponse? = nil
    ) -> String {
        if response?.mimeType?.lowercased() == "application/x-bittorrent",
           (suggested as NSString).pathExtension.lowercased() != "torrent" {
            return titledFilename((suggested as NSString).deletingPathExtension, fileExtension: "torrent")
        }
        let originalStem = (suggested as NSString).deletingPathExtension
        var resolvedName = suggested
        if (suggested as NSString).pathExtension.lowercased() == "dat",
           let mime = response?.mimeType?.lowercased(), mime.hasPrefix("video/") || mime.hasPrefix("audio/"),
           let ext = UTType(mimeType: mime)?.preferredFilenameExtension {
            resolvedName = titledFilename(originalStem, fileExtension: ext)
        }
        if let disposition = (response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased(),
           disposition.contains("filename=") || disposition.contains("filename*=") {
            return resolvedName
        }
        let stem = originalStem.lowercased()
        let genericNames: Set<String> = [
            "download", "file", "index", "master", "playlist", "stream",
            "media", "video", "audio", "play", "playback", "videoplayback"
        ]
        guard genericNames.contains(stem), let title = usableTitle(pageTitle) else {
            return resolvedName
        }
        let fileExtension = (resolvedName as NSString).pathExtension
        let inferredExtension = fileExtension.isEmpty
            ? response?.mimeType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension } ?? ""
            : fileExtension
        return titledFilename(title, fileExtension: inferredExtension)
    }

    private static func titledFilename(_ title: String, fileExtension: String) -> String {
        let existingExtension = (title as NSString).pathExtension.lowercased()
        let baseName = existingExtension == fileExtension.lowercased()
            || (existingExtension == "m3u8" && fileExtension.lowercased() == "mp4")
            ? (title as NSString).deletingPathExtension : title
        let suffix = fileExtension.isEmpty ? "" : ".\(fileExtension)"
        return DownloadFilenameSanitizer.sanitize(baseName + suffix, preferredExtension: fileExtension)
    }

    private static func usableTitle(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        let lowered = value.lowercased()
        guard !["untitled", "new tab", "新标签页", "about:blank"].contains(lowered),
              !lowered.hasPrefix("http://"), !lowered.hasPrefix("https://") else { return nil }
        return value
    }
}

enum WebResourceDownloadError: LocalizedError {
    case invalidResponse
    case photoAccessDenied
    case invalidImage
    case imageTooLarge
    case photoImportFailed

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return AppLocalization.string("resource_download_invalid_response")
        case .photoAccessDenied:
            return AppLocalization.string("resource_photo_access_denied")
        case .invalidImage: return ToolText.text("photo_save_invalid")
        case .imageTooLarge: return ToolText.text("photo_save_too_large")
        case .photoImportFailed: return ToolText.text("photo_save_incompatible")
        }
    }
}

/// Some CCTV page players use renditions that require site-specific decoding.
/// The same official metadata also advertises a standard HLS stream for
/// public programs. Use that stream rather than saving the player rendition.
enum CCTVDownloadSource {
    private static let siteRenditions = ["enc", "enc2", "h5e"]

    static func manifestRequest(for media: URL, page: URL?) -> URL? {
        guard isCCTVPage(page), isCCTVMediaHost(media.host), media.scheme?.lowercased() == "https",
              media.pathExtension.lowercased() == "m3u8" else { return nil }
        let path = media.path.split(separator: "/")
        guard path.count >= 5, path[0] == "asp", siteRenditions.contains(String(path[1])), path[2] == "hls",
              let id = programID(in: media) else { return nil }
        return programRequest(id: id)
    }

    static func isProgramPage(_ url: URL?) -> Bool {
        guard let url, isCCTVPage(url) else { return false }
        return url.path.range(of: #"^/[0-9]{4}/[0-9]{2}/[0-9]{2}/VIDE[A-Za-z0-9]+\.shtml$"#,
                              options: .regularExpression) != nil
    }

    static func programRequest(id: String) -> URL? {
        guard id.range(of: #"^[a-fA-F0-9]{32}$"#, options: .regularExpression) != nil else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "vdn.apps.cntv.cn"
        url.path = "/api/getHttpVideoInfo.do"
        url.queryItems = [URLQueryItem(name: "pid", value: id)]
        return url.url
    }

    static func publicStream(in data: Data, replacing media: URL) throws -> URL {
        guard let id = programID(in: media) else { throw StreamingMediaDownloadError.unsupportedManifest }
        return try publicStream(in: data, programID: id)
    }

    static func publicStream(in data: Data, programID id: String) throws -> URL {
        struct Program: Decodable {
            let hls_url: URL?
            let is_protected: String
            let is_invalid_copyright: String
            let play: String
        }
        let program = try? JSONDecoder().decode(Program.self, from: data)
        guard let program, program.is_protected == "0", program.is_invalid_copyright == "0", program.play == "1",
              let url = program.hls_url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              isCCTVMediaHost(url.host), url.pathExtension.lowercased() == "m3u8",
              url.path.hasPrefix("/asp/hls/"), programID(in: url) == id.lowercased() else {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        return url
    }

    private static func isCCTVPage(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased(), url?.scheme == "https" else { return false }
        return host == "cctv.com" || host.hasSuffix(".cctv.com") || host == "cntv.cn" || host.hasSuffix(".cntv.cn")
    }

    private static func programID(in url: URL) -> String? {
        url.path.split(separator: "/").first { $0.range(of: #"^[a-fA-F0-9]{32}$"#, options: .regularExpression) != nil }
            .map { $0.lowercased() }
    }

    private static func isCCTVMediaHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "hls.cntv.lxdns.com" || host == "newcntv.qcloudcdn.com" || host.hasSuffix(".v.cntv.cn")
            || host.hasSuffix(".cntv.cdn20.com") || host.hasSuffix(".cntv.kfcbest.com")
    }
}

@MainActor
final class WebResourceDownloadService {
    static let shared = WebResourceDownloadService()

    private let session: URLSession
    private var preparingRetries = Set<UUID>()

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
    }

    func retry(_ id: UUID) async throws {
        let manager = DownloadManagerService.shared
        guard let item = manager.downloads.first(where: { $0.id == id && $0.canRetryDownload }),
              preparingRetries.insert(id).inserted else { return }
        defer { preparingRetries.remove(id) }
        if item.transport == .torrent { TorrentDownloadService.shared.start(id); return }
        if item.transport == .ed2k { ED2KDownloadService.shared.resume(id); return }

        guard let url = URL(string: item.sourceURLString) else { throw URLError(.badURL) }
        guard manager.activeDownload(for: url) == nil else { throw StreamingMediaDownloadError.alreadyInProgress }
        let page = item.failedSourcePageURL
        if item.transport == .hls || item.transport == .streaming || item.transport == .separated {
            try await retryMedia(item, url: url, page: page)
            return
        }
        if let policy = item.userScriptPolicy, !policy.allows(url) { throw URLError(.unsupportedURL) }
        var request = await resourceRequest(url, pageURL: page, webView: nil)
        request.httpShouldHandleCookies = false
        let persistent = item.startedInPrivateBrowsing == false && item.backgroundUsesPersistentCookies == true
        if persistent, item.userScriptPolicy == nil {
            await addPersistentCookies(to: &request, for: url)
        }
        try manager.replaceFailedRecord(id, for: url)
        let (next, _) = manager.beginDownload(suggestedFilename: item.fileName, sourceURL: url,
            transport: .background, userScriptPolicy: item.userScriptPolicy,
            backgroundUsesPersistentCookies: persistent, originatingPageURL: page,
            startedInPrivateBrowsing: item.startedInPrivateBrowsing ?? true)
        do {
            await registerDirectVideoPlayback(for: next, request: request, pageURL: page)
            guard manager.downloads.contains(where: { $0.id == next.id && $0.status == .inProgress }) else { return }
            _ = try await BackgroundDownloadService.shared.start(request: request, item: next)
        } catch {
            manager.markFailed(id: next.id, error: error)
            throw error
        }
    }

    private func retryMedia(_ item: BrowserDownloadItem, url: URL, page: URL?) async throws {
        let configuration = WKWebViewConfiguration()
        if item.startedInPrivateBrowsing != false || (item.transport == .hls && item.hlsUsesPersistentCookies != true) {
            configuration.websiteDataStore = .nonPersistent()
        }
        let source = WKWebView(frame: .zero, configuration: configuration)
        if item.transport == .hls {
            let resource = WebMediaResource(kind: .video, url: url, title: item.fileName,
                posterURL: nil, delivery: .hls, sourcePageURL: page)
            _ = try await download(resource, preferredFilename: item.fileName, pageURL: page,
                webView: source, originatingPageURL: page, retryingID: item.id)
            return
        }

        guard let page else { throw StreamingMediaDownloadError.unavailable }
        let episode = WebEpisode(title: item.fileName, url: item.transport == .streaming ? url : page)
        let resolver = WebEpisodeMediaResolver(episode: episode, sourceView: source)
        defer { resolver.invalidate() }
        if item.transport == .streaming {
            let resource = try await resolver.resolveYouTubeRetry()
            _ = try await StreamingMediaDownloadService.shared.downloadYouTubeVideo(resource: resource,
                preferredFilename: item.fileName, webView: resolver.webView, retryingID: item.id)
        } else {
            let resource = try await resolver.resolve()
            guard resource.delivery == .separateTracks, resource.url == url,
                  let audio = resource.companionAudioURL else { throw StreamingMediaDownloadError.missingTrack }
            _ = try await StreamingMediaDownloadService.shared.downloadSeparatedTracks(resource: resource,
                audioURL: audio, preferredFilename: item.fileName, pageURL: resource.sourcePageURL ?? page,
                webView: resolver.webView, originatingPageURL: page, retryingID: item.id)
        }
    }

    func download(
        _ resource: WebMediaResource,
        preferredFilename: String? = nil,
        pageURL: URL? = nil,
        webView: WKWebView?,
        originatingPageURL: URL? = nil,
        retryingID: UUID? = nil
    ) async throws -> URL {
        // A media request can use an iframe as its referrer. The downloads list
        // must reopen the browser page that launched the download.
        let origin = WebVideoHistoryEntry.webURL(originatingPageURL) ?? WebVideoHistoryEntry.webURL(webView?.url)
            ?? WebVideoHistoryEntry.webURL(pageURL ?? resource.sourcePageURL)
        let videoTitle = resource.kind == .video && !resource.titleIsVerified
            ? await WebVideoTitle.resolve(in: webView, page: pageURL ?? webView?.url) : nil
        let filename = WebDownloadFilename.media(
            resource,
            requested: preferredFilename,
            pageTitle: videoTitle ?? webView?.title
        )
        switch resource.delivery {
        case .youtubeSABR:
            guard let webView else { throw StreamingMediaDownloadError.unavailable }
            return try await StreamingMediaDownloadService.shared.downloadYouTubeVideo(
                resource: resource,
                preferredFilename: filename,
                webView: webView
            )
        case .separateTracks:
            guard let webView, let audioURL = resource.companionAudioURL else {
                throw StreamingMediaDownloadError.missingTrack
            }
            return try await StreamingMediaDownloadService.shared.downloadSeparatedTracks(
                resource: resource,
                audioURL: audioURL,
                preferredFilename: filename,
                pageURL: pageURL,
                webView: webView,
                originatingPageURL: origin
            )
        case .hls:
            guard let webView else { throw StreamingMediaDownloadError.unavailable }
            let transferURL: URL?
            if let metadataURL = CCTVDownloadSource.manifestRequest(for: resource.url, page: pageURL)
                ?? CCTVDownloadSource.manifestRequest(for: resource.url, page: webView.url) {
                let (data, response) = try await session.data(from: metadataURL)
                guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                      response.url?.host == metadataURL.host else { throw StreamingMediaDownloadError.unsupportedManifest }
                transferURL = try CCTVDownloadSource.publicStream(in: data, replacing: resource.url)
            } else {
                transferURL = nil
            }
            return try await StreamingMediaDownloadService.shared.downloadHLS(
                resource: resource,
                preferredFilename: filename,
                pageURL: pageURL,
                webView: webView,
                originatingPageURL: origin,
                transferURL: transferURL,
                retryingID: retryingID
            )
        case .dash:
            throw StreamingMediaDownloadError.unsupportedManifest
        case .direct:
            return try await download(
                resource.url,
                preferredFilename: filename,
                pageURL: pageURL,
                webView: webView,
                originatingPageURL: origin,
                fallbackBaseName: resource.kind == .video ? "Video" : "Audio",
                playbackResource: resource.kind == .video ? resource : nil
            )
        }
    }

    func download(
        _ url: URL,
        preferredFilename: String? = nil,
        pageURL: URL? = nil,
        webView: WKWebView? = nil,
        originatingPageURL: URL? = nil,
        fallbackBaseName: String = "Download",
        playbackResource: WebMediaResource? = nil,
        userScriptPolicy: UserScriptDownloadPolicy? = nil,
        onStart: ((UUID) -> Void)? = nil
    ) async throws -> URL {
        if let userScriptPolicy, !userScriptPolicy.allows(url) { throw URLError(.unsupportedURL) }
        let automaticName = preferredFilename == nil
            ? WebDownloadFilename.native(suggested: url.lastPathComponent, pageTitle: webView?.title)
            : nil
        let suggestedFilename = normalizedFilename(
            preferredFilename ?? automaticName,
            responseFilename: nil,
            responseMIMEType: nil,
            fallbackBaseName: fallbackBaseName,
            sourceURL: url
        )
        let manager = DownloadManagerService.shared
        let (item, destinationURL) = manager.beginDownload(
            suggestedFilename: suggestedFilename,
            sourceURL: url,
            transport: .background,
            userScriptPolicy: userScriptPolicy,
            backgroundUsesPersistentCookies: webView?.configuration.websiteDataStore.isPersistent,
            originatingPageURL: WebVideoHistoryEntry.webURL(originatingPageURL) ?? WebVideoHistoryEntry.webURL(webView?.url) ?? pageURL,
            startedInPrivateBrowsing: webView.map { !$0.configuration.websiteDataStore.isPersistent }
        )
        onStart?(item.id)
        guard manager.downloads.contains(where: { $0.id == item.id && $0.status == .inProgress }) else {
            throw CancellationError()
        }

        _ = destinationURL
        let request = await resourceRequest(url, pageURL: pageURL, webView: webView)
        await registerDirectVideoPlayback(for: item, request: request, resource: playbackResource,
            pageURL: pageURL, webView: webView)
        guard manager.downloads.contains(where: { $0.id == item.id && $0.status == .inProgress }) else {
            throw CancellationError()
        }
        return try await BackgroundDownloadService.shared.start(request: request, item: item)
    }

    func registerDirectVideoPlayback(
        for item: BrowserDownloadItem, request: URLRequest, resource: WebMediaResource? = nil,
        responseMIMEType: String? = nil, pageURL: URL? = nil, webView: WKWebView? = nil
    ) async {
        guard item.userScriptPolicy == nil, Self.canDownloadInBackground(request), let url = request.url,
              request.value(forHTTPHeaderField: "Authorization") == nil else { return }
        if let resource, resource.kind != .video || resource.delivery != .direct { return }
        let mimeType = responseMIMEType?.lowercased()
        guard mimeType != "text/html", mimeType != "application/json" else { return }
        let extensions = ["mp4", "m4v", "mov", "3gp", "3g2"]
        let mimeTypes = ["video/mp4", "video/x-m4v", "video/quicktime", "video/3gpp", "video/3gpp2"]
        let filenameExtension = (item.fileName as NSString).pathExtension.lowercased()
        guard extensions.contains(filenameExtension) || extensions.contains(url.pathExtension.lowercased())
            || mimeType.map(mimeTypes.contains) == true else { return }

        let video = resource ?? WebMediaResource(kind: .video, url: url, title: item.fileName, posterURL: nil)
        var options: [String: Any]
        if webView == nil, item.backgroundUsesPersistentCookies == true {
            options = await WebResourceMediaService.networkAssetOptions(for: video, cookieStore: WKWebsiteDataStore.default().httpCookieStore)
        } else {
            options = await WebResourceMediaService.networkAssetOptions(for: video, webView: webView)
        }
        if let userAgent = request.value(forHTTPHeaderField: "User-Agent"), !userAgent.isEmpty {
            options[AVURLAssetHTTPUserAgentKey] = userAgent
        }
        let asset = AVURLAsset(url: video.url, options: options)
        let manager = DownloadManagerService.shared
        manager.registerPlaybackSource(id: item.id, asset: asset, pageURL: pageURL, webView: webView)
        let cookies = options[AVURLAssetHTTPCookiesKey] as? [HTTPCookie] ?? []
        let referrer = request.value(forHTTPHeaderField: "Referer").flatMap(URL.init(string:))
        guard !cookies.isEmpty || referrer != nil || DirectMP4Probe.isImagePath(url) else { return }
        let context = VideoPlaybackRequestContext(url: url, referrer: referrer,
            userAgent: options[AVURLAssetHTTPUserAgentKey] as? String ?? AppConstants.mobileWebViewUserAgent,
            cookies: cookies, omitsReferrer: referrer == nil)
        // Servers without a range validator keep using a single background
        // download. When playback opens, use the same scoped web credentials
        // for its own range requests. Verified download ranges take precedence.
        manager.setCachedPlaybackPreparation(for: item.id) {
            await ProgressiveVideoPlaybackBridge.asset(for: video, context: context)
        }
    }

    func saveImageToPhotos(
        _ url: URL,
        preferredFilename: String? = nil,
        pageURL: URL? = nil,
        webView: WKWebView? = nil
    ) async throws {
        let status = await photoAuthorizationStatus()
        guard status == .authorized || status == .limited else {
            throw WebResourceDownloadError.photoAccessDenied
        }
        try Task.checkCancellation()

        let temporaryURL: URL
        let filename: String?
        if url.isFileURL {
            temporaryURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: url, to: temporaryURL)
            filename = preferredFilename ?? url.lastPathComponent
        } else {
            let downloaded = try await temporaryDownload(url, pageURL: pageURL, webView: webView)
            temporaryURL = downloaded.0
            filename = preferredFilename ?? downloaded.1.suggestedFilename
        }
        let importDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloPhotoImport-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: temporaryURL)
            try? FileManager.default.removeItem(at: importDirectory)
        }
        try Task.checkCancellation()

        try FileManager.default.createDirectory(
            at: importDirectory,
            withIntermediateDirectories: true
        )
        let source: URL
        if (filename as NSString?)?.pathExtension.lowercased() == "svg" {
            let limit = 256 * 1024
            let size = try temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size <= limit else { throw WebResourceDownloadError.imageTooLarge }
            let data = try Data(contentsOf: temporaryURL)
            guard let png = await WebsiteFaviconService.rasterizeSVGIcon(data) else { throw WebResourceDownloadError.invalidImage }
            source = importDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
            try png.write(to: source)
        } else {
            source = temporaryURL
        }
        let original = try await Task.detached(priority: .userInitiated) {
            try PhotoImportPreparation.prepare(sourceURL: source, directory: importDirectory, filename: filename)
        }.value
        try Task.checkCancellation()
        do {
            try await importAsset(original.url, type: .photo, typeIdentifier: original.typeIdentifier)
        } catch {
            let failure = error as NSError
            guard failure.domain == PHPhotosErrorDomain,
                  failure.code == PHPhotosError.Code.invalidResource.rawValue else { throw error }
            try Task.checkCancellation()
            let compatible = try await Task.detached(priority: .userInitiated) {
                try PhotoImportPreparation.prepare(sourceURL: source, directory: importDirectory,
                    filename: filename, convert: true)
            }.value
            try Task.checkCancellation()
            do { try await importAsset(compatible.url, type: .photo, typeIdentifier: compatible.typeIdentifier) }
            catch {
                let failure = error as NSError
                if failure.domain == PHPhotosErrorDomain && failure.code == PHPhotosError.Code.invalidResource.rawValue {
                    throw WebResourceDownloadError.photoImportFailed
                }
                throw error
            }
        }
    }

    func saveVideoToPhotos(_ url: URL) async throws {
        guard url.isFileURL,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ReadingToolError.unsupported
        }
        let status = await photoAuthorizationStatus()
        guard status == .authorized || status == .limited else {
            throw WebResourceDownloadError.photoAccessDenied
        }
        try Task.checkCancellation()

        do {
            try await importAsset(url, type: .video)
        } catch {
            let failure = error as NSError
            if failure.domain == PHPhotosErrorDomain,
               failure.code == PHPhotosError.Code.invalidResource.rawValue {
                throw ReadingToolError.unsupported
            }
            throw error
        }
    }

    private func importAsset(_ url: URL, type: PHAssetResourceType, typeIdentifier: String? = nil) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = typeIdentifier
                options.originalFilename = url.lastPathComponent
                PHAssetCreationRequest.forAsset().addResource(
                    with: type,
                    fileURL: url,
                    options: options
                )
            } completionHandler: { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume(returning: ())
                } else {
                    continuation.resume(throwing: WebResourceDownloadError.invalidResponse)
                }
            }
        }
    }

    func loadImage(
        _ url: URL,
        pageURL: URL? = nil,
        webView: WKWebView? = nil,
        frame: WKFrameInfo? = nil,
        forPreview: Bool = false
    ) async throws -> UIImage {
        let temporaryURL = try await temporaryImageFile(url, pageURL: pageURL, webView: webView, frame: frame)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        if forPreview {
            let decoding = Task.detached(priority: .userInitiated) { LocalImagePreview.decode(temporaryURL) }
            let result = await withTaskCancellationHandler { await decoding.value } onCancel: { decoding.cancel() }
            guard let result else { throw WebResourceDownloadError.invalidImage }
            return result
        }
        guard let image = UIImage(contentsOfFile: temporaryURL.path) else {
            throw WebResourceDownloadError.invalidResponse
        }
        return image
    }

    /// Caller owns this original image file and must remove it after preview/sharing.
    func temporaryImageFile(
        _ url: URL, pageURL: URL? = nil, webView: WKWebView? = nil, frame: WKFrameInfo? = nil,
        requestTimeout: TimeInterval? = nil
    ) async throws -> URL {
        let temporaryURL: URL
        if ["data", "blob"].contains(url.scheme?.lowercased() ?? "") {
            guard let webView else { throw WebResourceDownloadError.invalidResponse }
            let value = try await webView.callAsyncJavaScript(#"""
                const response = await fetch(url);
                const blob = await response.blob();
                if (!blob.type.startsWith('image/') || blob.size > 32 * 1024 * 1024) throw new Error('Invalid image');
                return await new Promise((resolve, reject) => {
                    const reader = new FileReader(); reader.onload = () => resolve(reader.result);
                    reader.onerror = reject; reader.readAsDataURL(blob);
                });
                """#, arguments: ["url": url.absoluteString], in: frame, contentWorld: .defaultClient)
            guard let value = value as? String, let comma = value.firstIndex(of: ","),
                  let data = Data(base64Encoded: String(value[value.index(after: comma)...])),
                  data.count <= 32 * 1024 * 1024 else { throw WebResourceDownloadError.invalidImage }
            temporaryURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try data.write(to: temporaryURL, options: .atomic)
        } else {
            (temporaryURL, _) = try await temporaryDownload(url, pageURL: pageURL, webView: webView, timeout: requestTimeout)
        }
        do {
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithURL(temporaryURL as CFURL, nil),
                  CGImageSourceGetCount(source) > 0,
                  let type = CGImageSourceGetType(source) as String?,
                  let suffix = UTType(type)?.preferredFilenameExtension else {
                throw WebResourceDownloadError.invalidImage
            }
            let named = temporaryURL.appendingPathExtension(suffix)
            try FileManager.default.moveItem(at: temporaryURL, to: named)
            return named
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
    }

    static func matchingCookies(
        from cookies: [HTTPCookie],
        for url: URL,
        now: Date = Date()
    ) -> [HTTPCookie] {
        guard let host = url.host?.lowercased() else { return [] }
        let requestPath = url.path.isEmpty ? "/" : url.path
        let isSecureRequest = url.scheme?.lowercased() == "https"

        return cookies.filter { cookie in
            if let expiresDate = cookie.expiresDate, expiresDate <= now {
                return false
            }
            if cookie.isSecure && !isSecureRequest {
                return false
            }

            let rawDomain = cookie.domain.lowercased()
            let domain = rawDomain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let domainMatches = host == domain
                || (rawDomain.hasPrefix(".") && host.hasSuffix(".\(domain)"))
            guard domainMatches else { return false }

            let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
            return requestPath == cookiePath
                || (requestPath.hasPrefix(cookiePath)
                    && (cookiePath.hasSuffix("/")
                        || requestPath.dropFirst(cookiePath.count).first == "/"))
        }
    }

    static func referrerHeader(pageURL: URL, resourceURL: URL, sameOriginOnly: Bool = false) -> String? {
        guard let pageScheme = pageURL.scheme?.lowercased(),
              ["http", "https"].contains(pageScheme),
              let pageHost = pageURL.host?.lowercased(),
              let resourceScheme = resourceURL.scheme?.lowercased(),
              ["http", "https"].contains(resourceScheme),
              let resourceHost = resourceURL.host?.lowercased() else {
            return nil
        }

        if pageScheme == "https" && resourceScheme == "http" {
            return nil
        }

        let isSameOrigin = pageScheme == resourceScheme
            && pageHost == resourceHost
            && (pageURL.port ?? (pageScheme == "https" ? 443 : 80))
                == (resourceURL.port ?? (resourceScheme == "https" ? 443 : 80))
        if isSameOrigin {
            return pageURL.absoluteString
        }
        guard !sameOriginOnly else { return nil }

        var components = URLComponents()
        components.scheme = pageScheme
        components.host = pageHost
        components.port = pageURL.port
        components.path = "/"
        return components.url?.absoluteString
    }

    private func temporaryDownload(
        _ url: URL,
        pageURL: URL?,
        webView: WKWebView?,
        timeout: TimeInterval? = nil
    ) async throws -> (URL, URLResponse) {
        var request = await resourceRequest(url, pageURL: pageURL, webView: webView)
        if let timeout { request.timeoutInterval = timeout }

        let (temporaryURL, response) = try await session.download(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw WebResourceDownloadError.invalidResponse
        }
        return (temporaryURL, response)
    }

    func resourceRequest(_ url: URL, pageURL: URL?, webView: WKWebView?) async -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue(
            webView?.customUserAgent?.isEmpty == false
                ? webView?.customUserAgent
                : AppConstants.mobileWebViewUserAgent,
            forHTTPHeaderField: "User-Agent"
        )
        let omitReferrer = webView.map { WebMediaManifestCache.omitsReferrer(for: url, webView: $0) } ?? false
        if !omitReferrer, let pageURL, let referrer = Self.referrerHeader(pageURL: pageURL, resourceURL: url) {
            request.setValue(referrer, forHTTPHeaderField: "Referer")
        }
        if let webView {
            let cookies = await WebKitCookieAccess.cookies(for: url, in: webView.configuration.websiteDataStore.httpCookieStore)
            for (field, value) in HTTPCookie.requestHeaderFields(with: Self.matchingCookies(from: cookies, for: url)) {
                request.setValue(value, forHTTPHeaderField: field)
            }
        }
        return request
    }

    // Only replay ordinary GET downloads. Blob URLs and form submissions must
    // remain owned by WebKit, which has their body and page-process context.
    static func canDownloadInBackground(_ request: URLRequest?) -> Bool {
        guard let request, let url = request.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              (request.httpMethod ?? "GET").uppercased() == "GET",
              request.httpBody == nil, request.httpBodyStream == nil,
              request.value(forHTTPHeaderField: "Range") == nil else { return false }
        return true
    }

    func backgroundRequest(
        from original: URLRequest, pageURL: URL?, webView: WKWebView?
    ) async -> URLRequest {
        guard let url = original.url else { return original }
        let browserRequest = await resourceRequest(url, pageURL: pageURL, webView: webView)
        var request = original
        for (field, value) in browserRequest.allHTTPHeaderFields ?? [:]
        where request.value(forHTTPHeaderField: field) == nil {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.httpShouldHandleCookies = false
        return request
    }

    func restoredBackgroundRequest(for item: BrowserDownloadItem) async -> URLRequest? {
        guard item.userScriptPolicy == nil, let url = URL(string: item.sourceURLString) else { return nil }
        var request = await resourceRequest(url, pageURL: nil, webView: nil)
        guard Self.canDownloadInBackground(request) else { return nil }
        request.httpShouldHandleCookies = false
        if item.backgroundUsesPersistentCookies == true {
            await addPersistentCookies(to: &request, for: url)
        }
        return request
    }

    private func addPersistentCookies(to request: inout URLRequest, for url: URL) async {
        let cookies = await WebKitCookieAccess.cookies(for: url, in: WKWebsiteDataStore.default().httpCookieStore)
        for (name, value) in HTTPCookie.requestHeaderFields(with: Self.matchingCookies(from: cookies, for: url)) {
            request.setValue(value, forHTTPHeaderField: name)
        }
    }

    func allCookies(in webView: WKWebView) async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    private func photoAuthorizationStatus() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func normalizedFilename(
        _ preferredFilename: String?,
        responseFilename: String?,
        responseMIMEType: String?,
        fallbackBaseName: String,
        sourceURL: URL
    ) -> String {
        let candidates = [preferredFilename, responseFilename, sourceURL.lastPathComponent]
        let candidate = candidates
            .compactMap { $0?.removingPercentEncoding ?? $0 }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? fallbackBaseName
        let inferredExtension = candidates
            .compactMap { $0 }
            .map { ($0 as NSString).pathExtension }
            .first(where: { !$0.isEmpty })
            ?? responseMIMEType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension }

        return DownloadFilenameSanitizer.sanitize(
            candidate,
            fallbackBaseName: fallbackBaseName,
            preferredExtension: inferredExtension
        )
    }
}
