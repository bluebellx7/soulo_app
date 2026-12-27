import AVFoundation
import Foundation

enum VideoPlaybackPreferences {
    static let takesOverWebPlayersKey = "video.takeOverWebPlayers"
    static func takesOverWebPlayers(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: takesOverWebPlayersKey)
    }
    static let skipsHLSAdsKey = "video.skipsHLSAds"
    static func skipsHLSAds(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: skipsHLSAdsKey)
    }
    static let preloadKey = "video.preload"
    static func preloadsVideo(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: preloadKey) && showsTools(in: defaults)
    }
    static let showsToolsKey = "video.showsWebTools"
    static let holdSpeedKey = "video.holdSpeed"
    static let showsEpisodeDockKey = "video.showsEpisodeDock"
    // Presentation only: download transports and existing tasks never consult this key.
    static let showsWebDownloadControlsKey = "video.showsWebDownloadControls"
    static func showsWebDownloadControls(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: showsWebDownloadControlsKey) == nil || defaults.bool(forKey: showsWebDownloadControlsKey)
    }
    static func showsEpisodeDock(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: showsEpisodeDockKey) == nil || defaults.bool(forKey: showsEpisodeDockKey)
    }
    static let holdSpeeds: [Double] = [1.25, 1.5, 1.75, 2, 2.5, 3, 4]
    static func holdSpeed(in defaults: UserDefaults = .standard) -> Double {
        let value = defaults.double(forKey: holdSpeedKey)
        return holdSpeeds.contains(value) ? value : 2
    }
    static func showsTools(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: showsToolsKey) == nil || defaults.bool(forKey: showsToolsKey)
    }
}

/// A web player or a saved position can supply a finite Double outside the
/// range of the integer clock. Double(Int.max) itself rounds up on 64-bit.
enum VideoPlaybackTime {
    static func isValid(_ value: Double) -> Bool {
        value >= 0 && value < Double(Int.max)
    }

    static func normalized(_ value: Double) -> Double {
        isValid(value) ? value : 0
    }

    static func wholeSeconds(_ value: Double) -> Int {
        Int(normalized(value))
    }
}

/// Keep a committed seek visible until the decoder reaches it. Its previous
/// clock can continue reporting while a remote segment is being buffered.
struct VideoPlaybackSeek {
    let id = UUID()
    let target: Double
    let started: ContinuousClock.Instant
    init(target: Double, started: ContinuousClock.Instant = .now) { self.target = target; self.started = started }

    // Require at least one second of continuous media at the requested speed,
    // or the remaining tail of the video. A byte count doesn't locate frames.
    static func canResume(target: Double, duration: Double, rate: Float,
                          buffered: [CMTimeRange], cache: @autoclosure () -> VideoCacheCoverage) -> Bool {
        guard VideoPlaybackTime.isValid(duration), rate.isFinite, rate > 0, target >= 0, target < duration else { return false }
        let end = min(duration, target + max(1, Double(rate)))
        if buffered.contains(where: { $0.start.seconds <= target && $0.end.seconds >= end }) { return true }
        // Avoid locking and flattening the segment index on an already-buffered tap.
        let cache = cache()
        if cache.isComplete { return true }
        var through = target
        let ranges = cache.ranges + buffered.compactMap(\.validSeconds)
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard range.lowerBound <= through else { break }
            through = max(through, range.upperBound)
            if through >= end { return true }
        }
        return false
    }

    static let spinnerDelay: Duration = .milliseconds(350)

    // Only presentation uses the last timeline sample. Resuming playback
    // always requires a fresh check of the player's actual loaded ranges.
    func isBufferedRewind(from position: Double, duration: Double, progress: VideoCacheProgress) -> Bool {
        guard target >= 0, target < position, duration.isFinite, duration > 0 else { return false }
        return progress.timeFractions.contains { $0.contains(target / duration) }
    }

    // AVPlayer may report .playing at completion and switch to waiting a
    // frame later. Check early while keeping the same 120 ms upper bound.
    // Callers recheck the seek ID and playback intent after this suspension.
    @MainActor static func settleSeekStatus(_ player: AVPlayer) async {
        guard player.timeControlStatus != .paused, player.reasonForWaitingToPlay != .toMinimizeStalls,
              let asset = player.currentItem?.asset as? AVURLAsset, VideoLoadingStatus.isOnline(asset.url) else { return }
        for delay in [16, 32, 72] {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            if player.timeControlStatus == .paused || player.reasonForWaitingToPlay == .toMinimizeStalls { return }
        }
    }

    @MainActor func resumeIfBuffered(_ player: AVPlayer, rate: Float) {
        guard player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
              player.reasonForWaitingToPlay == .toMinimizeStalls,
              Self.hasBufferedMedia(player, at: target, rate: rate) else { return }
        player.playImmediately(atRate: rate)
    }

    // A seek completed while paused has no pending completion to restart it.
    // Keep AVPlayer's normal priming for cold starts and unbuffered positions.
    @MainActor static func play(_ player: AVPlayer, rate: Float, resumingAt position: Double?) {
        player.defaultRate = rate
        if let position, position > 0, player.timeControlStatus == .paused,
           hasBufferedMedia(player, at: position, rate: rate) {
            player.playImmediately(atRate: rate)
        } else {
            player.play()
        }
    }

    @MainActor private static func hasBufferedMedia(_ player: AVPlayer, at target: Double, rate: Float) -> Bool {
        guard !player.isExternalPlaybackActive,
              let item = player.currentItem, item.status == .readyToPlay,
              let asset = item.asset as? AVURLAsset, VideoLoadingStatus.isOnline(asset.url) else { return false }
        return canResume(target: target, duration: item.duration.seconds, rate: rate,
                         buffered: item.loadedTimeRanges.map(\.timeRangeValue),
                         cache: (HLSPlaybackBridge.transfer(for: asset) ?? ProgressiveVideoPlaybackBridge.transfer(for: asset))?.coverage ?? .init())
    }

    func isPending(actual: Double, now: ContinuousClock.Instant = .now) -> Bool {
        abs(actual - target) > 1.5 && started.duration(to: now) < .seconds(20)
    }
}

/// A full-width swipe covers up to five minutes, with bounds shared by both decoders.
enum VideoSeekGesture {
    static func target(start: Double, duration: Double, translation: CGFloat, width: CGFloat) -> Double? {
        guard start.isFinite, VideoPlaybackTime.isValid(duration), duration > 0,
              translation.isFinite, width.isFinite, width > 0 else { return nil }
        return min(duration, max(0, start + Double(translation / width) * min(duration, 300)))
    }
}

/// Startup warnings are recoverable. Pauses/background time never count as a failed start.
struct VideoStartupWatch {
    private var since: TimeInterval?
    private(set) var completed = false
    mutating func update(now: TimeInterval, requested: Bool, ready: Bool) -> Bool {
        if ready { completed = true; since = nil }
        guard !completed, requested else { since = nil; return false }
        if since == nil { since = now }
        return now - (since ?? now) >= 5
    }
}

struct VideoProgressWatch {
    private var checkpoint: (position: Double, lastMovement: ContinuousClock.Instant, lastActivity: ContinuousClock.Instant)?

    mutating func stalled(at position: Double, requested: Bool, receivingData: Bool = false,
                          now: ContinuousClock.Instant = .now) -> Bool {
        guard requested, position.isFinite else { checkpoint = nil; return false }
        guard var current = checkpoint, abs(position - current.position) < 0.05 else {
            checkpoint = (position, now, now)
            return false
        }
        if receivingData { current.lastActivity = now }
        checkpoint = current
        return current.lastActivity.duration(to: now) >= .seconds(12) || current.lastMovement.duration(to: now) >= .seconds(30)
    }
}

/// A moving audio clock can hide a stopped video decoder. Only arm after
/// observing distinct frames and require continuous foreground playback.
struct VideoFrameProgressWatch {
    private var last: (position: Double, frame: Double, time: ContinuousClock.Instant)?
    private var missedPreviousSample = false
    private var hasSeenMotion = false

    // A short interaction can begin and finish between consecutive samples.
    mutating func resetContinuity() {
        last = nil
        missedPreviousSample = false
    }

    mutating func stalled(at position: Double, duration: Double, frame: Double?,
                          now: ContinuousClock.Instant = .now) -> Bool {
        guard let frame, frame.isFinite, VideoPlaybackTime.isValid(position),
              VideoPlaybackTime.isValid(duration), duration - position > 2 else {
            resetContinuity()
            return false
        }
        defer { last = (position, frame, now) }
        guard let last, (.milliseconds(750)...Duration.seconds(2.5)).contains(last.time.duration(to: now)),
              (0.25...6).contains(position - last.position) else {
            // A seek, suspension or stationary clock breaks the sequence.
            missedPreviousSample = false
            return false
        }
        if frame != last.frame {
            hasSeenMotion = true
            missedPreviousSample = false
            return false
        }
        // Existing 1 Hz samples must agree. One delayed frame never restarts playback.
        guard hasSeenMotion else { return false }
        defer { missedPreviousSample = true }
        return missedPreviousSample
    }
}

enum VideoLoadingStatus: Equatable {
    case rate(Int64)
    case complete

    var isTransferring: Bool {
        if case .rate = self { return true }
        return false
    }

    static func isOnline(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    static func coversVideo(_ ranges: [CMTimeRange], duration: CMTime) -> Bool {
        guard duration.isNumeric, duration > .zero else { return false }
        var loadedThrough = CMTime.zero
        for range in ranges.filter({ $0.start.isNumeric && $0.end.isNumeric && $0.duration > .zero })
            .sorted(by: { $0.start < $1.start }) {
            guard range.start <= loadedThrough else { break }
            loadedThrough = max(loadedThrough, range.end)
            if loadedThrough >= duration { return true }
        }
        return false
    }
}

struct VideoCacheCoverage {
    var ranges: [Range<Double>] = []
    var fileFraction: Double?
    var isComplete = false
}

private extension CMTimeRange {
    var validSeconds: Range<Double>? {
        let lower = start.seconds, upper = end.seconds
        guard lower.isFinite, upper.isFinite, lower < upper else { return nil }
        return lower..<upper
    }
}

struct VideoCacheProgress: Equatable {
    var timeFractions: [Range<Double>] = []
    var cachedTimeFractions: [Range<Double>] = []
    var fileFraction: Double?

    init(duration: Double = 0, buffered: [CMTimeRange] = [], cache: VideoCacheCoverage = .init()) {
        fileFraction = cache.fileFraction
        guard duration.isFinite, duration > 0 else { return }
        if cache.isComplete { timeFractions = [0..<1]; cachedTimeFractions = timeFractions; return }

        cachedTimeFractions = Self.fractions(cache.ranges, duration: duration)
        let loaded = buffered.compactMap(\.validSeconds)
        if loaded.isEmpty { timeFractions = cachedTimeFractions; return }
        let temporary = Self.fractions(loaded, duration: duration)
        timeFractions = cachedTimeFractions.isEmpty ? temporary : Self.fractions(cachedTimeFractions + temporary, duration: 1)
    }

    private static func fractions(_ times: [Range<Double>], duration: Double) -> [Range<Double>] {
        var result: [Range<Double>] = []
        for range in times.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let start = max(0, range.lowerBound / duration), end = min(1, range.upperBound / duration)
            guard start < end else { continue }
            if let last = result.last, start <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, end)
            } else {
                result.append(start..<end)
            }
        }
        return result
    }
}

struct VideoTransferMeter {
    private var previous: (bytes: Int64, time: ContinuousClock.Instant)?

    mutating func rate(totalBytes: Int64?, now: ContinuousClock.Instant = .now) -> VideoLoadingStatus? {
        guard let totalBytes, totalBytes >= 0 else { previous = nil; return nil }
        defer { previous = (totalBytes, now) }
        guard let previous, totalBytes > previous.bytes else { return nil }
        let elapsed = previous.time.duration(to: now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        guard seconds > 0, let rate = Int64(exactly: (Double(totalBytes - previous.bytes) / seconds).rounded()) else {
            return nil
        }
        return .rate(rate)
    }
}
