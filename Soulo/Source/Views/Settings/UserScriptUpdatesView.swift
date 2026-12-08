import SwiftUI

struct UserScriptUpdatesView: View {
    var onOpenSource: ((URL) -> Void)?
    @ObservedObject private var service = BrowserExtensionService.shared
    @ObservedObject private var store = WebExtensionStoreInstallService.shared
    @AppStorage(WebExtensionStoreInstallService.automaticUpdatesKey) private var automaticUpdates = false
    @State private var updates: [UUID: UserScriptUpdatePreview] = [:]
    @State private var messages: [UUID: String] = [:]
    @State private var checking: UUID?
    @State private var task: Task<Void, Never>?
    @State private var review: UserScriptUpdatePreview?
    @State private var managedExtensionID: UUID?
    private var scripts: [UserScriptRecord] {
        service.userScripts.filter { $0.isBuiltIn != true }
    }
    private var extensions: [WebExtensionRecord] {
        BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled ? service.webExtensions : []
    }
    private var checkableExtensions: [WebExtensionRecord] {
        extensions.filter { WebExtensionStoreInstallService.storeUpdateSource(for: $0.sourceURL) != nil && !store.updating.contains($0.id) }
    }
    private var checkableScripts: [UserScriptRecord] {
        scripts.filter { UserScriptUpdateLoader.checkURL(for: $0) != nil }
    }

    var body: some View {
        List {
            if #available(iOS 18.4, *), BrowserExtensionFeatureAvailability.standardWebExtensionsEnabled {
                Section {
                    Toggle(ToolText.text("extensions_auto_update"), isOn: $automaticUpdates)
                        .accessibilityIdentifier("extensions.automatic-updates")
                }
            }
            if !extensions.isEmpty {
                Section(AppLocalization.string("web_extensions")) {
                    ForEach(extensions, content: extensionRow)
                }
            }
            if !scripts.isEmpty {
                Section {
                    ForEach(scripts) { script in
                        Button {
                            if let update = updates[script.id] { review = update }
                            else { check([script], showReview: true) }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(script.name).foregroundStyle(.primary)
                                    if let version = script.version { Text("v" + version).font(.caption).foregroundStyle(.secondary) }
                                    if let message = messages[script.id] {
                                        Text(message).font(.footnote).foregroundStyle(.secondary)
                                    } else if UserScriptUpdateLoader.checkURL(for: script) == nil {
                                        Text(ToolText.text("userscript_update_no_url")).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if checking == script.id { ProgressView() }
                                else if updates[script.id] != nil || service.availableUserScriptUpdateVersions[script.id] != nil { Text(LanguageManager.shared.localizedString("extension_update")) }
                                else { Image(systemName: "arrow.clockwise") }
                            }.frame(minHeight: 44)
                        }
                        .disabled(checking != nil || UserScriptUpdateLoader.checkURL(for: script) == nil)
                        .accessibilityIdentifier("userscripts.update.check." + script.id.uuidString)
                    }
                } footer: { Text(ToolText.text("userscript_update_manual_hint")) }
            }
        }
        .overlay {
            if extensions.isEmpty && scripts.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension").font(.title)
                    Text(AppLocalization.string("extensions_empty")).font(.headline)
                }
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(ToolText.text("userscript_check_updates"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(ToolText.text("userscript_check_updates")) {
                    check(checkableScripts, extensions: checkableExtensions, showReview: false)
                }
                .disabled(checking != nil || (checkableScripts.isEmpty && checkableExtensions.isEmpty))
                .accessibilityIdentifier("userscripts.update.check-all")
            }
        }
        .sheet(item: $review) { preview in
            UserScriptUpdateReviewView(preview: preview) { record in
                updates[record.id] = nil
                messages[record.id] = ToolText.text("userscript_update_latest")
            }
        }
        .compatibleNavigationDestination(item: $managedExtensionID) { id in
            WebExtensionManagementView(id: id, onOpenSource: onOpenSource)
        }
        .onDisappear { task?.cancel() }
    }

    private func extensionRow(_ record: WebExtensionRecord) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(record.name).foregroundStyle(.primary)
                if let version = record.version { Text("v" + version).font(.caption).foregroundStyle(.secondary) }
                if let message = messages[record.id] {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("extensions.update.status." + record.id.uuidString)
                }
            }
            Spacer(minLength: 0)
            if WebExtensionStoreInstallService.storeUpdateSource(for: record.sourceURL) != nil {
                Button {
                    check([], extensions: [record], showReview: false)
                } label: {
                    if checking == record.id || store.updating.contains(record.id) { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .buttonStyle(.borderless)
                .frame(minWidth: 36, minHeight: 44)
                .disabled(checking != nil || store.updating.contains(record.id))
                .accessibilityLabel(ToolText.text("userscript_check_updates"))
                .accessibilityIdentifier("extensions.update.check." + record.id.uuidString)
            }
            Button { managedExtensionID = record.id } label: {
                Image(systemName: "info.circle").foregroundStyle(Color.themePrimary)
            }
            .buttonStyle(.borderless)
            .frame(minWidth: 36, minHeight: 44)
            .accessibilityLabel(AppLocalization.string("extension_manage"))
            .accessibilityIdentifier("extensions.update.manage." + record.id.uuidString)
        }
        .frame(minHeight: 44)
    }

    private func check(_ scripts: [UserScriptRecord], extensions: [WebExtensionRecord] = [], showReview: Bool) {
        guard checking == nil, let firstID = extensions.first?.id ?? scripts.first?.id else { return }
        checking = firstID
        task = Task { @MainActor in
            defer { checking = nil; task = nil }
            for record in extensions {
                guard !Task.isCancelled else { return }
                guard !store.updating.contains(record.id) else { continue }
                checking = record.id
                messages[record.id] = nil
                do {
                    let updated = try await store.applyStoreUpdate(for: record.id)
                    messages[record.id] = WebExtensionUpdateStatus.message(from: record, to: updated)
                } catch {
                    guard !Task.isCancelled else { return }
                    messages[record.id] = error.localizedDescription
                }
            }
            for script in scripts {
                guard !Task.isCancelled else { return }
                checking = script.id
                do {
                    let result = try await service.previewUserScriptUpdate(script.id)
                    updates[script.id] = result
                    messages[script.id] = result == nil ? ToolText.text("userscript_update_latest") : nil
                    if showReview { review = result }
                } catch is CancellationError { return }
                catch { messages[script.id] = error.localizedDescription }
            }
        }
    }
}

struct UserScriptUpdateReviewView: View {
    let preview: UserScriptUpdatePreview
    let onUpdated: (UserScriptRecord) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(preview.metadata.name ?? preview.installed.name).font(.headline)
                    Text("\(preview.installed.version ?? "—") → \(preview.metadata.version ?? "—")").monospacedDigit()
                    if let description = preview.metadata.description { Text(description).font(.subheadline).foregroundStyle(.secondary) }
                }
                Section(LanguageManager.shared.localizedString("userscript_access_title")) {
                    Text(preview.metadata.patterns.isEmpty ? LanguageManager.shared.localizedString("userscript_access_all_sites") : preview.metadata.patterns.joined(separator: "\n"))
                    if !preview.metadata.excludePatterns.isEmpty { Text(preview.metadata.excludePatterns.joined(separator: "\n")).foregroundStyle(.secondary) }
                }
                Section(LanguageManager.shared.localizedString("userscript_permissions_title")) {
                    Text(preview.metadata.grants.isEmpty ? LanguageManager.shared.localizedString("userscript_no_extra_permissions") : preview.metadata.grants.joined(separator: ", "))
                    if !preview.metadata.connectDomains.isEmpty { Text(preview.metadata.connectDomains.joined(separator: ", ")) }
                }
                if !preview.metadata.requiredURLs.isEmpty {
                    Section(LanguageManager.shared.localizedString("userscript_external_requirements")) {
                        Text(preview.metadata.requiredURLs.joined(separator: "\n"))
                    }
                }
                Section {
                    DisclosureGroup(LanguageManager.shared.localizedString("userscript_code")) {
                        ScrollView(.horizontal) {
                            Text(preview.source).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    Text(preview.sourceURL.absoluteString).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let error { Text(error).foregroundStyle(.red) }
                Button {
                    guard !saving else { return }; saving = true
                    Task { @MainActor in
                        defer { saving = false }
                        do {
                            let record = try await BrowserExtensionService.shared.applyUserScriptUpdate(preview)
                            onUpdated(record); dismiss()
                        } catch is CancellationError { error = ToolText.text("userscript_update_changed") }
                        catch { self.error = error.localizedDescription }
                    }
                } label: {
                    HStack {
                        if saving { ProgressView().tint(.white) }
                        Text(LanguageManager.shared.localizedString("extension_update"))
                    }.frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("userscripts.update.install")
            }
            .disabled(saving)
            .navigationTitle(LanguageManager.shared.localizedString("extension_update"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(LanguageManager.shared.localizedString("cancel")) { dismiss() }.disabled(saving) }
        }
        .interactiveDismissDisabled(saving)
    }
}
