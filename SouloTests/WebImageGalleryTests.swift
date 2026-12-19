import WebKit
import XCTest
@testable import Soulo

@MainActor
final class WebImageGalleryTests: XCTestCase {
    func testScreenTextRejectsOverlappingOrReversedTokenOrderBeforeSlicing() throws {
        let line = "综艺 第1页 · 4K在线"
        let first = try XCTUnwrap(line.range(of: "综艺"))
        let second = try XCTUnwrap(line.range(of: "第1页"))
        let overlap = try XCTUnwrap(line.range(of: "1页"))
        let valid = [first, second, try XCTUnwrap(line.range(of: "4K在线"))]
        XCTAssertEqual(ImageTextRecognitionService.validatedWords(valid, in: line), valid)
        for tokens in [[first, second, overlap], [first, first], [second, first], [first.lowerBound..<first.lowerBound]] {
            XCTAssertTrue(ImageTextRecognitionService.validatedWords(tokens, in: line).isEmpty)
        }
        let combined = "e\u{301}🤝中文"
        let middle = combined.unicodeScalars.index(after: combined.unicodeScalars.startIndex)
        XCTAssertTrue(ImageTextRecognitionService.validatedWords([combined.startIndex..<middle], in: combined).isEmpty)
    }

    func testGalleryKeepsDOMOrderDeduplicatesAndSelectsLinkedOriginal() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        web.loadHTMLString("""
        <img src='/one.jpg' width='320' height='240'>
        <img src='/icon.png' width='20' height='20'>
        <a href='/full-two.jpg'><img src='/thumb-two.jpg' width='320' height='240'></a>
        <img src='/one.jpg' width='320' height='240'>
        <img data-src='/lazy.jpg' width='320' height='240'>
        <img width='320' height='240'>
        <img src='javascript:alert(1)' width='320' height='240'>
        """, baseURL: URL(string: "https://gallery.example/page"))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("document.images.length === 7")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let request = WebImagePreviewRequest(url: URL(string: "https://gallery.example/thumb-two.jpg")!, webView: web, frame: nil)
        let gallery = await WebImageGalleryService.collect(for: request)
        XCTAssertEqual(gallery.items.map(\.url.lastPathComponent), ["one.jpg", "full-two.jpg", "lazy.jpg"])
        XCTAssertEqual(gallery.selectedID, "https://gallery.example/full-two.jpg")
        XCTAssertTrue(gallery.items.allSatisfy { $0.pageURL == request.pageURL })
    }
    func testUnavailableSourceStillKeepsPressedImage() async {
        let web = WKWebView()
        let url = URL(string: "https://gallery.example/selected.png")!
        let request = WebImagePreviewRequest(url: url, webView: web, frame: nil)
        let gallery = await WebImageGalleryService.collect(for: request)
        XCTAssertEqual(gallery.items.map(\.url), [url])
        XCTAssertEqual(gallery.selectedID, url.absoluteString)
    }
}
