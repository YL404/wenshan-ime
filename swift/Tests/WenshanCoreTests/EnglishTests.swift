import Foundation
import XCTest

@testable import WenshanCore

func englishDict(_ entries: [EnglishEntry]) -> EnglishDict {
    try! EnglishDict(data: writeEnglishDict(entries))
}

final class EnglishDictTests: XCTestCase {
    func testLookupExactAndPrefix() {
        let d = englishDict([
            EnglishEntry(code: "hello", display: "hello", weight: 300),
            EnglishEntry(code: "hell", display: "hell", weight: 2),
            EnglishEntry(code: "help", display: "Help", weight: 100),
            EnglishEntry(code: "github", display: "GitHub", weight: 0),
        ])
        XCTAssertEqual(d.count, 4)
        XCTAssertEqual(
            d.lookup(Array("hello".utf8), exactOnly: true, limit: 5).map(\.display), ["hello"])
        XCTAssertEqual(
            d.lookup(Array("hell".utf8), exactOnly: false, limit: 5).map(\.display),
            ["hell", "hello"])
        XCTAssertEqual(
            d.lookup(Array("github".utf8), exactOnly: true, limit: 5).map(\.display), ["GitHub"])
    }

    /// 编码字典序靠后但权重更高的前缀补全词不能被 limit 早退漏掉。
    func testPrefixLookupPicksHighestWeightBeyondLexOrder() {
        let d = englishDict([
            EnglishEntry(code: "intera", display: "intera", weight: 10),
            EnglishEntry(code: "interb", display: "interb", weight: 20),
            EnglishEntry(code: "interc", display: "interc", weight: 30),
            EnglishEntry(code: "interd", display: "interd", weight: 40),
            EnglishEntry(code: "intere", display: "intere", weight: 50),
            EnglishEntry(code: "internet", display: "internet", weight: 9000),
        ])
        let hits = d.lookup(Array("inter".utf8), exactOnly: false, limit: 5).map(\.display)
        XCTAssertEqual(hits.first, "internet")
    }
}

final class EnglishCandidateTests: XCTestCase {
    func engine(_ entries: [Entry], _ english: [EnglishEntry]) -> Engine {
        let e = Engine(dict: buildDict(entries))
        e.setEnglishDict(englishDict(english))
        return e
    }

    /// 模拟 Session.type：中文态字母输入会打开英文查询。
    func typeEnglish(_ e: Engine, _ keys: String) {
        for b in keys.utf8 {
            XCTAssertTrue(e.type(b))
            e.englishQuery = true
        }
    }

    /// 精确命中的英文词插在第 2 位，不抢中文首选；空格仍上屏中文。
    func testExactEnglishAfterChineseFirst() {
        let e = engine(
            [Entry(code: "hello", text: "何来哦", weight: 500)],
            [EnglishEntry(code: "hello", display: "hello", weight: 300)])
        typeEnglish(e, "hello")
        XCTAssertEqual(e.candidates.first?.text, "何来哦")
        XCTAssertEqual(e.candidates.count > 1 ? e.candidates[1].text : "", "hello")
        XCTAssertEqual(e.select(1).0, "hello")
        XCTAssertTrue(e.buffer.isEmpty)
    }

    /// 只匹配前缀的补全词追加到末尾，不挤占中文候选。
    func testPrefixEnglishAppended() {
        let e = engine(
            [Entry(code: "hello", text: "何来哦", weight: 500)],
            [
                EnglishEntry(code: "hello", display: "hello", weight: 300),
                EnglishEntry(code: "hellos", display: "hellos", weight: 200),
            ])
        // hello 精确命中插第 2 位，hellos 只是前缀补全，追加到末尾。
        typeEnglish(e, "hello")
        XCTAssertEqual(e.candidates.first?.text, "何来哦")
        XCTAssertEqual(e.candidates[1].text, "hello")
        XCTAssertEqual(e.candidates.last?.text, "hellos")
    }

    /// 词表查不到时给一条原文兜底候选，中文态直接打英文仍能上屏。
    func testRawFallback() {
        let e = engine([], [])
        typeEnglish(e, "zzzzz")
        XCTAssertEqual(e.candidates.first?.text, "zzzzz")
        XCTAssertEqual(e.select(0).0, "zzzzz")
    }

    /// 首字母大写推导 Title，前两个大写推导全大写；专名保留混排形态。
    func testCaseDerivation() {
        let e = engine([], [
            EnglishEntry(code: "hello", display: "hello", weight: 300),
            EnglishEntry(code: "github", display: "GitHub", weight: 200),
        ])
        e.reset()
        typeEnglish(e, "Hello")
        XCTAssertEqual(e.candidates.first?.text, "Hello")

        e.reset()
        typeEnglish(e, "HEllo")
        XCTAssertEqual(e.candidates.first?.text, "HELLO")

        e.reset()
        typeEnglish(e, "Github")
        XCTAssertEqual(e.candidates.first?.text, "GitHub")
    }

    /// 两键精确命中仍给英文候选，但插在中文首选之后；一键不触发。
    func testShortExactEnglishKeepsChineseFirst() {
        let e = engine(
            [Entry(code: "ni", text: "你", weight: 500)],
            [EnglishEntry(code: "ni", display: "Ni", weight: 300)])
        typeEnglish(e, "ni")
        XCTAssertEqual(e.candidates.map(\.text), ["你", "Ni"])

        e.reset()
        typeEnglish(e, "n")
        XCTAssertFalse(e.candidates.contains { $0.text == "Ni" })
    }

    /// 词中间大写：小写前缀后接 Shift+字母，已打的字母不能被吞掉。
    /// 回归 iPhone = i + Shift+P + hone。
    func testShiftLetterKeepsLowercasePrefix() {
        let e = engine([], [
            EnglishEntry(code: "iphone", display: "iPhone", weight: 999),
        ])
        let s = Session(eng: e)
        _ = s.type(UInt8(ascii: "i"))
        _ = s.shiftLetter(UInt8(ascii: "P"))
        for b in "hone".utf8 { _ = s.type(b) }
        XCTAssertEqual(s.preedit, "iPhone")
        XCTAssertEqual(s.candidates.first?.text, "iPhone")
        XCTAssertEqual(s.select(0).text, "iPhone")
    }

    /// 拼音缓冲里按 Shift 也不清空前缀：统一作为英文串继续，词表不认识时
    /// 给原文兜底，回车仍能原样上屏。
    func testShiftLetterAppendsToPinyinBuffer() {
        let e = engine([], [])
        let s = Session(eng: e)
        typeKeys(s, "ni")
        _ = s.shiftLetter(UInt8(ascii: "A"))
        XCTAssertEqual(s.preedit, "niA")
        XCTAssertTrue(s.candidates.contains { $0.text == "niA" })
    }

    /// 驼峰混排（macOS）下中文只有前缀单字（吗）时，英文精确词应排第一。
    func testCamelCaseBeatsChineseShortPrefix() {
        let e = engine(
            [Entry(code: "ma", text: "吗", weight: 5000)],
            [EnglishEntry(code: "macos", display: "macOS", weight: 500)])
        let s = Session(eng: e)
        for b in "mac".utf8 { _ = s.type(b) }
        _ = s.shiftLetter(UInt8(ascii: "O"))
        _ = s.shiftLetter(UInt8(ascii: "S"))
        XCTAssertEqual(s.candidates.first?.text, "macOS")
    }

    /// 中文只命中前缀、辅码单字、组句拼接或纠错时，全小写精确英文词直接排首位。
    func testExactLowercaseEnglishBeatsNonExactChinese() {
        // 1. 仅前缀命中（world -> wo「我」为短匹配）
        let ePrefix = engine(
            [Entry(code: "wo", text: "我", weight: 5000)],
            [EnglishEntry(code: "world", display: "world", weight: 100)])
        typeEnglish(ePrefix, "world")
        XCTAssertEqual(ePrefix.candidates.map(\.text), ["world", "我"])

        // 2. 仅单字辅码命中（what -> wh「王」辅码降为 tierLong）
        let eAux = engine(
            [
                Entry(code: "what", text: "王", weight: 5000),
                Entry(code: "wh", text: "望", weight: 3000),
            ],
            [EnglishEntry(code: "what", display: "what", weight: 100)])
        typeEnglish(eAux, "what")
        XCTAssertEqual(eAux.candidates.first?.text, "what")
        XCTAssertTrue(eAux.candidates.contains { $0.text == "王" })

        // 3. 仅组句拼接命中（hello -> 和 + 来 + 哦，不是词库整词）
        let eCompose = engine(
            [
                Entry(code: "he", text: "和", weight: 5000),
                Entry(code: "la", text: "来", weight: 5000),
                Entry(code: "ll", text: "来", weight: 5000),
                Entry(code: "oo", text: "哦", weight: 5000),
            ],
            [EnglishEntry(code: "hello", display: "hello", weight: 100)])
        typeEnglish(eCompose, "hello")
        XCTAssertEqual(eCompose.candidates.first?.text, "hello")
        XCTAssertTrue(eCompose.candidates.contains { $0.text == "和来哦" })

        // 4. 仅纠错命中（ok -> neighbor 纠错出「老」）
        let eTypo = engine(
            [Entry(code: "ol", text: "老", weight: 5000)],
            [EnglishEntry(code: "ok", display: "OK", weight: 100)])
        typeEnglish(eTypo, "ok")
        XCTAssertEqual(eTypo.candidates.map(\.text), ["OK", "老"])
    }

    /// 用户主动按 Shift 打出大写字母时，即使同拼写存在中文真词，英文仍排首位。
    func testShiftUppercaseEnglishBeatsChineseExact() {
        let e = engine(
            [Entry(code: "name", text: "那么", weight: 9000)],
            [EnglishEntry(code: "name", display: "name", weight: 100)])
        let s = Session(eng: e)
        _ = s.shiftLetter(UInt8(ascii: "N"))
        typeKeys(s, "ame")
        XCTAssertEqual(s.candidates.first?.text, "Name")

        // 同编码全小写仍保持中文整词在首位。
        _ = s.escape()
        typeKeys(s, "name")
        XCTAssertEqual(s.candidates.first?.text, "那么")
        XCTAssertEqual(s.candidates.dropFirst().first?.text, "name")
    }

    /// 退格删空或选词上屏后，englishRun 必须复位，后续大写键按普通拼音处理。
    func testEnglishRunResetsAfterBackspaceAndSelect() {
        let e = engine(
            [Entry(code: "aa", text: "啊", weight: 500)],
            [EnglishEntry(code: "ip", display: "IP", weight: 500)])
        let s = Session(eng: e)
        _ = s.shiftLetter(UInt8(ascii: "I"))
        _ = s.backspace()
        XCTAssertTrue(s.preedit.isEmpty)
        _ = s.type(UInt8(ascii: "A"))
        XCTAssertEqual(s.preedit, "a")
        _ = s.escape()

        _ = s.shiftLetter(UInt8(ascii: "I"))
        _ = s.shiftLetter(UInt8(ascii: "P"))
        XCTAssertEqual(s.select(0).text, "IP")
        _ = s.type(UInt8(ascii: "A"))
        XCTAssertEqual(s.preedit, "a")
    }

    /// 中文后点选英文候选也应补空格，和回车上屏原文一致。
    func testChineseBeforeEnglishCandidateAddsSpace() {
        let e = engine(
            [Entry(code: "ni", text: "你", weight: 500)],
            [EnglishEntry(code: "hello", display: "hello", weight: 500)])
        var doc = ""
        let s = Session(eng: e)
        s.setLookbehind { doc.unicodeScalars.last }
        typeKeys(s, "ni")
        let first = s.select(0)
        doc += first.text
        typeKeys(s, "hello")
        let eng = s.select(0)
        XCTAssertEqual(eng.text, " hello")
    }

    /// 页大小较小时，英文前缀补全只在中文正常候选耗尽后追加，不打乱翻页顺序。
    func testPagingDoesNotReorderEnglishPrefix() {
        let e = engine(
            [
                Entry(code: "abcde", text: "词一", weight: 400),
                Entry(code: "abcde", text: "词二", weight: 300),
                Entry(code: "abcde", text: "词三", weight: 200),
                Entry(code: "abcde", text: "词四", weight: 100),
            ],
            [EnglishEntry(code: "abcdef", display: "abcdef", weight: 900)])
        e.pageSize = 2
        typeEnglish(e, "abcde")
        XCTAssertEqual(e.candidates.map(\.text), ["词一", "词二"])
        XCTAssertTrue(e.page(1))
        XCTAssertEqual(e.candidates.map(\.text), ["词三", "词四"])
        XCTAssertTrue(e.page(1))
        XCTAssertEqual(e.candidates.map(\.text), ["abcdef"])
    }

    /// Shift+B 接 vj 生成「B 站」，前面是中文时上屏仍自动补空格。
    func testMixedSingleUpperLetterAndPinyin() {
        let e = engine(
            [
                Entry(code: "vj", text: "站", weight: 5000),
                Entry(code: "vj", text: "占", weight: 1000),
            ],
            [])
        let doc = "看"
        let s = Session(eng: e)
        s.setLookbehind { doc.unicodeScalars.last }
        _ = s.shiftLetter(UInt8(ascii: "B"))
        typeKeys(s, "vj")
        XCTAssertEqual(s.preedit, "Bvj")
        XCTAssertEqual(s.candidates.first?.text, "B 站")
        XCTAssertEqual(s.candidates.last?.text, "Bvj")
        let res = s.select(0)
        XCTAssertEqual(res.text, " B 站")
        XCTAssertTrue(s.preedit.isEmpty)
    }

    /// 混输长句组句和分段选词：Bvjdm 先组出「B 站点」，先选「B 站」后剩余 dm 继续出「点」。
    func testMixedComposeAndPartialSelect() {
        let e = engine(
            [
                Entry(code: "vj", text: "站", weight: 5000),
                Entry(code: "dm", text: "点", weight: 4000),
            ],
            [])
        let s = Session(eng: e)
        _ = s.shiftLetter(UInt8(ascii: "B"))
        typeKeys(s, "vjdm")
        XCTAssertEqual(s.candidates.first?.text, "B 站点")
        guard let partialIdx = s.candidates.firstIndex(where: { $0.text == "B 站" }) else {
            return XCTFail("缺少可继续组词的混输短候选 B 站")
        }
        XCTAssertEqual(s.select(partialIdx).text, "B 站")
        XCTAssertEqual(s.preedit, "dm")
        XCTAssertEqual(s.candidates.first?.text, "点")
    }

    /// 全大写缩写和英文词典词也能接双拼后缀，并且支持 ü 变体。
    func testMixedAcronymAndEnglishWordPrefix() {
        let e = engine(
            [
                Entry(code: "vuuu", text: "助手", weight: 5000),
                Entry(code: "uddm", text: "商店", weight: 5000),
                Entry(code: "bm", text: "版", weight: 5000),
                Entry(code: "jixv", text: "继续", weight: 5000),
            ],
            [
                EnglishEntry(code: "app", display: "app", weight: 900),
                EnglishEntry(code: "iphone", display: "iPhone", weight: 900),
            ])
        let s = Session(eng: e)
        _ = s.shiftLetter(UInt8(ascii: "A"))
        _ = s.shiftLetter(UInt8(ascii: "I"))
        typeKeys(s, "vuuu")
        XCTAssertEqual(s.candidates.first?.text, "AI 助手")

        _ = s.escape()
        _ = s.shiftLetter(UInt8(ascii: "A"))
        typeKeys(s, "ppuddm")
        XCTAssertEqual(s.candidates.first?.text, "App 商店")

        _ = s.escape()
        _ = s.type(UInt8(ascii: "i"))
        _ = s.shiftLetter(UInt8(ascii: "P"))
        typeKeys(s, "honebm")
        XCTAssertEqual(s.candidates.first?.text, "iPhone 版")

        _ = s.escape()
        _ = s.shiftLetter(UInt8(ascii: "A"))
        typeKeys(s, "jixu")
        XCTAssertEqual(s.candidates.first?.text, "A 继续")
    }

    /// 精确英文单词优先级高于拆字混排；全小写和单字母后缀不误触发混输。
    func testMixedDoesNotStealExactEnglishOrLowercase() {
        let e = engine(
            [
                Entry(code: "aj", text: "安", weight: 9000),
                Entry(code: "vj", text: "站", weight: 9000),
                Entry(code: "bu", text: "不", weight: 9000),
            ],
            [
                EnglishEntry(code: "fan", display: "fan", weight: 100),
            ])
        let s = Session(eng: e)
        _ = s.shiftLetter(UInt8(ascii: "F"))
        typeKeys(s, "aj")
        // F + aj 在无精确英文词时出「F 安」
        XCTAssertEqual(s.candidates.first?.text, "F 安")

        // 精确命中英文单词 fan 时，Fan 必须排在「F 安」前面。
        let e2 = engine(
            [Entry(code: "an", text: "安", weight: 9000)],
            [EnglishEntry(code: "fan", display: "fan", weight: 100)])
        let s2 = Session(eng: e2)
        _ = s2.shiftLetter(UInt8(ascii: "F"))
        typeKeys(s2, "an")
        XCTAssertEqual(s2.candidates.first?.text, "Fan")
        XCTAssertTrue(s2.candidates.contains { $0.text == "F 安" })

        // 全小写 bvj 不拆成「b 站」。
        _ = s.escape()
        typeKeys(s, "bvj")
        XCTAssertFalse(s.candidates.contains { $0.text == "b 站" })

        // 单键后缀（Bv）不误拆，保持原文兜底。
        _ = s.escape()
        _ = s.shiftLetter(UInt8(ascii: "B"))
        _ = s.type(UInt8(ascii: "v"))
        XCTAssertEqual(s.candidates.first?.text, "Bv")
    }

    /// 选过「B 站」后词频会把「B 站」学到权重更高的同音字前面。
    func testMixedCandidateFreqLearning() {
        let e = engine(
            [
                Entry(code: "vj", text: "战", weight: 9000),
                Entry(code: "vj", text: "站", weight: 5000),
            ],
            [])
        e.setFreq(Freq())
        let s = Session(eng: e)
        _ = s.shiftLetter(UInt8(ascii: "B"))
        typeKeys(s, "vj")
        XCTAssertEqual(s.candidates.first?.text, "B 战")
        for _ in 0..<5 {
            guard let idx = s.candidates.firstIndex(where: { $0.text == "B 站" }) else {
                return XCTFail("找不到 B 站")
            }
            XCTAssertEqual(s.select(idx).text, "B 站")
            _ = s.shiftLetter(UInt8(ascii: "B"))
            typeKeys(s, "vj")
        }
        XCTAssertEqual(s.candidates.first?.text, "B 站")
    }

    /// 奇数简拼按英文词频阈值切分默认首位，且支持同缓冲竞争学习反超、退格回滚与持久化。
    func testOddShuangpinThresholdAndCompetitionLearning() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wenshan-mix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let freqPath = dir.appendingPathComponent("freq.tsv").path

        let e = engine(
            [
                Entry(code: "keng", text: "可能", weight: 500_000),
                Entry(code: "buts", text: "不同", weight: 300_000),
                Entry(code: "gpui", text: "滚石", weight: 4_000),
            ],
            [
                EnglishEntry(code: "ken", display: "ken", weight: 2_429),
                EnglishEntry(code: "but", display: "but", weight: 347_086),
                EnglishEntry(code: "gpu", display: "GPU", weight: 12),
            ])
        let f = Freq.load(freqPath)
        e.setFreq(f)
        let s = Session(eng: e)

        // 1. 强中文简拼 + 中低频英文：冷启动中文排首位，英文排第 2。
        typeKeys(s, "ken")
        XCTAssertEqual(s.candidates.prefix(2).map(\.text), ["可能", "ken"])

        // 选一次英文 ken 后反超到首位；紧接着退格应回滚回「可能」。
        XCTAssertEqual(s.select(1).text, "ken")
        typeKeys(s, "ken")
        XCTAssertEqual(s.candidates.first?.text, "ken")
        _ = s.escape()

        // 演示退格回滚：先选一次「可能」再退格不计入；改测重新建一个独立引擎验证立即退格。
        let eRollback = engine(
            [Entry(code: "keng", text: "可能", weight: 500_000)],
            [EnglishEntry(code: "ken", display: "ken", weight: 2_429)])
        eRollback.setFreq(Freq())
        let sRollback = Session(eng: eRollback)
        typeKeys(sRollback, "ken")
        XCTAssertEqual(sRollback.select(1).text, "ken")
        _ = sRollback.backspace()
        typeKeys(sRollback, "ken")
        XCTAssertEqual(sRollback.candidates.first?.text, "可能")

        // 2. 强中文简拼 + 超高频英文：冷启动英文排首位，选一次中文后反超。
        typeKeys(s, "but")
        XCTAssertEqual(s.candidates.prefix(2).map(\.text), ["but", "不同"])
        XCTAssertEqual(s.select(1).text, "不同")
        typeKeys(s, "but")
        XCTAssertEqual(s.candidates.first?.text, "不同")
        _ = s.escape()

        // 3. 弱中文简拼（< 20_000）不拦路，GPU 冷启动排首位。
        typeKeys(s, "gpu")
        XCTAssertEqual(s.candidates.first?.text, "GPU")
        _ = s.escape()

        // 4. 按完整 4 键打「不同」不应污染 3 键缓冲的偏好；落盘重读后偏好保持。
        try e.save(force: true)
        let reloaded = Freq.load(freqPath)
        XCTAssertEqual(reloaded.mixPref("ken", isEnglish: true), 1)
        XCTAssertEqual(reloaded.mixPref("but", isEnglish: false), 1)
        let e2 = engine(
            [
                Entry(code: "keng", text: "可能", weight: 500_000),
                Entry(code: "buts", text: "不同", weight: 300_000),
            ],
            [
                EnglishEntry(code: "ken", display: "ken", weight: 2_429),
                EnglishEntry(code: "but", display: "but", weight: 347_086),
            ])
        e2.setFreq(reloaded)
        let s2 = Session(eng: e2)
        typeKeys(s2, "ken")
        XCTAssertEqual(s2.candidates.first?.text, "ken")
        _ = s2.escape()
        typeKeys(s2, "but")
        XCTAssertEqual(s2.candidates.first?.text, "不同")
    }

    /// 5 键以上英文前缀在中文无真词覆盖时前置到首页（不被大量短前缀单字挡住），
    /// 且选中过一次后凭词频排序直接冲上首位。
    func testPrefixEnglishPromotedAndFreqLearned() {
        var zhEntries: [Entry] = []
        // 塞满 25 个 an 单字，保证正常候选在默认 18 条窗口下不会 exhausted。
        let anChars = Array("安按案暗岸氨鞍俺胺庵黯谙桉鹌铵广厂严产单蛋弹淡担丹")
        for (idx, ch) in anChars.enumerated() {
            zhEntries.append(Entry(code: "an", text: String(ch), weight: UInt32(50_000 - idx * 100)))
        }
        zhEntries.append(Entry(code: "ti", text: "提", weight: 40_000))
        zhEntries.append(Entry(code: "gr", text: "关", weight: 20_000))
        zhEntries.append(Entry(code: "ge", text: "个", weight: 40_000))

        let e = engine(
            zhEntries,
            [
                EnglishEntry(code: "antigen", display: "antigen", weight: 292),
                EnglishEntry(code: "antigens", display: "antigens", weight: 199),
                EnglishEntry(code: "antigua", display: "antigua", weight: 84),
                EnglishEntry(code: "antigravity", display: "antigravity", weight: 11),
            ])
        e.setFreq(Freq())
        let s = Session(eng: e)

        // antigrav 没有中文组句（av 非合法音节），antigravity 直接排首页首位。
        typeKeys(s, "antigrav")
        XCTAssertEqual(s.candidates.first?.text, "antigravity")
        _ = s.escape()

        // antigr 有中文单字组句（安提关），冷启动英文前缀排首页第 2 位，不再被 25 个 an 单字挡住。
        typeKeys(s, "antigr")
        XCTAssertEqual(s.candidates.dropFirst().first?.text, "antigravity")
        XCTAssertEqual(s.select(1).text, "antigravity")

        // 选过一次 antigravity 后，打 5 键 antig 即凭用户词频压过更高静态权重的 antigen 与中文组句排首位。
        typeKeys(s, "antig")
        XCTAssertEqual(s.candidates.first?.text, "antigravity")
    }

    /// 英文轻量容错：覆盖相邻颠倒、漏键、多键、邻键误触、打错+没打全、长词两处错误及词首错误。
    func testEnglishFuzzyMatching() {
        let e = engine(
            [Entry(code: "an", text: "安", weight: 50_000)],
            [
                EnglishEntry(code: "antigravity", display: "antigravity", weight: 11),
                EnglishEntry(code: "antigen", display: "antigen", weight: 292),
                EnglishEntry(code: "hello", display: "hello", weight: 500),
            ])
        let s = Session(eng: e)

        for typo in [
            "antigraivty",  // 相邻颠倒
            "antigravty",   // 漏键
            "antigraviity", // 多键
            "antigrabity",  // 邻键误触 (b <-> v)
            "antigraiv",    // 打错 + 没打全
            "antigrativy",  // 8 字母以上允许 2 处编辑
            "natigravity",  // 首两键颠倒
            "sntigravity",  // 首字母邻键误触
            "atigravity",   // 漏打第 2 个字母
        ] {
            _ = s.escape()
            typeKeys(s, typo)
            XCTAssertEqual(
                s.candidates.first?.text, "antigravity",
                "期望 \(typo) 容错首选 antigravity，实际: \(s.candidates.map(\.text))")
        }

        // 邻键替换在同编辑距离下优先于非邻键替换。
        let d = englishDict([
            EnglishEntry(code: "power", display: "power", weight: 100),
            EnglishEntry(code: "mower", display: "mower", weight: 100),
        ])
        // o 是 p 的邻键，不是 m 的邻键；oower 应优先匹配 power。
        let hits = d.fuzzyLookup(Array("oower".utf8), limit: 2)
        XCTAssertEqual(hits.first?.display, "power")
    }

    /// 词库未收录的英文词经回车累计满 5 次自动学入用户词表，支持退格回滚、前缀补全与容错，
    /// 且不会污染普通双拼查词。
    func testAutoLearnUnlistedEnglishAfterThreshold() {
        let e = engine(
            [Entry(code: "cu", text: "粗", weight: 5_000)],
            [EnglishEntry(code: "cursor", display: "cursor", weight: 100)])
        let f = Freq()
        let u = UserDict(entries: [])
        e.setFreq(f)
        e.setUserDict(u)
        let s = Session(eng: e)

        func commitEnter(_ word: String) {
            for b in word.utf8 {
                if b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z") {
                    _ = s.shiftLetter(b)
                } else {
                    _ = s.type(b)
                }
            }
            XCTAssertEqual(s.returnKey().text, word)
        }

        // 前 4 次还不学入。
        for _ in 0..<4 {
            commitEnter("CursorIDE")
        }
        XCTAssertFalse(u.hasEnglish)

        // 第 5 次学入，紧接着退格应撤回本次计数与词条。
        commitEnter("CursorIDE")
        XCTAssertTrue(u.hasEnglish)
        _ = s.backspace()
        XCTAssertFalse(u.hasEnglish)
        XCTAssertEqual(f.count("CursorIDE", code: "cursoride"), 4)

        // 再打第 5 次确认学入，后续前缀与容错均可命中，且不干扰 2 键双拼 cu。
        commitEnter("CursorIDE")
        XCTAssertTrue(u.hasEnglish)

        typeKeys(s, "cu")
        XCTAssertEqual(s.candidates.first?.text, "粗")
        XCTAssertFalse(s.candidates.contains { $0.text == "CursorIDE" })
        _ = s.escape()

        typeKeys(s, "cursori")
        XCTAssertEqual(s.candidates.first?.text, "CursorIDE")
        _ = s.escape()

        typeKeys(s, "cusroride")
        XCTAssertEqual(s.candidates.first?.text, "CursorIDE")
    }
}
