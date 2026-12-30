import Foundation
import CryptoKit

struct HLSAdTimeline: Equatable, Sendable {
    let duration: Double
    let ranges: [Range<Double>]

    private struct PPVODAdBreak {
        let adLines: Range<Int>
        let keyLines: Set<Int>

        init?(lines: [String]) {
            let marker = "# ppvod-ad-injected v1"
            let boundary = "#EXT-X-DISCONTINUITY"
            guard let start = lines.firstIndex(of: marker), start + 3 < lines.count,
                  !lines.dropFirst(start + 1).contains(marker), lines[start + 1] == boundary,
                  lines[start + 2] == "#EXT-X-KEY:METHOD=NONE",
                  let end = lines.indices.dropFirst(start + 3).first(where: { lines[$0] == boundary }),
                  end + 1 < lines.count else { return nil }

            let keys = lines.indices.filter { lines[$0].hasPrefix("#EXT-X-KEY:") }
            guard keys.count == 3, keys[0] < start, keys[1] == start + 2, keys[2] == end + 1,
                  lines[keys[0]] == lines[keys[2]],
                  lines[keys[0]].range(of: #"^#EXT-X-KEY:METHOD=AES-128,URI="index\.key",IV=0x[0-9A-Fa-f]{32}$"#,
                                       options: .regularExpression) != nil else { return nil }
            adLines = (start + 3)..<end
            keyLines = Set(keys)
        }
    }

    // Reproducer: https://v.fengbao14.com/video/baxian/051adb922c24/index.m3u8
    private static let adjumpHost = "v.fengbao14.com"
    // Reproducer: https://v.fengbao8.com/video/wushenzhuzai2020/%E9%AB%98%E6%B8%85/index.m3u8
    private static let ppvodHost = "v.fengbao8.com"
    private static let pbkanHost = "vip.dytt-kan.com"
    private static let pbkanMediaPlaylist = "3000k/hls/mixed.m3u8"

    private struct VerifiedAdSequence: Decodable {
        let host: String
        let directory: String
        let mediaPlaylist: String
        let fragments: [String]

        func matchesMaster(_ url: URL) -> Bool { matches(url, path: directory + "/index.m3u8") }
        func matchesMedia(_ url: URL) -> Bool { matches(url, path: directory + "/" + mediaPlaylist) }

        private func matches(_ url: URL, path: String) -> Bool {
            url.scheme?.lowercased() == "https" && url.host?.lowercased() == host && url.path == path
        }
    }

    // These ad fragments share the program directory. Match the entire ordered sequence between boundaries.
    // Keep verified exceptions in the signed bundle. Without the catalog only
    // the independent structural and content checks may recognize an ad.
    private static let verifiedAdSequences: [VerifiedAdSequence] = {
        guard let url = Bundle.main.url(forResource: "hls-ad-sequences", withExtension: "json", subdirectory: "UserScripts"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([VerifiedAdSequence].self, from: data) else { return [] }
        return entries.filter { !$0.fragments.isEmpty && !$0.host.isEmpty && $0.directory.hasPrefix("/")
            && !$0.mediaPlaylist.isEmpty && $0.fragments.allSatisfy { !$0.isEmpty && !$0.contains("/") } }
    }()

    private static func pbkanAdSequence(_ directory: String, fragments: [String]) -> VerifiedAdSequence {
        VerifiedAdSequence(host: pbkanHost, directory: directory, mediaPlaylist: pbkanMediaPlaylist, fragments: fragments)
    }

    static func canInspect(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == adjumpHost || host == ppvodHost
            || verifiedAdSequences.contains { $0.host == host && ($0.matchesMaster(url) || $0.matchesMedia(url)) }
            || pbkanDirectory(for: url, playlist: "index.m3u8") != nil
            || pbkanDirectory(for: url, playlist: pbkanMediaPlaylist) != nil
    }

    static func knownAdVariant(_ lines: [String], source: URL, response: URL) -> URL? {
        let entries = lines.filter { !$0.isEmpty }
        guard entries.count == 3, entries[0] == "#EXTM3U", entries[1].hasPrefix("#EXT-X-STREAM-INF:"),
              !["AUDIO=", "VIDEO=", "SUBTITLES=", "CLOSED-CAPTIONS="].contains(where: entries[1].contains),
              let variant = URL(string: entries[2], relativeTo: response)?.absoluteURL else { return nil }
        if verifiedAdSequences.contains(where: {
            $0.matchesMaster(source) && $0.matchesMaster(response) && $0.matchesMedia(variant)
        }) {
            return variant
        }
        guard source == response, let directory = pbkanDirectory(for: response, playlist: "index.m3u8"),
              pbkanDirectory(for: variant, playlist: pbkanMediaPlaylist) == directory else { return nil }
        return variant
    }

    private static func pbkanDirectory(for url: URL, playlist: String) -> String? {
        let suffix = "/" + playlist
        guard url.scheme == "https", url.host?.lowercased() == pbkanHost, url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil, url.path.hasSuffix(suffix) else { return nil }
        let directory = String(url.path.dropLast(suffix.count))
        return directory.range(of: #"^/[0-9]{8}/[0-9]+_[0-9a-f]{8}$"#, options: .regularExpression) != nil ? directory : nil
    }

    static func fingerprintCandidate(_ lines: [String], source: URL, response: URL) -> HLSAdFingerprintCandidate? {
        guard source == response, lines.count <= 20_000,
              let directory = pbkanDirectory(for: response, playlist: pbkanMediaPlaylist) else { return nil }
        let boundaries = lines.indices.filter { lines[$0] == "#EXT-X-DISCONTINUITY" }
        var match: [String]?
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            let section = lines[(start + 1)..<end].filter { !$0.isEmpty }
            let durations = HLSAdFingerprintCandidate.segmentDurations
            guard section.count == durations.count * 2 else { continue }
            let pairs = durations.enumerated()
            guard pairs.allSatisfy({ index, expected in
                let tag = section[index * 2]
                let filename = section[index * 2 + 1]
                guard let duration = segmentDuration(from: tag), abs(duration - expected) < 0.001 else { return false }
                return filename.range(of: #"^[0-9a-f]{32}\.ts$"#, options: .regularExpression) != nil
            }) else { continue }
            guard match == nil else { return nil }
            match = pairs.map { section[$0.offset * 2 + 1] }
        }
        guard let match, Set(match).count == match.count,
              let timeline = parseMedia(lines, source: source, response: response,
                                        sequence: pbkanAdSequence(directory, fragments: match)) else { return nil }
        let segments = match.compactMap { URL(string: $0, relativeTo: response)?.absoluteURL }
        guard segments.count == match.count else { return nil }
        return HLSAdFingerprintCandidate(timeline: timeline, segments: segments)
    }

    private static func segmentDuration(from line: String) -> Double? {
        guard line.hasPrefix("#EXTINF:"), let comma = line.firstIndex(of: ","),
              let duration = Double(line[line.index(line.startIndex, offsetBy: 8)..<comma].trimmingCharacters(in: .whitespaces)),
              duration.isFinite, duration > 0 else { return nil }
        return duration
    }

    func forwardBufferDuration(at time: Double, standard: Double) -> Double {
        guard let ad = ranges.first(where: { time < $0.upperBound && $0.lowerBound - time <= standard }) else {
            return standard
        }
        return max(standard, min(60, ad.upperBound - ad.lowerBound + 12))
    }

    static func parse(_ lines: [String], source: URL, response: URL) -> Self? {
        let sequence = verifiedAdSequences.first { $0.matchesMedia(source) && $0.matchesMedia(response) }
        return parseMedia(lines, source: source, response: response, sequence: sequence)
    }

    private static func parseMedia(_ lines: [String], source: URL, response: URL, sequence: VerifiedAdSequence?) -> Self? {
        guard canInspect(source), response.scheme?.lowercased() == "https",
              let host = source.host?.lowercased(), response.host?.lowercased() == host,
              lines.first == "#EXTM3U", lines.count <= 20_000,
              lines.last(where: { !$0.isEmpty }) == "#EXT-X-ENDLIST",
              lines.lazy.filter({ $0 == "#EXT-X-ENDLIST" }).count == 1 else { return nil }
        let ppvodBreak: PPVODAdBreak?
        if host == ppvodHost {
            guard let adBreak = PPVODAdBreak(lines: lines) else { return nil }
            ppvodBreak = adBreak
        } else {
            ppvodBreak = nil
        }
        guard host == adjumpHost || ppvodBreak != nil || sequence != nil else { return nil }
        let programDirectory = response.deletingLastPathComponent().path

        // Use the original media timeline only for complete, simple media playlists.
        let headerTags: Set<String> = ["#EXT-X-VERSION", "#EXT-X-TARGETDURATION", "#EXT-X-MEDIA-SEQUENCE",
                                       "#EXT-X-DISCONTINUITY-SEQUENCE", "#EXT-X-PLAYLIST-TYPE"]
        var position = 0.0
        var segmentDuration: Double?
        var discontinuity = false
        var adStart: Double?
        var ranges: [Range<Double>] = []
        var matchedFragmentCount = 0
        for (index, line) in lines.enumerated().dropFirst() where !line.isEmpty {
            if line == "#EXT-X-ENDLIST" {
                guard !discontinuity, segmentDuration == nil, adStart == nil else { return nil }
                if let sequence, matchedFragmentCount != sequence.fragments.count || ranges.count != 1 { return nil }
                return ranges.isEmpty ? nil : Self(duration: position, ranges: ranges)
            }
            if line == "#EXT-X-DISCONTINUITY" {
                guard !discontinuity, segmentDuration == nil else { return nil }
                discontinuity = true
            } else if line.hasPrefix("#EXTINF:") {
                guard segmentDuration == nil, let duration = Self.segmentDuration(from: line) else { return nil }
                segmentDuration = duration
            } else if ppvodBreak?.keyLines.contains(index) == true {
                guard segmentDuration == nil, position == 0 || discontinuity else { return nil }
            } else if line.hasPrefix("#EXT") {
                guard position == 0, segmentDuration == nil, let colon = line.firstIndex(of: ":"),
                      headerTags.contains(String(line[..<colon])) else { return nil }
            } else if !line.hasPrefix("#") {
                guard let duration = segmentDuration,
                      let segment = URL(string: line, relativeTo: response)?.absoluteURL,
                      ["https", "http"].contains(segment.scheme?.lowercased() ?? ""), segment.host != nil else { return nil }
                let matchesHost = segment.scheme?.lowercased() == "https" && segment.host?.lowercased() == host
                let isAdvertisement: Bool
                if let ppvodBreak {
                    guard matchesHost, segment.pathExtension == "ts" else { return nil }
                    let inProgramDirectory = segment.deletingLastPathComponent().path == programDirectory
                    isAdvertisement = ppvodBreak.adLines.contains(index)
                    if isAdvertisement {
                        guard !inProgramDirectory, line.hasPrefix("/"), !line.hasPrefix("//"),
                              segment.path.contains("/hls/") else { return nil }
                    } else {
                        guard inProgramDirectory else { return nil }
                    }
                } else if let sequence {
                    let filename = segment.lastPathComponent
                    isAdvertisement = matchesHost && segment.deletingLastPathComponent().path == programDirectory
                        && sequence.fragments.contains(filename)
                    if isAdvertisement {
                        guard sequence.fragments.indices.contains(matchedFragmentCount),
                              sequence.fragments[matchedFragmentCount] == filename else { return nil }
                        matchedFragmentCount += 1
                    }
                } else {
                    isAdvertisement = matchesHost && segment.path.hasPrefix("/video/adjump/")
                }
                if isAdvertisement {
                    if adStart == nil {
                        guard position > 0, discontinuity, ranges.count < 32 else { return nil }
                        adStart = position
                    }
                } else if let start = adStart {
                    guard discontinuity, position > start else { return nil }
                    ranges.append(start..<position)
                    adStart = nil
                }
                position += duration
                guard position.isFinite else { return nil }
                segmentDuration = nil
                discontinuity = false
            }
        }
        return nil
    }
}

struct HLSAdFingerprintCandidate: Sendable {
    // SHA-256 of bytes 16384–24575 of each verified fragment, in playback order.
    static let sampleRange = 16_384..<24_576
    static let segmentDurations = [5.566667, 2.933333, 5.7, 3.333333, 1.533333]
    private static let digests = [
        "278a6ebb80be901ec500adb8567ff115b1b6f23f0d824e89ac4322ac913522e3",
        "6784fc01b2fb0c0ca48d328b994e4c3f26cce07154bd5a6daded8f843661c64c",
        "9445eb1ae56fddc4015f0a0580a8557d1d9deeb055a80aa40a8eaee7184e5693",
        "a655c4cb622b9175c520614145d94362b4dd64fbc05e2c415a238b6659e5d77d",
        "035f41f5bb3e5147505fa06d3be861872490cef9e2f51df2845aef468fd5513b"
    ]

    fileprivate let timeline: HLSAdTimeline
    let segments: [URL]
    var duration: Double { timeline.duration }

    func verify(sample: @escaping @Sendable (URL) async throws -> Data) async -> HLSAdTimeline? {
        guard !Task.isCancelled, segments.count == Self.digests.count else { return nil }
        return try? await withThrowingTaskGroup(of: Bool.self) { group in
            for (url, digest) in zip(segments, Self.digests) {
                group.addTask {
                    let data = try await sample(url)
                    guard data.count == Self.sampleRange.count else { return false }
                    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest
                }
            }
            for try await matches in group where !matches {
                group.cancelAll()
                return nil
            }
            return Task.isCancelled ? nil : timeline
        }
    }
}

struct HLSAdSkipState {
    let timeline: HLSAdTimeline
    private var attemptedRange: Range<Double>?

    init(timeline: HLSAdTimeline) { self.timeline = timeline }

    mutating func destination(at time: Double, duration: Double, canSeek: (Double) -> Bool) -> Double? {
        guard abs(duration - timeline.duration) < 0.75 else { return nil }
        // Use a small tolerance for the player's clock at an exact segment boundary.
        guard let range = timeline.ranges.first(where: { time + 0.01 >= $0.lowerBound && time < $0.upperBound }) else {
            attemptedRange = nil
            return nil
        }
        let target = range.upperBound + 0.02
        guard attemptedRange != range, target < duration, canSeek(target) else { return nil }
        attemptedRange = range
        return target
    }
}
