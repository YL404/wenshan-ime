import Darwin
import Foundation

/// 本地存储变更结果：调用方据此决定是否向 CloudKit 排队上传或删除。
public struct ClipboardMutationResult: Sendable {
    public let upserted: ClipboardItem?
    public let evictedIDs: [UUID]
    public let deletedIDs: [UUID]
    public let isNewImageAsset: Bool

    public init(
        upserted: ClipboardItem? = nil,
        evictedIDs: [UUID] = [],
        deletedIDs: [UUID] = [],
        isNewImageAsset: Bool = false
    ) {
        self.upserted = upserted
        self.evictedIDs = evictedIDs
        self.deletedIDs = deletedIDs
        self.isNewImageAsset = isNewImageAsset
    }
}

/// 持久化在本地仓库中的待同步队列（跨进程共享，重启或离线不丢失）。
public struct ClipboardSyncOutbox: Equatable, Sendable {
    public let pendingSaveIDs: Set<UUID>
    public let pendingDeleteIDs: Set<UUID>
    public let pendingAssetUploadIDs: Set<UUID>
    public let pendingAssetDeleteIDs: Set<UUID>

    public init(
        pendingSaveIDs: Set<UUID> = [],
        pendingDeleteIDs: Set<UUID> = [],
        pendingAssetUploadIDs: Set<UUID> = [],
        pendingAssetDeleteIDs: Set<UUID> = []
    ) {
        self.pendingSaveIDs = pendingSaveIDs
        self.pendingDeleteIDs = pendingDeleteIDs
        self.pendingAssetUploadIDs = pendingAssetUploadIDs
        self.pendingAssetDeleteIDs = pendingAssetDeleteIDs
    }

    public var isEmpty: Bool {
        pendingSaveIDs.isEmpty
            && pendingDeleteIDs.isEmpty
            && pendingAssetUploadIDs.isEmpty
            && pendingAssetDeleteIDs.isEmpty
    }
}

/// 跨端共享的轻量本地剪贴板仓库（index.json + thumbs/ + assets/）。
/// 进程内由 actor 串行，跨进程（iOS 宿主 App ↔ 键盘扩展）通过独立锁文件的 flock 互斥读写。
public actor ClipboardStore {
    public struct Limits: Sendable {
        public var maxTextItems: Int
        public var maxImageItems: Int
        public var maxTextBytes: Int
        public var selfWriteSuppressionSeconds: TimeInterval

        public init(
            maxTextItems: Int = ClipboardDefaults.maxTextItems,
            maxImageItems: Int = ClipboardDefaults.maxImageItems,
            maxTextBytes: Int = ClipboardDefaults.maxTextBytes,
            selfWriteSuppressionSeconds: TimeInterval = ClipboardDefaults.selfWriteSuppressionSeconds
        ) {
            self.maxTextItems = maxTextItems
            self.maxImageItems = maxImageItems
            self.maxTextBytes = maxTextBytes
            self.selfWriteSuppressionSeconds = selfWriteSuppressionSeconds
        }
    }

    private struct DiskIndex: Codable {
        var version: Int = 1
        var items: [ClipboardItem]
        var lastSyncedAt: Date?
        var pendingSaveIDs: Set<UUID>
        var pendingDeleteIDs: Set<UUID>
        var pendingAssetUploadIDs: Set<UUID>
        var pendingAssetDeleteIDs: Set<UUID>

        init(
            version: Int = 1,
            items: [ClipboardItem],
            lastSyncedAt: Date?,
            pendingSaveIDs: Set<UUID> = [],
            pendingDeleteIDs: Set<UUID> = [],
            pendingAssetUploadIDs: Set<UUID> = [],
            pendingAssetDeleteIDs: Set<UUID> = []
        ) {
            self.version = version
            self.items = items
            self.lastSyncedAt = lastSyncedAt
            self.pendingSaveIDs = pendingSaveIDs
            self.pendingDeleteIDs = pendingDeleteIDs
            self.pendingAssetUploadIDs = pendingAssetUploadIDs
            self.pendingAssetDeleteIDs = pendingAssetDeleteIDs
        }

        private enum CodingKeys: String, CodingKey {
            case version
            case items
            case lastSyncedAt
            case pendingSaveIDs
            case pendingDeleteIDs
            case pendingAssetUploadIDs
            case pendingAssetDeleteIDs
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
            self.items = try container.decode([ClipboardItem].self, forKey: .items)
            self.lastSyncedAt = try container.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
            self.pendingSaveIDs = try container.decodeIfPresent(Set<UUID>.self, forKey: .pendingSaveIDs) ?? []
            self.pendingDeleteIDs = try container.decodeIfPresent(Set<UUID>.self, forKey: .pendingDeleteIDs) ?? []
            self.pendingAssetUploadIDs = try container.decodeIfPresent(Set<UUID>.self, forKey: .pendingAssetUploadIDs) ?? []
            self.pendingAssetDeleteIDs = try container.decodeIfPresent(Set<UUID>.self, forKey: .pendingAssetDeleteIDs) ?? []
        }
    }

    public let directoryURL: URL
    private let limits: Limits
    private let indexURL: URL
    private let lockURL: URL
    private let thumbsDirectoryURL: URL
    private let assetsDirectoryURL: URL
    private let metaDirectoryURL: URL
    private let syncStateURL: URL

    private var items: [ClipboardItem] = []
    private var lastSyncedAt: Date?
    private var pendingSaveIDs: Set<UUID> = []
    private var pendingDeleteIDs: Set<UUID> = []
    private var pendingAssetUploadIDs: Set<UUID> = []
    private var pendingAssetDeleteIDs: Set<UUID> = []
    private var lastLoadedModDate: Date?
    private var lastLoadedFileNumber: UInt64?
    private var lastLoadedFileSize: UInt64?
    private var recentSelfWrites: [String: Date] = [:]

    public init(
        directoryURL: URL,
        syncStateFilename: String = "sync_state.bin",
        limits: Limits = Limits()
    ) {
        let indexURL = directoryURL.appendingPathComponent("index.json")
        let lockURL = directoryURL.appendingPathComponent(".store.lock")
        let thumbsDirectoryURL = directoryURL.appendingPathComponent("thumbs", isDirectory: true)
        let assetsDirectoryURL = directoryURL.appendingPathComponent("assets", isDirectory: true)
        let metaDirectoryURL = directoryURL.appendingPathComponent("meta", isDirectory: true)
        let syncStateURL = directoryURL.appendingPathComponent(syncStateFilename)

        self.directoryURL = directoryURL
        self.limits = limits
        self.indexURL = indexURL
        self.lockURL = lockURL
        self.thumbsDirectoryURL = thumbsDirectoryURL
        self.assetsDirectoryURL = assetsDirectoryURL
        self.metaDirectoryURL = metaDirectoryURL
        self.syncStateURL = syncStateURL

        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbsDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: assetsDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: metaDirectoryURL, withIntermediateDirectories: true)

        let loaded = Self.withFileLock(at: lockURL) {
            Self.readIndex(from: indexURL)
        }
        if let loaded {
            self.items = Self.sorted(loaded.index.items)
            self.lastSyncedAt = loaded.index.lastSyncedAt
            self.pendingSaveIDs = loaded.index.pendingSaveIDs
            self.pendingDeleteIDs = loaded.index.pendingDeleteIDs
            self.pendingAssetUploadIDs = loaded.index.pendingAssetUploadIDs
            self.pendingAssetDeleteIDs = loaded.index.pendingAssetDeleteIDs
            self.lastLoadedModDate = loaded.modDate
            self.lastLoadedFileNumber = loaded.fileNumber
            self.lastLoadedFileSize = loaded.fileSize
        }
    }

    // MARK: - 读取

    public func allItems() -> [ClipboardItem] {
        items
    }

    public func item(for id: UUID) -> ClipboardItem? {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            return items.first { $0.id == id }
        }
    }

    public func lastSyncDate() -> Date? {
        lastSyncedAt
    }

    public func reloadFromDiskIfChanged() -> Bool {
        withStoreLock {
            reloadFromDiskIfChangedLocked()
        }
    }

    public func thumbnailData(for id: UUID) -> Data? {
        try? Data(contentsOf: thumbnailURL(for: id))
    }

    public func fullImageData(for id: UUID) -> Data? {
        try? Data(contentsOf: assetURL(for: id))
    }

    public func thumbnailURL(for id: UUID) -> URL {
        thumbsDirectoryURL.appendingPathComponent("\(id.uuidString).dat")
    }

    public func assetURL(for id: UUID) -> URL {
        assetsDirectoryURL.appendingPathComponent("\(id.uuidString).dat")
    }

    public func saveFullImageCache(_ data: Data, for id: UUID) {
        try? data.write(to: assetURL(for: id), options: .atomic)
    }

    public func recordSystemFields(for id: UUID) -> Data? {
        try? Data(contentsOf: metaURL(for: id))
    }

    public func saveRecordSystemFields(_ data: Data, for id: UUID) {
        try? data.write(to: metaURL(for: id), options: .atomic)
    }

    public func hasRecordSystemFields(for id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: metaURL(for: id).path)
    }

    private func metaURL(for id: UUID) -> URL {
        metaDirectoryURL.appendingPathComponent("\(id.uuidString).ckmeta")
    }

    // MARK: - 防回环

    /// 本机主动把历史条写回系统剪贴板前调用，防止轮询或通用剪贴板回环。
    public func markSelfWrite(contentHash: String, now: Date = Date()) {
        pruneSelfWrites(now: now)
        recentSelfWrites[contentHash] = now
    }

    public func isSuppressedSelfWrite(contentHash: String, now: Date = Date()) -> Bool {
        pruneSelfWrites(now: now)
        guard let writtenAt = recentSelfWrites[contentHash] else { return false }
        return now.timeIntervalSince(writtenAt) <= limits.selfWriteSuppressionSeconds
    }

    private func pruneSelfWrites(now: Date) {
        let cutoff = now.addingTimeInterval(-limits.selfWriteSuppressionSeconds)
        recentSelfWrites = recentSelfWrites.filter { $0.value >= cutoff }
    }

    // MARK: - 本地写入

    public func addText(
        _ rawText: String,
        sourceDevice: String,
        sourceApp: String? = nil,
        now: Date = Date()
    ) -> ClipboardMutationResult {
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ClipboardMutationResult()
        }
        let normalized = Self.truncateUTF8(rawText, maxBytes: limits.maxTextBytes)
        let hash = ClipboardItem.sha256Hex(normalized)

        if isSuppressedSelfWrite(contentHash: hash, now: now) {
            return ClipboardMutationResult()
        }

        return withStoreLock {
            _ = reloadFromDiskIfChangedLocked()

            if let existingIdx = items.firstIndex(where: { $0.kind == .text && $0.contentHash == hash }) {
                var existing = items[existingIdx]
                existing.createdAt = now
                existing.updatedAt = now
                existing.sourceDevice = sourceDevice
                if let sourceApp { existing.sourceApp = sourceApp }
                items[existingIdx] = existing
                pendingSaveIDs.insert(existing.id)
                pendingDeleteIDs.remove(existing.id)
                items = Self.sorted(items)
                persistIndexLocked()
                return ClipboardMutationResult(upserted: existing)
            }

            let item = ClipboardItem(
                kind: .text,
                contentHash: hash,
                text: normalized,
                createdAt: now,
                updatedAt: now,
                sourceDevice: sourceDevice,
                sourceApp: sourceApp,
                isPinned: false
            )
            items.insert(item, at: 0)
            pendingSaveIDs.insert(item.id)
            pendingDeleteIDs.remove(item.id)
            let evicted = enforceLimitsLocked()
            items = Self.sorted(items)
            persistIndexLocked()
            return ClipboardMutationResult(upserted: item, evictedIDs: evicted.map(\.id))
        }
    }

    public func addPreparedImage(
        _ prepared: PreparedClipboardImage,
        sourceDevice: String,
        sourceApp: String? = nil,
        now: Date = Date()
    ) -> ClipboardMutationResult {
        if isSuppressedSelfWrite(contentHash: prepared.contentHash, now: now) {
            return ClipboardMutationResult()
        }

        return withStoreLock {
            _ = reloadFromDiskIfChangedLocked()

            if let existingIdx = items.firstIndex(where: { $0.kind == .image && $0.contentHash == prepared.contentHash }) {
                var existing = items[existingIdx]
                existing.createdAt = now
                existing.updatedAt = now
                existing.sourceDevice = sourceDevice
                if let sourceApp { existing.sourceApp = sourceApp }
                items[existingIdx] = existing
                // 补全本地缓存（例如此前仅拉过缩略图）。
                try? prepared.thumbnailData.write(to: thumbnailURL(for: existing.id), options: .atomic)
                try? prepared.fullData.write(to: assetURL(for: existing.id), options: .atomic)
                pendingSaveIDs.insert(existing.id)
                pendingDeleteIDs.remove(existing.id)
                pendingAssetDeleteIDs.remove(existing.id)
                items = Self.sorted(items)
                persistIndexLocked()
                return ClipboardMutationResult(upserted: existing, isNewImageAsset: false)
            }

            let item = ClipboardItem(
                kind: .image,
                contentHash: prepared.contentHash,
                text: nil,
                imageWidth: prepared.width,
                imageHeight: prepared.height,
                imageByteSize: prepared.fullData.count,
                createdAt: now,
                updatedAt: now,
                sourceDevice: sourceDevice,
                sourceApp: sourceApp,
                isPinned: false
            )
            try? prepared.thumbnailData.write(to: thumbnailURL(for: item.id), options: .atomic)
            try? prepared.fullData.write(to: assetURL(for: item.id), options: .atomic)

            items.insert(item, at: 0)
            pendingSaveIDs.insert(item.id)
            pendingAssetUploadIDs.insert(item.id)
            pendingDeleteIDs.remove(item.id)
            pendingAssetDeleteIDs.remove(item.id)
            let evicted = enforceLimitsLocked()
            items = Self.sorted(items)
            persistIndexLocked()
            return ClipboardMutationResult(upserted: item, evictedIDs: evicted.map(\.id), isNewImageAsset: true)
        }
    }

    public func togglePin(id: UUID, now: Date = Date()) -> ClipboardItem? {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            guard let idx = items.firstIndex(where: { $0.id == id }) else { return nil }
            items[idx].isPinned.toggle()
            items[idx].updatedAt = now
            let updated = items[idx]
            pendingSaveIDs.insert(updated.id)
            pendingDeleteIDs.remove(updated.id)
            items = Self.sorted(items)
            persistIndexLocked()
            return updated
        }
    }

    public func delete(id: UUID) -> Bool {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            guard let idx = items.firstIndex(where: { $0.id == id }) else { return false }
            let removed = items.remove(at: idx)
            removeLocalImageFiles(for: id)
            recordLocalDeletionLocked(removed)
            persistIndexLocked()
            return true
        }
    }

    public func clearAll(keepPinned: Bool = false) -> [UUID] {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            let toRemove = items.filter { !(keepPinned && $0.isPinned) }
            guard !toRemove.isEmpty else { return [] }
            let removedSet = Set(toRemove.map(\.id))
            items.removeAll { removedSet.contains($0.id) }
            for item in toRemove {
                removeLocalImageFiles(for: item.id)
                recordLocalDeletionLocked(item)
            }
            persistIndexLocked()
            return toRemove.map(\.id)
        }
    }

    // MARK: - 远端合并

    /// 合并来自 CloudKit 的记录变更。返回需要顺带删除的重复或被淘汰本地记录 ID。
    public func applyRemoteUpsert(_ remote: ClipboardItem, thumbnailData: Data?) -> [UUID] {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()

            // 本地已删除但尚未同步到云端的条目不回灌，避免离线删除复活。
            if pendingDeleteIDs.contains(remote.id) {
                return []
            }

            if let thumb = thumbnailData, !thumb.isEmpty {
                try? thumb.write(to: thumbnailURL(for: remote.id), options: .atomic)
            }

            // 1. 同 ID 合并：按 updatedAt 决定谁胜出。
            if let idx = items.firstIndex(where: { $0.id == remote.id }) {
                if remote.updatedAt >= items[idx].updatedAt {
                    items[idx] = remote
                    pendingSaveIDs.remove(remote.id)
                } else {
                    pendingSaveIDs.insert(remote.id)
                }
                items = Self.sorted(items)
                persistIndexLocked()
                return []
            }

            // 2. 不同 ID 但同内容 hash（如苹果通用剪贴板导致两端各自采集了一份）：
            // 保留时间戳较新的一条，并把被取代的旧 ID 记入待删队列（含原图资产）。
            var supersededIDs: [UUID] = []
            if let dupIdx = items.firstIndex(where: { $0.kind == remote.kind && $0.contentHash == remote.contentHash }) {
                let local = items[dupIdx]
                let mergedPinned = local.isPinned || remote.isPinned
                if remote.updatedAt >= local.updatedAt {
                    var merged = remote
                    merged.isPinned = mergedPinned
                    // 若本地已有原图缓存，迁移到远端 ID 名下避免重复下载。
                    if local.kind == .image,
                       let cached = fullImageData(for: local.id),
                       fullImageData(for: remote.id) == nil
                    {
                        saveFullImageCache(cached, for: remote.id)
                    }
                    items[dupIdx] = merged
                    removeLocalImageFiles(for: local.id)
                    recordLocalDeletionLocked(local)
                    if merged.isPinned != remote.isPinned {
                        pendingSaveIDs.insert(remote.id)
                    } else {
                        pendingSaveIDs.remove(remote.id)
                    }
                    supersededIDs.append(local.id)
                } else {
                    let pinChanged = items[dupIdx].isPinned != mergedPinned
                    items[dupIdx].isPinned = mergedPinned
                    if pinChanged {
                        pendingSaveIDs.insert(local.id)
                    }
                    removeLocalImageFiles(for: remote.id)
                    recordLocalDeletionLocked(remote)
                    supersededIDs.append(remote.id)
                }
                items = Self.sorted(items)
                persistIndexLocked()
                return supersededIDs
            }

            items.append(remote)
            pendingSaveIDs.remove(remote.id)
            pendingAssetUploadIDs.remove(remote.id)
            let evicted = enforceLimitsLocked()
            items = Self.sorted(items)
            persistIndexLocked()
            return evicted.map(\.id)
        }
    }

    public func applyRemoteDelete(id: UUID) -> Bool {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            let hadPending = pendingSaveIDs.remove(id) != nil
                || pendingDeleteIDs.remove(id) != nil
                || pendingAssetUploadIDs.remove(id) != nil
                || pendingAssetDeleteIDs.remove(id) != nil
            guard let idx = items.firstIndex(where: { $0.id == id }) else {
                if hadPending {
                    persistIndexLocked()
                }
                return false
            }
            items.remove(at: idx)
            removeLocalImageFiles(for: id)
            persistIndexLocked()
            return true
        }
    }

    public func markSynced(at date: Date = Date()) {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            lastSyncedAt = date
            persistIndexLocked()
        }
    }

    // MARK: - 持久化同步队列

    public func pendingSyncOutbox() -> ClipboardSyncOutbox {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            var mutated = false
            let existingByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

            let staleSaves = pendingSaveIDs.filter { existingByID[$0] == nil }
            if !staleSaves.isEmpty {
                pendingSaveIDs.subtract(staleSaves)
                mutated = true
            }
            let staleUploads = pendingAssetUploadIDs.filter { existingByID[$0]?.kind != .image }
            if !staleUploads.isEmpty {
                pendingAssetUploadIDs.subtract(staleUploads)
                mutated = true
            }

            // 兼容旧版 index.json（不含待同步队列字段）或历史未上传条目。
            for item in items where !hasRecordSystemFields(for: item.id) {
                if pendingSaveIDs.insert(item.id).inserted {
                    mutated = true
                    if item.kind == .image,
                       FileManager.default.fileExists(atPath: assetURL(for: item.id).path)
                    {
                        pendingAssetUploadIDs.insert(item.id)
                    }
                }
            }

            if mutated {
                persistIndexLocked()
            }

            return ClipboardSyncOutbox(
                pendingSaveIDs: pendingSaveIDs,
                pendingDeleteIDs: pendingDeleteIDs,
                pendingAssetUploadIDs: pendingAssetUploadIDs,
                pendingAssetDeleteIDs: pendingAssetDeleteIDs
            )
        }
    }

    public func markAssetUploaded(id: UUID) {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            guard pendingAssetUploadIDs.remove(id) != nil else { return }
            persistIndexLocked()
        }
    }

    public func markAssetDeleted(id: UUID) {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            guard pendingAssetDeleteIDs.remove(id) != nil else { return }
            persistIndexLocked()
        }
    }

    public func markRecordSaved(id: UUID, systemFields: Data?, savedUpdatedAt: Date?) {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            guard let current = items.first(where: { $0.id == id }) else {
                if pendingSaveIDs.remove(id) != nil {
                    persistIndexLocked()
                }
                return
            }
            if let systemFields {
                try? systemFields.write(to: metaURL(for: id), options: .atomic)
            }
            if let savedUpdatedAt, current.updatedAt > savedUpdatedAt {
                // 上传期间本地又发生了新修改（例如切换置顶），保留待保存标记继续补传。
                return
            }
            if pendingSaveIDs.remove(id) != nil {
                persistIndexLocked()
            }
        }
    }

    public func markRecordDeleted(id: UUID) {
        withStoreLock {
            _ = reloadFromDiskIfChangedLocked()
            guard pendingDeleteIDs.remove(id) != nil else { return }
            persistIndexLocked()
        }
    }

    // MARK: - CKSyncEngine 状态持久化

    public func loadSyncEngineStateData() -> Data? {
        try? Data(contentsOf: syncStateURL)
    }

    public func saveSyncEngineStateData(_ data: Data) {
        try? data.write(to: syncStateURL, options: .atomic)
    }

    // MARK: - 内部辅助

    private func withStoreLock<T>(_ body: () throws -> T) rethrows -> T {
        try Self.withFileLock(at: lockURL, body)
    }

    private static func withFileLock<T>(at lockURL: URL, _ body: () throws -> T) rethrows -> T {
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            return try body()
        }
        var locked = false
        while true {
            if flock(fd, LOCK_EX) == 0 {
                locked = true
                break
            }
            if errno != EINTR {
                break
            }
        }
        defer {
            if locked {
                _ = flock(fd, LOCK_UN)
            }
            _ = close(fd)
        }
        return try body()
    }

    private func reloadFromDiskIfChangedLocked() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: indexURL.path),
              let modDate = attrs[.modificationDate] as? Date
        else { return false }
        let fileNumber = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value
        if lastLoadedModDate == modDate,
           lastLoadedFileNumber == fileNumber,
           lastLoadedFileSize == fileSize
        {
            return false
        }
        guard let loaded = Self.readIndex(from: indexURL) else { return false }
        items = Self.sorted(loaded.index.items)
        lastSyncedAt = loaded.index.lastSyncedAt
        pendingSaveIDs = loaded.index.pendingSaveIDs
        pendingDeleteIDs = loaded.index.pendingDeleteIDs
        pendingAssetUploadIDs = loaded.index.pendingAssetUploadIDs
        pendingAssetDeleteIDs = loaded.index.pendingAssetDeleteIDs
        lastLoadedModDate = loaded.modDate
        lastLoadedFileNumber = loaded.fileNumber
        lastLoadedFileSize = loaded.fileSize
        return true
    }

    private func recordLocalDeletionLocked(_ item: ClipboardItem) {
        pendingSaveIDs.remove(item.id)
        pendingAssetUploadIDs.remove(item.id)
        pendingDeleteIDs.insert(item.id)
        if item.kind == .image {
            pendingAssetDeleteIDs.insert(item.id)
        }
    }

    private func enforceLimitsLocked() -> [ClipboardItem] {
        var evicted: [ClipboardItem] = []

        func trim(kind: ClipboardKind, maxCount: Int) {
            let unpinned = items
                .filter { $0.kind == kind && !$0.isPinned }
                .sorted { $0.createdAt > $1.createdAt }
            guard unpinned.count > maxCount else { return }
            evicted.append(contentsOf: unpinned.dropFirst(maxCount))
        }

        trim(kind: .text, maxCount: limits.maxTextItems)
        trim(kind: .image, maxCount: limits.maxImageItems)

        if !evicted.isEmpty {
            let evictedSet = Set(evicted.map(\.id))
            items.removeAll { evictedSet.contains($0.id) }
            for item in evicted {
                removeLocalImageFiles(for: item.id)
                recordLocalDeletionLocked(item)
            }
        }
        return evicted
    }

    private func removeLocalImageFiles(for id: UUID) {
        let fm = FileManager.default
        try? fm.removeItem(at: thumbnailURL(for: id))
        try? fm.removeItem(at: assetURL(for: id))
        try? fm.removeItem(at: metaURL(for: id))
    }

    private func persistIndexLocked() {
        let payload = DiskIndex(
            items: items,
            lastSyncedAt: lastSyncedAt,
            pendingSaveIDs: pendingSaveIDs,
            pendingDeleteIDs: pendingDeleteIDs,
            pendingAssetUploadIDs: pendingAssetUploadIDs,
            pendingAssetDeleteIDs: pendingAssetDeleteIDs
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: indexURL, options: .atomic)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: indexURL.path),
           let modDate = attrs[.modificationDate] as? Date
        {
            lastLoadedModDate = modDate
            lastLoadedFileNumber = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
            lastLoadedFileSize = (attrs[.size] as? NSNumber)?.uint64Value
        }
    }

    private static func readIndex(from url: URL) -> (index: DiskIndex, modDate: Date?, fileNumber: UInt64?, fileSize: UInt64?)? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let index = try? decoder.decode(DiskIndex.self, from: data) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modDate = attrs?[.modificationDate] as? Date
        let fileNumber = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value
        let fileSize = (attrs?[.size] as? NSNumber)?.uint64Value
        return (index, modDate, fileNumber, fileSize)
    }

    private static func sorted(_ list: [ClipboardItem]) -> [ClipboardItem] {
        list.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned && !rhs.isPinned
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func truncateUTF8(_ string: String, maxBytes: Int) -> String {
        guard string.utf8.count > maxBytes else { return string }
        var byteCount = 0
        var endIndex = string.startIndex
        for idx in string.indices {
            let next = string.index(after: idx)
            let charBytes = string[idx..<next].utf8.count
            if byteCount + charBytes > maxBytes { break }
            byteCount += charBytes
            endIndex = next
        }
        return String(string[..<endIndex])
    }
}
