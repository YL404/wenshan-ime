import Foundation

/// 输入缓冲的上限（字节，双拼每音节两字节）。
let maxBuf = 32

/// 单键简码每个字母最多存的候选数，也是候选页大小的上限（数字键 1-9）。
public let maxCandidates = 9
/// 测试代码沿用的旧常量名，值等于默认页大小。
let pageSize = maxCandidates
/// 只用于 iOS 键盘一次性展开全部候选的网格上限；逐页翻页不受它限制。
let maxPages = 20
/// 纠错段最多保留的候选数。
let maxCorrections = 20
/// 奇数长度双拼简拼（差最后 1 键补全的 tierLong 词）达到该权重时视为强中文简拼，
/// 全小写下与低中频英文精确词竞争首位（如 ken→可能、key→可以、bug→不过）。
let strongChineseLongWeight: Int64 = 20_000
/// 与强中文简拼撞码时，冷启动下默认排在首位的英文词频阈值（如 but/get/day/yes）。
/// 无论默认谁在前，用户选词偏好都能通过 Freq.mixPrefs 反超。
let highFreqEnglishWeight: UInt32 = 30_000
/// 未收录的纯英文词经回车或兜底上屏累计达到该次数后，自动学入用户词表。
let englishAutoLearnThreshold: UInt32 = 5

/// 持有一次输入过程的全部状态。只在主线程上被调用，不加锁。
public final class Engine {
    let dict: Dict?
    var english: EnglishDict?
    var freq: Freq?
    var user: UserDict?
    var phrases: UserDict?
    var buf: [UInt8] = []

    /// 单一有序候选流：正常候选按分数降序，词库到底后把纠错候选接在末尾。
    /// 翻页只是对它的窗口切片，首页和后续页不再各算一份，边界因此是连续的。
    var stream: [Candidate] = []
    var limit = 0
    var exhausted = false
    var cands: [Candidate] = []
    var page = 0

    /// 自造词的学习状态：连续单字选出来的文字，以及这些字实际占用的编码。
    /// 只记连续单字那一段，前面选过的多字词不能算进它的编码里。
    var picked: [UInt8] = []
    var pickedCode: [UInt8] = []
    var singles = 0
    /// 整段缓冲分步选词的状态（用于学入「词+字」「字+词」这类三音节自造词）。
    var sessionText: [UInt8] = []
    var sessionCode: [UInt8] = []
    var sessionSteps = 0
    var sessionValid = true

    /// 建立引擎。dict 可以为 nil，此时只做缓冲管理（用于纯按键测试）。
    public init(dict: Dict?) {
        self.dict = dict
    }

    /// 挂上用户词频表，之后选词会累计、候选会按使用习惯重排。
    public func setFreq(_ f: Freq) {
        freq = f
        composeCache.clear()
    }

    /// 挂上自造词表，并清理历史遗留的不合法条目。
    public func setUserDict(_ u: UserDict) {
        u.pruneInvalidEntries()
        user = u
    }

    /// 挂上只读的自定义短语表。它和自造词共用格式，但不会被写回。
    public func setPhrases(_ p: UserDict) { phrases = p }

    /// 挂上独立英文词表。中文态字母串会补充英文候选，不影响主词表查询。
    public func setEnglishDict(_ d: EnglishDict) { english = d }

    /// 候选长按菜单：把词置顶到对应编码，或从自造词和词频里删掉。
    /// 改动后立刻重建候选并落盘。动态时间/日期候选不参与置顶和删除。
    @discardableResult
    public func manage(_ text: String, pin: Bool) -> Bool {
        guard !text.isEmpty else { return false }
        if stream.first(where: { $0.text == text })?.isDynamic == true {
            return false
        }
        var changed = false
        let rawBuf = String(decoding: buf, as: UTF8.self)
        let lowerBuf = rawBuf.lowercased()
        if pin {
            if let code = pinCode(for: text) {
                changed = user?.pin(text, code: code) ?? false
            }
        } else {
            changed = (freq?.remove(text) ?? false) || changed
            changed = (freq?.removeMixPref(lowerBuf, isEnglish: isASCIIWord(text)) ?? false) || changed
            changed = (user?.remove(text) ?? false) || changed
        }
        if changed {
            refresh()
            try? save(force: true)
        }
        return changed
    }

    /// 解析置顶目标应绑定的规范编码：优先取候选自身编码并排除纠错词，避免把长缓冲错绑到短词上。
    private func pinCode(for text: String) -> String? {
        if isASCIIWord(text) {
            let lower = text.lowercased()
            return lower.utf8.count >= 2 ? lower : nil
        }
        let scalars = text.unicodeScalars
        guard !scalars.isEmpty,
              scalars.allSatisfy({ $0.value >= 0x80 && $0.properties.isIdeographic })
        else { return nil }
        let expectedLen = scalars.count * 2

        if let cand = stream.first(where: { $0.text == text }) {
            guard cand.score >> 40 != Int64(tierTypo) else { return nil }
            let candCode = cand.code.lowercased()
            if candCode.utf8.count == expectedLen,
               isValidChineseUserEntry(code: candCode, text: text, minCodeLen: 2)
            {
                let bytes = Array(candCode.utf8)
                return String(decoding: umlautVariant(bytes) ?? bytes, as: UTF8.self)
            }
            if scalars.count == 1, candCode.utf8.count > 2 {
                let prefix2 = String(candCode.prefix(2))
                if isValidChineseUserEntry(code: prefix2, text: text, minCodeLen: 2) {
                    let bytes = Array(prefix2.utf8)
                    return String(decoding: umlautVariant(bytes) ?? bytes, as: UTF8.self)
                }
            }
            return nil
        }

        let lowerBytes = Array(String(decoding: buf, as: UTF8.self).lowercased().utf8)
        let norm = String(decoding: umlautVariant(lowerBytes) ?? lowerBytes, as: UTF8.self)
        guard norm.utf8.count == expectedLen,
              isValidChineseUserEntry(code: norm, text: text, minCodeLen: 2)
        else { return nil }
        return norm
    }

    /// 这一轮缓冲要不要查英文词表。中文态字母输入由 Session 打开，
    /// 纯拼音组句（例如先选词后剩余缓冲）不需要被英文候选干扰。
    public var englishQuery = false
    /// 当前输入前一个字符是否为数字（供单字量词提权）。
    public var afterDigit = false
    /// 光标前正文快照（最多 64 槽位），用于组句首段衔接与前文重现加权。
    var surroundingContext = SurroundingContext.empty
    /// 组句前缀增量 DP 缓存。
    let composeCache = ComposeCache()
    /// 当前全小写缓冲同时命中了竞争中文词和精确英文词时记录该缓冲，
    /// 选词时写入中英偏好供后续自动反超。
    var competitiveEnglishBuf: String?
    /// 动态日期/时间候选的时钟来源（默认取当前系统时间，单测可注入固定时间）。
    public var now: () -> Date = Date.init
    /// 动态日期/时间候选使用的日历与时区（nil 表示实时跟随系统日历与时区）。
    public var dynamicCalendar: Calendar?
    /// 当前一次 refresh 快照的时间戳，确保同一轮翻页扩容时秒数不抖动。
    private var refreshDate: Date?

    struct CommitRecord {
        var freqDelta: FreqDelta?
        var learnedUserCode: String?
        var learnedUserText: String?
        var committedAt: TimeInterval
        var generation: Int
    }
    var lastCommit: CommitRecord?

    /// 候选页大小（1...maxCandidates）。macOS 固定 9，iOS 按自己的偏好设置。
    public var pageSize = maxCandidates {
        didSet { pageSize = min(max(1, pageSize), maxCandidates) }
    }
    /// 首次检索时预拉的候选流下限（0 表示沿用默认的 2 * pageSize）。
    /// iOS 候选条可设为 36，避免每次按键先算 18 条又立刻二次 rebuild。
    public var initialStreamSize = 0

    /// 字母键在键区坐标里的矩形，按 a...z 索引。nil 表示没有几何数据
    /// （macOS 硬件键盘或测试），纠错退回不看落点。
    public var keyFrames: [KeyFrame?] = Array(repeating: nil, count: 26)
    /// 每个字母键最近一次按下时的真实落点（兼容旧调用和测试）。
    public var touchPoints: [KeyPoint?] = Array(repeating: nil, count: 26)
    /// 与当前 buf 一一对应的真实触点坐标，同字母连打不会互相覆盖。
    var bufTouchPoints: [KeyPoint?] = []
    /// 紧接下一次 type() 消费的触点。
    private var pendingTouchPoint: (letter: UInt8, point: KeyPoint)?
    /// 可选的 26 键盲打热区校准（仅 iOS 挂载，macOS 保持 nil）。
    var touchCalibration: TouchCalibration?

    /// 挂上本地盲打热区校准模型。
    public func setTouchCalibration(_ cal: TouchCalibration) {
        touchCalibration = cal
    }

    /// 返回经过盲打热区校准的有效键心；未挂载校准时退回矩形中心。
    public func calibratedCenter(for letter: UInt8, frame: KeyFrame) -> KeyPoint {
        touchCalibration?.effectiveCenter(for: letter, frame: frame)
            ?? KeyPoint(x: frame.centerX, y: frame.centerY)
    }

    /// 按下字母键时记下真实落点，供纠错比较「按到的键」和「想打的键」。
    public func setTouchPoint(_ letter: UInt8, _ point: KeyPoint?) {
        guard let index = letterIndex(letter) else { return }
        touchPoints[index] = point
        if let point {
            pendingTouchPoint = (letter, point)
        } else {
            pendingTouchPoint = nil
        }
    }

    /// 注册 26 个字母键的几何。布局变化后由平台壳整体重设。
    public func setKeyFrames(_ frames: [KeyFrame?]) {
        keyFrames = Array(frames.prefix(26))
        while keyFrames.count < 26 { keyFrames.append(nil) }
    }

    /// 纠错替换 from → to 时，按落点朝目标键方向的归一化投影计算接近度加分。
    /// 即使落点仍在 pressed 键帽内、但明显贴近 target 边界，也能给出正向加权；
    /// 落在键心或反方向边缘时返回 0。
    public func typoBonus(_ from: UInt8, _ to: UInt8) -> Double {
        typoBonus(at: nil, from: from, to: to)
    }

    func typoBonus(at pos: Int?, from: UInt8, to: UInt8) -> Double {
        guard let fi = letterIndex(from), let ti = letterIndex(to),
              let pressed = keyFrames[fi], let target = keyFrames[ti]
        else { return 0 }
        let point: KeyPoint?
        if let pos, bufTouchPoints.indices.contains(pos), let posPoint = bufTouchPoints[pos] {
            point = posPoint
        } else {
            point = touchPoints[fi]
        }
        guard let point else { return 0 }

        let cPressed = calibratedCenter(for: from, frame: pressed)
        let cTarget = calibratedCenter(for: to, frame: target)
        let vx = cTarget.x - cPressed.x
        let vy = cTarget.y - cPressed.y
        let pitchSq = vx * vx + vy * vy
        guard pitchSq > 1 else { return 0 }

        let dx = point.x - cPressed.x
        let dy = point.y - cPressed.y
        // 沿 pressed -> target 方向的归一化投影：0 在原键心，0.5 在两键交界，1.0 在目标键心。
        let proj = (dx * vx + dy * vy) / pitchSq
        // 垂直于连线的偏移比例：过滤偏离目标方向的斜向落点。
        let perp = abs(dx * vy - dy * vx) / pitchSq
        guard proj > 0.12, perp < 0.72 else { return 0 }

        let aligned = min(1.0, (proj - 0.12) / 0.58)
        let lateralFactor = max(0.0, 1.0 - perp / 0.72)
        return aligned * lateralFactor * 6.0
    }

    /// 设置光标前正文上下文（用于句首衔接和前文重现加权）。仅在内容变化时重建快照。
    public func setSurroundingContext(_ text: String) {
        let next = SurroundingContext(text: text)
        guard next != surroundingContext else { return }
        surroundingContext = next
        composeCache.clear()
    }

    /// 词频、自造词、短语或热区校准文件被别的进程改过或删掉时重新读盘。
    public func reloadIfChangedOnDisk() {
        if let f = freq, f.changedOnDisk {
            freq = Freq.load(f.path)
            composeCache.clear()
        }
        if let u = user, u.changedOnDisk {
            let loaded = UserDict.load(u.path)
            loaded.pruneInvalidEntries()
            user = loaded
        }
        if let p = phrases, p.changedOnDisk { phrases = UserDict.load(p.path) }
        if let c = touchCalibration, c.changedOnDisk { touchCalibration = TouchCalibration.load(c.path) }
    }

    /// 把用户词频、自造词和热区校准写回磁盘。force 为 false 时攒够次数才写，
    /// force 为 true 时只要有改动就写。
    public func save(force: Bool) throws {
        var firstError: Error?
        do {
            if force || (freq?.due() ?? false) {
                try freq?.save()
            }
        } catch {
            firstError = error
        }
        do {
            try user?.save()
        } catch {
            if firstError == nil { firstError = error }
        }
        do {
            if force || (touchCalibration?.due() ?? false) {
                try touchCalibration?.save()
            }
        } catch {
            if firstError == nil { firstError = error }
        }
        if let firstError { throw firstError }
    }

    /// 当前的按键缓冲。
    public var buffer: [UInt8] { buf }

    /// 当前页的候选，第一个是默认上屏项。
    public var candidates: [Candidate] { cands }

    /// 当前页码（0 起）。
    public var pageNo: Int { page }

    /// 追加一个字母。返回 false 表示缓冲已满，按键未消费。
    public func type(_ ch: UInt8) -> Bool {
        if buf.count >= maxBuf { return false }
        if buf.isEmpty {
            picked.removeAll(keepingCapacity: true)
            pickedCode.removeAll(keepingCapacity: true)
            singles = 0
            sessionText.removeAll(keepingCapacity: true)
            sessionCode.removeAll(keepingCapacity: true)
            sessionSteps = 0
            sessionValid = true
            englishQuery = false
        }
        buf.append(ch)
        let lower = (ch >= UInt8(ascii: "A") && ch <= UInt8(ascii: "Z"))
            ? ch + (UInt8(ascii: "a") - UInt8(ascii: "A"))
            : ch
        if let pending = pendingTouchPoint, pending.letter == lower {
            bufTouchPoints.append(pending.point)
            pendingTouchPoint = nil
        } else {
            bufTouchPoints.append(nil)
        }
        refresh()
        return true
    }

    /// 删掉一个字母。返回 false 表示缓冲本来就是空的。
    public func backspace() -> Bool {
        guard !buf.isEmpty else { return false }
        buf.removeLast()
        if !bufTouchPoints.isEmpty { bufTouchPoints.removeLast() }
        if buf.isEmpty { afterDigit = false }
        refresh()
        return true
    }

    /// 长按删除：一次退掉缓冲末尾一个完整音节（双拼两键）。
    /// 末尾只剩半个音节时退掉它；缓冲空了之后不再继续删正文。
    public func backspaceSyllable() -> Bool {
        guard !buf.isEmpty else { return false }
        let drop = buf.count % 2 == 0 ? 2 : 1
        let actual = min(drop, buf.count)
        buf.removeLast(actual)
        bufTouchPoints.removeLast(min(actual, bufTouchPoints.count))
        if buf.isEmpty { afterDigit = false }
        refresh()
        return true
    }

    /// 清空缓冲和这一轮的自造词学习状态。
    public func reset() {
        buf.removeAll(keepingCapacity: true)
        bufTouchPoints.removeAll(keepingCapacity: true)
        pendingTouchPoint = nil
        stream = []
        limit = 0
        exhausted = false
        cands = []
        page = 0
        englishQuery = false
        afterDigit = false
        competitiveEnglishBuf = nil
        refreshDate = nil
        picked.removeAll(keepingCapacity: true)
        pickedCode.removeAll(keepingCapacity: true)
        singles = 0
        sessionText.removeAll(keepingCapacity: true)
        sessionCode.removeAll(keepingCapacity: true)
        sessionSteps = 0
        sessionValid = true
        composeCache.clear()
    }

    /// 清空上下文与待撤销快照（输入标点或切换输入框时调用）。
    public func clearContext() {
        freq?.clearContext()
        surroundingContext = .empty
        composeCache.clear()
        lastCommit = nil
    }

    /// 上屏后紧接着退格：回滚最近一次上屏写入的词频与自造词学习。
    @discardableResult
    public func rollbackLastCommit(
        generation: Int = 0, now: TimeInterval = Date.timeIntervalSinceReferenceDate
    ) -> Bool {
        guard let rec = lastCommit else { return false }
        lastCommit = nil
        guard rec.generation == generation, now - rec.committedAt <= contextTimeout else {
            return false
        }
        if let delta = rec.freqDelta {
            freq?.rollback(delta)
        }
        if let code = rec.learnedUserCode, let text = rec.learnedUserText {
            user?.removeExact(code: code, text: text)
        }
        return true
    }

    /// 取出第 i 个候选并把它占用的编码从缓冲里去掉，返回上屏文本。
    /// 剩余缓冲会重新查词，所以可以连续选词。
    public func select(_ i: Int) -> (String, Bool) {
        selectCandidate(i, nil, generation: 0)
    }

    func select(_ i: Int, generation: Int) -> (String, Bool) {
        selectCandidate(i, nil, generation: generation)
    }

    /// 取出第 i 个候选的首字或尾字。编码消耗和 select 一样。
    public func selectChar(_ i: Int, last: Bool) -> (String, Bool) {
        selectCandidate(i) { text in
            let scalars = text.unicodeScalars
            guard let first = scalars.first else { return "" }
            return last ? String(scalars.last ?? first) : String(first)
        }
    }

    func selectCandidate(
        _ i: Int, _ pick: ((String) -> String)?, generation: Int = 0
    ) -> (String, Bool) {
        guard i >= 0, i < cands.count else { return ("", false) }
        let c = cands[i]
        var text = c.text
        if let pick {
            text = pick(text)
            if text.isEmpty { return ("", false) }
        }
        // 候选的编码可能比缓冲长（词还没打全，例如 wofax 选「我发现」），
        // 这种情况把缓冲整个消耗掉即可。
        var used = c.codeLen
        if used > buf.count { used = buf.count }
        let consumedFullBuf = used == buf.count
        let entryCode: String
        if pick == nil && !c.code.isEmpty {
            entryCode = c.code
        } else {
            entryCode = String(decoding: buf.prefix(used), as: UTF8.self)
        }
        var delta: FreqDelta?
        var learnedCode: String?
        var learnedText: String?
        if c.isDynamic {
            freq?.clearContext()
        } else {
            delta = freq?.bump(text, code: entryCode)
            if pick == nil, consumedFullBuf, let compBuf = competitiveEnglishBuf {
                let mixKey = freq?.bumpMixPref(compBuf, isEnglish: isASCIIWord(text))
                if let mixKey {
                    delta?.mixKey = mixKey
                }
            }
            if pick == nil, c.score >> 40 == Int64(tierEnglishRaw), isLearnableEnglishWord(text) {
                let lowerCode = text.lowercased()
                let lowerBytes = Array(lowerCode.utf8)
                let knownInDict = english?.containsExact(lowerBytes, display: text) ?? false
                let knownInUser = user?.containsExact(code: lowerCode, text: text) ?? false
                if !knownInDict && !knownInUser,
                   (freq?.count(text, code: lowerCode) ?? 0) >= englishAutoLearnThreshold,
                   user?.addEnglish(code: lowerCode, text: text) == true
                {
                    learnedCode = lowerCode
                    learnedText = text
                }
            }
        }
        // 连续单字选词与分步选词共用同一套纯中文双拼守卫：排除纠错词、英文、
        // 动态候选、以词定字、未打全的奇数简码与辅码，避免脏编码写进 userdict.tsv。
        let tier = c.score >> 40
        let stepScalars = text.unicodeScalars
        let stepCode = Array(buf.prefix(used))
        let isPureChineseStep = pick == nil
            && !c.isDynamic
            && tier != Int64(tierTypo)
            && tier != Int64(tierEnglishExact)
            && tier != Int64(tierEnglishRaw)
            && c.codeLen <= buf.count
            && used % 2 == 0
            && !stepScalars.isEmpty
            && stepScalars.count * 2 == used
            && stepCode.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") }
            && stepScalars.allSatisfy { $0.value >= 0x80 && $0.properties.isIdeographic }
        if isPureChineseStep && used == 2 {
            singles += 1
            picked.append(contentsOf: text.utf8)
            pickedCode.append(contentsOf: stepCode)
        } else {
            singles = 0
            picked.removeAll(keepingCapacity: true)
            pickedCode.removeAll(keepingCapacity: true)
        }
        if sessionValid && isPureChineseStep {
            sessionSteps += 1
            sessionText.append(contentsOf: text.utf8)
            sessionCode.append(contentsOf: stepCode)
        } else {
            sessionValid = false
        }
        // 确认选中非纠错、整段命中的正常中文词时，把这组落点喂给盲打热区校准。
        if pick == nil,
           !c.isDynamic,
           c.score >> 40 != Int64(tierTypo),
           c.score >> 40 != Int64(tierEnglishRaw),
           consumedFullBuf,
           let cal = touchCalibration,
           bufTouchPoints.count == buf.count
        {
            for k in 0..<used {
                let rawCh = buf[k]
                let lower = (rawCh >= UInt8(ascii: "A") && rawCh <= UInt8(ascii: "Z"))
                    ? rawCh + (UInt8(ascii: "a") - UInt8(ascii: "A"))
                    : rawCh
                if let pt = bufTouchPoints[k],
                   let li = letterIndex(lower),
                   let frame = keyFrames[li]
                {
                    cal.record(letter: lower, point: pt, frame: frame)
                }
            }
        }
        buf.removeFirst(used)
        bufTouchPoints.removeFirst(min(used, bufTouchPoints.count))
        composeCache.clear()
        if !buf.isEmpty && !text.isEmpty {
            surroundingContext = SurroundingContext(text: surroundingContext.rawText + text)
        }
        if buf.isEmpty {
            if singles >= 2 && pickedCode.count >= 4 {
                let code = umlautVariant(pickedCode) ?? pickedCode
                let tStr = String(decoding: picked, as: UTF8.self)
                if !(dict?.containsExact(code, tStr) ?? false) {
                    let cStr = String(decoding: code, as: UTF8.self)
                    if user?.add(code: cStr, text: tStr) == true {
                        learnedCode = cStr
                        learnedText = tStr
                    }
                }
            } else if sessionValid && sessionSteps == 2 && sessionCode.count == 6 {
                let code = umlautVariant(sessionCode) ?? sessionCode
                let phrase = String(decoding: sessionText, as: UTF8.self)
                if !(dict?.containsExact(code, phrase) ?? false) {
                    let cStr = String(decoding: code, as: UTF8.self)
                    if user?.add(code: cStr, text: phrase) == true {
                        learnedCode = cStr
                        learnedText = phrase
                    }
                }
            }
            picked.removeAll(keepingCapacity: true)
            pickedCode.removeAll(keepingCapacity: true)
            singles = 0
            sessionText.removeAll(keepingCapacity: true)
            sessionCode.removeAll(keepingCapacity: true)
            sessionSteps = 0
            sessionValid = true
            englishQuery = false
            afterDigit = false
            competitiveEnglishBuf = nil
        }
        if c.isDynamic {
            lastCommit = nil
        } else {
            lastCommit = CommitRecord(
                freqDelta: delta,
                learnedUserCode: learnedCode,
                learnedUserText: learnedText,
                committedAt: Date.timeIntervalSinceReferenceDate,
                generation: generation)
        }
        refresh()
        return (text, true)
    }

    /// 回车把原始英文缓冲直接上屏时累计频次；词表未收录的纯英文词累计满
    /// englishAutoLearnThreshold 次后自动学入用户词表，供后续前缀补全与容错。
    func recordRawEnglish(_ raw: String, generation: Int = 0) {
        guard isLearnableEnglishWord(raw) else { return }
        let lowerCode = raw.lowercased()
        let lowerBytes = Array(lowerCode.utf8)
        let delta = freq?.bump(raw, code: lowerCode)
        var learnedCode: String?
        var learnedText: String?
        let knownInDict = english?.containsExact(lowerBytes, display: raw) ?? false
        let knownInUser = user?.containsExact(code: lowerCode, text: raw) ?? false
        if !knownInDict && !knownInUser,
           (freq?.count(raw, code: lowerCode) ?? 0) >= englishAutoLearnThreshold,
           user?.addEnglish(code: lowerCode, text: raw) == true
        {
            learnedCode = lowerCode
            learnedText = raw
        }
        if delta != nil || learnedCode != nil {
            lastCommit = CommitRecord(
                freqDelta: delta,
                learnedUserCode: learnedCode,
                learnedUserText: learnedText,
                committedAt: Date.timeIntervalSinceReferenceDate,
                generation: generation)
        }
    }

    /// 重建候选流并回到第 1 页。每次按键算到第 2 页：候选窗要靠 HasNextPage
    /// 判断有没有下一页，一次算够免得每键重算两遍。
    func refresh() {
        stream = []
        limit = 0
        exhausted = false
        cands = []
        page = 0
        guard !buf.isEmpty else {
            competitiveEnglishBuf = nil
            refreshDate = nil
            return
        }
        if dict == nil, english == nil, !(user?.hasEnglish ?? false) { return }
        refreshDate = now()
        ensure(max(2 * pageSize, initialStreamSize))
    }

    /// 保证 stream 至少有 n 个候选，或已经到底。limit 按指数增长，避免每翻
    /// 一页都全量重算；扩大上限只在尾部追加更低分的候选，前面的顺序不变。
    func ensure(_ n: Int) {
        while stream.count < n && !exhausted {
            rebuild(max(n, limit * 2, pageSize))
        }
    }

    /// 重新计算正常候选到 limit 个。不足说明词库到底，顺带把纠错候选接在末尾。
    func rebuild(_ limit: Int) {
        var normal = collect(buf, limit, [])
        // j/q/x/y 后的 ü 在自然码里按 v 键存，但 Rime 也接受照拼音写成 u。
        if let alt = umlautVariant(buf) {
            normal = collect(alt, limit, normal)
        }
        let topChinese = normal.first
        let mixed = mixedCandidates(buf, limit)
        normal = mergeCandidates(normal, mixed, limit)
        self.limit = limit
        exhausted = normal.count < limit
        var promotedTexts = Set<String>()
        if hasTouchGeometry, buf.count >= 2, buf.count % 2 == 0 {
            let detailed = detailedCorrections(buf, normal)
            promotedTexts = promoteHighConfidenceTouchCorrections(
                into: &normal, from: detailed, topChinese: topChinese)
            if exhausted {
                for item in detailed where !promotedTexts.contains(item.candidate.text) {
                    normal.append(item.candidate)
                }
            }
        } else if exhausted {
            normal.append(contentsOf: corrections(buf, normal))
        }
        stream = englishCandidates(
            normal, includeTail: exhausted, topChinese: topChinese, hasMixed: !mixed.isEmpty)
        stream = injectDynamicCandidates(into: stream)
        if page * pageSize < stream.count {
            setPage(page)
        }
    }

    /// 内置日期/时间/星期/农历/时间戳动态候选：仅在全小写精确匹配触发编码时注入，
    /// 紧跟在对应锚点词（如「时间」「日期」「date」）之后，绝不抢占首位。
    func injectDynamicCandidates(into base: [Candidate]) -> [Candidate] {
        guard !buf.isEmpty,
              buf.allSatisfy({ $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") })
        else { return base }
        let code = String(decoding: buf, as: UTF8.self)
        let date = refreshDate ?? now()
        let cal = dynamicCalendar ?? Calendar.current
        guard let match = DynamicCandidates.match(code: code, date: date, calendar: cal) else {
            return base
        }
        if match.requiresEnglishQuery {
            let hasEnglishSource = english != nil || (user?.hasEnglish ?? false)
            guard englishQuery, hasEnglishSource else { return base }
        }

        var out = base
        let anchorIdx = out.firstIndex { $0.text == match.anchor }
        var insertAt = anchorIdx.map { $0 + 1 } ?? min(1, out.count)
        let score = candidateScore(0, buf.count, buf.count)
        for text in match.items where !hasText(out, text) {
            out.insert(
                Candidate(text, buf.count, score, code: code, isDynamic: true),
                at: insertAt)
            insertAt += 1
        }
        return out
    }

    /// 英文候选的安插规则：
    /// 1. 精确命中整串：用户输入大写时直排首位；全小写时看中文是否命中整段真词（tierExact）
    ///    或强奇数简拼（差最后 1 键的 tierLong 高频词），后者按英文词频阈值切分默认位次，
    ///    且用户在这条缓冲上的历史中英偏好（mixPrefs）可以反超。
    /// 2. 5 字母以上的前缀补全与按需容错：若中文没有真词覆盖（仅有短前缀单字/辅码/组句）
    ///    且非 Shift 混排，直接前置到首页（无组句、带大写或有用户词频时直排首位，冷启动
    ///    与组句共存时排第 2），不再被大量单字挡在翻页之后；有中文真词时仍追加到末尾。
    /// 3. 都不命中时给原文兜底。大小写由预编辑串推导，词库 display 作为基准形态。
    func englishCandidates(
        _ normal: [Candidate], includeTail: Bool, topChinese: Candidate?, hasMixed: Bool
    ) -> [Candidate] {
        competitiveEnglishBuf = nil
        let hasUserEnglish = user?.hasEnglish ?? false
        guard english != nil || hasUserEnglish, englishQuery, !buf.isEmpty else { return normal }
        let lowerStr = String(decoding: buf, as: UTF8.self).lowercased()
        let lower = Array(lowerStr.utf8)
        guard lower.count >= englishMinExact,
              lower.allSatisfy({ $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") })
        else { return normal }

        let topTier = topChinese.map { $0.score >> 40 } ?? -1
        let topWeight = topChinese.map { $0.score & ((1 << 40) - 1) } ?? 0
        let isChineseExact = topTier >= Int64(tierExact)
        let isChineseOneAwayLong = buf.count % 2 == 1
            && topTier == Int64(tierLong)
            && topChinese?.codeLen == buf.count + 1
        let isStrongChineseLong = isChineseOneAwayLong && topWeight >= strongChineseLongWeight
        let hasChineseRealWord = topTier >= Int64(tierExact) || topTier == Int64(tierLong)
        let hasChineseCompose = topTier == Int64(tierCompose)

        let exact = mergeEnglishMatches(
            english?.lookup(lower, exactOnly: true, limit: englishMaxCandidates, freq: freq) ?? [],
            user?.lookupEnglish(lower, exactOnly: true, limit: englishMaxCandidates, freq: freq) ?? [],
            limit: englishMaxCandidates)
        let prefix: [EnglishMatch]
        if lower.count >= englishMinPrefix {
            let dictPrefix = english?.lookup(
                lower, exactOnly: false, limit: englishMaxCandidates + exact.count, freq: freq)
                .filter { !$0.exact } ?? []
            let userPrefix = user?.lookupEnglish(
                lower, exactOnly: false, limit: englishMaxCandidates, freq: freq)
                .filter { !$0.exact } ?? []
            prefix = mergeEnglishMatches(dictPrefix, userPrefix, limit: englishMaxCandidates)
        } else {
            prefix = []
        }
        let fuzzy: [EnglishMatch]
        if lower.count >= englishMinFuzzy && exact.isEmpty && prefix.isEmpty
            && !hasChineseRealWord && !hasMixed
        {
            let dictFuzzy = english?.fuzzyLookup(lower, limit: englishMaxCandidates, freq: freq) ?? []
            let userFuzzy = user?.fuzzyEnglish(lower, limit: englishMaxCandidates, freq: freq) ?? []
            fuzzy = mergeEnglishFuzzyMatches(dictFuzzy, userFuzzy, limit: englishMaxCandidates)
        } else {
            fuzzy = []
        }

        var out = normal
        let hasUppercase = buf.contains { $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z") }
        let rawFallback = englishDisplay(String(decoding: buf, as: UTF8.self))

        if exact.isEmpty && prefix.isEmpty && fuzzy.isEmpty {
            let promoteRaw = !hasChineseRealWord && !hasChineseCompose && !hasMixed
                && (hasUppercase || lower.count >= englishMinPrefix)
            guard includeTail || promoteRaw else { return out }
            // 词表不认识这串字母：给一条原文兜底，让「中文态直接打英文」仍可选。
            if !hasText(out, rawFallback) {
                let rawCand = Candidate(
                    rawFallback, buf.count, englishScore(tierEnglishRaw, 0), code: lowerStr)
                if promoteRaw {
                    let at = hasUppercase ? 0 : min(1, out.count)
                    out.insert(rawCand, at: at)
                } else {
                    out.append(rawCand)
                }
            }
            return out
        }

        let hasCompetitiveChinese = isChineseExact || isChineseOneAwayLong
        if !hasUppercase && !exact.isEmpty && hasCompetitiveChinese {
            competitiveEnglishBuf = lowerStr
        }

        var shown = Set<String>()
        var nextAt = 0
        if !exact.isEmpty {
            var exactFirst: Bool
            if hasUppercase || exact[0].isPinned {
                exactFirst = true
            } else if isChineseExact {
                exactFirst = false
            } else if isStrongChineseLong {
                exactFirst = exact[0].weight >= highFreqEnglishWeight
            } else {
                exactFirst = true
            }
            if !hasUppercase && !exact[0].isPinned && hasCompetitiveChinese {
                let enPref = freq?.mixPref(lowerStr, isEnglish: true) ?? 0
                let zhPref = freq?.mixPref(lowerStr, isEnglish: false) ?? 0
                if enPref > zhPref {
                    exactFirst = true
                } else if zhPref > enPref {
                    exactFirst = false
                }
            }
            nextAt = exactFirst ? 0 : min(1, out.count)
            for m in exact {
                let text = englishDisplay(m.display)
                shown.insert(text)
                if hasText(out, text) { continue }
                out.insert(
                    Candidate(text, buf.count, englishScore(tierEnglishExact, m.weight), code: m.code),
                    at: nextAt)
                nextAt += 1
            }
        }

        let promotePrefix = !hasChineseRealWord && !hasMixed
        if !prefix.isEmpty {
            if promotePrefix {
                var at: Int
                if !exact.isEmpty {
                    at = nextAt
                } else {
                    let topLearned = prefix[0].isUser
                        || (freq?.englishPickCount(display: prefix[0].display, code: prefix[0].code) ?? 0) > 0
                    let firstSlot = hasUppercase || !hasChineseCompose || topLearned
                    at = firstSlot ? 0 : min(1, out.count)
                }
                var inserted = 0
                for m in prefix {
                    let text = englishDisplay(m.display)
                    if shown.contains(text) || hasText(out, text) { continue }
                    shown.insert(text)
                    out.insert(
                        Candidate(
                            text, buf.count, englishScore(tierEnglishPrefix, m.weight), code: m.code),
                        at: at)
                    at += 1
                    inserted += 1
                    if inserted >= englishMaxCandidates { break }
                }
            } else if includeTail {
                var inserted = 0
                for m in prefix {
                    let text = englishDisplay(m.display)
                    if shown.contains(text) || hasText(out, text) { continue }
                    shown.insert(text)
                    out.append(Candidate(
                        text, buf.count,
                        englishScore(tierEnglishPrefix, m.weight), code: m.code))
                    inserted += 1
                    if inserted >= englishMaxCandidates { break }
                }
            }
        }

        if !fuzzy.isEmpty {
            let topLearned = fuzzy[0].isUser
                || (freq?.englishPickCount(display: fuzzy[0].display, code: fuzzy[0].code) ?? 0) > 0
            let firstSlot = hasUppercase || !hasChineseCompose || topLearned
            var at = firstSlot ? 0 : min(1, out.count)
            var inserted = 0
            for m in fuzzy {
                let text = englishDisplay(m.display)
                if shown.contains(text) || hasText(out, text) { continue }
                shown.insert(text)
                out.insert(
                    Candidate(
                        text, buf.count, englishScore(tierEnglishPrefix, m.weight), code: m.code),
                    at: at)
                at += 1
                inserted += 1
                if inserted >= englishMaxCandidates { break }
            }
            if includeTail && !shown.contains(rawFallback) && !hasText(out, rawFallback) {
                out.append(Candidate(
                    rawFallback, buf.count, englishScore(tierEnglishRaw, 0), code: lowerStr))
            }
        }
        return out
    }

    func mergeEnglishMatches(
        _ a: [EnglishMatch], _ b: [EnglishMatch], limit: Int
    ) -> [EnglishMatch] {
        if b.isEmpty { return Array(a.prefix(limit)) }
        if a.isEmpty { return Array(b.prefix(limit)) }
        var byDisplay: [String: EnglishMatch] = [:]
        for m in a + b {
            if let old = byDisplay[m.display] {
                let keepNew = m.isPinned != old.isPinned
                    ? m.isPinned
                    : englishEffectiveWeight(m, freq: freq) > englishEffectiveWeight(old, freq: freq)
                if keepNew { byDisplay[m.display] = m }
            } else {
                byDisplay[m.display] = m
            }
        }
        var out = Array(byDisplay.values)
        sortEnglishMatches(&out, freq: freq)
        if out.count > limit { out.removeLast(out.count - limit) }
        return out
    }

    func mergeEnglishFuzzyMatches(
        _ a: [EnglishMatch], _ b: [EnglishMatch], limit: Int
    ) -> [EnglishMatch] {
        if b.isEmpty { return Array(a.prefix(limit)) }
        if a.isEmpty { return Array(b.prefix(limit)) }
        var byDisplay: [String: EnglishMatch] = [:]
        for m in a + b {
            if let old = byDisplay[m.display] {
                if m.editDistance < old.editDistance
                    || (m.editDistance == old.editDistance
                        && englishEffectiveWeight(m, freq: freq) > englishEffectiveWeight(old, freq: freq))
                {
                    byDisplay[m.display] = m
                }
            } else {
                byDisplay[m.display] = m
            }
        }
        var out = Array(byDisplay.values)
        sortEnglishFuzzyMatches(&out, freq: freq)
        if out.count > limit { out.removeLast(out.count - limit) }
        return out
    }

    /// 按预编辑串的大小写推导显示形态：首字母大写 → Title，前两个大写 → ALL CAPS，
    /// 其余保持原样。词库里已带混合大小写的专名（GitHub、MacBook）原样保留。
    func englishDisplay(_ word: String) -> String {
        englishDisplay(word, for: buf)
    }

    func englishDisplay(_ word: String, for bytes: [UInt8]) -> String {
        let upperCount = bytes.prefix(2).filter {
            $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z")
        }.count
        if upperCount == 2 { return word.uppercased() }
        if let first = bytes.first, first >= UInt8(ascii: "A") && first <= UInt8(ascii: "Z") {
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        return word
    }

    /// 纠错候选，按文本去掉正常段里已有的词。只在正常段到底后调用。
    func corrections(_ buf: [UInt8], _ normal: [Candidate]) -> [Candidate] {
        detailedCorrections(buf, normal).map(\.candidate)
    }

    func detailedCorrections(_ buf: [UInt8], _ normal: [Candidate]) -> [TypoCorrection] {
        guard let dict else { return [] }
        let bonus: ((Int, UInt8, UInt8) -> Double)? = hasTouchGeometry
            ? { [self] pos, from, to in self.typoBonus(at: pos, from: from, to: to) }
            : nil
        var corrs = dict.correctionsDetailed(buf, maxCorrections, touchBonus: bonus)
        if let alt = umlautVariant(buf) {
            let altCorrs = dict.correctionsDetailed(alt, maxCorrections, touchBonus: bonus)
            for item in altCorrs {
                if let idx = corrs.firstIndex(where: { $0.candidate.text == item.candidate.text }) {
                    if item.candidate.score > corrs[idx].candidate.score {
                        corrs[idx] = item
                    }
                } else {
                    corrs.append(item)
                }
            }
            corrs.sort { $0.candidate.score > $1.candidate.score }
            if corrs.count > maxCorrections {
                corrs.removeLast(corrs.count - maxCorrections)
            }
        }
        var out: [TypoCorrection] = []
        for item in corrs
        where !hasText(normal, item.candidate.text)
            && !out.contains(where: { $0.candidate.text == item.candidate.text })
        {
            out.append(item)
        }
        return out
    }

    /// 触点明显贴近邻键边界且纠错结果是高频整词时，将其提到候选条前排（第 1 或第 2 位），
    /// 避免在双拼下被生僻合法音节压到翻页之后。
    private func promoteHighConfidenceTouchCorrections(
        into normal: inout [Candidate],
        from detailed: [TypoCorrection],
        topChinese: Candidate?
    ) -> Set<String> {
        guard let best = detailed.first,
              best.isSingleExactWord,
              best.spatialBonus >= 2.2
        else { return [] }

        let topTier = topChinese.map { $0.score >> 40 } ?? -1
        let topWeight = Double(topChinese.map { $0.score & ((1 << 40) - 1) } ?? 0)
        let hasExactNormal = topTier >= Int64(tierExact)

        let insertAt: Int?
        if !hasExactNormal {
            if best.spatialBonus >= 2.6 && best.rawWeight >= 1000 && (topChinese == nil || topChinese!.codeLen < buf.count || best.rawWeight > topWeight * 3) {
                insertAt = 0
            } else if best.rawWeight >= 300 {
                insertAt = min(1, normal.count)
            } else {
                insertAt = nil
            }
        } else if best.spatialBonus >= 2.6 && best.rawWeight > max(500, topWeight * 3) {
            // 原键本身已经命中真词时不抢首位，放到第 2 位供用户一眼点选。
            insertAt = min(1, normal.count)
        } else {
            insertAt = nil
        }

        guard let at = insertAt else { return [] }
        normal.insert(best.candidate, at: at)
        return [best.candidate.text]
    }

    /// 几何全齐、且当前缓冲至少有一个有效落点时启用触点加权。
    private var hasTouchGeometry: Bool {
        guard keyFrames.allSatisfy({ $0 != nil }) else { return false }
        if bufTouchPoints.contains(where: { $0 != nil }) { return true }
        return !buf.isEmpty && buf.allSatisfy { letter in
            guard let index = letterIndex(letter) else { return true }
            return touchPoints[index] != nil
        }
    }

    /// 收集一种拼写下的正常候选，最多 limit 个。
    func collect(_ buf: [UInt8], _ limit: Int, _ cands: [Candidate]) -> [Candidate] {
        var cands = cands
        guard let dict else { return cands }
        if buf.count == 1 {
            // 单键：给出这个键开头的最高频词，例如 l → 了。
            cands = mergeCandidates(cands, dict.short(buf[0], freq, afterDigit: afterDigit), limit)
        } else {
            cands = collectDict(buf, limit, cands)
        }
        if let phrases {
            let date = refreshDate ?? now()
            let cal = dynamicCalendar ?? Calendar.current
            cands = mergeCandidates(
                cands, phrases.lookup(buf, limit, freq, date: date, calendar: cal), limit)
        }
        if let user {
            cands = mergeCandidates(cands, user.lookupChinese(buf, limit, freq, dict: dict), limit)
        }
        return cands
    }

    func collectDict(
        _ code: [UInt8], _ limit: Int, _ cands: [Candidate],
        useComposeCache: Bool = true
    ) -> [Candidate] {
        var cands = cands
        guard let dict, code.count >= 2 else { return cands }
        cands = mergeCandidates(
            cands,
            dict.lookup(
                code, limit: limit, freq: freq, afterDigit: afterDigit,
                surrounding: surroundingContext),
            limit)
        for c in dict.compose(
            code, limit: limit, freq: freq,
            surrounding: surroundingContext,
            cache: useComposeCache ? composeCache : nil)
        {
            cands = insertCandidate(cands, c, limit)
        }
        return cands
    }

    /// 中英混输候选：缓冲里有大写字母（由 Shift 引入）时，把末尾至少两键的纯小写
    /// 双拼后缀拆出来查中文词和组句，再和前面的单大写字母、全大写缩写或已命中的
    /// 英文词用空格拼成混排候选。全小写输入不进这条路径，避免干扰双拼简拼和纠错。
    func mixedCandidates(_ buf: [UInt8], _ limit: Int) -> [Candidate] {
        guard dict != nil, buf.count >= 3, limit > 0,
              let lastUpper = buf.lastIndex(where: { $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z") }),
              lastUpper + 2 < buf.count
        else { return [] }
        let tailStart = lastUpper + 1
        guard buf[tailStart...].allSatisfy({ $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") })
        else { return [] }

        var out: [Candidate] = []
        for splitAt in tailStart...(buf.count - 2) {
            let prefix = Array(buf[0..<splitAt])
            guard let prefixText = mixedPrefix(prefix) else { continue }
            let tail = Array(buf[splitAt..<buf.count])
            var chinese = collectDict(tail, limit, [], useComposeCache: false)
            if let alt = umlautVariant(tail) {
                chinese = collectDict(alt, limit, chinese, useComposeCache: false)
            }
            for c in chinese {
                let text = prefixText + " " + c.text
                let fullCode = String(decoding: prefix, as: UTF8.self) + (c.code.isEmpty ? "" : c.code)
                let score = c.score + (freq?.boost(text, code: fullCode) ?? 0)
                out = insertCandidate(
                    out, Candidate(text, splitAt + c.codeLen, score, code: fullCode), limit)
            }
        }
        return out
    }

    func mixedPrefix(_ prefix: [UInt8]) -> String? {
        if prefix.count == 1 {
            return String(decoding: prefix, as: UTF8.self)
        }
        if prefix.allSatisfy({ $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z") }) {
            return String(decoding: prefix, as: UTF8.self)
        }
        let lower = Array(String(decoding: prefix, as: UTF8.self).lowercased().utf8)
        guard lower.count >= englishMinExact,
              lower.allSatisfy({ $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") })
        else { return nil }
        if let match = english?.lookup(lower, exactOnly: true, limit: 1, freq: freq).first {
            return englishDisplay(match.display, for: prefix)
        }
        if let match = user?.lookupEnglish(lower, exactOnly: true, limit: 1, freq: freq).first {
            return englishDisplay(match.display, for: prefix)
        }
        return nil
    }

    /// 把当前页指向 stream 的第 target 页切片。调用前须保证该页有候选。
    func setPage(_ target: Int) {
        let start = target * pageSize
        let end = min((target + 1) * pageSize, stream.count)
        page = target
        cands = Array(stream[start..<end])
    }

    /// 翻页。delta 为 +1/-1，返回 false 表示没有翻动（已到首页/末页）。
    public func page(_ delta: Int) -> Bool {
        if delta == 0 || stream.isEmpty { return false }
        let target = page + delta
        if target < 0 { return false }
        ensure((target + 1) * pageSize)
        if target * pageSize >= stream.count { return false }
        setPage(target)
        return true
    }

    /// 是否还有下一页。按需把流补到下一页页尾再判断。
    public func hasNextPage() -> Bool {
        if stream.isEmpty { return false }
        ensure((page + 2) * pageSize)
        return stream.count > (page + 1) * pageSize
    }

    /// 流里的全部候选（最多 maxPages 页），供键盘一次展开。它只补建流，不改变当前页。
    public func allCandidates() -> [Candidate] {
        candidates(upTo: maxPages * pageSize).items
    }

    /// 返回流里前 count 个候选（不超过 maxPages * pageSize）及是否还有更多，只补建流不改当前页。
    public func candidates(upTo count: Int) -> (items: [Candidate], hasMore: Bool) {
        if stream.isEmpty || count <= 0 { return ([], false) }
        let cap = min(count, maxPages * pageSize)
        let probe = cap < maxPages * pageSize ? cap + 1 : cap
        ensure(probe)
        let items = Array(stream[..<min(cap, stream.count)])
        let hasMore = cap < maxPages * pageSize && stream.count > cap
        return (items, hasMore)
    }

    /// 返回当前已算好的候选流前缀及是否还有更多，不触发额外重算。
    public func prefetchedCandidates() -> (items: [Candidate], hasMore: Bool) {
        if stream.isEmpty { return ([], false) }
        let cap = maxPages * pageSize
        let count = min(stream.count, cap)
        let hasMore = count < cap && (stream.count > count || !exhausted)
        return (Array(stream[..<count]), hasMore)
    }

    /// 选出流里的第 i 个候选，索引可以落在后续页。
    public func selectGlobal(_ i: Int) -> (String, Bool) {
        selectGlobal(i, generation: 0)
    }

    func selectGlobal(_ i: Int, generation: Int) -> (String, Bool) {
        if i < 0 { return ("", false) }
        ensure(i + 1)
        if i >= stream.count { return ("", false) }
        cands = stream
        return select(i, generation: generation)
    }

    /// 选出流里第 i 个候选的首字或尾字，索引可以落在后续页。
    public func selectCharGlobal(_ i: Int, last: Bool) -> (String, Bool) {
        if i < 0 { return ("", false) }
        ensure(i + 1)
        if i >= stream.count { return ("", false) }
        cands = stream
        return selectChar(i, last: last)
    }
}

func hasText(_ cands: [Candidate], _ text: String) -> Bool {
    for c in cands where c.text == text {
        return true
    }
    return false
}

/// 满足自动学入用户英文词表的基本条件：纯 ASCII 字母且长度 3...maxBuf。
@inline(__always)
func isLearnableEnglishWord(_ text: String) -> Bool {
    let n = text.utf8.count
    return n >= 3 && n <= maxBuf && isASCIIWord(text)
}

/// 把 j/q/x/y + u 的两键组合改写成 j/q/x/y + v。
/// 双拼里每个音节固定两键，所以按位置判断不会误伤别的韵母。
func umlautVariant(_ buf: [UInt8]) -> [UInt8]? {
    var out: [UInt8]?
    var changed = false
    var i = 0
    while i + 1 < buf.count {
        let c = buf[i]
        if (c == UInt8(ascii: "j") || c == UInt8(ascii: "q")
            || c == UInt8(ascii: "x") || c == UInt8(ascii: "y"))
            && buf[i + 1] == UInt8(ascii: "u")
        {
            if out == nil { out = buf }
            out![i + 1] = UInt8(ascii: "v")
            changed = true
        }
        i += 2
    }
    return changed ? out : nil
}

/// 合并两种拼写写法的候选，保持分层与词频顺序。
func mergeCandidates(_ a: [Candidate], _ b: [Candidate], _ limit: Int) -> [Candidate] {
    if b.isEmpty { return a }
    var out: [Candidate] = []
    out.reserveCapacity(limit)
    for list in [a, b] {
        for c in list {
            out = insertCandidate(out, c, limit)
        }
    }
    return out
}
