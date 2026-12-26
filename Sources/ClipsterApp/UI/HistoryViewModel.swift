import AppKit
import ClipsterCore
import Foundation
import Observation

@MainActor
@Observable
final class HistoryViewModel {
    var searchQuery: String = "" {
        didSet {
            if oldValue != searchQuery {
                reload()
            }
        }
    }
    private(set) var items: [ClipboardItem] = []
    var selectedItemID: UUID?
    var statusMessage: String?

    private let store: HistoryStore
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private let onSelectItem: (ClipboardItem) -> Void

    init(store: HistoryStore, onSelectItem: @escaping (ClipboardItem) -> Void) {
        self.store = store
        self.onSelectItem = onSelectItem
        self.thumbnailCache.countLimit = 200
    }

    func prepareForDisplay() {
        statusMessage = nil
        if !searchQuery.isEmpty {
            searchQuery = ""
        } else {
            reload()
        }
        selectedItemID = items.first?.id
    }

    func reload() {
        let fetched = (try? store.fetchItems(query: searchQuery)) ?? []
        items = fetched
        if let selectedItemID, fetched.contains(where: { $0.id == selectedItemID }) {
            return
        }
        selectedItemID = fetched.first?.id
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
        let fetched = (try? store.fetchItems(query: searchQuery)) ?? []
        items = fetched
        if let previousIndex, !fetched.isEmpty {
            let clamped = min(previousIndex, fetched.count - 1)
            selectedItemID = fetched[clamped].id
        } else {
            selectedItemID = fetched.first?.id
        }
    }

    func thumbnailImage(for item: ClipboardItem) -> NSImage? {
        guard item.kind == .image,
              let filename = item.thumbnailFilename ?? item.blobFilename else {
            return nil
        }
        let key = filename as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        guard let data = store.loadBlobData(filename: filename),
              let image = NSImage(data: data) else {
            return nil
        }
        thumbnailCache.setObject(image, forKey: key)
        return image
    }
}
