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
        List {
            if AppConstants.canonicalLanguageCode(language.currentLanguage).hasPrefix("zh") {
                Section(CustomizationText.text("feedback_qq_group")) {
                    groupCard(Self.qqGroup, valueID: "settings.qq.group", group: "qq",
                              copyTitle: CustomizationText.text("feedback_qq_copy"), copied: copiedQQ,
                              onOpen: openQQGroup, onCopy: copyQQGroup)
                }
            }
            Section {
                groupCard(Self.groupURL.absoluteString, valueID: "settings.telegram.link", group: "telegram",
                          copyTitle: AppLocalization.string("copy_link"), copied: copied, onOpen: openGroup) {
                    UIPasteboard.general.string = Self.groupURL.absoluteString
                    copied = true
                    HapticsManager.selection()
                }
            } header: { Text("Telegram") }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.themeGroupedBg)
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .alert(LanguageManager.shared.localizedString("open_external_failed"), isPresented: $openFailed) {
            Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
        }
        .alert(CustomizationText.text("feedback_qq_open_failed"), isPresented: $qqOpenFailed) {
            Button(AppLocalization.string("done"), role: .cancel) {}
        }
    }

    private func groupCard(_ value: String, valueID: String, group: String, copyTitle: String, copied: Bool,
                           onOpen: @escaping () -> Void, onCopy: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(ToolText.text("feedback_telegram_desc")).foregroundStyle(.secondary)
            Text(value).font(.body.monospaced()).textSelection(.enabled).accessibilityIdentifier(valueID)
            Button(action: onOpen) {
                Label(AppLocalization.string("open_directly"), systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CompactActionButtonStyle(prominent: true))
            .accessibilityIdentifier("settings." + group + ".open")
            Button(action: onCopy) {
                Label(copied ? AppLocalization.string("copied") : copyTitle, systemImage: copied ? "checkmark" : "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CompactActionButtonStyle(prominent: false))
            .accessibilityIdentifier("settings." + group + ".copy")
        }
        .padding(.vertical, 8)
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
