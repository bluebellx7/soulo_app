import SwiftUI

enum BrowsingDisplayExample: String, Identifiable {
    case fullscreen, background, aboveToolbar, platformBar
    var id: String { rawValue }
    @MainActor var title: String {
        switch self {
        case .platformBar: ToolText.text("show_platform_bar")
        case .fullscreen: LanguageManager.shared.localizedString("keep_fullscreen_browsing")
        case .background: ToolText.text("extend_page_background")
        case .aboveToolbar: LanguageManager.shared.localizedString("keep_page_above_toolbar")
        }
    }
    @MainActor var explanation: String {
        switch self {
        case .platformBar: PlatformBarPreferences.hiddenHint
        case .fullscreen: LanguageManager.shared.localizedString("keep_fullscreen_browsing_desc")
        case .background: ToolText.text("extend_page_background_desc")
        case .aboveToolbar: LanguageManager.shared.localizedString("keep_page_above_toolbar_desc")
        }
    }
}

struct BrowsingDisplayGuide: View {
    let example: BrowsingDisplayExample
    @Binding var enabled: Bool
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    illustration(enabled: enabled).frame(maxWidth: .infinity)
                    Text(example.explanation).font(.body)
                    if example == .platformBar {
                        SettingsSubpageLink { BrowserToolbarSettingsView() } label: {
                            Label(LanguageManager.shared.localizedString("toolbar_customize"), systemImage: "square.grid.2x2")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }.accessibilityIdentifier("browsing-guide.customize-toolbar")
                    }
                    let destination = example == .platformBar
                        ? LanguageManager.shared.localizedString("platform_management")
                        : ToolText.text("browsing_display_settings")
                    Text(LanguageManager.shared.localizedString("settings") + " → " + destination)
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(24)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    option(true)
                    option(false)
                }
                .pageActionFooter()
            }
            .navigationTitle(example.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(LanguageManager.shared.localizedString("done")) { dismiss() }
                        .accessibilityIdentifier("browsing-guide.done")
                }
            }
        }
        .accessibilityIdentifier("browsing-guide." + example.id)
    }

    private func option(_ value: Bool) -> some View {
        let selected = enabled == value
        return Button { enabled = value } label: {
            VStack(spacing: 6) {
                illustration(enabled: value)
                    .scaleEffect(0.18)
                    .frame(width: 50, height: 67)
                    .accessibilityHidden(true)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline.weight(.medium))
                    .accessibilityHidden(true)
                Text(LanguageManager.shared.localizedString(value ? "accessibility_enabled" : "accessibility_disabled"))
                    .font(.caption.weight(.medium)).multilineTextAlignment(.center)
            }
            .foregroundStyle(selected ? Color.themePrimary : .secondary)
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(selected ? Color.themePrimary.opacity(0.10) : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.themePrimary.opacity(selected ? 0.65 : 0), lineWidth: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(value ? "browsing-guide.enabled" : "browsing-guide.disabled")
    }

    private func illustration(enabled: Bool) -> some View {
        let extended = example == .background && enabled
        let fullscreen = example == .fullscreen && enabled
        let platformBar = example == .platformBar && enabled
        let aboveToolbar = example == .aboveToolbar && enabled
        let pageControl = Capsule().fill(Color.themePrimary.opacity(0.32)).frame(width: 115, height: 18)
        return ZStack {
            RoundedRectangle(cornerRadius: 28).fill(Color(uiColor: .secondarySystemGroupedBackground))
            if extended {
                LinearGradient(colors: [Color(hex: "293858"), Color(hex: "51547A")], startPoint: .top, endPoint: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: 28))
            }
            VStack(spacing: 10) {
                HStack { Capsule().frame(width: 26, height: 5); Spacer(); Image(systemName: "wifi"); Image(systemName: "battery.100") }
                    .font(.system(size: 10)).foregroundStyle(extended ? .white : .secondary).padding(.horizontal, 13)
                if platformBar {
                    HStack(spacing: 7) {
                        ForEach(0..<3) { index in
                            Capsule().fill(Color.themePrimary.opacity(index == 0 ? 0.38 : 0.14)).frame(height: 15)
                        }
                    }
                }
                VStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 6).fill(Color.themePrimary.opacity(0.26)).frame(height: 40)
                    ForEach(0..<4) { index in
                        HStack {
                            RoundedRectangle(cornerRadius: 3).fill(Color.gray.opacity(0.15)).frame(width: 32, height: 28)
                            VStack(alignment: .leading, spacing: 5) {
                                Capsule().fill(Color.gray.opacity(0.25)).frame(height: 5)
                                Capsule().fill(Color.gray.opacity(0.15)).frame(width: index.isMultiple(of: 2) ? 60 : 90, height: 5)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    if aboveToolbar {
                        pageControl
                    }
                }
                .padding(10).background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 9))
                .overlay(alignment: .bottom) {
                    if example == .aboveToolbar && !enabled {
                        pageControl.offset(y: 15)
                    }
                }
                if !fullscreen {
                    HStack {
                        Image(systemName: example == .platformBar ? "square.grid.2x2" : "house")
                            .foregroundStyle(Color.primary)
                            .padding(5)
                            .background(Color.themePrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                        Spacer(); Capsule().frame(width: 60, height: 5); Spacer(); Image(systemName: "ellipsis")
                    }
                        .font(.system(size: 12)).padding(10).background(.regularMaterial, in: Capsule())
                }
                Capsule().fill(extended ? .white : Color.primary).frame(width: 65, height: 4)
            }.padding(14)
            RoundedRectangle(cornerRadius: 28).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
        }
        .frame(width: 215, height: 370).padding(4).accessibilityHidden(true)
    }
}
