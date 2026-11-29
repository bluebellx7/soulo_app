import SwiftUI
import UIKit

/// Built-in bundled App Icons selectable directly in Settings → Personalization → App Icon.
/// Image import is intentionally removed so switching always uses verified bundled icons.
enum SouloAppIconStyle: String, CaseIterable, Identifiable {
    case soulo
    case dark
    case portrait
    case reading
    case cat
    case spring
    case summer
    case autumn
    case winter

    var id: String { rawValue }

    /// Alternate icon name registered in `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`; nil restores default.
    var systemName: String? {
        switch self {
        case .soulo: nil
        case .dark: "SouloPaper"
        case .portrait: "SouloPortrait"
        case .reading: "SouloPortraitReading"
        case .cat: "SouloPortraitCat"
        case .spring: "SouloPortraitCoffee"
        case .summer: "SouloPortraitExplorer"
        case .autumn: "SouloPortraitMusic"
        case .winter: "SouloPortraitBeret"
        }
    }

    var previewAssetName: String {
        switch self {
        case .soulo: "CustomizationAppIcon"
        case .dark: "AppIconPreview_SouloPaper"
        case .portrait: "AppIconPreview_SouloPortrait"
        case .reading: "AppIconPreview_SouloPortraitReading"
        case .cat: "AppIconPreview_SouloPortraitCat"
        case .spring: "AppIconPreview_SouloPortraitCoffee"
        case .summer: "AppIconPreview_SouloPortraitExplorer"
        case .autumn: "AppIconPreview_SouloPortraitMusic"
        case .winter: "AppIconPreview_SouloPortraitBeret"
        }
    }

    var title: String {
        CustomizationText.text("icon_preset_" + rawValue)
    }

    static func current(for systemName: String?) -> Self {
        allCases.first { $0.systemName == systemName } ?? .soulo
    }
}

struct AppIconSettingsView: View {
    @State private var activeIconName = UIApplication.shared.alternateIconName
    @State private var applyingStyle: SouloAppIconStyle?
    @State private var appliedBannerStyle: SouloAppIconStyle?
    @State private var bannerTask: Task<Void, Never>?
    @State private var error: String?

    private var activeStyle: SouloAppIconStyle {
        SouloAppIconStyle.current(for: activeIconName)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(CustomizationText.text("icon_settings_desc"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 98), spacing: 12)], spacing: 14) {
                    ForEach(SouloAppIconStyle.allCases) { style in
                        let isSelected = activeStyle == style
                        Button {
                            apply(style)
                        } label: {
                            VStack(spacing: 8) {
                                Image(style.previewAssetName)
                                    .resizable()
                                    .interpolation(.high)
                                    .scaledToFill()
                                    .frame(width: 68, height: 68)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .strokeBorder(isSelected ? Color.themePrimary : Color.primary.opacity(0.08),
                                                          lineWidth: isSelected ? 2.5 : 1)
                                    }
                                    .accessibilityHidden(true)
                                Text(style.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isSelected ? Color.themePrimary : .primary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 6)
                            .background(
                                isSelected ? Color.themePrimary.opacity(0.10) : Color.themeCard,
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                            )
                            .overlay(alignment: .topTrailing) {
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.themePrimary)
                                        .padding(8)
                                        .accessibilityHidden(true)
                                } else if applyingStyle == style {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .padding(8)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(applyingStyle != nil)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("app-icon.style." + style.rawValue)
                    }
                }

                if activeStyle != .soulo {
                    Button {
                        apply(.soulo)
                    } label: {
                        Label(CustomizationText.text("icon_restore_default"), systemImage: "arrow.counterclockwise")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(Color.themePrimary)
                    .disabled(applyingStyle != nil)
                    .accessibilityIdentifier("app-icon.restore-default")
                }
            }
            .frame(maxWidth: 620)
            .padding(16)
            .padding(.bottom, 56)
            .frame(maxWidth: .infinity)
        }
        .background(Color.themeGroupedBg.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if let style = appliedBannerStyle {
                HStack(spacing: 10) {
                    Image(style.previewAssetName)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .accessibilityHidden(true)
                    Text(style == .soulo
                         ? CustomizationText.text("restored")
                         : CustomizationText.format("icon_changed_to", style.title))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.subheadline)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("app-icon.notice")
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: appliedBannerStyle)
        .navigationTitle(CustomizationText.text("icon"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { activeIconName = UIApplication.shared.alternateIconName }
        .onDisappear { bannerTask?.cancel() }
        .alert(AppLocalization.string("error"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(AppLocalization.string("done"), role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func apply(_ style: SouloAppIconStyle) {
        guard applyingStyle == nil else { return }
        guard style.systemName != activeIconName else { return }
        let application = UIApplication.shared
        guard application.supportsAlternateIcons else {
            error = CustomizationText.text("icon_change_unavailable")
            return
        }
        bannerTask?.cancel()
        appliedBannerStyle = nil
        applyingStyle = style
        Task { @MainActor in
            defer {
                activeIconName = application.alternateIconName
                applyingStyle = nil
            }
            do {
                try await application.setAlternateIconName(style.systemName)
                appliedBannerStyle = style
                HapticsManager.success()
                bannerTask = Task {
                    try? await Task.sleep(for: .seconds(2.6))
                    guard !Task.isCancelled else { return }
                    appliedBannerStyle = nil
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
