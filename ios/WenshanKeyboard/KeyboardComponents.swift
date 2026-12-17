import UIKit

/// 键盘尺寸。iPhone 竖屏按屏幕宽度分三档（Mini/SE、Pro/标准、Max/Plus）对齐原生比例；
/// iPad 按屏幕高度分档，浮动/分屏单独一档。
struct KeyboardMetrics: Equatable {
    let totalHeight: CGFloat
    let candidateHeight: CGFloat
    let gap: CGFloat
    let rowGap: CGFloat
    let keyCornerRadius: CGFloat
    let keyFontSize: CGFloat
    let candidateFontSize: CGFloat
    let letterWidth: CGFloat

    static func make(
        screen: CGSize,
        width: CGFloat,
        isPad: Bool,
        isFloating: Bool = false
    ) -> KeyboardMetrics {
        let landscape = screen.width > screen.height
        let effectiveWidth = width > 0 ? width : screen.width
        let gap: CGFloat
        if isPad && !isFloating {
            gap = 6
        } else if landscape {
            gap = 5
        } else if effectiveWidth >= 428 {
            gap = 6
        } else if effectiveWidth >= 390 {
            gap = 5.5
        } else {
            gap = 5
        }
        let contentWidth = max(0, effectiveWidth - 12)
        let letterWidth = max(26, (contentWidth - 9 * gap) / 10)
        if isPad {
            if isFloating {
                return KeyboardMetrics(
                    totalHeight: 256,
                    candidateHeight: 40,
                    gap: gap,
                    rowGap: 8,
                    keyCornerRadius: 7,
                    keyFontSize: 24,
                    candidateFontSize: 20,
                    letterWidth: letterWidth)
            }
            if landscape {
                let height: CGFloat = max(screen.width, screen.height) >= 1300
                    ? 420
                    : (screen.height < 850 ? 342 : 348)
                return KeyboardMetrics(
                    totalHeight: height,
                    candidateHeight: 44,
                    gap: gap,
                    rowGap: 9,
                    keyCornerRadius: 7.5,
                    keyFontSize: 27,
                    candidateFontSize: 22,
                    letterWidth: letterWidth)
            }
            let height: CGFloat = screen.height >= 1300 ? 325 : (screen.height < 1150 ? 256 : 262)
            return KeyboardMetrics(
                totalHeight: height,
                candidateHeight: 44,
                gap: gap,
                rowGap: 8,
                keyCornerRadius: 7,
                keyFontSize: 22,
                candidateFontSize: 20,
                letterWidth: letterWidth)
        }
        if landscape {
            return KeyboardMetrics(
                totalHeight: 200,
                candidateHeight: 36,
                gap: gap,
                rowGap: 7,
                keyCornerRadius: 6,
                keyFontSize: 19,
                candidateFontSize: 18,
                letterWidth: letterWidth)
        }
        if effectiveWidth >= 428 {
            return KeyboardMetrics(
                totalHeight: 270,
                candidateHeight: 44,
                gap: gap,
                rowGap: 11,
                keyCornerRadius: 8,
                keyFontSize: 24,
                candidateFontSize: 20,
                letterWidth: letterWidth)
        }
        if effectiveWidth >= 390 {
            return KeyboardMetrics(
                totalHeight: 258,
                candidateHeight: 42,
                gap: gap,
                rowGap: 11,
                keyCornerRadius: 7.5,
                keyFontSize: 23,
                candidateFontSize: 20,
                letterWidth: letterWidth)
        }
        return KeyboardMetrics(
            totalHeight: 244,
            candidateHeight: 40,
            gap: gap,
            rowGap: 10,
            keyCornerRadius: 7,
            keyFontSize: 22,
            candidateFontSize: 19,
            letterWidth: letterWidth)
    }
}

/// 原生皮肤：不再自己画键盘底色，让 UIInputView 的系统键盘底板透出来。
/// 系统键盘在浅色下是白键、深色下是深灰键，这里用动态色跟随。
@MainActor
enum KeyboardPalette {
    static let key = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.30, alpha: 1)
            : .white
    }
    /// 功能键比字母键略沉一档，拉开字符区与控制区层级。
    static let functionKey = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.22, alpha: 1)
            : UIColor(white: 0.87, alpha: 0.92)
    }
    static let pressed = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.44, alpha: 1)
            : UIColor(white: 0.84, alpha: 1)
    }

    /// 键帽底部微阴影色，浅色更细腻、深色极淡，提供原生按键立体感。
    static let keyShadow = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.32)
            : UIColor.black.withAlphaComponent(0.24)
    }

    /// 顶栏按钮按下时的柔和圆角底，静默态透明融入顶栏。
    static let topBarPressed = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.14)
            : UIColor.black.withAlphaComponent(0.08)
    }

    /// 候选词之间的发丝分隔线。
    static let candidateSeparator = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.14)
            : UIColor.black.withAlphaComponent(0.10)
    }

    /// 二级面板里每格的极淡底：浅色下给文字一个落点，深色下仍融进底板。
    static let gridCell = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.08)
            : UIColor(white: 1, alpha: 0.65)
    }

    /// 键帽右上角下拉角标色：深浅模式下均保持清晰可读同时退后于主字母。
    static let keySubLabel = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.label.withAlphaComponent(0.60)
            : UIColor.secondaryLabel.withAlphaComponent(0.86)
    }

    static var accent: UIColor {
        UIColor { traits in
            KeyboardSettings.accentColor(traits: traits)
        }
    }
}

/// 二级面板统一的顶栏操作键（支持圆形图标键或胶囊文字键），自带 44×44pt 隐形触控热区扩张。
final class PanelIconButton: UIButton {
    var restingBackgroundColor: UIColor = .clear {
        didSet {
            if !isHighlighted {
                backgroundColor = restingBackgroundColor
            }
        }
    }
    var pressedBackgroundColor: UIColor = .clear
    /// 外扩触控热区，确保容器 hitTarget 派发给本按钮的点同样通过 UIControl 的 touchUpInside 判定。
    var hitOutsets = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let minDx = max(0, (44 - bounds.width) / 2)
        let minDy = max(0, (44 - bounds.height) / 2)
        let left = max(hitOutsets.left, minDx)
        let right = max(hitOutsets.right, minDx)
        let top = max(hitOutsets.top, minDy)
        let bottom = max(hitOutsets.bottom, minDy)
        let hitRect = CGRect(
            x: bounds.minX - left,
            y: bounds.minY - top,
            width: bounds.width + left + right,
            height: bounds.height + top + bottom)
        return hitRect.contains(point)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            backgroundColor = isHighlighted ? pressedBackgroundColor : restingBackgroundColor
            if !UIAccessibility.isReduceMotionEnabled {
                transform = isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
            }
        }
    }
}

/// 候选展开、符号与剪贴板二级面板共用的分段切换槽：同心圆角（外 9pt / 内 7pt），0ms touch-down 切换。
final class PanelSegmentedControl: UIView {
    struct Segment {
        let title: String
        let accessibilityIdentifier: String
    }

    var onSelect: ((Int) -> Void)?
    private(set) var selectedIndex: Int = 0
    private(set) var buttons: [UIButton] = []

    private let stack = UIStackView()
    private var accentColor: UIColor = KeyboardPalette.accent

    init(segments: [Segment]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor.tertiarySystemFill
        layer.cornerRadius = 9
        layer.cornerCurve = .continuous

        stack.axis = .horizontal
        stack.alignment = .fill
        stack.distribution = .fillEqually
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        for (index, segment) in segments.enumerated() {
            let button = UIButton(type: .custom)
            button.setTitle(segment.title, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.85
            button.layer.cornerRadius = 7
            button.layer.cornerCurve = .continuous
            button.accessibilityIdentifier = segment.accessibilityIdentifier
            button.addAction(UIAction { [weak self] _ in
                self?.select(index, notify: true)
            }, for: .touchDown)
            buttons.append(button)
            stack.addArrangedSubview(button)
        }

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            heightAnchor.constraint(equalToConstant: 32),
        ])

        updateAppearance()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: PanelSegmentedControl, _) in
            self.updateAppearance()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func select(_ index: Int, notify: Bool) {
        guard buttons.indices.contains(index) else { return }
        let changed = index != selectedIndex
        selectedIndex = index
        updateAppearance()
        if notify && changed {
            onSelect?(index)
        }
    }

    func setAccentColor(_ color: UIColor) {
        accentColor = color
        updateAppearance()
    }

    func updateAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        for (index, button) in buttons.enumerated() {
            let selected = index == selectedIndex
            button.backgroundColor = selected ? KeyboardPalette.key : .clear
            button.setTitleColor(selected ? accentColor : .secondaryLabel, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 12.5, weight: selected ? .semibold : .medium)
            button.accessibilityTraits = selected ? [.button, .selected] : [.button]
            if selected && !isDark {
                button.layer.shadowColor = UIColor.black.cgColor
                button.layer.shadowOpacity = 0.08
                button.layer.shadowRadius = 1.5
                button.layer.shadowOffset = CGSize(width: 0, height: 1)
            } else {
                button.layer.shadowOpacity = 0
            }
        }
    }
}

/// 原生连体式按键放大气泡：用贝塞尔路径将上方放大字母头与下方键帽底座平滑衔接，
/// 左右边缘键自动向内收角不裁切，按下瞬间零延迟显现。
final class KeyPreviewView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let label = UILabel()
    private var currentKeyFrame: CGRect = .zero
    private var currentCornerRadius: CGFloat = 7.5
    private var currentHeadFrame: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
        backgroundColor = .clear

        shapeLayer.shadowColor = UIColor.black.cgColor
        shapeLayer.shadowOpacity = 0.20
        shapeLayer.shadowRadius = 4
        shapeLayer.shadowOffset = CGSize(width: 0, height: 2)
        shapeLayer.actions = [
            "position": NSNull(),
            "bounds": NSNull(),
            "path": NSNull(),
            "shadowPath": NSNull(),
            "fillColor": NSNull(),
            "shadowOpacity": NSNull(),
            "hidden": NSNull(),
        ]
        layer.addSublayer(shapeLayer)

        label.textAlignment = .center
        label.textColor = .label
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.55
        addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(
        text: String,
        keyFrame: CGRect,
        cornerRadius: CGFloat,
        font: UIFont,
        highlighted: Bool = false,
        preferAbove: Bool = false,
        in container: UIView
    ) {
        label.text = text
        label.font = font
        label.textColor = highlighted ? KeyboardPalette.accent : .label

        let minHeadWidth: CGFloat = text.count > 1 ? 58 : 50
        let headWidth = max(keyFrame.width + (text.count > 1 ? 24 : 20), minHeadWidth)
        let headHeight = max(keyFrame.height + 10, 50)
        let neckHeight: CGFloat = 10
        let containerWidth = max(container.bounds.width, keyFrame.maxX + 4)

        // 边缘键自动贴边内收，防止气泡超出屏幕左右裁切。
        var headMinX = keyFrame.midX - headWidth / 2
        if keyFrame.minX < 14 {
            headMinX = max(2, keyFrame.minX)
        } else if containerWidth - keyFrame.maxX < 14 {
            headMinX = min(containerWidth - headWidth - 2, keyFrame.maxX - headWidth)
        } else {
            headMinX = min(max(2, headMinX), max(2, containerWidth - headWidth - 2))
        }

        let desiredHeadMinY = keyFrame.minY - neckHeight - headHeight
        let headMinY = max(preferAbove ? 2 : 1, desiredHeadMinY)

        let unionMinX = min(headMinX, keyFrame.minX)
        let unionMaxX = max(headMinX + headWidth, keyFrame.maxX)
        let unionMinY = min(headMinY, keyFrame.minY)
        let unionMaxY = max(headMinY + headHeight, keyFrame.maxY)
        frame = CGRect(
            x: unionMinX,
            y: unionMinY,
            width: unionMaxX - unionMinX,
            height: unionMaxY - unionMinY)

        let localKey = keyFrame.offsetBy(dx: -unionMinX, dy: -unionMinY)
        let localHead = CGRect(
            x: headMinX - unionMinX,
            y: headMinY - unionMinY,
            width: headWidth,
            height: headHeight)
        currentKeyFrame = localKey
        currentHeadFrame = localHead
        currentCornerRadius = cornerRadius

        let path = makeCalloutPath(head: localHead, stem: localKey, stemRadius: cornerRadius)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeLayer.frame = bounds
        shapeLayer.path = path.cgPath
        shapeLayer.shadowPath = path.cgPath
        refreshAppearance()
        CATransaction.commit()

        label.frame = localHead.insetBy(dx: 4, dy: 2)
        isHidden = false
    }

    func refreshAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeLayer.fillColor = KeyboardPalette.key.resolvedColor(with: traitCollection).cgColor
        shapeLayer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.34 : 0.18
        CATransaction.commit()
    }

    func hide() {
        isHidden = true
    }

    /// 绘制上方放大气泡与下方键帽底座的平滑连体轮廓。
    private func makeCalloutPath(head: CGRect, stem: CGRect, stemRadius: CGFloat) -> UIBezierPath {
        let headR: CGFloat = 11
        let stemR = min(stemRadius, stem.width / 2, stem.height / 2)
        let joinY = stem.minY
        let headBottomY = min(head.maxY, joinY)

        let path = UIBezierPath()
        // 从气泡左上圆角起点顺时针绘制。
        path.move(to: CGPoint(x: head.minX + headR, y: head.minY))
        // 顶边 + 右上圆角
        path.addLine(to: CGPoint(x: head.maxX - headR, y: head.minY))
        path.addQuadCurve(
            to: CGPoint(x: head.maxX, y: head.minY + headR),
            controlPoint: CGPoint(x: head.maxX, y: head.minY))
        // 气泡右边向下到颈部起点
        path.addLine(to: CGPoint(x: head.maxX, y: max(head.minY + headR, headBottomY - 6)))
        // 右侧颈部曲线：从气泡右缘平滑收窄到键帽右缘
        let neckMidY = (headBottomY + joinY) / 2
        path.addCurve(
            to: CGPoint(x: stem.maxX, y: joinY + 4),
            controlPoint1: CGPoint(x: head.maxX, y: neckMidY + 2),
            controlPoint2: CGPoint(x: stem.maxX, y: neckMidY - 2))
        // 键帽右边 + 右下圆角
        path.addLine(to: CGPoint(x: stem.maxX, y: stem.maxY - stemR))
        path.addQuadCurve(
            to: CGPoint(x: stem.maxX - stemR, y: stem.maxY),
            controlPoint: CGPoint(x: stem.maxX, y: stem.maxY))
        // 键帽底边 + 左下圆角
        path.addLine(to: CGPoint(x: stem.minX + stemR, y: stem.maxY))
        path.addQuadCurve(
            to: CGPoint(x: stem.minX, y: stem.maxY - stemR),
            controlPoint: CGPoint(x: stem.minX, y: stem.maxY))
        // 键帽左边向上到颈部
        path.addLine(to: CGPoint(x: stem.minX, y: joinY + 4))
        // 左侧颈部曲线：从键帽左缘平滑展开到气泡左缘
        path.addCurve(
            to: CGPoint(x: head.minX, y: max(head.minY + headR, headBottomY - 6)),
            controlPoint1: CGPoint(x: stem.minX, y: neckMidY - 2),
            controlPoint2: CGPoint(x: head.minX, y: neckMidY + 2))
        // 气泡左边 + 左上圆角
        path.addLine(to: CGPoint(x: head.minX, y: head.minY + headR))
        path.addQuadCurve(
            to: CGPoint(x: head.minX + headR, y: head.minY),
            controlPoint: CGPoint(x: head.minX, y: head.minY))
        path.close()
        return path
    }
}

/// 候选词宽度快速测量器：纯常见汉字按等宽字符 O(1) 计算（仅测一次字宽），
/// 英文/混排/生僻字走有界字典缓存，消除每次按键与展开候选时的重复 CoreText 测量开销。
@MainActor
final class TextWidthMeasurer {
    private struct CacheKey: Hashable {
        let text: String
        let bold: Bool
    }

    private(set) var regularFont: UIFont
    private(set) var boldFont: UIFont
    private var regularCJKWidth: CGFloat = 0
    private var boldCJKWidth: CGFloat = 0
    private var cache: [CacheKey: CGFloat] = [:]

    init(font: UIFont) {
        self.regularFont = font
        self.boldFont = .systemFont(ofSize: font.pointSize, weight: .semibold)
        recomputeMetrics()
    }

    func updateFont(_ font: UIFont) {
        guard font != regularFont else { return }
        regularFont = font
        boldFont = .systemFont(ofSize: font.pointSize, weight: .semibold)
        recomputeMetrics()
    }

    func textWidth(for text: String, bold: Bool) -> CGFloat {
        if let count = pureCommonCJKCount(text) {
            let unit = bold ? boldCJKWidth : regularCJKWidth
            return ceil(unit * CGFloat(count))
        }
        let key = CacheKey(text: text, bold: bold)
        if let cached = cache[key] {
            return cached
        }
        let targetFont = bold ? boldFont : regularFont
        let measured = ceil((text as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 44),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: targetFont],
            context: nil).width)
        if cache.count >= 512 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = measured
        return measured
    }

    private func recomputeMetrics() {
        cache.removeAll(keepingCapacity: true)
        regularCJKWidth = ("汉" as NSString).size(withAttributes: [.font: regularFont]).width
        boldCJKWidth = ("汉" as NSString).size(withAttributes: [.font: boldFont]).width
    }

    private func pureCommonCJKCount(_ text: String) -> Int? {
        var count = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            guard v >= 0x4E00 && v <= 0x9FFF else { return nil }
            count += 1
        }
        return count > 0 ? count : nil
    }
}

extension UIView {
    /// 优先精确命中控件可视矩形，否则在 maxDistance 内归属到最近控件，消除按钮缝隙死区且不跨界互抢。
    /// 当 requirePointInside 为 true 时，仅接受控件自身 point(inside:with:) 命中的候选，
    /// 保证 hitTarget 与 UIControl 的 .touchUpInside 判定区域严格一致。
    func nearestHitControl(
        in controls: [UIView],
        to point: CGPoint,
        with event: UIEvent? = nil,
        maxDistance: CGFloat,
        requirePointInside: Bool = false
    ) -> UIView? {
        var best: UIView?
        var bestDistSq = maxDistance * maxDistance
        for control in controls where !control.isHidden && control.isUserInteractionEnabled {
            let rect = control.convert(control.bounds, to: self)
            if rect.contains(point) {
                return control
            }
            if requirePointInside {
                let localPoint = convert(point, to: control)
                guard control.point(inside: localPoint, with: event) else { continue }
            }
            let clampedX = min(max(point.x, rect.minX), rect.maxX)
            let clampedY = min(max(point.y, rect.minY), rect.maxY)
            let dx = point.x - clampedX
            let dy = point.y - clampedY
            let distSq = dx * dx + dy * dy
            if distSq <= bestDistSq {
                bestDistSq = distSq
                best = control
            }
        }
        return best
    }
}
