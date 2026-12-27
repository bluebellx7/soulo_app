import AVKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct DownloadManagerView: View {
    @Environment(\.dismiss) private var dismiss
    let highlightedItemID: UUID?
    let sourceHost: String?

    init(highlightedItemID: UUID? = nil, sourceHost: String? = nil) {
        self.highlightedItemID = highlightedItemID
        self.sourceHost = sourceHost
    }

    var body: some View {
        NavigationStack {
            DownloadManagerContentView(highlightedItemID: highlightedItemID, sourceHost: sourceHost,
                                       onCloseForSourcePage: { [dismiss] in dismiss() })
                .navigationTitle(sourceHost ?? LanguageManager.shared.localizedString("downloads"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(LanguageManager.shared.localizedString("done")) { dismiss() }
                    }
                }
        }
    }
}

struct DownloadManagerContentView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.libraryPageIsActive) private var libraryPageIsActive
    @EnvironmentObject private var searchVM: SearchViewModel
    @ObservedObject private var downloadManager = DownloadManagerService.shared
    @ObservedObject private var ed2kDownloads = ED2KDownloadService.shared
    @ObservedObject private var episodeDownloads = WebEpisodeDownloadService.shared
    @ObservedObject private var videoExports = OfflineVideoExportQueue.shared
    let highlightedItemID: UUID?
    let sourceHost: String?
    var embeddedInLibrary = false
    private let onCloseForSourcePage: (() -> Void)?
    @State private var newTask = false
    @State private var previewItem: BrowserDownloadItem?
    @State private var videoPreviewItem: BrowserDownloadItem?
    @State private var extensionPackage: BrowserDownloadItem?
    @State private var scriptPackage: BrowserExtensionInstallCandidate?
    @State private var extensionInstallNotice: String?
    @State private var photoSaveNotice: String?
    @State private var linkCopyNotice: String?
    @State private var retrying = Set<UUID>()
    @State private var playingDownload: BrowserDownloadItem?
    @State private var playingVideoDownload: BrowserDownloadItem?
    @State private var playbackPreparation: Task<Void, Never>?
    @State private var shareItem: BrowserDownloadItem?
    @State private var showDownloadsFolder = false
    @State private var showsDownloadSettings = false
    @State private var showClearConfirmation = false
    @State private var systemFile: URL?
    @State private var exportedHLSFolder: URL?
    @State private var hlsExportProgress: FileOperationProgress?
    @State private var fileError: String?
    @State private var pendingSourcePage: URL?
    @State private var fileSizes: [UUID: Int64] = [:]
    @State private var fileKinds: [UUID: FilePresentation.Kind] = [:]
    @State private var scriptDownloads: Set<UUID> = []
    @State private var search = ""
    @State private var status: DownloadStatusFilter = .all
    @State private var kind: LibraryFileFilter = .all
    @State private var sort: LibraryListSort = .newest

    private var records: [BrowserDownloadItem] {
        guard let sourceHost else { return downloadManager.downloads }
        return downloadManager.downloads.filter {
            let host = $0.originatingPageHost ?? URL(string: $0.sourceURLString)?.host?.lowercased()
            return $0.startedInPrivateBrowsing == false && host == sourceHost
        }
    }

    private var visibleDownloads: [BrowserDownloadItem] {
        DownloadListQuery.apply(records, search: search, status: status, kind: kind, sort: sort, sizes: fileSizes, kinds: fileKinds)
    }

    private struct SizeRequest: Equatable, Sendable {
        let id: UUID
        let url: URL
        let sourceURL: URL?
    }
    private var sizeRequests: [SizeRequest] {
        guard libraryPageIsActive else { return [] }
        return records.filter { $0.status == .finished }.map {
            SizeRequest(id: $0.id, url: $0.localURL, sourceURL: URL(string: $0.sourceURLString))
        }
    }
    private var preparingEpisodes: [WebEpisodeDownloadJob] {
        guard sourceHost == nil else { return [] }
        return episodeDownloads.jobs.filter { $0.status == .waiting || $0.status == .resolving }
    }

    private var hasFinishedDownloads: Bool {
        sourceHost == nil && records.contains { [.finished, .failed, .canceled].contains($0.status) }
    }

    init(highlightedItemID: UUID? = nil, embeddedInLibrary: Bool = false, sourceHost: String? = nil,
         onCloseForSourcePage: (() -> Void)? = nil) {
        self.highlightedItemID = highlightedItemID
        self.embeddedInLibrary = embeddedInLibrary
        self.sourceHost = sourceHost
        self.onCloseForSourcePage = onCloseForSourcePage
    }

    var body: some View {
        List {
            Section {
                LibraryQueryControls(search: $search, kind: $kind, sort: $sort, status: $status)
            }
            if !embeddedInLibrary && sourceHost == nil {
                Section {
                    NavigationLink { LibraryFilesView() } label: { Label(ToolText.text("files_tools"), systemImage: "folder.badge.gearshape") }
                        .accessibilityIdentifier("downloads.files")
                }
            }
            if !preparingEpisodes.isEmpty {
                Section {
                    ForEach(preparingEpisodes) { job in
                        HStack(spacing: 12) {
                            ProgressView().frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(job.episode.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                Text(LanguageManager.shared.localizedString("loading"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if records.isEmpty && preparingEpisodes.isEmpty {
                IllustratedToolEmptyState(
                    scene: .downloads,
                    title: LanguageManager.shared.localizedString("downloads_empty"),
                    message: LanguageManager.shared.localizedString("downloads_empty_desc")
                )
            } else {
                if visibleDownloads.isEmpty {
                    CompatibleUnavailableView(LanguageManager.shared.localizedString("no_results"), systemImage: "magnifyingglass")
                }
                Section {
                    ForEach(visibleDownloads) { item in
                        Group {
                            if item.transport == .torrent { TorrentDownloadRow(item: item) }
                            else { downloadRow(item) }
                        }
                        .appContextMenu { downloadContextMenu(item) }
                    }
                    .onDelete(perform: deleteDownloads)
                }

                if hasFinishedDownloads {
                    Section {
                        Button(role: .destructive) {
                            showClearConfirmation = true
                        } label: {
                            Label(
                                ToolText.text("clear_download_records"),
                                systemImage: "trash"
                            )
                        }
                        .confirmationDialog(
                            ToolText.text("clear_download_records"),
                            isPresented: $showClearConfirmation,
                            titleVisibility: .visible
                        ) {
                            Button(ToolText.text("clear_download_records"), role: .destructive) {
                                downloadManager.clearFinished()
                            }
                            Button(LanguageManager.shared.localizedString("cancel"), role: .cancel) {}
                        } message: {
                            Text(ToolText.text("download_records_keep_files"))
                        }
                    }
                }
            }
        }
        .libraryListLayout(embedded: embeddedInLibrary)
        .onDisappear {
            guard let page = pendingSourcePage else { return }
            pendingSourcePage = nil
            Task { @MainActor [searchVM] in
                NotificationCenter.default.post(name: .openSouloWebURL, object: page, userInfo: ["owner": searchVM])
            }
        }
        .mediaPlayerNavigation(enabled: !embeddedInLibrary)
        .toolbar {
            if libraryPageIsActive, sourceHost == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button { newTask = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel(ToolText.text("new_download"))
                        .accessibilityIdentifier("downloads.new")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showDownloadsFolder = true
                    } label: {
                        Image(systemName: "folder.fill")
                            .font(.system(size: AppControlMetrics.iconSize, weight: .semibold))
                    }
                    .accessibilityLabel(
                        ToolText.text("system_files")
                    )
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showsDownloadSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel(AppLocalization.string("download_settings_title"))
                        .accessibilityIdentifier("downloads.settings")
                }
            }
        }
        .sheet(isPresented: $newTask) { NewDownloadTaskView() }
        .sheet(isPresented: $showsDownloadSettings) { DownloadSettingsView() }
        .sheet(item: $shareItem) { item in
            LibraryShareSheet(items: [item.localURL])
        }
        .sheet(item: $extensionPackage) { item in
            LocalWebExtensionInstallView(url: item.localURL) { record in
                extensionInstallNotice = AppAccessibility.formatted("extension_installed_success_desc", record.name)
            }
        }
        .sheet(item: $scriptPackage) { candidate in
            BrowserPackageInstallView(candidate: candidate) { message in
                scriptPackage = nil
                extensionInstallNotice = message
            }
        }
        .statusNotice($extensionInstallNotice, identifier: "downloads.extension-installed")
        .fullScreenCover(item: $videoPreviewItem) { item in
            LibraryVideoPreview { DownloadContentPreview(item: item) }
        }
        .fullScreenCover(item: $playingVideoDownload) { _ in
            LibraryVideoPreview { FullscreenMediaPlaybackContent() }
        }
        .modifier(DownloadMediaNavigation(preview: $previewItem, playing: $playingDownload, kinds: fileKinds))
        .fileImporter(isPresented: $showDownloadsFolder, allowedContentTypes: [.data]) { result in
            Task {
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    systemFile = try await Task.detached { try ExternalDocumentImporter.copyToLibrary(url) }.value
                } catch { fileError = error.localizedDescription }
            }
        }
        .compatibleNavigationDestination(item: $systemFile) { LocalDocumentContent(url: $0) }
        .compatibleNavigationDestination(item: $exportedHLSFolder) { LibraryFilesView(directory: $0) }
        .disabled(hlsExportProgress != nil)
        .overlay {
            if let progress = hlsExportProgress { FileOperationOverlay(operation: progress) }
        }
        .statusNotice($photoSaveNotice, identifier: "downloads.photo-saved")
        .statusNotice($linkCopyNotice, identifier: "downloads.link-copied")
        .alert(ToolText.text("error"), isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) {
            Button(ToolText.text("done")) { fileError = nil }
        } message: { Text(fileError ?? "") }
        .onAppear {
            if libraryPageIsActive { downloadManager.removeMissingFiles() }
        }
        .onCompatibleChange(of: libraryPageIsActive) { _, active in
            if active { downloadManager.removeMissingFiles() }
            else { playbackPreparation?.cancel(); playbackPreparation = nil }
        }
        .onDisappear { playbackPreparation?.cancel(); playbackPreparation = nil }
        .task(id: sizeRequests) {
            let requests = sizeRequests
            let work = Task.detached(priority: .utility) {
                var sizes: [UUID: Int64] = [:]
                var kinds: [UUID: FilePresentation.Kind] = [:]
                var scripts: Set<UUID> = []
                for request in requests {
                    guard !Task.isCancelled else { break }
                    if let size = FileStorageSize.bytes(at: request.url) { sizes[request.id] = size }
                    kinds[request.id] = FilePresentation.inspect(request.url).kind
                    if BrowserExtensionInstallCandidate.userScript(fileURL: request.url, sourceURL: request.sourceURL) != nil {
                        scripts.insert(request.id)
                    }
                }
                return (sizes, kinds, scripts)
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            fileSizes = result.0; fileKinds = result.1; scriptDownloads = result.2
        }
    }

    private func openPreview(_ item: BrowserDownloadItem) {
        if #available(iOS 16.4, *), (fileKinds[item.id] ?? FilePresentation.kind(forFileExtension: item.localURL.pathExtension)) == .video {
            // Keep the list visible while the local video is preparing.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { videoPreviewItem = item }
        } else {
            previewItem = item
        }
    }

    private func downloadRow(_ item: BrowserDownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            downloadPrimaryRow(item)
            if let status = videoExports.status(for: item.localURL) {
                OfflineVideoExportStatusView(status: status) { videoExports.cancel(item.localURL) }
                    .padding(.leading, 56)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                downloadManager.delete(item)
            } label: {
                Label(
                    [.inProgress, .paused].contains(item.status)
                        ? LanguageManager.shared.localizedString("cancel")
                        : ToolText.text("remove_download_record"),
                    systemImage: "trash"
                )
            }.tint(.red)
        }
        .background(LibrarySwipeActionsRegion())
        .listRowBackground(
            item.id == highlightedItemID
                ? Color.themePrimary.opacity(0.12)
                : Color(uiColor: .secondarySystemGroupedBackground)
        )
    }

    @ViewBuilder
    private func downloadContextMenu(_ item: BrowserDownloadItem) -> some View {
        if item.canRetryDownload {
            Button {
                guard retrying.insert(item.id).inserted else { return }
                Task {
                    defer { retrying.remove(item.id) }
                    do { try await WebResourceDownloadService.shared.retry(item.id) }
                    catch is CancellationError { }
                    catch { fileError = error.localizedDescription }
                }
            } label: {
                Label(FeatureText.text("Retry Download"), systemImage: "arrow.clockwise")
            }
            .disabled(retrying.contains(item.id))
            .accessibilityIdentifier("downloads.retry.\(item.id)")
        }
        if let link = item.copyableDownloadLink {
            Button {
                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: link]],
                    options: [.localOnly: item.startedInPrivateBrowsing == true])
                linkCopyNotice = AppLocalization.string("link_copied")
            } label: {
                Label(AppLocalization.string("copy_link"), systemImage: "doc.on.doc")
            }
            .accessibilityIdentifier("downloads.copy-link.\(item.id)")
        }
        if canPreview(item) {
            if scriptDownloads.contains(item.id) {
                Button {
                    scriptPackage = BrowserExtensionInstallCandidate.userScript(fileURL: item.localURL,
                        sourceURL: URL(string: item.sourceURLString))
                } label: { Label(AppLocalization.string("install"), systemImage: "arrow.down.app") }
                .accessibilityIdentifier("downloads.install-userscript")
            }
            if FilePresentation.kind(forFileExtension: item.localURL.pathExtension) == .image {
                LibrarySaveMediaToPhotosButton(url: item.localURL, notice: $photoSaveNotice, error: $fileError)
            }
            if OfflineVideoConversionService.canExtractAudio(item.localURL) {
                Button { videoExports.enqueue(item.localURL, to: .download(item), audioOnly: true) } label: {
                    Label(AppLocalization.string("audio_extract"), systemImage: "waveform")
                }
                .disabled(videoExports.isExporting(item.localURL))
                .accessibilityIdentifier("downloads.extract-audio")
            }
            if OfflineVideoConversionService.supports(item.localURL) {
                Button { exportMP4(item) } label: { Label(ToolText.text("video_export_mp4"), systemImage: "film") }
                    .disabled(videoExports.isExporting(item.localURL))
            }
            if item.localURL.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
                Button { exportHLS(item) } label: {
                    Label(LanguageManager.shared.localizedString("save") + " HLS", systemImage: "square.and.arrow.down")
                }
            }
            if item.localURL.pathExtension.lowercased() != "movpkg" {
                Button { shareItem = item } label: { Label(AppLocalization.string("share"), systemImage: "square.and.arrow.up") }
            }
        }
        if let page = item.failedSourcePageURL {
            Button { openSourcePage(page) } label: { Label(AppLocalization.string("web_video_history_open_original"), systemImage: "safari") }
                .accessibilityIdentifier("downloads.menu.open-original")
        }
        Button(role: .destructive) { downloadManager.delete(item) } label: {
            Label([.inProgress, .paused].contains(item.status) ? LanguageManager.shared.localizedString("cancel")
                  : ToolText.text("remove_download_record"), systemImage: "trash")
        }
    }

    private func downloadPrimaryRow(_ item: BrowserDownloadItem) -> some View {
        HStack(spacing: 12) {
            if canPreview(item) {
                Button {
                    if item.localURL.pathExtension.lowercased() == "crx" { extensionPackage = item }
                    else { openPreview(item) }
                } label: {
                    downloadSummary(item)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("downloads.open.\(item.id)")
            } else if item.status == .failed, !item.errorMessage.isEmpty {
                Button {
                    fileError = item.errorMessage
                } label: {
                    downloadSummary(item)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("downloads.failure.\(item.id)")
            } else {
                downloadSummary(item)
            }

            if item.status == .finished, OfflineVideoConversionService.supports(item.localURL) {
                Menu {
                    Button { exportMP4(item) } label: {
                        Label(ToolText.text("video_export_mp4"), systemImage: "film")
                    }
                    .disabled(videoExports.isExporting(item.localURL))
                    .accessibilityIdentifier("downloads.export-mp4.\(item.id)")
                    if item.localURL.pathExtension.lowercased() == OfflineHLSReference.fileExtension {
                        Button { exportHLS(item) } label: {
                            Label(LanguageManager.shared.localizedString("save") + " HLS", systemImage: "square.and.arrow.down")
                        }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(ToolText.text("favorites_export"))
                .accessibilityIdentifier("downloads.export.\(item.id)")
            } else if item.status == .finished
                && item.localURL.pathExtension.lowercased() != "movpkg" {
                Button {
                    shareItem = item
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(LanguageManager.shared.localizedString("share"))
                .accessibilityIdentifier("downloads.share.\(item.id)")
            } else if item.status == .inProgress, !downloadManager.finalizingHLSDownloadIDs.contains(item.id) {
                Button {
                    switch item.transport {
                    case .ed2k:
                        ED2KDownloadService.shared.pause(item.id)
                    case .torrent:
                        TorrentDownloadService.shared.pause(item.id)
                    case .background:
                        BackgroundDownloadService.shared.pause(id: item.id)
                    case .separated:
                        SeparatedMediaDownloadService.shared.pause(id: item.id)
                    case .webKit:
                        NotificationCenter.default.post(name: .pauseBrowserDownload, object: nil, userInfo: ["id": item.id])
                    case .streaming, .hls:
                        StreamingMediaDownloadService.shared.pause(itemID: item.id)
                    }
                } label: {
                    Image(systemName: "pause.circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(LanguageManager.shared.localizedString("pause"))
            } else if item.status == .paused || (item.transport == .ed2k && item.status == .failed) {
                Button {
                    switch item.transport {
                    case .ed2k:
                        ED2KDownloadService.shared.resume(item.id)
                    case .torrent:
                        TorrentDownloadService.shared.start(item.id)
                    case .background:
                        BackgroundDownloadService.shared.resume(id: item.id)
                    case .separated:
                        SeparatedMediaDownloadService.shared.resume(id: item.id)
                    case .webKit:
                        NotificationCenter.default.post(name: .resumeBrowserDownload, object: nil, userInfo: ["id": item.id])
                    case .streaming, .hls:
                        StreamingMediaDownloadService.shared.resume(itemID: item.id)
                    }
                } label: {
                    Image(systemName: "play.circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(LanguageManager.shared.localizedString("resume"))
            }

            if let page = item.failedSourcePageURL {
                Button {
                    openSourcePage(page)
                } label: {
                    Image(systemName: "safari")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.themePrimary)
                .accessibilityLabel(AppLocalization.string("web_video_history_open_original"))
                .accessibilityIdentifier("downloads.open-original.\(item.id)")
            }
        }
    }

    private func openSourcePage(_ page: URL) {
        guard pendingSourcePage == nil else { return }
        pendingSourcePage = page
        if let onCloseForSourcePage { onCloseForSourcePage() }
        else { dismiss() }
    }

    private func exportMP4(_ item: BrowserDownloadItem) {
        videoExports.enqueue(item.localURL, to: .download(item))
    }

    private func exportHLS(_ item: BrowserDownloadItem) {
        guard hlsExportProgress == nil else { return }
        let progress = FileOperationProgress()
        progress.progress.totalUnitCount = 0
        hlsExportProgress = progress
        let referenceURL = item.localURL
        let sourceURL = URL(string: item.sourceURLString)
        let directory = DownloadManagerService.downloadsDirectory
        Task {
            defer { hlsExportProgress = nil }
            do {
                exportedHLSFolder = try await Task.detached(priority: .userInitiated) {
                    try await PortableHLSBundle.export(
                        referenceURL: referenceURL, sourceURL: sourceURL, into: directory, operation: progress
                    )
                }.value
            } catch ReadingToolError.canceled { }
            catch { fileError = error.localizedDescription }
        }
    }

    @ViewBuilder private func downloadSummary(_ item: BrowserDownloadItem) -> some View {
        let isSaving = item.status == .inProgress && downloadManager.finalizingHLSDownloadIDs.contains(item.id)
        HStack(spacing: 12) {
            if item.status == .finished {
                DownloadFileThumbnail(item: item)
                    .frame(width: 44, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                Image(systemName: icon(for: item.status))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(color(for: item.status))
                .frame(width: 44, height: 54)
                .background(
                    Color(UIColor.tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.fileName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if item.transport == .ed2k { Text("ED2K ·") }
                    if retrying.contains(item.id) {
                        ProgressView().controlSize(.mini)
                        Text(ToolText.text("loading"))
                    } else if isSaving {
                        Text(LanguageManager.shared.localizedString("save") + "…")
                    } else {
                        Text(item.transport == .ed2k && item.status == .inProgress && ed2kDownloads.snapshots[item.id]?.state == "VERIFYING"
                            ? ToolText.text("torrent_checking") : statusText(for: item.status))
                    }
                    if item.status != .inProgress && item.status != .paused {
                        Text("·")
                        Text(sizeText(item))
                            .monospacedDigit()
                            .accessibilityIdentifier("downloads.size.\(item.id)")
                    }
                    if let completedAt = item.completedAt {
                        Text("-")
                        Text(completedAt, style: .time)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if item.status == .inProgress || item.status == .paused {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else if item.expectedBytes <= 0 && item.progress <= 0 {
                        HStack(spacing: 6) {
                            if item.status == .inProgress { ProgressView().controlSize(.small) }
                            if item.receivedBytes > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: item.receivedBytes, countStyle: .file))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        ProgressView(value: item.progress).progressViewStyle(.linear)
                        Text(progressText(item))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    if downloadManager.foregroundRequiredDownloadIDs.contains(item.id) {
                        Label(LanguageManager.shared.localizedString("downloads_keep_app_open"), systemImage: "iphone")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.themePrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("downloads.foregroundRequired.\(item.id)")
                    }
                    if item.transport == .ed2k, item.status == .inProgress,
                       let state = ed2kDownloads.snapshots[item.id] {
                        Text(ByteCountFormatter.string(fromByteCount: state.speed, countStyle: .file) + "/s · "
                            + String(format: ToolText.text("torrent_peers"), state.connections))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if downloadManager.playbackSource(for: item.id) != nil {
                        Button {
                            guard let source = downloadManager.playbackSource(for: item.id) else { return }
                            playbackPreparation?.cancel()
                            playbackPreparation = Task { @MainActor in
                                let prepared = await source.preparedForPlayback()
                                guard !Task.isCancelled else { return }
                                playbackPreparation = nil
                                guard let current = downloadManager.downloads.first(where: { $0.id == item.id }) else { return }
                                if current.status == .finished {
                                    openPreview(current)
                                } else if current.status == .inProgress {
                                    MediaSession.shared.open(
                                        url: prepared.asset.url, title: current.fileName, pageURL: prepared.pageURL,
                                        asset: prepared.asset, webView: prepared.webView, persistPosition: prepared.persistsPosition,
                                        downloadSource: prepared
                                    )
                                    if #available(iOS 16.4, *), FilePresentation.kind(forFileExtension: current.localURL.pathExtension) != .audio {
                                        var transaction = Transaction()
                                        transaction.disablesAnimations = true
                                        withTransaction(transaction) { playingVideoDownload = current }
                                    } else {
                                        playingDownload = current
                                    }
                                }
                            }
                        } label: {
                            Text(LanguageManager.shared.localizedString("downloads_play_while_downloading"))
                                .font(.caption)
                                .foregroundStyle(Color.themePrimary)
                                .padding(.vertical, 5)
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("downloads.playWhileDownloading.\(item.id)")
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func canPreview(_ item: BrowserDownloadItem) -> Bool {
        item.status == .finished
            && FileManager.default.fileExists(atPath: item.localPath)
    }

    private func deleteDownloads(at offsets: IndexSet) {
        offsets
            .compactMap { index in
                guard visibleDownloads.indices.contains(index) else { return nil }
                return visibleDownloads[index]
            }
            .forEach(downloadManager.delete)
    }

    private func icon(for status: BrowserDownloadStatus) -> String {
        switch status {
        case .inProgress: HomeToolbarAction.downloads.listSymbol
        case .paused: "pause.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .canceled: "xmark.circle.fill"
        }
    }

    private func color(for status: BrowserDownloadStatus) -> Color {
        switch status {
        case .inProgress: Color.themePrimary
        case .paused: Color.themePrimary
        case .finished: .green
        case .failed: .orange
        case .canceled: .secondary
        }
    }

    private func statusText(for status: BrowserDownloadStatus) -> String {
        switch status {
        case .inProgress: LanguageManager.shared.localizedString("downloads_in_progress")
        case .paused: LanguageManager.shared.localizedString("downloads_paused")
        case .finished: LanguageManager.shared.localizedString("downloads_finished")
        case .failed: LanguageManager.shared.localizedString("downloads_failed")
        case .canceled: LanguageManager.shared.localizedString("downloads_canceled")
        }
    }

    private func progressText(_ item: BrowserDownloadItem) -> String {
        let percent = min(99, Int((item.progress * 100).rounded()))
        guard item.expectedBytes > 0 else {
            if item.receivedBytes <= 0 { return "\(percent)%" }
            return "\(percent)% · \(ByteCountFormatter.string(fromByteCount: item.receivedBytes, countStyle: .file))"
        }
        return "\(percent)% · \(ByteCountFormatter.string(fromByteCount: item.receivedBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: item.expectedBytes, countStyle: .file))"
    }

    private func sizeText(_ item: BrowserDownloadItem) -> String {
        if let size = fileSizes[item.id] { return ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
        let size = max(item.receivedBytes, item.expectedBytes)
        return size > 0 ? ByteCountFormatter.string(fromByteCount: size, countStyle: .file) : "—"
    }
}

extension Notification.Name {
    static let pauseBrowserDownload = Notification.Name("soulo.pauseBrowserDownload")
    static let resumeBrowserDownload = Notification.Name("soulo.resumeBrowserDownload")
    static let cancelBrowserDownload = Notification.Name("soulo.cancelBrowserDownload")
}

private struct DownloadSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(VideoDownloadMode.preferenceKey) private var mode = VideoDownloadMode.standard

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $mode) {
                        Text(AppLocalization.string("download_mode_standard")).tag(VideoDownloadMode.standard)
                        Text("URLSession").tag(VideoDownloadMode.backgroundURLSession)
                    } label: {
                        Text(AppLocalization.string("resource_videos"))
                    }
                    .pickerStyle(.inline)
                    .accessibilityIdentifier("downloads.videoMode")
                } footer: {
                    Text(AppLocalization.string("download_mode_urlsession_hint"))
                }
            }
            .navigationTitle(AppLocalization.string("download_settings_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.string("done")) { dismiss() }
                }
            }
        }
    }
}

private struct DownloadFileThumbnail: View {
    let item: BrowserDownloadItem
    @ObservedObject private var library = BookLibrary.shared
    @State private var file: LocalFile?

    private var fileWithCover: LocalFile? {
        guard var file else { return nil }
        file.coverURL = library.books.first {
            $0.hasCover == true && $0.url.standardizedFileURL == file.url.standardizedFileURL
        }?.coverURL
        return file
    }

    var body: some View {
        Group {
            if let file = fileWithCover {
                FileThumbnailView(file: file)
            } else {
                Image(systemName: "doc")
                    .foregroundStyle(Color.themePrimary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .secondarySystemBackground))
            }
        }
        .accessibilityHidden(true)
        .task(id: item.localPath) {
            file = nil
            let url = item.localURL
            let result = await Task.detached(priority: .utility) {
                let modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return LocalFile(url: url, directory: false, info: FilePresentation.inspect(url), modifiedAt: modifiedAt)
            }.value
            guard !Task.isCancelled else { return }
            file = result
        }
    }
}

struct LibraryShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct DownloadMediaNavigation: ViewModifier {
    @Binding var preview: BrowserDownloadItem?
    @Binding var playing: BrowserDownloadItem?
    let kinds: [UUID: FilePresentation.Kind]

    func body(content: Content) -> some View {
        content.compatiblePreviewDestination(item: $preview, isMedia: { [kinds] (item: BrowserDownloadItem) in
            let kind = kinds[item.id] ?? FilePresentation.kind(forFileExtension: item.localURL.pathExtension)
            return kind == .video || kind == .audio
        }) { item in
            DownloadContentPreview(item: item)
        }
        .compatiblePreviewDestination(item: $playing, isMedia: { _ in true }) { item in
            FullscreenMediaPlaybackContent()
                .navigationTitle(item.fileName)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct DownloadContentPreview: View {
    let item: BrowserDownloadItem
    var body: some View { LocalDocumentContent(url: item.localURL) }
}

/// Leave the library visible while the video resolves its source and fullscreen orientation.
struct LibraryVideoPreview<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                Button {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { dismiss() }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ToolText.text("close"))
                .padding(.leading, 12)
            }
            .compatiblePresentationBackground(.clear)
    }
}

struct LocalDocumentContent: View {
    let url: URL
    @State private var book: LibraryBook?
    @State private var error: String?

    @State private var fileKind: FilePresentation.Kind?
    @State private var torrentTarget: (id: UUID, file: TorrentFileEntry)?

    private var isBook: Bool { BookFormat.extensions.contains(url.pathExtension.lowercased()) }
    private var isHTML: Bool {
        ["html", "htm", "xhtml", WebPageArchiveService.fileExtension].contains(url.pathExtension.lowercased())
    }

    var body: some View {
        ZStack {
            if url.pathExtension.lowercased() == "torrent" {
                TorrentDocumentContent(url: url)
            } else if fileKind == .image {
                LocalImagePreview(url: url)
            } else if fileKind == nil {
                ProgressView()
            } else if isHTML {
                if let error {
                    CompatibleUnavailableView(ToolText.text("reading_failed"), systemImage: "doc", description: Text(error))
                } else {
                    LocalHTMLPreview(url: url) { error = $0.localizedDescription }
                }
            } else if isBook {
                if let book {
                    BookReaderView(book: book)
                } else if let error {
                    CompatibleUnavailableView(ToolText.text("reading_failed"), systemImage: "book.closed", description: Text(error))
                } else {
                    ProgressView().task {
                        do { book = try await BookLibrary.shared.add(url) }
                        catch { self.error = error.localizedDescription }
                    }
                }
            } else if ArchiveService.extensions.contains(url.pathExtension.lowercased()) {
                ArchiveBrowserView(url: url, directory: url.deletingLastPathComponent())
            } else if fileKind != .video, fileKind != .audio,
                      (FilePresentation.textExtensions.contains(url.pathExtension.lowercased())
                        || UTType(filenameExtension: url.pathExtension)?.conforms(to: .plainText) == true
                        || UTType(filenameExtension: url.pathExtension)?.conforms(to: .sourceCode) == true) {
                TextDocumentPreview(url: url)
            } else if let torrentTarget {
                TorrentFilePlaybackView(id: torrentTarget.id, file: torrentTarget.file)
            } else if fileKind == nil, isPlayableMedia {
                // Resolve the file before mounting a player. Starting AVPlayer
                // speculatively flashes the wrong engine and can overlap the previous decoder.
                ProgressView()
            } else if fileKind == .video || fileKind == .audio {
                FileMediaPlaybackView(url: url)
            } else if isPlayableMedia {
                FileMediaPlaybackView(url: url)
            } else {
                DownloadQuickLookPreview(url: url).mediaPlayerNavigation()
            }
        }
        .task(id: url) {
            torrentTarget = TorrentDownloadService.shared.playbackTarget(for: url)
            fileKind = await Task.detached { FilePresentation.inspect(url).kind }.value
        }
        .navigationTitle(isBook ? "" : url.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var isPlayableMedia: Bool {
        if ["movpkg", OfflineHLSReference.fileExtension].contains(url.pathExtension.lowercased()) { return true }
        guard let type = UTType(filenameExtension: url.pathExtension) else {
            return false
        }
        return type.conforms(to: .movie) || type.conforms(to: .audio)
    }
}

struct LocalHTMLPreview: UIViewRepresentable {
    let url: URL
    var session: TabPageSession? = nil
    var onReady: (() -> Void)? = nil
    let onFailure: (Error) -> Void
    private var isArchive: Bool { url.pathExtension.lowercased() == WebPageArchiveService.fileExtension }

    // Only the settled, suspended carousel card may hold a reader. This is
    // a one-shot handoff of a local archive, never a pool of visited pages.
    @MainActor private static var staged: Coordinator?

    @MainActor static func prepare(_ record: TabPageRecord, session: TabPageSession, viewport: CGSize) {
        guard session.id == record.id, TabPageSession.enabled,
              viewport.width.isFinite, viewport.height.isFinite, viewport.width > 1, viewport.height > 1 else { return }
        let file = TabPageStore.shared.root.appendingPathComponent(record.filename)
        if let staged, staged.session === session, staged.loadedURL == file { return }
        discardPrepared()
        let owner = Coordinator()
        owner.session = session
        staged = owner
        let view = owner.makeView(archive: true, size: viewport)
        owner.preparedView = view
        BrowserStartupTrace.mark("tab_reader_preparing")
        owner.load(file, into: view)
        owner.expiry = Task { @MainActor [weak owner] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            if let owner, owner === staged { discardPrepared() }
        }
    }

    @MainActor static func releaseUnselected(_ id: UUID) {
        guard let session = staged?.session, session.id == id, !session.restoring else { return }
        discardPrepared()
    }

    @MainActor static func discardPrepared(for session: TabPageSession? = nil) {
        guard let owner = staged, session == nil || session === owner.session else { return }
        staged = nil
        owner.expiry?.cancel()
        owner.loadTask?.cancel()
        owner.preparedView?.navigationDelegate = nil
        owner.preparedView?.scrollView.delegate = nil
        owner.preparedView?.stopLoading()
        owner.preparedView = nil
    }

    func makeCoordinator() -> Coordinator {
        if let session, let owner = Self.staged, owner.session === session,
           owner.loadedURL == url, session.id != nil, TabPageSession.enabled {
            Self.staged = nil
            BrowserStartupTrace.mark("tab_reader_claim", detail: "ready=\(owner.finishedOffscreen)")
            owner.expiry?.cancel()
            return owner
        }
        let owner = Coordinator()
        owner.session = session
        return owner
    }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        if let view = coordinator.preparedView {
            coordinator.preparedView = nil
            return view
        }
        return coordinator.makeView(archive: isArchive, size: .zero)
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onFailure = onFailure
        coordinator.onReady = onReady
        if coordinator.loadedURL != url {
            coordinator.load(url, into: view)
        } else if coordinator.finishedOffscreen {
            coordinator.finishedOffscreen = false
            // Wait for the new viewport before restoring the scroll position.
            DispatchQueue.main.async { [weak coordinator, weak view] in
                guard let view, let coordinator, coordinator.loadedURL == url,
                      view.navigationDelegate === coordinator else { return }
                coordinator.present(view)
            }
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        coordinator.dataNavigation = nil
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, UIScrollViewDelegate {
        weak var session: TabPageSession?
        var dataNavigation: WKNavigation?
        private var fileNavigation: WKNavigation?
        var onReady: (() -> Void)?
        var preparedView: WKWebView?
        var finishedOffscreen = false
        var expiry: Task<Void, Never>?

        func makeView(archive: Bool, size: CGSize) -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            if archive { configuration.defaultWebpagePreferences.allowsContentJavaScript = false }
            let view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
            isArchive = archive
            if session != nil {
                view.scrollView.delegate = self
                view.allowsLinkPreview = false
            }
            view.navigationDelegate = self
            return view
        }

        func load(_ url: URL, into view: WKWebView) {
            loadedURL = url
            loadTask?.cancel()
            dataNavigation = nil
            fileNavigation = nil
            finishedOffscreen = false
            guard isArchive else {
                view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
                return
            }
            loadTask = Task { @MainActor [weak self, weak view] in
                do {
                    let preview = try await WebPageArchiveService.preparePreview(for: url)
                    guard !Task.isCancelled, let view, let self, loadedURL == url else { return }
                    let controller = view.configuration.userContentController
                    controller.removeAllContentRuleLists()
                    controller.add(preview.rules)
                    if session != nil {
                        dataNavigation = view.load(preview.data, mimeType: "application/x-webarchive",
                                                   characterEncodingName: "UTF-8", baseURL: url)
                        if dataNavigation != nil { return }
                    }
                    loadArchiveFile(url, in: view)
                } catch {
                    if !Task.isCancelled { self?.fail(error) }
                }
            }
        }

        private func loadArchiveFile(_ url: URL, in view: WKWebView) {
            fileNavigation = view.loadFileURL(url, allowingReadAccessTo: url)
            if fileNavigation == nil { fail(URLError(.cannotOpenFile)) }
        }

        private func ownsNavigation(_ navigation: WKNavigation?) -> Bool {
            guard let navigation else { return false }
            return navigation === dataNavigation || navigation === fileNavigation
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if session != nil, !ownsNavigation(navigation) { return }
            dataNavigation = nil
            fileNavigation = nil
            if preparedView != nil { finishedOffscreen = true }
            else { present(webView) }
        }

        func present(_ webView: WKWebView) {
            if let session {
                webView.layoutIfNeeded()
                TabPageSession.position(webView, at: session.offset)
            }
            onReady?()
        }

        private func fail(_ error: Error) {
            if LocalHTMLPreview.staged === self { LocalHTMLPreview.discardPrepared() }
            else { onFailure?(error) }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            session?.userScrolled(to: scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if scrollView.isDragging || scrollView.isDecelerating {
                session?.userScrolled(to: scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
            }
        }

        var loadedURL: URL?
        var onFailure: ((Error) -> Void)?
        var loadTask: Task<Void, Never>?
        var isArchive = false

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if isArchive, action.targetFrame?.isMainFrame != false, action.request.url != loadedURL {
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(webView, navigation, error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(webView, navigation, error)
        }

        private func failed(_ webView: WKWebView, _ navigation: WKNavigation?, _ error: Error) {
            // Cancellation of the reader's current load is terminal too.
            // Discard stale callbacks from a prior load or a blocked link.
            if session != nil {
                guard ownsNavigation(navigation) else { return }
            } else if (error as NSError).code == NSURLErrorCancelled { return }
            // A WebKit version that rejects in-memory WebArchives gets one
            // file-based attempt with the same rules and script restrictions.
            if let navigation, navigation === dataNavigation, let url = loadedURL {
                dataNavigation = nil
                loadArchiveFile(url, in: webView)
            } else {
                fileNavigation = nil
                fail(error)
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            fail(WKError(.webContentProcessTerminated))
        }
    }
}

struct DownloadQuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        context.coordinator.prepare(controller)
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
    static func dismantleUIViewController(_ controller: QLPreviewController, coordinator: Coordinator) { coordinator.cancel() }

    @MainActor final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let original: URL
        private var prepared: PreparedFilePreview?
        private var task: Task<Void, Never>?
        init(url: URL) { original = url }
        func prepare(_ controller: QLPreviewController) {
            let url = original
            task = Task { [weak self, weak controller] in
                let result = try? await Task.detached { try PreparedFilePreview.prepare(url) }.value
                guard !Task.isCancelled, let self, let controller else { result?.removeTemporaryFile(); return }
                self.prepared = result ?? PreparedFilePreview(url: url, temporaryDirectory: nil)
                controller.reloadData()
            }
        }
        func cancel() { task?.cancel(); prepared?.removeTemporaryFile(); prepared = nil }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { prepared == nil ? 0 : 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            (prepared?.url ?? original) as NSURL
        }
    }
}

struct IncomingDocument: Identifiable {
    let id = UUID()
    let url: URL
    let importTask: Task<LocalFile, Error>

    init(url: URL) {
        self.url = url
        importTask = Task.detached(priority: .userInitiated) {
            let copy = try ExternalDocumentImporter.copyToLibrary(url)
            return LocalFile(url: copy, directory: false, info: FilePresentation.inspect(copy))
        }
    }
}

struct ExternalDocumentView: View {
    let document: IncomingDocument
    @Environment(\.dismiss) private var dismiss
    @State private var file: LocalFile?
    @State private var error: String?
    var body: some View {
        Group {
            if let file, file.info.fileExtension == "torrent" {
                NewDownloadTaskView(initialURL: file.url)
            } else {
                NavigationStack {
                    Group {
                        if let file {
                            if file.info.kind == .pdf { DownloadQuickLookPreview(url: file.url) }
                            else if file.info.kind == .image { LocalImagePreview(url: file.url) }
                            else { LocalDocumentContent(url: file.url) }
                        } else if let error {
                            CompatibleUnavailableView(ToolText.text("reading_failed"), systemImage: "doc", description: Text(error))
                        } else { ProgressView() }
                    }
                    .navigationTitle((file?.url ?? document.url).lastPathComponent)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(ToolText.text("done")) { dismiss() }
                                .accessibilityIdentifier("external.document.close")
                        }
                    }
                }
            }
        }
        .task(id: document.id) {
            do {
                let imported = try await document.importTask.value
                guard !Task.isCancelled else { return }
                file = imported
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct TextDocumentPreview: View {
    let url: URL
    @State private var encoding = "auto"
    @State private var text: String?
    @State private var error: String?
    var body: some View {
        Group {
            if let text { SelectableDocumentText(text: text) }
            else if let error { CompatibleUnavailableView(ToolText.text("reading_failed"), systemImage: "doc.text", description: Text(error)) }
            else { ProgressView() }
        }
        .task(id: url.absoluteString + encoding) {
            text = nil; error = nil
            let selectedEncoding = encoding
            do {
                let decoded = try await Task.detached(priority: .userInitiated) {
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= 16 * 1024 * 1024 else { throw ReadingToolError.limit }
                    return try TextBookDecoder.decode(Data(contentsOf: url, options: .mappedIfSafe), encoding: selectedEncoding)
                }.value
                guard !Task.isCancelled else { return }
                text = decoded
            } catch ReadingToolError.invalid {
                if !Task.isCancelled { self.error = ToolText.text("text_encoding_failed") }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker(ToolText.text("encoding"), selection: $encoding) {
                        ForEach(TextBookDecoder.encodings, id: \.self) { value in
                            Text(value == "auto" ? ToolText.text("auto") : value).tag(value)
                        }
                    }
                    ShareLink(item: url) { ToolMenuLabel(key: "share", symbol: "square.and.arrow.up") }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel(ToolText.text("encoding"))
                .accessibilityIdentifier("text.options")
            }
        }
    }
}
private struct SelectableDocumentText: UIViewRepresentable {
    let text: String
    func makeUIView(context: Context) -> UITextView {
        let view = SelectionSearchTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 20, left: 16, bottom: 24, right: 16)
        view.text = text
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) { if view.text != text { view.text = text } }
}


struct BrowserDownloadActivity: Equatable {
    enum State: Equatable {
        case preparing
        case percent(Int)
        case received(Int64)
        case saving
    }

    let title: String
    let count: Int
    let state: State
    let requiresForeground: Bool

    init(title: String, count: Int, state: State, requiresForeground: Bool = false) {
        self.title = title
        self.count = count
        self.state = state
        self.requiresForeground = requiresForeground
    }

    static func make(downloads: [BrowserDownloadItem], finalizing: Set<UUID>, foreground: Set<UUID>,
                     currentURL: URL?) -> Self? {
        let running = downloads.filter { $0.status == .inProgress && $0.startedInPrivateBrowsing == false }
        let source = foreground.isEmpty ? nil : currentURL.flatMap { WebResourceMediaService.youtubeCanonicalURL(for: $0) }
        let localForeground = source.flatMap { url in
            downloads.first {
                $0.startedInPrivateBrowsing == false && foreground.contains($0.id)
                    && $0.status == .paused && $0.sourceURLString == url.absoluteString
            }
        }
        let requiresForeground = localForeground != nil || running.contains {
            foreground.contains($0.id) && $0.sourceURLString == source?.absoluteString
        }
        guard let first = running.first else {
            return localForeground.map { Self(title: $0.fileName, count: 0, state: .preparing, requiresForeground: true) }
        }
        let state: State
        if running.allSatisfy({ finalizing.contains($0.id) }) {
            state = .saving
        } else if running.allSatisfy({ $0.receivedBytes <= 0 && $0.progress <= 0 }) {
            state = .preparing
        } else if running.count == 1, first.expectedBytes > 0 || first.progress > 0, first.progress.isFinite {
            state = .percent(Int(min(99, max(0, first.progress * 100))))
        } else if running.count > 1, running.allSatisfy({ $0.expectedBytes > 0 }) {
            let completed = running.reduce(0.0) { $0 + Double(min($1.receivedBytes, $1.expectedBytes)) }
            let total = running.reduce(0.0) { $0 + Double($1.expectedBytes) }
            state = .percent(Int(min(99, max(0, 100 * completed / total))))
        } else {
            let bytes = running.reduce(0.0) { $0 + Double(max(0, $1.receivedBytes)) }
            // With no total, publish in increments that matter on the label.
            let roundedBytes = Int64(min(bytes, Double(Int64.max / 2)))
            let step: Int64 = roundedBytes < 262_144 ? 1_024 : 262_144
            state = roundedBytes >= step ? .received(roundedBytes / step * step) : .preparing
        }
        return Self(title: running.count == 1 ? first.fileName : "", count: running.count,
                    state: state, requiresForeground: requiresForeground)
    }
}

struct BrowserDownloadBadgeCenter: PreferenceKey {
    static let defaultValue: Anchor<CGPoint>? = nil

    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) {
        value = nextValue() ?? value
    }
}

struct BrowserDownloadControl: View {
    struct BadgePlacement {
        let capsuleHeight: CGFloat
        let hitHeight: CGFloat

        func offset(badgeWidth: CGFloat, badgeHeight: CGFloat) -> CGSize {
            let topEdgeInset = capsuleHeight / 2 + 6
            return CGSize(
                width: badgeWidth / 2 - topEdgeInset,
                height: (hitHeight - capsuleHeight - badgeHeight) / 2
            )
        }
    }

    let currentURL: URL?
    let isPrivate: Bool
    let localName: String
    let localCount: Int
    let tint: Color?
    var badgePlacement: BadgePlacement? = nil
    let onOpenDownloads: () -> Void

    @State private var activity: BrowserDownloadActivity?
    private let manager = DownloadManagerService.shared

    private var visibleActivity: BrowserDownloadActivity? {
        if !isPrivate, let activity, badgePlacement == nil || activity.count > 0 {
            return activity
        }
        guard localCount > 0 else { return nil }
        return BrowserDownloadActivity(title: localCount == 1 ? localName : "", count: localCount, state: .preparing)
    }

    var body: some View {
        Group {
            if let item = visibleActivity {
                Button {
                    HapticsManager.selection()
                    onOpenDownloads()
                } label: {
                    if badgePlacement != nil {
                        badgeLabel(item)
                    } else {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 13, weight: .semibold))
                                .accessibilityHidden(true)
                            Text(detail(item))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        .padding(.horizontal, 8)
                        .frame(height: BrowserChromeLayout.compactPillHeight)
                        .browserToolbarCapsuleGlass(tint: tint)
                        .frame(minWidth: AppControlMetrics.minimumHitSize, minHeight: AppControlMetrics.minimumHitSize)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("browser.downloadStatus")
                .accessibilityLabel(badgePlacement == nil ? title(item) : downloadsTitle)
                .accessibilityValue(accessibilityDetail(item))
                .accessibilityHint(item.requiresForeground
                    ? LanguageManager.shared.localizedString("downloads_keep_app_open")
                    : downloadsTitle)
                .anchorPreference(key: BrowserDownloadBadgeCenter.self, value: .center) { badgePlacement == nil ? nil : $0 }
                .offset(badgePlacement?.offset(badgeWidth: 26, badgeHeight: 20) ?? .zero)
            }
        }
        .onReceive(manager.browserActivityUpdates) { downloads, finalizing, foreground in
            update(downloads: downloads, finalizing: finalizing, foreground: foreground)
        }
        .onCompatibleChange(of: currentURL) { _, _ in
            update(downloads: manager.downloads, finalizing: manager.finalizingHLSDownloadIDs,
                   foreground: manager.foregroundRequiredDownloadIDs)
        }
    }

    private func badgeLabel(_ item: BrowserDownloadActivity) -> some View {
        let progress: CGFloat? = switch item.state {
        case let .percent(value): CGFloat(value) / 100
        case .saving: 1
        case .preparing, .received: nil
        }
        return HStack(spacing: 2) {
            Image(systemName: "arrow.down")
                .font(.system(size: 7, weight: .bold))
            Text(item.count > 99 ? "99+" : item.count.formatted())
                .font(.system(size: 8, weight: .bold).monospacedDigit())
        }
        .foregroundStyle(Color.primary)
        .frame(width: 26, height: 16)
        .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1)
            if let progress {
                Capsule().inset(by: 0.5).trim(from: 0, to: progress)
                    .stroke(Color.themePrimary, style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
            }
        }
        .frame(height: 20)
        .contentShape(Rectangle())
    }

    private var downloadsTitle: String {
        LanguageManager.shared.localizedString("downloads")
    }

    private func update(downloads: [BrowserDownloadItem], finalizing: Set<UUID>, foreground: Set<UUID>) {
        guard !isPrivate else { return }
        let next = BrowserDownloadActivity.make(downloads: downloads, finalizing: finalizing,
            foreground: foreground, currentURL: currentURL)
        if activity != next { activity = next }
    }

    private func title(_ item: BrowserDownloadActivity) -> String {
        item.title.isEmpty ? downloadsTitle : item.title
    }

    private func accessibilityDetail(_ item: BrowserDownloadActivity) -> String {
        guard badgePlacement != nil else { return detail(item) }
        return "\(item.count.formatted()) · \(detail(item, includesCount: false))"
    }

    private func detail(_ item: BrowserDownloadActivity, includesCount: Bool = true) -> String {
        switch item.state {
        case .preparing:
            return includesCount && item.count > 1 ? item.count.formatted() : "…"
        case let .percent(value):
            let percent = (Double(value) / 100).formatted(.percent.precision(.fractionLength(0)))
            return includesCount && item.count > 1 ? "\(item.count.formatted()) · \(percent)" : percent
        case let .received(bytes):
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        case .saving:
            return LanguageManager.shared.localizedString("save") + "…"
        }
    }
}

/// A transient completion event shared by all download transports.
struct DownloadCompletionToast: View {
    let onOpenDownloads: () -> Void
    @State private var completed: BrowserDownloadItem?
    @State private var opening: BrowserDownloadItem?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        Group {
            if let completed {
                HStack(spacing: 8) {
                    Button {
                        opening = completed
                        self.completed = nil
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(LanguageManager.shared.localizedString("resource_download_complete"))
                                    .font(.subheadline.weight(.semibold))
                                Text(completed.fileName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("downloads.completion-toast")
                    Button { self.completed = nil; onOpenDownloads() } label: { Image(systemName: "list.bullet").frame(width: 44, height: 44) }
                        .accessibilityLabel(LanguageManager.shared.localizedString("downloads"))
                        .accessibilityIdentifier("downloads.completion-list")
                    ShareLink(item: completed.localURL) { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
                        .accessibilityLabel(ToolText.text("share"))
                }
                .padding(14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: completed.id) {
                    do { try await Task.sleep(for: .seconds(voiceOverEnabled ? 8 : 4)) }
                    catch { return }
                    guard self.completed?.id == completed.id else { return }
                    self.completed = nil
                }
            }
        }
        .sheet(item: $opening) { item in
            NavigationStack {
                DownloadContentPreview(item: item)
                    .toolbar { ToolbarItem(placement: .navigationBarLeading) {
                        Button(LanguageManager.shared.localizedString("done")) { opening = nil }
                    } }
            }
        }
        .animation(.easeOut(duration: 0.2), value: completed?.id)
        .onReceive(DownloadManagerService.shared.didFinishDownload) { item in
            guard scenePhase == .active else { return }
            completed = item
            AppAccessibility.announce(LanguageManager.shared.localizedString("resource_download_complete") + ", " + item.fileName)
        }
        .onCompatibleChange(of: scenePhase) { _, phase in
            if phase != .active { completed = nil }
        }
    }
}
