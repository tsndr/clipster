import AppKit
import ClipsterCore
import SwiftUI

struct HistoryPopupView: View {
    @Bindable var viewModel: HistoryViewModel
    @FocusState private var isSearchFocused: Bool
    @State private var hoveredID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            Divider()
            contentList
            Divider()
            footerBar
        }
        .frame(width: 560, height: 420)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear {
            isSearchFocused = true
        }
        .onChange(of: viewModel.focusTrigger) { _, _ in
            isSearchFocused = true
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("Search clipboard history...", text: $viewModel.searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .focused($isSearchFocused)

            if !viewModel.searchQuery.isEmpty {
                Button {
                    viewModel.searchQuery = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }

            Text("\(viewModel.items.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary.opacity(0.6), in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var contentList: some View {
        if viewModel.items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: viewModel.searchQuery.isEmpty ? "clipboard" : "magnifyingglass")
                    .font(.system(size: 28))
                    .foregroundStyle(.tertiary)
                Text(viewModel.searchQuery.isEmpty ? "No clipboard history yet" : "No matching items")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                if viewModel.searchQuery.isEmpty {
                    Text("Copy text, images, or files to start capturing.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(viewModel.items) { item in
                            HistoryItemRow(
                                item: item,
                                thumbnail: viewModel.cachedThumbnail(for: item),
                                fileIcon: viewModel.cachedFileIcon(for: item),
                                isSelected: viewModel.selectedItemID == item.id,
                                isHovered: hoveredID == item.id,
                                onSelect: { viewModel.activate(item) },
                                onDelete: { viewModel.delete(item) }
                            )
                            .id(item.id)
                            .task(id: item.id) {
                                await viewModel.loadMediaIfNeeded(for: item)
                            }
                            .onAppear {
                                viewModel.loadMoreIfNeeded(for: item)
                            }
                            .onHover { hovering in
                                hoveredID = hovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
                            }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: viewModel.selectedItemID) { _, newID in
                    if let newID {
                        withAnimation(.easeOut(duration: 0.1)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            if let statusMessage = viewModel.statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else {
                HStack(spacing: 12) {
                    hintLabel("↑↓", "Move")
                    hintLabel("↩", "Paste")
                    hintLabel("⌘⌫", "Delete")
                    hintLabel("Esc", "Close")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func hintLabel(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            Text(label)
        }
    }
}

private struct HistoryItemRow: View {
    let item: ClipboardItem
    let thumbnail: NSImage?
    let fileIcon: NSImage?
    let isSelected: Bool
    let isHovered: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            leadingPreview
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(item.kind == .text ? 2 : 1)
                    .truncationMode(.tail)

                Text(item.displaySubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if isHovered || isSelected {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Delete item (⌘⌫)")
            }
            Text(relativeTime(from: item.createdAt))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(rowBackground)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    @ViewBuilder
    private var leadingPreview: some View {
        switch item.kind {
        case .text:
            iconBadge(systemName: "doc.text")
        case .image:
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(.separator, lineWidth: 0.5)
                    )
            } else {
                iconBadge(systemName: "photo")
            }
        case .files:
            if let fileIcon {
                Image(nsImage: fileIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 32, height: 32)
            } else {
                iconBadge(systemName: "doc.on.doc")
            }
        }
    }

    private func iconBadge(systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .frame(width: 36, height: 36)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(
                isSelected
                    ? Color.accentColor.opacity(0.22)
                    : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
            )
    }

    private func relativeTime(from date: Date) -> String {
        let elapsed = max(0, Date().timeIntervalSince(date))
        if elapsed < 60 { return "now" }
        if elapsed < 3600 { return "\(Int(elapsed / 60))m" }
        if elapsed < 86_400 { return "\(Int(elapsed / 3600))h" }
        return "\(Int(elapsed / 86_400))d"
    }
}
