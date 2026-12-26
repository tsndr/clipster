import Carbon
import Foundation
import XCTest
@testable import ClipsterCore

final class HotKeyAndSettingsTests: XCTestCase {
    private var defaultsSuiteName: String!

    override func setUp() {
        defaultsSuiteName = "clipster.settings.tests.\(UUID().uuidString)"
    }

    override func tearDown() {
        if let defaultsSuiteName {
            UserDefaults(suiteName: defaultsSuiteName)?.removePersistentDomain(forName: defaultsSuiteName)
        }
    }

    func testDefaultHotKeyIsCmdShiftV() {
        let shortcut = HotKey.defaultShortcut
        XCTAssertTrue(shortcut.isValid)
        XCTAssertEqual(shortcut.displayString, "⇧⌘V")
    }

    func testHotKeyValidation() {
        let noModifier = HotKey(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: 0)
        XCTAssertFalse(noModifier.isValid)

        let unknownKey = HotKey(keyCode: 9999, carbonModifiers: UInt32(cmdKey))
        XCTAssertFalse(unknownKey.isValid)

        let custom = HotKey(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey | cmdKey))
        XCTAssertTrue(custom.isValid)
        XCTAssertEqual(custom.displayString, "⌥⌘Space")
    }

    func testSettingsStoreDefaultsClampingAndObservation() {
        let defaults = UserDefaults(suiteName: defaultsSuiteName)!
        let store = SettingsStore(defaults: defaults)

        let initial = store.load()
        XCTAssertEqual(initial.maxHistoryItems, 100)
        XCTAssertEqual(initial.hotKey, .defaultShortcut)
        XCTAssertTrue(initial.autoPasteEnabled)
        XCTAssertFalse(initial.hideMenuBarIcon)

        final class Box: @unchecked Sendable {
            var value: AppSettings?
        }
        let observed = Box()
        let token = store.observe { settings in
            observed.value = settings
        }

        let customHotKey = HotKey(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: UInt32(controlKey | shiftKey))
        store.save(
            AppSettings(
                maxHistoryItems: 0,
                hotKey: customHotKey,
                autoPasteEnabled: false,
                hideMenuBarIcon: true
            )
        )

        let reloaded = store.load()
        XCTAssertEqual(reloaded.maxHistoryItems, AppSettings.minHistoryItems)
        XCTAssertEqual(reloaded.hotKey, customHotKey)
        XCTAssertFalse(reloaded.autoPasteEnabled)
        XCTAssertTrue(reloaded.hideMenuBarIcon)
        XCTAssertEqual(observed.value, reloaded)

        store.removeObserver(token)
        store.save(AppSettings(maxHistoryItems: 999_999))
        XCTAssertEqual(store.load().maxHistoryItems, AppSettings.maxHistoryItemsLimit)
        XCTAssertFalse(store.load().hideMenuBarIcon)
        XCTAssertEqual(observed.value, reloaded)
    }

    func testRestoreMenuBarIconIfHidden() {
        let defaults = UserDefaults(suiteName: defaultsSuiteName)!
        let store = SettingsStore(defaults: defaults)

        final class Counter: @unchecked Sendable {
            var count = 0
            var last: AppSettings?
        }
        let counter = Counter()
        let token = store.observe { settings in
            counter.count += 1
            counter.last = settings
        }
        defer { store.removeObserver(token) }

        XCTAssertFalse(store.restoreMenuBarIconIfHidden())
        XCTAssertEqual(counter.count, 0)

        let customHotKey = HotKey(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey | cmdKey))
        store.save(
            AppSettings(
                maxHistoryItems: 250,
                hotKey: customHotKey,
                autoPasteEnabled: false,
                hideMenuBarIcon: true
            )
        )
        XCTAssertEqual(counter.count, 1)
        XCTAssertTrue(store.load().hideMenuBarIcon)

        XCTAssertTrue(store.restoreMenuBarIconIfHidden())
        XCTAssertEqual(counter.count, 2)

        let restored = store.load()
        XCTAssertFalse(restored.hideMenuBarIcon)
        XCTAssertEqual(restored.maxHistoryItems, 250)
        XCTAssertEqual(restored.hotKey, customHotKey)
        XCTAssertFalse(restored.autoPasteEnabled)
        XCTAssertEqual(counter.last, restored)

        XCTAssertFalse(store.restoreMenuBarIconIfHidden())
        XCTAssertEqual(counter.count, 2)
    }
}
