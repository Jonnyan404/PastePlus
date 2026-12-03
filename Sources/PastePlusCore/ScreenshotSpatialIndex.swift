import Foundation

/// Session-scoped frozen-screen geometry cache for screenshot auto-snapping.
///
/// Pure value type with zero retained OS/AX handles. Every lookup resolves the
/// topmost window first so Z-order occlusion is always respected, and retains
/// both leaf and container elements so scroll-wheel hierarchy stepping works
/// instantaneously from memory.
public struct ScreenshotSpatialIndex: Equatable, Sendable {
    public static let maximumElementsPerWindow = 1600
    public static let maximumExploredPointsPerWindow = 256
    public static let exploredPointRadius: Double = 3

    public struct WindowEntry: Equatable, Sendable {
        public let windowID: UInt32
        public let rect: ScreenshotRect
        public let processID: Int32

        public init(windowID: UInt32, rect: ScreenshotRect, processID: Int32) {
            self.windowID = windowID
            self.rect = rect.standardized
            self.processID = processID
        }
    }

    public struct ElementEntry: Equatable, Sendable {
        public let rect: ScreenshotRect
        public let role: String
        public let depth: Int
        public let isPreferred: Bool
        public let isLeaf: Bool

        public init(
            rect: ScreenshotRect,
            role: String,
            depth: Int = 0,
            isPreferred: Bool? = nil,
            isLeaf: Bool? = nil
        ) {
            self.rect = rect.standardized
            self.role = role
            self.depth = depth
            self.isPreferred = isPreferred ?? ScreenshotUIElementPolicy.isPreferredRole(role)
            self.isLeaf = isLeaf ?? ScreenshotUIElementPolicy.isAtomicLeafRole(role)
        }
    }

    public struct QueryResult: Equatable, Sendable {
        public let window: WindowEntry
        /// Deepest-first matching candidates inside `window`.
        public let candidates: [ScreenshotUIElementPolicy.Candidate]
        public let preferred: ScreenshotRect?
        /// True when the pointer lies inside an already-explored leaf rect or
        /// explored deadzone in this window, meaning no AX IPC is needed.
        public let hitExploredLeaf: Bool

        public init(
            window: WindowEntry,
            candidates: [ScreenshotUIElementPolicy.Candidate],
            preferred: ScreenshotRect?,
            hitExploredLeaf: Bool
        ) {
            self.window = window
            self.candidates = candidates
            self.preferred = preferred
            self.hitExploredLeaf = hitExploredLeaf
        }
    }

    private struct RectKey: Hashable, Sendable {
        let minX: Int
        let minY: Int
        let width: Int
        let height: Int

        init(_ rect: ScreenshotRect) {
            let s = rect.standardized
            self.minX = Int(s.minX.rounded())
            self.minY = Int(s.minY.rounded())
            self.width = Int(s.width.rounded())
            self.height = Int(s.height.rounded())
        }
    }

    private struct ExploredPoint: Equatable, Sendable {
        let x: Double
        let y: Double
    }

    private struct WindowBucket: Equatable, Sendable {
        var elements: [ElementEntry] = []
        var keyToIndex: [RectKey: Int] = [:]
        var exploredPoints: [ExploredPoint] = []
    }

    public private(set) var windows: [WindowEntry]
    private var buckets: [UInt32: WindowBucket] = [:]

    public init(windows: [WindowEntry] = []) {
        self.windows = windows
    }

    public mutating func reset(windows: [WindowEntry] = []) {
        self.windows = windows
        self.buckets.removeAll(keepingCapacity: false)
    }

    /// Front-to-back topmost window containing `(x, y)`.
    public func window(atX x: Double, y: Double) -> WindowEntry? {
        windows.first { $0.rect.contains(x: x, y: y) }
    }

    public func elementCount(forWindowID windowID: UInt32) -> Int {
        buckets[windowID]?.elements.count ?? 0
    }

    /// Insert discovered elements (ancestors + descent nodes + inspected siblings)
    /// clipped to `windowID`'s bounds, deduplicating by quantized rect and capping
    /// per-window storage.
    public mutating func insert(
        elements incoming: [ElementEntry],
        forWindowID windowID: UInt32,
        exploredPoint: (x: Double, y: Double)? = nil
    ) {
        guard let window = windows.first(where: { $0.windowID == windowID }) else { return }
        var bucket = buckets[windowID] ?? WindowBucket()

        var droppedByCap = false
        for entry in incoming {
            guard !entry.role.isEmpty,
                  !ScreenshotUIElementPolicy.isIgnoredRole(entry.role),
                  let clipped = entry.rect.intersection(with: window.rect) else {
                continue
            }
            let rect = clipped.standardized
            guard rect.width >= ScreenshotUIElementPolicy.minimumElementSide,
                  rect.height >= ScreenshotUIElementPolicy.minimumElementSide,
                  ScreenshotSelectionPolicy.isValidSelection(rect),
                  !ScreenshotUIElementPolicy.isWindowSized(rect, in: window.rect) else {
                continue
            }

            let normalized = ElementEntry(
                rect: rect,
                role: entry.role,
                depth: entry.depth,
                isPreferred: entry.isPreferred,
                isLeaf: entry.isLeaf
            )
            let key = RectKey(rect)
            if let existingIndex = bucket.keyToIndex[key] {
                bucket.elements[existingIndex] = Self.merged(bucket.elements[existingIndex], normalized)
            } else if bucket.elements.count < Self.maximumElementsPerWindow {
                bucket.keyToIndex[key] = bucket.elements.count
                bucket.elements.append(normalized)
            } else {
                droppedByCap = true
            }
        }

        if !droppedByCap,
           let point = exploredPoint,
           window.rect.contains(x: point.x, y: point.y),
           bucket.exploredPoints.count < Self.maximumExploredPointsPerWindow {
            let radiusSq = (Self.exploredPointRadius * 0.5) * (Self.exploredPointRadius * 0.5)
            let alreadyNear = bucket.exploredPoints.contains { existing in
                let dx = existing.x - point.x
                let dy = existing.y - point.y
                return (dx * dx + dy * dy) <= radiusSq
            }
            if !alreadyNear {
                bucket.exploredPoints.append(ExploredPoint(x: point.x, y: point.y))
            }
        }

        buckets[windowID] = bucket
    }

    /// Resolves topmost window first (enforcing Z-order occlusion), then queries
    /// cached elements strictly within that window.
    public func query(atX x: Double, y: Double) -> QueryResult? {
        guard let topWindow = window(atX: x, y: y) else { return nil }
        guard let bucket = buckets[topWindow.windowID] else {
            return QueryResult(
                window: topWindow,
                candidates: [],
                preferred: nil,
                hitExploredLeaf: false
            )
        }

        var matches: [ElementEntry] = []
        var hitLeaf = false
        for entry in bucket.elements {
            guard entry.rect.contains(x: x, y: y) else { continue }
            matches.append(entry)
            if entry.isLeaf {
                hitLeaf = true
            }
        }

        if !hitLeaf && !bucket.exploredPoints.isEmpty {
            let radiusSq = Self.exploredPointRadius * Self.exploredPointRadius
            for point in bucket.exploredPoints {
                let dx = point.x - x
                let dy = point.y - y
                if (dx * dx + dy * dy) <= radiusSq {
                    hitLeaf = true
                    break
                }
            }
        }

        // Strict weak ordering: quantized integer area is transitive, preventing
        // non-transitive tolerance cycles on near-equal areas.
        matches.sort { lhs, rhs in
            let lhsArea = Int(lhs.rect.area.rounded())
            let rhsArea = Int(rhs.rect.area.rounded())
            if lhsArea != rhsArea {
                return lhsArea < rhsArea
            }
            if lhs.depth != rhs.depth {
                return lhs.depth > rhs.depth
            }
            let lhsRank = Self.roleRank(lhs.role)
            let rhsRank = Self.roleRank(rhs.role)
            if lhsRank != rhsRank {
                return lhsRank > rhsRank
            }
            let lhsPerim = lhs.rect.width + lhs.rect.height
            let rhsPerim = rhs.rect.width + rhs.rect.height
            return lhsPerim < rhsPerim
        }

        var candidates: [ScreenshotUIElementPolicy.Candidate] = []
        candidates.reserveCapacity(min(matches.count, ScreenshotUIElementPolicy.maximumCandidates))
        for entry in matches {
            candidates = ScreenshotUIElementPolicy.appendingCandidate(
                candidates,
                ScreenshotUIElementPolicy.Candidate(rect: entry.rect, role: entry.role)
            )
            if candidates.count >= ScreenshotUIElementPolicy.maximumCandidates {
                break
            }
        }

        return QueryResult(
            window: topWindow,
            candidates: candidates,
            preferred: ScreenshotUIElementPolicy.pickBestCandidate(candidates),
            hitExploredLeaf: hitLeaf
        )
    }

    private static func roleRank(_ role: String) -> Int {
        if ScreenshotUIElementPolicy.isPreferredRole(role) { return 3 }
        if !ScreenshotUIElementPolicy.isContainerRole(role) && !ScreenshotUIElementPolicy.isLeafTextRole(role) {
            return 2
        }
        if !ScreenshotUIElementPolicy.isLeafTextRole(role) { return 1 }
        return 0
    }

    private static func merged(_ existing: ElementEntry, _ incoming: ElementEntry) -> ElementEntry {
        let existingRank = roleRank(existing.role)
        let incomingRank = roleRank(incoming.role)
        let winner: ElementEntry
        if incomingRank != existingRank {
            winner = incomingRank > existingRank ? incoming : existing
        } else if incoming.depth != existing.depth {
            winner = incoming.depth > existing.depth ? incoming : existing
        } else {
            winner = existing
        }
        return ElementEntry(
            rect: winner.rect,
            role: winner.role,
            depth: max(existing.depth, incoming.depth),
            isPreferred: existing.isPreferred || incoming.isPreferred,
            isLeaf: existing.isLeaf || incoming.isLeaf
        )
    }
}
