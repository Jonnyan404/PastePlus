import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os
import PastePlusCore

/// Finds the smallest useful accessibility element under a screen point.
///
/// Chromium apps expose a real tree after AXManualAccessibility. Electron often
/// ignores that attribute and only honors AXEnhancedUserInterface on the app
/// and its windows, then debounces complete-mode by ~2s. We scope wake writes
/// strictly to Chromium/Electron/CEF bundles, request wake once per pid, and do
/// not write the attributes back on normal exit (restoring false cancels
/// Electron's pending enable).
enum ScreenshotUIElementDetector {
    // CFString / CFArray are not Sendable; these keys are immutable CF constants.
    nonisolated(unsafe) private static let manualAccessibilityAttribute = "AXManualAccessibility" as CFString
    nonisolated(unsafe) private static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface" as CFString
    nonisolated(unsafe) private static let ancestorAttributes: CFArray = [
        kAXRoleAttribute as CFString,
        kAXPositionAttribute as CFString,
        kAXSizeAttribute as CFString,
        kAXParentAttribute as CFString
    ] as CFArray
    nonisolated(unsafe) private static let childAttributes: CFArray = [
        kAXRoleAttribute as CFString,
        kAXPositionAttribute as CFString,
        kAXSizeAttribute as CFString
    ] as CFArray

    private static let messagingTimeout: Float = 0.035
    private static let timeoutSignalFloorNanoseconds: UInt64 = 25_000_000
    private static let consecutiveTimeoutThreshold = 2
    private static let pidBackoffNanoseconds: UInt64 = 1_500_000_000
    private static let recentWakeWindowNanoseconds: UInt64 = 2_200_000_000

    /// Cooperative cancellation flag checked before every AX IPC step.
    final class CancellationFlag: Sendable {
        private let cancelled = OSAllocatedUnfairLock<Bool>(initialState: false)

        func cancel() {
            cancelled.withLock { $0 = true }
        }

        var isCancelled: Bool {
            cancelled.withLock { $0 }
        }
    }

    struct ResolvedProcess: Sendable {
        let axPID: pid_t
        let requiresWake: Bool
    }

    /// MainActor-captured per-session snapshot avoiding off-main-thread
    /// `NSWorkspace` / `NSRunningApplication` / `AXIsProcessTrusted` lookups.
    struct SessionContext: Sendable {
        let isAccessibilityTrusted: Bool
        let processes: [pid_t: ResolvedProcess]

        static let empty = SessionContext(isAccessibilityTrusted: false, processes: [:])

        func resolved(for windowOwnerPID: pid_t) -> ResolvedProcess {
            processes[windowOwnerPID] ?? ResolvedProcess(axPID: windowOwnerPID, requiresWake: false)
        }
    }

    struct DetectionResult: Sendable {
        let candidates: [ScreenshotUIElementPolicy.Candidate]
        let preferred: ScreenshotRect?
        let discoveredElements: [ScreenshotSpatialIndex.ElementEntry]
        let exploredLeafRect: ScreenshotRect?
        let didTriggerWake: Bool
        let timedOut: Bool
        /// True when detection hit timeout, cancellation, time budget, or descent
        /// inspection caps so callers skip recording `exploredPoint` deadzones.
        let isIncomplete: Bool

        static let empty = DetectionResult(
            candidates: [],
            preferred: nil,
            discoveredElements: [],
            exploredLeafRect: nil,
            didTriggerWake: false,
            timedOut: false,
            isIncomplete: true
        )
    }

    private struct WakeRecord {
        var triedManual = false
        var setManual = false
        var previousManual: Bool?
        var triedEnhanced = false
        var setEnhanced = false
        var previousEnhanced: Bool?
        var wokeAtNanoseconds: UInt64?
    }

    private struct TimeoutRecord {
        var consecutiveTimeouts = 0
        var backoffUntilNanoseconds: UInt64 = 0
    }

    private struct WakeState {
        var wakes: [pid_t: WakeRecord] = [:]
        var generation: UInt64 = 0
    }

    private static let wakeState = OSAllocatedUnfairLock<WakeState>(initialState: WakeState())
    private static let timeoutState = OSAllocatedUnfairLock<[pid_t: TimeoutRecord]>(initialState: [:])
    private static let queuePool = OSAllocatedUnfairLock<[pid_t: DispatchQueue]>(initialState: [:])
    private static let bundleWakeCache = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])

    static func currentWakeGeneration() -> UInt64 {
        wakeState.withLock { $0.generation }
    }

    /// Ends the selecting session. Does **not** write AX attributes back.
    /// Electron debounces Manual/Enhanced by ~2s and cancels that timer if we
    /// set the attributes to false; restoring would make Electron snap impossible.
    static func restoreAwakenedProcesses() {
        wakeState.withLock { state in
            state.generation &+= 1
        }
        timeoutState.withLock { $0.removeAll(keepingCapacity: false) }
    }

    /// Snapshots `AXIsProcessTrusted()` and `NSWorkspace.shared.runningApplications`
    /// once on `@MainActor` at capture start, and prunes exited PIDs from static caches.
    @MainActor
    static func makeSessionContext(for ownerPIDs: [pid_t]) -> SessionContext {
        let trusted = AXIsProcessTrusted()
        let running = NSWorkspace.shared.runningApplications
        var livePIDs = Set<pid_t>()
        livePIDs.reserveCapacity(running.count)
        var byPID: [pid_t: NSRunningApplication] = [:]
        var byBundlePath: [String: NSRunningApplication] = [:]
        byPID.reserveCapacity(running.count)
        byBundlePath.reserveCapacity(running.count)

        for app in running {
            let pid = app.processIdentifier
            livePIDs.insert(pid)
            byPID[pid] = app
            if let path = app.bundleURL?.path, byBundlePath[path] == nil {
                byBundlePath[path] = app
            }
        }

        pruneExitedProcesses(livePIDs: livePIDs)

        var resolvedMap: [pid_t: ResolvedProcess] = [:]
        for ownerPID in Set(ownerPIDs) {
            guard let app = byPID[ownerPID] else {
                resolvedMap[ownerPID] = ResolvedProcess(axPID: ownerPID, requiresWake: false)
                continue
            }
            let rawPath = app.bundleURL?.path
            var targetApp = app
            var isHelperResolved = false
            if let rawPath,
               let hostPath = ScreenshotAXHostProcess.hostBundlePath(fromHelperPath: rawPath) {
                isHelperResolved = true
                if let hostApp = byBundlePath[hostPath] {
                    targetApp = hostApp
                }
            }
            let requiresWake = isLazyAXApp(
                bundleIdentifier: targetApp.bundleIdentifier,
                bundlePath: targetApp.bundleURL?.path,
                isHelperResolved: isHelperResolved
            )
            resolvedMap[ownerPID] = ResolvedProcess(
                axPID: targetApp.processIdentifier,
                requiresWake: requiresWake
            )
        }

        return SessionContext(isAccessibilityTrusted: trusted, processes: resolvedMap)
    }

    /// Proactively requests lightweight `AXManualAccessibility` on a dedicated
    /// per-PID queue at `t=0` ONLY for Chromium/Electron/CEF apps.
    static func prewarmManualWakeIfNeeded(
        processID: pid_t,
        sessionContext: SessionContext,
        generation: UInt64
    ) {
        guard sessionContext.isAccessibilityTrusted else { return }
        let resolved = sessionContext.resolved(for: processID)
        guard resolved.requiresWake else { return }
        let axPID = resolved.axPID
        let needsCheck = wakeState.withLock { state -> Bool in
            guard state.generation == generation else { return false }
            return state.wakes[axPID]?.triedManual != true
        }
        guard needsCheck else { return }

        axQueue(for: axPID).async {
            var timedOut = false
            let application = AXUIElementCreateApplication(axPID)
            AXUIElementSetMessagingTimeout(application, messagingTimeout)
            _ = wakeManualIfNeeded(
                application,
                processID: axPID,
                generation: generation,
                timedOut: &timedOut
            )
        }
    }

    /// Runs AX element detection off Swift's cooperative thread pool on a
    /// per-PID serial DispatchQueue with cooperative cancellation.
    static func detectCandidatesAsync(
        at point: CGPoint,
        processID: pid_t,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        generation: UInt64,
        sessionContext: SessionContext,
        cancellation: CancellationFlag
    ) async -> DetectionResult {
        guard sessionContext.isAccessibilityTrusted,
              !cancellation.isCancelled,
              windowRect.area > 0,
              screenBounds.area > 0 else {
            return .empty
        }

        let resolved = sessionContext.resolved(for: processID)
        let queue = axQueue(for: resolved.axPID)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !cancellation.isCancelled else {
                        continuation.resume(returning: .empty)
                        return
                    }
                    let result = detectCandidates(
                        at: point,
                        resolvedProcess: resolved,
                        accessibilityScreenTop: accessibilityScreenTop,
                        windowRect: windowRect,
                        screenBounds: screenBounds,
                        generation: generation,
                        cancellation: cancellation
                    )
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func detectCandidates(
        at point: CGPoint,
        resolvedProcess: ResolvedProcess,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        generation: UInt64,
        cancellation: CancellationFlag
    ) -> DetectionResult {
        let axPID = resolvedProcess.axPID
        let now = DispatchTime.now().uptimeNanoseconds
        if isPIDInBackoff(axPID, now: now) {
            return DetectionResult(
                candidates: [],
                preferred: nil,
                discoveredElements: [],
                exploredLeafRect: nil,
                didTriggerWake: false,
                timedOut: true,
                isIncomplete: true
            )
        }

        let started = now
        func hasBudget() -> Bool {
            !cancellation.isCancelled && ScreenshotUIElementPolicy.hasRemainingBudget(
                elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds &- started
            )
        }

        let application = AXUIElementCreateApplication(axPID)
        AXUIElementSetMessagingTimeout(application, messagingTimeout)

        var timedOut = false
        var didWakeThisCall = false
        if resolvedProcess.requiresWake {
            let justWokeManual = wakeManualIfNeeded(
                application,
                processID: axPID,
                generation: generation,
                timedOut: &timedOut
            )
            didWakeThisCall = didWakeThisCall || justWokeManual
            guard !timedOut, hasBudget() else {
                return DetectionResult(
                    candidates: [],
                    preferred: nil,
                    discoveredElements: [],
                    exploredLeafRect: nil,
                    didTriggerWake: didWakeThisCall,
                    timedOut: timedOut,
                    isIncomplete: true
                )
            }
        }

        let accessibilityPoint = CGPoint(
            x: point.x,
            y: accessibilityScreenTop - point.y
        )

        var hit = copyElement(
            at: accessibilityPoint,
            application: application,
            processID: axPID,
            timedOut: &timedOut
        )
        if hit == nil, didWakeThisCall, !timedOut, hasBudget() {
            hit = copyElement(
                at: accessibilityPoint,
                application: application,
                processID: axPID,
                timedOut: &timedOut
            )
        }

        var ancestorResult = collectAncestorsIfPossible(
            hit: hit,
            point: point,
            accessibilityScreenTop: accessibilityScreenTop,
            windowRect: windowRect,
            screenBounds: screenBounds,
            processID: axPID,
            hasBudget: hasBudget,
            timedOut: &timedOut
        )

        // Electron often ignores AXManualAccessibility and only builds a
        // complete tree after AXEnhancedUserInterface on the app *and* windows.
        // Strictly scoped to Chromium/Electron/CEF apps when the initial probe
        // returned no sub-window elements (or stopped at an empty AXWebArea);
        // never re-run on repeated `hit == nil` hovers once tried.
        let needsEnhancedWake = ancestorResult.candidates.isEmpty
            || ancestorResult.hitNode?.role == "AXWebArea"
        if resolvedProcess.requiresWake,
           !timedOut,
           needsEnhancedWake,
           hasBudget() {
            let justWokeEnhanced = wakeEnhancedIfNeeded(
                application,
                processID: axPID,
                generation: generation,
                timedOut: &timedOut
            )
            if justWokeEnhanced {
                didWakeThisCall = true
                applyEnhancedToWindows(
                    application,
                    processID: axPID,
                    hasBudget: hasBudget,
                    timedOut: &timedOut
                )
                if !timedOut, hasBudget() {
                    hit = copyElement(
                        at: accessibilityPoint,
                        application: application,
                        processID: axPID,
                        timedOut: &timedOut
                    )
                    ancestorResult = collectAncestorsIfPossible(
                        hit: hit,
                        point: point,
                        accessibilityScreenTop: accessibilityScreenTop,
                        windowRect: windowRect,
                        screenBounds: screenBounds,
                        processID: axPID,
                        hasBudget: hasBudget,
                        timedOut: &timedOut
                    )
                }
            }
        }

        var candidates = ancestorResult.candidates
        var discovered = ancestorResult.discovered
        var exploredLeafRect: ScreenshotRect? = nil

        let recentlyWoken = resolvedProcess.requiresWake && (
            didWakeThisCall || isRecentlyAwakened(processID: axPID, now: DispatchTime.now().uptimeNanoseconds)
        )

        guard let hitNode = ancestorResult.hitNode else {
            return DetectionResult(
                candidates: candidates,
                preferred: ScreenshotUIElementPolicy.pickBestCandidate(candidates),
                discoveredElements: discovered,
                exploredLeafRect: nil,
                didTriggerWake: recentlyWoken,
                timedOut: timedOut,
                isIncomplete: timedOut || cancellation.isCancelled || !hasBudget()
            )
        }

        // Only descend when `hit` itself is a descendable container (or AXRow/AXCell
        // to reach inner buttons/links/images). Never walk up from an already-hit
        // leaf such as AXStaticText to scan parent siblings.
        if !ScreenshotUIElementPolicy.shouldDescend(role: hitNode.role) {
            if ScreenshotUIElementPolicy.isAtomicLeafRole(hitNode.role),
               let rect = hitNode.usableRect {
                exploredLeafRect = rect
            }
            return DetectionResult(
                candidates: candidates,
                preferred: ScreenshotUIElementPolicy.pickBestCandidate(candidates),
                discoveredElements: discovered,
                exploredLeafRect: exploredLeafRect,
                didTriggerWake: recentlyWoken,
                timedOut: timedOut,
                isIncomplete: timedOut || cancellation.isCancelled || !hasBudget()
            )
        }

        var hitDescentCap = false
        if hasBudget(), !timedOut, let rootRect = hitNode.clippedRect {
            var inspectedChildren = 0
            var rootHadAnyUsableChild = false
            let baseDepth = ancestorResult.hitDepth
            let descended = ScreenshotUIElementDescent.collect(
                rootID: DescentNodeID(element: hitNode.element, depth: baseDepth),
                rootRole: hitNode.role,
                rootRect: rootRect,
                pointX: Double(point.x),
                pointY: Double(point.y),
                window: windowRect,
                hasBudget: {
                    hasBudget() && inspectedChildren < ScreenshotUIElementPolicy.maximumInspectedChildren
                },
                childrenOf: { parent in
                    let fetched = children(
                        of: parent.element,
                        depth: parent.depth + 1,
                        point: point,
                        accessibilityScreenTop: accessibilityScreenTop,
                        windowRect: windowRect,
                        screenBounds: screenBounds,
                        processID: axPID,
                        hasBudget: hasBudget,
                        inspectedChildren: &inspectedChildren,
                        discovered: &discovered,
                        timedOut: &timedOut
                    )
                    if parent.depth == baseDepth && fetched.sawUsableChild {
                        rootHadAnyUsableChild = true
                    }
                    return fetched.containing.map {
                        (id: DescentNodeID(element: $0.element, depth: parent.depth + 1), role: $0.role, rect: $0.rect)
                    }
                }
            )
            hitDescentCap = inspectedChildren >= ScreenshotUIElementPolicy.maximumInspectedChildren
                || descended.count >= ScreenshotUIElementPolicy.maximumCandidates

            // `descended` is post-order (deepest-first) and strictly deeper than
            // `ancestorResult.candidates`, so prepend it before ancestors.
            if !descended.isEmpty {
                var merged: [ScreenshotUIElementPolicy.Candidate] = []
                merged.reserveCapacity(min(descended.count + candidates.count, ScreenshotUIElementPolicy.maximumCandidates))
                for candidate in descended {
                    merged = ScreenshotUIElementPolicy.appendingCandidate(merged, candidate)
                }
                for candidate in candidates {
                    merged = ScreenshotUIElementPolicy.appendingCandidate(merged, candidate)
                }
                candidates = merged
            }

            let descentIncomplete = timedOut || cancellation.isCancelled || !hasBudget() || hitDescentCap
            if let deepestLeaf = descended.first(where: { ScreenshotUIElementPolicy.isAtomicLeafRole($0.role) }) {
                exploredLeafRect = deepestLeaf.rect
            } else if !rootHadAnyUsableChild, !descentIncomplete, let rect = hitNode.usableRect {
                // Container confirmed to have 0 usable children -> safe leaf.
                exploredLeafRect = rect
                discovered.append(
                    ScreenshotSpatialIndex.ElementEntry(
                        rect: rect,
                        role: hitNode.role,
                        depth: baseDepth,
                        isLeaf: true
                    )
                )
            }
        }

        let isIncomplete = timedOut || cancellation.isCancelled || !hasBudget() || hitDescentCap
        return DetectionResult(
            candidates: candidates,
            preferred: ScreenshotUIElementPolicy.pickBestCandidate(candidates),
            discoveredElements: discovered,
            exploredLeafRect: exploredLeafRect,
            didTriggerWake: recentlyWoken,
            timedOut: timedOut,
            isIncomplete: isIncomplete
        )
    }

    // MARK: - Ancestor & Child Queries (Batched CopyMultipleAttributeValues)

    private struct DescentNodeID {
        let element: AXUIElement
        let depth: Int
    }

    private struct HitNodeInfo {
        let element: AXUIElement
        let role: String
        let usableRect: ScreenshotRect?
        let clippedRect: ScreenshotRect?
    }

    private struct AncestorWalkResult {
        let candidates: [ScreenshotUIElementPolicy.Candidate]
        let discovered: [ScreenshotSpatialIndex.ElementEntry]
        let hitNode: HitNodeInfo?
        let hitDepth: Int

        static var empty: AncestorWalkResult {
            AncestorWalkResult(
                candidates: [],
                discovered: [],
                hitNode: nil,
                hitDepth: 0
            )
        }
    }

    private struct BatchedNodeAttributes {
        let role: String
        let frame: CGRect?
        let parent: AXUIElement?
    }

    private struct FetchedChildren {
        let containing: [(element: AXUIElement, role: String, rect: ScreenshotRect)]
        let sawUsableChild: Bool
    }

    private static func collectAncestorsIfPossible(
        hit: AXUIElement?,
        point: CGPoint,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        processID: pid_t,
        hasBudget: () -> Bool,
        timedOut: inout Bool
    ) -> AncestorWalkResult {
        guard let hit else { return .empty }
        return collectAncestors(
            from: hit,
            point: point,
            accessibilityScreenTop: accessibilityScreenTop,
            windowRect: windowRect,
            screenBounds: screenBounds,
            processID: processID,
            hasBudget: hasBudget,
            timedOut: &timedOut
        )
    }

    private static func collectAncestors(
        from hitElement: AXUIElement,
        point: CGPoint,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        processID: pid_t,
        hasBudget: () -> Bool,
        timedOut: inout Bool
    ) -> AncestorWalkResult {
        var candidates: [ScreenshotUIElementPolicy.Candidate] = []
        var rawDiscovered: [(rect: ScreenshotRect, role: String, isDirectHit: Bool)] = []
        var hitNode: HitNodeInfo?
        var element: AXUIElement? = hitElement

        for step in 0..<ScreenshotUIElementPolicy.maximumParentDepth {
            guard hasBudget() else { break }
            guard let current = element else { break }
            AXUIElementSetMessagingTimeout(current, messagingTimeout)

            guard let attrs = copyBatchedAttributes(
                current,
                includeParent: true,
                screenTop: accessibilityScreenTop,
                processID: processID,
                hasBudget: hasBudget,
                timedOut: &timedOut
            ) else {
                break
            }

            let role = attrs.role
            let clipped = attrs.frame.flatMap {
                clippedRect($0, windowRect: windowRect, screenBounds: screenBounds)
            }
            let usable = attrs.frame.flatMap {
                usableRect($0, at: point, windowRect: windowRect, screenBounds: screenBounds)
            }

            if step == 0 {
                hitNode = HitNodeInfo(
                    element: current,
                    role: role,
                    usableRect: usable,
                    clippedRect: clipped
                )
            }

            if role == "AXWindow" || role == "AXApplication" {
                break
            }

            if let rect = usable,
               !role.isEmpty,
               !ScreenshotUIElementPolicy.isIgnoredRole(role),
               !ScreenshotUIElementPolicy.isWindowSized(rect, in: windowRect) {
                candidates = ScreenshotUIElementPolicy.appendingCandidate(
                    candidates,
                    ScreenshotUIElementPolicy.Candidate(rect: rect, role: role)
                )
                rawDiscovered.append((rect: rect, role: role, isDirectHit: step == 0))
            }

            element = attrs.parent
        }

        // Convert deepest-first order into increasing depth (outermost = 0, hit = count - 1).
        // Strict ancestors (`!isDirectHit`) provably contain children and MUST NOT
        // be marked `isLeaf = true`, even if their role is non-descendable (e.g. AXSheet,
        // AXPopover, AXLink, AXImage).
        let count = rawDiscovered.count
        let discovered: [ScreenshotSpatialIndex.ElementEntry] = rawDiscovered.enumerated().map { index, item in
            let isLeaf = item.isDirectHit && ScreenshotUIElementPolicy.isAtomicLeafRole(item.role)
            return ScreenshotSpatialIndex.ElementEntry(
                rect: item.rect,
                role: item.role,
                depth: max(0, count - 1 - index),
                isLeaf: isLeaf
            )
        }

        return AncestorWalkResult(
            candidates: candidates,
            discovered: discovered,
            hitNode: hitNode,
            hitDepth: max(count, 1)
        )
    }

    private static func children(
        of element: AXUIElement,
        depth: Int,
        point: CGPoint,
        accessibilityScreenTop: Double,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect,
        processID: pid_t,
        hasBudget: () -> Bool,
        inspectedChildren: inout Int,
        discovered: inout [ScreenshotSpatialIndex.ElementEntry],
        timedOut: inout Bool
    ) -> FetchedChildren {
        guard hasBudget(),
              inspectedChildren < ScreenshotUIElementPolicy.maximumInspectedChildren else {
            return FetchedChildren(containing: [], sawUsableChild: false)
        }
        AXUIElementSetMessagingTimeout(element, messagingTimeout)

        let chunk = ScreenshotUIElementPolicy.maximumChildrenPerNode
        var start: CFIndex = 0
        var containing: [(element: AXUIElement, role: String, rect: ScreenshotRect)] = []
        var sawUsableChild = false

        for _ in 0..<4 {
            guard hasBudget(),
                  inspectedChildren < ScreenshotUIElementPolicy.maximumInspectedChildren else {
                break
            }
            var values: CFArray?
            let callStarted = DispatchTime.now().uptimeNanoseconds
            let result = AXUIElementCopyAttributeValues(
                element,
                kAXChildrenAttribute as CFString,
                start,
                chunk,
                &values
            )
            recordAXOutcome(result, elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds &- callStarted, processID: processID, timedOut: &timedOut)
            guard result == .success, let values else { break }
            let items = values as [AnyObject]
            if items.isEmpty { break }

            var foundContaining = false
            for item in items {
                guard hasBudget(),
                      inspectedChildren < ScreenshotUIElementPolicy.maximumInspectedChildren else {
                    break
                }
                guard CFGetTypeID(item) == AXUIElementGetTypeID() else { continue }
                let child = unsafeDowncast(item, to: AXUIElement.self)
                AXUIElementSetMessagingTimeout(child, messagingTimeout)
                inspectedChildren += 1

                guard let attrs = copyBatchedAttributes(
                    child,
                    includeParent: false,
                    screenTop: accessibilityScreenTop,
                    processID: processID,
                    hasBudget: hasBudget,
                    timedOut: &timedOut
                ) else {
                    if timedOut { break }
                    continue
                }

                guard let frame = attrs.frame,
                      let cacheRect = cacheableRect(
                        frame,
                        windowRect: windowRect,
                        screenBounds: screenBounds
                      ) else {
                    continue
                }

                sawUsableChild = true
                let role = attrs.role
                if !role.isEmpty,
                   !ScreenshotUIElementPolicy.isIgnoredRole(role),
                   !ScreenshotUIElementPolicy.isWindowSized(cacheRect, in: windowRect) {
                    discovered.append(
                        ScreenshotSpatialIndex.ElementEntry(
                            rect: cacheRect,
                            role: role,
                            depth: depth
                        )
                    )
                }

                if frame.contains(point), cacheRect.contains(x: Double(point.x), y: Double(point.y)) {
                    containing.append((child, role, cacheRect))
                    foundContaining = true
                }
            }
            if timedOut || foundContaining || items.count < chunk { break }
            start += chunk
        }
        return FetchedChildren(containing: containing, sawUsableChild: sawUsableChild)
    }

    private static func copyBatchedAttributes(
        _ element: AXUIElement,
        includeParent: Bool,
        screenTop: Double,
        processID: pid_t,
        hasBudget: () -> Bool,
        timedOut: inout Bool
    ) -> BatchedNodeAttributes? {
        var values: CFArray?
        let attributes = includeParent ? ancestorAttributes : childAttributes
        let started = DispatchTime.now().uptimeNanoseconds
        let result = AXUIElementCopyMultipleAttributeValues(
            element,
            attributes,
            [],
            &values
        )
        recordAXOutcome(
            result,
            elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds &- started,
            processID: processID,
            timedOut: &timedOut
        )
        if result == .notImplemented || result == .attributeUnsupported {
            return copyIndividualAttributes(
                element,
                includeParent: includeParent,
                screenTop: screenTop,
                processID: processID,
                hasBudget: hasBudget,
                timedOut: &timedOut
            )
        }
        guard result == .success, let values else { return nil }
        let array = values as [AnyObject]
        let expectedCount = includeParent ? 4 : 3
        guard array.count >= expectedCount else { return nil }

        let role = (array[0] as? String) ?? ""
        let frame = extractFrame(positionObj: array[1], sizeObj: array[2], screenTop: screenTop)
        let parent: AXUIElement?
        if includeParent, CFGetTypeID(array[3]) == AXUIElementGetTypeID() {
            parent = unsafeDowncast(array[3], to: AXUIElement.self)
        } else {
            parent = nil
        }

        return BatchedNodeAttributes(role: role, frame: frame, parent: parent)
    }

    private static func copyIndividualAttributes(
        _ element: AXUIElement,
        includeParent: Bool,
        screenTop: Double,
        processID: pid_t,
        hasBudget: () -> Bool,
        timedOut: inout Bool
    ) -> BatchedNodeAttributes? {
        guard hasBudget() else { return nil }
        let role = (attributeValue(
            element,
            key: kAXRoleAttribute as CFString,
            processID: processID,
            timedOut: &timedOut
        ) as? String) ?? ""
        guard !timedOut, hasBudget() else { return nil }

        let frame: CGRect?
        if let pos = attributeValue(
            element,
            key: kAXPositionAttribute as CFString,
            processID: processID,
            timedOut: &timedOut
        ), !timedOut, hasBudget(),
           let size = attributeValue(
            element,
            key: kAXSizeAttribute as CFString,
            processID: processID,
            timedOut: &timedOut
        ) {
            frame = extractFrame(positionObj: pos, sizeObj: size, screenTop: screenTop)
        } else {
            frame = nil
        }

        let parent: AXUIElement?
        if includeParent,
           !timedOut,
           hasBudget(),
           let parentObj = attributeValue(
            element,
            key: kAXParentAttribute as CFString,
            processID: processID,
            timedOut: &timedOut
        ), CFGetTypeID(parentObj) == AXUIElementGetTypeID() {
            parent = unsafeDowncast(parentObj, to: AXUIElement.self)
        } else {
            parent = nil
        }

        return BatchedNodeAttributes(role: role, frame: frame, parent: parent)
    }

    private static func extractFrame(
        positionObj: AnyObject,
        sizeObj: AnyObject,
        screenTop: Double
    ) -> CGRect? {
        guard CFGetTypeID(positionObj) == AXValueGetTypeID(),
              CFGetTypeID(sizeObj) == AXValueGetTypeID() else {
            return nil
        }
        var topLeft = CGPoint.zero
        var elementSize = CGSize.zero
        let posVal = unsafeDowncast(positionObj, to: AXValue.self)
        let sizeVal = unsafeDowncast(sizeObj, to: AXValue.self)
        guard AXValueGetValue(posVal, .cgPoint, &topLeft),
              AXValueGetValue(sizeVal, .cgSize, &elementSize) else {
            return nil
        }
        return CGRect(
            x: topLeft.x,
            y: screenTop - topLeft.y - elementSize.height,
            width: elementSize.width,
            height: elementSize.height
        )
    }

    private static func copyElement(
        at point: CGPoint,
        application: AXUIElement,
        processID: pid_t,
        timedOut: inout Bool
    ) -> AXUIElement? {
        var hitElement: AXUIElement?
        let started = DispatchTime.now().uptimeNanoseconds
        let result = AXUIElementCopyElementAtPosition(
            application,
            Float(point.x),
            Float(point.y),
            &hitElement
        )
        recordAXOutcome(
            result,
            elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds &- started,
            processID: processID,
            timedOut: &timedOut
        )
        guard result == .success else { return nil }
        return hitElement
    }

    private static func clippedRect(
        _ frame: CGRect,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect
    ) -> ScreenshotRect? {
        guard frame.minX.isFinite,
              frame.minY.isFinite,
              frame.maxX.isFinite,
              frame.maxY.isFinite else {
            return nil
        }
        let converted = ScreenshotRect(
            x: Double(frame.minX),
            y: Double(frame.minY),
            width: Double(frame.width),
            height: Double(frame.height)
        )
        return converted
            .intersection(with: screenBounds)?
            .intersection(with: windowRect)?
            .standardized
    }

    private static func cacheableRect(
        _ frame: CGRect,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect
    ) -> ScreenshotRect? {
        guard frame.minX.isFinite,
              frame.minY.isFinite,
              frame.maxX.isFinite,
              frame.maxY.isFinite,
              frame.width >= ScreenshotUIElementPolicy.minimumElementSide,
              frame.height >= ScreenshotUIElementPolicy.minimumElementSide else {
            return nil
        }
        guard let insideWindow = clippedRect(frame, windowRect: windowRect, screenBounds: screenBounds),
              insideWindow.width >= ScreenshotUIElementPolicy.minimumElementSide,
              insideWindow.height >= ScreenshotUIElementPolicy.minimumElementSide,
              ScreenshotSelectionPolicy.isValidSelection(insideWindow) else {
            return nil
        }
        return insideWindow
    }

    private static func usableRect(
        _ frame: CGRect,
        at point: CGPoint,
        windowRect: ScreenshotRect,
        screenBounds: ScreenshotRect
    ) -> ScreenshotRect? {
        guard frame.contains(point),
              let insideWindow = cacheableRect(frame, windowRect: windowRect, screenBounds: screenBounds),
              insideWindow.contains(x: Double(point.x), y: Double(point.y)) else {
            return nil
        }
        return insideWindow
    }

    // MARK: - Wake Management

    private static func applyEnhancedToWindows(
        _ application: AXUIElement,
        processID: pid_t,
        hasBudget: () -> Bool,
        timedOut: inout Bool
    ) {
        guard hasBudget() else { return }
        var windows: CFTypeRef?
        let started = DispatchTime.now().uptimeNanoseconds
        let result = AXUIElementCopyAttributeValue(
            application,
            kAXWindowsAttribute as CFString,
            &windows
        )
        recordAXOutcome(
            result,
            elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds &- started,
            processID: processID,
            timedOut: &timedOut
        )
        guard result == .success else { return }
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
            guard !timedOut, hasBudget() else { break }
            AXUIElementSetMessagingTimeout(window, messagingTimeout)
            setBooleanAttribute(
                window,
                key: enhancedUserInterfaceAttribute,
                value: true,
                processID: processID,
                timedOut: &timedOut
            )
        }
    }

    private static func wakeManualIfNeeded(
        _ application: AXUIElement,
        processID: pid_t,
        generation: UInt64,
        timedOut: inout Bool
    ) -> Bool {
        let shouldAttempt = wakeState.withLock { state -> Bool in
            guard state.generation == generation else { return false }
            var record = state.wakes[processID] ?? WakeRecord()
            if record.triedManual { return false }
            record.triedManual = true
            state.wakes[processID] = record
            return true
        }
        guard shouldAttempt else { return false }

        let current = booleanAttribute(
            application,
            key: manualAccessibilityAttribute,
            processID: processID,
            timedOut: &timedOut
        )
        if timedOut {
            clearWakeAttempt(processID: processID) { record in
                record.triedManual = false
            }
            return false
        }
        guard ScreenshotAXWakePolicy.shouldSetAttribute(currentValue: current) else {
            return false
        }
        let didSet = setBooleanAttribute(
            application,
            key: manualAccessibilityAttribute,
            value: true,
            processID: processID,
            timedOut: &timedOut
        )
        return commitWakeWrite(
            application,
            processID: processID,
            key: manualAccessibilityAttribute,
            previous: current,
            didSet: didSet,
            generation: generation,
            onCommit: { record in
                if didSet {
                    record.previousManual = current
                    record.setManual = true
                    record.wokeAtNanoseconds = DispatchTime.now().uptimeNanoseconds
                } else {
                    // Do not permanently lock out this PID after a transient timeout/failure.
                    record.triedManual = false
                    record.setManual = false
                    record.previousManual = nil
                }
            },
            onRollback: { record in
                record.triedManual = false
                record.setManual = false
                record.previousManual = nil
            }
        )
    }

    private static func wakeEnhancedIfNeeded(
        _ application: AXUIElement,
        processID: pid_t,
        generation: UInt64,
        timedOut: inout Bool
    ) -> Bool {
        let shouldAttempt = wakeState.withLock { state -> Bool in
            guard state.generation == generation else { return false }
            var record = state.wakes[processID] ?? WakeRecord()
            if record.triedEnhanced { return false }
            record.triedEnhanced = true
            state.wakes[processID] = record
            return true
        }
        guard shouldAttempt else { return false }

        let current = booleanAttribute(
            application,
            key: enhancedUserInterfaceAttribute,
            processID: processID,
            timedOut: &timedOut
        )
        if timedOut {
            clearWakeAttempt(processID: processID) { record in
                record.triedEnhanced = false
            }
            return false
        }
        guard ScreenshotAXWakePolicy.shouldSetAttribute(currentValue: current) else {
            return false
        }
        let didSet = setBooleanAttribute(
            application,
            key: enhancedUserInterfaceAttribute,
            value: true,
            processID: processID,
            timedOut: &timedOut
        )
        return commitWakeWrite(
            application,
            processID: processID,
            key: enhancedUserInterfaceAttribute,
            previous: current,
            didSet: didSet,
            generation: generation,
            onCommit: { record in
                if didSet {
                    record.previousEnhanced = current
                    record.setEnhanced = true
                    record.wokeAtNanoseconds = DispatchTime.now().uptimeNanoseconds
                } else {
                    // Do not permanently lock out this PID after a transient timeout/failure.
                    record.triedEnhanced = false
                    record.setEnhanced = false
                    record.previousEnhanced = nil
                }
            },
            onRollback: { record in
                record.triedEnhanced = false
                record.setEnhanced = false
                record.previousEnhanced = nil
            }
        )
    }

    private static func clearWakeAttempt(
        processID: pid_t,
        update: @Sendable (inout WakeRecord) -> Void
    ) {
        wakeState.withLock { state in
            guard var existing = state.wakes[processID] else { return }
            update(&existing)
            if !existing.triedManual && !existing.triedEnhanced {
                state.wakes.removeValue(forKey: processID)
            } else {
                state.wakes[processID] = existing
            }
        }
    }

    /// Records a successful (or failed) AX write. Stale sessions (restore
    /// already incremented the generation) revert both the AX attribute and the
    /// in-memory `tried*` flag so future sessions can still wake the process.
    private static func commitWakeWrite(
        _ application: AXUIElement,
        processID: pid_t,
        key: CFString,
        previous: Bool?,
        didSet: Bool,
        generation: UInt64,
        onCommit: @Sendable (inout WakeRecord) -> Void,
        onRollback: @Sendable (inout WakeRecord) -> Void
    ) -> Bool {
        let committed = wakeState.withLock { state -> Bool in
            if state.generation == generation, var existing = state.wakes[processID] {
                onCommit(&existing)
                if !existing.triedManual && !existing.triedEnhanced {
                    state.wakes.removeValue(forKey: processID)
                } else {
                    state.wakes[processID] = existing
                }
                return true
            }
            if var existing = state.wakes[processID] {
                onRollback(&existing)
                if !existing.triedManual && !existing.triedEnhanced {
                    state.wakes.removeValue(forKey: processID)
                } else {
                    state.wakes[processID] = existing
                }
            }
            return false
        }
        if committed {
            return didSet
        }
        if let restoreValue = ScreenshotAXWakePolicy.restoreValue(didSet: didSet, previous: previous) {
            var ignoredTimeout = false
            setBooleanAttribute(
                application,
                key: key,
                value: restoreValue,
                processID: nil,
                timedOut: &ignoredTimeout
            )
        }
        return false
    }

    private static func isRecentlyAwakened(processID: pid_t, now: UInt64) -> Bool {
        wakeState.withLock { state in
            guard let wokeAt = state.wakes[processID]?.wokeAtNanoseconds else { return false }
            return (now &- wokeAt) < recentWakeWindowNanoseconds
        }
    }

    // MARK: - Queue Pool, Circuit Breaker & Bundle Inspection

    private static func axQueue(for pid: pid_t) -> DispatchQueue {
        queuePool.withLock { pool in
            if let existing = pool[pid] {
                return existing
            }
            let queue = DispatchQueue(
                label: "local.pasteplus.ax.pid.\(pid)",
                qos: .userInitiated
            )
            pool[pid] = queue
            return queue
        }
    }

    private static func isPIDInBackoff(_ pid: pid_t, now: UInt64) -> Bool {
        timeoutState.withLock { map in
            guard let record = map[pid] else { return false }
            return now < record.backoffUntilNanoseconds
        }
    }

    private static func recordAXOutcome(
        _ error: AXError,
        elapsedNanoseconds: UInt64,
        processID: pid_t,
        timedOut: inout Bool
    ) {
        if error == .cannotComplete && elapsedNanoseconds >= timeoutSignalFloorNanoseconds {
            timedOut = true
            let now = DispatchTime.now().uptimeNanoseconds
            timeoutState.withLock { map in
                var record = map[processID] ?? TimeoutRecord()
                record.consecutiveTimeouts += 1
                if record.consecutiveTimeouts >= consecutiveTimeoutThreshold {
                    record.backoffUntilNanoseconds = now &+ pidBackoffNanoseconds
                }
                map[processID] = record
            }
        } else if error == .success {
            timeoutState.withLock { map in
                if map[processID] != nil {
                    map.removeValue(forKey: processID)
                }
            }
        }
    }

    private static func pruneExitedProcesses(livePIDs: Set<pid_t>) {
        wakeState.withLock { state in
            state.wakes = state.wakes.filter { livePIDs.contains($0.key) }
        }
        queuePool.withLock { pool in
            pool = pool.filter { livePIDs.contains($0.key) }
        }
        timeoutState.withLock { map in
            map.removeAll(keepingCapacity: false)
        }
    }

    private static func isLazyAXApp(
        bundleIdentifier: String?,
        bundlePath: String?,
        isHelperResolved: Bool
    ) -> Bool {
        if isHelperResolved || ScreenshotAXHostProcess.matchesKnownLazyAXBundleIdentifier(bundleIdentifier) {
            return true
        }
        let cacheKey = bundlePath ?? bundleIdentifier
        if let cacheKey, let cached = bundleWakeCache.withLock({ $0[cacheKey] }) {
            return cached
        }
        var frameworkEntries: [String] = []
        if let bundlePath {
            let frameworksPath = (bundlePath as NSString).appendingPathComponent("Contents/Frameworks")
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: frameworksPath) {
                frameworkEntries = entries
            }
        }
        let result = ScreenshotAXHostProcess.requiresAccessibilityWake(
            bundleIdentifier: bundleIdentifier,
            frameworkEntries: frameworkEntries,
            isHelperResolved: false
        )
        if let cacheKey {
            bundleWakeCache.withLock { $0[cacheKey] = result }
        }
        return result
    }

    // MARK: - Low-Level AX Attribute Helpers

    private static func booleanAttribute(
        _ element: AXUIElement,
        key: CFString,
        processID: pid_t?,
        timedOut: inout Bool
    ) -> Bool? {
        guard let value = attributeValue(
            element,
            key: key,
            processID: processID,
            timedOut: &timedOut
        ) else { return nil }
        if CFGetTypeID(value) == CFBooleanGetTypeID() {
            return CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
        }
        return value as? Bool
    }

    @discardableResult
    private static func setBooleanAttribute(
        _ element: AXUIElement,
        key: CFString,
        value: Bool,
        processID: pid_t?,
        timedOut: inout Bool
    ) -> Bool {
        let started = DispatchTime.now().uptimeNanoseconds
        let result = AXUIElementSetAttributeValue(
            element,
            key,
            value ? kCFBooleanTrue : kCFBooleanFalse
        )
        if let processID {
            recordAXOutcome(
                result,
                elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds &- started,
                processID: processID,
                timedOut: &timedOut
            )
        }
        return result == .success
    }

    private static func attributeValue(
        _ element: AXUIElement,
        key: CFString,
        processID: pid_t?,
        timedOut: inout Bool
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        let started = DispatchTime.now().uptimeNanoseconds
        let result = AXUIElementCopyAttributeValue(element, key, &value)
        if let processID {
            recordAXOutcome(
                result,
                elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds &- started,
                processID: processID,
                timedOut: &timedOut
            )
        }
        guard result == .success else { return nil }
        return value
    }
}
