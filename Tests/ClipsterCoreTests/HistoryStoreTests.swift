import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ClipsterCore

final class HistoryStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipster-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testInsertOrderAndDeduplicationBump() throws {
        let store = try HistoryStore(directory: tempDir)
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)

        let first = try store.record(payload: .text("alpha"), createdAt: t1)
        let second = try store.record(payload: .text("beta"), createdAt: t2)
        let bumped = try store.record(payload: .text("alpha"), createdAt: t3)

        XCTAssertEqual(bumped.id, first.id)
        let items = try store.fetchItems()
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map(\.id), [first.id, second.id])
        XCTAssertEqual(items.first?.createdAt, t3)
    }

    func testMaxItemsEvictionAndBlobCleanup() throws {
        let store = try HistoryStore(directory: tempDir)
        let img1 = makeTestPNG(width: 4, height: 4, color: (255, 0, 0))
        let img2 = makeTestPNG(width: 4, height: 4, color: (0, 255, 0))

        let oldest = try store.record(
            payload: .image(pngData: img1, thumbnailData: img1, width: 4, height: 4),
            maxItems: 2,
            createdAt: Date(timeIntervalSince1970: 100)
        )
        let oldestBlob = try XCTUnwrap(oldest.blobFilename)
        let oldestThumb = try XCTUnwrap(oldest.thumbnailFilename)
        XCTAssertNotNil(store.loadBlobData(filename: oldestBlob))
        XCTAssertNotNil(store.loadBlobData(filename: oldestThumb))

        _ = try store.record(
            payload: .image(pngData: img2, thumbnailData: img2, width: 4, height: 4),
            maxItems: 2,
            createdAt: Date(timeIntervalSince1970: 200)
        )
        _ = try store.record(
            payload: .text("newest"),
            maxItems: 2,
            createdAt: Date(timeIntervalSince1970: 300)
        )

        let items = try store.fetchItems()
        XCTAssertEqual(items.count, 2)
        XCTAssertFalse(items.contains(where: { $0.id == oldest.id }))
        XCTAssertNil(store.loadBlobData(filename: oldestBlob))
        XCTAssertNil(store.loadBlobData(filename: oldestThumb))
    }

    func testTrimReducesExistingHistory() throws {
        let store = try HistoryStore(directory: tempDir)
        for i in 1...10 {
            try store.record(
                payload: .text("item-\(i)"),
                maxItems: 100,
                createdAt: Date(timeIntervalSince1970: Double(i * 10))
            )
        }
        XCTAssertEqual(try store.count(), 10)

        try store.trim(maxItems: 3)
        let remaining = try store.fetchItems()
        XCTAssertEqual(remaining.map(\.textContent), ["item-10", "item-9", "item-8"])
    }

    func testSearchAcrossTextFilesAndWildcards() throws {
        let store = try HistoryStore(directory: tempDir)
        try store.record(payload: .text("Hello Swift World"), createdAt: Date(timeIntervalSince1970: 10))
        try store.record(payload: .text("100% discount_code"), createdAt: Date(timeIntervalSince1970: 20))
        try store.record(payload: .files(["/Users/toby/Documents/quarterly_report.pdf"]), createdAt: Date(timeIntervalSince1970: 30))
        let png = makeTestPNG(width: 8, height: 6, color: (10, 20, 30))
        try store.record(payload: .image(pngData: png, thumbnailData: nil, width: 8, height: 6), createdAt: Date(timeIntervalSince1970: 40))

        XCTAssertEqual(try store.fetchItems(query: "swift hello").count, 1)
        XCTAssertEqual(try store.fetchItems(query: "100%").map(\.textContent), ["100% discount_code"])
        XCTAssertEqual(try store.fetchItems(query: "report.pdf").count, 1)
        XCTAssertEqual(try store.fetchItems(query: "8x6").count, 1)
        XCTAssertEqual(try store.fetchItems(query: "nonexistent").count, 0)
    }

    func testPersistenceAcrossReopen() throws {
        do {
            let store = try HistoryStore(directory: tempDir)
            try store.record(payload: .text("persisted value"), createdAt: Date(timeIntervalSince1970: 500))
            try store.record(payload: .files(["/tmp/a.txt", "/tmp/b.txt"]), createdAt: Date(timeIntervalSince1970: 600))
        }

        let reopened = try HistoryStore(directory: tempDir)
        let items = try reopened.fetchItems()
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].filePaths, ["/tmp/a.txt", "/tmp/b.txt"])
        XCTAssertEqual(items[1].textContent, "persisted value")
    }

    func testDeleteAndClearAll() throws {
        let store = try HistoryStore(directory: tempDir)
        let png = makeTestPNG(width: 2, height: 2, color: (100, 100, 100))
        let imgItem = try store.record(payload: .image(pngData: png, thumbnailData: png, width: 2, height: 2))
        let textItem = try store.record(payload: .text("keep me"))

        try store.delete(id: imgItem.id)
        XCTAssertNil(store.loadBlobData(filename: try XCTUnwrap(imgItem.blobFilename)))
        XCTAssertEqual(try store.fetchItems().map(\.id), [textItem.id])

        try store.clearAll()
        XCTAssertEqual(try store.count(), 0)
    }

    func testBlobPathTraversalRejected() throws {
        let store = try HistoryStore(directory: tempDir)
        XCTAssertNil(store.blobURL(for: "../secret.txt"))
        XCTAssertNil(store.blobURL(for: "/etc/passwd"))
        XCTAssertNil(store.blobURL(for: "sub/file.png"))
        XCTAssertNil(store.blobURL(for: ""))
    }

    func testPromoteToTopMovesOlderItemAndNoOpsWhenAlreadyTop() throws {
        let store = try HistoryStore(directory: tempDir)
        let first = try store.record(payload: .text("first"), createdAt: Date(timeIntervalSince1970: 100))
        let second = try store.record(payload: .text("second"), createdAt: Date(timeIntervalSince1970: 200))
        let third = try store.record(payload: .text("third"), createdAt: Date(timeIntervalSince1970: 300))

        try store.promoteToTop(id: first.id, at: Date(timeIntervalSince1970: 250))
        var ordered = try store.fetchItems()
        XCTAssertEqual(ordered.map(\.id), [first.id, third.id, second.id])

        let topTimestampBefore = ordered[0].createdAt
        try store.promoteToTop(id: first.id, at: Date(timeIntervalSince1970: 999))
        ordered = try store.fetchItems()
        XCTAssertEqual(ordered.map(\.id), [first.id, third.id, second.id])
        XCTAssertEqual(ordered[0].createdAt, topTimestampBefore)
    }

    func testRestrictiveFilePermissions() throws {
        let store = try HistoryStore(directory: tempDir)
        let png = makeTestPNG(width: 2, height: 2, color: (1, 2, 3))
        let item = try store.record(payload: .image(pngData: png, thumbnailData: nil, width: 2, height: 2))

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: store.baseDirectory.path)
        let dbAttrs = try FileManager.default.attributesOfItem(atPath: store.databaseURL.path)
        let blobPath = try XCTUnwrap(store.blobURL(for: try XCTUnwrap(item.blobFilename))).path
        let blobAttrs = try FileManager.default.attributesOfItem(atPath: blobPath)

        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((dbAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual((blobAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testLightweightFetchAndOnDemandTextLoading() throws {
        let store = try HistoryStore(directory: tempDir)
        let longText = "Header line\r\n" + String(repeating: "x", count: 2_500)
        let recorded = try store.record(payload: .text(longText), createdAt: Date(timeIntervalSince1970: 100))

        let lightweight = try store.fetchItems(includeFullText: false)
        XCTAssertEqual(lightweight.count, 1)
        let item = try XCTUnwrap(lightweight.first)
        XCTAssertEqual(item.id, recorded.id)
        XCTAssertNil(item.textContent)
        XCTAssertEqual(item.textCharacterCount, longText.count)
        XCTAssertEqual(item.displaySubtitle, "\(longText.count) chars")
        XCTAssertLessThanOrEqual(item.displayTitle.count, 300)
        XCTAssertTrue(item.displayTitle.hasPrefix("Header line "))
        XCTAssertEqual(store.loadTextContent(id: item.id), longText)
    }

    func testSchemaMigrationFromV1ToV2AndQueryPlan() throws {
        let dbPath = tempDir.appendingPathComponent("history.sqlite").path
        do {
            let legacyDB = try SQLiteDatabase(path: dbPath)
            try legacyDB.executeRaw(
                """
                CREATE TABLE items (
                    id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    content_hash TEXT NOT NULL UNIQUE,
                    text_content TEXT,
                    blob_filename TEXT,
                    thumbnail_filename TEXT,
                    file_paths_json TEXT,
                    image_width INTEGER,
                    image_height INTEGER,
                    searchable_text TEXT NOT NULL,
                    source_app_bundle_id TEXT
                );
                CREATE INDEX idx_items_created_at ON items(created_at DESC);
                CREATE INDEX idx_items_content_hash ON items(content_hash);
                PRAGMA user_version = 1;
                """
            )
            let legacyID = UUID().uuidString
            try legacyDB.execute(
                """
                INSERT INTO items (
                    id, kind, created_at, content_hash, text_content, searchable_text
                ) VALUES (?, 'text', 100.0, 'legacy-hash', 'Migrated Note', 'Migrated Note');
                """,
                bindings: [.text(legacyID)]
            )
        }

        let store = try HistoryStore(directory: tempDir)
        let searched = try store.fetchItems(query: "migrated", includeFullText: false)
        XCTAssertEqual(searched.count, 1)
        XCTAssertEqual(searched[0].displayTitle, "Migrated Note")
        XCTAssertEqual(searched[0].displaySubtitle, "13 chars")

        let verifyDB = try SQLiteDatabase(path: dbPath)
        XCTAssertEqual(try verifyDB.query("PRAGMA user_version;").first?.int(at: 0), 2)

        let indexes = try verifyDB.query("PRAGMA index_list(items);").compactMap { $0.string(at: 1) }
        XCTAssertFalse(indexes.contains("idx_items_content_hash"))
        XCTAssertTrue(indexes.contains("idx_items_created_at"))

        let searchableStored = try verifyDB.query("SELECT searchable_text FROM items LIMIT 1;").first?.string(at: 0)
        XCTAssertEqual(searchableStored, "")

        let planDetails = try verifyDB.query(
            "EXPLAIN QUERY PLAN SELECT id FROM items ORDER BY created_at DESC, rowid DESC LIMIT 100;"
        ).compactMap { $0.string(at: 3) }.joined(separator: " ")
        XCTAssertFalse(planDetails.localizedCaseInsensitiveContains("TEMP B-TREE"), "Unexpected temp sort: \(planDetails)")
    }

    func testBatchTrimExceedingChunkSize() throws {
        let store = try HistoryStore(directory: tempDir)
        for i in 1...600 {
            try store.record(
                payload: .text("entry-\(i)"),
                maxItems: 1_000,
                createdAt: Date(timeIntervalSince1970: Double(i))
            )
        }
        XCTAssertEqual(try store.count(), 600)

        try store.trim(maxItems: 5)
        let remaining = try store.fetchItems()
        XCTAssertEqual(remaining.map(\.textContent), ["entry-600", "entry-599", "entry-598", "entry-597", "entry-596"])
    }

    func testDisplayTitleBoundsAndWhitespaceHandling() {
        let whitespaceOnly = ClipboardItem(
            kind: .text,
            contentHash: "h1",
            textContent: "   \n\t\r\n   "
        )
        XCTAssertEqual(whitespaceOnly.displayTitle, "(Whitespace)")

        let multiline = ClipboardItem(
            kind: .text,
            contentHash: "h2",
            textContent: "  first\r\nsecond\nthird  "
        )
        XCTAssertEqual(multiline.displayTitle, "first second third")

        let huge = ClipboardItem(
            kind: .text,
            contentHash: "h3",
            textContent: String(repeating: "a", count: 5_000)
        )
        XCTAssertEqual(huge.displayTitle.count, 300)
        XCTAssertEqual(huge.displaySubtitle, "5000 chars")
    }
}

func makeTestPNG(width: Int, height: Int, color: (UInt8, UInt8, UInt8)) -> Data {
    let bytesPerPixel = 4
    let bytesPerRow = width * bytesPerPixel
    var pixels = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
    for i in stride(from: 0, to: pixels.count, by: 4) {
        pixels[i] = color.0
        pixels[i + 1] = color.1
        pixels[i + 2] = color.2
        pixels[i + 3] = 255
    }
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let image = ctx.makeImage()!
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}
