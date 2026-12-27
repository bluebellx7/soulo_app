import Foundation

/// Prefer the tool-specific wording, then shared app labels, then English.
enum ToolText {
    // Explicit mappings avoid mixing meanings such as book bookmarks and web favorites.
    static let sharedKeys = [
        "files": "library_files_tab", "bookshelf": "library_books_tab",
        "done": "done", "cancel": "cancel", "retry": "retry", "search": "search",
        "share": "share", "delete_files": "delete", "pause": "pause",
        "loading": "loading", "copied": "copied", "web_video_history": "web_video_history",
        "web_video_history_open_original": "web_video_history_open_original",
        "install": "install", "load_error": "load_error", "browser_back": "browser_back",
        "wallpaper_refresh": "wallpaper_refresh"
    ]

    static func text(_ key: String) -> String {
        let language = UserDefaults.standard.string(forKey: "app_language") ?? Locale.preferredLanguages.first ?? "en-US"
        return text(key, language: language)
    }

    static func text(_ key: String, language: String) -> String {
        let selected = LocalizedResourceBundles.selected(language)
        let localized = selected.localizedString(forKey: key, value: key, table: "ReadingTools")
        if localized != key {
            return localized
        }
        if let sharedKey = sharedKeys[key],
           case let localized = selected.localizedString(forKey: sharedKey, value: sharedKey, table: nil), localized != sharedKey {
            return localized
        }
        let english = LocalizedResourceBundles.english
        let fallback = english.localizedString(forKey: key, value: key, table: "ReadingTools")
        guard fallback == key, let sharedKey = sharedKeys[key] else { return fallback }
        return english.localizedString(forKey: sharedKey, value: key, table: nil)
    }
}
