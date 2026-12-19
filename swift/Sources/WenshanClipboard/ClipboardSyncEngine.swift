import CloudKit
import Foundation
import os
#if os(macOS)
import Security
#endif

private let syncLog = Logger(
    subsystem: (Bundle.main.bundleIdentifier ?? "im.wenshan") + ".clipboard",
    category: "sync"
)

/// CloudKit 双向同步引擎（基于 CKSyncEngine）。
/// - `ClipboardZone`: 由 CKSyncEngine 自动增量同步所有条目元数据与 240px 缩略图。
/// - `ClipboardAssetsZone`: 仅存放压缩后的原图 CKAsset，按需下载，避免撑爆 iOS 键盘内存。
public actor ClipboardSyncEngine {
    static let itemZoneID = CKRecordZone.ID(zoneName: "ClipboardZone", ownerName: CKCurrentUserDefaultName)
    static let assetZoneID = CKRecordZone.ID(zoneName: "ClipboardAssetsZone", ownerName: CKCurrentUserDefaultName)
    static let itemRecordType = "ClipboardItem"
    static let assetRecordType = "ClipboardImageAsset"

    private let containerIdentifier: String
    private let enablePushSubscription: Bool
    private let store: ClipboardStore
    private let onDidUpdate: @Sendable () async -> Void
    private let onStatusChange: @Sendable (ClipboardSyncStatus) async -> Void
    private let onLog: (@Sendable (String) -> Void)?

    private enum AssetUploadOutcome {
        case uploaded
        case missingLocalFile
        case retryableFailure(Error)
    }

    private enum AssetDeleteOutcome {
        case deletedOrAbsent
        case retryableFailure(Error)
    }

    private var container: CKContainer?
    private var engine: CKSyncEngine?
    private var delegateBridge: DelegateBridge?
    private var status: ClipboardSyncStatus = .idle
    private var lastCycleError: String?
    private var assetZoneReady = false
    private var hasFetchedItemZoneOnce = false
    private var started = false
    private var lastAllowed = false
    private var startTask: Task<Void, Never>?
    private var inFlightFetchTask: Task<Void, Never>?
    private var inFlightFlushTask: Task<Void, Never>?
    private var isFetchingChanges = false
    private var needsAnotherFlush = false

    public init(
        containerIdentifier: String = ClipboardDefaults.cloudKitContainerIdentifier,
        enablePushSubscription: Bool = true,
        store: ClipboardStore,
        onDidUpdate: @escaping @Sendable () async -> Void,
        onStatusChange: @escaping @Sendable (ClipboardSyncStatus) async -> Void,
        onLog: (@Sendable (String) -> Void)? = nil
    ) {
        self.containerIdentifier = containerIdentifier
        self.enablePushSubscription = enablePushSubscription
        self.store = store
        self.onDidUpdate = onDidUpdate
        self.onStatusChange = onStatusChange
        self.onLog = onLog
    }

    private func log(_ message: String) {
        syncLog.info("\(message, privacy: .public)")
        onLog?(message)
    }

    public func currentStatus() -> ClipboardSyncStatus {
        status
    }

    /// 检查权限与 iCloud 账号后启动 CKSyncEngine；无权限或未登录时安全降级为本地模式，
    /// 后续重新获得权限或网络恢复时允许再次尝试启动。
    public func start(allowed: Bool = true) async {
        lastAllowed = allowed
        guard !started else { return }
        if let existing = startTask {
            await existing.value
            return
        }
        guard allowed else {
            await setStatus(.unavailable("未开启完全访问，仅本机保存"))
            return
        }
        guard Self.processHasCloudKitEntitlement(containerID: containerIdentifier) else {
            await setStatus(.unavailable("当前构建未启用 iCloud 权限"))
            return
        }

        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performStart()
        }
        startTask = task
        await task.value
        startTask = nil
    }

    private func performStart() async {
        let ckContainer = CKContainer(identifier: containerIdentifier)
        self.container = ckContainer

        do {
            let accountStatus = try await ckContainer.accountStatus()
            guard accountStatus == .available else {
                await setStatus(.unavailable(Self.accountStatusMessage(accountStatus)))
                return
            }
        } catch {
            syncLog.error("accountStatus failed: \(error.localizedDescription, privacy: .public)")
            await setStatus(.unavailable("iCloud 暂不可用"))
            return
        }

        let serializedState = await loadSerializedState()
        let bridge = DelegateBridge(owner: self)
        self.delegateBridge = bridge

        var config = CKSyncEngine.Configuration(
            database: ckContainer.privateCloudDatabase,
            stateSerialization: serializedState,
            delegate: bridge
        )
        if !enablePushSubscription {
            config.subscriptionID = nil
        }
        let syncEngine = CKSyncEngine(config)
        self.engine = syncEngine
        self.started = true
        log("CKSyncEngine 启动 container=\(containerIdentifier) restored=\(serializedState != nil) push=\(enablePushSubscription)")

        await setStatus(.idle)
        if serializedState == nil {
            let zone = CKRecordZone(zoneID: Self.itemZoneID)
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
        }
        // 先拉取远端已有变更（建立 zoneState 并写入已有记录的 systemFields，同时受本地待删队列保护），
        // 再把本地持久化队列中尚未同步的保存、删除与原图资产变更统一补传。
        await fetchChangesNow(forceZoneFetch: true, includeDatabaseScope: serializedState == nil)
    }

    /// 主动向 CloudKit 拉取增量变更，并补传本地尚未同步的保存、删除与图片资产。
    /// 若此前冷启动失败或尚未就绪，允许在有权限时自动补齐启动，避免静默哑火。
    public func fetchChangesNow(
        forceZoneFetch: Bool = true,
        includeDatabaseScope: Bool = false,
        allowStartRetry: Bool = true
    ) async {
        if engine == nil {
            guard allowStartRetry else { return }
            await start(allowed: true)
            return
        }

        if let existing = inFlightFetchTask {
            await existing.value
            return
        }

        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performFetchChanges(
                forceZoneFetch: forceZoneFetch,
                includeDatabaseScope: includeDatabaseScope
            )
        }
        inFlightFetchTask = task
        await task.value
        inFlightFetchTask = nil
    }

    private func performFetchChanges(forceZoneFetch: Bool, includeDatabaseScope: Bool) async {
        guard let engine else { return }
        lastCycleError = nil
        await setStatus(.syncing)
        do {
            isFetchingChanges = true
            // 仅有一个同步区 ClipboardZone：显式刷新时直接按 Zone 拉取增量，避免无 APNs 的扩展
            // 被数据库级 change token 延迟挡住；首次冷启或遇到 zoneNotFound 时补跑 .all。
            if includeDatabaseScope || !hasFetchedItemZoneOnce {
                try await engine.fetchChanges(.init(scope: .all))
            }
            if forceZoneFetch || !hasFetchedItemZoneOnce {
                do {
                    try await engine.fetchChanges(.init(scope: .zoneIDs([Self.itemZoneID])))
                    hasFetchedItemZoneOnce = true
                } catch let ckError as CKError where ckError.code == .zoneNotFound {
                    log("ClipboardZone 尚未建立，先拉取数据库并排队创建 Zone")
                    let zone = CKRecordZone(zoneID: Self.itemZoneID)
                    engine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                    if !includeDatabaseScope {
                        try await engine.fetchChanges(.init(scope: .all))
                    }
                    hasFetchedItemZoneOnce = true
                }
            }
            isFetchingChanges = false
            await flushPendingChanges()
            if let err = lastCycleError {
                await setStatus(.error(err))
            } else {
                let now = Date()
                await store.markSynced(at: now)
                await setStatus(.synced(now))
            }
        } catch {
            isFetchingChanges = false
            log("fetchChanges 失败: \(error)")
            await setStatus(.error(Self.friendlyError(error)))
        }
    }

    /// 排空本地持久化的待同步队列（原图上传、元数据保存/删除、云端原图资产清理）。
    /// 串行合并并发调用，避免重入导致重复上传或删除同一资产。
    public func flushPendingChanges() async {
        guard engine != nil else {
            log("flushPendingChanges 延迟：同步引擎尚未就绪，待启动完成后自动补传")
            return
        }
        if let existing = inFlightFlushTask {
            needsAnotherFlush = true
            await existing.value
            return
        }

        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.runFlushLoop()
        }
        inFlightFlushTask = task
        await task.value
        inFlightFlushTask = nil
    }

    private func runFlushLoop() async {
        repeat {
            needsAnotherFlush = false
            await performFlushPendingChanges()
        } while needsAnotherFlush
    }

    private func performFlushPendingChanges() async {
        guard let engine else { return }
        let initialOutbox = await store.pendingSyncOutbox()
        let hasEnginePending = !engine.state.pendingRecordZoneChanges.isEmpty
            || !engine.state.pendingDatabaseChanges.isEmpty
        guard !initialOutbox.isEmpty || hasEnginePending else { return }

        var flushError: String?

        // 1. 先上传原图资产到 ClipboardAssetsZone：若原图上传失败，延后上传对应元数据，
        //    避免对端看到缩略图却永远拉不到原图。
        for id in initialOutbox.pendingAssetUploadIDs {
            switch await uploadImageAsset(for: id) {
            case .uploaded, .missingLocalFile:
                await store.markAssetUploaded(id: id)
            case .retryableFailure(let error):
                flushError = Self.friendlyError(error)
            }
        }

        // 2. 重新读取最新 outbox，确保上传期间发生的删除或新图片入队立即生效；
        //    仍在 pendingAssetUploadIDs 中的图片暂不上传元数据。
        let outbox = await store.pendingSyncOutbox()
        var zoneChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        var saveCount = 0
        var deleteCount = 0
        var blockedAssets = 0

        for id in outbox.pendingSaveIDs {
            if outbox.pendingAssetUploadIDs.contains(id) {
                blockedAssets += 1
                continue
            }
            zoneChanges.append(.saveRecord(Self.itemRecordID(for: id)))
            saveCount += 1
        }
        for id in outbox.pendingDeleteIDs {
            zoneChanges.append(.deleteRecord(Self.itemRecordID(for: id)))
            deleteCount += 1
        }

        if !zoneChanges.isEmpty {
            engine.state.add(pendingRecordZoneChanges: zoneChanges)
            log("排队同步本地变更 saves=\(saveCount) deletes=\(deleteCount) blockedAssets=\(blockedAssets)")
        }

        let shouldSendZoneChanges = !zoneChanges.isEmpty
            || !engine.state.pendingRecordZoneChanges.isEmpty
            || !engine.state.pendingDatabaseChanges.isEmpty
        if shouldSendZoneChanges {
            do {
                try await engine.sendChanges()
            } catch {
                log("sendChanges 失败: \(error)")
                flushError = Self.friendlyError(error)
            }
        }

        // 3. 清理 ClipboardAssetsZone 中待删原图资产；失败时保留在 outbox，等待下轮重试。
        let postSendOutbox = await store.pendingSyncOutbox()
        for id in postSendOutbox.pendingAssetDeleteIDs {
            switch await deleteImageAsset(for: id) {
            case .deletedOrAbsent:
                await store.markAssetDeleted(id: id)
            case .retryableFailure(let error):
                flushError = Self.friendlyError(error)
            }
        }

        if let flushError {
            lastCycleError = flushError
            await setStatus(.error(flushError))
        }
    }

    /// 按需获取图片原图：优先读本地缓存，缺失时从 ClipboardAssetsZone 下载并落盘缓存。
    public func loadFullImageData(for id: UUID) async -> Data? {
        if let cached = await store.fullImageData(for: id) {
            return cached
        }
        guard let container else { return nil }
        let recordID = Self.assetRecordID(for: id)
        do {
            let record = try await container.privateCloudDatabase.record(for: recordID)
            guard let asset = record["imageAsset"] as? CKAsset,
                  let fileURL = asset.fileURL
            else { return nil }
            let data = try Data(contentsOf: fileURL)
            await store.saveFullImageCache(data, for: id)
            return data
        } catch {
            log("loadFullImageData 失败 id=\(id.uuidString): \(error)")
            return nil
        }
    }

    // MARK: - 原图独立 Zone 读写

    private func ensureAssetZone() async -> Result<Void, Error> {
        if assetZoneReady { return .success(()) }
        guard let container else { return .failure(CKError(.notAuthenticated)) }
        do {
            _ = try await container.privateCloudDatabase.save(CKRecordZone(zoneID: Self.assetZoneID))
            assetZoneReady = true
            return .success(())
        } catch {
            log("ensureAssetZone 失败: \(error)")
            return .failure(error)
        }
    }

    private func uploadImageAsset(for id: UUID) async -> AssetUploadOutcome {
        guard let container else { return .retryableFailure(CKError(.notAuthenticated)) }
        let fileURL = await store.assetURL(for: id)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .missingLocalFile
        }
        if case .failure(let zoneError) = await ensureAssetZone() {
            return .retryableFailure(zoneError)
        }

        let record = CKRecord(recordType: Self.assetRecordType, recordID: Self.assetRecordID(for: id))
        record["itemID"] = id.uuidString as CKRecordValue
        record["imageAsset"] = CKAsset(fileURL: fileURL)

        let op = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: nil)
        op.savePolicy = .allKeys
        op.qualityOfService = .utility

        let uploadError: Error? = await withCheckedContinuation { continuation in
            var perRecordError: Error?
            op.perRecordSaveBlock = { _, result in
                if case .failure(let error) = result {
                    perRecordError = error
                }
            }
            op.modifyRecordsResultBlock = { result in
                if case .failure(let error) = result {
                    continuation.resume(returning: perRecordError ?? error)
                } else {
                    continuation.resume(returning: perRecordError)
                }
            }
            container.privateCloudDatabase.add(op)
        }
        if let uploadError {
            log("uploadImageAsset 失败，保留待重试 id=\(id.uuidString): \(uploadError)")
            return .retryableFailure(uploadError)
        } else {
            log("uploadImageAsset 成功 id=\(id.uuidString)")
            return .uploaded
        }
    }

    private func deleteImageAsset(for id: UUID) async -> AssetDeleteOutcome {
        guard let container else { return .retryableFailure(CKError(.notAuthenticated)) }
        do {
            _ = try await container.privateCloudDatabase.deleteRecord(withID: Self.assetRecordID(for: id))
            log("deleteImageAsset 成功 id=\(id.uuidString)")
            return .deletedOrAbsent
        } catch let ckError as CKError where ckError.code == .unknownItem || ckError.code == .zoneNotFound {
            return .deletedOrAbsent
        } catch {
            log("deleteImageAsset 失败，保留待重试 id=\(id.uuidString): \(error)")
            return .retryableFailure(error)
        }
    }

    // MARK: - CKSyncEngineDelegate 事件处理

    fileprivate func handleEngineEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) {
                await store.saveSyncEngineStateData(data)
            }

        case .accountChange(let change):
            switch change.changeType {
            case .signIn:
                let zone = CKRecordZone(zoneID: Self.itemZoneID)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                await setStatus(.idle)
                Task { await self.flushPendingChanges() }
            case .signOut, .switchAccounts:
                await setStatus(.unavailable("iCloud 账号已切换或退出"))
            @unknown default:
                break
            }

        case .fetchedRecordZoneChanges(let changes):
            log("fetchedRecordZoneChanges mods=\(changes.modifications.count) dels=\(changes.deletions.count)")
            var didMutate = false

            for modification in changes.modifications {
                let record = modification.record
                guard record.recordType == Self.itemRecordType,
                      let parsed = Self.decodeItem(from: record)
                else { continue }
                _ = await store.applyRemoteUpsert(
                    parsed.item,
                    thumbnailData: parsed.thumbnailData
                )
                // 仅当记录未被本地待删队列忽略或当场淘汰时写入 systemFields。
                if await store.item(for: parsed.item.id) != nil,
                   let encoded = Self.encodeSystemFields(record)
                {
                    await store.saveRecordSystemFields(encoded, for: parsed.item.id)
                }
                didMutate = true
            }

            for deletion in changes.deletions {
                if let uuid = UUID(uuidString: deletion.recordID.recordName) {
                    if await store.applyRemoteDelete(id: uuid) {
                        didMutate = true
                    }
                }
            }

            if didMutate {
                await onDidUpdate()
                if !isFetchingChanges, !(await store.pendingSyncOutbox().isEmpty) {
                    Task { await self.flushPendingChanges() }
                }
            }

        case .sentDatabaseChanges(let sent):
            log("sentDatabaseChanges savedZones=\(sent.savedZones.count) failedZones=\(sent.failedZoneSaves.count)")
            for failedZone in sent.failedZoneSaves {
                let msg = Self.friendlyError(failedZone.error)
                log("failedZoneSave \(failedZone.zone.zoneID.zoneName): \(failedZone.error)")
                lastCycleError = msg
                await setStatus(.error(msg))
            }

        case .sentRecordZoneChanges(let sent):
            log("sentRecordZoneChanges saved=\(sent.savedRecords.count) deleted=\(sent.deletedRecordIDs.count) failedSaves=\(sent.failedRecordSaves.count) failedDeletes=\(sent.failedRecordDeletes.count)")
            for saved in sent.savedRecords {
                if let uuid = UUID(uuidString: saved.recordID.recordName) {
                    await store.markRecordSaved(
                        id: uuid,
                        systemFields: Self.encodeSystemFields(saved),
                        savedUpdatedAt: saved["updatedAt"] as? Date
                    )
                }
            }
            for deletedRecordID in sent.deletedRecordIDs {
                if let uuid = UUID(uuidString: deletedRecordID.recordName) {
                    await store.markRecordDeleted(id: uuid)
                }
            }
            for (recordID, error) in sent.failedRecordDeletes {
                guard let uuid = UUID(uuidString: recordID.recordName) else { continue }
                if error.code == .unknownItem || error.code == .zoneNotFound {
                    await store.markRecordDeleted(id: uuid)
                } else {
                    let msg = Self.friendlyError(error)
                    log("failedRecordDelete \(recordID.recordName): code=\(error.code.rawValue) \(error.localizedDescription)")
                    lastCycleError = msg
                    await setStatus(.error(msg))
                }
            }
            for failedSave in sent.failedRecordSaves {
                let recordID = failedSave.record.recordID
                switch failedSave.error.code {
                case .zoneNotFound:
                    log("recordSave zoneNotFound, 重新排队建 Zone: \(recordID.recordName)")
                    let zone = CKRecordZone(zoneID: Self.itemZoneID)
                    syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                    syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
                case .serverRecordChanged:
                    if let serverRecord = failedSave.error.serverRecord,
                       let parsed = Self.decodeItem(from: serverRecord)
                    {
                        let local = await store.item(for: parsed.item.id)
                        if let local, local.updatedAt > parsed.item.updatedAt {
                            if let encoded = Self.encodeSystemFields(serverRecord) {
                                await store.saveRecordSystemFields(encoded, for: parsed.item.id)
                            }
                            // 本地比服务端新：基于最新 serverRecord systemFields 重新排队发送。
                            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
                        } else {
                            _ = await store.applyRemoteUpsert(parsed.item, thumbnailData: parsed.thumbnailData)
                            if await store.item(for: parsed.item.id) != nil,
                               let encoded = Self.encodeSystemFields(serverRecord)
                            {
                                await store.saveRecordSystemFields(encoded, for: parsed.item.id)
                            }
                            await onDidUpdate()
                        }
                    }
                default:
                    let msg = Self.friendlyError(failedSave.error)
                    log("failedRecordSave \(recordID.recordName): code=\(failedSave.error.code.rawValue) \(failedSave.error.localizedDescription)")
                    lastCycleError = msg
                    await setStatus(.error(msg))
                }
            }

        case .willFetchChanges, .willSendChanges:
            lastCycleError = nil
            await setStatus(.syncing)

        case .didFetchChanges, .didSendChanges:
            if let err = lastCycleError {
                await setStatus(.error(err))
            } else {
                let now = Date()
                await store.markSynced(at: now)
                await setStatus(.synced(now))
            }

        case .fetchedDatabaseChanges(let dbChanges):
            log("fetchedDatabaseChanges mods=\(dbChanges.modifications.count) dels=\(dbChanges.deletions.count)")

        case .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            break

        @unknown default:
            break
        }
    }

    fileprivate func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !pending.isEmpty else { return nil }

        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            await self.makeRecord(for: recordID)
        }
    }

    /// 图片条目的元数据与缩略图封包：序列化后存入已部署到 Production 的 `text` 字符串字段，
    /// 避免 Production schema 缺少 imageWidth / imageHeight / imageByteSize / thumb 字段导致保存报 code=12。
    struct ImageRecordEnvelope: Codable, Equatable {
        let width: Int?
        let height: Int?
        let byteSize: Int?
        let thumbBase64: String?
    }

    static func encodeImageEnvelope(
        width: Int?,
        height: Int?,
        byteSize: Int?,
        thumbnailData: Data?
    ) -> String? {
        let envelope = ImageRecordEnvelope(
            width: width,
            height: height,
            byteSize: byteSize,
            thumbBase64: thumbnailData?.base64EncodedString()
        )
        guard let data = try? JSONEncoder().encode(envelope) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeImageEnvelope(from raw: String?) -> (envelope: ImageRecordEnvelope, thumbnailData: Data?)? {
        guard let raw, let data = raw.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(ImageRecordEnvelope.self, from: data)
        else { return nil }
        let thumb = envelope.thumbBase64.flatMap { Data(base64Encoded: $0) }
        return (envelope, thumb)
    }

    private func makeRecord(for recordID: CKRecord.ID) async -> CKRecord? {
        guard let uuid = UUID(uuidString: recordID.recordName),
              let item = await store.item(for: uuid)
        else { return nil }

        let record: CKRecord
        if let meta = await store.recordSystemFields(for: uuid),
           let restored = Self.decodeSystemFields(meta)
        {
            record = restored
        } else {
            record = CKRecord(recordType: Self.itemRecordType, recordID: recordID)
        }
        record["kind"] = item.kind.rawValue as CKRecordValue
        record["contentHash"] = item.contentHash as CKRecordValue
        record["createdAt"] = item.createdAt as CKRecordValue
        record["updatedAt"] = item.updatedAt as CKRecordValue
        record["sourceDevice"] = item.sourceDevice as CKRecordValue
        record["sourceApp"] = item.sourceApp as CKRecordValue?
        record["isPinned"] = NSNumber(value: item.isPinned ? 1 : 0)

        switch item.kind {
        case .text:
            record["text"] = item.text as CKRecordValue?
        case .image:
            let thumb = await store.thumbnailData(for: item.id)
            record["text"] = Self.encodeImageEnvelope(
                width: item.imageWidth,
                height: item.imageHeight,
                byteSize: item.imageByteSize,
                thumbnailData: thumb
            ) as CKRecordValue?
        }
        return record
    }

    private static func decodeItem(from record: CKRecord) -> (item: ClipboardItem, thumbnailData: Data?)? {
        guard let uuid = UUID(uuidString: record.recordID.recordName),
              let kindRaw = record["kind"] as? String,
              let kind = ClipboardKind(rawValue: kindRaw),
              let hash = record["contentHash"] as? String
        else { return nil }

        let createdAt = (record["createdAt"] as? Date) ?? record.creationDate ?? Date()
        let updatedAt = (record["updatedAt"] as? Date) ?? record.modificationDate ?? createdAt
        let isPinned = ((record["isPinned"] as? NSNumber)?.intValue ?? 0) != 0

        let text: String?
        let imageWidth: Int?
        let imageHeight: Int?
        let imageByteSize: Int?
        let thumb: Data?

        switch kind {
        case .text:
            text = record["text"] as? String
            imageWidth = nil
            imageHeight = nil
            imageByteSize = nil
            thumb = nil
        case .image:
            text = nil
            if let decoded = decodeImageEnvelope(from: record["text"] as? String) {
                imageWidth = decoded.envelope.width
                imageHeight = decoded.envelope.height
                imageByteSize = decoded.envelope.byteSize
                thumb = decoded.thumbnailData
            } else {
                imageWidth = (record["imageWidth"] as? NSNumber)?.intValue
                imageHeight = (record["imageHeight"] as? NSNumber)?.intValue
                imageByteSize = (record["imageByteSize"] as? NSNumber)?.intValue
                thumb = record["thumb"] as? Data
            }
        }

        let item = ClipboardItem(
            id: uuid,
            kind: kind,
            contentHash: hash,
            text: text,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            imageByteSize: imageByteSize,
            createdAt: createdAt,
            updatedAt: updatedAt,
            sourceDevice: (record["sourceDevice"] as? String) ?? "",
            sourceApp: record["sourceApp"] as? String,
            isPinned: isPinned
        )
        return (item, thumb)
    }

    // MARK: - 辅助

    private func loadSerializedState() async -> CKSyncEngine.State.Serialization? {
        guard let data = await store.loadSyncEngineStateData() else { return nil }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    private func setStatus(_ newStatus: ClipboardSyncStatus) async {
        status = newStatus
        await onStatusChange(newStatus)
    }

    private static func encodeSystemFields(_ record: CKRecord) -> Data? {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    private static func decodeSystemFields(_ data: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }

    private static func itemRecordID(for id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: id.uuidString, zoneID: itemZoneID)
    }

    private static func assetRecordID(for id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: id.uuidString, zoneID: assetZoneID)
    }

    private static func accountStatusMessage(_ status: CKAccountStatus) -> String {
        switch status {
        case .noAccount: return "未登录 iCloud（仅本机）"
        case .restricted: return "iCloud 受限（仅本机）"
        case .couldNotDetermine: return "无法确认 iCloud 状态"
        case .temporarilyUnavailable: return "iCloud 暂时不可用"
        case .available: return "iCloud 可用"
        @unknown default: return "iCloud 不可用"
        }
    }

    private static func friendlyError(_ error: Error) -> String {
        if let ckError = error as? CKError {
            switch ckError.code {
            case .networkUnavailable, .networkFailure: return "网络不可用"
            case .notAuthenticated: return "未登录 iCloud"
            case .quotaExceeded: return "iCloud 空间不足"
            default: return ckError.localizedDescription
            }
        }
        return error.localizedDescription
    }

    /// macOS 下在初始化 CKContainer 前先检查进程签名 entitlements，防止 ad-hoc 构建或单元测试触发 ObjC 异常。
    private static func processHasCloudKitEntitlement(containerID: String) -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let key = "com.apple.developer.icloud-container-identifiers" as CFString
        guard let value = SecTaskCopyValueForEntitlement(task, key, nil) else { return false }
        if let identifiers = value as? [String] {
            return identifiers.contains(containerID)
        }
        return false
        #else
        return true
        #endif
    }
}

/// 轻量的 CKSyncEngineDelegate 桥接器：不可变弱引用 actor，天然满足 Swift 6 Sendable。
private final class DelegateBridge: NSObject, CKSyncEngineDelegate, Sendable {
    private weak let owner: ClipboardSyncEngine?

    init(owner: ClipboardSyncEngine) {
        self.owner = owner
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await owner?.handleEngineEvent(event, syncEngine: syncEngine)
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        await owner?.nextRecordZoneChangeBatch(context, syncEngine: syncEngine)
    }
}
