import UIKit

/// 分类符号面板：盖住键区，顶栏保留。分类横排，下面按宽度分列滚动。
final class SymbolPanelView: UIView {
    var onInsert: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onCategoryChanged: (() -> Void)?

    private struct Category {
        let title: String
        let symbols: [String]
    }

    private static let categories: [Category] = [
        Category(title: "常用", symbols: [
            "，", "。", "？", "！", "、", "；", "：", "…", "—", "·",
            "“", "”", "‘", "’", "（", "）", "《", "》", "【", "】",
            "￥", "@", "#", "%", "+", "-", "=", "/", "*", "&",
        ]),
        Category(title: "中文", symbols: [
            "，", "。", "？", "！", "、", "；", "：", "…", "—", "·",
            "“", "”", "‘", "’", "～", "（", "）", "《", "》",
            "〈", "〉", "「", "」", "『", "』", "〔", "〕", "※",
            "〖", "〗", "＜", "＞", "°", "｛", "｝", "［", "］", "℃",
            "︵", "︶", "﹁", "﹂", "±", "×", "÷", "≈", "≠", "≤",
            "≥", "√", "∞", "∵", "∴", "→", "←", "↑", "↓", "★",
            "☆", "●", "○", "■", "□", "◆", "◇", "▲", "△", "〇",
        ]),
        Category(title: "英文", symbols: [
            ",", ".", "?", "!", ";", ":", "'", "\"", "(", ")",
            "[", "]", "{", "}", "/", "<", ">", "\\", "|", "-",
            "_", "+", "=", "*", "&", "^", "%", "$", "#", "@",
            "~", "`", "·", "…", "–", "—", "§", "¶", "†", "‡",
        ]),
        Category(title: "数字", symbols: [
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
            "①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩",
            "一", "二", "三", "四", "五", "六", "七", "八", "九", "十",
            "Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ", "Ⅵ", "Ⅶ", "Ⅷ", "Ⅸ", "Ⅹ",
            "½", "⅓", "¼", "‰", "′", "″", "㎡", "㎏", "㎝", "№",
        ]),
        Category(title: "网络", symbols: [
            "@", "#", "/", "\\", ":", "_", "-", "+", "=", "&",
            "?", "%", "~", "^", "*", "|", "<", ">", "$", "€",
            "http://", "https://", "www.", ".com", ".cn", ".net", ".org", ".io",
        ]),
    ]

    /// 长按符号时给出的另一个常用写法，和原符号页的替换表一致。
    static let alternates: [String: String] = [
        "。": "…", "，": "、", "？": "！", "！": "？",
        "：": "；", "；": "：", "、": "，", "…": "。",
        "-": "—", "/": "\\", "(": "[", ")": "]",
        "（": "【", "）": "】", "“": "‘", "”": "’",
        "《": "〈", "》": "〉", "@": "#", "#": "@",
        "¥": "￥", "￥": "¥",
    ]

    private let header = UIStackView()
    private let grid = TextGridView(minColumns: 5, gridIdentifier: "symbol_panel_grid")
    private static let symbolFont = UIFont.systemFont(ofSize: 20)
    private static let longSymbolFont = UIFont.systemFont(ofSize: 13)
    private var categoryButtons: [UIButton] = []
    private var closeButton: UIButton!
    private var selectedCategoryIndex = -1
    private var symbols: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)

        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "symbol_panel"
        // 不画自己的底板：和字母页/数字页一样露出 UIInputView 的系统键盘材质。
        backgroundColor = .clear

        header.axis = .horizontal
        header.spacing = 4
        header.distribution = .fillEqually
        header.translatesAutoresizingMaskIntoConstraints = false

        for (index, category) in Self.categories.enumerated() {
            let button = UIButton(type: .custom)
            button.setTitle(category.title, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            button.layer.cornerRadius = 8
            button.layer.cornerCurve = .continuous
            button.accessibilityIdentifier = "symbol_category_\(index)"
            button.addAction(UIAction { [weak self] _ in
                self?.select(index, notify: true)
            }, for: .touchDown)
            categoryButtons.append(button)
            header.addArrangedSubview(button)
        }

        let close = SymbolCloseButton(type: .custom)
        close.setImage(
            UIImage(
                systemName: "xmark",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)),
            for: .normal)
        close.tintColor = .label
        close.backgroundColor = KeyboardPalette.gridCell
        close.layer.cornerRadius = 8
        close.layer.cornerCurve = .continuous
        close.accessibilityIdentifier = "symbol_panel_close"
        close.accessibilityLabel = "关闭符号面板"
        close.addAction(UIAction { [weak self] _ in
            self?.onClose?()
        }, for: .touchDown)
        closeButton = close
        header.addArrangedSubview(close)

        grid.style = { index, text in
            TextGridView.Style(
                font: text.count > 3 ? Self.longSymbolFont : Self.symbolFont,
                inset: 4,
                accessibilityIdentifier: "symbol_\(index)",
                accessibilityHint: Self.alternates[text].map { "长按输入 \($0)" })
        }
        grid.onSelect = { [weak self] index in
            guard let self else { return }
            self.onInsert?(self.symbols[index])
        }
        grid.menuProvider = { [weak self] index in
            guard let self,
                  let alternate = Self.alternates[self.symbols[index]],
                  let onInsert = self.onInsert else { return nil }
            return UIMenu(children: [
                UIAction(title: "输入 \(alternate)") { _ in onInsert(alternate) },
            ])
        }

        addSubview(header)
        addSubview(grid)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            header.heightAnchor.constraint(equalToConstant: 36),

            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        select(0, notify: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 统一处理面板内部与外缘（左右/底部 6pt）的触摸：顶部按钮按精确命中优先、最近按钮兜底，其余转给网格。
    func hitTarget(for point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden else { return nil }
        let expanded = CGRect(
            x: -10, y: -3,
            width: bounds.width + 20, height: bounds.height + 15)
        guard expanded.contains(point) else { return nil }
        if point.y <= header.frame.maxY + 4 {
            let buttons: [UIView] = categoryButtons + (closeButton.map { [$0] } ?? [])
            if let hit = nearestHitControl(in: buttons, to: point, maxDistance: 10) {
                return hit
            }
        }
        return grid.hitTarget(for: convert(point, to: grid), with: event)
    }

    private func select(_ index: Int, notify: Bool) {
        guard Self.categories.indices.contains(index), index != selectedCategoryIndex else { return }
        selectedCategoryIndex = index
        if notify {
            onCategoryChanged?()
        }
        symbols = Self.categories[index].symbols
        for (buttonIndex, button) in categoryButtons.enumerated() {
            let active = buttonIndex == index
            button.backgroundColor = active ? KeyboardPalette.key : KeyboardPalette.gridCell
            button.setTitleColor(active ? KeyboardPalette.accent : .label, for: .normal)
        }
        grid.setItems(symbols)
    }
}

private final class SymbolCloseButton: UIButton {
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            backgroundColor = isHighlighted ? KeyboardPalette.topBarPressed : KeyboardPalette.gridCell
        }
    }
}
