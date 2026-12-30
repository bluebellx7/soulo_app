import Accelerate
import UIKit

/// Install above presented sheets synchronously before iOS takes its app-switcher snapshot.
@MainActor
final class BackgroundPrivacyShield: NSObject {
    static let shared = BackgroundPrivacyShield()
    static let preference = "privacy_blur_switcher"
    private let overlays = NSMapTable<UIWindow, UIView>.weakToWeakObjects()

    private override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(hideContent), name: name, object: nil)
        }
        for name in [UIScene.didActivateNotification, UIScene.didDisconnectNotification] {
            center.addObserver(self, selector: #selector(revealContent), name: name, object: nil)
        }
    }

    @objc private func hideContent(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              UserDefaults.standard.bool(forKey: Self.preference) else { return }
        for window in scene.windows where !window.isHidden && (window.windowLevel == .normal || window is MiniVideoWindow) {
            if let overlay = overlays.object(forKey: window) {
                window.bringSubviewToFront(overlay)
                continue
            }
            // Material backdrops can flatten to a solid tint in the switcher.
            let cover = UIImageView(frame: window.bounds)
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.backgroundColor = .secondarySystemBackground
            cover.isUserInteractionEnabled = true
            cover.isAccessibilityElement = false
            if let mini = window as? MiniVideoWindow {
                // The transparent window sits above the main window's blurred snapshot.
                guard let region = mini.playerRegion else { continue }
                cover.frame = region.convert(region.bounds, to: window)
            } else {
                cover.image = Self.blurredPreview(of: window)
            }
            window.addSubview(cover)
            overlays.setObject(cover, forKey: window)
        }
    }

    private static func blurredPreview(of window: UIWindow) -> UIImage? {
        let size = window.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, 48 / max(size.width, size.height))
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        guard width >= 5, height >= 5 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        var complete = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let image = renderer.image { context in
            let cg = context.cgContext
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            guard cg.bitsPerPixel == 32, let pixels = cg.data else { return }
            if !window.drawHierarchy(in: rect, afterScreenUpdates: false) {
                // A remote web or video layer can be missing during deactivation.
                // Keep the local chrome and any available content in the blur.
                cg.saveGState()
                cg.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
                window.layer.render(in: cg)
                cg.restoreGState()
            }
            cg.flush()
            var input = vImage_Buffer(data: pixels, height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: cg.bytesPerRow)
            var output = input
            output.data = .allocate(byteCount: input.rowBytes * height, alignment: 16)
            defer { output.data.deallocate() }
            let flags = vImage_Flags(kvImageEdgeExtend)
            guard vImageBoxConvolve_ARGB8888(&input, &output, nil, 0, 0, 5, 5, nil, flags) == kvImageNoError,
                  vImageBoxConvolve_ARGB8888(&output, &input, nil, 0, 0, 5, 5, nil, flags) == kvImageNoError
            else { return }
            complete = true
        }
        return complete ? image : nil
    }

    @objc private func revealContent(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        for window in scene.windows {
            overlays.object(forKey: window)?.removeFromSuperview()
            overlays.removeObject(forKey: window)
        }
    }
}
