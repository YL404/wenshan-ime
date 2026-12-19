import AppKit
import InputMethodKit

/// IMK 的回调都在主线程，但头文件没有标 @MainActor，Swift 6 会把参数当成
/// 跨隔离域传递。这个盒子只用来告诉编译器「确实在主线程同步调用」。
private struct UnsafeBox<T>: @unchecked Sendable {
    let value: T
}

/// Info.plist 里的 InputMethodServerControllerClass 指向这个 ObjC 类名。
/// IMK 在每次输入会话时创建一个实例，状态统一放在 AppState。
@objc(WenshanInputController)
final class InputController: IMKInputController {
    override func handle(_ event: NSEvent, client sender: Any!) -> Bool {
        guard let client = sender as? any IMKTextInput else { return false }
        let box = UnsafeBox(value: (event, client))
        return MainActor.assumeIsolated {
            AppState.shared.handle(box.value.0, client: box.value.1)
        }
    }

    override func activateServer(_ sender: Any!) {
        let box = UnsafeBox(value: sender)
        MainActor.assumeIsolated {
            AppState.shared.activate(box.value)
        }
    }

    override func deactivateServer(_ sender: Any!) {
        let box = UnsafeBox(value: sender)
        MainActor.assumeIsolated {
            AppState.shared.deactivate(box.value)
        }
    }

    override func commitComposition(_ sender: Any!) {
        let box = UnsafeBox(value: sender)
        MainActor.assumeIsolated {
            AppState.shared.commitComposition(box.value)
        }
    }

    /// 订阅按键、修饰键变化和鼠标按下：后两者用来准确识别 Shift 轻点，
    /// 避免 Shift+点击多选或 Shift+组合键松开时误切中英。鼠标事件只观察不消费。
    override func recognizedEvents(_ sender: Any!) -> Int {
        (1 << NSEvent.EventType.keyDown.rawValue)
            | (1 << NSEvent.EventType.flagsChanged.rawValue)
            | (1 << NSEvent.EventType.leftMouseDown.rawValue)
            | (1 << NSEvent.EventType.rightMouseDown.rawValue)
            | (1 << NSEvent.EventType.otherMouseDown.rawValue)
    }

    /// 挂载到系统输入法菜单栏的菜单项，不额外占菜单栏图标位。
    override func menu() -> NSMenu! {
        let controller = UnsafeBox(value: self)
        return MainActor.assumeIsolated {
            let menu = NSMenu(title: "文山")
            let openItem = NSMenuItem(
                title: "剪贴板历史…",
                action: #selector(openClipboardHistory(_:)),
                keyEquivalent: ""
            )
            openItem.target = controller.value
            menu.addItem(openItem)

            let syncItem = NSMenuItem(
                title: "立即同步剪贴板",
                action: #selector(syncClipboardNow(_:)),
                keyEquivalent: ""
            )
            syncItem.target = controller.value
            menu.addItem(syncItem)

            let statusText = MacClipboardService.shared.syncStatus.label
            let count = MacClipboardService.shared.items.count
            let statusItem = NSMenuItem(
                title: "\(statusText)（\(count) 条）",
                action: nil,
                keyEquivalent: ""
            )
            statusItem.isEnabled = false
            menu.addItem(statusItem)

            menu.addItem(.separator())

            let appearanceItem = NSMenuItem(
                title: "外观设置…",
                action: #selector(openAppearanceSettings(_:)),
                keyEquivalent: ""
            )
            appearanceItem.target = controller.value
            menu.addItem(appearanceItem)
            return UnsafeBox(value: menu)
        }.value
    }

    @objc func openClipboardHistory(_ sender: Any?) {
        MainActor.assumeIsolated {
            ClipboardHistoryWindowController.shared.show()
        }
    }

    @objc func syncClipboardNow(_ sender: Any?) {
        MainActor.assumeIsolated {
            MacClipboardService.shared.syncNow()
        }
    }

    @objc func openAppearanceSettings(_ sender: Any?) {
        MainActor.assumeIsolated {
            AppearanceSettingsWindowController.shared.show()
        }
    }
}
