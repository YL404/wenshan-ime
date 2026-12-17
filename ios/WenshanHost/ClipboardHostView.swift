import SwiftUI
import UniformTypeIdentifiers
import WenshanClipboard

private enum HostClipboardFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case pinned = "置顶"
    case images = "图片"

    var id: String { rawValue }
}

private struct PreviewImagePayload: Identifiable {
    let id: UUID
    let image: UIImage
    let metadata: String
}

/// 宿主 App 内的跨端剪贴板历史管理页。
struct ClipboardHostView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let service: IOSClipboardService

    @State private var searchText = ""
    @State private var filter: HostClipboardFilter = .all
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var previewImage: PreviewImagePayload?
    @State private var showClearConfirm = false

    private var filteredItems: [ClipboardItem] {
        service.items.filter { item in
            switch filter {
            case .all: break
            case .pinned: if !item.isPinned { return false }
            case .images: if item.kind != .image { return false }
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return true }
            if let text = item.text, text.localizedStandardContains(q) { return true }
            if item.sourceDevice.localizedStandardContains(q) { return true }
            if let app = item.sourceApp, app.localizedStandardContains(q) { return true }
            return false
        }
    }

    private var syncPresentation: SyncStatusPresentation {
        SyncStatusPresentation(service.syncStatus)
    }

    private var isFiltered: Bool {
        filter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var countCaption: String {
        if isFiltered {
            return "显示 \(filteredItems.count) / 共 \(service.items.count) 条，轻点条目复制"
        }
        return "共 \(service.items.count) 条，轻点条目复制"
    }

    var body: some View {
        ZStack(alignment: .top) {
            List {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: syncPresentation.symbolName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(syncPresentation.color)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(service.syncStatus.label)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(countCaption)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        PasteButton(supportedContentTypes: [.image, .plainText, .utf8PlainText, .url]) { providers in
                            Task {
                                let ok = await service.importItemProviders(providers)
                                showToast(ok ? "已存入并同步到 iCloud" : "剪贴板无可导入内容")
                            }
                        }
                        .labelStyle(.titleAndIcon)
                        .buttonBorderShape(.capsule)
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    Picker("筛选", selection: $filter) {
                        ForEach(HostClipboardFilter.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                if filteredItems.isEmpty {
                    Section {
                        emptyStateView
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(filteredItems) { item in
                            ClipboardHostRow(
                                item: item,
                                service: service,
                                onTap: { handleTap(item) },
                                onPreviewImage: { handlePreview(item) },
                                onTogglePin: { service.togglePin(item) },
                                onDelete: {
                                    service.delete(item)
                                    showToast("已删除记录")
                                }
                            )
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)

            if let toastMessage {
                Label(toastMessage, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(.primary.opacity(0.10), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
                    .padding(.top, 8)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .top).combined(with: .opacity)
                    )
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22), value: toastMessage)
        .navigationTitle("剪贴板")
        .searchable(text: $searchText, prompt: "搜索内容、应用或来源设备")
        .refreshable {
            if KeyboardSettings.autoCaptureSystemPasteboard {
                _ = await service.captureSystemPasteboardIfChanged()
            }
            await service.syncNow()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("立即同步", systemImage: "arrow.clockwise") {
                    Task { await service.syncNow() }
                }

                if !service.items.isEmpty {
                    Button("清空记录", systemImage: "trash", role: .destructive) {
                        showClearConfirm = true
                    }
                }
            }
        }
        .confirmationDialog("清空剪贴板记录？", isPresented: $showClearConfirm) {
            Button("清空未置顶", role: .destructive) { service.clearAll(keepPinned: true) }
            Button("全部清空（含置顶）", role: .destructive) { service.clearAll(keepPinned: false) }
        }
        .sheet(item: $previewImage) { payload in
            NavigationStack {
                VStack(spacing: 12) {
                    Image(uiImage: payload.image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding()
                    if !payload.metadata.isEmpty {
                        Text(payload.metadata)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 12)
                    }
                }
                .navigationTitle("图片预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(
                            item: Image(uiImage: payload.image),
                            preview: SharePreview("剪贴板图片", image: Image(uiImage: payload.image))
                        )
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { previewImage = nil }
                    }
                }
            }
        }
        .onAppear {
            service.refreshOnAppear(syncRemote: true)
            if KeyboardSettings.autoCaptureSystemPasteboard {
                Task {
                    _ = await service.captureSystemPasteboardIfChanged()
                }
            }
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if !searchText.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else if filter == .pinned {
            ContentUnavailableView {
                Label("暂无置顶记录", systemImage: "pin")
            } description: {
                Text("向右轻扫或长按任意剪贴板记录即可置顶，置顶内容不会被自动清理。")
            } actions: {
                Button("查看全部") { filter = .all }
                    .buttonStyle(.bordered)
            }
        } else if filter == .images {
            ContentUnavailableView {
                Label("暂无图片记录", systemImage: "photo.on.rectangle")
            } description: {
                Text("在 Mac 或 iPhone 上复制图片，或点上方粘贴按钮存入即可跨端同步。")
            } actions: {
                Button("查看全部") { filter = .all }
                    .buttonStyle(.bordered)
            }
        } else {
            ContentUnavailableView(
                "暂无剪贴板记录",
                systemImage: "doc.on.clipboard",
                description: Text("在 Mac 上复制或点击上方粘贴按钮存入的内容会自动经 iCloud 双向同步。")
            )
        }
    }

    private func handleTap(_ item: ClipboardItem) {
        Task {
            let ok = await service.copyToSystemPasteboard(item)
            if ok {
                showToast(item.kind == .image ? "已复制图片" : "已复制文字")
            } else {
                showToast("复制失败，请稍后重试")
            }
        }
    }

    private func handlePreview(_ item: ClipboardItem) {
        guard item.kind == .image else { return }
        Task {
            showToast("正在加载原图…")
            if let image = await service.loadFullImage(for: item.id) {
                toastMessage = nil
                previewImage = PreviewImagePayload(id: item.id, image: image, metadata: item.metadataSummary)
            } else {
                showToast("原图加载失败")
            }
        }
    }

    private func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }
}

private struct ClipboardHostRow: View {
    let item: ClipboardItem
    let service: IOSClipboardService
    let onTap: () -> Void
    let onPreviewImage: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if item.kind == .image {
                Button(action: onPreviewImage) {
                    thumbnailBox
                }
                .buttonStyle(.plain)
                .accessibilityLabel("预览原图")
            }

            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.previewText)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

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
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button(item.isPinned ? "取消置顶" : "置顶", systemImage: item.isPinned ? "pin.slash" : "pin") {
                onTogglePin()
            }
            .tint(.orange)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("删除", systemImage: "trash", role: .destructive) {
                onDelete()
            }
        }
        .contextMenu {
            Button("复制", systemImage: "doc.on.doc") { onTap() }
            if item.kind == .image {
                Button("查看原图", systemImage: "eye") { onPreviewImage() }
            }
            Button(item.isPinned ? "取消置顶" : "置顶", systemImage: item.isPinned ? "pin.slash" : "pin") {
                onTogglePin()
            }
            Button("删除", systemImage: "trash", role: .destructive) { onDelete() }
        }
        .task(id: item.id) {
            if item.kind == .image {
                thumbnail = await service.loadThumbnail(for: item.id)
            }
        }
    }

    private var deviceSymbol: String {
        let lower = item.sourceDevice.lowercased()
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("ipad") { return "ipad" }
        return "laptopcomputer"
    }

    @ViewBuilder
    private var thumbnailBox: some View {
        if let thumbnail {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(.primary.opacity(0.10), lineWidth: 0.5)
                }
        } else {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.quaternary)
                .frame(width: 56, height: 56)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
        }
    }
}
