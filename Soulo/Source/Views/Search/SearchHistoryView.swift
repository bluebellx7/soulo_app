import SwiftUI
import CoreData

struct SearchHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var searchVM: SearchViewModel
    var onOpen: ((String) -> Void)? = nil

    var body: some View {
        NavigationStack {
            SearchHistoryContentView(searchVM: searchVM, onOpen: onOpen)
                .navigationTitle(LanguageManager.shared.localizedString("library_history_tab"))
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(LanguageManager.shared.localizedString("done")) { dismiss() }
                    }
                }
        }
    }
}

struct SearchHistoryContentView: View {
    private static var historyRequest: NSFetchRequest<SearchHistoryRecord> {
        let request = SearchHistoryRecord.request(sortBy: [NSSortDescriptor(key: "timestamp", ascending: false)])
        request.fetchBatchSize = 64
        return request
    }

    private typealias Filter = SearchHistoryService.Filter
    private typealias Entry = SearchHistoryService.DisplayEntry

    @Environment(\.libraryPageIsActive) private var libraryPageIsActive
    @Environment(\.managedObjectContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @FetchRequest(fetchRequest: Self.historyRequest) private var allHistory: FetchedResults<SearchHistoryRecord>

    @EnvironmentObject private var tabManager: TabManager
    @ObservedObject var searchVM: SearchViewModel
    var onOpen: ((String) -> Void)? = nil
    var onClose: (() -> Void)? = nil
    var embeddedInLibrary = false
    @ObservedObject private var platformStore = PlatformDataStore.shared
    @State private var filterText = ""
    @State private var sharedPage: SharedPage?
    @State private var quickLinkCandidate: BookmarkListEntry?
    @State private var notice: String?
    @State private var failure: String?

    private struct SharedPage: Identifiable {
        let url: URL
        var id: URL { url }
    }

    @State private var showClearAlert = false
    @State private var kind: Filter = .all
    @State private var entryLimit = LibraryListPagination.initialLimit

    private func grouped(_ history: [Entry], referenceDate: Date) -> [(title: String, items: [Entry])] {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: referenceDate)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart

        var today: [Entry] = []
        var yesterday: [Entry] = []
        var earlier: [Entry] = []

        for item in history {
            let date = item.timestamp
            if date >= todayStart { today.append(item) }
            else if date >= yesterdayStart { yesterday.append(item) }
            else { earlier.append(item) }
        }

        var result: [(String, [Entry])] = []
        if !today.isEmpty { result.append((LanguageManager.shared.localizedString("today"), today)) }
        if !yesterday.isEmpty { result.append((LanguageManager.shared.localizedString("yesterday"), yesterday)) }
        if !earlier.isEmpty { result.append((LanguageManager.shared.localizedString("earlier"), earlier)) }
        return result
    }

    var body: some View {
        let now = Date()
        let limit = entryLimit
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        let page = SearchHistoryService.displayPage(in: allHistory, limit: limit, referenceDate: now, filter: kind) {
            query.isEmpty || $0.keyword.localizedCaseInsensitiveContains(query)
                || $0.visitedURLString?.localizedCaseInsensitiveContains(query) == true
        }
        let prefetchIDs = LibraryListPagination.prefetchIDs(page.entries, hasMore: page.hasMore, id: \.id)
        return List {
            Section {
                LibrarySearchControls(search: $filterText, identifier: "history.search") { EmptyView() }
                .listRowInsets(LibraryPageLayout.searchRowInsets)
            }

            if !page.hasHistory {
                IllustratedToolEmptyState(
                    scene: .history,
                    title: LanguageManager.shared.localizedString("no_history"),
                    message: LanguageManager.shared.localizedString("no_history_desc")
                )
            } else if page.entries.isEmpty {
                CompatibleUnavailableView(
                    LanguageManager.shared.localizedString("no_results"),
                    systemImage: "magnifyingglass",
                    description: Text("")
                )
            } else {
                ForEach(grouped(page.entries, referenceDate: now), id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.items) { item in
                            historyRow(item)
                                .onAppear {
                                    if prefetchIDs.contains(item.id), entryLimit == limit {
                                        entryLimit += LibraryListPagination.increment
                                    }
                                }
                        }
                    }
                }
            }
        }
        .libraryListLayout(embedded: embeddedInLibrary)
        .mediaPlayerNavigation(enabled: !embeddedInLibrary)
        .toolbar {
            if libraryPageIsActive {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker(FeatureText.text("History type"), selection: $kind) {
                            Text(FeatureText.text("All history")).tag(Filter.all)
                            Text(FeatureText.text("Searches")).tag(Filter.searches)
                            Text(FeatureText.text("Visited pages")).tag(Filter.pages)
                        }
                    } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                    .accessibilityLabel(FeatureText.text("Filter history"))
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(role: .destructive) { showClearAlert = true } label: {
                        Image(systemName: "trash").font(.system(size: AppControlMetrics.iconSize, weight: .semibold))
                    }
                    .disabled(!page.hasHistory)
                    .accessibilityLabel(LanguageManager.shared.localizedString("clear_all"))
                }
            }
        }
        .sheet(item: $sharedPage) { LibraryShareSheet(items: [$0.url]) }
        .quickLinkToast($quickLinkCandidate)
        .statusNotice($notice, identifier: "history.notice")
        .alert(AppLocalization.string("website_history_title"), isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button(ToolText.text("done"), role: .cancel) { failure = nil }
        } message: { Text(failure ?? "") }
        .alert(LanguageManager.shared.localizedString("confirm_clear_history"), isPresented: $showClearAlert) {
            Button(LanguageManager.shared.localizedString("delete"), role: .destructive) {
                SearchHistoryService.clearAll(context: modelContext)
                searchVM.recentSearches = []
            }
            Button(LanguageManager.shared.localizedString("cancel"), role: .cancel) {}
        } message: {
            if CloudDeletionNotice.history { Text(CloudDeletionNotice.warning) }
        }
        .onCompatibleChange(of: filterText) { _, _ in entryLimit = LibraryListPagination.initialLimit }
        .onCompatibleChange(of: kind) { _, _ in entryLimit = LibraryListPagination.initialLimit }
        .task(id: libraryPageIsActive) {
            guard libraryPageIsActive else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            SearchHistoryService.purgeExpiredBrowsingHistory(context: modelContext)
        }
    }

    private func historyRow(_ item: Entry) -> some View {
        let identity = item.identity
        let keyword = item.keyword
        let address = item.visitedURLString
        let time = formatTime(item.timestamp)
        func open() {
            let value = address ?? keyword
            if let onOpen {
                onOpen(value)
                return
            }
            searchVM.searchText = value
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                searchVM.performSearch(context: modelContext)
            }
        }
        func remove() { deleteHistory(identity) }
        return Button(action: open) {
            HStack(spacing: 10) {
                if let url = address {
                    BookmarkFaviconView(urlString: url, size: 20)
                        .frame(width: 26, height: 26)
                } else if let platformID = item.platformID,
                          let platform = platformStore.platforms.first(where: { $0.id == platformID }) {
                    PlatformIconView(platform: platform, size: 20)
                        .frame(width: 26, height: 26)
                } else {
                    Image(systemName: "clock")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(keyword)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let host = address
                        .flatMap({ URL(string: $0)?.host }) {
                        Text(host)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Text(time)
                    .font(.system(size: 11))
                    .foregroundStyle(.quaternary)

                Image(systemName: address != nil ? "arrow.up.right" : "arrow.up.left")
                    .font(.system(size: 10))
                    .foregroundStyle(.quaternary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(keyword)
        .accessibilityValue(time)
        .accessibilityHint(
            LanguageManager.shared.localizedString(
                address != nil ? "current_page_link" : "accessibility_search_history_hint"
            )
        )
        .appContextMenu {
            if case .page(let value) = identity, let url = BrowserNavigationResolver.webURL(for: value),
               url.user == nil, url.password == nil {
                BookmarkOpeningMenu(
                    onOpenNew: { openPage(url, target: .newTab) },
                    onOpenPrivate: { openPage(url, target: .privateTab) }
                )
                Divider()
                Button { saveBookmark(url, title: keyword) } label: {
                    Label(ToolText.text("bookmark"), systemImage: "bookmark")
                }
                Button { copy(url.absoluteString, isLink: true) } label: {
                    Label(AppLocalization.string("copy_link"), systemImage: "doc.on.doc")
                }
                Button { sharedPage = SharedPage(url: url) } label: {
                    Label(AppLocalization.string("share"), systemImage: "square.and.arrow.up")
                }
            } else if case .search = identity {
                Button(action: open) { Label(ToolText.text("search"), systemImage: "magnifyingglass") }
                Button { copy(keyword, isLink: false) } label: {
                    Label(ToolText.text("copy"), systemImage: "doc.on.doc")
                }
            }
            Divider()
            Button(role: .destructive, action: remove) {
                Label(AppLocalization.string("delete"), systemImage: "trash")
            }
        }
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .swipeActions(edge: .trailing) {
            Button(role: .destructive, action: remove) {
                Label(AppLocalization.string("delete"), systemImage: "trash")
            }.tint(.red)
        }
        .background(LibrarySwipeActionsRegion())
    }

    private func openPage(_ url: URL, target: BookmarkOpenTarget) {
        if let onClose { onClose() } else { dismiss() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [searchVM, tabManager] in
            searchVM.openBookmark(url.absoluteString, tabManager: tabManager, target: target)
        }
    }

    private func copy(_ value: String, isLink: Bool) {
        UIPasteboard.general.string = value
        notice = isLink ? AppLocalization.string("link_copied") : ToolText.text("copied")
    }

    private func saveBookmark(_ url: URL, title: String) {
        // Only query bookmarks on a deliberate save, never for each scrolling row.
        if BookmarkService.isBookmarked(url: url.absoluteString, context: modelContext) {
            notice = FeatureText.text("Bookmarked")
            return
        }
        do {
            let saved = try BookmarkService.create(title: title, address: url.absoluteString, folderID: nil,
                                                   favorite: false, context: modelContext)
            if UserDefaults.standard.bool(forKey: HomePageElement.bookmarksKey), BookmarkService.isQuickLinkURL(saved.urlString) {
                quickLinkCandidate = BookmarkListEntry(saved)
            } else {
                notice = AppLocalization.string("bookmark_added")
            }
        } catch { failure = error.localizedDescription }
    }

    private func deleteHistory(_ identity: SearchHistoryService.EntryIdentity) {
        do {
            try SearchHistoryService.deleteDisplayedEntry(identity, in: allHistory, context: modelContext)
            if case .search = identity { searchVM.loadRecentSearches(context: modelContext) }
        } catch { failure = error.localizedDescription }
    }

    private func formatTime(_ date: Date) -> String {
        let calendar = Calendar.current
        let now = Date()

        if calendar.isDateInToday(date) {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: date)
        } else if calendar.isDateInYesterday(date) {
            return LanguageManager.shared.localizedString("yesterday")
        } else {
            let days = calendar.dateComponents([.day], from: date, to: now).day ?? 0
            if days < 7 {
                let formatter = DateFormatter()
                formatter.dateFormat = "EEEE"
                return formatter.string(from: date)
            } else {
                let formatter = DateFormatter()
                formatter.dateFormat = "M/d"
                return formatter.string(from: date)
            }
        }
    }
}
