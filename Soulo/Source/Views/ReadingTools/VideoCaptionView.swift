import AVFoundation
import Speech
import SwiftUI
import Translation

@available(iOS 26, *)
@MainActor
private extension MediaSession {
    var captionItem: AVPlayerItem? {
        if let soulo { return (soulo.player as? AVPlaybackDecoder)?.captionItem }
        return player.currentItem
    }

    var captionTrack: AVAssetTrack? {
        captionItem?.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == .audio }?.assetTrack
    }

    var captionIsHLS: Bool { webMediaContext?.resource.delivery == .hls }

    func captionAsset(for url: URL) -> AVAsset {
        captionItem?.asset ?? AVURLAsset(url: soulo?.sourceURL ?? url)
    }

}

@available(iOS 26, *)
private struct VideoCaptionStatus: View {
    let phase: VideoCaptions.Phase
    let captions: VideoCaptions
    var compact = false

    var body: some View {
        Group {
            if phase.isPreparing || phase == .recognizing || (!compact && phase.isEnabled) {
                // Only this label updates each second, never the player or the
                // recognition task. The menu and overlay share one start time.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    VStack(alignment: .leading, spacing: 2) {
                        status
                        if !compact, let detail = timingDetail {
                            Text(verbatim: detail).font(.footnote).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                status
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var timingDetail: String? {
        if phase == .active || phase == .finished {
            guard let next = captions.nextCaptionTime, let seconds = Int(exactly: next.rounded(.up)) else { return nil }
            return timedLabel("media_caption_next", seconds: seconds)
        }
        let reading = captions.wait.reading(fraction: phase.fraction,
                                            systemEstimate: phase.progress?.estimatedTimeRemaining)
        switch reading {
        case .remaining(let seconds):
            return timedLabel(phase == .recognizing ? "media_caption_first_eta" : "media_caption_eta", seconds: seconds)
        case .elapsed(let seconds):
            return timedLabel("media_caption_elapsed", seconds: seconds)
        case nil: return nil
        }
    }

    private func timedLabel(_ key: String, seconds: Int) -> String {
        let time = Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
        return String(format: ToolText.text(key), time)
    }

    private var status: some View {
        HStack(spacing: 6) {
            switch phase {
            case .off:
                Text(AppLocalization.string("accessibility_disabled")).foregroundStyle(.secondary)
            case .preparing, .preparingTranslation, .downloading, .loadingModel:
                if phase.fraction == nil { ProgressView().controlSize(.small) }
                if !compact || phase.fraction == nil {
                    if case .downloading = phase {
                        Text(AppLocalization.string("downloads_in_progress"))
                    } else {
                        Text(ToolText.text(phase == .preparingTranslation && !compact ? "media_caption_prepare_translation" : "loading"))
                    }
                }
                if let fraction = phase.fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
            case .recognizing, .active, .finished:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(AppLocalization.string("status_enabled"))
                if !compact && phase != .active {
                    Text(phase == .finished ? AppLocalization.string("downloads_finished") : ToolText.text("media_caption_recognizing"))
                        .foregroundStyle(.secondary)
                }
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(AppLocalization.string("downloads_failed"))
            }
        }
    }
}

@available(iOS 26, *)
struct VideoCaptionMenuLabel: View {
    let url: URL
    @ObservedObject private var captions = MediaSession.shared.captions

    static func canOffer(for url: URL) -> Bool {
        let session = MediaSession.shared
        guard let item = session.captionItem else {
            // A non-native decoder has no AVPlayerItem to attach a network output to.
            let source = session.soulo?.sourceURL ?? url
            return source.isFileURL && source.pathExtension.lowercased() != "m3u8"
        }
        if #available(iOS 27, *) { return true }
        return !session.captionIsHLS && !VideoCaptionInput.isPlaylist(item)
    }

    var body: some View {
        let phase: VideoCaptions.Phase = captions.selection?.url == url ? captions.phase : .off
        HStack(spacing: 6) {
            FullscreenVideoMenuLabel(title: ToolText.text("media_ai_captions"), symbol: "captions.bubble")
            VideoCaptionStatus(phase: phase, captions: captions, compact: true).font(.subheadline)
        }
        .contentShape(Rectangle())
    }
}

@available(iOS 26, *)
struct VideoCaptionLanguage: Identifiable {
    let id: String
    let title: String
    let installed: Bool
    let nativeName: String
    private let languageCode: String?
    private let searchTerms: [String]

    init(id: String, title: String, installed: Bool = false) {
        self.id = id
        self.title = title
        self.installed = installed
        let locale = Locale(identifier: id)
        languageCode = locale.language.languageCode?.identifier
        let native = locale.localizedString(forIdentifier: id) ?? title
        nativeName = native == title ? id.replacingOccurrences(of: "_", with: "-") : native
        let english = Locale(identifier: "en").localizedString(forIdentifier: id)
        searchTerms = [title, native, english, id.replacingOccurrences(of: "_", with: "-"),
                       locale.language.maximalIdentifier].compactMap { $0 }
    }

    static func filtered(_ options: [Self], query: String) -> [Self] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        guard !value.isEmpty else { return options }
        // "en" should find English variants without also matching "French".
        if value.count == 2 {
            let code = value.lowercased()
            let exact = options.filter { $0.languageCode == code }
            if !exact.isEmpty { return exact }
        }
        return options.filter { $0.searchTerms.contains { $0.localizedStandardContains(value) } }
    }

    /// Promote only one regional variant of a preferred language. An entire
    /// group of English locales would otherwise fill the first screen.
    static func ordered(_ options: [Self], selected: String, preferred: [String]) -> [Self] {
        var seen = Set<String>()
        var result: [Self] = []
        func add(_ option: Self?) {
            if let option, seen.insert(option.id).inserted { result.append(option) }
        }
        add(options.first { $0.id == selected })
        for option in options where option.installed { add(option) }
        let languages = options.map { Locale.Language(identifier: $0.id).minimalIdentifier }
        for id in preferred {
            let code = Locale.Language(identifier: id).minimalIdentifier
            if let index = languages.firstIndex(of: code) { add(options[index]) }
        }
        for option in options { add(option) }
        return result
    }
}

@available(iOS 26, *)
private struct VideoCaptionLanguagePicker: View {
    let title: String
    let options: [VideoCaptionLanguage]
    let selected: String
    var allowsOff = false
    let select: (String) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric private var columnWidth: CGFloat = 244
    @Environment(\.dynamicTypeSize) private var typeSize

    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: columnWidth), spacing: 10)]
    }

    var body: some View {
        let filtered = VideoCaptionLanguage.filtered(options, query: query)
        let showOff = allowsOff && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ScrollView {
            LazyVGrid(columns: columns, spacing: 10) {
                if showOff {
                    row(id: "", title: ToolText.text("media_track_off"))
                }
                ForEach(filtered) { option in
                    row(id: option.id, title: option.title, subtitle: option.nativeName, installed: option.installed)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .overlay {
            if filtered.isEmpty && !showOff { ContentUnavailableView.search(text: query) }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: ToolText.text("search"))
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }

    private func row(id: String, title: String, subtitle: String? = nil, installed: Bool = false) -> some View {
        let chosen = id == selected
        return Button {
            select(id)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(.body.weight(.medium))
                    if let subtitle {
                        Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if installed {
                    Text(AppLocalization.string("userscripts_installed"))
                        .font(.caption.weight(.medium)).foregroundStyle(.green)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                }
                if chosen {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 46)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(chosen ? Color.accentColor.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("media.captions.option." + (id.isEmpty ? "off" : id))
    }
}

@available(iOS 26, *)
struct VideoCaptionSettings: View {
    private enum Field: Hashable { case source, translation }

    let url: URL
    let availableSources: [Locale]
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var captions = MediaSession.shared.captions
    @State private var loading = true
    @State private var sources: [Locale] = []
    @State private var installed = Set<String>()
    @State private var targets: [WebTranslationTarget] = []
    @State private var source = Locale.current
    // nil follows the app language, "" is the user's explicit Off choice.
    @State private var targetID: String?
    private let displayLocale = Locale(identifier: LanguageManager.shared.selectedLanguage)

    private var current: VideoCaptions.Selection? {
        guard let choice = captions.selection, choice.url == url else { return nil }
        return choice
    }

    private var selectedTarget: WebTranslationTarget? {
        let choices = translationTargets
        let id = targetID ?? WebTranslationLanguageCatalog.bestMatch(
            for: WebTranslationLanguageCatalog.preferredIdentifier, in: choices)
        return choices.first { $0.id == id }
    }

    private var matchesCurrent: Bool {
        current?.source == source && current?.target == selectedTarget?.appleLanguage
    }

    private var packInstalled: Bool {
        installed.contains(source.identifier) || (current != nil && captions.installedSource == source)
    }

    var body: some View {
        NavigationStack {
            Form {
                if current != nil {
                    Section {
                        HStack {
                            VideoCaptionStatus(phase: captions.phase, captions: captions)
                                .accessibilityIdentifier("media.captions.status")
                            Spacer()
                            Button(ToolText.text(captions.phase.isPreparing ? "cancel" : "media_track_off"), role: .destructive) {
                                captions.configure(nil)
                                dismiss()
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("media.captions.off")
                        }
                        if let notice = captions.notice {
                            Text(notice).foregroundStyle(.orange).accessibilityIdentifier("media.captions.notice")
                        } else if captions.preparingLiveTranslation {
                            ProgressView(ToolText.text("media_caption_prepare_translation"))
                        }
                    }
                }
                if loading {
                    ProgressView(ToolText.text("loading"))
                } else if sources.isEmpty {
                    Text(ToolText.text("media_caption_unavailable"))
                        .accessibilityIdentifier("media.captions.unavailable")
                } else {
                    Section {
                        NavigationLink(value: Field.source) {
                            LabeledContent(AppLocalization.string("web_translate_region_source"), value: name(source))
                        }
                        .accessibilityIdentifier("media.captions.language")
                        NavigationLink(value: Field.translation) {
                            LabeledContent(AppLocalization.string("web_translate_target"),
                                           value: selectedTarget?.title ?? ToolText.text("media_track_off"))
                        }
                        .accessibilityIdentifier("media.captions.translation")
                        if packInstalled {
                            LabeledContent(ToolText.text("media_caption_pack")) {
                                Label(AppLocalization.string("userscripts_installed"), systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                            .accessibilityIdentifier("media.captions.installed")
                        }
                    } footer: {
                        Text(ToolText.text("media_caption_hint"))
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !loading, !sources.isEmpty, !matchesCurrent || captions.phase == .failed || captions.notice != nil {
                    Button {
                        captions.configure(.init(url: url, source: source, target: selectedTarget?.appleLanguage),
                                           at: MediaSession.shared.elapsed)
                        dismiss()
                    } label: {
                        Group {
                            if matchesCurrent {
                                Label(ToolText.text("retry"), systemImage: "arrow.clockwise")
                            } else if packInstalled {
                                Label(ToolText.text("media_caption_start"), systemImage: "waveform")
                            } else {
                                Label(ToolText.text("media_caption_download"), systemImage: "arrow.down.circle")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("media.captions.generate")
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .background(.bar)
                }
            }
            .navigationDestination(for: Field.self) { field in languagePicker(field) }
            .navigationTitle(ToolText.text("media_ai_captions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ToolText.text(current == nil ? "cancel" : "done")) { dismiss() }
                        .accessibilityIdentifier("media.captions.close")
                }
            }
            .task { await loadLanguages() }
        }
        .preferredColorScheme(.dark)
    }

    private var translationTargets: [WebTranslationTarget] {
        targets.filter { $0.appleLanguage?.languageCode != source.language.languageCode }
    }

    private func languagePicker(_ field: Field) -> some View {
        let original = field == .source
        let selected = original ? source.identifier : selectedTarget?.id ?? ""
        let options = original ? sources.map { locale in
            VideoCaptionLanguage(id: locale.identifier, title: name(locale),
                                 installed: installed.contains(locale.identifier) || captions.installedSource == locale)
        } : translationTargets.map { VideoCaptionLanguage(id: $0.id, title: $0.title) }
        let preferred = [displayLocale.identifier] + Array(Locale.preferredLanguages.prefix(3)) + ["en", "ja", "ko", "zh"]
        return VideoCaptionLanguagePicker(
            title: AppLocalization.string(original ? "web_translate_region_source" : "web_translate_target"),
            options: VideoCaptionLanguage.ordered(options, selected: selected, preferred: preferred),
            selected: selected, allowsOff: !original
        ) { id in
            if original {
                if let locale = sources.first(where: { $0.identifier == id }) { source = locale }
            } else {
                targetID = id
            }
        }
    }

    private func name(_ locale: Locale) -> String {
        displayLocale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    private func loadLanguages() async {
        guard loading else { return }
        defer { if !Task.isCancelled { loading = false } }
        let locales = availableSources
        guard !locales.isEmpty, !Task.isCancelled else { return }
        installed = Set(await SpeechTranscriber.installedLocales.map(\.identifier))
        targets = WebTranslationLanguageCatalog.appleTargets(from: await LanguageAvailability().supportedLanguages)
        sources = locales.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        if let current = captions.selection, current.url == url, sources.contains(current.source) {
            source = current.source
            targetID = targets.first(where: { $0.appleLanguage == current.target })?.id ?? ""
            return
        }
        let tag = try? await MediaSession.shared.captionTrack?.load(.extendedLanguageTag)
        let trackLanguage = tag.flatMap { $0 == "und" ? nil : Locale(identifier: $0) }
        if let trackLanguage, let match = await SpeechTranscriber.supportedLocale(equivalentTo: trackLanguage),
           let locale = sources.first(where: { $0.identifier == match.identifier }) {
            source = locale
        } else if let previous = captions.lastLanguages, sources.contains(previous.source) {
            source = previous.source
        } else {
            let supported = await SpeechTranscriber.supportedLocale(equivalentTo: displayLocale)
            source = sources.first { $0.identifier == supported?.identifier }
                ?? sources.first(where: { installed.contains($0.identifier) }) ?? locales[0]
        }
        if let previous = captions.lastLanguages, previous.source == source {
            targetID = previous.target == nil ? "" : targets.first { $0.appleLanguage == previous.target }?.id
        }
    }
}

/// A fullscreen UIHostingController can report SwiftUI's default .background
/// even while playing. Keep observing the actual window while the task is paused.
@available(iOS 26, *)
struct VideoCaptionWorkerHost<Worker: View>: View {
    var notifications: NotificationCenter = .default
    @ViewBuilder var worker: () -> Worker
    @State private var playbackWindow = VideoPlaybackWindow()
    @State private var inForeground = false

    var body: some View {
        VideoPlaybackWindowReader(context: playbackWindow)
            .frame(width: 1, height: 1)
            .accessibilityHidden(true)
            .overlay { if inForeground { worker() } }
            .onAppear {
                if let scene = playbackWindow.window?.windowScene {
                    inForeground = scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive
                } else {
                    inForeground = UIApplication.shared.applicationState != .background
                }
            }
            .onReceive(notifications.publisher(for: UIScene.didEnterBackgroundNotification)) { note in
                if let scene = note.object as? UIWindowScene, scene === playbackWindow.window?.windowScene {
                    inForeground = false
                }
            }
            .onReceive(notifications.publisher(for: UIScene.willEnterForegroundNotification)) { note in
                if let scene = note.object as? UIWindowScene, scene === playbackWindow.window?.windowScene {
                    inForeground = true
                }
            }
    }
}

@available(iOS 26, *)
struct VideoCaptionOverlay: View {
    let url: URL
    let elapsed: Double
    var compact = false
    var controlsVisible = false
    @ObservedObject private var captions = MediaSession.shared.captions
    @State private var transientNotice: String?
    @State private var showsEnabled = false

    var body: some View {
        if let choice = captions.selection, choice.url == url {
            ZStack {
                VideoCaptionWorkerHost { worker(choice).id(choice.id) }
                Group {
                    if let text = captions.text(at: elapsed) {
                        Text(verbatim: text).font(compact ? .callout : .title3)
                            .accessibilityIdentifier("media.captions.text")
                    } else if let transientNotice {
                        Text(verbatim: transientNotice)
                    } else if captions.phase.isPreparing || (captions.phase == .recognizing && controlsVisible)
                                || (showsEnabled && captions.phase.isEnabled) {
                        HStack(spacing: 8) {
                            Text(ToolText.text("media_ai_captions"))
                            VideoCaptionStatus(phase: captions.phase, captions: captions)
                        }
                        .accessibilityIdentifier("media.captions.overlay.status")
                    }
                }
                .font(compact ? .footnote : .callout).fontWeight(.medium)
                .foregroundStyle(.white).tint(.white).multilineTextAlignment(.center)
                .lineLimit(compact ? 2 : 3)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(.horizontal, compact ? 12 : 48)
            .onChange(of: elapsed, initial: true) { _, time in captions.follow(time) }
            .task(id: captions.phase) {
                showsEnabled = captions.phase.isEnabled
                guard showsEnabled else { return }
                try? await Task.sleep(for: .seconds(captions.phase == .recognizing ? 10 : 3))
                if !Task.isCancelled { showsEnabled = false }
            }
            .task(id: captions.notice) {
                transientNotice = captions.notice
                guard transientNotice != nil else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { transientNotice = nil }
            }
        }
    }

    @ViewBuilder private func worker(_ choice: VideoCaptions.Selection) -> some View {
        let anchor = Color.clear
        if let target = choice.target {
            anchor.translationTask(source: choice.source.language, target: target) { translation in
                await recognize(choice, translation: translation)
            }
        } else {
            anchor.task { await recognize(choice, translation: nil) }
        }
    }

    private func recognize(_ choice: VideoCaptions.Selection, translation: TranslationSession?) async {
        let session = MediaSession.shared
        let asset = session.captionAsset(for: url)
        await captions.run(choice, asset: asset, track: session.captionTrack, item: session.captionItem,
                           isHLS: session.captionIsHLS, translation: translation)
    }
}

#if DEBUG
// Check the real audio input even on simulators that lack the speech model.
// Only the format and outcome are exposed, never URLs or audio samples.
@available(iOS 26, *)
struct VideoCaptionInputDiagnostic: View {
    @State private var outcome = "pending"
    let url: URL

    var body: some View {
        Text(verbatim: outcome).font(.caption2)
            .accessibilityIdentifier("media.captions.input")
            .task(id: url) {
                let session = MediaSession.shared
                guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1,
                                                 interleaved: false) else { return }
                let asset = session.captionAsset(for: url)
                let kind = (asset as? AVURLAsset)?.url.pathExtension.lowercased() ?? ""
                do {
                    let input = try await VideoCaptionInput(asset: asset, item: session.captionItem,
                                                            track: session.captionTrack, format: format, isHLS: session.captionIsHLS)
                    try await input.start(at: session.elapsed)
                    defer { input.stop() }
                    var frames = 0
                    var nonSilent = false
                    var end = -Double.infinity
                    var monotonic = true
                    while frames < 48000, let buffer = try await input.next(clock: { session.elapsed }) {
                        let pcm = buffer.buffer
                        let start = buffer.bufferStartTime?.seconds ?? .nan
                        if !start.isFinite || start < end - 0.00001 { monotonic = false }
                        end = start + Double(pcm.frameLength) / pcm.format.sampleRate
                        frames += Int(pcm.frameLength)
                        if let samples = pcm.int16ChannelData?[0] {
                            nonSilent = nonSilent || (0..<Int(pcm.frameLength)).contains { samples[$0].magnitude > 20 }
                        }
                    }
                    outcome = "pcm=\(frames >= 48000 && monotonic) type=\(kind) frames=\(frames) sound=\(nonSilent)"
                } catch {
                    outcome = "pcm=false type=\(kind) native=\(session.captionItem != nil) error=\((error as NSError).code)"
                }
            }
    }
}
#endif
