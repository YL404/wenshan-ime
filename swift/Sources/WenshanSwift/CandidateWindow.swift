import AppKit
import WenshanCore

/// 候选条本体视图：真实候选窗与外观设置预览共用同一份 NSGlassEffectView、
/// 强调色玻璃块、字体与排版逻辑，确保预览与实际输入效果一致。
@MainActor
final class CandidateStripView: NSView {
    private struct Chip {
        let label: NSTextField
        let text: NSTextField
    }

    private struct RenderState {
        let items: [(label: String, text: String)]
        let selected: Int
        let isHUD: Bool
        let hasPrev: Bool
        let hasNext: Bool
    }

    private let glass: NSGlassEffectView
    private let content: NSView
    private let selectionGlass: NSGlassEffectView
    private let prevHint: NSImageView
    private let moreHint: NSImageView
    private var chips: [Chip] = []
    private var lastState: RenderState?
    private var measuredSize = NSSize(width: 10, height: 10)

    private let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)

    private let candPadX = 6.0  // 色块内左右留白
    private let hudPadX = 10.0  // 模式提示内左右留白
    private let candPadY = 3.5  // 色块内上下留白
    private let candGap = 2.0  // 候选之间的间隔
    private let candOuter = 6.0  // 面板四周留白
    private let chipRadius = 6.0  // 候选色块圆角
    /// 面板圆角取色块圆角加四周留白，内外圆角同心，液态玻璃的边缘才和色块平行。
    private var candRadius: Double { chipRadius + candOuter }
    private let candLabelSlot = 10.0  // 序号固定槽位
    private let candLabelGap = 3.0  // 序号与候选之间的间隔
    private let navGap = 4.0  // 翻页箭头与候选色块间隔
    private let maxChips = 9

    /// 深色文字基底不加阴影；浅色文字在玻璃/强调色上只加极轻的轮廓阴影。
    private let lightTextShadow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.30)
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.shadowBlurRadius = 1.5
        return shadow
    }()

    override var intrinsicContentSize: NSSize {
        measuredSize
    }

    override init(frame frameRect: NSRect) {
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: frameRect.size))
        let content = NSView(frame: NSRect(origin: .zero, size: frameRect.size))
        let selection = NSGlassEffectView(frame: .zero)
        // .regular 会把 tint 洗成灰色，只有 .clear 能真正带出强调色。
        selection.style = .clear
        selection.cornerRadius = chipRadius
        selection.isHidden = true

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        let prev = NSImageView(frame: .zero)
        prev.image = NSImage(
            systemSymbolName: "chevron.left", accessibilityDescription: "还有上一页")
        prev.symbolConfiguration = symbolConfig
        let hint = NSImageView(frame: .zero)
        hint.image = NSImage(
            systemSymbolName: "chevron.right", accessibilityDescription: "还有下一页")
        hint.symbolConfiguration = symbolConfig

        self.glass = glass
        self.content = content
        self.selectionGlass = selection
        self.prevHint = prev
        self.moreHint = hint

        super.init(frame: frameRect)

        glass.style = .clear
        glass.cornerRadius = candRadius
        glass.contentView = content
        // 禁止 autoresizingMask：frame 由 apply()/layout() 按实测内容尺寸显式管理，
        // 避免父视图首次从 .zero 撑开到 intrinsicContentSize 时尺寸增量被叠加成两倍。
        glass.autoresizingMask = []
        addSubview(glass)

        // 选中玻璃放在所有文字下面，随选中的候选移动；未选中时不显示。
        content.addSubview(selection)

        prev.isHidden = true
        content.addSubview(prev)

        let initialFont = AppearanceSettings.shared.regularFont
        for _ in 0..<maxChips {
            // 序号、候选两个文字视图的尺寸都等于实测文字大小，这样才能真正居中。
            let label = makeField(font: labelFont, alignment: .center)
            label.isHidden = true
            content.addSubview(label)

            let text = makeField(font: initialFont, alignment: .left)
            text.isHidden = true
            content.addSubview(text)

            chips.append(Chip(label: label, text: text))
        }

        // 翻页箭头是独立图标视图，放在候选条两端，不占候选槽。
        hint.isHidden = true
        content.addSubview(hint)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let rect = NSRect(origin: .zero, size: measuredSize)
        if glass.frame != rect {
            glass.frame = rect
        }
        if content.frame != rect {
            content.frame = rect
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let state = lastState else { return }
        _ = apply(
            items: state.items,
            selected: state.selected,
            isHUD: state.isHUD,
            hasPrev: state.hasPrev,
            hasNext: state.hasNext)
    }

    @discardableResult
    func apply(
        items: [(label: String, text: String)],
        selected: Int,
        isHUD: Bool,
        hasPrev: Bool,
        hasNext: Bool
    ) -> NSSize {
        lastState = RenderState(
            items: items,
            selected: selected,
            isHUD: isHUD,
            hasPrev: hasPrev,
            hasNext: hasNext)
        var size = measuredSize
        effectiveAppearance.performAsCurrentDrawingAppearance {
            size = layoutInCurrentAppearance(
                items: items,
                selected: selected,
                isHUD: isHUD,
                hasPrev: hasPrev,
                hasNext: hasNext)
        }
        let sizeChanged = measuredSize != size
        measuredSize = size
        glass.frame = NSRect(origin: .zero, size: size)
        content.frame = NSRect(origin: .zero, size: size)
        if sizeChanged {
            invalidateIntrinsicContentSize()
        }
        return size
    }

    private func layoutInCurrentAppearance(
        items: [(label: String, text: String)],
        selected: Int,
        isHUD: Bool,
        hasPrev: Bool,
        hasNext: Bool
    ) -> NSSize {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let settings = AppearanceSettings.shared
        let palette = settings.palette(isDark: isDark)
        let regularFont = settings.regularFont
        let selectedFont = settings.selectedFont

        glass.style = palette.panelGlassStyle
        glass.tintColor = palette.panelTintColor

        let normalTextColor = palette.normalTextColor
        let normalLabelColor = palette.normalLabelColor
        let normalShadow: NSShadow? = palette.normalTextShadow ? lightTextShadow : nil
        let selectedShadow: NSShadow? = palette.selectedTextShadow ? lightTextShadow : nil
        let navTintColor = normalLabelColor

        prevHint.contentTintColor = navTintColor
        moreHint.contentTintColor = navTintColor

        var x = candOuter
        var maxH = 0.0
        selectionGlass.isHidden = true

        // 左侧「还有上一页」箭头。
        let prevSize = prevHint.intrinsicContentSize
        let showPrev = hasPrev && prevSize.width > 0 && prevSize.height > 0
        if showPrev {
            prevHint.isHidden = false
            x += ceil(prevSize.width) + navGap
        } else {
            prevHint.isHidden = true
        }

        let padX = isHUD ? hudPadX : candPadX
        for i in 0..<maxChips {
            let chip = chips[i]
            guard i < items.count else {
                chip.label.isHidden = true
                chip.text.isHidden = true
                continue
            }
            chip.text.isHidden = false

            let item = items[i]
            let isSelected = i == selected
            let hasLabel = !item.label.isEmpty
            chip.label.isHidden = !hasLabel

            let textFont = (isHUD || isSelected) ? selectedFont : regularFont
            let textColor = isSelected ? palette.selectedTextColor : normalTextColor
            let textShadow: NSShadow? = isSelected ? selectedShadow : normalShadow

            setText(chip.text, item.text, font: textFont, color: textColor, shadow: textShadow)
            var size = (item.text as NSString).size(withAttributes: [.font: textFont])
            if !(size.width > 0) || !(size.height > 0) {
                // 量不出来就退回按字数估，绝不把 NaN 传给 setFrame。
                size = NSSize(width: Double(item.text.count) * 14 * 0.9, height: 14 * 1.3)
            }

            // 序号单独量高度，然后在固定槽位里垂直居中；槽宽不随数字变化。
            var labelHeight = 10.5 * 1.3
            if hasLabel {
                let labelColor = isSelected ? palette.selectedLabelColor : normalLabelColor
                setText(chip.label, item.label, font: labelFont, color: labelColor, shadow: textShadow)
                let ls = (item.label as NSString).size(withAttributes: [.font: labelFont])
                if ls.height > 0 { labelHeight = ceil(ls.height) }
            }

            // 色块 = 序号槽 + 间距 + 正文 + 两侧内边距；两个文字视图的尺寸
            // 都是实测大小，放在色块内计算好的位置上。
            let tw = ceil(size.width) + 2
            let th = ceil(size.height)
            let innerH = max(th, labelHeight)
            var w = tw + 2 * padX
            if hasLabel { w += candLabelSlot + candLabelGap }
            let h = innerH + 2 * candPadY
            let xr = x.rounded()
            var textX = xr + padX
            let chipFrame = NSRect(x: xr, y: candOuter, width: w, height: h)
            if isSelected {
                selectionGlass.frame = chipFrame
                selectionGlass.tintColor = palette.selectionTintColor
                selectionGlass.isHidden = false
            }
            if hasLabel {
                chip.label.frame = NSRect(
                    x: textX,
                    y: candOuter + candPadY + (innerH - labelHeight) / 2,
                    width: candLabelSlot,
                    height: labelHeight)
                textX += candLabelSlot + candLabelGap
            }
            chip.text.frame = NSRect(
                x: textX,
                y: candOuter + candPadY + (innerH - th) / 2,
                width: tw,
                height: th)
            x += w + candGap
            maxH = max(maxH, h)
        }

        if showPrev {
            let pw = ceil(prevSize.width)
            let ph = ceil(prevSize.height)
            prevHint.frame = NSRect(
                x: candOuter, y: candOuter + ((maxH - ph) / 2).rounded(), width: pw, height: ph)
        }

        // 「还有下一页」箭头单独一个视图，接在最后一个候选右侧。
        let hintSize = moreHint.intrinsicContentSize
        if hasNext, hintSize.width > 0, hintSize.height > 0 {
            moreHint.isHidden = false
            let hw = ceil(hintSize.width)
            let hh = ceil(hintSize.height)
            let hx = (x - candGap + navGap).rounded()
            moreHint.frame = NSRect(
                x: hx, y: candOuter + ((maxH - hh) / 2).rounded(), width: hw, height: hh)
            x = hx + hw + candGap
        } else {
            moreHint.isHidden = true
        }

        let width = x - candGap + candOuter
        let height = maxH + 2 * candOuter
        return NSSize(width: width, height: height)
    }

    /// 用属性文本设置文字；颜色、字体和阴影都走这一处，不会在切选中态或外观时漏掉。
    private func setText(
        _ field: NSTextField,
        _ string: String,
        font: NSFont,
        color: NSColor,
        shadow: NSShadow?
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = field.alignment
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        if let shadow {
            attrs[.shadow] = shadow
        }
        field.attributedStringValue = NSAttributedString(string: string, attributes: attrs)
    }
}

/// 候选窗是一个「永远不会成为焦点」的浮动面板：NSPanel 带
/// .nonactivatingPanel，所以点它不会抢走当前 App 的焦点。
/// 同一个面板也用来显示模式提示（中文/英文/全角/半角）。
@MainActor
final class CandidateWindow {
    private let panel: NSPanel
    private let stripView: CandidateStripView
    private var shown = false
    private var isHUD = false

    init() {
        let initialRect = NSRect(x: 0, y: 0, width: 10, height: 10)
        let panel = NSPanel(
            contentRect: initialRect,
            styleMask: [.nonactivatingPanel],
            backing: .buffered,
            defer: false)
        let stripView = CandidateStripView(frame: initialRect)

        self.panel = panel
        self.stripView = stripView

        panel.level = .popUpMenu
        panel.isOpaque = false
        // 玻璃自己画边缘高光和投影，窗口阴影再叠一层会发灰。
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // 窗口默认背景接近白色，会从玻璃的圆角缺口露出来，必须设成透明。
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = stripView
    }

    /// 显示候选列表，第 1 个填高亮色。hasPrev / hasNext 为真时在两端画翻页箭头。
    func show(_ cands: [Candidate], caret: NSRect, hasPrev: Bool = false, hasNext: Bool) {
        isHUD = false
        let items = cands.enumerated().map { (label: "\($0.offset + 1)", text: $0.element.text) }
        present(items: items, selected: 0, caret: caret, hasPrev: hasPrev, hasNext: hasNext)
    }

    /// 显示一小段模式提示。
    func showText(_ text: String, caret: NSRect) {
        isHUD = true
        present(items: [(label: "", text: text)], selected: -1, caret: caret, hasPrev: false, hasNext: false)
    }

    func hide() {
        guard shown else { return }
        panel.orderOut(nil)
        shown = false
        isHUD = false
    }

    /// 只收模式提示；候选列表正显示时不动它。
    func hideHUD() {
        if isHUD { hide() }
    }

    private func present(
        items: [(label: String, text: String)],
        selected: Int,
        caret: NSRect,
        hasPrev: Bool,
        hasNext: Bool
    ) {
        let size = stripView.apply(
            items: items,
            selected: selected,
            isHUD: isHUD,
            hasPrev: hasPrev,
            hasNext: hasNext)
        panel.setContentSize(size)

        // 光标下方放不下就翻到上方。「放不下」按光标所在屏幕的可用区域算：
        // Dock 在底部或副屏不从 0 开始时，和 0 比会判成放得下，再被下面的
        // 边界修正推回来盖住正在输入的那一行。
        let screen = screenFrame(for: caret)
        var top = caret.minY - 4
        if top - size.height < (screen?.minY ?? 0) {
            top = caret.minY + caret.height + size.height + 4
        }
        // 贴着屏幕边缘时收回来，别让候选条跑到屏幕外面。
        var point = NSPoint(x: caret.minX, y: top)
        if let screen {
            if point.x + size.width > screen.maxX { point.x = screen.maxX - size.width }
            if point.x < screen.minX { point.x = screen.minX }
            if point.y > screen.maxY { point.y = screen.maxY }
            if point.y - size.height < screen.minY { point.y = screen.minY + size.height }
        }
        panel.setFrameTopLeftPoint(point)
        if !shown {
            panel.orderFrontRegardless()
            shown = true
        }
    }

    /// 返回包含光标所在屏幕的可用区域（已扣掉菜单栏和 Dock）。
    /// 不能直接用 mainScreen：多屏时它可能是另一块屏。
    private func screenFrame(for caret: NSRect) -> NSRect? {
        let origin = NSPoint(x: caret.minX, y: caret.minY)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(origin) }) {
            return screen.visibleFrame
        }
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret) }) {
            return screen.visibleFrame
        }
        return NSScreen.screens.min(by: {
            distanceSquared(origin, to: $0.frame) < distanceSquared(origin, to: $1.frame)
        })?.visibleFrame
    }

    private func distanceSquared(_ p: NSPoint, to rect: NSRect) -> Double {
        let dx = max(rect.minX - p.x, 0, p.x - rect.maxX)
        let dy = max(rect.minY - p.y, 0, p.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

@MainActor
private func makeField(font: NSFont, alignment: NSTextAlignment) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = font
    field.alignment = alignment
    field.isBezeled = false
    field.drawsBackground = false
    field.isEditable = false
    field.isSelectable = false
    field.usesSingleLineMode = true
    field.lineBreakMode = .byClipping
    return field
}
