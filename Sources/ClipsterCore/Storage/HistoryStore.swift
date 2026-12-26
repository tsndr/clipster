import Foundation

public final class HistoryStore: @unchecked Sendable {
    public let baseDirectory: URL
    public let blobsDirectory: URL
    public let databaseURL: URL

    private let db: SQLiteDatabase
    private let lock = NSLock()
    private let fileManager = FileManager.default

    public static func defaultStorageDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Clipster", isDirectory: true)
    }

    public init(directory: URL = HistoryStore.defaultStorageDirectory()) throws {
        self.baseDirectory = directory
        self.blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        self.databaseURL = directory.appendingPathComponent("history.sqlite", isDirectory: false)

        try fileManager.createDirectory(
            at: baseDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDirectory.path)

        try fileManager.createDirectory(
            at: blobsDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blobsDirectory.path)

        self.db = try SQLiteDatabase(path: databaseURL.path)
        try migrate()
    }

    @discardableResult
    public func record(
        payload: ClipboardPayload,
        sourceAppBundleID: String? = nil,
        maxItems: Int = AppSettings.defaultMaxHistoryItems,
        createdAt: Date = Date()
    ) throws -> ClipboardItem {
        let clampedLimit = AppSettings.clampHistoryLimit(maxItems)
        let hash = payload.contentHash()
        let timestamp = createdAt.timeIntervalSince1970

        var filesToDelete: [String] = []
        let recordedItem: ClipboardItem = try lock.withLock {
            if let existing = try findByHashLocked(hash) {
                try db.execute(
                    """
                    UPDATE items
                    SET created_at = ?, source_app_bundle_id = COALESCE(?, source_app_bundle_id)
                    WHERE id = ?;
                    """,
                    bindings: [
                        .double(timestamp),
                        sourceAppBundleID.map { .text($0) } ?? .null,
                        .text(existing.id.uuidString)
                    ]
                )
                filesToDelete = try trimLocked(maxItems: clampedLimit)
                return ClipboardItem(
                    id: existing.id,
                    kind: existing.kind,
                    createdAt: createdAt,
                    contentHash: existing.contentHash,
                    textContent: existing.textContent,
                    blobFilename: existing.blobFilename,
                    thumbnailFilename: existing.thumbnailFilename,
                    filePaths: existing.filePaths,
                    imageWidth: existing.imageWidth,
                    imageHeight: existing.imageHeight,
                    searchableText: existing.searchableText,
                    sourceAppBundleID: sourceAppBundleID ?? existing.sourceAppBundleID
                )
            }

            let id = UUID()
            var textContent: String?
            var blobFilename: String?
            var thumbnailFilename: String?
            var filePaths: [String] = []
            var imageWidth: Int?
            var imageHeight: Int?

            switch payload {
            case .text(let string):
                textContent = string
            case .image(let pngData, let thumbData, let width, let height):
                let fullFile = "\(id.uuidString).png"
                try writeBlobLocked(pngData, filename: fullFile)
                blobFilename = fullFile
                if let thumbData {
                    let thumbFile = "\(id.uuidString)_thumb.png"
                    try writeBlobLocked(thumbData, filename: thumbFile)
                    thumbnailFilename = thumbFile
                }
                imageWidth = width
                imageHeight = height
            case .files(let paths):
                filePaths = paths
            }

            let searchableText = payload.makeSearchableText()
            let filePathsJSON: String? = filePaths.isEmpty
                ? nil
                : String(data: try JSONEncoder().encode(filePaths), encoding: .utf8)

            do {
                try db.inTransaction {
                    try db.execute(
                        """
                        INSERT INTO items (
                            id, kind, created_at, content_hash, text_content,
                            blob_filename, thumbnail_filename, file_paths_json,
                            image_width, image_height, searchable_text, source_app_bundle_id
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                        """,
                        bindings: [
                            .text(id.uuidString),
                            .text(payload.kind.rawValue),
                            .double(timestamp),
                            .text(hash),
                            textContent.map { .text($0) } ?? .null,
                            blobFilename.map { .text($0) } ?? .null,
                            thumbnailFilename.map { .text($0) } ?? .null,
                            filePathsJSON.map { .text($0) } ?? .null,
                            imageWidth.map { .integer(Int64($0)) } ?? .null,
                            imageHeight.map { .integer(Int64($0)) } ?? .null,
                            .text(searchableText),
                            sourceAppBundleID.map { .text($0) } ?? .null
                        ]
                    )
                    filesToDelete = try trimLocked(maxItems: clampedLimit)
                }
            } catch {
                if let blobFilename { removeBlobFile(blobFilename) }
                if let thumbnailFilename { removeBlobFile(thumbnailFilename) }
                throw error
            }

            return ClipboardItem(
                id: id,
                kind: payload.kind,
                createdAt: createdAt,
                contentHash: hash,
                textContent: textContent,
                blobFilename: blobFilename,
                thumbnailFilename: thumbnailFilename,
                filePaths: filePaths,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                searchableText: searchableText,
                sourceAppBundleID: sourceAppBundleID
            )
        }

        for filename in filesToDelete {
            removeBlobFile(filename)
        }
        return recordedItem
    }

    public func fetchItems(query: String = "", limit: Int = AppSettings.maxHistoryItemsLimit) throws -> [ClipboardItem] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map { String($0).lowercased() }

        return try lock.withLock {
            let rows: [SQLiteRow]
            if tokens.isEmpty {
                rows = try db.query(
                    """
                    SELECT id, kind, created_at, content_hash, text_content,
                           blob_filename, thumbnail_filename, file_paths_json,
                           image_width, image_height, searchable_text, source_app_bundle_id
                    FROM items
                    ORDER BY created_at DESC, rowid DESC
                    LIMIT ?;
                    """,
                    bindings: [.integer(Int64(max(1, limit)))]
                )
            } else {
                let whereClauses = tokens.map { _ in "LOWER(searchable_text) LIKE ? ESCAPE '\\'" }
                    .joined(separator: " AND ")
                var bindings: [SQLiteValue] = tokens.map { token in
                    .text("%\(escapeLikePattern(token))%")
                }
                bindings.append(.integer(Int64(max(1, limit))))
                rows = try db.query(
                    """
                    SELECT id, kind, created_at, content_hash, text_content,
                           blob_filename, thumbnail_filename, file_paths_json,
                           image_width, image_height, searchable_text, source_app_bundle_id
                    FROM items
                    WHERE \(whereClauses)
                    ORDER BY created_at DESC, rowid DESC
                    LIMIT ?;
                    """,
                    bindings: bindings
                )
            }
            return rows.compactMap(mapRow)
        }
    }

    public func count() throws -> Int {
        try lock.withLock {
            let rows = try db.query("SELECT COUNT(*) FROM items;")
            return rows.first?.int(at: 0) ?? 0
        }
    }

    public func trim(maxItems: Int) throws {
        let clampedLimit = AppSettings.clampHistoryLimit(maxItems)
        let filesToDelete = try lock.withLock {
            try db.inTransaction {
                try trimLocked(maxItems: clampedLimit)
            }
        }
        for filename in filesToDelete {
            removeBlobFile(filename)
        }
    }

    public func delete(id: UUID) throws {
        let filesToDelete: [String] = try lock.withLock {
            let rows = try db.query(
                "SELECT blob_filename, thumbnail_filename FROM items WHERE id = ?;",
                bindings: [.text(id.uuidString)]
            )
            var files: [String] = []
            for row in rows {
                if let b = row.string(at: 0) { files.append(b) }
                if let t = row.string(at: 1) { files.append(t) }
            }
            try db.execute("DELETE FROM items WHERE id = ?;", bindings: [.text(id.uuidString)])
            return files
        }
        for filename in filesToDelete {
            removeBlobFile(filename)
        }
    }

    public func promoteToTop(id: UUID, at date: Date = Date()) throws {
        try lock.withLock {
            let topRows = try db.query(
                "SELECT id, created_at FROM items ORDER BY created_at DESC, rowid DESC LIMIT 1;"
            )
            if topRows.first?.string(at: 0) == id.uuidString {
                return
            }

            let newestTimestamp = topRows.first?.double(at: 1) ?? 0
            // Ensure promoted timestamp sorts strictly ahead even within the same clock tick.
            let targetTimestamp = max(date.timeIntervalSince1970, newestTimestamp + 0.001)

            try db.execute(
                "UPDATE items SET created_at = ? WHERE id = ?;",
                bindings: [.double(targetTimestamp), .text(id.uuidString)]
            )
        }
    }

    public func clearAll() throws {
        try lock.withLock {
            try db.execute("DELETE FROM items;")
            if let contents = try? fileManager.contentsOfDirectory(at: blobsDirectory, includingPropertiesForKeys: nil) {
                for url in contents {
                    try? fileManager.removeItem(at: url)
                }
            }
        }
    }

    public func blobURL(for filename: String) -> URL? {
        guard !filename.isEmpty,
              !filename.contains("/"),
              !filename.contains("\\"),
              !filename.contains("..") else {
            return nil
        }
        return blobsDirectory.appendingPathComponent(filename, isDirectory: false)
    }

    public func loadBlobData(filename: String) -> Data? {
        guard let url = blobURL(for: filename) else { return nil }
        return try? Data(contentsOf: url)
    }

    private func migrate() throws {
        let versionRows = try db.query("PRAGMA user_version;")
        let currentVersion = versionRows.first?.int(at: 0) ?? 0
        if currentVersion < 1 {
            try db.inTransaction {
                try db.executeRaw(
                    """
                    CREATE TABLE IF NOT EXISTS items (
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
                    CREATE INDEX IF NOT EXISTS idx_items_created_at ON items(created_at DESC);
                    CREATE INDEX IF NOT EXISTS idx_items_content_hash ON items(content_hash);
                    PRAGMA user_version = 1;
                    """
                )
            }
        }
    }

    private func findByHashLocked(_ hash: String) throws -> ClipboardItem? {
        let rows = try db.query(
            """
            SELECT id, kind, created_at, content_hash, text_content,
                   blob_filename, thumbnail_filename, file_paths_json,
                   image_width, image_height, searchable_text, source_app_bundle_id
            FROM items
            WHERE content_hash = ?
            LIMIT 1;
            """,
            bindings: [.text(hash)]
        )
        return rows.first.flatMap(mapRow)
    }

    private func trimLocked(maxItems: Int) throws -> [String] {
        let overflowRows = try db.query(
            """
            SELECT id, blob_filename, thumbnail_filename
            FROM items
            ORDER BY created_at DESC, rowid DESC
            LIMIT -1 OFFSET ?;
            """,
            bindings: [.integer(Int64(maxItems))]
        )
        guard !overflowRows.isEmpty else { return [] }

        var filesToDelete: [String] = []
        for row in overflowRows {
            if let id = row.string(at: 0) {
                try db.execute("DELETE FROM items WHERE id = ?;", bindings: [.text(id)])
            }
            if let b = row.string(at: 1) { filesToDelete.append(b) }
            if let t = row.string(at: 2) { filesToDelete.append(t) }
        }
        return filesToDelete
    }

    private func writeBlobLocked(_ data: Data, filename: String) throws {
        guard let destination = blobURL(for: filename) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try data.write(to: destination, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    private func removeBlobFile(_ filename: String) {
        guard let url = blobURL(for: filename) else { return }
        try? fileManager.removeItem(at: url)
    }

    private func mapRow(_ row: SQLiteRow) -> ClipboardItem? {
        guard let idString = row.string(at: 0),
              let id = UUID(uuidString: idString),
              let kindRaw = row.string(at: 1),
              let kind = ClipboardItemKind(rawValue: kindRaw),
              let createdAtSec = row.double(at: 2),
              let contentHash = row.string(at: 3),
              let searchableText = row.string(at: 10) else {
            return nil
        }

        let filePaths: [String]
        if let json = row.string(at: 7),
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            filePaths = decoded
        } else {
            filePaths = []
        }

        return ClipboardItem(
            id: id,
            kind: kind,
            createdAt: Date(timeIntervalSince1970: createdAtSec),
            contentHash: contentHash,
            textContent: row.string(at: 4),
            blobFilename: row.string(at: 5),
            thumbnailFilename: row.string(at: 6),
            filePaths: filePaths,
            imageWidth: row.int(at: 8),
            imageHeight: row.int(at: 9),
            searchableText: searchableText,
            sourceAppBundleID: row.string(at: 11)
        )
    }

    private func escapeLikePattern(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
