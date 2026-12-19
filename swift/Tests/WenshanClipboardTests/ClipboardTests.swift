import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import WenshanClipboard

final class ClipboardTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WenshanClipboardTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testTextDedupPromotionAndSelfWriteSuppression() async {
        let store = ClipboardStore(directoryURL: tempDir)
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = t0.addingTimeInterval(1)
        let t2 = t0.addingTimeInterval(2)

        let first = await store.addText("第一条", sourceDevice: "Mac", now: t0)
        let second = await store.addText("第二条", sourceDevice: "Mac", now: t1)
        XCTAssertNotNil(first.upserted)
        XCTAssertNotNil(second.upserted)

        // 空白内容不记录。
        let blank = await store.addText("   \n\t ", sourceDevice: "Mac", now: t2)
        XCTAssertNil(blank.upserted)

        // 再次复制相同内容应复用原 ID 并提到最前。
        let promoted = await store.addText("第一条", sourceDevice: "iPhone", now: t2)
        XCTAssertEqual(promoted.upserted?.id, first.upserted?.id)
        let all = await store.allItems()
        XCTAssertEqual(all.map(\.text), ["第一条", "第二条"])
        XCTAssertEqual(all.first?.sourceDevice, "iPhone")

        // 本机主动写回系统剪贴板后，在抑制窗口内再次捕获应被忽略。
        await store.markSelfWrite(contentHash: all[0].contentHash, now: t2)
        let echoed = await store.addText("第一条", sourceDevice: "Mac", now: t2.addingTimeInterval(1))
        XCTAssertNil(echoed.upserted)

        // 超过抑制窗口后恢复正常捕获。
        let afterWindow = await store.addText("第一条", sourceDevice: "Mac", now: t2.addingTimeInterval(10))
        XCTAssertNotNil(afterWindow.upserted)
    }

    func testEvictionPreservesPinnedItemsAndDeletesFiles() async {
        let limits = ClipboardStore.Limits(maxTextItems: 2, maxImageItems: 1)
        let store = ClipboardStore(directoryURL: tempDir, limits: limits)
        let t0 = Date(timeIntervalSince1970: 2_000)

        let a = await store.addText("A", sourceDevice: "Mac", now: t0).upserted!
        _ = await store.togglePin(id: a.id, now: t0.addingTimeInterval(0.5))
        let b = await store.addText("B", sourceDevice: "Mac", now: t0.addingTimeInterval(1)).upserted!
        let c = await store.addText("C", sourceDevice: "Mac", now: t0.addingTimeInterval(2)).upserted!
        let d = await store.addText("D", sourceDevice: "Mac", now: t0.addingTimeInterval(3))

        // B 是最旧的非置顶文本，应被淘汰；置顶的 A 必须保留。
        XCTAssertEqual(d.evictedIDs, [b.id])
        let texts = await store.allItems().map(\.text)
        XCTAssertEqual(texts, ["A", "D", "C"])
        XCTAssertEqual(c.text, "C")

        // 图片超出上限时，旧图片本地缩略图和原图缓存一并删除。
        let img1 = makeTestPNG(width: 64, height: 64, red: 255, green: 0, blue: 0)
        let img2 = makeTestPNG(width: 64, height: 64, red: 0, green: 255, blue: 0)
        let prep1 = try! XCTUnwrap(ClipboardImageCodec.prepare(from: img1))
        let prep2 = try! XCTUnwrap(ClipboardImageCodec.prepare(from: img2))

        let saved1 = await store.addPreparedImage(prep1, sourceDevice: "Mac", now: t0.addingTimeInterval(4)).upserted!
        let thumb1 = await store.thumbnailURL(for: saved1.id)
        let asset1 = await store.assetURL(for: saved1.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumb1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: asset1.path))

        let saved2 = await store.addPreparedImage(prep2, sourceDevice: "Mac", now: t0.addingTimeInterval(5))
        XCTAssertEqual(saved2.evictedIDs, [saved1.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: thumb1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: asset1.path))
    }

    func testRemoteMergeDeduplicatesUniversalClipboardDoubleCapture() async {
        let store = ClipboardStore(directoryURL: tempDir)
        let t0 = Date(timeIntervalSince1970: 3_000)

        let png = makeTestPNG(width: 120, height: 80, red: 20, green: 120, blue: 220)
        let prepared = try! XCTUnwrap(ClipboardImageCodec.prepare(from: png))

        // 本地先记录了一份图片。
        let local = await store.addPreparedImage(prepared, sourceDevice: "iPhone", now: t0).upserted!

        // 远端传来了不同 UUID 但同 contentHash、且时间戳更新的记录（常见于通用剪贴板双采集）。
        let remote = ClipboardItem(
            id: UUID(),
            kind: .image,
            contentHash: prepared.contentHash,
            imageWidth: prepared.width,
            imageHeight: prepared.height,
            imageByteSize: prepared.fullData.count,
            createdAt: t0.addingTimeInterval(2),
            updatedAt: t0.addingTimeInterval(2),
            sourceDevice: "MacBook",
            isPinned: true
        )
        let superseded = await store.applyRemoteUpsert(remote, thumbnailData: prepared.thumbnailData)
        XCTAssertEqual(superseded, [local.id])

        let all = await store.allItems()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].id, remote.id)
        XCTAssertTrue(all[0].isPinned)
        // 本地原有原图缓存应迁移到远端 ID 下，避免重复下载。
        let migratedFull = await store.fullImageData(for: remote.id)
        XCTAssertEqual(migratedFull, prepared.fullData)
    }

    func testCrossProcessReloadFromDisk() async {
        let writer = ClipboardStore(directoryURL: tempDir, syncStateFilename: "sync_host.bin")
        let reader = ClipboardStore(directoryURL: tempDir, syncStateFilename: "sync_keyboard.bin")

        _ = await writer.addText("跨进程写入", sourceDevice: "iPhone")
        let reloaded = await reader.reloadFromDiskIfChanged()
        XCTAssertTrue(reloaded)
        let items = await reader.allItems()
        XCTAssertEqual(items.map(\.text), ["跨进程写入"])

        // 另一进程直接写入新条目时，应先合并磁盘最新数据，不覆盖前一条。
        let tLater = Date().addingTimeInterval(1)
        _ = await writer.addText("宿主新增", sourceDevice: "iPhone", now: tLater)
        _ = await reader.addText("键盘新增", sourceDevice: "iPhone", now: tLater.addingTimeInterval(1))
        let merged = await reader.allItems().map(\.text)
        XCTAssertEqual(merged, ["键盘新增", "宿主新增", "跨进程写入"])

        // 另一进程后台写入新记录后，本进程 markSynced 必须先从磁盘合并，不能拿旧内存覆盖写丢。
        let tNewest = tLater.addingTimeInterval(2)
        _ = await writer.addText("后台静默推送新增", sourceDevice: "Mac", now: tNewest)
        await reader.markSynced(at: tNewest)
        let afterMark = await reader.allItems().map(\.text)
        XCTAssertEqual(afterMark, ["后台静默推送新增", "键盘新增", "宿主新增", "跨进程写入"])
        let reloadedByWriter = await writer.reloadFromDiskIfChanged()
        XCTAssertTrue(reloadedByWriter)
        let writerView = await writer.allItems().map(\.text)
        XCTAssertEqual(writerView, ["后台静默推送新增", "键盘新增", "宿主新增", "跨进程写入"])
    }

    func testImageCodecDownsamplesWithinBounds() throws {
        let bigPNG = makeTestPNG(width: 600, height: 300, red: 80, green: 160, blue: 240)
        let prepared = try XCTUnwrap(
            ClipboardImageCodec.prepare(from: bigPNG, maxFullDimension: 300, maxThumbnailDimension: 120)
        )
        XCTAssertLessThanOrEqual(max(prepared.width, prepared.height), 300)
        XCTAssertFalse(prepared.fullData.isEmpty)
        XCTAssertFalse(prepared.thumbnailData.isEmpty)
        XCTAssertLessThanOrEqual(prepared.thumbnailData.count, prepared.fullData.count)
    }

    func testImageRecordEnvelopeRoundTrip() throws {
        let thumb = Data([0x01, 0x02, 0xAB, 0xCD, 0xFF])
        let encoded = try XCTUnwrap(
            ClipboardSyncEngine.encodeImageEnvelope(
                width: 1280,
                height: 720,
                byteSize: 45_678,
                thumbnailData: thumb
            )
        )
        let decoded = try XCTUnwrap(ClipboardSyncEngine.decodeImageEnvelope(from: encoded))
        XCTAssertEqual(decoded.envelope.width, 1280)
        XCTAssertEqual(decoded.envelope.height, 720)
        XCTAssertEqual(decoded.envelope.byteSize, 45_678)
        XCTAssertEqual(decoded.thumbnailData, thumb)
    }

    func testManagerGracefullyDegradesWithoutCloudKitEntitlement() async {
        let manager = ClipboardManager(directoryURL: tempDir, role: "test", deviceName: "TestMac")
        await manager.startSync(allowed: true)
        let captured = await manager.captureText("离线也能保存")
        XCTAssertNotNil(captured)
        let snap = await manager.snapshot()
        XCTAssertEqual(snap.items.map(\.text), ["离线也能保存"])
        if case .unavailable = snap.status {
            // 预期：无 CloudKit 权限时降级为本地模式，绝不崩溃。
        } else {
            XCTFail("期望无签名测试进程降级为 .unavailable，实际为 \(snap.status)")
        }
    }

    func testOfflineDeleteAndEditOutboxSurvivesRestartAndBlocksResurrection() async {
        let t0 = Date(timeIntervalSince1970: 5_000)
        let store1 = ClipboardStore(directoryURL: tempDir)

        let textItem = await store1.addText("已同步文字", sourceDevice: "Mac", now: t0).upserted!
        let png = makeTestPNG(width: 40, height: 40, red: 200, green: 50, blue: 50)
        let prep = try! XCTUnwrap(ClipboardImageCodec.prepare(from: png))
        let imgItem = await store1.addPreparedImage(prep, sourceDevice: "Mac", now: t0.addingTimeInterval(1)).upserted!

        // 模拟两者均已完成首次同步（已落盘 systemFields）。
        await store1.markAssetUploaded(id: imgItem.id)
        await store1.markRecordSaved(id: textItem.id, systemFields: Data("meta-text".utf8), savedUpdatedAt: t0)
        await store1.markRecordSaved(id: imgItem.id, systemFields: Data("meta-img".utf8), savedUpdatedAt: t0.addingTimeInterval(1))
        let cleanOutbox = await store1.pendingSyncOutbox()
        XCTAssertTrue(cleanOutbox.isEmpty)

        // 离线期间：修改置顶 + 删除图片。
        let tPin = t0.addingTimeInterval(2)
        _ = await store1.togglePin(id: textItem.id, now: tPin)
        let deleted = await store1.delete(id: imgItem.id)
        XCTAssertTrue(deleted)

        // 重启重新打开仓库，离线待同步队列必须持久化保留。
        let store2 = ClipboardStore(directoryURL: tempDir)
        let outbox = await store2.pendingSyncOutbox()
        XCTAssertEqual(outbox.pendingSaveIDs, [textItem.id])
        XCTAssertEqual(outbox.pendingDeleteIDs, [imgItem.id])
        XCTAssertEqual(outbox.pendingAssetDeleteIDs, [imgItem.id])
        XCTAssertTrue(outbox.pendingAssetUploadIDs.isEmpty)

        // 若删除尚未发往云端前，冷启动拉回旧远端记录，必须被待删队列拦截，不能复活。
        _ = await store2.applyRemoteUpsert(imgItem, thumbnailData: prep.thumbnailData)
        let itemsAfterRemote = await store2.allItems()
        XCTAssertFalse(itemsAfterRemote.contains(where: { $0.id == imgItem.id }))

        // 若保存回调返回的是旧时间戳（上传期间本地又改过一次），不得提前清除 pendingSaveIDs。
        await store2.markRecordSaved(id: textItem.id, systemFields: Data("meta-text-v2".utf8), savedUpdatedAt: t0)
        let outboxAfterStaleSave = await store2.pendingSyncOutbox()
        XCTAssertEqual(outboxAfterStaleSave.pendingSaveIDs, [textItem.id])

        // 匹配最新时间戳后才清除待保存；确认删除后清除待删与待删原图。
        await store2.markRecordSaved(id: textItem.id, systemFields: Data("meta-text-v3".utf8), savedUpdatedAt: tPin)
        await store2.markRecordDeleted(id: imgItem.id)
        await store2.markAssetDeleted(id: imgItem.id)
        let finalOutbox = await store2.pendingSyncOutbox()
        XCTAssertTrue(finalOutbox.isEmpty)
    }

    func testRemoteImageEvictionAndDedupQueueCloudAssetDeletion() async {
        let limits = ClipboardStore.Limits(maxTextItems: 10, maxImageItems: 1)
        let store = ClipboardStore(directoryURL: tempDir, limits: limits)
        let t0 = Date(timeIntervalSince1970: 6_000)

        let png1 = makeTestPNG(width: 48, height: 48, red: 10, green: 20, blue: 240)
        let png2 = makeTestPNG(width: 48, height: 48, red: 240, green: 200, blue: 10)
        let prep1 = try! XCTUnwrap(ClipboardImageCodec.prepare(from: png1))
        let prep2 = try! XCTUnwrap(ClipboardImageCodec.prepare(from: png2))

        // 本地先有一张已同步图片 localImg。
        let localImg = await store.addPreparedImage(prep1, sourceDevice: "Mac", now: t0).upserted!
        await store.markAssetUploaded(id: localImg.id)
        await store.markRecordSaved(id: localImg.id, systemFields: Data("m1".utf8), savedUpdatedAt: t0)

        // 远端合入一张新图片，触发 maxImageItems=1 淘汰 localImg：必须同时排队删记录和原图资产。
        let remoteNew = ClipboardItem(
            id: UUID(),
            kind: .image,
            contentHash: prep2.contentHash,
            imageWidth: prep2.width,
            imageHeight: prep2.height,
            imageByteSize: prep2.fullData.count,
            createdAt: t0.addingTimeInterval(2),
            updatedAt: t0.addingTimeInterval(2),
            sourceDevice: "iPhone"
        )
        let evicted = await store.applyRemoteUpsert(remoteNew, thumbnailData: prep2.thumbnailData)
        XCTAssertEqual(evicted, [localImg.id])
        await store.saveRecordSystemFields(Data("m2".utf8), for: remoteNew.id)

        let outboxAfterEvict = await store.pendingSyncOutbox()
        XCTAssertTrue(outboxAfterEvict.pendingDeleteIDs.contains(localImg.id))
        XCTAssertTrue(outboxAfterEvict.pendingAssetDeleteIDs.contains(localImg.id))
        XCTAssertFalse(outboxAfterEvict.pendingAssetUploadIDs.contains(remoteNew.id))

        // 收到远端删除事件应移除本地条目且不回写 pendingDeleteIDs。
        let removedByRemote = await store.applyRemoteDelete(id: remoteNew.id)
        XCTAssertTrue(removedByRemote)
        let outboxAfterRemoteDel = await store.pendingSyncOutbox()
        XCTAssertFalse(outboxAfterRemoteDel.pendingDeleteIDs.contains(remoteNew.id))
        XCTAssertFalse(outboxAfterRemoteDel.pendingAssetDeleteIDs.contains(remoteNew.id))
    }

    func testLegacyIndexWithoutOutboxFieldsDecodesAndSchedulesUnsyncedItems() async throws {
        let legacyItem = ClipboardItem(
            kind: .text,
            contentHash: ClipboardItem.sha256Hex("旧版本条目"),
            text: "旧版本条目",
            createdAt: Date(timeIntervalSince1970: 7_000),
            updatedAt: Date(timeIntervalSince1970: 7_000),
            sourceDevice: "Mac"
        )
        struct LegacyDiskIndex: Encodable {
            let version: Int
            let items: [ClipboardItem]
            let lastSyncedAt: Date?
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(LegacyDiskIndex(version: 1, items: [legacyItem], lastSyncedAt: nil))
        try data.write(to: tempDir.appendingPathComponent("index.json"), options: .atomic)

        let store = ClipboardStore(directoryURL: tempDir)
        let items = await store.allItems()
        XCTAssertEqual(items.map(\.id), [legacyItem.id])

        // 缺少 .ckmeta 的旧条目应自动进入待同步队列。
        let outbox = await store.pendingSyncOutbox()
        XCTAssertEqual(outbox.pendingSaveIDs, [legacyItem.id])
        XCTAssertTrue(outbox.pendingDeleteIDs.isEmpty)
    }

    func testConcurrentMultiInstanceWritesDoNotLoseUpdates() async {
        let storeA = ClipboardStore(directoryURL: tempDir, syncStateFilename: "sync_a.bin")
        let storeB = ClipboardStore(directoryURL: tempDir, syncStateFilename: "sync_b.bin")
        let baseTime = Date(timeIntervalSince1970: 8_000)
        let perWriter = 25

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<perWriter {
                group.addTask {
                    _ = await storeA.addText(
                        "A-\(i)",
                        sourceDevice: "iOS-Host",
                        now: baseTime.addingTimeInterval(TimeInterval(i))
                    )
                }
                group.addTask {
                    _ = await storeB.addText(
                        "B-\(i)",
                        sourceDevice: "iOS-Keyboard",
                        now: baseTime.addingTimeInterval(TimeInterval(i + perWriter))
                    )
                }
            }
        }

        let verifier = ClipboardStore(directoryURL: tempDir, syncStateFilename: "sync_verify.bin")
        let allTexts = Set(await verifier.allItems().compactMap(\.text))
        XCTAssertEqual(allTexts.count, perWriter * 2)
        for i in 0..<perWriter {
            XCTAssertTrue(allTexts.contains("A-\(i)"), "缺少 A-\(i)")
            XCTAssertTrue(allTexts.contains("B-\(i)"), "缺少 B-\(i)")
        }
    }

    private func makeTestPNG(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> Data {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                pixels[i] = red
                pixels[i + 1] = green
                pixels[i + 2] = blue
                pixels[i + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
