import Foundation

/// 剪贴板快照：供 macOS / iOS UI 一次读取完整列表和同步状态。
public struct ClipboardSnapshot: Sendable {
    public let items: [ClipboardItem]
    public let status: ClipboardSyncStatus
    public let lastSyncedAt: Date?

    public init(items: [ClipboardItem], status: ClipboardSyncStatus, lastSyncedAt: Date?) {
        self.items = items
        self.status = status
        self.lastSyncedAt = lastSyncedAt
    }
}

/// 跨端剪贴板统一入口，组合本地存储与 CloudKit 同步引擎。
public actor ClipboardManager {
    public let store: ClipboardStore
    public let deviceName: String

    private var syncEngine: ClipboardSyncEngine?
    private var syncAllowed = false
    private var status: ClipboardSyncStatus = .idle
    private var observers: [UUID: AsyncStream<ClipboardSnapshot>.Continuation] = [:]

    private let containerIdentifier: String
    private let enablePushSubscription: Bool
    private let onRemoteUpdate: (@Sendable () async -> Void)?
    private let onLog: (@Sendable (String) -> Void)?

    public init(
        directoryURL: URL,
        role: String,
        deviceName: String,
        containerIdentifier: String = ClipboardDefaults.cloudKitContainerIdentifier,
        enablePushSubscription: Bool = true,
        limits: ClipboardStore.Limits = ClipboardStore.Limits(),
        onRemoteUpdate: (@Sendable () async -> Void)? = nil,
        onLog: (@Sendable (String) -> Void)? = nil
    ) {
        self.deviceName = deviceName
        self.store = ClipboardStore(
            directoryURL: directoryURL,
            syncStateFilename: "sync_state_\(role).bin",
            limits: limits
        )
        self.containerIdentifier = containerIdentifier
        self.enablePushSubscription = enablePushSubscription
        self.onRemoteUpdate = onRemoteUpdate
        self.onLog = onLog
    }

    public func startSync(allowed: Bool = true) async {
        syncAllowed = allowed
        if syncEngine == nil {
            let engine = ClipboardSyncEngine(
                containerIdentifier: containerIdentifier,
                enablePushSubscription: enablePushSubscription,
                store: store,
                onDidUpdate: { [weak self] in
                    await self?.handleRemoteUpdate()
                },
                onStatusChange: { [weak self] newStatus in
                    await self?.updateStatus(newStatus)
                },
                onLog: onLog
            )
            syncEngine = engine
        }
        await syncEngine?.start(allowed: allowed)
        await broadcastSnapshot()
    }

    public func syncNow(forceZoneFetch: Bool = true, allowed: Bool? = nil) async {
        if let allowed {
            syncAllowed = allowed
        }
        let changed = await store.reloadFromDiskIfChanged()
        if changed {
            await broadcastSnapshot()
        }
        if syncEngine == nil {
            guard syncAllowed else { return }
            await startSync(allowed: true)
            return
        }
        await syncEngine?.fetchChangesNow(forceZoneFetch: forceZoneFetch, allowStartRetry: syncAllowed)
        await broadcastSnapshot()
    }

    public func reloadFromDiskIfChanged() async -> Bool {
        let changed = await store.reloadFromDiskIfChanged()
        if changed {
            await broadcastSnapshot()
        }
        return changed
    }

    public func snapshot() async -> ClipboardSnapshot {
        let items = await store.allItems()
        let lastSyncedAt = await store.lastSyncDate()
        return ClipboardSnapshot(items: items, status: status, lastSyncedAt: lastSyncedAt)
    }

    /// 订阅列表与同步状态变更流（创建后立即推送当前快照）。
    public func updates() -> AsyncStream<ClipboardSnapshot> {
        let token = UUID()
        return AsyncStream { continuation in
            observers[token] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(token) }
            }
            Task { [weak self] in
                guard let self else { return }
                continuation.yield(await self.snapshot())
            }
        }
    }

    @discardableResult
    public func captureText(_ text: String, sourceApp: String? = nil) async -> ClipboardItem? {
        let result = await store.addText(text, sourceDevice: deviceName, sourceApp: sourceApp)
        await applyMutation(result)
        return result.upserted
    }

    @discardableResult
    public func captureImageData(_ rawData: Data, sourceApp: String? = nil) async -> ClipboardItem? {
        guard let prepared = ClipboardImageCodec.prepare(from: rawData) else { return nil }
        let result = await store.addPreparedImage(prepared, sourceDevice: deviceName, sourceApp: sourceApp)
        await applyMutation(result)
        return result.upserted
    }

    public func markSelfWrite(for item: ClipboardItem) async {
        await store.markSelfWrite(contentHash: item.contentHash)
    }

    public func togglePin(id: UUID) async {
        guard let updated = await store.togglePin(id: id) else { return }
        await broadcastSnapshot()
        if let engine = syncEngine {
            Task { await engine.enqueueSave(item: updated, uploadFullImage: false) }
        }
    }

    public func delete(id: UUID) async {
        guard await store.delete(id: id) else { return }
        await broadcastSnapshot()
        if let engine = syncEngine {
            Task { await engine.enqueueDelete(ids: [id]) }
        }
    }

    public func clearAll(keepPinned: Bool = false) async {
        let removed = await store.clearAll(keepPinned: keepPinned)
        guard !removed.isEmpty else { return }
        await broadcastSnapshot()
        if let engine = syncEngine {
            Task { await engine.enqueueDelete(ids: removed) }
        }
    }

    public func thumbnailData(for id: UUID) async -> Data? {
        await store.thumbnailData(for: id)
    }

    public func loadFullImageData(for id: UUID) async -> Data? {
        if let local = await store.fullImageData(for: id) {
            return local
        }
        return await syncEngine?.loadFullImageData(for: id)
    }

    private func applyMutation(_ result: ClipboardMutationResult) async {
        guard result.upserted != nil || !result.evictedIDs.isEmpty || !result.deletedIDs.isEmpty else {
            return
        }
        await broadcastSnapshot()
        guard let engine = syncEngine else { return }
        let upserted = result.upserted
        let isNewImageAsset = result.isNewImageAsset
        let deletions = result.evictedIDs + result.deletedIDs
        Task {
            if let upserted {
                await engine.enqueueSave(item: upserted, uploadFullImage: isNewImageAsset)
            }
            if !deletions.isEmpty {
                await engine.enqueueDelete(ids: deletions)
            }
        }
    }

    private func handleRemoteUpdate() async {
        await broadcastSnapshot()
        await onRemoteUpdate?()
    }

    private func updateStatus(_ newStatus: ClipboardSyncStatus) async {
        status = newStatus
        await broadcastSnapshot()
    }

    private func broadcastSnapshot() async {
        let snap = await snapshot()
        for continuation in observers.values {
            continuation.yield(snap)
        }
    }

    private func removeObserver(_ token: UUID) {
        observers.removeValue(forKey: token)
    }
}
