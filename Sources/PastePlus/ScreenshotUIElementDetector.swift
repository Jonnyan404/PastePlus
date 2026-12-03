import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import PastePlusCore

/// Finds the smallest useful accessibility element under a screen point.
///
/// Chromium apps expose a real tree after AXManualAccessibility. Electron often
/// ignores that attribute and only honors AXEnhancedUserInterface on the app
/// and its windows, then debounces complete-mode by ~2s. We request wake once
/// per pid and do not write the attributes back (restoring false cancels
/// Electron's pending enable).
enum ScreenshotUIElementDetector {
    // CFString is not Sendable; these keys are immutable CF constants.
    nonisolated(unsafe) private static let manualAccessibilityAttribute = "AXManualAccessibility" as CFString
    nonisolated(unsafe) private static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface" as CFString
    private static let messagingTimeout: Float = 0.08

    private struct WakeRecord {
        var triedManual = false
        var setManual = false
        var previousManual: Bool?
        var triedEnhanced = false
        var setEnhanced = false
        var previousEnhanced: Bool?
    }

    private static let wakeLock = NSLock()
    // Guarded by `wakeLock`; detect may run off the main actor.
    nonisolated(unsafe) private static var wakes: [pid_t: WakeRecord] = [:]
    nonisolated(unsafe) private static var wakeGeneration: UInt64 = 0

    static func currentWakeGeneration() -> UInt64 {
        wakeLock.withLock { wakeGeneration }
    }

    /// Ends the selecting session. Does **not** write AX attributes back.
    /// Electron debounces Manual/Enhanced by ~2s and cancels that timer if we
    /// set the attributes to false; restoring would make Electron snap impossible.
    static func restoreAwakenedProcesses() {
        wakeLock.withLock {
            wakeGeneration &+= 1
        }
    }

    struct DetectionResult: Sendable {
        let candidates: [ScreenshotUIElementPolicy.Candidate]
        let preferred: ScreenshotRect?

        static let empty = DetectionResult(candidates: [], preferred: nil)
    }

    static func detect(
        at point: CGPoint,
        processID: pid_t,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        generation: UInt64
    ) -> ScreenshotRect? {
        detectCandidates(
            at: point,
            processID: processID,
            accessibilityScreenTop: accessibilityScreenTop,
            windowRect: windowRect,
            screenBounds: screenBounds,
            generation: generation
        ).preferred
    }

    static func detectCandidates(
        at point: CGPoint,
        processID: pid_t,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        generation: UInt64
    ) -> DetectionResult {
        guard AXIsProcessTrusted(),
              windowRect.area > 0,
              screenBounds.area > 0 else {
            return .empty
        }

        let started = DispatchTime.now().uptimeNanoseconds
        func hasBudget() -> Bool {
            ScreenshotUIElementPolicy.hasRemainingBudget(
                elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds &- started
            )
        }

        let axPID = applicationPID(forWindowOwner: processID)
        let application = AXUIElementCreateApplication(axPID)
        AXUIElementSetMessagingTimeout(application, messagingTimeout)

        let justWokeManual = wakeManualIfNeeded(
            application,
            processID: axPID,
            generation: generation
        )
        guard hasBudget() else { return .empty }

        let accessibilityPoint = CGPoint(
            x: point.x,
            y: accessibilityScreenTop - point.y
        )

        var hit = copyElement(at: accessibilityPoint, application: application)
        if hit == nil, justWokeManual, hasBudget() {
            hit = copyElement(at: accessibilityPoint, application: application)
        }

        var candidates = collectAncestorsIfPossible(
            hit: hit,
            point: point,
            accessibilityScreenTop: accessibilityScreenTop,
            windowRect: windowRect,
            screenBounds: screenBounds,
            hasBudget: hasBudget
        )
        if ancestorHasPreferred(candidates) {
            return DetectionResult(
                candidates: candidates,
                preferred: ScreenshotUIElementPolicy.pickBestCandidate(candidates)
            )
        }

        // Electron often ignores AXManualAccessibility and only builds a
        // complete tree after AXEnhancedUserInterface on the app *and* windows.
        // Do this before burning the budget walking an empty WebArea.
        if hasBudget() {
            let justWokeEnhanced = wakeEnhancedIfNeeded(
                application,
                processID: axPID,
                generation: generation
            )
            if justWokeEnhanced || hit == nil {
                applyEnhancedToWindows(application)
                if hasBudget() {
                    hit = copyElement(at: accessibilityPoint, application: application)
                    candidates = collectAncestorsIfPossible(
                        hit: hit,
                        point: point,
                        accessibilityScreenTop: accessibilityScreenTop,
                        windowRect: windowRect,
                        screenBounds: screenBounds,
                        hasBudget: hasBudget
                    )
                    if ancestorHasPreferred(candidates) {
                        return DetectionResult(
                            candidates: candidates,
                            preferred: ScreenshotUIElementPolicy.pickBestCandidate(candidates)
                        )
                    }
                }
            }
        }

        guard let hit else {
            return DetectionResult(
                candidates: candidates,
                preferred: ScreenshotUIElementPolicy.pickBestCandidate(candidates)
            )
        }

        if hasBudget(),
           let root = descentRoot(
            from: hit,
            accessibilityScreenTop: accessibilityScreenTop,
            windowRect: windowRect,
            screenBounds: screenBounds
           ) {
            let descended = ScreenshotUIElementDescent.collect(
                rootID: root.element,
                rootRole: root.role,
                rootRect: root.rect,
                pointX: Double(point.x),
                pointY: Double(point.y),
                window: windowRect,
                hasBudget: hasBudget,
                childrenOf: { parent in
                    children(
                        of: parent,
                        point: point,
                        accessibilityScreenTop: accessibilityScreenTop,
                        windowRect: windowRect,
                        screenBounds: screenBounds,
                        hasBudget: hasBudget
                    )
                }
            )
            for candidate in descended {
                candidates = ScreenshotUIElementPolicy.appendingCandidate(candidates, candidate)
            }
        }

        return DetectionResult(
            candidates: candidates,
            preferred: ScreenshotUIElementPolicy.pickBestCandidate(candidates)
        )
    }

    private static func collectAncestorsIfPossible(
        hit: AXUIElement?,
        point: CGPoint,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        hasBudget: () -> Bool
    ) -> [ScreenshotUIElementPolicy.Candidate] {
        guard let hit else { return [] }
        return collectAncestors(
            from: hit,
            point: point,
            accessibilityScreenTop: accessibilityScreenTop,
            windowRect: windowRect,
            screenBounds: screenBounds,
            hasBudget: hasBudget
        )
    }

    private static func applicationPID(forWindowOwner processID: pid_t) -> pid_t {
        guard let app = NSRunningApplication(processIdentifier: processID),
              let path = app.bundleURL?.path,
              let hostPath = ScreenshotAXHostProcess.hostBundlePath(fromHelperPath: path) else {
            return processID
        }
        return NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleURL?.path == hostPath
        })?.processIdentifier ?? processID
    }

    private static func applyEnhancedToWindows(_ application: AXUIElement) {
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application,
            kAXWindowsAttribute as CFString,
            &windows
        ) == .success else {
            return
        }
        let elements: [AXUIElement]
        if let array = windows as? [AXUIElement] {
            elements = array
        } else if let array = windows as? [AnyObject] {
            elements = array.compactMap { item in
                guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
                return unsafeDowncast(item, to: AXUIElement.self)
            }
        } else {
            return
        }
        for window in elements.prefix(8) {
            AXUIElementSetMessagingTimeout(window, messagingTimeout)
            setBooleanAttribute(window, key: enhancedUserInterfaceAttribute, value: true)
        }
    }

    private static func ancestorHasPreferred(
        _ candidates: [ScreenshotUIElementPolicy.Candidate]
    ) -> Bool {
        candidates.contains { ScreenshotUIElementPolicy.isPreferredRole($0.role) }
    }

    private static func collectAncestors(
        from hitElement: AXUIElement,
        point: CGPoint,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        hasBudget: () -> Bool
    ) -> [ScreenshotUIElementPolicy.Candidate] {
        var candidates: [ScreenshotUIElementPolicy.Candidate] = []
        var element: AXUIElement? = hitElement
        for _ in 0..<ScreenshotUIElementPolicy.maximumParentDepth {
            guard hasBudget() else { break }
            guard let current = element else { break }
            AXUIElementSetMessagingTimeout(current, messagingTimeout)
            let role = attributeString(current, key: kAXRoleAttribute as CFString) ?? ""
            if let frame = accessibilityFrame(current, screenTop: accessibilityScreenTop),
               let rect = usableRect(
                    frame,
                    at: point,
                    windowRect: windowRect,
                    screenBounds: screenBounds
               ),
               !role.isEmpty,
               !ScreenshotUIElementPolicy.isIgnoredRole(role),
               !ScreenshotUIElementPolicy.isWindowSized(rect, in: windowRect) {
                candidates = ScreenshotUIElementPolicy.appendingCandidate(
                    candidates,
                    ScreenshotUIElementPolicy.Candidate(rect: rect, role: role)
                )
            }
            element = parent(of: current)
        }
        return candidates
    }

    private struct DescentRoot {
        let element: AXUIElement
        let role: String
        let rect: ScreenshotRect
    }

    private static func descentRoot(
        from hitElement: AXUIElement,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect
    ) -> DescentRoot? {
        var element: AXUIElement? = hitElement
        for _ in 0..<ScreenshotUIElementPolicy.maximumParentDepth {
            guard let current = element else { break }
            let role = attributeString(current, key: kAXRoleAttribute as CFString) ?? ""
            if ScreenshotUIElementPolicy.shouldDescend(role: role),
               let frame = accessibilityFrame(current, screenTop: accessibilityScreenTop) {
                let converted = ScreenshotRect(
                    x: Double(frame.minX),
                    y: Double(frame.minY),
                    width: Double(frame.width),
                    height: Double(frame.height)
                )
                if let clipped = converted.intersection(with: screenBounds)?
                    .intersection(with: windowRect) {
                    return DescentRoot(element: current, role: role, rect: clipped.standardized)
                }
            }
            element = parent(of: current)
        }
        return nil
    }

    private static func children(
        of element: AXUIElement,
        point: CGPoint,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        hasBudget: () -> Bool
    ) -> [(id: AXUIElement, role: String, rect: ScreenshotRect)] {
        guard hasBudget() else { return [] }
        AXUIElementSetMessagingTimeout(element, messagingTimeout)

        let chunk = ScreenshotUIElementPolicy.maximumChildrenPerNode
        var start: CFIndex = 0
        var children: [(id: AXUIElement, role: String, rect: ScreenshotRect)] = []
        for _ in 0..<4 {
            guard hasBudget() else { break }
            var values: CFArray?
            let result = AXUIElementCopyAttributeValues(
                element,
                kAXChildrenAttribute as CFString,
                start,
                chunk,
                &values
            )
            guard result == .success, let values else { break }
            let items = values as [AnyObject]
            if items.isEmpty { break }

            var foundContaining = false
            for item in items {
                guard hasBudget() else { break }
                guard CFGetTypeID(item) == AXUIElementGetTypeID() else { continue }
                let child = unsafeDowncast(item, to: AXUIElement.self)
                AXUIElementSetMessagingTimeout(child, messagingTimeout)
                let role = attributeString(child, key: kAXRoleAttribute as CFString) ?? ""
                guard let frame = accessibilityFrame(child, screenTop: accessibilityScreenTop),
                      let rect = usableRect(
                        frame,
                        at: point,
                        windowRect: windowRect,
                        screenBounds: screenBounds
                      ) else {
                    continue
                }
                children.append((child, role, rect))
                foundContaining = true
            }
            if foundContaining || items.count < chunk { break }
            start += chunk
        }
        return children
    }

    private static func copyElement(
        at point: CGPoint,
        application: AXUIElement
    ) -> AXUIElement? {
        var hitElement: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(
            application,
            Float(point.x),
            Float(point.y),
            &hitElement
        )
        guard result == .success else { return nil }
        return hitElement
    }

    private static func usableRect(
        _ frame: CGRect,
        at point: CGPoint,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect
    ) -> ScreenshotRect? {
        guard frame.minX.isFinite,
              frame.minY.isFinite,
              frame.maxX.isFinite,
              frame.maxY.isFinite,
              frame.width >= ScreenshotUIElementPolicy.minimumElementSide,
              frame.height >= ScreenshotUIElementPolicy.minimumElementSide,
              frame.contains(point) else {
            return nil
        }

        let converted = ScreenshotRect(
            x: Double(frame.minX),
            y: Double(frame.minY),
            width: Double(frame.width),
            height: Double(frame.height)
        )
        guard let clipped = converted.intersection(with: screenBounds),
              let insideWindow = clipped.intersection(with: windowRect),
              ScreenshotSelectionPolicy.isValidSelection(insideWindow),
              insideWindow.contains(x: point.x, y: point.y) else {
            return nil
        }
        return insideWindow.standardized
    }

    private static func accessibilityFrame(
        _ element: AXUIElement,
        screenTop: Double
    ) -> CGRect? {
        guard let position = attributeValue(element, key: kAXPositionAttribute as CFString),
              let size = attributeValue(element, key: kAXSizeAttribute as CFString),
              CFGetTypeID(position) == AXValueGetTypeID(),
              CFGetTypeID(size) == AXValueGetTypeID() else {
            return nil
        }

        var topLeft = CGPoint.zero
        var elementSize = CGSize.zero
        let positionValue = unsafeDowncast(position, to: AXValue.self)
        let sizeValue = unsafeDowncast(size, to: AXValue.self)
        guard AXValueGetValue(positionValue, .cgPoint, &topLeft),
              AXValueGetValue(sizeValue, .cgSize, &elementSize) else {
            return nil
        }

        return CGRect(
            x: topLeft.x,
            y: screenTop - topLeft.y - elementSize.height,
            width: elementSize.width,
            height: elementSize.height
        )
    }

    private static func wakeManualIfNeeded(
        _ application: AXUIElement,
        processID: pid_t,
        generation: UInt64
    ) -> Bool {
        wakeLock.lock()
        guard generation == wakeGeneration else {
            wakeLock.unlock()
            return false
        }
        var record = wakes[processID] ?? WakeRecord()
        if record.triedManual {
            wakeLock.unlock()
            return false
        }
        record.triedManual = true
        wakes[processID] = record
        wakeLock.unlock()

        let current = booleanAttribute(application, key: manualAccessibilityAttribute)
        guard ScreenshotAXWakePolicy.shouldSetAttribute(currentValue: current) else {
            return false
        }
        let didSet = setBooleanAttribute(
            application,
            key: manualAccessibilityAttribute,
            value: true
        )
        return commitWakeWrite(
            application,
            processID: processID,
            key: manualAccessibilityAttribute,
            previous: current,
            didSet: didSet,
            generation: generation
        ) { record in
            record.previousManual = current
            record.setManual = didSet
        }
    }

    private static func wakeEnhancedIfNeeded(
        _ application: AXUIElement,
        processID: pid_t,
        generation: UInt64
    ) -> Bool {
        wakeLock.lock()
        guard generation == wakeGeneration else {
            wakeLock.unlock()
            return false
        }
        var record = wakes[processID] ?? WakeRecord()
        if record.triedEnhanced {
            wakeLock.unlock()
            return false
        }
        record.triedEnhanced = true
        wakes[processID] = record
        wakeLock.unlock()

        let current = booleanAttribute(application, key: enhancedUserInterfaceAttribute)
        guard ScreenshotAXWakePolicy.shouldSetAttribute(currentValue: current) else {
            return false
        }
        let didSet = setBooleanAttribute(
            application,
            key: enhancedUserInterfaceAttribute,
            value: true
        )
        return commitWakeWrite(
            application,
            processID: processID,
            key: enhancedUserInterfaceAttribute,
            previous: current,
            didSet: didSet,
            generation: generation
        ) { record in
            record.previousEnhanced = current
            record.setEnhanced = didSet
        }
    }

    /// Records a successful (or failed) AX write. Stale sessions (restore
    /// already incremented the generation or cleared the pid) revert the
    /// attribute we just flipped and do not insert a wake row.
    private static func commitWakeWrite(
        _ application: AXUIElement,
        processID: pid_t,
        key: CFString,
        previous: Bool?,
        didSet: Bool,
        generation: UInt64,
        update: (inout WakeRecord) -> Void
    ) -> Bool {
        wakeLock.lock()
        if generation == wakeGeneration, var existing = wakes[processID] {
            update(&existing)
            wakes[processID] = existing
            wakeLock.unlock()
            return didSet
        }
        wakeLock.unlock()
        if didSet {
            setBooleanAttribute(
                application,
                key: key,
                value: previous ?? false
            )
        }
        return false
    }

    private static func booleanAttribute(
        _ element: AXUIElement,
        key: CFString
    ) -> Bool? {
        guard let value = attributeValue(element, key: key) else { return nil }
        if CFGetTypeID(value) == CFBooleanGetTypeID() {
            return CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
        }
        return value as? Bool
    }

    @discardableResult
    private static func setBooleanAttribute(
        _ element: AXUIElement,
        key: CFString,
        value: Bool
    ) -> Bool {
        AXUIElementSetAttributeValue(
            element,
            key,
            value ? kCFBooleanTrue : kCFBooleanFalse
        ) == .success
    }

    private static func attributeValue(
        _ element: AXUIElement,
        key: CFString
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key, &value) == .success else {
            return nil
        }
        return value
    }

    private static func attributeString(
        _ element: AXUIElement,
        key: CFString
    ) -> String? {
        guard let value = attributeValue(element, key: key) else { return nil }
        return value as? String
    }

    private static func parent(of element: AXUIElement) -> AXUIElement? {
        guard let value = attributeValue(element, key: kAXParentAttribute as CFString),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }
}
