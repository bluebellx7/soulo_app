import SwiftUI

struct ClipboardPromptView: View {
    var onSearch: () -> Void
    var onOpenSettings: () -> Void

    @EnvironmentObject var searchVM: SearchViewModel
    @EnvironmentObject var languageManager: LanguageManager
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var offset: CGFloat = -100
    @State private var opacity: Double = 0

    var body: some View {
        VStack {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    notice.fixedSize()
                    Spacer(minLength: 8)
                    settingsButton
                    searchButton
                    dismissButton
                }
                stackedBanner
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: 420)
            .glassCard(cornerRadius: 18)
            .padding(.horizontal, 16)
            .padding(.top, 60)
            .offset(y: offset)
            .opacity(opacity)

            Spacer()
        }
        .task(id: searchVM.clipboardContent) {
            AppAccessibility.announce(languageManager.localizedString("clipboard_detected"))
            withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.8)) {
                offset = 0
                opacity = 1
            }
            guard !voiceOverEnabled else { return }
            do {
                try await Task.sleep(for: .seconds(8))
                try Task.checkCancellation()
                guard !searchVM.isReadingClipboard else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) {
                    offset = -100
                    opacity = 0
                }
                try await Task.sleep(for: .milliseconds(300))
                try Task.checkCancellation()
                searchVM.dismissClipboard()
            } catch {
                // Disappearance or new clipboard content cancels this timer.
            }
        }
    }

    private var stackedBanner: some View {
        let actionLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                notice.fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                dismissButton
            }
            actionLayout {
                settingsButton
                searchButton
            }
            .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
        }
    }

    private var notice: some View {
        Text(languageManager.localizedString("clipboard_detected"))
            .font(.subheadline.weight(.semibold))
            .accessibilityIdentifier("clipboard.notice")
    }

    private var settingsButton: some View {
        Button(action: onOpenSettings) {
            Label(languageManager.localizedString("settings"), systemImage: "gearshape")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 6)
                .frame(minWidth: AppControlMetrics.minimumHitSize, minHeight: AppControlMetrics.minimumHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(HomePressButtonStyle())
        .accessibilityHint(languageManager.localizedString("clipboard_prompt"))
        .accessibilityIdentifier("clipboard.settings")
    }

    private var searchButton: some View {
        Button {
            searchVM.searchFromClipboard(onSearch: onSearch)
        } label: {
            Text(languageManager.localizedString("search"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.themePrimary.opacity(0.16), in: Capsule())
                .frame(minWidth: AppControlMetrics.minimumHitSize, minHeight: AppControlMetrics.minimumHitSize)
                .contentShape(Rectangle())
        }
        .opacity(searchVM.isReadingClipboard ? 0.5 : 1)
        .buttonStyle(HomePressButtonStyle())
        .disabled(searchVM.isReadingClipboard)
        .accessibilityHint(languageManager.localizedString("clipboard_tap_to_search"))
        .accessibilityIdentifier("clipboard.search")
    }

    private var dismissButton: some View {
        Button {
            searchVM.dismissClipboard()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: AppControlMetrics.minimumHitSize, height: AppControlMetrics.minimumHitSize)
                .background {
                    Circle().fill(Color(uiColor: .tertiarySystemFill)).frame(width: 26, height: 26)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(HomePressButtonStyle())
        .accessibilityLabel(ToolText.text("close"))
        .accessibilityIdentifier("clipboard.dismiss")
    }
}
