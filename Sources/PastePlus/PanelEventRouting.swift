import AppKit

/// 本地监听只能处理所属窗口的事件，子窗口和系统对话框保留自己的输入。
@MainActor
enum PanelEventRouting {
    static func accepts(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard let window,
              window.isVisible,
              event.window === window,
              window.attachedSheet == nil else { return false }
        return NSApp.modalWindow == nil || NSApp.modalWindow === window
    }

    /// 输入法组合文字期间，回车和 Esc 应先交给输入法。
    static func hasMarkedText(in window: NSWindow?) -> Bool {
        (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    /// 原生文本控件内的选词、光标移动和拖选不能变成截图画布操作。
    static func isOverTextInput(_ event: NSEvent) -> Bool {
        guard let contentView = event.window?.contentView else { return false }
        let point = contentView.superview?.convert(event.locationInWindow, from: nil)
            ?? event.locationInWindow
        var view = contentView.hitTest(point)
        while let current = view {
            if current is NSTextView || current is NSTextField { return true }
            view = current.superview
        }
        return false
    }
}
