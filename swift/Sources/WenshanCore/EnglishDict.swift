import Foundation

/// 独立英文词表二进制格式（小端）：
///
///     [0:6]   magic "WSENG1"
///     [6:8]   保留
///     [8:12]  词条数 n
///     [12:16] 字符串区长度
///     [16:20] 保留
///     之后 n×16 记录，最后是小写编码和显示词形的字符串区。
///
/// 记录按小写编码升序、同编码按权重降序、同权重按词形字节序排好，
/// 前缀查询和主词表一样是二分定位。英文词表独立于 dict.bin：两者编码空间
/// 不同（一个是双拼，一个是字母串），混在一张表里会污染组句和辅码判断。
let englishMagicBytes = Array("WSENG1".utf8)
let englishHeaderSize = 20
let englishRecordSize = 16
let englishMaxScan = 2000

/// 一次英文前缀或容错查询最多给出的候选数。中文候选仍占首页前几位。
let englishMaxCandidates = 5
/// 精确命中整串的英文词从 2 个字母起就给（api、app 这类短词）。
let englishMinExact = 2
/// 只匹配到前缀的补全词要 5 个字母以上才给，避免打两个键就刷出整屏英文。
let englishMinPrefix = 5
/// 英文容错（漏键、多键、邻键误触、相邻颠倒）的最小触发长度。
let englishMinFuzzy = 5
/// 一次英文容错查询最多扫描的词条数，确保长前缀桶也不会拖慢热路径。
let englishMaxFuzzyScan = 4000
/// 英文词每被用户选中一次在排序里获得的权重加成。
let englishFreqBoostPerPick: Int64 = 500_000
/// 容错匹配中完整命中整词（相对更长的前缀补全）的轻微加权。
let englishFuzzyFullWordBonus: Int64 = 50_000

/// 英文词表查不到时的兜底候选：把预编辑原文作为一条可选项上屏。
public struct EnglishFallback: Equatable, Sendable {
    public var text: String
}

public enum EnglishDictError: Error, CustomStringConvertible {
    case badHeader
    case truncated

    public var description: String {
        switch self {
        case .badHeader: return "english: 文件头不对"
        case .truncated: return "english: 文件被截断"
        }
    }
}

/// 英文词典里的一条记录。小写编码用来查，display 保留词库里的大小写形态。
public struct EnglishEntry: Equatable, Sendable {
    public var code: String
    public var display: String
    public var weight: UInt32

    public init(code: String, display: String, weight: UInt32) {
        self.code = code
        self.display = display
        self.weight = weight
    }
}

/// 映射到内存的英文词表，只读。运行时不做词形变化，大小写推导在规则层完成。
public struct EnglishDict: Sendable {
    let data: Data
    let n: Int
    let blobStart: Int

    public init(data: Data) throws {
        guard data.count >= englishHeaderSize,
              data.prefix(englishMagicBytes.count).elementsEqual(englishMagicBytes)
        else {
            throw EnglishDictError.badHeader
        }
        let n = Int(readU32(data, 8))
        let blobLen = Int(readU32(data, 12))
        let end = englishHeaderSize + n * englishRecordSize
        guard end <= data.count, end + blobLen <= data.count else {
            throw EnglishDictError.truncated
        }
        self.data = data
        self.n = n
        self.blobStart = end
    }

    public var count: Int { n }
}

extension EnglishDict {
    @inline(__always)
    func codeRange(_ raw: UnsafeRawBufferPointer, _ i: Int) -> (offset: Int, length: Int) {
        let r = englishHeaderSize + i * englishRecordSize
        return (blobStart + Int(readU32(raw, r)), Int(raw[r + 12]))
    }

    @inline(__always)
    func displayRange(_ raw: UnsafeRawBufferPointer, _ i: Int) -> (offset: Int, length: Int) {
        let r = englishHeaderSize + i * englishRecordSize
        return (blobStart + Int(readU32(raw, r + 4)), Int(raw[r + 13]))
    }

    @inline(__always)
    func weight(_ raw: UnsafeRawBufferPointer, _ i: Int) -> UInt32 {
        readU32(raw, englishHeaderSize + i * englishRecordSize + 8)
    }

    /// 返回第一个编码不小于 prefix 的条目下标。
    func lowerBound(_ raw: UnsafeRawBufferPointer, _ prefix: UnsafeBufferPointer<UInt8>) -> Int {
        var lo = 0
        var hi = n
        while lo < hi {
            let mid = (lo + hi) >> 1
            let (off, len) = codeRange(raw, mid)
            var order = 0
            let m = min(len, prefix.count)
            var k = 0
            while k < m {
                let a = raw[off + k]
                let b = prefix[k]
                if a != b {
                    order = a < b ? -1 : 1
                    break
                }
                k += 1
            }
            if order == 0 { order = len < prefix.count ? -1 : (len == prefix.count ? 0 : 1) }
            if order < 0 { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    @inline(__always)
    func codeHasPrefix(
        _ raw: UnsafeRawBufferPointer, _ i: Int, _ prefix: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        let (off, len) = codeRange(raw, i)
        guard len >= prefix.count else { return false }
        for k in 0..<prefix.count where raw[off + k] != prefix[k] { return false }
        return true
    }

    /// 词表里是否已存在编码等于 code 且词形等于 display 的条目。
    public func containsExact(_ code: [UInt8], display: String) -> Bool {
        guard n > 0, !code.isEmpty else { return false }
        return data.withUnsafeBytes { raw in
            code.withUnsafeBufferPointer { p in
                var i = lowerBound(raw, p)
                while i < n {
                    let (off, len) = codeRange(raw, i)
                    guard len == p.count else {
                        if !codeHasPrefix(raw, i, p) { break }
                        i += 1
                        continue
                    }
                    var same = true
                    for k in 0..<p.count where raw[off + k] != p[k] {
                        same = false
                        break
                    }
                    if !same { break }
                    let (doff, dlen) = displayRange(raw, i)
                    if decode(raw, doff, dlen) == display { return true }
                    i += 1
                }
                return false
            }
        }
    }

    /// 按小写前缀查词，返回 (小写编码, 显示词形, 是否精确等于前缀, 权重)。
    /// 精确命中和按权重最高的前缀词分开返回，调用方据此决定插入位次；
    /// 挂了 freq 时把用户选过的英文词往前排。
    public func lookup(
        _ prefix: [UInt8], exactOnly: Bool, limit: Int, freq: Freq? = nil
    ) -> [EnglishMatch] {
        guard limit > 0, n > 0, !prefix.isEmpty else { return [] }
        return data.withUnsafeBytes { raw in
            prefix.withUnsafeBufferPointer { p in
                var out: [EnglishMatch] = []
                var i = lowerBound(raw, p)
                var scanned = 0
                while i < n && scanned < englishMaxScan {
                    guard codeHasPrefix(raw, i, p) else { break }
                    scanned += 1
                    let (coff, len) = codeRange(raw, i)
                    let exact = len == p.count
                    if !exactOnly || exact {
                        let (doff, dlen) = displayRange(raw, i)
                        let code = decode(raw, coff, len)
                        let display = decode(raw, doff, dlen)
                        out.append(EnglishMatch(
                            code: code, display: display, exact: exact,
                            weight: weight(raw, i)))
                    }
                    i += 1
                    if exactOnly && exact && out.count >= limit { break }
                }
                sortEnglishMatches(&out, freq: freq)
                if out.count > limit { out.removeLast(out.count - limit) }
                return out
            }
        }
    }

    /// 英文轻量容错查询：针对长英文词的漏键、多键、邻键误触和相邻颠倒，
    /// 用前缀分桶 + 带早停的 Damerau-Levenshtein 前缀编辑距离检索候选，
    /// 同时支持「打错 + 没打全」。只在精确和前缀均无命中时按需触发。
    public func fuzzyLookup(
        _ query: [UInt8], limit: Int, freq: Freq? = nil
    ) -> [EnglishMatch] {
        guard limit > 0, n > 0, query.count >= englishMinFuzzy, query.count <= 40,
              query.allSatisfy({ $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") })
        else { return [] }
        let maxDist = query.count >= 8 ? 2 : 1
        return data.withUnsafeBytes { raw in
            query.withUnsafeBufferPointer { q in
                var out: [EnglishMatch] = []
                var scanned = 0
                var hasDist1 = false
                var seenPrefixes = Set<UInt32>()
                var prev2 = [Int](repeating: 0, count: 48)
                var prev1 = [Int](repeating: 0, count: 48)
                var curr = [Int](repeating: 0, count: 48)

                func scanBucket(_ prefixBytes: [UInt8]) {
                    guard scanned < englishMaxFuzzyScan else { return }
                    prefixBytes.withUnsafeBufferPointer { p in
                        var i = lowerBound(raw, p)
                        while i < n && scanned < englishMaxFuzzyScan {
                            guard codeHasPrefix(raw, i, p) else { break }
                            scanned += 1
                            let (coff, clen) = codeRange(raw, i)
                            if clen >= q.count - maxDist {
                                let wordBuf = UnsafeBufferPointer(
                                    start: raw.baseAddress?.advanced(by: coff)
                                        .assumingMemoryBound(to: UInt8.self),
                                    count: clen)
                                if let hit = englishFuzzyDistance(
                                    q, wordBuf, maxDist: maxDist,
                                    prev2: &prev2, prev1: &prev1, curr: &curr)
                                {
                                    if hit.dist == 1 { hasDist1 = true }
                                    let (doff, dlen) = displayRange(raw, i)
                                    out.append(EnglishMatch(
                                        code: decode(raw, coff, clen),
                                        display: decode(raw, doff, dlen),
                                        exact: false,
                                        weight: weight(raw, i),
                                        editDistance: hit.dist,
                                        neighborMatch: hit.neighborMatch,
                                        isFullWord: hit.isFullWord))
                                }
                            }
                            i += 1
                        }
                    }
                }

                func scanThreeByte(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8) {
                    if b0 == q[0] && b1 == q[1] { return }
                    let key = (UInt32(b0) << 16) | (UInt32(b1) << 8) | UInt32(b2)
                    guard seenPrefixes.insert(key).inserted else { return }
                    scanBucket([b0, b1, b2])
                }

                // 1. 主 2 字节桶：覆盖第 3 个字母及以后的所有漏键、多键、误触和颠倒。
                scanBucket([q[0], q[1]])

                // 2. 词首 3 字节窄桶：覆盖前两键颠倒、词首多键与邻键误触。
                scanThreeByte(q[1], q[0], q[2])
                scanThreeByte(q[0], q[2], q[3])
                scanThreeByte(q[1], q[2], q[3])
                for nb in neighbors[Int(q[0] - UInt8(ascii: "a"))] {
                    scanThreeByte(nb, q[1], q[2])
                }
                for nb in neighbors[Int(q[1] - UInt8(ascii: "a"))] {
                    scanThreeByte(q[0], nb, q[2])
                }

                // 3. 还没找到距离为 1 的候选时，补扫漏打第 2 个字母的情况（如 atigravity -> antigravity）。
                if !hasDist1 {
                    for c in UInt8(ascii: "a")...UInt8(ascii: "z") {
                        scanThreeByte(q[0], c, q[1])
                    }
                }

                sortEnglishFuzzyMatches(&out, freq: freq)
                if out.count > limit { out.removeLast(out.count - limit) }
                return out
            }
        }
    }
}

/// 一条英文查询结果。
public struct EnglishMatch: Equatable, Sendable {
    public var code: String
    public var display: String
    public var exact: Bool
    public var weight: UInt32
    var isUser: Bool = false
    var isPinned: Bool = false
    var editDistance: Int = 0
    var neighborMatch: Bool = false
    var isFullWord: Bool = false

    public init(code: String = "", display: String, exact: Bool, weight: UInt32) {
        self.code = code.isEmpty ? display.lowercased() : code
        self.display = display
        self.exact = exact
        self.weight = weight
    }

    init(
        code: String, display: String, exact: Bool, weight: UInt32,
        isUser: Bool = false, isPinned: Bool = false,
        editDistance: Int = 0, neighborMatch: Bool = false, isFullWord: Bool = false
    ) {
        self.code = code
        self.display = display
        self.exact = exact
        self.weight = weight
        self.isUser = isUser
        self.isPinned = isPinned
        self.editDistance = editDistance
        self.neighborMatch = neighborMatch
        self.isFullWord = isFullWord
    }
}

@inline(__always)
func englishEffectiveWeight(_ m: EnglishMatch, freq: Freq?) -> Int64 {
    let picks = freq?.englishPickCount(display: m.display, code: m.code) ?? 0
    let freqBonus = Int64(min(picks, maxBoostCount)) * englishFreqBoostPerPick
    return Int64(m.weight) + freqBonus
}

func sortEnglishMatches(_ list: inout [EnglishMatch], freq: Freq?) {
    list.sort { a, b in
        if a.exact != b.exact { return a.exact }
        if a.isPinned != b.isPinned { return a.isPinned }
        let wa = englishEffectiveWeight(a, freq: freq)
        let wb = englishEffectiveWeight(b, freq: freq)
        if wa != wb { return wa > wb }
        return a.display.utf8.lexicographicallyPrecedes(b.display.utf8)
    }
}

func sortEnglishFuzzyMatches(_ list: inout [EnglishMatch], freq: Freq?) {
    list.sort { a, b in
        if a.editDistance != b.editDistance { return a.editDistance < b.editDistance }
        if a.neighborMatch != b.neighborMatch { return a.neighborMatch }
        let wa = englishEffectiveWeight(a, freq: freq)
            + (a.isFullWord ? englishFuzzyFullWordBonus : 0)
        let wb = englishEffectiveWeight(b, freq: freq)
            + (b.isFullWord ? englishFuzzyFullWordBonus : 0)
        if wa != wb { return wa > wb }
        return a.display.utf8.lexicographicallyPrecedes(b.display.utf8)
    }
}

@inline(__always)
func isQWERTYNeighbor(_ a: UInt8, _ b: UInt8) -> Bool {
    guard a >= UInt8(ascii: "a"), a <= UInt8(ascii: "z") else { return false }
    return neighbors[Int(a - UInt8(ascii: "a"))].contains(b)
}

/// 计算 query 与 word 前缀的受限 Damerau-Levenshtein（OSA）距离，允许相邻字符颠倒。
/// 距离为 0（已被精确或前缀查找覆盖）或超过 maxDist 返回 nil。
func englishFuzzyDistance(
    _ query: UnsafeBufferPointer<UInt8>,
    _ word: UnsafeBufferPointer<UInt8>,
    maxDist: Int,
    prev2: inout [Int],
    prev1: inout [Int],
    curr: inout [Int]
) -> (dist: Int, neighborMatch: Bool, isFullWord: Bool)? {
    let m = query.count
    let n = word.count
    guard m > 0, n >= m - maxDist else { return nil }
    let wLen = min(n, m + maxDist)
    guard wLen + 1 <= curr.count else { return nil }
    let inf = maxDist + 1

    for j in 0...wLen { prev1[j] = j }
    for i in 1...m {
        let jLo = max(1, i - maxDist)
        let jHi = min(wLen, i + maxDist)
        curr[0] = i
        if jLo > 1 { curr[jLo - 1] = inf }
        if jHi < wLen { curr[jHi + 1] = inf }
        var rowMin = curr[0]
        let qi = query[i - 1]
        for j in jLo...jHi {
            let cost = qi == word[j - 1] ? 0 : 1
            var d = min(prev1[j] + 1, curr[j - 1] + 1, prev1[j - 1] + cost)
            if i > 1 && j > 1 && qi == word[j - 2] && query[i - 2] == word[j - 1] {
                let trans = prev2[j - 2] + 1
                if trans < d { d = trans }
            }
            curr[j] = d
            if d < rowMin { rowMin = d }
        }
        if rowMin > maxDist { return nil }
        swap(&prev2, &prev1)
        swap(&prev1, &curr)
    }

    let endLo = max(1, m - maxDist)
    var bestDist = inf
    var bestFull = false
    for j in endLo...wLen {
        let d = prev1[j]
        if d < bestDist || (d == bestDist && j == n) {
            bestDist = d
            bestFull = (j == n)
        }
    }
    guard bestDist >= 1 && bestDist <= maxDist else { return nil }

    var neighborMatch = false
    if bestDist == 1 && m <= n {
        var diffIdx = -1
        var diffs = 0
        for k in 0..<m where query[k] != word[k] {
            diffs += 1
            diffIdx = k
            if diffs > 1 { break }
        }
        if diffs == 1, diffIdx >= 0 {
            neighborMatch = isQWERTYNeighbor(query[diffIdx], word[diffIdx])
        }
    }
    return (bestDist, neighborMatch, bestFull)
}

/// 把英文词条写成二进制。同一小写编码同一词形只留一份，取较高权重。
public func writeEnglishDict(_ entries: [EnglishEntry]) -> Data {
    var best: [String: EnglishEntry] = [:]
    for e in entries {
        let key = e.code + "\u{0}" + e.display
        if let old = best[key] {
            if e.weight > old.weight { best[key] = e }
        } else {
            best[key] = e
        }
    }
    let sorted = best.values.sorted { a, b in
        if a.code != b.code {
            return a.code.utf8.lexicographicallyPrecedes(b.code.utf8)
        }
        if a.weight != b.weight { return a.weight > b.weight }
        return a.display.utf8.lexicographicallyPrecedes(b.display.utf8)
    }

    var blob: [UInt8] = []
    blob.reserveCapacity(sorted.reduce(0) { $0 + $1.code.utf8.count + $1.display.utf8.count })
    var recs: [UInt8] = []
    recs.reserveCapacity(sorted.count * englishRecordSize)
    for e in sorted {
        let codeOff = blob.count
        blob.append(contentsOf: e.code.utf8)
        let displayOff = blob.count
        blob.append(contentsOf: e.display.utf8)
        var r = [UInt8](repeating: 0, count: englishRecordSize)
        writeU32(&r, 0, UInt32(codeOff))
        writeU32(&r, 4, UInt32(displayOff))
        // 低 24 位存权重，高 8 位空出来留作记录长度区。
        writeU32(&r, 8, e.weight)
        r[12] = UInt8(truncatingIfNeeded: e.code.utf8.count)
        r[13] = UInt8(truncatingIfNeeded: e.display.utf8.count)
        recs.append(contentsOf: r)
    }

    var head = [UInt8](repeating: 0, count: englishHeaderSize)
    for (i, b) in englishMagicBytes.enumerated() { head[i] = b }
    writeU32(&head, 8, UInt32(sorted.count))
    writeU32(&head, 12, UInt32(blob.count))
    return Data(head + recs + blob)
}
