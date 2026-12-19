import SwiftUI

struct WebVideoPlaylistButton: View {
    let makePlaylist: () -> WebVideoPlaylist
    @State private var playlist: WebVideoPlaylist?

    var body: some View {
        Button { playlist = makePlaylist() } label: {
            Image(systemName: "square.and.arrow.up")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(ToolText.text("playlist_export"))
        .accessibilityIdentifier("media.playlist.open")
        .sheet(item: $playlist) { WebVideoPlaylistExportView(playlist: $0) }
    }
}

private struct WebVideoPlaylistExportView: View {
    private enum Destination { case clipboard, file }
    private enum CopyTarget: Equatable { case playlist, address(Int) }

    let playlist: WebVideoPlaylist
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Int> = []
    @State private var format = WebVideoPlaylist.Format.links
    @State private var completed = 0
    @State private var task: Task<Void, Never>?
    @State private var shareFile: WebVideoPlaylistFile?
    @State private var partialFile: WebVideoPlaylistFile?
    @State private var notice: String?
    @State private var copied: CopyTarget?
    @State private var resolvingIndex: Int?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if task != nil && resolvingIndex == nil {
                        ProgressView(value: Double(completed), total: Double(max(1, selected.count))) {
                            Text(verbatim: "\(completed) / \(selected.count)").monospacedDigit()
                        }
                        .accessibilityIdentifier("media.playlist.progress")
                    } else {
                        selectionActions.disabled(task != nil)
                    }
                    formatOption(.links, label: "playlist_links_only")
                    formatOption(.extended, label: "playlist_with_titles")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if playlist.items.contains(where: { $0.page != nil }) {
                            Text(ToolText.text("playlist_resolve"))
                        }
                        Text(ToolText.text("playlist_notice"))
                    }
                }
                Section {
                    ForEach(playlist.items.indices, id: \.self) { index in
                        row(index)
                    }
                }
                .disabled(task != nil)
            }
            .navigationTitle(ToolText.text("playlist_export"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ToolText.text("cancel")) { task?.cancel(); dismiss() }
                        .accessibilityIdentifier("media.playlist.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ToolText.text("favorites_export")) { export(to: .file) }
                        .buttonStyle(.borderedProminent)
                        .disabled(selected.isEmpty || task != nil)
                        .accessibilityIdentifier("media.playlist.export")
                }
            }
            .task(id: copied) {
                guard copied != nil else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { copied = nil }
            }
            .onDisappear { task?.cancel() }
            .sheet(item: $shareFile) { PlaylistShareSheet(file: $0) }
            .alert(ToolText.text("playlist_export"), isPresented: Binding(
                get: { notice != nil }, set: { if !$0 { notice = nil } }
            )) {
                if let file = partialFile {
                    Button(ToolText.text("share")) { partialFile = nil; shareFile = file }
                    Button(ToolText.text("cancel"), role: .cancel) { partialFile = nil }
                } else {
                    Button(ToolText.text("done"), role: .cancel) {}
                }
            } message: { Text(notice ?? "") }
        }
        .tint(Color.themePrimary)
    }

    private func formatOption(_ option: WebVideoPlaylist.Format, label: String) -> some View {
        Button {
            format = option
            copied = nil
        } label: {
            HStack {
                Text(ToolText.text(label))
                Spacer()
                if format == option {
                    Image(systemName: "checkmark").foregroundStyle(Color.themePrimary).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(task != nil)
        .accessibilityAddTraits(format == option ? .isSelected : [])
        .accessibilityIdentifier(option == .links ? "media.playlist.format.links" : "media.playlist.format.extended")
    }

    private var selectionActions: some View {
        let all = !selected.isEmpty && selected.count == playlist.items.count
        let didCopy = copied == .playlist
        return HStack(spacing: 12) {
            Button(ToolText.text(all ? "image_batch_deselect_all" : "image_batch_select_all")) {
                copied = nil
                selected = all ? [] : Set(playlist.items.indices)
            }
            .foregroundStyle(playlist.items.isEmpty ? Color(uiColor: .tertiaryLabel) : Color.themePrimary)
            .disabled(playlist.items.isEmpty)
            .accessibilityIdentifier("media.playlist.toggle-all")
            Text(verbatim: "\(selected.count) / \(playlist.items.count)")
                .monospacedDigit().foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button { export(to: .clipboard) } label: {
                Label(didCopy ? ToolText.text("copied") : ToolText.text("copy"),
                      systemImage: didCopy ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(selected.isEmpty ? Color(uiColor: .tertiaryLabel) : Color.themePrimary)
            }
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("media.playlist.copy")
        }
        .buttonStyle(.borderless)
    }

    private func row(_ index: Int) -> some View {
        let item = playlist.items[index]
        let checked = selected.contains(index)
        let didCopy = copied == .address(index)
        return HStack(spacing: 8) {
            Button {
                copied = nil
                if checked { selected.remove(index) } else { selected.insert(index) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(checked ? Color.themePrimary : Color.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).foregroundStyle(.primary).lineLimit(2)
                        Text(item.group).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(checked ? .isSelected : [])
            .accessibilityIdentifier("media.playlist.item.\(index)")
            Button { copyAddress(at: index) } label: {
                Group {
                    if resolvingIndex == index {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .foregroundStyle(Color.themePrimary)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(ToolText.text(didCopy ? "copied" : "copy_address"))
            .accessibilityValue(item.title)
            .accessibilityIdentifier("media.playlist.address.\(index)")
        }
        .buttonStyle(.plain)
    }

    private func copyAddress(at index: Int) {
        guard task == nil else { return }
        copied = nil
        resolvingIndex = index
        task = Task { @MainActor in
            defer { resolvingIndex = nil; task = nil }
            do {
                let track = try await playlist.track(at: index)
                try Task.checkCancellation()
                guard let track else {
                    notice = String(format: ToolText.text("playlist_skipped"), 1)
                    return
                }
                copy(track.url.absoluteString, target: .address(index))
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    private func copy(_ text: String, target: CopyTarget) {
        UIPasteboard.general.string = text
        copied = target
        HapticsManager.success()
        AppAccessibility.announce(ToolText.text("copied"))
    }

    private func export(to destination: Destination) {
        guard task == nil, !selected.isEmpty else { return }
        copied = nil
        completed = 0
        partialFile = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let tracks = try await playlist.tracks(selected: selected) { completed = $0 }
                let skipped = selected.count - tracks.count
                let warning = skipped > 0 ? String(format: ToolText.text("playlist_skipped"), skipped) : nil
                guard !tracks.isEmpty else { notice = warning; return }
                switch destination {
                case .clipboard:
                    let text = try await WebVideoPlaylist.m3uText(for: tracks, format: format)
                    try Task.checkCancellation()
                    copy(text, target: .playlist)
                    if let warning { notice = ToolText.text("copied") + "\n" + warning }
                case .file:
                    let file = try await WebVideoPlaylistFile.write(tracks, format: format)
                    try Task.checkCancellation()
                    if let warning {
                        partialFile = file
                        notice = warning
                    } else {
                        shareFile = file
                    }
                }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }
}

private struct PlaylistShareSheet: UIViewControllerRepresentable {
    let file: WebVideoPlaylistFile

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { [file] _, _, _, _ in withExtendedLifetime(file) {} }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
