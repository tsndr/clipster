import AppKit
import Carbon
import ClipsterCore
import SwiftUI

private final class FloatingHistoryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class HistoryPanelController: NSObject, NSWindowDelegate {
    private let store: HistoryStore
    private let settingsStore: SettingsStore
    private let pasteService: PasteService
    private let monitor: ClipboardMonitor

    private var panel: FloatingHistoryPanel?
    private var viewModel: HistoryViewModel?
    private var previousApp: NSRunningApplication?
    private var keyMonitor: Any?
    private var focusTrigger = 0

    init(
        store: HistoryStore,
        settingsStore: SettingsStore,
        pasteService: PasteService,
        monitor: ClipboardMonitor
    ) {
        self.store = store
        self.settingsStore = settingsStore
        self.pasteService = pasteService
        self.monitor = monitor
        super.init()
    }

    func toggle() {
        if let panel, panel.isVisible {
            dismiss(restorePreviousApp: true)
        } else {
            show()
        }
    }

    func show() {
        let frontmost = NSWorkspace.shared.frontmostApplication
        if frontmost?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = frontmost
        }

        let panel = ensurePanel()
        viewModel?.prepareForDisplay()
        focusTrigger += 1
        updateHostingView()
        positionPanel(panel)

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    func dismiss(restorePreviousApp: Bool) {
        removeKeyMonitor()
        panel?.orderOut(nil)
        if restorePreviousApp {
            previousApp?.activate()
        }
    }

    func refreshIfVisible() {
        if panel?.isVisible == true {
            viewModel?.reload()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        removeKeyMonitor()
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> FloatingHistoryPanel {
        if let existing = panel {
            return existing
        }

        let vm = HistoryViewModel(store: store) { [weak self] item in
            self?.handleSelection(item)
        }
        self.viewModel = vm

        let newPanel = FloatingHistoryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.isMovableByWindowBackground = false
        newPanel.hidesOnDeactivate = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        newPanel.delegate = self

        self.panel = newPanel
        updateHostingView()
        return newPanel
    }

    private func updateHostingView() {
        guard let panel, let viewModel else { return }
        let rootView = HistoryPopupView(viewModel: viewModel, focusTrigger: focusTrigger)
        if let hosting = panel.contentView as? NSHostingView<HistoryPopupView> {
            hosting.rootView = rootView
        } else {
            panel.contentView = NSHostingView(rootView: rootView)
        }
    }

    private func positionPanel(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let frame = targetScreen?.visibleFrame else {
            panel.center()
            return
        }

        let panelSize = panel.frame.size
        let x = frame.midX - panelSize.width / 2
        let y = frame.minY + (frame.height - panelSize.height) * 0.65
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    private func handleSelection(_ item: ClipboardItem) {
        let settings = settingsStore.load()
        let targetApp = previousApp

        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.pasteService.restoreAndPaste(
                item,
                autoPaste: settings.autoPasteEnabled,
                onChangeCount: { [weak self] newCount in
                    self?.monitor.acknowledgeChangeCount(newCount)
                },
                beforeSendPaste: { [weak self] in
                    self?.removeKeyMonitor()
                    self?.panel?.orderOut(nil)
                    NSApp.deactivate()
                    targetApp?.activate()
                    for _ in 0..<15 {
                        if targetApp?.isActive == true { break }
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            )

            switch outcome {
            case .pasted:
                self.viewModel?.reload()
            case .copiedOnly:
                self.removeKeyMonitor()
                self.panel?.orderOut(nil)
                NSApp.deactivate()
                targetApp?.activate()
                self.viewModel?.reload()
            case .failed(let error):
                switch error {
                case .missingFiles:
                    self.viewModel?.statusMessage = "Copied file(s) no longer exist on disk."
                case .missingBlob:
                    self.viewModel?.statusMessage = "Image data is missing from storage."
                case .emptyContent, .writeFailed:
                    self.viewModel?.statusMessage = "Could not restore item to clipboard."
                }
            }
        }
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isVisible == true else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            switch Int(event.keyCode) {
            case kVK_DownArrow:
                self.viewModel?.moveSelection(delta: 1)
                return nil
            case kVK_UpArrow:
                self.viewModel?.moveSelection(delta: -1)
                return nil
            case kVK_Return, kVK_ANSI_KeypadEnter:
                self.viewModel?.activateSelected()
                return nil
            case kVK_Escape:
                self.dismiss(restorePreviousApp: true)
                return nil
            case kVK_Delete where flags.contains(.command):
                self.viewModel?.deleteSelected()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}
