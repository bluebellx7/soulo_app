import SwiftUI
import CoreData

struct BookmarksView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var searchVM: SearchViewModel

    var body: some View {
        NavigationStack {
            BookmarksContentView(searchVM: searchVM)
                .navigationTitle(LanguageManager.shared.localizedString("bookmarks"))
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(LanguageManager.shared.localizedString("done")) { dismiss() }
                    }
                }
        }
    }
}

struct BookmarksContentView: View {
    private struct FolderRemoval {
        let objectID: NSManagedObjectID
        let hasContents: Bool
    }

    private struct FolderRow: Identifiable {
        let id: UUID
        let objectID: NSManagedObjectID
        let title: String

        func record(in context: NSManagedObjectContext) -> BookmarkFolderRecord? {
            guard let folder = try? context.existingObject(with: objectID) as? BookmarkFolderRecord,
                  !folder.isDeleted, folder.managedObjectContext === context, folder.id == id else { return nil }
            return folder
        }
    }

    private struct FolderCount {
        var links = 0
        var folders = 0
        var total: Int { links + folders }
    }

    @Environment(\.libraryPageIsActive) private var libraryPageIsActive
    @Environment(\.managedObjectContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @FetchRequest(fetchRequest: BookmarkService.displayRequest()) private var bookmarks: FetchedResults<BookmarkRecord>
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "dateAdded", ascending: true)]) private var folders: FetchedResults<BookmarkFolderRecord>
    @ObservedObject var searchVM: SearchViewModel
    var openTarget: BookmarkOpenTarget = .currentTab
    var onClose: (() -> Void)? = nil
    var embeddedInLibrary = false
    @State private var path: [UUID] = []
    @State private var importing = false
    @State private var exporting = false
    @State private var busy = false
    @State private var document: BookmarkHTMLDocument?
    @State private var notice: String?
    @State private var successNotice: String?
    @State private var editingFolder: BookmarkFolderRecord?
    @State private var folderName = ""
    @State private var folderPrompt = false
    @State private var removingFolder: FolderRemoval?
    @State private var moving: BookmarkMoveTarget?
    @State private var search = ""
    @State private var showOnlyFavorites = false
    @State private var editingBookmark: BookmarkRecord?
    @State private var selecting = false
    @State private var selectedIDs = Set<UUID>()
    @State private var confirmDeletion = false
    @State private var entryLimit = LibraryListPagination.initialLimit
    @EnvironmentObject private var tabManager: TabManager

    private var parentID: UUID? { path.last }
    private var visibleFolders: [FolderRow] {
        guard !showOnlyFavorites else { return [] }
        return folders.compactMap { folder in
            guard !folder.isDeleted, folder.managedObjectContext != nil,
                  search.isEmpty ? folder.parentID == parentID : folder.title.localizedCaseInsensitiveContains(search) else { return nil }
            return FolderRow(id: folder.id, objectID: folder.objectID, title: folder.title)
        }
    }
    private func matchesCurrentFilter(_ item: BookmarkRecord) -> Bool {
        guard !item.isDeleted, item.managedObjectContext != nil,
              !showOnlyFavorites || item.isFavorite else { return false }
        if search.isEmpty { return showOnlyFavorites || item.folderID == parentID }
        return item.title.localizedCaseInsensitiveContains(search) || item.urlString.localizedCaseInsensitiveContains(search)
    }

    var body: some View {
        managedList
        .mediaPlayerNavigation(enabled: !embeddedInLibrary)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.html], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first { importBookmarks(url) }
            case .failure(let error): notice = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .html,
                      defaultFilename: "Soulo-Bookmarks") { result in
            switch result {
            case .success: successNotice = ToolText.text("favorites_exported")
            case .failure(let error): notice = error.localizedDescription
            }
        }
        .alert(ToolText.text(editingFolder == nil ? "favorites_new_folder" : "favorites_rename"), isPresented: $folderPrompt) {
            TextField(ToolText.text("favorites_folder_name"), text: $folderName)
            Button(ToolText.text("cancel"), role: .cancel) { }
            if #available(iOS 17.0, *) {
                Button(ToolText.text("done")) { saveFolder() }
                    .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                // iOS 16 can omit an initially disabled alert action and never
                // restore it as the text changes. saveFolder validates the name.
                Button(ToolText.text("done")) { saveFolder() }
            }
        }
        .alert(ToolText.text("favorites_remove_folder"), isPresented: Binding(
            get: { removingFolder != nil }, set: { if !$0 { removingFolder = nil } }), presenting: removingFolder) { removal in
            if removal.hasContents {
                Button(ToolText.text("favorites_keep_contents")) {
                    removeFolder(removal, contents: .moveToParent)
                }
                Button(ToolText.text("favorites_delete_contents"), role: .destructive) {
                    removeFolder(removal, contents: .delete)
                }
            } else {
                Button(LanguageManager.shared.localizedString("delete"), role: .destructive) {
                    removeFolder(removal, contents: .moveToParent)
                }
            }
            Button(ToolText.text("cancel"), role: .cancel) { removingFolder = nil }
        } message: { removal in
            if removal.hasContents { Text(ToolText.text("favorites_remove_note")) }
        }
        .sheet(item: $editingBookmark) { item in
            BookmarkEditor(bookmark: item)
        }
        .statusNotice($successNotice)
        .alert(ToolText.text("favorites_manage"), isPresented: Binding(
            get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button(ToolText.text("done"), role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
        .sheet(item: $moving) { target in
            BookmarkFolderPicker(folders: Array(folders), target: target) { destination in
                do {
                    try modelContext.save()
                    switch target {
                    case .bookmark(let item): item.folderID = destination
                    case .folder(let folder): folder.parentID = destination
                    }
                    try modelContext.save()
                } catch { modelContext.rollback(); notice = error.localizedDescription }
                moving = nil
            }
        }
        .onCompatibleChange(of: folders.map(\.id)) { _, ids in
            while let last = path.last, !ids.contains(last) { path.removeLast() }
        }
        .onCompatibleChange(of: path) { _, _ in entryLimit = LibraryListPagination.initialLimit }
        .onCompatibleChange(of: search) { _, _ in entryLimit = LibraryListPagination.initialLimit }
        .onCompatibleChange(of: showOnlyFavorites) { _, _ in entryLimit = LibraryListPagination.initialLimit }
    }

    private var bookmarksList: some View {
        let limit = entryLimit
        let shownFolders = visibleFolders
        let page = BookmarkService.displayPage(in: bookmarks, limit: limit, matching: matchesCurrentFilter)
        let shownBookmarks = page.entries
        let prefetchIDs = LibraryListPagination.prefetchIDs(shownBookmarks, hasMore: page.hasMore, id: \.id)
        let counts = folderItemCounts(for: shownFolders)
        return List {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(LanguageManager.shared.localizedString("search"), text: $search)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("favorites.search")
                    if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless) }
                    Button {
                        showOnlyFavorites.toggle()
                        HapticsManager.selection()
                    } label: {
                        Image(systemName: showOnlyFavorites ? "heart.fill" : "heart")
                            .foregroundStyle(showOnlyFavorites ? Color.themePrimary : Color.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(LanguageManager.shared.localizedString("ntp_quick_links"))
                    .accessibilityIdentifier("favorites.heart-filter")
                    .accessibilityAddTraits(showOnlyFavorites ? .isSelected : [])
                }
                .frame(minHeight: AppControlMetrics.minimumHitSize)
                .preservesKeyboardFocusOnTap()
                .listRowInsets(LibraryPageLayout.searchRowInsets)
            }
            if !showOnlyFavorites, let id = parentID, let folder = folders.first(where: { $0.id == id }) {
                Section {
                    Button(action: goToParent) {
                        Label(folder.title, systemImage: "chevron.left")
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                    .accessibilityLabel(ToolText.text("favorites_parent") + " · " + folder.title)
                    .accessibilityIdentifier("favorites.parent")
                }
            }
            if shownFolders.isEmpty && shownBookmarks.isEmpty {
                Section {
                    if showOnlyFavorites {
                        VStack(spacing: 14) {
                            Image(systemName: "heart")
                                .font(.system(size: 30, weight: .light))
                                .foregroundStyle(Color.themePrimary)
                                .frame(width: 80, height: 80)
                                .background(Color.themePrimary.opacity(0.08), in: Circle())
                            Text(LanguageManager.shared.localizedString("ntp_quick_links")).font(.headline)
                            Text(FeatureText.text("Mark bookmarks with a heart to show them here."))
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 32)
                        .accessibilityIdentifier("favorites.heart-empty")
                    } else {
                        IllustratedToolEmptyState(scene: .bookmarks,
                            title: LanguageManager.shared.localizedString("no_bookmarks"),
                            message: ToolText.text("favorites_empty"))
                    }
                }
            } else {
                Section {
                    ForEach(shownFolders) { folder in folderRow(folder, count: counts[folder.id, default: FolderCount()]) }
                    ForEach(shownBookmarks) { item in
                        bookmarkRow(item)
                            .onAppear {
                                if prefetchIDs.contains(item.id), entryLimit == limit {
                                    entryLimit += LibraryListPagination.increment
                                }
                            }
                    }
                        .onMove { indices, destination in
                            var orderedIDs = shownBookmarks.map(\.id)
                            orderedIDs.move(fromOffsets: indices, toOffset: destination)
                            do { try BookmarkService.reorder(orderedIDs, context: modelContext) }
                            catch { modelContext.rollback(); notice = error.localizedDescription }
                        }
                        .moveDisabled(selecting)
                }
            }
            Section {
                Text(ToolText.text("favorites_format")).font(.footnote).foregroundStyle(.secondary)
            }.listRowBackground(Color.clear)
        }
        .libraryListLayout(embedded: embeddedInLibrary)
        .background {
            if libraryPageIsActive, parentID != nil, !showOnlyFavorites, !selecting, !busy {
                LibraryFolderBackSwipe(onBack: goToParent)
            }
        }
    }

    private func goToParent() {
        guard !path.isEmpty else { return }
        path.removeLast()
        search = ""
    }

    private func folderItemCounts(for shownFolders: [FolderRow]) -> [UUID: FolderCount] {
        guard !shownFolders.isEmpty else { return [:] }
        var counts: [UUID: FolderCount] = [:]
        for item in bookmarks {
            if let id = item.folderID { counts[id, default: FolderCount()].links += 1 }
        }
        for folder in folders {
            if let id = folder.parentID { counts[id, default: FolderCount()].folders += 1 }
        }
        return counts
    }

    private var managedList: some View {
        bookmarksList
        .disabled(busy)
        // Observe the picker state here as well as in the sheet binding.
        // Changing only folderID can leave the fetched order unchanged, so
        // recompute the visible rows and counts when the picker closes.
        .allowsHitTesting(moving == nil)
        .overlay {
            if busy {
                ProgressView(ToolText.text("favorites_processing"))
                    .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .toolbar {
            if libraryPageIsActive {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { editingFolder = nil; folderName = ""; folderPrompt = true } label: {
                            Label(ToolText.text("favorites_new_folder"), systemImage: "folder.badge.plus")
                        }
                        Button { selecting.toggle(); if !selecting { selectedIDs.removeAll() } } label: {
                            Label(ToolText.text(selecting ? "done" : "select"), systemImage: "checkmark.circle")
                        }
                        Divider()
                        Button { importing = true } label: {
                            Label(ToolText.text("favorites_import"), systemImage: "square.and.arrow.down")
                        }
                        Button { exportBookmarks() } label: {
                            Label(ToolText.text("favorites_export"), systemImage: "square.and.arrow.up")
                        }.disabled(bookmarks.isEmpty && folders.isEmpty)
                    } label: { Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44) }
                    .tint(.primary).disabled(busy)
                    .accessibilityLabel(ToolText.text("favorites_manage"))
                    .accessibilityIdentifier("favorites.manage")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack {
                    Button(FeatureText.text("Select visible")) {
                        selectedIDs.formUnion(bookmarks.lazy.filter(matchesCurrentFilter).map(\.id))
                    }
                    Spacer()
                    Text("\(selectedIDs.count)").monospacedDigit()
                    Button(role: .destructive) { confirmDeletion = true } label: { Image(systemName: "trash").frame(width: 44, height: 44) }
                        .disabled(selectedIDs.isEmpty)
                    Button(ToolText.text("done")) { selecting = false; selectedIDs.removeAll() }
                }.padding(.horizontal).background(.regularMaterial)
            }
        }
        .confirmationDialog(LanguageManager.shared.localizedString("delete"), isPresented: $confirmDeletion, titleVisibility: .visible) {
            Button(LanguageManager.shared.localizedString("delete"), role: .destructive) {
                do {
                    try modelContext.save()
                    let selected = bookmarks.filter { !$0.isDeleted && $0.managedObjectContext != nil && selectedIDs.contains($0.id) }
                    for item in selected { modelContext.delete(item) }
                    try modelContext.save(); selectedIDs.removeAll()
                } catch { modelContext.rollback(); notice = error.localizedDescription }
            }
        } message: { Text(String(format: FeatureText.text("Delete %lld selected bookmarks?"), Int64(selectedIDs.count))) }
        .onCompatibleChange(of: selecting ? bookmarks.map(\.id) : []) { _, ids in selectedIDs.formIntersection(Set(ids)) }

    }

    private func folderRow(_ folder: FolderRow, count: FolderCount) -> some View {
        let removal = FolderRemoval(objectID: folder.objectID, hasContents: count.total > 0)
        func rename() {
            guard let record = folder.record(in: modelContext) else { return }
            editingFolder = record
            folderName = record.title
            folderPrompt = true
        }
        return Button { path.append(folder.id); search = "" } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill").font(.title2).foregroundStyle(Color.themePrimary).frame(width: 28)
                Text(folder.title).font(.system(size: 15, weight: .medium)).foregroundStyle(.primary).lineLimit(1)
                Spacer()
                Text("\(count.total)")
                    .font(.caption).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }.padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { openFolder(folder.id) } label: {
                Label(ToolText.text("favorites_open_all"), systemImage: "square.on.square")
            }
            .disabled(count.links == 0)
            .accessibilityIdentifier("favorites.open-all")
            Button(action: rename) {
                Label(ToolText.text("favorites_rename"), systemImage: "pencil")
            }
            Button { if let record = folder.record(in: modelContext) { moving = .folder(record) } } label: { Label(ToolText.text("favorites_move"), systemImage: "folder") }
            Button(role: .destructive) { removingFolder = removal } label: {
                Label(LanguageManager.shared.localizedString("delete"), systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { removingFolder = removal } label: {
                Label(LanguageManager.shared.localizedString("delete"), systemImage: "trash")
            }.tint(.red)
            Button(action: rename) {
                Label(ToolText.text("favorites_rename"), systemImage: "pencil")
            }.tint(.gray)
        }
        .background(LibrarySwipeActionsRegion())
    }

    private func removeFolder(_ removal: FolderRemoval, contents: BookmarkLibraryService.FolderContents) {
        removingFolder = nil
        guard let folder = folders.first(where: { $0.objectID == removal.objectID }) else { return }
        do { try BookmarkLibraryService.removeFolder(folder, contents: contents, context: modelContext) }
        catch { notice = error.localizedDescription }
    }

    private func bookmarkRow(_ item: BookmarkListEntry) -> some View {
        func remove() {
            guard let record = item.record(in: modelContext) else { return }
            BookmarkService.delete(record, context: modelContext)
        }
        func move() {
            if let record = item.record(in: modelContext) { moving = .bookmark(record) }
        }
        return Button {
            if selecting {
                if !selectedIDs.insert(item.id).inserted { selectedIDs.remove(item.id) }
                return
            }
            openBookmark(item.urlString, target: openTarget)
        } label: {
            HStack(spacing: 12) {
                if selecting { Image(systemName: selectedIDs.contains(item.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.themePrimary) }
                BookmarkFaviconView(urlString: item.urlString, size: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.system(size: 15, weight: .medium)).foregroundStyle(.primary).lineLimit(1)
                    HStack(spacing: 4) {
                        if item.isFavorite {
                            Image(systemName: "heart.fill").font(.system(size: 9))
                                .foregroundStyle(Color.themePrimary)
                                .accessibilityLabel(LanguageManager.shared.localizedString("ntp_quick_links"))
                        }
                        Text(URL(string: item.urlString)?.host ?? item.urlString)
                            .font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Spacer()
                if let platform = item.platformName {
                    Text(platform).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.1), in: Capsule())
                }
                Text(item.dateAdded, style: .date).font(.system(size: 11)).foregroundStyle(.quaternary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("favorites.bookmark.\(item.id)")
        .contextMenu {
            BookmarkOpeningMenu(
                onOpenNew: { openBookmark(item.urlString, target: .newTab) },
                onOpenPrivate: { openBookmark(item.urlString, target: .privateTab) }
            )
            Divider()
            Button { if let record = item.record(in: modelContext) { toggleFavorite(record) } } label: {
                Label(FeatureText.text(item.isFavorite ? "Remove from Quick Links" : "Add to Quick Links"), systemImage: item.isFavorite ? "heart.slash" : "heart")
            }
            Button(action: move) { Label(ToolText.text("favorites_move"), systemImage: "folder") }
            Button { editingBookmark = item.record(in: modelContext) } label: {
                Label(AppLocalization.string("edit"), systemImage: "pencil")
            }
            ShareLink(item: item.urlString) { Label(ToolText.text("share"), systemImage: "square.and.arrow.up") }
            Button(role: .destructive, action: remove) {
                Label(LanguageManager.shared.localizedString("delete"), systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive, action: remove) {
                Label(LanguageManager.shared.localizedString("delete"), systemImage: "trash")
            }.tint(.red)
            Button(action: move) { Label(ToolText.text("favorites_move"), systemImage: "folder") }
                .tint(.gray)
        }
        .background(LibrarySwipeActionsRegion())
    }

    private func openFolder(_ id: UUID) {
        let links = bookmarks.compactMap { item -> (title: String, url: URL)? in
            guard item.folderID == id, let url = BrowserNavigationResolver.webURL(for: item.urlString) else { return nil }
            return (item.title, url)
        }
        guard !links.isEmpty else { return }
        if let onClose { onClose() } else { dismiss() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [searchVM, tabManager] in
            searchVM.openBookmarkFolder(links, tabManager: tabManager)
        }
    }

    private func openBookmark(_ url: String, target: BookmarkOpenTarget) {
        if let onClose { onClose() } else { dismiss() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [searchVM, tabManager] in
            searchVM.openBookmark(url, tabManager: tabManager, target: target)
        }
    }

    private func toggleFavorite(_ item: BookmarkRecord) {
        item.isFavorite.toggle()
        do { try modelContext.save(); HapticsManager.selection() }
        catch { modelContext.rollback(); notice = error.localizedDescription }
    }

    private func saveFolder() {
        let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let parent = editingFolder?.parentID ?? parentID
        guard !folders.contains(where: { $0.parentID == parent && $0.title == name && $0.id != editingFolder?.id }) else {
            notice = ToolText.text("favorites_name_exists"); return
        }
        do {
            try modelContext.save()
            if let folder = editingFolder { folder.title = name }
            else { modelContext.insert(BookmarkFolderRecord(title: name, parentID: parentID)) }
            try modelContext.save()
        } catch { modelContext.rollback(); notice = error.localizedDescription }
        editingFolder = nil
    }

    private func importBookmarks(_ url: URL) {
        busy = true
        let destination = parentID
        Task { @MainActor in
            defer { busy = false }
            do {
                let archive = try await Task.detached(priority: .userInitiated) { try BookmarkHTML.read(url) }.value
                let result = try BookmarkLibraryService.importArchive(archive, into: destination, context: modelContext)
                successNotice = String(format: ToolText.text("favorites_import_result"), result.added, result.folders, result.duplicates, result.skipped)
            } catch { notice = error.localizedDescription }
        }
    }

    private func exportBookmarks() {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let archive = try BookmarkLibraryService.archive(context: modelContext)
                let data = await Task.detached(priority: .userInitiated) { BookmarkHTML.encode(archive) }.value
                document = BookmarkHTMLDocument(data: data)
                exporting = true
            } catch { notice = error.localizedDescription }
        }
    }
}

private enum BookmarkMoveTarget: Identifiable {
    case bookmark(BookmarkRecord), folder(BookmarkFolderRecord)
    var id: UUID { switch self { case .bookmark(let item): item.id; case .folder(let folder): folder.id } }
    var parentID: UUID? { switch self { case .bookmark(let item): item.folderID; case .folder(let folder): folder.parentID } }
}

struct BookmarkEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var context
    private let bookmark: BookmarkRecord
    private let originalTitle: String
    private let originalAddress: String
    @State private var title: String
    @State private var address: String
    @State private var saveError: String?

    init(bookmark: BookmarkRecord) {
        self.bookmark = bookmark
        originalTitle = bookmark.title
        originalAddress = bookmark.urlString
        _title = State(initialValue: originalTitle)
        _address = State(initialValue: originalAddress)
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validAddress: String? { BookmarkService.editedURLString(address, original: originalAddress) }
    private var canSave: Bool { validAddress != nil && (!trimmedTitle.isEmpty || title == originalTitle) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(ToolText.text("home_toolbar_visibility_title"), text: $title)
                        .accessibilityIdentifier("favorites.editor.title")
                } header: {
                    Text(ToolText.text("home_toolbar_visibility_title"))
                }
                Section {
                    TextField(AppLocalization.string("intent_webpage_url"), text: $address, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .lineLimit(3...6)
                        .accessibilityIdentifier("favorites.editor.address")
                } header: {
                    Text(AppLocalization.string("intent_webpage_url"))
                } footer: {
                    if !address.isEmpty, validAddress == nil {
                        Text(AppLocalization.string("platform_invalid_web_url"))
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(AppLocalization.string("edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.string("save"), action: save)
                        .disabled(!canSave)
                        .accessibilityIdentifier("favorites.editor.save")
                }
            }
            .alert(AppLocalization.string("save_failed"), isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button(AppLocalization.string("done"), role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private func save() {
        guard canSave, let validAddress else { return }
        do {
            try BookmarkService.update(bookmark, title: title == originalTitle ? nil : trimmedTitle,
                                       urlString: validAddress == originalAddress ? nil : validAddress, context: context)
            dismiss()
        } catch { saveError = error.localizedDescription }
    }
}

private struct BookmarkFolderPicker: View {
    @Environment(\.dismiss) private var dismiss
    let folders: [BookmarkFolderRecord]
    let target: BookmarkMoveTarget
    let onSelect: (UUID?) -> Void

    private var choices: [(id: UUID, title: String, depth: Int)] {
        let grouped = Dictionary(grouping: folders, by: \.parentID)
        var result: [(UUID, String, Int)] = []
        var seen: Set<UUID> = []
        var pending = (grouped[nil] ?? []).reversed().map { ($0, 0) }
        while let (folder, depth) = pending.popLast() {
            guard seen.insert(folder.id).inserted else { continue }
            // Exclude the moved folder and its descendants to prevent cycles.
            if case .folder(let source) = target, source.id == folder.id { continue }
            result.append((folder.id, folder.title, depth))
            pending.append(contentsOf: (grouped[folder.id] ?? []).reversed().map { ($0, depth + 1) })
        }
        return result
    }

    var body: some View {
        NavigationStack {
            List {
                destination(nil, title: LanguageManager.shared.localizedString("bookmarks"), depth: 0)
                ForEach(choices, id: \.id) { choice in destination(choice.id, title: choice.title, depth: choice.depth + 1) }
            }
            .navigationTitle(ToolText.text("favorites_move"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ToolText.text("cancel")) { dismiss() } } }
        }
    }
    private func destination(_ id: UUID?, title: String, depth: Int) -> some View {
        Button { onSelect(id) } label: {
            HStack {
                Label(title, systemImage: id == nil ? "bookmark" : "folder").foregroundStyle(.primary).lineLimit(2)
                Spacer()
                if target.parentID == id { Image(systemName: "checkmark").foregroundStyle(Color.themePrimary) }
            }.padding(.leading, CGFloat(min(depth, 6)) * 12)
        }.disabled(target.parentID == id)
    }
}
