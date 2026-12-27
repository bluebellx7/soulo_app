import SwiftUI
import UIKit
import CoreData

enum LibrarySection: String, CaseIterable, Identifiable {
    case bookmarks
    case history
    case downloads
    case files

    var id: String { rawValue }

    static let orderKey = "library.sectionOrder"

    static func ordered(from saved: String) -> [Self] {
        var seen = Set<Self>()
        return (saved.split(separator: ",").compactMap { Self(rawValue: String($0)) } + allCases)
            .filter { seen.insert($0).inserted }
    }

    @MainActor var tabTitle: String {
        LanguageManager.shared.localizedString(self == .history ? "library_history_tab" : self == .files ? "library_files_tab" : titleKey)
    }

    var titleKey: String {
        switch self {
        case .bookmarks: "bookmarks"
        case .history: "search_history"
        case .files: "files"
        case .downloads: "downloads"
        }
    }

    var systemImage: String {
        switch self {
        case .bookmarks: HomeToolbarAction.bookmarks.listSymbol
        case .history: "clock.arrow.circlepath"
        case .files: HomeToolbarAction.files.listSymbol
        case .downloads: HomeToolbarAction.downloads.listSymbol
        }
    }
}

struct LibraryDestination: Hashable, Identifiable {
    let section: LibrarySection
    var showsPlaybackHistory = false

    static let bookmarks = Self(section: .bookmarks)
    static let history = Self(section: .history)
    static let playbackHistory = Self(section: .history, showsPlaybackHistory: true)
    static let downloads = Self(section: .downloads)
    static let files = Self(section: .files)

    var id: Self { self }
}

struct LibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var modelContext
    @EnvironmentObject private var tabManager: TabManager
    @ObservedObject var searchVM: SearchViewModel
    private let bookmarkOpenTarget: BookmarkOpenTarget
    private let onClose: (() -> Void)?
    @AppStorage(LibrarySection.orderKey) private var sectionOrder = ""
    @State private var selectedSection: LibrarySection
    @State private var pageProgress: CGFloat
    @State private var showsPlaybackHistory: Bool
    @State private var pendingVideoSource: WebVideoHistoryEntry?
    @State private var sectionSwitcherHeight: CGFloat = 0
    @State private var showsSectionOrder = false

    private var sections: [LibrarySection] { LibrarySection.ordered(from: sectionOrder) }

    init(
        destination: LibraryDestination = .bookmarks,
        searchVM: SearchViewModel,
        bookmarkOpenTarget: BookmarkOpenTarget = .currentTab,
        onClose: (() -> Void)? = nil
    ) {
        self.searchVM = searchVM
        self.bookmarkOpenTarget = bookmarkOpenTarget
        self.onClose = onClose
        _selectedSection = State(initialValue: destination.section)
        let saved = UserDefaults.standard.string(forKey: LibrarySection.orderKey) ?? ""
        _pageProgress = State(initialValue: CGFloat(LibrarySection.ordered(from: saved).firstIndex(of: destination.section) ?? 0))
        _showsPlaybackHistory = State(initialValue: destination.showsPlaybackHistory)
    }

    init(initialSection: LibrarySection, searchVM: SearchViewModel) {
        self.init(destination: LibraryDestination(section: initialSection), searchVM: searchVM)
    }

    var body: some View {
        libraryPager
            .overlay(alignment: .bottom) {
                TrackingLibrarySwitcher(selectedSection: $selectedSection, progress: $pageProgress, sections: sections) {
                    showsSectionOrder = true
                }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sectionSwitcherHeight = $0 }
            }
        .navigationTitle(LanguageManager.shared.localizedString("library"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .mediaPlayerNavigation()
        .sheet(isPresented: $showsSectionOrder) {
            LibrarySectionOrderEditor(sections: sections) { order in
                pageProgress = CGFloat(order.firstIndex(of: selectedSection) ?? 0)
                sectionOrder = order.map(\.rawValue).joined(separator: ",")
            }
        }
        .onDisappear {
            guard let entry = pendingVideoSource else { return }
            pendingVideoSource = nil
            Task { @MainActor [searchVM, tabManager] in
                WebVideoHistorySourceRequest.open(entry, searchVM: searchVM, tabManager: tabManager)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSouloFiles)) { _ in
            selectedSection = .files
        }
    }

    @ViewBuilder private var libraryPager: some View {
        if #available(iOS 17.0, *) {
            LibraryPager(selectedSection: $selectedSection, progress: $pageProgress,
                         bottomClearance: sectionSwitcherHeight, sections: sections) { section in
                page(section)
            }
        } else {
            // Capturing LibraryView also captures its dismiss environment. Old
            // SwiftUI can recursively invalidate navigation on player return.
            let onOpen: (String) -> Void = { [dismiss, tabManager, searchVM, modelContext] value in
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    searchVM.openLibrarySelection(value, tabManager: tabManager, context: modelContext)
                }
            }
            let onOpenVideoSource = openVideoSource
            let onClose = closeForDownloadSource
            LibraryPager(selectedSection: $selectedSection, progress: $pageProgress,
                         bottomClearance: sectionSwitcherHeight, sections: sections) {
                [searchVM, onOpen, onOpenVideoSource, onClose, bookmarkOpenTarget, showsPlayback = $showsPlaybackHistory] section in
                LegacyLibraryPage(section: section, searchVM: searchVM, onOpen: onOpen,
                                  onOpenVideoSource: onOpenVideoSource, onClose: onClose,
                                  bookmarkOpenTarget: bookmarkOpenTarget, showsPlayback: showsPlayback)
            }
        }
    }

    @ViewBuilder
    private func page(_ section: LibrarySection) -> some View {
        switch section {
        case .bookmarks:
            BookmarksContentView(searchVM: searchVM, openTarget: bookmarkOpenTarget,
                                 onClose: closeForDownloadSource, embeddedInLibrary: true)
        case .history:
            LibraryHistoryContentView(searchVM: searchVM, onOpen: openSelection, onOpenVideoSource: openVideoSource,
                                      onClose: closeForDownloadSource, embeddedInLibrary: true, showsPlayback: $showsPlaybackHistory)
        case .downloads: DownloadManagerContentView(embeddedInLibrary: true, onCloseForSourcePage: closeForDownloadSource)
        case .files: LibraryFilesView(embeddedInLibrary: true)
        }
    }

    private var closeForDownloadSource: () -> Void {
        onClose ?? { [dismiss] in dismiss() }
    }

    private var openVideoSource: (WebVideoHistoryEntry) -> Void {
        { [pending = $pendingVideoSource, dismiss] entry in
            pending.wrappedValue = entry
            dismiss()
        }
    }

    private func openSelection(_ value: String) {
        let tabs = tabManager
        let model = searchVM
        let context = modelContext
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            model.openLibrarySelection(value, tabManager: tabs, context: context)
        }
    }

}

private struct LibrarySectionOrderEditor: View {
    private struct ReorderDrag {
        let section: LibrarySection
        let offset: CGFloat
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 52
    @State private var order: [LibrarySection]
    @GestureState private var drag: ReorderDrag?
    let onSave: ([LibrarySection]) -> Void

    init(sections: [LibrarySection], onSave: @escaping ([LibrarySection]) -> Void) {
        _order = State(initialValue: sections)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(order) { section in row(section) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .padding(.horizontal, LibraryPageLayout.horizontalMargin)
                .padding(.vertical, 16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(LanguageManager.shared.localizedString("platform_sort_options"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LanguageManager.shared.localizedString("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(LanguageManager.shared.localizedString("done")) {
                        onSave(order)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.height(360), .large])
    }

    private func row(_ section: LibrarySection) -> some View {
        let index = order.firstIndex(of: section) ?? 0
        return HStack {
            Label(section.tabTitle, systemImage: section.systemImage)
                .accessibilityIdentifier("library.sort.\(section.rawValue)")
            Spacer()
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(LanguageManager.shared.localizedString("platform_sort_options"))
                .accessibilityIdentifier("library.sort.handle.\(section.rawValue)")
                .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .updating($drag) { value, drag, _ in
                        let limit = rowHeight * CGFloat(order.count - 1)
                        drag = ReorderDrag(section: section, offset: max(-limit, min(limit, value.translation.height)))
                    }
                    .onEnded { value in
                        let displacement = Int((value.translation.height / rowHeight).rounded())
                        move(from: index, to: min(max(index + displacement, 0), order.count - 1))
                    })
        }
        .padding(.horizontal, 16)
        .frame(height: rowHeight)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(alignment: .bottom) {
            if index < order.count - 1 { Divider().padding(.leading, 16) }
        }
        .offset(y: drag?.section == section ? drag?.offset ?? 0 : 0)
        .zIndex(drag?.section == section ? 1 : 0)
        .accessibilityActions {
            if index > 0 { Button(ToolText.text("quick_actions_up")) { move(from: index, to: index - 1) } }
            if index < order.count - 1 { Button(ToolText.text("quick_actions_down")) { move(from: index, to: index + 1) } }
        }
    }

    private func move(from source: Int, to target: Int) {
        guard source != target else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            let section = order.remove(at: source)
            order.insert(section, at: target)
        }
        HapticsManager.selection()
    }
}

private struct LegacyLibraryPage: View {
    let section: LibrarySection
    let searchVM: SearchViewModel
    let onOpen: (String) -> Void
    let onOpenVideoSource: (WebVideoHistoryEntry) -> Void
    let onClose: () -> Void
    let bookmarkOpenTarget: BookmarkOpenTarget
    let showsPlayback: Binding<Bool>

    @ViewBuilder var body: some View {
        switch section {
        case .bookmarks: BookmarksContentView(searchVM: searchVM, openTarget: bookmarkOpenTarget, onClose: onClose)
        case .history:
            LibraryHistoryContentView(searchVM: searchVM, onOpen: onOpen, onOpenVideoSource: onOpenVideoSource,
                                      onClose: onClose, showsPlayback: showsPlayback)
        case .downloads: DownloadManagerContentView(embeddedInLibrary: true, onCloseForSourcePage: onClose)
        case .files: LibraryFilesView(embeddedInLibrary: true)
        }
    }
}

struct LibraryPager<Content: View>: View {
    @Binding var selectedSection: LibrarySection
    @Binding var progress: CGFloat
    var bottomClearance: CGFloat = 0
    var sections: [LibrarySection] = LibrarySection.allCases
    @Environment(\.layoutDirection) private var layoutDirection
    @StateObject private var gestures = LibraryPagingGestures()
    @State private var loadedSections: Set<LibrarySection> = []
    @ViewBuilder let content: (LibrarySection) -> Content

    @ViewBuilder var body: some View {
        if #available(iOS 17.0, *) {
            modernPager
        } else {
            // iOS 16's NavigationStack repeatedly invalidates destinations in
            // sibling pages hosted in one horizontal ScrollView. PageTabView
            // gives each page its own hosting boundary while retaining state.
            TabView(selection: $selectedSection) {
                ForEach(sections) { section in
                    pageContent(section)
                        .environment(\.libraryPageIsActive, selectedSection == section)
                        .accessibilityHidden(selectedSection != section)
                        .tag(section)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(LibraryPagingGesturePriority(gestures: gestures, direction: layoutDirection,
                progress: $progress, usesPageController: true))
            .environment(\.libraryPagingGestures, gestures)
            .accessibilityIdentifier("library.pages")
            .onAppear { progress = CGFloat(sections.firstIndex(of: selectedSection) ?? 0) }
            .onCompatibleChange(of: selectedSection) { _, section in
                progress = CGFloat(sections.firstIndex(of: section) ?? 0)
            }
        }
    }

    @available(iOS 17.0, *)
    private var modernPager: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(sections, id: \.self) { section in
                            Group {
                                if section == selectedSection || loadedSections.contains(section) { pageContent(section) }
                                else { Color.clear }
                            }
                                .environment(\.libraryPageIsActive, selectedSection == section)
                                .frame(width: viewport.size.width, height: viewport.size.height)
                                .accessibilityHidden(selectedSection != section)
                                .id(section)
                        }
                    }
                    .scrollTargetLayout()
                    .background(LibraryPagingGesturePriority(gestures: gestures,
                        direction: layoutDirection, progress: trackedProgress, legacySelection: scrollSelectionFallback, sections: sections))
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: Binding(
                    get: { Optional(selectedSection) },
                    set: { if let section = $0 { selectedSection = section } }
                ), anchor: .center)
                .environment(\.libraryPagingGestures, gestures)
                .accessibilityIdentifier("library.pages")
                .onAppear { loadedSections.insert(selectedSection); proxy.scrollTo(selectedSection, anchor: .center) }
                .onCompatibleChange(of: sections) { _, _ in proxy.scrollTo(selectedSection, anchor: .center) }
                .onCompatibleChange(of: selectedSection) { _, section in loadedSections.insert(section) }
                .onCompatibleChange(of: viewport.size.width) { _, width in
                    guard width > 0 else { return }
                    proxy.scrollTo(selectedSection, anchor: .center)
                }
            }
        }
    }

    // Only the indicator needs fractional offsets. Invalidate the page stack
    // when a previously unseen neighbor actually comes into view.
    private var trackedProgress: Binding<CGFloat> {
        let offset = $progress
        let loaded = $loadedSections
        return Binding(get: { offset.wrappedValue }, set: { [sections] value in
            guard value.isFinite else { return }
            offset.wrappedValue = value
            for index in [Int(floor(value)), Int(ceil(value))] where sections.indices.contains(index) {
                let section = sections[index]
                if !loaded.wrappedValue.contains(section) { loaded.wrappedValue.insert(section) }
            }
        })
    }

    private func pageContent(_ section: LibrarySection) -> some View {
        content(section)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: bottomClearance)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private var scrollSelectionFallback: Binding<LibrarySection>? {
        if #available(iOS 18.0, *) { return nil }
        // On iOS 17 the observed page can settle without updating scrollPosition.
        return $selectedSection
    }
}

private struct TrackingLibrarySwitcher: View {
    @Binding var selectedSection: LibrarySection
    @Binding var progress: CGFloat
    let sections: [LibrarySection]
    let onReorder: () -> Void

    var body: some View {
        LibrarySectionSwitcher(selectedSection: $selectedSection, progress: progress,
                               sections: sections, onReorder: onReorder)
    }
}

struct LibrarySectionSwitcher: View {
    @Binding var selectedSection: LibrarySection
    var progress: CGFloat? = nil
    var sections: [LibrarySection] = LibrarySection.allCases
    var onReorder: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 11

    private var switcher: some View {
        ViewThatFits(in: .horizontal) {
            sectionButtons
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    sectionButtons.fixedSize(horizontal: true, vertical: false)
                }
                .accessibilityIdentifier("library.tabs")
                .fixedSize(horizontal: false, vertical: true)
                .onAppear { proxy.scrollTo(selectedSection, anchor: .center) }
                .onCompatibleChange(of: selectedSection) { _, section in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(section, anchor: .center) }
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .frame(maxWidth: 520)
    }

    var body: some View {
        Group {
            if reduceTransparency {
                switcher.background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            } else if #available(iOS 26.0, *) {
                switcher.glassEffect(.regular, in: Capsule())
            } else {
                switcher.background(.regularMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
            }
        }
        .padding(.horizontal, LibraryPageLayout.horizontalMargin)
        .padding(.top, 4)
    }

    private var sectionButtons: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(sections) { section in
                let selected = selectedSection == section
                let title = section.tabTitle
                let index = CGFloat(sections.firstIndex(of: section) ?? 0)
                let emphasis = max(0, 1 - abs(displayProgress - index))
                caption(section, title: title)
                    .foregroundStyle(.secondary)
                    .overlay {
                        caption(section, title: title).foregroundStyle(Color.themePrimary).opacity(Double(emphasis))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .frame(minWidth: 48, maxWidth: .infinity, minHeight: 48)
                    .accessibilityHidden(true)
                    .overlay {
                        LibrarySectionControl(section: section, title: title, selected: selected, onSelect: {
                            guard !selected else { return }
                            HapticsManager.selection()
                            // Animating a long scroll would also visit and load every intervening page.
                            let adjacent = sections.firstIndex(of: selectedSection).map { abs($0 - Int(index)) == 1 } ?? false
                            var transaction = Transaction(animation: .easeInOut(duration: 0.25))
                            if reduceMotion || !adjacent {
                                transaction.animation = nil
                                transaction.disablesAnimations = true
                            }
                            withTransaction(transaction) { selectedSection = section }
                        }, onReorder: onReorder)
                    }
                    .anchorPreference(key: LibraryTabFramesKey.self, value: .bounds) { [section: $0] }
                    .id(section)
            }
        }
        .frame(maxWidth: .infinity)
        .backgroundPreferenceValue(LibraryTabFramesKey.self) { anchors in
            GeometryReader { geometry in
                let frames = sections.compactMap { anchors[$0].map { geometry[$0] } }
                if frames.count == sections.count,
                   let frame = LibraryPageGeometry.indicator(progress: displayProgress, frames: frames) {
                    Capsule()
                        .fill(Color.themePrimary.opacity(0.1))
                        .frame(width: frame.width, height: max(0, frame.height - 8))
                        .position(x: frame.midX, y: frame.midY)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var displayProgress: CGFloat {
        progress ?? CGFloat(sections.firstIndex(of: selectedSection) ?? 0)
    }

    private func caption(_ section: LibrarySection, title: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: section.systemImage)
                .font(.system(size: 17, weight: .medium))
                .frame(height: 20)
            Text(title)
                .font(.system(size: captionSize, weight: .medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: true, vertical: true)
        }
    }
}

private struct LibrarySectionControl: UIViewRepresentable {
    let section: LibrarySection
    let title: String
    let selected: Bool
    let onSelect: () -> Void
    let onReorder: (() -> Void)?

    func makeUIView(context: Context) -> Control {
        let control = Control(frame: .zero)
        control.addTarget(control, action: #selector(Control.selectSection), for: .touchUpInside)
        let hold = UILongPressGestureRecognizer(target: control, action: #selector(Control.holdSection(_:)))
        hold.cancelsTouchesInView = true
        control.addGestureRecognizer(hold)
        return control
    }

    func updateUIView(_ control: Control, context: Context) {
        control.onSelect = onSelect
        control.onReorder = onReorder
        control.gestureRecognizers?.first?.isEnabled = onReorder != nil
        control.isSelected = selected
        control.isAccessibilityElement = true
        control.accessibilityIdentifier = "library.section.\(section.rawValue)"
        control.accessibilityLabel = title
        control.accessibilityTraits = selected ? [.button, .selected] : .button
        control.accessibilityCustomActions = onReorder.map { action in
            [UIAccessibilityCustomAction(name: LanguageManager.shared.localizedString("platform_sort_options")) { _ in
                action()
                return true
            }]
        }
    }

    final class Control: UIButton {
        var onSelect: (() -> Void)?
        var onReorder: (() -> Void)?

        @objc func selectSection() { onSelect?() }

        @objc func holdSection(_ gesture: UILongPressGestureRecognizer) {
            if gesture.state == .began { onReorder?() }
        }
    }
}

enum LibraryListPagination {
    // A first screen plus scroll room fits in one 64-record fetch batch.
    // Grow by larger pages once the user actually scrolls through the list.
    static let initialLimit = 40
    static let increment = 100

    static func prefetchIDs<Row>(_ rows: [Row], hasMore: Bool, id: KeyPath<Row, UUID>) -> Set<UUID> {
        guard hasMore else { return [] }
        return Set(rows.suffix(8).map { $0[keyPath: id] })
    }
}

enum LibraryPageLayout {
    static let horizontalMargin: CGFloat = 16
    static let searchRowInsets = EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
}

extension View {
    @ViewBuilder func libraryListLayout(embedded: Bool, topMargin: CGFloat = 24) -> some View {
        let list = listStyle(.insetGrouped)
            .compatibleListSectionSpacing(20)
            .compatibleScrollTopMargin(topMargin)
        if #available(iOS 17.0, *), embedded {
            list.contentMargins(.horizontal, LibraryPageLayout.horizontalMargin, for: .scrollContent)
        } else {
            list
        }
    }
}

// Offscreen pages retain their local state but must not contribute navigation
// items or perform the work that previously happened only on page appearance.
private struct LibraryPageActivityKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var libraryPageIsActive: Bool {
        get { self[LibraryPageActivityKey.self] }
        set { self[LibraryPageActivityKey.self] = newValue }
    }
}

private struct LibraryTabFramesKey: PreferenceKey {
    static let defaultValue: [LibrarySection: Anchor<CGRect>] = [:]
    static func reduce(value: inout [LibrarySection: Anchor<CGRect>], nextValue: () -> [LibrarySection: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

enum LibraryPageGeometry {
    static func progress(frame: CGRect, width: CGFloat, direction: LayoutDirection) -> CGFloat {
        guard width.isFinite, width > 0 else { return 0 }
        let offset = direction == .rightToLeft ? frame.maxX - width : -frame.minX
        guard offset.isFinite else { return 0 }
        return min(max(offset / width, 0), CGFloat(LibrarySection.allCases.count - 1))
    }

    static func indicator(progress: CGFloat, frames: [CGRect]) -> CGRect? {
        guard !frames.isEmpty, progress.isFinite else { return nil }
        let position = min(max(progress, 0), CGFloat(frames.count - 1))
        let index = Int(position), fraction = position - CGFloat(index)
        let start = frames[index], end = frames[min(index + 1, frames.count - 1)]
        return CGRect(x: start.minX + (end.minX - start.minX) * fraction,
                      y: start.minY + (end.minY - start.minY) * fraction,
                      width: start.width + (end.width - start.width) * fraction,
                      height: start.height + (end.height - start.height) * fraction)
    }
}

private struct LibraryPagingGesturesKey: EnvironmentKey {
    static let defaultValue: LibraryPagingGestures? = nil
}

private extension EnvironmentValues {
    var libraryPagingGestures: LibraryPagingGestures? {
        get { self[LibraryPagingGesturesKey.self] }
        set { self[LibraryPagingGesturesKey.self] = newValue }
    }
}

/// The visible folder registers a back action without retaining an offscreen page.
struct LibraryFolderBackSwipe: UIViewRepresentable {
    @Environment(\.libraryPagingGestures) private var gestures
    let onBack: () -> Void

    final class Host: UIView {
        var onBack: (() -> Void)?
    }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Host, context: Context) {
        view.onBack = onBack
        gestures?.folder = view
    }

    static func dismantleUIView(_ view: Host, coordinator: ()) {
        view.onBack = nil
    }
}

/// Rows and folder navigation take priority over paging. The navigation
/// controller keeps its edge swipe.
@MainActor
private final class LibraryPagingGestures: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    private final class Region {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }
    private weak var scroll: UIScrollView?
    private weak var back: UIGestureRecognizer?
    private weak var contentBack: UIGestureRecognizer?
    weak var folder: LibraryFolderBackSwipe.Host?
    private var touchedRow = false
    private var returningToParent = false
    private var rows: [ObjectIdentifier: Region] = [:]
    private let protectedPans = NSHashTable<UIGestureRecognizer>.weakObjects()
    private let backProtectedPans = NSHashTable<UIGestureRecognizer>.weakObjects()
    private var observations: [NSKeyValueObservation] = []
    private var progressQueued = false
    private var lastProgress: CGFloat?
    var onProgress: ((CGFloat) -> Void)?
    var direction: LayoutDirection = .leftToRight
    var isDragging: Bool { scroll?.isDragging == true || scroll?.isTracking == true }
    private lazy var rowSwipe: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(handleRowSwipe))
        gesture.maximumNumberOfTouches = 1
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        gesture.delegate = self
        return gesture
    }()
    // A closed trailing-action row can still consume a leading drag even though
    // it has no action on that side. Let native paging recognize that direction.
    private lazy var leadingSwipe: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(handleRowSwipe))
        gesture.maximumNumberOfTouches = 1
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        gesture.delegate = self
        return gesture
    }()

    func connect(_ scroll: UIScrollView, navigation: UINavigationController?) {
        let back = navigation?.interactivePopGestureRecognizer
        if #available(iOS 26.0, *) { contentBack = navigation?.interactiveContentPopGestureRecognizer }
        if #unavailable(iOS 17.0) { scroll.isPagingEnabled = true }
        if self.scroll !== scroll {
            self.scroll?.removeGestureRecognizer(rowSwipe)
            self.scroll?.removeGestureRecognizer(leadingSwipe)
            observations.forEach { $0.invalidate() }
            self.scroll = scroll
            lastProgress = nil
            observations = [
                scroll.observe(\.contentOffset, options: [.initial, .new]) { [weak self] _, _ in
                    Task { @MainActor in self?.scheduleProgress() }
                },
                scroll.observe(\.bounds, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in self?.scheduleProgress() }
                },
                scroll.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in self?.scheduleProgress() }
                }
            ]
            scroll.addGestureRecognizer(rowSwipe)
            scroll.addGestureRecognizer(leadingSwipe)
            scroll.panGestureRecognizer.require(toFail: rowSwipe)
            protectedPans.removeAllObjects()
        }
        if let back, self.back !== back {
            scroll.panGestureRecognizer.require(toFail: back)
            leadingSwipe.require(toFail: back)
            self.back = back
            backProtectedPans.removeAllObjects()
        }
        for region in rows.values { if let view = region.view { protectRowPans(in: view) } }
        scheduleProgress()
    }

    private func scheduleProgress() {
        guard !progressQueued else { return }
        progressQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.progressQueued = false
            guard let scroll = self.scroll, scroll.bounds.width > 0 else { return }
            let frame = CGRect(x: -scroll.contentOffset.x, y: 0, width: scroll.contentSize.width, height: 0)
            let value = LibraryPageGeometry.progress(frame: frame, width: scroll.bounds.width, direction: self.direction)
            guard self.lastProgress.map({ abs($0 - value) > 0.0001 }) ?? true else { return }
            self.lastProgress = value
            self.onProgress?(value)
        }
    }

    func disconnect() {
        observations.forEach { $0.invalidate() }; observations.removeAll()
        scroll?.removeGestureRecognizer(rowSwipe)
        scroll?.removeGestureRecognizer(leadingSwipe)
        protectedPans.removeAllObjects(); backProtectedPans.removeAllObjects()
        scroll = nil; back = nil; lastProgress = nil
    }

    func register(_ view: UIView) {
        rows[ObjectIdentifier(view)] = Region(view)
        protectRowPans(in: view)
    }
    func unregister(_ view: UIView) { rows.removeValue(forKey: ObjectIdentifier(view)) }

    private func protectRowPans(in view: UIView) {
        guard let scroll else { return }
        var ancestor = view.superview
        while let current = ancestor, current !== scroll {
            for pan in current.gestureRecognizers ?? [] where pan is UIPanGestureRecognizer {
                if !protectedPans.contains(pan) {
                    pan.require(toFail: leadingSwipe)
                    protectedPans.add(pan)
                }
                if let back, !backProtectedPans.contains(pan) {
                    pan.require(toFail: back)
                    backProtectedPans.add(pan)
                }
            }
            ancestor = current.superview
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let scroll else { return false }
        rows = rows.filter { $0.value.view != nil }
        let point = touch.location(in: scroll)
        let distanceFromLeadingEdge = direction == .rightToLeft ? scroll.bounds.maxX - point.x : point.x - scroll.bounds.minX
        if folder?.onBack == nil, back?.isEnabled == true, distanceFromLeadingEdge < 28 { return false }
        let hitsRow = rows.values.contains { region in
            guard let view = region.view, view.window === scroll.window else { return false }
            return view.convert(view.bounds, to: scroll).contains(point)
        }
        if gestureRecognizer === rowSwipe {
            touchedRow = hitsRow
            returningToParent = false
            return hitsRow || folder?.onBack != nil
        }
        return hitsRow
    }

    private func hasExpandedSwipeActions() -> Bool {
        guard let scroll else { return false }
        for region in rows.values {
            guard let view = region.view, view.window === scroll.window,
                  view.convert(view.bounds, to: scroll).intersects(scroll.bounds) else { continue }
            var ancestor = view.superview
            while let current = ancestor, current !== scroll {
                if let cell = current as? UICollectionViewCell, cell.configurationState.isSwiped { return true }
                if let cell = current as? UITableViewCell, cell.showingDeleteConfirmation { return true }
                ancestor = current.superview
            }
        }
        return false
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: scroll)
        guard abs(velocity.x) > abs(velocity.y) * 1.2 else { return false }
        let trailing = direction == .rightToLeft ? velocity.x > 0 : velocity.x < 0
        // UIKit owns closing an open action row. Reserve this first leading
        // swipe for it, then let a subsequent swipe page the library normally.
        let restoringRow = !trailing && hasExpandedSwipeActions()
        if gestureRecognizer === rowSwipe {
            returningToParent = !trailing && !restoringRow && folder?.onBack != nil
            // A row button must not also receive the touch-up that pops a folder.
            pan.cancelsTouchesInView = returningToParent
            return returningToParent || restoringRow || (touchedRow && trailing)
        }
        return !trailing && !restoringRow && folder?.onBack == nil
    }

    // Only the active folder owns the back gesture. Do not disable either
    // navigation recognizer for the rest of the stack.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === rowSwipe && folder?.onBack != nil && (other === back || other === contentBack)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === rowSwipe && folder?.onBack == nil && other === back
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === leadingSwipe { return other === scroll?.panGestureRecognizer }
        if gestureRecognizer === rowSwipe, returningToParent { return false }
        return other !== scroll?.panGestureRecognizer && other !== back && other !== contentBack && other !== leadingSwipe
    }

    @objc private func handleRowSwipe(_ gesture: UIPanGestureRecognizer) {
        guard gesture === rowSwipe, returningToParent, gesture.state == .ended else { return }
        let delta = gesture.translation(in: scroll)
        let distance = direction == .rightToLeft ? -delta.x : delta.x
        guard distance >= 52, distance > abs(delta.y) * 1.2 else { return }
        folder?.onBack?()
    }
}

struct LibrarySwipeActionsRegion: View {
    @Environment(\.libraryPagingGestures) private var gestures
    var body: some View {
        if let gestures { Marker(gestures: gestures).allowsHitTesting(false) }
    }

    private struct Marker: UIViewRepresentable {
        let gestures: LibraryPagingGestures
        func makeUIView(context: Context) -> Host { Host(gestures: gestures) }
        func updateUIView(_ view: Host, context: Context) {}

        final class Host: UIView {
            let gestures: LibraryPagingGestures
            init(gestures: LibraryPagingGestures) {
                self.gestures = gestures
                super.init(frame: .zero)
                isUserInteractionEnabled = false
            }
            required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
            override func didMoveToWindow() {
                super.didMoveToWindow()
                if window != nil { gestures.register(self) } else { gestures.unregister(self) }
            }
        }
    }
}

private struct LibraryPagingGesturePriority: UIViewRepresentable {
    let gestures: LibraryPagingGestures
    let direction: LayoutDirection
    @Binding var progress: CGFloat
    var legacySelection: Binding<LibrarySection>? = nil
    var usesPageController = false
    var sections: [LibrarySection] = LibrarySection.allCases
    func makeUIView(context: Context) -> Host { Host(gestures: gestures) }
    func updateUIView(_ view: Host, context: Context) {
        gestures.direction = direction
        view.usesPageController = usesPageController
        let binding = $progress
        gestures.onProgress = usesPageController ? nil : { value in
            // Native contentOffset also changes between SwiftUI layout passes.
            // Use it directly, without a second animation lagging the finger.
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) { binding.wrappedValue = value }
            let index = Int(value.rounded())
            if let legacySelection, !gestures.isDragging,
               abs(value - value.rounded()) < 0.001,
               sections.indices.contains(index), legacySelection.wrappedValue != sections[index] {
                legacySelection.wrappedValue = sections[index]
            }
        }
        view.setNeedsLayout()
    }
    static func dismantleUIView(_ view: Host, coordinator: ()) {
        view.gestures.disconnect(); view.gestures.onProgress = nil
    }

    final class Host: UIView {
        let gestures: LibraryPagingGestures
        var usesPageController = false
        init(gestures: LibraryPagingGestures) {
            self.gestures = gestures
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { gestures.disconnect() } else { setNeedsLayout() }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil else { return }
            var ancestor = superview
            var target: UIScrollView?
            if usesPageController {
                // PageTabView's paging scroll is a descendant of the marker's
                // host, unlike the iOS 17 horizontal ScrollView. Its offsets are
                // relative to the current page, so do not use them as selection.
                while let view = ancestor {
                    if let scroll = pagingScroll(in: view) { target = scroll; break }
                    ancestor = view.superview
                }
            } else {
                while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
                target = ancestor as? UIScrollView
            }
            guard let scroll = target else { return }
            var responder: UIResponder? = self
            var navigation: UINavigationController?
            while let current = responder {
                if let controller = current as? UIViewController, let candidate = controller.navigationController {
                    navigation = candidate; break
                }
                responder = current.next
            }
            gestures.connect(scroll, navigation: navigation)
        }

        private func pagingScroll(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.isPagingEnabled,
               scroll.bounds.width > 0, scroll.contentSize.width > scroll.bounds.width + 1 {
                let own = convert(bounds, to: window), candidate = scroll.convert(scroll.bounds, to: window)
                if own.width > 0, own.height > 0,
                   own.intersection(candidate).width >= own.width * 0.8,
                   own.intersection(candidate).height >= own.height * 0.7 { return scroll }
            }
            for child in view.subviews {
                if let scroll = pagingScroll(in: child) { return scroll }
            }
            return nil
        }
    }
}
