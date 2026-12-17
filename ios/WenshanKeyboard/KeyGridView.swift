import UIKit
import WenshanCore

/// 键区宿主回调：接收按键动作、落点、触感与气泡预览通知。
@MainActor
protocol KeyGridDelegate: AnyObject {
    var isComposing: Bool { get }
    var isChineseMode: Bool { get }
    var currentReturnKeyType: UIReturnKeyType { get }
    func keyGrid(_ grid: KeyGridView, didPerform action: KeyAction)
    func keyGrid(_ grid: KeyGridView, didRecordTouchPoint point: KeyPoint, for letter: UInt8)
    func keyGridDidTriggerKeyFeedback(_ grid: KeyGridView)
    func keyGridDidTriggerSelectionFeedback(_ grid: KeyGridView)
    func keyGrid(
        _ grid: KeyGridView,
        showPreview text: String,
        forKeyFrame frameInGrid: CGRect,
        highlighted: Bool,
        preferAbove: Bool)
    func keyGridHidePreview(_ grid: KeyGridView)
    func keyGrid(_ grid: KeyGridView, didUpdateLetterFrames frames: [KeyFrame?])
}

/// 统一接管整个键区触摸与渲染的容器：
/// - 单视图处理全部 `UITouch`，按最近键几何命中，彻底消除键缝和边缘死区；
/// - 字母、标点、组合态空格在 `touchesBegan` 0ms 即时提交，消除抬手延迟和阻塞队列；
/// - 多指快打（Rollover）时自动先提交未抬手的延迟键（如上排带下拉数字的字母），顺序不乱；
/// - 内置组合态字母边界保护、空格键触控板移光标、删除键长按按音节退与左滑清组合。
final class KeyGridView: UIView {
    weak var delegate: KeyGridDelegate?

    private struct KeySlot {
        var row: Int
        var col: Int
        var spec: KeySpec
        var frame: CGRect
        let view: KeyCapView
    }

    @MainActor
    private final class ActiveTouch {
        let id: ObjectIdentifier
        let keyIndex: Int
        let startPoint: CGPoint
        var lastPoint: CGPoint
        var committed = false
        var didLongPress = false
        var isPullDownActive = false
        var isTrackpad = false
        var isDeleteDrag = false
        var didClearPreeditSwipe = false
        var trackpadAccumulator: CGFloat = 0
        var lastTrackpadTime: TimeInterval = 0
        var lastTrackpadDirection = 0
        var lastCursorFeedbackTime: TimeInterval = 0
        var lastDragStep = 0
        var longPressTimer: Timer?
        var repeatDelayTimer: Timer?
        var repeatTimer: Timer?

        init(id: ObjectIdentifier, keyIndex: Int, startPoint: CGPoint) {
            self.id = id
            self.keyIndex = keyIndex
            self.startPoint = startPoint
            self.lastPoint = startPoint
        }

        func invalidateTimers() {
            longPressTimer?.invalidate()
            longPressTimer = nil
            repeatDelayTimer?.invalidate()
            repeatDelayTimer = nil
            repeatTimer?.invalidate()
            repeatTimer = nil
        }

        func invalidateRepeatTimers() {
            repeatDelayTimer?.invalidate()
            repeatDelayTimer = nil
            repeatTimer?.invalidate()
            repeatTimer = nil
        }
    }

    struct DynamicKeyState: Equatable {
        var shiftSymbolName: String
        var shiftActive: Bool
        var modeTitle: String
        var modeSubTitle: String
        var modePullDownPreview: String
        var modeAccessibilityLabel: String
        var fullWidthChinese: Bool
        var punctuationTitle: String
        var punctuationPreview: String
        var punctuationAccessibilityLabel: String
        var returnTitle: String
        var returnProminent: Bool
    }

    @MainActor
    private final class LayerBundle {
        let container: UIView
        var rowSpecs: [KeyRowSpec]
        var slots: [KeySlot]
        var rowRanges: [Range<Int>]
        var lastLaidOutBounds: CGRect = .zero
        var lastDynamicState: DynamicKeyState?

        init(container: UIView, rowSpecs: [KeyRowSpec], slots: [KeySlot], rowRanges: [Range<Int>]) {
            self.container = container
            self.rowSpecs = rowSpecs
            self.slots = slots
            self.rowRanges = rowRanges
        }
    }

    private var metrics = KeyboardMetrics.make(screen: .zero, width: 0, isPad: false, isFloating: false)
    private var layerKind: KeyboardLayer = .letters
    private var cachedMetrics: KeyboardMetrics?
    private var cachedShowsGlobeKey: Bool?
    private var layerCache: [KeyboardLayer: LayerBundle] = [:]
    private var currentLayer: LayerBundle?
    private var activeTouches: [ActiveTouch] = []
    private var previewTouchID: ObjectIdentifier?
    private var trackpadActive = false

    private var rowSpecs: [KeyRowSpec] { currentLayer?.rowSpecs ?? [] }
    private var slots: [KeySlot] {
        get { currentLayer?.slots ?? [] }
        set { currentLayer?.slots = newValue }
    }
    private var rowRanges: [Range<Int>] { currentLayer?.rowRanges ?? [] }

    /// 供第二期盲打热区校准注入的按字母归一化偏移（可选）。
    var calibratedCenterProvider: ((UInt8, CGRect) -> CGPoint)?

    private static let pullDownThreshold: CGFloat = 16
    private static let bottomRowPullDownThreshold: CGFloat = 13
    private static let pullDownCancelThreshold: CGFloat = 2
    private static let spaceLongPressDelay: TimeInterval = 0.36
    private static let spaceLongPressMaxVerticalDrift: CGFloat = 36
    private static let defaultLongPressDelay: TimeInterval = 0.42
    private static let deleteRepeatDelay: TimeInterval = 0.25
    private static let deleteRepeatInterval: TimeInterval = 0.065
    private static let deleteClearPreeditDistance: CGFloat = 28
    private static let deleteDragStep: CGFloat = 18
    private static let cursorDragStep: CGFloat = 15.5
    private static let cursorDirectionHysteresis: CGFloat = 4
    private static let cursorSlowSpeed: CGFloat = 160
    private static let cursorFastSpeed: CGFloat = 540
    private static let cursorMaxSpeedGain: CGFloat = 1.8
    private static let cursorFeedbackMinInterval: TimeInterval = 0.045

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            cancelAllTouches()
        }
    }

    // MARK: - 配置与动态状态更新

    func configure(layer: KeyboardLayer, metrics: KeyboardMetrics, showsGlobeKey: Bool) {
        let geometryChanged = cachedMetrics != metrics || cachedShowsGlobeKey != showsGlobeKey
        if geometryChanged {
            cancelAllTouches()
            for bundle in layerCache.values {
                bundle.container.removeFromSuperview()
            }
            layerCache.removeAll()
            currentLayer = nil
            cachedMetrics = metrics
            cachedShowsGlobeKey = showsGlobeKey
            self.metrics = metrics
        } else if layer == layerKind, currentLayer != nil {
            return
        } else {
            cancelAllTouches()
            currentLayer?.container.isHidden = true
        }

        self.layerKind = layer
        if let cached = layerCache[layer] {
            cached.container.isHidden = false
            currentLayer = cached
            if cached.lastLaidOutBounds != bounds {
                setNeedsLayout()
            } else if layer == .letters {
                reportLetterGeometry()
            }
        } else {
            let specs = KeyLayoutBuilder(metrics: metrics, showsGlobeKey: showsGlobeKey).build(layer)
            let bundle = buildLayerBundle(rowSpecs: specs)
            addSubview(bundle.container)
            layerCache[layer] = bundle
            currentLayer = bundle
            setNeedsLayout()
        }
    }

    func updateDynamicStates(_ state: DynamicKeyState) {
        guard let currentLayer, currentLayer.lastDynamicState != state else { return }
        currentLayer.lastDynamicState = state
        for i in currentLayer.slots.indices {
            if let letter = currentLayer.slots[i].spec.keyLetter {
                let base = String(UnicodeScalar(letter))
                let displayed = state.shiftActive ? base.uppercased() : base
                if currentLayer.slots[i].spec.title != displayed {
                    currentLayer.slots[i].spec.title = displayed
                    currentLayer.slots[i].spec.previewText = displayed
                    currentLayer.slots[i].view.setTitle(displayed)
                }
            }
            if let pullDown = currentLayer.slots[i].spec.letterPullDown {
                let badge = pullDown.badge(fullWidthChinese: state.fullWidthChinese)
                if currentLayer.slots[i].spec.pullDownText != badge {
                    let preview = pullDown.preview(fullWidthChinese: state.fullWidthChinese)
                    currentLayer.slots[i].spec.pullDownText = badge
                    currentLayer.slots[i].spec.pullDownPreviewText = preview
                    currentLayer.slots[i].spec.accessibilityHint = "下拉输入 \(preview)"
                    currentLayer.slots[i].view.setSubTitle(badge)
                    currentLayer.slots[i].view.accessibilityHint = currentLayer.slots[i].spec.accessibilityHint
                }
            }
            switch currentLayer.slots[i].spec.identifier {
            case "key_shift":
                currentLayer.slots[i].spec.systemImageName = state.shiftSymbolName
                currentLayer.slots[i].view.setSystemImage(state.shiftSymbolName)
                currentLayer.slots[i].view.setActive(state.shiftActive)
            case "key_mode":
                currentLayer.slots[i].spec.title = state.modeTitle
                currentLayer.slots[i].spec.pullDownText = state.modeSubTitle
                currentLayer.slots[i].spec.pullDownPreviewText = state.modePullDownPreview
                currentLayer.slots[i].view.setTitle(state.modeTitle)
                currentLayer.slots[i].view.setSubTitle(state.modeSubTitle)
                currentLayer.slots[i].view.accessibilityLabel = state.modeAccessibilityLabel
            case "key_punctuation":
                currentLayer.slots[i].spec.title = state.punctuationTitle
                currentLayer.slots[i].spec.previewText = state.punctuationPreview
                currentLayer.slots[i].view.setTitle(state.punctuationTitle)
                currentLayer.slots[i].view.accessibilityLabel = state.punctuationAccessibilityLabel
            case "key_return":
                currentLayer.slots[i].spec.title = state.returnTitle
                currentLayer.slots[i].view.setTitle(state.returnTitle)
                currentLayer.slots[i].view.accessibilityLabel = state.returnTitle
                currentLayer.slots[i].view.setActive(state.returnProminent)
            default:
                break
            }
        }
    }

    func refreshAppearance() {
        for bundle in layerCache.values {
            for slot in bundle.slots {
                slot.view.refreshAppearance()
            }
        }
    }

    /// 键盘切页、收起或切面板时取消所有活跃触摸和定时器。
    func cancelAllTouches() {
        for active in activeTouches {
            active.invalidateTimers()
            if slots.indices.contains(active.keyIndex) {
                slots[active.keyIndex].view.setPressed(false)
            }
        }
        activeTouches.removeAll()
        previewTouchID = nil
        if trackpadActive {
            setTrackpadDimmed(false, exceptKeyIndex: nil)
        }
        delegate?.keyGridHidePreview(self)
    }

    // MARK: - 键帽构建与手工几何布局

    private func buildLayerBundle(rowSpecs: [KeyRowSpec]) -> LayerBundle {
        let container = UIView()
        container.isUserInteractionEnabled = false
        container.backgroundColor = .clear

        var builtSlots: [KeySlot] = []
        var builtRanges: [Range<Int>] = []

        for (rowIndex, row) in rowSpecs.enumerated() {
            let start = builtSlots.count
            for (colIndex, spec) in row.keys.enumerated() {
                let cap = KeyCapView(
                    spec: spec,
                    font: font(for: spec.fontKind),
                    subFontSize: max(10, round(metrics.keyFontSize * 0.44)),
                    cornerRadius: metrics.keyCornerRadius)
                cap.onAccessibilityActivate = { [weak self] in
                    guard let self else { return }
                    self.delegate?.keyGridDidTriggerKeyFeedback(self)
                    self.delegate?.keyGrid(self, didPerform: spec.action)
                }
                container.addSubview(cap)
                builtSlots.append(KeySlot(row: rowIndex, col: colIndex, spec: spec, frame: .zero, view: cap))
            }
            builtRanges.append(start..<builtSlots.count)
        }
        return LayerBundle(container: container, rowSpecs: rowSpecs, slots: builtSlots, rowRanges: builtRanges)
    }

    private func font(for kind: KeySpec.FontKind) -> UIFont {
        switch kind {
        case .letter: return .systemFont(ofSize: metrics.keyFontSize)
        case .function: return .systemFont(ofSize: max(15, metrics.keyFontSize - 6))
        case .small: return .systemFont(ofSize: max(11, metrics.keyFontSize - 9))
        case .number: return .systemFont(ofSize: metrics.keyFontSize + 1)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let currentLayer,
              bounds.width > 0, bounds.height > 0, !currentLayer.rowSpecs.isEmpty
        else { return }
        currentLayer.container.frame = bounds
        if bounds == currentLayer.lastLaidOutBounds { return }
        currentLayer.lastLaidOutBounds = bounds

        let rowCount = CGFloat(currentLayer.rowSpecs.count)
        let rowGap = metrics.rowGap
        let colGap = metrics.gap
        let rowHeight = max(24, (bounds.height - rowGap * (rowCount - 1)) / rowCount)

        for (rowIndex, rowSpec) in currentLayer.rowSpecs.enumerated() {
            let range = currentLayer.rowRanges[rowIndex]
            let count = range.count
            guard count > 0 else { continue }
            let y = CGFloat(rowIndex) * (rowHeight + rowGap)
            let inset = rowSpec.horizontalInset
            let availableWidth = max(0, bounds.width - inset * 2)
            let totalGap = colGap * CGFloat(max(0, count - 1))
            let usableWidth = max(0, availableWidth - totalGap)

            let widths = resolveWidths(for: rowSpec.keys, usableWidth: usableWidth)
            var x = inset
            for offset in 0..<count {
                let slotIndex = range.lowerBound + offset
                let w = widths[offset]
                let rect = CGRect(x: x, y: y, width: w, height: rowHeight)
                currentLayer.slots[slotIndex].frame = rect
                currentLayer.slots[slotIndex].view.frame = rect
                x += w + colGap
            }
        }

        reportLetterGeometry()
    }

    private func resolveWidths(for keys: [KeySpec], usableWidth: CGFloat) -> [CGFloat] {
        var fixedSum: CGFloat = 0
        var equalCount = 0
        var flexCount = 0
        for key in keys {
            switch key.widthRule {
            case .fixed(let w): fixedSum += w
            case .equal: equalCount += 1
            case .flexible: flexCount += 1
            }
        }

        // 窄屏兜底：保留弹性键最小宽度，按比例压缩固定键。
        let minFlexTotal: CGFloat = CGFloat(flexCount) * 52 + CGFloat(equalCount) * 24
        let fixedScale: CGFloat
        if fixedSum > 0, fixedSum + minFlexTotal > usableWidth {
            fixedScale = max(0.5, (usableWidth - minFlexTotal) / fixedSum)
        } else {
            fixedScale = 1
        }

        let scaledFixedSum = fixedSum * fixedScale
        let remaining = max(0, usableWidth - scaledFixedSum)
        let equalOrFlexCount = equalCount + flexCount
        let share = equalOrFlexCount > 0 ? remaining / CGFloat(equalOrFlexCount) : 0

        return keys.map { key in
            switch key.widthRule {
            case .fixed(let w): return w * fixedScale
            case .equal, .flexible: return share
            }
        }
    }

    private func reportLetterGeometry() {
        guard layerKind == .letters, bounds.width > 0 else { return }
        var frames: [KeyFrame?] = Array(repeating: nil, count: 26)
        for slot in slots {
            guard let letter = slot.spec.keyLetter,
                  slot.frame.width > 0, slot.frame.height > 0
            else { continue }
            let idx = Int(letter - UInt8(ascii: "a"))
            frames[idx] = KeyFrame(
                x: slot.frame.minX,
                y: slot.frame.minY,
                width: slot.frame.width,
                height: slot.frame.height)
        }
        guard frames.allSatisfy({ $0 != nil }) else { return }
        delegate?.keyGrid(self, didUpdateLetterFrames: frames)
    }

    // MARK: - 零死区命中与边界保护

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // 顶部只做轻微扩展，绝不侵入上方顶栏（候选条/工具栏）的触摸热区。
        let hitRect = CGRect(
            x: -10,
            y: -2,
            width: bounds.width + 20,
            height: bounds.height + 12)
        return hitRect.contains(point)
    }

    private func nearestKeyIndex(at point: CGPoint) -> Int? {
        guard !slots.isEmpty else { return nil }
        let hitBounds = CGRect(
            x: -12,
            y: -6,
            width: bounds.width + 24,
            height: bounds.height + 20)
        guard hitBounds.contains(point) else { return nil }

        // 第一步：如果在字母层且挂了热区校准，优先对字母键按校准中心比距；
        // 否则先命中可见矩形，再对缝隙按最近边距离兜底。
        var bestIndex: Int?
        var bestDistSq = CGFloat.greatestFiniteMagnitude

        for (index, slot) in slots.enumerated() {
            let f = slot.frame
            guard f.width > 0, f.height > 0 else { continue }
            if f.contains(point) {
                bestIndex = index
                bestDistSq = 0
                break
            }
            let clampedX = min(max(point.x, f.minX), f.maxX)
            let clampedY = min(max(point.y, f.minY), f.maxY)
            let dx = point.x - clampedX
            let dy = point.y - clampedY
            let distSq = dx * dx + dy * dy
            if distSq < bestDistSq {
                bestDistSq = distSq
                bestIndex = index
            }
        }

        guard var chosen = bestIndex else { return nil }

        // 第二步：字母层热区校准微调（仅当点落在字母行内部或缝隙且有校准偏移时）。
        if layerKind == .letters, let centerProvider = calibratedCenterProvider {
            let chosenSlot = slots[chosen]
            if chosenSlot.spec.keyLetter != nil {
                var calibratedBest = chosen
                var calibratedDistSq = CGFloat.greatestFiniteMagnitude
                for (index, slot) in slots.enumerated() {
                    guard let letter = slot.spec.keyLetter else { continue }
                    let center = centerProvider(letter, slot.frame)
                    let dx = (point.x - center.x) / max(slot.frame.width, 1)
                    let dy = (point.y - center.y) / max(slot.frame.height, 1)
                    let d2 = dx * dx + dy * dy
                    if d2 < calibratedDistSq {
                        calibratedDistSq = d2
                        calibratedBest = index
                    }
                }
                chosen = calibratedBest
            }
        }

        // 第三步：字母层边界保护（防误触底行与删除/Shift 缝隙）。
        if layerKind == .letters, rowRanges.count == 4 {
            chosen = applyLetterBoundaryProtection(chosen, point: point)
        }
        return chosen
    }

    private func applyLetterBoundaryProtection(_ index: Int, point: CGPoint) -> Int {
        let slot = slots[index]
        let isComposing = delegate?.isComposing ?? false
        let row2 = rowRanges[2]
        guard row2.count >= 3 else { return index }
        let zIndex = row2.lowerBound + 1
        let mIndex = row2.upperBound - 2
        let zFrame = slots[zIndex].frame
        let mFrame = slots[mIndex].frame

        // 落在底行上缘与 z..m 之间的缝隙（未落入底行键帽可视面内）时，优先救回对应字母，
        // 避免打字误碰缝隙，同时绝不侵入底行标点键/空格键自身可点区域。
        if slot.row == 3, !slot.frame.contains(point),
           point.x >= zFrame.minX - 8, point.x <= mFrame.maxX + 8 {
            let rowGap = max(0, slot.frame.minY - zFrame.maxY)
            let desired: CGFloat = slot.spec.action == .returnKey
                ? (isComposing ? 8 : 5)
                : (isComposing ? 9 : 6)
            let allowance = min(desired, rowGap * (isComposing ? 0.85 : 0.6))
            if point.y <= zFrame.maxY + allowance {
                var bestLetter = zIndex
                var bestDx = CGFloat.greatestFiniteMagnitude
                for candidate in zIndex...mIndex {
                    let f = slots[candidate].frame
                    let dx: CGFloat
                    if point.x < f.minX {
                        dx = f.minX - point.x
                    } else if point.x > f.maxX {
                        dx = point.x - f.maxX
                    } else {
                        dx = 0
                    }
                    if dx < bestDx {
                        bestDx = dx
                        bestLetter = candidate
                    }
                }
                return bestLetter
            }
        }

        // 落在删除键外缘缝隙（未落到删除键可视面内）时，优先救回 l 或 m。
        if slot.spec.action == .backspace, !slot.frame.contains(point) {
            let lIndex = rowRanges[1].upperBound - 1
            let lFrame = slots[lIndex].frame
            if point.y <= lFrame.maxY + (isComposing ? 9 : 6), point.x <= lFrame.maxX + 6 {
                return lIndex
            }
            if point.x <= mFrame.maxX + (isComposing ? 10 : 6) {
                return mIndex
            }
        }

        // 落在 Shift 外缘缝隙（未落到 Shift 可视面内）时，优先救回 a 或 z。
        if slot.spec.action == .shift, !slot.frame.contains(point) {
            let aIndex = rowRanges[1].lowerBound
            let aFrame = slots[aIndex].frame
            if point.y <= aFrame.maxY + (isComposing ? 9 : 6), point.x >= aFrame.minX - 6 {
                return aIndex
            }
            if point.x >= zFrame.minX - (isComposing ? 10 : 6) {
                return zIndex
            }
        }

        return index
    }

    // MARK: - Touch-Down 0ms 即时提交与多指 Rollover

    private func shouldCommitOnTouchDown(_ spec: KeySpec) -> Bool {
        if spec.pullDownAction != nil {
            return false
        }
        let isComposing = delegate?.isComposing ?? false
        let isChinese = delegate?.isChineseMode ?? true
        switch spec.action {
        case .type, .insert, .shift, .toggleMode, .showLetters, .showSymbols, .nextInputMode, .backspace:
            return true
        case .space:
            return isComposing
        case .returnKey:
            return isComposing || (delegate?.currentReturnKeyType ?? .default) == .default
        case .punctuateTap:
            return isChinese
        case .showNumbers:
            return false
        default:
            return false
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let ordered = touches.count > 1
            ? touches.sorted { $0.timestamp < $1.timestamp }
            : Array(touches)
        for touch in ordered {
            handleTouchBegan(touch)
        }
    }

    private func handleTouchBegan(_ touch: UITouch) {
        let point = touch.location(in: self)
        guard let keyIndex = nearestKeyIndex(at: point) else { return }

        // 多指 Rollover：若前一指按着未提交的延迟打字键（如上排带下拉数字的字母），
        // 新手指落下时先按顺序提交前一指，保证连打 0 阻塞且不乱序。
        flushDeferredTypingTouches()

        let slot = slots[keyIndex]
        let spec = slot.spec
        let active = ActiveTouch(id: ObjectIdentifier(touch), keyIndex: keyIndex, startPoint: point)
        activeTouches.append(active)

        slot.view.setPressed(true)
        if let letter = spec.keyLetter {
            delegate?.keyGrid(self, didRecordTouchPoint: KeyPoint(x: point.x, y: point.y), for: letter)
        }
        delegate?.keyGridDidTriggerKeyFeedback(self)
        showPreviewIfNeeded(for: active, pullDown: false)

        if shouldCommitOnTouchDown(spec) {
            active.committed = true
            delegate?.keyGrid(self, didPerform: spec.action)
            if spec.action == .backspace {
                scheduleDeleteRepeat(for: active)
            }
        } else {
            scheduleLongPressIfNeeded(for: active, spec: spec)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let active = activeTouches.first(where: { $0.id == id }) else { continue }
            handleTouchMoved(touch, active: active)
        }
    }

    private func handleTouchMoved(_ touch: UITouch, active: ActiveTouch) {
        let previous = active.lastPoint
        let current = touch.location(in: self)
        active.lastPoint = current
        let dx = current.x - active.startPoint.x
        let dy = current.y - active.startPoint.y
        let spec = slots[active.keyIndex].spec

        // 1. 空格键触控板模式（仅长按进入，增量累加 + 速度曲线 + 换向迟滞，慢移精准、快划顺手）
        if spec.action == .space, !active.committed {
            if active.isTrackpad {
                let now = touch.timestamp
                let deltaX = current.x - previous.x
                let dt = active.lastTrackpadTime > 0 ? max(0.004, now - active.lastTrackpadTime) : 0.016
                active.lastTrackpadTime = now

                let speed = abs(deltaX) / CGFloat(dt)
                let gain: CGFloat
                if speed <= Self.cursorSlowSpeed {
                    gain = 1
                } else {
                    let t = min(1, (speed - Self.cursorSlowSpeed) / (Self.cursorFastSpeed - Self.cursorSlowSpeed))
                    gain = 1 + t * (Self.cursorMaxSpeedGain - 1)
                }

                active.trackpadAccumulator += deltaX * gain
                let steps = consumeTrackpadSteps(for: active)
                if steps != 0 {
                    delegate?.keyGrid(self, didPerform: .moveCursor(steps))
                    if now - active.lastCursorFeedbackTime >= Self.cursorFeedbackMinInterval {
                        active.lastCursorFeedbackTime = now
                        delegate?.keyGridDidTriggerSelectionFeedback(self)
                    }
                }
                return
            }
        }

        // 2. 下拉快捷动作（数字、常用符号、底行全半角切换）
        if spec.pullDownAction != nil, !active.committed {
            let isBottomRow = slots[active.keyIndex].row == rowRanges.count - 1
            let threshold = isBottomRow ? Self.bottomRowPullDownThreshold : Self.pullDownThreshold
            let slopeRatio: CGFloat = isBottomRow ? 0.8 : 0.9
            if !active.isPullDownActive {
                if dy >= threshold, dy > abs(dx) * slopeRatio {
                    active.isPullDownActive = true
                    active.invalidateTimers()
                    delegate?.keyGridDidTriggerSelectionFeedback(self)
                    showPreviewIfNeeded(for: active, pullDown: true)
                }
            } else if dy < Self.pullDownCancelThreshold {
                active.isPullDownActive = false
                showPreviewIfNeeded(for: active, pullDown: false)
            }
            return
        }

        // 3. 删除键左滑：组合态一次清空整段编码，非组合态按步长连删
        if spec.action == .backspace {
            if delegate?.isComposing == true {
                if !active.didClearPreeditSwipe, dx <= -Self.deleteClearPreeditDistance, abs(dx) > abs(dy) * 1.2 {
                    active.didClearPreeditSwipe = true
                    active.invalidateRepeatTimers()
                    delegate?.keyGridDidTriggerSelectionFeedback(self)
                    delegate?.keyGrid(self, didPerform: .clearPreedit)
                }
            } else if !active.didClearPreeditSwipe {
                if !active.isDeleteDrag, dx <= -Self.deleteDragStep, abs(dx) > abs(dy) {
                    active.isDeleteDrag = true
                    active.invalidateRepeatTimers()
                }
                if active.isDeleteDrag {
                    let step = Int(dx / Self.deleteDragStep)
                    if step < active.lastDragStep {
                        let count = active.lastDragStep - step
                        active.lastDragStep = step
                        delegate?.keyGrid(self, didPerform: .deleteBackward(count))
                    } else if step > active.lastDragStep {
                        active.lastDragStep = step
                    }
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            finishTouch(touch, cancelled: false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            finishTouch(touch, cancelled: true)
        }
    }

    private func finishTouch(_ touch: UITouch, cancelled: Bool) {
        let id = ObjectIdentifier(touch)
        guard let idx = activeTouches.firstIndex(where: { $0.id == id }) else { return }
        let active = activeTouches.remove(at: idx)
        active.invalidateTimers()

        let keyIndex = active.keyIndex
        if slots.indices.contains(keyIndex) {
            let stillHeld = activeTouches.contains { $0.keyIndex == keyIndex }
            if !stillHeld {
                slots[keyIndex].view.setPressed(false)
            }
        }
        if active.isTrackpad {
            setTrackpadDimmed(false, exceptKeyIndex: nil)
        }
        if previewTouchID == id {
            previewTouchID = nil
            delegate?.keyGridHidePreview(self)
        }

        guard !cancelled, !active.committed, !active.didLongPress, !active.isTrackpad,
              slots.indices.contains(keyIndex)
        else { return }

        let spec = slots[keyIndex].spec
        if active.isPullDownActive, let pullAction = spec.pullDownAction {
            delegate?.keyGrid(self, didPerform: pullAction)
            return
        }

        // 抬手提交延迟键：只要没明显滑出键帽宽松边界（防快打拇指自然偏移丢键），就执行动作。
        let endPoint = touch.location(in: self)
        let looseFrame = slots[keyIndex].frame.insetBy(dx: -28, dy: -28)
        if looseFrame.contains(endPoint) || spec.keyLetter != nil {
            delegate?.keyGrid(self, didPerform: spec.action)
        }
    }

    private func flushDeferredTypingTouches() {
        for active in activeTouches
        where !active.committed && !active.didLongPress && !active.isTrackpad && !active.isPullDownActive {
            guard slots.indices.contains(active.keyIndex) else { continue }
            let spec = slots[active.keyIndex].spec
            switch spec.action {
            case .type, .punctuateTap, .space, .toggleMode:
                active.committed = true
                active.invalidateTimers()
                delegate?.keyGrid(self, didPerform: spec.action)
            default:
                break
            }
        }
    }

    // MARK: - 定时器与反馈

    private func scheduleLongPressIfNeeded(for active: ActiveTouch, spec: KeySpec) {
        let touchID = active.id
        if spec.action == .space {
            let timer = Timer(timeInterval: Self.spaceLongPressDelay, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          let active = self.activeTouches.first(where: { $0.id == touchID }),
                          !active.committed, !active.isTrackpad,
                          !(self.delegate?.isComposing ?? false),
                          abs(active.lastPoint.y - active.startPoint.y) <= Self.spaceLongPressMaxVerticalDrift
                    else { return }
                    self.activateTrackpad(for: active)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            active.longPressTimer = timer
            return
        }

        guard let longAction = spec.longPressAction else { return }
        let timer = Timer(timeInterval: Self.defaultLongPressDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      let active = self.activeTouches.first(where: { $0.id == touchID }),
                      !active.committed, !active.isPullDownActive
                else { return }
                if !self.canPerformLongPress(longAction) { return }
                active.didLongPress = true
                self.delegate?.keyGridDidTriggerSelectionFeedback(self)
                self.delegate?.keyGrid(self, didPerform: longAction)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        active.longPressTimer = timer
    }

    private func canPerformLongPress(_ action: KeyAction) -> Bool {
        switch action {
        case .punctuate(","):
            return !(delegate?.isChineseMode ?? true)
        case .newline:
            return !(delegate?.isComposing ?? false) && (delegate?.currentReturnKeyType ?? .default) != .default
        default:
            return true
        }
    }

    private func scheduleDeleteRepeat(for active: ActiveTouch) {
        let touchID = active.id
        let delayTimer = Timer(timeInterval: Self.deleteRepeatDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      let active = self.activeTouches.first(where: { $0.id == touchID }),
                      !active.isDeleteDrag, !active.didClearPreeditSwipe
                else { return }
                self.delegate?.keyGrid(self, didPerform: .backspaceSyllable)
                let repeatTimer = Timer(timeInterval: Self.deleteRepeatInterval, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self,
                              let active = self.activeTouches.first(where: { $0.id == touchID }),
                              !active.isDeleteDrag, !active.didClearPreeditSwipe
                        else { return }
                        self.delegate?.keyGrid(self, didPerform: .backspaceSyllable)
                    }
                }
                RunLoop.main.add(repeatTimer, forMode: .common)
                active.repeatTimer = repeatTimer
            }
        }
        RunLoop.main.add(delayTimer, forMode: .common)
        active.repeatDelayTimer = delayTimer
    }

    private func activateTrackpad(for active: ActiveTouch) {
        active.isTrackpad = true
        active.invalidateTimers()
        active.trackpadAccumulator = 0
        active.lastTrackpadTime = 0
        active.lastTrackpadDirection = 0
        active.lastCursorFeedbackTime = 0
        delegate?.keyGridDidTriggerSelectionFeedback(self)
        setTrackpadDimmed(true, exceptKeyIndex: active.keyIndex)
    }

    /// 从累加偏移量消费整步光标移动：反向第一步额外附加迟滞阈值，防止指尖微颤导致光标左右抽搐。
    private func consumeTrackpadSteps(for active: ActiveTouch) -> Int {
        var steps = 0
        while true {
            if active.trackpadAccumulator > 0 {
                let threshold = active.lastTrackpadDirection < 0
                    ? Self.cursorDragStep + Self.cursorDirectionHysteresis
                    : Self.cursorDragStep
                guard active.trackpadAccumulator >= threshold else { break }
                active.trackpadAccumulator -= threshold
                active.lastTrackpadDirection = 1
                steps += 1
            } else if active.trackpadAccumulator < 0 {
                let threshold = active.lastTrackpadDirection > 0
                    ? Self.cursorDragStep + Self.cursorDirectionHysteresis
                    : Self.cursorDragStep
                guard -active.trackpadAccumulator >= threshold else { break }
                active.trackpadAccumulator += threshold
                active.lastTrackpadDirection = -1
                steps -= 1
            } else {
                break
            }
        }
        return steps
    }

    private func setTrackpadDimmed(_ dimmed: Bool, exceptKeyIndex: Int?) {
        trackpadActive = dimmed
        for (idx, slot) in slots.enumerated() {
            slot.view.setDimmed(dimmed && idx != exceptKeyIndex)
        }
    }

    private func showPreviewIfNeeded(for active: ActiveTouch, pullDown: Bool) {
        guard slots.indices.contains(active.keyIndex) else { return }
        let slot = slots[active.keyIndex]
        if !pullDown && !slot.spec.showsPreview {
            if previewTouchID == active.id {
                previewTouchID = nil
                delegate?.keyGridHidePreview(self)
            }
            return
        }
        let text: String
        if pullDown {
            text = slot.spec.pullDownPreviewText ?? slot.spec.pullDownText ?? ""
        } else {
            text = slot.spec.previewText ?? slot.spec.title
        }
        guard !text.isEmpty else { return }
        previewTouchID = active.id
        delegate?.keyGrid(
            self,
            showPreview: text,
            forKeyFrame: slot.frame,
            highlighted: pullDown,
            preferAbove: pullDown)
    }
}

/// 纯渲染键帽：不截获触摸事件，无滞后动画，直接响应高亮、激活和触控板淡化状态。
private final class KeyCapView: UIView {
    var onAccessibilityActivate: (() -> Void)?

    private let isFunctionKey: Bool
    private let isMultiline: Bool
    private let symbolPointSize: CGFloat
    private let titleLabel = UILabel()
    private var subLabel: UILabel?
    private var iconView: UIImageView?
    private var currentSymbolName: String?
    private var isPressed = false
    private var isActive = false

    init(spec: KeySpec, font: UIFont, subFontSize: CGFloat, cornerRadius: CGFloat) {
        self.isFunctionKey = spec.isFunctionKey
        self.isMultiline = spec.multiline
        self.symbolPointSize = max(17, font.pointSize - 3)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0.5
        layer.shadowOpacity = 1
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        accessibilityIdentifier = spec.identifier
        accessibilityLabel = spec.accessibilityLabel
        accessibilityHint = spec.accessibilityHint

        if let imageName = spec.systemImageName {
            let imageView = UIImageView()
            imageView.tintColor = .label
            imageView.contentMode = .center
            addSubview(imageView)
            iconView = imageView
            setSystemImage(imageName)
        } else {
            titleLabel.text = spec.title
            titleLabel.font = font
            titleLabel.textColor = .label
            titleLabel.textAlignment = .center
            titleLabel.numberOfLines = spec.multiline ? 2 : 1
            titleLabel.adjustsFontSizeToFitWidth = true
            titleLabel.minimumScaleFactor = 0.6
            addSubview(titleLabel)
        }

        if let sub = spec.pullDownText, !sub.isEmpty {
            let label = UILabel()
            label.text = sub
            label.font = .systemFont(ofSize: subFontSize, weight: .medium)
            label.textColor = KeyboardPalette.keySubLabel
            label.textAlignment = .right
            addSubview(label)
            subLabel = label
        }

        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 0, bounds.height > 0 {
            layer.shadowPath = UIBezierPath(
                roundedRect: bounds,
                cornerRadius: layer.cornerRadius
            ).cgPath
        }
        let topOffset: CGFloat = (subLabel != nil && !isMultiline) ? 3.5 : 0
        titleLabel.frame = CGRect(
            x: 2,
            y: topOffset,
            width: max(0, bounds.width - 4),
            height: max(0, bounds.height - topOffset))
        iconView?.frame = bounds
        if let subLabel {
            let size = subLabel.intrinsicContentSize
            subLabel.frame = CGRect(
                x: max(2, bounds.width - size.width - 3.5),
                y: 1.5,
                width: size.width,
                height: size.height)
        }
    }

    override func accessibilityActivate() -> Bool {
        onAccessibilityActivate?()
        return true
    }

    func setTitle(_ title: String) {
        titleLabel.text = title
    }

    func setSystemImage(_ name: String) {
        guard let iconView, currentSymbolName != name else { return }
        currentSymbolName = name
        let symbol = UIImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .regular)
        iconView.image = UIImage(systemName: name, withConfiguration: symbol)
    }

    func setSubTitle(_ text: String?) {
        guard let subLabel, subLabel.text != text else { return }
        subLabel.text = text
        subLabel.isHidden = (text ?? "").isEmpty
        setNeedsLayout()
    }

    func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        updateColors()
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        updateColors()
    }

    func setDimmed(_ dimmed: Bool) {
        alpha = dimmed ? 0.42 : 1
    }

    func refreshAppearance() {
        updateColors()
    }

    private func updateColors() {
        let base = isFunctionKey ? KeyboardPalette.functionKey : KeyboardPalette.key
        backgroundColor = isPressed
            ? KeyboardPalette.pressed
            : (isActive ? KeyboardPalette.accent : base)
        layer.shadowColor = isPressed
            ? UIColor.clear.cgColor
            : KeyboardPalette.keyShadow.resolvedColor(with: traitCollection).cgColor
        titleLabel.textColor = isActive ? .white : .label
        iconView?.tintColor = isActive ? .white : .label
        subLabel?.textColor = isActive
            ? UIColor.white.withAlphaComponent(0.80)
            : KeyboardPalette.keySubLabel
    }
}
