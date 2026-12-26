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
    func sendPasteCommand() -> Bool
}

public struct SystemPasteEventSender: PasteEventSender {
    public init() {}

    public func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public func sendPasteCommand() -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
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
