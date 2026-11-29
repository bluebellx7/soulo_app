import SwiftUI
import WebKit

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

@MainActor
final class CustomizationCopyThumbnailRenderer: NSObject, WKNavigationDelegate {
    private let size = CGSize(width: 328, height: 430)
    private var loading: CheckedContinuation<Bool, Never>?
    private var navigation: WKNavigation?
    private lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(CustomizationHTMLAssets(), forURLScheme: CustomizationHTMLAssets.scheme)
        let view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        view.navigationDelegate = self
        view.isOpaque = false
        return view
    }()

    func image(for layout: CustomizationLanding, module: CustomizationModule) async -> UIImage? {
        guard let html = layout.html else {
            let renderer = ImageRenderer(content: CustomizationLandingPreview(layout: layout, module: module, drawsWallpaper: false)
                .frame(width: size.width, height: size.height).background(layout.palette.background))
            renderer.scale = 1
            return renderer.uiImage
        }
        // Produce an offline preview of older copies without running their scripts.
        let charset = "<meta charset=\"utf-8\">"
        let policy = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data: soulo-asset:\">"
        let document = html.document
        let source = document.replacingOccurrences(of: charset, with: charset + policy,
                                                   range: document.range(of: charset))
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.webView.stopLoading()
            self?.finish(false)
        }
        let loaded = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                loading = continuation
                navigation = webView.loadHTMLString(source, baseURL: nil)
                if navigation == nil { finish(false) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.webView.stopLoading()
                self?.finish(false)
            }
        }
        timeout.cancel()
        guard loaded, !Task.isCancelled else { return nil }
        let snapshot = WKSnapshotConfiguration()
        snapshot.snapshotWidth = 150
        guard let image = try? await webView.takeSnapshot(configuration: snapshot) else { return nil }
        return CustomizationLandingPreview.marketScreenshot(image, layout: layout)
    }

    private func finish(_ success: Bool) {
        navigation = nil
        let pending = loading
        loading = nil
        pending?.resume(returning: success)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if navigation == self.navigation { finish(true) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation == self.navigation { finish(false) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation == self.navigation { finish(false) }
    }
}
