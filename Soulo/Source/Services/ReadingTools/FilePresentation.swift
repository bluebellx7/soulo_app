import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct FilePresentation: Sendable, Hashable {
    enum Kind: String, Sendable {
        case folder, image, video, audio, pdf, book, archive, text, document, spreadsheet, presentation, code, font, other
    }
    static let textExtensions: Set<String> = ["txt", "md", "markdown", "log", "csv", "tsv", "json", "yaml", "yml", "xml", "html", "htm", "css", "js", "jsx", "ts", "tsx", "swift", "py", "java", "c", "h", "cpp", "hpp", "cs", "go", "rs", "sh", "sql", "ini", "cfg", "conf", "toml", "srt", "vtt", "ass", "lrc", "tex", "rst"]
    let kind: Kind
    let fileExtension: String
    let size: Int64
    var symbol: String {
        switch kind {
        case .folder: "folder.fill"
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .pdf: "doc.richtext"
        case .book: "book.closed"
        case .archive: "doc.zipper"
        case .text: "doc.text"
        case .document: "doc.richtext"
        case .spreadsheet: "tablecells"
        case .presentation: "rectangle.on.rectangle"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .font: "textformat"
        case .other: "doc"
        }
    }
    var badge: String {
        if fileExtension == OfflineHLSReference.fileExtension { return "HLS" }
        return fileExtension.isEmpty ? ToolText.text("file_data") : fileExtension.uppercased()
    }

    static func inspect(_ url: URL) -> FilePresentation {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if url.pathExtension.lowercased() == "movpkg" {
            return FilePresentation(kind: .video, fileExtension: "movpkg", size: FileStorageSize.bytes(at: url) ?? 0)
        }
        if url.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
            return FilePresentation(kind: .video, fileExtension: OfflineHLSReference.fileExtension, size: FileStorageSize.bytes(at: url) ?? 0)
        }
        if LocalHLSMedia.extensions.contains(url.pathExtension.lowercased()) {
            return FilePresentation(kind: .video, fileExtension: url.pathExtension.lowercased(), size: FileStorageSize.bytes(at: url) ?? 0)
        }
        if values?.isDirectory == true { return FilePresentation(kind: .folder, fileExtension: "", size: 0) }
        var ext = url.pathExtension.lowercased()
        // ImageIO identifies bytes, including extensionless JPEG/WebP/HEIF downloads.
        if let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String), type.conforms(to: .image) {
            ext = type.preferredFilenameExtension ?? ext
            return FilePresentation(kind: .image, fileExtension: ext, size: Int64(values?.fileSize ?? 0))
        }
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            let header = (try? handle.read(upToCount: 16)) ?? Data()
            if header.starts(with: Data("%PDF-".utf8)) { ext = "pdf" }
            else if ext.isEmpty, header.starts(with: [0x50, 0x4b, 0x03, 0x04]) { ext = "zip" }
        }
        return FilePresentation(kind: kind(forFileExtension: ext), fileExtension: ext, size: Int64(values?.fileSize ?? 0))
    }

    /// Filename-only classification for filtering lists without touching disk.
    /// Callers with a content-sniffed presentation should prefer its actual kind.
    static func kind(forFileExtension fileExtension: String) -> Kind {
        let ext = fileExtension.lowercased()
        if ext == "movpkg" || ext == OfflineHLSReference.fileExtension || LocalHLSMedia.extensions.contains(ext) { return .video }
        let type = UTType(filenameExtension: ext)
        let kind: Kind
        if ext == "pdf" { kind = .pdf }
        else if ["epub", "mobi", "azw", "azw3", "azw4", "prc", "pdb"].contains(ext) { kind = .book }
        else if ["zip", "rar", "7z", "tar", "gz", "gzip", "bz2", "xz", "tgz", "tbz", "tbz2", "zst", "lz4", "lzh", "cab", "iso", "dmg"].contains(ext) { kind = .archive }
        else if ["doc", "docx", "odt", "pages", "rtf", "rtfd"].contains(ext) { kind = .document }
        else if ["xls", "xlsx", "xlsm", "ods", "numbers", "csv", "tsv"].contains(ext) { kind = .spreadsheet }
        else if ["ppt", "pptx", "pps", "ppsx", "odp", "key"].contains(ext) { kind = .presentation }
        else if ["ttf", "otf", "ttc", "woff", "woff2"].contains(ext) || type?.conforms(to: .font) == true { kind = .font }
        else if ["flac", "opus", "ogg", "oga", "ape", "wv", "mka", "ac3", "dts", "amr", "dsf", "dff"].contains(ext)
                    || type?.conforms(to: .audio) == true { kind = .audio }
        else if ["mkv", "webm", "flv", "f4v", "avi", "wmv", "rm", "rmvb", "asf", "m2ts", "mts", "vob", "ogv"].contains(ext)
                    || type?.conforms(to: .movie) == true { kind = .video }
        else if type?.conforms(to: .image) == true { kind = .image }
        else if type?.conforms(to: .sourceCode) == true { kind = .code }
        else if Self.textExtensions.contains(ext) || type?.conforms(to: .text) == true { kind = .text }
        else { kind = .other }
        return kind
    }
}

/// Portable HLS folders are media packages, not folders in the file browser.
/// Resolve their playlist only when opening; directory listings do no scanning.
enum LocalHLSMedia {
    static let extensions: Set<String> = ["hls", "m3u8"]
    static func playlistURL(for url: URL) throws -> URL {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isSymbolicLink != true else { throw ReadingToolError.unsafePath }
        if info.isDirectory != true { return url }
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        return try playlist(in: root, remainingWrappers: 4)
    }

    private static func playlist(in root: URL, remainingWrappers: Int) throws -> URL {
        let children = try FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey], options: .skipsHiddenFiles)
        let preferred = ["master.m3u8", "index.m3u8", "playlist.m3u8", "main.m3u8"].map { root.appendingPathComponent($0) }
        let candidates = preferred + children
            .filter { $0.pathExtension.lowercased() == "m3u8" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for candidate in candidates {
            guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  candidate.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
                  let file = try? FileHandle(forReadingFrom: candidate) else { continue }
            let prefix = try? file.read(upToCount: 64); try? file.close()
            if let prefix, String(decoding: prefix, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
                .hasPrefix("#EXTM3U") { return candidate }
        }
        // ZIP extraction can wrap one .hls package in another. Never pick a
        // random episode from several, follow links or walk a whole file tree.
        let entries = children.filter { $0.lastPathComponent != "__MACOSX" }
        if remainingWrappers > 0, entries.count == 1, let child = entries.first,
           extensions.contains(child.pathExtension.lowercased()),
           let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
           values.isDirectory == true, values.isSymbolicLink != true,
           child.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") {
            return try playlist(in: child, remainingWrappers: remainingWrappers - 1)
        }
        throw StreamingMediaDownloadError.unavailable
    }
}

/// Logical file bytes, including the media behind an offline HLS reference.
/// Call off the main thread: packages can contain thousands of fragments.
enum FileStorageSize {
    static func bytes(at url: URL) -> Int64? {
        guard url.isFileURL else { return nil }
        let target: URL
        if url.pathExtension.lowercased() == OfflineHLSReference.fileExtension,
           (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            guard let package = try? OfflineHLSReference.packageURL(for: url) else { return nil }
            target = package
        } else { target = url }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let values = try? target.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return nil }
        if values.isRegularFile == true { return values.fileSize.map(Int64.init) }
        guard values.isDirectory == true,
              (["movpkg", OfflineHLSReference.fileExtension].contains(target.pathExtension.lowercased()) || LocalHLSMedia.extensions.contains(target.pathExtension.lowercased())),
              let files = FileManager.default.enumerator(at: target, includingPropertiesForKeys: Array(keys)) else { return nil }
        var total: Int64 = 0
        for case let file as URL in files {
            guard !Task.isCancelled else { return nil }
            guard let info = try? file.resourceValues(forKeys: keys) else { return nil }
            if info.isSymbolicLink == true { files.skipDescendants(); continue }
            if info.isRegularFile == true {
                guard let size = info.fileSize else { return nil }
                let sum = total.addingReportingOverflow(Int64(size))
                guard !sum.overflow else { return nil }
                total = sum.partialValue
            }
        }
        return total
    }
}

struct PreparedFilePreview: Sendable {
    let url: URL
    let temporaryDirectory: URL?
    static func prepare(_ original: URL) throws -> PreparedFilePreview {
        let info = FilePresentation.inspect(original)
        guard !info.fileExtension.isEmpty,
              original.pathExtension.lowercased() != info.fileExtension else {
            return PreparedFilePreview(url: original, temporaryDirectory: nil)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SouloPreview-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var name = original.lastPathComponent
        while name.utf8.count > 220 { name.removeLast() }
        let target = directory.appendingPathComponent(name).appendingPathExtension(info.fileExtension)
        do {
            do { try FileManager.default.linkItem(at: original, to: target) }
            catch { try FileManager.default.copyItem(at: original, to: target) }
            return PreparedFilePreview(url: target, temporaryDirectory: directory)
        } catch { try? FileManager.default.removeItem(at: directory); throw error }
    }
    func removeTemporaryFile() { if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) } }
}

/// Only selected children of the current directory can be removed.
/// Folders include their contents; symbolic links are never followed.
enum LibraryFileActions {
    static func rename(_ file: URL, baseName: String, in directory: URL) throws -> URL {
        let name = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."),
              !name.contains(where: { "/\\:".contains($0) }),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ReadingToolError.unsafePath
        }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true || values.isDirectory == true, values.isSymbolicLink != true,
              file.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath() == root else {
            throw ReadingToolError.unsafePath
        }
        guard file.pathExtension.lowercased() != "movpkg" else { throw ReadingToolError.unsafePath }
        let package = LocalHLSMedia.extensions.contains(file.pathExtension.lowercased())
            || file.pathExtension.lowercased() == OfflineHLSReference.fileExtension
        let filename = (values.isDirectory == true && !package) || file.pathExtension.isEmpty ? name : name + "." + file.pathExtension
        guard filename.utf8.count <= 255 else { throw ReadingToolError.limit }
        let target = directory.appendingPathComponent(filename)
        if target.standardizedFileURL == file.standardizedFileURL { return file }
        guard !FileManager.default.fileExists(atPath: target.path) else { throw ReadingToolError.conflict }
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }

    static func relocated(_ url: URL, from source: URL, to target: URL) -> URL? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path, old = source.standardizedFileURL.resolvingSymlinksInPath().path
        if path == old { return target }
        guard path.hasPrefix(old + "/") else { return nil }
        return target.appendingPathComponent(String(path.dropFirst(old.count + 1)))
    }

    /// Validate the entire selection before moving, never overwrite a name,
    /// and roll back completed moves if a later filesystem operation fails.
    static func move(_ files: [URL], from directory: URL, to destination: URL, root: URL = BookLibrary.directory) throws -> [URL] {
        let manager = FileManager.default, parent = directory.resolvingSymlinksInPath().standardizedFileURL
        let allowed = root.resolvingSymlinksInPath().standardizedFileURL
        let targetRoot = destination.resolvingSymlinksInPath().standardizedFileURL
        let targetInfo = try destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard targetInfo.isDirectory == true, targetInfo.isSymbolicLink != true,
              parent == allowed || parent.path.hasPrefix(allowed.path + "/"),
              targetRoot == allowed || targetRoot.path.hasPrefix(allowed.path + "/"), targetRoot != parent else { throw ReadingToolError.unsafePath }
        var destinations: [URL] = []
        for file in files {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            let canonical = file.standardizedFileURL.resolvingSymlinksInPath()
            guard file.isFileURL, info.isSymbolicLink != true,
                  info.isDirectory == true || info.isRegularFile == true,
                  canonical.deletingLastPathComponent().resolvingSymlinksInPath() == parent,
                  !file.lastPathComponent.hasPrefix("."), file.pathExtension.lowercased() != "movpkg",
                  targetRoot != canonical, !targetRoot.path.hasPrefix(canonical.path + "/") else { throw ReadingToolError.unsafePath }
            let target = targetRoot.appendingPathComponent(file.lastPathComponent, isDirectory: info.isDirectory == true)
            guard !manager.fileExists(atPath: target.path), !destinations.contains(target) else { throw ReadingToolError.conflict }
            destinations.append(target)
        }
        var completed = 0
        do {
            for (file, target) in zip(files, destinations) { try manager.moveItem(at: file, to: target); completed += 1 }
        } catch {
            for index in (0..<completed).reversed() { try? manager.moveItem(at: destinations[index], to: files[index]) }
            throw error
        }
        return destinations
    }

    static func delete(_ files: [URL], in directory: URL) throws {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        for file in files {
            guard file.isFileURL else { throw ReadingToolError.unsafePath }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            guard (values.isRegularFile == true || values.isDirectory == true), values.isSymbolicLink != true,
                  file.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath() == root,
                  !file.lastPathComponent.hasPrefix(".") else { throw ReadingToolError.unsafePath }
        }
        for file in files {
            // HLS references can point to system-owned packages outside Downloads.
            // Remove those packages as well when deleting their containing folder.
            var references = [file]
            if try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
               let contents = FileManager.default.enumerator(at: file,
                includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsPackageDescendants]) {
                for case let child as URL in contents where child.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
                    if (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false {
                        references.append(child)
                    }
                }
            }
            for reference in references where reference.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
                try? OfflineHLSReference.removePackage(for: reference)
            }
            try FileManager.default.removeItem(at: file)
        }
    }

    static func contains(_ url: URL, in targets: [URL]) -> Bool {
        let path = url.standardizedFileURL.path
        return targets.contains {
            let target = $0.standardizedFileURL.path
            return path == target || path.hasPrefix(target + "/")
        }
    }
}

/// Keep an app-owned copy: external providers can revoke access after handoff.
enum ExternalDocumentImporter {
    static let didImport = Notification.Name("soulo.externalDocumentImported")

    static func copyToLibrary(_ source: URL) throws -> URL {
        guard source.isFileURL else { throw ReadingToolError.unsafePath }
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let directory = BookLibrary.directory
        let root = directory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        if source.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root) { return source }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var result: Result<URL, Error> = .failure(ReadingToolError.invalid)
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { readable in
            result = Result {
                let info = try readable.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { throw ReadingToolError.unsupported }
                // Movies routinely exceed 1 GB. FileManager copies on disk;
                // the video is never loaded into memory as one Data value.
                let isVideo = FilePresentation.kind(forFileExtension: readable.pathExtension) == .video
                guard isVideo
                        || (info.fileSize ?? 0) <= 1024 * 1024 * 1024 else { throw ReadingToolError.limit }
                let files = FileManager.default
                let staging = directory.appendingPathComponent(".document-import-" + UUID().uuidString)
                defer { try? files.removeItem(at: staging) }
                try files.copyItem(at: readable, to: staging)
                var occupiedNames = Set<String>()
                while true {
                    let target = FileSafety.availableURL(name: source.lastPathComponent, directory: directory, excluding: occupiedNames)
                    // Publish the complete copy without replacing a concurrent import.
                    if renamex_np(staging.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
                    let code = errno
                    guard code == EEXIST else {
                        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                    }
                    occupiedNames.insert(target.lastPathComponent)
                }
            }
        }
        if let coordinationError { throw coordinationError }
        let imported = try result.get()
        NotificationCenter.default.post(name: didImport, object: imported)
        return imported
    }
}
