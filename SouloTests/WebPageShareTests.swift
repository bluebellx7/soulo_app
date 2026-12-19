import XCTest
import WebKit
@testable import Soulo

@MainActor final class WebPageShareTests: XCTestCase {
    func testVisibleRectExcludesOnlyObscuredBottomAndHandlesEmptyViews() {
        let bounds = CGRect(x: 18, y: 24, width: 390, height: 720)
        XCTAssertEqual(WebPageShareImageRenderer.visibleRect(in: bounds, obscuredBottom: 64),
                       CGRect(x: 0, y: 0, width: 390, height: 656))
        XCTAssertEqual(WebPageShareImageRenderer.visibleRect(in: bounds, obscuredBottom: -20).height, 720)
        XCTAssertEqual(WebPageShareImageRenderer.visibleRect(in: bounds, obscuredBottom: 900).height, 0)
        XCTAssertEqual(WebPageShareImageRenderer.visibleRect(in: .zero, obscuredBottom: 0), .zero)
        XCTAssertEqual(WebPageShareImageRenderer.visibleRect(in: CGRect(x: 0, y: 0, width: -1, height: 100), obscuredBottom: 0), .zero)
    }

    func testBrandFooterPreservesPagePixelsAndIncludesTheSouloLogo() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        let screenshot = UIGraphicsImageRenderer(size: CGSize(width: 390, height: 200), format: format).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 390, height: 200))
        }
        let image = WebPageShareImageRenderer.brandedImage(from: screenshot, brand: "Soulo：多重搜索浏览器")
        XCTAssertEqual(image.size, CGSize(width: 390, height: 264))
        XCTAssertEqual(image.scale, screenshot.scale)
        assertPixel(image, x: 12, y: 12, red: 255, green: 0, blue: 0)
        assertPixel(image, x: 378, y: 198, red: 255, green: 0, blue: 0)
        assertPixel(image, x: 378, y: 250, red: 255, green: 255, blue: 255)
        let footer = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(x: 0, y: 200 * image.scale,
            width: 390 * image.scale, height: 64 * image.scale)))
        let width = footer.width, height = footer.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(footer, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        var goldenPixels = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = Int(pixels[index]), green = Int(pixels[index + 1]), blue = Int(pixels[index + 2])
            if red > 170 && green > 120 && red - blue > 25 { goldenPixels += 1 }
        }
        XCTAssertGreaterThan(goldenPixels, 30, "Use the existing golden SouloLogo asset in the exported pixels")
        let attachment = XCTAttachment(image: image); attachment.name = "Soulo branded image payload"
        attachment.lifetime = .keepAlways; add(attachment)
    }

    func testImageAndURLSharePayloadsStayDistinct() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 390, height: 200)).image { _ in UIColor.blue.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 390, height: 200)) }
        let branded = WebPageShareImageRenderer.brandedImage(from: image, brand: "Soulo: Multi-Search Browser")
        let item = WebPageShareImageItem(image: branded, title: "Chosen viewport")
        let controller = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        let sharedImage = try XCTUnwrap(item.activityViewController(controller, itemForActivityType: .copyToPasteboard) as? UIImage)
        XCTAssertTrue(sharedImage === branded, "The image preview and activity must use the same branded bitmap")
        XCTAssertEqual(item.activityViewController(controller, dataTypeIdentifierForActivityType: nil), "public.png")
        XCTAssertNil(item.activityViewControllerLinkMetadata(controller)?.url)

        let url = try XCTUnwrap(URL(string: "https://example.com/page?q=chosen#part"))
        let items = WebPageShareItems.link(url: url, title: "Chosen page")
        XCTAssertEqual(items.count, 1)
        if #available(iOS 17.4, *) {
            let link = try XCTUnwrap(items.first as? WebPageShareActivityItem)
            XCTAssertEqual(link.activityViewController(controller, itemForActivityType: nil) as? URL, url)
        } else { XCTAssertEqual(items.first as? URL, url) }
    }

    func testUnavailablePreviewStillKeepsTheChosenURL() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/retained?q=1"))
        let model = WebPageSharePreviewModel(url: url, title: "Unavailable page", webView: nil, obscuredBottom: 64)
        await model.captureWhilePageIsVisible()
        XCTAssertFalse(model.isCapturing)
        XCTAssertNil(model.image)
        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.url, url)
        XCTAssertEqual(WebPageShareItems.link(url: model.url, title: model.title).count, 1)
    }

    func testBlankCaptureIsRejectedButSolidPageColorIsKept() {
        let size = CGSize(width: 100, height: 100)
        let renderer = UIGraphicsImageRenderer(size: size)
        let bounds = CGRect(origin: .zero, size: size)
        let empty = renderer.image { _ in }
        let white = renderer.image { context in
            UIColor.white.setFill()
            context.fill(bounds)
        }
        let colored = renderer.image { context in
            UIColor.systemBlue.setFill()
            context.fill(bounds)
        }

        XCTAssertFalse(WebPageCaptureService.containsPagePixels(empty))
        XCTAssertFalse(WebPageCaptureService.containsPagePixels(white))
        XCTAssertTrue(WebPageCaptureService.containsPagePixels(colored))
    }

    func testWarmTintPreservesWebContentAcrossCaptureShareAndTabPreview() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        let web = DeferredSnapshotWebView(frame: CGRect(x: 0, y: 0, width: 240, height: 360))
        web.useWebKitSnapshot = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
        window.rootViewController = controller
        controller.view.addSubview(web)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let appearance = WebAppearanceService.shared
        let saved = (appearance.warmColorShift, appearance.forceDarkPages)
        let tab = WebViewModel()
        defer {
            appearance.warmColorShift = saved.0
            appearance.forceDarkPages = saved.1
            tab.releaseWebViewRuntime()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let url = try XCTUnwrap(URL(string: "https://capture.example/warm"))
        web.loadHTMLString("""
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:0;background:blue;height:720px}header{height:150px;background:red}</style>
        <header>Header</header><main>Page content</main>
        """, baseURL: url)
        for _ in 0..<150 {
            if (try? await web.evaluateJavaScript("document.readyState==='complete' && !!document.querySelector('main')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        appearance.forceDarkPages = false
        appearance.warmColorShift = true
        appearance.apply(to: web)
        XCTAssertTrue(WebAppearanceService.hasWarmOverlay(on: web))
        let viewport = try await WebPageCaptureService.capture(.viewport, from: web)
        let full = try await WebPageCaptureService.capture(.fullPage, from: web)
        let share = WebPageSharePreviewModel(url: url, title: "Test", webView: web, obscuredBottom: 30)
        await share.captureWhilePageIsVisible()
        for image in [viewport.image, full.image, try XCTUnwrap(share.image)] {
            assertPixel(image, x: 100, y: 70, red: 255, green: 8, blue: 3)
            assertPixel(image, x: 100, y: 250, red: 14, green: 8, blue: 244)
        }
        assertPixel(full.image, x: 100, y: 610, red: 14, green: 8, blue: 244)

        tab.webView = web
        tab.updateCurrentURL(web.url)
        await tab.captureSnapshot()
        let preview = try XCTUnwrap(tab.snapshot)
        assertPixel(preview, x: preview.size.width / 2, y: preview.size.height * 0.75, red: 14, green: 8, blue: 244)

        // A hierarchy fallback includes the native overlay and needs no second tint.
        web.useWebKitSnapshot = false
        web.snapshot = UIGraphicsImageRenderer(size: web.bounds.size).image { _ in }
        let fallback = try await WebPageCaptureService.capture(.viewport, from: web)
        assertPixel(fallback.image, x: 100, y: 250, red: 14, green: 8, blue: 244)
        web.useWebKitSnapshot = true
        appearance.warmColorShift = false
        appearance.apply(to: web)
        XCTAssertFalse(WebAppearanceService.hasWarmOverlay(on: web))
        let untinted = try await WebPageCaptureService.capture(.viewport, from: web)
        assertPixel(untinted.image, x: 100, y: 250, red: 0, green: 0, blue: 255)
    }

    func testShareSnapshotTimesOutAndIgnoresALateCallback() async {
        let web = DeferredSnapshotWebView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        do {
            _ = try await WebPageCaptureService.captureViewport(web, configuration: WKSnapshotConfiguration(),
                waitsForPageRendering: false, timeout: .milliseconds(20))
            XCTFail("An unresponsive snapshot must finish with a timeout")
        } catch WebPageCaptureError.timedOut {
            XCTAssertNotNil(web.completeSnapshot)
            web.completeSnapshot?(nil, nil)
        } catch {
            XCTFail("Unexpected snapshot error: \(error)")
        }
    }

    func testViewportRecoversVisibleContentFromBlankAndStalledSnapshots() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let web = DeferredSnapshotWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        web.scrollView.contentInsetAdjustmentBehavior = .never
        controller.view.addSubview(web)
        window.layoutIfNeeded()
        web.loadHTMLString("""
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{margin:0;height:1400px;background:blue}header{height:470px;background:red}</style>
        <header>Above the viewport</header>
        """, baseURL: URL(string: "https://capture.example/"))
        for _ in 0..<150 {
            if (try? await web.evaluateJavaScript("document.readyState === 'complete' && !!document.querySelector('header')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await web.evaluateJavaScript("scrollTo(0, 400); null")
        try await Task.sleep(for: .milliseconds(100))

        let renderer = UIGraphicsImageRenderer(size: web.bounds.size)
        let whiteWithEdge = renderer.image { context in
            UIColor.white.setFill()
            context.fill(web.bounds)
            UIColor.lightGray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: web.bounds.width, height: 2))
        }
        let backgroundOnly = renderer.image { context in
            UIColor(white: 0.96, alpha: 1).setFill()
            context.fill(web.bounds)
        }
        for snapshot in [whiteWithEdge, backgroundOnly, nil] {
            web.snapshot = snapshot
            let result = try await WebPageCaptureService.capture(.viewport, from: web)
            XCTAssertEqual(result.image.size, web.bounds.size)
            XCTAssertEqual(web.scrollView.contentOffset.y, 400, accuracy: 1)
            assertPixel(result.image, x: 80, y: 30, red: 255, green: 0, blue: 0)
            assertPixel(result.image, x: 80, y: 180, red: 0, green: 0, blue: 255)
        }
        web.completeSnapshot?(whiteWithEdge, nil)
    }

    func testSharingCapturesTheScrolledViewportWithoutScrollingOrToolbarArea() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 500))
        web.scrollView.contentInsetAdjustmentBehavior = .never
        window.rootViewController = controller; window.makeKeyAndVisible()
        controller.view.addSubview(web); window.layoutIfNeeded()
        defer { web.stopLoading(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let url = try XCTUnwrap(URL(string: "https://share.example/article"))
        web.loadHTMLString("""
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0;padding:0}#top{height:400px;background:#f00}#visible{height:1600px;background:#0066ff}</style>
        <div id="top">Above the viewport</div><div id="visible">Chosen visible area</div>
        """, baseURL: url)
        for _ in 0..<150 {
            if (try? await web.evaluateJavaScript("document.readyState==='complete'&&!!document.getElementById('visible')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await web.evaluateJavaScript("scrollTo(0,420);null")
        let model = WebPageSharePreviewModel(url: url, title: "Chosen visible area", webView: web, obscuredBottom: 64)
        await model.captureWhilePageIsVisible()
        XCTAssertNil(model.error)
        let image = try XCTUnwrap(model.image)
        XCTAssertEqual(image.size, CGSize(width: 390, height: 500))
        assertPixel(image, x: 12, y: 1, red: 0, green: 102, blue: 255)
        assertPixel(image, x: 12, y: 120, red: 0, green: 102, blue: 255)
        assertPixel(image, x: 378, y: 434, red: 0, green: 102, blue: 255)
        assertPixel(image, x: 378, y: 480, red: 255, green: 255, blue: 255)
        let scrollY = try await web.evaluateJavaScript("scrollY") as? Double
        XCTAssertEqual(scrollY ?? 0, 420, accuracy: 1)
        let attachment = XCTAttachment(image: image); attachment.name = "Branded current scrolled viewport"
        attachment.lifetime = .keepAlways; add(attachment)

        let obsolete = WebPageSharePreviewModel(url: url, title: "Reloaded page", webView: web, obscuredBottom: 64)
        var documentChecks = 0
        await obsolete.captureWhilePageIsVisible {
            documentChecks += 1
            return documentChecks == 1
        }
        XCTAssertEqual(documentChecks, 2)
        XCTAssertNil(obsolete.image, "The URL can stay the same across a WebKit recovery")
        XCTAssertNotNil(obsolete.error)
        XCTAssertEqual(obsolete.url, url)
    }

    private func assertPixel(_ image: UIImage, x: CGFloat, y: CGFloat, red: UInt8, green: UInt8, blue: UInt8,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let pixel = image.cgImage?.cropping(to: CGRect(x: x * image.scale, y: y * image.scale, width: 1, height: 1)) else {
            XCTFail("Missing pixel", file: file, line: line); return
        }
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        for (actual, expected) in zip(bytes.prefix(3), [red, green, blue]) {
            XCTAssertLessThanOrEqual(abs(Int(actual) - Int(expected)), 5,
                "Pixel (\(x), \(y)) was \(bytes), expected RGB \([red, green, blue])", file: file, line: line)
        }
    }
}

private final class DeferredSnapshotWebView: WKWebView {
    var useWebKitSnapshot = false
    var snapshot: UIImage?
    var completeSnapshot: (@MainActor (UIImage?, (any Error)?) -> Void)?

    override func takeSnapshot(with snapshotConfiguration: WKSnapshotConfiguration?,
                               completionHandler: @escaping @MainActor (UIImage?, (any Error)?) -> Void) {
        if useWebKitSnapshot { super.takeSnapshot(with: snapshotConfiguration, completionHandler: completionHandler) }
        else if let snapshot { completionHandler(snapshot, nil) }
        else { completeSnapshot = completionHandler }
    }
}
