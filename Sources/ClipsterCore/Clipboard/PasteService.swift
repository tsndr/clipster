import ApplicationServices
import Carbon
import Foundation

public enum CopyOnlyReason: Equatable, Sendable {
    case autoPasteDisabled
    case accessibilityNotGranted
    case eventFailed
}

public enum PasteError: Error, Equatable, Sendable {
    case emptyContent
    case missingBlob
    case missingFiles
    case writeFailed
}

public enum PasteOutcome: Equatable, Sendable {
    case pasted
    case copiedOnly(reason: CopyOnlyReason)
    case failed(PasteError)
}

public protocol PasteEventSender: Sendable {
    func isAccessibilityTrusted() -> Bool
    @discardableResult
    func requestAccessibilityPermission() -> Bool
    func sendPasteCommand() -> Bool
}

public extension PasteEventSender {
    @discardableResult
    func requestAccessibilityPermission() -> Bool {
        isAccessibilityTrusted()
    }
}

public struct SystemPasteEventSender: PasteEventSender {
    private static let trustedCheckPromptOptionKey = "AXTrustedCheckOptionPrompt"

    public init() {}

    public func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public func requestAccessibilityPermission() -> Bool {
        let options = [Self.trustedCheckPromptOptionKey: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public func sendPasteCommand() -> Bool {
        let keyCode = Self.virtualKeyCodeForV()
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            return false
        }
        // Suppress local keyboard events briefly so a still-held Return key does not interfere with ⌘V.
        source.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgSessionEventTap)
        keyUp.post(tap: .cgSessionEventTap)
        return true
    }

    public static func virtualKeyCodeForV() -> CGKeyCode {
        guard Thread.isMainThread else {
            return CGKeyCode(kVK_ANSI_V)
        }
        if let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let code = keyCode(forCharacter: "v", in: current) {
            return code
        }
        if let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let code = keyCode(forCharacter: "v", in: ascii) {
            return code
        }
        return CGKeyCode(kVK_ANSI_V)
    }

    private static func keyCode(forCharacter target: Character, in inputSource: TISInputSource) -> CGKeyCode? {
        guard let rawLayoutData = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(rawLayoutData).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        let commandModifierState = UInt32((cmdKey >> 8) & 0xFF)
        let targetString = String(target)

        return layoutData.withUnsafeBytes { rawBuffer -> CGKeyCode? in
            guard let layoutPtr = rawBuffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return nil
            }
            for candidate in 0..<128 {
                var deadKeyState: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(
                    layoutPtr,
                    UInt16(candidate),
                    UInt16(kUCKeyActionDisplay),
                    commandModifierState,
                    keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysBit),
                    &deadKeyState,
                    chars.count,
                    &length,
                    &chars
                )
                if status == noErr,
                   length == 1,
                   let scalar = UnicodeScalar(chars[0]),
                   Character(scalar).lowercased() == targetString {
                    return CGKeyCode(candidate)
                }
            }
            return nil
        }
    }
}

@MainActor
public final class PasteService {
    private let pasteboard: PasteboardClient
    private let store: HistoryStore
    private let eventSender: PasteEventSender
    private let fileExists: (String) -> Bool

    public init(
        pasteboard: PasteboardClient,
        store: HistoryStore,
        eventSender: PasteEventSender = SystemPasteEventSender(),
        fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.pasteboard = pasteboard
        self.store = store
        self.eventSender = eventSender
        self.fileExists = fileExists
    }

    public func isAccessibilityTrusted() -> Bool {
        eventSender.isAccessibilityTrusted()
    }

    @discardableResult
    public func requestAccessibilityPermission() -> Bool {
        eventSender.requestAccessibilityPermission()
    }

    public func restoreToPasteboard(
        _ item: ClipboardItem,
        onChangeCount: ((Int) -> Void)? = nil
    ) -> Result<Void, PasteError> {
        let request: PasteboardWriteRequest
        switch item.kind {
        case .text:
            guard let text = item.textContent ?? store.loadTextContent(id: item.id),
                  !text.isEmpty else {
                return .failure(.emptyContent)
            }
            request = .text(text)
        case .image:
            guard let filename = item.blobFilename,
                  let data = store.loadBlobData(filename: filename) else {
                return .failure(.missingBlob)
            }
            request = .image(data)
        case .files:
            let existingURLs = item.filePaths
                .filter(fileExists)
                .map { URL(fileURLWithPath: $0) }
            guard !existingURLs.isEmpty else {
                return .failure(.missingFiles)
            }
            request = .files(existingURLs)
        }

        guard let newCount = pasteboard.write(request) else {
            return .failure(.writeFailed)
        }
        onChangeCount?(newCount)
        try? store.promoteToTop(id: item.id)
        return .success(())
    }

    public func restoreAndPaste(
        _ item: ClipboardItem,
        autoPaste: Bool,
        onChangeCount: ((Int) -> Void)? = nil,
        beforeSendPaste: (() async -> Void)? = nil
    ) async -> PasteOutcome {
        if case .failure(let error) = restoreToPasteboard(item, onChangeCount: onChangeCount) {
            return .failed(error)
        }

        guard autoPaste else {
            return .copiedOnly(reason: .autoPasteDisabled)
        }

        guard eventSender.isAccessibilityTrusted() else {
            return .copiedOnly(reason: .accessibilityNotGranted)
        }

        if let beforeSendPaste {
            await beforeSendPaste()
        }

        return eventSender.sendPasteCommand()
            ? .pasted
            : .copiedOnly(reason: .eventFailed)
    }
}
