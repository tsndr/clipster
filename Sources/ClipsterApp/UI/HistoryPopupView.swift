import AppKit
import ClipsterCore
import SwiftUI

struct HistoryPopupView: View {
    @Bindable var viewModel: HistoryViewModel
    let usesSystemGlass: Bool
    @State private var hoveredID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            Divider()
                .opacity(0.25)
            contentList
            Divider()
                .opacity(0.25)
            footerBar
        }
        .frame(
            width: HistoryPanelLayout.contentWidth,
            height: HistoryPanelLayout.contentHeight
        )
        .modifier(
            FallbackSurfaceModifier(
                enabled: !usesSystemGlass,
                cornerRadius: HistoryPanelLayout.cornerRadius
            )
        )
    }

    private var searchHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24)

            HistorySearchField(
                text: $viewModel.searchQuery,
                focusGeneration: viewModel.focusTrigger,
                onSubmit: {
                    viewModel.activateSelected()
                }
            )

            if !viewModel.searchQuery.isEmpty {
                Button {
                    viewModel.searchQuery = ""
                    viewModel.requestSearchFocus()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }

            Text("\(viewModel.items.count)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.primary.opacity(0.08), in: Capsule())
        }
        .padding(.horizontal, 18)
        .frame(height: 60)
    }

    @ViewBuilder
    private var contentList: some View {
        if viewModel.items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: viewModel.searchQuery.isEmpty ? "clipboard" : "magnifyingglass")
                    .font(.system(size: 26))
                    .foregroundStyle(.tertiary)
                Text(viewModel.searchQuery.isEmpty ? "No clipboard history yet" : "No matching items")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                if viewModel.searchQuery.isEmpty {
                    Text("Copy text, images, or files to start capturing.")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(viewModel.items) { item in
                            HistoryItemRow(
                                item: item,
                                thumbnail: viewModel.cachedThumbnail(for: item),
                                filePreview: viewModel.cachedFilePreview(for: item),
                                isSelected: viewModel.selectedItemID == item.id,
                                isHovered: hoveredID == item.id,
                                onSelect: { viewModel.activate(item) },
                                onDelete: { viewModel.delete(item) }
                            )
                            .id(item.id)
                            .task(id: RowMediaTaskID(itemID: item.id, reloadToken: viewModel.mediaReloadToken)) {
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
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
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
        HStack(spacing: 16) {
            if let statusMessage = viewModel.statusMessage {
                Text(statusMessage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else {
                hintLabel("↑↓", "Move")
                hintLabel("↩", "Paste")
                hintLabel("⌘⌫", "Delete")
            }
            Spacer()
            hintLabel("⎋", "Close")
        }
        .padding(.horizontal, 18)
        .frame(height: 30)
        .foregroundStyle(.secondary)
    }

    private func hintLabel(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
                .font(.system(size: 11))
        }
    }
}

private struct FallbackSurfaceModifier: ViewModifier {
    let enabled: Bool
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if enabled {
            content
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                )
        } else {
            content
        }
    }
}

private struct RowMediaTaskID: Hashable {
    let itemID: UUID
    let reloadToken: Int
}

private struct HistoryItemRow: View {
    let item: ClipboardItem
    let thumbnail: NSImage?
    let filePreview: FilePreview?
    let isSelected: Bool
    let isHovered: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            leadingPreview
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayTitle)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(item.kind == .text ? 2 : 1)
                    .truncationMode(.tail)

                Text(item.displaySubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if isHovered || isSelected {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Delete item (⌘⌫)")
            }
            Text(relativeTime(from: item.createdAt))
                .font(.system(size: 11, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
                thumbnailPreview(thumbnail)
            } else {
                iconBadge(systemName: "photo")
            }
        case .files:
            switch filePreview {
            case .thumbnail(let image):
                thumbnailPreview(image)
            case .icon(let icon):
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 34, height: 34)
            case nil:
                iconBadge(systemName: "doc.on.doc")
            }
        }
    }

    private func thumbnailPreview(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
            )
    }

    private func iconBadge(systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 36, height: 36)
            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.accentColor.opacity(0.22))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                )
        } else if isHovered {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.primary.opacity(0.06))
        }
    }

    private func relativeTime(from date: Date) -> String {
        let elapsed = max(0, Date().timeIntervalSince(date))
        if elapsed < 60 { return "now" }
        if elapsed < 3600 { return "\(Int(elapsed / 60))m" }
        if elapsed < 86_400 { return "\(Int(elapsed / 3600))h" }
        return "\(Int(elapsed / 86_400))d"
    }
}
