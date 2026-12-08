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

    private struct VerifiedAdSequence {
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
    private static let verifiedAdSequences: [VerifiedAdSequence] = [
        .init(host: "vip.lz-cdn14.com", directory: "/20220615/1599_93cf5a94",
              mediaPlaylist: "1200k/hls/index.m3u8",
              fragments: (233_116...233_122).map { "006846d8fc90\($0).ts" }),
        // Reproducers: https://www.pbkan.com/yun/275298-2-1.html
        // and https://www.pbkan.com/yun/275298-2-2.html. This line renames the same ad fragments per episode.
        pbkanAdSequence("/20261126/15941_5717711e", fragments: [
            "8a0ffaba01a05ffd2ae202ecc56eb515.ts",
            "2c371c1a220c036f577cf38c037df4cd.ts",
            "29d6cc7d788765b66f483647d8a44115.ts",
            "4aaa6869106761b188baad8dc395d017.ts",
            "90197cf7818e067c1d44e701783b6227.ts"
        ]),
        pbkanAdSequence("/20261126/15940_53fdb13a", fragments: [
            "23df597f52042c9c679a2e78910d06b6.ts",
            "0b10c7ccbd6ed91be26f5b49cafca818.ts",
            "a79150a55a4b22f3747facddabb4fbc9.ts",
            "9ee1a4e6740a07b77d7fb12357449aa4.ts",
            "3510c26b314398abed26ba35644e801c.ts"
        ]),
        pbkanAdSequence("/20261126/15945_b750c583", fragments: [
            "96b5e3380ee52799c70995e87378c346.ts",
            "be466bed5e8ed2a8ee1d6ac9c13053e6.ts",
            "27491519c57dca71a50922c81d63bf8b.ts",
            "f4a97f616e8ddee26f604bd89d55404d.ts",
            "c425e5b0f280c47b93a7ff79828faae5.ts"
        ]),
        pbkanAdSequence("/20261126/15947_bc02850c", fragments: [
            "eebd9909509785d815f2690c03b3bdda.ts",
            "845d064dc6c292b0f4e5210337cc58aa.ts",
            "5d57ff19c909c3d3f20c74817e220c5a.ts",
            "3373b5b6a1baaa5889315a5ed59e6257.ts",
            "e6c44fde8c13bd8ccd59a06df494f3de.ts"
        ]),
        pbkanAdSequence("/20261126/15948_c9cd5d2b", fragments: [
            "0956acdad5b2525ccaf9514e4e29cf04.ts",
            "3af2f53db44d2c65f71b1710ba030a3f.ts",
            "1a0e38ddb911b8de80c4d3eff95ebff9.ts",
            "a8de88d790c98287c68305ca3f2887dc.ts",
            "3e048256cad56be29bc9b2f8ad46f9ac.ts"
        ]),
        pbkanAdSequence("/20261126/15949_afab9e14", fragments: [
            "e0bc9e3ad0839a52cbd5de069a466fad.ts",
            "67a5926603c43b09557672cea03bb850.ts",
            "21061963d87bd191c72dbb161960c5ce.ts",
            "c1cff0a0f198895e88e73c7612eefe87.ts",
            "3fbe5917ea7587eb732a27974df2a069.ts"
        ]),
        pbkanAdSequence("/20261127/16055_258b55f3", fragments: [
            "1c9c666b0de05d0bcb53127fae285572.ts",
            "f56cfa16fd12f57e179eabf9b09002f3.ts",
            "186e2e01a3a41d80c040fca9abf6d404.ts",
            "001357c52ace75f48b3cb2c9331f6f31.ts",
            "82d19ef57f5f9326cfdff7a64ff9e045.ts"
        ]),
        pbkanAdSequence("/20261127/16054_bb226d51", fragments: [
            "289cacd0bd7b6d94666abb8ac8bba296.ts",
            "903e9e811b91cce208dfd8869571991b.ts",
            "4d749703715466bbaed3ff402c17475a.ts",
            "156db008b31d9d989cf13843c31c8ea1.ts",
            "495e2113b02f86120fc99a1eb4831464.ts"
        ]),
        pbkanAdSequence("/20261128/16171_d7812894", fragments: [
            "3fba3367c74979c31f1f21fe40539b90.ts",
            "077afbef68e8220d8fbe3ffa6a1710e5.ts",
            "e8b92d29a1206e3ca91cdd3ef77fa677.ts",
            "f6254cbb5898a7a6be96458cd29ae6d4.ts",
            "8451d747fd76707464ffae49998fcffd.ts"
        ]),
        pbkanAdSequence("/20261128/16170_a1cae678", fragments: [
            "375f19d7fc2d511c01cb3068af75e7d8.ts",
            "1bdb41aa9272a664a872c02f6bb5a667.ts",
            "ed3afab6b1ddf1de1271e9e3025f21a8.ts",
            "13fb14a7d66e6462d3b56dc41c4668e2.ts",
            "d8a4a6d4f2570c3dc2af728c2540c21e.ts"
        ]),
        pbkanAdSequence("/20261129/16270_023b39a7", fragments: [
            "934d3b05bb45e79ee136af8c6891ea3c.ts",
            "299ef41948e497142a947a5901805e5f.ts",
            "b8be2df313219fd8aadcf9fca450377a.ts",
            "653fee40a6fd794fac5a5fc5a0d2078d.ts",
            "5cd9074bf1420321de4c6e5a08fb2bba.ts"
        ]),
        pbkanAdSequence("/20261129/16269_eec47207", fragments: [
            "dbe8d87bab0570bdb2dc94c54208c65c.ts",
            "0e6f7be8be85c830b69d23c6d803263a.ts",
            "8ff28a940e86da0eb0ed779b97f3a3cb.ts",
            "2ec6ae8f757c82d9300233489bbdb3ac.ts",
            "f3b31f1863679554408188efc04a8ef7.ts"
        ]),
        pbkanAdSequence("/20261130/16411_3f402b66", fragments: [
            "f2651aba0b0404d2df05a36a20886012.ts",
            "ce9e10cacedb149fb84476687dfaee1f.ts",
            "7544581370c8806fa3190caa7ee9c730.ts",
            "e8f95d9b588ca78c0366e118a279c3ba.ts",
            "64ec425fa5dd5f1feb4a26eb89e7a260.ts"
        ]),
        pbkanAdSequence("/20261201/16526_23b502dd", fragments: [
            "ca84918d1db0683aeb2a4ce2155a0465.ts",
            "99fee76cc82bac741d42f8dc0bf880df.ts",
            "9adea46c2ee56d349747f815e25da371.ts",
            "3cb3d3c7f1fa2d18ab52f9622103c132.ts",
            "56c80ad05bfc91cb555a7a3cb10397b9.ts"
        ]),
        pbkanAdSequence("/20261202/16652_8d9538d1", fragments: [
            "1ec375ff53f0b0e9f5b229f69bef929c.ts",
            "a9ef745394674dcb2db8c964baa83d58.ts",
            "53ab3df1fb927c58afb5a54ba8f754d8.ts",
            "f22a0521c77026f65549659485f3b26f.ts",
            "d1bf9f887dd07d1cd8b18cf9a4893493.ts"
        ]),
        pbkanAdSequence("/20261203/16742_3c26e811", fragments: [
            "92b8e3c800ce9eda80e818e3f0ad75e7.ts",
            "848274e679744926ab822e3f81a3f15d.ts",
            "f5e2b5b1093aa400c79d0cff1564b4b7.ts",
            "4bf94dc2a3423505a8b3a75ea692f2d7.ts",
            "12da455bcdd254c31428a2f5be0134c6.ts"
        ]),
        pbkanAdSequence("/20261204/16866_180a2a0c", fragments: [
            "bd05245caf1a80f79177734d1ac8f859.ts",
            "61d5c0bc29f3ded92f1b16f60b06fb89.ts",
            "1516a02f5ec10b19368bc90f8ab03b2d.ts",
            "a00ae615278d61c57fd1045d3d7d9099.ts",
            "672a050fffca1b6150ec46e07f3283e7.ts"
        ]),
        pbkanAdSequence("/20261204/16929_4b31cbd7", fragments: [
            "b131be1686231113819463b1406772aa.ts",
            "7c812919ca883cd2b2d27ac5dbdfbf05.ts",
            "a6c3b08cb6bbb1ca5bc70828107cab1e.ts",
            "5ca0fd0371bcf7c055ab7b54c73762bd.ts",
            "a55e8e0e730921dcd2ec9ba419131008.ts"
        ]),
        pbkanAdSequence("/20261204/16932_f9cc05c3", fragments: [
            "50343ce8427d0985f9162f92226a102c.ts",
            "4696039825b3c1aca3e47281294cadd8.ts",
            "f2cd0f266f130271f7ba776f141fbd3d.ts",
            "608c9c1fb34517928b683889c53cf712.ts",
            "8dda9f70a6fe50bf46cb7c8d76bd0c3a.ts"
        ]),
        pbkanAdSequence("/20261204/16933_afac0bdc", fragments: [
            "34e788f3019a6e7ba4b1467193ef5cd7.ts",
            "fb54ffa31afb130c5f98e9a64f792bb9.ts",
            "605a21ceb1c973082f89280178e16400.ts",
            "ff7eb10017981d9829e9963c6f2bba97.ts",
            "6818d0caa476d902dc19fe9977943ff8.ts"
        ])
    ]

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
