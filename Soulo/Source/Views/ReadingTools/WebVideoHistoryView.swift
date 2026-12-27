import SwiftUI
import WebKit

struct LibraryHistoryContentView: View {
    let searchVM: SearchViewModel
    let onOpen: (String) -> Void
    let onOpenVideoSource: (WebVideoHistoryEntry) -> Void
    let onClose: () -> Void
    var embeddedInLibrary = false
    @AppStorage(WebVideoHistoryPresentation.recordsInlineKey) private var recordsInline = false
    @Binding var showsPlayback: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker(selection: $showsPlayback) {
                Text(AppLocalization.string("website_history_title")).tag(false)
                Text(AppLocalization.string("web_video_history")).tag(true)
            } label: {
                Text(AppLocalization.string("library_history_tab"))
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, LibraryPageLayout.horizontalMargin)
            .padding(.vertical, 8)
            .accessibilityIdentifier("library.history.kind")
            if showsPlayback {
                WebVideoHistoryList(recordsInline: $recordsInline, embeddedInLibrary: embeddedInLibrary,
                                    onOpen: onOpenVideoSource)
            } else {
                SearchHistoryContentView(searchVM: searchVM, onOpen: onOpen, onClose: onClose, embeddedInLibrary: embeddedInLibrary)
            }
        }
    }
}

struct WebVideoHistoryList: View {
    @State private var history: WebVideoHistory?
    var recordsInline: Binding<Bool>?
    var embeddedInLibrary = false
    var onPlay: ((WebVideoHistoryEntry) -> Void)?
    let onOpen: (WebVideoHistoryEntry) -> Void

    var body: some View {
        if let history {
            LoadedVideoHistoryList(history: history, recordsInline: recordsInline, embeddedInLibrary: embeddedInLibrary,
                                   onPlay: onPlay, onOpen: onOpen)
        } else {
            ProgressView().task {
                let store = await WebVideoHistory.loadShared()
                if !Task.isCancelled { history = store }
            }
        }
    }
}

private struct LoadedVideoHistoryList: View {
    @Environment(\.locale) private var locale
    @ObservedObject var history: WebVideoHistory
    @State private var query = ""
    @State private var expanded: [Date: Bool] = [:]
    @State private var selected: WebVideoHistoryEntry?
    @State private var showsClearConfirmation = false
    @State private var clearFailure: String?
    var recordsInline: Binding<Bool>?
    var embeddedInLibrary = false
    var onPlay: ((WebVideoHistoryEntry) -> Void)?
    let onOpen: (WebVideoHistoryEntry) -> Void

    private var months: [(date: Date, entries: [WebVideoHistoryEntry])] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = history.records.values.filter {
            text.isEmpty || $0.title.localizedCaseInsensitiveContains(text)
                || $0.sourcePage.host?.localizedCaseInsensitiveContains(text) == true
        }
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: results) { calendar.dateInterval(of: .month, for: $0.lastPlayed)?.start ?? $0.lastPlayed }
        return grouped.keys.sorted(by: >).map { date in
            (date, grouped[date, default: []].sorted { $0.lastPlayed > $1.lastPlayed })
        }
    }

    var body: some View {
        Group {
            if recordsInline != nil { historyList.libraryListLayout(embedded: embeddedInLibrary) }
            else { historyList.listStyle(.plain) }
        }
        .modifier(WebVideoHistoryPlayer(selected: $selected, onOpen: onOpen))
        .alert(AppLocalization.string("web_video_history_clear_all"), isPresented: $showsClearConfirmation) {
            Button(AppLocalization.string("clear_all"), role: .destructive, action: clearHistory)
            Button(AppLocalization.string("cancel"), role: .cancel) {}
        } message: {
            Text(CloudDeletionNotice.message(AppLocalization.string("action_irreversible"), for: .playback))
        }
        .alert(AppLocalization.string("web_video_history"), isPresented: Binding(
            get: { clearFailure != nil },
            set: { if !$0 { clearFailure = nil } }
        )) {
            Button(AppLocalization.string("done"), role: .cancel) {}
        } message: {
            Text(clearFailure ?? "")
        }
    }

    private func searchRow(_ sections: [(date: Date, entries: [WebVideoHistoryEntry])]) -> some View {
        LibrarySearchControls(search: $query, identifier: "media.history.search") {
            WebVideoPlaylistButton {
                WebVideoPlaylist(history: sections.flatMap(\.entries))
            }
            .foregroundStyle(.secondary)
            .disabled(sections.isEmpty)
            Button {
                showsClearConfirmation = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: AppControlMetrics.iconSize))
                    .frame(minWidth: AppControlMetrics.minimumHitSize, minHeight: AppControlMetrics.minimumHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(history.records.isEmpty)
            .accessibilityLabel(AppLocalization.string("clear_all"))
            .accessibilityIdentifier("media.history.clear-all")
        }
        .listRowInsets(LibraryPageLayout.searchRowInsets)
    }

    private func clearHistory() {
        do {
            try history.clearAll()
            query = ""
            expanded = [:]
        } catch {
            clearFailure = error.localizedDescription
        }
    }

    private var historyList: some View {
        let sections = months
        return List {
            if let recordsInline {
                Section {
                    searchRow(sections)
                    Toggle(AppLocalization.string("web_video_history_record_inline"), isOn: recordsInline)
                        .font(.subheadline)
                        .tint(Color.themePrimary)
                        .frame(minHeight: AppControlMetrics.minimumHitSize)
                        .listRowInsets(LibraryPageLayout.searchRowInsets)
                        .accessibilityIdentifier("media.history.record-inline")
                }
            } else {
                searchRow(sections)
            }
            if sections.isEmpty {
                Group {
                    if history.records.isEmpty {
                        IllustratedToolEmptyState(scene: .playback, title: AppLocalization.string("web_video_history_empty"))
                    } else {
                        CompatibleUnavailableView(AppLocalization.string("no_results"), systemImage: "magnifyingglass")
                    }
                }
                .listRowInsets(LibraryPageLayout.searchRowInsets)
                .listRowSeparator(.hidden)
            }
            ForEach(sections, id: \.date) { month in
                let title = month.date.formatted(.dateTime.month(.wide).year().locale(locale))
                let isExpanded = expanded[month.date] ?? (month.date == sections.first?.date || !query.isEmpty)
                Section {
                    Button {
                        expanded[month.date] = !isExpanded
                    } label: {
                        HStack(spacing: 8) {
                            Text(title).font(.headline)
                            Spacer(minLength: 0)
                            Text(month.entries.count.formatted(.number.locale(locale)))
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
                                .font(.footnote.weight(.semibold)).foregroundStyle(Color.themePrimary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isHeader)
                    .listRowInsets(LibraryPageLayout.searchRowInsets)
                    if isExpanded {
                        ForEach(month.entries) { entry in
                            row(entry).listRowInsets(LibraryPageLayout.searchRowInsets)
                        }
                    }
                }
            }
        }
    }

    private func row(_ entry: WebVideoHistoryEntry) -> some View {
        HStack(spacing: 4) {
            Button {
                if let onPlay { onPlay(entry) } else { selected = entry }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.body.weight(.medium)).foregroundStyle(Color.themePrimary)
                        .frame(width: 38, height: 38)
                        .background(Color.themePrimary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.title).font(.subheadline.weight(.medium)).lineLimit(2)
                        if let host = entry.sourcePage.host {
                            Text(host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(verbatim: "\(clock(entry.elapsed)) / \(clock(entry.duration))")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    ZStack {
                        Circle().stroke(Color.themePrimary.opacity(0.20), lineWidth: 2)
                        Circle().trim(from: 0, to: min(1, entry.elapsed / max(1, entry.duration)))
                            .stroke(Color.themePrimary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("media.history.item")
            Button { onOpen(entry) } label: {
                Image(systemName: "safari").font(.body)
                    .frame(width: 44, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.themePrimary)
            .accessibilityLabel(AppLocalization.string("web_video_history_open_original"))
            .accessibilityIdentifier("media.history.open-original")
        }
        .padding(.vertical, 6)
        .appContextMenu {
            if let url = WebVideoPlaylist.Item.playableURL(entry.resource) {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    HapticsManager.success()
                    AppAccessibility.announce(ToolText.text("copied"))
                } label: {
                    Label(ToolText.text("copy") + " M3U", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("media.history.copy-m3u")
            }
            Button { onOpen(entry) } label: {
                Label(AppLocalization.string("web_video_history_open_original"), systemImage: "safari")
            }
            Button(role: .destructive) { history.delete(entry.id) } label: {
                Label(AppLocalization.string("delete"), systemImage: "trash")
            }
        }
        .swipeActions {
            Button(role: .destructive) { history.delete(entry.id) } label: {
                Label(AppLocalization.string("delete"), systemImage: "trash")
            }
        }
    }

    private func clock(_ value: Double) -> String {
        let seconds = Int(max(0, min(value.isFinite ? value : 0, 35_999_999)))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct WebVideoHistoryPlayer: ViewModifier {
    @Binding var selected: WebVideoHistoryEntry?
    let onOpen: (WebVideoHistoryEntry) -> Void
    @State private var replayAction: WebVideoHistoryAction?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $selected, onDismiss: finishReplay) { entry in
            WebVideoHistoryReplay(entry: entry, onDismissAction: { replayAction = $0 })
        }
    }

    private func finishReplay() {
        guard let action = replayAction else { return }
        replayAction = nil
        switch action {
        case .open(let entry): onOpen(entry)
        case .play(let entry): selected = entry
        }
    }
}

struct WebVideoHistoryReplay: View {
    let entry: WebVideoHistoryEntry
    var close: (() -> Void)?
    var onDismissAction: ((WebVideoHistoryAction) -> Void)?
    // This view reads the existing cookie store. It never reloads a page or
    // persists cookies in the history database.
    @State private var browser: WKWebView?

    var body: some View {
        Group {
            if let browser {
                let resource = entry.resource
                WebResourceMediaPlayerView(resource: resource, pageURL: entry.referrer ?? entry.sourcePage, sourceWebView: browser,
                    assetProvider: { await WebResourceMediaService.asset(for: resource, webView: browser, cacheForPlayback: true) },
                    downloadAction: { try? await WebResourceDownloadService.shared.download(resource,
                        pageURL: entry.referrer ?? entry.sourcePage, webView: browser) },
                    souloStartAt: entry.resumePosition, historyEntry: entry, historyClose: close,
                    historyDismissAction: onDismissAction)
            } else {
                VideoBufferingIndicator(identifier: "media.web.preparing")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .compatiblePresentationBackground(Color.black)
        .onAppear {
            guard browser == nil else { return }
            let config = WKWebViewConfiguration()
            config.websiteDataStore = UserDefaults.standard.bool(forKey: "is_incognito") ? .nonPersistent() : .default()
            browser = WKWebView(frame: .zero, configuration: config)
        }
    }
}

struct WebVideoHistoryRecovery {
    let entry: WebVideoHistoryEntry
    var onDismissAction: ((WebVideoHistoryAction) -> Void)?
    var onStartupFailure: ((URL) -> Void)?
    var onSourcePreparationFinished: (() -> Void)?
    var retry: (() -> Void)?
    var isRefreshing = false
    var isRetrying = false
}

struct WebVideoHistorySourceRequest {
    static let notification = Notification.Name("soulo.openVideoHistorySource")
    static let revealPage = Notification.Name("soulo.revealVideoSourcePage")
    enum Destination {
        case history(WebVideoHistoryEntry)
        case page(URL)
    }
    let destination: Destination
    let sceneSessionIdentifier: String

    @MainActor static func afterClosing(_ destination: Destination, in window: UIWindow, close: () -> Void) {
        guard let scene = window.windowScene else { return }
        let request = Self(destination: destination, sceneSessionIdentifier: scene.session.persistentIdentifier)
        let host = SharedVideoFullscreenHost.current(in: window)
        close()
        let send: () -> Void = {
            Task { @MainActor [weak scene] in
                if let scene { await VideoOrientation.waitForRestoration(in: scene) }
                NotificationCenter.default.post(name: Self.notification, object: request)
            }
        }
        if let host { host.afterDismissal(send) } else { send() }
    }

    @MainActor func open(searchVM: SearchViewModel, tabManager: TabManager) {
        switch destination {
        case .history(let entry):
            Self.open(entry, searchVM: searchVM, tabManager: tabManager)
        case .page(let page):
            guard let url = WebVideoHistoryEntry.webURL(page) else { return }
            // The player can be presented above a library, inspector or
            // episode sheet. Dismiss the source tab's covers before switching.
            NotificationCenter.default.post(name: Self.revealPage, object: nil, userInfo: ["owner": searchVM])
            // Match the full URL, including the fragment on single-page sites.
            // A tab that has navigated elsewhere should keep its current page.
            func matches(_ tab: BrowserTab) -> Bool {
                (tab.webViewModel.currentURL ?? tab.suspendedURL) == url
            }
            if let tab = tabManager.activeTab.flatMap({ matches($0) ? $0 : nil }) ?? tabManager.tabs.first(where: matches) {
                tabManager.switchToTab(id: tab.id)
            } else {
                tabManager.createTab()
                tabManager.setDesktopModeForCurrentNavigation(WebCompatibilityService.requiresDesktopMode(for: url))
                tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID)
            }
            searchVM.isSearching = true
        }
    }

    @MainActor static func open(_ entry: WebVideoHistoryEntry, searchVM: SearchViewModel, tabManager: TabManager) {
        guard let url = WebVideoHistoryEntry.webURL(entry.sourcePage) else { return }
        WebVideoHistory.shared.requestRefresh(for: entry)
        tabManager.createTab()
        tabManager.setDesktopModeForCurrentNavigation(WebCompatibilityService.requiresDesktopMode(for: url))
        tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID,
                                            cachePolicy: .reloadIgnoringLocalCacheData)
        searchVM.isSearching = true
    }
}

enum WebVideoHistoryAction {
    case play(WebVideoHistoryEntry)
    case open(WebVideoHistoryEntry)

    @MainActor func performAfterClosing(in window: UIWindow, close: () -> Void) {
        switch self {
        case .open(let entry):
            WebVideoHistorySourceRequest.afterClosing(.history(entry), in: window, close: close)
        case .play(let entry):
            close()
            Task { @MainActor [weak window] in
                // Present the next player only once the outgoing host and its source cover have closed.
                for _ in 0..<120 {
                    guard let window, let scene = window.windowScene else { return }
                    if SharedVideoFullscreenHost.current(in: window) == nil {
                        await VideoOrientation.waitForRestoration(in: scene)
                        if SharedVideoFullscreenHost.current(in: window) == nil,
                           let controller = VideoOrientation.topController(in: window),
                           controller.viewIfLoaded?.window === window, !controller.isBeingPresented,
                           !controller.isBeingDismissed, controller.transitionCoordinator == nil {
                            Self.presentReplay(entry, from: controller)
                            return
                        }
                    }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
            }
        }
    }

    @MainActor private static func presentReplay(_ entry: WebVideoHistoryEntry, from presenter: UIViewController) {
        let replay = UIHostingController(rootView: AnyView(EmptyView()))
        replay.rootView = AnyView(WebVideoHistoryReplay(entry: entry, close: { [weak replay] in
            replay?.dismiss(animated: false)
        }))
        replay.modalPresentationStyle = .fullScreen
        presenter.present(replay, animated: false)
    }
}
