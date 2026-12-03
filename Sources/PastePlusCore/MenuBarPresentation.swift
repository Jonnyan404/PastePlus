public struct MenuBarPresentation: Equatable, Sendable {
    public var symbolName: String
    public var accessibilityDescription: String

    public init(symbolName: String, accessibilityDescription: String) {
        self.symbolName = symbolName
        self.accessibilityDescription = accessibilityDescription
    }

    public static var `default`: MenuBarPresentation {
        MenuBarPresentation(
            symbolName: "doc.on.clipboard",
            accessibilityDescription: L("PastePlus 复制历史与待办", "PastePlus Clipboard History & Todos")
        )
    }
}

/// Primary tabs in the status-item dropdown panel.
public enum MenuBarDropdownTab: String, CaseIterable, Identifiable, Equatable, Sendable {
    case favorites
    case text
    case images
    case todos
    case qrCodes

    public var id: String { rawValue }

    public static let `default`: MenuBarDropdownTab = .favorites

    /// Tab / Shift+Tab 循环切换分类，首尾相接。
    public func advanced(by offset: Int) -> MenuBarDropdownTab {
        let tabs = Self.allCases
        let index = tabs.firstIndex(of: self) ?? 0
        let count = tabs.count
        return tabs[((index + offset) % count + count) % count]
    }

    public var title: String {
        switch self {
        case .favorites: L("收藏", "Starred")
        case .text: L("文本", "Text")
        case .images: L("图片", "Images")
        case .todos: L("待办", "Todos")
        case .qrCodes: L("二维码", "QR")
        }
    }

    public var systemImage: String {
        switch self {
        case .favorites: "star"
        case .text: "text.alignleft"
        case .images: "photo"
        case .todos: "checklist"
        case .qrCodes: "qrcode"
        }
    }
}

/// Preferred size of the compact status-item multi-tab dropdown.
public enum MenuBarDropdownLayout {
    public static let preferredWidth: Double = 320
    public static let preferredHeight: Double = 440
    public static let gapBelowStatusItem: Double = 6
    public static let mediaGridColumns = 2
    public static let mediaGridPadding: Double = 8
    public static let mediaGridSpacing: Double = 8

    /// Side length so a fixed column count fills `panelWidth` without large side gutters.
    public static func mediaThumbLength(panelWidth: Double) -> Double {
        let columns = Double(mediaGridColumns)
        let padding = mediaGridPadding * 2
        let spacing = mediaGridSpacing * max(0, columns - 1)
        let available = panelWidth - padding - spacing
        return max(64, (available / columns).rounded(.down))
    }
}

/// Positions the dropdown under the status item, clamped to the screen.
public enum MenuBarDropdownAnchor {
    public static func frame(
        buttonFrame: PanelScreenFrame,
        preferredWidth: Double = MenuBarDropdownLayout.preferredWidth,
        preferredHeight: Double = MenuBarDropdownLayout.preferredHeight,
        gapBelowStatusItem: Double = MenuBarDropdownLayout.gapBelowStatusItem,
        screenVisibleFrame: PanelScreenFrame
    ) -> PanelScreenFrame {
        let width = min(preferredWidth, screenVisibleFrame.width)
        let height = min(preferredHeight, screenVisibleFrame.height)

        var x = buttonFrame.midX - width / 2
        var y = buttonFrame.minY - gapBelowStatusItem - height

        // Clamp horizontally.
        if x < screenVisibleFrame.minX {
            x = screenVisibleFrame.minX
        }
        if x + width > screenVisibleFrame.maxX {
            x = screenVisibleFrame.maxX - width
        }

        // Prefer below the status item; if that would leave the screen, flip above when possible.
        if y < screenVisibleFrame.minY {
            let aboveY = buttonFrame.maxY + gapBelowStatusItem
            if aboveY + height <= screenVisibleFrame.maxY {
                y = aboveY
            } else {
                y = screenVisibleFrame.minY
            }
        }
        if y + height > screenVisibleFrame.maxY {
            y = screenVisibleFrame.maxY - height
        }

        return PanelScreenFrame(x: x, y: y, width: width, height: height)
    }
}

/// 跟随光标形态：面板放在鼠标指针旁，优先右下方；哪个方向放不下就翻到另一侧，
/// 两侧都放不下时贴住屏幕边缘，面板始终完整留在可见区域内。
public enum CursorPanelAnchor {
    public static let gap: Double = 8

    public static func frame(
        cursor: PanelPoint,
        preferredWidth: Double = MenuBarDropdownLayout.preferredWidth,
        preferredHeight: Double = MenuBarDropdownLayout.preferredHeight,
        screenVisibleFrame screen: PanelScreenFrame
    ) -> PanelScreenFrame {
        let width = min(preferredWidth, screen.width)
        let height = min(preferredHeight, screen.height)

        var x: Double
        if cursor.x + gap + width <= screen.maxX {
            x = cursor.x + gap
        } else if cursor.x - gap - width >= screen.minX {
            x = cursor.x - gap - width
        } else {
            x = cursor.x - width / 2
        }
        x = min(max(x, screen.minX), screen.maxX - width)

        // AppKit 坐标原点在左下角：「下方」是更小的 y。
        var y: Double
        if cursor.y - gap - height >= screen.minY {
            y = cursor.y - gap - height
        } else if cursor.y + gap + height <= screen.maxY {
            y = cursor.y + gap
        } else {
            y = cursor.y - height / 2
        }
        y = min(max(y, screen.minY), screen.maxY - height)

        return PanelScreenFrame(x: x, y: y, width: width, height: height)
    }
}

public extension PanelScreenFrame {
    var midX: Double { x + width / 2 }
    var minX: Double { x }
    var minY: Double { y }
}
