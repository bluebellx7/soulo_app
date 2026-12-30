import Foundation
import Combine
import UIKit

struct CloudSettingsPayload: Codable {
    let version: Int
    let modifiedAt: Date
    let propertyList: Data
    let missingKeys: [String]
}

enum CloudSettingsPayloadCodec {
    static func encode(
        defaults: UserDefaults,
        keys: [String],
        date: Date = Date()
    ) throws -> Data {
        var values: [String: Any] = [:]
        var missingKeys: [String] = []

        for key in keys {
            if let value = defaults.object(forKey: key) {
                values[key] = value
            } else {
                missingKeys.append(key)
            }
        }

        let propertyList = try PropertyListSerialization.data(
            fromPropertyList: values,
            format: .binary,
            options: 0
        )
        return try JSONEncoder().encode(
            CloudSettingsPayload(
                version: 2,
                modifiedAt: date,
                propertyList: propertyList,
                missingKeys: missingKeys
            )
        )
    }

    @discardableResult
    static func apply(
        _ data: Data,
        defaults: UserDefaults,
        allowedKeys: Set<String>
    ) throws -> CloudSettingsPayload {
        let payload = try JSONDecoder().decode(CloudSettingsPayload.self, from: data)
        guard payload.version == 2 else {
            throw CocoaError(.coderReadCorrupt)
        }

        guard let values = try PropertyListSerialization.propertyList(
            from: payload.propertyList,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }

        for (key, value) in values where allowedKeys.contains(key) {
            defaults.set(value, forKey: key)
        }
        // Legacy absence does not prove an intentional deletion. Never let a
        // newly installed or older device use missingKeys to erase local data.
        return payload
    }
}

@MainActor
protocol CloudSettingsStore: AnyObject {
    var dictionaryRepresentation: [String: Any] { get }
    func set(_ data: Data, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

@MainActor
final class UbiquitousCloudSettingsStore: CloudSettingsStore {
    private lazy var store = NSUbiquitousKeyValueStore.default
    var dictionaryRepresentation: [String: Any] { store.dictionaryRepresentation }
    func set(_ data: Data, forKey key: String) { store.set(data, forKey: key) }
    func synchronize() -> Bool { store.synchronize() }
}

@MainActor
final class CloudSyncService: NSObject, ObservableObject {
    struct ResetScope: OptionSet {
        let rawValue: Int

        static let app = Self(rawValue: 1 << 0)
        static let platforms = Self(rawValue: 1 << 1)
        static let all: Self = [.app, .platforms]
    }

    static let shared = CloudSyncService()
    static let journalPrefix = "soulo_settings_v3."
    static let legacyPayloadKey = "soulo_settings_payload_v2"
    private static let localJournalKey = "soulo.settings.local.journal.v3"
    // Local only. A partial KVS download must not roll preferences back to
    // a previous device's settings. Never include this cache in a cloud upload.
    private static let acceptedPreferencesKey = "soulo.settings.acceptedPreferences.v3"
    private static let localSnapshotKey = "soulo.settings.local.snapshot.v3"
    private let defaults: UserDefaults
    private let accountMonitor: CloudDataSync?
    private let store: any CloudSettingsStore
    private let backups: CloudSettingsBackupStore
    private let writerID: String
    private let reload: (() -> Void)?
    private let now: () -> Date
    private var defaultsObserver: NSObjectProtocol?
    private var remoteObserver: NSObjectProtocol?
    private var localCheckScheduled = false
    private var pendingUpload: DispatchWorkItem?
    private var uploadGeneration = 0
    private var isApplyingRemote = false
    private var lastObserved: CloudSettingsSyncEngine.Values = [:]
    private var journal: CloudSettingsJournal?
    private(set) var isStarted = false
    @Published private(set) var hasSyncIssue = false
    @Published private(set) var backupRevision = 0

    // New toolbar preferences are carried separately from the original v3 keys.
    // Older versions validate every key in records and would reject the whole journal.
    static let videoPreferenceKeys = [
        BrowserToolbarConfigurationService.automaticVideoKey,
        BrowserToolbarConfigurationService.automaticMiniKey
    ]
    static let toolbarPreferenceKeys = videoPreferenceKeys + [
        QuickLinkAppearance.iconSizeKey, QuickLinkAppearance.showsNamesKey,
        BrowserToolbarConfigurationService.moreLayoutKey,
        BrowserToolbarConfigurationService.moreExtraActionsKey
    ]

    /// Intentionally excludes history, bookmarks, cache, cookies, downloads,
    /// private-browsing state, tab state, wallpaper images, and usage statistics.
    static let syncedKeys: [String] = [
        "appearance",
        "theme_color",
        "app_language",
        "dynamic_theme",
        "home_title",
        "home_subtitle",
        HomePageElement.bookmarksKey,
        HomePageElement.wrapQuickLinksKey,
        "show_group_picker_on_home", // Keep older backups and synced clients readable.
        HomePageElement.recentSearchesKey,
        "auto_hide_platform_bar", "show_top_tab_bar",
        PlatformBarPreferences.homeQuickSearchKey,
        PlatformBarPreferences.neverHideHostsKey,
        BrowserInitialPreferences.restoreLastPageKey,
        BrowserInitialPreferences.newTabsUseHomeKey,
        BrowserLinkOpeningMode.preferenceKey,
        "extend_page_background", "page_background_gradient", "freeze_page_background_on_scroll",
        "web_follows_app_color_scheme",
        "web_warm_color_shift",
        "web_force_dark_pages",
        "web_reduce_page_motion",
        "web_underline_links",
        "browser_shake_action",
        "browser_shake_intensity",
        BrowserShakeDirection.preferenceKey,
        BrowserSwipePreferences.enabledKey,
        BrowserSwipePreferences.rightKey,
        BrowserSwipePreferences.leftKey,
        BrowserSwipePreferences.menuKey,
        BrowserSwipePreferences.noHistoryKey,
        BrowserSwipePreferences.executionKey,
        BrowserSwipePreferences.addressUpKey, AddressSwipeSlot.left.key, AddressSwipeSlot.right.key,
        BrowserPullAction.preferenceKey,
        AppFeedbackPreferences.hapticsKey,
        AppFeedbackPreferences.soundKey,
        WebsiteZoomStore.enabledKey,
        WebsiteZoomStore.sitesKey,
        BrowserToolbarConfigurationService.actionsKey,
        BrowserToolbarConfigurationService.moreActionsKey,
        BrowserToolbarConfigurationService.leadingActionKey,
        PlatformBarPreferences.visibilityKey,
        HomeToolbarConfigurationService.storageKey,
        HomeToolbarConfigurationService.backgroundKey,
        HomeToolbarConfigurationService.layoutKey,
        GroupDefaultSearchService.storageKey,
        BrowserToolbarConfigurationService.addressActionKey,
        "ad_block_enabled",
        LiveActivityService.enabledKey,
        VideoScreenAwakeService.preferenceKey,
        VideoPlaybackPreferences.showsToolsKey,
        BrowserImagePolicy.preferenceKey,
        VideoPlaybackPreferences.preloadKey,
        VideoPlaybackPreferences.holdSpeedKey,
        VideoPlaybackPreferences.showsEpisodeDockKey,
        VideoPlaybackPreferences.takesOverWebPlayersKey,
        VideoPlaybackPreferences.showsWebDownloadControlsKey,
        "privacy_https_upgrade_enabled",
        ClipboardPromptPreference.enabledKey,
        "privacy_strip_tracking_parameters",
        "privacy_gpc_enabled",
        "privacy_cookie_banner_enabled",
        BrowsingHistoryExitPolicy.preferenceKey,
        "privacy_https_upgrade_excluded_hosts",
        "soulo_privacy_disabled_hosts",
        "soulo_ad_block_allowlisted_hosts",
        "soulo_ad_block_subscriptions",
        "soulo_external_navigation_blocked_hosts",
        "soulo_external_navigation_suppress_prompts",
        ExternalNavigationService.promptEnabledKey,
        "wallpaper_source",
        "wallpaper_gradient_id",
        "wallpaper_solid_color", "wallpaper_image_overlay", "wallpaper_image_overlay_amount", "wallpaper_image_blur", "wallpaper_image_blur_amount",
        "wallpaper_grain_amount",
        "wallpaper_gradient_id_light", "wallpaper_gradient_id_dark",
        "wallpaper_solid_color_light", "wallpaper_solid_color_dark",
        "wallpaper_topic",
        BrowserInitialPreferences.wallpaperVibeTagsKey,
        BrowserInitialPreferences.wallpaperVibeTagsEditedKey,
        "wallpaper_refresh_interval",
        "wallpaper_auto_random_sources",
        "wallpaper_auto_sources",
        "wallpaper_auto_random_topics",
        "wallpaper_only_favorites",
        "last_selected_region",
        "last_selected_group_id",
        "platform_config",
        "custom_groups",
        "region_name_overrides", WebTranslationRules.storageKey
    ] + toolbarPreferenceKeys + SiteOptimizationRules.all.map(\.preferenceKey)

    // Preferences that are intentionally local and excluded from portable backups.
    private static let devicePreferenceKeys = [
        HomePageElement.recentSearchesEditKey,
        BookmarkCloudSyncService.enabledKey,
        WebExtensionStoreInstallService.automaticUpdatesKey,
        AppConstants.StorageKeys.browserToolbarHidden,
        BrowserToolbarConfigurationService.sizeKey,
        AppConstants.StorageKeys.isIncognito, AppQuickAction.orderKey, BrowserDomainNavigationPolicy.preferenceKey,
        VideoPlaybackPreferences.skipsHLSAdsKey, LibrarySection.orderKey, WebVideoHistoryPresentation.recordsInlineKey,
        "tab_overview_grouped", "platform_management_layout", "home_recent_searches_collapsed", "files.gridView",
        "fav_section_collapsed", "wallpaper_collapsed_sections", "web_episode_dock_edge", "web_episode_dock_fraction",
        "web_episodes_descending", "web_translation_apple_target", "web_translation_google_target", "wifi.requiresPairing",
        WebTranslationRules.googlePermissionKey,
        "reader.chineseDisplay", "reader.continuous", "reader.font", "reader.fontSize", "reader.lineHeight", "reader.theme"
    ]
    private static let platformPreferenceKeys: Set<String> = [
        "platform_config", "custom_groups", "region_name_overrides",
        "last_selected_region", "last_selected_group_id", GroupDefaultSearchService.storageKey
    ]

    init(defaults: UserDefaults = .standard,
         store: (any CloudSettingsStore)? = nil,
         accountMonitor: CloudDataSync? = nil,
         backups: CloudSettingsBackupStore? = nil,
         writerID: String? = nil, now: @escaping () -> Date = Date.init,
         reload: (() -> Void)? = nil) {
        self.defaults = defaults
        self.accountMonitor = accountMonitor ?? (store == nil && defaults === UserDefaults.standard ? .shared : nil)
        self.store = store ?? UbiquitousCloudSettingsStore()
        self.backups = backups ?? CloudSettingsBackupStore()
        self.now = now
        self.reload = reload
        // Backups may clone UserDefaults onto another device. Include the
        // device's vendor identifier so two installations never share a writer.
        let identityKey = "soulo.settings.installation.id"
        let installation = defaults.string(forKey: identityKey) ?? UUID().uuidString
        defaults.set(installation, forKey: identityKey)
        self.writerID = writerID ?? installation + "." + (UIDevice.current.identifierForVendor?.uuidString ?? "local")
        super.init()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isStarted, !self.isApplyingRemote, !self.localCheckScheduled else { return }
                self.localCheckScheduled = true
                Task { @MainActor [weak self] in
                    self?.localCheckScheduled = false
                    self?.processLocalChanges()
                }
            }
        }
        // Starting later avoids re-entering ThemeManager during singleton init.
    }

    private var isEnabled: Bool { defaults.bool(forKey: AppConstants.StorageKeys.iCloudSyncEnabled) }

    func startIfEnabled() {
        guard isEnabled, !isStarted, accountMonitor?.verifyAccount() != false else { return }
        BrowserStartupTrace.mark("cloud_sync_start")
        defer { BrowserStartupTrace.mark("cloud_sync_end") }
        do {
            lastObserved = CloudSettingsSyncEngine.snapshot(defaults)
            try backups.save(lastObserved, initial: true, date: now())
            let edit = defaults.dictionary(forKey: HomePageElement.recentSearchesEditKey)
            let searchEdit = try CloudSettingsSyncEngine.homeSearchEdit(edit, matching: lastObserved)
            var next: CloudSettingsJournal
            let data = defaults.data(forKey: Self.localJournalKey)
            let stored = try data.map { try JSONDecoder().decode(CloudSettingsJournal.self, from: $0) }
            if let data, let stored, stored.writerID == writerID {
                next = try CloudSettingsSyncEngine.decodeJournal(data, expectedWriter: writerID)
                if let snapshot = defaults.data(forKey: Self.localSnapshotKey) {
                    var before = try CloudSettingsSyncEngine.values(snapshot)
                    if stored.toolbarRecords == nil {
                        // These switches used to be device-only. On first upgrade their
                        // mere presence isn't evidence of an edit made today.
                        let existing = lastObserved.filter { Self.videoPreferenceKeys.contains($0.key) && before[$0.key] == nil }
                        let baseline = try CloudSettingsSyncEngine.seed(existing, writerID: writerID, date: now())
                        next.records.merge(baseline.records) { prior, _ in prior }
                        before.merge(existing) { prior, _ in prior }
                    }
                    if try CloudSettingsSyncEngine.recordEdits(from: before, to: lastObserved, in: &next,
                            date: now(), homeSearchEditedAt: searchEdit?.modifiedAt) {
                        try backups.saveDaily(before, date: now())
                    }
                }
            } else {
                next = try CloudSettingsSyncEngine.seed(lastObserved, writerID: writerID, date: now())
            }
            let searchKey = "setting." + HomePageElement.recentSearchesKey
            let previous = next.records[searchKey]
            let previousValue = try previous?.value.flatMap { try CloudSettingsSyncEngine.values($0)["value"] as? Bool }
            if let searchEdit, previous?.isExplicit != true || (previous?.modifiedAt ?? .distantPast) < searchEdit.modifiedAt {
                next.records[searchKey] = searchEdit
            } else if edit == nil, lastObserved[HomePageElement.recentSearchesKey] as? Bool == false,
                      previous?.isExplicit != true || previousValue == true {
                // Pre-upgrade opt-out with no edit history. Protect it once,
                // locally, without publishing a fabricated change to peers.
                defaults.set(["protectedSince": now()], forKey: HomePageElement.recentSearchesEditKey)
            }
            journal = next
            try backups.saveDaily(lastObserved, date: now())
            try persistJournal()
            isStarted = true
            remoteObserver = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
                Task { @MainActor in
                    guard let self, self.isEnabled, self.isStarted else { return }
                    self.handleCloudChange(reason: reason)
                }
            }
            store.synchronize()
            processRemoteChanges()
            scheduleUpload()
            backupRevision += 1
        } catch { hasSyncIssue = true }
    }

    func setEnabled(_ enabled: Bool) {
        if isEnabled != enabled { defaults.set(enabled, forKey: AppConstants.StorageKeys.iCloudSyncEnabled) }
        if enabled { accountMonitor?.didEnableSync(); startIfEnabled() }
        else {
            cancelUpload()
            isStarted = false
            if let remoteObserver { NotificationCenter.default.removeObserver(remoteObserver) }
            remoteObserver = nil
        }
    }

    func handleCloudChange(reason: Int?) {
        guard isEnabled, isStarted else { return }
        if reason == NSUbiquitousKeyValueStoreAccountChange {
            cancelUpload()
            accountMonitor?.identityDidChange()
            if !isEnabled { setEnabled(false) }
        } else if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
            hasSyncIssue = true
        } else { processRemoteChanges() }
    }

    /// Diff against the last applied snapshot, not a complete fresh payload.
    /// Defaults notifications for downloads, usage counts and remote reloads do
    /// not become user edits and cannot re-publish another device's data.
    func processLocalChanges() {
        guard isEnabled, isStarted, !isApplyingRemote, var journal else { return }
        let current = CloudSettingsSyncEngine.snapshot(defaults)
        // Most notifications concern unrelated usage counters or cloud state.
        // Avoid decoding every search platform for an identical property list.
        guard !(current as NSDictionary).isEqual(to: lastObserved) else { return }
        do {
            guard try CloudSettingsSyncEngine.recordEdits(from: lastObserved, to: current, in: &journal, date: now()) else {
                lastObserved = current
                return
            }
            try backups.saveDaily(lastObserved, date: now())
            self.journal = journal
            lastObserved = current
            try persistJournal()
            backupRevision += 1
            scheduleUpload()
        } catch { hasSyncIssue = true }
    }

    func processRemoteChanges() {
        guard isEnabled, isStarted, !isApplyingRemote, accountMonitor?.verifyAccount() != false else { return }
        processLocalChanges()
        let local = CloudSettingsSyncEngine.snapshot(defaults)
        guard (local as NSDictionary).isEqual(to: lastObserved) || CloudSettingsSyncEngine.equal(lastObserved, local),
              let journal else { return }
        do {
            var own = journal
            var journals: [CloudSettingsJournal] = []
            if let data = defaults.data(forKey: Self.acceptedPreferencesKey) {
                let cached = try PropertyListDecoder().decode([String: Data].self, from: data)
                for (writer, bytes) in cached where writer != writerID {
                    journals.append(try CloudSettingsSyncEngine.decodeJournal(bytes, expectedWriter: writer))
                }
            }
            let cloud = store.dictionaryRepresentation
            if let data = cloud[Self.legacyPayloadKey] as? Data {
                let payload = try JSONDecoder().decode(CloudSettingsPayload.self, from: data)
                guard payload.version == 2 else { throw CocoaError(.coderReadCorrupt) }
                let legacy = try CloudSettingsSyncEngine.values(payload.propertyList)
                    .filter { Self.syncedKeys.contains($0.key) }
                // Old snapshots are import baselines only. Their missingKeys
                // cannot delete anything, and they never outrank explicit v3 edits.
                journals.append(try CloudSettingsSyncEngine.seed(legacy, writerID: "legacy", date: payload.modifiedAt))
            }
            for (key, value) in cloud where key.hasPrefix(Self.journalPrefix) {
                guard let data = value as? Data else { throw CocoaError(.coderReadCorrupt) }
                let peer = try CloudSettingsSyncEngine.decodeJournal(data, expectedWriter: String(key.dropFirst(Self.journalPrefix.count)))
                if peer.writerID == writerID {
                    own = try CloudSettingsSyncEngine.reconcileWriter(own, with: peer)
                } else {
                    journals.append(peer)
                }
            }
            journals.append(own)
            let edit = defaults.dictionary(forKey: HomePageElement.recentSearchesEditKey)
            var accepted: [CloudSettingsJournal] = []
            var merged = try CloudSettingsSyncEngine.merged(journals, onto: local,
                rememberPreferences: { accepted = $0 }, homeSearchHiddenSince: edit?["protectedSince"] as? Date)
            var remote: [String: Data] = [:]
            for peer in accepted where peer.writerID != writerID {
                remote[peer.writerID] = try CloudSettingsSyncEngine.encodeJournal(peer)
            }
            let cached = try PropertyListEncoder().encode(remote)
            // The settings journal and photo files arrive independently. Do not
            // activate an empty source while its image is still on another device.
            if defaults === UserDefaults.standard, reload == nil {
                if merged["wallpaper_source"] as? String == WallpaperSource.photo.rawValue {
                    let manager = WallpaperManager.shared
                    if !FileManager.default.fileExists(atPath: manager.customPhotoFile(for: manager.displayAppearance).path) {
                        merged["wallpaper_source"] = local["wallpaper_source"]
                    }
                }
                if merged["wallpaper_only_favorites"] as? Bool == true, WallpaperManager.shared.favorites.isEmpty {
                    merged["wallpaper_only_favorites"] = local["wallpaper_only_favorites"]
                }
            }
            let changed = !CloudSettingsSyncEngine.equal(local, merged)
            if changed { try backups.saveDaily(local, date: now()) }
            if own.records != journal.records || own.platformAliases != journal.platformAliases {
                self.journal = own
                try persistJournal()
            }
            if defaults.data(forKey: Self.acceptedPreferencesKey) != cached {
                defaults.set(cached, forKey: Self.acceptedPreferencesKey)
            }
            guard changed else { return }
            isApplyingRemote = true
            defer { isApplyingRemote = false }
            // A peer's journal may be missing at the next launch. Remember its
            // winning opt-out locally, without re-publishing it as our own edit.
            let preference = HomePageElement.recentSearchesKey
            if local[preference] as? Bool == true, merged[preference] as? Bool != true,
               let hiddenAt = journals.compactMap({ $0.records["setting." + preference] })
                    .filter(\.isExplicit).map(\.modifiedAt).max() {
                defaults.set(["protectedSince": hiddenAt], forKey: HomePageElement.recentSearchesEditKey)
            }
            CloudSettingsSyncEngine.write(merged, to: defaults)
            if let reload { reload() } else { reloadRuntimeSettings() }
            lastObserved = CloudSettingsSyncEngine.snapshot(defaults)
            try persistJournal()
            backupRevision += 1
        } catch { hasSyncIssue = true }
    }

    func stopForAccountChange() {
        setEnabled(false)
        journal = nil
        defaults.removeObject(forKey: Self.localJournalKey)
        defaults.removeObject(forKey: Self.localSnapshotKey)
        defaults.removeObject(forKey: Self.acceptedPreferencesKey)
    }

    func refresh() {
        guard isEnabled, accountMonitor?.verifyAccount() != false else { return }
        if !isStarted {
            startIfEnabled() // Already downloads, reconciles and schedules the first upload.
            return
        }
        store.synchronize()
        processRemoteChanges()
        if isStarted {
            do {
                try backups.saveDaily(lastObserved, date: now())
                backupRevision += 1
            } catch { hasSyncIssue = true }
        }
        flushUpload()
    }

    func listBackups() throws -> [CloudSettingsBackup] { try backups.listRetainedBackups() }

    func exportBackup(_ backup: CloudSettingsBackup) throws -> Data { try backups.exportData(for: backup) }

    @discardableResult func importBackup(_ data: Data) throws -> CloudSettingsBackup {
        let backup = try backups.importData(data, preserving: CloudSettingsSyncEngine.snapshot(defaults), date: now())
        backupRevision += 1
        return backup
    }

    func deleteBackup(_ backup: CloudSettingsBackup) throws {
        try backups.delete(backup)
        backupRevision += 1
    }

    func clearBackups() throws {
        defer { backupRevision += 1 }
        try backups.deleteAll()
    }

    func clearManualBackups() throws {
        defer { backupRevision += 1 }
        try backups.deleteManualBackups()
    }

    func saveBackup() throws {
        try backups.save(CloudSettingsSyncEngine.snapshot(defaults), manual: true, date: now())
        backupRevision += 1
    }

    func restoreBackup(_ backup: CloudSettingsBackup) throws {
        let restored = try backups.values(for: backup)
        let local = CloudSettingsSyncEngine.snapshot(defaults)
        try backups.save(local, date: now())
        var next: CloudSettingsJournal
        if let journal { next = journal }
        else { next = try CloudSettingsSyncEngine.seed(local, writerID: writerID, date: now()) }
        _ = try CloudSettingsSyncEngine.recordEdits(from: local, to: restored, in: &next, date: now())
        let data = try CloudSettingsSyncEngine.encodeJournal(next)
        setEnabled(false)
        defaults.set(false, forKey: AppConstants.StorageKeys.iCloudSyncEnabled)
        defaults.set(data, forKey: Self.localJournalKey)
        journal = next
        isApplyingRemote = true
        defer { isApplyingRemote = false }
        let subscriptionsBefore = defaults.data(forKey: "soulo_ad_block_subscriptions")
        defaults.removeObject(forKey: HomePageElement.recentSearchesEditKey)
        CloudSettingsSyncEngine.write(restored, to: defaults)
        if let reload { reload() }
        else { reloadRuntimeSettings(reloadSubscriptionRules: subscriptionsBefore != defaults.data(forKey: "soulo_ad_block_subscriptions")) }
        lastObserved = CloudSettingsSyncEngine.snapshot(defaults)
        try persistJournal()
        backupRevision += 1
        hasSyncIssue = false
    }

    func resetSettings(scope: ResetScope = .all) async throws {
        guard !scope.isEmpty else { return }
        let local = CloudSettingsSyncEngine.snapshot(defaults)
        try backups.save(local, manual: true, date: now())
        backupRevision += 1
        if scope.contains(.app), reload == nil {
            if UIApplication.shared.alternateIconName != nil {
                try await UIApplication.shared.setAlternateIconName(nil)
            }
            let customization = CustomizationLibrary.shared
            for module in [CustomizationModule.home, .newTab] where customization.layouts[module] != nil {
                try customization.restore(module, preservingDraft: true)
            }
            if let extensions = BrowserExtensionService.existingShared, let id = extensions.newTabExtensionID {
                extensions.setNewTabExtension(id, enabled: false)
            }
        }

        setEnabled(false)
        if scope.contains(.app), reload == nil {
            BookmarkCloudSyncService.shared.setEnabled(false)
            CloudDataSync.shared.disableAll()
        }
        isApplyingRemote = true
        defer { isApplyingRemote = false }

        // Discard the local sync baseline. A future opt-in can fetch the cloud
        // settings again without uploading the reset as a series of deletions.
        journal = nil
        defaults.removeObject(forKey: Self.localJournalKey)
        defaults.removeObject(forKey: Self.localSnapshotKey)
        defaults.removeObject(forKey: Self.acceptedPreferencesKey)
        if scope.contains(.app) {
            for key in Self.devicePreferenceKeys { defaults.removeObject(forKey: key) }
            for key in Self.syncedKeys where !Self.platformPreferenceKeys.contains(key) {
                defaults.removeObject(forKey: key)
            }
        }
        if scope.contains(.platforms) {
            for key in Self.platformPreferenceKeys { defaults.removeObject(forKey: key) }
        }
        if let reload { reload() }
        else if scope.contains(.app) {
            LanguageManager.shared.setLanguage(AppConstants.preferredLanguageCode())
            reloadRuntimeSettings()
            VideoScreenAwakeService.shared.reloadUserPreference()
            AppQuickActionService.shared.configureShortcuts()
        } else {
            PlatformDataStore.shared.reloadFromDefaults()
            GroupDefaultSearchService.shared.reloadFromDefaults()
        }
        lastObserved = CloudSettingsSyncEngine.snapshot(defaults)
        hasSyncIssue = false
    }

    private func persistJournal() throws {
        if let journal { defaults.set(try CloudSettingsSyncEngine.encodeJournal(journal), forKey: Self.localJournalKey) }
        defaults.set(try CloudSettingsSyncEngine.propertyList(lastObserved), forKey: Self.localSnapshotKey)
    }

    private func cancelUpload() {
        uploadGeneration += 1
        pendingUpload?.cancel()
        pendingUpload = nil
    }

    private func scheduleUpload() {
        cancelUpload()
        let generation = uploadGeneration
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.uploadGeneration == generation else { return }
                self.flushUpload()
            }
        }
        pendingUpload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    func flushBeforeBackground() {
        guard isEnabled, isStarted else { return }
        processLocalChanges()
        if pendingUpload != nil { flushUpload() }
    }

    func flushUpload() {
        cancelUpload()
        guard isEnabled, isStarted, !isApplyingRemote, let journal, accountMonitor?.verifyAccount() != false else { return }
        do {
            let data = try CloudSettingsSyncEngine.encodeJournal(journal)
            let key = Self.journalPrefix + writerID
            let cloud = store.dictionaryRepresentation
            if let stored = cloud[key] {
                guard let bytes = stored as? Data else { throw CocoaError(.coderReadCorrupt) }
                if bytes == data { return }
                let prior = try CloudSettingsSyncEngine.decodeJournal(bytes, expectedWriter: writerID)
                let combined = try CloudSettingsSyncEngine.reconcileWriter(journal, with: prior)
                guard combined.records == journal.records, combined.platformAliases == journal.platformAliases else {
                    // A newer copy arrived after the last notification. Reconcile
                    // first. A failed reconciliation must leave the cloud intact.
                    processRemoteChanges()
                    if self.journal?.records == combined.records, self.journal?.platformAliases == combined.platformAliases {
                        scheduleUpload()
                    }
                    return
                }
            }
            let total = cloud.filter { $0.key != key }.values.reduce(0) { sum, value in
                sum + ((value as? Data)?.count ?? (try? PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0).count) ?? 0)
            }
            guard total + data.count < 950_000 else { hasSyncIssue = true; return }
            try persistJournal()
            store.set(data, forKey: key)
            hasSyncIssue = !store.synchronize()
        } catch { hasSyncIssue = true }
    }

    private func reloadRuntimeSettings(reloadSubscriptionRules: Bool = true) {
        let appearance = defaults.string(forKey: AppConstants.StorageKeys.appearance) ?? "system"
        ThemeManager.shared.setAppearance(appearance)

        if let language = defaults.string(forKey: AppConstants.StorageKeys.selectedLanguage) {
            let canonicalLanguage = AppConstants.canonicalLanguageCode(language)
            if canonicalLanguage != language {
                defaults.set(canonicalLanguage, forKey: AppConstants.StorageKeys.selectedLanguage)
            }
            LanguageManager.shared.setLanguage(canonicalLanguage)
        }

        WebAppearanceService.shared.refreshFromDefaults()
        PlatformDataStore.shared.reloadFromDefaults()
        WallpaperManager.shared.reloadPreferencesFromDefaults()
        AdBlockSettingsService.shared.reloadFromDefaults()
        PrivacyProtectionService.shared.reloadFromDefaults()
        ExternalNavigationService.shared.reloadFromDefaults()
        if reloadSubscriptionRules { AdBlockSubscriptionService.shared.reloadFromDefaultsInBackground() }
        BrowserToolbarConfigurationService.shared.reloadFromDefaults()
        HomeToolbarConfigurationService.shared.reloadFromDefaults()
        GroupDefaultSearchService.shared.reloadFromDefaults()

        let liveActivityEnabled = defaults.object(forKey: LiveActivityService.enabledKey) as? Bool ?? LiveActivityService.defaultEnabled
        LiveActivityService.shared.setEnabled(liveActivityEnabled)
    }
}
