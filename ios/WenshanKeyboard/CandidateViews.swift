import UIKit

/// 顶栏即时按钮：静默态透明融入系统顶栏，0ms 响应按压底色，可选按下即触发（展开/收起面板）。
private final class InstantToolbarButton: UIButton {
    var restingBackgroundColor: UIColor = .clear {
        didSet {
            if !isHighlighted {
                backgroundColor = restingBackgroundColor
            }
        }
    }
    /// 显式外扩触控热区（由所属顶栏按贴边位置配置），让 point(inside:) 与 hitTarget 保持一致。
    var hitOutsets = UIEdgeInsets(top: 12, left: 6, bottom: 6, right: 6)

    init(image: UIImage?, fireOnTouchDown: Bool, action: @escaping () -> Void) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setImage(image, for: .normal)
        tintColor = .label
        backgroundColor = .clear
        layer.cornerRadius = 9
        layer.cornerCurve = .continuous
        let event: UIControl.Event = fireOnTouchDown ? .touchDown : .touchUpInside
        addAction(UIAction { _ in action() }, for: event)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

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
            backgroundColor = isHighlighted ? KeyboardPalette.topBarPressed : restingBackgroundColor
        }
    }

    func setIcon(_ image: UIImage?) {
        setImage(image, for: .normal)
    }
}

@MainActor
private func toolbarIcon(_ name: String, pointSize: CGFloat = 16) -> UIImage? {
    UIImage(
        systemName: name,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium))
}

/// 空闲时占住顶栏：左侧品牌和状态，右侧剪贴板和收起。
/// 输入开始后同一块位置换成 CandidateBar，高度不变，按键不跳。
final class ToolbarBar: UIView {
    var onClipboard: (() -> Void)?
    var onDismiss: (() -> Void)?

    private let brandLabel = UILabel()
    private let statusPill = UIView()
    private let statusLabel = UILabel()
    private var statusLeadingConstraint: NSLayoutConstraint!
    private var statusTrailingConstraint: NSLayoutConstraint!
    private var statusTopConstraint: NSLayoutConstraint!
    private var statusBottomConstraint: NSLayoutConstraint!
    private lazy var clipboardButton = InstantToolbarButton(
        image: toolbarIcon("doc.on.clipboard", pointSize: 15),
        fireOnTouchDown: true
    ) { [weak self] in
        self?.onClipboard?()
    }
    private lazy var dismissButton = InstantToolbarButton(
        image: toolbarIcon("chevron.down"),
        fireOnTouchDown: false
    ) { [weak self] in
        self?.onDismiss?()
    }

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

        statusPill.translatesAutoresizingMaskIntoConstraints = false
        statusPill.backgroundColor = .clear
        statusPill.layer.cornerRadius = 10
        statusPill.layer.cornerCurve = .continuous
        statusPill.isHidden = true

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabel
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.8
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.accessibilityIdentifier = "toolbar_status"
        statusPill.addSubview(statusLabel)

        clipboardButton.hitOutsets = UIEdgeInsets(top: 12, left: 8, bottom: 6, right: 4)
        clipboardButton.accessibilityIdentifier = "toolbar_clipboard"
        clipboardButton.accessibilityLabel = "剪贴板历史"

        // 右缘和顶缘直达键盘外边界，消除右上角死区并保证 .touchUpInside 稳定触发。
        dismissButton.hitOutsets = UIEdgeInsets(top: 12, left: 6, bottom: 6, right: 14)
        dismissButton.accessibilityIdentifier = "toolbar_dismiss"
        dismissButton.accessibilityLabel = "收起键盘"

        addSubview(brandLabel)
        addSubview(statusPill)
        addSubview(clipboardButton)
        addSubview(dismissButton)

        statusLeadingConstraint = statusLabel.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor, constant: 0)
        statusTrailingConstraint = statusLabel.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor, constant: 0)
        statusTopConstraint = statusLabel.topAnchor.constraint(equalTo: statusPill.topAnchor, constant: 0)
        statusBottomConstraint = statusLabel.bottomAnchor.constraint(equalTo: statusPill.bottomAnchor, constant: 0)

        NSLayoutConstraint.activate([
            brandLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            brandLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            dismissButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            dismissButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: 44),
            dismissButton.heightAnchor.constraint(equalToConstant: 36),

            clipboardButton.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -2),
            clipboardButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            clipboardButton.widthAnchor.constraint(equalToConstant: 40),
            clipboardButton.heightAnchor.constraint(equalToConstant: 36),

            statusPill.leadingAnchor.constraint(equalTo: brandLabel.trailingAnchor, constant: 8),
            statusPill.trailingAnchor.constraint(lessThanOrEqualTo: clipboardButton.leadingAnchor, constant: -8),
            statusPill.centerYAnchor.constraint(equalTo: centerYAnchor),

            statusLeadingConstraint,
            statusTrailingConstraint,
            statusTopConstraint,
            statusBottomConstraint,
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setStatus(_ text: String?, isError: Bool = false, isHighlight: Bool = false, hint: String? = nil) {
        statusLabel.text = text
        if isError {
            statusLabel.textColor = .systemRed
            statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
            statusPill.backgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
            setStatusPillPadding(horizontal: 8, vertical: 3)
        } else if isHighlight {
            statusLabel.textColor = KeyboardPalette.accent
            statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
            statusPill.backgroundColor = KeyboardPalette.accent.withAlphaComponent(0.12)
            setStatusPillPadding(horizontal: 8, vertical: 3)
        } else {
            statusLabel.textColor = .secondaryLabel
            statusLabel.font = .systemFont(ofSize: 12, weight: .regular)
            statusPill.backgroundColor = .clear
            setStatusPillPadding(horizontal: 0, vertical: 0)
        }
        statusLabel.accessibilityHint = hint
        statusPill.isHidden = text == nil
    }

    private func setStatusPillPadding(horizontal: CGFloat, vertical: CGFloat) {
        statusLeadingConstraint.constant = horizontal
        statusTrailingConstraint.constant = -horizontal
        statusTopConstraint.constant = vertical
        statusBottomConstraint.constant = -vertical
    }

    func setClipboardActive(_ active: Bool, accentColor: UIColor) {
        clipboardButton.tintColor = active ? accentColor : .label
        clipboardButton.restingBackgroundColor = active ? accentColor.withAlphaComponent(0.15) : .clear
        clipboardButton.setIcon(toolbarIcon(active ? "doc.on.clipboard.fill" : "doc.on.clipboard", pointSize: 15))
    }

    /// 顶栏外缘优先命中右侧功能按钮（精确命中优先、缝隙按最近按钮归属），避免相邻图标互抢或边缘死区。
    func hitTarget(for point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden else { return nil }
        guard point.x >= -10, point.x <= bounds.width + 10,
              point.y >= -10, point.y <= bounds.height + 2
        else { return nil }
        return nearestHitControl(
            in: [clipboardButton, dismissButton],
            to: point,
            with: event,
            maxDistance: 18,
            requirePointInside: true)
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
        let fastDecelerating: Bool
    }

    private let collectionContainer = UIView()
    private let rightFadeMask = CAGradientLayer()
    private var showsRightFade = false
    private let collectionView: CandidateCollectionView
    private let layout = CandidateStripLayout()
    private lazy var expandButton = InstantToolbarButton(
        image: toolbarIcon("square.grid.2x2"),
        fireOnTouchDown: true
    ) { [weak self] in
        self?.onExpand?()
    }
    private lazy var dismissButton = InstantToolbarButton(
        image: toolbarIcon("chevron.down"),
        fireOnTouchDown: false
    ) { [weak self] in
        self?.onDismiss?()
    }
    private let emptyLabel = UILabel()
    private var baseCandidates: [String] = []
    private var baseHasMore = false
    private var candidates: [String] = []
    private var hasMoreCandidates = false
    private var isLoadingMore = false
    private var isReloading = false
    private var laidOutSize: CGSize = .zero
    private var candidateEpoch: UInt64 = 0
    private var rescuableTap: RescuableTap?
    private var lastScrollOffsetX: CGFloat = 0
    private var lastScrollUptime: TimeInterval = 0
    private var lastScrollVelocityX: CGFloat = 0
    private let widthMeasurer: TextWidthMeasurer
    var font = UIFont.systemFont(ofSize: 20)

    override init(frame: CGRect) {
        collectionView = CandidateCollectionView(frame: .zero, collectionViewLayout: layout)
        widthMeasurer = TextWidthMeasurer(font: font)
        super.init(frame: frame)

        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "candidate_bar"

        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        // 0ms 即时反馈点击高亮；配 canCancelContentTouches + touchesShouldCancel，横向一划立即转入滚动。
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

        expandButton.hitOutsets = UIEdgeInsets(top: 12, left: 4, bottom: 6, right: 4)
        expandButton.accessibilityIdentifier = "candidate_expand"
        expandButton.accessibilityLabel = "展开全部候选"

        dismissButton.hitOutsets = UIEdgeInsets(top: 12, left: 6, bottom: 6, right: 14)
        dismissButton.accessibilityIdentifier = "key_dismiss"
        dismissButton.accessibilityLabel = "收起键盘"

        collectionContainer.translatesAutoresizingMaskIntoConstraints = false
        collectionContainer.backgroundColor = .clear
        rightFadeMask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        rightFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        rightFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        rightFadeMask.actions = ["bounds": NSNull(), "position": NSNull(), "locations": NSNull()]
        collectionContainer.addSubview(collectionView)

        addSubview(collectionContainer)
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

            collectionContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionContainer.trailingAnchor.constraint(equalTo: expandButton.leadingAnchor, constant: -4),
            collectionContainer.topAnchor.constraint(equalTo: topAnchor),
            collectionContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            collectionView.leadingAnchor.constraint(equalTo: collectionContainer.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: collectionContainer.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: collectionContainer.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: collectionContainer.bottomAnchor),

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
        }
        updateRightFadeMask()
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
        lastScrollVelocityX = 0
        lastScrollOffsetX = 0
        lastScrollUptime = 0

        let widths = candidates.enumerated().map {
            measureWidth(for: $0.element, isFirst: $0.offset == 0)
        }

        self.candidates = candidates
        self.hasMoreCandidates = hasMore
        isReloading = true
        defer { isReloading = false }
        layout.setWidths(widths)
        collectionView.reloadData()
        if collectionView.contentOffset.x != 0 || collectionView.isDecelerating {
            collectionView.setContentOffset(.zero, animated: false)
        }
        updateRightFadeMask()
    }

    func setCandidateFont(_ font: UIFont) {
        guard font != self.font else { return }
        self.font = font
        widthMeasurer.updateFont(font)
        let widths = candidates.enumerated().map {
            measureWidth(for: $0.element, isFirst: $0.offset == 0)
        }
        layout.setWidths(widths)
        collectionView.reloadData()
    }

    func setExpanded(_ expanded: Bool) {
        let name = expanded ? "xmark" : "square.grid.2x2"
        expandButton.setIcon(toolbarIcon(name))
        expandButton.accessibilityLabel = expanded ? "收起全部候选" : "展开全部候选"
    }

    func candidate(at index: Int) -> String? {
        candidates.indices.contains(index) ? candidates[index] : nil
    }

    /// 顶栏及上下外缘（含与键区之间的缝隙上半段）优先交给按钮或候选条滚动，避免边缘划不动。
    func hitTarget(for point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden else { return nil }
        guard point.x >= -10, point.x <= bounds.width + 10,
              point.y >= -10, point.y <= bounds.height + 2
        else { return nil }
        let buttons: [UIView] = (expandButton.isEnabled ? [expandButton] : []) + [dismissButton]
        if let hit = nearestHitControl(
            in: buttons,
            to: point,
            with: event,
            maxDistance: 18,
            requirePointInside: true) {
            return hit
        }
        guard !collectionView.isHidden, collectionView.bounds.width > 0 else { return nil }
        let maxX = collectionContainer.frame.maxX + 4
        guard point.x <= maxX else { return nil }
        let ptInCollection = convert(point, to: collectionView)
        if collectionView.bounds.contains(ptInCollection),
           let inner = collectionView.hitTest(ptInCollection, with: event) {
            return inner
        }
        return collectionView
    }

    /// 仅当右侧还有未滚出的候选词时启用 16pt 渐隐遮罩，消除关闭 edgeEffect 后的硬裁切。
    private func updateRightFadeMask() {
        let width = collectionContainer.bounds.width
        let height = collectionContainer.bounds.height
        guard width > 24, height > 0 else {
            collectionContainer.layer.mask = nil
            showsRightFade = false
            return
        }
        let visibleRight = collectionView.contentOffset.x + width
        let shouldFade = !candidates.isEmpty && (hasMoreCandidates || layout.totalWidth > visibleRight + 2)
        if shouldFade {
            let fadeStart = max(0, (width - 16) / width)
            rightFadeMask.frame = collectionContainer.bounds
            rightFadeMask.locations = [0, NSNumber(value: Double(fadeStart)), 1]
            if collectionContainer.layer.mask !== rightFadeMask {
                collectionContainer.layer.mask = rightFadeMask
            }
        } else if showsRightFade {
            collectionContainer.layer.mask = nil
        }
        showsRightFade = shouldFade
    }

    private func measureWidth(for text: String, isFirst: Bool) -> CGFloat {
        max(44, widthMeasurer.textWidth(for: text, bold: isFirst) + 26)
    }

    private func loadMoreIfNeeded() {
        guard !isReloading,
              hasMoreCandidates,
              !isLoadingMore,
              !candidates.isEmpty,
              collectionView.bounds.width > 0,
              let onLoadMore
        else { return }

        let visibleRight = collectionView.contentOffset.x + collectionView.bounds.width
        guard visibleRight >= layout.totalWidth - 480 else { return }

        isLoadingMore = true
        defer { isLoadingMore = false }

        let start = candidates.count
        let batch = onLoadMore(start)
        hasMoreCandidates = batch.hasMore
        guard batch.items.count > start else { return }

        let appended = Array(batch.items[start...])
        let widths = appended.map { measureWidth(for: $0, isFirst: false) }
        candidates.append(contentsOf: appended)
        layout.appendWidths(widths)
        let indexPaths = (start..<candidates.count).map { IndexPath(item: $0, section: 0) }
        UIView.performWithoutAnimation {
            collectionView.insertItems(at: indexPaths)
        }
    }
}

extension CandidateBar: UICollectionViewDataSource, UICollectionViewDelegate {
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

    private func handleCandidateTouchDown(at point: CGPoint) {
        let fastDecelerating = collectionView.isDecelerating && abs(lastScrollVelocityX) >= 180
        guard !fastDecelerating,
              let index = candidateIndex(near: point),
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
            epoch: candidateEpoch,
            fastDecelerating: fastDecelerating)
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
        guard !isReloading else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let offsetX = scrollView.contentOffset.x
        if lastScrollUptime > 0 {
            let dt = now - lastScrollUptime
            if dt > 0.001 && dt < 0.25 {
                lastScrollVelocityX = (offsetX - lastScrollOffsetX) / dt
            }
        }
        lastScrollOffsetX = offsetX
        lastScrollUptime = now
        loadMoreIfNeeded()
        updateRightFadeMask()
        if let tap = rescuableTap, abs(offsetX - tap.startOffsetX) >= 6 {
            rescuableTap = nil
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard let tap = rescuableTap else { return }
        rescuableTap = nil
        guard !tap.fastDecelerating, !decelerate else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - tap.startedAt
        let offsetDelta = abs(scrollView.contentOffset.x - tap.startOffsetX)
        let panTransX = abs(scrollView.panGestureRecognizer.translation(in: self).x)
        if tap.epoch == candidateEpoch,
           elapsed < 0.22,
           offsetDelta < 6,
           panTransX < 6,
           candidates.indices.contains(tap.index),
           candidates[tap.index] == tap.title {
            onSelect?(tap.index)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        rescuableTap = nil
        lastScrollVelocityX = 0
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

/// 单行候选条专用布局：按预测量宽度直接线性排布，支持尾部增量追加与二分可见区间查询，水平滚动零重排。
private final class CandidateStripLayout: UICollectionViewLayout {
    private var itemWidths: [CGFloat] = []
    private let itemSpacing: CGFloat = 2
    private let horizontalInset: CGFloat = 4
    private var cachedAttributes: [UICollectionViewLayoutAttributes] = []
    private var contentWidth: CGFloat = 0
    private var cachedHeight: CGFloat = 0
    private var needsFullRebuild = true

    var totalWidth: CGFloat { contentWidth }

    func setWidths(_ widths: [CGFloat]) {
        itemWidths = widths
        if widths.isEmpty {
            contentWidth = 0
        } else {
            let sum = widths.reduce(0, +)
            contentWidth = horizontalInset * 2 + sum + CGFloat(widths.count - 1) * itemSpacing
        }
        needsFullRebuild = true
        invalidateLayout()
    }

    /// 滚动续载时在尾部增量追加布局属性，避免重算 0..<start 造成滑动画顿。
    func appendWidths(_ added: [CGFloat]) {
        guard !added.isEmpty else { return }
        let start = itemWidths.count
        itemWidths.append(contentsOf: added)
        if !needsFullRebuild && cachedHeight > 0 && cachedAttributes.count == start {
            var x: CGFloat
            if let last = cachedAttributes.last {
                x = last.frame.maxX + itemSpacing
            } else {
                x = horizontalInset
            }
            cachedAttributes.reserveCapacity(itemWidths.count)
            for (offset, width) in added.enumerated() {
                let attrs = UICollectionViewLayoutAttributes(
                    forCellWith: IndexPath(item: start + offset, section: 0))
                attrs.frame = CGRect(x: x, y: 0, width: width, height: cachedHeight)
                cachedAttributes.append(attrs)
                x += width + itemSpacing
            }
            contentWidth = itemWidths.isEmpty ? 0 : (x - itemSpacing + horizontalInset)
        } else {
            needsFullRebuild = true
        }
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        let height = max(1, collectionView.bounds.height)
        if !needsFullRebuild && abs(height - cachedHeight) <= 0.5 && cachedAttributes.count == itemWidths.count {
            return
        }
        needsFullRebuild = false
        cachedHeight = height
        cachedAttributes.removeAll(keepingCapacity: true)
        cachedAttributes.reserveCapacity(itemWidths.count)
        var x = horizontalInset
        for (index, width) in itemWidths.enumerated() {
            let attrs = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
            attrs.frame = CGRect(x: x, y: 0, width: width, height: height)
            cachedAttributes.append(attrs)
            x += width + itemSpacing
        }
        contentWidth = itemWidths.isEmpty ? 0 : (x - itemSpacing + horizontalInset)
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: contentWidth, height: cachedHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard !cachedAttributes.isEmpty else { return [] }
        // 二分找到第一个 frame.maxX >= rect.minX 的候选
        var lo = 0
        var hi = cachedAttributes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cachedAttributes[mid].frame.maxX < rect.minX {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var visible: [UICollectionViewLayoutAttributes] = []
        var i = lo
        while i < cachedAttributes.count && cachedAttributes[i].frame.minX <= rect.maxX {
            visible.append(cachedAttributes[i])
            i += 1
        }
        return visible
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard cachedAttributes.indices.contains(indexPath.item) else { return nil }
        return cachedAttributes[indexPath.item]
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        abs(newBounds.height - cachedHeight) > 0.5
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
    var onFilterChanged: (() -> Void)?
    var menuProvider: ((Int) -> UIMenu?)?

    private let filterControl: PanelSegmentedControl
    private var filterBarHeightConstraint: NSLayoutConstraint!
    private let grid = TextGridView(
        minColumns: 3,
        gridIdentifier: "candidate_panel_grid",
        adaptsWidthToContent: true)

    private var allItems: [String] = []
    private var visibleIndices: [Int] = []
    private var activeFilter: Filter = .all
    private var currentFont = UIFont.systemFont(ofSize: 17)
    private lazy var widthMeasurer = TextWidthMeasurer(font: currentFont)

    override init(frame: CGRect) {
        self.filterControl = PanelSegmentedControl(
            segments: Filter.allCases.map {
                .init(title: $0.title, accessibilityIdentifier: "candidate_filter_\($0.rawValue)")
            })
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "candidate_panel"
        // 不画自己的底板：和字母页/数字页一样露出 UIInputView 的系统键盘材质。
        backgroundColor = .clear

        filterControl.onSelect = { [weak self] index in
            guard let filter = Filter(rawValue: index) else { return }
            self?.selectFilter(filter)
        }

        grid.style = makeStyle(font: currentFont)
        grid.widthProvider = { [weak self] displayIndex, text in
            guard let self else { return 64 }
            let isFirst = self.visibleIndices.indices.contains(displayIndex)
                && self.visibleIndices[displayIndex] == 0
            return self.widthMeasurer.textWidth(for: text, bold: isFirst) + 24
        }
        grid.onSelect = { [weak self] displayIndex in
            guard let self, self.visibleIndices.indices.contains(displayIndex) else { return }
            self.onSelect?(self.visibleIndices[displayIndex])
        }
        grid.menuProvider = { [weak self] displayIndex in
            guard let self, self.visibleIndices.indices.contains(displayIndex) else { return nil }
            return self.menuProvider?(self.visibleIndices[displayIndex])
        }

        addSubview(filterControl)
        addSubview(grid)
        filterBarHeightConstraint = filterControl.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            filterControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            filterControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            filterControl.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            filterBarHeightConstraint,

            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: filterControl.bottomAnchor, constant: 4),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCandidates(_ candidates: [String]) {
        allItems = candidates
        activeFilter = .all
        filterControl.select(0, notify: false)
        let hasSingle = candidates.contains { $0.count == 1 }
        let hasMulti = candidates.contains { $0.count > 1 }
        let showFilter = hasSingle && hasMulti
        filterControl.isHidden = !showFilter
        filterBarHeightConstraint.constant = showFilter ? 32 : 0
        applyFilter()
    }

    func setFont(_ font: UIFont) {
        guard font != currentFont else { return }
        currentFont = font
        widthMeasurer.updateFont(font)
        grid.style = makeStyle(font: font)
        grid.reloadStyles()
    }

    func refreshAppearance() {
        filterControl.setAccentColor(KeyboardPalette.accent)
    }

    /// 统一处理面板内部与外缘（左右/底部 6pt）的触摸：筛选按钮精确优先、最近兜底，其余转给网格。
    func hitTarget(for point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden else { return nil }
        let expanded = CGRect(
            x: -10, y: -3,
            width: bounds.width + 20, height: bounds.height + 15)
        guard expanded.contains(point) else { return nil }
        if !filterControl.isHidden, point.y <= filterControl.frame.maxY + 4,
           let hit = nearestHitControl(in: filterControl.buttons, to: point, maxDistance: 10) {
            return hit
        }
        return grid.hitTarget(for: convert(point, to: grid), with: event)
    }

    private func selectFilter(_ filter: Filter) {
        guard filter != activeFilter else { return }
        activeFilter = filter
        onFilterChanged?()
        applyFilter()
    }

    private func applyFilter() {
        visibleIndices = allItems.indices.filter { idx in
            switch activeFilter {
            case .all: return true
            case .single: return allItems[idx].count == 1
            case .multi: return allItems[idx].count > 1
            }
        }
        grid.setItems(visibleIndices.map { allItems[$0] })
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
