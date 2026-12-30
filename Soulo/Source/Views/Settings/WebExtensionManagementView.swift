import SwiftUI
import UniformTypeIdentifiers

struct LocalWebExtensionInstallView: View {
    let url: URL
    let onInstalled: (WebExtensionRecord) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: WebExtensionInstallPreview?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let preview {
                WebExtensionReviewView(preview: preview) { record in
                    HapticsManager.success()
                    onInstalled(record)
                }
            } else {
                NavigationStack {
                    Group {
                        if let errorMessage {
                            Form { Text(errorMessage) }
                        } else {
                            ProgressView()
                        }
                    }
                    .navigationTitle(AppLocalization.string(errorMessage == nil ? "userscript_permissions_title" : "extension_install_failed"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(AppLocalization.string(errorMessage == nil ? "cancel" : "done")) { dismiss() }
                        }
                    }
                }
            }
        }
        .task {
            guard preview == nil, errorMessage == nil else { return }
            let service = BrowserExtensionService.shared
            do {
                let prepared = try await service.previewWebExtension(from: url)
                if Task.isCancelled { service.discardWebExtensionPreview(prepared) }
                else { preview = prepared }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }
}

struct WebExtensionReviewView: View {
    let preview: WebExtensionInstallPreview
    var actionKey: String? = nil
    var pinsInstallAction = false
    var onInstalled: (WebExtensionRecord) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var access: WebExtensionAccess
    @State private var useForNewTabs: Bool
    @State private var isInstalling = false
    @State private var errorMessage: String?

    init(preview: WebExtensionInstallPreview, actionKey: String? = nil,
         pinsInstallAction: Bool = false, grantOptionalAccess: Bool = true,
         onInstalled: @escaping (WebExtensionRecord) -> Void) {
        self.preview = preview
        self.actionKey = actionKey
        self.pinsInstallAction = pinsInstallAction
        self.onInstalled = onInstalled
        _access = State(initialValue: grantOptionalAccess ? preview.reviewAccess : preview.access)
        _useForNewTabs = State(initialValue: preview.offersNewTab && preview.replacingID == nil
            && BrowserExtensionService.shared.newTabExtensionID == nil && !Self.hasCustomNewTab)
    }

    private static var hasCustomNewTab: Bool {
        UserDefaults.standard.bool(forKey: BrowserInitialPreferences.newTabsUseHomeKey)
            || CustomizationLibrary.shared.layouts[.newTab] != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(preview.name, value: preview.version.map { "v" + $0 } ?? "")
                    if let source = preview.sourceURL, let host = URL(string: source)?.host {
                        Label(host, systemImage: "globe").font(.caption).foregroundStyle(.secondary)
                    }
                } footer: { Text(AppLocalization.string("extension_review_access")) }
                if preview.offersNewTab && preview.replacingID == nil && !Self.hasCustomNewTab {
                    Section {
                        Toggle(isOn: $useForNewTabs) {
                            Label(ToolText.text("extension_new_tab_use"), systemImage: "plus.square")
                        }.accessibilityIdentifier("extensions.review-new-tab")
                    }
                }
                if preview.supportsPrivateBrowsing {
                    Section {
                        Toggle(AppLocalization.string("extension_run_in_private"), isOn: Binding(
                            get: { access.allowsPrivateBrowsing }, set: { access.privateBrowsingAllowed = $0 }
                        ))
                        .accessibilityIdentifier("extensions.review-private-browsing")
                    } footer: { Text(AppLocalization.string("extension_run_in_private_help")) }
                }
                Section(AppLocalization.string("userscript_permissions_title")) {
                    if preview.permissions.isEmpty { Text(AppLocalization.string("userscript_no_extra_permissions")) }
                    ForEach(preview.permissions, id: \.self) { name in
                        Toggle(name, isOn: Binding(get: { access.allowsPermission(name) }, set: { access.setPermission(name, allowed: $0) }))
                    }
                }
                Section(AppLocalization.string("userscript_access_title")) {
                    ForEach(preview.sites, id: \.self) { pattern in
                        Toggle(pattern, isOn: Binding(get: { access.sites[pattern].map { $0 > Date() } == true && access.deniedSites[pattern].map { $0 > Date() } != true },
                            set: { access.setSite(pattern, allowed: $0) }))
                            .font(.subheadline)
                    }
                }
                ExtensionDiagnosticsSection(messages: preview.warnings)
            }
            .navigationTitle(AppLocalization.string("userscript_permissions_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("cancel")) { dismiss() }.disabled(isInstalling)
                }
                if !pinsInstallAction {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(installTitle, action: install)
                            .accessibilityIdentifier("extensions.review-install")
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if pinsInstallAction {
                    Button(action: install) {
                        Text(installTitle).font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("extensions.review-install")
                    .frame(maxWidth: 620)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial)
                    .overlay(alignment: .top) { Divider() }
                }
            }
            .disabled(isInstalling)
            .overlay { if isInstalling { ProgressView() } }
        }
        .interactiveDismissDisabled(isInstalling)
        .onDisappear { BrowserExtensionService.shared.discardWebExtensionPreview(preview) }
        .alert(AppLocalization.string("extension_install_failed"), isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button(AppLocalization.string("done"), role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }

    private var installTitle: String {
        AppLocalization.string(actionKey ?? (preview.replacingID == nil ? "install" : "extension_update"))
    }

    private func install() {
        isInstalling = true
        Task { @MainActor in
            defer { isInstalling = false }
            do {
                let service = BrowserExtensionService.shared
                let record = try await service.installWebExtension(preview, access: access)
                if useForNewTabs, preview.offersNewTab, preview.replacingID == nil, !Self.hasCustomNewTab {
                    service.setNewTabExtension(record.id, enabled: true)
                }
                onInstalled(record)
                dismiss()
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

struct WebExtensionManagementView: View {
    let id: UUID
    var onOpenSource: ((URL) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ObservedObject private var service = BrowserExtensionService.shared
    @ObservedObject private var store = WebExtensionStoreInstallService.shared
    @AppStorage(BrowserInitialPreferences.newTabsUseHomeKey) private var usesHomeForNewTabs = false
    @State private var hostText = ""
    @State private var choosingFile = false
    @State private var preparation: Task<Void, Never>?
    @State private var checkingOnline = false
    @State private var updateMessage: String?
    @State private var preview: WebExtensionInstallPreview?
    @State private var reviewAction: String?
    @State private var errorMessage: String?
    @State private var confirmingDelete = false

    private var record: WebExtensionRecord? { service.webExtensions.first { $0.id == id } }
    private var access: WebExtensionAccess { service.webExtensionAccess(id) }

    var body: some View {
        Form {
            if let record {
                let details = service.webExtensionDetails(id)
                let permissions = Array(Set(details.permissions + Array(access.permissions.keys) + Array(access.deniedPermissions.keys))).sorted()
                let sites = Array(Set(details.sites + Array(access.sites.keys) + Array(access.deniedSites.keys))).sorted()
                Section {
                    Button { choosingFile = true } label: {
                        updateOption(AppLocalization.string("extension_choose_file"), icon: "folder.badge.plus")
                    }
                    .accessibilityIdentifier("extensions.management-update-file")
                    if let previous = record.previousVersion {
                        Button {
                            prepare(actionKey: "extension_rollback") { try await service.previewPreviousWebExtension(id) }
                        } label: {
                            updateOption(AppLocalization.string("extension_rollback"), icon: "arrow.uturn.backward",
                                         detail: previous.version.map { "v" + $0 } ?? previous.name)
                        }
                        .accessibilityIdentifier("extensions.management-rollback")
                    }
                }
                if service.webExtensionNewTabURL(for: id) != nil || service.newTabExtensionID == id {
                    Section {
                        Toggle(isOn: Binding(get: { service.newTabExtensionID == id }, set: { enabled in
                            service.setNewTabExtension(id, enabled: enabled)
                        })) {
                            Label(AppLocalization.string("tab_new_tab"), systemImage: "plus.square")
                        }
                        .disabled(usesHomeForNewTabs)
                        .accessibilityIdentifier("extensions.management-new-tab")
                    } footer: {
                        if usesHomeForNewTabs { Text(FeatureText.text("new_tabs_use_home_description")) }
                    }
                }
                if details.supportsPrivateBrowsing {
                    Section {
                        Toggle(AppLocalization.string("extension_run_in_private"), isOn: Binding(
                            get: { access.allowsPrivateBrowsing }, set: { allowed in update { $0.privateBrowsingAllowed = allowed } }
                        ))
                        .accessibilityIdentifier("extensions.management-private-browsing")
                    } footer: { Text(AppLocalization.string("extension_run_in_private_help")) }
                }
                Section(AppLocalization.string("userscript_permissions_title")) {
                    ForEach(permissions, id: \.self) { name in
                        Toggle(name, isOn: Binding(get: { access.allowsPermission(name) }, set: { allowed in
                            update { $0.setPermission(name, allowed: allowed) }
                        }))
                    }
                }
                Section(AppLocalization.string("userscript_access_title")) {
                    ForEach(sites, id: \.self) { pattern in
                        Toggle(pattern, isOn: Binding(get: {
                            access.sites[pattern].map { $0 > Date() } == true && access.deniedSites[pattern].map { $0 > Date() } != true
                        }, set: { allowed in update { $0.setSite(pattern, allowed: allowed) } }))
                        .font(.subheadline)
                    }
                }
                Section(AppLocalization.string("extension_blocked_sites")) {
                    ForEach(access.blockedHosts.sorted(), id: \.self) { host in
                        HStack {
                            Text(host)
                            Spacer()
                            Button(role: .destructive) { update { $0.blockedHosts.remove(host) } } label: {
                                Image(systemName: "minus.circle")
                            }.accessibilityLabel(AppLocalization.string("delete"))
                        }
                    }
                    HStack {
                        TextField("example.com", text: $hostText)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("extensions.block-host")
                        Button {
                            guard let host = WebExtensionAccess.normalizedHost(hostText) else { return }
                            update { $0.blockedHosts.insert(host) }; hostText = ""
                        } label: { Image(systemName: "plus.circle.fill") }
                        .disabled(WebExtensionAccess.normalizedHost(hostText) == nil)
                        .accessibilityLabel(AppLocalization.string("confirm"))
                    }
                }
                ExtensionDiagnosticsSection(messages: service.webExtensionDiagnostics(id))
                Section {
                    Button(AppLocalization.string("delete"), role: .destructive) { confirmingDelete = true }
                        .accessibilityIdentifier("extensions.management-delete")
                }
            }
        }
        .navigationTitle(record?.name ?? AppLocalization.string("extension_manage"))
        .navigationBarTitleDisplayMode(.inline)
        .disabled(preparation != nil || service.loadingWebExtensions.contains(id))
        .safeAreaInset(edge: .top, spacing: 0) {
            if let record { updateHeader(record) }
        }
        .overlay { if preparation != nil && !checkingOnline { ProgressView() } }
        .onDisappear { preparation?.cancel() }
        .fileImporter(isPresented: $choosingFile,
            allowedContentTypes: [.folder, .zip, UTType(filenameExtension: "xpi") ?? .data, UTType(filenameExtension: "crx") ?? .data]) { result in
            switch result {
            case .success(let url): prepare { try await service.previewWebExtension(from: url, replacing: id) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { errorMessage = error.localizedDescription }
            }
        }
        .sheet(item: $preview, onDismiss: { reviewAction = nil }) { item in
            WebExtensionReviewView(preview: item, actionKey: reviewAction) { _ in }
        }
        .alert(AppLocalization.string("save_failed"), isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button(AppLocalization.string("done"), role: .cancel) {} } message: { Text(errorMessage ?? "") }
        .confirmationDialog(AppLocalization.string("delete"), isPresented: $confirmingDelete) {
            Button(AppLocalization.string("delete"), role: .destructive) {
                service.deleteWebExtension(id)
                if service.webExtensions.contains(where: { $0.id == id }) {
                    errorMessage = service.webExtensionErrors[id] ?? AppLocalization.string("save_failed")
                } else { dismiss() }
            }
        } message: {
            Text(CloudDeletionNotice.message(AppAccessibility.formatted("userscript_delete_message", record?.name ?? ""),
                                             for: record.map(service.isLocalCloudPackage) == true ? .packages : .extensions))
        }
    }

    private func updateHeader(_ record: WebExtensionRecord) -> some View {
        let updateSource = WebExtensionStoreInstallService.updateSource(for: record)
        let detailsURL = WebExtensionStoreInstallService.updateDetailsURL(for: record.sourceURL)
        let sourceHost = detailsURL?.host ?? record.sourceURL.flatMap(URL.init(string:))?.host
        return AddOnUpdateHeader(symbol: "puzzlepiece.extension", version: record.version, sourceHost: sourceHost,
            onOpenSource: detailsURL.map { url in
                { if let onOpenSource { onOpenSource(url) } else { openURL(url) } }
            },
            status: updateMessage, actionID: "extensions.management-check-update", statusID: "extensions.management-update-status",
            checking: checkingOnline || store.updating.contains(id),
            actionDisabled: preparation != nil || service.loadingWebExtensions.contains(id),
            onCheck: updateSource.map { _ in { updateFromStore(record) } })
    }

    private func updateFromStore(_ record: WebExtensionRecord) {
        guard preparation == nil else { return }
        checkingOnline = true
        updateMessage = nil
        preparation = Task { @MainActor in
            defer { preparation = nil; checkingOnline = false }
            do {
                let updated = try await store.applyStoreUpdate(for: record.id)
                updateMessage = WebExtensionUpdateStatus.message(from: record, to: updated)
            } catch {
                if !Task.isCancelled { updateMessage = error.localizedDescription }
            }
        }
    }

    private func updateOption(_ title: String, icon: String, detail: String? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.callout.weight(.medium))
                .foregroundStyle(Color.themePrimary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.primary)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 34)
        .contentShape(Rectangle())
    }

    private func update(_ change: (inout WebExtensionAccess) -> Void) {
        var next = access; change(&next)
        do { try service.setWebExtensionAccess(next, id: id) } catch { errorMessage = error.localizedDescription }
    }

    private func prepare(actionKey: String? = nil,
                         _ operation: @escaping () async throws -> WebExtensionInstallPreview) {
        guard preparation == nil else { return }
        updateMessage = nil
        preparation = Task { @MainActor in
            defer { preparation = nil }
            do {
                let item = try await operation()
                if Task.isCancelled {
                    service.discardWebExtensionPreview(item)
                } else {
                    reviewAction = actionKey
                    preview = item
                }
            } catch is CancellationError {
                if !Task.isCancelled { updateMessage = ToolText.text("userscript_update_changed") }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }
}

enum WebExtensionUpdateStatus {
    static func message(from record: WebExtensionRecord, to updated: WebExtensionRecord?) -> String {
        message(from: record.version, to: updated?.version)
    }

    static func message(from previous: String?, to next: String?) -> String {
        guard let next else { return ToolText.text("userscript_update_latest") }
        return "\(previous.map { "v" + $0 } ?? "—") → v\(next)"
    }
}

struct AddOnUpdateHeader: View {
    let symbol: String
    let version: String?
    var nextVersion: String? = nil
    var sourceHost: String? = nil
    var onOpenSource: (() -> Void)? = nil
    var status: String? = nil
    let actionID: String
    let statusID: String
    var checking = false
    var actionDisabled = false
    let onCheck: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    identity
                    Spacer(minLength: 0)
                    checkButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    identity
                    checkButton
                }
            }
            if let status {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(statusID)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var identity: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.themePrimary)
                .frame(width: 34, height: 34)
                .background(Color.themePrimary.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            if let onOpenSource {
                Button(action: onOpenSource) { versionDetails }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.themePrimary)
                    .accessibilityIdentifier("extensions.management-store-page")
            } else {
                versionDetails
            }
        }
    }

    private var versionDetails: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(version.map { "v" + $0 } ?? AppLocalization.string("version"))
                if let nextVersion {
                    Image(systemName: "arrow.right").imageScale(.small).accessibilityHidden(true)
                    Text("v" + nextVersion).foregroundStyle(Color.themePrimary)
                }
                if onOpenSource != nil {
                    Image(systemName: "arrow.up.right").font(.caption2.weight(.semibold)).accessibilityHidden(true)
                }
            }
            .font(.subheadline.weight(.semibold).monospacedDigit())
            if let sourceHost {
                Text(sourceHost).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .frame(minHeight: onOpenSource == nil ? 0 : 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var checkButton: some View {
        if let onCheck {
            Button(action: onCheck) {
                HStack(spacing: 6) {
                    if checking { ProgressView().controlSize(.small) }
                    else { Image(systemName: nextVersion == nil ? "arrow.clockwise" : "arrow.down.circle") }
                    Text(nextVersion == nil ? ToolText.text("userscript_check_updates") : AppLocalization.string("extension_update"))
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(Color.themePrimary)
            .disabled(actionDisabled || checking)
            .accessibilityIdentifier(actionID)
        }
    }
}

private struct ExtensionDiagnosticsSection: View {
    let messages: [String]
    var body: some View {
        if !messages.isEmpty {
            Section(AppLocalization.string("extension_diagnostics")) {
                ForEach(Array(Set(messages)).sorted(), id: \.self) { message in
                    Label(detail(message), systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }
    private func detail(_ message: String) -> String {
        switch message {
        case "commands": AppLocalization.string("extension_limit_commands")
        case "offscreen", "offscreen: AUDIO_PLAYBACK": AppLocalization.string("extension_limit_offscreen")
        case "notifications", "notifications: onClicked / onClosed": AppLocalization.string("extension_limit_notifications")
        default: message
        }
    }
}
