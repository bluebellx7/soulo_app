import SwiftUI
import UniformTypeIdentifiers
import WebKit

private enum ExtensionCenterTab: String, CaseIterable, Identifiable {
    case installed
    case install

    var id: String { rawValue }
    var titleKey: String { self == .installed ? "userscripts_installed" : "userscripts_install" }
}

private struct ExtensionIssue: Identifiable {
    let id: UUID
    let subject: String
    let isScript: Bool
}

private enum ExtensionImportKind { case webExtension, userScript }

@MainActor
private struct WebExtensionEnabledToggle: View {
    let record: WebExtensionRecord
    let service: BrowserExtensionService
    @State private var draft: Bool?

    init(record: WebExtensionRecord, service: BrowserExtensionService) {
        self.record = record
        self.service = service
        _draft = State(initialValue: service.stagedWebExtensionEnabled(record.id))
    }

    var body: some View {
        Toggle("", isOn: Binding(
            get: { draft ?? record.isEnabled },
            set: { enabled in
                service.stageWebExtensionEnabled(record.id, enabled: enabled)
                draft = service.stagedWebExtensionEnabled(record.id)
            }
        ))
        .labelsHidden()
        .fixedSize()
        .disabled(!service.canChangeWebExtensionEnabled(record.id))
        .accessibilityLabel(record.name)
        .accessibilityIdentifier("extensions.toggle-" + record.id.uuidString)
    }
}

struct ExtensionCenterView: View {
    @AppStorage(AppDiagnostics.preference) private var shareDiagnostics = AppDiagnostics.defaultEnabled
    private let installedIconSize: CGFloat = 34
    private let installedIconSpacing: CGFloat = 8
    private let installedRowInsets = EdgeInsets(top: 14, leading: 20, bottom: 4, trailing: 20)
    @EnvironmentObject private var tabManager: TabManager
    @AppStorage(VideoPlaybackPreferences.showsWebDownloadControlsKey) private var showsVideoDownloadControls = true

    var onOpenInBrowser: ((URL) -> Void)? = nil
    var onForegroundNavigation: (() -> Void)? = nil
    var appliesChangesOnDisappear = true

    @ObservedObject private var service = BrowserExtensionService.shared
    @ObservedObject private var store = WebExtensionStoreInstallService.shared
    @ObservedObject private var siteOptimizations = SiteOptimizationSettings.shared
    @State private var selectedTab: ExtensionCenterTab = .installed
    @State private var importKind: ExtensionImportKind = .webExtension
    @State private var showsFileImporter = false
    @State private var showStoreLinkInstaller = false
    @State private var showNewScript = false
    @State private var isInstalling = false
    @State private var errorMessage: String?
    @State private var successMessage: String?
    @State private var scriptPendingDeletion: UserScriptRecord?
    @State private var extensionPendingDeletion: WebExtensionRecord?
    @State private var extensionActionRevision = 0
    @State private var nativePreview: WebExtensionInstallPreview?
    @State private var showScriptUpdates = false
    @State private var checkingExtensionID: UUID?
    @State private var extensionUpdateTask: Task<Void, Never>?
    @State private var extensionUpdateMessages: [UUID: String] = [:]
    @State private var checkingScriptID: UUID?
    @State private var scriptUpdateTask: Task<Void, Never>?
    @State private var scriptUpdateMessages: [UUID: String] = [:]
    @State private var scriptUpdatePreview: UserScriptUpdatePreview?
    @State private var managedExtensionID: UUID?
    @State private var managedScriptID: UUID?
    @State private var managedSiteRuleID: String?
    @State private var recommendation: CustomMarketPublishDraft?
    @State private var issue: ExtensionIssue?
    @State private var showsRecommendations = false

    private func applyExtensionChangesAfterLeaving() {
        let manager = tabManager
        service.applyStagedWebExtensionStates()
        guard let model = manager.activeWebViewModel else { return }
        model.applyExtensionChangesAfterManagement { [weak manager, weak model] in
            manager?.activeWebViewModel === model
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                ForEach(ExtensionCenterTab.allCases) { tab in
                    Text(LanguageManager.shared.localizedString(tab.titleKey)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .accessibilityIdentifier("extensions.section")

            Divider().opacity(0.45)

            // Let the native page container arbitrate horizontal navigation
            // with List's own row-swipe actions. A simultaneous DragGesture on
            // the whole screen would also change pages when deleting an item.
            TabView(selection: $selectedTab) {
                installedContent.tag(ExtensionCenterTab.installed)
                installContent.tag(ExtensionCenterTab.install)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .navigationTitle(LanguageManager.shared.localizedString("userscripts"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if selectedTab == .installed {
                    Button { showScriptUpdates = true } label: {
                        Text(ToolText.text("userscript_check_updates"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .overlay(alignment: .topTrailing) {
                                if !service.availableUserScriptUpdateVersions.isEmpty {
                                    Circle().fill(Color.themePrimary).frame(width: 7, height: 7).offset(x: 4, y: -3)
                                }
                            }
                    }
                        .accessibilityLabel(ToolText.text("userscript_check_updates"))
                        .accessibilityValue(String(service.availableUserScriptUpdateVersions.count))
                        .accessibilityIdentifier("userscripts.updates")
                }
            }
        }
        .navigationDestination(isPresented: $showScriptUpdates) { UserScriptUpdatesView(onOpenSource: onOpenInBrowser) }
        .compatibleNavigationDestination(item: $managedExtensionID) { id in
            WebExtensionManagementView(id: id, onOpenSource: onOpenInBrowser)
        }
        .compatibleNavigationDestination(item: $managedScriptID) { id in
            if let script = service.userScript(id: id) { UserScriptEditorView(script: script) }
        }
        .compatibleNavigationDestination(item: $managedSiteRuleID) { id in
            if let rule = SiteOptimizationRules.all.first(where: { $0.id == id }) {
                UserScriptEditorView(script: siteOptimizations.script(for: rule), siteRule: rule)
            }
        }
        // SwiftUI gives fileImporter a shared presentation slot. Two modifiers
        // on this view made only the final (userscript) picker respond.
        .fileImporter(
            isPresented: $showsFileImporter,
            allowedContentTypes: importKind == .webExtension ? webExtensionContentTypes : userScriptContentTypes,
            allowsMultipleSelection: false,
            onCompletion: completeFileImport
        )
        .sheet(isPresented: $showStoreLinkInstaller) {
            WebExtensionStoreInstallView()
                .presentationDetents([.height(390), .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $recommendation) { draft in
            CustomMarketPublishSheet(draft: draft)
        }
        .sheet(item: $issue) { item in
            FeedbackView(initialType: "bug", subject: item.subject,
                         title: CustomizationText.text(item.isScript ? "market_feedback_script" : "market_feedback_extension"))
        }
        .navigationDestination(isPresented: $showsRecommendations) {
            CustomMarketMySubmissionsView()
        }
        .sheet(item: $nativePreview) { preview in
            WebExtensionReviewView(preview: preview) { _ in selectedTab = .installed }
        }
        .sheet(item: $scriptUpdatePreview) { preview in
            UserScriptUpdateReviewView(preview: preview) { record in
                scriptUpdateMessages[record.id] = ToolText.text("userscript_update_latest")
            }
        }
        .navigationDestination(isPresented: $showNewScript) {
            UserScriptEditorView(script: nil)
        }
        .alert(
            LanguageManager.shared.localizedString("userscript_install_failed"),
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .statusNotice($successMessage)
        .onDisappear {
            extensionUpdateTask?.cancel()
            scriptUpdateTask?.cancel()
            if appliesChangesOnDisappear, !showScriptUpdates, managedExtensionID == nil, managedScriptID == nil,
               managedSiteRuleID == nil, !showsRecommendations, !showNewScript {
                Task { @MainActor in
                    applyExtensionChangesAfterLeaving()
                }
            }
        }
        .onReceive(tabManager.extensionForegroundNavigation) { onForegroundNavigation?() }
        .alert(
            LanguageManager.shared.localizedString("userscript_delete_title"),
            isPresented: Binding(
                get: { scriptPendingDeletion != nil },
                set: { if !$0 { scriptPendingDeletion = nil } }
            ),
            presenting: scriptPendingDeletion
        ) { script in
            Button(LanguageManager.shared.localizedString("cancel"), role: .cancel) {}
            Button(LanguageManager.shared.localizedString("delete"), role: .destructive) {
                service.deleteUserScript(script.id)
            }
        } message: { script in
            Text(CloudDeletionNotice.message(AppAccessibility.formatted("userscript_delete_message", script.name),
                                             show: script.isBuiltIn != true && CloudDeletionNotice.enabled(.extensions)))
        }
        .overlay {
            if isInstalling {
                ZStack {
                    Color.black.opacity(0.12).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(LanguageManager.shared.localizedString("extension_installing"))
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .browserExtensionActionsChanged)) { _ in
            extensionActionRevision &+= 1
        }
        .task(id: selectedTab, priority: .utility) {
            guard selectedTab == .installed else { return }
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            await service.checkAutomaticUserScriptUpdates()
        }
        .confirmationDialog(LanguageManager.shared.localizedString("delete"), isPresented: Binding(
            get: { extensionPendingDeletion != nil }, set: { if !$0 { extensionPendingDeletion = nil } }
        ), presenting: extensionPendingDeletion) { item in
            Button(LanguageManager.shared.localizedString("delete"), role: .destructive) {
                service.deleteWebExtension(item.id)
                extensionPendingDeletion = nil
            }
        } message: { item in
            Text(CloudDeletionNotice.message(AppAccessibility.formatted("userscript_delete_message", item.name),
                                             for: service.isLocalCloudPackage(item) ? .packages : .extensions))
        }
    }

    private var installedContent: some View {
        List {
            CloudExtensionStatusLink()
            Section {
                userScriptExperimentalNotice
            }

            // Kept behind a feature flag for the next release's device testing.
            if BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled,
               !service.webExtensions.isEmpty {
                Section(LanguageManager.shared.localizedString("web_extensions")) {
                    ForEach(service.webExtensions) { item in
                        webExtensionRow(item)
                            .listRowInsets(installedRowInsets)
                            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                            .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
                            .swipeActions {
                                manageExtensionButton(item).tint(.blue)
                                Button(role: .destructive) {
                                    extensionPendingDeletion = item
                                } label: {
                                    Label(LanguageManager.shared.localizedString("delete"), systemImage: "trash")
                                }.tint(.red)
                            }
                    }
                }
            }

            Section {
                ForEach(SiteOptimizationRules.all) { rule in
                    installedScriptRow(siteOptimizations.script(for: rule), isEnabled: Binding(
                        get: { siteOptimizations.isEnabled(rule) },
                        set: { siteOptimizations.setEnabled($0, for: rule) }
                    ), detailsID: "extensions.site-script.details." + rule.id,
                       toggleID: "extensions.site-plugin." + rule.id, showBuiltInBadge: false, offersUpdate: false) {
                        managedSiteRuleID = rule.id
                    }
                    .listRowInsets(installedRowInsets)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
                }
                videoDownloadExtensionRow
                ForEach(service.userScripts) { script in
                    installedScriptRow(script, isEnabled: Binding(
                        get: { script.isEnabled },
                        set: { service.setUserScriptEnabled(script.id, enabled: $0) }
                    ), detailsID: "userscripts.installed-details." + script.id.uuidString,
                       toggleID: "userscripts.installed-toggle." + script.id.uuidString,
                       offersUpdate: script.isBuiltIn != true && UserScriptUpdateLoader.checkURL(for: script) != nil) {
                        managedScriptID = script.id
                    }
                    .listRowInsets(installedRowInsets)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
                    .swipeActions {
                        manageScriptButton(script).tint(.blue)
                        Button(role: .destructive) {
                            scriptPendingDeletion = script
                        } label: {
                            Label(LanguageManager.shared.localizedString("delete"), systemImage: "trash")
                        }.tint(.red)
                    }
                    .contextMenu {
                        manageScriptButton(script)
                        Button { recommend(script) } label: {
                            Label(CustomizationText.text("market_recommend_script"), systemImage: "paperplane")
                        }
                        issueButton(id: script.id, name: script.name, version: script.version, isScript: true)
                        Divider()
                        Button(role: .destructive) { scriptPendingDeletion = script } label: {
                            Label(LanguageManager.shared.localizedString("delete"), systemImage: "trash")
                        }
                    }
                    .accessibilityActions {
                        Button(AppLocalization.string("extension_manage")) { managedScriptID = script.id }
                        Button(CustomizationText.text("market_recommend_script")) { recommend(script) }
                        Button(CustomizationText.text("market_feedback_script")) {
                            reportIssue(id: script.id, name: script.name, version: script.version, isScript: true)
                        }
                    }
                }
            } header: {
                userScriptSectionHeader
            }

            Section {
                Toggle(isOn: $shareDiagnostics) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppLocalization.string("privacy_diagnostics"))
                        Text(AppLocalization.string("privacy_diagnostics_hint"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button { showsRecommendations = true } label: {
                    Label(CustomizationText.text("market_my_submissions"), systemImage: "paperplane")
                }
                Text(LanguageManager.shared.localizedString("userscripts_reload_note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
    }

    private func webExtensionRow(_ item: WebExtensionRecord) -> some View {
        let action = service.webExtensionAction(for: item.id)
        let hasOptions = service.hasWebExtensionOptions(item.id)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                Button { managedExtensionID = item.id } label: {
                    webExtensionActionLabel(item, action: action)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                .accessibilityLabel(item.name)
                .accessibilityIdentifier("extensions.action-" + item.id.uuidString)
                .id("\(item.id.uuidString)-\(extensionActionRevision)")

                if service.loadingWebExtensions.contains(item.id) { ProgressView().controlSize(.small) }
                WebExtensionEnabledToggle(record: item, service: service)
            }
            webExtensionRowControls(item, hasOptions: hasOptions)
        }
        .contextMenu {
            if hasOptions {
                Button { service.openWebExtensionOptions(item.id, in: tabManager) } label: {
                    Label(LanguageManager.shared.localizedString("settings"), systemImage: "gearshape")
                }
                .accessibilityIdentifier("extensions.options-" + item.id.uuidString)
            }
            manageExtensionButton(item)
            Button { recommend(item) } label: {
                Label(CustomizationText.text("market_recommend_extension"), systemImage: "paperplane")
            }
            issueButton(id: item.id, name: item.name, version: item.version)
            Divider()
            Button(role: .destructive) { extensionPendingDeletion = item } label: {
                Label(LanguageManager.shared.localizedString("delete"), systemImage: "trash")
            }
        }
        .accessibilityActions {
            if hasOptions {
                Button(LanguageManager.shared.localizedString("settings")) {
                    service.openWebExtensionOptions(item.id, in: tabManager)
                }
            }
            Button(AppLocalization.string("extension_manage")) { managedExtensionID = item.id }
            Button(CustomizationText.text("market_recommend_extension")) { recommend(item) }
            Button(CustomizationText.text("market_feedback_extension")) {
                reportIssue(id: item.id, name: item.name, version: item.version, isScript: false)
            }
        }
    }

    private func webExtensionRowControls(_ item: WebExtensionRecord, hasOptions: Bool) -> some View {
        installedRowControls(message: extensionUpdateMessages[item.id]) {
            Button { managedExtensionID = item.id } label: {
                installedActionLabel(AppLocalization.string("extension_manage"), symbol: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("extensions.manage-" + item.id.uuidString)
            if WebExtensionStoreInstallService.updateSource(for: item) != nil {
                Button { updateInstalledExtension(item) } label: {
                    installedActionLabel(AppLocalization.string("extension_update"), symbol: "arrow.clockwise",
                                         isUpdating: checkingExtensionID == item.id || store.updating.contains(item.id))
                }
                .buttonStyle(.borderless)
                .disabled(checkingExtensionID != nil || store.updating.contains(item.id) || service.loadingWebExtensions.contains(item.id))
                .accessibilityIdentifier("extensions.installed-check-update." + item.id.uuidString)
            }
            if hasOptions {
                Button { service.openWebExtensionOptions(item.id, in: tabManager) } label: {
                    installedActionLabel(LanguageManager.shared.localizedString("settings"), symbol: "gearshape")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("extensions.installed-options." + item.id.uuidString)
            }
        }
    }

    private func installedRowControls<Actions: View>(message: String?, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 14, content: actions)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.themePrimary)
                .frame(minHeight: 30)
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, installedIconSize + installedIconSpacing)
    }

    private func installedActionLabel(_ title: String, symbol: String, isUpdating: Bool = false) -> some View {
        HStack(spacing: 4) {
            Group {
                if isUpdating { ProgressView().controlSize(.mini) }
                else { Image(systemName: symbol) }
            }
            .frame(width: 15)
            .accessibilityHidden(true)
            Text(title)
        }
        .frame(minHeight: 32)
        .contentShape(Rectangle())
        .accessibilityLabel(isUpdating ? ToolText.text("userscript_check_updates") : title)
    }

    private func updateInstalledExtension(_ item: WebExtensionRecord) {
        guard extensionUpdateTask == nil else { return }
        checkingExtensionID = item.id
        extensionUpdateMessages[item.id] = nil
        extensionUpdateTask = Task { @MainActor in
            defer { checkingExtensionID = nil; extensionUpdateTask = nil }
            do {
                let updated = try await store.applyStoreUpdate(for: item.id)
                extensionUpdateMessages[item.id] = WebExtensionUpdateStatus.message(from: item, to: updated)
            } catch {
                if !Task.isCancelled { extensionUpdateMessages[item.id] = error.localizedDescription }
            }
        }
    }

    private func recommend(_ item: WebExtensionRecord) {
        recommendation = .init(module: .webExtension, workID: nil, suggestedName: item.name,
                               suggestedSummary: "", suggestedAuthor: "", suggestedRating: .everyone,
                               previewImage: nil, payload: .extensionLink(item.sourceURL ?? ""))
    }

    private func recommend(_ script: UserScriptRecord) {
        let sources = [script.sourceURL, script.downloadURL, script.homepageURL, script.updateURL]
        let source = sources.compactMap { $0 }.first { URL(string: $0)?.scheme?.lowercased() == "https" }
        recommendation = .init(module: .script, workID: nil, suggestedName: script.name,
                               suggestedSummary: script.scriptDescription ?? "", suggestedAuthor: "",
                               suggestedRating: .everyone, previewImage: nil,
                               payload: .recommendedScript(source: script.source, sourceURL: source ?? ""))
    }

    private func issueButton(id: UUID, name: String, version: String?, isScript: Bool = false) -> some View {
        Button { reportIssue(id: id, name: name, version: version, isScript: isScript) } label: {
            Label(CustomizationText.text(isScript ? "market_feedback_script" : "market_feedback_extension"),
                  systemImage: "exclamationmark.bubble")
        }
    }

    private func reportIssue(id: UUID, name: String, version: String?, isScript: Bool) {
        let subject = [name, version.map { "v" + $0 }].compactMap { $0 }.joined(separator: " · ")
        issue = ExtensionIssue(id: id, subject: subject, isScript: isScript)
    }

    private func manageExtensionButton(_ item: WebExtensionRecord) -> some View {
        Button { managedExtensionID = item.id } label: {
            Label(AppLocalization.string("extension_manage"), systemImage: "slider.horizontal.3")
        }
        .accessibilityIdentifier("extensions.manage-" + item.id.uuidString)
    }

    private func manageScriptButton(_ script: UserScriptRecord) -> some View {
        Button { managedScriptID = script.id } label: {
            Label(AppLocalization.string("extension_manage"), systemImage: "slider.horizontal.3")
        }
        .accessibilityIdentifier("userscripts.manage-" + script.id.uuidString)
    }

    private func webExtensionActionLabel(
        _ item: WebExtensionRecord,
        action: WebExtensionActionPresentation?
    ) -> some View {
        HStack(spacing: installedIconSpacing) {
            Group {
                if let image = action?.icon ?? service.installedWebExtensionIcon(item) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityIdentifier("extensions.packaged-icon." + item.id.uuidString)
                } else {
                    extensionIcon(systemName: "puzzlepiece.extension", tint: Color.themePrimary)
                }
            }
            .frame(width: installedIconSize, height: installedIconSize)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.callout.weight(.medium)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = service.webExtensionErrors[item.id] {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(3)
                }
                Text(webExtensionDetail(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
        }
        .contentShape(Rectangle())
    }

    private var videoDownloadExtensionRow: some View {
        HStack(spacing: 12) {
            SettingsSubpageLink {
                WebVideoDownloadExtensionView()
            } label: {
                HStack(spacing: 12) {
                    extensionIcon(systemName: "arrow.down.circle", tint: .orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ToolText.text("web_video_download"))
                            .font(.callout.weight(.medium)).lineLimit(1)
                        Text(ToolText.text("web_video_download_description"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(ToolText.text("builtin_extension"))
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }.padding(.vertical, 3)
            }
            .accessibilityIdentifier("extensions.video-download-details")
            Toggle("", isOn: $showsVideoDownloadControls)
                .labelsHidden()
                .accessibilityLabel(ToolText.text("web_video_download"))
                .accessibilityIdentifier("extensions.video-download-toggle")
        }
    }

    private func installedScriptRow(_ script: UserScriptRecord, isEnabled: Binding<Bool>, detailsID: String,
                                    toggleID: String, showBuiltInBadge: Bool = true, offersUpdate: Bool,
                                    onManage: @escaping () -> Void) -> some View {
        let name = BuiltInUserScripts.displayName(for: script)
        let isLoading = service.loadingUserScripts.contains(script.id)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                Button(action: onManage) {
                    userScriptLabel(script, name: name, showBuiltInBadge: showBuiltInBadge)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                .accessibilityLabel(name)
                .accessibilityIdentifier(detailsID)

                if isLoading { ProgressView().controlSize(.small) }
                Toggle("", isOn: isEnabled)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel(name)
                    .accessibilityIdentifier(toggleID)
            }
            installedRowControls(message: scriptUpdateMessages[script.id]) {
                Button(action: onManage) {
                    installedActionLabel(AppLocalization.string("extension_manage"), symbol: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("userscripts.manage-" + script.id.uuidString)
                if offersUpdate {
                    Button { updateInstalledScript(script) } label: {
                        installedActionLabel(AppLocalization.string("extension_update"), symbol: "arrow.clockwise",
                                             isUpdating: checkingScriptID == script.id || service.updatingUserScripts.contains(script.id))
                    }
                    .buttonStyle(.borderless)
                    .disabled(checkingScriptID != nil || isLoading || service.updatingUserScripts.contains(script.id))
                    .accessibilityIdentifier("userscripts.installed-check-update." + script.id.uuidString)
                }
            }
        }
    }

    private func userScriptLabel(_ script: UserScriptRecord, name: String, showBuiltInBadge: Bool) -> some View {
        HStack(spacing: installedIconSpacing) {
            extensionIcon(systemName: "chevron.left.forwardslash.chevron.right", tint: .orange)
                .frame(width: installedIconSize, height: installedIconSize)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name).font(.callout.weight(.medium)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if script.isBuiltIn == true && showBuiltInBadge {
                        Text(LanguageManager.shared.localizedString("userscript_builtin_badge"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.themePrimary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.themePrimary.opacity(0.11), in: Capsule())
                    }
                }
                let description = BuiltInUserScripts.displayDescription(for: script)
                    .flatMap { $0.isEmpty ? nil : $0 }
                    ?? script.matchPatterns.prefix(2).joined(separator: ", ")
                let version = script.version.flatMap { $0.isEmpty ? nil : "v" + $0 }
                Text([version, description].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text(LanguageManager.shared.localizedString(
                    script.injectionTime == .documentStart
                        ? "userscript_document_start"
                        : "userscript_document_end"
                ))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                if let available = service.availableUserScriptUpdateVersions[script.id] {
                    Label("v\(available)", systemImage: "arrow.up.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.themePrimary)
                        .accessibilityLabel("\(LanguageManager.shared.localizedString("extension_update")) v\(available)")
                }
                if let error = service.userScriptErrors[script.id] {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = service.userScriptRuntimeErrors[script.id] {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
        }
        .contentShape(Rectangle())
    }

    private func updateInstalledScript(_ script: UserScriptRecord) {
        guard scriptUpdateTask == nil else { return }
        checkingScriptID = script.id
        scriptUpdateMessages[script.id] = nil
        scriptUpdateTask = Task { @MainActor in
            defer { checkingScriptID = nil; scriptUpdateTask = nil }
            do {
                switch try await service.updateUserScript(script.id) {
                case .current: scriptUpdateMessages[script.id] = ToolText.text("userscript_update_latest")
                case .installed(let updated):
                    scriptUpdateMessages[script.id] = WebExtensionUpdateStatus.message(from: script.version, to: updated.version)
                case .needsAccess(let preview): scriptUpdatePreview = preview
                }
            } catch is CancellationError {
                if !Task.isCancelled { scriptUpdateMessages[script.id] = ToolText.text("userscript_update_changed") }
            } catch {
                if !Task.isCancelled { scriptUpdateMessages[script.id] = error.localizedDescription }
            }
        }
    }

    private var installContent: some View {
        List {
            Section {
                userScriptExperimentalNotice
            }

            // Standard browser extension sources are intentionally hidden for
            // this release. The implementation stays compiled for later tests.
            if BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled {
                Section {
                    Button { showStoreLinkInstaller = true } label: {
                        Label(
                            LanguageManager.shared.localizedString("web_extension_install_store_link"),
                            systemImage: "link.badge.plus"
                        )
                    }
                    .accessibilityIdentifier("extensions.install-store-link")

                    Button { beginFileImport(.webExtension) } label: {
                        Label(LanguageManager.shared.localizedString("extension_choose_file"), systemImage: "folder.badge.plus")
                    }
                    .disabled(!nativeWebExtensionsAvailable || isInstalling)
                    .accessibilityIdentifier("extensions.import-package")
                } header: {
                    Text(LanguageManager.shared.localizedString("web_extensions"))
                } footer: {
                    Text(LanguageManager.shared.localizedString(nativeWebExtensionsAvailable ? "web_extension_install_footer" : "web_extension_requires_ios"))
                }

                Section {
                    installSourceRow(FeatureText.text("soulo_extensions"), icon: "square.stack.3d.up.fill", tint: .blue,
                                     url: CustomMarketConfiguration.websiteURL(for: .webExtension).absoluteString)
                        .accessibilityIdentifier("extensions.soulo-catalog")
                    installSourceRow("Chrome Web Store", icon: "safari.fill", tint: Color.themePrimary, url: "https://chromewebstore.google.com/category/extensions")
                    installSourceRow("Microsoft Edge Extensions", icon: "globe", tint: .cyan, url: "https://microsoftedge.microsoft.com/addons/Microsoft-Edge-Extensions-Home")
                    installSourceRow("Firefox Add-ons", icon: "flame.fill", tint: .orange, url: "https://addons.mozilla.org/")
                    installSourceRow("GitHub · Browser Extensions", icon: "chevron.left.forwardslash.chevron.right", tint: .primary, url: "https://github.com/topics/browser-extension")
                } header: {
                    Text(LanguageManager.shared.localizedString("web_extension_browse_sources"))
                } footer: {
                    Text(LanguageManager.shared.localizedString("web_extension_browse_sources_footer"))
                }
            }

            Section {
                installSourceRow("GreasyFork", icon: "gearshape.2.fill", tint: .secondary, url: "https://greasyfork.org/")
                installSourceRow("OpenUserJS", icon: "circle.circle", tint: Color.themePrimary, url: "https://openuserjs.org/")
                installSourceRow("Userscript.Zone", icon: "curlybraces", tint: .green, url: "https://www.userscript.zone/")
                installSourceRow("GitHub", icon: "chevron.left.forwardslash.chevron.right", tint: .primary, url: "https://github.com/topics/userscript")

                Button { showNewScript = true } label: {
                    Label(LanguageManager.shared.localizedString("userscript_new"), systemImage: "plus.square")
                }
                Button { beginFileImport(.userScript) } label: {
                    Label(LanguageManager.shared.localizedString("userscript_choose_file"), systemImage: "doc.badge.plus")
                }
                .disabled(isInstalling)
                .accessibilityIdentifier("extensions.import-script")
                NavigationLink {
                    UserScriptDocumentationView()
                } label: {
                    Label(
                        LanguageManager.shared.localizedString("userscripts_documentation"),
                        systemImage: "book.pages"
                    )
                }
            } header: {
                userScriptSectionHeader
            } footer: {
                Text(LanguageManager.shared.localizedString("userscript_install_footer"))
            }
        }
        .listStyle(.insetGrouped)
    }

    private var userScriptSectionHeader: some View {
        HStack(spacing: 7) {
            Text(LanguageManager.shared.localizedString("userscripts"))
            Text(LanguageManager.shared.localizedString("userscript_experimental_badge"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.orange.opacity(0.12), in: Capsule())
        }
    }

    private var userScriptExperimentalNotice: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 32, height: 32)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(LanguageManager.shared.localizedString("userscript_experimental_title"))
                        .font(.subheadline.weight(.semibold))
                    Text(LanguageManager.shared.localizedString("userscript_experimental_badge"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.orange.opacity(0.12), in: Capsule())
                }
                Text(LanguageManager.shared.localizedString("userscript_experimental_desc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func installSourceRow(_ name: String, icon: String, tint: Color, url: String) -> some View {
        Button {
            guard let target = URL(string: url) else { return }
            onOpenInBrowser?(target)
        } label: {
            HStack(spacing: 12) {
                extensionIcon(systemName: icon, tint: tint)
                Text(name).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityHint(LanguageManager.shared.localizedString("extension_source_open_hint"))
    }

    private func extensionIcon(systemName: String, tint: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 30, height: 30)
            .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func webExtensionDetail(_ item: WebExtensionRecord) -> String {
        let version = item.version.map { "v\($0) · " } ?? ""
        return version + AppAccessibility.formatted(
            "extension_permissions_summary",
            item.requestedPermissionCount,
            item.requestedSiteCount
        )
    }

    private var nativeWebExtensionsAvailable: Bool {
        if #available(iOS 18.4, *) { return true }
        return false
    }

    private func beginFileImport(_ kind: ExtensionImportKind) {
        guard !isInstalling else { return }
        importKind = kind
        showsFileImporter = true
    }

    private func completeFileImport(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, let url = urls.first else {
            if case let .failure(error) = result, (error as NSError).code != NSUserCancelledError {
                errorMessage = error.localizedDescription
            }
            return
        }
        // Preserve the request kind even when SwiftUI resets its presentation
        // binding before delivering the provider's selected URL.
        let kind = importKind
        isInstalling = true
        Task {
            defer { isInstalling = false }
            do {
                switch kind {
                case .webExtension:
                    nativePreview = try await service.previewWebExtension(from: url)
                case .userScript:
                    let script = try await service.importUserScript(from: url)
                    selectedTab = .installed
                    successMessage = AppAccessibility.formatted("extension_installed_success_desc", script.name)
                    HapticsManager.success()
                }
            } catch {
                errorMessage = error.localizedDescription
                HapticsManager.error()
            }
        }
    }

    private var webExtensionContentTypes: [UTType] {
        [.folder, .zip, UTType(filenameExtension: "xpi") ?? .data, UTType(filenameExtension: "crx") ?? .data]
    }

    private var userScriptContentTypes: [UTType] {
        [UTType(filenameExtension: "js") ?? .sourceCode, .sourceCode, .plainText]
    }
}

struct WebExtensionStoreInstallView: View {
    let initialValue: String

    @Environment(\.dismiss) private var dismiss
    @State private var linkText: String
    @State private var allowPrivateBrowsing = true
    @State private var isInstalling = false
    @State private var installNotice: String?
    @State private var errorMessage: String?
    @State private var installationTask: Task<Void, Never>?
    @State private var cancelRequested = false

    init(initialValue: String = "") {
        self.initialValue = initialValue
        _linkText = State(initialValue: initialValue)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label(
                        LanguageManager.shared.localizedString("web_extension_store_install_title"),
                        systemImage: "puzzlepiece.extension"
                    )
                    .font(.title3.weight(.semibold))

                    Text(LanguageManager.shared.localizedString("web_extension_store_install_desc"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    VStack(spacing: 10) {
                        TextField(
                            LanguageManager.shared.localizedString("web_extension_store_link_placeholder"),
                            text: $linkText,
                            axis: .vertical
                        )
                        .lineLimit(2...4)
                        .accessibilityIdentifier("extensions.store-url")
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

                        Button {
                            if let value = UIPasteboard.general.string {
                                linkText = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        } label: {
                            Label(LanguageManager.shared.localizedString("paste_from_clipboard"), systemImage: "doc.on.clipboard")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(AppLocalization.string("extension_run_in_private"), isOn: $allowPrivateBrowsing)
                            .accessibilityIdentifier("extensions.store-private-browsing")
                        Text(AppLocalization.string("extension_run_in_private_help"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .disabled(isInstalling)

                    Button(action: install) {
                        HStack(spacing: 9) {
                            if isInstalling {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "arrow.down.app.fill")
                            }
                            Text(LanguageManager.shared.localizedString(
                                isInstalling ? "extension_installing_short" : "install"
                            ))
                        }
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("extensions.store-install")
                    .buttonStyle(CompactActionButtonStyle(prominent: true))
                    .disabled(isInstalling || installNotice != nil || linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(20)
            }
            .navigationTitle(LanguageManager.shared.localizedString("extensions_install"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LanguageManager.shared.localizedString("cancel")) {
                        if isInstalling {
                            cancelRequested = true
                            installationTask?.cancel()
                        } else { dismiss() }
                    }
                    .accessibilityIdentifier("extensions.store-cancel")
                }
            }
        }
        .interactiveDismissDisabled(isInstalling)
        .onDisappear { installationTask?.cancel() }
        .statusNotice($installNotice) { dismiss() }
        .alert(
            LanguageManager.shared.localizedString("extension_install_failed"),
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func install() {
        guard !isInstalling else { return }
        isInstalling = true
        cancelRequested = false
        let source = linkText
        installationTask = Task { @MainActor in
            defer { isInstalling = false; installationTask = nil }
            do {
                let record = try await WebExtensionStoreInstallService.shared.install(from: source, allowPrivateBrowsing: allowPrivateBrowsing)
                installNotice = AppAccessibility.formatted("extension_installed_success_desc", record.name)
                HapticsManager.success()
            } catch {
                if Task.isCancelled || error is CancellationError {
                    if cancelRequested { dismiss() }
                } else {
                    errorMessage = error.localizedDescription
                    HapticsManager.error()
                }
            }
        }
    }
}

struct WebExtensionOrderView: View {
    @ObservedObject private var service = BrowserExtensionService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(service.webExtensions) { record in
                    HStack(spacing: 12) {
                        Group {
                            if let icon = service.installedWebExtensionIcon(record) {
                                Image(uiImage: icon).resizable().scaledToFit()
                            } else {
                                Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                        Text(record.name).lineLimit(2)
                    }
                    .padding(.vertical, 3)
                }
                .onMove { offsets, destination in
                    do { try service.moveWebExtensions(from: offsets, to: destination) }
                    catch { errorMessage = error.localizedDescription }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(ToolText.text("extensions_reorder"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(AppLocalization.string("done")) { dismiss() }
                }
            }
            .alert(AppLocalization.string("save_failed"), isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button(AppLocalization.string("ok"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }
}

struct BrowserPackageInstallView: View {
    enum Source {
        case file(BrowserExtensionInstallCandidate)
        case remote(URL)
    }

    let source: Source
    let onScriptInstalled: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isInstalling = false
    @State private var errorMessage: String?
    @State private var scriptPreview: UserScriptInstallPreview?
    @State private var nativePreview: WebExtensionInstallPreview?
    @State private var resolvedScriptURL: URL?
    @State private var loadingPreview = false

    init(source: Source, onScriptInstalled: @escaping (String) -> Void) {
        self.source = source
        self.onScriptInstalled = onScriptInstalled
    }

    init(candidate: BrowserExtensionInstallCandidate, onScriptInstalled: @escaping (String) -> Void) {
        self.init(source: .file(candidate), onScriptInstalled: onScriptInstalled)
    }

    private var candidate: BrowserExtensionInstallCandidate? {
        guard case let .file(candidate) = source else { return nil }
        return candidate
    }

    private var remoteURL: URL? {
        guard case let .remote(url) = source else { return nil }
        return url
    }

    private var catalogRedirect: URL? {
        remoteURL.flatMap { BrowserExtensionInstallCandidate.isCatalogRedirect($0) ? $0 : nil }
    }

    private var isUserScript: Bool { candidate?.kind != .webExtension }

    var body: some View {
        NavigationStack {
            ScrollView {
              VStack(spacing: 20) {
                Image(systemName: isUserScript
                    ? "chevron.left.forwardslash.chevron.right"
                    : "puzzlepiece.extension")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(isUserScript ? .orange : Color.themePrimary)
                    .frame(width: 68, height: 68)
                    .background(
                        (isUserScript ? Color.orange : Color.themePrimary).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )

                VStack(spacing: 7) {
                    Text(LanguageManager.shared.localizedString(
                        isUserScript
                            ? "userscript_detected_title"
                            : "extension_detected_title"
                    ))
                    .font(.title3.weight(.semibold))

                    if let name = scriptPreview?.name ?? candidate?.fileURL.lastPathComponent {
                        Text(name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }

                    if let host = (scriptPreview?.sourceURL ?? candidate?.sourceURL ?? remoteURL)?.host {
                        Label(host, systemImage: "globe")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                Text(LanguageManager.shared.localizedString(
                    isUserScript
                        ? "userscript_detected_desc"
                        : "extension_detected_desc"
                ))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)

                if let catalogRedirect, resolvedScriptURL == nil {
                    UserScriptCatalogRedirectView(url: catalogRedirect) { resolvedScriptURL = $0 } onFailure: {
                        errorMessage = $0.localizedDescription
                    }
                    .frame(height: 310)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 20)
                } else if loadingPreview {
                    ProgressView(LanguageManager.shared.localizedString("loading"))
                }

                if let preview = scriptPreview {
                    VStack(spacing: 0) {
                        previewRow(
                            icon: "globe",
                            title: LanguageManager.shared.localizedString("userscript_access_title"),
                            detail: preview.metadata.patterns.isEmpty
                                ? LanguageManager.shared.localizedString("userscript_access_all_sites")
                                : preview.metadata.patterns.joined(separator: "\n")
                        )
                        Divider().padding(.leading, 42)
                        previewRow(
                            icon: "checkmark.shield",
                            title: LanguageManager.shared.localizedString("userscript_permissions_title"),
                            detail: permissionSummary(preview.metadata)
                        )
                        if !preview.metadata.connectDomains.isEmpty {
                            Divider().padding(.leading, 42)
                            previewRow(
                                icon: "network",
                                title: LanguageManager.shared.localizedString("userscript_network_title"),
                                detail: preview.metadata.connectDomains.joined(separator: ", ")
                            )
                        }
                        if !preview.metadata.requiredURLs.isEmpty {
                            Divider().padding(.leading, 42)
                            previewRow(
                                icon: "arrow.down.circle",
                                title: LanguageManager.shared.localizedString("userscript_external_requirements"),
                                detail: preview.metadata.requiredURLs.joined(separator: "\n"),
                                tint: .secondary
                            )
                            Text(LanguageManager.shared.localizedString("userscript_external_requirements_desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.bottom, 14)
                        }
                    }
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 20)
                }

                Button(action: install) {
                    HStack(spacing: 9) {
                        if isInstalling {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "arrow.down.app.fill")
                        }
                        Text(LanguageManager.shared.localizedString(
                            isInstalling ? "extension_installing_short" : "install"
                        ))
                    }
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(CompactActionButtonStyle(prominent: true))
                .disabled(isInstalling || (isUserScript && scriptPreview == nil))
                .padding(.horizontal, 20)
                .accessibilityIdentifier("browser.package.install")

                Spacer(minLength: 8)
              }
            }
            .padding(.top, 24)
            .navigationTitle(LanguageManager.shared.localizedString(
                isUserScript ? "userscripts_install" : "extensions_install"
            ))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LanguageManager.shared.localizedString("cancel")) { dismiss() }
                        .disabled(isInstalling)
                }
            }
        }
        .task(id: resolvedScriptURL) { await loadScriptPreview() }
        .sheet(item: $nativePreview) { preview in
            WebExtensionReviewView(preview: preview) { _ in dismiss() }
        }
        .interactiveDismissDisabled(isInstalling)
        .alert(
            LanguageManager.shared.localizedString(
                isUserScript ? "userscript_install_failed" : "extension_install_failed"
            ),
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func loadScriptPreview() async {
        guard isUserScript, scriptPreview == nil else { return }
        do {
            if let candidate {
                scriptPreview = try BrowserExtensionService.shared.previewUserScript(from: candidate.fileURL,
                                                                                      sourceURL: candidate.sourceURL)
            } else if let url = catalogRedirect == nil ? remoteURL : resolvedScriptURL {
                loadingPreview = true
                defer { loadingPreview = false }
                let preview = try await BrowserExtensionService.shared.previewUserScript(at: url)
                try Task.checkCancellation()
                scriptPreview = preview
            }
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    private func previewRow(
        icon: String,
        title: String,
        detail: String,
        tint: Color = .secondary
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    private func permissionSummary(_ metadata: UserScriptMetadata) -> String {
        let grants = metadata.grants.filter { $0.caseInsensitiveCompare("none") != .orderedSame }
        let summary = grants.isEmpty
            ? LanguageManager.shared.localizedString("userscript_no_extra_permissions")
            : grants.joined(separator: ", ")
        let unsupported = grants.filter {
            !UserScriptRuntime.supportedGrantNames.contains($0.lowercased())
        }
        guard !unsupported.isEmpty else { return summary }
        return summary + "\n" + AppAccessibility.formatted(
            "userscript_unsupported_permissions",
            unsupported.joined(separator: ", ")
        )
    }

    private func install() {
        guard !isInstalling else { return }
        isInstalling = true
        Task { @MainActor in
            do {
                defer { isInstalling = false }
                if let scriptPreview {
                    let script = try await BrowserExtensionService.shared.installReviewedUserScript(scriptPreview)
                    HapticsManager.success()
                    onScriptInstalled(AppAccessibility.formatted("extension_installed_success_desc", script.name))
                } else if let candidate, candidate.kind == .webExtension {
                    nativePreview = try await BrowserExtensionService.shared.previewWebExtension(
                        from: candidate.fileURL, sourceURL: candidate.sourceURL)
                }
            } catch {
                errorMessage = error.localizedDescription
                HapticsManager.error()
            }
        }
    }
}

private struct UserScriptCatalogRedirectView: UIViewRepresentable {
    let url: URL
    let onResolve: (URL) -> Void
    let onFailure: (Error) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onResolve: onResolve, onFailure: onFailure) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onResolve: (URL) -> Void
        private let onFailure: (Error) -> Void
        private var completed = false

        init(onResolve: @escaping (URL) -> Void, onFailure: @escaping (Error) -> Void) {
            self.onResolve = onResolve
            self.onFailure = onFailure
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigation: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard !completed, let target = navigation.targetFrame, let url = navigation.request.url,
                  url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil else {
                decisionHandler(.cancel)
                return
            }
            if target.isMainFrame, BrowserExtensionInstallCandidate.isUserScriptURL(url),
               (navigation.request.httpMethod ?? "GET") == "GET" {
                decisionHandler(.cancel)
                resolve(url)
            } else if !navigation.shouldPerformDownload && (!target.isMainFrame || BrowserExtensionInstallCandidate.isCatalogRedirect(url)) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
                if target.isMainFrame { fail(URLError(.unsupportedURL)) }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigation: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard !completed, let url = navigation.response.url else { decisionHandler(.cancel); return }
            let disposition = (navigation.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
            let isAttachment = disposition?.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment") == true
            if navigation.isForMainFrame, BrowserExtensionInstallCandidate.isUserScriptURL(url) {
                decisionHandler(.cancel)
                resolve(url)
            } else if navigation.canShowMIMEType && !isAttachment
                        && (!navigation.isForMainFrame || BrowserExtensionInstallCandidate.isCatalogRedirect(url)) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
                if navigation.isForMainFrame { fail(URLError(.badServerResponse)) }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard (error as? URLError)?.code != .cancelled else { return }
            fail(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail(error)
        }

        private func resolve(_ url: URL) {
            guard !completed else { return }
            completed = true
            onResolve(url)
        }

        private func fail(_ error: Error) {
            guard !completed else { return }
            completed = true
            onFailure(error)
        }
    }
}

struct UserScriptEditorView: View {
    private let scriptID: UUID?
    private let cloudCopy: Bool
    private let siteRule: SiteOptimizationRule?
    private let builtInDescription: String?
    @State private var name: String
    @State private var patternsText: String
    @State private var source: String
    @State private var injectionTime: UserScriptInjectionTime
    @State private var errorMessage: String?
    @State private var sourceCopied = false
    @State private var isSaving = false
    @State private var editorToken = UUID()
    @State private var updateTask: Task<Void, Never>?
    @State private var updatePreview: UserScriptUpdatePreview?
    @State private var updateMessage: String?
    @ObservedObject private var service = BrowserExtensionService.shared
    @Environment(\.dismiss) private var dismiss

    init(script: UserScriptRecord?, siteRule: SiteOptimizationRule? = nil, cloudCopy: Bool = false) {
        self.cloudCopy = cloudCopy
        self.siteRule = siteRule
        scriptID = cloudCopy ? nil : script?.id
        builtInDescription = script.flatMap { record in
            record.namespace == BuiltInUserScripts.readerNamespace ? BuiltInUserScripts.displayDescription(for: record) : nil
        }
        _name = State(initialValue: script.map(BuiltInUserScripts.displayName)
            ?? LanguageManager.shared.localizedString("userscript_untitled"))
        _patternsText = State(initialValue: script?.matchPatterns.joined(separator: "\n") ?? "*://*/*")
        _source = State(initialValue: script?.source ?? "// ==UserScript==\n// @name New Script\n// @match *://*/*\n// @run-at document-end\n// ==/UserScript==\n\n")
        _injectionTime = State(initialValue: script?.injectionTime ?? .documentEnd)
    }

    var body: some View {
        let metadata = BrowserExtensionService.parseMetadata(from: source)
        let description = (builtInDescription ?? metadata.description)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        Form {
            if cloudCopy { Text(AppLocalization.string("cloud_script_copy")).font(.footnote).foregroundStyle(.secondary) }
            Section {
                TextField(LanguageManager.shared.localizedString("userscript_name"), text: $name)
                Picker(LanguageManager.shared.localizedString("userscript_run_at"), selection: $injectionTime) {
                    Text(LanguageManager.shared.localizedString("userscript_document_start")).tag(UserScriptInjectionTime.documentStart)
                    Text(LanguageManager.shared.localizedString("userscript_document_end")).tag(UserScriptInjectionTime.documentEnd)
                }
            }

            if let description, !description.isEmpty {
                Section(LanguageManager.shared.localizedString("userscript_description")) {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            Section(LanguageManager.shared.localizedString("userscript_metadata_title")) {
                LabeledContent(LanguageManager.shared.localizedString("userscript_permissions_title")) {
                    Text(metadata.grants.isEmpty ? LanguageManager.shared.localizedString("userscript_no_extra_permissions") : metadata.grants.joined(separator: ", "))
                        .multilineTextAlignment(.trailing)
                }
                if !metadata.connectDomains.isEmpty {
                    LabeledContent(LanguageManager.shared.localizedString("userscript_network_title")) {
                        Text(metadata.connectDomains.joined(separator: ", "))
                            .multilineTextAlignment(.trailing)
                    }
                }
                if !metadata.requiredURLs.isEmpty {
                    Label(
                        LanguageManager.shared.localizedString("userscript_external_requirements_desc"),
                        systemImage: "arrow.down.circle"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                let unsupported = metadata.grants.filter {
                    !UserScriptRuntime.supportedGrantNames.contains($0.lowercased())
                }
                if !unsupported.isEmpty {
                    Label(
                        AppAccessibility.formatted(
                            "userscript_unsupported_permissions",
                            unsupported.joined(separator: ", ")
                        ),
                        systemImage: "exclamationmark.circle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(.orange)
                }
            }

            Section(LanguageManager.shared.localizedString("userscript_matches")) {
                TextEditor(text: $patternsText)
                    .font(.system(.footnote, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 80)
            }

            Section {
                TextEditor(text: $source)
                    .font(.system(.footnote, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 280)
                    .accessibilityIdentifier("userscripts.source")
            } header: {
                HStack {
                    Text(LanguageManager.shared.localizedString("userscript_code"))
                    Spacer()
                    Button {
                        copySource()
                    } label: {
                        Label(
                            LanguageManager.shared.localizedString(
                                sourceCopied ? "copied" : "userscript_copy_javascript"
                            ),
                            systemImage: sourceCopied ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                    .disabled(source.isEmpty)
                }
            }
        }
        .disabled(isSaving || updateTask != nil)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let siteRule {
                updateControls(for: SiteOptimizationSettings.shared.script(for: siteRule))
            } else if let scriptID, let script = service.userScript(id: scriptID) {
                updateControls(for: script)
            }
        }
        .overlay { if isSaving { ProgressView() } }
        .interactiveDismissDisabled(isSaving)
        .dismissKeyboardOnBackgroundTap()
        .sheet(item: $updatePreview) { preview in
            UserScriptUpdateReviewView(preview: preview, onUpdated: showUpdatedScript)
        }
        .onAppear { service.setScriptEditor(editorToken, scriptID: scriptID) }
        .onDisappear {
            service.setScriptEditor(editorToken, scriptID: nil)
            updateTask?.cancel()
        }
        .navigationTitle(LanguageManager.shared.localizedString(scriptID == nil ? "userscript_new" : "userscript_edit"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(LanguageManager.shared.localizedString("save")) { save() }
                    .fontWeight(.semibold)
                    .disabled(isSaving || updateTask != nil || source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || patternsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .alert(
            LanguageManager.shared.localizedString("save_failed"),
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func updateControls(for script: UserScriptRecord) -> some View {
        let url = UserScriptUpdateLoader.checkURL(for: script)
        let changes = hasUnsavedChanges
        let message = url != nil
            ? (changes ? CustomizationText.text("script_update_save_first") : updateMessage)
            : (script.isBuiltIn == true ? nil : ToolText.text("userscript_update_no_url"))
        return AddOnUpdateHeader(symbol: "chevron.left.forwardslash.chevron.right", version: script.version,
            nextVersion: service.availableUserScriptUpdateVersions[script.id], sourceHost: url?.host,
            status: message, actionID: "userscripts.editor.check-update", statusID: "userscripts.editor.update-status",
            checking: updateTask != nil || service.updatingUserScripts.contains(script.id), actionDisabled: changes || isSaving,
            onCheck: url.map { _ in { checkForUpdate(script.id) } })
    }

    private func checkForUpdate(_ id: UUID) {
        guard updateTask == nil, !isSaving, !hasUnsavedChanges else { return }
        updateMessage = nil
        updateTask = Task { @MainActor in
            defer { updateTask = nil }
            do {
                switch try await service.updateUserScript(id) {
                case .current: updateMessage = ToolText.text("userscript_update_latest")
                case .installed(let record): showUpdatedScript(record)
                case .needsAccess(let preview): updatePreview = preview
                }
            } catch is CancellationError {
                if !Task.isCancelled { updateMessage = ToolText.text("userscript_update_changed") }
            } catch {
                updateMessage = error.localizedDescription
            }
        }
    }

    private func showUpdatedScript(_ record: UserScriptRecord) {
        name = record.name
        source = record.source
        patternsText = record.matchPatterns.joined(separator: "\n")
        injectionTime = record.injectionTime
        updateMessage = ToolText.text("userscript_update_latest")
    }

    private func copySource() {
        UIPasteboard.general.string = source
        sourceCopied = true
        HapticsManager.success()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            sourceCopied = false
        }
    }

    private var hasUnsavedChanges: Bool {
        guard let scriptID, let record = service.userScript(id: scriptID) else { return true }
        return source != record.source || name != record.name
            || patternsText != record.matchPatterns.joined(separator: "\n") || injectionTime != record.injectionTime
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        Task { @MainActor in
            defer { isSaving = false }
            do {
                let patterns = patternsText.components(separatedBy: .newlines)
                if let siteRule {
                    try SiteOptimizationSettings.shared.saveScript(for: siteRule, name: name, source: source,
                        patterns: patterns, injectionTime: injectionTime)
                    dismiss()
                    return
                }
                _ = try await service.saveUserScriptResolvingRequirements(
                    id: scriptID,
                    fallbackName: name,
                    source: source,
                    explicitPatterns: patterns,
                    injectionTime: injectionTime,
                    explicitName: name,
                    saveDisabledCopy: cloudCopy
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct WebVideoDownloadExtensionView: View {
    @AppStorage(VideoPlaybackPreferences.showsWebDownloadControlsKey) private var showsVideoDownloadControls = true

    var body: some View {
        List {
            Section {
                Toggle(isOn: $showsVideoDownloadControls) {
                    SettingsRowLabel(icon: "arrow.down.circle", color: .orange,
                                     title: ToolText.text("web_video_download"))
                }.accessibilityIdentifier("extensions.video-download-details-toggle")
            } header: {
                Text(ToolText.text("builtin_extension"))
            } footer: {
                Text(ToolText.text("web_video_download_description"))
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(ToolText.text("web_video_download"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
