import UIKit

/// 键盘尺寸。iPhone 保持紧凑档位；iPad 按屏幕高度分档，浮动/分屏单独一档。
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
        let gap: CGFloat = isPad && !isFloating ? 6 : 5
        let contentWidth = max(0, width - 12)
        let letterWidth = max(26, (contentWidth - 9 * gap) / 10)
        if isPad {
            if isFloating {
                return KeyboardMetrics(
                    totalHeight: 255,
                    candidateHeight: 40,
                    gap: gap,
                    rowGap: gap,
                    keyCornerRadius: 6,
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
                    rowGap: gap,
                    keyCornerRadius: 6,
                    keyFontSize: 27,
                    candidateFontSize: 22,
                    letterWidth: letterWidth)
            }
            let height: CGFloat = screen.height >= 1300 ? 325 : (screen.height < 1150 ? 255 : 260)
            return KeyboardMetrics(
                totalHeight: height,
                candidateHeight: 44,
                gap: gap,
                rowGap: gap,
                keyCornerRadius: 6,
                keyFontSize: 22,
                candidateFontSize: 20,
                letterWidth: letterWidth)
        }
        if landscape {
            return KeyboardMetrics(
                totalHeight: 200,
                candidateHeight: 34,
                gap: gap,
                rowGap: gap,
                keyCornerRadius: 6,
                keyFontSize: 19,
                candidateFontSize: 18,
                letterWidth: letterWidth)
        }
        return KeyboardMetrics(
            totalHeight: 260,
            candidateHeight: 40,
            gap: gap,
            rowGap: gap,
            keyCornerRadius: 6,
            keyFontSize: 23,
            candidateFontSize: 20,
            letterWidth: letterWidth)
    }
}

/// 原生皮肤：不再自己画键盘底色，让 UIInputView 的系统键盘底板透出来。
/// 系统键盘在浅色下是白键、深色下是深灰键，这里用动态色跟随。
@MainActor
enum KeyboardPalette {
    static let key = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.28, alpha: 1)
            : .white
    }
    /// 浅色下功能键比字母键略灰一档，把层级从浅灰底板上分出来。
    static let functionKey = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.28, alpha: 1)
            : UIColor(white: 0.93, alpha: 1)
    }
    static let pressed = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.42, alpha: 1)
            : UIColor(white: 0.86, alpha: 1)
    }

    /// 二级面板里每格的极淡底：浅色下给文字一个落点，深色下仍融进底板。
    static let gridCell = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.06)
            : UIColor(white: 1, alpha: 0.55)
    }

    /// 浅色下顶栏按钮的细描边，把白键帽从浅灰底板上勾出来。
    static let keyBorder = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.clear
            : UIColor(white: 0.82, alpha: 1)
    }

    static var accent: UIColor {
        UIColor { traits in
            KeyboardSettings.accentColor(traits: traits)
        }
    }
}

/// 按键上方的放大预览。只做显示，不参与触摸，按下瞬间零延迟显现。
final class KeyPreviewView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
        backgroundColor = KeyboardPalette.key
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 2)

        label.textAlignment = .center
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(
        text: String,
        keyFrame: CGRect,
        font: UIFont,
        highlighted: Bool = false,
        preferAbove: Bool = false,
        in container: UIView
    ) {
        label.text = text
        label.font = font
        label.textColor = highlighted ? KeyboardPalette.accent : .label

        let width = max(keyFrame.width, 44)
        let height = keyFrame.height + 8
        let maxX = max(4, container.bounds.width - width - 4)
        let x = min(max(4, keyFrame.midX - width / 2), maxX)
        var y = keyFrame.minY - height - 4
        if y < 4 {
            y = preferAbove ? 4 : min(keyFrame.maxY + 4, container.bounds.height - height - 4)
        }
        frame = CGRect(x: x, y: y, width: width, height: height)
        isHidden = false
    }

    func hide() {
        isHidden = true
    }
}
