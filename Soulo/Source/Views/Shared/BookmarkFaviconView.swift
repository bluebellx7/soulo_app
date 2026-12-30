import SwiftUI

/// Cached favicon shared across lists; failed requests keep a stable placeholder.
struct BookmarkFaviconView: View {
    let urlString: String
    var size: CGFloat = 32
    var fillsTile = false
    var service: WebsiteFaviconService = .shared
    var title: String = ""
    @State private var loaded: (key: URL, icon: WebsiteFaviconService.Entry)?

    private static let bundledIcons: [String: String] = {
        var icons: [String: String] = [:]
        for platform in PlatformDataStore.defaultPlatforms() where platform.isBuiltIn {
            guard let host = URL(string: platform.homeURL)?.host?.lowercased() else { continue }
            icons[host] = platform.iconName
        }
        return icons
    }()

    var body: some View {
        let key = WebsiteFaviconService.iconURL(for: urlString)
        let icon = loaded?.key == key ? loaded?.icon : key.flatMap {
            fillsTile ? service.quickLinkPreview(for: $0) : service.cachedIcon(for: $0)
        }
        Group {
            if let icon {
                Image(uiImage: icon.image).resizable().scaledToFit()
                    .padding(fillsTile ? 0 : max(1, size * 0.05))
                    .frame(width: size, height: size)
                    .background(backplateColor(icon.backplate))
            } else if fillsTile {
                quickLinkArtwork(host: key?.host)
            } else {
                RoundedRectangle(cornerRadius: size * 0.25)
                    .fill(Color.primary.opacity(0.06))
                    .overlay {
                        Image(systemName: "globe")
                            .font(.system(size: size * 0.5)).foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
        .accessibilityHidden(true)
        .task(id: key) {
            guard let key else { return }
            if let cached = service.cachedIcon(for: key) {
                loaded = (key, cached)
                return
            }
            let result = await service.icon(for: urlString)
            guard !Task.isCancelled, let result else { return }
            loaded = (key, result)
        }
    }

    @ViewBuilder private func quickLinkArtwork(host: String?) -> some View {
        if let host, let name = Self.bundledIcons[host], let image = UIImage(named: name) {
            Image(uiImage: image).resizable().scaledToFit()
                .frame(width: size, height: size)
                .background(Color.white)
        } else {
            // No disk or network dependency, including on first sync or offline.
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let initial = name.first ?? host?.first ?? "•"
            let seed = (host ?? name).utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
            Text(String(initial).uppercased())
                .font(.system(size: size * 0.54, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color(hue: Double(seed) / 360, saturation: 0.55, brightness: 0.64))
        }
    }

    private func backplateColor(_ backplate: WebsiteFaviconService.Backplate) -> Color {
        switch backplate {
        case .automatic: Color.primary.opacity(0.06)
        case .light: Color(red: 0.95, green: 0.96, blue: 0.97)
        case .dark: Color(red: 0.20, green: 0.24, blue: 0.30)
        }
    }
}
