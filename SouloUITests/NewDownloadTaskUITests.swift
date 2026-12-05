import XCTest
import CryptoKit

final class NewDownloadTaskUITests: XCTestCase {
    @MainActor
    func testCreateTaskFormValidatesAddressAndCanCancel() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US"]
        app.launch()
        app.open(URL(string: "soulo://downloads")!)
        let create = app.buttons["downloads.new"]
        XCTAssertTrue(create.waitForExistence(timeout: 15), app.debugDescription)
        create.tap()
        let field = app.textFields["downloads.new.address"].exists ? app.textFields["downloads.new.address"] : app.textViews["downloads.new.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.tap(); field.typeText("not-a-link")
        app.buttons["downloads.new.create"].tap()
        XCTAssertTrue(app.staticTexts["Enter a valid download link."].waitForExistence(timeout: 5), app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "new-download-validation"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
    }
}

extension NewDownloadTaskUITests {
    @MainActor
    func testCreateOrdinaryHTTPDownloadFromDownloadsPage() async throws {
        continueAfterFailure = false
        let name = "manual-" + UUID().uuidString + ".txt"
        let server = try DownloadPlaybackHTTPFixture(files: ["/" + name: Data("Manual download fixture".utf8)])
        let root = try await server.start(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US"]
        app.launch(); app.open(URL(string: "soulo://downloads")!)
        XCTAssertTrue(app.buttons["downloads.new"].waitForExistence(timeout: 10))
        app.buttons["downloads.new"].tap()
        let field = app.textFields["downloads.new.address"].exists ? app.textFields["downloads.new.address"] : app.textViews["downloads.new.address"]
        field.tap(); field.typeText(root.appendingPathComponent(name).absoluteString)
        app.buttons["downloads.new.create"].tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.buttons["downloads.new"].waitForExistence(timeout: 10), "The form should close after creating a native task")
        XCTAssertTrue(app.staticTexts["Finished"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }
}


extension NewDownloadTaskUITests {
    @MainActor
    func testMagnetLinkOpeningNewWindowUsesSouloDownloadForm() async throws {
        continueAfterFailure = false
        let magnet = "magnet:?xt=urn:btih:0123456789012345678901234567890123456789&dn=SouloFixture"
        let html = Data("""
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <a href="\(magnet.replacingOccurrences(of: "&", with: "&amp;"))" target="_blank">Open magnet</a>
        """.utf8)
        let server = try DownloadPlaybackHTTPFixture(files: ["/magnet.html": html])
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO"]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents(); route.scheme = "soulo"; route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("magnet.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let link = app.webViews.links["Open magnet"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 12), app.debugDescription)
        link.tap()
        let address = app.descendants(matching: .any)["downloads.new.address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(address.value as? String, magnet)
    }

    @MainActor
    func testTorrentLinkUsesTheOriginalResponseAndOpensFileSelection() async throws {
        continueAfterFailure = false
        let filename = "bt-" + UUID().uuidString + ".txt"
        let checksum = Data(Insecure.SHA1.hash(data: Data("hello".utf8)))
        let metadata = Data("d4:infod6:lengthi5e4:name\(filename.utf8.count):\(filename)12:piece lengthi16384e6:pieces20:".utf8)
            + checksum + Data("ee".utf8)
        let page = Data("""
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <a href="/download?id=sample">Get torrent</a>
        """.utf8)
        let server = try DownloadPlaybackHTTPFixture(
            files: ["/index.html": page, "/download": metadata],
            responseHeaders: ["/download": ["Content-Type": "text/plain", "Content-Disposition": "inline; filename=sample.torrent"]]
        )
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US", "-privacy_https_upgrade_enabled", "NO"]
        app.launch()
        defer { app.terminate() }
        var route = URLComponents()
        route.scheme = "soulo"
        route.host = "open"
        route.queryItems = [URLQueryItem(name: "url", value: root.appendingPathComponent("index.html").absoluteString)]
        app.open(try XCTUnwrap(route.url))
        let link = app.webViews.links["Get torrent"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 12), app.debugDescription)
        link.tap()
        XCTAssertTrue(app.buttons["torrent.file.0"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Choose files to download"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["torrent.speed.hint"].firstMatch.exists)
        XCTAssertEqual(server.receivedRequests.filter { $0.path == "/download" }.count, 1)
    }

    @MainActor
    func testTorrentURLShowsFilesWithoutStartingPayloadAndCanBeRemoved() async throws {
        continueAfterFailure = false
        func bencode(_ value: Any) -> Data {
            if let data = value as? Data { return Data("\(data.count):".utf8) + data }
            if let text = value as? String { return bencode(Data(text.utf8)) }
            if let number = value as? Int { return Data("i\(number)e".utf8) }
            if let list = value as? [Any] { return Data("l".utf8) + list.reduce(Data()) { $0 + bencode($1) } + Data("e".utf8) }
            let map = value as! [String: Any]
            return Data("d".utf8) + map.keys.sorted().reduce(Data()) { $0 + bencode($1) + bencode(map[$1]!) } + Data("e".utf8)
        }
        let name = "TorrentUI-" + UUID().uuidString.prefix(6)
        let files: [[String: Any]] = (0..<32).map { ["length": 5, "path": [String(format: "file-%02d.txt", $0)]] }
        let metadata = bencode(["info": ["name": name, "piece length": 16384,
            "pieces": Data(Insecure.SHA1.hash(data: Data(String(repeating: "hello", count: files.count).utf8))),
            "files": files]])
        let server = try DownloadPlaybackHTTPFixture(files: ["/sample.torrent": metadata])
        let root = try await server.start(); defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: "com.dkluge.Soulo")
        app.launchArguments = ["-app_language", "en-US"]
        app.launch(); app.open(URL(string: "soulo://downloads")!)
        XCTAssertTrue(app.buttons["downloads.new"].waitForExistence(timeout: 10))
        app.buttons["downloads.new"].tap()
        let field = app.textFields["downloads.new.address"].exists ? app.textFields["downloads.new.address"] : app.textViews["downloads.new.address"]
        field.tap(); field.typeText(root.appendingPathComponent("sample.torrent").absoluteString)
        app.buttons["downloads.new.create"].tap()
        let file = app.buttons["torrent.file.0"]
        XCTAssertTrue(file.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Choose files to download"].exists)
        XCTAssertEqual(file.value as? String, "selected")
        app.buttons["torrent.select-all"].tap(); XCTAssertFalse(app.buttons["torrent.start"].isEnabled)
        file.tap(); XCTAssertTrue(app.buttons["torrent.start"].isEnabled)
        let start = app.buttons["torrent.start"]
        XCTAssertTrue(start.isHittable, "Download must be reachable before scrolling through the files")
        let originalFrame = start.frame
        let lastFile = app.buttons["torrent.file.31"]
        for _ in 0..<8 where !lastFile.isHittable { app.swipeUp() }
        XCTAssertTrue(lastFile.isHittable, app.debugDescription)
        XCTAssertTrue(start.isHittable)
        XCTAssertEqual(start.frame.minY, originalFrame.minY, accuracy: 2, "Download stays fixed while the list scrolls")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "torrent-file-selection"; shot.lifetime = .keepAlways; add(shot)
        let detailBar = app.navigationBars["Torrent Download"]
        XCTAssertTrue(detailBar.exists, app.debugDescription)
        detailBar.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.5)).tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        cancel.tap()
        let row = app.cells.containing(.staticText, identifier: String(name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.swipeLeft(); app.buttons["Delete"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts[String(name)].exists)
    }
}
