import AppKit
import ClipsterCore
import CoreGraphics
import Foundation
import ImageIO
import Observation

private final class FileIconCacheEntry: NSObject {
    let image: NSImage?

    init(_ image: NSImage?) {
        self.image = image
    }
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
    private(set) var loadedThumbnails: [UUID: NSImage] = [:]
    private(set) var loadedFileIcons: [String: NSImage] = [:]

    private let store: HistoryStore
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private let fileIconCache = NSCache<NSString, FileIconCacheEntry>()
    private let onSelectItem: (ClipboardItem) -> Void

    private var suppressSearchReload = false
    private var loadedLimit = pageSize
    private var canLoadMore = false
    private var isLoadingMore = false
    private var searchTask: Task<Void, Never>?
    private var inFlightThumbnailIDs: Set<UUID> = []
    private var inFlightFileIconPaths: Set<String> = []

    init(store: HistoryStore, onSelectItem: @escaping (ClipboardItem) -> Void) {
        self.store = store
        self.onSelectItem = onSelectItem
        self.thumbnailCache.countLimit = 200
        self.fileIconCache.countLimit = 200
    }

    func requestSearchFocus() {
        focusTrigger &+= 1
    }

    func prepareForDisplay() {
        searchTask?.cancel()
        searchTask = nil
        statusMessage = nil
        loadedLimit = Self.pageSize
        isLoadingMore = false

        // Clear per-session file icon cache so moved/deleted files reflect current disk state.
        fileIconCache.removeAllObjects()
        loadedFileIcons.removeAll()
        inFlightFileIconPaths.removeAll()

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
        guard let currentID = selectedItemID,
              let item = items.first(where: { $0.id == currentID }) else {
            return
        }
        activate(item)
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

    func cachedFileIcon(for item: ClipboardItem) -> NSImage? {
        guard item.kind == .files, let firstPath = item.filePaths.first else {
            return nil
        }
        if let loaded = loadedFileIcons[firstPath] {
            return loaded
        }
        return fileIconCache.object(forKey: firstPath as NSString)?.image
    }

    func loadMediaIfNeeded(for item: ClipboardItem) async {
        switch item.kind {
        case .text:
            return
        case .image:
            await loadThumbnailIfNeeded(for: item)
        case .files:
            await loadFileIconIfNeeded(for: item)
        }
    }

    private func scheduleSearchReload() {
        searchTask?.cancel()
        loadedLimit = Self.pageSize
        isLoadingMore = false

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
            self.applyFetchedRows(fetched, limit: limit, resetSelectionToFirst: false)
        }
    }

    private func applyFetchedRows(_ fetched: [ClipboardItem], limit: Int, resetSelectionToFirst: Bool) {
        canLoadMore = fetched.count > limit
        let visible = canLoadMore ? Array(fetched.prefix(limit)) : fetched
        items = visible

        let validIDs = Set(visible.map(\.id))
        loadedThumbnails = loadedThumbnails.filter { validIDs.contains($0.key) }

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
            loadedThumbnails[item.id] = cached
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

    private func loadFileIconIfNeeded(for item: ClipboardItem) async {
        guard let firstPath = item.filePaths.first else { return }
        let key = firstPath as NSString
        if let entry = fileIconCache.object(forKey: key) {
            if let image = entry.image {
                loadedFileIcons[firstPath] = image
            }
            return
        }
        guard !inFlightFileIconPaths.contains(firstPath) else { return }
        inFlightFileIconPaths.insert(firstPath)
        defer { inFlightFileIconPaths.remove(firstPath) }

        let exists = await Task.detached(priority: .utility) {
            FileManager.default.fileExists(atPath: firstPath)
        }.value

        guard !Task.isCancelled else { return }
        if exists {
            let icon = NSWorkspace.shared.icon(forFile: firstPath)
            fileIconCache.setObject(FileIconCacheEntry(icon), forKey: key)
            loadedFileIcons[firstPath] = icon
        } else {
            fileIconCache.setObject(FileIconCacheEntry(nil), forKey: key)
        }
    }
}
