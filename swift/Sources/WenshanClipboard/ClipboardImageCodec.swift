import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 使用 ImageIO 流式下采样和压缩剪贴板图片，避免在 iOS 键盘扩展里整张解码触发 jetsam。
public struct PreparedClipboardImage: Sendable {
    public let fullData: Data
    public let thumbnailData: Data
    public let width: Int
    public let height: Int
    public let contentHash: String
}

public enum ClipboardImageCodec {
    /// 将任意剪贴板图片数据规范化为「受限原图 + 小缩略图」。
    /// 优先 HEIC，若系统编码器不可用则回退 JPEG。
    public static func prepare(
        from rawData: Data,
        maxFullDimension: Int = ClipboardDefaults.maxFullImageDimension,
        maxThumbnailDimension: Int = ClipboardDefaults.maxThumbnailDimension,
        maxFullBytes: Int = ClipboardDefaults.maxFullImageBytes
    ) -> PreparedClipboardImage? {
        guard !rawData.isEmpty else { return nil }
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else { return nil }

        guard let fullCG = makeThumbnail(from: source, maxPixelSize: maxFullDimension) else {
            return nil
        }
        let thumbCG = makeThumbnail(from: source, maxPixelSize: maxThumbnailDimension) ?? fullCG

        guard let fullData = encodeWithinLimit(fullCG, maxBytes: maxFullBytes),
              let thumbData = encode(thumbCG, quality: 0.72)
        else { return nil }

        return PreparedClipboardImage(
            fullData: fullData,
            thumbnailData: thumbData,
            width: fullCG.width,
            height: fullCG.height,
            contentHash: ClipboardItem.sha256Hex(fullData)
        )
    }

    private static func makeThumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encodeWithinLimit(_ image: CGImage, maxBytes: Int) -> Data? {
        for quality in [0.82, 0.68, 0.52, 0.38] {
            if let data = encode(image, quality: quality), data.count <= maxBytes {
                return data
            }
        }
        return encode(image, quality: 0.3)
    }

    private static func encode(_ image: CGImage, quality: Double) -> Data? {
        for utType in [UTType.heic, UTType.jpeg] {
            let buffer = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                buffer, utType.identifier as CFString, 1, nil
            ) else {
                continue
            }
            let props: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality,
            ]
            CGImageDestinationAddImage(destination, image, props as CFDictionary)
            if CGImageDestinationFinalize(destination), buffer.length > 0 {
                return buffer as Data
            }
        }
        return nil
    }
}
