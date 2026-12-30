import Foundation
import AVFoundation
import WebKit

/// Web playback credentials stay with this playback session in memory.
@MainActor struct VideoPlaybackRequestContext {
    let url: URL
    let referrer: URL?
    let userAgent: String
    let cookies: [HTTPCookie]
    var manifests: [URL: String] = [:]
    var omitsReferrer = false
    // Only the HLS playback bridge opts in. Downloads retain their own snapshot.
    weak var playbackPage: WKWebView?

    static func load(url: URL, pageURL: URL?, webView: WKWebView?) async -> Self {
        let cookies: [HTTPCookie]
        if let webView {
            cookies = await WebKitCookieAccess.cookies(for: url, in: webView.configuration.websiteDataStore.httpCookieStore)
        } else { cookies = [] }
        var result = Self(url: url, referrer: pageURL, userAgent: webView?.customUserAgent ?? AppConstants.mobileWebViewUserAgent,
                    cookies: WebResourceDownloadService.matchingCookies(from: cookies, for: url))
        if let webView {
            result.manifests = WebMediaManifestCache.snapshot(webView: webView)
            result.omitsReferrer = WebMediaManifestCache.omitsReferrer(for: url, webView: webView)
        }
        return result
    }

    func resourceRequest(for target: URL, referrer: URL?) -> URLRequest {
        var request = URLRequest(url: target)
        request.timeoutInterval = 60
        request.httpShouldHandleCookies = false
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if !omitsReferrer, let referrer, let value = WebResourceDownloadService.referrerHeader(pageURL: referrer, resourceURL: target) {
            request.setValue(value, forHTTPHeaderField: "Referer")
        }
        let matching = WebResourceDownloadService.matchingCookies(from: cookies, for: target)
        for (field, value) in HTTPCookie.requestHeaderFields(with: matching) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        return request
    }

    func data(for target: URL, referrer: URL, session: URLSession) async throws -> (Data, URLResponse) {
        let delegate = VideoResourceRedirectDelegate(context: self, referrer: referrer)
        return try await session.data(for: resourceRequest(for: target, referrer: referrer), delegate: delegate)
    }

    func download(for target: URL, referrer: URL, range: String?, session: URLSession,
                  onTask: (@MainActor @Sendable (URLSessionTask) -> Void)? = nil) async throws -> (URL, URLResponse) {
        var request = resourceRequest(for: target, referrer: referrer)
        request.setValue(range, forHTTPHeaderField: "Range")
        let delegate = VideoResourceRedirectDelegate(context: self, referrer: referrer, range: range, onTask: onTask)
        return try await session.download(for: request, delegate: delegate)
    }

    func boundedData(for target: URL, referrer: URL, maximumBytes: Int, session: URLSession) async throws -> (Data, URLResponse) {
        if let text = manifests[target] {
            // Reopening the same URL after suspension can require fresh segment
            // signatures. A one-use manifest endpoint may already be gone, so
            // keep the authorized page copy if revalidation fails.
            if let playbackPage, WebMediaManifestCache.wasUsedForPlayback(target, text: text, webView: playbackPage) {
                var request = resourceRequest(for: target, referrer: referrer)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = 3
                let delegate = VideoResourceRedirectDelegate(context: self, referrer: referrer)
                let result = try? await BoundedMediaHTTP.read(request, session: session, delegate: delegate, limit: maximumBytes)
                try Task.checkCancellation()
                if let (bytes, response) = result, let http = response as? HTTPURLResponse,
                   http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Range") == nil,
                   let playlist = String(data: bytes, encoding: .utf8),
                   playlist.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") {
                    return (bytes, response)
                }
            }
            let data = Data(text.utf8)
            guard data.count <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
            return (data, HTTPURLResponse(url: target, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/vnd.apple.mpegurl"])!)
        }
        let delegate = VideoResourceRedirectDelegate(context: self, referrer: referrer)
        return try await BoundedMediaHTTP.read(resourceRequest(for: target, referrer: referrer), session: session, delegate: delegate, limit: maximumBytes)
    }


}

enum BoundedMediaHTTP {
    static func read(_ request: URLRequest, session: URLSession, delegate: any URLSessionTaskDelegate, limit: Int) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        defer { bytes.task.cancel() }
        // An error body can exceed the payload limit, especially for a 16-byte HLS key.
        // Keep the HTTP status and Retry-After available to the caller.
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return (Data(), response)
        }
        guard response.expectedContentLength <= Int64(limit) || response.expectedContentLength < 0 else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data(); data.reserveCapacity(Int(max(0, response.expectedContentLength)))
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            if data.count % 8192 == 0 { try Task.checkCancellation() }
            data.append(byte)
        }
        return (data, response)
    }
}

enum HLSAdInspection: Sendable {
    case confirmed(HLSAdTimeline)
    case fingerprint(HLSAdFingerprintCandidate, VideoPlaybackRequestContext)

    init?(lines: [String], source: URL, response: URL, context: VideoPlaybackRequestContext) {
        if let timeline = HLSAdTimeline.parse(lines, source: source, response: response) {
            self = .confirmed(timeline)
        } else if let candidate = HLSAdTimeline.fingerprintCandidate(lines, source: source, response: response) {
            self = .fingerprint(candidate, context)
        } else {
            return nil
        }
    }

    var duration: Double {
        switch self {
        case .confirmed(let timeline): return timeline.duration
        case .fingerprint(let candidate, _): return candidate.duration
        }
    }

    @MainActor func verifyFingerprint() async -> HLSAdTimeline? {
        guard case .fingerprint(let candidate, let context) = self else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 2
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = candidate.segments.count
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return await candidate.verify { url in
            try await Self.readFingerprintSample(for: url, context: context, session: session)
        }
    }

    @MainActor private static func readFingerprintSample(for url: URL, context: VideoPlaybackRequestContext,
                                                         session: URLSession) async throws -> Data {
        let range = HLSAdFingerprintCandidate.sampleRange
        let bounds = "\(range.lowerBound)-\(range.upperBound - 1)"
        var request = context.resourceRequest(for: url, referrer: context.referrer ?? context.url)
        request.timeoutInterval = 2
        request.setValue("bytes=" + bounds, forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (data, response) = try await BoundedMediaHTTP.read(request, session: session,
            delegate: HLSAdSampleRedirectPolicy(), limit: range.count)
        let prefix = "bytes " + bounds + "/"
        guard let http = response as? HTTPURLResponse, http.statusCode == 206, http.url == url,
              let contentRange = http.value(forHTTPHeaderField: "Content-Range"), contentRange.hasPrefix(prefix),
              let total = Int(contentRange.dropFirst(prefix.count)), total >= range.upperBound else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

private final class HLSAdSampleRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Rebuild headers for every destination; a manually attached Cookie header
/// must never follow a redirect to an unrelated host or path.
private final class VideoResourceRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let context: VideoPlaybackRequestContext
    let referrer: URL
    let range: String?
    let onTask: (@MainActor @Sendable (URLSessionTask) -> Void)?

    init(context: VideoPlaybackRequestContext, referrer: URL, range: String? = nil,
         onTask: (@MainActor @Sendable (URLSessionTask) -> Void)? = nil) {
        self.context = context
        self.referrer = referrer
        self.range = range
        self.onTask = onTask
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let onTask else { return }
        Task { @MainActor in
            // Creation can precede URLSession's automatic resume.
            if task.state == .running || task.state == .suspended { onTask(task) }
        }
    }

    #if SOULO_ACCEPTANCE
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        NSLog("[SouloHLSBridge] request proxied:%d", metrics.transactionMetrics.contains { $0.isProxyConnection })
    }
    #endif

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = request.url, ["http", "https"].contains(target.scheme?.lowercased() ?? "") else {
            completionHandler(nil)
            return
        }
        Task { @MainActor in
            var scoped = context.resourceRequest(for: target, referrer: referrer)
            scoped.setValue(range, forHTTPHeaderField: "Range")
            completionHandler(scoped)
        }
    }
}

/// Measure the origin connection. The player's HTTP requests to the local
/// bridge only read files that this session has already received.
final class VideoPlaybackTransfer: @unchecked Sendable {
    private let lock = NSLock()
    private var measurement: (bytesPerSecond: Int64, received: ContinuousClock.Instant)?
    private var complete = false
    private var cachedRanges: [String: [Range<Double>]] = [:]
    private var fileFraction: Double?

    func markComplete() { lock.withLock { complete = true } }
    func invalidateCompletion() { lock.withLock { complete = false } }

    var coverage: VideoCacheCoverage {
        lock.withLock {
            VideoCacheCoverage(ranges: cachedRanges.values.flatMap { $0 }, fileFraction: fileFraction,
                isComplete: complete && (fileFraction != nil || !cachedRanges.isEmpty))
        }
    }

    func setCachedBytes(_ bytes: Int64, total: Int64) {
        lock.withLock {
            fileFraction = bytes > 0 ? Double(bytes) / Double(total) : nil
            complete = bytes == total
        }
    }

    func setCachedSegment(_ name: String, ranges: [Range<Double>]?) {
        lock.withLock { cachedRanges[name] = ranges }
    }

    func selectCachedRendition(_ ranges: [String: [Range<Double>]], complete: Bool) {
        lock.withLock { cachedRanges = ranges; self.complete = complete }
    }

    func record(bytes: Int64, started: ContinuousClock.Instant, finished: ContinuousClock.Instant) {
        var meter = VideoTransferMeter()
        _ = meter.rate(totalBytes: 0, now: started)
        guard case .rate(let bytesPerSecond) = meter.rate(totalBytes: bytes, now: finished) else { return }
        lock.withLock { measurement = (bytesPerSecond, finished) }
    }

    var status: VideoLoadingStatus? {
        lock.withLock {
            if complete { return .complete }
            guard let measurement, measurement.received.duration(to: .now) <= .seconds(2) else { return nil }
            return .rate(measurement.bytesPerSecond)
        }
    }
}

/// AVFoundation may omit asset cookies when loading an ordinary AES-128 key.
/// Retry those small HTTP key requests with the playback-scoped credentials.
@MainActor
final class HLSKeyResourceLoader: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    private let context: VideoPlaybackRequestContext
    private let session: URLSession
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(context: VideoPlaybackRequestContext) {
        self.context = context
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = loadingRequest.request.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        let id = ObjectIdentifier(loadingRequest)
        requests[id] = Task {
            defer { requests.removeValue(forKey: id) }
            do {
                let (data, response) = try await context.data(for: url, referrer: context.url, session: session)
                try Task.checkCancellation()
                guard let response = response as? HTTPURLResponse,
                      (200...299).contains(response.statusCode), data.count == 16 else {
                    throw WebResourceDownloadError.invalidResponse
                }
                guard !loadingRequest.isCancelled else { return }
                loadingRequest.contentInformationRequest?.contentLength = Int64(data.count)
                loadingRequest.contentInformationRequest?.isByteRangeAccessSupported = true
                if let dataRequest = loadingRequest.dataRequest {
                    let offset = max(dataRequest.currentOffset, dataRequest.requestedOffset)
                    guard offset >= 0, offset <= Int64(data.count) else { throw URLError(.badServerResponse) }
                    let end = dataRequest.requestsAllDataToEndOfResource ? data.count
                        : Int(offset) + max(0, min(dataRequest.requestedLength, data.count - Int(offset)))
                    dataRequest.respond(with: data.subdata(in: Int(offset)..<end))
                }
                loadingRequest.finishLoading()
            } catch {
                if !loadingRequest.isCancelled { loadingRequest.finishLoading(with: error) }
            }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        requests.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    deinit { session.invalidateAndCancel() }
}

extension DownloadPlaybackSource {
    var usesWebAdFiltering: Bool {
        webMediaContext?.resource.kind == .video && VideoPlaybackPreferences.skipsHLSAds()
            && HLSPlaybackBridge.adInspection(for: asset) != nil
    }
}

/// A lightweight playback view retains the system download and its credentials.
@MainActor final class SouloMediaPlaybackSource {
    let url: URL
    let native: DownloadPlaybackSource
    private let temporaryDirectory: URL?
    private var systemServer: TorrentStreamServer?
    private var startingSystemServer: Task<TorrentStreamServer, Error>?
    // Only the offline bundle has this listener. A web playback cache can
    // also have a loopback URL, but still needs its original request policy.
    func offlinePlaylist(for address: URL) -> URL? {
        if systemServer?.url == address { return url }
        // Switching engines can wrap the native source and retain the original
        // listener in its lease. Match the exact playback URL in that case.
        guard native.asset.url == address, let source = native.resourceLease as? SouloMediaPlaybackSource,
              source.systemServer?.url == address else { return nil }
        return source.url
    }

    private init(url: URL, native: DownloadPlaybackSource, temporaryDirectory: URL? = nil) {
        self.url = url; self.native = native; self.temporaryDirectory = temporaryDirectory
    }

    static func prepareTransfer(native: DownloadPlaybackSource, originalURL: URL) async throws
        -> (source: SouloMediaPlaybackSource, context: VideoPlaybackRequestContext) {
        let prepared = try await prepare(native: native, originalURL: originalURL)
        let local = HLSPlaybackBridge.usesLocalBridge(native.asset) || ProgressiveVideoPlaybackBridge.transfer(for: native.asset) != nil
        let context = await VideoPlaybackRequestContext.load(url: prepared.url, pageURL: local ? nil : native.pageURL,
            webView: local ? nil : native.webView)
        try Task.checkCancellation()
        return (prepared, context)
    }

    static func prepare(native: DownloadPlaybackSource, originalURL: URL) async throws -> SouloMediaPlaybackSource {
        // AVFoundation labels ordinary AES-128 HLS as protected too. Let the
        // playback backend open the asset before deciding whether it can play.
        try Task.checkCancellation()
        let url = native.asset.url
        guard url.isFileURL, url.pathExtension.lowercased() == "movpkg" else {
            return SouloMediaPlaybackSource(url: url, native: native)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SouloPlayback-\(UUID())", isDirectory: true)
        let sourceURL = originalURL.pathExtension.lowercased() == OfflineHLSReference.fileExtension
            ? OfflineHLSReference.sourceURL(for: originalURL) : originalURL
        do {
            let task = Task.detached(priority: .userInitiated) {
                let reference = originalURL.pathExtension.lowercased() == OfflineHLSReference.fileExtension ? originalURL : nil
                var encryption = try reference.flatMap { try OfflineHLSReference.encryptionMaterial(for: $0) }
                if let reference, encryption == nil {
                    encryption = try await PortableHLSBundle.encryptionMaterial(packageURL: url, sourceURL: sourceURL)
                    if let encryption { try OfflineHLSReference.storeEncryption(encryption, for: reference) }
                }
                return try await PortableHLSBundle.export(packageURL: url, name: "Playback", into: directory,
                    sourceURL: sourceURL, linkFragments: true, encryption: encryption)
            }
            let bundle = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            return SouloMediaPlaybackSource(url: bundle.appendingPathComponent("index.m3u8"), native: native,
                                           temporaryDirectory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func systemAsset() async throws -> AVURLAsset {
        // AVPlayer requires HTTP for local HLS manifests as well as movpkg
        // exports. Serve only the validated bundle's regular media files.
        guard temporaryDirectory != nil || (url.isFileURL && url.pathExtension.lowercased() == "m3u8") else { return native.asset }
        if let systemServer { return AVURLAsset(url: systemServer.url) }
        // The player and its compatibility probe can open the same bundle
        // concurrently. Share the listener so neither AVAsset loses its URL.
        if let startingSystemServer { return AVURLAsset(url: try await startingSystemServer.value.url) }
        let playlist = url
        let startup = Task {
            try await TorrentStreamServer.startHLS(directory: playlist.deletingLastPathComponent(),
                                                   playlist: playlist.lastPathComponent)
        }
        startingSystemServer = startup
        defer { startingSystemServer = nil }
        let server = try await startup.value
        systemServer = server
        return AVURLAsset(url: server.url)
    }

    deinit {
        systemServer?.stop()
        if let temporaryDirectory {
            DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: temporaryDirectory) }
        }
    }
}

/// Playlists contain temporary credentials, so they remain in memory and
/// follow the originating web view. They never enter backups or download history.
@MainActor enum WebMediaManifestCache {
    // Keep the page capture, VOD matcher and native playlist reader in sync.
    // Long VODs with thousands of signed segment paths can exceed one MiB.
    nonisolated static let maximumBytes = 2 * 1024 * 1024

    private final class Entries: NSObject {
        var values: [URL: String] = [:]
        var order: [URL] = []
        var noReferrer: Set<URL> = []
        var played: Set<URL> = []
    }
    static func hasPlayed(_ url: URL, in webView: WKWebView) -> Bool {
        pages.object(forKey: webView)?.played.contains(url) == true
    }
    static func wasUsedForPlayback(_ url: URL, text: String, webView: WKWebView) -> Bool {
        guard let entry = pages.object(forKey: webView), entry.values[url] == text else { return false }
        return !entry.played.insert(url).inserted
    }
    private static let pages = NSMapTable<WKWebView, Entries>.weakToStrongObjects()
    static func snapshot(webView: WKWebView) -> [URL: String] { pages.object(forKey: webView)?.values ?? [:] }
    static func omitsReferrer(for url: URL, webView: WKWebView) -> Bool {
        pages.object(forKey: webView)?.noReferrer.contains(url) == true
    }
    static func rememberPolicy(_ policy: String?, urls: [URL], webView: WKWebView, sourcePageURL: URL? = nil) {
        guard let policy = policy?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !urls.isEmpty else { return }
        let entry = pages.object(forKey: webView) ?? Entries()
        for url in urls {
            let omitForCrossOrigin = policy == "same-origin" && sourcePageURL.map {
                WebResourceDownloadService.referrerHeader(pageURL: $0, resourceURL: url, sameOriginOnly: true) == nil
            } == true
            if policy == "no-referrer" || omitForCrossOrigin { entry.noReferrer.insert(url) }
            else { entry.noReferrer.remove(url) }
        }
        // Only media currently observed in this page can add policy entries.
        if entry.noReferrer.count > 128 { entry.noReferrer = Set(entry.noReferrer.prefix(128)) }
        pages.setObject(entry, forKey: webView)
    }
    static func capture(webView: WKWebView, frame: WKFrameInfo?) async {
        guard let values = try? await webView.callAsyncJavaScript("return window.__souloObservedHLSManifests || {};", arguments: [:], in: frame, contentWorld: .page) as? [String: String] else { return }
        remember(values, webView: webView)
    }
    static func remember(_ values: [String: String], webView: WKWebView) {
        let entry = pages.object(forKey: webView) ?? Entries()
        for (raw, text) in values.prefix(8) {
            guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  text.utf8.count <= maximumBytes, text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else { continue }
            if entry.values[url] != text { entry.played.remove(url) }
            entry.values[url] = text; entry.order.removeAll { $0 == url }; entry.order.append(url)
        }
        while entry.order.count > 8 || entry.values.values.reduce(0, { $0 + $1.utf8.count }) > maximumBytes {
            guard !entry.order.isEmpty else { break }
            let removed = entry.order.removeFirst()
            entry.values.removeValue(forKey: removed)
            entry.played.remove(removed)
        }
        pages.setObject(entry, forKey: webView)
    }
    static func copy(from source: WKWebView, to destination: WKWebView) {
        remember(Dictionary(uniqueKeysWithValues: snapshot(webView: source).map { ($0.key.absoluteString, $0.value) }), webView: destination)
        if let policies = pages.object(forKey: source)?.noReferrer {
            rememberPolicy("no-referrer", urls: Array(policies), webView: destination)
        }
    }
}

/// Some HLS publishers prepend a small image before otherwise valid TS packets.
/// Require a recognized image and five consecutive valid packet headers. HTML,
/// encrypted payloads and ordinary images are never accepted as video.
enum HLSTransportPrefix {
    private static let packetSize = 188
    private static let whitespaceTrailer = Data([0x0d, 0x0a, 0x20])

    static func offset(in data: Data) -> Int? {
        let bytes = [UInt8](data.prefix(65_536))
        let image = bytes.starts(with: [137,80,78,71,13,10,26,10])
            || bytes.starts(with: [255,216,255]) || bytes.starts(with: Array("GIF8".utf8))
        guard image, bytes.count >= 188 * 4 + 4 else { return nil }
        for start in 1..<(bytes.count - 188 * 4 - 3) where bytes[start] == 0x47 {
            if (0..<5).allSatisfy({ index in
                let p = start + index * 188
                return bytes[p] == 0x47 && bytes[p+1] & 0x80 == 0 && bytes[p+3] & 0x30 != 0
            }) { return start }
        }
        return nil
    }
    @discardableResult static func normalizeFile(_ file: URL) throws -> Bool {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        guard let header = try input.read(upToCount: 65_536), let offset = offset(in: header) else { return false }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let payloadSize = size - offset
        guard payloadSize >= packetSize else { throw URLError(.cannotDecodeContentData) }
        let trailerSize = payloadSize % packetSize
        if trailerSize != 0 {
            // Some image-wrapped segments end with CRLF and a space.
            // Verify the complete final packet before removing that trailer.
            guard trailerSize == whitespaceTrailer.count else { throw URLError(.cannotDecodeContentData) }
            try input.seek(toOffset: UInt64(size - trailerSize - packetSize))
            guard let tail = try input.read(upToCount: packetSize + trailerSize),
                  tail.count == packetSize + trailerSize,
                  tail[0] == 0x47, tail[1] & 0x80 == 0, tail[3] & 0x30 != 0,
                  tail.suffix(trailerSize) == whitespaceTrailer else { throw URLError(.cannotDecodeContentData) }
        }
        let output = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: output.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: output) }
        let writer = try FileHandle(forWritingTo: output)
        do {
            try input.seek(toOffset: UInt64(offset))
            var remaining = payloadSize - trailerSize
            while remaining > 0 {
                try Task.checkCancellation()
                guard let part = try input.read(upToCount: min(remaining, 128 * 1024)), !part.isEmpty else {
                    throw URLError(.cannotDecodeContentData)
                }
                try writer.write(contentsOf: part)
                remaining -= part.count
            }
            try writer.close()
            _ = try FileManager.default.replaceItemAt(file, withItemAt: output)
            return true
        } catch { try? writer.close(); throw error }
    }
}

/// Serve HLS resources on demand. Decorated TS is normalized here, and the
/// selected finite rendition can fill a disk cache ahead of playback.
private actor DecoratedHLSResources {
    struct Resource { let url: URL; let playlist: Bool; let key: Bool }
    private struct Rendition {
        let files: [String]
        let ranges: [String: [Range<Double>]]
        let initialization: String?
    }
    let context: VideoPlaybackRequestContext
    let session: URLSession
    let directory: URL
    let transfer = VideoPlaybackTransfer()
    private let diskLease: VideoPlaybackCacheDirectory?
    private let downloadPackage: URL?
    private let detectsAdRanges: Bool
    private(set) var adInspection: HLSAdInspection?
    var resources: [String: Resource] = [:]
    var names: [URL: String] = [:]
    var ready: [String: URL] = [:]
    var pending: [String: Task<URL, Error>] = [:]
    private var successors: [String: Set<String>] = [:]
    private var prefetch: Task<Void, Never>?
    private var prefetchRevision = 0
    private var cacheablePlaylists = Set<String>()
    private var previewReads = 0
    private var mediaSegments = Set<String>()
    private(set) var preservesEncryptedSegments = false
    private(set) var hasIFramePlaylist = false
    private var renditions: [String: Rendition] = [:]
    private var segmentRenditions: [String: String] = [:]
    private var activeRendition: String?
    private var lastRequestedSegment: Int?
    private var cacheSuspended = false
    private var preloadedSegments: [URL: URL]
    private let preloadedIdentityVOD: Bool
    private var pendingOpening: WebVideoOpening.PendingSegment?
    private var fullPlaylist: [String] = []
    private var missingFullSegments: Set<String> = []
    private var segmentRanges: [String: [Range<Double>]] = [:]
    var order: [String] = []
    var cachedBytes = 0
    var stopped = false
    var canCacheEntireVideo: Bool { !renditions.isEmpty }
    init(context: VideoPlaybackRequestContext, cacheForPlayback: Bool = false, downloadPackage: URL? = nil,
         detectsAdRanges: Bool = false, opening: WebVideoOpening? = nil, prepared: WebVideoPreloadFiles.Snapshot? = nil,
         pendingOpening: WebVideoOpening.PendingSegment? = nil) {
        let first: WebVideoOpening.Segment?
        if case .hls(_, let segment, _) = opening { first = segment } else { first = nil }
        self.context = context
        self.detectsAdRanges = detectsAdRanges
        self.downloadPackage = downloadPackage
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false; config.httpMaximumConnectionsPerHost = 4
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        session = URLSession(configuration: config)
        self.pendingOpening = pendingOpening
        diskLease = prepared?.directory ?? first?.directory ?? pendingOpening?.directory ?? (cacheForPlayback ? try? VideoPlaybackCacheDirectory(reserving: 0) : nil)
        preloadedIdentityVOD = cacheForPlayback && (first?.encrypted == true || pendingOpening?.encrypted == true)
        preloadedSegments = prepared?.segments ?? [:]
        if let first {
            preloadedSegments[first.url] = first.file
            if let neighbor = first.neighbor, let next = first.next { preloadedSegments[next.url] = neighbor }
        }
        directory = diskLease?.url ?? FileManager.default.temporaryDirectory.appendingPathComponent("SouloHLSPlayback/" + UUID().uuidString)
    }
    func prepare(url: URL, forDownload: Bool = false) async throws -> Bool {
        #if SOULO_ACCEPTANCE
        NSLog("[SouloHLSBridge] probe start")
        #endif
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifestSession: URLSession
        if downloadPackage != nil {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 2
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            manifestSession = URLSession(configuration: config)
        } else {
            manifestSession = session
        }
        defer { if manifestSession !== session { manifestSession.invalidateAndCancel() } }
        resources["index.m3u8"] = Resource(url: url, playlist: true, key: false); names[url] = "index.m3u8"
        var probe = url
        var adPlaylist = url
        var highestDownloadVariant: URL?
        for _ in 0..<4 {
            let (data, response) = try await context.boundedData(for: probe, referrer: context.referrer ?? url, maximumBytes: WebMediaManifestCache.maximumBytes, session: manifestSession)
            #if SOULO_ACCEPTANCE
            NSLog("[SouloHLSBridge] manifest status:%d length:%d prefix:%@", (response as? HTTPURLResponse)?.statusCode ?? -1,
                data.count, data.prefix(12).map { String(format: "%02x", $0) }.joined())
            #endif
            guard let http = response as? HTTPURLResponse, Self.containsWholeResource(http, size: data.count),
                  let text = String(data: data, encoding: .utf8), text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else { return false }
            #if SOULO_ACCEPTANCE
            NSLog("[SouloHLSBridge] manifest bytes:%d", data.count)
            #endif
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !lines.contains(where: { $0.hasPrefix("#EXT-X-BYTERANGE:") }) else { return false }
            let base = http.url ?? probe
            if probe == url {
                hasIFramePlaylist = lines.contains { $0.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:") || $0 == "#EXT-X-I-FRAMES-ONLY" }
            }
            if let i = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }), i+1 < lines.count {
                if forDownload, probe == url, context.manifests[probe] != nil {
                    highestDownloadVariant = lines.indices.compactMap { index -> (URL, Int)? in
                        guard lines[index].hasPrefix("#EXT-X-STREAM-INF:"), index + 1 < lines.count,
                              let target = resolve(lines[index + 1], base: base) else { return nil }
                        let bandwidth = AuthenticatedHLSDownloadService.attributes(lines[index])["BANDWIDTH"].flatMap(Int.init) ?? 0
                        return (target, bandwidth)
                    }.max(by: { $0.1 < $1.1 })?.0
                }
                if downloadPackage != nil {
                    guard lines.filter({ $0.hasPrefix("#EXT-X-STREAM-INF:") }).count == 1,
                          !lines.contains(where: { $0.hasPrefix("#EXT-X-MEDIA:") || $0.hasPrefix("#EXT-X-SESSION-KEY:") })
                    else { return false }
                }
                let name = name(for: probe, playlist: true, key: false)
                let cacheVariants = diskLease != nil && !lines.contains { $0.hasPrefix("#EXT-X-MEDIA:") || $0.hasPrefix("#EXT-X-SESSION-KEY:") }
                try rewrite(text, base: base, cacheVariants: cacheVariants).write(to: directory.appendingPathComponent(name), options: .atomic)
                ready[name] = directory.appendingPathComponent(name)
                guard let child = resolve(lines[i+1], base: base) else { return false }
                if detectsAdRanges, probe == url,
                   HLSAdTimeline.knownAdVariant(lines, source: url, response: base) == child { adPlaylist = child }
                probe = child
                continue
            }
            guard lines.contains("#EXT-X-ENDLIST") else { return false }
            if detectsAdRanges, probe == adPlaylist {
                // Read only. Caching and playback still consume the original timeline.
                adInspection = HLSAdInspection(lines: lines, source: probe, response: base, context: context)
            }
            guard let line = lines.first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
                  let segment = resolve(line, base: base) else { return false }
            let keys = lines.filter { $0.hasPrefix("#EXT-X-KEY:") }
            if keys.contains(where: { AuthenticatedHLSDownloadService.attributes($0)["METHOD"] != "NONE" }) {
                // Reuse either a captured one-use text playlist or the verified VOD
                // opening. No change to download eligibility or key handling.
                guard probe == url, downloadPackage == nil, context.manifests[probe] == text,
                      probe.pathExtension.lowercased() == "txt" || (!forDownload && preloadedIdentityVOD),
                      !lines.contains(where: { $0.hasPrefix("#EXT-X-MAP:") || $0.hasPrefix("#EXT-X-SESSION-KEY:") }),
                      keys.allSatisfy({ line in
                          let attributes = AuthenticatedHLSDownloadService.attributes(line)
                          if attributes["METHOD"] == "NONE" { return true }
                          guard attributes["METHOD"] == "AES-128", (attributes["KEYFORMAT"] ?? "identity") == "identity",
                                let uri = attributes["URI"], !uri.isEmpty, resolve(uri, base: base) != nil else { return false }
                          return true
                      }) else { return false }
                if forDownload { return true }
                preservesEncryptedSegments = true
                let file = directory.appendingPathComponent("index.m3u8")
                try rewrite(text, base: base).write(to: file, options: .atomic)
                ready["index.m3u8"] = file
                return true
            }
            if forDownload, lines.contains("#EXT-X-DISCONTINUITY") {
                // Preserve every section in a finite stream when its timestamps or codec change.
                return true
            }
            // A master observed in WebKit can advertise the wrong program as its highest rendition.
            // Xigua reproducer: https://www.cnxgct.com/video/doupocangqiongnianfanguoyu-tiancantudou/hJAQn8npav.html
            if let highestDownloadVariant, highestDownloadVariant != probe,
               let duration = HLSDownloadTimeline.duration(of: text),
               let highestDuration = await downloadVariantDuration(at: highestDownloadVariant),
               !HLSDownloadTimeline.match(duration, highestDuration) {
                return true
            }
            let playlistName = name(for: probe, playlist: true, key: false)
            if let downloadPackage {
                guard !lines.contains(where: { $0.hasPrefix("#EXT-X-MAP:") }),
                      let cached = Self.downloadedFragments(in: downloadPackage, matching: lines, base: base)
                else { return false }
                let localPlaylist = directory.appendingPathComponent(playlistName)
                try rewrite(text, base: base).write(to: localPlaylist, options: .atomic)
                ready[playlistName] = localPlaylist
                var linked = 0
                for (url, file) in cached {
                    guard let name = names[url] else { continue }
                    let local = directory.appendingPathComponent(name)
                    do {
                        try FileManager.default.linkItem(at: file, to: local)
                        ready[name] = local
                        linked += 1
                    } catch { continue }
                }
                return linked > 0
            }
            let cacheRendition = diskLease != nil && (probe == url || cacheablePlaylists.contains(playlistName)) ? playlistName : nil
            if let cacheRendition {
                let rewritten = try rewrite(text, base: base, cacheRendition: cacheRendition)
                if renditions[cacheRendition] != nil {
                    let file = directory.appendingPathComponent(playlistName)
                    try rewritten.write(to: file, options: .atomic)
                    ready[playlistName] = file
                    return true
                }
            }
            let signed = URLComponents(url: probe, resolvingAgainstBaseURL: false)?.queryItems?.contains {
                ["time", "timestamp", "expires", "deadline", "token", "sign", "signature", "auth_key", "auth"].contains($0.name.lowercased())
            } == true
            // A verified text playlist may be a one-use URL. Reuse it for
            // both AVPlayer and segment downloads, even if Range is rejected.
            if context.manifests[probe] != nil, signed || probe.pathExtension.lowercased() == "txt" {
                try rewrite(text, base: base).write(to: directory.appendingPathComponent(playlistName), options: .atomic)
                ready[playlistName] = directory.appendingPathComponent(playlistName)
                return true
            }
            var request = await context.resourceRequest(for: segment, referrer: context.referrer ?? url)
            request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
            let delegate = await VideoResourceRedirectDelegate(context: context, referrer: context.referrer ?? url, range: "bytes=0-2047")
            let (stream, head) = try await session.bytes(for: request, delegate: delegate)
            defer { stream.task.cancel() }
            #if SOULO_ACCEPTANCE
            NSLog("[SouloHLSBridge] segment status:%d", (head as? HTTPURLResponse)?.statusCode ?? -1)
            #endif
            guard let status = head as? HTTPURLResponse, (200...299).contains(status.statusCode) else { return false }
            var prefix = Data()
            for try await byte in stream { prefix.append(byte); if prefix.count >= 2048 { break } }
            #if SOULO_ACCEPTANCE
            NSLog("[SouloHLSBridge] prefix count:%d offset:%d", prefix.count, HLSTransportPrefix.offset(in: prefix) ?? -1)
            #endif
            guard HLSTransportPrefix.offset(in: prefix) != nil else { return false }
            try rewrite(text, base: base).write(to: directory.appendingPathComponent(playlistName), options: .atomic)
            ready[playlistName] = directory.appendingPathComponent(playlistName)
            return true
        }
        return false
    }

    private func downloadVariantDuration(at url: URL) async -> Double? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 3
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }
        guard let (data, response) = try? await context.boundedData(for: url,
                referrer: context.referrer ?? context.url, maximumBytes: WebMediaManifestCache.maximumBytes, session: probeSession),
              let http = response as? HTTPURLResponse, Self.containsWholeResource(http, size: data.count),
              let text = String(data: data, encoding: .utf8), text.hasPrefix("#EXTM3U"),
              text.split(whereSeparator: \.isNewline).contains("#EXT-X-ENDLIST") else { return nil }
        return HLSDownloadTimeline.duration(of: text)
    }

    private static func downloadedFragments(in package: URL, matching lines: [String], base: URL) -> [URL: URL]? {
        func segments(_ lines: [String]) -> [(String, Double)] {
            var duration: Double?
            var result: [(String, Double)] = []
            for line in lines {
                if line.hasPrefix("#EXTINF:") { duration = Double(line.dropFirst(8).prefix { $0 != "," }) }
                else if !line.isEmpty, !line.hasPrefix("#"), let seconds = duration,
                        seconds.isFinite, seconds > 0, seconds <= 600 {
                    result.append((line, seconds)); duration = nil
                }
            }
            return result
        }
        let playlist = segments(lines)
        guard !playlist.isEmpty, playlist.count <= 10_000,
              Set(playlist.map(\.0)).count == playlist.count,
              playlist.count == lines.filter({ $0.hasPrefix("#EXTINF:") }).count,
              let folders = try? FileManager.default.contentsOfDirectory(at: package, includingPropertiesForKeys: [.isDirectoryKey])
        else { return nil }
        // A discontinuity can shift the system cache's timeline relative to
        // EXTINF. For those later ranges, leave segment resolution to the origin.
        var uninterruptedCount = 0
        for line in lines {
            if line == "#EXT-X-DISCONTINUITY", uninterruptedCount > 0 { break }
            if line.hasPrefix("#EXTINF:") { uninterruptedCount += 1 }
        }
        for folder in folders.prefix(32) where folder.lastPathComponent != "Data" {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                  let manifest = files.first(where: { $0.pathExtension == "m3u8" }),
                  let manifestInfo = try? manifest.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                  manifestInfo.isSymbolicLink != true, (manifestInfo.fileSize ?? Int.max) <= 2 * 1024 * 1024,
                  let text = try? String(contentsOf: manifest, encoding: .utf8) else { continue }
            let stored = segments(text.replacingOccurrences(of: "\0", with: "").components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            guard stored.count == playlist.count, zip(stored, playlist).allSatisfy({ $0.0 == $1.0 && abs($0.1 - $1.1) < 0.001 })
            else { continue }
            var starts: [Int: (url: URL, duration: Double)] = [:]
            var offset = 0.0
            for (name, duration) in playlist.prefix(uninterruptedCount) {
                if let url = URL(string: name, relativeTo: base)?.absoluteURL {
                    starts[Int((offset * 100).rounded())] = (url, duration)
                }
                offset += duration
            }
            var result: [URL: URL] = [:]
            for file in files where file.pathExtension == "frag" {
                let fields = file.deletingPathExtension().lastPathComponent.split(separator: "_")
                guard fields.count == 3, fields[1] == "(0)",
                      let time = Double(fields[0].dropFirst().dropLast()), time.isFinite, time >= 0, time <= offset,
                      let segment = starts[Int((time * 100).rounded())],
                      let duration = Double(fields[2].dropFirst().dropLast()), abs(duration - segment.duration) < 0.02,
                      let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                      info.isSymbolicLink != true, let size = info.fileSize, size >= 564, size.isMultiple(of: 188),
                      let handle = try? FileHandle(forReadingFrom: file)
                else { continue }
                defer { try? handle.close() }
                guard let header = try? handle.read(upToCount: 377), header.count == 377,
                      header[0] == 0x47, header[188] == 0x47, header[376] == 0x47 else { continue }
                result[segment.url] = file
            }
            if !result.isEmpty { return result }
        }
        return nil
    }
    private func resolve(_ raw: String, base: URL) -> URL? {
        guard let value = URL(string: raw, relativeTo: base)?.absoluteURL,
              ["http","https"].contains(value.scheme?.lowercased() ?? ""), value.user == nil, value.password == nil else { return nil }
        return value
    }
    private func name(for url: URL, playlist: Bool, key: Bool) -> String {
        if let old = names[url] { return old }
        let ext = playlist ? "m3u8" : key ? "key" : ["mp4","m4s","m4a","cmfv","cmfa"].contains(url.pathExtension.lowercased()) ? url.pathExtension.lowercased() : "ts"
        let name = "r\(resources.count).\(ext)"
        names[url] = name; resources[name] = Resource(url: url, playlist: playlist, key: key)
        return name
    }
    private func rewrite(_ text: String, base: URL, cacheRendition: String? = nil, cacheVariants: Bool = false) throws -> Data {
        guard resources.count < 10_000 else { throw URLError(.dataLengthExceedsMaximum) }
        let regex = try NSRegularExpression(pattern: #"URI="([^"]+)""#)
        let prefetchable = text.contains("#EXT-X-ENDLIST") && !text.contains("#EXT-X-BYTERANGE")
        var expectsPlaylist = false, expectsSegment = false, output: [String] = [], segments: [String] = []
        var segmentDuration: Double?, durations: [Double?] = [], initializations: [String] = []
        let storeFullPlaylist = cacheRendition != nil && prefetchable && !text.contains("#EXT-X-GAP")
            && !text.contains("#EXT-X-MEDIA:") && !text.contains("#EXT-X-I-FRAMES-ONLY")
            && !text.components(separatedBy: .newlines).contains {
                let line = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return (line.hasPrefix("#EXT-X-KEY:") && !line.contains("METHOD=NONE"))
                    || (line.hasPrefix("#EXT-X-MAP:") && line.contains("BYTERANGE="))
            }
        for raw in text.components(separatedBy: .newlines) {
            guard resources.count < 10_000 else { throw URLError(.dataLengthExceedsMaximum) }
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#") {
                var rewritten = line
                for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).reversed() {
                    guard let range = Range(match.range(at: 1), in: line), let target = resolve(String(line[range]), base: base) else { continue }
                    let playlist = line.hasPrefix("#EXT-X-MEDIA:") || line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:")
                    let key = line.hasPrefix("#EXT-X-KEY:") || line.hasPrefix("#EXT-X-SESSION-KEY:")
                    let resourceName = name(for: target, playlist: playlist, key: key)
                    if line.hasPrefix("#EXT-X-MAP:"), !line.contains("BYTERANGE=") { initializations.append(resourceName) }
                    rewritten.replaceSubrange(range, with: resourceName)
                }
                output.append(rewritten); if line.hasPrefix("#EXT-X-STREAM-INF:") { expectsPlaylist = true }
                if line.hasPrefix("#EXTINF:") {
                    expectsSegment = true
                    if storeFullPlaylist {
                        let value = line.dropFirst("#EXTINF:".count).prefix { $0 != "," }
                        segmentDuration = Double(value.trimmingCharacters(in: .whitespaces))
                    }
                }
            } else if !line.isEmpty {
                guard let target = resolve(line, base: base) else { throw URLError(.badURL) }
                let name = name(for: target, playlist: expectsPlaylist, key: false)
                output.append(name)
                if expectsPlaylist, cacheVariants { cacheablePlaylists.insert(name) }
                if expectsSegment, !expectsPlaylist {
                    segments.append(name)
                    mediaSegments.insert(name)
                    if let local = preloadedSegments.removeValue(forKey: target) { register(local, name: name) }
                    if storeFullPlaylist { durations.append(segmentDuration) }
                }
                expectsPlaylist = false; expectsSegment = false; segmentDuration = nil
            } else { output.append(line) }
        }
        if prefetchable {
            for (current, next) in zip(segments, segments.dropFirst()) where current != next {
                successors[current, default: []].insert(next)
            }
        }
        if let cacheRendition, storeFullPlaylist, !segments.isEmpty, Set(initializations).count <= 1,
           !text.contains("#EXT-X-MAP:") || !initializations.isEmpty {
            let lengths = durations.compactMap { $0 }.filter { $0.isFinite && $0 > 0 }
            let duration = lengths.reduce(0, +)
            if lengths.count == segments.count, duration.isFinite {
                var start = 0.0
                var ranges: [String: [Range<Double>]] = [:]
                for (name, length) in zip(segments, lengths) {
                    let end = start + length
                    if end > start { ranges[name, default: []].append(start..<end) }
                    if segmentRenditions[name] == nil { segmentRenditions[name] = cacheRendition }
                    start = end
                }
                let initialization = initializations.first
                renditions[cacheRendition] = Rendition(files: Array(initializations.prefix(1)) + segments,
                    ranges: ranges, initialization: initialization)
            }
        }
        return Data(output.joined(separator: "\n").utf8)
    }

    private func register(_ file: URL, name: String) {
        guard ready[name] == nil else { return }
        ready[name] = file
        order.append(name)
        cachedBytes += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    // The user can enter fullscreen while the speculative writer is still
    // running. Seal once, then publish only complete files for this playlist.
    func adopt(_ snapshot: WebVideoPreloadFiles.Snapshot) {
        guard !stopped, snapshot.directory === diskLease else { return }
        for (url, file) in snapshot.segments {
            guard let name = names[url], mediaSegments.contains(name) else { continue }
            register(file, name: name)
        }
    }

    /// Reuse a single unambiguous VOD segment. A preview must not switch
    /// renditions, move the playback cursor or start sequential prefetch.
    func previewSegment(at seconds: Double) async -> (file: URL, start: Double)? {
        guard !stopped, !Task.isCancelled, !hasIFramePlaylist, !preservesEncryptedSegments,
              !cacheSuspended, cacheablePlaylists.count <= 1, renditions.count == 1,
              let rendition = renditions.values.first, rendition.initialization == nil,
              let (name, ranges) = rendition.ranges.first(where: { $0.value.contains { $0.contains(seconds) } }),
              let range = ranges.first(where: { $0.contains(seconds) }), range.upperBound - range.lowerBound <= 15,
              name.hasSuffix(".ts") else { return nil }
        // One old transfer can still be shared with playback after a change
        // of target. Leave a slot for the new position, and always allow hits.
        guard previewReads < 2 || ready[name] != nil else { return nil }
        previewReads += 1
        defer { previewReads -= 1 }
        guard let file = try? await loadedFile(name), !Task.isCancelled, !stopped, file.isFileURL,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        // A .ts suffix alone doesn't identify the payload. Don't pass a
        // playlist, HTML or encrypted response to the standalone demuxer.
        guard let header = try? handle.read(upToCount: 5 * 188), header.count == 5 * 188,
              (0..<5).allSatisfy({ header[188 * $0] == 0x47 && header[188 * $0 + 3] & 0x30 != 0 }) else { return nil }
        return (file, range.lowerBound)
    }

    func file(_ name: String, preview: Bool) async throws -> URL? {
        // Share bytes and in-flight work, never the playback cursor. A scrub
        // must not cancel the current prefetch or warm a different rendition.
        if preview { return try await loadedFile(name) }
        selectRendition(for: name)
        trimFullCacheIfNeeded(keeping: name)
        let segment = fullPlaylist.firstIndex(of: name)
        if let index = segment {
            if let previous = lastRequestedSegment, abs(index - previous) > 2 {
                cancelPrefetch()
                // A cached target can be immediately followed by a slow request.
                // Warm its neighbours in parallel even on a cache hit.
                if !missingFullSegments.isEmpty {
                    startFullPrefetch(at: index, afterSeek: true)
                }
            }
            lastRequestedSegment = index
        }
        let revision = prefetchRevision
        guard let file = try await loadedFile(name) else { return nil }
        if let index = order.firstIndex(of: name) { order.remove(at: index); order.append(name) }
        // A request from before a seek or rendition switch can finish last.
        // Keep its bytes, but never let it restart the old prefetch sequence.
        guard revision == prefetchRevision, prefetch == nil, !stopped else { return file }
        if !missingFullSegments.isEmpty, let index = segment {
            startFullPrefetch(at: index, afterSeek: false)
        } else if let choices = successors[name], choices.count == 1, let next = choices.first,
           ready[next] == nil, pending[next] == nil {
            // Warm one segment of the requested rendition. Prefetch shares the
            // same in-flight request and bounded cache as a decoder request.
            prefetch = Task(priority: .utility) {
                defer { if prefetchRevision == revision { prefetch = nil } }
                _ = try? await loadedFile(next)
            }
        }
        return file
    }

    private func startFullPrefetch(at index: Int, afterSeek: Bool) {
        let revision = prefetchRevision
        let playlist = fullPlaylist
        let name = playlist[index]
        prefetch = Task(priority: .utility) {
            defer { if prefetchRevision == revision { prefetch = nil } }
            do {
                // The decoder can request several consecutive segments before
                // reaching the target frame. Wait out rapid taps, then overlap
                // at most two nearby downloads with the decoder's own request.
                if afterSeek, let start = segmentRanges[name]?.first?.lowerBound {
                    try await Task.sleep(for: .milliseconds(120))
                    // Bound by both time and count. The last segment can be
                    // useful on its own, especially for long segments near EOF.
                    let nearby = playlist[(index + 1)...].prefix(8).prefix { segment in
                        guard let time = segmentRanges[segment]?.first?.lowerBound else { return false }
                        return time > start && time - start <= 16
                    }
                    for i in stride(from: nearby.startIndex, to: nearby.endIndex, by: 2) {
                        guard !Task.isCancelled, !fullPlaylist.isEmpty else { return }
                        async let first = loadedFile(nearby[i])
                        if i + 1 < nearby.endIndex { _ = try await loadedFile(nearby[i + 1]) }
                        _ = try await first
                    }
                }
                for offset in 0..<playlist.count {
                    guard !Task.isCancelled, !fullPlaylist.isEmpty else { return }
                    let next = playlist[(index + offset) % playlist.count]
                    guard ready[next] == nil else { continue }
                    trimFullCacheIfNeeded(keeping: name)
                    guard !fullPlaylist.isEmpty else { return }
                    try await Task.sleep(for: .milliseconds(120))
                    _ = try await loadedFile(next)
                }
            } catch { /* Decoder requests can retry a failed prefetch. */ }
        }
    }

    private func cancelPrefetch() {
        prefetchRevision += 1
        prefetch?.cancel(); prefetch = nil
    }

    private func selectRendition(for name: String) {
        guard segmentRanges[name] == nil, mediaSegments.contains(name) else { return }
        let revision = segmentRenditions[name]
        guard revision != activeRendition else { return }
        cancelPrefetch()
        activeRendition = revision
        lastRequestedSegment = nil
        let rendition = revision.flatMap { renditions[$0] }
        fullPlaylist = cacheSuspended ? [] : rendition?.files ?? []
        missingFullSegments = Set(fullPlaylist.filter { ready[$0] == nil })
        segmentRanges = rendition?.ranges ?? [:]
        publishRenditionCoverage()
    }

    private var activeInitialization: String? { activeRendition.flatMap { renditions[$0]?.initialization } }

    private func publishRenditionCoverage() {
        let initialized = activeInitialization.map { ready[$0] != nil } ?? true
        let cached = initialized ? segmentRanges.filter { ready[$0.key] != nil } : [:]
        transfer.selectCachedRendition(cached, complete: !fullPlaylist.isEmpty && missingFullSegments.isEmpty)
    }

    private func trimFullCacheIfNeeded(keeping name: String) {
        guard !fullPlaylist.isEmpty, diskLease?.hasHeadroom == false else { return }
        cacheSuspended = true
        fullPlaylist = []; missingFullSegments = []
        transfer.invalidateCompletion()
        trimRollingCache(keeping: name)
    }

    private func trimRollingCache(keeping name: String) {
        while (cachedBytes > 64 * 1024 * 1024 || order.count > 16), let index = order.firstIndex(where: { $0 != name }) {
            let old = order.remove(at: index)
            if let file = ready.removeValue(forKey: old) {
                if old == activeInitialization { publishRenditionCoverage() }
                else { transfer.setCachedSegment(old, ranges: nil) }
                cachedBytes -= (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func loadedFile(_ name: String) async throws -> URL? {
        try Task.checkCancellation()
        guard !stopped, let resource = resources[name] else { return nil }
        if let file = ready[name] {
            if FileManager.default.fileExists(atPath: file.path) { return file }
            ready.removeValue(forKey: name)
            order.removeAll { $0 == name }
            if fullPlaylist.contains(name) { missingFullSegments.insert(name); transfer.invalidateCompletion() }
            if name == activeInitialization { publishRenditionCoverage() }
            else { transfer.setCachedSegment(name, ranges: nil) }
        }
        if let task = pending[name] { return try await task.value }
        let task = Task { try await materialize(resource, name: name) }
        pending[name] = task
        defer { pending[name] = nil }
        return try await task.value
    }

    private func downloadSegment(_ resource: Resource) async throws -> (URL, URLResponse, ContinuousClock.Instant) {
        func fetch() async throws -> (URL, URLResponse, ContinuousClock.Instant) {
            let started = ContinuousClock.now
            let (file, response) = try await context.download(for: resource.url, referrer: context.referrer ?? context.url,
                range: nil, session: session)
            return (file, response, started)
        }
        do {
            let result = try await fetch()
            guard !resource.key, let http = result.1 as? HTTPURLResponse,
                  [408, 500, 502, 503, 504].contains(http.statusCode),
                  http.value(forHTTPHeaderField: "Retry-After") == nil else { return result }
            try? FileManager.default.removeItem(at: result.0)
        } catch let error as URLError where !resource.key && [.networkConnectionLost, .timedOut, .cannotConnectToHost].contains(error.code) {
            try Task.checkCancellation()
        }
        try await Task.sleep(for: .milliseconds(350))
        return try await fetch()
    }

    private func materialize(_ resource: Resource, name: String) async throws -> URL {
        if !resource.key, !resource.playlist, let opening = pendingOpening, opening.url == resource.url {
            let segment = try? await opening.task.value
            pendingOpening = nil
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            if let segment, segment.validUntil > .now {
                register(segment.file, name: name)
                if missingFullSegments.remove(name) != nil { publishRenditionCoverage() }
                return segment.file
            }
        }
        let target = directory.appendingPathComponent(name)
        if resource.playlist {
            let (data, response) = try await context.boundedData(for: resource.url, referrer: context.referrer ?? context.url, maximumBytes: WebMediaManifestCache.maximumBytes, session: session)
            guard let http = response as? HTTPURLResponse, Self.containsWholeResource(http, size: data.count),
                  let text = String(data: data, encoding: .utf8), text.hasPrefix("#EXTM3U") else { throw URLError(.cannotParseResponse) }
            let cacheRendition = cacheablePlaylists.contains(name) ? name : nil
            try rewrite(text, base: http.url ?? resource.url, cacheRendition: cacheRendition).write(to: target, options: .atomic)
        } else {
            let (temporary, response, started) = try await downloadSegment(resource)
            let finished = ContinuousClock.now
            defer { try? FileManager.default.removeItem(at: temporary) }
            let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard let http = response as? HTTPURLResponse, Self.containsWholeResource(http, size: size),
                  !["text/html","application/json"].contains(http.mimeType?.lowercased() ?? "") else { throw URLError(.badServerResponse) }
            // Disk-backed playback caches can store segments larger than the
            // temporary rolling bridge's per-resource limit.
            guard size > 0, diskLease != nil || size <= 32 * 1024 * 1024,
                  !resource.key || size == 16 else { throw URLError(.dataLengthExceedsMaximum) }
            if !resource.key {
                if !preservesEncryptedSegments { _ = try HLSTransportPrefix.normalizeFile(temporary) }
                if (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity" {
                    transfer.record(bytes: Int64(size), started: started, finished: finished)
                }
            }
            let storedSize = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? size
            try FileManager.default.moveItem(at: temporary, to: target)
            cachedBytes += storedSize; order.append(name)
        }
        try Task.checkCancellation(); guard !stopped else { throw CancellationError() }
        ready[name] = target
        trimFullCacheIfNeeded(keeping: name)
        if fullPlaylist.isEmpty { trimRollingCache(keeping: name) }
        let finished = missingFullSegments.remove(name) != nil && missingFullSegments.isEmpty
        if name == activeInitialization { publishRenditionCoverage() }
        else {
            if let range = segmentRanges[name], activeInitialization.map({ ready[$0] != nil }) ?? true {
                transfer.setCachedSegment(name, ranges: range)
            }
            if finished { transfer.markComplete() }
        }
        return target
    }

    private static func containsWholeResource(_ response: HTTPURLResponse, size: Int) -> Bool {
        let range = response.value(forHTTPHeaderField: "Content-Range")
        if response.statusCode == 200, range == nil { return true }
        // Some origins send 206 without a Range request. Count the segment
        // only if the stored bytes cover the entire advertised resource.
        guard response.statusCode == 206, size > 0, let range,
              (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity" else { return false }
        return range.trimmingCharacters(in: .whitespaces).lowercased() == "bytes 0-\(size - 1)/\(size)"
    }

    func stop() async {
        guard !stopped else { return }
        stopped = true
        pendingOpening?.task.cancel()
        pendingOpening = nil
        cancelPrefetch()
        let downloads = Array(pending.values)
        for download in downloads { download.cancel() }
        // Request creation can be suspended on the main actor. Invalidate
        // only after cancelled requests have finished using the session.
        for download in downloads { _ = await download.result }
        session.invalidateAndCancel(); try? FileManager.default.removeItem(at: directory)
    }
}

private final class DecoratedHLSLease: @unchecked Sendable {
    let resources: DecoratedHLSResources
    let server: TorrentStreamServer
    let canCacheEntireVideo: Bool
    let adInspection: HLSAdInspection?
    init(resources: DecoratedHLSResources, server: TorrentStreamServer, canCacheEntireVideo: Bool, adInspection: HLSAdInspection?) {
        self.resources = resources; self.server = server; self.canCacheEntireVideo = canCacheEntireVideo
        self.adInspection = adInspection
    }
    deinit { server.stop(); let resources = resources; Task { await resources.stop() } }
}

@MainActor enum HLSPlaybackBridge {
    private static var leaseKey: UInt8 = 0
    private static var directAdInspectionKey: UInt8 = 0
    static func usesLocalBridge(_ asset: AVURLAsset) -> Bool {
        objc_getAssociatedObject(asset, &leaseKey) != nil
    }
    static func scrubAsset(for asset: AVURLAsset) -> AVURLAsset {
        guard let lease = objc_getAssociatedObject(asset, &leaseKey) as? DecoratedHLSLease else { return asset }
        let preview = AVURLAsset(url: lease.server.previewPlaylistURL)
        objc_setAssociatedObject(preview, &leaseKey, lease, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return preview
    }
    /// A direct stream hasn't been inspected. Never fetch a playlist just to probe for thumbnails.
    static func hasIFramePlaylist(_ asset: AVURLAsset) async -> Bool? {
        guard let lease = objc_getAssociatedObject(asset, &leaseKey) as? DecoratedHLSLease else { return nil }
        return await lease.resources.hasIFramePlaylist
    }
    static func previewSegment(_ asset: AVURLAsset, at seconds: Double) async -> (file: URL, start: Double)? {
        guard let lease = objc_getAssociatedObject(asset, &leaseKey) as? DecoratedHLSLease else { return nil }
        return await lease.resources.previewSegment(at: seconds)
    }
    /// Only the validated standalone identity AES-128 playlist uses this path.
    static func usesIdentityEncryption(_ asset: AVURLAsset) async -> Bool {
        guard let lease = objc_getAssociatedObject(asset, &leaseKey) as? DecoratedHLSLease else { return false }
        return await lease.resources.preservesEncryptedSegments
    }
    static func canCacheEntireVideo(_ asset: AVURLAsset) -> Bool {
        (objc_getAssociatedObject(asset, &leaseKey) as? DecoratedHLSLease)?.canCacheEntireVideo == true
    }
    static func loadingStatus(_ asset: AVURLAsset) -> VideoLoadingStatus? {
        transfer(for: asset)?.status
    }
    static func transfer(for asset: AVURLAsset) -> VideoPlaybackTransfer? {
        (objc_getAssociatedObject(asset, &leaseKey) as? DecoratedHLSLease)?.resources.transfer
    }
    static func adTimeline(for asset: AVURLAsset) -> HLSAdTimeline? {
        guard case .confirmed(let timeline) = adInspection(for: asset) else { return nil }
        return timeline
    }
    static func adInspection(for asset: AVURLAsset) -> HLSAdInspection? {
        (objc_getAssociatedObject(asset, &leaseKey) as? DecoratedHLSLease)?.adInspection
            ?? (objc_getAssociatedObject(asset, &directAdInspectionKey) as? HLSAdInspection)
    }

    static func directAssetWithAdRanges(for resource: WebMediaResource, webView: WKWebView?) async -> AVURLAsset? {
        let url = resource.url
        guard resource.delivery == .hls, HLSAdTimeline.canInspect(url) else { return nil }
        let context = await VideoPlaybackRequestContext.load(url: url, pageURL: resource.sourcePageURL, webView: webView)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 2.5
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func readPlaylist(_ address: URL) async -> (lines: [String], responseURL: URL)? {
            guard let (data, response) = try? await context.boundedData(for: address, referrer: url, maximumBytes: 1024 * 1024, session: session),
                  let http = response as? HTTPURLResponse, http.statusCode == 200, let finalURL = http.url,
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return (text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }, finalURL)
        }
        guard var playlist = await readPlaylist(url) else { return nil }
        var source = url
        if let variant = HLSAdTimeline.knownAdVariant(playlist.lines, source: url, response: playlist.responseURL) {
            guard !Task.isCancelled, let media = await readPlaylist(variant) else { return nil }
            source = variant
            playlist = media
        }
        guard let inspection = HLSAdInspection(lines: playlist.lines, source: source, response: playlist.responseURL, context: context),
              !Task.isCancelled else { return nil }
        let asset = directAdAsset(for: resource, context: context, inspection: inspection)
        guard let (playable, duration) = try? await asset.load(.isPlayable, .duration), playable,
              abs(duration.seconds - inspection.duration) < 0.75, !Task.isCancelled else { return nil }
        return asset
    }

    static func directAdAsset(for resource: WebMediaResource, context: VideoPlaybackRequestContext,
                              inspection: HLSAdInspection) -> AVURLAsset {
        var options = WebResourceMediaService.assetOptions(for: resource)
        options[AVURLAssetHTTPUserAgentKey] = context.userAgent
        if !context.cookies.isEmpty { options[AVURLAssetHTTPCookiesKey] = context.cookies }
        let asset = AVURLAsset(url: resource.url, options: options)
        objc_setAssociatedObject(asset, &directAdInspectionKey, inspection, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return asset
    }
    static func prefersSegmentDownload(resource: WebMediaResource, webView: WKWebView?) async -> Bool {
        guard resource.delivery == .hls else { return false }
        let context = await VideoPlaybackRequestContext.load(url: resource.url, pageURL: resource.sourcePageURL, webView: webView)
        let resources = DecoratedHLSResources(context: context)
        let needed = (try? await resources.prepare(url: resource.url, forDownload: true)) == true
        await resources.stop()
        return needed
    }
    static func assetUsingDownloadCache(context: VideoPlaybackRequestContext, package: URL) async -> AVURLAsset? {
        await makeAsset(resources: DecoratedHLSResources(context: context, downloadPackage: package), url: context.url)
    }
    static func assetIfNeeded(resource: WebMediaResource, webView: WKWebView?, cacheForPlayback: Bool = false,
                              detectsAdRanges: Bool = false) async -> AVURLAsset? {
        #if SOULO_ACCEPTANCE
        NSLog("[SouloHLSBridge] asset delivery:%@", resource.delivery.rawValue)
        #endif
        guard resource.delivery == .hls, ["http","https"].contains(resource.url.scheme?.lowercased() ?? "") else { return nil }
        var context = await VideoPlaybackRequestContext.load(url: resource.url, pageURL: resource.sourcePageURL, webView: webView)
        context.playbackPage = webView
        let opening = cacheForPlayback && VideoPlaybackPreferences.preloadsVideo()
            ? WebVideoPreloader.shared.take(for: context, in: webView) : nil
        if let opening, let asset = opening.hlsAsset {
            guard opening.detectsAdRanges == detectsAdRanges else {
                return await playbackAsset(for: resource, context: context, cacheForPlayback: cacheForPlayback,
                                           detectsAdRanges: detectsAdRanges, opening: nil)
            }
            if let webView, let text = context.manifests[context.url] {
                _ = WebMediaManifestCache.wasUsedForPlayback(context.url, text: text, webView: webView)
            }
            if let files = opening.files { await adopt(files, into: asset) }
            return asset
        }
        return await playbackAsset(for: resource, context: context, cacheForPlayback: cacheForPlayback,
                                   detectsAdRanges: detectsAdRanges, opening: opening?.opening, files: opening?.files,
                                   pending: opening?.pending)
    }

    static func adopt(_ files: WebVideoPreloadFiles, into asset: AVURLAsset) async {
        guard let lease = objc_getAssociatedObject(asset, &leaseKey) as? DecoratedHLSLease,
              let snapshot = await files.seal() else { return }
        await lease.resources.adopt(snapshot)
    }

    static func playbackAsset(for resource: WebMediaResource, context: VideoPlaybackRequestContext,
                              cacheForPlayback: Bool, detectsAdRanges: Bool, opening: WebVideoOpening?,
                              files: WebVideoPreloadFiles? = nil, pending: WebVideoOpening.PendingSegment? = nil) async -> AVURLAsset? {
        var context = context
        if case .hls(let text, _, _) = opening { context.manifests[context.url] = text }
        let resources = DecoratedHLSResources(context: context, cacheForPlayback: cacheForPlayback,
            detectsAdRanges: detectsAdRanges, opening: opening, prepared: await files?.seal(), pendingOpening: pending)
        if let bridged = await makeAsset(resources: resources, url: resource.url) { return bridged }
        // Private browsing and regular unwrapped TS can use AVPlayer directly.
        // Keep the ranges from the list already read by the bridge's probe.
        guard let inspection = await resources.adInspection, !Task.isCancelled else { return nil }
        return directAdAsset(for: resource, context: context, inspection: inspection)
    }

    private static func makeAsset(resources: DecoratedHLSResources, url: URL) async -> AVURLAsset? {
        do {
            guard try await resources.prepare(url: url) else { await resources.stop(); return nil }
            try Task.checkCancellation()
            let server = try await TorrentStreamServer.startHLSResources { [weak resources] name, preview in
                try await resources?.file(name, preview: preview)
            }
            let asset = AVURLAsset(url: server.url)
            let lease = await DecoratedHLSLease(resources: resources, server: server,
                                               canCacheEntireVideo: resources.canCacheEntireVideo, adInspection: resources.adInspection)
            objc_setAssociatedObject(asset, &leaseKey, lease, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return asset
        } catch {
            #if SOULO_ACCEPTANCE
            NSLog("[SouloHLSBridge] probe error:%@", String(describing: error))
            #endif
            await resources.stop(); return nil
        }
    }
}
