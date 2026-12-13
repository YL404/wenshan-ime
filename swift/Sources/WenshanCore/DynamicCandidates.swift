import Foundation

/// 动态候选（日期、时间、星期、农历、时间戳）与 phrases.tsv 模板展开。
///
/// 全程基于 `Calendar.dateComponents` 纯整数拼接，不反复创建 `DateFormatter`，
/// 保持按键热路径的微秒级耗时；内置触发只在精确匹配全小写编码时介入，
/// 并锚定在目标词之后，避免抢占正常中文/英文词的首位。
enum DynamicCandidates {
    struct Match: Sendable {
        /// 动态候选应紧跟在该文本候选之后（如「时间」「日期」「date」）。
        let anchor: String
        /// 仅在英文查询开启时触发（避免中文分步选词后的残余缓冲误触）。
        let requiresEnglishQuery: Bool
        /// 生成的动态候选文本，按推荐顺序排列。
        let items: [String]
    }

    private enum Kind: Sendable {
        case date(dayOffset: Int, includeShortMD: Bool)
        case time
        case now
        case weekday(zhouFirst: Bool)
        case lunar
        case timestamp
    }

    private struct Rule: Sendable {
        let anchor: String
        let requiresEnglishQuery: Bool
        let kind: Kind
    }

    /// 内置触发编码表。自然码双拼编码与英文关键词均采用全小写精确匹配。
    /// 注：不把 `ts` 作为内置触发码，因自然码里 `ts` = `tong`（同/通/统/痛），会干扰高频单字输入；
    /// 开发者可用 `uijmio`（时间戳）或 `timestamp`，也可在 phrases.tsv 自定义 `ts\t{unix}`。
    private static let rules: [String: Rule] = [
        "riqi": Rule(anchor: "日期", requiresEnglishQuery: false, kind: .date(dayOffset: 0, includeShortMD: false)),
        "jntm": Rule(anchor: "今天", requiresEnglishQuery: false, kind: .date(dayOffset: 0, includeShortMD: true)),
        "mytm": Rule(anchor: "明天", requiresEnglishQuery: false, kind: .date(dayOffset: 1, includeShortMD: true)),
        "zotm": Rule(anchor: "昨天", requiresEnglishQuery: false, kind: .date(dayOffset: -1, includeShortMD: true)),
        "uijm": Rule(anchor: "时间", requiresEnglishQuery: false, kind: .time),
        "xmzl": Rule(anchor: "现在", requiresEnglishQuery: false, kind: .time),
        "xyqi": Rule(anchor: "星期", requiresEnglishQuery: false, kind: .weekday(zhouFirst: false)),
        "vbji": Rule(anchor: "周几", requiresEnglishQuery: false, kind: .weekday(zhouFirst: true)),
        "nsli": Rule(anchor: "农历", requiresEnglishQuery: false, kind: .lunar),
        "uijmio": Rule(anchor: "时间戳", requiresEnglishQuery: false, kind: .timestamp),
        "date": Rule(anchor: "date", requiresEnglishQuery: true, kind: .date(dayOffset: 0, includeShortMD: false)),
        "time": Rule(anchor: "time", requiresEnglishQuery: true, kind: .time),
        "now": Rule(anchor: "now", requiresEnglishQuery: true, kind: .now),
        "week": Rule(anchor: "week", requiresEnglishQuery: true, kind: .weekday(zhouFirst: false)),
        "timestamp": Rule(anchor: "timestamp", requiresEnglishQuery: true, kind: .timestamp),
    ]

    private static let zhWeekdays = ["日", "一", "二", "三", "四", "五", "六"]
    private static let enWeekdays = [
        "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday",
    ]
    private static let enShortWeekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let heavenlyStems = ["甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸"]
    private static let earthlyBranches = [
        "子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥",
    ]
    private static let lunarMonths = [
        "正月", "二月", "三月", "四月", "五月", "六月",
        "七月", "八月", "九月", "十月", "冬月", "腊月",
    ]
    private static let lunarDays = [
        "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
        "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
        "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十",
    ]

    /// 按精确小写编码查找内置动态候选；未命中返回 nil。
    static func match(code: String, date: Date, calendar: Calendar) -> Match? {
        guard let rule = rules[code] else { return nil }
        let items = generate(kind: rule.kind, date: date, calendar: calendar)
        guard !items.isEmpty else { return nil }
        return Match(
            anchor: rule.anchor,
            requiresEnglishQuery: rule.requiresEnglishQuery,
            items: items)
    }

    /// 展开 phrases.tsv 中的 `{...}` 动态占位符。
    ///
    /// 支持两类写法：
    /// 1. 具名简写：`{date}`、`{time}`、`{datetime}`、`{iso}`、`{unix}`、`{unixms}`、
    ///    `{week}`、`{zhou}`、`{weekday}`、`{lunar}`、`{lunar_md}`；
    /// 2. 日期时间模式：`{yyyy-MM-dd}`、`{yyyy年M月d日}`、`{HH:mm:ss}`、`{yyyy-MM-ddTHH:mm:ssXXX}` 等。
    ///
    /// 仅当花括号内完全由合法日期时间标记与分隔字符构成时才展开，
    /// 避免误伤 JSON 或代码片段里的 `{"key": "val"}`、`{name}`。
    static func expandTemplate(
        _ template: String, date: Date, calendar: Calendar
    ) -> (text: String, expanded: Bool) {
        guard template.contains("{") else { return (template, false) }
        var out = ""
        out.reserveCapacity(template.utf8.count + 16)
        var didExpand = false
        var cursor = template.startIndex
        let end = template.endIndex

        while cursor < end {
            guard let open = template[cursor..<end].firstIndex(of: "{") else {
                out.append(contentsOf: template[cursor..<end])
                break
            }
            out.append(contentsOf: template[cursor..<open])
            let innerStart = template.index(after: open)
            guard let close = template[innerStart..<end].firstIndex(of: "}") else {
                out.append(contentsOf: template[open..<end])
                break
            }
            let inner = template[innerStart..<close]
            // 若中间又出现 `{`（例如 `{a{yyyy}}`），把前一段按字面输出，从内层 `{` 重新匹配。
            if let nestedOpen = inner.firstIndex(of: "{") {
                out.append(contentsOf: template[open..<nestedOpen])
                cursor = nestedOpen
                continue
            }
            if let value = evaluatePlaceholder(String(inner), date: date, calendar: calendar) {
                out.append(value)
                didExpand = true
            } else {
                out.append(contentsOf: template[open...close])
            }
            cursor = template.index(after: close)
        }
        return (out, didExpand)
    }

    // MARK: - 内置候选生成

    private static func generate(kind: Kind, date: Date, calendar: Calendar) -> [String] {
        switch kind {
        case .date(let dayOffset, let includeShortMD):
            let target = dayOffset == 0
                ? date
                : (calendar.date(byAdding: .day, value: dayOffset, to: date) ?? date)
            let p = parts(of: target, calendar: calendar)
            let iso = "\(fourDigit(p.year))-\(twoDigit(p.month))-\(twoDigit(p.day))"
            let zh = "\(p.year)年\(p.month)月\(p.day)日"
            let slash = "\(fourDigit(p.year))/\(twoDigit(p.month))/\(twoDigit(p.day))"
            if includeShortMD {
                return [iso, zh, "\(p.month)月\(p.day)日", slash]
            }
            let compact = "\(fourDigit(p.year))\(twoDigit(p.month))\(twoDigit(p.day))"
            return [iso, zh, slash, compact]

        case .time:
            let p = parts(of: date, calendar: calendar)
            let hm = "\(twoDigit(p.hour)):\(twoDigit(p.minute))"
            let hms = "\(hm):\(twoDigit(p.second))"
            let dateHM = "\(fourDigit(p.year))-\(twoDigit(p.month))-\(twoDigit(p.day)) \(hm)"
            return [hm, hms, dateHM]

        case .now:
            let p = parts(of: date, calendar: calendar)
            let datePart = "\(fourDigit(p.year))-\(twoDigit(p.month))-\(twoDigit(p.day))"
            let hm = "\(twoDigit(p.hour)):\(twoDigit(p.minute))"
            let hms = "\(hm):\(twoDigit(p.second))"
            return ["\(datePart) \(hm)", "\(datePart) \(hms)", hm]

        case .weekday(let zhouFirst):
            let p = parts(of: date, calendar: calendar)
            let idx = (p.weekday >= 1 && p.weekday <= 7) ? p.weekday - 1 : 0
            let xingqi = "星期\(zhWeekdays[idx])"
            let zhou = "周\(zhWeekdays[idx])"
            let english = enWeekdays[idx]
            return zhouFirst ? [zhou, xingqi, english] : [xingqi, zhou, english]

        case .lunar:
            guard let lunar = lunarStrings(of: date, timeZone: calendar.timeZone) else { return [] }
            return [lunar.full, lunar.monthDay]

        case .timestamp:
            let secs = Int64(date.timeIntervalSince1970.rounded(.down))
            let millis = Int64((date.timeIntervalSince1970 * 1000.0).rounded(.down))
            let p = parts(of: date, calendar: calendar)
            let iso = "\(fourDigit(p.year))-\(twoDigit(p.month))-\(twoDigit(p.day))T\(twoDigit(p.hour)):\(twoDigit(p.minute)):\(twoDigit(p.second))\(tzOffset(p.tzSeconds, colon: true))"
            return [String(secs), String(millis), iso]
        }
    }

    // MARK: - 模板占位符求值

    private static func evaluatePlaceholder(
        _ token: String, date: Date, calendar: Calendar
    ) -> String? {
        guard !token.isEmpty else { return nil }
        switch token {
        case "date":
            let p = parts(of: date, calendar: calendar)
            return "\(fourDigit(p.year))-\(twoDigit(p.month))-\(twoDigit(p.day))"
        case "time":
            let p = parts(of: date, calendar: calendar)
            return "\(twoDigit(p.hour)):\(twoDigit(p.minute))"
        case "datetime":
            let p = parts(of: date, calendar: calendar)
            return "\(fourDigit(p.year))-\(twoDigit(p.month))-\(twoDigit(p.day)) \(twoDigit(p.hour)):\(twoDigit(p.minute))"
        case "iso":
            let p = parts(of: date, calendar: calendar)
            return "\(fourDigit(p.year))-\(twoDigit(p.month))-\(twoDigit(p.day))T\(twoDigit(p.hour)):\(twoDigit(p.minute)):\(twoDigit(p.second))\(tzOffset(p.tzSeconds, colon: true))"
        case "unix":
            return String(Int64(date.timeIntervalSince1970.rounded(.down)))
        case "unixms":
            return String(Int64((date.timeIntervalSince1970 * 1000.0).rounded(.down)))
        case "week":
            let p = parts(of: date, calendar: calendar)
            let idx = (p.weekday >= 1 && p.weekday <= 7) ? p.weekday - 1 : 0
            return "星期\(zhWeekdays[idx])"
        case "zhou":
            let p = parts(of: date, calendar: calendar)
            let idx = (p.weekday >= 1 && p.weekday <= 7) ? p.weekday - 1 : 0
            return "周\(zhWeekdays[idx])"
        case "weekday":
            let p = parts(of: date, calendar: calendar)
            let idx = (p.weekday >= 1 && p.weekday <= 7) ? p.weekday - 1 : 0
            return enWeekdays[idx]
        case "lunar":
            return lunarStrings(of: date, timeZone: calendar.timeZone)?.full
        case "lunar_md":
            return lunarStrings(of: date, timeZone: calendar.timeZone)?.monthDay
        default:
            return formatPattern(token, date: date, calendar: calendar)
        }
    }

    /// 按日期时间模式展开花括号内容；若包含引号、等号或无法识别的 ASCII 字母，返回 nil 保留原文。
    private static func formatPattern(
        _ pattern: String, date: Date, calendar: Calendar
    ) -> String? {
        for scalar in pattern.unicodeScalars {
            if scalar == "\"" || scalar == "'" || scalar == "=" || scalar == "{" || scalar == "}" {
                return nil
            }
        }
        let p = parts(of: date, calendar: calendar)
        let weekdayIdx = (p.weekday >= 1 && p.weekday <= 7) ? p.weekday - 1 : 0
        let hour12 = p.hour % 12 == 0 ? 12 : p.hour % 12

        var out = ""
        out.reserveCapacity(pattern.utf8.count + 8)
        var matchedAnyToken = false
        var i = pattern.startIndex
        let end = pattern.endIndex

        while i < end {
            let ch = pattern[i]
            if isASCIILetter(ch) {
                let tail = pattern[i..<end]
                let nextAfterOne = pattern.index(after: i)
                let singleLetterBounded = nextAfterOne == end || !isASCIILetter(pattern[nextAfterOne])
                if tail.hasPrefix("yyyy") {
                    out.append(fourDigit(p.year))
                    i = pattern.index(i, offsetBy: 4)
                    matchedAnyToken = true
                } else if tail.hasPrefix("yy") {
                    out.append(twoDigit(abs(p.year) % 100))
                    i = pattern.index(i, offsetBy: 2)
                    matchedAnyToken = true
                } else if tail.hasPrefix("MM") {
                    out.append(twoDigit(p.month))
                    i = pattern.index(i, offsetBy: 2)
                    matchedAnyToken = true
                } else if ch == "M" && singleLetterBounded {
                    out.append(String(p.month))
                    i = nextAfterOne
                    matchedAnyToken = true
                } else if tail.hasPrefix("dd") {
                    out.append(twoDigit(p.day))
                    i = pattern.index(i, offsetBy: 2)
                    matchedAnyToken = true
                } else if ch == "d" && singleLetterBounded {
                    out.append(String(p.day))
                    i = nextAfterOne
                    matchedAnyToken = true
                } else if tail.hasPrefix("HH") {
                    out.append(twoDigit(p.hour))
                    i = pattern.index(i, offsetBy: 2)
                    matchedAnyToken = true
                } else if ch == "H" && singleLetterBounded {
                    out.append(String(p.hour))
                    i = nextAfterOne
                    matchedAnyToken = true
                } else if tail.hasPrefix("hh") {
                    out.append(twoDigit(hour12))
                    i = pattern.index(i, offsetBy: 2)
                    matchedAnyToken = true
                } else if ch == "h" && singleLetterBounded {
                    out.append(String(hour12))
                    i = nextAfterOne
                    matchedAnyToken = true
                } else if tail.hasPrefix("mm") {
                    out.append(twoDigit(p.minute))
                    i = pattern.index(i, offsetBy: 2)
                    matchedAnyToken = true
                } else if ch == "m" && singleLetterBounded {
                    out.append(String(p.minute))
                    i = nextAfterOne
                    matchedAnyToken = true
                } else if tail.hasPrefix("ss") {
                    out.append(twoDigit(p.second))
                    i = pattern.index(i, offsetBy: 2)
                    matchedAnyToken = true
                } else if ch == "s" && singleLetterBounded {
                    out.append(String(p.second))
                    i = nextAfterOne
                    matchedAnyToken = true
                } else if tail.hasPrefix("SSS") {
                    out.append(threeDigit(p.millisecond))
                    i = pattern.index(i, offsetBy: 3)
                    matchedAnyToken = true
                } else if tail.hasPrefix("EEEE") {
                    out.append(enWeekdays[weekdayIdx])
                    i = pattern.index(i, offsetBy: 4)
                    matchedAnyToken = true
                } else if tail.hasPrefix("EEE") {
                    out.append(enShortWeekdays[weekdayIdx])
                    i = pattern.index(i, offsetBy: 3)
                    matchedAnyToken = true
                } else if tail.hasPrefix("XXX") {
                    out.append(tzOffset(p.tzSeconds, colon: true))
                    i = pattern.index(i, offsetBy: 3)
                    matchedAnyToken = true
                } else if ch == "Z" && singleLetterBounded {
                    out.append(tzOffset(p.tzSeconds, colon: false))
                    i = nextAfterOne
                    matchedAnyToken = true
                } else if ch == "T" {
                    // ISO 8601 中的日期时间分隔符 T（不单独算有效日期 token）。
                    out.append("T")
                    i = nextAfterOne
                } else {
                    return nil
                }
            } else {
                out.append(ch)
                i = pattern.index(after: i)
            }
        }
        return matchedAnyToken ? out : nil
    }

    // MARK: - 日历分解与零分配数字格式化

    private struct DateParts {
        let year: Int
        let month: Int
        let day: Int
        let hour: Int
        let minute: Int
        let second: Int
        let millisecond: Int
        let weekday: Int
        let tzSeconds: Int
    }

    private static func parts(of date: Date, calendar: Calendar) -> DateParts {
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .nanosecond, .weekday], from: date)
        let ms = max(0, min(999, (c.nanosecond ?? 0) / 1_000_000))
        return DateParts(
            year: c.year ?? 1970,
            month: c.month ?? 1,
            day: c.day ?? 1,
            hour: c.hour ?? 0,
            minute: c.minute ?? 0,
            second: c.second ?? 0,
            millisecond: ms,
            weekday: c.weekday ?? 1,
            tzSeconds: calendar.timeZone.secondsFromGMT(for: date))
    }

    private static func lunarStrings(
        of date: Date, timeZone: TimeZone
    ) -> (full: String, monthDay: String)? {
        var lunarCal = Calendar(identifier: .chinese)
        lunarCal.timeZone = timeZone
        let c = lunarCal.dateComponents([.year, .month, .day, .isLeapMonth], from: date)
        guard let year = c.year, year >= 1,
              let month = c.month, (1...12).contains(month),
              let day = c.day, (1...30).contains(day)
        else { return nil }
        let stem = heavenlyStems[(year - 1) % 10]
        let branch = earthlyBranches[(year - 1) % 12]
        let leap = (c.isLeapMonth ?? false) ? "闰" : ""
        let monthDay = "\(leap)\(lunarMonths[month - 1])\(lunarDays[day - 1])"
        return ("\(stem)\(branch)年\(monthDay)", monthDay)
    }

    @inline(__always)
    private static func isASCIILetter(_ ch: Character) -> Bool {
        guard let s = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122)
    }

    @inline(__always)
    private static func twoDigit(_ n: Int) -> String {
        n < 10 && n >= 0 ? "0\(n)" : String(n)
    }

    @inline(__always)
    private static func threeDigit(_ n: Int) -> String {
        if n < 0 { return String(n) }
        if n < 10 { return "00\(n)" }
        if n < 100 { return "0\(n)" }
        return String(n)
    }

    @inline(__always)
    private static func fourDigit(_ n: Int) -> String {
        if n < 0 { return String(n) }
        if n < 10 { return "000\(n)" }
        if n < 100 { return "00\(n)" }
        if n < 1000 { return "0\(n)" }
        return String(n)
    }

    private static func tzOffset(_ seconds: Int, colon: Bool) -> String {
        let sign = seconds >= 0 ? "+" : "-"
        let totalMinutes = abs(seconds) / 60
        let h = twoDigit(totalMinutes / 60)
        let m = twoDigit(totalMinutes % 60)
        return colon ? "\(sign)\(h):\(m)" : "\(sign)\(h)\(m)"
    }
}
