import Foundation

public enum ScreenshotUIElementPolicy {
    public static let ignoredRoles: Set<String> = [
        "AXApplication",
        "AXWindow",
        "AXMenuBar",
        "AXMenuBarItem",
        "AXMenu",
        "AXDockItem"
    ]

    public static let preferredRoles: Set<String> = [
        "AXButton",
        "AXCheckBox",
        "AXComboBox",
        "AXDisclosureTriangle",
        "AXImage",
        "AXLink",
        "AXMenuItem",
        "AXPopUpButton",
        "AXRadioButton",
        "AXRow",
        "AXSlider",
        "AXTab",
        "AXTextArea",
        "AXTextField",
        "AXCell"
    ]

    public static let containerRoles: Set<String> = [
        "AXColumn",
        "AXGroup",
        "AXList",
        "AXOutline",
        "AXScrollArea",
        "AXSplitGroup",
        "AXTable",
        "AXTabGroup",
        "AXToolbar",
        "AXWebArea"
    ]

    public static let leafTextRoles: Set<String> = [
        "AXStaticText"
    ]

    /// True atomic leaf roles safe to treat as explored leaves without further
    /// probing. Excludes catch-all containers (`AXSheet`, `AXPopover`, `AXDrawer`,
    /// `AXLayoutArea`, `AXUnknown`) and wrapper-prone roles (`AXLink`, `AXImage`).
    public static let atomicLeafRoles: Set<String> = [
        "AXButton",
        "AXCheckBox",
        "AXRadioButton",
        "AXPopUpButton",
        "AXSlider",
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXDisclosureTriangle",
        "AXTab",
        "AXMenuItem",
        "AXStaticText"
    ]

    public static let minimumElementSide = 6.0
    public static let maximumWindowAreaRatio = 0.92
    public static let maximumParentDepth = 12
    public static let maximumDescentDepth = 10
    public static let maximumDescentNodes = 32
    public static let maximumChildrenPerNode = 24
    public static let maximumInspectedChildren = 96
    public static let maximumCandidates = 32
    public static let maximumDetectNanoseconds: UInt64 = 120_000_000

    public struct Candidate: Equatable, Sendable {
        public let rect: ScreenshotRect
        public let role: String

        public init(rect: ScreenshotRect, role: String) {
            self.rect = rect
            self.role = role
        }
    }

    public static func isIgnoredRole(_ role: String) -> Bool {
        ignoredRoles.contains(role)
    }

    public static func isPreferredRole(_ role: String) -> Bool {
        preferredRoles.contains(role)
    }

    public static func isContainerRole(_ role: String) -> Bool {
        containerRoles.contains(role)
    }

    public static func isLeafTextRole(_ role: String) -> Bool {
        leafTextRoles.contains(role)
    }

    public static func isAtomicLeafRole(_ role: String) -> Bool {
        atomicLeafRoles.contains(role)
    }

    public static func isWindowSized(_ rect: ScreenshotRect, in window: ScreenshotRect) -> Bool {
        guard window.area > 0 else { return true }
        return rect.area / window.area >= maximumWindowAreaRatio
    }

    public static func shouldDescend(role: String) -> Bool {
        switch role {
        case "AXWebArea", "AXGroup", "AXScrollArea", "AXSplitGroup",
             "AXTable", "AXOutline", "AXList", "AXTabGroup", "AXColumn",
             "AXToolbar", "AXRow", "AXCell":
            return true
        default:
            return false
        }
    }

    public static func hasRemainingBudget(elapsedNanoseconds: UInt64) -> Bool {
        elapsedNanoseconds < maximumDetectNanoseconds
    }

    public static func appendingCandidate(
        _ candidates: [Candidate],
        _ candidate: Candidate
    ) -> [Candidate] {
        guard candidates.count < maximumCandidates else { return candidates }
        return candidates + [candidate]
    }

    /// Candidates must already be deepest-first.
    public static func pickBestCandidate(_ candidates: [Candidate]) -> ScreenshotRect? {
        if let preferred = candidates.first(where: { isPreferredRole($0.role) }) {
            return preferred.rect
        }
        if let semantic = candidates.first(where: {
            !isContainerRole($0.role) && !isLeafTextRole($0.role)
        }) {
            return semantic.rect
        }
        if let container = candidates.first(where: { !isLeafTextRole($0.role) }) {
            return container.rect
        }
        return candidates.first?.rect
    }
}
