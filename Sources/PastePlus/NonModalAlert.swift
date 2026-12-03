import AppKit
import PastePlusCore

/// 不进入模态循环的系统提示框。
///
/// `NSAlert.runModal()` 运行期间主队列不会被处理：全局快捷键的 Carbon 回调照常触发，
/// 但它派发到主线程的动作要等弹窗关掉才执行，看起来就是快捷键失效。
/// 这里只借用 NSAlert 的外观和排版，把它的窗口当普通浮动面板显示，按钮由自己接管，
/// 提示一直留在屏幕上，同时不挡快捷键和其他窗口。
@MainActor
final class NonModalAlert: NSObject {
    /// 正在显示的提示，按用途分组；同一组再弹新提示时先收起旧的，避免叠出一摞。
    private static var visible: [String: NonModalAlert] = [:]

    private let alert: NSAlert
    private let group: String
    private var completion: ((NSApplication.ModalResponse) -> Void)?

    private init(alert: NSAlert, group: String, completion: ((NSApplication.ModalResponse) -> Void)?) {
        self.alert = alert
        self.group = group
        self.completion = completion
        super.init()
    }

    /// 显示提示。按钮的返回值与 `runModal()` 相同（第一个按钮是 `.alertFirstButtonReturn`）；
    /// 被同组新提示替换时返回 `.abort`。
    static func show(
        _ alert: NSAlert,
        group: String,
        completion: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        visible[group]?.finish(with: .abort)
        let controller = NonModalAlert(alert: alert, group: group, completion: completion)
        visible[group] = controller
        controller.present()
    }

    private func present() {
        if alert.buttons.isEmpty {
            alert.addButton(withTitle: L("好", "OK"))
        }
        for (index, button) in alert.buttons.enumerated() {
            button.tag = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index
            button.target = self
            button.action = #selector(buttonPressed(_:))
        }
        // 有两个以上按钮时，Esc 对应最后一个（「稍后」「取消」一类）。
        if alert.buttons.count > 1, let last = alert.buttons.last, last.keyEquivalent.isEmpty {
            last.keyEquivalent = "\u{1b}"
        }
        alert.layout()
        let window = alert.window
        // 浮动层级：从设置面板（可能是浮动层）里点出来时也能盖在上面。
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        finish(with: NSApplication.ModalResponse(rawValue: sender.tag))
    }

    private func finish(with response: NSApplication.ModalResponse) {
        alert.window.orderOut(nil)
        if Self.visible[group] === self {
            Self.visible[group] = nil
        }
        let completion = completion
        self.completion = nil
        completion?(response)
    }
}
