import Foundation

/// 键区坐标里的一个点。规则层不依赖 UIKit，平台壳把 CGPoint 转成它。
public struct KeyPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// 字母键在键区坐标里的矩形，供纠错按落点加权。
public struct KeyFrame: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var centerX: Double { x + width / 2 }
    public var centerY: Double { y + height / 2 }
}

/// 轻量本地 26 键盲打热区校准：用指数滑动平均记录每个字母相对键心的归一化偏移，
/// 只存在本机，受严格边界钳制（水平 ±20%、垂直 ±14%），避免键帽中心漂移失真。
public final class TouchCalibration {
    public struct KeyOffset: Codable, Equatable, Sendable {
        public var count: Int
        /// 相对键宽的水平偏移，范围 [-maxHorizontalShift, maxHorizontalShift]。
        public var dx: Double
        /// 相对键高的垂直偏移，范围 [-maxVerticalShift, maxVerticalShift]。
        public var dy: Double

        public init(count: Int = 0, dx: Double = 0, dy: Double = 0) {
            self.count = count
            self.dx = dx
            self.dy = dy
        }
    }

    private struct Snapshot: Codable {
        var perKey: [String: KeyOffset]
    }

    public static let maxHorizontalShift: Double = 0.20
    public static let maxVerticalShift: Double = 0.14
    public static let warmupSamples: Int = 4
    private static let fullWeightSamples: Int = 15
    private static let maxSampleRadiusRatio: Double = 0.75

    public let path: String
    private var entries: [KeyOffset] = Array(repeating: KeyOffset(), count: 26)
    private var dirty = false
    private var pendingUpdates = 0
    private var lastModified: Date?

    public init(path: String = "") {
        self.path = path
    }

    /// 已完成预热（至少 warmupSamples 次确认点击）的字母键数量。
    public var calibratedKeyCount: Int {
        entries.reduce(0) { $0 + ($1.count >= Self.warmupSamples ? 1 : 0) }
    }

    public func offset(for letter: UInt8) -> KeyOffset? {
        guard let idx = letterIndex(letter) else { return nil }
        return entries[idx]
    }

    /// 返回经过校准的键心；样本数不足预热阈值时平滑过渡，不突兀漂移。
    public func effectiveCenter(for letter: UInt8, frame: KeyFrame) -> KeyPoint {
        guard let idx = letterIndex(letter) else {
            return KeyPoint(x: frame.centerX, y: frame.centerY)
        }
        let stat = entries[idx]
        guard stat.count >= Self.warmupSamples else {
            return KeyPoint(x: frame.centerX, y: frame.centerY)
        }
        let rampSpan = Double(max(1, Self.fullWeightSamples - Self.warmupSamples + 1))
        let weight = min(1.0, Double(stat.count - Self.warmupSamples + 1) / rampSpan)
        return KeyPoint(
            x: frame.centerX + stat.dx * frame.width * weight,
            y: frame.centerY + stat.dy * frame.height * weight)
    }

    /// 记录一次确认上屏后的按键落点，过滤明显离群点并按 EMA 更新偏移。
    public func record(letter: UInt8, point: KeyPoint, frame: KeyFrame) {
        guard let idx = letterIndex(letter), frame.width > 1, frame.height > 1 else { return }
        let normX = (point.x - frame.centerX) / frame.width
        let normY = (point.y - frame.centerY) / frame.height
        guard abs(normX) <= Self.maxSampleRadiusRatio,
              abs(normY) <= Self.maxSampleRadiusRatio
        else { return }

        var stat = entries[idx]
        let alpha = stat.count < 10 ? 0.16 : 0.06
        if stat.count == 0 {
            stat.dx = clamp(normX, limit: Self.maxHorizontalShift)
            stat.dy = clamp(normY, limit: Self.maxVerticalShift)
        } else {
            stat.dx = clamp(stat.dx + alpha * (normX - stat.dx), limit: Self.maxHorizontalShift)
            stat.dy = clamp(stat.dy + alpha * (normY - stat.dy), limit: Self.maxVerticalShift)
        }
        stat.count += 1
        entries[idx] = stat
        dirty = true
        pendingUpdates += 1
    }

    public func due() -> Bool {
        dirty && pendingUpdates >= 40
    }

    public func reset() {
        entries = Array(repeating: KeyOffset(), count: 26)
        dirty = true
        pendingUpdates = 0
    }

    public var changedOnDisk: Bool {
        guard !path.isEmpty else { return false }
        let mod = Self.fileModDate(path)
        return mod != lastModified
    }

    public static func load(_ path: String) -> TouchCalibration {
        let cal = TouchCalibration(path: path)
        guard !path.isEmpty,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data)
        else {
            cal.lastModified = fileModDate(path)
            return cal
        }
        for (key, value) in snap.perKey {
            guard key.utf8.count == 1, let byte = key.utf8.first, let idx = letterIndex(byte) else {
                continue
            }
            cal.entries[idx] = KeyOffset(
                count: max(0, value.count),
                dx: clamp(value.dx, limit: maxHorizontalShift),
                dy: clamp(value.dy, limit: maxVerticalShift))
        }
        cal.lastModified = fileModDate(path)
        return cal
    }

    public func save() throws {
        guard dirty, !path.isEmpty else { return }
        var map: [String: KeyOffset] = [:]
        for i in 0..<26 where entries[i].count > 0 {
            let letter = String(UnicodeScalar(UInt8(ascii: "a") + UInt8(i)))
            map[letter] = entries[i]
        }
        let data = try JSONEncoder().encode(Snapshot(perKey: map))
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        dirty = false
        pendingUpdates = 0
        lastModified = Self.fileModDate(path)
    }

    private static func fileModDate(_ path: String) -> Date? {
        guard !path.isEmpty,
              let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        else { return nil }
        return attrs[.modificationDate] as? Date
    }

    private static func clamp(_ value: Double, limit: Double) -> Double {
        min(limit, max(-limit, value))
    }

    private func clamp(_ value: Double, limit: Double) -> Double {
        Self.clamp(value, limit: limit)
    }
}

@inline(__always)
func letterIndex(_ letter: UInt8) -> Int? {
    guard letter >= UInt8(ascii: "a"), letter <= UInt8(ascii: "z") else { return nil }
    return Int(letter - UInt8(ascii: "a"))
}
