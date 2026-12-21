import SwiftUI
import ImageIO

private let customizationModules: [CustomizationModule] = [.home, .newTab, .widget, .platform]

struct CustomizationView: View {
    @ObservedObject private var library = CustomizationLibrary.shared
    @ObservedObject private var submissions = CustomMarketSubmissionLinkStore.shared
    @ObservedObject private var session = CustomMarketSession.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsWorkspace = false
    @State private var showsMarket = false
    @State private var didOpenWorkspace = false
    @State private var activeIconName = UIApplication.shared.alternateIconName
    let onOpenInBrowser: (URL) -> Void

    private var isolatesNavigation: Bool {
        // The customization guide can also stall during a nested push on iOS 17.4.
        if #available(iOS 18.0, *) { return false }
        return true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(CustomizationText.text("overview_description"))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                    ForEach(customizationModules) { module in
                        SettingsSubpageLink(isolatesNavigation: isolatesNavigation, showsLegacyChevron: false) {
                            CustomizationEditorView(module: module)
                        } label: {
                            moduleTile(module)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("customization.module." + module.id)
                    }
                }
                Divider().accessibilityHidden(true)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .topLeading),
                                         count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                    SettingsSubpageLink(isolatesNavigation: isolatesNavigation, showsLegacyChevron: false) {
                        AppIconSettingsView()
                    } label: {
                        appIconTile
                    }
                    .accessibilityIdentifier("customization.app-icon")

                    SettingsSubpageLink(isolatesNavigation: isolatesNavigation, showsLegacyChevron: false) {
                        CustomizationGuideView()
                    } label: {
                        accountTile(icon: "questionmark.circle", title: CustomizationText.text("guide"),
                                    subtitle: CustomizationText.text("guide_illustrated"))
                    }
                    .accessibilityIdentifier("customization.overview.guide")

                    SettingsSubpageLink(isolatesNavigation: isolatesNavigation, showsLegacyChevron: false) {
                        CustomMarketMySubmissionsView()
                    } label: {
                        accountTile(icon: "paperplane", title: CustomizationText.text("market_my_submissions"),
                                    subtitle: submissionsSummary)
                    }
                    .accessibilityIdentifier("customization.my-submissions")

                    Button {
                        showsMarket = true
                    } label: {
                        accountTile(icon: "safari", title: CustomizationText.text("market_browse"),
                                    subtitle: CustomizationText.text("market_browse_desc"))
                    }
                    .accessibilityIdentifier("customization.market")
                }
                .buttonStyle(.plain)
                CustomizationRecoveryGuide()
            }
            .frame(maxWidth: 620)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(Color.themeGroupedBg.ignoresSafeArea())
        .navigationTitle(CustomizationText.text("title"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { activeIconName = UIApplication.shared.alternateIconName }
        .task {
            if !didOpenWorkspace, UIDevice.current.userInterfaceIdiom == .pad, horizontalSizeClass == .regular {
                didOpenWorkspace = true
                showsWorkspace = true
            }
            await refreshMarketState()
        }
        .fullScreenCover(isPresented: $showsWorkspace, onDismiss: { dismiss() }) {
            CustomizationWorkspace(onOpenInBrowser: onOpenInBrowser, onClose: { showsWorkspace = false })
        }
        .modifier(CustomMarketBrowserPresentation(isPresented: $showsMarket, onOpenInBrowser: onOpenInBrowser))
    }

    private var submissionsSummary: String {
        let fallback = CustomizationText.text("market_review_progress")
        guard session.isSignedIn else { return fallback }
        if let returned = submissions.returnedSummary { return returned }
        guard !submissions.byModule.isEmpty else { return fallback }
        let pending = submissions.byModule.values.filter { $0.status == .pending }.count
        if pending > 0 { return CustomizationText.text("market_status_pending") }
        return CustomizationText.format("market_submissions_count", "\(submissions.byModule.count)")
    }

    private var appIconTile: some View {
        let style = SouloAppIconStyle.current(for: activeIconName)
        return accountTile(title: CustomizationText.text("icon"), subtitle: style.title) {
            Image(style.previewAssetName)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    private func accountTile(icon: String, title: String, subtitle: String) -> some View {
        accountTile(title: title, subtitle: subtitle) {
            Image(systemName: icon).font(.body.weight(.medium)).foregroundStyle(Color.themePrimary)
        }
    }

    private func accountTile<Icon: View>(title: String, subtitle: String, @ViewBuilder icon: () -> Icon) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                icon().frame(width: 23, height: 23)
                    .accessibilityHidden(true)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }

    private func moduleTile(_ module: CustomizationModule) -> some View {
        let applied = library.layouts[module] != nil || (module == .widget && library.widget != nil)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: module.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.themePrimary)
                    .frame(width: 34, height: 34)
                    .background(Color.themePrimary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text(module.title).font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if applied {
                    Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                        .accessibilityLabel(CustomizationText.text("applied"))
                } else if library.drafts.contains(module) {
                    Image(systemName: "doc").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel(CustomizationText.text("draft"))
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }

    private func refreshMarketState() async {
        let client = CustomMarketClient(authorizer: session)
        await submissions.refreshReviewState(for: session)
        _ = await CustomMarketInstaller().syncRevocations(using: client)
    }
}

private struct CustomizationWorkspace: View {
    private enum Selection: Hashable {
        case module(CustomizationModule), appIcon, submissions, help
    }
    @State private var selection: Selection? = .module(.home)
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showsMarket = false
    @ObservedObject private var library = CustomizationLibrary.shared
    @ObservedObject private var submissions = CustomMarketSubmissionLinkStore.shared
    let onOpenInBrowser: (URL) -> Void
    let onClose: () -> Void

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $selection) {
                Section {
                    ForEach(customizationModules) { module in
                        HStack(spacing: 10) {
                            Label(module.title, systemImage: module.symbol)
                            Spacer()
                            if library.layouts[module] != nil || (module == .widget && library.widget != nil) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.themePrimary)
                                    .accessibilityLabel(CustomizationText.text("applied"))
                            }
                        }
                        .tag(Selection.module(module))
                        .accessibilityIdentifier("customization.workspace.module." + module.id)
                    }
                    Label(CustomizationText.text("icon"), systemImage: "app.badge")
                        .tag(Selection.appIcon)
                } footer: {
                    Text(CustomizationText.text("overview_description"))
                }
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(CustomizationText.text("market_my_submissions"), systemImage: "paperplane")
                        if let returned = submissions.returnedSummary {
                            Text(returned).font(.caption).foregroundStyle(.red)
                        }
                    }
                    .tag(Selection.submissions)
                    Button {
                        showsMarket = true
                    } label: {
                        Label(CustomizationText.text("market_browse"), systemImage: "safari")
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("customization.workspace.market")
                    NavigationLink(value: Selection.help) {
                        Label(CustomizationText.text("guide"), systemImage: "questionmark.circle")
                    }
                    .accessibilityIdentifier("customization.workspace.guide")
                }
            }
            .listStyle(.sidebar)
            .navigationTitle(CustomizationText.text("title"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("done"), action: onClose)
                }
            }
            .navigationSplitViewColumnWidth(min: 236, ideal: 264, max: 310)
        } detail: {
            switch selection {
            case .module(let module):
                CustomizationEditorView(module: module).id(module)
            case .appIcon:
                AppIconSettingsView()
            case .submissions:
                CustomMarketMySubmissionsView()
            case .help:
                CustomizationGuideView()
            case nil:
                Color.themeGroupedBg.ignoresSafeArea()
            }
        }
        .navigationSplitViewStyle(.balanced)
        .modifier(CustomMarketBrowserPresentation(isPresented: $showsMarket) { url in
            onClose()
            onOpenInBrowser(url)
        })
    }
}

private struct CustomMarketBrowserPresentation: ViewModifier {
    @Binding var isPresented: Bool
    @State private var pendingBrowserURL: URL?
    let onOpenInBrowser: (URL) -> Void

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: {
            guard let url = pendingBrowserURL else { return }
            pendingBrowserURL = nil
            onOpenInBrowser(url)
        }) {
            CustomMarketBrowserSheet { url in
                pendingBrowserURL = url
                isPresented = false
            }
        }
    }
}

private struct CustomizationRecoveryGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(CustomizationText.text("restore_home")).font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 9) {
                Image("CustomizationAppIcon").resizable().scaledToFit()
                    .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 10))
                Image(systemName: "hand.tap").font(.subheadline).foregroundStyle(.secondary)
                Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                Label(CustomizationText.text("restore_home"), systemImage: "arrow.counterclockwise")
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.themePrimary)
                    .padding(9)
                    .background(Color.themePrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityHidden(true)
            Text(CustomizationText.text("overview_recovery"))
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct CustomizationSavedMarketSections: View {
    let module: CustomizationModule
    let applyingWorkID: String?
    let onApply: (String) -> Void
    let onApplied: (MarketWorkDetail) -> Void
    let onRemoved: (String, String?) -> Void
    @ObservedObject private var library = CustomizationLibrary.shared
    @ObservedObject private var platforms = PlatformDataStore.shared
    @ObservedObject private var installStore = CustomMarketInstallStore.shared
    @ObservedObject private var blockedStore = CustomMarketBlockedAuthorStore.shared
    @State private var syncingStatus = false
    @State private var syncNotice: String?
    @State private var pendingRemoval: String?

    private var installedEntries: [(workID: String, record: CustomMarketInstalledWork)] {
        installStore.all
            .filter { $0.value.module.customizationModule == module }
            .map { ($0.key, $0.value) }
            .sorted { first, second in
                let firstDate = first.record.firstInstalledAt ?? first.record.installedAt
                let secondDate = second.record.firstInstalledAt ?? second.record.installedAt
                return firstDate == secondDate ? first.workID < second.workID : firstDate > secondDate
            }
    }

    var body: some View {
        let canApplyInline = customizationModules.contains(module)
        let appliedIDs = CustomMarketInstaller(platforms: platforms, library: library, records: installStore)
            .appliedWorkIDs(for: MarketModule(customizationModule: module))
        Group {
            if !installedEntries.isEmpty {
                Section {
                    ForEach(installedEntries, id: \.workID) { entry in
                        HStack(spacing: 12) {
                            NavigationLink {
                                CustomMarketWorkDetailView(workID: entry.workID, onApplied: canApplyInline ? onApplied : nil)
                            } label: {
                                installedWorkLabel(entry.record, id: entry.workID,
                                                   latestVersion: installStore.latestPublishedVersions[entry.workID])
                            }
                            .disabled(applyingWorkID != nil)
                            if canApplyInline {
                                installedWorkAction(id: entry.workID, record: entry.record, isApplied: appliedIDs.contains(entry.workID))
                            }
                            Menu {
                                Button(role: .destructive) {
                                    pendingRemoval = entry.workID
                                } label: {
                                    Label(AppLocalization.string("delete"), systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.footnote.weight(.semibold))
                                    .frame(width: AppControlMetrics.minimumHitSize,
                                           height: AppControlMetrics.minimumHitSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(applyingWorkID != nil)
                            .accessibilityLabel(AppLocalization.string("show_more"))
                            .accessibilityIdentifier("customization.market.more." + entry.workID)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                pendingRemoval = entry.workID
                            } label: {
                                Label(AppLocalization.string("delete"), systemImage: "trash")
                            }
                            .tint(.red)
                        }
                    }
                    Button {
                        Task { await syncInstalled() }
                    } label: {
                        HStack {
                            Label(CustomizationText.text("market_sync_installed"), systemImage: "arrow.clockwise")
                            Spacer()
                            if syncingStatus { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(syncingStatus)
                    .accessibilityIdentifier("customization.sync-installed")
                } header: {
                    Text(CustomizationText.text("market_installed_section"))
                } footer: {
                    if let syncNotice { Text(syncNotice) }
                }
            }
            if !blockedStore.blocked.isEmpty {
                Section(CustomizationText.text("market_blocked_authors")) {
                    ForEach(blockedStore.blocked) { author in
                        HStack {
                            Text(author.authorName.isEmpty ? author.authorRef : author.authorName)
                            Spacer()
                            Button(CustomizationText.text("market_unblock")) {
                                Task { await unblock(author.authorRef) }
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
        }
        .task { await syncInstalled(reportResult: false) }
        .alert(CustomizationText.text("market_remove_installation"), isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { id in
            Button(AppLocalization.string("cancel"), role: .cancel) {}
            Button(AppLocalization.string("delete"), role: .destructive) { removeInstalled(id) }
        } message: { id in
            let record = installStore[id]
            let message = CustomizationText.format("market_remove_installation_message", record.flatMap { $0.name.isEmpty ? nil : $0.name } ?? module.title)
            let syncs = (record?.module == .script || record?.module == .webExtension) && CloudDeletionNotice.enabled(.extensions)
            Text(CloudDeletionNotice.message(message, show: syncs))
        }
    }

    private func removeInstalled(_ id: String) {
        guard applyingWorkID == nil else { return }
        let previousSource = library.activeSource(for: module)
        do {
            try CustomMarketInstaller(platforms: platforms, library: library, records: installStore)
                .removeInstalledWork(workID: id)
            onRemoved(id, previousSource != library.activeSource(for: module) ? previousSource : nil)
            HapticsManager.success()
        } catch {
            syncNotice = error.localizedDescription
        }
    }

    private func installedWorkLabel(_ record: CustomMarketInstalledWork, id: String, latestVersion: Int?) -> some View {
        HStack(spacing: 10) {
            let cover = record.revokedAt == nil
                ? CustomMarketClient.previewURL(for: "works/\(id)/versions/\(record.version)/preview") : nil
            let latestCover = latestVersion.flatMap { version in
                record.revokedAt == nil && version > record.version
                    ? CustomMarketClient.previewURL(for: "works/\(id)/versions/\(version)/preview") : nil
            }
            CustomizationRowThumbnail(symbol: record.module.symbol, tint: record.revokedAt == nil ? .themePrimary : .red,
                                      cover: cover, latestCover: latestCover)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.name.isEmpty ? record.module.title : record.name)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(record.module.title + " · v\(record.version)")
                        .font(.caption).foregroundStyle(.secondary)
                    if record.revokedAt != nil {
                        Text(CustomizationText.text("market_status_revoked"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.red)
                    }
                }
                if let latestVersion, latestVersion > record.version {
                    Label(CustomizationText.format("market_newer_version", "v\(latestVersion)"), systemImage: "arrow.up.circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.themePrimary)
                }
                if let reason = record.revokedReason, record.revokedAt != nil {
                    Text(CustomizationText.format("market_reason", reason))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func installedWorkAction(id: String, record: CustomMarketInstalledWork, isApplied: Bool) -> some View {
        if isApplied {
            Label(CustomizationText.text("applied"), systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityIdentifier("customization.market.applied.\(id)")
        } else if applyingWorkID == id {
            ProgressView()
                .controlSize(.small)
                .frame(minWidth: 48, minHeight: 32)
        } else if record.revokedAt == nil || (installStore.latestPublishedVersions[id] ?? 0) > record.version {
            Button(CustomizationText.text("apply")) { onApply(id) }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .disabled(applyingWorkID != nil)
                .accessibilityIdentifier("customization.market.apply.\(id)")
        }
    }

    private func syncInstalled(reportResult: Bool = true) async {
        guard !syncingStatus, !installedEntries.isEmpty else { return }
        syncingStatus = true
        defer { syncingStatus = false }
        do {
            let disabled = try await CustomMarketInstaller().refreshInstalled(using: CustomMarketClient())
            if !disabled.isEmpty {
                syncNotice = CustomizationText.format("market_sync_disabled_notice", disabled.joined(separator: ", "))
            } else if reportResult {
                syncNotice = CustomizationText.text("market_sync_checked")
            }
        } catch is CancellationError {
        } catch {
            if reportResult { syncNotice = CustomizationText.text("market_error") }
        }
    }

    private func unblock(_ authorRef: String) async {
        blockedStore.removeLocal(authorRef: authorRef)
        if CustomMarketSession.shared.isSignedIn {
            try? await CustomMarketClient(authorizer: CustomMarketSession.shared).unblockAuthor(authorRef: authorRef)
        }
    }
}

struct CustomizationRowThumbnail: View {
    let symbol: String
    var tint: Color = .themePrimary
    var image: UIImage?
    var cover: URL?
    var latestCover: URL?
    @State private var remoteImage: UIImage?

    var body: some View {
        Color.themePrimary.opacity(0.08)
            .overlay {
                if let image = image ?? remoteImage {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: symbol).font(.body).foregroundStyle(tint)
                }
            }
            .frame(width: 40, height: 50)
            .clipShape(.rect(cornerRadius: 7))
            .task(id: [cover, latestCover]) {
                remoteImage = nil
                for url in [cover, latestCover].compactMap({ $0 }) {
                    guard !Task.isCancelled else { return }
                    if let thumbnail = await CustomizationMarketThumbnailCache.shared.image(for: url) {
                        if !Task.isCancelled { remoteImage = thumbnail }
                        return
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

private actor CustomizationMarketThumbnailCache {
    static let shared = CustomizationMarketThumbnailCache()
    private let cache = NSCache<NSURL, UIImage>()

    init() { cache.countLimit = 80 }

    func image(for url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        guard let (bytes, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 150
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: thumbnail)
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
