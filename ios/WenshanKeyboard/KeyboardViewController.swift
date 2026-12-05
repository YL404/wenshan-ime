import UIKit
import os
import WenshanCore

private let keyboardLog = Logger(subsystem: "im.wenshan.ios.keyboard", category: "lifecycle")

/// 键盘扩展入口：生命周期、布局、渲染和按键动作分发。输入语义在 KeyboardModel，
/// 键区触摸和几何在 KeyGridView，往宿主正文写东西在 DocumentWriter。
final class KeyboardViewController: UIInputViewController {
    /// 盖在键区上的面板，同一时间最多一个。
    private enum Overlay {
        case none
        case candidates
        case symbols
    }

    private let model = KeyboardModel()
    private lazy var writer = DocumentWriter { [unowned self] in self.textDocumentProxy }
    private let toolbarBar = ToolbarBar()
    private let candidateBar = CandidateBar()
    private let candidatePanel = CandidatePanel()
    private let symbolPanel = SymbolPanelView()
    private let topBar = UIView()
    private let keyGrid = KeyGridView()
    private let root = UIStackView()
    private let keyPreview = KeyPreviewView()
    private var keyFeedback = UIImpactFeedbackGenerator(style: .medium)
    private let selectionFeedback = UISelectionFeedbackGenerator()
    private var keyFeedbackStyle: UIImpactFeedbackGenerator.FeedbackStyle = .medium
    private var keyFeedbackIntensity: CGFloat? = 0.8
    private let diagnostic = KeyboardDiagnostic()
    private var heightConstraint: NSLayoutConstraint!
    private var topBarHeightConstraint: NSLayoutConstraint!
    private var metrics = KeyboardMetrics.make(screen: .zero, width: 0, isPad: false, isFloating: false)

    private var layer: KeyboardLayer = .letters
    private var overlay: Overlay = .none
    private var candidatePanelItems: [String] = []
    private var lastChinesePunctTap: (at: TimeInterval, text: String)?

    private static let punctuationDoubleTapWindow: TimeInterval = 0.35

    override func loadView() {
        // 原生皮肤：键盘底板交给 UIInputView 的系统材质，不再画自己的背景。
        let inputView = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
        inputView.allowsSelfSizing = false
        inputView.toolbarBar = toolbarBar
        inputView.candidateBar = candidateBar
        inputView.candidatePanel = candidatePanel
        inputView.symbolPanel = symbolPanel
        inputView.keyGrid = keyGrid
        inputView.topBar = topBar
        inputView.rootView = root
        view = inputView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        keyboardLog.info("viewDidLoad")
        // 规则层判断中英文之间要不要补空格，读的是宿主正文里光标前的字符。
        model.contextBefore = { [weak self] in self?.writer.contextBefore ?? "" }
        model.contextAfter = { [weak self] in self?.writer.contextAfter ?? "" }
        buildUI()
        loadEngine()
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (self: KeyboardViewController, _) in
            self.traitsDidChange()
        }
        diagnostic.log("keyboard_loaded", memory: true)
        render()
        diagnostic.log("keyboard_built", memory: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateContext()
        keyFeedback.prepare()
        selectionFeedback.prepare()
        if model.phase != .ready {
            loadEngine()
        } else {
            model.reloadUserDataIfChanged()
            applySettings()
        }
        setOverlay(.none)
        lastChinesePunctTap = nil
        layer = .letters
        configureKeyGrid()
        render()
        diagnostic.log("keyboard_shown", memory: true)
        diagnostic.log("focus_in", memory: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        keyboardLog.info("viewWillDisappear")
        super.viewWillDisappear(animated)
        keyGrid.cancelAllTouches()
        model.flush()
        model.reset()
        writer.clearMarkedText()
        keyPreview.hide()
        lastChinesePunctTap = nil
        setOverlay(.none)
        candidatePanelItems = []
        candidatePanel.setCandidates([])
        candidateBar.setCandidates([])
        diagnostic.log("keyboard_hidden", memory: true)
    }

    override func willTransition(
        to newCollection: UITraitCollection,
        with coordinator: UIViewControllerTransitionCoordinator
    ) {
        super.willTransition(to: newCollection, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.traitsDidChange()
        }
    }

    private func traitsDidChange() {
        candidateBar.setCandidateFont(currentCandidateFont())
        candidatePanel.setFont(currentCandidateFont())
        keyGrid.refreshAppearance()
        keyPreview.refreshAppearance()
        updateKeys()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        diagnostic.log("memory_warning", memory: true)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        // 同一 App 里换输入框只会走到这里，不会重新 viewWillAppear，
        // 回车键的标题和高亮要跟着新输入框的 returnKeyType 走。
        updateContext()
        updateKeys()
        guard !writer.isOwnAsyncChange(preedit: model.preedit) else { return }
        handleExternalChange()
    }

    override func selectionWillChange(_ textInput: UITextInput?) {
        guard !writer.isOwnAsyncChange(preedit: model.preedit) else { return }
        handleExternalChange()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        guard !writer.isOwnAsyncChange(preedit: model.preedit) else { return }
        handleExternalChange()
    }

    override func viewWillTransition(
        to size: CGSize,
        with coordinator: UIViewControllerTransitionCoordinator
    ) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.updateMetrics()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateMetrics()
    }

    /// 宿主改了正文或光标（点到别处、粘贴、App 自己改内容）：只在组合态重置，
    /// render 会顺带清掉 marked text。
    private func handleExternalChange() {
        dismissOverlay(.symbols)
        lastChinesePunctTap = nil
        model.editorDidChange()
        guard model.isComposing else { return }
        model.reset()
        render()
    }

    // MARK: - UI

    private func buildUI() {
        metrics = currentMetrics()

        heightConstraint = view.heightAnchor.constraint(equalToConstant: metrics.totalHeight)
        heightConstraint.priority = .defaultHigh
        heightConstraint.isActive = true

        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBarHeightConstraint = topBar.heightAnchor.constraint(equalToConstant: metrics.candidateHeight)
        topBarHeightConstraint.isActive = true

        toolbarBar.translatesAutoresizingMaskIntoConstraints = false
        candidateBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(toolbarBar)
        topBar.addSubview(candidateBar)
        NSLayoutConstraint.activate([
            toolbarBar.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            toolbarBar.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            toolbarBar.topAnchor.constraint(equalTo: topBar.topAnchor),
            toolbarBar.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            candidateBar.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            candidateBar.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            candidateBar.topAnchor.constraint(equalTo: topBar.topAnchor),
            candidateBar.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
        ])
        candidateBar.isHidden = true

        candidateBar.setCandidateFont(currentCandidateFont())
        candidatePanel.setFont(currentCandidateFont())
        candidateBar.onSelect = { [weak self] index in
            guard let self else { return }
            self.pick(self.model.selectGlobal(index))
        }
        candidateBar.onSelectChar = { [weak self] index, last in
            guard let self else { return }
            self.pick(self.model.selectCharGlobal(index, last: last))
        }
        candidateBar.onLoadMore = { [weak self] currentCount in
            self?.model.moreCandidates(after: currentCount) ?? ([], false)
        }
        candidateBar.onExpand = { [weak self] in
            self?.toggleCandidatePanel()
        }
        candidateBar.onDismiss = { [weak self] in
            self?.playSelectionFeedback()
            self?.setOverlay(.none)
            self?.dismissKeyboard()
        }
        candidateBar.onManage = { [weak self] index, pin in
            self?.manageCandidate(index, pin: pin)
        }
        toolbarBar.onDismiss = { [weak self] in
            self?.playSelectionFeedback()
            self?.setOverlay(.none)
            self?.dismissKeyboard()
        }
        candidateBar.setCandidates([])

        candidatePanel.isHidden = true
        candidatePanel.onSelect = { [weak self] index in
            guard let self else { return }
            self.pick(self.model.selectGlobal(index))
        }
        candidatePanel.onFilterChanged = { [weak self] in
            self?.playSelectionFeedback()
        }
        candidatePanel.menuProvider = { [weak self] index in
            self?.candidateMenu(for: index)
        }

        symbolPanel.isHidden = true
        symbolPanel.onInsert = { [weak self] symbol in
            guard let self else { return }
            self.pick(self.model.insert(symbol))
        }
        symbolPanel.onCategoryChanged = { [weak self] in
            self?.playSelectionFeedback()
        }
        symbolPanel.onClose = { [weak self] in
            self?.playSelectionFeedback()
            self?.dismissOverlay(.symbols)
        }

        keyGrid.delegate = self
        keyGrid.calibratedCenterProvider = { [weak self] letter, rect in
            self?.model.calibratedCenter(for: letter, in: rect) ?? CGPoint(x: rect.midX, y: rect.midY)
        }

        root.axis = .vertical
        root.spacing = metrics.gap
        root.alignment = .fill
        root.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(topBar)
        root.addArrangedSubview(keyGrid)
        view.backgroundColor = .clear
        topBar.backgroundColor = .clear
        view.addSubview(root)
        view.addSubview(candidatePanel)
        view.addSubview(symbolPanel)
        view.addSubview(keyPreview)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),

            candidatePanel.leadingAnchor.constraint(equalTo: keyGrid.leadingAnchor),
            candidatePanel.trailingAnchor.constraint(equalTo: keyGrid.trailingAnchor),
            candidatePanel.topAnchor.constraint(equalTo: keyGrid.topAnchor),
            candidatePanel.bottomAnchor.constraint(equalTo: keyGrid.bottomAnchor),

            symbolPanel.leadingAnchor.constraint(equalTo: keyGrid.leadingAnchor),
            symbolPanel.trailingAnchor.constraint(equalTo: keyGrid.trailingAnchor),
            symbolPanel.topAnchor.constraint(equalTo: keyGrid.topAnchor),
            symbolPanel.bottomAnchor.constraint(equalTo: keyGrid.bottomAnchor),
        ])

        configureKeyGrid()
    }

    private func currentMetrics() -> KeyboardMetrics {
        // viewDidLoad 时还没挂到窗口，先按视图自身大小估；挂上窗口后
        // viewDidLayoutSubviews 会用真实屏幕尺寸重算。
        let screen = view.window?.windowScene?.screen.bounds.size ?? view.bounds.size
        let width = view.bounds.width > 0 ? view.bounds.width : screen.width
        let isPad = traitCollection.userInterfaceIdiom == .pad
        let isFloating = isPad && width < screen.width * 0.9 && width < screen.height
        return KeyboardMetrics.make(
            screen: screen,
            width: width,
            isPad: isPad,
            isFloating: isFloating)
    }

    private func updateMetrics() {
        let next = currentMetrics()
        guard next != metrics else { return }
        metrics = next
        heightConstraint.constant = next.totalHeight
        topBarHeightConstraint.constant = next.candidateHeight
        root.spacing = next.gap
        candidateBar.setCandidateFont(currentCandidateFont())
        candidatePanel.setFont(currentCandidateFont())
        configureKeyGrid()
        view.setNeedsLayout()
    }

    /// 候选字号按 Dynamic Type 缩放，键帽字号固定（键帽触摸目标不随字号变）。
    private func currentCandidateFont() -> UIFont {
        let size = KeyboardSettings.candidateFontSize(
            base: metrics.candidateFontSize, traits: traitCollection,
            isPad: traitCollection.userInterfaceIdiom == .pad)
        return .systemFont(ofSize: size)
    }

    private func configureKeyGrid() {
        keyGrid.configure(
            layer: layer,
            metrics: metrics,
            showsGlobeKey: needsInputModeSwitchKey)
        updateKeys()
    }

    private func showLayer(_ next: KeyboardLayer) {
        setOverlay(.none)
        layer = next
        configureKeyGrid()
        render()
    }

    // MARK: - 面板

    /// 切换盖在键区上的面板：处理显隐、键区交互和旁白焦点。
    private func setOverlay(_ next: Overlay) {
        guard next != overlay else { return }
        if next != .none {
            keyGrid.cancelAllTouches()
        }
        if overlay == .candidates {
            candidateBar.setExpanded(false)
        }
        overlay = next
        candidatePanel.isHidden = next != .candidates
        symbolPanel.isHidden = next != .symbols
        // 面板不画底板时，把键帽一起隐掉，只留 UIInputView 的系统键盘材质。
        // 键区仍占着布局，收起面板后原位恢复。
        keyGrid.alpha = next == .none ? 1 : 0
        keyGrid.accessibilityElementsHidden = next != .none
        keyGrid.isUserInteractionEnabled = next == .none
        let focus: UIView
        switch next {
        case .candidates:
            candidateBar.setExpanded(true)
            focus = candidatePanel
        case .symbols:
            keyPreview.hide()
            focus = symbolPanel
        case .none:
            focus = candidateBar.isHidden ? toolbarBar : candidateBar
        }
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .screenChanged, argument: focus)
        }
    }

    /// 只在指定面板开着时关掉它。
    private func dismissOverlay(_ which: Overlay) {
        if overlay == which {
            setOverlay(.none)
        }
    }

    private func toggleCandidatePanel() {
        if overlay == .candidates {
            playSelectionFeedback()
            setOverlay(.none)
            return
        }
        let all = model.isComposing ? model.allCandidates() : []
        guard !all.isEmpty else {
            dismissOverlay(.symbols)
            return
        }
        playSelectionFeedback()
        candidatePanelItems = all
        candidatePanel.setCandidates(all)
        setOverlay(.candidates)
    }

    /// 候选长按菜单：取首/尾字，以及置顶或删除词条。
    private func candidateMenu(for index: Int) -> UIMenu? {
        guard index < candidatePanelItems.count else { return nil }
        let text = candidatePanelItems[index]
        var actions: [UIMenuElement] = []
        if text.count > 1 {
            actions.append(UIAction(title: "取首字") { [weak self] _ in
                self?.pick(self?.model.selectCharGlobal(index, last: false) ?? .idle)
            })
            actions.append(UIAction(title: "取尾字") { [weak self] _ in
                self?.pick(self?.model.selectCharGlobal(index, last: true) ?? .idle)
            })
        }
        actions.append(UIAction(title: "置顶此候选") { [weak self] _ in
            self?.manageCandidate(index, pin: true)
        })
        actions.append(UIAction(title: "删除此候选", attributes: .destructive) { [weak self] _ in
            self?.manageCandidate(index, pin: false)
        })
        return UIMenu(children: actions)
    }

    /// 候选条用当前页索引，展开面板用全量索引，两者都交给规则层管理。
    private func manageCandidate(_ index: Int, pin: Bool) {
        let text = overlay == .candidates
            ? (candidatePanelItems.indices.contains(index) ? candidatePanelItems[index] : nil)
            : candidateBar.candidate(at: index)
        guard let text else { return }
        guard model.manage(text, pin: pin) else { return }
        playSelectionFeedback()
        if overlay == .candidates {
            let all = model.allCandidates()
            candidatePanelItems = all
            candidatePanel.setCandidates(all)
        }
        render(forceCandidates: true)
    }

    /// 从候选条、全部候选或符号面板选中一项：关面板、触感、上屏。
    private func pick(_ outcome: KeyboardOutcome) {
        lastChinesePunctTap = nil
        setOverlay(.none)
        playSelectionFeedback()
        apply(outcome)
    }

    // MARK: - 按键反馈

    private func playKeyFeedback() {
        UIDevice.current.playInputClick()
        guard hasFullAccess else { return }
        if let intensity = keyFeedbackIntensity {
            keyFeedback.impactOccurred(intensity: intensity)
        } else {
            keyFeedback.impactOccurred()
        }
        keyFeedback.prepare()
    }

    private func playSelectionFeedback() {
        guard hasFullAccess else { return }
        selectionFeedback.selectionChanged()
        selectionFeedback.prepare()
    }

    // MARK: - 引擎和上下文

    private func loadEngine() {
        let directory = AppGroup.keyboardDataDirectory()
        keyboardLog.info("loadEngine data=\(directory.path, privacy: .public)")
        model.load(dataDirectory: directory)
        applySettings()
        if case .failed(let reason) = model.phase {
            keyboardLog.error("engine failed: \(reason, privacy: .public)")
        }
    }

    /// 每次键盘出现把共享偏好应用到规则层和 UI，不重建引擎会话。
    private func applySettings() {
        let startup = KeyboardSettings.startupMode
        model.setMode(startup)
        model.setCandidatePageSize(KeyboardSettings.candidatePageSize)
        model.setSpaceRevertsPunctuation(KeyboardSettings.spaceRevertsPunctuation)
        model.setSmartPunctuation(true)
        let (style, intensity) = KeyboardSettings.hapticStyle()
        if style != keyFeedbackStyle {
            keyFeedback = UIImpactFeedbackGenerator(style: style)
            keyFeedbackStyle = style
        }
        keyFeedbackIntensity = intensity
        diagnostic.isEnabled = KeyboardSettings.diagnosticLog
        candidateBar.setCandidateFont(currentCandidateFont())
        candidatePanel.setFont(currentCandidateFont())
        updateKeys()
        diagnostic.log("preferences_applied", memory: true)
    }

    private func updateContext() {
        model.updateContext(returnKeyType: textDocumentProxy.returnKeyType ?? .default)
    }

    // MARK: - 渲染

    private func render(forceCandidates: Bool = false) {
        writer.setMarkedText(model.isComposing ? model.preedit : "")
        updateTopBar()
        candidateBar.setCandidates(
            model.candidates, hasMore: model.hasNextPage, force: forceCandidates)
        updateKeys()
    }

    private func updateTopBar() {
        let composing = model.isComposing
        toolbarBar.isHidden = composing
        candidateBar.isHidden = !composing

        switch model.phase {
        case .failed(let reason):
            toolbarBar.setStatus("词表加载失败", isError: true, hint: reason)
        case .ready:
            if model.mode == .chinese {
                toolbarBar.setStatus(model.fullWidth ? "中文 · 全角" : "中文 · 半角")
            } else {
                toolbarBar.setStatus("English")
            }
        }

        if !composing {
            dismissOverlay(.candidates)
        }
    }

    private func updateKeys() {
        let chinese = model.mode == .chinese
        let fullWidth = model.fullWidth
        let widthState = fullWidth ? "全角标点" : "半角标点"
        keyGrid.updateDynamicStates(.init(
            shiftTitle: model.shift == .locked ? "⇪" : "⇧",
            shiftActive: model.shift.isActive,
            modeTitle: chinese ? "中" : "英",
            modeSubTitle: fullWidth ? "全" : "半",
            modePullDownPreview: fullWidth ? "半角" : "全角",
            modeAccessibilityLabel: chinese
                ? "中文模式，\(widthState)，点击切换英文"
                : "英文模式，\(widthState)，点击切换中文",
            fullWidthChinese: chinese && fullWidth,
            punctuationTitle: chinese ? "，\n。" : ".\n,",
            punctuationPreview: chinese ? (fullWidth ? "，" : ",") : ".",
            punctuationAccessibilityLabel: chinese ? "逗号，双击句号" : "句号，长按逗号",
            returnTitle: model.returnKeyTitle,
            returnProminent: model.isReturnKeyProminent))
    }

    private func apply(_ outcome: KeyboardOutcome, renderNow: Bool = true) {
        switch outcome {
        case .commit(let text, let deleteBefore, let caretOffset):
            if deleteBefore > 0 { writer.deleteBackward(times: deleteBefore) }
            writer.insert(text)
            if caretOffset != 0 { writer.moveCursor(by: caretOffset) }
            if caretOffset < 0, text.count >= -caretOffset {
                let split = text.index(text.endIndex, offsetBy: caretOffset)
                writer.recordOwnEdit(
                    beforeSuffix: String(text[..<split]),
                    afterPrefix: String(text[split...]))
            } else if caretOffset > 0 {
                writer.recordOwnEdit(beforeSuffix: "", afterPrefix: "")
            } else if !text.isEmpty {
                writer.recordOwnEdit(beforeSuffix: text, afterPrefix: "")
            }
        case .deleteBackward:
            writer.clearRecentOwnEdit()
            writer.deleteBackward()
        case .handled, .idle:
            break
        }
        if renderNow { render() }
    }

    private func delete(times: Int) {
        guard times > 0 else { return }
        for _ in 0..<times {
            apply(model.backspace(), renderNow: false)
        }
        render()
    }

    private func perform(_ action: KeyAction) {
        if action != .punctuateTap {
            lastChinesePunctTap = nil
        }
        switch action {
        case .type(let key):
            apply(model.type(key))
        case .insert(let text):
            apply(model.insert(text))
        case .punctuate(let ch):
            apply(model.punctuate(ch))
        case .punctuateTap:
            handlePunctuationTap()
        case .space:
            apply(model.space())
        case .returnKey:
            apply(model.returnKey())
        case .newline:
            apply(.commit("\n"))
        case .backspace:
            apply(model.backspace())
        case .backspaceSyllable:
            apply(model.backspaceSyllable())
        case .clearPreedit:
            apply(model.clearPreedit())
        case .deleteBackward(let times):
            delete(times: times)
        case .moveCursor(let steps):
            guard steps != 0 else { return }
            writer.clearRecentOwnEdit()
            writer.moveCursor(by: steps)
        case .shift:
            model.shiftTapped()
            render()
        case .toggleMode:
            let outcome = model.toggleMode()
            if KeyboardSettings.rememberMode {
                KeyboardSettings.lastMode = model.mode == .chinese ? "chinese" : "english"
            }
            apply(outcome)
        case .toggleFullWidth:
            apply(model.toggleFullWidth())
        case .showNumbers:
            showLayer(.numbers)
        case .showLetters:
            showLayer(.letters)
        case .showSymbols:
            setOverlay(.symbols)
        case .nextInputMode:
            advanceToNextInputMode()
        }
    }

    private func handlePunctuationTap() {
        guard model.mode == .chinese else {
            lastChinesePunctTap = nil
            apply(model.punctuate("."))
            return
        }
        let now = Date.timeIntervalSinceReferenceDate
        if let last = lastChinesePunctTap,
           now - last.at < Self.punctuationDoubleTapWindow,
           !model.isComposing,
           writer.contextBefore.hasSuffix(last.text) {
            lastChinesePunctTap = nil
            writer.deleteBackward(times: last.text.count)
            apply(model.punctuate("."))
            return
        }
        let outcome = model.punctuate(",")
        apply(outcome)
        if case .commit(let text, _, let caretOffset) = outcome,
           caretOffset == 0,
           let lastChar = text.last,
           lastChar == "，" || lastChar == "," {
            lastChinesePunctTap = (now, String(lastChar))
        } else {
            lastChinesePunctTap = nil
        }
    }
}

extension KeyboardViewController: KeyGridDelegate {
    var isComposing: Bool { model.isComposing }
    var isChineseMode: Bool { model.mode == .chinese }
    var currentReturnKeyType: UIReturnKeyType { model.returnKeyType }

    func keyGrid(_ grid: KeyGridView, didPerform action: KeyAction) {
        perform(action)
    }

    func keyGrid(_ grid: KeyGridView, didRecordTouchPoint point: KeyPoint, for letter: UInt8) {
        model.setTouchPoint(letter, point)
    }

    func keyGridDidTriggerKeyFeedback(_ grid: KeyGridView) {
        playKeyFeedback()
    }

    func keyGridDidTriggerSelectionFeedback(_ grid: KeyGridView) {
        playSelectionFeedback()
    }

    func keyGrid(
        _ grid: KeyGridView,
        showPreview text: String,
        forKeyFrame frameInGrid: CGRect,
        highlighted: Bool,
        preferAbove: Bool
    ) {
        let frameInView = grid.convert(frameInGrid, to: view)
        keyPreview.show(
            text: text,
            keyFrame: frameInView,
            cornerRadius: metrics.keyCornerRadius,
            font: .systemFont(ofSize: metrics.keyFontSize + 5, weight: .regular),
            highlighted: highlighted,
            preferAbove: preferAbove,
            in: view)
    }

    func keyGridHidePreview(_ grid: KeyGridView) {
        keyPreview.hide()
    }

    func keyGrid(_ grid: KeyGridView, didUpdateLetterFrames frames: [KeyFrame?]) {
        model.setKeyFrames(frames)
    }
}

/// 键盘根视图：
/// 1. 遵循 `UIInputViewAudioFeedback` 开启系统原生按键音；
/// 2. 把顶栏外缘和键区外缘的几像素留白触摸分别转给候选条和键区，消除边缘死区。
private final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    weak var toolbarBar: ToolbarBar?
    weak var candidateBar: CandidateBar?
    weak var candidatePanel: CandidatePanel?
    weak var symbolPanel: SymbolPanelView?
    weak var keyGrid: KeyGridView?
    weak var topBar: UIView?
    weak var rootView: UIView?

    var enableInputClicksWhenVisible: Bool { true }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let candidateBar,
           let target = candidateBar.hitTarget(for: convert(point, to: candidateBar), with: event) {
            return target
        }
        if let toolbarBar,
           let target = toolbarBar.hitTarget(for: convert(point, to: toolbarBar), with: event) {
            return target
        }
        let hit = super.hitTest(point, with: event)
        if hit == nil || hit === self || hit === rootView || hit === topBar {
            if let candidatePanel,
               !candidatePanel.isHidden,
               let target = candidatePanel.hitTarget(for: convert(point, to: candidatePanel), with: event) {
                return target
            }
            if let symbolPanel,
               !symbolPanel.isHidden,
               let target = symbolPanel.hitTarget(for: convert(point, to: symbolPanel), with: event) {
                return target
            }
            if let keyGrid,
               keyGrid.isUserInteractionEnabled,
               keyGrid.alpha > 0.01 {
                let gridPoint = convert(point, to: keyGrid)
                if keyGrid.point(inside: gridPoint, with: event) {
                    return keyGrid
                }
            }
        }
        return hit
    }
}
