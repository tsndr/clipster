import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PasteboardMarker {
    public static let internalType = "com.clipster.internal"
}

public struct PasteboardSnapshot: Sendable {
    public let changeCount: Int
    public let types: Set<String>
    public let fileURLs: [URL]
    public let imageData: Data?
    public let plainText: String?
    public let frontmostAppBundleID: String?

    public init(
        changeCount: Int,
        types: Set<String>,
        fileURLs: [URL] = [],
        imageData: Data? = nil,
        plainText: String? = nil,
        frontmostAppBundleID: String? = nil
    ) {
        self.changeCount = changeCount
        self.types = types
        self.fileURLs = fileURLs
        self.imageData = imageData
        self.plainText = plainText
        self.frontmostAppBundleID = frontmostAppBundleID
    }
}

public enum PasteboardWriteRequest: Equatable, Sendable {
    case text(String)
    case image(Data)
    case files([URL])
}

@MainActor
public protocol PasteboardClient: AnyObject {
    func currentChangeCount() -> Int
    func readSnapshot() -> PasteboardSnapshot
    @discardableResult
    func write(_ request: PasteboardWriteRequest) -> Int?
}

@MainActor
public final class SystemPasteboardClient: PasteboardClient {
    private let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public func currentChangeCount() -> Int {
        pasteboard.changeCount
    }

    public func readSnapshot() -> PasteboardSnapshot {
        let changeCount = pasteboard.changeCount
        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        let fileURLs: [URL]
        if let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            fileURLs = objects.filter(\.isFileURL)
        } else {
            fileURLs = []
        }

        let imageData = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
        let plainText = pasteboard.string(forType: .string)

        return PasteboardSnapshot(
            changeCount: changeCount,
            types: types,
            fileURLs: fileURLs,
            imageData: imageData,
            plainText: plainText,
            frontmostAppBundleID: frontmostBundleID
        )
    }

    @discardableResult
    public func write(_ request: PasteboardWriteRequest) -> Int? {
        pasteboard.clearContents()
        let markerType = NSPasteboard.PasteboardType(PasteboardMarker.internalType)

        let success: Bool
        switch request {
        case .text(let string):
            success = pasteboard.setString(string, forType: .string)
        case .image(let pngData):
            var ok = pasteboard.setData(pngData, forType: .png)
            if let image = NSImage(data: pngData), let tiff = image.tiffRepresentation {
                ok = pasteboard.setData(tiff, forType: .tiff) || ok
            }
            success = ok
        case .files(let urls):
            success = pasteboard.writeObjects(urls as [NSURL])
        }

        guard success else { return nil }
        // Tagging self-writes prevents ClipboardMonitor from re-capturing restored items.
        pasteboard.setData(Data(), forType: markerType)
        return pasteboard.changeCount
    }
}

public struct ProcessedImage: Sendable {
    public let pngData: Data
    public let thumbnailData: Data?
    public let width: Int
    public let height: Int
}

public enum ImageProcessor {
    public static func process(rawData: Data, maxThumbnailPixelSize: Int = 128) -> ProcessedImage? {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        guard let pngData = encodePNG(cgImage) else { return nil }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxThumbnailPixelSize
        ]
        let thumbnailData: Data?
        if let thumbImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            thumbnailData = encodePNG(thumbImage)
        } else {
            thumbnailData = nil
        }

        return ProcessedImage(
            pngData: pngData,
            thumbnailData: thumbnailData,
            width: cgImage.width,
            height: cgImage.height
        )
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
