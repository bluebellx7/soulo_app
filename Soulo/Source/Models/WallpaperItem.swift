import SwiftUI

enum WallpaperAppearance: String, CaseIterable, Identifiable {
    case light, dark
    var id: String { rawValue }
    init(_ scheme: ColorScheme) { self = scheme == .dark ? .dark : .light }
    static func appPreference(_ mode: String?, systemIsDark: Bool) -> Self {
        switch mode {
        case "light": .light
        case "dark": .dark
        default: systemIsDark ? .dark : .light
        }
    }
    @MainActor var localizedName: String { LText("appearance_" + rawValue) }
    func key(_ base: String) -> String { base + "_" + rawValue }
}

struct WallpaperAppearancePreset: Equatable {
    var gradientID: String?
    var solidColor: String?
}

enum WallpaperSource: String, Codable, CaseIterable {
    case pexels = "pexels"
    case pixabay = "pixabay"
    case bing = "bing"
    case gradient = "gradient"
    case photo = "photo"
    case solid = "solid"

    @MainActor var localizedName: String {
        switch self {
        case .pexels:   return LText("wallpaper_pexels")
        case .pixabay:  return LText("wallpaper_pixabay")
        case .bing:     return LText("wallpaper_bing")
        case .gradient: return LText("wallpaper_gradient")
        case .photo:    return LText("wallpaper_photo")
        case .solid:    return LText("wallpaper_solid")
        }
    }

    var isRemote: Bool {
        self == .pexels || self == .pixabay || self == .bing
    }
}

enum WallpaperRefreshInterval: Int, CaseIterable, Codable {
    case none = 0
    case min1 = 60
    case min5 = 300
    case min15 = 900
    case min30 = 1800
    case hour1 = 3600
    case day1 = 86400

    @MainActor var localizedName: String {
        switch self {
        case .none: return LText("wallpaper_interval_none")
        case .min1: return LText("wallpaper_interval_1min")
        case .min5: return LText("wallpaper_interval_5min")
        case .min15: return LText("wallpaper_interval_15min")
        case .min30: return LText("wallpaper_interval_30min")
        case .hour1: return LText("wallpaper_interval_1hour")
        case .day1: return LText("wallpaper_interval_1day")
        }
    }
}

struct GradientPreset: Identifiable {
    // Relative coordinates keep the same composition on a phone, a tablet and a swatch.
    struct Glow {
        let center: CGPoint
        let radius: CGFloat
        let gradient: Gradient

        init(_ hex: String, x: CGFloat, y: CGFloat, radius: CGFloat) {
            center = CGPoint(x: x, y: y)
            self.radius = radius
            let color = Color(hex: hex)
            gradient = Gradient(colors: [color, color.opacity(0.87), color.opacity(0.56),
                                         color.opacity(0.25), color.opacity(0.06), color.opacity(0)])
        }
    }

    let id: String
    let base: Gradient
    let glows: [Glow]
    let isLight: Bool

    private init(_ id: String, top: String, bottom: String, isLight: Bool = false, glows: [Glow]) {
        self.id = id
        base = Gradient(colors: [Color(hex: top), Color(hex: bottom)])
        self.glows = glows
        self.isLight = isLight
    }

    static let presets: [GradientPreset] = [
        .init("serenity", top: "#E9F2F8", bottom: "#FFF2EB", isLight: true, glows: [
            .init("#B9DAED", x: 0.06, y: 0.04, radius: 0.75),
            .init("#FFF5D6", x: 0.92, y: 0.34, radius: 0.74),
            .init("#F8CDBF", x: 0.15, y: 0.88, radius: 0.73)
        ]),
        .init("aurora", top: "#272B61", bottom: "#172F59", glows: [
            .init("#7662B5", x: 0.12, y: 0.24, radius: 0.75),
            .init("#3863AD", x: 0.82, y: 0.49, radius: 0.68),
            .init("#24809A", x: 0.58, y: 0.94, radius: 0.64)
        ]),
        .init("dawn", top: "#2D203F", bottom: "#692D43", glows: [
            .init("#744366", x: 0.83, y: 0.28, radius: 0.74),
            .init("#AA4867", x: 0.14, y: 0.63, radius: 0.70),
            .init("#DC804B", x: 0.86, y: 0.91, radius: 0.71)
        ]),
        .init("deep_sea", top: "#061629", bottom: "#091831", glows: [
            .init("#146882", x: 0.88, y: 0.12, radius: 0.78),
            .init("#18457B", x: 0.05, y: 0.55, radius: 0.68),
            .init("#103A52", x: 0.74, y: 0.89, radius: 0.58)
        ]),
        .init("mist", top: "#FAFAFA", bottom: "#FAFAFA", isLight: true, glows: [
            .init("#E8EFFD", x: 0.81, y: -0.02, radius: 0.39),
            .init("#E8EDFD", x: 0.15, y: 0.26, radius: 0.37),
            .init("#F8F6FC", x: 0.53, y: 0.47, radius: 0.38)
        ]),
        .init("minimal", top: "#171A22", bottom: "#16161E", glows: [
            .init("#454A5B", x: 0.07, y: 0.12, radius: 0.78),
            .init("#272A35", x: 0.53, y: 0.51, radius: 0.66),
            .init("#514954", x: 0.98, y: 0.94, radius: 0.83)
        ])
    ]

    // Resolve old preferences on read, without writing changes back to other devices.
    static func resolve(_ id: String) -> GradientPreset {
        let activeID: String
        switch id {
        case "forest": activeID = "deep_sea"
        case "cyber": activeID = "aurora"
        default: activeID = id
        }
        return presets.first { $0.id == activeID } ?? presets[0]
    }
}

// Data model for Remote Wallpapers to handle likes/blocks
struct RemoteWallpaper: Codable, Identifiable, Hashable {
    let id: String
    let url: String
    let previewURL: String
    let source: String
    var topic: String = "Nature"
    var isFavorite: Bool = false

    init(id: String, url: String, previewURL: String, source: String, topic: String = "Nature", isFavorite: Bool = false) {
        self.id = id
        self.url = url
        self.previewURL = previewURL
        self.source = source
        self.topic = topic
        self.isFavorite = isFavorite
    }

    enum CodingKeys: String, CodingKey {
        case id, url, previewURL, source, topic, isFavorite
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        url = try c.decode(String.self, forKey: .url)
        previewURL = try c.decode(String.self, forKey: .previewURL)
        source = try c.decode(String.self, forKey: .source)
        topic = try c.decodeIfPresent(String.self, forKey: .topic) ?? "Nature"
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
    }
}


/// Compare both foreground choices in linear light, including saturated colors.
enum WallpaperContrast {
    static let defaultImageOverlayAmount = 0.30

    struct ImageSample: Sendable {
        private static let side = 32
        private let pixels: [UInt8]
        private let imageSize: CGSize

        init?(_ image: CGImage) {
            let side = Self.side
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
                return true
            }
            guard drawn else { return nil }
            self.pixels = pixels
            imageSize = CGSize(width: image.width, height: image.height)
        }

        func prefersDarkText(overlayAmount: Double = 0) -> Bool {
            prefersDarkText(in: CGRect(x: 0, y: 0, width: 1, height: 1), overlayAmount: overlayAmount)
        }

        func prefersDarkText(in bounds: CGRect, wallpaperFrame: CGRect, overlayAmount: Double, blurRadius: CGFloat) -> Bool? {
            guard !wallpaperFrame.isEmpty, !bounds.isEmpty else { return nil }
            let visible = bounds.intersection(wallpaperFrame)
            guard !visible.isEmpty else { return nil }
            let scale = max(wallpaperFrame.width / imageSize.width, wallpaperFrame.height / imageSize.height)
                * WallpaperContrast.blurScale(blurRadius, in: wallpaperFrame.size)
            let width = imageSize.width * scale
            let height = imageSize.height * scale
            let origin = CGPoint(x: wallpaperFrame.midX - width / 2, y: wallpaperFrame.midY - height / 2)
            let sampleBounds = visible.insetBy(dx: -blurRadius, dy: -blurRadius)
            return prefersDarkText(in: CGRect(x: (sampleBounds.minX - origin.x) / width,
                y: (sampleBounds.minY - origin.y) / height, width: sampleBounds.width / width,
                height: sampleBounds.height / height), overlayAmount: overlayAmount, favorWhite: overlayAmount == 0)
        }

        private func prefersDarkText(in rect: CGRect, overlayAmount: Double, favorWhite: Bool = false) -> Bool {
            let side = Self.side
            func cells(_ lower: CGFloat, _ upper: CGFloat) -> Range<Int> {
                let start = min(side - 1, max(0, Int(floor(lower * CGFloat(side)))))
                return start..<max(start + 1, min(side, Int(ceil(upper * CGFloat(side)))))
            }
            let xs = cells(rect.minX, rect.maxX), ys = cells(rect.minY, rect.maxY)
            let scale = (1 - overlayAmount) / 255
            var sum = 0.0
            var bright = 0
            for y in ys {
                for x in xs {
                    let i = (y * side + x) * 4
                    let value = WallpaperContrast.luminance(red: Double(pixels[i]) * scale,
                        green: Double(pixels[i + 1]) * scale, blue: Double(pixels[i + 2]) * scale)
                    sum += value
                    if value > 0.32 { bright += 1 }
                }
            }
            let count = xs.count * ys.count
            let mean = sum / Double(count)
            // A patch of sky or a sunlit object can skew the average of a mixed
            // photo. Use dark ink only over a consistently bright local area.
            if favorWhite { return mean > 0.45 && bright * 4 >= count * 3 }
            return WallpaperContrast.prefersDarkText(luminance: mean)
        }
    }

    static func blurScale(_ radius: CGFloat, in size: CGSize) -> CGFloat {
        1 + radius * 4 / max(1, min(size.width, size.height))
    }

    static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    static func prefersDarkText(luminance: Double) -> Bool {
        let dark = self.luminance(red: 46.0/255, green: 42.0/255, blue: 71.0/255)
        return (luminance + 0.05) / (dark + 0.05) >= 1.05 / (luminance + 0.05)
    }

    static func prefersDarkText(hex: String) -> Bool {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard clean.count == 6, let rgb = UInt64(clean, radix: 16) else { return false }
        return prefersDarkText(luminance: luminance(red: Double((rgb >> 16) & 255) / 255,
            green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255))
    }
}
