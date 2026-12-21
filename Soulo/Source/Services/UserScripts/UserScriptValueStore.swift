import Foundation

/// Device-local GM values. One newline commits a whole mutation, including a
/// multi-key set or delete. The first record is always a complete snapshot.
/// Keep writes synchronous with the bridge so a failed write is never broadcast.
@MainActor
final class UserScriptValueStore {
    private struct Mutation: Codable {
        let set: [String: String]
        let remove: [String]

        func encoded() throws -> Data {
            var data = try JSONEncoder().encode(self)
            data.append(0x0A)
            return data
        }
    }

    private struct Journal {
        var bytes: Int
        var snapshotBytes: Int
        var count: Int
        var interrupted = false
    }

    private let directory: URL
    private var journals: [UUID: Journal] = [:]
    private var unreadable: Set<UUID> = []

    init(root: URL) {
        directory = root.appendingPathComponent("UserScriptValues", isDirectory: true)
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".jsonl")
    }

    func hasSnapshot(_ id: UUID) -> Bool { journals[id] != nil }

    /// No file means an older installation. Keep its inline values until its
    /// first change, so merely opening the app never rewrites the catalogue.
    func load(_ id: UUID) throws -> [String: String]? {
        do {
            let data = try Data(contentsOf: file(id))
            guard let end = data.lastIndex(of: 0x0A) else { throw CocoaError(.fileReadCorruptFile) }
            var values: [String: String] = [:]
            let decoder = JSONDecoder()
            var journal = Journal(bytes: end + 1, snapshotBytes: 0, count: 0)
            journal.interrupted = journal.bytes != data.count
            for line in data[..<end].split(separator: 0x0A, omittingEmptySubsequences: false) {
                let mutation = try decoder.decode(Mutation.self, from: line)
                if journal.count == 0 { journal.snapshotBytes = line.count + 1 }
                values.merge(mutation.set) { _, new in new }
                for key in mutation.remove { values.removeValue(forKey: key) }
                journal.count += 1
            }
            journals[id] = journal
            return values
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            // Never overwrite unreadable data with defaults or an older copy.
            unreadable.insert(id)
            throw error
        }
    }

    func commit(_ id: UUID, values: [String: String], set: [String: String], remove: [String]) throws {
        guard !unreadable.contains(id) else { throw CocoaError(.fileReadCorruptFile) }
        let url = file(id)
        // Bound both launch-time replay and excess bytes. Fold bursts into a
        // single snapshot without repeatedly copying a large unchanged value.
        guard var journal = journals[id], !journal.interrupted, journal.count < 512,
              journal.bytes - journal.snapshotBytes < max(64 * 1024, journal.snapshotBytes) else {
            if journals[id] == nil {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let data = try Mutation(set: values, remove: []).encoded()
            try data.write(to: url, options: .atomic)
            journals[id] = Journal(bytes: data.count, snapshotBytes: data.count, count: 1)
            return
        }

        let data = try Mutation(set: set, remove: remove).encoded()
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let offset = UInt64(journal.bytes)
        guard try handle.seekToEnd() == offset else { throw CocoaError(.fileReadCorruptFile) }
        do {
            try handle.write(contentsOf: data)
        } catch {
            try? handle.truncate(atOffset: offset)
            throw error
        }
        journal.bytes += data.count
        journal.count += 1
        journals[id] = journal
    }

    func remove(_ id: UUID) throws {
        do { try FileManager.default.removeItem(at: file(id)) }
        catch CocoaError.fileNoSuchFile { }
        journals[id] = nil
        unreadable.remove(id)
    }
}
