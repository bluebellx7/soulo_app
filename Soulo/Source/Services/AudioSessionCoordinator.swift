import AVFoundation

/// AVAudioSession is process-wide. Submit category and activation changes in
/// order, without waiting for the audio server on the main thread.
@MainActor
final class AudioSessionCoordinator {
    enum Owner: Equatable, Sendable {
        case playback
        case recording(UUID)
        case webPiP(UUID)
    }

    enum Operation: Equatable, Sendable {
        case playback(video: Bool)
        case webPiP
        case recording
        case deactivate
    }

    static let shared = AudioSessionCoordinator { operation in
        let session = AVAudioSession.sharedInstance()
        switch operation {
        case .playback(let video):
            // Playback supports AirPlay implicitly. Explicit .allowAirPlay
            // is only valid for playAndRecord and can cause OSStatus -50.
            try session.setCategory(.playback, mode: video ? .moviePlayback : .default)
            try session.setActive(true)
        case .webPiP:
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        case .recording:
            try session.setCategory(.playAndRecord, mode: .spokenAudio,
                                    options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        case .deactivate:
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private let queue = DispatchQueue(label: "com.dkluge.Soulo.audio-session", qos: .userInitiated)
    private let perform: @Sendable (Operation) throws -> Void
    private var activeOwner: Owner?
    private var pendingOwner: Owner?
    private var revision = 0

    init(perform: @escaping @Sendable (Operation) throws -> Void) {
        self.perform = perform
    }

    func activate(_ owner: Owner, video: Bool = true) async throws {
        try Task.checkCancellation()
        // A silent page stream must never take ownership from a player or microphone.
        if case .webPiP = owner, activeOwner != nil || pendingOwner != nil {
            if ownsSession(.playback) { return }
            throw CancellationError()
        }
        revision &+= 1
        let request = revision
        let replacingSession = activeOwner != nil || pendingOwner != nil
        pendingOwner = owner
        let operation: Operation = switch owner {
        case .playback: .playback(video: video)
        case .recording: .recording
        case .webPiP: .webPiP
        }
        let result = await withCheckedContinuation { continuation in
            queue.async { [perform] in
                continuation.resume(returning: Result { try perform(operation) })
            }
        }
        guard request == revision else { throw CancellationError() }
        // A dismissal during a handoff defers deactivation to the replacement.
        // If that request fails too, nobody remains to release the session.
        if case .failure = result, replacingSession, activeOwner == nil {
            deactivate(owner)
        }
        pendingOwner = nil
        // A failed microphone request must not take ownership of playback.
        try result.get()
        activeOwner = owner
        if Task.isCancelled {
            deactivate(owner)
            throw CancellationError()
        }
    }

    func ownsSession(_ owner: Owner) -> Bool {
        (pendingOwner ?? activeOwner) == owner
    }

    func deactivate(_ owner: Owner) {
        // A late dismissal must not interrupt a newer microphone or player.
        let shouldDeactivate = ownsSession(owner)
        if activeOwner == owner { activeOwner = nil }
        guard shouldDeactivate else { return }
        pendingOwner = nil
        activeOwner = nil
        revision &+= 1
        queue.async { [perform] in try? perform(.deactivate) }
    }
}
