import XCTest
import UIKit
import SwiftUI
@testable import Soulo

@MainActor
final class BrowserPlatformToolbarTests: XCTestCase {
    private func platform(_ home: String, search: String? = nil) -> SearchPlatform {
        SearchPlatform(id: UUID(), name: home, iconName: "globe", searchURLTemplate: search ?? home,
            homeURL: home, region: .china, isBuiltIn: false, isVisible: true,
            sortOrder: 0, usageCount: 0, isCustom: true)
    }

    func testPlatformDomainsIncludeEveryListedPlatformAndItsSearchHost() {
        let hosts = PlatformBarDomainPolicy.hosts(for: [
            platform("https://www.baidu.com/", search: "https://m.baidu.com/s?wd=%@"),
            platform("https://www.bilibili.com/", search: "https://search.bilibili.com/all?keyword=%@"),
            platform("https://portal.example/start", search: "https://query.example/find?q=%@")
        ])
        for raw in ["https://m.baidu.com/s", "https://www.bilibili.com/video/1",
                    "https://live.bilibili.com/42", "https://query.example/find"] {
            XCTAssertTrue(PlatformBarDomainPolicy.matches(URL(string: raw), hosts: hosts), raw)
        }
        for raw in ["https://baidu.com.evil.test/", "https://notbaidu.com/", "https://other-group.test/"] {
            XCTAssertFalse(PlatformBarDomainPolicy.matches(URL(string: raw), hosts: hosts), raw)
        }
    }

    func testPlatformDomainMatchingKeepsPublicSuffixTenantsAndIPAddressesSeparate() {
        let hosts = PlatformBarDomainPolicy.hosts(for: [
            platform("https://www.google.co.kr/"), platform("https://alice.github.io/"),
            platform("http://127.0.0.1:8080/"), platform("http://[::1]:8080/")
        ])
        for raw in ["https://mobile.google.co.kr/", "https://sub.alice.github.io/", "http://127.0.0.1:9090/", "http://[::1]:9090/"] {
            XCTAssertTrue(PlatformBarDomainPolicy.matches(URL(string: raw), hosts: hosts), raw)
        }
        for raw in ["https://other.co.kr/", "https://bob.github.io/", "http://127.0.0.2/", "http://foo.127.0.0.1/"] {
            XCTAssertFalse(PlatformBarDomainPolicy.matches(URL(string: raw), hosts: hosts), raw)
        }
        XCTAssertFalse(PlatformBarDomainPolicy.matches(URL(string: "webkit-extension://test/page.html"), hosts: hosts))
    }

    func testDomainHighlightUsesCurrentPageAndKeepsSearchSelectionIndependent() {
        let baidu = platform("https://www.baidu.com/"), bilibili = platform("https://www.bilibili.com/")
        let entries = PlatformBarDomainPolicy.entries(for: [baidu, bilibili].map(PlatformBarDomainPolicy.Source.init))
        XCTAssertEqual(PlatformBarDomainPolicy.highlightedPlatformID(for: URL(string: "https://m.bilibili.com/video/1"),
            entries: entries, preferredID: baidu.id), bilibili.id)
        for raw in ["https://bpzhe5.com/", "https://bilibili.com.evil.test/", "webkit-extension://test/downloader.html"] {
            XCTAssertNil(PlatformBarDomainPolicy.highlightedPlatformID(for: URL(string: raw), entries: entries, preferredID: baidu.id))
        }
        XCTAssertNil(PlatformBarDomainPolicy.highlightedPlatformID(for: nil, entries: entries, preferredID: baidu.id))
    }

    func testDomainHighlightPrefersSpecificHostThenSelectedPlatformThenBarOrder() {
        let general = platform("https://example.com/"), docs = platform("https://docs.example.com/"),
            sameDocs = platform("https://docs.example.com/start")
        let entries = PlatformBarDomainPolicy.entries(for: [general, docs, sameDocs].map(PlatformBarDomainPolicy.Source.init))
        let url = URL(string: "https://docs.example.com/article")
        XCTAssertEqual(PlatformBarDomainPolicy.highlightedPlatformID(for: url, entries: entries, preferredID: general.id), docs.id)
        XCTAssertEqual(PlatformBarDomainPolicy.highlightedPlatformID(for: url, entries: entries, preferredID: sameDocs.id), sameDocs.id)
        XCTAssertEqual(PlatformBarDomainPolicy.highlightedPlatformID(for: url, entries: entries, preferredID: nil), docs.id)
    }

    func testPlatformBarFollowsCommittedDomainsWithoutAPageTap() throws {
        let model = WebViewModel()
        let results = try XCTUnwrap(URL(string: "https://www.baidu.com/s?wd=%E4%BA%BA"))
        let relay = try XCTUnwrap(URL(string: "https://m.baidu.com/tc"))
        let definition = try XCTUnwrap(URL(string: "https://zd.souf.com.cn/zi/4eba/"))
        let otherPlatform = try XCTUnwrap(URL(string: "https://m.bilibili.com/video/1"))
        let hosts: Set<String> = ["baidu.com", "bilibili.com"]
        func hidden() -> Bool {
            PlatformBarDomainPolicy.shouldAutoHide(for: model.committedPageURL, hosts: hosts)
        }

        model.updateCurrentURL(results)
        XCTAssertFalse(hidden())
        model.isLoading = true
        model.recordNavigationRequest(definition)
        model.updateCurrentURL(definition, fromObservation: true)
        XCTAssertEqual(model.currentURL, definition)
        XCTAssertFalse(hidden(), "A provisional address must not change the bar")
        model.updateCurrentURL(relay)
        XCTAssertFalse(hidden())
        model.updateCurrentURL(definition)
        XCTAssertTrue(hidden(), "An off-platform document hides the bar regardless of how it opened")
        model.updateCurrentURL(otherPlatform)
        XCTAssertFalse(hidden())
        model.updateCurrentURL(definition)
        XCTAssertTrue(hidden())
        XCTAssertFalse(PlatformBarDomainPolicy.shouldAutoHide(for: model.committedPageURL, hosts: ["zd.souf.com.cn"]))
    }

    func testNeverHideListDecidesAutoHideAndEmptyListHidesEverywhere() throws {
        let defaults = Set(PlatformBarPreferences.defaultNeverHideHosts)
        func hidden(_ raw: String?, _ list: Set<String>) -> Bool {
            PlatformBarDomainPolicy.shouldAutoHide(for: raw.flatMap(URL.init(string:)), hosts: list)
        }
        for raw in ["https://www.baidu.com/s?wd=a", "https://cn.bing.com/search?q=a", "https://www.sogou.com/web",
                    "https://www.so.com/s", "https://www.google.com/search?q=a", "https://yandex.ru/search",
                    "https://search.yahoo.com/search", "https://search.yahoo.co.jp/search", "https://search.brave.com/search"] {
            XCTAssertFalse(hidden(raw, defaults), raw)
        }
        XCTAssertTrue(hidden("https://other.test/", defaults))
        XCTAssertTrue(hidden("https://www.baidu.com/", []))
        XCTAssertFalse(hidden("webkit-extension://test/page.html", []))
        XCTAssertFalse(hidden(nil, []))
    }

    func testNeverHideHostInputAcceptsDomainsAndRejectsGarbage() {
        XCTAssertEqual(PlatformBarDomainPolicy.normalizedHost(from: " WWW.Example.com/path?q=1 "), "example.com")
        XCTAssertEqual(PlatformBarDomainPolicy.normalizedHost(from: "https://m.example.com"), "example.com")
        XCTAssertEqual(PlatformBarDomainPolicy.normalizedHost(from: "localhost"), "localhost")
        XCTAssertEqual(PlatformBarDomainPolicy.normalizedHost(from: "127.0.0.1:8080"), "127.0.0.1")
        XCTAssertEqual(PlatformBarDomainPolicy.normalizedHost(from: "::1"), "::1")
        for raw in ["", "   ", "nodots", "two words.com", "ftp://example.com", "https://"] {
            XCTAssertNil(PlatformBarDomainPolicy.normalizedHost(from: raw), raw)
        }
    }

    func testNeverHideStoreStartsWithSearchEnginesAndKeepsAnEmptyChoice() throws {
        let d = try defaults()
        let store = PlatformBarNeverHideStore(defaults: d)
        XCTAssertNil(d.object(forKey: PlatformBarPreferences.neverHideHostsKey))
        XCTAssertEqual(store.hosts, PlatformBarPreferences.defaultNeverHideHosts)
        for host in ["baidu.com", "bing.com", "sogou.com", "so.com", "google.com", "yandex.com", "yahoo.com", "brave.com"] {
            XCTAssertTrue(store.hosts.contains(host), host)
        }
        let entries = PlatformBarPreferences.neverHideEntries(hosts: store.hosts, platforms: [],
            engineName: { $0.name }, platformName: { $0.name })
        XCTAssertEqual(entries.map(\.title), ["Baidu", "Bing", "Sogou", "360", "Google", "Yandex", "Yahoo", "Brave"])
        for entry in entries { store.remove(entry.hosts) }
        XCTAssertEqual(store.hosts, [])
        XCTAssertEqual(d.stringArray(forKey: PlatformBarPreferences.neverHideHostsKey), [])
        XCTAssertEqual(PlatformBarPreferences.neverHideHosts(in: d), [], "A saved empty list must not fall back to the defaults")
    }

    func testNeverHideStoreNormalizesPersistsAndFollowsExternalChanges() throws {
        let d = try defaults()
        PlatformBarPreferences.setNeverHideHosts([], in: d)
        let store = PlatformBarNeverHideStore(defaults: d)
        XCTAssertEqual(store.hosts, [])
        XCTAssertTrue(store.add("https://www.Zeta.com/a"))
        XCTAssertTrue(store.add("alpha.org"))
        XCTAssertTrue(store.add("zeta.com"))
        XCTAssertFalse(store.add("not a domain"))
        XCTAssertEqual(store.hosts, ["alpha.org", "zeta.com"])
        XCTAssertEqual(d.stringArray(forKey: PlatformBarPreferences.neverHideHostsKey), ["alpha.org", "zeta.com"])

        let platformHosts: Set<String> = ["alpha.org", "www.beta.org", "search.beta.org", "zeta.com"]
        XCTAssertFalse(store.covers(platformHosts))
        XCTAssertFalse(store.covers([]))
        store.add(hosts: ["beta.org", "search.beta.org", "sub.zeta.com"])
        XCTAssertEqual(store.hosts, ["alpha.org", "beta.org", "zeta.com"], "Covered and redundant hosts are not added")
        XCTAssertTrue(store.covers(["alpha.org", "sub.beta.org"]))
        store.remove(["alpha.org", "beta.org"])
        XCTAssertEqual(store.hosts, ["zeta.com"])
        store.remove(["zeta.com"])
        XCTAssertEqual(store.hosts, [])

        // iCloud sync and restores write defaults directly, and may carry invalid entries.
        d.set(["B.example", "bad entry", "a.example", "a.example"], forKey: PlatformBarPreferences.neverHideHostsKey)
        store.reload()
        XCTAssertEqual(store.hosts, ["a.example", "b.example"])
    }

    func testNeverHideEditsUseTheLatestRestoredListBeforeObserverRuns() throws {
        let d = try defaults()
        PlatformBarPreferences.setNeverHideHosts(["old.example"], in: d)
        let store = PlatformBarNeverHideStore(defaults: d)

        PlatformBarPreferences.setNeverHideHosts(["restored.example"], in: d)
        XCTAssertEqual(store.hosts, ["old.example"])
        XCTAssertTrue(store.add("local.example"))
        XCTAssertEqual(store.hosts, ["local.example", "restored.example"])

        PlatformBarPreferences.setNeverHideHosts(["restored.example", "new.example", "local.example"], in: d)
        store.remove(["local.example"])
        XCTAssertEqual(store.hosts, ["new.example", "restored.example"])

        PlatformBarPreferences.setNeverHideHosts(["example.com", "restored.example"], in: d)
        store.add(hosts: ["sub.example.com", "added.example"])
        XCTAssertEqual(store.hosts, ["added.example", "example.com", "restored.example"])
    }

    func testNeverHideEntriesNameHostsAfterEnginesAndPlatforms() {
        let bilibili = platform("https://www.bilibili.com/", search: "https://search.bilibili.com/all?keyword=%@")
        let entries = PlatformBarPreferences.neverHideEntries(
            hosts: ["baidu.com", "yandex.com", "bilibili.com", "example.org"], platforms: [bilibili],
            engineName: { $0.name }, platformName: { _ in "Bili" })
        XCTAssertEqual(entries.map(\.title), ["Baidu", "Bili", "example.org", "yandex.com"],
                       "A partly present engine falls back to plain host rows")
        XCTAssertEqual(entries.first { $0.title == "Bili" }?.detail, "bilibili.com")
        XCTAssertNil(entries.first { $0.title == "example.org" }?.detail)
        XCTAssertEqual(PlatformBarDomainPolicy.minimalHosts(["a.com", "x.a.com", "b.org"]), ["a.com", "b.org"])
    }

    func testNeverHideListSyncsWithICloudSettings() throws {
        XCTAssertTrue(CloudSyncService.syncedKeys.contains(PlatformBarPreferences.neverHideHostsKey))
        let d = try defaults()
        PlatformBarPreferences.setNeverHideHosts(["b.example", "a.example"], in: d)
        let values = CloudSettingsSyncEngine.snapshot(d)
        XCTAssertEqual(values[PlatformBarPreferences.neverHideHostsKey] as? [String], ["a.example", "b.example"])
    }

    func testInitialAndNonWebDocumentsKeepPlatformBar() throws {
        for url in [nil, URL(string: "about:blank"), URL(string: "webkit-extension://test/downloader.html")] {
            XCTAssertFalse(PlatformBarDomainPolicy.shouldAutoHide(for: url, hosts: ["baidu.com"]))
        }
        let model = WebViewModel()
        let saved = try XCTUnwrap(URL(string: "https://outside.test/"))
        model.loadCachedURL(saved)
        XCTAssertTrue(PlatformBarDomainPolicy.shouldAutoHide(for: model.committedPageURL, hosts: ["baidu.com"]))
    }

    private func defaults() throws -> UserDefaults {
        let name = "PlatformToolbar." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testVisibilityDefaultsPreserveExistingAutoHidePreference() throws {
        let d = try defaults()
        XCTAssertTrue(PlatformBarPreferences.isVisible(in: d))
        XCTAssertNil(d.object(forKey: PlatformBarPreferences.visibilityKey))
        d.set(true, forKey: "auto_hide_platform_bar")
        XCTAssertTrue(PlatformBarPreferences.autoHides(in: d))
        d.set(false, forKey: PlatformBarPreferences.visibilityKey)
        XCTAssertFalse(PlatformBarPreferences.autoHides(in: d))
        XCTAssertTrue(d.bool(forKey: "auto_hide_platform_bar"))
        d.set(true, forKey: PlatformBarPreferences.visibilityKey)
        XCTAssertTrue(PlatformBarPreferences.autoHides(in: d))
    }

    func testBrowsingSwitchesRoundTripInAllToolbarPositions() throws {
        let d = try defaults(), service = BrowserToolbarConfigurationService(defaults: d)
        let switches: [BrowserToolbarAction] = [.blockImages, .keepScreenAwake, .videoTools]
        XCTAssertEqual(service.actions, BrowserToolbarConfigurationService.defaultActions)
        XCTAssertEqual(service.moreActions, BrowserToolbarConfigurationService.defaultMoreActions)
        for action in switches {
            XCTAssertFalse(action.requiresPage)
            XCTAssertNotEqual(action.localizedTitle, action.titleKey)
            XCTAssertNotNil(UIImage(systemName: action.systemImage))
            XCTAssertNotNil(UIImage(systemName: action.systemImage + ".fill"))
            service.save(actions: [action, .back, .tabs, .more], addressAction: action,
                         moreActions: switches, leadingAction: action)
            let restored = BrowserToolbarConfigurationService(defaults: d)
            XCTAssertEqual(restored.actions[0], action)
            XCTAssertEqual(restored.addressAction, action)
            XCTAssertEqual(restored.leadingAction, action)
            XCTAssertEqual(Array(restored.moreActions.prefix(3)), switches)
        }
    }

    func testMoreAndToolbarEditsAndResetsAreIndependent() throws {
        let d = try defaults(), service = BrowserToolbarConfigurationService(defaults: d)
        XCTAssertEqual(service.moreActions, BrowserToolbarConfigurationService.defaultMoreActions)
        XCTAssertNil(d.object(forKey: BrowserToolbarConfigurationService.moreActionsKey))
        service.save(actions: [.platforms, .newTab, .tabs, .more], addressAction: .reload,
                     moreActions: [.platforms, .none, .downloads])
        let more = service.moreActions
        service.reset()
        XCTAssertEqual(service.moreActions, more)
        service.save(actions: [.platforms, .back, .tabs, .more], addressAction: .platforms)
        service.resetMoreActions()
        XCTAssertEqual(service.actions, [.platforms, .back, .tabs, .more])
        XCTAssertEqual(service.addressAction, .platforms)
        XCTAssertFalse(BrowserToolbarAction.platforms.requiresPage)
        let restored = BrowserToolbarConfigurationService(defaults: d)
        XCTAssertEqual(restored.actions, service.actions)
        XCTAssertEqual(restored.moreActions, BrowserToolbarConfigurationService.defaultMoreActions)
    }

    func testQuickMenuMeasuresLongestRowAndWrapsAtAvailableWidth() {
        func measure(_ labels: [String], width: CGFloat = 370, typeSize: DynamicTypeSize = .large) -> CGSize {
            let host = UIHostingController(rootView: BrowserQuickMenu {
                ForEach(labels, id: \.self) { label in
                    BrowserQuickMenuRow(label, symbol: "slider.horizontal.3", id: label) {}
                }
            }.dynamicTypeSize(typeSize))
            return host.sizeThatFits(in: CGSize(width: width, height: 900))
        }

        let short = measure(["工具栏设置"])
        let long = measure(["在新标签页中打开此链接"])
        let both = measure(["工具栏设置", "在新标签页中打开此链接"])
        XCTAssertLessThan(short.width, long.width)
        XCTAssertEqual(both.width, long.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(both.height, short.height + 44)
        let narrow = measure(["在新标签页中打开此链接"], width: 200, typeSize: .accessibility1)
        XCTAssertLessThanOrEqual(narrow.width, 200)
        XCTAssertGreaterThan(narrow.height, long.height)
    }

    func testAutomaticButtonsReserveEditableAddressSpaceWhenEnlarged() {
        for pinned in 0...2 {
            for pair in [true, false] {
                for width in [CGFloat(120), 128, 150, 190, 420] {
                    let (minimum, button) = BrowserChromeLayout.addressSlots(width: width, pinned: pinned, canPair: pair)
                    let dividers = CGFloat(pinned + 1) * BrowserChromeLayout.addressDividerWidth
                    let available = max(width, minimum) - dividers - CGFloat(pinned + (pair ? 2 : 1)) * button
                    XCTAssertGreaterThanOrEqual(available, AppControlMetrics.minimumHitSize)
                    XCTAssertTrue((24...BrowserChromeLayout.addressSlotWidth).contains(button))
                    let outside = 4 * (AppControlMetrics.minimumHitSize + BrowserChromeLayout.toolbarItemSpacing)
                        + 2 * (BrowserChromeLayout.toolbarSidePadding + BrowserChromeLayout.toolbarOuterPadding)
                    XCTAssertLessThanOrEqual(minimum + outside, 375)
                }
            }
        }
    }

    func testAddressTranslationCanCoexistWithVideoAndHonorsPinnedTranslation() throws {
        let service = BrowserToolbarConfigurationService(defaults: try defaults())
        for location in 0...3 {
            service.save(actions: [location == 0 ? .translate : .home, .back, .tabs, .more],
                         addressAction: location == 1 ? .translate : .library,
                         leadingAction: location == 2 ? .translate : .siteInformation, automaticVideo: true)
            XCTAssertEqual(service.addressControls.translationPinned, location != 3)
            XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: true),
                           location == 3 ? [.translate, .pageVideo] : [.pageVideo])
            XCTAssertEqual(service.addressControls.automaticActions(hasVideo: false, offersTranslation: true),
                           location == 3 ? [.translate] : [.reload])
            XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.pageVideo])
            XCTAssertEqual(service.addressControls.automaticActions(hasVideo: false, offersTranslation: false), [.reload])
        }
    }

    func testTranslationStillReplacesReloadWhenAutomaticVideoIsOffOrPinned() throws {
        let service = BrowserToolbarConfigurationService(defaults: try defaults())
        for pinned in [false, true] {
            service.save(actions: [.home, .back, .tabs, .more], addressAction: pinned ? .pageVideo : .library,
                         automaticVideo: pinned)
            XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: true), [.translate])
            XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.reload])
        }
    }

    func testAutomaticVideoPreferencesUseStoredBooleanRepresentationsBeforeDefaults() throws {
        let store = try defaults()
        let video = BrowserToolbarConfigurationService.automaticVideoKey
        let mini = BrowserToolbarConfigurationService.automaticMiniKey
        store.set("NO", forKey: video)
        store.set("YES", forKey: mini)
        let service = BrowserToolbarConfigurationService(defaults: store)
        XCTAssertFalse(service.automaticVideo)
        XCTAssertTrue(service.automaticMini)
        store.set(true, forKey: video)
        store.set(false, forKey: mini)
        service.reloadFromDefaults()
        XCTAssertTrue(service.automaticVideo)
        XCTAssertFalse(service.automaticMini)
        store.set(false, forKey: video)
        store.set(true, forKey: mini)
        service.reloadFromDefaults()
        XCTAssertFalse(service.automaticVideo)
        XCTAssertTrue(service.automaticMini)
        store.removeObject(forKey: video)
        store.removeObject(forKey: mini)
        service.reloadFromDefaults()
        XCTAssertEqual(service.automaticVideo, BrowserToolbarConfigurationService.defaultAutomaticVideo)
        XCTAssertEqual(service.automaticMini, BrowserToolbarConfigurationService.defaultAutomaticMini)
    }

    func testPageVideoReplacesOnlyReloadAndHonorsPlacementAndReset() throws {
        let store = try defaults()
        let service = BrowserToolbarConfigurationService(defaults: store)
        XCTAssertFalse(service.automaticVideo)
        XCTAssertFalse(service.automaticMini)
        XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.reload])
        XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: true), [.translate])
        service.save(actions: service.actions, addressAction: service.addressAction, automaticVideo: true)
        XCTAssertTrue(BrowserToolbarConfigurationService(defaults: store).automaticVideo)
        XCTAssertEqual(service.addressControls.automaticActions(hasVideo: false, offersTranslation: false), [.reload])
        XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.pageVideo])
        for slot in [BrowserToolbarAction.pageVideo, .library, .none] {
            service.save(actions: [.home, .back, .tabs, .more], addressAction: .reload, leadingAction: slot)
            XCTAssertEqual(service.leadingAction, slot)
            XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: false),
                           slot == .pageVideo ? [.reload] : [.pageVideo])
        }
        service.save(actions: [.pageVideo, .back, .tabs, .more], addressAction: .reload, leadingAction: .siteInformation)
        XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.reload])
        service.save(actions: [], addressAction: .pageVideo)
        XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.reload])
        service.reset()
        XCTAssertFalse(service.automaticVideo)
        service.save(actions: service.actions, addressAction: service.addressAction, automaticVideo: true)
        var menu = BrowserMoreMenu(layout: .fiveByFive)
        menu.replace(at: 23, with: .pageVideo)
        service.saveMoreMenu(menu)
        XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.reload])
        menu.resize(to: .threeByFour)
        service.saveMoreMenu(menu)
        XCTAssertEqual(service.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.pageVideo])
        service.save(actions: [], addressAction: .reload, automaticVideo: false, automaticMini: true)
        let restored = BrowserToolbarConfigurationService(defaults: store)
        XCTAssertTrue(restored.automaticMini)
        XCTAssertEqual(restored.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.reload])
        restored.reset()
        XCTAssertFalse(restored.automaticMini)
        XCTAssertFalse(restored.automaticVideo)
        XCTAssertEqual(restored.addressControls.automaticActions(hasVideo: true, offersTranslation: false), [.reload])
    }

    func testMoreMenuCaptionsFitFiveColumnsInAllLanguages() {
        let actions = BrowserToolbarAction.allCases.filter {
            $0 != .more && !BrowserToolbarConfigurationService.temporarilyUnavailableActions.contains($0)
        }
        let keys = actions.map(\.rawValue) + ["copied", "saved", "exit", "stop", "restoreToolbar"]
        let font = UIFont.systemFont(ofSize: BrowserMoreShortcutLabel.fontSize, weight: .medium)
        // 375 pt screen, 20 pt margins, 10 pt panel insets, four 2 pt gaps.
        let columnWidth: CGFloat = floor((375.0 - 40 - 20 - 8) / 5)
        for language in AppConstants.supportedLanguages {
            let bundle = LocalizedResourceBundles.selected(language.code, preferred: false)
            for name in keys {
                let key = "toolbar_short_" + name
                let caption = bundle.localizedString(forKey: key, value: key, table: "ReadingTools")
                let message = "\(language.code) \(key) = \(caption)"
                XCTAssertNotEqual(caption, key, message)
                XCTAssertFalse(caption.isEmpty || caption.contains(where: \.isNewline), message)
                let width = (caption as NSString).size(withAttributes: [.font: font]).width
                XCTAssertLessThanOrEqual(width, columnWidth, message)
            }
        }
    }

    func testMoreMenuKeepsFullNamesAndSearchesBothCaptions() {
        for action in [BrowserToolbarAction.webPiP, .screenshot, .mediaSpeed, .resources] {
            XCTAssertTrue(action.matchesToolbarSearch(action.localizedTitle))
            XCTAssertTrue(action.matchesToolbarSearch(action.compactTitle))
            XCTAssertFalse(action.matchesToolbarSearch("not-a-toolbar-caption"))
        }
        XCTAssertEqual(ToolText.text("toolbar_short_webPiP", language: "en-US"), "Web PiP")
        XCTAssertEqual(ToolText.text("toolbar_short_mediaSpeed", language: "zh-Hans"), "倍速")
    }

    func testMoreMenuLayoutsKeepOriginalOrderAndHiddenSlotsAcrossSaves() throws {
        let d = try defaults()
        d.set(["downloads", "none", "translate"], forKey: BrowserToolbarConfigurationService.moreActionsKey)
        let service = BrowserToolbarConfigurationService(defaults: d)
        let original = service.moreActions
        XCTAssertEqual(original.count, 12)
        XCTAssertEqual(service.moreMenu.layout, .threeByFour)
        XCTAssertNil(d.object(forKey: BrowserToolbarConfigurationService.moreLayoutKey))
        XCTAssertEqual(BrowserMoreMenuLayout.allCases.map(\.capacity), [12, 16, 20, 20, 25])
        var menu = service.moreMenu
        for layout in BrowserMoreMenuLayout.allCases {
            menu.resize(to: layout)
            XCTAssertEqual(menu.visibleActions.count, layout.rows * layout.columns)
            XCTAssertEqual(Array(menu.visibleActions.prefix(12)), original)
            XCTAssertEqual(Set(menu.visibleActions).count, layout.capacity)
            XCTAssertEqual(service.moreActions, original, "A preview must not persist unsaved changes")
        }
        menu.replace(at: 24, with: .wifiTransfer)
        menu.replace(at: 13, with: .none)
        menu.resize(to: .fourByFive)
        let twenty = menu.visibleActions
        menu.resize(to: .fiveByFour)
        XCTAssertEqual(menu.visibleActions, twenty)
        menu.resize(to: .threeByFour)
        menu.replace(at: 24, with: .settings)
        service.saveMoreMenu(menu)
        service.reset()
        let restored = BrowserToolbarConfigurationService(defaults: d)
        XCTAssertEqual(restored.moreActions, original)
        var enlarged = restored.moreMenu
        enlarged.resize(to: .fiveByFive)
        XCTAssertEqual(enlarged.visibleActions[24], .wifiTransfer)
        XCTAssertEqual(enlarged.visibleActions[13], .none)
        restored.saveMoreMenu(enlarged)
        restored.reloadFromDefaults()
        XCTAssertEqual(restored.moreMenu.layout, .fiveByFive)
        XCTAssertEqual(restored.moreActions.count, 25)
        restored.resetMoreActions()
        restored.reloadFromDefaults()
        XCTAssertEqual(restored.moreMenu.layout, .threeByFour)
        XCTAssertEqual(restored.moreMenu.slots, BrowserToolbarConfigurationService.defaultMoreActions)
    }

    func testMorePanelKeepsInteriorGapsAndTrimsOnlyUnusedTail() {
        var menu = BrowserMoreMenu(layout: .fiveByFive, slots: Array(repeating: .none, count: 25))
        XCTAssertTrue(menu.panelActions.isEmpty)
        menu.replace(at: 6, with: .downloads)
        menu.replace(at: 24, with: .history)
        XCTAssertEqual(menu.panelActions.count, 25)
        XCTAssertEqual(menu.panelActions[6], .downloads)
        menu.resize(to: .threeByFour)
        XCTAssertEqual(menu.panelActions.count, 7)
        XCTAssertEqual(menu.panelActions.last, .downloads)
        XCTAssertEqual(menu.visibleActions.count, 12)
    }

    func testMoreLayoutSyncAndLegacyEditsKeepAdditionalActions() throws {
        let source = try defaults(), target = try defaults()
        let service = BrowserToolbarConfigurationService(defaults: source)
        var menu = service.moreMenu
        menu.resize(to: .fiveByFour)
        menu.replace(at: 19, with: .files)
        service.saveMoreMenu(menu)
        let values = CloudSettingsSyncEngine.snapshot(source)
        _ = try CloudSettingsSyncEngine.flattened(values)
        XCTAssertEqual(values[BrowserToolbarConfigurationService.moreLayoutKey] as? String, "5x4")
        XCTAssertEqual((values[BrowserToolbarConfigurationService.moreActionsKey] as? [String])?.count, 12)
        let keys = CloudSyncService.syncedKeys
        let payload = try CloudSettingsPayloadCodec.encode(defaults: source, keys: keys)
        try CloudSettingsPayloadCodec.apply(payload, defaults: target, allowedKeys: Set(keys))
        target.set(["downloads"], forKey: BrowserToolbarConfigurationService.moreActionsKey)
        let synced = BrowserToolbarConfigurationService(defaults: target)
        XCTAssertEqual(synced.moreMenu.layout, .fiveByFour)
        XCTAssertEqual(synced.moreActions.first, .downloads)
        XCTAssertEqual(synced.moreActions.last, .files)
        target.set("9x9", forKey: BrowserToolbarConfigurationService.moreLayoutKey)
        target.set(Array(repeating: "more", count: 100), forKey: BrowserToolbarConfigurationService.moreExtraActionsKey)
        synced.reloadFromDefaults()
        XCTAssertEqual(synced.moreActions.count, 12)
        XCTAssertEqual(synced.moreMenu.slots.count, 25)
        XCTAssertFalse(synced.moreMenu.slots.contains(.more))
    }

    func testCorruptAndHiddenMoreSlotsHaveSafeStableFallbacks() throws {
        let d = try defaults()
        d.set(["more", "future-action", "books"], forKey: BrowserToolbarConfigurationService.moreActionsKey)
        let service = BrowserToolbarConfigurationService(defaults: d)
        XCTAssertEqual(Array(service.moreActions.prefix(3)), [.none, .reload, .files])
        XCTAssertEqual(service.moreActions.count, 12)
        service.saveMoreActions(Array(repeating: .none, count: 20))
        service.reloadFromDefaults()
        XCTAssertEqual(service.moreActions, Array(repeating: .none, count: 12))
    }

    func testLeadingActionMigrationPersistenceAndIndependentReset() throws {
        let d = try defaults(), service = BrowserToolbarConfigurationService(defaults: d)
        XCTAssertEqual(service.leadingAction, .siteInformation)
        XCTAssertNil(d.object(forKey: BrowserToolbarConfigurationService.leadingActionKey))
        service.save(actions: service.actions, addressAction: .reload, moreActions: [.siteInformation], leadingAction: .platforms)
        XCTAssertEqual(BrowserToolbarConfigurationService(defaults: d).leadingAction, .platforms)
        service.resetMoreActions()
        XCTAssertEqual(service.leadingAction, .platforms)
        service.save(actions: service.actions, addressAction: .reload)
        XCTAssertEqual(service.leadingAction, .platforms, "Older save callers must preserve the chosen leading action")
        service.reset()
        XCTAssertEqual(service.leadingAction, .siteInformation)
        d.set("future-action", forKey: BrowserToolbarConfigurationService.leadingActionKey)
        service.reloadFromDefaults()
        XCTAssertEqual(service.leadingAction, .siteInformation)
        XCTAssertEqual(BrowserToolbarConfigurationService.normalizedLeadingAction(.more), .siteInformation)
        XCTAssertEqual(BrowserToolbarConfigurationService.normalizedLeadingAction(BrowserToolbarAction.none), .none)
    }

    func testNewPreferencesAreIncludedInSyncAndBackups() throws {
        let d = try defaults()
        d.set(false, forKey: PlatformBarPreferences.visibilityKey)
        d.set(["platforms", "none"], forKey: BrowserToolbarConfigurationService.moreActionsKey)
        d.set("platforms", forKey: BrowserToolbarConfigurationService.leadingActionKey)
        let snapshot = CloudSettingsSyncEngine.snapshot(d)
        XCTAssertEqual(snapshot[BrowserToolbarConfigurationService.leadingActionKey] as? String, "platforms")
        XCTAssertEqual(snapshot[PlatformBarPreferences.visibilityKey] as? Bool, false)
        XCTAssertEqual(snapshot[BrowserToolbarConfigurationService.moreActionsKey] as? [String], ["platforms", "none"])
    }
}
