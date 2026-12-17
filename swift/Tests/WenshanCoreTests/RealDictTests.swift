import Foundation
import XCTest

@testable import WenshanCore

/// 真实词表上的冒烟测试。dict.bin 是生成物，没有就跳过。
final class RealDictTests: XCTestCase {
    func loadDict() throws -> Dict {
        let candidates = ["../dict.bin", "dict.bin"]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return try Dict(data: Data(contentsOf: URL(fileURLWithPath: path)))
        }
        throw XCTSkip("没有 dict.bin，先跑 sh scripts/build.sh")
    }

    func loadEnglishDict() -> EnglishDict? {
        let candidates = ["../english.bin", "english.bin"]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return try? EnglishDict(data: Data(contentsOf: URL(fileURLWithPath: path)))
        }
        return nil
    }

    func testRealDict() throws {
        let d = try loadDict()
        XCTAssertGreaterThan(d.count, 100_000)

        let e = Engine(dict: d)
        typeKeys(e, "nihk")
        XCTAssertEqual(e.candidates.first?.text, "你好")

        let e2 = Engine(dict: d)
        typeKeys(e2, "womfjixv")
        XCTAssertEqual(e2.candidates.first?.text, "我们继续")

        let e3 = Engine(dict: d)
        typeKeys(e3, "wofaxmv")
        XCTAssertEqual(e3.candidates.first?.text, "我发现这")

        let eYyg = Engine(dict: d)
        typeKeys(eYyg, "yyg")
        XCTAssertEqual(eYyg.candidates.first?.text, "应该")

        let eDgx = Engine(dict: d)
        typeKeys(eDgx, "dgx")
        XCTAssertTrue(
            eDgx.candidates.prefix(3).contains { $0.text == "等下" },
            "dgx 前三名应包含「等下」，实际: \(candidateTexts(eDgx.candidates))")

        let eWof = Engine(dict: d)
        typeKeys(eWof, "wof")
        XCTAssertEqual(eWof.candidates.first?.text, "我方")

        let eDierpy = Engine(dict: d)
        let uDierpy = UserDict(entries: [])
        eDierpy.setUserDict(uDierpy)
        eDierpy.setFreq(Freq())
        typeKeys(eDierpy, "dierpy")
        let dierpyTexts = candidateTexts(eDierpy.candidates)
        XCTAssertTrue(
            dierpyTexts.first == "第二瓶" || dierpyTexts.first == "第二平",
            "dierpy 首位应为「第二瓶」或「第二平」，实际: \(dierpyTexts)")
        let dierIdx = dierpyTexts.firstIndex(of: "第二") ?? Int.max
        let diIdx = dierpyTexts.firstIndex(of: "地") ?? Int.max
        XCTAssertLessThan(dierIdx, diIdx, "「第二」应排在单字「地」之前: \(dierpyTexts)")

        // 先选「第二」再选「评」，下次打 dierpy 应学成自造词并排到首位。
        XCTAssertTrue(eDierpy.select(dierIdx).1)
        guard let pingIdx = eDierpy.candidates.firstIndex(where: { $0.text == "评" }) else {
            return XCTFail("剩余缓冲 py 未给出「评」: \(candidateTexts(eDierpy.candidates))")
        }
        XCTAssertTrue(eDierpy.select(pingIdx).1)
        eDierpy.reset()
        typeKeys(eDierpy, "dierpy")
        XCTAssertEqual(eDierpy.candidates.first?.text, "第二评")

        // 万象词库与静态搭配质量校验。
        for (code, want) in [
            ("lgjyde", "冷静地"),
            ("dlkbvk", "戴口罩"),
            ("fjyyqykd", "反映情况"),
            ("iulejqdm", "出了酒店"),
            ("zodeui", "做的事"),
            ("lgjydeffxi", "冷静地分析"),
        ] {
            let ew = Engine(dict: d)
            typeKeys(ew, code)
            XCTAssertEqual(
                ew.candidates.first?.text, want,
                "\(code) 期望首选「\(want)」，实际: \(candidateTexts(ew.candidates))")
        }

        // 数字后量词提权（1 + ge -> 个）。
        let eDigit = Engine(dict: d)
        let sDigit = Session(eng: eDigit)
        sDigit.setLookbehind { "1" }
        typeKeys(sDigit, "ge")
        XCTAssertEqual(sDigit.candidates.first?.text, "个")

        let e4 = Engine(dict: d)
        if let eng = loadEnglishDict() { e4.setEnglishDict(eng) }
        let s4 = Session(eng: e4)
        _ = s4.shiftLetter(UInt8(ascii: "B"))
        typeKeys(s4, "vj")
        XCTAssertTrue(
            candidateTexts(s4.candidates).contains("B 站"),
            "B + vj 首页应包含「B 站」，实际: \(candidateTexts(s4.candidates))")

        if let eng = loadEnglishDict() {
            for word in ["what", "hello", "world", "string", "api", "app", "gpu", "but"] {
                let e = Engine(dict: d)
                e.setEnglishDict(eng)
                let s = Session(eng: e)
                typeKeys(s, word)
                XCTAssertEqual(
                    s.candidates.first?.text.lowercased(), word,
                    "期望 \(word) 排在首位，实际: \(candidateTexts(s.candidates))")
            }
            for (code, expected) in [
                ("haha", "哈哈"), ("name", "那么"), ("ai", "哎"),
                ("ken", "可能"), ("key", "可以"),
            ] {
                let e = Engine(dict: d)
                e.setEnglishDict(eng)
                let s = Session(eng: e)
                typeKeys(s, code)
                XCTAssertEqual(
                    s.candidates.first?.text, expected,
                    "期望中文 \(expected) 保持首位，实际: \(candidateTexts(s.candidates))")
            }

            // 打 ios 时过滤掉当前系统字体无法渲染的生僻扩展区字符（如 𦁶 U+26076），
            // 同时保留系统可渲染的扩展区字（如 𰻝）。
            let eIOS = Engine(dict: d)
            eIOS.setEnglishDict(eng)
            let sIOS = Session(eng: eIOS)
            typeKeys(sIOS, "ios")
            let iosTexts = candidateTexts(sIOS.candidates)
            XCTAssertEqual(iosTexts.first, "iOS")
            XCTAssertFalse(
                iosTexts.contains("\u{26076}"),
                "ios 首页不应出现无法渲染的缺字 𦁶，实际: \(iosTexts)")
            XCTAssertTrue(
                iosTexts.allSatisfy { GlyphSupport.canRender($0) },
                "ios 首页候选应全部可渲染，实际: \(iosTexts)")

            let eBiang = Engine(dict: d)
            typeKeys(eBiang, "bd")
            XCTAssertTrue(
                eBiang.allCandidates().contains { $0.text == "\u{30EDD}" },
                "系统可渲染的扩展区汉字 𰻝 应保留")

            // antigravity：没打全与打错都能在首页出候选，选过一次后 5 键 antig 直接首位。
            let eAnti = Engine(dict: d)
            eAnti.setEnglishDict(eng)
            eAnti.setFreq(Freq())
            let sAnti = Session(eng: eAnti)
            typeKeys(sAnti, "antigrav")
            XCTAssertEqual(sAnti.candidates.first?.text, "antigravity")
            _ = sAnti.escape()

            typeKeys(sAnti, "antigr")
            XCTAssertTrue(
                sAnti.candidates.prefix(2).contains { $0.text == "antigravity" },
                "antigr 前两位应包含 antigravity，实际: \(candidateTexts(sAnti.candidates))")
            let antiIdx = sAnti.candidates.firstIndex { $0.text == "antigravity" }!
            XCTAssertEqual(sAnti.select(antiIdx).text, "antigravity")

            typeKeys(sAnti, "antig")
            XCTAssertEqual(sAnti.candidates.first?.text, "antigravity")
            _ = sAnti.escape()

            for typo in ["antigraiv", "antigravty", "antigraivty", "antigrabity"] {
                _ = sAnti.escape()
                typeKeys(sAnti, typo)
                XCTAssertEqual(
                    sAnti.candidates.first?.text, "antigravity",
                    "期望 \(typo) 容错首位 antigravity，实际: \(candidateTexts(sAnti.candidates))")
            }

            // 真实词表上的动态日期/时间锚点校验：每个触发词都能命中真实锚点并紧跟其后。
            var fixedCal = Calendar(identifier: .gregorian)
            fixedCal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
            let fixedDate = fixedCal.date(
                from: DateComponents(
                    calendar: fixedCal, timeZone: fixedCal.timeZone,
                    year: 2026, month: 12, day: 13, hour: 15, minute: 23, second: 51))!
            let eDyn = Engine(dict: d)
            eDyn.setEnglishDict(eng)
            eDyn.now = { fixedDate }
            eDyn.dynamicCalendar = fixedCal
            let sDyn = Session(eng: eDyn)
            for (code, anchor, firstDynamic) in [
                ("riqi", "日期", "2026-12-13"),
                ("jntm", "今天", "2026-12-13"),
                ("mytm", "明天", "2026-12-14"),
                ("zotm", "昨天", "2026-12-12"),
                ("uijm", "时间", "15:23"),
                ("xmzl", "现在", "15:23"),
                ("xyqi", "星期", "星期日"),
                ("vbji", "周几", "周日"),
                ("nsli", "农历", "丙午年冬月初五"),
                ("uijmio", "时间戳", "1797146631"),
                ("date", "date", "2026-12-13"),
                ("time", "time", "15:23"),
                ("now", "now", "2026-12-13 15:23"),
                ("week", "week", "星期日"),
                ("timestamp", "timestamp", "1797146631"),
            ] {
                _ = sDyn.escape()
                typeKeys(sDyn, code)
                let texts = candidateTexts(sDyn.candidates)
                guard let idx = texts.firstIndex(of: anchor) else {
                    XCTFail("\(code) 首页未命中锚点「\(anchor)」，实际: \(texts)")
                    continue
                }
                XCTAssertEqual(
                    texts.dropFirst(idx + 1).first, firstDynamic,
                    "\(code) 期望「\(anchor)」后紧跟 \(firstDynamic)，实际: \(texts)")
            }
        }
    }

    /// 只打印耗时，不做断言；release 下跑更接近实际。
    func testPerformance() throws {
        #if DEBUG
        throw XCTSkip("性能用例在 release 下跑：swift test -c release --filter RealDictTests")
        #endif
        let d = try loadDict()
        let eng = loadEnglishDict()
        let freq = Freq(counts: ["一": 3, "我们": 3])
        for keys in ["yi", "nihk", "ken", "wofaxmv", "womfjixvuiyi", "antigr", "antigraiv"] {
            let n = 500
            let start = Date()
            for _ in 0..<n {
                let e = Engine(dict: d)
                if let eng { e.setEnglishDict(eng) }
                e.setFreq(freq)
                let s = Session(eng: e)
                for b in keys.utf8 {
                    _ = s.type(b)
                    _ = s.hasNextPage
                }
            }
            let us = Date().timeIntervalSince(start) * 1e6 / Double(n * keys.utf8.count)
            print(String(format: "%@: %.1f µs/key", keys, us))
        }
    }
}
