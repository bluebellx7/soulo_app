import SwiftUI
import UniformTypeIdentifiers

struct CustomizationEditorView: View {
    let module: CustomizationModule
    var initialSavedCopy: SavedCustomization? = nil
    var marketEditContext: CustomMarketEditContext? = nil

    @AppStorage(BrowserInitialPreferences.newTabsUseHomeKey) private var usesHomeForNewTabs = false
    @EnvironmentObject private var tabManager: TabManager
    @ObservedObject private var library = CustomizationLibrary.shared
    @ObservedObject private var installStore = CustomMarketInstallStore.shared
    @State private var showsPrompt = false
    @ObservedObject private var platforms = PlatformDataStore.shared

    @State private var source = ""
    @State private var validatedSource: String?
    @State private var validation: Result<Preview, Error>?
    @State private var exampleSource = ""
    @State private var sourceBeforeExample = ""
    @State private var savedCopyName: String?
    @State private var showsSavedCopies = false
    @State private var namingCopy = false
    @State private var newCopyName = ""
    @State private var savedSelection: SavedSelection?
    @State private var marketWorkToApply: String?
    @State private var marketApplyError: String?
    @State private var widgetWallpaper: UIImage?
    @State private var widgetFeedValue: String?
    @State private var widgetFeedTask: Task<Void, Never>?
    @State private var widgetSize = CustomWidgetPreviewSize.small
    @State private var showsWidgetSettings = false
    @State private var enlargedPreview: CustomizationLanding?
    @State private var showsPreviewWallpaperSettings = false
    @State private var showsHTMLInterfaces = false
    @State private var showsGuide = false
    @State private var showsSourceEditor = false
    @State private var sourceShare: CustomizationSourceShareFile?
    @State private var htmlArtwork: CustomizationHTMLArtwork?
    @State private var capturedHTML: CustomizationHTML?
    @State private var capturedSnapshot: UIImage?
    @State private var previewCapture = CustomizationPreviewCapture()
    @State private var capturingPreview = false
    @State private var scope: SearchGroupScope = .region(.international)
    @State private var didLoad = false
    @State private var importing = false
    @State private var busy = false
    @State private var operation: Task<Void, Never>?
    @State private var review: WebExtensionInstallPreview?
    @State private var extensionToOpen: UUID?
    @State private var installedDetails: InstalledDetails?
    @State private var confirmingScript = false
    @State private var scriptToInstall: UserScriptInstallPreview?
    @State private var confirmingRestore = false
    @State private var confirmingDelete = false
    @State private var publishDraft: CustomMarketPublishDraft?
    @State private var activeContext: CustomMarketEditContext?
    @State private var message: String?
    @State private var toastID = UUID()
    @State private var generatedCopyThumbnails: [UUID: UIImage] = [:]
    @State private var error: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Preview {
        case landing(CustomizationLanding)
        case platform(CustomizationPlatform)
        case widget(SouloCustomWidgetConfiguration)
        case script(UserScriptInstallPreview)
        case webExtension(CustomizationExtensionPackage)
    }

    private enum SavedSelection {
        case copy(SavedCustomization, apply: Bool)
        case work(MarketWorkDetail)
    }

    private enum InstalledDetails: Identifiable {
        case script(UserScriptRecord)
        case browserExtension(UUID)

        var id: UUID {
            switch self {
            case .script(let record): record.id
            case .browserExtension(let id): id
            }
        }
    }

    private var preview: Preview? {
        guard source == validatedSource, case .success(let preview) = validation else { return nil }
        return preview
    }

    private var inputBytes: Data? {
        source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : Data(source.utf8)
    }

    private var displayedStatusBanner: (workID: String, version: Int, status: MarketVersionStatus, name: String, rejectReason: String?, revokedReason: String?)? {
        if let ctx = activeContext {
            return (ctx.workID, ctx.version, ctx.status, ctx.name, ctx.rejectReason, ctx.revokedReason)
        }
        return nil
    }

    private var showsHomeNotice: Bool { module == .newTab && usesHomeForNewTabs }

    private var editorContent: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let banner = displayedStatusBanner {
                        marketStatusBanner(banner)
                    }
                    previewCard(landingHeight: max(270, viewport.size.height - 82))
                    if case .landing(let layout) = preview, layout.html != nil {
                        Label(CustomizationText.text(module == .home ? "home_layout_gesture_hint" : "layout_editor_hint"),
                              systemImage: "hand.tap")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.themePrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.themePrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityIdentifier("customization.layout-hint")
                    }
                    if source == validatedSource, case .failure(let issue) = validation {
                        Label(issue.localizedDescription, systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.red)
                            .accessibilityIdentifier("customization.invalid")
                    }
                    if case .widget(let config) = preview, config.layout == .shortcuts {
                        Text(CustomizationText.text("layout_option_shortcuts") + " · 2 × 2 / 4 × 2 / 4 × 4")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if module == .widget {
                        Text(CustomizationText.text("widget_hint")).font(.footnote).foregroundStyle(.secondary)
                    }
                    if case .platform(let platform) = preview, platform.needsDestination { destinationPicker }
                }
                .frame(maxWidth: 620)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
        }
    }

    var body: some View {
        Group {
            if showsHomeNotice { newTabHomeNotice }
            else { editorContent }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if module == .newTab {
                Toggle(isOn: $usesHomeForNewTabs) {
                    Label(FeatureText.text("new_tabs_use_home"), systemImage: "house")
                        .font(.subheadline.weight(.semibold))
                }
                .tint(.themePrimary)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .accessibilityIdentifier("customization.new-tab.use-home")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if !showsHomeNotice { footer } }
        .overlay(alignment: .top) {
            if let message {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 9, y: 3)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("customization.success")
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: message)
        .task(id: toastID) {
            guard message != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            message = nil
        }
        .background(Color.themeGroupedBg.ignoresSafeArea())
        .navigationTitle(module.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !showsHomeNotice {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if module.isLanding {
                            Button { showsHTMLInterfaces = true } label: {
                                Label(CustomizationText.text("html_api"), systemImage: "curlybraces")
                            }
                        }
                        Button { saveDraft() } label: {
                            Label(CustomizationText.text("save_draft"), systemImage: "doc")
                        }
                        .disabled(inputBytes == nil)
                        .accessibilityIdentifier("customization.save-draft")
                        if library.drafts.contains(module) {
                            Button {
                                if let data = library.draft(for: module), let draft = String(data: data, encoding: .utf8) {
                                    accept(draft)
                                }
                            } label: {
                                Label(CustomizationText.text("open_draft"), systemImage: "doc.text")
                            }
                            .accessibilityIdentifier("customization.open-draft")
                            Button(role: .destructive) { confirmingDelete = true } label: {
                                Label(CustomizationText.text("delete_draft"), systemImage: "trash")
                            }
                        }
                        if library.layouts[module] != nil || (module == .widget && library.widget != nil) {
                            Button(role: .destructive) { confirmingRestore = true } label: {
                                Label(CustomizationText.text("restore"), systemImage: "arrow.counterclockwise")
                            }
                            .accessibilityIdentifier("customization.restore")
                        }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel(AppLocalization.string("show_more")) }
                    .accessibilityIdentifier("customization.editor.menu")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsGuide = true } label: {
                        Image(systemName: "questionmark.circle")
                    }
                    .accessibilityLabel(CustomizationText.text("guide"))
                    .accessibilityIdentifier("customization.guide")
                }
            }
        }
        .onAppear(perform: load)
        .onDisappear { operation?.cancel(); widgetFeedTask?.cancel() }
        .task(id: source) {
            widgetFeedTask?.cancel()
            widgetFeedTask = nil
            widgetFeedValue = nil
            capturedSnapshot = nil
            let current = source
            if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { validation = nil; return }
            guard !Task.isCancelled else { return }
            validation = Result { try validate(current) }
            validatedSource = current
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importTypes, onCompletion: importFile)
        .sheet(item: $publishDraft) { draft in
            CustomMarketPublishSheet(
                draft: draft,
                replacesPendingVersion: activeContext?.status == .pending ? activeContext?.version : nil
            ) { result, name, summary, author, rating in
                activeContext = CustomMarketEditContext(
                    workID: result.workId,
                    module: draft.module,
                    version: result.version,
                    status: .pending,
                    name: name,
                    summary: summary,
                    authorName: author,
                    contentRating: rating,
                    rejectReason: nil,
                    revokedReason: nil,
                    initialSource: source
                )
            }
        }
        .sheet(item: $review, onDismiss: openInstalledExtension) { preview in
            WebExtensionReviewView(preview: preview) { record in
                extensionToOpen = record.id
                showSuccess("installed")
            }
        }
        .sheet(item: $installedDetails) { item in
            NavigationStack {
                Group {
                    switch item {
                    case .script(let record): UserScriptEditorView(script: record)
                    case .browserExtension(let id): WebExtensionManagementView(id: id)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(AppLocalization.string("done")) { installedDetails = nil }
                            .accessibilityIdentifier("customization.installed-details.close")
                    }
                }
            }
        }
        .sheet(isPresented: $showsPrompt) { promptSheet }
        .sheet(isPresented: $showsWidgetSettings) {
            if case .widget(let configuration) = preview {
                CustomizationWidgetSettingsView(configuration: configuration, wallpaper: widgetWallpaper) { edited in
                    if let data = edited.editorData {
                        if edited.layout == .shortcuts {
                            let count = edited.shortcuts?.count ?? 0
                            widgetSize = count > 8 ? .large : count > 4 ? .medium : .small
                        }
                        accept(String(decoding: data, as: UTF8.self))
                    }
                }
            }
        }
        .sheet(isPresented: $showsGuide) {
            NavigationStack {
                CustomizationGuideView(module: module)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button(AppLocalization.string("done")) { showsGuide = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showsSavedCopies, onDismiss: handleSavedSelection) { savedCopiesSheet }
        .sheet(item: $sourceShare) { CustomizationSourceShareSheet(file: $0) }
        .fullScreenCover(isPresented: $showsSourceEditor) {
            CustomizationSourceEditor(source: source, module: module, onDone: accept)
        }
        .sheet(isPresented: $showsHTMLInterfaces) {
            NavigationStack {
                List {
                    Section {
                        interfaceRow("Soulo.getContext()", description: "html_api_context")
                        interfaceRow("Soulo.getContext().quickLinks", label: AppLocalization.string("ntp_quick_links"))
                        interfaceRow("Soulo.getContext().wrapQuickLinks", label: FeatureText.text("Wrap links on Home"))
                        interfaceRow("Soulo.perform(\"quickLinks\")", label: FeatureText.text("Manage Quick Links"))
                        interfaceRow("Soulo.search(query)", description: "html_api_search")
                        interfaceRow("Soulo.voiceSearch()", description: "html_api_voice")
                        interfaceRow("soulo:contextchange", description: "html_api_context_event")
                        interfaceRow("Soulo.open(url)", description: "html_api_open")
                        interfaceRow("Soulo.perform(action)", description: "html_api_perform")
                        interfaceRow("Soulo.getState() / Soulo.setState()", description: "html_api_storage")
                        interfaceRow("Soulo.fetch() / fetch()", description: "html_api_fetch")
                        interfaceRow("navigator.geolocation", description: "html_api_geo")
                        interfaceRow("Soulo.haptic(style)", description: "html_api_haptic")
                        interfaceRow("Soulo.icon(name)", description: "html_api_icon")
                        interfaceRow("Soulo.image(name)", description: "html_api_image")
                        interfaceRow("soulo-zoom", description: "html_api_zoom")
                        interfaceRow("data-soulo-action", description: "html_api_cached_actions")
                        if module == .home {
                            interfaceRow("soulo-top-controls", description: "html_api_top_controls")
                            interfaceRow("Soulo.setChrome(options)", description: "html_api_chrome")
                            interfaceRow("data-soulo-surface", description: "html_api_home_chrome")
                        } else {
                            interfaceRow("soulo-wallpaper", description: "html_api_wallpaper")
                            interfaceRow("Soulo.newTabAction(action, value)", description: "html_api_standard_new_tab")
                        }
                    }
                    Section {
                        ForEach(CustomizationHTML.actions(for: module)) { action in
                            LabeledContent(action.title) {
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(action.rawValue).font(.footnote.monospaced())
                                    Text(action.symbol).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Section(CustomizationText.text("html_builtin_images")) {
                        ForEach(CustomizationHTMLAssets.imageNames, id: \.self) { name in
                            Label {
                                Text(name).font(.footnote.monospaced()).textSelection(.enabled)
                            } icon: {
                                Image(name).resizable().scaledToFit().frame(width: 24, height: 24)
                            }
                        }
                    }
                }
                .navigationTitle(CustomizationText.text("html_api"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(AppLocalization.string("done")) { showsHTMLInterfaces = false }
                    }
                }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { enlargedPreview != nil }, set: { if !$0 { enlargedPreview = nil } })) {
            if let layout = enlargedPreview {
                NavigationStack {
                    Group {
                        if layout.html?.landingPreset != nil {
                            CustomizationLandingPreview(layout: layout, module: module, fillsViewport: true)
                        } else if layout.html != nil || layout.standardNewTab == true {
                            CustomizationLandingPreview(layout: layout, module: module, fillsViewport: true, drawsWallpaper: false)
                                .ignoresSafeArea(.container, edges: .vertical)
                        } else {
                            ScrollView {
                                CustomizationLandingPreview(layout: layout, module: module)
                                    .frame(maxWidth: 620)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .background {
                        if layout.html?.usesWallpaper == true || layout.standardNewTab == true {
                            CustomizationWallpaperBackdrop()
                        } else if layout.html?.landingPreset != nil {
                            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
                        } else {
                            layout.palette.background.ignoresSafeArea()
                        }
                    }
                    .toolbarBackground(.hidden, for: .navigationBar)
                    .navigationTitle(module.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(AppLocalization.string("done")) { enlargedPreview = nil }
                        }
                        if layout.html?.usesWallpaper == true || layout.standardNewTab == true {
                            ToolbarItem(placement: .primaryAction) {
                                Button { showsPreviewWallpaperSettings = true } label: {
                                    Label(AppLocalization.string("settings_wallpaper"), systemImage: "photo")
                                }
                                .accessibilityIdentifier("customization.preview.wallpaper")
                            }
                        }
                    }
                    .preferredColorScheme(layout.html?.landingPreset != nil || layout.html?.usesWallpaper == true || layout.standardNewTab == true
                        ? nil : layout.palette.colorScheme)
                    .sheet(isPresented: $showsPreviewWallpaperSettings) {
                        HomeToolbarDestinationView(action: .wallpaper)
                    }
                }
            }
        }
        .alert(CustomizationText.text("save_copy"), isPresented: $namingCopy) {
            TextField(CustomizationText.text("copy_name"), text: $newCopyName)
            Button(AppLocalization.string("save")) { saveCopy() }
                .disabled(newCopyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newCopyName.count > 80)
            Button(AppLocalization.string("cancel"), role: .cancel) {}
        }
        .confirmationDialog(CustomizationText.text("restore"), isPresented: $confirmingRestore, titleVisibility: .visible) {
            Button(CustomizationText.text("restore"), role: .destructive) {
                do {
                    try library.restore(module)
                    showSuccess("restored")
                } catch { self.error = error.localizedDescription }
            }
        }
        .confirmationDialog(CustomizationText.text("delete_draft"), isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button(AppLocalization.string("delete"), role: .destructive) {
                do {
                    try library.deleteDraft(module)
                    showSuccess("draft_deleted")
                } catch { self.error = error.localizedDescription }
            }
        }
        .alert(AppLocalization.string("error"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(AppLocalization.string("done"), role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private var newTabHomeNotice: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 12) {
                    Image(systemName: "house")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Color.themePrimary)
                        .frame(width: 54, height: 54)
                        .background(Color.themePrimary.opacity(0.13), in: RoundedRectangle(cornerRadius: 17))
                        .accessibilityHidden(true)
                    Text(AppLocalization.string("home_screen"))
                        .font(.title3.bold())
                    Text(FeatureText.text("new_tabs_use_home_description"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("customization.new-tab.home-notice")
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(22)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height)
            }
            .compatibleSizeBasedBounce()
        }
        .background {
            WallpaperBackground(isAnimating: false, reportsAppearance: false)
                .overlay(.ultraThinMaterial)
                .accessibilityHidden(true)
        }
    }

    private func marketStatusBanner(_ banner: (workID: String, version: Int, status: MarketVersionStatus, name: String, rejectReason: String?, revokedReason: String?)) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: banner.status == .rejected || banner.status == .revoked ? "exclamationmark.triangle.fill" : "paperplane.circle.fill")
                    .foregroundStyle(CustomMarketStatusText.color(banner.status))
                Text("\(banner.name) · v\(banner.version)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(CustomMarketStatusText.label(banner.status))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(CustomMarketStatusText.color(banner.status))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(CustomMarketStatusText.color(banner.status).opacity(0.12), in: Capsule())
                    .accessibilityIdentifier("customization.market-status")
            }
            if let reason = banner.rejectReason, banner.status == .rejected {
                Text(CustomizationText.format("market_reason", reason))
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("customization.market-reject-reason")
            } else if let reason = banner.revokedReason, banner.status == .revoked {
                Text(CustomizationText.format("market_reason", reason))
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("customization.market-banner")
    }

    private func previewCard(landingHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let preview {
                switch preview {
                case .landing(let layout):
                    CustomizationLandingPreview(
                        layout: layout,
                        module: module,
                        fillsViewport: true,
                        onArtwork: { data in
                            if case .landing(let current) = preview, let html = current.html, html == layout.html {
                                htmlArtwork = data
                                capturedHTML = html
                            }
                        },
                        onSnapshot: { snapshot in
                            if case .landing(let current) = preview, current.html == layout.html {
                                capturedSnapshot = snapshot
                            }
                        }
                    )
                    .frame(height: landingHeight)
                    .background(CustomizationPreviewCaptureAnchor(capture: previewCapture))
                    .overlay(alignment: .topTrailing) {
                        Button { enlargedPreview = layout } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(layout.palette.foreground)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(capturingPreview ? 0 : 1)
                        .accessibilityIdentifier("customization.preview.expand")
                        .accessibilityLabel(CustomizationText.text("preview_fullscreen"))
                    }
                case .platform(let platform):
                    platformPreview(platform)
                case .widget(let configuration):
                    VStack(spacing: 14) {
                        SouloCustomWidgetContent(configuration: configuration, isWide: widgetSize != .small, feedValue: widgetFeedValue, isLarge: widgetSize == .large)
                            .padding(16)
                            .frame(maxWidth: widgetSize != .small ? 324 : 156)
                            .frame(height: widgetSize == .large ? 320 : 156)
                            .background {
                                SouloCustomWidgetBackground(palette: configuration.palette, wallpaper: widgetWallpaper,
                                    customColor: SouloCustomWidgetConfiguration.Colors.color(configuration.colors?.background))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 26))
                        Picker(CustomizationText.text("widget_size"), selection: $widgetSize) {
                            Text(CustomizationText.text("widget_small")).tag(CustomWidgetPreviewSize.small)
                            Text(CustomizationText.text("widget_medium")).tag(CustomWidgetPreviewSize.medium)
                            Label("4 × 4", systemImage: "square.grid.3x3").tag(CustomWidgetPreviewSize.large)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 260)
                        Button { showsWidgetSettings = true } label: {
                            Label(CustomizationText.text("widget_edit_settings"), systemImage: "slider.horizontal.3")
                                .font(.subheadline.weight(.semibold))
                                .frame(minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                        .tint(Color.themePrimary)
                        .accessibilityIdentifier("customization.widget.settings")
                        if let feed = configuration.feed {
                            Button {
                                widgetFeedTask = Task {
                                    do {
                                        let value = try await feed.fetch()
                                        try Task.checkCancellation()
                                        widgetFeedValue = value
                                    } catch is CancellationError { }
                                    catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                                    if !Task.isCancelled { widgetFeedTask = nil }
                                }
                            } label: {
                                Label(CustomizationText.text("widget_test_feed"), systemImage: "arrow.clockwise")
                                    .font(.footnote.weight(.semibold))
                            }
                            .disabled(widgetFeedTask != nil)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity)
                case .script(let script):
                    permissionPreview(name: script.name, summary: script.metadata.description, sites: script.metadata.patterns,
                        permissions: script.metadata.grants.filter { $0.lowercased() != "none" },
                        dependencies: script.metadata.requiredURLs, domains: script.metadata.connectDomains,
                        timing: script.metadata.injectionTime,
                        allSitesWhenEmpty: true)
                case .webExtension(let package):
                    permissionPreview(name: package.name, summary: package.summary, icon: package.icon,
                                      sites: package.sites, permissions: package.permissions)
                }
            } else {
                VStack(spacing: 9) {
                    Image(systemName: module.symbol).font(.system(size: 28, weight: .medium))
                        .foregroundStyle(Color.themePrimary)
                        .accessibilityHidden(true)
                    Text(CustomizationText.text("preview_empty"))
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(18)
                .frame(maxWidth: .infinity, minHeight: 136)
            }
        }
        .background(Color.themeCard)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("customization.preview")
    }

    private func interfaceRow(_ name: String, description: String) -> some View {
        interfaceRow(name, label: CustomizationText.text(description))
    }

    private func interfaceRow(_ name: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.subheadline.monospaced().weight(.medium))
            Text(label).font(.footnote).foregroundStyle(.secondary)
        }
        .textSelection(.enabled)
    }

    private func iconPreview(_ image: UIImage, size: CGFloat) -> some View {
        Image(uiImage: image).resizable().interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.23))
            .accessibilityHidden(true)
    }

    private func platformPreview(_ platform: CustomizationPlatform) -> some View {
        let known = Dictionary(platforms.allPlatforms().map { ($0.searchURLTemplate, $0) },
                               uniquingKeysWith: { first, _ in first })
        return LazyVStack(alignment: .leading, spacing: 15) {
            ForEach(Array(platform.document.groups.enumerated()), id: \.offset) { index, group in
                let name = group.name ?? group.region.map { platforms.regionDisplayName(for: $0) } ?? destinationName
                if index > 0 { Divider() }
                HStack {
                    Text(name).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(group.platforms.count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 67), spacing: 6)], spacing: 6) {
                    ForEach(Array(group.platforms.enumerated()), id: \.offset) { _, item in
                        VStack(spacing: 5) {
                            if let match = known[item.url] {
                                PlatformIconView(platform: match, size: 27)
                            } else {
                                BookmarkFaviconView(urlString: item.homeURL ?? SearchPlatformURLInput.derivedHomeURL(from: item.url), size: 27)
                                    .accessibilityHidden(true)
                            }
                            Text(item.name).font(.caption2.weight(.medium)).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if platform.document.groups.count == 1, let items = platform.document.groups.first?.platforms,
               items.count == 1, let item = items.first, item.interactionType != .aiChat {
                PlatformTrialSearch(template: item.url).id(item.url)
            }
        }
        .padding(14)
    }

    private var destinationName: String {
        switch scope {
        case .region(let region): platforms.regionDisplayName(for: region)
        case .custom(let id): platforms.customGroups.first(where: { $0.id == id })?.name ?? CustomizationText.text("destination")
        }
    }

    private func permissionPreview(name: String, summary: String?, icon: UIImage? = nil, sites: [String], permissions: [String],
                                   dependencies: [String] = [], domains: [String] = [],
                                   timing: UserScriptInjectionTime? = nil, allSitesWhenEmpty: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if let icon { iconPreview(icon, size: 36) }
                else {
                    Image(systemName: module.symbol).foregroundStyle(Color.themePrimary)
                        .frame(width: 36, height: 36)
                        .background(Color.themePrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.headline)
                    if let summary, !summary.isEmpty {
                        Text(summary).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            if allSitesWhenEmpty || !sites.isEmpty {
                permissionRow("userscript_access_title", values: sites,
                    fallback: "userscript_access_all_sites")
            }
            permissionRow("userscript_permissions_title", values: permissions,
                fallback: "userscript_no_extra_permissions")
            if !dependencies.isEmpty {
                permissionRow("userscript_external_requirements", values: dependencies, fallback: "userscript_no_extra_permissions")
            }
            if !domains.isEmpty {
                permissionRow("userscript_network_title", values: domains, fallback: "userscript_no_extra_permissions")
            }
            if let timing {
                let key = timing == .documentStart ? "userscript_document_start" : "userscript_document_end"
                permissionRow("userscript_run_at", values: [AppLocalization.string(key)], fallback: key)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func permissionRow(_ key: String, values: [String], fallback: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(AppLocalization.string(key)).font(.caption.weight(.semibold))
            Text(values.isEmpty ? AppLocalization.string(fallback) : values.joined(separator: "\n"))
                .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private var copyPromptButton: some View {
        Button {
            showsPrompt = true
        } label: {
            dockLabel(CustomizationText.text("dock_prompt")) {
                Text("AI")
                    .font(.system(.caption2, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(Color.themePrimary.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .accessibilityLabel(CustomizationText.text("ai_prompt_title"))
        .accessibilityIdentifier("customization.copy-prompt")
    }

    private var promptSheet: some View {
        let previewHTML: String? = if case .landing(let landing) = preview {
            landing.html?.source
        } else {
            nil
        }
        let previewWidget: SouloCustomWidgetConfiguration? = if case .widget(let widget) = preview {
            widget
        } else {
            nil
        }
        let prompt = CustomizationExamples.prompt(for: module, previewHTML: previewHTML, previewWidget: previewWidget)
        let help = previewHTML != nil ? "ai_prompt_help_current" : previewWidget != nil ? "ai_prompt_help_widget" : "ai_prompt_help"
        return NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(CustomizationText.text(help))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(prompt)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .accessibilityIdentifier("customization.prompt.text")
                }
                .background(Color.themeGroupedBg, in: RoundedRectangle(cornerRadius: 14))
                Button {
                    UIPasteboard.general.string = prompt
                    showSuccess("prompt_copied")
                    showsPrompt = false
                } label: {
                    Label(CustomizationText.text("copy_prompt"), systemImage: "document.on.document")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.themePrimary)
                .accessibilityIdentifier("customization.prompt.copy")
            }
            .padding(16)
            .navigationTitle(CustomizationText.text("ai_prompt_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("done")) { showsPrompt = false }
                }
            }
        }
    }

    @ViewBuilder
    private var exampleButton: some View {
        if module == .widget {
            Menu {
                ForEach(CustomizationExamples.WidgetPreset.allCases, id: \.self) { preset in
                    Button {
                        if source == preset.source {
                            accept(sourceBeforeExample)
                        } else {
                            if !isExampleSelected { sourceBeforeExample = source }
                            accept(preset.source)
                            widgetSize = (preset == .shortcuts || preset == .grid) ? .medium : .small
                        }
                    } label: {
                        Label(preset.title, systemImage: source == preset.source ? "checkmark" : preset.symbol)
                    }
                    .accessibilityIdentifier("customization.widget." + preset.rawValue)
                }
            } label: { exampleLabel }
            .accessibilityIdentifier("customization.example")
            .disabled(busy)
        } else {
            Button(action: toggleExample) { exampleLabel }
                .accessibilityIdentifier("customization.example")
                .accessibilityAddTraits(isExampleSelected ? .isSelected : [])
                .disabled(busy)
        }
    }

    private var exampleLabel: some View {
        dockLabel(AppLocalization.string("example")) {
            dockIcon(isExampleSelected ? "checkmark.circle.fill" : "lightbulb")
        }
        .foregroundStyle(isExampleSelected ? Color.themePrimary : Color.primary)
    }

    private var isExampleSelected: Bool {
        if source.isEmpty { return false }
        if module == .widget {
            return CustomizationExamples.WidgetPreset.allCases.contains { $0.source == source }
        }
        return source == exampleSource
    }

    private var copies: [SavedCustomization] { library.savedCopies.filter { $0.module == module } }

    private func dockIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .medium))
    }

    private func dockLabel<Icon: View>(_ title: String, @ViewBuilder icon: () -> Icon) -> some View {
        VStack(spacing: 4) {
            icon().frame(height: 21).accessibilityHidden(true)
            Text(title).font(.caption2.weight(.medium)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 46)
        .contentShape(Rectangle())
    }

    private var installedCount: Int {
        installStore.all.values.filter { $0.module.customizationModule == module }.count
    }

    private var editorTools: some View {
        let savedCount = copies.count + installedCount
        return HStack(spacing: 2) {
            exampleButton
            Button { showsSavedCopies = true } label: {
                dockLabel(CustomizationText.text("dock_saved")) {
                    dockIcon("tray.full")
                        .overlay(alignment: .topTrailing) {
                            if savedCount > 0 {
                                Text(savedCount > 99 ? "99+" : savedCount.formatted())
                                    .font(.system(size: 8, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 3)
                                    .frame(minWidth: 13, minHeight: 13)
                                    .background(Color.themePrimary, in: Capsule())
                                    .fixedSize()
                                    .offset(x: 8, y: -4)
                            }
                        }
                }
            }
            .accessibilityValue(savedCount > 0 ? savedCount.formatted() : "")
            .accessibilityIdentifier("customization.copies")
            if module.supportsSavedCopies {
                Button {
                    newCopyName = savedCopyName ?? module.title
                    namingCopy = true
                } label: {
                    dockLabel(CustomizationText.text("dock_save")) { dockIcon("plus.square.on.square") }
                }
                .disabled(inputBytes == nil || busy)
                .accessibilityLabel(CustomizationText.text("save_copy"))
                .accessibilityIdentifier("customization.save-copy")
            }
            copyPromptButton
            Button { showsSourceEditor = true } label: {
                dockLabel(CustomizationText.text("dock_code")) { dockIcon("chevron.left.forwardslash.chevron.right") }
            }
            .disabled(busy)
            .accessibilityLabel(CustomizationText.text("source_fullscreen"))
            .accessibilityIdentifier("customization.source.expand")

            Menu {
                Button { importing = true } label: {
                    Label(CustomizationText.text("import"), systemImage: "arrow.down.doc")
                }
                .disabled(busy)
                .accessibilityIdentifier("customization.import")
                PasteButton(payloadType: String.self) { values in
                    if let pasted = values.first { accept(pasted) }
                }
                .disabled(busy)
                .accessibilityIdentifier("customization.paste")
                Button {
                    do { sourceShare = try CustomizationSourceShareFile(source: source, module: module) }
                    catch { self.error = error.localizedDescription }
                } label: {
                    Label(AppLocalization.string("share"), systemImage: "square.and.arrow.up")
                }
                .disabled(source.nonEmpty == nil || busy)
                .accessibilityIdentifier("customization.source.share")
            } label: {
                dockLabel(CustomizationText.text("dock_more")) { dockIcon("ellipsis.circle") }
            }
            .accessibilityIdentifier("customization.tools.more")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.themePrimary)
    }

    private var savedCopiesSheet: some View {
        NavigationStack {
            List {
                if copies.isEmpty && installedCount == 0 {
                    Text(CustomizationText.text("saved_market_empty")).foregroundStyle(.secondary)
                }
                if !copies.isEmpty {
                    Section(CustomizationText.text("saved_copies")) {
                        savedCopyRows
                    }
                }
                CustomizationSavedMarketSections(module: module, applyingWorkID: marketWorkToApply, onApply: { id in
                    marketWorkToApply = id
                }, onApplied: selectAppliedMarketWork, onRemoved: removeMarketWorkFromEditor)
            }
            .navigationTitle(CustomizationText.text("dock_saved"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(AppLocalization.string("done")) { showsSavedCopies = false }
                }
            }
        }
        .task(id: marketWorkToApply) {
            if let id = marketWorkToApply { await applyMarketWork(id) }
        }
        .task(id: copies.map(\.id)) { await fillMissingCopyThumbnails() }
        .alert(CustomizationText.text("market_title"), isPresented: Binding(
            get: { marketApplyError != nil }, set: { if !$0 { marketApplyError = nil } }
        )) {
            Button(AppLocalization.string("ok"), role: .cancel) {}
        } message: {
            Text(marketApplyError ?? "")
        }
    }

    private var savedCopyRows: some View {
        let activeSource = library.activeSource(for: module)
        return ForEach(copies) { item in
            let isApplied = activeSource.map { copy(item, matches: $0) } ?? false
            HStack(spacing: 12) {
                Button {
                    savedSelection = .copy(item, apply: false)
                    showsSavedCopies = false
                } label: {
                    HStack(spacing: 10) {
                        CustomizationRowThumbnail(symbol: item.module.symbol,
                                                  image: generatedCopyThumbnails[item.id] ?? library.thumbnail(for: item))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).foregroundStyle(.primary).font(.body.weight(.medium))
                            Text(item.createdAt, format: .dateTime.year().month().day())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(marketWorkToApply != nil)
                .accessibilityIdentifier("customization.copy.open")
                if isApplied {
                    Label(CustomizationText.text("applied"), systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("customization.copy.applied")
                } else {
                    Button {
                        savedSelection = .copy(item, apply: true)
                        showsSavedCopies = false
                    } label: {
                        Text(CustomizationText.text("apply")).font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(marketWorkToApply != nil)
                    .accessibilityIdentifier("customization.copy.apply")
                }
            }
            .swipeActions {
                Button(role: .destructive) {
                    do { try library.deleteCopy(item) }
                    catch { self.error = error.localizedDescription }
                } label: { Label(AppLocalization.string("delete"), systemImage: "trash") }
            }
        }
    }

    private func copy(_ item: SavedCustomization, matches activeSource: String) -> Bool {
        guard let bytes = try? library.content(for: item),
              let text = String(data: bytes, encoding: .utf8) else { return false }
        if module == .widget {
            return (try? CustomizationInput.decode(SouloCustomWidgetConfiguration.self, from: text, module: .widget))
                == library.widget
        }
        return CustomizationInput.plainSource(CustomizationLanding.editableSource(text, for: module))
            == CustomizationInput.plainSource(activeSource)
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
        .accessibilityIdentifier("customization.platform-destination")
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.6)
            VStack(spacing: 8) {
                editorTools
                Divider().opacity(0.35)
                HStack(spacing: 10) {
                    Button(action: preparePublication) {
                        Label(CustomizationText.text("market_publish"), systemImage: "paperplane")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .tint(Color.themePrimary)
                    .disabled(busy || !canApply)
                    .accessibilityIdentifier("customization.publish")

                    Button(action: apply) {
                        Group {
                            if busy { ProgressView() }
                            else { Label(CustomizationText.text(primaryAction), systemImage: actionSymbol).lineLimit(1) }
                        }
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.themePrimary)
                    .disabled(busy || !canApply)
                    .accessibilityIdentifier("customization.apply")
                }
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 5)
            .frame(maxWidth: .infinity)
        }
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: .bottom)
        .confirmationDialog(CustomizationText.text("script_install_title"), isPresented: $confirmingScript, titleVisibility: .visible) {
            Button(AppLocalization.string("install")) { installScript() }
        } message: { Text(AppLocalization.string("userscript_detected_desc")) }
    }

    private var primaryAction: String {
        switch module {
        case .home, .newTab, .widget: "apply"
        case .platform: "import_platforms"
        case .script, .webExtension: "review_install"
        }
    }

    private var canApply: Bool {
        guard let preview else { return false }
        if case .landing(let layout) = preview, let html = layout.html { return capturedHTML == html }
        return true
    }

    private var actionSymbol: String {
        switch module {
        case .home, .newTab, .widget: "checkmark"
        case .platform: "plus"
        case .script, .webExtension: "arrow.down.app"
        }
    }

    private var importTypes: [UTType] {
        switch module {
        case .script: [.javaScript, .plainText]
        case .webExtension: [.json, .plainText, .folder, .zip, UTType(filenameExtension: "crx") ?? .data,
                             UTType(filenameExtension: "xpi") ?? .data]
        case .home, .newTab: [.html, .json, .plainText]
        case .platform, .widget: [.json, .plainText]
        }
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        if module == .widget { widgetWallpaper = SouloWidgetWallpaper.load().flatMap(UIImage.init(data:)) }
        exampleSource = CustomizationExamples.source(for: module)
        if let marketEditContext {
            activeContext = marketEditContext
            source = CustomizationLanding.editableSource(marketEditContext.initialSource, for: module)
            savedCopyName = marketEditContext.name
        } else {
            source = library.preferredEditorSource(for: module) ?? exampleSource
        }
        if let initialSavedCopy { openCopy(initialSavedCopy, applying: false) }
    }

    private func toggleExample() {
        message = nil
        if isExampleSelected {
            accept(sourceBeforeExample)
        } else {
            sourceBeforeExample = source
            accept(exampleSource)
        }
    }

    private func accept(_ text: String) {
        guard !busy else { return }
        guard text.utf8.count <= module.byteLimit else {
            error = CustomizationInputError.tooLarge.localizedDescription
            return
        }
        message = nil
        source = CustomizationLanding.editableSource(text, for: module)
    }

    private func validate(_ text: String) throws -> Preview {
        switch module {
        case .home, .newTab: return .landing(try CustomizationLanding.parse(text, module: module))
        case .platform: return .platform(try CustomizationPlatform.parse(text))
        case .widget:
            let widget = try CustomizationInput.decode(SouloCustomWidgetConfiguration.self, from: text, module: .widget)
            if let field = widget.invalidField { throw CustomizationInputError.field(field) }
            return .widget(widget)
        case .script:
            let script = try BrowserExtensionService.shared.previewUserScript(source: CustomizationInput.plainSource(text))
            guard script.metadata.name != nil else { throw CustomizationInputError.field("@name") }
            guard !script.metadata.patterns.isEmpty else { throw CustomizationInputError.field("@match") }
            return .script(script)
        case .webExtension: return .webExtension(try CustomizationExtensionPackage.parse(text))
        }
    }

    private func preparePublication() {
        guard !busy else { return }
        guard case .landing = preview else { openPublishSheet(); return }
        busy = true
        capturingPreview = true
        operation = Task { @MainActor in
            defer { capturingPreview = false; busy = false }
            await Task.yield()
            guard !Task.isCancelled else { return }
            openPublishSheet(screenshot: previewCapture.image())
        }
    }

    private func openPublishSheet(screenshot: UIImage? = nil) {
        guard let preview else { return }
        let marketMod = MarketModule(customizationModule: module)
        let linked = activeContext.map {
            (workID: $0.workID, name: $0.name, summary: $0.summary, author: $0.authorName, rating: $0.contentRating)
        }
        let defaultAuthor = linked?.author ?? ""
        let defaultRating = linked?.rating ?? .everyone

        switch preview {
        case .landing(let layout):
            guard let html = layout.html?.source else {
                error = CustomizationText.text("invalid_format")
                return
            }
            let title = linked?.name.nonEmpty ?? savedCopyName?.nonEmpty ?? extractHTMLTitle(from: html) ?? module.title
            let previewImage = screenshot ?? capturedSnapshot.map {
                CustomizationLandingPreview.marketScreenshot($0, layout: layout)
            }
            publishDraft = CustomMarketPublishDraft(
                module: marketMod,
                workID: linked?.workID,
                suggestedName: title,
                suggestedSummary: linked?.summary ?? "",
                suggestedAuthor: defaultAuthor,
                suggestedRating: defaultRating,
                previewImage: previewImage,
                payload: module == .home ? .home(html: html) : .newTab(html: html)
            )
        case .widget(let config):
            let widgetPreview = renderWidgetSnapshot(config, feedValue: widgetFeedValue)
            publishDraft = CustomMarketPublishDraft(
                module: .widget,
                workID: linked?.workID,
                suggestedName: linked?.name.nonEmpty ?? config.title,
                suggestedSummary: linked?.summary.nonEmpty ?? config.subtitle ?? "",
                suggestedAuthor: defaultAuthor,
                suggestedRating: defaultRating,
                previewImage: widgetPreview,
                payload: .widget(config)
            )
        case .platform(let platform):
            let items = platform.document.groups.flatMap(\.platforms).compactMap { item -> MarketPackage.Platform? in
                guard item.interactionType != .aiChat else { return nil }
                let home = item.homeURL ?? SearchPlatformURLInput.derivedHomeURL(from: item.url)
                return MarketPackage.Platform(name: item.name, homeURL: home, url: item.url)
            }
            guard let first = items.first else {
                error = CustomizationInputError.format.localizedDescription
                return
            }
            publishDraft = CustomMarketPublishDraft(
                module: .platform,
                workID: linked?.workID,
                suggestedName: linked?.name.nonEmpty ?? first.name,
                suggestedSummary: linked?.summary ?? "",
                suggestedAuthor: defaultAuthor,
                suggestedRating: defaultRating,
                previewImage: nil,
                payload: .platforms(items)
            )
        case .script(let script):
            do {
                try CustomMarketCodeAudit.auditUserScript(script.source)
            } catch {
                self.error = error.localizedDescription
                return
            }
            publishDraft = CustomMarketPublishDraft(
                module: .script,
                workID: linked?.workID,
                suggestedName: linked?.name.nonEmpty ?? script.name,
                suggestedSummary: linked?.summary.nonEmpty ?? script.metadata.description ?? "",
                suggestedAuthor: defaultAuthor,
                suggestedRating: defaultRating,
                previewImage: nil,
                payload: .script(
                    source: script.source,
                    sites: script.metadata.patterns,
                    permissions: script.metadata.grants.filter { $0.lowercased() != "none" }
                )
            )
        case .webExtension(let pkg):
            do {
                try CustomMarketCodeAudit.auditExtension(pkg)
            } catch {
                self.error = error.localizedDescription
                return
            }
            publishDraft = CustomMarketPublishDraft(
                module: .webExtension,
                workID: linked?.workID,
                suggestedName: linked?.name.nonEmpty ?? pkg.name,
                suggestedSummary: linked?.summary.nonEmpty ?? pkg.summary ?? "",
                suggestedAuthor: defaultAuthor,
                suggestedRating: defaultRating,
                previewImage: pkg.icon,
                payload: .webExtension(rawJSON: source, parsed: pkg)
            )
        }
    }

    private func extractHTMLTitle(from html: String) -> String? {
        for pattern in [#"(?is)<title[^>]*>(.*?)</title>"#, #"(?is)<h1[^>]*>(.*?)</h1>"#] {
            if let range = html.range(of: pattern, options: .regularExpression) {
                let raw = String(html[range]).replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.count >= 2 { return String(raw.prefix(40)) }
            }
        }
        return nil
    }

    private func renderWidgetSnapshot(_ config: SouloCustomWidgetConfiguration, feedValue: String?) -> UIImage? {
        let view = SouloCustomWidgetContent(configuration: config, isWide: widgetSize != .small, feedValue: feedValue, isLarge: widgetSize == .large)
            .padding(18)
            .frame(width: widgetSize == .small ? 200 : 360, height: widgetSize == .large ? 360 : 200)
            .background {
                SouloCustomWidgetBackground(palette: config.palette, wallpaper: nil,
                    customColor: SouloCustomWidgetConfiguration.Colors.color(config.colors?.background))
            }
            .clipShape(RoundedRectangle(cornerRadius: 28))
            .padding(16)
            .background(Color(hex: "141824"))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.uiImage
    }

    private func importFile(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            if module == .webExtension && !["json", "txt"].contains(url.pathExtension.lowercased()) {
                prepareExtension(file: url)
            } else { accept(try CustomizationInput.text(from: url, module: module)) }
        } catch { self.error = error.localizedDescription }
    }

    private func saveDraft() {
        guard let inputBytes else { return }
        do {
            try library.saveDraft(inputBytes, for: module)
            showSuccess("draft_saved")
        } catch { self.error = error.localizedDescription }
    }

    private func copyThumbnail() -> Data? {
        let image: UIImage?
        switch preview {
        case .landing(let layout):
            image = previewCapture.image() ?? capturedSnapshot.map { CustomizationLandingPreview.marketScreenshot($0, layout: layout) }
        case .widget(let widget):
            image = renderWidgetSnapshot(widget, feedValue: widgetFeedValue)
        default:
            image = nil
        }
        return image.flatMap(CustomizationLibrary.thumbnailData(for:))
    }

    private func fillMissingCopyThumbnails() async {
        let renderer = CustomizationCopyThumbnailRenderer()
        for copy in copies where generatedCopyThumbnails[copy.id] == nil && library.thumbnail(for: copy) == nil {
            guard !Task.isCancelled else { return }
            guard let bytes = try? library.content(for: copy), let source = String(data: bytes, encoding: .utf8) else { continue }
            let image: UIImage?
            if copy.module.isLanding, let layout = try? CustomizationLanding.parse(source, module: copy.module) {
                image = await renderer.image(for: layout, module: copy.module)
            } else if copy.module == .widget,
                      let widget = try? CustomizationInput.decode(SouloCustomWidgetConfiguration.self, from: source, module: .widget) {
                image = renderWidgetSnapshot(widget, feedValue: nil)
            } else {
                continue
            }
            guard !Task.isCancelled else { return }
            if let image, let data = CustomizationLibrary.thumbnailData(for: image) {
                library.cacheThumbnail(data, for: copy)
                generatedCopyThumbnails[copy.id] = UIImage(data: data)
            }
        }
    }

    private func saveCopy() {
        guard let inputBytes else { return }
        do {
            try library.saveCopy(inputBytes, name: newCopyName, for: module, thumbnail: copyThumbnail())
            savedCopyName = newCopyName.trimmingCharacters(in: .whitespacesAndNewlines)
            showSuccess("copy_saved")
        } catch { self.error = error.localizedDescription }
    }

    private func handleSavedSelection() {
        marketWorkToApply = nil
        marketApplyError = nil
        defer { savedSelection = nil }
        switch savedSelection {
        case .copy(let item, let apply):
            openCopy(item, applying: apply)
        case .work(let work):
            let text = module == .platform ? work.package.editorSourceText() : library.activeSource(for: module)
            if let text {
                accept(text)
                savedCopyName = work.name
                if activeContext?.workID != work.id { activeContext = nil }
                showSuccess("applied")
            }
        case nil:
            break
        }
    }

    private func selectAppliedMarketWork(_ work: MarketWorkDetail) {
        guard work.module.customizationModule == module else { return }
        savedSelection = .work(work)
        showsSavedCopies = false
    }

    private func removeMarketWorkFromEditor(_ id: String, previousSource: String?) {
        if activeContext?.workID == id { activeContext = nil }
        guard let previousSource,
              source == CustomizationLanding.editableSource(previousSource, for: module) else { return }
        let draft = library.preferredEditorSource(for: module)
        accept(draft == previousSource ? exampleSource : (draft ?? exampleSource))
        savedCopyName = nil
    }

    private func applyMarketWork(_ id: String) async {
        defer { if marketWorkToApply == id { marketWorkToApply = nil } }
        do {
            let work = try await CustomMarketClient().work(id: id)
            try Task.checkCancellation()
            guard work.id == id, work.module.customizationModule == module else {
                throw CustomMarketError.invalidResponse
            }
            guard CustomMarketConfiguration.isVersion(CustomMarketConfiguration.appVersion, atLeast: work.minSouloVersion) else {
                marketApplyError = CustomizationText.format("market_requires", work.minSouloVersion)
                return
            }
            try CustomMarketInstaller(platforms: platforms, library: library, records: installStore)
                .applyInstalledWork(work, into: scope)
            selectAppliedMarketWork(work)
        } catch {
            guard !Task.isCancelled else { return }
            if let error = error as? CustomMarketError, error.isNotFound {
                marketApplyError = CustomizationText.text("market_unavailable")
            } else {
                marketApplyError = error.localizedDescription
            }
        }
    }

    private func openCopy(_ item: SavedCustomization, applying: Bool) {
        guard item.module == module, !busy else { return }
        do {
            let data = try library.content(for: item)
            guard let text = String(data: data, encoding: .utf8) else { throw CustomizationInputError.format }
            if text != source { activeContext = nil }
            accept(text)
            if applying { try applyPreview(validate(text)) }
            savedCopyName = item.name
        } catch { self.error = error.localizedDescription }
    }

    private func apply() {
        message = nil
        guard let preview else { return }
        do { try applyPreview(preview) }
        catch { self.error = error.localizedDescription }
    }

    private func applyPreview(_ preview: Preview) throws {
        switch preview {
        case .landing(let layout):
            try library.apply(layout, for: module, artwork: layout.html == capturedHTML ? htmlArtwork : nil)
            showSuccess("applied")
        case .widget(let configuration):
            try library.applyWidget(configuration)
            showSuccess("applied")
        case .platform(let platform):
            let result: PlatformImportResult
            switch scope {
            case .region(let region): result = platforms.applyImport(platform.document, groupName: nil, region: region)
            case .custom(let id): result = platforms.applyImport(platform.document, groupName: nil, intoGroupID: id)
            }
            guard result.matchedPlatforms > 0 else { throw CustomizationInputError.field(CustomizationText.text("destination")) }
            showSuccess(result.addedPlatforms > 0 || result.changedGroups > 0 ? "platform_added" : "platform_exists")
        case .script(let script):
            scriptToInstall = script
            confirmingScript = true
        case .webExtension(let package): prepareExtension(package: package)
        }
    }

    private func installScript() {
        guard !busy, let script = scriptToInstall else { return }
        scriptToInstall = nil
        busy = true
        operation = Task { @MainActor in
            defer { busy = false }
            do {
                let service = BrowserExtensionService.shared
                let record: UserScriptRecord
                if let existing = service.userScripts.first(where: {
                    $0.isBuiltIn != true && $0.source == script.source && $0.matchPatterns == script.metadata.patterns
                }) {
                    if !existing.isEnabled { service.setUserScriptEnabled(existing.id, enabled: true) }
                    record = service.userScript(id: existing.id) ?? existing
                } else {
                    record = try await service.saveUserScriptResolvingRequirements(id: nil, fallbackName: script.name,
                        source: script.source, explicitPatterns: nil, injectionTime: nil)
                }
                showSuccess("installed")
                installedDetails = .script(record)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func openInstalledExtension() {
        guard let id = extensionToOpen else { return }
        extensionToOpen = nil
        BrowserExtensionService.shared.openInstalledWebExtensionPopup(id, in: tabManager) { opened in
            if !opened { installedDetails = .browserExtension(id) }
        }
    }

    private func prepareExtension(file: URL? = nil, package: CustomizationExtensionPackage? = nil) {
        guard !busy else { return }
        busy = true
        operation = Task { @MainActor in
            defer { busy = false }
            do {
                let service = BrowserExtensionService.shared
                let prepared: WebExtensionInstallPreview
                if let package {
                    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: directory) }
                    try package.write(to: directory)
                    prepared = try await service.previewWebExtension(from: directory)
                } else if let file {
                    prepared = try await service.previewWebExtension(from: file)
                } else { return }
                if Task.isCancelled { service.discardWebExtensionPreview(prepared) }
                else { review = prepared }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func showSuccess(_ key: String) {
        message = CustomizationText.text(key)
        toastID = UUID()
        HapticsManager.success()
    }
}

@MainActor
private final class CustomizationPreviewCapture {
    weak var anchor: UIView?

    func image() -> UIImage? {
        guard let anchor, let window = anchor.window else { return nil }
        let rect = anchor.convert(anchor.bounds, to: window).integral
        guard rect.width > 10, rect.height > 10, window.bounds.contains(rect) else { return nil }
        var parent = anchor.superview
        while let view = parent, view !== window {
            if view.clipsToBounds, !view.convert(view.bounds, to: window).insetBy(dx: -1, dy: -1).contains(rect) {
                return nil
            }
            parent = view.superview
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(window.screen.scale, 2)
        var drawn = false
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            drawn = window.drawHierarchy(in: window.bounds.offsetBy(dx: -rect.minX, dy: -rect.minY), afterScreenUpdates: true)
        }
        return drawn ? image : nil
    }
}

private struct CustomizationPreviewCaptureAnchor: UIViewRepresentable {
    let capture: CustomizationPreviewCapture

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        capture.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

private struct CustomizationSourceEditor: View {
    @State var source: String
    let module: CustomizationModule
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sourceShare: CustomizationSourceShareFile?
    @State private var shareError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextEditor(text: $source)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 12)
                    .accessibilityLabel(CustomizationText.text("source"))
                    .accessibilityIdentifier("customization.source.fullscreen")
                if source.utf8.count > module.byteLimit {
                    Text(CustomizationText.text("too_large"))
                        .font(.footnote).foregroundStyle(.red).padding(10)
                }
            }
            .background(Color.themeGroupedBg)
            .navigationTitle(CustomizationText.text("source"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        do { sourceShare = try CustomizationSourceShareFile(source: source, module: module) }
                        catch { shareError = error.localizedDescription }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(source.nonEmpty == nil)
                    .accessibilityLabel(AppLocalization.string("share"))
                    .accessibilityIdentifier("customization.source.fullscreen-share")
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(AppLocalization.string("done")) { onDone(source); dismiss() }
                        .disabled(source.utf8.count > module.byteLimit)
                        .accessibilityIdentifier("customization.source.done")
                }
            }
        }
        .sheet(item: $sourceShare) { CustomizationSourceShareSheet(file: $0) }
        .alert(AppLocalization.string("error"), isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
            Button(AppLocalization.string("done"), role: .cancel) { shareError = nil }
        } message: { Text(shareError ?? "") }
    }
}

final class CustomizationSourceShareFile: Identifiable {
    let url: URL
    private let directory: URL

    init(source: String, module: CustomizationModule) throws {
        let manager = FileManager.default
        let legacyLayout = module.isLanding && CustomizationInput.plainSource(source).first == "{"
        let fileName: String
        switch module {
        case .home: fileName = legacyLayout ? "soulo-home.json" : "soulo-home.html"
        case .newTab: fileName = legacyLayout ? "soulo-new-tab.json" : "soulo-new-tab.html"
        case .widget: fileName = "soulo-widget.json"
        case .platform: fileName = "soulo-search-platform.json"
        case .script: fileName = "soulo-script.user.js"
        case .webExtension: fileName = "soulo-extension.json"
        }
        directory = manager.temporaryDirectory.appendingPathComponent("SouloSource-\(UUID())", isDirectory: true)
        url = directory.appendingPathComponent(fileName)
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data(source.utf8).write(to: url, options: .atomic)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private struct CustomizationSourceShareSheet: UIViewControllerRepresentable {
    let file: CustomizationSourceShareFile

    func makeUIViewController(context: Context) -> UIActivityViewController {
        CustomizationSourceActivityController(file: file)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private final class CustomizationSourceActivityController: UIActivityViewController {
    private let file: CustomizationSourceShareFile

    init(file: CustomizationSourceShareFile) {
        self.file = file
        super.init(activityItems: [file.url], applicationActivities: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
