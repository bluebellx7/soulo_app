import AVFoundation
import CryptoKit
import Foundation
import QuartzCore
import WebKit
import UIKit

private struct StreamingUncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
}

enum StreamingMediaDownloadError: LocalizedError {
    case unavailable
    case alreadyInProgress
    case unsupportedManifest
    case sourceHTTPError(Int)
    case invalidChunk
    case missingTrack
    case youtubeVerificationRequired
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return AppLocalization.string("resource_stream_download_unavailable")
        case .alreadyInProgress:
            return AppLocalization.string("downloading")
        case .unsupportedManifest:
            return AppLocalization.string("resource_stream_download_unsupported")
        case .sourceHTTPError(let status):
            let message = AppLocalization.string(status == 404 || status == 410
                ? "resource_stream_download_unavailable" : "resource_download_invalid_response")
            return "\(message) (HTTP \(status))"
        case .invalidChunk:
            return AppLocalization.string("resource_stream_download_invalid_chunk")
        case .missingTrack:
            return AppLocalization.string("resource_stream_download_missing_track")
        case .youtubeVerificationRequired:
            return AppLocalization.string("resource_youtube_download_verification_required")
        case .exportFailed(let message):
            return message.isEmpty
                ? AppLocalization.string("resource_stream_download_export_failed")
                : message
        }
    }
}

private actor StreamingTrackWriter {
    enum Track: String { case video, audio }

    private let videoHandle: FileHandle
    private let audioHandle: FileHandle
    private var nextIndexes: [Track: Int] = [.video: 0, .audio: 0]
    private var byteCounts: [Track: Int64] = [.video: 0, .audio: 0]
    private var isClosed = false

    init(videoURL: URL, audioURL: URL) throws {
        guard FileManager.default.createFile(atPath: videoURL.path, contents: nil),
              FileManager.default.createFile(atPath: audioURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        videoHandle = try FileHandle(forWritingTo: videoURL)
        audioHandle = try FileHandle(forWritingTo: audioURL)
    }

    func append(_ data: Data, to track: Track, index: Int) throws -> (video: Int64, audio: Int64) {
        guard !isClosed, nextIndexes[track] == index else {
            throw StreamingMediaDownloadError.invalidChunk
        }
        try (track == .video ? videoHandle : audioHandle).write(contentsOf: data)
        nextIndexes[track, default: 0] += 1
        byteCounts[track, default: 0] += Int64(data.count)
        return (byteCounts[.video, default: 0], byteCounts[.audio, default: 0])
    }

    func close() throws -> (video: Int64, audio: Int64) {
        if !isClosed {
            try videoHandle.close()
            try audioHandle.close()
            isClosed = true
        }
        return (byteCounts[.video, default: 0], byteCounts[.audio, default: 0])
    }

    func reset() throws {
        guard !isClosed else { throw CancellationError() }
        for handle in [videoHandle, audioHandle] {
            try handle.truncate(atOffset: 0)
            try handle.seek(toOffset: 0)
        }
        nextIndexes = [.video: 0, .audio: 0]
        byteCounts = [.video: 0, .audio: 0]
    }
}

enum VideoDownloadMode: String, Sendable {
    case standard
    case backgroundURLSession

    static let preferenceKey = "video_download_mode"
    static var current: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .standard
    }
}

@MainActor
final class StreamingMediaDownloadService: NSObject, WKScriptMessageHandlerWithReply, @preconcurrency AVAssetDownloadDelegate {
    static let shared = StreamingMediaDownloadService()
    static let messageHandlerName = "souloSABRDownload"
    private static let sabrEngineVersion = 2
    static let hlsSessionIdentifier = "com.dkluge.Soulo.hls-downloads"
    static let urlSessionHLSIdentifier = "com.dkluge.Soulo.hls-downloads.discretionary"
    private static var streamingTemporaryDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloStreamingMedia", isDirectory: true)
    }

    private final class Transfer {
        let identifier: String
        let itemID: UUID
        let destinationURL: URL
        let directoryURL: URL
        let videoURL: URL
        let audioURL: URL
        var writer: StreamingTrackWriter
        weak var webView: WKWebView?
        var expectedVideoBytes: Int64 = 0
        var expectedAudioBytes: Int64 = 0
        var failureMessage = ""
        var isCanceled = false
        var isPaused = false
        var isFinalizing = false
        var exporter: AVAssetExportSession?
        var playbackDownload: YouTubePlaybackDownload?
        var isUsingPlaybackDownload = false
        var pendingChunkReplies: [(Any?, String?) -> Void] = []

        init(
            identifier: String,
            itemID: UUID,
            destinationURL: URL,
            directoryURL: URL,
            videoURL: URL,
            audioURL: URL,
            writer: StreamingTrackWriter,
            webView: WKWebView
        ) {
            self.identifier = identifier
            self.itemID = itemID
            self.destinationURL = destinationURL
            self.directoryURL = directoryURL
            self.videoURL = videoURL
            self.audioURL = audioURL
            self.writer = writer
            self.webView = webView
        }
    }

    private final class HLSTransfer {
        let itemID: UUID
        let mode: VideoDownloadMode
        let sourceURL: URL?
        let destinationURL: URL
        let stagingDirectoryURL: URL
        let continuation: CheckedContinuation<URL, Error>?
        var downloadedAssetURL: URL?
        var isCanceled = false
        var requestContext: VideoPlaybackRequestContext?
        var keyLoader: HLSKeyResourceLoader?
        var playbackAsset: AVURLAsset?
        var finalizationTask: Task<Void, Never>?
        var deferMP4 = false
        var backgroundAssertion: BackgroundTaskLease?
        var loadedFraction: Double = 0
        var receivedBytes: Int64?
        var progressObservation: NSKeyValueObservation?
        var byteSampleTime: TimeInterval = 0
        var byteSampleTask: Task<Void, Never>?

        init(
            itemID: UUID,
            sourceURL: URL?,
            destinationURL: URL,
            stagingDirectoryURL: URL,
            continuation: CheckedContinuation<URL, Error>?,
            mode: VideoDownloadMode,
            requestContext: VideoPlaybackRequestContext? = nil
        ) {
            self.itemID = itemID
            self.mode = mode
            self.sourceURL = sourceURL
            self.destinationURL = destinationURL
            self.stagingDirectoryURL = stagingDirectoryURL
            self.continuation = continuation
            self.requestContext = requestContext
        }
    }

    private var transfers: [String: Transfer] = [:]
    private var identifiersByItemID: [UUID: String] = [:]
    private var hlsTransfers: [UUID: HLSTransfer] = [:]
    private var cancelObserver: NSObjectProtocol?
    private let directSession: URLSession
    nonisolated static let nativeFetchBridgeScript = #"""
    (() => {
        if (window.__souloNativeFetchBridgeInstalled) return;
        const originalFetch = window.fetch.bind(window);

        function encodeBase64(bytes) {
            let binary = '';
            for (let offset = 0; offset < bytes.length; offset += 32768) {
                const part = bytes.subarray(offset, Math.min(offset + 32768, bytes.length));
                binary += String.fromCharCode.apply(null, Array.from(part));
            }
            return btoa(binary);
        }

        function decodeBase64(value) {
            const binary = atob(String(value || ''));
            const bytes = new Uint8Array(binary.length);
            for (let index = 0; index < binary.length; index += 1) {
                bytes[index] = binary.charCodeAt(index);
            }
            return bytes;
        }

        async function bodyBase64(body) {
            if (body == null) return '';
            if (typeof body === 'string') return encodeBase64(new TextEncoder().encode(body));
            if (body instanceof URLSearchParams) {
                return encodeBase64(new TextEncoder().encode(body.toString()));
            }
            if (body instanceof ArrayBuffer) return encodeBase64(new Uint8Array(body));
            if (ArrayBuffer.isView(body)) {
                return encodeBase64(new Uint8Array(body.buffer, body.byteOffset, body.byteLength));
            }
            if (body instanceof Blob) return encodeBase64(new Uint8Array(await body.arrayBuffer()));
            throw new TypeError('Unsupported native fetch request body');
        }

        window.__souloNativeFetch = async function(input, init) {
            const urlValue = input instanceof Request ? input.url : String(input);
            let parsedURL;
            try { parsedURL = new URL(urlValue, location.href); } catch (_) {
                return originalFetch(input, init);
            }
            const host = parsedURL.hostname.toLowerCase();
            const isBotGuard = host === 'jnn-pa.googleapis.com';
            const isGoogleVideoSABR = (host === 'googlevideo.com' || host.endsWith('.googlevideo.com'))
                && parsedURL.searchParams.get('sabr') === '1';
            if (parsedURL.protocol !== 'https:' || (!isBotGuard && !isGoogleVideoSABR)) {
                return originalFetch(input, init);
            }

            // Keep media requests in the page's WebKit network session. The
            // active SABR URL can be bound to the player session and return
            // 403 when replayed by a separate URLSession.
            if (isGoogleVideoSABR) {
                const pageInit = Object.assign({}, init || {});
                if (!pageInit.credentials) pageInit.credentials = 'include';
                return originalFetch(input, pageInit);
            }

            const handler = window.webkit?.messageHandlers?.souloSABRDownload;
            if (!handler) return originalFetch(input, init);

            const headers = {};
            if (input instanceof Request) {
                input.headers.forEach((value, key) => { headers[key] = value; });
            }
            new Headers(init?.headers || {}).forEach((value, key) => { headers[key] = value; });
            const body = init && Object.prototype.hasOwnProperty.call(init, 'body')
                ? init.body
                : null;
            const payload = await Promise.resolve(handler.postMessage({
                type: 'networkRequest',
                url: parsedURL.href,
                method: String(init?.method || (input instanceof Request ? input.method : 'GET')),
                headers,
                bodyBase64: await bodyBase64(body),
                pageURL: location.href
            }));
            return new Response(decodeBase64(payload.bodyBase64), {
                status: Number(payload.status || 500),
                statusText: String(payload.statusText || ''),
                headers: payload.headers || {}
            });
        };
        window.__souloNativeFetchBridgeInstalled = true;
    })();
    """#
    private var finishedHLSEvents = Set<String>()
    private var hlsBackgroundCompletionHandlers: [String: () -> Void] = [:]
    var hasPendingHLSFinalization: Bool { hlsTransfers.values.contains { $0.finalizationTask != nil } }
    func pendingTasksForStorageCleanup() async -> Bool {
        let tasks = await nativeHLSTasks()
        return !transfers.isEmpty || !hlsTransfers.isEmpty || !AuthenticatedHLSDownloadService.shared.activeIDs.isEmpty
            || tasks.contains(where: { $0.task.state != .completed })
    }
    func cancelTasksForStorageCleanup() async {
        cancelAll()
        for (_, task) in await nativeHLSTasks() { task.cancel() }
    }

    func handleHLSBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        hlsBackgroundCompletionHandlers[identifier] = completion
        finishHLSEventsIfPossible()
    }

    private lazy var hlsSession = makeHLSSession(identifier: Self.hlsSessionIdentifier)
    private lazy var urlSessionHLS = makeHLSSession(identifier: Self.urlSessionHLSIdentifier)

    // Retain the old session identifier so the OS can reconnect existing tasks.
    // The mode controls the output format, not whether a user's tap may be
    // deferred until the device is charging.
    private func makeHLSSession(identifier: String) -> AVAssetDownloadURLSession {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.waitsForConnectivity = true
        return AVAssetDownloadURLSession(
            configuration: configuration,
            assetDownloadDelegate: self,
            delegateQueue: .main
        )
    }

    private func nativeHLSTasks() async -> [(mode: VideoDownloadMode, task: URLSessionTask)] {
        let standard = await hlsSession.allTasks
        let background = await urlSessionHLS.allTasks
        return standard.map { (.standard, $0) } + background.map { (.backgroundURLSession, $0) }
    }

    private static let immediatePrefix = "immediate:"

    private static func downloadID(_ task: URLSessionTask) -> UUID? {
        guard let value = task.taskDescription else { return nil }
        return UUID(uuidString: value.hasPrefix(immediatePrefix) ? String(value.dropFirst(immediatePrefix.count)) : value)
    }

    private func nativeHLSTask(for id: UUID) async -> URLSessionTask? {
        guard let transfer = hlsTransfers[id] else {
            return await nativeHLSTasks().first { Self.downloadID($0.task) == id }?.task
        }
        let session = transfer.mode == .standard ? hlsSession : urlSessionHLS
        return await session.allTasks.first { Self.downloadID($0) == id }
    }

    static func canRescheduleLegacyHLS(_ item: BrowserDownloadItem, taskDescription: String?,
                                       received: Int64, fraction: Double) -> Bool {
        item.transport == .hls && item.status == .inProgress && item.hlsUsesPersistentCookies == true
            && item.startedInPrivateBrowsing != true && taskDescription == item.id.uuidString
            && item.receivedBytes == 0 && item.progress == 0 && received <= 0 && fraction == 0
    }

    /// iOS 27 reports AVAssetDownloadTask progress with its own Live Activity.
    var nativeHLSLiveActivityIDs: Set<UUID> {
        Set(hlsTransfers.keys)
    }

    private override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = true
        directSession = URLSession(configuration: configuration)
        super.init()
        try? FileManager.default.removeItem(at: Self.streamingTemporaryDirectory)
        try? FileManager.default.createDirectory(
            at: Self.streamingTemporaryDirectory,
            withIntermediateDirectories: true
        )
        cancelObserver = NotificationCenter.default.addObserver(
            forName: .cancelActiveDownloads,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.cancelAll() }
        }
        Task { @MainActor in
            await restoreNativeHLSDownloads(nativeHLSTasks())
        }
    }

    private func restoreNativeHLSTransfer(for task: URLSessionTask, mode: VideoDownloadMode) -> HLSTransfer? {
        guard let itemID = Self.downloadID(task) else { return nil }
        if let transfer = hlsTransfers[itemID] { return transfer }
        guard let item = DownloadManagerService.shared.downloads.first(where: {
            $0.id == itemID && $0.transport == .hls && ($0.status == .inProgress || $0.status == .paused)
        }) else { return nil }

        let stagingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloHLSDownloads", isDirectory: true)
            .appendingPathComponent(itemID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let transfer = HLSTransfer(itemID: itemID, sourceURL: URL(string: item.sourceURLString),
            destinationURL: item.localURL, stagingDirectoryURL: stagingDirectory,
            continuation: nil, mode: mode)
        transfer.loadedFraction = item.progress
        if item.receivedBytes > 0 { transfer.receivedBytes = item.receivedBytes }
        hlsTransfers[itemID] = transfer
        return transfer
    }

    private func restoreNativeHLSDownloads(_ tasks: [(mode: VideoDownloadMode, task: URLSessionTask)]) async {
        let activeIDs = Set(tasks.compactMap { Self.downloadID($0.task) })
        let manager = DownloadManagerService.shared
        for (mode, task) in tasks {
            guard let assetTask = task as? AVAssetDownloadTask,
                  let transfer = restoreNativeHLSTransfer(for: task, mode: mode),
                  let item = manager.downloads.first(where: { $0.id == transfer.itemID }),
                  !transfer.isCanceled, transfer.finalizationTask == nil else { continue }
            let itemID = item.id
            var activeTask = assetTask
            // Restored AVFoundation tasks on iOS 18 can return a nil
            // NSURL through the nonnull AVURLAsset.URL getter.
            if transfer.playbackAsset == nil, let sourceURL = transfer.sourceURL, sourceURL.scheme != nil {
                let resource = WebMediaResource(kind: .video, url: sourceURL,
                                                title: item.fileName, posterURL: nil, delivery: .hls)
                // Never borrow regular browsing cookies for private or
                // legacy downloads whose browsing context is unknown.
                let store = item.hlsUsesPersistentCookies == true
                    ? WKWebsiteDataStore.default().httpCookieStore : nil
                let options = await WebResourceMediaService.networkAssetOptions(for: resource, cookieStore: store)
                guard self.hlsTransfers[itemID] === transfer,
                      !transfer.isCanceled, transfer.finalizationTask == nil else { continue }
                let context = VideoPlaybackRequestContext(
                    url: resource.url, referrer: nil,
                    userAgent: options[AVURLAssetHTTPUserAgentKey] as? String ?? AppConstants.mobileWebViewUserAgent,
                    cookies: options[AVURLAssetHTTPCookiesKey] as? [HTTPCookie] ?? [])
                let loader = HLSKeyResourceLoader(context: context)
                var downloadAsset = assetTask.perform(#selector(getter: AVAssetDownloadTask.urlAsset))?
                    .takeUnretainedValue() as? AVURLAsset
                let restoredURL = downloadAsset?.perform(#selector(getter: AVURLAsset.url))?
                    .takeUnretainedValue() as? URL
                // A queued task may retain the original discretionary policy
                // after an update. Replace it once, only before it has data.
                if mode == .backgroundURLSession, UIApplication.shared.applicationState != .background,
                   transfer.continuation == nil, transfer.downloadedAssetURL == nil,
                   transfer.loadedFraction == 0, (transfer.receivedBytes ?? 0) == 0,
                   task.state == .running || task.state == .suspended,
                   let current = manager.downloads.first(where: { $0.id == itemID }),
                   Self.canRescheduleLegacyHLS(current, taskDescription: task.taskDescription,
                       received: task.countOfBytesReceived, fraction: task.progress.fractionCompleted) {
                    let asset = AVURLAsset(url: sourceURL, options: options)
                    asset.resourceLoader.setDelegate(loader, queue: .main)
                    if let replacement = urlSessionHLS.makeAssetDownloadTask(asset: asset,
                        assetTitle: item.fileName, assetArtworkData: nil, options: nil) {
                        replacement.taskDescription = Self.immediatePrefix + itemID.uuidString
                        replacement.urlAsset.resourceLoader.setDelegate(loader, queue: .main)
                        // Detach old callbacks before cancellation. The list
                        // entry and its original destination remain unchanged.
                        task.taskDescription = nil
                        task.cancel()
                        activeTask = replacement
                        downloadAsset = asset
                    }
                }
                let playback = (activeTask !== assetTask || restoredURL == sourceURL ? downloadAsset : nil)
                    ?? AVURLAsset(url: sourceURL, options: options)
                playback.resourceLoader.setDelegate(loader, queue: .main)
                transfer.requestContext = context
                transfer.keyLoader = loader
                transfer.playbackAsset = playback
                manager.registerPlaybackSource(id: itemID, asset: playback,
                                               persistPosition: false, downloadAsset: downloadAsset,
                                               resourceLease: loader)
                self.prepareHLSCachePlayback(transfer)
                self.observeHLSProgress(of: activeTask, transfer: transfer)
            }
            if manager.downloads.first(where: { $0.id == itemID })?.status == .inProgress,
               activeTask.state == .suspended {
                activeTask.resume()
            }
        }
        let runningIDs = activeIDs.union(hlsTransfers.keys).union(AuthenticatedHLSDownloadService.shared.activeIDs)
        manager.reconcileHLSDownloads(activeIDs: runningIDs)
    }

    func downloadYouTubeVideo(
        resource: WebMediaResource,
        preferredFilename: String?,
        webView: WKWebView,
        retryingID: UUID? = nil,
        loadPlaybackPage: YouTubePlaybackDownload.PageLoader = { view, url in view.load(URLRequest(url: url)) }
    ) async throws -> URL {
        guard resource.kind == .video,
              resource.delivery == .youtubeSABR,
              let currentPage = webView.url else {
            throw StreamingMediaDownloadError.unavailable
        }
        // YouTube result links update the live URL without replacing the frame.
        // WKFrameInfo can still refer to /results while the player is on /watch.
        let currentVideoPage = WebResourceMediaService.youtubeCanonicalURL(for: currentPage)
        let resourceVideoPage = WebResourceMediaService.youtubeCanonicalURL(for: resource.url)
        // A search preview keeps /results as its live URL. Only a video with
        // a watch URL from its player response can be downloaded in that case.
        let collectionPage = currentVideoPage == nil && WebResourceMediaService.isYouTubeCollectionPage(currentPage)
            ? currentPage : nil
        guard let sourceURL = currentVideoPage ?? collectionPage.flatMap({ _ in resourceVideoPage }),
              let videoID = WebResourceMediaService.youtubeVideoID(for: sourceURL),
              resourceVideoPage == nil || resourceVideoPage == sourceURL else {
            throw StreamingMediaDownloadError.unavailable
        }

        let filename = Self.videoFilename(
            preferredFilename ?? resource.suggestedFilename,
            fallback: resource.title
        )
        let manager = DownloadManagerService.shared
        let sourceWindow = webView.window
        guard manager.activeDownload(for: sourceURL) == nil else {
            throw StreamingMediaDownloadError.alreadyInProgress
        }
        if let retryingID { try manager.replaceFailedRecord(retryingID, for: sourceURL) }
        else { manager.removeFailedDownloads(for: sourceURL) }
        let (item, destinationURL) = manager.beginDownload(
            suggestedFilename: filename,
            sourceURL: sourceURL,
            transport: .streaming,
            originatingPageURL: sourceURL,
            startedInPrivateBrowsing: !webView.configuration.websiteDataStore.isPersistent
        )
        let sourceWebView = webView as? AccessibleWebView
        sourceWebView?.activePageDownloadIDs.insert(item.id)
        defer { sourceWebView?.activePageDownloadIDs.remove(item.id) }

        let identifier = UUID().uuidString
        let directoryURL = Self.streamingTemporaryDirectory
            .appendingPathComponent(identifier, isDirectory: true)
        let videoURL = directoryURL.appendingPathComponent("video.mp4")
        let audioURL = directoryURL.appendingPathComponent("audio.m4a")

        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
            let writer = try StreamingTrackWriter(videoURL: videoURL, audioURL: audioURL)
            let transfer = Transfer(
                identifier: identifier,
                itemID: item.id,
                destinationURL: destinationURL,
                directoryURL: directoryURL,
                videoURL: videoURL,
                audioURL: audioURL,
                writer: writer,
                webView: webView
            )
            transfers[identifier] = transfer
            identifiersByItemID[item.id] = identifier

            let playerResponseJSON = try await prepareYouTubePlayerContext(
                in: webView, videoID: videoID, collectionPage: collectionPage
            )
            let stagedMovie = directoryURL.appendingPathComponent("merged.mp4")
            let advertisedDuration = Self.youtubeVODDuration(playerResponseJSON)
            do {
                try await installEngineIfNeeded(in: webView)
                let engineResult = try await webView.callAsyncJavaScript(
                    "return await window.__souloSABRDownload(configuration);",
                    arguments: [
                        "configuration": [
                            "downloadID": identifier,
                            "videoQuality": "720p",
                            "playerResponseJSON": playerResponseJSON
                        ]
                    ],
                    in: nil,
                    contentWorld: .page
                )
                let reported = ((engineResult as? [String: Any])?["durationSeconds"] as? NSNumber)?.doubleValue
                let duration = reported.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? advertisedDuration
                try await finalizeYouTube(transfer, duration: duration, stagedMovie: stagedMovie)
            } catch {
                guard Self.canRetryUsingYouTubePlayback(error),
                      let duration = advertisedDuration,
                      let window = sourceWindow ?? webView.window,
                      !Task.isCancelled, !transfer.isCanceled,
                      webView.url == currentPage || webView.url.flatMap(WebResourceMediaService.youtubeVideoID(for:)) == videoID else {
                    throw error
                }
                // A stream can finish normally yet contain only a prefix of one
                // track. Retry once using the page player, never combine attempts.
                let durationSeconds = try await downloadFromYouTubePlayback(transfer, pageURL: sourceURL,
                    duration: duration, source: webView, window: window, loadPage: loadPlaybackPage)
                try await finalizeYouTube(transfer, duration: durationSeconds, stagedMovie: stagedMovie)
            }

            try Task.checkCancellation()
            guard !transfer.isCanceled else { throw CancellationError() }
            try FileManager.default.moveItem(at: stagedMovie, to: destinationURL)
            manager.markFinished(id: item.id)
            finish(transfer)
            return destinationURL
        } catch {
            let surfacedError = Self.surfacedStreamingError(error)
            if error is CancellationError || transfers[identifier]?.isCanceled == true { manager.markCanceled(id: item.id) }
            else { manager.markFailed(id: item.id, error: surfacedError, includingPaused: true) }
            if let transfer = transfers[identifier] {
                _ = try? await transfer.writer.close()
                finish(transfer)
            } else {
                try? FileManager.default.removeItem(at: directoryURL)
            }
            throw surfacedError
        }
    }

    private func finalizeYouTube(_ transfer: Transfer, duration: Double?, stagedMovie: URL) async throws {
        try Task.checkCancellation()
        guard !transfer.isCanceled else { throw CancellationError() }
        if !transfer.failureMessage.isEmpty {
            throw StreamingMediaDownloadError.exportFailed(transfer.failureMessage)
        }
        transfer.isFinalizing = true
        let manager = DownloadManagerService.shared
        if transfer.isPaused {
            transfer.isPaused = false
            manager.markResumed(id: transfer.itemID)
        }
        let counts = try await transfer.writer.close()
        guard counts.video > 0, counts.audio > 0 else { throw StreamingMediaDownloadError.missingTrack }
        let completed = SafeNumericValue.byteCountTotal([counts.video, counts.audio]) ?? .max
        let expected = SafeNumericValue.byteCountTotal(
            [transfer.expectedVideoBytes, transfer.expectedAudioBytes], requirePositive: true) ?? -1
        manager.updateProgress(id: transfer.itemID, completed: completed, total: max(completed, expected))
        try await muxYouTube(videoURL: transfer.videoURL, audioURL: transfer.audioURL, destinationURL: stagedMovie,
                             duration: duration) { transfer.exporter = $0 }
        if transfer.isUsingPlaybackDownload, let duration {
            let savedDuration = try await AVURLAsset(url: stagedMovie).load(.duration).seconds
            guard YouTubePlaybackDownload.hasCompleteCoverage(duration: duration, covered: savedDuration) else {
                throw StreamingMediaDownloadError.missingTrack
            }
        }
    }

    private func downloadFromYouTubePlayback(_ transfer: Transfer, pageURL: URL,
                                             duration: Double, source: WKWebView, window: UIWindow,
                                             loadPage: YouTubePlaybackDownload.PageLoader) async throws -> Double {
        transfer.isUsingPlaybackDownload = true
        transfer.failureMessage = ""
        transfer.expectedVideoBytes = 0
        transfer.expectedAudioBytes = 0
        if transfer.isFinalizing {
            // The first pair was already closed for validation. Recreate both
            // tracks inside the same private staging directory, starting at zero.
            transfer.exporter = nil
            transfer.writer = try StreamingTrackWriter(videoURL: transfer.videoURL, audioURL: transfer.audioURL)
            transfer.isFinalizing = false
        } else {
            try await transfer.writer.reset()
        }
        guard !transfer.isCanceled else { throw CancellationError() }
        let manager = DownloadManagerService.shared
        manager.updateProgress(id: transfer.itemID, completed: 0, total: 0)
        var received: Int64 = 0
        let capture = try YouTubePlaybackDownload(source: source, pageURL: pageURL, duration: duration) {
            name, index, bytes in
            guard let track = StreamingTrackWriter.Track(rawValue: name), !transfer.isCanceled else {
                throw CancellationError()
            }
            let totals = try await transfer.writer.append(bytes, to: track, index: index)
            received = SafeNumericValue.byteCountTotal([totals.video, totals.audio]) ?? .max
        } restart: {
            try await transfer.writer.reset()
            guard !transfer.isCanceled else { throw CancellationError() }
            received = 0
            manager.updateProgress(id: transfer.itemID, completed: 0, total: 0)
        } progress: { fraction in
            guard fraction > 0, received > 0 else { return }
            let estimate = Int64(exactly: (Double(received) / fraction).rounded(.up)) ?? .max
            manager.updateProgress(id: transfer.itemID, completed: received, total: estimate)
        }
        transfer.playbackDownload = capture
        manager.setForegroundRequired(true, for: transfer.itemID)
        defer {
            manager.setForegroundRequired(false, for: transfer.itemID)
            transfer.playbackDownload = nil
        }
        capture.setPaused(transfer.isPaused)
        return try await capture.collect(in: window, loadPage: loadPage)
    }

    private static func youtubeVODDuration(_ response: String) -> Double? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any],
              let details = object["videoDetails"] as? [String: Any], details["isLive"] as? Bool != true,
              let raw = details["lengthSeconds"] as? String, let duration = Double(raw),
              duration.isFinite, duration > 0 else { return nil }
        return duration
    }

    func downloadSeparatedTracks(
        resource: WebMediaResource,
        audioURL: URL,
        preferredFilename: String?,
        pageURL: URL?,
        webView: WKWebView,
        originatingPageURL: URL? = nil,
        retryingID: UUID? = nil
    ) async throws -> URL {
        let origin = originatingPageURL ?? WebVideoHistoryEntry.webURL(webView.url) ?? pageURL ?? resource.sourcePageURL
        let filename = Self.videoFilename(
            preferredFilename ?? resource.suggestedFilename,
            fallback: resource.title
        )
        let service = SeparatedMediaDownloadService.shared
        await service.prepare()
        let manager = DownloadManagerService.shared
        try manager.replaceFailedRecord(retryingID, for: resource.url)
        let (item, _) = manager.beginDownload(
            suggestedFilename: filename, sourceURL: resource.url, transport: .separated,
            originatingPageURL: origin,
            startedInPrivateBrowsing: !webView.configuration.websiteDataStore.isPersistent
        )
        do {
            let videoRequest = await WebResourceDownloadService.shared.resourceRequest(
                resource.url, pageURL: pageURL, webView: webView
            )
            let audioRequest = await WebResourceDownloadService.shared.resourceRequest(
                audioURL, pageURL: pageURL, webView: webView
            )
            return try await service.start(item: item, videoRequest: videoRequest, audioRequest: audioRequest)
        } catch {
            if manager.downloads.first(where: { $0.id == item.id })?.status == .inProgress {
                manager.markFailed(id: item.id, error: error)
            }
            throw error
        }
    }

    func downloadHLS(
        resource: WebMediaResource,
        preferredFilename: String?,
        pageURL: URL?,
        webView: WKWebView,
        originatingPageURL: URL? = nil,
        transferURL: URL? = nil,
        retryingID: UUID? = nil
    ) async throws -> URL {
        let origin = originatingPageURL ?? WebVideoHistoryEntry.webURL(webView.url) ?? pageURL ?? resource.sourcePageURL
        let mode = VideoDownloadMode.current
        guard resource.kind == .video, resource.delivery == .hls else {
            throw StreamingMediaDownloadError.unavailable
        }
        let manager = DownloadManagerService.shared
        guard manager.activeDownload(for: resource.url) == nil else {
            throw StreamingMediaDownloadError.alreadyInProgress
        }
        let filename = Self.videoFilename(
            preferredFilename ?? resource.suggestedFilename,
            fallback: resource.title
        )
        if let transferURL {
            let replacement = WebMediaResource(kind: resource.kind, url: transferURL, title: resource.title,
                posterURL: resource.posterURL, delivery: .hls, sourcePageURL: resource.sourcePageURL)
            return try await AuthenticatedHLSDownloadService.shared.download(resource: replacement, preferredName: filename,
                pageURL: pageURL, webView: webView, sourceURL: resource.url, originatingPageURL: origin, mode: mode, retryingID: retryingID)
        }
        let options = await WebResourceMediaService.networkAssetOptions(for: resource, webView: webView)
        let scopedUserAgent = options[AVURLAssetHTTPUserAgentKey] as? String
        let prefersSegments = await HLSPlaybackBridge.prefersSegmentDownload(resource: resource, webView: webView)
        if prefersSegments || (options[AVURLAssetHTTPCookiesKey] as? [HTTPCookie])?.isEmpty == false
            || scopedUserAgent.map({ $0 != AppConstants.mobileWebViewUserAgent }) == true {
            return try await AuthenticatedHLSDownloadService.shared.download(resource: resource, preferredName: filename,
                pageURL: pageURL, webView: webView, originatingPageURL: origin, mode: mode, retryingID: retryingID)
        }
        guard manager.activeDownload(for: resource.url) == nil else {
            throw StreamingMediaDownloadError.alreadyInProgress
        }
        try manager.replaceFailedRecord(retryingID, for: resource.url)
        let (item, destinationURL) = manager.beginDownload(
            suggestedFilename: filename,
            sourceURL: resource.url,
            transport: .hls,
            hlsUsesPersistentCookies: webView.configuration.websiteDataStore.isPersistent,
            originatingPageURL: origin,
            startedInPrivateBrowsing: !webView.configuration.websiteDataStore.isPersistent
        )
        let asset = AVURLAsset(url: resource.url, options: options)
        let requestContext = VideoPlaybackRequestContext(
            url: resource.url, referrer: resource.sourcePageURL ?? pageURL,
            userAgent: options[AVURLAssetHTTPUserAgentKey] as? String ?? AppConstants.mobileWebViewUserAgent,
            cookies: options[AVURLAssetHTTPCookiesKey] as? [HTTPCookie] ?? [],
            manifests: WebMediaManifestCache.snapshot(webView: webView),
            omitsReferrer: WebMediaManifestCache.omitsReferrer(for: resource.url, webView: webView))
        let keyLoader = HLSKeyResourceLoader(context: requestContext)
        asset.resourceLoader.setDelegate(keyLoader, queue: .main)
        guard let initialStatus = manager.downloads.first(where: { $0.id == item.id })?.status,
              initialStatus == .inProgress || initialStatus == .paused else {
            throw CancellationError()
        }
        let stagingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SouloHLSDownloads", isDirectory: true)
            .appendingPathComponent(item.id.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        } catch {
            manager.markFailed(id: item.id, error: error)
            throw error
        }

        let session = mode == .standard ? hlsSession : urlSessionHLS
        return try await withCheckedThrowingContinuation { continuation in
            guard let task = session.makeAssetDownloadTask(asset: asset,
                assetTitle: resource.title.isEmpty ? filename : resource.title,
                assetArtworkData: nil, options: nil) else {
                manager.markFailed(id: item.id, error: StreamingMediaDownloadError.unavailable)
                try? FileManager.default.removeItem(at: stagingDirectory)
                continuation.resume(throwing: StreamingMediaDownloadError.unavailable)
                return
            }
            task.taskDescription = (mode == .backgroundURLSession ? Self.immediatePrefix : "") + item.id.uuidString
            task.urlAsset.resourceLoader.setDelegate(keyLoader, queue: .main)
            // The player and download use the original asset so AVFoundation
            // can reuse the completed segments of the same variant.
            manager.registerPlaybackSource(id: item.id, asset: asset, pageURL: pageURL,
                                           webView: webView, downloadAsset: asset, resourceLease: keyLoader)
            let transfer = HLSTransfer(
                itemID: item.id,
                sourceURL: resource.url,
                destinationURL: destinationURL,
                stagingDirectoryURL: stagingDirectory,
                continuation: continuation,
                mode: mode,
                requestContext: requestContext
            )
            transfer.keyLoader = keyLoader
            transfer.playbackAsset = asset
            hlsTransfers[item.id] = transfer
            prepareHLSCachePlayback(transfer)
            observeHLSProgress(of: task, transfer: transfer)
            if initialStatus == .inProgress { task.resume() }
        }
    }

    private func prepareHLSCachePlayback(_ transfer: HLSTransfer) {
        DownloadManagerService.shared.setCachedPlaybackPreparation(for: transfer.itemID) { [weak transfer] in
            guard let transfer, transfer.loadedFraction > 0, let destination = transfer.downloadedAssetURL,
                  let context = transfer.requestContext,
                  let package = try? OfflineHLSReference.canonicalPackageURL(for: destination)
            else { return nil }
            return await HLSPlaybackBridge.assetUsingDownloadCache(context: context, package: package)
        }
    }

    func cancel(itemID: UUID) {
        if AuthenticatedHLSDownloadService.shared.owns(itemID) { AuthenticatedHLSDownloadService.shared.cancel(itemID); return }
        if let identifier = identifiersByItemID[itemID],
           let transfer = transfers[identifier] {
            cancel(transfer)
            return
        }
        cancelHLSTransfer(itemID: itemID)
    }

    func pause(itemID: UUID) {
        if AuthenticatedHLSDownloadService.shared.owns(itemID) { AuthenticatedHLSDownloadService.shared.pause(itemID); return }
        guard hlsTransfers[itemID]?.finalizationTask == nil else { return }
        if let identifier = identifiersByItemID[itemID],
           let transfer = transfers[identifier] {
            guard !transfer.isCanceled, !transfer.isPaused, !transfer.isFinalizing else { return }
            transfer.isPaused = true
            transfer.playbackDownload?.setPaused(true)
            DownloadManagerService.shared.markPaused(id: itemID)
            return
        }
        guard DownloadManagerService.shared.downloads.first(where: { $0.id == itemID })?.status == .inProgress else {
            return
        }
        DownloadManagerService.shared.markPaused(id: itemID)
        Task {
            guard let task = await nativeHLSTask(for: itemID),
                  DownloadManagerService.shared.downloads.first(where: { $0.id == itemID })?.status == .paused else { return }
            task.suspend()
        }
    }

    func resume(itemID: UUID) {
        if AuthenticatedHLSDownloadService.shared.owns(itemID) { AuthenticatedHLSDownloadService.shared.resume(itemID); return }
        if let identifier = identifiersByItemID[itemID],
           let transfer = transfers[identifier],
           !transfer.isCanceled,
           transfer.isPaused {
            transfer.isPaused = false
            transfer.playbackDownload?.setPaused(false)
            DownloadManagerService.shared.markResumed(id: itemID)
            let pendingReplies = transfer.pendingChunkReplies
            transfer.pendingChunkReplies.removeAll()
            pendingReplies.forEach { $0(["resumed": true], nil) }
            return
        }
        guard DownloadManagerService.shared.downloads.first(where: { $0.id == itemID })?.status == .paused else {
            return
        }
        DownloadManagerService.shared.markResumed(id: itemID)
        guard DownloadManagerService.shared.downloads.first(where: { $0.id == itemID })?.status == .inProgress else {
            return
        }
        Task {
            guard let task = await nativeHLSTask(for: itemID),
                  DownloadManagerService.shared.downloads.first(where: { $0.id == itemID })?.status == .inProgress else { return }
            task.resume()
        }
    }

    func cancelAll() {
        AuthenticatedHLSDownloadService.shared.cancelAll()
        Array(transfers.values).forEach(cancel)
        Array(hlsTransfers.values.map(\.itemID)).forEach(cancelHLSTransfer)
    }

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded loadedTimeRanges: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        let loaded = loadedTimeRanges.reduce(0.0) {
            $0 + $1.timeRangeValue.duration.seconds
        }
        let expected = timeRangeExpectedToLoad.duration.seconds
        guard loaded.isFinite, expected.isFinite, expected > 0 else { return }
        publishHLSProgress(loaded / expected, for: assetDownloadTask)
    }

    private func observeHLSProgress(of task: AVAssetDownloadTask, transfer: HLSTransfer) {
        transfer.progressObservation = task.progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self, weak task] progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                guard let self, let task else { return }
                self.publishHLSProgress(fraction, for: task)
            }
        }
    }

    private func publishHLSProgress(_ fraction: Double, for task: AVAssetDownloadTask) {
        guard let id = Self.downloadID(task),
              let transfer = hlsTransfers[id], !transfer.isCanceled, transfer.finalizationTask == nil else { return }
        if fraction.isFinite { transfer.loadedFraction = max(transfer.loadedFraction, min(fraction, 1)) }
        let received = task.countOfBytesReceived
        if received > 0 { transfer.receivedBytes = max(transfer.receivedBytes ?? 0, received) }
        DownloadManagerService.shared.updateHLSProgress(id: transfer.itemID,
            fraction: transfer.loadedFraction, receivedBytes: transfer.receivedBytes)
        // Some AVAssetDownloadURLSession implementations expose only time.
        // Sample the actual saved package off the main actor, at most once/sec.
        let now = ProcessInfo.processInfo.systemUptime
        guard received <= 0, transfer.byteSampleTask == nil,
              now - transfer.byteSampleTime >= 1, let location = transfer.downloadedAssetURL else { return }
        transfer.byteSampleTime = now
        transfer.byteSampleTask = Task { @MainActor [weak self] in
            defer { transfer.byteSampleTask = nil }
            let work = Task.detached(priority: .utility) { FileStorageSize.bytes(at: location) }
            let bytes = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, self?.hlsTransfers[id] === transfer,
                  !transfer.isCanceled, let bytes else { return }
            transfer.receivedBytes = max(transfer.receivedBytes ?? 0, bytes)
            DownloadManagerService.shared.updateHLSProgress(id: transfer.itemID,
                fraction: transfer.loadedFraction, receivedBytes: transfer.receivedBytes)
        }
    }

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        willDownloadTo location: URL
    ) {
        let mode: VideoDownloadMode = session.configuration.identifier == Self.urlSessionHLSIdentifier ? .backgroundURLSession : .standard
        restoreNativeHLSTransfer(for: assetDownloadTask, mode: mode)?.downloadedAssetURL = location
    }

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let mode: VideoDownloadMode = session.configuration.identifier == Self.urlSessionHLSIdentifier ? .backgroundURLSession : .standard
        guard let transfer = restoreNativeHLSTransfer(for: assetDownloadTask, mode: mode) else { return }
        // AVAssetDownloadURLSession owns this package. Moving it breaks offline playback.
        transfer.downloadedAssetURL = location
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let mode: VideoDownloadMode = session.configuration.identifier == Self.urlSessionHLSIdentifier ? .backgroundURLSession : .standard
        guard task is AVAssetDownloadTask,
              let transfer = restoreNativeHLSTransfer(for: task, mode: mode),
              transfer.finalizationTask == nil else { return }
        let playbackAsset = transfer.playbackAsset
        // The system HLS Live Activity can cancel a download directly.
        // Treat that action as cancellation before considering a fallback.
        let systemCanceled = (error as NSError?).map {
            $0.domain == NSCocoaErrorDomain && $0.code == NSUserCancelledError
        } ?? false
        if transfer.isCanceled || systemCanceled {
            if systemCanceled { DownloadManagerService.shared.markCanceled(id: transfer.itemID) }
            transfer.continuation?.resume(throwing: CancellationError())
            if let package = transfer.downloadedAssetURL { removeHLSCache(at: package, playbackAsset: playbackAsset) }
            cleanupHLSTransfer(transfer)
            return
        }
        if let error {
            if let context = transfer.requestContext, let continuation = transfer.continuation {
                if let package = transfer.downloadedAssetURL { removeHLSCache(at: package, playbackAsset: playbackAsset) }
                cleanupHLSTransfer(transfer)
                AuthenticatedHLSDownloadService.shared.adopt(id: transfer.itemID, context: context,
                    preferredName: transfer.destinationURL.lastPathComponent, mode: transfer.mode, continuation: continuation)
                return
            }
            DownloadManagerService.shared.markFailed(id: transfer.itemID, error: error)
            transfer.continuation?.resume(throwing: error)
            if let package = transfer.downloadedAssetURL { removeHLSCache(at: package, playbackAsset: playbackAsset) }
            cleanupHLSTransfer(transfer)
            return
        }
        guard let downloadedAssetURL = transfer.downloadedAssetURL else {
            let error = StreamingMediaDownloadError.unavailable
            DownloadManagerService.shared.markFailed(id: transfer.itemID, error: error)
            transfer.continuation?.resume(throwing: error)
            cleanupHLSTransfer(transfer)
            return
        }
        // The optional export has its own lifetime. Expiring this lease
        // must not cancel finalization and delete the downloaded HLS.
        transfer.backgroundAssertion = BackgroundTaskLease.begin("Finish HLS download")
        transfer.finalizationTask = Task { @MainActor in
            let manager = DownloadManagerService.shared
            manager.setHLSFinalizing(true, for: transfer.itemID)
            defer {
                manager.setHLSFinalizing(false, for: transfer.itemID)
                cleanupHLSTransfer(transfer)
            }
            var finalizedURL: URL?
            do {
                try Task.checkCancellation()
                let managedAssetURL = try OfflineHLSReference.canonicalPackageURL(for: downloadedAssetURL)
                if manager.downloads.first(where: { $0.id == transfer.itemID })?.status == .paused {
                    manager.markResumed(id: transfer.itemID)
                }
                let completedURL = try await finalizeHLSAsset(at: managedAssetURL, transfer: transfer)
                finalizedURL = completedURL
                let bytes = await Task.detached(priority: .utility, operation: { FileStorageSize.bytes(at: completedURL) }).value
                try Task.checkCancellation()
                guard !transfer.isCanceled else { throw CancellationError() }
                if completedURL.pathExtension.lowercased() != OfflineHLSReference.fileExtension {
                    // The player may still read the task's local segment cache.
                    // Release it when that player source is replaced or stopped.
                    if playbackAsset.map({ MediaSession.shared.deferDownloadPackageRemoval(for: $0, at: managedAssetURL) }) != true {
                        try? FileManager.default.removeItem(at: managedAssetURL)
                    }
                }
                if completedURL != transfer.destinationURL {
                    try? FileManager.default.removeItem(at: transfer.destinationURL)
                }
                let deferMP4 = transfer.mode == .standard && OfflineVideoConversionService.supports(completedURL)
                    && (transfer.deferMP4 || UIApplication.shared.applicationState != .active)
                manager.markFinished(id: transfer.itemID, savedURL: completedURL, savedBytes: bytes, deferMP4: deferMP4)
                if deferMP4 { OfflineVideoExportQueue.shared.resumeDeferredDownloads() }
                transfer.continuation?.resume(returning: completedURL)
            } catch {
                if let finalizedURL { try? FileManager.default.removeItem(at: finalizedURL) }
                removeHLSCache(at: downloadedAssetURL, playbackAsset: playbackAsset)
                if transfer.isCanceled {
                    try? FileManager.default.removeItem(at: transfer.destinationURL)
                    transfer.continuation?.resume(throwing: CancellationError())
                } else {
                    DownloadManagerService.shared.markFailed(id: transfer.itemID, error: error, includingPaused: true)
                    transfer.continuation?.resume(throwing: error)
                }
            }
        }
    }

    private func removeHLSCache(at callbackURL: URL, playbackAsset: AVURLAsset?) {
        if let playbackAsset, let package = try? OfflineHLSReference.canonicalPackageURL(for: callbackURL),
           MediaSession.shared.deferDownloadPackageRemoval(for: playbackAsset, at: package) { return }
        OfflineHLSReference.removeDownloadedPackage(at: callbackURL)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        didFinishHLSBackgroundEvents(identifier: identifier)
    }

    func didFinishHLSBackgroundEvents(identifier: String) {
        finishedHLSEvents.insert(identifier)
        finishHLSEventsIfPossible()
    }

    private func finishHLSEventsIfPossible() {
        for identifier in finishedHLSEvents {
            let mode: VideoDownloadMode = identifier == Self.urlSessionHLSIdentifier ? .backgroundURLSession : .standard
            guard !hlsTransfers.values.contains(where: { $0.mode == mode && $0.finalizationTask != nil }),
                  let handler = hlsBackgroundCompletionHandlers.removeValue(forKey: identifier) else { continue }
            finishedHLSEvents.remove(identifier)
            handler()
        }
    }

    nonisolated func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        Task { @MainActor in
            await self.handle(message: message, replyHandler: replyHandler)
        }
    }

    private func handle(
        message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) async {
        guard message.name == Self.messageHandlerName,
              let body = message.body as? [String: Any] else {
            replyHandler(nil, "Invalid streaming download message")
            return
        }
        if body["type"] as? String == "networkRequest" {
            await handleNativeFetch(body, replyHandler: replyHandler)
            return
        }
        guard let identifier = body["downloadID"] as? String,
              let transfer = transfers[identifier],
              !transfer.isCanceled, !transfer.isUsingPlaybackDownload, !transfer.isFinalizing else {
            replyHandler(nil, "Unknown or canceled streaming download")
            return
        }

        switch body["type"] as? String {
        case "started":
            transfer.expectedVideoBytes = SafeNumericValue.nonnegativeInt64(body["videoExpectedBytes"]) ?? 0
            transfer.expectedAudioBytes = SafeNumericValue.nonnegativeInt64(body["audioExpectedBytes"]) ?? 0
            replyHandler(["accepted": true], nil)

        case "chunk":
            guard let encoded = body["base64"] as? String,
                  let data = Data(base64Encoded: encoded),
                  let rawTrack = body["track"] as? String,
                  let track = StreamingTrackWriter.Track(rawValue: rawTrack),
                  let index = Self.integer(body["index"]) else {
                replyHandler(nil, StreamingMediaDownloadError.invalidChunk.localizedDescription)
                return
            }
            do {
                let byteCounts = try await transfer.writer.append(data, to: track, index: index)
                let completed = SafeNumericValue.byteCountTotal([byteCounts.video, byteCounts.audio]) ?? .max
                let expected = SafeNumericValue.byteCountTotal(
                    [transfer.expectedVideoBytes, transfer.expectedAudioBytes], requirePositive: true) ?? -1
                DownloadManagerService.shared.updateProgress(
                    id: transfer.itemID,
                    completed: completed,
                    total: expected
                )
                if transfer.isPaused {
                    transfer.pendingChunkReplies.append(replyHandler)
                } else {
                    replyHandler(["received": index], nil)
                }
            } catch {
                transfer.failureMessage = error.localizedDescription
                replyHandler(nil, error.localizedDescription)
            }

        case "trackFinished":
            replyHandler(["finished": true], nil)

        case "finished":
            replyHandler(["finished": true], nil)

        case "failed":
            transfer.failureMessage = body["message"] as? String ?? ""
            replyHandler(["failed": true], nil)

        default:
            replyHandler(nil, "Unknown streaming download message")
        }
    }

    private func installEngineIfNeeded(in webView: WKWebView) async throws {
        _ = try await webView.evaluateCompatibleJavaScript(Self.nativeFetchBridgeScript)
        let nativeFetchReady = try await webView.evaluateCompatibleJavaScript(
            "typeof window.__souloNativeFetch === 'function'"
        ) as? Bool ?? false
        guard nativeFetchReady else { throw StreamingMediaDownloadError.unavailable }
        let installed = try await webView.evaluateCompatibleJavaScript(
            "typeof window.__souloSABRDownload === 'function' && window.__souloSABREngineVersion === \(Self.sabrEngineVersion)"
        ) as? Bool ?? false
        if installed { return }
        guard let url = Bundle.main.url(forResource: "SouloSABREngine", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            throw StreamingMediaDownloadError.unavailable
        }
        _ = try await webView.evaluateCompatibleJavaScript(
            Self.preparedSABREngineSource(source)
                + ";window.__souloSABREngineVersion=\(Self.sabrEngineVersion);"
        )
        let ready = try await webView.evaluateCompatibleJavaScript(
            "typeof window.__souloSABRDownload === 'function'"
        ) as? Bool ?? false
        guard ready else { throw StreamingMediaDownloadError.unavailable }
    }

    private func prepareYouTubePlayerContext(in webView: WKWebView, videoID: String, collectionPage: URL?) async throws -> String {
        // A result click can commit the watch URL before the player publishes
        // its response. Keep accepting the same video while it initializes.
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            guard let page = webView.url,
                  page == collectionPage || WebResourceMediaService.youtubeVideoID(for: page) == videoID else {
                throw StreamingMediaDownloadError.unavailable
            }
            let playerResponseJSON = try await webView.callAsyncJavaScript(#"""
        return (() => {
            function currentVideoID() {
                try {
                    const pageURL = new URL(location.href);
                    let host = String(pageURL.hostname || '').toLowerCase();
                    if (host.startsWith('www.')) host = host.slice(4);
                    if (host === 'youtu.be') {
                        return pageURL.pathname.split('/').filter(Boolean)[0] || '';
                    }
                    if (host !== 'youtube.com' && host !== 'm.youtube.com') return '';
                    if (pageURL.pathname === '/watch') return pageURL.searchParams.get('v') || '';
                    const parts = pageURL.pathname.split('/').filter(Boolean);
                    return parts.length >= 2 && ['shorts', 'embed', 'live'].includes(parts[0])
                        ? parts[1]
                        : '';
                } catch (_) {
                    return '';
                }
            }

            if (currentVideoID() !== videoID && (!collectionURL || new URL(collectionURL).href !== location.href)) return '';
            function cache(value) {
                try {
                    if (typeof value === 'string') value = JSON.parse(value);
                    const snapshot = JSON.parse(JSON.stringify(value));
                    const responseVideoID = String(snapshot?.videoDetails?.videoId || '');
                    if (responseVideoID !== videoID) return false;
                    const streamingData = snapshot && snapshot.streamingData;
                    if (!streamingData || typeof streamingData !== 'object') return false;
                    if (!streamingData.serverAbrStreamingUrl
                        || !Array.isArray(streamingData.adaptiveFormats)
                        || !streamingData.adaptiveFormats.length) return false;
                    window.__souloYouTubePlayerResponses = window.__souloYouTubePlayerResponses || Object.create(null);
                    if (responseVideoID) window.__souloYouTubePlayerResponses[responseVideoID] = snapshot;
                    window.__souloYouTubePlayerResponse = snapshot;
                    window.__souloPreparedYouTubePlayerResponse = snapshot;
                    return true;
                } catch (_) {
                    return false;
                }
            }

            const candidates = [];
            try {
                if (typeof window.__souloResolveCurrentYouTubePlayerResponse === 'function') {
                    candidates.push(window.__souloResolveCurrentYouTubePlayerResponse());
                }
            } catch (_) {}
            candidates.push(
                window.__souloYouTubePlayerResponses?.[videoID],
                window.__souloYouTubePlayerResponse,
                window.ytInitialPlayerResponse,
                window.ytplayer?.bootstrapPlayerResponse,
                window.ytplayer?.config?.args?.raw_player_response,
                window.ytplayer?.config?.args?.player_response,
                window.ytcfg?.get?.('PLAYER_RESPONSE')
            );
            try {
                const initialData = typeof window.getInitialData === 'function'
                    ? window.getInitialData()
                    : null;
                candidates.push(initialData?.playerResponse);
            } catch (_) {}
            for (const candidate of candidates) {
                if (cache(candidate)) {
                    return JSON.stringify(window.__souloPreparedYouTubePlayerResponse);
                }
            }
            return '';
        })();
        """#, arguments: ["videoID": videoID, "collectionURL": collectionPage?.absoluteString ?? ""],
                in: nil, contentWorld: .page) as? String ?? ""
            if !playerResponseJSON.isEmpty { return playerResponseJSON }
            try await Task.sleep(for: .milliseconds(200))
        } while .now < deadline
        BrowserStartupTrace.mark("youtube_download_player_context_unavailable")
        throw StreamingMediaDownloadError.unavailable
    }

    nonisolated static func preparedSABREngineSource(_ source: String) -> String {
        let playerResponseFinder = "function xn(){let e=[window.ytInitialPlayerResponse,window.ytplayer?.bootstrapPlayerResponse,window.ytplayer?.config?.args?.raw_player_response];for(let n of e)if(n){if(typeof n==\"string\")try{return JSON.parse(n)}catch{continue}return n}throw new Error(\"YouTube player response unavailable\")}" 
        let pageAwarePlayerResponseFinder = "function xn(){let e=\"\";try{let n=new URL(location.href),t=String(n.hostname||\"\").toLowerCase();t.startsWith(\"www.\")&&(t=t.slice(4)),t===\"youtu.be\"?e=n.pathname.split(\"/\").filter(Boolean)[0]||\"\":(t===\"youtube.com\"||t===\"m.youtube.com\")&&(n.pathname===\"/watch\"?e=n.searchParams.get(\"v\")||\"\":((n=n.pathname.split(\"/\").filter(Boolean)).length>=2&&[\"shorts\",\"embed\",\"live\"].includes(n[0])&&(e=n[1])))}catch{}let n=[window.__souloPreparedYouTubePlayerResponse,e&&window.__souloYouTubePlayerResponses?.[e],window.__souloYouTubePlayerResponse,window.ytInitialPlayerResponse,window.ytplayer?.bootstrapPlayerResponse,window.ytplayer?.config?.args?.raw_player_response,window.ytplayer?.config?.args?.player_response,window.ytcfg?.get?.(\"PLAYER_RESPONSE\")];try{n.push(window.getInitialData?.()?.playerResponse)}catch{}for(let t of n)if(t){if(typeof t==\"string\")try{t=JSON.parse(t)}catch{continue}let n=t?.videoDetails?.videoId||\"\",r=t?.streamingData;if(e&&n!==e)continue;if(!r?.serverAbrStreamingUrl||!Array.isArray(r.adaptiveFormats)||!r.adaptiveFormats.length)continue;return t}throw new Error(\"YouTube player response unavailable\")}" 
        let endpointResolver = "function gn(e){return performance.getEntriesByType(\"resource\").map(r=>r.name).reverse().find(r=>/[?&]sabr=1(?:&|$)/.test(r))||e.streamingData?.serverAbrStreamingUrl||\"\"}" 
        let pageAwareResolver = "function gn(e){let n=window.__souloLatestPageSABR;return n&&n.videoID===e.videoDetails?.videoId?n.url:e.streamingData?.serverAbrStreamingUrl||\"\"}" 
        return source
            .replacingOccurrences(of: playerResponseFinder, with: pageAwarePlayerResponseFinder)
            .replacingOccurrences(of: endpointResolver, with: pageAwareResolver)
            .replacingOccurrences(
                of: "let t=xn(),r=",
                with: "let t=e?.playerResponseJSON?JSON.parse(e.playerResponseJSON):xn(),r="
            )
            .replacingOccurrences(
                of: "fetch:window.fetch.bind(window)",
                with: "fetch:window.__souloNativeFetch.bind(window)"
            )
    }

    nonisolated static func canRetryUsingYouTubePlayback(_ error: Error) -> Bool {
        switch surfacedStreamingError(error) as? StreamingMediaDownloadError {
        case .youtubeVerificationRequired, .missingTrack:
            return true
        case .exportFailed(let message):
            // The bridge can receive the engine's message either directly or
            // wrapped by WebKit. Only retry exhausted, transient media errors.
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = text.hasPrefix("Error: ") ? String(text.dropFirst("Error: ".count)) : text
            if reason.hasPrefix("Server returned "),
               let code = reason.split(separator: " ").dropFirst(2).first.flatMap({ Int($0) }) {
                return [408, 500, 502, 503, 504].contains(code)
            }
            return reason.hasPrefix("SABR Error: sabr.malformed_config - ")
                || reason == "TypeError: Load failed"
                || reason == "No suitable formats found for download"
                || (reason.hasPrefix("Stream stalled ") && reason.hasSuffix(" times, aborting"))
                || reason == "Received empty response from server."
                || reason.hasPrefix("No media parts or protocol updates received from ")
        default:
            return false
        }
    }

    nonisolated static func surfacedStreamingError(_ error: Error) -> Error {
        if error is CancellationError { return error }
        let nsError = error as NSError
        if let message = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String,
           message.trimmingCharacters(in: .whitespacesAndNewlines)
               .hasSuffix("Cannot proceed with stream: attestation required") {
            return StreamingMediaDownloadError.youtubeVerificationRequired
        }
        let keys = [
            "WKJavaScriptExceptionMessage",
            "WKJavaScriptExceptionStackTrace",
            NSLocalizedFailureReasonErrorKey,
            NSDebugDescriptionErrorKey
        ]
        for key in keys {
            if let message = nsError.userInfo[key] as? String,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return StreamingMediaDownloadError.exportFailed(message)
            }
        }
        return error
    }

    nonisolated static func isAllowedNativeFetchURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        if host == "jnn-pa.googleapis.com" { return true }
        guard host == "googlevideo.com" || host.hasSuffix(".googlevideo.com") else { return false }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .contains(where: { $0.name.lowercased() == "sabr" && $0.value == "1" }) == true
    }

    private func handleNativeFetch(
        _ body: [String: Any],
        replyHandler: @escaping (Any?, String?) -> Void
    ) async {
        guard let rawURL = body["url"] as? String,
              let url = URL(string: rawURL),
              Self.isAllowedNativeFetchURL(url),
              let encodedBody = body["bodyBase64"] as? String,
              encodedBody.utf8.count <= 2_000_000,
              let requestBody = Data(base64Encoded: encodedBody) else {
            replyHandler(nil, StreamingMediaDownloadError.unavailable.localizedDescription)
            return
        }

        var request = URLRequest(url: url)
        let method = (body["method"] as? String)?.uppercased() ?? "GET"
        guard ["GET", "POST"].contains(method) else {
            replyHandler(nil, StreamingMediaDownloadError.unavailable.localizedDescription)
            return
        }
        request.httpMethod = method
        request.httpBody = requestBody.isEmpty ? nil : requestBody
        request.timeoutInterval = 60
        if let headers = body["headers"] as? [String: Any] {
            let permittedHeaders = Set([
                "accept", "accept-encoding", "content-type", "x-goog-api-key", "x-user-agent"
            ])
            for (key, value) in headers where permittedHeaders.contains(key.lowercased()) {
                request.setValue(String(describing: value), forHTTPHeaderField: key)
            }
        }
        if url.host?.lowercased().hasSuffix("googlevideo.com") == true {
            request.setValue(AppConstants.mobileWebViewUserAgent, forHTTPHeaderField: "User-Agent")
            if let rawPageURL = body["pageURL"] as? String,
               let pageURL = URL(string: rawPageURL),
               Self.isYouTubePage(pageURL) {
                request.setValue("https://\(pageURL.host ?? "m.youtube.com")", forHTTPHeaderField: "Origin")
                request.setValue(pageURL.absoluteString, forHTTPHeaderField: "Referer")
            }
        }

        do {
            let (data, response) = try await directSession.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  data.count <= 16_000_000 else {
                throw StreamingMediaDownloadError.unavailable
            }
            let headers = Dictionary(uniqueKeysWithValues: httpResponse.allHeaderFields.map {
                (String(describing: $0.key), String(describing: $0.value))
            })
            replyHandler([
                "status": httpResponse.statusCode,
                "statusText": HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode),
                "headers": headers,
                "bodyBase64": data.base64EncodedString()
            ], nil)
        } catch {
            replyHandler(nil, error.localizedDescription)
        }
    }

    private func cancel(_ transfer: Transfer) {
        guard !transfer.isCanceled else { return }
        transfer.isCanceled = true
        transfer.playbackDownload?.cancel()
        transfer.exporter?.cancelExport()
        let pendingReplies = transfer.pendingChunkReplies
        transfer.pendingChunkReplies.removeAll()
        pendingReplies.forEach { $0(nil, "Streaming download canceled") }
        if let webView = transfer.webView {
            webView.evaluateJavaScript(
                "window.__souloCancelSABRDownload && window.__souloCancelSABRDownload(\(Self.javascriptString(transfer.identifier)));"
            )
        }
        Task {
            _ = try? await transfer.writer.close()
            DownloadManagerService.shared.markCanceled(id: transfer.itemID)
            finish(transfer)
        }
    }

    private func finish(_ transfer: Transfer) {
        let pendingReplies = transfer.pendingChunkReplies
        transfer.pendingChunkReplies.removeAll()
        pendingReplies.forEach { $0(nil, "Streaming download finished") }
        transfers.removeValue(forKey: transfer.identifier)
        identifiersByItemID.removeValue(forKey: transfer.itemID)
        try? FileManager.default.removeItem(at: transfer.directoryURL)
    }

    private func cancelHLSTransfer(itemID: UUID) {
        if let transfer = hlsTransfers[itemID] {
            guard !transfer.isCanceled else { return }
            transfer.isCanceled = true
            transfer.finalizationTask?.cancel()
        }
        DownloadManagerService.shared.markCanceled(id: itemID)
        Task { await nativeHLSTask(for: itemID)?.cancel() }
    }

    private func cleanupHLSTransfer(_ transfer: HLSTransfer) {
        transfer.progressObservation?.invalidate(); transfer.progressObservation = nil
        transfer.byteSampleTask?.cancel(); transfer.byteSampleTask = nil
        hlsTransfers.removeValue(forKey: transfer.itemID)
        transfer.finalizationTask = nil
        transfer.backgroundAssertion?.end()
        transfer.backgroundAssertion = nil
        try? FileManager.default.removeItem(at: transfer.stagingDirectoryURL)
        finishHLSEventsIfPossible()
    }

    private func uniqueHLSReferenceURL(for destinationURL: URL) -> URL {
        let directory = destinationURL.deletingLastPathComponent()
        let stem = destinationURL.deletingPathExtension().lastPathComponent
        var candidate = directory.appendingPathComponent(stem)
            .appendingPathExtension(OfflineHLSReference.fileExtension)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(stem) (\(suffix))")
                .appendingPathExtension(OfflineHLSReference.fileExtension)
            suffix += 1
        }
        return candidate
    }

    private func offlineHLSHasVideo(_ asset: AVURLAsset) async -> Bool {
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        defer { player.pause() }
        for _ in 0..<50 {
            if Task.isCancelled { return false }
            if item.status == .failed { return false }
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func exportHLSAsset(at sourceURL: URL, destinationURL: URL) async throws {
        let asset = AVURLAsset(url: sourceURL)
        guard try await asset.load(.isExportable) else {
            throw StreamingMediaDownloadError.exportFailed("")
        }
        try? FileManager.default.removeItem(at: destinationURL)
        guard let exporter = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw StreamingMediaDownloadError.exportFailed("")
        }
        exporter.outputURL = destinationURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        try await MediaExportBackgroundService.shared.export(exporter)
        try Task.checkCancellation()
        let output = AVURLAsset(url: destinationURL)
        let size = (try? destinationURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard try await output.load(.isPlayable),
              !(try await output.loadTracks(withMediaType: .video)).isEmpty,
              size > 0 else {
            throw StreamingMediaDownloadError.exportFailed("")
        }
    }

    private func finalizeHLSAsset(at packageURL: URL, transfer: HLSTransfer) async throws -> URL {
        transfer.deferMP4 = UIApplication.shared.applicationState != .active
        let exportsAutomatically = transfer.mode == .standard
        if exportsAutomatically, UIApplication.shared.applicationState == .active {
            do {
                try await exportHLSAsset(at: packageURL, destinationURL: transfer.destinationURL)
                return transfer.destinationURL
            } catch {
                try Task.checkCancellation()
                transfer.deferMP4 = error is MediaExportBackgroundError
            }
        }

        let encryption: PortableHLSBundle.EncryptionMaterial?
        do {
            encryption = try await PortableHLSBundle.encryptionMaterial(
                packageURL: packageURL, sourceURL: transfer.sourceURL, requestContext: transfer.requestContext
            )
        } catch {
            try Task.checkCancellation()
            // Managed packages can be playable even if they have multiple
            // renditions or formats that the portable HLS exporter cannot parse.
            guard await canRetainManagedHLS(at: packageURL, transfer: transfer) else { throw error }
            try Task.checkCancellation()
            let destination = uniqueHLSReferenceURL(for: transfer.destinationURL)
            try OfflineHLSReference.write(packageURL: packageURL, sourceURL: transfer.sourceURL, to: destination)
            return destination
        }
        let reference = transfer.stagingDirectoryURL.appendingPathComponent("Cached.soulohls")
        try OfflineHLSReference.write(packageURL: packageURL, sourceURL: transfer.sourceURL,
                                      encryption: encryption, to: reference)
        if encryption == nil, exportsAutomatically, UIApplication.shared.applicationState == .active {
            do {
                try await Self.convertCachedHLS(reference: reference, to: transfer.destinationURL)
                return transfer.destinationURL
            } catch {
                try Task.checkCancellation()
                if error is MediaExportBackgroundError { transfer.deferMP4 = true }
            }
        }
        if await canRetainManagedHLS(at: packageURL, transfer: transfer) {
            try Task.checkCancellation()
            let destination = uniqueHLSReferenceURL(for: transfer.destinationURL)
            try FileManager.default.moveItem(at: reference, to: destination)
            return destination
        }
        try Task.checkCancellation()
        if encryption != nil, exportsAutomatically, UIApplication.shared.applicationState == .active {
            do {
                try await Self.convertCachedHLS(reference: reference, to: transfer.destinationURL)
                return transfer.destinationURL
            } catch {
                try Task.checkCancellation()
                if error is MediaExportBackgroundError { transfer.deferMP4 = true }
            }
        }
        // A verified portable playlist can reuse the downloaded fragments
        // without reading and writing the entire media again.
        return try await PortableHLSBundle.export(
            packageURL: packageURL, name: transfer.destinationURL.deletingPathExtension().lastPathComponent,
            into: transfer.destinationURL.deletingLastPathComponent(), sourceURL: transfer.sourceURL,
            linkFragments: true, encryption: encryption
        )
    }

    private func canRetainManagedHLS(at packageURL: URL, transfer: HLSTransfer) async -> Bool {
        let asset = AVURLAsset(url: packageURL)
        asset.resourceLoader.setDelegate(transfer.keyLoader, queue: .main)
        guard asset.assetCache?.isPlayableOffline == true, (try? await asset.load(.isPlayable)) == true else { return false }
        if UIApplication.shared.applicationState == .background {
            let tracks = try? await asset.loadTracks(withMediaType: .video)
            return tracks?.isEmpty == false
        }
        return await offlineHLSHasVideo(asset)
    }

    static func convertCachedHLS(reference: URL, to destination: URL) async throws {
        let output = try await OfflineVideoConversionService.exportMP4(
            from: reference, into: reference.deletingLastPathComponent(),
            preferredFilename: destination.lastPathComponent, allowTranscoding: false
        )
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: destination) // An earlier system export may have left a partial file.
        try FileManager.default.moveItem(at: output, to: destination)
    }

    /// The fragment files are private to this transfer. Ordinary downloads
    /// pass through without a second copy or a video transcode.
    func muxYouTube(videoURL: URL, audioURL: URL, destinationURL: URL,
                    duration: Double?, onExporter: ((AVAssetExportSession) -> Void)? = nil) async throws {
        let folder = videoURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let prepare = Task.detached(priority: .utility) {
            let video = try YouTubeFragments.parts(videoURL, in: folder)
            let audio = try YouTubeFragments.parts(audioURL, in: folder)
            return (video, audio)
        }
        let (movies, sounds) = try await withTaskCancellationHandler {
            try await prepare.value
        } onCancel: { prepare.cancel() }
        try Task.checkCancellation()
        let composition = AVMutableComposition()
        func assemble(_ urls: [URL], _ type: AVMediaType) async throws -> CMTime {
            guard let target = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw StreamingMediaDownloadError.missingTrack }
            var position = CMTime.zero
            for url in urls {
                try Task.checkCancellation()
                let asset = AVURLAsset(url: url)
                defer { withExtendedLifetime(asset) {} }
                guard let track = try await asset.loadTracks(withMediaType: type).first else {
                    throw StreamingMediaDownloadError.missingTrack
                }
                let range = try await track.load(.timeRange)
                guard range.isValid, range.duration.isNumeric, range.duration > .zero else {
                    throw StreamingMediaDownloadError.missingTrack
                }
                if type == .video, position == .zero { target.preferredTransform = try await track.load(.preferredTransform) }
                try target.insertTimeRange(range, of: track, at: position)
                position = position + range.duration
            }
            return position
        }
        let videoDuration = try await assemble(movies, .video)
        let audioDuration = try await assemble(sounds, .audio)
        let limit = Self.constrainedDuration(videoDuration: videoDuration, audioDuration: audioDuration,
                                             maximumDurationSeconds: duration)
        // YouTube reports whole seconds. Don't accept a short first period as
        // a whole movie even when AVFoundation successfully exports that part.
        if let duration, duration.isFinite, duration > 0 {
            guard limit.seconds >= duration - min(1.05, duration * 0.1) else {
                throw StreamingMediaDownloadError.missingTrack
            }
        }
        if composition.duration > limit {
            composition.removeTimeRange(CMTimeRange(start: limit, end: composition.duration))
        }
        let multipleFormats = movies.count > 1 || sounds.count > 1
        let preset = multipleFormats ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough
        try await exportMovie(composition, destinationURL: destinationURL, preset: preset,
                              onExporter: onExporter)
        try await Self.verifyYouTubeMovie(destinationURL, duration: limit.seconds)
    }

    nonisolated static func verifyYouTubeMovie(_ url: URL, duration: Double) async throws {
        let asset = AVURLAsset(url: url)
        // A trimmed AAC track can end a few packets before the movie boundary.
        let tail = min(0.35, max(0.1, duration * 0.01))
        for type in [AVMediaType.video, .audio] {
            guard let track = try await asset.loadTracks(withMediaType: type).first else {
                throw StreamingMediaDownloadError.missingTrack
            }
            let covered = try await track.load(.timeRange).duration.seconds
            guard covered.isFinite, covered > 0, covered >= duration - tail else {
                throw StreamingMediaDownloadError.missingTrack
            }
        }
        // Default tolerances can return the very first keyframe for every
        // request. Probe distinct timestamps without comparing pixel content:
        // a still picture or a dark scene is valid video.
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 192, height: 192)
        let tolerance = min(0.5, max(0.08, duration / 12))
        generator.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        try await withTaskCancellationHandler {
            for fraction in [0.1, 0.5, 0.95] {
                try Task.checkCancellation()
                let requested = duration * fraction
                let frame = try await generator.image(at: CMTime(seconds: requested, preferredTimescale: 600))
                guard frame.image.width > 0, frame.image.height > 0,
                      abs(frame.actualTime.seconds - requested) <= tolerance + 0.01 else {
                    throw StreamingMediaDownloadError.missingTrack
                }
            }
        } onCancel: { generator.cancelAllCGImageGeneration() }
    }

    func mux(
        videoURL: URL,
        audioURL: URL,
        destinationURL: URL,
        maximumDurationSeconds: Double? = nil,
        onExporter: ((AVAssetExportSession) -> Void)? = nil
    ) async throws {
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
              let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw StreamingMediaDownloadError.missingTrack
        }
        let videoDuration = try await videoAsset.load(.duration)
        let audioDuration = try await audioAsset.load(.duration)
        let duration = Self.constrainedDuration(
            videoDuration: videoDuration,
            audioDuration: audioDuration,
            maximumDurationSeconds: maximumDurationSeconds
        )
        guard duration.isNumeric, duration > .zero else {
            throw StreamingMediaDownloadError.missingTrack
        }

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ), let compositionAudio = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw StreamingMediaDownloadError.exportFailed("")
        }
        try compositionVideo.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration),
            of: videoTrack,
            at: .zero
        )
        try compositionAudio.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration),
            of: audioTrack,
            at: .zero
        )
        compositionVideo.preferredTransform = try await videoTrack.load(.preferredTransform)

        try await exportMovie(composition, destinationURL: destinationURL, preset: AVAssetExportPresetPassthrough,
                              onExporter: onExporter)
    }

    private func exportMovie(_ composition: AVMutableComposition, destinationURL: URL, preset: String,
                             onExporter: ((AVAssetExportSession) -> Void)?) async throws {
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: destinationURL)
        guard let exporter = AVAssetExportSession(
            asset: composition,
            presetName: preset
        ) else {
            throw StreamingMediaDownloadError.exportFailed("")
        }
        exporter.outputURL = destinationURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        onExporter?(exporter)
        try await MediaExportBackgroundService.shared.export(exporter)
        let output = AVURLAsset(url: destinationURL)
        guard try await output.load(.isPlayable),
              !(try await output.loadTracks(withMediaType: .video)).isEmpty,
              !(try await output.loadTracks(withMediaType: .audio)).isEmpty else {
            throw StreamingMediaDownloadError.exportFailed("")
        }
    }

    private static func isYouTubePage(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be"
    }

    static func constrainedDuration(
        videoDuration: CMTime,
        audioDuration: CMTime,
        maximumDurationSeconds: Double?
    ) -> CMTime {
        var duration = CMTimeMinimum(videoDuration, audioDuration)
        if let maximumDurationSeconds,
           maximumDurationSeconds.isFinite,
           maximumDurationSeconds > 0 {
            duration = CMTimeMinimum(
                duration,
                CMTime(seconds: maximumDurationSeconds, preferredTimescale: 600)
            )
        }
        return duration
    }

    private static func videoFilename(_ value: String, fallback: String) -> String {
        let sanitized = DownloadFilenameSanitizer.sanitize(
            value,
            fallbackBaseName: fallback.isEmpty ? "Video" : fallback,
            preferredExtension: "mp4"
        )
        let name = sanitized as NSString
        return name.pathExtension.lowercased() == "mp4"
            ? sanitized
            : "\(name.deletingPathExtension).mp4"
    }

    private static func integer(_ value: Any?) -> Int? {
        SafeNumericValue.nonnegativeInt(value)
    }

    private static func javascriptString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let json = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(json.dropFirst().dropLast())
    }
}

/// A small file in Downloads points to an HLS asset at AVFoundation's managed location.
/// Apple requires downloaded HLS packages to remain at that location.
enum OfflineHLSReference {
    static let fileExtension = "soulohls"

    private struct Record: Codable {
        let relativePackagePath: String
        let sourceURLString: String?
        var encryption: PortableHLSBundle.EncryptionMaterial?
    }

    static func write(packageURL: URL, sourceURL: URL? = nil,
                      encryption: PortableHLSBundle.EncryptionMaterial? = nil, to referenceURL: URL) throws {
        let package = try canonicalPackageURL(for: packageURL)
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
        let relativePath = String(package.path.dropFirst(home.path.count + 1))
        let data = try JSONEncoder().encode(Record(
            relativePackagePath: relativePath, sourceURLString: sourceURL?.absoluteString, encryption: encryption
        ))
        try data.write(to: referenceURL, options: .atomic)
    }

    static func sourceURL(for referenceURL: URL) -> URL? {
        guard let data = try? Data(contentsOf: referenceURL),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              let value = record.sourceURLString else { return nil }
        return URL(string: value)
    }

    static func encryptionMaterial(for referenceURL: URL) throws -> PortableHLSBundle.EncryptionMaterial? {
        try JSONDecoder().decode(Record.self, from: Data(contentsOf: referenceURL)).encryption
    }

    static func storeEncryption(_ encryption: PortableHLSBundle.EncryptionMaterial, for referenceURL: URL) throws {
        var record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: referenceURL))
        record.encryption = encryption
        try JSONEncoder().encode(record).write(to: referenceURL, options: .atomic)
    }

    static func canonicalPackageURL(for callbackURL: URL) throws -> URL {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
        let package = callbackURL.standardizedFileURL
        let containerMarker = "/Application/\(home.lastPathComponent)/"
        guard package.isFileURL,
              let markerRange = package.path.range(of: containerMarker),
              package.pathExtension.lowercased() == "movpkg" else {
            throw StreamingMediaDownloadError.unavailable
        }
        // The system callback may prepend /.nofollow/private to the same app
        // container. Persist only the part after the container identifier.
        let relativePath = String(package.path[markerRange.upperBound...])
        let localPackage = home.appendingPathComponent(relativePath).standardizedFileURL
        guard relativePath.hasPrefix("Library/"),
              !relativePath.split(separator: "/").contains(".."),
              FileManager.default.fileExists(atPath: localPackage.path) else {
            throw StreamingMediaDownloadError.unavailable
        }
        return localPackage
    }

    static func packageURL(for referenceURL: URL) throws -> URL {
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: referenceURL))
        guard record.relativePackagePath.hasPrefix("Library/"),
              !record.relativePackagePath.hasPrefix("/"),
              !record.relativePackagePath.split(separator: "/").contains("..") else {
            throw StreamingMediaDownloadError.unavailable
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
        let package = home.appendingPathComponent(record.relativePackagePath).standardizedFileURL
        guard package.path.hasPrefix(home.path + "/"),
              package.pathExtension.lowercased() == "movpkg",
              FileManager.default.fileExists(atPath: package.path) else {
            throw StreamingMediaDownloadError.unavailable
        }
        return package
    }

    static func playableAsset(for referenceURL: URL) throws -> AVURLAsset {
        try playablePackage(at: packageURL(for: referenceURL))
    }

    static func playablePackage(at packageURL: URL) throws -> AVURLAsset {
        let asset = AVURLAsset(url: packageURL)
        guard asset.assetCache?.isPlayableOffline == true else {
            throw StreamingMediaDownloadError.unavailable
        }
        return asset
    }

    static func removePackage(for referenceURL: URL) throws {
        let package = try packageURL(for: referenceURL)
        try FileManager.default.removeItem(at: package)
    }

    static func removeDownloadedPackage(at callbackURL: URL) {
        let package = (try? canonicalPackageURL(for: callbackURL)) ?? callbackURL
        try? FileManager.default.removeItem(at: package)
    }
}

/// Exports a verified, single-rendition transport-stream package as standard
/// HLS files. The system-owned package remains in place for in-app playback.
enum PortableHLSBundle {
    struct EncryptionMaterial: Codable {
        let playlistDigest: Data
        let key: Data
        let iv: String?
    }

    private struct Fragment {
        let start: Double
        let part: Int
        let duration: Double
        let url: URL
        let size: Int
    }

    static func export(referenceURL: URL, sourceURL: URL? = nil, into directory: URL,
                       session: URLSession = .shared, operation: FileOperationProgress? = nil) async throws -> URL {
        try await export(
            packageURL: OfflineHLSReference.packageURL(for: referenceURL),
            name: referenceURL.deletingPathExtension().lastPathComponent,
            into: directory,
            sourceURL: sourceURL ?? OfflineHLSReference.sourceURL(for: referenceURL),
            session: session, operation: operation,
            encryption: try OfflineHLSReference.encryptionMaterial(for: referenceURL)
        )
    }

    static func export(packageURL: URL, name: String, into directory: URL,
                       sourceURL: URL? = nil, session: URLSession = .shared,
                       operation: FileOperationProgress? = nil, linkFragments: Bool = false,
                       encryption: EncryptionMaterial? = nil) async throws -> URL {
        try operation?.check()
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(at: packageURL, includingPropertiesForKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey
        ]) else { throw StreamingMediaDownloadError.unsupportedManifest }
        let pattern = try NSRegularExpression(pattern: #"^\(([0-9]+(?:\.[0-9]+)?)\)_\(([0-9]+)\)_\(([0-9.]+)\)\.frag$"#)
        var fragments: [Fragment] = []
        var renditionDirectory: URL?
        while let candidate = enumerator.nextObject() {
            guard let entry = candidate as? URL, entry.pathExtension == "frag" else { continue }
            try operation?.check()
            let filename = entry.lastPathComponent
            let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
            guard let match = pattern.firstMatch(in: filename, range: range),
                  let startRange = Range(match.range(at: 1), in: filename),
                  let partRange = Range(match.range(at: 2), in: filename),
                  let durationRange = Range(match.range(at: 3), in: filename),
                  let start = Double(filename[startRange]), start.isFinite,
                  let part = Int(filename[partRange]),
                  let duration = Double(filename[durationRange]), duration.isFinite,
                  duration > 0, duration <= 600,
                  entry.deletingLastPathComponent().standardizedFileURL.path.hasPrefix(
                    packageURL.standardizedFileURL.path + "/"
                  ) else { throw StreamingMediaDownloadError.unsupportedManifest }
            let info = try entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  let size = info.fileSize, size >= 16,
                  fragments.count < 10_000 else {
                throw StreamingMediaDownloadError.unsupportedManifest
            }
            let parent = entry.deletingLastPathComponent().standardizedFileURL
            guard renditionDirectory == nil || renditionDirectory == parent else {
                throw StreamingMediaDownloadError.unsupportedManifest
            }
            renditionDirectory = parent
            fragments.append(Fragment(start: start, part: part, duration: duration, url: entry, size: size))
        }
        guard !fragments.isEmpty else { throw StreamingMediaDownloadError.unsupportedManifest }
        operation?.progress.totalUnitCount = Int64(fragments.count + 1)
        operation?.progress.completedUnitCount = 0
        fragments.sort { ($0.start, $0.part) < ($1.start, $1.part) }
        for index in 1..<fragments.count {
            guard (fragments[index - 1].start, fragments[index - 1].part)
                    < (fragments[index].start, fragments[index].part) else {
                throw StreamingMediaDownloadError.unsupportedManifest
            }
        }

        guard let renditionDirectory else { throw StreamingMediaDownloadError.unsupportedManifest }
        let mediaPlaylist = try renditionPlaylist(in: renditionDirectory)
        let mediaLines = mediaPlaylist.components(separatedBy: .newlines)
        var discontinuities = Set<Int>(), segmentIndex = 0
        for line in mediaLines {
            if line == "#EXT-X-DISCONTINUITY" { discontinuities.insert(segmentIndex) }
            else if line.hasPrefix("#EXTINF:") { segmentIndex += 1 }
        }
        guard mediaLines.filter({ $0.hasPrefix("#EXTINF:") }).count == fragments.count,
              mediaLines.contains("#EXT-X-ENDLIST") else {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        let mediaSequence = mediaLines.first(where: { $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") })
            .flatMap { Int($0.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) } ?? 0
        let keyLines = mediaLines.filter { $0.hasPrefix("#EXT-X-KEY:") }
        guard keyLines.count <= 1 else { throw StreamingMediaDownloadError.unsupportedManifest }
        let keyLine = keyLines.first
        let encrypted = keyLine != nil
        if let keyLine {
            guard keyLine.contains("METHOD=AES-128"), capture(#"URI="([^"]+)""#, in: keyLine) != nil,
                  !keyLine.contains("KEYFORMAT=") || keyLine.contains("KEYFORMAT=\"identity\"") else {
                throw StreamingMediaDownloadError.unsupportedManifest
            }
        }
        for fragment in fragments {
            try operation?.check()
            let handle = try FileHandle(forReadingFrom: fragment.url)
            let header = try handle.read(upToCount: 564) ?? Data()
            try handle.close()
            if encrypted {
                guard fragment.size.isMultiple(of: 16) else {
                    throw StreamingMediaDownloadError.unsupportedManifest
                }
            } else {
                guard fragment.size >= 564, fragment.size.isMultiple(of: 188),
                      header.count == 564, header[0] == 0x47,
                      header[188] == 0x47, header[376] == 0x47 else {
                    throw StreamingMediaDownloadError.unsupportedManifest
                }
            }
        }
        let material = try await resolveEncryption(mediaPlaylist: mediaPlaylist, renditionDirectory: renditionDirectory,
            sourceURL: sourceURL, stored: encryption, session: session)
        let keyData = material?.key, exportedIV = material?.iv

        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = DownloadFilenameSanitizer.sanitize(name + ".hls", preferredExtension: "hls")
        let stem = (safeName as NSString).deletingPathExtension
        var target = directory.appendingPathComponent(safeName, isDirectory: true)
        var suffix = 2
        while manager.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("\(stem) (\(suffix)).hls", isDirectory: true)
            suffix += 1
        }
        let staging = directory.appendingPathComponent(".SouloHLS-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            let targetDuration = Int(ceil(fragments.map(\.duration).max() ?? 1))
            var playlist = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:\(targetDuration)\n"
                + "#EXT-X-MEDIA-SEQUENCE:\(mediaSequence)\n#EXT-X-PLAYLIST-TYPE:VOD\n"
            if let keyData {
                try keyData.write(to: staging.appendingPathComponent("key.bin"), options: .atomic)
                playlist += "#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\""
                if let exportedIV { playlist += ",IV=\(exportedIV)" }
                playlist += "\n"
            }
            for (index, fragment) in fragments.enumerated() {
                try Task.checkCancellation()
                try operation?.check()
                let filename = String(format: "%06d.ts", index)
                if linkFragments {
                    try manager.linkItem(at: fragment.url, to: staging.appendingPathComponent(filename))
                } else {
                    try manager.copyItem(at: fragment.url, to: staging.appendingPathComponent(filename))
                }
                operation?.progress.completedUnitCount = Int64(index + 1)
                if discontinuities.contains(index) { playlist += "#EXT-X-DISCONTINUITY\n" }
                playlist += "#EXTINF:\(String(format: "%.5f", fragment.duration)),\n\(filename)\n"
            }
            playlist += "#EXT-X-ENDLIST\n"
            try playlist.write(to: staging.appendingPathComponent("index.m3u8"),
                               atomically: true, encoding: .utf8)
            try operation?.check()
            try manager.moveItem(at: staging, to: target)
            operation?.progress.completedUnitCount = operation?.progress.totalUnitCount ?? 0
            return target
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    /// Save ordinary AES-128 playback material while the download still has network access.
    /// The system-owned package stays untouched; the small reference owns these bytes.
    static func encryptionMaterial(packageURL: URL, sourceURL: URL?, session: URLSession = .shared,
                                   requestContext: VideoPlaybackRequestContext? = nil) async throws -> EncryptionMaterial? {
        let manager = FileManager.default
        guard let files = manager.enumerator(at: packageURL, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        var renditions = Set<URL>()
        for case let file as URL in files where file.pathExtension.lowercased() == "frag" {
            try Task.checkCancellation()
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            renditions.insert(file.deletingLastPathComponent().standardizedFileURL)
        }
        // AVFoundation also stores a master copy under Data/. A direct media
        // playlist can therefore appear twice without representing two tracks.
        // Match the exporter: use the playlist beside the downloaded fragments.
        guard renditions.count == 1, let rendition = renditions.first else {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        let playlist = try renditionPlaylist(in: rendition)
        return try await resolveEncryption(mediaPlaylist: playlist, renditionDirectory: rendition,
            sourceURL: sourceURL, stored: nil, session: session, requestContext: requestContext)
    }

    private static func renditionPlaylist(in directory: URL) throws -> String {
        let files = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            .filter { $0.pathExtension.lowercased() == "m3u8" }
        guard files.count == 1, let file = files.first else { throw StreamingMediaDownloadError.unsupportedManifest }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw StreamingMediaDownloadError.unsupportedManifest }
        return try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\0", with: "")
    }

    private static func resolveEncryption(mediaPlaylist: String, renditionDirectory: URL, sourceURL: URL?,
                                          stored: EncryptionMaterial?, session: URLSession,
                                          requestContext: VideoPlaybackRequestContext? = nil) async throws -> EncryptionMaterial? {
        let lines = mediaPlaylist.components(separatedBy: .newlines)
        let keys = lines.filter { $0.hasPrefix("#EXT-X-KEY:") }
        guard !keys.isEmpty else { return nil }
        guard keys.count == 1, let key = keys.first, key.contains("METHOD=AES-128"),
              capture(#"URI="([^"]+)""#, in: key) != nil,
              !key.contains("KEYFORMAT=") || key.contains("KEYFORMAT=\"identity\"") else {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        let digest = Data(SHA256.hash(data: Data(mediaPlaylist.utf8)))
        let iv = capture(#"IV=(0x[0-9A-Fa-f]{32})"#, in: key)
        if let stored {
            guard stored.playlistDigest == digest, stored.key.count == 16,
                  stored.iv == nil || stored.iv.flatMap({ capture(#"^(0x[0-9A-Fa-f]{32})$"#, in: $0) }) != nil,
                  iv == nil || iv?.lowercased() == stored.iv?.lowercased() else {
                throw StreamingMediaDownloadError.unsupportedManifest
            }
            return stored
        }
        guard let sourceURL else { throw StreamingMediaDownloadError.unsupportedManifest }
        let sequence = lines.first(where: { $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") })
            .flatMap { Int($0.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) } ?? 0
        let (mediaURL, manifest) = try await self.mediaPlaylist(from: sourceURL, renditionDirectory: renditionDirectory, session: session, requestContext: requestContext)
        let remoteLines = manifest.components(separatedBy: .newlines)
        let remoteKeys = remoteLines.filter { $0.hasPrefix("#EXT-X-KEY:") }
        let remoteSequence = remoteLines.first(where: { $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") })
            .flatMap { Int($0.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) } ?? 0
        guard remoteKeys.count == 1, remoteKeys[0].contains("METHOD=AES-128"), remoteSequence == sequence,
              let remoteURI = capture(#"URI="([^"]+)""#, in: remoteKeys[0]),
              let remoteURL = URL(string: remoteURI, relativeTo: mediaURL)?.absoluteURL,
              ["http", "https"].contains(remoteURL.scheme?.lowercased() ?? "") else {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        let remoteIV = capture(#"IV=(0x[0-9A-Fa-f]{32})"#, in: remoteKeys[0])
        if let iv, let remoteIV, iv.caseInsensitiveCompare(remoteIV) != .orderedSame {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        let data = try await fetch(remoteURL, referrer: sourceURL, session: session, requestContext: requestContext)
        guard data.count == 16 else { throw StreamingMediaDownloadError.unsupportedManifest }
        return EncryptionMaterial(playlistDigest: digest, key: data, iv: iv ?? remoteIV)
    }

    private static func capture(_ expression: String, in value: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: expression),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..<value.endIndex, in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return String(value[range])
    }

    private static func mediaPlaylist(from sourceURL: URL, renditionDirectory: URL,
                                      session: URLSession, requestContext: VideoPlaybackRequestContext?) async throws -> (URL, String) {
        let data = try await fetch(sourceURL, referrer: sourceURL, session: session, requestContext: requestContext)
        guard data.count <= 1_000_000,
              let manifest = String(data: data, encoding: .utf8),
              manifest.hasPrefix("#EXTM3U") else {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        if manifest.contains("#EXTINF:") { return (sourceURL, manifest) }
        let lines = manifest.components(separatedBy: .newlines)
        let bandwidth = renditionDirectory.lastPathComponent.split(separator: "-")
            .dropFirst().first.flatMap { Int($0) }
        var variants: [(bandwidth: Int, url: URL)] = []
        for index in lines.indices where lines[index].hasPrefix("#EXT-X-STREAM-INF:") {
            guard index + 1 < lines.count,
                  let value = capture(#"BANDWIDTH=([0-9]+)"#, in: lines[index]).flatMap(Int.init),
                  let url = URL(string: lines[index + 1].trimmingCharacters(in: .whitespacesAndNewlines),
                                relativeTo: sourceURL)?.absoluteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            variants.append((value, url))
        }
        let variantURL: URL
        if let bandwidth, let variant = variants.first(where: { $0.bandwidth == bandwidth }) {
            variantURL = variant.url
        } else {
            guard variants.count == 1 else { throw StreamingMediaDownloadError.unsupportedManifest }
            variantURL = variants[0].url
        }
        let variantData = try await fetch(variantURL, referrer: sourceURL, session: session, requestContext: requestContext)
        guard let variantManifest = String(data: variantData, encoding: .utf8),
              variantManifest.hasPrefix("#EXTM3U"), variantManifest.contains("#EXTINF:") else {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        return (variantURL, variantManifest)
    }

    private static func fetch(_ url: URL, referrer: URL, session: URLSession,
                              requestContext: VideoPlaybackRequestContext? = nil) async throws -> Data {
        let data: Data, response: URLResponse
        if let requestContext {
            (data, response) = try await requestContext.data(for: url, referrer: referrer, session: session)
        } else {
            var request = await WebResourceDownloadService.shared.resourceRequest(url, pageURL: referrer, webView: nil)
            request.httpShouldHandleCookies = false
            (data, response) = try await session.data(for: request)
        }
        guard let response = response as? HTTPURLResponse,
              (200...299).contains(response.statusCode),
              data.count <= 1_000_000 else {
            throw StreamingMediaDownloadError.unsupportedManifest
        }
        return data
    }
}

/// A SourceBuffer accepts a new initialization segment when the representation
/// changes. A file reader instead stops at the second moov, or keeps decoding
/// with the first sample description. Keep one initialization per continuous run.
private enum YouTubeFragments {
    private struct Box {
        let type: UInt32
        let range: Range<Int>
        let payload: Range<Int>
    }

    private struct Fragment {
        let initialization: Range<Int>
        let payload: Range<Int>
        let seconds: Double
    }

    static func parts(_ url: URL, in directory: URL) throws -> [URL] {
        // The writer is closed and owns the file until export finishes. Map it
        // read-only so the ordinary path only touches MP4 headers, not samples.
        let bytes = try Data(contentsOf: url, options: .alwaysMapped)
        func word(_ index: Int) -> UInt32 {
            UInt32(bytes[index]) << 24 | UInt32(bytes[index+1]) << 16 |
                UInt32(bytes[index+2]) << 8 | UInt32(bytes[index+3])
        }
        func wide(_ index: Int) -> UInt64 { UInt64(word(index)) << 32 | UInt64(word(index+4)) }
        func box(_ start: Int, until end: Int) -> Box? {
            guard end - start >= 8 else { return nil }
            let size = Int(word(start)), header = size == 1 ? 16 : 8
            guard end - start >= header else { return nil }
            let length = size == 0 ? end - start : size == 1 ? Int(clamping: wide(start+8)) : size
            guard length >= header, length <= end - start else { return nil }
            return Box(type: word(start+4), range: start..<start+length, payload: start+header..<start+length)
        }
        func child(_ parent: Box, _ type: UInt32) -> Box? {
            var offset = parent.payload.lowerBound
            while let next = box(offset, until: parent.range.upperBound) {
                if next.type == type { return next }
                offset = next.range.upperBound
            }
            return nil
        }

        var offset = 0, scale: UInt32 = 0
        var header: Range<Int>?, fileType: Range<Int>?, pending: Box?
        var fragments: [Fragment] = []
        var headerDurations: [Int: Range<Int>] = [:]
        var needsRepair = false
        while let atom = box(offset, until: bytes.count) {
            try Task.checkCancellation()
            offset = atom.range.upperBound
            switch atom.type {
            case 0x66747970: // ftyp
                fileType = atom.range
            case 0x6d6f6f76: // moov / trak / mdia / mdhd
                guard atom.range.count <= 4_194_304, let trak = child(atom, 0x7472616b),
                      let media = child(trak, 0x6d646961), let mdhd = child(media, 0x6d646864),
                      mdhd.payload.count >= 16 else { return [url] }
                let index = mdhd.payload.lowerBound + (bytes[mdhd.payload.lowerBound] == 1 ? 20 : 12)
                guard index <= mdhd.range.upperBound - 4 else { return [url] }
                scale = word(index)
                if let header {
                    needsRepair = true
                    if bytes[header] == bytes[atom.range] { continue }
                }
                header = atom.range
                // Some MSE initializations advertise the whole runtime even though
                // the sample table is empty. AVFoundation adds that to the duration
                // of the fragments, making a partial transfer look complete.
                let version = bytes[mdhd.payload.lowerBound]
                let field = (index + 4)..<(index + (version == 1 ? 12 : 8))
                if version <= 1, field.upperBound <= mdhd.payload.upperBound,
                   bytes[field].contains(where: { $0 != 0 }), child(atom, 0x6d766578) != nil, // mvex
                   let minf = child(media, 0x6d696e66), let stbl = child(minf, 0x7374626c),
                   let stsz = child(stbl, 0x7374737a), stsz.payload.count >= 12,
                   word(stsz.payload.lowerBound + 8) == 0 {
                    headerDurations[atom.range.lowerBound] = field
                }
            case 0x6d6f6f66: // moof
                pending = atom
            case 0x6d646174: // mdat
                guard let moof = pending, let header, scale > 0,
                      let traf = child(moof, 0x74726166), let tfdt = child(traf, 0x74666474),
                      tfdt.payload.count >= 8 else { return [url] }
                let index = tfdt.payload.lowerBound
                let longTime = bytes[index] == 1
                guard !longTime || tfdt.payload.count >= 12 else { return [url] }
                let ticks = longTime ? wide(index+4) : UInt64(word(index+4))
                let seconds = Double(ticks) / Double(scale)
                if let previous = fragments.last, seconds <= previous.seconds { needsRepair = true }
                fragments.append(Fragment(initialization: header, payload: moof.range.lowerBound..<offset, seconds: seconds))
                pending = nil
                guard fragments.count <= 100_000 else { throw StreamingMediaDownloadError.invalidChunk }
            default: break
            }
        }
        guard let first = fragments.first else { return [url] }
        guard offset == bytes.count, pending == nil else { throw StreamingMediaDownloadError.invalidChunk }
        if !needsRepair {
            guard let field = headerDurations[first.initialization.lowerBound] else { return [url] }
            // Preserve the source and all byte offsets. On APFS the copy can
            // share the sample data until a write occurs.
            let target = directory.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: target)
            let handle = try FileHandle(forWritingTo: target)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(field.lowerBound))
            try handle.write(contentsOf: Data(repeating: 0, count: field.count))
            return [target]
        }

        // Retried fragments replace their previous decode interval, just as in MSE.
        var latest: [Double: Fragment] = [:]
        for part in fragments { latest[part.seconds] = part }
        let ordered = latest.values.sorted { $0.seconds < $1.seconds }
        var outputs: [URL] = []
        var start = 0
        while start < ordered.count {
            try Task.checkCancellation()
            guard outputs.count < 128 else { throw StreamingMediaDownloadError.invalidChunk }
            let target = directory.appendingPathComponent("\(url.lastPathComponent)-\(outputs.count).mp4")
            try Data().write(to: target)
            let handle = try FileHandle(forWritingTo: target)
            defer { try? handle.close() }
            func copy(_ range: Range<Int>) throws {
                for index in stride(from: range.lowerBound, to: range.upperBound, by: 1_048_576) {
                    try Task.checkCancellation()
                    try handle.write(contentsOf: bytes[index..<min(index+1_048_576,range.upperBound)])
                }
            }
            if let fileType { try copy(fileType) }
            let initialization = ordered[start].initialization
            if let field = headerDurations[initialization.lowerBound] {
                try copy(initialization.lowerBound..<field.lowerBound)
                try handle.write(contentsOf: Data(repeating: 0, count: field.count))
                try copy(field.upperBound..<initialization.upperBound)
            } else {
                try copy(initialization)
            }
            repeat {
                try copy(ordered[start].payload)
                start += 1
            } while start < ordered.count && ordered[start].initialization == initialization
            outputs.append(target)
        }
        return outputs
    }
}
