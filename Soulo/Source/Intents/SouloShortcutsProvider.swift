import AppIntents

struct SouloShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SouloSearchIntent(), phrases: ["Search with \(.applicationName)"], shortTitle: "intent_search_title", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenSouloIntent(), phrases: ["Open \(.applicationName)"], shortTitle: "intent_open_soulo_title", systemImageName: "safari")
        AppShortcut(intent: OpenWebPageInSouloIntent(), phrases: ["Open a webpage in \(.applicationName)"], shortTitle: "intent_open_webpage_title", systemImageName: "link")
        AppShortcut(intent: NewPrivateSearchIntent(), phrases: ["Private search with \(.applicationName)"], shortTitle: "intent_private_search_title", systemImageName: "eye.slash")
        AppShortcut(intent: PasteAndSearchSouloIntent(), phrases: ["Paste and search with \(.applicationName)"], shortTitle: "intent_paste_search_title", systemImageName: "doc.on.clipboard")
        AppShortcut(intent: SouloPlaybackHistoryIntent(), phrases: ["Open \(.applicationName) playback history"], shortTitle: "web_video_history", systemImageName: "play.rectangle")
        AppShortcut(intent: SouloPlayLastIntent(), phrases: ["Resume the last video in \(.applicationName)"], shortTitle: LocalizedStringResource("Continue playing", table: "FeatureImprovements"), systemImageName: "play.circle")
        AppShortcut(intent: OpenSouloDownloadsIntent(), phrases: ["Open \(.applicationName) downloads"], shortTitle: "intent_open_downloads_title", systemImageName: "arrow.down.circle")
        AppShortcut(intent: OpenSavedWebPageIntent(), phrases: ["Open a saved webpage in \(.applicationName)"], shortTitle: "bookmarks", systemImageName: "bookmark")
        AppShortcut(intent: SaveWebPageIntent(), phrases: ["Save this webpage in \(.applicationName)"], shortTitle: LocalizedStringResource("Save webpage", table: "FeatureImprovements"), systemImageName: "bookmark.fill")
    }
}
