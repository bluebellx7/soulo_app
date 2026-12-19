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
            DynamicGradientView(colors: p.colors, isPaused: !isAnimating)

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
                let preset = GradientPreset.presets.first { $0.id == "aurora" } ?? wallpaperManager.currentGradient
                LinearGradient(colors: preset.colors, startPoint: preset.startPoint, endPoint: preset.endPoint)
            }
        }
    }

    private func photoImage(_ img: UIImage, size: CGSize) -> some View {
        WallpaperPhotoLayer(image: img, size: size, blurRadius: wallpaperManager.imageBlurRadius)
    }

    private var scrimLayer: some View {
        WallpaperReadabilityScrim(source: wallpaperManager.source, appearance: WallpaperAppearance(colorScheme),
            isLight: wallpaperManager.isCurrentWallpaperLight)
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
            if appearance == .light && source != .gradient {
                LinearGradient(colors: [.black.opacity(0.08), .clear, .clear, .black.opacity(0.12)],
                               startPoint: .top, endPoint: .bottom)
            } else if appearance == .light {
                LinearGradient(colors: [.white.opacity(0.16), .clear, .clear, .white.opacity(0.22)],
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

/// Smooth organic gradient animation using Canvas.
/// 5 color pools drift slowly across the screen, blending into each other.
struct DynamicGradientView: View {
    let colors: [Color]
    var isPaused = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false
    @ObservedObject private var resources = BrowserResourcePolicy.shared

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0,
            paused: isPaused || !isVisible || scenePhase != .active || reduceMotion || !resources.allowsSpeculation)) { timeline in
            Canvas { ctx, size in
                render(ctx: ctx, size: size, time: timeline.date.timeIntervalSinceReferenceDate)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func render(ctx: GraphicsContext, size: CGSize, time: Double) {
        let w = size.width, h = size.height
        let c1 = colors.first ?? .purple
        let c2 = colors.count > 1 ? colors[1] : c1
        let c3 = colors.count > 2 ? colors[2] : c2

        // Dark base
        ctx.fill(Path(CGRect(origin: .zero, size: size)),
                 with: .linearGradient(Gradient(colors: [c1, c3]),
                                       startPoint: .zero, endPoint: CGPoint(x: w, y: h)))

        // 5 drifting color pools — each very large, very soft, overlapping
        let specs: [(bx: Double, by: Double, freq: Double, ph: Double, r: Double, color: Color, op: Double)] = [
            (0.20, 0.15, 0.07, 0.0, 0.7, c1, 0.45),
            (0.80, 0.25, 0.05, 1.5, 0.6, c2, 0.35),
            (0.50, 0.70, 0.06, 3.0, 0.65, c3, 0.40),
            (0.15, 0.60, 0.08, 4.5, 0.55, c2, 0.30),
            (0.75, 0.85, 0.04, 6.0, 0.6, c1, 0.35),
        ]

        for s in specs {
            let x = w * s.bx + sin(time * s.freq + s.ph) * w * 0.2
            let y = h * s.by + cos(time * s.freq * 0.8 + s.ph) * h * 0.15
            let radius = min(w, h) * s.r

            let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
            ctx.fill(
                Ellipse().path(in: rect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: s.color.opacity(s.op), location: 0.0),
                        .init(color: s.color.opacity(s.op * 0.4), location: 0.4),
                        .init(color: s.color.opacity(0), location: 1.0),
                    ]),
                    center: CGPoint(x: x, y: y),
                    startRadius: 0,
                    endRadius: radius
                )
            )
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
