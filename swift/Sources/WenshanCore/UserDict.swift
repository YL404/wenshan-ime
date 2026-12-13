import Foundation

/// 自造词的初始排序权重。高于词库中所有多字词静权（约 208 万），让刚学到的词
/// 立刻排在首位，同时远低于 Freq 词频加权封顶（5000 万），避免误造词终身锁死首位。
let userWeight: UInt32 = 2_500_000
/// 只读自定义短语（phrases.tsv）的权重，保持排在词库候选之前。
let phraseWeight: UInt32 = 1_000_000_000
/// 候选菜单置顶的词权重更高，排在普通自造词和常规词频加权之前。
let pinnedWeight: UInt32 = 1_500_000_000

/// 用户自造词表：编码 + 词。数量少，线性查就够。
public final class UserDict {
    struct Entry: Equatable {
        var code: String
        var text: String
        var weight: UInt32

        init(code: String, text: String, weight: UInt32 = userWeight) {
            self.code = code
            self.text = text
            self.weight = weight
        }
    }

    var entries: [Entry]
    var dirty: Int
    let path: String
    /// 上次读入或写出时文件的修改时间，用来发现别的进程改过它。
    var diskStamp: Date?

    public init(path: String) {
        self.entries = []
        self.dirty = 0
        self.path = path
    }

    init(entries: [Entry] = [], path: String = "") {
        self.entries = entries
        self.dirty = 0
        self.path = path
    }

    /// 读取自造词或短语文件。文件不存在时返回空表。
    /// 每行是「编码<TAB>文本<TAB>权重」，权重可省略（老格式按普通自造词读）。
    /// 空行和 # 开头的行忽略。
    public static func load(_ path: String) -> UserDict {
        let u = UserDict(path: path)
        u.diskStamp = fileStamp(path)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return u }
        for line in textLines(String(decoding: data, as: UTF8.self)) {
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else { continue }
            let weight = parts.count > 2 ? UInt32(parts[2]) ?? userWeight : userWeight
            u.entries.append(Entry(code: String(parts[0]), text: String(parts[1]), weight: weight))
        }
        return u
    }

    /// 记一个自造词。仅接受合规的中文双拼条目（每字两键小写），同编码同词条只留一份。
    @discardableResult
    public func add(code: String, text: String) -> Bool {
        guard isValidChineseUserEntry(code: code, text: text, minCodeLen: 4) else { return false }
        for e in entries where e.code == code && e.text == text {
            return false
        }
        entries.append(Entry(code: code, text: text, weight: userWeight))
        dirty += 1
        return true
    }

    /// 记一个用户学入的英文词（3 个字母起，按小写编码存储）。
    @discardableResult
    public func addEnglish(code: String, text: String) -> Bool {
        guard code.utf8.count >= 3, isASCIIWord(text), code == text.lowercased() else { return false }
        for e in entries where e.code == code && e.text == text {
            return false
        }
        entries.append(Entry(code: code, text: text, weight: userWeight))
        dirty += 1
        return true
    }

    /// 清理历史遗留的不合法自造词条目（如编码长度与字数不符的中文条目），
    /// 命中时标脏以便下次落盘自动修复磁盘文件。
    @discardableResult
    func pruneInvalidEntries() -> Int {
        let before = entries.count
        entries.removeAll { e in
            if isASCIIWord(e.text) {
                return !(e.code.utf8.count >= 2 && e.code == e.text.lowercased())
            }
            return !isValidChineseUserEntry(code: e.code, text: e.text, minCodeLen: 2)
        }
        let removed = before - entries.count
        if removed > 0 { dirty += 1 }
        return removed
    }

    /// 是否已包含完全相同的「编码 + 文本」。
    func containsExact(code: String, text: String) -> Bool {
        entries.contains { $0.code == code && $0.text == text }
    }

    /// 表里是否有自动学入或置顶的纯英文词条。
    var hasEnglish: Bool {
        entries.contains { isASCIIWord($0.text) }
    }

    /// 自造词条数。
    public var count: Int { entries.count }

    /// 把词条按当前编码置顶；同编码已有这个词时不重复添加。
    @discardableResult
    public func pin(_ text: String, code: String) -> Bool {
        guard !text.isEmpty, !code.isEmpty else { return false }
        if isASCIIWord(text) {
            guard code.utf8.count >= 2, code == text.lowercased() else { return false }
        } else {
            guard isValidChineseUserEntry(code: code, text: text, minCodeLen: 2) else { return false }
        }
        let topOther = entries
            .filter { $0.code == code && $0.text != text }
            .map(\.weight)
            .max() ?? 0
        let targetWeight = max(pinnedWeight, min(UInt32.max, topOther &+ 60_000_000))
        if let idx = entries.firstIndex(where: { $0.code == code && $0.text == text }) {
            guard entries[idx].weight < targetWeight else { return false }
            entries[idx].weight = targetWeight
            dirty += 1
            return true
        }
        entries.append(Entry(code: code, text: text, weight: targetWeight))
        dirty += 1
        return true
    }

    /// 从候选菜单删词：所有编码下同名条目一起清掉。
    @discardableResult
    public func remove(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let before = entries.count
        entries.removeAll { $0.text == text }
        guard entries.count != before else { return false }
        dirty += 1
        return true
    }

    /// 精确删除某条「编码 + 文本」（用于上屏后立即退格回滚刚学入的自造词）。
    @discardableResult
    func removeExact(code: String, text: String) -> Bool {
        let before = entries.count
        entries.removeAll { $0.code == code && $0.text == text }
        guard entries.count != before else { return false }
        dirty += 1
        return true
    }

    /// 返回编码以 prefix 开头的词条（供自定义短语 phrases.tsv 使用，含英文/邮箱与动态时间模板）。
    func lookup(
        _ prefix: [UInt8], _ limit: Int, _ f: Freq?,
        date: Date? = nil, calendar: Calendar = .current
    ) -> [Candidate] {
        lookupEntries(prefix, limit, f, isPhrases: true, dict: nil, date: date, calendar: calendar)
    }

    /// 返回编码以 prefix 开头的中文自造词，跳过纯英文词条、不合法脏条目以及词库已收录的非置顶词。
    func lookupChinese(_ prefix: [UInt8], _ limit: Int, _ f: Freq?, dict: Dict? = nil) -> [Candidate] {
        lookupEntries(prefix, limit, f, isPhrases: false, dict: dict, date: nil, calendar: .current)
    }

    private func lookupEntries(
        _ prefix: [UInt8], _ limit: Int, _ f: Freq?, isPhrases: Bool, dict: Dict?,
        date: Date?, calendar: Calendar
    ) -> [Candidate] {
        guard !prefix.isEmpty, limit > 0 else { return [] }
        let p = String(decoding: prefix, as: UTF8.self)
        var out: [Candidate] = []
        for e in entries where e.code.hasPrefix(p) {
            if !isPhrases {
                if isASCIIWord(e.text) { continue }
                if !isValidChineseUserEntry(code: e.code, text: e.text, minCodeLen: 2) { continue }
                if e.weight < pinnedWeight, let dict,
                   dict.containsExact(Array(e.code.utf8), e.text)
                {
                    continue
                }
            }
            var text = e.text
            var isDynamic = false
            if isPhrases, let date, text.contains("{") {
                let expanded = DynamicCandidates.expandTemplate(text, date: date, calendar: calendar)
                text = expanded.text
                isDynamic = expanded.expanded
            }
            let codeLen = e.code.utf8.count
            let weight = isPhrases ? max(e.weight, phraseWeight) : e.weight
            let freqBoost = isDynamic ? 0 : (f?.boost(text, code: e.code) ?? 0)
            out = insertCandidate(
                out,
                Candidate(
                    text, codeLen,
                    candidateScore(weight, codeLen, prefix.count) + freqBoost,
                    code: e.code, isDynamic: isDynamic),
                limit)
        }
        return out
    }

    /// 从用户词表里按小写前缀查纯英文词条（学入的新词与置顶英文词）。
    func lookupEnglish(
        _ prefix: [UInt8], exactOnly: Bool, limit: Int, freq: Freq?
    ) -> [EnglishMatch] {
        guard !prefix.isEmpty, limit > 0 else { return [] }
        let p = String(decoding: prefix, as: UTF8.self)
        var out: [EnglishMatch] = []
        for e in entries where isASCIIWord(e.text) {
            let exact = e.code == p
            if exactOnly ? exact : e.code.hasPrefix(p) {
                out.append(EnglishMatch(
                    code: e.code, display: e.text, exact: exact,
                    weight: e.weight, isUser: true, isPinned: e.weight >= pinnedWeight))
            }
        }
        sortEnglishMatches(&out, freq: freq)
        if out.count > limit { out.removeLast(out.count - limit) }
        return out
    }

    /// 对用户学入的英文词做同样口径的容错匹配。
    func fuzzyEnglish(_ query: [UInt8], limit: Int, freq: Freq?) -> [EnglishMatch] {
        guard query.count >= englishMinFuzzy, limit > 0 else { return [] }
        let maxDist = query.count >= 8 ? 2 : 1
        var prev2 = [Int](repeating: 0, count: 48)
        var prev1 = [Int](repeating: 0, count: 48)
        var curr = [Int](repeating: 0, count: 48)
        var out: [EnglishMatch] = []
        query.withUnsafeBufferPointer { q in
            for e in entries where isASCIIWord(e.text) {
                let codeBytes = Array(e.code.utf8)
                guard codeBytes.count >= q.count - maxDist, codeBytes.count <= 40 else { continue }
                codeBytes.withUnsafeBufferPointer { w in
                    if let hit = englishFuzzyDistance(
                        q, w, maxDist: maxDist,
                        prev2: &prev2, prev1: &prev1, curr: &curr)
                    {
                        out.append(EnglishMatch(
                            code: e.code, display: e.text, exact: false,
                            weight: e.weight, isUser: true, isPinned: e.weight >= pinnedWeight,
                            editDistance: hit.dist, neighborMatch: hit.neighborMatch,
                            isFullWord: hit.isFullWord))
                    }
                }
            }
        }
        sortEnglishFuzzyMatches(&out, freq: freq)
        if out.count > limit { out.removeLast(out.count - limit) }
        return out
    }

    /// 把自造词写回磁盘，先写临时文件再改名。
    public func save() throws {
        guard dirty > 0 else { return }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var out = ""
        for e in entries {
            out += "\(e.code)\t\(e.text)"
            if e.weight != userWeight { out += "\t\(e.weight)" }
            out += "\n"
        }
        try out.write(to: url, atomically: true, encoding: .utf8)
        dirty = 0
        diskStamp = fileStamp(path)
    }

    /// 文件在上次读写之后被别的进程改过或删掉。
    var changedOnDisk: Bool {
        !path.isEmpty && fileStamp(path) != diskStamp
    }
}

/// 纯 ASCII 字母单词（a-z / A-Z），不含空格、数字、标点或汉字。
@inline(__always)
func isASCIIWord(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    return text.utf8.allSatisfy {
        ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z"))
            || ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z"))
    }
}

/// 中文自造词编码不变量：纯小写 ASCII、偶数长度、且严格每字两键（纯汉字）。
func isValidChineseUserEntry(code: String, text: String, minCodeLen: Int = 2) -> Bool {
    let codeBytes = code.utf8
    guard codeBytes.count >= minCodeLen,
          codeBytes.count % 2 == 0,
          codeBytes.allSatisfy({ $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") })
    else { return false }
    let scalars = text.unicodeScalars
    guard !scalars.isEmpty,
          scalars.count * 2 == codeBytes.count,
          scalars.allSatisfy({ $0.value >= 0x80 && $0.properties.isIdeographic })
    else { return false }
    return true
}
