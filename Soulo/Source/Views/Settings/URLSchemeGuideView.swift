import SwiftUI

struct URLSchemeGuideView: View {
    private struct Example: Identifiable {
        let titleKey: String
        let url: String
        var id: String { url }
        @MainActor var title: String {
            if titleKey == "playLast" { return FeatureText.text("Continue playing") }
            if titleKey.hasPrefix("platform_") { return LanguageManager.shared.localizedString(titleKey) }
            return ToolText.text(titleKey)
        }
    }
    private let examples: [Example] = [
        .init(titleKey: "scheme_home", url: "soulo://"),
        .init(titleKey: "scheme_focus", url: "soulo://search"),
        .init(titleKey: "scheme_search", url: "soulo://search?q=Soulo"),
        .init(titleKey: "platform_baidu", url: "soulo://search?platform=baidu&q=Soulo"),
        .init(titleKey: "platform_wechat", url: "soulo://search?platform=wechat&q=Soulo"),
        .init(titleKey: "scheme_open", url: "soulo://open?url=https%3A%2F%2Fexample.com%2F"),
        .init(titleKey: "scheme_download", url: "soulo://download?url=https%3A%2F%2Fexample.com%2Fbook.epub"),
        .init(titleKey: "scheme_scan", url: "soulo://qrcode"),
        .init(titleKey: "scheme_files", url: "soulo://files"),
        .init(titleKey: "scheme_bookmarks", url: "soulo://bookmarks"),
        .init(titleKey: "scheme_history", url: "soulo://history"),
        .init(titleKey: "web_video_history", url: "soulo://playback-history"),
        .init(titleKey: "playLast", url: "soulo://play-last"),
        .init(titleKey: "scheme_downloads", url: "soulo://downloads")
    ]
    @State private var copiedURL: String?
    @State private var platformID: UUID?
    private var platforms: [SearchPlatform] { PlatformDataStore.shared.allPlatforms().filter(\.isVisible) }

    var body: some View {
        List {
            Section {
                Text(ToolText.text("scheme_intro"))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section {
                ForEach(examples) { example in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(example.title).font(.subheadline.weight(.semibold))
                            Text(example.url).font(.caption.monospaced())
                                .foregroundStyle(.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            UIPasteboard.general.string = example.url
                            copiedURL = example.url
                            HapticsManager.selection()
                        } label: {
                            Image(systemName: copiedURL == example.url ? "checkmark" : "doc.on.doc")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(ToolText.text(copiedURL == example.url ? "copied" : "copy") + " · " + example.title)
                        .accessibilityIdentifier("scheme.copy." + example.titleKey)
                    }.padding(.vertical, 4)
                }
            } header: { Text(ToolText.text("scheme_examples")) }
            if let platform = platforms.first(where: { $0.id == platformID }) ?? platforms.first,
               let url = SouloCustomWidgetConfiguration.platformURL(platform.shortcutID)?.absoluteString {
                Section {
                    Picker(CustomizationText.text("platform"), selection: Binding(get: { platform.id }, set: { platformID = $0 })) {
                        ForEach(platforms) { option in
                            Text(LanguageManager.shared.localizedString(option.name)).tag(option.id)
                        }
                    }
                    Button {
                        UIPasteboard.general.string = url
                        copiedURL = url
                        HapticsManager.selection()
                    } label: {
                        HStack {
                            Text(url).font(.caption.monospaced()).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: copiedURL == url ? "checkmark" : "doc.on.doc")
                        }
                    }
                    .accessibilityLabel(ToolText.text("copy") + " · " + url)
                    .accessibilityIdentifier("scheme.copy.platform")
                } header: { Text(ToolText.text("scheme_focus")) }
            }
            Section {
                Text(ToolText.text("scheme_encoding"))
                Text("https://example.com/?a=1&b=2\n↓\nsoulo://open?url=https%3A%2F%2Fexample.com%2F%3Fa%3D1%26b%3D2")
                    .font(.caption.monospaced()).textSelection(.enabled)
                Text(ToolText.text("scheme_download_note"))
            } header: { Text(ToolText.text("scheme_usage")) }
            Section {
                Text(ToolText.text("scheme_aliases"))
                Text("soulo://https://example.com/\nsoulo://download/https://example.com/book.epub\nsoulo://Search\nsoulo://QRCode\nsoulo://Books")
                    .font(.caption.monospaced()).textSelection(.enabled)
            } header: { Text(ToolText.text("scheme_shortcuts")) }
        }
        .navigationTitle(ToolText.text("scheme_title"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("scheme.guide")
        .task(id: copiedURL) {
            guard copiedURL != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedURL = nil
        }
    }
}

struct PlatformSearchPrompt: View {
    struct Request: Identifiable {
        let id = UUID()
        let platform: SearchPlatform?
        let query: String
    }

    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var platform: SearchPlatform?
    @FocusState private var focused: Bool
    let onSubmit: (String, SearchPlatform) -> Void

    init(request: Request, onSubmit: @escaping (String, SearchPlatform) -> Void) {
        _query = State(initialValue: request.query)
        _platform = State(initialValue: request.platform)
        self.onSubmit = onSubmit
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if platform == nil {
                    Menu {
                        ForEach(PlatformDataStore.shared.allPlatforms().filter(\.isVisible)) { option in
                            Button(LanguageManager.shared.localizedString(option.name)) { platform = option }
                        }
                    } label: {
                        Label(CustomizationText.text("platform"), systemImage: "chevron.up.chevron.down")
                    }
                }
                TextField(AppLocalization.string("search"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .focused($focused)
                    .submitLabel(.search)
                    .onSubmit(submit)
                    .accessibilityIdentifier("shortcut.platform.query")
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle(platform.map { LanguageManager.shared.localizedString($0.name) }
                             ?? CustomizationText.text("platform"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.string("search"), action: submit)
                        .disabled(platform == nil || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.height(220), .medium])
        .presentationDragIndicator(.visible)
    }

    private func submit() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let platform else { return }
        dismiss()
        onSubmit(text, platform)
    }
}
