import SwiftUI
import WebKit
import Security

struct SiteAdBlockToggleState: Equatable {
    let isGloballyEnabled: Bool
    let isAllowlisted: Bool
}

enum SiteAdBlockTogglePolicy {
    static func nextState(
        isGloballyEnabled: Bool,
        isAllowlisted: Bool
    ) -> SiteAdBlockToggleState {
        if !isGloballyEnabled {
            return SiteAdBlockToggleState(
                isGloballyEnabled: true,
                isAllowlisted: false
            )
        }

        return SiteAdBlockToggleState(
            isGloballyEnabled: true,
            isAllowlisted: !isAllowlisted
        )
    }
}

struct SiteInformationPopoverView: View {
    @ObservedObject var webViewModel: WebViewModel
    @State private var showUserAgent = false
    @ObservedObject private var privacyService = PrivacyProtectionService.shared
    @ObservedObject private var manualAds = ManualAdBlockService.shared
    @ObservedObject private var adBlockService = AdBlockSettingsService.shared
    @AppStorage("ad_block_enabled") private var adBlockEnabled = true

    let currentURL: URL?
    let isPrivateMode: Bool
    var onSetPrivateMode: (Bool) -> Void
    var onReload: () -> Void
    var onShowDetails: () -> Void
    var onManageAdBlock: () -> Void
    var onMarkAdvertisement: () -> Void
    var onPrivacySettings: () -> Void
    var onBack: (() -> Void)? = nil

    @State private var connectionExpanded = false
    @State private var showQRCode = false
    @State private var showCertificate = false
    @State private var certificates: [SiteCertificateInfo] = []
    @State private var copiedLink = false
    @State private var panelHeight: CGFloat = 330
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var protectionTitleHeight: CGFloat = 44

    private var host: String {
        PrivacyProtectionService.normalizedHost(currentURL?.host)
    }

    private var isSecure: Bool {
        currentURL?.scheme?.lowercased() == "https"
    }

    private var usesCompatibilityBypass: Bool {
        WebCompatibilityService.shouldBypassWebProtection(
            for: currentURL,
            fallbackHost: host
        )
    }

    private var siteAdBlockingEnabled: Bool {
        adBlockEnabled
            && !adBlockService.isAllowlisted(host)
    }

    private var markedAdCount: Int {
        manualAds.rules.filter { $0.host == currentURL?.host?.lowercased() }.count
    }

    private var trackingProtectionEnabled: Bool {
        !usesCompatibilityBypass && !privacyService.isProtectionDisabled(for: host)
    }

    var body: some View {
        ScrollView {
        VStack(spacing: 12) {
            if let onBack {
                Button(action: onBack) {
                    Label(LanguageManager.shared.localizedString("site_information"), systemImage: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ToolText.text("browser_back"))
                .accessibilityIdentifier("browser.moreMenu.siteInformation.back")
            }
            // A new tab has privacy controls, but no origin to inspect or configure.
            if !host.isEmpty {
                connectionCard
                browserDisplayControls
                protectionControls
            }

            HStack(spacing: 10) {
                if !host.isEmpty {
                    Button(action: onMarkAdvertisement) {
                        HStack(spacing: 6) {
                            Image(systemName: "viewfinder")
                            Text(ToolText.text("manual_ad_mark"))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Spacer(minLength: 0)
                            Text(markedAdCount.formatted())
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                        .sitePanelCard(cornerRadius: 12)
                    }
                    .buttonStyle(.plain)
                    .disabled(!webViewModel.canMarkAdvertisement)
                    .accessibilityIdentifier("browser.markAdvertisement")
                    .accessibilityLabel(ToolText.text("manual_ad_mark"))
                    .accessibilityValue(markedAdCount.formatted())
                }

                Button(action: onPrivacySettings) {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.raised")
                        Text(LanguageManager.shared.localizedString("settings_privacy"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                    .sitePanelCard(cornerRadius: 12)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("site.privacy-settings")
            }

            Toggle(isOn: Binding(
                get: { isPrivateMode },
                set: { onSetPrivateMode($0) }
            )) {
                HStack(spacing: 10) {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isPrivateMode ? .teal : .secondary)
                        .frame(width: 25)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LanguageManager.shared.localizedString("privacy_incognito"))
                            .font(.subheadline.weight(.semibold))
                        Text(LanguageManager.shared.localizedString("site_private_mode_desc"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .tint(.teal)
            .accessibilityIdentifier("site.private-mode")
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 64)
            .sitePanelCard(cornerRadius: 16)
        }
        .padding(14)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        }
        .compatibleSizeBasedBounce()
        .frame(idealWidth: 350, maxWidth: 350)
        .frame(height: min(panelHeight, verticalSizeClass == .compact ? 250 : 580))
        .compatiblePopoverAdaptation()
        .sheet(isPresented: $showQRCode) {
            if let currentURL {
                WebPageQRCodeView(url: currentURL, title: webViewModel.pageTitle)
            }
        }
        .sheet(isPresented: $showUserAgent) {
            BrowserIdentityView(viewModel: webViewModel)
        }
        .sheet(isPresented: $showCertificate) {
            SiteCertificateView(host: host, certificates: certificates)
        }
        .task(id: copiedLink) {
            guard copiedLink else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedLink = false
        }
    }

    private var browserDisplayControls: some View {
        Group {
            if WebsiteZoomStore.host(for: currentURL) != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        pageZoomButtons
                        Divider().frame(width: 1, height: 24)
                        browserIdentityButton(showsIcon: false).fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Label(LanguageManager.shared.localizedString("web_zoom"), systemImage: "text.magnifyingglass")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 0)
                            pageZoomButtons
                        }
                        Divider()
                        browserIdentityButton()
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                browserIdentityButton()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .sitePanelCard(cornerRadius: 16)
    }

    private func browserIdentityButton(showsIcon: Bool = true) -> some View {
        Button { showUserAgent = true } label: {
            HStack(spacing: 7) {
                if showsIcon {
                    Image(systemName: "globe").accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(ToolText.text("browser_identity")).font(.subheadline.weight(.semibold))
                    Text(webViewModel.browserIdentity.mode != .custom
                         ? LanguageManager.shared.localizedString(webViewModel.isDesktopModeEnabled ? "desktop_mode" : "mobile_mode")
                         : ToolText.text("custom_identity"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("site.user-agent")
    }

    private var pageZoomButtons: some View {
        HStack(spacing: 0) {
            Button { webViewModel.decreasePageZoom() } label: {
                Image(systemName: "minus").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(webViewModel.pageZoom <= WebsiteZoomStore.supportedRange.lowerBound)
            .accessibilityLabel(LanguageManager.shared.localizedString("web_zoom_out"))
            .accessibilityIdentifier("site.zoom-out")

            Button { webViewModel.resetPageZoom() } label: {
                Text(Double(webViewModel.pageZoom).formatted(.percent.precision(.fractionLength(0))))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 4)
                    .frame(minWidth: 50, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(LanguageManager.shared.localizedString("web_zoom_reset"))
            .accessibilityValue(Double(webViewModel.pageZoom).formatted(.percent.precision(.fractionLength(0))))
            .accessibilityIdentifier("site.zoom-percent")

            Button { webViewModel.increasePageZoom() } label: {
                Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(webViewModel.pageZoom >= WebsiteZoomStore.supportedRange.upperBound)
            .accessibilityLabel(LanguageManager.shared.localizedString("web_zoom_in"))
            .accessibilityIdentifier("site.zoom-in")
        }
        .buttonStyle(.plain)
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: connectionExpanded ? 4 : 12) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { connectionExpanded.toggle() }
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: isSecure ? "lock.shield.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 18, weight: .semibold)).foregroundStyle(isSecure ? .green : .orange).frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LanguageManager.shared.localizedString(isSecure ? "site_connection_secure" : "site_connection_not_secure"))
                                .font(.subheadline.weight(.semibold))
                            Text(host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: connectionExpanded ? "chevron.up" : "chevron.right")
                            .font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("site.connection")
                if let currentURL, WebPageQRCodeService.canEncode(currentURL) {
                    Divider().frame(height: 24)
                    Button { showQRCode = true } label: {
                        Image(systemName: "qrcode")
                            .font(.system(size: 18, weight: .regular))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ToolText.text("page_qr_title"))
                    .accessibilityIdentifier("site.qr-code")
                }
            }
            if connectionExpanded {
                Divider().opacity(0.55)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(ToolText.text(isSecure ? "connection_encrypted" : "connection_unencrypted"))
                        .font(.caption).foregroundStyle(isSecure ? Color.secondary : .orange)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Text((currentURL?.scheme?.uppercased() ?? "—") + " · " + String(currentURL?.port ?? (isSecure ? 443 : 80)))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel(ToolText.text("connection_protocol"))
                        .accessibilityValue((currentURL?.scheme?.uppercased() ?? "—") + " · " + String(currentURL?.port ?? (isSecure ? 443 : 80)))
                }
                .accessibilityElement(children: .combine)
                .accessibilityHint(LanguageManager.shared.localizedString(isSecure ? "site_https_verified_desc" : "site_http_warning_desc"))
                if isSecure {
                    Button {
                        let web = webViewModel.webView
                        let sameOrigin = web?.url?.scheme?.lowercased() == "https"
                            && web?.url?.host?.lowercased() == currentURL?.host?.lowercased()
                            && (web?.url?.port ?? 443) == (currentURL?.port ?? 443)
                        certificates = sameOrigin ? SiteCertificateInfo.chain(from: web?.serverTrust) : []
                        showCertificate = true
                    } label: {
                        HStack {
                            Label(ToolText.text("certificate_title"), systemImage: "checkmark.seal")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("site.certificate")
                }
                if isSecure, let web = webViewModel.webView, !web.isLoading, !web.hasOnlySecureContent {
                    Text(ToolText.text("mixed_content")).font(.caption).foregroundStyle(.orange)
                }
                HStack(alignment: .center, spacing: 10) {
                    Text(currentURL?.absoluteString ?? "").font(.caption2.monospaced())
                        .foregroundStyle(.secondary).textSelection(.enabled)
                        .lineLimit(3).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        UIPasteboard.general.string = currentURL?.absoluteString
                        copiedLink = true
                        HapticsManager.selection()
                    } label: {
                        Image(systemName: copiedLink ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 36, height: 36)
                            .background(Color.primary.opacity(0.06), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(copiedLink ? ToolText.text("copied") : LanguageManager.shared.localizedString("copy_link"))
                    .accessibilityIdentifier("site.copy-link")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, connectionExpanded ? 8 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sitePanelCard(cornerRadius: 18)
    }

    private var protectionControls: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            protectionGroup(
                titleKey: "ad_block",
                isEnabled: siteAdBlockingEnabled,
                isDisabled: host.isEmpty,
                identifier: "site.ad-block-toggle",
                detailsKey: "ad_block_management",
                detailsIdentifier: "site.ad-block-details",
                toggle: toggleSiteAdBlocking,
                showDetails: onManageAdBlock
            )
            protectionGroup(
                titleKey: "site_tracking_protection",
                isEnabled: trackingProtectionEnabled,
                isDisabled: host.isEmpty || usesCompatibilityBypass,
                identifier: "site.tracking-toggle",
                detailsKey: "site_protection",
                detailsIdentifier: "site.protection-details",
                toggle: {
                    privacyService.setProtectionEnabled(!trackingProtectionEnabled, for: host)
                    HapticsManager.selection()
                    onReload()
                },
                showDetails: onShowDetails
            )
        }
    }

    private func protectionGroup(
        titleKey: String,
        isEnabled: Bool,
        isDisabled: Bool,
        identifier: String,
        detailsKey: String,
        detailsIdentifier: String,
        toggle: @escaping () -> Void,
        showDetails: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(LanguageManager.shared.localizedString(titleKey))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isEnabled ? Color.green : Color.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: dynamicTypeSize.isAccessibilitySize ? nil : protectionTitleHeight, alignment: .top)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.48 : 1)
            .accessibilityIdentifier(identifier)
            .accessibilityAddTraits(isEnabled ? [.isSelected] : [])

            Divider().padding(.horizontal, 12)
            Button(action: showDetails) {
                HStack(spacing: 4) {
                    Text(LanguageManager.shared.localizedString(detailsKey))
                        .font(.subheadline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier(detailsIdentifier)
        }
        .frame(maxWidth: .infinity)
        .sitePanelCard(cornerRadius: 12)
    }

    private func toggleSiteAdBlocking() {
        let nextState = SiteAdBlockTogglePolicy.nextState(
            isGloballyEnabled: adBlockEnabled,
            isAllowlisted: adBlockService.isAllowlisted(host)
        )

        adBlockEnabled = nextState.isGloballyEnabled
        adBlockService.setFilteringEnabled(!nextState.isAllowlisted, for: host)

        HapticsManager.selection()
        onReload()
    }
}

struct SitePrivacyPanelView: View {
    @ObservedObject private var privacyService = PrivacyProtectionService.shared
    @ObservedObject private var adBlockService = AdBlockSettingsService.shared
    @Environment(\.dismiss) private var dismiss

    let currentURL: URL?
    var websiteDataStore: WKWebsiteDataStore? = nil
    var onChanged: (() -> Void)? = nil

    @State private var siteDataCleared = false
    @State private var confirmSiteDataRemoval = false
    @State private var clearingSiteData = false
    @State private var siteDataCleanupError: String?
    @State private var requestsExpanded = false

    private var host: String {
        PrivacyProtectionService.normalizedHost(currentURL?.host)
    }

    private var summary: SitePrivacySummary {
        privacyService.summary(for: host)
    }

    private var usesCompatibilityBypass: Bool {
        WebCompatibilityService.shouldBypassWebProtection(
            for: currentURL,
            fallbackHost: host
        )
    }

    private var protectionEnabled: Binding<Bool> {
        Binding(
            get: { !usesCompatibilityBypass && !privacyService.isProtectionDisabled(for: host) },
            set: { enabled in
                guard !usesCompatibilityBypass else { return }
                privacyService.setProtectionEnabled(enabled, for: host)
                onChanged?()
            }
        )
    }

    private var handledActionCount: Int {
        SafeNumericValue.totalCount([summary.httpsUpgradeCount,
            summary.strippedTrackingParameterCount, summary.cookieBannerActionCount])
    }

    var body: some View {
        List {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(LanguageManager.shared.localizedString(
                            currentURL?.scheme?.lowercased() == "https"
                                ? "site_connection_secure"
                                : "site_connection_not_secure"
                        ))
                        .font(.body.weight(.medium))
                        Text(host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: currentURL?.scheme?.lowercased() == "https" ? "lock.shield.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(currentURL?.scheme?.lowercased() == "https" ? .green : .orange)
                }
            } header: {
                SectionHeader(title: LanguageManager.shared.localizedString("site_information"))
            }

            Section {
                Toggle(isOn: protectionEnabled) {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(LanguageManager.shared.localizedString("site_protection"))
                            Text(LanguageManager.shared.localizedString(
                                usesCompatibilityBypass
                                    ? "site_privacy_compatibility_bypass"
                                    : protectionEnabled.wrappedValue
                                        ? "site_privacy_protected"
                                        : "site_privacy_unprotected"
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: protectionEnabled.wrappedValue ? "shield.checkered" : "shield.slash")
                            .foregroundStyle(protectionEnabled.wrappedValue ? .green : .orange)
                    }
                }
                .disabled(host.isEmpty || usesCompatibilityBypass)
                .tint(.green)
                Button {
                    if adBlockService.isTemporarilyAllowlisted(host) { adBlockService.clearTemporaryException(for: host) }
                    else { adBlockService.temporarilyDisableFiltering(for: host) }
                    onChanged?()
                } label: {
                    Label(FeatureText.text(adBlockService.isTemporarilyAllowlisted(host) ? "End temporary exception" : "Temporarily allow this site"), systemImage: "clock.badge.checkmark")
                }
                .disabled(host.isEmpty || usesCompatibilityBypass)
                Text(FeatureText.text("The temporary exception ends when Soulo is restarted. Other sites keep their filtering settings."))
                    .font(.footnote).foregroundStyle(.secondary)
            } footer: {
                Text(LanguageManager.shared.localizedString("site_protection_explanation"))
            }

            Section {
                summaryRow(
                    titleKey: "site_blocked_trackers",
                    value: summary.blockedTrackerCount,
                    systemImage: "shield.lefthalf.filled"
                )
                summaryRow(
                    titleKey: "site_privacy_actions",
                    value: handledActionCount,
                    systemImage: "wand.and.stars"
                )
            } header: {
                SectionHeader(title: LanguageManager.shared.localizedString("site_protection_summary"))
            } footer: {
                Text(LanguageManager.shared.localizedString("site_protection_summary_desc"))
            }

            if !summary.trackerRequests.isEmpty {
                Section {
                    DisclosureGroup(
                        isExpanded: $requestsExpanded,
                        content: {
                            ForEach(Array(summary.trackerRequests).sorted(by: trackerRequestSort).prefix(50)) { request in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: request.isBlocked ? "shield.fill" : "network")
                                        .foregroundStyle(request.isBlocked ? .green : .secondary)
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(request.networkNameForDisplay)
                                            .font(.subheadline.weight(.medium))
                                        Text(request.host)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        },
                        label: {
                            Label(
                                AppAccessibility.formatted("site_request_details_count", summary.trackerRequests.count),
                                systemImage: "list.bullet.rectangle"
                            )
                        }
                    )
                }
            }

            Section {
                Button {
                    confirmSiteDataRemoval = true
                } label: {
                    Label(
                        siteDataCleared
                            ? LanguageManager.shared.localizedString("site_data_cleared")
                            : LanguageManager.shared.localizedString("site_clear_data"),
                        systemImage: siteDataCleared ? "checkmark.circle.fill" : "trash"
                    )
                }
                .disabled(host.isEmpty || websiteDataStore == nil || clearingSiteData)
            }
        }
        .confirmationDialog(LanguageManager.shared.localizedString("site_clear_data"), isPresented: $confirmSiteDataRemoval, titleVisibility: .visible) {
            Button(LanguageManager.shared.localizedString("site_clear_data"), role: .destructive) { clearCurrentSiteData() }
        } message: {
            Text(FeatureText.text("Clearing this site's data may sign you out. Sites sharing the same domain can be affected."))
        }
        .alert(ToolText.text("error"), isPresented: Binding(
            get: { siteDataCleanupError != nil }, set: { if !$0 { siteDataCleanupError = nil } }
        )) {
            Button(ToolText.text("done")) { siteDataCleanupError = nil }
        } message: {
            Text(siteDataCleanupError ?? "")
        }
        .navigationTitle(LanguageManager.shared.localizedString("site_privacy_details"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(LanguageManager.shared.localizedString("done")) { dismiss() }
            }
        }
    }

    private func summaryRow(titleKey: String, value: Int, systemImage: String) -> some View {
        LabeledContent {
            Text("\(value)")
                .foregroundStyle(value > 0 ? .primary : .secondary)
                .monospacedDigit()
        } label: {
            Label(LanguageManager.shared.localizedString(titleKey), systemImage: systemImage)
        }
    }

    private func trackerRequestSort(_ lhs: TrackerRequest, _ rhs: TrackerRequest) -> Bool {
        if lhs.isBlocked != rhs.isBlocked { return lhs.isBlocked }
        return lhs.networkNameForDisplay < rhs.networkNameForDisplay
    }

    private func clearCurrentSiteData() {
        guard !host.isEmpty, let dataStore = websiteDataStore, !clearingSiteData else { return }
        clearingSiteData = true
        siteDataCleared = false
        Task { @MainActor in
            defer { clearingSiteData = false }
            do {
                try await WebsiteStorageService.clearCurrentSite(host: host, in: dataStore)
                siteDataCleared = true
                onChanged?()
            } catch {
                siteDataCleanupError = error.localizedDescription
            }
        }
    }
}


private struct BrowserIdentityView: View {
    @ObservedObject var viewModel: WebViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var mode: BrowserIdentity.Mode = .automatic
    @State private var custom = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(ToolText.text("browser_identity"), selection: $mode) {
                        Text(ToolText.text("default_identity")).tag(BrowserIdentity.Mode.automatic)
                        Text("iPhone · Safari").tag(BrowserIdentity.Mode.mobile)
                        Text("Mac · Safari").tag(BrowserIdentity.Mode.desktop)
                        Text(ToolText.text("custom_identity")).tag(BrowserIdentity.Mode.custom)
                    }.pickerStyle(.inline)
                } footer: { Text(ToolText.text("identity_hint")) }
                if mode == .custom {
                    Section {
                        TextEditor(text: $custom).font(.body.monospaced()).frame(minHeight: 120)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                    } header: { Text("User-Agent") } footer: { Text(ToolText.text("identity_validation")) }
                }
                Section(ToolText.text("current_identity")) {
                    Text(viewModel.effectiveUserAgent).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            .navigationTitle(ToolText.text("browser_identity")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ToolText.text("cancel")) { dismiss() } }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(ToolText.text("done")) {
                        let before = viewModel.browserIdentity
                        guard viewModel.setBrowserIdentity(BrowserIdentity(mode: mode, userAgent: custom)) else { return }
                        if viewModel.browserIdentity != before { viewModel.retryCurrentPage() }
                        dismiss()
                    }.disabled(mode == .custom && !WebViewModel.isValidUserAgent(custom))
                }
            }
            .onAppear {
                custom = viewModel.effectiveUserAgent
                mode = viewModel.browserIdentity.mode
            }
        }
    }
}

private struct SitePanelCard: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content.background {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            shape.fill(colorScheme == .light
                ? Color.black.opacity(0.045)
                : Color(uiColor: .secondarySystemBackground).opacity(reduceTransparency ? 1 : 0.48))
                .overlay { shape.strokeBorder(Color.primary.opacity(colorScheme == .light ? 0.055 : 0), lineWidth: 0.5) }
        }
    }
}

private extension View {
    func sitePanelCard(cornerRadius: CGFloat) -> some View {
        modifier(SitePanelCard(cornerRadius: cornerRadius))
    }
}
