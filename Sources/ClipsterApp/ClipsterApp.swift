import AppKit
import ClipsterCore
import SwiftUI

@main
struct ClipsterEntry {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private static let reopenNotificationName = Notification.Name("com.tsndr.clipster.reopen")

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var dropdownViewModel: MenuBarDropdownViewModel?
    private var lastPopoverCloseUptime: TimeInterval = 0
    private var store: HistoryStore?
    private let settingsStore = SettingsStore()
    private let hotKeyManager = HotKeyManager()
    private let updateManager = UpdateManager()
    private var monitor: ClipboardMonitor?
    private var pasteService: PasteService?
    private var panelController: HistoryPanelController?
    private var settingsObserverID: UUID?
    private var reopenObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier, hasOtherRunningInstance(bundleIdentifier: bundleID) {
            DistributedNotificationCenter.default().postNotificationName(
                Self.reopenNotificationName,
                object: bundleID,
                userInfo: nil,
                deliverImmediately: true
            )
            NSApp.terminate(nil)
            return
        }

        let historyStore: HistoryStore
        do {
            historyStore = try HistoryStore()
        } catch {
            presentFatalError(error)
            NSApp.terminate(nil)
            return
        }

        let pasteboardClient = SystemPasteboardClient()
        let clipboardMonitor = ClipboardMonitor(
            pasteboard: pasteboardClient,
            store: historyStore,
            settingsStore: settingsStore
        )
        let paste = PasteService(pasteboard: pasteboardClient, store: historyStore)
        let panel = HistoryPanelController(
            store: historyStore,
            settingsStore: settingsStore,
            pasteService: paste,
            monitor: clipboardMonitor
        )

        self.store = historyStore
        self.monitor = clipboardMonitor
        self.pasteService = paste
        self.panelController = panel
        self.dropdownViewModel = MenuBarDropdownViewModel(
            settingsStore: settingsStore,
            pasteService: paste
        )

        clipboardMonitor.onItemRecorded = { [weak panel] _ in
            panel?.refreshIfVisible()
        }
        clipboardMonitor.start()
        updateManager.start()

        if let bundleID = Bundle.main.bundleIdentifier {
            reopenObserver = DistributedNotificationCenter.default().addObserver(
                forName: Self.reopenNotificationName,
                object: bundleID,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleReopen()
                }
            }
        }

        applySettings(settingsStore.load())

        settingsObserverID = settingsStore.observe { [weak self] updated in
            Task { @MainActor [weak self] in
                self?.applySettings(updated)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        handleReopen()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        updateManager.stop()
        monitor?.stop()
        hotKeyManager.unregister()
        if let id = settingsObserverID {
            settingsStore.removeObserver(id)
        }
        if let reopenObserver {
            DistributedNotificationCenter.default().removeObserver(reopenObserver)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        lastPopoverCloseUptime = ProcessInfo.processInfo.systemUptime
    }

    private func hasOtherRunningInstance(bundleIdentifier: String) -> Bool {
        let currentPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .contains { $0.processIdentifier != currentPID && !$0.isTerminated }
    }

    private func handleReopen() {
        settingsStore.restoreMenuBarIconIfHidden()
        ensureStatusItem()
        updateManager.checkIfInvokedIntervalElapsed()
    }

    private func ensureStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = MenuBarIcon.makeImage()
            button.toolTip = "Clipster"
            button.target = self
            button.action = #selector(togglePopover)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        self.statusItem = item
    }

    private func removeStatusItem() {
        closePopover()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func ensurePopover() -> NSPopover? {
        if let existing = popover {
            return existing
        }
        guard let dropdownViewModel else { return nil }

        let view = MenuBarDropdownView(
            viewModel: dropdownViewModel,
            updateManager: updateManager,
            onShowHistory: { [weak self] in
                self?.closePopover()
                self?.panelController?.show()
            },
            onClearHistory: { [weak self] in
                self?.performClearHistory()
            },
            onQuit: { [weak self] in
                self?.quitApp()
            }
        )
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = .preferredContentSize

        let newPopover = NSPopover()
        newPopover.behavior = .transient
        newPopover.animates = true
        newPopover.delegate = self
        newPopover.contentViewController = hosting
        self.popover = newPopover
        return newPopover
    }

    @objc private func togglePopover() {
        guard let popover = ensurePopover() else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        // Avoid immediately reopening when the status button click just dismissed the transient popover.
        if ProcessInfo.processInfo.systemUptime - lastPopoverCloseUptime < 0.2 {
            return
        }
        showPopover(popover)
    }

    private func showPopover(_ popover: NSPopover) {
        guard let button = statusItem?.button else { return }
        panelController?.capturePreviousAppIfNeeded()
        dropdownViewModel?.refresh()
        updateManager.checkIfInvokedIntervalElapsed()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if let window = popover.contentViewController?.view.window {
            window.makeKey()
            window.makeFirstResponder(nil)
        }
    }

    private func closePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
        }
    }

    private func applySettings(_ settings: AppSettings) {
        try? store?.trim(maxItems: settings.maxHistoryItems)
        panelController?.refreshIfVisible()

        if settings.hideMenuBarIcon {
            removeStatusItem()
        } else {
            ensureStatusItem()
        }

        if hotKeyManager.currentHotKey != settings.hotKey {
            hotKeyManager.register(settings.hotKey) { [weak self] in
                self?.closePopover()
                self?.panelController?.toggle()
            }
        }
    }

    private func performClearHistory() {
        try? store?.clearAll()
        panelController?.refreshIfVisible()
    }

    private func quitApp() {
        NSApp.terminate(nil)
    }

    private func presentFatalError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Clipster could not initialize storage"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .critical
        alert.runModal()
    }
}
