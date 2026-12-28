import Foundation
import XCTest
@testable import ClipsterCore

final class MockPasteEventSender: PasteEventSender, @unchecked Sendable {
    var trusted: Bool
    var sendResult: Bool
    private(set) var sendCallCount = 0
    private(set) var requestPermissionCallCount = 0
    var onSend: (() -> Void)?

    init(trusted: Bool = true, sendResult: Bool = true) {
        self.trusted = trusted
        self.sendResult = sendResult
    }

    func isAccessibilityTrusted() -> Bool {
        trusted
    }

    func requestAccessibilityPermission() -> Bool {
        requestPermissionCallCount += 1
        return trusted
    }

    func sendPasteCommand() -> Bool {
        sendCallCount += 1
        onSend?()
        return sendResult
    }
}

@MainActor
final class PasteServiceTests: XCTestCase {
    private var tempDir: URL!
    private var store: HistoryStore!
    private var mockPB: MockPasteboardClient!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipster-paste-\(UUID().uuidString)", isDirectory: true)
        store = try HistoryStore(directory: tempDir)
        mockPB = MockPasteboardClient()
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testRestoreAndAutoPasteText() async throws {
        let sender = MockPasteEventSender(trusted: true, sendResult: true)
        let service = PasteService(pasteboard: mockPB, store: store, eventSender: sender)
        let item = try store.record(payload: .text("paste me"))

        var acknowledgedCount: Int?
        var beforePasteCalled = false
        let outcome = await service.restoreAndPaste(
            item,
            autoPaste: true,
            onChangeCount: { acknowledgedCount = $0 },
            beforeSendPaste: { beforePasteCalled = true }
        )

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(mockPB.writtenRequests, [.text("paste me")])
        XCTAssertEqual(acknowledgedCount, mockPB.changeCount)
        XCTAssertTrue(beforePasteCalled)
        XCTAssertEqual(sender.sendCallCount, 1)
    }

    func testFallbackToCopyOnlyWhenAccessibilityMissingOrDisabled() async throws {
        let untrustedSender = MockPasteEventSender(trusted: false, sendResult: true)
        let service = PasteService(pasteboard: mockPB, store: store, eventSender: untrustedSender)
        let item = try store.record(payload: .text("copy only"))

        let untrustedOutcome = await service.restoreAndPaste(item, autoPaste: true)
        XCTAssertEqual(untrustedOutcome, .copiedOnly(reason: .accessibilityNotGranted))
        XCTAssertEqual(untrustedSender.sendCallCount, 0)

        let disabledOutcome = await service.restoreAndPaste(item, autoPaste: false)
        XCTAssertEqual(disabledOutcome, .copiedOnly(reason: .autoPasteDisabled))
        XCTAssertEqual(untrustedSender.sendCallCount, 0)
    }

    func testRestoreImageAndMissingBlobHandling() async throws {
        let sender = MockPasteEventSender(trusted: true, sendResult: true)
        let service = PasteService(pasteboard: mockPB, store: store, eventSender: sender)
        let png = makeTestPNG(width: 4, height: 4, color: (20, 40, 60))
        let item = try store.record(payload: .image(pngData: png, thumbnailData: nil, width: 4, height: 4))

        let outcome = await service.restoreAndPaste(item, autoPaste: false)
        XCTAssertEqual(outcome, .copiedOnly(reason: .autoPasteDisabled))
        XCTAssertEqual(mockPB.writtenRequests, [.image(png)])

        // Remove blob from disk to verify graceful failure
        if let filename = item.blobFilename, let url = store.blobURL(for: filename) {
            try FileManager.default.removeItem(at: url)
        }
        let missingOutcome = await service.restoreAndPaste(item, autoPaste: true)
        XCTAssertEqual(missingOutcome, .failed(.missingBlob))
    }

    func testRestoreFilesFiltersExistingAndFailsWhenAllMissing() async throws {
        let sender = MockPasteEventSender(trusted: true, sendResult: true)
        let existingPath = "/tmp/exists.txt"
        let missingPath = "/tmp/gone.txt"
        let service = PasteService(
            pasteboard: mockPB,
            store: store,
            eventSender: sender,
            fileExists: { $0 == existingPath }
        )

        let mixed = try store.record(payload: .files([existingPath, missingPath]))
        let okOutcome = await service.restoreAndPaste(mixed, autoPaste: false)
        XCTAssertEqual(okOutcome, .copiedOnly(reason: .autoPasteDisabled))
        XCTAssertEqual(mockPB.writtenRequests, [.files([URL(fileURLWithPath: existingPath)])])

        let onlyMissing = try store.record(payload: .files([missingPath]))
        let failOutcome = await service.restoreAndPaste(onlyMissing, autoPaste: true)
        XCTAssertEqual(failOutcome, .failed(.missingFiles))
    }

    func testSelectingOlderItemPromotesItToTopOfHistory() async throws {
        let sender = MockPasteEventSender(trusted: true, sendResult: true)
        let service = PasteService(pasteboard: mockPB, store: store, eventSender: sender)

        let older = try store.record(payload: .text("older"), createdAt: Date(timeIntervalSince1970: 100))
        let newer = try store.record(payload: .text("newer"), createdAt: Date(timeIntervalSince1970: 200))

        let outcome = await service.restoreAndPaste(older, autoPaste: true)
        XCTAssertEqual(outcome, .pasted)

        let items = try store.fetchItems()
        XCTAssertEqual(items.map(\.id), [older.id, newer.id])
    }

    func testRestoreLightweightTextItemLoadsFullTextFromStore() async throws {
        let sender = MockPasteEventSender(trusted: true, sendResult: true)
        let service = PasteService(pasteboard: mockPB, store: store, eventSender: sender)

        let fullText = String(repeating: "clipster-", count: 300)
        _ = try store.record(payload: .text(fullText))

        let lightweightItem = try XCTUnwrap(try store.fetchItems(includeFullText: false).first)
        XCTAssertNil(lightweightItem.textContent)

        let outcome = await service.restoreAndPaste(lightweightItem, autoPaste: true)
        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(mockPB.writtenRequests, [.text(fullText)])
    }

    func testRestoreAndPasteRunsBeforeSendPasteBeforeSendingEvent() async throws {
        var events: [String] = []
        let sender = MockPasteEventSender(trusted: true, sendResult: true)
        sender.onSend = { events.append("sendPasteCommand") }
        let service = PasteService(pasteboard: mockPB, store: store, eventSender: sender)
        let item = try store.record(payload: .text("ordered"))

        let outcome = await service.restoreAndPaste(
            item,
            autoPaste: true,
            onChangeCount: { _ in events.append("onChangeCount") },
            beforeSendPaste: { events.append("beforeSendPaste") }
        )

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(events, ["onChangeCount", "beforeSendPaste", "sendPasteCommand"])
    }

    func testRestoreAndPasteSkipsBeforeSendPasteWhenCopiedOnlyAndHandlesEventFailure() async throws {
        let untrustedSender = MockPasteEventSender(trusted: false, sendResult: true)
        let untrustedService = PasteService(pasteboard: mockPB, store: store, eventSender: untrustedSender)
        let item = try store.record(payload: .text("check"))

        var beforeCalled = false
        let untrustedOutcome = await untrustedService.restoreAndPaste(
            item,
            autoPaste: true,
            beforeSendPaste: { beforeCalled = true }
        )
        XCTAssertEqual(untrustedOutcome, .copiedOnly(reason: .accessibilityNotGranted))
        XCTAssertFalse(beforeCalled)

        XCTAssertFalse(untrustedService.requestAccessibilityPermission())
        XCTAssertEqual(untrustedSender.requestPermissionCallCount, 1)

        let failingSender = MockPasteEventSender(trusted: true, sendResult: false)
        let failingService = PasteService(pasteboard: mockPB, store: store, eventSender: failingSender)
        let failOutcome = await failingService.restoreAndPaste(
            item,
            autoPaste: true,
            beforeSendPaste: { beforeCalled = true }
        )
        XCTAssertEqual(failOutcome, .copiedOnly(reason: .eventFailed))
        XCTAssertTrue(beforeCalled)
        XCTAssertEqual(failingSender.sendCallCount, 1)
    }

    func testVirtualKeyCodeForVReturnsValidKeyCode() {
        let keyCode = SystemPasteEventSender.virtualKeyCodeForV()
        XCTAssertLessThan(keyCode, 128)
    }
}
