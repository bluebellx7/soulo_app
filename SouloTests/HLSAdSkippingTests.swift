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
