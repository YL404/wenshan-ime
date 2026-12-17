import UIKit
import WenshanCore

/// 键区当前显示的一页。
enum KeyboardLayer {
    case letters
    case numbers
}

/// 按键触发的语义动作。布局只负责描述键位规格，VC 用一个 switch 处理全部动作。
enum KeyAction: Equatable {
    case type(String)
    case insert(String)
    case punctuate(String)
    case punctuateTap
    case space
    case returnKey
    /// 长按回车：非默认回车键（发送/搜索等）时插入换行。
    case newline
    case backspace
    /// 删除键长按连发：拼音缓冲一次退一个完整音节。
    case backspaceSyllable
    /// 删除键左滑（组合态）：清空当前整段未上屏编码。
    case clearPreedit
    /// 删除键左滑（非组合态）：一次删多个字符。
    case deleteBackward(Int)
    /// 空格键拖动，正数向右。
    case moveCursor(Int)
    case shift
    case toggleMode
    case toggleFullWidth
    case showNumbers
    case showLetters
    case showSymbols
    case nextInputMode
}

/// 字母键下滑输入的规格：固定字符（如数字、`@`）或随中文全/半角切换的常用标点。
struct LetterPullDownSpec: Equatable {
    let fullWidthBadge: String
    let halfWidthBadge: String
    let fullWidthPreview: String
    let halfWidthPreview: String
    let action: KeyAction

    init(fixed symbol: String) {
        self.fullWidthBadge = symbol
        self.halfWidthBadge = symbol
        self.fullWidthPreview = symbol
        self.halfWidthPreview = symbol
        self.action = .insert(symbol)
    }

    init(
        punct ascii: String,
        fullBadge: String,
        fullPreview: String? = nil,
        halfBadge: String? = nil,
        halfPreview: String? = nil
    ) {
        self.fullWidthBadge = fullBadge
        self.halfWidthBadge = halfBadge ?? ascii
        self.fullWidthPreview = fullPreview ?? fullBadge
        self.halfWidthPreview = halfPreview ?? halfBadge ?? ascii
        self.action = .punctuate(ascii)
    }

    func badge(fullWidthChinese: Bool) -> String {
        fullWidthChinese ? fullWidthBadge : halfWidthBadge
    }

    func preview(fullWidthChinese: Bool) -> String {
        fullWidthChinese ? fullWidthPreview : halfWidthPreview
    }
}

/// 单个键位的静态规格。渲染、命中和事件分发都基于它，不再为每个键建独立 UIButton。
struct KeySpec {
    enum WidthRule: Equatable {
        /// 均分当前行剩余宽度。
        case equal
        /// 固定宽度（点），窄屏下按比例缩放。
        case fixed(CGFloat)
        /// 吃掉当前行剩余的全部弹性宽度（如空格键）。
        case flexible
    }

    var title: String
    var identifier: String
    var accessibilityLabel: String
    var accessibilityHint: String? = nil
    var action: KeyAction
    var longPressAction: KeyAction? = nil
    var pullDownText: String? = nil
    var pullDownPreviewText: String? = nil
    var pullDownAction: KeyAction? = nil
    var letterPullDown: LetterPullDownSpec? = nil
    var previewText: String? = nil
    var showsPreview: Bool = true
    var isFunctionKey: Bool = false
    var systemImageName: String? = nil
    var keyLetter: UInt8? = nil
    var widthRule: WidthRule = .equal
    var fontKind: FontKind = .letter
    var multiline: Bool = false

    enum FontKind: Equatable {
        case letter
        case function
        case small
        case number
    }
}

/// 一行键位的布局定义。
struct KeyRowSpec {
    var keys: [KeySpec]
    /// 行左右内缩（如 A 行缩进半个键宽）。
    var horizontalInset: CGFloat = 0
}

/// 按当前页生成四行键位规格。
@MainActor
struct KeyLayoutBuilder {
    let metrics: KeyboardMetrics
    let showsGlobeKey: Bool

    private static let letterRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    private static let topRowPullDowns: [LetterPullDownSpec] =
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { .init(fixed: $0) }
    private static let middleRowPullDowns: [LetterPullDownSpec] = [
        .init(fixed: "@"),
        .init(fixed: "#"),
        .init(punct: "$", fullBadge: "￥"),
        .init(fixed: "%"),
        .init(fixed: "-"),
        .init(punct: "_", fullBadge: "—", fullPreview: "——"),
        .init(punct: "(", fullBadge: "（", fullPreview: "（）"),
        .init(punct: ")", fullBadge: "）"),
        .init(punct: ":", fullBadge: "："),
    ]
    private static let bottomRowPullDowns: [LetterPullDownSpec] = [
        .init(punct: "~", fullBadge: "～"),
        .init(punct: "\"", fullBadge: "“", fullPreview: "“”"),
        .init(punct: "[", fullBadge: "【", fullPreview: "【】"),
        .init(punct: ";", fullBadge: "；"),
        .init(punct: "/", fullBadge: "、"),
        .init(punct: "!", fullBadge: "！"),
        .init(punct: "?", fullBadge: "？"),
    ]

    func build(_ layer: KeyboardLayer) -> [KeyRowSpec] {
        switch layer {
        case .numbers:
            return [
                KeyRowSpec(keys: ["1", "2", "3"].map(makeNumberKey) + [makeDeleteKey()]),
                KeyRowSpec(keys: ["4", "5", "6"].map(makeNumberKey) + [makeSpaceKey(isFunction: true)]),
                KeyRowSpec(keys: ["7", "8", "9"].map(makeNumberKey) + [makeReturnKey()]),
                KeyRowSpec(keys: [
                    KeySpec(
                        title: ".",
                        identifier: "key_number_dot",
                        accessibilityLabel: "小数点",
                        action: .insert("."),
                        fontKind: .number),
                    makeNumberKey("0"),
                    KeySpec(
                        title: "符",
                        identifier: "key_symbol_panel",
                        accessibilityLabel: "符号",
                        action: .showSymbols,
                        showsPreview: false,
                        isFunctionKey: true,
                        fontKind: .function),
                    KeySpec(
                        title: "ABC",
                        identifier: "key_letters",
                        accessibilityLabel: "字母",
                        action: .showLetters,
                        showsPreview: false,
                        isFunctionKey: true,
                        fontKind: .function),
                ]),
            ]
        case .letters:
            let rows = Self.letterRows
            let topRow = rows[0].enumerated().map {
                makeLetterKey($0.element, pullDown: Self.topRowPullDowns[$0.offset])
            }
            let middleRow = rows[1].enumerated().map {
                makeLetterKey($0.element, pullDown: Self.middleRowPullDowns[$0.offset])
            }
            let sideWidth = metrics.letterWidth * 1.3
            let bottomLetters = rows[2].enumerated().map {
                makeLetterKey($0.element, pullDown: Self.bottomRowPullDowns[$0.offset])
            }
            let shiftKey = KeySpec(
                title: "",
                identifier: "key_shift",
                accessibilityLabel: "大写",
                action: .shift,
                showsPreview: false,
                isFunctionKey: true,
                systemImageName: "shift",
                widthRule: .fixed(sideWidth),
                fontKind: .letter)
            var deleteKey = makeDeleteKey()
            deleteKey.widthRule = .fixed(sideWidth)

            let unit = metrics.letterWidth
            var functionKeys: [KeySpec] = [
                KeySpec(
                    title: "123",
                    identifier: "key_symbols",
                    accessibilityLabel: "数字",
                    accessibilityHint: "长按输入符号",
                    action: .showNumbers,
                    longPressAction: .showSymbols,
                    showsPreview: false,
                    isFunctionKey: true,
                    widthRule: .fixed(max(44, unit * 1.15)),
                    fontKind: .function),
                KeySpec(
                    title: "，\n。",
                    identifier: "key_punctuation",
                    accessibilityLabel: "逗号，双击句号",
                    action: .punctuateTap,
                    longPressAction: .punctuate(","),
                    previewText: "，",
                    showsPreview: true,
                    isFunctionKey: false,
                    widthRule: .fixed(max(44, unit * 0.65)),
                    fontKind: .small,
                    multiline: true),
                makeSpaceKey(isFunction: false, widthRule: .flexible),
                KeySpec(
                    title: "中",
                    identifier: "key_mode",
                    accessibilityLabel: "中文模式，点击切换英文",
                    accessibilityHint: "下滑切换全角与半角标点",
                    action: .toggleMode,
                    pullDownText: "全",
                    pullDownPreviewText: "半角",
                    pullDownAction: .toggleFullWidth,
                    showsPreview: false,
                    isFunctionKey: false,
                    widthRule: .fixed(max(44, unit)),
                    fontKind: .function),
                makeReturnKey(widthRule: .fixed(max(44, unit * 1.15))),
            ]
            if showsGlobeKey {
                let globe = KeySpec(
                    title: "",
                    identifier: "key_globe",
                    accessibilityLabel: "切换键盘",
                    action: .nextInputMode,
                    showsPreview: false,
                    isFunctionKey: true,
                    systemImageName: "globe",
                    widthRule: .fixed(44),
                    fontKind: .letter)
                functionKeys.insert(globe, at: 1)
            }

            return [
                KeyRowSpec(keys: topRow),
                KeyRowSpec(keys: middleRow, horizontalInset: metrics.letterWidth / 2),
                KeyRowSpec(keys: [shiftKey] + bottomLetters + [deleteKey]),
                KeyRowSpec(keys: functionKeys),
            ]
        }
    }

    private func makeLetterKey(_ character: Character, pullDown: LetterPullDownSpec? = nil) -> KeySpec {
        let badge = pullDown?.badge(fullWidthChinese: true)
        let preview = pullDown?.preview(fullWidthChinese: true)
        return KeySpec(
            title: String(character),
            identifier: "key_\(character)",
            accessibilityLabel: String(character),
            accessibilityHint: preview.map { "下拉输入 \($0)" },
            action: .type(String(character)),
            pullDownText: badge,
            pullDownPreviewText: preview,
            pullDownAction: pullDown?.action,
            letterPullDown: pullDown,
            showsPreview: true,
            isFunctionKey: false,
            keyLetter: character.asciiValue,
            widthRule: .equal,
            fontKind: .letter)
    }

    private func makeNumberKey(_ digit: String) -> KeySpec {
        KeySpec(
            title: digit,
            identifier: "key_number_\(digit)",
            accessibilityLabel: "数字 \(digit)",
            action: .insert(digit),
            showsPreview: true,
            isFunctionKey: false,
            widthRule: .equal,
            fontKind: .number)
    }

    private func makeSpaceKey(
        isFunction: Bool, widthRule: KeySpec.WidthRule = .equal
    ) -> KeySpec {
        KeySpec(
            title: "空格",
            identifier: "key_space",
            accessibilityLabel: "空格",
            accessibilityHint: "长按并左右拖动移动光标",
            action: .space,
            showsPreview: false,
            isFunctionKey: isFunction,
            widthRule: widthRule,
            fontKind: .function)
    }

    private func makeReturnKey(widthRule: KeySpec.WidthRule = .equal) -> KeySpec {
        KeySpec(
            title: "换行",
            identifier: "key_return",
            accessibilityLabel: "换行",
            action: .returnKey,
            longPressAction: .newline,
            showsPreview: false,
            isFunctionKey: true,
            widthRule: widthRule,
            fontKind: .function)
    }

    private func makeDeleteKey() -> KeySpec {
        KeySpec(
            title: "",
            identifier: "key_delete",
            accessibilityLabel: "删除",
            action: .backspace,
            showsPreview: false,
            isFunctionKey: true,
            systemImageName: "delete.left",
            widthRule: .equal,
            fontKind: .letter)
    }
}
