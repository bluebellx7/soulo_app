import Foundation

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
    // Reproducer: https://vip.lz-cdn14.com/20220615/1599_93cf5a94/index.m3u8
    // The verified ad shares the program's directory. Require its entire ordered fragment sequence.
    private static let lzHost = "vip.lz-cdn14.com"
    private static let lzDirectory = "/20220615/1599_93cf5a94"
    private static let lzMaster = lzDirectory + "/index.m3u8"
    private static let lzMedia = lzDirectory + "/1200k/hls/index.m3u8"
    private static let lzAdPaths = (233_116...233_122).map { lzDirectory + "/1200k/hls/006846d8fc90\($0).ts" }

    static func canInspect(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        if host == lzHost { return url.path == lzMaster || url.path == lzMedia }
        return host == adjumpHost || host == ppvodHost
    }

    static func knownAdVariant(_ lines: [String], source: URL, response: URL) -> URL? {
        guard isLZ(source, path: lzMaster), isLZ(response, path: lzMaster) else { return nil }
        let entries = lines.filter { !$0.isEmpty }
        guard entries.count == 3, entries[0] == "#EXTM3U", entries[1].hasPrefix("#EXT-X-STREAM-INF:"),
              !["AUDIO=", "VIDEO=", "SUBTITLES=", "CLOSED-CAPTIONS="].contains(where: entries[1].contains),
              let variant = URL(string: entries[2], relativeTo: response)?.absoluteURL,
              isLZ(variant, path: lzMedia) else { return nil }
        return variant
    }

    private static func isLZ(_ url: URL, path: String) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == lzHost && url.path == path
    }

    func forwardBufferDuration(at time: Double, standard: Double) -> Double {
        guard let ad = ranges.first(where: { time < $0.upperBound && $0.lowerBound - time <= standard }) else {
            return standard
        }
        return max(standard, min(60, ad.upperBound - ad.lowerBound + 12))
    }

    static func parse(_ lines: [String], source: URL, response: URL) -> Self? {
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
        let isLZMedia = host == lzHost
        if isLZMedia, !isLZ(source, path: lzMedia) || !isLZ(response, path: lzMedia) { return nil }
        let programDirectory = response.deletingLastPathComponent().path

        // Use the original media timeline only for complete, simple media playlists.
        let headerTags: Set<String> = ["#EXT-X-VERSION", "#EXT-X-TARGETDURATION", "#EXT-X-MEDIA-SEQUENCE",
                                       "#EXT-X-DISCONTINUITY-SEQUENCE", "#EXT-X-PLAYLIST-TYPE"]
        var position = 0.0
        var segmentDuration: Double?
        var discontinuity = false
        var adStart: Double?
        var ranges: [Range<Double>] = []
        var lzAdSegmentCount = 0
        for (index, line) in lines.enumerated().dropFirst() where !line.isEmpty {
            if line == "#EXT-X-ENDLIST" {
                guard !discontinuity, segmentDuration == nil, adStart == nil else { return nil }
                if isLZMedia, lzAdSegmentCount != lzAdPaths.count || ranges.count != 1 { return nil }
                return ranges.isEmpty ? nil : Self(duration: position, ranges: ranges)
            }
            if line == "#EXT-X-DISCONTINUITY" {
                guard !discontinuity, segmentDuration == nil else { return nil }
                discontinuity = true
            } else if line.hasPrefix("#EXTINF:") {
                guard segmentDuration == nil, let comma = line.firstIndex(of: ","),
                      let duration = Double(line[line.index(line.startIndex, offsetBy: 8)..<comma].trimmingCharacters(in: .whitespaces)),
                      duration.isFinite, duration > 0 else { return nil }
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
                } else if isLZMedia {
                    isAdvertisement = matchesHost && lzAdPaths.contains(segment.path)
                    if isAdvertisement {
                        guard lzAdSegmentCount < lzAdPaths.count, lzAdPaths[lzAdSegmentCount] == segment.path else { return nil }
                        lzAdSegmentCount += 1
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
