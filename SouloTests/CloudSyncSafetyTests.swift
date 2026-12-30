import XCTest
@testable import Soulo

@MainActor
private final class TestCloudSettingsStore: CloudSettingsStore {
    var dictionaryRepresentation: [String: Any] = [:]
    var writes: [String] = []
    var synchronizeResult = true
    func set(_ data: Data, forKey key: String) {
        dictionaryRepresentation[key] = data
        writes.append(key)
    }
    func synchronize() -> Bool { synchronizeResult }
}

@MainActor
final class CloudSyncSafetyTests: XCTestCase {
    private var suites: [String] = []
    private var directories: [URL] = []
    private let early = Date(timeIntervalSince1970: 1_000)
    private let later = Date(timeIntervalSince1970: 2_000)

    override func tearDown() {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    private func defaults() -> UserDefaults {
        let suite = "CloudSyncSafety.\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func backupStore() -> CloudSettingsBackupStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("CloudSyncSafety-\(UUID().uuidString)")
        directories.append(url)
        return CloudSettingsBackupStore(directory: url)
    }

    private func service(_ defaults: UserDefaults, cloud: TestCloudSettingsStore,
                         id: String, backups: CloudSettingsBackupStore? = nil) -> CloudSyncService {
        CloudSyncService(defaults: defaults, store: cloud, backups: backups ?? backupStore(),
                         writerID: id, now: { self.later }, reload: {})
    }

    private func platform(_ name: String, id: UUID = UUID()) -> SearchPlatform {
        SearchPlatform(id: id, name: name, iconName: "globe", searchURLTemplate: "https://example.com/?q=%@",
                       homeURL: "https://example.com", region: .international, isBuiltIn: false,
                       isVisible: true, sortOrder: 100, usageCount: 0, isCustom: true)
    }

    private func setPlatforms(_ platforms: [SearchPlatform], in defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(platforms), forKey: "platform_config")
    }

    private func platforms(in defaults: UserDefaults) throws -> [SearchPlatform] {
        try JSONDecoder().decode([SearchPlatform].self, from: XCTUnwrap(defaults.data(forKey: "platform_config")))
    }

    func testResetSettingsBacksUpPreferencesAndKeepsUserDataLocal() async throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        let sync = service(local, cloud: cloud, id: "reset")
        let site = platform("Custom search before reset")
        local.set("Custom title", forKey: "home_title")
        local.set(true, forKey: "show_top_tab_bar")
        local.set(true, forKey: BrowserInitialPreferences.newTabsUseHomeKey)
        local.set(true, forKey: AppConstants.StorageKeys.browserToolbarHidden)
        local.set(true, forKey: WebExtensionStoreInstallService.automaticUpdatesKey)
        local.set(Data([1, 2, 3]), forKey: "wallpaper_favorites")
        try setPlatforms([site], in: local)
        sync.setEnabled(true)
        sync.flushUpload()
        let originalWrites = cloud.writes

        try await sync.resetSettings()

        XCTAssertNil(local.object(forKey: "home_title"))
        XCTAssertNil(local.object(forKey: "show_top_tab_bar"))
        XCTAssertFalse(local.bool(forKey: BrowserInitialPreferences.newTabsUseHomeKey))
        XCTAssertFalse(local.bool(forKey: AppConstants.StorageKeys.browserToolbarHidden))
        XCTAssertFalse(local.bool(forKey: WebExtensionStoreInstallService.automaticUpdatesKey))
        XCTAssertFalse(local.bool(forKey: AppConstants.StorageKeys.iCloudSyncEnabled))
        XCTAssertNil(local.data(forKey: "platform_config"))
        XCTAssertEqual(local.data(forKey: "wallpaper_favorites"), Data([1, 2, 3]))
        XCTAssertEqual(cloud.writes, originalWrites)
        let backup = try XCTUnwrap(sync.listBackups().first(where: { $0.isManual == true }))
        try sync.restoreBackup(backup)
        XCTAssertEqual(local.string(forKey: "home_title"), "Custom title")
        XCTAssertTrue(local.bool(forKey: "show_top_tab_bar"))
        XCTAssertFalse(local.bool(forKey: WebExtensionStoreInstallService.automaticUpdatesKey))
        XCTAssertEqual(try platforms(in: local).map(\.id), [site.id])
    }

    func testFreshInstallBeforeInitialDownloadDoesNotReplaceLegacyOrDeleteOldData() throws {
        let old = defaults(), fresh = defaults(), cloud = TestCloudSettingsStore()
        let site = platform("My custom search")
        try setPlatforms([site], in: old)
        old.set("My title", forKey: "home_title")
        old.set("light", forKey: "appearance")
        let legacy = try CloudSettingsPayloadCodec.encode(defaults: old, keys: CloudSyncService.syncedKeys, date: early)
        fresh.set("Soulo", forKey: "home_title")
        fresh.set("dark", forKey: "appearance")
        let newService = service(fresh, cloud: cloud, id: "new")
        newService.setEnabled(true)
        newService.flushUpload()
        XCTAssertEqual(cloud.writes, [CloudSyncService.journalPrefix + "new"])
        XCTAssertNil(cloud.dictionaryRepresentation[CloudSyncService.legacyPayloadKey])
        // Simulate iCloud's initial download arriving after the fresh-device write.
        cloud.dictionaryRepresentation[CloudSyncService.legacyPayloadKey] = legacy
        newService.processRemoteChanges()
        XCTAssertEqual(fresh.string(forKey: "home_title"), "My title")
        XCTAssertEqual(fresh.string(forKey: "appearance"), "light")
        XCTAssertEqual(try platforms(in: fresh).map(\.id), [site.id])
        let oldService = service(old, cloud: cloud, id: "old")
        oldService.setEnabled(true)
        XCTAssertEqual(old.string(forKey: "home_title"), "My title")
        XCTAssertEqual(try platforms(in: old).map(\.id), [site.id])
        XCTAssertEqual(cloud.dictionaryRepresentation[CloudSyncService.legacyPayloadKey] as? Data, legacy)
    }

    func testResetScopePreservesUnselectedSettingsAndBacksUpPlatforms() async throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        let sync = service(local, cloud: cloud, id: "partial-reset")
        let site = platform("Custom search")
        try setPlatforms([site], in: local)
        let groups = try JSONEncoder().encode([CustomGroup(name: "My searches", platformIDs: [site.id])])
        local.set(groups, forKey: "custom_groups")
        local.set("My Home", forKey: "home_title")
        local.set(1.25, forKey: BrowserToolbarConfigurationService.sizeKey)

        try await sync.resetSettings(scope: .app)

        XCTAssertNil(local.object(forKey: "home_title"))
        XCTAssertNil(local.object(forKey: BrowserToolbarConfigurationService.sizeKey))
        XCTAssertEqual(local.data(forKey: "custom_groups"), groups)
        XCTAssertEqual(try platforms(in: local).map(\.id), [site.id])

        local.set("New Home", forKey: "home_title")
        local.set(0.9, forKey: BrowserToolbarConfigurationService.sizeKey)
        try await sync.resetSettings(scope: .platforms)

        XCTAssertNil(local.object(forKey: "platform_config"))
        XCTAssertNil(local.object(forKey: "custom_groups"))
        XCTAssertEqual(local.string(forKey: "home_title"), "New Home")
        XCTAssertEqual(local.double(forKey: BrowserToolbarConfigurationService.sizeKey), 0.9)
        XCTAssertEqual(try sync.listBackups().filter { $0.isManual == true }.count, 2)
        XCTAssertTrue(cloud.writes.isEmpty)
    }

    func testLegacyDefaultSnapshotCannotClearExistingSitesGroupsOrCustomSettings() throws {
        let local = defaults(), empty = defaults(), cloud = TestCloudSettingsStore()
        let site = platform("Kept site"), group = CustomGroup(name: "Kept group")
        try setPlatforms([site], in: local)
        local.set(try JSONEncoder().encode([group]), forKey: "custom_groups")
        local.set("Customized", forKey: "home_title")
        empty.set("Soulo", forKey: "home_title")
        empty.set(try JSONEncoder().encode([SearchPlatform]()), forKey: "platform_config")
        cloud.dictionaryRepresentation[CloudSyncService.legacyPayloadKey] = try CloudSettingsPayloadCodec.encode(
            defaults: empty, keys: CloudSyncService.syncedKeys, date: early)
        let sync = service(local, cloud: cloud, id: "old")
        sync.setEnabled(true)
        XCTAssertEqual(local.string(forKey: "home_title"), "Customized")
        XCTAssertEqual(try platforms(in: local).map(\.id), [site.id])
        XCTAssertEqual(try JSONDecoder().decode([CustomGroup].self, from: XCTUnwrap(local.data(forKey: "custom_groups"))).map(\.id), [group.id])
    }

    func testTranslationRulesMergeAndDeleteIndependentlyWithoutSyncingGooglePermission() throws {
        let a = defaults(), b = defaults(), cloud = TestCloudSettingsStore()
        let first = service(a, cloud: cloud, id: "a"), second = service(b, cloud: cloud, id: "b")
        first.setEnabled(true)
        second.setEnabled(true)
        let site = WebTranslationRules.Rule(provider: .google, target: "zh-CN")
        let language = WebTranslationRules.Rule(provider: .apple, target: "ja")
        WebTranslationRules.update("site.example.org", from: nil, to: site, defaults: a)
        WebTranslationRules.update("language.fr", from: nil, to: language, defaults: b)
        a.set(true, forKey: WebTranslationRules.googlePermissionKey)
        a.set("Translation test", forKey: "home_title")
        func synchronize() {
            first.processLocalChanges()
            second.processLocalChanges()
            first.flushUpload()
            second.flushUpload()
            first.processRemoteChanges()
            second.processRemoteChanges()
        }
        synchronize()
        for local in [a, b] {
            XCTAssertEqual(WebTranslationRules.read(local), ["site.example.org": site, "language.fr": language])
        }
        XCTAssertFalse(b.bool(forKey: WebTranslationRules.googlePermissionKey))
        let data = try XCTUnwrap(cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "a"] as? Data)
        let legacy = try JSONDecoder().decode(CloudSettingsJournal.self, from: data)
        XCTAssertFalse(legacy.records.keys.contains { $0.hasPrefix("translation.") })
        XCTAssertNotNil(legacy.records["setting.home_title"])
        let replacement = WebTranslationRules.Rule(provider: .apple, target: "de")
        WebTranslationRules.update("site.example.org", from: site, to: nil, defaults: b)
        WebTranslationRules.update("language.fr", from: language, to: replacement, defaults: a)
        synchronize()
        for local in [a, b] {
            XCTAssertEqual(WebTranslationRules.read(local), ["language.fr": replacement])
        }
        WebTranslationRules.update("language.fr", from: replacement, to: nil, defaults: a)
        synchronize()
        XCTAssertEqual(WebTranslationRules.read(b), [:])
    }

    func testRecentSearchesStayHiddenWhenOldSettingsArriveAfterUpgrade() throws {
        let key = HomePageElement.recentSearchesKey
        for legacy in [true, false] {
            let local = defaults(), remote = defaults(), cloud = TestCloudSettingsStore()
            // Older builds stored the switch itself, without an edit timestamp.
            local.set(false, forKey: key)
            let first = service(local, cloud: cloud, id: "phone")
            first.setEnabled(true)
            first.flushUpload()
            first.setEnabled(false)
            remote.set(true, forKey: key)
            remote.set("Shared title", forKey: "home_title")
            if legacy {
                cloud.dictionaryRepresentation[CloudSyncService.legacyPayloadKey] =
                    try CloudSettingsPayloadCodec.encode(defaults: remote, keys: CloudSyncService.syncedKeys, date: early)
            } else {
                let baseline = try CloudSettingsSyncEngine.seed(CloudSettingsSyncEngine.snapshot(remote), writerID: "tablet", date: early)
                cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "tablet"] =
                    try CloudSettingsSyncEngine.encodeJournal(baseline)
            }
            let updated = service(local, cloud: cloud, id: "phone")
            updated.setEnabled(true)
            updated.processRemoteChanges()
            XCTAssertEqual(local.object(forKey: key) as? Bool, false, "Legacy snapshot: \(legacy)")
            XCTAssertEqual(local.string(forKey: "home_title"), "Shared title")
            XCTAssertFalse(updated.hasSyncIssue)
        }
    }

    func testRecentSearchesDefaultOffUntilAnExplicitOptInSyncs() throws {
        let key = HomePageElement.recentSearchesKey
        let fresh = defaults(), other = defaults(), cloud = TestCloudSettingsStore()
        let baseline = try CloudSettingsSyncEngine.seed([key: true], writerID: "old", date: early)
        cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "old"] = try CloudSettingsSyncEngine.encodeJournal(baseline)
        let receiver = service(fresh, cloud: cloud, id: "fresh")
        receiver.setEnabled(true)
        XCTAssertNil(fresh.object(forKey: key))
        XCTAssertNil(fresh.object(forKey: HomePageElement.recentSearchesEditKey))
        XCTAssertFalse(HomePageElement.recentSearches.defaultVisibility)

        let toolbar = HomeToolbarConfigurationService(defaults: other)
        toolbar.save(toolbar.actions, sharedVisibility: [.recentSearches: true])
        let sender = service(other, cloud: cloud, id: "tablet")
        sender.setEnabled(true)
        sender.flushUpload()
        receiver.processRemoteChanges()
        XCTAssertTrue(fresh.bool(forKey: key))
        XCTAssertNil(CloudSettingsSyncEngine.snapshot(other)[HomePageElement.recentSearchesEditKey])
        XCTAssertNil(fresh.object(forKey: HomePageElement.recentSearchesEditKey))
    }

    func testLegacyHomeOptOutDoesNotBecomeANewCloudEditOnUpgrade() throws {
        let key = HomePageElement.recentSearchesKey
        let local = defaults(), cloud = TestCloudSettingsStore()
        local.set(false, forKey: key)
        let old = try CloudSettingsSyncEngine.propertyList(["value": true])
        let peerKey = CloudSyncService.journalPrefix + "tablet"
        func publish(_ date: Date) throws {
            let record = CloudSettingsRecord(value: old, isExplicit: true, modifiedAt: date, sequence: 1)
            let journal = CloudSettingsJournal(writerID: "tablet", records: ["setting." + key: record])
            cloud.dictionaryRepresentation[peerKey] = try CloudSettingsSyncEngine.encodeJournal(journal)
        }
        try publish(early)
        let first = service(local, cloud: cloud, id: "phone")
        first.setEnabled(true)
        XCTAssertFalse(local.bool(forKey: key))
        first.flushUpload()
        let data = try XCTUnwrap(cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "phone"] as? Data)
        let uploaded = try CloudSettingsSyncEngine.decodeJournal(data, expectedWriter: "phone")
        XCTAssertNil(uploaded.records["setting." + key])
        first.setEnabled(false)

        let next = CloudSyncService(defaults: local, store: cloud, backups: backupStore(), writerID: "phone",
                                    now: { self.later.addingTimeInterval(100) }, reload: {})
        try publish(later.addingTimeInterval(20))
        next.setEnabled(true)
        XCTAssertTrue(local.bool(forKey: key), "A restart must not move the original opt-out forward")
    }

    func testRestartDoesNotRedateAnOfflineHomeSearchEdit() throws {
        let key = HomePageElement.recentSearchesKey
        let local = defaults(), cloud = TestCloudSettingsStore()
        let original = service(local, cloud: cloud, id: "phone")
        original.setEnabled(true)
        original.flushUpload()
        original.setEnabled(false)

        let toolbar = HomeToolbarConfigurationService(defaults: local)
        toolbar.save(toolbar.actions, sharedVisibility: [.recentSearches: false])
        let edit = try XCTUnwrap(local.dictionary(forKey: HomePageElement.recentSearchesEditKey)?["date"] as? Date)
        let record = CloudSettingsRecord(value: try CloudSettingsSyncEngine.propertyList(["value": true]),
            isExplicit: true, modifiedAt: edit.addingTimeInterval(10), sequence: 1)
        let peer = CloudSettingsJournal(writerID: "tablet", records: ["setting." + key: record])
        cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "tablet"] = try CloudSettingsSyncEngine.encodeJournal(peer)
        let restarted = CloudSyncService(defaults: local, store: cloud, backups: backupStore(), writerID: "phone",
                                         now: { edit.addingTimeInterval(100) }, reload: {})
        restarted.setEnabled(true)
        XCTAssertTrue(local.bool(forKey: key), "The tablet was edited after the phone, before sync resumed")
    }

    func testHomeSearchStaysHiddenWhenLatestPeerIsUnavailableAtLaunch() throws {
        let key = HomePageElement.recentSearchesKey
        let local = defaults(), cloud = TestCloudSettingsStore()
        let phone = service(local, cloud: cloud, id: "phone")
        phone.setEnabled(true)
        local.set(true, forKey: key)
        phone.processLocalChanges()
        phone.flushUpload()

        let peerKey = CloudSyncService.journalPrefix + "tablet"
        let hidden = CloudSettingsRecord(value: try CloudSettingsSyncEngine.propertyList(["value": false]),
            isExplicit: true, modifiedAt: later.addingTimeInterval(10), sequence: 1)
        let peer = CloudSettingsJournal(writerID: "tablet", records: ["setting." + key: hidden])
        cloud.dictionaryRepresentation[peerKey] = try CloudSettingsSyncEngine.encodeJournal(peer)
        phone.processRemoteChanges()
        XCTAssertFalse(local.bool(forKey: key))
        phone.setEnabled(false)

        cloud.dictionaryRepresentation.removeValue(forKey: peerKey)
        let updated = service(local, cloud: cloud, id: "phone")
        updated.setEnabled(true)
        XCTAssertFalse(local.bool(forKey: key), "The phone's older opt-in must not override the last applied opt-out")
    }

    func testRecentSearchesSurviveLostSyncHistoryAndFollowLaterEdits() throws {
        let key = HomePageElement.recentSearchesKey
        let local = defaults(), cloud = TestCloudSettingsStore()
        let toolbar = HomeToolbarConfigurationService(defaults: local)
        toolbar.save(toolbar.actions, sharedVisibility: [.recentSearches: false])
        var remote = CloudSettingsJournal(writerID: "tablet", records: [:])
        let remoteKey = CloudSyncService.journalPrefix + "tablet"
        let enabled = try CloudSettingsSyncEngine.propertyList(["value": true])
        func publish(_ date: Date) throws {
            remote.records["setting." + key] = CloudSettingsRecord(value: enabled, isExplicit: true, modifiedAt: date, sequence: 1)
            cloud.dictionaryRepresentation[remoteKey] = try CloudSettingsSyncEngine.encodeJournal(remote)
        }
        try publish(early)
        let sync = service(local, cloud: cloud, id: "phone")
        sync.setEnabled(true)
        XCTAssertEqual(local.object(forKey: key) as? Bool, false)
        sync.flushUpload()
        try publish(Date().addingTimeInterval(120))
        sync.processRemoteChanges()
        XCTAssertEqual(local.object(forKey: key) as? Bool, true)
        XCTAssertFalse(sync.hasSyncIssue)
        sync.setEnabled(false)
        let restarted = service(local, cloud: cloud, id: "phone")
        restarted.setEnabled(true)
        XCTAssertTrue(local.bool(forKey: key))
    }

    func testDifferentSettingsEditedConcurrentlyConvergeWithoutWholeSnapshotReplacement() throws {
        let a = defaults(), b = defaults(), cloud = TestCloudSettingsStore()
        a.set("Soulo", forKey: "home_title"); a.set("dark", forKey: "appearance")
        b.set("Soulo", forKey: "home_title"); b.set("dark", forKey: "appearance")
        let first = service(a, cloud: cloud, id: "a"), second = service(b, cloud: cloud, id: "b")
        first.setEnabled(true); first.flushUpload()
        second.setEnabled(true); second.flushUpload()
        a.set("New title", forKey: "home_title")
        b.set("light", forKey: "appearance")
        first.processLocalChanges(); second.processLocalChanges()
        first.flushUpload(); second.flushUpload()
        first.processRemoteChanges(); second.processRemoteChanges()
        for values in [a, b] {
            XCTAssertEqual(values.string(forKey: "home_title"), "New title")
            XCTAssertEqual(values.string(forKey: "appearance"), "light")
        }
    }

    func testConcurrentSiteAddsMergeAndExplicitDeleteDoesNotResurrectFromLegacy() throws {
        let a = defaults(), b = defaults(), cloud = TestCloudSettingsStore()
        let original = platform("Original"), extraA = platform("Added A"), extraB = platform("Added B")
        try setPlatforms([original], in: a); try setPlatforms([original], in: b)
        cloud.dictionaryRepresentation[CloudSyncService.legacyPayloadKey] = try CloudSettingsPayloadCodec.encode(defaults: a, keys: CloudSyncService.syncedKeys, date: early)
        let first = service(a, cloud: cloud, id: "a"), second = service(b, cloud: cloud, id: "b")
        first.setEnabled(true); first.flushUpload(); second.setEnabled(true); second.flushUpload()
        try setPlatforms([original, extraA], in: a); try setPlatforms([original, extraB], in: b)
        first.processLocalChanges(); second.processLocalChanges(); first.flushUpload(); second.flushUpload()
        first.processRemoteChanges(); second.processRemoteChanges()
        XCTAssertEqual(Set(try platforms(in: a).map(\.id)), Set([original.id, extraA.id, extraB.id]))
        XCTAssertEqual(Set(try platforms(in: b).map(\.id)), Set([original.id, extraA.id, extraB.id]))
        try setPlatforms(try platforms(in: a).filter { $0.id != original.id }, in: a)
        first.processLocalChanges(); first.flushUpload(); second.processRemoteChanges()
        XCTAssertFalse(try platforms(in: b).contains { $0.id == original.id })
        second.processRemoteChanges()
        XCTAssertFalse(try platforms(in: b).contains { $0.id == original.id })
    }

    func testBuiltInIDsAreRemappedForSyncedGroupsWithoutDuplicatingSites() throws {
        let a = defaults(), b = defaults()
        let remote = try XCTUnwrap(PlatformDataStore.defaultPlatforms().first)
        let local = try XCTUnwrap(PlatformDataStore.defaultPlatforms().first)
        XCTAssertNotEqual(remote.id, local.id)
        let group = CustomGroup(name: "Synced group", platformIDs: [remote.id])
        try setPlatforms([remote], in: a); try setPlatforms([local], in: b)
        a.set(try JSONEncoder().encode([group]), forKey: "custom_groups")
        let journals = [try CloudSettingsSyncEngine.seed(CloudSettingsSyncEngine.snapshot(a), writerID: "a", date: early),
                        try CloudSettingsSyncEngine.seed(CloudSettingsSyncEngine.snapshot(b), writerID: "b", date: later)]
        let result = try CloudSettingsSyncEngine.merged(journals, onto: CloudSettingsSyncEngine.snapshot(b))
        let sites = try JSONDecoder().decode([SearchPlatform].self, from: XCTUnwrap(result["platform_config"] as? Data))
        let groups = try JSONDecoder().decode([CustomGroup].self, from: XCTUnwrap(result["custom_groups"] as? Data))
        XCTAssertEqual(sites.map(\.id), [local.id])
        XCTAssertEqual(groups.first?.platformIDs, [local.id])
    }

    func testUsageCountersAndUnrelatedDefaultsDoNotCreateEditsOrUploads() throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        var site = platform("Original")
        try setPlatforms([site], in: local)
        let sync = service(local, cloud: cloud, id: "a")
        sync.setEnabled(true); sync.flushUpload()
        let initialWrites = cloud.writes.count
        site.usageCount += 1
        try setPlatforms([site], in: local)
        local.set(0.5, forKey: "download_progress")
        sync.processLocalChanges(); sync.flushUpload()
        XCTAssertEqual(cloud.writes.count, initialWrites)
        let journal = try CloudSettingsSyncEngine.decodeJournal(try XCTUnwrap(cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "a"] as? Data), expectedWriter: "a")
        XCTAssertFalse(journal.records.values.contains(where: \.isExplicit))
    }

    func testFreshFactoryPreferencesNeverBecomeCloudChanges() throws {
        let local = defaults()
        local.set("Soulo", forKey: "home_title")
        local.set(BrowserToolbarConfigurationService.defaultAutomaticVideo, forKey: BrowserToolbarConfigurationService.automaticVideoKey)
        local.set(BrowserToolbarConfigurationService.defaultAutomaticMini, forKey: BrowserToolbarConfigurationService.automaticMiniKey)
        local.set("dark", forKey: "appearance")
        local.set(HomePageElement.bookmarks.defaultVisibility, forKey: HomePageElement.bookmarksKey)
        local.set(false, forKey: HomeToolbarConfigurationService.backgroundKey)
        local.set(HomeToolbarLayout().propertyList, forKey: HomeToolbarConfigurationService.layoutKey)
        local.set(HomeToolbarConfigurationService.resolve(nil).map(\.rawValue), forKey: HomeToolbarConfigurationService.storageKey)
        try setPlatforms(PlatformDataStore.defaultPlatforms(), in: local)
        local.set(try JSONEncoder().encode(AdBlockSubscriptionService.defaultSubscriptions()), forKey: "soulo_ad_block_subscriptions")
        let journal = try CloudSettingsSyncEngine.seed(CloudSettingsSyncEngine.snapshot(local), writerID: "fresh", date: later)
        XCTAssertTrue(journal.records.isEmpty)
        XCTAssertFalse(journal.platformAliases.isEmpty)
    }

    func testFoundationBooleanStringPreferencesCanBeBackedUp() throws {
        let local = defaults(), backups = backupStore()
        local.set("NO", forKey: "privacy_https_upgrade_enabled")
        local.set("YES", forKey: "show_top_tab_bar")
        let snapshot = CloudSettingsSyncEngine.snapshot(local)
        XCTAssertEqual(snapshot["privacy_https_upgrade_enabled"] as? Bool, false)
        XCTAssertEqual(snapshot["show_top_tab_bar"] as? Bool, true)
        let backup = try backups.save(snapshot)
        XCTAssertEqual(try backups.values(for: backup)["privacy_https_upgrade_enabled"] as? Bool, false)
    }

    func testSubscriptionCacheUpdatesDoNotUploadAndCustomSubscriptionsMerge() throws {
        let a = defaults(), b = defaults(), cloud = TestCloudSettingsStore()
        var cached = try XCTUnwrap(AdBlockSubscriptionService.defaultSubscriptions().first)
        a.set(try JSONEncoder().encode([cached]), forKey: "soulo_ad_block_subscriptions")
        let first = service(a, cloud: cloud, id: "a"), second = service(b, cloud: cloud, id: "b")
        first.setEnabled(true); first.flushUpload(); second.setEnabled(true); second.flushUpload()
        let initialWrites = cloud.writes.count
        cached.lastUpdatedAt = later; cached.networkRuleCount = 1_234; cached.errorMessage = "local cache status"
        a.set(try JSONEncoder().encode([cached]), forKey: "soulo_ad_block_subscriptions")
        first.processLocalChanges(); first.flushUpload()
        XCTAssertEqual(cloud.writes.count, initialWrites)
        let customA = AdBlockSubscription(id: "custom-a", name: "A", urlString: "https://example.com/a.txt", isEnabled: true,
            lastUpdatedAt: nil, networkRuleCount: 0, cosmeticRuleCount: 0, errorMessage: "")
        let customB = AdBlockSubscription(id: "custom-b", name: "B", urlString: "https://example.com/b.txt", isEnabled: true,
            lastUpdatedAt: nil, networkRuleCount: 0, cosmeticRuleCount: 0, errorMessage: "")
        a.set(try JSONEncoder().encode([cached, customA]), forKey: "soulo_ad_block_subscriptions")
        b.set(try JSONEncoder().encode([customB]), forKey: "soulo_ad_block_subscriptions")
        first.processLocalChanges(); second.processLocalChanges(); first.flushUpload(); second.flushUpload()
        first.processRemoteChanges(); second.processRemoteChanges()
        for local in [a, b] {
            let subscriptions = try JSONDecoder().decode([AdBlockSubscription].self, from: XCTUnwrap(local.data(forKey: "soulo_ad_block_subscriptions")))
            XCTAssertTrue(Set(subscriptions.map(\.id)).isSuperset(of: ["custom-a", "custom-b"]))
        }
        let subscriptions = try JSONDecoder().decode([AdBlockSubscription].self, from: XCTUnwrap(a.data(forKey: "soulo_ad_block_subscriptions")))
        XCTAssertEqual(subscriptions.first { $0.id == cached.id }?.networkRuleCount, 1_234)
    }

    func testGroupAddedAfterSyncStartsRetainsBuiltInReferences() throws {
        let a = defaults(), b = defaults(), cloud = TestCloudSettingsStore()
        let remote = try XCTUnwrap(PlatformDataStore.defaultPlatforms().first)
        let local = try XCTUnwrap(PlatformDataStore.defaultPlatforms().first)
        try setPlatforms([remote], in: a); try setPlatforms([local], in: b)
        let first = service(a, cloud: cloud, id: "a"), second = service(b, cloud: cloud, id: "b")
        first.setEnabled(true); first.flushUpload(); second.setEnabled(true); second.flushUpload()
        a.set(try JSONEncoder().encode([CustomGroup(name: "New group", platformIDs: [remote.id])]), forKey: "custom_groups")
        first.processLocalChanges(); first.flushUpload(); second.processRemoteChanges()
        let groups = try JSONDecoder().decode([CustomGroup].self, from: XCTUnwrap(b.data(forKey: "custom_groups")))
        XCTAssertEqual(groups.first?.platformIDs, [local.id])
    }

    func testRestorePreservesCurrentCopyDisablesSyncAndDoesNotUpload() throws {
        let local = defaults(), cloud = TestCloudSettingsStore(), backups = backupStore()
        local.set("Original", forKey: "home_title")
        let sync = service(local, cloud: cloud, id: "a", backups: backups)
        sync.setEnabled(true); sync.flushUpload()
        let original = try XCTUnwrap(backups.list().first)
        local.set("Changed", forKey: "home_title")
        sync.processLocalChanges(); sync.flushUpload()
        let writes = cloud.writes.count
        try sync.restoreBackup(original)
        XCTAssertEqual(local.string(forKey: "home_title"), "Original")
        XCTAssertFalse(local.bool(forKey: AppConstants.StorageKeys.iCloudSyncEnabled))
        XCTAssertFalse(sync.isStarted)
        sync.flushUpload(); sync.processRemoteChanges()
        XCTAssertEqual(cloud.writes.count, writes)
        XCTAssertTrue(try backups.list().contains { (try? CloudSettingsSyncEngine.values($0.propertyList)["home_title"] as? String) == "Changed" })
        sync.setEnabled(true); sync.flushUpload()
        XCTAssertEqual(local.string(forKey: "home_title"), "Original")
    }

    func testPinnedPreMigrationBackupSurvivesRotation() throws {
        let backups = backupStore()
        let original = try backups.save(["home_title": "Original"], initial: true, date: early)
        for index in 0..<30 {
            let day = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: index + 1, to: early))
            try backups.saveDaily(["home_title": "Change \(index)"], date: day)
        }
        let retained = try backups.list()
        XCTAssertEqual(retained.count, 11)
        XCTAssertTrue(retained.contains { $0.id == original.id })
        XCTAssertEqual(try backups.values(for: original)["home_title"] as? String, "Original")
    }

    func testAutomaticBackupReusesOneCopyUntilNextLocalDay() throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        directories.append(directory)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 0)))
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        var date = start
        let backups = CloudSettingsBackupStore(directory: directory, calendar: calendar)
        let sync = CloudSyncService(defaults: local, store: cloud, backups: backups,
                                    writerID: "daily", now: { date }, reload: {})
        local.set("Before sync", forKey: "home_title")
        sync.setEnabled(true)
        let initial = try XCTUnwrap(backups.list().first)
        for title in ["First edit", "Second edit"] {
            date = date.addingTimeInterval(4 * 3600)
            local.set(title, forKey: "home_title")
            sync.processLocalChanges()
            sync.refresh()
        }
        XCTAssertEqual(try backups.list().map(\.id), [initial.id])
        date = nextDay
        sync.refresh()
        let daily = try XCTUnwrap(backups.list().first)
        XCTAssertNotEqual(daily.id, initial.id)
        XCTAssertEqual(daily.createdAt, nextDay)
        local.set("Later edit", forKey: "home_title")
        sync.processLocalChanges()
        XCTAssertEqual(try backups.list().map(\.id), [daily.id, initial.id])
        XCTAssertEqual(try backups.values(for: daily)["home_title"] as? String, "Second edit")
    }

    func testExportOnlyOffersTheNewestBackupForEachLocalDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28)))
        let backups = backupStore()
        let previous = try backups.save(["home_title": "Previous day"], manual: true, date: day.addingTimeInterval(-60))
        _ = try backups.save(["home_title": "Earlier manual"], manual: true, date: day)
        let latest = try backups.save(["home_title": "Newer recovery"], date: day.addingTimeInterval(3600))
        XCTAssertEqual(try CloudSettingsBackupStore.exportDays(from: backups.list(), calendar: calendar).map(\.id),
                       [latest.id, previous.id])
        XCTAssertEqual(try backups.list().count, 3)
    }

    func testDeletingOneBackupKeepsCurrentSettingsOtherBackupsAndCloudUntouched() throws {
        let local = defaults(), cloud = TestCloudSettingsStore(), backups = backupStore()
        local.set("Current title", forKey: "home_title")
        let first = try backups.save(["home_title": "Earlier"], initial: true, date: early)
        let second = try backups.save(["home_title": "Later"], date: later)
        let sync = service(local, cloud: cloud, id: "delete", backups: backups)
        let revision = sync.backupRevision
        try sync.deleteBackup(second)
        XCTAssertEqual(try backups.list().map(\.id), [first.id])
        XCTAssertEqual(try backups.values(for: first)["home_title"] as? String, "Earlier")
        XCTAssertEqual(local.string(forKey: "home_title"), "Current title")
        XCTAssertTrue(cloud.writes.isEmpty)
        XCTAssertGreaterThan(sync.backupRevision, revision)
        try sync.deleteBackup(second) // A stale menu must remain safe.
        try sync.deleteBackup(first)
        XCTAssertTrue(try backups.list().isEmpty)
    }

    func testClearingBackupsRemovesInitialAndRecentCopiesWithoutChangingSettingsOrCloud() throws {
        let local = defaults(), cloud = TestCloudSettingsStore(), backups = backupStore()
        local.set("Current title", forKey: "home_title")
        local.set(true, forKey: AppConstants.StorageKeys.iCloudSyncEnabled)
        try backups.save(["home_title": "Initial"], initial: true, date: early)
        try backups.save(["home_title": "Recent"], date: later)
        let sync = service(local, cloud: cloud, id: "clear", backups: backups)
        let revision = sync.backupRevision
        try sync.clearBackups()
        XCTAssertTrue(try backups.list().isEmpty)
        XCTAssertEqual(local.string(forKey: "home_title"), "Current title")
        XCTAssertTrue(local.bool(forKey: AppConstants.StorageKeys.iCloudSyncEnabled))
        XCTAssertTrue(cloud.writes.isEmpty)
        XCTAssertGreaterThan(sync.backupRevision, revision)
        try sync.clearBackups()
        try sync.saveBackup()
        XCTAssertEqual(try backups.list().count, 1, "Clearing must not disable later manual backups")
    }

    func testHoldSpeedIsIncludedInSettingsSyncAndBackups() throws {
        let local = defaults()
        local.set(1.75, forKey: VideoPlaybackPreferences.holdSpeedKey)
        let values = CloudSettingsSyncEngine.snapshot(local)
        XCTAssertEqual(values[VideoPlaybackPreferences.holdSpeedKey] as? Double, 1.75)
        let backups = backupStore(), backup = try backups.save(values)
        XCTAssertEqual(try backups.values(for: backup)[VideoPlaybackPreferences.holdSpeedKey] as? Double, 1.75)
    }

    func testClearingManualBackupsDoesNotChangeSettingsSyncOrRecoveryCopies() throws {
        let local = defaults(), cloud = TestCloudSettingsStore(), backups = backupStore()
        local.set("Current title", forKey: "home_title")
        local.set(true, forKey: AppConstants.StorageKeys.iCloudSyncEnabled)
        let recovery = try backups.save(["home_title": "Recovery"], initial: true)
        let sync = service(local, cloud: cloud, id: "manual-clear", backups: backups)
        try sync.saveBackup()
        XCTAssertEqual(try backups.list().filter { $0.isManual == true }.count, 1)
        try sync.clearManualBackups()
        XCTAssertEqual(try backups.list().map(\.id), [recovery.id])
        XCTAssertEqual(local.string(forKey: "home_title"), "Current title")
        XCTAssertTrue(local.bool(forKey: AppConstants.StorageKeys.iCloudSyncEnabled))
        XCTAssertTrue(cloud.writes.isEmpty)
    }

    func testBackupFailurePreventsRemoteOverwriteAndUpload() throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        local.set("Local", forKey: "home_title")
        let backup = backupStore()
        // A regular file cannot be used as the backup directory.
        try Data("blocked".utf8).write(to: backup.directory)
        let sync = service(local, cloud: cloud, id: "a", backups: backup)
        sync.setEnabled(true); sync.flushUpload(); sync.processRemoteChanges()
        XCTAssertEqual(local.string(forKey: "home_title"), "Local")
        XCTAssertTrue(sync.hasSyncIssue)
        XCTAssertFalse(sync.isStarted)
        XCTAssertTrue(cloud.writes.isEmpty)
    }

    func testRetiredBrowserSettingsDoNotBlockOtherCloudChanges() throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        let sync = service(local, cloud: cloud, id: "a")
        sync.setEnabled(true)
        let title = try CloudSettingsSyncEngine.propertyList(["value": "From an older device"])
        let enabled = try CloudSettingsSyncEngine.propertyList(["value": true])
        let remote = CloudSettingsJournal(writerID: "b", records: [
            "setting.home_title": CloudSettingsRecord(value: title, isExplicit: true, modifiedAt: later, sequence: 1),
            "setting.show_top_search_bar": CloudSettingsRecord(value: enabled, isExplicit: true, modifiedAt: later, sequence: 2),
            "setting.keep_fullscreen_browsing": CloudSettingsRecord(value: enabled, isExplicit: true, modifiedAt: later, sequence: 3)
        ])
        cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "b"] = try JSONEncoder().encode(remote)
        sync.processRemoteChanges()
        XCTAssertEqual(local.string(forKey: "home_title"), "From an older device")
        XCTAssertNil(local.object(forKey: "show_top_search_bar"))
        XCTAssertNil(local.object(forKey: "keep_fullscreen_browsing"))
        XCTAssertFalse(sync.hasSyncIssue)
    }

    func testCorruptJournalCannotPartiallyApplyOtherSettings() throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        local.set("Local", forKey: "home_title")
        let sync = service(local, cloud: cloud, id: "a")
        sync.setEnabled(true)
        let good = try CloudSettingsSyncEngine.propertyList(["value": "Remote"])
        let bad = try CloudSettingsSyncEngine.propertyList(["value": "invalid boolean"])
        let remote = CloudSettingsJournal(writerID: "b", records: [
            "setting.home_title": CloudSettingsRecord(value: good, isExplicit: true, modifiedAt: later, sequence: 1),
            "setting.show_bookmarks_on_home": CloudSettingsRecord(value: bad, isExplicit: true, modifiedAt: later, sequence: 2)
        ])
        cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "b"] = try JSONEncoder().encode(remote)
        sync.processRemoteChanges()
        XCTAssertEqual(local.string(forKey: "home_title"), "Local")
        XCTAssertTrue(sync.hasSyncIssue)
    }

    func testQuotaAndAccountChangeRetainLocalData() throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        local.set("Local", forKey: "home_title")
        var identity = CloudAccount.ready("first")
        let monitor = CloudDataSync(defaults: local, locationProvider: { nil }, accountCheck: { identity })
        let sync = CloudSyncService(defaults: local, store: cloud, accountMonitor: monitor,
                                    backups: backupStore(), writerID: "a", reload: {})
        sync.setEnabled(true)
        cloud.dictionaryRepresentation["occupied"] = Data(repeating: 1, count: 960_000)
        sync.flushUpload()
        XCTAssertTrue(sync.hasSyncIssue)
        XCTAssertTrue(cloud.writes.isEmpty)
        sync.handleCloudChange(reason: NSUbiquitousKeyValueStoreAccountChange)
        XCTAssertTrue(sync.isStarted)
        identity = .unavailable
        sync.handleCloudChange(reason: NSUbiquitousKeyValueStoreAccountChange)
        cloud.dictionaryRepresentation = [:]
        sync.flushUpload()
        XCTAssertTrue(cloud.writes.isEmpty)
        XCTAssertTrue(local.bool(forKey: AppConstants.StorageKeys.iCloudSyncEnabled))
        identity = .changed
        sync.handleCloudChange(reason: NSUbiquitousKeyValueStoreAccountChange)
        XCTAssertFalse(sync.isStarted)
        XCTAssertFalse(local.bool(forKey: AppConstants.StorageKeys.iCloudSyncEnabled))
        XCTAssertEqual(local.string(forKey: "home_title"), "Local")
    }

    func testOfflineChangesWhileDisabledSurviveRestartAndReenable() throws {
        let local = defaults(), cloud = TestCloudSettingsStore(), backup = backupStore()
        local.set("Original", forKey: "home_title")
        let first = service(local, cloud: cloud, id: "a", backups: backup)
        first.setEnabled(true); first.flushUpload(); first.setEnabled(false)
        local.set("Offline edit", forKey: "home_title")
        let restarted = service(local, cloud: cloud, id: "a", backups: backup)
        restarted.setEnabled(true); restarted.flushUpload()
        XCTAssertEqual(local.string(forKey: "home_title"), "Offline edit")
        let other = defaults(), receiver = service(other, cloud: cloud, id: "b")
        receiver.setEnabled(true)
        XCTAssertEqual(other.string(forKey: "home_title"), "Offline edit")
    }

    func testNewToolbarKeysDoNotBreakOlderCloudReadersOrDuplicateValues() throws {
        let video = BrowserToolbarConfigurationService.automaticVideoKey
        let mini = BrowserToolbarConfigurationService.automaticMiniKey
        let values: [String: Any] = [
            video: true, mini: true, "home_title": "Phone", "ad_block_enabled": false,
            QuickLinkAppearance.iconSizeKey: 36, QuickLinkAppearance.showsNamesKey: false,
            BrowserToolbarConfigurationService.moreLayoutKey: BrowserMoreMenuLayout.fiveByFive.rawValue,
            BrowserToolbarConfigurationService.moreExtraActionsKey: [BrowserToolbarAction.translate.rawValue]
        ]
        let original = try CloudSettingsSyncEngine.seed(values, writerID: "test", date: early)
        let data = try CloudSettingsSyncEngine.encodeJournal(original)
        var wire = try JSONDecoder().decode(CloudSettingsJournal.self, from: data)
        XCTAssertEqual(Set(wire.records.keys), ["setting.home_title", "setting.ad_block_enabled"])
        XCTAssertEqual(wire.toolbarRecords?.count, CloudSyncService.toolbarPreferenceKeys.count)
        let decoded = try CloudSettingsSyncEngine.decodeJournal(data, expectedWriter: "test")
        XCTAssertEqual(decoded.records, original.records)
        let key = "setting." + mini
        wire.records[key] = try XCTUnwrap(wire.toolbarRecords?[key])
        XCTAssertThrowsError(try CloudSettingsSyncEngine.decodeJournal(JSONEncoder().encode(wire), expectedWriter: "test"))
        wire.toolbarRecords = nil
        let previousFormat = try CloudSettingsSyncEngine.decodeJournal(JSONEncoder().encode(wire), expectedWriter: "test")
        XCTAssertEqual(previousFormat.records[key], original.records[key])
    }

    func testUpgradeDoesNotRedateOldDeviceOnlyVideoPreferences() throws {
        let cloud = TestCloudSettingsStore(), local = defaults()
        let video = BrowserToolbarConfigurationService.automaticVideoKey
        let mini = BrowserToolbarConfigurationService.automaticMiniKey
        let legacy = CloudSettingsJournal(writerID: "old", records: [:])
        local.set(try JSONEncoder().encode(legacy), forKey: "soulo.settings.local.journal.v3")
        local.set(try CloudSettingsSyncEngine.propertyList([:]), forKey: "soulo.settings.local.snapshot.v3")
        local.set(true, forKey: video)
        local.set(true, forKey: mini)
        var edit = CloudSettingsJournal(writerID: "other", records: [:])
        _ = try CloudSettingsSyncEngine.recordEdits(from: [mini: true], to: [mini: false], in: &edit, date: early)
        cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "other"] = try CloudSettingsSyncEngine.encodeJournal(edit)
        let sync = service(local, cloud: cloud, id: "old")
        sync.setEnabled(true)
        sync.flushBeforeBackground()
        let toolbar = BrowserToolbarConfigurationService(defaults: local)
        XCTAssertTrue(toolbar.automaticVideo)
        XCTAssertFalse(toolbar.automaticMini)
        let oldData = try XCTUnwrap(local.data(forKey: "soulo.settings.local.journal.v3"))
        let saved = try CloudSettingsSyncEngine.decodeJournal(oldData, expectedWriter: "old")
        XCTAssertFalse(try XCTUnwrap(saved.records["setting." + video]).isExplicit)
        XCTAssertFalse(try XCTUnwrap(saved.records["setting." + mini]).isExplicit)
    }

    func testAutomaticVideoAndMiniPreferencesSyncIndependentlyAfterReinstall() throws {
        let cloud = TestCloudSettingsStore(), pad = defaults(), phone = defaults(), fresh = defaults()
        let first = CloudSyncService(defaults: pad, store: cloud, backups: backupStore(),
                                     writerID: "tablet", now: { self.early }, reload: {})
        first.setEnabled(true)
        let video = BrowserToolbarConfigurationService.automaticVideoKey
        let mini = BrowserToolbarConfigurationService.automaticMiniKey
        pad.set(false, forKey: video)
        pad.set(true, forKey: mini)
        first.flushBeforeBackground()
        let second = service(phone, cloud: cloud, id: "phone")
        second.setEnabled(true)
        let toolbar = BrowserToolbarConfigurationService(defaults: phone)
        XCTAssertFalse(toolbar.automaticVideo)
        XCTAssertTrue(toolbar.automaticMini)
        phone.set(false, forKey: mini)
        second.flushBeforeBackground()
        let latest = cloud.dictionaryRepresentation
        let third = service(fresh, cloud: cloud, id: "fresh")
        third.setEnabled(true)
        let current = BrowserToolbarConfigurationService(defaults: fresh)
        XCTAssertFalse(current.automaticVideo)
        XCTAssertFalse(current.automaticMini)
        let key = CloudSyncService.journalPrefix + "phone"
        XCTAssertNotNil(latest[key])
        cloud.dictionaryRepresentation.removeValue(forKey: key)
        third.processRemoteChanges()
        current.reloadFromDefaults()
        XCTAssertFalse(current.automaticVideo)
        XCTAssertFalse(current.automaticMini)
    }

    func testReinstallKeepsLatestPerSettingAcrossPartialDownloadsAndRestart() throws {
        let cloud = TestCloudSettingsStore(), phone = defaults(), pad = defaults(), fresh = defaults()
        let title = "home_title", block = "ad_block_enabled", links = HomePageElement.bookmarksKey
        let first = CloudSyncService(defaults: pad, store: cloud, backups: backupStore(),
                                     writerID: "tablet", now: { self.early }, reload: {})
        first.setEnabled(true)
        pad.set("Tablet", forKey: title)
        pad.set(false, forKey: block)
        pad.set(false, forKey: links)
        first.flushBeforeBackground()
        let second = service(phone, cloud: cloud, id: "phone")
        second.setEnabled(true)
        XCTAssertEqual(phone.string(forKey: title), "Tablet")
        XCTAssertFalse(phone.bool(forKey: block))
        phone.set("Phone", forKey: title)
        phone.set(true, forKey: block) // An explicit return to the default still wins.
        second.flushBeforeBackground()
        let key = CloudSyncService.journalPrefix + "phone"
        let latest = try XCTUnwrap(cloud.dictionaryRepresentation[key] as? Data)
        let third = service(fresh, cloud: cloud, id: "reinstalled")
        third.setEnabled(true)
        third.flushUpload()
        XCTAssertEqual(fresh.string(forKey: title), "Phone")
        XCTAssertTrue(fresh.bool(forKey: block))
        XCTAssertFalse(HomePageElement.bookmarks.sharedVisibility(in: fresh))
        let own = try XCTUnwrap(cloud.dictionaryRepresentation[CloudSyncService.journalPrefix + "reinstalled"] as? Data)
        XCTAssertTrue(try CloudSettingsSyncEngine.decodeJournal(own, expectedWriter: "reinstalled").records.isEmpty)
        cloud.dictionaryRepresentation.removeValue(forKey: key)
        third.processRemoteChanges()
        XCTAssertEqual(fresh.string(forKey: title), "Phone")
        third.setEnabled(false)
        let fourth = service(fresh, cloud: cloud, id: "reinstalled")
        fourth.setEnabled(true)
        XCTAssertEqual(fresh.string(forKey: title), "Phone")
        XCTAssertTrue(fresh.bool(forKey: block))
        cloud.dictionaryRepresentation[key] = latest
        var newer = try CloudSettingsSyncEngine.decodeJournal(latest, expectedWriter: "phone")
        _ = try CloudSettingsSyncEngine.recordEdits(from: [title: "Phone"], to: [title: "Newest"],
                                                    in: &newer, date: later.addingTimeInterval(1))
        cloud.dictionaryRepresentation[key] = try CloudSettingsSyncEngine.encodeJournal(newer)
        fourth.processRemoteChanges()
        XCTAssertEqual(fresh.string(forKey: title), "Newest")
        cloud.dictionaryRepresentation[key] = latest
        fourth.processRemoteChanges()
        XCTAssertEqual(fresh.string(forKey: title), "Newest")
        fourth.stopForAccountChange()
        fourth.setEnabled(true)
        XCTAssertEqual(fresh.string(forKey: title), "Phone")
    }

    func testEqualValueReceiptProtectsAgainstLateStalePeerAndTombstones() throws {
        let cloud = TestCloudSettingsStore(), local = defaults()
        let sync = service(local, cloud: cloud, id: "new")
        sync.setEnabled(true)
        func deliver(_ writer: String, _ date: Date, value: String?) throws {
            let record = CloudSettingsRecord(value: try value.map { try CloudSettingsSyncEngine.propertyList(["value": $0]) },
                                             isExplicit: true, modifiedAt: date, sequence: 1)
            let incoming = CloudSettingsJournal(writerID: writer, records: ["setting.home_title": record])
            cloud.dictionaryRepresentation = [CloudSyncService.journalPrefix + writer: try CloudSettingsSyncEngine.encodeJournal(incoming)]
            sync.processRemoteChanges()
        }
        try deliver("newest", later, value: nil)
        try deliver("stale", early, value: "Previous")
        XCTAssertNil(local.object(forKey: "home_title"))
        try deliver("changed", later.addingTimeInterval(2), value: "Updated")
        XCTAssertEqual(local.string(forKey: "home_title"), "Updated")
    }

    func testNewerCopyOfOwnJournalIsNeverReplacedByDelayedUpload() throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        let service = service(local, cloud: cloud, id: "restored")
        service.setEnabled(true)
        local.set("Local edit", forKey: "home_title")
        service.processLocalChanges()
        var peer = CloudSettingsJournal(writerID: "restored", records: [:])
        _ = try CloudSettingsSyncEngine.recordEdits(from: [:], to: ["ad_block_enabled": false],
                                                    in: &peer, date: later.addingTimeInterval(1))
        let key = CloudSyncService.journalPrefix + "restored"
        cloud.dictionaryRepresentation[key] = try CloudSettingsSyncEngine.encodeJournal(peer)
        service.flushUpload()
        service.flushUpload()
        let bytes = try XCTUnwrap(cloud.dictionaryRepresentation[key] as? Data)
        let saved = try CloudSettingsSyncEngine.decodeJournal(bytes, expectedWriter: "restored")
        XCTAssertEqual(Set(saved.records.keys), ["setting.ad_block_enabled", "setting.home_title"])
        XCTAssertEqual(local.object(forKey: "ad_block_enabled") as? Bool, false)
        XCTAssertEqual(local.string(forKey: "home_title"), "Local edit")
    }

    func testDisableCancelsQueuedUpload() async throws {
        let local = defaults(), cloud = TestCloudSettingsStore()
        local.set("Original", forKey: "home_title")
        let sync = service(local, cloud: cloud, id: "a")
        sync.setEnabled(true)
        local.set("Changed", forKey: "home_title")
        sync.processLocalChanges(); sync.setEnabled(false)
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertTrue(cloud.writes.isEmpty)
    }
}
