// 双拼长句离线评测工具：直接驱动 WenshanCore.Session 模拟逐键输入，
// 统计整句首选命中率、字级准确率以及每键平均/P95 延迟。
//
// 用法：
//     swift run -c release --package-path swift eval [eval/sentences.tsv]
//         [--dict path/to/dict.bin] [--english path/to/english.bin]
//         [--misses] [--no-context] [--repeat N]
import Foundation
import WenshanCore

struct EvalCase {
    var category: String
    var target: String
    var code: String
    var context: String
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func defaultDictPath() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let candidates = [
        "dict.bin",
        "build/dict.bin",
        "../dict.bin",
        "\(home)/Library/Input Methods/Wenshan.app/Contents/Resources/dict.bin",
    ]
    return candidates.first { FileManager.default.fileExists(atPath: $0) }
}

func defaultEnglishPath() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let candidates = [
        "english.bin",
        "build/english.bin",
        "../english.bin",
        "\(home)/Library/Input Methods/Wenshan.app/Contents/Resources/english.bin",
    ]
    return candidates.first { FileManager.default.fileExists(atPath: $0) }
}

func loadCases(_ path: String) throws -> [EvalCase] {
    let content = try String(contentsOfFile: path, encoding: .utf8)
    var cases: [EvalCase] = []
    for (idx, rawLine) in content.components(separatedBy: .newlines).enumerated() {
        let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        if line.isEmpty || line.hasPrefix("#") { continue }
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 3 else {
            fail("\(path):\(idx + 1): 至少需要 3 列（分类<TAB>文本<TAB>全拼[<TAB>前文]）")
        }
        let category = fields[0]
        let target = fields[1]
        let pinyinField = fields[2].trimmingCharacters(in: .whitespaces)
        let context = fields.count >= 4 ? fields[3] : ""
        let syllables = pinyinField.split(whereSeparator: \.isWhitespace).map(String.init)
        let code: String
        if syllables.count == 1 && target.count > 1 && pinyinField.count == target.count * 2 {
            code = pinyinField.lowercased()
        } else {
            guard syllables.count == target.count else {
                fail("\(path):\(idx + 1): 音节数(\(syllables.count))与字数(\(target.count))不一致: \(target)")
            }
            guard let encoded = Ziranma.codes(syllables).first, encoded.count == target.count * 2 else {
                fail("\(path):\(idx + 1): 无法转成自然码双拼: \(pinyinField)")
            }
            code = encoded
        }
        guard code.utf8.count <= 32 else {
            fail("\(path):\(idx + 1): 超过 16 字缓冲上限: \(target)")
        }
        cases.append(EvalCase(category: category, target: target, code: code, context: context))
    }
    return cases
}

func matchedChars(_ actual: String, _ target: String) -> Int {
    let a = Array(actual)
    let b = Array(target)
    let n = min(a.count, b.count)
    var hits = 0
    for i in 0..<n where a[i] == b[i] {
        hits += 1
    }
    return hits
}

var corpusPath = "eval/sentences.tsv"
var dictPath = defaultDictPath()
var englishPath = defaultEnglishPath()
var showMisses = false
var useContext = true
var repeatCount = 1

var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    switch arg {
    case "--dict":
        guard let v = args.popFirst() else { fail("--dict 缺少路径") }
        dictPath = v
    case "--english":
        guard let v = args.popFirst() else { fail("--english 缺少路径") }
        englishPath = v
    case "--repeat":
        guard let v = args.popFirst(), let n = Int(v), n >= 1 else { fail("--repeat 需要正整数") }
        repeatCount = n
    case "--misses":
        showMisses = true
    case "--no-context":
        useContext = false
    default:
        if arg.hasPrefix("-") { fail("未知参数: \(arg)") }
        corpusPath = arg
    }
}

guard let dictPath else {
    fail("找不到 dict.bin，请用 --dict 指定或先运行 sh swift/scripts/build.sh")
}
if !FileManager.default.fileExists(atPath: corpusPath) {
    let fallback = "../" + corpusPath
    if FileManager.default.fileExists(atPath: fallback) {
        corpusPath = fallback
    } else {
        fail("找不到语料文件: \(corpusPath)")
    }
}

let dictData = try Data(contentsOf: URL(fileURLWithPath: dictPath), options: .mappedIfSafe)
let dict = try Dict(data: dictData)
let englishDict: EnglishDict? = englishPath.flatMap { path in
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
        return nil
    }
    return try? EnglishDict(data: d)
}
let cases = try loadCases(corpusPath)

struct CategoryStats {
    var total = 0
    var exact = 0
    var totalChars = 0
    var hitChars = 0
}

var byCategory: [String: CategoryStats] = [:]
var categoryOrder: [String] = []
var misses: [(EvalCase, String)] = []
var keyLatenciesUs: [Double] = []
keyLatenciesUs.reserveCapacity(cases.reduce(0) { $0 + $1.code.utf8.count } * repeatCount)

let clock = ContinuousClock()
var totalExact = 0
var totalChars = 0
var totalHitChars = 0

for round in 0..<repeatCount {
    for item in cases {
        let engine = Engine(dict: dict)
        if let englishDict { engine.setEnglishDict(englishDict) }
        let session = Session(eng: engine)
        let ctx = useContext ? item.context : ""
        if !ctx.isEmpty {
            session.setLookbehind { ctx.unicodeScalars.last }
            session.setContextBefore { ctx }
        }
        for b in item.code.utf8 {
            let t0 = clock.now
            _ = session.type(b)
            _ = session.hasNextPage
            let dt = t0.duration(to: clock.now)
            let us = Double(dt.components.seconds) * 1e6 + Double(dt.components.attoseconds) / 1e12
            keyLatenciesUs.append(us)
        }
        let actual = session.candidates.first?.text ?? ""
        if round == 0 {
            let exactHit = actual == item.target
            let chars = item.target.count
            let hits = matchedChars(actual, item.target)
            if byCategory[item.category] == nil {
                categoryOrder.append(item.category)
                byCategory[item.category] = CategoryStats()
            }
            byCategory[item.category]!.total += 1
            if exactHit {
                byCategory[item.category]!.exact += 1
                totalExact += 1
            } else {
                misses.append((item, actual))
            }
            byCategory[item.category]!.totalChars += chars
            byCategory[item.category]!.hitChars += hits
            totalChars += chars
            totalHitChars += hits
        }
    }
}

keyLatenciesUs.sort()
let avgUs = keyLatenciesUs.reduce(0, +) / Double(max(1, keyLatenciesUs.count))
let p50Us = keyLatenciesUs.isEmpty ? 0 : keyLatenciesUs[keyLatenciesUs.count / 2]
let p95Us = keyLatenciesUs.isEmpty ? 0 : keyLatenciesUs[min(keyLatenciesUs.count - 1, Int(Double(keyLatenciesUs.count) * 0.95))]
let p99Us = keyLatenciesUs.isEmpty ? 0 : keyLatenciesUs[min(keyLatenciesUs.count - 1, Int(Double(keyLatenciesUs.count) * 0.99))]

print("词表: \(dictPath) (\(dict.count) 条)")
print("语料: \(corpusPath) (\(cases.count) 句, context=\(useContext ? "on" : "off"))")
print("")
print(String(format: "总计: 整句 %d/%d (%.1f%%) | 字准 %d/%d (%.1f%%)",
             totalExact, cases.count, Double(totalExact) * 100.0 / Double(max(1, cases.count)),
             totalHitChars, totalChars, Double(totalHitChars) * 100.0 / Double(max(1, totalChars))))
print(String(format: "延迟: avg %.1f µs | p50 %.1f µs | p95 %.1f µs | p99 %.1f µs (%d keys)",
             avgUs, p50Us, p95Us, p99Us, keyLatenciesUs.count))
print("")
for cat in categoryOrder {
    let s = byCategory[cat]!
    print(String(format: "  %-12s 整句 %2d/%-2d (%5.1f%%) | 字准 %3d/%-3d (%5.1f%%)",
                 (cat as NSString).utf8String!,
                 s.exact, s.total, Double(s.exact) * 100.0 / Double(max(1, s.total)),
                 s.hitChars, s.totalChars, Double(s.hitChars) * 100.0 / Double(max(1, s.totalChars))))
}

if showMisses && !misses.isEmpty {
    print("")
    print("未命中样例 (\(misses.count)):")
    for (item, actual) in misses {
        let ctxTag = item.context.isEmpty ? "" : " [前文:\(item.context)]"
        print("  [\(item.category)] \(item.target) -> \(actual) (\(item.code))\(ctxTag)")
    }
}
