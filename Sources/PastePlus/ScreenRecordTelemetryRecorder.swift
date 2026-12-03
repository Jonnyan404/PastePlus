import AppKit
import PastePlusCore
import Foundation

/// Records cursor positions and input timing during a region recording so auto zoom can
/// plan camera moves afterwards. Key contents are never stored, only when keys were pressed.
@MainActor
final class ScreenRecordTelemetryRecorder {
    static let sampleRate: Double = 60
    private static let maxCursorSamples = 200_000
    private static let maxEvents = 50_000

    private var selection = ScreenshotRect(x: 0, y: 0, width: 1, height: 1)
    private var startedAt: TimeInterval = 0
    private var cursor: [ScreenRecordCursorSample] = []
    private var events: [ScreenRecordInputEvent] = []
    private var monitors: [Any] = []
    private var timer: Timer?
    private var isRunning = false

    /// `startedAt` must use the `systemUptime` clock of the first video frame.
    func start(selection: ScreenshotRect, startedAt: TimeInterval) {
        stop()
        self.selection = selection.standardized
        self.startedAt = startedAt
        cursor = []
        events = []
        isRunning = true

        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .scrollWheel, .keyDown
        ]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let snapshot = Self.Snapshot(event)
            Task { @MainActor in
                self?.record(snapshot)
            }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.record(Self.Snapshot(event))
            return event
        }) {
            monitors.append(local)
        }

        let timer = Timer(timeInterval: 1 / Self.sampleRate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sampleCursor()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sampleCursor()
    }

    /// Stops recording and returns everything captured up to `duration`.
    func finish(duration: TimeInterval) -> ScreenRecordTelemetry {
        stop()
        let telemetry = ScreenRecordTelemetry(
            cursor: cursor.filter { $0.time <= duration },
            events: events.filter { $0.time <= duration },
            duration: duration,
            selectionWidth: selection.width,
            selectionHeight: selection.height
        )
        cursor = []
        events = []
        return telemetry
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    // MARK: - Private

    /// Sendable copy of the event fields we need; NSEvent itself must not cross actors.
    private struct Snapshot: Sendable {
        let kind: ScreenRecordInputEventKind?
        let button: ScreenRecordClickButton?
        let timestamp: TimeInterval
        /// Global AppKit coordinates when the event fired.
        let location: CGPoint

        init(_ event: NSEvent) {
            switch event.type {
            case .leftMouseDown: kind = .mouseDown; button = .left
            case .leftMouseUp: kind = .mouseUp; button = .left
            case .rightMouseDown: kind = .mouseDown; button = .right
            case .rightMouseUp: kind = .mouseUp; button = .right
            case .scrollWheel: kind = .scroll; button = nil
            case .keyDown: kind = .keyDown; button = nil
            default: kind = nil; button = nil
            }
            timestamp = event.timestamp
            location = NSEvent.mouseLocation
        }
    }

    private func record(_ snapshot: Snapshot) {
        guard isRunning, let kind = snapshot.kind, events.count < Self.maxEvents else { return }
        let time = snapshot.timestamp - startedAt
        guard time >= 0 else { return }
        let point = normalized(snapshot.location)
        events.append(ScreenRecordInputEvent(
            time: time,
            kind: kind,
            x: point.x,
            y: point.y,
            button: snapshot.button
        ))
    }

    private func sampleCursor() {
        guard isRunning, cursor.count < Self.maxCursorSamples else { return }
        let time = ProcessInfo.processInfo.systemUptime - startedAt
        guard time >= 0 else { return }
        let point = normalized(NSEvent.mouseLocation)
        cursor.append(ScreenRecordCursorSample(time: time, x: point.x, y: point.y))
    }

    /// Selection-normalized, top-left coordinates (may fall outside 0…1).
    private func normalized(_ location: CGPoint) -> (x: Double, y: Double) {
        (
            (Double(location.x) - selection.minX) / max(selection.width, 1),
            (selection.maxY - Double(location.y)) / max(selection.height, 1)
        )
    }
}
