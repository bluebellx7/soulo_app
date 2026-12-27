import SwiftUI

/// Standalone entry pages. Content-dependent readers remain reachable through Files.
struct HomeToolbarDestinationView: View {
    let action: HomeToolbarAction
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var searchVM: SearchViewModel
    var body: some View {
        if action == .settings {
            SettingsView()
        } else if action == .quickLinks {
            QuickLinksManager()
        } else {
            NavigationStack {
                destination
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) { Button(ToolText.text("done")) { dismiss() } }
                    }
            }
        }
    }
    @ViewBuilder private var destination: some View {
        switch action {
        case .wallpaper: WallpaperSettingsView()
        case .bookmarks: library(.bookmarks)
        case .history: library(.history)
        case .playbackHistory: library(.playbackHistory)
        case .downloads: library(.downloads)
        case .files: library(.files)
        case .platforms: PlatformManagementView()
        case .extensions:
            ExtensionCenterView(onOpenInBrowser: { url in
                tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID, inNewTab: true)
                searchVM.isSearching = true
                dismiss()
            })
        case .language: LanguageSettingsView()
        case .webAppearance: WebAppearanceSettingsView()
        case .appearance: AppAppearanceSettingsView()
        case .videoSettings: VideoSettingsView()
        case .gestures: BrowserGestureSettingsView()
        case .websiteZoom: WebsiteZoomSettingsView()
        case .browsingDisplay: BrowsingDisplaySettingsView()
        case .feedbackPreferences: AppFeedbackSettingsView()
        case .browserToolbar: BrowserToolbarSettingsView()
        case .homeToolbar: HomeToolbarSettingsView()
        case .privacy: ProtectionSettingsView(initialPage: .privacy)
        case .adBlock: ProtectionSettingsView()
        case .backups: SettingsBackupsView()
        case .backupList: SettingsBackupListView()
        case .translationPreferences: TranslationPreferencesView()
        case .storage:
            StorageUsageView(onOpenInBrowser: { url in
                tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID, inNewTab: true)
                searchVM.isSearching = true
                dismiss()
            })
        case .quickActions: AppQuickActionSettingsView()
        case .urlSchemes: URLSchemeGuideView()
        case .shake: ShakeActionSettingsView()
        case .wifiTransfer: WiFiTransferView(directory: BookLibrary.directory)
        case .feedback: FeedbackView()
        case .version:
            AppVersionView(version: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") + ")")
        default: EmptyView()
        }
    }

    private func library(_ destination: LibraryDestination) -> some View {
        LibraryView(destination: destination, searchVM: searchVM, bookmarkOpenTarget: .emptyTab,
                    onClose: { [dismiss] in dismiss() })
    }
}
