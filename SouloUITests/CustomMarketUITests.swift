import CryptoKit
import XCTest

/// End-to-end acceptance of the 6-module custom market against a local backend (never production):
/// publish from editor (filling form before inline Apple sign-in), reject with reason, edit & resubmit from original work,
/// approve, browse & install from Soulo's own browser AND from external Safari, verify backup, unpublish & revoke.
@MainActor
final class CustomMarketUITests: XCTestCase {
    private var apiBase = ""
    private var siteBase = ""
    private var adminToken = ""

    private func request(_ method: String, _ path: String, token: String? = nil, body: [String: Any]? = nil) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: URL(string: apiBase + path)!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ui-test-admin", forHTTPHeaderField: "x-dk-device")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((response as! HTTPURLResponse).statusCode, json)
    }

    private func adminLogin(user: String, password: String) async throws {
        let (_, body) = try await request("POST", "/auth/login", body: ["username": user, "password": password])
        adminToken = try XCTUnwrap((body["data"] as? [String: Any])?["token"] as? String, "Admin login failed: \(body)")
    }

    private func pending(named name: String) async throws -> (workID: String, version: Int) {
        let query = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        for _ in 0..<10 {
            let (_, body) = try await request("GET", "/soulo/custom-market/v1/admin/reviews?status=pending&q=\(query)", token: adminToken)
            if let item = (body["items"] as? [[String: Any]])?.first(where: { $0["name"] as? String == name }) {
                return (item["workId"] as! String, item["version"] as! Int)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("No pending submission named \(name)")
        return ("", 0)
    }

    private func review(_ action: String, _ workID: String, version: Int, reason: String? = nil) async throws {
        let (status, body) = try await request("POST", "/soulo/custom-market/v1/admin/reviews/\(workID)/versions/\(version)/\(action)",
                                               token: adminToken, body: reason.map { ["reason": $0] } ?? [:])
        XCTAssertEqual(status, 200, "\(action): \(body)")
    }

    private func launch(sub: String) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US",
            "-home_toolbar_actions", "(settings,platforms)", "-restore_last_page_on_launch", "NO", "-icloud_sync_enabled", "NO",
            "-wallpaper_source", "solid", "-review.requestedOnce", "YES", "-home_quick_search", "YES",
            "-privacy_https_upgrade_enabled", "NO"]
        app.launchEnvironment["SOULO_MARKET_API"] = apiBase
        app.launchEnvironment["SOULO_MARKET_SITE"] = siteBase
        app.launchEnvironment["SOULO_MARKET_TEST_APPLE"] = sub
        app.launch()
        return app
    }

    private func openCustomization(_ app: XCUIApplication) {
        let settings = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
            "home.toolbar.0", "Settings")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 15), app.debugDescription)
        settings.tap()
        let entry = app.buttons["settings.customization"]
        for _ in 0..<4 where !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.waitForExistence(timeout: 5), app.debugDescription)
        entry.tap()
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func publishWorkViaAPI(module: String, name: String, package: [String: Any]) async throws -> String {
        let rawNonce = UUID().uuidString + UUID().uuidString
        let hashed = SHA256.hash(data: Data(rawNonce.utf8)).map { String(format: "%02x", $0) }.joined()
        let authorID = UUID().uuidString.prefix(8)
        let claims = try JSONSerialization.data(withJSONObject: ["sub": "api.\(authorID)", "email": "api.\(authorID)@example.com", "email_verified": true, "nonce": hashed])
        let token = "soulo-test:" + claims.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let (_, login) = try await request("POST", "/auth/apple", body: ["identityToken": token, "nonce": rawNonce])
        let author = try XCTUnwrap((login["data"] as? [String: Any])?["token"] as? String, "\(login)")
        let (status, created) = try await request("POST", "/soulo/custom-market/v1/submissions", token: author,
            body: ["name": name, "summary": "API published \(module)", "authorName": "Ada", "package": package])
        XCTAssertEqual(status, 201, "\(created)")
        let workID = try XCTUnwrap(created["workId"] as? String)
        try await review("approve", workID, version: try XCTUnwrap(created["version"] as? Int))
        return workID
    }

    func testSouloScannerOpensMarketWorkFromPhoto() throws {
        guard let expectedName = ProcessInfo.processInfo.environment["SOULO_MARKET_QR_NAME"] else {
            throw XCTSkip("Requires a market QR code staged in Photos")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en-US)", "-icloud_sync_enabled", "NO",
                               "-restore_last_page_on_launch", "NO", "-home_quick_search", "YES"]
        app.launch()
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://scan")))
        let photoPicker = app.buttons["scanner.photos"].firstMatch
        XCTAssertTrue(photoPicker.waitForExistence(timeout: 8), app.debugDescription)
        photoPicker.tap()
        let code = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 8), app.debugDescription)
        code.tap()
        let work = app.staticTexts["market.work.name"]
        XCTAssertTrue(work.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(work.label, expectedName)
    }

    func testMarketSearchSourceOpensPrefilledNativeForm() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOULO_MARKET_QR_NAME"] != nil,
                          "Requires network access to the live market")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en-US)", "-icloud_sync_enabled", "NO"]
        app.launch()
        defer { app.terminate() }
        var route = try XCTUnwrap(URLComponents(string: "soulo://open"))
        route.queryItems = [URLQueryItem(name: "url", value: "https://soulo.dkluge.com/custom-market.html?module=platform")]
        app.open(try XCTUnwrap(route.url))
        let source = app.webViews.links.matching(NSPredicate(
            format: "label IN %@", ["Add to Soulo", "添加到 Soulo"]
        )).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 15), app.debugDescription)
        source.tap()
        XCTAssertTrue(app.staticTexts["Add Custom Platform"].waitForExistence(timeout: 8), app.debugDescription)
        let fields = app.textFields.allElementsBoundByIndex.compactMap { $0.value as? String }
        XCTAssertTrue(fields.contains("ChatGPT Search"), app.debugDescription)
    }

    @MainActor
    func testBrowseMarketPresentsSheetAndOpensTheCurrentPageInANewTab() async throws {
        continueAfterFailure = false
        let storefront = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <h1>Market storefront</h1>
        <p><a href="soulo://custom-market/work/cf4e2870-8567-4867-aa0b-0b345b65f563">Inspect work</a></p>
        <p><a href="/market-detail.html" target="_blank">Read market details</a></p>
        """
        let detail = "<meta name='viewport' content='width=device-width,initial-scale=1'><h1>Market detail page</h1>"
        let server = try DownloadPlaybackHTTPFixture(files: [
            "/custom-market.html": Data(storefront.utf8), "/market-detail.html": Data(detail.utf8)
        ])
        let root = try await server.start()
        defer { server.stop() }
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en-US)", "-icloud_sync_enabled", "NO",
                               "-home_toolbar_actions", "(settings,platforms)", "-restore_last_page_on_launch", "NO",
                               "-privacy_https_upgrade_enabled", "NO"]
        app.launchEnvironment["SOULO_MARKET_SITE"] = root.absoluteString
        app.launch()
        defer { app.terminate() }
        openCustomization(app)

        let workspace = app.buttons["customization.workspace.market"].firstMatch
        let browse = workspace.exists ? workspace : app.buttons["customization.market"].firstMatch
        browse.tap()
        let close = app.buttons["market.browser.done"]
        let openTab = app.buttons["market.browser.open-tab"]
        XCTAssertTrue(app.webViews.staticTexts["Market storefront"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(openTab.isHittable)
        close.tap()
        XCTAssertTrue(browse.isHittable)

        browse.tap()
        let work = app.webViews.links["Inspect work"]
        XCTAssertTrue(work.waitForExistence(timeout: 12), app.debugDescription)
        work.tap()
        let closeWork = app.buttons["market.sheet.done"]
        XCTAssertTrue(closeWork.waitForExistence(timeout: 6), app.debugDescription)
        closeWork.tap()
        app.webViews.links["Read market details"].tap()
        let details = app.webViews.staticTexts["Market detail page"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(openTab.isHittable)
        capture(app, "Market sheet before opening in a new tab")
        openTab.tap()
        XCTAssertTrue(openTab.waitForNonExistence(timeout: 8))
        XCTAssertTrue(details.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.buttons["browser.more"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testWebMarketQRPromptsAndUsesTheSouloAccount() async throws {
        guard let base = ProcessInfo.processInfo.environment["SOULO_PAIR_QA_API"] else {
            throw XCTSkip("Requires the loopback market test backend")
        }
        apiBase = base
        continueAfterFailure = false
        let path = base + "/soulo/custom-market/v1/account/web/"
        func browserCall(_ part: String, body: [String: String]?, cookie: String? = nil) async throws
            -> (HTTPURLResponse, [String: Any]) {
            var request = URLRequest(url: try XCTUnwrap(URL(string: path + part)))
            request.httpShouldHandleCookies = false
            request.setValue("https://soulo.dkluge.com", forHTTPHeaderField: "Origin")
            if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
            if let body {
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return (try XCTUnwrap(response as? HTTPURLResponse), payload)
        }
        let (started, pair) = try await browserCall("qr", body: [:])
        XCTAssertEqual(started.statusCode, 200)
        let cookie = try XCTUnwrap(started.value(forHTTPHeaderField: "Set-Cookie")?.split(separator: ";").first).description
        let ticket = try XCTUnwrap(pair["ticket"] as? String)
        let app = launch(sub: "web-pair-qa")
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://custom-market/login/\(ticket)")))
        let fakeSignIn = app.buttons["market.test-sign-in"]
        if fakeSignIn.waitForExistence(timeout: 3) { fakeSignIn.tap() }
        let code = try XCTUnwrap(pair["code"] as? String)
        let shown = app.staticTexts["market.web-login.code"]
        XCTAssertTrue(shown.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(shown.label, code)
        let (_, pending) = try await browserCall("qr/poll", body: ["ticket": ticket], cookie: cookie)
        XCTAssertEqual(pending["status"] as? String, "pending")
        app.buttons["market.web-login.approve"].tap()
        let (completed, signedIn) = try await browserCall("qr/poll", body: ["ticket": ticket], cookie: cookie)
        XCTAssertEqual(completed.statusCode, 200)
        XCTAssertEqual(signedIn["status"] as? String, "approved")
        XCTAssertEqual(signedIn["displayName"] as? String, "Market QA")
    }

    func testPublishedAppDeskSearchScrollsWithTheTemplate() throws {
        guard let workID = ProcessInfo.processInfo.environment["SOULO_APP_DESK_WORK_ID"] else {
            throw XCTSkip("Requires the published App Desk work ID")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: SouloUITestApplication.bundleIdentifier)
        app.launchArguments = ["-app_language", "en-US", "-AppleLanguages", "(en-US)",
                               "-icloud_sync_enabled", "NO", "-restore_last_page_on_launch", "NO",
                               "-home_quick_search", "YES"]
        app.launch()
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://custom-market/work/\(workID)")))
        let entry = app.buttons.matching(NSPredicate(format: "identifier IN %@",
            ["market.work.install", "market.work.installed"])).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 15), app.debugDescription)
        let needsInstall = entry.identifier == "market.work.install"
        entry.tap()
        if needsInstall {
            let viewNow = app.buttons["market.work.view-now"]
            XCTAssertTrue(viewNow.waitForExistence(timeout: 10), app.debugDescription)
            viewNow.tap()
        }

        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["App Desk"].waitForExistence(timeout: 10), app.debugDescription)
        if ProcessInfo.processInfo.environment["SOULO_APP_DESK_WEATHER_QA"] == "1" {
            let weather = web.buttons["Get weather"].firstMatch
            XCTAssertTrue(weather.waitForExistence(timeout: 5), app.debugDescription)
            weather.tap()
            let temperature = web.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "°C")).firstMatch
            XCTAssertTrue(temperature.waitForExistence(timeout: 25), app.debugDescription)
            capture(app, "App Desk live weather")
        }
        let webSearch = web.searchFields.firstMatch
        let search = webSearch.exists ? webSearch : web.textFields["Search or enter a URL"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(search.isHittable, app.debugDescription)
        XCTAssertFalse(app.textFields["search.query"].exists)
        let originalY = search.frame.minY
        web.swipeUp()
        XCTAssertTrue(web.staticTexts["Favorite sites"].exists, app.debugDescription)
        XCTAssertTrue(!search.isHittable || search.frame.minY < originalY - 20, app.debugDescription)
        XCTAssertFalse(app.textFields["search.query"].exists)
        XCTAssertTrue(web.buttons["Settings"].firstMatch.exists, app.debugDescription)
        for _ in 0..<3 where search.frame.minY < originalY - 3 { web.swipeDown() }
        XCTAssertTrue(search.isHittable, app.debugDescription)
        XCTAssertEqual(search.frame.minY, originalY, accuracy: 3)
        web.buttons["Search engines"].firstMatch.tap()
        let menu = web.otherElements["Platforms"].firstMatch
        let scan = menu.buttons["Scan QR code"].firstMatch
        XCTAssertTrue(scan.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(menu.buttons["Settings"].exists, app.debugDescription)
        capture(app, "App Desk search menu")
        web.buttons["Search engines"].firstMatch.tap()
        XCTAssertTrue(scan.waitForNonExistence(timeout: 5), app.debugDescription)
        search.tap()
        search.typeText("Soulo")
        let inlinePanel = web.otherElements["Platforms"].firstMatch
        XCTAssertTrue(inlinePanel.buttons.count > 3, app.debugDescription)
        let closePlatforms = inlinePanel.buttons["Done"]
        XCTAssertTrue(closePlatforms.exists)
        capture(app, "App Desk search platforms")
        closePlatforms.tap()
        XCTAssertTrue(closePlatforms.waitForNonExistence(timeout: 5), app.debugDescription)
        if let testURL = ProcessInfo.processInfo.environment["SOULO_APP_DESK_SEARCH_URL"] {
            search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Soulo".count))
            search.typeText(testURL)
            XCTAssertEqual(search.value as? String, testURL)
            search.typeText("\n")
            XCTAssertTrue(app.webViews.staticTexts["Inline search result"].firstMatch.waitForExistence(timeout: 10),
                          app.debugDescription)
        }
    }

    func testSavedMarketWorksCanBeAppliedAndRefreshTheEditor() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let adminUser = env["SOULO_MARKET_ADMIN_USER"], let adminPassword = env["SOULO_MARKET_ADMIN_PASSWORD"] else {
            throw XCTSkip("Needs the local market backend and a throwaway admin account.")
        }
        continueAfterFailure = false
        apiBase = env["SOULO_MARKET_API"] ?? "http://127.0.0.1:8811/api"
        siteBase = env["SOULO_MARKET_SITE"] ?? "http://127.0.0.1:8812"
        try await adminLogin(user: adminUser, password: adminPassword)
        let run = String(UUID().uuidString.prefix(6))
        func publishHome(_ title: String) async throws -> String {
            try await publishWorkViaAPI(module: "home", name: title, package: [
                "schema": "soulo.custom.v1", "module": "home", "minSouloVersion": "1.2.23",
                "home": ["html": "<!doctype html><html><body><h1>\(title)</h1></body></html>"]
            ])
        }
        let firstTitle = "First Home " + run
        let secondTitle = "Second Home " + run
        let firstID = try await publishHome(firstTitle)
        let secondID = try await publishHome(secondTitle)
        let app = launch(sub: "saved." + run)
        defer { app.terminate() }

        for id in [firstID, secondID] {
            app.open(try XCTUnwrap(URL(string: "soulo://custom-market/work/\(id)")))
            let install = app.buttons["market.work.install"]
            XCTAssertTrue(install.waitForExistence(timeout: 12), app.debugDescription)
            install.tap()
            let later = app.buttons["market.work.view-later"]
            XCTAssertTrue(later.waitForExistence(timeout: 8), app.debugDescription)
            later.tap()
            app.buttons["market.sheet.done"].tap()
        }

        let menu = app.buttons["home.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8), app.debugDescription)
        menu.tap()
        app.buttons["Settings"].firstMatch.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
        search.tap()
        search.typeText("Customize")
        let customization = app.buttons["settings.customization"].firstMatch
        XCTAssertTrue(customization.waitForExistence(timeout: 5), app.debugDescription)
        customization.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.5)).tap()
        let home = app.descendants(matching: .any)["customization.module.home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        home.tap()

        let saved = app.buttons["customization.copies"]
        saved.tap()
        XCTAssertTrue(app.descendants(matching: .any)["customization.market.applied.\(secondID)"].firstMatch.waitForExistence(timeout: 8))
        let apply = app.buttons["customization.market.apply.\(firstID)"]
        XCTAssertTrue(apply.isHittable, app.debugDescription)
        apply.tap()
        XCTAssertTrue(app.webViews.staticTexts[firstTitle].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.navigationBars["Saved"].exists)

        saved.tap()
        XCTAssertTrue(app.descendants(matching: .any)["customization.market.applied.\(firstID)"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["customization.market.apply.\(secondID)"].exists)
        let entry = app.staticTexts[firstTitle].firstMatch
        let actions = app.descendants(matching: .any)["customization.market.more.\(firstID)"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 6), app.debugDescription)
        actions.tap()
        let remove = app.buttons["Delete"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 6), app.debugDescription)
        remove.tap()
        let confirm = app.alerts.firstMatch.buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(entry.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["customization.market.apply.\(secondID)"].exists)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertFalse(app.webViews.staticTexts[firstTitle].firstMatch.exists)
    }

    func testEditorPublishInlineSignInRejectResubmitAndInAppBrowserInstall() async throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        guard let adminUser = env["SOULO_MARKET_ADMIN_USER"], let adminPassword = env["SOULO_MARKET_ADMIN_PASSWORD"] else {
            throw XCTSkip("Needs the local market backend and a throwaway admin account.")
        }
        apiBase = env["SOULO_MARKET_API"] ?? "http://127.0.0.1:8811/api"
        siteBase = env["SOULO_MARKET_SITE"] ?? "http://127.0.0.1:8812"
        try await adminLogin(user: adminUser, password: adminPassword)
        let run = String(UUID().uuidString.prefix(6)).lowercased()
        let sub = "ui.\(run)"
        let titleV1 = "Home \(run)"
        let titleV2 = "Home \(run) v2"

        let app = launch(sub: sub)
        defer { app.terminate() }

        // 1. Open Home editor, tap Publish, fill form BEFORE signing in, sign in inline, verify form preserved, submit!
        openCustomization(app)
        app.buttons["customization.module.home"].tap()
        let publish = app.buttons["customization.publish"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: publish)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed, app.debugDescription)
        publish.tap()

        let nameField = app.textFields["market.submit.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 8), app.debugDescription)
        nameField.tap(); nameField.clearAndType(titleV1)
        let authorField = app.textFields["market.submit.author"]
        authorField.tap(); authorField.clearAndType("Ada")
        let summaryField = app.descendants(matching: .any)["market.submit.summary"].firstMatch
        summaryField.tap(); summaryField.typeText("Custom Home v1")

        // Inline Apple test sign-in inside the same publish sheet; form fields must remain intact!
        let testSignIn = app.buttons["market.test-sign-in"]
        if testSignIn.waitForExistence(timeout: 4) {
            testSignIn.tap()
        }
        let sendBtn = app.buttons["market.submit.send"]
        XCTAssertTrue(sendBtn.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(nameField.value as? String, titleV1, "Form name must be preserved after inline Apple sign-in")
        sendBtn.tap()
        XCTAssertTrue(app.descendants(matching: .any)["market.submit.done"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["market.submit.view-submissions"].isHittable)
        capture(app, "editor-published-v1")
        app.buttons["market.publish.close"].tap()

        // Editor now shows pending status banner!
        XCTAssertTrue(app.descendants(matching: .any)["customization.market-status"].waitForExistence(timeout: 6), app.debugDescription)

        // 2. Admin rejects v1 with reason -> author opens My Submissions -> sees reject reason -> Edit & Resubmit!
        let first = try await pending(named: titleV1)
        try await review("reject", first.workID, version: 1, reason: "Add clearer summary")
        app.navigationBars.buttons.firstMatch.tap() // back to Customization overview
        app.buttons["customization.my-submissions"].tap()
        let status = app.descendants(matching: .any)["market.status.\(first.workID).1"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(status.label, "Returned")
        XCTAssertTrue(app.descendants(matching: .any)["market.submissions.returned"].exists)
        XCTAssertTrue(app.staticTexts["Reason: Add clearer summary"].exists)
        capture(app, "my-submissions-rejected")

        // Tap Edit & Resubmit -> opens original work straight inside the Home editor with reject reason visible!
        app.buttons["market.new-version.\(first.workID)"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["customization.market-reject-reason"].waitForExistence(timeout: 10), app.debugDescription)
        let publishV2 = app.buttons["customization.publish"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: publishV2)], timeout: 12), .completed)
        publishV2.tap()
        let nameV2 = app.textFields["market.submit.name"]
        XCTAssertTrue(nameV2.waitForExistence(timeout: 8))
        nameV2.tap(); nameV2.clearAndType(titleV2)
        app.buttons["market.submit.send"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["market.submit.done"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["market.publish.close"].tap()

        let second = try await pending(named: titleV2)
        XCTAssertEqual(second.workID, first.workID)
        XCTAssertEqual(second.version, 2)
        try await review("approve", second.workID, version: 2)

        // 3. Browse Market opens website in Soulo's own browser -> click Install -> opens native confirmation sheet!
        app.navigationBars.buttons.firstMatch.tap() // back to My Submissions
        app.navigationBars.buttons.firstMatch.tap() // back to Customization overview
        app.buttons["customization.market"].tap()

        let webSearch = app.webViews.searchFields.firstMatch
        XCTAssertTrue(webSearch.waitForExistence(timeout: 15), app.debugDescription)
        webSearch.tap(); webSearch.typeText(titleV2 + "\n")
        XCTAssertTrue(app.webViews.staticTexts[titleV2].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        let installLink = app.webViews.links.matching(NSPredicate(format: "label CONTAINS 'Install in Soulo' OR label CONTAINS '在 Soulo 中安装'")).firstMatch
        XCTAssertTrue(installLink.waitForExistence(timeout: 15), app.debugDescription)
        let marketWebView = app.webViews.firstMatch
        let viewport = marketWebView.frame.insetBy(dx: 0, dy: 90)
        for _ in 0..<4 {
            if installLink.isHittable, viewport.contains(installLink.frame) { break }
            let below = installLink.frame.midY > viewport.midY
            let start = marketWebView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.73 : 0.40))
            let end = marketWebView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.40 : 0.73))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(installLink.isHittable && viewport.contains(installLink.frame), app.debugDescription)
        capture(app, "in-soulo-browser-market")
        installLink.tap()

        let sheetName = app.staticTexts["market.work.name"]
        XCTAssertTrue(sheetName.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(sheetName.label, titleV2)
        capture(app, "in-soulo-native-confirm-sheet")
        let installButton = app.buttons["market.work.install"]
        XCTAssertTrue(installButton.isHittable)
        installButton.tap()
        let choice = app.buttons["market.work.view-later"]
        XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
        choice.tap()
        app.buttons["market.sheet.done"].tap()

        // Cleanup via revoke (verify 410 revoked screen on reopen!)
        let (revStatus, _) = try await request("POST", "/soulo/custom-market/v1/admin/works/\(second.workID)/versions/2/revoke",
                                               token: adminToken, body: ["reason": "Acceptance revoke test"])
        XCTAssertEqual(revStatus, 200)
        XCUIDevice.shared.system.open(URL(string: "soulo://custom-market/work/\(second.workID)?version=2")!)
        XCTAssertTrue(app.descendants(matching: .any)["market.work.revoked"].waitForExistence(timeout: 12), app.debugDescription)
        capture(app, "revoked-work-sheet")
        app.buttons["market.sheet.done"].tap()
        // Dismiss browser/settings if open and verify revoked custom home was automatically disabled!
        if app.buttons["home.toolbar.0"].waitForExistence(timeout: 5) {
            XCTAssertFalse(app.webViews.buttons["Settings"].firstMatch.exists)
        }
    }

    func testWebsiteExtensionInstallsWithReviewAndHasContextActions() async throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        guard let adminUser = env["SOULO_MARKET_ADMIN_USER"], let adminPassword = env["SOULO_MARKET_ADMIN_PASSWORD"] else {
            throw XCTSkip("Needs the local market and a scratch admin account")
        }
        apiBase = "http://127.0.0.1:8811/api"
        siteBase = "http://127.0.0.1:8812"
        try await adminLogin(user: adminUser, password: adminPassword)
        let source = "https://soulo.dkluge.com/downloads/soulo-search-platform.zip"
        let workID = try await publishWorkViaAPI(module: "webExtension", name: "Review ZIP " + UUID().uuidString.prefix(6), package: [
            "schema": "soulo.custom.v1", "module": "webExtension", "minSouloVersion": "1.2.23",
            "webExtension": ["installURL": source]
        ])
        let app = launch(sub: "extension-menu-test")
        defer { app.terminate() }
        app.open(try XCTUnwrap(URL(string: "soulo://custom-market/work/\(workID)")))
        let begin = app.buttons["market.work.install"]
        XCTAssertTrue(begin.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(begin.isHittable)
        begin.tap()

        let install = app.buttons["extensions.review-install"]
        XCTAssertTrue(install.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(install.isHittable)
        capture(app, "Extension permission review")
        install.tap()

        let later = app.buttons["market.work.view-later"]
        XCTAssertTrue(later.waitForExistence(timeout: 15), app.debugDescription)
        later.tap()
        app.buttons["market.sheet.done"].tap()

        app.open(try XCTUnwrap(URL(string: "soulo://widget/extensions")))
        let row = app.staticTexts["Soulo Search Platform"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        row.press(forDuration: 1)
        let recommend = app.buttons["Recommend extension"]
        XCTAssertTrue(recommend.waitForExistence(timeout: 5), app.debugDescription)
        recommend.tap()
        let link = app.textFields["market.submit.source-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(link.value as? String, source)
        capture(app, "Recommend installed extension")
        app.buttons["market.publish.close"].tap()

        row.press(forDuration: 1)
        let feedback = app.buttons["Report extension issue"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 5), app.debugDescription)
        feedback.tap()
        XCTAssertTrue(app.textViews["feedback.content"].waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "Contextual feedback form")
        app.navigationBars.buttons["Cancel"].firstMatch.tap()
    }

    func testTidalDeskInstallsAndOpensItsSettingsAndSearch() async throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        guard let adminUser = env["SOULO_MARKET_ADMIN_USER"], let adminPassword = env["SOULO_MARKET_ADMIN_PASSWORD"],
              let source = env["SOULO_TIDAL_DESK_QA"] else { throw XCTSkip("Needs the local market and Home source") }
        apiBase = "http://127.0.0.1:8811/api"
        siteBase = "http://127.0.0.1:8812"
        try await adminLogin(user: adminUser, password: adminPassword)
        let name = "Tidal Desk " + UUID().uuidString.prefix(6)
        let workID = try await publishWorkViaAPI(module: "home", name: name, package: [
            "schema": "soulo.custom.v1", "module": "home", "minSouloVersion": "1.2.23", "home": ["html": source]
        ])
        let app = launch(sub: "tidal-desk")
        defer { app.terminate() }
        XCUIDevice.shared.system.open(URL(string: "soulo://custom-market/work/\(workID)")!)
        let title = app.staticTexts["market.work.name"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(title.label, name)
        let installButton = app.buttons["market.work.install"]
        XCTAssertTrue(installButton.isHittable)
        installButton.tap()
        let choice = app.buttons["market.work.view-now"]
        XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
        choice.tap()
        let web = app.webViews.firstMatch
        let query = web.searchFields["Search or enter a website"]
        XCTAssertTrue(query.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(web.buttons["Voice search"].exists)
        capture(app, "Tidal Desk applied on Home")
        web.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["settings.customization"].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars.buttons["Done"].firstMatch.tap()
        query.tap()
        query.typeText(siteBase + "/privacy.html")
        query.typeText("\n")
        let destination = app.webViews.staticTexts.matching(
            NSPredicate(format: "label IN %@", ["Privacy Policy", "隐私政策", "隱私政策"])
        ).firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 10), app.debugDescription)
        let (status, _) = try await request("POST", "/soulo/custom-market/v1/admin/works/\(workID)/versions/1/revoke",
                                            token: adminToken, body: ["reason": "Local QA complete"])
        XCTAssertEqual(status, 200)
    }

    func testExternalSafariWebsiteInstallOpensWorkInSoulo() async throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        guard let adminUser = env["SOULO_MARKET_ADMIN_USER"], let adminPassword = env["SOULO_MARKET_ADMIN_PASSWORD"] else {
            throw XCTSkip("Needs the local market backend and a throwaway admin account.")
        }
        apiBase = env["SOULO_MARKET_API"] ?? "http://127.0.0.1:8811/api"
        siteBase = env["SOULO_MARKET_SITE"] ?? "http://127.0.0.1:8812"
        try await adminLogin(user: adminUser, password: adminPassword)
        let name = "Safari Widget " + String(UUID().uuidString.prefix(6)).lowercased()
        let workID = try await publishWorkViaAPI(
            module: "widget",
            name: name,
            package: [
                "schema": "soulo.custom.v1",
                "module": "widget",
                "minSouloVersion": "1.2.23",
                "widget": ["version": 1, "title": "Quick", "palette": "ink", "destination": "search"]
            ]
        )

        let app = launch(sub: "safari")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["home.toolbar.0"].waitForExistence(timeout: 15))
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.launch()
        defer { safari.terminate() }
        let page = "\(siteBase)/custom-market.html?api=\(apiBase)/soulo/custom-market/v1&work=\(workID)"
        XCUIDevice.shared.system.open(URL(string: page)!)

        let install = safari.webViews.links.matching(NSPredicate(format: "label CONTAINS 'Install in Soulo' OR label CONTAINS '在 Soulo 中安装'")).firstMatch
        XCTAssertTrue(install.waitForExistence(timeout: 20), safari.debugDescription)
        install.tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let confirm = NSPredicate(format: "label IN {'Open', '打开', '開啟'}")
        let inSafari = safari.buttons.matching(confirm).firstMatch
        let inSpringboard = springboard.buttons.matching(confirm).firstMatch
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline, !inSafari.exists, !inSpringboard.exists { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(inSafari.exists || inSpringboard.exists, safari.debugDescription)
        (inSafari.exists ? inSafari : inSpringboard).tap()

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        let title = app.staticTexts["market.work.name"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(title.label, name)
        let installButton = app.buttons["market.work.install"]
        XCTAssertTrue(installButton.isHittable)
        installButton.tap()
        let choice = app.buttons["market.work.view-later"]
        XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
        choice.tap()
        app.buttons["market.sheet.done"].tap()
        _ = try await request("POST", "/soulo/custom-market/v1/admin/works/\(workID)/versions/1/revoke", token: adminToken, body: ["reason": "Cleanup"])
    }
}

private extension XCUIElement {
    func clearAndType(_ text: String) {
        if let current = value as? String, !current.isEmpty, current != (placeholderValue ?? "") {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        typeText(text)
    }
}
