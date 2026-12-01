import XCTest
@testable import Narrateify

final class GuideTests: XCTestCase {
    private let modules = [
        GuideModule(id: "a", since: "1.0.0", symbol: "x", title: "A", summary: "", steps: []),
        GuideModule(id: "b", since: "1.2.0", symbol: "x", title: "B", summary: "", steps: []),
        GuideModule(id: "c", since: "1.3.0", symbol: "x", title: "C", summary: "", steps: [])
    ]

    func testNothingIsNewBeforeTheGuideWasEverOpened() {
        XCTAssertEqual(GuideProgress.newModules(modules, seen: nil, current: "1.3.0"), [])
        XCTAssertTrue(GuideProgress.shouldAutoOpen(modules, seen: nil, current: "1.3.0"))
    }

    func testLessonsNewerThanLastSeenAreNew() {
        XCTAssertEqual(GuideProgress.newModules(modules, seen: "1.1.0", current: "1.3.0").map(\.id), ["b", "c"])
        XCTAssertTrue(GuideProgress.shouldAutoOpen(modules, seen: "1.1.0", current: "1.3.0"))
    }

    func testUpToDateGuideStaysClosed() {
        XCTAssertEqual(GuideProgress.newModules(modules, seen: "1.3.0", current: "1.3.0"), [])
        XCTAssertFalse(GuideProgress.shouldAutoOpen(modules, seen: "1.3.0", current: "1.3.0"))
    }

    func testLessonsForUnreleasedVersionsAreNotShownAsNew() {
        XCTAssertEqual(GuideProgress.newModules(modules, seen: "1.1.0", current: "1.2.0").map(\.id), ["b"])
    }

    /// Guards the authoring rules for new lessons.
    func testShippedLessonsFollowTheRules() {
        let all = GuideModules.all
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "lesson ids must be unique")
        for m in all {
            XCTAssertFalse(m.title.isEmpty, m.id)
            XCTAssertFalse(m.summary.isEmpty, m.id)
            XCTAssertTrue((1...3).contains(m.steps.count), "\(m.id): 1–3 steps")
            XCTAssertNotNil(NSImage(systemSymbolName: m.symbol, accessibilityDescription: nil), "\(m.id): symbol")
            XCTAssertFalse(UpdateChecker.isNewer("0.0.1", than: m.since), "\(m.id): since must be a version")
        }
    }
}

final class MenuLayoutTests: XCTestCase {
    func testFreshInstallGetsDefaultLayout() {
        XCTAssertEqual(MenuLayout.sanitize(saved: nil, known: nil), MenuLayout.defaultLayout)
    }

    func testSavedLayoutDropsUnknownAndDuplicatesButKeepsDividers() {
        let out = MenuLayout.sanitize(saved: ["stop", "bogus", "stop", "separator", "separator", "settings", "quit"],
                                      known: MenuItemKind.allCases.map(\.rawValue))
        XCTAssertEqual(out, [.stop, .separator, .separator, .settings, .quit])
    }

    func testLockedItemsAreAlwaysRestored() {
        let out = MenuLayout.sanitize(saved: ["narrateSelection"], known: MenuItemKind.allCases.map(\.rawValue))
        XCTAssertEqual(out, [.narrateSelection, .settings, .quit])
    }

    func testNewDefaultItemsAreAddedToOldCustomMenus() {
        // Saved by a version that didn't know "quickGuide" yet.
        let known = MenuItemKind.allCases.map(\.rawValue).filter { $0 != "quickGuide" }
        let out = MenuLayout.sanitize(saved: ["narrateSelection", "settings", "quit"], known: known)
        XCTAssertEqual(out, [.narrateSelection, .quickGuide, .settings, .quit])
        // …but an item the user removed on purpose stays removed.
        let again = MenuLayout.sanitize(saved: ["narrateSelection", "settings", "quit"],
                                        known: MenuItemKind.allCases.map(\.rawValue))
        XCTAssertEqual(again, [.narrateSelection, .settings, .quit])
    }

    func testSeparatorsCollapse() {
        XCTAssertEqual(MenuLayout.collapseSeparators([.separator, .stop, .separator, .separator, .quit, .separator]),
                       [.stop, .separator, .quit])
    }

    func testEveryItemHasAValidSymbolAndTitle() {
        for kind in MenuItemKind.allCases {
            XCTAssertFalse(kind.title.isEmpty)
            XCTAssertNotNil(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil), kind.rawValue)
        }
    }

    func testEntriesHaveStableUniqueIDs() {
        let entries = MenuLayout.entries([.stop, .separator, .inbox, .separator, .quit])
        XCTAssertEqual(entries.map(\.id), ["stop", "separator-1", "inbox", "separator-2", "quit"])
        // Hiding a row above doesn't change the identity of the rows below.
        XCTAssertEqual(MenuLayout.entries([.inbox, .separator, .quit]).first { $0.kind == .inbox }?.id, "inbox")
    }

    func testDefaultLayoutHasNoDuplicateItems() {
        let items = MenuLayout.defaultLayout.filter { $0 != .separator }
        XCTAssertEqual(Set(items).count, items.count)
    }

    @MainActor
    func testSettingsMenuItemExistsForOpeningTabs() throws {
        // The app menu's "Settings…" item is how tabs are opened from code.
        try XCTSkipIf(NSApp?.mainMenu == nil, "no app menu in this test host")
        let item = try XCTUnwrap(AppState.settingsMenuItem())
        XCTAssertTrue(item.title.hasPrefix("Settings") || item.title.contains("…"), item.title)
    }
}
