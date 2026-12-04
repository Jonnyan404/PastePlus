import AppKit
import PastePlusCore
import SwiftUI

@MainActor
final class ShortcutRecordingState {
    static let shared = ShortcutRecordingState()
    private(set) var isRecording = false
    private var suppressGlobalActionsUntil = Date.distantPast
    var onRecordingChange: ((Bool) -> Void)?

    func setRecording(_ recording: Bool) {
        let wasRecording = isRecording
        isRecording = recording
        if !recording {
            // Carbon callbacks are delivered asynchronously.  Keep the just-recorded key from
            // firing a global action after the recorder has already accepted it.
            suppressGlobalActionsUntil = Date().addingTimeInterval(0.15)
        }
        if wasRecording != recording {
            onRecordingChange?(recording)
        }
    }

    var suppressesGlobalActions: Bool {
        isRecording || Date() < suppressGlobalActionsUntil
    }
}

struct KeyboardHandlingView: NSViewRepresentable {
    var onKeyDown: (NSEvent) -> Bool

    func makeNSView(context: Context) -> KeyMonitorView {
        let view = KeyMonitorView()
        view.onKeyDown = onKeyDown
        return view
    }

    func updateNSView(_ nsView: KeyMonitorView, context: Context) {
        nsView.onKeyDown = onKeyDown
    }

    static func dismantleNSView(_ nsView: KeyMonitorView, coordinator: ()) {
        nsView.stopMonitoring()
    }

    final class KeyMonitorView: NSView {
        var onKeyDown: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            startMonitoring()
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func startMonitoring() {
            guard monitor == nil else {
                return
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      let window,
                      window.isKeyWindow,
                      PanelEventRouting.accepts(event, in: window),
                      self.onKeyDown?(event) == true else {
                    return event
                }
                return nil
            }
        }
    }
}

struct ShortcutRecorderView: NSViewRepresentable {
    @Binding var hotKey: HotKey
    var allowsUnmodified = false
    var allowsSingleKey = false

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.bezelStyle = .rounded
        button.hotKey = hotKey
        button.allowsUnmodified = allowsUnmodified
        button.allowsSingleKey = allowsSingleKey
        button.onChange = { hotKey = $0 }
        return button
    }

    func updateNSView(_ nsView: RecorderButton, context: Context) {
        nsView.allowsUnmodified = allowsUnmodified
        nsView.allowsSingleKey = allowsSingleKey
        nsView.onChange = { hotKey = $0 }
        if !nsView.isActivelyRecording {
            nsView.hotKey = hotKey
        }
    }

    final class RecorderButton: NSButton {
        var hotKey: HotKey = .historyDefault {
            didSet { updateTitle() }
        }
        var onChange: ((HotKey) -> Void)?
        var allowsUnmodified = false
        var allowsSingleKey = false
        private var isRecording = false
        var isActivelyRecording: Bool { isRecording }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            target = self
            action = #selector(startRecording)
            updateTitle()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            target = self
            action = #selector(startRecording)
            updateTitle()
        }

        override var acceptsFirstResponder: Bool { true }

        @objc private func startRecording() {
            isRecording = true
            ShortcutRecordingState.shared.setRecording(true)
            title = L("按下快捷键", "Press Shortcut")
            window?.makeFirstResponder(self)
        }

        override func keyDown(with event: NSEvent) {
            guard isRecording else {
                super.keyDown(with: event)
                return
            }
            if event.keyCode == 53 {
                isRecording = false
                ShortcutRecordingState.shared.setRecording(false)
                updateTitle()
                return
            }
            if event.keyCode == 51 || event.keyCode == 117 {
                hotKey = .unset
                onChange?(hotKey)
                isRecording = false
                ShortcutRecordingState.shared.setRecording(false)
                updateTitle()
                return
            }
            let flags = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .intersection([.command, .option, .control, .shift])
            // 字母、数字等单键会吞掉正常输入，默认必须带修饰键；F1–F20 或显式允许单键的面板内槽位可以单独使用。
            guard !flags.isEmpty
                || HotKey.isFunctionKey(UInt32(event.keyCode))
                || (allowsSingleKey && KeyCodeNames.isSingleKeyAllowed(event.keyCode))
                || (allowsUnmodified && KeyCodeNames.isPunctuation(event.keyCode)) else {
                NSSound.beep()
                return
            }
            hotKey = HotKey(keyCode: UInt32(event.keyCode), modifierFlags: UInt32(flags.rawValue))
            onChange?(hotKey)
            isRecording = false
            ShortcutRecordingState.shared.setRecording(false)
            updateTitle()
        }

        private func updateTitle() {
            title = hotKey.displayString
        }

        override func resignFirstResponder() -> Bool {
            let didResign = super.resignFirstResponder()
            if didResign, isRecording {
                isRecording = false
                ShortcutRecordingState.shared.setRecording(false)
                updateTitle()
            }
            return didResign
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, isRecording {
                isRecording = false
                ShortcutRecordingState.shared.setRecording(false)
            }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}

extension HotKey {
    var displayString: String {
        guard isAssigned else { return L("未设置", "Not Set") }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(modifierFlags))
        var parts: [String] = []
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }
        parts.append(KeyCodeNames.name(for: keyCode))
        return parts.joined()
    }

    /// Match a key-down event using device-independent command/option/control/shift bits.
    func matches(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .option, .control, .shift])
        return matches(keyCode: event.keyCode, modifierFlags: flags.rawValue)
    }
}

private enum KeyCodeNames {
    static func isLetterOrDigit(_ keyCode: UInt16) -> Bool {
        [
            0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17,
            18, 19, 20, 21, 22, 23, 25, 26, 28, 29,
            31, 32, 34, 35, 37, 38, 40, 45, 46
        ].contains(keyCode)
    }

    static func isPunctuation(_ keyCode: UInt16) -> Bool {
        [24, 27, 30, 33, 39, 41, 42, 43, 44, 47, 50].contains(keyCode)
    }

    static func isSingleKeyAllowed(_ keyCode: UInt16) -> Bool {
        isLetterOrDigit(keyCode) || isPunctuation(keyCode)
    }

    static func name(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0: "A"
        case 1: "S"
        case 2: "D"
        case 3: "F"
        case 4: "H"
        case 5: "G"
        case 6: "Z"
        case 7: "X"
        case 8: "C"
        case 9: "V"
        case 11: "B"
        case 12: "Q"
        case 13: "W"
        case 14: "E"
        case 15: "R"
        case 16: "Y"
        case 17: "T"
        case 18: "1"
        case 19: "2"
        case 20: "3"
        case 21: "4"
        case 23: "5"
        case 22: "6"
        case 26: "7"
        case 28: "8"
        case 25: "9"
        case 29: "0"
        case 24: "="
        case 27: "-"
        case 30: "]"
        case 31: "O"
        case 32: "U"
        case 33: "["
        case 34: "I"
        case 35: "P"
        case 37: "L"
        case 38: "J"
        case 39: "'"
        case 40: "K"
        case 41: ";"
        case 42: "\\"
        case 43: ","
        case 44: "/"
        case 45: "N"
        case 46: "M"
        case 47: "."
        case 50: "`"
        default:
            if let index = HotKey.functionKeyCodes.firstIndex(of: keyCode) {
                "F\(index + 1)"
            } else {
                L("键\(keyCode)", "Key \(keyCode)")
            }
        }
    }
}

extension NSEvent {
    @MainActor
    var isEditingText: Bool {
        window?.firstResponder is NSTextView
    }
}
