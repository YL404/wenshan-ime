import UIKit

/// 按宽度自动分列、纵向滚动的文字网格。全部候选和符号面板共用，
/// 各自只提供数据、每格的样式和长按菜单。
final class TextGridView: UIView {
    /// 一格的显示样式。
    struct Style {
        var font: UIFont
        /// 文字左右留白。
        var inset: CGFloat
        var accessibilityIdentifier: String
        var accessibilityValue: String?
        var accessibilityHint: String?
        /// 首选候选用强调色字、不填底。
        var isFirst: Bool = false
        var adjustsFontSizeToFitWidth: Bool = false
    }

    var onSelect: ((Int) -> Void)?
    /// 第 i 格的长按菜单，返回 nil 表示没有。
    var menuProvider: ((Int) -> UIMenu?)?
    /// 可选的快速宽度提供器（仅在 adaptsWidthToContent 为 true 时使用），
    /// 避免 layout prepare 阶段为测量宽度而构造完整 Style / 字符串。
    var widthProvider: ((Int, String) -> CGFloat)?
    /// 第 i 格的样式，默认 17 号字。
    var style: (Int, String) -> Style = { index, _ in
        Style(font: .systemFont(ofSize: 17), inset: 6, accessibilityIdentifier: "grid_\(index)")
    }

    private static let spacing: CGFloat = 6
    private static let padding: CGFloat = 8
    private static let cellHeight: CGFloat = 44
    private static let targetCellWidth: CGFloat = 64

    private struct RescuableTap {
        let index: Int
        let title: String
        let startPoint: CGPoint
        let startOffsetY: CGFloat
        let startedAt: TimeInterval
        let epoch: UInt64
        let fastDecelerating: Bool
    }

    private let minColumns: Int
    private let adaptsWidthToContent: Bool
    private let layout = AdaptiveTextGridLayout()
    private let collectionView: ResponsiveGridCollectionView
    private var items: [String] = []
    private var laidOutWidth: CGFloat = 0
    private var itemsEpoch: UInt64 = 0
    private var rescuableTap: RescuableTap?
    private var lastScrollOffsetY: CGFloat = 0
    private var lastScrollUptime: TimeInterval = 0
    private var lastScrollVelocityY: CGFloat = 0

    init(minColumns: Int, gridIdentifier: String, adaptsWidthToContent: Bool = false) {
        self.minColumns = minColumns
        self.adaptsWidthToContent = adaptsWidthToContent
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = Self.spacing
        layout.minimumLineSpacing = Self.spacing
        layout.sectionInset = UIEdgeInsets(
            top: Self.padding, left: Self.padding, bottom: Self.padding, right: Self.padding)
        layout.adaptsToContent = adaptsWidthToContent
        collectionView = ResponsiveGridCollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.delaysContentTouches = false
        collectionView.canCancelContentTouches = true
        collectionView.alwaysBounceVertical = true
        collectionView.showsVerticalScrollIndicator = true
        // 默认 edge effect 会把首末两行文字模糊掉。
        collectionView.topEdgeEffect.isHidden = true
        collectionView.bottomEdgeEffect.isHidden = true
        collectionView.register(GridCell.self, forCellWithReuseIdentifier: GridCell.reuseID)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = gridIdentifier
        collectionView.onTouchDown = { [weak self] point in
            self?.handleTouchDown(at: point)
        }
        collectionView.onTouchUp = { [weak self] point in
            self?.handleTouchUp(at: point)
        }
        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard collectionView.bounds.width > 0 else { return }
        if abs(collectionView.bounds.width - laidOutWidth) > 0.5 {
            laidOutWidth = collectionView.bounds.width
            if !adaptsWidthToContent {
                layout.itemSize = CGSize(width: cellWidth(), height: Self.cellHeight)
            }
            layout.invalidateLayout()
        }
    }

    /// 换一组内容并滚回顶部。不额外强制 layoutIfNeeded，避免与面板显隐/约束变化叠加触发两次全量布局。
    func setItems(_ items: [String]) {
        self.items = items
        itemsEpoch &+= 1
        rescuableTap = nil
        lastScrollVelocityY = 0
        lastScrollOffsetY = 0
        lastScrollUptime = 0
        collectionView.setContentOffset(.zero, animated: false)
        collectionView.reloadData()
    }

    /// 边缘兜底命中：把面板外缘几像素留白的触摸直接转给网格滚动。
    func edgeScrollTarget() -> UIView {
        collectionView
    }

    func hitTarget(for point: CGPoint, with event: UIEvent?) -> UIView? {
        let ptInCollection = convert(point, to: collectionView)
        if collectionView.bounds.contains(ptInCollection),
           let inner = collectionView.hitTest(ptInCollection, with: event) {
            return inner
        }
        return collectionView
    }

    /// 只改字号或样式时原地刷新布局，不重置滚动位置。
    func reloadStyles() {
        rescuableTap = nil
        layout.invalidateLayout()
        collectionView.reloadData()
    }

    /// 供宿主在只改样式后重画当前内容，不重置滚动位置。
    func itemsSnapshot() -> [String] { items }

    private func cellWidth() -> CGFloat {
        let width = max(0, collectionView.bounds.width - 2 * Self.padding)
        guard width > 0 else { return Self.cellHeight }
        let columns = CGFloat(max(minColumns, Int((width + Self.spacing) / (Self.targetCellWidth + Self.spacing))))
        return max(Self.cellHeight, floor((width - Self.spacing * (columns - 1)) / columns))
    }

    private func itemSize(at indexPath: IndexPath) -> CGSize {
        let minWidth = cellWidth()
        guard adaptsWidthToContent, items.indices.contains(indexPath.item) else {
            return CGSize(width: minWidth, height: Self.cellHeight)
        }
        let text = items[indexPath.item]
        let desiredWidth: CGFloat
        if let widthProvider {
            desiredWidth = widthProvider(indexPath.item, text)
        } else {
            let itemStyle = style(indexPath.item, text)
            let textWidth = (text as NSString).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: Self.cellHeight),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: itemStyle.font],
                context: nil).width
            desiredWidth = ceil(textWidth) + itemStyle.inset * 2 + 4
        }
        let maxWidth = max(minWidth, collectionView.bounds.width - 2 * Self.padding)
        return CGSize(width: min(maxWidth, max(minWidth, desiredWidth)), height: Self.cellHeight)
    }
}

extension TextGridView: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: GridCell.reuseID, for: indexPath) as! GridCell
        let text = items[indexPath.item]
        cell.configure(text: text, style: style(indexPath.item, text))
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        itemSize(at: indexPath)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        rescuableTap = nil
        guard items.indices.contains(indexPath.item) else { return }
        onSelect?(indexPath.item)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        rescuableTap = nil
        guard items.indices.contains(indexPath.item),
              let menu = menuProvider?(indexPath.item) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let now = ProcessInfo.processInfo.systemUptime
        let offsetY = scrollView.contentOffset.y
        if lastScrollUptime > 0 {
            let dt = now - lastScrollUptime
            if dt > 0.001 && dt < 0.25 {
                lastScrollVelocityY = (offsetY - lastScrollOffsetY) / dt
            }
        }
        lastScrollOffsetY = offsetY
        lastScrollUptime = now
        if let tap = rescuableTap, abs(offsetY - tap.startOffsetY) >= 8 {
            rescuableTap = nil
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard let tap = rescuableTap else { return }
        rescuableTap = nil
        guard !tap.fastDecelerating, !decelerate else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - tap.startedAt
        let offsetDelta = abs(scrollView.contentOffset.y - tap.startOffsetY)
        let pan = scrollView.panGestureRecognizer.translation(in: self)
        if tap.epoch == itemsEpoch,
           elapsed < 0.28,
           offsetDelta < 8,
           abs(pan.x) < 10,
           abs(pan.y) < 10,
           items.indices.contains(tap.index),
           items[tap.index] == tap.title {
            onSelect?(tap.index)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        rescuableTap = nil
        lastScrollVelocityY = 0
    }

    private func handleTouchDown(at point: CGPoint) {
        let fastDecelerating = collectionView.isDecelerating && abs(lastScrollVelocityY) >= 180
        guard !fastDecelerating,
              let index = itemIndex(near: point),
              items.indices.contains(index)
        else {
            rescuableTap = nil
            return
        }
        rescuableTap = RescuableTap(
            index: index,
            title: items[index],
            startPoint: point,
            startOffsetY: collectionView.contentOffset.y,
            startedAt: ProcessInfo.processInfo.systemUptime,
            epoch: itemsEpoch,
            fastDecelerating: fastDecelerating)
    }

    /// 兜底命中缝隙或微滑动抬手：仅在 didSelectItemAt 未触发且位移/滚动极小时救回。
    private func handleTouchUp(at point: CGPoint) {
        guard let tap = rescuableTap else { return }
        rescuableTap = nil
        guard !tap.fastDecelerating else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - tap.startedAt
        let offsetDelta = abs(collectionView.contentOffset.y - tap.startOffsetY)
        let dx = abs(point.x - tap.startPoint.x)
        let dy = abs(point.y - tap.startPoint.y)
        if tap.epoch == itemsEpoch,
           elapsed < 0.32,
           offsetDelta < 8,
           dx < 12,
           dy < 12,
           items.indices.contains(tap.index),
           items[tap.index] == tap.title {
            onSelect?(tap.index)
        }
    }

    private func itemIndex(near point: CGPoint) -> Int? {
        if let path = collectionView.indexPathForItem(at: point) {
            return path.item
        }
        var best: Int?
        var bestDistSq: CGFloat = 14 * 14
        for cell in collectionView.visibleCells {
            guard let path = collectionView.indexPath(for: cell) else { continue }
            let f = cell.frame
            let clampedX = min(max(point.x, f.minX), f.maxX)
            let clampedY = min(max(point.y, f.minY), f.maxY)
            let dx = point.x - clampedX
            let dy = point.y - clampedY
            let distSq = dx * dx + dy * dy
            if distSq < bestDistSq {
                bestDistSq = distSq
                best = path.item
            }
        }
        return best
    }
}

private final class ResponsiveGridCollectionView: UICollectionView {
    var onTouchDown: ((CGPoint) -> Void)?
    var onTouchUp: ((CGPoint) -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first {
            onTouchDown?(touch.location(in: self))
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let point = touches.first?.location(in: self)
        super.touchesEnded(touches, with: event)
        if let point {
            onTouchUp?(point)
        }
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}

/// 按下时即时变淡的格子（0ms 响应按下，松手快速复位）。候选条和网格的格子都继承它。
class PressableCell: UICollectionViewCell {
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            contentView.layer.removeAllAnimations()
            if isHighlighted {
                contentView.alpha = 0.55
            } else {
                UIView.animate(
                    withDuration: 0.06,
                    delay: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.contentView.alpha = 1
                }
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.layer.removeAllAnimations()
        contentView.alpha = 1
    }
}

/// TextGridView 的一格：圆角按键底色 + 居中文字。
final class GridCell: PressableCell {
    static let reuseID = "grid"

    private let label = UILabel()
    private var horizontalInset: CGFloat = 6

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = KeyboardPalette.gridCell
        contentView.layer.cornerRadius = 7
        contentView.layer.cornerCurve = .continuous
        contentView.layer.allowsGroupOpacity = false

        label.textColor = .label
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds.insetBy(dx: horizontalInset, dy: 0)
    }

    func configure(text: String, style: TextGridView.Style) {
        label.text = text
        label.font = style.font
        label.textColor = style.isFirst ? KeyboardPalette.accent : .label
        let shouldShrink = style.adjustsFontSizeToFitWidth && text.count >= 5
        label.adjustsFontSizeToFitWidth = shouldShrink
        label.minimumScaleFactor = shouldShrink ? 0.6 : 1
        if horizontalInset != style.inset {
            horizontalInset = style.inset
            setNeedsLayout()
        }
        accessibilityIdentifier = style.accessibilityIdentifier
        accessibilityLabel = text
        accessibilityValue = style.accessibilityValue
        accessibilityHint = style.accessibilityHint
        isAccessibilityElement = true
    }
}

/// 展开候选网格用的自适应流式布局：按词宽决定格子宽度，普通行适度拉齐左右边缘，按行二分查询可见项。
private final class AdaptiveTextGridLayout: UICollectionViewFlowLayout {
    var adaptsToContent = false

    private struct RowSpan {
        let minY: CGFloat
        let maxY: CGFloat
        let range: Range<Int>
    }

    private var cachedAttributes: [UICollectionViewLayoutAttributes] = []
    private var rowSpans: [RowSpan] = []
    private var cachedContentHeight: CGFloat = 0

    override func prepare() {
        super.prepare()
        cachedAttributes.removeAll(keepingCapacity: true)
        rowSpans.removeAll(keepingCapacity: true)
        cachedContentHeight = 0
        guard adaptsToContent,
              let collectionView,
              collectionView.bounds.width > 0,
              collectionView.numberOfSections > 0
        else { return }

        let itemCount = collectionView.numberOfItems(inSection: 0)
        let availableWidth = max(0, collectionView.bounds.width - sectionInset.left - sectionInset.right)
        guard itemCount > 0, availableWidth > 0 else {
            cachedContentHeight = sectionInset.top + sectionInset.bottom
            return
        }

        let delegate = collectionView.delegate as? UICollectionViewDelegateFlowLayout
        var y = sectionInset.top
        var rowItems: [(index: Int, width: CGFloat, height: CGFloat)] = []
        var rowUsedWidth: CGFloat = 0

        func flushRow(justify: Bool) {
            guard !rowItems.isEmpty else { return }
            let rowStart = cachedAttributes.count
            let rowHeight = rowItems.map(\.height).max() ?? 44
            let slack = max(0, availableWidth - rowUsedWidth)
            let shouldJustify = justify && rowItems.count >= 2 && slack <= availableWidth * 0.45
            let wholeExtra = shouldJustify ? floor(slack / CGFloat(rowItems.count)) : 0
            var remainder = shouldJustify ? slack - wholeExtra * CGFloat(rowItems.count) : 0

            var x = sectionInset.left
            for (offset, item) in rowItems.enumerated() {
                let isLastInRow = offset == rowItems.count - 1
                let width: CGFloat
                if shouldJustify && isLastInRow {
                    width = max(item.width, sectionInset.left + availableWidth - x)
                } else {
                    let extraPixel: CGFloat = remainder >= 1 ? 1 : 0
                    if extraPixel > 0 { remainder -= 1 }
                    width = item.width + wholeExtra + extraPixel
                }
                let attrs = UICollectionViewLayoutAttributes(
                    forCellWith: IndexPath(item: item.index, section: 0))
                attrs.frame = CGRect(x: x, y: y, width: width, height: rowHeight)
                cachedAttributes.append(attrs)
                x += width + minimumInteritemSpacing
            }
            rowSpans.append(RowSpan(minY: y, maxY: y + rowHeight, range: rowStart..<cachedAttributes.count))
            y += rowHeight + minimumLineSpacing
            rowItems.removeAll(keepingCapacity: true)
            rowUsedWidth = 0
        }

        for index in 0..<itemCount {
            let indexPath = IndexPath(item: index, section: 0)
            let requested = delegate?.collectionView?(
                collectionView, layout: self, sizeForItemAt: indexPath
            ) ?? CGSize(width: 64, height: 44)
            let width = min(availableWidth, requested.width)
            let nextWidth = rowItems.isEmpty ? width : rowUsedWidth + minimumInteritemSpacing + width
            if !rowItems.isEmpty && nextWidth > availableWidth + 0.5 {
                flushRow(justify: true)
            }
            rowItems.append((index, width, requested.height))
            rowUsedWidth = rowItems.count == 1 ? width : rowUsedWidth + minimumInteritemSpacing + width
        }
        flushRow(justify: false)

        cachedContentHeight = y - minimumLineSpacing + sectionInset.bottom
    }

    override var collectionViewContentSize: CGSize {
        guard adaptsToContent, let collectionView else {
            return super.collectionViewContentSize
        }
        return CGSize(width: collectionView.bounds.width, height: cachedContentHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard adaptsToContent else {
            return super.layoutAttributesForElements(in: rect)
        }
        guard !rowSpans.isEmpty else { return [] }
        // 按行二分找到第一行 maxY >= rect.minY 的行。
        var lo = 0
        var hi = rowSpans.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rowSpans[mid].maxY < rect.minY {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var visible: [UICollectionViewLayoutAttributes] = []
        var r = lo
        while r < rowSpans.count && rowSpans[r].minY <= rect.maxY {
            visible.append(contentsOf: cachedAttributes[rowSpans[r].range])
            r += 1
        }
        return visible
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard adaptsToContent else {
            return super.layoutAttributesForItem(at: indexPath)
        }
        guard cachedAttributes.indices.contains(indexPath.item) else { return nil }
        return cachedAttributes[indexPath.item]
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard adaptsToContent else {
            return super.shouldInvalidateLayout(forBoundsChange: newBounds)
        }
        guard let collectionView else { return false }
        return abs(newBounds.width - collectionView.bounds.width) > 0.5
    }
}
