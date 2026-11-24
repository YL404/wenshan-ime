import Foundation

/// 自造词的排序权重。用户明确教过的词，层内直接排最前，但要低于「整段
/// 匹配」那一层，所以只放在权重区。
let userWeight: UInt32 = 1_000_000_000
/// 候选菜单置顶的词权重更高，排在普通自造词之前。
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

    /// 记一个自造词。同一编码同一词条只留一份。
    @discardableResult
    public func add(code: String, text: String) -> Bool {
        guard code.utf8.count >= 4, !text.isEmpty else { return false }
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
        guard code.utf8.count >= 3, isASCIIWord(text) else { return false }
        for e in entries where e.code == code && e.text == text {
            return false
        }
        entries.append(Entry(code: code, text: text, weight: userWeight))
        dirty += 1
        return true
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

    /// 返回编码以 prefix 开头的词条（供自定义短语 phrases.tsv 使用，含英文/邮箱等）。
    func lookup(_ prefix: [UInt8], _ limit: Int, _ f: Freq?) -> [Candidate] {
        lookupEntries(prefix, limit, f, skipASCIIWords: false)
    }

    /// 返回编码以 prefix 开头的中文自造词，跳过纯英文词条免得污染双拼查词。
    func lookupChinese(_ prefix: [UInt8], _ limit: Int, _ f: Freq?) -> [Candidate] {
        lookupEntries(prefix, limit, f, skipASCIIWords: true)
    }

    private func lookupEntries(
        _ prefix: [UInt8], _ limit: Int, _ f: Freq?, skipASCIIWords: Bool
    ) -> [Candidate] {
        guard !prefix.isEmpty, limit > 0 else { return [] }
        let p = String(decoding: prefix, as: UTF8.self)
        var out: [Candidate] = []
        for e in entries where e.code.hasPrefix(p) {
            if skipASCIIWords && isASCIIWord(e.text) { continue }
            let codeLen = e.code.utf8.count
            out = insertCandidate(
                out,
                Candidate(
                    e.text, codeLen,
                    candidateScore(e.weight, codeLen, prefix.count)
                        + (f?.boost(e.text, code: e.code) ?? 0),
                    code: e.code),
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
