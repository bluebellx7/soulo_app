import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

private enum FileRelocationError: LocalizedError {
    case busy
    case exporting

    var errorDescription: String? {
        switch self {
        case .busy: ToolText.text("files_move_busy")
        case .exporting: ToolText.text("video_export_busy")
        }
    }
}

struct LocalFile: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let directory: Bool
    let info: FilePresentation
    var modifiedAt: Date = .distantPast
    var coverURL: URL?
    var isUserScript = false
}
struct LibraryFilesView: View {
    @Environment(\.libraryPageIsActive) private var libraryPageIsActive
    @Environment(\.scenePhase) private var scenePhase
    var directory: URL = BookLibrary.directory
    var embeddedInLibrary = false
    @AppStorage("files.gridView") private var showsGrid = false
    @State private var files: [LocalFile] = []
    @State private var hasLoaded = false
    @ObservedObject private var recentPlayback = RecentLocalPlaybackStore.shared
    @ObservedObject private var bookLibrary = BookLibrary.shared
    @ObservedObject private var torrents = TorrentDownloadService.shared
    @ObservedObject private var videoExports = OfflineVideoExportQueue.shared
    @State private var recentMedia: LocalFile?
    @State private var recentBook: LibraryBook?
    @State private var selected = Set<String>()
    @State private var isSelecting = false
    @State private var importing = false
    @State private var importingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var plainTextFile: LocalFile?
    @State private var archive: LocalFile?
    @State private var book: LibraryBook?
    @State private var preview: LocalFile?
    @State private var webArchivePreview: LocalFile?
    @State private var videoPreview: LocalFile?
    @State private var extensionPackage: LocalFile?
    @State private var scriptPackage: BrowserExtensionInstallCandidate?
    @State private var extensionInstallNotice: String?
    @State private var photoSaveNotice: String?
    @State private var openedDirectory: LocalFile?
    @State private var showTransfer = false
    @State private var showMedia = false
    @State private var password = ""
    @State private var format = "zip"
    @State private var compressing = false
    @State private var compressionDirectory: URL?
    @State private var busy = false
    @State private var archiveRunning = false
    @State private var completedImports = 0
    @State private var totalImports = 0
    @State private var error: String?
    @State private var operation = FileOperationProgress()
    @State private var reloadTask: Task<Void, Never>?
    @State private var pendingDeletion: [URL] = []
    @State private var deletionAnchor: String?
    @State private var renamingFile: LocalFile?
    @State private var renameText = ""
    @State private var movingURLs: [URL] = []
    @State private var moveDestination: URL?
    @State private var choosingMoveDestination = false
    @State private var search = ""
    @State private var kind: LibraryFileFilter = .all
    @State private var sort: LibraryListSort = .nameAscending

    private var visibleFiles: [LocalFile] {
        LibraryFileQuery.apply(files, search: search, kind: kind, sort: sort,
            url: { $0.url }, presentation: { $0.info }, modifiedAt: { $0.modifiedAt })
    }
    private var recentBookCandidate: LibraryBook? {
        bookLibrary.books.filter { $0.fraction > 0 && $0.fraction < 0.99 }.max { $0.openedAt < $1.openedAt }
    }
    private var continuationRevision: String {
        [directory.path, String(libraryPageIsActive), recentPlayback.latestURL?.path ?? "", recentBookCandidate?.id ?? "",
         String(recentBookCandidate?.openedAt.timeIntervalSince1970 ?? 0)].joined(separator: "|")
    }
    @ViewBuilder private var continueActions: some View {
        if directory.standardizedFileURL == BookLibrary.directory.standardizedFileURL && search.isEmpty && !isSelecting {
            if let recentMedia, recentPlayback.latestURL == recentMedia.url {
                HStack(spacing: 12) {
                    Button {
                        if !DownloadManagerService.shared.didDeleteLocalFile(at: recentMedia.url) { open(recentMedia) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.circle")
                                .font(.system(size: 22))
                                .frame(width: 48, height: 48)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(FeatureText.text("Continue playing")).font(.subheadline.weight(.semibold))
                                Text(recentPlayback.title ?? recentMedia.url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).frame(minHeight: 44)
                        .accessibilityIdentifier("files.continue-playing")
                    Button {
                        recentPlayback.dismissLatest()
                        self.recentMedia = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(LanguageManager.shared.localizedString("delete") + " · " + FeatureText.text("Continue playing"))
                    .accessibilityIdentifier("files.dismiss-continue-playing")
                }
                .padding(.vertical, 12)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                .alignmentGuide(.listRowSeparatorLeading) { _ in 56 }
            }
            if let recentBook {
                Button { book = recentBook } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "book")
                            .font(.system(size: 22))
                            .frame(width: 48, height: 48)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(FeatureText.text("Continue reading")).font(.subheadline.weight(.semibold))
                            Text(recentBook.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.buttonStyle(.plain).frame(minHeight: 44)
                    .padding(.vertical, 12)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 56 }
            }
        }
    }
    private var queryControls: some View {
        LibraryQueryControls(search: $search, kind: $kind, sort: $sort)
    }
    var body: some View {
        Group {
            if showsGrid { gridContent } else { listContent }
        }
        .onDrop(of: [.data], isTargeted: nil) { providers in
            guard !busy, !isSelecting, !providers.isEmpty, providers.count <= 100 else { return false }
            importProviders(providers)
            return true
        }
        .disabled(busy)
        .overlay { if !hasLoaded { ProgressView() } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelecting { selectionActions }
        }
        .navigationTitle(embeddedInLibrary ? LanguageManager.shared.localizedString("library") : directory == BookLibrary.directory ? ToolText.text("files") : directory.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .mediaPlayerNavigation(enabled: !embeddedInLibrary)
        .toolbar {
            if libraryPageIsActive {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !isSelecting {
                        Menu {
                            Button { importing = true } label: { ToolMenuLabel(key: "import_files", symbol: "folder") }
                            Button { importingPhotos = true } label: { ToolMenuLabel(key: "import_photos", symbol: "photo") }
                        } label: { Image(systemName: "folder.badge.plus") }
                            .accessibilityLabel(ToolText.text("import_files"))
                            .accessibilityIdentifier("files.import")
                        Button { showTransfer = true } label: { Image(systemName: "wifi") }
                            .accessibilityLabel(ToolText.text("wifi_transfer"))
                            .accessibilityIdentifier("files.wifi")
                    }
                    Button { showsGrid.toggle() } label: {
                        Image(systemName: showsGrid ? "list.bullet" : "square.grid.2x2")
                    }
                    .accessibilityLabel(LanguageManager.shared.localizedString(showsGrid ? "platform_list_view" : "platform_grid_view"))
                    .accessibilityIdentifier("files.viewMode")
                    Button {
                        if isSelecting { endSelection() } else { isSelecting = true }
                    } label: {
                        Image(systemName: isSelecting ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .accessibilityLabel(ToolText.text(isSelecting ? "done" : "select"))
                    .accessibilityIdentifier("files.selectionMode")
                    .accessibilityAddTraits(isSelecting ? .isSelected : [])
                    .disabled(busy || (!isSelecting && files.isEmpty))
                }
            }
        }
        .task(id: continuationRevision) {
            guard libraryPageIsActive else { return }
            guard directory.standardizedFileURL == BookLibrary.directory.standardizedFileURL else { return }
            let mediaURL = recentPlayback.latestURL
            let lastBook = recentBookCandidate
            let result = await Task.detached { () -> (LocalFile?, LibraryBook?) in
                var media: LocalFile?
                if let mediaURL, FileManager.default.fileExists(atPath: mediaURL.path) {
                    let info = FilePresentation.inspect(mediaURL)
                    if [.video, .audio].contains(info.kind) { media = LocalFile(url: mediaURL, directory: false, info: info) }
                }
                let readable = lastBook.flatMap { FileManager.default.fileExists(atPath: $0.url.path) ? $0 : nil }
                return (media, readable)
            }.value
            guard !Task.isCancelled else { return }
            recentMedia = result.0; recentBook = result.1
        }
        .onAppear { if libraryPageIsActive { reload() } }
        .onReceive(videoExports.didSave) { output in
            if libraryPageIsActive,
               output.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path {
                reload()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ExternalDocumentImporter.didImport).receive(on: RunLoop.main)) { notification in
            if libraryPageIsActive, let output = notification.object as? URL,
               output.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path {
                reload()
            }
        }
        .onCompatibleChange(of: libraryPageIsActive) { _, active in
            if active { reload() } else { reloadTask?.cancel() }
        }
        .onCompatibleChange(of: scenePhase) { _, phase in
            if phase == .active && libraryPageIsActive { reload() }
        }
        .onDisappear { reloadTask?.cancel() }
        .alert(ToolText.text("rename_file"), isPresented: Binding(
            get: { renamingFile != nil }, set: { if !$0 { renamingFile = nil } }
        )) {
            TextField(ToolText.text("file_name"), text: $renameText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(LanguageManager.shared.localizedString("save")) {
                if let file = renamingFile { rename(file, to: renameText) }
                renamingFile = nil
            }.disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(ToolText.text("cancel"), role: .cancel) { renamingFile = nil }
        } message: {
            if renamingFile?.directory != true { Text(ToolText.text("rename_file_extension_hint")) }
        }
        .sheet(isPresented: $choosingMoveDestination, onDismiss: {
            if let moveDestination { moveFiles(movingURLs, to: moveDestination) }
            movingURLs = []; moveDestination = nil
        }) {
            NavigationStack {
                FileDestinationView(selection: $moveDestination, excluding: movingURLs, currentDirectory: directory)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ToolText.text("cancel")) { choosingMoveDestination = false } } }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            Task {
                do {
                    let urls = try result.get()
                    busy = true
                    completedImports = 0; totalImports = urls.count
                    defer {
                        busy = false; totalImports = 0
                        reload()
                    }
                    for url in urls {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        let target = FileSafety.availableURL(name: url.lastPathComponent, directory: directory)
                        try await Task.detached { try FileManager.default.copyItem(at: url, to: target) }.value
                        completedImports += 1
                    }
                } catch { self.error = error.localizedDescription }
            }
        }
        .photosPicker(isPresented: $importingPhotos, selection: $photos, maxSelectionCount: 100, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onCompatibleChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            busy = true
            completedImports = 0; totalImports = items.count
            Task {
                defer { busy = false; totalImports = 0; photos = []; reload() }
                do {
                    for item in items {
                        guard let file = try await item.loadTransferable(type: LibraryImportFile.self) else { throw ReadingToolError.unsupported }
                        _ = try await Task.detached { try LibraryFileImport.commit(file.url, to: directory) }.value
                        completedImports += 1
                    }
                } catch { self.error = error.localizedDescription }
            }
        }
        .compatibleNavigationDestination(item: $plainTextFile) { file in
            TextDocumentPreview(url: file.url).navigationTitle(file.url.lastPathComponent)
        }
        .compatibleNavigationDestination(item: $book) { BookReaderView(book: $0) }
        .compatiblePreviewDestination(item: $preview, isMedia: { [.video, .audio].contains($0.info.kind) }) { file in
            LocalDocumentContent(url: file.url)
        }
        .sheet(item: $webArchivePreview) { file in
            NavigationStack {
                LocalDocumentContent(url: file.url)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(AppLocalization.string("done")) { webArchivePreview = nil }
                        }
                    }
            }
        }
        .fullScreenCover(item: $videoPreview) { file in
            LibraryVideoPreview { LocalDocumentContent(url: file.url) }
        }
        .sheet(item: $extensionPackage) { file in
            LocalWebExtensionInstallView(url: file.url) { record in
                extensionInstallNotice = AppAccessibility.formatted("extension_installed_success_desc", record.name)
            }
        }
        .sheet(item: $scriptPackage) { candidate in
            BrowserPackageInstallView(candidate: candidate) { message in
                scriptPackage = nil
                extensionInstallNotice = message
            }
        }
        .statusNotice($extensionInstallNotice, identifier: "files.extension-installed")
        .statusNotice($photoSaveNotice, identifier: "files.photo-saved")
        .compatibleNavigationDestination(item: $openedDirectory) { folder in
            LibraryFilesView(directory: folder.url)
        }
        .compatibleNavigationDestination(item: $archive) { [directory] file in ArchiveBrowserView(url: file.url, directory: directory) }
        .navigationDestination(isPresented: $showMedia) { MediaPlayerPage() }
        .navigationDestination(isPresented: $showTransfer) { [directory] in WiFiTransferView(directory: directory) }
        .navigationDestination(isPresented: $compressing) {

            Form {
                Picker(ToolText.text("format"), selection: $format) {
                    Text("ZIP").tag("zip")
                    Text("7z").tag("7z")
                }.pickerStyle(.segmented)
                .segmentedValueSwipe(selection: $format, values: ["zip", "7z"])
                NavigationLink {
                    FileDestinationView(selection: $compressionDirectory)
                } label: {
                    LabeledContent(
                        ToolText.text("destination"), value: (compressionDirectory ?? directory).lastPathComponent)
                }
                SecureField(ToolText.text("optional_password"), text: $password)
                Text(ToolText.text("compression_hint")).font(.footnote).foregroundStyle(.secondary)
                Button(ToolText.text("compress")) {
                    compressing = false
                    let files = files.filter { selected.contains($0.id) }.map(\.url)
                    let password = password.isEmpty ? nil : password
                    let selectedFormat = format
                    let destination = compressionDirectory ?? directory
                    run {
                        try ArchiveService.create(
                            files: files, format: selectedFormat, directory: destination, password: password,
                            operation: operation)
                    }
                }
            }.navigationTitle(ToolText.text("compress"))
                .toolbar { Button(ToolText.text("cancel")) { compressing = false } }

        }
        .overlay {
            if busy {
                if archiveRunning { FileOperationOverlay(operation: operation) }
                else {
                    CountedProgressView(completed: completedImports, total: totalImports)
                        .padding(24).frame(width: 230)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityIdentifier("files.importProgress")
                }
            }
        }
        .alert(ToolText.text("error"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(ToolText.text("done")) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }
    private func importProviders(_ providers: [NSItemProvider]) {
        busy = true
        completedImports = 0; totalImports = providers.count
        Task {
            defer { busy = false; totalImports = 0; reload() }
            do {
                for provider in providers {
                    let staged = try await LibraryFileImport.receive(provider)
                    _ = try await Task.detached { try LibraryFileImport.commit(staged, to: directory) }.value
                    completedImports += 1
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    private var listContent: some View {
        List {
            Section { queryControls }
            Section {
                continueActions
                if hasLoaded && !files.isEmpty && visibleFiles.isEmpty {
                    CompatibleUnavailableView(LanguageManager.shared.localizedString("no_results"), systemImage: "magnifyingglass")
                }
                if hasLoaded && files.isEmpty {
                    IllustratedToolEmptyState(scene: .files, title: ToolText.text("files_empty"))
                }
                ForEach(visibleFiles) { file in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            if file.directory && !isSelecting {
                                Button { openedDirectory = file } label: {
                                    HStack(spacing: 8) {
                                        fileLabel(file)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 44, height: 44)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("files.item.\(file.url.lastPathComponent)")
                            } else {
                                Button { open(file) } label: { fileLabel(file) }
                                    .buttonStyle(.plain)
                                if isSelecting {
                                    Button {
                                        if !selected.insert(file.id).inserted { selected.remove(file.id) }
                                    } label: {
                                        Image(systemName: selected.contains(file.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 19, weight: .regular))
                                            .foregroundStyle(selected.contains(file.id) ? Color.themePrimary : Color.secondary.opacity(0.45))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(ToolText.text("select") + " " + file.url.lastPathComponent)
                                    .accessibilityIdentifier("files.select.\(file.url.lastPathComponent)")
                                    .accessibilityAddTraits(selected.contains(file.id) ? .isSelected : [])
                                }
                            }
                        }
                        if let status = videoExports.status(for: file.url) {
                            OfflineVideoExportStatusView(status: status) { videoExports.cancel(file.url) }
                                .padding(.leading, 56)
                        }
                    }
                    .padding(.vertical, 12)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                    .listRowBackground(selected.contains(file.id) ? Color.themePrimary.opacity(0.07) : Color(uiColor: .secondarySystemGroupedBackground))
                    .listRowSeparatorTint(Color.primary.opacity(0.08))
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 56 }
                    .modifier(LibraryFileDragModifier(url: file.url, enabled: !file.directory && !isSelecting && !busy
                        && !["movpkg", OfflineHLSReference.fileExtension].contains(file.url.pathExtension.lowercased())))
                    .contextMenu {
                        if file.isUserScript { installScriptAction(file) }
                        extractAudioAction(file)
                        if OfflineVideoConversionService.supports(file.url) {
                            Button { exportMP4(file) } label: { Label(ToolText.text("video_export_mp4"), systemImage: "film") }
                                .disabled(videoExports.isExporting(file.url))
                                .accessibilityIdentifier("files.export-mp4")
                        }
                        if !file.directory {
                            saveToPhotosAction(file)
                            if !["movpkg", OfflineHLSReference.fileExtension].contains(file.url.pathExtension.lowercased()) {
                                Button { plainTextFile = file } label: { ToolMenuLabel(key: "open_as_text", symbol: "doc.text") }
                            }
                            if file.url.pathExtension.lowercased() != "movpkg" { renameAction(file) }
                            if !["movpkg", OfflineHLSReference.fileExtension].contains(file.url.pathExtension.lowercased()) {
                                ShareLink(item: file.url) { Label(ToolText.text("share"), systemImage: "square.and.arrow.up") }
                            }
                            if file.url.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
                                Button {
                                    exportHLS(file)
                                } label: {
                                    Label(LanguageManager.shared.localizedString("save") + " HLS", systemImage: "square.and.arrow.down")
                                }
                            }
                        }
                        if file.directory { renameAction(file) }
                        if file.url.pathExtension.lowercased() != "movpkg" { moveAction([file.url]) }
                        Button(ToolText.text("delete_files"), systemImage: "trash", role: .destructive) {
                            pendingDeletion = [file.url]; deletionAnchor = file.id
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        // Keep the row and its confirmation presenter visible until confirmed.
                        Button {
                            pendingDeletion = [file.url]; deletionAnchor = file.id
                        } label: { Label(ToolText.text("delete_files"), systemImage: "trash") }
                        .tint(.red)
                    }
                    .background(LibrarySwipeActionsRegion())
                    .fileDeletionConfirmation(isPresented: deletionBinding(file.id), count: pendingDeletion.count, includesFolders: deletionIncludesFolders, confirm: deleteSelectedFiles)
                }
            }
        }
        .libraryListLayout(embedded: embeddedInLibrary)
        .accessibilityIdentifier("files.list")
    }

    private var gridContent: some View {
        let margin = embeddedInLibrary ? LibraryPageLayout.horizontalMargin : 20
        return GeometryReader { geometry in
            ScrollView {
                queryControls
                    .padding(.horizontal, 16)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26))
                    .padding(.horizontal, margin)
                    .padding(.bottom, 8)
                VStack(alignment: .leading, spacing: 12) { continueActions }.padding(.horizontal, margin)
                if hasLoaded && !files.isEmpty && visibleFiles.isEmpty {
                    CompatibleUnavailableView(LanguageManager.shared.localizedString("no_results"), systemImage: "magnifyingglass")
                }
                if hasLoaded && files.isEmpty {
                    IllustratedToolEmptyState(scene: .files, title: ToolText.text("files_empty"))
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height * 0.7)
                } else {
                    let count = geometry.size.width < 600 ? 3 : max(3, Int(geometry.size.width / 160))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: count), alignment: .leading, spacing: 24) {
                        ForEach(visibleFiles) { file in
                            VStack(alignment: .leading, spacing: 8) {
                                if file.directory && !isSelecting {
                                    NavigationLink { LibraryFilesView(directory: file.url) } label: { gridLabel(file) }
                                } else {
                                    Button { open(file) } label: { gridLabel(file) }
                                }
                                if let status = videoExports.status(for: file.url) {
                                    OfflineVideoExportStatusView(status: status) { videoExports.cancel(file.url) }
                                }
                            }
                            .buttonStyle(.plain)
                            .overlay(alignment: .topTrailing) {
                                if isSelecting {
                                    Button {
                                        if !selected.insert(file.id).inserted { selected.remove(file.id) }
                                    } label: {
                                        Image(systemName: selected.contains(file.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 17, weight: .light))
                                            .foregroundStyle(selected.contains(file.id) ? Color.themePrimary : Color.secondary.opacity(0.5))
                                            .background {
                                                Circle().fill(.white.opacity(selected.contains(file.id) ? 0.9 : 0.25))
                                            }
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(ToolText.text("select") + " " + file.url.lastPathComponent)
                                    .accessibilityIdentifier("files.select.\(file.url.lastPathComponent)")
                                    .accessibilityAddTraits(selected.contains(file.id) ? .isSelected : [])
                                }
                            }
                            .modifier(LibraryFileDragModifier(url: file.url, enabled: !file.directory && !isSelecting && !busy
                                && !["movpkg", OfflineHLSReference.fileExtension].contains(file.url.pathExtension.lowercased())))
                            .contextMenu {
                                if file.isUserScript { installScriptAction(file) }
                                extractAudioAction(file)
                                if OfflineVideoConversionService.supports(file.url) {
                                    Button { exportMP4(file) } label: { Label(ToolText.text("video_export_mp4"), systemImage: "film") }
                                        .disabled(videoExports.isExporting(file.url))
                                        .accessibilityIdentifier("files.export-mp4")
                                }
                                if !file.directory {
                                    saveToPhotosAction(file)
                                    if !["movpkg", OfflineHLSReference.fileExtension].contains(file.url.pathExtension.lowercased()) {
                                        Button { plainTextFile = file } label: { ToolMenuLabel(key: "open_as_text", symbol: "doc.text") }
                                    }
                                    if file.url.pathExtension.lowercased() != "movpkg" { renameAction(file) }
                                    if !["movpkg", OfflineHLSReference.fileExtension].contains(file.url.pathExtension.lowercased()) {
                                        ShareLink(item: file.url) { Label(ToolText.text("share"), systemImage: "square.and.arrow.up") }
                                    }
                                    if file.url.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
                                        Button {
                                            exportHLS(file)
                                        } label: {
                                            Label(LanguageManager.shared.localizedString("save") + " HLS", systemImage: "square.and.arrow.down")
                                        }
                                    }
                                }
                                if file.directory { renameAction(file) }
                                if file.url.pathExtension.lowercased() != "movpkg" { moveAction([file.url]) }
                                Button(ToolText.text("delete_files"), systemImage: "trash", role: .destructive) {
                                    pendingDeletion = [file.url]; deletionAnchor = file.id
                                }
                            }
                            .fileDeletionConfirmation(isPresented: deletionBinding(file.id), count: pendingDeletion.count, includesFolders: deletionIncludesFolders, confirm: deleteSelectedFiles)
                        }
                    }
                    .padding(.horizontal, margin).padding(.vertical, 18)
                }
            }
            .compatibleScrollTopMargin(24)
            .background(Color(uiColor: .systemGroupedBackground))
            .accessibilityIdentifier("files.grid")
        }
    }

    private func gridLabel(_ file: LocalFile) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            FileThumbnailView(file: file)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.06)) }
            Text(file.url.lastPathComponent)
                .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                .lineLimit(1).truncationMode(.middle)
            fileMetadata(file)
        }
        .contentShape(Rectangle())
        .accessibilityIdentifier("files.item.\(file.url.lastPathComponent)")
    }

    private var selectedURLs: [URL] { files.filter { selected.contains($0.id) }.map(\.url) }
    private var deletionIncludesFolders: Bool {
        files.contains { $0.directory && pendingDeletion.contains($0.url) }
    }
    private var selectionContainsUnshareableItems: Bool {
        files.contains { selected.contains($0.id) && ($0.directory || ["movpkg", OfflineHLSReference.fileExtension].contains($0.url.pathExtension.lowercased())) }
    }

    private func fileLabel(_ file: LocalFile) -> some View {
        HStack(spacing: 12) {
            FileThumbnailView(file: file)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(file.url.lastPathComponent)
                    .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                    .lineLimit(1).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                fileMetadata(file)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minHeight: 48).contentShape(Rectangle())
        .accessibilityIdentifier("files.item.\(file.url.lastPathComponent)")
    }

    private func fileMetadata(_ file: LocalFile) -> some View {
        let partial = file.directory ? nil : torrents.partialFileProgress(for: file.url)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                if file.directory {
                    Text(ToolText.text("file_folder")).font(.caption)
                } else {
                    Text(file.info.badge)
                        .font(.system(.caption2, design: .rounded).weight(.semibold))
                    if let partial {
                        Text("\(ToolText.text("torrent_incomplete")) · \(partial.progress.formatted(.percent.precision(.fractionLength(1))))")
                            .font(.caption.monospacedDigit())
                            .accessibilityIdentifier("files.partial.\(file.url.lastPathComponent)")
                    } else {
                        Text(ByteCountFormatter.string(fromByteCount: file.info.size, countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .accessibilityIdentifier("files.size.\(file.url.lastPathComponent)")
                    }
                }
            }
            if let partial {
                Text("\(ByteCountFormatter.string(fromByteCount: partial.completed, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: partial.total, countStyle: .file))")
                    .font(.caption.monospacedDigit())
                    .accessibilityIdentifier("files.size.\(file.url.lastPathComponent)")
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private var selectionActions: some View {
        VStack(spacing: 8) {
            HStack {
                Text(String(format: ToolText.text("selected_files_count"), selected.count)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(ToolText.text("cancel")) { endSelection() }.font(.caption)
            }
            AdaptiveActionRow(spacing: 8) {
                moveAction(selectedURLs).buttonStyle(CompactActionButtonStyle())
                Button { compressing = true } label: { Label(ToolText.text("compress"), systemImage: "doc.zipper") }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(selectionContainsUnshareableItems)
                ShareLink(items: selectedURLs) { Label(ToolText.text("share"), systemImage: "square.and.arrow.up") }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(selectionContainsUnshareableItems)
                Button(role: .destructive) {
                    pendingDeletion = selectedURLs; deletionAnchor = "selection"
                } label: { Label(ToolText.text("delete_files"), systemImage: "trash") }
                        .tint(.red)
                    .buttonStyle(CompactActionButtonStyle())
                    .fileDeletionConfirmation(isPresented: deletionBinding("selection"), count: pendingDeletion.count, includesFolders: deletionIncludesFolders, confirm: deleteSelectedFiles)
            }
            .disabled(selected.isEmpty)
        }
        .padding(12).background(.regularMaterial)
        .disabled(busy)
    }

    private func deletionBinding(_ anchor: String) -> Binding<Bool> {
        Binding(get: { deletionAnchor == anchor }, set: {
            if !$0, deletionAnchor == anchor { deletionAnchor = nil }
        })
    }

    private func endSelection() {
        selected.removeAll()
        isSelecting = false
    }

    private func renameAction(_ file: LocalFile) -> some View {
        Button(ToolText.text("rename_file"), systemImage: "pencil") {
            renameText = file.directory ? file.url.lastPathComponent : file.url.deletingPathExtension().lastPathComponent
            renamingFile = file
        }
    }

    private func moveAction(_ urls: [URL]) -> some View {
        Button { movingURLs = urls; moveDestination = nil; choosingMoveDestination = true } label: {
            Label(ToolText.text("files_move"), systemImage: "folder")
        }.accessibilityIdentifier("files.move")
    }

    private func ensureRelocationIsAvailable(_ urls: [URL]) throws {
        guard !videoExports.containsExport(in: urls) else { throw FileRelocationError.exporting }
        guard !DownloadManagerService.shared.downloads.contains(where: {
            LibraryFileActions.contains($0.localURL, in: urls) && [.inProgress, .paused].contains($0.status)
        }) else { throw FileRelocationError.busy }
    }
    private func updateRelocatedReferences(from source: URL, to target: URL) throws {
        let books = BookLibrary.shared.books.compactMap { book -> (String, URL, URL)? in
            let old = BookLibrary.directory.appendingPathComponent(book.fileName)
            guard let next = LibraryFileActions.relocated(old, from: source, to: target) else { return nil }
            return (book.id, old, next)
        }
        do {
            for (id, _, next) in books { try BookLibrary.shared.updateFileReference(bookIDs: [id], to: next) }
        } catch {
            for (id, old, _) in books { try? BookLibrary.shared.updateFileReference(bookIDs: [id], to: old) }
            throw error
        }
        let downloads = DownloadManagerService.shared.downloads.map(\.localURL)
        for old in downloads {
            if let next = LibraryFileActions.relocated(old, from: source, to: target) {
                DownloadManagerService.shared.updateFileReference(from: old, to: next)
            }
        }
        RecentLocalPlaybackStore.shared.relocate(from: source, to: target)
        MediaSession.shared.updateFileReference(from: source, to: target)
    }
    private func rename(_ file: LocalFile, to name: String) {
        do { try ensureRelocationIsAvailable([file.url]) } catch { self.error = error.localizedDescription; return }
        let directory = directory
        busy = true
        Task {
            defer { busy = false; reload() }
            do {
                let target = try await Task.detached { try LibraryFileActions.rename(file.url, baseName: name, in: directory) }.value
                guard target != file.url else { return }
                do { try updateRelocatedReferences(from: file.url, to: target) }
                catch { try await Task.detached { try FileManager.default.moveItem(at: target, to: file.url) }.value; throw error }
                if selected.remove(file.id) != nil { selected.insert(target.path) }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func moveFiles(_ urls: [URL], to destination: URL) {
        do { try ensureRelocationIsAvailable(urls) } catch { self.error = error.localizedDescription; return }
        let source = directory
        busy = true
        Task {
            defer { busy = false; reload() }
            do {
                let targets = try await Task.detached { try LibraryFileActions.move(urls, from: source, to: destination) }.value
                do {
                    for (old, next) in zip(urls, targets) { try updateRelocatedReferences(from: old, to: next) }
                } catch {
                    for (old, next) in zip(urls, targets) {
                        try? await Task.detached { try FileManager.default.moveItem(at: next, to: old) }.value
                        try? updateRelocatedReferences(from: next, to: old)
                    }
                    throw error
                }
                endSelection()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func deleteSelectedFiles() {
        let targets = pendingDeletion
        pendingDeletion = []
        let manager = DownloadManagerService.shared
        let relatedDownloads = manager.downloads.filter { LibraryFileActions.contains($0.localURL, in: targets) }
        guard !videoExports.containsExport(in: targets) else { error = ToolText.text("video_export_busy"); return }
        guard !relatedDownloads.contains(where: { [.inProgress, .paused].contains($0.status) }) else {
            error = ToolText.text("delete_files_busy"); return
        }
        let bookIDs = BookLibrary.shared.books.filter { LibraryFileActions.contains($0.url, in: targets) }.map(\.id)
        busy = true
        Task {
            do {
                try await Task.detached { try LibraryFileActions.delete(targets, in: directory) }.value
                targets.forEach { manager.didDeleteLocalFile(at: $0) }
                relatedDownloads.forEach { manager.delete($0) }
                manager.removeMissingFiles()
                for id in bookIDs { BookLibrary.shared.remove(id) }
            } catch { self.error = error.localizedDescription }
            busy = false; reload()
        }
    }

    private func reload() {
        DownloadManagerService.shared.reconcileMissingLocalPlayback()
        reloadTask?.cancel()
        let directory = directory
        let covers = Dictionary(BookLibrary.shared.books.filter { $0.hasCover == true }.map { ($0.url.standardizedFileURL, $0.coverURL) }, uniquingKeysWith: { first, _ in first })
        reloadTask = Task {
            do {
                let result = try await Task.detached {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    return try FileManager.default.contentsOfDirectory(at: directory,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey], options: .skipsHiddenFiles)
                        .compactMap { url -> LocalFile? in
                            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
                            guard values.isSymbolicLink != true else { return nil }
                            let presentation = FilePresentation.inspect(url)
                            return LocalFile(url: url,
                                directory: values.isDirectory == true && presentation.kind == .folder,
                                info: presentation, modifiedAt: values.contentModificationDate ?? .distantPast,
                                coverURL: covers[url.standardizedFileURL],
                                isUserScript: values.isDirectory != true && BrowserExtensionInstallCandidate.userScript(fileURL: url) != nil)
                        }.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
                }.value
                guard !Task.isCancelled else { return }
                hasLoaded = true
                files = result; selected.formIntersection(Set(result.map(\.id)))
            } catch { if !Task.isCancelled { hasLoaded = true; self.error = error.localizedDescription } }
        }
    }

    private func installScriptAction(_ file: LocalFile) -> some View {
        Button {
            let download = DownloadManagerService.shared.downloads.first { $0.localURL == file.url && $0.status == .finished }
            scriptPackage = BrowserExtensionInstallCandidate.userScript(
                fileURL: file.url, sourceURL: download.flatMap { URL(string: $0.sourceURLString) })
        } label: {
            ToolMenuLabel(key: "install", symbol: "arrow.down.app")
        }
        .accessibilityIdentifier("files.install-userscript")
    }

    private func open(_ file: LocalFile) {
        if isSelecting {
            if !selected.insert(file.id).inserted { selected.remove(file.id) }
            return
        }
        let ext = file.info.fileExtension
        if !file.directory, file.url.pathExtension.lowercased() == "crx" {
            extensionPackage = file
        } else if !file.directory, ext == WebPageArchiveService.fileExtension {
            webArchivePreview = file
        } else if ArchiveService.extensions.contains(ext) {
            archive = file
        } else if BookFormat.extensions.contains(ext) && !file.url.pathExtension.isEmpty {
            Task {
                do { book = try await BookLibrary.shared.add(file.url) } catch {
                    self.error = error.localizedDescription
                }
            }
        } else if file.info.kind == .video, #available(iOS 16.4, *) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { videoPreview = file }
        } else if file.info.kind == .video || file.info.kind == .audio {
            // The file list must use the same codec and partial-torrent checks
            // as download previews; a .mp4 suffix does not guarantee native video.
            preview = file
        } else if ["movpkg", OfflineHLSReference.fileExtension].contains(ext)
                    || (UTType(filenameExtension: ext).map { $0.conforms(to: .audio) || $0.conforms(to: .movie) } ?? false) {
            MediaSession.shared.open(url: file.url)
            showMedia = true
        } else {
            preview = file
        }
    }
    @ViewBuilder
    private func saveToPhotosAction(_ file: LocalFile) -> some View {
        let isVideo = file.info.kind == .video
        if file.info.kind == .image || (isVideo && !OfflineVideoConversionService.supports(file.url)
            && !LocalHLSMedia.extensions.contains(file.info.fileExtension)) {
            LibrarySaveMediaToPhotosButton(url: file.url, isVideo: isVideo, notice: $photoSaveNotice, error: $error)
        }
    }

    @ViewBuilder private func extractAudioAction(_ file: LocalFile) -> some View {
        if (!file.directory || OfflineVideoConversionService.supports(file.url)),
           OfflineVideoConversionService.canExtractAudio(file.url) {
            Button { videoExports.enqueue(file.url, to: .folder(directory), audioOnly: true) } label: {
                Label(AppLocalization.string("audio_extract"), systemImage: "waveform")
            }
            .disabled(busy || videoExports.isExporting(file.url))
            .accessibilityIdentifier("files.extract-audio")
        }
    }

    private func exportMP4(_ file: LocalFile) {
        guard !busy else { return }
        videoExports.enqueue(file.url, to: .folder(directory))
    }

    private func exportHLS(_ file: LocalFile) {
        let referenceURL = file.url
        let sourceURL = DownloadManagerService.shared.downloads
            .first(where: { $0.localURL == referenceURL })
            .flatMap { URL(string: $0.sourceURLString) }
        let directory = referenceURL.deletingLastPathComponent()
        let progress = FileOperationProgress()
        progress.progress.totalUnitCount = 0
        operation = progress; archiveRunning = true
        busy = true
        Task {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try await PortableHLSBundle.export(
                        referenceURL: referenceURL, sourceURL: sourceURL, into: directory, operation: progress
                    )
                }.value
            } catch ReadingToolError.canceled { }
            catch { self.error = error.localizedDescription }
            busy = false; archiveRunning = false
            reload()
        }
    }

    private func run(_ action: @escaping () throws -> URL) {
        operation = FileOperationProgress()
        archiveRunning = true
        busy = true
        Task {
            do { _ = try await Task.detached(priority: .userInitiated) { try action() }.value } catch {
                self.error = error.localizedDescription
            }
            busy = false
            archiveRunning = false
            password = ""
            selected.removeAll()
            reload()
        }
    }
}

struct OfflineVideoExportStatusView: View {
    let status: OfflineVideoExportQueue.Status
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            switch status {
            case .queued:
                Text(ToolText.text("torrent_queued"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                cancelButton
            case .exporting(let phase, let operation):
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let fraction = min(0.99, max(0, operation.progress.fractionCompleted))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(phaseLabel(phase)).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                        }
                        ProgressView(value: fraction)
                    }
                }
                cancelButton
            case .savedWithWarning:
                Label(ToolText.text("video_export_playable_copy"), systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var cancelButton: some View {
        Button(action: cancel) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 17))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel(ToolText.text("cancel"))
        .accessibilityIdentifier("video.export.cancel")
    }

    private func phaseLabel(_ phase: OfflineVideoConversionService.Phase) -> String {
        switch phase {
        case .extractingAudio: AppLocalization.string("audio_extract")
        case .preparing: ToolText.text("video_export_mp4")
        case .muxing: ToolText.text("video_export_converting")
        case .encoding: ToolText.text("video_export_encoding")
        case .writing, .validating, .saving: ToolText.text("video_export_writing")
        }
    }
}

struct FileOperationOverlay: View {
    let operation: FileOperationProgress
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            VStack(spacing: 16) {
                if operation.progress.totalUnitCount > 0 {
                    ProgressView(value: operation.progress.fractionCompleted).progressViewStyle(.linear)
                    Text(operation.progress.fractionCompleted, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else { ProgressView() }
                Button(ToolText.text("cancel")) { operation.progress.cancel() }
            }.padding(24).frame(width: 230).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

struct ArchiveBrowserView: View {
    let url: URL
    let directory: URL
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var destination: URL?
    @State private var entries: [ArchiveEntryInfo] = []
    @State private var entryPreview: ArchiveEntryPreview?
    @State private var error: String?
    @State private var busy = false
    @State private var operation = FileOperationProgress()
    var body: some View {

        List {
            Section {
                SecureField(ToolText.text("optional_password"), text: $password)
                Button(ToolText.text("preview_archive")) { list() }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            Section(ToolText.text("contents")) {
                ForEach(entries) { entry in
                    if entry.directory {
                        entryLabel(entry)
                    } else {
                        Button { open(entry) } label: {
                            HStack {
                                entryLabel(entry)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .foregroundStyle(.primary)
                            .contentShape(Rectangle())
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("archive.entry." + entry.path)
                    }
                }
            }
            Section {
                NavigationLink {
                    FileDestinationView(selection: $destination)
                } label: {
                    LabeledContent(ToolText.text("destination"), value: (destination ?? directory).lastPathComponent)
                }.disabled(busy)
                Button(ToolText.text("extract")) {
                    let pwd = password.isEmpty ? nil : password
                    busy = true
                    operation = FileOperationProgress()
                    let progress = operation
                    let target = destination ?? directory
                    Task {
                        do {
                            _ = try await Task.detached {
                                try ArchiveService.extract(url, to: target, password: pwd, operation: progress)
                            }.value
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                        busy = false
                    }
                }.disabled(entries.isEmpty || busy)
                Text(ToolText.text("extract_hint")).font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle(url.lastPathComponent).navigationBarTitleDisplayMode(.inline)
            .sheet(item: $entryPreview) { ArchiveEntryPreviewSheet(preview: $0) }
            .onDisappear { if busy { operation.progress.cancel() } }
            .overlay { if busy { FileOperationOverlay(operation: operation) } }
            .navigationBarBackButtonHidden(busy)
            .mediaPlayerNavigation()
            .task { if entries.isEmpty { list() } }

    }

    private func entryLabel(_ entry: ArchiveEntryInfo) -> some View {
        Label {
            VStack(alignment: .leading) {
                Text(entry.path)
                Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: entry.directory ? "folder" : "doc")
        }
    }

    private func open(_ entry: ArchiveEntryInfo) {
        guard !busy else { return }
        let archive = url
        let pwd = password.isEmpty ? nil : password
        let progress = FileOperationProgress()
        operation = progress
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let preview = try await Task.detached(priority: .userInitiated) {
                    try ArchiveService.preview(entry, in: archive, password: pwd, operation: progress)
                }.value
                try progress.check()
                entryPreview = preview
            } catch {
                if !progress.progress.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func list() {
        guard !busy else { return }
        busy = true
        error = nil
        let pwd = password.isEmpty ? nil : password
        Task {
            do { entries = try await Task.detached { try ArchiveService.list(url, password: pwd) }.value } catch {
                entries = []
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

private struct ArchiveEntryPreviewSheet: View {
    let preview: ArchiveEntryPreview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DownloadQuickLookPreview(url: preview.url)
                .navigationTitle(preview.url.lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(ToolText.text("done")) { dismiss() }
                            .accessibilityIdentifier("archive.preview.done")
                    }
                }
        }
        .onDisappear { preview.removeTemporaryFiles() }
    }
}

/// A page of app-owned folders. The selection stays within Downloads and never follows symlinks.
private struct FileDestinationView: View {
    @Binding var selection: URL?
    var excluding: [URL] = []
    var currentDirectory: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [URL] = []
    @State private var error: String?
    var body: some View {
        List {
            ForEach(folders, id: \.self) { folder in
                Button {
                    selection = folder
                    dismiss()
                } label: {
                    Label(
                        folder == BookLibrary.directory
                            ? ToolText.text("files")
                            : String(folder.path.dropFirst(BookLibrary.directory.path.count + 1)), systemImage: "folder"
                    )
                    .foregroundStyle(.primary)
                }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .navigationTitle(ToolText.text("destination"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let excluded = excluding, current = currentDirectory
                folders = try await Task.detached {
                    var result = [BookLibrary.directory]
                    guard
                        let enumerator = FileManager.default.enumerator(
                            at: BookLibrary.directory,
                            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                            options: [.skipsHiddenFiles])
                    else { return result }
                    while let url = enumerator.nextObject() as? URL {
                        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                        if values.isSymbolicLink == true {
                            enumerator.skipDescendants()
                            continue
                        }
                        if ["movpkg", "soulohls", "hls", "m3u8"].contains(url.pathExtension.lowercased()) { enumerator.skipDescendants(); continue }
                        if values.isDirectory == true { result.append(url) }
                        if result.count >= 1000 { break }
                    }
                    return result.filter { $0.standardizedFileURL != current?.standardizedFileURL && !LibraryFileActions.contains($0, in: excluded) }
                        .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                }.value
            } catch { self.error = error.localizedDescription }
        }
    }
}

private extension View {
    func fileDeletionConfirmation(isPresented: Binding<Bool>, count: Int, includesFolders: Bool, confirm: @escaping () -> Void) -> some View {
        confirmationDialog(ToolText.text(includesFolders ? "delete_items_confirm" : "delete_files_confirm"), isPresented: isPresented, titleVisibility: .visible) {
            Button(ToolText.text("delete_files"), role: .destructive, action: confirm)
            Button(ToolText.text("cancel"), role: .cancel) {}
        } message: {
            Text(String(format: ToolText.text(includesFolders ? "delete_folders_message" : "delete_files_message"), count))
        }
    }
}

struct LibrarySaveMediaToPhotosButton: View {
    let url: URL
    var isVideo = false
    @Binding var notice: String?
    @Binding var error: String?

    var body: some View {
        Button {
            Task {
                do {
                    if isVideo {
                        try await WebResourceDownloadService.shared.saveVideoToPhotos(url)
                    } else {
                        try await WebResourceDownloadService.shared.saveImageToPhotos(url)
                    }
                    notice = AppLocalization.string("resource_saved_to_photos")
                } catch {
                    self.error = error.localizedDescription
                }
            }
        } label: {
            Label(AppLocalization.string("save_to_photos"), systemImage: "photo.badge.arrow.down")
        }
        .accessibilityIdentifier(isVideo ? "library.save-video-to-photos" : "library.save-image-to-photos")
    }
}
