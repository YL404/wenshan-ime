import Foundation
import Observation
import UIKit
import UniformTypeIdentifiers
import WenshanClipboard

/// 跨进程（宿主 App ↔ 键盘扩展）剪贴板本地变更 Darwin 通知名（跟随 App Group 派生）。
private let clipboardDarwinNotificationName = "\(AppGroup.identifier).clipboard.changed"

private let clipboardDarwinCallback: CFNotificationCallback = { _, observer, _, _, _ in
    guard let observer else { return }
    let service = Unmanaged<IOSClipboardService>.fromOpaque(observer).takeUnretainedValue()
    Task { @MainActor in
        service.handleCrossProcessNotification()
    }
}

/// iOS 宿主 App 与键盘扩展共用的剪贴板状态与同步服务。
@MainActor
@Observable
final class IOSClipboardService {
    enum ImportResult {
        case imported
        case unchanged
        case empty
    }

    static let hostShared = IOSClipboardService(role: "ios-host")

    private(set) var items: [ClipboardItem] = []
    private(set) var syncStatus: ClipboardSyncStatus = .idle
    private(set) var lastSyncedAt: Date?
    private(set) var loadingImageID: UUID?

    var onSnapshotChanged: (() -> Void)?

    let manager: ClipboardManager
    private var observersStarted = false
    private var isCapturingPasteboard = false
    private var updatesTask: Task<Void, Never>?
    private var thumbnailCache: [UUID: UIImage] = [:]
    private let maxCachedThumbnails = 24

    init(role: String) {
        let deviceName = UIDevice.current.name
        // 键盘扩展无 APNs 推送权限，关闭自动数据库订阅，依赖打开/保活期主动拉取与宿主 Darwin 通知。
        let enablePushSubscription = role != "ios-keyboard"
        self.manager = ClipboardManager(
            directoryURL: AppGroup.clipboardDirectory(),
            role: role,
            deviceName: deviceName,
            enablePushSubscription: enablePushSubscription,
            onRemoteUpdate: {
                Self.postCrossProcessNotificationStatic()
            },
            onLog: { message in
                Task { @MainActor in
                    let diag = KeyboardDiagnostic()
                    diag.isEnabled = KeyboardSettings.diagnosticLog
                    diag.log("clipboard \(message)", memory: false)
                }
            }
        )
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(clipboardDarwinNotificationName as CFString),
            nil
        )
    }

    func start(allowed: Bool) {
        if !observersStarted {
            observersStarted = true
            registerDarwinObserver()

            updatesTask = Task { [weak self] in
                guard let self else { return }
                let stream = await self.manager.updates()
                for await snap in stream {
                    self.apply(snap)
                }
            }
        }

        Task { [manager] in
            await manager.startSync(allowed: allowed)
        }
    }

    /// 键盘出现、打开二级页或宿主回到前台时调用：先刷本地 App Group 变化，再异步强拉 ClipboardZone 增量。
    func refreshOnAppear(syncRemote: Bool = true) {
        Task { [manager] in
            _ = await manager.reloadFromDiskIfChanged()
            if syncRemote {
                await manager.syncNow(forceZoneFetch: true, allowed: true)
            }
        }
    }

    func syncNow(allowed: Bool? = nil) async {
        await manager.syncNow(forceZoneFetch: true, allowed: allowed)
    }

    func togglePin(_ item: ClipboardItem) {
        Task { [weak self, manager] in
            await manager.togglePin(id: item.id)
            self?.postCrossProcessNotification()
        }
    }

    func delete(_ item: ClipboardItem) {
        thumbnailCache.removeValue(forKey: item.id)
        Task { [weak self, manager] in
            await manager.delete(id: item.id)
            self?.postCrossProcessNotification()
        }
    }

    func clearAll(keepPinned: Bool = true) {
        thumbnailCache.removeAll()
        Task { [weak self, manager] in
            await manager.clearAll(keepPinned: keepPinned)
            self?.postCrossProcessNotification()
        }
    }

    func clearThumbnailCache() {
        thumbnailCache.removeAll()
    }

    func cachedThumbnail(for id: UUID) -> UIImage? {
        thumbnailCache[id]
    }

    func loadThumbnail(for id: UUID) async -> UIImage? {
        if let cached = thumbnailCache[id] {
            return cached
        }
        guard let data = await manager.thumbnailData(for: id),
              let image = UIImage(data: data)
        else { return nil }
        if thumbnailCache.count >= maxCachedThumbnails {
            thumbnailCache.removeAll()
        }
        thumbnailCache[id] = image
        return image
    }

    func loadFullImage(for id: UUID) async -> UIImage? {
        loadingImageID = id
        defer { if loadingImageID == id { loadingImageID = nil } }
        guard let data = await manager.loadFullImageData(for: id) else { return nil }
        return UIImage(data: data)
    }

    /// 把选中条目写入系统剪贴板（文字即时写；图片按需拉原图后写入 UIPasteboard.general）。
    func copyToSystemPasteboard(_ item: ClipboardItem) async -> Bool {
        await manager.markSelfWrite(for: item)
        switch item.kind {
        case .text:
            guard let text = item.text else { return false }
            UIPasteboard.general.string = text
            KeyboardSettings.lastCapturedPasteboardChangeCount = UIPasteboard.general.changeCount
            return true

        case .image:
            loadingImageID = item.id
            defer { if loadingImageID == item.id { loadingImageID = nil } }
            guard let data = await manager.loadFullImageData(for: item.id),
                  let image = UIImage(data: data)
            else { return false }
            UIPasteboard.general.image = image
            KeyboardSettings.lastCapturedPasteboardChangeCount = UIPasteboard.general.changeCount
            return true
        }
    }

    /// 通过宿主 App 的 PasteButton 回调导入（不弹 iOS 粘贴授权提示框）。
    func importItemProviders(_ providers: [NSItemProvider]) async -> Bool {
        for provider in providers {
            if let imageData = await Self.loadImageData(from: provider) {
                let saved = await manager.captureImageData(imageData)
                if saved != nil {
                    KeyboardSettings.lastCapturedPasteboardChangeCount = UIPasteboard.general.changeCount
                    postCrossProcessNotification()
                    return true
                }
                return false
            }
            if let text = await Self.loadText(from: provider) {
                let saved = await manager.captureText(text)
                if saved != nil {
                    KeyboardSettings.lastCapturedPasteboardChangeCount = UIPasteboard.general.changeCount
                    postCrossProcessNotification()
                    return true
                }
                return false
            }
        }
        return false
    }

    private enum PasteboardPayload: Sendable {
        case unchanged
        case empty(changeCount: Int)
        case image(data: Data, changeCount: Int)
        case text(String, changeCount: Int)
    }

    /// 检测并导入系统剪贴板内容：
    /// - 全程在后台线程读 UIPasteboard.general，避免 pasteboardd / 通用剪贴板跨设备传输阻塞主线程导致键盘唤起卡顿。
    /// - `force == false` 时先比对跨进程共享的 `changeCount`，未变化绝不读内容，不触发多余系统提示。
    @discardableResult
    func captureSystemPasteboardIfChanged(force: Bool = false) async -> ImportResult {
        guard !isCapturingPasteboard else { return .unchanged }
        isCapturingPasteboard = true
        defer { isCapturingPasteboard = false }

        let lastCount = KeyboardSettings.lastCapturedPasteboardChangeCount
        let payload = await Task.detached(priority: .utility) {
            Self.readSystemPasteboardSnapshot(lastChangeCount: lastCount, force: force)
        }.value

        switch payload {
        case .unchanged:
            return .unchanged
        case .empty(let changeCount):
            KeyboardSettings.lastCapturedPasteboardChangeCount = changeCount
            return .empty
        case .image(let data, let changeCount):
            KeyboardSettings.lastCapturedPasteboardChangeCount = changeCount
            let saved = await manager.captureImageData(data)
            if saved != nil {
                postCrossProcessNotification()
                return .imported
            }
            return .unchanged
        case .text(let text, let changeCount):
            KeyboardSettings.lastCapturedPasteboardChangeCount = changeCount
            let saved = await manager.captureText(text)
            if saved != nil {
                postCrossProcessNotification()
                return .imported
            }
            return .unchanged
        }
    }

    private nonisolated static func readSystemPasteboardSnapshot(
        lastChangeCount: Int,
        force: Bool
    ) -> PasteboardPayload {
        let pb = UIPasteboard.general
        let currentCount = pb.changeCount
        if !force && currentCount == lastChangeCount {
            return .unchanged
        }

        // 先用只读元数据属性判断有无可导入类型（不触发 iOS 粘贴弹窗）。
        guard pb.hasImages || pb.hasStrings || pb.hasURLs else {
            return .empty(changeCount: currentCount)
        }

        if pb.hasImages {
            let imageTypes = [
                UTType.heic.identifier,
                UTType.png.identifier,
                UTType.jpeg.identifier,
                UTType.tiff.identifier,
                UTType.image.identifier,
            ]
            for typeID in imageTypes {
                if let data = pb.data(forPasteboardType: typeID), !data.isEmpty {
                    return .image(data: data, changeCount: currentCount)
                }
            }
            if let image = pb.image,
               let data = image.pngData() ?? image.jpegData(compressionQuality: 0.9)
            {
                return .image(data: data, changeCount: currentCount)
            }
        }

        if pb.hasStrings, let text = pb.string,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return .text(text, changeCount: currentCount)
        }

        if pb.hasURLs, let url = pb.url {
            return .text(url.absoluteString, changeCount: currentCount)
        }

        return .empty(changeCount: currentCount)
    }

    // MARK: - 跨进程即时同步

    private func registerDarwinObserver() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            clipboardDarwinCallback,
            clipboardDarwinNotificationName as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func postCrossProcessNotification() {
        Self.postCrossProcessNotificationStatic()
    }

    private nonisolated static func postCrossProcessNotificationStatic() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(clipboardDarwinNotificationName as CFString),
            nil,
            nil,
            true
        )
    }

    fileprivate func handleCrossProcessNotification() {
        Task { [manager] in
            _ = await manager.reloadFromDiskIfChanged()
        }
    }

    private func apply(_ snapshot: ClipboardSnapshot) {
        items = snapshot.items
        syncStatus = snapshot.status
        lastSyncedAt = snapshot.lastSyncedAt
        let validIDs = Set(snapshot.items.map(\.id))
        thumbnailCache = thumbnailCache.filter { validIDs.contains($0.key) }
        onSnapshotChanged?()
    }

    // MARK: - NSItemProvider 解析

    private static func loadImageData(from provider: NSItemProvider) async -> Data? {
        for utType in [UTType.heic, UTType.png, UTType.jpeg, UTType.tiff, UTType.image] {
            if provider.hasItemConformingToTypeIdentifier(utType.identifier) {
                let data: Data? = await withCheckedContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: utType.identifier) { data, _ in
                        continuation.resume(returning: data)
                    }
                }
                if let data, !data.isEmpty { return data }
            }
        }
        return nil
    }

    private static func loadText(from provider: NSItemProvider) async -> String? {
        for utType in [UTType.utf8PlainText, UTType.plainText] {
            if provider.hasItemConformingToTypeIdentifier(utType.identifier) {
                let data: Data? = await withCheckedContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: utType.identifier) { data, _ in
                        continuation.resume(returning: data)
                    }
                }
                if let data {
                    if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                        return text
                    }
                    if let text = String(data: data, encoding: .utf16), !text.isEmpty {
                        return text
                    }
                }
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            let urlText: String? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.url.identifier) { data, _ in
                    if let data, let str = String(data: data, encoding: .utf8), !str.isEmpty {
                        continuation.resume(returning: str)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let urlText { return urlText }
        }

        if provider.canLoadObject(ofClass: NSString.self) {
            return await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    continuation.resume(returning: object as? String)
                }
            }
        }
        return nil
    }
}
