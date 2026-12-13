import Foundation
import XCTest

@testable import WenshanCore

final class DynamicCandidatesTests: XCTestCase {
    private func makeCalendar(tzSeconds: Int = 8 * 3600) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: tzSeconds)!
        return cal
    }

    private func makeDate(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0,
        calendar: Calendar
    ) -> Date {
        let comps = DateComponents(
            calendar: calendar, timeZone: calendar.timeZone,
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: second)
        return calendar.date(from: comps)!
    }

    private func makeTestDict() -> Dict {
        buildDict([
            Entry(code: "riqi", text: "日期", weight: 500_000),
            Entry(code: "riqi", text: "日企", weight: 100_000),
            Entry(code: "jntm", text: "今天", weight: 900_000),
            Entry(code: "mytm", text: "明天", weight: 800_000),
            Entry(code: "zotm", text: "昨天", weight: 700_000),
            Entry(code: "uijm", text: "时间", weight: 900_000),
            Entry(code: "uijm", text: "事件", weight: 800_000),
            Entry(code: "uijm", text: "实践", weight: 700_000),
            Entry(code: "xmzl", text: "现在", weight: 900_000),
            Entry(code: "xyqi", text: "星期", weight: 600_000),
            Entry(code: "vbji", text: "周几", weight: 500_000),
            Entry(code: "nsli", text: "农历", weight: 500_000),
            Entry(code: "uijmio", text: "时间戳", weight: 400_000),
            Entry(code: "ts", text: "同", weight: 900_000),
            Entry(code: "ts", text: "通", weight: 800_000),
            Entry(code: "date", text: "大特", weight: 10_000),
        ])
    }

    private func makeEnglishDict() -> EnglishDict {
        englishDict([
            EnglishEntry(code: "date", display: "date", weight: 500_000),
            EnglishEntry(code: "time", display: "time", weight: 600_000),
            EnglishEntry(code: "now", display: "now", weight: 600_000),
            EnglishEntry(code: "week", display: "week", weight: 500_000),
            EnglishEntry(code: "timestamp", display: "timestamp", weight: 200_000),
            EnglishEntry(code: "ts", display: "ts", weight: 100_000),
        ])
    }

    /// 内置中文双拼触发：首词保持原汉字，动态候选紧跟在目标词后。
    func testBuiltInChineseDateTimeTriggers() {
        let cal = makeCalendar()
        let fixed = makeDate(2026, 12, 13, 15, 23, 51, calendar: cal)
        let unixSec = String(Int64(fixed.timeIntervalSince1970.rounded(.down)))
        let unixMs = String(Int64((fixed.timeIntervalSince1970 * 1000.0).rounded(.down)))

        let e = Engine(dict: makeTestDict())
        e.now = { fixed }
        e.dynamicCalendar = cal

        typeKeys(e, "riqi")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(6)),
            ["日期", "2026-12-13", "2026年12月13日", "2026/12/13", "20261213", "日企"])

        e.reset()
        typeKeys(e, "jntm")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(5)),
            ["今天", "2026-12-13", "2026年12月13日", "12月13日", "2026/12/13"])

        e.reset()
        typeKeys(e, "mytm")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(5)),
            ["明天", "2026-12-14", "2026年12月14日", "12月14日", "2026/12/14"])

        e.reset()
        typeKeys(e, "zotm")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(5)),
            ["昨天", "2026-12-12", "2026年12月12日", "12月12日", "2026/12/12"])

        e.reset()
        typeKeys(e, "uijm")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(6)),
            ["时间", "15:23", "15:23:51", "2026-12-13 15:23", "事件", "实践"])

        e.reset()
        typeKeys(e, "xmzl")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(4)),
            ["现在", "15:23", "15:23:51", "2026-12-13 15:23"])

        e.reset()
        typeKeys(e, "xyqi")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(4)),
            ["星期", "星期日", "周日", "Sunday"])

        e.reset()
        typeKeys(e, "vbji")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(4)),
            ["周几", "周日", "星期日", "Sunday"])

        e.reset()
        typeKeys(e, "nsli")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(3)),
            ["农历", "丙午年冬月初五", "冬月初五"])

        e.reset()
        typeKeys(e, "uijmio")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(4)),
            ["时间戳", unixSec, unixMs, "2026-12-13T15:23:51+08:00"])
    }

    /// 跨年、闰年与闰月农历边界。
    func testCalendarBoundariesAndLeapLunarMonth() {
        let cal = makeCalendar()
        let e = Engine(dict: makeTestDict())
        e.dynamicCalendar = cal

        // 2026-12-31 的「明天」跨年到 2027-01-01，汉字格式不补零。
        e.now = { self.makeDate(2026, 12, 31, 23, 59, 0, calendar: cal) }
        typeKeys(e, "mytm")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(4)),
            ["明天", "2027-01-01", "2027年1月1日", "1月1日"])

        // 2024-02-28 闰年的「明天」为 2024-02-29。
        e.reset()
        e.now = { self.makeDate(2024, 2, 28, 12, 0, 0, calendar: cal) }
        typeKeys(e, "mytm")
        XCTAssertEqual(e.candidates[1].text, "2024-02-29")

        // 2026-01-01 的「昨天」回退到 2025-12-31。
        e.reset()
        e.now = { self.makeDate(2026, 1, 1, 0, 5, 0, calendar: cal) }
        typeKeys(e, "zotm")
        XCTAssertEqual(e.candidates[1].text, "2025-12-31")

        // 2025-07-25 为农历乙巳年闰六月初一。
        e.reset()
        e.now = { self.makeDate(2025, 7, 25, 10, 0, 0, calendar: cal) }
        typeKeys(e, "nsli")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(3)),
            ["农历", "乙巳年闰六月初一", "闰六月初一"])
    }

    /// 同音词竞争时动态时间紧跟在「时间」后面，不打乱排在前面的同音词（如「事件」）。
    func testTimeFollowsAnchorWhenHomophoneOutranks() {
        let cal = makeCalendar()
        let fixed = makeDate(2026, 12, 13, 9, 5, 3, calendar: cal)
        let e = Engine(dict: makeTestDict())
        e.now = { fixed }
        e.dynamicCalendar = cal
        let freq = Freq(codeCounts: ["uijm\t事件": 5])
        e.setFreq(freq)

        typeKeys(e, "uijm")
        XCTAssertEqual(
            Array(candidateTexts(e.candidates).prefix(6)),
            ["事件", "时间", "09:05", "09:05:03", "2026-12-13 09:05", "实践"])
    }

    /// 英文触发词紧跟英文锚点；大写输入不误触发；ts 保留给自然码 tong（同/通）。
    func testEnglishTriggersAndGuards() {
        let cal = makeCalendar()
        let fixed = makeDate(2026, 12, 13, 15, 23, 51, calendar: cal)
        let unixSec = String(Int64(fixed.timeIntervalSince1970.rounded(.down)))

        let e = Engine(dict: makeTestDict())
        e.setEnglishDict(makeEnglishDict())
        e.now = { fixed }
        e.dynamicCalendar = cal
        let s = Session(eng: e)

        typeKeys(s, "date")
        let dateTexts = candidateTexts(s.candidates)
        let dateIdx = dateTexts.firstIndex(of: "date")!
        XCTAssertEqual(dateTexts[dateIdx + 1], "2026-12-13")
        XCTAssertEqual(dateTexts[dateIdx + 2], "2026年12月13日")

        _ = s.escape()
        typeKeys(s, "time")
        XCTAssertEqual(
            Array(candidateTexts(s.candidates).prefix(4)),
            ["time", "15:23", "15:23:51", "2026-12-13 15:23"])

        _ = s.escape()
        typeKeys(s, "now")
        XCTAssertEqual(
            Array(candidateTexts(s.candidates).prefix(4)),
            ["now", "2026-12-13 15:23", "2026-12-13 15:23:51", "15:23"])

        _ = s.escape()
        typeKeys(s, "week")
        XCTAssertEqual(
            Array(candidateTexts(s.candidates).prefix(4)),
            ["week", "星期日", "周日", "Sunday"])

        _ = s.escape()
        typeKeys(s, "timestamp")
        XCTAssertEqual(
            Array(candidateTexts(s.candidates).prefix(3)),
            ["timestamp", unixSec, "\(unixSec)000"])

        // Shift+D 大写开头的 Date 不插入动态日期，免干扰代码标识符输入。
        _ = s.escape()
        _ = s.shiftLetter(UInt8(ascii: "D"))
        typeKeys(s, "ate")
        XCTAssertEqual(s.candidates.first?.text, "Date")
        XCTAssertFalse(candidateTexts(s.candidates).contains("2026-12-13"))

        // ts 对应自然码 tong（同/通），不触发内置时间戳。
        _ = s.escape()
        typeKeys(s, "ts")
        XCTAssertFalse(candidateTexts(s.candidates).contains(unixSec))
    }

    /// phrases.tsv 支持动态占位符，且不误伤 JSON / 代码里的普通花括号。
    func testPhrasesTemplateExpansion() {
        let cal = makeCalendar(tzSeconds: -5 * 3600)
        let fixed = makeDate(2026, 5, 3, 9, 4, 7, calendar: cal)
        let unixSec = String(Int64(fixed.timeIntervalSince1970.rounded(.down)))

        let phrases = UserDict(entries: [
            UserDict.Entry(code: "rq", text: "{yyyy-MM-dd}"),
            UserDict.Entry(code: "rq", text: "{yyyy年M月d日}"),
            UserDict.Entry(code: "log", text: "- [{yyyy-MM-dd HH:mm:ss}] "),
            UserDict.Entry(code: "iso", text: "{yyyy-MM-ddTHH:mm:ssXXX}"),
            UserDict.Entry(code: "ts", text: "{unix}"),
            UserDict.Entry(code: "obj", text: "{\"key\": \"val\"}"),
            UserDict.Entry(code: "tpl", text: "delay({ms}) {name} {yyyyMMdd}"),
            UserDict.Entry(code: "riqi", text: "{date}"),
        ])
        let e = Engine(dict: makeTestDict())
        e.setPhrases(phrases)
        e.now = { fixed }
        e.dynamicCalendar = cal

        typeKeys(e, "rq")
        XCTAssertEqual(Array(candidateTexts(e.candidates).prefix(2)), ["2026-05-03", "2026年5月3日"])

        e.reset()
        typeKeys(e, "log")
        XCTAssertEqual(e.candidates.first?.text, "- [2026-05-03 09:04:07] ")

        e.reset()
        typeKeys(e, "iso")
        XCTAssertEqual(e.candidates.first?.text, "2026-05-03T09:04:07-05:00")

        e.reset()
        typeKeys(e, "ts")
        XCTAssertEqual(e.candidates.first?.text, unixSec)

        // JSON 与非日期占位符保持原样，只展开其中合法的 {yyyyMMdd}。
        e.reset()
        typeKeys(e, "obj")
        XCTAssertEqual(e.candidates.first?.text, "{\"key\": \"val\"}")

        e.reset()
        typeKeys(e, "tpl")
        XCTAssertEqual(e.candidates.first?.text, "delay({ms}) {name} 20260503")

        // phrases.tsv 与内置触发命中同一文本时自动去重，不出现两个 2026-05-03。
        e.reset()
        typeKeys(e, "riqi")
        let texts = candidateTexts(e.candidates)
        XCTAssertEqual(texts.filter { $0 == "2026-05-03" }.count, 1)
    }

    /// 动态候选选中后不写入词频、自造词、上下文或长按置顶，且中文后自动补空格。
    func testDynamicSelectionDoesNotPolluteLearning() {
        let cal = makeCalendar()
        let fixed = makeDate(2026, 12, 13, 15, 23, 51, calendar: cal)
        let freq = Freq()
        let user = UserDict(entries: [])
        let phrases = UserDict(entries: [UserDict.Entry(code: "rq", text: "{yyyy-MM-dd}")])

        let e = Engine(dict: makeTestDict())
        e.setFreq(freq)
        e.setUserDict(user)
        e.setPhrases(phrases)
        e.now = { fixed }
        e.dynamicCalendar = cal

        // 先建立一次上下文，确保选动态候选会清掉上下文且不会被误回滚。
        typeKeys(e, "jntm")
        XCTAssertEqual(e.select(0).0, "今天")
        XCTAssertEqual(freq.count("今天", code: "jntm"), 1)
        let pairsBeforeDynamic = freq.pairs

        typeKeys(e, "riqi")
        XCTAssertFalse(e.manage("2026-12-13", pin: true))
        XCTAssertFalse(e.manage("2026-12-13", pin: false))

        let (picked, ok) = e.select(1)
        XCTAssertTrue(ok)
        XCTAssertEqual(picked, "2026-12-13")
        XCTAssertEqual(freq.count("2026-12-13", code: "riqi"), 0)
        XCTAssertEqual(freq.pairs, pairsBeforeDynamic)
        XCTAssertEqual(freq.context, "")
        XCTAssertEqual(user.count, 0)
        // 紧接着退格不能误把更早一次「今天」的词频回滚掉。
        XCTAssertFalse(e.rollbackLastCommit())
        XCTAssertEqual(freq.count("今天", code: "jntm"), 1)

        // phrases.tsv 展开的动态候选同样不记词频。
        typeKeys(e, "rq")
        XCTAssertEqual(e.select(0).0, "2026-12-13")
        XCTAssertEqual(freq.count("2026-12-13", code: "rq"), 0)

        // Session 在中文后上屏数字开头的日期自动补空格。
        let s = Session(eng: e)
        s.setLookbehind { "是" }
        typeKeys(s, "riqi")
        let res = s.select(1)
        XCTAssertTrue(res.consumed)
        XCTAssertEqual(res.text, " 2026-12-13")
    }
}
