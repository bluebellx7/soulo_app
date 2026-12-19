import Speech
import AVFoundation
import SwiftUI
import NaturalLanguage
import UIKit

/// Enhanced speech recognition service tuned for search queries.
/// Improvements over baseline:
/// 1. `taskHint = .search` — tells the engine this is for search
/// 2. `contextualStrings` — platform names, recent queries boost proper noun accuracy
/// 3. Region-specific locale (zh-CN, ja-JP, etc.) — better phonetic model
/// 4. `.spokenAudio` audio mode — optimized for speech, not measurement
/// 5. Auto-stop on silence (1.2 s) — natural endpoint detection
/// 6. Partial-result commit prevents word dropping mid-recognition
/// 7. Disables automatic punctuation for cleaner search queries
/// 8. Graceful permission handling with explicit states
@MainActor
class SpeechRecognitionService: ObservableObject {

    // MARK: - Published State

    @Published var isRecording: Bool = false
    @Published var recognizedText: String = ""
    @Published var isAvailable: Bool = false
    @Published var errorMessage: String?
    @Published var audioLevel: Float = 0 // normalized 0...1 for visualization

    // MARK: - Private

    private let initialLanguageCode: String
    // Opening Home and the browser need the recording state only. Avoid
    // starting the speech framework until voice input actually needs it.
    private lazy var speechRecognizer = SFSpeechRecognizer(
        locale: Locale(identifier: Self.localeIdentifier(for: initialLanguageCode))
    )
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recordingSessionID: UUID?
    private var hasInputTap = false
    private let audioOwner = AudioSessionCoordinator.Owner.recording(UUID())
    private var analyzerStorage: Any?
    #if SOULO_ACCEPTANCE
    var usesAnalyzerForAcceptance: Bool { analyzerStorage != nil }
    private(set) var acceptanceAnalyzerStarted = false
    private(set) var acceptanceTransitions: [String] = []
    var acceptanceSpeechState: String {
        let recording: String
        if #available(iOS 17.0, *) { recording = String(AVAudioApplication.shared.recordPermission.rawValue) }
        else { recording = "legacy" }
        let usage = (Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String)?.count ?? 0
        return "auth=\(SFSpeechRecognizer.authorizationStatus().rawValue),mic=\(recording),capture=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue),app=\(UIApplication.shared.applicationState.rawValue),usage=\(usage),pending=\(recordingSessionID != nil),locale=\(speechRecognizer?.locale.identifier ?? "none"),events=\(acceptanceTransitions.joined(separator: ","))"
    }
    private func acceptanceMark(_ event: String) {
        acceptanceTransitions.append(event)
        if acceptanceTransitions.count > 12 { acceptanceTransitions.removeFirst() }
    }
    #endif
    private var analyzerStart: Task<Void, Never>?
    private let authorize: (@escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) -> Void
    private let preferOnDeviceRecognition: Bool
    private var legacySession = false
    private lazy var audioEngine = AVAudioEngine()

    /// Domain vocabulary that boosts recognition accuracy (platform names, recent searches).
    var contextualStrings: [String] = []

    // Silence detection
    private let silenceTimeout: TimeInterval = 1.2
    private var lastActivityTime: Date = Date()
    private var silenceTimer: Timer?
    private var lastTranscription: String = ""

    // MARK: - Init

    init(languageCode: String = "en", preferOnDeviceRecognition: Bool = true,
         authorize: @escaping (@escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) -> Void = SFSpeechRecognizer.requestAuthorization) {
        self.authorize = authorize
        self.preferOnDeviceRecognition = preferOnDeviceRecognition
        self.initialLanguageCode = languageCode
    }

    /// Map app language codes and full locale identifiers to region-specific speech locales.
    nonisolated static func localeIdentifier(for languageOrLocale: String) -> String {
        let normalized = languageOrLocale
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")

        switch normalized {
        case "zh", "zh-Hans", "zh-CN", "zh-Hans-CN":
            return "zh-CN"
        case "zh-Hant", "zh-TW", "zh-Hant-TW", "zh-HK", "zh-Hant-HK":
            return "zh-TW"
        case "en", "en-US":
            return "en-US"
        case "ja", "ja-JP":
            return "ja-JP"
        case "ko", "ko-KR":
            return "ko-KR"
        case "fr", "fr-FR":
            return "fr-FR"
        case "de", "de-DE":
            return "de-DE"
        case "es", "es-ES":
            return "es-ES"
        case "ru", "ru-RU":
            return "ru-RU"
        case "vi", "vi-VN":
            return "vi-VN"
        case "pt", "pt-BR":
            return "pt-BR"
        case "it", "it-IT":
            return "it-IT"
        case "tr", "tr-TR":
            return "tr-TR"
        case "ar", "ar-SA":
            return "ar-SA"
        case "th", "th-TH":
            return "th-TH"
        case "nl", "nl-NL":
            return "nl-NL"
        case "hi", "hi-IN":
            return "hi-IN"
        case "id", "id-ID":
            return "id-ID"
        default:
            return Locale.availableIdentifiers.contains(normalized) ? normalized : "en-US"
        }
    }

    /// Choose the best speech locale before recording.
    /// Priority: user text context -> system preferred languages -> app language -> English.
    nonisolated static func automaticLocaleIdentifier(
        appLanguage: String?,
        systemLanguages: [String] = Locale.preferredLanguages,
        contextStrings: [String] = []
    ) -> String {
        if let contextLocale = dominantContextLocaleIdentifier(from: contextStrings) {
            return contextLocale
        }

        for language in systemLanguages {
            let locale = localeIdentifier(for: language)
            if locale != "en-US" || language.hasPrefix("en") {
                return locale
            }
        }

        if let appLanguage, !appLanguage.isEmpty {
            return localeIdentifier(for: appLanguage)
        }

        return "en-US"
    }

    private nonisolated static func dominantContextLocaleIdentifier(from contextStrings: [String]) -> String? {
        let text = contextStrings
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(20)
            .joined(separator: " ")

        guard text.count >= 2 else { return nil }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)

        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        guard let best = hypotheses.max(by: { $0.value < $1.value }),
              best.value >= 0.45 else {
            return nil
        }

        return localeIdentifier(for: best.key.rawValue)
    }

    // MARK: - Authorization

    func requestAuthorization() {
        authorize { [weak self] status in
            DispatchQueue.main.async {
                switch status {
                case .authorized:
                    self?.isAvailable = self?.speechRecognizer?.isAvailable ?? false
                case .denied:
                    self?.isAvailable = false
                    self?.errorMessage = LanguageManager.shared.localizedString("speech_permission")
                case .restricted:
                    self?.isAvailable = false
                    self?.errorMessage = LanguageManager.shared.localizedString("speech_permission")
                case .notDetermined:
                    self?.isAvailable = false
                @unknown default:
                    self?.isAvailable = false
                }
            }
        }
    }

    // MARK: - Start Recording

    /// Start recording. `locale` overrides the default; `contextualStrings` boosts accuracy.
    func startRecording(locale: String? = nil, contextualStrings: [String] = []) {
        #if SOULO_ACCEPTANCE
        acceptanceMark("start-request")
        #endif
        guard recordingSessionID == nil, !isRecording else { return }
        if let locale, !locale.isEmpty {
            let newLocale = Locale(identifier: Self.localeIdentifier(for: locale))
            speechRecognizer = SFSpeechRecognizer(locale: newLocale)
        }
        isAvailable = speechRecognizer?.isAvailable ?? false
        self.contextualStrings = Array(contextualStrings.prefix(100)) // cap to avoid overload
        _startRecording()
    }

    private func _startRecording() {
        guard recordingSessionID == nil, !isRecording else { return }
        let sessionID = UUID()
        recordingSessionID = sessionID
        legacySession = false
        if #available(iOS 26.0, *), preferOnDeviceRecognition {
            let locale = speechRecognizer?.locale ?? Locale.current
            analyzerStart = Task { [weak self] in
                let installed = await OnDeviceSpeechSession.installedLocale(equivalentTo: locale)
                guard self?.recordingSessionID == sessionID, !Task.isCancelled else { return }
                guard installed != nil else { self?.requestLegacyAuthorization(sessionID); return }
                #if SOULO_ACCEPTANCE
                self?.acceptanceMark("microphone-permission-request")
                #endif
                // SpeechAnalyzer stays on device and needs microphone access,
                // not the separate SFSpeechRecognizer server authorization.
                let granted: Bool
                switch AVAudioApplication.shared.recordPermission {
                case .granted: granted = true
                case .denied: granted = false
                default: granted = await AVAudioApplication.requestRecordPermission()
                }
                #if SOULO_ACCEPTANCE
                self?.acceptanceMark("microphone-permission-\(granted)")
                #endif
                guard let self, self.recordingSessionID == sessionID, !Task.isCancelled else { return }
                guard granted else {
                    self.recordingSessionID = nil
                    self.errorMessage = LanguageManager.shared.localizedString("speech_permission")
                    return
                }
                self.beginRecordingSession()
            }
        } else { requestLegacyAuthorization(sessionID) }
    }

    private func requestLegacyAuthorization(_ sessionID: UUID) {
        guard recordingSessionID == sessionID else { return }
        legacySession = true
        authorize { [weak self] status in
            Task { @MainActor in
                #if SOULO_ACCEPTANCE
                self?.acceptanceMark("authorization-\(status.rawValue)")
                #endif
                guard let self, self.recordingSessionID == sessionID else { return }
                guard status == .authorized else {
                    self.recordingSessionID = nil
                    self.errorMessage = LanguageManager.shared.localizedString("speech_permission")
                    return
                }
                self.beginRecordingSession()
            }
        }
    }

    func beginRecordingSession() {
        #if SOULO_ACCEPTANCE
        acceptanceMark("begin-session")
        #endif
        guard let sessionID = recordingSessionID else { return }
        if #available(iOS 26.0, *), preferOnDeviceRecognition, !legacySession {
            let backend = OnDeviceSpeechSession()
            analyzerStorage = backend
            analyzerStart = Task { [weak self] in
                guard let self else { return }
                do {
                    let started = try await backend.start(locale: self.speechRecognizer?.locale ?? Locale.current,
                        onText: { [weak self] text in
                            guard let self, self.recordingSessionID == sessionID else { return }
                            if text != self.lastTranscription {
                                self.lastTranscription = text; self.recognizedText = text; self.lastActivityTime = Date()
                            }
                        }, onLevel: { [weak self] level in
                            guard self?.recordingSessionID == sessionID else { return }
                            self?.audioLevel = level
                        }, onFailure: { [weak self] in
                            guard let self, self.recordingSessionID == sessionID else { return }
                            self.errorMessage = ToolText.text("speech_failed"); self.stopRecording()
                        })
                    guard self.recordingSessionID == sessionID, !Task.isCancelled else { backend.cancel(); return }
                    if started {
                        #if SOULO_ACCEPTANCE
                        self.acceptanceAnalyzerStarted = true
                        self.acceptanceMark("analyzer-started")
                        #endif
                        self.isRecording = true; self.errorMessage = nil
                        self.lastActivityTime = Date(); self.lastTranscription = ""; self.startSilenceTimer()
                        return
                    }
                } catch {
                    guard self.recordingSessionID == sessionID, !Task.isCancelled else { backend.cancel(); return }
                    if error is CancellationError {
                        self.stopRecording()
                        return
                    }
                }
                backend.cancel(); self.analyzerStorage = nil
                self.requestLegacyAuthorization(sessionID)
            }
        } else {
            analyzerStart = Task { [weak self] in
                guard let self, self.recordingSessionID == sessionID else { return }
                await self.beginLegacyRecordingSession(sessionID)
            }
        }
    }

    private func beginLegacyRecordingSession(_ sessionID: UUID) async {
        // Cancel any existing task
        recognitionTask?.cancel()
        recognitionTask = nil

        // Configure audio session with .spokenAudio mode for best speech capture
        do {
            try await AudioSessionCoordinator.shared.activate(audioOwner)
        } catch {
            guard recordingSessionID == sessionID, !Task.isCancelled else { return }
            if !(error is CancellationError) {
                errorMessage = "Failed to configure audio session: \(error.localizedDescription)"
            }
            cleanUp()
            return
        }
        guard recordingSessionID == sessionID, !Task.isCancelled else { return }

        // Create recognition request
        recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        guard let recognitionRequest = recognitionRequest else {
            errorMessage = "Unable to create recognition request."
            cleanUp()
            return
        }

        // --- KEY ACCURACY IMPROVEMENTS ---
        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.taskHint = .search                  // tuned for search queries
        recognitionRequest.contextualStrings = contextualStrings // domain vocab booster

        if #available(iOS 16.0, *) {
            recognitionRequest.addsPunctuation = false         // search doesn't need punctuation
        }

        // Prefer server for longer/complex queries; on-device for fallback
        if let recognizer = speechRecognizer, recognizer.supportsOnDeviceRecognition {
            recognitionRequest.requiresOnDeviceRecognition = false
        }

        // Configure audio engine input
        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            errorMessage = ToolText.text("speech_failed")
            cleanUp()
            return
        }
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
            recognitionRequest.append(buffer)
            let level = Self.normalizedAudioLevel(from: buffer)
            Task { @MainActor in
                guard let self, self.recordingSessionID == sessionID else { return }
                self.audioLevel = level
            }
        }
        hasInputTap = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            errorMessage = "Audio engine failed to start: \(error.localizedDescription)"
            cleanUp()
            return
        }

        // Start recognition task
        recognitionTask = speechRecognizer?.recognitionTask(with: recognitionRequest) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.recordingSessionID == sessionID else { return }
                if let result {
                    let newText = result.bestTranscription.formattedString
                    if newText != self.lastTranscription {
                        self.lastTranscription = newText
                        self.recognizedText = newText
                        self.lastActivityTime = Date()
                    }
                }
                if let error {
                    let code = (error as NSError).code
                    if code != 301 && code != NSURLErrorCancelled {
                        self.errorMessage = ToolText.text("speech_failed")
                        self.stopRecording()
                    }
                }
                if result?.isFinal == true { self.stopRecording() }
            }
        }

        isRecording = true
        errorMessage = nil
        lastActivityTime = Date()
        lastTranscription = ""
        startSilenceTimer()
    }

    // MARK: - Silence Detection

    private func startSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard self.isRecording else { return }
                // Only trigger auto-stop once the user has said something
                if !self.lastTranscription.isEmpty,
                   Date().timeIntervalSince(self.lastActivityTime) > self.silenceTimeout {
                    self.stopRecording()
                }
            }
        }
    }

    // MARK: - Audio Level

    nonisolated private static func normalizedAudioLevel(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }

        var sum: Float = 0
        for i in 0..<frameLength {
            sum += channelData[i] * channelData[i]
        }
        let rms = sqrt(sum / Float(frameLength))
        // Convert to 0...1 scale (normalized with log curve for perceptual accuracy)
        let normalized = max(0, min(1, (20 * log10(max(rms, 0.00001)) + 50) / 50))
        return normalized
    }

    // MARK: - Stop Recording

    func stopRecording() {
        #if SOULO_ACCEPTANCE
        acceptanceMark("stop-request")
        #endif
        // Cancellation must also invalidate a permission prompt that has not
        // started the engine yet, and callbacks from an older recording.
        recordingSessionID = nil
        cleanUp()
        isRecording = false
        audioLevel = 0
    }

    // MARK: - Clean Up

    private func cleanUp() {
        analyzerStart?.cancel(); analyzerStart = nil
        if #available(iOS 26.0, *) { (analyzerStorage as? OnDeviceSpeechSession)?.cancel() }
        analyzerStorage = nil
        recordingSessionID = nil
        silenceTimer?.invalidate()
        silenceTimer = nil

        if hasInputTap || isRecording { audioEngine.stop() }
        if hasInputTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasInputTap = false
        }

        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil

        AudioSessionCoordinator.shared.deactivate(audioOwner)
    }
}
