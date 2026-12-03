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
           rect.width >= ScreenshotUIElementPolicy.minimumElementSide,
           rect.height >= ScreenshotUIElementPolicy.minimumElementSide,
           !ScreenshotUIElementPolicy.isIgnoredRole(role),
           !ScreenshotUIElementPolicy.isWindowSized(rect, in: window) {
            candidates = ScreenshotUIElementPolicy.appendingCandidate(
                candidates,
                ScreenshotUIElementPolicy.Candidate(rect: rect, role: role)
            )
        }

        guard hasBudget() else { return }
        guard containsPoint else { return }
        guard depth < ScreenshotUIElementPolicy.maximumDescentDepth else { return }
        guard !ScreenshotUIElementPolicy.isPreferredRole(role) else { return }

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
            if visited >= ScreenshotUIElementPolicy.maximumDescentNodes { return }
            if !hasBudget() { return }
        }
    }
}
