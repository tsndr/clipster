import AppKit
import ClipsterCore
import CoreGraphics
import Foundation
import ImageIO
import Observation

enum FilePreview {
    case thumbnail(NSImage)
    case icon(NSImage)

    var image: NSImage {
        switch self {
        case .thumbnail(let image), .icon(let image):
            return image
        }
    }

    func isSame(as other: FilePreview) -> Bool {
        switch (self, other) {
        case (.thumbnail(let lhs), .thumbnail(let rhs)),
             (.icon(let lhs), .icon(let rhs)):
            return lhs === rhs
        default:
            return false
        }
    }
}

private final class FilePreviewCacheEntry: NSObject {
    let preview: FilePreview

    init(_ preview: FilePreview) {
        self.preview = preview
    }
}

private struct FilePreviewProbe: Sendable {
    let exists: Bool
    let resolvedURL: URL?
    let cacheKey: String?
    let isImageCandidate: Bool
}

@MainActor
@Observable
final class HistoryViewModel {
    private static let pageSize = 200
    private static let loadMoreThreshold = 20
    private static let searchDebounceDelay: Duration = .milliseconds(60)

    var searchQuery: String = "" {
        didSet {
            if !suppressSearchReload && oldValue != searchQuery {
                scheduleSearchReload()
            }
        }
    }
    private(set) var items: [ClipboardItem] = []
    var selectedItemID: UUID?
    var statusMessage: String?
    private(set) var focusTrigger = 0
    private(set) var mediaReloadToken = 0
    private(set) var loadedThumbnails: [UUID: NSImage] = [:]
    private(set) var loadedFilePreviews: [String: FilePreview] = [:]

    private let store: HistoryStore
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private let filePreviewCache = NSCache<NSString, FilePreviewCacheEntry>()
    private let onSelectItem: (ClipboardItem) -> Void

    private var suppressSearchReload = false
    private var loadedLimit = pageSize
    private var canLoadMore = false
    private var isLoadingMore = false
    private var searchTask: Task<Void, Never>?
    private var hasPendingSearch = false
    private var inFlightThumbnailIDs: Set<UUID> = []
    private var inFlightFilePreviewPaths: Set<String> = []
    private var validatedFilePathsInSession: Set<String> = []

    init(store: HistoryStore, onSelectItem: @escaping (ClipboardItem) -> Void) {
        self.store = store
        self.onSelectItem = onSelectItem
        self.thumbnailCache.countLimit = 200
        self.filePreviewCache.countLimit = 200
    }

    func requestSearchFocus() {
        focusTrigger &+= 1
    }

    func prepareForDisplay() {
        searchTask?.cancel()
        searchTask = nil
        hasPendingSearch = false
        statusMessage = nil
        loadedLimit = Self.pageSize
        isLoadingMore = false

        // Re-validate disk state on each panel open without discarding fingerprint-cached previews.
        validatedFilePathsInSession.removeAll()
        inFlightFilePreviewPaths.removeAll()
        mediaReloadToken &+= 1

        suppressSearchReload = true
        searchQuery = ""
        suppressSearchReload = false

        let fetched = (try? store.fetchItems(
            query: "",
            limit: loadedLimit + 1,
            includeFullText: false
        )) ?? []
        applyFetchedRows(fetched, limit: loadedLimit, resetSelectionToFirst: true)
        focusTrigger &+= 1
    }

    func reload() {
        searchTask?.cancel()
        let query = searchQuery
        let limit = loadedLimit
        let store = self.store
        searchTask = Task { [weak self] in
            let fetched = await Task.detached(priority: .userInitiated) {
                (try? store.fetchItems(query: query, limit: limit + 1, includeFullText: false)) ?? []
            }.value
            guard !Task.isCancelled, let self, self.searchQuery == query else { return }
            self.hasPendingSearch = false
            self.applyFetchedRows(fetched, limit: limit, resetSelectionToFirst: false)
        }
    }

    func loadMoreIfNeeded(for item: ClipboardItem) {
        guard canLoadMore, !isLoadingMore else { return }
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              index >= max(0, items.count - Self.loadMoreThreshold) else {
            return
        }

        isLoadingMore = true
        let nextLimit = loadedLimit + Self.pageSize
        let query = searchQuery
        let store = self.store

        Task { [weak self] in
            let fetched = await Task.detached(priority: .userInitiated) {
                (try? store.fetchItems(query: query, limit: nextLimit + 1, includeFullText: false)) ?? []
            }.value
            guard let self else { return }
            self.isLoadingMore = false
            guard self.searchQuery == query else { return }
            self.loadedLimit = nextLimit
            self.applyFetchedRows(fetched, limit: nextLimit, resetSelectionToFirst: false)
        }
    }

    func moveSelection(delta: Int) {
        guard !items.isEmpty else {
            selectedItemID = nil
            return
        }
        guard let currentID = selectedItemID,
              let currentIndex = items.firstIndex(where: { $0.id == currentID }) else {
            selectedItemID = items.first?.id
            return
        }
        let nextIndex = min(max(currentIndex + delta, 0), items.count - 1)
        selectedItemID = items[nextIndex].id
    }

    func activateSelected() {
        flushPendingSearchIfNeeded()
        guard let currentID = selectedItemID,
              let item = items.first(where: { $0.id == currentID }) else {
            return
        }
        activate(item)
    }

    private func flushPendingSearchIfNeeded() {
        guard hasPendingSearch else { return }
        searchTask?.cancel()
        searchTask = nil
        hasPendingSearch = false

        let fetched = (try? store.fetchItems(
            query: searchQuery,
            limit: loadedLimit + 1,
            includeFullText: false
        )) ?? []
        applyFetchedRows(fetched, limit: loadedLimit, resetSelectionToFirst: false)
    }

    func activate(_ item: ClipboardItem) {
        onSelectItem(item)
    }

    func deleteSelected() {
        guard let currentID = selectedItemID,
              let item = items.first(where: { $0.id == currentID }) else {
            return
        }
        delete(item)
    }

    func delete(_ item: ClipboardItem) {
        let previousIndex = items.firstIndex(where: { $0.id == item.id })
        try? store.delete(id: item.id)
        if let thumb = item.thumbnailFilename {
            thumbnailCache.removeObject(forKey: thumb as NSString)
        }
        if let blob = item.blobFilename {
            thumbnailCache.removeObject(forKey: blob as NSString)
        }
        loadedThumbnails.removeValue(forKey: item.id)

        if let previousIndex {
            items.remove(at: previousIndex)
            if !items.isEmpty {
                let clamped = min(previousIndex, items.count - 1)
                selectedItemID = items[clamped].id
            } else {
                selectedItemID = nil
            }
        } else {
            items.removeAll { $0.id == item.id }
            selectedItemID = items.first?.id
        }
    }

    func cachedThumbnail(for item: ClipboardItem) -> NSImage? {
        guard item.kind == .image else { return nil }
        if let loaded = loadedThumbnails[item.id] {
            return loaded
        }
        guard let filename = item.thumbnailFilename ?? item.blobFilename else {
            return nil
        }
        return thumbnailCache.object(forKey: filename as NSString)
    }

    func cachedFilePreview(for item: ClipboardItem) -> FilePreview? {
        guard item.kind == .files, let firstPath = item.filePaths.first else {
            return nil
        }
        return loadedFilePreviews[firstPath]
    }

    func loadMediaIfNeeded(for item: ClipboardItem) async {
        switch item.kind {
        case .text:
            return
        case .image:
            await loadThumbnailIfNeeded(for: item)
        case .files:
            await loadFilePreviewIfNeeded(for: item)
        }
    }

    private func scheduleSearchReload() {
        searchTask?.cancel()
        loadedLimit = Self.pageSize
        isLoadingMore = false
        hasPendingSearch = true

        let query = searchQuery
        let limit = loadedLimit
        let store = self.store

        searchTask = Task { [weak self] in
            if !query.isEmpty {
                try? await Task.sleep(for: Self.searchDebounceDelay)
                guard !Task.isCancelled else { return }
            }
            let fetched = await Task.detached(priority: .userInitiated) {
                (try? store.fetchItems(query: query, limit: limit + 1, includeFullText: false)) ?? []
            }.value
            guard !Task.isCancelled, let self, self.searchQuery == query else { return }
            self.hasPendingSearch = false
            self.applyFetchedRows(fetched, limit: limit, resetSelectionToFirst: false)
        }
    }

    private func applyFetchedRows(_ fetched: [ClipboardItem], limit: Int, resetSelectionToFirst: Bool) {
        canLoadMore = fetched.count > limit
        let visible = canLoadMore ? Array(fetched.prefix(limit)) : fetched
        items = visible

        let validIDs = Set(visible.map(\.id))
        loadedThumbnails = loadedThumbnails.filter { validIDs.contains($0.key) }
        let validFilePaths = Set(visible.compactMap { $0.kind == .files ? $0.filePaths.first : nil })
        loadedFilePreviews = loadedFilePreviews.filter { validFilePaths.contains($0.key) }

        if !resetSelectionToFirst,
           let selectedItemID,
           visible.contains(where: { $0.id == selectedItemID }) {
            return
        }
        selectedItemID = visible.first?.id
    }

    private func loadThumbnailIfNeeded(for item: ClipboardItem) async {
        guard let filename = item.thumbnailFilename ?? item.blobFilename else { return }
        let key = filename as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            if loadedThumbnails[item.id] !== cached {
                loadedThumbnails[item.id] = cached
            }
            return
        }
        guard !inFlightThumbnailIDs.contains(item.id) else { return }
        inFlightThumbnailIDs.insert(item.id)
        defer { inFlightThumbnailIDs.remove(item.id) }

        let store = self.store
        let isFallbackFullBlob = item.thumbnailFilename == nil
        let cgImage: CGImage? = await Task.detached(priority: .userInitiated) {
            guard let data = store.loadBlobData(filename: filename) else { return nil }
            if isFallbackFullBlob {
                return ImageProcessor.makeThumbnailCGImage(from: data, maxPixelSize: 128)
            }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }.value

        guard !Task.isCancelled, let cgImage else { return }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        thumbnailCache.setObject(image, forKey: key)
        loadedThumbnails[item.id] = image
    }

    private func loadFilePreviewIfNeeded(for item: ClipboardItem) async {
        guard let firstPath = item.filePaths.first else { return }
        guard !validatedFilePathsInSession.contains(firstPath),
              !inFlightFilePreviewPaths.contains(firstPath) else {
            return
        }

        let sessionToken = mediaReloadToken
        inFlightFilePreviewPaths.insert(firstPath)
        defer {
            if mediaReloadToken == sessionToken {
                inFlightFilePreviewPaths.remove(firstPath)
            }
        }

        let probe = await Task.detached(priority: .userInitiated) {
            Self.probeFile(atPath: firstPath)
        }.value

        guard !Task.isCancelled, mediaReloadToken == sessionToken else { return }
        guard probe.exists else {
            validatedFilePathsInSession.insert(firstPath)
            loadedFilePreviews.removeValue(forKey: firstPath)
            return
        }

        if let cacheKey = probe.cacheKey,
           let cached = filePreviewCache.object(forKey: cacheKey as NSString) {
            validatedFilePathsInSession.insert(firstPath)
            setLoadedFilePreview(cached.preview, forPath: firstPath)
            return
        }

        var cgThumbnail: CGImage?
        if probe.isImageCandidate, let resolvedURL = probe.resolvedURL {
            cgThumbnail = await Task.detached(priority: .userInitiated) {
                ImageProcessor.makeThumbnailCGImage(fromFileURL: resolvedURL, maxPixelSize: 128)
            }.value
            guard !Task.isCancelled, mediaReloadToken == sessionToken else { return }
        }

        let preview: FilePreview
        if let cgThumbnail {
            let image = NSImage(
                cgImage: cgThumbnail,
                size: NSSize(width: cgThumbnail.width, height: cgThumbnail.height)
            )
            preview = .thumbnail(image)
        } else {
            preview = .icon(NSWorkspace.shared.icon(forFile: firstPath))
        }

        validatedFilePathsInSession.insert(firstPath)
        if let cacheKey = probe.cacheKey {
            filePreviewCache.setObject(FilePreviewCacheEntry(preview), forKey: cacheKey as NSString)
        }
        setLoadedFilePreview(preview, forPath: firstPath)
    }

    private func setLoadedFilePreview(_ preview: FilePreview, forPath path: String) {
        if let existing = loadedFilePreviews[path], existing.isSame(as: preview) {
            return
        }
        loadedFilePreviews[path] = preview
    }

    private nonisolated static func probeFile(atPath path: String) -> FilePreviewProbe {
        let url = URL(fileURLWithPath: path)
        let resolvedURL = url.resolvingSymlinksInPath()
        guard let values = try? resolvedURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .contentModificationDateKey,
            .fileSizeKey
        ]) else {
            let exists = FileManager.default.fileExists(atPath: path)
            return FilePreviewProbe(exists: exists, resolvedURL: nil, cacheKey: nil, isImageCandidate: false)
        }

        let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        let size = values.fileSize ?? 0
        let cacheKey = "\(path)|\(mtime)|\(size)"
        let cloudValues = try? resolvedURL.resourceValues(forKeys: [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ])
        let isDownloaded = !(cloudValues?.isUbiquitousItem == true && cloudValues?.ubiquitousItemDownloadingStatus == .notDownloaded)
        let isImageCandidate = values.isRegularFile == true
            && isDownloaded
            && size > 0
            && size <= ImageProcessor.maxFileThumbnailBytes
            && ImageProcessor.isImageFile(at: resolvedURL)

        return FilePreviewProbe(
            exists: true,
            resolvedURL: resolvedURL,
            cacheKey: cacheKey,
            isImageCandidate: isImageCandidate
        )
    }
}
