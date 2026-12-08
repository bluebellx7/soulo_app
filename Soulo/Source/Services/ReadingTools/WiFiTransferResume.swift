import CryptoKit
import Foundation

/// Accessed on the transfer server's queue. Only completed files appear in the library.
struct WiFiTransferUploadStore {
    struct Upload: Codable {
        let path: String
        let length: Int64
        var completedPath: String?
    }

    struct Status: Encodable {
        let offset: Int64
        let completedPath: String?
    }

    private let root: URL

    init(directory: URL) {
        let key = SHA256.hash(data: Data(directory.resolvingSymlinksInPath().path.utf8))
            .map { String(format: "%02x", $0) }.joined()
        root = URL.cachesDirectory.appendingPathComponent("SouloWiFiUploads", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }

    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func dataURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("Contents") }
    private func manifest(_ id: UUID) -> URL { folder(id).appendingPathComponent("Upload.json") }

    func lookup(_ id: UUID, path: String, length: Int64) throws -> Status {
        let location = manifest(id)
        guard FileManager.default.fileExists(atPath: location.path) else {
            return Status(offset: 0, completedPath: nil)
        }
        let record = try JSONDecoder().decode(Upload.self, from: Data(contentsOf: location))
        guard record.path == path, record.length == length else { throw ReadingToolError.invalid }
        if let completed = record.completedPath { return Status(offset: length, completedPath: completed) }
        let size = Int64((try? dataURL(id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard size <= length else { throw ReadingToolError.invalid }
        return Status(offset: size, completedPath: nil)
    }

    func open(_ id: UUID, path: String, length: Int64, offset: Int64) throws -> FileHandle {
        let directory = folder(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: manifest(id).path) {
            try save(Upload(path: path, length: length), as: id)
        }
        let destination = dataURL(id)
        if offset == 0, !FileManager.default.fileExists(atPath: destination.path) {
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: destination)
        do {
            guard try handle.seekToEnd() == UInt64(offset) else { throw ReadingToolError.invalid }
            return handle
        } catch {
            try? handle.close()
            throw error
        }
    }

    func commit(_ id: UUID, path: String, length: Int64, target: URL, completedPath: String) throws {
        let file = dataURL(id)
        guard Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1) == length else {
            throw ReadingToolError.invalid
        }
        try FileManager.default.moveItem(at: file, to: target)
        do {
            try save(Upload(path: path, length: length, completedPath: completedPath), as: id)
        } catch {
            try? FileManager.default.moveItem(at: target, to: file)
            throw error
        }
    }

    private func save(_ value: Upload, as id: UUID) throws {
        try JSONEncoder().encode(value).write(to: manifest(id), options: .atomic)
    }

    func removeExpired() {
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        let roots = (try? FileManager.default.contentsOfDirectory(at: root.deletingLastPathComponent(),
                                                                 includingPropertiesForKeys: nil)) ?? []
        for scope in roots {
            let entries = (try? FileManager.default.contentsOfDirectory(at: scope, includingPropertiesForKeys: nil)) ?? []
            for entry in entries where UUID(uuidString: entry.lastPathComponent) != nil {
                let dates = ["Contents", "Upload.json"].compactMap {
                    try? entry.appendingPathComponent($0).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                }
                if (dates.max() ?? .distantPast) < cutoff { try? FileManager.default.removeItem(at: entry) }
            }
        }
    }
}

struct WiFiTransferRange {
    let start: Int64
    let end: Int64
    var length: Int64 { end - start + 1 }

    init?(_ value: String, size: Int64) {
        guard size > 0, value.hasPrefix("bytes="), !value.contains(",") else { return nil }
        let bounds = value.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }
        if bounds[0].isEmpty {
            guard let suffix = Int64(bounds[1]), suffix > 0 else { return nil }
            start = size - min(size, suffix)
            end = size - 1
        } else {
            guard let lower = Int64(bounds[0]), (0..<size).contains(lower),
                  let upper = bounds[1].isEmpty ? size - 1 : Int64(bounds[1]), upper >= lower else { return nil }
            start = lower
            end = min(upper, size - 1)
        }
    }
}

struct WiFiTransferProgress: Codable, Identifiable, Sendable {
    enum Phase: String, Codable { case preparing, ready, transferring, completed, interrupted }
    let id: UUID
    let name: String
    let direction: WiFiTransferEvent.Direction
    var phase: Phase
    var bytes: Int64 = 0
    var total: Int64?
    var bytesPerSecond: Int64 = 0
}
