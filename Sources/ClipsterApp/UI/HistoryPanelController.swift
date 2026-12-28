import AppKit
import Carbon
import ClipsterCore
import SwiftUI

enum HistoryPanelLayout {
    static let contentWidth: CGFloat = 640
    static let contentHeight: CGFloat = 460
    static let cornerRadius: CGFloat = 24
    static let glassHorizontalPadding: CGFloat = 32
    static let glassTopPadding: CGFloat = 24
    static let glassBottomPadding: CGFloat = 44

    static var usesLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    static var horizontalChromePadding: CGFloat {
        usesLiquidGlass ? glassHorizontalPadding : 0
    }

    static var topChromePadding: CGFloat {
        usesLiquidGlass ? glassTopPadding : 0
    }

    static var bottomChromePadding: CGFloat {
        usesLiquidGlass ? glassBottomPadding : 0
    }

    static var panelSize: NSSize {
        NSSize(
            width: contentWidth + horizontalChromePadding * 2,
            height: contentHeight + topChromePadding + bottomChromePadding
        )
    }
}

private final class FloatingHistoryPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad])

        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "v":
                return sendEditAction(#selector(NSText.paste(_:)))
            case "c":
                return sendEditAction(#selector(NSText.copy(_:)))
            case "x":
                return sendEditAction(#selector(NSText.cut(_:)))
            case "a":
                return sendEditAction(#selector(NSText.selectAll(_:)))
            case "z":
                return sendEditAction(Selector(("undo:")))
            default:
                break
            }
        } else if flags == [.command, .shift] {
            if event.charactersIgnoringModifiers?.lowercased() == "z" {
                return sendEditAction(Selector(("redo:")))
            }
        }

        return super.performKeyEquivalent(with: event)
    }

    private func sendEditAction(_ action: Selector) -> Bool {
        if let responder = firstResponder, responder.tryToPerform(action, with: self) {
            return true
        }
        if action == Selector(("undo:")), let undoManager = firstResponder?.undoManager, undoManager.canUndo {
            undoManager.undo()
            return true
        }
        if action == Selector(("redo:")), let undoManager = firstResponder?.undoManager, undoManager.canRedo {
            undoManager.redo()
            return true
        }
        return NSApp.sendAction(action, to: nil, from: self)
    }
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
    private var isHandlingSelection = false
    private var hasPromptedForAccessibility = false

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

    func capturePreviousAppIfNeeded() {
        let frontmost = NSWorkspace.shared.frontmostApplication
        if frontmost?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = frontmost
        }
    }

    func show() {
        capturePreviousAppIfNeeded()

        let panel = ensurePanel()
        viewModel?.prepareForDisplay()
        positionPanel(panel)

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    func dismiss(restorePreviousApp: Bool) {
        removeKeyMonitor()
        panel?.orderOut(nil)
        if restorePreviousApp {
            restoreFocus(to: previousApp)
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

        let usesLiquidGlass = HistoryPanelLayout.usesLiquidGlass
        let newPanel = FloatingHistoryPanel(
            contentRect: NSRect(origin: .zero, size: HistoryPanelLayout.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .statusBar
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        // Disable WindowServer's rectangular shadow/rim on macOS 26+; NSGlassEffectView renders its own rounded Liquid Glass shadow.
        newPanel.hasShadow = !usesLiquidGlass
        newPanel.isMovableByWindowBackground = false
        newPanel.hidesOnDeactivate = false
        newPanel.isReleasedWhenClosed = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        newPanel.delegate = self
        newPanel.onCancel = { [weak self] in
            self?.dismiss(restorePreviousApp: true)
        }

        let hostingView = NSHostingView(
            rootView: HistoryPopupView(viewModel: vm, usesSystemGlass: usesLiquidGlass)
        )
        hostingView.sizingOptions = []

        if #available(macOS 26.0, *) {
            let containerView = NSView()
            containerView.wantsLayer = true
            containerView.layer?.backgroundColor = NSColor.clear.cgColor

            let glassView = NSGlassEffectView()
            glassView.style = .regular
            glassView.cornerRadius = HistoryPanelLayout.cornerRadius
            glassView.translatesAutoresizingMaskIntoConstraints = false

            hostingView.wantsLayer = true
            hostingView.layer?.backgroundColor = NSColor.clear.cgColor
            hostingView.layer?.cornerRadius = HistoryPanelLayout.cornerRadius
            hostingView.layer?.masksToBounds = true
            hostingView.autoresizingMask = [.width, .height]
            glassView.contentView = hostingView

            containerView.addSubview(glassView)
            NSLayoutConstraint.activate([
                glassView.leadingAnchor.constraint(
                    equalTo: containerView.leadingAnchor,
                    constant: HistoryPanelLayout.glassHorizontalPadding
                ),
                glassView.trailingAnchor.constraint(
                    equalTo: containerView.trailingAnchor,
                    constant: -HistoryPanelLayout.glassHorizontalPadding
                ),
                glassView.topAnchor.constraint(
                    equalTo: containerView.topAnchor,
                    constant: HistoryPanelLayout.glassTopPadding
                ),
                glassView.bottomAnchor.constraint(
                    equalTo: containerView.bottomAnchor,
                    constant: -HistoryPanelLayout.glassBottomPadding
                )
            ])

            newPanel.contentView = containerView
        } else {
            newPanel.contentView = hostingView
        }

        self.panel = newPanel
        return newPanel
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

        let visibleX = round(frame.midX - HistoryPanelLayout.contentWidth / 2)
        let visibleY = round(frame.minY + (frame.height - HistoryPanelLayout.contentHeight) * 0.65)
        let originX = visibleX - HistoryPanelLayout.horizontalChromePadding
        let originY = visibleY - HistoryPanelLayout.bottomChromePadding
        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func restoreFocus(to targetApp: NSRunningApplication?) {
        if let targetApp, !targetApp.isTerminated {
            NSApp.yieldActivation(to: targetApp)
            if !targetApp.activate() {
                NSApp.deactivate()
            }
        } else {
            NSApp.deactivate()
        }
    }

    private func handleSelection(_ item: ClipboardItem) {
        guard !isHandlingSelection else { return }
        isHandlingSelection = true

        let settings = settingsStore.load()
        let targetApp = previousApp

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isHandlingSelection = false }

            let outcome = await self.pasteService.restoreAndPaste(
                item,
                autoPaste: settings.autoPasteEnabled,
                onChangeCount: { [weak self] newCount in
                    self?.monitor.acknowledgeChangeCount(newCount)
                },
                beforeSendPaste: { [weak self] in
                    self?.removeKeyMonitor()
                    self?.panel?.orderOut(nil)
                    self?.restoreFocus(to: targetApp)
                    for _ in 0..<30 {
                        if let targetApp, !targetApp.isTerminated {
                            if targetApp.isActive && !NSApp.isActive { break }
                        } else if !NSApp.isActive {
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            )

            switch outcome {
            case .pasted:
                self.hasPromptedForAccessibility = false
            case .copiedOnly(let reason):
                self.removeKeyMonitor()
                self.panel?.orderOut(nil)
                self.restoreFocus(to: targetApp)
                if reason == .accessibilityNotGranted, !self.hasPromptedForAccessibility {
                    self.hasPromptedForAccessibility = true
                    self.pasteService.requestAccessibilityPermission()
                }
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
            if let textInput = self.panel?.firstResponder as? NSTextInputClient,
               textInput.hasMarkedText() {
                return event
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            switch Int(event.keyCode) {
            case kVK_DownArrow:
                self.viewModel?.moveSelection(delta: 1)
                return nil
            case kVK_UpArrow:
                self.viewModel?.moveSelection(delta: -1)
                return nil
            case kVK_Return, kVK_ANSI_KeypadEnter:
                guard !event.isARepeat else { return nil }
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
