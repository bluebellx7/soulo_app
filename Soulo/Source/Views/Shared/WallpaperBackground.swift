import SwiftUI

struct WallpaperBackground: View {
    var isAnimating = true
    var appearanceOverride: WallpaperAppearance?
    var onFrameChange: ((CGRect) -> Void)?
    var reportsAppearance = true
    @Environment(\.colorScheme) private var renderingColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var colorScheme: ColorScheme {
        appearanceOverride.map { $0 == .dark ? .dark : .light } ?? renderingColorScheme
    }
    @ObservedObject var wallpaperManager = WallpaperManager.shared

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(uiColor: .systemBackground)
                wallpaperLayer(size: geo.size)
                // Keep a chosen solid color exact in both appearances. The
                // readability scrim is only needed for images and gradients.
                if wallpaperManager.showsWallpaperOverlay {
                    scrimLayer
                        .opacity(wallpaperManager.source == .gradient ? 1
                            : min(1, wallpaperManager.imageOverlayOpacity / WallpaperContrast.defaultImageOverlayAmount))
                }
            }
            .overlay { WallpaperGrainOverlay(amount: wallpaperManager.grainAmount) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onFrameChange?($0) }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, colorScheme)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear { if reportsAppearance { wallpaperManager.setDisplayAppearance(WallpaperAppearance(colorScheme)) } }
        .onCompatibleChange(of: colorScheme) { _, scheme in
            if reportsAppearance { wallpaperManager.setDisplayAppearance(WallpaperAppearance(scheme)) }
        }
    }

    @ViewBuilder
    private func wallpaperLayer(size: CGSize) -> some View {
        switch wallpaperManager.source {
        case .gradient:
            let p = wallpaperManager.gradient(for: WallpaperAppearance(colorScheme))
            DynamicGradientView(preset: p, isPaused: !isAnimating)

        case .solid:
            Color(hex: wallpaperManager.solidColor(for: WallpaperAppearance(colorScheme)))

        case .photo:
            if let img = wallpaperManager.customImage {
                photoImage(img, size: size)
                if wallpaperManager.imageOverlayEnabled {
                    Color.black
                        .opacity(wallpaperManager.imageOverlayOpacity)
                }
            } else {
                Color("LaunchScreenColor")
            }

        case .bing, .pexels, .pixabay:
            if let img = wallpaperManager.currentImage {
                photoImage(img, size: size)
                    .id(wallpaperManager.currentImageID)
                    .transition(reduceMotion ? .identity : .opacity)
                if wallpaperManager.imageOverlayEnabled {
                    Color.black
                        .opacity(wallpaperManager.imageOverlayOpacity)
                }
            } else {
                // First install or explicit cache cleanup: keep the white home
                // controls readable while the first remote photo is pending.
                DynamicGradientView(preset: .resolve("aurora"), isPaused: true)
            }
        }
    }

    private func photoImage(_ img: UIImage, size: CGSize) -> some View {
        WallpaperPhotoLayer(image: img, size: size, blurRadius: wallpaperManager.imageBlurRadius)
    }

    private var scrimLayer: some View {
        WallpaperReadabilityScrim(source: wallpaperManager.source, appearance: WallpaperAppearance(colorScheme),
            isLight: wallpaperManager.prefersDarkForeground(for: WallpaperAppearance(colorScheme)))
    }

}

struct WallpaperGrainOverlay: View {
    let amount: Double

    var body: some View {
        if amount > 0, let tile = Self.tile {
            Image(decorative: tile, scale: 2)
                .resizable(resizingMode: .tile)
                .interpolation(.low)
                .opacity(amount)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    // Both bright and dark specks work over light and dark colors. A single
    // static tile keeps the same texture during scroll, resize, and animation.
    private static let tile: CGImage? = {
        let side = 256
        var state: UInt32 = 0x5EED_CAFE
        var noise = [Double]()
        noise.reserveCapacity(side * side)
        for _ in 0..<(side * side) {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            noise.append(Double(state & 0xFFFF) / 32767.5 - 1)
        }
        func sample(_ x: Int, _ y: Int) -> Double {
            noise[(y & (side - 1)) * side + (x & (side - 1))]
        }
        var pixels = [UInt8]()
        pixels.reserveCapacity(side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let nearby = sample(x - 1, y) + sample(x + 1, y) + sample(x, y - 1) + sample(x, y + 1)
                let grain = sample(x, y) * 0.76 + nearby * 0.06
                let alpha = UInt8((abs(grain) * 52).rounded())
                let tint: UInt8 = grain >= 0 ? alpha : 0
                pixels.append(contentsOf: [tint, tint, tint, alpha])
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()
}

/// Shared by Home and settings thumbnails so the blur crop stays identical.
struct WallpaperPhotoLayer: View {
    let image: UIImage
    let size: CGSize
    let blurRadius: CGFloat
    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipped()
            // Extend the image beyond the crop so blur cannot fade its edges.
            .scaleEffect(WallpaperContrast.blurScale(blurRadius, in: size))
            .blur(radius: blurRadius, opaque: true)
            .frame(width: size.width, height: size.height)
            .clipped()
    }
}

struct WallpaperRegionContrast {
    let sample: WallpaperContrast.ImageSample
    let wallpaperFrame: CGRect
    let overlayAmount: Double
    let blurRadius: CGFloat

    func prefersDarkText(in bounds: CGRect) -> Bool? {
        sample.prefersDarkText(in: bounds, wallpaperFrame: wallpaperFrame, overlayAmount: overlayAmount, blurRadius: blurRadius)
    }
}

struct WallpaperForegroundRegion<Content: View>: View {
    let contrast: WallpaperRegionContrast?
    let fallbackDarkInk: Bool
    @ViewBuilder let content: (Bool) -> Content
    @State private var bounds: CGRect = .zero

    var body: some View {
        content(contrast?.prefersDarkText(in: bounds) ?? fallbackDarkInk)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global).integral } action: { bounds = $0 }
    }
}

struct WallpaperReadabilityScrim: View {
    let source: WallpaperSource
    let appearance: WallpaperAppearance
    let isLight: Bool
    var scale: CGFloat = 1
    var body: some View {
        ZStack {
            if source == .gradient {
                // Protect the status bar and toolbar without washing out the palette.
                let tint: Color = isLight && appearance == .light ? .white : .black
                let strength = isLight ? 0.05 : (appearance == .dark ? 0.34 : 0.22)
                LinearGradient(colors: [tint.opacity(strength * 0.65), .clear, .clear, tint.opacity(strength)],
                               startPoint: .top, endPoint: .bottom)
            } else if appearance == .light {
                LinearGradient(colors: [.black.opacity(0.08), .clear, .clear, .black.opacity(0.12)],
                               startPoint: .top, endPoint: .bottom)
            } else if isLight {
                LinearGradient(
                    colors: [
                        .black.opacity(0.06),
                        .clear,
                        .clear,
                        .black.opacity(0.04),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [
                        .black.opacity(0.65),
                        .black.opacity(0.25),
                        .black.opacity(0.25),
                        .black.opacity(0.70),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                RadialGradient(
                    colors: [.clear, .black.opacity(0.2)],
                    center: .center, startRadius: 150 * scale, endRadius: 500 * scale
                )
            }
        }
    }
}

// MARK: - Dynamic Gradient View

/// The picker and widget use the still composition without scheduling animation frames.
struct DynamicGradientView: View {
    let preset: GradientPreset
    var isPaused = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false
    @ObservedObject private var resources = BrowserResourcePolicy.shared

    var body: some View {
        if isPaused || reduceMotion {
            artwork(time: 0)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 15.0,
                paused: !isVisible || scenePhase != .active || !resources.allowsSpeculation)) { timeline in
                artwork(time: timeline.date.timeIntervalSinceReferenceDate)
            }
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
        }
    }

    private func artwork(time: Double) -> some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            context.scaleBy(x: size.width, y: size.height)
            context.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 1)),
                with: .linearGradient(preset.base, startPoint: .zero, endPoint: CGPoint(x: 0, y: 1)))
            for (index, glow) in preset.glows.enumerated() {
                let angle = time * (0.06 + Double(index) * 0.017)
                let x = glow.center.x + sin(angle) * 0.045
                let y = glow.center.y + sin(angle * 0.73) * 0.03
                let radius = glow.radius
                let rect = CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)
                context.fill(Path(ellipseIn: rect), with: .radialGradient(glow.gradient,
                    center: CGPoint(x: x, y: y), startRadius: 0, endRadius: radius))
            }
        }
    }
}

extension View {
    func readableText() -> some View {
        self
            .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
            .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
    }
}
