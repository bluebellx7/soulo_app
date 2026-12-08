import XCTest
@testable import Soulo

final class BrowserAdNavigationTests: XCTestCase {
    func testVerifiedLoaderRuleDoesNotMatchPlayerOrOtherSites() throws {
        let rule = try XCTUnwrap(AdBlockService.defaultBuiltInRules.first { $0.id == "pbpbw-click-ad-loader" })
        let expression = try NSRegularExpression(pattern: rule.pattern)
        func matches(_ address: String) -> Bool {
            expression.firstMatch(in: address, range: NSRange(address.startIndex..., in: address)) != nil
        }
        XCTAssertTrue(matches("https://pbpbw.com/assets/chunks/site-config.js"))
        XCTAssertTrue(matches("https://www.pbpbw.com/assets/chunks/site-config.js?v=2"))
        XCTAssertFalse(matches("https://www.pbpbw.com/assets/chunks/site-render.js"))
        XCTAssertFalse(matches("https://www.pbpbw.com/assets/chunks/site-config.js.map"))
        XCTAssertFalse(matches("https://www.pbpbw.com.evil.test/assets/chunks/site-config.js"))
        XCTAssertEqual(rule.resourceTypes, ["script"])
        XCTAssertEqual(AdBlockService.sanitizedContentBlockerURLFilter(rule.pattern), rule.pattern)
    }

    func testPBPBWCDNClickAdRuleOnlyBlocksTheLoaderOnThatSite() throws {
        let rule = try XCTUnwrap(AdBlockService.defaultBuiltInRules.first { $0.id == "pbpbw-cdn-click-ad-loader" })
        let expression = try NSRegularExpression(pattern: rule.pattern)
        func matches(_ address: String) -> Bool {
            expression.firstMatch(in: address, range: NSRange(address.startIndex..., in: address)) != nil
        }
        XCTAssertTrue(matches("https://static.wafen.ccwu.cc/assets/chunks/site-config.js"))
        XCTAssertTrue(matches("https://static.wafen.ccwu.cc/assets/chunks/site-config.js?v=2"))
        XCTAssertFalse(matches("https://static.wafen.ccwu.cc/assets/chunks/site-render.js"))
        XCTAssertFalse(matches("https://static.wafen.ccwu.cc/assets/chunks/site-config.js.map"))
        XCTAssertFalse(matches("https://pbpbw.com/yingshi/statics/js/stui_default.js"))

        func compiledTrigger(allowlistedHosts: [String] = []) throws -> [String: Any]? {
            for json in AdBlockService.encodedContentRuleLists(allowlistedHosts: allowlistedHosts) {
                let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
                if let trigger = rules.compactMap({ $0["trigger"] as? [String: Any] })
                    .first(where: { ($0["url-filter"] as? String) == rule.pattern }) {
                    return trigger
                }
            }
            return nil
        }
        let trigger = try XCTUnwrap(compiledTrigger())
        XCTAssertEqual(trigger["if-domain"] as? [String], ["*pbpbw.com"])
        XCTAssertEqual(trigger["resource-type"] as? [String], ["script"])
        XCTAssertNil(try compiledTrigger(allowlistedHosts: ["pbpbw.com"]))
    }
}
