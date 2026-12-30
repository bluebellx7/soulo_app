import Foundation
import UIKit
import CoreData
import CoreSpotlight
import Combine

extension Notification.Name {
    static let souloCloudSearchesChanged = Notification.Name("Soulo.history.cloudSearchesChanged")
    static let souloHistoryRemoved = Notification.Name("Soulo.history.explicitRemoval")
}

extension CloudHistory {
    init?(_ row: SearchHistoryRecord) {
        self.init(keyword: row.keyword, platform: row.platformID, address: row.visitedURLString,
                  videoTools: row.usedVideoTools, timestamp: row.timestamp)
    }

    private static func fetch(_ kind: CloudDataKind, in context: NSManagedObjectContext) throws -> [SearchHistoryRecord] {
        let predicate = kind == .visits
            ? NSPredicate(format: "visitedURLString != nil AND timestamp >= %@", Date().addingTimeInterval(-SearchHistoryService.browsingHistoryLifetime) as NSDate)
            : NSPredicate(format: "visitedURLString == nil")
        let request = SearchHistoryRecord.request(predicate: predicate)
        request.fetchBatchSize = 256
        return try context.fetch(request)
    }

    static func snapshot(_ kind: CloudDataKind, container: NSPersistentContainer, writer: String) async throws -> [CloudDataJournal.Record] {
        let context = container.newBackgroundContext()
        return try await context.perform {
            try fetch(kind, in: context).compactMap { row in
                guard let item = CloudHistory(row), item.valid else { return nil }
                return .init(date: item.timestamp, origin: writer, value: .history(item))
            }
        }
    }

    /// A dedicated transaction cannot save or roll back the user's unrelated
    /// bookmark edits. Compare again after the network wait, including progress.
    static func apply(_ changes: [String: CloudDataJournal.Record], kind: CloudDataKind,
                      container: NSPersistentContainer) async throws {
        guard !changes.isEmpty else { return }
        let context = container.newBackgroundContext()
        context.transactionAuthor = "SouloCloudHistory"
        let identifiers = try await withTaskCancellationHandler {
            try await context.perform {
                var byKey: [String: [SearchHistoryRecord]] = [:]
                for row in try fetch(kind, in: context) {
                    guard let item = CloudHistory(row) else { continue }
                    let key = item.key
                    if changes[key] != nil { byKey[key, default: []].append(row) }
                }
                var deleted: [String] = []
                for (key, record) in changes {
                    let matches = byKey[key] ?? []
                    if let value = record.value {
                        guard case let .history(item) = value, item.kind == kind, item.key == key else { throw CloudDataError.invalid }
                        if let latest = matches.max(by: { $0.timestamp < $1.timestamp }) {
                            guard latest.timestamp <= item.timestamp else { continue }
                            latest.keyword = item.keyword
                            latest.timestamp = item.timestamp
                            latest.usedVideoTools = latest.usedVideoTools || item.videoTools
                        } else {
                            let row = SearchHistoryRecord(keyword: item.keyword, platformID: item.platform,
                                                          timestamp: item.timestamp, visitedURLString: item.page)
                            row.usedVideoTools = item.videoTools
                            context.insert(row)
                        }
                    } else {
                        for row in matches where row.timestamp <= record.date {
                            deleted.append("search-history-" + row.id.uuidString)
                            context.delete(row)
                        }
                    }
                }
                try Task.checkCancellation()
                if context.hasChanges { try context.save() }
                return deleted
            }
        } onCancel: {
            context.perform { context.rollback() }
        }
        if !identifiers.isEmpty {
            // The Core Data transaction is complete. Queue Spotlight cleanup
            // without waiting for its indexing daemon to finish before syncing.
            CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers, completionHandler: nil)
        }
    }
}

/// Store only a category or an OS error code. File errors can contain private
/// URLs, device-specific paths and descriptions supplied by the provider.
enum PlaybackSyncFailure: Equatable {
    case invalid, conflict, system(String, Int), other(Int)

    init(_ error: Error) {
        switch error {
        case CloudDataError.invalid, is DecodingError: self = .invalid
        case CloudDataError.conflict: self = .conflict
        case CloudDataError.unavailable:
            self = .system(NSCocoaErrorDomain, CocoaError.ubiquitousFileUbiquityServerNotAvailable.rawValue)
        default:
            let failure = error as NSError
            switch failure.domain {
            case NSCocoaErrorDomain, NSURLErrorDomain, NSPOSIXErrorDomain:
                self = .system(failure.domain, failure.code)
            default: self = .other(failure.code)
            }
        }
    }

    var message: String {
        switch self {
        case .invalid: return FeatureText.text("Couldn’t verify the playback history file.")
        case .conflict: return FeatureText.text("Conflicting versions of playback history in iCloud. No file was overwritten.")
        case let .system(domain, code): return NSError(domain: domain, code: code).localizedDescription
        case let .other(code): return "iCloud (\(code))"
        }
    }
}

@MainActor
final class CloudDataSync: NSObject, ObservableObject {
    static let shared = CloudDataSync()
    @Published private(set) var enabled: Set<CloudDataKind> = []
    @Published private(set) var issues: Set<CloudDataKind> = []
    @Published private(set) var playbackFailure: PlaybackSyncFailure?
    @Published private(set) var busy = false
    @Published private(set) var extensions: [CloudExtension] = []
    @Published private(set) var packages: [CloudExtension] = []
    @Published private(set) var installingExtension: String?
    struct InstallFailure {
        let message: String
        let retryAfter: Date
        let version: String?
        let changed: Date?
        let installation: UUID?

        func shouldWait(for item: CloudExtension) -> Bool {
            version == item.version && changed == item.configuration?.changed &&
                installation == item.configuration?.installation && retryAfter > Date()
        }
    }
    @Published private(set) var installFailures: [String: InstallFailure] = [:]
    @Published private(set) var extensionRows: [CloudExtensionRow] = []
    private weak var foregroundWindow: TabManager?
    @Published private(set) var phases: [CloudDataKind: CloudTransferPhase] = [:]
    @Published private(set) var uploadedInventories = Set<CloudDataKind>()
    private let windows = NSHashTable<TabManager>.weakObjects()
    private var scheduledFor: Date?
    @Published private(set) var photos: [CloudPhoto] = []
    @Published private(set) var accountChanged = false
    @Published private(set) var accountUnavailable = false
    @Published private(set) var needsAccountReview = false
    private var accountRetry: Task<Void, Never>?
    private let accountCheck: (() -> CloudAccount)?
    @Published private(set) var lastCompleted: Date?
    private let defaults: UserDefaults
    private let writer: String
    private let disk: CloudDataDisk
    private let testVideo: WebVideoHistory?
    private let testWallpapers: WallpaperManager?
    private let testExtensions: BrowserExtensionService?
    private let previewExtension: CloudExtension.PreviewLoader
    private let usesCloud: Bool
    private var videos: WebVideoHistory { testVideo ?? .shared }
    private var wallpapers: WallpaperManager { testWallpapers ?? .shared }
    private var addons: BrowserExtensionService { testExtensions ?? .shared }
    private var container: NSPersistentContainer?
    private var query: NSMetadataQuery?
    private var pending = Set<CloudDataKind>()
    private var running: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var attempt = 0
    private var revisions: [CloudDataKind: Int] = [:]
    private var observedPreferences: [String: CloudPreference] = [:]
    private var generation = 0
    private var applying: CloudDataKind?
    private let accountKey = CloudAccount.scopeKey
    private let prefAnchor = "soulo.data.preferenceAnchor"
    private var watches: [NSObjectProtocol] = []
    private var monitoredExitPolicy = false

    init(defaults: UserDefaults = .standard, locationProvider: CloudDataDisk.Location? = nil,
         uploadStatus: CloudDataDisk.UploadStatus? = nil,
         accountCheck: (() -> CloudAccount)? = nil,
         video: WebVideoHistory? = nil, wallpaper: WallpaperManager? = nil, extensions: BrowserExtensionService? = nil,
         previewExtension: @escaping CloudExtension.PreviewLoader = { try await $0.prepareCloudPreview(service: $1, automatic: true) }) {
        self.previewExtension = previewExtension
        self.defaults = defaults
        self.accountCheck = accountCheck ?? (locationProvider == nil ? { CloudAccount.current(bind: true) } : nil)
        testVideo = video
        testWallpapers = wallpaper
        testExtensions = extensions
        usesCloud = locationProvider == nil
        disk = CloudDataDisk(provider: locationProvider, uploadStatus: uploadStatus)
        let key = "soulo.data.installation"
        let id = defaults.string(forKey: key) ?? UUID().uuidString
        defaults.set(id, forKey: key)
        writer = CloudIdentity.hash(id + "." + (UIDevice.current.identifierForVendor?.uuidString ?? "local"))
        super.init()
        extensions?.cloudSync = self
        wallpaper?.cloudSync = self
        video?.cloudSync = self
        enabled = configuredKinds()
        monitoredExitPolicy = defaults.bool(forKey: BrowsingHistoryExitPolicy.preferenceKey)
        if enabled.contains(.preferences) { observedPreferences = CloudPreference.snapshot(defaults) }
    }
    deinit {
        accountRetry?.cancel()
        timer?.cancel()
        running?.cancel()
        for observer in watches { NotificationCenter.default.removeObserver(observer) }
        NotificationCenter.default.removeObserver(self)
    }

    func register(_ manager: TabManager) {
        foregroundWindow = manager
        guard !windows.contains(manager) else { return }
        windows.add(manager)
        manager.cloudSync = self
        mark(.tabs)
    }

    func attach(_ container: NSPersistentContainer) {
        guard self.container == nil else { return }
        self.container = container
        let center = NotificationCenter.default
        watches.append(center.addObserver(forName: .NSManagedObjectContextDidSave, object: container.viewContext, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.historyChanged(note) }
        })
        watches.append(center.addObserver(forName: .souloHistoryRemoved, object: container.viewContext, queue: .main) { [weak self] note in
            guard let items = note.userInfo?["items"] as? [CloudHistory] else { return }
            MainActor.assumeIsolated {
                for (kind, values) in Dictionary(grouping: items, by: \.kind) where self?.enabled.contains(kind) == true {
                    self?.deleted(values.map(\.key), in: kind)
                }
            }
        })
        watches.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.preferencesChanged() }
        })
        watches.append(center.addObserver(forName: .browserExtensionsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.mark(.extensions); self?.mark(.packages) }
        })
        watches.append(center.addObserver(forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.identityDidChange() }
        })
        updateObservers()
    }

    private func historyChanged(_ note: Notification) {
        guard enabled.contains(.searches) || enabled.contains(.visits) else { return }
        // Deletions have their own explicit notification. Purging expired visits
        // or de-duplicating rows must not trigger two full history scans.
        var kinds = Set<CloudDataKind>()
        for key in [NSInsertedObjectsKey, NSUpdatedObjectsKey] {
            guard let objects = note.userInfo?[key] as? Set<NSManagedObject> else { continue }
            for case let row as SearchHistoryRecord in objects {
                kinds.insert(row.isWebVisit ? .visits : .searches)
                if kinds.count == 2 { break }
            }
        }
        for kind in kinds { mark(kind) }
    }

    private func configuredKinds() -> Set<CloudDataKind> {
        var kinds = Set(CloudDataKind.allCases.filter { defaults.bool(forKey: $0.key) })
        if !kinds.contains(.extensions) { kinds.remove(.packages) }
        return kinds
    }

    private func preferencesChanged() {
        let updated = configuredKinds()
        let exit = defaults.bool(forKey: BrowsingHistoryExitPolicy.preferenceKey)
        if updated != enabled || monitoredExitPolicy != exit {
            let removed = enabled.subtracting(updated)
            if !removed.isEmpty || !updated.subtracting(enabled).isEmpty { lastCompleted = nil }
            monitoredExitPolicy = exit
            enabled = updated
            resetTasks()
            issues.formIntersection(enabled)
            if removed.contains(.playback) { playbackFailure = nil }
            phases = phases.filter { active.contains($0.key) }
            uploadedInventories.formIntersection(active)
            if !enabled.contains(.extensions) { extensions = []; extensionRows = [] }
            if !enabled.contains(.packages) { packages = [] }
            pruneInstallFailures()
            if !enabled.contains(.wallpapers) { photos = [] }
            updateObservers()
            refresh()
        }
        guard enabled.contains(.preferences) else { return }
        let values = CloudPreference.snapshot(defaults)
        if values != observedPreferences {
            observedPreferences = values
            mark(.preferences)
        }
    }

    func setEnabled(_ value: Bool, for kind: CloudDataKind) {
        if value && kind == .packages && !enabled.contains(.extensions) { return }
        if kind == .extensions && (!value || !enabled.contains(.extensions)) && defaults.bool(forKey: CloudDataKind.packages.key) {
            defaults.set(false, forKey: CloudDataKind.packages.key)
        }
        if value { didEnableSync() }
        if value && kind == .visits && defaults.bool(forKey: BrowsingHistoryExitPolicy.preferenceKey) { return }
        defaults.set(value, forKey: kind.key)
        preferencesChanged()
    }
    private func resetTasks() {
        generation += 1
        timer?.cancel()
        timer = nil
        running?.cancel()
        running = nil
        busy = false
        installingExtension = nil
        applying = nil
        pending.removeAll()
        attempt = 0
    }
    func disableAll() {
        for kind in CloudDataKind.allCases where kind != .preferences { defaults.set(false, forKey: kind.key) }
        preferencesChanged()
    }
    func didEnableSync() {
        if accountChanged { accountChanged = false }
    }

    private var anySyncEnabled: Bool {
        !configuredKinds().isEmpty || defaults.bool(forKey: BookmarkCloudSyncService.enabledKey)
    }

    /// Both KVS and Drive can notify on an initial download, a temporary
    /// sign-out or a Drive settings change. A notification is not proof of a
    /// different user. Never allow an unverified account to read or write.
    @discardableResult func verifyAccount() -> Bool {
        guard let accountCheck else { return true }
        let identity = accountCheck()
        if needsAccountReview != (identity == .needsReview) { needsAccountReview = identity == .needsReview }
        switch identity {
        case .changed:
            stopForAccountChange()
            return false
        case .unavailable, .needsReview:
            if !accountUnavailable {
                accountUnavailable = true
                resetTasks()
                extensions = []
                packages = []
                installFailures = [:]
                photos = []
                phases = [:]
                playbackFailure = nil
                uploadedInventories = []
                lastCompleted = nil
                updateObservers()
            }
            if !needsAccountReview { scheduleAccountCheck(after: 15) }
            return false
        case .ready:
            if accountUnavailable {
                accountUnavailable = false
                updateObservers()
                scheduleAccountCheck(after: 0)
            }
            return true
        }
    }

    func identityDidChange() {
        guard anySyncEnabled, verifyAccount() else { return }
        scheduleAccountCheck(after: 1)
    }

    private func scheduleAccountCheck(after seconds: Int) {
        guard accountRetry == nil || seconds == 0 else { return }
        accountRetry?.cancel()
        accountRetry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self else { return }
            accountRetry = nil
            guard anySyncEnabled else { accountUnavailable = false; return }
            guard verifyAccount(), accountRetry == nil else { return }
            if usesCloud {
                CloudSyncService.shared.refresh()
                BookmarkCloudSyncService.shared.refresh()
            }
            refresh(immediate: true)
        }
    }

    func resetUnverifiedAccount() {
        guard needsAccountReview, accountCheck?() == .needsReview else { return }
        stopForAccountChange(confirmedChange: false)
    }

    private func stopForAccountChange(confirmedChange: Bool = true) {
        guard anySyncEnabled || needsAccountReview else { return }
        accountRetry?.cancel()
        accountRetry = nil
        accountUnavailable = false
        needsAccountReview = false
        accountChanged = confirmedChange
        disableAll()
        if usesCloud {
            CloudSyncService.shared.stopForAccountChange()
            BookmarkCloudSyncService.shared.setEnabled(false)
        } else {
            defaults.set(false, forKey: CloudDataKind.preferences.key)
            defaults.set(false, forKey: BookmarkCloudSyncService.enabledKey)
            preferencesChanged()
        }
        resetTasks()
        CloudAccount.unbind(defaults)
        defaults.removeObject(forKey: prefAnchor)
        for kind in CloudDataKind.allCases {
            defaults.removeObject(forKey: removalKey(kind))
            defaults.removeObject(forKey: inventoryRemovalKey(kind))
        }
        defaults.removeObject(forKey: "soulo.data.favoriteDates")
        lastCompleted = nil
    }

    private var active: Set<CloudDataKind> {
        monitoredExitPolicy ? enabled.subtracting([.visits]) : enabled
    }

    private func updateObservers() {
        guard usesCloud else { return }
        if active.isEmpty || accountUnavailable {
            query?.stop()
            if let query { NotificationCenter.default.removeObserver(self, name: nil, object: query) }
            query = nil
            return
        }
        guard query == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*.soulodata")
        query.notificationBatchingInterval = 2
        NotificationCenter.default.addObserver(self, selector: #selector(metadataChanged), name: .NSMetadataQueryDidFinishGathering, object: query)
        NotificationCenter.default.addObserver(self, selector: #selector(metadataChanged), name: .NSMetadataQueryDidUpdate, object: query)
        self.query = query
        query.start()
    }
    @objc private func metadataChanged(_ note: Notification) {
        guard note.name == .NSMetadataQueryDidUpdate, let changes = note.userInfo else { refresh(); return }
        var kinds = Set<CloudDataKind>()
        for key in [NSMetadataQueryUpdateAddedItemsKey, NSMetadataQueryUpdateChangedItemsKey, NSMetadataQueryUpdateRemovedItemsKey] {
            guard let items = changes[key] as? [NSMetadataItem] else { continue }
            for item in items {
                guard let name = item.value(forAttribute: NSMetadataItemFSNameKey) as? String,
                      let kind = CloudDataKind.allCases.first(where: { name.hasSuffix($0.suffix) })
                else { refresh(); return }
                kinds.insert(kind)
            }
        }
        guard !kinds.isEmpty else { refresh(); return }
        pending.formUnion(kinds.intersection(active))
        schedule(after: 2)
    }
    private var metadata: [URL] {
        guard let query else { return [] }
        query.disableUpdates()
        defer { query.enableUpdates() }
        return (query.results as? [NSMetadataItem] ?? []).compactMap { $0.value(forAttribute: NSMetadataItemURLKey) as? URL }
    }

    private func removalKey(_ kind: CloudDataKind) -> String { "soulo.data.removed." + kind.rawValue }
    func deleted(_ keys: [String], in kind: CloudDataKind, at date: Date = Date()) {
        guard kind.supportsDeletion, !keys.isEmpty, active.contains(kind), applying != kind else { return }
        var values = defaults.dictionary(forKey: removalKey(kind)) as? [String: Date] ?? [:]
        for id in keys { values[id] = date }
        defaults.set(values, forKey: removalKey(kind))
        mark(kind)
    }

    private func inventoryRemovalKey(_ kind: CloudDataKind) -> String {
        "soulo.data.inventoryRemoved." + kind.rawValue
    }

    // Only called after the local operation succeeds. Keep the intent across
    // offline launches, until the coordinated write of this writer succeeds.
    private func removeInventory(_ keys: [String], in kind: CloudDataKind, at date: Date = Date()) {
        guard kind.hasInventory, !keys.isEmpty, active.contains(kind) else { return }
        let key = inventoryRemovalKey(kind)
        var values = defaults.dictionary(forKey: key) as? [String: Date] ?? [:]
        for id in keys { values[id] = date }
        defaults.set(values, forKey: key)
        mark(kind)
    }

    func closedTabs(_ tabs: [BrowserTab]) {
        guard enabled.contains(.tabs) else { return }
        let keys = tabs.compactMap { tab -> String? in
            guard let address = CloudIdentity.portable(tab.webViewModel.currentURL ?? tab.suspendedURL) else { return nil }
            if tab.importedAddress == address {
                guard let source = tab.importedSource ?? tab.unopenedSource else { return nil }
                return CloudTab.pageKey(source: source, address: address)
            }
            return CloudTab.sourceKey(writer: writer, id: tab.id)
        }
        removeInventory(keys, in: .tabs)
    }

    func uninstalled(_ installation: UUID, package: Bool) {
        removeInventory([CloudExtensionConfiguration.deletionKey(installation)], in: package ? .packages : .extensions)
    }

    private func photoFamilyKey(_ account: String) -> String { "soulo.data.wallpaperFamilies." + account }
    func removedPhoto(_ slot: WallpaperAppearance, modified: Date) {
        let family = defaults.string(forKey: accountKey).flatMap {
            defaults.dictionary(forKey: photoFamilyKey($0))?[slot.rawValue] as? String
        } ?? CloudIdentity.hash(writer + slot.rawValue)
        let key = CloudPhoto.deletionKey(appearance: slot.rawValue, family: family)
        removeInventory([key], in: .wallpapers, at: max(Date(), modified))
    }

    func usePhoto(_ photo: CloudPhoto, for slot: WallpaperAppearance) async throws {
        guard let account = defaults.string(forKey: accountKey), verifyAccount(),
              active.contains(.wallpapers), photos.contains(photo) else { throw CloudDataError.conflict }
        try await wallpapers.saveCustomPhoto(photo.data, for: slot) {
            self.active.contains(.wallpapers) && self.verifyAccount()
                && self.defaults.string(forKey: self.accountKey) == account && self.photos.contains(photo)
        }
        let key = photoFamilyKey(account)
        var families = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        families[slot.rawValue] = photo.family
        defaults.set(families, forKey: key)
    }

    func favoriteChanged(_ item: RemoteWallpaper, removed: Bool) {
        guard enabled.contains(.wallpapers), applying != .wallpapers else { return }
        let key = CloudValue.favorite(item).key
        if removed { deleted([key], in: .wallpapers) }
        else {
            var dates = defaults.dictionary(forKey: "soulo.data.favoriteDates") as? [String: Date] ?? [:]
            dates[key] = Date()
            defaults.set(dates, forKey: "soulo.data.favoriteDates")
            mark(.wallpapers)
        }
    }

    func mark(_ kind: CloudDataKind) {
        guard active.contains(kind), applying != kind else { return }
        revisions[kind, default: 0] += 1
        if phases[kind] != .queued { phases[kind] = .queued }
        if uploadedInventories.contains(kind) { uploadedInventories.remove(kind) }
        pending.insert(kind)
        schedule(after: kind == .playback ? 15 : 2)
    }
    private func checkInventory() {
        guard enabled.contains(.extensions), let inventory = try? addons.cloudInventory(),
              inventory.rows != extensionRows else { return }
        extensionRows = inventory.rows
        uploadedInventories.subtract([.extensions, .packages])
    }

    // Remember origins separately from the saved tabs. Closing a tab locally
    // must not import it again on every notification or republish it as ours.
    private func mergeTabs(_ plan: CloudDataPlan, account: String) {
        guard let target = foregroundWindow ?? windows.allObjects.first else { return }
        let key = "soulo.data.receivedTabs." + account
        let previous = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        var receipts = plan.downloading || plan.failedPeer ? previous : [:]
        let remote = plan.suggestions.compactMap { value -> CloudTab? in
            if case .tab(let tab) = value { return tab }
            return nil
        }.sorted {
            if $0.writer != $1.writer { return $0.writer < $1.writer }
            return ($0.position ?? 0) < ($1.position ?? 0)
        }
        let managers = windows.allObjects
        if !plan.inventoryDeletions.isEmpty {
            for manager in managers { manager.applyCloudClosures(plan.inventoryDeletions, writer: writer) }
        }
        var addresses = Set(managers.flatMap(\.normalTabs).compactMap {
            CloudIdentity.portable($0.webViewModel.currentURL ?? $0.suspendedURL)
        })
        var additions: [CloudTab] = [], replacements: [String: CloudTab] = [:]
        for item in remote {
            let source = item.sourceKey
            if previous[source] == item.id || addresses.contains(item.address) {
                receipts[source] = item.id
                continue
            }
            // Bound the work of creating view models in a single UI turn.
            if additions.count >= 40 { pending.insert(.tabs); continue }
            if previous[source] == nil { additions.append(item) }
            else { replacements[source] = item }
            addresses.insert(item.address)
            receipts[source] = item.id
        }
        for manager in managers where manager === target || !replacements.isEmpty {
            manager.mergeCloudTabs(manager === target ? additions : [], replacing: replacements)
        }
        if receipts != previous { defaults.set(receipts, forKey: key) }
    }

    func refreshTabs() {
        guard enabled.contains(.tabs) else { return }
        pending.insert(.tabs)
        attempt = 0
        schedule(after: 0)
    }

    func refreshExtensions(retryFailed: Bool = false) {
        guard enabled.contains(.extensions) else { return }
        if retryFailed { installFailures = [:] }
        checkInventory()
        pending.insert(.extensions)
        if enabled.contains(.packages) { pending.insert(.packages) }
        attempt = 0
        schedule(after: 0)
    }

    func refresh(immediate: Bool = false) {
        pending.formUnion(active)
        if immediate { timer?.cancel(); timer = nil; attempt = 0 }
        schedule(after: immediate ? 0 : 2)
    }
    private func schedule(after delay: Int) {
        guard !pending.isEmpty, running == nil, container != nil else { return }
        let target = Date().addingTimeInterval(TimeInterval(delay))
        if timer != nil, let scheduledFor, scheduledFor <= target { return }
        timer?.cancel()
        scheduledFor = target
        timer = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            await self.run()
        }
    }

    func synchronizeNow(retryInstallations: Bool = false) async {
        if retryInstallations { installFailures = [:] }
        timer?.cancel()
        timer = nil
        pending.formUnion(active)
        if let running { await running.value }
        if !pending.isEmpty { await run() }
    }

    private func run() async {
        guard running == nil, let container, !pending.isEmpty else { return }
        guard verifyAccount() else { checkInventory(); return }
        let kinds = pending.intersection(active)
        pending.removeAll()
        guard !kinds.isEmpty else { return }
        let epoch = generation
        for kind in kinds { phases[kind] = .queued }
        busy = true
        let work = Task { [weak self] in
            guard let self else { return }
            do {
                let location = try await disk.location()
                try Task.checkCancellation()
                if let previous = defaults.string(forKey: accountKey), previous != location.account {
                    throw CloudDataError.accountChanged
                }
                if defaults.string(forKey: accountKey) == nil { defaults.set(location.account, forKey: accountKey) }
                var installations: [(CloudDataKind, [CloudExtension])] = []
                for kind in CloudDataKind.allCases where kinds.contains(kind) && active.contains(kind) {
                    try Task.checkCancellation()
                    phases[kind] = .checking
                    if kind == .playback {
                        playbackFailure = nil
                        issues.remove(kind)
                    }
                    do {
                        let candidates = try await exchange(kind, in: container, account: location.account)
                        try Task.checkCancellation()
                        if let candidates { installations.append((kind, candidates)) }
                        if phases[kind] == .checking { phases[kind] = .complete }
                        if phases[kind] == .failed { issues.insert(kind) } else { issues.remove(kind) }
                    } catch CloudDataError.accountChanged { throw CloudDataError.accountChanged }
                    catch is CancellationError { throw CancellationError() }
                    catch CloudDataError.incomplete {
                        try Task.checkCancellation()
                        phases[kind] = .downloading
                        issues.remove(kind)
                    } catch {
                        try Task.checkCancellation()
                        if kind == .playback { playbackFailure = PlaybackSyncFailure(error) }
                        issues.insert(kind)
                        phases[kind] = .failed
                    }
                }
                // Finish exchanging the other categories before starting any store downloads.
                for (kind, items) in installations {
                    try await installExtensions(items, kind: kind, account: location.account)
                }
            } catch CloudDataError.accountChanged {
                if !Task.isCancelled { stopForAccountChange() }
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled, verifyAccount() else { return }
                if kinds.contains(.playback) { playbackFailure = PlaybackSyncFailure(error) }
                issues.formUnion(kinds)
                for kind in kinds { phases[kind] = .failed }
            }
        }
        running = work
        await work.value
        guard epoch == generation else { return }
        busy = false
        running = nil
        let waiting = active.filter { phases[$0] == .uploading || phases[$0] == .downloading }
        let retry = issues.intersection(active).union(waiting)
        if retry.isEmpty, pending.isEmpty { lastCompleted = Date(); attempt = 0 }
        else { lastCompleted = nil }
        let changed = !pending.isEmpty
        if !retry.isEmpty && attempt < 4 { pending.formUnion(retry); attempt += 1 }
        schedule(after: changed ? 3 : (waiting.isEmpty ? 10 : 2) * (1 << attempt))
    }

    private func pruneInstallFailures() {
        let remaining = Set((extensions + packages).map(\.id))
        installFailures = installFailures.filter { remaining.contains($0.key) }
    }

    private func installExtensions(_ items: [CloudExtension], kind: CloudDataKind, account: String) async throws {
        let epoch = generation
        defer { if epoch == generation { installingExtension = nil } }
        var review: [CloudExtension] = []
        var failures: [String: InstallFailure] = [:]
        let ordered = items.sorted {
            if ($0.configuration?.newTab == true) != ($1.configuration?.newTab == true) { return $1.configuration?.newTab == true }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        for (index, item) in ordered.enumerated() {
            try Task.checkCancellation()
            guard active.contains(kind), verifyAccount() else { throw CancellationError() }
            guard item.configuration != nil else { review.append(item); continue }
            if let prior = installFailures[item.id], prior.shouldWait(for: item) {
                failures[item.id] = prior
                review.append(item)
                continue
            }
            installingExtension = "\(index + 1)/\(items.count) · " + item.name
            try await disk.verify(account)
            do {
                try await addons.restoreCloudExtension(item, preview: previewExtension) {
                    self.active.contains(kind) && self.verifyAccount()
                }
            } catch CloudDataError.accountChanged { throw CloudDataError.accountChanged }
            catch CloudDataError.conflict { review.append(item) }
            catch {
                try Task.checkCancellation()
                // The cloud exchange already succeeded. A missing package
                // must not restart iCloud transfer or block its next sibling.
                let message: String
                let wait: TimeInterval
                switch error {
                case BrowserExtensionError.unsupportedSystem:
                    message = AppLocalization.string("web_extension_requires_ios")
                    wait = 6 * 3600
                case WebExtensionStoreInstallError.unavailable:
                    message = AppLocalization.string("cloud_store_missing")
                    wait = 6 * 3600
                case let network as URLError:
                    message = AppLocalization.string(network.code == .timedOut ? "error_timeout" : "network_error")
                    wait = 120
                case let store as WebExtensionStoreInstallError:
                    message = store.localizedDescription
                    wait = 1800
                default:
                    message = AppLocalization.string("extension_install_failed")
                    wait = 1800
                }
                failures[item.id] = InstallFailure(message: message, retryAfter: Date().addingTimeInterval(wait),
                    version: item.version, changed: item.configuration?.changed, installation: item.configuration?.installation)
                review.append(item)
            }
            try Task.checkCancellation()
        }
        try Task.checkCancellation()
        guard generation == epoch, active.contains(kind), verifyAccount() else { throw CancellationError() }
        if kind == .extensions { extensions = review } else { packages = review }
        let other = kind == .extensions ? packages : extensions
        let retained = Set(other.map(\.id))
        installFailures = installFailures.filter { retained.contains($0.key) }.merging(failures) { _, new in new }
        checkInventory()
    }

    private func preferenceEntries() throws -> [CloudDataJournal.Record] {
        let old = try defaults.data(forKey: prefAnchor).map {
            try PropertyListDecoder().decode(CloudDataJournal.self, from: $0)
        }
        if let old { try old.validate(now: Date()) }
        let values = CloudPreference.snapshot(defaults)
        var rows: [CloudDataJournal.Record] = []
        for (key, value) in values {
            let item = CloudValue.preference(key, value)
            let former = old?.records[item.key]
            if former?.value == item, let former { rows.append(former); continue }
            if former == nil && CloudPreference.factory[key] == value { continue }
            rows.append(.init(date: old == nil ? .distantPast : Date(), origin: writer, value: item))
        }
        return rows
    }

    private func exchange(_ kind: CloudDataKind, in container: NSPersistentContainer, account: String) async throws -> [CloudExtension]? {
        let revision = revisions[kind, default: 0]
        var entries: [CloudDataJournal.Record] = []
        var files: [String: URL] = [:]
        var movies: [UUID: WebVideoHistoryEntry] = [:]
        var wallRevision = 0
        var archives: [CloudPackageFile] = []
        switch kind {
        case .preferences:
            entries = try preferenceEntries()
        case .searches, .visits:
            entries = try await CloudHistory.snapshot(kind, container: container, writer: writer)
        case .playback:
            if testVideo == nil { _ = await WebVideoHistory.loadShared() }
            try Task.checkCancellation()
            videos.cloudSync = self
            movies = videos.records
        case .tabs:
            let managers = windows.allObjects
            guard !managers.isEmpty else { throw CloudDataError.unavailable }
            let family = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
            entries = managers.flatMap(\.normalTabs).enumerated().compactMap { position, local in
                guard let tab = CloudTab(local.webViewModel.currentURL ?? local.suspendedURL, device: family, writer: writer,
                                         tabID: local.id, position: position),
                      tab.address != local.importedAddress else { return nil }
                return .init(date: .distantPast, origin: writer, value: .tab(tab))
            }
        case .extensions, .packages:
            let inventory = try addons.cloudInventory()
            if inventory.rows != extensionRows {
                uploadedInventories.subtract([.extensions, .packages])
                extensionRows = inventory.rows
            }
            if kind == .packages { archives = inventory.packages }
            else {
                entries = inventory.links.map { .init(date: .distantPast, origin: writer, value: .addon($0)) }
            }
        case .wallpapers:
            wallpapers.cloudSync = self
            wallRevision = wallpapers.customPhotoRevision
            for slot in WallpaperAppearance.allCases { files[slot.rawValue] = wallpapers.customPhotoFile(for: slot) }
            let dates = defaults.dictionary(forKey: "soulo.data.favoriteDates") as? [String: Date] ?? [:]
            for favorite in wallpapers.favorites {
                let value = CloudValue.favorite(favorite)
                if value.valid(for: kind) {
                    entries.append(.init(date: dates[value.key] ?? .distantPast, origin: writer, value: value))
                }
            }
        }
        let familyKey = photoFamilyKey(account)
        var families = kind == .wallpapers ? defaults.dictionary(forKey: familyKey) as? [String: String] ?? [:] : [:]
        let local = try await disk.makeLocal(kind: kind, writer: writer, entries: entries, photoFiles: files,
                                             movies: movies, packages: archives, photoFamilies: families)
        let removals = defaults.dictionary(forKey: removalKey(kind)) as? [String: Date] ?? [:]
        let inventoryRemovals = defaults.dictionary(forKey: inventoryRemovalKey(kind)) as? [String: Date] ?? [:]
        let plan = try await disk.plan(local, account: account, metadata: metadata, removals: removals,
                                       inventoryDeletions: inventoryRemovals)
        try Task.checkCancellation()
        guard verifyAccount() else { throw CancellationError() }
        guard active.contains(kind), revision == revisions[kind, default: 0] else { pending.insert(kind); return nil }
        applying = kind
        defer { if applying == kind { applying = nil } }
        switch kind {
        case .preferences:
            let anchor = try PropertyListEncoder().encode(plan.result)
            if defaults.data(forKey: prefAnchor) != anchor { defaults.set(anchor, forKey: prefAnchor) }
            for row in plan.changes.values {
                if case let .preference(key, value) = row.value { value.apply(key: key, to: defaults) }
            }
            observedPreferences = CloudPreference.snapshot(defaults)
            if usesCloud, !plan.changes.isEmpty {
                BrowserToolbarConfigurationService.shared.reloadFromDefaults()
                AppQuickActionService.shared.configureShortcuts()
            }
        case .visits, .searches:
            guard !container.viewContext.hasChanges else { throw CloudDataError.incomplete }
            applying = nil
            try await CloudHistory.apply(plan.changes, kind: kind, container: container)
            if kind == .searches && !plan.changes.isEmpty {
                NotificationCenter.default.post(name: .souloCloudSearchesChanged, object: container.viewContext)
            }
        case .playback:
            applying = nil
            try await videos.applyCloudRecords(plan.changes) {
                revision == revisions[kind, default: 0] && active.contains(kind)
            }
        case .tabs:
            mergeTabs(plan, account: account)
        case .packages, .extensions:
            // Do not uninstall a same-name local copy, an unrelated package,
            // or anything missing from this validated local inventory.
            if !plan.inventoryDeletions.isEmpty {
                for row in local.records.values {
                    guard case .addon(let item) = row.value, let config = item.configuration,
                          plan.inventoryDeletions[config.deletionKey] != nil else { continue }
                    try addons.applyCloudUninstall(config.installation, script: item.script != nil)
                }
            }
        case .wallpapers:
            guard wallpapers.customPhotoRevision == wallRevision else { pending.insert(kind); return nil }
            var favorites = wallpapers.favorites
            for (key, row) in plan.changes {
                if case let .favorite(item) = row.value {
                    if !favorites.contains(where: { $0.id == item.id }) { favorites.append(item) }
                } else if row.value == nil {
                    favorites.removeAll { CloudValue.favorite($0).key == key }
                }
            }
            if favorites != wallpapers.favorites { wallpapers.favorites = favorites }
            // saveCustomPhoto suspends for decoding. An explicit favorite edit
            // while waiting must still invalidate this plan and record a removal.
            applying = nil
            var available: [CloudPhoto] = []
            for value in plan.suggestions { if case let .photo(photo) = value { available.append(photo) } }
            let localPhotos = local.records.values.compactMap { row -> CloudPhoto? in
                if case let .photo(photo) = row.value { return photo }
                return nil
            }
            var installed = Set<String>()
            var conflicts: [CloudPhoto] = []
            for slot in WallpaperAppearance.allCases {
                let candidates = available.filter { $0.appearance == slot.rawValue }
                let current = localPhotos.first { $0.appearance == slot.rawValue }
                if let current, CloudValue.photo(current).isRemoved(by: plan.inventoryDeletions) {
                    guard let modified = current.modified else { throw CloudDataError.conflict }
                    try wallpapers.removeCustomPhoto(for: slot, matching: modified)
                    conflicts += candidates.filter { $0.family != current.family }
                    if candidates.contains(where: { $0.family == current.family }) { pending.insert(.wallpapers) }
                    continue
                }
                // Only follow subsequent edits in the same photo lineage. An
                // independently chosen local image is never silently replaced.
                let groups = Dictionary(grouping: candidates) { $0.family ?? $0.id }
                let latest = groups.values.compactMap { $0.max { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) } }
                let next: CloudPhoto
                if let current {
                    conflicts += latest.filter { $0.family != current.family }
                    guard let newer = latest.first(where: { $0.family == current.family }),
                          (newer.modified ?? .distantPast) > (current.modified ?? .distantPast) else { continue }
                    next = newer
                } else {
                    guard latest.count == 1, let single = latest.first else { conflicts += latest; continue }
                    let previous = families[slot.rawValue] ?? CloudIdentity.hash(writer + slot.rawValue)
                    let key = CloudPhoto.deletionKey(appearance: slot.rawValue, family: previous)
                    if plan.inventoryDeletions[key] != nil, single.family != previous {
                        conflicts.append(single)
                        continue
                    }
                    next = single
                }
                try Task.checkCancellation()
                try await wallpapers.saveCustomPhoto(next.data, for: slot, syncing: next, replacing: current) {
                    self.verifyAccount() && self.active.contains(kind) && revision == self.revisions[kind, default: 0]
                }
                families[slot.rawValue] = next.family
                defaults.set(families, forKey: familyKey)
                installed.insert(next.id)
            }
            photos = conflicts
            if !installed.isEmpty {
                // Advertise newly installed slots on the next pass.
                pending.insert(kind)
            }
            if usesCloud, !installed.isEmpty || !plan.changes.isEmpty {
                CloudSyncService.shared.processRemoteChanges()
            }
        }
        applying = nil
        try Task.checkCancellation()
        guard verifyAccount() else { throw CancellationError() }
        guard active.contains(kind), revision == revisions[kind, default: 0] else { pending.insert(kind); return nil }
        try await disk.commit(plan)
        try Task.checkCancellation()
        if kind == .extensions || kind == .packages || kind == .tabs || kind == .playback {
            let uploaded = try await disk.uploaded(plan)
            try Task.checkCancellation()
            guard revision == revisions[kind, default: 0] else { pending.insert(kind); return nil }
            if kind != .playback {
                if uploaded { uploadedInventories.insert(kind) }
                else { uploadedInventories.remove(kind) }
            }
            if plan.failedPeer { phases[kind] = .failed }
            else if plan.downloading { phases[kind] = .downloading }
            else if !uploaded { phases[kind] = .uploading }
            if kind == .packages || kind == .extensions {
                return plan.suggestions.compactMap { if case .addon(let item) = $0 { return item }; return nil }
            }
        }
        // A pending removal remains durable across a failed or offline pass.
        for (storage, sent) in [(removalKey(kind), removals), (inventoryRemovalKey(kind), inventoryRemovals)] where !sent.isEmpty {
            var current = defaults.dictionary(forKey: storage) as? [String: Date] ?? [:]
            for (key, date) in sent where current[key] == date { current.removeValue(forKey: key) }
            defaults.set(current, forKey: storage)
        }
        return nil
    }
}
