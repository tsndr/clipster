import Foundation
import os

/// Thread-safe cleanup container for notification observers and keyed tasks, safe to drain from `deinit`.
public final class CleanupBag: @unchecked Sendable {
    private struct ObserverEntry {
        let center: NotificationCenter
        let token: NSObjectProtocol
    }

    private struct Storage {
        var observers: [ObserverEntry] = []
        var tasks: [String: Task<Void, Never>] = [:]
    }

    private let lock = OSAllocatedUnfairLock(uncheckedState: Storage())

    public init() {}

    public var hasObservers: Bool {
        lock.withLockUnchecked { !$0.observers.isEmpty }
    }

    public func addObserver(center: NotificationCenter, token: NSObjectProtocol) {
        lock.withLockUnchecked {
            $0.observers.append(ObserverEntry(center: center, token: token))
        }
    }

    public func setTask(_ task: Task<Void, Never>?, forKey key: String) {
        let previous = lock.withLockUnchecked { storage -> Task<Void, Never>? in
            let old = storage.tasks[key]
            storage.tasks[key] = task
            return old
        }
        previous?.cancel()
    }

    public func clearTask(forKey key: String) {
        setTask(nil, forKey: key)
    }

    public func cancelAndRemoveAll() {
        let snapshot = lock.withLockUnchecked { storage -> Storage in
            let current = storage
            storage = Storage()
            return current
        }
        for task in snapshot.tasks.values {
            task.cancel()
        }
        for entry in snapshot.observers {
            entry.center.removeObserver(entry.token)
        }
    }
}
