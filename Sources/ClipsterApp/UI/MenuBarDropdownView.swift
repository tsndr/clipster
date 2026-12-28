import AppKit
import ClipsterCore
import Observation
import SwiftUI

@MainActor
@Observable
final class MenuBarDropdownViewModel {
    private let settingsStore: SettingsStore
    private let pasteService: PasteService
    private var isSyncing = false

    var maxHistoryItems: Int {
        didSet {
            guard !isSyncing, oldValue != maxHistoryItems else { return }
            saveSettings()
        }
    }
    var hotKey: HotKey {
        didSet {
            guard !isSyncing, oldValue != hotKey else { return }
            saveSettings()
        }
    }
    var autoPasteEnabled: Bool {
        didSet {
            guard !isSyncing, oldValue != autoPasteEnabled else { return }
            saveSettings()
        }
    }
    var hideMenuBarIcon: Bool {
        didSet {
            guard !isSyncing, oldValue != hideMenuBarIcon else { return }
            saveSettings()
        }
    }
    var isAccessibilityTrusted: Bool
    var confirmingClearHistory = false

    init(settingsStore: SettingsStore, pasteService: PasteService) {
        self.settingsStore = settingsStore
        self.pasteService = pasteService

        let current = settingsStore.load()
        self.maxHistoryItems = current.maxHistoryItems
        self.hotKey = current.hotKey
        self.autoPasteEnabled = current.autoPasteEnabled
        self.hideMenuBarIcon = current.hideMenuBarIcon
        self.isAccessibilityTrusted = pasteService.isAccessibilityTrusted()
    }

    func refresh() {
        let current = settingsStore.load()
        isSyncing = true
        maxHistoryItems = current.maxHistoryItems
        hotKey = current.hotKey
        autoPasteEnabled = current.autoPasteEnabled
        hideMenuBarIcon = current.hideMenuBarIcon
        isSyncing = false

        isAccessibilityTrusted = pasteService.isAccessibilityTrusted()
        confirmingClearHistory = false
    }

    func refreshAccessibility() {
        isAccessibilityTrusted = pasteService.isAccessibilityTrusted()
    }

    func openAccessibilitySettings() {
        isAccessibilityTrusted = pasteService.requestAccessibilityPermission()
        if !isAccessibilityTrusted,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func saveSettings() {
        guard !isSyncing else { return }
        let clamped = AppSettings.clampHistoryLimit(maxHistoryItems)
        if clamped != maxHistoryItems {
            isSyncing = true
            maxHistoryItems = clamped
            isSyncing = false
        }
        settingsStore.save(
            AppSettings(
                maxHistoryItems: clamped,
                hotKey: hotKey,
                autoPasteEnabled: autoPasteEnabled,
                hideMenuBarIcon: hideMenuBarIcon
            )
        )
    }
}

struct MenuBarDropdownView: View {
    @Bindable var viewModel: MenuBarDropdownViewModel
    var updateManager: UpdateManager
    let onShowHistory: () -> Void
    let onClearHistory: () -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DropdownActionRow(
                title: "Show History",
                systemImage: "doc.on.clipboard",
                trailingText: viewModel.hotKey.displayString,
                action: onShowHistory
            )
            .padding(6)

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                historySection
                Divider()
                shortcutSection
                Divider()
                pastingSection
                Divider()
                menuBarSection
                UpdateBannerView(updateManager: updateManager)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            VStack(spacing: 2) {
                clearHistoryRow
                DropdownActionRow(
                    title: "Quit Clipster",
                    systemImage: "power",
                    trailingText: "⌘Q",
                    action: onQuit
                )
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(6)
        }
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("History")
            HStack(spacing: 8) {
                Text("Maximum items")
                    .font(.callout)
                Spacer()
                TextField(
                    "",
                    value: $viewModel.maxHistoryItems,
                    format: .number.grouping(.never)
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .frame(width: 66)
                .multilineTextAlignment(.trailing)
                .onSubmit {
                    viewModel.saveSettings()
                }

                Stepper(
                    "",
                    value: $viewModel.maxHistoryItems,
                    in: AppSettings.minHistoryItems...AppSettings.maxHistoryItemsLimit,
                    step: 10
                )
                .labelsHidden()
                .controlSize(.small)
            }
        }
    }

    private var shortcutSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Shortcut")
            HStack(spacing: 8) {
                Text("Show popup")
                    .font(.callout)
                Spacer()
                ShortcutRecorderView(hotKey: $viewModel.hotKey)
            }
        }
    }

    private var pastingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Pasting")

            HStack {
                Text("Auto-paste into active app")
                    .font(.callout)
                Spacer()
                Toggle("", isOn: $viewModel.autoPasteEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Auto-paste into active app")
            }

            HStack(spacing: 6) {
                Label(
                    viewModel.isAccessibilityTrusted ? "Accessibility granted" : "Accessibility not granted",
                    systemImage: viewModel.isAccessibilityTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(viewModel.isAccessibilityTrusted ? .green : .orange)
                .font(.caption)

                Spacer()

                Button {
                    viewModel.refreshAccessibility()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Refresh Accessibility status")

                if !viewModel.isAccessibilityTrusted {
                    Button("Open Settings") {
                        viewModel.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                }
            }

            if !viewModel.isAccessibilityTrusted {
                Text("Without Accessibility permission, selecting an item copies it so you can paste with ⌘V.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var menuBarSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader("Menu Bar")

            HStack {
                Text("Hide from menu bar")
                    .font(.callout)
                Spacer()
                Toggle("", isOn: $viewModel.hideMenuBarIcon)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Hide from menu bar")
            }

            Text("Launch Clipster again to show the menu bar icon.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var clearHistoryRow: some View {
        if viewModel.confirmingClearHistory {
            HStack(spacing: 8) {
                Text("Clear all history?")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {
                    viewModel.confirmingClearHistory = false
                }
                .controlSize(.small)
                Button("Clear", role: .destructive) {
                    viewModel.confirmingClearHistory = false
                    onClearHistory()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        } else {
            DropdownActionRow(
                title: "Clear History...",
                systemImage: "trash",
                isDestructive: true
            ) {
                viewModel.confirmingClearHistory = true
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

private struct DropdownActionRow: View {
    let title: String
    let systemImage: String
    var trailingText: String? = nil
    var isDestructive: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12))
                    .frame(width: 16)
                    .foregroundStyle(isDestructive ? .red : .secondary)

                Text(title)
                    .font(.callout)
                    .foregroundStyle(isDestructive ? .red : .primary)

                Spacer()

                if let trailingText {
                    Text(trailingText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
