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

/// 跨端共享的轻量本地剪贴板仓库（index.json + thumbs/ + assets/）。
/// 使用 actor 保证读写串行；iOS 宿主与键盘扩展共享 App Group 目录时通过 reloadFromDisk 对齐。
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
    }

    public let directoryURL: URL
    private let limits: Limits
    private let indexURL: URL
    private let thumbsDirectoryURL: URL
    private let assetsDirectoryURL: URL
    private let metaDirectoryURL: URL
    private let syncStateURL: URL

    private var items: [ClipboardItem] = []
    private var lastSyncedAt: Date?
    private var lastLoadedModDate: Date?
    private var lastLoadedFileNumber: UInt64?
    private var recentSelfWrites: [String: Date] = [:]

    public init(
        directoryURL: URL,
        syncStateFilename: String = "sync_state.bin",
        limits: Limits = Limits()
    ) {
        self.directoryURL = directoryURL
        self.limits = limits
        self.indexURL = directoryURL.appendingPathComponent("index.json")
        self.thumbsDirectoryURL = directoryURL.appendingPathComponent("thumbs", isDirectory: true)
        self.assetsDirectoryURL = directoryURL.appendingPathComponent("assets", isDirectory: true)
        self.metaDirectoryURL = directoryURL.appendingPathComponent("meta", isDirectory: true)
        self.syncStateURL = directoryURL.appendingPathComponent(syncStateFilename)

        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbsDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: assetsDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: metaDirectoryURL, withIntermediateDirectories: true)

        if let loaded = Self.readIndex(from: indexURL) {
            self.items = Self.sorted(loaded.index.items)
            self.lastSyncedAt = loaded.index.lastSyncedAt
            self.lastLoadedModDate = loaded.modDate
            self.lastLoadedFileNumber = loaded.fileNumber
        }
    }

    // MARK: - 读取

    public func allItems() -> [ClipboardItem] {
        items
    }

    public func item(for id: UUID) -> ClipboardItem? {
        items.first { $0.id == id }
    }

    public func lastSyncDate() -> Date? {
        lastSyncedAt
    }

    public func reloadFromDiskIfChanged() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: indexURL.path),
              let modDate = attrs[.modificationDate] as? Date
        else { return false }
        let fileNumber = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        if let prevDate = lastLoadedModDate, modDate <= prevDate,
           let prevFile = lastLoadedFileNumber, prevFile == fileNumber
        {
            return false
        }
        guard let loaded = Self.readIndex(from: indexURL) else { return false }
        items = Self.sorted(loaded.index.items)
        lastSyncedAt = loaded.index.lastSyncedAt
        lastLoadedModDate = loaded.modDate
        lastLoadedFileNumber = loaded.fileNumber
        return true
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
        _ = reloadFromDiskIfChanged()
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ClipboardMutationResult()
        }
        let normalized = Self.truncateUTF8(rawText, maxBytes: limits.maxTextBytes)
        let hash = ClipboardItem.sha256Hex(normalized)

        if isSuppressedSelfWrite(contentHash: hash, now: now) {
            return ClipboardMutationResult()
        }

        if let existingIdx = items.firstIndex(where: { $0.kind == .text && $0.contentHash == hash }) {
            var existing = items[existingIdx]
            existing.createdAt = now
            existing.updatedAt = now
            existing.sourceDevice = sourceDevice
            if let sourceApp { existing.sourceApp = sourceApp }
            items[existingIdx] = existing
            items = Self.sorted(items)
            persistIndex()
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
        let evicted = enforceLimits()
        items = Self.sorted(items)
        persistIndex()
        return ClipboardMutationResult(upserted: item, evictedIDs: evicted)
    }

    public func addPreparedImage(
        _ prepared: PreparedClipboardImage,
        sourceDevice: String,
        sourceApp: String? = nil,
        now: Date = Date()
    ) -> ClipboardMutationResult {
        _ = reloadFromDiskIfChanged()
        if isSuppressedSelfWrite(contentHash: prepared.contentHash, now: now) {
            return ClipboardMutationResult()
        }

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
            items = Self.sorted(items)
            persistIndex()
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
        let evicted = enforceLimits()
        items = Self.sorted(items)
        persistIndex()
        return ClipboardMutationResult(upserted: item, evictedIDs: evicted, isNewImageAsset: true)
    }

    public func togglePin(id: UUID, now: Date = Date()) -> ClipboardItem? {
        _ = reloadFromDiskIfChanged()
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return nil }
        items[idx].isPinned.toggle()
        items[idx].updatedAt = now
        let updated = items[idx]
        items = Self.sorted(items)
        persistIndex()
        return updated
    }

    public func delete(id: UUID) -> Bool {
        _ = reloadFromDiskIfChanged()
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        items.remove(at: idx)
        removeLocalImageFiles(for: id)
        persistIndex()
        return true
    }

    public func clearAll(keepPinned: Bool = false) -> [UUID] {
        _ = reloadFromDiskIfChanged()
        let toRemove = items.filter { !(keepPinned && $0.isPinned) }.map(\.id)
        guard !toRemove.isEmpty else { return [] }
        let removedSet = Set(toRemove)
        items.removeAll { removedSet.contains($0.id) }
        for id in toRemove {
            removeLocalImageFiles(for: id)
        }
        persistIndex()
        return toRemove
    }

    // MARK: - 远端合并

    /// 合并来自 CloudKit 的记录变更。返回需要顺带删除的重复本地记录 ID（若有通用剪贴板双份）。
    public func applyRemoteUpsert(_ remote: ClipboardItem, thumbnailData: Data?) -> [UUID] {
        _ = reloadFromDiskIfChanged()
        if let thumb = thumbnailData, !thumb.isEmpty {
            try? thumb.write(to: thumbnailURL(for: remote.id), options: .atomic)
        }

        // 1. 同 ID 合并：按 updatedAt 决定谁胜出。
        if let idx = items.firstIndex(where: { $0.id == remote.id }) {
            if remote.updatedAt >= items[idx].updatedAt {
                items[idx] = remote
            }
            items = Self.sorted(items)
            persistIndex()
            return []
        }

        // 2. 不同 ID 但同内容 hash（如苹果通用剪贴板导致两端各自采集了一份）：
        // 保留时间戳较新的一条，并把被取代的本地旧 ID 返回给同步层做远端清理。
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
                supersededIDs.append(local.id)
            } else {
                items[dupIdx].isPinned = mergedPinned
                supersededIDs.append(remote.id)
                removeLocalImageFiles(for: remote.id)
            }
            items = Self.sorted(items)
            persistIndex()
            return supersededIDs
        }

        items.append(remote)
        let evicted = enforceLimits()
        items = Self.sorted(items)
        persistIndex()
        return evicted
    }

    public func applyRemoteDelete(id: UUID) -> Bool {
        delete(id: id)
    }

    public func markSynced(at date: Date = Date()) {
        _ = reloadFromDiskIfChanged()
        lastSyncedAt = date
        persistIndex()
    }

    // MARK: - CKSyncEngine 状态持久化

    public func loadSyncEngineStateData() -> Data? {
        try? Data(contentsOf: syncStateURL)
    }

    public func saveSyncEngineStateData(_ data: Data) {
        try? data.write(to: syncStateURL, options: .atomic)
    }

    // MARK: - 内部辅助

    private func enforceLimits() -> [UUID] {
        var evicted: [UUID] = []

        func trim(kind: ClipboardKind, maxCount: Int) {
            let unpinned = items
                .filter { $0.kind == kind && !$0.isPinned }
                .sorted { $0.createdAt > $1.createdAt }
            guard unpinned.count > maxCount else { return }
            let overflow = unpinned.dropFirst(maxCount)
            for item in overflow {
                evicted.append(item.id)
            }
        }

        trim(kind: .text, maxCount: limits.maxTextItems)
        trim(kind: .image, maxCount: limits.maxImageItems)

        if !evicted.isEmpty {
            let evictedSet = Set(evicted)
            items.removeAll { evictedSet.contains($0.id) }
            for id in evicted {
                removeLocalImageFiles(for: id)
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

    private func persistIndex() {
        let payload = DiskIndex(items: items, lastSyncedAt: lastSyncedAt)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: indexURL, options: .atomic)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: indexURL.path),
           let modDate = attrs[.modificationDate] as? Date
        {
            lastLoadedModDate = modDate
            lastLoadedFileNumber = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        }
    }

    private static func readIndex(from url: URL) -> (index: DiskIndex, modDate: Date?, fileNumber: UInt64?)? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let index = try? decoder.decode(DiskIndex.self, from: data) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modDate = attrs?[.modificationDate] as? Date
        let fileNumber = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value
        return (index, modDate, fileNumber)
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
