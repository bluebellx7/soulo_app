import CoreData
import SwiftUI
import UIKit

@MainActor
enum QuickLinkActions {
    static func set(_ entry: BookmarkListEntry, enabled: Bool, in context: NSManagedObjectContext) throws {
        try BookmarkService.setQuickLink(entry, enabled: enabled, context: context)
        if enabled { showOnHome() }
        HapticsManager.selection()
    }

    static func showOnHome() {
        if !HomePageElement.bookmarks.sharedVisibility() {
            UserDefaults.standard.set(true, forKey: HomePageElement.bookmarksKey)
        }
    }
}

struct QuickLinksManager: View {
    @AppStorage(QuickLinkAppearance.iconSizeKey) private var linkSize = QuickLinkAppearance.standard
    @AppStorage(QuickLinkAppearance.showsNamesKey) private var linkNames = QuickLinkAppearance.defaultShowsNames
    private var linkAppearance: QuickLinkAppearance { QuickLinkAppearance(size: linkSize, showsNames: linkNames) }
    @AppStorage(HomePageElement.wrapQuickLinksKey) private var wrapQuickLinks = QuickLinkAppearance.defaultWrap
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss
    @FetchRequest(fetchRequest: BookmarkService.quickLinkRequest(pinnedOnly: true)) private var pinned: FetchedResults<BookmarkRecord>
    @State private var picking = false
    @State private var editing: BookmarkRecord?
    @State private var removing: BookmarkListEntry?
    @State private var failure: String?
    var onAdded: () -> Void = {}
    private func appearanceCard(_ links: [BookmarkListEntry]) -> some View {
        VStack(spacing: 0) {
            preview(links)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    optionLabel("square.grid.2x2.fill", ToolText.text("quick_links_size"), .indigo)
                    AppSlider(value: Binding(get: { Double(linkAppearance.iconSize) },
                        set: { linkSize = Int($0.rounded()) }), in: Double(QuickLinkAppearance.sizes.lowerBound)...Double(QuickLinkAppearance.sizes.upperBound), step: 2) {
                        Text(ToolText.text("quick_links_size"))
                    }
                    .frame(minWidth: 72)
                    .accessibilityIdentifier("quick-links.size")
                    Text("\(Int(linkAppearance.iconSize)) pt")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize()
                }
                .frame(minHeight: 52)
                Divider().padding(.leading, 40)
                Toggle(isOn: $linkNames) {
                    optionLabel("textformat", ToolText.text("quick_links_names"), .blue)
                }
                .frame(minHeight: 52)
                .accessibilityIdentifier("quick-links.names")
                Divider().padding(.leading, 40)
                Toggle(isOn: $wrapQuickLinks) {
                    optionLabel("arrow.turn.down.left", FeatureText.text("Wrap links on Home"), .teal)
                }
                .frame(minHeight: 52)
                .accessibilityIdentifier("quick-links.wrap")
                Divider().padding(.leading, 40)
                Button {
                    linkSize = QuickLinkAppearance.standard
                    linkNames = QuickLinkAppearance.defaultShowsNames
                    wrapQuickLinks = QuickLinkAppearance.defaultWrap
                } label: {
                    Label(AppLocalization.string("reset_to_defaults"), systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 48)
                }
                .accessibilityIdentifier("quick-links.reset")
                .disabled(linkSize == QuickLinkAppearance.standard && linkNames == QuickLinkAppearance.defaultShowsNames
                          && wrapQuickLinks == QuickLinkAppearance.defaultWrap)
            }
            .padding(.horizontal, 16).padding(.vertical, 3)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16).padding(.top, 8)
    }

    private func optionLabel(_ icon: String, _ text: String, _ tint: Color) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint).frame(width: 29, height: 29)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func preview(_ links: [BookmarkListEntry]) -> some View {
        BookmarkQuickLinkGrid(items: links, foreground: .primary, appearance: linkAppearance,
            onOpen: { editing = $0.record(in: context) },
            onReorder: { ids in
                do { try BookmarkService.reorderQuickLinks(ids, context: context) }
                catch { failure = error.localizedDescription }
            }, onAdd: { picking = true }, onHold: { removing = $0 })
            .background(LinearGradient(colors: [.cyan.opacity(0.15), .indigo.opacity(0.12), .orange.opacity(0.13)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    var body: some View {
        let links = BookmarkService.quickLinks(from: pinned, limit: .max).compactMap(BookmarkListEntry.init)
        NavigationStack {
            ScrollView {
                appearanceCard(links)
                HStack(spacing: 7) {
                    Image(systemName: "hand.draw")
                    Text(FeatureText.text("Drag to reorder. Touch and hold to remove a link. Bookmarks are kept."))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.top, 15).padding(.bottom, 4)

            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(FeatureText.text("Manage Quick Links"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.string("done")) { dismiss() }
                        .accessibilityIdentifier("quick-links.done")
                }
            }
            .sheet(isPresented: $picking) {
                QuickLinkPicker(selected: Set(links.compactMap { BookmarkService.quickLinkKey($0.urlString) }), onAdded: onAdded)
            }
            .sheet(item: $editing) { BookmarkEditor(bookmark: $0) }
            .alert(removing?.title ?? "", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { entry in
                Button(FeatureText.text("Remove from Quick Links"), role: .destructive) {
                    do { try QuickLinkActions.set(entry, enabled: false, in: context) }
                    catch { failure = error.localizedDescription }
                }
                Button(AppLocalization.string("cancel"), role: .cancel) {}
            } message: { entry in Text(entry.urlString) }
            .alert(AppLocalization.string("save_failed"), isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(AppLocalization.string("done"), role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }
}

private struct QuickLinkPicker: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var manual = false
    @State private var failure: String?
    let selected: Set<String>
    let onAdded: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(FeatureText.text("Add to Quick Links"), selection: $manual) {
                    Text(AppLocalization.string("my_favorites")).tag(false)
                    Text(AppLocalization.string("platform_custom_badge")).tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                if manual {
                    ManualQuickLinkForm(selected: selected) { title, address in
                        do {
                            try BookmarkService.createQuickLink(title: title, address: address, context: context)
                            QuickLinkActions.showOnHome()
                            HapticsManager.selection()
                            onAdded()
                            dismiss()
                        } catch { failure = error.localizedDescription }
                    }
                } else {
                    // Keep Done available while adding multiple matches from the same search.
                    ToolbarActionSearchField(query: $search, identifier: "quick-links.picker.search")
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                    QuickLinkResults(query: search, selected: selected) { entry in
                        do {
                            try QuickLinkActions.set(entry, enabled: true, in: context)
                            onAdded()
                        } catch { failure = error.localizedDescription }
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(FeatureText.text("Add to Quick Links"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(AppLocalization.string(manual ? "cancel" : "done")) { dismiss() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("quick-links.picker.done")
                }
            }
            .alert(AppLocalization.string("save_failed"), isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(AppLocalization.string("done"), role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }
}

private struct ManualQuickLinkForm: View {
    let selected: Set<String>
    let save: (String, String) -> Void
    @State private var title = ""
    @State private var address = ""
    @FocusState private var editingAddress: Bool

    var body: some View {
        let url = BookmarkService.editedURLString(address, original: "")
        let key = url.flatMap(BookmarkService.quickLinkKey)
        let duplicate = key.map(selected.contains) ?? false
        let canSave = key != nil && !duplicate
        Form {
            Section {
                TextField(ToolText.text("home_toolbar_visibility_title"), text: $title)
                    .submitLabel(.next)
                    .onSubmit { editingAddress = true }
                    .accessibilityIdentifier("quick-links.manual.title")
                TextField(AppLocalization.string("intent_webpage_url"), text: $address)
                    .focused($editingAddress)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit { if canSave { save(title, address) } }
                    .accessibilityIdentifier("quick-links.manual.url")
            } footer: {
                if duplicate {
                    Label(FeatureText.text("Added to Home"), systemImage: "checkmark.circle")
                } else if !address.isEmpty && key == nil {
                    Text(AppLocalization.string("platform_invalid_web_url")).foregroundStyle(.red)
                }
            }
            Button { save(title, address) } label: {
                Label(FeatureText.text("Add to Home"), systemImage: "plus.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!canSave)
            .accessibilityIdentifier("quick-links.manual.save")
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct QuickLinkResults: View {
    @FetchRequest private var results: FetchedResults<BookmarkRecord>
    let query: String
    let selected: Set<String>
    let choose: (BookmarkListEntry) -> Void

    init(query: String, selected: Set<String>, choose: @escaping (BookmarkListEntry) -> Void) {
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.selected = selected
        self.choose = choose
        var filters = [NSPredicate(format: "urlString BEGINSWITH[c] 'https://' OR urlString BEGINSWITH[c] 'http://'")]
        if !self.query.isEmpty {
            filters.append(NSPredicate(format: "title CONTAINS[cd] %@ OR urlString CONTAINS[cd] %@", self.query, self.query))
        }
        let request = BookmarkService.savedRequest(predicate: NSCompoundPredicate(andPredicateWithSubpredicates: filters),
                                                   sortBy: BookmarkSort.newest.descriptors(folders: false))
        request.fetchBatchSize = 40
        _results = FetchRequest(fetchRequest: request)
    }

    var body: some View {
        List(results, id: \.objectID) { record in
            if let entry = BookmarkListEntry(record), let key = BookmarkService.quickLinkKey(entry.urlString) {
                let added = selected.contains(key)
                Button { choose(entry) } label: {
                    HStack(spacing: 12) {
                        BookmarkFaviconView(urlString: entry.urlString, size: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title).foregroundStyle(.primary).lineLimit(1)
                            Text(entry.urlString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: added ? "checkmark.circle.fill" : "plus.circle")
                            .foregroundStyle(added ? Color.secondary : Color.themePrimary)
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .disabled(added)
                .accessibilityAddTraits(added ? .isSelected : [])
                .accessibilityIdentifier("quick-links.pick." + entry.id.uuidString)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if results.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: query.isEmpty ? HomeToolbarAction.bookmarks.symbol : "magnifyingglass").font(.largeTitle)
                    Text(AppLocalization.string(query.isEmpty ? "no_bookmarks" : "no_results")).font(.headline)
                    if query.isEmpty { Text(AppLocalization.string("no_bookmarks_desc")).font(.subheadline) }
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding()
            }
        }
    }
}

extension View {
    func quickLinkToast(_ entry: Binding<BookmarkListEntry?>, bottomInset: CGFloat = 12) -> some View {
        modifier(QuickLinkToast(entry: entry, bottomInset: bottomInset))
    }
}

private struct QuickLinkToast: ViewModifier {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var entry: BookmarkListEntry?
    let bottomInset: CGFloat
    @State private var managing = false
    @State private var failure: String?
    @State private var addedToHome: UUID?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                ZStack {
                    if let saved = entry {
                        card(saved)
                            .id(saved.id)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
                            .onAppear {
                                addedToHome = nil
                                AppAccessibility.announce(AppLocalization.string("bookmark_added"))
                            }
                    } else if let id = addedToHome {
                        let text = FeatureText.text("Added to Home")
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color(uiColor: .systemGreen))
                            Text(text)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(text)
                        .accessibilityIdentifier("bookmark.toast.addedToHome")
                        .transition(.opacity)
                        .task(id: id) {
                            AppAccessibility.announce(text)
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            if addedToHome == id { addedToHome = nil }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, bottomInset)
                .animation(.easeOut(duration: 0.2), value: entry?.id)
                .animation(.easeOut(duration: 0.2), value: addedToHome)
            }
            .sheet(isPresented: $managing) { QuickLinksManager() }
            .alert(AppLocalization.string("save_failed"), isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(AppLocalization.string("done"), role: .cancel) {}
            } message: { Text(failure ?? "") }
            .onDisappear { entry = nil; addedToHome = nil }
    }

    private func card(_ saved: BookmarkListEntry) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return VStack(spacing: 12) {
            HStack(spacing: 11) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 28, weight: .medium))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color(uiColor: .systemGreen))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppLocalization.string("bookmark_added"))
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("bookmark.toast.saved")
                    Text(saved.title)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                BookmarkToastCloseButton {
                    if entry?.id == saved.id { entry = nil }
                }
            }
            .padding(.horizontal, 4)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions(saved) }
                VStack(spacing: 8) { actions(saved) }
            }
        }
        .padding(12)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.09), lineWidth: 0.5).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.15), radius: 16, y: 5)
        .accessibilityAction(.escape) { entry = nil }
    }

    @ViewBuilder private func actions(_ saved: BookmarkListEntry) -> some View {
        toastButton("Add to Home", icon: "plus", primary: true) {
            entry = nil
            do {
                try QuickLinkActions.set(saved, enabled: true, in: context)
                addedToHome = saved.id
            } catch { failure = error.localizedDescription }
        }
        toastButton("Manage Quick Links", icon: "square.grid.2x2", primary: false) {
            entry = nil
            managing = true
        }
    }

    private func toastButton(_ key: String, icon: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).accessibilityHidden(true)
                if primary {
                    Text(FeatureText.text(key))
                } else {
                    ViewThatFits(in: .horizontal) {
                        Text(FeatureText.text(key)).fixedSize(horizontal: true, vertical: false)
                        Text(AppLocalization.string("extension_manage"))
                    }
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(primary ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(primary ? Color.themePrimary : Color.primary.opacity(0.07), in: Capsule())
        }
        .buttonStyle(HomePressButtonStyle(scale: 0.97))
        .accessibilityLabel(FeatureText.text(key))
        .accessibilityIdentifier(primary ? "bookmark.toast.home" : "bookmark.toast.manage")
    }
}

private struct BookmarkToastCloseButton: View {
    private static let lifetime = 4
    @State private var remaining = lifetime
    let dismiss: () -> Void

    var body: some View {
        let time = Duration.seconds(remaining).formatted(.units(allowed: [.seconds], width: .narrow)
            .locale(LanguageManager.shared.locale))
        Button(action: dismiss) {
            HStack(spacing: 7) {
                Text(time).font(.caption.weight(.semibold)).monospacedDigit()
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(.primary.opacity(0.07), in: Capsule())
            .fixedSize()
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(FeatureText.text("Bookmark Only"))
        .accessibilityValue(time)
        .accessibilityIdentifier("bookmark.toast.dismiss")
        .task {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(Self.lifetime))
            for seconds in (1...Self.lifetime).reversed() {
                remaining = seconds
                do { try await clock.sleep(until: deadline.advanced(by: .seconds(1 - seconds))) }
                catch { return }
            }
            if !Task.isCancelled { dismiss() }
        }
    }
}
