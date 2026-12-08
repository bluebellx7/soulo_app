import Foundation
import XCTest
@testable import Soulo

final class HLSAdSkippingTests: XCTestCase {
    private let source = URL(string: "https://v.fengbao14.com/video/example/index.m3u8")!
    private let manifest = """
    #EXTM3U
    #EXT-X-VERSION:3
    #EXT-X-TARGETDURATION:6
    #EXT-X-MEDIA-SEQUENCE:200
    #EXTINF:3.12,
    a-random-name.ts
    #EXT-X-DISCONTINUITY
    #EXTINF:2.76,
    /video/adjump/2026/ad-a.ts
    #EXTINF:2.90,
    /video/adjump/2026/ad-b.ts
    #EXT-X-DISCONTINUITY
    #EXTINF:4.0,
    5.ts
    #EXT-X-DISCONTINUITY
    #EXTINF:5.0,
    1.ts?path=/video/adjump/
    #EXT-X-ENDLIST
    """

    func testRecognizesOnlyTheKnownSiteAndActualAdPaths() throws {
        let timeline = try XCTUnwrap(parse(manifest))
        let range = try XCTUnwrap(timeline.ranges.first)
        XCTAssertEqual(timeline.ranges.count, 1)
        XCTAssertEqual(range.lowerBound, 3.12, accuracy: 0.001)
        XCTAssertEqual(range.upperBound, 8.78, accuracy: 0.001)
        XCTAssertEqual(timeline.duration, 17.78, accuracy: 0.001)
        let other = URL(string: "https://example.com/index.m3u8")!
        XCTAssertNil(parse(manifest, source: other))
        XCTAssertNil(parse(manifest, response: other))
        XCTAssertNil(parse(manifest.replacingOccurrences(of: "/video/adjump/2026/", with: "https://other.example/video/adjump/2026/")))
    }

    func testPassesThroughLiveEncryptedMasterAndAmbiguousLists() {
        for tag in ["#EXT-X-KEY:METHOD=AES-128,URI=\"key\"", "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"key\"",
                    "#EXT-X-MAP:URI=\"init.mp4\"", "#EXT-X-STREAM-INF:BANDWIDTH=1000", "#EXT-X-BYTERANGE:20"] {
            XCTAssertNil(parse(manifest.replacingOccurrences(of: "#EXTINF:3.12,", with: tag + "\n#EXTINF:3.12,")), tag)
        }
        XCTAssertNil(parse(manifest.replacingOccurrences(of: "#EXT-X-ENDLIST", with: "")))
        XCTAssertNil(parse(manifest.replacingOccurrences(of: "#EXT-X-DISCONTINUITY\n", with: "")))
        XCTAssertNil(parse(manifest.replacingOccurrences(of: "#EXTINF:2.90,", with: "#EXTINF:NaN,")))
        XCTAssertNil(parse(manifest.replacingOccurrences(of: "/video/adjump/2026/", with: "content/")))
    }

    func testRecognizesPPVODBreakBetweenIdenticallyEncryptedProgramSections() throws {
        let source = URL(string: "https://v.fengbao8.com/video/program/index.m3u8")!
        let key = "#EXT-X-KEY:METHOD=AES-128,URI=\"index.key\",IV=0x00000000000000000000000000000000"
        let marker = "# ppvod-ad-injected v1"
        let ad = "/20261029/asset/1500kb/hls/ad.ts"
        let text = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        \(key)
        #EXTINF:4.52,
        0000001.ts
        \(marker)
        #EXT-X-DISCONTINUITY
        #EXT-X-KEY:METHOD=NONE
        #EXTINF:3,
        \(ad)
        #EXTINF:2.76,
        /20261029/asset/1500kb/hls/ad2.ts
        #EXT-X-DISCONTINUITY
        \(key)
        #EXTINF:5,
        0000002.ts
        #EXT-X-ENDLIST
        """
        let timeline = try XCTUnwrap(parse(text, source: source, response: source))
        let range = try XCTUnwrap(timeline.ranges.first)
        XCTAssertEqual(timeline.ranges.count, 1)
        XCTAssertEqual(range.lowerBound, 4.52, accuracy: 0.001)
        XCTAssertEqual(range.upperBound, 10.28, accuracy: 0.001)
        XCTAssertEqual(timeline.duration, 15.28, accuracy: 0.001)

        let other = URL(string: "https://other.example/video/program/index.m3u8")!
        XCTAssertNil(parse(text, source: source, response: other))
        XCTAssertNil(parse(text, source: other, response: other))
        for (original, replacement) in [
            (marker, "# ordinary discontinuity"),
            (marker, marker + "\n" + marker),
            ("\(key)\n#EXTINF:5,", "\(key.replacingOccurrences(of: "index.key", with: "other.key"))\n#EXTINF:5,"),
            ("#EXT-X-KEY:METHOD=NONE", key),
            ("#EXT-X-DISCONTINUITY\n\(key)", key),
            (ad, "extra-program-segment.ts"),
            (ad, "//other.example\(ad)"),
            ("0000002.ts", "/video/other/program.ts")
        ] {
            XCTAssertNil(parse(text.replacingOccurrences(of: original, with: replacement), source: source, response: source), replacement)
        }
    }

    func testRecognizesOnlyTheVerifiedLZVariantAndCompleteAdFragments() throws {
        let master = URL(string: "https://vip.lz-cdn14.com/20220615/1599_93cf5a94/index.m3u8")!
        let variantPath = "/20220615/1599_93cf5a94/1200k/hls/index.m3u8"
        let variant = try XCTUnwrap(URL(string: variantPath, relativeTo: master)?.absoluteURL)
        let masterLines = ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=800000", variantPath]
        XCTAssertEqual(HLSAdTimeline.knownAdVariant(masterLines, source: master, response: master), variant)
        XCTAssertNil(HLSAdTimeline.knownAdVariant(masterLines + masterLines.dropFirst(), source: master, response: master))
        XCTAssertNil(HLSAdTimeline.knownAdVariant(masterLines, source: variant, response: master))
        XCTAssertNil(HLSAdTimeline.knownAdVariant(Array(masterLines.prefix(2)) + ["https://other.example\(variantPath)"],
                                                 source: master, response: master))

        let fragments = (233_116...233_122).map { "#EXTINF:2,\n006846d8fc90\($0).ts" }.joined(separator: "\n")
        let text = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXTINF:5,
        006846d8fc9000073.ts
        #EXT-X-DISCONTINUITY
        \(fragments)
        #EXT-X-DISCONTINUITY
        #EXTINF:5,
        006846d8fc9000074.ts
        #EXT-X-ENDLIST
        """
        let timeline = try XCTUnwrap(parse(text, source: variant, response: variant))
        XCTAssertEqual(timeline.ranges, [5..<19])
        XCTAssertEqual(timeline.duration, 24)
        XCTAssertNil(parse(text, source: master, response: variant))
        XCTAssertNil(parse(text.replacingOccurrences(of: "233122.ts", with: "233123.ts"), source: variant, response: variant))
        XCTAssertNil(parse(text.replacingOccurrences(of: "#EXT-X-DISCONTINUITY\n", with: ""), source: variant, response: variant))
    }

    func testRecognizesPBKanAdNearFiveMinutesUsingVerifiedFragments() throws {
        let master = URL(string: "https://vip.dytt-kan.com/20261126/15941_5717711e/index.m3u8")!
        let relativeMedia = "3000k/hls/mixed.m3u8"
        let media = try XCTUnwrap(URL(string: relativeMedia, relativeTo: master)?.absoluteURL)
        let masterLines = [
            "#EXTM3U", "#EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=800000,RESOLUTION=1920x818", relativeMedia
        ]
        XCTAssertEqual(HLSAdTimeline.knownAdVariant(masterLines, source: master, response: master), media)
        let unverified = master.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("unverified/index.m3u8")
        XCTAssertFalse(HLSAdTimeline.canInspect(unverified))
        XCTAssertNil(HLSAdTimeline.knownAdVariant(masterLines, source: unverified, response: unverified))
        let secondMaster = URL(string: "https://vip.dytt-kan.com/20261126/15940_53fdb13a/index.m3u8")!
        let secondMedia = try XCTUnwrap(URL(string: relativeMedia, relativeTo: secondMaster)?.absoluteURL)
        XCTAssertEqual(HLSAdTimeline.knownAdVariant(masterLines, source: secondMaster, response: secondMaster), secondMedia)

        // The first entry represents the summed runtime of the opening program fragments.
        let text = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-DISCONTINUITY
        #EXTINF:297.72,
        4105a757764109f2c0d21bb27ee457e1.ts
        #EXT-X-DISCONTINUITY
        #EXTINF:5.566667,
        8a0ffaba01a05ffd2ae202ecc56eb515.ts
        #EXTINF:2.933333,
        2c371c1a220c036f577cf38c037df4cd.ts
        #EXTINF:5.7,
        29d6cc7d788765b66f483647d8a44115.ts
        #EXTINF:3.333333,
        4aaa6869106761b188baad8dc395d017.ts
        #EXTINF:1.533333,
        90197cf7818e067c1d44e701783b6227.ts
        #EXT-X-DISCONTINUITY
        #EXTINF:4,
        9739ceb336b57f656b15d7bca27c67f4.ts
        #EXT-X-ENDLIST
        """
        let timeline = try XCTUnwrap(parse(text, source: media, response: media))
        let range = try XCTUnwrap(timeline.ranges.first)
        XCTAssertEqual(timeline.ranges.count, 1)
        XCTAssertEqual(range.lowerBound, 297.72, accuracy: 0.001)
        XCTAssertEqual(range.upperBound, 316.786666, accuracy: 0.001)
        XCTAssertNil(parse(text, source: media, response: secondMedia))
        XCTAssertNil(parse(text, source: secondMedia, response: secondMedia))
        XCTAssertNil(parse(text.replacingOccurrences(of: "29d6cc7d788765b66f483647d8a44115.ts",
                                                     with: "other/29d6cc7d788765b66f483647d8a44115.ts"),
                           source: media, response: media))
        XCTAssertNil(parse(text.replacingOccurrences(of: "29d6cc7d788765b66f483647d8a44115.ts",
                                                     with: "4aaa6869106761b188baad8dc395d017.ts"),
                           source: media, response: media))
    }

    func testFindsRenamedAdCandidateOnlyInEligibleMediaPlaylists() throws {
        let master = URL(string: "https://vip.dytt-kan.com/20261207/99887_a1b2c3d4/index.m3u8")!
        let relative = "3000k/hls/mixed.m3u8"
        let media = try XCTUnwrap(URL(string: relative, relativeTo: master)?.absoluteURL)
        let masterLines = ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=800000", relative]
        XCTAssertEqual(HLSAdTimeline.knownAdVariant(masterLines, source: master, response: master), media)
        let otherDirectory = "/20261207/99886_a1b2c3d4/" + relative
        XCTAssertNil(HLSAdTimeline.knownAdVariant(Array(masterLines.prefix(2)) + [otherDirectory], source: master, response: master))
        XCTAssertNil(HLSAdTimeline.knownAdVariant(masterLines + masterLines.dropFirst(), source: master, response: master))
        XCTAssertNil(HLSAdTimeline.knownAdVariant(masterLines, source: master, response: media))

        let candidate = try XCTUnwrap(fingerprintCandidate(renamedPlaylist, media: media))
        XCTAssertEqual(candidate.segments.map(\.lastPathComponent), renamedFragments)
        XCTAssertEqual(candidate.duration, 321.786666, accuracy: 0.001)
        let signed = try XCTUnwrap(URL(string: media.absoluteString + "?token=manifest-only"))
        XCTAssertEqual(fingerprintCandidate(renamedPlaylist, media: signed)?.segments, candidate.segments)
        XCTAssertNil(parse(renamedPlaylist, source: media, response: media))
        XCTAssertNil(HLSAdTimeline.fingerprintCandidate(renamedPlaylist.components(separatedBy: .newlines),
                                                        source: media, response: URL(string: "https://example.org/")!))

        for changed in [
            renamedPlaylist.replacingOccurrences(of: "#EXT-X-ENDLIST", with: ""),
            renamedPlaylist.replacingOccurrences(of: "#EXT-X-DISCONTINUITY", with: ""),
            renamedPlaylist.replacingOccurrences(of: "#EXTINF:5.7,", with: "#EXTINF:5.71,"),
            renamedPlaylist.replacingOccurrences(of: renamedFragments[0], with: "https://other.example/" + renamedFragments[0]),
            renamedPlaylist.replacingOccurrences(of: renamedFragments[0], with: renamedFragments[1]),
            renamedPlaylist.replacingOccurrences(of: "#EXTINF:4,", with: "#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n#EXTINF:4,"),
            renamedPlaylist.replacingOccurrences(of: "#EXTINF:4,\nlast.ts",
                                                  with: "#EXTINF:4,\nlast.ts\n#EXT-X-DISCONTINUITY\n" + renamedBreak
                                                  + "\n#EXT-X-DISCONTINUITY\n#EXTINF:4,\nlast.ts")
        ] {
            XCTAssertNil(fingerprintCandidate(changed, media: media))
        }
    }

    func testFingerprintRejectsDifferentContentAndTimedOutSamples() async throws {
        let media = URL(string: "https://vip.dytt-kan.com/20261207/99887_a1b2c3d4/3000k/hls/mixed.m3u8")!
        let candidate = try XCTUnwrap(fingerprintCandidate(renamedPlaylist, media: media))
        let wrongBytes = await candidate.verify { _ in Data(repeating: 0, count: 8192) }
        let shortSample = await candidate.verify { _ in Data(repeating: 0, count: 8191) }
        let timeout = await candidate.verify { _ in throw URLError(.timedOut) }
        XCTAssertNil(wrongBytes)
        XCTAssertNil(shortSample)
        XCTAssertNil(timeout)
    }

    func testFingerprintMatchesTheVerifiedAdWithRenamedFragments() async throws {
        guard let path = ProcessInfo.processInfo.environment["SOULO_HLS_FINGERPRINT_FIXTURES"] else {
            throw XCTSkip("Opt-in verified advertisement byte samples")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let media = URL(string: "https://vip.dytt-kan.com/20261207/99887_a1b2c3d4/3000k/hls/mixed.m3u8")!
        let candidate = try XCTUnwrap(fingerprintCandidate(renamedPlaylist, media: media))
        let samples = try renamedFragments.enumerated().map { index, name in
            (name, try Data(contentsOf: directory.appendingPathComponent("episode-2-probe-\(index).bin")))
        }
        let byName = Dictionary(uniqueKeysWithValues: samples)
        let verified = await candidate.verify { url in byName[url.lastPathComponent] ?? Data() }
        let timeline = try XCTUnwrap(verified)
        let range = try XCTUnwrap(timeline.ranges.first)
        XCTAssertEqual(range.lowerBound, 298.72, accuracy: 0.001)
        XCTAssertEqual(range.upperBound, 317.786666, accuracy: 0.001)
        let wrongOrder = Dictionary(uniqueKeysWithValues: zip(renamedFragments, samples.reversed().map { $0.1 }))
        let reordered = await candidate.verify { url in wrongOrder[url.lastPathComponent] ?? Data() }
        XCTAssertNil(reordered)
    }

    private let renamedFragments = (1...5).map { String(format: "%032d.ts", $0) }

    private var renamedBreak: String {
        zip(HLSAdFingerprintCandidate.segmentDurations, renamedFragments)
            .map { "#EXTINF:\($0),\n\($1)" }.joined(separator: "\n")
    }

    private var renamedPlaylist: String {
        """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-TARGETDURATION:6
        #EXTINF:298.72,
        first.ts
        #EXT-X-DISCONTINUITY
        \(renamedBreak)
        #EXT-X-DISCONTINUITY
        #EXTINF:4,
        last.ts
        #EXT-X-ENDLIST
        """
    }

    private func fingerprintCandidate(_ text: String, media: URL) -> HLSAdFingerprintCandidate? {
        HLSAdTimeline.fingerprintCandidate(text.components(separatedBy: .newlines), source: media, response: media)
    }

    func testSkipRequiresSeekableContentAndDoesNotRepeatTheSameAttempt() throws {
        let timeline = try XCTUnwrap(parse(manifest))
        var state = HLSAdSkipState(timeline: timeline)
        XCTAssertNil(state.destination(at: 3.0, duration: timeline.duration) { _ in true })
        XCTAssertNil(state.destination(at: 4, duration: timeline.duration + 2) { _ in true })
        XCTAssertNil(state.destination(at: 4, duration: timeline.duration) { _ in false })
        XCTAssertEqual(try XCTUnwrap(state.destination(at: 4, duration: timeline.duration) { _ in true }), 8.8, accuracy: 0.001)
        XCTAssertNil(state.destination(at: 5, duration: timeline.duration) { _ in true })
        XCTAssertNil(state.destination(at: 9, duration: timeline.duration) { _ in true })
        XCTAssertNotNil(state.destination(at: 4, duration: timeline.duration) { _ in true })
    }

    func testForwardBufferOnlyGrowsNearRecognizedAdsAndHasAnUpperBound() {
        let timeline = HLSAdTimeline(duration: 300, ranges: [100..<126, 200..<280])
        XCTAssertEqual(timeline.forwardBufferDuration(at: 69, standard: 30), 30)
        XCTAssertEqual(timeline.forwardBufferDuration(at: 70, standard: 30), 38)
        XCTAssertEqual(timeline.forwardBufferDuration(at: 125, standard: 30), 38)
        XCTAssertEqual(timeline.forwardBufferDuration(at: 126, standard: 30), 30)
        XCTAssertEqual(timeline.forwardBufferDuration(at: 175, standard: 30), 60)
        XCTAssertEqual(timeline.forwardBufferDuration(at: 280, standard: 30), 30)
    }

    private func parse(_ text: String, source: URL? = nil, response: URL? = nil) -> HLSAdTimeline? {
        HLSAdTimeline.parse(text.components(separatedBy: .newlines), source: source ?? self.source, response: response ?? self.source)
    }
}
