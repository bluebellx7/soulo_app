import SwiftUI

struct FeedbackView: View {
    private enum Field: Hashable { case content, contact }
    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let lm = LanguageManager.shared

    @State private var content = ""
    @State private var contactInfo = ""
    @State private var isSubmitting = false
    @State private var showSuccess = false
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var feedbackDiagnostics: FeedbackDiagnostics?
    @State private var checkScale: CGFloat = 0.3

    private let subject: String?
    private let title: String?
    private let feedbackType: String

    init(initialType: String = "other", initialContent: String = "", subject: String? = nil, title: String? = nil) {
        self.subject = subject
        self.title = title
        feedbackType = initialType
        _content = State(initialValue: initialContent)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ScrollView {
                    VStack(spacing: 24) {
                        feedbackHeader
                        messageEditor
                        contactField
                        submitButton
                        supportLinks
                    }
                    .frame(maxWidth: 520)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                    .disabled(isSubmitting || showSuccess)
                    .accessibilityHidden(showSuccess)
                }
                .background(Color.themeGroupedBg)

                // Success overlay
                if showSuccess {
                    successOverlay
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .background(ViewWindowReader { window in
                if let window { feedbackDiagnostics = FeedbackDiagnostics.capture(in: window) }
            })
            .interactiveDismissDisabled(isSubmitting)
            .dismissKeyboardOnBackgroundTap()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(lm.localizedString("done")) { focusedField = nil }
                        .accessibilityIdentifier("feedback.keyboard.done")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").fontWeight(.medium) }
                        .accessibilityLabel(lm.localizedString("cancel"))
                        .disabled(isSubmitting)
                }
            }
            .alert(lm.localizedString("feedback_error"), isPresented: $showError) {
                Button(lm.localizedString("done")) {}
            } message: {
                Text(errorMessage)
            }
        }
    }

    private var feedbackHeader: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(Color.themePrimary)
                .frame(width: 66, height: 66)
                .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 22))
                .accessibilityHidden(true)
            VStack(spacing: 7) {
                Text(title ?? lm.localizedString("feedback_title"))
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                if let subject {
                    Text(subject).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text(CustomizationText.text("feedback_form_intro"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var messageEditor: some View {
        VStack(alignment: .leading, spacing: 5) {
            TextEditor(text: $content)
                .focused($focusedField, equals: .content)
                .accessibilityLabel(lm.localizedString("feedback_content"))
                .accessibilityIdentifier("feedback.content")
                .frame(minHeight: 148)
                .scrollContentBackground(.hidden)
                .padding(12)
                .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 18))
                .overlay(alignment: .topLeading) {
                    if content.isEmpty {
                        Text(lm.localizedString("feedback_content"))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 17)
                            .padding(.top, 20)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            if messageLength >= 1800 {
                Text("\(messageLength)/2000")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(messageLength > 2000 ? .red : .secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var contactField: some View {
        VStack(alignment: .leading, spacing: 7) {
            TextField(lm.localizedString("feedback_contact_hint"), text: $contactInfo)
                .focused($focusedField, equals: .contact)
                .submitLabel(.done)
                .onSubmit { focusedField = nil }
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("feedback.contact")
                .padding(14)
                .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 16))
            Text(ToolText.text("feedback_contact_required"))
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private var submitButton: some View {
        VStack(spacing: 10) {
            Button { submitFeedback() } label: {
                HStack(spacing: 9) {
                    if isSubmitting { ProgressView().tint(.white) }
                    else { Image(systemName: "paperplane") }
                    Text(lm.localizedString(isSubmitting ? "feedback_submitting" : "feedback_submit"))
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, minHeight: 46)
                .padding(.horizontal, 16)
                .foregroundStyle(canSubmit ? Color.white : Color.secondary)
                .background(canSubmit ? Color.themePrimary : Color.primary.opacity(0.07), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit || isSubmitting)
            .accessibilityIdentifier("feedback.submit")
            Text(CustomizationText.text("feedback_diagnostics_attached"))
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var supportLinks: some View {
        ViewThatFits {
            HStack(spacing: 20) { telegramLink; supportEmail }
            VStack(spacing: 14) { telegramLink; supportEmail }
        }
        .font(.footnote)
        .tint(Color.themePrimary)
    }

    private var telegramLink: some View {
        Link(destination: URL(string: "https://t.me/soulobrowser")!) {
            Label(ToolText.text("feedback_telegram"), systemImage: "paperplane")
        }
        .accessibilityIdentifier("feedback.telegram")
    }

    private var supportEmail: some View {
        Link("contact@dkluge.com", destination: URL(string: "mailto:contact@dkluge.com")!)
            .appContextMenu {
                Button { UIPasteboard.general.string = "contact@dkluge.com" } label: {
                    Label(ToolText.text("copy"), systemImage: "doc.on.doc")
                }
            }
    }

    private var successOverlay: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            VStack(spacing: 24) {
                Spacer()
                ZStack {
                    Circle().fill(Color.green.opacity(0.1)).frame(width: 120, height: 120)
                    Circle().fill(Color.green.opacity(0.06)).frame(width: 160, height: 160)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 64)).foregroundStyle(.green)
                        .scaleEffect(checkScale)
                        .onAppear {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.6)) { checkScale = 1.0 }
                        }
                }
                VStack(spacing: 10) {
                    Text(lm.localizedString("feedback_success_title"))
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                    Text(lm.localizedString("feedback_success_msg"))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(.horizontal, 40)
                }
                Spacer()
                Button { dismiss() } label: {
                    Text(lm.localizedString("done"))
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: 280).padding(.vertical, 14)
                        .background(Color.green)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .padding(.bottom, 50)
            }
        }
    }

    private var messageLength: Int { content.count + (subject.map { $0.count + 2 } ?? 0) }

    private var canSubmit: Bool {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && messageLength <= 2000 && !contactInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitFeedback() {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSubmit, !isSubmitting else { return }
        focusedField = nil
        isSubmitting = true
        let diagnostics = feedbackDiagnostics ?? FeedbackDiagnostics.capture()
        Task {
            do {
                let message = subject.map { $0 + "\n\n" + trimmed } ?? trimmed
                try await SouloFeedbackService.submit(type: feedbackType, content: message,
                    contactInfo: contactInfo, diagnostics: diagnostics)
                await MainActor.run {
                    isSubmitting = false
                    checkScale = 0.3
                    HapticsManager.success()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { showSuccess = true }
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    errorMessage = error.localizedDescription
                    showError = true
                }
            }
        }
    }

}
