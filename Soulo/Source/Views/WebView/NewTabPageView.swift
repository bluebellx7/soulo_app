import SwiftUI
import CoreData
import UIKit

/// Saved pages are shared with the library; favorite marks choose quick links.
struct NewTabPageView: View {
    @Environment(\.managedObjectContext) private var modelContext
    @State private var sharingBookmark: BookmarkRecord?
    @State private var managingQuickLinks = false
    @State private var pressedLink: BookmarkListEntry?
    @State private var pressedLinkFrame = CGRect.zero
    @AppStorage(QuickLinkAppearance.iconSizeKey) private var linkSize = QuickLinkAppearance.standard
    @AppStorage(QuickLinkAppearance.showsNamesKey) private var linkNames = QuickLinkAppearance.defaultShowsNames
    private var linkAppearance: QuickLinkAppearance { QuickLinkAppearance(size: linkSize, showsNames: linkNames) }
    @AppStorage(HomePageElement.wrapQuickLinksKey) private var wrapQuickLinks = QuickLinkAppearance.defaultWrap
    @State private var editingBookmark: BookmarkRecord?
    @State private var deletingBookmark: BookmarkRecord?
    @State private var notice: String?
    @State private var platformPrompt: PlatformSearchPrompt.Request?
    @State private var customDestination: HomeToolbarAction?
    @State private var showSettings = false
    var tabManager: TabManager?
    var onSearch: ((String, PlatformRegion, UUID?, SearchPlatform?) -> Void)? = nil
    var onVoiceSearch: (() -> Void)? = nil
    var onCustomAction: ((HomeToolbarAction) -> Void)? = nil
    var onOpenPrivateBookmark: ((URL) -> Void)? = nil
    var previewLayout: CustomizationLanding? = nil
    var onNavigate: (URL) -> Void

    // Keep ownership without subscribing the entire quick-link page to typing.
    @State private var input = SearchInputState()
    @State private var selectedSearchRegion: PlatformRegion?
    @State private var selectedSearchGroupID: UUID?
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var wallpaperManager = WallpaperManager.shared
    @ObservedObject private var platformStore = PlatformDataStore.shared
    @ObservedObject private var customization = CustomizationLibrary.shared
    private var customLanding: CustomizationLanding? { previewLayout ?? customization.layouts[.newTab] }
    private var usesStandardLayout: Bool { customLanding == nil || customLanding?.standardNewTab == true }
    @FetchRequest(fetchRequest: BookmarkService.quickLinkRequest()) private var bookmarks: FetchedResults<BookmarkRecord>

    private var primaryTextColor: Color {
        if !usesStandardLayout, let customLanding { return customLanding.palette.foreground }
        return wallpaperManager.isCurrentWallpaperLight ? Color(hex: "2E2A47") : .white
    }

    private var secondaryTextColor: Color {
        primaryTextColor.opacity(0.62)
    }

    private var cardFillColor: Color {
        wallpaperManager.isCurrentWallpaperLight
            ? Color.white.opacity(0.68)
            : Color.white.opacity(0.1)
    }

    /// Detect the best region based on the current language.
    private var detectedRegion: PlatformRegion {
        let lang = LanguageManager.shared.currentLanguage
        switch lang {
        case "zh-Hans", "zh-Hant": return .china
        case "ja":                 return .japan
        case "ru":                 return .russia
        case "ko":                 return .korea
        default:                   return .international
        }
    }

    private var searchPlatforms: [SearchPlatform] {
        if let selectedSearchGroupID,
           let group = platformStore.customGroups.first(where: { $0.id == selectedSearchGroupID }) {
            return platformStore.visiblePlatforms(forGroup: group).filter { $0.interactionType == .urlSearch }
        }
        return platformStore.visiblePlatforms(for: selectedSearchRegion ?? detectedRegion)
            .filter { $0.interactionType == .urlSearch }
    }

    private var quickLinkBookmarks: [BookmarkRecord] {
        BookmarkService.quickLinks(from: bookmarks, favoritesFirst: true)
    }

    var body: some View {
        Group {
            if let html = customLanding?.html {
                CustomizationHTMLView(html: html, module: .newTab, fillsViewport: true, drawsWallpaper: false,
                    artwork: customization.artwork[.newTab],
                    htmlData: htmlData(for: html),
                    persistsStorage: previewLayout == nil && !UserDefaults.standard.bool(forKey: "is_incognito"),
                    onAction: performCustomAction, onNavigate: onNavigate, onSearch: { query in
                        input.text = query
                        navigateToInput()
                    }, onSearchScope: selectSearchScope, onSearchPlatform: { query, platform in
                        if query.isEmpty {
                            if previewLayout == nil { platformPrompt = .init(platform: platform, query: "") }
                            return
                        }
                        input.text = query
                        navigateToInput(platform: platform)
                    }, onVoiceSearch: onVoiceSearch,
                    onNewTabAction: previewLayout == nil ? handleHTMLNewTabAction : nil)
                    .environment(\.colorScheme, html.usesWallpaper
                        ? (wallpaperManager.isCurrentWallpaperLight ? .light : .dark) : colorScheme)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                nativeLanding
            }
        }
        .background {
            if customLanding?.html == nil, !usesStandardLayout {
                customLanding?.palette.background.ignoresSafeArea()
            }
        }
        .sheet(item: $platformPrompt) { request in
            PlatformSearchPrompt(request: request) { query, platform in
                input.text = query
                navigateToInput(platform: platform)
            }
        }
        .sheet(item: $customDestination) { action in
            HomeToolbarDestinationView(action: action)
        }
        .presentsSettings(isPresented: $showSettings)
        .onAppear {
            wallpaperManager.ensureLoaded()
            selectedSearchRegion = UserDefaults.standard.string(forKey: "last_selected_region").flatMap(PlatformRegion.init(rawValue:))
            selectedSearchGroupID = UserDefaults.standard.string(forKey: "last_selected_group_id").flatMap(UUID.init(uuidString:))
        }
        .sheet(item: $sharingBookmark) { item in
            if let url = item.url { QuickLinkShareSheet(url: url) }
        }
        .sheet(isPresented: $managingQuickLinks) { QuickLinksManager() }
        .sheet(item: $editingBookmark) { item in
            BookmarkEditor(bookmark: item)
        }
        .confirmationDialog(LanguageManager.shared.localizedString("delete"), isPresented: Binding(get: { deletingBookmark != nil }, set: { if !$0 { deletingBookmark = nil } }), titleVisibility: .visible) {
            Button(LanguageManager.shared.localizedString("delete"), role: .destructive) {
                if let item = deletingBookmark { BookmarkService.delete(item, context: modelContext) }
                deletingBookmark = nil
            }
        }
        .alert(ToolText.text("favorites_manage"), isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button(ToolText.text("done"), role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
    }

    private var nativeLanding: some View {
        GeometryReader { geometry in
            ScrollView {
                SearchLandingLayout(viewportHeight: max(0, geometry.size.height - 32), headingGap: 24, detailsGap: 20, searchOffsetRatio: -0.65) {
                    if !usesStandardLayout, let customLanding {
                        CustomizationLandingHeading(layout: customLanding).padding(.horizontal, 24)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "globe.desk")
                                .font(.system(size: 36, weight: .light))
                                .foregroundStyle(LinearGradient(colors: [Color(hex: "6366F1"), Color(hex: "A855F7")], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .accessibilityHidden(true)
                            Text(customLanding?.title ?? LanguageManager.shared.localizedString("tab_new_tab"))
                                .font(.system(size: 20, weight: .semibold, design: .rounded))
                                .foregroundStyle(primaryTextColor)
                                .accessibilityAddTraits(.isHeader)
                            if let subtitle = customLanding?.subtitle, !subtitle.isEmpty {
                                Text(subtitle).font(.subheadline).foregroundStyle(secondaryTextColor)
                            }
                        }
                    }
                    searchBar.accessibilityElement(children: .contain)
                        .accessibilityIdentifier("new-tab.search.field")
                        .disabled(previewLayout != nil)
                        .padding(.horizontal, 28)
                    VStack(spacing: 24) {
                        if usesStandardLayout {
                            quickLinksSection
                            if let tm = tabManager, !tm.recentlyClosed.isEmpty { recentlyClosedSection(tm) }
                        }
                        if let customLanding {
                            CustomizationLandingShortcuts(layout: customLanding, onAction: performCustomAction,
                                                         onNavigate: onNavigate)
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 32)
                }
                .frame(maxWidth: 656).frame(maxWidth: .infinity).padding(.vertical, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("new-tab.search.area")
        }
    }

    private func toggleQuickLink(_ entry: BookmarkListEntry) {
        do { try QuickLinkActions.set(entry, enabled: !entry.isFavorite, in: modelContext) }
        catch { notice = error.localizedDescription }
    }

    private func htmlData(for html: CustomizationHTML) -> CustomizationHTMLData {
        let privateMode = UserDefaults.standard.bool(forKey: "is_incognito")
        var data = html.usesStandardNewTab ? standardHTMLData
            : previewLayout == nil && !privateMode ? CustomizationHTMLData.current(context: modelContext) : .init()
        if previewLayout == nil, !privateMode {
            data.quickLinks = CustomizationHTMLData.links(from: bookmarks)
            data.wrapQuickLinks = wrapQuickLinks
        }
        if html.usesInlineSearchControls, previewLayout == nil {
            let scope = selectedSearchGroupID.map(SearchGroupScope.custom) ?? .region(selectedSearchRegion ?? detectedRegion)
            data.searchControls = CustomizationHTMLSearch.controls(for: scope, isPrivate: privateMode)
        }
        return data
    }

    private var standardHTMLData: CustomizationHTMLData {
        guard previewLayout == nil else { return .init() }
        let privateMode = UserDefaults.standard.bool(forKey: "is_incognito")
        let region = selectedSearchRegion ?? detectedRegion
        let options: [CustomizationHTMLData.SearchScope] = PlatformRegion.sortedCases(preferring: region).map { item in
            .init(id: item.rawValue, title: "\(platformStore.regionDisplayName(for: item)) (\(platformStore.visiblePlatforms(for: item).count))",
                  isSelected: selectedSearchGroupID == nil && region == item)
        }
        let groups: [CustomizationHTMLData.SearchScope] = platformStore.customGroups.map { group in
            .init(id: group.id.uuidString, title: "\(group.name) (\(platformStore.visiblePlatforms(forGroup: group).count))",
                  isSelected: selectedSearchGroupID == group.id)
        }
        return .init(
            bookmarks: privateMode ? [] : quickLinkBookmarks.compactMap {
                guard let url = $0.url else { return nil }
                return .init(title: $0.title, url: url.absoluteString,
                             id: $0.id, isFavorite: $0.isFavorite)
            },
            recentSearches: privateMode ? [] : Array(SearchHistoryService.recentSearchKeywords(context: modelContext).prefix(10)),
            recentlyClosed: privateMode ? [] : (tabManager?.recentlyClosed.prefix(5).map {
                .init(id: $0.id, title: $0.title, host: $0.url?.host)
            } ?? []),
            searchScopes: options + groups
        )
    }

    private func performCustomAction(_ action: HomeToolbarAction) {
        if action == .quickLinks, previewLayout == nil { managingQuickLinks = true }
        else if let onCustomAction { onCustomAction(action) }
        else if previewLayout == nil {
            if action == .settings { showSettings = true }
            else { customDestination = action }
        }
    }

    private func handleHTMLNewTabAction(_ action: String, _ value: String) {
        if action == "scope" {
            if let region = PlatformRegion(rawValue: value) { selectRegion(region) }
            else if let group = platformStore.customGroups.first(where: { $0.id.uuidString == value }) { selectGroup(group) }
            return
        }
        guard !UserDefaults.standard.bool(forKey: "is_incognito") else { return }
        if action == "reorder" {
            let ids = value.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
            guard ids.count == quickLinkBookmarks.count, Set(ids) == Set(quickLinkBookmarks.map(\.id)) else { return }
            reorderBookmarks(ids)
            return
        }
        guard let id = UUID(uuidString: value) else { return }
        if action == "restore" {
            if let tab = tabManager?.recentlyClosed.prefix(5).first(where: { $0.id == id }) { tabManager?.restoreClosedTab(tab) }
            return
        }
        guard let bookmark = quickLinkBookmarks.first(where: { $0.id == id }) else { return }
        switch action {
        case "newTab": if let url = bookmark.url { tabManager?.createTab(url: url) }
        case "privateTab": if let url = bookmark.url { onOpenPrivateBookmark?(url) }
        case "rename": editingBookmark = bookmark
        case "favorite": if let entry = BookmarkListEntry(bookmark) { toggleQuickLink(entry) }
        case "share": sharingBookmark = bookmark
        case "delete": deletingBookmark = bookmark
        default: break
        }
    }

    private func reorderBookmarks(_ ids: [UUID]) {
        do {
            if quickLinkBookmarks.first?.isFavorite == true {
                try BookmarkService.reorderQuickLinks(ids, context: modelContext)
            } else {
                try BookmarkService.reorder(ids, context: modelContext)
            }
        } catch { notice = error.localizedDescription }
    }

    private func selectRegion(_ region: PlatformRegion) {
        selectedSearchRegion = region
        selectedSearchGroupID = nil
        UserDefaults.standard.set(region.rawValue, forKey: "last_selected_region")
        UserDefaults.standard.set("", forKey: "last_selected_group_id")
    }

    private func selectGroup(_ group: CustomGroup) {
        selectedSearchGroupID = group.id
        UserDefaults.standard.set(group.id.uuidString, forKey: "last_selected_group_id")
        UserDefaults.standard.set("", forKey: "last_selected_region")
    }

    private func selectSearchScope(_ scope: SearchGroupScope) {
        switch scope {
        case .region(let region): selectRegion(region)
        case .custom(let id):
            if let group = platformStore.customGroups.first(where: { $0.id == id }) { selectGroup(group) }
        }
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        SearchBarView(
            input: input,
            respondsToHomeFocus: false,
            onSubmit: { navigateToInput() },
            selectedRegion: selectedSearchRegion ?? detectedRegion,
            selectedGroupID: selectedSearchGroupID,
            onRegionSelect: selectRegion, onGroupSelect: selectGroup
        )
    }

    // MARK: - Saved Quick Links

    private var quickLinksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if quickLinkBookmarks.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "heart").font(.system(size: 22)).foregroundStyle(secondaryTextColor)
                    Text(FeatureText.text("Mark bookmarks with a heart to show them here."))
                        .font(.subheadline).foregroundStyle(secondaryTextColor).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                .background(cardFillColor, in: RoundedRectangle(cornerRadius: 18))
            }
            BookmarkQuickLinkGrid(items: quickLinkBookmarks.compactMap(BookmarkListEntry.init), foreground: primaryTextColor, appearance: linkAppearance,
                onOpen: { if let url = URL(string: $0.urlString) { HapticsManager.light(); onNavigate(url) } },
                onReorder: reorderBookmarks, onMenu: { entry, frame in
                    pressedLinkFrame = frame
                    pressedLink = entry
                })
                .overlay(alignment: .topLeading) {
                    Color.clear
                        .frame(width: pressedLinkFrame.width, height: pressedLinkFrame.height)
                        .appMenuPopover(isPresented: Binding(
                            get: { pressedLink != nil }, set: { if !$0 { pressedLink = nil } }
                        )) {
                            if let pressedLink { quickLinkMenu(pressedLink) }
                        }
                        .offset(x: pressedLinkFrame.minX, y: pressedLinkFrame.minY)
                        .allowsHitTesting(false)
                }
                .allowsHitTesting(previewLayout == nil)
                .frame(height: linkAppearance.newTabGridHeight(count: quickLinkBookmarks.count))

        }
    }

    @ViewBuilder private func quickLinkMenu(_ entry: BookmarkListEntry) -> some View {
        Button {
            if let url = URL(string: entry.urlString) { tabManager?.createTab(url: url) }
        } label: { Label(AppLocalization.string("tab_open_new"), systemImage: "plus.square") }
        if let onOpenPrivateBookmark {
            Button {
                if let url = URL(string: entry.urlString) { onOpenPrivateBookmark(url) }
            } label: { Label(AppLocalization.string("quick_action_private_tab"), systemImage: "eye.slash") }
        }
        Divider()
        Button { managingQuickLinks = true } label: {
            Label(FeatureText.text("Manage Quick Links"), systemImage: "square.grid.2x2")
        }
        Button { toggleQuickLink(entry) } label: {
            Label(FeatureText.text(entry.isFavorite ? "Remove from Quick Links" : "Add to Quick Links"),
                  systemImage: entry.isFavorite ? "heart.slash" : "heart")
        }
        Button { editingBookmark = entry.record(in: modelContext) } label: {
            Label(AppLocalization.string("edit"), systemImage: "pencil")
        }
        Button { sharingBookmark = entry.record(in: modelContext) } label: {
            Label(ToolText.text("share"), systemImage: "square.and.arrow.up")
        }
        Button(role: .destructive) { deletingBookmark = entry.record(in: modelContext) } label: {
            Label(AppLocalization.string("delete"), systemImage: "trash")
        }
    }

    // MARK: - Recently Closed

    private func recentlyClosedSection(_ tm: TabManager) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    LanguageManager.shared.localizedString("tab_recently_closed"),
                    systemImage: "clock.arrow.circlepath"
                )
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(secondaryTextColor)
                .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 4)

            ForEach(tm.recentlyClosed.prefix(5)) { closed in
                Button {
                    HapticsManager.selection()
                    tm.restoreClosedTab(closed)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "globe")
                            .font(.system(size: 14))
                            .foregroundStyle(secondaryTextColor)
                            .frame(width: 28, height: 28)
                            .background(
                                Color(UIColor.tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(closed.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(primaryTextColor)
                                .lineLimit(1)
                            if let host = closed.url?.host {
                                Text(host)
                                    .font(.system(size: 11))
                                    .foregroundStyle(secondaryTextColor.opacity(0.8))
                                    .lineLimit(1)
                            }
                        }

                        Spacer()

                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color(hex: "6366F1"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(cardFillColor)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(closed.title)
                .accessibilityValue(closed.url?.host ?? "")
                .accessibilityHint(
                    LanguageManager.shared.localizedString("accessibility_restore_tab_hint")
                )
            }
        }
    }

    // MARK: - Navigation

    private func navigateToInput(platform: SearchPlatform? = nil) {
        guard !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let region = selectedSearchRegion ?? detectedRegion
        if let onSearch {
            onSearch(input.text, region, selectedSearchGroupID, platform)
            return
        }
        let scope = selectedSearchGroupID.map(SearchGroupScope.custom) ?? .region(region)
        guard let url = BrowserNavigationResolver.resolve(
            input.text,
            preferredSearchPlatform: platform ?? searchPlatforms.first ?? GroupDefaultSearchService.shared.platform(for: scope, region: region)
        ) else { return }
        onNavigate(url)
    }
}

/// UIKit owns the whole drag session, including context-menu previews and
/// cancellation. Saving on a completed drop keeps canceled drags out of Core Data.
private struct QuickLinkShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
