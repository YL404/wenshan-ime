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
