import SwiftUI

@MainActor enum CloudDeletionNotice {
    static var warning: String { FeatureText.text("This deletion also syncs to your other devices.") }
    static var bookmarks: Bool { UserDefaults.standard.bool(forKey: BookmarkCloudSyncService.enabledKey) }
    static var history: Bool { enabled(.searches) || enabled(.visits) }

    static func enabled(_ kind: CloudDataKind) -> Bool {
        let defaults = UserDefaults.standard
        if kind == .visits && defaults.bool(forKey: BrowsingHistoryExitPolicy.preferenceKey) { return false }
        if kind == .packages && !defaults.bool(forKey: CloudDataKind.extensions.key) { return false }
        return defaults.bool(forKey: kind.key)
    }

    static func message(_ detail: String, for kind: CloudDataKind) -> String {
        message(detail, show: enabled(kind))
    }

    static func message(_ detail: String, show: Bool) -> String {
        show ? [detail, warning].filter { !$0.isEmpty }.joined(separator: "\n\n") : detail
    }
}

struct CloudDataSection: View {
    @ObservedObject private var data = CloudDataSync.shared
    @ObservedObject private var settings = CloudSyncService.shared
    @ObservedObject private var bookmarks = BookmarkCloudSyncService.shared
    @AppStorage(BookmarkCloudSyncService.enabledKey) private var syncBookmarks = false
    @AppStorage(AppConstants.StorageKeys.iCloudSyncEnabled) private var syncSettings = false
    @AppStorage(BrowsingHistoryExitPolicy.preferenceKey) private var clearVisits = false
    @State private var selectedPhoto: CloudPhoto?
    @State private var refreshing = false

    private var busy: Bool { refreshing || bookmarks.isSynchronizing || data.busy }
    private var hasIssue: Bool {
        !data.issues.isEmpty || (syncSettings && settings.hasSyncIssue) || (syncBookmarks && bookmarks.hasSyncIssue)
    }

    // Local packages are an option under extensions, not a ninth category.
    private var categoryCount: Int { CloudDataKind.allCases.filter { $0 != .packages }.count + 1 }
    private var enabledCount: Int {
        var count = data.enabled.subtracting([.preferences, .packages]).count
        if clearVisits && data.enabled.contains(.visits) { count -= 1 }
        return count + (syncSettings ? 1 : 0) + (syncBookmarks ? 1 : 0)
    }

    private var warning: String? {
        if data.needsAccountReview { return "cloud_account_review" }
        if data.accountChanged { return "cloud_account_changed" }
        guard enabledCount > 0 else { return nil }
        if data.accountUnavailable { return "cloud_paused" }
        if hasIssue { return "cloud_pending" }
        if !data.installFailures.isEmpty { return "extension_install_failed" }
        return nil
    }

    @State private var confirmAccountReset = false
    @State private var lastManualCheck: Date?
    private var lastCheck: Date? {
        guard enabledCount > 0, !busy, warning == nil,
              !data.phases.values.contains(where: { $0 != .complete }) else { return nil }
        return [data.lastCompleted, lastManualCheck].compactMap { $0 }.max()
    }
    private var overview: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { summaryTitle; Spacer(); syncAction }
                VStack(alignment: .leading, spacing: 8) { summaryTitle; syncAction }
            }
            if let warning {
                Text(warning == "extension_install_failed" ? data.installationWarning : AppLocalization.string(warning))
                    .font(.subheadline).foregroundStyle(.primary)
                    .accessibilityIdentifier("settings.icloud-warning")
            }
            if let date = lastCheck {
                HStack(spacing: 6) {
                    Text(AppLocalization.string("cloud_last_check"))
                    Text(date, format: .dateTime.month().day().hour().minute())
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            Text(AppLocalization.string("cloud_setup_hint"))
                .font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.backups.explanation")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
        .onCompatibleChange(of: enabledCount) { _, _ in lastManualCheck = nil }
        .confirmationDialog(AppLocalization.string("confirm"), isPresented: $confirmAccountReset, titleVisibility: .visible) {
            Button(AppLocalization.string("confirm"), role: .destructive) { data.resetUnverifiedAccount() }
            Button(AppLocalization.string("cancel"), role: .cancel) {}
        } message: { Text(AppLocalization.string("cloud_account_review")) }
    }

    private var summaryTitle: some View {
        HStack(spacing: 12) {
            Image(systemName: warning == nil ? "icloud.fill" : "exclamationmark.icloud.fill")
                .font(.title2).frame(width: 32)
                .foregroundStyle(warning == nil ? Color.themePrimary : Color.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("iCloud").font(.headline)
                Text(AppLocalization.string("accessibility_enabled") + " \(enabledCount)/\(categoryCount)")
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.icloud-summary")
    }

    @ViewBuilder private var syncAction: some View {
        if data.needsAccountReview {
            Button(AppLocalization.string("confirm"), role: .destructive) { confirmAccountReset = true }
                .buttonStyle(.bordered)
        } else if enabledCount > 0 {
            Button(action: synchronize) {
                HStack(spacing: 6) {
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.triangle.2.circlepath") }
                    Text(AppLocalization.string(busy ? "cloud_checking" : warning == nil ? "cloud_sync_now" : "retry"))
                }
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: 32)
            }
            .buttonStyle(.bordered)
            .disabled(busy)
            .accessibilityIdentifier("settings.icloud-now")
        }
    }

    var body: some View {
        Section {
            overview
            CloudExtensionStatusLink()
        }
        .tint(Color.themePrimary)
        Section {
            Toggle(isOn: Binding(get: { syncSettings }, set: { settings.setEnabled($0) })) {
                label("gearshape.fill", "settings", detail: AppLocalization.string("icloud_settings_sync_desc"),
                      phase: syncSettings && settings.hasSyncIssue ? .failed : phase(.preferences))
            }
            .accessibilityIdentifier("settings.icloud-sync")
            Toggle(isOn: Binding(get: { syncBookmarks }, set: { bookmarks.setEnabled($0) })) {
                label(HomeToolbarAction.bookmarks.listSymbol, "bookmarks", detail: AppLocalization.string("cloud_bookmarks_hint"),
                      phase: bookmarkPhase)
            }
            .accessibilityIdentifier("settings.icloud-bookmarks")
            toggle(.tabs, "square.on.square", "browser_tabs", tabHint)
            toggle(.wallpapers, "photo.fill", "settings_wallpaper", AppLocalization.string("cloud_wallpaper_hint"))
        }
        .tint(Color.themePrimary)
        if !data.photos.isEmpty {
            Section {
                ForEach(data.photos) { photo in
                    Button { selectedPhoto = photo } label: {
                        SettingsRowLabel(icon: "photo", color: .themePrimary,
                                         title: AppLocalization.string("wallpaper_custom"),
                                         description: AppLocalization.string("appearance_" + photo.appearance))
                    }
                }
            } header: { Text(AppLocalization.string("cloud_other_devices")) }
            .sheet(item: $selectedPhoto) { photo in CloudPhotoPreview(photo: photo) }
        }
        Section {
            toggle(.extensions, "puzzlepiece.extension.fill", "userscripts", AppLocalization.string("cloud_addons_hint"))
            if data.enabled.contains(.extensions) {
                toggle(.packages, "shippingbox.fill", "cloud_packages_title", AppLocalization.string("cloud_extension_files"))
            }
        }
        .tint(Color.themePrimary)
        Section {
            toggle(.playback, "play.rectangle.fill", "web_video_history",
                   data.playbackFailure?.message ?? AppLocalization.string("cloud_playback_hint"))
            toggle(.searches, "magnifyingglass", "search_history")
            toggle(.visits, "clock.fill", "cloud_visits", clearVisits ? AppLocalization.string("cloud_visits_paused") : nil)
                .disabled(clearVisits)
        } header: {
            Text(AppLocalization.string("library_history_tab")).textCase(nil)
        } footer: {
            Text(AppLocalization.string("cloud_merge_hint")).fixedSize(horizontal: false, vertical: true)
        }
        .tint(Color.themePrimary)
    }

    private var tabHint: String {
        let hint = AppLocalization.string("cloud_tabs_hint")
        let notice = AppLocalization.string("cloud_tab_close_notice")
        return hint + (hint.hasSuffix("。") ? "" : " ") + notice
    }

    private var bookmarkPhase: CloudTransferPhase? {
        guard syncBookmarks, !data.accountUnavailable else { return nil }
        if bookmarks.isSynchronizing { return .checking }
        return bookmarks.hasSyncIssue ? .failed : nil
    }

    private func phase(_ kind: CloudDataKind) -> CloudTransferPhase? {
        guard data.enabled.contains(kind), !data.accountUnavailable, !(kind == .visits && clearVisits) else { return nil }
        if data.issues.contains(kind) { return .failed }
        return data.phases[kind]
    }

    private func label(_ icon: String, _ title: String, detail: String?, phase: CloudTransferPhase?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconBadge(systemName: icon, color: .themePrimary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                let name = Text(AppLocalization.string(title)).font(.body)
                if let phase, phase != .complete {
                    let status = Label(phase.title, systemImage: phase.symbol)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(phase == .failed ? Color.orange : Color.themePrimary)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { name; status }
                        VStack(alignment: .leading, spacing: 4) { name; status }
                    }
                } else { name }
                if let detail, !detail.isEmpty {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 44 }
    }

    private func toggle(_ kind: CloudDataKind, _ icon: String, _ title: String, _ detail: String? = nil) -> some View {
        let active = data.enabled.contains(kind) && !(kind == .visits && clearVisits)
        return Toggle(isOn: Binding(get: { active }, set: { data.setEnabled($0, for: kind) })) {
            label(icon, title, detail: detail, phase: phase(kind))
        }
        .accessibilityIdentifier("settings.icloud-" + kind.rawValue)
    }

    private func synchronize() {
        refreshing = true
        Task { @MainActor in
            defer { refreshing = false }
            if syncSettings { settings.refresh(); settings.flushUpload() }
            if syncBookmarks { await bookmarks.synchronizeNow() }
            await data.synchronizeNow(retryInstallations: true)
            if warning == nil { lastManualCheck = Date() }
        }
    }
}

private extension CloudTransferPhase {
    var symbol: String {
        switch self {
        case .queued: "clock"
        case .checking: "arrow.triangle.2.circlepath"
        case .downloading: "icloud.and.arrow.down"
        case .uploading: "icloud.and.arrow.up"
        case .complete: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        }
    }
    var title: String {
        switch self {
        case .queued: AppLocalization.string("cloud_waiting")
        case .checking: AppLocalization.string("cloud_checking")
        case .uploading: AppLocalization.string("cloud_uploading")
        case .downloading: AppLocalization.string("downloads_in_progress")
        case .complete: AppLocalization.string("downloads_finished")
        case .failed: AppLocalization.string("downloads_failed")
        }
    }
}

struct CloudExtensionStatusLink: View {
    @ObservedObject private var data = CloudDataSync.shared

    var body: some View {
        if data.enabled.contains(.extensions) {
            NavigationLink {
                CloudExtensionProgress()
            } label: {
                SettingsRowLabel(icon: "icloud", color: .themePrimary, title: AppLocalization.string("cloud_extension_progress"),
                                 description: data.extensionSummary)
            }
            .accessibilityIdentifier("settings.icloud-extension-progress")
        }
    }
}

private extension CloudDataSync {
    var proposals: [CloudExtension] { extensions + packages }
    var eligibleCount: Int {
        extensionRows.filter { $0.source == .link || ($0.source == .package && enabled.contains(.packages)) }.count
    }
    var uploadedCount: Int {
        extensionRows.filter { row in
            switch row.source {
            case .link: uploadedInventories.contains(.extensions)
            case .package: uploadedInventories.contains(.packages)
            case .missing, .unsupported: false
            }
        }.count
    }

    var installationWarning: String {
        let title = AppLocalization.string("extension_install_failed")
        guard let item = proposals.first(where: { installFailures[$0.id] != nil }),
              let failure = installFailures[item.id] else { return title }
        return title + " · " + item.name + "\n" + failure.message
    }

    var extensionSummary: String {
        let kinds: [CloudDataKind] = enabled.contains(.packages) ? [.extensions, .packages] : [.extensions]
        var parts = [String]()
        if let installingExtension { parts.append(AppLocalization.string("extension_installing_short") + " " + installingExtension) }
        else if accountUnavailable { parts.append(AppLocalization.string("cloud_waiting")) }
        else {
            let states = kinds.map { phases[$0] ?? .queued }
            if let state = states.first(where: { $0 != .complete }) { parts.append(state.title) }
        }
        if eligibleCount > 0, !accountUnavailable {
            parts.append("\(AppLocalization.string("cloud_uploaded")) \(uploadedCount)/\(eligibleCount)")
        } else if extensionRows.isEmpty && proposals.isEmpty && !busy && parts.isEmpty {
            parts.append(AppLocalization.string("extensions_empty"))
        }
        let excluded = extensionRows.count - eligibleCount
        if excluded > 0 { parts.append(AppLocalization.string("cloud_excluded") + " \(excluded)") }
        let received = extensionRows.filter(\.received).count
        if received > 0 { parts.append("\(AppLocalization.string("cloud_other_devices")) \(received)") }
        if !installFailures.isEmpty {
            parts.append("\(AppLocalization.string("extension_install_failed")) \(installFailures.count)")
        }
        let reviewCount = proposals.filter { installFailures[$0.id] == nil }.count
        if reviewCount > 0 && installingExtension == nil { parts.append("\(AppLocalization.string("cloud_review")) \(reviewCount)") }
        return parts.joined(separator: " · ")
    }

    func status(of row: CloudExtensionRow) -> String {
        let kind: CloudDataKind
        switch row.source {
        case .missing: return AppLocalization.string("cloud_missing_package")
        case .unsupported: return AppLocalization.string("web_extension_invalid")
        case .link: kind = .extensions
        case .package:
            guard enabled.contains(.packages) else {
                return AppLocalization.string("cloud_packages_title") + " · " + AppLocalization.string("accessibility_disabled")
            }
            kind = .packages
        }
        if accountUnavailable { return AppLocalization.string("cloud_waiting") }
        if uploadedInventories.contains(kind) { return AppLocalization.string("cloud_uploaded") }
        if phases[kind] == .complete { return AppLocalization.string("cloud_waiting") }
        return (phases[kind] ?? .queued).title
    }
}

private struct CloudExtensionProgress: View {
    @ObservedObject private var data = CloudDataSync.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selectedExtension: CloudExtension?

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(data.extensionSummary).font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("icloud.extensions.summary")
                    if data.eligibleCount > 0, !data.accountUnavailable {
                        ProgressView(value: Double(data.uploadedCount), total: Double(data.eligibleCount))
                            .accessibilityLabel(AppLocalization.string("cloud_uploaded"))
                    } else if data.busy { ProgressView() }
                    if data.accountUnavailable {
                        Text(AppLocalization.string(data.needsAccountReview ? "cloud_account_review" : "cloud_paused")).font(.footnote).foregroundStyle(.secondary)
                    } else if !data.issues.isDisjoint(with: [.extensions, .packages]) {
                        Text(AppLocalization.string("cloud_pending")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                Button { data.refreshExtensions(retryFailed: true) } label: {
                    Label(AppLocalization.string(data.accountUnavailable || !data.installFailures.isEmpty || !data.issues.isDisjoint(with: [.extensions, .packages]) ? "retry" : "cloud_sync_now"), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(data.busy)
                .accessibilityIdentifier("icloud.extensions.refresh")
            } footer: { Text(AppLocalization.string("cloud_upload_hint")) }
            if !data.proposals.isEmpty {
                Section(AppLocalization.string("cloud_other_devices") + " · " + AppLocalization.string("cloud_review")) {
                    ForEach(data.proposals) { item in
                        Button { selectedExtension = item } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                SettingsRowLabel(icon: item.script == nil ? "puzzlepiece.extension" : "chevron.left.forwardslash.chevron.right",
                                                 color: .themePrimary, title: item.name,
                                                 description: [item.version, item.storePage?.host].compactMap { $0 }.joined(separator: " · "))
                                if let failure = data.installFailures[item.id] {
                                    Label(failure.message, systemImage: "exclamationmark.triangle")
                                        .font(.footnote).foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            }
            if !data.extensionRows.isEmpty {
                Section(AppLocalization.string("userscripts_installed")) {
                    ForEach(data.extensionRows) { row in
                        let label = VStack(alignment: .leading, spacing: 4) {
                            Text(row.name)
                            Text(row.received ? AppLocalization.string("cloud_other_devices") + " · " + data.status(of: row) : data.status(of: row))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if row.source == .missing {
                            NavigationLink { WebExtensionManagementView(id: row.id) } label: { label }
                        } else { label }
                    }
                }
            }
        }
        .navigationTitle(AppLocalization.string("cloud_extension_progress"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { data.refreshExtensions() }
        .onCompatibleChange(of: data.enabled.contains(.extensions)) { _, enabled in
            if !enabled { selectedExtension = nil; dismiss() }
        }
        .onCompatibleChange(of: data.accountUnavailable) { _, unavailable in
            if unavailable { selectedExtension = nil }
        }
        .sheet(item: $selectedExtension) { item in
            if let source = item.script {
                NavigationStack {
                    UserScriptEditorView(script: UserScriptRecord(name: item.name, source: source,
                        matchPatterns: item.patterns ?? [], injectionTime: item.injection ?? .documentEnd, isEnabled: false),
                        cloudCopy: true)
                }
            } else { CloudExtensionReview(item: item) }
        }
    }
}

private struct CloudPhotoPreview: View {
    let photo: CloudPhoto
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var saving = false
    @State private var error = false

    var body: some View {
        NavigationStack {
            VStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16))
                } else { ProgressView() }
                Button(AppLocalization.string("cloud_use_photo")) {
                    guard let slot = WallpaperAppearance(rawValue: photo.appearance), !saving else { return }
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await CloudDataSync.shared.usePhoto(photo, for: slot)
                            WallpaperManager.shared.source = .photo
                            dismiss()
                        } catch { self.error = true }
                    }
                }
                .disabled(image == nil || saving)
                .buttonStyle(.borderedProminent)
            }
            .padding()
            .navigationTitle(AppLocalization.string("appearance_" + photo.appearance))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(AppLocalization.string("cancel")) { dismiss() } } }
            .alert(AppLocalization.string("save_failed"), isPresented: $error) { Button(AppLocalization.string("done")) {} }
            .task {
                let data = photo.data
                let decoded = await Task.detached(priority: .userInitiated) {
                    WallpaperImageDecoder.decode(data, targetPixels: CGSize(width: 900, height: 1200))
                }.value
                if let decoded { image = UIImage(cgImage: decoded) } else { error = true }
            }
        }
    }
}

private struct CloudExtensionReview: View {
    let item: CloudExtension
    @Environment(\.dismiss) private var dismiss
    @State private var preview: WebExtensionInstallPreview?
    @State private var failure: String?
    @State private var marketWork: MarketWorkDetail?

    var body: some View {
        Group {
            if let preview {
                WebExtensionReviewView(preview: preview) { record in
                    if let marketWork { CustomMarketInstaller().recordExtensionInstalled(marketWork, record: record) }
                    CloudDataSync.shared.refreshExtensions()
                }
            } else {
                NavigationStack {
                    Group {
                        if let failure { Text(failure).padding() }
                        else { ProgressView() }
                    }
                    .navigationTitle(item.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(AppLocalization.string("cancel")) { dismiss() }
                        }
                    }
                }
            }
        }
        .task {
            guard preview == nil, failure == nil else { return }
            let service = BrowserExtensionService.shared
            do {
                var (candidate, work) = try await item.prepareCloudPreview(service: service)
                marketWork = work
                guard !Task.isCancelled, candidate.replacingID == nil else {
                    service.discardWebExtensionPreview(candidate)
                    throw CloudDataError.conflict
                }
                candidate.access.privateBrowsingAllowed = false
                preview = candidate
            } catch is CancellationError {
            } catch CloudDataError.conflict {
                failure = AppLocalization.string("userscripts_installed")
            } catch BrowserExtensionError.unsupportedSystem {
                failure = AppLocalization.string("web_extension_requires_ios")
            } catch let error as WebExtensionStoreInstallError {
                failure = error.localizedDescription
            } catch is URLError {
                failure = AppLocalization.string("web_extension_store_download_failed")
            } catch { failure = AppLocalization.string("web_extension_invalid") }
        }
    }
}
