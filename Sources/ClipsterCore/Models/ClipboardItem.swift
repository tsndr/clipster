import CryptoKit
import Foundation

public enum ClipboardItemKind: String, Codable, Sendable, CaseIterable {
    case text
    case image
    case files
}

public struct ClipboardItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: ClipboardItemKind
    public let createdAt: Date
    public let contentHash: String
    public let textContent: String?
    public let blobFilename: String?
    public let thumbnailFilename: String?
    public let filePaths: [String]
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let searchableText: String
    public let sourceAppBundleID: String?

    public init(
        id: UUID = UUID(),
        kind: ClipboardItemKind,
        createdAt: Date = Date(),
        contentHash: String,
        textContent: String? = nil,
        blobFilename: String? = nil,
        thumbnailFilename: String? = nil,
        filePaths: [String] = [],
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        searchableText: String,
        sourceAppBundleID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.contentHash = contentHash
        self.textContent = textContent
        self.blobFilename = blobFilename
        self.thumbnailFilename = thumbnailFilename
        self.filePaths = filePaths
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.searchableText = searchableText
        self.sourceAppBundleID = sourceAppBundleID
    }

    public var displayTitle: String {
        switch kind {
        case .text:
            let trimmed = (textContent ?? "")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "(Whitespace)" : trimmed
        case .image:
            if let w = imageWidth, let h = imageHeight {
                return "Image (\(w)x\(h))"
            }
            return "Image"
        case .files:
            guard let first = filePaths.first else { return "Files" }
            let firstName = URL(fileURLWithPath: first).lastPathComponent
            if filePaths.count == 1 {
                return firstName
            }
            return "\(firstName) (+\(filePaths.count - 1) more)"
        }
    }

    public var displaySubtitle: String {
        switch kind {
        case .text:
            let count = textContent?.count ?? 0
            return "\(count) \(count == 1 ? "char" : "chars")"
        case .image:
            return "PNG Image"
        case .files:
            if filePaths.count == 1, let first = filePaths.first {
                return URL(fileURLWithPath: first).deletingLastPathComponent().path
            }
            return "\(filePaths.count) files"
        }
    }
}

public enum ClipboardPayload: Equatable, Sendable {
    case text(String)
    case image(pngData: Data, thumbnailData: Data?, width: Int, height: Int)
    case files([String])

    public var kind: ClipboardItemKind {
        switch self {
        case .text: return .text
        case .image: return .image
        case .files: return .files
        }
    }

    public func contentHash() -> String {
        var hasher = SHA256()
        switch self {
        case .text(let string):
            hasher.update(data: Data("text:".utf8))
            hasher.update(data: Data(string.utf8))
        case .image(let pngData, _, _, _):
            hasher.update(data: Data("image:".utf8))
            hasher.update(data: pngData)
        case .files(let paths):
            hasher.update(data: Data("files:".utf8))
            for path in paths.sorted() {
                hasher.update(data: Data(path.utf8))
                hasher.update(data: Data([0]))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func makeSearchableText() -> String {
        switch self {
        case .text(let string):
            return string
        case .image(_, _, let width, let height):
            return "image png \(width)x\(height)"
        case .files(let paths):
            let names = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
            return (["file", "files"] + names + paths).joined(separator: " ")
        }
    }
}
