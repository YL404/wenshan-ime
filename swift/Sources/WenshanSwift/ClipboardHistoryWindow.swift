import AppKit
import SwiftUI
import WenshanClipboard

/// 通过菜单栏打开的轻量跨端剪贴板历史窗口。
@MainActor
final class ClipboardHistoryWindowController {
    static let shared = ClipboardHistoryWindowController()

    private var panel: NSPanel?
    private var windowObservers: [NSObjectProtocol] = []

    private init() {}

    func show() {
        let panel = ensurePanel()
        MacClipboardService.shared.setHistoryWindowVisible(true)
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        MacClipboardService.shared.setHistoryWindowVisible(false)
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .utilityWindow]
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 520),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        created.title = "文山 · 剪贴板历史"
        created.isFloatingPanel = true
        created.level = .floating
        created.hidesOnDeactivate = false
        created.minSize = NSSize(width: 340, height: 380)
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.isReleasedWhenClosed = false
        created.contentViewController = NSHostingController(
            rootView: ClipboardHistoryView(service: MacClipboardService.shared) { [weak created] in
                MacClipboardService.shared.setHistoryWindowVisible(false)
                created?.orderOut(nil)
            }
        )
        let center = NotificationCenter.default
        windowObservers.append(center.addObserver(
            forName: NSWindow.willCloseNotification,
            object: created,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                MacClipboardService.shared.setHistoryWindowVisible(false)
            }
        })
        windowObservers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: created,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                MacClipboardService.shared.setHistoryWindowVisible(true)
            }
        })
        self.panel = created
        return created
    }
}

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case pinned = "置顶"
    case images = "图片"

    var id: String { rawValue }
}

private struct ClipboardHistoryView: View {
    let service: MacClipboardService
    let onClose: () -> Void

    @State private var searchText = ""
    @State private var filter: HistoryFilter = .all

    private var filteredItems: [ClipboardItem] {
        service.items.filter { item in
            switch filter {
            case .all: break
            case .pinned: if !item.isPinned { return false }
            case .images: if item.kind != .image { return false }
            }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if query.isEmpty { return true }
            if let text = item.text, text.localizedStandardContains(query) { return true }
            if item.sourceDevice.localizedStandardContains(query) { return true }
            if let app = item.sourceApp, app.localizedStandardContains(query) { return true }
            return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentList
            Divider()
            footerBar
        }
        .frame(minWidth: 340, minHeight: 380)
    }

    private var headerBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索剪贴板历史", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))

            HStack {
                Picker("筛选", selection: $filter) {
                    ForEach(HistoryFilter.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Spacer()

                Button {
                    service.syncNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("立即同步 iCloud 剪贴板")
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var contentList: some View {
        if filteredItems.isEmpty {
            ContentUnavailableView(
                searchText.isEmpty ? "暂无剪贴板记录" : "无匹配记录",
                systemImage: "doc.on.clipboard",
                description: Text(searchText.isEmpty ? "在 Mac 或 iOS 上复制的文字和图片会自动出现在这里。" : "换个关键词试试。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(filteredItems) { item in
                        ClipboardHistoryRow(
                            item: item,
                            service: service,
                            onCopy: {
                                Task {
                                    _ = await service.copyToPasteboard(item)
                                }
                            },
                            onTogglePin: { service.togglePin(item) },
                            onDelete: { service.delete(item) }
                        )
                    }
                }
                .padding(12)
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let banner = service.bannerMessage {
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
            } else {
                Text(service.syncStatus.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text("\(service.items.count) 条")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !service.items.isEmpty {
                Button("清空未置顶") {
                    service.clearAll(keepPinned: true)
                }
                .font(.caption)
                .buttonStyle(.link)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct ClipboardHistoryRow: View {
    let item: ClipboardItem
    let service: MacClipboardService
    let onCopy: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                if item.kind == .image {
                    imageThumbnailView
                }

                VStack(alignment: .leading, spacing: 4) {
                    if item.kind == .text {
                        Text(item.previewText)
                            .font(.body)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(item.previewText)
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: 6) {
                        if item.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.accentColor)
                        }
                        if !item.metadataSummary.isEmpty {
                            Text(item.metadataSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(item.createdAt, style: .relative)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture(perform: onCopy)
        .contextMenu {
            Button("复制") { onCopy() }
            Button(item.isPinned ? "取消置顶" : "置顶") { onTogglePin() }
            Divider()
            Button("删除", role: .destructive) { onDelete() }
        }
        .task(id: item.id) {
            if item.kind == .image {
                thumbnail = await service.thumbnailImage(for: item)
            }
        }
    }

    @ViewBuilder
    private var imageThumbnailView: some View {
        if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(.quaternary)
                .frame(width: 56, height: 56)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
        }
    }
}
