import AVFoundation
import Combine
import Speech
import Translation

struct VideoCaptionLine: Equatable, Sendable {
    let start: Double
    var end: Double
    var text: String

    // A recognizer result can span several sentences. Keep words together but
    // break at a natural pause or before a line becomes too long to read.
    static func joined(_ tokens: [Self]) -> [Self] {
        var lines: [Self] = []
        for var token in tokens where token.start.isFinite && token.end.isFinite && token.end >= token.start {
            // Speech can report punctuation as a separate timed word, e.g. " ，".
            // Keep it on the preceding line even when it crosses the duration limit.
            let word = token.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let punctuation = !word.isEmpty && word.allSatisfy { "。，、；：！？,.!?;:…".contains($0) }
            if punctuation { token.text = word }
            if let last = lines.last, token.start >= last.start, token.start - last.end < 0.65 {
                let boundary = last.text.last.map {
                    "。！？!?.…".contains($0) || (",，;；:：".contains($0) && last.end - last.start >= 1.4)
                } ?? false
                if punctuation || (!boundary && token.end - last.start <= 4.5 && last.text.count + token.text.count <= 54) {
                    lines[lines.count - 1].end = max(last.end, token.end)
                    lines[lines.count - 1].text += token.text
                    continue
                }
            }
            if !punctuation { lines.append(token) }
        }
        return lines.compactMap { line in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Self(start: line.start, end: max(line.end + 0.2, line.start + 0.8), text: text)
        }
    }

    // HLS may supply several seconds of audio ahead of playback. Keep the
    // current sentence as well as later ones from the same recognition result.
    static func livePhrases(_ batch: [Self], at time: Double) -> [Self] {
        let remaining = batch.filter { $0.end > time }
        return remaining.isEmpty ? Array(batch.suffix(1)) : remaining
    }

    // Keep a late result readable even when translation finishes after its end.
    static func live(_ batch: [Self], at time: Double) -> [Self] {
        guard let last = batch.last, last.start <= time, last.end < time + 1.5 else { return batch }
        var line = last
        line.end = time + 2
        return Array(batch.dropLast()) + [line]
    }

    @available(iOS 26.0, *)
    static func split(_ text: AttributedString, range: CMTimeRange) -> [Self] {
        var tokens: [Self] = []
        var prefix = ""
        for run in text.runs {
            let part = String(text[run.range].characters)
            if let time = run.audioTimeRange {
                tokens.append(Self(start: time.start.seconds, end: time.end.seconds, text: prefix + part))
                prefix = ""
            } else if !tokens.isEmpty {
                tokens[tokens.count - 1].text += part
            } else {
                prefix += part
            }
        }
        if tokens.isEmpty {
            tokens.append(Self(start: range.start.seconds, end: range.end.seconds, text: String(text.characters)))
        }
        return joined(tokens)
    }
}

/// A translation failure belongs to a phrase, not the remaining video.
/// Back off on repeated failures without interrupting speech recognition.
@MainActor
final class VideoCaptionTranslation {
    private var failures = 0
    private var retryAt: TimeInterval = 0
    private let request: ([String]) async throws -> [Int: String]
    private var pending: [VideoCaptionLine] = []

    init(request: @escaping ([String]) async throws -> [Int: String]) {
        self.request = request
    }

    func remember(_ batch: [VideoCaptionLine], at time: Double) {
        guard let first = batch.first else { return }
        pending = Array((pending.filter { $0.end > time && $0.start < first.start } + batch).suffix(16))
    }

    func takePending(at time: Double) -> [VideoCaptionLine] {
        defer { pending.removeAll() }
        return pending.filter { $0.end > time }
    }

    func translate(_ batch: [VideoCaptionLine], now: TimeInterval = ProcessInfo.processInfo.systemUptime) async throws
        -> [VideoCaptionLine]? {
        try Task.checkCancellation()
        guard !batch.isEmpty, now >= retryAt else { return nil }
        let responses = try? await request(batch.map(\.text))
        try Task.checkCancellation()
        var translated = batch
        var received = false
        for (index, text) in responses ?? [:] where batch.indices.contains(index) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            translated[index].text = value
            received = true
        }
        guard received else {
            failures += 1
            if failures >= 3 { retryAt = now + 15 }
            return nil
        }
        failures = 0
        retryAt = 0
        return translated
    }
}

/// Timing belongs to a single preparation or recognition step. The player
/// intentionally reads ahead only a few seconds, so the duration of the movie
/// is never a denominator for progress.
@MainActor
final class VideoCaptionWait {
    enum Reading: Equatable {
        case remaining(Int)
        case elapsed(Int)
    }

    let started: TimeInterval
    private var initialFraction: Double?
    private var sampleStart: TimeInterval
    private let expectedDuration: TimeInterval?
    private var lastFraction: Double?
    private var lastChange: TimeInterval

    init(at now: TimeInterval = ProcessInfo.processInfo.systemUptime, fraction: Double? = nil,
         expectedDuration: TimeInterval? = nil) {
        started = now
        sampleStart = now
        initialFraction = fraction
        lastFraction = fraction
        lastChange = now
        self.expectedDuration = expectedDuration
    }

    func reading(at now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                 fraction: Double? = nil, systemEstimate: TimeInterval? = nil) -> Reading? {
        let elapsed = max(0, now - started)
        let fallback: Reading? = elapsed >= 1 ? .elapsed(Int(elapsed)) : nil
        if fraction != lastFraction {
            // The system can publish the total late or switch to a new unit
            // of work. Discard the old rate when the scale changes.
            if lastFraction == nil || (fraction ?? 0) < (lastFraction ?? 0) {
                initialFraction = fraction
                sampleStart = now
            }
            lastChange = now
            lastFraction = fraction
        }
        if let fraction, fraction >= 1 || now - lastChange >= 6 { return fallback }
        let remaining: Double
        if let systemEstimate, systemEstimate.isFinite, systemEstimate > 0 {
            remaining = systemEstimate
        } else if let fraction, let initialFraction, fraction > initialFraction, lastChange - sampleStart >= 2 {
            // A partially cached pack can start above 0%. Only measure the
            // work done during this request. Don't count down while stalled.
            remaining = (lastChange - sampleStart) * (1 - fraction) / (fraction - initialFraction)
        } else if let expectedDuration {
            remaining = expectedDuration - elapsed
        } else {
            return fallback
        }
        guard remaining.isFinite, remaining > 0, remaining < 86400 else { return fallback }
        return .remaining(Int(remaining.rounded(.up)))
    }
}

/// One selection per playback session. No audio, recognized text or translation
/// is written to disk. The playback clock is independent of the analysis speed.
@MainActor
final class VideoCaptions: ObservableObject {
    // An empty installed list is fine: a supported language can be downloaded.
    static func supportedSources() async -> [Locale] {
        guard #available(iOS 26, *), SpeechTranscriber.isAvailable else { return [] }
        return await SpeechTranscriber.supportedLocales
    }

    enum Phase: Equatable {
        case off, preparing, downloading(Progress), preparingTranslation, loadingModel(Progress)
        case recognizing, active, finished, failed

        var isEnabled: Bool {
            self == .recognizing || self == .active || self == .finished
        }

        var isPreparing: Bool {
            progress != nil || self == .preparing || self == .preparingTranslation
        }

        var progress: Progress? {
            switch self {
            case .downloading(let progress), .loadingModel(let progress): return progress
            default: return nil
            }
        }

        // An installation can have no byte count, or still be unpacking after
        // reaching 100%. Only downloadAndInstall returning confirms readiness.
        var fraction: Double? {
            guard let progress, !progress.isIndeterminate else { return nil }
            let fraction = progress.fractionCompleted
            return fraction.isFinite ? min(1, max(0, fraction)) : nil
        }
    }

    struct Selection: Identifiable {
        var id = UUID()
        let url: URL
        let source: Locale
        let target: Locale.Language?
    }

    @Published private(set) var selection: Selection?
    @Published private(set) var lines: [VideoCaptionLine] = []
    @Published private(set) var phase: Phase = .off {
        didSet {
            guard phase != oldValue else { return }
            let expected = phase == .recognizing ? typicalFirstResult : nil
            wait = VideoCaptionWait(fraction: phase.fraction, expectedDuration: expected)
        }
    }
    private(set) var wait = VideoCaptionWait()
    // Keep only recent processing times for the last language pair in memory.
    private(set) var lastLanguages: (source: Locale, target: Locale.Language?)?
    private var firstResults: [TimeInterval] = []
    private var typicalFirstResult: TimeInterval? {
        guard !firstResults.isEmpty else { return nil }
        return firstResults.sorted()[firstResults.count / 2]
    }
    @Published private(set) var installedSource: Locale?
    @Published private(set) var notice: String?
    @Published private(set) var preparingLiveTranslation = false
    private(set) var playhead: Double = 0
    private var runID: UUID?
    private var disconnectPlayer: (() -> Void)?

    func configure(_ selection: Selection?, at time: Double = 0) {
        runID = nil
        disconnectPlayer?()
        disconnectPlayer = nil
        if let selection, lastLanguages?.source != selection.source || lastLanguages?.target != selection.target {
            firstResults.removeAll()
            lastLanguages = (selection.source, selection.target)
        }
        playhead = time.isFinite ? max(0, time) : 0
        lines = []
        notice = nil
        preparingLiveTranslation = false
        installedSource = nil
        phase = selection == nil ? .off : .preparing
        if selection != nil { wait = VideoCaptionWait() }
        self.selection = selection
    }

    func follow(_ time: Double) {
        guard var selection, time.isFinite, time >= 0 else { return }
        let jump = time - playhead
        playhead = time
        // Preparing the models doesn't depend on the playback position.
        // A seek must not restart a download or silently retry a failure.
        guard phase.isEnabled else { return }
        // Normal clock ticks can be sparse at high playback speeds. Restart
        // only on a genuine jump, not for each frame of the timeline.
        if jump < -1 || jump > 6 {
            selection.id = UUID()
            configure(selection, at: time)
        }
    }

    func append(_ batch: [VideoCaptionLine], for id: UUID) {
        guard selection?.id == id, phase != .failed, let first = batch.first else { return }
        // Returning from the background or switching windows can re-analyze
        // the same interval. Replace those lines instead of stacking copies.
        let earlier = lines.filter { $0.start < first.start && $0.end >= playhead - 8 }
        lines = Array((earlier + batch).suffix(160))
        if phase == .recognizing, notice == nil, batch.contains(where: { $0.end > playhead }) {
            let duration = ProcessInfo.processInfo.systemUptime - wait.started
            // Long silent introductions and interrupted runs aren't benchmarks.
            if duration > 0, duration < 30, first.start <= playhead + 3 {
                firstResults = Array((firstResults + [duration]).suffix(5))
            }
        }
        if phase != .active { phase = .active }
    }

    func text(at time: Double) -> String? {
        lines.last { $0.start <= time && time < $0.end }?.text
    }

    var nextCaptionTime: Double? {
        lines.first { $0.start > playhead }?.start
    }

    func replacePending(_ original: [VideoCaptionLine], with translated: [VideoCaptionLine], for id: UUID) {
        guard selection?.id == id, phase != .failed else { return }
        var updated = lines
        for (before, after) in zip(original, translated) where before.end > playhead {
            if let index = updated.lastIndex(of: before) { updated[index].text = after.text }
        }
        if updated != lines { lines = updated }
    }

    @available(iOS 26, *)
    private func prepareTranslation(_ session: TranslationSession?, translator: VideoCaptionTranslation?,
                                    token: UUID) async -> Bool {
        guard let session, let translator, runID == token, !Task.isCancelled else { return false }
        do { try await session.prepareTranslation() }
        catch {
            guard runID == token, !Task.isCancelled else { return false }
            preparingLiveTranslation = false
            notice = ToolText.text("media_caption_translation_failed")
            return false
        }
        guard runID == token, !Task.isCancelled, let choice = selection else { return false }
        // New results await this same task. Finish the visible interim text
        // even if the recognizer never sends another revision of the phrase.
        preparingLiveTranslation = false
        let pending = translator.takePending(at: playhead)
        if !pending.isEmpty {
            let translated = try? await translator.translate(pending)
            guard runID == token, !Task.isCancelled else { return false }
            if let translated { replacePending(pending, with: translated, for: choice.id) }
            else { notice = ToolText.text("media_caption_translation_failed") }
        }
        return true
    }

    @available(iOS 26.0, *)
    func run(_ choice: Selection, asset: AVAsset, track: AVAssetTrack?, item: AVPlayerItem? = nil,
             isHLS: Bool = false, translation: TranslationSession?) async {
        guard selection?.id == choice.id, phase != .failed, !Task.isCancelled else { return }
        let token = UUID()
        disconnectPlayer?()
        disconnectPlayer = nil
        runID = token
        phase = .preparing
        notice = nil
        var readingAudio = false
        do {
            // Coalesce repeated seek events before opening an asset reader.
            try await Task.sleep(for: .milliseconds(220))
            guard runID == token else { return }
            let online = VideoCaptionInput.usesPlayer(asset: asset, item: item)
            let transcriber = SpeechTranscriber(locale: choice.source, transcriptionOptions: [],
                                                reportingOptions: online ? [.fastResults, .volatileResults] : [], attributeOptions: [.audioTimeRange])
            // SpeechAnalyzer can only report formats for installed assets. Check
            // that there is usable audio before requesting a missing language.
            if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                guard runID == token, !Task.isCancelled else { return }
                let usable = try await VideoCaptionInput.hasAudio(asset: asset, track: track, online: online, item: item)
                guard runID == token, !Task.isCancelled else { return }
                guard usable else {
                    notice = ToolText.text("media_caption_no_audio")
                    phase = .failed
                    return
                }
                phase = .downloading(installation.progress)
                try await installation.downloadAndInstall()
            }
            guard runID == token, !Task.isCancelled else { return }
            phase = .preparing
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw CocoaError(.featureUnsupported)
            }
            guard runID == token, !Task.isCancelled else { return }
            installedSource = choice.source
            let input: VideoCaptionInput
            do {
                input = try await VideoCaptionInput(asset: asset, item: item, track: track, format: format, isHLS: isHLS)
            } catch let error as CocoaError where error.code == .featureUnsupported {
                guard runID == token, !Task.isCancelled else { return }
                notice = ToolText.text("media_caption_no_audio")
                phase = .failed
                return
            }
            try Task.checkCancellation()
            guard runID == token else { return }
            // Live audio can't be replayed after the system's download prompt.
            // Keep transcribing it while translation prepares. Files read ahead
            // and can wait so the first batch is translated as well.
            preparingLiveTranslation = online && translation != nil
            let translator = translation.map { session in
                VideoCaptionTranslation { texts in
                    if texts.count == 1 {
                        return [0: try await session.translate(texts[0]).targetText]
                    }
                    let requests = texts.indices.map {
                        TranslationSession.Request(sourceText: texts[$0], clientIdentifier: String($0))
                    }
                    var result: [Int: String] = [:]
                    for response in try await session.translations(from: requests) {
                        if let tag = response.clientIdentifier, let index = Int(tag) {
                            result[index] = response.targetText
                        }
                    }
                    return result
                }
            }
            let fileReady: Bool
            if !online, translation != nil {
                phase = .preparingTranslation
                fileReady = await prepareTranslation(translation, translator: translator, token: token)
            } else {
                fileReady = false
            }
            guard runID == token, !Task.isCancelled else { return }
            phase = .preparing
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            try await analyzer.prepareToAnalyze(in: format, withProgressReadyHandler: { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.runID == token, self.phase == .preparing else { return }
                    self.phase = .loadingModel(progress)
                }
            })
            try Task.checkCancellation()
            guard runID == token else { return }
            readingAudio = true
            try await input.start(at: playhead)
            defer {
                input.stop()
                if runID == token { disconnectPlayer = nil }
            }
            guard runID == token, !Task.isCancelled else { return }
            if online { disconnectPlayer = { input.stop() } }
            phase = .recognizing
            let results = transcriber.results
            try await withTaskCancellationHandler {
                async let preparation = online
                    ? prepareTranslation(translation, translator: translator, token: token) : fileReady
                async let feed: Void = input.analyze(with: analyzer, clock: { [weak self] in
                    guard let self, self.runID == token else { throw CancellationError() }
                    return self.playhead
                })
                var lastUpdate: TimeInterval = 0
                var lastPhrases: [VideoCaptionLine] = []
                for try await result in results {
                    try Task.checkCancellation()
                    guard runID == token else { throw CancellationError() }
                    let now = ProcessInfo.processInfo.systemUptime
                    // Live inputs do not have the file reader's lookahead. Show
                    // interim phrases without translating every partial word.
                    if online, !result.isFinal, now - lastUpdate < 0.75 { continue }
                    var batch = VideoCaptionLine.split(result.text, range: result.range)
                    guard !batch.isEmpty else { continue }
                    if online {
                        batch = VideoCaptionLine.livePhrases(batch, at: playhead)
                        if batch.elementsEqual(lastPhrases, by: { $0.start == $1.start && $0.text == $1.text }),
                           !result.isFinal || notice == nil { continue }
                        lastPhrases = batch
                        lastUpdate = now
                    }
                    if let translator, !preparingLiveTranslation, await preparation {
                        guard runID == token else { throw CancellationError() }
                        let translated = try await translator.translate(batch)
                        guard runID == token else { throw CancellationError() }
                        if let translated {
                            batch = translated
                            if notice != nil { notice = nil }
                        } else if notice == nil {
                            notice = ToolText.text("media_caption_translation_failed")
                        }
                    }
                    guard runID == token, !Task.isCancelled else { throw CancellationError() }
                    if online { batch = VideoCaptionLine.live(batch, at: playhead) }
                    if preparingLiveTranslation { translator?.remember(batch, at: playhead) }
                    append(batch, for: choice.id)
                }
                try await feed
            } onCancel: {
                Task { await analyzer.cancelAndFinishNow() }
            }
            guard runID == token, !Task.isCancelled else { return }
            if phase != .active {
                notice = ToolText.text("speech_failed")
                phase = .failed
            } else {
                phase = .finished
            }
        } catch {
            guard runID == token, !Task.isCancelled else { return }
            // A missing format or an unusable player mix does not establish
            // that the device is incapable of local speech recognition.
            notice = (error as? CocoaError)?.code == .featureUnsupported
                ? ToolText.text(readingAudio ? "media_caption_no_audio" : "speech_failed") : error.localizedDescription
            phase = .failed
        }
    }
}

/// Decode a separate, read-only PCM stream. No microphone, audio-session
/// changes, or access to the live player's render thread is needed.
@available(iOS 26.0, *)
actor VideoCaptionAudio {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let format: AVAudioFormat
    private var limit: Double = 0

    init(asset: AVAsset, track selected: AVAssetTrack? = nil, format: AVAudioFormat) async throws {
        let (readable, protected) = try await asset.load(.isReadable, .hasProtectedContent)
        guard readable, !protected else { throw CocoaError(.featureUnsupported) }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first(where: { $0.trackID == selected?.trackID }) ?? tracks.first else {
            throw CocoaError(.featureUnsupported)
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: format.settings)
        guard reader.canAdd(output) else { throw CocoaError(.featureUnsupported) }
        reader.add(output)
        self.reader = reader
        self.output = output
        self.format = format
    }

    func startReading(at start: Double) throws {
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: .positiveInfinity)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }

    func next(clock: @MainActor @Sendable () throws -> Double) async throws -> AnalyzerInput? {
        try Task.checkCancellation()
        guard let sample = output.copyNextSampleBuffer() else {
            if let error = reader.error { throw error }
            return nil
        }
        let pts = sample.presentationTimeStamp
        guard pts.seconds.isFinite, sample.numSamples > 0, sample.numSamples <= Int(Int32.max),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Bound work even when playback is paused. Pull more only as the
        // playhead advances, without a per-sample dispatch to the UI.
        while pts.seconds >= limit {
            limit = try await clock() + 30
            if pts.seconds >= limit { try await Task.sleep(for: .milliseconds(400)) }
        }
        buffer.frameLength = buffer.frameCapacity
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                                  into: buffer.mutableAudioBufferList)
        guard status == noErr else { throw CocoaError(.fileReadCorruptFile) }
        return AnalyzerInput(buffer: buffer, bufferStartTime: pts)
    }

    func stop() { reader.cancelReading() }
}

@available(iOS 26, *)
@MainActor
enum VideoCaptionInput {
    case file(VideoCaptionAudio)
    case player(any VideoCaptionPlayerAudio)

    static func usesPlayer(asset: AVAsset, item: AVPlayerItem?) -> Bool {
        guard let url = (asset as? AVURLAsset)?.url, item?.asset === asset else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    static func isPlaylist(_ item: AVPlayerItem) -> Bool {
        if (item.asset as? AVURLAsset)?.url.pathExtension.lowercased() == "m3u8" { return true }
        // The URL may be an extensionless endpoint or redirect to a playlist.
        switch item.accessLog()?.events.last?.playbackType?.uppercased() {
        case "VOD", "EVENT", "LIVE": return true
        default: return false
        }
    }

    private static func audioTrack(asset: AVAsset, item: AVPlayerItem?, track: AVAssetTrack?) async throws -> AVAssetTrack? {
        // HLS renditions can have zero AVAsset audio tracks even though the
        // playing item has a selected audio stream. Wait for initial selection.
        if let item, item.asset === asset {
            for attempt in 0...30 {
                if let selected = item.tracks.first(where: { $0.isEnabled && $0.assetTrack?.mediaType == .audio }) {
                    return selected.assetTrack
                }
                if item.status == .failed || track != nil || attempt == 30 { break }
                // Track arrays can briefly be empty on a ready item after a seek.
                if item.status == .readyToPlay && attempt >= 8 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        if let track { return track }
        return try await asset.loadTracks(withMediaType: .audio).first
    }

    private static func canUsePlaybackAudio(asset: AVAsset, item: AVPlayerItem?) async throws -> Bool {
        if try await !asset.load(.hasProtectedContent) { return true }
        // AVFoundation also sets hasProtectedContent on ordinary identity AES-128 HLS.
        // Only ask the playing item for PCM via its supported output. Never open a
        // reader or tap on protected content, or use an unverified signed URL.
        guard #available(iOS 27, *), let asset = asset as? AVURLAsset, let item,
              item.asset === asset, item.status != .failed, isPlaylist(item) else { return false }
        return await HLSPlaybackBridge.usesIdentityEncryption(asset)
    }

    static func hasAudio(asset: AVAsset, track: AVAssetTrack?, online: Bool, item: AVPlayerItem? = nil) async throws -> Bool {
        guard try await canUsePlaybackAudio(asset: asset, item: online ? item : nil) else { return false }
        if !online, try await !asset.load(.isReadable) { return false }
        return try await audioTrack(asset: asset, item: item, track: track) != nil
    }

    init(asset: AVAsset, item: AVPlayerItem?, track: AVAssetTrack?, format: AVAudioFormat, isHLS: Bool = false) async throws {
        if let item, Self.usesPlayer(asset: asset, item: item) {
            guard try await Self.canUsePlaybackAudio(asset: asset, item: item),
                  let selected = try await Self.audioTrack(asset: asset, item: item, track: track) else {
                throw CocoaError(.featureUnsupported)
            }
            if isHLS || Self.isPlaylist(item) {
                guard #available(iOS 27, *) else { throw CocoaError(.featureUnsupported) }
                self = .player(VideoCaptionHLSAudio.make(item: item, format: format))
            } else {
                self = .player(VideoCaptionPlaybackAudio(item: item, track: selected, format: format))
            }
        } else {
            self = .file(try await VideoCaptionAudio(asset: asset, track: track, format: format))
        }
    }

    func start(at time: Double) async throws {
        switch self {
        case .file(let reader): try await reader.startReading(at: max(0, time - 2.5))
        case .player(let audio): try audio.start()
        }
    }

    func stop() {
        switch self {
        case .file(let reader): Task { await reader.stop() }
        case .player(let audio): audio.stop()
        }
    }

    nonisolated func next(clock: @MainActor @Sendable () throws -> Double) async throws -> AnalyzerInput? {
        switch self {
        case .file(let reader): return try await reader.next(clock: clock)
        case .player(let audio): return try await audio.next(clock: clock)
        }
    }

    nonisolated func analyze(with analyzer: SpeechAnalyzer, clock: @escaping @MainActor @Sendable () throws -> Double) async throws {
        do {
            let stream = AsyncThrowingStream<AnalyzerInput, Error>(unfolding: { try await self.next(clock: clock) })
            if let lastTime = try await analyzer.analyzeSequence(stream) {
                try await analyzer.finalizeAndFinish(through: lastTime)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}
