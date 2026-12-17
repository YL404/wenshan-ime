import AppKit
import Observation
import SwiftUI
import WenshanClipboard

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case pinned = "置顶"
    case images = "图片"

    var id: String { rawValue }
}

private struct MacImagePreviewPayload: Identifiable {
    let id: UUID
    let item: ClipboardItem
    let image: NSImage
}

/// 窗口控制器与 SwiftUI 内容之间的键盘指令桥，避免 AppKit 面板拦截按键或丢失焦点。
@MainActor
@Observable
private final class ClipboardWindowBridge {
    var focusRequestToken = 0
    var selectedID: UUID?
    var previewPayload: MacImagePreviewPayload?
    var isShowingClearConfirm = false

    var onMoveSelection: ((Int) -> Void)?
    var onConfirmSelection: (() -> Void)?
    var onQuickCopyIndex: ((Int) -> Void)?
    var onPreviewSelection: (() -> Void)?
    var onClosePanel: (() -> Void)?

    func handleKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) -> Bool {
        if isShowingClearConfirm {
            return false
        }
        let mods = modifiers.intersection(.deviceIndependentFlagsMask)

        if previewPayload != nil {
            if keyCode == 53 || (mods == .command && characters?.lowercased() == "y") {
                previewPayload = nil
                return true
            }
            return false
        }

        if mods.isEmpty {
            switch keyCode {
            case 53:  // Esc
                onClosePanel?()
                return true
            case 126:  // Up
                onMoveSelection?(-1)
                return true
            case 125:  // Down
                onMoveSelection?(1)
                return true
            case 36, 76:  // Return / Keypad Enter
                onConfirmSelection?()
                return true
            default:
                break
            }
        }

        if mods == .command, let ch = characters?.lowercased() {
            if ch == "y" {
                onPreviewSelection?()
                return true
            }
            if let digit = Int(ch), (1...9).contains(digit) {
                onQuickCopyIndex?(digit - 1)
                return true
            }
        }
        return false
    }
}

/// 通过菜单栏打开的轻量跨端剪贴板历史窗口。
@MainActor
final class ClipboardHistoryWindowController {
    static let shared = ClipboardHistoryWindowController()

    private var panel: NSPanel?
    private var windowObservers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    private let bridge = ClipboardWindowBridge()

    private init() {}

    func show() {
        let panel = ensurePanel()
        MacClipboardService.shared.setHistoryWindowVisible(true)
        bridge.focusRequestToken &+= 1
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        MacClipboardService.shared.setHistoryWindowVisible(false)
        bridge.previewPayload = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .utilityWindow]
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 540),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        created.title = "剪贴板历史"
        created.titlebarAppearsTransparent = true
        created.isOpaque = false
        created.backgroundColor = .clear
        created.isFloatingPanel = true
        created.level = .floating
        created.hidesOnDeactivate = false
        created.minSize = NSSize(width: 360, height: 400)
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.isReleasedWhenClosed = false

        bridge.onClosePanel = { [weak self] in
            self?.close()
        }

        created.contentViewController = NSHostingController(
            rootView: ClipboardHistoryView(
                service: MacClipboardService.shared,
                bridge: bridge,
                onClose: { [weak self] in
                    self?.close()
                }
            )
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

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak created] event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags
            let characters = event.charactersIgnoringModifiers
            let consumed = MainActor.assumeIsolated {
                guard let self, let created, created.isKeyWindow else { return false }
                return self.bridge.handleKey(keyCode: keyCode, modifiers: modifiers, characters: characters)
            }
            return consumed ? nil : event
        }

        self.panel = created
        return created
    }
}

private struct ClipboardHistoryView: View {
    let service: MacClipboardService
    @Bindable var bridge: ClipboardWindowBridge
    let onClose: () -> Void

    @State private var searchText = ""
    @State private var filter: HistoryFilter = .all
    @FocusState private var searchFocused: Bool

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

    private var isFiltered: Bool {
        filter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var unpinnedCount: Int {
        service.items.filter { !$0.isPinned }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentList
            Divider()
            footerBar
        }
        .frame(minWidth: 360, minHeight: 400)
        .background(.regularMaterial)
        .onAppear {
            bindKeyboardActions()
            ensureValidSelection()
            searchFocused = true
        }
        .onChange(of: bridge.focusRequestToken) { _, _ in
            ensureValidSelection()
            searchFocused = true
        }
        .onChange(of: filteredItems.map(\.id)) { _, _ in
            ensureValidSelection()
        }
        .confirmationDialog(
            "清空未置顶记录？",
            isPresented: $bridge.isShowingClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空 \(unpinnedCount) 条未置顶记录", role: .destructive) {
                service.clearAll(keepPinned: true)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("置顶的记录会保留，未置顶的文字与图片将从本机和 iCloud 中移除。")
        }
        .sheet(item: $bridge.previewPayload) { payload in
            MacImagePreviewSheet(
                payload: payload,
                onCopy: {
                    Task {
                        let ok = await service.copyToPasteboard(payload.item)
                        if ok {
                            bridge.previewPayload = nil
                            onClose()
                        }
                    }
                },
                onDismiss: {
                    bridge.previewPayload = nil
                }
            )
        }
    }

    private var headerBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("搜索内容、应用或设备", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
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
            .padding(.vertical, 7)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 8) {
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
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .help("立即同步 iCloud 剪贴板")
                .accessibilityLabel("立即同步 iCloud 剪贴板")
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var contentList: some View {
        if filteredItems.isEmpty {
            emptyStateView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                            ClipboardHistoryRow(
                                item: item,
                                shortcutNumber: index < 9 ? index + 1 : nil,
                                isSelected: bridge.selectedID == item.id,
                                service: service,
                                onSelect: {
                                    bridge.selectedID = item.id
                                    copyAndClose(item)
                                },
                                onPreviewImage: {
                                    openImagePreview(item)
                                },
                                onTogglePin: { service.togglePin(item) },
                                onDelete: { service.delete(item) }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: bridge.selectedID) { _, newID in
                    guard let newID else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            ContentUnavailableView {
                Label("无匹配记录", systemImage: "magnifyingglass")
            } description: {
                Text("没有找到包含“\(trimmedQuery)”的剪贴板记录。")
            } actions: {
                Button("清空搜索") {
                    searchText = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if filter == .pinned {
            ContentUnavailableView {
                Label("暂无置顶记录", systemImage: "pin")
            } description: {
                Text("将鼠标移到记录上点击图钉，或右键选择置顶。")
            } actions: {
                Button("查看全部") {
                    filter = .all
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if filter == .images {
            ContentUnavailableView {
                Label("暂无图片记录", systemImage: "photo.on.rectangle")
            } description: {
                Text("在 Mac 或 iOS 上复制的截图与图片会自动出现在这里。")
            } actions: {
                Button("查看全部") {
                    filter = .all
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else {
            ContentUnavailableView(
                "暂无剪贴板记录",
                systemImage: "doc.on.clipboard",
                description: Text("在 Mac 或 iOS 上复制的文字和图片会自动出现在这里。")
            )
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let banner = service.bannerMessage {
                Label(banner, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            } else {
                HStack(spacing: 5) {
                    Image(systemName: syncIconName)
                        .font(.caption2)
                        .foregroundStyle(syncColor)
                    Text(service.syncStatus.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Text(countSummary)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            if unpinnedCount > 0 {
                Button("清空未置顶") {
                    bridge.isShowingClearConfirm = true
                }
                .font(.caption)
                .buttonStyle(.link)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var countSummary: String {
        if isFiltered {
            return "\(filteredItems.count) / \(service.items.count) 条"
        }
        return "\(service.items.count) 条"
    }

    private var syncIconName: String {
        switch service.syncStatus {
        case .synced: return "checkmark.icloud.fill"
        case .syncing: return "arrow.triangle.2.circlepath.icloud"
        case .idle: return "icloud"
        case .unavailable: return "icloud.slash"
        case .error: return "exclamationmark.icloud.fill"
        }
    }

    private var syncColor: Color {
        switch service.syncStatus {
        case .synced: return .green
        case .syncing: return .accentColor
        case .idle: return .secondary
        case .unavailable: return .orange
        case .error: return .red
        }
    }

    private func bindKeyboardActions() {
        bridge.onMoveSelection = { delta in
            moveSelection(by: delta)
        }
        bridge.onConfirmSelection = {
            guard let item = selectedItem else { return }
            copyAndClose(item)
        }
        bridge.onQuickCopyIndex = { index in
            guard filteredItems.indices.contains(index) else { return }
            let item = filteredItems[index]
            bridge.selectedID = item.id
            copyAndClose(item)
        }
        bridge.onPreviewSelection = {
            guard let item = selectedItem, item.kind == .image else { return }
            openImagePreview(item)
        }
    }

    private var selectedItem: ClipboardItem? {
        if let id = bridge.selectedID, let found = filteredItems.first(where: { $0.id == id }) {
            return found
        }
        return filteredItems.first
    }

    private func ensureValidSelection() {
        let items = filteredItems
        guard !items.isEmpty else {
            bridge.selectedID = nil
            return
        }
        if let id = bridge.selectedID, items.contains(where: { $0.id == id }) {
            return
        }
        bridge.selectedID = items.first?.id
    }

    private func moveSelection(by delta: Int) {
        let items = filteredItems
        guard !items.isEmpty else { return }
        guard let currentID = bridge.selectedID,
              let currentIndex = items.firstIndex(where: { $0.id == currentID })
        else {
            bridge.selectedID = items.first?.id
            return
        }
        let nextIndex = min(max(0, currentIndex + delta), items.count - 1)
        bridge.selectedID = items[nextIndex].id
    }

    private func copyAndClose(_ item: ClipboardItem) {
        Task {
            let ok = await service.copyToPasteboard(item)
            if ok {
                onClose()
            }
        }
    }

    private func openImagePreview(_ item: ClipboardItem) {
        guard item.kind == .image else { return }
        Task {
            if let image = await service.fullImage(for: item) {
                bridge.previewPayload = MacImagePreviewPayload(id: item.id, item: item, image: image)
            }
        }
    }
}

private struct ClipboardHistoryRow: View {
    let item: ClipboardItem
    let shortcutNumber: Int?
    let isSelected: Bool
    let service: MacClipboardService
    let onSelect: () -> Void
    let onPreviewImage: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if item.kind == .image {
                Button(action: onPreviewImage) {
                    imageThumbnailView
                }
                .buttonStyle(.plain)
                .help("查看原图（⌘Y）")
                .accessibilityLabel("查看原图")
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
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

                    if isHovered {
                        hoverActions
                    } else if let shortcutNumber {
                        Text("⌘\(shortcutNumber)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                    }
                }

                HStack(spacing: 6) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    Image(systemName: deviceSymbol)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if !item.metadataSummary.isEmpty {
                        Text(item.metadataSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(item.createdAt, style: .relative)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(10)
        .background(rowBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1.5)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button("复制") { onSelect() }
            if item.kind == .image {
                Button("查看原图") { onPreviewImage() }
            }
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

    private var rowBackground: AnyShapeStyle {
        if isSelected {
            return AnyShapeStyle(Color.accentColor.opacity(0.11))
        }
        if isHovered {
            return AnyShapeStyle(.quaternary.opacity(0.55))
        }
        return AnyShapeStyle(.background.secondary)
    }

    private var hoverActions: some View {
        HStack(spacing: 4) {
            Button(action: onTogglePin) {
                Image(systemName: item.isPinned ? "pin.slash" : "pin")
                    .font(.caption)
                    .foregroundStyle(item.isPinned ? .orange : .secondary)
                    .frame(width: 22, height: 22)
                    .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help(item.isPinned ? "取消置顶" : "置顶")
            .accessibilityLabel(item.isPinned ? "取消置顶" : "置顶")

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("删除")
            .accessibilityLabel("删除")
        }
    }

    private var deviceSymbol: String {
        let lower = item.sourceDevice.lowercased()
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("ipad") { return "ipad" }
        return "laptopcomputer"
    }

    @ViewBuilder
    private var imageThumbnailView: some View {
        if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                }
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

private struct MacImagePreviewSheet: View {
    let payload: MacImagePreviewPayload
    let onCopy: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("图片预览")
                    .font(.headline)
                Spacer()
                if !payload.item.metadataSummary.isEmpty {
                    Text(payload.item.metadataSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Image(nsImage: payload.image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.primary.opacity(0.1), lineWidth: 0.5)
                }

            HStack {
                Button("关闭", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("复制图片", action: onCopy)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 380, idealWidth: 460, minHeight: 340, idealHeight: 420)
    }
}
