import XCTest
@testable import Soulo

@MainActor
final class PortableSettingsBackupTests: XCTestCase {
    private func store() -> CloudSettingsBackupStore {
        CloudSettingsBackupStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("PortableSettingsBackup-\(UUID())", isDirectory: true))
    }

    private func changed(_ data: Data, _ change: (inout [String: Any]) throws -> Void) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        try change(&object)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    func testExportRoundTripContainsOnlySettingsAndDoesNotRestoreThemAutomatically() throws {
        let source = store(), target = store()
        defer { try? FileManager.default.removeItem(at: source.directory); try? FileManager.default.removeItem(at: target.directory) }
        let original = try source.save(["home_title": "Saved", "is_incognito": true, "bookmarks": "excluded"])
        let data = try source.exportData(for: original)
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payload = try XCTUnwrap((envelope["propertyList"] as? String).flatMap { Data(base64Encoded: $0) })
        let exported = try CloudSettingsSyncEngine.values(payload)
        XCTAssertEqual(exported["home_title"] as? String, "Saved")
        XCTAssertNil(exported["is_incognito"])
        XCTAssertNil(exported["bookmarks"])
        let current: CloudSettingsSyncEngine.Values = ["home_title": "Current"]
        let imported = try target.importData(data, preserving: current)
        XCTAssertEqual(imported.isManual, true)
        XCTAssertEqual(current["home_title"] as? String, "Current", "Import only creates a backup; restore is a separate action")
        XCTAssertEqual(try target.values(for: imported)["home_title"] as? String, "Saved")
    }

    func testClearingManualCopiesPreservesAutomaticInitialAndLegacyFiles() throws {
        let backups = store()
        defer { try? FileManager.default.removeItem(at: backups.directory) }
        let day = Calendar.current.startOfDay(for: Date())
        let initial = try backups.save(["home_title": "Initial"], initial: true, date: day)
        let legacy = try backups.save(["home_title": "Legacy"], date: day.addingTimeInterval(1))
        let legacyURL = backups.directory.appendingPathComponent(legacy.id.uuidString + ".json")
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: legacyURL)) as? [String: Any])
        legacyJSON.removeValue(forKey: "isManual")
        try JSONSerialization.data(withJSONObject: legacyJSON).write(to: legacyURL)
        let automatic = try backups.save(["home_title": "Current"], date: day.addingTimeInterval(2))
        let manual = try backups.save(["home_title": "Current"], manual: true, date: day.addingTimeInterval(3))
        XCTAssertNotEqual(manual.id, automatic.id, "A manual copy must not reuse an identical automatic snapshot")
        let existing = try backups.list()
        XCTAssertEqual(existing.first(where: { $0.id == legacy.id })?.isManual, nil)
        let recoveryDays = CloudSettingsBackupStore.recoveryDays(from: existing)
        XCTAssertEqual(recoveryDays.count, 1)
        let recoveryDay = try XCTUnwrap(recoveryDays.first)
        XCTAssertEqual(Set(([recoveryDay.latest] + recoveryDay.earlier).map(\.id)), Set([initial.id, legacy.id, automatic.id]))
        XCTAssertEqual(try backups.values(for: legacy)["home_title"] as? String, "Legacy")
        try backups.deleteManualBackups()
        XCTAssertEqual(Set(try backups.list().map(\.id)), Set([initial.id, legacy.id, automatic.id]))
        XCTAssertEqual(try backups.values(for: automatic)["home_title"] as? String, "Current")
    }

    func testAutomaticRotationDoesNotDeleteManualBackups() throws {
        let backups = store()
        defer { try? FileManager.default.removeItem(at: backups.directory) }
        let initial = try backups.save(["home_title": "Initial"], initial: true, date: Date(timeIntervalSince1970: 0))
        let manual = try backups.save(["home_title": "Manual"], manual: true, date: Date(timeIntervalSince1970: 1))
        for index in 0..<30 {
            let day = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: index + 1, to: initial.createdAt))
            try backups.saveDaily(["home_title": "Auto \(index)"], date: day)
        }
        let recentDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 30, to: initial.createdAt))
        for index in 1...3 {
            try backups.save(["home_title": "Same day \(index)"], date: recentDay.addingTimeInterval(Double(index)))
        }
        let stored = try backups.list()
        XCTAssertTrue(stored.contains { $0.id == initial.id })
        XCTAssertTrue(stored.contains { $0.id == manual.id && $0.isManual == true })
        let automatic = stored.filter { !$0.isInitial && $0.isManual != true }
        let titles = try automatic.map { try XCTUnwrap(backups.values(for: $0)["home_title"] as? String) }
        XCTAssertEqual(automatic.count, 10)
        XCTAssertEqual(titles, ["Same day 3", "Same day 2", "Same day 1"] + (23...29).reversed().map { "Auto \($0)" })
    }

    func testOpeningBackupsPrunesOlderRecoveryCopiesFromPreviousVersions() throws {
        let backups = store()
        defer { try? FileManager.default.removeItem(at: backups.directory) }
        let start = Date(timeIntervalSince1970: 0)
        let initial = try backups.save(["home_title": "Initial"], initial: true, date: start)
        let manual = try backups.save(["home_title": "Manual"], manual: true, date: start)
        let data = try CloudSettingsSyncEngine.propertyList(["home_title": "Legacy"])
        let legacy = try (1...20).map { index in
            let backup = CloudSettingsBackup(id: UUID(), createdAt: start.addingTimeInterval(Double(index)),
                                             propertyList: data, isInitial: false)
            try JSONEncoder().encode(backup)
                .write(to: backups.directory.appendingPathComponent(backup.id.uuidString + ".json"))
            return backup
        }

        let retained = Set(legacy.suffix(10).map(\.id) + [initial.id, manual.id])
        XCTAssertEqual(Set(try backups.listRetainedBackups().map(\.id)), retained)
        XCTAssertEqual(Set(try backups.list().map(\.id)), retained)
    }

    func testOlderScopePreservesNewSettingsButHonorsExplicitMissingKeys() throws {
        let backups = store(); defer { try? FileManager.default.removeItem(at: backups.directory) }
        let original = try backups.save(["home_title": "Older"])
        let exported = try backups.exportData(for: original)
        let oldFormat = try changed(exported) { object in
            object["includedKeys"] = ["home_title", "home_subtitle", "show_top_search_bar", "keep_fullscreen_browsing"]
            object["propertyList"] = try CloudSettingsSyncEngine.propertyList([
                "home_title": "Older", "show_top_search_bar": true, "keep_fullscreen_browsing": true
            ]).base64EncodedString()
        }
        let imported = try backups.importData(oldFormat, preserving: [
            "home_title": "Current", "home_subtitle": "Explicitly reset", VideoPlaybackPreferences.holdSpeedKey: 2.5,
            "is_incognito": true
        ])
        let values = try backups.values(for: imported)
        XCTAssertEqual(values["home_title"] as? String, "Older")
        XCTAssertNil(values["home_subtitle"], "The old format explicitly included this missing/default setting")
        XCTAssertNil(values["show_top_search_bar"])
        XCTAssertNil(values["keep_fullscreen_browsing"])
        XCTAssertEqual(values[VideoPlaybackPreferences.holdSpeedKey] as? Double, 2.5,
                       "An older exporting version cannot reset settings it did not know")
        XCTAssertNil(values["is_incognito"])
    }

    func testValidImportCanReplaceInvalidCurrentValuesInsideItsScope() throws {
        let backups = store(); defer { try? FileManager.default.removeItem(at: backups.directory) }
        let original = try backups.save(["home_title": "Recovered", VideoPlaybackPreferences.holdSpeedKey: 2.5])
        let data = try backups.exportData(for: original)
        let imported = try backups.importData(data, preserving: [
            "home_title": 42, VideoPlaybackPreferences.holdSpeedKey: "invalid current preference"
        ])
        let restored = try backups.values(for: imported)
        XCTAssertEqual(restored["home_title"] as? String, "Recovered")
        XCTAssertEqual(restored[VideoPlaybackPreferences.holdSpeedKey] as? Double, 2.5)
    }

    func testUnsupportedVersionsScopesAndInvalidValuesLeaveExistingBackupsUntouched() throws {
        let backups = store(); defer { try? FileManager.default.removeItem(at: backups.directory) }
        let existing = try backups.save(["home_title": "Only good copy"], initial: true)
        let exported = try backups.exportData(for: existing)
        let invalid = try [
            changed(exported) { $0["version"] = 99 },
            changed(exported) { $0["format"] = "another-app" },
            changed(exported) { $0["scope"] = "bookmarks" },
            changed(exported) { $0["includedKeys"] = ["is_incognito"] },
            changed(exported) { $0["includedKeys"] = ["home_title", "home_title"] },
            changed(exported) { $0["propertyList"] = try CloudSettingsSyncEngine.propertyList(["home_title": 42]).base64EncodedString() },
            changed(exported) { $0["propertyList"] = try CloudSettingsSyncEngine.propertyList([VideoPlaybackPreferences.holdSpeedKey: "2.5"]).base64EncodedString() },
            changed(exported) { $0["propertyList"] = try CloudSettingsSyncEngine.propertyList([VideoPlaybackPreferences.holdSpeedKey: true]).base64EncodedString() },
            changed(exported) { $0["propertyList"] = try CloudSettingsSyncEngine.propertyList([VideoPlaybackPreferences.holdSpeedKey: 99.0]).base64EncodedString() },
            changed(exported) { $0["propertyList"] = try CloudSettingsSyncEngine.propertyList([VideoPlaybackPreferences.holdSpeedKey: Double.nan]).base64EncodedString() },
            changed(exported) { $0["propertyList"] = Data("corrupt plist".utf8).base64EncodedString() }
        ]
        for data in invalid {
            XCTAssertThrowsError(try backups.importData(data, preserving: ["home_title": "Current"]))
            XCTAssertEqual(try backups.list().map(\.id), [existing.id])
            XCTAssertEqual(try backups.values(for: existing)["home_title"] as? String, "Only good copy")
        }
        XCTAssertThrowsError(try backups.importData(Data(repeating: 0, count: CloudSettingsBackupStore.maximumPortableBackupSize + 1), preserving: [:]))
        XCTAssertEqual(try backups.list().map(\.id), [existing.id])
    }
}
