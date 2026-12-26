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
    func readSnapshot(ignoringTypes: Set<String>) -> PasteboardSnapshot?
    func readSnapshot() -> PasteboardSnapshot
    @discardableResult
    func write(_ request: PasteboardWriteRequest) -> Int?
}

public extension PasteboardClient {
    func readSnapshot(ignoringTypes: Set<String>) -> PasteboardSnapshot? {
        let snapshot = readSnapshot()
        guard snapshot.types.isDisjoint(with: ignoringTypes) else { return nil }
        return snapshot
    }
}

private final class LazyImagePasteboardProvider: NSObject, NSPasteboardItemDataProvider {
    private let pngData: Data

    init(pngData: Data) {
        self.pngData = pngData
    }

    func pasteboard(
        _ pasteboard: NSPasteboard?,
        item: NSPasteboardItem,
        provideDataForType type: NSPasteboard.PasteboardType
    ) {
        guard type == .tiff,
              let image = NSImage(data: pngData),
              let tiff = image.tiffRepresentation else {
            return
        }
        item.setData(tiff, forType: .tiff)
    }
}

@MainActor
public final class SystemPasteboardClient: PasteboardClient {
    private let pasteboard: NSPasteboard
    // Retain the active lazy TIFF provider until the next write replaces pasteboard contents.
    private var activeImageProvider: LazyImagePasteboardProvider?

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public func currentChangeCount() -> Int {
        pasteboard.changeCount
    }

    public func readSnapshot() -> PasteboardSnapshot {
        readSnapshot(ignoringTypes: []) ?? PasteboardSnapshot(changeCount: pasteboard.changeCount, types: [])
    }

    public func readSnapshot(ignoringTypes: Set<String>) -> PasteboardSnapshot? {
        let changeCount = pasteboard.changeCount
        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: ignoringTypes) else {
            return nil
        }

        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue),
           let objects = pasteboard.readObjects(
               forClasses: [NSURL.self],
               options: [.urlReadingFileURLsOnly: true]
           ) as? [URL] {
            let fileURLs = objects.filter(\.isFileURL)
            if !fileURLs.isEmpty {
                return PasteboardSnapshot(
                    changeCount: changeCount,
                    types: types,
                    fileURLs: fileURLs,
                    frontmostAppBundleID: frontmostBundleID
                )
            }
        }

        let hasPNG = types.contains(NSPasteboard.PasteboardType.png.rawValue)
        let hasTIFF = types.contains(NSPasteboard.PasteboardType.tiff.rawValue)
        if hasPNG || hasTIFF {
            let imageData = (hasPNG ? pasteboard.data(forType: .png) : nil)
                ?? (hasTIFF ? pasteboard.data(forType: .tiff) : nil)
            if let imageData, !imageData.isEmpty {
                return PasteboardSnapshot(
                    changeCount: changeCount,
                    types: types,
                    imageData: imageData,
                    frontmostAppBundleID: frontmostBundleID
                )
            }
        }

        let plainText = types.contains(NSPasteboard.PasteboardType.string.rawValue)
            ? pasteboard.string(forType: .string)
            : nil

        return PasteboardSnapshot(
            changeCount: changeCount,
            types: types,
            plainText: plainText,
            frontmostAppBundleID: frontmostBundleID
        )
    }

    @discardableResult
    public func write(_ request: PasteboardWriteRequest) -> Int? {
        pasteboard.clearContents()
        activeImageProvider = nil
        let markerType = NSPasteboard.PasteboardType(PasteboardMarker.internalType)

        let success: Bool
        switch request {
        case .text(let string):
            success = pasteboard.setString(string, forType: .string)
            if success {
                pasteboard.setData(Data(), forType: markerType)
            }
        case .image(let pngData):
            let item = NSPasteboardItem()
            let provider = LazyImagePasteboardProvider(pngData: pngData)
            var ok = item.setData(pngData, forType: .png)
            _ = item.setDataProvider(provider, forTypes: [.tiff])
            _ = item.setData(Data(), forType: markerType)
            ok = ok && pasteboard.writeObjects([item])
            if ok {
                activeImageProvider = provider
            }
            success = ok
        case .files(let urls):
            success = pasteboard.writeObjects(urls as [NSURL])
            if success {
                pasteboard.setData(Data(), forType: markerType)
            }
        }

        guard success else { return nil }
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
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            return nil
        }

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

        // Reuse valid upright PNG data directly to avoid decoding and re-encoding large screenshots.
        if (CGImageSourceGetType(source) as String?) == UTType.png.identifier,
           let thumbnailData,
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           width > 0, height > 0 {
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            if orientation == 1 {
                return ProcessedImage(
                    pngData: rawData,
                    thumbnailData: thumbnailData,
                    width: width,
                    height: height
                )
            }
        }

        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let pngData = encodePNG(cgImage) else {
            return nil
        }

        return ProcessedImage(
            pngData: pngData,
            thumbnailData: thumbnailData,
            width: cgImage.width,
            height: cgImage.height
        )
    }

    public static func makeThumbnailCGImage(from rawData: Data, maxPixelSize: Int = 128) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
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
