import AuthenticationServices
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

/// Carries an author's submitted work back into its module editor for direct edit-and-resubmit.
struct CustomMarketEditContext: Equatable, Identifiable {
    let workID: String
    let module: MarketModule
    let version: Int
    let status: MarketVersionStatus
    let name: String
    let summary: String
    let authorName: String
    let contentRating: MarketContentRating
    let rejectReason: String?
    let revokedReason: String?
    let initialSource: String
    var recommendation: CustomMarketPublishDraft.Payload? {
        if module == .webExtension,
           let data = initialSource.data(using: .utf8),
           let payload = try? JSONDecoder().decode(MarketPackage.WebExtensionPayload.self, from: data),
           let url = payload.installURL {
            return .extensionLink(url)
        }
        if let url = scriptSourceURL {
            return .recommendedScript(source: initialSource, sourceURL: url)
        }
        return nil
    }
    var scriptSourceURL: String? = nil

    var id: String { "\(workID)#\(version)" }
}

/// Reusable inline Sign in with Apple control that does not clear sibling form state.
struct CustomMarketInlineSignInSection: View {
    @ObservedObject private var session = CustomMarketSession.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var nonce: (raw: String, hashed: String)?
    @State private var error: String?
    var onSignedIn: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(CustomizationText.text("market_sign_in_inline_hint"))
                .font(.footnote)
                .foregroundStyle(.secondary)
            SignInWithAppleButton(.signIn) { request in
                let value = session.makeNonce()
                nonce = value
                request.requestedScopes = [.fullName, .email]
                request.nonce = value.hashed
            } onCompletion: { result in
                handle(result)
            }
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46)
            .accessibilityIdentifier("market.sign-in")
            #if DEBUG
            if let sub = ProcessInfo.processInfo.environment["SOULO_MARKET_TEST_APPLE"], !sub.isEmpty {
                Button("Test sign in") { Task { await signInForTest(sub: sub) } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("market.test-sign-in")
            }
            #endif
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("market.sign-in.error")
            }
        }
    }

    private func handle(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let failure):
            if (failure as? ASAuthorizationError)?.code != .canceled {
                error = CustomizationText.text("market_sign_in_failed")
            }
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let token = String(data: tokenData, encoding: .utf8),
                  let nonce else {
                error = CustomizationText.text("market_sign_in_failed")
                return
            }
            Task { await complete(.init(identityToken: token, rawNonce: nonce.raw, fullName: credential.fullName)) }
        }
    }

    private func complete(_ proof: AppleSignInProof) async {
        do {
            try await session.signIn(with: proof)
            error = nil
            onSignedIn?()
        } catch {
            self.error = (error as? CustomMarketError)?.localizedMessage ?? CustomizationText.text("market_sign_in_failed")
        }
    }

    #if DEBUG
    private func signInForTest(sub: String) async {
        let value = session.makeNonce()
        let claims: [String: Any] = ["sub": sub, "email": "\(sub)@example.com", "email_verified": true, "nonce": value.hashed]
        guard let data = try? JSONSerialization.data(withJSONObject: claims) else { return }
        let token = "soulo-test:" + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        await complete(.init(identityToken: token, rawNonce: value.raw, fullName: nil))
    }
    #endif
}

/// Gate for full-screen account pages such as My Submissions.
struct CustomMarketAccountGate<Content: View>: View {
    @ObservedObject private var session = CustomMarketSession.shared
    @ViewBuilder let content: () -> Content

    var body: some View {
        if session.isSignedIn {
            content()
        } else {
            VStack(spacing: 16) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.themePrimary)
                CustomMarketInlineSignInSection()
                    .frame(maxWidth: 340)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Unified Publish Sheet (used directly from all 6 module editors)

struct CustomMarketPublishDraft: Identifiable {
    let id = UUID()
    let module: MarketModule
    let workID: String?
    let suggestedName: String
    let suggestedSummary: String
    let suggestedAuthor: String
    let suggestedRating: MarketContentRating
    let previewImage: UIImage?
    let payload: Payload

    enum Payload {
        case home(html: String)
        case newTab(html: String)
        case widget(SouloCustomWidgetConfiguration)
        case platforms([MarketPackage.Platform])
        case script(source: String, sites: [String], permissions: [String])
        case webExtension(rawJSON: String, parsed: CustomizationExtensionPackage)
        case extensionLink(String)
        case recommendedScript(source: String, sourceURL: String)

        var recommendationURL: String? {
            switch self {
            case .extensionLink(let link), .recommendedScript(_, let link): link
            default: nil
            }
        }
    }
}

struct CustomMarketPublishSheet: View {
    let draft: CustomMarketPublishDraft
    var replacesPendingVersion: Int? = nil
    var onSubmitted: ((MarketSubmitResult, String, String, String, MarketContentRating) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var session = CustomMarketSession.shared
    @State private var selectedPlatformIndex = 0
    @State private var publishAsNew = false
    @State private var name = ""
    @State private var summary = ""
    @State private var author = UserDefaults.standard.string(forKey: "soulo_custom_market_author") ?? ""
    @State private var contentRating: MarketContentRating = .everyone
    @State private var didInitialize = false
    @State private var sending = false
    @State private var error: String?
    @State private var installURL = ""
    @State private var submittedResult: MarketSubmitResult?
    @State private var previewPhoto: PhotosPickerItem?
    @State private var selectedPreview: UIImage?
    @State private var previewLoading = false
    @State private var previewError = false

    private let api: any CustomMarketAPI = CustomMarketClient(authorizer: CustomMarketSession.shared)
    private var previewImage: UIImage? { selectedPreview ?? draft.previewImage }

    var body: some View {
        NavigationStack {
            Form {
                if let result = submittedResult {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(CustomizationText.text("market_submitted"), systemImage: "checkmark.circle.fill")
                                .font(.headline)
                                .foregroundStyle(.green)
                                .accessibilityIdentifier("market.submit.done")
                            Text("\(name) · v\(result.version)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(CustomizationText.text("market_review_updates"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                    NavigationLink {
                        CustomMarketMySubmissionsView()
                    } label: {
                        Label(CustomizationText.text("market_my_submissions"), systemImage: "paperplane")
                    }
                    .accessibilityIdentifier("market.submit.view-submissions")
                } else {
                    previewSection
                    if case .platforms(let list) = draft.payload, list.count > 1 {
                        Section(CustomizationText.text("market_submit_pick")) {
                            Picker(CustomizationText.text("platform"), selection: $selectedPlatformIndex) {
                                ForEach(Array(list.enumerated()), id: \.offset) { idx, item in
                                    Text(item.name).tag(idx)
                                }
                            }
                            .accessibilityIdentifier("market.submit.platform")
                            if list.indices.contains(selectedPlatformIndex) {
                                Text(list[selectedPlatformIndex].url)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section {
                        TextField(CustomizationText.text("market_field_name"), text: $name)
                            .accessibilityIdentifier("market.submit.name")
                        if draft.payload.recommendationURL != nil {
                            TextField(CustomizationText.text("market_source_link"), text: $installURL)
                                .textContentType(.URL).keyboardType(.URL)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityIdentifier("market.submit.source-link")
                        }
                        TextField(CustomizationText.text("market_field_summary"), text: $summary, axis: .vertical)
                            .lineLimit(1...3)
                            .accessibilityIdentifier("market.submit.summary")
                        TextField(CustomizationText.text("market_field_author"), text: $author)
                            .accessibilityIdentifier("market.submit.author")
                        Picker(CustomizationText.text("market_content_rating"), selection: $contentRating) {
                            ForEach(MarketContentRating.allCases) { rating in
                                Text(rating.title).tag(rating)
                            }
                        }
                        .accessibilityIdentifier("market.submit.rating")
                    } header: {
                        Text(CustomizationText.text("market_publish_info"))
                    } footer: {
                        Text(CustomizationText.text("market_submit_notice"))
                    }

                    if let error {
                        Section {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .accessibilityIdentifier("market.submit.error")
                        }
                    }

                    Section {
                        if session.isSignedIn {
                            Button {
                                Task { await submit() }
                            } label: {
                                HStack {
                                    Spacer()
                                    if sending { ProgressView() }
                                    else { Text(CustomizationText.text(targetWorkID == nil ? "market_submit_button" : "market_resubmit_button")) }
                                    Spacer()
                                }
                                .font(.body.weight(.semibold))
                            }
                            .disabled(!canSubmit)
                            .accessibilityIdentifier("market.submit.send")
                        } else {
                            // Sign in inline without discarding any fields the user already filled!
                            CustomMarketInlineSignInSection {
                                if author.trimmingCharacters(in: .whitespaces).isEmpty {
                                    author = session.displayName
                                }
                            }
                        }
                    } footer: {
                        if session.isSignedIn && !session.displayName.isEmpty {
                            Text(CustomizationText.format("market_signed_in_as", session.displayName))
                        }
                    }
                }
            }
            .navigationTitle(CustomizationText.text(draft.payload.recommendationURL == nil
                ? "market_publish_title" : draft.module == .script ? "market_recommend_script" : "market_recommend_extension"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string(submittedResult == nil ? "cancel" : "done")) { dismiss() }
                        .accessibilityIdentifier("market.publish.close")
                }
            }
            .onAppear {
                guard !didInitialize else { return }
                didInitialize = true
                name = draft.suggestedName
                summary = draft.suggestedSummary
                contentRating = draft.suggestedRating
                installURL = draft.payload.recommendationURL ?? ""
                if !draft.suggestedAuthor.isEmpty { author = draft.suggestedAuthor }
                else if author.isEmpty { author = session.displayName }
            }
            .onCompatibleChange(of: selectedPlatformIndex) { _, idx in
                if case .platforms(let list) = draft.payload, list.indices.contains(idx) {
                    name = list[idx].name
                }
            }
            .task(id: previewPhoto) { await loadPreviewPhoto() }
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        Section(CustomizationText.text("market_preview")) {
            HStack(spacing: 12) {
                Image(systemName: draft.module.symbol)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(Color.themePrimary)
                    .frame(width: 40, height: 40)
                    .background(Color.themePrimary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(draft.module.title).font(.subheadline.weight(.semibold))
                    if let workID = targetWorkID {
                        Text(CustomizationText.text("market_updating_existing") + " · " + workID.prefix(8))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(CustomizationText.text("market_new_work_hint"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if draft.workID != nil {
                Toggle(CustomizationText.text("market_publish_as_new"), isOn: $publishAsNew)
                    .disabled(sending)
                    .accessibilityIdentifier("market.publish.as-new")
            }
            if let image = previewImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 290)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("market.publish.preview-image")
            }
            PhotosPicker(selection: $previewPhoto, matching: .images) {
                Label(CustomizationText.text("market_preview_choose"), systemImage: "photo")
            }
            .disabled(sending || previewLoading)
            .accessibilityIdentifier("market.publish.preview-choose")
            if selectedPreview != nil {
                Button(CustomizationText.text(draft.previewImage == nil ? "market_preview_remove" : "market_preview_automatic")) {
                    previewPhoto = nil
                    selectedPreview = nil
                    previewError = false
                }
                .disabled(sending || previewLoading)
            }
            if previewLoading { ProgressView() }
            if previewError {
                Text(CustomizationText.text("market_preview_unreadable")).font(.footnote).foregroundStyle(.red)
            }
            switch draft.payload {
            case .platforms(let list) where list.indices.contains(selectedPlatformIndex):
                Text(list[selectedPlatformIndex].url)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            case .script(_, let sites, let permissions):
                if !sites.isEmpty {
                    LabeledContent(AppLocalization.string("userscript_access_title"), value: sites.joined(separator: ", "))
                        .font(.caption)
                }
                if !permissions.isEmpty {
                    LabeledContent(AppLocalization.string("userscript_permissions_title"), value: permissions.joined(separator: ", "))
                        .font(.caption)
                }
            case .webExtension(_, let parsed):
                if !parsed.sites.isEmpty {
                    LabeledContent(AppLocalization.string("userscript_access_title"), value: parsed.sites.joined(separator: ", "))
                        .font(.caption)
                }
                if !parsed.permissions.isEmpty {
                    LabeledContent(AppLocalization.string("userscript_permissions_title"), value: parsed.permissions.joined(separator: ", "))
                        .font(.caption)
                }
            default:
                EmptyView()
            }
        }
    }

    private var canSubmit: Bool {
        !sending && !previewLoading
            && name.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
            && !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (draft.payload.recommendationURL == nil || draft.module == .script || !installURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func buildPackage(publicName: String) throws -> MarketPackage {
        let minVersion = CustomMarketConfiguration.appVersion
        switch draft.payload {
        case .home(let html):
            _ = try CustomizationLanding.parse(html, module: .home)
            return MarketPackage(module: .home, minSouloVersion: minVersion, html: html)
        case .newTab(let html):
            _ = try CustomizationLanding.parse(html, module: .newTab)
            return MarketPackage(module: .newTab, minSouloVersion: minVersion, html: html)
        case .widget(let config):
            if let field = config.invalidField { throw CustomizationInputError.field(field) }
            return MarketPackage(minSouloVersion: minVersion, widget: config)
        case .platforms(let list):
            guard list.indices.contains(selectedPlatformIndex) else { throw CustomizationInputError.format }
            var chosen = list[selectedPlatformIndex]
            chosen.name = publicName
            let pkg = MarketPackage(minSouloVersion: minVersion, platform: chosen)
            _ = try CustomMarketInstaller.document(for: pkg)
            return pkg
        case .script(let source, _, _):
            try CustomMarketCodeAudit.auditUserScript(source)
            return MarketPackage(minSouloVersion: minVersion, scriptSource: source)
        case .extensionLink:
            let url = try recommendationURL(required: true)
            guard let url, WebExtensionStoreLinkResolver.canInstall(from: URL(string: url)) else {
                throw CustomizationInputError.field(CustomizationText.text("market_source_link"))
            }
            return MarketPackage(minSouloVersion: minVersion, webExtension: .init(installURL: url))
        case .recommendedScript(let source, _):
            try CustomMarketCodeAudit.auditUserScript(source)
            return MarketPackage(minSouloVersion: minVersion, scriptSource: source,
                                 sourceURL: try recommendationURL(required: false))
        case .webExtension(let rawJSON, let parsed):
            try CustomMarketCodeAudit.auditExtension(parsed)
            let data = Data(CustomizationInput.plainSource(rawJSON).utf8)
            let payload = try JSONDecoder().decode(MarketPackage.WebExtensionPayload.self, from: data)
            return MarketPackage(minSouloVersion: minVersion, webExtension: payload)
        }
    }

    private func recommendationURL(required: Bool) throws -> String? {
        let value = installURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty && !required { return nil }
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.host != nil, url.user == nil, url.password == nil else {
            throw CustomizationInputError.field(CustomizationText.text("market_source_link"))
        }
        return url.absoluteString
    }

    private func loadPreviewPhoto() async {
        guard let item = previewPhoto else { return }
        previewLoading = true
        previewError = false
        defer { if previewPhoto == item { previewLoading = false } }
        let data = try? await item.loadTransferable(type: Data.self)
        guard !Task.isCancelled, previewPhoto == item else { return }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 720]
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            previewError = true
            return
        }
        selectedPreview = UIImage(cgImage: image)
    }

    private func encodePreviewUpload() -> MarketPreviewUpload? {
        guard let image = previewImage else { return nil }
        let maxSide: CGFloat = 720
        let scale = min(1, maxSide / max(image.size.width, image.size.height, 1))
        let targetSize = CGSize(width: max(64, round(image.size.width * scale)),
                                height: max(64, round(image.size.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
            UIColor(red: 0.10, green: 0.17, blue: 0.26, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            let imageSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (targetSize.width - imageSize.width) / 2, y: (targetSize.height - imageSize.height) / 2,
                                  width: imageSize.width, height: imageSize.height))
        }
        for quality in [0.80, 0.65, 0.45] {
            if let jpeg = rendered.jpegData(compressionQuality: quality), jpeg.count <= 195 * 1024 {
                return MarketPreviewUpload(mimeType: "image/jpeg", dataBase64: jpeg.base64EncodedString())
            }
        }
        return nil
    }

    private var targetWorkID: String? { publishAsNew ? nil : draft.workID }

    private func submit() async {
        sending = true
        defer { sending = false }
        let publicName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let pkg = try buildPackage(publicName: publicName)
            let preview = encodePreviewUpload()
            let submission = MarketSubmission(
                workId: targetWorkID,
                replacesPendingVersion: targetWorkID == nil ? nil : replacesPendingVersion,
                name: publicName,
                summary: trimmedSummary,
                authorName: trimmedAuthor,
                contentRating: contentRating,
                previewImage: preview,
                package: pkg
            )
            let result = try await api.submit(submission)
            UserDefaults.standard.set(trimmedAuthor, forKey: "soulo_custom_market_author")
            CustomMarketSubmissionLinkStore.shared.record(.init(
                workID: result.workId,
                module: draft.module,
                name: publicName,
                summary: trimmedSummary,
                authorName: trimmedAuthor,
                contentRating: contentRating,
                latestVersion: result.version,
                status: .pending,
                rejectReason: nil,
                revokedReason: nil,
                updatedAt: Date()
            ))
            error = nil
            submittedResult = result
            HapticsManager.success()
            onSubmitted?(result, publicName, trimmedSummary, trimmedAuthor, contentRating)
        } catch {
            self.error = (error as? CustomMarketError)?.localizedMessage ?? error.localizedDescription
        }
    }
}

// MARK: - My submissions

@MainActor
final class CustomMarketSubmissionsModel: ObservableObject {
    enum Phase: Equatable { case loading, ready, failed(String) }
    @Published private(set) var works: [MarketMyWork] = []
    @Published private(set) var phase = Phase.loading
    @Published var error: String?
    @Published var loadingWorkID: String?
    private let api: any CustomMarketAPI

    init(api: any CustomMarketAPI = CustomMarketClient(authorizer: CustomMarketSession.shared)) { self.api = api }

    func reload() async {
        let account = CustomMarketSession.shared.accountGeneration
        do {
            let loaded = try await api.mySubmissions()
            guard !Task.isCancelled, account == CustomMarketSession.shared.accountGeneration else { return }
            works = loaded
            CustomMarketSubmissionLinkStore.shared.sync(from: loaded)
            phase = .ready
        } catch is CancellationError {
        } catch {
            phase = .failed((error as? CustomMarketError)?.localizedMessage ?? CustomizationText.text("market_error"))
        }
    }

    func withdraw(_ work: MarketMyWork, version: Int) async {
        do {
            try await api.withdraw(workID: work.workId, version: version)
            error = nil
            await reload()
        } catch {
            self.error = (error as? CustomMarketError)?.localizedMessage ?? CustomizationText.text("market_error")
        }
    }

    func loadEditContext(for work: MarketMyWork) async -> CustomMarketEditContext? {
        guard let latest = work.latest else { return nil }
        loadingWorkID = work.workId
        defer { loadingWorkID = nil }
        do {
            let pkg = try await api.package(workID: work.workId, version: latest.version)
            guard let source = pkg.editorSourceText() else {
                error = CustomizationText.text("market_error")
                return nil
            }
            error = nil
            return CustomMarketEditContext(
                workID: work.workId,
                module: work.module,
                version: latest.version,
                status: latest.status,
                name: latest.name,
                summary: latest.summary ?? "",
                authorName: latest.authorName ?? "",
                contentRating: latest.contentRating ?? .everyone,
                rejectReason: latest.rejectReason,
                revokedReason: latest.revokedReason,
                initialSource: source,
                scriptSourceURL: pkg.script?.sourceURL
            )
        } catch {
            self.error = (error as? CustomMarketError)?.localizedMessage ?? CustomizationText.text("market_error")
            return nil
        }
    }
}

struct CustomMarketMySubmissionsView: View {
    var body: some View {
        CustomMarketAccountGate { SubmissionsList() }
            .navigationTitle(CustomizationText.text("market_my_submissions"))
            .navigationBarTitleDisplayMode(.inline)
    }

    private struct SubmissionsList: View {
        @StateObject private var model = CustomMarketSubmissionsModel()
        @ObservedObject private var session = CustomMarketSession.shared
        @Environment(\.scenePhase) private var scenePhase
        @State private var editTarget: CustomMarketEditContext?
        @State private var editRecommendation: CustomMarketEditContext?

        var body: some View {
            List {
                switch model.phase {
                case .loading: ProgressView()
                case .failed(let message):
                    Text(message).foregroundStyle(.secondary)
                    Button(CustomizationText.text("market_retry")) { Task { await model.reload() } }
                case .ready:
                    if model.works.isEmpty {
                        Text(CustomizationText.text("market_no_submissions")).foregroundStyle(.secondary)
                    }
                    let returned = model.works.filter { $0.latest?.status == .rejected }
                    if !returned.isEmpty {
                        Label(CustomizationText.format("market_returned_count", String(returned.count)),
                              systemImage: "exclamationmark.bubble")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("market.submissions.returned")
                    }
                    ForEach(returned) { work in section(work) }
                    ForEach(model.works.filter { $0.latest?.status != .rejected }) { work in section(work) }
                }
                if let error = model.error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                Section {
                    Button(CustomizationText.text("market_sign_out"), role: .destructive) { session.signOut() }
                        .accessibilityIdentifier("market.sign-out")
                } footer: {
                    if !session.displayName.isEmpty { Text(session.displayName) }
                }
            }
            .task(id: scenePhase) { if scenePhase == .active { await model.reload() } }
            .refreshable { await model.reload() }
            .accessibilityIdentifier("market.submissions.list")
            .compatibleNavigationDestination(item: $editTarget) { context in
                CustomizationEditorView(module: context.module.customizationModule, marketEditContext: context)
            }
            .sheet(item: $editRecommendation, onDismiss: { Task { await model.reload() } }) { context in
                if let payload = context.recommendation {
                    CustomMarketPublishSheet(draft: .init(
                        module: context.module, workID: context.workID, suggestedName: context.name,
                        suggestedSummary: context.summary, suggestedAuthor: context.authorName,
                        suggestedRating: context.contentRating, previewImage: nil, payload: payload
                    ), replacesPendingVersion: context.status == .pending ? context.version : nil)
                }
            }
        }

        private func section(_ work: MarketMyWork) -> some View {
            Section {
                ForEach(work.versions) { version in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: work.module.symbol)
                                .font(.caption)
                                .foregroundStyle(Color.themePrimary)
                            Text("v\(version.version) · \(version.name)")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Text(CustomMarketStatusText.label(version.status))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(CustomMarketStatusText.color(version.status))
                                .accessibilityIdentifier("market.status.\(work.workId).\(version.version)")
                        }
                        if let reason = version.rejectReason, version.status == .rejected {
                            Text(CustomizationText.format("market_reason", reason))
                                .font(.footnote).foregroundStyle(.red)
                        }
                        if let reason = version.revokedReason, version.status == .revoked {
                            Text(CustomizationText.format("market_reason", reason))
                                .font(.footnote).foregroundStyle(.red)
                        }
                        if version.status == .pending {
                            Button(CustomizationText.text("market_withdraw")) {
                                Task { await model.withdraw(work, version: version.version) }
                            }
                            .font(.footnote)
                            .accessibilityIdentifier("market.withdraw.\(work.workId).\(version.version)")
                        }
                    }
                }
                if let latest = work.latest {
                    Button {
                        Task {
                            if let context = await model.loadEditContext(for: work) {
                                if context.recommendation != nil { editRecommendation = context }
                                else { editTarget = context }
                            }
                        }
                    } label: {
                        HStack {
                            Label(
                                CustomizationText.text(
                                    [.pending, .rejected].contains(latest.status) ? "market_edit_resubmit" : "market_new_version"
                                ),
                                systemImage: "square.and.pencil"
                            )
                            Spacer()
                            if model.loadingWorkID == work.workId { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(model.loadingWorkID != nil)
                    .accessibilityIdentifier("market.new-version.\(work.workId)")
                }
            } header: {
                Text(work.module.title)
            }
        }
    }
}

enum CustomMarketStatusText {
    static func label(_ status: MarketVersionStatus) -> String {
        CustomizationText.text("market_status_" + status.rawValue)
    }

    static func color(_ status: MarketVersionStatus) -> Color {
        switch status {
        case .approved: .green
        case .pending: .orange
        case .rejected, .revoked: .red
        default: .secondary
        }
    }
}

struct MarketWebLoginRequest: Identifiable {
    let ticket: String
    var id: String { ticket }
}

struct MarketWebLoginSheet: View {
    let ticket: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var session = CustomMarketSession.shared
    @State private var request: CustomMarketClient.BrowserLogin?
    @State private var error: String?
    @State private var approving = false
    @State private var approved = false

    private var client: CustomMarketClient { CustomMarketClient(authorizer: session) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(CustomizationText.text(approved ? "market_web_login_approved" : "market_web_login_title"),
                          systemImage: approved ? "checkmark.circle.fill" : "laptopcomputer")
                        .font(.title2.weight(.semibold))
                    if approved {
                        Text(CustomizationText.text("market_web_login_return")).foregroundStyle(.secondary)
                    } else {
                        Text(CustomizationText.text("market_web_login_compare")).foregroundStyle(.secondary)
                        if !session.isSignedIn {
                            CustomMarketInlineSignInSection()
                        } else if let request {
                            Text(request.code)
                                .font(.system(size: 40, weight: .semibold, design: .monospaced))
                                .contentTransition(.identity)
                                .accessibilityIdentifier("market.web-login.code")
                            if !session.displayName.isEmpty {
                                Label(session.displayName, systemImage: "person.crop.circle")
                                    .font(.subheadline)
                            }
                            Button { Task { await approve() } } label: {
                                Text(CustomizationText.text("market_web_login_confirm"))
                                    .frame(maxWidth: .infinity, minHeight: 32)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(approving)
                            .accessibilityIdentifier("market.web-login.approve")
                        } else if error == nil {
                            ProgressView()
                        }
                    }
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: 430, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LanguageManager.shared.localizedString(approved ? "done" : "cancel")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task(id: session.accountGeneration) { await load() }
    }

    private func load() async {
        guard !approved else { return }
        request = nil
        error = nil
        guard session.isSignedIn else { return }
        do { request = try await client.inspectBrowserLogin(ticket: ticket) }
        catch is CancellationError {}
        catch { self.error = message(for: error) }
    }

    private func approve() async {
        guard !approving, let request else { return }
        guard request.expiresAt > Date().timeIntervalSince1970 * 1000 else {
            self.request = nil
            error = CustomizationText.text("market_web_login_expired")
            return
        }
        approving = true
        error = nil
        defer { approving = false }
        do {
            try await client.approveBrowserLogin(ticket: ticket)
            approved = true
        } catch { self.error = message(for: error) }
    }

    private func message(for error: Error) -> String {
        if case CustomMarketError.api(410, _, _, _) = error {
            return CustomizationText.text("market_web_login_expired")
        }
        return CustomizationText.text("market_web_login_failed")
    }
}
