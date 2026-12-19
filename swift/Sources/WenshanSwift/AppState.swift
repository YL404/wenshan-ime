import AppKit
import InputMethodKit
import WenshanCore

/// 输入法进程的全部状态。IMK 回调和候选窗都在主线程，所以整类标 @MainActor。
@MainActor
final class AppState {
    static let shared = AppState()

    let engine: Engine
    let session: Session
    let candidates = CandidateWindow()
    let dictCount: Int
    let englishCount: Int
    /// 词表打不开的原因。输入法是常驻进程，崩了系统会反复拉起再崩，
    /// 所以这时不退出，按无词表运行：拼音只能按原样上屏。
    let dictError: String?
    let debugKeys: Bool

    var currentClient: (any IMKTextInput)?
    var caret = NSRect.zero
    var caretValid = false

    // 用来区分「按住 Shift 打大写/组合键/鼠标多选」和「轻点 Shift 切中英」。
    var shiftDown = false
    var shiftUsed = false
    var shiftKeyCode: UInt16 = 0
    var shiftDownTime: TimeInterval = 0

    private static let nonShiftModifiers: NSEvent.ModifierFlags = [
        .command, .control, .option, .function,
    ]
    private static let shiftTapMaxDuration: TimeInterval = 0.4

    var hudToken = 0
    var previewToken = 0

    private init() {
        var dict: Dict?
        var dictError: String?
        if let url = Paths.dictURL() {
            do {
                dict = try Dict(data: Data(contentsOf: url, options: .mappedIfSafe))
            } catch {
                dictError = "词表加载失败: \(error)"
            }
        } else {
            dictError = "缺少 dict.bin：app 的 Resources 里没有，当前目录也没有"
        }
        self.dictError = dictError
        dictCount = dict?.count ?? 0
        var english: EnglishDict?
        var englishCount = 0
        if let url = Paths.englishURL() {
            do {
                english = try EnglishDict(
                    data: Data(contentsOf: url, options: .mappedIfSafe))
                englishCount = english?.count ?? 0
            } catch {
                Log.shared.write("英文词表加载失败: \(error)")
            }
        }
        self.englishCount = englishCount
        debugKeys = FileManager.default.fileExists(atPath: Paths.debugFlag.path)

        engine = Engine(dict: dict)
        if let english { engine.setEnglishDict(english) }
        engine.setFreq(Freq.load(Paths.freq.path))
        engine.setUserDict(UserDict.load(Paths.userDict.path))
        engine.setPhrases(UserDict.load(Paths.phrases.path))
        session = Session(eng: engine)

        // 补空格的判断要读宿主正文：光标前一个字符。查不到就当前面没有字符。
        session.setLookbehind { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let client = self.currentClient else { return nil }
                return self.characterBefore(client)
            }
        }
        // 组句首段衔接与前文重现加权：仅在每轮新组合开头读一次光标前最多 64 字。
        session.setContextBefore { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let client = self.currentClient else { return "" }
                return self.textBefore(client)
            }
        }
        AppearanceSettings.shared.onChange = { [weak self] in
            self?.refreshAppearancePreviewIfVisible()
        }
    }

    func start(enableClipboard: Bool = true) {
        if let dictError {
            Log.shared.write("\(dictError)；按无词表运行")
        } else {
            Log.shared.write(
                "词表 \(dictCount) 条，英文 \(englishCount) 条，来自 \(Paths.dictURL()?.path ?? "?")")
        }
        if debugKeys { Log.shared.write("调试模式：打印每个按键") }
        Log.shared.write("用户数据目录 \(Paths.appSupport.path)")
        if enableClipboard {
            MacClipboardService.shared.start()
        }
    }

    // MARK: - IMK 回调

    func handle(_ event: NSEvent, client: any IMKTextInput) -> Bool {
        let type = event.type
        let mods = event.modifierFlags
        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
            if shiftDown { shiftUsed = true }
            return false
        }
        if debugKeys {
            Log.shared.write(
                "key type=\(type.rawValue) code=\(event.keyCode) mods=\(mods.rawValue) "
                    + "mode=\(session.currentMode) buf=\(session.preedit)")
        }

        if type == .flagsChanged {
            handleFlags(mods, keyCode: event.keyCode, timestamp: event.timestamp)
            return false
        }
        if type != .keyDown { return false }
        // 按住 Shift 期间按过别的键，松开时就不算「轻点」。
        if shiftDown { shiftUsed = true }

        let raw = event.characters?.utf8.first ?? 0
        var ch = raw
        if ch >= 0x41 && ch <= 0x5A { ch += 0x20 }  // A-Z -> a-z
        let keyCode = event.keyCode

        // 带 Command/Control/Option 的组合键一律放行，交给应用自己处理。
        if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
            return false
        }
        // 英文直通模式：按键交给应用，补空格仍由规则层判断。
        if session.currentMode == .english {
            let res = session.passthrough(ch)
            if !res.text.isEmpty { insertText(client, res.text) }
            return false
        }

        // 中文态 Shift+字母一律进组合缓冲，作为英文词的起点。
        if raw >= 0x41 && raw <= 0x5A && mods.contains(.shift) {
            return commit(client, session.shiftLetter(raw))
        }
        // Shift+空格：全角/半角标点切换。
        if keyCode == keySpace && mods.contains(.shift) {
            let res = session.toggleFullWidth()
            showHUD(res.fullWidth ? "全角" : "半角")
            return true
        }

        switch keyCode {
        case keyDelete:
            return commit(client, session.backspace())
        case keyEscape:
            return commit(client, session.escape())
        case keyReturn, keyKeypadEnter:
            // 回车把缓冲里的字母原样上屏，中文状态下不用切模式就能打英文。
            return commit(client, session.returnKey())
        case keySpace:
            return commit(client, session.space())
        case keyTab:
            return commit(client, session.space())
        case keyPageUp:
            return page(client, -1)
        case keyPageDown:
            return page(client, 1)
        default:
            break
        }

        if !session.buffer.isEmpty && ch >= 0x31 && ch <= 0x39 {
            if commit(client, session.select(Int(ch - 0x31))) { return true }
        }
        // [ / ] 取当前候选的首字 / 尾字，编码消耗和正常选词一样。
        if !session.buffer.isEmpty && (ch == 0x5B || ch == 0x5D) {
            if commit(client, session.selectChar(0, last: ch == 0x5D)) { return true }
        }
        // = / - 翻页。候选窗开着时由输入法接管，到边界也不再当字符上屏。
        if !session.candidates.isEmpty && (ch == 0x3D || ch == 0x2D) {
            if page(client, ch == 0x2D ? -1 : 1) { return true }
        }
        if ch >= 0x61 && ch <= 0x7A {
            return commit(client, session.type(raw))
        }
        // 标点：先把已经输入的词上屏，再插入中文标点，这个键被消费掉。
        if commit(client, session.punctuate(ch)) { return true }
        // 其他可打印字符：先把已经输入的词上屏，这个键照常交给应用。
        let res = session.passthrough(ch)
        if !res.text.isEmpty {
            insertText(client, res.text)
            applyPreedit(client)
        }
        return false
    }

    func activate(_ sender: Any?) {
        session.reset()
        // 停用时已经写过盘；这期间文件被删或被改（README 里「删掉文件即清空」），
        // 以磁盘为准重新读，免得下次写盘把旧内容写回去。
        session.reloadIfChangedOnDisk()
        caretValid = false
        resetShiftState()
        if let client = sender as? any IMKTextInput {
            retainClient(client)
        }
        candidates.hide()
        Log.shared.write("activate mode=\(session.currentMode)")
        // 仅在词表缺失等异常态提示；窗口/文件夹焦点切换也会频繁触发 activate，
        // 不再在英文态下自动弹「英」打扰用户。
        if dictError != nil && !ClipboardHistoryWindowController.shared.isVisible {
            showHUD("词表缺失")
        }
    }

    func deactivate(_ sender: Any?) {
        finishInput(sender)
    }

    func commitComposition(_ sender: Any?) {
        finishInput(sender)
    }

    // MARK: - 上屏与预编辑

    /// 把规则层消费掉的按键结果写回应用：有文字先上屏，再刷新预编辑和候选窗。
    func commit(_ client: any IMKTextInput, _ res: Result) -> Bool {
        guard res.consumed else { return false }
        if !res.text.isEmpty {
            insertText(client, res.text)
        }
        applyPreedit(client)
        return true
    }

    /// 翻页。临时英文里翻页键先结束英文，键再交给应用。
    func page(_ client: any IMKTextInput, _ delta: Int) -> Bool {
        let res = session.page(delta)
        if !res.text.isEmpty {
            insertText(client, res.text)
            applyPreedit(client)
        }
        if res.consumed {
            showCandidates(client)
        }
        return res.consumed
    }

    /// 把当前预编辑串写给前台应用，并更新候选窗。
    func applyPreedit(_ client: any IMKTextInput) {
        retainClient(client)
        let text = session.preedit
        if text.isEmpty {
            clearMarked(client)
            candidates.hide()
            caretValid = false
            return
        }
        // 在写预编辑之前查光标：这时前台应用还没开始排版，查询不需要等它。
        if !caretValid {
            caret = caretRect(client)
            caretValid = true
        }
        // 光标停在预编辑串末尾。
        setMarked(client, text, selection: NSRange(location: text.utf16.count, length: 0))
        showCandidates(client)
    }

    func insertText(_ client: any IMKTextInput, _ text: String) {
        guard responds(client, "insertText:replacementRange:") else { return }
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func setMarked(_ client: any IMKTextInput, _ text: String, selection: NSRange) {
        guard responds(client, "setMarkedText:selectionRange:replacementRange:") else { return }
        client.setMarkedText(
            text, selectionRange: selection,
            replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func clearMarked(_ client: any IMKTextInput) {
        setMarked(client, "", selection: NSRange(location: 0, length: 0))
    }

    /// IMK 客户端理论上都要实现 IMKTextInput，但真有不实现的应用：对它发消息
    /// 会抛 NSException，输入法是常驻进程，一个异常就没了。
    func responds(_ client: any IMKTextInput, _ selector: String) -> Bool {
        (client as AnyObject).responds(to: NSSelectorFromString(selector))
    }

    func retainClient(_ client: any IMKTextInput) {
        currentClient = client
    }

    func finishInput(_ sender: Any?) {
        let client = (sender as? any IMKTextInput) ?? currentClient
        let res = session.finish()
        if !res.text.isEmpty, let client {
            insertText(client, res.text)
        }
        caretValid = false
        resetShiftState()
        if let client {
            clearMarked(client)
        }
        candidates.hide()
        currentClient = nil
        saveLearning()
    }

    func saveLearning() {
        do {
            try session.save(force: true)
        } catch {
            Log.shared.write("保存词频或自造词失败: \(error)")
        }
    }

    func showCandidates(_ client: any IMKTextInput) {
        let cands = session.candidates
        if cands.isEmpty {
            candidates.hide()
            return
        }
        candidates.show(
            cands,
            caret: caret,
            hasPrev: session.pageNo > 0,
            hasNext: session.hasNextPage)
    }

    // MARK: - Shift / 模式提示

    func resetShiftState() {
        shiftDown = false
        shiftUsed = false
        shiftKeyCode = 0
        shiftDownTime = 0
    }

    /// 处理修饰键变化。只有单独按下并短时间内松开同一侧 Shift、期间未按其他键/修饰键/鼠标才算轻点。
    func handleFlags(_ mods: NSEvent.ModifierFlags, keyCode: UInt16, timestamp: TimeInterval) {
        let hasOtherMod = !mods.intersection(Self.nonShiftModifiers).isEmpty
        let isShiftKey = keyCode == keyLeftShift || keyCode == keyRightShift
        if !isShiftKey {
            if shiftDown { shiftUsed = true }
            return
        }
        let down = mods.contains(.shift)
        if down {
            if !shiftDown {
                shiftDown = true
                shiftKeyCode = keyCode
                shiftDownTime = timestamp
                shiftUsed = hasOtherMod || NSEvent.pressedMouseButtons != 0
            } else if keyCode != shiftKeyCode || hasOtherMod {
                shiftUsed = true
            }
        } else if shiftDown {
            let elapsed = timestamp - shiftDownTime
            let shouldToggle = !shiftUsed
                && !hasOtherMod
                && NSEvent.pressedMouseButtons == 0
                && elapsed >= 0
                && elapsed <= Self.shiftTapMaxDuration
            resetShiftState()
            if shouldToggle { toggleMode() }
        }
    }

    /// 在中文/英文直通之间切换。切到英文时把没上屏的拼音按原样打出去。
    func toggleMode() {
        let res = session.toggleMode()
        caretValid = false
        if !res.text.isEmpty, let client = currentClient {
            insertText(client, res.text)
        }
        if let client = currentClient {
            applyPreedit(client)
        } else {
            candidates.hide()
        }
        showHUD(res.mode == .english ? "英" : "中")
    }

    /// 显示一小段模式提示（中文/英文/全角/半角），0.9 秒后自动收起。
    func showHUD(_ text: String) {
        hudToken += 1
        let token = hudToken
        let caret = currentClient.map { caretRect($0) } ?? mouseCaret()
        candidates.showText(text, caret: caret)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.9))
            guard let self, self.hudToken == token else { return }
            self.candidates.hideHUD()
        }
    }

    /// 在设置窗口附近弹出真实玻璃候选窗，供用户直接对比桌面背景上的字体与配色效果。
    func showAppearancePreview(anchorFrame: NSRect?) {
        let caret: NSRect
        if let frame = anchorFrame {
            // 优先放到设置窗口上方，留出空间避免遮挡配色与字体列表。
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) })?.visibleFrame
                ?? NSScreen.main?.visibleFrame
            let anchorX = frame.minX + 24
            let anchorY: CGFloat
            if let screen, frame.maxY + 56 <= screen.maxY {
                anchorY = frame.maxY + 48
            } else {
                anchorY = frame.minY - 8
            }
            caret = NSRect(x: anchorX, y: anchorY, width: 2, height: 18)
        } else {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
            caret = NSRect(x: screen.midX - 150, y: screen.midY, width: 2, height: 18)
        }
        candidates.showPreview(
            ["文山", "文化", "文字", "文章", "文案"],
            caret: caret,
            hasPrev: false,
            hasNext: true)
        schedulePreviewAutoHide()
    }

    func refreshAppearancePreviewIfVisible() {
        if candidates.refreshPreviewIfVisible() {
            schedulePreviewAutoHide()
        }
    }

    func hideAppearancePreview() {
        previewToken += 1
        candidates.hidePreview()
    }

    private func schedulePreviewAutoHide() {
        previewToken += 1
        let token = previewToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4.0))
            guard let self, self.previewToken == token else { return }
            self.candidates.hidePreview()
        }
    }

    // MARK: - 光标

    /// 取预编辑串第一个字符的位置。IMK 客户端用的是
    /// attributesForCharacterIndex:lineHeightRectangle:（Squirrel 同款）。
    func caretRect(_ client: any IMKTextInput) -> NSRect {
        if responds(client, "attributesForCharacterIndex:lineHeightRectangle:") {
            var rect = NSRect.zero
            _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
            if validCaret(rect) { return rect }
        }
        return mouseCaret()
    }

    func mouseCaret() -> NSRect {
        let p = NSEvent.mouseLocation
        // 把下移后的锚点留在鼠标所在屏幕内，避免鼠标贴近底边时掉到下方副屏。
        let minY = NSScreen.screens.first(where: { $0.frame.contains(p) })?.frame.minY
            ?? -Double.infinity
        return NSRect(x: p.x, y: max(p.y - 24, minY), width: 2, height: 16)
    }

    func validCaret(_ rect: NSRect) -> Bool {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0, rect.height < 200
        else { return false }
        // 非文本客户端常返回主屏原点 (0, 0, w, h)，多屏时会把提示弹到另一块屏角落。
        if abs(rect.minX) < 1 && abs(rect.minY) < 1 { return false }
        return NSScreen.screens.contains {
            $0.frame.contains(rect.origin) || $0.frame.intersects(rect)
        }
    }

    /// 取光标前最多 maxLength 个 UTF-16 单元的正文，供句首衔接与前文重现加权使用。
    /// 仅在每轮新组合开头调用一次；客户端不支持或取不到时返回空串。
    func textBefore(_ client: any IMKTextInput, maxLength: Int = 64) -> String {
        guard maxLength > 0,
              responds(client, "attributedSubstringFromRange:"),
              responds(client, "selectedRange")
        else { return "" }
        var loc = client.selectedRange().location
        if responds(client, "markedRange") {
            let marked = client.markedRange()
            if marked.length > 0 && marked.location != NSNotFound {
                loc = marked.location
            }
        }
        guard loc != 0, loc != NSNotFound else { return "" }
        let start = loc > maxLength ? loc - maxLength : 0
        guard let attr = client.attributedSubstring(
            from: NSRange(location: start, length: loc - start))
        else { return "" }
        return attr.string
    }

    /// 取光标前一个字符，用来判断中英文之间要不要补空格。
    /// 不是所有 IMK 客户端都实现或都肯给正文，取不到就返回 nil。
    func characterBefore(_ client: any IMKTextInput) -> Unicode.Scalar? {
        let s = textBefore(client, maxLength: 2)
        return s.unicodeScalars.last
    }

    // MARK: - 演示

    /// --demo 用：拿真实词表的候选在屏幕中间摆一条，方便截图检查外观。
    func demo() {
        for ch in "nihk".utf8 {
            _ = session.type(ch)
        }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let caret = NSRect(x: screen.midX - 120, y: screen.midY, width: 2, height: 18)
        candidates.show(
            session.candidates,
            caret: caret,
            hasPrev: session.pageNo > 0,
            hasNext: session.hasNextPage)
        Log.shared.write("demo: \(session.candidates.map(\.text))")
    }
}

private let keyDelete: UInt16 = 51
private let keyEscape: UInt16 = 53
private let keySpace: UInt16 = 49
private let keyReturn: UInt16 = 36
private let keyKeypadEnter: UInt16 = 76
private let keyTab: UInt16 = 48
private let keyPageUp: UInt16 = 116
private let keyPageDown: UInt16 = 121
private let keyLeftShift: UInt16 = 56
private let keyRightShift: UInt16 = 60
