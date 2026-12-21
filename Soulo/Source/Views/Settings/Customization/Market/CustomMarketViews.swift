import SwiftUI

// MARK: - Work detail & native install confirmation (all 6 modules)

@MainActor
final class CustomMarketWorkModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case loaded(MarketWorkDetail)
        case unavailable
        case revoked(String?)
        case failed(String)
    }
    @Published private(set) var phase = Phase.loading
    private let api: any CustomMarketAPI
    private var currentRequest: UUID?

    init(api: any CustomMarketAPI = CustomMarketClient()) { self.api = api }

    func load(_ id: String) async {
        let request = UUID()
        currentRequest = request
        phase = .loading
        do {
            let work = try await api.work(id: id)
            guard currentRequest == request, !Task.isCancelled else { return }
            try CustomMarketInstaller.verifyIntegrity(of: work)
            phase = .loaded(work)
        } catch is CancellationError {
        } catch CustomMarketError.revoked(let reason) {
            guard currentRequest == request, !Task.isCancelled else { return }
            if let installed = CustomMarketInstallStore.shared[id] {
                let query = MarketStatusCheckItem(workId: id, version: installed.version)
                if let status = try? await api.checkStatuses([query]).first, status.revoked {
                    CustomMarketInstaller().applyRevocation(workID: id, version: status.version, reason: status.revokedReason)
                }
            }
            guard currentRequest == request, !Task.isCancelled else { return }
            phase = .revoked(reason)
        } catch CustomMarketError.integrityMismatch {
            phase = .failed(CustomizationText.text("market_integrity_failed"))
        } catch let error as CustomMarketError {
            guard currentRequest == request, !Task.isCancelled else { return }
            phase = error.isNotFound ? .unavailable : .failed(error.localizedMessage)
        } catch {
            guard currentRequest == request, !Task.isCancelled else { return }
            phase = .failed(CustomizationText.text("market_error"))
        }
    }
}

struct CustomMarketWorkDetailView: View {
    let workID: String
    var onApplied: ((MarketWorkDetail) -> Void)? = nil
    @StateObject private var model = CustomMarketWorkModel()
    @ObservedObject private var platforms = PlatformDataStore.shared
    @ObservedObject private var library = CustomizationLibrary.shared
    @ObservedObject private var installStore = CustomMarketInstallStore.shared
    @ObservedObject private var blockedStore = CustomMarketBlockedAuthorStore.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var scope: SearchGroupScope = .region(.international)
    @State private var widgetSize = CustomWidgetPreviewSize.small
    @State private var busy = false
    @State private var message: String?
    @State private var error: String?
    @State private var asksToViewInstalled = false
    @State private var opensAfterPrompt = false
    @State private var extensionInstalled = false
    @State private var showsInstalledWork = false
    @State private var extensionReview: WebExtensionInstallPreview?
    @State private var scriptAccessReview: UserScriptUpdatePreview?
    @State private var showsReport = false
    @State private var reportCategory: MarketReportCategory = .inappropriate
    @State private var reportDetail = ""
    @State private var reportContact = ""
    @State private var reportFeedback: String?
    @State private var sendingReport = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch model.phase {
                case .loading:
                    HStack { ProgressView(); Text(CustomizationText.text("market_loading")).foregroundStyle(.secondary) }
                case .unavailable:
                    Label(CustomizationText.text("market_unavailable"), systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary).accessibilityIdentifier("market.work.unavailable")
                case .revoked(let reason):
                    VStack(alignment: .leading, spacing: 8) {
                        Label(CustomizationText.text("market_revoked"), systemImage: "xmark.shield.fill")
                            .font(.headline)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("market.work.revoked")
                        if let reason, !reason.isEmpty {
                            Text(CustomizationText.format("market_reason", reason))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 16))
                case .failed(let text):
                    Text(text).foregroundStyle(.secondary)
                    Button(CustomizationText.text("market_retry")) { Task { await model.load(workID) } }
                        .accessibilityIdentifier("market.retry")
                case .loaded(let work):
                    detail(work)
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if case .loaded(let work) = model.phase {
                installFooter(work)
            }
        }
        .background(Color.themeGroupedBg.ignoresSafeArea())
        .navigationTitle(CustomizationText.text("market_title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if case .loaded(let work) = model.phase {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { showsReport = true } label: {
                            Label(CustomizationText.text("market_report"), systemImage: "flag")
                        }
                        .accessibilityIdentifier("market.work.report")
                        if let authorRef = work.authorRef {
                            let isBlocked = blockedStore.isBlocked(authorRef)
                            Button(role: isBlocked ? nil : .destructive) {
                                Task { await toggleBlock(work: work, authorRef: authorRef, currentlyBlocked: isBlocked) }
                            } label: {
                                Label(CustomizationText.text(isBlocked ? "market_unblock_author" : "market_block_author"),
                                      systemImage: isBlocked ? "person.crop.circle.badge.checkmark" : "hand.raised")
                            }
                            .accessibilityIdentifier("market.work.block-author")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("market.work.more")
                }
            }
        }
        .task(id: workID) { await model.load(workID) }
        .sheet(item: $scriptAccessReview) { preview in
            if case .loaded(let work) = model.phase {
                UserScriptUpdateReviewView(preview: preview) { record in
                    CustomMarketInstaller(platforms: platforms, library: library, records: installStore)
                        .recordScriptInstalled(work, record: record)
                    message = CustomizationText.text("applied")
                    error = nil
                }
            }
        }
        .sheet(item: $extensionReview, onDismiss: {
            if extensionInstalled {
                extensionInstalled = false
                asksToViewInstalled = true
            }
        }) { preview in
            if case .loaded(let work) = model.phase {
                WebExtensionReviewView(preview: preview, pinsInstallAction: true) { record in
                    CustomMarketInstaller(platforms: platforms, library: library, records: installStore)
                        .recordExtensionInstalled(work, record: record)
                    extensionInstalled = true
                    message = CustomizationText.text("installed")
                    error = nil
                    HapticsManager.success()
                }
            }
        }
        .sheet(isPresented: $showsReport) {
            if case .loaded(let work) = model.phase {
                reportSheet(work)
            }
        }
        .sheet(isPresented: $asksToViewInstalled, onDismiss: {
            if opensAfterPrompt {
                opensAfterPrompt = false
                if case .loaded(let work) = model.phase { viewInstalled(work) }
            }
        }) {
            if case .loaded(let work) = model.phase {
                installedPrompt(work)
                    .presentationDetents([.height(238), .medium])
                    .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $showsInstalledWork) {
            if case .loaded(let work) = model.phase {
                NavigationStack {
                    installedDestination(work)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(AppLocalization.string("done")) { showsInstalledWork = false }
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private func detail(_ work: MarketWorkDetail) -> some View {
        let installer = CustomMarketInstaller(platforms: platforms, library: library, records: installStore)
        let state = installer.state(for: work)
        let compatible = CustomMarketConfiguration.isVersion(CustomMarketConfiguration.appVersion, atLeast: work.minSouloVersion)
        let isAuthorBlocked = blockedStore.isBlocked(work.authorRef)

        HStack(alignment: .top, spacing: 12) {
            if work.module == .platform, let homeURL = work.package.platform?.homeURL {
                BookmarkFaviconView(urlString: homeURL, size: 46)
            } else {
                Image(systemName: work.module.symbol)
                    .font(.title2.weight(.medium))
                    .foregroundStyle(Color.themePrimary)
                    .frame(width: 46, height: 46)
                    .background(Color.themePrimary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(work.name).font(.title3.weight(.semibold)).accessibilityIdentifier("market.work.name")
                Text(CustomizationText.format("market_by", work.authorName)).font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    pill(work.module.title, color: Color.themePrimary)
                    pill("v\(work.version)", color: .secondary)
                    pill(work.contentRating.title, color: work.contentRating == .teen ? .orange : .secondary)
                }
            }
        }

        if isAuthorBlocked {
            Label(CustomizationText.text("market_author_blocked_warning"), systemImage: "hand.raised.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.orange)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        }

        if !work.summary.isEmpty {
            Text(work.summary).font(.body)
        }

        modulePreviewCard(work)
        permissionsCard(work)

        if !compatible {
            VStack(alignment: .leading, spacing: 8) {
                Label(CustomizationText.format("market_requires", work.minSouloVersion), systemImage: "arrow.up.circle")
                    .font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("market.work.requires")
                Text(CustomizationText.text("market_update_required")).font(.footnote).foregroundStyle(.secondary)
                Button(CustomizationText.text("market_open_app_store")) {
                    openURL(CustomMarketConfiguration.appStoreURL)
                }
                .buttonStyle(.bordered)
            }
        }

        if work.module == .platform, case .notInstalled = state, compatible {
            destinationPicker
        }
        if case .updateAvailable(let old) = state, compatible, work.module == .platform {
            Text(CustomizationText.format("market_update_note", "v\(old)")).font(.footnote).foregroundStyle(.secondary)
        }
        if let message {
            Label(message, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityIdentifier("market.work.message")
        }
    }

    private func installFooter(_ work: MarketWorkDetail) -> some View {
        let installer = CustomMarketInstaller(platforms: platforms, library: library, records: installStore)
        let compatible = CustomMarketConfiguration.isVersion(CustomMarketConfiguration.appVersion, atLeast: work.minSouloVersion)
        return VStack(spacing: 7) {
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("market.work.error")
            }
            actionButton(work, state: installer.state(for: work), compatible: compatible, installer: installer)
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private func installedPrompt(_ work: MarketWorkDetail) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(Color.themePrimary)
                .accessibilityHidden(true)
            Text(CustomizationText.text("market_view_install_title"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(work.name).font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(2).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button { asksToViewInstalled = false } label: {
                    Text(CustomizationText.text("market_view_later"))
                        .frame(maxWidth: .infinity, minHeight: 27)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("market.work.view-later")
                Button {
                    opensAfterPrompt = true
                    asksToViewInstalled = false
                } label: {
                    Text(CustomizationText.text("market_view_now"))
                        .frame(maxWidth: .infinity, minHeight: 27)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("market.work.view-now")
            }
            .font(.subheadline.weight(.semibold))
            .padding(.top, 8)
        }
        .padding(20)
        .frame(maxWidth: 440, maxHeight: .infinity)
        .tint(Color.themePrimary)
    }

    private func viewInstalled(_ work: MarketWorkDetail) {
        switch work.module {
        case .home, .newTab:
            dismiss()
            NotificationCenter.default.post(name: .customMarketLandingRequested, object: work.module)
        default:
            showsInstalledWork = true
        }
    }

    @ViewBuilder
    private func installedDestination(_ work: MarketWorkDetail) -> some View {
        switch work.module {
        case .widget:
            ScrollView { modulePreviewCard(work).padding(16) }
                .background(Color.themeGroupedBg)
                .navigationTitle(work.name)
                .navigationBarTitleDisplayMode(.inline)
        case .platform:
            PlatformManagementView()
        case .script:
            if let id = installStore[work.id]?.scriptID,
               let script = BrowserExtensionService.shared.userScript(id: id) {
                UserScriptEditorView(script: script)
            }
        case .webExtension:
            if let id = installStore[work.id]?.extensionID {
                WebExtensionManagementView(id: id)
            }
        case .home, .newTab:
            EmptyView()
        }
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private func modulePreviewCard(_ work: MarketWorkDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(CustomizationText.text("market_preview")).font(.subheadline.weight(.semibold))

            switch work.module {
            case .platform:
                if let p = work.package.platform {
                    Text(p.url).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    PlatformTrialSearch(template: p.url).id(p.url)
                }
            case .home, .newTab:
                if let html = (work.module == .home ? work.package.home?.html : work.package.newTab?.html),
                   let layout = try? CustomizationLanding.parse(html, module: work.module.customizationModule) {
                    CustomizationLandingPreview(layout: layout, module: work.module.customizationModule)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                } else if let previewURL = CustomMarketClient.previewURL(for: work.previewImageUrl) {
                    AsyncImage(url: previewURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 260)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
            case .widget:
                if let config = work.package.widget {
                    VStack(spacing: 10) {
                        SouloCustomWidgetContent(configuration: config, isWide: widgetSize != .small, isLarge: widgetSize == .large)
                            .padding(14)
                            .frame(maxWidth: widgetSize != .small ? 320 : 156)
                            .frame(height: widgetSize == .large ? 320 : 156)
                            .background {
                                SouloCustomWidgetBackground(palette: config.palette,
                                    wallpaper: SouloWidgetWallpaper.load().flatMap(UIImage.init(data:)),
                                    customColor: SouloCustomWidgetConfiguration.Colors.color(config.colors?.background))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 24))
                        Picker(CustomizationText.text("widget_size"), selection: $widgetSize) {
                            Text(CustomizationText.text("widget_small")).tag(CustomWidgetPreviewSize.small)
                            Text(CustomizationText.text("widget_medium")).tag(CustomWidgetPreviewSize.medium)
                            Label("4 × 4", systemImage: "square.grid.3x3").tag(CustomWidgetPreviewSize.large)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 220)
                    }
                    .frame(maxWidth: .infinity)
                }
            case .script:
                if let raw = work.package.script?.sourceURL, let origin = URL(string: raw) {
                    Link(destination: origin) {
                        Label(origin.host ?? raw, systemImage: "arrow.up.right.square")
                    }
                }
                if let source = work.package.script?.source {
                    DisclosureGroup(CustomizationText.text("market_view_source")) {
                        ScrollView(.horizontal) {
                            Text(source)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(maxHeight: 200)
                    }
                    .font(.footnote.weight(.medium))
                }
            case .webExtension:
                if let text = work.package.webExtension?.installURL, let reference = URL(string: text) {
                    Link(destination: reference) {
                        Label(reference.host ?? text, systemImage: "arrow.up.right.square")
                    }
                } else if let files = work.package.webExtension?.files {
                    let fileNames = files.keys.sorted()
                    Text(CustomizationText.format("market_ext_files_count", "\(fileNames.count)"))
                        .font(.caption).foregroundStyle(.secondary)
                    DisclosureGroup(CustomizationText.text("market_view_files")) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(fileNames, id: \.self) { file in
                                Text(file).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.footnote.weight(.medium))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 16))
    }

    private func permissionsCard(_ work: MarketWorkDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CustomizationText.text("market_permissions_title")).font(.subheadline.weight(.semibold))
            if work.hasScript {
                Label(CustomizationText.text("market_script_warning"), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if work.package.webExtension?.installURL != nil {
                Text(CustomizationText.text("market_store_permissions"))
                    .font(.footnote).foregroundStyle(.secondary)
            } else if work.permissions.isEmpty && work.sites.isEmpty {
                Text(CustomizationText.text("market_no_extra_permissions"))
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                if !work.permissions.isEmpty {
                    Text(AppLocalization.string("userscript_permissions_title")).font(.caption.weight(.semibold))
                    Text(work.permissions.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary)
                }
                if !work.sites.isEmpty {
                    Text(AppLocalization.string("userscript_access_title")).font(.caption.weight(.semibold))
                    Text(work.sites.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let sha = work.packageSha256, !sha.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text(CustomizationText.text("market_integrity_verified") + " · " + sha.prefix(12))
                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 16))
    }

    private var destinationPicker: some View {
        Picker(CustomizationText.text("destination"), selection: $scope) {
            ForEach(PlatformRegion.allCases) { region in
                Text(platforms.regionDisplayName(for: region)).tag(SearchGroupScope.region(region))
            }
            ForEach(platforms.customGroups) { group in Text(group.name).tag(SearchGroupScope.custom(group.id)) }
        }
        .pickerStyle(.menu)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("market.work.destination")
    }

    @ViewBuilder
    private func actionButton(_ work: MarketWorkDetail, state: CustomMarketInstallState, compatible: Bool,
                              installer: CustomMarketInstaller) -> some View {
        switch state {
        case .installed(let version):
            Button { viewInstalled(work) } label: {
                Label(CustomizationText.format("market_installed_version", "v\(version)"), systemImage: "checkmark.circle")
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.bordered)
            .accessibilityHint(CustomizationText.text("market_view_now"))
            .accessibilityIdentifier("market.work.installed")
        case .revoked(_, let reason):
            Label(reason.map { CustomizationText.format("market_revoked_reason", $0) } ?? CustomizationText.text("market_revoked"),
                  systemImage: "xmark.shield")
                .font(.footnote.weight(.medium)).foregroundStyle(.red)
                .accessibilityIdentifier("market.work.revoked")
        case .notInstalled, .updateAvailable:
            Button {
                Task { await performInstall(work, installer: installer) }
            } label: {
                Group {
                    if busy { ProgressView() }
                    else { Text(CustomizationText.text(state == .notInstalled ? "market_install" : "market_update")) }
                }
                .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!compatible || busy)
            .accessibilityIdentifier("market.work.install")
        }
    }

    private func performInstall(_ work: MarketWorkDetail, installer: CustomMarketInstaller) async {
        busy = true
        defer { busy = false }
        do {
            if let onApplied {
                try installer.applyInstalledWork(work, into: scope)
                onApplied(work)
                HapticsManager.success()
                return
            }
            if let preview = try installer.scriptUpdatePreview(for: work), preview.needsNewAccess {
                scriptAccessReview = preview
                return
            }
            let outcome = try await installer.installAsync(work, into: scope)
            if outcome == .requiresExtensionReview {
                extensionReview = try await installer.prepareExtensionPreview(for: work)
                return
            }
            error = nil
            switch outcome {
            case .updated:
                message = CustomizationText.text(work.module == .platform ? "market_updated" : "applied")
            case .installed:
                message = CustomizationText.text(work.module == .platform ? "platform_added" : "installed")
            case .alreadyInstalled:
                message = CustomizationText.text(work.module == .platform ? "platform_exists" : "installed")
            case .requiresExtensionReview: break
            }
            asksToViewInstalled = outcome == .installed || (outcome == .updated && work.module != .script && work.module != .webExtension)
            HapticsManager.success()
        } catch {
            message = nil
            self.error = (error as? CustomMarketError)?.localizedMessage ?? error.localizedDescription
        }
    }

    private func toggleBlock(work: MarketWorkDetail, authorRef: String, currentlyBlocked: Bool) async {
        let client = CustomMarketClient(authorizer: CustomMarketSession.shared)
        if currentlyBlocked {
            blockedStore.removeLocal(authorRef: authorRef)
            if CustomMarketSession.shared.isSignedIn { try? await client.unblockAuthor(authorRef: authorRef) }
        } else {
            blockedStore.addLocal(authorRef: authorRef, authorName: work.authorName)
            if CustomMarketSession.shared.isSignedIn { _ = try? await client.blockAuthor(workID: work.id) }
        }
    }

    private func reportSheet(_ work: MarketWorkDetail) -> some View {
        NavigationStack {
            Form {
                Picker(CustomizationText.text("market_report_category"), selection: $reportCategory) {
                    ForEach(MarketReportCategory.allCases) { cat in Text(cat.title).tag(cat) }
                }
                TextField(CustomizationText.text("market_report_detail_placeholder"), text: $reportDetail, axis: .vertical)
                    .lineLimit(3...6)
                TextField(CustomizationText.text("market_report_contact_placeholder"), text: $reportContact)
                if let reportFeedback {
                    Text(reportFeedback).font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    Task {
                        sendingReport = true
                        defer { sendingReport = false }
                        do {
                            _ = try await CustomMarketClient(authorizer: CustomMarketSession.shared)
                                .report(workID: work.id, request: .init(
                                    version: work.version,
                                    category: reportCategory,
                                    detail: reportDetail.trimmingCharacters(in: .whitespacesAndNewlines),
                                    contact: reportContact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : reportContact.trimmingCharacters(in: .whitespacesAndNewlines)
                                ))
                            reportFeedback = CustomizationText.text("market_report_sent")
                            reportDetail = ""
                        } catch {
                            reportFeedback = (error as? CustomMarketError)?.localizedMessage ?? CustomizationText.text("market_error")
                        }
                    }
                } label: {
                    Text(CustomizationText.text("market_report_submit")).frame(maxWidth: .infinity)
                }
                .disabled(sendingReport || reportDetail.trimmingCharacters(in: .whitespacesAndNewlines).count < 5)
            }
            .navigationTitle(CustomizationText.text("market_report"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("done")) { showsReport = false }
                }
            }
        }
    }
}

/// Opened by `soulo://custom-market/work/<id>` or Universal Link `https://soulo.dkluge.com/custom-market/work/<id>`.
struct CustomMarketBrowserSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var page = WebViewModel(opensTargetedLinksInCurrentPage: true)
    @StateObject private var bookmarks = BookmarkViewModel()
    let onOpenInNewTab: (URL) -> Void

    var body: some View {
        NavigationStack {
            WebViewContainer(webViewModel: page, bookmarkViewModel: bookmarks,
                             isFullscreen: .constant(false), showsBrowserControls: false)
                .navigationTitle(CustomizationText.text("market_browse"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(AppLocalization.string("done")) { dismiss() }
                            .accessibilityIdentifier("market.browser.done")
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        if page.canGoBack {
                            Button { page.goBack() } label: {
                                Image(systemName: "chevron.backward")
                            }
                            .accessibilityLabel(AppLocalization.string("browser_back"))
                        }
                        Button {
                            onOpenInNewTab(page.committedPageURL ?? CustomMarketConfiguration.websiteURL)
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                        }
                        .accessibilityLabel(AppLocalization.string("tab_open_new"))
                        .accessibilityIdentifier("market.browser.open-tab")
                    }
                }
        }
        .task {
            if page.currentURL == nil { page.loadURL(CustomMarketConfiguration.websiteURL) }
        }
        .presentationDragIndicator(.visible)
    }
}

struct CustomMarketWorkSheet: View {
    let workID: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CustomMarketWorkDetailView(workID: workID)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(AppLocalization.string("done")) { dismiss() }
                            .accessibilityIdentifier("market.sheet.done")
                    }
                }
        }
        .accessibilityIdentifier("market.sheet")
    }
}

extension Notification.Name {
    static let customMarketLandingRequested = Notification.Name("soulo.customMarketLandingRequested")
    static let customMarketWorkRequested = Notification.Name("soulo.customMarketWorkRequested")
}
