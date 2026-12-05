import UIKit

/// 往宿主正文写东西的唯一入口：预编辑（marked text）、上屏、删除、移光标。
/// 记住当前有没有 marked text，以及是不是正在写，外部改动回调据此判断
/// 是不是自己引起的。
///
/// 连续打字时，跨进程的 `setMarkedText` 通过帧级窗口（约 8ms，XPC 慢时自适应退避）
/// 合并下发，避免宿主反压卡住键盘主线程；上屏、清空和删除边界前自动同步或取消未发批次。
@MainActor
final class DocumentWriter {
    private let proxy: () -> UITextDocumentProxy
    private(set) var hasMarkedText = false
    /// 同步写正文期间为 true。宿主同步回调 textDidChange 时用来忽略自己的改动。
    private(set) var isWriting = false

    private var lastFlushedMarkedText = ""
    private var pendingMarkedText: String?
    private var scheduledFlush: DispatchWorkItem?
    private var firstPendingUptime: TimeInterval?
    private var lastFlushUptime: TimeInterval = 0
    private var lastXPCDuration: TimeInterval = 0

    private var recentEditDeadline: TimeInterval = 0
    private var recentBeforeSuffix = ""
    private var recentAfterPrefix = ""

    private static let baseCoalesceInterval: TimeInterval = 0.008
    private static let slowXPCThreshold: TimeInterval = 0.004
    private static let slowCoalesceInterval: TimeInterval = 0.016
    private static let maxBatchAge: TimeInterval = 0.028

    init(proxy: @escaping () -> UITextDocumentProxy) {
        self.proxy = proxy
    }

    /// 光标前的正文，可能包含末尾的 marked text。
    var contextBefore: String {
        proxy().documentContextBeforeInput ?? ""
    }

    /// 光标后的正文。成对标点跨过时要读它，宿主不报告时返回空串。
    var contextAfter: String {
        proxy().documentContextAfterInput ?? ""
    }

    /// 把预编辑串写成 marked text，光标停在末尾；空串时立即清掉。
    /// 常规节奏首帧 0ms 立即下发；仅在极速连击窗口内合并，消除单键人为延迟同时防止宿主 XPC 反压。
    func setMarkedText(_ text: String) {
        guard !text.isEmpty else {
            clearMarkedText()
            return
        }
        if pendingMarkedText == nil, hasMarkedText, text == lastFlushedMarkedText {
            return
        }
        if pendingMarkedText == text, scheduledFlush != nil {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let interval = lastXPCDuration >= Self.slowXPCThreshold
            ? Self.slowCoalesceInterval
            : Self.baseCoalesceInterval

        // 距离上次下发已超过合并窗口时直接 0ms 下发，不增加首键/常规打字延迟。
        if scheduledFlush == nil, now - lastFlushUptime >= interval {
            pendingMarkedText = text
            flushPendingMarkedText()
            return
        }

        if firstPendingUptime == nil {
            firstPendingUptime = now
        }
        pendingMarkedText = text

        let elapsed = now - (firstPendingUptime ?? now)
        if elapsed >= Self.maxBatchAge {
            flushPendingMarkedText()
            return
        }

        let remainingWindow = max(0, interval - (now - lastFlushUptime))
        let delay = min(remainingWindow, max(0, Self.maxBatchAge - elapsed))
        if delay <= 0.001 {
            flushPendingMarkedText()
            return
        }

        scheduledFlush?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.flushPendingMarkedText()
        }
        scheduledFlush = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// 立刻把合并队列里的 marked text 下发给宿主。
    func flushPendingMarkedText() {
        scheduledFlush?.cancel()
        scheduledFlush = nil
        firstPendingUptime = nil
        guard let text = pendingMarkedText else { return }
        pendingMarkedText = nil
        guard !text.isEmpty else {
            clearMarkedText()
            return
        }
        if hasMarkedText && text == lastFlushedMarkedText {
            return
        }
        let start = ProcessInfo.processInfo.systemUptime
        write { $0.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0)) }
        let end = ProcessInfo.processInfo.systemUptime
        lastXPCDuration = end - start
        lastFlushUptime = end
        hasMarkedText = true
        lastFlushedMarkedText = text
    }

    func clearMarkedText() {
        cancelPendingMarkedText()
        lastFlushUptime = 0
        guard hasMarkedText else { return }
        write { $0.setMarkedText("", selectedRange: NSRange(location: 0, length: 0)) }
        hasMarkedText = false
        lastFlushedMarkedText = ""
    }

    /// 上屏：取消尚未发送的中间预编辑批次，清掉宿主已有 marked text，再插入文本。
    func insert(_ text: String) {
        cancelPendingMarkedText()
        lastFlushUptime = 0
        write { proxy in
            if hasMarkedText {
                proxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
                hasMarkedText = false
                lastFlushedMarkedText = ""
            }
            if !text.isEmpty {
                proxy.insertText(text)
            }
        }
    }

    func deleteBackward() {
        cancelPendingMarkedText()
        write { $0.deleteBackward() }
    }

    /// 智能标点改写：一次删掉刚上屏的 n 个字符。
    func deleteBackward(times: Int) {
        guard times > 0 else { return }
        cancelPendingMarkedText()
        write { proxy in
            for _ in 0..<times { proxy.deleteBackward() }
        }
    }

    func moveCursor(by steps: Int) {
        cancelPendingMarkedText()
        write { $0.adjustTextPosition(byCharacterOffset: steps) }
    }

    /// 部分宿主会在 setMarkedText 之后异步回调 textDidChange，这时 isWriting
    /// 早已复位。光标前仍以当前预编辑串或刚下发的预编辑串结尾，说明改动来自自己的组合。
    func endsWithMarkedText(_ preedit: String) -> Bool {
        guard !preedit.isEmpty else { return false }
        if pendingMarkedText == preedit {
            if !hasMarkedText { return true }
            if !lastFlushedMarkedText.isEmpty && contextBefore.hasSuffix(lastFlushedMarkedText) {
                return true
            }
        }
        return hasMarkedText && contextBefore.hasSuffix(preedit)
    }

    func recordOwnEdit(beforeSuffix: String, afterPrefix: String) {
        recentEditDeadline = ProcessInfo.processInfo.systemUptime + 0.25
        recentBeforeSuffix = beforeSuffix
        recentAfterPrefix = afterPrefix
    }

    func clearRecentOwnEdit() {
        recentEditDeadline = 0
        recentBeforeSuffix = ""
        recentAfterPrefix = ""
    }

    /// 宿主在 insertText / adjustTextPosition 后常跨进程异步回传 textDidChange 或
    /// selectionDidChange；短时间内上下文仍符合刚才写入结果时，不当作外部切光标。
    func isOwnAsyncChange(preedit: String) -> Bool {
        if isWriting || endsWithMarkedText(preedit) { return true }
        guard preedit.isEmpty,
              ProcessInfo.processInfo.systemUptime <= recentEditDeadline
        else { return false }
        if !recentBeforeSuffix.isEmpty && !contextBefore.hasSuffix(recentBeforeSuffix) {
            return false
        }
        if !recentAfterPrefix.isEmpty {
            let after = contextAfter
            if !after.isEmpty && !after.hasPrefix(recentAfterPrefix) {
                return false
            }
        }
        return true
    }

    private func cancelPendingMarkedText() {
        scheduledFlush?.cancel()
        scheduledFlush = nil
        pendingMarkedText = nil
        firstPendingUptime = nil
    }

    private func write(_ body: (UITextDocumentProxy) -> Void) {
        isWriting = true
        defer { isWriting = false }
        body(proxy())
    }
}
