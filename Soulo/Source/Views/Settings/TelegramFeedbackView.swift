import SwiftUI

struct TelegramFeedbackView: View {
    private static let groupURL = URL(string: "https://t.me/soulobrowser")!
    private static let appURL = URL(string: "tg://resolve?domain=soulobrowser")!
    private static let qqGroup = "1135682795"
    private static let qqGroupURL = URL(string: "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=\(qqGroup)&card_type=group&source=qrcode")!
    static var title: String { CustomizationText.text("feedback_groups") }
    @ObservedObject private var language = LanguageManager.shared
    @State private var copied = false
    @State private var copiedQQ = false
    @State private var openFailed = false
    @State private var qqOpenFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(ToolText.text("feedback_telegram_desc"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                if AppConstants.canonicalLanguageCode(language.currentLanguage).hasPrefix("zh") {
                    groupCard(CustomizationText.text("feedback_qq_group"), symbol: "person.2.fill",
                              value: Self.qqGroup, valueID: "settings.qq.group", group: "qq",
                              copyTitle: CustomizationText.text("feedback_qq_copy"), copied: copiedQQ,
                              onOpen: openQQGroup, onCopy: copyQQGroup)
                }
                groupCard("Telegram", symbol: "paperplane.fill",
                          value: Self.groupURL.absoluteString, valueID: "settings.telegram.link", group: "telegram",
                          copyTitle: AppLocalization.string("copy_link"), copied: copied, onOpen: openGroup) {
                    UIPasteboard.general.string = Self.groupURL.absoluteString
                    copied = true
                    HapticsManager.selection()
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .background(Color.themeGroupedBg.ignoresSafeArea())
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .alert(LanguageManager.shared.localizedString("open_external_failed"), isPresented: $openFailed) {
            Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
        }
        .alert(CustomizationText.text("feedback_qq_open_failed"), isPresented: $qqOpenFailed) {
            Button(AppLocalization.string("done"), role: .cancel) {}
        }
    }

    private func groupCard(_ title: String, symbol: String, value: String, valueID: String, group: String,
                           copyTitle: String, copied: Bool,
                           onOpen: @escaping () -> Void, onCopy: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.themePrimary)
                    .frame(width: 44, height: 44)
                    .background(Color.themePrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier(valueID)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

                Button(action: onCopy) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(copied ? Color.themePrimary : Color.secondary)
                        .frame(width: 44, height: 44)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? AppLocalization.string("copied") : copyTitle)
                .accessibilityIdentifier("settings." + group + ".copy")
            }
            .padding(16)

            Divider()
                .padding(.horizontal, 16)

            Button(action: onOpen) {
                HStack(spacing: 10) {
                    Text(AppLocalization.string("open_directly"))
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color.themePrimary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings." + group + ".open")
        }
        .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 22))
    }

    private func openGroup() {
        Task { @MainActor in
            if await UIApplication.shared.open(Self.appURL, options: [:]) { return }
            openFailed = !(await UIApplication.shared.open(Self.groupURL, options: [:]))
        }
    }

    private func copyQQGroup() {
        UIPasteboard.general.string = Self.qqGroup
        copiedQQ = true
        HapticsManager.selection()
    }

    private func openQQGroup() {
        Task { @MainActor in
            guard !(await UIApplication.shared.open(Self.qqGroupURL, options: [:])) else { return }
            copyQQGroup()
            qqOpenFailed = true
        }
    }
}
