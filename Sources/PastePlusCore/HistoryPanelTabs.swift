import Foundation

public extension HistoryFilter {
    var title: String {
        switch self {
        case .all: L("全部", "All")
        case .favorites: L("收藏", "Favorites")
        case .text: L("文本", "Text")
        case .link: L("链接", "Links")
        case .image: L("图片", "Images")
        case .todos: L("待办", "Todos")
        case .qrCodes: L("二维码", "QR")
        }
    }

    var subtitle: String {
        switch self {
        case .all: L("所有剪贴板记录", "All clipboard items")
        case .favorites: L("星标记录与收藏夹", "Starred items & collections")
        case .text: L("纯文本记录", "Plain text items")
        case .link: L("网址与链接", "URLs & links")
        case .image: L("图片与截图", "Images & screenshots")
        case .todos: L("待办事项", "Todo items")
        case .qrCodes: L("已生成的二维码", "Generated QR codes")
        }
    }

    var systemImage: String {
        switch self {
        case .all: "doc.on.clipboard"
        case .favorites: "star"
        case .text: "text.alignleft"
        case .link: "link"
        case .image: "photo"
        case .todos: "checklist"
        case .qrCodes: "qrcode"
        }
    }

    /// 将 macOS ANSI 数字键 1–7 的硬件键码映射为 1-based 标签序号。
    /// 注意：macOS ANSI 键码中数字 5 是 23、数字 6 是 22，并非连续递增。
    static func fromShortcutKeyCode(_ keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18: 1
        case 19: 2
        case 20: 3
        case 21: 4
        case 23: 5
        case 22: 6
        case 26: 7
        default: nil
        }
    }
}

/// 历史面板自定义标签页顺序与显隐配置。
public struct HistoryTabSettings: Codable, Equatable, Sendable {
    public var order: [HistoryFilter]
    public var hidden: [HistoryFilter]

    public static let `default` = HistoryTabSettings(order: HistoryFilter.allCases, hidden: [])

    public init(order: [HistoryFilter] = HistoryFilter.allCases, hidden: [HistoryFilter] = []) {
        let normalized = Self.normalize(order: order, hidden: hidden)
        self.order = normalized.order
        self.hidden = normalized.hidden
    }

    private enum CodingKeys: String, CodingKey {
        case order
        case hidden
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawOrder = try container.decodeIfPresent([String].self, forKey: .order) ?? []
        let rawHidden = try container.decodeIfPresent([String].self, forKey: .hidden) ?? []
        let decodedOrder = rawOrder.compactMap(HistoryFilter.init(rawValue:))
        let decodedHidden = rawHidden.compactMap(HistoryFilter.init(rawValue:))
        self.init(order: decodedOrder, hidden: decodedHidden)
    }

    public func encode(to encoder: Encoder) throws {
        let normalizedSelf = normalized()
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(normalizedSelf.order.map(\.rawValue), forKey: .order)
        try container.encode(normalizedSelf.hidden.map(\.rawValue), forKey: .hidden)
    }

    public func normalized() -> HistoryTabSettings {
        HistoryTabSettings(order: order, hidden: hidden)
    }

    private static func normalize(
        order: [HistoryFilter],
        hidden: [HistoryFilter]
    ) -> (order: [HistoryFilter], hidden: [HistoryFilter]) {
        var seenOrder = Set<HistoryFilter>()
        var normalizedOrder: [HistoryFilter] = []
        normalizedOrder.reserveCapacity(HistoryFilter.allCases.count)
        for tab in order where seenOrder.insert(tab).inserted {
            normalizedOrder.append(tab)
        }
        for tab in HistoryFilter.allCases where seenOrder.insert(tab).inserted {
            normalizedOrder.append(tab)
        }

        let hiddenSet = Set(hidden)
        var normalizedHidden = normalizedOrder.filter { hiddenSet.contains($0) }
        if normalizedHidden.count >= normalizedOrder.count, let first = normalizedOrder.first {
            normalizedHidden.removeAll { $0 == first }
        }
        return (normalizedOrder, normalizedHidden)
    }

    public var visibleTabs: [HistoryFilter] {
        let normalizedSelf = normalized()
        let hiddenSet = Set(normalizedSelf.hidden)
        return normalizedSelf.order.filter { !hiddenSet.contains($0) }
    }

    public var containsTodos: Bool {
        visibleTabs.contains(.todos)
    }

    public var defaultTab: HistoryFilter {
        visibleTabs.first ?? .all
    }

    public var defaultReturnTab: HistoryFilter {
        visibleTabs.contains(.all) ? .all : defaultTab
    }

    public func isVisible(_ tab: HistoryFilter) -> Bool {
        visibleTabs.contains(tab)
    }

    public func canHide(_ tab: HistoryFilter) -> Bool {
        isVisible(tab) && visibleTabs.count > 1
    }

    public func settingVisible(_ tab: HistoryFilter, _ visible: Bool) -> HistoryTabSettings {
        var next = normalized()
        if visible {
            next.hidden.removeAll { $0 == tab }
            return next.normalized()
        }
        guard next.canHide(tab) else {
            return next
        }
        next.hidden.append(tab)
        return next.normalized()
    }

    public func moving(_ tab: HistoryFilter, toOrderIndex: Int) -> HistoryTabSettings {
        var next = normalized()
        guard let fromIndex = next.order.firstIndex(of: tab) else {
            return next
        }
        let targetIndex = min(max(toOrderIndex, 0), next.order.count - 1)
        guard fromIndex != targetIndex else {
            return next
        }
        next.order.remove(at: fromIndex)
        next.order.insert(tab, at: targetIndex)
        return next.normalized()
    }

    public func moving(_ tab: HistoryFilter, by offset: Int) -> HistoryTabSettings {
        let next = normalized()
        guard let fromIndex = next.order.firstIndex(of: tab) else {
            return next
        }
        return next.moving(tab, toOrderIndex: fromIndex + offset)
    }

    public func resolvedTab(for candidate: HistoryFilter?) -> HistoryFilter {
        if let candidate, isVisible(candidate) {
            return candidate
        }
        return defaultTab
    }

    public func advancedTab(from current: HistoryFilter, by offset: Int) -> HistoryFilter {
        let tabs = visibleTabs
        guard !tabs.isEmpty else {
            return .all
        }
        if let index = tabs.firstIndex(of: current) {
            let count = tabs.count
            return tabs[((index + offset) % count + count) % count]
        }
        return offset >= 0 ? (tabs.first ?? .all) : (tabs.last ?? .all)
    }

    public func tab(atShortcutNumber number: Int) -> HistoryFilter? {
        let tabs = visibleTabs
        guard number >= 1, number <= tabs.count else {
            return nil
        }
        return tabs[number - 1]
    }
}

public enum TodoShortcutAction: Equatable, Sendable {
    case toggleStandaloneTodoPanel
    case showHistoryOnTodos
    case switchVisibleHistoryToTodos
    case hideHistoryPanel
}

public enum TodoShortcutRoutingPolicy {
    public static func action(
        openTodoInHistoryPanel: Bool,
        historyTabs: HistoryTabSettings,
        historyPanelVisible: Bool,
        currentHistoryTab: HistoryFilter
    ) -> TodoShortcutAction {
        guard openTodoInHistoryPanel, historyTabs.containsTodos else {
            return .toggleStandaloneTodoPanel
        }
        if !historyPanelVisible {
            return .showHistoryOnTodos
        }
        if currentHistoryTab != .todos {
            return .switchVisibleHistoryToTodos
        }
        return .hideHistoryPanel
    }
}
