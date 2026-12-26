import Foundation

public struct AppSettings: Codable, Equatable, Sendable {
    public static let defaultMaxHistoryItems = 100
    public static let minHistoryItems = 1
    public static let maxHistoryItemsLimit = 10_000

    public var maxHistoryItems: Int
    public var hotKey: HotKey
    public var autoPasteEnabled: Bool
    public var hideMenuBarIcon: Bool

    public init(
        maxHistoryItems: Int = AppSettings.defaultMaxHistoryItems,
        hotKey: HotKey = .defaultShortcut,
        autoPasteEnabled: Bool = true,
        hideMenuBarIcon: Bool = false
    ) {
        self.maxHistoryItems = Self.clampHistoryLimit(maxHistoryItems)
        self.hotKey = hotKey.isValid ? hotKey : .defaultShortcut
        self.autoPasteEnabled = autoPasteEnabled
        self.hideMenuBarIcon = hideMenuBarIcon
    }

    public static func clampHistoryLimit(_ value: Int) -> Int {
        min(max(value, minHistoryItems), maxHistoryItemsLimit)
    }
}
