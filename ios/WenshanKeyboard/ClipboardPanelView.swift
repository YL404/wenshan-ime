import UIKit
import WenshanClipboard

/// 键盘二级剪贴板面板：盖在键区上，沿用 UIInputView 原生系统材质。
/// 顶部提供分段式「全部 / 置顶 / 图片」快筛，以及「存入」「刷新」「关闭」操作。
final class ClipboardPanelView: UIView {
    enum Filter: Int {
        case all = 0
        case pinned = 1
        case images = 2
    }

    var onSelectText: ((String) -> Void)?
    var onSelectImage: ((ClipboardItem) -> Void)?
    var onTogglePin: ((ClipboardItem) -> Void)?
    var onCopyOnly: ((ClipboardItem) -> Void)?
    var onDelete: ((ClipboardItem) -> Void)?
    var onImportCurrent: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onClose: (() -> Void)?
    var thumbnailProvider: ((UUID, @escaping @MainActor (UIImage?) -> Void) -> UIImage?)?

    private let header = UIStackView()
    private let filterTrack = UIView()
    private let filterStack = UIStackView()
    private let allButton = UIButton(type: .custom)
    private let pinnedButton = UIButton(type: .custom)
    private let imagesButton = UIButton(type: .custom)
    private let spacer = UIView()
    private let importButton = PanelActionButton()
    private let refreshButton = PanelActionButton()
    private let closeButton = PanelActionButton()
    private let refreshControl = UIRefreshControl()
    private let collectionView: UICollectionView
    private let emptyStack = UIStackView()
    private let emptyIcon = UIImageView()
    private let emptyLabel = UILabel()

    private var allItems: [ClipboardItem] = []
    private var visibleItems: [ClipboardItem] = []
    private var filter: Filter = .all
    private var loadingImageID: UUID?
    private var isSyncing = false
    private var accentColor: UIColor = .systemBlue

    override init(frame: CGRect) {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
        listConfig.showsSeparators = false
        listConfig.backgroundColor = .clear
        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(frame: frame)

        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "clipboard_panel"
        backgroundColor = .clear

        buildHeader()
        buildCollectionView()
        buildEmptyView()

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            header.heightAnchor.constraint(equalToConstant: 36),

            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyStack.centerXAnchor.constraint(equalTo: collectionView.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: collectionView.centerYAnchor),
            emptyStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            emptyStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])

        applyTheme()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: ClipboardPanelView, _) in
            self.applyTheme()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 公开状态更新

    func update(
        items: [ClipboardItem],
        isSyncing: Bool,
        loadingImageID: UUID?,
        accent: UIColor
    ) {
        self.allItems = items
        self.loadingImageID = loadingImageID
        self.accentColor = accent
        setSyncing(isSyncing)
        rebuildVisibleItems()
        updateFilterAppearance()
        updateActionAppearance()
    }

    func setAccentColor(_ color: UIColor) {
        accentColor = color
        updateFilterAppearance()
        updateActionAppearance()
        collectionView.reloadData()
    }

    func hitTarget(for point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden else { return nil }
        let expanded = CGRect(
            x: -10, y: -3,
            width: bounds.width + 20, height: bounds.height + 15)
        guard expanded.contains(point) else { return nil }
        if point.y <= header.frame.maxY + 6 {
            let controls: [UIView] = [allButton, pinnedButton, imagesButton, importButton, refreshButton, closeButton]
            if let hit = nearestHitControl(in: controls, to: point, maxDistance: 12) {
                return hit
            }
        }
        let ptInCollection = convert(point, to: collectionView)
        if collectionView.bounds.contains(ptInCollection),
           let inner = collectionView.hitTest(ptInCollection, with: event) {
            return inner
        }
        return collectionView
    }

    // MARK: - 构建子视图

    private func buildHeader() {
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        filterTrack.translatesAutoresizingMaskIntoConstraints = false
        filterTrack.backgroundColor = UIColor.tertiarySystemFill
        filterTrack.layer.cornerRadius = 9
        filterTrack.layer.cornerCurve = .continuous

        filterStack.axis = .horizontal
        filterStack.alignment = .fill
        filterStack.distribution = .fillEqually
        filterStack.spacing = 2
        filterStack.translatesAutoresizingMaskIntoConstraints = false

        configureFilterButton(allButton, title: "全部", filter: .all, id: "clipboard_filter_all")
        configureFilterButton(pinnedButton, title: "置顶", filter: .pinned, id: "clipboard_filter_pinned")
        configureFilterButton(imagesButton, title: "图片", filter: .images, id: "clipboard_filter_images")

        filterStack.addArrangedSubview(allButton)
        filterStack.addArrangedSubview(pinnedButton)
        filterStack.addArrangedSubview(imagesButton)
        filterTrack.addSubview(filterStack)

        NSLayoutConstraint.activate([
            filterStack.leadingAnchor.constraint(equalTo: filterTrack.leadingAnchor, constant: 2),
            filterStack.trailingAnchor.constraint(equalTo: filterTrack.trailingAnchor, constant: -2),
            filterStack.topAnchor.constraint(equalTo: filterTrack.topAnchor, constant: 2),
            filterStack.bottomAnchor.constraint(equalTo: filterTrack.bottomAnchor, constant: -2),
            filterTrack.widthAnchor.constraint(equalToConstant: 146),
            filterTrack.heightAnchor.constraint(equalToConstant: 32),
        ])

        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // 「存入」胶囊按钮：主动抓取本机当前系统剪贴板并同步，避免 UIPasteControl 在扩展内空白。
        var importConfig = UIButton.Configuration.plain()
        importConfig.image = UIImage(
            systemName: "arrow.down.doc",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        importConfig.imagePadding = 4
        importConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 11)
        var titleAttr = AttributedString("存入")
        titleAttr.font = .systemFont(ofSize: 12.5, weight: .medium)
        importConfig.attributedTitle = titleAttr
        importButton.configuration = importConfig
        importButton.layer.cornerRadius = 16
        importButton.layer.cornerCurve = .continuous
        importButton.accessibilityIdentifier = "clipboard_import_local"
        importButton.accessibilityLabel = "存入本机剪贴板"
        importButton.addAction(UIAction { [weak self] _ in
            self?.onImportCurrent?()
        }, for: .touchUpInside)

        configureCircularIconButton(
            refreshButton,
            symbol: "arrow.clockwise",
            id: "clipboard_refresh",
            label: "刷新同步"
        ) { [weak self] in
            self?.onRefresh?()
        }

        configureCircularIconButton(
            closeButton,
            symbol: "xmark",
            id: "clipboard_close",
            label: "返回键盘"
        ) { [weak self] in
            self?.onClose?()
        }

        header.addArrangedSubview(filterTrack)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(importButton)
        header.addArrangedSubview(refreshButton)
        header.addArrangedSubview(closeButton)

        NSLayoutConstraint.activate([
            importButton.heightAnchor.constraint(equalToConstant: 32),
            refreshButton.widthAnchor.constraint(equalToConstant: 32),
            refreshButton.heightAnchor.constraint(equalToConstant: 32),
            closeButton.widthAnchor.constraint(equalToConstant: 32),
            closeButton.heightAnchor.constraint(equalToConstant: 32),
        ])

        addSubview(header)
    }

    private func configureFilterButton(
        _ button: UIButton,
        title: String,
        filter: Filter,
        id: String
    ) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
        button.layer.cornerRadius = 7
        button.layer.cornerCurve = .continuous
        button.accessibilityIdentifier = id
        button.addAction(UIAction { [weak self] _ in
            guard let self, self.filter != filter else { return }
            self.filter = filter
            self.rebuildVisibleItems()
            self.updateFilterAppearance()
        }, for: .touchDown)
    }

    private func configureCircularIconButton(
        _ button: PanelActionButton,
        symbol: String,
        id: String,
        label: String,
        action: @escaping () -> Void
    ) {
        button.setImage(
            UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)),
            for: .normal)
        button.tintColor = .label
        button.layer.cornerRadius = 16
        button.layer.cornerCurve = .continuous
        button.accessibilityIdentifier = id
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func buildCollectionView() {
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.delaysContentTouches = false
        collectionView.canCancelContentTouches = true
        collectionView.alwaysBounceVertical = true
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInset = UIEdgeInsets(top: 1, left: 0, bottom: 8, right: 0)
        collectionView.topEdgeEffect.isHidden = true
        collectionView.bottomEdgeEffect.isHidden = true
        collectionView.leftEdgeEffect.isHidden = true
        collectionView.rightEdgeEffect.isHidden = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(ClipboardRowCell.self, forCellWithReuseIdentifier: ClipboardRowCell.reuseID)
        refreshControl.addAction(UIAction { [weak self] _ in
            self?.onRefresh?()
        }, for: .valueChanged)
        collectionView.refreshControl = refreshControl
        addSubview(collectionView)
    }

    private func buildEmptyView() {
        emptyStack.axis = .vertical
        emptyStack.alignment = .center
        emptyStack.spacing = 6
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStack.isHidden = true

        emptyIcon.image = UIImage(
            systemName: "doc.on.clipboard",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .regular))
        emptyIcon.tintColor = .tertiaryLabel

        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.font = .systemFont(ofSize: 12.5)
        emptyLabel.textColor = .secondaryLabel

        emptyStack.addArrangedSubview(emptyIcon)
        emptyStack.addArrangedSubview(emptyLabel)
        addSubview(emptyStack)
    }

    private func setSyncing(_ syncing: Bool) {
        if !syncing, refreshControl.isRefreshing {
            refreshControl.endRefreshing()
        }
        guard syncing != isSyncing else { return }
        isSyncing = syncing
        let key = "wenshan.refresh.spin"
        if syncing {
            let anim = CABasicAnimation(keyPath: "transform.rotation.z")
            anim.fromValue = 0
            anim.toValue = CGFloat.pi * 2
            anim.duration = 0.9
            anim.repeatCount = .infinity
            refreshButton.imageView?.layer.add(anim, forKey: key)
        } else {
            refreshButton.imageView?.layer.removeAnimation(forKey: key)
        }
    }

    private func rebuildVisibleItems() {
        switch filter {
        case .all:
            visibleItems = allItems
        case .pinned:
            visibleItems = allItems.filter(\.isPinned)
        case .images:
            visibleItems = allItems.filter { $0.kind == .image }
        }
        emptyStack.isHidden = !visibleItems.isEmpty
        switch filter {
        case .all:
            emptyIcon.image = UIImage(
                systemName: "doc.on.clipboard",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .regular))
            emptyLabel.text = "暂无剪贴板记录\n复制内容后会自动记入，或点右上角「存入」"
        case .pinned:
            emptyIcon.image = UIImage(
                systemName: "pin",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .regular))
            emptyLabel.text = "暂无置顶条目\n长按任意记录即可置顶"
        case .images:
            emptyIcon.image = UIImage(
                systemName: "photo",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .regular))
            emptyLabel.text = "暂无图片记录"
        }
        collectionView.reloadData()
    }

    private func updateFilterAppearance() {
        let pairs: [(UIButton, Filter)] = [
            (allButton, .all),
            (pinnedButton, .pinned),
            (imagesButton, .images),
        ]
        let isDark = traitCollection.userInterfaceStyle == .dark
        for (button, itemFilter) in pairs {
            let selected = filter == itemFilter
            button.backgroundColor = selected ? KeyboardPalette.key : .clear
            button.setTitleColor(selected ? accentColor : .secondaryLabel, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 12.5, weight: selected ? .semibold : .medium)
            if selected {
                button.layer.shadowColor = UIColor.black.cgColor
                button.layer.shadowOpacity = isDark ? 0.20 : 0.08
                button.layer.shadowRadius = 1.5
                button.layer.shadowOffset = CGSize(width: 0, height: 1)
            } else {
                button.layer.shadowOpacity = 0
            }
        }
    }

    private func updateActionAppearance() {
        let pillFill = accentColor.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.22 : 0.13)
        importButton.restingBackgroundColor = pillFill
        importButton.pressedBackgroundColor = accentColor.withAlphaComponent(0.26)
        importButton.tintColor = accentColor
        if var cfg = importButton.configuration {
            cfg.baseForegroundColor = accentColor
            importButton.configuration = cfg
        }

        let ghostFill = KeyboardPalette.gridCell
        refreshButton.restingBackgroundColor = ghostFill
        refreshButton.pressedBackgroundColor = KeyboardPalette.topBarPressed
        refreshButton.tintColor = .label

        closeButton.restingBackgroundColor = ghostFill
        closeButton.pressedBackgroundColor = KeyboardPalette.topBarPressed
        closeButton.tintColor = .label
    }

    private func applyTheme() {
        updateFilterAppearance()
        updateActionAppearance()
        collectionView.reloadData()
    }
}

extension ClipboardPanelView: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        visibleItems.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: ClipboardRowCell.reuseID,
            for: indexPath
        ) as? ClipboardRowCell else {
            return UICollectionViewCell()
        }
        let item = visibleItems[indexPath.item]
        let isLoading = loadingImageID == item.id
        var initialThumb: UIImage?
        if item.kind == .image {
            initialThumb = thumbnailProvider?(item.id) { [weak cell] loaded in
                cell?.setThumbnailIfMatching(id: item.id, image: loaded)
            }
        }
        cell.configure(
            item: item,
            thumbnail: initialThumb,
            isLoading: isLoading,
            accentColor: accentColor
        )
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard visibleItems.indices.contains(indexPath.item) else { return }
        let item = visibleItems[indexPath.item]
        switch item.kind {
        case .text:
            if let text = item.text {
                onSelectText?(text)
            }
        case .image:
            onSelectImage?(item)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, visibleItems.indices.contains(indexPath.item) else {
            return nil
        }
        let item = visibleItems[indexPath.item]
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIAction] = []
            if item.kind == .text, let text = item.text {
                actions.append(UIAction(title: "直接上屏", image: UIImage(systemName: "text.insert")) { _ in
                    self.onSelectText?(text)
                })
            }
            actions.append(UIAction(title: "复制到剪贴板", image: UIImage(systemName: "doc.on.doc")) { _ in
                self.onCopyOnly?(item)
            })
            actions.append(UIAction(
                title: item.isPinned ? "取消置顶" : "置顶",
                image: UIImage(systemName: item.isPinned ? "pin.slash" : "pin")
            ) { _ in
                self.onTogglePin?(item)
            })
            actions.append(UIAction(
                title: "删除",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                self.onDelete?(item)
            })
            return UIMenu(children: actions)
        })
    }
}

private final class PanelActionButton: UIButton {
    var restingBackgroundColor: UIColor = .clear {
        didSet {
            if !isHighlighted {
                backgroundColor = restingBackgroundColor
            }
        }
    }
    var pressedBackgroundColor: UIColor = .clear

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (44 - bounds.width) / 2)
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            backgroundColor = isHighlighted ? pressedBackgroundColor : restingBackgroundColor
            transform = isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
        }
    }
}

private final class ClipboardRowCell: UICollectionViewCell {
    static let reuseID = "ClipboardRowCell"

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_Hans")
        formatter.unitsStyle = .short
        return formatter
    }()

    private let card = UIView()
    private let pinStripe = UIView()
    private let thumbView = UIImageView()
    private let titleLabel = UILabel()
    private let deviceIcon = UIImageView()
    private let metaLabel = UILabel()
    private let pinBadge = UIImageView()
    private let timeLabel = UILabel()
    private let actionChip = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private var thumbWidthConstraint: NSLayoutConstraint!
    private var thumbLeadingSpacing: NSLayoutConstraint!
    private var titleTrailingToCard: NSLayoutConstraint!
    private var titleTrailingToChip: NSLayoutConstraint!
    private var pinBadgeWidthConstraint: NSLayoutConstraint!
    private var pinBadgeTrailingConstraint: NSLayoutConstraint!
    private var currentItemID: UUID?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = KeyboardPalette.key
        card.layer.cornerRadius = 11
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowRadius = 2
        card.layer.shadowOffset = CGSize(width: 0, height: 1)
        contentView.addSubview(card)

        pinStripe.translatesAutoresizingMaskIntoConstraints = false
        pinStripe.layer.cornerRadius = 1.5
        pinStripe.isHidden = true
        card.addSubview(pinStripe)

        thumbView.translatesAutoresizingMaskIntoConstraints = false
        thumbView.contentMode = .scaleAspectFill
        thumbView.clipsToBounds = true
        thumbView.layer.cornerRadius = 8
        thumbView.layer.cornerCurve = .continuous
        thumbView.layer.borderWidth = 0.5
        thumbView.backgroundColor = UIColor.secondarySystemFill
        card.addSubview(thumbView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 2
        card.addSubview(titleLabel)

        deviceIcon.translatesAutoresizingMaskIntoConstraints = false
        deviceIcon.contentMode = .scaleAspectFit
        deviceIcon.tintColor = .tertiaryLabel
        card.addSubview(deviceIcon)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = .systemFont(ofSize: 10.5)
        metaLabel.textColor = .secondaryLabel
        metaLabel.numberOfLines = 1
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        card.addSubview(metaLabel)

        pinBadge.translatesAutoresizingMaskIntoConstraints = false
        pinBadge.image = UIImage(
            systemName: "pin.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        pinBadge.contentMode = .scaleAspectFit
        pinBadge.isHidden = true
        card.addSubview(pinBadge)

        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        timeLabel.textColor = .tertiaryLabel
        timeLabel.textAlignment = .right
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        card.addSubview(timeLabel)

        actionChip.translatesAutoresizingMaskIntoConstraints = false
        actionChip.font = .systemFont(ofSize: 11, weight: .semibold)
        actionChip.textAlignment = .center
        actionChip.layer.cornerRadius = 7
        actionChip.layer.cornerCurve = .continuous
        actionChip.clipsToBounds = true
        actionChip.isHidden = true
        card.addSubview(actionChip)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        card.addSubview(spinner)

        thumbWidthConstraint = thumbView.widthAnchor.constraint(equalToConstant: 0)
        thumbLeadingSpacing = titleLabel.leadingAnchor.constraint(equalTo: thumbView.trailingAnchor, constant: 0)
        titleTrailingToCard = titleLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12)
        titleTrailingToChip = titleLabel.trailingAnchor.constraint(equalTo: actionChip.leadingAnchor, constant: -8)
        pinBadgeWidthConstraint = pinBadge.widthAnchor.constraint(equalToConstant: 0)
        pinBadgeTrailingConstraint = pinBadge.trailingAnchor.constraint(equalTo: timeLabel.leadingAnchor, constant: 0)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2.5),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2.5),

            pinStripe.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 4),
            pinStripe.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            pinStripe.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            pinStripe.widthAnchor.constraint(equalToConstant: 3),

            thumbView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            thumbView.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            thumbWidthConstraint,
            thumbView.heightAnchor.constraint(equalToConstant: 40),

            actionChip.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            actionChip.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            actionChip.widthAnchor.constraint(equalToConstant: 42),
            actionChip.heightAnchor.constraint(equalToConstant: 24),

            spinner.centerXAnchor.constraint(equalTo: actionChip.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: actionChip.centerYAnchor),

            thumbLeadingSpacing,
            titleTrailingToCard,
            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 7),

            deviceIcon.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            deviceIcon.centerYAnchor.constraint(equalTo: metaLabel.centerYAnchor),
            deviceIcon.widthAnchor.constraint(equalToConstant: 11),
            deviceIcon.heightAnchor.constraint(equalToConstant: 11),

            metaLabel.leadingAnchor.constraint(equalTo: deviceIcon.trailingAnchor, constant: 4),
            metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3.5),
            metaLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -7),

            pinBadge.leadingAnchor.constraint(greaterThanOrEqualTo: metaLabel.trailingAnchor, constant: 6),
            pinBadgeTrailingConstraint,
            pinBadge.centerYAnchor.constraint(equalTo: metaLabel.centerYAnchor),
            pinBadgeWidthConstraint,
            pinBadge.heightAnchor.constraint(equalToConstant: 10),

            timeLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            timeLabel.centerYAnchor.constraint(equalTo: metaLabel.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (44 - bounds.width) / 2)
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            card.alpha = isHighlighted ? 0.78 : 1
            card.transform = isHighlighted ? CGAffineTransform(scaleX: 0.985, y: 0.985) : .identity
        }
    }

    func configure(
        item: ClipboardItem,
        thumbnail: UIImage?,
        isLoading: Bool,
        accentColor: UIColor
    ) {
        currentItemID = item.id
        let isDark = traitCollection.userInterfaceStyle == .dark
        card.backgroundColor = KeyboardPalette.key
        card.layer.borderColor = UIColor.separator.withAlphaComponent(isDark ? 0.30 : 0.18).cgColor
        card.layer.shadowOpacity = isDark ? 0.18 : 0.06
        thumbView.layer.borderColor = UIColor.separator.withAlphaComponent(0.22).cgColor

        pinStripe.isHidden = !item.isPinned
        pinStripe.backgroundColor = accentColor
        pinBadge.isHidden = !item.isPinned
        pinBadge.tintColor = accentColor
        pinBadgeWidthConstraint.constant = item.isPinned ? 10 : 0
        pinBadgeTrailingConstraint.constant = item.isPinned ? -4 : 0

        titleLabel.text = item.previewText

        let lower = item.sourceDevice.lowercased()
        let iconName = lower.contains("iphone") ? "iphone" : (lower.contains("ipad") ? "ipad" : "laptopcomputer")
        deviceIcon.image = UIImage(
            systemName: iconName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9.5, weight: .medium))

        let summary = item.metadataSummary
        metaLabel.text = summary.isEmpty ? "本机" : summary
        timeLabel.text = Self.formatRelativeTime(item.createdAt)

        if item.kind == .image {
            thumbView.isHidden = false
            thumbWidthConstraint.constant = 40
            thumbLeadingSpacing.constant = 10
            thumbView.image = thumbnail ?? UIImage(systemName: "photo")
            thumbView.tintColor = .secondaryLabel
        } else {
            thumbView.isHidden = true
            thumbWidthConstraint.constant = 0
            thumbLeadingSpacing.constant = 0
            thumbView.image = nil
        }

        let showTrailingAccessory = isLoading || item.kind == .image
        titleTrailingToCard.isActive = !showTrailingAccessory
        titleTrailingToChip.isActive = showTrailingAccessory

        if isLoading {
            actionChip.isHidden = true
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
            if item.kind == .image {
                actionChip.isHidden = false
                actionChip.text = "复制"
                actionChip.textColor = accentColor
                actionChip.backgroundColor = accentColor.withAlphaComponent(isDark ? 0.22 : 0.12)
            } else {
                actionChip.isHidden = true
            }
        }
    }

    func setThumbnailIfMatching(id: UUID, image: UIImage?) {
        guard currentItemID == id, let image else { return }
        thumbView.image = image
    }

    private static func formatRelativeTime(_ date: Date) -> String {
        let elapsed = Date().timeIntervalSince(date)
        if elapsed < 45 {
            return "刚刚"
        }
        return relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}
