import Foundation

/// 前文重现分析最多保留的光标前槽位数（与 UInt64 位图对齐）。
let maxSurroundingSlots = 64
/// 紧邻光标前的连续汉字串最大长度，用于句首静态二元搭配衔接。
let maxTailHanLength = 4
/// 组句时每个命中的前文重现相邻字对获得的对数加权。
let composeRecurrenceBigramBoost = 4.0
/// 从前文连续片段提取的词表外重现词使用的等效词频（2 字与 3 字分别设权，
/// 3 字更克制，避免跨词滑窗拆散相邻的两个 2 字专名）。
let composeRecurrenceVirtual2Weight: UInt32 = 25_000
let composeRecurrenceVirtual3Weight: UInt32 = 2_000
/// 精确查词（非组句）命中完整前文重现词时的层内提权。
let lookupRecurrenceWordBoost: Int64 = 30_000_000

/// 高频结构助词/虚词：不允许出现在「词表外前文虚拟片段」的任何位置，
/// 防止前文里跨词边界的「拼音的词」「声母和韵」「的方」被误抽成虚拟词。
private let virtualStopScalars: Set<UInt32> = Set(
    "的了是在和与把被给对从向将这那一不也都就很冇有没之于着过吗呢吧啊嘛呀哦嗯而及或但且若虽并却只才又再更最用会要能可到去来为以让使".unicodeScalars
        .map(\.value)
)

@inline(__always)
func isHanScalar(_ value: UInt32) -> Bool {
    (value >= 0x3400 && value <= 0x9FFF)
        || (value >= 0xF900 && value <= 0xFAFF)
        || (value >= 0x20000 && value <= 0x2FFFF)
}

@inline(__always)
func charPairKey(_ left: UInt32, _ right: UInt32) -> UInt64 {
    (UInt64(left) << 32) | UInt64(right)
}

/// 从光标前正文提取的只读上下文快照，供组句首段衔接、前文重现加权与精确查词共用。
struct SurroundingContext: Equatable, Sendable {
    /// 截取后的前文尾部原文，用于缓存一致性比较。
    var rawText: String = ""
    /// 紧挨光标前的连续汉字串（最多 4 字；若光标前是标点或空白则为空）。
    var tailHan: String = ""
    /// 紧挨光标前的最后一个汉字。
    var tailLastChar: String = ""
    /// 紧挨光标前的最后一个汉字 Unicode 标量值（0 表示无）。
    var tailLastScalar: UInt32 = 0
    /// 用于首段静态二元搭配的末尾词切片（最多取末尾 2 字和末尾 1 字）。
    var tailWords: [String] = []
    /// 从旧到新排列的前文槽位（≤64 个）：汉字存标量值，非汉字分隔折叠为单个 0 哨兵。
    var hanSlots: [UInt32] = []
    /// 每个在前文出现过的汉字标量值 -> 它在 hanSlots 中的所有下标位图。
    var charBitmasks: [UInt32: UInt64] = [:]
    /// 前文内所有连续相邻汉字对（打包为 UInt64）。
    var recurrenceBigrams: Set<UInt64> = []

    static let empty = SurroundingContext()

    var isEmpty: Bool { rawText.isEmpty }
    var hasRecurrence: Bool { !recurrenceBigrams.isEmpty }

    init() {}

    init(text: String) {
        guard !text.isEmpty else { return }
        let scalars = Array(text.unicodeScalars)
        let keptScalars = scalars.count > 96 ? Array(scalars.suffix(96)) : scalars
        var raw = String.UnicodeScalarView()
        raw.reserveCapacity(keptScalars.count)
        for s in keptScalars { raw.append(s) }
        self.rawText = String(raw)

        // 从旧到新构建槽位，非汉字折叠为单个 0 哨兵，保留最新的最多 64 个槽位。
        var allSlots: [UInt32] = []
        allSlots.reserveCapacity(keptScalars.count)
        var lastWasBreak = true
        for s in keptScalars {
            if isHanScalar(s.value) {
                allSlots.append(s.value)
                lastWasBreak = false
            } else if !lastWasBreak {
                allSlots.append(0)
                lastWasBreak = true
            }
        }
        if allSlots.count > maxSurroundingSlots {
            allSlots.removeFirst(allSlots.count - maxSurroundingSlots)
        }
        self.hanSlots = allSlots

        // 构建字符位图和相邻字对集合。
        var masks: [UInt32: UInt64] = [:]
        var bigrams: Set<UInt64> = []
        var prevHan: UInt32 = 0
        for (idx, val) in allSlots.enumerated() {
            if val == 0 {
                prevHan = 0
                continue
            }
            masks[val, default: 0] |= (UInt64(1) << UInt64(idx))
            if prevHan != 0 {
                bigrams.insert(charPairKey(prevHan, val))
            }
            prevHan = val
        }
        self.charBitmasks = masks
        self.recurrenceBigrams = bigrams

        // 提取紧挨光标前方的连续汉字串（最多 4 字）。
        var tailScalars: [UInt32] = []
        for s in keptScalars.reversed() {
            guard isHanScalar(s.value) else { break }
            tailScalars.append(s.value)
            if tailScalars.count >= maxTailHanLength { break }
        }
        if !tailScalars.isEmpty {
            tailScalars.reverse()
            var tailView = String.UnicodeScalarView()
            for v in tailScalars {
                if let u = Unicode.Scalar(v) { tailView.append(u) }
            }
            self.tailHan = String(tailView)
            self.tailLastScalar = tailScalars.last ?? 0
            if let lastScalar = Unicode.Scalar(self.tailLastScalar) {
                self.tailLastChar = String(lastScalar)
            }
            var words: [String] = []
            if tailScalars.count >= 2 {
                var v2 = String.UnicodeScalarView()
                for v in tailScalars.suffix(2) {
                    if let u = Unicode.Scalar(v) { v2.append(u) }
                }
                words.append(String(v2))
            }
            if !self.tailLastChar.isEmpty {
                words.append(self.tailLastChar)
            }
            self.tailWords = words
        }
    }

    /// 组句边上的前文重现对数加分：
    /// - 词库真词：统计 (prevLastScalar, 首字) 与词内部相邻字对的命中数。
    /// - 前文虚拟词：自身即来自前文，只计算与上一段末字的跨段衔接，避免对内部字对双重计数。
    func recurrenceBonus(
        prevLastScalar: UInt32, text: String, isVirtual: Bool = false
    ) -> Double {
        guard !recurrenceBigrams.isEmpty else { return 0 }
        if isVirtual {
            guard prevLastScalar != 0,
                  let first = text.unicodeScalars.first?.value,
                  isHanScalar(first),
                  recurrenceBigrams.contains(charPairKey(prevLastScalar, first))
            else { return 0 }
            return composeRecurrenceBigramBoost
        }
        var hits = 0
        var prev = prevLastScalar
        for s in text.unicodeScalars {
            let v = s.value
            if prev != 0 && isHanScalar(v) && recurrenceBigrams.contains(charPairKey(prev, v)) {
                hits += 1
            }
            prev = isHanScalar(v) ? v : 0
        }
        return hits == 0 ? 0 : Double(hits) * composeRecurrenceBigramBoost
    }

    /// 检查一个多字词是否完整重现在前文中（所有相邻字对都命中前文），用于精确查词层内提权。
    func matchesFullRecurrence(_ text: String) -> Bool {
        guard !recurrenceBigrams.isEmpty else { return false }
        var prev: UInt32 = 0
        var pairs = 0
        for s in text.unicodeScalars {
            let v = s.value
            guard isHanScalar(v) else { return false }
            if prev != 0 {
                guard recurrenceBigrams.contains(charPairKey(prev, v)) else { return false }
                pairs += 1
            }
            prev = v
        }
        return pairs >= 1
    }

    /// 用各音节的前文位图，通过 O(L) 位移与运算找出所有恰好匹配 [from, to) 的 2–3 字前文连续片段。
    /// 任何字落入高频虚词集合都会过滤掉，避免跨词滑窗撕裂正常词边界。
    func virtualWords(
        syllableMasks: [UInt64], from: Int, to: Int
    ) -> [String] {
        let len = to - from
        guard len >= 2, len <= 3, !hanSlots.isEmpty, to <= syllableMasks.count else { return [] }
        var mask = syllableMasks[from]
        if mask == 0 { return [] }
        for k in (from + 1)..<to {
            mask = (mask << 1) & syllableMasks[k]
            if mask == 0 { return [] }
        }
        var out: [String] = []
        var rem = mask
        while rem != 0 {
            let endIdx = rem.trailingZeroBitCount
            rem &= rem - 1
            let startIdx = endIdx - len + 1
            guard startIdx >= 0, endIdx < hanSlots.count else { continue }
            var valid = true
            var view = String.UnicodeScalarView()
            view.reserveCapacity(len)
            for idx in startIdx...endIdx {
                let v = hanSlots[idx]
                if v == 0 || virtualStopScalars.contains(v) {
                    valid = false
                    break
                }
                if let u = Unicode.Scalar(v) { view.append(u) }
            }
            guard valid else { continue }
            let word = String(view)
            if !out.contains(word) {
                out.append(word)
            }
        }
        return out
    }
}
