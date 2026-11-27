import UIKit

/// 顶栏按钮：静默态透明融入系统顶栏，按下时显出柔和圆角底，保持 44×36 舒适热区。
@MainActor
private func configureToolbarButton(
    _ button: UIButton, image: UIImage?, title: String?, action: @escaping () -> Void
) {
    var config = UIButton.Configuration.plain()
    config.image = image
    config.title = title
    config.baseForegroundColor = .label
    config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var out = incoming
        out.font = .systemFont(ofSize: 15, weight: .medium)
        return out
    }
    config.imagePadding = 0
    button.configuration = config
    button.configurationUpdateHandler = { button in
        button.backgroundColor = button.isHighlighted
            ? KeyboardPalette.topBarPressed
            : .clear
    }
    button.backgroundColor = .clear
    button.layer.cornerRadius = 8
    button.layer.cornerCurve = .continuous
    button.translatesAutoresizingMaskIntoConstraints = false
    button.addAction(UIAction { _ in action() }, for: .touchUpInside)
}

@MainActor
private func toolbarIcon(_ name: String, pointSize: CGFloat = 16) -> UIImage? {
    UIImage(
        systemName: name,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium))
}

/// 顶栏右端的「收起键盘」按钮，空闲工具栏和候选条各一个。
@MainActor
private func configureDismissButton(_ button: UIButton, action: @escaping () -> Void) {
    configureToolbarButton(button, image: toolbarIcon("chevron.down"), title: nil, action: action)
    button.accessibilityLabel = "收起键盘"
}

/// 空闲时占住顶栏：左侧品牌和状态，右侧全半角与收起。
/// 输入开始后同一块位置换成 CandidateBar，高度不变，按键不跳。
final class ToolbarBar: UIView {
    var onToggleFullWidth: (() -> Void)?
    var onDismiss: (() -> Void)?

    private let brandLabel = UILabel()
    private let statusLabel = UILabel()
    private let fullWidthButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "toolbar_bar"

        brandLabel.text = "文山"
        brandLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        brandLabel.textColor = .label
        brandLabel.translatesAutoresizingMaskIntoConstraints = false
        brandLabel.accessibilityIdentifier = "toolbar_brand"
        brandLabel.accessibilityLabel = "文山输入法"

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .label
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.8
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.accessibilityIdentifier = "toolbar_status"
        statusLabel.isHidden = true

        configureToolbarButton(fullWidthButton, image: nil, title: "全") { [weak self] in
            self?.onToggleFullWidth?()
        }
        fullWidthButton.accessibilityIdentifier = "key_full_width"

        dismissButton.accessibilityIdentifier = "toolbar_dismiss"
        configureDismissButton(dismissButton) { [weak self] in self?.onDismiss?() }

        addSubview(brandLabel)
        addSubview(statusLabel)
        addSubview(fullWidthButton)
        addSubview(dismissButton)

        NSLayoutConstraint.activate([
            brandLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            brandLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            dismissButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            dismissButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: 44),
            dismissButton.heightAnchor.constraint(equalToConstant: 36),

            fullWidthButton.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -6),
            fullWidthButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            fullWidthButton.widthAnchor.constraint(equalToConstant: 44),
            fullWidthButton.heightAnchor.constraint(equalToConstant: 36),

            statusLabel.leadingAnchor.constraint(equalTo: brandLabel.trailingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: fullWidthButton.leadingAnchor, constant: -8),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setStatus(_ text: String?, isError: Bool = false, hint: String? = nil) {
        statusLabel.text = text
        statusLabel.textColor = isError ? .systemRed : .label
        statusLabel.accessibilityHint = hint
        statusLabel.isHidden = text == nil
    }

    func setFullWidth(_ fullWidth: Bool) {
        var config = fullWidthButton.configuration
        config?.title = fullWidth ? "全" : "半"
        fullWidthButton.configuration = config
        fullWidthButton.accessibilityLabel = fullWidth
            ? "全角标点，点击切换半角"
            : "半角标点，点击切换全角"
    }

    func setFullWidthEnabled(_ enabled: Bool) {
        fullWidthButton.isEnabled = enabled
        fullWidthButton.alpha = enabled ? 1 : 0.4
    }
}

/// 输入中的顶栏：当前页候选词块、展开全部候选、收起键盘。
final class CandidateBar: UIView {
    var onSelect: ((Int) -> Void)?
    var onSelectChar: ((Int, Bool) -> Void)?
    var onManage: ((Int, Bool) -> Void)?
    var onLoadMore: ((Int) -> (items: [String], hasMore: Bool))?
    var onExpand: (() -> Void)?
    var onDismiss: (() -> Void)?

    private struct RescuableTap {
        let index: Int
        let title: String
        let startOffsetX: CGFloat
        let startedAt: TimeInterval
        let epoch: UInt64
    }

    private let collectionView: CandidateCollectionView
    private let layout = UICollectionViewFlowLayout()
    private let expandButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)
    private let emptyLabel = UILabel()
    private var baseCandidates: [String] = []
    private var baseHasMore = false
    private var candidates: [String] = []
    private var cachedWidths: [CGFloat] = []
    private var hasMoreCandidates = false
    private var isLoadingMore = false
    private var laidOutSize: CGSize = .zero
    private var candidateEpoch: UInt64 = 0
    private var rescuableTap: RescuableTap?
    var font = UIFont.systemFont(ofSize: 20)

    override init(frame: CGRect) {
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 2
        layout.sectionInset = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        collectionView = CandidateCollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)

        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "candidate_bar"

        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.delaysContentTouches = false
        collectionView.canCancelContentTouches = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = true
        collectionView.alwaysBounceVertical = false
        collectionView.contentInset = .zero
        // 候选条只有一行高，默认 edge effect 会盖住整行候选文字。
        collectionView.topEdgeEffect.isHidden = true
        collectionView.bottomEdgeEffect.isHidden = true
        collectionView.leftEdgeEffect.isHidden = true
        collectionView.rightEdgeEffect.isHidden = true
        collectionView.register(CandidateCell.self, forCellWithReuseIdentifier: CandidateCell.reuseID)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "candidates"
        collectionView.onTouchDown = { [weak self] point in
            self?.handleCandidateTouchDown(at: point)
        }

        emptyLabel.text = "无候选"
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.accessibilityIdentifier = "candidate_empty"
        emptyLabel.isHidden = true

        configureToolbarButton(
            expandButton, image: toolbarIcon("square.grid.2x2"), title: nil
        ) { [weak self] in
            self?.onExpand?()
        }
        expandButton.accessibilityIdentifier = "candidate_expand"
        expandButton.accessibilityLabel = "展开全部候选"

        dismissButton.accessibilityIdentifier = "key_dismiss"
        configureDismissButton(dismissButton) { [weak self] in self?.onDismiss?() }

        addSubview(collectionView)
        addSubview(emptyLabel)
        addSubview(expandButton)
        addSubview(dismissButton)

        NSLayoutConstraint.activate([
            dismissButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            dismissButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: 44),
            dismissButton.heightAnchor.constraint(equalToConstant: 36),

            expandButton.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -6),
            expandButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            expandButton.widthAnchor.constraint(equalToConstant: 44),
            expandButton.heightAnchor.constraint(equalToConstant: 36),

            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: expandButton.leadingAnchor, constant: -6),
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: expandButton.leadingAnchor, constant: -8),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = collectionView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        if abs(size.width - laidOutSize.width) > 0.5 || abs(size.height - laidOutSize.height) > 0.5 {
            laidOutSize = size
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
        }
        loadMoreIfNeeded()
    }

    func setCandidates(_ candidates: [String], hasMore: Bool = false, force: Bool = false) {
        let changed = force || candidates != baseCandidates || hasMore != baseHasMore
        baseCandidates = candidates
        baseHasMore = hasMore
        collectionView.isHidden = candidates.isEmpty
        emptyLabel.isHidden = !candidates.isEmpty
        expandButton.isEnabled = !candidates.isEmpty
        expandButton.alpha = candidates.isEmpty ? 0.4 : 1
        guard changed else { return }
        candidateEpoch &+= 1
        rescuableTap = nil
        self.candidates = candidates
        hasMoreCandidates = hasMore
        cachedWidths = candidates.enumerated().map { measureWidth(for: $0.element, isFirst: $0.offset == 0) }
        collectionView.reloadData()
        layout.invalidateLayout()
        if !candidates.isEmpty {
            collectionView.setContentOffset(.zero, animated: false)
        }
        loadMoreIfNeeded()
    }

    func setCandidateFont(_ font: UIFont) {
        guard font != self.font else { return }
        self.font = font
        cachedWidths = candidates.enumerated().map { measureWidth(for: $0.element, isFirst: $0.offset == 0) }
        collectionView.reloadData()
        collectionView.collectionViewLayout.invalidateLayout()
    }

    func setExpanded(_ expanded: Bool) {
        let name = expanded ? "xmark" : "square.grid.2x2"
        var config = expandButton.configuration
        config?.image = toolbarIcon(name)
        expandButton.configuration = config
        expandButton.accessibilityLabel = expanded ? "收起全部候选" : "展开全部候选"
    }

    func candidate(at index: Int) -> String? {
        candidates.indices.contains(index) ? candidates[index] : nil
    }

    /// 顶栏外缘（上方/左侧几像素留白）的拖动转发给候选条本身，避免边缘滑不动或误触选词。
    func edgeScrollTarget(for point: CGPoint) -> UIView? {
        guard !isHidden, !collectionView.isHidden, collectionView.bounds.width > 0 else { return nil }
        let maxX = collectionView.frame.maxX + 4
        guard point.x >= -10, point.x <= maxX,
              point.y >= -10, point.y <= bounds.height + 4,
              !expandButton.frame.insetBy(dx: -2, dy: -4).contains(point),
              !dismissButton.frame.contains(point)
        else { return nil }
        return collectionView
    }

    private func measureWidth(for text: String, isFirst: Bool) -> CGFloat {
        let targetFont = isFirst
            ? UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
            : font
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 44),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: targetFont],
            context: nil)
        return max(44, ceil(rect.width) + 26)
    }

    private func loadMoreIfNeeded() {
        guard hasMoreCandidates,
              !isLoadingMore,
              !candidates.isEmpty,
              collectionView.bounds.width > 0,
              let onLoadMore
        else { return }

        let visibleRight = collectionView.contentOffset.x + collectionView.bounds.width
        let cachedTotal = cachedWidths.reduce(0, +)
            + CGFloat(max(0, cachedWidths.count - 1)) * layout.minimumLineSpacing
            + layout.sectionInset.left + layout.sectionInset.right
        var contentWidth = max(cachedTotal, collectionView.collectionViewLayout.collectionViewContentSize.width)
        guard visibleRight >= contentWidth - 180 else { return }

        isLoadingMore = true
        defer { isLoadingMore = false }

        let start = candidates.count
        for _ in 0..<4 {
            guard hasMoreCandidates, visibleRight >= contentWidth - 180 else { break }
            let batch = onLoadMore(candidates.count)
            hasMoreCandidates = batch.hasMore
            guard batch.items.count > candidates.count else { break }
            let appended = Array(batch.items[candidates.count...])
            let widths = appended.map { measureWidth(for: $0, isFirst: false) }
            candidates.append(contentsOf: appended)
            cachedWidths.append(contentsOf: widths)
            contentWidth += widths.reduce(0, +) + CGFloat(widths.count) * layout.minimumLineSpacing
        }
        guard candidates.count > start else { return }
        let indexPaths = (start..<candidates.count).map { IndexPath(item: $0, section: 0) }
        UIView.performWithoutAnimation {
            collectionView.insertItems(at: indexPaths)
        }
    }
}

extension CandidateBar: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        candidates.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: CandidateCell.reuseID, for: indexPath) as! CandidateCell
        cell.configure(
            text: candidates[indexPath.item],
            index: indexPath.item,
            font: font,
            isFirst: indexPath.item == 0,
            showsTrailingSeparator: indexPath.item > 0 && indexPath.item + 1 < candidates.count)
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let width = cachedWidths.indices.contains(indexPath.item)
            ? cachedWidths[indexPath.item]
            : measureWidth(for: candidates[indexPath.item], isFirst: indexPath.item == 0)
        let height = collectionView.bounds.height > 0 ? floor(collectionView.bounds.height) : 36
        return CGSize(width: width, height: max(30, height))
    }

    private func handleCandidateTouchDown(at point: CGPoint) {
        if collectionView.isDecelerating {
            collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        }
        guard let index = candidateIndex(near: point),
              candidates.indices.contains(index)
        else {
            rescuableTap = nil
            return
        }
        rescuableTap = RescuableTap(
            index: index,
            title: candidates[index],
            startOffsetX: collectionView.contentOffset.x,
            startedAt: ProcessInfo.processInfo.systemUptime,
            epoch: candidateEpoch)
    }

    private func candidateIndex(near point: CGPoint) -> Int? {
        if let path = collectionView.indexPathForItem(at: point) {
            return path.item
        }
        var best: Int?
        var bestDx: CGFloat = 10
        for cell in collectionView.visibleCells {
            guard let path = collectionView.indexPath(for: cell) else { continue }
            let dx: CGFloat
            if point.x < cell.frame.minX {
                dx = cell.frame.minX - point.x
            } else if point.x > cell.frame.maxX {
                dx = point.x - cell.frame.maxX
            } else {
                dx = 0
            }
            if dx < bestDx {
                bestDx = dx
                best = path.item
            }
        }
        return best
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        loadMoreIfNeeded()
        if let tap = rescuableTap, abs(scrollView.contentOffset.x - tap.startOffsetX) >= 12 {
            rescuableTap = nil
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard let tap = rescuableTap else { return }
        rescuableTap = nil
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - tap.startedAt
        let offsetDelta = abs(scrollView.contentOffset.x - tap.startOffsetX)
        let panTransX = abs(scrollView.panGestureRecognizer.translation(in: self).x)
        let panVelX = abs(scrollView.panGestureRecognizer.velocity(in: self).x)
        if tap.epoch == candidateEpoch,
           elapsed < 0.28,
           offsetDelta < 12,
           panTransX < 14,
           (!decelerate || panVelX < 160),
           candidates.indices.contains(tap.index),
           candidates[tap.index] == tap.title {
            if decelerate {
                scrollView.setContentOffset(CGPoint(x: tap.startOffsetX, y: 0), animated: false)
            }
            onSelect?(tap.index)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        rescuableTap = nil
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        rescuableTap = nil
        onSelect?(indexPath.item)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard candidates.indices.contains(indexPath.item) else { return nil }
        let index = indexPath.item
        let canPickChar = candidates[index].count > 1 && onSelectChar != nil
        guard canPickChar || onManage != nil else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            var actions: [UIMenuElement] = []
            if canPickChar {
                actions.append(UIAction(title: "取首字") { _ in self.onSelectChar?(index, false) })
                actions.append(UIAction(title: "取尾字") { _ in self.onSelectChar?(index, true) })
            }
            if let onManage = self.onManage {
                actions.append(UIAction(title: "置顶此候选") { _ in onManage(index, true) })
                actions.append(UIAction(title: "删除此候选", attributes: .destructive) { _ in
                    onManage(index, false)
                })
            }
            return UIMenu(children: actions)
        }
    }
}

private final class CandidateCollectionView: UICollectionView {
    var onTouchDown: ((CGPoint) -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first {
            onTouchDown?(touch.location(in: self))
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}

final class CandidateCell: PressableCell {
    static let reuseID = "candidate"

    private let pillView = UIView()
    private let label = UILabel()
    private let separator = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear
        contentView.layer.allowsGroupOpacity = false

        pillView.backgroundColor = KeyboardPalette.gridCell
        pillView.layer.cornerRadius = 8
        pillView.layer.cornerCurve = .continuous
        pillView.isUserInteractionEnabled = false
        pillView.isHidden = true
        contentView.addSubview(pillView)

        label.font = .systemFont(ofSize: 20)
        label.textColor = .label
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(label)

        separator.backgroundColor = KeyboardPalette.candidateSeparator
        separator.isUserInteractionEnabled = false
        separator.isHidden = true
        contentView.addSubview(separator)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        let verticalInset = max(2, floor((bounds.height - 34) / 2))
        pillView.frame = bounds.insetBy(dx: 1, dy: verticalInset)
        label.frame = bounds.insetBy(dx: 11, dy: 0)
        let sepHeight = max(14, bounds.height * 0.44)
        separator.frame = CGRect(
            x: bounds.width - 0.5,
            y: (bounds.height - sepHeight) / 2,
            width: 0.5,
            height: sepHeight)
    }

    func configure(
        text: String, index: Int, font: UIFont, isFirst: Bool, showsTrailingSeparator: Bool = false
    ) {
        label.text = text
        label.font = isFirst ? .systemFont(ofSize: font.pointSize, weight: .semibold) : font
        setNeedsLayout()
        label.textColor = isFirst ? KeyboardPalette.accent : .label
        pillView.isHidden = !isFirst
        separator.isHidden = !showsTrailingSeparator
        accessibilityIdentifier = "candidate_\(index)"
        accessibilityLabel = text
        accessibilityValue = isFirst ? "首选" : nil
        accessibilityHint = text.count > 1 ? "长按可取首字或尾字" : nil
        isAccessibilityElement = true
    }
}

/// 展开后的全部候选：盖住键区，顶栏保留。上方在单字与词组并存时提供词长快筛，
/// 下面按宽自动分列，整份候选一次滚动看完。
final class CandidatePanel: UIView {
    private enum Filter: Int, CaseIterable {
        case all = 0
        case single = 1
        case multi = 2

        var title: String {
            switch self {
            case .all: return "全部"
            case .single: return "单字"
            case .multi: return "词组"
            }
        }
    }

    var onSelect: ((Int) -> Void)?
    var menuProvider: ((Int) -> UIMenu?)?

    private let filterBar = UIStackView()
    private var filterButtons: [UIButton] = []
    private var filterBarHeightConstraint: NSLayoutConstraint!
    private let grid = TextGridView(
        minColumns: 3,
        gridIdentifier: "candidate_panel_grid",
        adaptsWidthToContent: true)

    private var allItems: [String] = []
    private var visibleIndices: [Int] = []
    private var activeFilter: Filter = .all
    private var currentFont = UIFont.systemFont(ofSize: 17)

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "candidate_panel"
        // 不画自己的底板：和字母页/数字页一样露出 UIInputView 的系统键盘材质。
        backgroundColor = .clear

        filterBar.axis = .horizontal
        filterBar.spacing = 6
        filterBar.distribution = .fillEqually
        filterBar.translatesAutoresizingMaskIntoConstraints = false
        for filter in Filter.allCases {
            let button = UIButton(type: .system)
            button.setTitle(filter.title, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            button.layer.cornerRadius = 7
            button.layer.cornerCurve = .continuous
            button.accessibilityIdentifier = "candidate_filter_\(filter.rawValue)"
            button.addAction(UIAction { [weak self] _ in
                self?.selectFilter(filter)
            }, for: .touchUpInside)
            filterButtons.append(button)
            filterBar.addArrangedSubview(button)
        }

        grid.style = makeStyle(font: currentFont)
        grid.onSelect = { [weak self] displayIndex in
            guard let self, self.visibleIndices.indices.contains(displayIndex) else { return }
            self.onSelect?(self.visibleIndices[displayIndex])
        }
        grid.menuProvider = { [weak self] displayIndex in
            guard let self, self.visibleIndices.indices.contains(displayIndex) else { return nil }
            return self.menuProvider?(self.visibleIndices[displayIndex])
        }

        addSubview(filterBar)
        addSubview(grid)
        filterBarHeightConstraint = filterBar.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            filterBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            filterBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            filterBar.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            filterBarHeightConstraint,

            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: filterBar.bottomAnchor, constant: 2),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        updateFilterButtons()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCandidates(_ candidates: [String]) {
        allItems = candidates
        activeFilter = .all
        let hasSingle = candidates.contains { $0.count == 1 }
        let hasMulti = candidates.contains { $0.count > 1 }
        let showFilter = hasSingle && hasMulti
        filterBar.isHidden = !showFilter
        filterBarHeightConstraint.constant = showFilter ? 30 : 0
        applyFilter()
    }

    func setFont(_ font: UIFont) {
        currentFont = font
        grid.style = makeStyle(font: font)
        grid.reloadStyles()
    }

    private func selectFilter(_ filter: Filter) {
        guard filter != activeFilter else { return }
        activeFilter = filter
        applyFilter()
    }

    private func applyFilter() {
        updateFilterButtons()
        visibleIndices = allItems.indices.filter { idx in
            switch activeFilter {
            case .all: return true
            case .single: return allItems[idx].count == 1
            case .multi: return allItems[idx].count > 1
            }
        }
        grid.setItems(visibleIndices.map { allItems[$0] })
    }

    private func updateFilterButtons() {
        for (idx, button) in filterButtons.enumerated() {
            let active = idx == activeFilter.rawValue
            button.backgroundColor = active ? KeyboardPalette.key : KeyboardPalette.gridCell
            button.setTitleColor(active ? KeyboardPalette.accent : .label, for: .normal)
        }
    }

    private func makeStyle(font: UIFont) -> (Int, String) -> TextGridView.Style {
        { [weak self] displayIndex, _ in
            let originalIndex = self?.visibleIndices.indices.contains(displayIndex) == true
                ? self!.visibleIndices[displayIndex]
                : displayIndex
            return TextGridView.Style(
                font: .systemFont(ofSize: font.pointSize, weight: originalIndex == 0 ? .semibold : .regular),
                inset: 10,
                accessibilityIdentifier: "candidate_panel_\(originalIndex)",
                accessibilityValue: originalIndex == 0 ? "首选" : nil,
                isFirst: originalIndex == 0,
                adjustsFontSizeToFitWidth: true)
        }
    }
}
