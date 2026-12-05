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
        } else {
            NavigationStack {
                destination
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button(ToolText.text("done")) { dismiss() } }
                    }
            }
        }
    }
    @ViewBuilder private var destination: some View {
        switch action {
        case .wallpaper: WallpaperSettingsView()
        case .bookmarks: LibraryView(destination: .bookmarks, searchVM: searchVM)
        case .history: LibraryView(destination: .history, searchVM: searchVM)
        case .playbackHistory: LibraryView(destination: .playbackHistory, searchVM: searchVM)
        case .downloads: LibraryView(destination: .downloads, searchVM: searchVM)
        case .files: LibraryView(destination: .files, searchVM: searchVM)
        case .platforms: PlatformManagementView()
        case .extensions:
            ExtensionCenterView(onOpenInBrowser: { url in
                tabManager.openURLFromBrowserControls(url, searchID: searchVM.searchID, inNewTab: true)
                searchVM.isSearching = true
                dismiss()
            })
        case .language: LanguageSettingsView()
        case .webAppearance: WebAppearanceSettingsView()
        case .appearance:
            AppAppearanceSettingsView()
                .navigationTitle(action.title)
                .navigationBarTitleDisplayMode(.inline)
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
}
