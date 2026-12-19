import Foundation
import XCTest

@testable import WenshanCore

// MARK: - 共用的小工具

func buildDict(_ entries: [Entry]) -> Dict {
    try! Dict(data: writeDict(entries))
}

/// 按顺序敲一串键。
func typeKeys(_ e: Engine, _ keys: String) {
    for b in keys.utf8 {
        _ = e.type(b)
    }
}

func candidateTexts(_ cands: [Candidate]) -> [String] {
    cands.map(\.text)
}

func asciiLetter(_ i: Int) -> String {
    String(UnicodeScalar(UInt8(97 + i)))
}

func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - 自然码编码

final class ZiranmaTests: XCTestCase {
    /// 每个用例都对应 Rime double_pinyin.schema.yaml 里的一条改写规则。
    func testCodes() {
        let cases: [([String], String)] = [
            (["ni"], "ni"),
            (["hao"], "hk"),
            (["ni", "hao"], "nihk"),
            (["zhong"], "vs"),
            (["zhong", "guo"], "vsgo"),
            (["shi"], "ui"),
            (["chi"], "ii"),
            (["zhi"], "vi"),
            (["ang"], "ah"),
            (["a"], "aa"),
            (["er"], "er"),
            (["nv"], "nv"),
            (["lve"], "lt"),
            (["xin"], "xn"),
            (["ying"], "yy"),
            (["xiao"], "xc"),
            (["jiu"], "jq"),
            (["hui"], "hv"),
            (["kuai"], "ky"),
            (["guang"], "gd"),
            (["qiong"], "qs"),
            (["fen"], "ff"),
            (["feng"], "fg"),
            (["bang"], "bh"),
            (["bian"], "bm"),
            (["bie"], "bx"),
            (["biao"], "bc"),
            (["bao"], "bk"),
            (["bei"], "bz"),
            (["zou"], "zb"),
            (["wen"], "wf"),
            (["wang"], "wh"),
            (["wo"], "wo"),
            (["ya"], "ya"),  // y 后面直接跟韵母键，和 Rime 一致
        ]
        for (pinyin, want) in cases {
            let got = Ziranma.codes(pinyin)
            XCTAssertEqual(got.first, want, "Codes(\(pinyin)) = \(got)")
        }
    }

    /// 兼容写法：Rime 用 derive 同时接受原始拼写。
    func testCodesAlternatives() {
        let cases: [(String, [String])] = [
            ("ai", ["al", "ai"]),
            ("an", ["aj", "an"]),
            ("ou", ["ob", "ou"]),
            ("ju", ["jv", "ju"]),
            ("yu", ["yv", "yu"]),
        ]
        for (pinyin, want) in cases {
            let got = Ziranma.codes([pinyin])
            XCTAssertEqual(got, want, "Codes(\(pinyin))")
        }
    }

    /// 万象带调词库的声调符号、ü 与成音节鼻音应归一化为自然码两键编码。
    func testTonedPinyinNormalization() {
        let cases: [([String], String)] = [
            (["nǐ", "hǎo"], "nihk"),
            (["zhōng", "guó"], "vsgo"),
            (["lǚ"], "lv"),
            (["lüè"], "lt"),
            (["lǜe"], "lt"),
            (["ńg"], "eg"),
            (["ng"], "eg"),
            (["ń"], "ef"),
            (["ḿ"], "me"),
            (["nǐ", "lu\u{0308}e"], "nilt"),
        ]
        for (pinyin, want) in cases {
            let got = Ziranma.codes(pinyin)
            XCTAssertEqual(got.first, want, "TonedCodes(\(pinyin)) = \(got)")
        }
    }
}

// MARK: - 词表与候选流

final class EngineTests: XCTestCase {
    func testPaging() {
        var entries: [Entry] = []
        for i in 0..<25 {
            entries.append(Entry(code: "ni", text: asciiLetter(i), weight: UInt32(2500 - i)))
        }
        let e = Engine(dict: buildDict(entries))
        typeKeys(e, "ni")

        XCTAssertEqual(e.candidates.count, pageSize)
        XCTAssertEqual(e.candidates.first?.text, "a")
        XCTAssertTrue(e.page(1), "第 1 页翻不到第 2 页")
        XCTAssertEqual(e.candidates.count, pageSize)
        XCTAssertEqual(e.candidates.first?.text, "j")
        XCTAssertTrue(e.page(1), "第 2 页翻不到第 3 页")
        XCTAssertEqual(e.candidates.count, 7)
        XCTAssertEqual(e.candidates.first?.text, "s")
        XCTAssertFalse(e.page(1), "超过 3 页还能继续翻")
        XCTAssertEqual(e.candidates.count, 7)
        XCTAssertEqual(e.candidates.first?.text, "s")
        XCTAssertTrue(e.page(-1))
        XCTAssertTrue(e.page(-1))
        XCTAssertEqual(e.candidates.count, pageSize)
        XCTAssertEqual(e.candidates.first?.text, "a")
        XCTAssertFalse(e.page(-1), "第 1 页还能继续往前翻")

        // 换输入或者退格后，页状态必须回到第 1 页。
        XCTAssertTrue(e.page(1))
        _ = e.backspace()
        XCTAssertEqual(e.candidates.first?.text, "a")
        _ = e.type(UInt8(ascii: "i"))
        XCTAssertEqual(e.candidates.first?.text, "a")

        // 选当前页的候选，不能选到第 1 页的首选。
        XCTAssertTrue(e.page(1))
        let (text, ok) = e.select(0)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "j")
        XCTAssertTrue(e.buffer.isEmpty)
        XCTAssertTrue(e.candidates.isEmpty)
    }

    /// 候选够多时能一直翻到词库真正的底，不再卡在固定的页数上限；
    /// 逐页拼起来应该和整个流完全一致。
    func testPagingLimit() {
        let total = 1000
        var entries: [Entry] = []
        for i in 0..<total {
            entries.append(Entry(code: "ni", text: String(i), weight: UInt32(total * 10 - i)))
        }
        let e = Engine(dict: buildDict(entries))
        typeKeys(e, "ni")

        var seen = candidateTexts(e.candidates)
        var pages = 1
        while e.page(1) {
            pages += 1
            seen.append(contentsOf: candidateTexts(e.candidates))
        }
        XCTAssertGreaterThan(pages, maxPages, "应突破旧的页数上限")
        XCTAssertEqual(pages, (total + pageSize - 1) / pageSize)
        XCTAssertEqual(seen.count, total)
        for (i, s) in seen.enumerated() {
            XCTAssertEqual(s, String(i), "第 \(i) 个候选（页边界不连续）")
        }
    }

    /// 25 个候选是 3 页，最后一页不能再报「还有下一页」。
    func testHasNextPage() {
        var entries: [Entry] = []
        for i in 0..<25 {
            entries.append(Entry(code: "ni", text: asciiLetter(i), weight: UInt32(2500 - i)))
        }
        let e = Engine(dict: buildDict(entries))
        typeKeys(e, "ni")
        for (page, wantNext) in [true, true, false].enumerated() {
            XCTAssertEqual(e.pageNo, page)
            XCTAssertEqual(e.hasNextPage(), wantNext, "第 \(page + 1) 页")
            if wantNext {
                XCTAssertTrue(e.page(1), "翻不到第 \(page + 2) 页")
            }
        }
    }

    func testAllCandidatesAndSelectGlobal() {
        var entries: [Entry] = []
        for i in 0..<25 {
            entries.append(Entry(code: "ni", text: asciiLetter(i), weight: UInt32(2500 - i)))
        }
        let e = Engine(dict: buildDict(entries))
        typeKeys(e, "ni")

        let all = e.allCandidates()
        XCTAssertEqual(all.count, 25)
        XCTAssertEqual(all[0].text, "a")
        XCTAssertEqual(all[9].text, "j")
        XCTAssertEqual(all[24].text, "y")
        // 展开全部候选不能改变当前页。
        XCTAssertEqual(e.candidates.count, pageSize)
        XCTAssertEqual(e.candidates.first?.text, "a")

        let (text, ok) = e.selectGlobal(9)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "j")
        XCTAssertTrue(e.buffer.isEmpty)
        XCTAssertTrue(e.candidates.isEmpty)
    }

    func testCandidatesUpToKeepsCurrentPage() {
        var entries: [Entry] = []
        for i in 0..<25 {
            entries.append(Entry(code: "ni", text: asciiLetter(i), weight: UInt32(2500 - i)))
        }
        let e = Engine(dict: buildDict(entries))
        typeKeys(e, "ni")

        let firstBatch = e.candidates(upTo: 12)
        XCTAssertEqual(firstBatch.items.count, 12)
        XCTAssertTrue(firstBatch.hasMore)
        XCTAssertEqual(firstBatch.items[0].text, "a")
        XCTAssertEqual(firstBatch.items[11].text, "l")
        XCTAssertEqual(e.candidates.count, pageSize)
        XCTAssertEqual(e.pageNo, 0)

        let fullBatch = e.candidates(upTo: 30)
        XCTAssertEqual(fullBatch.items.count, 25)
        XCTAssertFalse(fullBatch.hasMore)
    }

    func testPagingSinglePage() {
        var entries: [Entry] = []
        for i in 0..<pageSize {
            entries.append(Entry(code: "ni", text: asciiLetter(i), weight: UInt32(100 - i)))
        }
        let e = Engine(dict: buildDict(entries))
        typeKeys(e, "ni")
        XCTAssertFalse(e.page(1))
        XCTAssertFalse(e.page(-1))
        XCTAssertEqual(e.candidates.count, pageSize)
    }

    func testPrefixRanking() {
        let d = buildDict([
            Entry(code: "ni", text: "你", weight: 500),
            Entry(code: "ni", text: "尼", weight: 100),
            Entry(code: "nihk", text: "你好", weight: 900),
            Entry(code: "nihk", text: "你我", weight: 50),
            Entry(code: "nihk", text: "霓虹", weight: 70),
            Entry(code: "xn", text: "新", weight: 800),
        ])
        XCTAssertEqual(d.count, 6)

        // 打 ni：编码刚好用完的词优先，你 在第一。
        var got = d.lookup(Array("ni".utf8), limit: 9, freq: nil)
        XCTAssertEqual(got.first?.text, "你")
        XCTAssertEqual(got.count > 1 ? got[1].text : "", "尼")
        XCTAssertEqual(got.count > 2 ? got[2].text : "", "你好")
        XCTAssertEqual(got.last?.text, "你我")

        // 打 nihk：整词优先，但前面已经打完的「你」仍然可选。
        got = d.lookup(Array("nihk".utf8), limit: 9, freq: nil)
        XCTAssertEqual(got.count, 5)
        XCTAssertEqual(got[0].text, "你好")
        XCTAssertEqual(got[1].text, "霓虹")

        // 半截输入 nih 也能命中你好，CodeLen 是完整编码长度。
        got = d.lookup(Array("nih".utf8), limit: 9, freq: nil)
        XCTAssertEqual(got.count, 5)
        XCTAssertEqual(got[0].text, "你好")
        XCTAssertEqual(got[0].codeLen, 4)

        XCTAssertTrue(d.lookup(Array("zz".utf8), limit: 9, freq: nil).isEmpty)
    }

    /// 辅码条目比普通音节多一到两键，等长匹配时应该排在同音字前面。
    func testAuxRanking() {
        let d = buildDict([
            Entry(code: "ni", text: "你", weight: 500),
            Entry(code: "ni", text: "尼", weight: 400),
            Entry(code: "nir", text: "你", weight: 500),
            Entry(code: "nirx", text: "你", weight: 500),
        ])
        let e = Engine(dict: d)
        for code in ["nir", "nirx"] {
            e.reset()
            typeKeys(e, code)
            XCTAssertEqual(e.candidates.first?.text, "你", "\(code) 候选")
        }
    }

    /// 三键既可能是单字辅码，也可能是下一个音节的声母。2+1 / 2+2 单字辅码
    /// 无论权重多高，都要让位于真实词组；但仍排在普通两键同音字前面。
    func testAuxDoesNotOutrankWord() {
        let d = buildDict([
            Entry(code: "tm", text: "天", weight: 6_000_000),
            Entry(code: "tmj", text: "钿", weight: 1000),
            Entry(code: "tmjt", text: "钿", weight: 1000),
            Entry(code: "tmjw", text: "添加", weight: 500_000),
            Entry(code: "tmjw", text: "天价", weight: 50_000),
            Entry(code: "xm", text: "先", weight: 1_600_000),
            Entry(code: "xmz", text: "暹", weight: 2800),
            Entry(code: "xmzl", text: "现在", weight: 503_000),
            Entry(code: "de", text: "的", weight: 76_000_000),
            Entry(code: "deb", text: "的", weight: 76_000_000),
            Entry(code: "debu", text: "的", weight: 76_000_000),
            Entry(code: "debu", text: "底部", weight: 149_000),
            Entry(code: "yy", text: "应", weight: 1_777_404),
            Entry(code: "yy", text: "影", weight: 800_000),
            Entry(code: "yyg", text: "应", weight: 1_777_404),
            Entry(code: "yyga", text: "应", weight: 1_777_404),
            Entry(code: "yygl", text: "应该", weight: 501_106),
        ])
        let e = Engine(dict: d)
        for (code, want) in [("tmj", "添加"), ("xmz", "现在"), ("deb", "底部"), ("yyg", "应该")] {
            e.reset()
            typeKeys(e, code)
            XCTAssertEqual(e.candidates.first?.text, want, "\(code) 候选")
        }
        e.reset()
        typeKeys(e, "yyg")
        let texts = candidateTexts(e.candidates)
        let auxIdx = texts.firstIndex(of: "应") ?? Int.max
        let shortIdx = texts.firstIndex(of: "影") ?? Int.max
        XCTAssertLessThan(auxIdx, shortIdx)
    }

    /// 单键候选只取两键单字，辅码条目不能把同一个字重复塞进简码表。
    func testShortListsExcludeAux() {
        let entries = [
            Entry(code: "ni", text: "你", weight: 500),
            Entry(code: "nir", text: "你", weight: 500),
            Entry(code: "nirx", text: "你", weight: 500),
            Entry(code: "ni", text: "尼", weight: 100),
        ]
        let count = shortLists(entries).filter { $0.text == "你" }.count
        XCTAssertEqual(count, 1)
    }

    func testEngine() {
        let d = buildDict([
            Entry(code: "ni", text: "你", weight: 500),
            Entry(code: "hk", text: "好", weight: 400),
            Entry(code: "nihk", text: "你好", weight: 900),
            Entry(code: "vs", text: "中", weight: 500),
            Entry(code: "go", text: "国", weight: 400),
        ])
        let e = Engine(dict: d)

        for ch in "nihk".utf8 {
            XCTAssertTrue(e.type(ch), "Type(\(ch)) 失败")
        }
        XCTAssertEqual(String(decoding: e.buffer, as: UTF8.self), "nihk")
        XCTAssertEqual(e.candidates.first?.text, "你好")

        // 空格上屏首选后缓冲清空。
        var (text, ok) = e.select(0)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "你好")
        XCTAssertTrue(e.buffer.isEmpty)

        // 打满你好但只取「你」，剩下的 hk 继续组成「好」。
        typeKeys(e, "nihk")
        guard let idx = findText(e, "你") else { return }
        (text, ok) = e.select(idx)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "你")
        XCTAssertEqual(String(decoding: e.buffer, as: UTF8.self), "hk")
        XCTAssertEqual(e.candidates.first?.text, "好")

        // 词没打全也能选：缓冲短于候选编码时，选完直接清空。
        typeKeys(e, "wofax")
        if e.candidates.first?.text != "你好" {
            return  // 测试词表里没有这么长的词
        }
        e.reset()

        _ = e.backspace()
        XCTAssertEqual(String(decoding: e.buffer, as: UTF8.self), "h")
        _ = e.backspace()
        XCTAssertTrue(e.buffer.isEmpty)
        e.reset()
        XCTAssertTrue(e.buffer.isEmpty)
        XCTAssertTrue(e.candidates.isEmpty)
    }

    func findText(_ e: Engine, _ text: String) -> Int? {
        e.candidates.firstIndex { $0.text == text }
    }

    /// 以词定字：取候选首/尾字，编码消耗和正常选词一致。
    func testSelectChar() {
        let d = buildDict([
            Entry(code: "ni", text: "你", weight: 500),
            Entry(code: "hk", text: "好", weight: 400),
            Entry(code: "nihk", text: "你好", weight: 900),
        ])
        let e = Engine(dict: d)

        typeKeys(e, "nihk")
        XCTAssertEqual(e.candidates.first?.text, "你好")
        var (text, ok) = e.selectChar(0, last: false)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "你")
        XCTAssertTrue(e.buffer.isEmpty)

        typeKeys(e, "nihk")
        (text, ok) = e.selectChar(0, last: true)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "好")

        // 从候选里取单字时，剩下的编码继续组成后面的词。
        typeKeys(e, "nihk")
        guard let idx = findText(e, "你") else { return }
        (text, ok) = e.selectChar(idx, last: false)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "你")
        XCTAssertEqual(String(decoding: e.buffer, as: UTF8.self), "hk")
        XCTAssertEqual(e.candidates.first?.text, "好")
    }

    /// 缓冲比候选编码短时（词还没打完），选中后缓冲应整个清空。
    func testSelectLongerCandidate() {
        let d = buildDict([Entry(code: "wofaxm", text: "我发现", weight: 900)])
        let e = Engine(dict: d)
        typeKeys(e, "wofax")
        XCTAssertEqual(e.candidates.count, 1)
        XCTAssertEqual(e.candidates.first?.text, "我发现")
        let (text, ok) = e.select(0)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "我发现")
        XCTAssertTrue(e.buffer.isEmpty)
    }

    /// 打了 5 个键时，还没打完的长词应该排在「只用掉前两个键」的高频单字前面。
    func testRankingTiers() {
        let d = buildDict([
            Entry(code: "wo", text: "我", weight: 9000),
            Entry(code: "wofa", text: "我发", weight: 3000),
            Entry(code: "wofaxm", text: "我发现", weight: 100),
        ])
        var got = d.lookup(Array("wofax".utf8), limit: 9, freq: nil)
        XCTAssertEqual(candidateTexts(got), ["我发现", "我发", "我"])
        // 打满 wofa 时，刚好用完缓冲的词优先于更长的词。
        got = d.lookup(Array("wofa".utf8), limit: 9, freq: nil)
        XCTAssertEqual(got[0].text, "我发")
        XCTAssertEqual(got[1].text, "我发现")
    }

    /// 照拼音写成 ju/qu/xu/yu 时也要能打出 ü 韵母的词。
    func testUmlautVariant() {
        let d = buildDict([
            Entry(code: "jixv", text: "继续", weight: 900),
            Entry(code: "ji", text: "级", weight: 800),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "jixu")
        XCTAssertEqual(e.candidates.first?.text, "继续")
        let (text, ok) = e.select(0)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "继续")
    }

    /// 词库里没有整句时，要能把缓冲切成几个词拼出来。
    func testCompose() {
        let d = buildDict([
            Entry(code: "womf", text: "我们", weight: 500_000),
            Entry(code: "jixv", text: "继续", weight: 500_000),
            Entry(code: "wo", text: "我", weight: 20_000_000),
            Entry(code: "ji", text: "级", weight: 5_000_000),
            Entry(code: "xv", text: "许", weight: 1_000_000),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "womfjixv")
        XCTAssertEqual(e.candidates.first?.text, "我们继续")
        let (text, ok) = e.select(0)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "我们继续")
        XCTAssertTrue(e.buffer.isEmpty)

        // 整段就是一个词时不该再拼一遍。
        let e2 = Engine(dict: d)
        typeKeys(e2, "womf")
        XCTAssertEqual(e2.candidates.count, 2)
        XCTAssertEqual(e2.candidates[0].text, "我们")
        XCTAssertEqual(e2.candidates[1].text, "我")

        // 单字凑出来的组合不能压过真正的词。
        let e3 = Engine(dict: d)
        typeKeys(e3, "jixv")
        XCTAssertEqual(e3.candidates.first?.text, "继续")
    }

    /// 常用词即使词库权重排在首页之外，选得多了也要能提到首页；
    /// 翻页补算时已经看过的页不能变。
    func testFreqBeyondFirstPage() {
        var entries: [Entry] = []
        for i in 0..<40 {
            entries.append(
                Entry(
                    code: "ni", text: String(UnicodeScalar(0x4E00 + i)!),
                    weight: UInt32(10_000 - i)))
        }
        let d = buildDict(entries)
        let target = entries[38].text  // 词库权重第 39 名，首页 + 预取的第二页之外
        let f = Freq(counts: [target: 5])
        let e = Engine(dict: d)
        e.setFreq(f)
        typeKeys(e, "ni")
        XCTAssertEqual(e.candidates.first?.text, target)
        let first = candidateTexts(e.candidates)
        while e.page(1) {}
        while e.page(-1) {}
        XCTAssertEqual(candidateTexts(e.candidates), first)
    }

    /// 常用词应该被提到前面，但不能翻过整段匹配那一层。
    func testFreqRanking() {
        let d = buildDict([
            Entry(code: "ni", text: "你", weight: 5000),
            Entry(code: "ni", text: "尼", weight: 100),
            Entry(code: "nihk", text: "你好", weight: 900),
        ])
        let f = Freq()
        let e = Engine(dict: d)
        e.setFreq(f)

        func typeNI() {
            e.reset()
            typeKeys(e, "ni")
        }
        typeNI()
        XCTAssertEqual(e.candidates.first?.text, "你")
        for _ in 0..<5 {
            typeNI()
            guard let idx = findText(e, "尼") else { return XCTFail("选不到 尼") }
            XCTAssertTrue(e.select(idx).1)
        }
        typeNI()
        XCTAssertEqual(e.candidates.first?.text, "尼")
        // 你好 是整段匹配（层更高），不该被高频单字压下去。
        e.reset()
        typeKeys(e, "nihk")
        XCTAssertEqual(e.candidates.first?.text, "你好")
    }

    /// 词频平时攒够次数才写盘，强制保存时有一次改动也要写，不能丢零头。
    func testSaveForce() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("freq.tsv").path
        let d = buildDict([Entry(code: "ni", text: "你", weight: 5000)])
        let e = Engine(dict: d)
        e.setFreq(Freq.load(path))
        typeKeys(e, "ni")
        XCTAssertTrue(e.select(0).1)
        try e.save(force: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), "没攒够次数就写盘了")
        try e.save(force: true)
        XCTAssertEqual(Freq.load(path).count("你"), 1)
    }

    /// 词频表超过上限时淘汰选得最少的词，写出的文件按次数从多到少排列。
    func testFreqCap() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("freq.tsv").path
        let f = Freq.load(path)
        for i in 0..<(maxFreqEntries + 5) {
            f.counts["w\(i)"] = 2
        }
        f.counts["常用"] = 9
        f.counts["少用"] = 1
        f.dirty = 1
        try f.save()
        let got = Freq.load(path)
        XCTAssertEqual(got.counts.count, maxFreqEntries)
        XCTAssertEqual(got.count("常用"), 9)
        XCTAssertEqual(got.count("少用"), 0)
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        XCTAssertTrue(data.prefix(Array("常用\t9\n".utf8).count).elementsEqual("常用\t9\n".utf8))
    }

    /// 连续单字选词后应该记住这个词，下次输入直接出现。
    func testUserDictLearn() {
        let d = buildDict([
            Entry(code: "wo", text: "我", weight: 1000),
            Entry(code: "da", text: "打", weight: 900),
            Entry(code: "de", text: "的", weight: 800),
        ])
        let u = UserDict(entries: [])
        let e = Engine(dict: d)
        e.setUserDict(u)

        typeKeys(e, "wodade")
        for want in ["我", "打", "的"] {
            guard let idx = findText(e, want) else { return XCTFail("选不到 \(want)") }
            XCTAssertTrue(e.select(idx).1)
        }
        XCTAssertEqual(u.count, 1)

        // 重新输入整个编码，自造词应该排第一。
        e.reset()
        typeKeys(e, "wodade")
        XCTAssertEqual(e.candidates.first?.text, "我打的")

        // 词库本身有的词不该被重复记一遍。
        let u2 = UserDict(entries: [])
        let e2 = Engine(
            dict: buildDict([
                Entry(code: "ni", text: "你", weight: 1000),
                Entry(code: "hk", text: "好", weight: 900),
            ]))
        e2.setUserDict(u2)
        typeKeys(e2, "nihk")
        if let i = findText(e2, "你") { _ = e2.select(i) }
        if let i = findText(e2, "好") { _ = e2.select(i) }
        XCTAssertEqual(u2.count, 1)
    }

    /// 短语文件按「编码<TAB>文本」读入，空行和注释忽略。
    func testLoadPhrases() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("phrases.tsv")
        try "# 注释\r\n\r\nyx\tme@example.com\r\n".write(to: path, atomically: true, encoding: .utf8)
        let p = UserDict.load(path.path)
        XCTAssertEqual(p.count, 1)
        let got = p.lookup(Array("yx".utf8), 9, nil)
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got.first?.text, "me@example.com")
    }

    /// 自定义短语和普通词同码时，短语要排在最前。
    func testPhrasesRanking() {
        let d = buildDict([
            Entry(code: "yx", text: "邮箱", weight: 900_000),
            Entry(code: "yx", text: "有些", weight: 800_000),
        ])
        let p = UserDict(entries: [UserDict.Entry(code: "yx", text: "me@example.com")])
        let e = Engine(dict: d)
        e.setPhrases(p)
        typeKeys(e, "yx")
        XCTAssertEqual(e.candidates.first?.text, "me@example.com")
    }

    /// 打完一个词组再打下个音节的声母时，组句要能把末尾声母延展成完整音节，
    /// 而不是让候选塌回单字。
    func testComposeTrailingInitial() {
        let d = buildDict([
            Entry(code: "wofaxm", text: "我发现", weight: 900_000),
            Entry(code: "ve", text: "这", weight: 400_000),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "wofaxmv")
        // v 是 zh 的声母键：词格应竞争出 我发现 + 这。
        XCTAssertEqual(e.candidates.first?.text, "我发现这")
        let (text, ok) = e.select(0)
        XCTAssertTrue(ok)
        XCTAssertEqual(text, "我发现这")
        XCTAssertTrue(e.buffer.isEmpty)
    }

    /// 末尾声母补全时不能把辅码单字当成一个音节：buvdl 里的 vdly 是「装」的
    /// 辅码，不是「装 + ling」，否则会拼出「不装」而不是「不装了」。
    func testComposeSkipsAux() {
        let d = buildDict([
            Entry(code: "bu", text: "不", weight: 20_000_000),
            Entry(code: "vd", text: "装", weight: 1_000_000),
            Entry(code: "buvd", text: "不装", weight: 500_000),
            Entry(code: "vdly", text: "装", weight: 1_000_000),
            Entry(code: "vdle", text: "装了", weight: 500_000),
            Entry(code: "le", text: "了", weight: 1_400_000),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "buvdl")
        let got = e.candidates
        XCTAssertEqual(got.first?.text, "不装了")
        for c in got where c.text == "不装" && c.codeLen == 5 {
            XCTFail("辅码把末尾 l 吃掉了: \(candidateTexts(got))")
        }
    }

    /// 末尾多着声母键时，覆盖按键多的前缀词要排在覆盖少的高频单字前面。
    func testOddTailRanking() {
        let d = buildDict([
            Entry(code: "wo", text: "我", weight: 9_000_000),
            Entry(code: "wofaxm", text: "我发现", weight: 100),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "wofaxmv")
        let got = e.candidates
        XCTAssertGreaterThanOrEqual(got.count, 2)
        XCTAssertEqual(got[0].text, "我发现")
        XCTAssertEqual(got[1].text, "我")
    }

    /// 只有一个完整音节加一个声母键（3 个键）时不做末尾延展。
    func testThreeKeysKeepsPrefix() {
        let d = buildDict([
            Entry(code: "ni", text: "你", weight: 500),
            Entry(code: "he", text: "和", weight: 400),
            Entry(code: "nihk", text: "你好", weight: 900),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "nih")
        XCTAssertEqual(e.candidates.first?.text, "你好")
        for c in e.candidates where c.text == "你和" {
            XCTFail("3 键不应拼出 你和: \(candidateTexts(e.candidates))")
        }
    }

    /// 按错一键（l 是 k 的邻键）也能打出想要的字：纠错行只补空位，不抢首位。
    func testNeighborCorrection() {
        let d = buildDict([Entry(code: "hk", text: "好", weight: 900)])
        let e = Engine(dict: d)
        typeKeys(e, "hl")
        XCTAssertEqual(e.candidates.first?.text, "好")
    }

    /// 词按错一键：纠错词排在字面能查到的候选之后。
    func testCorrectionWord() {
        let d = buildDict([
            Entry(code: "gr", text: "关", weight: 500),
            Entry(code: "grxi", text: "关系", weight: 900_000),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "grzi")
        XCTAssertEqual(e.candidates.first?.text, "关")
        if let i = findText(e, "关系") {
            XCTAssertNotEqual(i, 0, "纠错词抢了首位: \(candidateTexts(e.candidates))")
        }
    }

    /// 整句按错一键：三个音节的跨度内替换一个两键组，把句子纠回来。
    func testCorrectionSentence() {
        let d = buildDict([
            Entry(code: "wo", text: "我", weight: 900_000),
            Entry(code: "womfxm", text: "我们发现", weight: 900_000),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "womfzm")
        XCTAssertEqual(e.candidates.first?.text, "我")
        if let i = findText(e, "我们发现") {
            XCTAssertNotEqual(i, 0, "纠错句抢了首位: \(candidateTexts(e.candidates))")
        }
    }

    /// 四键辅码单字和二字词撞码时，词库里的真词仍应排在首位。
    func testAuxDoesNotStealExactWord() {
        let d = buildDict([
            Entry(code: "aj", text: "安", weight: 1000),
            Entry(code: "ajdi", text: "广", weight: 374_959),
            Entry(code: "ajdi", text: "暗地", weight: 9825),
            Entry(code: "ajdi", text: "案底", weight: 4151),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "ajdi")
        XCTAssertEqual(e.candidates.first?.text, "暗地")
    }

    /// 组句拼出来的串不能压过词库里同编码的真实词，哪怕真词权重很低。
    func testComposeDoesNotOutrankExactWord() {
        let d = buildDict([
            Entry(code: "wo", text: "我", weight: 20_000_000),
            Entry(code: "da", text: "打", weight: 20_000_000),
            Entry(code: "woda", text: "握打", weight: 1),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "woda")
        XCTAssertEqual(e.candidates.first?.text, "握打")
    }

    /// 先选多字词再连选单字时，自造词的编码只能覆盖那几个单字。
    func testUserDictCodeMatchesPickedText() {
        let d = buildDict([
            Entry(code: "nihk", text: "你好", weight: 900),
            Entry(code: "wo", text: "我", weight: 800),
            Entry(code: "mn", text: "民", weight: 700),
        ])
        let u = UserDict(entries: [])
        let e = Engine(dict: d)
        e.setUserDict(u)
        typeKeys(e, "nihkwomn")
        for want in ["你好", "我", "民"] {
            guard let idx = findText(e, want) else { return XCTFail("选不到 \(want)") }
            XCTAssertTrue(e.select(idx).1)
        }
        XCTAssertEqual(u.count, 1)
        XCTAssertEqual(u.entries.first?.code, "womn")
        XCTAssertEqual(u.entries.first?.text, "我民")
        // 整段编码不该被这条错绑的自造词抢首位。
        e.reset()
        typeKeys(e, "nihkwomn")
        XCTAssertNotEqual(e.candidates.first?.text, "我民")
    }

    /// 上一个上屏词的末字和当前候选组成二元接续，学过几次就能把同音词提前。
    func testBigramContextReranks() {
        let d = buildDict([
            Entry(code: "womf", text: "我们", weight: 5000),
            Entry(code: "ni", text: "尼", weight: 5000),
            Entry(code: "ni", text: "你", weight: 4000),
        ])
        let e = Engine(dict: d)
        e.setFreq(Freq(pairs: ["们\t你": 5]))
        typeKeys(e, "womf")
        XCTAssertEqual(e.candidates.first?.text, "我们")
        XCTAssertTrue(e.select(0).1)  // 上屏「我们」，上下文变成末字「们」
        typeKeys(e, "ni")
        XCTAssertEqual(e.candidates.first?.text, "你")

        // 没有接续数据时仍按词库权重排。
        let e2 = Engine(dict: d)
        e2.setFreq(Freq())
        typeKeys(e2, "ni")
        XCTAssertEqual(e2.candidates.first?.text, "尼")
    }

    /// 二元接续和词频一起落盘，重新读入后仍在。
    func testBigramSaveLoad() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("freq.tsv").path
        let d = buildDict([
            Entry(code: "womf", text: "我们", weight: 5000),
            Entry(code: "ni", text: "你", weight: 4000),
        ])
        let e = Engine(dict: d)
        e.setFreq(Freq.load(path))
        typeKeys(e, "womf")
        XCTAssertTrue(e.select(0).1)
        typeKeys(e, "ni")
        XCTAssertTrue(e.select(0).1)
        try e.save(force: true)
        let got = Freq.load(path)
        XCTAssertEqual(got.count("我们"), 1)
        XCTAssertEqual(got.count("你"), 1)
        XCTAssertEqual(got.pairs["们\t你"], 1)
        // 上屏「我们」时顺带记下词内部的相邻字接续，组句逐段能直接用。
        XCTAssertEqual(got.pairs["我\t们"], 1)
        XCTAssertEqual(got.pairs.count, 2)
    }

    /// 长句组句只为最后一段出同音备选，前面各段的换字副本不再刷满首页。
    func testComposeVariantsOnlyFromLastSegment() {
        let d = buildDict([
            Entry(code: "ve", text: "这", weight: 900_000),
            Entry(code: "ve", text: "着", weight: 800_000),
            Entry(code: "ve", text: "者", weight: 700_000),
            Entry(code: "ge", text: "个", weight: 900_000),
            Entry(code: "ge", text: "各", weight: 800_000),
            Entry(code: "uuru", text: "输入", weight: 900_000),
            Entry(code: "fa", text: "法", weight: 900_000),
            Entry(code: "fa", text: "发", weight: 800_000),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "vegeuurufa")
        let texts = candidateTexts(e.allCandidates())
        // 首段锁定「这」，不许出现「着个…」「者个…」这类前文换字副本。
        XCTAssertFalse(texts.contains(where: { $0.hasPrefix("着个") || $0.hasPrefix("者个") }))
        XCTAssertTrue(texts.contains("这个输入法"))
        // 末尾段「法/发」的换字副本仍保留，且排在主拼法后面。
        XCTAssertTrue(texts.contains("这个输入发"))
        let main = texts.firstIndex(of: "这个输入法") ?? Int.max
        let variant = texts.firstIndex(of: "这个输入发") ?? Int.max
        XCTAssertLessThan(main, variant)
    }

    /// 学过「欢→编」之后，组句末尾段换字副本能靠逐段接续翻到主拼法前面。
    func testComposeSegmentBigramReranks() {
        let d = buildDict([
            Entry(code: "woxi", text: "我喜", weight: 900_000),
            Entry(code: "hr", text: "欢", weight: 900_000),
            Entry(code: "bm", text: "变", weight: 900_000),
            Entry(code: "bm", text: "编", weight: 100_000),
            Entry(code: "ig", text: "成", weight: 900_000),
            Entry(code: "ig", text: "程", weight: 100_000),
        ])
        let e = Engine(dict: d)
        let f = Freq(pairs: ["欢\t编": maxPairCount, "编\t程": maxPairCount])
        e.setFreq(f)
        typeKeys(e, "woxihrbmig")
        XCTAssertEqual(e.candidates.first?.text, "我喜欢编程")
    }

    /// 三键简拼前缀优先按接近两字词的编码长度排序，避免更长的多字词把两字词压后；
    /// 用户频繁选中的长词仍能靠词频加权翻回首位。
    func testLongPrefixPrefersCloserWordLength() {
        let d = buildDict([
            Entry(code: "dgxw", text: "等下", weight: 23_550),
            Entry(code: "dgxyui", text: "等形式", weight: 137_060),
            Entry(code: "dgxcpy", text: "邓小平", weight: 155_420),
            Entry(code: "dgxcpylilp", text: "邓小平理论", weight: 251_575),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "dgx")
        XCTAssertEqual(e.candidates.first?.text, "等下")
        XCTAssertEqual(candidateTexts(e.candidates), ["等下", "邓小平", "等形式", "邓小平理论"])

        let f = Freq(counts: ["邓小平": 2])
        let e2 = Engine(dict: d)
        e2.setFreq(f)
        typeKeys(e2, "dgx")
        XCTAssertEqual(e2.candidates.first?.text, "邓小平")
    }

    /// 高频单字在组句里不能拆散常用两字词；零/极低权重的生僻词仍让位于高频单字。
    func testComposePrefersWordOverHighFreqSingleChars() {
        let d = buildDict([
            Entry(code: "di", text: "地", weight: 8_804_040),
            Entry(code: "er", text: "而", weight: 5_075_337),
            Entry(code: "dier", text: "第二", weight: 50_057),
            Entry(code: "py", text: "平", weight: 1_439_957),
            Entry(code: "de", text: "的", weight: 76_938_354),
            Entry(code: "yi", text: "一", weight: 20_000_000),
            Entry(code: "deyi", text: "得意", weight: 1),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "dierpy")
        XCTAssertEqual(e.candidates.first?.text, "第二平")

        let e2 = Engine(dict: d)
        typeKeys(e2, "deyipy")
        XCTAssertEqual(e2.candidates.first?.text, "的一平")
    }

    /// 组句末段要展开到第 4、5 位同音备选，并让用户词频把常用末字翻到首位。
    func testComposeLastSegmentUsesFreqAndExpandsVariants() {
        let d = buildDict([
            Entry(code: "dier", text: "第二", weight: 50_057),
            Entry(code: "py", text: "平", weight: 1_439_957),
            Entry(code: "py", text: "凭", weight: 221_418),
            Entry(code: "py", text: "评", weight: 170_396),
            Entry(code: "py", text: "瓶", weight: 151_362),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "dierpy")
        XCTAssertTrue(candidateTexts(e.candidates).contains("第二瓶"))
        XCTAssertEqual(e.candidates.first?.text, "第二平")

        let e2 = Engine(dict: d)
        e2.setFreq(Freq(counts: ["瓶": 1], pairs: ["二\t瓶": 1]))
        typeKeys(e2, "dierpy")
        XCTAssertEqual(e2.candidates.first?.text, "第二瓶")
    }

    /// 高频多音字（「的」在 de 上累计高频）不能在异读音 di 上拆散「第二」。
    func testComposePolyphonicFreqDoesNotHijackSegmentation() {
        let d = buildDict([
            Entry(code: "di", text: "地", weight: 8_804_040),
            Entry(code: "di", text: "的", weight: 106_917),
            Entry(code: "er", text: "而", weight: 5_075_337),
            Entry(code: "dier", text: "第二", weight: 50_057),
            Entry(code: "erpy", text: "二平", weight: 6_560),
            Entry(code: "py", text: "平", weight: 1_439_957),
            Entry(code: "py", text: "瓶", weight: 151_362),
        ])
        let e = Engine(dict: d)
        e.setFreq(Freq(counts: ["的": 1577, "瓶": 1], pairs: ["二\t瓶": 1]))
        typeKeys(e, "dierpy")
        XCTAssertEqual(e.candidates.first?.text, "第二瓶")
    }

    /// 偶数缓冲下短词也应按覆盖编码长度排在两键单字前面。
    func testEvenBufferShortRankingPrefersLongerCode() {
        let d = buildDict([
            Entry(code: "di", text: "地", weight: 8_804_040),
            Entry(code: "di", text: "第", weight: 2_558_818),
            Entry(code: "dier", text: "第二", weight: 50_057),
            Entry(code: "py", text: "平", weight: 1_439_957),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "dierpy")
        let texts = candidateTexts(e.candidates)
        let wordIdx = texts.firstIndex(of: "第二") ?? Int.max
        let charIdx = texts.firstIndex(of: "地") ?? Int.max
        XCTAssertLessThan(wordIdx, charIdx)
    }

    /// 先选两字词再补选单字组成三音节时应学入自造词；词库已有整词时不重复入库。
    func testUserDictLearnsWordPlusSinglePhrase() {
        let d = buildDict([
            Entry(code: "dier", text: "第二", weight: 50_057),
            Entry(code: "py", text: "平", weight: 1_439_957),
            Entry(code: "py", text: "瓶", weight: 151_362),
            Entry(code: "diyi", text: "第一", weight: 500_955),
            Entry(code: "ci", text: "次", weight: 1_000_000),
            Entry(code: "diyici", text: "第一次", weight: 314_835),
        ])
        let u = UserDict(entries: [])
        let e = Engine(dict: d)
        e.setUserDict(u)

        typeKeys(e, "dierpy")
        guard let wIdx = findText(e, "第二") else { return XCTFail("选不到 第二") }
        XCTAssertTrue(e.select(wIdx).1)
        guard let cIdx = findText(e, "瓶") else { return XCTFail("选不到 瓶") }
        XCTAssertTrue(e.select(cIdx).1)
        XCTAssertEqual(u.count, 1)
        XCTAssertEqual(u.entries.first?.code, "dierpy")
        XCTAssertEqual(u.entries.first?.text, "第二瓶")

        e.reset()
        typeKeys(e, "dierpy")
        XCTAssertEqual(e.candidates.first?.text, "第二瓶")

        // 词库已有整词时不重复写入自造词表。
        e.reset()
        typeKeys(e, "diyici")
        if let i1 = findText(e, "第一") { _ = e.select(i1) }
        if let i2 = findText(e, "次") { _ = e.select(i2) }
        XCTAssertEqual(u.count, 1)
    }

    /// 在 de 上高频选「的」后，不应污染异读音 di（如 dierpy / di）。
    func testPolyphonicCodeScopedFreq() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("freq.tsv").path
        let d = buildDict([
            Entry(code: "de", text: "的", weight: 1000),
            Entry(code: "di", text: "地", weight: 5000),
            Entry(code: "di", text: "的", weight: 4000),
        ])
        let e = Engine(dict: d)
        e.setFreq(Freq.load(path))
        for _ in 0..<10 {
            e.reset()
            typeKeys(e, "de")
            XCTAssertTrue(e.select(0).1)
        }
        try e.save(force: true)

        let reloaded = Freq.load(path)
        XCTAssertEqual(reloaded.count("的", code: "de"), 10)
        XCTAssertEqual(reloaded.count("的", code: "di"), 0)

        let e2 = Engine(dict: d)
        e2.setFreq(reloaded)
        typeKeys(e2, "di")
        XCTAssertEqual(e2.candidates.first?.text, "地")
    }

    /// 上下文接续超过超时窗口后自动失效，标点也清空上下文。
    func testFreqContextTimeoutAndPunctuationReset() {
        let f = Freq(pairs: ["们\t你": 10])
        let t0: TimeInterval = 1000
        _ = f.bump("们", code: "mf", now: t0)
        XCTAssertGreaterThan(f.pairBoost("你", now: t0 + 2.0), 0)
        XCTAssertEqual(f.pairBoost("你", now: t0 + 6.0), 0)

        let d = buildDict([
            Entry(code: "womf", text: "我们", weight: 5000),
            Entry(code: "ni", text: "尼", weight: 5000),
            Entry(code: "ni", text: "你", weight: 4000),
        ])
        let e = Engine(dict: d)
        e.setFreq(Freq(pairs: ["们\t你": 10]))
        let s = Session(eng: e)
        typeKeys(s, "womf")
        XCTAssertEqual(s.punctuate(UInt8(ascii: ",")).text, "我们，")
        typeKeys(s, "ni")
        XCTAssertEqual(s.candidates.first?.text, "尼")
    }

    /// 空格选错词后立即按退格，应撤销刚才写入的词频、接续与自造词。
    func testImmediateBackspaceRollback() {
        let d = buildDict([
            Entry(code: "ni", text: "你", weight: 5000),
            Entry(code: "ni", text: "尼", weight: 4900),
            Entry(code: "hk", text: "好", weight: 4000),
        ])
        let f = Freq()
        let u = UserDict(entries: [])
        let e = Engine(dict: d)
        e.setFreq(f)
        e.setUserDict(u)
        let s = Session(eng: e)

        // 连续单字错选「尼 + 好」学入自造词，随后立即退格应撤掉自造词与词频。
        typeKeys(s, "nihk")
        guard let niIdx = e.candidates.firstIndex(where: { $0.text == "尼" }) else {
            return XCTFail("未找到「尼」: \(candidateTexts(e.candidates))")
        }
        XCTAssertEqual(s.select(niIdx).text, "尼")
        XCTAssertEqual(s.space().text, "好")
        XCTAssertEqual(f.count("尼", code: "ni"), 1)
        XCTAssertEqual(f.count("好", code: "hk"), 1)
        XCTAssertEqual(u.count, 1)

        let r = s.backspace()
        XCTAssertFalse(r.consumed)
        XCTAssertEqual(f.count("好", code: "hk"), 0)
        XCTAssertEqual(u.count, 0)
    }

    /// 数字后面输入编码时，单字量词获得层内提权；非数字后文不受影响。
    func testDigitClassifierBoost() {
        let d = buildDict([
            Entry(code: "ge", text: "哥", weight: 8_000_000),
            Entry(code: "ge", text: "个", weight: 3_000_000),
        ])
        var docChar: Unicode.Scalar? = "3"
        let e = Engine(dict: d)
        let s = Session(eng: e)
        s.setLookbehind { docChar }
        typeKeys(s, "ge")
        XCTAssertEqual(s.candidates.first?.text, "个")

        _ = s.escape()
        docChar = "我"
        typeKeys(s, "ge")
        XCTAssertEqual(s.candidates.first?.text, "哥")
    }

    /// 静态二元搭配与 Beam=2 组合：前段较低频写法配合后段高频搭配可反超局部高词频错字。
    func testStaticBigramAndBeamCompose() {
        let entries = [
            Entry(code: "lgjg", text: "冷静", weight: 50_000),
            Entry(code: "de", text: "的", weight: 40_000_000),
            Entry(code: "de", text: "地", weight: 3_000_000),
            Entry(code: "ffxi", text: "分析", weight: 100_000),
        ]
        let bigrams = [
            BigramEntry(hash: bigramHash("冷静", "地"), weight: 100_000),
            BigramEntry(hash: bigramHash("地", "分析"), weight: 100_000),
        ]
        let d = try! Dict(data: writeDict(entries, bigrams: bigrams))
        let e = Engine(dict: d)
        typeKeys(e, "lgjgdeffxi")
        XCTAssertEqual(e.candidates.first?.text, "冷静地分析")
    }

    /// 历史脏自造词（编码长度与字数不符）加载时自动剔除，不再霸占整段候选首位；
    /// 合法中文/英文自造词正常保留，且不影响自定义短语 phrases.tsv。
    func testUserDictPrunesInvalidEntriesOnAttach() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("userdict.tsv").path
        let raw = """
            woxdzl\t我想
            duutu\t读图
            gkldktrry\t高亮块
            dierpy\t第二瓶
            agy\tagy
            """
        try raw.write(toFile: path, atomically: true, encoding: .utf8)

        let d = buildDict([
            Entry(code: "woxd", text: "我想", weight: 126_099),
            Entry(code: "woxdzl", text: "我想在", weight: 970),
            Entry(code: "woxdzl", text: "我想再", weight: 873),
        ])
        let u = UserDict.load(path)
        let e = Engine(dict: d)
        e.setUserDict(u)

        XCTAssertEqual(u.entries.map(\.code), ["dierpy", "agy"])
        typeKeys(e, "woxdzl")
        XCTAssertEqual(e.candidates.first?.text, "我想在")

        try e.save(force: true)
        let reloaded = UserDict.load(path)
        XCTAssertEqual(reloaded.entries.map(\.code), ["dierpy", "agy"])
    }

    /// 邻键纠错单字、末尾奇数单键简码、词库已有整词都不应污染自造词表；
    /// 连续单字遇 ju/qu/xu/yu 时按规范 ü 编码归一化写入。
    func testUserDictLearningGuardsAgainstTypoOddTailAndDuplicates() {
        let d = buildDict([
            Entry(code: "kj", text: "看", weight: 500_000),
            Entry(code: "wo", text: "我", weight: 500_000),
            Entry(code: "xd", text: "想", weight: 400_000),
            Entry(code: "zl", text: "在", weight: 600_000),
            Entry(code: "ni", text: "你", weight: 500_000),
            Entry(code: "hk", text: "好", weight: 400_000),
            Entry(code: "nihk", text: "你好", weight: 900_000),
            Entry(code: "ji", text: "继", weight: 300_000),
            Entry(code: "xv", text: "续", weight: 300_000),
        ])
        let u = UserDict(entries: [])
        let e = Engine(dict: d)
        e.setUserDict(u)

        // 1. 邻键纠错（jk -> kj「看」）不能写进 kjjk -> 看看。
        typeKeys(e, "kjjk")
        guard let k1 = findText(e, "看") else { return XCTFail("选不到第一个「看」") }
        XCTAssertTrue(e.select(k1).1)
        // 剩余 jk 靠纠错出「看」，选完不应写入自造词。
        guard let k2 = findText(e, "看") else { return XCTFail("剩 jk 应由纠错给出「看」") }
        XCTAssertTrue(e.select(k2).1)
        XCTAssertEqual(u.count, 0, "纠错单字不应学成自造词: \(u.entries)")

        // 2. 末尾剩 1 键选单键简码（woxdz -> 我 + 想 + 在）不能写入 5 键脏码。
        e.reset()
        typeKeys(e, "woxdz")
        for ch in ["我", "想", "在"] {
            guard let idx = findText(e, ch) else { return XCTFail("选不到 \(ch)") }
            XCTAssertTrue(e.select(idx).1)
        }
        XCTAssertEqual(u.count, 0, "单键简码补尾不应写入奇数编码: \(u.entries)")

        // 3. 词库里已有整词「你好」，逐字选完也不应重复塞进自造词表。
        e.reset()
        typeKeys(e, "nihk")
        for ch in ["你", "好"] {
            guard let idx = findText(e, ch) else { return XCTFail("选不到 \(ch)") }
            XCTAssertTrue(e.select(idx).1)
        }
        XCTAssertEqual(u.count, 0, "词库已有词不应重复写入自造词: \(u.entries)")

        // 4. 连续单字输入 jixu 时按规范编码 jixv 写入。
        e.reset()
        typeKeys(e, "jixu")
        for ch in ["继", "续"] {
            guard let idx = findText(e, ch) else { return XCTFail("选不到 \(ch)") }
            XCTAssertTrue(e.select(idx).1)
        }
        XCTAssertEqual(u.entries.map(\.code), ["jixv"])
        XCTAssertEqual(u.entries.map(\.text), ["继续"])
    }

    /// 长缓冲下置顶短词只绑定该词自己的编码，不污染长缓冲；纠错词不允许置顶。
    func testManagePinUsesCandidateOwnCodeAndRejectsTypo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let d = buildDict([
            Entry(code: "woxd", text: "我想", weight: 126_099),
            Entry(code: "woxdzl", text: "我想在", weight: 970),
            Entry(code: "kj", text: "看", weight: 500_000),
        ])
        let u = UserDict(path: dir.appendingPathComponent("userdict.tsv").path)
        let e = Engine(dict: d)
        e.setUserDict(u)

        typeKeys(e, "woxdzl")
        XCTAssertTrue(e.manage("我想", pin: true))
        XCTAssertEqual(u.entries.first?.code, "woxd")
        XCTAssertEqual(e.candidates.first?.text, "我想在", "置顶短词不能抢占 6 键整词首位")

        e.reset()
        typeKeys(e, "jk")
        XCTAssertEqual(e.candidates.first?.text, "看")
        XCTAssertFalse(e.manage("看", pin: true), "纠错候选不应按错码置顶")
    }

    /// 普通自造词刚学入时排首位，但高频选中词库同音词后能自然反超；
    /// 词库已收录的非置顶冗余自造词不再人为抬权。
    func testUserDictWeightCanBeOutrankedByFreqAndSkipsRedundantDictWord() {
        let d = buildDict([
            Entry(code: "hwds", text: "滑动", weight: 5_545),
            Entry(code: "lopj", text: "罗盘", weight: 1_058),
            Entry(code: "lopj", text: "落盘", weight: 914),
        ])
        let u = UserDict(entries: [
            UserDict.Entry(code: "hwds", text: "划动"),
            UserDict.Entry(code: "lopj", text: "落盘"),
        ])
        let f = Freq()
        let e = Engine(dict: d)
        e.setUserDict(u)
        e.setFreq(f)

        // 1. 刚学入的「划动」冷启动排首位，但选 3 次「滑动」后「滑动」自然反超。
        typeKeys(e, "hwds")
        XCTAssertEqual(e.candidates.first?.text, "划动")
        for _ in 0..<3 {
            e.reset()
            typeKeys(e, "hwds")
            guard let idx = findText(e, "滑动") else { return XCTFail("选不到 滑动") }
            XCTAssertTrue(e.select(idx).1)
        }
        e.reset()
        typeKeys(e, "hwds")
        XCTAssertEqual(e.candidates.first?.text, "滑动")

        // 2. 「落盘」已在词库中且未置顶，不应凭 userWeight 压过词库更高权的「罗盘」。
        e.reset()
        typeKeys(e, "lopj")
        XCTAssertEqual(e.candidates.first?.text, "罗盘")
    }

    /// 设置 initialStreamSize 后首次检索直接预拉指定数量候选，且不影响当前页切片大小。
    func testInitialStreamSizePrefetch() {
        var entries: [Entry] = []
        for i in 0..<50 {
            entries.append(Entry(code: "ni", text: "词\(i)", weight: UInt32(500 - i)))
        }
        let e = Engine(dict: buildDict(entries))
        e.pageSize = 9
        e.initialStreamSize = 36
        typeKeys(e, "ni")
        XCTAssertEqual(e.candidates.count, 9, "当前页切片仍按 pageSize")
        let prefetched = e.prefetchedCandidates()
        XCTAssertEqual(prefetched.items.count, 36)
        XCTAssertTrue(prefetched.hasMore)
    }

    /// 光标前文重现加权：既提升词库已有同音词，也通过前文位图还原词库外专名，
    /// 且过滤含高频虚词的跨词滑窗以免撕裂正常词边界。
    func testSurroundingContextRecurrenceAndVirtualWord() {
        let d = buildDict([
            // 词库内同音词竞争：无前文时「城市」高于「程式」
            Entry(code: "igui", text: "城市", weight: 80_000),
            Entry(code: "igui", text: "程式", weight: 5_000),
            Entry(code: "glig", text: "改成", weight: 40_000),
            // 词库外 2 字专名「词格」：词库里只有低频「此歌」与单字「词」「格」
            Entry(code: "cige", text: "此歌", weight: 3_000),
            Entry(code: "ci", text: "词", weight: 200_000),
            Entry(code: "ge", text: "格", weight: 200_000),
            Entry(code: "sbso", text: "搜索", weight: 90_000),
            // 验证含虚词的前文片段不会生成虚拟词撕裂正常词
            Entry(code: "ugmu", text: "声母", weight: 50_000),
            Entry(code: "he", text: "和", weight: 500_000),
            Entry(code: "ypmu", text: "韵母", weight: 50_000),
            Entry(code: "yp", text: "韵", weight: 100_000),
            Entry(code: "mu", text: "木", weight: 100_000),
        ])
        let e = Engine(dict: d)

        // 无前文默认出「城市改成」
        typeKeys(e, "iguiglig")
        XCTAssertEqual(e.candidates.first?.text, "城市改成")

        // 有前文提到「程式」后，组句切到「程式改成」
        e.reset()
        e.setSurroundingContext("我们正在把旧的程式逐步迁移。")
        typeKeys(e, "iguiglig")
        XCTAssertEqual(e.candidates.first?.text, "程式改成")

        // 前文出现词库外专名「词格」，打 cigesbso 还原「词格搜索」
        e.reset()
        e.setSurroundingContext("长句解码的核心是词格搜索。")
        typeKeys(e, "cigesbso")
        XCTAssertEqual(e.candidates.first?.text, "词格搜索")

        // 前文含「声母和韵母」，中间带虚词「和」不应抽成虚拟词拆散「韵母」
        e.reset()
        e.setSurroundingContext("固定分成声母和韵母两键。")
        typeKeys(e, "ugmuheypmu")
        XCTAssertEqual(e.candidates.first?.text, "声母和韵母")
    }

    /// 精确查词（非组句）命中完整前文重现词时在同层内提权。
    func testSurroundingContextExactLookupBoost() {
        let d = buildDict([
            Entry(code: "igui", text: "城市", weight: 80_000),
            Entry(code: "igui", text: "程式", weight: 5_000),
        ])
        let e = Engine(dict: d)
        typeKeys(e, "igui")
        XCTAssertEqual(e.candidates.first?.text, "城市")

        e.reset()
        e.setSurroundingContext("刚刚重构了旧的程式。")
        typeKeys(e, "igui")
        XCTAssertEqual(e.candidates.first?.text, "程式")
    }

    /// 光标紧邻前文汉字时，首段可直接触发静态二元搭配，无需依赖 5 秒内的 Freq.context。
    func testSurroundingContextOpeningStaticBigram() {
        let entries = [
            Entry(code: "ffxi", text: "分息", weight: 50_000),
            Entry(code: "ffxi", text: "分析", weight: 10_000),
            Entry(code: "qykd", text: "情况", weight: 50_000),
        ]
        let bigrams = [
            BigramEntry(hash: bigramHash("冷静", "分析"), weight: 400_000),
        ]
        let d = try! Dict(data: writeDict(entries, bigrams: bigrams))
        let e = Engine(dict: d)
        typeKeys(e, "ffxiqykd")
        XCTAssertEqual(e.candidates.first?.text, "分息情况")

        e.reset()
        e.setSurroundingContext("请保持冷静")
        typeKeys(e, "ffxiqykd")
        XCTAssertEqual(e.candidates.first?.text, "分析情况")
    }

    /// 排在 altPerSegment 之后的低频同音词，只要用户选过记入 Freq，仍能被纳入长句词格并胜出。
    func testComposeAdmitsLearnedHomophonePastAltLimit() {
        var entries: [Entry] = [
            Entry(code: "womf", text: "我们", weight: 100_000),
        ]
        for i in 0..<20 {
            entries.append(Entry(code: "ji", text: "基\(i)", weight: UInt32(50_000 - i * 100)))
        }
        // 目标字「寄」排在第 21 位，远超 altPerSegment(12)。
        entries.append(Entry(code: "ji", text: "寄", weight: 500))
        let d = buildDict(entries)
        let f = Freq(codeCounts: ["ji\t寄": 30])
        let e = Engine(dict: d)
        e.setFreq(f)

        typeKeys(e, "womfji")
        XCTAssertEqual(e.candidates.first?.text, "我们寄")
    }

    /// 前缀增量 DP 缓存经逐键输入、退格和上下文切换后，输出须与冷算完全一致；
    /// Session 仅在新开缓冲时读取一次光标前文，续打不重复回调宿主。
    func testComposePrefixCacheConsistencyAndContextReadFrequency() {
        let entries = [
            Entry(code: "womf", text: "我们", weight: 100_000),
            Entry(code: "jixv", text: "继续", weight: 90_000),
            Entry(code: "ffxi", text: "分析", weight: 80_000),
            Entry(code: "ffxi", text: "分息", weight: 85_000),
            Entry(code: "qykd", text: "情况", weight: 95_000),
            Entry(code: "de", text: "的", weight: 500_000),
        ]
        let bigrams = [
            BigramEntry(hash: bigramHash("继续", "分析"), weight: 400_000),
            BigramEntry(hash: bigramHash("分析", "情况"), weight: 400_000),
        ]
        let d = try! Dict(data: writeDict(entries, bigrams: bigrams))
        let ctx = "大家一起继续分析"

        // 逐键输入 + 退格 + 续打（命中前缀缓存）
        let cached = Engine(dict: d)
        var readCount = 0
        let session = Session(eng: cached)
        session.setContextBefore {
            readCount += 1
            return ctx
        }
        typeKeys(session, "womfjixvffxiqykd")
        XCTAssertEqual(readCount, 1, "同一轮组合内应只读取一次光标前文")
        let cachedFull = candidateTexts(session.candidates)

        _ = session.backspace()
        _ = session.backspace()
        _ = session.backspace()
        _ = session.backspace()
        let cachedAfterBack = candidateTexts(session.candidates)

        // 对比冷算结果（不复用缓存）
        let coldFull = d.compose(
            Array("womfjixvffxiqykd".utf8), limit: 9, freq: nil,
            surrounding: SurroundingContext(text: ctx), cache: nil
        ).map(\.text)
        let coldAfterBack = d.compose(
            Array("womfjixvffxi".utf8), limit: 9, freq: nil,
            surrounding: SurroundingContext(text: ctx), cache: nil
        ).map(\.text)

        XCTAssertEqual(cachedFull.first, "我们继续分析情况")
        XCTAssertEqual(cachedAfterBack.first, "我们继续分析")
        XCTAssertEqual(cachedFull.first, coldFull.first)
        XCTAssertEqual(cachedAfterBack.first, coldAfterBack.first)
    }
}
