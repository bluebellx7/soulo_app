import SwiftUI

extension CustomizationLanding.Palette {
    var background: Color {
        switch self {
        case .ink: Color(hex: "192B43")
        case .paper: Color(hex: "F6EDE0")
        case .forest: Color(hex: "17392F")
        }
    }

    var foreground: Color {
        switch self {
        case .ink: Color(hex: "F6F1E8")
        case .paper: Color(hex: "403329")
        case .forest: Color(hex: "F0F4E7")
        }
    }

    var accent: Color {
        switch self {
        case .ink: Color(hex: "F2CE8D")
        case .paper: Color(hex: "8B4939")
        case .forest: Color(hex: "CADFA2")
        }
    }

    var colorScheme: ColorScheme { self == .paper ? .light : .dark }
}

struct CustomizationLandingHeading: View {
    let layout: CustomizationLanding

    var body: some View {
        VStack(spacing: 6) {
            Text(layout.title)
                .font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let subtitle = layout.subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.subheadline).foregroundStyle(layout.palette.foreground.opacity(0.83))
            }
        }
        .foregroundStyle(layout.palette.foreground)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("customization.landing.heading")
    }
}

struct CustomizationLandingShortcuts: View {
    let layout: CustomizationLanding
    var onAction: ((HomeToolbarAction) -> Void)?
    var onNavigate: ((URL) -> Void)?

    var body: some View {
        if !layout.shortcuts.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 8)], spacing: 8) {
                ForEach(Array(layout.shortcuts.enumerated()), id: \.offset) { _, shortcut in
                    if let action = shortcut.action, let onAction {
                        Button { onAction(action) } label: { tile(shortcut) }
                    } else if let url = shortcut.webURL, let onNavigate {
                        Button { onNavigate(url) } label: { tile(shortcut) }
                    } else {
                        tile(shortcut)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func tile(_ shortcut: CustomizationLanding.Shortcut) -> some View {
        VStack(spacing: 6) {
            Image(systemName: shortcut.action?.symbol ?? "link")
                .font(.body.weight(.medium))
                .foregroundStyle(layout.palette.accent)
                .accessibilityHidden(true)
            Text(shortcut.title ?? shortcut.action?.title ?? "")
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
        }
        .foregroundStyle(layout.palette.foreground)
        .padding(.vertical, 10)
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(layout.palette.foreground.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }
}

struct CustomizationLandingPreview: View {
    let layout: CustomizationLanding
    var module: CustomizationModule = .home
    var fillsViewport = false
    var drawsWallpaper = true
    var onArtwork: ((CustomizationHTMLArtwork?) -> Void)? = nil
    var onSnapshot: ((UIImage?) -> Void)? = nil
    @ObservedObject private var wallpapers = WallpaperManager.shared
    @Environment(\.colorScheme) private var colorScheme

    @MainActor
    static func marketScreenshot(_ foreground: UIImage, layout: CustomizationLanding) -> UIImage {
        let size = foreground.size
        guard size.width > 1, size.height > 1 else { return foreground }
        let scale = min(foreground.scale, 2)
        let backdrop = ImageRenderer(content: Group {
            if layout.html?.usesWallpaper == true {
                WallpaperBackground(isAnimating: false, appearanceOverride: WallpaperManager.shared.displayAppearance,
                                    reportsAppearance: false)
            } else {
                layout.palette.background
            }
        }.frame(width: size.width, height: size.height))
        backdrop.scale = scale
        let background = backdrop.uiImage
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let rect = CGRect(origin: .zero, size: size)
            context.cgContext.setFillColor(UIColor(layout.palette.background).cgColor)
            context.cgContext.fill(rect)
            background?.draw(in: rect)
            foreground.draw(in: rect)
        }
    }

    var body: some View {
        if let html = layout.html {
            CustomizationHTMLView(html: html, module: module, fillsViewport: fillsViewport, drawsWallpaper: false,
                                  onArtwork: onArtwork, onSnapshot: onSnapshot)
                .environment(\.colorScheme, html.usesWallpaper
                    ? (wallpapers.isCurrentWallpaperLight ? .light : .dark)
                    : html.landingPreset != nil ? colorScheme : layout.palette.colorScheme)
                .background {
                    if drawsWallpaper && html.usesWallpaper { CustomizationWallpaperBackdrop() }
                }
                .clipped()
        } else if module == .newTab, layout.standardNewTab == true {
            NewTabPageView(previewLayout: layout, onNavigate: { _ in })
                .frame(height: fillsViewport ? nil : 340)
                .background {
                    if drawsWallpaper { CustomizationWallpaperBackdrop() }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("customization.preview.standard-new-tab")
        } else {
            VStack(spacing: 16) {
                CustomizationLandingHeading(layout: layout)
                Label(AppLocalization.string("search_placeholder"), systemImage: "magnifyingglass")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .foregroundStyle(layout.palette.foreground)
                    .background(layout.palette.foreground.opacity(0.12), in: Capsule())
                    .accessibilityHidden(true)
                CustomizationLandingShortcuts(layout: layout)
            }
            .padding(.vertical, 24)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .background(layout.palette.background)
        }
    }
}

struct CustomizationWallpaperBackdrop: View {
    @ObservedObject private var wallpapers = WallpaperManager.shared

    var body: some View {
        WallpaperBackground(appearanceOverride: wallpapers.displayAppearance, reportsAppearance: false)
            .task(id: wallpapers.source) { wallpapers.ensureLoaded() }
    }
}
