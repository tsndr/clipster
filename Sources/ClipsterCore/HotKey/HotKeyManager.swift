import Carbon
import Foundation

@MainActor
public final class HotKeyManager {
    private static let signature: OSType = 0x434C5053 // "CLPS"
    private static var nextHotKeyID: UInt32 = 1
    private static var handlers: [UInt32: @MainActor () -> Void] = [:]
    private static var eventHandlerRef: EventHandlerRef?

    private var registeredRef: EventHotKeyRef?
    private var registeredID: UInt32?
    public private(set) var currentHotKey: HotKey?

    public init() {}

    @discardableResult
    public func register(_ hotKey: HotKey, handler: @escaping @MainActor () -> Void) -> Bool {
        guard hotKey.isValid else { return false }
        unregister()
        Self.installGlobalHandlerIfNeeded()

        let id = Self.nextHotKeyID
        Self.nextHotKeyID &+= 1
        if Self.nextHotKeyID == 0 { Self.nextHotKeyID = 1 }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            hotKey.keyCode,
            hotKey.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        guard status == noErr, let ref else {
            return false
        }

        Self.handlers[id] = handler
        self.registeredRef = ref
        self.registeredID = id
        self.currentHotKey = hotKey
        return true
    }

    public func unregister() {
        if let ref = registeredRef {
            UnregisterEventHotKey(ref)
            registeredRef = nil
        }
        if let id = registeredID {
            Self.handlers.removeValue(forKey: id)
            registeredID = nil
        }
        currentHotKey = nil
    }

    private static func installGlobalHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == HotKeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let id = hotKeyID.id
                Task { @MainActor in
                    HotKeyManager.handlers[id]?()
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
    }
}
