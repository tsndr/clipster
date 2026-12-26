import Foundation

public final class SettingsStore: @unchecked Sendable {
    private enum Keys {
        static let maxHistoryItems = "clipster.maxHistoryItems"
        static let hotKey = "clipster.hotKey"
        static let autoPasteEnabled = "clipster.autoPasteEnabled"
        static let hideMenuBarIcon = "clipster.hideMenuBarIcon"
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var changeHandlers: [UUID: @Sendable (AppSettings) -> Void] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> AppSettings {
        lock.lock()
        defer { lock.unlock() }
        return readLocked()
    }

    public func save(_ settings: AppSettings) {
        let normalized = AppSettings(
            maxHistoryItems: settings.maxHistoryItems,
            hotKey: settings.hotKey,
            autoPasteEnabled: settings.autoPasteEnabled,
            hideMenuBarIcon: settings.hideMenuBarIcon
        )
        let handlers: [@Sendable (AppSettings) -> Void]
        lock.lock()
        defaults.set(normalized.maxHistoryItems, forKey: Keys.maxHistoryItems)
        defaults.set(normalized.autoPasteEnabled, forKey: Keys.autoPasteEnabled)
        defaults.set(normalized.hideMenuBarIcon, forKey: Keys.hideMenuBarIcon)
        if let encoded = try? JSONEncoder().encode(normalized.hotKey) {
            defaults.set(encoded, forKey: Keys.hotKey)
        }
        handlers = Array(changeHandlers.values)
        lock.unlock()

        for handler in handlers {
            handler(normalized)
        }
    }

    @discardableResult
    public func restoreMenuBarIconIfHidden() -> Bool {
        let updated: AppSettings
        let handlers: [@Sendable (AppSettings) -> Void]

        lock.lock()
        var current = readLocked()
        guard current.hideMenuBarIcon else {
            lock.unlock()
            return false
        }
        current.hideMenuBarIcon = false
        defaults.set(false, forKey: Keys.hideMenuBarIcon)
        updated = current
        handlers = Array(changeHandlers.values)
        lock.unlock()

        for handler in handlers {
            handler(updated)
        }
        return true
    }

    @discardableResult
    public func observe(_ handler: @escaping @Sendable (AppSettings) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        changeHandlers[id] = handler
        lock.unlock()
        return id
    }

    public func removeObserver(_ id: UUID) {
        lock.lock()
        changeHandlers.removeValue(forKey: id)
        lock.unlock()
    }

    private func readLocked() -> AppSettings {
        let limit: Int
        if defaults.object(forKey: Keys.maxHistoryItems) != nil {
            limit = defaults.integer(forKey: Keys.maxHistoryItems)
        } else {
            limit = AppSettings.defaultMaxHistoryItems
        }

        let autoPaste: Bool
        if defaults.object(forKey: Keys.autoPasteEnabled) != nil {
            autoPaste = defaults.bool(forKey: Keys.autoPasteEnabled)
        } else {
            autoPaste = true
        }

        let hideMenuBarIcon = defaults.bool(forKey: Keys.hideMenuBarIcon)

        let hotKey: HotKey
        if let data = defaults.data(forKey: Keys.hotKey),
           let decoded = try? JSONDecoder().decode(HotKey.self, from: data),
           decoded.isValid {
            hotKey = decoded
        } else {
            hotKey = .defaultShortcut
        }

        return AppSettings(
            maxHistoryItems: limit,
            hotKey: hotKey,
            autoPasteEnabled: autoPaste,
            hideMenuBarIcon: hideMenuBarIcon
        )
    }
}
