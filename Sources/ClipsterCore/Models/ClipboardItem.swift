import CryptoKit
import Foundation

public enum ClipboardItemKind: String, Codable, Sendable, CaseIterable {
    case text
    case image
    case files
}

public struct ClipboardItem: Identifiable, Equatable, Sendable {
    private static let maxDisplayTitleCharacters = 300
    private static let maxLeadingWhitespaceScanCharacters = 4_096

    public let id: UUID
    public let kind: ClipboardItemKind
    public let createdAt: Date
    public let contentHash: String
    public let textContent: String?
    public let textCharacterCount: Int?
    public let blobFilename: String?
    public let thumbnailFilename: String?
    public let filePaths: [String]
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let searchableText: String
    public let sourceAppBundleID: String?
    public let displayTitle: String
    public let displaySubtitle: String

    public init(
        id: UUID = UUID(),
        kind: ClipboardItemKind,
        createdAt: Date = Date(),
        contentHash: String,
        textContent: String? = nil,
        textPreview: String? = nil,
        textCharacterCount: Int? = nil,
        blobFilename: String? = nil,
        thumbnailFilename: String? = nil,
        filePaths: [String] = [],
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        searchableText: String = "",
        sourceAppBundleID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.contentHash = contentHash
        self.textContent = textContent
        let resolvedCharCount: Int? = kind == .text
            ? (textCharacterCount ?? textContent?.count ?? textPreview?.count ?? 0)
            : nil
        self.textCharacterCount = resolvedCharCount
        self.blobFilename = blobFilename
        self.thumbnailFilename = thumbnailFilename
        self.filePaths = filePaths
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.searchableText = searchableText
        self.sourceAppBundleID = sourceAppBundleID
        self.displayTitle = Self.makeDisplayTitle(
            kind: kind,
            text: textPreview ?? textContent,
            filePaths: filePaths,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        self.displaySubtitle = Self.makeDisplaySubtitle(
            kind: kind,
            textCharacterCount: resolvedCharCount,
            filePaths: filePaths
        )
    }

    private static func makeDisplayTitle(
        kind: ClipboardItemKind,
        text: String?,
        filePaths: [String],
        imageWidth: Int?,
        imageHeight: Int?
    ) -> String {
        switch kind {
        case .text:
            return makeTextDisplayTitle(from: text ?? "")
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

    private static func makeTextDisplayTitle(from text: String) -> String {
        guard !text.isEmpty else { return "(Whitespace)" }

        var index = text.startIndex
        var scannedWhitespace = 0
        while index < text.endIndex, scannedWhitespace < maxLeadingWhitespaceScanCharacters {
            let ch = text[index]
            if !ch.isWhitespace && !ch.isNewline {
                break
            }
            index = text.index(after: index)
            scannedWhitespace += 1
        }
        guard index < text.endIndex, scannedWhitespace < maxLeadingWhitespaceScanCharacters else {
            return "(Whitespace)"
        }

        var result = ""
        result.reserveCapacity(min(text.utf8.count, maxDisplayTitleCharacters))
        var collected = 0
        while index < text.endIndex, collected < maxDisplayTitleCharacters {
            let ch = text[index]
            if ch == "\r\n" || ch == "\n" || ch == "\r" {
                result.append(" ")
            } else {
                result.append(ch)
            }
            index = text.index(after: index)
            collected += 1
        }

        while let last = result.last, last.isWhitespace || last.isNewline {
            result.removeLast()
        }
        return result.isEmpty ? "(Whitespace)" : result
    }

    private static func makeDisplaySubtitle(
        kind: ClipboardItemKind,
        textCharacterCount: Int?,
        filePaths: [String]
    ) -> String {
        switch kind {
        case .text:
            let count = textCharacterCount ?? 0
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

    private static let textPrefix = Array("text:".utf8)
    private static let imagePrefix = Array("image:".utf8)
    private static let filesPrefix = Array("files:".utf8)
    private static let zeroByte: [UInt8] = [0]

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
            hasher.update(data: Self.textPrefix)
            var copy = string
            copy.withUTF8 { buffer in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(buffer))
            }
        case .image(let pngData, _, _, _):
            hasher.update(data: Self.imagePrefix)
            hasher.update(data: pngData)
        case .files(let paths):
            hasher.update(data: Self.filesPrefix)
            for var path in paths.sorted() {
                path.withUTF8 { buffer in
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(buffer))
                }
                hasher.update(data: Self.zeroByte)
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
