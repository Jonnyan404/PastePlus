import AppKit
import PastePlusCore
import Foundation

/// Collects global mouse clicks and key presses during a recording session.
@MainActor
final class ScreenRecordInputOverlay {
    private(set) var keyCaptureAvailable = true

    private var selection: ScreenshotRect = ScreenshotRect(x: 0, y: 0, width: 1, height: 1)
    private var showClicks = true
    private var showKeys = true
    private var globalMouseMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    /// Full pulse / key history for overlays drawn after capture (auto zoom).
    private var recordsHistory = false
    private var pulseHistory: [ScreenRecordClickPulse] = []
    private var keyHistory: [ScreenRecordKeyChip] = []
    private static let maxHistory = 20_000

    /// Shared mutable overlay state readable from the capture sample queue.
    private final class SharedState: @unchecked Sendable {
        let lock = NSLock()
        var pulses: [ScreenRecordClickPulse] = []
        var keyChips: [ScreenRecordKeyChip] = []
    }

    private let shared = SharedState()

    func start(
        selection: ScreenshotRect,
        showClickEffects: Bool,
        showKeyHUD: Bool,
        recordsHistory: Bool = false
    ) {
        stop()
        self.selection = selection.standardized
        self.recordsHistory = recordsHistory
        pulseHistory = []
        keyHistory = []
        self.showClicks = showClickEffects
        self.showKeys = showKeyHUD
        shared.lock.lock()
        shared.pulses = []
        shared.keyChips = []
        shared.lock.unlock()
        keyCaptureAvailable = true

        if showClicks {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                Task { @MainActor in
                    self?.handleMouse(event)
                }
            }
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                self?.handleMouse(event)
                return event
            }
        }

        if showKeys {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                Task { @MainActor in
                    self?.handleKey(event)
                }
            }
            // Global key monitoring requires Accessibility / Input Monitoring; nil means denied.
            if globalKeyMonitor == nil {
                keyCaptureAvailable = false
            }
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handleKey(event)
                return event
            }
        }
    }

    func stop() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
        }
        globalMouseMonitor = nil
        globalKeyMonitor = nil
        localMouseMonitor = nil
        localKeyMonitor = nil
    }

    /// Returns and clears everything recorded since `start` when history was requested.
    func takeHistory() -> (pulses: [ScreenRecordClickPulse], keys: [ScreenRecordKeyChip]) {
        defer {
            pulseHistory = []
            keyHistory = []
        }
        return (pulseHistory, keyHistory)
    }

    /// Drops any history a cancelled recording left behind.
    func discardHistory() {
        recordsHistory = false
        pulseHistory = []
        keyHistory = []
    }

    /// Thread-safe snapshot for the capture sample queue (compositor).
    nonisolated func threadSafeSnapshot(at time: TimeInterval) -> (
        [(ScreenRecordClickPulse, Double)],
        [(ScreenRecordKeyChip, Double)]
    ) {
        shared.lock.lock()
        let pulseCopy = shared.pulses
        let keyCopy = shared.keyChips
        shared.pulses = pulseCopy.filter { $0.progress(at: time) != nil }
        shared.keyChips = keyCopy.filter { $0.opacity(at: time) != nil }
        shared.lock.unlock()

        let activePulses = ScreenRecordClickPulseLogic.active(pulses: pulseCopy, at: time)
        let activeKeys = ScreenRecordKeyHUDLogic.visible(chips: keyCopy, at: time)
        return (activePulses.map { ($0.pulse, $0.progress) }, activeKeys.map { ($0.chip, $0.opacity) })
    }

    private func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private func handleMouse(_ event: NSEvent) {
        guard showClicks else { return }
        let location = NSEvent.mouseLocation
        guard let local = ScreenCaptureGeometry.selectionLocalPoint(
            globalX: Double(location.x),
            globalY: Double(location.y),
            selection: selection
        ) else {
            return
        }
        let button: ScreenRecordClickButton = event.type == .rightMouseDown ? .right : .left
        let pulse = ScreenRecordClickPulse(
            x: local.x,
            y: local.y,
            button: button,
            startedAt: now()
        )
        if recordsHistory, pulseHistory.count < Self.maxHistory {
            pulseHistory.append(pulse)
        }
        shared.lock.lock()
        shared.pulses.append(pulse)
        if shared.pulses.count > 32 {
            shared.pulses.removeFirst(shared.pulses.count - 32)
        }
        shared.lock.unlock()
    }

    private func handleKey(_ event: NSEvent) {
        guard showKeys else { return }
        let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
        let modifierOnly = modifierKeyCodes.contains(event.keyCode)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let meaningfulModifiers = ScreenRecordKeyHUDLogic.hasMeaningfulModifier(
            command: flags.contains(.command),
            option: flags.contains(.option),
            control: flags.contains(.control)
        )
        guard ScreenRecordKeyHUDLogic.shouldDisplay(
            keyCode: event.keyCode,
            isModifierOnly: modifierOnly,
            hasMeaningfulModifier: meaningfulModifiers
        ) else {
            return
        }
        let label = Self.keyLabel(for: event)
        let t = now()
        if recordsHistory, keyHistory.count < Self.maxHistory {
            keyHistory.append(ScreenRecordKeyChip(label: label, startedAt: t))
        }
        shared.lock.lock()
        shared.keyChips = ScreenRecordKeyHUDLogic.append(chips: shared.keyChips, label: label, at: t)
        shared.lock.unlock()
    }

    static func keyLabel(for event: NSEvent) -> String {
        var parts: [String] = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }

        let keyCode = event.keyCode
        if let special = specialKeyLabel(keyCode: keyCode) {
            parts.append(special)
        } else if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            parts.append(chars.uppercased())
        } else {
            parts.append("·")
        }
        return parts.joined()
    }

    private static func specialKeyLabel(keyCode: UInt16) -> String? {
        switch keyCode {
        case 36, 76: return "⏎"
        case 48: return "⇥"
        case 49: return "␣"
        case 51: return "⌫"
        case 117: return "⌦"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        default: return nil
        }
    }
}
