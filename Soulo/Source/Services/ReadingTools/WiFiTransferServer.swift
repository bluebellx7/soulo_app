import Foundation
import Network
import CryptoKit
import UIKit
import ZipArchive

struct TransferHTTPHead {
    let method: String
    let target: String
    let headers: [String: String]
    let length: Int
    static func parse(_ data: Data) throws -> TransferHTTPHead {
        guard data.count <= 16384, let text = String(data: data, encoding: .utf8) else { throw ReadingToolError.invalid }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2] == "HTTP/1.1", ["GET", "POST", "PUT"].contains(String(first[0])), first[1].hasPrefix("/") else { throw ReadingToolError.invalid }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("\t") else { throw ReadingToolError.invalid }
            let key = line[..<colon].lowercased()
            guard headers[key] == nil else { throw ReadingToolError.invalid }
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { throw ReadingToolError.invalid }
        let length = headers["content-length"].flatMap(Int.init) ?? 0
        guard length >= 0, headers["content-length"].map({ Int($0) != nil }) != false else { throw ReadingToolError.invalid }
        if first[0] != "GET", headers["content-length"] == nil { throw ReadingToolError.invalid }
        return TransferHTTPHead(method: String(first[0]), target: String(first[1]), headers: headers, length: length)
    }
}

struct WiFiTransferEvent: Identifiable, Sendable {
    enum Direction: String, Codable, Sendable { case received, sent }
    let id = UUID()
    let name: String
    let size: Int64
    let direction: Direction
    let kind: FilePresentation.Kind
}

struct WiFiTransferPhoto: Sendable {
    let id = UUID()
    let file: URL
    let name: String
    let kind: FilePresentation.Kind
    let size: Int64

    init(file: URL) throws {
        let info = FilePresentation.inspect(file)
        guard [.image, .video].contains(info.kind) else { throw ReadingToolError.unsupported }
        self.file = file
        kind = info.kind
        size = info.size
        name = file.pathExtension.isEmpty && !info.fileExtension.isEmpty
            ? file.lastPathComponent + "." + info.fileExtension
            : file.lastPathComponent
    }

    func thumbnail(large: Bool) async -> Data? {
        let local = LocalFile(url: file, directory: false, info: FilePresentation(
            kind: kind, fileExtension: file.pathExtension, size: size))
        return await FileThumbnailCache.shared.thumbnail(local, maxPixelSize: large ? 1600 : 420)?.pngData()
    }

    func discard() { LibraryFileImport.discard(file) }
}

private struct WiFiTransferPhotoPage: Encodable {
    struct Item: Encodable {
        let id: String
        let name: String
        let kind: String
        let size: Int64
    }

    let items: [Item]
}

private struct WiFiTransferBookmarks: Encodable {
    struct Folder: Encodable { let id: UUID; let parentID: UUID?; let title: String }
    struct Link: Encodable {
        let folderID: UUID?
        let title: String
        let url: String
        let isFavorite: Bool
        let iconID: UUID?
    }

    let folders: [Folder]
    let links: [Link]
    let iconOrigins: [UUID: URL]

    private enum CodingKeys: String, CodingKey { case folders, links }

    init(_ archive: BookmarkArchive) {
        folders = archive.folders.map { Folder(id: $0.id, parentID: $0.parentID, title: $0.title) }
        var icons: [URL: UUID] = [:]
        links = archive.links.map { bookmark in
            let iconID = WebsiteFaviconService.iconURL(for: bookmark.url).map { origin in
                if let id = icons[origin] { return id }
                let id = UUID()
                icons[origin] = id
                return id
            }
            return Link(folderID: bookmark.folderID, title: bookmark.title, url: bookmark.url,
                        isFavorite: bookmark.isFavorite, iconID: iconID)
        }
        iconOrigins = Dictionary(uniqueKeysWithValues: icons.map { ($0.value, $0.key) })
    }
}

/// All network and file state is confined to queue. No document directory is exposed implicitly.
final class WiFiTransferServer: @unchecked Sendable {
    private static let preferredPorts: [NWEndpoint.Port] = [12345, 54321]
    @MainActor private static let pageIcon: Data? = {
        guard let image = UIImage(named: SouloAppIconStyle.aurora.previewAssetName) else { return nil }
        let size = CGSize(width: 64, height: 64)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            let bounds = CGRect(origin: .zero, size: size)
            UIBezierPath(roundedRect: bounds, cornerRadius: 14).addClip()
            image.draw(in: bounds)
        }
    }()

    let directory: URL
    let code: String
    let requiresPairing: Bool
    private let bookmarkData: Data?
    private let bookmarkIconOrigins: [UUID: URL]
    private var album: [WiFiTransferPhoto]
    private let duration: TimeInterval
    private let uploads: WiFiTransferUploadStore
    private let sessionID = UUID()
    private let sessionToken = UUID().uuidString + UUID().uuidString
    private let queue = DispatchQueue(label: "soulo.wifi.transfer", qos: .utility)
    private var listener: NWListener?
    private var monitor: NWPathMonitor?
    private var connections: [UUID: Client] = [:]
    private var transfers: [WiFiTransferProgress] = []
    private var archives: [UUID: (url: URL, name: String, source: String?)] = [:]
    private var expiry: DispatchWorkItem?
    private var expiryDate: Date?
    private var attempts = 0
    private var active = false
    var onState: (@Sendable (UInt16?, String?) -> Void)?
    var onTransfer: (@Sendable (WiFiTransferEvent) -> Void)?
    var onTransferActivity: (@Sendable (Bool) -> Void)?
    var onProgress: (@Sendable ([WiFiTransferProgress]) -> Void)?

    init(directory: URL, code: String? = nil, requiresPairing: Bool = true, bookmarks: BookmarkArchive? = nil,
         duration: TimeInterval = 900, album: [WiFiTransferPhoto] = []) {
        self.directory = directory
        self.code = code ?? String(format: "%06d", Int.random(in: 0...999999))
        self.requiresPairing = requiresPairing
        self.duration = duration
        self.uploads = WiFiTransferUploadStore(directory: directory)
        self.album = album
        let snapshot = bookmarks.map(WiFiTransferBookmarks.init)
        bookmarkData = snapshot.flatMap { try? JSONEncoder().encode($0) }
        bookmarkIconOrigins = snapshot?.iconOrigins ?? [:]
    }
    deinit { album.forEach { $0.discard() } }
    var expirationDate: Date? { queue.sync { expiryDate } }
    func start(wifiOnly: Bool = true) throws {
        try queue.sync {
            guard listener == nil else { return }
            uploads.removeExpired()
            let params = NWParameters.tcp
            if wifiOnly { params.requiredInterfaceType = .wifi }
            params.allowLocalEndpointReuse = false
            try listen(using: params, preferredPorts: Self.preferredPorts[...])

            if wifiOnly {
                let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
                var previous: String?
                monitor.pathUpdateHandler = { [weak self] path in
                    let signature = "\(path.status)-\(Self.address() ?? "")"
                    if let previous, previous != signature { self?.shutdown(reason: ToolText.text("network_changed")) }
                    previous = signature
                }
                self.monitor = monitor
                monitor.start(queue: queue)
            }
        }
    }

    private func listen(using params: NWParameters, preferredPorts: ArraySlice<NWEndpoint.Port>) throws {
        let listener: NWListener
        do {
            listener = try NWListener(using: params, on: preferredPorts.first ?? .any)
        } catch NWError.posix(.EADDRINUSE) where !preferredPorts.isEmpty {
            try listen(using: params, preferredPorts: preferredPorts.dropFirst())
            return
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener else { return }
            switch state {
            case .ready:
                guard !self.active, let port = listener.port?.rawValue else { return }
                self.active = true
                self.scheduleExpiry(Date().addingTimeInterval(self.duration))
                self.onState?(port, nil)
            case .waiting(.posix(.EADDRINUSE)), .failed(.posix(.EADDRINUSE)):
                guard !self.active, !preferredPorts.isEmpty else {
                    self.shutdown(reason: NWError.posix(.EADDRINUSE).localizedDescription)
                    return
                }
                listener.cancel()
                do {
                    try self.listen(using: params, preferredPorts: preferredPorts.dropFirst())
                } catch {
                    self.shutdown(reason: error.localizedDescription)
                }
            case .failed(let error): self.shutdown(reason: error.localizedDescription)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            guard let self, let listener, self.listener === listener, self.acceptsNewRequest, self.connections.count < 8 else {
                connection.cancel()
                return
            }
            let client = Client(connection, server: self)
            self.connections[client.id] = client; client.start()
        }
        listener.start(queue: queue)
    }
    func stop() { queue.async { self.shutdown(reason: nil) } }

    func extend(by seconds: TimeInterval) {
        queue.async {
            guard self.acceptsNewRequest, let deadline = self.expiryDate, let port = self.listener?.port else { return }
            self.scheduleExpiry(min(deadline.addingTimeInterval(seconds), Date().addingTimeInterval(120 * 60)))
            self.onState?(port.rawValue, nil)
        }
    }

    private func scheduleExpiry(_ deadline: Date) {
        expiry?.cancel()
        expiryDate = deadline
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.expiryDate == deadline else { return }
            self.expire()
        }
        expiry = task
        queue.asyncAfter(wallDeadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: task)
    }

    private func updateProgress(_ value: WiFiTransferProgress) {
        transfers.removeAll { $0.id == value.id }
        transfers.insert(value, at: 0)
        if transfers.count > 32,
           let oldest = transfers.lastIndex(where: { [.completed, .interrupted, .ready].contains($0.phase) }) {
            transfers.remove(at: oldest)
        }
        onProgress?(transfers)
    }
    func interruptTransfers() {
        queue.async {
            for client in Array(self.connections.values) where client.isTransferring { client.close() }
        }
    }

    private var acceptsNewRequest: Bool {
        active && (expiryDate?.timeIntervalSinceNow ?? 0) > 0
    }

    private var hasActiveTransfers: Bool { connections.values.contains { $0.isTransferring } }

    private func expire() {
        guard active else { return }
        active = false
        listener?.cancel()
        if connections.isEmpty { shutdown(reason: ToolText.text("transfer_expired")) }
    }

    private func shutdown(reason: String?) {
        active = false; expiry?.cancel(); expiry = nil; expiryDate = nil; monitor?.cancel(); monitor = nil
        listener?.cancel(); listener = nil
        for client in Array(connections.values) { client.close() }
        connections.removeAll()
        for archive in archives.values { try? FileManager.default.removeItem(at: archive.url.deletingLastPathComponent()) }
        archives.removeAll()
        album.forEach { $0.discard() }
        album.removeAll()
        onState?(nil, reason)
    }
    static func address() -> String? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0 else { return nil }
        defer { freeifaddrs(pointer) }
        var current = pointer
        while let item = current {
            defer { current = item.pointee.ifa_next }
            guard String(cString: item.pointee.ifa_name) == "en0", let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { return String(cString: host) }
        }
        return nil
    }
    private func acceptsHost(_ head: TransferHTTPHead) -> Bool {
        guard let host = head.headers["host"], let parts = URLComponents(string: "http://" + host),
              parts.user == nil, parts.password == nil, parts.path.isEmpty,
              parts.query == nil, parts.fragment == nil,
              parts.port == listener?.port.map({ Int($0.rawValue) }), let name = parts.host else { return false }
        // The address shown on the phone is numeric. Reject rebinding through an
        // unrelated hostname, including when the user permits pairing without a code.
        return ["127.0.0.1", "localhost", "[::1]", "::1", Self.address()].compactMap { $0 }.contains(name)
    }
    private func authorized(_ head: TransferHTTPHead) -> Bool {
        head.headers["cookie"]?.split(separator: ";").contains {
            $0.trimmingCharacters(in: .whitespaces) == "soulo=" + sessionToken
        } == true
    }
    private func targetURL(_ head: TransferHTTPHead, listing: Bool = false) throws -> URL {
        let name = URLComponents(string: "http://localhost" + head.target)?.queryItems?.first { $0.name == "name" }?.value
        if listing, name == nil { return directory }
        guard let name else { throw ReadingToolError.unsafePath }
        return try targetURL(name, listing: listing, mayCreate: head.method == "PUT")
    }

    private func targetURL(_ name: String, listing: Bool = false, mayCreate: Bool = false) throws -> URL {
        guard !name.contains("\\") else { throw ReadingToolError.unsafePath }
        let path = try FileSafety.relativePath(name).split(separator: "/", omittingEmptySubsequences: false)
        guard path.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { throw ReadingToolError.unsafePath }
        var url = directory.resolvingSymlinksInPath()
        for (index, component) in path.enumerated() {
            url.appendPathComponent(String(component))
            if mayCreate, index == path.count - 1,
               !FileManager.default.fileExists(atPath: url.path) { break }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            guard info.isSymbolicLink != true,
                  (index < path.count - 1 || listing ? info.isDirectory == true : info.isDirectory == true || info.isRegularFile == true)
            else { throw ReadingToolError.unsafePath }
        }
        guard url.resolvingSymlinksInPath().path.hasPrefix(directory.resolvingSymlinksInPath().path + "/") else {
            throw ReadingToolError.unsafePath
        }
        return url
    }
    // The client is accessed only on the server queue, including completions from UI and archive work.
    private final class Client: @unchecked Sendable {
        private struct ArchiveItem: Sendable {
            let file: URL
            let name: String
        }

        let id = UUID()
        struct ResumableUpload {
            let id: UUID
            let path: String
            let length: Int64
        }
        let connection: NWConnection
        unowned let server: WiFiTransferServer
        var buffer = Data(), body = Data()
        var head: TransferHTTPHead?
        var received = 0
        private(set) var isTransferring = false
        var temporary: URL?
        var output: FileHandle?
        var timeout: DispatchWorkItem?
        var finished = false
        var preparation: Task<URL, Error>?
        var iconRequest: Task<Void, Never>?
        private var resumableUpload: ResumableUpload?
        private var archiveJob: UUID?
        private var progress: WiFiTransferProgress?
        private var progressStart = ProcessInfo.processInfo.systemUptime
        private var lastProgressUpdate = 0.0
        private var initialBytes: Int64 = 0
        init(_ connection: NWConnection, server: WiFiTransferServer) { self.connection = connection; self.server = server }
        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                if case .failed = state { self?.close() }
                if case .cancelled = state { self?.close() }
            }
            connection.start(queue: server.queue); receive()
        }
        func receive() {
            guard !finished else { return }
            timeout?.cancel()
            let timeout = DispatchWorkItem { [weak self] in self?.close() }; self.timeout = timeout
            server.queue.asyncAfter(deadline: .now() + 30, execute: timeout)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
                guard let self, !self.finished else { return }
                do {
                    if let data { try self.consume(data) }
                    if !self.finished {
                        if complete || error != nil { self.close() } else { self.receive() }
                    }
                } catch {
                    let failure = error as NSError
                    let status = failure.domain == NSCocoaErrorDomain && failure.code == NSFileWriteOutOfSpaceError ? 507 : 400
                    self.respond(status, Data(error.localizedDescription.utf8))
                }
            }
        }
        func consume(_ data: Data) throws {
            if head == nil {
                buffer.append(data)
                guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    guard buffer.count <= 16384 else { throw ReadingToolError.limit }; return
                }
                let parsed = try TransferHTTPHead.parse(buffer[..<range.lowerBound])
                head = parsed
                let remaining = Data(buffer[range.upperBound...]); buffer.removeAll()
                let path = parsed.target.components(separatedBy: "?")[0]
                guard server.acceptsHost(parsed) else { respond(403); return }
                if let origin = parsed.headers["origin"], origin != "http://" + (parsed.headers["host"] ?? "") { respond(403); return }
                guard server.acceptsNewRequest else { respond(410); return }
                if !["/", "/favicon.ico", "/soulo-logo.png", "/pair", "/session"].contains(path) && !server.authorized(parsed) { respond(401); return }
                if parsed.method == "PUT", path == "/file", parsed.headers["x-soulo-upload-id"] != nil {
                    guard try openResume(parsed) else { return }
                } else if parsed.method == "PUT", path == "/file" {
                    let target = try server.targetURL(parsed)
                    guard !FileManager.default.fileExists(atPath: target.path) else { respond(409); return }
                    let directory = target.deletingLastPathComponent()
                    if let available = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
                       Int64(parsed.length) > available { respond(507); return }
                    let staging = FileManager.default.temporaryDirectory.appendingPathComponent("SouloWiFiUpload-" + UUID().uuidString)
                    self.temporary = staging
                    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                    let incoming = staging.appendingPathComponent("Contents")
                    guard FileManager.default.createFile(atPath: incoming.path, contents: nil) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    output = try FileHandle(forWritingTo: incoming)
                    beginTransfer(name: target.lastPathComponent, direction: .received, total: Int64(parsed.length))
                } else if parsed.length > (parsed.method == "POST" && path == "/batch" ? 1_048_576 : 1024) {
                    throw ReadingToolError.limit
                }
                try consumeBody(remaining)
            } else { try consumeBody(data) }
        }
        func consumeBody(_ data: Data) throws {
            guard let head else { return }
            guard data.count <= head.length - received else { throw ReadingToolError.invalid }
            if let output {
                try output.write(contentsOf: data)
                updateBytes(initialBytes + Int64(received + data.count))
            } else { body.append(data) }
            received += data.count
            if received == head.length { try route(head) }
        }
        func route(_ head: TransferHTTPHead) throws {
            let path = head.target.components(separatedBy: "?")[0]
            switch (head.method, path) {
            case ("GET", "/"):
                guard let url = Bundle.main.url(forResource: "SouloWiFiTransfer", withExtension: "html") else { throw ReadingToolError.invalid }
                respond(200, try Data(contentsOf: url), type: "text/html; charset=utf-8")
            case ("GET", "/favicon.ico"), ("GET", "/soulo-logo.png"):
                sendIcon { WiFiTransferServer.pageIcon }
            case ("GET", "/session"):
                let remaining = Int(max(0, ceil(server.expiryDate?.timeIntervalSinceNow ?? 0)))
                respond(200, try JSONSerialization.data(withJSONObject: [
                    "requiresPairing": server.requiresPairing,
                    "bookmarksAvailable": server.bookmarkData != nil
                ]), extra: "X-Soulo-Session-Seconds: \(remaining)\r\nX-Soulo-Session-ID: \(server.sessionID)\r\n")
            case ("POST", "/pair"):
                if server.requiresPairing {
                    guard server.attempts < 10 else { respond(429); return }
                    guard String(data: body, encoding: .utf8) == server.code else {
                        server.attempts += 1; respond(403); return
                    }
                }
                respond(200, Data("{}".utf8), extra: "Set-Cookie: soulo=\(server.sessionToken); HttpOnly; SameSite=Strict; Path=/\r\n")
            case ("GET", "/transfers"):
                respond(200, try JSONEncoder().encode(server.transfers))
            case ("GET", "/upload"):
                let upload = try uploadDetails(head)
                _ = try server.targetURL(upload.path, mayCreate: true)
                respond(200, try JSONEncoder().encode(server.uploads.lookup(upload.id, path: upload.path, length: upload.length)))
            case ("GET", "/bookmarks"):
                guard let data = server.bookmarkData else { respond(404); return }
                respond(200, data)
            case ("GET", "/bookmark-icon"):
                let rawID = URLComponents(string: head.target)?.queryItems?.first(where: { $0.name == "id" })?.value
                guard let id = rawID.flatMap(UUID.init(uuidString:)), let origin = server.bookmarkIconOrigins[id] else {
                    respond(404)
                    return
                }
                sendIcon { await WebsiteFaviconService.shared.image(for: origin.absoluteString)?.pngData() }
            case ("GET", "/photos"):
                let items = server.album.map {
                    WiFiTransferPhotoPage.Item(id: $0.id.uuidString, name: $0.name, kind: $0.kind.rawValue, size: $0.size)
                }
                respond(200, try JSONEncoder().encode(WiFiTransferPhotoPage(items: items)))
            case ("GET", "/photo"), ("GET", "/photo-preview"):
                guard let selection = query("id", in: head), !selection.isEmpty else {
                    respond(404)
                    return
                }
                let large = query("size", in: head) == "large"
                let task = query("task", in: head).flatMap(UUID.init(uuidString:))
                guard let id = UUID(uuidString: selection), let item = server.album.first(where: { $0.id == id }) else {
                    respond(404)
                    return
                }
                if path == "/photo-preview" {
                    sendIcon { await item.thumbnail(large: large) }
                } else {
                    try sendDownload(item.file, name: item.name, taskID: task)
                }
            case ("GET", "/files"):
                let directory = try server.targetURL(head, listing: true)
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
                let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
                let files: [[String: Any]] = try urls.compactMap { url in
                    let info = try url.resourceValues(forKeys: keys)
                    guard info.isSymbolicLink != true, info.isRegularFile == true || info.isDirectory == true else { return nil }
                    let isDirectory = info.isDirectory == true
                    let extensionName = url.pathExtension.lowercased()
                    let isPackage = isDirectory || extensionName == OfflineHLSReference.fileExtension
                    let isFolder = isDirectory && !OfflineVideoConversionService.supports(url)
                    // Refreshing the browser list should not walk large packages.
                    let presentation = isPackage
                        ? FilePresentation(kind: .video, fileExtension: extensionName, size: 0)
                        : FilePresentation.inspect(url)
                    return ["name": url.lastPathComponent, "size": isPackage ? 0 : info.fileSize ?? 0,
                            "kind": isFolder ? "folder" : presentation.kind.rawValue, "extension": presentation.fileExtension,
                            "folder": isFolder, "archive": isPackage]
                }
                respond(200, try JSONSerialization.data(withJSONObject: files))
            case ("PUT", "/folder"):
                guard body.isEmpty else { throw ReadingToolError.invalid }
                let directory = try server.targetURL(head)
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
                    respond(isDirectory.boolValue ? 200 : 409)
                } else {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                    respond(201)
                }
            case ("PUT", "/file"):
                if let upload = resumableUpload {
                    try finishResume(upload, request: head)
                    return
                }
                guard let temporary else { throw ReadingToolError.invalid }
                try output?.close(); output = nil
                let target = try server.targetURL(head)
                guard !FileManager.default.fileExists(atPath: target.path) else { respond(409); return }
                try FileManager.default.moveItem(at: temporary.appendingPathComponent("Contents"), to: target)
                finishProgress()
                let info = FilePresentation.inspect(target)
                server.onTransfer?(WiFiTransferEvent(name: target.lastPathComponent, size: info.size, direction: .received, kind: info.kind))
                respond(201, Data("{}".utf8))
            case ("GET", "/file"):
                let file = try server.targetURL(head)
                let task = query("task", in: head).flatMap(UUID.init(uuidString:))
                if (try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    || file.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
                    if let task, let prepared = server.archives[task], prepared.source == file.path {
                        try sendDownload(prepared.url, name: prepared.name, taskID: task)
                        return
                    }
                    prepareDownload(name: file.lastPathComponent + ".zip", taskID: task, retainedSource: file.path) {
                        try await Self.archive([ArchiveItem(file: file, name: file.lastPathComponent)])
                    }
                } else {
                    try sendDownload(file, name: file.lastPathComponent, taskID: task)
                }
            case ("POST", "/batch"):
                try downloadSelection(head)
            case ("GET", "/batch-download"):
                guard let job = query("id", in: head).flatMap(UUID.init(uuidString:)),
                      let archive = server.archives[job], archive.source == nil else { respond(404); return }
                try sendDownload(archive.url, name: archive.name, taskID: job)
            default: respond(404)
            }
        }

        private func query(_ name: String, in head: TransferHTTPHead) -> String? {
            URLComponents(string: head.target)?.queryItems?.first(where: { $0.name == name })?.value
        }

        private func uploadDetails(_ head: TransferHTTPHead) throws -> ResumableUpload {
            guard let id = (head.headers["x-soulo-upload-id"] ?? query("id", in: head)).flatMap(UUID.init(uuidString:)),
                  let name = query("name", in: head), !name.isEmpty,
                  let length = (head.headers["x-soulo-upload-size"] ?? query("size", in: head)).flatMap(Int64.init),
                  length >= 0 else { throw ReadingToolError.invalid }
            return ResumableUpload(id: id, path: name, length: length)
        }

        private func openResume(_ head: TransferHTTPHead) throws -> Bool {
            let upload = try uploadDetails(head)
            guard let offset = head.headers["x-soulo-upload-offset"].flatMap(Int64.init),
                  (0...upload.length).contains(offset), Int64(head.length) == upload.length - offset else {
                throw ReadingToolError.invalid
            }
            guard !server.connections.values.contains(where: { $0.resumableUpload?.id == upload.id }) else {
                respond(409, extra: "X-Soulo-Conflict: busy\r\n")
                return false
            }
            let target = try server.targetURL(upload.path, mayCreate: true)
            let status = try server.uploads.lookup(upload.id, path: upload.path, length: upload.length)
            if status.completedPath != nil {
                respond(200, try JSONEncoder().encode(status))
                return false
            }
            guard status.offset == offset else {
                respond(409, extra: "X-Soulo-Upload-Offset: \(status.offset)\r\n")
                return false
            }
            if FileManager.default.fileExists(atPath: target.path), head.headers["x-soulo-conflict"] != "copy" {
                respond(409, extra: "X-Soulo-Conflict: duplicate\r\n")
                return false
            }
            if let available = try? target.deletingLastPathComponent()
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
               Int64(head.length) > available {
                respond(507)
                return false
            }
            output = try server.uploads.open(upload.id, path: upload.path, length: upload.length, offset: offset)
            resumableUpload = upload
            beginTransfer(name: target.lastPathComponent, direction: .received, total: upload.length, offset: offset, taskID: upload.id)
            return true
        }

        private func finishResume(_ upload: ResumableUpload, request: TransferHTTPHead) throws {
            try output?.close(); output = nil
            var target = try server.targetURL(upload.path, mayCreate: true)
            if FileManager.default.fileExists(atPath: target.path) {
                guard request.headers["x-soulo-conflict"] == "copy" else {
                    respond(409, extra: "X-Soulo-Conflict: duplicate\r\n")
                    return
                }
                target = FileSafety.availableURL(name: target.lastPathComponent, directory: target.deletingLastPathComponent())
            }
            let path = upload.path.split(separator: "/").dropLast().map(String.init) + [target.lastPathComponent]
            let completedPath = path.joined(separator: "/")
            try server.uploads.commit(upload.id, path: upload.path, length: upload.length, target: target, completedPath: completedPath)
            finishProgress()
            server.onTransfer?(WiFiTransferEvent(name: target.lastPathComponent, size: upload.length, direction: .received,
                                                 kind: FilePresentation.inspect(target).kind))
            respond(201, try JSONEncoder().encode(WiFiTransferUploadStore.Status(offset: upload.length, completedPath: completedPath)))
        }

        private func downloadSelection(_ head: TransferHTTPHead) throws {
            guard head.headers["content-type"] == "application/x-www-form-urlencoded",
                  let payload = String(data: body, encoding: .utf8),
                  let fields = URLComponents(string: "?" + payload.replacingOccurrences(of: "+", with: "%20"))?.queryItems,
                  let kind = fields.first?.name, kind == "file" || kind == "photo" else {
                throw ReadingToolError.invalid
            }
            let job = query("job", in: head).flatMap(UUID.init(uuidString:))
            if let job, let archive = server.archives[job] {
                if archive.source == nil { respond(200, Data("{}".utf8)) }
                else { respond(409) }
                return
            }
            if let job, server.connections.values.contains(where: { $0.archiveJob == job }) {
                respond(409, extra: "X-Soulo-Conflict: busy\r\n")
                return
            }
            var values: Set<String> = []
            var items: [ArchiveItem] = []
            for field in fields {
                guard field.name == kind, let value = field.value, !value.isEmpty else { throw ReadingToolError.invalid }
                guard values.insert(value).inserted else { continue }
                if kind == "photo" {
                    guard let id = UUID(uuidString: value), let photo = server.album.first(where: { $0.id == id }) else {
                        respond(404)
                        return
                    }
                    items.append(ArchiveItem(file: photo.file, name: photo.name))
                } else {
                    let file = try server.targetURL(value)
                    items.append(ArchiveItem(file: file, name: file.lastPathComponent))
                }
            }
            prepareArchive(items, name: kind == "photo" ? "Soulo Photos.zip" : "Soulo Files.zip", job: job)
        }

        private func sendIcon(type: String = "image/png", _ load: @escaping @MainActor @Sendable () async -> Data?) {
            finished = true
            let queue = server.queue
            iconRequest = Task { @MainActor [weak self] in
                let image = await load()
                guard !Task.isCancelled else { return }
                queue.async { [weak self] in
                    guard let self, self.iconRequest != nil else { return }
                    self.iconRequest = nil
                    self.finished = false
                    if let image { self.respond(200, image, type: type) } else { self.respond(404) }
                }
            }
        }

        private func prepareArchive(_ items: [ArchiveItem], name: String, job: UUID? = nil) {
            prepareDownload(name: name, job: job) { try await Self.archive(items) }
        }

        private func prepareDownload(name: String, job: UUID? = nil, taskID: UUID? = nil,
                                     retainedSource: String? = nil,
                                     _ produce: @escaping @Sendable () async throws -> URL) {
            let key = job ?? taskID
            if let key, server.archives[key] != nil || server.connections.values.contains(where: { $0.archiveJob == key }) {
                respond(409)
                return
            }
            archiveJob = key
            beginTransfer(name: name, taskID: job ?? taskID, phase: .preparing)
            finished = true
            timeout?.cancel()
            let worker = Task.detached(priority: .utility) { try await produce() }
            preparation = worker
            let queue = server.queue
            Task { [weak self] in
                let result = await worker.result
                queue.async { [weak self] in
                    guard let self, self.preparation != nil else {
                        if case .success(let archive) = result { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
                        return
                    }
                    self.preparation = nil
                    self.finished = false
                    do {
                        let archive = try result.get()
                        if let job {
                            self.server.archives[job] = (archive, name, nil)
                            if var summary = self.progress {
                                summary.phase = .ready
                                self.server.updateProgress(summary)
                            }
                            self.progress = nil
                            self.respond(200, Data("{}".utf8))
                            return
                        }
                        if let retainedSource, let taskID { self.server.archives[taskID] = (archive, name, retainedSource) }
                        else { self.temporary = archive.deletingLastPathComponent() }
                        try self.sendDownload(archive, name: name, taskID: taskID)
                    } catch { self.respond(400, Data(error.localizedDescription.utf8)) }
                }
            }
        }

        private static func archive(_ items: [ArchiveItem]) async throws -> URL {
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("SouloWiFiArchive-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            do {
                let target = staging.appendingPathComponent("Package.zip")
                let archive = SSZipArchive(path: target.path)
                guard archive.open() else { throw ReadingToolError.invalid }
                do {
                    var names: Set<String> = []
                    for item in items {
                        try Task.checkCancellation()
                        let file = item.file
                        var contents = file
                        var name = item.name
                        if file.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
                            let packageStaging = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
                            try FileManager.default.createDirectory(at: packageStaging, withIntermediateDirectories: true)
                            let portable = try? await PortableHLSBundle.export(packageURL: OfflineHLSReference.packageURL(for: file),
                                name: file.deletingPathExtension().lastPathComponent, into: packageStaging, linkFragments: true,
                                encryption: OfflineHLSReference.encryptionMaterial(for: file))
                            try Task.checkCancellation()
                            // Legacy references may lack the portable package's decryption material.
                            if let portable {
                                contents = portable
                                name = portable.lastPathComponent
                            }
                        }
                        try write(contents, name: uniqueArchiveName(name, reserved: &names), into: archive)
                    }
                } catch { archive.close(); throw error }
                guard archive.close() else { throw ReadingToolError.invalid }
                return target
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
        }

        private static func uniqueArchiveName(_ name: String, reserved: inout Set<String>) -> String {
            var candidate = name
            var index = 2
            let original = name as NSString
            while !reserved.insert(candidate.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                candidate = original.deletingPathExtension + " (\(index))"
                if !original.pathExtension.isEmpty { candidate += "." + original.pathExtension }
                index += 1
            }
            return candidate
        }

        private static func write(_ source: URL, name: String, into archive: SSZipArchive) throws {
            let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
            let root = try source.resourceValues(forKeys: keys)
            guard root.isSymbolicLink != true else { throw ReadingToolError.unsafePath }
            if root.isRegularFile == true {
                guard archive.writeFile(atPath: source.path, withFileName: name,
                                        compressionLevel: 0, password: nil, aes: false) else { throw ReadingToolError.invalid }
                return
            }
            guard root.isDirectory == true,
                  let files = FileManager.default.enumerator(at: source, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles),
                  archive.writeFolder(atPath: source.path, withFolderName: name, withPassword: nil)
            else { throw ReadingToolError.invalid }
            let folderPath = source.path + "/"
            let resolvedPath = source.resolvingSymlinksInPath().path + "/"
            for case let file as URL in files {
                try Task.checkCancellation()
                let info = try file.resourceValues(forKeys: keys)
                guard info.isSymbolicLink != true, file.resolvingSymlinksInPath().path.hasPrefix(resolvedPath) else {
                    files.skipDescendants()
                    continue
                }
                let entryName = name + "/" + file.path.dropFirst(folderPath.count)
                if info.isDirectory == true {
                    guard archive.writeFolder(atPath: file.path, withFolderName: entryName, withPassword: nil) else { throw ReadingToolError.invalid }
                } else if info.isRegularFile == true {
                    guard archive.writeFile(atPath: file.path, withFileName: entryName, compressionLevel: 0, password: nil, aes: false) else { throw ReadingToolError.invalid }
                }
            }
        }

        func sendDownload(_ file: URL, name: String, taskID: UUID? = nil) throws {
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values.fileSize ?? 0)
            let version = "\(file.path)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
            let identity = "\(version)|\(size)"
            let hash = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
            let etag = "\"\(hash)\""
            var range: WiFiTransferRange?
            if let requested = head?.headers["range"], head?.headers["if-range"].map({ $0 == etag }) != false {
                guard let valid = WiFiTransferRange(requested, size: size) else {
                    respond(416, extra: "Content-Range: bytes */\(size)\r\nAccept-Ranges: bytes\r\nETag: \(etag)\r\n")
                    return
                }
                range = valid
            }
            let offset = range?.start ?? 0
            let length = range?.length ?? size
            let handle = try FileHandle(forReadingFrom: file)
            do { try handle.seek(toOffset: UInt64(offset)) } catch { try? handle.close(); throw error }
            beginTransfer(name: name, total: size, offset: offset, taskID: taskID)
            let event = WiFiTransferEvent(name: name, size: size, direction: .sent, kind: FilePresentation.inspect(file).kind)
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Download"
            finished = true; timeout?.cancel()
            let status = range == nil ? "200 OK" : "206 Partial Content"
            let contentRange = range.map { "Content-Range: bytes \($0.start)-\($0.end)/\(size)\r\n" } ?? ""
            let header = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(length)\r\nContent-Disposition: attachment; filename*=UTF-8''\(encoded)\r\nAccept-Ranges: bytes\r\nETag: \(etag)\r\n\(contentRange)X-Content-Type-Options: nosniff\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
                if error != nil { try? handle.close(); self?.close() }
                else { self?.sendFile(handle, event: event, remaining: length, sent: offset) }
            })
        }
        func sendFile(_ handle: FileHandle, event: WiFiTransferEvent, remaining: Int64, sent: Int64) {
            do {
                if remaining == 0 {
                    try handle.close()
                    finishProgress()
                    if sent == event.size { server.onTransfer?(event) }
                    close()
                    return
                }
                guard let data = try handle.read(upToCount: Int(min(65_536, remaining))), !data.isEmpty else {
                    try handle.close()
                    close()
                    return
                }
                connection.send(content: data, completion: .contentProcessed { [weak self] error in
                    guard let self, error == nil else { try? handle.close(); self?.close(); return }
                    let bytes = Int64(data.count)
                    self.updateBytes(sent + bytes)
                    self.sendFile(handle, event: event, remaining: remaining - bytes, sent: sent + bytes)
                })
            } catch { try? handle.close(); close() }
        }
        func respond(_ status: Int, _ data: Data = Data(), type: String = "application/json", extra: String = "") {
            guard !finished else { return }
            finished = true; timeout?.cancel()
            let header = "HTTP/1.1 \(status) \(status < 400 ? "OK" : "Error")\r\nContent-Length: \(data.count)\r\nContent-Type: \(type)\r\nX-Content-Type-Options: nosniff\r\nCache-Control: no-store\r\nConnection: close\r\n\(extra)\r\n"
            connection.send(content: Data(header.utf8) + data, completion: .contentProcessed { [weak self] _ in self?.close() })
        }
        private func beginTransfer(name: String? = nil, direction: WiFiTransferEvent.Direction = .sent, total: Int64? = nil,
                                   offset: Int64 = 0, taskID: UUID? = nil, phase: WiFiTransferProgress.Phase = .transferring) {
            let wasTransferring = server.hasActiveTransfers
            isTransferring = true
            if !wasTransferring { server.onTransferActivity?(true) }
            guard let name else { return }
            initialBytes = offset
            progressStart = ProcessInfo.processInfo.systemUptime
            lastProgressUpdate = progressStart
            let value = WiFiTransferProgress(id: taskID ?? id, name: name, direction: direction, phase: phase, bytes: offset, total: total)
            progress = value
            server.updateProgress(value)
        }

        private func updateBytes(_ bytes: Int64) {
            guard var value = progress else { return }
            value.bytes = bytes
            progress = value
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastProgressUpdate >= 0.5 else { return }
            value.bytesPerSecond = Int64(Double(max(0, bytes - initialBytes)) / max(0.5, now - progressStart))
            progress = value
            lastProgressUpdate = now
            server.updateProgress(value)
        }

        private func finishProgress() {
            guard var value = progress else { return }
            value.phase = .completed
            value.bytesPerSecond = 0
            server.updateProgress(value)
            progress = nil
        }

        func close() {
            finished = true; timeout?.cancel(); connection.cancel(); try? output?.close(); output = nil
            preparation?.cancel(); preparation = nil
            iconRequest?.cancel(); iconRequest = nil
            if let temporary { try? FileManager.default.removeItem(at: temporary) }; temporary = nil
            if var value = progress {
                value.phase = .interrupted
                value.bytesPerSecond = 0
                server.updateProgress(value)
                progress = nil
            }
            let completedTransfer = server.connections.removeValue(forKey: id)?.isTransferring == true
            if completedTransfer, !server.hasActiveTransfers { server.onTransferActivity?(false) }
            if !server.active, server.listener != nil, server.connections.isEmpty {
                server.shutdown(reason: ToolText.text("transfer_expired"))
            }
        }
    }
}
