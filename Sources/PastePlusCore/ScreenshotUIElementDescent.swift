import Foundation

public enum ScreenshotUIElementDescent {
    public static func collect<ID>(
        rootID: ID,
        rootRole: String,
        rootRect: ScreenshotRect,
        pointX: Double,
        pointY: Double,
        window: ScreenshotRect,
        hasBudget: () -> Bool,
        childrenOf: (ID) -> [(id: ID, role: String, rect: ScreenshotRect)]
    ) -> [ScreenshotUIElementPolicy.Candidate] {
        var candidates: [ScreenshotUIElementPolicy.Candidate] = []
        var visited = 0
        walk(
            id: rootID,
            role: rootRole,
            rect: rootRect,
            depth: 0,
            pointX: pointX,
            pointY: pointY,
            window: window,
            hasBudget: hasBudget,
            childrenOf: childrenOf,
            visited: &visited,
            candidates: &candidates
        )
        return candidates
    }

    private static func walk<ID>(
        id: ID,
        role: String,
        rect: ScreenshotRect,
        depth: Int,
        pointX: Double,
        pointY: Double,
        window: ScreenshotRect,
        hasBudget: () -> Bool,
        childrenOf: (ID) -> [(id: ID, role: String, rect: ScreenshotRect)],
        visited: inout Int,
        candidates: inout [ScreenshotUIElementPolicy.Candidate]
    ) {
        guard hasBudget() else { return }
        guard visited < ScreenshotUIElementPolicy.maximumDescentNodes else { return }
        visited += 1

        let containsPoint = rect.contains(x: pointX, y: pointY)
        if containsPoint,
           depth < ScreenshotUIElementPolicy.maximumDescentDepth,
           ScreenshotUIElementPolicy.shouldDescend(role: role),
           hasBudget() {
            let children = childrenOf(id)
            let limited = children.prefix(ScreenshotUIElementPolicy.maximumChildrenPerNode)
            for child in limited {
                walk(
                    id: child.id,
                    role: child.role,
                    rect: child.rect,
                    depth: depth + 1,
                    pointX: pointX,
                    pointY: pointY,
                    window: window,
                    hasBudget: hasBudget,
                    childrenOf: childrenOf,
                    visited: &visited,
                    candidates: &candidates
                )
                if visited >= ScreenshotUIElementPolicy.maximumDescentNodes { break }
                if !hasBudget() { break }
            }
        }

        // Emit post-order (deepest-first) so `pickBestCandidate` always prefers
        // inner elements over enclosing containers of the same tier.
        if containsPoint,
           rect.width >= ScreenshotUIElementPolicy.minimumElementSide,
           rect.height >= ScreenshotUIElementPolicy.minimumElementSide,
           !ScreenshotUIElementPolicy.isIgnoredRole(role),
           !ScreenshotUIElementPolicy.isWindowSized(rect, in: window) {
            candidates = ScreenshotUIElementPolicy.appendingCandidate(
                candidates,
                ScreenshotUIElementPolicy.Candidate(rect: rect, role: role)
            )
        }
    }
}
