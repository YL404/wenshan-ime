import CryptoKit
import Foundation

/// 跨端剪贴板条目的内容类型。
public enum ClipboardKind: String, Codable, Sendable {
    case text
    case image
}

/// 单条跨端剪贴板历史记录（纯元数据，原图与缩略图按 ID 落盘在本地缓存目录）。
public struct ClipboardItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: ClipboardKind
    public let contentHash: String
    public var text: String?
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var imageByteSize: Int?
    public var createdAt: Date
    public var updatedAt: Date
    public var sourceDevice: String
    public var sourceApp: String?
    public var isPinned: Bool

    public init(
        id: UUID = UUID(),
        kind: ClipboardKind,
        contentHash: String,
        text: String? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        imageByteSize: Int? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        sourceDevice: String,
        sourceApp: String? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.contentHash = contentHash
        self.text = text
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageByteSize = imageByteSize
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sourceDevice = sourceDevice
        self.sourceApp = sourceApp
        self.isPinned = isPinned
    }

    /// 供列表单行或两行展示的压缩预览文本。
    public var previewText: String {
        switch kind {
        case .text:
            let raw = (text ?? "")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.count <= 160 { return raw }
            return String(raw.prefix(160)) + "…"
        case .image:
            if let w = imageWidth, let h = imageHeight {
                return "图片 \(w)×\(h)"
            }
            return "图片"
        }
    }

    /// 简洁的来源摘要（图片分辨率已在 previewText 展示，此处不重复）。
    public var metadataSummary: String {
        var parts: [String] = []
        if !sourceDevice.isEmpty { parts.append(sourceDevice) }
        if let app = sourceApp, !app.isEmpty { parts.append(app) }
        return parts.joined(separator: " · ")
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }
}

/// 同步引擎对外暴露的当前状态。
public enum ClipboardSyncStatus: Equatable, Sendable {
    case idle
    case syncing
    case synced(Date)
    case unavailable(String)
    case error(String)

    public var label: String {
        switch self {
        case .idle:
            return "iCloud 同步就绪"
        case .syncing:
            return "正在同步…"
        case .synced(let date):
            if abs(Date().timeIntervalSince(date)) < 45 {
                return "已同步 · 刚刚"
            }
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = Locale(identifier: "zh_Hans")
            formatter.unitsStyle = .short
            return "已同步 · \(formatter.localizedString(for: date, relativeTo: Date()))"
        case .unavailable(let reason):
            return reason
        case .error(let message):
            return "同步异常：\(message)"
        }
    }
}

/// 统一配置常量，macOS 与 iOS 共用。
public enum ClipboardDefaults {
    public static let fallbackCloudKitContainerIdentifier = "iCloud.im.wenshan.ios"

    /// 优先从当前 Bundle 的 Info.plist (`WenshanCloudKitContainerID`) 读取，
    /// 便于开源用户通过 `signing.local.env` 自定义自己的 iCloud 容器而无需改源码。
    public static var cloudKitContainerIdentifier: String {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "WenshanCloudKitContainerID") as? String,
           !raw.isEmpty, !raw.contains("$(")
        {
            return raw
        }
        return fallbackCloudKitContainerIdentifier
    }

    public static let maxTextItems = 100
    public static let maxImageItems = 20
    public static let maxTextBytes = 64 * 1024
    public static let maxFullImageDimension = 2048
    public static let maxThumbnailDimension = 240
    public static let maxFullImageBytes = 4 * 1024 * 1024
    public static let selfWriteSuppressionSeconds: TimeInterval = 5.0
}
